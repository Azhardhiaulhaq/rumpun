"""Household budget: a monthly cap split into pots, and the alerts already sent."""

import sqlalchemy as sa
from alembic import op

revision = "a1f7c3e5d902"
down_revision = "f4b7d2c86e31"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "budget_plans",
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("monthly_limit_atomic", sa.BigInteger(), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column(
            "updated_by", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True
        ),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("monthly_limit_atomic > 0", name="budget_plan_limit_positive"),
    )
    op.create_table(
        "budget_pots",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("name", sa.String(80), nullable=False),
        sa.Column("limit_atomic", sa.BigInteger(), nullable=False),
        sa.Column("position", sa.Integer(), nullable=False),
        sa.Column("kind", sa.String(8), nullable=False),
        sa.Column("is_catch_all", sa.Boolean(), nullable=False),
        sa.CheckConstraint("limit_atomic > 0", name="budget_pot_limit_positive"),
        sa.CheckConstraint("kind IN ('daily', 'monthly', 'goal')", name="budget_pot_kind"),
    )
    op.create_index("ix_budget_pots_household_id", "budget_pots", ["household_id"])
    op.create_table(
        "budget_pot_categories",
        sa.Column(
            "category_id",
            sa.Uuid(),
            sa.ForeignKey("categories.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column(
            "pot_id",
            sa.Uuid(),
            sa.ForeignKey("budget_pots.id", ondelete="CASCADE"),
            nullable=False,
        ),
    )
    op.create_index("ix_budget_pot_categories_pot_id", "budget_pot_categories", ["pot_id"])
    op.create_table(
        "budget_alerts",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("scope", sa.String(40), nullable=False),
        sa.Column("month", sa.String(7), nullable=False),
        sa.Column("level", sa.String(8), nullable=False),
        sa.Column("limit_atomic", sa.BigInteger(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.UniqueConstraint("household_id", "scope", "month", "level", "limit_atomic"),
    )
    op.create_index("ix_budget_alerts_household_id", "budget_alerts", ["household_id"])


def downgrade() -> None:
    op.drop_index("ix_budget_alerts_household_id", table_name="budget_alerts")
    op.drop_table("budget_alerts")
    op.drop_index("ix_budget_pot_categories_pot_id", table_name="budget_pot_categories")
    op.drop_table("budget_pot_categories")
    op.drop_index("ix_budget_pots_household_id", table_name="budget_pots")
    op.drop_table("budget_pots")
    op.drop_table("budget_plans")
