"""
RPC + RLS tests for the study tables and `apply_study_plan`
(supabase/migrations/20261222120000_study_topics_and_apply_study_plan.sql).

The exhaustive rule-by-rule checks are in scripts/test_study_schema.sql. These
cover what needs real clients: grants and RLS through PostgREST, a failed call
leaving nothing behind after a real transaction, retries and concurrent calls.

!!! DESTRUCTIVE - DISPOSABLE PROJECT ONLY !!!
These tests use the service-role key and two real Auth accounts. They write
institutions, campuses, study_topics (up to 500 own topics for student A),
study_progress (and so study_progress_events), student_tracks, nova_why_log,
nova_config and tasks, and change the two accounts' campus_id.
apply_study_plan also drops / misses the test account's other pending nova
tasks. They are skipped unless you opt in explicitly:

    SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1

Cleanup removes the rows the tests created and restores the campus_id and
nova_config values they changed. Same setup as test_add_task_rpc.py. Not run
in CI - run manually:

    cd backend
    SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1 pytest tests/test_study_plan_rpc.py
"""

import os
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta, timezone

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
    pytest.skip("Supabase environment variables not set. Skipping study plan tests.", allow_module_level=True)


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


@pytest.fixture
def world(service_client: Client, authenticated_clients):
    """Two campuses with student A and B on one each, a why_log for A, a topic
    of every kind, and A's week starting on Monday. Everything is undone."""
    _a, _b, user_a, user_b = authenticated_clients
    tag = f"study-test-{uuid.uuid4()}"

    def insert(table: str, row: dict) -> dict:
        return service_client.table(table).insert(row).execute().data[0]

    old_campus = {
        row["id"]: row["campus_id"]
        for row in service_client.table("users").select("id, campus_id").in_("id", [user_a, user_b]).execute().data
    }
    old_week_start = (
        service_client.table("nova_config").select("value").eq("user_id", user_a).eq("key", "week_start_day")
        .execute().data
    )
    institution_id = None
    why_log_id = None
    topics: dict[str, str] = {}
    try:
        institution_id = insert("institutions", {"name": tag, "short_name": tag})["id"]
        campus = {
            key: insert("campuses", {"institution_id": institution_id, "name": tag, "short_name": f"{tag}-{key}"})["id"]
            for key in ("a", "b")
        }
        service_client.table("users").update({"campus_id": campus["a"]}).eq("id", user_a).execute()
        service_client.table("users").update({"campus_id": campus["b"]}).eq("id", user_b).execute()

        owners = {
            "base": {"scope": "base"},
            "campus_a": {"scope": "college", "campus_id": campus["a"]},
            "campus_b": {"scope": "college", "campus_id": campus["b"]},
            "student_a": {"scope": "student", "user_id": user_a},
            "student_b": {"scope": "student", "user_id": user_b},
        }
        for key, owner in owners.items():
            topics[key] = insert("study_topics", {**owner, "track": tag, "name": key, "est_minutes": 60})["id"]

        why_log_id = insert(
            "nova_why_log", {"user_id": user_a, "entry_type": "one_off_override", "reasoning_summary": tag}
        )["id"]
        service_client.table("nova_config").upsert(
            {"user_id": user_a, "key": "week_start_day", "value": 1}, on_conflict="user_id,key"
        ).execute()

        yield {"a": user_a, "b": user_b, "why": why_log_id, "topics": topics, "tag": tag}
    finally:
        # Plan tasks all carry the test's why_log; delete them before it goes.
        if why_log_id:
            service_client.table("tasks").delete().eq("why_log_id", why_log_id).execute()
            service_client.table("nova_why_log").delete().eq("id", why_log_id).execute()
        for topic_id in topics.values():
            service_client.table("study_topics").delete().eq("id", topic_id).execute()
        service_client.table("study_topics").delete().eq("track", tag).execute()
        for user_id, campus_id in old_campus.items():
            service_client.table("users").update({"campus_id": campus_id}).eq("id", user_id).execute()
        if institution_id:
            service_client.table("institutions").delete().eq("id", institution_id).execute()
        config = service_client.table("nova_config")
        if old_week_start:
            config.upsert(
                {"user_id": user_a, "key": "week_start_day", "value": old_week_start[0]["value"]},
                on_conflict="user_id,key",
            ).execute()
        else:
            config.delete().eq("user_id", user_a).eq("key", "week_start_day").execute()


def _item(days: int, **overrides) -> dict:
    item = {
        "id": str(uuid.uuid4()),
        "planned_for": (date.today() + timedelta(days=days)).isoformat(),
        "title": "Revise integration",
        "topic": "Mathematics",
        "timer_seconds": 1500,
    }
    item.update(overrides)
    return item


def _apply(client: Client, world: dict, tasks: list[dict], **extra) -> dict:
    return client.rpc(
        "apply_study_plan",
        {
            "p_user_id": world["a"],
            "p_today": date.today().isoformat(),
            "p_until": (date.today() + timedelta(days=13)).isoformat(),
            "p_tasks": tasks,
            "p_why_log_id": world["why"],
            **extra,
        },
    ).execute().data


def _rows(service_client: Client, world: dict) -> list[dict]:
    return (
        service_client.table("tasks").select("*").in_("user_id", [world["a"], world["b"]]).order("id").execute().data
    )


def test_only_service_role_can_execute(authenticated_clients, anon_client: Client, world: dict):
    client_a = authenticated_clients[0]
    for client in (client_a, anon_client):
        with pytest.raises(APIError) as exc_info:
            _apply(client, world, [_item(1)])
        assert exc_info.value.code == "42501"


def test_same_call_twice_and_week_boundary(service_client: Client, world: dict):
    tasks = [_item(day) for day in (0, 1, 8, 13)]
    first = _apply(service_client, world, tasks)
    assert first["added"] == 4
    before = _rows(service_client, world)

    second = _apply(service_client, world, tasks)
    assert [second[key] for key in ("added", "updated", "dropped", "missed")] == [0, 0, 0, 0]
    assert _rows(service_client, world) == before  # includes updated_at

    ids = {t["id"] for t in tasks}
    mine = [r for r in before if r["id"] in ids]
    for row in mine:
        assert row["origin"] == "nova"
        assert row["week_start"] == week_start_for(date.fromisoformat(row["planned_for"]), 1).isoformat()
    assert len({r["week_start"] for r in mine}) >= 2


def test_failure_halfway_changes_nothing(authenticated_clients, service_client: Client, world: dict):
    client_a = authenticated_clients[0]
    _apply(service_client, world, [_item(1), _item(2)])
    student_task = client_a.rpc(
        "add_task",
        {
            "p_title": "Mine",
            "p_topic": "Mathematics",
            "p_planned_for": date.today().isoformat(),
            "p_timer_seconds": 1500,
            "p_client_id": str(uuid.uuid4()),
        },
    ).execute().data
    try:
        assert student_task["origin"] == "student"
        before = _rows(service_client, world)
        # A valid insert comes first, then the collision with the student task.
        with pytest.raises(APIError) as exc_info:
            _apply(service_client, world, [_item(3), _item(4, id=student_task["id"])])
        assert exc_info.value.code == "42501"
        assert _rows(service_client, world) == before
    finally:
        service_client.table("tasks").delete().eq("id", student_task["id"]).execute()


def test_student_task_touched_by_nova_stays_student(authenticated_clients, service_client: Client, world: dict):
    """why_log_id says who last changed a task, not who made it: a pending
    student task that carries one is still the student's and survives plans."""
    client_a = authenticated_clients[0]
    student_task = client_a.rpc(
        "add_task",
        {
            "p_title": "Mine, later adjusted by Nova",
            "p_topic": "Mathematics",
            "p_planned_for": (date.today() + timedelta(days=3)).isoformat(),
            "p_timer_seconds": 1500,
            "p_client_id": str(uuid.uuid4()),
        },
    ).execute().data
    try:
        service_client.table("tasks").update({"why_log_id": world["why"]}).eq("id", student_task["id"]).execute()

        def row() -> dict:
            return service_client.table("tasks").select("*").eq("id", student_task["id"]).execute().data[0]

        before = row()
        assert before["origin"] == "student"
        assert before["why_log_id"] == world["why"]

        _apply(service_client, world, [_item(1)])
        _apply(service_client, world, [], p_allow_empty=True)
        with pytest.raises(APIError) as exc_info:
            _apply(service_client, world, [_item(2, id=student_task["id"])])
        assert exc_info.value.code == "42501"
        assert row() == before
    finally:
        service_client.table("tasks").delete().eq("id", student_task["id"]).execute()


def test_task_completed_before_the_save_is_skipped(authenticated_clients, service_client: Client, world: dict):
    client_a = authenticated_clients[0]
    finished = _item(0)
    _apply(service_client, world, [finished])
    activity_id = str(uuid.uuid4())
    try:
        client_a.rpc(
            "complete_task",
            {
                "p_task_id": finished["id"],
                "p_client_id": activity_id,
                "p_duration_seconds": 1500,
                "p_completed_on": date.today().isoformat(),
                "p_started_at": (datetime.now(timezone.utc) - timedelta(seconds=1600)).isoformat(),
            },
        ).execute()
        result = _apply(service_client, world, [finished, _item(1)])
        assert result["skipped_ids"] == [finished["id"]]
        assert result["added"] == 1
        row = service_client.table("tasks").select("status").eq("id", finished["id"]).execute().data[0]
        assert row["status"] == "done"
    finally:
        service_client.table("activity_log").delete().eq("id", activity_id).execute()


def test_empty_plan_needs_the_flag(service_client: Client, world: dict):
    _apply(service_client, world, [_item(1)])
    before = _rows(service_client, world)
    with pytest.raises(APIError) as exc_info:
        _apply(service_client, world, [])
    assert exc_info.value.code == "22023"
    assert _rows(service_client, world) == before
    assert _apply(service_client, world, [], p_allow_empty=True)["dropped"] >= 1


def test_inactive_college_topics_and_resources_are_hidden(
    authenticated_clients, service_client: Client, world: dict
):
    client_a = authenticated_clients[0]
    topic_id = world["topics"]["campus_a"]
    service_client.table("study_resources").insert(
        [
            {"study_topic_id": topic_id, "title": title, "url": "https://example.test/r", "kind": "primary",
             "is_active": active}
            for title, active in (("live", True), ("retired", False))
        ]
    ).execute()

    def titles() -> list[str]:
        rows = client_a.table("study_resources").select("title").eq("study_topic_id", topic_id).execute().data
        return [r["title"] for r in rows]

    assert titles() == ["live"]
    service_client.table("study_topics").update({"is_active": False}).eq("id", topic_id).execute()
    assert titles() == []
    assert client_a.table("study_topics").select("id").eq("id", topic_id).execute().data == []
    with pytest.raises(APIError) as exc_info:
        _apply(service_client, world, [_item(1, study_topic_id=topic_id)])
    assert exc_info.value.code == "42501"


def test_concurrent_identical_calls_add_once(world: dict):
    tasks = [_item(day % 13 + 1) for day in range(20)]
    clients = [create_client(SUPABASE_URL, SUPABASE_KEY) for _ in range(2)]
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda client: _apply(client, world, tasks), clients))
    assert sorted(r["added"] for r in results) == [0, 20]


def test_topic_readability_is_enforced(service_client: Client, world: dict):
    topics = world["topics"]
    for key in ("base", "campus_a", "student_a"):
        _apply(service_client, world, [_item(1, study_topic_id=topics[key])])
    for key in ("campus_b", "student_b"):
        with pytest.raises(APIError) as exc_info:
            _apply(service_client, world, [_item(1, study_topic_id=topics[key])])
        assert exc_info.value.code == "42501"


def test_study_topic_rls(authenticated_clients, anon_client: Client, world: dict):
    client_a, client_b, user_a, _user_b = authenticated_clients
    topics = world["topics"]

    def readable(client: Client) -> set[str]:
        rows = client.table("study_topics").select("name").eq("track", world["tag"]).execute().data
        return {r["name"] for r in rows}

    assert readable(client_a) == {"base", "campus_a", "student_a"}
    assert readable(client_b) == {"base", "campus_b", "student_b"}
    with pytest.raises(APIError) as exc_info:
        anon_client.table("study_topics").select("id").execute()
    assert exc_info.value.code == "42501"

    for key in ("base", "campus_a", "student_a"):
        client_b.table("study_topics").update({"name": "hijack"}).eq("id", topics[key]).execute()
    assert readable(client_a) == {"base", "campus_a", "student_a"}

    with pytest.raises(APIError) as exc_info:
        client_a.table("study_topics").insert(
            {"scope": "base", "track": world["tag"], "name": "forged", "est_minutes": 1}
        ).execute()
    assert exc_info.value.code == "42501"

    client_a.table("study_progress").upsert(
        {"user_id": user_a, "study_topic_id": topics["campus_a"], "status": "in_progress"}
    ).execute()
    assert client_b.table("study_progress").select("*").eq("user_id", user_a).execute().data == []
    with pytest.raises(APIError) as exc_info:
        client_a.table("study_progress").insert({"user_id": user_a, "study_topic_id": topics["campus_b"]}).execute()
    assert exc_info.value.code == "42501"


def _events(client: Client, topic_ids: list[str]) -> list[dict]:
    return (
        client.table("study_progress_events").select("*").in_("study_topic_id", topic_ids).order("id")
        .execute().data
    )


def test_progress_events_are_logged_and_private(authenticated_clients, world: dict):
    client_a, client_b, user_a, user_b = authenticated_clients
    base = world["topics"]["base"]
    progress = client_a.table("study_progress")
    progress.insert({"user_id": user_a, "study_topic_id": base}).execute()
    progress.update({"status": "in_progress"}).eq("study_topic_id", base).execute()
    progress.update({"proof_note": "no status change"}).eq("study_topic_id", base).execute()
    progress.update({"status": "skipped"}).eq("study_topic_id", base).execute()

    events = _events(client_a, [base])
    assert [(e["user_id"], e["old_status"], e["new_status"], e["counter_delta"]) for e in events] == [
        (user_a, None, "todo", 0),
        (user_a, "todo", "in_progress", 0),
        (user_a, "in_progress", "skipped", 0),
    ]
    assert _events(client_b, [base]) == []
    assert client_b.table("study_progress_events").select("id").eq("user_id", user_a).execute().data == []

    events_a = client_a.table("study_progress_events")
    forged = {"study_topic_id": base, "new_status": "done", "counter_delta": 99}
    for attempt in (
        lambda: events_a.insert({**forged, "user_id": user_a}).execute(),
        lambda: events_a.insert({**forged, "user_id": user_b}).execute(),
        lambda: events_a.update({"new_status": "done"}).eq("user_id", user_a).execute(),
        lambda: events_a.delete().eq("user_id", user_a).execute(),
        lambda: client_b.table("study_progress_events").insert({**forged, "user_id": user_a}).execute(),
    ):
        with pytest.raises(APIError) as exc_info:
            attempt()
        assert exc_info.value.code == "42501"
    # B cannot produce A events through A's progress either.
    client_b.table("study_progress").update({"status": "done"}).eq("user_id", user_a).execute()
    assert _events(client_a, [base]) == events


def test_progress_limits(authenticated_clients, service_client: Client, world: dict):
    client_a, _b, user_a, _user_b = authenticated_clients
    counted = service_client.table("study_topics").insert(
        {"scope": "base", "track": world["tag"], "name": "counted", "est_minutes": 60, "counter_total": 5}
    ).execute().data[0]["id"]
    progress = client_a.table("study_progress")
    progress.insert({"user_id": user_a, "study_topic_id": counted, "counter_done": 5}).execute()
    for bad in (
        lambda: progress.update({"counter_done": 6}).eq("study_topic_id", counted).execute(),
        lambda: progress.insert({"user_id": user_a, "study_topic_id": world["topics"]["base"], "counter_done": 1})
        .execute(),
        lambda: service_client.table("study_topics").update({"counter_total": 4}).eq("id", counted).execute(),
    ):
        with pytest.raises(APIError) as exc_info:
            bad()
        assert exc_info.value.code == "SP001"
    for row in ({"proof_url": "http://example.test"}, {"proof_note": "x" * 1001}):
        with pytest.raises(APIError) as exc_info:
            progress.update(row).eq("study_topic_id", counted).execute()
        assert exc_info.value.code == "23514"


def test_student_tracks_rls(authenticated_clients, world: dict):
    client_a, client_b, user_a, user_b = authenticated_clients
    tracks_a = client_a.table("student_tracks")
    try:
        tracks_a.insert({"user_id": user_a, "track": world["tag"], "started_on": date.today().isoformat()}).execute()
        assert client_b.table("student_tracks").select("*").eq("track", world["tag"]).execute().data == []
        client_b.table("student_tracks").delete().eq("track", world["tag"]).execute()
        assert len(tracks_a.select("*").eq("track", world["tag"]).execute().data) == 1
        with pytest.raises(APIError) as exc_info:
            tracks_a.insert({"user_id": user_b, "track": world["tag"], "started_on": date.today().isoformat()}).execute()
        assert exc_info.value.code == "42501"
    finally:
        tracks_a.delete().eq("track", world["tag"]).execute()


def _own_topic_count(service_client: Client, user_id: str) -> int:
    return (
        service_client.table("study_topics").select("id", count="exact").eq("scope", "student")
        .eq("user_id", user_id).execute().count
    )


def test_student_topic_limit_single_multi_row_and_concurrent(
    authenticated_clients, service_client: Client, world: dict
):
    """Exactly 500 own topics are allowed: a multi-row insert past it fails as a
    whole, simultaneous single inserts fill the last slots and no more."""
    client_a, _b, user_a, _user_b = authenticated_clients
    own = _own_topic_count(service_client, user_a)
    if own > 497:
        pytest.skip("Student A already has more than 497 own topics.")

    def topic(name: str) -> dict:
        # The world's track, so cleanup removes these rows.
        return {"scope": "student", "user_id": user_a, "track": world["tag"], "name": name, "est_minutes": 1}

    service_client.table("study_topics").insert([topic(f"fill {n}") for n in range(498 - own)]).execute()
    assert _own_topic_count(service_client, user_a) == 498

    with pytest.raises(APIError) as exc_info:
        client_a.table("study_topics").insert([topic("x"), topic("y"), topic("z")]).execute()
    assert exc_info.value.code == "54000"
    assert _own_topic_count(service_client, user_a) == 498

    def insert(n: int) -> str:
        try:
            client_a.table("study_topics").insert(topic(f"race {n}")).execute()
            return "ok"
        except APIError as e:
            return e.code

    with ThreadPoolExecutor(max_workers=10) as pool:
        results = list(pool.map(insert, range(10)))
    assert sorted(results) == ["54000"] * 8 + ["ok"] * 2
    assert _own_topic_count(service_client, user_a) == 500

    for rows in ([topic("one more")], [topic("p"), topic("q")]):
        with pytest.raises(APIError) as exc_info:
            client_a.table("study_topics").insert(rows).execute()
        assert exc_info.value.code == "54000"


def test_counter_rule_on_every_scope(authenticated_clients, service_client: Client, world: dict):
    client_a, _b, user_a, _user_b = authenticated_clients
    tag = world["tag"]
    campus_a = service_client.table("users").select("campus_id").eq("id", user_a).execute().data[0]["campus_id"]
    topic_ids = [
        service_client.table("study_topics").insert(
            {**owner, "track": tag, "name": name, "est_minutes": 60, "counter_total": 5}
        ).execute().data[0]["id"]
        for name, owner in (
            ("counted base", {"scope": "base"}),
            ("counted college", {"scope": "college", "campus_id": campus_a}),
            ("counted student", {"scope": "student", "user_id": user_a}),
        )
    ]
    progress = client_a.table("study_progress")

    def row(topic_id: str, done: int) -> dict:
        return {"user_id": user_a, "study_topic_id": topic_id, "counter_done": done}

    for topic_id in topic_ids:
        for bad in (
            lambda: progress.insert(row(topic_id, 6)).execute(),
            lambda: progress.upsert(row(topic_id, 6), on_conflict="user_id,study_topic_id").execute(),
        ):
            with pytest.raises(APIError) as exc_info:
                bad()
            assert exc_info.value.code == "SP001", topic_id
        progress.insert(row(topic_id, 5)).execute()
        for bad in (
            lambda: progress.update({"counter_done": 6}).eq("study_topic_id", topic_id).execute(),
            lambda: progress.upsert(row(topic_id, 6), on_conflict="user_id,study_topic_id").execute(),
        ):
            with pytest.raises(APIError) as exc_info:
                bad()
            assert exc_info.value.code == "SP001", topic_id
        progress.upsert(row(topic_id, 4), on_conflict="user_id,study_topic_id").execute()
        assert progress.select("counter_done").eq("study_topic_id", topic_id).execute().data == [{"counter_done": 4}]


def test_rls_rejects_before_the_counter_and_limit_checks(
    authenticated_clients, service_client: Client, world: dict
):
    """A forbidden write is 42501, never SP001 / 54000, so it reveals neither a
    hidden topic's counter_total nor another student's topic count."""
    client_a, _b, user_a, user_b = authenticated_clients
    campus_b = service_client.table("users").select("campus_id").eq("id", user_b).execute().data[0]["campus_id"]
    hidden = service_client.table("study_topics").insert(
        {"scope": "college", "campus_id": campus_b, "track": world["tag"], "name": "hidden counted",
         "est_minutes": 60, "counter_total": 5}
    ).execute().data[0]["id"]
    for attempt in (
        lambda: client_a.table("study_progress").insert(
            {"user_id": user_a, "study_topic_id": hidden, "counter_done": 99}
        ).execute(),
        lambda: client_a.table("study_progress").upsert(
            {"user_id": user_a, "study_topic_id": world["topics"]["student_b"], "counter_done": 1},
            on_conflict="user_id,study_topic_id",
        ).execute(),
        lambda: client_a.table("study_topics").insert(
            {"scope": "student", "user_id": user_b, "track": world["tag"], "name": "probe", "est_minutes": 1}
        ).execute(),
    ):
        with pytest.raises(APIError) as exc_info:
            attempt()
        assert exc_info.value.code == "42501"
