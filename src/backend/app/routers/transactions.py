"""Manual ledger entry.

Every transaction is double-entry: the money leaves one account and arrives in
another, and the two postings always sum to zero. An expense is balanced
against the household equity account rather than vanishing, so the ledger can
always be reconciled.
"""

import base64
import binascii
import csv
import hashlib
import io
import uuid
from collections import defaultdict
from datetime import UTC, datetime, tzinfo
from typing import Annotated
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import APIRouter, Depends, Header, Query
from fastapi.responses import PlainTextResponse
from sqlalchemy import Select, and_, exists, func, or_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session
from sqlalchemy.sql.elements import ColumnElement

from app.currency import default_minor_unit, normalize_currency
from app.database import get_db
from app.debt_models import Debt, DebtPayment
from app.errors import ApiError
from app.finance_extras_models import AccountPreference
from app.models import (
    AccountAccessGrant,
    AccountKind,
    AssetValuation,
    AuditEvent,
    Category,
    FinancialAccount,
    IdempotencyRecord,
    LedgerTransaction,
    MembershipRole,
    Posting,
    TransactionCandidate,
    TransactionStatus,
    utcnow,
)
from app.push import queue_budget_alerts
from app.schemas import (
    AccountCreateRequest,
    AccountDeleteResponse,
    AccountResponse,
    AccountUpdateRequest,
    BalanceCorrectionRequest,
    TransactionCreateRequest,
    TransactionList,
    TransactionResponse,
    TransactionReverseRequest,
    TransactionSummary,
    TransactionUpdateRequest,
    TransferCreateRequest,
    ValuationCreateRequest,
    ValuationResponse,
)
from app.security import AuthContext, get_auth_context

router = APIRouter(tags=["ledger"])

# A viewer can read the ledger but never write to it; a child cannot either,
# because pocket-money visibility is not permission to post.
WRITER_ROLES = {MembershipRole.OWNER, MembershipRole.ADMIN, MembershipRole.MEMBER}


def _ensure_writer(auth: AuthContext) -> None:
    if auth.membership.role not in WRITER_ROLES:
        raise ApiError(403, "ledger_write_denied", "Recording money is not permitted")


def _visible_account_filter(auth: AuthContext) -> ColumnElement[bool]:
    return exists(
        select(AccountAccessGrant.id).where(
            AccountAccessGrant.household_id == auth.household.id,
            AccountAccessGrant.account_id == FinancialAccount.id,
            AccountAccessGrant.user_id == auth.user.id,
        )
    )


def _account_for(
    db: Session, auth: AuthContext, account_id: uuid.UUID, *, allow_archived: bool = False
) -> FinancialAccount:
    query = select(FinancialAccount).where(
        FinancialAccount.id == account_id,
        FinancialAccount.household_id == auth.household.id,
    )
    if not allow_archived:
        query = query.where(FinancialAccount.status == "active")
    account = db.scalar(query)
    # A missing account and an account in another household read the same, so
    # probing an id cannot confirm that it exists elsewhere.
    if account is None:
        raise ApiError(404, "account_not_found", "Account not found")
    if account.visibility == "restricted" and not db.scalar(
        select(
            exists().where(
                AccountAccessGrant.household_id == auth.household.id,
                AccountAccessGrant.account_id == account.id,
                AccountAccessGrant.user_id == auth.user.id,
            )
        )
    ):
        raise ApiError(403, "account_access_denied", "Account access is denied")
    return account


def _equity_account(
    db: Session, auth: AuthContext, currency: str, minor_unit: int | None = None
) -> FinancialAccount:
    counterpart = db.scalar(
        select(FinancialAccount).where(
            FinancialAccount.household_id == auth.household.id,
            FinancialAccount.kind == AccountKind.EQUITY,
            FinancialAccount.currency == currency,
            FinancialAccount.status == "active",
        )
    )
    if counterpart is None:
        counterpart = FinancialAccount(
            household_id=auth.household.id,
            name=f"Household equity ({currency})",
            kind=AccountKind.EQUITY,
            currency=currency,
            minor_unit=minor_unit if minor_unit is not None else default_minor_unit(currency),
        )
        db.add(counterpart)
        db.flush()
    return counterpart


def _claim_idempotency(
    db: Session,
    auth: AuthContext,
    operation: str,
    key: str | None,
    request_hash: str,
) -> uuid.UUID | None:
    """Returns the id of an earlier identical request, or None to proceed."""
    if not key or len(key) > 255:
        raise ApiError(400, "idempotency_key_required", "A valid Idempotency-Key is required")
    existing = db.scalar(
        select(IdempotencyRecord).where(
            IdempotencyRecord.household_id == auth.household.id,
            IdempotencyRecord.operation == operation,
            IdempotencyRecord.key == key,
        )
    )
    if existing is None:
        return None
    # Same key with a different body means the client reused it by mistake.
    # Replaying the first result would silently drop the second transaction.
    if existing.request_hash != request_hash or existing.resource_id is None:
        raise ApiError(409, "idempotency_key_conflict", "Idempotency key was reused")
    return existing.resource_id


def _as_response(
    db: Session, transaction: LedgerTransaction, postings: list[Posting]
) -> TransactionResponse:
    accounts = {
        account.id: account
        for account in db.scalars(
            select(FinancialAccount).where(
                FinancialAccount.id.in_([p.account_id for p in postings])
            )
        )
    }
    category_name = (
        db.scalar(select(Category.name).where(Category.id == transaction.category_id))
        if transaction.category_id is not None
        else None
    )
    real = [p for p in postings if accounts[p.account_id].kind != AccountKind.EQUITY]
    primary = next((p for p in real if p.amount_atomic < 0), real[0])
    destination = next(
        (p for p in real if p.account_id != primary.account_id and p.amount_atomic > 0),
        None,
    )
    return TransactionResponse(
        id=transaction.id,
        transaction_type=transaction.transaction_type,
        status=transaction.status,
        description=transaction.description,
        occurred_at=transaction.occurred_at,
        amount_atomic=abs(primary.amount_atomic),
        currency=primary.currency,
        direction="out" if primary.amount_atomic < 0 else "in",
        minor_unit=accounts[primary.account_id].minor_unit,
        account_id=primary.account_id,
        account_name=accounts[primary.account_id].name,
        destination_account_id=destination.account_id if destination else None,
        destination_account_name=(accounts[destination.account_id].name if destination else None),
        destination_amount_atomic=destination.amount_atomic if destination else None,
        destination_currency=destination.currency if destination else None,
        destination_minor_unit=(
            accounts[destination.account_id].minor_unit if destination else None
        ),
        reverses_transaction_id=transaction.reverses_transaction_id,
        category_id=transaction.category_id,
        category_name=category_name,
        created_at=transaction.created_at,
    )


def _account_tx_count(db: Session, household_id: uuid.UUID, account_id: uuid.UUID) -> int:
    postings = int(
        db.scalar(
            select(func.count(func.distinct(Posting.transaction_id))).where(
                Posting.household_id == household_id,
                Posting.account_id == account_id,
            )
        )
        or 0
    )
    valuations = int(
        db.scalar(
            select(func.count(AssetValuation.id)).where(
                AssetValuation.household_id == household_id,
                AssetValuation.account_id == account_id,
            )
        )
        or 0
    )
    return postings + valuations


@router.get("/accounts", response_model=list[AccountResponse])
def list_accounts(
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    include_archived: bool = False,
) -> list[AccountResponse]:
    """Accounts the caller may post against, for the picker in the app."""
    query = select(FinancialAccount).where(
        FinancialAccount.household_id == auth.household.id,
        # Equity is the balancing side of every entry, not somewhere a
        # person chooses to spend from.
        FinancialAccount.kind != AccountKind.EQUITY,
        (FinancialAccount.visibility == "household") | _visible_account_filter(auth),
    )
    if not include_archived:
        query = query.where(FinancialAccount.status == "active")
    rows = db.scalars(query.order_by(FinancialAccount.status, FinancialAccount.name)).all()
    posting_counts = dict(
        db.execute(
            select(Posting.account_id, func.count(func.distinct(Posting.transaction_id)))
            .where(Posting.household_id == auth.household.id)
            .group_by(Posting.account_id)
        ).all()
    )
    valuation_counts = dict(
        db.execute(
            select(AssetValuation.account_id, func.count(AssetValuation.id))
            .where(AssetValuation.household_id == auth.household.id)
            .group_by(AssetValuation.account_id)
        ).all()
    )
    pinned_ids = set(
        db.scalars(
            select(AccountPreference.account_id).where(
                AccountPreference.user_id == auth.user.id,
                AccountPreference.household_id == auth.household.id,
                AccountPreference.is_pinned.is_(True),
            )
        )
    )
    responses = [
        AccountResponse(
            id=a.id,
            name=a.name,
            kind=a.kind,
            currency=a.currency,
            visibility=a.visibility,
            minor_unit=a.minor_unit,
            unit=a.unit,
            status=a.status,
            transaction_count=int(posting_counts.get(a.id, 0)) + int(valuation_counts.get(a.id, 0)),
            is_pinned=a.id in pinned_ids,
            owner_label=a.owner_label,
        )
        for a in rows
    ]
    responses.sort(
        key=lambda r: (
            0 if r.status == "active" else 1,
            0 if r.is_pinned else 1,
            r.name.lower(),
        )
    )
    return responses


@router.patch("/accounts/{account_id}", response_model=AccountResponse)
def update_account(
    account_id: uuid.UUID,
    payload: AccountUpdateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> AccountResponse:
    account = _account_for(db, auth, account_id, allow_archived=True)
    if account.kind == AccountKind.EQUITY:
        raise ApiError(422, "account_kind_reserved", "Equity accounts are managed by the ledger")
    mutates_household = any(
        field in payload.model_fields_set
        for field in ("name", "status", "owner_label", "clear_owner_label")
    )
    if mutates_household:
        _ensure_writer(auth)
    if "name" in payload.model_fields_set and payload.name is not None:
        account.name = payload.name
    if "status" in payload.model_fields_set and payload.status is not None:
        account.status = payload.status
    if payload.clear_owner_label:
        account.owner_label = None
    elif "owner_label" in payload.model_fields_set:
        account.owner_label = payload.owner_label

    pref = db.scalar(
        select(AccountPreference).where(
            AccountPreference.user_id == auth.user.id,
            AccountPreference.account_id == account.id,
        )
    )
    if payload.is_pinned is not None:
        if pref is None:
            pref = AccountPreference(
                household_id=auth.household.id,
                user_id=auth.user.id,
                account_id=account.id,
                is_pinned=payload.is_pinned,
            )
            db.add(pref)
        else:
            pref.is_pinned = payload.is_pinned
            pref.updated_at = utcnow()
    is_pinned = pref.is_pinned if pref is not None else False

    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="account.updated",
            target_type="financial_account",
            target_id=account.id,
            metadata_json={
                "name": account.name,
                "status": account.status,
                "owner_label": account.owner_label,
                "is_pinned": is_pinned,
            },
        )
    )
    db.commit()
    return AccountResponse(
        id=account.id,
        name=account.name,
        kind=account.kind,
        currency=account.currency,
        visibility=account.visibility,
        minor_unit=account.minor_unit,
        unit=account.unit,
        status=account.status,
        transaction_count=_account_tx_count(db, auth.household.id, account.id),
        is_pinned=is_pinned,
        owner_label=account.owner_label,
    )


@router.delete("/accounts/{account_id}", response_model=AccountDeleteResponse)
def delete_account(
    account_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> AccountDeleteResponse:
    _ensure_writer(auth)
    account = _account_for(db, auth, account_id, allow_archived=True)
    if account.kind == AccountKind.EQUITY:
        raise ApiError(422, "account_kind_reserved", "Equity accounts are managed by the ledger")
    has_history = (
        db.scalar(
            select(Posting.id)
            .where(Posting.household_id == auth.household.id, Posting.account_id == account.id)
            .limit(1)
        )
        is not None
        or db.scalar(
            select(AssetValuation.id)
            .where(
                AssetValuation.household_id == auth.household.id,
                AssetValuation.account_id == account.id,
            )
            .limit(1)
        )
        is not None
        or db.scalar(
            select(TransactionCandidate.id)
            .where(
                TransactionCandidate.household_id == auth.household.id,
                or_(
                    TransactionCandidate.proposed_account_id == account.id,
                    TransactionCandidate.proposed_destination_account_id == account.id,
                ),
            )
            .limit(1)
        )
        is not None
    )
    if has_history:
        account.status = "archived"
        db.add(
            AuditEvent(
                household_id=auth.household.id,
                actor_user_id=auth.user.id,
                event_type="account.archived",
                target_type="financial_account",
                target_id=account.id,
                metadata_json={"name": account.name},
            )
        )
        db.commit()
        return AccountDeleteResponse(account_id=account.id, action="archived")

    db.query(AccountAccessGrant).filter(
        AccountAccessGrant.household_id == auth.household.id,
        AccountAccessGrant.account_id == account.id,
    ).delete()
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="account.deleted",
            target_type="financial_account",
            target_id=account.id,
            metadata_json={"name": account.name},
        )
    )
    db.delete(account)
    db.commit()
    return AccountDeleteResponse(account_id=account_id, action="deleted")


@router.post("/accounts", response_model=AccountResponse, status_code=201)
def create_account(
    payload: AccountCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> AccountResponse:
    _ensure_writer(auth)
    request_hash = hashlib.sha256(payload.model_dump_json(exclude_none=False).encode()).hexdigest()
    if idempotency_key is not None:
        replayed = _claim_idempotency(db, auth, "account.create", idempotency_key, request_hash)
        if replayed is not None:
            existing_account = _account_for(db, auth, replayed)
            return AccountResponse(
                id=existing_account.id,
                name=existing_account.name,
                kind=existing_account.kind,
                currency=existing_account.currency,
                visibility=existing_account.visibility,
                minor_unit=existing_account.minor_unit,
                unit=existing_account.unit,
            )
    if payload.kind == AccountKind.EQUITY:
        raise ApiError(422, "account_kind_reserved", "Equity accounts are managed by the ledger")
    currency = normalize_currency(payload.currency or auth.household.base_currency)
    minor_unit = payload.minor_unit
    existing = db.scalar(
        select(FinancialAccount).where(
            FinancialAccount.household_id == auth.household.id,
            FinancialAccount.currency == currency,
        )
    )
    if existing is not None:
        minor_unit = minor_unit if minor_unit is not None else existing.minor_unit
        if minor_unit != existing.minor_unit:
            raise ApiError(
                422,
                "currency_unit_mismatch",
                "Accounts in one currency must use the same minor unit",
            )
    else:
        minor_unit = minor_unit if minor_unit is not None else default_minor_unit(currency)
    account = FinancialAccount(
        household_id=auth.household.id,
        name=payload.name.strip(),
        kind=payload.kind,
        currency=currency,
        minor_unit=minor_unit,
        unit=payload.unit.strip() if payload.unit else None,
        visibility=payload.visibility,
        owner_label=(
            payload.owner_label.strip()
            if payload.owner_label and payload.owner_label.strip()
            else None
        ),
    )
    db.add(account)
    if payload.visibility == "restricted":
        db.flush()
        db.add(
            AccountAccessGrant(
                household_id=auth.household.id, account_id=account.id, user_id=auth.user.id
            )
        )
    _equity_account(db, auth, currency, minor_unit)
    if idempotency_key is not None:
        db.add(
            IdempotencyRecord(
                household_id=auth.household.id,
                operation="account.create",
                key=idempotency_key,
                request_hash=request_hash,
                resource_id=account.id,
            )
        )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="account.created",
            target_type="financial_account",
            target_id=account.id,
            metadata_json={"name": account.name, "kind": str(account.kind)},
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(409, "account_create_conflict", "Account creation conflicted") from exc
    return AccountResponse(
        id=account.id,
        name=account.name,
        kind=account.kind,
        currency=account.currency,
        visibility=account.visibility,
        minor_unit=account.minor_unit,
        unit=account.unit,
        owner_label=account.owner_label,
    )


def _valuation_response(account: FinancialAccount, valuation: AssetValuation) -> ValuationResponse:
    return ValuationResponse(
        id=valuation.id,
        account_id=account.id,
        value_atomic=valuation.value_atomic,
        currency=valuation.currency,
        minor_unit=account.minor_unit,
        quantity=valuation.quantity,
        unit=account.unit,
        effective_at=valuation.effective_at,
        source=valuation.source,
        created_at=valuation.created_at,
    )


@router.get("/accounts/{account_id}/valuations", response_model=list[ValuationResponse])
def list_valuations(
    account_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> list[ValuationResponse]:
    account = _account_for(db, auth, account_id)
    rows = db.scalars(
        select(AssetValuation)
        .where(
            AssetValuation.household_id == auth.household.id,
            AssetValuation.account_id == account.id,
        )
        .order_by(AssetValuation.effective_at.desc(), AssetValuation.created_at.desc())
    ).all()
    return [_valuation_response(account, row) for row in rows]


@router.post("/accounts/{account_id}/valuations", response_model=ValuationResponse, status_code=201)
def create_valuation(
    account_id: uuid.UUID,
    payload: ValuationCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> ValuationResponse:
    _ensure_writer(auth)
    request_hash = hashlib.sha256(
        f"{account_id}:{payload.model_dump_json(exclude_none=False)}".encode()
    ).hexdigest()
    replayed = _claim_idempotency(db, auth, "valuation.create", idempotency_key, request_hash)
    if replayed is not None:
        previous = db.get(AssetValuation, replayed)
        if previous is not None:
            account = _account_for(db, auth, account_id)
            return _valuation_response(account, previous)

    account = _account_for(db, auth, account_id)
    if account.kind not in {AccountKind.INVESTMENT, AccountKind.PHYSICAL_ASSET, AccountKind.OTHER}:
        raise ApiError(422, "not_valued_asset", "This account uses its ledger balance")
    if payload.quantity is not None and account.unit is None:
        raise ApiError(422, "asset_unit_required", "Set the asset unit before recording quantity")
    valuation = AssetValuation(
        household_id=auth.household.id,
        account_id=account.id,
        value_atomic=payload.value_atomic,
        currency=account.currency,
        quantity=payload.quantity,
        effective_at=payload.effective_at or utcnow(),
        source=payload.source.strip(),
        created_by_user_id=auth.user.id,
    )
    db.add(valuation)
    db.flush()
    db.add(
        IdempotencyRecord(
            household_id=auth.household.id,
            operation="valuation.create",
            key=idempotency_key or "",
            request_hash=request_hash,
            resource_id=valuation.id,
        )
    )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="asset.valued",
            target_type="asset_valuation",
            target_id=valuation.id,
            metadata_json={"account_id": str(account.id), "currency": account.currency},
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(409, "idempotency_key_conflict", "Idempotency key was reused") from exc
    return _valuation_response(account, valuation)


def _month_bounds(tz_name: str, month: str) -> tuple[datetime, datetime]:
    try:
        zone: tzinfo = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        zone = UTC
    year, month_number = map(int, month.split("-"))
    start_local = datetime(year, month_number, 1, tzinfo=zone)
    if month_number == 12:
        end_local = datetime(year + 1, 1, 1, tzinfo=zone)
    else:
        end_local = datetime(year, month_number + 1, 1, tzinfo=zone)
    return start_local.astimezone(UTC), end_local.astimezone(UTC)


def _filtered_transactions_query(
    db: Session,
    auth: AuthContext,
    *,
    account_id: uuid.UUID | None,
    category_id: uuid.UUID | None,
    transaction_type: str | None,
    q: str | None,
    month: str | None,
    date_from: datetime | None,
    date_to: datetime | None,
) -> Select[LedgerTransaction]:
    if account_id is not None:
        _account_for(db, auth, account_id, allow_archived=True)
    hidden_posting = exists(
        select(Posting.id)
        .join(FinancialAccount, FinancialAccount.id == Posting.account_id)
        .where(
            Posting.transaction_id == LedgerTransaction.id,
            FinancialAccount.kind != AccountKind.EQUITY,
            FinancialAccount.visibility == "restricted",
            ~_visible_account_filter(auth),
        )
    )
    query = select(LedgerTransaction).where(
        LedgerTransaction.household_id == auth.household.id,
        LedgerTransaction.status == TransactionStatus.POSTED,
        ~hidden_posting,
    )
    if account_id is not None:
        query = query.where(
            exists(
                select(Posting.id).where(
                    Posting.transaction_id == LedgerTransaction.id,
                    Posting.household_id == auth.household.id,
                    Posting.account_id == account_id,
                )
            )
        )
    if category_id is not None:
        query = query.where(LedgerTransaction.category_id == category_id)
    if transaction_type is not None:
        if transaction_type == "debt":
            query = query.where(
                LedgerTransaction.transaction_type.in_(
                    ["debt_payment", "debt_receipt", "debt_drawdown"]
                )
            )
        else:
            query = query.where(LedgerTransaction.transaction_type == transaction_type)
    if q is not None and q.strip():
        query = query.where(LedgerTransaction.description.ilike(f"%{q.strip()}%"))
    if month is not None:
        start_utc, end_utc = _month_bounds(auth.household.timezone, month)
        query = query.where(
            LedgerTransaction.occurred_at >= start_utc,
            LedgerTransaction.occurred_at < end_utc,
        )
    if date_from is not None:
        query = query.where(LedgerTransaction.occurred_at >= date_from)
    if date_to is not None:
        query = query.where(LedgerTransaction.occurred_at <= date_to)
    return query


def _compute_transaction_summary(
    db: Session,
    auth: AuthContext,
    tx_rows: list[LedgerTransaction],
    *,
    account_id: uuid.UUID | None,
) -> TransactionSummary:
    income: dict[str, int] = defaultdict(int)
    expense: dict[str, int] = defaultdict(int)
    if not tx_rows:
        return TransactionSummary(total_count=0)
    tx_ids = [t.id for t in tx_rows]
    tx_by_id = {t.id: t for t in tx_rows}
    posting_rows = db.execute(
        select(Posting, FinancialAccount.kind)
        .join(FinancialAccount, FinancialAccount.id == Posting.account_id)
        .where(
            Posting.household_id == auth.household.id,
            Posting.transaction_id.in_(tx_ids),
            FinancialAccount.kind != AccountKind.EQUITY,
        )
    ).all()
    for posting, _ in posting_rows:
        tx = tx_by_id.get(posting.transaction_id)
        if tx is None:
            continue
        if account_id is not None:
            if posting.account_id != account_id:
                continue
            if posting.amount_atomic > 0:
                income[posting.currency] += int(posting.amount_atomic)
            elif posting.amount_atomic < 0:
                expense[posting.currency] += abs(int(posting.amount_atomic))
        else:
            if tx.transaction_type in {"transfer", "opening_balance", "adjustment"}:
                continue
            if posting.amount_atomic > 0:
                income[posting.currency] += int(posting.amount_atomic)
            elif posting.amount_atomic < 0:
                expense[posting.currency] += abs(int(posting.amount_atomic))
    currencies = set(income.keys()) | set(expense.keys())
    net = {cur: income.get(cur, 0) - expense.get(cur, 0) for cur in currencies}
    return TransactionSummary(
        income_by_currency=dict(income),
        expense_by_currency=dict(expense),
        net_by_currency=net,
        total_count=len(tx_rows),
    )


@router.get("/transactions", response_model=TransactionList)
def list_transactions(
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    limit: Annotated[int, Query(ge=1, le=100)] = 50,
    cursor: Annotated[str | None, Query(max_length=300)] = None,
    account_id: uuid.UUID | None = None,
    category_id: uuid.UUID | None = None,
    transaction_type: Annotated[str | None, Query(max_length=32)] = None,
    q: Annotated[str | None, Query(max_length=120)] = None,
    month: Annotated[str | None, Query(pattern=r"^\d{4}-(0[1-9]|1[0-2])$")] = None,
    date_from: datetime | None = None,
    date_to: datetime | None = None,
) -> TransactionList:
    before_at: datetime | None = None
    before_id: uuid.UUID | None = None
    if cursor is not None:
        try:
            timestamp, identifier = base64.urlsafe_b64decode(cursor + "===").decode().split("|", 1)
            before_at = datetime.fromisoformat(timestamp)
            before_id = uuid.UUID(identifier)
        except (ValueError, UnicodeDecodeError, binascii.Error) as exc:
            raise ApiError(422, "invalid_cursor", "Transaction cursor is invalid") from exc

    base_query = _filtered_transactions_query(
        db,
        auth,
        account_id=account_id,
        category_id=category_id,
        transaction_type=transaction_type,
        q=q,
        month=month,
        date_from=date_from,
        date_to=date_to,
    )
    summary: TransactionSummary | None = None
    if cursor is None:
        all_matching = list(db.scalars(base_query))
        summary = _compute_transaction_summary(db, auth, all_matching, account_id=account_id)

    page_query = base_query
    if before_at is not None and before_id is not None:
        page_query = page_query.where(
            or_(
                LedgerTransaction.occurred_at < before_at,
                and_(LedgerTransaction.occurred_at == before_at, LedgerTransaction.id < before_id),
            )
        )
    rows = db.scalars(
        page_query.order_by(
            LedgerTransaction.occurred_at.desc(), LedgerTransaction.id.desc()
        ).limit(limit + 1)
    ).all()
    has_more = len(rows) > limit
    rows = rows[:limit]
    items = []
    for transaction in rows:
        postings = db.scalars(select(Posting).where(Posting.transaction_id == transaction.id)).all()
        if postings:
            items.append(_as_response(db, transaction, list(postings)))
    next_cursor = None
    if has_more and rows:
        token = f"{rows[-1].occurred_at.isoformat()}|{rows[-1].id}".encode()
        next_cursor = base64.urlsafe_b64encode(token).decode().rstrip("=")
    return TransactionList(items=items, next_cursor=next_cursor, summary=summary)


@router.get("/transactions/export", response_class=PlainTextResponse)
def export_transactions_csv(
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    account_id: uuid.UUID | None = None,
    category_id: uuid.UUID | None = None,
    transaction_type: Annotated[str | None, Query(max_length=32)] = None,
    q: Annotated[str | None, Query(max_length=120)] = None,
    month: Annotated[str | None, Query(pattern=r"^\d{4}-(0[1-9]|1[0-2])$")] = None,
    date_from: datetime | None = None,
    date_to: datetime | None = None,
) -> PlainTextResponse:
    base_query = _filtered_transactions_query(
        db,
        auth,
        account_id=account_id,
        category_id=category_id,
        transaction_type=transaction_type,
        q=q,
        month=month,
        date_from=date_from,
        date_to=date_to,
    )
    rows = db.scalars(
        base_query.order_by(
            LedgerTransaction.occurred_at.desc(), LedgerTransaction.id.desc()
        ).limit(5000)
    ).all()
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(
        [
            "Tanggal",
            "Jenis",
            "Keterangan",
            "Akun",
            "Akun Tujuan",
            "Kategori",
            "Nominal",
            "Mata Uang",
        ]
    )
    for tx in rows:
        postings = list(db.scalars(select(Posting).where(Posting.transaction_id == tx.id)))
        if not postings:
            continue
        item = _as_response(db, tx, postings)
        amount_display = (
            item.amount_atomic / (10**item.minor_unit)
            if item.minor_unit > 0
            else item.amount_atomic
        )
        writer.writerow(
            [
                item.occurred_at.isoformat(),
                item.transaction_type,
                item.description,
                item.account_name or "",
                item.destination_account_name or "",
                item.category_name or "",
                amount_display,
                item.currency,
            ]
        )
    filename = f"rumpun-transaksi-{month or 'semua'}.csv"
    return PlainTextResponse(
        content=buf.getvalue(),
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


@router.patch("/transactions/{transaction_id}", response_model=TransactionResponse)
def update_transaction(
    transaction_id: uuid.UUID,
    payload: TransactionUpdateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> TransactionResponse:
    _ensure_writer(auth)
    tx = db.scalar(
        select(LedgerTransaction).where(
            LedgerTransaction.id == transaction_id,
            LedgerTransaction.household_id == auth.household.id,
            LedgerTransaction.status == TransactionStatus.POSTED,
        )
    )
    if tx is None:
        raise ApiError(404, "transaction_not_found", "Transaction not found")
    if tx.transaction_type == "reversal":
        raise ApiError(422, "reversal_immutable", "Reversal entries cannot be edited")

    postings = list(db.scalars(select(Posting).where(Posting.transaction_id == tx.id)))
    if not postings:
        raise ApiError(422, "invalid_transaction", "Transaction has no postings")

    real_postings = []
    equity_postings = []
    for p in postings:
        acct = db.get(FinancialAccount, p.account_id)
        if acct is None:
            continue
        if acct.kind == AccountKind.EQUITY:
            equity_postings.append((p, acct))
        else:
            real_postings.append((p, acct))

    if payload.description is not None:
        tx.description = payload.description
    if payload.occurred_at is not None:
        tx.occurred_at = payload.occurred_at

    new_category: Category | None = None
    if payload.clear_category:
        tx.category_id = None
    elif payload.category_id is not None:
        if tx.transaction_type in {"transfer", "opening_balance", "adjustment"}:
            raise ApiError(422, "category_not_applicable", "This transaction type uses no category")
        expected_type = "income" if tx.transaction_type == "income" else "expense"
        cat = db.scalar(
            select(Category).where(
                Category.id == payload.category_id,
                Category.household_id == auth.household.id,
                Category.category_type == expected_type,
            )
        )
        if cat is None:
            raise ApiError(422, "invalid_category", "Choose a matching category in this household")
        tx.category_id = cat.id
        new_category = cat

    if payload.account_id is not None:
        if len(real_postings) != 1 or len(equity_postings) != 1:
            raise ApiError(
                422,
                "transfer_account_immutable",
                "Akun transfer tidak bisa diganti langsung; balikkan dan catat ulang.",
            )
        target_acct = _account_for(db, auth, payload.account_id)
        real_posting, old_acct = real_postings[0]
        if target_acct.currency != old_acct.currency:
            raise ApiError(
                422,
                "currency_mismatch",
                "Mata uang akun baru harus sama dengan mata uang transaksi",
            )
        real_posting.account_id = target_acct.id

    if payload.amount_atomic is not None:
        if len(real_postings) == 1 and len(equity_postings) == 1:
            real_posting, _ = real_postings[0]
            eq_posting, _ = equity_postings[0]
            sign = 1 if real_posting.amount_atomic >= 0 else -1
            real_posting.amount_atomic = sign * payload.amount_atomic
            eq_posting.amount_atomic = -sign * payload.amount_atomic
        elif len(real_postings) == 2 and not equity_postings:
            p1, _ = real_postings[0]
            p2, _ = real_postings[1]
            if p1.currency != p2.currency:
                raise ApiError(
                    422,
                    "cross_currency_amount_immutable",
                    "Nominal transfer beda mata uang tidak bisa diubah langsung",
                )
            sign1 = 1 if p1.amount_atomic >= 0 else -1
            p1.amount_atomic = sign1 * payload.amount_atomic
            p2.amount_atomic = -sign1 * payload.amount_atomic
        else:
            raise ApiError(
                422,
                "amount_edit_unsupported",
                "Transaksi ini tidak bisa diubah nominalnya secara langsung",
            )

    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="transaction.updated",
            target_type="ledger_transaction",
            target_id=tx.id,
            metadata_json={"description": tx.description, "category_id": str(tx.category_id)},
        )
    )
    if tx.transaction_type == "expense":
        cat_for_alert = new_category or (
            db.get(Category, tx.category_id) if tx.category_id else None
        )
        if cat_for_alert is not None:
            db.flush()
            queue_budget_alerts(db, auth.household, cat_for_alert, tx.occurred_at)
    db.commit()
    refreshed_postings = list(db.scalars(select(Posting).where(Posting.transaction_id == tx.id)))
    return _as_response(db, tx, refreshed_postings)


@router.post("/transactions", response_model=TransactionResponse, status_code=201)
def create_transaction(
    payload: TransactionCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> TransactionResponse:
    """Records income or an expense against one account.

    Retrying on a flaky phone connection must not post the money twice, so the
    Idempotency-Key is required rather than optional.
    """
    _ensure_writer(auth)
    request_hash = hashlib.sha256(payload.model_dump_json(exclude_none=False).encode()).hexdigest()
    replayed = _claim_idempotency(db, auth, "transaction.create", idempotency_key, request_hash)
    if replayed is not None:
        transaction = db.get(LedgerTransaction, replayed)
        if transaction is not None:
            postings = list(
                db.scalars(select(Posting).where(Posting.transaction_id == transaction.id))
            )
            return _as_response(db, transaction, postings)

    account = _account_for(db, auth, payload.account_id)
    if payload.currency and payload.currency != account.currency:
        raise ApiError(
            422,
            "currency_mismatch",
            "The amount currency must match the account currency",
        )
    currency = account.currency
    category = None
    if payload.transaction_type in {"expense", "income", "refund"}:
        category_type = "expense" if payload.transaction_type in {"expense", "refund"} else "income"
        category = (
            db.scalar(
                select(Category).where(
                    Category.id == payload.category_id, Category.household_id == auth.household.id
                )
            )
            if payload.category_id
            else db.scalar(
                select(Category).where(
                    Category.household_id == auth.household.id,
                    Category.category_type == category_type,
                    Category.name
                    == ("General expense" if category_type == "expense" else "General income"),
                )
            )
        )
        if category is None and payload.category_id is None:
            category = db.scalar(
                select(Category)
                .where(
                    Category.household_id == auth.household.id,
                    Category.category_type == category_type,
                )
                .order_by(Category.name)
            )
        if category is None or category.category_type != category_type:
            raise ApiError(
                422, "invalid_category", "Choose a category in this household for this transaction"
            )
    elif payload.category_id is not None:
        raise ApiError(
            422, "category_not_applicable", "This kind of transaction cannot have a category"
        )
    counterpart = _equity_account(db, auth, currency, account.minor_unit)

    # Income moves value into the account; an expense moves it out. The equity
    # side always takes the opposite sign so the pair nets to zero.
    direction = payload.direction or ("out" if payload.transaction_type == "expense" else "in")
    signed = payload.amount_atomic if direction == "in" else -payload.amount_atomic

    transaction = LedgerTransaction(
        household_id=auth.household.id,
        transaction_type=payload.transaction_type,
        category_id=category.id if category else None,
        status=TransactionStatus.POSTED,
        description=payload.description.strip(),
        occurred_at=payload.occurred_at or utcnow(),
        created_by_user_id=auth.user.id,
    )
    db.add(transaction)
    db.flush()
    postings = [
        Posting(
            household_id=auth.household.id,
            transaction_id=transaction.id,
            account_id=account.id,
            amount_atomic=signed,
            currency=currency,
        ),
        Posting(
            household_id=auth.household.id,
            transaction_id=transaction.id,
            account_id=counterpart.id,
            amount_atomic=-signed,
            currency=currency,
        ),
    ]
    db.add_all(postings)
    db.add(
        IdempotencyRecord(
            household_id=auth.household.id,
            operation="transaction.create",
            key=idempotency_key or "",
            request_hash=request_hash,
            resource_id=transaction.id,
        )
    )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="transaction.created",
            target_type="ledger_transaction",
            target_id=transaction.id,
            metadata_json={
                "amount_atomic": payload.amount_atomic,
                "currency": currency,
                "account_id": str(account.id),
            },
        )
    )
    if payload.transaction_type == "expense" and category is not None:
        db.flush()
        queue_budget_alerts(db, auth.household, category, transaction.occurred_at)
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        # Two devices racing the same key both passed the read above; the
        # unique index is what actually decides.
        raise ApiError(409, "idempotency_key_conflict", "Idempotency key was reused") from exc
    return _as_response(db, transaction, postings)


def _undo_debt_payment(db: Session, transaction_id: uuid.UUID) -> None:
    """A reversed payment no longer pays the debt down, so the debt reopens."""
    payment = db.scalar(
        select(DebtPayment).where(DebtPayment.ledger_transaction_id == transaction_id)
    )
    if payment is None:
        return
    debt = db.get(Debt, payment.debt_id)
    db.delete(payment)
    db.flush()
    if debt is None:
        return
    db.refresh(debt, attribute_names=["payments"])
    paid = sum(p.amount_atomic for p in debt.payments)
    debt.status = "settled" if paid >= debt.principal_atomic else "active"
    debt.updated_at = utcnow()


@router.post(
    "/transactions/{transaction_id}/reverse",
    response_model=TransactionResponse,
    status_code=201,
)
def reverse_transaction(
    transaction_id: uuid.UUID,
    payload: TransactionReverseRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> TransactionResponse:
    _ensure_writer(auth)
    request_hash = hashlib.sha256(
        f"{transaction_id}:{payload.model_dump_json()}".encode()
    ).hexdigest()
    replayed = _claim_idempotency(db, auth, "transaction.reverse", idempotency_key, request_hash)
    if replayed is not None:
        previous = db.get(LedgerTransaction, replayed)
        if previous is not None:
            previous_postings = list(
                db.scalars(select(Posting).where(Posting.transaction_id == previous.id))
            )
            return _as_response(db, previous, previous_postings)

    original = db.scalar(
        select(LedgerTransaction).where(
            LedgerTransaction.id == transaction_id,
            LedgerTransaction.household_id == auth.household.id,
            LedgerTransaction.status == TransactionStatus.POSTED,
        )
    )
    if original is None:
        raise ApiError(404, "transaction_not_found", "Transaction not found")
    if original.reverses_transaction_id is not None:
        raise ApiError(422, "reversal_cannot_be_reversed", "A reversal cannot be reversed")
    if (
        db.scalar(
            select(LedgerTransaction.id).where(
                LedgerTransaction.household_id == auth.household.id,
                LedgerTransaction.reverses_transaction_id == original.id,
            )
        )
        is not None
    ):
        raise ApiError(409, "transaction_already_reversed", "Transaction was already reversed")
    postings = list(db.scalars(select(Posting).where(Posting.transaction_id == original.id)))
    for posting in postings:
        _account_for(db, auth, posting.account_id)
    reversal = LedgerTransaction(
        household_id=auth.household.id,
        transaction_type="reversal",
        category_id=original.category_id,
        status=TransactionStatus.POSTED,
        description=payload.reason.strip(),
        occurred_at=utcnow(),
        created_by_user_id=auth.user.id,
        reverses_transaction_id=original.id,
    )
    db.add(reversal)
    db.flush()
    inverse = [
        Posting(
            household_id=auth.household.id,
            transaction_id=reversal.id,
            account_id=posting.account_id,
            amount_atomic=-posting.amount_atomic,
            currency=posting.currency,
        )
        for posting in postings
    ]
    db.add_all(inverse)
    _undo_debt_payment(db, original.id)
    db.add(
        IdempotencyRecord(
            household_id=auth.household.id,
            operation="transaction.reverse",
            key=idempotency_key or "",
            request_hash=request_hash,
            resource_id=reversal.id,
        )
    )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="transaction.reversed",
            target_type="ledger_transaction",
            target_id=original.id,
            metadata_json={"reversal_id": str(reversal.id)},
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(
            409, "transaction_already_reversed", "Transaction was already reversed"
        ) from exc
    return _as_response(db, reversal, inverse)


@router.post("/accounts/{account_id}/correct", response_model=TransactionResponse, status_code=201)
def correct_balance(
    account_id: uuid.UUID,
    payload: BalanceCorrectionRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> TransactionResponse:
    _ensure_writer(auth)
    request_hash = hashlib.sha256(f"{account_id}:{payload.model_dump_json()}".encode()).hexdigest()
    replayed = _claim_idempotency(db, auth, "account.correct", idempotency_key, request_hash)
    if replayed is not None:
        previous = db.get(LedgerTransaction, replayed)
        if previous is not None:
            return _as_response(db, previous, list(previous.postings))
    account = _account_for(db, auth, account_id)
    db.execute(
        select(FinancialAccount.id).where(FinancialAccount.id == account.id).with_for_update()
    ).first()
    if account.kind in {
        AccountKind.INVESTMENT,
        AccountKind.PHYSICAL_ASSET,
        AccountKind.OTHER,
        AccountKind.EQUITY,
    }:
        raise ApiError(422, "account_uses_valuation", "Record an asset value for this account")
    current = (
        db.scalar(
            select(func.coalesce(func.sum(Posting.amount_atomic), 0))
            .join(LedgerTransaction, LedgerTransaction.id == Posting.transaction_id)
            .where(
                Posting.account_id == account.id,
                LedgerTransaction.status == TransactionStatus.POSTED,
            )
        )
        or 0
    )
    delta = payload.balance_atomic - int(current)
    if delta == 0:
        raise ApiError(422, "balance_unchanged", "The account already has this balance")
    counterpart = _equity_account(db, auth, account.currency, account.minor_unit)
    transaction = LedgerTransaction(
        household_id=auth.household.id,
        transaction_type="adjustment",
        status=TransactionStatus.POSTED,
        description=payload.description.strip(),
        occurred_at=utcnow(),
        created_by_user_id=auth.user.id,
    )
    db.add(transaction)
    db.flush()
    postings = [
        Posting(
            household_id=auth.household.id,
            transaction_id=transaction.id,
            account_id=account.id,
            amount_atomic=delta,
            currency=account.currency,
        ),
        Posting(
            household_id=auth.household.id,
            transaction_id=transaction.id,
            account_id=counterpart.id,
            amount_atomic=-delta,
            currency=account.currency,
        ),
    ]
    db.add_all(postings)
    db.add(
        IdempotencyRecord(
            household_id=auth.household.id,
            operation="account.correct",
            key=idempotency_key or "",
            request_hash=request_hash,
            resource_id=transaction.id,
        )
    )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="account.corrected",
            target_type="ledger_transaction",
            target_id=transaction.id,
            metadata_json={"account_id": str(account.id), "balance_atomic": payload.balance_atomic},
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(
            409,
            "idempotency_key_conflict",
            "Balance changed while correcting; refresh and try again",
        ) from exc
    return _as_response(db, transaction, postings)


@router.post("/transfers", response_model=TransactionResponse, status_code=201)
def create_transfer(
    payload: TransferCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
) -> TransactionResponse:
    """Moves money between two accounts the household already owns.

    Net worth does not change, so no equity posting is involved.
    """
    _ensure_writer(auth)
    if payload.from_account_id == payload.to_account_id:
        raise ApiError(422, "same_account_transfer", "Choose two different accounts")

    request_hash = hashlib.sha256(payload.model_dump_json(exclude_none=False).encode()).hexdigest()
    replayed = _claim_idempotency(db, auth, "transfer.create", idempotency_key, request_hash)
    if replayed is not None:
        transaction = db.get(LedgerTransaction, replayed)
        if transaction is not None:
            postings = list(
                db.scalars(select(Posting).where(Posting.transaction_id == transaction.id))
            )
            return _as_response(db, transaction, postings)

    source = _account_for(db, auth, payload.from_account_id)
    target = _account_for(db, auth, payload.to_account_id)
    cross_currency = source.currency != target.currency
    if cross_currency and payload.destination_amount_atomic is None:
        raise ApiError(
            422,
            "destination_amount_required",
            "Enter the amount received in the destination currency",
        )
    if not cross_currency and payload.destination_amount_atomic not in (
        None,
        payload.amount_atomic,
    ):
        raise ApiError(
            422, "same_currency_amount_mismatch", "The amount received must equal the amount sent"
        )
    destination_amount = payload.destination_amount_atomic or payload.amount_atomic

    transaction = LedgerTransaction(
        household_id=auth.household.id,
        transaction_type="transfer",
        status=TransactionStatus.POSTED,
        description=payload.description.strip(),
        occurred_at=payload.occurred_at or utcnow(),
        created_by_user_id=auth.user.id,
    )
    db.add(transaction)
    db.flush()
    postings = [
        Posting(
            household_id=auth.household.id,
            transaction_id=transaction.id,
            account_id=source.id,
            amount_atomic=-payload.amount_atomic,
            currency=source.currency,
        ),
        Posting(
            household_id=auth.household.id,
            transaction_id=transaction.id,
            account_id=target.id,
            amount_atomic=destination_amount,
            currency=target.currency,
        ),
    ]
    if cross_currency:
        source_equity = _equity_account(db, auth, source.currency, source.minor_unit)
        target_equity = _equity_account(db, auth, target.currency, target.minor_unit)
        postings.extend(
            [
                Posting(
                    household_id=auth.household.id,
                    transaction_id=transaction.id,
                    account_id=source_equity.id,
                    amount_atomic=payload.amount_atomic,
                    currency=source.currency,
                ),
                Posting(
                    household_id=auth.household.id,
                    transaction_id=transaction.id,
                    account_id=target_equity.id,
                    amount_atomic=-destination_amount,
                    currency=target.currency,
                ),
            ]
        )
    db.add_all(postings)
    db.add(
        IdempotencyRecord(
            household_id=auth.household.id,
            operation="transfer.create",
            key=idempotency_key or "",
            request_hash=request_hash,
            resource_id=transaction.id,
        )
    )
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="transfer.created",
            target_type="ledger_transaction",
            target_id=transaction.id,
            metadata_json={
                "amount_atomic": payload.amount_atomic,
                "destination_amount_atomic": destination_amount,
                "destination_currency": target.currency,
                "from": str(source.id),
                "to": str(target.id),
            },
        )
    )
    try:
        db.commit()
    except IntegrityError as exc:
        db.rollback()
        raise ApiError(409, "idempotency_key_conflict", "Idempotency key was reused") from exc
    return _as_response(db, transaction, postings)
