"""Cooking ideas from an OpenAI-compatible chat completions endpoint."""

import json
from collections.abc import Sequence
from datetime import date
from typing import Any

import requests
import structlog
from pydantic import BaseModel, Field, ValidationError, field_validator

from app.config import Settings
from app.errors import ApiError
from app.pantry_models import PantryItem

logger = structlog.get_logger()

STAPLES = (
    "garam",
    "gula",
    "minyak goreng",
    "air",
    "bawang merah",
    "bawang putih",
    "merica",
    "kecap",
)
DIFFICULTIES = ("mudah", "sedang", "sulit")
STORAGE_LABELS = {"fridge": "kulkas", "freezer": "freezer", "shelf": "rak"}

SYSTEM_PROMPT = f"""Kamu membantu juru masak rumahan di sebuah keluarga Indonesia.
Tugasmu: usulkan tepat 3 resep yang bisa dimasak hari ini dari isi dapur yang diberikan.

Aturan:
- Utamakan bahan yang paling lama disimpan atau paling dekat dengan tanggal "pakai sebelum".
- Selain isi dapur, anggap hanya bumbu dasar ini yang tersedia: {", ".join(STAPLES)}.
  Bahan lain yang dibutuhkan wajib dicantumkan di "extra".
- Judul, ringkasan, dan langkah dalam Bahasa Indonesia yang sederhana.
- Untuk setiap bahan dari isi dapur yang dipakai, isi "pantry_item_id" dengan id bahan itu persis.
- "difficulty" hanya boleh "mudah", "sedang", atau "sulit".
- "method" satu kata, misalnya "Tumis", "Rebus", "Goreng", "Kukus", "Panggang".

Balas HANYA dengan satu objek JSON, tanpa teks lain, dengan bentuk:
{{"recipes": [{{"title": str, "summary": str, "minutes": int, "servings": int,
"difficulty": "mudah"|"sedang"|"sulit", "method": str,
"uses": [{{"pantry_item_id": str, "name": str, "amount": str}}],
"extra": [{{"name": str, "amount": str}}],
"steps": [str]}}]}}"""


class RecipeUse(BaseModel):
    pantry_item_id: str | None = None
    name: str = Field(min_length=1, max_length=120)
    amount: str = Field(default="", max_length=80)

    @field_validator("pantry_item_id", mode="before")
    @classmethod
    def as_text(cls, value: Any) -> str | None:
        return None if value is None else str(value)

    @field_validator("amount", mode="before")
    @classmethod
    def amount_text(cls, value: Any) -> str:
        return "" if value is None else str(value)


class RecipeExtra(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    amount: str = Field(default="", max_length=80)

    @field_validator("amount", mode="before")
    @classmethod
    def amount_text(cls, value: Any) -> str:
        return "" if value is None else str(value)


class Recipe(BaseModel):
    title: str = Field(min_length=1, max_length=120)
    summary: str = Field(default="", max_length=400)
    minutes: int
    servings: int
    difficulty: str = "sedang"
    method: str = Field(min_length=1, max_length=40)
    uses: list[RecipeUse] = Field(default_factory=list, max_length=30)
    extra: list[RecipeExtra] = Field(default_factory=list, max_length=30)
    steps: list[str] = Field(min_length=1, max_length=30)

    @field_validator("minutes")
    @classmethod
    def clamp_minutes(cls, value: int) -> int:
        return min(max(value, 1), 600)

    @field_validator("servings")
    @classmethod
    def clamp_servings(cls, value: int) -> int:
        return min(max(value, 1), 12)

    @field_validator("difficulty", mode="before")
    @classmethod
    def known_difficulty(cls, value: Any) -> str:
        text = str(value).strip().lower() if value is not None else ""
        return text if text in DIFFICULTIES else "sedang"

    @field_validator("steps")
    @classmethod
    def non_empty_steps(cls, value: list[str]) -> list[str]:
        steps = [step.strip() for step in value if step.strip()]
        if not steps:
            raise ValueError("Recipe needs steps")
        return steps


class RecipeReply(BaseModel):
    recipes: list[Recipe] = Field(min_length=3, max_length=5)


def _post(url: str, headers: dict[str, str], body: dict[str, Any], timeout: float) -> Any:
    """The one network call; tests replace this."""
    response = requests.post(url, headers=headers, json=body, timeout=timeout)
    response.raise_for_status()
    return response.json()


def _user_message(
    items: Sequence[PantryItem], note: str | None, servings: int, today: date
) -> str:
    lines = [f"Hari ini {today.isoformat()}. Masak untuk {servings} orang.", "", "Isi dapur:"]
    for item in items:
        age = max((today - item.stored_on).days, 0)
        parts = [
            f"id={item.id}",
            item.name,
            f"jumlah: {item.quantity}" if item.quantity else None,
            f"di {STORAGE_LABELS.get(item.storage, item.storage)}",
            f"sudah {age} hari",
            f"pakai sebelum {item.use_by.isoformat()}" if item.use_by else None,
            f"catatan: {item.note}" if item.note else None,
        ]
        lines.append("- " + "; ".join(part for part in parts if part))
    if note:
        lines += ["", f"Permintaan: {note}"]
    return "\n".join(lines)


def _json_object(content: str) -> Any:
    text = content.strip()
    if text.startswith("```"):
        text = text.split("\n", 1)[1] if "\n" in text else ""
        text = text.rsplit("```", 1)[0]
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        raise ValueError("Reply has no JSON object")
    return json.loads(text[start : end + 1])


def _failed(reason: str, **fields: Any) -> ApiError:
    logger.warning("recipe_service_failed", reason=reason, **fields)
    return ApiError(502, "recipe_service_failed", "Cooking ideas could not be prepared; try again")


def suggest_recipes(
    settings: Settings,
    items: Sequence[PantryItem],
    note: str | None,
    servings: int,
    today: date,
) -> list[dict[str, Any]]:
    """Ask the model for three recipes and return them validated as plain dicts."""
    if not settings.recipe_api_url:
        raise ApiError(503, "recipe_service_unavailable", "Cooking ideas are not configured")
    headers = {"Content-Type": "application/json"}
    if settings.recipe_api_key:
        headers["Authorization"] = f"Bearer {settings.recipe_api_key}"
    body = {
        "model": settings.recipe_model,
        "stream": False,
        "max_tokens": 4000,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": _user_message(items, note, servings, today)},
        ],
    }
    url = settings.recipe_api_url.rstrip("/") + "/chat/completions"
    try:
        payload = _post(url, headers, body, settings.recipe_timeout_seconds)
    except requests.RequestException as error:
        status = error.response.status_code if error.response is not None else None
        raise _failed("http", error_type=type(error).__name__, status_code=status) from error
    except ValueError as error:
        raise _failed("response_not_json") from error
    try:
        content = payload["choices"][0]["message"]["content"]
        if not isinstance(content, str):
            raise TypeError("content is not text")
        reply = RecipeReply.model_validate(_json_object(content))
    except (KeyError, IndexError, TypeError, ValueError, ValidationError) as error:
        raise _failed("unparseable", error_type=type(error).__name__) from error

    known = {str(item.id) for item in items}
    recipes = []
    for recipe in reply.recipes[:3]:
        for use in recipe.uses:
            if use.pantry_item_id not in known:
                use.pantry_item_id = None
        recipes.append(recipe.model_dump())
    return recipes
