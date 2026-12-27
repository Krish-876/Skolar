"""Reads for the level check (rules in level_check, pure).  Read-only: no writes, no LLM.

* :func:`load_catalog` -- two queries: the level check (parts with their problems and topics
  embedded) and the programming and DSA base topics with prerequisites and linked problems.
  The planner, the forecast, the facts and GET /level-check call it only for a student with a
  saved language or a level-check result, so every other student pays nothing.
* :func:`load_student` -- two queries: the student's language and results (for callers that do
  not already embed them in their profile read, as the planner and the forecast do).
* :func:`state_for` -- pure: rows in, :class:`level_check.LevelCheckState` out.
* :func:`summary` -- pure: the state in plain names, for chat and GET /level-check.

The backend reads with the service role, so row-level security does not apply: every query filters
to this student, and the parsers check ``user_id`` again.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from typing import Any, cast

from nova.services.level_check import (
    KNOWN,
    LANGUAGE_NAMES,
    LIKELY,
    NOT_FOR_LANGUAGE,
    Catalog,
    LevelCheckState,
    Result,
    evaluate,
    move_on_check,
    parse_catalog,
    parse_language,
    parse_results,
    topic_view,
    usable,
)

PART_SELECT = (
    "part, position, track, name, minutes, "
    "level_check_problems(id, part, position, title, url, source, tests_topic_id, is_active), "
    "level_check_part_topics(part, study_topic_id, when_passed, when_below_passed)"
)
TOPIC_SELECT = (
    "id, track, name, is_optional, is_active, est_minutes, counter_total, sort_order, why_it_matters, "
    "move_on_check, move_on_check_not_cpp, "
    "study_topic_prereqs!topic_id(prereq_id), "
    "study_resources(id, title, url, kind, language, est_minutes, sort_order, is_active)"
)
# Embedded in a users read (the planner's and the forecast's profile query): no extra query.
PROFILE_EMBED = (
    "student_coding_language(user_id, language), "
    "student_problem_results(user_id, level_check_problem_id, study_resource_id, outcome, recorded_on, created_at)"
)
RESULT_SELECT = "user_id, level_check_problem_id, study_resource_id, outcome, recorded_on, created_at"


def needs_catalog(language: str | None, results: Sequence[Result]) -> bool:
    return language is not None or bool(results)


def load_catalog(supabase: Any) -> Catalog | None:
    parts = cast(list[dict[str, Any]], supabase.table("level_check_parts").select(PART_SELECT).order("position").execute().data or [])
    topics = cast(
        list[dict[str, Any]],
        supabase.table("study_topics")
        .select(TOPIC_SELECT)
        .eq("scope", "base")
        .eq("is_active", True)
        .in_("track", ["programming", "dsa"])
        .eq("study_resources.kind", "practice")
        .order("id")
        .execute()
        .data
        or [],
    )
    return parse_catalog(parts, topics)


def student_from_profile(profile: Mapping[str, Any] | None, user_id: str) -> tuple[str | None, list[Result]]:
    """(language, results) from a users row that embedded :data:`PROFILE_EMBED`."""
    profile = profile or {}
    languages = [r for r in _rows(profile.get("student_coding_language")) if str(r.get("user_id", user_id)) == user_id]
    return parse_language(languages), parse_results(profile.get("student_problem_results"), user_id)


def load_student(supabase: Any, user_id: str) -> tuple[str | None, list[Result]]:
    lang_rows = supabase.table("student_coding_language").select("user_id, language").eq("user_id", user_id).execute().data
    language = parse_language([r for r in lang_rows or [] if str(r.get("user_id")) == user_id])
    rows = (
        supabase.table("student_problem_results")
        .select(RESULT_SELECT)
        .eq("user_id", user_id)
        .order("created_at")
        .execute()
        .data
    )
    return language, parse_results(rows or [], user_id)


def state_for(catalog: Catalog | None, language: str | None, results: Sequence[Result]) -> LevelCheckState:
    return evaluate(catalog, language, results)


def load_state(supabase: Any, user_id: str) -> tuple[LevelCheckState, Catalog | None]:
    language, results = load_student(supabase, user_id)
    catalog = load_catalog(supabase) if needs_catalog(language, results) else None
    return state_for(catalog, language, results), catalog


def _rows(value: Any) -> list[Mapping[str, Any]]:
    if isinstance(value, list):
        return [v for v in value if isinstance(v, Mapping)]
    if isinstance(value, Mapping):
        return [value]
    return []


def summary(state: LevelCheckState, catalog: Catalog | None, *, with_ids: bool = False) -> dict[str, Any]:
    """The state in names.  ``with_ids`` adds ids and links (GET /level-check); chat gets names only."""
    out: dict[str, Any] = {"language": state.language}
    if catalog is None:
        return out
    names = {tid: t.name for tid, t in catalog.topics.items()}

    def topic_entry(tid: str) -> Any:
        return {"id": tid, "name": names.get(tid, "Study topic")} if with_ids else names.get(tid, "Study topic")

    def order(tid: str) -> tuple[str, str]:
        t = catalog.topics.get(tid)
        return (t.track if t else "", tid)

    out["parts"] = {p.part: p.status for p in state.parts}
    out["next_part"] = state.next_part
    out["ended"] = state.ended
    out["known"] = [topic_entry(t) for t in sorted(state.ids(KNOWN), key=order)]
    likely = []
    for tid in sorted(state.ids(LIKELY), key=order):
        problem = state.standings[tid].confirm
        entry: dict[str, Any] = {"topic": names.get(tid, "Study topic"),
                                 "confirm_with": problem.title if problem else None}
        if with_ids:
            entry.update({"id": tid, "problem_id": problem.id if problem else None,
                          "url": problem.url if problem else None,
                          "minutes": problem.est_minutes if problem else None})
        likely.append(entry)
    out["likely_known"] = likely
    out["not_for_language"] = [topic_entry(t) for t in sorted(state.ids(NOT_FOR_LANGUAGE), key=order)]
    if with_ids:
        out["failed"] = sorted(state.failed_topics)
        out["unconfirmable"] = list(state.unconfirmable)
        out["end_reason"] = state.end_reason
    return out


def topic_details(state: LevelCheckState, catalog: Catalog) -> list[dict[str, Any]]:
    """Per topic, for this student's language: minutes, problem count, move-on check and which
    linked problems are usable (GET /level-check, for the topic screen)."""
    out = []
    lang = state.language
    for tid, t in sorted(catalog.topics.items(), key=lambda kv: (kv[1].track, kv[0])):
        practice = catalog.practice.get(tid, ())
        minutes, counter = topic_view(t, practice, lang)
        standing = state.standings.get(tid)
        out.append({
            "id": tid,
            "name": t.name,
            "track": t.track,
            "standing": standing.kind if standing else None,
            "minutes": minutes,
            "problem_count": counter,
            "move_on_check": move_on_check(t, lang),
            "usable_problem_ids": [p.id for p in practice if usable(p, lang)],
            "confirm_problem_id": standing.confirm.id if standing and standing.confirm else None,
        })
    return out


def language_name(language: str | None) -> str | None:
    return LANGUAGE_NAMES.get(language or "")
