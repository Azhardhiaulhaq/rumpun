"""Learn and apply household merchant/recipient/issuer patterns for Tinjau."""

import re
import uuid
from dataclasses import dataclass

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.debt_models import Debt
from app.finance_extras_models import CandidateRule
from app.models import Category, FinancialAccount, TransactionCandidate, utcnow

_SPACE_RE = re.compile(r"\s+")
_NOISE_RE = re.compile(r"[^a-z0-9\s]")


def normalize_pattern(value: str | None) -> str | None:
    if not value:
        return None
    cleaned = _NOISE_RE.sub(" ", value.lower())
    cleaned = _SPACE_RE.sub(" ", cleaned).strip()
    if len(cleaned) < 2:
        return None
    return cleaned[:160]


@dataclass(frozen=True)
class MatchedRule:
    account_id: uuid.UUID | None = None
    category_id: uuid.UUID | None = None
    debt_id: uuid.UUID | None = None
    transaction_type: str | None = None
    matched: bool = False


def _upsert_rule(
    db: Session,
    *,
    household_id: uuid.UUID,
    match_field: str,
    raw_value: str | None,
    transaction_type: str | None,
    account_id: uuid.UUID | None,
    category_id: uuid.UUID | None,
    debt_id: uuid.UUID | None,
) -> None:
    pattern = normalize_pattern(raw_value)
    if pattern is None:
        return
    display = (raw_value or "").strip()[:160] or pattern
    existing = db.scalar(
        select(CandidateRule).where(
            CandidateRule.household_id == household_id,
            CandidateRule.match_field == match_field,
            CandidateRule.match_value == pattern,
        )
    )
    now = utcnow()
    if existing is None:
        db.add(
            CandidateRule(
                household_id=household_id,
                match_field=match_field,
                match_value=pattern,
                display_label=display,
                transaction_type=transaction_type,
                account_id=account_id,
                category_id=category_id,
                debt_id=debt_id,
                hit_count=1,
                created_at=now,
                updated_at=now,
            )
        )
        return
    existing.display_label = display
    if transaction_type is not None:
        existing.transaction_type = transaction_type
    if account_id is not None:
        existing.account_id = account_id
    if debt_id is not None:
        existing.debt_id = debt_id
        existing.category_id = None
    elif category_id is not None:
        existing.category_id = category_id
        existing.debt_id = None
    existing.hit_count += 1
    existing.updated_at = now


def learn_from_confirmation(
    db: Session,
    *,
    household_id: uuid.UUID,
    candidate: TransactionCandidate,
    transaction_type: str,
    account_id: uuid.UUID | None,
    category_id: uuid.UUID | None,
    debt_id: uuid.UUID | None,
) -> None:
    metadata = candidate.source.metadata_json if candidate.source else {}
    recipient = metadata.get("recipient_name")
    issuer = metadata.get("issuer")
    if isinstance(recipient, str) and recipient.strip():
        _upsert_rule(
            db,
            household_id=household_id,
            match_field="recipient",
            raw_value=recipient,
            transaction_type=transaction_type,
            account_id=account_id,
            category_id=category_id,
            debt_id=debt_id,
        )
    if candidate.proposed_description:
        _upsert_rule(
            db,
            household_id=household_id,
            match_field="description",
            raw_value=candidate.proposed_description,
            transaction_type=transaction_type,
            account_id=account_id,
            category_id=category_id,
            debt_id=debt_id,
        )
    if isinstance(issuer, str) and issuer.strip() and account_id is not None:
        # Issuer rules only learn the bank account, never a merchant category.
        _upsert_rule(
            db,
            household_id=household_id,
            match_field="issuer",
            raw_value=issuer,
            transaction_type=None,
            account_id=account_id,
            category_id=None,
            debt_id=None,
        )


def match_rules_for_candidate(
    db: Session,
    household_id: uuid.UUID,
    candidate: TransactionCandidate,
    rules_by_key: dict[tuple[str, str], CandidateRule] | None = None,
) -> MatchedRule:
    metadata = candidate.source.metadata_json if candidate.source else {}
    recipient = metadata.get("recipient_name")
    issuer = metadata.get("issuer")

    lookups: list[tuple[str, str | None]] = [
        ("recipient", recipient if isinstance(recipient, str) else None),
        ("description", candidate.proposed_description),
        ("issuer", issuer if isinstance(issuer, str) else None),
    ]

    if rules_by_key is None:
        rules = db.scalars(
            select(CandidateRule).where(CandidateRule.household_id == household_id)
        ).all()
        rules_by_key = {(r.match_field, r.match_value): r for r in rules}

    account_id: uuid.UUID | None = None
    category_id: uuid.UUID | None = None
    debt_id: uuid.UUID | None = None
    tx_type: str | None = None
    matched = False

    for field, raw in lookups:
        pattern = normalize_pattern(raw)
        if pattern is None:
            continue
        rule = rules_by_key.get((field, pattern))
        if rule is None:
            continue
        matched = True
        if account_id is None and rule.account_id is not None:
            acct = db.get(FinancialAccount, rule.account_id)
            if acct is not None and acct.household_id == household_id and acct.status == "active":
                account_id = rule.account_id
        if field != "issuer":
            if debt_id is None and rule.debt_id is not None:
                debt = db.get(Debt, rule.debt_id)
                if (
                    debt is not None
                    and debt.household_id == household_id
                    and debt.status == "active"
                ):
                    debt_id = rule.debt_id
            if category_id is None and debt_id is None and rule.category_id is not None:
                cat = db.get(Category, rule.category_id)
                if cat is not None and cat.household_id == household_id:
                    category_id = rule.category_id
            if tx_type is None and rule.transaction_type is not None:
                tx_type = rule.transaction_type

    return MatchedRule(
        account_id=account_id,
        category_id=category_id,
        debt_id=debt_id,
        transaction_type=tx_type,
        matched=matched,
    )
