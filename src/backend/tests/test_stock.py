import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from runpy import run_path

import pytest
from alembic.migration import MigrationContext
from alembic.operations import Operations
from fastapi.testclient import TestClient
from sqlalchemy import create_engine, func, inspect, select, text
from sqlalchemy.orm import sessionmaker

from app import stock
from app.database import Base, get_db
from app.main import app
from app.models import Membership, MembershipRole, NotificationOutbox
from app.rate_limit import limiter
from app.stock_models import StockItem, StockMovement

API = "/api/v1"


def _add(client, headers, name, key=None, **extra):  # type: ignore[no-untyped-def]
    return client.post(
        f"{API}/stock",
        headers=headers,
        json={"client_id": key or uuid.uuid4().hex, "name": name, **extra},
    )


def _adjust(client, headers, item_id, delta, key=None):  # type: ignore[no-untyped-def]
    return client.post(
        f"{API}/stock/{item_id}/adjust",
        headers=headers,
        json={"client_id": key or uuid.uuid4().hex, "delta": delta},
    )


def _stock(client, headers):  # type: ignore[no-untyped-def]
    return client.get(f"{API}/stock", headers=headers).json()["items"]


def _pantry(client, headers):  # type: ignore[no-untyped-def]
    return client.get(f"{API}/pantry", headers=headers).json()["items"]


def _shop(client, headers, text_, name="Belanja bulanan", **extra):  # type: ignore[no-untyped-def]
    """A list with one row; returns the row and the path that checks it."""
    shop = client.post(f"{API}/lists", headers=headers, json={"name": name}).json()
    row = client.post(
        f"{API}/lists/{shop['id']}/items",
        headers=headers,
        json={"client_id": uuid.uuid4().hex, "text": text_, **extra},
    ).json()
    return row, f"{API}/lists/{shop['id']}/items/{row['id']}"


def _other_household(client):  # type: ignore[no-untyped-def]
    other = client.post(
        f"{API}/auth/register",
        json={
            "email": "other@example.com",
            "password": "correct-horse-battery-staple",
            "display_name": "Other",
            "household_name": "Other household",
        },
    ).json()
    return {"Authorization": f"Bearer {other['access_token']}"}


def test_items_are_shared_and_the_ones_to_buy_come_first(client, auth_headers, partner):  # type: ignore[no-untyped-def]
    plenty = _add(client, auth_headers, "Tisu", quantity=6, unit="roll", min_quantity=2)
    assert plenty.status_code == 201
    assert (plenty.json()["group"], plenty.json()["unit"]) == ("bath", "rol")
    assert plenty.json()["status"] == "ok" and plenty.json()["added_by"] == "Owner"
    _add(client, partner["headers"], "Rinso", quantity=1, min_quantity=1, note=" lemari  bawah ")
    _add(client, auth_headers, "Baterai AA", quantity=0)
    seen = _stock(client, partner["headers"])
    assert [(i["name"], i["status"], i["group"]) for i in seen] == [
        ("Baterai AA", "out", "other"),
        ("Rinso", "low", "clean"),
        ("Tisu", "ok", "bath"),
    ]
    assert seen[1]["note"] == "lemari bawah" and seen[1]["added_by"] == "Partner"


def test_add_replays_and_keeps_one_row_per_product(client, auth_headers):  # type: ignore[no-untyped-def]
    first = _add(client, auth_headers, "Sampo", "k1", quantity=2).json()
    assert _add(client, auth_headers, "Sampo", "k1", quantity=2).json() == first
    twin = _add(client, auth_headers, " SHAMPOO ", "k2")
    assert twin.status_code == 409 and twin.json()["error"]["code"] == "stock_name_taken"
    assert len(_stock(client, auth_headers)) == 1
    # Buying more than one means a reminder at the last one is useful.
    assert first["min_quantity"] == 1
    assert _add(client, auth_headers, "Odol", quantity=1).json()["min_quantity"] == 0


@pytest.mark.parametrize(
    "body",
    [
        {"name": "  "},
        {"name": "Sabun", "quantity": -1},
        {"name": "Sabun", "quantity": 1_000_000},
        {"name": "Sabun", "group": "garasi"},
    ],
)
def test_add_rejects_bad_input(client, auth_headers, body):  # type: ignore[no-untyped-def]
    assert _add(client, auth_headers, **body).status_code == 422


def test_adjust_is_a_delta_with_a_floor_and_replays(client, auth_headers, partner, db):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Sabun mandi", quantity=3).json()
    assert _adjust(client, auth_headers, item["id"], -1, "a").json()["quantity"] == 2
    assert _adjust(client, partner["headers"], item["id"], -1, "b").json()["quantity"] == 1
    # The answer to "a" was lost and the phone sends it again.
    assert _adjust(client, auth_headers, item["id"], -1, "a").json()["quantity"] == 1
    assert _adjust(client, auth_headers, item["id"], -5, "c").json()["quantity"] == 0
    assert _adjust(client, auth_headers, item["id"], -5, "c").json()["status"] == "out"
    assert _adjust(client, auth_headers, item["id"], 0.5, "d").json()["quantity"] == 0.5
    applied = db.scalars(select(StockMovement.applied_milli).order_by(StockMovement.created_at))
    assert list(applied) == [-1000, -1000, -1000, 500]
    reused = _adjust(client, auth_headers, item["id"], -2, "a")
    assert reused.status_code == 409 and reused.json()["error"]["code"] == "stock_adjust_reused"
    assert _adjust(client, auth_headers, item["id"], 0).status_code == 422
    assert _adjust(client, auth_headers, uuid.uuid4(), 1).status_code == 404
    assert _stock(client, auth_headers)[0]["quantity"] == 0.5


def test_simultaneous_taps_from_two_phones_all_count(tmp_path):  # type: ignore[no-untyped-def]
    engine = create_engine(
        f"sqlite:///{tmp_path}/stock.db", connect_args={"check_same_thread": False, "timeout": 30}
    )
    Base.metadata.create_all(engine)
    sessions = sessionmaker(bind=engine, expire_on_commit=False)

    def fresh_db():  # type: ignore[no-untyped-def]
        with sessions() as session:
            yield session

    limiter.clear()
    app.dependency_overrides[get_db] = fresh_db
    try:
        with TestClient(app) as phone:
            owner = phone.post(
                f"{API}/auth/register",
                json={
                    "email": "owner@example.com",
                    "password": "correct-horse-battery-staple",
                    "display_name": "Owner",
                    "household_name": "Rumah",
                },
            ).json()
            headers = {"Authorization": f"Bearer {owner['access_token']}"}
            item = _add(phone, headers, "Sabun mandi", quantity=20).json()
            # 12 taps down and 5 up; every key is sent twice, as a nervous retry would.
            taps = [(-1, f"down-{n}") for n in range(12)] + [(1, f"up-{n}") for n in range(5)]
            with ThreadPoolExecutor(max_workers=8) as pool:
                codes = list(
                    pool.map(
                        lambda tap: _adjust(phone, headers, item["id"], *tap).status_code,
                        taps * 2,
                    )
                )
            assert set(codes) == {200}
            assert _stock(phone, headers)[0]["quantity"] == 20 - 12 + 5
    finally:
        app.dependency_overrides.clear()
        engine.dispose()


def test_recount_names_the_number_it_replaces(client, auth_headers, partner):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Tisu", quantity=5).json()
    path = f"{API}/stock/{item['id']}"
    _adjust(client, partner["headers"], item["id"], -1)
    recount = {"quantity": 3, "expected_quantity": 5, "name": "Tisu gulung"}
    stale = client.patch(path, headers=auth_headers, json=recount)
    assert stale.status_code == 409 and stale.json()["error"]["code"] == "stock_conflict"
    assert stale.json()["error"]["details"] == {"quantity": 4}
    assert _stock(client, auth_headers)[0]["name"] == "Tisu"
    recount["expected_quantity"] = 4
    saved = client.patch(path, headers=auth_headers, json=recount)
    assert saved.json()["quantity"] == 3 and saved.json()["name"] == "Tisu gulung"
    assert client.patch(path, headers=auth_headers, json=recount).status_code == 200
    kept = client.patch(path, headers=auth_headers, json={"min_quantity": 3, "note": "gudang"})
    assert kept.json()["status"] == "low" and kept.json()["quantity"] == 3
    _add(client, auth_headers, "Sampo")
    taken = client.patch(path, headers=auth_headers, json={"name": "shampoo"})
    assert taken.status_code == 409


def test_other_household_cannot_see_or_change_stock(client, auth_headers):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Sabun mandi", "same", quantity=3).json()
    row, _ = _shop(client, auth_headers, "Telur")
    headers = _other_household(client)
    path = f"{API}/stock/{item['id']}"
    assert client.get(f"{API}/stock", headers=headers).json() == {
        "items": [],
        "shopping_list": None,
    }
    assert client.patch(path, headers=headers, json={"name": "x"}).status_code == 404
    assert client.delete(path, headers=headers).status_code == 404
    assert _adjust(client, headers, item["id"], -1).status_code == 404
    added = client.post(f"{API}/stock/to-list", headers=headers, json={"item_ids": [item["id"]]})
    assert added.json()["added"] == [] and added.json()["list"] is None
    # The same name and key at home and next door are two different things.
    theirs = _add(client, headers, "Sabun mandi", "same").json()
    assert theirs["id"] != item["id"]
    _, check = _shop(client, headers, "Sabun mandi")
    client.patch(check, headers=headers, json={"checked": True})
    assert _stock(client, auth_headers)[0]["quantity"] == 3
    assert _stock(client, headers)[0]["quantity"] == 2
    assert row["stored_in"] is None


@pytest.mark.parametrize("role", [MembershipRole.VIEWER, MembershipRole.CHILD])
def test_viewers_and_children_only_read(client, auth_headers, partner, db, role):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Sabun mandi", quantity=1).json()
    membership = db.scalar(select(Membership).where(Membership.user_id == partner["user"].id))
    membership.role = role
    db.commit()
    headers = partner["headers"]
    assert len(_stock(client, headers)) == 1
    path = f"{API}/stock/{item['id']}"
    attempts = [
        _add(client, headers, "Odol"),
        _adjust(client, headers, item["id"], -1),
        client.patch(path, headers=headers, json={"name": "x"}),
        client.delete(path, headers=headers),
        client.post(f"{API}/stock/to-list", headers=headers, json={}),
        client.post(
            f"{API}/stock/from-pantry",
            headers=headers,
            json={"pantry_item_id": str(uuid.uuid4())},
        ),
    ]
    for response in attempts:
        assert response.status_code == 403
        assert response.json()["error"]["code"] == "stock_read_only"
    assert _stock(client, auth_headers)[0]["quantity"] == 1


@pytest.mark.parametrize(
    ("name", "group"),
    [
        ("Sabun", "bath"),
        ("Sabun cuci piring jeruk nipis", "kitchen"),
        ("Pasta gigi Pepsodent", "bath"),
        ("Shampoo Clear 160ml", "bath"),
        ("Obat nyamuk", "clean"),
        ("Minyak kayu putih", "health"),
        ("Detergen cair", "clean"),
        ("Lampu 9 watt", "other"),
        # Food that contains a household word or its letters.
        ("Apel Malang", None),
        ("Pasta La Fonte", None),
        ("Minyak goreng 2 L", None),
        ("Kue lumpur", None),
        ("Telur", None),
        ("Lifebuoy", "bath"),
        ("Barang tidak dikenal", None),
    ],
)
def test_household_goods_are_told_from_food(name, group):  # type: ignore[no-untyped-def]
    assert stock.classify(name) == group


@pytest.mark.parametrize(
    ("written", "expected"),
    [
        (None, (1000, "pcs")),
        ("", (1000, "pcs")),
        ("banyak", (1000, "pcs")),
        ("2", (2000, "pcs")),
        ("2 btl", (2000, "botol")),
        ("2x800 ml", (2000, "pcs")),
        ("1/2 kg", (500, "kg")),
        ("0,5 liter", (500, "liter")),
        ("750ml", (750_000, "ml")),
        ("0 pcs", (1000, "pcs")),
        ("99999999999999", (99_999_000, "pcs")),
    ],
)
def test_written_quantities_are_understood(written, expected):  # type: ignore[no-untyped-def]
    assert stock.parse_quantity(written) == expected


def test_checking_a_household_good_restocks_it_and_unchecking_undoes_only_that(  # type: ignore[no-untyped-def]
    client, auth_headers, partner
):
    soap = _add(client, auth_headers, "Sabun mandi", quantity=1, unit="botol", note="Biore").json()
    row, path = _shop(client, auth_headers, "sabun mandi", quantity="2 botol", note="refill")
    checked = client.patch(path, headers=partner["headers"], json={"checked": True})
    assert checked.status_code == 200
    assert checked.json()["stored_in"] == "stock" and checked.json()["checked_by"] == "Partner"
    assert _pantry(client, auth_headers) == []
    items = _stock(client, auth_headers)
    assert [(i["id"], i["quantity"], i["note"]) for i in items] == [(soap["id"], 3, "Biore")]
    # Installed clients resend a check they are unsure about; it must not restock again.
    again = client.patch(path, headers=auth_headers, json={"checked": True})
    assert again.json() == checked.json()
    assert _stock(client, auth_headers)[0]["quantity"] == 3
    # One is used before the purchase turns out to be a mistake.
    _adjust(client, auth_headers, soap["id"], -1)
    undone = client.patch(path, headers=auth_headers, json={"checked": False})
    assert undone.json()["stored_in"] is None and undone.json()["checked"] is False
    assert _stock(client, auth_headers)[0]["quantity"] == 0
    assert client.patch(path, headers=auth_headers, json={"checked": False}).status_code == 200
    assert _stock(client, auth_headers)[0]["quantity"] == 0
    assert client.patch(path, headers=auth_headers, json={"checked": True}).status_code == 200
    assert _stock(client, auth_headers)[0]["quantity"] == 2
    assert row["id"]


def test_checking_a_new_good_starts_tracking_it_and_unchecking_forgets_it(  # type: ignore[no-untyped-def]
    client, auth_headers, db
):
    _, path = _shop(client, auth_headers, "Sampo Clear", quantity="750 ml")
    client.patch(path, headers=auth_headers, json={"checked": True})
    (item,) = _stock(client, auth_headers)
    assert (item["name"], item["quantity"], item["unit"], item["note"], item["group"]) == (
        "Sampo Clear",
        1,
        "pcs",
        "750 ml",
        "bath",
    )
    client.patch(path, headers=auth_headers, json={"checked": False})
    assert _stock(client, auth_headers) == []
    assert db.scalar(select(func.count(StockMovement.id))) == 0
    # Edited since: the item now carries someone's settings, so only the purchase goes.
    client.patch(path, headers=auth_headers, json={"checked": True})
    (item,) = _stock(client, auth_headers)
    client.patch(f"{API}/stock/{item['id']}", headers=auth_headers, json={"min_quantity": 2})
    client.patch(path, headers=auth_headers, json={"checked": False})
    assert [(i["quantity"], i["min_quantity"]) for i in _stock(client, auth_headers)] == [(0, 2)]


@pytest.mark.parametrize("first_undone", [0, 1])
def test_two_purchases_of_a_new_good_undo_in_any_order(client, auth_headers, first_undone):  # type: ignore[no-untyped-def]
    paths = [
        _shop(client, auth_headers, "Rinso", quantity=q, name=q)[1] for q in ("1 pak", "2 pak")
    ]
    for path in paths:
        client.patch(path, headers=auth_headers, json={"checked": True})
    assert _stock(client, auth_headers)[0]["quantity"] == 3
    client.patch(paths[first_undone], headers=auth_headers, json={"checked": False})
    assert _stock(client, auth_headers)[0]["quantity"] == [2, 1][first_undone]
    client.patch(paths[1 - first_undone], headers=auth_headers, json={"checked": False})
    assert _stock(client, auth_headers) == []


def test_checked_retry_after_stock_removal_does_not_resurrect_it(client, auth_headers):  # type: ignore[no-untyped-def]
    _, path = _shop(client, auth_headers, "Odol")
    checked = client.patch(path, headers=auth_headers, json={"checked": True}).json()
    (item,) = _stock(client, auth_headers)
    assert client.delete(f"{API}/stock/{item['id']}", headers=auth_headers).status_code == 204
    assert client.patch(path, headers=auth_headers, json={"checked": True}).json() == checked
    assert _stock(client, auth_headers) == []
    assert client.patch(path, headers=auth_headers, json={"checked": False}).status_code == 200
    client.patch(path, headers=auth_headers, json={"checked": True})
    assert len(_stock(client, auth_headers)) == 1


def test_clearing_and_deleting_checked_rows_keeps_the_stock(client, auth_headers):  # type: ignore[no-untyped-def]
    _, first = _shop(client, auth_headers, "Odol")
    _, second = _shop(client, auth_headers, "Tisu")
    for path in (first, second):
        client.patch(path, headers=auth_headers, json={"checked": True})
    client.post(f"{first.rsplit('/items', 1)[0]}/clear-checked", headers=auth_headers)
    assert client.delete(second, headers=auth_headers).status_code == 204
    assert {i["name"] for i in _stock(client, auth_headers)} == {"Odol", "Tisu"}


def test_food_still_goes_to_the_fridge_and_a_known_brand_goes_to_stock(client, auth_headers):  # type: ignore[no-untyped-def]
    _, eggs = _shop(client, auth_headers, "Telur", quantity="1 kg")
    assert (
        client.patch(eggs, headers=auth_headers, json={"checked": True}).json()["stored_in"]
        == "pantry"
    )
    _, brand = _shop(client, auth_headers, "Zwitsal 200 ml")
    first = client.patch(brand, headers=auth_headers, json={"checked": True}).json()
    assert first["stored_in"] == "pantry"
    pantry = {i["name"]: i for i in _pantry(client, auth_headers)}
    assert pantry["Telur"]["storage"] == "fridge" and pantry["Telur"]["quantity"] == "1 kg"

    moved = client.post(
        f"{API}/stock/from-pantry",
        headers=auth_headers,
        json={"pantry_item_id": pantry["Zwitsal 200 ml"]["id"]},
    )
    assert moved.status_code == 201 and moved.json()["quantity"] == 1
    assert [i["name"] for i in _pantry(client, auth_headers)] == ["Telur"]
    retried = client.post(
        f"{API}/stock/from-pantry",
        headers=auth_headers,
        json={"pantry_item_id": pantry["Zwitsal 200 ml"]["id"]},
    )
    assert retried.status_code == 404
    # Next time the brand is recognised, whatever its pack size.
    _, next_time = _shop(client, auth_headers, "zwitsal 400ml")
    assert (
        client.patch(next_time, headers=auth_headers, json={"checked": True}).json()["stored_in"]
        == "stock"
    )
    assert _stock(client, auth_headers)[0]["quantity"] == 2
    # Unchecking the first row still undoes its purchase after the move.
    client.patch(brand, headers=auth_headers, json={"checked": False})
    assert _stock(client, auth_headers)[0]["quantity"] == 1


def test_an_ambiguous_name_is_not_poured_into_a_random_item(client, auth_headers):  # type: ignore[no-untyped-def]
    _add(client, auth_headers, "Rinso 700 g", quantity=1)
    _add(client, auth_headers, "Rinso 1,8 kg", quantity=1)
    _, path = _shop(client, auth_headers, "Rinso")
    client.patch(path, headers=auth_headers, json={"checked": True})
    assert {i["name"]: i["quantity"] for i in _stock(client, auth_headers)} == {
        "Rinso 700 g": 1,
        "Rinso 1,8 kg": 1,
        "Rinso": 1,
    }


def test_full_stock_refuses_a_new_good_without_saving_the_check(  # type: ignore[no-untyped-def]
    client, auth_headers, monkeypatch
):
    monkeypatch.setattr(stock, "MAX_STOCK_ITEMS", 1)
    _add(client, auth_headers, "Tisu")
    assert _add(client, auth_headers, "Odol").json()["error"]["code"] == "stock_limit"
    row, path = _shop(client, auth_headers, "Sampo")
    refused = client.patch(
        path, headers=auth_headers, json={"checked": True, "text": "Sampo Clear"}
    )
    assert refused.status_code == 422 and refused.json()["error"]["code"] == "stock_limit"
    detail = client.get(path.rsplit("/items", 1)[0], headers=auth_headers).json()
    assert detail["items"] == [row]


def test_low_items_join_the_shopping_list_once(client, auth_headers, partner, db):  # type: ignore[no-untyped-def]
    empty = _add(client, auth_headers, "Sabun mandi", quantity=0, unit="botol").json()
    _add(client, auth_headers, "Odol", quantity=1, min_quantity=1)
    full = _add(client, auth_headers, "Tisu", quantity=6).json()
    # Nobody has a list yet, so one is made.
    first = client.post(f"{API}/stock/to-list", headers=auth_headers, json={}).json()
    assert first["added"] == ["Sabun mandi", "Odol"]
    assert first["list"]["name"] == "Belanja rumah" == first["shopping_list"]["name"]
    assert {i["name"]: bool(i["on_list"]) for i in first["items"]} == {
        "Sabun mandi": True,
        "Odol": True,
        "Tisu": False,
    }
    notice = db.scalars(select(NotificationOutbox).where(NotificationOutbox.kind == "list_items"))
    assert len(notice.all()) == 1
    # The partner taps the same button a moment later.
    again = client.post(f"{API}/stock/to-list", headers=partner["headers"], json={}).json()
    assert again["added"] == []
    more = client.post(
        f"{API}/stock/to-list",
        headers=auth_headers,
        json={"item_ids": [full["id"], empty["id"]], "list_id": first["list"]["id"]},
    ).json()
    assert more["added"] == ["Tisu"]
    path = f"{API}/lists/{first['list']['id']}"
    rows = client.get(path, headers=auth_headers).json()["items"]
    assert [r["text"] for r in rows] == ["Sabun mandi", "Odol", "Tisu"]
    assert rows[0]["stock_item_id"] == empty["id"]

    # The link survives a rename in Stok, so the purchase still finds its item.
    client.patch(f"{API}/stock/{empty['id']}", headers=auth_headers, json={"name": "Biore"})
    client.patch(f"{path}/items/{rows[0]['id']}", headers=auth_headers, json={"checked": True})
    stocked = {i["name"]: i for i in _stock(client, auth_headers)}
    assert stocked["Biore"]["quantity"] == 1 and stocked["Biore"]["on_list"] is None
    # Turning the row into something else cuts the link.
    client.patch(f"{path}/items/{rows[2]['id']}", headers=auth_headers, json={"text": "Telur"})
    client.patch(f"{path}/items/{rows[2]['id']}", headers=auth_headers, json={"checked": True})
    assert [i["name"] for i in _pantry(client, auth_headers)] == ["Telur"]
    missing = client.post(
        f"{API}/stock/to-list", headers=auth_headers, json={"list_id": str(uuid.uuid4())}
    )
    assert missing.status_code == 404


def test_a_row_typed_by_hand_also_counts_as_on_the_list(client, auth_headers):  # type: ignore[no-untyped-def]
    _add(client, auth_headers, "Sampo", quantity=0)
    _shop(client, auth_headers, "shampoo", name="Pasar")
    assert _stock(client, auth_headers)[0]["on_list"]["name"] == "Pasar"
    assert client.post(f"{API}/stock/to-list", headers=auth_headers, json={}).json()["added"] == []


def test_migration_round_trip_keeps_lists_and_marks_old_purchases(tmp_path):  # type: ignore[no-untyped-def]
    engine = create_engine(f"sqlite:///{tmp_path}/migration.db")
    Base.metadata.create_all(engine)
    migration = run_path(
        str(
            Path(__file__).parents[1]
            / "alembic/versions/f4b7d2c86e31_household_stock_and_receipts.py"
        )
    )
    new_tables = {"stock_items", "stock_movements", "grocery_receipts"}
    with engine.begin() as connection:
        before = {c["name"] for c in inspect(connection).get_columns("list_items")}
        with Operations.context(MigrationContext.configure(connection)):
            migration["downgrade"]()
        old = inspect(connection)
        assert not new_tables & set(old.get_table_names())
        assert before - {c["name"] for c in old.get_columns("list_items")} == {
            "stock_item_id",
            "stored_in",
        }
        for key, checked in (("a", 1), ("b", 0)):
            connection.execute(
                text(
                    "INSERT INTO list_items (id, list_id, client_id, text, position, checked,"
                    " created_at) VALUES (:id, 'l', :key, 'Sabun', 1, :checked, '2026-12-01')"
                ),
                {"id": key, "key": key, "checked": checked},
            )
        with Operations.context(MigrationContext.configure(connection)):
            migration["upgrade"]()
        now = inspect(connection)
        assert new_tables <= set(now.get_table_names())
        for table in (StockItem, StockMovement):
            columns = {c["name"] for c in now.get_columns(table.__tablename__)}
            assert columns == set(table.__table__.columns.keys())
        assert {i["name"] for i in now.get_indexes("list_items")} == {"ix_list_items_list_position"}
        rows = connection.execute(
            text("SELECT client_id, stored_in, stock_item_id FROM list_items ORDER BY client_id")
        ).all()
        assert [tuple(row) for row in rows] == [("a", "pantry", None), ("b", None, None)]
    engine.dispose()
