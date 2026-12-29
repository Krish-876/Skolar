"""Unit tests for Nova's activity context: today, activity, open_tasks, study_minutes_by_weekday.

No network, no keys: Supabase is a small in-memory fake.
"""

from __future__ import annotations

import json
import logging
from datetime import date, datetime, timedelta, timezone
from typing import Any

import pytest

from nova.schemas.facts_snapshot import FactsSnapshot
from nova.services import facts_service as fs
from nova.services import facts_state
from nova.services.local_date import student_today
from nova.services.reasoning_service import _compress_snapshot

ME = "11111111-1111-4111-8111-111111111111"
OTHER = "22222222-2222-4222-8222-222222222222"
TODAY = date(2026, 12, 23)  # Wednesday


# --------------------------------------------------------------------------- #
# Fake Supabase
# --------------------------------------------------------------------------- #


class _Result:
    def __init__(self, data: list[dict[str, Any]]) -> None:
        self.data = data


class _Query:
    """Applies eq / gte / lte / in_ / is_ filters, order and limit. ``or_`` is recorded but not applied,
    like a service-role read that returns more than the student may see; with ``leaky`` no filter is
    applied at all, so only the code's own ownership checks stand between the student and other rows."""

    def __init__(self, fake: _FakeSupabase, name: str) -> None:
        self._fake = fake
        self._name = name
        self._filters: list[tuple[str, str, Any]] = []
        self._order: str | None = None
        self._limit: int | None = None
        self._negate = False

    @property
    def not_(self) -> _Query:
        self._negate = True
        return self

    def select(self, *_args: Any, **_kwargs: Any) -> _Query:
        return self

    def _add(self, op: str, col: str, val: Any) -> _Query:
        self._filters.append((("not_" if self._negate else "") + op, col, val))
        self._negate = False
        return self

    def eq(self, col: str, val: Any) -> _Query:
        return self._add("eq", col, val)

    def gte(self, col: str, val: Any) -> _Query:
        return self._add("gte", col, val)

    def lte(self, col: str, val: Any) -> _Query:
        return self._add("lte", col, val)

    def in_(self, col: str, vals: list[Any]) -> _Query:
        return self._add("in", col, vals)

    def is_(self, col: str, val: Any) -> _Query:
        return self._add("is", col, val)

    def or_(self, expr: str) -> _Query:
        return self._add("or", "", expr)

    def order(self, col: str, desc: bool = False) -> _Query:
        self._order = col
        return self

    def limit(self, n: int) -> _Query:
        self._limit = n
        return self

    def _keep(self, row: dict[str, Any]) -> bool:
        for op, col, val in self._filters:
            have = row.get(col)
            if op == "eq" and have != val:
                return False
            if op == "gte" and str(have) < str(val):
                return False
            if op == "lte" and str(have) > str(val):
                return False
            if op == "in" and have not in val:
                return False
            if op == "is" and val == "null" and have is not None:
                return False
            if op == "not_is" and val == "null" and have is None:
                return False
        return True

    def execute(self) -> _Result:
        self._fake.queries.append((self._name, list(self._filters)))
        if self._name in self._fake.fail:
            raise RuntimeError(f"{self._name} is down")
        rows = list(self._fake.tables.get(self._name, []))
        if not self._fake.leaky:
            rows = [r for r in rows if self._keep(r)]
        if self._order:
            rows.sort(key=lambda r: str(r.get(self._order or "")))
        if self._limit is not None:
            rows = rows[: self._limit]
        return _Result(rows)


class _FakeSupabase:
    def __init__(
        self,
        tables: dict[str, list[dict[str, Any]]] | None = None,
        fail: set[str] | None = None,
        leaky: bool = False,
    ) -> None:
        self.tables = tables or {}
        self.fail = fail or set()
        self.leaky = leaky
        self.queries: list[tuple[str, list[tuple[str, str, Any]]]] = []

    def table(self, name: str) -> _Query:
        return _Query(self, name)

    def rpc(self, name: str, params: dict[str, Any]) -> _Query:
        """``activity_daily(p_user_id, p_from, p_to)``: rows of ``tables[name]`` read like a
        table filtered by user and day (recorded like one, so the user filter can be checked)."""
        query = _Query(self, name)
        query.eq("user_id", params["p_user_id"]).gte("day", params["p_from"]).lte("day", params["p_to"])
        return query


def _task(planned_for: date, title: str = "Revise joins", user_id: str = ME, **extra: Any) -> dict[str, Any]:
    row = {
        "id": f"task-{title}-{planned_for}",
        "user_id": user_id,
        "user_subject_id": "us-1",
        "study_topic_id": "st-1",
        "week_start": None,
        "planned_for": planned_for.isoformat(),
        "title": title,
        "topic": "DBMS",
        "status": "pending",
        "timer_seconds": 1500,
        "origin": "nova",
        "reschedule_count": 0,
        "reason": "exam soon",
    }
    row.update(extra)
    return row


def _config(key: str, value: Any, user_id: str | None = ME) -> dict[str, Any]:
    return {"user_id": user_id, "key": key, "value": value}


def _week(minutes: int) -> dict[str, Any]:
    return {"minutes_by_weekday": {str(d): minutes for d in range(1, 8)}}


def _snapshot(**extra: Any) -> FactsSnapshot:
    base: dict[str, Any] = {
        "snapshot_taken_at": datetime(2026, 12, 23, 9, tzinfo=timezone.utc),
        "full_name": None,
        "academic_year": None,
        "branch": None,
        "current_semester": None,
        "dual_branch": None,
        "study_capacity": None,
        "user_subjects": [],
        "user_subject_exams": [],
        "capacity_today": [],
        "staleness_tracker": [],
        "standing_flags": [],
        "situation_flags": [],
        "nova_history": [],
        "career_units": [],
        "question_results": [],
        "user_topic_weights": [],
        "study_plans": [],
        "topics": [],
    }
    base.update(extra)
    return FactsSnapshot(**base)


# --------------------------------------------------------------------------- #
# Schema defaults
# --------------------------------------------------------------------------- #


def test_snapshot_defaults_are_empty():
    snap = _snapshot()
    assert snap.today is None
    assert snap.activity == {}
    assert snap.open_tasks == []
    assert snap.study_minutes_by_weekday == {}


# --------------------------------------------------------------------------- #
# Today in Asia/Kolkata
# --------------------------------------------------------------------------- #


def test_student_today_crosses_midnight_at_1830_utc():
    assert student_today(datetime(2026, 12, 23, 18, 29, tzinfo=timezone.utc)) == date(2026, 12, 23)
    assert student_today(datetime(2026, 12, 23, 18, 30, tzinfo=timezone.utc)) == date(2026, 12, 24)


def test_student_today_rejects_naive_datetime():
    with pytest.raises(ValueError):
        student_today(datetime(2026, 12, 23, 12, 0))


def test_open_tasks_use_india_date_not_utc(monkeypatch):
    # 19:00 UTC on the 23rd is 00:30 on the 24th in India: the 23rd's task is no longer open.
    monkeypatch.setattr(fs, "student_today", lambda: student_today(datetime(2026, 12, 23, 19, tzinfo=timezone.utc)))
    fake = _FakeSupabase({"tasks": [_task(date(2026, 12, 23), "yesterday"), _task(date(2026, 12, 24), "today")]})
    fields = fs._activity_fields(fake, ME)
    assert fields["today"] == "2026-12-24"
    assert [t["title"] for t in fields["open_tasks"]] == ["today"]


# --------------------------------------------------------------------------- #
# open_tasks
# --------------------------------------------------------------------------- #


def test_open_tasks_window_status_order_and_projection():
    rows = [
        _task(TODAY + timedelta(days=6), "last day"),
        _task(TODAY + timedelta(days=7), "too late"),
        _task(TODAY - timedelta(days=1), "overdue"),
        _task(TODAY, "today", timer_seconds=3600, origin="student"),
        _task(TODAY + timedelta(days=1), "done one", status="done"),
        _task(TODAY + timedelta(days=2), "missed one", status="missed"),
    ]
    tasks = fs._fetch_open_tasks(_FakeSupabase({"tasks": rows}), ME, TODAY)
    assert [t["title"] for t in tasks] == ["today", "last day"]
    assert tasks[0] == {
        "title": "today",
        "subject": "DBMS",
        "planned_for": "2026-12-23",
        "minutes": 60,
        "origin": "student",
    }


def test_open_tasks_capped_at_20_soonest_first():
    rows = [_task(TODAY + timedelta(days=i % 7), f"t{i:02d}") for i in range(30)]
    rows.reverse()
    tasks = fs._fetch_open_tasks(_FakeSupabase({"tasks": rows}), ME, TODAY)
    assert len(tasks) == fs.MAX_OPEN_TASKS
    days = [t["planned_for"] for t in tasks]
    assert days == sorted(days)


def test_open_tasks_long_text_truncated():
    tasks = fs._fetch_open_tasks(_FakeSupabase({"tasks": [_task(TODAY, "x" * 500)]}), ME, TODAY)
    assert len(tasks[0]["title"]) == 80


def test_open_tasks_exclude_other_users_rows_even_if_the_query_leaks():
    rows = [_task(TODAY, "mine"), _task(TODAY, "theirs", user_id=OTHER)]
    fake = _FakeSupabase({"tasks": rows}, leaky=True)
    tasks = fs._fetch_open_tasks(fake, ME, TODAY)
    assert [t["title"] for t in tasks] == ["mine"]
    assert ("eq", "user_id", ME) in fake.queries[0][1]


def test_open_tasks_empty_when_no_rows():
    assert fs._fetch_open_tasks(_FakeSupabase(), ME, TODAY) == []


def test_open_tasks_fetch_failure_is_empty_and_logged(caplog):
    with caplog.at_level(logging.WARNING):
        assert fs._fetch_open_tasks(_FakeSupabase(fail={"tasks"}), ME, TODAY) == []
    assert "open tasks" in caplog.text


# --------------------------------------------------------------------------- #
# nova_config: study minutes and week start
# --------------------------------------------------------------------------- #


def test_study_minutes_user_row_beats_global():
    config = [_config("capacity_hour_mapping", _week(30), None), _config("capacity_hour_mapping", _week(90))]
    assert fs.study_minutes_from_config(config, ME) == dict.fromkeys(fs._WEEKDAY_KEYS, 90)


def test_study_minutes_global_when_user_row_missing_or_unreadable():
    glob = _config("capacity_hour_mapping", {"minutes_by_weekday": {"1": 60, "7": 999}}, None)
    expected = {"mon": 60, "tue": 0, "wed": 0, "thu": 0, "fri": 0, "sat": 0, "sun": 720}
    assert fs.study_minutes_from_config([glob], ME) == expected
    assert fs.study_minutes_from_config([glob, _config("capacity_hour_mapping", "junk")], ME) == expected


def test_study_minutes_empty_without_config():
    assert fs.study_minutes_from_config([], ME) == {}


def test_week_start_day_rules():
    glob = _config("week_start_day", 3, None)
    assert fs.week_start_day_from_config([], ME) == 7
    assert fs.week_start_day_from_config([glob], ME) == 3
    assert fs.week_start_day_from_config([glob, _config("week_start_day", 1)], ME) == 1
    assert fs.week_start_day_from_config([_config("week_start_day", "+02")], ME) == 2
    # An invalid own row gives 7; it does not fall through to the global row (same as the add_task RPC).
    for bad in (0, 8, 3.0, True, "x", None, [1]):
        assert fs.week_start_day_from_config([glob, _config("week_start_day", bad)], ME) == 7


def test_config_excludes_other_users_rows():
    rows = [
        _config("capacity_hour_mapping", _week(300), OTHER),
        _config("week_start_day", 1, OTHER),
        _config("capacity_hour_mapping", _week(60), None),
    ]
    fake = _FakeSupabase({"nova_config": rows})
    config = fs._fetch_nova_config(fake, ME)
    assert all(r["user_id"] in (None, ME) for r in config)
    assert fs.study_minutes_from_config(config, ME)["mon"] == 60
    assert fs.week_start_day_from_config(config, ME) == 7
    assert any(op == "or" and f"user_id.eq.{ME}" in val for op, _col, val in fake.queries[0][1])


def test_config_not_fetched_for_non_uuid_user():
    fake = _FakeSupabase({"nova_config": [_config("week_start_day", 1, None)]})
    assert fs._fetch_nova_config(fake, "not-a-uuid") == []
    assert fake.queries == []


def test_config_fetch_failure_is_empty_and_logged(caplog):
    with caplog.at_level(logging.WARNING):
        assert fs._fetch_nova_config(_FakeSupabase(fail={"nova_config"}), ME) == []
    assert "nova_config" in caplog.text


# --------------------------------------------------------------------------- #
# activity
# --------------------------------------------------------------------------- #


def test_activity_empty_dict_when_no_rows():
    assert fs._build_activity(_FakeSupabase(), ME, TODAY, 7) == {}


def test_activity_empty_dict_and_logged_when_fetch_fails(caplog):
    with caplog.at_level(logging.WARNING):
        assert fs._build_activity(_FakeSupabase(fail={"tasks", "activity_daily"}), ME, TODAY, 7) == {}
    assert "tasks" in caplog.text and "activity_daily" in caplog.text


def test_activity_uses_configured_week_start_and_excludes_other_users():
    # Monday start: this week is Mon 21 .. Sun 27. Sunday start would put Mon 21's task in the same
    # week too, so the Sunday-20 task is what tells the two apart.
    tables = {
        "tasks": [
            _task(date(2026, 12, 20), "sunday", status="done", completed_at="2026-12-20T10:00:00+00:00"),
            _task(date(2026, 12, 21), "monday", status="done", completed_at="2026-12-21T10:00:00+00:00"),
            _task(date(2026, 12, 22), "theirs", user_id=OTHER, status="done"),
        ],
        "activity_daily": [
            {"user_id": ME, "day": "2026-12-22", "sessions": 1, "counted_focus_seconds": 1800},
            {"user_id": OTHER, "day": "2026-12-22", "sessions": 1, "counted_focus_seconds": 36000},
        ],
        "nova_config": [_config("week_start_day", 1)],
    }
    fields = fs._activity_fields(_FakeSupabase(tables), ME, TODAY)
    activity = fields["activity"]
    assert activity["tasks_done_this_week"] == 1
    assert activity["focus_minutes_this_week"] == 30
    # Only yesterday (the 22nd) was active: the streak still counts it while today is empty, as the app does.
    assert activity["current_streak_days"] == 1
    assert set(activity) >= {"tasks_planned_this_week", "behind_schedule", "active_days_last_30"}


def test_activity_fields_send_no_ids_or_user_id():
    tables = {
        "tasks": [_task(TODAY, "Normalization drill", status="pending")],
        "activity_daily": [{"user_id": ME, "day": "2026-12-22", "sessions": 1, "counted_focus_seconds": 600}],
        "nova_config": [_config("capacity_hour_mapping", _week(60))],
    }
    fields = fs._activity_fields(_FakeSupabase(tables), ME, TODAY)
    dumped = json.dumps(fields)
    for needle in (ME, "task-", "us-1", "st-1", '"id"', "user_id", "user_subject_id", "study_topic_id"):
        assert needle not in dumped


def test_every_new_query_filters_by_user():
    fake = _FakeSupabase()
    fs._activity_fields(fake, ME, TODAY)
    touched = {name for name, _ in fake.queries}
    assert touched == {"tasks", "activity_daily", "nova_config"}
    for name, filters in fake.queries:
        by_eq = ("eq", "user_id", ME) in filters
        by_or = any(op == "or" and f"user_id.eq.{ME}" in val for op, _c, val in filters)
        assert by_eq or by_or, name


# --------------------------------------------------------------------------- #
# get_facts_snapshot / fetch_partial / facts_state
# --------------------------------------------------------------------------- #


def test_get_facts_snapshot_with_no_activity_data(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    snap = fs.get_facts_snapshot(_FakeSupabase(), ME)
    assert snap.today == "2026-12-23"
    assert snap.activity == {}
    assert snap.open_tasks == []
    assert snap.study_minutes_by_weekday == {}


def test_get_facts_snapshot_survives_activity_failures(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    snap = fs.get_facts_snapshot(_FakeSupabase(fail={"tasks", "activity_daily", "nova_config"}), ME)
    assert snap.activity == {} and snap.open_tasks == [] and snap.study_minutes_by_weekday == {}


def test_get_facts_snapshot_fills_new_fields(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    tables = {
        "tasks": [_task(TODAY, "Revise joins")],
        "nova_config": [_config("capacity_hour_mapping", _week(120))],
    }
    snap = fs.get_facts_snapshot(_FakeSupabase(tables), ME)
    assert [t["title"] for t in snap.open_tasks] == ["Revise joins"]
    assert snap.activity["tasks_planned_this_week"] == 1
    assert snap.study_minutes_by_weekday["wed"] == 120


@pytest.mark.parametrize("table", ["tasks", "activity_log", "focus_blocks", "nova_config"])
def test_fetch_partial_rebuilds_activity_fields(monkeypatch, table):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    fake = _FakeSupabase({"tasks": [_task(TODAY)]})
    patch = fs.fetch_partial(fake, ME, {table}, facts_state._TABLE_TO_FIELDS)
    assert set(patch) == {"today", "activity", "open_tasks", "study_minutes_by_weekday"}
    assert set(patch) == set(facts_state._TABLE_TO_FIELDS[table])
    assert patch["open_tasks"][0]["title"] == "Revise joins"


def test_fetch_partial_leaves_activity_alone_for_other_tables():
    patch = fs.fetch_partial(_FakeSupabase(), ME, {"study_plans"}, facts_state._TABLE_TO_FIELDS)
    assert not set(patch) & {"today", "activity", "open_tasks", "study_minutes_by_weekday"}


def test_facts_state_accepts_new_tables(monkeypatch):
    state = facts_state.FactsState(_FakeSupabase(), ME)
    for table in ("tasks", "activity_log", "focus_blocks", "nova_config"):
        state.mark_dirty(table)
    assert state._dirty == {"tasks", "activity_log", "focus_blocks", "nova_config"}


# --------------------------------------------------------------------------- #
# Reasoning tiers
# --------------------------------------------------------------------------- #


def _rich_snapshot() -> FactsSnapshot:
    open_tasks = [
        {"title": f"t{i}", "subject": "DBMS", "planned_for": "2026-12-23", "minutes": 25, "origin": "nova"}
        for i in range(15)
    ]
    return _snapshot(
        today="2026-12-23",
        activity={"tasks_planned_this_week": 6, "tasks_done_this_week": 2, "behind_schedule": False},
        open_tasks=open_tasks,
        study_minutes_by_weekday=dict.fromkeys(fs._WEEKDAY_KEYS, 90),
    )


def test_tier_2_keeps_new_fields_whole():
    snap = _rich_snapshot()
    out = _compress_snapshot(snap, 2)
    assert out["today"] == "2026-12-23"
    assert out["activity"] == snap.activity
    assert out["open_tasks"] == snap.open_tasks
    assert out["study_minutes_by_weekday"] == snap.study_minutes_by_weekday


def test_tier_3_keeps_new_fields_with_open_tasks_capped():
    snap = _rich_snapshot()
    out = _compress_snapshot(snap, 3)
    assert out["today"] == "2026-12-23"
    assert out["activity"] == snap.activity
    assert out["open_tasks"] == snap.open_tasks[:10]
    assert out["study_minutes_by_weekday"] == snap.study_minutes_by_weekday


@pytest.mark.parametrize("tier", [2, 3])
def test_tiers_keep_empty_defaults(tier):
    out = _compress_snapshot(_snapshot(), tier)
    assert out["activity"] == {} and out["open_tasks"] == [] and out["study_minutes_by_weekday"] == {}
