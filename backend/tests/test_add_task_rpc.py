"""
RPC tests for `add_task` (supabase/migrations/20261221100000_add_task_rpc.sql).

Same setup as test_tasks_rls.py: two real Supabase Auth accounts
(TEST_STUDENT_A_EMAIL / TEST_STUDENT_B_EMAIL), the service-role key to seed and
clean up, SUPABASE_ANON_KEY (the real publishable key) for the anon check, and
the migration applied. Not run in CI - run manually:

    cd backend
    pytest tests/test_add_task_rpc.py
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


def _delete_task(service_client: Client, task_id: str) -> None:
    service_client.table("tasks").delete().eq("id", task_id).execute()


def test_anon_cannot_execute_add_task(anon_client: Client, service_client: Client):
    params = _params()
    try:
        with pytest.raises(APIError) as exc_info:
            anon_client.rpc("add_task", params).execute()
        # EXECUTE revoked from anon: "permission denied for function".
        assert exc_info.value.code == "42501"
    finally:
        _delete_task(service_client, params["p_client_id"])


def test_add_task_success_and_defaults(authenticated_clients, service_client: Client):
    client_a, _client_b, user_a_id, _user_b_id = authenticated_clients
    params = _params()
    try:
        row = client_a.rpc("add_task", params).execute().data
        assert row["id"] == params["p_client_id"]
        assert row["user_id"] == user_a_id
        assert row["status"] == "pending"
        assert row["priority"] == 1
        assert row["reason"]  # NOT NULL column: a default marker is stored
        assert row["user_subject_id"] is None
        assert row["title"] == "Revise integration"
    finally:
        _delete_task(service_client, params["p_client_id"])


def test_add_task_rejects_another_users_subject(authenticated_clients, service_client: Client):
    client_a, _client_b, _user_a_id, user_b_id = authenticated_clients
    subject = service_client.table("subjects").select("id").limit(1).execute().data
    if not subject:
        pytest.skip("No subjects row available to build a user_subjects fixture.")
    seeded = (
        service_client.table("user_subjects")
        .insert({"user_id": user_b_id, "subject_id": subject[0]["id"], "semester": "test"})
        .execute()
        .data[0]
    )
    params = _params(p_user_subject_id=seeded["id"])
    try:
        with pytest.raises(APIError) as exc_info:
            client_a.rpc("add_task", params).execute()
        assert exc_info.value.code == "42501"
        created = service_client.table("tasks").select("id").eq("id", params["p_client_id"]).execute().data
        assert created == []
    finally:
        _delete_task(service_client, params["p_client_id"])
        service_client.table("user_subjects").delete().eq("id", seeded["id"]).execute()


def test_add_task_same_client_id_creates_one_row(authenticated_clients, service_client: Client):
    client_a, client_b, user_a_id, _user_b_id = authenticated_clients
    params = _params()
    try:
        first = client_a.rpc("add_task", params).execute().data
        second = client_a.rpc("add_task", params).execute().data
        assert first["id"] == second["id"] == params["p_client_id"]

        rows = service_client.table("tasks").select("id").eq("user_id", user_a_id).eq("id", params["p_client_id"]).execute().data
        assert len(rows) == 1

        # A retry with different content still returns the original row.
        third = client_a.rpc("add_task", {**params, "p_title": "Something else"}).execute().data
        assert third["title"] == "Revise integration"

        # Another user reusing the id must not get (or overwrite) the row.
        with pytest.raises(APIError) as exc_info:
            client_b.rpc("add_task", params).execute()
        assert exc_info.value.code == "42501"
    finally:
        _delete_task(service_client, params["p_client_id"])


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
def test_add_task_validation(authenticated_clients, service_client: Client, overrides: dict, code: str):
    client_a, _client_b, _user_a_id, _user_b_id = authenticated_clients
    params = _params(**overrides)
    try:
        with pytest.raises(APIError) as exc_info:
            client_a.rpc("add_task", params).execute()
        assert exc_info.value.code == code
    finally:
        _delete_task(service_client, params["p_client_id"])


def _set_user_start_day(service_client: Client, user_id: str, start_day: int) -> None:
    service_client.table("nova_config").upsert(
        {"user_id": user_id, "key": "week_start_day", "value": start_day},
        on_conflict="user_id,key",
    ).execute()


def test_add_task_week_start_matches_week_utils(authenticated_clients, service_client: Client):
    """Every weekday x every start day, via the user's own nova_config row.
    Dates start tomorrow so the whole 7-day span is inside the planning window."""
    client_a, _client_b, user_a_id, _user_b_id = authenticated_clients
    base = date.today() + timedelta(days=1)
    created: list[str] = []
    try:
        for start_day in range(1, 8):
            _set_user_start_day(service_client, user_a_id, start_day)
            for offset in range(7):
                planned = base + timedelta(days=offset)
                params = _params(p_planned_for=planned.isoformat())
                created.append(params["p_client_id"])
                row = client_a.rpc("add_task", params).execute().data
                expected = week_start_for(planned, start_day)
                assert row["week_start"] == expected.isoformat(), (
                    f"start_day={start_day} planned={planned} ({planned.strftime('%a')}): "
                    f"got {row['week_start']}, expected {expected}"
                )
    finally:
        for task_id in created:
            _delete_task(service_client, task_id)
        service_client.table("nova_config").delete().eq("user_id", user_a_id).eq("key", "week_start_day").execute()


def test_add_task_week_start_falls_back_to_global_then_sunday(authenticated_clients, service_client: Client):
    """With no user row the global row applies (seeded as 7, Sunday)."""
    client_a, _client_b, user_a_id, _user_b_id = authenticated_clients
    service_client.table("nova_config").delete().eq("user_id", user_a_id).eq("key", "week_start_day").execute()
    global_rows = (
        service_client.table("nova_config").select("value").is_("user_id", "null").eq("key", "week_start_day").execute().data
    )
    global_day = int(global_rows[0]["value"]) if global_rows else 7
    planned = date.today() + timedelta(days=3)
    params = _params(p_planned_for=planned.isoformat())
    try:
        row = client_a.rpc("add_task", params).execute().data
        assert row["week_start"] == week_start_for(planned, global_day).isoformat()
    finally:
        _delete_task(service_client, params["p_client_id"])
