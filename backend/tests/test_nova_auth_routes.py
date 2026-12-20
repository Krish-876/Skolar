"""Nova API: every {user_id} route is guarded; 401/403/200 behavior end to end."""

from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

import nova.api.main as nova_app
import shared.auth as auth
from shared.rate_limiting import SlidingWindowRateLimiter
from nova.api.deps import get_supabase_and_groq


def _user_id_operations():
    """(method, concrete path) for every operation whose path has {user_id}.

    FastAPI >= 0.14x wraps include_router() results in lazy _IncludedRouter
    objects, so app.routes no longer lists the endpoints; the OpenAPI schema is
    generated from the same routes and is the stable way to enumerate them."""
    ops = []
    for path, item in nova_app.app.openapi()["paths"].items():
        if "{user_id}" not in path:
            continue
        concrete = path.replace("{user_id}", "user-b")
        for method in item:
            if method in {"get", "post", "put", "patch", "delete"}:
                ops.append((method, concrete))
    return ops


@pytest.fixture
def authed(monkeypatch):
    """Caller is user-a; every dependency except auth is mocked out."""
    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id="user-a"))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (MagicMock(), MagicMock(), None)
    yield TestClient(nova_app.app, raise_server_exceptions=False)
    nova_app.app.dependency_overrides.clear()


def test_every_user_id_route_requires_same_user(authed):
    ops = _user_id_operations()
    assert len(ops) >= 10, ops  # chat, facts, reasoning, subjects, proposals
    unguarded = []
    for method, path in ops:
        no_token = authed.request(method, path, json={})
        other_user = authed.request(method, path, json={}, headers={"Authorization": "Bearer tok"})
        if no_token.status_code != 401 or other_user.status_code != 403:
            unguarded.append((method, path, no_token.status_code, other_user.status_code))
    assert not unguarded, f"routes missing require_same_user: {unguarded}"


def test_require_same_user_is_attached_at_include_level():
    """The dependency must not rely on each handler remembering to add it."""
    import inspect

    src = inspect.getsource(nova_app)
    for name in ("chat", "facts", "reasoning", "subjects", "proposals"):
        assert f"include_router({name}.router, dependencies=_owned)" in src
    assert "include_router(health.router)" in src


def test_health_stays_public(authed):
    assert authed.get("/health").status_code == 200


def test_chat_and_reasoning_run_are_rate_limited(authed, monkeypatch):
    monkeypatch.setattr(auth, "rate_limiter", SlidingWindowRateLimiter({"nova": (1, 60.0)}))
    h = {"Authorization": "Bearer tok"}
    for path, body in (
        ("/chat/user-a", {"question": "hi"}),
        ("/reasoning/user-a/run", {"trigger_type": "full_pass"}),
    ):
        auth.rate_limiter.clear()
        authed.post(path, json=body, headers=h)  # consumes the only slot (result irrelevant)
        resp = authed.post(path, json=body, headers=h)
        assert resp.status_code == 429, path
        assert "Retry-After" in resp.headers


H = {"Authorization": "Bearer tok"}


def test_missing_token_401(authed):
    resp = authed.get("/facts/user-a")
    assert resp.status_code == 401
    assert resp.headers["WWW-Authenticate"] == "Bearer"


def test_other_users_path_403(authed):
    assert authed.get("/facts/user-b", headers=H).status_code == 403
    assert authed.get("/proposals/user-b/pending", headers=H).status_code == 403


def test_own_path_200(authed, monkeypatch):
    import nova.api.routers.proposals as proposals_router

    monkeypatch.setattr(proposals_router, "get_pending_proposals", lambda *a, **k: [])
    resp = authed.get("/proposals/user-a/pending", headers=H)
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"proposals": []}


def test_unhandled_error_is_generic_with_request_id(monkeypatch):
    import nova.api.routers.facts as facts_router

    def boom(*a, **k):
        raise RuntimeError("secret-internal-detail")

    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id="user-a"))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (MagicMock(), MagicMock(), None)
    monkeypatch.setattr(facts_router, "get_session", boom)
    try:
        resp = TestClient(nova_app.app, raise_server_exceptions=False).get("/facts/user-a", headers=H)
    finally:
        nova_app.app.dependency_overrides.clear()
    assert resp.status_code == 500
    assert "secret-internal-detail" not in resp.text
    assert resp.json()["request_id"] == resp.headers["X-Request-ID"]
