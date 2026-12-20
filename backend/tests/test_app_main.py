"""backend/app: HTTPS gate, per-IP limiter, and dependency-based auth on routes."""

import os
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest
from fastapi.testclient import TestClient

import shared.auth as auth
# app.dependencies builds a Supabase client at import time and needs these set.
# patch.dict restores the environment afterwards so opt-in live tests (RLS) keep
# skipping when real credentials are absent. Placeholder values only.
with patch.dict(
    os.environ,
    {
        "SUPABASE_URL": os.environ.get("SUPABASE_URL") or "https://example.supabase.co",
        "SUPABASE_KEY": os.environ.get("SUPABASE_KEY")
        or "test-placeholder-key",
    },
):
    from app import main as main_module  # noqa: E402
from shared.rate_limiting import SlidingWindowRateLimiter

PROFILE = {"id": "user-a", "role": "student", "college": "BITS", "campus_id": "c1"}


@pytest.fixture
def fake_db(monkeypatch):
    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id="user-a"))
    q = fs.table.return_value
    q.select.return_value = q
    q.eq.return_value = q
    q.limit.return_value = q
    q.execute.return_value = SimpleNamespace(data=[dict(PROFILE)])
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    return fs


H = {"Authorization": "Bearer tok"}


def test_me_requires_token():
    client = TestClient(main_module.app)
    resp = client.get("/me")
    assert resp.status_code == 401
    assert resp.headers["WWW-Authenticate"] == "Bearer"


def test_me_returns_profile(fake_db):
    resp = TestClient(main_module.app).get("/me", headers=H)
    assert resp.status_code == 200
    assert resp.json()["user_id"] == "user-a"
    assert resp.json()["role"] == "student"


def test_me_forbidden_for_unknown_db_role(fake_db):
    fake_db.table.return_value.execute.return_value = SimpleNamespace(data=[{**PROFILE, "role": "guest"}])
    assert TestClient(main_module.app).get("/me", headers=H).status_code == 403


def test_trigger_check_uses_rpc_with_authenticated_uid(fake_db, monkeypatch):
    rpc = MagicMock()
    rpc.return_value.execute.return_value = SimpleNamespace(data=[{"t": 1}])
    monkeypatch.setattr(main_module.supabase, "rpc", rpc)
    resp = TestClient(main_module.app).post("/nova/trigger/check", headers=H)
    assert resp.status_code == 200
    assert resp.json()["trigger_needed"] is True
    rpc.assert_called_once_with("get_nova_triggers", {"p_user_id": "user-a"})


def test_trigger_check_is_rate_limited_per_user(fake_db, monkeypatch):
    monkeypatch.setattr(main_module.supabase, "rpc", MagicMock())
    monkeypatch.setattr(
        auth, "rate_limiter", SlidingWindowRateLimiter({"general": (100, 60.0), "nova": (1, 60.0)})
    )
    client = TestClient(main_module.app)
    assert client.post("/nova/trigger/check", headers=H).status_code == 200
    resp = client.post("/nova/trigger/check", headers=H)
    assert resp.status_code == 429
    assert "Retry-After" in resp.headers


def test_https_not_enforced_by_default(monkeypatch):
    monkeypatch.delenv("REQUIRE_HTTPS", raising=False)
    monkeypatch.delenv("ENV", raising=False)
    external = TestClient(main_module.app, client=("198.51.100.50", 1234))
    assert external.get("/me").status_code == 401  # reached the auth dependency


def test_https_enforced_in_production_for_remote_clients(monkeypatch):
    monkeypatch.delenv("REQUIRE_HTTPS", raising=False)
    monkeypatch.setenv("ENV", "production")
    external = TestClient(main_module.app, client=("198.51.100.50", 1234))
    assert external.get("/me").status_code == 403
    assert external.get("/health").status_code == 200  # bypass
    local = TestClient(main_module.app, client=("127.0.0.1", 1234))
    assert local.get("/me").status_code == 401


def test_https_gate_ignores_spoofed_forwarded_proto(monkeypatch):
    monkeypatch.setenv("REQUIRE_HTTPS", "true")
    external = TestClient(main_module.app, client=("198.51.100.50", 1234))
    resp = external.get("/me", headers={"X-Forwarded-Proto": "https"})
    assert resp.status_code == 403


def test_require_https_false_overrides_production(monkeypatch):
    monkeypatch.setenv("ENV", "production")
    monkeypatch.setenv("REQUIRE_HTTPS", "false")
    external = TestClient(main_module.app, client=("198.51.100.50", 1234))
    assert external.get("/me").status_code == 401


def test_per_ip_limit_and_preflight_bypass(monkeypatch):
    monkeypatch.setattr(auth, "rate_limiter", SlidingWindowRateLimiter({"general": (2, 60.0), "nova": (2, 60.0)}))
    client = TestClient(main_module.app)
    assert client.get("/me").status_code == 401
    assert client.get("/me").status_code == 401
    assert client.get("/me").status_code == 429
    for _ in range(3):
        resp = client.options(
            "/me", headers={"Origin": "http://localhost:3000", "Access-Control-Request-Method": "GET"}
        )
        assert resp.status_code != 429


def test_per_ip_limit_429_includes_cors_for_allowed_origin(monkeypatch):
    monkeypatch.setattr(auth, "rate_limiter", SlidingWindowRateLimiter({"general": (1, 60.0), "nova": (2, 60.0)}))
    client = TestClient(main_module.app)
    headers = {"Origin": "http://localhost:3000"}

    assert client.get("/me", headers=headers).status_code == 401
    response = client.get("/me", headers=headers)

    assert response.status_code == 429
    assert response.headers["Access-Control-Allow-Origin"] == "http://localhost:3000"


def test_cors_default_origins_not_wildcard(monkeypatch):
    from shared.http import cors_kwargs

    monkeypatch.delenv("ALLOWED_ORIGINS", raising=False)
    kw = cors_kwargs()
    assert "*" not in kw["allow_origins"]
    monkeypatch.setenv("ALLOWED_ORIGINS", "https://a.example, https://b.example")
    assert cors_kwargs()["allow_origins"] == ["https://a.example", "https://b.example"]
    monkeypatch.setenv("ALLOWED_ORIGINS", "*")
    assert cors_kwargs()["allow_credentials"] is False
