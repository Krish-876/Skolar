"""
RPC tests for the sanity rules in `complete_task`
(supabase/migrations/20261221110000_task_completion_timing.sql).

The timer runs on the device; complete_task receives `p_started_at` and the
measured duration and rejects (TK005) a start time that is more than 5 minutes
in the future or older than 7 days, a duration below the task's timer, and a
session that overlaps another session of the same user that recorded a start. The logged
duration is capped at twice the task's timer.

Same shape and setup as test_tasks_rls.py: rows are seeded with the
service-role client, a real student client calls the RPC, and everything the
tests create is deleted by id. Needs two real Supabase Auth accounts
(TEST_STUDENT_A_EMAIL / TEST_STUDENT_B_EMAIL) and the migration applied; run
against a disposable project only. Not run in CI:

    cd backend
    pytest tests/test_complete_task_guards.py

Task timers in blocks (20270105090000_timer_blocks.sql) add log_task_block
(one activity_log row per block, on the block's own day) and p_segments; the
block tests at the end call them through PostgREST as a client does. The full
set of rules is in scripts/test_timer_blocks.sql.

These tests use the real clock, so they pick start times far enough apart
(hours) that one test's session can never overlap another's, and they cannot
pin an exact boundary such as "started exactly 5 minutes ahead". The boundary
cases were checked at SQL level inside one transaction (where now() is fixed)
on a scratch Postgres.
"""

import os
import uuid
from datetime import date, datetime, timedelta, timezone

import pytest
from dotenv import load_dotenv
from postgrest.exceptions import APIError
from supabase import Client, create_client

load_dotenv()

SUPABASE_URL = os.getenv("SUPABASE_URL")
SUPABASE_KEY = os.getenv("SUPABASE_KEY")

STUDENT_A_EMAIL = os.getenv("TEST_STUDENT_A_EMAIL", "student_a@test.com")
STUDENT_A_PASSWORD = os.getenv("TEST_STUDENT_A_PASSWORD", "TestPassword123!")
STUDENT_B_EMAIL = os.getenv("TEST_STUDENT_B_EMAIL", "student_b@test.com")
STUDENT_B_PASSWORD = os.getenv("TEST_STUDENT_B_PASSWORD", "TestPassword123!")

TIMER = 1500

if not SUPABASE_URL or not SUPABASE_KEY:
    pytest.skip("Supabase environment variables not set. Skipping complete_task guard tests.", allow_module_level=True)


@pytest.fixture
def service_client() -> Client:
    return create_client(SUPABASE_URL, SUPABASE_KEY)


@pytest.fixture
def authenticated_clients():
    client_a = create_client(SUPABASE_URL, SUPABASE_KEY)
    client_b = create_client(SUPABASE_URL, SUPABASE_KEY)
    try:
        session_a = client_a.auth.sign_in_with_password(
            {"email": STUDENT_A_EMAIL, "password": STUDENT_A_PASSWORD}
        )
        session_b = client_b.auth.sign_in_with_password(
            {"email": STUDENT_B_EMAIL, "password": STUDENT_B_PASSWORD}
        )
        return client_a, client_b, session_a.user.id, session_b.user.id
    except Exception as e:
        pytest.skip(f"Test user authentication unavailable: {e}")


@pytest.fixture
def seeded(service_client: Client):
    """seed(user_id, ...) -> task id. Tasks and every activity_log id in
    `seeded.logged` are deleted on teardown, each one attempted."""
    task_ids: list[str] = []
    log_ids: list[str] = []

    def _seed(user_id: str, *, status: str = "pending") -> str:
        today = date.today().isoformat()
        row = {
            "id": str(uuid.uuid4()),
            "user_id": user_id,
            "week_start": today,
            "planned_for": today,
            "topic": "Mathematics",
            "title": "complete_task guard test",
            "timer_seconds": TIMER,
            "priority": 1,
            "reason": "Test reasoning",
            "status": status,
        }
        if status == "done":
            row["completed_at"] = today + "T00:00:00Z"
        res = service_client.table("tasks").insert(row).execute()
        assert res.data, f"Seeding failed: {res}"
        task_ids.append(res.data[0]["id"])
        return res.data[0]["id"]

    _seed.logged = log_ids  # type: ignore[attr-defined]
    yield _seed

    errors: list[Exception] = []
    for task_id in task_ids:
        # Block rows have their own ids; deleting the task would only null
        # their task_id.
        try:
            service_client.table("activity_log").delete().eq("task_id", task_id).execute()
        except Exception as e:  # noqa: BLE001
            errors.append(e)
    for log_id in log_ids:
        try:
            service_client.table("activity_log").delete().eq("id", log_id).execute()
        except Exception as e:  # noqa: BLE001 - keep cleaning the rest
            errors.append(e)
    for task_id in task_ids:
        try:
            service_client.table("tasks").delete().eq("id", task_id).execute()
        except Exception as e:  # noqa: BLE001
            errors.append(e)
    if errors:
        raise errors[0]


def _at(seconds_from_now: float) -> str:
    return (datetime.now(timezone.utc) + timedelta(seconds=seconds_from_now)).isoformat()


def _complete(
    client: Client,
    task_id: str,
    *,
    started: float,
    duration: int = TIMER,
    client_id: str | None = None,
    logged: list[str] | None = None,
):
    """Call complete_task with a start time `started` seconds from now
    (negative = in the past). Registers the activity row for cleanup."""
    client_id = client_id or str(uuid.uuid4())
    if logged is not None:
        logged.append(client_id)
    return client.rpc(
        "complete_task",
        {
            "p_task_id": task_id,
            "p_client_id": client_id,
            "p_duration_seconds": duration,
            "p_completed_on": date.today().isoformat(),
            "p_started_at": _at(started),
        },
    ).execute()


def _segments(*blocks: tuple[float, int]) -> list[dict]:
    """[(start seconds from now, length), ...] as p_segments, sorted by start.
    Each start is read from the clock once: pass segments[0]["started_at"] as
    p_started_at, never a second reading (the server wants them equal)."""
    return [{"started_at": _at(start), "seconds": seconds} for start, seconds in sorted(blocks)]


def _complete_blocks(
    client: Client,
    task_id: str,
    blocks: list[tuple[float, int]],
    *,
    client_id: str | None = None,
    logged: list[str] | None = None,
):
    """Call complete_task the way the block timer does: every block in
    p_segments, p_started_at the first block's start."""
    client_id = client_id or str(uuid.uuid4())
    if logged is not None:
        logged.append(client_id)
    segments = _segments(*blocks)
    return client.rpc(
        "complete_task",
        {
            "p_task_id": task_id,
            "p_client_id": client_id,
            "p_duration_seconds": sum(seconds for _, seconds in blocks),
            "p_completed_on": date.today().isoformat(),
            "p_started_at": segments[0]["started_at"],
            "p_segments": segments,
        },
    ).execute()


def _reject_code(call) -> str:
    with pytest.raises(APIError) as exc_info:
        call()
    return exc_info.value.code


HOUR = 3600


def test_completes_with_plausible_start_and_duration(authenticated_clients, service_client: Client, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    client_id = str(uuid.uuid4())
    seeded.logged.append(client_id)

    result = _complete(client_a, task_id, started=-5 * HOUR, client_id=client_id)
    assert result.data == {"success": True, "status": "done"}

    log = service_client.table("activity_log").select("*").eq("id", client_id).execute().data[0]
    assert log["task_id"] == task_id
    assert log["duration_seconds"] == TIMER
    assert log["started_at"] is not None


def test_start_more_than_five_minutes_in_future_is_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    assert _reject_code(lambda: _complete(client_a, task_id, started=+600, logged=seeded.logged)) == "TK005"


def test_start_older_than_7_days_is_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    assert _reject_code(lambda: _complete(client_a, task_id, started=-8 * 24 * HOUR, logged=seeded.logged)) == "TK005"


def test_duration_below_timer_is_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    code = _reject_code(
        lambda: _complete(client_a, task_id, started=-6 * HOUR, duration=TIMER - 1, logged=seeded.logged)
    )
    assert code == "TK005"


def test_logged_duration_is_capped_at_twice_the_timer(authenticated_clients, service_client: Client, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    client_id = str(uuid.uuid4())
    seeded.logged.append(client_id)

    _complete(client_a, task_id, started=-7 * HOUR, duration=5000, client_id=client_id)

    logged = service_client.table("activity_log").select("duration_seconds").eq("id", client_id).execute().data[0]
    assert logged["duration_seconds"] == TIMER * 2


def test_overlapping_another_completed_session_is_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    first = seeded(user_a_id)
    second = seeded(user_a_id)

    _complete(client_a, first, started=-9 * HOUR, logged=seeded.logged)

    # Starts 10 minutes into the first session.
    code = _reject_code(
        lambda: _complete(client_a, second, started=-9 * HOUR + 600, logged=seeded.logged)
    )
    assert code == "TK005"

    # Back to back (starts right where the first ended) is fine.
    ok = _complete(client_a, second, started=-9 * HOUR + TIMER, logged=seeded.logged)
    assert ok.data["status"] == "done"


def test_another_students_sessions_do_not_block(authenticated_clients, seeded):
    client_a, client_b, user_a_id, user_b_id = authenticated_clients
    task_a = seeded(user_a_id)
    task_b = seeded(user_b_id)

    _complete(client_a, task_a, started=-11 * HOUR, logged=seeded.logged)
    ok = _complete(client_b, task_b, started=-11 * HOUR, logged=seeded.logged)
    assert ok.data["status"] == "done"


def test_idempotent_retry_succeeds_even_with_a_start_now_out_of_window(
    authenticated_clients, service_client: Client, seeded
):
    """A queued retry may reach the server long after the first attempt
    succeeded; the same client id must still come back as already_completed."""
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    client_id = str(uuid.uuid4())
    seeded.logged.append(client_id)

    _complete(client_a, task_id, started=-13 * HOUR, client_id=client_id)
    again = _complete(client_a, task_id, started=-8 * 24 * HOUR, client_id=client_id)

    assert again.data == {"success": True, "status": "already_completed"}
    rows = service_client.table("activity_log").select("id").eq("task_id", task_id).execute().data
    assert len(rows) == 1


def test_another_students_task_is_refused(authenticated_clients, seeded):
    _a, client_b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    assert _reject_code(lambda: _complete(client_b, task_id, started=-15 * HOUR, logged=seeded.logged)) == "42501"


def test_missing_start_time_is_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)

    def call():
        return client_a.rpc(
            "complete_task",
            {
                "p_task_id": task_id,
                "p_client_id": str(uuid.uuid4()),
                "p_duration_seconds": TIMER,
                "p_completed_on": date.today().isoformat(),
                "p_started_at": None,
            },
        ).execute()

    assert _reject_code(call) == "22004"


def test_old_four_argument_signature_is_gone(authenticated_clients, seeded):
    """No unguarded overload may remain callable."""
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)

    def call():
        return client_a.rpc(
            "complete_task",
            {
                "p_task_id": task_id,
                "p_client_id": str(uuid.uuid4()),
                "p_duration_seconds": TIMER,
                "p_completed_on": date.today().isoformat(),
            },
        ).execute()

    with pytest.raises(APIError):
        call()


def test_blocks_around_another_session_are_accepted(authenticated_clients, service_client: Client, seeded):
    """Task B done between the two blocks of task A: A's span covers B, but no
    block overlaps it."""
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_a = seeded(user_a_id)
    task_b = seeded(user_a_id)

    _complete(client_a, task_b, started=-19 * HOUR, logged=seeded.logged)

    client_id = str(uuid.uuid4())
    ok = _complete_blocks(
        client_a, task_a, [(-20 * HOUR, 900), (-17 * HOUR, 600)], client_id=client_id, logged=seeded.logged
    )
    assert ok.data == {"success": True, "status": "done"}

    rows = (
        service_client.table("activity_log")
        .select("kind, duration_seconds")
        .eq("task_id", task_a)
        .order("started_at")
        .execute()
        .data
    )
    assert rows == [{"kind": "block", "duration_seconds": 900}, {"kind": "block", "duration_seconds": 600}]


def test_a_block_overlapping_another_session_is_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    first = seeded(user_a_id)
    second = seeded(user_a_id)

    _complete(client_a, first, started=-21 * HOUR, logged=seeded.logged)
    code = _reject_code(
        lambda: _complete_blocks(client_a, second, [(-21 * HOUR + 600, 900), (-18 * HOUR, 600)], logged=seeded.logged)
    )
    assert code == "TK005"


def test_a_missed_task_completes_from_blocks(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id, status="missed")

    assert _reject_code(lambda: _complete(client_a, task_id, started=-23 * HOUR, logged=seeded.logged)) == "TK002"
    ok = _complete_blocks(client_a, task_id, [(-23 * HOUR, 900), (-22 * HOUR, 600)], logged=seeded.logged)
    assert ok.data["status"] == "done"


def test_blocks_that_do_not_add_up_are_rejected(authenticated_clients, seeded):
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)

    # 900 + 500 is 100 seconds short of p_duration_seconds; everything else
    # (including p_started_at) is valid, so only the sum check can refuse it.
    segments = _segments((-25 * HOUR, 900), (-24 * HOUR, 500))

    def call():
        return client_a.rpc(
            "complete_task",
            {
                "p_task_id": task_id,
                "p_client_id": str(uuid.uuid4()),
                "p_duration_seconds": TIMER,
                "p_completed_on": date.today().isoformat(),
                "p_started_at": segments[0]["started_at"],
                "p_segments": segments,
            },
        ).execute()

    assert _reject_code(call) == "TK005"


def _log_block(client: Client, task_id: str, start: float, seconds: int, *, block_id: str | None = None):
    """Report one block the way the timer does, on its UTC end date (the
    server accepts the day within one of that)."""
    started = datetime.now(timezone.utc) + timedelta(seconds=start)
    return client.rpc(
        "log_task_block",
        {
            "p_block_id": block_id or str(uuid.uuid4()),
            "p_task_id": task_id,
            "p_started_at": started.isoformat(),
            "p_seconds": seconds,
            "p_completed_on": (started + timedelta(seconds=seconds)).date().isoformat(),
        },
    ).execute()


def test_blocks_logged_one_by_one_count_once(authenticated_clients, service_client: Client, seeded):
    """Each block is its own row on its own day; a retry of the same block and
    the task's completion add nothing."""
    client_a, _b, user_a_id, _b_id = authenticated_clients
    task_id = seeded(user_a_id)
    block_id = str(uuid.uuid4())

    assert _log_block(client_a, task_id, -50 * HOUR, 900, block_id=block_id).data["status"] == "logged"
    assert _log_block(client_a, task_id, -50 * HOUR, 900, block_id=block_id).data["status"] == "already_logged"
    assert _log_block(client_a, task_id, -2 * HOUR, 600).data["status"] == "logged"

    rows = service_client.table("activity_log").select("kind, duration_seconds").eq("task_id", task_id).execute().data
    assert sorted(r["duration_seconds"] for r in rows) == [600, 900]
    assert {r["kind"] for r in rows} == {"block"}


def test_a_block_of_another_students_task_is_refused(authenticated_clients, seeded):
    client_a, _b, _a_id, user_b_id = authenticated_clients
    task_id = seeded(user_b_id)
    assert _reject_code(lambda: _log_block(client_a, task_id, -3 * HOUR, 600)) == "42501"
