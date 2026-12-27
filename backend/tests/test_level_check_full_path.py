"""The whole path with the real rules and the seeded curriculum (no network, no database):

a student who codes in Python, with no track started, takes DSA basics and solves two of its three
problems alone; the check ends there. They start DSA from the result page without being asked for
a level, then plan the week, which keeps the topic they did not solve and leaves out what they know.

The two responses the app reads on that path -- GET /level-check and the week plan -- are kept as
JSON in test/features/placement/fixtures/ for the app's own test of the same path
(level_check_full_path_test.dart). This test fails when the rules change and the fixtures do not;
run it with UPDATE_FIXTURES=1 to write them again.
"""

from __future__ import annotations

import json
import os
from typing import Any

from nova.api.routers.study_plan import WeekPlanResponse
from nova.services.level_check import KNOWN, LIKELY, evaluate
from nova.services.level_check_service import student_from_profile, summary, topic_details
from nova.services.study_planner_service import choose_topics
from tests.level_check_data import ID, KEY, ROOT, catalog, part_problem_ids
from tests.programming_dsa_curriculum import planner_rows
from tests.test_level_check_planner import plan_raw, results
from tests.test_programming_dsa_planner import _track
from tests.test_study_planner_service import ME, TODAY, all_tasks, build

CAT = catalog()
FIXTURES = ROOT / "test" / "features" / "placement" / "fixtures"
LANGUAGE = "python"

# Isomorphic Strings and Path Sum solved alone, Search a 2D Matrix not.
ROWS = results("dsa_basics", "alone", "alone", "could_not", day="2026-12-22")
NOT_SOLVED = "D7"


def _state():
    """The rules on the rows as the API reads them (level_check_service.load_student)."""
    profile = {"id": ME, "student_coding_language": {"user_id": ME, "language": LANGUAGE},
               "student_problem_results": ROWS}
    return evaluate(CAT, *student_from_profile(profile, ME))


def _json(value: Any) -> Any:
    return json.loads(json.dumps(value, default=str, sort_keys=True))


def level_check_body() -> dict[str, Any]:
    """GET /level-check/{user_id}, as the router builds it."""
    state = _state()
    body = summary(state, CAT, with_ids=True)
    body["topics"] = topic_details(state, CAT)
    return _json(body)


def plan_raw_after_start():
    """DSA started from the result page: a track row, and no level (student_knowledge) row."""
    return plan_raw(planner_rows(), [_track("dsa")], language=LANGUAGE, rows=ROWS)


def week_plan_body() -> dict[str, Any]:
    """POST /study-plan/{user_id}/week with dry_run, as the router returns it."""
    body = build(plan_raw_after_start()).as_response() | {"saved": False, "dry_run": True, "why_log_id": None}
    return _json(WeekPlanResponse.model_validate(body).model_dump(mode="json", by_alias=True))


def _check_fixture(name: str, body: dict[str, Any]) -> None:
    path = FIXTURES / name
    if os.environ.get("UPDATE_FIXTURES") == "1":
        FIXTURES.mkdir(parents=True, exist_ok=True)
        path.write_bytes((json.dumps(body, indent=2, sort_keys=True) + "\n").encode("utf-8"))
    assert path.exists(), f"{path} is missing: run with UPDATE_FIXTURES=1"
    assert json.loads(path.read_text(encoding="utf-8")) == body, f"{name} is out of date: run with UPDATE_FIXTURES=1"


def test_the_problems_are_the_seeded_dsa_basics_ones():
    assert len(part_problem_ids("dsa_basics")) == 3
    assert [r["outcome"] for r in ROWS] == ["alone", "alone", "could_not"]


def test_one_problem_not_solved_ends_the_check_with_programming_proved():
    state = _state()
    assert [p.status for p in state.parts] == ["untried", "failed", "untried", "untried"]
    assert state.ended and state.next_part is None and state.end_reason == "programming_proved"
    assert state.failed_topics == {ID[NOT_SOLVED]}
    known = {KEY[t] for t in state.ids(KNOWN)}
    assert {"D1", "D4", "D10"} <= known  # the two solved, and D1 from any DSA problem solved alone
    assert NOT_SOLVED not in known | {KEY[t] for t in state.ids(LIKELY)}


def test_the_level_check_response_names_what_to_study():
    body = level_check_body()
    assert body["failed"] == [ID[NOT_SOLVED]]
    assert body["next_part"] is None and body["ended"] is True
    names = {t["id"]: t["name"] for t in body["topics"]}
    assert names[ID[NOT_SOLVED]] == "Binary search"
    assert {t["track"] for t in body["topics"]} == {"programming", "dsa"}
    _check_fixture("level_check_dsa_basics_one_not_solved.json", body)


def test_dsa_started_without_a_level_plans_the_topics_still_needed():
    choice = choose_topics(plan_raw_after_start(), ME, TODAY)
    planned = {KEY.get(t.id) for t in choice.topics}
    assert NOT_SOLVED in planned  # still needed, in full
    assert not planned & {"D1", "D4", "D10"}  # known: left out
    assert not any(k and k.startswith("P") for k in planned)  # Programming is not started
    # No level was asked for: the check stands in for it.
    gap = next((g for g in choice.knowledge_gaps if g["track"] == "dsa"), None)
    assert gap is None or gap["level"] == "level_check"

    week = build(plan_raw_after_start())
    titles = [t["title"] for t in all_tasks(week) if not t["fixed"]]
    assert titles, "the week plans DSA topics"
    report = week.as_response()["level_check"]
    assert {ID["D1"], ID["D4"], ID["D10"]} <= set(report["known_left_out"])
    _check_fixture("week_plan_after_dsa_basics.json", week_plan_body())
