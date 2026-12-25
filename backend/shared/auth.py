"""Shared authentication / authorization dependencies for app, nova and pyq.

Tokens are verified with ``supabase.auth.get_user(token)`` (never locally), so
this works regardless of the project's JWT signing-key type. Roles come only
from ``public.users.role`` - never from JWT claims.
"""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import os
import threading
import time
from collections.abc import Callable
from functools import lru_cache
from typing import Any

from dotenv import load_dotenv
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from supabase import Client, create_client

from shared import request_timing
from shared.rate_limiting import SlidingWindowRateLimiter

logger = logging.getLogger(__name__)

TOKEN_CACHE_TTL_SECONDS = 30.0
TOKEN_CACHE_MAX_ENTRIES = 1000
PROFILE_CACHE_TTL_SECONDS = 60.0
PROFILE_CACHE_MAX_ENTRIES = 1000

_bearer = HTTPBearer(auto_error=False)


class _TTLCache:
    """Tiny thread-safe TTL cache with a hard size cap (oldest evicted first)."""

    def __init__(self, ttl: float, max_entries: int, clock: Callable[[], float] = time.monotonic) -> None:
        self._ttl = ttl
        self._max = max_entries
        self._clock = clock
        self._data: dict[str, tuple[float, Any]] = {}
        self._lock = threading.Lock()

    def get(self, key: str) -> Any | None:
        with self._lock:
            item = self._data.get(key)
            if item is None:
                return None
            expires, value = item
            if expires <= self._clock():
                del self._data[key]
                return None
            return value

    def set(self, key: str, value: Any, ttl: float | None = None) -> None:
        """Store ``value``; ``ttl`` can only shorten the default TTL."""
        entry_ttl = self._ttl if ttl is None else min(self._ttl, ttl)
        if entry_ttl <= 0:
            return
        with self._lock:
            now = self._clock()
            if len(self._data) >= self._max and key not in self._data:
                for k in [k for k, (exp, _) in self._data.items() if exp <= now]:
                    del self._data[k]
                while len(self._data) >= self._max:
                    del self._data[next(iter(self._data))]
            self._data[key] = (now + entry_ttl, value)

    def clear(self) -> None:
        with self._lock:
            self._data.clear()


_token_cache = _TTLCache(TOKEN_CACHE_TTL_SECONDS, TOKEN_CACHE_MAX_ENTRIES)
_profile_cache = _TTLCache(PROFILE_CACHE_TTL_SECONDS, PROFILE_CACHE_MAX_ENTRIES)


def clear_auth_caches() -> None:
    """Test isolation helper."""
    _token_cache.clear()
    _profile_cache.clear()


@lru_cache(maxsize=1)
def get_auth_client() -> Client:
    """Lazily built service-role client used for token verification and the
    profile lookup. Tests patch this function."""
    load_dotenv()  # credentials may live only in .env (existing env vars win)
    url = os.environ.get("SUPABASE_URL")
    key = os.environ.get("SUPABASE_KEY")
    if not url or not key:
        raise RuntimeError("SUPABASE_URL and SUPABASE_KEY must be set.")
    return create_client(url, key)


def _token_remaining_seconds(token: str) -> float:
    """Seconds until the token's ``exp``, read from the UNVERIFIED payload.

    Used only to shorten a cache TTL, never to trust the token (that is
    ``get_user``'s job). Returns 0 when exp cannot be read, so such tokens
    are not cached."""
    try:
        payload_b64 = token.split(".")[1]
        payload = json.loads(base64.urlsafe_b64decode(payload_b64 + "=" * (-len(payload_b64) % 4)))
        exp = payload["exp"]
        if isinstance(exp, bool) or not isinstance(exp, (int, float)):
            return 0.0
        return max(0.0, float(exp) - time.time())
    except Exception:
        return 0.0


def _unauthorized() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or missing authentication token.",
        headers={"WWW-Authenticate": "Bearer"},
    )


def get_current_user_id(
    credentials: HTTPAuthorizationCredentials | None = Depends(_bearer),
) -> str:
    """Return the authenticated user's UID, or raise 401."""
    if credentials is None or not credentials.credentials:
        raise _unauthorized()
    token = credentials.credentials
    cache_key = hashlib.sha256(token.encode("utf-8")).hexdigest()
    cached = _token_cache.get(cache_key)
    if cached is not None:
        request_timing.event("auth_cached")
        return cached
    try:
        with request_timing.step("auth"):
            response = get_auth_client().auth.get_user(token)
        user = response.user if response else None
    except Exception:
        # Never log the token or the raw exception text (may echo the token).
        logger.warning("Token verification failed.")
        raise _unauthorized() from None
    if not user or not getattr(user, "id", None):
        raise _unauthorized()
    uid = str(user.id)
    _token_cache.set(cache_key, uid, ttl=_token_remaining_seconds(token))
    return uid


def require_same_user(
    user_id: str,
    authenticated_user_id: str = Depends(get_current_user_id),
) -> str:
    """Object-level ownership check for routes with a ``{user_id}`` path param."""
    if authenticated_user_id != user_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Cannot access another user's data.",
        )
    return authenticated_user_id


def get_fresh_role(uid: str) -> str | None:
    """Current ``public.users.role`` read straight from the DB, bypassing the
    profile cache. Use for attribution that must reflect a just-changed role."""
    try:
        rows = get_auth_client().table("users").select("role").eq("id", uid).limit(1).execute().data
    except Exception:
        logger.exception("Fresh role lookup failed.")
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Unable to load profile.",
        ) from None
    if not rows:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Profile not found")
    return rows[0].get("role")


def get_current_profile(uid: str = Depends(get_current_user_id)) -> dict:
    """Profile (id, role, college, campus_id) from public.users; 409 if absent."""
    cached = _profile_cache.get(uid)
    if cached is not None:
        return dict(cached)
    try:
        rows = (
            get_auth_client()
            .table("users")
            .select("id, role, college, campus_id")
            .eq("id", uid)
            .limit(1)
            .execute()
            .data
        )
    except Exception:
        logger.exception("Profile lookup failed.")
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Unable to load profile.",
        ) from None
    if not rows:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Profile not found")
    row = rows[0]
    profile = {
        "id": row.get("id", uid),
        "role": row.get("role"),
        "college": row.get("college"),
        "campus_id": row.get("campus_id"),
    }
    _profile_cache.set(uid, profile)
    return dict(profile)


def require_roles(*roles: str) -> Callable[..., dict]:
    """Dependency factory: allow only profiles whose public.users.role is listed."""
    allowed = frozenset(r.lower() for r in roles)

    def _dependency(profile: dict = Depends(get_current_profile)) -> dict:
        role = profile.get("role")
        if not isinstance(role, str) or role.lower() not in allowed:
            raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Insufficient permissions.")
        return profile

    return _dependency


def _positive_int_env(name: str, default: int) -> int:
    raw = os.getenv(name)
    if raw is None:
        return default
    try:
        value = int(raw)
    except ValueError as exc:
        raise ValueError(f"{name} must be a positive integer.") from exc
    if value <= 0:
        raise ValueError(f"{name} must be a positive integer.")
    return value


def _positive_float_env(name: str, default: float) -> float:
    raw = os.getenv(name)
    if raw is None:
        return default
    try:
        value = float(raw)
    except ValueError as exc:
        raise ValueError(f"{name} must be a positive number.") from exc
    if value <= 0:
        raise ValueError(f"{name} must be a positive number.")
    return value


def _category_limit(category: str, default_requests: int) -> tuple[int, float]:
    prefix = f"SKOLAR_RATE_LIMIT_{category.upper()}"
    return (
        _positive_int_env(f"{prefix}_REQUESTS", default_requests),
        _positive_float_env(f"{prefix}_WINDOW_SECONDS", 60.0),
    )


class _LazyRateLimiter:
    """Builds the real limiter on first use, so SKOLAR_RATE_LIMIT_* values
    that exist only in .env are honoured (.env is loaded just before the
    quotas are read, never at import)."""

    def __init__(self) -> None:
        self._inner: SlidingWindowRateLimiter | None = None
        self._lock = threading.Lock()

    def _get(self) -> SlidingWindowRateLimiter:
        if self._inner is None:
            with self._lock:
                if self._inner is None:
                    load_dotenv()
                    # Provisional defaults until deployment-specific quotas are approved.
                    # Categories are fixed here; add one (e.g. "pyq") by extending this dict.
                    self._inner = SlidingWindowRateLimiter(
                        {
                            "general": _category_limit("general", 100),
                            "nova": _category_limit("nova", 30),
                            "pyq": _category_limit("pyq", 30),
                        }
                    )
        return self._inner

    def check(self, key: str, category: str):
        return self._get().check(key, category)

    def ensure_category(self, category: str, maximum: int, window_seconds: float) -> None:
        self._get().ensure_category(category, maximum, window_seconds)

    def clear(self) -> None:
        if self._inner is not None:  # nothing to clear before first use
            self._inner.clear()

    def reset(self) -> None:
        """Drop the built limiter so quotas are re-read on next use (tests)."""
        with self._lock:
            self._inner = None


rate_limiter = _LazyRateLimiter()


def check_rate_limit(key: str, category: str) -> None:
    """Raise 429 (with Retry-After) when ``key`` is over the category limit."""
    decision = rate_limiter.check(key, category)
    if not decision.allowed:
        headers = {"Retry-After": str(decision.retry_after)} if decision.retry_after is not None else None
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many requests. Please try again later.",
            headers=headers,
        )


def rate_limit(category: str) -> Callable[..., str]:
    """Dependency factory: per-user sliding-window limit for ``category``."""

    def _dependency(uid: str = Depends(get_current_user_id)) -> str:
        rate_limiter.ensure_category(category, *_category_limit(category, 30))
        check_rate_limit(f"user:{uid}", category)
        return uid

    return _dependency
