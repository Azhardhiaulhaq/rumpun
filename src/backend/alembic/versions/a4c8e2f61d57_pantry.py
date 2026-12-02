"""Household pantry and cooking suggestions."""

import sqlalchemy as sa
from alembic import op

revision = "a4c8e2f61d57"
down_revision = "f2b8d4e6a913"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "pantry_items",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("client_id", sa.String(64), nullable=False),
        sa.Column("name", sa.String(120), nullable=False),
        sa.Column("quantity", sa.String(40), nullable=True),
        sa.Column("storage", sa.String(16), nullable=False),
        sa.Column("stored_on", sa.Date(), nullable=False),
        sa.Column("use_by", sa.Date(), nullable=True),
        sa.Column("note", sa.String(240), nullable=True),
        sa.Column(
            "added_by", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True
        ),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.UniqueConstraint("household_id", "client_id"),
    )
    op.create_index("ix_pantry_items_household_id", "pantry_items", ["household_id"])
    op.create_table(
        "pantry_suggestions",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column(
            "created_by", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True
        ),
        sa.Column("note", sa.String(240), nullable=True),
        sa.Column("servings", sa.Integer(), nullable=False),
        sa.Column("recipes", sa.JSON(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
    )
    op.create_index("ix_pantry_suggestions_household_id", "pantry_suggestions", ["household_id"])


def downgrade() -> None:
    op.drop_index("ix_pantry_suggestions_household_id", table_name="pantry_suggestions")
    op.drop_table("pantry_suggestions")
    op.drop_index("ix_pantry_items_household_id", table_name="pantry_items")
    op.drop_table("pantry_items")
