"""Opt-in: the Operating Systems track end to end against a TEMPORARY LOCAL Supabase stack.

Same setup as test_study_planner_local_stack.py (read its docstring: a throwaway stack with its own
project id and ports, and the temp-stack-only grants). The migrations must include
20261225100000_os_track_seed.sql and 20261225110000_apply_study_plan_checked.sql.

    SKOLAR_LOCAL_SUPABASE_URL           e.g. http://127.0.0.1:55321
    SKOLAR_LOCAL_SUPABASE_SERVICE_KEY   service_role key of that stack
    SKOLAR_LOCAL_SUPABASE_ANON_KEY      anon key of that stack
    SKOLAR_LOCAL_SUPABASE_DB_CONTAINER  optional: the stack's db container (e.g.
                                        supabase_db_<project_id>), for the two-session lock tests,
                                        which run psql in it with `docker exec`

Never reads .env. Creates its own auth users and deletes them at the end.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import threading
import time
import uuid
from datetime import date, datetime, timedelta, timezone
from urllib.parse import urlparse

import pytest

URL = os.getenv("SKOLAR_LOCAL_SUPABASE_URL")
SERVICE_KEY = os.getenv("SKOLAR_LOCAL_SUPABASE_SERVICE_KEY")
ANON_KEY = os.getenv("SKOLAR_LOCAL_SUPABASE_ANON_KEY")
DB_CONTAINER = os.getenv("SKOLAR_LOCAL_SUPABASE_DB_CONTAINER")

if not (URL and SERVICE_KEY and ANON_KEY):
    pytest.skip("Local Supabase stack not configured (SKOLAR_LOCAL_SUPABASE_*).", allow_module_level=True)
if urlparse(URL).hostname not in ("localhost", "127.0.0.1", "::1"):
    pytest.skip("SKOLAR_LOCAL_SUPABASE_URL must point at a local stack.", allow_module_level=True)

from postgrest.exceptions import APIError  # noqa: E402
from supabase import Client, create_client  # noqa: E402

from nova.services.study_planner_service import PlanConflictError, plan_week  # noqa: E402
from tests.os_curriculum import seed_topics  # noqa: E402

IST = timezone(timedelta(hours=5, minutes=30))
FOUNDATIONS = {t[0] for t in seed_topics() if t[2] == "foundation"}
INTERVIEW = {t[0] for t in seed_topics() if t[2] == "interview"}
F1 = "b05e0000-0000-4000-8000-000000001001"


def _student(svc: Client, tag: str) -> tuple[str, Client]:
    email, password = f"{tag}-{uuid.uuid4().hex[:8]}@example.test", f"Pw-{uuid.uuid4()}"
    user = svc.auth.admin.create_user({"email": email, "password": password, "email_confirm": True}).user
    svc.table("users").insert({"id": str(user.id), "email": email}).execute()
    svc.table("nova_config").upsert(
        {"user_id": str(user.id), "key": "capacity_hour_mapping",
         "value": {"hours": None, "minutes_by_weekday": {str(d): 90 for d in range(1, 8)}}},
        on_conflict="user_id,key",
    ).execute()
    client = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    client.auth.sign_in_with_password({"email": email, "password": password})
    return str(user.id), client


@pytest.fixture
def stack():
    svc: Client = create_client(URL, SERVICE_KEY)  # type: ignore[arg-type]
    made: list[str] = []
    try:
        a, a_client = _student(svc, "os-a")
        made.append(a)
        b, b_client = _student(svc, "os-b")
        made.append(b)
        now = datetime.now(IST).replace(hour=9, minute=0, second=0, microsecond=0)
        yield {"svc": svc, "a": a, "a_client": a_client, "b": b, "b_client": b_client, "now": now}
    finally:
        for u in made:
            try:
                svc.auth.admin.delete_user(u)  # cascades to public.users and everything of theirs
            except Exception:  # noqa: S110 - best-effort cleanup on a throwaway stack
                pass


def _plan(svc: Client, uid: str, now: datetime, dry_run: bool = False) -> dict:
    return plan_week(svc, uid, now, str(uuid.uuid4()), dry_run=dry_run)


def _planned(body: dict) -> set[str]:
    """Topics of the newly planned pieces. Today's nova tasks stay as they were (today's plan is
    frozen), so they are left out."""
    return {t["study_topic_id"] for d in body["days"].values() for t in d if t["source"] == "nova" and not t["fixed"]}


def _pending_os(svc: Client, uid: str) -> set[str]:
    rows = svc.table("tasks").select("id, study_topic_id, status").eq("user_id", uid).execute().data
    return {r["id"] for r in rows if r["status"] == "pending" and r["study_topic_id"] in FOUNDATIONS | INTERVIEW}


def test_seed_is_readable_and_not_writable_by_students(stack):
    a_client = stack["a_client"]
    topics = a_client.table("study_topics").select("id, stage").eq("scope", "base").eq("track", "os").execute().data
    assert {t["id"] for t in topics} == FOUNDATIONS | INTERVIEW
    links = a_client.table("study_resources").select("url, kind").in_("study_topic_id", [F1]).execute().data
    assert sorted(r["kind"] for r in links) == ["backup", "primary"]
    assert all(r["url"].startswith("https://") for r in links)
    renamed = a_client.table("study_topics").update({"name": "x"}).eq("id", F1).execute().data
    assert renamed == []  # RLS: only own student topics can change


def test_start_plan_finish_pause_resume(stack):
    svc, a, a_client, b, now = stack["svc"], stack["a"], stack["a_client"], stack["b"], stack["now"]
    today = now.date()

    # Not started: no OS work, the plain save path.
    body = _plan(svc, a, now)
    assert not _planned(body) & (FOUNDATIONS | INTERVIEW)

    # The student starts the track and says "Still learning", through RLS.
    a_client.table("student_knowledge").upsert(
        {"user_id": a, "track": "os", "level": "learning"}, on_conflict="user_id,track").execute()
    a_client.table("student_tracks").upsert(
        {"user_id": a, "track": "os", "started_on": today.isoformat()},
        on_conflict="user_id,track", ignore_duplicates=True).execute()
    with pytest.raises(APIError):  # cannot start a track for someone else
        a_client.table("student_tracks").insert({"user_id": b, "track": "os", "started_on": today.isoformat()}).execute()

    body = _plan(svc, a, now)
    assert body["saved"]
    planned = _planned(body)
    assert planned and planned <= FOUNDATIONS  # basics first, interview prep held
    [gap] = body["knowledge_gaps"]
    assert {h["id"] for h in gap["held_topics"]} == INTERVIEW
    first = next(t for d in body["days"].values() for t in d if t["source"] == "nova")
    assert first["study_topic_id"] == F1 and first["subject"] == "Operating Systems"

    # B never started: unchanged.
    assert not _planned(_plan(svc, b, now)) & (FOUNDATIONS | INTERVIEW)

    # A finishes every basic, with proof on one; then interview prep is released.
    a_client.table("study_progress").upsert(
        [{"user_id": a, "study_topic_id": f, "status": "done",
          **({"proof_url": "https://example.test/notes", "proof_note": "notes"} if f == F1 else {})}
         for f in sorted(FOUNDATIONS)],
        on_conflict="user_id,study_topic_id").execute()
    with pytest.raises(APIError):  # the existing proof rule: https only
        a_client.table("study_progress").upsert(
            {"user_id": a, "study_topic_id": F1, "status": "done", "proof_url": "http://example.test"},
            on_conflict="user_id,study_topic_id").execute()
    body = _plan(svc, a, now)
    assert _planned(body) and _planned(body) <= INTERVIEW
    assert body["knowledge_gaps"] == []

    # Pause: future OS tasks are dropped, progress is kept.
    a_client.table("student_tracks").update({"paused_at": datetime.now(timezone.utc).isoformat()}) \
        .eq("user_id", a).eq("track", "os").execute()
    body = _plan(svc, a, now)
    assert not _planned(body) & (FOUNDATIONS | INTERVIEW)
    tomorrow_on = {r["id"] for r in svc.table("tasks").select("id, planned_for, status, study_topic_id")
                   .eq("user_id", a).execute().data
                   if r["status"] == "pending" and r["planned_for"] > today.isoformat()
                   and r["study_topic_id"] in INTERVIEW}
    assert tomorrow_on == set()
    done = svc.table("study_progress").select("study_topic_id").eq("user_id", a).eq("status", "done").execute().data
    assert {r["study_topic_id"] for r in done} == FOUNDATIONS

    # Resume: planned again from the same progress.
    a_client.table("student_tracks").update({"paused_at": None}).eq("user_id", a).eq("track", "os").execute()
    assert _planned(_plan(svc, a, now)) <= INTERVIEW and _planned(_plan(svc, a, now))


def test_a_stale_level_saves_nothing(stack, monkeypatch):
    """The planner read 'learning'; the level becomes 'comfortable' before the save."""
    import nova.services.study_planner_service as sps

    svc, a, a_client, now = stack["svc"], stack["a"], stack["a_client"], stack["now"]
    a_client.table("student_knowledge").upsert({"user_id": a, "track": "os", "level": "learning"}).execute()
    a_client.table("student_tracks").insert({"user_id": a, "track": "os", "started_on": now.date().isoformat()}).execute()

    real_save = sps.save_week_plan

    def change_then_save(supabase, user_id, week):
        a_client.table("student_knowledge").update({"level": "comfortable"}).eq("user_id", a).eq("track", "os").execute()
        return real_save(supabase, user_id, week)

    monkeypatch.setattr(sps, "save_week_plan", change_then_save)
    with pytest.raises(PlanConflictError):
        _plan(svc, a, now)
    assert _pending_os(svc, a) == set()
    monkeypatch.setattr(sps, "save_week_plan", real_save)
    assert _plan(svc, a, now)["saved"]  # planning again with the new level works


# --------------------------------------------------------------------------- #
# Two sessions: the lock really serialises, and nothing deadlocks
# --------------------------------------------------------------------------- #

needs_db = pytest.mark.skipif(not (DB_CONTAINER and shutil.which("docker")),
                              reason="SKOLAR_LOCAL_SUPABASE_DB_CONTAINER not set or docker missing")


def _hold(sql: str, seconds: float) -> threading.Thread:
    """Runs ``BEGIN; <sql>; pg_sleep; COMMIT`` in a second session, in the background."""
    script = f"BEGIN; {sql}; SELECT pg_sleep({seconds}); COMMIT;"
    t = threading.Thread(target=subprocess.run, kwargs={  # noqa: S603 - fixed args, local container
        "args": ["docker", "exec", DB_CONTAINER, "psql", "-U", "postgres", "-v", "ON_ERROR_STOP=1", "-qc", script],
        "check": True, "capture_output": True})
    t.start()
    time.sleep(0.8)  # let it take its locks
    return t


def _lock_sql(uid: str) -> str:
    return f"SELECT pg_advisory_xact_lock(hashtextextended('apply_study_plan:{uid}', 0))"


@needs_db
def test_a_level_write_waits_for_a_plan_being_saved(stack):
    a, a_client = stack["a"], stack["a_client"]
    holder = _hold(_lock_sql(a), 3)
    start = time.monotonic()
    a_client.table("student_knowledge").upsert({"user_id": a, "track": "os", "level": "learning"}).execute()
    waited = time.monotonic() - start
    holder.join()
    assert waited > 1.5, waited


@needs_db
def test_a_plan_saved_during_a_confirm_waits_and_then_sees_the_new_level(stack):
    """nova_confirm_knowledge_level (proposal row -> lock) in one session, the checked save in the
    other: the save waits, then refuses (SP003). No deadlock."""
    svc, a, now = stack["svc"], stack["a"], stack["now"]
    pid = str(uuid.uuid4())
    svc.table("nova_unconfirmed_proposals").insert({
        "id": pid, "user_id": a, "turn_id": str(uuid.uuid4()), "proposal_type": "knowledge_level",
        "payload": {"track": "os", "level": "comfortable"}, "proposed_summary": "Comfortable with OS"}).execute()
    why = svc.table("nova_why_log").insert({"user_id": a, "entry_type": "one_off_override",
                                            "reasoning_summary": "test"}).execute().data[0]["id"]
    holder = _hold(f"SELECT public.nova_confirm_knowledge_level('{a}', '{pid}')", 3)
    start = time.monotonic()
    with pytest.raises(APIError) as err:
        svc.rpc("apply_study_plan_checked", {
            "p_user_id": a, "p_today": now.date().isoformat(), "p_until": (now.date() + timedelta(days=6)).isoformat(),
            "p_tasks": [], "p_why_log_id": why, "p_levels": {"os": None}, "p_allow_empty": True}).execute()
    waited = time.monotonic() - start
    holder.join()
    assert err.value.code == "SP003" and waited > 1.5, (err.value.code, waited)
    level = svc.table("student_knowledge").select("level").eq("user_id", a).execute().data
    assert level == [{"level": "comfortable"}]


@needs_db
def test_a_confirm_during_a_plan_save_waits_and_both_finish(stack):
    """The other order: the checked save holds the lock, a confirm arrives. No deadlock."""
    svc, a = stack["svc"], stack["a"]
    pid = str(uuid.uuid4())
    svc.table("nova_unconfirmed_proposals").insert({
        "id": pid, "user_id": a, "turn_id": str(uuid.uuid4()), "proposal_type": "knowledge_level",
        "payload": {"track": "os", "level": "learning"}, "proposed_summary": "Learning OS"}).execute()
    why = svc.table("nova_why_log").insert({"user_id": a, "entry_type": "one_off_override",
                                            "reasoning_summary": "test"}).execute().data[0]["id"]
    today: date = stack["now"].date()
    holder = _hold(
        f"SELECT public.apply_study_plan_checked('{a}', '{today}', '{today + timedelta(days=6)}', '[]', "
        f"'{why}', '{{\"os\": null}}', true)", 3)
    start = time.monotonic()
    result = svc.rpc("nova_confirm_knowledge_level", {"p_user_id": a, "p_proposal_id": pid}).execute().data
    waited = time.monotonic() - start
    holder.join()
    assert result == "confirmed" and waited > 1.5, (result, waited)
