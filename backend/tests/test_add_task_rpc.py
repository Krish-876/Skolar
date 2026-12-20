"""
RPC tests for `add_task` (supabase/migrations/20261221100000_add_task_rpc.sql).

!!! DESTRUCTIVE - DISPOSABLE PROJECT ONLY !!!
These tests use the service-role key and two real Auth accounts. They
insert, modify and delete rows in tasks, nova_config, subjects and
user_subjects. Run them ONLY against a disposable Supabase project with
disposable test accounts, never against production or a shared project.
They are skipped unless you opt in explicitly:

    SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1

Cleanup only touches rows the tests created (by id) and restores any
nova_config row they override to its original value (deleting it only if it
did not exist before).

Same setup as test_tasks_rls.py: two real Supabase Auth accounts
(TEST_STUDENT_A_EMAIL / TEST_STUDENT_B_EMAIL), the service-role key to seed and
clean up, SUPABASE_ANON_KEY (the real publishable key) for the anon check, and
the migration applied. Not run in CI - run manually:

    cd backend
    SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1 pytest tests/test_add_task_rpc.py
"""

import os
import uuid
from datetime import date, timedelta

import pytest
from dotenv import load_dotenv
from postgrest.exceptions import APIError
from supabase import Client, create_client

from nova.services.week_utils import week_start_for

load_dotenv()

SUPABASE_URL = os.getenv("SUPABASE_URL")
SUPABASE_KEY = os.getenv("SUPABASE_KEY")
SUPABASE_ANON_KEY = os.getenv("SUPABASE_ANON_KEY")

STUDENT_A_EMAIL = os.getenv("TEST_STUDENT_A_EMAIL", "student_a@test.com")
STUDENT_A_PASSWORD = os.getenv("TEST_STUDENT_A_PASSWORD", "TestPassword123!")
STUDENT_B_EMAIL = os.getenv("TEST_STUDENT_B_EMAIL", "student_b@test.com")
STUDENT_B_PASSWORD = os.getenv("TEST_STUDENT_B_PASSWORD", "TestPassword123!")

if os.getenv("SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS") != "1":
    pytest.skip(
        "Destructive DB tests need SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1 and a disposable project.",
        allow_module_level=True,
    )

if not SUPABASE_URL or not SUPABASE_KEY:
    pytest.skip("Supabase environment variables not set. Skipping add_task tests.", allow_module_level=True)


@pytest.fixture
def service_client() -> Client:
    return create_client(SUPABASE_URL, SUPABASE_KEY)


@pytest.fixture
def anon_client() -> Client:
    if not SUPABASE_ANON_KEY:
        pytest.skip("SUPABASE_ANON_KEY not set. Skipping anon-key tests.")
    return create_client(SUPABASE_URL, SUPABASE_ANON_KEY)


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


def _params(**overrides) -> dict:
    params = {
        "p_title": "Revise integration",
        "p_topic": "Mathematics",
        "p_planned_for": date.today().isoformat(),
        "p_timer_seconds": 1500,
        "p_client_id": str(uuid.uuid4()),
    }
    params.update(overrides)
    return params


@pytest.fixture
def created_tasks(service_client: Client):
    """Ids of tasks this test created; deleted by id on teardown. Every id is
    attempted even if one delete fails, and the first failure is re-raised
    afterwards. Independent of the config-restore fixture, so a failure here
    can never stop nova_config from being restored."""
    ids: list[str] = []
    yield ids
    errors: list[Exception] = []
    for task_id in ids:
        try:
            service_client.table("tasks").delete().eq("id", task_id).execute()
        except Exception as e:  # noqa: BLE001 - keep cleaning the rest
            errors.append(e)
    if errors:
        raise errors[0]


@pytest.fixture
def config_override(service_client: Client, authenticated_clients):
    """set(key, value) writes student A's own nova_config row. The first time
    a key is touched its original row (if any) is remembered; teardown puts
    that value back, or deletes the row only if none existed before."""
    _a, _b, user_a_id, _b_id = authenticated_clients
    originals: dict[str, tuple[bool, object]] = {}

    def _set(key: str, value) -> None:
        if key not in originals:
            rows = (
                service_client.table("nova_config")
                .select("value")
                .eq("user_id", user_a_id)
                .eq("key", key)
                .execute()
                .data
            )
            originals[key] = (bool(rows), rows[0]["value"] if rows else None)
        service_client.table("nova_config").upsert(
            {"user_id": user_a_id, "key": key, "value": value}, on_conflict="user_id,key"
        ).execute()

    yield _set

    errors: list[Exception] = []
    for key, (existed, value) in originals.items():
        try:
            if existed:
                service_client.table("nova_config").upsert(
                    {"user_id": user_a_id, "key": key, "value": value}, on_conflict="user_id,key"
                ).execute()
            else:
                service_client.table("nova_config").delete().eq("user_id", user_a_id).eq("key", key).execute()
        except Exception as e:  # noqa: BLE001
            errors.append(e)
    if errors:
        raise errors[0]


@pytest.fixture
def delete_user_config(service_client: Client, authenticated_clients, config_override):
    """Hide A's own row for a key (so the global row applies). Registers the
    original with config_override first so it is restored afterwards."""
    _a, _b, user_a_id, _b_id = authenticated_clients

    def _delete(key: str) -> None:
        rows = (
            service_client.table("nova_config").select("value").eq("user_id", user_a_id).eq("key", key).execute().data
        )
        if rows:
            config_override(key, rows[0]["value"])  # records the original
        service_client.table("nova_config").delete().eq("user_id", user_a_id).eq("key", key).execute()

    return _delete


@pytest.fixture
def other_users_subject(service_client: Client, authenticated_clients):
    """A brand-new subject plus a user_subjects row for student B. The subject
    is created by this fixture (random name), so (user_id, subject_id) cannot
    collide with existing data; only these two rows are removed afterwards."""
    _a, _b, _user_a_id, user_b_id = authenticated_clients
    institutions = service_client.table("institutions").select("id").limit(1).execute().data
    if not institutions:
        pytest.skip("No institutions row available to attach a test subject to.")
    subject_id = None
    user_subject_id = None
    try:
        subject_id = (
            service_client.table("subjects")
            .insert(
                {
                    "institution_id": institutions[0]["id"],
                    "name": f"add_task_test_{uuid.uuid4()}",
                    "academic_year": 1,
                }
            )
            .execute()
            .data[0]["id"]
        )
        user_subject_id = (
            service_client.table("user_subjects")
            .insert({"user_id": user_b_id, "subject_id": subject_id, "semester": "test"})
            .execute()
            .data[0]["id"]
        )
        yield user_subject_id
    finally:
        if user_subject_id:
            service_client.table("user_subjects").delete().eq("id", user_subject_id).execute()
        if subject_id:
            service_client.table("subjects").delete().eq("id", subject_id).execute()


def test_anon_cannot_execute_add_task(anon_client: Client, created_tasks: list[str]):
    params = _params()
    created_tasks.append(params["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        anon_client.rpc("add_task", params).execute()
    # EXECUTE revoked from anon: "permission denied for function".
    assert exc_info.value.code == "42501"


def test_add_task_success_and_defaults(authenticated_clients, created_tasks: list[str]):
    client_a, _client_b, user_a_id, _user_b_id = authenticated_clients
    params = _params()
    created_tasks.append(params["p_client_id"])
    row = client_a.rpc("add_task", params).execute().data
    assert row["id"] == params["p_client_id"]
    assert row["user_id"] == user_a_id
    assert row["status"] == "pending"
    assert row["priority"] == 1
    assert row["reason"]  # NOT NULL column: a default marker is stored
    assert row["user_subject_id"] is None
    assert row["title"] == "Revise integration"


def test_add_task_rejects_another_users_subject(
    authenticated_clients, service_client: Client, created_tasks: list[str], other_users_subject: str
):
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    params = _params(p_user_subject_id=other_users_subject)
    created_tasks.append(params["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("add_task", params).execute()
    assert exc_info.value.code == "42501"
    created = service_client.table("tasks").select("id").eq("id", params["p_client_id"]).execute().data
    assert created == []


def test_add_task_same_client_id_creates_one_row(
    authenticated_clients, service_client: Client, created_tasks: list[str]
):
    client_a, client_b, user_a_id, _user_b_id = authenticated_clients
    params = _params()
    created_tasks.append(params["p_client_id"])
    first = client_a.rpc("add_task", params).execute().data
    second = client_a.rpc("add_task", params).execute().data
    assert first["id"] == second["id"] == params["p_client_id"]

    rows = (
        service_client.table("tasks").select("id").eq("user_id", user_a_id).eq("id", params["p_client_id"]).execute().data
    )
    assert len(rows) == 1

    # A retry with different content still returns the original row.
    third = client_a.rpc("add_task", {**params, "p_title": "Something else"}).execute().data
    assert third["title"] == "Revise integration"

    # Another user reusing the id must not get (or overwrite) the row.
    with pytest.raises(APIError) as exc_info:
        client_b.rpc("add_task", params).execute()
    assert exc_info.value.code == "42501"


@pytest.mark.parametrize(
    "overrides, code",
    [
        ({"p_title": "   "}, "22004"),
        ({"p_topic": ""}, "22004"),
        ({"p_timer_seconds": 59}, "22003"),
        ({"p_timer_seconds": 86401}, "22003"),
        ({"p_priority": 0}, "22003"),
        ({"p_planned_for": (date.today() - timedelta(days=30)).isoformat()}, "22023"),
        ({"p_planned_for": (date.today() + timedelta(days=400)).isoformat()}, "22023"),
    ],
)
def test_add_task_validation(authenticated_clients, created_tasks: list[str], overrides: dict, code: str):
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    params = _params(**overrides)
    created_tasks.append(params["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("add_task", params).execute()
    assert exc_info.value.code == code


# --- timer floor: GREATEST(60, focus_min_duration_seconds) -------------------


def test_add_task_timer_floor_uses_users_focus_min(authenticated_clients, created_tasks: list[str], config_override):
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    config_override("focus_min_duration_seconds", 600)

    low = _params(p_timer_seconds=599)
    created_tasks.append(low["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("add_task", low).execute()
    assert exc_info.value.code == "22003"

    ok = _params(p_timer_seconds=600)
    created_tasks.append(ok["p_client_id"])
    assert client_a.rpc("add_task", ok).execute().data["timer_seconds"] == 600


@pytest.mark.parametrize("configured", [0, 30, "not-a-number", 1.5, -5])
def test_add_task_timer_floor_never_below_60(
    authenticated_clients, created_tasks: list[str], config_override, configured
):
    """Low or non-integer values are ignored (default 0) and the floor stays 60."""
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    config_override("focus_min_duration_seconds", configured)

    low = _params(p_timer_seconds=59)
    created_tasks.append(low["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("add_task", low).execute()
    assert exc_info.value.code == "22003"

    ok = _params(p_timer_seconds=60)
    created_tasks.append(ok["p_client_id"])
    assert client_a.rpc("add_task", ok).execute().data["timer_seconds"] == 60


# --- week start ---------------------------------------------------------------


def test_add_task_week_start_matches_week_utils(authenticated_clients, created_tasks: list[str], config_override):
    """Every weekday x every start day, via the user's own nova_config row.
    Dates start tomorrow so the whole 7-day span is inside the planning window."""
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    base = date.today() + timedelta(days=1)
    for start_day in range(1, 8):
        config_override("week_start_day", start_day)
        for offset in range(7):
            planned = base + timedelta(days=offset)
            params = _params(p_planned_for=planned.isoformat())
            created_tasks.append(params["p_client_id"])
            row = client_a.rpc("add_task", params).execute().data
            expected = week_start_for(planned, start_day)
            assert row["week_start"] == expected.isoformat(), (
                f"start_day={start_day} planned={planned} ({planned.strftime('%a')}): "
                f"got {row['week_start']}, expected {expected}"
            )


@pytest.mark.parametrize("configured", [0, 8, "x", 3.5, [3]])
def test_add_task_invalid_user_week_start_falls_back_to_sunday(
    authenticated_clients, created_tasks: list[str], config_override, configured
):
    """Dart rule: the user's row is chosen first; if its value is invalid the
    result is Sunday (7), not the global row."""
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    config_override("week_start_day", configured)
    planned = date.today() + timedelta(days=3)
    params = _params(p_planned_for=planned.isoformat())
    created_tasks.append(params["p_client_id"])
    row = client_a.rpc("add_task", params).execute().data
    assert row["week_start"] == week_start_for(planned, 7).isoformat()


def test_add_task_week_start_string_value_accepted(authenticated_clients, created_tasks: list[str], config_override):
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    config_override("week_start_day", "1")  # jsonb string, Dart int.tryParse accepts it
    planned = date.today() + timedelta(days=3)
    params = _params(p_planned_for=planned.isoformat())
    created_tasks.append(params["p_client_id"])
    row = client_a.rpc("add_task", params).execute().data
    assert row["week_start"] == week_start_for(planned, 1).isoformat()


def test_add_task_week_start_falls_back_to_global_then_sunday(
    authenticated_clients, service_client: Client, created_tasks: list[str], delete_user_config
):
    """With no user row the global row applies (seeded as 7, Sunday)."""
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    delete_user_config("week_start_day")
    global_rows = (
        service_client.table("nova_config").select("value").is_("user_id", "null").eq("key", "week_start_day").execute().data
    )
    global_day = int(global_rows[0]["value"]) if global_rows else 7
    planned = date.today() + timedelta(days=3)
    params = _params(p_planned_for=planned.isoformat())
    created_tasks.append(params["p_client_id"])
    row = client_a.rpc("add_task", params).execute().data
    assert row["week_start"] == week_start_for(planned, global_day).isoformat()


# --- per-week cap: 200 non-dropped tasks --------------------------------------


def _seed_week(service_client: Client, user_id: str, planned: date, week_start: date, count: int) -> list[str]:
    ids = [str(uuid.uuid4()) for _ in range(count)]
    rows = [
        {
            "id": task_id,
            "user_id": user_id,
            "week_start": week_start.isoformat(),
            "planned_for": planned.isoformat(),
            "topic": "cap-test",
            "title": f"cap {n}",
            "timer_seconds": 1500,
            "priority": 1,
            "reason": "cap test",
        }
        for n, task_id in enumerate(ids)
    ]
    service_client.table("tasks").insert(rows).execute()
    return ids


def test_add_task_weekly_cap(
    authenticated_clients, service_client: Client, created_tasks: list[str], config_override
):
    client_a, _client_b, user_a_id, _user_b_id = authenticated_clients
    config_override("week_start_day", 7)
    # Far-future week inside the window, so no real tasks share it.
    planned = date.today() + timedelta(days=300)
    week_start = week_start_for(planned, 7)

    existing = [
        r["id"]
        for r in service_client.table("tasks")
        .select("id")
        .eq("user_id", user_a_id)
        .eq("week_start", week_start.isoformat())
        .execute()
        .data
    ]
    if existing:
        pytest.skip("Test account already has tasks in the target week; refusing to mix with real data.")

    seeded = _seed_week(service_client, user_a_id, planned, week_start, 200)
    created_tasks.extend(seeded)

    # At the cap: a new task is refused with 54000 and nothing is created.
    blocked = _params(p_planned_for=planned.isoformat())
    created_tasks.append(blocked["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("add_task", blocked).execute()
    assert exc_info.value.code == "54000"
    assert service_client.table("tasks").select("id").eq("id", blocked["p_client_id"]).execute().data == []

    # The idempotent retry of an existing task still returns it at the cap.
    retry = client_a.rpc("add_task", _params(p_planned_for=planned.isoformat(), p_client_id=seeded[0])).execute().data
    assert retry["id"] == seeded[0]

    # Dropped tasks do not count: drop one and exactly one more fits.
    service_client.table("tasks").update({"status": "dropped"}).eq("id", seeded[1]).execute()
    fits = _params(p_planned_for=planned.isoformat())
    created_tasks.append(fits["p_client_id"])
    assert client_a.rpc("add_task", fits).execute().data["id"] == fits["p_client_id"]

    again = _params(p_planned_for=planned.isoformat())
    created_tasks.append(again["p_client_id"])
    with pytest.raises(APIError) as exc_info:
        client_a.rpc("add_task", again).execute()
    assert exc_info.value.code == "54000"

    # A different week is unaffected.
    other_planned = planned + timedelta(days=7)
    other = _params(p_planned_for=other_planned.isoformat())
    created_tasks.append(other["p_client_id"])
    assert client_a.rpc("add_task", other).execute().data["id"] == other["p_client_id"]
