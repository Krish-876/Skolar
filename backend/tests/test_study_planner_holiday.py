"""Holiday mode in the weekly planner (study_planner_service: active_holiday, holiday_capacity,
choose_topics with a holiday, plan_holiday, build_week_plan).

Same fake data as test_study_planner_service: no network, no keys.
"""

from __future__ import annotations

from datetime import date, timedelta
from typing import Any

from nova.services import study_planner_service as sps
from nova.services.study_planner_service import Holiday, active_holiday, holiday_capacity
from tests.test_study_planner_service import (
    ME,
    OTHER,
    SUBJ,
    TODAY,
    US1,
    build,
    hours,
    profile,
    raw,
    task,
    topic,
    uid,
    user_subject,
)

EX_MID, EX_COMPRE, EX_QUIZ = uid(70001), uid(70002), uid(70003)
G1 = uid(80001)
MIDSEM = TODAY + timedelta(days=4)  # inside the week
COMPRE = TODAY + timedelta(days=20)
QUIZ = TODAY + timedelta(days=2)
TRACKS = [{"user_id": ME, "track": "dsa", "started_on": "2026-12-01", "paused_at": None}]


def subjects(quiz: bool = False) -> list[dict]:
    us = user_subject(US1, exams={"midsem": MIDSEM, "compre": COMPRE, **({"quiz1": QUIZ} if quiz else {})})
    ids = {"midsem": EX_MID, "compre": EX_COMPRE, "quiz1": EX_QUIZ}
    us["user_subject_exams"] = [dict(e, id=ids[e["exam_type"]]) for e in us["user_subject_exams"]]
    return [us]


def goal(title: str = "Research", minutes: int = 180) -> dict:
    return {"id": G1, "user_id": ME, "name": title, "weekly_minutes": minutes, "created_at": "2026-12-01T00:00:00+00:00",
            "confirmed_at": "2026-12-01T00:00:00+00:00", "paused_at": None}


def holiday_row(keep_prep: bool = True, minutes: int | None = 300, exams: dict[str, bool] | None = None, *,
                user: str = ME, started: date = TODAY - timedelta(days=1), ended: date | None = None) -> dict:
    return {"user_id": user, "started_on": started.isoformat(), "ended_on": ended.isoformat() if ended else None,
            "keep_prep": keep_prep, "prep_minutes_per_week": minutes if keep_prep else None,
            "student_holiday_exams": [{"exam_id": k, "keep_prep": v} for k, v in (exams or {}).items()]}


def prof(*holidays: dict, quiz: bool = False, goals: tuple[dict, ...] = (goal(),)) -> dict:
    return {**profile(subjects(quiz), tracks=TRACKS), "career_units": list(goals), "student_holidays": list(holidays)}


MID_TOPIC = topic(subject=SUBJ, exam="midsem", est=120, name="Midsem prep")
COMPRE_TOPIC = topic(subject=SUBJ, exam="compre", est=240, name="Compre prep")
TRACK_TOPIC = topic(scope="base", subject=None, track="dsa", est=900, name="Arrays")
PLAIN_TOPIC = topic(subject=SUBJ, est=90, name="Lecture notes")  # college, no exam
OWN_DAY = TODAY + timedelta(days=1)


def world(*holidays: dict, quiz: bool = False, extra_topics: tuple[dict, ...] = (), extra_tasks: tuple[dict, ...] = ()):
    own = task(day=OWN_DAY, origin="student", minutes=45, title="My own revision", tid=uid(60001))
    future_nova = task(day=TODAY + timedelta(days=3), topic_id=COMPRE_TOPIC["id"], tid=uid(60002), minutes=60)
    return raw(
        topics=[MID_TOPIC, COMPRE_TOPIC, TRACK_TOPIC, PLAIN_TOPIC, *extra_topics],
        tasks=[own, future_nova, *extra_tasks],
        prof=prof(*holidays, quiz=quiz),
    )


def minutes_of(week, topic_row: dict) -> int:
    return sum(p["timer_seconds"] // 60 for p in week.payload if p["study_topic_id"] == topic_row["id"])


def items_of(week, topic_row: dict) -> list[dict]:
    return [p for p in week.payload if p["study_topic_id"] == topic_row["id"]]


def warning(week, code: str) -> list[dict[str, Any]]:
    return [w for w in week.warnings if w.get("code") == code]


# --------------------------------------------------------------------------- #
# No holiday: exactly as before
# --------------------------------------------------------------------------- #


def test_no_holiday_rows_plan_is_unchanged() -> None:
    plain = build(world())
    # An ended holiday, another student's open one and one starting tomorrow change nothing.
    others = build(world(
        holiday_row(started=TODAY - timedelta(days=9), ended=TODAY - timedelta(days=2)),
        holiday_row(user=OTHER),
        holiday_row(started=TODAY + timedelta(days=1)),
    ))
    assert others.as_response() == plain.as_response()
    assert others.payload == plain.payload
    assert others.changes == plain.changes
    assert "holiday" not in plain.as_response()
    # ...and the normal plan does plan college work and the goal.
    assert minutes_of(plain, MID_TOPIC) > 0
    assert any(p["title"] == "Research" and p["study_topic_id"] is None for p in plain.payload)


def test_holiday_ending_today_is_a_normal_day() -> None:
    ended_today = build(world(holiday_row(ended=TODAY)))
    assert ended_today.as_response() == build(world()).as_response()


def test_a_broken_holiday_row_is_ignored() -> None:
    bad = build(world(holiday_row(keep_prep=True, minutes=None)))
    assert bad.as_response() == build(world()).as_response()


# --------------------------------------------------------------------------- #
# "Yes, keep prepping"
# --------------------------------------------------------------------------- #


def test_keep_prep_plans_only_placement_and_kept_exams() -> None:
    week = build(world(holiday_row(True, 300, {EX_MID: True, EX_COMPRE: False})))
    # Placement prep fills exactly the chosen minutes a week.
    assert minutes_of(week, TRACK_TOPIC) == 300
    # The kept exam is prepared, only before its date, only as much as it needs.
    mid = items_of(week, MID_TOPIC)
    assert mid and all(date.fromisoformat(p["planned_for"]) < MIDSEM for p in mid)
    assert minutes_of(week, MID_TOPIC) == 120
    # The unticked exam and plain college work are not planned.
    assert items_of(week, COMPRE_TOPIC) == [] and items_of(week, PLAIN_TOPIC) == []
    # The goal waits.
    assert not any(p["study_topic_id"] is None for p in week.payload)
    body = week.as_response()["holiday"]
    assert body["keep_prep"] is True and body["prep_minutes_per_week"] == 300
    assert body["paused_goals"] == [{"id": G1, "title": "Research"}]
    assert [e["exam_type"] for e in body["exams_kept"]] == ["midsem"]


def test_kept_exam_prep_does_not_use_placement_minutes() -> None:
    with_exam = build(world(holiday_row(True, 300, {EX_MID: True, EX_COMPRE: False})))
    without_exam = build(world(holiday_row(True, 300, {EX_MID: False, EX_COMPRE: False})))
    assert minutes_of(with_exam, TRACK_TOPIC) == minutes_of(without_exam, TRACK_TOPIC) == 300
    assert minutes_of(with_exam, MID_TOPIC) == 120 and minutes_of(without_exam, MID_TOPIC) == 0


def test_placement_minutes_follow_usual_study_days() -> None:
    expected = holiday_capacity(300, {d: 120 for d in range(7)})
    week = build(world(holiday_row(True, 300, {EX_MID: False, EX_COMPRE: False})))
    per_day: dict[str, int] = {}
    for p in items_of(week, TRACK_TOPIC):
        per_day[p["planned_for"]] = per_day.get(p["planned_for"], 0) + p["timer_seconds"] // 60
    for key, minutes in per_day.items():
        assert minutes <= expected[date.fromisoformat(key).weekday()]


def test_own_tasks_stay_and_future_college_tasks_are_dropped() -> None:
    week = build(world(holiday_row(True, 300, {EX_MID: True, EX_COMPRE: False})))
    own = [i for i in week.days[OWN_DAY.isoformat()] if i["id"] == uid(60001)]
    assert own == [dict(own[0], fixed=True, source="student", minutes=45, title="My own revision")]
    assert uid(60001) not in [p["id"] for p in week.payload]  # never rewritten
    assert uid(60002) in week.changes["dropped"]
    assert week.should_save


def test_affected_deadlines_are_reported() -> None:
    week = build(world(holiday_row(True, 300, {EX_MID: True, EX_COMPRE: False})))
    [w] = warning(week, "holiday_deadlines_affected")
    assert [t["id"] for t in w["topics"]] == [COMPRE_TOPIC["id"]]
    assert w["topics"][0]["kind"] == "exam"


# --------------------------------------------------------------------------- #
# "No, nothing at all"
# --------------------------------------------------------------------------- #


def test_no_prep_plans_only_kept_exams_on_usual_hours() -> None:
    week = build(world(holiday_row(False, None, {EX_MID: True, EX_COMPRE: False})))
    assert minutes_of(week, TRACK_TOPIC) == 0
    assert minutes_of(week, MID_TOPIC) == 120
    assert all(date.fromisoformat(p["planned_for"]) < MIDSEM for p in items_of(week, MID_TOPIC))
    assert items_of(week, COMPRE_TOPIC) == [] and items_of(week, PLAIN_TOPIC) == []
    assert not any(p["study_topic_id"] is None for p in week.payload)  # goals paused
    assert week.as_response()["holiday"]["keep_prep"] is False


def test_no_prep_and_no_exam_plans_nothing_but_keeps_own_tasks() -> None:
    week = build(world(holiday_row(False, None, {EX_MID: False, EX_COMPRE: False})))
    assert week.payload == []
    assert week.status == "on_track"
    assert any(i["id"] == uid(60001) and i["source"] == "student" for i in week.days[OWN_DAY.isoformat()])
    assert uid(60002) in week.changes["dropped"] and week.should_save
    assert {t["id"] for t in warning(week, "holiday_deadlines_affected")[0]["topics"]} == {
        MID_TOPIC["id"], COMPRE_TOPIC["id"]}


# --------------------------------------------------------------------------- #
# Kept exams that do not fit, and exams with no choice saved
# --------------------------------------------------------------------------- #


def _too_big() -> dict:
    return topic(subject=SUBJ, exam="quiz1", est=2000, name="Quiz cram")


def test_exam_that_cannot_fit_is_warned_not_dropped_keep_prep() -> None:
    big = _too_big()
    week = build(world(holiday_row(True, 300, {EX_MID: False, EX_COMPRE: False, EX_QUIZ: True}),
                       quiz=True, extra_topics=(big,)))
    planned = items_of(week, big)
    assert planned, "what fits is still planned"
    assert all(date.fromisoformat(p["planned_for"]) < QUIZ for p in planned)
    [w] = warning(week, "holiday_exam_prep_short")
    assert w["exam_type"] == "quiz1" and w["exam_date"] == QUIZ.isoformat()
    assert minutes_of(week, TRACK_TOPIC) == 300  # prep keeps its own minutes
    assert week.status == "infeasible"


def test_exam_that_cannot_fit_is_warned_not_dropped_no_prep() -> None:
    big = _too_big()
    week = build(world(holiday_row(False, None, {EX_MID: False, EX_COMPRE: False, EX_QUIZ: True}),
                       quiz=True, extra_topics=(big,)))
    assert items_of(week, big)
    assert all(date.fromisoformat(p["planned_for"]) < QUIZ for p in items_of(week, big))
    assert [w["exam_type"] for w in warning(week, "holiday_exam_prep_short")] == ["quiz1"]


def test_exam_without_a_saved_choice_is_planned_and_reported() -> None:
    week = build(world(holiday_row(False, None, {EX_COMPRE: False})))  # midsem added later
    assert minutes_of(week, MID_TOPIC) == 120
    [w] = warning(week, "holiday_exam_undecided")
    assert [e["exam_type"] for e in w["exams"]] == ["midsem"]


# --------------------------------------------------------------------------- #
# Helpers
# --------------------------------------------------------------------------- #


def test_holiday_capacity_spreads_over_usual_days() -> None:
    stated = {0: 60, 1: 60, 2: 120, 3: 0, 4: 60, 5: 0, 6: 0}
    out = holiday_capacity(300, stated)
    assert sum(out.values()) == 300
    assert out[3] == out[5] == out[6] == 0
    assert out[2] == 2 * out[0]
    assert all(v % 15 == 0 for v in out.values())
    assert holiday_capacity(300, {d: 0 for d in range(7)}) == {d: 0 for d in range(7)}
    capped = holiday_capacity(4200, {0: 60})
    assert capped[0] == sps.MAX_DAY_MINUTES


def test_holiday_capacity_moves_minutes_above_the_day_cap_to_other_days() -> None:
    # Wednesday's share (1000 of 1200) is above 720: it gets 720 and the other 480 go to the
    # other study days, still in proportion to their usual minutes.
    out = holiday_capacity(1200, {0: 60, 1: 60, 2: 600})
    assert out == {0: 240, 1: 240, 2: 720, 3: 0, 4: 0, 5: 0, 6: 0}
    # What is moved can push another day over the cap too; nothing is lost while there is room.
    out = holiday_capacity(2100, {0: 30, 1: 120, 2: 600, 3: 30})
    assert all(v <= sps.MAX_DAY_MINUTES and v % 15 == 0 for v in out.values())
    assert sum(out.values()) == 2100
    assert out[1] == out[2] == sps.MAX_DAY_MINUTES and out[0] == out[3] == 330
    # More than fits on every study day: each is at the cap and the rest is left out.
    assert holiday_capacity(4200, {0: 60, 4: 60}) == {0: 720, 1: 0, 2: 0, 3: 0, 4: 720, 5: 0, 6: 0}


def _prep_only_week(minutes: int, usual: dict[int, int]):
    big = topic(scope="base", subject=None, track="dsa", est=6000, name="Graphs")
    return build(raw(topics=[TRACK_TOPIC, big], prof=prof(holiday_row(True, minutes, {EX_MID: False, EX_COMPRE: False})),
                     config=hours(usual)))


def test_prep_that_fits_on_no_day_is_warned() -> None:
    # Two usual study days (ISO Monday and Tuesday): 1440 minutes at most, 1800 asked for.
    week = _prep_only_week(1800, {1: 60, 2: 60})
    [w] = warning(week, "holiday_prep_over_day_cap")
    assert w == {"code": "holiday_prep_over_day_cap", "minutes_per_week": 1800, "minutes_placed": 1440,
                 "minutes_not_planned": 360}
    per_day: dict[str, int] = {}
    for p in week.payload:
        per_day[p["planned_for"]] = per_day.get(p["planned_for"], 0) + p["timer_seconds"] // 60
    assert all(m <= sps.MAX_DAY_MINUTES for m in per_day.values())
    # When it fits once moved to other days there is no warning.
    assert warning(_prep_only_week(1200, {1: 60, 2: 60, 3: 600}), "holiday_prep_over_day_cap") == []


def test_active_holiday_reads_only_this_students_open_row() -> None:
    p = prof(holiday_row(True, 300, {EX_MID: True}), holiday_row(user=OTHER, keep_prep=False))
    h = active_holiday(p, ME, TODAY)
    assert h == Holiday(TODAY - timedelta(days=1), True, 300, {EX_MID: True})
    assert active_holiday(prof(holiday_row(started=TODAY + timedelta(days=1))), ME, TODAY) is None
    assert active_holiday(prof(holiday_row(ended=TODAY)), ME, TODAY) is None
    assert active_holiday(prof(holiday_row(True, 10)), ME, TODAY) is None
    assert active_holiday({**prof(holiday_row()), "id": OTHER}, ME, TODAY) is None


def test_profile_read_asks_for_holidays_and_exam_ids() -> None:
    assert "user_subject_exams(id, exam_type, exam_date)" in sps._PROFILE_SELECT
    assert "student_holidays(user_id, started_on, ended_on, keep_prep, prep_minutes_per_week, " \
           "student_holiday_exams(exam_id, keep_prep))" in sps._PROFILE_SELECT


# --------------------------------------------------------------------------- #
# The holiday tables not in the database yet (migration not applied)
# --------------------------------------------------------------------------- #


def _pgrst200(a: str, b: str) -> dict[str, Any]:
    """PostgREST's error for an embed of a table that does not exist, as the local stack sends it."""
    return {"code": "PGRST200",
            "details": f"Searched for a foreign key relationship between '{a}' and '{b}' in the schema "
                       "'public', but no matches were found.",
            "hint": f"Perhaps you meant 'student_goals' instead of '{b}'.",
            "message": f"Could not find a relationship between '{a}' and '{b}' in the schema cache"}


def _db_failing_profile_read(error: dict[str, Any] | None, *, only_with_holidays: bool = True):
    """The fake client of test_study_planner_service whose users read fails with ``error`` while it
    asks for the holiday tables (or always). A read without them returns the row without
    ``student_holidays``, as PostgREST would."""
    from postgrest.exceptions import APIError

    from tests.test_study_planner_service import FakeQuery, FakeSupabase
    from tests.test_study_planner_service import world as fake_world

    class Query(FakeQuery):
        def select(self, *a, count=None, **k):
            self.columns = a[0] if a else ""
            return super().select(*a, count=count, **k)

        def execute(self):
            if self.table == "users":
                with_holidays = "student_holidays" in self.columns
                self.db.profile_selects.append(self.columns)
                if error is not None and (with_holidays or not only_with_holidays):
                    raise APIError(error)
                if not with_holidays:
                    res = super().execute()
                    return type(res)(data=[{k: v for k, v in r.items() if k != "student_holidays"}
                                           for r in res.data], count=res.count)
            return super().execute()

    # An open holiday that keeps only placement prep: it would change the plan if it were read.
    db = fake_world([MID_TOPIC, COMPRE_TOPIC, TRACK_TOPIC, PLAIN_TOPIC], prof=prof(holiday_row(False)))
    db.profile_selects = []
    db.table = lambda name: Query(db, name)
    assert isinstance(db, FakeSupabase)
    return db


def test_missing_holiday_table_plans_as_with_no_holiday() -> None:
    from tests.test_study_planner_service import world as fake_world

    no_holiday = build(sps.load_plan_data(fake_world([MID_TOPIC, COMPRE_TOPIC, TRACK_TOPIC, PLAIN_TOPIC],
                                                     prof=prof()), ME, TODAY))
    for missing in (_pgrst200("users", "student_holidays"),
                    _pgrst200("student_holidays", "student_holiday_exams")):
        db = _db_failing_profile_read(missing)
        raw_data = sps.load_plan_data(db, ME, TODAY)
        # Asked once with the holiday tables, then once without them, and nothing else changed.
        assert len(db.profile_selects) == 2
        assert "student_holidays" in db.profile_selects[0]
        assert db.profile_selects[1] == sps._PROFILE_SELECT_NO_HOLIDAYS
        assert "student_holidays" not in (raw_data.profile or {})
        week = build(raw_data)
        assert week.as_response() == no_holiday.as_response()
        assert week.payload == no_holiday.payload
        assert "holiday" not in week.as_response()
        assert minutes_of(week, MID_TOPIC) > 0  # college work is planned: no holiday applied


def test_with_the_holiday_table_the_profile_is_read_once() -> None:
    db = _db_failing_profile_read(None)
    sps.load_plan_data(db, ME, TODAY)
    assert db.profile_selects == [sps._PROFILE_SELECT]


def test_other_profile_read_errors_are_not_hidden() -> None:
    import pytest
    from postgrest.exceptions import APIError

    others = (
        _pgrst200("users", "student_tracks"),  # another missing table
        {"code": "42501", "message": "permission denied for table student_holidays", "details": None, "hint": None},
        {"code": "PGRST301", "message": "JWT expired", "details": None, "hint": None},
    )
    for error in others:
        db = _db_failing_profile_read(error)
        with pytest.raises(APIError) as info:
            sps.load_plan_data(db, ME, TODAY)
        assert info.value.code == error["code"]
        assert len(db.profile_selects) == 1  # not read again
    # The read without the holiday tables failing too is raised, not swallowed.
    db = _db_failing_profile_read(_pgrst200("users", "student_holidays"), only_with_holidays=False)
    with pytest.raises(APIError):
        sps.load_plan_data(db, ME, TODAY)
