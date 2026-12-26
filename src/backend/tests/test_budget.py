import json
import uuid
from datetime import UTC, date, datetime, timedelta

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select
from sqlalchemy.orm import Session

from app import budget_alerts, budget_review
from app.budget import share_for_days
from app.budget_alerts import queue_budget_notifications
from app.models import Household, NotificationOutbox, PushDevice
from app.push import dispatch_pending, token_digest
from app.routers import budget as budget_router


class Home:
    """A household with categories, spending, and a budget, over the real API."""

    def __init__(self, client: TestClient, headers: dict[str, str]) -> None:
        self.client = client
        self.headers = headers
        accounts = client.get("/api/v1/accounts", headers=headers).json()
        self.account = next(a["id"] for a in accounts if a["kind"] == "cash")
        self.categories: dict[str, str] = {}

    def category(self, name: str) -> str:
        if name not in self.categories:
            found = next(
                (
                    c
                    for c in self.client.get("/api/v1/categories", headers=self.headers).json()
                    if c["name"] == name and c["category_type"] == "expense"
                ),
                None,
            )
            if found is None:
                response = self.client.post(
                    "/api/v1/categories",
                    headers=self.headers,
                    json={"name": name, "category_type": "expense"},
                )
                assert response.status_code == 201, response.text
                found = response.json()
            self.categories[name] = found["id"]
        return self.categories[name]

    def spend(self, category: str, amount: int, day: date, what: str = "Belanja") -> str:
        # 01:00 UTC is 08:00 in Jakarta, the same calendar day.
        response = self.client.post(
            "/api/v1/transactions",
            headers={**self.headers, "Idempotency-Key": str(uuid.uuid4())},
            json={
                "account_id": self.account,
                "category_id": self.category(category),
                "transaction_type": "expense",
                "amount_atomic": amount,
                "currency": "IDR",
                "description": what,
                "occurred_at": datetime(day.year, day.month, day.day, 1, tzinfo=UTC).isoformat(),
            },
        )
        assert response.status_code == 201, response.text
        return str(response.json()["id"])

    def plan(self, version: int = 0, limit: int = 3_100_000, **overrides: object):  # type: ignore[no-untyped-def]
        body = {
            "version": version,
            "monthly_limit_atomic": limit,
            "pots": [
                {
                    "name": "Makan",
                    "limit_atomic": 1_550_000,
                    "category_ids": [self.category("Makan")],
                },
                {
                    "name": "Jajan + Minuman",
                    "limit_atomic": 310_000,
                    "category_ids": [self.category("Jajan"), self.category("Minuman")],
                },
                {
                    "name": "Listrik",
                    "limit_atomic": 620_000,
                    "kind": "monthly",
                    "category_ids": [self.category("Listrik")],
                },
                {"name": "Buffer", "limit_atomic": 620_000, "is_catch_all": True},
            ],
            **overrides,
        }
        return self.client.put("/api/v1/budget", headers=self.headers, json=body)

    def budget(self, month: str | None = None) -> dict:  # type: ignore[type-arg]
        query = f"?month={month}" if month else ""
        response = self.client.get(f"/api/v1/budget{query}", headers=self.headers)
        assert response.status_code == 200, response.text
        return response.json()  # type: ignore[no-any-return]

    def week(self, day: date) -> dict:  # type: ignore[type-arg]
        response = self.client.get(f"/api/v1/budget/weeks/{day}", headers=self.headers)
        assert response.status_code == 200, response.text
        # Amounts use a no-break space, which is unreadable in an assertion.
        return json.loads(response.text.replace("\u00a0", " "))  # type: ignore[no-any-return]


@pytest.fixture
def home(client: TestClient, auth_headers: dict[str, str]) -> Home:
    return Home(client, auth_headers)


@pytest.fixture
def on(monkeypatch: pytest.MonkeyPatch):  # type: ignore[no-untyped-def]
    """Pretend it is a given day in the household's calendar."""

    def freeze(day: date) -> None:
        for module in (budget_review, budget_alerts, budget_router):
            monkeypatch.setattr(module, "household_today", lambda _household: day)

    return freeze


def outbox(db: Session, kind: str = "budget_alert") -> list[NotificationOutbox]:
    return list(
        db.scalars(
            select(NotificationOutbox)
            .where(NotificationOutbox.kind == kind)
            .order_by(NotificationOutbox.created_at)
        )
    )


# Plan


def test_no_plan_until_one_is_saved(home: Home) -> None:
    assert home.budget()["plan"] is None
    missing = home.client.get("/api/v1/budget/weeks/2026-10-05", headers=home.headers)
    assert missing.status_code == 404
    assert missing.json()["error"]["code"] == "budget_not_set"


def test_pots_group_categories_and_the_catch_all_takes_the_rest(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 20))
    home.spend("Makan", 100_000, date(2026, 10, 1))
    home.spend("Jajan", 20_000, date(2026, 10, 2))
    home.spend("Minuman", 15_000, date(2026, 10, 3))
    home.spend("Hadiah", 40_000, date(2026, 10, 4))
    home.spend("Makan", 999_000, date(2026, 9, 30))
    assert home.plan().status_code == 200

    plan = home.budget()["plan"]
    spent = {pot["name"]: pot["spent_atomic"] for pot in plan["pots"]}
    assert spent == {"Makan": 100_000, "Jajan + Minuman": 35_000, "Listrik": 0, "Buffer": 40_000}
    assert plan["spent_atomic"] == 175_000
    assert plan["days_left"] == 12
    buffer = plan["pots"][-1]
    gift = next(c for c in buffer["categories"] if c["name"] == "Hadiah")
    assert gift["spent_atomic"] == 40_000 and gift["assigned"] is False
    assert home.budget("2026-09")["plan"]["spent_atomic"] == 999_000


def test_refunds_give_budget_back_and_reversed_entries_do_not_count(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 20))
    home.plan()
    undone = home.spend("Makan", 500_000, date(2026, 10, 1))
    home.spend("Makan", 200_000, date(2026, 10, 2))
    refund = home.client.post(
        "/api/v1/transactions",
        headers={**home.headers, "Idempotency-Key": "refund"},
        json={
            "account_id": home.account,
            "category_id": home.category("Makan"),
            "transaction_type": "refund",
            "amount_atomic": 50_000,
            "currency": "IDR",
            "description": "Batal pesan",
            "occurred_at": "2026-10-03T01:00:00Z",
        },
    )
    assert refund.status_code == 201, refund.text
    reversed_ = home.client.post(
        f"/api/v1/transactions/{undone}/reverse",
        headers={**home.headers, "Idempotency-Key": "undo"},
        json={"reason": "Salah catat"},
    )
    assert reversed_.status_code in {200, 201}, reversed_.text
    assert home.budget("2026-10")["plan"]["spent_atomic"] == 150_000


def test_late_evening_in_jakarta_belongs_to_that_day(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 11, 1))
    home.plan()
    # 18:30 UTC on 31 October is already 1 November in Jakarta.
    response = home.client.post(
        "/api/v1/transactions",
        headers={**home.headers, "Idempotency-Key": "late"},
        json={
            "account_id": home.account,
            "category_id": home.category("Makan"),
            "transaction_type": "expense",
            "amount_atomic": 10_000,
            "currency": "IDR",
            "description": "Nasi goreng",
            "occurred_at": "2026-10-31T18:30:00Z",
        },
    )
    assert response.status_code == 201
    assert home.budget("2026-10")["plan"]["spent_atomic"] == 0
    assert home.budget("2026-11")["plan"]["spent_atomic"] == 10_000


@pytest.mark.parametrize(
    "pots",
    [
        [{"name": "A", "limit_atomic": 10}],
        [
            {"name": "A", "limit_atomic": 10, "is_catch_all": True},
            {"name": "B", "limit_atomic": 10, "is_catch_all": True},
        ],
        [
            {"name": "A", "limit_atomic": 90, "is_catch_all": True},
            {"name": "B", "limit_atomic": 11},
        ],
        [
            {"name": "Makan", "limit_atomic": 10, "is_catch_all": True},
            {"name": "makan", "limit_atomic": 10},
        ],
        [{"name": "  ", "limit_atomic": 10, "is_catch_all": True}],
        [{"name": "A", "limit_atomic": 0, "is_catch_all": True}],
    ],
    ids=["no catch-all", "two catch-alls", "above the cap", "same name", "blank", "zero"],
)
def test_inconsistent_plans_are_refused(home: Home, pots: list[dict[str, object]]) -> None:
    response = home.plan(limit=100, pots=pots)
    assert response.status_code == 422
    assert home.budget()["plan"] is None


def test_a_category_cannot_be_in_two_pots_or_from_elsewhere(home: Home) -> None:
    food = home.category("Makan")
    twice = [
        {"name": "A", "limit_atomic": 10, "is_catch_all": True, "category_ids": [food]},
        {"name": "B", "limit_atomic": 10, "category_ids": [food]},
    ]
    assert home.plan(pots=twice).status_code == 422
    foreign = [
        {
            "name": "A",
            "limit_atomic": 10,
            "is_catch_all": True,
            "category_ids": [str(uuid.uuid4())],
        }
    ]
    assert home.plan(pots=foreign).json()["error"]["code"] == "invalid_category"


def test_editing_keeps_pots_and_a_stale_edit_is_refused(home: Home) -> None:
    first = home.plan().json()["plan"]
    kept = first["pots"][0]
    edited = home.plan(
        version=first["version"],
        pots=[
            {
                "id": kept["id"],
                "name": "Makan di luar",
                "limit_atomic": 1_000_000,
                "category_ids": [home.category("Makan"), home.category("Jajan")],
            },
            {"name": "Sisanya", "limit_atomic": 500_000, "is_catch_all": True},
        ],
    )
    assert edited.status_code == 200, edited.text
    plan = edited.json()["plan"]
    assert [pot["name"] for pot in plan["pots"]] == ["Makan di luar", "Sisanya"]
    assert plan["pots"][0]["id"] == kept["id"]

    stale = home.plan(version=first["version"])
    assert stale.status_code == 409
    assert stale.json()["error"]["code"] == "budget_changed"


def test_another_household_sees_and_changes_nothing(home: Home, client: TestClient) -> None:
    mine = home.plan().json()["plan"]
    other = client.post(
        "/api/v1/auth/register",
        json={
            "email": "other@example.com",
            "password": "correct-horse-battery-staple",
            "display_name": "Other",
            "household_name": "Next door",
        },
    ).json()
    headers = {
        "Authorization": f"Bearer {other['access_token']}",
        "X-Household-ID": other["household"]["id"],
    }
    assert client.get("/api/v1/budget", headers=headers).json()["plan"] is None
    stolen = client.put(
        "/api/v1/budget",
        headers=headers,
        json={
            "version": 0,
            "monthly_limit_atomic": 100,
            "pots": [
                {
                    "id": mine["pots"][0]["id"],
                    "name": "X",
                    "limit_atomic": 1,
                    "is_catch_all": True,
                }
            ],
        },
    )
    assert stolen.status_code == 409
    assert home.budget()["plan"]["pots"][0]["name"] == "Makan"


def test_viewers_read_but_do_not_change(home: Home, db: Session, registered) -> None:  # type: ignore[no-untyped-def]
    from app.models import Membership, MembershipRole

    home.plan()
    membership = db.scalars(select(Membership)).one()
    membership.role = MembershipRole.VIEWER
    db.commit()
    assert home.budget()["plan"] is not None
    assert home.plan(version=1).status_code == 403


def test_deleting_a_category_does_not_break_the_plan(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 20))
    home.spend("Jajan", 25_000, date(2026, 10, 2))
    home.plan()
    gone = home.client.delete(
        f"/api/v1/categories/{home.category('Jajan')}?reassign_to={home.category('Minuman')}",
        headers=home.headers,
    )
    assert gone.status_code == 200, gone.text
    pot = home.budget()["plan"]["pots"][1]
    assert pot["spent_atomic"] == 25_000


# Alerts


def test_each_threshold_is_announced_once_to_every_member(
    home: Home,
    db: Session,
    partner: dict[str, object],
    on,  # type: ignore[no-untyped-def]
) -> None:
    today = date(2026, 10, 20)
    on(today)
    home.plan()
    home.spend("Jajan", 250_000, today)
    queue_budget_notifications(db)
    assert outbox(db) == []

    home.spend("Minuman", 40_000, today)
    queue_budget_notifications(db)
    queue_budget_notifications(db)
    assert [(e.title, e.body) for e in outbox(db)] == [
        ("Anggaran Jajan + Minuman hampir habis", "Sudah terpakai 93% dari batas bulan ini.")
    ] * 2

    home.spend("Jajan", 20_000, today)
    queue_budget_notifications(db)
    queue_budget_notifications(db)
    assert [e.title for e in outbox(db)][2:] == ["Anggaran Jajan + Minuman habis"] * 2


def test_the_household_cap_is_announced_with_the_pots_behind_it(
    home: Home,
    db: Session,
    on,  # type: ignore[no-untyped-def]
) -> None:
    today = date(2026, 10, 20)
    on(today)
    home.spend("Makan", 2_000_000, today)
    home.spend("Hadiah", 1_100_000, today)
    home.plan()
    queue_budget_notifications(db)
    assert [(e.title, e.body) for e in outbox(db)] == [
        (
            "Anggaran bulan ini habis",
            "Pengeluaran rumah sudah 100% dari batas bulan ini. "
            "Pos yang mencapai batas: Buffer, Makan.",
        )
    ]


@pytest.mark.parametrize("how", ["amount", "category", "date", "limit"])
def test_every_way_to_cross_a_limit_is_noticed(home: Home, db: Session, on, how: str) -> None:  # type: ignore[no-untyped-def]
    today = date(2026, 10, 20)
    on(today)
    home.plan()
    category, amount, day = "Jajan", 100_000, today
    if how == "category":
        category, amount = "Makan", 320_000
    elif how == "date":
        amount, day = 320_000, date(2026, 9, 1)
    entry = home.spend(category, amount, day)
    queue_budget_notifications(db)
    assert outbox(db) == []

    if how == "limit":
        plan = home.budget()["plan"]
        pots = [
            {
                "id": p["id"],
                "name": p["name"],
                "limit_atomic": 90_000 if p["name"].startswith("Jajan") else p["limit_atomic"],
                "kind": p["kind"],
                "is_catch_all": p["is_catch_all"],
                "category_ids": [c["id"] for c in p["categories"] if c["assigned"]],
            }
            for p in plan["pots"]
        ]
        assert home.plan(version=plan["version"], pots=pots).status_code == 200
    else:
        change = {
            "amount": {"amount_atomic": 320_000},
            "category": {"category_id": home.category("Minuman")},
            "date": {"occurred_at": "2026-10-19T01:00:00Z"},
        }[how]
        patched = home.client.patch(
            f"/api/v1/transactions/{entry}", headers=home.headers, json=change
        )
        assert patched.status_code == 200, patched.text
    queue_budget_notifications(db)
    assert [e.title for e in outbox(db)] == ["Anggaran Jajan + Minuman habis"]


def test_a_new_month_and_a_raised_limit_can_alert_again(home: Home, db: Session, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 20))
    home.plan()
    home.spend("Jajan", 320_000, date(2026, 10, 20))
    queue_budget_notifications(db)
    on(date(2026, 11, 2))
    queue_budget_notifications(db)
    assert len(outbox(db)) == 1
    home.spend("Jajan", 320_000, date(2026, 11, 2))
    queue_budget_notifications(db)
    assert len(outbox(db)) == 2


def test_budget_push_reaches_the_phone(
    home: Home,
    db: Session,
    registered: dict[str, object],
    on,  # type: ignore[no-untyped-def]
) -> None:
    today = datetime.now(UTC).date()
    on(today)
    household_id = db.scalars(select(Household.id)).one()
    token = "test-fcm-token-for-the-budget-phone"
    db.add(
        PushDevice(
            user_id=uuid.UUID(str(registered["user"]["id"])),  # type: ignore[index]
            household_id=household_id,
            token_digest=token_digest(token),
            token=token,
            platform="android",
        )
    )
    home.plan()
    home.spend("Jajan", 320_000, today)

    sent: list[tuple[str, str, dict[str, str]]] = []

    class Sender:
        def send(self, token: str, title: str, body: str, data: dict[str, str], key: str) -> bool:
            sent.append((token, title, data))
            return True

    queue_budget_notifications(db)
    assert dispatch_pending(db, Sender()) == 1
    assert sent == [(token, "Anggaran Jajan + Minuman habis", {"kind": "budget_alert"})]


def test_monday_morning_invites_to_the_review_once(
    home: Home,
    db: Session,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    home.plan()
    home.spend("Makan", 350_000, date(2026, 10, 7))

    class Clock(datetime):
        moment = datetime(2026, 10, 12, 0, 30, tzinfo=UTC)

        @classmethod
        def now(cls, tz=None):  # type: ignore[no-untyped-def]
            return cls.moment.astimezone(tz)

    monkeypatch.setattr(budget_alerts, "datetime", Clock)
    queue_budget_notifications(db)
    assert outbox(db, "weekly_budget") == []

    Clock.moment += timedelta(hours=1)
    queue_budget_notifications(db)
    queue_budget_notifications(db)
    event = outbox(db, "weekly_budget")
    assert len(event) == 1
    assert event[0].body.startswith("Belanja minggu lalu 50% dari jatah.")
    assert event[0].data_json == {"kind": "weekly_budget", "week_start": "2026-10-05"}


# Weekly review


def test_share_follows_each_months_length() -> None:
    assert share_for_days(3_100_000, date(2026, 10, 5), date(2026, 10, 11)) == 700_000
    # Three days of a 31-day month and four of a 30-day month.
    assert share_for_days(930_000, date(2026, 10, 29), date(2026, 11, 4)) == 90_000 + 124_000


def codes(findings: list[dict[str, str]]) -> list[str]:
    return [f["code"] for f in findings]


def test_a_calm_week(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 13))
    home.plan()
    for week in range(4):
        home.spend("Makan", 300_000, date(2026, 9, 9) + timedelta(weeks=week))
    home.spend("Makan", 100_000, date(2026, 10, 6))
    review = home.week(date(2026, 10, 8))

    assert (review["week_start"], review["week_end"]) == ("2026-10-05", "2026-10-11")
    assert review["complete"] and review["has_next"]
    assert review["verdict"] == "good"
    assert review["spent_atomic"] == 100_000
    assert review["share_atomic"] == 700_000
    assert review["previous_spent_atomic"] == 300_000
    assert review["usual_spent_atomic"] == 300_000
    assert [d["spent_atomic"] for d in review["days"]] == [0, 100_000, 0, 0, 0, 0, 0]
    assert codes(review["went_well"]) == [
        "under_share",
        "lower_than_previous",
        "pot_saved",
        "no_spend_days",
    ]
    assert review["went_wrong"] == []
    assert codes(review["watch"]) == ["daily_allowance"]


def test_one_huge_purchase_does_not_redefine_a_usual_week(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 13))
    home.plan()
    for week in range(4):
        home.spend("Makan", 300_000, date(2026, 9, 9) + timedelta(weeks=week))
    home.spend("Makan", 380_000_000, date(2026, 9, 10))
    home.spend("Makan", 320_000, date(2026, 10, 6))
    review = home.week(date(2026, 10, 8))
    assert review["usual_spent_atomic"] == 300_000
    assert "pot_saved" not in codes(review["went_well"])


def test_a_week_that_went_wrong_names_the_cause(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 12))
    home.plan()
    home.spend("Jajan", 330_000, date(2026, 10, 9), "Kue ulang tahun")
    home.spend("Makan", 700_000, date(2026, 10, 10), "Restoran")
    review = home.week(date(2026, 10, 9))

    assert review["verdict"] == "over"
    wrong = {f["code"]: f for f in review["went_wrong"]}
    assert list(wrong) == ["week_over", "pot_over", "pot_fast"]
    assert wrong["pot_over"]["title"] == "Jajan + Minuman lewat batas Okt"
    assert "Kue ulang tahun Rp 330.000 (Jumat, 9 Okt)" in wrong["pot_over"]["detail"]
    assert wrong["pot_fast"]["detail"].startswith("Rp 700.000 dari jatah Rp 350.000.")
    watch = {f["code"]: f for f in review["watch"]}
    assert watch["pot_watch"]["title"] == "Makan bisa habis sekitar 24 Okt"
    assert watch["pot_watch"]["detail"] == "Sisa Rp 850.000. Jaga di Rp 42.500 per hari."
    status = {p["name"]: p["status"] for p in review["pots"]}
    assert status == {"Makan": "fast", "Jajan + Minuman": "over", "Listrik": "ok", "Buffer": "ok"}
    assert [t["description"] for t in review["top_transactions"]] == ["Restoran", "Kue ulang tahun"]


def test_a_monthly_bill_is_not_called_a_fast_week(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 12))
    home.plan()
    home.spend("Listrik", 500_000, date(2026, 10, 7))
    review = home.week(date(2026, 10, 7))
    assert review["went_wrong"] == []
    assert next(p for p in review["pots"] if p["name"] == "Listrik")["status"] == "ok"


def test_a_goal_is_praised_when_reached_and_never_for_spending_less(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    pots = [
        {
            "name": "Sedekah",
            "limit_atomic": 310_000,
            "kind": "goal",
            "category_ids": [home.category("Sedekah")],
        },
        {"name": "Lain-lain", "limit_atomic": 1_000_000, "is_catch_all": True},
    ]
    assert home.plan(pots=pots).status_code == 200
    home.spend("Sedekah", 90_000, date(2026, 10, 2))
    home.spend("Sedekah", 10_000, date(2026, 10, 8))
    on(date(2026, 10, 12))
    behind = home.week(date(2026, 10, 8))
    assert "pot_saved" not in codes(behind["went_well"])
    assert {f["code"]: f["title"] for f in behind["watch"]}["goal_behind"] == (
        "Sedekah masih kurang Rp 210.000"
    )

    home.spend("Sedekah", 400_000, date(2026, 10, 14))
    on(date(2026, 10, 26))
    reached = home.week(date(2026, 10, 14))
    assert reached["pots"][0]["status"] == "reached"
    assert "goal_reached" in codes(reached["went_well"])
    assert reached["went_wrong"] == []
    assert "goal_reached" not in codes(home.week(date(2026, 10, 20))["went_well"])


def test_the_current_week_is_measured_so_far(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 7))
    home.plan()
    home.spend("Makan", 320_000, date(2026, 10, 6))
    review = home.week(date(2026, 10, 7))
    assert not review["complete"] and not review["has_next"]
    assert review["as_of"] == "2026-10-07"
    assert review["expected_atomic"] == 300_000
    assert review["verdict"] == "watch"
    assert [d["future"] for d in review["days"]] == [False] * 3 + [True] * 4
    # Today is not over, so only Monday can be called a day without spending.
    assert [f["detail"] for f in review["went_well"]] == ["Senin."]


def test_an_empty_week_is_not_praised_for_discipline(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 13))
    home.plan()
    review = home.week(date(2026, 10, 5))
    assert codes(review["went_well"]) == ["under_share"]


def test_advice_is_only_given_while_it_can_help(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 12, 1))
    home.plan()
    home.spend("Makan", 100_000, date(2026, 10, 6))
    assert home.week(date(2026, 10, 6))["watch"] == []


def test_the_last_week_of_a_month_points_at_the_new_budget(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    # 31 May 2026 is a Sunday.
    on(date(2026, 5, 31))
    home.plan()
    home.spend("Makan", 3_200_000, date(2026, 5, 27))
    review = home.week(date(2026, 5, 31))
    assert codes(review["watch"])[0] == "new_month"
    assert review["watch"][0]["title"] == "Anggaran baru mulai 1 Jun"
    assert review["went_wrong"][0]["code"] == "month_over"


def test_upcoming_bills_and_gaps_in_the_data_are_flagged(
    home: Home,
    candidate: object,
    on,  # type: ignore[no-untyped-def]
) -> None:
    on(date(2026, 10, 30))
    home.plan()
    for name, due in (("Internet", 31), ("Sekolah", 3), ("Pajak", 12)):
        made = home.client.post(
            "/api/v1/bills",
            headers=home.headers,
            json={"name": name, "amount_atomic": 400_000, "due_day": due},
        )
        assert made.status_code == 201, made.text
    review = home.week(date(2026, 10, 30))
    watch = {f["code"]: f for f in review["watch"]}
    assert watch["bills_due"]["title"] == "2 tagihan jatuh tempo dalam 7 hari"
    assert watch["bills_due"]["detail"] == (
        "Internet Rp 400.000 (31 Okt), Sekolah Rp 400.000 (3 Nov)."
    )
    assert watch["pending_review"]["title"] == "1 usulan email belum ditinjau"


def test_future_weeks_are_refused(home: Home, on) -> None:  # type: ignore[no-untyped-def]
    on(date(2026, 10, 7))
    home.plan()
    response = home.client.get("/api/v1/budget/weeks/2026-10-12", headers=home.headers)
    assert response.json()["error"]["code"] == "week_in_future"
