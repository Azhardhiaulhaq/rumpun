"""Queue budget pushes from the current ledger.

The push worker calls this every cycle instead of each endpoint that records
money. Editing an amount, moving a transaction to another category, and
lowering a limit can all cross a threshold, and checking the ledger itself
catches every one of them.
"""

import uuid
from datetime import datetime, timedelta

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.budget import (
    NEAR_PERCENT,
    Budget,
    household_today,
    household_zone,
    load_budget,
    load_spending,
    month_end,
    month_key,
    month_start,
    share_for_days,
)
from app.budget_models import BudgetAlert, BudgetPlan
from app.models import Household, Membership, User
from app.push import queue_notification

BUDGET_KIND = "budget_alert"
WEEKLY_KIND = "weekly_budget"
# Late enough that nobody is woken by a summary of last week.
WEEKLY_HOUR = 8


def queue_budget_notifications(db: Session) -> None:
    for household in db.scalars(
        select(Household).join(BudgetPlan, BudgetPlan.household_id == Household.id)
    ).all():
        budget = load_budget(db, household.id)
        if budget is None:
            continue
        queue_threshold_alerts(db, household, budget)
        queue_weekly_review(db, household, budget)
        db.commit()


def _members(db: Session, household_id: uuid.UUID) -> list[uuid.UUID]:
    return list(
        db.scalars(
            select(Membership.user_id)
            .join(User, User.id == Membership.user_id)
            .where(Membership.household_id == household_id, User.is_active.is_(True))
        )
    )


def queue_threshold_alerts(db: Session, household: Household, budget: Budget) -> None:
    today = household_today(household)
    month = month_key(today)
    spends = load_spending(db, household, month_start(today), month_end(today))
    by_pot = budget.by_pot(spends)

    scopes = [
        ("total", None, sum(s.amount for s in spends), budget.plan.monthly_limit_atomic),
        *((str(pot.id), pot.name, by_pot.get(pot.id, 0), pot.limit_atomic) for pot in budget.pots),
    ]
    announced = {
        (scope, level, limit)
        for scope, level, limit in db.execute(
            select(BudgetAlert.scope, BudgetAlert.level, BudgetAlert.limit_atomic).where(
                BudgetAlert.household_id == household.id, BudgetAlert.month == month
            )
        )
    }
    over: list[tuple[str | None, int]] = []
    near: list[tuple[str | None, int]] = []
    marker: uuid.UUID | None = None
    for scope, name, spent, limit in scopes:
        percent = spent * 100 // limit
        if percent < NEAR_PERCENT:
            continue
        level = "over" if spent >= limit else "near"
        if (scope, level, limit) in announced or (scope, "over", limit) in announced:
            continue
        alert = BudgetAlert(
            household_id=household.id, scope=scope, month=month, level=level, limit_atomic=limit
        )
        db.add(alert)
        db.flush()
        marker = marker or alert.id
        (over if level == "over" else near).append((name, percent))
    if marker is None:
        return

    title, body = _message(over, near)
    for user_id in _members(db, household.id):
        queue_notification(
            db,
            key=f"budget:{marker}:{user_id}",
            user_id=user_id,
            household_id=household.id,
            kind=BUDGET_KIND,
            title=title,
            body=body,
            data={"kind": BUDGET_KIND},
        )


def _message(
    over: list[tuple[str | None, int]], near: list[tuple[str | None, int]]
) -> tuple[str, str]:
    """One push for everything that crossed a limit since the last cycle."""
    total_over = next((percent for name, percent in over if name is None), None)
    total_near = next((percent for name, percent in near if name is None), None)
    pots_over = [(name, percent) for name, percent in over if name is not None]
    pots_near = [(name, percent) for name, percent in near if name is not None]

    if total_over is not None:
        title = "Anggaran bulan ini habis"
        body = f"Pengeluaran rumah sudah {total_over}% dari batas bulan ini."
        if pots_over:
            body += f" Pos yang mencapai batas: {_names(pots_over)}."
        return title, body
    if pots_over:
        if len(pots_over) == 1:
            name, percent = pots_over[0]
            title = f"Anggaran {name} habis"
            body = f"Sudah terpakai {percent}% dari batas bulan ini."
        else:
            title = f"{len(pots_over)} pos anggaran habis"
            body = f"Mencapai batas: {_names(pots_over)}."
        if total_near is not None:
            body += f" Total pengeluaran rumah sudah {total_near}%."
        return title, body
    if total_near is not None:
        return (
            "Anggaran bulan ini hampir habis",
            f"Pengeluaran rumah sudah {total_near}% dari batas bulan ini.",
        )
    if len(pots_near) == 1:
        name, percent = pots_near[0]
        return f"Anggaran {name} hampir habis", f"Sudah terpakai {percent}% dari batas bulan ini."
    return f"{len(pots_near)} pos hampir habis", f"Mendekati batas: {_names(pots_near)}."


def _names(pots: list[tuple[str, int]]) -> str:
    names = [name for name, _ in sorted(pots, key=lambda pot: -pot[1])]
    if len(names) <= 3:
        return ", ".join(names)
    return f"{', '.join(names[:3])}, dan {len(names) - 3} lainnya"


def queue_weekly_review(db: Session, household: Household, budget: Budget) -> None:
    """On Monday morning, invite the household to look back at last week."""
    now = datetime.now(household_zone(household))
    if now.weekday() != 0 or now.hour < WEEKLY_HOUR:
        return
    last = now.date() - timedelta(days=1)
    first = last - timedelta(days=6)
    spent = sum(s.amount for s in load_spending(db, household, first, last))
    share = max(1, share_for_days(budget.plan.monthly_limit_atomic, first, last))
    body = (
        f"Belanja minggu lalu {spent * 100 // share}% dari jatah. "
        "Lihat apa yang berjalan baik dan apa yang perlu dijaga."
    )
    for user_id in _members(db, household.id):
        queue_notification(
            db,
            key=f"weekly_budget:{household.id}:{first.isoformat()}:{user_id}",
            user_id=user_id,
            household_id=household.id,
            kind=WEEKLY_KIND,
            title="Evaluasi mingguan siap",
            body=body,
            data={"kind": WEEKLY_KIND, "week_start": first.isoformat()},
        )
