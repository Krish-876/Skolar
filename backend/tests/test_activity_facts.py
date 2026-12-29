"""Unit tests for ``nova.services.activity_facts`` (no network, no keys)."""

from __future__ import annotations

from datetime import date, timedelta
from typing import Any

from nova.services.activity_facts import build_activity_facts, current_streak, fetch_activity_rows


class _FakeResult:
    def __init__(self, data: list[dict[str, Any]]) -> None:
        self.data = data


class _FakeQuery:
    def __init__(self, rows: list[dict[str, Any]]) -> None:
        self._rows = rows
        self._filters: list[tuple[str, str, Any]] = []

    def select(self, _columns: str) -> _FakeQuery:
        return self

    def eq(self, col: str, val: Any) -> _FakeQuery:
        self._filters.append(("eq", col, val))
        return self

    def gte(self, col: str, val: Any) -> _FakeQuery:
        self._filters.append(("gte", col, val))
        return self

    def execute(self) -> _FakeResult:
        out = []
        for row in self._rows:
            keep = True
            for op, col, val in self._filters:
                if op == "eq" and row.get(col) != val:
                    keep = False
                elif op == "gte" and str(row.get(col, "")) < str(val):
                    keep = False
            if keep:
                out.append(row)
        return _FakeResult(out)


class _FakeRpc:
    """``activity_daily``: the rows of ``p_user_id`` in p_from .. p_to."""

    def __init__(self, rows: list[dict[str, Any]], params: dict[str, Any]) -> None:
        self._rows = rows
        self._params = params

    def execute(self) -> _FakeResult:
        p = self._params
        return _FakeResult([
            {k: v for k, v in r.items() if k != "user_id"}
            for r in self._rows
            if r["user_id"] == p["p_user_id"] and p["p_from"] <= r["day"] <= p["p_to"]
        ])


class _FakeSupabase:
    def __init__(self, tables: dict[str, list[dict[str, Any]]]) -> None:
        self._tables = tables
        self.rpc_calls: list[tuple[str, dict]] = []

    def table(self, name: str) -> _FakeQuery:
        return _FakeQuery(self._tables.get(name, []))

    def rpc(self, name: str, params: dict[str, Any]) -> _FakeRpc:
        self.rpc_calls.append((name, params))
        return _FakeRpc(self._tables.get(name, []), params)


def test_empty_data() -> None:
    today = date(2026, 10, 8)  # Thursday
    facts = build_activity_facts([], [], today=today, week_start_day=7)

    assert facts == {
        "tasks_planned_this_week": 0,
        "tasks_done_this_week": 0,
        "tasks_missed_this_week": 0,
        "tasks_rescheduled_this_week": 0,
        "focus_minutes_this_week": 0,
        "focus_minutes_last_week": 0,
        "current_streak_days": 0,
        "longest_gap_days_last_30": 30,
        "active_days_last_30": 0,
        "topics_touched_this_week": [],
        "behind_schedule": False,
    }


def test_full_week_on_track() -> None:
    # Week starts Sunday 2026-10-04; today is Saturday 2026-10-10
    today = date(2026, 10, 10)
    week_start = date(2026, 10, 4)

    tasks_rows = [
        {"week_start": "2026-10-04", "planned_for": "2026-10-04", "topic": "Graphs", "status": "done", "reschedule_count": 0},
        {"week_start": "2026-10-04", "planned_for": "2026-10-05", "topic": "DP", "status": "done", "reschedule_count": 0},
        {"week_start": "2026-10-04", "planned_for": "2026-10-06", "topic": "Trees", "status": "done", "reschedule_count": 1},
        {"week_start": "2026-10-04", "planned_for": "2026-10-08", "topic": "OS", "status": "pending", "reschedule_count": 0},
    ]
    daily_rows = [
        {"day": (week_start + timedelta(days=i)).isoformat(), "counted_focus_seconds": 1800}
        for i in range(7)
    ] + [
        {"day": "2026-09-30", "counted_focus_seconds": 3600},  # last week
    ]

    facts = build_activity_facts(tasks_rows, daily_rows, today=today, week_start_day=7)

    assert facts["tasks_planned_this_week"] == 4
    assert facts["tasks_done_this_week"] == 3
    assert facts["tasks_missed_this_week"] == 0
    assert facts["tasks_rescheduled_this_week"] == 1
    assert facts["focus_minutes_this_week"] == 210
    assert facts["focus_minutes_last_week"] == 60
    assert facts["current_streak_days"] == 7
    assert facts["active_days_last_30"] == 8
    assert facts["topics_touched_this_week"] == ["Graphs", "DP", "Trees"]
    assert facts["behind_schedule"] is False


def test_streak_that_breaks() -> None:
    today = date(2026, 10, 10)
    # Active today and yesterday (2-day streak), gap on Oct 8, active Oct 5-7 (3 days)
    daily_rows = [
        {"day": "2026-10-10", "counted_focus_seconds": 600},
        {"day": "2026-10-09", "counted_focus_seconds": 600},
        {"day": "2026-10-07", "counted_focus_seconds": 600},
        {"day": "2026-10-06", "counted_focus_seconds": 600},
        {"day": "2026-10-05", "counted_focus_seconds": 600},
    ]
    facts = build_activity_facts([], daily_rows, today=today, week_start_day=7)

    assert facts["current_streak_days"] == 2
    assert facts["active_days_last_30"] == 5
    # Window is Sep 11 .. Oct 10; Sep 11 .. Oct 4 = 24 consecutive inactive days
    assert facts["longest_gap_days_last_30"] == 24


def test_week_boundary_sunday() -> None:
    # Sunday 2026-10-04 is the start of the new week when week_start_day=7;
    # Saturday 2026-10-03 belongs to last week.
    today = date(2026, 10, 4)
    tasks_rows = [
        {"week_start": "2026-09-27", "planned_for": "2026-10-03", "topic": "LastWeek", "status": "done", "reschedule_count": 0},
        {"week_start": "2026-10-04", "planned_for": "2026-10-04", "topic": "ThisWeek", "status": "done", "reschedule_count": 0},
    ]
    daily_rows = [
        {"day": "2026-10-03", "counted_focus_seconds": 2400},
        {"day": "2026-10-04", "counted_focus_seconds": 1200},
    ]

    facts = build_activity_facts(tasks_rows, daily_rows, today=today, week_start_day=7)

    assert facts["tasks_planned_this_week"] == 1
    assert facts["tasks_done_this_week"] == 1
    assert facts["focus_minutes_this_week"] == 20
    assert facts["focus_minutes_last_week"] == 40
    assert facts["topics_touched_this_week"] == ["ThisWeek"]


def test_missed_tasks_and_behind_schedule() -> None:
    # Week starts Sunday 2026-10-04; today is Thursday 2026-10-08 (4 days elapsed > 3 -> after mid-week)
    today = date(2026, 10, 8)
    tasks_rows = [
        {"week_start": "2026-10-04", "planned_for": "2026-10-04", "topic": "A", "status": "done", "reschedule_count": 0},
        {"week_start": "2026-10-04", "planned_for": "2026-10-05", "topic": "B", "status": "missed", "reschedule_count": 2},
        {"week_start": "2026-10-04", "planned_for": "2026-10-06", "topic": "C", "status": "missed", "reschedule_count": 1},
        {"week_start": "2026-10-04", "planned_for": "2026-10-08", "topic": "D", "status": "pending", "reschedule_count": 0},
        {"week_start": "2026-10-04", "planned_for": "2026-10-08", "topic": "E", "status": "dropped", "reschedule_count": 0},
    ]

    facts = build_activity_facts(tasks_rows, [], today=today, week_start_day=7)

    assert facts["tasks_planned_this_week"] == 4
    assert facts["tasks_done_this_week"] == 1
    assert facts["tasks_missed_this_week"] == 2
    assert facts["tasks_rescheduled_this_week"] == 2
    assert facts["behind_schedule"] is True


def test_topics_truncation_and_max_count() -> None:
    today = date(2026, 10, 8)
    long_topic = "A" * 80
    tasks_rows = [
        {"week_start": "2026-10-04", "planned_for": "2026-10-05", "topic": long_topic, "status": "done", "reschedule_count": 0},
        *[
            {
                "week_start": "2026-10-04",
                "planned_for": "2026-10-06",
                "topic": f"Topic {i}",
                "status": "done",
                "reschedule_count": 0,
            }
            for i in range(12)
        ],
    ]

    facts = build_activity_facts(tasks_rows, [], today=today, week_start_day=7)
    topics = facts["topics_touched_this_week"]

    assert len(topics) == 10
    assert topics[0] == "A" * 60
    assert len(topics[0]) == 60


def test_rows_from_different_week_ignored() -> None:
    today = date(2026, 10, 8)
    tasks_rows = [
        {"week_start": "2026-09-20", "planned_for": "2026-09-21", "topic": "Old", "status": "done", "reschedule_count": 1},
        {"week_start": "2026-10-11", "planned_for": "2026-10-12", "topic": "Next", "status": "pending", "reschedule_count": 0},
    ]
    daily_rows = [
        {"day": "2026-09-21", "counted_focus_seconds": 3600},
    ]

    facts = build_activity_facts(tasks_rows, daily_rows, today=today, week_start_day=7)

    assert facts["tasks_planned_this_week"] == 0
    assert facts["tasks_done_this_week"] == 0
    assert facts["tasks_rescheduled_this_week"] == 0
    assert facts["focus_minutes_this_week"] == 0
    assert facts["focus_minutes_last_week"] == 0
    assert facts["topics_touched_this_week"] == []
    assert facts["active_days_last_30"] == 1


def test_fetch_activity_rows_uses_fake_supabase() -> None:
    today = date(2026, 10, 10)
    fake = _FakeSupabase(
        {
            "tasks": [
                {
                    "user_id": "u1",
                    "week_start": "2026-10-04",
                    "planned_for": "2026-10-08",
                    "topic": "DBMS",
                    "status": "done",
                    "reschedule_count": 0,
                },
                {
                    "user_id": "u2",
                    "week_start": "2026-10-04",
                    "planned_for": "2026-10-08",
                    "topic": "OtherUser",
                    "status": "done",
                    "reschedule_count": 0,
                },
                {
                    "user_id": "u1",
                    "week_start": "2026-08-01",
                    "planned_for": "2026-08-02",
                    "topic": "TooOld",
                    "status": "done",
                    "reschedule_count": 0,
                },
            ],
            "activity_daily": [
                {"user_id": "u1", "day": "2026-10-09", "sessions": 1, "counted_focus_seconds": 1500},
                {"user_id": "u2", "day": "2026-10-09", "sessions": 1, "counted_focus_seconds": 900},
                {"user_id": "u1", "day": "2025-10-10", "sessions": 1, "counted_focus_seconds": 1200},
                {"user_id": "u1", "day": "2025-10-11", "sessions": 0, "counted_focus_seconds": 600},
            ],
        }
    )

    tasks_rows, daily_rows = fetch_activity_rows(fake, "u1", today)  # type: ignore[arg-type]

    assert len(tasks_rows) == 1
    assert tasks_rows[0]["topic"] == "DBMS"
    # The year the app loads for the streak: 2025-10-11 .. 2026-10-10.
    assert fake.rpc_calls == [
        ("activity_daily", {"p_user_id": "u1", "p_from": "2025-10-11", "p_to": "2026-10-10"})
    ]
    assert [(r["day"], r["counted_focus_seconds"]) for r in daily_rows] == [("2026-10-09", 1500), ("2025-10-11", 600)]


def test_fetch_failure_of_daily_rows_is_empty() -> None:
    class _Down(_FakeSupabase):
        def rpc(self, name: str, params: dict[str, Any]) -> _FakeRpc:
            raise RuntimeError("down")

    tasks_rows, daily_rows = fetch_activity_rows(_Down({}), "u1", date(2026, 10, 10))  # type: ignore[arg-type]
    assert tasks_rows == [] and daily_rows == []


# --------------------------------------------------------------------------- #
# The streak and active days follow the app (streak.dart)
# --------------------------------------------------------------------------- #


def _days(*days: str, secs: int = 600) -> list[dict[str, Any]]:
    return [{"day": d, "sessions": 0, "counted_focus_seconds": secs} for d in days]


def test_streak_counts_from_yesterday_while_today_is_empty() -> None:
    facts = build_activity_facts([], _days("2026-10-09", "2026-10-08"), today=date(2026, 10, 10), week_start_day=7)
    assert facts["current_streak_days"] == 2


def test_streak_ends_after_a_full_missed_day() -> None:
    facts = build_activity_facts([], _days("2026-10-08", "2026-10-07"), today=date(2026, 10, 10), week_start_day=7)
    assert facts["current_streak_days"] == 0


def test_rest_days_neither_break_nor_extend_the_streak() -> None:
    # 2026-10-10 is a Saturday; Friday is a rest day (0 minutes), and studying on it adds nothing.
    minutes = {"mon": 60, "tue": 60, "wed": 60, "thu": 60, "fri": 0, "sat": 60, "sun": 60}
    rows = _days("2026-10-10", "2026-10-08", "2026-10-07")
    assert build_activity_facts([], rows, today=date(2026, 10, 10), week_start_day=7,
                                weekday_minutes=minutes)["current_streak_days"] == 3
    rows = _days("2026-10-10", "2026-10-09", "2026-10-08")
    assert build_activity_facts([], rows, today=date(2026, 10, 10), week_start_day=7,
                                weekday_minutes=minutes)["current_streak_days"] == 2
    # With no study minutes set, every day is a normal day.
    assert build_activity_facts([], _days("2026-10-10", "2026-10-08"), today=date(2026, 10, 10),
                                week_start_day=7, weekday_minutes={})["current_streak_days"] == 1


def test_streak_reaches_past_the_30_day_window() -> None:
    today = date(2026, 10, 10)
    rows = _days(*[(today - timedelta(days=i)).isoformat() for i in range(45)])
    facts = build_activity_facts([], rows, today=today, week_start_day=7)
    assert facts["current_streak_days"] == 45
    assert facts["active_days_last_30"] == 30
    assert facts["longest_gap_days_last_30"] == 0


def test_a_day_with_sessions_but_no_counted_focus_is_not_active() -> None:
    # A task completed today whose blocks were all done on earlier days.
    rows = [{"day": "2026-10-10", "sessions": 1, "counted_focus_seconds": 0}, *_days("2026-10-09")]
    facts = build_activity_facts([], rows, today=date(2026, 10, 10), week_start_day=7)
    assert facts["active_days_last_30"] == 1
    assert facts["current_streak_days"] == 1
    assert facts["focus_minutes_this_week"] == 10


def test_current_streak_matches_the_app_examples() -> None:
    today = date(2026, 10, 10)
    since = today - timedelta(days=364)
    assert current_streak(set(), today, since) == 0
    assert current_streak({today}, today, since) == 1
    assert current_streak({today - timedelta(days=1)}, today, since) == 1
    assert current_streak({today - timedelta(days=2)}, today, since) == 0
