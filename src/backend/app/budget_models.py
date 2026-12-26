import uuid
from datetime import datetime

from sqlalchemy import (
    BigInteger,
    Boolean,
    CheckConstraint,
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


class BudgetPlan(Base):
    """The household's monthly spending cap, in its base currency."""

    __tablename__ = "budget_plans"
    __table_args__ = (
        CheckConstraint("monthly_limit_atomic > 0", name="budget_plan_limit_positive"),
    )

    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), primary_key=True
    )
    monthly_limit_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    updated_by: Mapped[uuid.UUID | None] = mapped_column(
        ForeignKey("users.id", ondelete="SET NULL"), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class BudgetPot(Base):
    """One line of the budget, covering one or more spending categories.

    Exactly one pot per household is the catch-all. It takes every category
    that no other pot claims, plus spending without a category, so the pots
    always add up to everything the household spent.
    """

    __tablename__ = "budget_pots"
    __table_args__ = (
        CheckConstraint("limit_atomic > 0", name="budget_pot_limit_positive"),
        CheckConstraint("kind IN ('daily', 'monthly', 'goal')", name="budget_pot_kind"),
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    name: Mapped[str] = mapped_column(String(80), nullable=False)
    limit_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    position: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    # "daily" is judged against a weekly share. "monthly" is a bill that lands
    # once, so a weekly share would always call it overspent. "goal" is money
    # the household wants to give or set aside, where less is not better.
    kind: Mapped[str] = mapped_column(String(8), default="daily", nullable=False)
    is_catch_all: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)


class BudgetPotCategory(Base):
    """Assigns a category to a pot. The primary key keeps it in at most one."""

    __tablename__ = "budget_pot_categories"

    category_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("categories.id", ondelete="CASCADE"), primary_key=True
    )
    pot_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("budget_pots.id", ondelete="CASCADE"), index=True, nullable=False
    )


class BudgetAlert(Base):
    """A threshold already announced, so each limit is announced once a month.

    `scope` is a pot id or "total". The limit is part of the key: raising a
    budget and then reaching the new limit is news again.
    """

    __tablename__ = "budget_alerts"
    __table_args__ = (UniqueConstraint("household_id", "scope", "month", "level", "limit_atomic"),)

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, default=uuid.uuid4)
    household_id: Mapped[uuid.UUID] = mapped_column(
        ForeignKey("households.id", ondelete="CASCADE"), index=True, nullable=False
    )
    scope: Mapped[str] = mapped_column(String(40), nullable=False)
    month: Mapped[str] = mapped_column(String(7), nullable=False)
    level: Mapped[str] = mapped_column(String(8), nullable=False)
    limit_atomic: Mapped[int] = mapped_column(BigInteger, nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
