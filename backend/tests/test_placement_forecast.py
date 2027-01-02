"""Tests for nova.services.placement_forecast, its reads and GET /forecast/{user_id}.

The made-up students live in forecast_students.py.  No database, network or model call."""

from __future__ import annotations

from dataclasses import replace
from datetime import date, timedelta
from types import SimpleNamespace
from typing import Any
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

import tests.forecast_students as fs
from nova.services.placement_forecast import (
    ForecastInput,
    ForecastValidationError,
    ProblemResult,
    SemesterRecord,
    StudyDay,
    TrackTopic,
    area_paces,
    find_gate,
    CORE_AREAS,
    forecast,
    required_topics,
    weekly_hours,
)
from nova.services.placement_forecast_service import (
    RawForecastData,
    forecast_input,
    next_topic,
    placement_seconds_on,
)
from nova.services.placement_planner import (
    DEFAULT_CONFIG,
    PlannerInput,
    Topic,
    estimate_pace,
    plan_placement,
    timed_evidence,
)

TODAY = fs.TODAY


def codes(f) -> set[str]:
    return {n["code"] for n in f.notes}


def ph(f) -> float | None:
    """Placement hours a week."""
    return None if f.hours.placement is None else f.hours.placement / 60


# --------------------------------------------------------------------------- #
# Hours by calendar week
# --------------------------------------------------------------------------- #


def test_two_hours_on_sundays_only_is_two_hours_a_week():
    f = forecast(fs.sundays_only())
    assert ph(f) == pytest.approx(2.0)  # not 2 h x 7
    assert f.hours.recorded_weeks == 8
    assert f.outlook == "behind"  # 2 h a week does not reach the gate


def test_two_hours_on_mon_wed_fri_is_six_hours_a_week():
    f = forecast(fs.mon_wed_fri())
    assert ph(f) == pytest.approx(6.0)
    assert f.hours.other == 0
    assert f.finish_weeks.likely == pytest.approx(f.must_have_minutes_left / 360)


def test_a_week_with_no_record_is_unknown_and_planned_but_missed_is_zero():
    w = weekly_hours(TODAY, [StudyDay(date(2026, 12, 14), 120), StudyDay(date(2026, 11, 30), 0, planned_minutes=60)])
    assert w.recorded_weeks == 2 and w.placement == 60  # (120 + 0) / 2 recorded weeks, other six unknown
    assert w.weeks_since_first_record == 3 and w.trailing_gap_weeks == 0
    # only complete weeks before today's week are read
    assert weekly_hours(TODAY, [StudyDay(date(2026, 12, 21), 600)]).recorded_weeks == 0


def test_only_placement_time_counts_and_other_study_is_returned_separately():
    f = forecast(fs.heavy_coursework())
    assert ph(f) == pytest.approx(70 / 60)
    assert f.hours.other is not None and f.hours.other / 60 == pytest.approx(21.0)
    assert "mostly_other_study" in codes(f)
    assert f.outlook == "behind"
    assert f.finish["likely"] is not None and f.finish["likely"] > f.gate.day + timedelta(days=365)
    assert f.to_dict()["hours_per_week"] == {"placement": 1.2, "other_study": 21.0, "stated": 23.0}


# --------------------------------------------------------------------------- #
# No reassurance without evidence
# --------------------------------------------------------------------------- #


def test_no_history_gives_no_finish_date_or_outlook_only_hours_needed():
    f = forecast(fs.no_history())
    assert f.finish == {"early": None, "likely": None, "late": None}
    assert f.if_stated is None and f.outlook == "unknown"
    assert f.hours.placement is None
    assert f.hours_per_week_needed == pytest.approx(f.must_have_minutes_left / 60 / f.weeks_to_gate)
    assert {"no_placement_study_yet", "little_evidence", "unrecorded_weeks_unknown"} <= codes(f)


def test_coursework_alone_is_no_placement_study():
    inp = replace(fs.no_history(), history=fs.days(fs.WINDOW_START, TODAY, placement=0, other=180))
    f = forecast(inp)
    assert f.finish["likely"] is None and f.outlook == "unknown" and "no_placement_study_yet" in codes(f)
    assert f.hours.other is not None and f.hours.other / 60 == pytest.approx(21.0)


def test_likely_uses_hours_really_studied_and_stated_hours_are_shown_separately():
    f = forecast(fs.slow_2_2())
    assert ph(f) == pytest.approx(35 * 7 / 60)
    assert f.finish_weeks.likely == pytest.approx(f.must_have_minutes_left / (35 * 7))
    assert f.if_stated is not None and f.if_stated["minutes_per_week"] == 14 * 60
    assert f.if_stated["finish_likely"] < f.finish["likely"]
    assert "if_stated_assumes_all_hours_on_placement" in codes(f)


def test_slow_2_2_student_is_neither_likely_nor_safe():
    f = forecast(fs.slow_2_2())
    assert f.gate is not None and f.gate.kind == "internship" and f.gate.day == date(2027, 7, 2)
    assert f.outlook not in ("likely", "safe")
    assert f.finish["likely"] > f.gate.day
    assert f.slowest_areas[0] == "dsa" and f.overall_pace > 1.5
    assert "studied_below_stated" in codes(f)


def test_safe_needs_some_evidence_for_pace_and_hours():
    f = forecast(fs.first_year())  # the range ends long before the gate, but only two weeks of records
    assert f.finish["late"] is not None and f.finish["late"] < f.gate.day
    assert f.evidence["hours_level"] == "little"
    assert f.outlook == "likely"
    assert {"code": "outlook_capped", "to": "likely", "because": ["hours"]} in f.notes
    # untimed work: no pace evidence, so no "safe" even with eight good weeks
    untimed = replace(fs.mon_wed_fri(), topics=fs.done(fs.track(), "dsa", 3, None))
    g = forecast(untimed)
    assert g.evidence["pace_level"] == "none" and g.outlook == "likely"
    assert forecast(fs.mon_wed_fri()).outlook == "safe"


def test_three_week_gap_never_makes_the_finish_earlier_or_the_range_narrower():
    gap = forecast(fs.missed_three_weeks())
    steady = forecast(fs.same_student_without_gap())
    missed = forecast(fs.missed_three_weeks_with_plans())
    assert gap.hours.recorded_weeks == 5 and gap.hours.trailing_gap_weeks == 3
    assert ph(gap) == pytest.approx(ph(steady))  # unknown weeks are not zero
    for k in ("early", "likely", "late"):
        assert gap.finish[k] >= steady.finish[k]
    assert gap.finish["late"] > steady.finish["late"]
    assert (gap.finish["late"] - gap.finish["early"]) > (steady.finish["late"] - steady.finish["early"])
    assert steady.outlook == "safe" and gap.outlook == "likely"
    assert "no_recent_records" in codes(gap)
    # planned tasks with no study ARE recorded zero
    assert ph(missed) < 0.7 * ph(steady) and missed.finish["likely"] > steady.finish["likely"]


@pytest.mark.parametrize("gap_weeks", [1, 2, 3, 4, 5, 6, 7])
def test_any_recent_gap_never_helps(gap_weeks):
    steady = forecast(fs.same_student_without_gap())
    start = fs.WINDOW_END - timedelta(weeks=gap_weeks)
    gap = forecast(fs._steady_2_1(fs.days(fs.WINDOW_START, TODAY, placement=85, other=30, skip=(start, TODAY))))
    for k in ("early", "likely", "late"):
        assert gap.finish[k] >= steady.finish[k]
    assert (gap.finish["late"] - gap.finish["early"]) >= (steady.finish["late"] - steady.finish["early"])
    assert LEVEL_RANK[gap.outlook] <= LEVEL_RANK[steady.outlook]


LEVEL_RANK = {"unknown": 0, "behind": 1, "at_risk": 2, "likely": 3, "safe": 4, "done": 5}


def test_revision_is_not_included_is_always_said():
    for make in fs.STUDENTS.values():
        assert "revision_not_included" in codes(forecast(make()))


# --------------------------------------------------------------------------- #
# The other made-up students
# --------------------------------------------------------------------------- #


def test_first_year_is_forecast_years_ahead_against_the_usual_internship_gate():
    f = forecast(fs.first_year())
    assert f.gate is not None and f.gate.kind == "internship"
    assert f.gate.day == date(2028, 7, 2) and f.gate.semester == "3-1"  # a month before 1 August 2028
    assert f.gate.basis == "usual" and f.gate.source == "projected" and not f.gate.passed
    assert f.weeks_to_gate == pytest.approx((date(2028, 7, 2) - TODAY).days / 7)
    assert f.finish["early"] < f.finish["likely"] < f.finish["late"]
    assert f.slowest_areas == ("dsa",)


def test_3_2_student_is_past_the_internship_gate_and_compared_with_placements():
    inp = fs.third_year_3_2()
    f = forecast(inp)
    assert f.gate is not None and f.gate.kind == "placement" and f.gate.day == date(2027, 8, 1)
    internship = find_gate(TODAY, inp.semesters, "internship")
    assert internship is not None and internship.passed and internship.source == "semester_record"
    assert internship.day == date(2026, 8, 3) - timedelta(days=30)
    assert f.outlook == "safe" and f.evidence["level"] == "good"


def test_more_evidence_narrows_the_range():
    thin = forecast(fs.first_year())
    thick = forecast(fs.third_year_3_2())
    ratio = lambda f: f.finish_weeks.late / f.finish_weeks.early  # noqa: E731
    assert ratio(thick) < ratio(thin)


# --------------------------------------------------------------------------- #
# Pace and work left
# --------------------------------------------------------------------------- #


def tt(tid: str, area: str, est: int = 100, must: bool = True, **kw) -> TrackTopic:
    return TrackTopic(Topic(tid, area, est, **kw), area, must)


def test_area_pace_falls_back_to_the_overall_pace_with_little_evidence():
    topics = [
        *(tt(f"d{i}", "dsa", 100, status="done", focused_minutes=150) for i in range(10)),
        tt("o0", "os", 50, status="done", focused_minutes=25),  # 50 timed minutes: little evidence
        tt("n0", "cn", 100),  # none
    ]
    overall, paces = area_paces(topics)
    assert overall == estimate_pace([t.topic for t in topics])
    assert paces["dsa"][2] == "own" and paces["dsa"][0] > overall
    assert paces["os"][2] == "overall" and abs(paces["os"][0] - overall) < abs(0.5 - overall)
    assert paces["cn"] == (overall, 0.0, "overall")


def test_required_topics_include_open_prerequisites_and_leave_out_optional_and_skipped():
    topics = [
        tt("base", "dsa", must=False),  # optional, but a must-have topic needs it
        tt("tree", "dsa", prerequisites=("base",)),
        tt("extra", "dsa", must=False),
        tt("skip", "os", status="skipped"),
        tt("done", "os", status="done"),
        tt("cn", "cn"),
    ]
    inp = ForecastInput(TODAY, topics, None)
    assert {t.topic.id for t in required_topics(inp)} == {"base", "tree", "cn"}
    assert {t.topic.id for t in required_topics(replace(inp, areas=["dsa"]))} == {"base", "tree"}
    assert "skipped_must_have_left_out" in codes(forecast(inp))


def test_finished_requested_area_is_done():
    f = forecast(ForecastInput(TODAY, [tt("a", "dsa", status="done")], {0: 60}, areas=["dsa"]))
    assert f.must_have_minutes_left == 0 and f.outlook == "done" and f.finish["likely"] == TODAY


# --------------------------------------------------------------------------- #
# Years ahead: no 120-day limit
# --------------------------------------------------------------------------- #


def test_finish_years_ahead_is_not_cut_at_the_planners_120_days():
    f = forecast(fs.heavy_coursework())
    assert f.finish["likely"] is not None
    assert (f.finish["likely"] - TODAY).days > 365 > DEFAULT_CONFIG.max_projection_days
    assert f.finish["late"] is not None and f.finish["late"].year >= 2029


def test_absurdly_far_finish_is_reported_as_unknown():
    topics = [tt(f"b{i}", "dsa", 6000) for i in range(30)]
    f = forecast(ForecastInput(TODAY, topics, None, fs.days(date(2026, 12, 13), date(2026, 12, 14), placement=1)))
    assert f.finish["likely"] is None and "beyond_forecast_range" in codes(f)


# --------------------------------------------------------------------------- #
# Gates
# --------------------------------------------------------------------------- #


def S(y: int, s: int, start: date, is_open: bool = False) -> SemesterRecord:
    return SemesterRecord(y, s, start, start + timedelta(days=130), is_open)


@pytest.mark.parametrize(
    ("records", "kind", "expected"),
    [
        ([S(1, 1, date(2026, 8, 1), True)], "internship", date(2028, 7, 2)),
        ([S(1, 2, date(2027, 1, 6), True)], "internship", date(2028, 7, 2)),
        ([S(2, 2, date(2027, 1, 6), True)], "placement", date(2028, 8, 1)),
        ([S(2, 1, date(2026, 8, 1), True)], "placement", date(2028, 8, 1)),
        ([S(3, 1, date(2026, 7, 20)), S(3, 2, date(2027, 1, 6), True)], "internship", date(2026, 6, 20)),
    ],
)
def test_gate_dates(records, kind, expected):
    g = find_gate(TODAY, records, kind)
    assert g is not None and g.day == expected and g.basis == "usual"


def test_next_gate_and_passed_gates():
    assert find_gate(TODAY, []) is None
    g = find_gate(TODAY, [S(4, 2, date(2027, 1, 6), True)])
    assert g is not None and g.kind == "placement" and g.passed
    f = forecast(replace(fs.third_year_3_2(), gate_kind="internship"))
    assert f.gate is not None and f.gate.passed and f.weeks_to_gate is None and f.outlook == "unknown"
    assert "gate_passed" in codes(f)
    f = forecast(replace(fs.mon_wed_fri(), semesters=[]))
    assert f.gate is None and f.outlook == "unknown" and "no_gate" in codes(f)


def test_without_an_open_semester_the_latest_record_projects_the_gate():
    g = find_gate(TODAY, [S(1, 1, date(2025, 8, 1)), S(1, 2, date(2026, 1, 6))], "internship")
    assert g is not None and g.day == date(2027, 7, 2)


# --------------------------------------------------------------------------- #
# Problem results: a clear input, counted, not yet used for dates
# --------------------------------------------------------------------------- #


def test_problem_results_are_counted_but_do_not_move_dates():
    base = fs.slow_2_2()
    results = [
        ProblemResult(TODAY - timedelta(days=1), "dsa", "alone"),
        ProblemResult(TODAY - timedelta(days=1), "dsa", "could_not", topic_id="dsa-8"),
        ProblemResult(TODAY - timedelta(days=2), "os", "with_help"),
    ]
    a, b = forecast(base), forecast(replace(base, problem_results=results))
    assert a.finish == b.finish and a.must_have_minutes_left == b.must_have_minutes_left
    assert b.problem_results == {"alone": 1, "with_help": 1, "could_not": 1}
    dsa = next(x for x in b.areas if x.area == "dsa")
    assert dsa.problem_results == {"alone": 1, "with_help": 0, "could_not": 1}
    assert b.evidence["problem_results"] == 3 and "problem_results_not_used_in_dates" in codes(b)
    with pytest.raises(ForecastValidationError):
        forecast(replace(base, problem_results=[ProblemResult(TODAY, "dsa", "maybe")]))  # type: ignore[arg-type]


def test_invalid_input_is_rejected():
    with pytest.raises(ForecastValidationError):
        forecast(ForecastInput(TODAY, [tt("a", "dsa", prerequisites=("zzz",))], None))
    with pytest.raises(ForecastValidationError):
        forecast(ForecastInput(TODAY, [tt("a", "dsa")], None, [StudyDay(TODAY, -5)]))


# --------------------------------------------------------------------------- #
# The planner is unchanged
# --------------------------------------------------------------------------- #


def test_timed_evidence_is_what_estimate_pace_uses():
    topics = [Topic("a", "x", 100, status="done", focused_minutes=200), Topic("b", "x", 100)]
    assert timed_evidence(topics) == (100.0, 200.0)
    assert estimate_pace(topics) == pytest.approx((120 + 200) / (120 + 100))


def test_planner_projection_limit_is_untouched():
    assert DEFAULT_CONFIG.max_projection_days == 120
    plan = plan_placement(PlannerInput([Topic("a", "x", 60)], TODAY, {w: 60 for w in range(7)}))
    assert plan.status == "on_track"


# --------------------------------------------------------------------------- #
# Reads -> input
# --------------------------------------------------------------------------- #

ME = "11111111-1111-4111-8111-111111111111"
OTHER = "22222222-2222-4222-8222-222222222222"
CAMPUS = "33333333-3333-4333-8333-333333333333"


def uid(n: int) -> str:
    return f"00000000-0000-4000-8000-{n:012d}"


def topic_row(n: int, track: str | None = "dsa", **kw: Any) -> dict[str, Any]:
    row = {"id": uid(n), "scope": "base", "campus_id": None, "user_id": None, "track": track, "name": f"T{n}",
           "est_minutes": 120, "sort_order": n, "counter_total": None, "is_optional": False, "is_active": True,
           "study_topic_prereqs": [], "study_progress": []}
    row.update(kw)
    return row


def session(n: str, day: str, secs: int, topic: str | None, user: str = ME) -> dict[str, Any]:
    return {"id": n, "user_id": user, "duration_seconds": secs, "completed_on": day, "task_id": "t" if topic else None,
            "tasks": {"study_topic_id": topic} if topic else None}


def raw_data() -> RawForecastData:
    return RawForecastData(
        profile={"id": ME, "campus_id": CAMPUS, "student_semesters": [
            {"user_id": ME, "year_of_study": 2, "semester": 1, "starts_on": "2026-08-01", "ends_on": "2026-12-18",
             "closed_at": None},
            {"user_id": OTHER, "year_of_study": 4, "semester": 1, "starts_on": "2026-08-01", "ends_on": "2026-12-18",
             "closed_at": None},
        ]},
        config=[{"user_id": ME, "key": "capacity_hour_mapping",
                 "value": {"minutes_by_weekday": {str(d): 60 for d in range(1, 8)}}}],
        topics=[
            topic_row(1, study_progress=[{"user_id": ME, "status": "done"}, {"user_id": OTHER, "status": "todo"}]),
            topic_row(2, study_topic_prereqs=[{"prereq_id": uid(1)}, {"prereq_id": uid(99)}]),
            topic_row(3, track="os", is_optional=True),
            topic_row(4, scope="college", campus_id="44444444-4444-4444-8444-444444444444"),  # other campus
            topic_row(5, scope="student", user_id=OTHER),  # someone else's
            topic_row(6, track=None),  # not a track topic
            topic_row(7, study_topic_prereqs=[{"prereq_id": uid(8)}]),
            topic_row(8, study_topic_prereqs=[{"prereq_id": uid(7)}]),  # a cycle
        ],
        tasks=[
            {"id": "t1", "user_id": ME, "planned_for": "2026-12-14", "status": "done", "timer_seconds": 3600},
            {"id": "t2", "user_id": ME, "planned_for": "2026-12-15", "status": "missed", "timer_seconds": 1800},
            {"id": "t3", "user_id": ME, "planned_for": "2026-12-15", "status": "dropped", "timer_seconds": 9000},
            {"id": "t4", "user_id": OTHER, "planned_for": "2026-12-15", "status": "done", "timer_seconds": 9000},
            {"id": "t5", "user_id": ME, "planned_for": "2026-12-22", "status": "done", "timer_seconds": 9000},
        ],
        activity=[
            session("a1", "2026-12-14", 3600, uid(1)),  # placement
            session("a2", "2026-12-16", 1200, None),  # other: no task
            session("a3", "2026-12-16", 600, uid(6)),  # other: a topic outside the track
            session("a4", "2026-12-16", 99999, None, user=OTHER),
            session("a5", "2026-12-22", 7200, uid(2)),  # today's week: not in the window, but counts for the topic
        ],
    )


def test_forecast_input_keeps_only_this_students_readable_track_rows():
    inp = forecast_input(raw_data(), ME, TODAY)
    assert {t.topic.id for t in inp.topics} == {uid(1), uid(2), uid(3), uid(7), uid(8)}
    by = {t.topic.id: t for t in inp.topics}
    assert by[uid(1)].topic.status == "done" and by[uid(1)].topic.focused_minutes == 60
    assert by[uid(2)].topic.prerequisites == (uid(1),) and by[uid(2)].topic.focused_minutes == 120
    assert not by[uid(3)].must_have and by[uid(3)].area == "os"
    assert by[uid(7)].topic.prerequisites == () and by[uid(8)].topic.prerequisites == ()  # cycle broken
    assert inp.stated_minutes == {w: 60 for w in range(7)}
    assert [(s.year_of_study, s.semester, s.is_open) for s in inp.semesters] == [(2, 1, True)]
    assert sorted(inp.history, key=lambda h: h.day) == [
        StudyDay(date(2026, 12, 14), 60.0, 0.0, 60.0),
        StudyDay(date(2026, 12, 15), 0.0, 0.0, 30.0),
        StudyDay(date(2026, 12, 16), 0.0, 30.0, 0.0),
    ]
    f = forecast(inp)
    assert f.gate is not None and f.gate.day == date(2027, 7, 2)
    assert f.hours.recorded_weeks == 1 and f.hours.placement == 60 and f.hours.other == 30


def test_placement_seconds_today_counts_only_this_students_track_topics():
    raw = raw_data()
    raw.activity += [
        session("b1", "2026-12-25", 1500, uid(1)),  # placement, today
        session("b2", "2026-12-25", 900, uid(2)),  # placement, today
        session("b3", "2026-12-25", 600, uid(6)),  # not a track topic
        session("b4", "2026-12-25", 700, None),  # no task
        session("b5", "2026-12-25", 800, uid(5)),  # someone else's topic
        session("b6", "2026-12-25", 9000, uid(1), user=OTHER),  # someone else's time
        session("b7", "2026-12-24", 400, uid(1)),  # yesterday
    ]
    assert placement_seconds_on(raw, ME, TODAY) == 2400
    assert placement_seconds_on(raw, ME, date(2026, 12, 24)) == 400
    assert placement_seconds_on(RawForecastData(None, [], [], [], []), ME, TODAY) == 0
    raw.activity.append(session("b8", "2026-12-25", 999999, uid(1)))
    assert placement_seconds_on(raw, ME, TODAY) == 86400  # never more than a day


def test_forecast_input_of_an_empty_student_never_fails():
    f = forecast(forecast_input(RawForecastData(None, [], [], [], []), ME, TODAY))
    assert f.topics_left == 0 and f.gate is None
    assert f.outlook == "unknown" and f.missing_core_areas == CORE_AREAS  # nothing to judge is not "done"


# --------------------------------------------------------------------------- #
# The route
# --------------------------------------------------------------------------- #


@pytest.fixture
def api(monkeypatch):
    import nova.api.main as nova_app
    import nova.api.routers.forecast as route
    import nova.services.clients as clients
    import shared.auth as auth
    from nova.api.deps import get_supabase

    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(clients, "load_dotenv", lambda *a, **k: False)
    auth.rate_limiter.reset()
    fake = MagicMock()
    fake.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=ME))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fake)
    seen: dict[str, Any] = {}

    def load(_db, user_id, today):
        seen["user"], seen["today"] = user_id, today
        return raw_data()

    monkeypatch.setattr(route, "load_forecast_data", load)
    nova_app.app.dependency_overrides[get_supabase] = lambda: object()
    yield TestClient(nova_app.app, raise_server_exceptions=False), seen, monkeypatch, route
    nova_app.app.dependency_overrides.clear()
    auth.rate_limiter.reset()


H = {"Authorization": "Bearer tok"}


def test_route_guards_and_returns_the_forecast(api):
    client, seen, _mp, _route = api
    assert client.get(f"/forecast/{ME}").status_code == 401
    assert client.get(f"/forecast/{OTHER}", headers=H).status_code == 403
    ok = client.get(f"/forecast/{ME}", headers=H)
    assert ok.status_code == 200, ok.text
    body = ok.json()
    assert body["gate"]["basis"] == "usual" and body["gate"]["kind"] == "internship"
    assert set(body["finish"]) == {"early", "likely", "late"}
    assert set(body["hours_per_week"]) == {"placement", "other_study", "stated"}
    assert "if_stated_hours" in body
    assert body["placement_seconds_today"] == 0  # raw_data has no session today
    assert seen["user"] == ME


def test_route_filters_areas_and_gate_kind(api):
    client, _seen, _mp, _route = api
    body = client.get(f"/forecast/{ME}?areas=Operating Systems&kind=placement", headers=H).json()
    assert body["areas_judged"] == ["os"] and body["gate"]["kind"] == "placement"
    assert body["missing_core_areas"] == ["os"]  # its only topic is optional
    full = client.get(f"/forecast/{ME}", headers=H).json()
    assert full["missing_core_areas"] == ["os", "dbms", "cn", "oop", "aptitude"]  # must-have rows: dsa only
    assert client.get(f"/forecast/{ME}?areas=astrology", headers=H).status_code == 422
    assert client.get(f"/forecast/{ME}?areas=,", headers=H).status_code == 422
    assert client.get(f"/forecast/{ME}?kind=promotion", headers=H).status_code == 422


def test_route_hides_errors(api):
    client, _seen, monkeypatch, route = api

    def boom(*_a, **_k):
        raise RuntimeError("secret detail")

    monkeypatch.setattr(route, "load_forecast_data", boom)
    resp = client.get(f"/forecast/{ME}", headers=H)
    assert resp.status_code == 500 and "secret" not in resp.text


def test_reads_make_no_writes():
    import inspect

    import nova.services.placement_forecast_service as svc

    src = inspect.getsource(svc)
    for word in (".insert(", ".update(", ".upsert(", ".delete(", ".rpc("):
        assert word not in src


# --------------------------------------------------------------------------- #
# Core areas: no "safe" or "done" while a core area has no topics
# --------------------------------------------------------------------------- #


def only_os(finished: bool = False) -> ForecastInput:
    """Mon/Wed/Fri student (6 h a week of placement work) whose track has OS topics only."""
    topics = [t for t in fs.track() if t.area == "os"]
    topics = fs.done(topics, "os", 8 if finished else 3, 1.0)
    return replace(fs.mon_wed_fri(), topics=topics)


def test_only_os_exists_is_not_safe():
    f = forecast(only_os())
    assert f.missing_core_areas == ("dsa", "dbms", "cn", "oop", "aptitude")
    assert f.finish["late"] is not None and f.finish["late"] < f.gate.day  # would be "safe" on its own
    assert f.outlook == "likely"
    assert {"code": "outlook_capped", "to": "likely", "because": ["missing_core_areas"]} in f.notes
    assert "missing_core_areas" in codes(f)
    assert set(f.areas_judged) == set(CORE_AREAS)


def test_only_os_exists_and_finished_is_not_done():
    f = forecast(only_os(finished=True))
    assert f.must_have_minutes_left == 0
    assert f.outlook == "likely"
    assert f.to_dict()["missing_core_areas"] == ["dsa", "dbms", "cn", "oop", "aptitude"]


def test_all_core_areas_exist_can_be_safe():
    f = forecast(fs.mon_wed_fri())
    assert f.missing_core_areas == () and "missing_core_areas" not in codes(f)
    assert f.outlook == "safe"
    assert set(CORE_AREAS) <= set(f.areas_judged) and "system_design" in f.areas_judged


def test_areas_dsa_only_judges_only_dsa():
    base = fs.mon_wed_fri()
    f = forecast(replace(base, areas=["dsa"]))
    assert f.areas_judged == ("dsa",) and f.missing_core_areas == ()
    dsa_left = next(a.must_have_minutes_left for a in forecast(base).areas if a.area == "dsa")
    assert f.must_have_minutes_left == dsa_left
    assert f.outlook == "safe"
    # the only-OS student, asked about DSA: DSA has no topics, so nothing is "done"
    g = forecast(replace(only_os(finished=True), areas=["dsa"]))
    assert g.missing_core_areas == ("dsa",) and g.must_have_minutes_left == 0 and g.outlook == "likely"


# --------------------------------------------------------------------------- #
# CGPA at the internship gate (rule 11)
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize("cgpa, status, outlook", [
    (7.0, "meets", "safe"), (9.1, "meets", "safe"), (6.99, "below", "at_risk"), (0.0, "below", "at_risk"),
    (None, "not_known", "likely"),
])
def test_cgpa_limits_a_safe_internship_verdict(cgpa, status, outlook):
    base = forecast(fs.mon_wed_fri())
    f = forecast(replace(fs.mon_wed_fri(), cgpa=cgpa))
    assert f.cgpa is not None and f.cgpa.status == status and f.outlook == outlook
    assert f.cgpa.limits_verdict == (status != "meets")
    assert f.finish == base.finish  # a CGPA never moves a date
    assert ({"code": "outlook_capped", "to": outlook, "because": [f"cgpa_{status}"]} in f.notes) == (status != "meets")
    out = f.to_dict()["cgpa"]
    assert (out["cutoff"], out["basis"], out["checked_on"]) == (7.0, "student_reported", "2026-12-25")
    assert out["current"] == cgpa


def test_below_7_is_never_safe_or_likely_for_any_student():
    for make in fs.STUDENTS.values():
        f = forecast(replace(make(), cgpa=6.5, level_checked=True, gate_kind="internship"))
        assert f.outlook not in ("safe", "likely") and f.cgpa is not None and f.cgpa.status == "below"
        assert f.provisional is None or f.provisional.outlook in ("at_risk", "behind")


def test_cgpa_leaves_behind_done_and_unknown_as_they_are():
    behind = forecast(replace(fs.heavy_coursework(), cgpa=6.0))
    assert behind.outlook == "behind" and not behind.cgpa.limits_verdict
    unknown = forecast(replace(fs.no_history(), cgpa=6.0))
    assert unknown.outlook == "unknown" and unknown.cgpa.status == "below"  # still said
    topics = fs.track()
    for area, (n, _est) in fs.CURRICULUM.items():
        topics = fs.done(topics, area, n, 1.0)
    done = forecast(replace(fs.mon_wed_fri(), topics=topics, cgpa=6.0))
    assert done.outlook == "done" and done.cgpa.status == "below" and not done.cgpa.limits_verdict


def test_missing_areas_and_a_low_cgpa_together_are_at_risk():
    assert forecast(replace(only_os(finished=True), cgpa=6.0)).outlook == "at_risk"
    assert forecast(replace(only_os(), cgpa=6.0)).outlook == "at_risk"


def test_no_cgpa_check_for_placements_or_without_a_gate():
    f = forecast(replace(fs.third_year_3_2(), cgpa=5.0))
    assert f.gate.kind == "placement" and f.cgpa is None and f.outlook == "safe"
    assert forecast(replace(fs.mon_wed_fri(), cgpa=5.0, gate_kind="placement")).cgpa is None
    assert forecast(replace(fs.mon_wed_fri(), cgpa=5.0, semesters=())).cgpa is None
    assert f.to_dict()["cgpa"] is None


@pytest.mark.parametrize("row, expected", [
    ({"user_id": ME, "current_cgpa": 6.99, "credits_completed": 40}, 6.99),
    ([{"user_id": ME, "current_cgpa": "7.00", "credits_completed": 40}], 7.0),
    ({"user_id": OTHER, "current_cgpa": 9.5, "credits_completed": 40}, None),
    ({"user_id": ME, "current_cgpa": None, "credits_completed": 0}, None),
    ({"user_id": ME, "current_cgpa": 8.0, "credits_completed": 0}, None),
    ({"user_id": ME, "current_cgpa": "NaN", "credits_completed": 40}, None),
    ({"user_id": ME, "current_cgpa": 11, "credits_completed": 40}, None),
    (None, None),
    ([], None),
])
def test_cgpa_is_read_from_this_students_row_only(row, expected):
    raw = raw_data()
    raw.profile["student_cgpa"] = row
    assert forecast_input(raw, ME, TODAY).cgpa == expected


# --------------------------------------------------------------------------- #
# The provisional verdict from planned hours (rule 12)
# --------------------------------------------------------------------------- #


def planner(hours: float, **kw: Any) -> ForecastInput:
    """The 2-1 student with nothing recorded, a level-check result and ``hours`` a week set aside."""
    return replace(fs.no_history(), stated_minutes={0: round(hours * 60)}, **{"level_checked": True, "cgpa": 8.0, **kw})


def need() -> tuple[float, float]:
    f = forecast(fs.no_history())
    return f.hours_per_week_needed, f.hours_per_week_needed_cautious


def test_provisional_compares_hours_needed_with_hours_set_aside():
    needed, cautious = need()
    assert cautious < 18  # so the rows below fit in one day
    for hours, outlook in ((cautious + 0.1, "likely"), (22, "likely"), ((needed + cautious) / 2, "at_risk"),
                           (needed + 0.1, "at_risk"), (needed - 0.1, "behind"), (0.5, "behind")):
        f = forecast(planner(hours))
        assert f.provisional is not None and f.provisional.outlook == outlook, hours
        assert f.provisional.because == ()
        # never a finish date or an outlook from planned hours
        assert f.outlook == "unknown" and f.if_stated is None
        assert set(f.finish.values()) == {None} and f.finish_weeks.likely is None
    out = forecast(planner(2)).to_dict()["provisional"]
    assert out == {"outlook": "behind", "basis": "planned_hours", "hours_per_week_needed": round(needed, 1),
                   "hours_per_week_needed_cautious": round(cautious, 1), "hours_per_week_planned": 2.0, "because": []}


def test_provisional_needs_every_condition():
    assert forecast(planner(20)).provisional is not None
    assert forecast(planner(20, level_checked=False)).provisional is None
    assert forecast(replace(planner(20), stated_minutes=None)).provisional is None
    assert forecast(replace(planner(20), stated_minutes={0: 0})).provisional is None
    assert forecast(planner(20, semesters=())).provisional is None
    assert forecast(planner(20, areas=["dsa"], topics=fs.done(fs.track(), "dsa", 20, 1.0))).provisional is None
    passed = [S(4, 1, date(2026, 8, 1), True)]
    assert forecast(planner(20, semesters=passed)).provisional is None
    studied = fs.days(fs.WINDOW_START, TODAY, placement=10)
    f = forecast(planner(20, history=studied))
    assert f.provisional is None and f.outlook != "unknown"


def test_year_1_needs_no_level_check_result():
    def student(year: int, sem: int, start: date) -> ForecastInput:
        return planner(20, level_checked=False, semesters=[S(year, sem, start, True)])

    assert forecast(student(1, 1, date(2026, 8, 1))).provisional is not None
    assert forecast(student(1, 2, date(2026, 12, 20))).provisional is not None
    assert forecast(student(2, 1, date(2026, 8, 1))).provisional is None
    # no open semester: the latest record says the year
    done_1_1 = [replace(s, is_open=False) for s in student(1, 1, date(2026, 8, 1)).semesters]
    assert forecast(planner(20, level_checked=False, semesters=done_1_1)).provisional is not None


@pytest.mark.parametrize("history", [
    fs.days(fs.WINDOW_START, TODAY, placement=0, other=120),  # studied, but only coursework
    fs.days(fs.WINDOW_START, TODAY, placement=0, planned=60),  # planned and not done
])
def test_recorded_weeks_without_placement_time_are_at_best_at_risk(history):
    f = forecast(planner(22, history=history))
    assert f.provisional.outlook == "at_risk" and f.provisional.because == ("no_placement_time",)
    assert forecast(planner(0.5, history=history)).provisional.outlook == "behind"


def test_provisional_follows_the_cgpa_rule():
    low = forecast(planner(22, cgpa=6.9))
    assert low.provisional.outlook == "at_risk" and low.provisional.because == ("cgpa_below",)
    assert low.cgpa.limits_verdict
    unknown = forecast(planner(22, cgpa=None))
    assert unknown.provisional.outlook == "likely" and unknown.cgpa.status == "not_known"
    both = forecast(planner(22, cgpa=6.9, history=fs.days(fs.WINDOW_START, TODAY, placement=0, other=120)))
    assert both.provisional.because == ("no_placement_time", "cgpa_below")


def test_areas_counted_are_the_judged_areas_with_must_have_topics():
    assert forecast(only_os()).areas_counted == ("os",)
    f = forecast(fs.mon_wed_fri())
    assert set(f.areas_counted) == set(CORE_AREAS)  # optional-only system design is not counted
    assert not set(f.areas_counted) & set(f.missing_core_areas)


def test_route_returns_the_cgpa_check_and_the_provisional_verdict(api):
    client, _seen, monkeypatch, route = api

    def load(_db, _user, _today):
        raw = raw_data()
        raw.activity = []
        raw.profile["student_cgpa"] = {"user_id": ME, "current_cgpa": 6.5, "credits_completed": 40}
        raw.profile["student_problem_results"] = [
            {"user_id": ME, "level_check_problem_id": uid(900), "study_resource_id": None, "outcome": "alone",
             "recorded_on": "2026-12-20", "created_at": "2026-12-20T10:00:00+00:00"}]
        return raw

    monkeypatch.setattr(route, "load_forecast_data", load)
    body = client.get(f"/forecast/{ME}", headers=H).json()
    assert body["cgpa"]["status"] == "below" and body["cgpa"]["current"] == 6.5
    assert body["provisional"]["basis"] == "planned_hours" and body["provisional"]["hours_per_week_planned"] == 7
    assert body["outlook"] == "unknown" and set(body["finish"].values()) == {None}
    assert body["areas_counted"] == ["dsa"]
    placements = client.get(f"/forecast/{ME}?kind=placement", headers=H).json()
    assert placements["cgpa"] is None


# --------------------------------------------------------------------------- #
# The next topic
# --------------------------------------------------------------------------- #


def track_row(track: str, paused: bool = False, user: str = ME) -> dict[str, Any]:
    return {"user_id": user, "track": track, "started_on": "2026-12-01",
            "paused_at": "2026-12-10T00:00:00Z" if paused else None}


def nt_raw(topics: list[dict[str, Any]], tracks: list[dict[str, Any]] | None = None) -> RawForecastData:
    profile = {"id": ME, "campus_id": CAMPUS, "student_semesters": [], "student_tracks": tracks or []}
    return RawForecastData(profile, [], topics, [], [])


def nt(raw: RawForecastData) -> dict[str, Any] | None:
    return next_topic(raw, forecast_input(raw, ME, TODAY), ME)


def done_progress(status: str = "done") -> list[dict[str, Any]]:
    return [{"user_id": ME, "status": status}]


def test_no_track_names_the_first_ready_dsa_topic_and_offers_to_start_it():
    raw = nt_raw([
        topic_row(1, study_progress=done_progress()),  # done: skipped over
        topic_row(2, study_progress=done_progress("skipped")),  # skipped: never named
        topic_row(3, study_topic_prereqs=[{"prereq_id": uid(4)}]),  # its prerequisite is not done
        topic_row(4, sort_order=5, study_topic_prereqs=[{"prereq_id": uid(1)}, {"prereq_id": uid(2)}]),
        topic_row(5, track="os", sort_order=0),  # OS is not started
    ])
    assert nt(raw) == {"id": uid(4), "name": "T4", "track": "dsa", "track_name": "Data Structures and Algorithms",
                       "track_state": "not_started", "est_minutes": 120, "source": "first_track"}


def test_active_tracks_are_used_in_track_order_and_paused_ones_are_not():
    topics = [topic_row(1), topic_row(2, track="os"), topic_row(3, track="dbms"), topic_row(4, track="programming")]
    raw = nt_raw(topics, [track_row("dbms"), track_row("os"), track_row("programming", paused=True)])
    got = nt(raw)
    assert got is not None and got["id"] == uid(2) and got["track_state"] == "active"  # os comes before dbms
    # someone else's track rows count for nothing
    assert nt(nt_raw(topics, [track_row("os", user=OTHER)]))["track"] == "dsa"  # type: ignore[index]


def test_only_paused_tracks_fall_back_to_dsa_and_say_whether_dsa_was_started():
    topics = [topic_row(1), topic_row(2, track="os")]
    got = nt(nt_raw(topics, [track_row("os", paused=True)]))
    assert got is not None and got["track"] == "dsa" and got["track_state"] == "not_started"
    got = nt(nt_raw(topics, [track_row("dsa", paused=True)]))
    assert got is not None and got["track"] == "dsa" and got["track_state"] == "paused"


def test_in_progress_counts_as_unfinished_but_not_as_a_met_prerequisite():
    raw = nt_raw([
        topic_row(1, study_progress=done_progress("in_progress")),
        topic_row(2, sort_order=0, study_topic_prereqs=[{"prereq_id": uid(1)}]),
    ])
    assert nt(raw)["id"] == uid(1)  # type: ignore[index]


def test_optional_college_own_and_unnamed_topics_are_never_named():
    raw = nt_raw([
        topic_row(1, is_optional=True),
        topic_row(2, scope="college", campus_id=CAMPUS),
        topic_row(3, scope="student", user_id=ME),
        topic_row(4, name="  "),
        topic_row(5),
    ])
    assert nt(raw)["id"] == uid(5)  # type: ignore[index]


def test_nothing_left_or_nothing_ready_is_none():
    assert nt(nt_raw([topic_row(1, study_progress=done_progress())])) is None  # no other core track has topics
    assert nt(nt_raw([])) is None
    assert nt(RawForecastData(None, [], [], [], [])) is None


def test_a_prerequisite_in_a_track_not_started_or_paused_counts_as_met():
    topics = [topic_row(1, track="os"), topic_row(2, study_topic_prereqs=[{"prereq_id": uid(1)}])]
    assert nt(nt_raw(topics))["id"] == uid(2)  # type: ignore[index]
    assert nt(nt_raw(topics, [track_row("dsa"), track_row("os", paused=True)]))["id"] == uid(2)  # type: ignore[index]
    # both active: OS's own topic comes first in track order, and it is the one waited on
    assert nt(nt_raw(topics, [track_row("dsa"), track_row("os")]))["id"] == uid(1)  # type: ignore[index]


def test_an_optional_prerequisite_waited_on_is_named_rather_than_nothing():
    raw = nt_raw([
        topic_row(1, is_optional=True, sort_order=50),
        topic_row(2, sort_order=1, study_topic_prereqs=[{"prereq_id": uid(1)}]),
    ])
    assert nt(raw)["id"] == uid(1)  # type: ignore[index]


def test_a_prerequisite_the_app_cannot_open_does_not_block():
    raw = nt_raw([
        topic_row(1, scope="college", campus_id=CAMPUS, sort_order=0),
        topic_row(2, study_topic_prereqs=[{"prereq_id": uid(1)}]),
    ])
    assert nt(raw)["id"] == uid(2)  # type: ignore[index]


def test_route_returns_the_next_topic(api):
    client, _seen, _mp, _route = api
    body = client.get(f"/forecast/{ME}", headers=H).json()
    # raw_data: T1 done, T2 needs T1 (done), T7/T8 a broken cycle; no track started
    assert body["next_topic"] == {"id": uid(2), "name": "T2", "track": "dsa",
                                  "track_name": "Data Structures and Algorithms",
                                  "track_state": "not_started", "est_minutes": 120,
                                  "source": "first_track"}
    narrowed = client.get(f"/forecast/{ME}?areas=os", headers=H).json()
    assert narrowed["next_topic"] == body["next_topic"]  # areas narrow the forecast, not the next topic
