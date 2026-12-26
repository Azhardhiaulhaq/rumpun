"""Turn one week of spending into something a household can talk about.

Every sentence is derived from the ledger, so the same week always reads the
same. Texts are Indonesian because they are shown and exported as they are.
"""

import uuid
from dataclasses import asdict, dataclass
from datetime import date, timedelta
from statistics import median
from typing import Any

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.budget import (
    NEAR_PERCENT,
    Budget,
    Spend,
    household_today,
    load_spending,
    month_end,
    month_key,
    month_start,
    other_currency_spending,
    share_for_days,
)
from app.budget_models import BudgetPot
from app.currency import default_minor_unit
from app.finance_extras_models import RecurringBill, RecurringBillPayment
from app.models import CandidateState, Household, TransactionCandidate

BASELINE_WEEKS = 4
MAX_FINDINGS = 5
TOP_TRANSACTIONS = 5
# A pot has to clear its weekly share by this much before it is worth raising.
FAST_PERCENT = 125
SAVED_PERCENT = 80

_MONTHS = ("Jan", "Feb", "Mar", "Apr", "Mei", "Jun", "Jul", "Agu", "Sep", "Okt", "Nov", "Des")
_DAYS = ("Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu", "Minggu")


@dataclass(frozen=True)
class Finding:
    code: str
    title: str
    detail: str
    pot_id: str | None = None


@dataclass
class PotWeek:
    pot: BudgetPot
    week: int
    expected: int
    share: int
    previous: int
    baseline: int
    month: int
    top: Spend | None

    @property
    def status(self) -> str:
        if self.pot.kind == "goal":
            return "reached" if self.month >= self.pot.limit_atomic else "ok"
        if self.month >= self.pot.limit_atomic:
            return "over"
        if self.month * 100 >= self.pot.limit_atomic * NEAR_PERCENT:
            return "near"
        if self.pot.kind == "daily" and self.week * 100 > self.share * FAST_PERCENT:
            return "fast"
        return "ok"


class Rupiah:
    def __init__(self, currency: str) -> None:
        self.symbol = "Rp" if currency == "IDR" else currency
        self.scale = 10 ** default_minor_unit(currency)

    def __call__(self, atomic: int) -> str:
        whole = f"{abs(atomic) // self.scale:,}".replace(",", ".")
        # No-break space: an amount split over two lines is hard to read.
        return f"{'−' if atomic < 0 else ''}{self.symbol}\u00a0{whole}"


def day_label(day: date) -> str:
    return f"{day.day} {_MONTHS[day.month - 1]}"


def week_label(first: date, last: date) -> str:
    begins = str(first.day) if first.month == last.month else day_label(first)
    return f"{begins}–{day_label(last)} {last.year}"


def _join(parts: list[str]) -> str:
    return parts[0] if len(parts) == 1 else f"{', '.join(parts[:-1])} dan {parts[-1]}"


def monday_of(day: date) -> date:
    return day - timedelta(days=day.weekday())


def weekly_review(
    db: Session, household: Household, budget: Budget, week_of: date
) -> dict[str, Any]:
    today = household_today(household)
    first = monday_of(week_of)
    last = first + timedelta(days=6)
    complete = last < today
    as_of = min(last, today)

    history_from = min(first - timedelta(weeks=BASELINE_WEEKS), month_start(as_of))
    spends = load_spending(db, household, history_from, as_of)
    week = [s for s in spends if s.day >= first]
    previous = _between(spends, first - timedelta(days=7), first - timedelta(days=1))
    # The first weeks of a household have no history. Averaging in empty weeks
    # would make ordinary spending look like a jump.
    earliest = min((s.day for s in spends), default=first)
    baseline_weeks = [
        rows
        for n in range(1, BASELINE_WEEKS + 1)
        if first - timedelta(weeks=n) >= monday_of(earliest)
        for rows in [
            _between(spends, first - timedelta(weeks=n), first - timedelta(weeks=n - 1, days=1))
        ]
    ]
    month = _between(spends, month_start(as_of), as_of)

    cap = budget.plan.monthly_limit_atomic
    spent = _total(week)
    share = share_for_days(cap, first, last)
    expected = share_for_days(cap, first, as_of)
    month_spent = _total(month)
    # The median, because one rent payment or gold purchase would lift a mean
    # so far that every ordinary week looked thrifty.
    usual = round(median(_total(rows) for rows in baseline_weeks)) if baseline_weeks else None

    pots = _pot_weeks(budget, week, previous, baseline_weeks, month, first, last, as_of)
    money = Rupiah(household.base_currency)
    facts = _Facts(
        db=db,
        household=household,
        budget=budget,
        money=money,
        first=first,
        last=last,
        as_of=as_of,
        today=today,
        complete=complete,
        spent=spent,
        share=share,
        expected=expected,
        previous=_total(previous) if previous else None,
        month_spent=month_spent,
        week=week,
        pots=pots,
    )
    verdict = _verdict(facts)
    return {
        "week_start": first.isoformat(),
        "week_end": last.isoformat(),
        "as_of": as_of.isoformat(),
        "label": week_label(first, last),
        "complete": complete,
        "has_next": last < today,
        "currency": household.base_currency,
        "minor_unit": default_minor_unit(household.base_currency),
        "verdict": verdict,
        "headline": _headline(facts, verdict),
        "spent_atomic": spent,
        "share_atomic": share,
        "expected_atomic": expected,
        "previous_spent_atomic": facts.previous,
        "usual_spent_atomic": usual,
        "month": month_key(as_of),
        "month_spent_atomic": month_spent,
        "month_limit_atomic": cap,
        "days": [
            {
                "date": day.isoformat(),
                "label": _DAYS[day.weekday()][:3],
                "spent_atomic": _total([s for s in week if s.day == day]),
                "future": day > today,
            }
            for day in (first + timedelta(days=n) for n in range(7))
        ],
        "pots": [
            {
                "id": str(p.pot.id),
                "name": p.pot.name,
                "kind": p.pot.kind,
                "spent_atomic": p.week,
                "share_atomic": p.share,
                "previous_spent_atomic": p.previous,
                "month_spent_atomic": p.month,
                "month_limit_atomic": p.pot.limit_atomic,
                "status": p.status,
            }
            for p in pots
        ],
        "top_transactions": [
            {
                "id": str(s.transaction_id),
                "date": s.day.isoformat(),
                "description": s.description,
                "pot_name": next(
                    p.pot.name for p in pots if p.pot.id == budget.pot_for(s.category_id)
                ),
                "amount_atomic": s.amount,
            }
            for s in sorted(week, key=lambda s: -s.amount)[:TOP_TRANSACTIONS]
            if s.amount > 0
        ],
        "went_well": [asdict(f) for f in _went_well(facts)[:MAX_FINDINGS]],
        "went_wrong": [asdict(f) for f in _went_wrong(facts)[:MAX_FINDINGS]],
        "watch": [asdict(f) for f in _watch(facts)[: MAX_FINDINGS + 2]],
        "other_currencies": [
            {
                "currency": currency,
                "minor_unit": default_minor_unit(currency),
                "spent_atomic": total,
            }
            for currency, total in sorted(
                other_currency_spending(db, household, first, as_of).items()
            )
        ],
    }


@dataclass
class _Facts:
    db: Session
    household: Household
    budget: Budget
    money: Rupiah
    first: date
    last: date
    as_of: date
    today: date
    complete: bool
    spent: int
    share: int
    expected: int
    previous: int | None
    month_spent: int
    week: list[Spend]
    pots: list[PotWeek]

    @property
    def cap(self) -> int:
        return self.budget.plan.monthly_limit_atomic

    @property
    def days_left(self) -> int:
        """Days of the budget month still to come after this week's last counted day."""
        return (month_end(self.as_of) - self.as_of).days

    @property
    def is_latest(self) -> bool:
        """The current week or the one just finished: advice can still be acted on."""
        return self.last >= self.today - timedelta(days=7)


def _between(spends: list[Spend], first: date, last: date) -> list[Spend]:
    return [s for s in spends if first <= s.day <= last]


def _total(spends: list[Spend]) -> int:
    return sum(s.amount for s in spends)


def _pot_weeks(
    budget: Budget,
    week: list[Spend],
    previous: list[Spend],
    baseline_weeks: list[list[Spend]],
    month: list[Spend],
    first: date,
    last: date,
    as_of: date,
) -> list[PotWeek]:
    week_by_pot = budget.by_pot(week)
    previous_by_pot = budget.by_pot(previous)
    month_by_pot = budget.by_pot(month)
    baseline_by_pot = [budget.by_pot(rows) for rows in baseline_weeks]
    top: dict[uuid.UUID, Spend] = {}
    for spend in week:
        pot_id = budget.pot_for(spend.category_id)
        if spend.amount > 0 and (pot_id not in top or spend.amount > top[pot_id].amount):
            top[pot_id] = spend
    return [
        PotWeek(
            pot=pot,
            week=week_by_pot.get(pot.id, 0),
            expected=share_for_days(pot.limit_atomic, first, as_of),
            share=share_for_days(pot.limit_atomic, first, last),
            previous=previous_by_pot.get(pot.id, 0),
            baseline=(
                round(median(b.get(pot.id, 0) for b in baseline_by_pot)) if baseline_by_pot else 0
            ),
            month=month_by_pot.get(pot.id, 0),
            top=top.get(pot.id),
        )
        for pot in budget.pots
    ]


def _verdict(f: _Facts) -> str:
    if f.month_spent >= f.cap or f.spent > f.share:
        return "over"
    if f.spent > f.expected or any(p.status in {"over", "near", "fast"} for p in f.pots):
        return "watch"
    return "good"


def _headline(f: _Facts, verdict: str) -> str:
    money = f.money
    if f.month_spent >= f.cap:
        return (
            f"Anggaran {_MONTHS[f.as_of.month - 1]} sudah lewat {money(f.month_spent - f.cap)}."
            if f.month_spent > f.cap
            else f"Anggaran {_MONTHS[f.as_of.month - 1]} sudah terpakai semua."
        )
    if f.spent > f.share:
        return f"Belanja minggu ini {money(f.spent - f.share)} di atas jatah."
    if not f.complete:
        if f.spent > f.expected:
            return f"Sampai hari ini {money(f.spent - f.expected)} lebih cepat dari jatah."
        return f"Masih ada {money(f.share - f.spent)} dari jatah minggu ini."
    if verdict == "watch":
        return f"Total aman, hemat {money(f.share - f.spent)}, tapi ada pos yang perlu dijaga."
    return f"Minggu yang rapi, hemat {money(f.share - f.spent)} dari jatah."


def _went_well(f: _Facts) -> list[Finding]:
    money = f.money
    found: list[Finding] = []
    if f.spent <= f.expected:
        period = "minggu ini" if f.complete else "sampai hari ini"
        found.append(
            Finding(
                "under_share",
                "Total belanja di bawah jatah",
                f"Terpakai {money(f.spent)} dari jatah {money(f.expected)} {period}.",
            )
        )
    if f.complete and f.previous and f.spent < f.previous * 90 // 100:
        drop = round((f.previous - f.spent) * 100 / f.previous)
        found.append(
            Finding(
                "lower_than_previous",
                f"Turun {drop}% dari minggu sebelumnya",
                f"Dari {money(f.previous)} menjadi {money(f.spent)}.",
            )
        )
    savers = [
        p
        for p in f.pots
        if p.pot.kind == "daily"
        and p.status == "ok"
        and p.week * 100 <= p.expected * SAVED_PERCENT
        # A pot nobody uses is not an achievement.
        and p.baseline > 0
        and p.week < p.baseline
    ]
    for p in sorted(savers, key=lambda p: p.week - p.baseline)[:3]:
        found.append(
            Finding(
                "pot_saved",
                f"{p.pot.name} lebih hemat dari biasanya",
                f"{money(p.week)} minggu ini, biasanya sekitar {money(p.baseline)}.",
                str(p.pot.id),
            )
        )
    for p in f.pots:
        # Only in the week that got it there, not every week after.
        if p.status == "reached" and p.month - p.week < p.pot.limit_atomic:
            found.append(
                Finding(
                    "goal_reached",
                    f"Target {p.pot.name} tercapai",
                    f"{money(p.month)} dari target {money(p.pot.limit_atomic)} "
                    f"bulan {_MONTHS[f.as_of.month - 1]}.",
                    str(p.pot.id),
                )
            )
    finished = [
        f.first + timedelta(days=n)
        for n in range(7)
        if f.first + timedelta(days=n) < f.today and f.first + timedelta(days=n) <= f.as_of
    ]
    spent_days = {s.day for s in f.week if s.amount > 0}
    quiet = [day for day in finished if day not in spent_days]
    # A week without any record is missing data, not discipline.
    if quiet and spent_days:
        found.append(
            Finding(
                "no_spend_days",
                f"{len(quiet)} hari tanpa pengeluaran",
                f"{_join([_DAYS[day.weekday()] for day in quiet])}.",
            )
        )
    return found


def _went_wrong(f: _Facts) -> list[Finding]:
    money = f.money
    month = _MONTHS[f.as_of.month - 1]
    found: list[Finding] = []
    if f.month_spent > f.cap:
        found.append(
            Finding(
                "month_over",
                f"Batas bulan {month} terlewati",
                f"Terpakai {money(f.month_spent)} dari {money(f.cap)}, "
                f"lewat {money(f.month_spent - f.cap)}.",
            )
        )
    elif f.spent > f.share:
        found.append(
            Finding(
                "week_over",
                "Total belanja melewati jatah minggu ini",
                f"Terpakai {money(f.spent)} dari jatah {money(f.share)}.",
            )
        )
    over = [p for p in f.pots if p.pot.kind != "goal" and p.month > p.pot.limit_atomic]
    for p in sorted(over, key=lambda p: p.pot.limit_atomic - p.month):
        found.append(
            Finding(
                "pot_over",
                f"{p.pot.name} lewat batas {month}",
                f"{money(p.month)} dari {money(p.pot.limit_atomic)}, "
                f"lewat {money(p.month - p.pot.limit_atomic)}.{_driver(f, p)}",
                str(p.pot.id),
            )
        )
    fast = [
        p
        for p in f.pots
        if p.pot.kind == "daily"
        and p.month <= p.pot.limit_atomic
        and p.week * 100 > p.share * FAST_PERCENT
    ]
    for p in sorted(fast, key=lambda p: p.share - p.week):
        found.append(
            Finding(
                "pot_fast",
                f"{p.pot.name} melebihi jatah mingguan",
                f"{money(p.week)} dari jatah {money(p.share)}.{_driver(f, p)}",
                str(p.pot.id),
            )
        )
    return found


def _driver(f: _Facts, p: PotWeek) -> str:
    """Name the single purchase behind it, when one purchase explains it."""
    if p.top is None or p.top.amount * 3 < p.week:
        return ""
    return (
        f" Terbesar: {p.top.description} {f.money(p.top.amount)} "
        f"({_DAYS[p.top.day.weekday()]}, {day_label(p.top.day)})."
    )


def _watch(f: _Facts) -> list[Finding]:
    if not f.is_latest:
        return []
    money = f.money
    found: list[Finding] = []
    ends = day_label(month_end(f.as_of))
    remaining = f.cap - f.month_spent
    if f.days_left == 0:
        starts = f.as_of + timedelta(days=1)
        weekly = share_for_days(f.cap, starts, starts + timedelta(days=6))
        found.append(
            Finding(
                "new_month",
                f"Anggaran baru mulai {day_label(starts)}",
                f"Jatah minggu pertama sekitar {money(weekly)}.",
            )
        )
    elif remaining <= 0:
        found.append(
            Finding(
                "stop_spending",
                f"Tidak ada sisa sampai {ends}",
                f"Tunda belanja yang bisa menunggu, masih {f.days_left} hari lagi.",
            )
        )
    else:
        found.append(
            Finding(
                "daily_allowance",
                f"Maksimal {money(remaining // f.days_left)} per hari",
                f"Sisa {money(remaining)} untuk {f.days_left} hari sampai {ends}.",
            )
        )
    if f.days_left > 0:
        found.extend(_pots_to_watch(f, ends))
        found.extend(
            Finding(
                "goal_behind",
                f"{p.pot.name} masih kurang {money(p.pot.limit_atomic - p.month)}",
                f"Baru {money(p.month)} dari target {money(p.pot.limit_atomic)} bulan ini.",
                str(p.pot.id),
            )
            for p in f.pots
            # Behind means less than an even pace through the month.
            if p.pot.kind == "goal"
            and p.month < share_for_days(p.pot.limit_atomic, month_start(f.as_of), f.as_of)
        )
    found.extend(_bills_due(f))
    uncategorized = [s for s in f.week if s.category_id is None and s.amount > 0]
    if uncategorized:
        found.append(
            Finding(
                "uncategorized",
                f"{len(uncategorized)} transaksi belum punya kategori",
                f"{money(_total(uncategorized))} dihitung ke {f.budget.catch_all.name}. "
                "Beri kategori agar pos lain akurat.",
            )
        )
    waiting = f.db.scalar(
        select(func.count(TransactionCandidate.id)).where(
            TransactionCandidate.household_id == f.household.id,
            TransactionCandidate.state.in_([CandidateState.PENDING, CandidateState.NEEDS_INPUT]),
        )
    )
    if waiting:
        found.append(
            Finding(
                "pending_review",
                f"{waiting} usulan email belum ditinjau",
                "Angka di laporan ini bisa bertambah setelah usulannya diterima.",
            )
        )
    return found


def _pots_to_watch(f: _Facts, ends: str) -> list[Finding]:
    money = f.money
    elapsed = f.as_of.day
    ranked: list[tuple[float, Finding]] = []
    for p in f.pots:
        limit = p.pot.limit_atomic
        left = limit - p.month
        if left <= 0 or p.pot.kind != "daily":
            continue
        used = p.month / limit
        pace = p.month / elapsed
        runs_out = f.as_of + timedelta(days=int(left / pace)) if pace > 0 else None
        if used * 100 >= NEAR_PERCENT:
            title = f"{p.pot.name} tinggal {money(left)}"
            detail = f"Sekitar {money(left // f.days_left)} per hari sampai {ends}."
        # One week into the month is the least that says anything about pace.
        elif elapsed >= 7 and runs_out is not None and runs_out < month_end(f.as_of):
            title = f"{p.pot.name} bisa habis sekitar {day_label(runs_out)}"
            detail = f"Sisa {money(left)}. Jaga di {money(left // f.days_left)} per hari."
        else:
            continue
        ranked.append((-used, Finding("pot_watch", title, detail, str(p.pot.id))))
    ranked.sort(key=lambda entry: entry[0])
    return [finding for _, finding in ranked[:3]]


def _bills_due(f: _Facts) -> list[Finding]:
    """Unpaid bills falling due in the seven days from today."""
    due: list[tuple[date, RecurringBill]] = []
    for offset in range(7):
        day = f.today + timedelta(days=offset)
        is_last = day == month_end(day)
        for bill in f.db.scalars(
            select(RecurringBill).where(
                RecurringBill.household_id == f.household.id,
                RecurringBill.is_active.is_(True),
                RecurringBill.due_day >= day.day if is_last else RecurringBill.due_day == day.day,
            )
        ):
            paid = f.db.scalar(
                select(RecurringBillPayment.id).where(
                    RecurringBillPayment.bill_id == bill.id,
                    RecurringBillPayment.period_month == month_key(day),
                )
            )
            if paid is None:
                due.append((day, bill))
    if not due:
        return []
    names = [
        f"{bill.name} {Rupiah(bill.currency)(bill.amount_atomic)} ({day_label(day)})"
        for day, bill in due[:3]
    ]
    more = f", dan {len(due) - 3} lainnya" if len(due) > 3 else ""
    return [
        Finding(
            "bills_due",
            f"{len(due)} tagihan jatuh tempo dalam 7 hari",
            f"{', '.join(names)}{more}.",
        )
    ]
