"""Shared FastAPI dependencies. Routers stay thin - all wiring lives here."""
import logging

from groq import Groq
from supabase import Client

from nova.api.sessions import UserSession, get_or_create_session
from nova.services.clients import get_clients, get_supabase_client, get_supabase_credentials

logger = logging.getLogger(__name__)


def get_supabase_and_groq() -> tuple[Client, Groq, Groq | None]:
    return get_clients()


def get_supabase() -> Client:
    """Supabase only, for routes that make no LLM call (no Groq key needed)."""
    url, key = get_supabase_credentials()
    return get_supabase_client(url, key)


def get_session(user_id: str, clients: tuple) -> UserSession:
    supabase, _groq, _groq_backup = clients
    return get_or_create_session(user_id, supabase)


# Auth lives in shared.auth (backend/ is the common deploy root for app, nova
# and pyq). Re-exported so existing imports keep working.
from shared.auth import (  # noqa: E402,F401
    get_current_profile,
    get_current_user_id,
    rate_limit,
    require_roles,
    require_same_user,
)
