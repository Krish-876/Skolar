"""The level check and the student's coding language: what each programming and DSA topic is for
this student (known, likely known, not for their language, or learnt normally).

Pure Python: no database, network, LLM or clock.  The rules are written down in
docs/curriculum/programming-and-dsa.md ("Level check", "Problem kinds", "Language"); the content
comes from supabase/migrations/20270103090000_level_check.sql and the student's rows
(student_coding_language, student_problem_results) are read by level_check_service.

RULES
-----
1. Language.  None (never asked) changes nothing.  'cpp' changes nothing either: every link is
   written for C++.  Any other language: a topic whose "why it matters" note starts with
   "C++ only." is not for this language, and a linked problem stored as 'cpp' is not usable, so
   it leaves the topic's problem count and its minutes leave the topic's minutes
   (:func:`topic_view`).
2. A level-check problem's result is its row (one per problem per student; if several reach
   here, the newest).  A part is untried (no result), in progress (some), passed (every problem
   solved alone) or failed (every problem answered, not all alone).
3. A topic the check tested is known when every active problem that tests it was solved alone,
   in any part.  A topic with a problem answered but not solved alone is failed: it gets no
   standing at all, whatever rule 4 to 6 say (applied last, before rule 7), except where rule 6b
   proves it.
4. A passed part: its other must-have topics (``when_passed`` likely_known) are likely known.
5. A part tried but not passed: the must-have prerequisites of its known topics, in the same part,
   directly or through other topics of that part, are likely known.
6. Below the highest passed DSA part: every UNTRIED DSA part gets its ``when_below_passed``
   standing (known, likely known, or none).  Known wins over likely.
6b. Any DSA level-check problem solved alone proves programming, even when its part was failed or
   is unfinished, and even over the programming part's own results: every programming topic gets
   its ``when_below_passed`` standing (P1 to P10 and P12 known, P13 likely known, P11 none), D1
   ("Your first LeetCode problems", :data:`FIRST_LEETCODE_TOPIC`) is known too, and those topics
   are no longer failed.
7. Rule 1's C++-only topics are not for the language, whatever their standing.
8. Confirming.  A likely known topic is confirmed by its hardest usable linked problem
   (:func:`hardest`: most minutes, then the later one) and by no other.  That problem's result is
   the newest one recorded on the first day it was answered (later days are not a fresh test):
   alone makes the topic known; needed help or could not solve leaves it learnt normally; no result
   keeps it likely known, to be planned as that one problem.  A likely known topic with no usable
   linked problem cannot be confirmed and is learnt normally (``unconfirmable``).
9. Order (:func:`next_part`).  A part in progress is carried on.  Otherwise, from the part
   answered last: passed -> the part above, unless it is the top or already answered (the check
   has ended); failed -> the part below, unless this is programming or the part below was already
   answered (ended), or the part below is programming and rule 6b already proved it (ended:
   ``programming_proved``).  With no result, the student picks where to start.
10. Once the student has any level-check result, it decides for programming and DSA: the level
   they stated for those tracks (student_knowledge) is not used (:data:`CHECK_TRACKS`).
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from datetime import date
from typing import Any

LANGUAGES: tuple[str, ...] = ("cpp", "java", "python", "other")
CPP = "cpp"
LANGUAGE_NAMES = {"cpp": "C++", "java": "Java", "python": "Python", "other": "another language"}
OUTCOMES: tuple[str, ...] = ("alone", "with_help", "could_not")
ALONE = "alone"
PARTS: tuple[str, ...] = ("programming", "dsa_basics", "dsa_patterns", "dsa_hard")
CHECK_TRACKS: tuple[str, ...] = ("programming", "dsa")
CPP_ONLY_MARK = "C++ only."

# D1, "Your first LeetCode problems" (fixed id from 20270101090000): known once any DSA level-check
# problem is solved alone (rule 6b).  No level-check column says so, hence the id.
FIRST_LEETCODE_TOPIC = "b0d5a000-0000-4000-8000-000000001001"

KNOWN = "known"
LIKELY = "likely_known"
NOT_FOR_LANGUAGE = "not_for_language"

UNTRIED, IN_PROGRESS, PASSED, FAILED = "untried", "in_progress", "passed", "failed"


# --------------------------------------------------------------------------- #
# Content and student rows
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class Part:
    id: str
    position: int
    track: str
    name: str
    minutes: int


@dataclass(frozen=True)
class CheckProblem:
    id: str
    part: str
    position: int
    title: str
    url: str
    source: str
    topic_id: str


@dataclass(frozen=True)
class PartTopic:
    part: str
    topic_id: str
    when_passed: str  # known | likely_known
    when_below_passed: str | None  # known | likely_known | None (learnt normally)


@dataclass(frozen=True)
class Practice:
    """A linked problem of a topic (a 'practice' study_resources row)."""

    id: str
    topic_id: str
    title: str
    url: str
    language: str | None  # None = any language
    est_minutes: int | None
    sort_order: int


@dataclass(frozen=True)
class CatalogTopic:
    id: str
    track: str
    name: str
    must: bool
    prereqs: tuple[str, ...]
    cpp_only: bool
    est_minutes: int
    counter_total: int | None
    move_on_check: str | None = None
    move_on_check_not_cpp: str | None = None


@dataclass(frozen=True)
class Catalog:
    parts: tuple[Part, ...]
    problems: tuple[CheckProblem, ...]
    part_topics: tuple[PartTopic, ...]
    topics: Mapping[str, CatalogTopic]
    practice: Mapping[str, tuple[Practice, ...]]  # topic id -> its linked problems, in order


@dataclass(frozen=True)
class Result:
    outcome: str
    recorded_on: date
    created_at: str  # ISO timestamp; only used to order rows
    level_check_problem_id: str | None = None
    resource_id: str | None = None


# --------------------------------------------------------------------------- #
# Output
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class Standing:
    topic_id: str
    kind: str  # known | likely_known | not_for_language
    # level_check | part_passed | below_passed | dsa_solved_alone | prerequisite_of_known | confirmed | cpp_only
    reason: str
    confirm: Practice | None = None  # likely_known only: the one problem that confirms it


@dataclass(frozen=True)
class PartState:
    part: str
    status: str  # untried | in_progress | passed | failed
    answered: int
    total: int


@dataclass(frozen=True)
class LevelCheckState:
    language: str | None
    parts: tuple[PartState, ...] = ()
    next_part: str | None = None
    ended: bool = False
    # passed_top | failed_programming | failed_above_passed | top_answered | below_answered | programming_proved
    end_reason: str | None = None
    standings: Mapping[str, Standing] = field(default_factory=dict)
    failed_topics: frozenset[str] = frozenset()
    unconfirmable: tuple[str, ...] = ()  # likely known topics with no usable problem: learnt normally
    confirm_failed: tuple[str, ...] = ()  # likely known topics whose confirming problem was not solved alone
    has_results: bool = False  # any level-check result: the check decides for CHECK_TRACKS (rule 10)

    def ids(self, kind: str) -> set[str]:
        return {t for t, s in self.standings.items() if s.kind == kind}

    @property
    def active(self) -> bool:
        """Anything here can change a plan or a forecast (rule 10 included)."""
        return bool(self.standings) or self.has_results or (self.language not in (None, CPP))


EMPTY = LevelCheckState(language=None)


# --------------------------------------------------------------------------- #
# Language
# --------------------------------------------------------------------------- #


def usable(problem: Practice, language: str | None) -> bool:
    """Rule 1: with no language or C++, every problem; otherwise only problems for any language or
    for this one."""
    if language in (None, CPP):
        return True
    return problem.language is None or problem.language == language


def topic_view(topic: CatalogTopic, practice: Sequence[Practice], language: str | None) -> tuple[int, int | None]:
    """(est_minutes, counter_total) for this language (rule 1).  Unchanged for None and C++."""
    if language in (None, CPP):
        return topic.est_minutes, topic.counter_total
    dropped = [p for p in practice if not usable(p, language)]
    if not dropped:
        return topic.est_minutes, topic.counter_total
    minutes = max(1, topic.est_minutes - sum(p.est_minutes or 0 for p in dropped))
    counter = (topic.counter_total or 0) - len(dropped)
    return minutes, counter if counter > 0 else None


def move_on_check(topic: CatalogTopic, language: str | None) -> str | None:
    """The move-on check this student sees: the not-C++ one when they code in another language."""
    if language not in (None, CPP) and topic.move_on_check_not_cpp:
        return topic.move_on_check_not_cpp
    return topic.move_on_check


def hardest(practice: Sequence[Practice], language: str | None) -> Practice | None:
    """Rule 8: the usable problem with the most minutes; of two with the same minutes, the later."""
    options = [p for p in practice if usable(p, language)]
    if not options:
        return None
    return max(options, key=lambda p: (p.est_minutes or 0, p.sort_order, p.id))


# --------------------------------------------------------------------------- #
# Rules
# --------------------------------------------------------------------------- #


def _check_results(results: Iterable[Result]) -> dict[str, str]:
    """Rule 2: problem id -> outcome (the newest row of each problem)."""
    newest: dict[str, Result] = {}
    for r in results:
        pid = r.level_check_problem_id
        if pid is None or r.outcome not in OUTCOMES:
            continue
        if pid not in newest or r.created_at > newest[pid].created_at:
            newest[pid] = r
    return {pid: r.outcome for pid, r in newest.items()}


def first_day_result(results: Iterable[Result], resource_id: str) -> str | None:
    """Rule 8: the newest outcome recorded on the first day this linked problem was answered."""
    rows = [r for r in results if r.resource_id == resource_id and r.outcome in OUTCOMES]
    if not rows:
        return None
    first = min(r.recorded_on for r in rows)
    return max((r for r in rows if r.recorded_on == first), key=lambda r: r.created_at).outcome


def part_states(catalog: Catalog, outcomes: Mapping[str, str]) -> tuple[PartState, ...]:
    out = []
    for part in sorted(catalog.parts, key=lambda p: p.position):
        problems = [p for p in catalog.problems if p.part == part.id]
        answered = [p for p in problems if p.id in outcomes]
        if not answered:
            status = UNTRIED
        elif len(answered) < len(problems):
            status = IN_PROGRESS
        elif all(outcomes[p.id] == ALONE for p in problems):
            status = PASSED
        else:
            status = FAILED
        out.append(PartState(part.id, status, len(answered), len(problems)))
    return tuple(out)


def dsa_solved_alone(catalog: Catalog, outcomes: Mapping[str, str]) -> bool:
    """Rule 6b: any DSA level-check problem solved alone."""
    return any(p.part != "programming" and outcomes.get(p.id) == ALONE for p in catalog.problems)


def next_part(
    catalog: Catalog, states: Sequence[PartState], results: Iterable[Result], programming_proved: bool = False
) -> tuple[str | None, bool, str | None]:
    """Rule 9: (part to offer, ended, why it ended)."""
    order = [s.part for s in states]
    by_part = {s.part: s for s in states}
    in_progress = [s.part for s in states if s.status == IN_PROGRESS]
    part_of = {p.id: p.part for p in catalog.problems}
    last_at: dict[str, str] = {}
    for r in results:
        part = part_of.get(r.level_check_problem_id or "")
        if part is not None and r.created_at > last_at.get(part, ""):
            last_at[part] = r.created_at
    if in_progress:
        return max(in_progress, key=lambda p: last_at.get(p, "")), False, None
    answered = [s.part for s in states if s.status in (PASSED, FAILED)]
    if not answered:
        return None, False, None
    last = max(answered, key=lambda p: (last_at.get(p, ""), order.index(p)))
    i = order.index(last)
    if by_part[last].status == PASSED:
        if i == len(order) - 1:
            return None, True, "passed_top"
        above = order[i + 1]
        if by_part[above].status == UNTRIED:
            return above, False, None
        return None, True, "failed_above_passed" if by_part[above].status == FAILED else "top_answered"
    if i == 0:
        return None, True, "failed_programming"
    below = order[i - 1]
    if below == "programming" and programming_proved:
        return None, True, "programming_proved"
    if by_part[below].status == UNTRIED:
        return below, False, None
    return None, True, "failed_above_passed" if by_part[below].status == PASSED else "below_answered"


def evaluate(catalog: Catalog | None, language: str | None, results: Sequence[Result]) -> LevelCheckState:
    """Every rule above.  With no catalog (nothing to apply), the empty state for ``language``."""
    language = language if language in LANGUAGES else None
    if catalog is None:
        return LevelCheckState(language=language)
    topics = catalog.topics
    outcomes = _check_results(results)
    has_results = bool(outcomes)
    states = part_states(catalog, outcomes)
    status = {s.part: s.status for s in states}
    order = [s.part for s in states]

    tested: dict[str, list[CheckProblem]] = {}
    for p in catalog.problems:
        if p.topic_id in topics:
            tested.setdefault(p.topic_id, []).append(p)
    known: dict[str, str] = {}  # topic -> reason
    failed: set[str] = set()
    for tid, problems in tested.items():
        if all(outcomes.get(p.id) == ALONE for p in problems):
            known[tid] = "level_check"
        if any(p.id in outcomes and outcomes[p.id] != ALONE for p in problems):
            failed.add(tid)

    likely: dict[str, str] = {}
    part_members: dict[str, list[PartTopic]] = {}
    for pt in catalog.part_topics:
        if pt.topic_id in topics and topics[pt.topic_id].must:
            part_members.setdefault(pt.part, []).append(pt)

    for part in order:
        members = part_members.get(part, [])
        if status[part] == PASSED:  # rule 4
            for pt in members:
                if pt.when_passed == LIKELY:
                    likely.setdefault(pt.topic_id, "part_passed")
        elif status[part] in (FAILED, IN_PROGRESS):  # rule 5
            in_part = {pt.topic_id for pt in members}
            stack = [t for t in known if t in in_part]
            seen: set[str] = set()
            while stack:
                tid = stack.pop()
                for pre in topics[tid].prereqs:
                    if pre in in_part and pre not in seen:
                        seen.add(pre)
                        likely.setdefault(pre, "prerequisite_of_known")
                        stack.append(pre)

    passed_dsa = [i for i, part in enumerate(order) if part != "programming" and status[part] == PASSED]
    if passed_dsa:  # rule 6
        top = max(passed_dsa)
        for part in order[:top]:
            if part == "programming" or status[part] != UNTRIED:  # programming: rule 6b
                continue
            for pt in part_members.get(part, []):
                if pt.when_below_passed == KNOWN:
                    known.setdefault(pt.topic_id, "below_passed")
                elif pt.when_below_passed == LIKELY:
                    likely.setdefault(pt.topic_id, "below_passed")

    proved: set[str] = set()
    programming_proved = dsa_solved_alone(catalog, outcomes)
    if programming_proved:  # rule 6b
        for pt in part_members.get("programming", []):
            if pt.when_below_passed == KNOWN:
                known[pt.topic_id] = known.get(pt.topic_id, "dsa_solved_alone")
                likely.pop(pt.topic_id, None)
                proved.add(pt.topic_id)
            elif pt.when_below_passed == LIKELY:
                if pt.topic_id not in known:
                    likely[pt.topic_id] = likely.get(pt.topic_id, "dsa_solved_alone")
                proved.add(pt.topic_id)
        if FIRST_LEETCODE_TOPIC in topics:
            known[FIRST_LEETCODE_TOPIC] = known.get(FIRST_LEETCODE_TOPIC, "dsa_solved_alone")
            likely.pop(FIRST_LEETCODE_TOPIC, None)
            proved.add(FIRST_LEETCODE_TOPIC)
    failed -= proved

    standings: dict[str, Standing] = {}
    for tid, reason in known.items():
        standings[tid] = Standing(tid, KNOWN, reason)
    for tid, reason in likely.items():
        if tid not in standings:
            standings[tid] = Standing(tid, LIKELY, reason)
    for tid in failed:  # rule 3, last
        standings.pop(tid, None)
    if language not in (None, CPP):  # rule 7
        for tid, t in topics.items():
            if t.cpp_only:
                standings[tid] = Standing(tid, NOT_FOR_LANGUAGE, "cpp_only")

    unconfirmable: list[str] = []
    confirm_failed: list[str] = []
    for tid, s in sorted(standings.items()):  # rule 8
        if s.kind != LIKELY:
            continue
        problem = hardest(catalog.practice.get(tid, ()), language)
        if problem is None:
            del standings[tid]
            unconfirmable.append(tid)
            continue
        outcome = first_day_result(results, problem.id)
        if outcome == ALONE:
            standings[tid] = Standing(tid, KNOWN, "confirmed")
        elif outcome is not None:
            del standings[tid]
            confirm_failed.append(tid)
        else:
            standings[tid] = Standing(tid, LIKELY, s.reason, problem)

    nxt, ended, why = next_part(catalog, states, results, programming_proved)
    return LevelCheckState(
        language=language,
        parts=states,
        next_part=nxt,
        ended=ended,
        end_reason=why,
        standings=standings,
        failed_topics=frozenset(failed),
        unconfirmable=tuple(unconfirmable),
        confirm_failed=tuple(confirm_failed),
        has_results=has_results,
    )


# --------------------------------------------------------------------------- #
# Parsing rows (pure; the reads are in level_check_service)
# --------------------------------------------------------------------------- #


_UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")


def _id(value: Any) -> str | None:
    s = str(value).strip().lower() if isinstance(value, str) else None
    return s if s and _UUID.match(s) else None


def _int(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str) and value.strip().lstrip("-").isdigit():
        return int(value)
    return None


def _date(value: Any) -> date | None:
    if isinstance(value, date):
        return value
    if isinstance(value, str):
        try:
            return date.fromisoformat(value[:10])
        except ValueError:
            return None
    return None


def _many(value: Any) -> list[Mapping[str, Any]]:
    """An embedded relation: a list, one object (one-to-one) or nothing."""
    if isinstance(value, list):
        return [v for v in value if isinstance(v, Mapping)]
    if isinstance(value, Mapping):
        return [value]
    return []


def parse_catalog(part_rows: Sequence[Mapping[str, Any]], topic_rows: Sequence[Mapping[str, Any]]) -> Catalog | None:
    """Catalog from the two catalog queries (see level_check_service).  None without any part."""
    topics: dict[str, CatalogTopic] = {}
    practice: dict[str, tuple[Practice, ...]] = {}
    for row in topic_rows:
        tid = _id(row.get("id"))
        track = row.get("track")
        if tid is None or row.get("is_active") is not True or track not in CHECK_TRACKS:
            continue
        prereqs = tuple(sorted({p for p in (_id(link.get("prereq_id")) for link in _many(row.get("study_topic_prereqs"))) if p and p != tid}))
        why = row.get("why_it_matters")
        total = _int(row.get("counter_total"))
        topics[tid] = CatalogTopic(
            id=tid,
            track=str(track),
            name=str(row.get("name") or "").strip() or "Study topic",
            must=row.get("is_optional") is not True,
            prereqs=prereqs,
            cpp_only=isinstance(why, str) and why.startswith(CPP_ONLY_MARK),
            est_minutes=min(6000, max(1, _int(row.get("est_minutes")) or 1)),
            counter_total=total if total is not None and total > 0 else None,
            move_on_check=row.get("move_on_check") if isinstance(row.get("move_on_check"), str) else None,
            move_on_check_not_cpp=(
                row.get("move_on_check_not_cpp") if isinstance(row.get("move_on_check_not_cpp"), str) else None
            ),
        )
        items = []
        for r in _many(row.get("study_resources")):
            rid = _id(r.get("id"))
            if rid is None or r.get("kind") != "practice" or r.get("is_active") is False or not r.get("url"):
                continue
            lang = r.get("language")
            items.append(Practice(
                id=rid,
                topic_id=tid,
                title=str(r.get("title") or "").strip() or "Problem",
                url=str(r.get("url")),
                language=lang if isinstance(lang, str) and lang.strip() else None,
                est_minutes=_int(r.get("est_minutes")),
                sort_order=_int(r.get("sort_order")) or 0,
            ))
        practice[tid] = tuple(sorted(items, key=lambda p: (p.sort_order, p.id)))

    parts: list[Part] = []
    problems: list[CheckProblem] = []
    part_topics: list[PartTopic] = []
    for row in part_rows:
        part = row.get("part")
        position = _int(row.get("position"))
        if part not in PARTS or position is None or row.get("track") not in CHECK_TRACKS:
            continue
        parts.append(Part(str(part), position, str(row.get("track")), str(row.get("name") or part), _int(row.get("minutes")) or 0))
        for p in _many(row.get("level_check_problems")):
            pid, topic = _id(p.get("id")), _id(p.get("tests_topic_id"))
            if pid is None or topic is None or p.get("is_active") is False:
                continue
            problems.append(CheckProblem(pid, str(part), _int(p.get("position")) or 0, str(p.get("title") or ""),
                                         str(p.get("url") or ""), str(p.get("source") or ""), topic))
        for pt in _many(row.get("level_check_part_topics")):
            topic = _id(pt.get("study_topic_id"))
            when = pt.get("when_passed")
            below = pt.get("when_below_passed")
            if topic is None or when not in (KNOWN, LIKELY):
                continue
            part_topics.append(PartTopic(str(part), topic, str(when), str(below) if below in (KNOWN, LIKELY) else None))
    if not parts:
        return None
    return Catalog(
        parts=tuple(sorted(parts, key=lambda p: p.position)),
        problems=tuple(sorted(problems, key=lambda p: (p.part, p.position))),
        part_topics=tuple(part_topics),
        topics=topics,
        practice=practice,
    )


def parse_language(value: Any) -> str | None:
    """The language from a student_coding_language row (or an embedded one-to-one object)."""
    for row in _many(value):
        lang = row.get("language")
        if lang in LANGUAGES:
            return str(lang)
    return None


def parse_results(rows: Any, user_id: str | None = None) -> list[Result]:
    """student_problem_results rows of this student (``user_id`` None: rows already filtered)."""
    out = []
    for r in _many(rows):
        if user_id is not None and _id(r.get("user_id")) != user_id:
            continue
        day = _date(r.get("recorded_on"))
        if day is None or r.get("outcome") not in OUTCOMES:
            continue
        lc, res = _id(r.get("level_check_problem_id")), _id(r.get("study_resource_id"))
        if (lc is None) == (res is None):
            continue
        out.append(Result(str(r.get("outcome")), day, str(r.get("created_at") or ""), lc, res))
    return out
