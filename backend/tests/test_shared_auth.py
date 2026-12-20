"""shared.auth: get_user-based verification, ownership, profile/roles, rate limits."""

import base64
import json
import logging
import time
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi import Depends, FastAPI, HTTPException
from fastapi.testclient import TestClient

import shared.auth as auth
from shared.auth import (
    get_current_profile,
    get_current_user_id,
    rate_limit,
    require_roles,
    require_same_user,
)
from shared.rate_limiting import SlidingWindowRateLimiter


class FakeSupabase:
    """Stands in for the service-role client: auth.get_user + users table."""

    def __init__(self, tokens=None, profiles=None):
        self.tokens = tokens or {}
        self.profiles = profiles or {}
        self.get_user_calls = 0
        self.auth = SimpleNamespace(get_user=self._get_user)

    def _get_user(self, token):
        self.get_user_calls += 1
        if token not in self.tokens:
            raise ValueError(f"bad token {token}")
        return SimpleNamespace(user=SimpleNamespace(id=self.tokens[token]))

    def table(self, name):
        assert name == "users"
        outer = self
        query = MagicMock()
        state = {}
        query.select.return_value = query
        query.limit.return_value = query
        query.eq.side_effect = lambda col, val: (state.update(id=val), query)[1]
        query.execute.side_effect = lambda: SimpleNamespace(
            data=[outer.profiles[state["id"]]] if state["id"] in outer.profiles else []
        )
        return query


@pytest.fixture
def fake(monkeypatch):
    fs = FakeSupabase(
        tokens={"tok-a": "user-a", "tok-b": "user-b", "tok-ghost": "ghost"},
        profiles={
            "user-a": {"id": "user-a", "role": "student", "college": "BITS", "campus_id": "c1"},
            "user-b": {"id": "user-b", "role": "teacher", "college": None, "campus_id": None},
        },
    )
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    return fs


@pytest.fixture
def client(fake):
    app = FastAPI()

    @app.get("/uid")
    def uid(u: str = Depends(get_current_user_id)):
        return {"uid": u}

    @app.get("/things/{user_id}", dependencies=[Depends(require_same_user)])
    def things(user_id: str):
        return {"user_id": user_id}

    @app.get("/profile")
    def profile(p: dict = Depends(get_current_profile)):
        return p

    @app.get("/staff")
    def staff(p: dict = Depends(require_roles("admin", "super_admin"))):
        return p

    @app.get("/students")
    def students(p: dict = Depends(require_roles("student"))):
        return p

    @app.get("/limited", dependencies=[Depends(rate_limit("general"))])
    def limited():
        return {"ok": True}

    return TestClient(app)


def make_exp_token(exp: float) -> str:
    """Opaque 3-part token with an exp claim, built at runtime (no literal)."""
    enc = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")  # noqa: E731
    return ".".join([enc({"alg": "none"}), enc({"exp": exp}), "sig"])


def bearer(tok):
    return {"Authorization": f"Bearer {tok}"}


def test_missing_token_is_401_with_www_authenticate(client):
    resp = client.get("/uid")
    assert resp.status_code == 401
    assert resp.headers["WWW-Authenticate"] == "Bearer"


def test_invalid_token_is_401(client):
    resp = client.get("/uid", headers=bearer("nope"))
    assert resp.status_code == 401
    assert resp.headers["WWW-Authenticate"] == "Bearer"


def test_valid_token_returns_uid_and_caches(client, fake):
    tok = make_exp_token(time.time() + 3600)
    fake.tokens[tok] = "user-a"
    for _ in range(3):
        assert client.get("/uid", headers=bearer(tok)).json() == {"uid": "user-a"}
    assert fake.get_user_calls == 1


def test_token_cache_expires(client, fake, monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(auth, "_token_cache", auth._TTLCache(30.0, 1000, clock=lambda: clock[0]))
    tok = make_exp_token(time.time() + 3600)
    fake.tokens[tok] = "user-a"
    client.get("/uid", headers=bearer(tok))
    clock[0] = 31.0
    client.get("/uid", headers=bearer(tok))
    assert fake.get_user_calls == 2


def test_cache_ttl_capped_at_token_expiry(client, fake, monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(auth, "_token_cache", auth._TTLCache(30.0, 1000, clock=lambda: clock[0]))
    tok = make_exp_token(time.time() + 5)  # expires well before the 30s TTL
    fake.tokens[tok] = "user-a"
    client.get("/uid", headers=bearer(tok))
    clock[0] = 4.0
    client.get("/uid", headers=bearer(tok))
    assert fake.get_user_calls == 1  # still cached inside token lifetime
    clock[0] = 6.0
    client.get("/uid", headers=bearer(tok))
    assert fake.get_user_calls == 2  # not served from cache past exp


def test_token_without_readable_exp_is_not_cached(client, fake):
    for _ in range(3):
        client.get("/uid", headers=bearer("tok-a"))
    assert fake.get_user_calls == 3


def test_expired_token_exp_is_not_cached(client, fake):
    tok = make_exp_token(time.time() - 10)
    fake.tokens[tok] = "user-a"
    client.get("/uid", headers=bearer(tok))
    client.get("/uid", headers=bearer(tok))
    assert fake.get_user_calls == 2


def test_exp_is_never_trusted_for_auth(client):
    # A well-formed unexpired token that get_user rejects is still 401.
    assert client.get("/uid", headers=bearer(make_exp_token(time.time() + 3600))).status_code == 401


def test_fresh_role_bypasses_profile_cache(client, fake):
    client.get("/profile", headers=bearer("tok-a"))  # populate cache (student)
    fake.profiles["user-a"]["role"] = "admin"
    assert client.get("/profile", headers=bearer("tok-a")).json()["role"] == "student"  # stale
    assert auth.get_fresh_role("user-a") == "admin"


def test_get_auth_client_loads_dotenv_first(monkeypatch):
    order = []
    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: (order.append("dotenv"), monkeypatch.setenv("SUPABASE_URL", "http://x"), monkeypatch.setenv("SUPABASE_KEY", "k")))
    monkeypatch.setattr(auth, "create_client", lambda u, k: order.append(("client", u, k)) or "C")
    monkeypatch.delenv("SUPABASE_URL", raising=False)
    monkeypatch.delenv("SUPABASE_KEY", raising=False)
    auth.get_auth_client.cache_clear()
    try:
        assert auth.get_auth_client() == "C"
    finally:
        auth.get_auth_client.cache_clear()
    assert order == ["dotenv", ("client", "http://x", "k")]


def test_rate_limiter_reads_quota_env_lazily_after_dotenv(monkeypatch):
    lim = auth._LazyRateLimiter()  # constructing it must not read env
    monkeypatch.delenv("SKOLAR_RATE_LIMIT_GENERAL_REQUESTS", raising=False)
    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: monkeypatch.setenv("SKOLAR_RATE_LIMIT_GENERAL_REQUESTS", "1"))
    assert lim.check("k", "general").allowed
    assert not lim.check("k", "general").allowed  # quota of 1 came from "the .env"


def test_token_cache_is_capped():
    cache = auth._TTLCache(30.0, 3)
    for i in range(10):
        cache.set(f"k{i}", i)
    assert len(cache._data) == 3
    assert cache.get("k9") == 9 and cache.get("k0") is None


def test_tokens_never_logged(client, caplog):
    with caplog.at_level(logging.DEBUG):
        client.get("/uid", headers=bearer("super-secret-token-value"))
    assert "super-secret-token-value" not in caplog.text


def test_other_users_path_is_403(client):
    resp = client.get("/things/user-b", headers=bearer("tok-a"))
    assert resp.status_code == 403


def test_own_path_is_200(client):
    resp = client.get("/things/user-a", headers=bearer("tok-a"))
    assert resp.status_code == 200
    assert resp.json() == {"user_id": "user-a"}


def test_ownership_without_token_is_401(client):
    assert client.get("/things/user-a").status_code == 401


def test_require_same_user_direct():
    with pytest.raises(HTTPException) as err:
        require_same_user("b", authenticated_user_id="a")
    assert err.value.status_code == 403
    assert require_same_user("a", authenticated_user_id="a") == "a"


def test_profile_has_expected_keys(client):
    body = client.get("/profile", headers=bearer("tok-a")).json()
    assert body == {"id": "user-a", "role": "student", "college": "BITS", "campus_id": "c1"}


def test_profile_missing_row_is_409(client):
    resp = client.get("/profile", headers=bearer("tok-ghost"))
    assert resp.status_code == 409
    assert resp.json()["detail"] == "Profile not found"


def test_profile_is_cached(client, fake, monkeypatch):
    client.get("/profile", headers=bearer("tok-a"))
    fake.profiles.clear()
    assert client.get("/profile", headers=bearer("tok-a")).status_code == 200


def test_roles_come_from_db_not_claims(client):
    assert client.get("/students", headers=bearer("tok-a")).status_code == 200
    assert client.get("/staff", headers=bearer("tok-a")).status_code == 403
    # user-b's DB role is not an accepted role at all
    assert client.get("/students", headers=bearer("tok-b")).status_code == 403


def test_rate_limit_429_with_retry_after(client, monkeypatch):
    monkeypatch.setattr(auth, "rate_limiter", SlidingWindowRateLimiter({"general": (2, 60.0)}))
    h = bearer("tok-a")
    assert client.get("/limited", headers=h).status_code == 200
    assert client.get("/limited", headers=h).status_code == 200
    resp = client.get("/limited", headers=h)
    assert resp.status_code == 429
    assert resp.headers["Retry-After"] == "60"
    # other users have their own counter
    assert client.get("/limited", headers=bearer("tok-b")).status_code == 200
