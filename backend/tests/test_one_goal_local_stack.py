"""Opt-in: the one goal record (career_units.weekly_minutes) against a TEMPORARY LOCAL Supabase stack.

Checks, through the real PostgREST API:
  * the planner's embedded career_units read (users -> career_units by career_units_user_id_fkey),
    while student_gates and staleness_tracker rows link the same student to the same goal;
  * only confirmed, unpaused goals with weekly minutes reserve time;
  * Nova's facts and get_nova_triggers see a goal the student added in the app;
  * Nova confirming an interest that is already a goal keeps its weekly_minutes;
  * what a signed-in student may do with career_units and student_gates, and that anon may not.

Skipped unless the same variables as test_study_planner_local_stack.py are set (see that file for
how to make the throwaway stack), and refused unless the URL is on localhost:

    SKOLAR_LOCAL_SUPABASE_URL / SKOLAR_LOCAL_SUPABASE_SERVICE_KEY / SKOLAR_LOCAL_SUPABASE_ANON_KEY

Never reads .env. The test creates two auth users and deletes them at the end.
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

from postgrest.exceptions import APIError  # noqa: E402
from supabase import Client, create_client  # noqa: E402

from nova.schemas.proposals import RawProposedFact  # noqa: E402
from nova.services import study_planner_service as sps  # noqa: E402
from nova.services.facts_service import get_facts_snapshot  # noqa: E402
from nova.services.proposals_service import confirm_proposal, create_proposals  # noqa: E402

IST = timezone(timedelta(hours=5, minutes=30))


def _student(svc: Client, tag: str) -> dict:
    email, password = f"{tag}-{uuid.uuid4().hex[:8]}@example.test", f"Pw-{uuid.uuid4()}"
    uid = str(svc.auth.admin.create_user({"email": email, "password": password, "email_confirm": True}).user.id)
    svc.table("users").insert({"id": uid, "email": email}).execute()
    signer = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    token = signer.auth.sign_in_with_password({"email": email, "password": password}).session.access_token
    db = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    db.postgrest.auth(token)  # PostgREST as this student (RLS applies)
    return {"id": uid, "db": db}


@pytest.fixture
def stack():
    svc: Client = create_client(URL, SERVICE_KEY)  # type: ignore[arg-type]
    users: list[dict] = []
    try:
        a, b = _student(svc, "goal-a"), _student(svc, "goal-b")
        users += [a, b]
        yield {"svc": svc, "a": a, "b": b}
    finally:
        for u in users:
            try:
                svc.auth.admin.delete_user(u["id"])  # cascades to public.users and everything of theirs
            except Exception:  # noqa: S110 - best-effort cleanup on a throwaway stack
                pass


def _code(excinfo: pytest.ExceptionInfo[APIError]) -> str | None:
    return excinfo.value.code


def test_one_goal_record(stack):
    svc, a, b = stack["svc"], stack["a"], stack["b"]
    me, student = a["id"], a["db"]

    # --- the student, in the app (RLS) ---
    research = student.table("career_units").insert(
        {"user_id": me, "name": "Research", "weekly_minutes": 180,
         "confirmed_at": datetime.now(timezone.utc).isoformat(), "source": "student"}
    ).execute().data[0]
    oss = student.table("career_units").insert(
        {"user_id": me, "name": "Open source", "weekly_minutes": 120,
         "confirmed_at": datetime.now(timezone.utc).isoformat(), "source": "student"}
    ).execute().data[0]
    student.table("career_units").update({"paused_at": datetime.now(timezone.utc).isoformat()}).eq(
        "id", oss["id"]).execute()
    with pytest.raises(APIError) as dup:
        student.table("career_units").insert(
            {"user_id": me, "name": " research ", "weekly_minutes": 60, "source": "student"}).execute()
    assert _code(dup) == "23505"
    with pytest.raises(APIError) as clash:
        student.table("career_units").update({"name": "RESEARCH"}).eq("id", oss["id"]).execute()
    assert _code(clash) == "23505"
    with pytest.raises(APIError) as delete:
        student.table("career_units").delete().eq("id", oss["id"]).execute()
    assert _code(delete) == "42501"

    # Other rows: a Nova interest (no weekly time), an unconfirmed goal, the other student's goal.
    svc.table("career_units").insert([
        {"user_id": me, "name": "Backend roles", "confirmed_at": datetime.now(timezone.utc).isoformat()},
        {"user_id": me, "name": "Draft", "weekly_minutes": 60},
    ]).execute()
    theirs = svc.table("career_units").insert(
        {"user_id": b["id"], "name": "Research", "weekly_minutes": 300,
         "confirmed_at": datetime.now(timezone.utc).isoformat(), "source": "student"}
    ).execute().data[0]

    # Tables that link to both users and career_units, for the same student and goal.
    student.table("student_gates").insert(
        {"title": "Paper deadline", "kind": "proposal",
         "due_date": (datetime.now(IST).date() + timedelta(days=30)).isoformat(),
         "career_unit_id": research["id"]}).execute()
    svc.table("staleness_tracker").insert({"user_id": me, "career_unit_id": research["id"]}).execute()
    with pytest.raises(APIError) as foreign:
        student.table("student_gates").insert(
            {"title": "Not mine", "kind": "form", "due_date": "2027-03-01", "career_unit_id": theirs["id"]}).execute()
    assert _code(foreign) == "23503"

    # --- the planner's embedded read ---
    today = datetime.now(IST).date()
    raw = sps.load_plan_data(svc, me, today)
    assert raw.profile is not None
    embedded = raw.profile["career_units"]
    assert {r["name"] for r in embedded} == {"Research", "Open source", "Backend roles", "Draft"}
    assert all(r["user_id"] == me for r in embedded)
    assert sps.student_goals(raw.profile, me) == [sps.Goal(research["id"], "Research", 180)]

    svc.table("nova_config").upsert(
        {"user_id": me, "key": "capacity_hour_mapping",
         "value": {"hours": None, "minutes_by_weekday": {str(d): 60 for d in range(1, 8)}}},
        on_conflict="user_id,key",
    ).execute()
    local_now = datetime.now(IST).replace(hour=9, minute=0, second=0, microsecond=0)
    body = sps.plan_week(svc, me, local_now, str(uuid.uuid4()), True)
    titles = {x["title"] for items in body["days"].values() for x in items}
    assert "Research" in titles
    assert not titles & {"Open source", "Draft", "Backend roles"}

    # --- Nova's facts and triggers see the app goal ---
    facts = get_facts_snapshot(svc, me)
    by_name = {r["name"]: r for r in facts.career_units}
    assert set(by_name) == {"Research", "Backend roles"}  # paused and unconfirmed are left out
    assert by_name["Research"]["weekly_minutes"] == 180
    triggers = svc.rpc("get_nova_triggers", {"p_user_id": me}).execute().data
    assert any(t["trigger_reason"] == "career_unit_new" and t["unit_id"] == research["id"]
               and t["detail"]["source"] == "student" for t in triggers)

    # --- Nova confirms an interest that is already a goal: same row, minutes kept ---
    proposal = create_proposals(svc, me, str(uuid.uuid4()), [RawProposedFact(kind="career_unit", text="research",
                                                                       description="Lab work")],
                                facts.model_dump())[0]
    resolved = confirm_proposal(svc, me, proposal.id)
    assert resolved.resulting_row_id == research["id"]
    row = svc.table("career_units").select("weekly_minutes, description, paused_at").eq(
        "id", research["id"]).execute().data[0]
    assert row == {"weekly_minutes": 180, "description": "Lab work", "paused_at": None}

    # --- the student sees only their own goals; anon sees nothing ---
    mine = student.table("career_units").select("id").execute().data
    assert theirs["id"] not in {r["id"] for r in mine}
    anon = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    with pytest.raises(APIError) as no_anon:
        anon.table("career_units").select("id").execute()
    assert _code(no_anon) == "42501"
