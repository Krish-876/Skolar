"""The level-check rules (nova/services/level_check.py) on the real curriculum, read from the
migrations. Each test names the rule of docs/curriculum/programming-and-dsa.md it checks."""

from __future__ import annotations

from datetime import date

import pytest

from nova.services.level_check import (
    KNOWN,
    LIKELY,
    NOT_FOR_LANGUAGE,
    Result,
    evaluate,
    hardest,
    move_on_check,
    parse_results,
    topic_view,
)
from tests.level_check_data import ID, KEY, catalog, part_problem_ids, problem_id
from tests.programming_dsa_curriculum import table_rows

CAT = catalog()
DAY = date(2027, 1, 4)
DAY2 = date(2027, 1, 5)
_n = 0


def res(problem: str, outcome: str = "alone", day: date = DAY) -> Result:
    """A level-check result; each one is newer than the one before."""
    global _n
    _n += 1
    return Result(outcome, day, f"2027-01-04T10:{_n // 60:02d}:{_n % 60:02d}+00:00", level_check_problem_id=problem)


def linked(resource: str, outcome: str = "alone", day: date = DAY) -> Result:
    global _n
    _n += 1
    return Result(outcome, day, f"2027-01-04T11:{_n // 60:02d}:{_n % 60:02d}+00:00", resource_id=resource)


def part(name: str, *outcomes: str) -> list[Result]:
    ids = part_problem_ids(name)
    outcomes = outcomes or ("alone",) * len(ids)
    return [res(i, o) for i, o in zip(ids, outcomes)]


def keys(state, kind: str) -> set[str]:
    return {KEY[t] for t in state.ids(kind)}


def practice_id(key: str, title: str) -> str:
    return next(p.id for p in CAT.practice[ID[key]] if p.title == title)


PROGRAMMING_LIKELY = {"P1", "P2", "P3", "P4", "P5", "P6", "P7", "P10", "P11", "P13"}  # P12: no linked problem


# --------------------------------------------------------------------------- nothing saved


@pytest.mark.parametrize("language", [None, "cpp"])
def test_no_result_and_no_language_or_cpp_changes_nothing(language):
    state = evaluate(CAT, language, [])
    assert not state.standings and not state.active and not state.has_results
    assert state.next_part is None and not state.ended


@pytest.mark.parametrize("language", ["java", "python", "other"])
def test_another_language_skips_the_cpp_only_topic_and_cpp_problems(language):
    state = evaluate(CAT, language, [])
    assert state.active and keys(state, NOT_FOR_LANGUAGE) == {"P11"}
    p2, p1, p3 = CAT.topics[ID["P2"]], CAT.topics[ID["P1"]], CAT.topics[ID["P3"]]
    assert topic_view(p2, CAT.practice[p2.id], language) == (85 - 20, 1)  # two guided C++ steps left out
    assert topic_view(p1, CAT.practice[p1.id], language) == (45, None)  # its only problem is C++
    assert topic_view(p3, CAT.practice[p3.id], language) == (100, 3)  # nothing C++-only
    assert move_on_check(p2, language) == "50A accepted."
    assert move_on_check(p3, language) == p3.move_on_check


def test_cpp_and_no_language_see_every_problem_and_the_usual_check():
    p2 = CAT.topics[ID["P2"]]
    for language in (None, "cpp"):
        assert topic_view(p2, CAT.practice[p2.id], language) == (85, 3)
        assert move_on_check(p2, language) == "All three accepted."


def test_an_unknown_language_counts_as_never_asked():
    assert evaluate(CAT, "rust", []).language is None


# --------------------------------------------------------------------------- passing a part


def test_passing_programming_makes_tested_topics_known_and_the_rest_likely():
    state = evaluate(CAT, None, part("programming"))
    assert keys(state, KNOWN) == {"P8", "P9"}
    assert keys(state, LIKELY) == PROGRAMMING_LIKELY
    assert [KEY[t] for t in state.unconfirmable] == ["P12"]  # no linked problem: learnt normally
    assert state.next_part == "dsa_basics" and not state.ended
    assert not keys(state, KNOWN) & {"PX1", "PX2"}  # extras stay optional


def test_a_likely_known_topic_is_confirmed_by_its_hardest_usable_problem():
    state = evaluate(CAT, None, part("programming"))
    confirm = {KEY[t]: s.confirm.title for t, s in state.standings.items() if s.kind == LIKELY}
    assert confirm["P3"] == "1A Theatre Square"  # CF 900-1000 beats the two CF 800s
    assert confirm["P5"] == "271A Beautiful Year"  # all CF 800 beyond the guided step: the later one
    assert confirm["P13"] == "Missing Number"  # two LC easy: the later one
    assert confirm["P1"] == 'Say "Hello, World!" With C++'


def test_for_another_language_the_hardest_usable_problem_is_used_and_p11_is_skipped():
    state = evaluate(CAT, "python", part("programming"))
    assert "P11" in keys(state, NOT_FOR_LANGUAGE) and "P11" not in keys(state, LIKELY)
    confirm = {KEY[t]: s.confirm.title for t, s in state.standings.items() if s.kind == LIKELY}
    assert confirm["P2"] == "50A Domino piling"
    assert {KEY[t] for t in state.unconfirmable} == {"P1", "P12"}  # nothing usable in Python


def test_hardest_prefers_more_minutes_then_the_later_problem():
    p6 = CAT.practice[ID["P6"]]
    assert hardest(p6, None).title == "69A Young Physicist"
    assert hardest(CAT.practice[ID["D4"]], "java").title == "Group Anagrams"
    assert hardest(CAT.practice[ID["P1"]], "java") is None


def test_passing_dsa_basics_proves_programming():
    state = evaluate(CAT, "cpp", part("dsa_basics"))
    known = keys(state, KNOWN)
    assert {"D4", "D10", "D7"} <= known
    assert {f"P{i}" for i in range(1, 11)} | {"P12"} <= known
    assert "P11" not in keys(state, KNOWN) and "P11" not in keys(state, LIKELY)  # offered normally
    assert "P13" in keys(state, LIKELY)
    assert "D1" in known  # any DSA problem solved alone
    assert {"D2", "D3", "D5", "D6", "D8", "D9", "D11", "D12", "D13"} == keys(state, LIKELY) - {"P13"}
    assert state.next_part == "dsa_patterns"


def test_an_untried_dsa_part_below_a_passed_one_is_likely_known_tested_topics_included():
    state = evaluate(CAT, None, part("dsa_patterns"))
    basics = {f"D{i}" for i in range(2, 14)}
    assert basics <= keys(state, LIKELY)  # D4, D10 and D7 too: their check was not tried
    assert "D1" in keys(state, KNOWN)  # a DSA problem was solved alone
    assert {"D15", "D23", "D22"} <= keys(state, KNOWN)
    assert state.next_part == "dsa_hard"


def test_passing_dsa_hard_never_makes_the_timed_topics_likely_known():
    state = evaluate(CAT, None, part("dsa_hard"))
    assert {"D26", "D27"} <= keys(state, KNOWN)
    assert not {"D28", "D29"} & (keys(state, KNOWN) | keys(state, LIKELY))
    assert state.ended and state.end_reason == "passed_top"


# --------------------------------------------------------------------------- failing a part


def test_failed_part_keeps_topics_solved_alone_and_their_prerequisites_in_the_part():
    state = evaluate(CAT, None, part("programming", "alone", "with_help", "alone"))
    assert keys(state, KNOWN) == {"P8"}  # 266B alone
    assert {KEY[t] for t in state.failed_topics} == {"P9"}  # 281A needed help
    # P8 needs P6, which needs P5 ... P1: likely known, each through other programming topics.
    assert keys(state, LIKELY) == {"P1", "P2", "P3", "P4", "P5", "P6"}
    assert state.ended and state.end_reason == "failed_programming"


def test_a_failed_topic_is_never_known_when_no_dsa_problem_was_solved_alone():
    results = part("programming", "alone", "could_not", "alone") + part("dsa_basics", "could_not", "with_help", "could_not")
    state = evaluate(CAT, None, results)
    assert "P9" not in keys(state, KNOWN) | keys(state, LIKELY) and "P9" in {KEY[t] for t in state.failed_topics}
    assert keys(state, KNOWN) == {"P8"}
    assert state.ended and state.end_reason == "below_answered"


# --------------------------------------------------------------------------- rule 6b: DSA alone proves programming

NAMES = {r.key: r.name for r in table_rows()}
PROVED_KNOWN = {"P1", "P2", "P3", "P4", "P5", "P6", "P7", "P8", "P9", "P10", "P12"}


def names(state, kind: str) -> set[str]:
    return {CAT.topics[t].name for t in state.ids(kind) if CAT.topics[t].track == "programming"}


def test_one_dsa_basics_problem_solved_alone_proves_programming_and_ends_the_check():
    # Two Sum solved alone, the other two not: DSA basics is failed.
    state = evaluate(CAT, None, part("dsa_basics", "alone", "could_not", "with_help"))
    assert [s.status for s in state.parts] == ["untried", "failed", "untried", "untried"]
    assert names(state, KNOWN) == {NAMES[k] for k in PROVED_KNOWN}
    assert names(state, LIKELY) == {"Basic complexity (Big-O)"}
    assert state.standings[ID["P13"]].confirm.title == "Missing Number"
    assert "References and pointers" not in names(state, KNOWN) | names(state, LIKELY)
    assert state.ended and state.next_part is None and state.end_reason == "programming_proved"


def test_failing_dsa_basics_with_nothing_solved_alone_still_offers_programming():
    state = evaluate(CAT, None, part("dsa_basics", "could_not", "with_help", "could_not"))
    assert names(state, KNOWN) == set() and state.next_part == "programming" and not state.ended


def test_an_unfinished_dsa_part_proves_programming_and_is_carried_on():
    state = evaluate(CAT, "java", [res(problem_id("dsa_patterns", 1))])  # the first patterns problem, alone
    assert state.next_part == "dsa_patterns" and not state.ended
    assert names(state, KNOWN) == {NAMES[k] for k in PROVED_KNOWN}
    assert state.standings[ID["P11"]].kind == NOT_FOR_LANGUAGE
    assert state.standings[ID["P13"]].confirm.title == "Missing Number"


def test_a_dsa_problem_solved_alone_wins_over_failed_programming_results():
    results = part("programming", "could_not", "could_not", "with_help") + [res(problem_id("dsa_hard", 2))]
    state = evaluate(CAT, None, results)
    assert {"P8", "P9"} <= keys(state, KNOWN)
    assert not {KEY[t] for t in state.failed_topics} & PROVED_KNOWN
    assert state.standings[ID["P9"]].reason == "dsa_solved_alone"


def test_failing_patterns_with_a_problem_alone_offers_basics_then_failing_basics_ends():
    first = part("dsa_patterns", "alone", "could_not", "could_not")
    state = evaluate(CAT, None, first)
    assert state.next_part == "dsa_basics" and not state.ended
    state = evaluate(CAT, None, first + part("dsa_basics", "could_not", "could_not", "could_not"))
    assert state.ended and state.end_reason == "programming_proved"
    assert names(state, KNOWN) == {NAMES[k] for k in PROVED_KNOWN}


def test_confirming_the_proved_likely_topic_uses_its_own_problem():
    results = part("dsa_basics", "alone", "could_not", "could_not")
    results.append(linked(practice_id("P13", "Missing Number")))
    state = evaluate(CAT, None, results)
    assert state.standings[ID["P13"]].kind == KNOWN and state.standings[ID["P13"]].reason == "confirmed"


def test_failing_a_part_offers_the_part_below_and_passing_it_ends_the_check():
    first = part("dsa_patterns", "alone", "with_help", "alone")
    state = evaluate(CAT, None, first)
    assert state.next_part == "dsa_basics" and not state.ended
    assert {"D15", "D22"} <= keys(state, KNOWN) and "D23" not in keys(state, KNOWN) | keys(state, LIKELY)
    state = evaluate(CAT, None, first + part("dsa_basics"))
    assert state.ended and state.end_reason == "failed_above_passed"
    # Basics was tried, so it is judged on its own: tested topics known, the rest likely.
    assert {"D4", "D10", "D7"} <= keys(state, KNOWN)


def test_a_part_stopped_in_the_middle_is_carried_on_and_judged_like_a_failed_one():
    state = evaluate(CAT, None, [res(problem_id("programming", 3))])  # 266B alone only
    assert state.next_part == "programming" and not state.ended
    assert keys(state, KNOWN) == {"P8"}
    assert "P9" not in keys(state, KNOWN)  # tested by two problems not yet answered


# --------------------------------------------------------------------------- confirming


def test_confirming_problem_solved_alone_makes_the_topic_known():
    stock = practice_id("D2", "Best Time to Buy and Sell Stock")  # the last of four with the same minutes
    state = evaluate(CAT, None, part("dsa_basics") + [linked(stock)])
    assert state.standings[ID["D2"]].kind == KNOWN and state.standings[ID["D2"]].reason == "confirmed"


def test_another_problem_of_the_topic_does_not_confirm_it():
    state = evaluate(CAT, None, part("dsa_basics") + [linked(practice_id("D2", "Move Zeroes"))])
    assert state.standings[ID["D2"]].kind == LIKELY


@pytest.mark.parametrize("outcome", ["with_help", "could_not"])
def test_confirming_problem_not_solved_alone_means_the_topic_is_learnt_normally(outcome):
    stock = practice_id("D2", "Best Time to Buy and Sell Stock")
    state = evaluate(CAT, None, part("dsa_basics") + [linked(stock, outcome)])
    assert ID["D2"] not in state.standings and ID["D2"] in state.confirm_failed


def test_only_the_first_day_counts_and_a_same_day_correction_wins():
    stock = practice_id("D2", "Best Time to Buy and Sell Stock")
    later = evaluate(CAT, None, part("dsa_basics") + [linked(stock, "with_help"), linked(stock, "alone", DAY2)])
    assert ID["D2"] not in later.standings  # a repeat on a later day is not a fresh test
    corrected = evaluate(CAT, None, part("dsa_basics") + [linked(stock, "with_help"), linked(stock, "alone")])
    assert corrected.standings[ID["D2"]].kind == KNOWN


# --------------------------------------------------------------------------- rows


def test_results_of_other_students_and_malformed_rows_are_ignored():
    me, other = "aaaaaaaa-0000-4000-8000-000000000001", "aaaaaaaa-0000-4000-8000-000000000002"
    pid = problem_id("programming", 1)
    rows = [
        {"user_id": me, "level_check_problem_id": pid, "study_resource_id": None, "outcome": "alone",
         "recorded_on": "2027-01-04", "created_at": "2027-01-04T10:00:00+00:00"},
        {"user_id": other, "level_check_problem_id": pid, "study_resource_id": None, "outcome": "alone",
         "recorded_on": "2027-01-04", "created_at": "2027-01-04T10:00:00+00:00"},
        {"user_id": me, "level_check_problem_id": pid, "study_resource_id": pid, "outcome": "alone",
         "recorded_on": "2027-01-04", "created_at": "x"},
        {"user_id": me, "level_check_problem_id": pid, "outcome": "maybe", "recorded_on": "2027-01-04"},
    ]
    assert len(parse_results(rows, me)) == 1
