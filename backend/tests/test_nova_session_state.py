"""Snapshot refresh, per-user session creation, history trimming and idle cleanup."""

import json
import logging
import threading
from datetime import datetime, timezone
from types import SimpleNamespace

import pytest

from nova.api import sessions
from nova.schemas.chat import ChatTurn
from nova.schemas.facts_snapshot import FactsSnapshot
from nova.services import chat_service, facts_state
from nova.services.chat_service import HISTORY_TOKEN_BUDGET, ask_nova, trim_history
from nova.services.facts_state import FactsState

WAIT = 5  # seconds; only reached if something is wrongly blocked


def snapshot(name="Asha"):
    lists = (
        "user_subjects user_subject_exams capacity_today staleness_tracker standing_flags situation_flags "
        "nova_history career_units question_results user_topic_weights study_plans topics"
    )
    return FactsSnapshot(
        snapshot_taken_at=datetime.now(timezone.utc),
        full_name=name,
        academic_year=2,
        branch="CSE",
        current_semester=4,
        dual_branch=None,
        study_capacity=None,
        **{field: [] for field in lists.split()},
    )


class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


class Fetcher:
    """Stands in for facts_service.get_facts_snapshot."""

    def __init__(self):
        self.calls = []
        self.name = "Asha"
        self.error = None
        self.gates = {}  # user_id -> (entered, release)

    def block(self, user_id):
        self.gates[user_id] = gate = (threading.Event(), threading.Event())
        return gate

    def __call__(self, _supabase, user_id):
        self.calls.append(user_id)
        name, error = self.name, self.error
        gate = self.gates.pop(user_id, None)
        if gate:
            gate[0].set()
            assert gate[1].wait(WAIT)
        if error:
            raise error
        return snapshot(name)


@pytest.fixture
def fetch(monkeypatch):
    fetcher = Fetcher()
    monkeypatch.setattr(facts_state.fs, "get_facts_snapshot", fetcher)
    sessions._STORE.clear()
    yield fetcher
    sessions._STORE.clear()


def in_thread(fn):
    result = {}

    def run():
        try:
            result["value"] = fn()
        except Exception as e:
            result["error"] = e

    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return thread, result


def test_no_refetch_before_60_seconds_then_refetch_after(fetch):
    clock = Clock()
    state = FactsState(None, "u", clock=clock)
    state.get()

    fetch.name = "Ravi"
    clock.now += 60
    assert state.get()[1] == {}
    assert len(fetch.calls) == 1

    clock.now += 1
    fresh, patch = state.get()
    assert len(fetch.calls) == 2
    assert fresh.full_name == "Ravi"
    assert patch == {"full_name": "Ravi"}


def test_failed_refetch_keeps_old_snapshot_logs_and_retries(fetch, caplog):
    clock = Clock()
    state = FactsState(None, "u", clock=clock)
    old, _ = state.get()

    clock.now += 61
    fetch.error = RuntimeError("db down")
    with caplog.at_level(logging.ERROR):
        assert state.get() == (old, {})
    assert "Facts refetch failed" in caplog.text

    fetch.error, fetch.name = None, "Ravi"
    assert state.get()[0].full_name == "Ravi"


def test_first_fetch_failure_raises(fetch):
    fetch.error = RuntimeError("db down")
    with pytest.raises(RuntimeError):
        FactsState(None, "u").get()


def test_dirty_table_survives_failed_partial_fetch_and_rollback(fetch, monkeypatch):
    calls = []

    def partial(_supabase, _user_id, dirty, _fields):
        calls.append(set(dirty))
        if len(calls) == 1:
            raise RuntimeError("db down")
        return {"branch": "ECE"}

    monkeypatch.setattr(facts_state.fs, "fetch_partial", partial)
    state = FactsState(None, "u", clock=Clock())
    state.get()
    state.mark_dirty("users")

    assert state.get()[1] == {}
    assert state.get()[1] == {"branch": "ECE"}
    state.rollback()
    state.get()
    state.commit()
    assert state.get()[1] == {}
    assert calls == [{"users"}] * 3


def test_slow_older_refetch_does_not_overwrite_a_newer_one(fetch):
    clock = Clock()
    state = FactsState(None, "u", clock=clock)
    state.get()
    clock.now += 61

    entered, release = fetch.block("u")
    fetch.name = "older"
    thread, result = in_thread(state.get)
    assert entered.wait(WAIT)

    state.mark_dirty("users")  # must not block while a fetch is in flight
    fetch.name = "newer"
    assert state.get()[0].full_name == "newer"

    release.set()
    thread.join(WAIT)
    assert result["value"][0].full_name == "newer"


def test_slow_first_fetch_does_not_block_another_user(fetch):
    entered, release = fetch.block("slow")
    slow, _ = in_thread(lambda: sessions.get_or_create_session("slow", None))
    assert entered.wait(WAIT)

    fast, result = in_thread(lambda: sessions.get_or_create_session("fast", None))
    fast.join(WAIT)
    assert "value" in result
    assert slow.is_alive()

    release.set()
    slow.join(WAIT)


@pytest.mark.parametrize("error", [None, RuntimeError("db down")])
def test_simultaneous_first_requests_share_one_fetch(fetch, monkeypatch, error):
    waiting = threading.Event()

    class WatchedFuture(sessions.Future):
        def result(self, timeout=None):
            waiting.set()
            return super().result(timeout)

    monkeypatch.setattr(sessions, "Future", WatchedFuture)
    fetch.error = error
    entered, release = fetch.block("u")
    first, a = in_thread(lambda: sessions.get_or_create_session("u", None))
    assert entered.wait(WAIT)
    second, b = in_thread(lambda: sessions.get_or_create_session("u", None))
    assert waiting.wait(WAIT)
    release.set()
    first.join(WAIT)
    second.join(WAIT)

    assert fetch.calls == ["u"]
    if error is None:
        assert a["value"] is b["value"]
    else:
        assert a["error"] is error and b["error"] is error
        fetch.error = None
        assert sessions.get_or_create_session("u", None)  # a failure is not cached


def test_sessions_idle_for_two_hours_are_removed(fetch):
    clock = Clock()
    sessions.get_or_create_session("idle", None, clock=clock)
    active = sessions.get_or_create_session("active", None, clock=clock)

    clock.now += 7199
    assert sessions.get_or_create_session("active", None, clock=clock) is active
    assert set(sessions._STORE) == {"idle", "active"}

    clock.now += 1
    sessions.get_or_create_session("active", None, clock=clock)
    assert set(sessions._STORE) == {"active"}


def pair(label, chars=10):
    return [
        ChatTurn(role="user", content=f"q{label}".ljust(chars, ".")),
        ChatTurn(role="assistant", content=f"a{label}".ljust(chars, ".")),
    ]


def test_trim_keeps_the_newest_whole_pairs_within_budget():
    chars = HISTORY_TOKEN_BUDGET * 4 // 5  # one pair is 2/5 of the budget
    first, second, third = pair(1, chars), pair(2, chars), pair(3, chars)
    assert trim_history([*first, *second, *third]) == [*second, *third]


def test_trim_drops_unpaired_turns_and_oversized_pairs():
    orphan = ChatTurn(role="user", content="unanswered")
    assert trim_history([orphan, *pair(1), orphan]) == pair(1)
    assert trim_history([*pair(1), *pair(2, HISTORY_TOKEN_BUDGET * 4)]) == []


def test_ask_nova_trims_history_but_keeps_question_and_facts(monkeypatch):
    sent = {}

    def create(**kwargs):
        sent["messages"] = kwargs["messages"]
        message = SimpleNamespace(content=json.dumps({"message": "ok"}))
        return SimpleNamespace(choices=[SimpleNamespace(message=message)])

    monkeypatch.setattr(chat_service, "HISTORY_TOKEN_BUDGET", 10)
    groq = SimpleNamespace(chat=SimpleNamespace(completions=SimpleNamespace(create=create)))
    question = "now " * 100
    recent = [
        ChatTurn(role="user", content="roll no: 24A71A0501"),
        ChatTurn(role="assistant", content="noted"),
    ]
    ask_nova(groq, {"branch": "CSE"}, question, [*pair("old", 200), *recent], groq_backup=groq)

    _system, facts, *history, last = sent["messages"]
    assert "CSE" in facts["content"]
    assert last["content"] == question
    assert [m["role"] for m in history] == ["user", "assistant"]
    assert "REDACTED" in history[0]["content"]


def test_stored_history_is_capped():
    session = sessions.UserSession(facts_state=None)
    for i in range(200):
        session.remember_turn(f"question {i} " * 20, "answer " * 20)
    assert len(session.history) % 2 == 0
    assert sum(len(t.content) for t in session.history) // 4 <= HISTORY_TOKEN_BUDGET
    assert session.history[-2].content.startswith("question 199 ")
