import calendar
import uuid
from datetime import UTC, date, datetime, tzinfo
from typing import Annotated
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import APIRouter, Depends, Query
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from app.currency import default_minor_unit, normalize_currency
from app.database import get_db
from app.debt_models import Debt, DebtPayment
from app.errors import ApiError
from app.finance_extras_models import RecurringBill, RecurringBillPayment
from app.models import (
    AuditEvent,
    Category,
    FinancialAccount,
    LedgerTransaction,
    Posting,
    TransactionStatus,
    utcnow,
)
from app.push import queue_budget_alerts
from app.routers.transactions import _account_for, _ensure_writer, _equity_account
from app.schemas import (
    RecurringBillCreateRequest,
    RecurringBillListResponse,
    RecurringBillPayRequest,
    RecurringBillResponse,
    RecurringBillUpdateRequest,
)
from app.security import AuthContext, get_auth_context

router = APIRouter(prefix="/bills", tags=["recurring bills"])


def _household_zone(tz_name: str) -> tzinfo:
    try:
        return ZoneInfo(tz_name)
    except ZoneInfoNotFoundError:
        return UTC


def _default_month(tz_name: str) -> str:
    today = datetime.now(_household_zone(tz_name)).date()
    return f"{today.year:04d}-{today.month:02d}"


def _due_date_for(period_month: str, due_day: int) -> date:
    year, month = map(int, period_month.split("-"))
    last_day = calendar.monthrange(year, month)[1]
    return date(year, month, min(due_day, last_day))


def _serialize_bill(
    db: Session,
    bill: RecurringBill,
    period_month: str,
    today: date,
) -> RecurringBillResponse:
    payment = next((p for p in bill.payments if p.period_month == period_month), None)
    due_dt = _due_date_for(period_month, bill.due_day)
    days_until = (due_dt - today).days
    is_paid = payment is not None
    is_overdue = (not is_paid) and days_until < 0

    category = db.get(Category, bill.category_id) if bill.category_id else None
    account = db.get(FinancialAccount, bill.account_id) if bill.account_id else None
    debt = db.get(Debt, bill.debt_id) if bill.debt_id else None

    return RecurringBillResponse(
        id=bill.id,
        name=bill.name,
        amount_atomic=bill.amount_atomic,
        currency=bill.currency,
        minor_unit=bill.minor_unit,
        due_day=bill.due_day,
        due_date=due_dt.isoformat(),
        days_until_due=days_until,
        is_overdue=is_overdue,
        is_paid=is_paid,
        paid_at=payment.paid_at if payment else None,
        paid_amount_atomic=payment.amount_atomic if payment else None,
        period_month=period_month,
        category_id=bill.category_id,
        category_name=category.name if category else None,
        account_id=bill.account_id,
        account_name=account.name if account else None,
        debt_id=bill.debt_id,
        debt_name=debt.name if debt else None,
        remind_days_before=bill.remind_days_before,
        is_active=bill.is_active,
        note=bill.note,
    )


def _bill_for(db: Session, auth: AuthContext, bill_id: uuid.UUID) -> RecurringBill:
    bill = db.scalar(
        select(RecurringBill)
        .options(selectinload(RecurringBill.payments))
        .where(RecurringBill.id == bill_id, RecurringBill.household_id == auth.household.id)
    )
    if bill is None:
        raise ApiError(404, "bill_not_found", "Recurring bill not found")
    return bill


def _sync_debt_status(db: Session, debt: Debt) -> None:
    paid = int(
        db.scalar(
            select(func.coalesce(func.sum(DebtPayment.amount_atomic), 0)).where(
                DebtPayment.debt_id == debt.id
            )
        )
        or 0
    )
    debt.status = "settled" if paid >= debt.principal_atomic else "active"
    debt.updated_at = utcnow()


@router.get("", response_model=RecurringBillListResponse)
def list_bills(
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    month: Annotated[str | None, Query(pattern=r"^\d{4}-(0[1-9]|1[0-2])$")] = None,
    include_inactive: bool = False,
) -> RecurringBillListResponse:
    period = month or _default_month(auth.household.timezone)
    today = datetime.now(_household_zone(auth.household.timezone)).date()
    query = (
        select(RecurringBill)
        .options(selectinload(RecurringBill.payments))
        .where(RecurringBill.household_id == auth.household.id)
    )
    if not include_inactive:
        query = query.where(RecurringBill.is_active.is_(True))
    bills = db.scalars(query.order_by(RecurringBill.due_day, RecurringBill.name)).all()
    items = [_serialize_bill(db, b, period, today) for b in bills]
    currency = auth.household.base_currency
    total_due = sum(i.amount_atomic for i in items if i.is_active and i.currency == currency)
    total_paid = sum(
        (i.paid_amount_atomic or i.amount_atomic)
        for i in items
        if i.is_active and i.is_paid and i.currency == currency
    )
    remaining = sum(
        i.amount_atomic for i in items if i.is_active and not i.is_paid and i.currency == currency
    )
    unpaid_count = sum(1 for i in items if i.is_active and not i.is_paid)
    return RecurringBillListResponse(
        month=period,
        currency=currency,
        minor_unit=default_minor_unit(currency),
        total_due_atomic=total_due,
        total_paid_atomic=total_paid,
        remaining_atomic=remaining,
        unpaid_count=unpaid_count,
        items=items,
    )


@router.post("", response_model=RecurringBillResponse, status_code=201)
def create_bill(
    payload: RecurringBillCreateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> RecurringBillResponse:
    _ensure_writer(auth)
    currency = normalize_currency(payload.currency or auth.household.base_currency)
    minor_unit = (
        payload.minor_unit if payload.minor_unit is not None else default_minor_unit(currency)
    )
    if payload.account_id is not None:
        _account_for(db, auth, payload.account_id)
    if payload.category_id is not None:
        cat = db.scalar(
            select(Category).where(
                Category.id == payload.category_id,
                Category.household_id == auth.household.id,
            )
        )
        if cat is None:
            raise ApiError(404, "category_not_found", "Category not found")
    if payload.debt_id is not None:
        debt = db.scalar(
            select(Debt).where(Debt.id == payload.debt_id, Debt.household_id == auth.household.id)
        )
        if debt is None:
            raise ApiError(404, "debt_not_found", "Debt not found")

    bill = RecurringBill(
        household_id=auth.household.id,
        name=payload.name,
        amount_atomic=payload.amount_atomic,
        currency=currency,
        minor_unit=minor_unit,
        due_day=payload.due_day,
        category_id=payload.category_id,
        account_id=payload.account_id,
        debt_id=payload.debt_id,
        remind_days_before=payload.remind_days_before,
        note=payload.note.strip() if payload.note else None,
        created_by_user_id=auth.user.id,
    )
    db.add(bill)
    db.commit()
    db.refresh(bill)
    bill = _bill_for(db, auth, bill.id)
    period = _default_month(auth.household.timezone)
    today = datetime.now(_household_zone(auth.household.timezone)).date()
    return _serialize_bill(db, bill, period, today)


@router.patch("/{bill_id}", response_model=RecurringBillResponse)
def update_bill(
    bill_id: uuid.UUID,
    payload: RecurringBillUpdateRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> RecurringBillResponse:
    _ensure_writer(auth)
    bill = _bill_for(db, auth, bill_id)
    if payload.name is not None:
        bill.name = payload.name
    if payload.amount_atomic is not None:
        bill.amount_atomic = payload.amount_atomic
    if payload.due_day is not None:
        bill.due_day = payload.due_day
    if payload.clear_category:
        bill.category_id = None
    elif payload.category_id is not None:
        cat = db.scalar(
            select(Category).where(
                Category.id == payload.category_id,
                Category.household_id == auth.household.id,
            )
        )
        if cat is None:
            raise ApiError(404, "category_not_found", "Category not found")
        bill.category_id = cat.id
    if payload.clear_account:
        bill.account_id = None
    elif payload.account_id is not None:
        _account_for(db, auth, payload.account_id)
        bill.account_id = payload.account_id
    if payload.clear_debt:
        bill.debt_id = None
    elif payload.debt_id is not None:
        debt = db.scalar(
            select(Debt).where(Debt.id == payload.debt_id, Debt.household_id == auth.household.id)
        )
        if debt is None:
            raise ApiError(404, "debt_not_found", "Debt not found")
        bill.debt_id = debt.id
    if payload.remind_days_before is not None:
        bill.remind_days_before = payload.remind_days_before
    if payload.is_active is not None:
        bill.is_active = payload.is_active
    if payload.note is not None:
        bill.note = payload.note.strip() or None
    bill.updated_at = utcnow()
    db.commit()
    bill = _bill_for(db, auth, bill.id)
    period = _default_month(auth.household.timezone)
    today = datetime.now(_household_zone(auth.household.timezone)).date()
    return _serialize_bill(db, bill, period, today)


@router.delete("/{bill_id}", status_code=204)
def delete_bill(
    bill_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> None:
    _ensure_writer(auth)
    bill = _bill_for(db, auth, bill_id)
    db.delete(bill)
    db.commit()


@router.post("/{bill_id}/pay", response_model=RecurringBillResponse)
def pay_bill(
    bill_id: uuid.UUID,
    payload: RecurringBillPayRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> RecurringBillResponse:
    _ensure_writer(auth)
    bill = _bill_for(db, auth, bill_id)
    period = payload.month or _default_month(auth.household.timezone)
    existing = next((p for p in bill.payments if p.period_month == period), None)
    if existing is not None:
        raise ApiError(409, "bill_already_paid", "Tagihan bulan ini sudah dibayar")

    amount = payload.amount_atomic or bill.amount_atomic
    account_id = payload.account_id or bill.account_id
    occurred_at = payload.occurred_at or utcnow()

    tx_id: uuid.UUID | None = None
    debt_payment_id: uuid.UUID | None = None

    if payload.record_transaction and account_id is not None:
        account = _account_for(db, auth, account_id)
        if account.currency != bill.currency:
            raise ApiError(
                422,
                "currency_mismatch",
                "Mata uang akun harus sama dengan mata uang tagihan",
            )
        equity = _equity_account(db, auth, account.currency, account.minor_unit)
        linked_debt = db.get(Debt, bill.debt_id) if bill.debt_id else None
        tx_type = "debt_payment" if linked_debt is not None else "expense"
        tx_category_id = None if linked_debt is not None else bill.category_id
        tx = LedgerTransaction(
            household_id=auth.household.id,
            transaction_type=tx_type,
            category_id=tx_category_id,
            status=TransactionStatus.POSTED,
            description=bill.name,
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
                    amount_atomic=-amount,
                    currency=account.currency,
                ),
                Posting(
                    household_id=auth.household.id,
                    transaction_id=tx.id,
                    account_id=equity.id,
                    amount_atomic=amount,
                    currency=account.currency,
                ),
            ]
        )
        tx_id = tx.id

        if linked_debt is not None:
            dp = DebtPayment(
                household_id=auth.household.id,
                debt_id=linked_debt.id,
                amount_atomic=amount,
                occurred_at=occurred_at,
                note=f"Tagihan rutin: {bill.name}",
                ledger_transaction_id=tx.id,
                created_by_user_id=auth.user.id,
            )
            db.add(dp)
            db.flush()
            debt_payment_id = dp.id
            _sync_debt_status(db, linked_debt)
        elif tx_category_id is not None:
            category = db.get(Category, tx_category_id)
            if category is not None:
                queue_budget_alerts(db, auth.household, category, occurred_at)
    elif bill.debt_id is not None:
        linked_debt = db.get(Debt, bill.debt_id)
        if linked_debt is not None:
            dp = DebtPayment(
                household_id=auth.household.id,
                debt_id=linked_debt.id,
                amount_atomic=amount,
                occurred_at=occurred_at,
                note=f"Tagihan rutin: {bill.name}",
                ledger_transaction_id=None,
                created_by_user_id=auth.user.id,
            )
            db.add(dp)
            db.flush()
            debt_payment_id = dp.id
            _sync_debt_status(db, linked_debt)

    payment = RecurringBillPayment(
        household_id=auth.household.id,
        bill_id=bill.id,
        period_month=period,
        amount_atomic=amount,
        paid_at=occurred_at,
        ledger_transaction_id=tx_id,
        debt_payment_id=debt_payment_id,
        created_by_user_id=auth.user.id,
    )
    db.add(payment)
    db.add(
        AuditEvent(
            household_id=auth.household.id,
            actor_user_id=auth.user.id,
            event_type="bill.paid",
            target_type="recurring_bill",
            target_id=bill.id,
            metadata_json={"period": period, "amount_atomic": amount},
        )
    )
    db.commit()
    db.expire(bill, ["payments"])
    bill = _bill_for(db, auth, bill.id)
    today = datetime.now(_household_zone(auth.household.timezone)).date()
    return _serialize_bill(db, bill, period, today)


@router.delete("/{bill_id}/pay", response_model=RecurringBillResponse)
def unpay_bill(
    bill_id: uuid.UUID,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
    month: Annotated[str | None, Query(pattern=r"^\d{4}-(0[1-9]|1[0-2])$")] = None,
) -> RecurringBillResponse:
    _ensure_writer(auth)
    bill = _bill_for(db, auth, bill_id)
    period = month or _default_month(auth.household.timezone)
    payment = next((p for p in bill.payments if p.period_month == period), None)
    if payment is None:
        raise ApiError(404, "bill_payment_not_found", "Belum ada pembayaran untuk bulan ini")
    if payment.debt_payment_id is not None:
        dp = db.get(DebtPayment, payment.debt_payment_id)
        if dp is not None:
            debt = db.get(Debt, dp.debt_id)
            db.delete(dp)
            db.flush()
            if debt is not None:
                _sync_debt_status(db, debt)
    db.delete(payment)
    db.commit()
    db.expire(bill, ["payments"])
    bill = _bill_for(db, auth, bill.id)
    today = datetime.now(_household_zone(auth.household.timezone)).date()
    return _serialize_bill(db, bill, period, today)
