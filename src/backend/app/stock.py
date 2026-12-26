"""Household goods: what counts as one, how purchases reach it, and how they are undone."""

import re
import uuid
from dataclasses import dataclass
from decimal import ROUND_HALF_UP, Decimal
from typing import Literal

from sqlalchemy import func, select, update
from sqlalchemy.orm import Session

from app.errors import ApiError
from app.models import Household, utcnow
from app.stock_models import StockItem, StockMovement

StockGroup = Literal["bath", "clean", "kitchen", "health", "other"]
STOCK_GROUPS: tuple[StockGroup, ...] = ("bath", "clean", "kitchen", "health", "other")

MAX_STOCK_ITEMS = 500
MILLI = 1000
MAX_QUANTITY = 99_999
MAX_MILLI = MAX_QUANTITY * MILLI

# Whole words, so "pel" never matches "apel" and "pasta" alone stays food.
# Groups are searched in order; food that shares a word is listed in _FOOD.
_GOODS: tuple[tuple[StockGroup, tuple[str, ...]], ...] = (
    (
        "kitchen",
        (
            "cuci piring",
            "sunlight",
            "mama lemon",
            "spons",
            "sabut",
            "kantong plastik",
            "kantong sampah",
            "plastik sampah",
            "trash bag",
            "plastik",
            "kertas roti",
            "baking paper",
            "aluminium foil",
            "cling wrap",
            "tusuk gigi",
            "korek",
            "elpiji",
            "lpg",
            "gas",
        ),
    ),
    (
        "clean",
        (
            "deterjen",
            "rinso",
            "daia",
            "attack",
            "so klin",
            "soklin",
            "molto",
            "downy",
            "pelembut",
            "pewangi",
            "pemutih",
            "bayclin",
            "vanish",
            "pembersih",
            "karbol",
            "wipol",
            "super pell",
            "superpell",
            "vixal",
            "porstex",
            "harpic",
            "pel",
            "kain lap",
            "sapu",
            "kamper",
            "kapur barus",
            "stella",
            "baygon",
            "obat nyamuk",
            "sikat wc",
            "sikat baju",
            "cuci baju",
            "cuci pakaian",
            "sabun colek",
        ),
    ),
    (
        "bath",
        (
            "sabun",
            "sampo",
            "conditioner",
            "odol",
            "pepsodent",
            "ciptadent",
            "sensodyne",
            "sikat gigi",
            "sikat",
            "mouthwash",
            "obat kumur",
            "listerine",
            "tisu",
            "body wash",
            "lifebuoy",
            "facial wash",
            "sabun muka",
            "lotion",
            "sunblock",
            "sunscreen",
            "deodoran",
            "bedak",
            "parfum",
            "popok",
            "pembalut",
            "pantyliner",
            "kapas",
            "cotton bud",
            "pisau cukur",
        ),
    ),
    (
        "health",
        (
            "obat",
            "vitamin",
            "paracetamol",
            "parasetamol",
            "panadol",
            "bodrex",
            "promag",
            "antangin",
            "tolak angin",
            "minyak kayu putih",
            "minyak telon",
            "minyak angin",
            "freshcare",
            "betadine",
            "plester",
            "hansaplast",
            "masker",
            "perban",
            "hand sanitizer",
            "termometer",
        ),
    ),
    ("other", ("baterai", "lampu", "lilin", "bohlam")),
)
_FOOD = ("kue", "bolu", "gula kapas", "permen", "minuman")

_ALIASES = {
    "shampo": "sampo",
    "shampoo": "sampo",
    "sampoo": "sampo",
    "tissue": "tisu",
    "tissu": "tisu",
    "detergen": "deterjen",
    "detergent": "deterjen",
    "kondisioner": "conditioner",
    "deodorant": "deodoran",
    "diaper": "popok",
    "diapers": "popok",
    "pampers": "popok",
    "batrai": "baterai",
    "battery": "baterai",
}

# Canonical unit -> spellings on lists and receipts.
_COUNT_UNITS = {
    "pcs": ("", "pcs", "pc", "buah", "bh", "biji", "unit", "x", "ea"),
    "botol": ("botol", "btl"),
    "pak": ("pak", "pack", "pck", "pk", "bungkus", "bks"),
    "sachet": ("sachet", "saset", "sct"),
    "rol": ("rol", "roll", "gulung"),
    "kotak": ("kotak", "box", "ktk"),
    "dus": ("dus", "karton", "ctn"),
    "tube": ("tube", "tub"),
    "kaleng": ("kaleng", "klg"),
    "lembar": ("lembar", "lbr"),
    "lusin": ("lusin", "lsn"),
}
_UNIT_NAMES = {spelling: unit for unit, names in _COUNT_UNITS.items() for spelling in names}
_MEASURES: dict[str, tuple[str, int]] = {
    "g": ("mass", 1),
    "gr": ("mass", 1),
    "gram": ("mass", 1),
    "ons": ("mass", 100),
    "kg": ("mass", 1000),
    "kilo": ("mass", 1000),
    "ml": ("volume", 1),
    "cc": ("volume", 1),
    "l": ("volume", 1000),
    "lt": ("volume", 1000),
    "ltr": ("volume", 1000),
    "liter": ("volume", 1000),
}
_MEASURE_NAMES = {
    "gr": "g",
    "gram": "g",
    "kilo": "kg",
    "cc": "ml",
    "l": "liter",
    "lt": "liter",
    "ltr": "liter",
}
_SIZE = re.compile(
    r"\b\d+(?:[.,]\d+)?\s*(?:kg|kilo|gram|gr|g|ons|ml|cc|liter|ltr|lt|l|pcs|pc|s|lembar|sheet|watt)\b"
)


def _words(text: str) -> str:
    spaced = re.sub(r"(\d)([^\W\d_])", r"\1 \2", text.casefold())
    words = [_ALIASES.get(word, word) for word in re.findall(r"\d+(?:[.,]\d+)?|[^\W\d_]+", spaced)]
    return " ".join(words).replace("pasta gigi", "odol")


def match_key(name: str) -> str:
    """The same product typed two ways ("Shampoo", "sampo") gets one key."""
    return (_words(name) or " ".join(name.casefold().split()))[:200]


def without_size(key: str) -> str:
    return " ".join(_SIZE.sub(" ", key).split())


def classify(name: str) -> StockGroup | None:
    """The stock group for a household good, or None when it reads as food or is unknown."""
    padded = f" {_words(name)} "
    if any(f" {phrase} " in padded for phrase in _FOOD):
        return None
    for group, phrases in _GOODS:
        if any(f" {phrase} " in padded for phrase in phrases):
            return group
    return None


def clean_unit(text: str | None) -> str:
    unit = " ".join((text or "").casefold().replace(".", " ").split())
    if unit in _UNIT_NAMES:
        return _UNIT_NAMES[unit]
    if unit in _MEASURES:
        return _MEASURE_NAMES.get(unit, unit)
    return unit[:16]


def is_measure(unit: str) -> bool:
    return unit in _MEASURES


def to_milli(quantity: float) -> int:
    return int((Decimal(str(quantity)) * MILLI).to_integral_value(rounding=ROUND_HALF_UP))


def from_milli(milli: int) -> int | float:
    return milli // MILLI if milli % MILLI == 0 else milli / MILLI


def convert(milli: int, unit: str, target: str) -> int:
    """How much [milli] of [unit] adds to an item counted in [target].

    A size that cannot be converted, such as "750 ml" bought for a stock counted
    in bottles, is one package.
    """
    if unit == target:
        return milli
    if unit in _MEASURES:
        kind, factor = _MEASURES[unit]
        if target in _MEASURES and _MEASURES[target][0] == kind:
            return max(1, round(milli * factor / _MEASURES[target][1]))
        return MILLI
    if unit == "lusin":
        return milli * 12
    return milli


def parse_quantity(text: str | None) -> tuple[int, str]:
    """Read "2 botol", "2x800 ml", or "1/2 kg"; anything unreadable is one piece."""
    value = " ".join((text or "").casefold().split())
    found = re.match(
        r"(\d{1,5})\s*/\s*(\d{1,3})\s*([^\W\d_]*)|(\d{1,5}(?:[.,]\d{1,3})?)\s*(x\s*\d|[^\W\d_]*)",
        value,
    )
    if found is None:
        return MILLI, "pcs"
    if found[1]:
        amount = int(found[1]) * MILLI // max(int(found[2]), 1)
        unit = clean_unit(found[3])
    else:
        amount = to_milli(float(found[4].replace(",", ".")))
        unit = "pcs" if found[5].startswith("x") else clean_unit(found[5])
    if amount <= 0:
        return MILLI, "pcs"
    return amount, unit if unit in _COUNT_UNITS or unit in _MEASURES else "pcs"


def default_minimum(milli: int) -> int:
    """Warn at the last one, unless one is all the household keeps."""
    return MILLI if milli > MILLI else 0


@dataclass(frozen=True)
class Purchase:
    """A bought household good on its way into the stock."""

    name: str
    milli: int
    unit: str
    client_id: str
    user_id: uuid.UUID
    group: StockGroup | None = None
    note: str | None = None
    item_id: uuid.UUID | None = None


@dataclass(frozen=True)
class Restock:
    item: StockItem
    applied_milli: int
    created: bool


def lock_household(db: Session, household_id: uuid.UUID) -> None:
    """Serialise purchases, so two phones cannot create the same item twice."""
    db.execute(
        select(Household.id).where(Household.id == household_id).with_for_update(key_share=True)
    )


def lock_item(db: Session, household_id: uuid.UUID, item_id: uuid.UUID) -> StockItem | None:
    """Take the write lock and read the current quantity in one statement."""
    return db.scalar(
        update(StockItem)
        .where(StockItem.id == item_id, StockItem.household_id == household_id)
        .values(updated_at=utcnow())
        .returning(StockItem),
        execution_options={"populate_existing": True},
    )


def stock_count(db: Session, household_id: uuid.UUID) -> int:
    return (
        db.scalar(select(func.count(StockItem.id)).where(StockItem.household_id == household_id))
        or 0
    )


def find_match(items: list[StockItem], name: str) -> StockItem | None:
    """The item this name restocks: same name, or the only one differing in pack size."""
    key = match_key(name)
    exact = next((item for item in items if item.match_key == key), None)
    if exact is not None:
        return exact
    base = without_size(key)
    if not base:
        return None
    similar = [item for item in items if without_size(item.match_key) == base]
    return similar[0] if len(similar) == 1 else None


def household_items(db: Session, household_id: uuid.UUID) -> list[StockItem]:
    return list(
        db.scalars(
            select(StockItem).where(StockItem.household_id == household_id).order_by(StockItem.name)
        )
    )


def ensure_room(db: Session, household_id: uuid.UUID) -> None:
    if stock_count(db, household_id) >= MAX_STOCK_ITEMS:
        raise ApiError(
            422,
            "stock_limit",
            f"Stok sudah berisi {MAX_STOCK_ITEMS} barang. Hapus yang tidak dipakai lagi dulu.",
        )


def move(
    db: Session,
    item: StockItem,
    *,
    client_id: str,
    delta_milli: int,
    user_id: uuid.UUID,
    created: bool = False,
) -> int:
    """Apply a delta to a locked item, never below zero, and record what it did."""
    before = 0 if created else item.quantity_milli
    after = min(max(before + delta_milli, 0), MAX_MILLI)
    item.quantity_milli = after
    db.add(
        StockMovement(
            household_id=item.household_id,
            item_id=item.id,
            client_id=client_id,
            requested_milli=delta_milli,
            applied_milli=after - before,
            created_item=created,
            created_by=user_id,
        )
    )
    return after - before


def restock(db: Session, household_id: uuid.UUID, purchase: Purchase) -> Restock:
    """Add a purchase to the item it matches, or start tracking a new one.

    Call [lock_household] first.
    """
    item = lock_item(db, household_id, purchase.item_id) if purchase.item_id else None
    if item is None:
        match = find_match(household_items(db, household_id), purchase.name)
        item = lock_item(db, household_id, match.id) if match else None
    if item is not None:
        applied = move(
            db,
            item,
            client_id=purchase.client_id,
            delta_milli=convert(purchase.milli, purchase.unit, item.unit),
            user_id=purchase.user_id,
        )
        db.flush()
        return Restock(item, applied, created=False)

    ensure_room(db, household_id)
    milli = min(convert(purchase.milli, purchase.unit, "pcs"), MAX_MILLI)
    unit = purchase.unit
    if is_measure(unit) or unit == "lusin":
        unit = "pcs"
    item = StockItem(
        household_id=household_id,
        client_id=f"purchase-{uuid.uuid4()}",
        name=purchase.name[:120],
        match_key=match_key(purchase.name),
        group=purchase.group or classify(purchase.name) or "other",
        quantity_milli=milli,
        min_milli=default_minimum(milli),
        unit=unit,
        note=purchase.note,
        added_by=purchase.user_id,
    )
    db.add(item)
    db.flush()
    move(
        db,
        item,
        client_id=purchase.client_id,
        delta_milli=milli,
        user_id=purchase.user_id,
        created=True,
    )
    db.flush()
    return Restock(item, milli, created=True)


def undo_purchase(db: Session, household_id: uuid.UUID, client_id: str) -> None:
    """Take back exactly what one purchase added, and the item too if it only existed for it."""
    movement = db.scalar(
        select(StockMovement).where(
            StockMovement.household_id == household_id, StockMovement.client_id == client_id
        )
    )
    if movement is None:
        return
    item = lock_item(db, household_id, movement.item_id)
    if item is None:
        return
    others = db.scalars(
        select(StockMovement)
        .where(StockMovement.item_id == item.id, StockMovement.id != movement.id)
        .order_by(StockMovement.created_at)
    ).all()
    if movement.created_item and not others and item.edited_at is None:
        db.delete(movement)
        db.delete(item)
        return
    item.quantity_milli = max(item.quantity_milli - movement.applied_milli, 0)
    if movement.created_item:
        # A later purchase now accounts for the item, so undoing that one removes it.
        heir = next((other for other in others if other.requested_milli > 0), None)
        if heir is not None:
            heir.created_item = True
    db.delete(movement)
