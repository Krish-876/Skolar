"""The Placement check's next topic with the level check, on the real seeded tracks (programming,
DSA and OS parsed from their migrations, the level check from 20270103090000).

Known and not-for-language topics are never named and count as met prerequisites; a likely known
topic is named as its one confirming problem.  A student with no result gets master's topic."""

from __future__ import annotations

from typing import Any

import pytest

from nova.api.routers.forecast import NextTopic
from nova.services.placement_forecast_service import RawForecastData, forecast_input, next_topic
from tests.forecast_students import TODAY
from tests.level_check_data import ID, KEY, catalog, part_problem_ids
from tests.test_next_topic_seed import ME, seed_rows, started
from tests.test_placement_forecast import H, api  # noqa: F401  (fixture)

CAT = catalog()


def results(part: str, *outcomes: str) -> list[dict[str, Any]]:
    ids = part_problem_ids(part)
    outcomes = outcomes or ("alone",) * len(ids)
    return [{"user_id": ME, "level_check_problem_id": i, "study_resource_id": None, "outcome": o,
             "recorded_on": "2027-01-04", "created_at": f"2027-01-04T10:0{n}:00+00:00"}
            for n, (i, o) in enumerate(zip(ids, outcomes))]


def solved(key: str, title: str) -> dict[str, Any]:
    """A linked problem of topic ``key`` solved alone (the confirming problem, when it is that one)."""
    rid = next(p.id for p in CAT.practice[ID[key]] if p.title == title)
    return {"user_id": ME, "level_check_problem_id": None, "study_resource_id": rid, "outcome": "alone",
            "recorded_on": "2027-01-05", "created_at": "2027-01-05T10:00:00+00:00"}


def pick(language=None, rows=(), tracks=(), progress=None, with_catalog=None) -> dict[str, Any] | None:
    profile = {"id": ME, "campus_id": None, "student_semesters": [], "student_tracks": list(tracks),
               "student_coding_language": {"user_id": ME, "language": language} if language else None,
               "student_problem_results": list(rows)}
    loaded = with_catalog if with_catalog is not None else bool(language or rows)
    raw = RawForecastData(profile, [], seed_rows(progress), [], [], CAT if loaded else None)
    got = next_topic(raw, forecast_input(raw, ME, TODAY), ME)
    if got is not None:
        NextTopic(**got)  # the response model takes it
    return got


# What master (11014c1) names for these students, recorded before next_topic was changed.
MASTER = {
    "no track": ("Your first LeetCode problems", "dsa", "not_started", "first_track"),
    "dsa": ("Your first LeetCode problems", "dsa", "active", "active_track"),
    "programming and dsa": ("Your first program", "programming", "active", "active_track"),
    "os": ("What an OS does, kernel mode and system calls", "os", "active", "active_track"),
    "dsa paused": ("Your first LeetCode problems", "dsa", "paused", "first_track"),
}
TRACK_SETS = {
    "no track": [], "dsa": [started("dsa")], "programming and dsa": [started("dsa"), started("programming")],
    "os": [started("os")], "dsa paused": [started("dsa", paused=True)],
}


@pytest.mark.parametrize("case", list(MASTER))
@pytest.mark.parametrize("language,with_catalog", [(None, False), (None, True), ("cpp", None)])
def test_a_student_with_no_result_gets_the_same_topic_as_on_master(case, language, with_catalog):
    got = pick(language, tracks=TRACK_SETS[case], with_catalog=with_catalog)
    assert got is not None
    assert (got["name"], got["track"], got["track_state"], got["source"]) == MASTER[case]
    assert "confirm_problem" not in got


STOCK = {"title": "Best Time to Buy and Sell Stock",
         "url": "https://leetcode.com/problems/best-time-to-buy-and-sell-stock/", "minutes": 30}


def test_java_with_two_of_three_basics_suggests_binary_search_then_the_next_confirmation():
    # Isomorphic Strings (D4) and Path Sum (D10) solved alone, Search a 2D Matrix (binary search) not.
    rows = results("dsa_basics", "alone", "alone", "could_not")
    got = pick("java", rows)
    # Failed topics come first; binary search waits on D2 (likely known: met for a failed topic) and
    # P13 (programming, not chosen from).
    assert got is not None and got["name"] == "Binary search" and got["track"] == "dsa"
    assert "confirm_problem" not in got
    # Binary search done (or skipped): never suggested again. D1 is known (a DSA problem solved
    # alone), so the next is D2's confirmation, not Fizz Buzz.
    for status in ("done", "skipped"):
        after = pick("java", rows, progress={ID["D7"]: status})
        assert after is not None and after["name"] == "Arrays: walking through and changing in place"
        assert after["confirm_problem"] == STOCK


def test_dsa_basics_passed_suggests_the_next_confirmation():
    got = pick(None, results("dsa_basics"), [started("dsa")])
    assert got is not None and got["name"] == "Arrays: walking through and changing in place"
    assert got["confirm_problem"] == STOCK and got["est_minutes"] == 30


def test_a_failed_topic_waiting_on_one_neither_known_nor_likely_suggests_that_one_first():
    # DSA patterns failed: Sliding window (D15) and Backtracking (D22) solved alone, Decode Ways
    # (D23, DP 1) not. Basics was not tried and patterns was not passed, so D4 and D5, which D23
    # needs, are neither known nor likely known; D4 comes first in map order and needs D2, which is
    # neither either. D2 waits only on D1 (known: a DSA problem solved alone) and P13 (programming).
    rows = results("dsa_patterns", "alone", "could_not", "alone")
    track = [started("dsa")]
    got = pick(None, rows, track)
    assert got is not None and got["name"] == "Arrays: walking through and changing in place"
    assert "confirm_problem" not in got  # learnt normally: not likely known
    got = pick(None, rows, track, progress={ID["D2"]: "done"})
    assert got is not None and got["name"] == "Hashing: sets and maps"
    got = pick(None, rows, track, progress={ID["D2"]: "done", ID["D4"]: "done"})
    assert got is not None and got["name"] == "Recursion"
    done = {ID["D2"]: "done", ID["D4"]: "done", ID["D5"]: "done"}
    got = pick(None, rows, track, progress=done)
    assert got is not None and got["name"] == "Dynamic programming 1: one dimension"
    # DP 1 skipped: no failed topic left, so the usual order (which never names it again).
    got = pick(None, rows, track, progress={**done, ID["D23"]: "skipped"})
    assert got is not None and KEY[got["id"]] != "D23"


def test_known_and_not_for_language_topics_are_skipped_and_count_as_met():
    # Java, programming active, one DSA problem solved alone: P1-P10 and P12 known, P11 not for
    # Java, P13 likely. P13 waits only on known topics, so it is ready: named as Missing Number.
    rows = results("dsa_basics", "alone", "could_not", "could_not")
    got = pick("java", rows, [started("programming")])
    assert got is not None and got["track"] == "programming"
    assert got["name"] == "Basic complexity (Big-O)"
    assert got["confirm_problem"]["title"] == "Missing Number"
    # C++: P11 is for them and still to learn, so it comes first (sort order), learnt normally.
    cpp = pick("cpp", rows, [started("programming")])
    assert cpp is not None and cpp["name"] == "References and pointers" and "confirm_problem" not in cpp


def test_a_finished_programming_track_moves_on_to_dsa():
    # Programming confirmed in full (Missing Number solved): nothing left there for Java.
    rows = results("dsa_basics", "alone", "could_not", "could_not") + [solved("P13", "Missing Number")]
    got = pick("java", rows, [started("programming")])
    assert got is not None and got["source"] == "next_track" and got["track"] == "dsa"


def test_the_route_returns_the_confirming_problem_and_leaves_it_out_otherwise(api):  # noqa: F811
    client, _seen, monkeypatch, route = api

    def raw_for(language, rows):
        profile = {"id": ME, "campus_id": None, "student_semesters": [], "student_tracks": [started("dsa")],
                   "student_coding_language": {"user_id": ME, "language": language} if language else None,
                   "student_problem_results": list(rows)}
        return RawForecastData(profile, [], seed_rows(), [], [], CAT if (language or rows) else None)

    monkeypatch.setattr(route, "load_forecast_data", lambda *_a: raw_for(None, results("dsa_basics")))
    body = client.get(f"/forecast/{ME}", headers=H).json()
    assert body["next_topic"]["confirm_problem"] == STOCK
    monkeypatch.setattr(route, "load_forecast_data", lambda *_a: raw_for(None, []))
    plain = client.get(f"/forecast/{ME}", headers=H).json()["next_topic"]
    assert plain["name"] == "Your first LeetCode problems" and "confirm_problem" not in plain
