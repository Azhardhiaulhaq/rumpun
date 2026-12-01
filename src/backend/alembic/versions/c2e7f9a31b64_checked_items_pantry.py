"""Backfill checked checklist purchases into the pantry."""

import uuid
from datetime import UTC

import sqlalchemy as sa
from alembic import op

revision = "c2e7f9a31b64"
down_revision = "a4c8e2f61d57"
branch_labels = None
depends_on = None


def upgrade() -> None:
    lists = sa.table(
        "household_lists",
        sa.column("id", sa.Uuid()),
        sa.column("household_id", sa.Uuid()),
        sa.column("kind", sa.String()),
    )
    items = sa.table(
        "list_items",
        sa.column("id", sa.Uuid()),
        sa.column("list_id", sa.Uuid()),
        sa.column("text", sa.String()),
        sa.column("quantity", sa.String()),
        sa.column("note", sa.String()),
        sa.column("checked", sa.Boolean()),
        sa.column("checked_by", sa.Uuid()),
        sa.column("checked_at", sa.DateTime(timezone=True)),
        sa.column("created_at", sa.DateTime(timezone=True)),
    )
    pantry = sa.table(
        "pantry_items",
        sa.column("id", sa.Uuid()),
        sa.column("household_id", sa.Uuid()),
        sa.column("client_id", sa.String()),
        sa.column("name", sa.String()),
        sa.column("quantity", sa.String()),
        sa.column("storage", sa.String()),
        sa.column("stored_on", sa.Date()),
        sa.column("note", sa.String()),
        sa.column("added_by", sa.Uuid()),
        sa.column("created_at", sa.DateTime(timezone=True)),
    )
    connection = op.get_bind()
    existing = set(
        connection.execute(
            sa.select(pantry.c.household_id, pantry.c.client_id).where(
                pantry.c.client_id.like("list-item-%")
            )
        )
    )
    checked = connection.execute(
        sa.select(items, lists.c.household_id)
        .join(lists, items.c.list_id == lists.c.id)
        .where(items.c.checked.is_(True), lists.c.kind == "checklist")
    ).mappings()
    for item in checked:
        client_id = f"list-item-{item['id']}"
        if (item["household_id"], client_id) in existing:
            continue
        purchased_at = item["checked_at"] or item["created_at"]
        stored_on = (
            purchased_at.replace(tzinfo=UTC)
            if purchased_at.tzinfo is None
            else purchased_at.astimezone(UTC)
        ).date()
        connection.execute(
            pantry.insert().values(
                id=uuid.uuid4(),
                household_id=item["household_id"],
                client_id=client_id,
                name=item["text"][:120],
                quantity=item["quantity"],
                storage="fridge",
                stored_on=stored_on,
                note=item["note"],
                added_by=item["checked_by"],
                created_at=purchased_at,
            )
        )


def downgrade() -> None:
    # Purchases may have been edited since the backfill; keep household inventory intact.
    pass
