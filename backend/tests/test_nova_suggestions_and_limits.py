"""Fewer Groq calls: the starter-suggestion cache (expiry, clearing, never the fallback), the
friendly limit reply, and compressed snapshots that keep subject names. No real Groq calls."""

from __future__ import annotations

import json
from datetime import datetime, timezone
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

import nova.api.main as nova_app
import nova.api.routers.reasoning as reasoning_router
import shared.auth as auth
from nova.api import sessions
from nova.api.deps import get_supabase, get_supabase_and_groq
from nova.schemas.facts_snapshot import FactsSnapshot
from nova.services import chat_service, facts_state, reasoning_service
from nova.services import suggestions_cache as cache
from tests.nova_fake_db import FakeDB
from tests.test_nova_chat_history import NO_SHADOW, snapshot
from tests.test_nova_knowledge_proposals import _confirm_rpc, level_fact, stage

USER = "user-a"
H = {"Authorization": "Bearer tok"}


class RateLimitError(Exception):
    """Same class name and status as groq.RateLimitError."""

    status_code = 429


class CountingGroq:
    def __init__(self, suggestions=("Quiz me on DBMS",), error: Exception | None = None):
        self.calls = 0
        self.suggestions = list(suggestions)
        self.error = error
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def create(self, **_kwargs):
        self.calls += 1
        if self.error is not None:
            raise self.error
        content = json.dumps({"suggestions": self.suggestions})
        return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=content))])


class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


@pytest.fixture(autouse=True)
def _clean():
    cache.clear_all()
    sessions._STORE.clear()
    sessions._GUARDS.clear()
    yield
    cache.clear_all()
    sessions._STORE.clear()
    sessions._GUARDS.clear()


@pytest.fixture(autouse=True)
def _never_read_env(monkeypatch):
    """Route tests must not load backend/.env (the rate limiter and shadow clients would)."""
    import nova.services.clients as clients

    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(clients, "load_dotenv", lambda *a, **k: False)
    auth.rate_limiter.reset()
    yield
    auth.rate_limiter.reset()


SNAP = {"user_subjects": [{"id": "us1", "subjects": {"name": "DBMS"}}], "user_subject_exams": [],
        "knowledge_levels": {}}
A = chat_service.Starter(["a"], opening="Hi, I'm Nova.")


# --------------------------------------------------------------------------- cache unit


def test_cache_hits_until_six_hours_then_expires():
    clock = Clock()
    cache.put(USER, SNAP, A, clock=clock)
    clock.now += cache.SUGGESTIONS_TTL_SECONDS - 1
    assert cache.get(USER, SNAP, clock=clock) == A
    clock.now += 1
    assert cache.get(USER, SNAP, clock=clock) is None


@pytest.mark.parametrize(
    "changed",
    [
        {**SNAP, "user_subjects": [*SNAP["user_subjects"], {"id": "us2", "subjects": {"name": "OS"}}]},
        {**SNAP, "user_subjects": [{"id": "us1", "subjects": {"name": "Databases"}}]},
        {**SNAP, "user_subject_exams": [{"id": "e1", "user_subject_id": "us1", "exam_type": "midsem",
                                         "exam_date": "2026-12-30"}]},
        {**SNAP, "knowledge_levels": {"os": "learning"}},
        {**SNAP, "missing": ["goal"]},
        {**SNAP, "placement": {"outlook": "behind", "provisional": None, "gate": None, "next": None}},
    ],
)
def test_cache_clears_when_subjects_exams_or_levels_change(changed):
    cache.put(USER, SNAP, A)
    assert cache.get(USER, changed) is None
    assert cache.get(USER, SNAP) is None  # the stale entry is gone


def test_unrelated_changes_keep_the_cache_and_students_do_not_share():
    cache.put(USER, SNAP, A)
    assert cache.get(USER, {**SNAP, "open_tasks": [{"title": "x"}]}) == A
    assert cache.get("user-b", SNAP) is None


def test_empty_suggestions_are_never_stored():
    cache.put(USER, SNAP, chat_service.Starter([]))
    assert cache.get(USER, SNAP) is None


# --------------------------------------------------------------------------- routes


@pytest.fixture
def world(monkeypatch):
    monkeypatch.setattr(facts_state.fs, "get_facts_snapshot", lambda *_a: snapshot())
    # The real get_shadow_clients reads backend/.env; tests never do.
    monkeypatch.setattr(reasoning_router, "get_shadow_clients", lambda: NO_SHADOW)
    db = FakeDB()
    db.rpcs["nova_confirm_knowledge_level"] = _confirm_rpc
    groq = CountingGroq()
    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=USER))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (db, groq, None)
    nova_app.app.dependency_overrides[get_supabase] = lambda: db
    yield TestClient(nova_app.app, raise_server_exceptions=False), db, groq
    nova_app.app.dependency_overrides.clear()


def test_suggestions_call_the_model_once_per_student(world):
    c, _db, groq = world
    for _ in range(3):
        assert c.get(f"/chat/{USER}/suggestions", headers=H).json()["suggestions"] == ["Quiz me on DBMS"]
    assert groq.calls == 1


def test_fallback_suggestions_are_never_cached(world):
    c, _db, groq = world
    groq.error = RuntimeError("down")
    first = c.get(f"/chat/{USER}/suggestions", headers=H).json()["suggestions"]
    assert first == chat_service.FALLBACK_SUGGESTIONS
    groq.error = None
    assert c.get(f"/chat/{USER}/suggestions", headers=H).json()["suggestions"] == ["Quiz me on DBMS"]
    assert groq.calls == 2


def test_confirming_a_knowledge_level_clears_the_cache(world):
    c, db, groq = world
    c.get(f"/chat/{USER}/suggestions", headers=H)
    [s] = stage(db, [level_fact()])
    assert c.post(f"/proposals/{USER}/{s.id}/confirm", headers=H).status_code == 200
    c.get(f"/chat/{USER}/suggestions", headers=H)
    assert groq.calls == 2


def test_fallbacks_suit_any_student():
    text = " ".join(chat_service.FALLBACK_SUGGESTIONS).lower()
    assert "quantum" not in text and "thermodynamics" not in text
    assert "quantum" not in chat_service.generate_initial_suggestions.__doc__.lower()


def test_daily_limit_gives_a_clear_429(world, caplog):
    c, db, groq = world
    groq.error = RateLimitError("Rate limit reached for model on tokens per day (TPD): my secret question")
    r = c.post(f"/chat/{USER}", json={"question": "my secret question"}, headers=H)
    assert r.status_code == 429
    assert r.json()["detail"] == chat_service.NOVA_LIMIT_MESSAGE
    assert r.headers["X-Nova-Limit"] == "model"
    assert "my secret question" not in caplog.text
    assert db.rows("nova_chat_messages") == []


def test_reasoning_reports_the_limit_and_saves_nothing(world, monkeypatch):
    c, db, groq = world
    groq.error = RateLimitError("limit")
    body = c.post(f"/reasoning/{USER}/run", json={"question": "plan"}, headers=H).json()
    assert body["stale"] is True and body["rate_limited"] is True
    assert body["note"] == chat_service.NOVA_LIMIT_MESSAGE
    assert db.rows("nova_chat_messages") == []


def test_other_reasoning_failures_are_not_called_a_limit():
    groq = CountingGroq(error=RuntimeError("down"))
    result = reasoning_service.run_reasoning_pass(groq, _facts(), None)
    assert result.stale and not result.rate_limited
    assert result.note == "Couldn't generate today's plan and no earlier plan exists yet."


# --------------------------------------------------------------------------- compression


def _facts() -> FactsSnapshot:
    base = snapshot().model_dump()
    base["user_subjects"] = [
        {"id": "us-db", "subject_id": "s1", "custom_subject_id": None, "semester": "3-1",
         "subjects": {"name": "Database Management Systems", "short_name": "DBMS"}, "custom_subjects": None},
        {"id": "us-x", "subject_id": None, "custom_subject_id": "c1", "semester": "3-1",
         "subjects": None, "custom_subjects": {"name": "Robotics Club Prep"}},
    ]
    base["snapshot_taken_at"] = datetime.now(timezone.utc)
    return FactsSnapshot(**base)


def test_tier_2_keeps_subject_names():
    subjects = reasoning_service._compress_snapshot(_facts(), 2)["user_subjects"]
    assert subjects[0]["name"] == "Database Management Systems" and subjects[0]["short_name"] == "DBMS"
    assert subjects[0]["id"] == "us-db"
    assert subjects[1]["name"] == "Robotics Club Prep"


def test_tier_3_keeps_one_short_name():
    subjects = reasoning_service._compress_snapshot(_facts(), 3)["user_subjects"]
    assert subjects == [{"id": "us-db", "semester": "3-1", "name": "DBMS"},
                        {"id": "us-x", "semester": "3-1", "name": "Robotics Club Prep"}]
