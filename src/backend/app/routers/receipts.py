import hashlib
import uuid
from datetime import UTC, date
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field, field_validator, model_validator
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import Settings, get_settings
from app.database import get_db
from app.errors import ApiError
from app.grocery_receipts import (
    MAX_LINES,
    MAX_PHOTO_CHARS,
    MAX_PHOTOS,
    MAX_PRICE,
    ParsedGroceries,
    ReceiptLine,
    read_groceries,
)
from app.models import AccountKind, Category, FinancialAccount
from app.pantry_models import PantryItem
from app.rate_limit import limiter
from app.receipt_parser import parse_receipt_image, require_vision, safe_uuid
from app.routers.pantry import MAX_PANTRY_ITEMS, names, pantry_count, today_utc
from app.routers.stock import stock_writer
from app.routers.transactions import _ensure_writer, _visible_account_filter
from app.schemas import ReceiptParseRequest, ReceiptParseResponse
from app.security import AuthContext, get_auth_context
from app.stock import (
    MAX_QUANTITY,
    Purchase,
    StockGroup,
    clean_unit,
    convert,
    from_milli,
    household_items,
    lock_household,
    restock,
    to_milli,
)
from app.stock_models import GroceryReceipt, StockItem, StockMovement

router = APIRouter(prefix="/receipts", tags=["receipts"])
Auth = Annotated[AuthContext, Depends(get_auth_context)]

SCANS_PER_HOUR = 30


class ReceiptPhoto(BaseModel):
    image_base64: str = Field(min_length=16, max_length=MAX_PHOTO_CHARS)
    mime_type: Literal["image/jpeg", "image/png", "image/webp"] = "image/jpeg"


class GroceryParseInput(BaseModel):
    photos: list[ReceiptPhoto] = Field(min_length=1, max_length=MAX_PHOTOS)


class GroceryLineInput(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    quantity: float | None = Field(default=None, gt=0, le=MAX_QUANTITY, allow_inf_nan=False)
    unit: str = Field(default="pcs", max_length=16)
    destination: Literal["fridge", "freezer", "shelf", "stock"]
    group: StockGroup | None = None
    # The existing item to add to; the quantity is then in that item's unit.
    stock_item_id: uuid.UUID | None = None

    @field_validator("name")
    @classmethod
    def required_name(cls, value: str) -> str:
        cleaned = " ".join(value.split())
        if not cleaned:
            raise ValueError("Name is required")
        return cleaned

    @field_validator("unit")
    @classmethod
    def known_unit(cls, value: str) -> str:
        return clean_unit(value)

    @model_validator(mode="after")
    def counted_goods(self) -> "GroceryLineInput":
        if self.destination == "stock" and (self.quantity is None or to_milli(self.quantity) == 0):
            raise ValueError("Household goods need a quantity")
        return self


class GrocerySaveInput(BaseModel):
    client_id: str = Field(min_length=1, max_length=64)
    store: str | None = Field(default=None, max_length=80)
    purchased_on: date | None = None
    total_atomic: int | None = Field(default=None, gt=0, le=MAX_PRICE)
    items: list[GroceryLineInput] = Field(min_length=1, max_length=MAX_LINES)

    @field_validator("store")
    @classmethod
    def optional(cls, value: str | None) -> str | None:
        return " ".join(value.split()) or None if value else None


def _line_json(line: ReceiptLine) -> dict[str, Any]:
    quantity, unit = line.quantity, line.unit
    if line.match is not None and quantity is not None:
        # Reviewed in the unit the stock already counts in, so "+2" means the same to both.
        unit = line.match.unit
        quantity = from_milli(convert(to_milli(quantity), line.unit, unit))
    return {
        "raw": line.raw,
        "name": line.name,
        "quantity": quantity,
        "unit": unit,
        "price_atomic": line.price,
        "destination": line.destination,
        "group": line.group,
        "confidence": line.confidence,
        "unsure": line.unsure,
        "match": None
        if line.match is None
        else {
            "id": str(line.match.id),
            "name": line.match.name,
            "quantity": from_milli(line.match.quantity_milli),
            "unit": line.match.unit,
        },
    }


def _already_saved(
    db: Session, auth: AuthContext, parsed: ParsedGroceries
) -> dict[str, Any] | None:
    """Someone at home may have scanned the same receipt already."""
    if parsed.total is None or parsed.purchased_on is None:
        return None
    twin = db.scalar(
        select(GroceryReceipt)
        .where(
            GroceryReceipt.household_id == auth.household.id,
            GroceryReceipt.purchased_on == parsed.purchased_on,
            GroceryReceipt.total_atomic == parsed.total,
        )
        .order_by(GroceryReceipt.created_at.desc())
        .limit(1)
    )
    if twin is None:
        return None
    created_at = twin.created_at
    return {
        "saved_at": (
            created_at.replace(tzinfo=UTC) if created_at.tzinfo is None else created_at
        ).isoformat(),
        "saved_by": names(db, {twin.created_by}).get(twin.created_by) if twin.created_by else None,
    }


@router.post("/groceries/parse")
def parse_groceries(
    payload: GroceryParseInput,
    auth: Auth,
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Read a receipt for review. Nothing is stored, neither the photos nor the lines."""
    stock_writer(auth)
    require_vision(settings)
    limiter.check(f"grocery-receipt:{auth.household.id}", SCANS_PER_HOUR, 3600)
    items = household_items(db, auth.household.id)
    # End the read transaction so no connection idles inside one during the slow model call.
    db.commit()
    parsed = read_groceries(
        settings, [(photo.mime_type, photo.image_base64) for photo in payload.photos], items
    )
    return {
        "store": parsed.store,
        "purchased_on": parsed.purchased_on.isoformat() if parsed.purchased_on else None,
        "currency": "IDR",
        "total_atomic": parsed.total,
        "lines_total_atomic": parsed.lines_total,
        "total_status": parsed.total_status,
        "incomplete": parsed.incomplete,
        "already_saved": _already_saved(db, auth, parsed),
        "items": [_line_json(line) for line in parsed.lines],
    }


def _quantity_text(quantity: float | None, unit: str) -> str | None:
    if quantity is None:
        return None
    return f"{from_milli(to_milli(quantity))} {unit}".replace(".", ",")


def _receipt_json(db: Session, receipt: GroceryReceipt) -> dict[str, Any]:
    stock = db.execute(
        select(StockItem, StockMovement)
        .join(StockMovement, StockMovement.item_id == StockItem.id)
        .where(
            StockMovement.household_id == receipt.household_id,
            StockMovement.client_id.startswith(f"receipt-{receipt.id}-", autoescape=True),
        )
        .order_by(StockItem.name)
    ).all()
    return {
        "id": str(receipt.id),
        "store": receipt.store,
        "purchased_on": receipt.purchased_on.isoformat() if receipt.purchased_on else None,
        "total_atomic": receipt.total_atomic,
        "pantry_count": receipt.pantry_count,
        "stock_count": receipt.stock_count,
        "stock": [
            {
                "id": str(item.id),
                "name": item.name,
                "added": from_milli(movement.applied_milli),
                "quantity": from_milli(item.quantity_milli),
                "unit": item.unit,
                "created": movement.created_item,
            }
            for item, movement in stock
        ],
    }


def _replayed(
    db: Session, auth: AuthContext, payload: GrocerySaveInput, digest: str
) -> dict[str, Any] | None:
    receipt = db.scalar(
        select(GroceryReceipt).where(
            GroceryReceipt.household_id == auth.household.id,
            GroceryReceipt.client_id == payload.client_id,
        )
    )
    if receipt is None:
        return None
    if receipt.content_hash != digest:
        raise ApiError(
            409,
            "receipt_already_saved",
            "Struk ini sudah tersimpan di percobaan sebelumnya. Perubahan terakhir tidak ikut.",
        )
    return _receipt_json(db, receipt)


@router.post("/groceries", status_code=201)
def save_groceries(
    payload: GrocerySaveInput, auth: Auth, db: Session = Depends(get_db)
) -> dict[str, Any]:
    """Save every reviewed line, or none of them, once per client id."""
    stock_writer(auth)
    digest = hashlib.sha256(payload.model_dump_json(exclude={"client_id"}).encode()).hexdigest()
    lock_household(db, auth.household.id)
    replay = _replayed(db, auth, payload, digest)
    if replay is not None:
        return replay
    food = [item for item in payload.items if item.destination != "stock"]
    if food and pantry_count(db, auth.household.id) + len(food) > MAX_PANTRY_ITEMS:
        raise ApiError(
            422,
            "pantry_limit",
            f"Dapur hanya muat {MAX_PANTRY_ITEMS} bahan. Hapus yang sudah habis dulu.",
        )
    today = today_utc()
    stored_on = min(payload.purchased_on or today, today)
    receipt = GroceryReceipt(
        id=uuid.uuid4(),
        household_id=auth.household.id,
        client_id=payload.client_id,
        content_hash=digest,
        store=payload.store,
        purchased_on=payload.purchased_on,
        total_atomic=payload.total_atomic,
        pantry_count=len(food),
        stock_count=len(payload.items) - len(food),
        created_by=auth.user.id,
    )
    try:
        db.add(receipt)
        db.flush()
        for index, item in enumerate(payload.items):
            line_id = f"receipt-{receipt.id}-{index}"
            if item.destination == "stock" and item.quantity is not None:
                _restock_line(db, auth, item, line_id)
                continue
            db.add(
                PantryItem(
                    household_id=auth.household.id,
                    client_id=line_id,
                    name=item.name,
                    quantity=_quantity_text(item.quantity, item.unit),
                    storage=item.destination,
                    stored_on=stored_on,
                    added_by=auth.user.id,
                )
            )
        db.commit()
    except ApiError:
        db.rollback()
        raise
    except IntegrityError as error:
        db.rollback()
        replay = _replayed(db, auth, payload, digest)
        if replay is not None:
            return replay
        raise ApiError(409, "receipt_retry", "Struk sedang disimpan. Coba lagi.") from error
    return _receipt_json(db, receipt)


def _restock_line(db: Session, auth: AuthContext, item: GroceryLineInput, line_id: str) -> None:
    chosen = (
        db.scalar(
            select(StockItem).where(
                StockItem.id == item.stock_item_id, StockItem.household_id == auth.household.id
            )
        )
        if item.stock_item_id
        else None
    )
    restock(
        db,
        auth.household.id,
        Purchase(
            name=item.name,
            milli=to_milli(item.quantity or 0),
            unit=chosen.unit if chosen else item.unit,
            client_id=line_id,
            user_id=auth.user.id,
            group=item.group,
            item_id=chosen.id if chosen else None,
        ),
    )


@router.post("/parse", response_model=ReceiptParseResponse)
def parse_receipt(
    payload: ReceiptParseRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> ReceiptParseResponse:
    _ensure_writer(auth)
    categories = db.scalars(
        select(Category)
        .where(Category.household_id == auth.household.id)
        .order_by(Category.category_type, Category.name)
    ).all()
    accounts = db.scalars(
        select(FinancialAccount)
        .where(
            FinancialAccount.household_id == auth.household.id,
            FinancialAccount.kind != AccountKind.EQUITY,
            FinancialAccount.status == "active",
            (FinancialAccount.visibility == "household") | _visible_account_filter(auth),
        )
        .order_by(FinancialAccount.name)
    ).all()

    parsed = parse_receipt_image(
        image_base64=payload.image_base64,
        mime_type=payload.mime_type,
        hint=payload.hint,
        categories=categories,
        accounts=accounts,
        settings=get_settings(),
    )
    cat_uuid = safe_uuid(parsed.category_id)
    acct_uuid = safe_uuid(parsed.account_id)
    cat_name = next((c.name for c in categories if c.id == cat_uuid), None)
    acct_name = next((a.name for a in accounts if a.id == acct_uuid), None)

    return ReceiptParseResponse(
        amount_atomic=parsed.amount_atomic,
        currency=parsed.currency,
        description=parsed.description,
        occurred_at=parsed.occurred_at,
        transaction_type=parsed.transaction_type,
        suggested_category_id=cat_uuid if cat_name else None,
        suggested_category_name=cat_name,
        suggested_account_id=acct_uuid if acct_name else None,
        suggested_account_name=acct_name,
        confidence=parsed.confidence,
        notes=parsed.notes,
    )
