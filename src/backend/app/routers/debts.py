import hashlib
import uuid
from collections import defaultdict
from datetime import UTC, datetime
from typing import Annotated, Literal, cast

from fastapi import APIRouter, Depends, Header, Query
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from app.currency import default_minor_unit, normalize_currency
from app.database import get_db
from app.debt_models import Debt, DebtPayment
from app.errors import ApiError
from app.models import (
    AccountKind,
    AuditEvent,
    FinancialAccount,
    IdempotencyRecord,
    LedgerTransaction,
    Posting,
    TransactionStatus,
    utcnow,
)
from app.routers.transactions import (
    _account_for,
    _claim_idempotency,
    _ensure_writer,
    _equity_account,
)
from app.schemas import (
    DebtCreateRequest,
    DebtDetailResponse,
    DebtListResponse,
    DebtPaymentCreateRequest,
    DebtPaymentResponse,
    DebtResponse,
    DebtUpdateRequest,
)
from app.security import AuthContext, get_auth_context

router = APIRouter(prefix="/debts", tags=["debts"])


def _debt_for(db: Session, auth: AuthContext, debt_id: uuid.UUID) -> Debt:
    debt = db.scalar(
        select(Debt)
        .options(selectinload(Debt.payments))
        .where(Debt.id == debt_id, Debt.household_id == auth.household.id)
    )
    if debt is None:
        raise ApiError(404, "debt_not_found", "Debt not found")
    return debt


def _account_names_for_transactions(
    db: Session, transaction_ids: list[uuid.UUID]
) -> dict[uuid.UUID, str]:
    if not transaction_ids:
        return {}
    rows = db.execute(
        select(Posting.transaction_id, FinancialAccount.name)
        .join(FinancialAccount, FinancialAccount.id == Posting.account_id)
        .where(
            Posting.transaction_id.in_(transaction_ids),
            FinancialAccount.kind != AccountKind.EQUITY,
        )
    ).all()
    names: dict[uuid.UUID, str] = {}
    for tx_id, account_name in rows:
        names.setdefault(tx_id, account_name)
    return names


def _to_debt_response(debt: Debt) -> DebtResponse:
    paid = sum(p.amount_atomic for p in debt.payments)
    remaining = max(0, debt.principal_atomic - paid)
    return DebtResponse(
        id=debt.id,
        name=debt.name,
        counterparty=debt.counterparty,
        direction=cast(Literal["payable", "receivable"], debt.direction),
        principal_atomic=debt.principal_atomic,
        paid_atomic=paid,
        remaining_atomic=remaining,
        currency=debt.currency,
        minor_unit=debt.minor_unit,
        started_at=debt.started_at,
        due_at=debt.due_at,
        note=debt.note,
        status=cast(Literal["active", "settled"], debt.status),
        origin_transaction_id=debt.origin_transaction_id,
        payment_count=len(debt.payments),
        created_at=debt.created_at,
        updated_at=debt.updated_at,
    )


def _as_utc(value: datetime) -> datetime:
    return value if value.tzinfo is not None else value.replace(tzinfo=UTC)


def _to_debt_detail(db: Session, debt: Debt) -> DebtDetailResponse:
    tx_ids = [p.ledger_transaction_id for p in debt.payments if p.ledger_transaction_id is not None]
    account_names = _account_names_for_transactions(db, tx_ids)
    base = _to_debt_response(debt)
    payments = [
        DebtPaymentResponse(
            id=p.id,
            debt_id=p.debt_id,
            amount_atomic=p.amount_atomic,
            currency=debt.currency,
            minor_unit=debt.minor_unit,
            occurred_at=p.occurred_at,
            note=p.note,
            ledger_transaction_id=p.ledger_transaction_id,
            account_name=(
                account_names.get(p.ledger_transaction_id)
                if p.ledger_transaction_id is not None
                else None
            ),
            created_at=p.created_at,
        )
        for p in sorted(
            debt.payments,
            key=lambda x: (_as_utc(x.occurred_at), _as_utc(x.created_at)),
            reverse=True,
        )
    ]
    return DebtDetailResponse(**base.model_dump(), payments=payments)


def _sync_debt_status(debt: Debt) -> None:
    paid = sum(p.amount_atomic for p in debt.payments)
    if paid >= debt.principal_atomic:
        debt.status = "settled"
    elif debt.status == "settled" and paid < debt.principal_atomic:
        debt.status = "active"


@router.get("", response_model=DebtListResponse)
def list_debts(
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    direction: Annotated[Literal["payable", "receivable"] | None, Query()] = None,
    status: Annotated[Literal["active", "settled"] | None, Query()] = None,
) -> DebtListResponse:
    query = (
        select(Debt)
        .options(selectinload(Debt.payments))
        .where(Debt.household_id == auth.household.id)
    )
    if direction is not None:
        query = query.where(Debt.direction == direction)
    if status is not None:
        query = query.where(Debt.status == status)
    rows = list(
        db.scalars(
            query.order_by(Debt.status.asc(), Debt.started_at.desc(), Debt.created_at.desc())
        )
    )
    items = [_to_debt_response(row) for row in rows]
    payable: dict[str, int] = defaultdict(int)
    receivable: dict[str, int] = defaultdict(int)
    # Totals reflect all active household debts, even if the list is filtered.
    all_active = (
        rows
        if direction is None and status is None
        else list(
            db.scalars(
                select(Debt)
                .options(selectinload(Debt.payments))
                .where(Debt.household_id == auth.household.id, Debt.status == "active")
            )
        )
    )
    for row in all_active:
        if row.status != "active":
            continue
        rem = max(0, row.principal_atomic - sum(p.amount_atomic for p in row.payments))
        if rem <= 0:
            continue
        if row.direction == "payable":
            payable[row.currency] += rem
        else:
            receivable[row.currency] += rem
    return DebtListResponse(
        items=items,
        payable_by_currency=dict(payable),
        receivable_by_currency=dict(receivable),
    )


@router.post("", response_model=DebtDetailResponse, status_code=201)
def create_debt(
    payload: DebtCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> DebtDetailResponse:
    _ensure_writer(auth)
    request_hash = hashlib.sha256(payload.model_dump_json(exclude_none=False).encode()).hexdigest()
    if idempotency_key is not None:
        replayed = _claim_idempotency(db, auth, "debt.create", idempotency_key, request_hash)
        if replayed is not None:
            return _to_debt_detail(db, _debt_for(db, auth, replayed))

    currency = normalize_currency(payload.currency or auth.household.base_currency)
    minor_unit = (
        payload.minor_unit if payload.minor_unit is not None else default_minor_unit(currency)
    )
    started_at = payload.started_at or utcnow()
    origin_tx_id: uuid.UUID | None = None

    if payload.account_id is not None:
        account = _account_for(db, auth, payload.account_id)
        if payload.currency and currency != account.currency:
            raise ApiError(
                422,
                "currency_mismatch",
                "Debt currency must match the selected account currency",
            )
        currency = account.currency
        minor_unit = account.minor_unit
        counterpart = _equity_account(db, auth, currency, minor_unit)
        signed = (
            payload.principal_atomic
            if payload.direction == "payable"
            else -payload.principal_atomic
        )
        tx = LedgerTransaction(
            household_id=auth.household.id,
            transaction_type="debt_drawdown",
            category_id=None,
            status=TransactionStatus.POSTED,
            description=f"{payload.name} ({payload.counterparty})"[:240],
            occurred_at=started_at,
            created_by_user_id=auth.user.id,
        )
        db.add(tx)
        db.flush()
        db.add_all(
            [
                Posting(
                    household_id=auth.household.id,
                    transaction_id=tx.id,
                    account_id=account.id,
                    amount_atomic=signed,
                    currency=currency,
                ),
                Posting(
                    household_id=auth.household.id,
                    transaction_id=tx.id,
                    account_id=counterpart.id,
                    amount_atomic=-signed,
                    currency=currency,
                ),
            ]
        )
        origin_tx_id = tx.id
    elif payload.origin_transaction_id is not None:
        linked_tx = db.scalar(
            select(LedgerTransaction).where(
                LedgerTransaction.id == payload.origin_transaction_id,
                LedgerTransaction.household_id == auth.household.id,
                LedgerTransaction.status == TransactionStatus.POSTED,
            )
        )
        if linked_tx is None:
            raise ApiError(404, "transaction_not_found", "Origin transaction not found")
        already_used = db.scalar(
            select(Debt.id).where(Debt.origin_transaction_id == linked_tx.id)
        ) or db.scalar(
            select(DebtPayment.id).where(DebtPayment.ledger_transaction_id == linked_tx.id)
        )
        if already_used is not None:
            raise ApiError(
                409, "transaction_already_linked", "Transaction is already linked to a debt"
            )
        linked_tx.transaction_type = "debt_drawdown"
        linked_tx.category_id = None
        origin_tx_id = linked_tx.id

    debt = Debt(
        household_id=auth.household.id,
        name=payload.name,
        counterparty=payload.counterparty,
        direction=payload.direction,
        principal_atomic=payload.principal_atomic,
        currency=currency,
        minor_unit=minor_unit,
        started_at=started_at,
        due_at=payload.due_at,
        note=payload.note.strip() if payload.note and payload.note.strip() else None,
        status="active",
        origin_transaction_id=origin_tx_id,
        created_by_user_id=auth.user.id,
    )
    db.add(debt)
    db.flush()
    if idempotency_key is not None:
        db.add(
            IdempotencyRecord(
                household_id=auth.household.id,
                operation="debt.create",
                key=idempotency_key,
                request_hash=request_hash,
                resource_id=debt.id,
            )
        )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="debt.created",
            target_type="debt",
            target_id=debt.id,
            metadata_json={"direction": debt.direction, "principal_atomic": debt.principal_atomic},
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(409, "debt_create_conflict", "Debt creation conflicted") from exc
    return _to_debt_detail(db, _debt_for(db, auth, debt.id))


@router.get("/{debt_id}", response_model=DebtDetailResponse)
def read_debt(
    debt_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> DebtDetailResponse:
    return _to_debt_detail(db, _debt_for(db, auth, debt_id))


@router.patch("/{debt_id}", response_model=DebtDetailResponse)
def update_debt(
    debt_id: uuid.UUID,
    payload: DebtUpdateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> DebtDetailResponse:
    _ensure_writer(auth)
    debt = _debt_for(db, auth, debt_id)
    if "name" in payload.model_fields_set and payload.name is not None:
        debt.name = payload.name
    if "counterparty" in payload.model_fields_set and payload.counterparty is not None:
        debt.counterparty = payload.counterparty
    if "principal_atomic" in payload.model_fields_set and payload.principal_atomic is not None:
        debt.principal_atomic = payload.principal_atomic
    if "due_at" in payload.model_fields_set:
        debt.due_at = payload.due_at
    if "note" in payload.model_fields_set:
        debt.note = payload.note.strip() if payload.note and payload.note.strip() else None
    if "status" in payload.model_fields_set and payload.status is not None:
        debt.status = payload.status
    else:
        _sync_debt_status(debt)
    debt.updated_at = utcnow()
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="debt.updated",
            target_type="debt",
            target_id=debt.id,
        )
    )
    db.commit()
    return _to_debt_detail(db, _debt_for(db, auth, debt.id))


@router.delete("/{debt_id}", status_code=204)
def delete_debt(
    debt_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> None:
    _ensure_writer(auth)
    debt = _debt_for(db, auth, debt_id)
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="debt.deleted",
            target_type="debt",
            target_id=debt.id,
            metadata_json={"name": debt.name},
        )
    )
    db.delete(debt)
    db.commit()


@router.post("/{debt_id}/payments", response_model=DebtDetailResponse, status_code=201)
def create_debt_payment(
    debt_id: uuid.UUID,
    payload: DebtPaymentCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> DebtDetailResponse:
    _ensure_writer(auth)
    request_hash = hashlib.sha256(
        f"{debt_id}:{payload.model_dump_json(exclude_none=False)}".encode()
    ).hexdigest()
    if idempotency_key is not None:
        replayed = _claim_idempotency(db, auth, "debt.payment", idempotency_key, request_hash)
        if replayed is not None:
            return _to_debt_detail(db, _debt_for(db, auth, debt_id))

    debt = _debt_for(db, auth, debt_id)
    occurred_at = payload.occurred_at or utcnow()
    note = payload.note.strip() if payload.note and payload.note.strip() else None
    amount_atomic = payload.amount_atomic
    linked_tx_id: uuid.UUID | None = None

    if payload.account_id is not None:
        assert amount_atomic is not None
        account = _account_for(db, auth, payload.account_id)
        if account.currency != debt.currency:
            raise ApiError(
                422,
                "currency_mismatch",
                "Payment account currency must match the debt currency",
            )
        counterpart = _equity_account(db, auth, debt.currency, debt.minor_unit)
        tx_type = "debt_payment" if debt.direction == "payable" else "debt_receipt"
        signed = -amount_atomic if debt.direction == "payable" else amount_atomic
        default_desc = (
            f"Bayar utang: {debt.name}"
            if debt.direction == "payable"
            else f"Terima piutang: {debt.name}"
        )
        tx = LedgerTransaction(
            household_id=auth.household.id,
            transaction_type=tx_type,
            category_id=None,
            status=TransactionStatus.POSTED,
            description=(note or default_desc)[:240],
            occurred_at=occurred_at,
            created_by_user_id=auth.user.id,
        )
        db.add(tx)
        db.flush()
        db.add_all(
            [
                Posting(
                    household_id=auth.household.id,
                    transaction_id=tx.id,
                    account_id=account.id,
                    amount_atomic=signed,
                    currency=debt.currency,
                ),
                Posting(
                    household_id=auth.household.id,
                    transaction_id=tx.id,
                    account_id=counterpart.id,
                    amount_atomic=-signed,
                    currency=debt.currency,
                ),
            ]
        )
        linked_tx_id = tx.id
    elif payload.ledger_transaction_id is not None:
        linked_tx = db.scalar(
            select(LedgerTransaction).where(
                LedgerTransaction.id == payload.ledger_transaction_id,
                LedgerTransaction.household_id == auth.household.id,
                LedgerTransaction.status == TransactionStatus.POSTED,
            )
        )
        if linked_tx is None:
            raise ApiError(404, "transaction_not_found", "Transaction not found")
        already_used = db.scalar(
            select(DebtPayment.id).where(DebtPayment.ledger_transaction_id == linked_tx.id)
        ) or db.scalar(select(Debt.id).where(Debt.origin_transaction_id == linked_tx.id))
        if already_used is not None:
            raise ApiError(
                409, "transaction_already_linked", "Transaction is already linked to a debt"
            )
        real_posting = db.execute(
            select(Posting, FinancialAccount)
            .join(FinancialAccount, FinancialAccount.id == Posting.account_id)
            .where(
                Posting.transaction_id == linked_tx.id,
                FinancialAccount.kind != AccountKind.EQUITY,
            )
        ).first()
        if real_posting is None:
            raise ApiError(422, "invalid_transaction", "Transaction has no real account posting")
        posting, _account = real_posting
        if posting.currency != debt.currency:
            raise ApiError(
                422,
                "currency_mismatch",
                "Linked transaction currency must match the debt currency",
            )
        amount_atomic = amount_atomic or abs(posting.amount_atomic)
        occurred_at = payload.occurred_at or linked_tx.occurred_at
        note = note or linked_tx.description
        linked_tx.transaction_type = (
            "debt_payment" if debt.direction == "payable" else "debt_receipt"
        )
        linked_tx.category_id = None
        linked_tx_id = linked_tx.id

    assert amount_atomic is not None
    payment = DebtPayment(
        household_id=auth.household.id,
        debt_id=debt.id,
        amount_atomic=amount_atomic,
        occurred_at=occurred_at,
        note=note,
        ledger_transaction_id=linked_tx_id,
        created_by_user_id=auth.user.id,
    )
    db.add(payment)
    db.flush()
    debt.payments.append(payment)
    _sync_debt_status(debt)
    debt.updated_at = utcnow()
    if idempotency_key is not None:
        db.add(
            IdempotencyRecord(
                household_id=auth.household.id,
                operation="debt.payment",
                key=idempotency_key,
                request_hash=request_hash,
                resource_id=payment.id,
            )
        )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="debt.payment_recorded",
            target_type="debt",
            target_id=debt.id,
            metadata_json={"payment_id": str(payment.id), "amount_atomic": amount_atomic},
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(409, "debt_payment_conflict", "Debt payment conflicted") from exc
    return _to_debt_detail(db, _debt_for(db, auth, debt.id))


@router.delete("/{debt_id}/payments/{payment_id}", response_model=DebtDetailResponse)
def delete_debt_payment(
    debt_id: uuid.UUID,
    payment_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> DebtDetailResponse:
    _ensure_writer(auth)
    debt = _debt_for(db, auth, debt_id)
    payment = next((p for p in debt.payments if p.id == payment_id), None)
    if payment is None:
        raise ApiError(404, "debt_payment_not_found", "Debt payment not found")
    debt.payments.remove(payment)
    db.delete(payment)
    db.flush()
    _sync_debt_status(debt)
    debt.updated_at = utcnow()
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="debt.payment_deleted",
            target_type="debt",
            target_id=debt.id,
            metadata_json={"payment_id": str(payment_id)},
        )
    )
    db.commit()
    return _to_debt_detail(db, _debt_for(db, auth, debt.id))
