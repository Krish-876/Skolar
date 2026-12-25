"""Opt-in: the weekly study planner against a TEMPORARY LOCAL Supabase stack.

Plans a week through the real PostgREST filters and apply_study_plan, completes a task through
complete_task as the signed-in student, and replans. Skipped unless all three are set, and refused
unless the URL is on localhost:

    SKOLAR_LOCAL_SUPABASE_URL           e.g. http://127.0.0.1:55321
    SKOLAR_LOCAL_SUPABASE_SERVICE_KEY   service_role key of that stack
    SKOLAR_LOCAL_SUPABASE_ANON_KEY      anon key of that stack

Never reads .env. To make a throwaway stack (a separate project id and ports, so an existing local
stack is left alone):

    supabase init                       # in an empty temp folder
    # set project_id and move the [api]/[db] ports in supabase/config.toml
    cp <repo>/supabase/migrations/*.sql supabase/migrations/
    supabase start
    # The baseline migration is a dump without GRANTs. A hosted project gives service_role its
    # default table grants; a fresh local stack does not, so add them (temp stack only), keeping
    # study_progress_events read-only as its migration intends:
    #   GRANT ALL ON <every public table except study_progress_events> TO service_role;
    #   GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO service_role;
    supabase status -o env              # API_URL, SERVICE_ROLE_KEY, ANON_KEY
    cd <repo>/backend && pytest tests/test_study_planner_local_stack.py
    supabase stop --no-backup           # in the temp folder

The test creates its own auth user, institution, campuses, subject and topics, and deletes them
at the end.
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

from supabase import Client, create_client  # noqa: E402

from nova.services.study_planner_service import plan_week  # noqa: E402

IST = timezone(timedelta(hours=5, minutes=30))


@pytest.fixture
def stack():
    svc: Client = create_client(URL, SERVICE_KEY)  # type: ignore[arg-type]
    tag = f"plan-{uuid.uuid4().hex[:10]}"
    email, password = f"{tag}@example.test", f"Pw-{uuid.uuid4()}"
    user = svc.auth.admin.create_user({"email": email, "password": password, "email_confirm": True}).user
    uid = str(user.id)
    other = svc.auth.admin.create_user(
        {"email": f"o-{email}", "password": password, "email_confirm": True}
    ).user
    other_id = str(other.id)
    institution_id = None
    try:
        local_now = datetime.now(IST).replace(hour=9, minute=0, second=0, microsecond=0)
        today = local_now.date()

        def ins(table: str, row: dict) -> dict:
            return svc.table(table).insert(row).execute().data[0]

        institution_id = ins("institutions", {"name": tag, "short_name": tag})["id"]
        campus = ins("campuses", {"institution_id": institution_id, "name": tag, "short_name": f"{tag}-a"})["id"]
        far = ins("campuses", {"institution_id": institution_id, "name": tag, "short_name": f"{tag}-b"})["id"]
        ins("users", {"id": uid, "email": email, "campus_id": campus})
        ins("users", {"id": other_id, "email": f"o-{email}", "campus_id": far})
        subject = ins("subjects", {"institution_id": institution_id, "name": "Data Structures", "short_name": "DSA",
                                   "academic_year": 2, "campus_id": campus})["id"]
        other_subject = ins("subjects", {"institution_id": institution_id, "name": "Other", "short_name": "OTH",
                                         "academic_year": 2, "campus_id": campus})["id"]
        # The open semester started a month ago; user_subjects.semester references it.
        label = "2026-S1"  # any label: the dates decide whether the semester has started
        ins("student_semesters", {"user_id": uid, "label": label, "year_of_study": 2, "semester": 1,
                                  "starts_on": (today - timedelta(days=30)).isoformat(),
                                  "ends_on": (today + timedelta(days=90)).isoformat()})
        us = ins("user_subjects", {"user_id": uid, "subject_id": subject, "semester": label})["id"]
        ins("user_subject_exams", {"user_subject_id": us, "exam_type": "quiz1",
                                   "exam_date": (today + timedelta(days=5)).isoformat()})
        svc.table("nova_config").upsert(
            {"user_id": uid, "key": "capacity_hour_mapping",
             "value": {"hours": None, "minutes_by_weekday": {str(d): 60 for d in range(1, 8)}}},
            on_conflict="user_id,key",
        ).execute()

        base = ins("study_topics", {"scope": "base", "subject_id": subject, "name": "Arrays", "est_minutes": 90,
                                    "exam_type": "quiz1", "sort_order": 1})["id"]
        own = ins("study_topics", {"scope": "student", "user_id": uid, "subject_id": subject, "name": "Heaps",
                                   "est_minutes": 60, "sort_order": 2})["id"]
        svc.table("study_topic_prereqs").insert({"topic_id": own, "prereq_id": base}).execute()
        hidden = [
            ins("study_topics", {"scope": "college", "campus_id": far, "subject_id": subject, "name": "Far campus",
                                 "est_minutes": 60})["id"],
            ins("study_topics", {"scope": "base", "subject_id": other_subject, "name": "Not enrolled",
                                 "est_minutes": 60})["id"],
            ins("study_topics", {"scope": "student", "user_id": other_id, "subject_id": subject,
                                 "name": "Someone else's", "est_minutes": 60})["id"],
            ins("study_topics", {"scope": "base", "subject_id": subject, "name": "Inactive", "est_minutes": 60,
                                 "is_active": False})["id"],
        ]
        tomorrow = (today + timedelta(days=1)).isoformat()
        student_task = ins("tasks", {"user_id": uid, "week_start": tomorrow, "planned_for": tomorrow,
                                     "topic": "Lab", "title": "Lab report", "timer_seconds": 1800, "priority": 1,
                                     "reason": "mine"})
        yield {"svc": svc, "uid": uid, "email": email, "password": password, "now": local_now, "today": today,
               "base": base, "own": own, "hidden": hidden, "student_task": student_task}
    finally:
        for u in (uid, other_id):
            try:
                svc.auth.admin.delete_user(u)  # cascades to public.users and everything of theirs
            except Exception:  # noqa: S110 - best-effort cleanup on a throwaway stack
                pass
        if institution_id:
            svc.table("institutions").delete().eq("id", institution_id).execute()


class _Counting:
    """Counts the requests the planner makes: one per table() / rpc() chain executed."""

    def __init__(self, client: Client):
        self.client, self.reads, self.writes = client, 0, []

    def table(self, name: str):
        outer = self
        builder = self.client.table(name)

        class _Wrap:
            def __init__(self, inner, op="select"):
                self.inner, self.op = inner, op

            def __getattr__(self, attr):
                fn = getattr(self.inner, attr)

                def call(*a, **k):
                    out = fn(*a, **k)
                    if attr == "execute":
                        if self.op == "select":
                            outer.reads += 1
                        else:
                            outer.writes.append((name, self.op))
                        return out
                    return _Wrap(out, attr if attr in ("insert", "update", "delete", "upsert") else self.op)

                return call

        return _Wrap(builder)

    def rpc(self, name: str, params: dict):
        self.writes.append((name, "rpc"))
        return self.client.rpc(name, params)


def _tasks(svc: Client, uid: str) -> dict[str, dict]:
    rows = svc.table("tasks").select("*").eq("user_id", uid).execute().data
    return {r["id"]: r for r in rows}


def _why_logs(svc: Client, uid: str) -> int:
    return len(svc.table("nova_why_log").select("id").eq("user_id", uid).execute().data)


def test_plan_complete_and_replan(stack):
    svc, uid, now, today = stack["svc"], stack["uid"], stack["now"], stack["today"]

    counting = _Counting(svc)
    first = plan_week(counting, uid, now, str(uuid.uuid4()), dry_run=False)
    assert counting.reads == 5, counting.reads  # users, nova_config, study_topics, tasks, activity_log
    assert counting.writes == [("nova_why_log", "insert"), ("apply_study_plan", "rpc")]
    assert first["status"] in ("on_track", "at_risk"), first
    assert first["saved"]
    planned = [t for d in first["days"].values() for t in d if t["source"] == "nova"]
    assert {t["study_topic_id"] for t in planned} == {stack["base"], stack["own"]}
    assert not {t["study_topic_id"] for t in planned} & set(stack["hidden"])
    assert sum(t["minutes"] for t in planned if t["study_topic_id"] == stack["base"]) == 90
    # Heaps needs Arrays first.
    first_heaps = min(t["day"] for t in planned if t["study_topic_id"] == stack["own"])
    last_arrays = max(t["day"] for t in planned if t["study_topic_id"] == stack["base"])
    assert first_heaps >= last_arrays

    db = _tasks(svc, uid)
    for t in planned:
        row = db[t["id"]]
        assert row["origin"] == "nova" and row["status"] == "pending" and row["planned_for"] == t["day"]
        assert row["why_log_id"] == first["why_log_id"]
    assert db[stack["student_task"]["id"]]["origin"] == "student"
    assert db[stack["student_task"]["id"]]["status"] == "pending"

    # Same request again: nothing changes, nothing is written.
    logs = _why_logs(svc, uid)
    repeat = plan_week(svc, uid, now, str(uuid.uuid4()), dry_run=False)
    assert not repeat["saved"] and _why_logs(svc, uid) == logs
    assert [t["id"] for d in repeat["days"].values() for t in d] == [t["id"] for d in first["days"].values() for t in d]

    # dry_run writes nothing.
    before = _tasks(svc, uid)
    plan_week(svc, uid, now, str(uuid.uuid4()), dry_run=True)
    assert _tasks(svc, uid) == before and _why_logs(svc, uid) == logs

    # The student completes today's first planned task.
    todays = [t for t in first["days"][today.isoformat()] if t["source"] == "nova"]
    assert todays
    done = todays[0]
    timer = before[done["id"]]["timer_seconds"]
    student = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
    student.auth.sign_in_with_password({"email": stack["email"], "password": stack["password"]})
    started = datetime.now(timezone.utc) - timedelta(seconds=timer + 60)
    student.rpc("complete_task", {
        "p_task_id": done["id"], "p_client_id": str(uuid.uuid4()), "p_duration_seconds": timer,
        "p_completed_on": today.isoformat(), "p_started_at": started.isoformat(),
    }).execute()
    assert _tasks(svc, uid)[done["id"]]["status"] == "done"

    second = plan_week(svc, uid, now, str(uuid.uuid4()), dry_run=False)
    ids = [t["id"] for d in second["days"].values() for t in d]
    assert done["id"] not in ids
    # The focused minutes count for the topic: the total still to do went down by the task's length.
    remaining_first = sum(t["minutes"] for t in planned)
    remaining_second = sum(t["minutes"] for d in second["days"].values() for t in d if t["source"] == "nova")
    assert remaining_second == remaining_first - done["minutes"]
    after = _tasks(svc, uid)
    assert after[done["id"]]["status"] == "done"
    assert all(after[i]["status"] == "pending" for i in ids)
