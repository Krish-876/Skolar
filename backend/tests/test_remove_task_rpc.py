"""
RPC tests for `remove_task` (supabase/migrations/20261223100000_remove_task.sql),
against a TEMPORARY LOCAL Supabase stack.

Skipped unless all three are set, and refused unless the URL is on localhost:

    SKOLAR_LOCAL_SUPABASE_URL           e.g. http://127.0.0.1:55321
    SKOLAR_LOCAL_SUPABASE_SERVICE_KEY   service_role key of that stack
    SKOLAR_LOCAL_SUPABASE_ANON_KEY      anon key of that stack

The failure test also needs SKOLAR_LOCAL_SUPABASE_DB_CONTAINER, the name of
that stack's database container (e.g. supabase_db_<project id>): it adds a
temporary trigger there with psql through docker exec, and is skipped
without it.

Never reads .env. The throwaway stack is made the same way as for
test_study_planner_local_stack.py (a separate project id and ports, the repo's
migrations copied in, the service_role table grants added on that stack only).
Not run in CI - run manually:

    cd backend
    pytest tests/test_remove_task_rpc.py

Each test creates two auth users of its own (with their public.users rows)
and deletes them at the end, which cascades to their tasks and activity.
"""

from __future__ import annotations

import os
import subprocess  # noqa: S404 - see failing_progress_writes
import uuid
from datetime import date, datetime, timedelta, timezone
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

from nova.services.week_utils import week_start_for  # noqa: E402


@pytest.fixture
def service_client() -> Client:
    return create_client(URL, SERVICE_KEY)  # type: ignore[arg-type]


@pytest.fixture
def anon_client() -> Client:
    return create_client(URL, ANON_KEY)  # type: ignore[arg-type]


@pytest.fixture
def students(service_client: Client):
    """Two signed-in students (A and B) on the anon key, as the app is."""
    password = f"Pw-{uuid.uuid4()}"
    ids: list[str] = []
    clients: list[Client] = []
    try:
        for name in ("a", "b"):
            email = f"remove-{name}-{uuid.uuid4().hex[:10]}@example.test"
            user = service_client.auth.admin.create_user(
                {"email": email, "password": password, "email_confirm": True}
            ).user
            ids.append(str(user.id))
            service_client.table("users").insert({"id": str(user.id), "email": email}).execute()
            client = create_client(URL, ANON_KEY)  # type: ignore[arg-type]
            client.auth.sign_in_with_password({"email": email, "password": password})
            clients.append(client)
        yield clients[0], clients[1], ids[0], ids[1]
    finally:
        for uid in ids:
            try:
                service_client.auth.admin.delete_user(uid)  # cascades to public.users and their tasks
            except Exception:  # noqa: S110 - best-effort cleanup on a throwaway stack
                pass


def _seed_task(svc: Client, user_id: str, status: str = "pending", planned: date | None = None, **extra) -> dict:
    planned = planned or date.today()
    row = {
        "id": str(uuid.uuid4()),
        "user_id": user_id,
        "week_start": week_start_for(planned, 7).isoformat(),
        "planned_for": planned.isoformat(),
        "topic": "Mathematics",
        "title": "Revise integration",
        "timer_seconds": 1500,
        "priority": 1,
        "reason": "remove_task test",
        "status": status,
        **extra,
    }
    if status == "done":
        row["completed_at"] = datetime.now(timezone.utc).isoformat()
    return svc.table("tasks").insert(row).execute().data[0]


def _row(svc: Client, task_id: str) -> dict | None:
    rows = svc.table("tasks").select("*").eq("id", task_id).execute().data
    return rows[0] if rows else None


@pytest.mark.parametrize("status", ["pending", "missed"])
def test_own_task_becomes_dropped_and_is_kept(students, service_client: Client, status: str):
    client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id, status=status)

    result = client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute().data
    assert result == {"success": True, "status": "dropped", "topic": "not_requested"}

    row = _row(service_client, task["id"])
    assert row is not None, "remove_task must never delete the row"
    assert row["status"] == "dropped"
    assert row["completed_at"] is None
    # Nothing else about the task changes.
    for field in ("title", "topic", "planned_for", "week_start", "timer_seconds", "origin", "why_log_id"):
        assert row[field] == task[field]


def test_another_users_task_is_refused(students, service_client: Client):
    _client_a, client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id)

    with pytest.raises(APIError) as exc_info:
        client_b.rpc("remove_task", {"p_task_id": task["id"]}).execute()
    assert exc_info.value.code == "42501"
    assert _row(service_client, task["id"])["status"] == "pending"


def test_unknown_task_is_refused_like_another_users(students):
    client_a, _client_b, _user_a_id, _user_b_id = students
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("remove_task", {"p_task_id": str(uuid.uuid4())}).execute()
    assert exc_info.value.code == "42501"


def test_done_task_is_refused_and_kept(students, service_client: Client):
    client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id, status="done")

    with pytest.raises(APIError) as exc_info:
        client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute()
    assert exc_info.value.code == "TK001"
    row = _row(service_client, task["id"])
    assert row["status"] == "done"
    assert row["completed_at"] is not None


def test_repeated_call_succeeds_and_changes_nothing(students, service_client: Client):
    client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id)

    first = client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute().data
    after_first = _row(service_client, task["id"])
    second = client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute().data
    after_second = _row(service_client, task["id"])

    assert first["status"] == "dropped"
    assert second == {"success": True, "status": "already_dropped", "topic": "not_requested"}
    assert after_second == after_first  # updated_at included: no write at all


def test_anon_cannot_execute_remove_task(students, service_client: Client, anon_client: Client):
    _client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id)

    with pytest.raises(APIError) as exc_info:
        anon_client.rpc("remove_task", {"p_task_id": task["id"]}).execute()
    # EXECUTE revoked from anon: "permission denied for function".
    assert exc_info.value.code == "42501"
    assert _row(service_client, task["id"])["status"] == "pending"


def test_service_role_has_no_grant(students, service_client: Client):
    _client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id)

    with pytest.raises(APIError) as exc_info:
        service_client.rpc("remove_task", {"p_task_id": task["id"]}).execute()
    assert exc_info.value.code == "42501"
    assert _row(service_client, task["id"])["status"] == "pending"


def _week_counts(client: Client, week_start: date) -> tuple[int, int]:
    """The app's own query (dashboard_supabase_datasource.dart _weekTaskCounts),
    run as the student through RLS: (planned, completed)."""
    rows = (
        client.table("tasks")
        .select("status")
        .gte("planned_for", week_start.isoformat())
        .lte("planned_for", (week_start + timedelta(days=6)).isoformat())
        .neq("status", "dropped")
        .execute()
        .data
    )
    return len(rows), sum(1 for r in rows if r["status"] == "done")


def test_removed_task_no_longer_counts_in_the_week(students, service_client: Client):
    client_a, _client_b, user_a_id, _user_b_id = students
    today = date.today()
    week_start = week_start_for(today, 7)
    keep = _seed_task(service_client, user_a_id)
    done = _seed_task(service_client, user_a_id, status="done")
    removed = _seed_task(service_client, user_a_id)

    assert _week_counts(client_a, week_start) == (3, 1)

    client_a.rpc("remove_task", {"p_task_id": removed["id"]}).execute()

    assert _week_counts(client_a, week_start) == (2, 1)
    # Today's list (the app's getPlan query) no longer has it either.
    todays = (
        client_a.table("tasks")
        .select("id")
        .eq("planned_for", today.isoformat())
        .neq("status", "dropped")
        .execute()
        .data
    )
    assert {r["id"] for r in todays} == {keep["id"], done["id"]}


def test_removed_task_cannot_be_completed(students, service_client: Client):
    """complete_task on a removed task gets TK003, which the app now explains
    as "This task was removed from your plan." """
    client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id)
    client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute()

    started = datetime.now(timezone.utc) - timedelta(seconds=1600)
    with pytest.raises(APIError) as exc_info:
        client_a.rpc(
            "complete_task",
            {
                "p_task_id": task["id"],
                "p_client_id": str(uuid.uuid4()),
                "p_duration_seconds": 1500,
                "p_completed_on": date.today().isoformat(),
                "p_started_at": started.isoformat(),
            },
        ).execute()
    assert exc_info.value.code == "TK003"


# ---------------------------------------------------------------------------
# p_skip_topic: "Skip this topic" in the same call and the same transaction.
# ---------------------------------------------------------------------------


@pytest.fixture
def topics(service_client: Client):
    """Makes base topics under a track of their own; deletes them at the end
    (base topics have no owner, so deleting the users does not remove them)."""
    tag = f"remove-task-{uuid.uuid4().hex[:10]}"

    def make(*, active: bool = True) -> str:
        row = {
            "scope": "base",
            "track": tag,
            "name": f"topic {uuid.uuid4().hex[:6]}",
            "est_minutes": 60,
            "is_active": active,
        }
        return service_client.table("study_topics").insert(row).execute().data[0]["id"]

    yield make
    service_client.table("study_topics").delete().eq("track", tag).execute()


def _progress(svc: Client, user_id: str, topic_id: str) -> dict | None:
    rows = svc.table("study_progress").select("*").eq("user_id", user_id).eq("study_topic_id", topic_id).execute().data
    return rows[0] if rows else None


def _set_progress(svc: Client, user_id: str, topic_id: str, status: str) -> dict:
    row = {"user_id": user_id, "study_topic_id": topic_id, "status": status}
    return svc.table("study_progress").insert(row).execute().data[0]


def _events(client: Client, topic_id: str) -> list[dict]:
    return (
        client.table("study_progress_events")
        .select("old_status,new_status,counter_delta")
        .eq("study_topic_id", topic_id)
        .order("id")
        .execute()
        .data
    )


def _skip(client: Client, task_id: str) -> dict:
    return client.rpc("remove_task", {"p_task_id": task_id, "p_skip_topic": True}).execute().data


def test_skip_topic_removes_the_task_and_skips_the_topic(students, service_client: Client, topics):
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    _set_progress(service_client, user_a_id, topic, "in_progress")
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")

    result = _skip(client_a, task["id"])

    assert result == {"success": True, "status": "dropped", "topic": "skipped"}
    assert _row(service_client, task["id"])["status"] == "dropped"
    assert _progress(service_client, user_a_id, topic)["status"] == "skipped"


def test_skip_topic_inserts_progress_when_there_is_no_row(students, service_client: Client, topics):
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")
    assert _progress(service_client, user_a_id, topic) is None

    result = _skip(client_a, task["id"])

    assert result["topic"] == "skipped"
    progress = _progress(service_client, user_a_id, topic)
    assert progress is not None
    assert progress["status"] == "skipped"
    assert progress["counter_done"] == 0


def test_skip_topic_keeps_a_done_topic_done(students, service_client: Client, topics):
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    before = _set_progress(service_client, user_a_id, topic, "done")
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")

    result = _skip(client_a, task["id"])

    assert result == {"success": True, "status": "dropped", "topic": "already_done"}
    assert _row(service_client, task["id"])["status"] == "dropped"
    # Not written at all: updated_at is unchanged too.
    assert _progress(service_client, user_a_id, topic) == before
    assert _events(client_a, topic) == [{"old_status": None, "new_status": "done", "counter_delta": 0}]


def test_skip_topic_with_no_linked_topic_only_removes_the_task(students, service_client: Client):
    client_a, _client_b, user_a_id, _user_b_id = students
    task = _seed_task(service_client, user_a_id, origin="nova")

    result = _skip(client_a, task["id"])

    assert result == {"success": True, "status": "dropped", "topic": "none"}
    assert _row(service_client, task["id"])["status"] == "dropped"
    assert service_client.table("study_progress").select("*").eq("user_id", user_a_id).execute().data == []


def test_without_skip_topic_the_topic_is_left_alone(students, service_client: Client, topics):
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")

    result = client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute().data

    assert result == {"success": True, "status": "dropped", "topic": "not_requested"}
    assert _progress(service_client, user_a_id, topic) is None


def test_retry_after_the_task_was_dropped_still_skips_the_topic(students, service_client: Client, topics):
    """A retry of a call whose reply was lost, or a skip after "Remove just
    this task": the task is already dropped, and the topic is still skipped."""
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")
    client_a.rpc("remove_task", {"p_task_id": task["id"]}).execute()

    first = _skip(client_a, task["id"])
    second = _skip(client_a, task["id"])

    assert first == {"success": True, "status": "already_dropped", "topic": "skipped"}
    assert second == {"success": True, "status": "already_dropped", "topic": "skipped"}
    assert _progress(service_client, user_a_id, topic)["status"] == "skipped"
    # The repeated skip changed nothing: one event only.
    assert _events(client_a, topic) == [{"old_status": None, "new_status": "skipped", "counter_delta": 0}]


def test_skip_topic_on_another_users_task_changes_nothing(students, service_client: Client, topics):
    _client_a, client_b, user_a_id, user_b_id = students
    topic = topics()
    before = _set_progress(service_client, user_a_id, topic, "in_progress")
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")

    with pytest.raises(APIError) as exc_info:
        _skip(client_b, task["id"])

    assert exc_info.value.code == "42501"
    assert _row(service_client, task["id"])["status"] == "pending"
    assert _progress(service_client, user_a_id, topic) == before
    assert _progress(service_client, user_b_id, topic) is None


def test_skip_topic_on_a_topic_the_student_cannot_see_still_removes_the_task(students, service_client: Client, topics):
    """The topic was deactivated after it was planned: the student is not
    blocked. The task is removed and nothing is written for the topic."""
    client_a, _client_b, user_a_id, _user_b_id = students
    hidden = topics()
    hidden_with_row = topics()
    before = _set_progress(service_client, user_a_id, hidden_with_row, "in_progress")
    task_1 = _seed_task(service_client, user_a_id, study_topic_id=hidden, origin="nova")
    task_2 = _seed_task(service_client, user_a_id, study_topic_id=hidden_with_row, origin="nova")
    service_client.table("study_topics").update({"is_active": False}).in_("id", [hidden, hidden_with_row]).execute()

    first = _skip(client_a, task_1["id"])
    second = _skip(client_a, task_2["id"])

    assert first == {"success": True, "status": "dropped", "topic": "unavailable"}
    assert second == {"success": True, "status": "dropped", "topic": "unavailable"}
    assert _row(service_client, task_1["id"])["status"] == "dropped"
    assert _row(service_client, task_2["id"])["status"] == "dropped"
    assert _progress(service_client, user_a_id, hidden) is None
    assert _progress(service_client, user_a_id, hidden_with_row) == before


@pytest.fixture
def failing_progress_writes():
    """Makes every study_progress write of one user fail, with a temporary
    trigger on the test stack, and removes it at the end. Needs the stack's
    database container (psql through docker exec; PostgREST cannot run DDL)."""
    container = os.getenv("SKOLAR_LOCAL_SUPABASE_DB_CONTAINER")
    if not container:
        pytest.skip("SKOLAR_LOCAL_SUPABASE_DB_CONTAINER not set: no way to add a temporary trigger.")
    if not container.startswith("supabase_db_") or container == "supabase_db_Skolar":
        pytest.skip("SKOLAR_LOCAL_SUPABASE_DB_CONTAINER must be a temporary stack's database container.")
    name = f"remove_task_test_fail_{uuid.uuid4().hex[:10]}"

    def psql(sql: str) -> None:
        subprocess.run(  # noqa: S603 - fixed argv, local test stack only
            ["docker", "exec", "-i", container, "psql", "-U", "postgres", "-d", "postgres", "-v", "ON_ERROR_STOP=1"],  # noqa: S607
            input=sql,
            text=True,
            check=True,
            capture_output=True,
        )

    def fail_for(user_id: str) -> None:
        uuid.UUID(user_id)  # only a uuid goes into the SQL below
        psql(
            f"""
            CREATE FUNCTION public.{name}() RETURNS trigger LANGUAGE plpgsql AS $f$
            BEGIN
                RAISE EXCEPTION 'forced failure for the remove_task test' USING ERRCODE = 'XX000';
            END;
            $f$;
            CREATE TRIGGER {name} BEFORE INSERT OR UPDATE ON public.study_progress
                FOR EACH ROW WHEN (NEW.user_id = '{user_id}'::uuid) EXECUTE FUNCTION public.{name}();
            """
        )

    yield fail_for
    psql(f"DROP TRIGGER IF EXISTS {name} ON public.study_progress; DROP FUNCTION IF EXISTS public.{name}();")


def test_a_failed_skip_leaves_the_task_and_the_topic_unchanged(
    students, service_client: Client, topics, failing_progress_writes
):
    """The progress write fails after the task was already updated in the
    same call: that update is rolled back too, and nothing changes."""
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    before = _set_progress(service_client, user_a_id, topic, "in_progress")
    task = _seed_task(service_client, user_a_id, study_topic_id=topic, origin="nova")
    failing_progress_writes(user_a_id)

    with pytest.raises(APIError) as exc_info:
        _skip(client_a, task["id"])

    assert exc_info.value.code == "XX000"
    assert _row(service_client, task["id"]) == task
    assert _progress(service_client, user_a_id, topic) == before
    assert len(_events(client_a, topic)) == 1  # only the seeded row's


def test_skip_topic_is_recorded_in_study_progress_events(students, service_client: Client, topics):
    client_a, _client_b, user_a_id, _user_b_id = students
    existing = topics()
    fresh = topics()
    _set_progress(service_client, user_a_id, existing, "todo")
    task_1 = _seed_task(service_client, user_a_id, study_topic_id=existing, origin="nova")
    task_2 = _seed_task(service_client, user_a_id, study_topic_id=fresh, origin="nova")

    _skip(client_a, task_1["id"])
    _skip(client_a, task_2["id"])

    assert _events(client_a, existing) == [
        {"old_status": None, "new_status": "todo", "counter_delta": 0},
        {"old_status": "todo", "new_status": "skipped", "counter_delta": 0},
    ]
    assert _events(client_a, fresh) == [{"old_status": None, "new_status": "skipped", "counter_delta": 0}]


def test_skip_topic_on_a_done_task_changes_nothing(students, service_client: Client, topics):
    client_a, _client_b, user_a_id, _user_b_id = students
    topic = topics()
    task = _seed_task(service_client, user_a_id, status="done", study_topic_id=topic, origin="nova")

    with pytest.raises(APIError) as exc_info:
        _skip(client_a, task["id"])

    assert exc_info.value.code == "TK001"
    assert _progress(service_client, user_a_id, topic) is None
