import uuid
from datetime import date
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel, Field, field_validator, model_validator
from sqlalchemy import delete, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.budget import (
    NEAR_PERCENT,
    Budget,
    household_today,
    load_budget,
    load_spending,
    month_end,
    month_key,
    month_start,
)
from app.budget_models import BudgetPlan, BudgetPot, BudgetPotCategory
from app.budget_review import weekly_review
from app.currency import default_minor_unit
from app.database import get_db
from app.errors import ApiError
from app.models import AuditEvent, Category, Household, utcnow
from app.routers.transactions import _ensure_writer
from app.security import AuthContext, get_auth_context

router = APIRouter(prefix="/budget", tags=["budget"])
Auth = Annotated[AuthContext, Depends(get_auth_context)]

MAX_POTS = 40
MAX_ATOMIC = 10**15


class PotInput(BaseModel):
    id: uuid.UUID | None = None
    name: str = Field(min_length=1, max_length=80)
    limit_atomic: int = Field(gt=0, le=MAX_ATOMIC)
    kind: Literal["daily", "monthly", "goal"] = "daily"
    is_catch_all: bool = False
    category_ids: list[uuid.UUID] = Field(default_factory=list, max_length=200)

    @field_validator("name")
    @classmethod
    def required_name(cls, value: str) -> str:
        cleaned = " ".join(value.split())
        if not cleaned:
            raise ValueError("Name is required")
        return cleaned


class BudgetInput(BaseModel):
    """The whole plan at once, so pots and the cap can never disagree midway."""

    # The version the editor started from; 0 when there was no plan yet.
    version: int = Field(ge=0)
    monthly_limit_atomic: int = Field(gt=0, le=MAX_ATOMIC)
    pots: list[PotInput] = Field(min_length=1, max_length=MAX_POTS)

    @model_validator(mode="after")
    def consistent(self) -> "BudgetInput":
        if sum(pot.is_catch_all for pot in self.pots) != 1:
            raise ValueError("Exactly one pot must catch the remaining categories")
        if sum(pot.limit_atomic for pot in self.pots) > self.monthly_limit_atomic:
            raise ValueError("Pots add up to more than the monthly limit")
        names = [pot.name.casefold() for pot in self.pots]
        if len(set(names)) != len(names):
            raise ValueError("Pot names must be different")
        ids = [pot.id for pot in self.pots if pot.id is not None]
        if len(set(ids)) != len(ids):
            raise ValueError("A pot can appear only once")
        categories = [category for pot in self.pots for category in pot.category_ids]
        if len(set(categories)) != len(categories):
            raise ValueError("A category can belong to only one pot")
        return self


def _overview(db: Session, household: Household, first: date) -> dict[str, Any]:
    today = household_today(household)
    last = month_end(first)
    base = {
        "month": month_key(first),
        "currency": household.base_currency,
        "minor_unit": default_minor_unit(household.base_currency),
        "near_percent": NEAR_PERCENT,
    }
    budget = load_budget(db, household.id)
    if budget is None:
        return {**base, "plan": None}
    spends = load_spending(db, household, first, last)
    by_pot = budget.by_pot(spends)
    by_category: dict[uuid.UUID | None, int] = {}
    for spend in spends:
        by_category[spend.category_id] = by_category.get(spend.category_id, 0) + spend.amount
    days_left = (last - today).days + 1 if first <= today <= last else 0
    return {
        **base,
        "plan": {
            "version": budget.plan.version,
            "monthly_limit_atomic": budget.plan.monthly_limit_atomic,
            "spent_atomic": sum(s.amount for s in spends),
            "days_left": days_left,
            "pots": _pots_json(db, household, budget, by_pot, by_category),
        },
    }


def _pots_json(
    db: Session,
    household: Household,
    budget: Budget,
    by_pot: dict[uuid.UUID, int],
    by_category: dict[uuid.UUID | None, int],
) -> list[dict[str, Any]]:
    categories = db.scalars(
        select(Category)
        .where(Category.household_id == household.id, Category.category_type == "expense")
        .order_by(Category.name)
    ).all()
    return [
        {
            "id": str(pot.id),
            "name": pot.name,
            "limit_atomic": pot.limit_atomic,
            "spent_atomic": by_pot.get(pot.id, 0),
            "kind": pot.kind,
            "is_catch_all": pot.is_catch_all,
            "uncategorized_atomic": by_category.get(None, 0) if pot.is_catch_all else 0,
            # `assigned` separates a choice from a category that merely fell
            # through, so saving the plan again does not pin it to this pot.
            "categories": [
                {
                    "id": str(category.id),
                    "name": category.name,
                    "spent_atomic": by_category.get(category.id, 0),
                    "assigned": category.id in budget.pot_by_category,
                }
                for category in categories
                if budget.pot_for(category.id) == pot.id
            ],
        }
        for pot in budget.pots
    ]


@router.get("")
def overview(
    auth: Auth,
    db: Session = Depends(get_db),
    month: Annotated[str | None, Query(pattern=r"^[1-9]\d{3}-(0[1-9]|1[0-2])$")] = None,
) -> dict[str, Any]:
    first = (
        date(int(month[:4]), int(month[5:]), 1)
        if month
        else month_start(household_today(auth.household))
    )
    return _overview(db, auth.household, first)


@router.put("")
def save(payload: BudgetInput, auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    _ensure_writer(auth)
    household_id = auth.household.id
    plan = db.scalar(
        select(BudgetPlan).where(BudgetPlan.household_id == household_id).with_for_update()
    )
    if payload.version != (plan.version if plan else 0):
        raise ApiError(
            409, "budget_changed", "Someone else changed the budget; reload before saving"
        )
    wanted = {category for pot in payload.pots for category in pot.category_ids}
    known = set(
        db.scalars(
            select(Category.id).where(
                Category.household_id == household_id,
                Category.category_type == "expense",
                Category.id.in_(wanted),
            )
        )
    )
    if wanted != known:
        raise ApiError(422, "invalid_category", "Choose spending categories in this household")
    existing = {
        pot.id: pot
        for pot in db.scalars(select(BudgetPot).where(BudgetPot.household_id == household_id))
    }
    if any(pot.id is not None and pot.id not in existing for pot in payload.pots):
        raise ApiError(409, "budget_changed", "A budget line no longer exists; reload first")

    try:
        _replace_plan(db, auth, plan, existing, payload)
        db.commit()
    except IntegrityError as exc:
        # Two people creating the first plan at the same moment.
        db.rollback()
        raise ApiError(
            409, "budget_changed", "Someone else changed the budget; reload before saving"
        ) from exc
    return _overview(db, auth.household, month_start(household_today(auth.household)))


def _replace_plan(
    db: Session,
    auth: AuthContext,
    plan: BudgetPlan | None,
    existing: dict[uuid.UUID, BudgetPot],
    payload: BudgetInput,
) -> None:
    household_id = auth.household.id
    if plan is None:
        plan = BudgetPlan(household_id=household_id, version=0)
        db.add(plan)
    plan.version += 1
    plan.monthly_limit_atomic = payload.monthly_limit_atomic
    plan.updated_by = auth.user.id
    plan.updated_at = utcnow()

    db.execute(delete(BudgetPotCategory).where(BudgetPotCategory.pot_id.in_(existing)))
    kept: set[uuid.UUID] = set()
    for position, item in enumerate(payload.pots):
        pot = existing[item.id] if item.id is not None else BudgetPot(household_id=household_id)
        pot.name = item.name
        pot.limit_atomic = item.limit_atomic
        pot.position = position
        pot.kind = item.kind
        pot.is_catch_all = item.is_catch_all
        db.add(pot)
        db.flush()
        kept.add(pot.id)
        db.add_all(
            BudgetPotCategory(category_id=category_id, pot_id=pot.id)
            for category_id in item.category_ids
        )
    for pot_id, pot in existing.items():
        if pot_id not in kept:
            db.delete(pot)
    db.add(
        AuditEvent(
            household_id=household_id,
            actor_user_id=auth.user.id,
            event_type="budget.updated",
            target_type="budget_plan",
            target_id=household_id,
            metadata_json={"version": plan.version, "pots": len(payload.pots)},
        )
    )


@router.get("/weeks/{day}")
def week(day: date, auth: Auth, db: Session = Depends(get_db)) -> dict[str, Any]:
    """The review for the Monday to Sunday week containing `day`."""
    budget = load_budget(db, auth.household.id)
    if budget is None:
        raise ApiError(404, "budget_not_set", "Set a budget first")
    if day > household_today(auth.household):
        raise ApiError(422, "week_in_future", "This week has not started yet")
    if day.year < 2000:
        raise ApiError(422, "week_too_old", "Choose a more recent week")
    return weekly_review(db, auth.household, budget, day)
