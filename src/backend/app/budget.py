"""Budget arithmetic shared by the API, the weekly review, and the alerts.

Everything counts the same spending: posted expenses minus refunds from
household-visible accounts in the base currency. Entries that were later
reversed are left out. Restricted accounts are excluded for everyone, so two
people looking at the same budget always see the same number.
"""

import calendar
import uuid
from collections import defaultdict
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta, tzinfo
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from sqlalchemy import ColumnElement, exists, func, select
from sqlalchemy.orm import Session, aliased

from app.budget_models import BudgetPlan, BudgetPot, BudgetPotCategory
from app.models import (
    AccountKind,
    FinancialAccount,
    Household,
    LedgerTransaction,
    Posting,
    TransactionStatus,
)

NEAR_PERCENT = 90


@dataclass(frozen=True)
class Spend:
    transaction_id: uuid.UUID
    day: date
    amount: int
    category_id: uuid.UUID | None
    description: str


@dataclass(frozen=True)
class Budget:
    plan: BudgetPlan
    pots: list[BudgetPot]
    pot_by_category: dict[uuid.UUID, uuid.UUID]

    @property
    def catch_all(self) -> BudgetPot:
        return next(pot for pot in self.pots if pot.is_catch_all)

    def pot_for(self, category_id: uuid.UUID | None) -> uuid.UUID:
        if category_id is not None and category_id in self.pot_by_category:
            return self.pot_by_category[category_id]
        return self.catch_all.id

    def by_pot(self, spends: Iterable[Spend]) -> dict[uuid.UUID, int]:
        totals: dict[uuid.UUID, int] = defaultdict(int)
        for spend in spends:
            totals[self.pot_for(spend.category_id)] += spend.amount
        return totals


def household_zone(household: Household) -> tzinfo:
    try:
        return ZoneInfo(household.timezone)
    except ZoneInfoNotFoundError:
        return UTC


def household_today(household: Household) -> date:
    return datetime.now(household_zone(household)).date()


def month_start(day: date) -> date:
    return day.replace(day=1)


def month_end(day: date) -> date:
    return day.replace(day=calendar.monthrange(day.year, day.month)[1])


def month_key(day: date) -> str:
    return f"{day.year:04d}-{day.month:02d}"


def share_for_days(monthly: int, first: date, last: date) -> int:
    """The part of a monthly amount that belongs to first..last, inclusive.

    Each day carries its own month's length, so a week across a month boundary
    is split fairly.
    """
    total = 0.0
    day = first
    while day <= last:
        total += monthly / calendar.monthrange(day.year, day.month)[1]
        day += timedelta(days=1)
    return round(total)


def load_budget(db: Session, household_id: uuid.UUID) -> Budget | None:
    plan = db.get(BudgetPlan, household_id)
    if plan is None:
        return None
    pots = list(
        db.scalars(
            select(BudgetPot)
            .where(BudgetPot.household_id == household_id)
            .order_by(BudgetPot.position, BudgetPot.name)
        )
    )
    links = db.scalars(
        select(BudgetPotCategory).where(BudgetPotCategory.pot_id.in_([pot.id for pot in pots]))
    )
    return Budget(plan, pots, {link.category_id: link.pot_id for link in links})


def load_spending(db: Session, household: Household, first: date, last: date) -> list[Spend]:
    """Spending on first..last in the household's own calendar, oldest first.

    A refund is a negative spend, so it gives budget back.
    """
    zone = household_zone(household)
    rows = db.execute(
        select(
            LedgerTransaction.id,
            LedgerTransaction.occurred_at,
            Posting.amount_atomic,
            LedgerTransaction.category_id,
            LedgerTransaction.description,
        )
        .join(Posting, Posting.transaction_id == LedgerTransaction.id)
        .join(FinancialAccount, FinancialAccount.id == Posting.account_id)
        .where(
            *_spending_filters(household, zone, first, last),
            Posting.currency == household.base_currency,
        )
        .order_by(LedgerTransaction.occurred_at, LedgerTransaction.id)
    ).all()
    return [
        Spend(tx_id, _as_utc(at).astimezone(zone).date(), -int(amount), category_id, description)
        for tx_id, at, amount, category_id, description in rows
    ]


def other_currency_spending(
    db: Session, household: Household, first: date, last: date
) -> dict[str, int]:
    """Spending the budget cannot include, because no exchange rate is recorded."""
    rows = db.execute(
        select(Posting.currency, func.sum(-Posting.amount_atomic))
        .join(LedgerTransaction, LedgerTransaction.id == Posting.transaction_id)
        .join(FinancialAccount, FinancialAccount.id == Posting.account_id)
        .where(
            *_spending_filters(household, household_zone(household), first, last),
            Posting.currency != household.base_currency,
        )
        .group_by(Posting.currency)
    ).all()
    return {currency: int(total) for currency, total in rows if total > 0}


def _as_utc(moment: datetime) -> datetime:
    return moment if moment.tzinfo else moment.replace(tzinfo=UTC)


def _spending_filters(
    household: Household, zone: tzinfo, first: date, last: date
) -> list[ColumnElement[bool]]:
    begins = datetime.combine(first, time.min, tzinfo=zone).astimezone(UTC)
    ends = datetime.combine(last + timedelta(days=1), time.min, tzinfo=zone).astimezone(UTC)
    reversal = aliased(LedgerTransaction)
    return [
        LedgerTransaction.household_id == household.id,
        LedgerTransaction.status == TransactionStatus.POSTED,
        LedgerTransaction.transaction_type.in_(["expense", "refund"]),
        LedgerTransaction.occurred_at >= begins,
        LedgerTransaction.occurred_at < ends,
        FinancialAccount.kind != AccountKind.EQUITY,
        FinancialAccount.visibility == "household",
        ~exists(
            select(reversal.id).where(
                reversal.reverses_transaction_id == LedgerTransaction.id,
                reversal.status == TransactionStatus.POSTED,
            )
        ),
    ]
