import uuid
from datetime import UTC, date, datetime, time, timedelta
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field, field_validator
from sqlalchemy import delete, func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import Settings, get_settings
from app.database import get_db
from app.errors import ApiError
from app.models import MembershipRole, User
from app.pantry_models import PantryItem, PantrySuggestion
from app.recipes import suggest_recipes
from app.security import AuthContext, get_auth_context

router = APIRouter(prefix="/pantry", tags=["pantry"])
Auth = Annotated[AuthContext, Depends(get_auth_context)]

MAX_PANTRY_ITEMS = 500
MAX_IDEAS_PER_DAY = 12

Storage = Literal["fridge", "freezer", "shelf"]


def _clean(value: str | None) -> str | None:
    if value is None:
        return None
    value = " ".join(value.split())
    return value or None


def _required_name(value: str) -> str:
    cleaned = _clean(value)
    if not cleaned:
        raise ValueError("Name is required")
    return cleaned


def today_utc() -> date:
    return datetime.now(UTC).date()


class PantryInput(BaseModel):
    client_id: str = Field(min_length=1, max_length=64)
    name: str = Field(min_length=1, max_length=120)
    quantity: str | None = Field(default=None, max_length=40)
    storage: Storage = "fridge"
    stored_on: date | None = None
    use_by: date | None = None
    note: str | None = Field(default=None, max_length=240)

    @field_validator("name")
    @classmethod
    def required_name(cls, value: str) -> str:
        return _required_name(value)

    @field_validator("quantity", "note")
    @classmethod
    def optional(cls, value: str | None) -> str | None:
        return _clean(value)


class PantryEdit(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=120)
    quantity: str | None = Field(default=None, max_length=40)
    storage: Storage | None = None
    stored_on: date | None = None
    use_by: date | None = None
    note: str | None = Field(default=None, max_length=240)

    @field_validator("name")
    @classmethod
    def required_name(cls, value: str | None) -> str | None:
        return None if value is None else _required_name(value)

    @field_validator("quantity", "note")
    @classmethod
    def optional(cls, value: str | None) -> str | None:
        return _clean(value)


class ConsumeInput(BaseModel):
    item_ids: list[uuid.UUID] = Field(min_length=1, max_length=MAX_PANTRY_ITEMS)


class IdeasInput(BaseModel):
    note: str | None = Field(default=None, max_length=240)
    servings: int = Field(default=2, ge=1, le=12)

    @field_validator("note")
    @classmethod
    def optional(cls, value: str | None) -> str | None:
        return _clean(value)


def _utc(value: datetime | None) -> str | None:
    if value is None:
        return None
    return (value.replace(tzinfo=UTC) if value.tzinfo is None else value).isoformat()


def _writer(auth: AuthContext) -> None:
    if auth.membership.role in {MembershipRole.VIEWER, MembershipRole.CHILD}:
        raise ApiError(403, "pantry_read_only", "Your role can read the pantry but not change it")


def names(db: Session, ids: set[uuid.UUID | None]) -> dict[uuid.UUID, str]:
    wanted = {value for value in ids if value}
    if not wanted:
        return {}
    return {
        user.id: user.display_name for user in db.scalars(select(User).where(User.id.in_(wanted)))
    }


def pantry_item_json(item: PantryItem, users: dict[uuid.UUID, str]) -> dict[str, Any]:
    return {
        "id": str(item.id),
        "client_id": item.client_id,
        "name": item.name,
        "quantity": item.quantity,
        "storage": item.storage,
        "stored_on": item.stored_on.isoformat(),
        "use_by": item.use_by.isoformat() if item.use_by else None,
        "note": item.note,
        "added_by": users.get(item.added_by) if item.added_by else None,
        "created_at": _utc(item.created_at),
    }


def pantry_count(db: Session, household_id: uuid.UUID) -> int:
    return (
        db.scalar(select(func.count(PantryItem.id)).where(PantryItem.household_id == household_id))
        or 0
    )


def _items(db: Session, household_id: uuid.UUID) -> list[PantryItem]:
    return list(
        db.scalars(
            select(PantryItem)
            .where(PantryItem.household_id == household_id)
            .order_by(PantryItem.stored_on, PantryItem.created_at)
        )
    )


def _items_json(db: Session, household_id: uuid.UUID) -> dict[str, Any]:
    items = _items(db, household_id)
    users = names(db, {item.added_by for item in items})
    return {"items": [pantry_item_json(item, users) for item in items]}


def _owned(db: Session, auth: AuthContext, item_id: uuid.UUID) -> PantryItem:
    item = db.scalar(
        select(PantryItem).where(
            PantryItem.id == item_id, PantryItem.household_id == auth.household.id
        )
    )
    if item is None:
        raise ApiError(404, "pantry_item_not_found", "Pantry item not found")
    return item


def _suggestion_json(suggestion: PantrySuggestion, users: dict[uuid.UUID, str]) -> dict[str, Any]:
    return {
        "id": str(suggestion.id),
        "created_at": _utc(suggestion.created_at),
        "created_by": users.get(suggestion.created_by) if suggestion.created_by else None,
        "note": suggestion.note,
        "servings": suggestion.servings,
        "recipes": suggestion.recipes,
    }


@router.get("")
def pantry(auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    return _items_json(db, auth.household.id)


@router.post("", status_code=201)
def add_item(payload: PantryInput, auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    _writer(auth)
    replay = db.scalar(
        select(PantryItem).where(
            PantryItem.household_id == auth.household.id,
            PantryItem.client_id == payload.client_id,
        )
    )
    if replay is not None:
        return pantry_item_json(replay, names(db, {replay.added_by}))
    if pantry_count(db, auth.household.id) >= MAX_PANTRY_ITEMS:
        raise ApiError(422, "pantry_limit", "Remove used items before adding more")
    item = PantryItem(
        household_id=auth.household.id,
        client_id=payload.client_id,
        name=payload.name,
        quantity=payload.quantity,
        storage=payload.storage,
        stored_on=payload.stored_on or today_utc(),
        use_by=payload.use_by,
        note=payload.note,
        added_by=auth.user.id,
    )
    db.add(item)
    try:
        db.commit()
    except IntegrityError as error:
        db.rollback()
        raise ApiError(409, "pantry_item_retry", "Item is being saved; retry") from error
    return pantry_item_json(item, names(db, {item.added_by}))


@router.patch("/{item_id}")
def edit_item(
    item_id: uuid.UUID, payload: PantryEdit, auth: Auth, db: Session = Depends(get_db)
) -> dict[str, Any]:
    _writer(auth)
    item = _owned(db, auth, item_id)
    fields = payload.model_fields_set
    if payload.name is not None:
        item.name = payload.name
    if payload.storage is not None:
        item.storage = payload.storage
    if payload.stored_on is not None:
        item.stored_on = payload.stored_on
    if "quantity" in fields:
        item.quantity = payload.quantity
    if "use_by" in fields:
        item.use_by = payload.use_by
    if "note" in fields:
        item.note = payload.note
    db.commit()
    return pantry_item_json(item, names(db, {item.added_by}))


@router.delete("/{item_id}", status_code=204)
def delete_item(item_id: uuid.UUID, auth: Auth, db: Session = Depends(get_db)) -> None:
    _writer(auth)
    db.delete(_owned(db, auth, item_id))
    db.commit()


@router.post("/consume")
def consume(payload: ConsumeInput, auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    _writer(auth)
    db.execute(
        delete(PantryItem).where(
            PantryItem.household_id == auth.household.id,
            PantryItem.id.in_(set(payload.item_ids)),
        )
    )
    db.commit()
    return _items_json(db, auth.household.id)


@router.post("/ideas", status_code=201)
def ideas(
    payload: IdeasInput,
    auth: Auth,
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    _writer(auth)
    if not settings.recipe_api_url:
        raise ApiError(503, "recipe_service_unavailable", "Cooking ideas are not configured")
    today = today_utc()
    day_start = datetime.combine(today, time.min, tzinfo=UTC)
    made_today = db.scalar(
        select(func.count(PantrySuggestion.id)).where(
            PantrySuggestion.household_id == auth.household.id,
            PantrySuggestion.created_at >= day_start,
            PantrySuggestion.created_at < day_start + timedelta(days=1),
        )
    )
    if (made_today or 0) >= MAX_IDEAS_PER_DAY:
        raise ApiError(429, "pantry_ideas_limit", "That is enough cooking ideas for today")
    items = _items(db, auth.household.id)
    if not items:
        raise ApiError(422, "pantry_empty", "Add something to the pantry first")
    # End the read transaction so no connection idles inside one during the slow model call.
    db.commit()
    recipes = suggest_recipes(settings, items, payload.note, payload.servings, today)
    suggestion = PantrySuggestion(
        household_id=auth.household.id,
        created_by=auth.user.id,
        note=payload.note,
        servings=payload.servings,
        recipes=recipes,
    )
    db.add(suggestion)
    db.commit()
    return _suggestion_json(suggestion, names(db, {suggestion.created_by}))


@router.get("/ideas/latest")
def latest_ideas(auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    suggestion = db.scalar(
        select(PantrySuggestion)
        .where(PantrySuggestion.household_id == auth.household.id)
        .order_by(PantrySuggestion.created_at.desc())
        .limit(1)
    )
    if suggestion is None:
        return {"suggestion": None}
    return {"suggestion": _suggestion_json(suggestion, names(db, {suggestion.created_by}))}
