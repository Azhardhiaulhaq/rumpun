from functools import lru_cache

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_prefix="RUMPUN_", extra="ignore")

    environment: str = "development"
    database_url: str = "postgresql+psycopg://rumpun:rumpun@localhost:5432/rumpun"
    jwt_secret: str = Field(min_length=32)
    jwt_algorithm: str = "HS256"
    access_token_minutes: int = 15
    refresh_token_days: int = 30
    google_client_id: str | None = None
    google_ios_client_id: str | None = None
    google_issuers: tuple[str, ...] = ("accounts.google.com", "https://accounts.google.com")
    gmail_oauth_client_id: str | None = None
    gmail_oauth_client_secret: str | None = None
    gmail_oauth_redirect_uri: str | None = None
    gmail_token_key: str | None = None
    gmail_sync_minutes: int = Field(default=30, ge=1)
    jev_api_key: str | None = None
    firebase_project_id: str | None = None
    rate_limit_attempts: int = 10
    rate_limit_window_seconds: int = 60

    # Inbound email forwarding. The domain is what household addresses are
    # built on; the secret authenticates the mail provider's webhook, because
    # anything that can call it can create candidates.
    # Deliberately unroutable: an install that forgets to set this should
    # produce an address that cannot receive mail, not one pointing at a
    # domain somebody else owns.
    inbound_email_domain: str = "invalid.example"
    inbound_webhook_secret: str | None = None
    # Bodies are kept only long enough for a person to review the candidate.
    inbound_retain_body_days: int = 30

    # Cooking ideas for the pantry. Any OpenAI-compatible chat completions
    # endpoint works; the URL is the base ending in /v1. Without it the ideas
    # endpoint answers 503 instead of guessing.
    recipe_api_url: str | None = None
    recipe_api_key: str | None = None
    recipe_model: str = "cc/claude-opus-5-5"
    recipe_timeout_seconds: float = Field(default=90, gt=0)

    @field_validator("jwt_secret")
    @classmethod
    def reject_default_secret(cls, value: str) -> str:
        if value in {"change-me", "secret", "development-secret"}:
            raise ValueError("RUMPUN_JWT_SECRET must not use a known default")
        return value

    @field_validator("gmail_oauth_redirect_uri")
    @classmethod
    def require_safe_gmail_redirect(cls, value: str | None) -> str | None:
        if value and not (
            value.startswith("https://")
            or value.startswith("http://localhost:")
            or value.startswith("http://127.0.0.1:")
        ):
            raise ValueError("Gmail OAuth redirect URI must use HTTPS or local loopback")
        return value


@lru_cache
def get_settings() -> Settings:
    return Settings()  # type: ignore[call-arg]
