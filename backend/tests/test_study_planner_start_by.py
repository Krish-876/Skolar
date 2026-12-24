"""Latest safe start (``start_by``) in the weekly planner.

No network, no keys. Reuses the helpers of test_study_planner_service.py. TODAY is Tuesday
2026-12-22 and every day has the same minutes, so weekdays do not matter here.

The boundary is checked without the service's own filler: the days before a start are filled
with the student's own tasks (fixed, no topic) and the whole plan is built again.
"""

from __future__ import annotations

from datetime import date, timedelta
from typing import Any

import pytest

from nova.services import study_planner_service as sps
from tests.test_study_planner_goals import goal, prof_with
from tests.test_study_planner_service import (
    ME,
    TODAY,
    US1,
    _five_hundred,
    build,
    hours,
    profile,
    raw,
    task,
    topic,
    user_subject,
)

DAILY = 60


def exams(**days: int) -> dict:
    return profile([user_subject(US1, exams={k: TODAY + timedelta(days=n) for k, n in days.items()})])


def plan(topics, *, prof=None, tasks=(), minutes: int = DAILY):
    return build(raw(topics, tasks=tasks, prof=prof or exams(quiz1=15), config=hours(minutes)))


def start_day(week) -> date:
    assert week.start_by is not None
    return date.fromisoformat(week.start_by["date"])


def waited(topics, start: date, *, prof=None, tasks=(), taken: dict[date, int] | None = None):
    """The plan when every day before ``start`` is filled with the student's own tasks."""
    taken = taken or {}
    filler = []
    day = TODAY
    while day < start:
        free = DAILY - taken.get(day, 0)
        if free > 0:
            filler.append(task(day=day, origin="student", minutes=free, title="Busy"))
        day += timedelta(days=1)
    return plan(topics, prof=prof, tasks=list(tasks) + filler)


def assert_boundary(topics, *, prof=None, tasks=(), taken=None) -> date:
    week = plan(topics, prof=prof, tasks=tasks)
    assert week.status == "on_track"
    day = start_day(week)
    assert waited(topics, day, prof=prof, tasks=tasks, taken=taken).status == "on_track"
    assert waited(topics, day + timedelta(days=1), prof=prof, tasks=tasks, taken=taken).status != "on_track"
    return day


# --------------------------------------------------------------------------- #
# The date
# --------------------------------------------------------------------------- #


def test_the_date_is_the_boundary_and_names_the_exam():
    topics = [topic(est=60, sort=i, exam="quiz1") for i in range(4)]
    day = assert_boundary(topics)
    assert TODAY < day < TODAY + timedelta(days=14)
    week = plan(topics)
    # The exam date itself is shown (the deadline is the day before it).
    assert week.start_by["limited_by"] == {"label": "DSA Quiz 1", "date": (TODAY + timedelta(days=15)).isoformat()}
    assert week.as_response()["start_by"] == week.start_by


def test_two_deadlines_the_later_one_is_binding():
    prof = exams(quiz1=6, compre=20)
    quiz = [topic(est=30, sort=0, exam="quiz1")]
    compre = [topic(est=150, sort=1 + i, exam="compre") for i in range(6)]
    day = assert_boundary(quiz + compre, prof=prof)
    week = plan(quiz + compre, prof=prof)
    assert week.start_by["limited_by"]["label"] == "DSA Compre"
    # The quiz alone could wait longer than the compre allows.
    assert start_day(plan(quiz, prof=prof)) > day


def test_an_undated_prerequisite_of_dated_work_counts():
    first = topic(est=240, sort=0)  # no exam, no date
    dated = topic(est=60, sort=1, exam="quiz1", prereqs=[first["id"]])
    alone = topic(est=60, sort=1, exam="quiz1")
    with_prereq = assert_boundary([first, dated])
    assert with_prereq < start_day(plan([alone]))
    assert plan([first, dated]).start_by["limited_by"]["label"] == "DSA Quiz 1"


def test_undated_work_with_nothing_dated_after_it_does_not_move_the_date():
    dated = [topic(est=60, sort=i, exam="quiz1") for i in range(3)]
    extra = [topic(est=300, sort=10)]  # undated, nothing needs it
    assert start_day(plan(dated + extra)) == start_day(plan(dated))


def test_student_tasks_bring_the_date_earlier():
    topics = [topic(est=60, sort=i, exam="quiz1") for i in range(4)]
    base = start_day(plan(topics))
    mine = [task(day=TODAY + timedelta(days=n), origin="student", minutes=40, title="Lab") for n in range(1, 12)]
    taken = {TODAY + timedelta(days=n): 40 for n in range(1, 12)}
    day = assert_boundary(topics, tasks=mine, taken=taken)
    assert day < base


def test_goal_blocks_bring_the_date_earlier():
    # Goal blocks are reserved inside the plan's 7 days only, so the date must fall in them.
    topics = [topic(est=100, sort=i, exam="quiz1") for i in range(5)]
    base = start_day(plan(topics, prof=exams(quiz1=8), minutes=120))
    assert TODAY < base < TODAY + timedelta(days=6)
    prof = {**exams(quiz1=8), "student_goals": prof_with(goal(minutes=180))["student_goals"]}
    week = plan(topics, prof=prof, minutes=120)
    assert week.status == "on_track"
    assert any(p["study_topic_id"] is None for p in week.payload)  # the goal is planned
    assert start_day(week) < base


def test_start_today_when_there_is_no_room_to_wait():
    topics = [topic(est=60, sort=i, exam="quiz1") for i in range(3)]
    week = plan(topics, prof=exams(quiz1=4))
    assert week.status == "on_track"
    assert week.start_by["date"] == TODAY.isoformat()


def test_a_target_date_is_named_by_its_topic():
    t = topic(est=120, name="Graphs", progress={"target_date": (TODAY + timedelta(days=9)).isoformat()})
    week = plan([t])
    assert week.start_by["limited_by"] == {"label": "Graphs", "date": (TODAY + timedelta(days=9)).isoformat()}


# --------------------------------------------------------------------------- #
# Null cases
# --------------------------------------------------------------------------- #


def test_null_when_not_on_track():
    tight = [topic(est=120, sort=i, exam="quiz1") for i in range(6)]
    week = plan(tight, prof=exams(quiz1=4))
    assert week.status != "on_track"
    assert week.start_by is None and week.as_response()["start_by"] is None


def test_null_when_nothing_has_a_hard_date():
    week = plan([topic(est=60), topic(est=90)])
    assert week.status == "on_track" and week.start_by is None


def test_null_when_only_track_weeks_are_dated():
    started = (TODAY - timedelta(days=3)).isoformat()
    prof = profile(tracks=[{"user_id": ME, "track": "dsa", "started_on": started, "paused_at": None}])
    week = plan([topic(subject=None, track="dsa", week=3, est=60)], prof=prof)
    assert week.status == "on_track" and week.start_by is None


def test_null_without_study_hours():
    week = build(raw([topic(est=60, exam="quiz1")], prof=exams(quiz1=15), config=[]))
    assert week.status == "needs_hours" and week.start_by is None


def test_null_without_topics():
    week = plan([])
    assert week.status == "needs_topics" and week.start_by is None


def test_helper_null_without_minutes():
    t = sps.choose_topics(raw([topic(est=60, exam="quiz1")], prof=exams(quiz1=15)), ME, TODAY).topics
    setup = sps.PlanSetup(TODAY, dict.fromkeys(range(7), 0), (), 0, 600)
    assert sps.start_by(t, setup) is None


# --------------------------------------------------------------------------- #
# Nothing else changes
# --------------------------------------------------------------------------- #


def _without(response: dict[str, Any]) -> dict[str, Any]:
    return {k: v for k, v in response.items() if k != "start_by"}


@pytest.mark.parametrize("with_goal", [False, True])
def test_plan_ids_payload_and_status_are_unchanged(monkeypatch, with_goal):
    first = topic(est=200, sort=0)
    topics = [first, topic(est=60, sort=1, exam="quiz1", prereqs=[first["id"]]),
              topic(est=90, sort=2, exam="compre")]
    prof = exams(quiz1=12, compre=30)
    if with_goal:
        prof = {**prof, "student_goals": prof_with(goal(minutes=120))["student_goals"]}
    old = [task(day=TODAY + timedelta(days=2), topic_id=first["id"], minutes=60),
           task(day=TODAY, topic_id=first["id"], minutes=30),
           task(day=TODAY + timedelta(days=3), origin="student", minutes=20)]
    r = raw(topics, tasks=old, prof=prof, config=hours(DAILY))
    with_it = build(r)
    assert with_it.start_by is not None
    monkeypatch.setattr(sps, "start_by", lambda *a, **k: None)
    without = build(r)
    assert without.start_by is None
    assert with_it.payload == without.payload
    assert with_it.changes == without.changes and with_it.should_save == without.should_save
    assert _without(with_it.as_response()) == _without(without.as_response())
    assert not any(i["id"].startswith("~waiting~") for d in with_it.days.values() for i in d)
    assert not any(p["id"].startswith("~waiting~") for p in with_it.payload)


def test_five_hundred_topics_cost_at_most_two_more_planner_runs(monkeypatch):
    prof = exams(quiz1=60, compre=120)
    r = raw(_five_hundred(lambda i: 10 + (i % 5) * 5, 60, 120), prof=prof, config=hours(240))
    runs = []
    real = sps.run_planner

    def counted(*a, **k):
        runs.append(1)
        return real(*a, **k)

    monkeypatch.setattr(sps, "run_planner", counted)
    week = build(r)
    assert week.status == "on_track" and week.start_by is not None
    assert len(runs) <= 3, len(runs)
