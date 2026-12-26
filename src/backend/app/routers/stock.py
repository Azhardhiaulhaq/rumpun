import uuid
from datetime import UTC, datetime
from typing import Annotated, Any

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field, field_validator
from sqlalchemy import func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.database import get_db
from app.errors import ApiError
from app.list_models import HouseholdList, ListItem
from app.list_notifications import queue_item_added
from app.models import MembershipRole, utcnow
from app.pantry_models import PantryItem
from app.routers.pantry import names
from app.security import AuthContext, get_auth_context
from app.stock import (
    MAX_QUANTITY,
    MAX_STOCK_ITEMS,
    Purchase,
    StockGroup,
    classify,
    clean_unit,
    default_minimum,
    ensure_room,
    from_milli,
    household_items,
    is_measure,
    lock_household,
    lock_item,
    match_key,
    move,
    parse_quantity,
    restock,
    to_milli,
)
from app.stock_models import StockItem, StockMovement

router = APIRouter(prefix="/stock", tags=["stock"])
Auth = Annotated[AuthContext, Depends(get_auth_context)]

MAX_LIST_ITEMS = 500
DEFAULT_LIST_NAME = "Belanja rumah"
_STATUS_ORDER = {"out": 0, "low": 1, "ok": 2}


def _clean(value: str | None) -> str | None:
    if value is None:
        return None
    return " ".join(value.split()) or None


def _required_name(value: str) -> str:
    cleaned = _clean(value)
    if not cleaned:
        raise ValueError("Name is required")
    return cleaned


Quantity = Annotated[float, Field(ge=0, le=MAX_QUANTITY, allow_inf_nan=False)]


class StockInput(BaseModel):
    client_id: str = Field(min_length=1, max_length=64)
    name: str = Field(min_length=1, max_length=120)
    group: StockGroup | None = None
    quantity: Quantity = 1
    unit: str = Field(default="pcs", max_length=16)
    min_quantity: Quantity | None = None
    note: str | None = Field(default=None, max_length=240)

    @field_validator("name")
    @classmethod
    def required_name(cls, value: str) -> str:
        return _required_name(value)

    @field_validator("unit")
    @classmethod
    def known_unit(cls, value: str) -> str:
        return clean_unit(value)

    @field_validator("note")
    @classmethod
    def optional(cls, value: str | None) -> str | None:
        return _clean(value)


class StockEdit(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=120)
    group: StockGroup | None = None
    # A recount replaces the number, so it must name the number it replaces.
    quantity: Quantity | None = None
    expected_quantity: Quantity | None = None
    unit: str | None = Field(default=None, max_length=16)
    min_quantity: Quantity | None = None
    note: str | None = Field(default=None, max_length=240)

    @field_validator("name")
    @classmethod
    def required_name(cls, value: str | None) -> str | None:
        return None if value is None else _required_name(value)

    @field_validator("unit")
    @classmethod
    def known_unit(cls, value: str | None) -> str | None:
        return None if value is None else clean_unit(value)

    @field_validator("note")
    @classmethod
    def optional(cls, value: str | None) -> str | None:
        return _clean(value)


class AdjustInput(BaseModel):
    client_id: str = Field(min_length=1, max_length=64)
    delta: float = Field(ge=-1000, le=1000, allow_inf_nan=False)

    @field_validator("delta")
    @classmethod
    def not_zero(cls, value: float) -> float:
        if to_milli(value) == 0:
            raise ValueError("Delta must change the quantity")
        return value


class ToListInput(BaseModel):
    # Omitted: every item that is low or used up and not already on a list.
    item_ids: list[uuid.UUID] | None = Field(default=None, min_length=1, max_length=MAX_STOCK_ITEMS)
    list_id: uuid.UUID | None = None


class FromPantryInput(BaseModel):
    pantry_item_id: uuid.UUID


def _utc(value: datetime) -> str:
    return (value.replace(tzinfo=UTC) if value.tzinfo is None else value).isoformat()


def stock_writer(auth: AuthContext) -> None:
    if auth.membership.role in {MembershipRole.VIEWER, MembershipRole.CHILD}:
        raise ApiError(
            403, "stock_read_only", "Peranmu hanya bisa melihat stok, belum bisa mengubahnya."
        )


def status_of(item: StockItem) -> str:
    if item.quantity_milli == 0:
        return "out"
    return "low" if item.quantity_milli <= item.min_milli else "ok"


def _listed(
    db: Session, household_id: uuid.UUID, items: list[StockItem]
) -> dict[uuid.UUID, dict[str, str]]:
    """Which open shopping list already asks for each item."""
    by_key = {item.match_key: item.id for item in items}
    found: dict[uuid.UUID, dict[str, str]] = {}
    for text, stock_item_id, list_id, list_name in db.execute(
        select(ListItem.text, ListItem.stock_item_id, HouseholdList.id, HouseholdList.name)
        .join(HouseholdList, HouseholdList.id == ListItem.list_id)
        .where(HouseholdList.household_id == household_id, ListItem.checked.is_(False))
        .order_by(HouseholdList.updated_at)
    ):
        target = stock_item_id or by_key.get(match_key(text))
        if target is not None:
            found[target] = {"id": str(list_id), "name": list_name}
    return found


def _shopping_list(db: Session, household_id: uuid.UUID) -> HouseholdList | None:
    return db.scalar(
        select(HouseholdList)
        .where(HouseholdList.household_id == household_id, HouseholdList.kind == "checklist")
        .order_by(HouseholdList.updated_at.desc())
        .limit(1)
    )


def _json(
    item: StockItem, users: dict[uuid.UUID, str], listed: dict[uuid.UUID, dict[str, str]]
) -> dict[str, Any]:
    return {
        "id": str(item.id),
        "client_id": item.client_id,
        "name": item.name,
        "group": item.group,
        "quantity": from_milli(item.quantity_milli),
        "unit": item.unit,
        "min_quantity": from_milli(item.min_milli),
        "status": status_of(item),
        "note": item.note,
        "added_by": users.get(item.added_by) if item.added_by else None,
        "created_at": _utc(item.created_at),
        "updated_at": _utc(item.updated_at),
        "on_list": listed.get(item.id),
    }


def stock_item_json(db: Session, item: StockItem) -> dict[str, Any]:
    return _json(item, names(db, {item.added_by}), _listed(db, item.household_id, [item]))


def _stock_json(db: Session, household_id: uuid.UUID) -> dict[str, Any]:
    items = household_items(db, household_id)
    items.sort(key=lambda item: (_STATUS_ORDER[status_of(item)], item.name.casefold()))
    users = names(db, {item.added_by for item in items})
    listed = _listed(db, household_id, items)
    target = _shopping_list(db, household_id)
    return {
        "items": [_json(item, users, listed) for item in items],
        "shopping_list": {"id": str(target.id), "name": target.name} if target else None,
    }


def _locked(db: Session, auth: AuthContext, item_id: uuid.UUID) -> StockItem:
    item = lock_item(db, auth.household.id, item_id)
    if item is None:
        raise ApiError(404, "stock_item_not_found", "Barang ini sudah dihapus dari stok.")
    return item


def _name_taken(name: str) -> ApiError:
    return ApiError(409, "stock_name_taken", f"{name} sudah ada di stok. Tambah jumlahnya di sana.")


def _with_key(db: Session, household_id: uuid.UUID, name: str) -> StockItem | None:
    return db.scalar(
        select(StockItem).where(
            StockItem.household_id == household_id, StockItem.match_key == match_key(name)
        )
    )


@router.get("")
def stock(auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    return _stock_json(db, auth.household.id)


@router.post("", status_code=201)
def add_item(payload: StockInput, auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    stock_writer(auth)
    lock_household(db, auth.household.id)
    replay = db.scalar(
        select(StockItem).where(
            StockItem.household_id == auth.household.id, StockItem.client_id == payload.client_id
        )
    )
    if replay is not None:
        return stock_item_json(db, replay)
    if _with_key(db, auth.household.id, payload.name) is not None:
        raise _name_taken(payload.name)
    ensure_room(db, auth.household.id)
    quantity = to_milli(payload.quantity)
    item = StockItem(
        household_id=auth.household.id,
        client_id=payload.client_id,
        name=payload.name,
        match_key=match_key(payload.name),
        group=payload.group or classify(payload.name) or "other",
        quantity_milli=quantity,
        min_milli=(
            default_minimum(quantity)
            if payload.min_quantity is None
            else to_milli(payload.min_quantity)
        ),
        unit=payload.unit,
        note=payload.note,
        added_by=auth.user.id,
    )
    db.add(item)
    try:
        db.commit()
    except IntegrityError as error:
        db.rollback()
        raise ApiError(409, "stock_item_retry", "Barang sedang disimpan. Coba lagi.") from error
    return stock_item_json(db, item)


@router.patch("/{item_id}")
def edit_item(
    item_id: uuid.UUID, payload: StockEdit, auth: Auth, db: Session = Depends(get_db)
) -> dict[str, Any]:
    stock_writer(auth)
    lock_household(db, auth.household.id)
    item = _locked(db, auth, item_id)
    fields = payload.model_fields_set
    if payload.name is not None:
        twin = _with_key(db, auth.household.id, payload.name)
        if twin is not None and twin.id != item.id:
            db.rollback()
            raise _name_taken(payload.name)
        item.name = payload.name
        item.match_key = match_key(payload.name)
    if payload.quantity is not None:
        wanted = to_milli(payload.quantity)
        expected = (
            None if payload.expected_quantity is None else to_milli(payload.expected_quantity)
        )
        # Already at the requested count: a retry whose first answer was lost.
        if item.quantity_milli not in {wanted, expected}:
            current = item.quantity_milli
            db.rollback()
            raise ApiError(
                409,
                "stock_conflict",
                "Jumlahnya baru saja diubah anggota lain. Periksa lalu simpan lagi.",
                details={"quantity": from_milli(current)},
            )
        item.quantity_milli = wanted
    if payload.group is not None:
        item.group = payload.group
    if payload.unit is not None:
        item.unit = payload.unit
    if payload.min_quantity is not None:
        item.min_milli = to_milli(payload.min_quantity)
    if "note" in fields:
        item.note = payload.note
    item.edited_at = utcnow()
    db.commit()
    return stock_item_json(db, item)


@router.delete("/{item_id}", status_code=204)
def delete_item(item_id: uuid.UUID, auth: Auth, db: Session = Depends(get_db)) -> None:
    stock_writer(auth)
    item = _locked(db, auth, item_id)
    for movement in db.scalars(select(StockMovement).where(StockMovement.item_id == item.id)):
        db.delete(movement)
    for row in db.scalars(select(ListItem).where(ListItem.stock_item_id == item.id)):
        row.stock_item_id = None
    db.flush()
    db.delete(item)
    db.commit()


@router.post("/{item_id}/adjust")
def adjust(
    item_id: uuid.UUID, payload: AdjustInput, auth: Auth, db: Session = Depends(get_db)
) -> dict[str, Any]:
    """Use or add some of an item. The delta is applied once per client id."""
    stock_writer(auth)
    item = _locked(db, auth, item_id)
    delta = to_milli(payload.delta)
    replay = db.scalar(
        select(StockMovement).where(
            StockMovement.household_id == auth.household.id,
            StockMovement.client_id == payload.client_id,
        )
    )
    if replay is not None:
        if replay.item_id != item.id or replay.requested_milli != delta:
            db.rollback()
            raise ApiError(
                409, "stock_adjust_reused", "Perubahan ini sudah dipakai untuk catatan lain."
            )
        db.commit()
        return stock_item_json(db, item)
    move(db, item, client_id=payload.client_id, delta_milli=delta, user_id=auth.user.id)
    try:
        db.commit()
    except IntegrityError as error:
        db.rollback()
        raise ApiError(409, "stock_item_retry", "Barang sedang disimpan. Coba lagi.") from error
    return stock_item_json(db, item)


@router.post("/from-pantry", status_code=201)
def from_pantry(
    payload: FromPantryInput, auth: Auth, db: Session = Depends(get_db)
) -> dict[str, Any]:
    """Correct a household good that was stored as food, as one step."""
    stock_writer(auth)
    lock_household(db, auth.household.id)
    pantry = db.scalar(
        select(PantryItem).where(
            PantryItem.id == payload.pantry_item_id, PantryItem.household_id == auth.household.id
        )
    )
    if pantry is None:
        raise ApiError(404, "pantry_item_not_found", "Barang ini sudah tidak ada di dapur.")
    milli, unit = parse_quantity(pantry.quantity)
    # Keeping a checked list row's key lets unchecking that row still undo the purchase.
    from_list = pantry.client_id.startswith("list-item-")
    try:
        stored = restock(
            db,
            auth.household.id,
            Purchase(
                name=pantry.name,
                milli=milli,
                unit=unit,
                client_id=pantry.client_id if from_list else f"pantry-{pantry.id}",
                user_id=auth.user.id,
                note=pantry.note or (pantry.quantity if is_measure(unit) else None),
            ),
        )
        db.delete(pantry)
        db.commit()
    except (ApiError, IntegrityError) as error:
        db.rollback()
        if isinstance(error, ApiError):
            raise
        raise ApiError(409, "stock_item_retry", "Barang sedang disimpan. Coba lagi.") from error
    return stock_item_json(db, stored.item)


def _lock_target(
    db: Session, household_id: uuid.UUID, list_id: uuid.UUID | None
) -> HouseholdList | None:
    """The checklist to add to, locked before the household as checking an item does."""
    while True:
        if list_id is None:
            target = _shopping_list(db, household_id)
        else:
            target = db.scalar(
                select(HouseholdList).where(
                    HouseholdList.id == list_id,
                    HouseholdList.household_id == household_id,
                    HouseholdList.kind == "checklist",
                )
            )
            if target is None:
                raise ApiError(404, "list_not_found", "Daftar ini sudah dihapus.")
        if target is not None:
            db.execute(
                select(HouseholdList.id).where(HouseholdList.id == target.id).with_for_update()
            )
        lock_household(db, household_id)
        if target is not None or _shopping_list(db, household_id) is None:
            return target
        # Another phone created the first list while this one waited; use that one.
        db.rollback()


@router.post("/to-list")
def to_list(payload: ToListInput, auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    """Put goods to buy on a shopping list; items already waiting on a list are left alone."""
    stock_writer(auth)
    household_id = auth.household.id
    target = _lock_target(db, household_id, payload.list_id)

    items = household_items(db, household_id)
    listed = _listed(db, household_id, items)
    wanted = set(payload.item_ids) if payload.item_ids is not None else None
    chosen = [
        item
        for item in items
        if item.id not in listed
        and (item.id in wanted if wanted is not None else status_of(item) != "ok")
    ]
    chosen.sort(key=lambda item: (_STATUS_ORDER[status_of(item)], item.name.casefold()))
    if chosen and target is None:
        target = HouseholdList(
            household_id=household_id,
            name=DEFAULT_LIST_NAME,
            kind="checklist",
            icon="home",
            tint="sage",
            body="",
            created_by=auth.user.id,
        )
        db.add(target)
        db.flush()
    if chosen and target is not None:
        count, last = db.execute(
            select(func.count(ListItem.id), func.max(ListItem.position)).where(
                ListItem.list_id == target.id
            )
        ).one()
        if count + len(chosen) > MAX_LIST_ITEMS:
            db.rollback()
            raise ApiError(
                422,
                "list_item_limit",
                "Daftar ini sudah penuh. Hapus barang yang sudah dibeli dulu.",
            )
        for offset, item in enumerate(chosen, start=1):
            row = ListItem(
                list_id=target.id,
                client_id=f"stock-{uuid.uuid4()}",
                text=item.name,
                position=(last or 0) + offset,
                added_by=auth.user.id,
                stock_item_id=item.id,
            )
            db.add(row)
            db.flush()
            queue_item_added(db, target, row, auth.user)
        target.updated_at = utcnow()
    db.commit()
    return {
        "list": {"id": str(target.id), "name": target.name} if target else None,
        "added": [item.name for item in chosen],
        **_stock_json(db, household_id),
    }
