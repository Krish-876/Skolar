"""knowledge_level proposals: staging (names mapped in code, never guessed), confirm (upsert, newer
level kept), reject, repeated and stale confirms, other students, and the chat/proposals routes.

The database function nova_confirm_knowledge_level is mirrored by ``_confirm_rpc`` below; the real
function is tested by scripts/test_nova_memory.sql on a local stack."""

from __future__ import annotations

import json
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

import nova.api.main as nova_app
import shared.auth as auth
from nova.api import sessions
from nova.api.deps import get_supabase, get_supabase_and_groq
from nova.schemas.proposals import RawProposedFact
from nova.services import facts_state
from nova.services import proposals_service as ps
from nova.services.knowledge_tracks import TRACKS, track_for
from nova.services.knowledge_words import level_from_words
from tests.nova_fake_db import FakeDB
from tests.test_nova_chat_history import FakeGroq, snapshot

USER, OTHER = "user-a", "user-b"
H = {"Authorization": "Bearer tok"}
P = "nova_unconfirmed_proposals"
K = "student_knowledge"


def _confirm_rpc(db: FakeDB, params: dict) -> str:
    """Python mirror of nova_confirm_knowledge_level."""
    rows = [
        r for r in db.rows(P)
        if r["id"] == params["p_proposal_id"] and r["user_id"] == params["p_user_id"]
        and r["status"] == "pending" and r["proposal_type"] == "knowledge_level"
    ]
    if not rows:
        return "not_found"
    prop = rows[0]
    track, level = prop["payload"]["track"], prop["payload"]["level"]
    existing = next((r for r in db.rows(K) if r["user_id"] == prop["user_id"] and r["track"] == track), None)
    now = db.tick()
    saved = True
    if existing is None:
        db.rows(K).append({"user_id": prop["user_id"], "track": track, "level": level, "updated_at": now})
    elif existing["updated_at"] <= prop["created_at"] or any(
        r["user_id"] == prop["user_id"] and r["proposal_type"] == "knowledge_level"
        and r["status"] == "confirmed" and r["payload"]["track"] == track
        and r["resolved_at"] == existing["updated_at"] and r["created_at"] < prop["created_at"]
        for r in db.rows(P)
    ):
        existing.update(level=level, updated_at=now)
    else:
        saved = False
    prop.update(status="confirmed" if saved else "rejected", resolved_at=now, resulting_row_id=None)
    return "confirmed" if saved else "superseded"


@pytest.fixture
def db():
    d = FakeDB()
    d.rpcs["nova_confirm_knowledge_level"] = _confirm_rpc
    return d


def level_fact(track="Operating Systems", level="never learnt", words="I never learnt OS", **kw):
    return RawProposedFact(kind="knowledge_level", track=track, level=level, student_words=words, **kw)


def stage(db, facts, question="I never learnt OS", snap=None, user=USER, turn="turn-1"):
    return ps.create_proposals(db, user, turn, facts, snap or {}, question=question)



@pytest.fixture(autouse=True)
def _never_read_env(monkeypatch):
    """Route tests must not load backend/.env (the rate limiter and shadow clients would)."""
    import nova.services.clients as clients

    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(clients, "load_dotenv", lambda *a, **k: False)
    auth.rate_limiter.reset()
    yield
    auth.rate_limiter.reset()

# --------------------------------------------------------------------------- names -> values


@pytest.mark.parametrize(
    "name,track",
    [("operating systems", "os"), ("Operating System", "os"), ("OS", "os"), ("OOPs", "oop"),
     ("Object-Oriented Programming", "oop"), ("DBMS", "dbms"), ("databases", "dbms"),
     ("Computer Networks", "cn"), ("data structures & algorithms", "dsa"), ("System Design", "system_design"),
     ("system_design", "system_design"), ("Aptitude", "aptitude"), ("Programming", "programming"),
     ("programming basics", "programming"), ("Learn to code", "programming"), ("cpp", "programming"),
     ("object-oriented programming", "oop")],
)
def test_track_aliases(name, track):
    assert track_for(name) == track


@pytest.mark.parametrize("name", ["", "   ", "Quantum Physics", "c++", "coding", "operating", "machine learning", None, 42, "x" * 200])
def test_unknown_names_are_not_guessed(name):
    assert track_for(name) is None


def test_every_track_is_one_of_the_eight():
    assert set(TRACKS) == {"programming", "dsa", "os", "dbms", "cn", "oop", "aptitude", "system_design"}


@pytest.mark.parametrize(
    "words,level",
    [("never learnt", "not_started"), ("Never Learned", "not_started"), ("still learning", "learning"),
     ("comfortable", "comfortable"), ("expert", None), ("not_started", None), ("", None), (None, None)],
)
def test_plain_words_to_stored_level(words, level):
    assert level_from_words(words) == level


# --------------------------------------------------------------------------- staging


def test_stated_level_is_staged_with_stored_values(db):
    [summary] = stage(db, [level_fact()])
    assert summary.kind == "knowledge_level"
    assert summary.summary == "Operating Systems: never learnt"
    [row] = db.rows(P)
    assert row["payload"] == {"track": "os", "level": "not_started"}
    assert row["user_subject_id"] is None and row["career_unit_id"] is None
    assert db.rows(K) == []  # nothing saved before confirm


@pytest.mark.parametrize(
    "fact,question",
    [
        (level_fact(track="Quantum Physics"), "I never learnt OS"),
        (level_fact(level="expert"), "I never learnt OS"),
        (level_fact(words="I never learnt OS"), "give me an OS quiz"),  # quoted words are not in the message
        (level_fact(words=None), "I never learnt OS"),
        (level_fact(words="OS"), "OS"),  # too short to state anything
        (level_fact(), None),  # no message to check against
    ],
)
def test_unmatched_or_unstated_proposals_are_dropped(db, fact, question):
    assert stage(db, [fact], question=question) == []
    assert db.rows(P) == []


def test_level_already_saved_and_duplicates_are_dropped(db):
    snap = {"knowledge_levels": {"os": "not_started"}}
    assert stage(db, [level_fact()], snap=snap) == []
    staged = stage(db, [level_fact(level="still learning", words="still learning"),
                        level_fact(track="OS", level="comfortable", words="still learning")],
                   question="I'm still learning OS")
    assert [s.summary for s in staged] == ["Operating Systems: still learning"]


def test_knowledge_level_does_not_need_text_but_other_kinds_still_do():
    with pytest.raises(ValueError):
        RawProposedFact.model_validate({"kind": "standing_flag"})
    assert RawProposedFact.model_validate({"kind": "standing_flag", "text": ""}).text == ""
    assert RawProposedFact.model_validate({"kind": "knowledge_level", "track": "os"}).text == ""


def test_other_kinds_are_staged_as_before(db):
    [s] = stage(db, [RawProposedFact(kind="standing_flag", text="buffer DBMS practicals")])
    assert s.summary == "Remember: buffer DBMS practicals"
    assert db.rows(P)[0]["payload"] == {"instruction_text": "buffer DBMS practicals"}


# --------------------------------------------------------------------------- confirm / reject


def test_confirm_upserts_and_repeated_confirm_is_404(db):
    [s] = stage(db, [level_fact()])
    res = ps.confirm_proposal(db, USER, s.id)
    assert (res.status, res.kind, res.resulting_row_id, res.superseded) == ("confirmed", "knowledge_level", None, False)
    assert [(r["track"], r["level"]) for r in db.rows(K)] == [("os", "not_started")]
    with pytest.raises(ValueError):
        ps.confirm_proposal(db, USER, s.id)
    with pytest.raises(ValueError):
        ps.reject_proposal(db, USER, s.id)


def test_confirm_updates_an_older_level(db):
    db.rows(K).append({"user_id": USER, "track": "os", "level": "not_started", "updated_at": db.tick()})
    [s] = stage(db, [level_fact(level="comfortable", words="comfortable with OS")],
                question="I'm comfortable with OS now")
    assert ps.confirm_proposal(db, USER, s.id).status == "confirmed"
    assert db.rows(K)[0]["level"] == "comfortable"


def test_stale_proposal_never_overwrites_a_newer_level(db):
    [old] = stage(db, [level_fact()])  # proposed first: never learnt
    [new] = stage(db, [level_fact(level="comfortable", words="comfortable with OS")],
                  question="actually I'm comfortable with OS", turn="turn-2")
    assert ps.confirm_proposal(db, USER, new.id).status == "confirmed"
    res = ps.confirm_proposal(db, USER, old.id)  # the older proposal, confirmed later
    assert (res.status, res.superseded) == ("rejected", True)
    assert db.rows(K)[0]["level"] == "comfortable"
    assert next(r for r in db.rows(P) if r["id"] == old.id)["status"] == "rejected"


def test_a_later_statement_wins_when_confirmed_after_an_earlier_one(db):
    [a] = stage(db, [level_fact()])  # "never learnt"
    [b] = stage(db, [level_fact(level="still learning", words="still learning OS")],
                question="I'm still learning OS", turn="turn-2")
    assert ps.confirm_proposal(db, USER, a.id).status == "confirmed"
    res = ps.confirm_proposal(db, USER, b.id)  # A's confirm is later than B was made
    assert (res.status, res.superseded) == ("confirmed", False)
    assert db.rows(K)[0]["level"] == "learning"


def test_a_change_made_another_way_after_the_statement_still_wins(db):
    [a] = stage(db, [level_fact()])
    [b] = stage(db, [level_fact(level="still learning", words="still learning OS")],
                question="I'm still learning OS", turn="turn-2")
    assert ps.confirm_proposal(db, USER, a.id).status == "confirmed"
    db.rows(K)[0].update(level="comfortable", updated_at=db.tick())  # the student edits it in the app
    res = ps.confirm_proposal(db, USER, b.id)
    assert (res.status, res.superseded) == ("rejected", True)
    assert db.rows(K)[0]["level"] == "comfortable"


def test_reject_changes_nothing(db):
    [s] = stage(db, [level_fact()])
    assert ps.reject_proposal(db, USER, s.id).status == "rejected"
    assert db.rows(K) == []
    assert ("nova_confirm_knowledge_level", "rpc") not in db.calls


def test_another_students_proposal_cannot_be_confirmed(db):
    [s] = stage(db, [level_fact()], user=OTHER)
    with pytest.raises(ValueError):
        ps.confirm_proposal(db, USER, s.id)
    assert db.rows(K) == []


def test_confirm_turn_handles_mixed_kinds(db):
    stage(db, [level_fact(), RawProposedFact(kind="situation_flag", text="sick this week")])
    resolutions = ps.confirm_turn(db, USER, "turn-1")
    assert sorted(r.kind for r in resolutions) == ["knowledge_level", "situation_flag"]
    assert len(db.rows(K)) == 1 and len(db.rows("situation_flags")) == 1


def test_lost_race_in_the_database_is_404(db):
    [s] = stage(db, [level_fact()])
    db.rpcs["nova_confirm_knowledge_level"] = lambda *_a: "not_found"  # another request won
    with pytest.raises(ValueError):
        ps.confirm_proposal(db, USER, s.id)


# --------------------------------------------------------------------------- routes


@pytest.fixture
def client(monkeypatch, db):
    monkeypatch.setattr(facts_state.fs, "get_facts_snapshot", lambda *_a: snapshot())
    sessions._STORE.clear()
    sessions._GUARDS.clear()
    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=USER))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    groq = FakeGroq()
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (db, groq, None)
    nova_app.app.dependency_overrides[get_supabase] = lambda: db
    yield TestClient(nova_app.app, raise_server_exceptions=False), groq
    nova_app.app.dependency_overrides.clear()
    sessions._STORE.clear()
    sessions._GUARDS.clear()


def _reply_with(fact: dict) -> dict:
    return {"type": "chat", "message": "Basics first. Want me to remember that?", "proposed_facts": [fact]}


def test_chat_proposes_a_stated_level_and_history_shows_it_pending(client, db):
    c, groq = client
    groq.reply = _reply_with({"kind": "knowledge_level", "track": "operating systems", "level": "never learnt",
                              "student_words": "never learnt OS"})
    body = c.post(f"/chat/{USER}", json={"question": "I never learnt OS"}, headers=H).json()
    [p] = body["pending_proposals"]
    assert p["summary"] == "Operating Systems: never learnt" and body["turn_id"] == p["turn_id"]
    msgs = c.get(f"/chat/{USER}/history", headers=H).json()["messages"]
    assert msgs[1]["proposals"][0]["status"] == "pending"
    assert "not_started" not in json.dumps(body)


def test_chat_drops_an_inferred_level(client, db):
    c, groq = client
    groq.reply = _reply_with({"kind": "knowledge_level", "track": "OS", "level": "never learnt",
                              "student_words": "I never learnt OS"})
    body = c.post(f"/chat/{USER}", json={"question": "give me an OS quiz"}, headers=H).json()
    assert body["pending_proposals"] == [] and body["turn_id"] is None
    assert db.rows(P) == []


def test_confirm_route_saves_and_marks_knowledge_dirty(client, db):
    c, groq = client
    [s] = stage(db, [level_fact()])
    c.post(f"/chat/{USER}", json={"question": "hi"}, headers=H)  # creates the session
    marked = []
    session = sessions._STORE[USER]
    session.facts_state.mark_dirty = marked.append
    r = c.post(f"/proposals/{USER}/{s.id}/confirm", headers=H)
    assert r.status_code == 200 and r.json()["status"] == "confirmed"
    assert marked == ["student_knowledge"]
    assert c.post(f"/proposals/{USER}/{s.id}/confirm", headers=H).status_code == 404


def test_reject_route_writes_nothing(client, db):
    c, _ = client
    [s] = stage(db, [level_fact()])
    assert c.post(f"/proposals/{USER}/{s.id}/reject", headers=H).json()["status"] == "rejected"
    assert db.rows(K) == []
