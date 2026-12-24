"""Nova chat history: saving turns and plans, loading them into a new session, listing, deleting,
and a reply that is still being generated when the student clears the chat. No real Groq or
Supabase: a fake model and the in-memory FakeDB."""

from __future__ import annotations

import json
import logging
import threading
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
from nova.schemas.chat import ChatTurn
from nova.schemas.facts_snapshot import FactsSnapshot
from nova.services import chat_history_service as hist
from nova.services import facts_state
from nova.services.chat_service import MAX_INPUT_CHARS
from nova.services.reasoning_service import ReasoningResult
from tests.nova_fake_db import FakeDB

USER, OTHER = "user-a", "user-b"
H = {"Authorization": "Bearer tok"}
PRIVATE_TEXT = "my-private-question-text"
WAIT = 5

PLAN = {
    "summary": "Exams first today",
    "items": [
        {"priority": 1, "subject": "DBMS", "task": "revise normalization", "reason": "midsem in 3 days"},
        {"priority": 2, "subject": "OS", "task": "practice scheduling", "reason": "weak area"},
    ],
}


def snapshot():
    lists = (
        "user_subjects user_subject_exams capacity_today staleness_tracker standing_flags situation_flags "
        "nova_history career_units question_results user_topic_weights study_plans topics"
    )
    return FactsSnapshot(
        snapshot_taken_at=datetime.now(timezone.utc),
        full_name="Asha",
        academic_year=2,
        branch="CSE",
        current_semester=4,
        dual_branch=None,
        study_capacity=None,
        **{f: [] for f in lists.split()},
    )


class FakeGroq:
    """Records every request; replies with ``reply`` (a dict, sent as JSON)."""

    def __init__(self, reply=None):
        self.reply = reply or {"type": "chat", "message": "Start with normalization.", "suggestions": ["Quiz me"]}
        self.requests: list[list[dict]] = []
        self.gate: tuple[threading.Event, threading.Event] | None = None
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def create(self, **kwargs):
        self.requests.append(kwargs["messages"])
        if self.gate:
            entered, release = self.gate
            entered.set()
            assert release.wait(WAIT)
        content = json.dumps(self.reply)
        return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=content))])


@pytest.fixture(autouse=True)
def _never_read_env(monkeypatch):
    """Route tests must not load backend/.env (the rate limiter and shadow clients would)."""
    import nova.services.clients as clients

    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(clients, "load_dotenv", lambda *a, **k: False)
    auth.rate_limiter.reset()
    yield
    auth.rate_limiter.reset()


NO_SHADOW = {"cerebras": None, "openrouter": None}


@pytest.fixture
def db(monkeypatch):
    monkeypatch.setattr(facts_state.fs, "get_facts_snapshot", lambda *_a: snapshot())
    # The real get_shadow_clients reads backend/.env; tests never do.
    monkeypatch.setattr(reasoning_router, "get_shadow_clients", lambda: NO_SHADOW)
    sessions._STORE.clear()
    sessions._GUARDS.clear()
    yield FakeDB()
    sessions._STORE.clear()
    sessions._GUARDS.clear()


@pytest.fixture
def groq():
    return FakeGroq()


@pytest.fixture
def client(monkeypatch, db, groq):
    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=USER))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (db, groq, None)
    nova_app.app.dependency_overrides[get_supabase] = lambda: db
    yield TestClient(nova_app.app, raise_server_exceptions=False)
    nova_app.app.dependency_overrides.clear()


def restart():
    """What a server restart (or an idle eviction) does to the in-memory state."""
    sessions._STORE.clear()


# --------------------------------------------------------------------------- model_text


def test_plan_model_text_names_each_priority():
    text = hist.build_model_text("plan", "Exams first today", PLAN)
    assert "Priority 1: DBMS - revise normalization" in text
    assert "Priority 2: OS - practice scheduling" in text


@pytest.mark.parametrize(
    "kind,data",
    [
        ("plan", {"summary": "x" * 5000, "items": [{"priority": i, "subject": "S" * 900, "task": "t" * 9000}
                                                   for i in range(200)]}),
        ("quiz", {"title": "Q" * 3000, "questions": [{"question": "q" * 5000, "options": ["a" * 900] * 4,
                                                       "correct_index": 2, "explanation": "e" * 9000}] * 50}),
        ("flashcard", {"title": "F", "cards": [{"front": "f" * 5000, "back": "b" * 9000}] * 100}),
        ("practice_problem", {"title": "P", "topic": "T" * 900, "difficulty": "Hard",
                              "problem_statement": "p" * 50000, "solution": "s" * 50000}),
    ],
)
def test_long_structured_replies_are_capped(kind, data):
    text = hist.build_model_text(kind, "m" * 50000, data)
    assert 0 < len(text) <= hist.STRUCTURED_MODEL_TEXT_MAX_CHARS


def test_quiz_model_text_keeps_the_answers():
    data = {"title": "Joins", "questions": [{"question": "Which join keeps all left rows?",
                                              "options": ["Inner", "Left", "Right", "Cross"], "correct_index": 1}]}
    assert "Q1: Which join keeps all left rows? (answer: Left)" in hist.build_model_text("quiz", "", data)


def test_chat_and_malformed_replies_are_capped_plain_text():
    assert len(hist.build_model_text("chat", "a" * 100_000, None)) <= hist.MODEL_TEXT_MAX_CHARS
    assert hist.build_model_text("plan", "fallback", "not a dict") == "fallback"
    assert "Study plan" in hist.build_model_text("plan", "", {"items": "nope", "summary": None})


# --------------------------------------------------------------------------- save / load


def test_save_writes_question_and_answer_together(db):
    assert hist.save_turn(db, USER, "t1", "hi", "hello", "plan", PLAN)
    rows = db.rows(hist.TABLE)
    assert [(r["position"], r["role"]) for r in rows] == [(0, "user"), (1, "assistant")]
    assert rows[0]["created_at"] == rows[1]["created_at"]  # one INSERT
    assert db.calls.count((hist.TABLE, "insert")) == 1
    assert "Priority 1: DBMS - revise normalization" in rows[1]["model_text"]


def test_save_failure_returns_false_and_logs_no_chat_text(db, caplog):
    db.fail[hist.TABLE] = RuntimeError(f"Failing row contains ({PRIVATE_TEXT})")
    with caplog.at_level(logging.WARNING):
        assert hist.save_turn(db, USER, "t1", PRIVATE_TEXT, PRIVATE_TEXT) is False
    assert "Saving a Nova chat turn failed (RuntimeError)" in caplog.text
    assert PRIVATE_TEXT not in caplog.text


def test_load_failure_starts_empty_with_a_warning(db, caplog):
    db.fail[hist.TABLE] = RuntimeError(PRIVATE_TEXT)
    with caplog.at_level(logging.WARNING):
        assert hist.load_recent_turns(db, USER) == []
    assert "Loading Nova chat history failed" in caplog.text and PRIVATE_TEXT not in caplog.text


def test_load_returns_only_this_students_whole_pairs_oldest_first(db):
    hist.save_turn(db, USER, "t1", "first?", "first!")
    hist.save_turn(db, OTHER, "t2", "not yours", "nope")
    hist.save_turn(db, USER, "t3", "second?", "second!")
    db.rows(hist.TABLE).append(  # an orphan answer (no question) is never sent
        {"user_id": USER, "turn_id": "t4", "position": 1, "role": "assistant", "model_text": "orphan",
         "created_at": db.tick()}
    )
    turns = hist.load_recent_turns(db, USER)
    assert [t.content for t in turns] == ["first?", "first!", "second?", "second!"]


def test_loaded_history_fits_the_token_budget_and_ask_nova_limit(db):
    for i in range(30):
        hist.save_turn(db, USER, f"t{i}", "q" * 50_000, "a" * 50_000)  # model_text is capped on save
    turns = hist.load_recent_turns(db, USER)
    assert turns and len(turns) % 2 == 0
    assert all(len(t.content) <= MAX_INPUT_CHARS for t in turns)


# --------------------------------------------------------------------------- last good plan


def test_last_good_plan_skips_weekly_planner_and_empty_rows(db):
    log = db.rows("nova_why_log")
    log.append({"user_id": USER, "entry_type": "full_pass", "plan_output": PLAN, "facts_snapshot": {},
                "created_at": db.tick()})
    log.append({"user_id": USER, "entry_type": "full_pass", "plan_output": {"items": [], "summary": "none"},
                "facts_snapshot": {}, "created_at": db.tick()})
    log.append({"user_id": USER, "entry_type": "full_pass", "plan_output": None, "created_at": db.tick()})
    log.append({"user_id": USER, "entry_type": "full_pass", "facts_snapshot": {"source": "study_planner"},
                "plan_output": {"status": "on_track", "until": "2026-12-30", "tasks": [], "options": []},
                "created_at": db.tick()})
    # A weekly-planner row that happens to carry 'items' is still refused by its extra keys.
    log.append({"user_id": USER, "entry_type": "full_pass", "facts_snapshot": {},
                "plan_output": {"status": "on_track", "items": PLAN["items"]}, "created_at": db.tick()})
    log.append({"user_id": OTHER, "entry_type": "full_pass", "plan_output": {"items": [PLAN["items"][1]]},
                "facts_snapshot": {}, "created_at": db.tick()})
    assert hist.load_last_good_plan(db, USER)["items"][0]["task"] == "revise normalization"


def test_last_good_plan_read_failure_is_none(db, caplog):
    db.fail["nova_why_log"] = RuntimeError("down")
    with caplog.at_level(logging.WARNING):
        assert hist.load_last_good_plan(db, USER) is None
    assert "Restoring the last good plan failed" in caplog.text


# --------------------------------------------------------------------------- routes


def test_history_survives_a_restart(client, db, groq):
    assert client.post(f"/chat/{USER}", json={"question": "What is BCNF?"}, headers=H).status_code == 200
    restart()
    client.post(f"/chat/{USER}", json={"question": "And 3NF?"}, headers=H)
    sent = groq.requests[-1]
    contents = [m["content"] for m in sent if m["role"] in ("user", "assistant")]
    assert contents == ["What is BCNF?", "Start with normalization.", "And 3NF?"]


def test_why_log_rows_can_be_sent_as_json(client, db, monkeypatch):
    """The Supabase client JSON-encodes rows; a snapshot dumped with datetimes made every
    nova_why_log insert fail (and so nothing to restore the last plan from)."""
    monkeypatch.setattr(reasoning_router, "run_reasoning_pass", lambda *a, **k: ReasoningResult(plan=PLAN, stale=False))
    client.post(f"/reasoning/{USER}/run", json={"trigger_type": "full_pass"}, headers=H)

    def deferred(*_a, log_deferred_pass, user_id, **_k):
        from nova.schemas.reasoning_why_log import DeferredPassEntry

        log_deferred_pass(DeferredPassEntry(user_id=user_id, attempted_at=datetime.now(timezone.utc), reason="x"))
        return ReasoningResult(plan=None, stale=True)

    monkeypatch.setattr(reasoning_router, "run_reasoning_pass", deferred)
    client.post(f"/reasoning/{USER}/run", json={"trigger_type": "full_pass"}, headers=H)
    rows = db.rows("nova_why_log")
    assert len(rows) == 2
    json.dumps(rows)  # raises on a datetime
    assert isinstance(rows[0]["facts_snapshot"]["snapshot_taken_at"], str)


def test_priority_1_reaches_the_model_after_a_plan(client, db, groq, monkeypatch):
    monkeypatch.setattr(reasoning_router, "run_reasoning_pass", lambda *a, **k: ReasoningResult(plan=PLAN, stale=False))
    r = client.post(f"/reasoning/{USER}/run", json={"trigger_type": "full_pass", "question": "plan my day"}, headers=H)
    assert r.status_code == 200, r.text
    restart()  # and it survives a restart too
    client.post(f"/chat/{USER}", json={"question": "How should I tackle Priority 1?"}, headers=H)
    history = [m["content"] for m in groq.requests[-1] if m["role"] in ("user", "assistant")]
    assert history[0] == "plan my day"
    assert "Priority 1: DBMS - revise normalization" in history[1]
    saved = db.rows(hist.TABLE)
    assert saved[1]["response_type"] == "plan" and saved[1]["data"]["items"][0]["subject"] == "DBMS"


def test_plan_without_question_saves_the_default_text(client, db, monkeypatch):
    monkeypatch.setattr(reasoning_router, "run_reasoning_pass", lambda *a, **k: ReasoningResult(plan=PLAN, stale=False))
    client.post(f"/reasoning/{USER}/run", json={}, headers=H)
    assert db.rows(hist.TABLE)[0]["content"] == hist.DEFAULT_PLAN_QUESTION


@pytest.mark.parametrize(
    "result",
    [
        ReasoningResult(plan=PLAN, stale=True, note="old"),
        ReasoningResult(plan={"items": [], "summary": "No study plan available yet."}, stale=True),
    ],
)
def test_stale_or_failed_pass_is_not_saved(client, db, monkeypatch, result):
    monkeypatch.setattr(reasoning_router, "run_reasoning_pass", lambda *a, **k: result)
    assert client.post(f"/reasoning/{USER}/run", json={"question": "plan"}, headers=H).status_code == 200
    assert db.rows(hist.TABLE) == []
    assert sessions._STORE[USER].history == []


def test_chat_reply_is_returned_when_saving_fails(client, db, caplog):
    db.fail[hist.TABLE] = RuntimeError("insert failed")
    with caplog.at_level(logging.WARNING):
        r = client.post(f"/chat/{USER}", json={"question": PRIVATE_TEXT}, headers=H)
    assert r.status_code == 200 and r.json()["message"] == "Start with normalization."
    assert PRIVATE_TEXT not in caplog.text
    assert sessions._STORE[USER].history[0].content == PRIVATE_TEXT  # still remembered for this session


def test_new_session_starts_empty_when_history_cannot_load(client, db, groq):
    db.fail[hist.TABLE] = RuntimeError("down")
    assert client.post(f"/chat/{USER}", json={"question": "hi"}, headers=H).status_code == 200
    assert [m["role"] for m in groq.requests[-1]] == ["system", "system", "user"]


def test_get_history_pages_oldest_first_and_only_own_rows(client, db):
    for i in range(30):
        hist.save_turn(db, USER, f"t{i:02}", f"q{i}", f"a{i}")
    hist.save_turn(db, OTHER, "x", "other question", "other answer")

    first = client.get(f"/chat/{USER}/history", headers=H).json()
    assert len(first["messages"]) == 50 and first["has_more"]
    assert first["messages"][0]["content"] == "q5" and first["messages"][-1]["content"] == "a29"
    assert "+" not in first["next_before"] and first["next_before"].endswith("Z")  # safe in a URL
    older = client.get(f"/chat/{USER}/history", params={"before": first["next_before"]}, headers=H).json()
    assert [m["content"] for m in older["messages"]] == [x for i in range(5) for x in (f"q{i}", f"a{i}")]
    assert older["has_more"] is False
    everything = json.dumps([first, older])
    assert "other" not in everything


def test_history_page_never_splits_a_turn(client, db):
    for i in range(3):
        hist.save_turn(db, USER, f"t{i}", f"q{i}", f"a{i}")
    page = client.get(f"/chat/{USER}/history", params={"limit": 3}, headers=H).json()
    assert [m["content"] for m in page["messages"]] == ["q2", "a2"] and page["has_more"]
    seen = [m["content"] for m in page["messages"]]
    while page["has_more"]:
        page = client.get(f"/chat/{USER}/history", params={"limit": 3, "before": page["next_before"]}, headers=H).json()
        contents = [m["content"] for m in page["messages"]]
        assert len(contents) % 2 == 0 and contents  # whole turns, and always progress
        seen = contents + seen
    assert seen == ["q0", "a0", "q1", "a1", "q2", "a2"]


def test_history_rebuilds_cards_and_proposal_states(client, db):
    for turn, data, kind in (("t1", PLAN, "plan"), ("t2", {"title": "Q", "questions": []}, "quiz")):
        hist.save_turn(db, USER, turn, "ask", "here", kind, data)
    props = db.rows("nova_unconfirmed_proposals")
    props.append({"id": "p1", "user_id": USER, "turn_id": "t1", "proposal_type": "standing_flag",
                  "proposed_summary": "Remember: buffer DBMS", "status": "confirmed", "created_at": db.tick()})
    props.append({"id": "p2", "user_id": USER, "turn_id": "t2", "proposal_type": "nova_history",
                  "proposed_summary": "Remember what's worked: cramming", "status": "pending", "created_at": db.tick()})
    props.append({"id": "p3", "user_id": OTHER, "turn_id": "t2", "proposal_type": "standing_flag",
                  "proposed_summary": "someone else's", "status": "pending", "created_at": db.tick()})
    msgs = client.get(f"/chat/{USER}/history", headers=H).json()["messages"]
    assert [m["type"] for m in msgs] == ["chat", "plan", "chat", "quiz"]
    assert msgs[1]["data"]["items"][0]["task"] == "revise normalization"
    assert [(p["id"], p["status"]) for p in msgs[1]["proposals"]] == [("p1", "confirmed")]
    assert [(p["id"], p["status"]) for p in msgs[3]["proposals"]] == [("p2", "pending")]
    assert msgs[0]["proposals"] == []


def test_get_history_failure_is_a_generic_error(client, db):
    db.fail[hist.TABLE] = RuntimeError(PRIVATE_TEXT)
    r = client.get(f"/chat/{USER}/history", headers=H)
    assert r.status_code == 500 and PRIVATE_TEXT not in r.text


def test_history_routes_refuse_another_student(client):
    assert client.get(f"/chat/{OTHER}/history", headers=H).status_code == 403
    assert client.delete(f"/chat/{OTHER}/history", headers=H).status_code == 403


def test_delete_clears_database_and_memory(client, db, groq):
    client.post(f"/chat/{USER}", json={"question": "remember me"}, headers=H)
    hist.save_turn(db, OTHER, "x", "keep", "keep")
    assert client.delete(f"/chat/{USER}/history", headers=H).json() == {"deleted": True}
    assert [r["user_id"] for r in db.rows(hist.TABLE)] == [OTHER, OTHER]
    assert sessions._STORE[USER].history == []
    client.post(f"/chat/{USER}", json={"question": "fresh"}, headers=H)
    assert [m["content"] for m in groq.requests[-1] if m["role"] == "user"] == ["fresh"]


def test_failed_delete_keeps_everything(client, db):
    client.post(f"/chat/{USER}", json={"question": "keep me"}, headers=H)
    real_delete = hist.delete_history

    def broken(*_a):
        raise RuntimeError("down")

    hist.delete_history = broken
    try:
        assert client.delete(f"/chat/{USER}/history", headers=H).status_code == 500
    finally:
        hist.delete_history = real_delete
    assert len(db.rows(hist.TABLE)) == 2 and len(sessions._STORE[USER].history) == 2


def test_reply_in_flight_during_delete_is_not_saved(client, db, groq):
    client.post(f"/chat/{USER}", json={"question": "before"}, headers=H)
    groq.gate = (entered, release) = (threading.Event(), threading.Event())
    result = {}
    thread = threading.Thread(
        target=lambda: result.setdefault("r", client.post(f"/chat/{USER}", json={"question": "slow"}, headers=H))
    )
    thread.start()
    assert entered.wait(WAIT)
    assert client.delete(f"/chat/{USER}/history", headers=H).status_code == 200
    release.set()
    thread.join(WAIT)
    assert result["r"].status_code == 200  # the student still gets the reply
    assert db.rows(hist.TABLE) == []
    assert sessions._STORE[USER].history == []
    groq.gate = None
    restart()
    client.post(f"/chat/{USER}", json={"question": "after"}, headers=H)
    assert [m["content"] for m in groq.requests[-1] if m["role"] == "user"] == ["after"]


def test_session_created_while_history_is_cleared_starts_empty(db, monkeypatch):
    hist.save_turn(db, USER, "t1", "old", "old")
    real_load = hist.load_recent_turns

    def load_then_clear(supabase, user_id):
        turns = real_load(supabase, user_id)
        sessions.clear_history(user_id, lambda: hist.delete_history(supabase, user_id))
        return turns

    monkeypatch.setattr(hist, "load_recent_turns", load_then_clear)
    session = sessions.get_or_create_session(USER, db)
    assert len(session.history) == 0 and db.rows(hist.TABLE) == []


def test_session_restores_last_good_plan(db):
    db.rows("nova_why_log").append(
        {"user_id": USER, "entry_type": "full_pass", "plan_output": PLAN, "facts_snapshot": {}, "created_at": db.tick()}
    )
    assert sessions.get_or_create_session(USER, db).last_good_plan["items"][0]["subject"] == "DBMS"


def test_turns_in_memory_are_model_text():
    session = sessions.UserSession(facts_state=None)
    sessions._GUARDS.clear()
    assert sessions.save_turn_if_current(USER, sessions.history_epoch(USER), session, "q", "a")
    assert session.history == [ChatTurn(role="user", content="q"), ChatTurn(role="assistant", content="a")]
    sessions._GUARDS.clear()
