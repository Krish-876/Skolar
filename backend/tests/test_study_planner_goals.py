"""Weekly goal minimums in the weekly planner (career_units.weekly_minutes).

No network, no keys. Reuses the helpers and the filter-ignoring fake client of
test_study_planner_service.py. TODAY is Tuesday 2026-12-22: the plan runs Tuesday to Monday, so it
covers the rest of this week (Tuesday to Sunday) and the Monday of the next.
"""

from __future__ import annotations

from datetime import date, timedelta
from typing import Any

from nova.services import study_planner_service as sps
from nova.services.study_planner_service import load_plan_data, reserve_goal_time, spread_minutes, student_goals
from tests.test_study_planner_service import (
    ME,
    OTHER,
    TODAY,
    US1,
    all_tasks,
    build,
    call,
    hours,
    profile,
    raw,
    task,
    topic,
    uid,
    user_subject,
    world,
)

G1, G2, G_OTHER = uid(80001), uid(80002), uid(80003)
SUNDAY = TODAY + timedelta(days=5)
NEXT_MONDAY = TODAY + timedelta(days=6)


def goal(title: str = "Research", minutes: int = 180, *, gid: str = G1, user: str = ME,
         created: str = "2026-12-01T00:00:00+00:00") -> dict:
    return {"id": gid, "user_id": user, "name": title, "weekly_minutes": minutes, "created_at": created,
            "confirmed_at": created, "paused_at": None}


def prof_with(*goals: dict, **kw: Any) -> dict:
    return {**profile(**kw), "career_units": list(goals)}


def goal_session(day: date, minutes: int, title: str = "Research", *, user: str = ME, topic_id: str | None = None,
                 origin: str = "nova") -> dict:
    return {"id": uid(next(_activity_seq)), "user_id": user, "duration_seconds": minutes * 60,
            "completed_on": day.isoformat(), "task_id": uid(next(_activity_seq)),
            "tasks": {"study_topic_id": topic_id, "origin": origin, "title": title}}


_activity_seq = iter(range(900000, 10**7))


def goal_items(week, title: str = "Research") -> list[dict]:
    return [p for p in week.payload if p["study_topic_id"] is None and p["title"] == title]


def goal_minutes_by_day(week, title: str = "Research") -> dict[str, int]:
    out: dict[str, int] = {}
    for t in all_tasks(week):
        if t["study_topic_id"] is None and t["title"] == title:
            out[t["day"]] = out.get(t["day"], 0) + t["minutes"]
    return out


def this_week(by_day: dict[str, int]) -> int:
    return sum(m for d, m in by_day.items() if date.fromisoformat(d) <= SUNDAY)


def day_totals(week) -> dict[str, int]:
    return {d: sum(t["minutes"] for t in items) for d, items in week.days.items()}


def exam_topic(days_to_exam: int, est: int) -> tuple[dict, dict]:
    t = topic(exam="quiz1", est=est, name="Trees")
    prof_subjects = [user_subject(US1, exams={"quiz1": TODAY + timedelta(days=days_to_exam)})]
    return t, {"subjects": prof_subjects}


# --------------------------------------------------------------------------- #
# Pure helpers
# --------------------------------------------------------------------------- #


def test_spread_uses_15_minute_steps_and_blocks_of_at_least_25():
    days = [TODAY + timedelta(days=i) for i in range(6)]
    assert spread_minutes(180, days) == dict.fromkeys(days, 30)
    assert spread_minutes(60, days) == {days[0]: 30, days[1]: 30}  # two blocks of 30, not six of 10
    assert spread_minutes(100, days[:2]) == {days[0]: 60, days[1]: 45}  # rounded up to 105
    assert spread_minutes(15, days) == {days[0]: 15}  # only 15 to give: one short block
    assert spread_minutes(0, days) == {} and spread_minutes(90, []) == {}
    assert all(m % 15 == 0 for m in spread_minutes(999, days).values())


def test_reserve_never_exceeds_free_minutes_and_moves_the_rest_within_the_week():
    g = sps.Goal(G1, "Research", 120)
    stated = dict.fromkeys(range(7), 60)
    free = {TODAY + timedelta(days=i): 60 for i in range(7)}
    free[TODAY + timedelta(days=1)] = 20  # Wednesday: the student's own task leaves 20
    got = reserve_goal_time([g], TODAY, stated, free, {}, {})
    by_day = {b.day: b.minutes for b in got.blocks}
    assert TODAY + timedelta(days=1) not in by_day  # 15 would be a short block: it goes elsewhere
    assert all(by_day.get(d, 0) <= free[d] for d in free)
    assert sum(m for d, m in by_day.items() if d <= SUNDAY) >= 120 and not got.short


# --------------------------------------------------------------------------- #
# No goals: unchanged
# --------------------------------------------------------------------------- #


def test_no_goals_gives_exactly_the_same_plan():
    t1, t2 = topic(est=200, sort=1), topic(est=90, sort=2, progress={"target_date": (TODAY + timedelta(days=3)).isoformat()})
    tasks = [task(day=TODAY + timedelta(days=1), origin="student", minutes=45, title="Lab"),
             task(day=TODAY + timedelta(days=2), topic_id=t1["id"], minutes=50)]
    before = build(raw([t1, t2], tasks=tasks, prof=profile()))
    for prof in (prof_with(), prof_with(goal(user=OTHER, gid=G_OTHER))):
        after = build(raw([t1, t2], tasks=tasks, prof=prof))
        assert after.as_response() == before.as_response()
        assert after.payload == before.payload and after.should_save == before.should_save


# --------------------------------------------------------------------------- #
# Reserving
# --------------------------------------------------------------------------- #


def test_minimum_is_reserved_beside_dated_topics():
    t, kw = exam_topic(6, 200)
    week = build(raw([t], tasks=[task(day=TODAY + timedelta(days=1), origin="student", minutes=100, title="Lab")],
                     prof=prof_with(goal(), **kw)))
    by_day = goal_minutes_by_day(week)
    assert this_week(by_day) >= 180
    assert all(m >= 25 and m % 15 == 0 for m in by_day.values())
    # Wednesday has 20 minutes left after the student's 100-minute task: never more than that.
    assert by_day.get((TODAY + timedelta(days=1)).isoformat(), 0) <= 15
    assert all(total <= 120 for total in day_totals(week).values())
    # The dated topic is still planned around the reserved time.
    assert any(p["study_topic_id"] == t["id"] for p in week.payload)
    for p in goal_items(week):
        assert p["topic"] == "Research" and p["user_subject_id"] is None
        assert p["reason"] == "Weekly goal: 180 min a week"
    assert week.should_save and not [w for w in week.warnings if w["code"] == "goal_minimum_short"]


def test_reserved_blocks_count_in_the_status():
    t, kw = exam_topic(4, 420)  # 4 study days of 120 before the exam: fits alone, not with 600 of goals
    assert build(raw([t], prof=profile(**kw))).status != "infeasible"
    week = build(raw([t], prof=prof_with(goal(minutes=600), **kw)))
    assert week.status == "infeasible"


def test_focused_time_this_week_subtracts():
    monday = TODAY - timedelta(days=1)
    activity = [
        goal_session(monday, 60, title=" research "),  # same goal: trimmed, case ignored
        goal_session(monday - timedelta(days=1), 90),  # last week: does not count
        goal_session(monday, 45, title="Research", topic_id=uid(5)),  # a topic task, not the goal
        goal_session(monday, 45, title="Research", origin="student"),  # the student's own task
        goal_session(monday, 120, user=OTHER),  # another student
    ]
    week = build(raw([], activity=activity, prof=prof_with(goal())))
    assert this_week(goal_minutes_by_day(week)) == 120


def test_focused_time_today_and_todays_pending_goal_task_count():
    today_task = task(day=TODAY, minutes=30, title="Research")
    today_task["study_topic_id"] = None
    week = build(raw([], tasks=[today_task], activity=[goal_session(TODAY, 30)], prof=prof_with(goal())))
    by_day = goal_minutes_by_day(week)
    assert by_day[TODAY.isoformat()] == 30  # today's frozen task only; nothing new today
    assert this_week(by_day) == 150  # 180 - 30 focused today
    frozen = [t for t in week.days[TODAY.isoformat()] if t["title"] == "Research"]
    assert len(frozen) == 1 and frozen[0]["fixed"] and frozen[0]["id"] == today_task["id"]


def test_repeating_the_request_changes_nothing():
    t, kw = exam_topic(6, 200)
    db = world([t], prof=prof_with(goal(), goal("Reading", 90, gid=G2, created="2026-12-02T00:00:00+00:00"), **kw))
    first = call(db, req=str(uid(1001)))
    assert first["saved"] and any(x["title"] == "Research" for d in first["days"].values() for x in d)
    for req in (str(uid(1001)), str(uid(1002))):
        again = call(db, req=req)
        assert not again["saved"], again["changes"]
        assert again["changes"]["unchanged"] > 0
        assert not any(again["changes"][k] for k in ("added", "moved", "updated", "dropped", "missed"))
        shown = {(x["id"], x["day"], x["minutes"]) for d in again["days"].values() for x in d}
        assert shown == {(x["id"], x["day"], x["minutes"]) for d in first["days"].values() for x in d}


def test_goal_task_ids_are_reused_for_the_same_goal_and_day_but_a_timer_never_grows():
    tomorrow, after = TODAY + timedelta(days=1), TODAY + timedelta(days=2)
    same = dict(task(day=tomorrow, minutes=30, title="Research"), study_topic_id=None)
    shorter = dict(task(day=after, minutes=15, title="Research"), study_topic_id=None)
    week = build(raw([], tasks=[same, shorter], prof=prof_with(goal())))
    ids = {p["planned_for"]: p["id"] for p in goal_items(week)}
    assert ids[tomorrow.isoformat()] == same["id"]
    assert ids[after.isoformat()] != shorter["id"]  # 15 -> 30 minutes would grow the timer
    assert shorter["id"] in week.changes["dropped"]


def test_goal_only_no_topics_is_still_planned():
    week = build(raw([], prof=prof_with(goal())))
    assert week.status == "needs_topics"
    assert this_week(goal_minutes_by_day(week)) == 180
    assert week.should_save and week.changes["added"]
    assert all(p["study_topic_id"] is None for p in week.payload)


def test_too_few_study_minutes_warns_how_much_is_short():
    week = build(raw([], prof=prof_with(goal(minutes=600)), config=hours(30)))
    by_day = goal_minutes_by_day(week)
    assert all(total <= 30 for total in day_totals(week).values())
    assert this_week(by_day) == 180  # Tuesday to Sunday, 30 each
    short = [w for w in week.warnings if w["code"] == "goal_minimum_short"]
    assert short == [{"code": "goal_minimum_short", "goal_id": G1, "goal": "Research", "minutes_short": 420}]


def test_infeasible_plan_offers_pausing_the_minimums_and_keeps_them():
    t, kw = exam_topic(4, 420)
    week = build(raw([t], prof=prof_with(goal(minutes=600), **kw)))
    assert week.status == "infeasible"
    pause = [o for o in week.options if o["kind"] == "pause_goal_minimums"]
    assert pause == [{"kind": "pause_goal_minimums", "goal_ids": [G1], "goals": ["Research"]}]
    assert goal_items(week)  # never removed automatically


def test_no_pause_option_when_pausing_would_not_help():
    t, kw = exam_topic(2, 2000)
    week = build(raw([t], prof=prof_with(goal(minutes=120), **kw)))
    assert week.status == "infeasible"
    assert all(o["kind"] != "pause_goal_minimums" for o in week.options)


def test_another_students_goals_are_never_read():
    mine_and_theirs = prof_with(goal(user=OTHER, gid=G_OTHER, title="Their goal"), goal())
    week = build(raw([], prof=mine_and_theirs))
    assert {p["title"] for p in week.payload} == {"Research"}
    assert student_goals(mine_and_theirs, ME) == [sps.Goal(G1, "Research", 180)]
    # A profile row that is not this student's gives no goals at all.
    assert student_goals({**mine_and_theirs, "id": OTHER}, ME) == []
    # Loading: goals come only embedded in this student's users row (filtered by id), never from an
    # unfiltered career_units read.
    db = world([], prof=mine_and_theirs)
    load_plan_data(db, ME, TODAY)
    assert "career_units!career_units_user_id_fkey(" in sps._PROFILE_SELECT
    assert all(name != "career_units" for name, _ in db.log)
    assert db.queries() == 5


def test_goals_are_planned_in_order_and_share_the_free_minutes():
    g1 = goal("Research", 600, created="2026-12-01T00:00:00+00:00")
    g2 = goal("Reading", 600, gid=G2, created="2026-12-02T00:00:00+00:00")
    week = build(raw([], prof=prof_with(g2, g1), config=hours(60)))
    assert all(total <= 60 for total in day_totals(week).values())
    shorts = {w["goal"]: w["minutes_short"] for w in week.warnings if w["code"] == "goal_minimum_short"}
    assert shorts["Reading"] >= shorts["Research"]  # the older goal is served first


def test_repeating_the_request_changes_nothing_when_days_are_tight():
    from tests.test_study_planner_service import MORNING

    late = MORNING.replace(hour=22, minute=20)  # 40 minutes left today
    t, kw = exam_topic(5, 300)
    lab = task(day=TODAY + timedelta(days=2), origin="student", minutes=50, title="Lab")
    for config in (hours(60), hours({1: 0, 2: 45, 3: 60, 4: 0, 5: 90, 6: 30, 7: 0})):
        db = world([t], tasks=[lab], prof=prof_with(goal(minutes=400), goal("Reading", 45, gid=G2), **kw),
                   config=config)
        call(db, req=str(uid(2001)), now=late)
        again = call(db, req=str(uid(2002)), now=late)
        assert not again["saved"], again["changes"]


# --------------------------------------------------------------------------- #
# career_units: only confirmed, unpaused goals with weekly minutes reserve time
# --------------------------------------------------------------------------- #


def test_only_confirmed_unpaused_units_with_minutes_are_goals():
    paused = {**goal("Paused", 120, gid=G2), "paused_at": "2026-12-20T00:00:00+00:00"}
    unconfirmed = {**goal("Unconfirmed", 120, gid=uid(80004)), "confirmed_at": None}
    interest = {**goal("Backend roles", gid=uid(80005)), "weekly_minutes": None}  # a Nova interest, no weekly time
    prof = prof_with(goal(), paused, unconfirmed, interest)
    assert student_goals(prof, ME) == [sps.Goal(G1, "Research", 180)]
    week = build(raw([], prof=prof))
    assert {p["title"] for p in week.payload} == {"Research"}


def test_a_paused_goal_reserves_no_time():
    t, kw = exam_topic(6, 200)
    active = build(raw([t], prof=prof_with(goal(), **kw)))
    paused = build(raw([t], prof=prof_with({**goal(), "paused_at": "2026-12-20T00:00:00+00:00"}, **kw)))
    without = build(raw([t], prof=prof_with(**kw)))
    assert goal_items(active) and not goal_items(paused)
    assert paused.payload == without.payload and paused.status == without.status
    assert not [w for w in paused.warnings if w["code"] == "goal_minimum_short"]


def _shown(body: dict, title: str = "Research") -> dict[str, list[dict]]:
    out: dict[str, list[dict]] = {}
    for day, items in body["days"].items():
        for x in items:
            if x["title"] == title:
                out.setdefault(day, []).append(x)
    return out


def test_pausing_and_resuming_between_two_plans():
    t, kw = exam_topic(6, 200)
    research = goal()
    db = world([t], prof=prof_with(research, **kw))

    first = call(db, req=str(uid(3001)))
    planned = _shown(first)
    assert first["saved"] and sum(x["minutes"] for d, xs in planned.items() if d <= SUNDAY.isoformat() for x in xs) == 180
    later_ids = {x["id"] for d, xs in planned.items() if d > TODAY.isoformat() for x in xs}
    assert later_ids

    # Paused in the app: the next plan reserves nothing and drops the goal's later tasks.
    research["paused_at"] = "2026-12-22T10:00:00+00:00"
    second = call(db, req=str(uid(3002)))
    assert not any(d > TODAY.isoformat() for d in _shown(second))
    assert later_ids <= set(second["changes"]["dropped"])
    assert not [w for w in second["warnings"] if w["code"] == "goal_minimum_short"]
    dropped = {r["id"] for r in db.tables["tasks"] if r["id"] in later_ids and r["status"] == "dropped"}
    assert dropped == later_ids

    # Resumed: the week's minimum is back, on new ids (a dropped id is never sent again).
    research["paused_at"] = None
    third = call(db, req=str(uid(3003)))
    again = _shown(third)
    assert third["saved"]
    assert sum(x["minutes"] for d, xs in again.items() if d <= SUNDAY.isoformat() for x in xs) == 180
    assert not {x["id"] for xs in again.values() for x in xs} & later_ids
