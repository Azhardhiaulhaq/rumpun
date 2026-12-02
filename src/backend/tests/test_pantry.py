import json
import uuid
from datetime import UTC, datetime
from pathlib import Path
from runpy import run_path

import pytest
import requests
from sqlalchemy import select

from alembic import op
from app import recipes
from app.config import get_settings
from app.list_models import ListItem
from app.main import app
from app.models import Membership, MembershipRole
from app.pantry_models import PantryItem, PantrySuggestion


def _add(client, headers, name, key, **extra):  # type: ignore[no-untyped-def]
    return client.post(
        "/api/v1/pantry", headers=headers, json={"client_id": key, "name": name, **extra}
    )


def _recipe(title, uses):  # type: ignore[no-untyped-def]
    return {
        "title": title,
        "summary": "Cepat dan hemat.",
        "minutes": 25,
        "servings": 2,
        "difficulty": "mudah",
        "method": "Tumis",
        "uses": uses,
        "extra": [{"name": "Daun bawang", "amount": "2 batang"}],
        "steps": ["Panaskan minyak.", "Masukkan semua bahan."],
    }


@pytest.fixture
def configured(settings):  # type: ignore[no-untyped-def]
    configured = settings.model_copy(
        update={"recipe_api_url": "https://llm.example/v1/", "recipe_api_key": "sk-test"}
    )
    app.dependency_overrides[get_settings] = lambda: configured
    return configured


@pytest.fixture
def model_reply(monkeypatch):  # type: ignore[no-untyped-def]
    """Replaces the model call; set `content` to what the model answers."""
    state: dict[str, object] = {"content": "", "calls": []}

    def fake_post(url, headers, body, timeout):  # type: ignore[no-untyped-def]
        state["calls"].append({"url": url, "headers": headers, "body": body})  # type: ignore[attr-defined]
        if isinstance(state["content"], Exception):
            raise state["content"]
        return {"choices": [{"message": {"role": "assistant", "content": state["content"]}}]}

    monkeypatch.setattr(recipes, "_post", fake_post)
    return state


def test_pantry_lifecycle_and_replay(client, auth_headers, partner):  # type: ignore[no-untyped-def]
    first = _add(
        client,
        auth_headers,
        "  Daging   sapi ",
        "p1",
        quantity="500 g",
        storage="freezer",
        stored_on="2026-10-01",
        use_by="2026-12-01",
    )
    assert first.status_code == 201
    body = first.json()
    assert body["name"] == "Daging sapi" and body["storage"] == "freezer"
    assert body["stored_on"] == "2026-10-01" and body["use_by"] == "2026-12-01"
    assert body["added_by"] == "Owner"
    # A retried add with the same client key returns the same item.
    replay = _add(client, auth_headers, "Lain", "p1")
    assert replay.json()["id"] == body["id"] and replay.json()["name"] == "Daging sapi"

    _add(client, partner["headers"], "Tahu", "p2", stored_on="2026-10-20", note="sisa kemarin")
    _add(client, auth_headers, "Beras", "p3", storage="shelf", stored_on="2026-09-15")
    listed = client.get("/api/v1/pantry", headers=partner["headers"]).json()["items"]
    assert [i["name"] for i in listed] == ["Beras", "Daging sapi", "Tahu"]
    assert listed[2]["storage"] == "fridge" and listed[2]["added_by"] == "Partner"

    edited = client.patch(
        f"/api/v1/pantry/{body['id']}",
        headers=partner["headers"],
        json={"use_by": None, "storage": "fridge", "note": "  dicairkan  "},
    ).json()
    assert edited["use_by"] is None and edited["storage"] == "fridge"
    assert edited["note"] == "dicairkan" and edited["quantity"] == "500 g"

    assert client.delete(f"/api/v1/pantry/{body['id']}", headers=auth_headers).status_code == 204
    missing = client.patch(f"/api/v1/pantry/{body['id']}", headers=auth_headers, json={})
    assert missing.status_code == 404
    assert missing.json()["error"]["code"] == "pantry_item_not_found"


def test_stored_on_defaults_to_today_and_input_is_validated(client, auth_headers):  # type: ignore[no-untyped-def]
    made = _add(client, auth_headers, "Telur", "p1").json()
    assert made["stored_on"] == datetime.now(UTC).date().isoformat()
    assert _add(client, auth_headers, "   ", "p2").status_code == 422
    assert _add(client, auth_headers, "Telur", "p3", storage="lemari").status_code == 422


def test_consume_removes_only_this_households_items(client, auth_headers):  # type: ignore[no-untyped-def]
    keep = _add(client, auth_headers, "Wortel", "p1", stored_on="2026-10-01").json()
    eat = _add(client, auth_headers, "Ayam", "p2", stored_on="2026-10-02").json()
    remaining = client.post(
        "/api/v1/pantry/consume",
        headers=auth_headers,
        json={"item_ids": [eat["id"], str(uuid.uuid4())]},
    )
    assert remaining.status_code == 200
    assert [i["id"] for i in remaining.json()["items"]] == [keep["id"]]


def test_other_household_cannot_see_or_change_items(client, auth_headers):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Susu", "p1").json()
    other = client.post(
        "/api/v1/auth/register",
        json={
            "email": "other@example.com",
            "password": "correct-horse-battery-staple",
            "display_name": "Other",
            "household_name": "Other household",
        },
    ).json()
    headers = {"Authorization": f"Bearer {other['access_token']}"}
    assert client.get("/api/v1/pantry", headers=headers).json() == {"items": []}
    patch = client.patch(f"/api/v1/pantry/{item['id']}", headers=headers, json={"name": "x"})
    assert patch.status_code == 404
    assert client.delete(f"/api/v1/pantry/{item['id']}", headers=headers).status_code == 404
    client.post("/api/v1/pantry/consume", headers=headers, json={"item_ids": [item["id"]]})
    # The same client key in another household is a different item.
    assert _add(client, headers, "Susu", "p1").json()["id"] != item["id"]
    owned = client.get("/api/v1/pantry", headers=auth_headers).json()["items"]
    assert [i["id"] for i in owned] == [item["id"]]


def test_viewer_can_read_but_not_change(client, auth_headers, partner, db):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Susu", "p1").json()
    membership = db.scalar(select(Membership).where(Membership.user_id == partner["user"].id))
    membership.role = MembershipRole.VIEWER
    db.commit()
    headers = partner["headers"]
    assert client.get("/api/v1/pantry", headers=headers).status_code == 200
    assert client.get("/api/v1/pantry/ideas/latest", headers=headers).status_code == 200
    attempts = [
        _add(client, headers, "Teh", "p2"),
        client.patch(f"/api/v1/pantry/{item['id']}", headers=headers, json={"name": "x"}),
        client.delete(f"/api/v1/pantry/{item['id']}", headers=headers),
        client.post("/api/v1/pantry/consume", headers=headers, json={"item_ids": [item["id"]]}),
        client.post("/api/v1/pantry/ideas", headers=headers, json={}),
    ]
    for response in attempts:
        assert response.status_code == 403
        assert response.json()["error"]["code"] == "pantry_read_only"


def test_checking_automatically_stores_purchases_and_unchecking_removes_them(  # type: ignore[no-untyped-def]
    client, auth_headers, partner
):
    shop = client.post("/api/v1/lists", headers=auth_headers, json={"name": "Pasar"}).json()
    path = f"/api/v1/lists/{shop['id']}"
    item = client.post(
        f"{path}/items",
        headers=auth_headers,
        json={"client_id": "k1", "text": "Ikan kembung", "quantity": "1 kg", "note": "segar"},
    ).json()
    item_path = f"{path}/items/{item['id']}"
    assert client.get("/api/v1/pantry", headers=auth_headers).json()["items"] == []
    checked = client.patch(
        item_path,
        headers=partner["headers"],
        json={"checked": True, "quantity": "2 kg", "note": "yang segar"},
    )
    assert checked.status_code == 200 and checked.json()["checked_by"] == "Partner"
    bought = client.get("/api/v1/pantry", headers=auth_headers).json()["items"]
    assert len(bought) == 1
    pantry = bought[0]
    assert (pantry["name"], pantry["storage"], pantry["stored_on"]) == (
        "Ikan kembung",
        "fridge",
        datetime.now(UTC).date().isoformat(),
    )
    assert pantry["quantity"] == "2 kg" and pantry["note"] == "yang segar"
    assert pantry["client_id"] == f"list-item-{item['id']}" and pantry["added_by"] == "Partner"
    remaining = client.get(path, headers=auth_headers).json()["items"]
    assert len(remaining) == 1 and remaining[0]["id"] == item["id"] and remaining[0]["checked"]
    again = client.patch(item_path, headers=auth_headers, json={"checked": True})
    assert again.json()["checked_at"] == checked.json()["checked_at"]
    assert again.json()["checked_by"] == "Partner"
    assert client.get("/api/v1/pantry", headers=auth_headers).json()["items"] == bought
    unchecked = client.patch(item_path, headers=auth_headers, json={"checked": False})
    assert unchecked.status_code == 200
    assert unchecked.json()["checked_by"] is None and unchecked.json()["checked_at"] is None
    assert client.get("/api/v1/pantry", headers=auth_headers).json()["items"] == []
    assert client.patch(item_path, headers=auth_headers, json={"checked": False}).status_code == 200
    assert client.patch(item_path, headers=auth_headers, json={"checked": True}).status_code == 200
    replacement = client.get("/api/v1/pantry", headers=auth_headers).json()["items"]
    assert len(replacement) == 1 and replacement[0]["id"] != pantry["id"]


@pytest.mark.parametrize("remove", ["consume", "delete"])
def test_checked_retry_after_pantry_removal_does_not_resurrect_purchase(  # type: ignore[no-untyped-def]
    client, auth_headers, remove
):
    shop = client.post("/api/v1/lists", headers=auth_headers, json={"name": "Pasar"}).json()
    item = client.post(
        f"/api/v1/lists/{shop['id']}/items",
        headers=auth_headers,
        json={"client_id": "k1", "text": "Bayam"},
    ).json()
    path = f"/api/v1/lists/{shop['id']}/items/{item['id']}"
    checked = client.patch(path, headers=auth_headers, json={"checked": True}).json()
    pantry = client.get("/api/v1/pantry", headers=auth_headers).json()["items"][0]
    if remove == "consume":
        assert (
            client.post(
                "/api/v1/pantry/consume", headers=auth_headers, json={"item_ids": [pantry["id"]]}
            ).status_code
            == 200
        )
    else:
        assert (
            client.delete(f"/api/v1/pantry/{pantry['id']}", headers=auth_headers).status_code == 204
        )
    assert client.patch(path, headers=auth_headers, json={"checked": True}).json() == checked
    assert client.get("/api/v1/pantry", headers=auth_headers).json()["items"] == []
    assert client.patch(path, headers=auth_headers, json={"checked": False}).status_code == 200
    assert client.patch(path, headers=auth_headers, json={"checked": True}).status_code == 200
    assert len(client.get("/api/v1/pantry", headers=auth_headers).json()["items"]) == 1


def test_automatic_pantry_link_is_household_scoped(client, auth_headers, monkeypatch):  # type: ignore[no-untyped-def]
    from app.routers import lists

    monkeypatch.setattr(lists, "MAX_PANTRY_ITEMS", 1)
    shop = client.post("/api/v1/lists", headers=auth_headers, json={"name": "Pasar"}).json()
    item = client.post(
        f"/api/v1/lists/{shop['id']}/items",
        headers=auth_headers,
        json={"client_id": "k1", "text": "Bayam"},
    ).json()
    other = client.post(
        "/api/v1/auth/register",
        json={
            "email": "other@example.com",
            "password": "correct-horse-battery-staple",
            "display_name": "Other",
            "household_name": "Other household",
        },
    ).json()
    headers = {"Authorization": f"Bearer {other['access_token']}"}
    unrelated = _add(client, headers, "Susu", f"list-item-{item['id']}").json()
    path = f"/api/v1/lists/{shop['id']}/items/{item['id']}"
    assert client.patch(path, headers=auth_headers, json={"checked": True}).status_code == 200
    own = client.get("/api/v1/pantry", headers=auth_headers).json()["items"]
    assert len(own) == 1 and own[0]["name"] == "Bayam"
    assert client.patch(path, headers=auth_headers, json={"checked": False}).status_code == 200
    assert client.get("/api/v1/pantry", headers=auth_headers).json()["items"] == []
    assert client.get("/api/v1/pantry", headers=headers).json()["items"] == [unrelated]


def test_ideas_are_stored_and_shared(client, auth_headers, partner, configured, model_reply):  # type: ignore[no-untyped-def]
    old = _add(client, auth_headers, "Ayam", "p1", stored_on="2026-10-01").json()
    _add(client, auth_headers, "Tahu", "p2", stored_on="2026-10-20", use_by="2026-11-02")
    stranger = str(uuid.uuid4())
    reply = {
        "recipes": [
            _recipe("Ayam goreng", [{"pantry_item_id": old["id"], "name": "Ayam", "amount": "1"}]),
            _recipe("Tahu kecap", [{"pantry_item_id": stranger, "name": "Tahu", "amount": "4"}]),
            {**_recipe("Sup ayam", []), "difficulty": "rumit", "minutes": 9000, "servings": 40},
        ]
    }
    model_reply["content"] = f"Ini idenya:\n```json\n{json.dumps(reply)}\n```"
    assert client.get("/api/v1/pantry/ideas/latest", headers=auth_headers).json() == {
        "suggestion": None
    }

    made = client.post(
        "/api/v1/pantry/ideas", headers=auth_headers, json={"note": "tidak pedas", "servings": 4}
    )
    assert made.status_code == 201
    suggestion = made.json()
    assert suggestion["created_by"] == "Owner" and suggestion["note"] == "tidak pedas"
    assert suggestion["servings"] == 4
    titles = [r["title"] for r in suggestion["recipes"]]
    assert titles == ["Ayam goreng", "Tahu kecap", "Sup ayam"]
    assert suggestion["recipes"][0]["uses"][0]["pantry_item_id"] == old["id"]
    assert suggestion["recipes"][1]["uses"][0]["pantry_item_id"] is None
    third = suggestion["recipes"][2]
    assert (third["difficulty"], third["minutes"], third["servings"]) == ("sedang", 600, 12)

    call = model_reply["calls"][0]
    assert call["url"] == "https://llm.example/v1/chat/completions"
    assert call["headers"]["Authorization"] == "Bearer sk-test"
    assert call["body"]["model"] == configured.recipe_model and call["body"]["stream"] is False
    prompt = call["body"]["messages"][1]["content"]
    assert old["id"] in prompt and "tidak pedas" in prompt and "4 orang" in prompt

    latest = client.get("/api/v1/pantry/ideas/latest", headers=partner["headers"]).json()
    assert latest["suggestion"] == suggestion


@pytest.mark.parametrize(
    "content",
    [
        "Maaf, saya tidak bisa membantu.",
        '{"recipes": [{"title": "Tanpa langkah"}]}',
        requests.ConnectionError("boom"),
        requests.Timeout("slow"),
    ],
)
def test_ideas_fail_cleanly_when_model_misbehaves(  # type: ignore[no-untyped-def]
    client, auth_headers, configured, model_reply, db, content
):
    _add(client, auth_headers, "Ayam", "p1")
    model_reply["content"] = content
    failed = client.post("/api/v1/pantry/ideas", headers=auth_headers, json={})
    assert failed.status_code == 502
    assert failed.json()["error"]["code"] == "recipe_service_failed"
    assert db.scalars(select(PantrySuggestion)).all() == []


def test_ideas_need_configuration_and_a_stocked_pantry(  # type: ignore[no-untyped-def]
    client, auth_headers, configured, model_reply, settings
):
    empty = client.post("/api/v1/pantry/ideas", headers=auth_headers, json={})
    assert empty.status_code == 422 and empty.json()["error"]["code"] == "pantry_empty"

    _add(client, auth_headers, "Ayam", "p1")
    app.dependency_overrides[get_settings] = lambda: settings.model_copy(
        update={"recipe_api_url": None}
    )
    off = client.post("/api/v1/pantry/ideas", headers=auth_headers, json={})
    assert off.status_code == 503 and off.json()["error"]["code"] == "recipe_service_unavailable"
    assert model_reply["calls"] == []


def test_ideas_are_limited_per_day(client, auth_headers, configured, model_reply, db):  # type: ignore[no-untyped-def]
    item = _add(client, auth_headers, "Ayam", "p1").json()
    household_id = db.get(PantryItem, uuid.UUID(item["id"])).household_id
    for _ in range(12):
        db.add(PantrySuggestion(household_id=household_id, servings=2, recipes=[]))
    db.commit()
    limited = client.post("/api/v1/pantry/ideas", headers=auth_headers, json={})
    assert limited.status_code == 429
    assert limited.json()["error"]["code"] == "pantry_ideas_limit"
    assert model_reply["calls"] == []


def test_checked_purchase_backfill_preserves_existing_inventory(  # type: ignore[no-untyped-def]
    client, auth_headers, partner, db, monkeypatch
):
    shop = client.post("/api/v1/lists", headers=auth_headers, json={"name": "Pasar"}).json()
    path = f"/api/v1/lists/{shop['id']}"
    rows = [
        client.post(
            f"{path}/items",
            headers=auth_headers,
            json={"client_id": f"k{index}", "text": text, "quantity": "1 kg", "note": "segar"},
        ).json()
        for index, text in enumerate(["Ikan", "Bayam", "Beras", "Belum dibeli"])
    ]
    checked_at = datetime(2026, 10, 20, 16, 30, tzinfo=UTC)
    created_at = datetime(2026, 10, 10, 8, 0, tzinfo=UTC)
    for index, row in enumerate(rows):
        item = db.get(ListItem, uuid.UUID(row["id"]))
        item.created_at = created_at
        item.checked = index < 3
        item.checked_at = checked_at if index != 1 else None
        item.checked_by = partner["user"].id if index < 3 else None
    db.commit()
    existing = _add(
        client, auth_headers, "Beras diedit", f"list-item-{rows[2]['id']}", storage="shelf"
    ).json()
    before = client.get(path, headers=auth_headers).json()
    migration = run_path(
        str(Path(__file__).parents[1] / "alembic/versions/c2e7f9a31b64_checked_items_pantry.py")
    )
    monkeypatch.setattr(op, "get_bind", lambda: db.connection())
    migration["upgrade"]()
    db.commit()
    pantry = client.get("/api/v1/pantry", headers=auth_headers).json()["items"]
    assert len(pantry) == 3
    linked = {item["client_id"]: item for item in pantry}
    fish = linked[f"list-item-{rows[0]['id']}"]
    spinach = linked[f"list-item-{rows[1]['id']}"]
    assert fish["stored_on"] == "2026-10-20" and spinach["stored_on"] == "2026-10-10"
    assert fish["quantity"] == "1 kg" and fish["note"] == "segar"
    assert fish["added_by"] == "Partner" and fish["storage"] == "fridge"
    assert linked[existing["client_id"]] == existing
    assert client.get(path, headers=auth_headers).json() == before
    migration["upgrade"]()
    migration["downgrade"]()
    db.commit()
    assert client.get("/api/v1/pantry", headers=auth_headers).json()["items"] == pantry
