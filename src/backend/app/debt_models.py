import uuid
from datetime import datetime

from sqlalchemy import (
    BigInteger,
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    String,
    Text,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.currency import default_minor_unit
from app.database import Base
from app.models import utcnow

DEBT_DIRECTIONS = ("payable", "receivable")
DEBT_STATUSES = ("active", "settled")


class Debt(Base):
    """A household obligation: money owed to someone (payable) or owed to us (receivable)."""

    __tablename__ = "debts"
    __table_args__ = (
        CheckConstraint("principal_atomic > 0", name="debt_principal_positive"),
        Index("ix_debts_household_status", "household_id", "status", "created_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    name: Mapped[str] = mapped_column(String(160), nullable=False)
    counterparty: Mapped[str] = mapped_column(String(120), nullable=False)
    direction: Mapped[str] = mapped_column(String(16), default="payable", nullable=False)
    principal_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    currency: Mapped[str] = mapped_column(String(12), default="IDR", nullable=False)
    minor_unit: Mapped[int] = mapped_column(
        Integer,
        default=lambda context: default_minor_unit(context.get_current_parameters()["currency"]),
        nullable=False,
    )
    started_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    due_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    note: Mapped[str | None] = mapped_column(Text, nullable=True)
    status: Mapped[str] = mapped_column(String(16), default="active", nullable=False)
    origin_transaction_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("ledger_transactions.id", ondelete="SET NULL"), unique=True, nullable=True
    )
    created_by_user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    payments: Mapped[list["DebtPayment"]] = relationship(
        back_populates="debt",
        cascade="all, delete-orphan",
        order_by="DebtPayment.occurred_at.desc()",
    )


class DebtPayment(Base):
    """One repayment or linked transaction reducing a debt balance."""

    __tablename__ = "debt_payments"
    __table_args__ = (
        CheckConstraint("amount_atomic > 0", name="debt_payment_amount_positive"),
        Index("ix_debt_payments_debt", "debt_id", "occurred_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    debt_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("debts.id", ondelete="CASCADE"), index=True, nullable=False
    )
    amount_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    occurred_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    note: Mapped[str | None] = mapped_column(String(240), nullable=True)
    ledger_transaction_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("ledger_transactions.id", ondelete="SET NULL"), unique=True, nullable=True
    )
    created_by_user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    debt: Mapped[Debt] = relationship(back_populates="payments")
