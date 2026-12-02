import uuid
from datetime import UTC, datetime

from sqlalchemy import select

from app.models import CandidateSource, CandidateState, Household, TransactionCandidate
from tests.test_transactions import _auth, _first_account, _household, _post


def _create_account(client, token: str, name: str, kind: str = "bank", currency: str = "IDR"):
    res = client.post(
        "/api/v1/accounts",
        json={"name": name, "kind": kind, "currency": currency},
        headers=_auth(token),
    )
    assert res.status_code == 201
    return res.json()


def test_account_rename_delete_unused_and_archive_used(client):
    token = _household(client, "acct-manage@rumpun.app")
    headers = _auth(token)
    unused = _create_account(client, token, "USG Pocket", kind="budget_envelope")
    used = _create_account(client, token, "BCA Utama", kind="bank")
    _post(client, token, used["id"], transaction_type="income", amount_atomic=500000, key="in-1")

    # Rename active account
    renamed = client.patch(
        f"/api/v1/accounts/{used['id']}",
        json={"name": "BCA (Azhar)"},
        headers=headers,
    )
    assert renamed.status_code == 200
    assert renamed.json()["name"] == "BCA (Azhar)"
    assert renamed.json()["transaction_count"] == 1

    # Deleting unused account hard-deletes it
    del_unused = client.delete(f"/api/v1/accounts/{unused['id']}", headers=headers)
    assert del_unused.status_code == 200
    assert del_unused.json()["action"] == "deleted"

    # Deleting used account archives it, hides it from active list & dashboard, keeps history
    del_used = client.delete(f"/api/v1/accounts/{used['id']}", headers=headers)
    assert del_used.status_code == 200
    assert del_used.json()["action"] == "archived"

    active_ids = {a["id"] for a in client.get("/api/v1/accounts", headers=headers).json()}
    assert unused["id"] not in active_ids
    assert used["id"] not in active_ids

    dash_ids = {
        a["account_id"] for a in client.get("/api/v1/dashboard", headers=headers).json()["accounts"]
    }
    assert used["id"] not in dash_ids

    all_accounts = client.get("/api/v1/accounts?include_archived=true", headers=headers).json()
    archived_row = next(a for a in all_accounts if a["id"] == used["id"])
    assert archived_row["status"] == "archived"

    # History still accessible for archived account
    txs = client.get(f"/api/v1/transactions?account_id={used['id']}", headers=headers).json()
    assert len(txs["items"]) == 1
    assert txs["items"][0]["account_name"] == "BCA (Azhar)"

    # Restore archived account
    restored = client.patch(
        f"/api/v1/accounts/{used['id']}",
        json={"status": "active"},
        headers=headers,
    )
    assert restored.status_code == 200
    assert restored.json()["status"] == "active"


def test_transaction_filters_by_account_type_category_and_search(client):
    token = _household(client, "tx-filters@rumpun.app")
    headers = _auth(token)
    cash = _first_account(client, token)
    bca = _create_account(client, token, "BCA (Azhar)")
    cat_food = client.post(
        "/api/v1/categories",
        json={"name": "Makan", "category_type": "expense"},
        headers=headers,
    ).json()
    cat_house = client.post(
        "/api/v1/categories",
        json={"name": "Rumah", "category_type": "expense"},
        headers=headers,
    ).json()

    _post(
        client,
        token,
        cash,
        category_id=cat_food["id"],
        amount_atomic=25000,
        description="Bakso siang",
        key="f1",
    )
    _post(
        client,
        token,
        bca["id"],
        category_id=cat_house["id"],
        amount_atomic=20000000,
        description="Bayar Rumah",
        key="f2",
    )
    _post(
        client,
        token,
        bca["id"],
        transaction_type="income",
        amount_atomic=30000000,
        description="Gaji bulanan",
        key="f3",
    )

    by_bca = client.get(f"/api/v1/transactions?account_id={bca['id']}", headers=headers).json()
    assert len(by_bca["items"]) == 2
    assert all(item["account_name"] == "BCA (Azhar)" for item in by_bca["items"])

    by_cat = client.get(
        f"/api/v1/transactions?category_id={cat_food['id']}", headers=headers
    ).json()
    assert len(by_cat["items"]) == 1
    assert by_cat["items"][0]["category_name"] == "Makan"

    by_query = client.get("/api/v1/transactions?q=rumah", headers=headers).json()
    assert len(by_query["items"]) == 1
    assert by_query["items"][0]["description"] == "Bayar Rumah"

    by_type = client.get("/api/v1/transactions?transaction_type=income", headers=headers).json()
    assert len(by_type["items"]) == 1
    assert by_type["items"][0]["description"] == "Gaji bulanan"


def test_category_rename_budget_and_delete_with_reassignment(client):
    token = _household(client, "cat-crud@rumpun.app")
    headers = _auth(token)
    account = _first_account(client, token)

    old_cat = client.post(
        "/api/v1/categories",
        json={"name": "Kopi", "category_type": "expense", "budget_atomic": 300000},
        headers=headers,
    ).json()
    target_cat = client.post(
        "/api/v1/categories",
        json={"name": "Jajan", "category_type": "expense"},
        headers=headers,
    ).json()
    unused_cat = client.post(
        "/api/v1/categories",
        json={"name": "Hobi", "category_type": "expense"},
        headers=headers,
    ).json()

    _post(
        client,
        token,
        account,
        category_id=old_cat["id"],
        amount_atomic=35000,
        description="Es kopi",
        key="coffee-1",
    )

    # Rename and clear budget
    patched = client.patch(
        f"/api/v1/categories/{old_cat['id']}",
        json={"name": "Kopi & Teh", "budget_atomic": None},
        headers=headers,
    )
    assert patched.status_code == 200
    assert patched.json()["name"] == "Kopi & Teh"
    assert patched.json()["budget_atomic"] is None
    assert patched.json()["transaction_count"] == 1

    # Unused category deletes directly
    del_unused = client.delete(f"/api/v1/categories/{unused_cat['id']}", headers=headers)
    assert del_unused.status_code == 200
    assert del_unused.json()["reassigned_count"] == 0

    # Used category requires reassignment
    blocked = client.delete(f"/api/v1/categories/{old_cat['id']}", headers=headers)
    assert blocked.status_code == 422
    assert blocked.json()["error"]["code"] == "category_reassignment_required"

    # Reassign and delete
    reassigned = client.delete(
        f"/api/v1/categories/{old_cat['id']}?reassign_to={target_cat['id']}",
        headers=headers,
    )
    assert reassigned.status_code == 200
    assert reassigned.json()["reassigned_count"] == 1

    txs = client.get(f"/api/v1/transactions?category_id={target_cat['id']}", headers=headers).json()
    assert len(txs["items"]) == 1
    assert txs["items"][0]["description"] == "Es kopi"


def test_debts_lifecycle_link_existing_and_new_payment(client):
    token = _household(client, "debts@rumpun.app")
    headers = _auth(token)
    bca = _create_account(client, token, "BCA (Azhar)")
    jago = _create_account(client, token, "Jago (Azhar)")

    # Existing transactions: Rp 300jt borrowed, Rp 8jt paid back
    loan_in = _post(
        client,
        token,
        bca["id"],
        transaction_type="income",
        amount_atomic=300_000_000,
        description="Pinjaman Mas Faishal",
        key="loan-in",
    ).json()
    first_pay = _post(
        client,
        token,
        jago["id"],
        transaction_type="expense",
        amount_atomic=8_000_000,
        description="Bayar cicilan rumah",
        key="pay-1",
    ).json()

    # Create debt linked to existing origin transaction
    created = client.post(
        "/api/v1/debts",
        json={
            "name": "Pinjaman Rumah",
            "counterparty": "Mas Faishal",
            "direction": "payable",
            "principal_atomic": 300_000_000,
            "origin_transaction_id": loan_in["id"],
        },
        headers={**headers, "Idempotency-Key": "debt-house"},
    )
    assert created.status_code == 201
    debt = created.json()
    assert debt["remaining_atomic"] == 300_000_000

    # Link existing Rp 8jt payment without double-charging Jago
    linked = client.post(
        f"/api/v1/debts/{debt['id']}/payments",
        json={"ledger_transaction_id": first_pay["id"]},
        headers=headers,
    )
    assert linked.status_code == 201
    assert linked.json()["paid_atomic"] == 8_000_000
    assert linked.json()["remaining_atomic"] == 292_000_000
    assert linked.json()["payments"][0]["account_name"] == "Jago (Azhar)"

    # Record a new Rp 12jt repayment from BCA
    paid_new = client.post(
        f"/api/v1/debts/{debt['id']}/payments",
        json={
            "amount_atomic": 12_000_000,
            "account_id": bca["id"],
            "note": "Cicilan Desember",
        },
        headers={**headers, "Idempotency-Key": "pay-dec"},
    )
    assert paid_new.status_code == 201
    assert paid_new.json()["paid_atomic"] == 20_000_000
    assert paid_new.json()["remaining_atomic"] == 280_000_000

    # Verify BCA balance reflects +300jt - 12jt = 288jt
    dash = client.get("/api/v1/dashboard", headers=headers).json()
    bca_bal = next(a["balance_atomic"] for a in dash["accounts"] if a["account_id"] == bca["id"])
    assert bca_bal == 288_000_000

    # Verify list summary totals
    listed = client.get("/api/v1/debts", headers=headers).json()
    assert listed["payable_by_currency"]["IDR"] == 280_000_000

    # Pay off the rest -> auto-settled
    settle = client.post(
        f"/api/v1/debts/{debt['id']}/payments",
        json={"amount_atomic": 280_000_000, "note": "Pelunasan"},
        headers=headers,
    )
    assert settle.status_code == 201
    assert settle.json()["status"] == "settled"
    assert settle.json()["remaining_atomic"] == 0

    # Deleting that payment reopens the debt
    pay_id = settle.json()["payments"][0]["id"]
    reopened = client.delete(f"/api/v1/debts/{debt['id']}/payments/{pay_id}", headers=headers)
    assert reopened.status_code == 200
    assert reopened.json()["status"] == "active"
    assert reopened.json()["remaining_atomic"] == 280_000_000


def test_candidates_bulk_edit_confirm_action_and_inline_override(client, db):
    token = _household(client, "bulk-cands@rumpun.app")
    headers = _auth(token)
    bca = _create_account(client, token, "BCA (Azhar)")
    household = db.scalar(select(Household))
    assert household is not None
    cats = client.get("/api/v1/categories", headers=headers).json()
    exp_cat = next(c for c in cats if c["category_type"] == "expense")

    def _seed(msg_id: str, desc: str, amt: int, account_id: str | None = None):
        src = CandidateSource(
            household_id=household.id,
            provider="gmail",
            provider_message_id=msg_id,
            sender_domain="bca.co.id",
            received_at=datetime.now(UTC),
            content_hash=f"hash-{msg_id}",
            parser_version="v1",
            metadata_json={"issuer": "BCA"},
        )
        db.add(src)
        db.flush()
        cand = TransactionCandidate(
            household_id=household.id,
            source_id=src.id,
            state=CandidateState.PENDING,
            confidence_bps=9000,
            proposed_account_id=uuid.UUID(account_id) if account_id else None,
            proposed_amount_atomic=amt,
            proposed_currency="IDR",
            proposed_description=desc,
            proposed_occurred_at=datetime.now(UTC),
            proposed_type="expense",
        )
        db.add(cand)
        db.commit()
        return cand

    c1 = _seed("m1", "Indomaret", 25000, None)
    c2 = _seed("m2", "Alfamart", 18000, None)
    c3 = _seed("m3", "Duplicate noise", 9000, bca["id"])
    c4 = _seed("m4", "Raw debit card text", 45000, bca["id"])

    # Bulk assign account + category to c1 and c2
    edited = client.post(
        "/api/v1/candidates/bulk-edit",
        json={
            "items": [
                {"candidate_id": str(c1.id), "version": c1.version},
                {"candidate_id": str(c2.id), "version": c2.version},
            ],
            "account_id": bca["id"],
            "category_id": exp_cat["id"],
        },
        headers=headers,
    )
    assert edited.status_code == 200
    assert len(edited.json()["updated_ids"]) == 2

    # Bulk confirm c1 and c2
    confirmed = client.post(
        "/api/v1/candidates/bulk-confirm",
        json={
            "items": [
                {"candidate_id": str(c1.id), "version": 2},
                {"candidate_id": str(c2.id), "version": 2},
            ]
        },
        headers=headers,
    )
    assert confirmed.status_code == 200
    assert len(confirmed.json()["confirmed"]) == 2
    assert confirmed.json()["failed"] == []

    # Bulk mark duplicate on c3
    actioned = client.post(
        "/api/v1/candidates/bulk-action",
        json={
            "action": "duplicate",
            "items": [{"candidate_id": str(c3.id), "version": c3.version}],
        },
        headers=headers,
    )
    assert actioned.status_code == 200
    assert len(actioned.json()["updated_ids"]) == 1

    # Single confirm with inline description & amount override on c4
    override = client.post(
        f"/api/v1/candidates/{c4.id}/confirm",
        json={
            "version": c4.version,
            "account_id": bca["id"],
            "category_id": exp_cat["id"],
            "description": "Kopi susu",
            "amount_atomic": 46000,
        },
        headers={**headers, "Idempotency-Key": "override-c4"},
    )
    assert override.status_code == 200
    txs = client.get("/api/v1/transactions?q=Kopi+susu", headers=headers).json()
    assert len(txs["items"]) == 1
    assert txs["items"][0]["amount_atomic"] == 46000
