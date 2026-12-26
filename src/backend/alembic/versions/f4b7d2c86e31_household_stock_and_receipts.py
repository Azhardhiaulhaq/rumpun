"""Add household stock, its movements, saved grocery receipts, and list routing.

Revision ID: f4b7d2c86e31
Revises: e7a3c9b14d20
Create Date: 2026-12-26 09:00:00.000000
"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

revision: str = "f4b7d2c86e31"
down_revision: str | None = "e7a3c9b14d20"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "stock_items",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("client_id", sa.String(length=64), nullable=False),
        sa.Column("name", sa.String(length=120), nullable=False),
        sa.Column("match_key", sa.String(length=200), nullable=False),
        sa.Column("item_group", sa.String(length=16), nullable=False),
        sa.Column("quantity_milli", sa.Integer(), nullable=False),
        sa.Column("min_milli", sa.Integer(), nullable=False),
        sa.Column("unit", sa.String(length=16), nullable=False),
        sa.Column("note", sa.String(length=240), nullable=True),
        sa.Column("added_by", sa.Uuid(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("edited_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint("quantity_milli >= 0", name="stock_quantity_not_negative"),
        sa.CheckConstraint("min_milli >= 0", name="stock_minimum_not_negative"),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["added_by"], ["users.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("household_id", "client_id", name="uq_stock_item_client"),
        sa.UniqueConstraint("household_id", "match_key", name="uq_stock_item_name"),
    )
    op.create_index("ix_stock_items_household_id", "stock_items", ["household_id"])

    op.create_table(
        "stock_movements",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("item_id", sa.Uuid(), nullable=False),
        sa.Column("client_id", sa.String(length=64), nullable=False),
        sa.Column("requested_milli", sa.Integer(), nullable=False),
        sa.Column("applied_milli", sa.Integer(), nullable=False),
        sa.Column("created_item", sa.Boolean(), nullable=False),
        sa.Column("created_by", sa.Uuid(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["item_id"], ["stock_items.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["created_by"], ["users.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("household_id", "client_id", name="uq_stock_movement_client"),
    )
    op.create_index("ix_stock_movements_household_id", "stock_movements", ["household_id"])
    op.create_index("ix_stock_movements_item_id", "stock_movements", ["item_id"])

    op.create_table(
        "grocery_receipts",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("client_id", sa.String(length=64), nullable=False),
        sa.Column("content_hash", sa.String(length=64), nullable=False),
        sa.Column("store", sa.String(length=80), nullable=True),
        sa.Column("purchased_on", sa.Date(), nullable=True),
        sa.Column("total_atomic", sa.BigInteger(), nullable=True),
        sa.Column("pantry_count", sa.Integer(), nullable=False),
        sa.Column("stock_count", sa.Integer(), nullable=False),
        sa.Column("created_by", sa.Uuid(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["created_by"], ["users.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("household_id", "client_id", name="uq_grocery_receipt_client"),
    )
    op.create_index("ix_grocery_receipts_household_id", "grocery_receipts", ["household_id"])

    # Batch mode is a plain ALTER on PostgreSQL and a table copy on SQLite.
    with op.batch_alter_table("list_items") as batch:
        batch.add_column(sa.Column("stock_item_id", sa.Uuid(), nullable=True))
        batch.add_column(sa.Column("stored_in", sa.String(length=16), nullable=True))
        batch.create_foreign_key(
            "fk_list_items_stock_item_id",
            "stock_items",
            ["stock_item_id"],
            ["id"],
            ondelete="SET NULL",
        )
    # Until now every checked row went to the pantry.
    op.execute(sa.text("UPDATE list_items SET stored_in = 'pantry' WHERE checked"))


def downgrade() -> None:
    with op.batch_alter_table("list_items") as batch:
        batch.drop_constraint("fk_list_items_stock_item_id", type_="foreignkey")
        batch.drop_column("stored_in")
        batch.drop_column("stock_item_id")
    op.drop_index("ix_grocery_receipts_household_id", table_name="grocery_receipts")
    op.drop_table("grocery_receipts")
    op.drop_index("ix_stock_movements_item_id", table_name="stock_movements")
    op.drop_index("ix_stock_movements_household_id", table_name="stock_movements")
    op.drop_table("stock_movements")
    op.drop_index("ix_stock_items_household_id", table_name="stock_items")
    op.drop_table("stock_items")
