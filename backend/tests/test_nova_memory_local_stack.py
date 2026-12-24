"""Opt-in: Nova memory against a TEMPORARY LOCAL Supabase stack, through the real PostgREST API,
the real auth server and the real Nova routes. Groq is a fake; nothing reads backend/.env.

Checks chat history (save, order, delete, RLS), knowledge_level confirm (and a stale proposal
not overwriting a newer level), that students cannot call nova_confirm_knowledge_level, that the
older proposal kinds still confirm and reject, and that a reasoning pass is logged to
nova_why_log and its plan restored in a new session.

Skipped unless the same variables as test_study_planner_local_stack.py are set, and refused
unless the URL is on localhost. See that file for how to make the throwaway stack:

    SKOLAR_LOCAL_SUPABASE_URL / SKOLAR_LOCAL_SUPABASE_SERVICE_KEY / SKOLAR_LOCAL_SUPABASE_ANON_KEY

The test creates two auth users and deletes them at the end (everything of theirs cascades).
"""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timedelta, timezone
from urllib.parse import urlparse

import pytest

URL = os.getenv("SKOLAR_LOCAL_SUPABASE_URL")
SERVICE_KEY = os.getenv("SKOLAR_LOCAL_SUPABASE_SERVICE_KEY")
ANON_KEY = os.getenv("SKOLAR_LOCAL_SUPABASE_ANON_KEY")

if not (URL and SERVICE_KEY and ANON_KEY):
    pytest.skip("Local Supabase stack not configured (SKOLAR_LOCAL_SUPABASE_*).", allow_module_level=True)
if urlparse(URL).hostname not in ("localhost", "127.0.0.1", "::1"):
    pytest.skip("SKOLAR_LOCAL_SUPABASE_URL must point at a local stack.", allow_module_level=True)

from fastapi.testclient import TestClient  # noqa: E402
from postgrest.exceptions import APIError  # noqa: E402
from supabase import Client, create_client  # noqa: E402

import nova.api.main as nova_app  # noqa: E402
import nova.api.routers.reasoning as reasoning_router  # noqa: E402
import nova.services.clients as nova_clients  # noqa: E402
import shared.auth as auth  # noqa: E402
from nova.api import sessions  # noqa: E402
from nova.api.deps import get_supabase, get_supabase_and_groq  # noqa: E402
from nova.services import suggestions_cache  # noqa: E402
from tests.test_nova_chat_history import NO_SHADOW, PLAN, FakeGroq  # noqa: E402


def _user(svc: Client, tag: str) -> dict:
    email, password = f"{tag}-{uuid.uuid4().hex[:8]}@example.test", f"Pw-{uuid.uuid4()}"
    uid = str(svc.auth.admin.create_user({"email": email, "password": password, "email_confirm": True}).user.id)
    svc.table("users").insert({"id": uid, "email": email}).execute()
    signer = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    token = signer.auth.sign_in_with_password({"email": email, "password": password}).session.access_token
    db = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    db.postgrest.auth(token)  # PostgREST as this student (RLS applies)
    return {"id": uid, "token": token, "db": db, "h": {"Authorization": f"Bearer {token}"}}


@pytest.fixture
def stack(monkeypatch):
    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(nova_clients, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(reasoning_router, "get_shadow_clients", lambda: NO_SHADOW)
    svc: Client = create_client(URL, SERVICE_KEY)  # type: ignore[arg-type]
    monkeypatch.setattr(auth, "get_auth_client", lambda: svc)  # real token check by the stack's auth
    auth.rate_limiter.reset()
    groq = FakeGroq()
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (svc, groq, None)
    nova_app.app.dependency_overrides[get_supabase] = lambda: svc
    sessions._STORE.clear()
    sessions._GUARDS.clear()
    suggestions_cache.clear_all()
    users: list[dict] = []
    try:
        a, b = _user(svc, "mem-a"), _user(svc, "mem-b")
        users += [a, b]
        yield {"svc": svc, "a": a, "b": b, "groq": groq, "c": TestClient(nova_app.app, raise_server_exceptions=False)}
    finally:
        nova_app.app.dependency_overrides.clear()
        sessions._STORE.clear()
        sessions._GUARDS.clear()
        auth.rate_limiter.reset()
        for u in users:
            try:
                svc.auth.admin.delete_user(u["id"])  # cascades to public.users and everything of theirs
            except Exception:  # noqa: S110 - best-effort cleanup on a throwaway stack
                pass


def _rows(svc: Client, table: str, user_id: str, cols: str = "*") -> list[dict]:
    return svc.table(table).select(cols).eq("user_id", user_id).execute().data


def _chat(s, user, question, reply) -> dict:
    s["groq"].reply = reply
    r = s["c"].post(f"/chat/{user['id']}", json={"question": question}, headers=user["h"])
    assert r.status_code == 200, r.text
    return r.json()


def _code(err: APIError) -> str:
    return str(getattr(err, "code", "") or "")


# --------------------------------------------------------------------------- chat history


def test_turns_are_saved_listed_in_order_and_deleted(stack):
    s, a, b, svc = stack, stack["a"], stack["b"], stack["svc"]
    _chat(s, a, "What is 3NF?", {"type": "chat", "message": "Third normal form is..."})
    _chat(s, a, "And BCNF?", {"type": "chat", "message": "BCNF is stricter..."})
    _chat(s, b, "B's question", {"type": "chat", "message": "B's answer"})

    saved = _rows(svc, "nova_chat_messages", a["id"], "turn_id, position, role, content, model_text")
    assert len(saved) == 4 and len({r["turn_id"] for r in saved}) == 2

    body = s["c"].get(f"/chat/{a['id']}/history", headers=a["h"]).json()
    assert [(m["role"], m["content"]) for m in body["messages"]] == [
        ("user", "What is 3NF?"), ("assistant", "Third normal form is..."),
        ("user", "And BCNF?"), ("assistant", "BCNF is stricter..."),
    ]
    assert body["next_before"] is None

    # Paging through the real API: one turn per page, newest first, oldest-first inside a page.
    page = s["c"].get(f"/chat/{a['id']}/history", params={"limit": 2}, headers=a["h"]).json()
    assert [m["content"] for m in page["messages"]] == ["And BCNF?", "BCNF is stricter..."]
    older = s["c"].get(f"/chat/{a['id']}/history", params={"limit": 2, "before": page["next_before"]},
                       headers=a["h"]).json()
    assert [m["content"] for m in older["messages"]] == ["What is 3NF?", "Third normal form is..."]

    assert s["c"].get(f"/chat/{b['id']}/history", headers=a["h"]).status_code == 403
    assert s["c"].delete(f"/chat/{b['id']}/history", headers=a["h"]).status_code == 403

    assert s["c"].delete(f"/chat/{a['id']}/history", headers=a["h"]).json() == {"deleted": True}
    assert _rows(svc, "nova_chat_messages", a["id"]) == []
    assert len(_rows(svc, "nova_chat_messages", b["id"])) == 2  # B untouched
    assert sessions._STORE[a["id"]].history_snapshot() == []
    assert s["c"].get(f"/chat/{a['id']}/history", headers=a["h"]).json()["messages"] == []


def test_history_survives_a_restart_and_reaches_the_model(stack):
    s, a = stack, stack["a"]
    _chat(s, a, "I struggle with joins", {"type": "chat", "message": "Let's practise joins."})
    sessions._STORE.clear()  # a restart
    _chat(s, a, "What did I say I struggle with?", {"type": "chat", "message": "Joins."})
    sent = " ".join(str(m.get("content")) for m in s["groq"].requests[-1])
    assert "I struggle with joins" in sent and "Let's practise joins." in sent


def test_students_can_only_read_their_own_messages(stack):
    s, a, b, svc = stack, stack["a"], stack["b"], stack["svc"]
    _chat(s, a, "a-q", {"type": "chat", "message": "a-a"})
    _chat(s, b, "b-q", {"type": "chat", "message": "b-a"})

    mine = a["db"].table("nova_chat_messages").select("user_id, content").execute().data
    assert {r["user_id"] for r in mine} == {a["id"]} and len(mine) == 2
    assert a["db"].table("nova_chat_messages").select("id").eq("user_id", b["id"]).execute().data == []

    row = {"user_id": a["id"], "turn_id": str(uuid.uuid4()), "position": 0, "role": "user",
           "content": "forged", "model_text": "forged"}
    for attempt in (
        lambda: a["db"].table("nova_chat_messages").insert(row).execute(),
        lambda: a["db"].table("nova_chat_messages").insert({**row, "user_id": b["id"]}).execute(),
        lambda: a["db"].table("nova_chat_messages").delete().eq("user_id", a["id"]).execute(),
        lambda: a["db"].table("nova_chat_messages").delete().eq("user_id", b["id"]).execute(),
        lambda: a["db"].table("nova_chat_messages").update({"content": "x"}).eq("user_id", a["id"]).execute(),
    ):
        with pytest.raises(APIError) as err:
            attempt()
        assert _code(err.value) == "42501"
    assert len(_rows(svc, "nova_chat_messages", a["id"])) == 2
    assert len(_rows(svc, "nova_chat_messages", b["id"])) == 2

    anon = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    with pytest.raises(APIError) as err:
        anon.table("nova_chat_messages").select("id").execute()
    assert _code(err.value) == "42501"


# --------------------------------------------------------------------------- knowledge levels


def _level_reply(track="operating systems", level="never learnt", words="never learnt OS") -> dict:
    return {"type": "chat", "message": "Basics first. Want me to remember that?",
            "proposed_facts": [{"kind": "knowledge_level", "track": track, "level": level, "student_words": words}]}


def test_confirming_a_level_saves_it_and_history_shows_it(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    body = _chat(s, a, "I never learnt OS", _level_reply())
    [p] = body["pending_proposals"]
    assert p["kind"] == "knowledge_level" and p["summary"] == "Operating Systems: never learnt"

    r = s["c"].post(f"/proposals/{a['id']}/{p['id']}/confirm", headers=a["h"])
    assert r.status_code == 200 and r.json()["status"] == "confirmed", r.text
    assert _rows(svc, "student_knowledge", a["id"], "track, level") == [{"track": "os", "level": "not_started"}]
    assert s["c"].post(f"/proposals/{a['id']}/{p['id']}/confirm", headers=a["h"]).status_code == 404

    [_, answer] = s["c"].get(f"/chat/{a['id']}/history", headers=a["h"]).json()["messages"]
    assert [x["status"] for x in answer["proposals"]] == ["confirmed"]

    # A later, different level replaces it.
    [p2] = _chat(s, a, "I'm comfortable with OS now", _level_reply(level="comfortable",
                                                                  words="comfortable with OS"))["pending_proposals"]
    assert s["c"].post(f"/proposals/{a['id']}/{p2['id']}/confirm", headers=a["h"]).json()["status"] == "confirmed"
    assert _rows(svc, "student_knowledge", a["id"], "level") == [{"level": "comfortable"}]


def test_an_older_proposal_does_not_overwrite_a_newer_level(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    now = datetime.now(timezone.utc)
    old = svc.table("nova_unconfirmed_proposals").insert({
        "user_id": a["id"], "turn_id": str(uuid.uuid4()), "proposal_type": "knowledge_level",
        "payload": {"track": "dbms", "level": "learning"}, "proposed_summary": "DBMS: still learning",
        "created_at": (now - timedelta(hours=1)).isoformat(),
    }).execute().data[0]
    svc.table("student_knowledge").insert(
        {"user_id": a["id"], "track": "dbms", "level": "comfortable", "updated_at": now.isoformat()}
    ).execute()

    r = s["c"].post(f"/proposals/{a['id']}/{old['id']}/confirm", headers=a["h"]).json()
    assert r["status"] == "rejected" and r["superseded"] is True
    assert _rows(svc, "student_knowledge", a["id"], "level") == [{"level": "comfortable"}]
    [row] = svc.table("nova_unconfirmed_proposals").select("status, resolved_at").eq("id", old["id"]).execute().data
    assert row["status"] == "rejected" and row["resolved_at"]


def _two_statements(s, user, area, short):
    """'never learnt' then 'still learning' about one area, made in two chat turns (in that order)."""
    [first] = _chat(s, user, f"I never learnt {short}",
                    _level_reply(track=area, words=f"never learnt {short}"))["pending_proposals"]
    [second] = _chat(s, user, f"I'm still learning {short}",
                     _level_reply(track=area, level="still learning", words=f"still learning {short}"))[
        "pending_proposals"]
    return first, second


def _confirm(s, user, proposal) -> dict:
    r = s["c"].post(f"/proposals/{user['id']}/{proposal['id']}/confirm", headers=user["h"])
    assert r.status_code == 200, r.text
    return r.json()


def _level(svc, user_id, track):
    return svc.table("student_knowledge").select("level").eq("user_id", user_id).eq("track", track).execute().data


def test_a_later_statement_is_saved_after_an_earlier_one_is_confirmed(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    first, second = _two_statements(s, a, "operating systems", "OS")
    assert _confirm(s, a, first)["status"] == "confirmed"  # this confirm is after `second` was made
    res = _confirm(s, a, second)
    assert (res["status"], res["superseded"]) == ("confirmed", False)
    assert _level(svc, a["id"], "os") == [{"level": "learning"}]


def test_an_earlier_statement_confirmed_last_keeps_the_later_one(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    first, second = _two_statements(s, a, "computer networks", "CN")
    assert _confirm(s, a, second)["status"] == "confirmed"
    res = _confirm(s, a, first)
    assert (res["status"], res["superseded"]) == ("rejected", True)
    assert _level(svc, a["id"], "cn") == [{"level": "learning"}]


def test_a_level_changed_another_way_after_the_statement_wins(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    first, second = _two_statements(s, a, "DBMS", "DBMS")
    assert _confirm(s, a, first)["status"] == "confirmed"
    # The student changes it in the app (their own client, RLS applies).
    changed = a["db"].table("student_knowledge").update({"level": "comfortable"}).eq("user_id", a["id"]).eq(
        "track", "dbms").execute().data
    assert len(changed) == 1
    res = _confirm(s, a, second)
    assert (res["status"], res["superseded"]) == ("rejected", True)
    assert _level(svc, a["id"], "dbms") == [{"level": "comfortable"}]


def test_students_cannot_call_the_confirm_function(stack):
    s, a, b, svc = stack, stack["a"], stack["b"], stack["svc"]
    [p] = _chat(s, b, "I never learnt OS", _level_reply())["pending_proposals"]
    for caller, user_id in ((a, b["id"]), (a, a["id"]), (b, b["id"])):
        with pytest.raises(APIError) as err:
            caller["db"].rpc("nova_confirm_knowledge_level", {"p_user_id": user_id, "p_proposal_id": p["id"]}).execute()
        assert _code(err.value) == "42501"
    anon = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    with pytest.raises(APIError) as err:
        anon.rpc("nova_confirm_knowledge_level", {"p_user_id": b["id"], "p_proposal_id": p["id"]}).execute()
    assert _code(err.value) == "42501"
    # Through the API, A cannot confirm B's proposal either.
    assert s["c"].post(f"/proposals/{b['id']}/{p['id']}/confirm", headers=a["h"]).status_code == 403
    assert s["c"].post(f"/proposals/{a['id']}/{p['id']}/confirm", headers=a["h"]).status_code == 404
    [row] = svc.table("nova_unconfirmed_proposals").select("status").eq("id", p["id"]).execute().data
    assert row["status"] == "pending"
    assert _rows(svc, "student_knowledge", b["id"]) == []


# --------------------------------------------------------------------------- older kinds


def test_existing_proposal_kinds_still_confirm_and_reject(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    reply = {"type": "chat", "message": "Want me to remember these?", "proposed_facts": [
        {"kind": "standing_flag", "text": "Keep answers short"},
        {"kind": "situation_flag", "text": "Sick this week"},
        {"kind": "nova_history", "text": "Flashcards work for me"},
        {"kind": "career_unit", "text": "Backend engineering", "description": "APIs and databases"},
    ]}
    pending = {p["kind"]: p for p in _chat(s, a, "Remember a few things", reply)["pending_proposals"]}
    assert set(pending) == {"standing_flag", "situation_flag", "nova_history", "career_unit"}

    for kind in ("standing_flag", "nova_history", "career_unit"):
        r = s["c"].post(f"/proposals/{a['id']}/{pending[kind]['id']}/confirm", headers=a["h"])
        assert r.status_code == 200 and r.json()["status"] == "confirmed", (kind, r.text)
        assert r.json()["resulting_row_id"]
    r = s["c"].post(f"/proposals/{a['id']}/{pending['situation_flag']['id']}/reject", headers=a["h"])
    assert r.status_code == 200 and r.json()["status"] == "rejected"

    assert [x["instruction_text"] for x in _rows(svc, "standing_flags", a["id"])] == ["Keep answers short"]
    assert [x["content"] for x in _rows(svc, "nova_history", a["id"])] == ["Flashcards work for me"]
    assert [x["name"] for x in _rows(svc, "career_units", a["id"])] == ["Backend engineering"]
    assert _rows(svc, "situation_flags", a["id"]) == []
    statuses = {x["proposal_type"]: x["status"] for x in _rows(svc, "nova_unconfirmed_proposals", a["id"])}
    assert statuses == {"standing_flag": "confirmed", "nova_history": "confirmed", "career_unit": "confirmed",
                        "situation_flag": "rejected"}

    # A second standing flag supersedes the first, as before.
    [p] = _chat(s, a, "Actually", {"type": "chat", "message": "ok", "proposed_facts": [
        {"kind": "standing_flag", "text": "Give me detailed answers"}]})["pending_proposals"]
    assert s["c"].post(f"/proposals/{a['id']}/{p['id']}/confirm", headers=a["h"]).json()["status"] == "confirmed"
    flags = {x["instruction_text"]: x["superseded_at"] for x in _rows(svc, "standing_flags", a["id"])}
    assert flags["Keep answers short"] is not None and flags["Give me detailed answers"] is None


# --------------------------------------------------------------------------- reasoning


def test_reasoning_is_logged_and_its_plan_restored_after_a_restart(stack):
    s, a, svc = stack, stack["a"], stack["svc"]
    s["groq"].reply = PLAN
    r = s["c"].post(f"/reasoning/{a['id']}/run", json={"trigger_type": "full_pass", "question": "plan my day"},
                    headers=a["h"])
    assert r.status_code == 200 and r.json()["stale"] is False, r.text

    [log] = _rows(svc, "nova_why_log", a["id"], "entry_type, plan_output, reasoning_summary, facts_snapshot")
    assert log["entry_type"] == "full_pass" and log["plan_output"]["items"][0]["subject"] == "DBMS"
    assert log["reasoning_summary"] == PLAN["summary"] and isinstance(log["facts_snapshot"], dict)

    # A failed pass is logged as deferred, and must not replace the good plan on restore.
    real_create = s["groq"].chat.completions.create

    def down(**_kw):
        raise RuntimeError("model down")

    s["groq"].chat.completions.create = down
    assert s["c"].post(f"/reasoning/{a['id']}/run", json={}, headers=a["h"]).json()["stale"] is True
    s["groq"].chat.completions.create = real_create
    logs = _rows(svc, "nova_why_log", a["id"], "plan_output, reasoning_summary")
    assert len(logs) == 2 and any(x["plan_output"] is None and x["reasoning_summary"].startswith("Deferred")
                                  for x in logs)

    sessions._STORE.clear()  # a restart
    _chat(s, a, "How should I tackle Priority 1?", {"type": "chat", "message": "Start with 3NF."})
    restored = sessions._STORE[a["id"]].last_good_plan
    assert restored and restored["items"][0]["task"] == "revise normalization"
    sent = " ".join(str(m.get("content")) for m in s["groq"].requests[-1])
    assert "Priority 1: DBMS - revise normalization" in sent

    msgs = s["c"].get(f"/chat/{a['id']}/history", headers=a["h"]).json()["messages"]
    assert [(m["role"], m["type"]) for m in msgs][:2] == [("user", "chat"), ("assistant", "plan")]
    assert msgs[0]["content"] == "plan my day"
