"""Add debts and debt_payments tables for household debt tracking.

Revision ID: d4f8a2c19e03
Revises: c2e7f9a31b64
Create Date: 2026-12-01 22:15:00.000000
"""

import sqlalchemy as sa
from alembic import op

revision = "d4f8a2c19e03"
down_revision = "c2e7f9a31b64"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "debts",
        sa.Column("id", sa.Uuid(), primary_key=True, nullable=False),
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("name", sa.String(160), nullable=False),
        sa.Column("counterparty", sa.String(120), nullable=False),
        sa.Column("direction", sa.String(16), nullable=False, server_default="payable"),
        sa.Column("principal_atomic", sa.BigInteger(), nullable=False),
        sa.Column("currency", sa.String(12), nullable=False, server_default="IDR"),
        sa.Column("minor_unit", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("started_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("due_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("note", sa.Text(), nullable=True),
        sa.Column("status", sa.String(16), nullable=False, server_default="active"),
        sa.Column(
            "origin_transaction_id",
            sa.Uuid(),
            sa.ForeignKey("ledger_transactions.id", ondelete="SET NULL"),
            nullable=True,
            unique=True,
        ),
        sa.Column(
            "created_by_user_id",
            sa.Uuid(),
            sa.ForeignKey("users.id"),
            nullable=False,
        ),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("principal_atomic > 0", name="debt_principal_positive"),
    )
    op.create_index("ix_debts_household_id", "debts", ["household_id"])
    op.create_index(
        "ix_debts_household_status", "debts", ["household_id", "status", "created_at"]
    )

    op.create_table(
        "debt_payments",
        sa.Column("id", sa.Uuid(), primary_key=True, nullable=False),
        sa.Column(
            "household_id",
            sa.Uuid(),
            sa.ForeignKey("households.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column(
            "debt_id",
            sa.Uuid(),
            sa.ForeignKey("debts.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("amount_atomic", sa.BigInteger(), nullable=False),
        sa.Column("occurred_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("note", sa.String(240), nullable=True),
        sa.Column(
            "ledger_transaction_id",
            sa.Uuid(),
            sa.ForeignKey("ledger_transactions.id", ondelete="SET NULL"),
            nullable=True,
            unique=True,
        ),
        sa.Column(
            "created_by_user_id",
            sa.Uuid(),
            sa.ForeignKey("users.id"),
            nullable=False,
        ),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("amount_atomic > 0", name="debt_payment_amount_positive"),
    )
    op.create_index("ix_debt_payments_household_id", "debt_payments", ["household_id"])
    op.create_index("ix_debt_payments_debt_id", "debt_payments", ["debt_id"])
    op.create_index("ix_debt_payments_debt", "debt_payments", ["debt_id", "occurred_at"])


def downgrade() -> None:
    op.drop_index("ix_debt_payments_debt", table_name="debt_payments")
    op.drop_index("ix_debt_payments_debt_id", table_name="debt_payments")
    op.drop_index("ix_debt_payments_household_id", table_name="debt_payments")
    op.drop_table("debt_payments")
    op.drop_index("ix_debts_household_status", table_name="debts")
    op.drop_index("ix_debts_household_id", table_name="debts")
    op.drop_table("debts")
