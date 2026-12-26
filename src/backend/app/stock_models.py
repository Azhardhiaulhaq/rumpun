import uuid
from datetime import date, datetime

from sqlalchemy import (
    BigInteger,
    Boolean,
    CheckConstraint,
    Date,
    DateTime,
    ForeignKey,
    Integer,
    String,
    UniqueConstraint,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column

from app.database import Base
from app.models import utcnow


class StockItem(Base):
    """A non-food household good, counted so everyone knows when to buy more."""

    __tablename__ = "stock_items"
    __table_args__ = (
        UniqueConstraint("household_id", "client_id", name="uq_stock_item_client"),
        # One row per product name, so a purchase always has a single place to land.
        UniqueConstraint("household_id", "match_key", name="uq_stock_item_name"),
        CheckConstraint("quantity_milli >= 0", name="stock_quantity_not_negative"),
        CheckConstraint("min_milli >= 0", name="stock_minimum_not_negative"),
    )
    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True
    )
    client_id: Mapped[str] = mapped_column(String(64))
    name: Mapped[str] = mapped_column(String(120))
    match_key: Mapped[str] = mapped_column(String(200))
    group: Mapped[str] = mapped_column("item_group", String(16))
    # Thousandths of a unit: exact arithmetic for "0,5 botol" on every database.
    quantity_milli: Mapped[int] = mapped_column(Integer)
    min_milli: Mapped[int] = mapped_column(Integer)
    unit: Mapped[str] = mapped_column(String(16))
    note: Mapped[str | None] = mapped_column(String(240), nullable=True)
    added_by: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="SET NULL"), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    # Set by a manual edit; undoing a purchase never deletes an item someone has edited.
    edited_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)


class StockMovement(Base):
    """One change to a quantity, kept so retries replay and purchases can be undone."""

    __tablename__ = "stock_movements"
    __table_args__ = (
        UniqueConstraint("household_id", "client_id", name="uq_stock_movement_client"),
    )
    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True
    )
    item_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("stock_items.id", ondelete="CASCADE"), index=True
    )
    client_id: Mapped[str] = mapped_column(String(64))
    requested_milli: Mapped[int] = mapped_column(Integer)
    # Differs from the request when the floor at zero cut it short.
    applied_milli: Mapped[int] = mapped_column(Integer)
    created_item: Mapped[bool] = mapped_column(Boolean, default=False)
    created_by: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="SET NULL"), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class GroceryReceipt(Base):
    """A receipt whose items were saved; its client id makes the save happen once."""

    __tablename__ = "grocery_receipts"
    __table_args__ = (
        UniqueConstraint("household_id", "client_id", name="uq_grocery_receipt_client"),
    )
    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True
    )
    client_id: Mapped[str] = mapped_column(String(64))
    content_hash: Mapped[str] = mapped_column(String(64))
    store: Mapped[str | None] = mapped_column(String(80), nullable=True)
    purchased_on: Mapped[date | None] = mapped_column(Date, nullable=True)
    total_atomic: Mapped[int | None] = mapped_column(BigInteger, nullable=True)
    pantry_count: Mapped[int] = mapped_column(Integer)
    stock_count: Mapped[int] = mapped_column(Integer)
    created_by: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="SET NULL"), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
