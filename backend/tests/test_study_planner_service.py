"""Unit tests for nova.services.study_planner_service and POST /study-plan/{user_id}/week.

No network, no keys. The fake Supabase client below IGNORES every filter and returns all rows of a
table, other students' rows included, so these tests prove the service's own ownership checks. It
does honour range() and count, so pagination is tested for real. The PostgREST filter strings are
exercised against a real stack in test_study_planner_local_stack.py.
"""

from __future__ import annotations

import time as _time
import uuid
from datetime import date, datetime, timedelta, timezone
from types import SimpleNamespace
from collections.abc import Callable
from typing import Any
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

from nova.services import study_planner_service as sps
from nova.services.study_planner_service import (
    ELAPSED_BLOCK_ID,
    PlanRequestError,
    RawPlanData,
    build_week_plan,
    choose_topics,
    minutes_left_today,
    new_task_id,
    plan_dates,
    plan_week,
    run_planner,
    weekday_minutes,
)

IST = timezone(timedelta(hours=5, minutes=30))
TODAY = date(2026, 12, 22)  # a Tuesday
MORNING = datetime(2026, 12, 22, 9, 0, tzinfo=IST)
SERVER_NOW = datetime(2026, 12, 22, 3, 30, tzinfo=timezone.utc)
REQ = "11111111-1111-4111-8111-111111111111"


def uid(n: int) -> str:
    return f"00000000-0000-4000-8000-{n:012d}"


ME, OTHER = uid(1), uid(2)
CAMPUS, OTHER_CAMPUS = uid(11), uid(12)
SUBJ, SUBJ2, CUSTOM = uid(21), uid(22), uid(23)
US1, US2, US_CUSTOM, US_OLD = uid(31), uid(32), uid(33), uid(34)
_topic_seq = iter(range(1000, 10**6))
_task_seq = iter(range(500000, 10**7))


def user_subject(us_id: str, subject: str | None = SUBJ, *, custom: str | None = None, semester="2026-S1",
                 exams: dict[str, date] | None = None, short="DSA", user=ME) -> dict:
    return {
        "id": us_id, "user_id": user, "semester": semester, "subject_id": subject, "custom_subject_id": custom,
        "subjects": {"name": f"Subject {short}", "short_name": short} if subject else None,
        "custom_subjects": {"name": "Custom", "course_code": "CUS F1"} if custom else None,
        "user_subject_exams": [{"exam_type": k, "exam_date": v.isoformat()} for k, v in (exams or {}).items()],
    }


def semester_row(label="2026-S1", starts="2026-08-01", ends="2026-12-18", closed_at=None, user=ME) -> dict:
    return {"user_id": user, "label": label, "starts_on": starts, "ends_on": ends, "closed_at": closed_at}


def profile(subjects: list[dict] | None = None, tracks: list[dict] | None = None, campus=CAMPUS, semester=1,
            semesters: list[dict] | None = None) -> dict:
    return {
        "id": ME, "campus_id": campus, "current_semester": semester,
        "student_tracks": tracks or [],
        "user_subjects": [user_subject(US1)] if subjects is None else subjects,
        "student_semesters": [semester_row()] if semesters is None else semesters,
    }


def topic(*, tid: str | None = None, scope="student", user=ME, campus=None, subject: str | None = SUBJ,
          custom=None, track=None, name=None, est=60, sort=0, week=None, exam=None, counter_total=None,
          optional=False, active=True, prereqs=(), progress: dict | None = None) -> dict:
    tid = tid or uid(next(_topic_seq))
    return {
        "id": tid, "scope": scope, "user_id": user if scope == "student" else None,
        "campus_id": campus if scope == "college" else None, "subject_id": subject,
        "custom_subject_id": custom, "track": track, "name": name or f"Topic {tid[-4:]}",
        "est_minutes": est, "sort_order": sort, "target_week": week, "exam_type": exam,
        "counter_total": counter_total, "is_optional": optional, "is_active": active,
        "study_topic_prereqs": [{"prereq_id": p} for p in prereqs],
        "study_progress": [dict({"user_id": ME, "status": "todo", "counter_done": 0, "target_date": None},
                                **(progress or {}))] if progress is not None else [],
    }


def task(*, day: date, topic_id: str | None = None, origin="nova", status="pending", minutes=30, user=ME,
         tid: str | None = None, title="Old", reason="Old reason") -> dict:
    return {
        "id": tid or uid(next(_task_seq)), "user_id": user, "planned_for": day.isoformat(), "status": status,
        "origin": origin, "study_topic_id": topic_id, "user_subject_id": None, "timer_seconds": minutes * 60,
        "title": title, "topic": "Subject DSA", "reason": reason, "priority": 1,
    }


def hours(minutes: int | dict[int, int] = 120, user=ME) -> list[dict]:
    per = minutes if isinstance(minutes, dict) else {d: minutes for d in range(1, 8)}
    return [{"user_id": user, "key": "capacity_hour_mapping",
             "value": {"hours": None, "minutes_by_weekday": {str(d): per.get(d, 0) for d in range(1, 8)}}}]


def raw(topics=(), tasks=(), activity=(), prof: dict | None | str = "default", config=None) -> RawPlanData:
    return RawPlanData(
        profile=profile() if prof == "default" else prof,  # type: ignore[arg-type]
        config=hours() if config is None else config,
        topics=list(topics), tasks=list(tasks), activity=list(activity),
    )


def build(r: RawPlanData, now: datetime = MORNING, req: str = REQ):
    return build_week_plan(r, ME, now, req, SERVER_NOW.date())


def all_tasks(week) -> list[dict]:
    return [t for day in week.days.values() for t in day]


def chosen(r: RawPlanData, today: date = TODAY):
    return {t.id: t for t in choose_topics(r, ME, today).topics}


# --------------------------------------------------------------------------- #
# Small helpers
# --------------------------------------------------------------------------- #


def test_weekday_conversion_monday_is_one_in_config_and_zero_in_planner():
    got = weekday_minutes({"minutes_by_weekday": {"1": 30, "2": 45, "7": 90}})
    assert got == {0: 30, 1: 45, 2: 0, 3: 0, 4: 0, 5: 0, 6: 90}
    # Only Tuesday (stored "2") has minutes: the plan uses Tuesdays only.
    t = topic(est=200, progress={"target_date": (TODAY + timedelta(days=13)).isoformat()})
    week = build(raw([t], config=hours({2: 60})))
    used = {d for d, items in week.days.items() if items}
    assert used == {TODAY.isoformat()}  # TODAY is a Tuesday; next Tuesday is outside the week
    assert date.fromisoformat(next(iter(used))).isoweekday() == 2


def test_weekday_minutes_clamps_bad_values():
    got = weekday_minutes({"minutes_by_weekday": {"1": -5, "2": "abc", "3": 5000, "4": None, "5": 45.7}})
    assert got == {0: 0, 1: 0, 2: 720, 3: 0, 4: 45, 5: 0, 6: 0}
    assert weekday_minutes({"hours": None}) is None
    assert weekday_minutes(None) is None


def test_minutes_left_today_and_dates():
    assert minutes_left_today(datetime(2026, 12, 22, 22, 30, tzinfo=IST)) == 30
    assert minutes_left_today(datetime(2026, 12, 22, 23, 30, tzinfo=IST)) == 0
    assert minutes_left_today(datetime(2026, 12, 23, 0, 5, tzinfo=IST)) == 22 * 60 + 55


def test_ist_just_after_midnight_uses_the_local_date():
    # 00:05 IST on the 23rd is still the 22nd on the server (18:35 UTC).
    local = datetime(2026, 12, 23, 0, 5, tzinfo=IST)
    server = datetime(2026, 12, 22, 18, 35, tzinfo=timezone.utc)
    today, until = plan_dates(local, server)
    assert today == date(2026, 12, 23) and until == date(2026, 12, 29)
    t = topic(est=100)
    week = build_week_plan(raw([t]), ME, local, REQ, server.date())
    assert week.today == date(2026, 12, 23)
    assert min(d for d, items in week.days.items() if items) == "2026-12-23"


def test_local_now_must_have_offset_and_be_within_a_day():
    with pytest.raises(PlanRequestError):
        plan_dates(datetime(2026, 12, 22, 9, 0), SERVER_NOW)
    with pytest.raises(PlanRequestError):
        plan_dates(datetime(2026, 12, 24, 9, 0, tzinfo=IST), SERVER_NOW)
    with pytest.raises(PlanRequestError):
        plan_dates(datetime(2026, 12, 20, 9, 0, tzinfo=IST), SERVER_NOW)
    assert plan_dates(datetime(2026, 12, 23, 23, 0, tzinfo=IST), SERVER_NOW)[0] == date(2026, 12, 23)
    assert plan_dates(datetime(2026, 12, 21, 1, 0, tzinfo=IST), SERVER_NOW)[0] == date(2026, 12, 21)


# --------------------------------------------------------------------------- #
# Choosing topics
# --------------------------------------------------------------------------- #


def test_topic_choice_scope_campus_enrolment_and_activity():
    mine = topic()
    other_students = topic(user=OTHER)
    base_enrolled = topic(scope="base")
    base_not_enrolled = topic(scope="base", subject=SUBJ2)
    college_mine = topic(scope="college", campus=CAMPUS)
    college_other = topic(scope="college", campus=OTHER_CAMPUS)
    inactive = topic(scope="base", active=False)
    inactive_own = topic(active=False)
    custom_enrolled = topic(scope="base", subject=None, custom=CUSTOM)
    subjects = [user_subject(US1), user_subject(US_CUSTOM, None, custom=CUSTOM),
                user_subject(US_OLD, SUBJ2, semester="2025-S1")]
    got = chosen(raw([mine, other_students, base_enrolled, base_not_enrolled, college_mine, college_other,
                      inactive, inactive_own, custom_enrolled], prof=profile(subjects)))
    assert set(got) == {mine["id"], base_enrolled["id"], college_mine["id"], custom_enrolled["id"]}


def test_own_student_topic_without_enrolment_needs_a_target_date_from_today():
    # SUBJ2 is not enrolled. Only the student's own date keeps the topic in the plan.
    no_date = topic(subject=SUBJ2)
    past = topic(subject=SUBJ2, progress={"target_date": (TODAY - timedelta(days=1)).isoformat()})
    on_today = topic(subject=SUBJ2, progress={"target_date": TODAY.isoformat()})
    later = topic(subject=SUBJ2, progress={"target_date": (TODAY + timedelta(days=5)).isoformat()})
    got = chosen(raw([no_date, past, on_today, later]))
    assert set(got) == {on_today["id"], later["id"]}
    assert got[later["id"]].deadline.day == TODAY + timedelta(days=5)


def test_own_topic_without_subject_needs_no_enrolment():
    own = topic(subject=None)
    assert own["id"] in chosen(raw([own], prof=profile([])))


def test_no_campus_means_no_college_topics():
    college = topic(scope="college", campus=CAMPUS)
    assert chosen(raw([college], prof=profile(campus=None))) == {}


DEC31 = date(2026, 12, 31)
JAN1 = date(2027, 1, 1)
OPEN_S1 = semester_row("2026-S1", "2026-08-01", "2026-12-18")
CLOSED_S1 = semester_row("2026-S1", "2026-08-01", "2026-12-18", closed_at="2026-12-20T10:00:00Z")
OPEN_S2 = semester_row("2027-S2", "2027-01-06", "2027-05-15")


def _enrolled(subjects: list[dict], today: date, semesters: list[dict], current_semester=None) -> set[str]:
    r = raw(prof=profile(subjects, semester=current_semester, semesters=semesters))
    p = r.profile
    return {us["id"] for us in sps.enrolled_subjects(p["user_subjects"], ME, today, p["student_semesters"])}


def test_semester_label_order():
    # In a year, S2 (January to May) comes before S1 (June to December).
    assert sps.semester_key("2026-S1") < sps.semester_key("2027-S2") < sps.semester_key("2027-S1")
    assert sps.semester_key("2026-S3") is None and sps.semester_key("Spring") is None and sps.semester_key(None) is None


def test_open_semester_is_the_only_current_one():
    assert sps.open_semester([CLOSED_S1, OPEN_S2], ME) == OPEN_S2
    assert sps.open_semester([CLOSED_S1], ME) is None
    assert sps.open_semester([semester_row(user=OTHER)], ME) is None  # not this student's
    assert sps.open_semester([OPEN_S1, OPEN_S2], ME) is None  # never two open: refuse to guess


def test_1_january_rollover_changes_nothing_until_the_student_closes_the_semester():
    subjects = [user_subject(US1, semester="2026-S1"), user_subject(US2, SUBJ2, semester="2027-S2")]
    # 31 December and 1 January: the open semester is still 2026-S1, whatever the date says.
    assert _enrolled(subjects, DEC31, [OPEN_S1]) == {US1}
    assert _enrolled(subjects, JAN1, [OPEN_S1]) == {US1}
    t = topic(scope="base")
    assert t["id"] in chosen(raw([t], prof=profile(subjects, semesters=[OPEN_S1])), today=JAN1)


def test_closed_semester_subjects_leave_the_plan_unless_an_exam_is_ahead():
    subjects = [
        user_subject(US1, semester="2026-S1", exams={"compre": JAN1 + timedelta(days=4)}),  # exam still ahead
        user_subject(US_OLD, SUBJ2, semester="2026-S1", exams={"compre": DEC31}),  # exam over
        user_subject(US2, SUBJ2, semester="2027-S2", short="OS"),
    ]
    started = semester_row("2027-S2", "2026-12-30", "2027-05-15")
    assert _enrolled(subjects, JAN1, [CLOSED_S1, started]) == {US2, US1}
    # US1 keeps its compre: the topic is planned for it, dated the day before.
    t = topic(scope="base", exam="compre")
    got = chosen(raw([t], prof=profile(subjects, semesters=[CLOSED_S1, started])), today=JAN1)
    assert got[t["id"]].deadline.day == JAN1 + timedelta(days=3)


def test_break_before_the_open_semester_starts_plans_no_college_subjects():
    subjects = [
        user_subject(US1, semester="2026-S1", exams={"compre": JAN1 + timedelta(days=2)}),  # old, exam ahead
        user_subject(US_OLD, SUBJ2, semester="2026-S1"),  # old, no exam ahead
        user_subject(US2, SUBJ2, semester="2027-S2", short="OS", exams={"quiz1": date(2027, 2, 1)}),
    ]
    semesters = [CLOSED_S1, OPEN_S2]  # 2027-S2 starts on 6 January
    assert _enrolled(subjects, JAN1, semesters) == {US1}
    assert _enrolled(subjects, date(2027, 1, 5), semesters) == set()  # US1's exam has passed by then
    assert _enrolled(subjects, date(2027, 1, 6), semesters) == {US2}  # the semester has started
    # Goals, deadlines and track topics continue on break.
    started = (JAN1 - timedelta(days=3)).isoformat()
    track = topic(scope="base", subject=None, track="dsa")
    new_subject = topic(scope="base", subject=SUBJ2)
    own = topic(subject=SUBJ2, progress={"target_date": (JAN1 + timedelta(days=3)).isoformat()})
    prof = profile(subjects[1:], tracks=[{"user_id": ME, "track": "dsa", "started_on": started, "paused_at": None}],
                   semesters=semesters)
    got = chosen(raw([track, new_subject, own], prof=prof), today=JAN1)
    assert set(got) == {track["id"], own["id"]}


def test_own_topics_of_a_closed_semester_leave_the_plan_on_break():
    # 2026-S1 closed on 20 December, 2027-S2 starts on 6 January: TODAY (22 December) is on break.
    subjects = [user_subject(US1, semester="2026-S1", exams={"compre": TODAY - timedelta(days=5)}),
                user_subject(US2, SUBJ2, semester="2027-S2", short="OS")]
    own = topic(name="Own notes")
    own_exam = topic(name="Own compre", exam="compre")
    track = topic(scope="base", subject=None, track="dsa", name="Arrays")
    started = (TODAY - timedelta(days=3)).isoformat()
    prof = {**profile(subjects, tracks=[{"user_id": ME, "track": "dsa", "started_on": started, "paused_at": None}],
                      semesters=[CLOSED_S1, OPEN_S2]),
            "career_units": [{"id": uid(80001), "user_id": ME, "name": "Research", "weekly_minutes": 120,
                              "created_at": "2026-12-01T00:00:00+00:00",
                              "confirmed_at": "2026-12-01T00:00:00+00:00", "paused_at": None}]}
    r = raw([own, own_exam, track], prof=prof)
    assert set(chosen(r)) == {track["id"]}
    week = build(r)
    planned = {p["study_topic_id"] for p in week.payload}
    assert own["id"] not in planned and own_exam["id"] not in planned
    assert track["id"] in planned
    assert any(p["study_topic_id"] is None and p["title"] == "Research" for p in week.payload)


def test_own_topic_of_a_closed_semester_with_an_exam_ahead_is_planned():
    exam_day = TODAY + timedelta(days=4)
    subjects = [user_subject(US1, semester="2026-S1", exams={"compre": exam_day})]
    own = topic(exam="compre")
    got = chosen(raw([own], prof=profile(subjects, semesters=[CLOSED_S1, OPEN_S2])))
    assert got[own["id"]].deadline.day == exam_day - timedelta(days=1)
    assert got[own["id"]].user_subject_id == US1


def test_own_topics_of_the_open_started_semester_are_planned():
    exam_day = TODAY + timedelta(days=4)
    subjects = [user_subject(US1, semester="2026-S1", exams={"compre": exam_day})]
    own = topic()
    own_exam = topic(exam="compre")
    got = chosen(raw([own, own_exam], prof=profile(subjects, semesters=[OPEN_S1])))
    assert set(got) == {own["id"], own_exam["id"]}
    assert got[own_exam["id"]].deadline.day == exam_day - timedelta(days=1)


def test_retake_uses_the_open_semesters_row():
    old = user_subject(US_OLD, semester="2026-S1", exams={"compre": DEC31})
    retake = user_subject(US1, semester="2027-S2", exams={"midsem": date(2027, 3, 1)})
    semesters = [CLOSED_S1, semester_row("2027-S2", "2027-01-06", "2027-05-15")]
    assert _enrolled([old, retake], date(2027, 1, 10), semesters) == {US1}
    t = topic(scope="base", exam="midsem")
    got = chosen(raw([t], prof=profile([old, retake], semesters=semesters)), today=date(2027, 1, 10))
    assert got[t["id"]].user_subject_id == US1


def test_without_an_open_semester_only_subjects_with_an_exam_ahead_are_planned():
    subjects = [user_subject(US1, semester="2026-S1"),
                user_subject(US2, SUBJ2, semester="2026-S1", exams={"compre": DEC31})]
    assert _enrolled(subjects, DEC31, []) == {US2}
    assert _enrolled(subjects, DEC31, [CLOSED_S1]) == {US2}


def test_users_current_semester_is_ignored():
    subjects = [user_subject(US1, semester="2026-S1")]
    t = topic(scope="base")
    # A stale users.current_semester no longer matters: only the open semester does.
    assert _enrolled(subjects, DEC31, [OPEN_S1], current_semester=2) == {US1}
    assert t["id"] in chosen(raw([t], prof=profile(subjects, semester=2, semesters=[OPEN_S1])), today=DEC31)


def test_track_topics_need_an_active_track():
    started = (TODAY - timedelta(days=3)).isoformat()
    active = topic(scope="base", subject=None, track="dsa")
    paused = topic(scope="base", subject=None, track="web")
    missing = topic(scope="base", subject=None, track="ml")
    tracks = [{"user_id": ME, "track": "dsa", "started_on": started, "paused_at": None},
              {"user_id": ME, "track": "web", "started_on": started, "paused_at": "2026-12-20T00:00:00Z"},
              {"user_id": OTHER, "track": "ml", "started_on": started, "paused_at": None}]
    got = chosen(raw([active, paused, missing], prof=profile(tracks=tracks)))
    assert set(got) == {active["id"]}


def test_done_and_skipped_topics_are_left_out_and_a_skipped_prereq_counts_as_met():
    done = topic(progress={"status": "done"})
    skipped = topic(progress={"status": "skipped"})
    todo = topic(prereqs=[skipped["id"], done["id"]], progress={"status": "in_progress"})
    got = chosen(raw([done, skipped, todo]))
    assert set(got) == {todo["id"]}
    assert got[todo["id"]].prereqs == ()
    assert got[todo["id"]].status == "in_progress"


def test_other_students_progress_is_ignored():
    t = topic()
    t["study_progress"] = [{"user_id": OTHER, "status": "done", "counter_done": 0, "target_date": None}]
    assert t["id"] in chosen(raw([t]))


def test_passed_exam_leaves_topic_out_unless_it_has_a_target_date():
    past = {"quiz1": TODAY - timedelta(days=1)}
    prof = profile([user_subject(US1, exams=past)])
    plain = topic(exam="quiz1")
    dated = topic(exam="quiz1", progress={"target_date": (TODAY + timedelta(days=2)).isoformat()})
    got = chosen(raw([plain, dated], prof=prof))
    assert set(got) == {dated["id"]}
    assert got[dated["id"]].deadline.day == TODAY + timedelta(days=2)


def test_deadline_rules():
    started = TODAY - timedelta(days=10)
    exams = {"quiz1": TODAY + timedelta(days=5), "midsem": TODAY + timedelta(days=1), "compre": TODAY}
    prof = profile([user_subject(US1, exams=exams)],
                   tracks=[{"user_id": ME, "track": "dsa", "started_on": started.isoformat(), "paused_at": None}])
    target = topic(exam="quiz1", progress={"target_date": "2026-12-30"})
    quiz = topic(exam="quiz1")
    midsem_tomorrow = topic(exam="midsem")
    compre_today = topic(exam="compre")
    no_exam_date = topic(exam="quiz2", subject=None, track="dsa", week=3)
    weekly = topic(subject=None, track="dsa", week=3)
    none = topic()
    got = chosen(raw([target, quiz, midsem_tomorrow, compre_today, no_exam_date, weekly, none], prof=prof))
    assert got[target["id"]].deadline.day == date(2026, 12, 30)
    assert got[target["id"]].deadline.kind == "target"
    assert got[quiz["id"]].deadline.day == TODAY + timedelta(days=4)
    assert got[quiz["id"]].deadline.label == "DSA Quiz 1"
    assert got[midsem_tomorrow["id"]].deadline.day == TODAY  # day before is today
    assert got[compre_today["id"]].deadline.day == TODAY  # day before is past: today
    # Week 3 is started_on + 14 .. started_on + 20.
    assert got[weekly["id"]].deadline.day == started + timedelta(days=20)
    assert got[no_exam_date["id"]].deadline.day == started + timedelta(days=20)
    assert got[none["id"]].deadline is None


def test_exam_matches_on_subject_and_exam_type():
    prof = profile([user_subject(US1, exams={"quiz1": TODAY + timedelta(days=3)}),
                    user_subject(US2, SUBJ2, exams={"midsem": TODAY + timedelta(days=6)}, short="OS")])
    a = topic(exam="midsem")  # SUBJ has no midsem date
    b = topic(scope="base", subject=SUBJ2, exam="midsem")
    got = chosen(raw([a, b], prof=prof))
    assert got[a["id"]].deadline is None
    assert got[b["id"]].deadline.day == TODAY + timedelta(days=5)


def test_exam_dates_come_from_every_enrolled_row_of_a_subject():
    # SUBJ is enrolled this semester (no upcoming dates entered there) and in an older semester
    # whose exams are still ahead or have passed. All of its dates count; the newest row names it.
    newest = user_subject(US1, semester="2026-S1", exams={"midsem": TODAY - timedelta(days=3)})
    older = user_subject(US_OLD, semester="2026-S2", exams={
        "quiz1": TODAY + timedelta(days=5), "quiz2": TODAY - timedelta(days=10), "compre": TODAY + timedelta(days=20)})
    prof = profile([newest, older])
    quiz1 = topic(exam="quiz1")
    quiz2 = topic(exam="quiz2")  # its exam (older row) has passed
    midsem = topic(exam="midsem")  # its exam (newest row) has passed
    choice = choose_topics(raw([quiz1, quiz2, midsem], prof=prof), ME, TODAY)
    got = {t.id: t for t in choice.topics}
    assert set(got) == {quiz1["id"]}
    assert got[quiz1["id"]].deadline.day == TODAY + timedelta(days=4)
    assert got[quiz1["id"]].deadline.kind == "exam"
    assert got[quiz1["id"]].user_subject_id == US1
    assert choice.exams_without_topics == [
        {"user_subject_id": US1, "subject": "Subject DSA", "exam_type": "compre",
         "exam_date": (TODAY + timedelta(days=20)).isoformat()},
    ]


def test_focused_time_comes_from_activity_through_tasks_and_counters_are_clamped():
    t = topic(est=120)
    c1 = topic(counter_total=10, progress={"counter_done": 25})
    c2 = topic(counter_total=10, progress={"counter_done": -3})
    c3 = topic(counter_total=None, progress={"counter_done": 4})
    activity = [
        {"user_id": ME, "duration_seconds": 1800, "completed_on": "2026-12-01", "task_id": uid(9),
         "tasks": {"study_topic_id": t["id"]}},
        {"user_id": ME, "duration_seconds": 600, "completed_on": "2026-12-02", "task_id": uid(8),
         "tasks": {"study_topic_id": t["id"]}},
        {"user_id": OTHER, "duration_seconds": 3600, "completed_on": "2026-12-02", "task_id": uid(7),
         "tasks": {"study_topic_id": t["id"]}},
        {"user_id": ME, "duration_seconds": -50, "completed_on": "2026-12-02", "task_id": uid(6),
         "tasks": {"study_topic_id": t["id"]}},
        {"user_id": ME, "duration_seconds": 999, "completed_on": "2026-12-02", "task_id": None, "tasks": None},
    ]
    got = chosen(raw([t, c1, c2, c3], activity=activity))
    assert got[t["id"]].focused_minutes == pytest.approx(40.0)
    assert (got[c1["id"]].counter_done, got[c1["id"]].counter_total) == (10, 10)
    assert got[c2["id"]].counter_done == 0
    assert (got[c3["id"]].counter_done, got[c3["id"]].counter_total) == (None, None)
    # The planner accepts all of it.
    week = build(raw([t, c1, c2, c3], activity=activity))
    assert week.status in ("on_track", "at_risk", "infeasible")


def test_prerequisite_cycle_and_bad_rows_never_fail_a_plan():
    a_id, b_id = uid(70001), uid(70002)
    a = topic(tid=a_id, prereqs=[b_id])
    b = topic(tid=b_id, prereqs=[a_id, a_id, "not-a-uuid", uid(99999)])
    junk = {"id": "bad", "scope": "student", "user_id": ME, "is_active": True}
    weird = topic(est=0)
    weird["est_minutes"] = "lots"
    week = build(raw([a, b, junk, weird]))
    assert week.status in ("on_track", "at_risk", "infeasible")
    assert any(w["code"] == "prerequisite_cycle_ignored" for w in week.warnings)


def test_only_links_inside_a_cycle_are_broken():
    a_id, b_id, c_id, x_id, d_id, e_id = (uid(n) for n in range(71001, 71007))
    x = topic(tid=x_id)
    a = topic(tid=a_id, prereqs=[b_id, x_id])  # A <-> B is the cycle; A -> X leaves it
    b = topic(tid=b_id, prereqs=[a_id])
    c = topic(tid=c_id, prereqs=[a_id])  # outside the cycle, needs A
    d = topic(tid=d_id, prereqs=[c_id, b_id])  # further downstream
    e = topic(tid=e_id, prereqs=[d_id])
    choice = choose_topics(raw([x, a, b, c, d, e]), ME, TODAY)
    got = {t.id: t.prereqs for t in choice.topics}
    assert got == {x_id: (), a_id: (x_id,), b_id: (), c_id: (a_id,), d_id: tuple(sorted([c_id, b_id])), e_id: (d_id,)}
    assert choice.warnings == [{"code": "prerequisite_cycle_ignored", "topics": sorted([a_id, b_id])}]
    # Two separate cycles, one of three topics: each loses only its own links.
    p, q, r, s, t = (uid(n) for n in range(71101, 71106))
    rows = [topic(tid=p, prereqs=[q]), topic(tid=q, prereqs=[r]), topic(tid=r, prereqs=[p]),
            topic(tid=s, prereqs=[t, p]), topic(tid=t, prereqs=[s])]
    choice = choose_topics(raw(rows), ME, TODAY)
    got = {x.id: x.prereqs for x in choice.topics}
    assert got == {p: (), q: (), r: (), s: (p,), t: ()}
    assert choice.warnings[0]["topics"] == sorted([p, q, r, s, t])


# --------------------------------------------------------------------------- #
# Planning
# --------------------------------------------------------------------------- #


def test_needs_hours_when_no_minutes():
    t = topic()
    assert build(raw([t], config=[])).status == "needs_hours"
    assert build(raw([t], config=hours(0))).status == "needs_hours"
    assert build(raw([t], config=[{"user_id": ME, "key": "capacity_hour_mapping", "value": {"hours": 3}}])).status \
        == "needs_hours"


def test_needs_topics_lists_upcoming_exams_without_topics():
    exams = {"quiz1": TODAY + timedelta(days=4), "midsem": TODAY - timedelta(days=2)}
    prof = profile([user_subject(US1, exams=exams), user_subject(US2, SUBJ2, short="OS",
                                                                 exams={"compre": TODAY + timedelta(days=30)})])
    done_for_os = topic(scope="base", subject=SUBJ2, exam="compre", progress={"status": "done"})
    week = build(raw([done_for_os], prof=prof))
    assert week.status == "needs_topics"
    assert week.exams_without_topics == [
        {"user_subject_id": US1, "subject": "Subject DSA", "exam_type": "quiz1",
         "exam_date": (TODAY + timedelta(days=4)).isoformat()},
    ]


def test_empty_data_never_fails():
    for r in (RawPlanData(None, [], [], [], []), raw(prof=None), raw(prof={}), raw()):
        week = build(r)
        assert week.status in ("needs_hours", "needs_topics")
        assert week.payload == [] and not week.should_save


def test_on_track_and_reason_templates():
    exams = {"quiz1": TODAY + timedelta(days=3)}
    t = topic(exam="quiz1", est=60, name="Heaps")
    week = build(raw([t], prof=profile([user_subject(US1, exams=exams)])))
    assert week.status == "on_track"
    first = all_tasks(week)[0]
    assert first["day"] == TODAY.isoformat()
    assert first["reason"] == "DSA Quiz 1 is in 3 days"
    assert first["title"] == "Heaps" and first["subject"] == "Subject DSA"
    assert sps.reason_text(chosen(raw([t], prof=profile([user_subject(US1, exams=exams)])))[t["id"]],
                           TODAY + timedelta(days=2), {}, {}) == "DSA Quiz 1 is tomorrow"


def test_at_risk_and_infeasible_with_proven_options():
    deadline = (TODAY + timedelta(days=4)).isoformat()  # 5 days including today
    at_risk = topic(est=300, progress={"target_date": deadline})
    assert build(raw([at_risk], config=hours(60))).status == "at_risk"

    core = topic(est=250, progress={"target_date": deadline}, name="Core")
    extra = topic(est=200, progress={"target_date": deadline}, optional=True, name="Extra")
    r = raw([core, extra], config=hours(60))
    week = build(r)
    assert week.status == "infeasible"
    kinds = {o["kind"]: o for o in week.options}
    assert set(kinds) == {"more_minutes", "skip_optional", "move_date"}

    choice = choose_topics(r, ME, TODAY)
    setup = sps.PlanSetup(TODAY, {w: 60 for w in range(7)}, (), 0, minutes_left_today(MORNING))
    extra_min = kinds["more_minutes"]["extra_minutes_per_day"]
    assert extra_min % 15 == 0
    more = {w: 60 + extra_min for w in range(7)}
    ev = sps.evaluate  # options are proved the same way the plan is chosen
    assert ev(choice.topics, setup, stated=more).status != "infeasible"
    less = {w: 60 + extra_min - 15 for w in range(7)}
    assert ev(choice.topics, setup, stated=less).status == "infeasible"  # fewest

    assert kinds["skip_optional"]["topic_ids"] == [extra["id"]]
    assert ev(sps._modified(choice.topics, skip=[extra["id"]]), setup).status != "infeasible"

    n = kinds["move_date"]["days"]
    shift = dict.fromkeys(kinds["move_date"]["topic_ids"], n)
    assert ev(sps._modified(choice.topics, shift=shift), setup).status != "infeasible"
    assert ev(sps._modified(choice.topics, shift=dict.fromkeys(shift, n - 1)), setup).status == "infeasible"


def test_options_that_cannot_work_are_left_out():
    # Due today, 700 minutes of work, rest days elsewhere: no optional topic, and no amount of
    # minutes fits into what is left of today. Only moving the date can work.
    t = topic(est=700, progress={"target_date": TODAY.isoformat()})
    week = build(raw([t], config=hours(60)), now=datetime(2026, 12, 22, 22, 30, tzinfo=IST))
    assert week.status == "infeasible"
    kinds = [o["kind"] for o in week.options]
    assert "skip_optional" not in kinds and "more_minutes" not in kinds
    assert kinds == ["move_date"]


def test_student_tasks_are_fixed_and_take_capacity():
    t = topic(est=600)
    student = task(day=TODAY + timedelta(days=1), origin="student", minutes=90, title="Lab report")
    week = build(raw([t], tasks=[student], config=hours(120)))
    tomorrow = week.days[(TODAY + timedelta(days=1)).isoformat()]
    assert tomorrow[0]["id"] == student["id"] and tomorrow[0]["fixed"] and tomorrow[0]["source"] == "student"
    assert sum(x["minutes"] for x in tomorrow) == 120
    assert student["id"] not in {p["id"] for p in week.payload}


def test_todays_nova_tasks_are_fixed_and_the_elapsed_block_is_stripped():
    t = topic(est=600)
    today_task = task(day=TODAY, topic_id=t["id"], minutes=30, reason="Kept")
    focused = [{"user_id": ME, "duration_seconds": 45 * 60, "completed_on": TODAY.isoformat(), "task_id": None,
                "tasks": None}]
    week = build(raw([t], tasks=[today_task], activity=focused, config=hours(120)))
    today = week.days[TODAY.isoformat()]
    assert today[0]["id"] == today_task["id"] and today[0]["fixed"] and today[0]["reason"] == "Kept"
    assert ELAPSED_BLOCK_ID not in {x["id"] for x in all_tasks(week)}
    assert today_task["id"] not in {p["id"] for p in week.payload}
    # 120 - 45 focused - 30 fixed = 45 planned today.
    assert sum(x["minutes"] for x in today if not x["fixed"]) == 45


def test_a_pending_task_with_a_block_logged_today_reserves_only_what_is_left():
    # A 30-minute nova task for today with a 20-minute timer block already logged today (on the
    # day it was done, before the task is finished). 120 a day - 20 focused - 10 left = 90.
    t = topic(est=600)
    today_task = task(day=TODAY, topic_id=t["id"], minutes=30)
    block = [{"user_id": ME, "duration_seconds": 20 * 60, "completed_on": TODAY.isoformat(),
              "task_id": today_task["id"], "tasks": None}]
    week = build(raw([t], tasks=[today_task], activity=block, config=hours(120)))
    today = week.days[TODAY.isoformat()]
    assert [x["minutes"] for x in today if x["fixed"]] == [10]
    assert sum(x["minutes"] for x in today if not x["fixed"]) == 90


def test_a_pending_task_with_a_block_logged_earlier_reserves_only_what_is_left():
    # A 90-minute student task tomorrow, 30 minutes of it done yesterday: 60 are reserved tomorrow
    # and nothing is taken from today.
    t = topic(est=600)
    student = task(day=TODAY + timedelta(days=1), origin="student", minutes=90, title="Lab report")
    block = [{"user_id": ME, "duration_seconds": 30 * 60, "completed_on": (TODAY - timedelta(days=1)).isoformat(),
              "task_id": student["id"], "tasks": None}]
    week = build(raw([t], tasks=[student], activity=block, config=hours(120)))
    tomorrow = week.days[(TODAY + timedelta(days=1)).isoformat()]
    assert [x["minutes"] for x in tomorrow if x["fixed"]] == [60]
    assert sum(x["minutes"] for x in tomorrow) == 120
    assert sum(x["minutes"] for x in week.days[TODAY.isoformat()]) == 120


def test_planning_at_2230_uses_only_the_time_left():
    t = topic(est=600)
    week = build(raw([t], config=hours(120)), now=datetime(2026, 12, 22, 22, 30, tzinfo=IST))
    assert sum(x["minutes"] for x in week.days[TODAY.isoformat()]) == 30
    late = build(raw([t], config=hours(120)), now=datetime(2026, 12, 22, 23, 15, tzinfo=IST))
    assert late.days[TODAY.isoformat()] == []


def test_focused_time_and_time_left_are_not_double_counted():
    # 60 focused, 22:00 (60 min left), 120 a day: 60 minutes can still be planned.
    t = topic(est=600)
    focused = [{"user_id": ME, "duration_seconds": 3600, "completed_on": TODAY.isoformat(), "task_id": None,
                "tasks": None}]
    week = build(raw([t], activity=focused, config=hours(120)), now=datetime(2026, 12, 22, 22, 0, tzinfo=IST))
    assert sum(x["minutes"] for x in week.days[TODAY.isoformat()]) == 60


def test_timer_respects_focus_floor():
    t = topic(est=60)
    config = hours(120) + [{"user_id": None, "key": "focus_min_duration_seconds", "value": 3600}]
    week = build(raw([t], config=config))
    assert all(p["timer_seconds"] >= 3600 for p in week.payload)


# --------------------------------------------------------------------------- #
# Ids and changes
# --------------------------------------------------------------------------- #


def test_reuses_same_day_then_overdue_ids():
    t = topic(est=100)
    tomorrow = task(day=TODAY + timedelta(days=1), topic_id=t["id"], minutes=50)
    overdue_old = task(day=TODAY - timedelta(days=5), topic_id=t["id"], minutes=50)
    overdue_new = task(day=TODAY - timedelta(days=2), topic_id=t["id"], minutes=50)
    week = build(raw([t], tasks=[tomorrow, overdue_old, overdue_new], config=hours(50)))
    by_day = {p["planned_for"]: p["id"] for p in week.payload}
    assert by_day[(TODAY + timedelta(days=1)).isoformat()] == tomorrow["id"]  # same day
    assert by_day[TODAY.isoformat()] == overdue_new["id"]  # then the latest overdue one
    assert week.changes["moved"] == [{"id": overdue_new["id"], "from": overdue_new["planned_for"],
                                      "to": TODAY.isoformat()}]
    assert overdue_old["id"] not in {p["id"] for p in week.payload}


def test_reused_task_never_gets_a_longer_timer():
    # A phone may hold an offline completion of the old timer; complete_task refuses a session
    # shorter than the current timer, so a reused id may keep or shorten its timer, never raise it.
    t = topic(est=100)  # 50 minutes today and 50 tomorrow
    short_tomorrow = task(day=TODAY + timedelta(days=1), topic_id=t["id"], minutes=30)
    short_overdue = task(day=TODAY - timedelta(days=2), topic_id=t["id"], minutes=30)
    db = world([t], tasks=[short_tomorrow, short_overdue], config=hours(50))
    week = build(sps.load_plan_data(db, ME, TODAY))
    sent = {p["id"]: p for p in week.payload}
    assert short_tomorrow["id"] not in sent and short_overdue["id"] not in sent
    assert sorted(p["timer_seconds"] for p in week.payload) == [3000, 3000]
    assert week.changes["dropped"] == [short_tomorrow["id"]]  # a future one is dropped, as today
    assert week.changes["missed"] == []  # an overdue one is left pending
    body = call(db)
    assert body["saved"]
    status = {r["id"]: r["status"] for r in db.tables["tasks"]}
    assert status[short_overdue["id"]] == "pending"
    assert status[short_tomorrow["id"]] == "dropped"

    # The same timer or a longer one is reused, and its timer comes down to the planned one.
    same = task(day=TODAY + timedelta(days=1), topic_id=t["id"], minutes=50)
    longer = task(day=TODAY - timedelta(days=2), topic_id=t["id"], minutes=60)
    week = build(raw([t], tasks=[same, longer], config=hours(50)))
    sent = {p["id"]: p for p in week.payload}
    assert sent[same["id"]]["timer_seconds"] == 3000
    assert sent[longer["id"]]["timer_seconds"] == 3000 and sent[longer["id"]]["planned_for"] == TODAY.isoformat()


def test_reused_task_timer_counts_the_focus_floor():
    # The focus floor raises a short piece's timer: a task whose timer is below the floor is not reused.
    t = topic(est=20)
    old = task(day=TODAY + timedelta(days=1), topic_id=t["id"], minutes=20)
    config = hours(120) + [{"user_id": None, "key": "focus_min_duration_seconds", "value": 1800}]
    week = build(raw([t], tasks=[old], config=config, activity=[
        {"id": uid(91), "user_id": ME, "duration_seconds": 7200, "completed_on": TODAY.isoformat(),
         "task_id": None, "tasks": None}]))  # today is used up: the piece goes to tomorrow
    assert [p["timer_seconds"] for p in week.payload] == [1800]
    assert week.payload[0]["id"] != old["id"]


def test_never_resends_done_dropped_or_missed_ids_and_new_ids_are_deterministic():
    t = topic(est=100)
    first_new = new_task_id(ME, REQ, 0)
    stale = [task(day=TODAY + timedelta(days=1), topic_id=t["id"], status=s) for s in ("done", "dropped", "missed")]
    clash = task(day=TODAY - timedelta(days=3), topic_id=t["id"], status="dropped", tid=first_new)
    week = build(raw([t], tasks=[*stale, clash], config=hours(50)))
    sent = {p["id"] for p in week.payload}
    assert not sent & {x["id"] for x in [*stale, clash]}
    assert sent == {new_task_id(ME, REQ, 0, 1), new_task_id(ME, REQ, 1)}
    again = build(raw([t], tasks=[*stale, clash], config=hours(50)))
    assert [p["id"] for p in again.payload] == [p["id"] for p in week.payload]
    other_request = build(raw([t], tasks=[*stale, clash], config=hours(50)), req=str(uuid.uuid4()))
    assert not {p["id"] for p in other_request.payload} & sent


def test_unlisted_future_tasks_are_dropped_and_old_overdue_ones_missed():
    t = topic(est=50)
    gone_topic = task(day=TODAY + timedelta(days=2), topic_id=uid(424242))
    old = task(day=TODAY - timedelta(days=9), topic_id=uid(424242))
    beyond = task(day=TODAY + timedelta(days=9), topic_id=uid(424242))
    week = build(raw([t], tasks=[gone_topic, old, beyond]))
    assert week.changes["dropped"] == [gone_topic["id"]]
    assert week.changes["missed"] == [old["id"]]
    assert week.should_save


def test_task_reason_does_not_change_from_day_to_day():
    exams = {"quiz1": TODAY + timedelta(days=6)}
    t = topic(exam="quiz1", est=200)
    prof = profile([user_subject(US1, exams=exams)])
    week = build(raw([t], prof=prof), now=MORNING)
    for p in week.payload:
        n = (TODAY + timedelta(days=6) - date.fromisoformat(p["planned_for"])).days
        assert p["reason"] == ("DSA Quiz 1 is tomorrow" if n == 1 else f"DSA Quiz 1 is in {n} days")


# --------------------------------------------------------------------------- #
# Fake Supabase: ignores filters, honours range() and count, simulates apply_study_plan
# --------------------------------------------------------------------------- #


class FakeQuery:
    def __init__(self, db: "FakeSupabase", table: str):
        self.db, self.table, self.op, self.payload = db, table, "select", None
        self.start, self.end, self.lim, self.count = None, None, None, None

    def select(self, *_a, count=None, **_k):
        self.count = count
        return self

    def insert(self, payload):
        self.op, self.payload = "insert", payload
        return self

    def update(self, *_a, **_k):
        raise AssertionError("the planner must never update tables directly")

    def delete(self, *_a, **_k):
        raise AssertionError("the planner must never delete rows")

    def upsert(self, *_a, **_k):
        raise AssertionError("the planner must never upsert")

    def eq(self, *_a):
        return self

    in_ = or_ = order = is_ = gte = lt = neq = not_ = eq

    def limit(self, n, **_k):
        self.lim = n
        return self

    def range(self, start, end):
        self.start, self.end = start, end
        return self

    def execute(self):
        self.db.log.append((self.table, self.op))
        if self.op == "insert":
            row = dict(self.payload, id=str(uuid.uuid4()))
            self.db.tables.setdefault(self.table, []).append(row)
            return SimpleNamespace(data=[row], count=None)
        rows = list(self.db.tables.get(self.table, []))
        total = len(rows)
        if self.start is not None:
            end = min(self.end, self.start + self.db.max_rows - 1)
            rows = rows[self.start:end + 1]
        rows = rows[: self.db.max_rows]
        if self.lim is not None:
            rows = rows[: self.lim]
        return SimpleNamespace(data=rows, count=total if self.count == "exact" else None)


class FakeRpc:
    def __init__(self, db, name, params):
        self.db, self.name, self.params = db, name, params

    def execute(self):
        self.db.log.append((self.name, "rpc"))
        assert self.name in ("apply_study_plan", "apply_study_plan_checked"), self.name
        if self.name == "apply_study_plan_checked":
            return SimpleNamespace(data=self._checked())
        assert "p_levels" not in self.params
        return SimpleNamespace(data=self.db.apply(self.params))

    def _checked(self) -> dict:
        """apply_study_plan_checked: the student's levels must still equal p_levels (track -> level
        or None), checked before anything is applied; else SP003 and nothing changes. The
        before_apply hook runs first, as a change that landed before the lock was taken."""
        from postgrest.exceptions import APIError

        hook, self.db.before_apply = self.db.before_apply, None
        try:
            if hook:
                hook(self.db)
            uid = self.params["p_user_id"]
            current = {r["track"]: r["level"] for r in self.db.tables.get("student_knowledge", [])
                       if r.get("user_id") == uid}
            for track, level in self.params["p_levels"].items():
                if current.get(track) != level:
                    raise APIError({"code": "SP003", "message": "Knowledge levels changed", "details": None,
                                    "hint": None})
            return self.db.apply(self.params)
        finally:
            self.db.before_apply = hook


class FakeSupabase:
    def __init__(self, tables: dict[str, list[dict]], max_rows: int = 1000):
        self.tables = tables
        self.max_rows = max_rows
        self.log: list[tuple[str, str]] = []
        self.before_apply = None  # hook: simulate the student finishing a task mid-plan

    def table(self, name):
        return FakeQuery(self, name)

    def rpc(self, name, params):
        return FakeRpc(self, name, params)

    def queries(self) -> int:
        return sum(1 for _, op in self.log if op == "select")

    def apply(self, p: dict) -> dict:
        """Enough of apply_study_plan's rules for these tests."""
        if self.before_apply:
            self.before_apply(self)
        today, until = date.fromisoformat(p["p_today"]), date.fromisoformat(p["p_until"])
        tasks = self.tables.setdefault("tasks", [])
        by_id = {t["id"]: t for t in tasks}
        out: dict[str, list] = {k: [] for k in ("added_ids", "updated_ids", "dropped_ids", "missed_ids", "skipped_ids")}
        listed = set()
        for item in p["p_tasks"]:
            listed.add(item["id"])
            t = by_id.get(item["id"])
            if t is None:
                tasks.append({**item, "user_id": p["p_user_id"], "status": "pending", "origin": "nova"})
                out["added_ids"].append(item["id"])
                continue
            assert t["user_id"] == p["p_user_id"] and t["origin"] == "nova"
            assert t["status"] not in ("missed", "dropped"), "a missed or dropped id was resent"
            if t["status"] == "done":
                out["skipped_ids"].append(item["id"])
                continue
            if t["planned_for"] == p["p_today"]:
                continue
            fields = {k: item.get(k) for k in sps._COMPARED_FIELDS}
            if any(t.get(k) != v for k, v in fields.items()):
                t.update(fields)
                out["updated_ids"].append(item["id"])
        for t in tasks:
            if t["user_id"] == p["p_user_id"] and t["origin"] == "nova" and t["status"] == "pending" \
                    and t["id"] not in listed:
                d = date.fromisoformat(t["planned_for"])
                if today < d <= until:
                    t["status"] = "dropped"
                    out["dropped_ids"].append(t["id"])
                elif d < today - timedelta(days=7):
                    t["status"] = "missed"
                    out["missed_ids"].append(t["id"])
        return {**out, **{k[:-4]: len(v) for k, v in out.items()}}


def world(topics, tasks=(), activity=(), prof=None, config=None, max_rows=1000) -> FakeSupabase:
    other_rows = [topic(user=OTHER, name="Not mine")]
    return FakeSupabase(
        {
            "users": [prof or profile()],
            "nova_config": (config if config is not None else hours()) + hours(15, user=OTHER),
            "study_topics": list(topics) + other_rows,
            "tasks": list(tasks) + [task(day=TODAY + timedelta(days=1), user=OTHER, topic_id=other_rows[0]["id"])],
            "activity_log": list(activity) + [{"id": uid(77), "user_id": OTHER, "duration_seconds": 99999,
                                               "completed_on": TODAY.isoformat(), "task_id": None, "tasks": None}],
        },
        max_rows=max_rows,
    )


def call(db, *, req=REQ, now=MORNING, dry_run=False):
    return plan_week(db, ME, now, req, dry_run, server_now=SERVER_NOW)


# --------------------------------------------------------------------------- #
# Load + save through the fake client
# --------------------------------------------------------------------------- #


def test_five_queries_then_why_log_and_apply():
    db = world([topic(est=90)])
    body = call(db)
    assert db.queries() == 5
    writes = [entry for entry in db.log if entry[1] != "select"]
    assert writes == [("nova_why_log", "insert"), ("apply_study_plan", "rpc")]
    assert body["saved"] and body["why_log_id"]
    why = db.tables["nova_why_log"][0]
    assert why["entry_type"] == "full_pass" and why["facts_snapshot"] and why["user_id"] == ME
    assert "Not mine" not in str(body)


def test_another_users_rows_never_reach_the_plan():
    db = world([topic(est=90)])
    body = call(db)
    sent = {t["id"] for d in body["days"].values() for t in d}
    other_ids = {t["id"] for t in db.tables["tasks"] if t["user_id"] == OTHER}
    assert not sent & other_ids
    assert body["changes"]["dropped"] == []  # the other user's pending task is not ours to drop
    # The other user's 99999 focused seconds today would have used up all of today.
    assert body["days"][TODAY.isoformat()]


def test_pagination_is_correct_above_1000_rows_and_with_a_small_max_rows():
    t = topic(est=6000)
    activity = [{"id": uid(200000 + i), "user_id": ME, "duration_seconds": 60, "completed_on": "2026-11-01",
                 "task_id": uid(300000 + i), "tasks": {"study_topic_id": t["id"]}} for i in range(2500)]
    for max_rows in (1000, 300):
        db = world([t], activity=activity, max_rows=max_rows)
        raw_data = sps.load_plan_data(db, ME, TODAY)
        assert len([a for a in raw_data.activity if a["user_id"] == ME]) == 2500
        assert chosen(raw_data)[t["id"]].focused_minutes == pytest.approx(2500)
    db = world([t], activity=activity)
    sps.load_plan_data(db, ME, TODAY)
    assert db.queries() == 4 + 3  # activity needs three pages of 1000


def test_dry_run_writes_nothing():
    db = world([topic(est=90)])
    body = call(db, dry_run=True)
    assert body["dry_run"] and not body["saved"]
    assert [e for e in db.log if e[1] != "select"] == []
    assert body["changes"]["added"]


def test_repeated_request_changes_nothing():
    db = world([topic(est=200), topic(est=90, progress={"target_date": (TODAY + timedelta(days=2)).isoformat()})])
    first = call(db)
    assert first["saved"]
    n_writes = len([e for e in db.log if e[1] != "select"])
    second = call(db)
    assert not second["saved"]
    assert len([e for e in db.log if e[1] != "select"]) == n_writes
    ids = lambda body: [(t["id"], t["day"], t["minutes"]) for d in body["days"].values() for t in d]  # noqa: E731
    assert ids(first) == ids(second)
    assert second["changes"]["added"] == [] and second["changes"]["dropped"] == []


def test_task_finished_during_planning_is_reported_and_removed():
    t = topic(est=100)
    tomorrow = task(day=TODAY + timedelta(days=1), topic_id=t["id"], minutes=50)
    db = world([t], tasks=[tomorrow], config=hours(50))

    def finish(fake):
        for row in fake.tables["tasks"]:
            if row["id"] == tomorrow["id"]:
                row["status"] = "done"

    db.before_apply = finish
    body = call(db)
    assert body["saved"]
    assert body["changes"]["skipped"] == [tomorrow["id"]]
    assert tomorrow["id"] not in {x["id"] for d in body["days"].values() for x in d}


def test_complete_then_replan():
    t = topic(est=150)
    db = world([t], config=hours(50))
    first = call(db)
    tomorrow_id = first["days"][(TODAY + timedelta(days=1)).isoformat()][0]["id"]
    # The student does tomorrow's task today: complete_task marks it done and logs 50 minutes.
    for row in db.tables["tasks"]:
        if row["id"] == tomorrow_id:
            row["status"] = "done"
    db.tables["activity_log"].append({"id": uid(88), "user_id": ME, "duration_seconds": 3000,
                                      "completed_on": TODAY.isoformat(), "task_id": tomorrow_id,
                                      "tasks": {"study_topic_id": t["id"]}})
    second = call(db, req=str(uuid.uuid4()))
    sent = [x["id"] for d in second["days"].values() for x in d]
    assert tomorrow_id not in sent
    today_first = first["days"][TODAY.isoformat()]
    # Today's own task is still pending, so it stays as it is; nothing new fits today.
    assert [(x["id"], x["fixed"]) for x in second["days"][TODAY.isoformat()]] == [(today_first[0]["id"], True)]
    total = sum(x["minutes"] for d in second["days"].values() for x in d)
    assert total == 100  # 150 - 50 focused: today's 50 plus 50 more
    assert second["saved"] and second["changes"]["added"] == [] and second["changes"]["dropped"] == []


def test_needs_hours_saves_nothing():
    db = world([topic()], config=[])
    body = call(db)
    assert body["status"] == "needs_hours" and not body["saved"]
    assert [e for e in db.log if e[1] != "select"] == []


def _five_hundred(est: Callable[[int], int], quiz_in: int, compre_in: int) -> list[dict]:
    topics, prev = [], None
    for i in range(500):
        row = topic(est=est(i), sort=i, exam="quiz1" if i % 3 == 0 else ("compre" if i % 3 == 1 else None),
                    prereqs=[prev] if (prev and i % 4 == 0) else [])
        topics.append(row)
        prev = row["id"]
    return topics


def test_five_hundred_topics_in_under_a_second():
    prof = profile([user_subject(US1, exams={"quiz1": TODAY + timedelta(days=60),
                                             "compre": TODAY + timedelta(days=120)})])
    r = raw(_five_hundred(lambda i: 10 + (i % 5) * 5, 60, 120), prof=prof, config=hours(240))
    start = _time.perf_counter()
    week = build(r)
    elapsed = _time.perf_counter() - start
    assert week.status in ("on_track", "at_risk")
    assert week.payload
    assert elapsed < 1.0, elapsed


def test_five_hundred_topics_infeasible_with_proved_options_in_under_three_seconds():
    # Each option is proved by fresh planner runs (two when the normal one misses a hard date),
    # so this path costs a few planner runs more than a plain plan.
    prof = profile([user_subject(US1, exams={"quiz1": TODAY + timedelta(days=10),
                                             "compre": TODAY + timedelta(days=40)})])
    r = raw(_five_hundred(lambda i: 30 + (i % 5) * 15, 10, 40), prof=prof, config=hours(240))
    start = _time.perf_counter()
    week = build(r)
    elapsed = _time.perf_counter() - start
    assert week.status == "infeasible"
    assert week.options  # at least one way out, each proved
    assert elapsed < 3.0, elapsed


# --------------------------------------------------------------------------- #
# Router
# --------------------------------------------------------------------------- #


@pytest.fixture
def api(monkeypatch):
    import nova.api.main as nova_app
    import shared.auth as auth
    from nova.api.deps import get_supabase

    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=ME))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    holder: dict[str, Any] = {"db": world([topic(est=90)])}
    nova_app.app.dependency_overrides[get_supabase] = lambda: holder["db"]
    yield TestClient(nova_app.app, raise_server_exceptions=False), holder, monkeypatch
    nova_app.app.dependency_overrides.clear()


def _body(**kw):
    return {"local_now": datetime.now(IST).replace(hour=9).isoformat(), "request_id": REQ, "dry_run": True, **kw}


def test_route_plans_and_guards(api):
    client, holder, _ = api
    h = {"Authorization": "Bearer tok"}
    assert client.post(f"/study-plan/{ME}/week", json=_body()).status_code == 401
    assert client.post(f"/study-plan/{OTHER}/week", json=_body(), headers=h).status_code == 403
    ok = client.post(f"/study-plan/{ME}/week", json=_body(), headers=h)
    assert ok.status_code == 200, ok.text
    assert ok.json()["status"] == "on_track" and ok.json()["dry_run"] is True
    assert client.post(f"/study-plan/{ME}/week", json=_body(local_now="2026-12-22T09:00:00"),
                       headers=h).status_code == 422
    far = (datetime.now(IST) + timedelta(days=3)).isoformat()
    assert client.post(f"/study-plan/{ME}/week", json=_body(local_now=far), headers=h).status_code == 422
    assert client.post(f"/study-plan/{ME}/week", json=_body(request_id="nope"), headers=h).status_code == 422


def test_route_is_rate_limited_like_other_nova_routes(api):
    import shared.auth as auth
    from shared.rate_limiting import SlidingWindowRateLimiter

    client, _holder, monkeypatch = api
    monkeypatch.setattr(auth, "rate_limiter", SlidingWindowRateLimiter({"nova": (1, 60.0)}))
    h = {"Authorization": "Bearer tok"}
    client.post(f"/study-plan/{ME}/week", json=_body(), headers=h)
    resp = client.post(f"/study-plan/{ME}/week", json=_body(), headers=h)
    assert resp.status_code == 429 and "Retry-After" in resp.headers


def test_route_maps_conflicts_and_hides_errors(api):
    client, holder, monkeypatch = api
    h = {"Authorization": "Bearer tok"}
    import nova.api.routers.study_plan as route

    def conflict(*_a, **_k):
        raise sps.PlanConflictError("Tasks changed while saving; nothing was applied.")

    monkeypatch.setattr(route, "plan_week", conflict)
    assert client.post(f"/study-plan/{ME}/week", json=_body(), headers=h).status_code == 409

    def boom(*_a, **_k):
        raise RuntimeError("secret detail")

    monkeypatch.setattr(route, "plan_week", boom)
    resp = client.post(f"/study-plan/{ME}/week", json=_body(), headers=h)
    assert resp.status_code == 500 and "secret" not in resp.text


# --------------------------------------------------------------------------- #
# Soft track weeks
# --------------------------------------------------------------------------- #


def _track(started: date, name="dsa") -> dict:
    return {"user_id": ME, "track": name, "started_on": started.isoformat(), "paused_at": None}


def _week_end(started: date, week: int) -> date:
    return started + timedelta(days=7 * (week - 1) + 6)


def test_three_weeks_behind_shifts_the_track_and_keeps_order_and_spacing():
    started = TODAY - timedelta(days=36)  # day 36 of the track: week 6
    tracks = [_track(started), _track(TODAY - timedelta(days=2), "web")]
    done_w1 = topic(subject=None, track="dsa", week=1, progress={"status": "done"})  # finished: no effect
    w3 = topic(subject=None, track="dsa", week=3, sort=1)
    w4 = topic(subject=None, track="dsa", week=4, sort=2)
    w6 = topic(subject=None, track="dsa", week=6, sort=3)
    w8 = topic(subject=None, track="dsa", week=8, sort=4)
    own_date = topic(subject=None, track="dsa", week=2, progress={"target_date": (TODAY + timedelta(days=1)).isoformat()})
    web = topic(subject=None, track="web", week=1)
    r = raw([done_w1, w3, w4, w6, w8, own_date, web], prof=profile(tracks=tracks))
    choice = choose_topics(r, ME, TODAY)
    got = {t.id: t for t in choice.topics}
    assert choice.behind_weeks == {"dsa": 3, "web": 0}
    # The earliest unfinished week (3) is now due at the end of the current track week (6).
    assert got[w3["id"]].deadline.day == _week_end(started, 6) == TODAY + timedelta(days=5)
    for row, week in ((w3, 3), (w4, 4), (w6, 6), (w8, 8)):
        assert got[row["id"]].deadline.day == _week_end(started, week + 3)
        assert got[row["id"]].deadline.week == week and got[row["id"]].deadline.shifted_weeks == 3
    # The student's own target_date is hard and stays.
    assert got[own_date["id"]].deadline.day == TODAY + timedelta(days=1)
    assert got[own_date["id"]].deadline.kind == "target"
    # A track on schedule is not moved.
    assert got[web["id"]].deadline.day == _week_end(TODAY - timedelta(days=2), 1)
    assert got[web["id"]].deadline.shifted_weeks == 0
    assert sps.reason_text(got[w3["id"]], TODAY, got, {}) == "Catching up on Data Structures and Algorithms: due in 5 days"


def test_track_in_its_current_week_is_not_behind():
    started = TODAY - timedelta(days=10)  # week 2
    w2 = topic(subject=None, track="dsa", week=2)
    choice = choose_topics(raw([w2], prof=profile(tracks=[_track(started)])), ME, TODAY)
    assert choice.behind_weeks == {"dsa": 0}
    assert choice.topics[0].deadline.day == _week_end(started, 2)


def test_track_shift_is_never_saved():
    started = TODAY - timedelta(days=36)
    rows = [topic(subject=None, track="dsa", week=w, est=60) for w in (3, 4)]
    db = world(rows, prof=profile(tracks=[_track(started)]))
    first = call(db)
    assert first["behind_weeks"] == {"dsa": 3}
    # Only the plan itself is written (the fake refuses update / upsert / delete outright).
    assert [e for e in db.log if e[1] != "select"] == [("nova_why_log", "insert"), ("apply_study_plan", "rpc")]
    assert db.tables["users"][0]["student_tracks"][0]["started_on"] == started.isoformat()
    again = call(db)
    assert again["behind_weeks"] == {"dsa": 3} and not again["saved"]


def test_missing_only_track_dates_is_at_risk_not_infeasible():
    started = TODAY - timedelta(days=36)
    rows = [topic(subject=None, track="dsa", week=w, est=600) for w in (3, 4, 5)]
    week = build(raw(rows, prof=profile(tracks=[_track(started)]), config=hours(60)))
    assert week.status == "at_risk"
    assert week.behind_weeks == {"dsa": 3}
    assert {"code": "track_behind", "behind_weeks": {"dsa": 3}} in week.warnings
    assert any(w["code"] == "track_dates_missed" and w["tracks"] == ["dsa"] for w in week.warnings)
    assert week.options == []
    assert week.payload  # the track work is still planned


def test_three_weeks_behind_with_an_exam_in_two_days():
    # Today is the last day of track week 6, so the shifted track date (today) is earlier than the
    # exam's (tomorrow): track work must yield to the exam.
    started = TODAY - timedelta(days=41)
    exams = {"quiz1": TODAY + timedelta(days=2)}
    prof = profile([user_subject(US1, exams=exams)], tracks=[_track(started)])
    track_rows = [topic(subject=None, track="dsa", week=w, est=120, sort=w) for w in (3, 4, 5)]
    exam_topic = topic(exam="quiz1", est=100, name="Graphs", sort=99)
    week = build(raw([*track_rows, exam_topic], prof=prof, config=hours(60)))
    assert week.behind_weeks == {"dsa": 3}
    assert week.status == "at_risk"  # the exam is met; only the track date is missed
    graphs = [p for p in week.payload if p["study_topic_id"] == exam_topic["id"]]
    assert sum(p["timer_seconds"] for p in graphs) // 60 == 100
    assert max(p["planned_for"] for p in graphs) <= (TODAY + timedelta(days=1)).isoformat()
    assert graphs[0]["reason"] == "DSA Quiz 1 is in 2 days"
    assert {p["study_topic_id"] for p in week.payload} >= {r["id"] for r in track_rows}  # still planned, later


def test_behind_track_plus_an_impossible_exam_is_infeasible_with_hard_date_options():
    started = TODAY - timedelta(days=41)
    exams = {"quiz1": TODAY + timedelta(days=2)}
    prof = profile([user_subject(US1, exams=exams)], tracks=[_track(started)])
    track_rows = [topic(subject=None, track="dsa", week=w, est=120) for w in (3, 4)]
    exam_topic = topic(exam="quiz1", est=200)  # 200 minutes by tomorrow at 60 a day: impossible
    week = build(raw([*track_rows, exam_topic], prof=prof, config=hours(60)))
    assert week.status == "infeasible"
    kinds = {o["kind"]: o for o in week.options}
    assert kinds["more_minutes"]["extra_minutes_per_day"] == 45  # 2 days x 105 >= 200, x 90 is not
    assert kinds["move_date"]["topic_ids"] == [exam_topic["id"]]  # only hard dates are offered


# --------------------------------------------------------------------------- #
# Prerequisites dated by the topics that need them
# --------------------------------------------------------------------------- #


def _basics_world(exam_day: date, stated: int = 60):
    basics = topic(est=60, name="Basics", sort=1)  # undated
    exam_topic = topic(est=60, name="ExamTopic", exam="quiz1", prereqs=[basics["id"]], sort=2)
    other = topic(est=300, name="Other", sort=3, progress={"target_date": "2027-01-05"})
    prof = profile([user_subject(US1, exams={"quiz1": exam_day})])
    return basics, exam_topic, other, raw([basics, exam_topic, other], prof=prof, config=hours(stated))


def test_undated_prerequisite_takes_the_exam_date_and_the_plan_is_on_track():
    basics, exam_topic, other, r = _basics_world(date(2026, 12, 26))  # 60 min/day from Tue 22 Dec
    choice = choose_topics(r, ME, TODAY)
    setup = sps.PlanSetup(TODAY, {w: 60 for w in range(7)}, (), 0, minutes_left_today(MORNING))
    # The normal plan does Other (dated) before Basics (undated), so ExamTopic misses its date.
    normal = run_planner(choice.topics, setup)
    assert sps._missed(normal, choice.topics)[0] == (exam_topic["id"],)

    week = build(r)
    assert week.status == "on_track"
    assert {"code": "plan_variant", "variant": "dated_prerequisites"} in week.warnings
    days = {p["study_topic_id"]: [] for p in week.payload}
    for p in week.payload:
        days[p["study_topic_id"]].append(p["planned_for"])
    assert max(days[basics["id"]]) <= min(days[exam_topic["id"]])
    assert max(days[exam_topic["id"]]) <= "2026-12-25"  # the day before the exam
    for p in week.payload:
        if p["study_topic_id"] == basics["id"]:
            assert p["reason"] == "Needed before ExamTopic"
        if p["study_topic_id"] == exam_topic["id"]:
            n = (date(2026, 12, 26) - date.fromisoformat(p["planned_for"])).days
            assert p["reason"] == f"DSA Quiz 1 is in {n} days"


def test_prerequisite_dating_is_used_only_when_it_misses_fewer_hard_dates():
    # Nothing is missed by the normal plan: it is used as it is.
    basics, exam_topic, other, r = _basics_world(date(2026, 12, 26), stated=240)
    assert not any(w["code"] == "plan_variant" for w in build(r).warnings)


def test_options_are_proved_with_the_same_plan_choice():
    # Exam on 23 Dec: Basics and ExamTopic both have to be done today (60 min): infeasible.
    basics, exam_topic, other, r = _basics_world(date(2026, 12, 23))
    week = build(r)
    assert week.status == "infeasible"
    kinds = {o["kind"]: o for o in week.options}
    choice = choose_topics(r, ME, TODAY)
    setup = sps.PlanSetup(TODAY, {w: 60 for w in range(7)}, (), 0, minutes_left_today(MORNING))
    extra = kinds["more_minutes"]["extra_minutes_per_day"]
    assert extra == 60  # 120 today fits Basics and ExamTopic, but only with Basics dated early
    more = {w: 60 + extra for w in range(7)}
    assert sps.evaluate(choice.topics, setup, stated=more).status != "infeasible"
    assert sps.evaluate(choice.topics, setup, stated={w: 60 + extra - 15 for w in range(7)}).status == "infeasible"
    # Judged on the normal plan alone, the same minutes would not have looked enough.
    assert sps._missed(run_planner(choice.topics, setup, stated=more), choice.topics)[0]
    moved = kinds["move_date"]
    assert moved["topic_ids"] == [exam_topic["id"]]
    shifted = sps._modified(choice.topics, shift=dict.fromkeys(moved["topic_ids"], moved["days"]))
    assert sps.evaluate(shifted, setup).status != "infeasible"


def test_missed_is_computed_once_per_plan(monkeypatch):
    started = TODAY - timedelta(days=41)
    prof = profile([user_subject(US1, exams={"quiz1": TODAY + timedelta(days=2)})], tracks=[_track(started)])
    rows = [topic(subject=None, track="dsa", week=w, est=120, sort=w) for w in (3, 4, 5)]
    rows.append(topic(exam="quiz1", est=200, sort=99))  # impossible: options are searched too
    runs, judged = [0], [0]
    real_run, real_missed = sps.run_planner, sps._missed

    def run(*a, **k):
        runs[0] += 1
        return real_run(*a, **k)

    def missed(*a, **k):
        judged[0] += 1
        return real_missed(*a, **k)

    monkeypatch.setattr(sps, "run_planner", run)
    monkeypatch.setattr(sps, "_missed", missed)
    week = build(raw(rows, prof=prof, config=hours(60)))
    assert week.status == "infeasible" and week.options
    assert judged[0] == runs[0] > 1


# --------------------------------------------------------------------------- #
# Merging small pieces
# --------------------------------------------------------------------------- #


def _piece(day_offset: int, topic_id: str, minutes: int, fixed=False):
    return sps.PlannedTask(TODAY + timedelta(days=day_offset), topic_id, "S", minutes, fixed, False,
                           "t" if fixed else None, {"kind": "fixed" if fixed else "planned", "final_piece": False})


def _totals(pieces) -> dict[date, int]:
    out: dict[date, int] = {}
    for p in pieces:
        out[p.day] = out.get(p.day, 0) + p.minutes
    return out


def test_small_piece_merges_into_its_topics_neighbour():
    a, b = "A", "B"
    pieces = [_piece(0, a, 50), _piece(0, b, 30), _piece(0, a, 10)]
    out = sps.merge_small_pieces(pieces)
    assert [(p.topic_id, p.minutes) for p in out] == [(a, 60), (b, 30)]
    assert _totals(out) == _totals(pieces)
    assert out[0].reason["piece_minutes"] == 60


def test_small_piece_prefers_the_piece_before_then_after_and_respects_75():
    a, b = "A", "B"
    # No piece before: merged into the next one of the same topic.
    out = sps.merge_small_pieces([_piece(0, a, 10), _piece(0, b, 20), _piece(0, a, 40)])
    assert [(p.topic_id, p.minutes) for p in out] == [(b, 20), (a, 50)]
    # The one before would pass 75: the one after is used.
    out = sps.merge_small_pieces([_piece(0, a, 60), _piece(0, a, 20), _piece(0, a, 30)])
    assert [p.minutes for p in out] == [60, 50]
    # Nothing fits: left alone.
    out = sps.merge_small_pieces([_piece(0, a, 60), _piece(0, a, 20)])
    assert [p.minutes for p in out] == [60, 20]


def test_merging_never_touches_fixed_tasks_other_topics_or_other_days():
    a = "A"
    pieces = [_piece(0, a, 20, fixed=True), _piece(0, a, 40), _piece(1, a, 10), _piece(0, "B", 15)]
    out = sps.merge_small_pieces(pieces)
    assert out == pieces


def test_merging_keeps_every_days_total_in_a_real_plan():
    # A 60-minute topic on a 100-minute day comes out of the planner as 50 + 10.
    rows = [topic(est=e, sort=i) for i, e in enumerate((60, 35, 70, 15, 95, 40, 20, 130, 55))]
    r = raw(rows, config=hours({1: 45, 2: 100, 3: 100, 4: 35, 5: 60, 6: 85, 7: 30}))
    choice = choose_topics(r, ME, TODAY)
    setup = sps.PlanSetup(TODAY, sps._capacity(r.config, ME), (), 0, minutes_left_today(MORNING))
    plan = run_planner(choice.topics, setup)
    raw_pieces = [p for p in plan.tasks if p.task_id != ELAPSED_BLOCK_ID and p.day <= TODAY + timedelta(days=6)]
    assert [p.minutes for p in raw_pieces if p.day == TODAY and p.topic_id == rows[0]["id"]] == [50, 10]
    week = build(r)
    today = [t for t in week.days[TODAY.isoformat()] if t["study_topic_id"] == rows[0]["id"]]
    assert [t["minutes"] for t in today] == [60]  # merged
    got = {date.fromisoformat(d): sum(t["minutes"] for t in items) for d, items in week.days.items() if items}
    assert got == _totals(raw_pieces)
    for items in week.days.values():
        for t in items:
            same = [x for x in items if x["study_topic_id"] == t["study_topic_id"] and x is not t]
            if t["minutes"] < 25:
                assert all(x["minutes"] + t["minutes"] > 75 for x in same)


# --------------------------------------------------------------------------- #
# Impossible target_week
# --------------------------------------------------------------------------- #


def test_target_week_with_an_impossible_date_is_ignored_with_a_warning():
    started = TODAY - timedelta(days=3)
    huge = topic(subject=None, track="dsa", week=2_000_000_000)  # more days than a timedelta holds
    past_9999 = topic(subject=None, track="dsa", week=600_000)  # a date after year 9999
    fine = topic(subject=None, track="dsa", week=2)
    r = raw([huge, past_9999, fine], prof=profile(tracks=[_track(started)]))
    choice = choose_topics(r, ME, TODAY)
    got = {t.id: t for t in choice.topics}
    assert got[huge["id"]].deadline is None and got[past_9999["id"]].deadline is None
    assert got[fine["id"]].deadline.day == _week_end(started, 2)
    assert {"code": "target_week_ignored", "topics": sorted([huge["id"], past_9999["id"]])} in choice.warnings
    week = build(r)
    assert week.status in ("on_track", "at_risk")
    assert any(w["code"] == "target_week_ignored" for w in week.warnings)


def test_target_week_that_overflows_only_when_the_track_catches_up_is_ignored():
    # A track started in year 1 is ~105,000 weeks behind; week 500,000 is a real date (year ~9577)
    # until it moves that many weeks later.
    started = date(1, 1, 1)
    late = topic(subject=None, track="dsa", week=1)
    far = topic(subject=None, track="dsa", week=500_000)
    choice = choose_topics(raw([late, far], prof=profile(tracks=[_track(started)])), ME, TODAY)
    got = {t.id: t for t in choice.topics}
    assert got[far["id"]].deadline is None
    assert got[late["id"]].deadline is not None and got[late["id"]].deadline.day >= TODAY
    assert {"code": "target_week_ignored", "topics": [far["id"]]} in choice.warnings


def test_route_answers_an_impossible_target_week_without_a_500(api):
    client, holder, _ = api
    started = datetime.now(IST).date() - timedelta(days=3)
    holder["db"] = world([topic(subject=None, track="dsa", week=2_000_000_000, est=60)],
                         prof=profile(tracks=[_track(started)]))
    resp = client.post(f"/study-plan/{ME}/week", json=_body(), headers={"Authorization": "Bearer tok"})
    assert resp.status_code == 200, resp.text
    assert any(w["code"] == "target_week_ignored" for w in resp.json()["warnings"])


# --------------------------------------------------------------------------- #
# One plan at a time per user
# --------------------------------------------------------------------------- #


def test_two_simultaneous_plans_for_one_user_save_one_set_of_todays_tasks(monkeypatch):
    import threading

    db = world([topic(est=90)])
    loaded = threading.Barrier(2)
    real_load = sps.load_plan_data

    def slow_load(*a, **k):
        data = real_load(*a, **k)
        try:  # without a lock both requests are loaded before either saves
            loaded.wait(timeout=1.0)
        except threading.BrokenBarrierError:
            pass
        return data

    monkeypatch.setattr(sps, "load_plan_data", slow_load)
    bodies: list[dict] = []
    errors: list[BaseException] = []

    def run(req: str) -> None:
        try:
            bodies.append(call(db, req=req))
        except BaseException as e:  # noqa: BLE001 - reported below
            errors.append(e)

    threads = [threading.Thread(target=run, args=(str(uuid.uuid4()),)) for _ in range(2)]
    for th in threads:
        th.start()
    for th in threads:
        th.join(timeout=10)
    assert not errors and len(bodies) == 2
    today_rows = [t for t in db.tables["tasks"] if t["user_id"] == ME and t["origin"] == "nova"
                  and t["planned_for"] == TODAY.isoformat() and t["status"] == "pending"]
    assert sum(1 for b in bodies if b["saved"]) == 1
    saved = next(b for b in bodies if b["saved"])
    one_set = sorted(x["id"] for x in saved["days"][TODAY.isoformat()])
    assert one_set and sorted(t["id"] for t in today_rows) == one_set  # 90 minutes, as one plan made them
    assert sum(t["timer_seconds"] for t in today_rows) == 90 * 60
    for b in bodies:  # the later request planned from the saved tasks
        assert sorted(x["id"] for x in b["days"][TODAY.isoformat()]) == one_set
    assert len(sps._PLAN_LOCKS._locks) == 0  # nothing left behind


def test_plan_lock_is_per_user_and_does_not_grow():
    import threading

    locks = sps._UserLocks()

    def try_hold(user: str, out: list) -> None:
        try:
            with locks.hold(user, timeout=0.2):
                out.append("held")
        except sps.PlanConflictError:
            out.append("busy")

    with locks.hold(ME):
        got: list[str] = []
        for user in (OTHER, ME):
            th = threading.Thread(target=try_hold, args=(user, got))
            th.start()
            th.join(timeout=5)
        assert got == ["held", "busy"]  # another student is never blocked; the same one waits
        assert len(locks._locks) == 1
    assert len(locks._locks) == 0
    for n in range(50):
        with locks.hold(uid(9000 + n)):
            pass
    assert len(locks._locks) == 0
