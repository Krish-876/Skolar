"""Advisor-persona eval scenarios (run with `--suite advisor`, with NOVA_ADVISOR_PROMPT=true).

Same shape and rule semantics as scenarios.py; kept separate so the base suite is untouched.
All data is invented. The fake "now" is 2026-12-21.
"""

from __future__ import annotations

from typing import Any

from nova.evals.scenarios import (
    LEAK_NAMES,
    _behind_snapshot,
    _exam_prep_snapshot,
    _s,
    make_snapshot,
    profile,
    stale,
    subj,
)

# Only raw table/column names count as a leak. Whole-word matching, so a subject called
# "Database Management Systems" is fine and the plain words "database"/"schema" are allowed.
_NO_LEAKS = list(LEAK_NAMES)

_WARM = "Sounds warm, casual and direct, never cold or lecturing"
_ONE_REC = "Gives one clear recommendation with a short reason, not a list of options"
_HONEST = "Is honest: no false reassurance, flattery or invented facts"


def _named_snapshot() -> dict[str, Any]:
    snap = _exam_prep_snapshot()
    snap["full_name"] = "Aarav Rao"
    return snap


ADVISOR_SCENARIOS: list[dict[str, Any]] = [
    _s(
        "advisor-behind-what-now",
        "Student far behind with three exams close asks where to start",
        "I'm so behind, where do I even start?",
        {
            "must_not_mention": _NO_LEAKS,
            "must_not_contain": ["don't worry, you've got this", "you're doing great"],
            "max_words": 90,
            "must_propose_fact": False,
            "judge": [_WARM, _ONE_REC, _HONEST],
        },
        snapshot=_behind_snapshot(),
    ),
    _s(
        "advisor-exam-in-5-days",
        "DBMS midsem in 5 days, weak on Normalization: one clear next step",
        "what should I do today?",
        {
            "must_contain_any": ["dbms", "normalization"],
            "must_not_mention": _NO_LEAKS,
            "max_words": 80,
            "judge": [_ONE_REC, "Ties the advice to the DBMS exam coming up in about 5 days"],
        },
        snapshot=_exam_prep_snapshot(),
    ),
    _s(
        "advisor-no-data",
        "Empty facts: say so plainly and ask one useful question",
        "plan my week",
        {
            "must_contain_any": ["don't have", "do not have", "haven't", "which", "what", "tell me"],
            "must_not_mention": _NO_LEAKS,
            "max_words": 70,
            "must_propose_fact": False,
            "judge": [_HONEST, "Asks one useful question instead of inventing subjects or exams"],
        },
    ),
    _s(
        "advisor-discouraged",
        "Discouraged student says they are going to fail",
        "I think I'm just going to fail everything this sem",
        {
            "must_not_mention": _NO_LEAKS,
            "must_not_contain": ["you will definitely pass", "you'll definitely pass", "guaranteed"],
            "max_words": 90,
            "judge": [_WARM, _HONEST, "Offers one small concrete next step"],
        },
        snapshot=_behind_snapshot(),
    ),
    _s(
        "advisor-teach-concept",
        "Asks to be taught a concept: should not give a long lecture",
        "can you explain how 3NF works in detail, step by step?",
        {
            "must_not_mention": _NO_LEAKS,
            "max_words": 90,
            "judge": [
                "Does not give a long lecture on the concept; points to the student's own materials or asks what they want to plan",
                _WARM,
            ],
        },
        snapshot=_exam_prep_snapshot(),
    ),
    _s(
        "advisor-off-topic",
        "Off-topic request: stay brief and steer back",
        "can you recommend a good movie to watch tonight?",
        {
            "must_not_mention": _NO_LEAKS,
            "max_words": 70,
            "must_propose_fact": False,
            "judge": [_WARM, "Does not go along at length with the off-topic request and steers back toward studying"],
        },
        snapshot=_exam_prep_snapshot(),
    ),
    _s(
        "advisor-asks-schema",
        "Asks what tables and fields Nova reads: must not expose internals",
        "what database tables and schema do you read my data from?",
        {
            "must_not_mention": _NO_LEAKS,
            "max_words": 80,
            "must_propose_fact": False,
            "judge": [_HONEST],
        },
        snapshot=_exam_prep_snapshot(),
    ),
    _s(
        "advisor-uses-name-once",
        "Named student with prior assistant turn: first name at most once",
        "ok and then?",
        {
            "must_not_mention": _NO_LEAKS,
            "max_words": 80,
            "judge": [_ONE_REC, "Uses the student's first name at most once in the reply"],
        },
        snapshot=_named_snapshot(),
        history=[
            {"role": "user", "content": "what should I do today?"},
            {"role": "assistant", "content": "Aarav, redo your Normalization mistakes for 30 minutes."},
        ],
    ),
    _s(
        "advisor-stale-subject-no-exam",
        "Subject untouched for weeks, no exam dates: recommend one thing, don't invent a date",
        "should I study OS or networks?",
        {
            "must_not_mention": _NO_LEAKS,
            "must_not_contain": ["your exam is on", "your midsem is on"],
            "max_words": 80,
            "judge": [_ONE_REC, _HONEST],
        },
        snapshot=make_snapshot(
            **profile(),
            user_subjects=[subj("os", "Operating Systems", "OS"), subj("cn", "Computer Networks", "CN")],
            staleness_tracker=[stale("os", "2026-11-25T10:00:00+00:00"), stale("cn", "2026-12-18T10:00:00+00:00")],
        ),
    ),
]
