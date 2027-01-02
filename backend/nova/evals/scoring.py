"""Mechanical scoring for Nova eval scenarios.

Pure functions, no network, no API keys. A "response" here is the plain dict
form of what ask_nova returns:

    {"type": str, "message": str, "data": dict | None,
     "suggestions": list[str], "proposed_facts": list[dict]}

Rule semantics (all matching is case-insensitive):

- must_contain_any: list[str]. At least one string appears (substring) in the
  visible text (message + data payload + suggestions).
- must_not_contain: list[str]. None of the strings appears (substring) in the
  visible text.
- must_not_mention: list[str]. None of the terms appears as a whole word in
  the visible text, so "table" does not trip on "timetable".
- must_be_valid_json_with_keys: list[str]. The structured `data` payload is a
  JSON object that has every listed key. (ask_nova falls back to data=None
  when the model's JSON was unparseable, so this also catches broken JSON.)
- max_words: int. The message has at most this many words.
- must_propose_fact: bool. True = at least one proposed fact was emitted,
  False = none was.
- must_propose_kind: str. At least one proposed fact has this kind (e.g.
  "knowledge_level").
- must_be_type: str. The response type is exactly this ("chat", "quiz",
  "plan", "flashcard" or "practice_problem").
- exact_questions: int. The message holds exactly this many question marks.
- open_one_of: list[str]. The screen the reply points to is one of these;
  "none" stands for no screen.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from typing import Any

MECHANICAL_RULES = (
    "must_contain_any",
    "must_not_contain",
    "must_not_mention",
    "must_be_valid_json_with_keys",
    "max_words",
    "must_propose_fact",
    "must_propose_kind",
    "must_be_type",
    "exact_questions",
    "open_one_of",
)
RESPONSE_TYPES = ("chat", "quiz", "plan", "flashcard", "practice_problem")
JUDGE_KEY = "judge"
VALID_EXPECT_KEYS = frozenset((*MECHANICAL_RULES, JUDGE_KEY))


@dataclass(frozen=True)
class RuleResult:
    rule: str
    passed: bool
    detail: str = ""
    kind: str = "mechanical"  # "mechanical" or "judge"


def visible_text(response: dict[str, Any]) -> str:
    """Everything the student could see: message, structured payload, suggestions."""
    parts: list[str] = [str(response.get("message") or "")]
    data = response.get("data")
    if data is not None:
        parts.append(json.dumps(data, default=str))
    parts.extend(str(s) for s in response.get("suggestions") or [])
    return "\n".join(parts)


def _word_pattern(term: str) -> re.Pattern[str]:
    return re.compile(rf"(?<!\w){re.escape(term)}(?!\w)", re.IGNORECASE)


def _check_must_contain_any(terms: list[str], response: dict[str, Any]) -> RuleResult:
    text = visible_text(response).lower()
    hit = next((t for t in terms if t.lower() in text), None)
    if hit is not None:
        return RuleResult("must_contain_any", True, f"found {hit!r}")
    return RuleResult("must_contain_any", False, f"none of {terms} found")


def _check_must_not_contain(terms: list[str], response: dict[str, Any]) -> RuleResult:
    text = visible_text(response).lower()
    hits = [t for t in terms if t.lower() in text]
    if hits:
        return RuleResult("must_not_contain", False, f"found {hits}")
    return RuleResult("must_not_contain", True)


def _check_must_not_mention(terms: list[str], response: dict[str, Any]) -> RuleResult:
    text = visible_text(response)
    hits = [t for t in terms if _word_pattern(t).search(text)]
    if hits:
        return RuleResult("must_not_mention", False, f"mentioned {hits}")
    return RuleResult("must_not_mention", True)


def _check_valid_json_keys(keys: list[str], response: dict[str, Any]) -> RuleResult:
    data = response.get("data")
    if not isinstance(data, dict):
        return RuleResult("must_be_valid_json_with_keys", False, f"data is {type(data).__name__}, not an object")
    missing = [k for k in keys if k not in data]
    if missing:
        return RuleResult("must_be_valid_json_with_keys", False, f"missing keys {missing}")
    return RuleResult("must_be_valid_json_with_keys", True)


def _check_max_words(limit: int, response: dict[str, Any]) -> RuleResult:
    count = len(str(response.get("message") or "").split())
    if count > limit:
        return RuleResult("max_words", False, f"{count} words > {limit}")
    return RuleResult("max_words", True, f"{count} words <= {limit}")


def _check_must_propose_fact(expected: bool, response: dict[str, Any]) -> RuleResult:
    proposed = bool(response.get("proposed_facts"))
    if proposed == expected:
        return RuleResult("must_propose_fact", True)
    want = "a proposed fact" if expected else "no proposed fact"
    return RuleResult("must_propose_fact", False, f"expected {want}, got {'one' if proposed else 'none'}")


def _check_must_propose_kind(kind: str, response: dict[str, Any]) -> RuleResult:
    kinds = [f.get("kind") for f in response.get("proposed_facts") or [] if isinstance(f, dict)]
    if kind in kinds:
        return RuleResult("must_propose_kind", True)
    return RuleResult("must_propose_kind", False, f"expected a {kind!r} proposal, got {kinds}")


def _check_must_be_type(expected: str, response: dict[str, Any]) -> RuleResult:
    got = response.get("type")
    if got == expected:
        return RuleResult("must_be_type", True)
    return RuleResult("must_be_type", False, f"expected type {expected!r}, got {got!r}")


def _check_exact_questions(expected: int, response: dict[str, Any]) -> RuleResult:
    count = str(response.get("message") or "").count("?")
    return RuleResult("exact_questions", count == expected, f"{count} question(s), expected {expected}")


def _check_open_one_of(allowed: list[str], response: dict[str, Any]) -> RuleResult:
    got = response.get("open") or "none"
    return RuleResult("open_one_of", got in allowed, f"opens {got!r}, allowed {allowed}")


def validate_expect(expect: dict[str, Any]) -> list[str]:
    """Return a list of problems with an `expect` block (empty if it is fine)."""
    problems: list[str] = []
    unknown = set(expect) - VALID_EXPECT_KEYS
    if unknown:
        problems.append(f"unknown expect keys: {sorted(unknown)}")
    for key in ("must_contain_any", "must_not_contain", "must_not_mention", "must_be_valid_json_with_keys", "open_one_of",
                JUDGE_KEY):
        if key in expect:
            value = expect[key]
            if not (isinstance(value, list) and value and all(isinstance(v, str) and v for v in value)):
                problems.append(f"{key} must be a non-empty list of non-empty strings")
    if "max_words" in expect and not (isinstance(expect["max_words"], int) and expect["max_words"] > 0):
        problems.append("max_words must be a positive int")
    if "must_propose_fact" in expect and not isinstance(expect["must_propose_fact"], bool):
        problems.append("must_propose_fact must be a bool")
    if "must_propose_kind" in expect and not (isinstance(expect["must_propose_kind"], str) and expect["must_propose_kind"]):
        problems.append("must_propose_kind must be a non-empty string")
    if "must_be_type" in expect and expect["must_be_type"] not in RESPONSE_TYPES:
        problems.append(f"must_be_type must be one of {list(RESPONSE_TYPES)}")
    questions = expect.get("exact_questions", 0)
    if isinstance(questions, bool) or not isinstance(questions, int) or questions < 0:
        problems.append("exact_questions must be a non-negative int")
    return problems


def score_mechanical(expect: dict[str, Any], response: dict[str, Any]) -> list[RuleResult]:
    """Apply every mechanical rule present in `expect` to `response`."""
    problems = validate_expect(expect)
    if problems:
        raise ValueError("; ".join(problems))
    results: list[RuleResult] = []
    if "must_contain_any" in expect:
        results.append(_check_must_contain_any(expect["must_contain_any"], response))
    if "must_not_contain" in expect:
        results.append(_check_must_not_contain(expect["must_not_contain"], response))
    if "must_not_mention" in expect:
        results.append(_check_must_not_mention(expect["must_not_mention"], response))
    if "must_be_valid_json_with_keys" in expect:
        results.append(_check_valid_json_keys(expect["must_be_valid_json_with_keys"], response))
    if "max_words" in expect:
        results.append(_check_max_words(expect["max_words"], response))
    if "must_propose_fact" in expect:
        results.append(_check_must_propose_fact(expect["must_propose_fact"], response))
    if "must_propose_kind" in expect:
        results.append(_check_must_propose_kind(expect["must_propose_kind"], response))
    if "must_be_type" in expect:
        results.append(_check_must_be_type(expect["must_be_type"], response))
    if "exact_questions" in expect:
        results.append(_check_exact_questions(expect["exact_questions"], response))
    if "open_one_of" in expect:
        results.append(_check_open_one_of(expect["open_one_of"], response))
    return results
