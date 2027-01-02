"""Two made-up students for Nova's facts, forecast and chat tests: :func:`fresh_tables` (a new account,
nothing filled in) and :func:`complete_tables` (everything a plan depends on is known).

Topics are the seeded programming, DSA and OS curricula, so the sizes are those of the real app.
:class:`StudentDB` is the in-memory Supabase fake, with what the forecast's reads use as well and an
optional delay per request (for timing). No real person or data, no network.
"""

from __future__ import annotations

import time
from datetime import date
from typing import Any

from tests.level_check_data import catalog_rows, part_problem_ids
from tests.os_curriculum import planner_rows as os_rows
from tests.programming_dsa_curriculum import planner_rows as programming_dsa_rows
from tests.test_nova_activity_context import _FakeSupabase, _Query

ME = "11111111-1111-4111-8111-111111111111"
TODAY = date(2027, 1, 6)  # a Wednesday


class _StudentQuery(_Query):
    """``eq`` on an embedded column ("study_progress.user_id") is left to the code's own checks."""

    def eq(self, col: str, val: Any) -> _Query:
        return self if "." in col else super().eq(col, val)

    def execute(self) -> Any:
        fake = self._fake
        if isinstance(fake, StudentDB) and fake.delay.get(self._name, fake.default_delay):
            time.sleep(fake.delay.get(self._name, fake.default_delay))
        return super().execute()


class StudentDB(_FakeSupabase):
    def __init__(self, tables: dict[str, list[dict[str, Any]]], fail: set[str] | None = None,
                 delay: dict[str, float] | None = None, default_delay: float = 0.0) -> None:
        super().__init__(tables, fail=fail)
        self.delay = delay or {}
        self.default_delay = default_delay

    def table(self, name: str) -> _Query:
        return _StudentQuery(self, name)


def _topics(done: tuple[str, ...] = ()) -> list[dict[str, Any]]:
    """Every seeded track topic as load_forecast_data reads it; the first two of each track in ``done`` done."""
    rows = [dict(r) for r in [*programming_dsa_rows(), *os_rows()]]
    for track in done:
        for row in sorted((r for r in rows if r["track"] == track), key=lambda r: r["sort_order"])[:2]:
            row["study_progress"] = [{"user_id": ME, "status": "done", "counter_done": row.get("counter_total")}]
    for row in rows:
        row["is_active"] = True
        row.setdefault("is_optional", False)
    return rows


def fresh_tables() -> dict[str, list[dict[str, Any]]]:
    """A new account: a name, and nothing else."""
    return {
        "users": [{"id": ME, "full_name": "Asha", "academic_year": None, "branch": None, "current_semester": None,
                   "campus_id": None, "student_semesters": [], "student_tracks": [], "student_cgpa": None,
                   "student_coding_language": None, "student_problem_results": [], "career_units": []}],
        "study_topics": _topics(),
    }


def complete_tables() -> dict[str, list[dict[str, Any]]]:
    """Year 2 (2-2 open), DSA started and OS paused, every fact known, no placement study logged yet, so
    the forecast gives a provisional verdict."""
    semester = {"user_id": ME, "label": "2027-S2", "year_of_study": 2, "semester": 2, "starts_on": "2027-01-04",
                "ends_on": "2027-05-10", "closed_at": None, "credits": 20, "summary": None}
    language = {"user_id": ME, "language": "java"}
    results = [
        {"user_id": ME, "level_check_problem_id": i, "study_resource_id": None, "outcome": "could_not",
         "recorded_on": "2027-01-04", "created_at": f"2027-01-04T10:0{n}:00+00:00"}
        for n, i in enumerate(part_problem_ids("programming")[:1])
    ]
    goal = {"id": "c1", "user_id": ME, "name": "Backend internship", "description": None,
            "confirmed_at": "2026-12-01T00:00:00Z", "paused_at": None}
    parts, topics_with_resources = catalog_rows()
    topics = _topics(done=("dsa",))
    resources = {t["id"]: t for t in topics_with_resources}
    for row in topics:  # the level check's topic read uses the same table
        row.update({k: v for k, v in resources.get(row["id"], {}).items() if k not in row})
    return {
        "users": [{"id": ME, "full_name": "Asha", "academic_year": 2, "branch": "CSE", "current_semester": 2,
                   "campus_id": None, "student_semesters": [semester],
                   "student_tracks": [
                       {"user_id": ME, "track": "dsa", "started_on": "2027-01-02", "paused_at": None},
                       {"user_id": ME, "track": "os", "started_on": "2026-11-02", "paused_at": "2026-12-01T00:00:00Z"},
                   ],
                   "student_cgpa": {"user_id": ME, "current_cgpa": 8.1, "credits_completed": 60},
                   "student_coding_language": language, "student_problem_results": results, "career_units": [goal]}],
        "student_semesters": [semester],
        "student_coding_language": [language],
        "student_problem_results": results,
        "level_check_parts": parts,
        "study_topics": topics,
        "nova_config": [{"user_id": ME, "key": "capacity_hour_mapping",
                         "value": {"minutes_by_weekday": {str(d): 120 for d in range(1, 8)}}}],
        "career_units": [goal],
    }
