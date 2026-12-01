"""Tests for daily-life finance upgrades (v0.5.0):
- Transaction editing, monthly filtering, summary strip, CSV export
- Per-user account pinning & owner label
- Tinjau smart auto-learning & confirm-as-debt-payment
- Ringkasan monthly cashflow snapshot
- Recurring bills CRUD, 1-tap pay (expense & debt-linked), undo, push reminders
- Receipt/screenshot vision parsing
"""

import uuid
from datetime import UTC, datetime

from sqlalchemy import select

from app import receipt_parser
from app.models import (
    CandidateSource,
    CandidateState,
    NotificationOutbox,
    TransactionCandidate,
    User,
)
from app.push import queue_bill_reminders


def _setup_household(client, email="daily-owner@example.com"):
    reg = client.post(
        "/api/v1/auth/register",
        json={
            "email": email,
            "password": "Password123!",
            "display_name": "Azhar",
            "household_name": "Rumah Azhar",
        },
    )
    assert reg.status_code == 201, reg.text
    payload = reg.json()
    headers = {
        "Authorization": f"Bearer {payload['access_token']}",
        "X-Household-ID": str(payload["household"]["id"]),
    }
    bca = client.post(
        "/api/v1/accounts",
        json={"name": "BCA (Azhar)", "kind": "bank", "currency": "IDR", "owner_label": "Azhar"},
        headers={**headers, "Idempotency-Key": f"acct-bca-{email}"},
    ).json()
    jago = client.post(
        "/api/v1/accounts",
        json={"name": "Jago (Lita)", "kind": "bank", "currency": "IDR", "owner_label": "Lita"},
        headers={**headers, "Idempotency-Key": f"acct-jago-{email}"},
    ).json()
    makan = client.post(
        "/api/v1/categories",
        json={"name": "Makan", "category_type": "expense", "budget_atomic": 3_000_000},
        headers=headers,
    ).json()
    belanja = client.post(
        "/api/v1/categories",
        json={"name": "Belanja", "category_type": "expense"},
        headers=headers,
    ).json()
    gaji = client.post(
        "/api/v1/categories",
        json={"name": "Gaji", "category_type": "income"},
        headers=headers,
    ).json()
    return headers, bca, jago, makan, belanja, gaji


def test_transaction_edit_month_filter_summary_and_csv_export(client):
    headers, bca, jago, makan, belanja, gaji = _setup_household(client, "tx-edit@example.com")

    r1 = client.post(
        "/api/v1/transactions",
        json={
            "account_id": bca["id"],
            "category_id": gaji["id"],
            "transaction_type": "income",
            "amount_atomic": 10_000_000,
            "description": "Gaji November",
            "occurred_at": "2026-11-25T10:00:00+07:00",
        },
        headers={**headers, "Idempotency-Key": "tx-inc-1"},
    )
    assert r1.status_code == 201, r1.text

    r2 = client.post(
        "/api/v1/transactions",
        json={
            "account_id": bca["id"],
            "category_id": makan["id"],
            "transaction_type": "expense",
            "amount_atomic": 150_000,
            "description": "Makan siang",
            "occurred_at": "2026-11-26T12:00:00+07:00",
        },
        headers={**headers, "Idempotency-Key": "tx-exp-1"},
    )
    assert r2.status_code == 201, r2.text
    exp_tx = r2.json()

    r3 = client.post(
        "/api/v1/transactions",
        json={
            "account_id": jago["id"],
            "category_id": belanja["id"],
            "transaction_type": "expense",
            "amount_atomic": 200_000,
            "description": "Indomaret",
            "occurred_at": "2026-12-01T09:00:00+07:00",
        },
        headers={**headers, "Idempotency-Key": "tx-exp-2"},
    )
    assert r3.status_code == 201, r3.text

    edited = client.patch(
        f"/api/v1/transactions/{exp_tx['id']}",
        json={
            "description": "Belanja pasar",
            "category_id": belanja["id"],
            "account_id": jago["id"],
            "amount_atomic": 250_000,
        },
        headers=headers,
    )
    assert edited.status_code == 200, edited.text
    body = edited.json()
    assert body["description"] == "Belanja pasar"
    assert body["category_id"] == belanja["id"]
    assert body["account_id"] == jago["id"]
    assert body["amount_atomic"] == 250_000

    dash = client.get("/api/v1/dashboard", headers=headers).json()
    bal_by_id = {a["account_id"]: a["balance_atomic"] for a in dash["accounts"]}
    assert bal_by_id[bca["id"]] == 10_000_000
    assert bal_by_id[jago["id"]] == -450_000

    nov = client.get("/api/v1/transactions?month=2026-11", headers=headers).json()
    assert len(nov["items"]) == 2
    assert nov["summary"]["total_count"] == 2
    assert nov["summary"]["income_by_currency"]["IDR"] == 10_000_000
    assert nov["summary"]["expense_by_currency"]["IDR"] == 250_000
    assert nov["summary"]["net_by_currency"]["IDR"] == 9_750_000

    cf = client.get("/api/v1/dashboard/cashflow?month=2026-11", headers=headers).json()
    assert cf["income_atomic"] == 10_000_000
    assert cf["expense_atomic"] == 250_000
    assert cf["net_atomic"] == 9_750_000
    assert cf["savings_rate_bps"] == 9750

    csv_res = client.get("/api/v1/transactions/export?month=2026-11", headers=headers)
    assert csv_res.status_code == 200
    assert "text/csv" in csv_res.headers["content-type"]
    assert "Belanja pasar" in csv_res.text
    assert "Indomaret" not in csv_res.text


def test_account_pinning_and_owner_label(client):
    headers, bca, jago, *_ = _setup_household(client, "pin-owner@example.com")

    initial = client.get("/api/v1/accounts", headers=headers).json()
    by_id = {a["id"]: a for a in initial}
    assert by_id[bca["id"]]["owner_label"] == "Azhar"
    assert by_id[jago["id"]]["is_pinned"] is False

    upd = client.patch(
        f"/api/v1/accounts/{jago['id']}",
        json={"is_pinned": True, "owner_label": "Bersama"},
        headers=headers,
    )
    assert upd.status_code == 200, upd.text
    assert upd.json()["is_pinned"] is True
    assert upd.json()["owner_label"] == "Bersama"

    after = client.get("/api/v1/accounts", headers=headers).json()
    assert after[0]["id"] == jago["id"]
    assert after[0]["is_pinned"] is True


def test_candidate_learning_and_confirm_as_debt_payment(client, db):
    headers, bca, jago, makan, _, _ = _setup_household(client, "learn-debt@example.com")

    debt = client.post(
        "/api/v1/debts",
        json={
            "name": "Pinjaman Rumah",
            "counterparty": "Mas Faishal",
            "direction": "payable",
            "principal_atomic": 300_000_000,
        },
        headers=headers,
    ).json()

    user = db.scalar(select(User).where(User.email == "learn-debt@example.com"))
    assert user is not None
    dash = client.get("/api/v1/dashboard", headers=headers).json()
    hh_id = uuid.UUID(dash["household"]["id"])

    def add_candidate(msg_id, desc, recipient, issuer, amount):
        src = CandidateSource(
            household_id=hh_id,
            provider="gmail",
            provider_message_id=msg_id,
            sender_domain="jago.com",
            received_at=datetime.now(UTC),
            content_hash=f"hash-{msg_id}",
            parser_version="test",
            metadata_json={
                "issuer": issuer,
                "direction": "expense",
                "recipient_name": recipient,
            },
        )
        db.add(src)
        db.flush()
        cand = TransactionCandidate(
            household_id=hh_id,
            source_id=src.id,
            state=CandidateState.PENDING,
            confidence_bps=9500,
            warnings=[],
            evidence=[],
            proposed_amount_atomic=amount,
            proposed_currency="IDR",
            proposed_description=desc,
            proposed_occurred_at=datetime.now(UTC),
            proposed_type="expense",
        )
        db.add(cand)
        db.commit()
        return str(cand.id)

    c1 = add_candidate("m1", "Transfer Mas Faishal", "Mas Faishal", "Bank Jago", 8_000_000)
    c2 = add_candidate("m2", "Transfer Mas Faishal", "Mas Faishal", "Bank Jago", 5_000_000)

    conf = client.post(
        f"/api/v1/candidates/{c1}/confirm",
        json={"version": 1, "account_id": jago["id"], "debt_id": debt["id"]},
        headers={**headers, "Idempotency-Key": "conf-debt-1"},
    )
    assert conf.status_code == 200, conf.text

    debt_after = client.get(f"/api/v1/debts/{debt['id']}", headers=headers).json()
    assert debt_after["paid_atomic"] == 8_000_000
    assert debt_after["remaining_atomic"] == 292_000_000

    pending = client.get("/api/v1/candidates", headers=headers).json()
    assert len(pending["items"]) == 1
    c2_summary = pending["items"][0]
    assert c2_summary["id"] == c2
    assert c2_summary["learned_rule"] is True
    assert c2_summary["proposed"]["account_id"] == jago["id"]
    assert c2_summary["suggested_debt_id"] == debt["id"]

    rules = client.get("/api/v1/candidates/rules", headers=headers).json()
    assert len(rules) >= 1
    del_res = client.delete(f"/api/v1/candidates/rules/{rules[0]['id']}", headers=headers)
    assert del_res.status_code == 204


def test_recurring_bills_pay_undo_and_reminders(client, db):
    headers, bca, jago, makan, belanja, _ = _setup_household(client, "bills-owner@example.com")

    debt = client.post(
        "/api/v1/debts",
        json={
            "name": "Pinjaman Rumah",
            "counterparty": "Mas Faishal",
            "direction": "payable",
            "principal_atomic": 300_000_000,
        },
        headers=headers,
    ).json()

    today_day = datetime.now(UTC).day
    pln = client.post(
        "/api/v1/bills",
        json={
            "name": "Listrik PLN",
            "amount_atomic": 450_000,
            "due_day": today_day,
            "category_id": belanja["id"],
            "account_id": bca["id"],
            "remind_days_before": 3,
        },
        headers=headers,
    )
    assert pln.status_code == 201, pln.text
    pln_id = pln.json()["id"]

    cicilan = client.post(
        "/api/v1/bills",
        json={
            "name": "Cicilan Rumah",
            "amount_atomic": 8_000_000,
            "due_day": min(today_day, 28),
            "account_id": jago["id"],
            "debt_id": debt["id"],
        },
        headers=headers,
    )
    assert cicilan.status_code == 201, cicilan.text
    cicilan_id = cicilan.json()["id"]

    queued = queue_bill_reminders(db)
    assert queued >= 1
    outbox = db.scalars(
        select(NotificationOutbox).where(NotificationOutbox.kind == "bill_due")
    ).all()
    assert len(outbox) >= 1

    p1 = client.post(
        f"/api/v1/bills/{pln_id}/pay",
        json={"month": "2026-12"},
        headers=headers,
    )
    assert p1.status_code == 200 and p1.json()["is_paid"] is True

    p2 = client.post(
        f"/api/v1/bills/{cicilan_id}/pay",
        json={"month": "2026-12"},
        headers=headers,
    )
    assert p2.status_code == 200 and p2.json()["is_paid"] is True

    debt_now = client.get(f"/api/v1/debts/{debt['id']}", headers=headers).json()
    assert debt_now["paid_atomic"] == 8_000_000

    listed = client.get("/api/v1/bills?month=2026-12", headers=headers).json()
    assert listed["unpaid_count"] == 0
    assert listed["total_paid_atomic"] == 8_450_000

    undone = client.delete(f"/api/v1/bills/{cicilan_id}/pay?month=2026-12", headers=headers)
    assert undone.status_code == 200 and undone.json()["is_paid"] is False
    debt_reverted = client.get(f"/api/v1/debts/{debt['id']}", headers=headers).json()
    assert debt_reverted["paid_atomic"] == 0


def test_receipt_parse_endpoint_with_mocked_vision(client, monkeypatch):
    headers, bca, _, makan, _, _ = _setup_household(client, "receipt@example.com")

    class FakeSettings:
        recipe_api_url = "https://vision.example/v1"
        recipe_api_key = "test-key"
        recipe_model = "test-vision"
        recipe_timeout_seconds = 30.0

    monkeypatch.setattr("app.routers.receipts.get_settings", lambda: FakeSettings())

    def fake_post(url, headers, body, timeout):
        assert url.endswith("/chat/completions")
        return {
            "choices": [
                {
                    "message": {
                        "content": (
                            '{"amount_atomic": 67500, "currency": "IDR", '
                            '"description": "Kopi Kenangan", '
                            '"occurred_at": "2026-12-01T14:20:00+07:00", '
                            '"transaction_type": "expense", '
                            f'"category_id": "{makan["id"]}", '
                            f'"account_id": "{bca["id"]}", '
                            '"confidence": "high", "notes": "QRIS BCA"}'
                        )
                    }
                }
            ]
        }

    monkeypatch.setattr(receipt_parser, "_post", fake_post)
    res = client.post(
        "/api/v1/receipts/parse",
        json={"image_base64": "aGVsbG8td29ybGQtcmVjZWlwdA==", "mime_type": "image/jpeg"},
        headers=headers,
    )
    assert res.status_code == 200, res.text
    data = res.json()
    assert data["amount_atomic"] == 67500
    assert data["description"] == "Kopi Kenangan"
    assert data["suggested_category_id"] == makan["id"]
    assert data["suggested_account_id"] == bca["id"]
    assert data["confidence"] == "high"
