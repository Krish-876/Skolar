"""The weekly planner with the level check and the coding language (study_planner_service.level_check_state).

Students with no saved language and no level-check result get exactly the plan they got before.
No network, no keys."""

from __future__ import annotations

from datetime import timedelta

import pytest

from nova.services.level_check_service import needs_catalog, student_from_profile
from nova.services.study_planner_service import choose_topics
from tests.level_check_data import ID, KEY, catalog, part_problem_ids
from tests.os_curriculum import planner_rows as os_rows
from tests.programming_dsa_curriculum import planner_rows
from tests.test_programming_dsa_planner import OWN, STUDENTS, _planned, _track
from tests.test_study_planner_service import ME, TODAY, all_tasks, build, profile, raw

CAT = catalog()


def results(part: str, *outcomes: str, day: str = "2027-01-01") -> list[dict]:
    ids = part_problem_ids(part)
    outcomes = outcomes or ("alone",) * len(ids)
    return [{"user_id": ME, "level_check_problem_id": i, "study_resource_id": None, "outcome": o,
             "recorded_on": day, "created_at": f"{day}T10:0{n}:00+00:00"}
            for n, (i, o) in enumerate(zip(ids, outcomes))]


def plan_raw(topics, tracks, *, knowledge=(), language=None, rows=(), with_catalog=True):
    prof = profile(tracks=tracks)
    prof["student_coding_language"] = {"user_id": ME, "language": language} if language else None
    prof["student_problem_results"] = list(rows)
    r = raw(topics, prof=prof)
    r.knowledge = list(knowledge)
    r.knowledge_loaded = True
    # As load_plan_data: the catalog is read only for a student with a language or a result.
    if with_catalog and needs_catalog(*student_from_profile(prof, ME)):
        r.level_check_catalog = CAT
    return r


def chosen(r):
    return {t.id: t for t in choose_topics(r, ME, TODAY).topics}


BOTH = [_track("programming"), _track("dsa")]


# --------------------------------------------------------------------------- existing students


@pytest.mark.parametrize("who", [*STUDENTS, "programming started", "both started"])
@pytest.mark.parametrize("language", [None, "cpp"])
def test_students_without_a_result_or_another_language_get_the_same_plan(who, language):
    tracks, knowledge = STUDENTS.get(who, ([], []))
    if who == "programming started":
        tracks = [_track("programming")]
    elif who == "both started":
        tracks = BOTH
    topics = [*OWN, *os_rows(), *planner_rows()]
    before = build(plan_raw(topics, tracks, knowledge=knowledge, with_catalog=False))
    after = build(plan_raw(topics, tracks, knowledge=knowledge, language=language))
    assert after.as_response() == before.as_response()
    assert after.payload == before.payload
    assert after.levels_used == before.levels_used
    assert "level_check" not in after.as_response()


# --------------------------------------------------------------------------- language


@pytest.mark.parametrize("language", ["java", "python", "other"])
def test_another_language_never_plans_the_cpp_only_topic_and_drops_cpp_problems(language):
    r = plan_raw(planner_rows(), [_track("programming")], language=language)
    topics = chosen(r)
    assert ID["P11"] not in topics
    assert (topics[ID["P2"]].est_minutes, topics[ID["P2"]].counter_total) == (65, 1)
    assert (topics[ID["P1"]].est_minutes, topics[ID["P1"]].counter_total) == (45, None)
    week = build(r)
    assert ID["P11"] not in _planned(week)
    assert week.as_response()["level_check"]["not_for_language_left_out"] == [ID["P11"]]


def test_a_cpp_student_keeps_p11_and_every_problem():
    rows = results("dsa_basics", "could_not", "could_not", "could_not")  # active, but nothing known
    topics = chosen(plan_raw(planner_rows(), [_track("programming")], language="cpp", rows=rows))
    assert ID["P11"] in topics and topics[ID["P2"]].counter_total == 3


# --------------------------------------------------------------------------- level check


def test_known_topics_are_not_planned_and_likely_ones_are_one_confirming_problem():
    r = plan_raw(planner_rows(), BOTH, rows=results("programming"))
    topics = chosen(r)
    assert ID["P8"] not in topics and ID["P9"] not in topics  # known
    p3 = topics[ID["P3"]]
    assert p3.name == "Confirm Arithmetic, number types and overflow: 1A Theatre Square"
    assert (p3.est_minutes, p3.counter_total, p3.counter_done) == (30, 1, 0)
    p12 = topics[ID["P12"]]  # no linked problem: learnt normally
    assert p12.name == "Finding your own bugs" and p12.est_minutes == 60
    week = build(r)
    report = week.as_response()["level_check"]
    assert set(report["known_left_out"]) == {ID["P8"], ID["P9"]}
    assert {c["id"] for c in report["confirming"]} >= {ID["P1"], ID["P3"], ID["P13"]}
    titles = [t["title"] for t in all_tasks(week) if not t["fixed"]]
    assert titles and titles[0].startswith("Confirm ")


def test_topics_after_a_likely_known_one_do_not_wait_for_it():
    topics = chosen(plan_raw(planner_rows(), BOTH, rows=results("programming")))
    d1 = topics[ID["D1"]]  # needs P7 (likely known) and P8 (known)
    assert ID["P7"] not in d1.prereqs and ID["P8"] not in d1.prereqs


def test_passing_dsa_hard_leaves_its_topics_out_and_frees_the_timed_ones():
    r = plan_raw(planner_rows(), BOTH, rows=results("dsa_hard"))
    choice = choose_topics(r, ME, TODAY)
    ids = {t.id for t in choice.topics}
    assert ID["D26"] not in ids and ID["D27"] not in ids
    assert ID["D28"] in ids and ID["D29"] in ids  # never likely known, and not held: foundations are likely known
    assert not choice.held_topics


def test_a_failed_part_plans_its_failed_topic_in_full():
    topics = chosen(plan_raw(planner_rows(), BOTH, rows=results("programming", "alone", "could_not", "alone")))
    assert topics[ID["P9"]].name == "Strings" and topics[ID["P9"]].est_minutes == 145
    assert ID["P8"] not in topics


# --------------------------------------------------------------------------- stated level


def test_without_results_a_comfortable_dsa_level_still_unlocks_interview_topics():
    r = plan_raw(planner_rows(), [_track("dsa")], knowledge=[{"user_id": ME, "track": "dsa", "level": "comfortable"}], language="cpp")
    choice = choose_topics(r, ME, TODAY)
    assert ID["D26"] in {t.id for t in choice.topics}


def test_with_results_the_level_check_wins_over_the_stated_level():
    knowledge = [{"user_id": ME, "track": "dsa", "level": "comfortable"}]
    r = plan_raw(planner_rows(), [_track("dsa")], knowledge=knowledge, rows=results("programming"))
    choice = choose_topics(r, ME, TODAY)
    assert ID["D26"] in choice.held_topics  # "comfortable" no longer unlocks it
    gap = next(g for g in choice.knowledge_gaps if g["track"] == "dsa")
    assert gap["level"] == "level_check"
    week = build(r)
    assert week.levels_used == {"dsa": "comfortable"}  # the save still checks the stored level
    assert week.as_response()["level_check"]["stated_level_not_used"] == ["dsa", "programming"]


def test_a_likely_known_foundation_counts_as_met_for_interview_topics():
    r = plan_raw(planner_rows(), [_track("dsa")], rows=results("dsa_patterns"))
    choice = choose_topics(r, ME, TODAY)
    # D26 needs patterns topics: D15, D22, D23 known; the rest likely known -> met, so not held.
    assert ID["D26"] not in choice.held_topics
    assert {KEY[t.id] for t in choice.topics if t.name.startswith("Confirm ")} >= {"D2", "D14"}


def test_results_are_counted_by_their_first_day_for_confirming_problems():
    rows = results("dsa_basics")
    fizz = next(p.id for p in CAT.practice[ID["D2"]] if p.title == "Best Time to Buy and Sell Stock")
    rows.append({"user_id": ME, "level_check_problem_id": None, "study_resource_id": fizz, "outcome": "alone",
                 "recorded_on": (TODAY - timedelta(days=1)).isoformat(), "created_at": "2026-12-21T10:00:00+00:00"})
    topics = chosen(plan_raw(planner_rows(), BOTH, rows=rows))
    assert ID["D2"] not in topics  # confirmed: known
