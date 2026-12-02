import uuid
from datetime import datetime

from sqlalchemy import (
    BigInteger,
    Boolean,
    CheckConstraint,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    String,
    Text,
    UniqueConstraint,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.currency import default_minor_unit
from app.database import Base
from app.models import utcnow


class AccountPreference(Base):
    """Per-user pin and display order for a household financial account."""

    __tablename__ = "account_preferences"
    __table_args__ = (
        UniqueConstraint("user_id", "account_id", name="uq_account_pref_user_account"),
        Index("ix_account_pref_user", "user_id", "is_pinned"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    user_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), nullable=False
    )
    account_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("financial_accounts.id", ondelete="CASCADE"), nullable=False
    )
    is_pinned: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    sort_order: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class CandidateRule(Base):
    """Learned merchant/recipient/issuer pattern for automatic Tinjau pre-fill."""

    __tablename__ = "candidate_rules"
    __table_args__ = (
        UniqueConstraint(
            "household_id",
            "match_field",
            "match_value",
            name="uq_candidate_rule_pattern",
        ),
        Index("ix_candidate_rules_lookup", "household_id", "match_field", "match_value"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    match_field: Mapped[str] = mapped_column(String(24), nullable=False)
    match_value: Mapped[str] = mapped_column(String(160), nullable=False)
    display_label: Mapped[str] = mapped_column(String(160), nullable=False)
    transaction_type: Mapped[str | None] = mapped_column(String(24), nullable=True)
    account_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("financial_accounts.id", ondelete="SET NULL"), nullable=True
    )
    category_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("categories.id", ondelete="SET NULL"), nullable=True
    )
    debt_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("debts.id", ondelete="SET NULL"), nullable=True
    )
    hit_count: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class RecurringBill(Base):
    """A monthly recurring household bill or installment schedule."""

    __tablename__ = "recurring_bills"
    __table_args__ = (
        CheckConstraint("amount_atomic > 0", name="recurring_bill_amount_positive"),
        CheckConstraint("due_day >= 1 AND due_day <= 31", name="recurring_bill_due_day_range"),
        Index("ix_recurring_bills_household", "household_id", "is_active", "due_day"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    name: Mapped[str] = mapped_column(String(140), nullable=False)
    amount_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    currency: Mapped[str] = mapped_column(String(12), default="IDR", nullable=False)
    minor_unit: Mapped[int] = mapped_column(
        Integer,
        default=lambda context: default_minor_unit(context.get_current_parameters()["currency"]),
        nullable=False,
    )
    due_day: Mapped[int] = mapped_column(Integer, nullable=False)
    category_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("categories.id", ondelete="SET NULL"), nullable=True
    )
    account_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("financial_accounts.id", ondelete="SET NULL"), nullable=True
    )
    debt_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("debts.id", ondelete="SET NULL"), nullable=True
    )
    remind_days_before: Mapped[int] = mapped_column(Integer, default=2, nullable=False)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    note: Mapped[str | None] = mapped_column(Text, nullable=True)
    created_by_user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    payments: Mapped[list["RecurringBillPayment"]] = relationship(
        back_populates="bill",
        cascade="all, delete-orphan",
    )


class RecurringBillPayment(Base):
    """Payment record proving a recurring bill was paid for one YYYY-MM period."""

    __tablename__ = "recurring_bill_payments"
    __table_args__ = (
        UniqueConstraint("bill_id", "period_month", name="uq_recurring_bill_period"),
        Index("ix_recurring_bill_payments_period", "household_id", "period_month"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    bill_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("recurring_bills.id", ondelete="CASCADE"), nullable=False
    )
    period_month: Mapped[str] = mapped_column(String(7), nullable=False)
    amount_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    paid_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    ledger_transaction_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("ledger_transactions.id", ondelete="SET NULL"), nullable=True
    )
    debt_payment_id: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("debt_payments.id", ondelete="SET NULL"), nullable=True
    )
    created_by_user_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("users.id"), nullable=False)

    bill: Mapped[RecurringBill] = relationship(back_populates="payments")
