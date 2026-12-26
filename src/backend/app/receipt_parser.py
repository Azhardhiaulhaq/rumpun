"""Parse Indonesian receipts and m-banking screenshots with an OpenAI-compatible vision endpoint."""

import json
import uuid
from collections.abc import Sequence
from datetime import datetime
from typing import Any, Literal

import requests
import structlog
from pydantic import BaseModel, Field, field_validator

from app.config import Settings
from app.errors import ApiError
from app.models import Category, FinancialAccount

logger = structlog.get_logger()

SYSTEM_PROMPT = """Kamu membantu keluarga Indonesia mencatat transaksi keuangan dari foto struk,
bukti QRIS, atau screenshot transfer m-banking (BCA, Jago, Mandiri, GoPay, OVO, Dana, ShopeePay).

Aturan:
- Baca nominal total akhir dalam rupiah (bilangan bulat tanpa titik/koma, mis. 45000).
  Jika mata uang bukan IDR, isi currency sesuai kode 3 huruf (mis. USD, SGD).
- Tentukan "transaction_type": "expense" (belanja/bayar/keluar), "income" (masuk/gaji),
  atau "transfer" (pindah antar rekening sendiri / top up dompet sendiri).
- Isi "description" singkat dan jelas dalam Bahasa Indonesia
  (mis. "Indomaret", "Kopi Kenangan", "Transfer ke Mas Faishal", "Listrik PLN").
- Jika tanggal terlihat di struk/bukti, isi "occurred_at" format ISO-8601
  (mis. "2026-12-01T14:30:00+07:00"). Jika tidak terlihat, isi null.
- Jika cocok dengan kategori yang diberikan, isi "category_id" dengan id persis;
  jika ragu isi null.
- Jika bank/dompet sumber terlihat dan cocok dengan akun yang diberikan,
  isi "account_id" dengan id persis; jika ragu isi null.
- "confidence": "high", "medium", atau "low".
- Balas HANYA dengan satu objek JSON valid tanpa teks lain:
{"amount_atomic": int|null, "currency": "IDR", "description": str|null,
 "occurred_at": str|null, "transaction_type": "expense"|"income"|"transfer",
 "category_id": str|null, "account_id": str|null,
 "confidence": "high"|"medium"|"low", "notes": str|null}"""


class ParsedReceiptPayload(BaseModel):
    amount_atomic: int | None = None
    currency: str = "IDR"
    description: str | None = Field(default=None, max_length=240)
    occurred_at: datetime | None = None
    transaction_type: Literal["expense", "income", "transfer"] = "expense"
    category_id: str | None = None
    account_id: str | None = None
    confidence: Literal["high", "medium", "low"] = "medium"
    notes: str | None = Field(default=None, max_length=240)

    @field_validator("amount_atomic", mode="before")
    @classmethod
    def positive_or_none(cls, value: Any) -> int | None:
        if value is None:
            return None
        try:
            parsed = int(round(float(value)))
        except (TypeError, ValueError):
            return None
        return parsed if parsed > 0 else None

    @field_validator("currency", mode="before")
    @classmethod
    def clean_currency(cls, value: Any) -> str:
        text = str(value).strip().upper() if value else "IDR"
        return text[:12] if len(text) >= 3 else "IDR"

    @field_validator("transaction_type", mode="before")
    @classmethod
    def clean_type(cls, value: Any) -> str:
        text = str(value).strip().lower() if value else "expense"
        return text if text in {"expense", "income", "transfer"} else "expense"

    @field_validator("confidence", mode="before")
    @classmethod
    def clean_confidence(cls, value: Any) -> str:
        text = str(value).strip().lower() if value else "medium"
        return text if text in {"high", "medium", "low"} else "medium"

    @field_validator("occurred_at", mode="before")
    @classmethod
    def parse_dt(cls, value: Any) -> datetime | None:
        if not value:
            return None
        if isinstance(value, datetime):
            return value
        try:
            return datetime.fromisoformat(str(value).replace("Z", "+00:00"))
        except ValueError:
            return None


def _post(url: str, headers: dict[str, str], body: dict[str, Any], timeout: float) -> Any:
    """Isolated HTTP call so unit tests can mock the vision provider."""
    response = requests.post(url, headers=headers, json=body, timeout=timeout)
    response.raise_for_status()
    return response.json()


def extract_json(text: str) -> dict[str, Any]:
    cleaned = text.strip()
    if cleaned.startswith("```"):
        cleaned = cleaned.split("\n", 1)[-1]
        if cleaned.endswith("```"):
            cleaned = cleaned.rsplit("```", 1)[0]
    start = cleaned.find("{")
    end = cleaned.rfind("}")
    if start == -1 or end == -1 or end <= start:
        raise ValueError("No JSON object in vision response")
    result = json.loads(cleaned[start : end + 1])
    if not isinstance(result, dict):
        raise ValueError("Vision response must be a JSON object")
    return result


def require_vision(settings: Settings) -> None:
    if not settings.recipe_api_url or not settings.recipe_api_key:
        raise ApiError(
            503,
            "receipt_parser_unavailable",
            "Pemindai struk belum dikonfigurasi di server.",
        )


def ask_vision(
    settings: Settings,
    *,
    system: str,
    text: str,
    images: Sequence[tuple[str, str]],
    timeout: float,
    **options: Any,
) -> str:
    """Send images as (mime type, base64) and return the model's answer as text."""
    require_vision(settings)
    raw = _post(
        f"{str(settings.recipe_api_url).rstrip('/')}/chat/completions",
        {
            "Authorization": f"Bearer {settings.recipe_api_key}",
            "Content-Type": "application/json",
        },
        {
            "model": settings.recipe_model,
            **options,
            "messages": [
                {"role": "system", "content": system},
                {
                    "role": "user",
                    "content": [
                        {"type": "text", "text": text},
                        *(
                            {
                                "type": "image_url",
                                "image_url": {"url": f"data:{mime};base64,{data.strip()}"},
                            }
                            for mime, data in images
                        ),
                    ],
                },
            ],
        },
        timeout=timeout,
    )
    content = raw["choices"][0]["message"]["content"]
    if isinstance(content, list):
        content = "".join(str(part.get("text", "")) for part in content if isinstance(part, dict))
    return str(content)


def parse_receipt_image(
    *,
    image_base64: str,
    mime_type: str,
    hint: str | None,
    categories: Sequence[Category],
    accounts: Sequence[FinancialAccount],
    settings: Settings,
) -> ParsedReceiptPayload:
    require_vision(settings)

    cat_lines = [{"id": str(c.id), "name": c.name, "type": c.category_type} for c in categories]
    acct_lines = [
        {"id": str(a.id), "name": a.name, "kind": a.kind.value, "currency": a.currency}
        for a in accounts
        if a.status == "active"
    ]
    user_context = {
        "accounts": acct_lines,
        "categories": cat_lines,
        **({"hint": hint.strip()} if hint and hint.strip() else {}),
    }

    try:
        content = ask_vision(
            settings,
            system=SYSTEM_PROMPT,
            text=(
                "Baca gambar struk/bukti transaksi berikut. "
                f"Daftar akun dan kategori rumah tangga: {json.dumps(user_context)}"
            ),
            images=[(mime_type, image_base64)],
            timeout=min(settings.recipe_timeout_seconds, 45.0),
            temperature=0.1,
        )
        parsed = ParsedReceiptPayload.model_validate(extract_json(content))
    except ApiError:
        raise
    except (requests.RequestException, LookupError, TypeError, ValueError) as exc:
        logger.warning("receipt_parse_failed", exception_type=type(exc).__name__)
        raise ApiError(
            502,
            "receipt_parse_failed",
            "Gagal membaca struk. Coba foto ulang yang lebih jelas atau isi manual.",
        ) from exc

    valid_cat_ids = {str(c.id) for c in categories}
    valid_acct_ids = {str(a.id) for a in accounts if a.status == "active"}
    if parsed.category_id not in valid_cat_ids:
        parsed.category_id = None
    if parsed.account_id not in valid_acct_ids:
        parsed.account_id = None
    return parsed


def safe_uuid(value: str | None) -> uuid.UUID | None:
    if not value:
        return None
    try:
        return uuid.UUID(value)
    except ValueError:
        return None
