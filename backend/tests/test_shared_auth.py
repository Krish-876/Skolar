"""shared.auth: get_user-based verification, ownership, profile/roles, rate limits."""

import logging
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
    for _ in range(3):
        assert client.get("/uid", headers=bearer("tok-a")).json() == {"uid": "user-a"}
    assert fake.get_user_calls == 1


def test_token_cache_expires(client, fake, monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(auth, "_token_cache", auth._TTLCache(30.0, 1000, clock=lambda: clock[0]))
    client.get("/uid", headers=bearer("tok-a"))
    clock[0] = 31.0
    client.get("/uid", headers=bearer("tok-a"))
    assert fake.get_user_calls == 2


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
