import os

from fastapi import APIRouter

from nova.schemas.api import HealthResponse

router = APIRouter(tags=["health"])


def _is_set(*names: str) -> bool:
    return all((os.environ.get(name) or "").strip() for name in names)


@router.get("/health", response_model=HealthResponse)
def health():
    """Public and fast, for the host's health check: no network call, no client built, and only
    whether each setting is present, never its value."""
    supabase = _is_set("SUPABASE_URL", "SUPABASE_KEY")
    groq = _is_set("GROQ_API_KEY")
    return HealthResponse(
        status="ok" if supabase and groq else "degraded",
        supabase=supabase,
        groq=groq,
        groq_backup=_is_set("GROQ_API_KEY_2"),
    )
