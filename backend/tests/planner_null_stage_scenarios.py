"""Planner scenarios with no study_topics.stage anywhere, for the "identical to before" check.

tests/fixtures/planner_null_stage_golden.json holds build_week_plan(...).as_response() for each
scenario, produced by the planner as it was BEFORE knowledge levels were added (master at 071be85).
Every id here is fixed, so the output is deterministic whatever order tests run in.

"fixed_tasks_reuse_and_activity" and "everything" were regenerated when timer blocks started to count
before a task is finished: they log 30 minutes on a pending 40-minute task for today, which the planner
used to count twice (as focused time on the topic and as the task's full 40 minutes reserved). It now
reserves the 10 minutes left, so those two plans changed; the others did not.
"""

from __future__ import annotations

from datetime import date, timedelta

from tests.test_study_planner_service import (
    CAMPUS,
    CUSTOM,
    ME,
    OTHER,
    OTHER_CAMPUS,
    SUBJ2,
    TODAY,
    US1,
    US2,
    US_CUSTOM,
    hours,
    profile,
    raw,
    task,
    topic,
    uid,
    user_subject,
)
from nova.services.study_planner_service import RawPlanData


def t(n: int) -> str:
    return uid(90000 + n)


def k(n: int) -> str:
    return uid(95000 + n)


def _track(name: str, started: date, paused: bool = False) -> dict:
    return {"user_id": ME, "track": name, "started_on": started.isoformat(),
            "paused_at": "2026-12-01T00:00:00+00:00" if paused else None}


def null_stage_scenarios() -> dict[str, RawPlanData]:
    exam = TODAY + timedelta(days=5)
    subjects = [
        user_subject(US1, exams={"midsem": exam}),
        user_subject(US2, SUBJ2, short="OS", exams={"compre": TODAY + timedelta(days=20)}),
        user_subject(US_CUSTOM, None, custom=CUSTOM),
    ]
    prof = profile(subjects, tracks=[_track("dsa", TODAY - timedelta(days=21)),
                                     _track("web", TODAY - timedelta(days=3), paused=True)])

    chain = [
        topic(tid=t(1), scope="base", exam="midsem", est=120, sort=1),
        topic(tid=t(2), scope="base", exam="midsem", est=90, sort=2, prereqs=(t(1),)),
        topic(tid=t(3), scope="college", campus=CAMPUS, subject=SUBJ2, exam="compre", est=150, sort=3,
              prereqs=(t(2),), progress={"status": "in_progress"}),
        topic(tid=t(4), scope="base", subject=SUBJ2, est=60, sort=4, progress={"status": "done"}),
        topic(tid=t(5), scope="base", subject=SUBJ2, est=45, sort=5, prereqs=(t(4), t(6)),
              progress={"counter_done": 0}),
        topic(tid=t(6), scope="base", subject=SUBJ2, est=30, sort=6, progress={"status": "skipped"}),
    ]
    tracks = [
        topic(tid=t(10), scope="base", subject=None, track="dsa", week=1, est=100, sort=1),
        topic(tid=t(11), scope="base", subject=None, track="dsa", week=2, est=80, sort=2, prereqs=(t(10),)),
        topic(tid=t(12), scope="base", subject=None, track="dsa", week=5, est=60, sort=3),
        topic(tid=t(13), scope="base", subject=None, track="web", week=1, est=60, sort=1),
        topic(tid=t(14), scope="base", subject=None, track="ml", week=1, est=60, sort=1),
    ]
    unreadable = [
        topic(tid=t(20), scope="college", campus=OTHER_CAMPUS, exam="midsem", est=50),
        topic(tid=t(21), scope="base", exam="midsem", est=70, prereqs=(t(20), t(22))),
        topic(tid=t(22), scope="student", user=OTHER, est=40),
        topic(tid=t(23), scope="base", subject=uid(29), est=40),  # subject not enrolled
        topic(tid=t(24), scope="base", est=40, prereqs=(t(23),), active=True),
        topic(tid=t(25), scope="base", est=40, active=False),
    ]
    cycle = [
        topic(tid=t(30), scope="student", est=40, prereqs=(t(31),)),
        topic(tid=t(31), scope="student", est=40, prereqs=(t(30),)),
        topic(tid=t(32), scope="student", est=40, prereqs=(t(30),)),
    ]
    heavy = [
        topic(tid=t(40 + i), scope="base", exam="midsem", est=600, sort=i, optional=(i % 2 == 0),
              progress={"target_date": (TODAY + timedelta(days=2)).isoformat()} if i == 0 else None)
        for i in range(6)
    ]
    fixed_tasks = [
        task(tid=k(1), day=TODAY, topic_id=t(1), origin="nova", minutes=40),
        task(tid=k(2), day=TODAY + timedelta(days=2), topic_id=t(2), origin="nova", minutes=60),
        task(tid=k(3), day=TODAY - timedelta(days=2), topic_id=t(1), origin="nova", minutes=30),
        task(tid=k(4), day=TODAY + timedelta(days=1), origin="student", minutes=45),
        task(tid=k(5), day=TODAY - timedelta(days=10), topic_id=t(3), origin="nova", minutes=30),
        task(tid=k(6), day=TODAY + timedelta(days=3), topic_id=t(5), origin="nova", minutes=30, status="done"),
        task(tid=k(7), day=TODAY + timedelta(days=1), user=OTHER, minutes=30),
    ]
    activity = [
        {"id": k(50), "user_id": ME, "duration_seconds": 1800, "completed_on": TODAY.isoformat(),
         "task_id": k(1), "tasks": {"study_topic_id": t(1)}},
        {"id": k(51), "user_id": ME, "duration_seconds": 2400, "completed_on": (TODAY - timedelta(days=1)).isoformat(),
         "task_id": k(3), "tasks": {"study_topic_id": t(3)}},
    ]

    return {
        "chain_exam_and_progress": raw(chain, prof=prof),
        "tracks_active_paused_missing": raw(tracks, prof=prof),
        "unreadable_and_not_enrolled_prereqs": raw(unreadable + chain[:2], prof=prof),
        "prerequisite_cycle": raw(cycle, prof=prof),
        "infeasible_with_options": raw(heavy, prof=prof, config=hours(60)),
        "fixed_tasks_reuse_and_activity": raw(chain + tracks, tasks=fixed_tasks, activity=activity, prof=prof),
        "needs_hours": raw(chain, prof=prof, config=[]),
        "needs_topics": raw([], tasks=fixed_tasks, prof=prof),
        "everything": raw(chain + tracks + unreadable + cycle, tasks=fixed_tasks, activity=activity, prof=prof,
                          config=hours({1: 90, 2: 60, 3: 0, 4: 120, 5: 60, 6: 30, 7: 0})),
    }
