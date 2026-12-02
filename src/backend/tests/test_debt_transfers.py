import uuid
from datetime import UTC, datetime

from sqlalchemy import select

from app.models import CandidateSource, CandidateState, Household, TransactionCandidate
from tests.test_finance_revamp import _create_account
from tests.test_transactions import _auth, _household


def _seed_candidate(db, desc: str, amount: int, tx_type: str, msg_id: str):
    household = db.scalar(select(Household))
    assert household is not None
    src = CandidateSource(
        household_id=household.id,
        provider="gmail",
        provider_message_id=msg_id,
        sender_domain="bca.co.id",
        received_at=datetime.now(UTC),
        content_hash=f"hash-{msg_id}",
        parser_version="v1",
        metadata_json={"issuer": "BCA", "recipient_name": "MAS FAISHAL"},
    )
    db.add(src)
    db.flush()
    cand = TransactionCandidate(
        household_id=household.id,
        source_id=src.id,
        state=CandidateState.PENDING,
        confidence_bps=9000,
        proposed_amount_atomic=amount,
        proposed_currency="IDR",
        proposed_description=desc,
        proposed_occurred_at=datetime.now(UTC),
        proposed_type=tx_type,
    )
    db.add(cand)
    db.commit()
    return cand


def _debt(client, headers, direction: str = "payable", principal: int = 10_000_000):
    res = client.post(
        "/api/v1/debts",
        json={
            "name": "Pinjaman Rumah" if direction == "payable" else "Dipinjam Dina",
            "counterparty": "Mas Faishal" if direction == "payable" else "Dina",
            "direction": direction,
            "principal_atomic": principal,
        },
        headers={**headers, "Idempotency-Key": f"debt-{uuid.uuid4()}"},
    )
    assert res.status_code == 201
    return res.json()


def _balance(client, headers, account_id: str) -> int:
    dash = client.get("/api/v1/dashboard", headers=headers).json()
    return next(a["balance_atomic"] for a in dash["accounts"] if a["account_id"] == account_id)


def test_transfer_candidate_to_payable_debt_moves_money_once(client, db):
    token = _household(client, "debt-transfer@rumpun.app")
    headers = _auth(token)
    bca = _create_account(client, token, "BCA (Azhar)")
    debt = _debt(client, headers)
    cand = _seed_candidate(db, "Transfer ke MAS FAISHAL", 2_000_000, "transfer", "t1")

    res = client.post(
        f"/api/v1/candidates/{cand.id}/confirm",
        json={
            "version": cand.version,
            "account_id": bca["id"],
            "transaction_type": "transfer",
            "debt_id": debt["id"],
        },
        headers={**headers, "Idempotency-Key": "confirm-t1"},
    )
    assert res.status_code == 200, res.text

    after = client.get(f"/api/v1/debts/{debt['id']}", headers=headers).json()
    assert after["remaining_atomic"] == 8_000_000
    assert after["payments"][0]["account_name"] == "BCA (Azhar)"
    assert _balance(client, headers, bca["id"]) == -2_000_000
    tx = client.get("/api/v1/transactions", headers=headers).json()["items"][0]
    assert tx["transaction_type"] == "debt_payment"


def test_bulk_confirm_honours_learned_debt(client, db):
    token = _household(client, "debt-bulk@rumpun.app")
    headers = _auth(token)
    bca = _create_account(client, token, "BCA (Azhar)")
    debt = _debt(client, headers)
    cand = _seed_candidate(db, "Cicilan rumah", 1_500_000, "expense", "b1")

    res = client.post(
        "/api/v1/candidates/bulk-confirm",
        json={
            "items": [
                {
                    "candidate_id": str(cand.id),
                    "version": cand.version,
                    "account_id": bca["id"],
                    "debt_id": debt["id"],
                }
            ]
        },
        headers=headers,
    )
    assert res.status_code == 200
    assert res.json()["failed"] == []
    after = client.get(f"/api/v1/debts/{debt['id']}", headers=headers).json()
    assert after["remaining_atomic"] == 8_500_000
    assert _balance(client, headers, bca["id"]) == -1_500_000


def test_candidate_debt_direction_must_match_money_flow(client, db):
    token = _household(client, "debt-direction@rumpun.app")
    headers = _auth(token)
    bca = _create_account(client, token, "BCA (Azhar)")
    payable = _debt(client, headers, "payable")
    receivable = _debt(client, headers, "receivable")

    outgoing = _seed_candidate(db, "Transfer keluar", 500_000, "transfer", "d1")
    wrong_out = client.post(
        f"/api/v1/candidates/{outgoing.id}/confirm",
        json={
            "version": outgoing.version,
            "account_id": bca["id"],
            "transaction_type": "transfer",
            "debt_id": receivable["id"],
        },
        headers={**headers, "Idempotency-Key": "confirm-d1"},
    )
    assert wrong_out.status_code == 422
    assert wrong_out.json()["error"]["code"] == "debt_direction_mismatch"

    incoming = _seed_candidate(db, "Transfer masuk", 500_000, "income", "d2")
    wrong_in = client.post(
        f"/api/v1/candidates/{incoming.id}/confirm",
        json={
            "version": incoming.version,
            "account_id": bca["id"],
            "transaction_type": "income",
            "debt_id": payable["id"],
        },
        headers={**headers, "Idempotency-Key": "confirm-d2"},
    )
    assert wrong_in.status_code == 422
    assert wrong_in.json()["error"]["code"] == "debt_direction_mismatch"

    received = client.post(
        f"/api/v1/candidates/{incoming.id}/confirm",
        json={
            "version": incoming.version,
            "account_id": bca["id"],
            "transaction_type": "income",
            "debt_id": receivable["id"],
        },
        headers={**headers, "Idempotency-Key": "confirm-d2b"},
    )
    assert received.status_code == 200, received.text
    assert _balance(client, headers, bca["id"]) == 500_000


def test_reversing_a_debt_payment_restores_balance_and_debt(client):
    token = _household(client, "debt-reverse@rumpun.app")
    headers = _auth(token)
    bca = _create_account(client, token, "BCA (Azhar)")
    debt = _debt(client, headers, principal=3_000_000)

    paid = client.post(
        f"/api/v1/debts/{debt['id']}/payments",
        json={"amount_atomic": 3_000_000, "account_id": bca["id"]},
        headers={**headers, "Idempotency-Key": "pay-full"},
    ).json()
    assert paid["status"] == "settled"
    tx_id = paid["payments"][0]["ledger_transaction_id"]

    reversed_ = client.post(
        f"/api/v1/transactions/{tx_id}/reverse",
        json={"reason": "Salah catat"},
        headers={**headers, "Idempotency-Key": "rev-full"},
    )
    assert reversed_.status_code == 201, reversed_.text

    after = client.get(f"/api/v1/debts/{debt['id']}", headers=headers).json()
    assert after["remaining_atomic"] == 3_000_000
    assert after["status"] == "active"
    assert after["payments"] == []
    assert _balance(client, headers, bca["id"]) == 0
