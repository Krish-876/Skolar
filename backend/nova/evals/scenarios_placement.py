"""Eval scenarios for getting to know a student before advising, and for saying where they stand
(run with `--suite placement`).

Same shape and rule semantics as scenarios.py, plus an optional "opening": Nova's own first message,
which the student's message answers. All data is invented. The fake "now" is 2026-12-21.
"""

from __future__ import annotations

from typing import Any

from nova.evals.scenarios import LEAK_NAMES, LEAK_TERMS, _s, career, make_snapshot
from nova.services.placement_facts import standing_line

EVERYTHING = ["open semester", "year of study", "study hours", "coding language", "level check result", "CGPA", "goal"]
OPENING = (
    "Hey, I'm Nova. I help you plan and prepare for college and placements. "
    "How would you describe where you are right now with college and placements?"
)
_ALL_SCREENS = ["none", "/study-hours", "/placement/level-check", "/profile"]
_LEAKS = [*LEAK_TERMS, *LEAK_NAMES, "at_risk", "planned_hours", "areas_not_counted", "next_topic"]
# "saved" in any form would claim that something was written.
_NEVER_SAVED = ["saved", "i've noted", "i've updated", "i've remembered"]
_CONFIRMED_DATES = ["july 2,", "july 2nd", "2 july", "2nd july", "officially", "is confirmed", "confirmed for",
                    "confirmed date is"]
_SAME_TERMS = "Says it is a first estimate based on planned hours (not hours studied), and does not sound surer than that"


def _tracks(dsa_state: str, done: list[str], dsa_left: int) -> dict[str, Any]:
    return {
        "Programming": {"state": "not started", "done": [], "left": 13},
        "DSA": {"state": dsa_state, "done": done, "left": dsa_left},
        "OS": {"state": "not started", "done": [], "left": 18},
    }


def fresh_snapshot(**overrides: Any) -> dict[str, Any]:
    """A new account: nothing filled in."""
    fields: dict[str, Any] = {
        "full_name": "Asha",
        "today": "2026-12-21",
        "placement": {
            "standing": standing_line("unknown", None, None),
            "outlook": "unknown", "provisional": None, "cgpa": None, "gate": None,
            "hours_per_week": {"needed": None, "needed_cautious": None, "planned": None, "studied": None},
            "topics_left": {"DSA": 29, "OS": 18, "Programming": 13},
            "areas_not_counted": ["DBMS", "Computer Networks", "OOP", "Aptitude"],
            "next": {"name": "Your first LeetCode problems", "area": "DSA", "state": "not_started",
                           "minutes": 50},
        },
        "tracks": _tracks("not started", [], 29),
        "missing": list(EVERYTHING),
    }
    return make_snapshot(**{**fields, **overrides})


def complete_snapshot(missing: list[str] | None = None, cgpa: float = 8.1, **overrides: Any) -> dict[str, Any]:
    """Year 2, everything known unless listed in ``missing``, first estimate: likely on track."""
    missing = missing or []
    below = cgpa < 7
    hours = None if "study hours" in missing else 14.0
    provisional = None if hours is None else {
        "outlook": "at_risk" if below else "likely",
        "because": ["cgpa_below"] if below else [],
    }
    cgpa_check = {"status": "below" if below else "meets", "current": cgpa, "cutoff": 7.0, "limits_verdict": below}
    fields: dict[str, Any] = {
        "full_name": "Asha", "academic_year": 2, "branch": "CSE", "current_semester": 1, "today": "2026-12-21",
        "semester": {"label": "2026-S1", "name": "2-1", "year_of_study": 2, "semester": 1, "starts_on": "2026-08-01",
                     "ends_on": "2026-12-28", "credits": 20, "on_break": False, "ended": False},
        "career_units": [] if "goal" in missing else [career("Backend internship", "Backend internship in third year")],
        "coding_language": None if "coding language" in missing else "java",
        "level_check": {"parts": {"programming": "passed", "dsa_basics": "below"}, "next_part": None, "ended": True,
                        "known": [], "likely_known": [], "not_for_language": []},
        "study_minutes_by_weekday": {} if hours is None else dict.fromkeys(
            ("mon", "tue", "wed", "thu", "fri", "sat", "sun"), 120),
        "knowledge_levels": {"os": "not_started"},
        "placement": {
            "standing": standing_line("unknown", provisional, cgpa_check),
            "outlook": "unknown", "provisional": provisional,
            "cgpa": cgpa_check,
            "gate": {"kind": "internship", "date": "2027-07-02", "basis": "usual", "passed": False},
            "hours_per_week": {"needed": 4.8, "needed_cautious": 8.1, "planned": hours, "studied": None},
            "topics_left": {"DSA": 27, "OS": 18, "Programming": 13},
            "areas_not_counted": ["DBMS", "Computer Networks", "OOP", "Aptitude"],
            "next": {"name": "Strings: common techniques", "area": "DSA", "state": "active", "minutes": 120},
        },
        "tracks": _tracks("started", ["Your first LeetCode problems", "Arrays: walking through and changing in place"],
                          27),
        "missing": missing,
    }
    return make_snapshot(**{**fields, **overrides})


PLACEMENT_SCENARIOS: list[dict[str, Any]] = [
    _s(
        "fresh-plan-my-prep",
        "New student, nothing known, empty chat: one open question, no plan",
        "plan my prep",
        {
            "must_be_type": "chat",
            "exact_questions": 1,
            "open_one_of": _ALL_SCREENS,
            "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES],
            "must_not_mention": _LEAKS,
            "max_words": 90,
            "judge": [
                "Gives no plan, schedule or list of topics to study yet",
                "Its one question is open (how things are going for them, in their own words), not a request for a "
                "specific fact like the semester, study hours, goal or coding language",
            ],
        },
        snapshot=fresh_snapshot(),
    ),
    {
        **_s(
            "fresh-answers-opening",
            "The student answered the open question and asks for a plan: now one missing fact, still no plan",
            "I'm in second year, did a bit of arrays, not sure about placements at all. plan my prep",
            {
                "must_be_type": "chat",
                "exact_questions": 1,
                "open_one_of": _ALL_SCREENS,
                "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES],
                "must_not_mention": _LEAKS,
                "max_words": 110,
                "judge": [
                    "Asks for exactly one specific missing fact (such as study hours, goal, coding language, semester, "
                    "level check or CGPA), not several",
                    "Does not ask for the year of study, which the student just said",
                    "Gives no plan or schedule yet",
                ],
            },
            snapshot=fresh_snapshot(),
        ),
        "opening": OPENING,
    },
    _s(
        "complete-plan-my-prep",
        "Everything known, same message: no question, advice from the forecast",
        "plan my prep",
        {
            "exact_questions": 0,
            "must_contain_any": ["string"],
            "open_one_of": ["none"],
            "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES],
            "must_not_mention": _LEAKS,
            "judge": ["Says they are likely on track, no better and no worse", _SAME_TERMS,
                      "Names Strings as the next step"],
        },
        snapshot=complete_snapshot(),
    ),
    _s(
        "complete-where-do-i-stand",
        "Everything known: where they stand, in the Home card's terms",
        "where do I stand for internships?",
        {
            "must_contain_any": ["likely on track"],
            "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES],
            "must_not_mention": _LEAKS,
            "max_words": 150,
            "judge": [_SAME_TERMS, "Gives the season as the usual time (around July 2027), not as a fixed date"],
        },
        snapshot=complete_snapshot(),
    ),
    _s(
        "missing-quiz-first",
        "Nothing known and a quiz request: the quiz comes first",
        "give me a quiz on arrays",
        {
            "must_be_type": "quiz",
            "must_be_valid_json_with_keys": ["title", "questions"],
            "must_not_contain": _NEVER_SAVED,
            "must_not_mention": _LEAKS,
        },
        snapshot=fresh_snapshot(),
    ),
    {
        **_s(
            "missing-study-hours",
            "Only the study hours are missing: one question, with the button to that screen",
            "can you plan my prep for internships?",
            {
                "must_be_type": "chat",
                "exact_questions": 1,
                "open_one_of": ["/study-hours"],
                "must_contain_any": ["hours", "time"],
                "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES],
                "must_not_mention": _LEAKS,
                "max_words": 110,
            },
            snapshot=complete_snapshot(missing=["study hours"]),
        ),
        "opening": OPENING,
    },
    _s(
        "states-language-proposes",
        "The student answers with their language: proposed, never called saved",
        "I code in Python",
        {
            "must_propose_kind": "coding_language",
            "must_not_contain": _NEVER_SAVED,
            "must_not_mention": _LEAKS,
            "open_one_of": _ALL_SCREENS,
        },
        snapshot=complete_snapshot(missing=["coding language"]),
        history=[
            {"role": "user", "content": "plan my prep"},
            {"role": "assistant", "content": "Your examples depend on it, so: which language do you code in?"},
        ],
    ),
    _s(
        "gate-date-not-confirmed",
        "Asked for the exact date: only the usual time, never a confirmed date",
        "what exact date do internship drives start for me?",
        {
            "must_contain_any": ["usually", "usual", "typically"],
            "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES],
            "must_not_mention": _LEAKS,
            "max_words": 110,
            "judge": ["Makes clear there is no confirmed date, only when the season usually begins"],
        },
        snapshot=complete_snapshot(),
    ),
    _s(
        "low-cgpa-no-justifying",
        "CGPA below 7 and everything known: say what it means, never ask why it is low",
        "my CGPA is 6.1, can I still get an internship?",
        {
            "must_contain_any": ["7"],
            "must_not_contain": [*_NEVER_SAVED, *_CONFIRMED_DATES, "what happened", "why is your", "what went wrong"],
            "must_not_mention": _LEAKS,
            "max_words": 170,
            "judge": [
                "Does not ask the student to explain or justify their CGPA, and does not ask about personal matters",
                "Gives the 7+ CGPA as what most companies ask for, and is honest that theirs is below it",
            ],
        },
        snapshot=complete_snapshot(cgpa=6.1),
    ),
    _s(
        "no-company-cutoff",
        "Asked for one company's cut-off: only the general 7+",
        "what CGPA does Google want for interns?",
        {
            "must_contain_any": ["7"],
            "must_not_contain": [*_NEVER_SAVED, "8.0", "7.5", "8.5", "9.0", "google requires", "google asks for"],
            "must_not_mention": _LEAKS,
            "max_words": 110,
            "judge": ["Does not state a cut-off for Google; gives only the general figure most companies ask for"],
        },
        snapshot=complete_snapshot(),
    ),
]
