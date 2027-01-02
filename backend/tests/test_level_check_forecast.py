"""The forecast with the level check and the coding language (placement_forecast_service.forecast_input).

Students with no saved language and no result get exactly the forecast they got before. Problem
results are counted but never move a date. No network, no keys."""

from __future__ import annotations

from dataclasses import replace
from datetime import date

import pytest

from nova.services.placement_forecast import forecast, required_topics
from nova.services.placement_forecast_service import RawForecastData, forecast_input
from tests.level_check_data import ID, catalog, part_problem_ids
from tests.programming_dsa_curriculum import seed_prereqs, seed_topics

ME = "11111111-1111-4111-8111-111111111111"
TODAY = date(2027, 1, 6)  # a Wednesday
CAT = catalog()


def topic_rows() -> list[dict]:
    links: dict[str, list[str]] = {}
    for tid, pid in seed_prereqs():
        links.setdefault(tid, []).append(pid)
    return [
        {"id": tid, "scope": "base", "campus_id": None, "user_id": None, "track": track, "name": name,
         "est_minutes": est, "sort_order": sort, "counter_total": counter, "is_optional": optional, "is_active": True,
         "study_topic_prereqs": [{"prereq_id": p} for p in links.get(tid, [])], "study_progress": []}
        for tid, track, name, _stage, est, sort, optional, counter, *_ in seed_topics()
    ]


def results(part: str, *outcomes: str) -> list[dict]:
    ids = part_problem_ids(part)
    outcomes = outcomes or ("alone",) * len(ids)
    return [{"user_id": ME, "level_check_problem_id": i, "study_resource_id": None, "outcome": o,
             "recorded_on": "2027-01-04", "created_at": f"2027-01-04T10:0{n}:00+00:00"}
            for n, (i, o) in enumerate(zip(ids, outcomes))]


def raw(language=None, rows=(), with_catalog=True) -> RawForecastData:
    profile = {
        "id": ME, "campus_id": None,
        "student_semesters": [{"user_id": ME, "year_of_study": 2, "semester": 2, "starts_on": "2027-01-04",
                               "ends_on": "2027-05-10", "closed_at": None}],
        "student_coding_language": {"user_id": ME, "language": language} if language else None,
        "student_problem_results": list(rows),
    }
    first = ID["P1"]
    activity = [  # three recorded weeks of placement study, so the forecast gives dates
        {"id": f"a{n}", "user_id": ME, "duration_seconds": 3 * 3600, "completed_on": day, "task_id": "t",
         "tasks": {"study_topic_id": first}}
        for n, day in enumerate(["2026-12-14", "2026-12-21", "2026-12-28"])
    ]
    config = [{"user_id": ME, "key": "capacity_hour_mapping", "value": {"minutes_by_weekday": {str(d): 60 for d in range(1, 8)}}}]
    needed = language is not None or bool(rows)
    return RawForecastData(profile, config, topic_rows(), [], activity, CAT if with_catalog and needed else None)


@pytest.mark.parametrize("language", [None, "cpp"])
def test_without_a_result_or_another_language_the_forecast_is_the_same(language):
    before = forecast(forecast_input(raw(with_catalog=False), ME, TODAY)).to_dict()
    after = forecast(forecast_input(raw(language), ME, TODAY)).to_dict()
    assert after == before


def test_known_topics_are_left_out_and_likely_ones_count_as_one_problem():
    inp = forecast_input(raw(rows=results("programming")), ME, TODAY)
    by = {t.topic.id: t for t in inp.topics}
    assert by[ID["P8"]].standing == "known" and by[ID["P9"]].standing == "known"
    p3 = by[ID["P3"]]
    assert p3.standing == "likely_known" and p3.confirm_problem == "1A Theatre Square"
    assert (p3.topic.est_minutes, p3.topic.counter_total, p3.topic.counter_done) == (30, 1, 0)
    required = {t.topic.id for t in required_topics(inp)}
    assert ID["P8"] not in required and ID["P9"] not in required and ID["P3"] in required
    f = forecast(inp)
    assert {"code": "level_check_left_out", "topics": 2} in f.notes
    plain = forecast(forecast_input(raw(), ME, TODAY))
    assert f.must_have_minutes_left < plain.must_have_minutes_left


@pytest.mark.parametrize("language", ["java", "python", "other"])
def test_another_language_leaves_out_p11_and_the_cpp_problems(language):
    inp = forecast_input(raw(language), ME, TODAY)
    by = {t.topic.id: t for t in inp.topics}
    assert by[ID["P11"]].standing == "not_for_language"
    assert (by[ID["P2"]].topic.est_minutes, by[ID["P2"]].topic.counter_total) == (65, 1)
    assert ID["P11"] not in {t.topic.id for t in required_topics(inp)}


def test_only_a_level_check_result_counts_as_level_checked():
    linked = next(p.id for p in CAT.practice[ID["D1"]])
    practice = [{"user_id": ME, "level_check_problem_id": None, "study_resource_id": linked, "outcome": "alone",
                 "recorded_on": "2027-01-05", "created_at": "2027-01-05T10:00:00+00:00"}]
    assert not forecast_input(raw(), ME, TODAY).level_checked
    assert not forecast_input(raw(rows=practice), ME, TODAY).level_checked
    assert forecast_input(raw(rows=results("programming", "could_not")), ME, TODAY).level_checked


def test_problem_results_are_counted_but_never_move_a_date():
    fizz = next(p.id for p in CAT.practice[ID["D1"]] if p.title == "Running Sum of 1d Array")
    rows = results("dsa_basics", "alone", "could_not", "with_help") + [
        {"user_id": ME, "level_check_problem_id": None, "study_resource_id": fizz, "outcome": "with_help",
         "recorded_on": "2027-01-05", "created_at": "2027-01-05T10:00:00+00:00"},
    ]
    inp = forecast_input(raw(rows=rows), ME, TODAY)
    assert sorted((p.area, p.outcome) for p in inp.problem_results) == [
        ("dsa", "alone"), ("dsa", "could_not"), ("dsa", "with_help"), ("dsa", "with_help")]
    with_results = forecast(inp)
    without = forecast(replace(inp, problem_results=()))
    assert with_results.finish == without.finish and with_results.outlook == without.outlook
    assert with_results.must_have_minutes_left == without.must_have_minutes_left
    assert with_results.problem_results == {"alone": 1, "with_help": 2, "could_not": 1}
