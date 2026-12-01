from typing import Annotated

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.config import get_settings
from app.database import get_db
from app.models import AccountKind, Category, FinancialAccount
from app.receipt_parser import parse_receipt_image, safe_uuid
from app.routers.transactions import _ensure_writer, _visible_account_filter
from app.schemas import ReceiptParseRequest, ReceiptParseResponse
from app.security import AuthContext, get_auth_context

router = APIRouter(prefix="/receipts", tags=["receipts"])


@router.post("/parse", response_model=ReceiptParseResponse)
def parse_receipt(
    payload: ReceiptParseRequest,
    auth: Annotated[AuthContext, Depends(get_auth_context)],
    db: Session = Depends(get_db),
) -> ReceiptParseResponse:
    _ensure_writer(auth)
    categories = db.scalars(
        select(Category)
        .where(Category.household_id == auth.household.id)
        .order_by(Category.category_type, Category.name)
    ).all()
    accounts = db.scalars(
        select(FinancialAccount)
        .where(
            FinancialAccount.household_id == auth.household.id,
            FinancialAccount.kind != AccountKind.EQUITY,
            FinancialAccount.status == "active",
            (FinancialAccount.visibility == "household") | _visible_account_filter(auth),
        )
        .order_by(FinancialAccount.name)
    ).all()

    parsed = parse_receipt_image(
        image_base64=payload.image_base64,
        mime_type=payload.mime_type,
        hint=payload.hint,
        categories=categories,
        accounts=accounts,
        settings=get_settings(),
    )
    cat_uuid = safe_uuid(parsed.category_id)
    acct_uuid = safe_uuid(parsed.account_id)
    cat_name = next((c.name for c in categories if c.id == cat_uuid), None)
    acct_name = next((a.name for a in accounts if a.id == acct_uuid), None)

    return ReceiptParseResponse(
        amount_atomic=parsed.amount_atomic,
        currency=parsed.currency,
        description=parsed.description,
        occurred_at=parsed.occurred_at,
        transaction_type=parsed.transaction_type,
        suggested_category_id=cat_uuid if cat_name else None,
        suggested_category_name=cat_name,
        suggested_account_id=acct_uuid if acct_name else None,
        suggested_account_name=acct_name,
        confidence=parsed.confidence,
        notes=parsed.notes,
    )
