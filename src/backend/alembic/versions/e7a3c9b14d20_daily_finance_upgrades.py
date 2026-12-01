"""Add account preferences, owner label, candidate rules, and recurring bills.

Revision ID: e7a3c9b14d20
Revises: d4f8a2c19e03
Create Date: 2026-12-01 23:30:00.000000
"""

from collections.abc import Sequence

import sqlalchemy as sa

from alembic import op

revision: str = "e7a3c9b14d20"
down_revision: str | None = "d4f8a2c19e03"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column(
        "financial_accounts",
        sa.Column("owner_label", sa.String(length=40), nullable=True),
    )

    op.create_table(
        "account_preferences",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("account_id", sa.Uuid(), nullable=False),
        sa.Column("is_pinned", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.Column("sort_order", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["account_id"], ["financial_accounts.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("user_id", "account_id", name="uq_account_pref_user_account"),
    )
    op.create_index(
        "ix_account_preferences_household_id",
        "account_preferences",
        ["household_id"],
        unique=False,
    )
    op.create_index(
        "ix_account_pref_user",
        "account_preferences",
        ["user_id", "is_pinned"],
        unique=False,
    )

    op.create_table(
        "candidate_rules",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("match_field", sa.String(length=24), nullable=False),
        sa.Column("match_value", sa.String(length=160), nullable=False),
        sa.Column("display_label", sa.String(length=160), nullable=False),
        sa.Column("transaction_type", sa.String(length=24), nullable=True),
        sa.Column("account_id", sa.Uuid(), nullable=True),
        sa.Column("category_id", sa.Uuid(), nullable=True),
        sa.Column("debt_id", sa.Uuid(), nullable=True),
        sa.Column("hit_count", sa.Integer(), nullable=False, server_default="1"),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["account_id"], ["financial_accounts.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["category_id"], ["categories.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["debt_id"], ["debts.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint(
            "household_id",
            "match_field",
            "match_value",
            name="uq_candidate_rule_pattern",
        ),
    )
    op.create_index(
        "ix_candidate_rules_household_id",
        "candidate_rules",
        ["household_id"],
        unique=False,
    )
    op.create_index(
        "ix_candidate_rules_lookup",
        "candidate_rules",
        ["household_id", "match_field", "match_value"],
        unique=False,
    )

    op.create_table(
        "recurring_bills",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("name", sa.String(length=140), nullable=False),
        sa.Column("amount_atomic", sa.BigInteger(), nullable=False),
        sa.Column("currency", sa.String(length=12), nullable=False, server_default="IDR"),
        sa.Column("minor_unit", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("due_day", sa.Integer(), nullable=False),
        sa.Column("category_id", sa.Uuid(), nullable=True),
        sa.Column("account_id", sa.Uuid(), nullable=True),
        sa.Column("debt_id", sa.Uuid(), nullable=True),
        sa.Column("remind_days_before", sa.Integer(), nullable=False, server_default="2"),
        sa.Column("is_active", sa.Boolean(), nullable=False, server_default=sa.true()),
        sa.Column("note", sa.Text(), nullable=True),
        sa.Column("created_by_user_id", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("amount_atomic > 0", name="recurring_bill_amount_positive"),
        sa.CheckConstraint(
            "due_day >= 1 AND due_day <= 31",
            name="recurring_bill_due_day_range",
        ),
        sa.ForeignKeyConstraint(["account_id"], ["financial_accounts.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["category_id"], ["categories.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["created_by_user_id"], ["users.id"]),
        sa.ForeignKeyConstraint(["debt_id"], ["debts.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(
        "ix_recurring_bills_household_id",
        "recurring_bills",
        ["household_id"],
        unique=False,
    )
    op.create_index(
        "ix_recurring_bills_household",
        "recurring_bills",
        ["household_id", "is_active", "due_day"],
        unique=False,
    )

    op.create_table(
        "recurring_bill_payments",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("household_id", sa.Uuid(), nullable=False),
        sa.Column("bill_id", sa.Uuid(), nullable=False),
        sa.Column("period_month", sa.String(length=7), nullable=False),
        sa.Column("amount_atomic", sa.BigInteger(), nullable=False),
        sa.Column("paid_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("ledger_transaction_id", sa.Uuid(), nullable=True),
        sa.Column("debt_payment_id", sa.Uuid(), nullable=True),
        sa.Column("created_by_user_id", sa.Uuid(), nullable=False),
        sa.ForeignKeyConstraint(["bill_id"], ["recurring_bills.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["created_by_user_id"], ["users.id"]),
        sa.ForeignKeyConstraint(["debt_payment_id"], ["debt_payments.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["household_id"], ["households.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(
            ["ledger_transaction_id"], ["ledger_transactions.id"], ondelete="SET NULL"
        ),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("bill_id", "period_month", name="uq_recurring_bill_period"),
    )
    op.create_index(
        "ix_recurring_bill_payments_household_id",
        "recurring_bill_payments",
        ["household_id"],
        unique=False,
    )
    op.create_index(
        "ix_recurring_bill_payments_period",
        "recurring_bill_payments",
        ["household_id", "period_month"],
        unique=False,
    )


def downgrade() -> None:
    op.drop_index("ix_recurring_bill_payments_period", table_name="recurring_bill_payments")
    op.drop_index("ix_recurring_bill_payments_household_id", table_name="recurring_bill_payments")
    op.drop_table("recurring_bill_payments")
    op.drop_index("ix_recurring_bills_household", table_name="recurring_bills")
    op.drop_index("ix_recurring_bills_household_id", table_name="recurring_bills")
    op.drop_table("recurring_bills")
    op.drop_index("ix_candidate_rules_lookup", table_name="candidate_rules")
    op.drop_index("ix_candidate_rules_household_id", table_name="candidate_rules")
    op.drop_table("candidate_rules")
    op.drop_index("ix_account_pref_user", table_name="account_preferences")
    op.drop_index("ix_account_preferences_household_id", table_name="account_preferences")
    op.drop_table("account_preferences")
    op.drop_column("financial_accounts", "owner_label")
