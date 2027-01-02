"""Nova chat latency: step timing logs, no SDK sleep on a Groq 429, the parallel facts read, and
starter suggestions that do not compete with the first chat message.

No network, no keys: Groq is the real SDK over an httpx MockTransport or a fake, Supabase is the
in-memory fake from test_nova_activity_context.
"""

from __future__ import annotations

import json
import logging
import threading
import time
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock

import httpx
import pytest
from fastapi import Depends, FastAPI
from fastapi.testclient import TestClient
from groq import Groq, RateLimitError

import nova.api.main as nova_app
import nova.api.routers.reasoning as reasoning_router
import nova.services.clients as nova_clients
import shared.auth as auth
from nova.api import sessions
from nova.api import deps
from nova.api.deps import get_supabase, get_supabase_and_groq
from nova.services import chat_service, chat_traffic, facts_state
from nova.services import facts_service as fs
from nova.services import suggestions_cache
from shared import request_timing
from shared.request_timing import RequestTimingMiddleware, RequestTimings
from tests.nova_fake_db import FakeDB
from tests.test_nova_activity_context import ME, OTHER, TODAY, _config, _FakeSupabase, _Query, _task, _week
from tests.test_nova_chat_history import NO_SHADOW, snapshot
from tests.test_nova_semester_facts import _tables as _semester_tables

USER = "user-a"
H = {"Authorization": "Bearer tok"}
QUESTION = "what is my schedule today SECRET-QUESTION"
REPLY = {"type": "chat", "message": "SECRET-REPLY", "data": None, "suggestions": ["Quiz me"]}


@pytest.fixture
def timings() -> Iterator[RequestTimings]:
    """A request's timings, as RequestTimingMiddleware would set them."""
    t = RequestTimings()
    token = request_timing._CURRENT.set(t)
    yield t
    request_timing._CURRENT.reset(token)


# --------------------------------------------------------------------------- Groq: no SDK sleep


def _completion(content: str) -> dict[str, Any]:
    return {
        "id": "c1",
        "object": "chat.completion",
        "created": 0,
        "model": chat_service.GROQ_MODEL,
        "choices": [{"index": 0, "message": {"role": "assistant", "content": content}, "finish_reason": "stop"}],
    }


class MockGroqServer:
    """Real Groq SDK client over a mock transport; ``replies`` is what each call gets, in turn."""

    def __init__(self, *replies: Any) -> None:
        self.replies = list(replies)
        self.calls = 0
        self.client = Groq(
            api_key="test-key-not-real",
            base_url="http://groq.invalid",
            http_client=httpx.Client(transport=httpx.MockTransport(self._handle)),
        )

    def _handle(self, request: httpx.Request) -> httpx.Response:
        self.calls += 1
        reply = self.replies.pop(0) if self.replies else self.replies_default()
        if isinstance(reply, Exception):
            raise reply
        return reply

    @staticmethod
    def replies_default() -> httpx.Response:
        return httpx.Response(200, json=_completion(json.dumps(REPLY)))


def _limited(retry_after: str = "30") -> httpx.Response:
    return httpx.Response(
        429,
        headers={"retry-after": retry_after},
        json={"error": {"message": "limit"}},
        request=httpx.Request("POST", "http://groq.invalid/openai/v1/chat/completions"),
    )


def _ok(content: dict | None = None) -> httpx.Response:
    return httpx.Response(200, json=_completion(json.dumps(content or REPLY)))


def test_chat_client_has_no_retries_and_a_timeout():
    groq = Groq(api_key="test-key-not-real")
    client = chat_service._chat_client(groq)
    assert client.max_retries == 0
    assert client.timeout == chat_service.CHAT_TIMEOUT
    assert groq.max_retries == 2  # the shared client keeps its defaults for the other routes


def test_primary_429_switches_to_backup_at_once(timings):
    primary, backup = MockGroqServer(_limited("30")), MockGroqServer(_ok())
    start = time.monotonic()
    parsed = chat_service.ask_nova(primary.client, {"branch": "CSE"}, "hi", [], groq_backup=backup.client)
    assert time.monotonic() - start < 5  # the SDK would have slept 30 s, twice
    assert parsed.response.message == "SECRET-REPLY"
    assert (primary.calls, backup.calls) == (1, 1)
    assert timings.events() == ["primary_rate_limited", "primary_retry_after_30s", "fallback_backup"]
    assert [name for name, _ in timings.steps()] == ["model_primary", "model_backup"]


def test_429_without_backup_is_raised_after_one_call(timings):
    primary = MockGroqServer(_limited("30"))
    start = time.monotonic()
    with pytest.raises(RateLimitError):
        chat_service.ask_nova(primary.client, {}, "hi", [])
    assert time.monotonic() - start < 5
    assert primary.calls == 1
    assert chat_service.is_rate_limit_error(RateLimitError("x", response=_limited(), body=None))


def test_timeout_moves_to_backup(timings):
    primary = MockGroqServer(httpx.ReadTimeout("slow"))
    backup = MockGroqServer(_ok())
    parsed = chat_service.ask_nova(primary.client, {}, "hi", [], groq_backup=backup.client)
    assert parsed.response.message == "SECRET-REPLY"
    assert primary.calls == 1
    assert "primary_timeout" in timings.events()


def test_backup_first_tries_the_backup_key_first(timings):
    primary, backup = MockGroqServer(_ok()), MockGroqServer(_ok())
    chat_service.ask_nova(primary.client, {}, "hi", [], groq_backup=backup.client, backup_first=True)
    assert (primary.calls, backup.calls) == (0, 1)
    assert timings.events() == ["backup_first"]


def test_backup_first_falls_back_to_primary(timings):
    primary, backup = MockGroqServer(_ok()), MockGroqServer(_limited("5"))
    chat_service.ask_nova(primary.client, {}, "hi", [], groq_backup=backup.client, backup_first=True)
    assert (primary.calls, backup.calls) == (1, 1)
    assert "fallback_primary" in timings.events()


def test_backup_first_without_backup_uses_primary():
    primary = MockGroqServer(_ok())
    chat_service.ask_nova(primary.client, {}, "hi", [], groq_backup=None, backup_first=True)
    assert primary.calls == 1


def test_suggestions_429_switches_to_backup_at_once(timings):
    primary = MockGroqServer(_limited("30"))
    backup = MockGroqServer(_ok({"suggestions": ["Quiz me on DBMS"]}))
    start = time.monotonic()
    assert chat_service.generate_model_suggestions(primary.client, {}, backup.client) == ["Quiz me on DBMS"]
    assert time.monotonic() - start < 5
    assert (primary.calls, backup.calls) == (1, 1)
    assert "primary_rate_limited" in timings.events()


# --------------------------------------------------------------------------- timing middleware


def _timing_app() -> FastAPI:
    app = FastAPI()
    app.add_middleware(RequestTimingMiddleware)

    def checked() -> None:  # sync, so it runs on a worker thread like get_current_user_id
        with request_timing.step("auth"):
            pass

    @app.get("/timed", dependencies=[Depends(checked)])
    def timed() -> dict:
        request_timing.set_route("timed")
        with request_timing.step("work"):
            pass
        request_timing.event("something")
        return {}

    @app.get("/quiet", dependencies=[Depends(checked)])
    def quiet() -> dict:
        return {}

    return app


def _timing_lines(caplog) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == "nova.timing"]


def test_middleware_logs_one_line_with_steps_from_dependencies_and_endpoint(caplog):
    caplog.set_level(logging.INFO, logger="nova.timing")
    client = TestClient(_timing_app())
    assert client.get("/timed").status_code == 200
    client.get("/quiet")
    lines = _timing_lines(caplog)
    assert len(lines) == 1
    line = lines[0]
    assert line.startswith("request timings route=timed status=200 total_ms=")
    assert "auth_ms=" in line and "work_ms=" in line and line.endswith("events=something")


def test_timing_calls_do_nothing_outside_a_request():
    request_timing.set_route("x")
    request_timing.event("x")
    with request_timing.step("x"):
        pass
    assert request_timing.current() is None


# --------------------------------------------------------------------------- chat route


class ChatGroq:
    def __init__(self, reply: dict | None = None):
        self.calls = 0
        self.reply = reply or REPLY
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def create(self, **_kwargs):
        self.calls += 1
        return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=json.dumps(self.reply)))])


@pytest.fixture(autouse=True)
def _clean(monkeypatch):
    import nova.services.clients as clients

    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(clients, "load_dotenv", lambda *a, **k: False)
    auth.rate_limiter.reset()
    auth.clear_auth_caches()
    nova_clients.reset_supabase_client()
    suggestions_cache.clear_all()
    chat_traffic.clear()
    sessions._STORE.clear()
    sessions._GUARDS.clear()
    yield
    nova_clients.reset_supabase_client()
    auth.rate_limiter.reset()
    suggestions_cache.clear_all()
    chat_traffic.clear()
    sessions._STORE.clear()
    sessions._GUARDS.clear()
    nova_app.app.dependency_overrides.clear()


@pytest.fixture
def world(monkeypatch):
    monkeypatch.setattr(facts_state.fs, "get_facts_snapshot", lambda *_a: snapshot())
    monkeypatch.setattr(reasoning_router, "get_shadow_clients", lambda: NO_SHADOW)
    db = FakeDB()
    primary, backup = ChatGroq(), ChatGroq()
    auth_client = MagicMock()
    auth_client.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=USER))
    monkeypatch.setattr(auth, "get_auth_client", lambda: auth_client)
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (db, primary, backup)
    nova_app.app.dependency_overrides[get_supabase] = lambda: db
    return TestClient(nova_app.app, raise_server_exceptions=False), primary, backup


def test_chat_logs_each_step_and_no_content(world, caplog):
    caplog.set_level(logging.INFO, logger="nova.timing")
    client, primary, _backup = world
    r = client.post(f"/chat/{USER}", json={"question": QUESTION}, headers=H)
    assert r.status_code == 200 and r.json()["message"] == "SECRET-REPLY"
    lines = _timing_lines(caplog)
    assert len(lines) == 1
    line = lines[0]
    assert "route=chat status=200" in line
    for step in ("auth", "session", "facts", "model_primary", "history_save"):
        assert f" {step}_ms=" in line, step
    for secret in ("SECRET", "schedule", USER, "tok", "Asha"):
        assert secret not in line
    assert primary.calls == 1


def test_rate_limited_chat_is_logged_with_its_status(world, caplog):
    caplog.set_level(logging.INFO, logger="nova.timing")
    client, primary, backup = world

    def limited(**_kwargs):
        raise RateLimitError("limit", response=_limited("7"), body=None)

    primary.chat.completions.create = limited
    backup.chat.completions.create = limited
    r = client.post(f"/chat/{USER}", json={"question": QUESTION}, headers=H)
    assert r.status_code == 429
    line = _timing_lines(caplog)[0]
    assert "route=chat status=429" in line
    assert "events=primary_rate_limited,primary_retry_after_7s,fallback_backup,backup_rate_limited" in line


# --------------------------------------------------------------------------- suggestions vs chat


def test_suggestions_make_no_model_call_while_a_chat_runs(world):
    client, primary, backup = world
    with chat_traffic.chat_running(USER):
        r = client.get(f"/chat/{USER}/suggestions", headers=H)
    assert r.json()["suggestions"] == chat_service.FALLBACK_SUGGESTIONS
    assert primary.calls == backup.calls == 0
    assert suggestions_cache.get(USER, snapshot().model_dump(mode="json")) is None  # never cached


def test_suggestions_call_the_model_when_no_chat_runs(world):
    client, primary, _backup = world
    primary.reply = {"suggestions": ["Quiz me on DBMS"]}
    assert client.get(f"/chat/{USER}/suggestions", headers=H).json()["suggestions"] == ["Quiz me on DBMS"]
    assert primary.calls == 1
    assert chat_traffic._SUGGESTIONS == {}


def test_chat_starts_on_the_backup_key_while_suggestions_run(world):
    client, primary, backup = world
    with chat_traffic.suggestions_running(USER):
        r = client.post(f"/chat/{USER}", json={"question": QUESTION}, headers=H)
    assert r.status_code == 200
    assert (primary.calls, backup.calls) == (0, 1)


def test_chat_uses_the_primary_key_otherwise_and_leaves_no_marker(world):
    client, primary, backup = world
    client.post(f"/chat/{USER}", json={"question": QUESTION}, headers=H)
    assert (primary.calls, backup.calls) == (1, 0)
    assert chat_traffic._CHATS == {}


def test_another_students_suggestions_do_not_change_the_key(world):
    client, primary, backup = world
    with chat_traffic.suggestions_running("someone-else"):
        client.post(f"/chat/{USER}", json={"question": QUESTION}, headers=H)
    assert (primary.calls, backup.calls) == (1, 0)


def test_suggestions_and_chat_at_once(world):
    """The suggestions model call is still running when the chat arrives: chat goes to the backup."""
    client, primary, backup = world
    entered, release = threading.Event(), threading.Event()

    def slow_suggestions(**_kwargs):
        primary.calls += 1
        entered.set()
        assert release.wait(5)
        content = json.dumps({"suggestions": ["Quiz me on DBMS"]})
        return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=content))])

    primary.chat.completions.create = slow_suggestions
    result: dict[str, Any] = {}
    t = threading.Thread(target=lambda: result.update(r=client.get(f"/chat/{USER}/suggestions", headers=H)))
    t.start()
    try:
        assert entered.wait(5)
        r = client.post(f"/chat/{USER}", json={"question": QUESTION}, headers=H)
        assert r.status_code == 200
        assert backup.calls == 1
    finally:
        release.set()
        t.join(5)
    assert result["r"].json()["suggestions"] == ["Quiz me on DBMS"]
    assert primary.calls == 1


# --------------------------------------------------------------------------- parallel facts read


def _rich_tables() -> dict[str, list[dict[str, Any]]]:
    """A student with something in every table the snapshot reads, plus another student's rows."""
    tables = _semester_tables()
    utc_today = datetime.now(timezone.utc).date().isoformat()
    tables.update({
        "users": [{"id": ME, "academic_year": 2, "current_semester": 2, "full_name": "A", "branch": "CS",
                   "dual_branch": None, "study_capacity": 3}],
        "topics": [
            {"id": "t-os-1", "subject_id": "s-us-os", "custom_subject_id": None, "name": "Paging"},
            {"id": "t-os-2", "subject_id": "s-us-os", "custom_subject_id": None, "name": "Deadlocks"},
            {"id": "t-extra", "subject_id": "s-elsewhere", "custom_subject_id": None, "name": "Graphs"},
            {"id": "t-weight", "subject_id": "s-elsewhere", "custom_subject_id": None, "name": "Heaps"},
        ],
        "test_attempts": [{"id": "a1", "user_id": ME}, {"id": "a-other", "user_id": OTHER}],
        "question_results": [
            {"id": "q1", "attempt_id": "a1", "topic_id": "t-extra", "created_at": "2026-12-01"},
            {"id": "q2", "attempt_id": "a-other", "topic_id": "t-os-1", "created_at": "2026-12-02"},
        ],
        "staleness_tracker": [{"user_id": ME, "topic_id": "t-os-2", "days": 4}],
        "user_topic_weights": [{"user_id": ME, "topic_id": "t-weight", "weight": 2}],
        "standing_flags": [
            {"id": "sf1", "user_id": ME, "text": "buffer", "confirmed_at": "2026-12-01", "superseded_at": None},
            {"id": "sf2", "user_id": ME, "text": "old", "confirmed_at": "2026-11-01", "superseded_at": "2026-12-01"},
        ],
        "situation_flags": [{"id": "x1", "user_id": ME, "text": "sick", "confirmed_at": "2026-12-20",
                             "superseded_at": None}],
        "nova_history": [{"id": "h1", "user_id": ME, "text": "cram", "confirmed_at": None, "superseded_at": None}],
        "career_units": [{"id": "c1", "user_id": ME, "name": "ML", "confirmed_at": "2026-12-01", "paused_at": None}],
        "study_plans": [{"id": "p1", "user_id": ME, "is_active": True}, {"id": "p2", "user_id": ME, "is_active": False}],
        "nova_capacity_log": [{"user_id": ME, "logged_for_date": utc_today, "minutes": 90}],
        "tasks": [_task(TODAY, "Revise joins"), _task(TODAY + timedelta(days=2), "Paging drill")],
        "activity_log": [{"user_id": ME, "completed_on": TODAY.isoformat(), "duration_seconds": 1500}],
        "nova_config": [_config("capacity_hour_mapping", _week(120)), _config("week_start_day", 1, user_id=None)],
        "student_knowledge": [{"user_id": ME, "track": "os", "level": "learning"}],
    })
    return tables


def _sequential_reference(fake: _FakeSupabase) -> dict[str, Any]:
    """Every field read one by one, with fetch_partial (which this change leaves sequential)."""
    every_table = set(facts_state._TABLE_TO_FIELDS)
    return fs.fetch_partial(fake, ME, every_table, facts_state._TABLE_TO_FIELDS)


def test_parallel_snapshot_matches_the_sequential_reads(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    snap = fs.get_facts_snapshot(_FakeSupabase(_rich_tables()), ME).model_dump()
    reference = _sequential_reference(_FakeSupabase(_rich_tables()))
    assert set(reference) == set(snap) - {"snapshot_taken_at"}
    for field_name, value in reference.items():
        assert snap[field_name] == value, field_name
    # The data really reached every part of the snapshot.
    assert {t["id"] for t in snap["topics"]} == {"t-os-1", "t-os-2", "t-extra", "t-weight"}
    assert [q["id"] for q in snap["question_results"]] == ["q1"]
    assert snap["open_tasks"] and snap["activity"] and snap["knowledge_levels"] and snap["capacity_today"]
    assert snap["semester"]["label"] == "2026-S1" and snap["user_subject_exams"]


def test_parallel_snapshot_reads_the_same_queries(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    fake = _FakeSupabase(_rich_tables())
    fs.get_facts_snapshot(fake, ME)
    names = sorted(name for name, _ in fake.queries)
    assert names == sorted([
        "users", "student_semesters", "user_subjects", "test_attempts", "question_results", "staleness_tracker",
        "user_topic_weights", "topics", "topics", "user_subject_exams", "nova_capacity_log", "standing_flags",
        "situation_flags", "nova_history", "career_units", "study_plans", "nova_config", "tasks", "activity_log",
        "tasks", "student_knowledge",
        # Holidays, for the streak (activity facts).
        "student_holidays",
        # The level check: the student's language and results; nothing more without either.
        "student_coding_language", "student_problem_results",
        # The placement forecast, exactly as GET /forecast reads it.
        "users", "nova_config", "study_topics", "tasks", "activity_log",
    ])


@pytest.mark.parametrize("table", ["student_semesters", "user_subjects", "topics"])
def test_a_required_read_that_fails_is_raised(monkeypatch, table):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    with pytest.raises(RuntimeError, match=f"^{table} is down$"):
        fs.get_facts_snapshot(_FakeSupabase(_rich_tables(), fail={table}), ME)


@pytest.mark.parametrize(
    ("failing", "raised"),
    [
        ({"student_semesters", "topics"}, "student_semesters"),
        ({"user_subjects", "topics"}, "user_subjects"),
        ({"student_semesters", "user_subjects"}, "student_semesters"),
    ],
)
def test_the_first_failure_in_the_old_order_is_raised(monkeypatch, failing, raised):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    with pytest.raises(RuntimeError, match=f"^{raised} is down$"):
        fs.get_facts_snapshot(_FakeSupabase(_rich_tables(), fail=failing), ME)


def test_optional_reads_still_fail_to_empty(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    optional = {"users", "test_attempts", "staleness_tracker", "user_topic_weights", "user_subject_exams",
                "nova_capacity_log", "standing_flags", "situation_flags", "nova_history", "career_units",
                "study_plans", "nova_config", "tasks", "activity_log", "student_knowledge"}
    snap = fs.get_facts_snapshot(_FakeSupabase(_rich_tables(), fail=optional), ME)
    assert snap.full_name is None and snap.standing_flags == [] and snap.open_tasks == []
    assert snap.activity == {} and snap.knowledge_levels == {} and snap.user_subject_exams == []
    assert [s["id"] for s in snap.user_subjects] == ["us-os"]


class _SlowQuery(_Query):
    def execute(self):
        fake = self._fake
        with fake.lock:
            fake.in_flight += 1
            fake.peak = max(fake.peak, fake.in_flight)
            fake.threads.add(threading.get_ident())
        time.sleep(0.02)
        try:
            return super().execute()
        finally:
            with fake.lock:
                fake.in_flight -= 1


class _SlowFake(_FakeSupabase):
    def __init__(self, tables):
        super().__init__(tables)
        self.lock = threading.Lock()
        self.in_flight = self.peak = 0
        self.threads: set[int] = set()

    def table(self, name):
        return _SlowQuery(self, name)


def test_reads_run_at_once_on_a_bounded_pool(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    fake = _SlowFake(_rich_tables())
    fs.get_facts_snapshot(fake, ME)
    assert 1 < fake.peak <= fs.FACTS_READ_WORKERS + 1  # the pool plus the calling thread
    assert len(fake.threads) <= fs.FACTS_READ_WORKERS + 1


def test_rest_client_is_built_once_before_the_threads_share_it():
    from supabase import create_client

    client = create_client("http://127.0.0.1:9", "aaaa.bbbb.cccc")  # never contacted
    assert client._postgrest is None
    fs._share_rest_client(client)
    rest = client._postgrest
    assert rest is not None
    sessions_seen: list[Any] = []

    def build():
        sessions_seen.append(client.table("users").select("id").eq("id", ME).request.session)

    threads = [threading.Thread(target=build) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert client._postgrest is rest
    assert all(s is rest.session for s in sessions_seen)


# --------------------------------------------------------------------------- Nova's Supabase client

FAKE_URL = "http://127.0.0.1:9"  # nothing listens there; the tests below never send a request to it
FAKE_KEY = "aaaa.bbbb.cccc"


def _http2_enabled(client) -> bool:
    return client.options.httpx_client._transport._pool._http2


@pytest.fixture
def fake_env(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", FAKE_URL)
    monkeypatch.setenv("SUPABASE_KEY", FAKE_KEY)
    monkeypatch.setenv("GROQ_API_KEY", "test-key-not-real")
    monkeypatch.delenv("GROQ_API_KEY_2", raising=False)
    return monkeypatch


def test_nova_client_has_http2_off_and_is_reused(fake_env):
    supabase, _groq, _backup = deps.get_supabase_and_groq()
    http_client = supabase.options.httpx_client
    assert isinstance(http_client, httpx.Client)
    assert _http2_enabled(supabase) is False
    assert http_client.timeout == nova_clients.SUPABASE_TIMEOUT
    assert http_client.follow_redirects is True
    assert supabase.postgrest.session is http_client  # the REST reads really go through it
    assert nova_clients.is_thread_safe_supabase(supabase)
    assert fs._can_read_in_parallel(supabase)
    assert deps.get_supabase_and_groq()[0] is supabase
    assert deps.get_supabase() is supabase


def test_nova_client_is_rebuilt_only_when_url_or_key_changes(fake_env):
    first = nova_clients.get_supabase_client(FAKE_URL, FAKE_KEY)
    assert nova_clients.get_supabase_client(FAKE_URL, FAKE_KEY) is first
    other_key = nova_clients.get_supabase_client(FAKE_URL, "bbbb.cccc.dddd")
    assert other_key is not first and _http2_enabled(other_key) is False
    other_url = nova_clients.get_supabase_client("http://127.0.0.1:8", "bbbb.cccc.dddd")
    assert other_url is not other_key
    assert nova_clients.get_supabase_client("http://127.0.0.1:8", "bbbb.cccc.dddd") is other_url


def test_get_facts_snapshot_gets_the_shared_http1_client_on_every_request(fake_env, monkeypatch):
    seen: list[Any] = []

    def fake_snapshot(supabase, _user_id):
        seen.append(supabase)
        return snapshot()

    monkeypatch.setattr(facts_state.fs, "get_facts_snapshot", fake_snapshot)
    # A new session also loads the saved chat; nothing listens at FAKE_URL, so skip those reads.
    monkeypatch.setattr(sessions.chat_history_service, "load_recent_turns", lambda *_a: [])
    monkeypatch.setattr(sessions.chat_history_service, "load_last_good_plan", lambda *_a: None)
    users = {"tok-a": "user-a", "tok-b": "user-b"}
    auth_client = MagicMock()
    auth_client.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=users[t]))
    monkeypatch.setattr(auth, "get_auth_client", lambda: auth_client)
    client = TestClient(nova_app.app, raise_server_exceptions=False)
    for token, user in users.items():
        assert client.get(f"/facts/{user}", headers={"Authorization": f"Bearer {token}"}).status_code == 200
    assert len(seen) == 2
    assert seen[0] is seen[1]
    assert _http2_enabled(seen[0]) is False


def test_a_plain_supabase_client_is_read_one_call_at_a_time(monkeypatch):
    from supabase import create_client

    plain = create_client(FAKE_URL, FAKE_KEY)  # default options: HTTP/2
    assert not fs._can_read_in_parallel(plain)

    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    monkeypatch.setattr(fs, "_can_read_in_parallel", lambda _s: False)
    fake = _SlowFake(_rich_tables())
    snap = fs.get_facts_snapshot(fake, ME).model_dump()
    assert fake.peak == 1 and fake.threads == {threading.get_ident()}
    reference = _sequential_reference(_FakeSupabase(_rich_tables()))
    assert all(snap[k] == v for k, v in reference.items())


class _EmptyPostgrest(BaseHTTPRequestHandler):
    """Answers every PostgREST read with no rows, over HTTP/1.1, and counts concurrent requests."""

    protocol_version = "HTTP/1.1"
    lock = threading.Lock()
    in_flight = 0
    peak = 0
    requests = 0

    def do_GET(self):
        cls = type(self)
        with cls.lock:
            cls.in_flight += 1
            cls.requests += 1
            cls.peak = max(cls.peak, cls.in_flight)
        time.sleep(0.005)
        body = b"[]"
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        with cls.lock:
            cls.in_flight -= 1

    def log_message(self, *_args):
        pass


def test_shared_client_loads_facts_over_http1_from_many_threads(monkeypatch):
    """The real client, the real pool and a local HTTP/1.1 server: every load succeeds."""
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    server = ThreadingHTTPServer(("127.0.0.1", 0), _EmptyPostgrest)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        url = f"http://127.0.0.1:{server.server_address[1]}"
        client = nova_clients.get_supabase_client(url, FAKE_KEY)
        for _ in range(30):
            snap = fs.get_facts_snapshot(client, ME)
            assert snap.user_subjects == [] and snap.semester is None
        assert _EmptyPostgrest.requests >= 30 * 15
        assert _EmptyPostgrest.peak > 1  # the reads really overlapped
    finally:
        server.shutdown()
        server.server_close()
