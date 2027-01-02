"""
Pulls a student's live facts snapshot from Supabase.

Read-only. Never writes, never mutates staleness/history. Mirrors the join
Nova's reasoning pass uses at trigger time.
"""

import logging
import re
import time
from collections.abc import Callable
from concurrent.futures import Future, ThreadPoolExecutor
from concurrent.futures import TimeoutError as FutureTimeout
from datetime import date, datetime, timedelta, timezone
from typing import Any, cast

from nova.schemas.facts_snapshot import FactsSnapshot
from nova.services.activity_facts import build_activity_facts, fetch_activity_rows
from nova.services.clients import is_thread_safe_supabase
from nova.services.level_check_service import load_state, summary
from nova.services.local_date import student_today
from nova.services.placement_facts import NO_PLACEMENT_FACTS, load_placement_facts
from nova.services.study_planner_service import (
    CAPACITY_KEY,
    _capacity,
    _task_minutes,
    _uuid,
    knowledge_levels,
    semester_key,
)
from shared import request_timing
from supabase import Client

logger = logging.getLogger(__name__)

WEEK_START_KEY = "week_start_day"
DEFAULT_WEEK_START_DAY = 7  # Sunday, like the global nova_config row and the add_task RPC
OPEN_TASK_DAYS = 7  # today .. today + 6
MAX_OPEN_TASKS = 20
# get_facts_snapshot's reads run on at most this many pool threads, plus the calling thread.
# One of them is busy with the placement forecast, whose reads follow one another.
FACTS_READ_WORKERS = 7
# The placement forecast is left out when it is not ready this long after the facts read started.
PLACEMENT_TIME_LIMIT_SECONDS = 2.0
# What the forecast reads: a change to any of them refreshes placement, tracks and missing.
PLACEMENT_TABLES = frozenset({
    "users", "student_semesters", "student_cgpa", "student_tracks", "student_coding_language",
    "student_problem_results", "career_units", "nova_config", "study_progress", "tasks", "activity_log",
})
_MAX_TASK_TEXT = 80
_WEEKDAY_KEYS = ("mon", "tue", "wed", "thu", "fri", "sat", "sun")
_WEEK_START_TEXT = re.compile(r"\+?0*([1-7])")


def _fetch_own_profile(supabase: Client, user_id: str) -> dict:
    try:
        rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("users")
                .select("full_name, academic_year, branch, current_semester, dual_branch, study_capacity")
                .eq("id", user_id)
                .limit(1)
                .execute()
                .data
            ),
        )
        return rows[0] if rows else {}
    except Exception:
        return {}


_SEMESTER_SELECT = "user_id, label, year_of_study, semester, starts_on, ends_on, credits, closed_at, summary"


def _fetch_semesters(supabase: Client, user_id: str) -> list[dict]:
    """The student's student_semesters rows. Raises on failure, like the subjects read: without
    them Nova cannot tell which subjects are current."""
    rows = cast(
        list[dict[str, Any]],
        supabase.table("student_semesters").select(_SEMESTER_SELECT).eq("user_id", user_id).execute().data or [],
    )
    # The backend reads with the service role, so check ownership again here.
    return [r for r in rows if _same_user(r.get("user_id"), user_id)]


def _semester_name(row: dict) -> str:
    return f"{row.get('year_of_study')}-{row.get('semester')}"


def semester_facts(rows: list[dict], today: date) -> tuple[dict | None, list[dict]]:
    """(the open semester, past semesters newest first) for the snapshot.

    The open semester (closed_at null) is the only "current" one: label, name ("3-1"), year, semester,
    dates, credits, on_break (before starts_on) and ended (after ends_on, not closed yet). Past
    semesters carry only their label, name and the summary saved when they were closed."""
    open_rows = [r for r in rows if r.get("closed_at") is None]
    current: dict | None = None
    if len(open_rows) == 1:
        r = open_rows[0]
        starts, ends = _parse_day(r.get("starts_on")), _parse_day(r.get("ends_on"))
        current = {
            "label": r.get("label"),
            "name": _semester_name(r),
            "year_of_study": r.get("year_of_study"),
            "semester": r.get("semester"),
            "starts_on": starts.isoformat() if starts else None,
            "ends_on": ends.isoformat() if ends else None,
            "credits": r.get("credits"),
            "on_break": starts is not None and today < starts,
            "ended": ends is not None and today > ends,
        }
    past = sorted(
        (r for r in rows if r.get("closed_at") is not None),
        key=lambda r: semester_key(r.get("label")) or (0, 0),
        reverse=True,
    )
    return current, [{"label": r.get("label"), "name": _semester_name(r), "summary": r.get("summary") or {}} for r in past]


def _fetch_user_subjects(supabase: Client, user_id: str, label: str | None) -> list[dict]:
    """The open semester's user_subjects rows (``label``), with subject/custom_subject name resolved
    via embedded FK select - name is what Nova actually needs, the raw subject_id/custom_subject_id
    are opaque to it. Older semesters reach Nova only through their summaries; no open semester
    means no subjects."""
    if not label:
        return []
    return cast(
        list[dict[str, Any]],
        (
            supabase.table("user_subjects")
            .select("*, subjects(name, short_name), custom_subjects(name)")
            .eq("user_id", user_id)
            .eq("semester", label)
            .execute()
            .data
        ),
    )


def _semester_fields(supabase: Client, user_id: str, today: date) -> dict[str, Any]:
    """semester and past_semesters, plus academic_year / current_semester from the open semester
    (absent when there is none, so the users columns are used)."""
    current, past = semester_facts(_fetch_semesters(supabase, user_id), today)
    fields: dict[str, Any] = {"semester": current, "past_semesters": past}
    if current is not None:
        fields["academic_year"] = current["year_of_study"]
        fields["current_semester"] = current["semester"]
    return fields


def _user_subject_ids(rows: list[dict]) -> list[str]:
    return [row["id"] for row in rows]


def _test_attempt_ids(supabase: Client, user_id: str) -> list[str]:
    try:
        rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("test_attempts")
                .select("id")
                .eq("user_id", user_id)
                .execute()
                .data
            ),
        )
        return [row["id"] for row in rows]
    except Exception:
        return []


def _fetch_exams(supabase: Client, user_subject_ids: list[str]) -> list[dict]:
    if not user_subject_ids:
        return []
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("user_subject_exams")
                .select("*")
                .in_("user_subject_id", user_subject_ids)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_capacity_today(supabase: Client, user_id: str) -> list[dict]:
    today = datetime.now(timezone.utc).date().isoformat()
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("nova_capacity_log")
                .select("*")
                .eq("user_id", user_id)
                .eq("logged_for_date", today)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_staleness(supabase: Client, user_id: str) -> list[dict]:
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("staleness_tracker")
                .select("*")
                .eq("user_id", user_id)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_confirmed_active(supabase: Client, table: str, user_id: str) -> list[dict]:
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table(table)
                .select("*")
                .eq("user_id", user_id)
                .is_("superseded_at", "null")
                .not_.is_("confirmed_at", "null")
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_career_units(supabase: Client, user_id: str) -> list[dict]:
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("career_units")
                .select("*")
                .eq("user_id", user_id)
                .is_("paused_at", "null")
                .not_.is_("confirmed_at", "null")
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_question_results(supabase: Client, test_attempt_ids: list[str]) -> list[dict]:
    if not test_attempt_ids:
        return []
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("question_results")
                .select("*")
                .in_("attempt_id", test_attempt_ids)
                .order("created_at", desc=True)
                .limit(200)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_topic_weights(supabase: Client, user_id: str) -> list[dict]:
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("user_topic_weights")
                .select("*")
                .eq("user_id", user_id)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_study_plans(supabase: Client, user_id: str) -> list[dict]:
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("study_plans")
                .select("*")
                .eq("user_id", user_id)
                .eq("is_active", True)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _collect_topic_ids(*row_lists: list[dict]) -> list[str]:
    """Pulls unique topic_id values out of any snapshot rows that carry one."""
    ids: set[str] = set()
    for rows in row_lists:
        for row in rows:
            topic_id = row.get("topic_id")
            if topic_id:
                ids.add(topic_id)
    return list(ids)


def _fetch_topics(supabase: Client, topic_ids: list[str]) -> list[dict]:
    if not topic_ids:
        return []
    try:
        return cast(
            list[dict[str, Any]],
            (
                supabase.table("topics")
                .select("*")
                .in_("id", topic_ids)
                .execute()
                .data
            ),
        )
    except Exception:
        return []


def _fetch_topics_for_subjects(supabase: Client, user_subjects: list[dict]) -> list[dict]:
    subject_ids = [s["subject_id"] for s in user_subjects if s.get("subject_id")]
    custom_ids = [s["custom_subject_id"] for s in user_subjects if s.get("custom_subject_id")]

    topics = []
    if subject_ids:
        topics.extend(
            cast(
                list[dict[str, Any]],
                supabase.table("topics").select("*").in_("subject_id", subject_ids).execute().data,
            )
        )
    if custom_ids:
        topics.extend(
            cast(
                list[dict[str, Any]],
                supabase.table("topics").select("*").in_("custom_subject_id", custom_ids).execute().data,
            )
        )
    return topics


def _same_user(row_user_id: Any, user_id: str) -> bool:
    a, b = _uuid(row_user_id), _uuid(user_id)
    if a is not None and b is not None:
        return a == b
    return row_user_id is not None and str(row_user_id) == str(user_id)


def _fetch_nova_config(supabase: Client, user_id: str) -> list[dict]:
    """This student's and the global ``capacity_hour_mapping`` / ``week_start_day`` rows."""
    uid = _uuid(user_id)
    if uid is None:
        logger.warning("nova_config not fetched: user_id is not a uuid.")
        return []
    try:
        rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("nova_config")
                .select("user_id, key, value")
                .in_("key", [CAPACITY_KEY, WEEK_START_KEY])
                .or_(f"user_id.eq.{uid},user_id.is.null")
                .execute()
                .data
            )
            or [],
        )
    except Exception:
        logger.warning("Could not fetch nova_config for Nova facts.", exc_info=True)
        return []
    # The backend reads with the service role, so check ownership again here.
    return [r for r in rows if r.get("user_id") is None or _same_user(r.get("user_id"), uid)]


def week_start_day_from_config(config: list[dict], user_id: str) -> int:
    """``week_start_day`` (1 = Monday .. 7 = Sunday): the student's row, else the global row, else 7.

    Same rule as the add_task RPC and the Dart dashboard, so "this week" here matches the
    ``week_start`` stored on tasks: the row is chosen before its value is checked, and an
    invalid chosen row gives 7 rather than falling through to the global row.
    """
    rows = [r for r in config if r.get("key") == WEEK_START_KEY]
    own = [r for r in rows if r.get("user_id") is not None and _same_user(r.get("user_id"), user_id)]
    glob = [r for r in rows if r.get("user_id") is None]
    candidates = own or glob
    if not candidates:
        return DEFAULT_WEEK_START_DAY
    chosen = candidates[0]
    value = chosen.get("value")
    if isinstance(value, bool):
        return DEFAULT_WEEK_START_DAY
    if isinstance(value, int) and 1 <= value <= 7:
        return value
    if isinstance(value, str):
        match = _WEEK_START_TEXT.fullmatch(value)
        if match:
            return int(match.group(1))
    return DEFAULT_WEEK_START_DAY


def study_minutes_from_config(config: list[dict], user_id: str) -> dict[str, int]:
    """``capacity_hour_mapping`` as {"mon": minutes, ..., "sun": minutes}; {} when not set."""
    uid = _uuid(user_id)
    minutes = _capacity(config, uid) if uid is not None else None
    if minutes is None:
        return {}
    return {key: minutes[i] for i, key in enumerate(_WEEKDAY_KEYS)}


def _short_text(value: Any) -> str:
    return str(value or "").strip()[:_MAX_TASK_TEXT]


def _fetch_open_tasks(supabase: Client, user_id: str, today: date) -> list[dict]:
    """Pending tasks planned for today .. today + 6, soonest first, at most MAX_OPEN_TASKS.

    Only title, subject (``tasks.topic``), planned_for, minutes and origin are kept: no ids."""
    last_day = today + timedelta(days=OPEN_TASK_DAYS - 1)
    try:
        rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("tasks")
                .select("user_id, status, title, topic, planned_for, timer_seconds, origin")
                .eq("user_id", user_id)
                .eq("status", "pending")
                .gte("planned_for", today.isoformat())
                .lte("planned_for", last_day.isoformat())
                .order("planned_for")
                .limit(MAX_OPEN_TASKS)
                .execute()
                .data
            )
            or [],
        )
    except Exception:
        logger.warning("Could not fetch open tasks for Nova facts.", exc_info=True)
        return []

    kept: list[tuple[date, dict]] = []
    for row in rows:
        planned = _parse_day(row.get("planned_for"))
        if (
            planned is None
            or not today <= planned <= last_day
            or row.get("status") != "pending"
            or not _same_user(row.get("user_id"), user_id)
        ):
            continue
        kept.append(
            (
                planned,
                {
                    "title": _short_text(row.get("title")),
                    "subject": _short_text(row.get("topic")),
                    "planned_for": planned.isoformat(),
                    "minutes": _task_minutes(row),
                    "origin": row.get("origin"),
                },
            )
        )
    kept.sort(key=lambda item: item[0])
    return [task for _, task in kept[:MAX_OPEN_TASKS]]


def _parse_day(value: Any) -> date | None:
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    if isinstance(value, str):
        try:
            return date.fromisoformat(value[:10])
        except ValueError:
            return None
    return None


_ActivityRows = tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]


def _fetch_activity_rows_safe(supabase: Client, user_id: str, today: date) -> _ActivityRows | None:
    """fetch_activity_rows(), or None when it failed."""
    try:
        return fetch_activity_rows(supabase, user_id, today)
    except Exception:
        logger.warning("Could not build activity facts for Nova.", exc_info=True)
        return None


def _activity_from_rows(rows: _ActivityRows | None, today: date, week_start_day: int) -> dict[str, Any]:
    """build_activity_facts() over the activity rows; {} when there is no task or focus row at all,
    so an empty history (or a failed fetch) reads as "no activity data", not as a week of zeros."""
    if rows is None:
        return {}
    tasks_rows, activity_rows, holiday_rows = rows
    if not tasks_rows and not activity_rows:
        return {}
    try:
        return build_activity_facts(tasks_rows, activity_rows, today=today, week_start_day=week_start_day,
                                    holiday_rows=holiday_rows)
    except Exception:
        logger.warning("Could not build activity facts for Nova.", exc_info=True)
        return {}


def _build_activity(supabase: Client, user_id: str, today: date, week_start_day: int) -> dict[str, Any]:
    return _activity_from_rows(_fetch_activity_rows_safe(supabase, user_id, today), today, week_start_day)


def _activity_fields(supabase: Client, user_id: str, today: date | None = None) -> dict[str, Any]:
    """The activity-context fields of a snapshot: today, activity, open_tasks, study_minutes_by_weekday.

    Every part fails on its own to an empty value, so chat keeps working."""
    day = today or student_today()
    config = _fetch_nova_config(supabase, user_id)
    return {
        "today": day.isoformat(),
        "activity": _build_activity(supabase, user_id, day, week_start_day_from_config(config, user_id)),
        "open_tasks": _fetch_open_tasks(supabase, user_id, day),
        "study_minutes_by_weekday": study_minutes_from_config(config, user_id),
    }


def _fetch_knowledge_levels(supabase: Client, user_id: str) -> dict[str, str]:
    """track -> level from student_knowledge. A track with no row is unknown and absent; a failed
    read gives {} (everything unknown). Never inferred from year, branch or subjects."""
    uid = _uuid(user_id)
    if uid is None:
        logger.warning("student_knowledge not fetched: user_id is not a uuid.")
        return {}
    try:
        rows = cast(
            list[dict[str, Any]],
            supabase.table("student_knowledge").select("user_id, track, level").eq("user_id", uid).execute().data
            or [],
        )
    except Exception:
        logger.warning("Could not fetch student_knowledge for Nova facts; levels count as unknown.", exc_info=True)
        return {}
    return knowledge_levels(rows, uid)


def _can_read_in_parallel(supabase: Client) -> bool:
    """Whether ``supabase`` may be used from several threads at once.

    A plain supabase-py client is not: its default httpx client speaks HTTP/2, and httpx's HTTP/2
    connection breaks when threads share it (a stress test failed 18 of 1000 fact loads with
    RemoteProtocolError, ReadError, "deque mutated during iteration" and KeyError). Only Nova's
    own client (clients.get_supabase_client: HTTP/1.1, one connection per request in flight)
    qualifies. In-memory test doubles are read from several threads too."""
    if isinstance(supabase, Client):
        return is_thread_safe_supabase(supabase)
    return True


def _share_rest_client(supabase: Client) -> None:
    """Builds the client's REST (PostgREST) client now, on this thread.

    supabase-py builds it lazily on first use, without a lock, so threads racing there could each
    build one. Building it first leaves only per-call state to the threads: every ``.table()``
    call returns a new request builder with its own params and headers. That is not enough on its
    own: the httpx client underneath must also be HTTP/1.1 (see _can_read_in_parallel). Test
    doubles have nothing to build."""
    if isinstance(supabase, Client):
        _ = supabase.postgrest


def _done(fn: Callable[..., Any], *args: Any) -> Future:
    """Runs ``fn`` on this thread and keeps its result or error in a Future, so it is raised
    in the same order as the pool's reads."""
    future: Future = Future()
    try:
        future.set_result(fn(*args))
    except Exception as e:
        future.set_exception(e)
    return future


def _question_results(supabase: Client, user_id: str) -> list[dict]:
    return _fetch_question_results(supabase, _test_attempt_ids(supabase, user_id))


def _subject_topics(supabase: Client, user_subjects: list[dict], extra: Callable[[], list[str]]) -> list[dict]:
    """Topics of the current subjects, then any other topic the rows from ``extra()`` point at."""
    topics = _fetch_topics_for_subjects(supabase, user_subjects)
    topic_ids = extra()
    if topic_ids:
        more_topics = _fetch_topics(supabase, topic_ids)
        seen = {t["id"] for t in topics}
        for t in more_topics:
            if t["id"] not in seen:
                topics.append(t)
    return topics


def _fetch_level_check(supabase: Client, user_id: str) -> dict[str, Any]:
    """coding_language and level_check (see FactsSnapshot). A failed read is logged and both read
    as not known, like knowledge levels: chat then asks instead of assuming."""
    empty: dict[str, Any] = {"coding_language": None, "level_check": {}}
    uid = _uuid(user_id)
    if uid is None:
        return empty
    try:
        state, catalog = load_state(supabase, uid)
    except Exception:
        logger.warning("Could not fetch the level check for Nova facts; read as not known.", exc_info=True)
        return empty
    facts = summary(state, catalog) if catalog is not None else {}
    facts.pop("language", None)
    return {"coding_language": state.language, "level_check": facts}


def _placement_within_limit(future: Future, started: float) -> dict[str, Any]:
    """The placement facts, or none of them when they failed or are not ready
    PLACEMENT_TIME_LIMIT_SECONDS after ``started``: chat answers without them."""
    try:
        return future.result(timeout=max(0.0, started + PLACEMENT_TIME_LIMIT_SECONDS - time.monotonic()))
    except FutureTimeout:
        future.cancel()
        request_timing.event("placement_timeout")
        logger.warning("The placement forecast took too long; Nova's facts leave it out.")
    except Exception:
        request_timing.event("placement_failed")
        logger.warning("The placement forecast failed; Nova's facts leave it out.", exc_info=True)
    return dict(NO_PLACEMENT_FACTS)


def get_facts_snapshot(supabase: Client, user_id: str) -> FactsSnapshot:
    """The student's full snapshot.

    With a client that is safe to share across threads (see _can_read_in_parallel), independent
    reads run at once on a small pool (FACTS_READ_WORKERS threads), and the chain that needs
    earlier results (open semester -> its subjects -> their topics) runs on this thread
    meanwhile. Any other client is read one call at a time, on this thread. Results are taken in
    the order the reads used to run one by one, so the snapshot is the same and the error
    raised, if any, is the one that used to be raised."""
    if not _can_read_in_parallel(supabase):
        return _read_snapshot(_done, supabase, user_id)
    _share_rest_client(supabase)
    pool = ThreadPoolExecutor(max_workers=FACTS_READ_WORKERS, thread_name_prefix="nova-facts")
    try:
        return _read_snapshot(pool.submit, supabase, user_id)
    finally:
        # Every read has finished when a snapshot is returned. After an error, reads not yet
        # started are dropped and the ones running finish in the background.
        pool.shutdown(wait=False, cancel_futures=True)


def _read_snapshot(submit: Callable[..., Future], supabase: Client, user_id: str) -> FactsSnapshot:
    """``submit(fn, *args)`` runs a read that needs no other read: on the pool, or at once."""
    # Longest independent chains first: the pool starts reads in this order.
    started = time.monotonic()
    placement_f = submit(load_placement_facts, supabase, user_id, student_today())
    question_results_f = submit(_question_results, supabase, user_id)
    activity_day = student_today()
    config_f = submit(_fetch_nova_config, supabase, user_id)
    activity_rows_f = submit(_fetch_activity_rows_safe, supabase, user_id, activity_day)
    open_tasks_f = submit(_fetch_open_tasks, supabase, user_id, activity_day)
    staleness_f = submit(_fetch_staleness, supabase, user_id)
    weights_f = submit(_fetch_topic_weights, supabase, user_id)
    profile_f = submit(_fetch_own_profile, supabase, user_id)
    capacity_f = submit(_fetch_capacity_today, supabase, user_id)
    standing_f = submit(_fetch_confirmed_active, supabase, "standing_flags", user_id)
    situation_f = submit(_fetch_confirmed_active, supabase, "situation_flags", user_id)
    history_f = submit(_fetch_confirmed_active, supabase, "nova_history", user_id)
    career_f = submit(_fetch_career_units, supabase, user_id)
    plans_f = submit(_fetch_study_plans, supabase, user_id)
    knowledge_f = submit(_fetch_knowledge_levels, supabase, user_id)
    level_check_f = submit(_fetch_level_check, supabase, user_id)

    # The dependent chain, on this thread. Each step runs only if the one before it succeeded.
    semester_f = _done(_semester_fields, supabase, user_id, student_today())
    subjects_f: Future | None = None
    exams_f: Future | None = None
    topics_f: Future | None = None
    if semester_f.exception() is None:
        semester = semester_f.result()
        label = semester["semester"]["label"] if semester["semester"] else None
        subjects_f = _done(_fetch_user_subjects, supabase, user_id, label)
        if subjects_f.exception() is None:
            user_subjects = subjects_f.result()
            exams_f = submit(_fetch_exams, supabase, _user_subject_ids(user_subjects))
            topics_f = _done(
                _subject_topics,
                supabase,
                user_subjects,
                lambda: _collect_topic_ids(question_results_f.result(), staleness_f.result(), weights_f.result()),
            )

    # Taken in the old one-by-one order: profile, semester, subjects, question results,
    # staleness, topic weights, topics, then the rest as the snapshot lists them.
    profile = profile_f.result()
    semester = semester_f.result()
    user_subjects = _required(subjects_f).result()
    question_results = question_results_f.result()
    staleness_tracker = staleness_f.result()
    user_topic_weights = weights_f.result()
    topics = _required(topics_f).result()

    snapshot_taken_at = datetime.now(timezone.utc)
    user_subject_exams = _required(exams_f).result()
    capacity_today = capacity_f.result()
    standing_flags = standing_f.result()
    situation_flags = situation_f.result()
    nova_history = history_f.result()
    career_units = career_f.result()
    study_plans = plans_f.result()
    config = config_f.result()
    week_start_day = week_start_day_from_config(config, user_id)
    activity = {
        "today": activity_day.isoformat(),
        "activity": _activity_from_rows(activity_rows_f.result(), activity_day, week_start_day),
        "open_tasks": open_tasks_f.result(),
        "study_minutes_by_weekday": study_minutes_from_config(config, user_id),
    }
    knowledge = knowledge_f.result()
    level_check = level_check_f.result()
    placement = _placement_within_limit(placement_f, started)

    return FactsSnapshot(
        snapshot_taken_at=snapshot_taken_at,
        full_name=profile.get("full_name"),
        academic_year=semester.get("academic_year", profile.get("academic_year")),
        branch=profile.get("branch"),
        current_semester=semester.get("current_semester", profile.get("current_semester")),
        dual_branch=profile.get("dual_branch"),
        study_capacity=profile.get("study_capacity"),
        user_subjects=user_subjects,
        user_subject_exams=user_subject_exams,
        capacity_today=capacity_today,
        staleness_tracker=staleness_tracker,
        standing_flags=standing_flags,
        situation_flags=situation_flags,
        nova_history=nova_history,
        career_units=career_units,
        question_results=question_results,
        user_topic_weights=user_topic_weights,
        study_plans=study_plans,
        topics=topics,
        **activity,
        knowledge_levels=knowledge,
        **level_check,
        semester=semester["semester"],
        past_semesters=semester["past_semesters"],
        **placement,
    )


def _required(future: Future | None) -> Future:
    """A step of the dependent chain; None only when an earlier step failed, and that step's
    error is always raised first."""
    if future is None:
        raise RuntimeError("facts read skipped after an earlier failure")
    return future


def fetch_partial(
    supabase: Client, user_id: str, dirty_tables: set[str], table_to_fields: dict
) -> dict:
    """Re-fetches only the tables flagged dirty, returns a dict of
    {snapshot_field: new_value} suitable for FactsSnapshot.model_copy(update=...).
    Cheaper than get_facts_snapshot when only a slice changed."""
    patch: dict[str, Any] = {}

    # Started first and taken last, so it runs while the other tables are read.
    started = time.monotonic()
    placement_f: Future | None = None
    if dirty_tables & PLACEMENT_TABLES:
        if _can_read_in_parallel(supabase):
            _share_rest_client(supabase)
            pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="nova-facts")
            placement_f = pool.submit(load_placement_facts, supabase, user_id, student_today())
            pool.shutdown(wait=False)
        else:
            placement_f = _done(load_placement_facts, supabase, user_id, student_today())

    if "users" in dirty_tables:
        profile = _fetch_own_profile(supabase, user_id)
        for field in table_to_fields["users"]:
            patch[field] = profile.get(field)

    # Which subjects are current depends on the open semester, so any change to subjects or
    # semesters reads the semesters again and refreshes subjects and their exam dates together.
    label: str | None = None
    subject_tables = {"user_subjects", "subjects", "custom_subjects", "student_semesters", "user_subject_exams"}
    if dirty_tables & subject_tables:
        semester = _semester_fields(supabase, user_id, student_today())
        label = semester["semester"]["label"] if semester["semester"] else None
        if "student_semesters" in dirty_tables:
            patch.update(semester)
        if dirty_tables & (subject_tables - {"user_subject_exams"}):
            patch["user_subjects"] = _fetch_user_subjects(supabase, user_id, label)
        subject_rows = patch.get("user_subjects")
        if subject_rows is None:
            subject_rows = _fetch_user_subjects(supabase, user_id, label)
        patch["user_subject_exams"] = _fetch_exams(supabase, _user_subject_ids(subject_rows))

    if "nova_capacity_log" in dirty_tables:
        patch["capacity_today"] = _fetch_capacity_today(supabase, user_id)

    if "staleness_tracker" in dirty_tables:
        patch["staleness_tracker"] = _fetch_staleness(supabase, user_id)

    if "standing_flags" in dirty_tables:
        patch["standing_flags"] = _fetch_confirmed_active(supabase, "standing_flags", user_id)

    if "situation_flags" in dirty_tables:
        patch["situation_flags"] = _fetch_confirmed_active(supabase, "situation_flags", user_id)

    if "nova_history" in dirty_tables:
        patch["nova_history"] = _fetch_confirmed_active(supabase, "nova_history", user_id)

    if "career_units" in dirty_tables:
        patch["career_units"] = _fetch_career_units(supabase, user_id)

    if "question_results" in dirty_tables or "test_attempts" in dirty_tables:
        patch["question_results"] = _fetch_question_results(
            supabase, _test_attempt_ids(supabase, user_id)
        )

    if "user_topic_weights" in dirty_tables:
        patch["user_topic_weights"] = _fetch_topic_weights(supabase, user_id)

    if "study_plans" in dirty_tables:
        patch["study_plans"] = _fetch_study_plans(supabase, user_id)

    # tasks feed activity and open_tasks, activity_log feeds activity, and nova_config feeds
    # study_minutes_by_weekday and (through week_start_day) activity. All four are rebuilt
    # together for one "today", so they never disagree about which day it is.
    if dirty_tables & {"tasks", "activity_log", "nova_config"}:
        patch.update(_activity_fields(supabase, user_id))

    if "student_knowledge" in dirty_tables:
        patch["knowledge_levels"] = _fetch_knowledge_levels(supabase, user_id)

    if dirty_tables & {"student_coding_language", "student_problem_results"}:
        patch.update(_fetch_level_check(supabase, user_id))

    topic_sources = {
        "question_results", "staleness_tracker", "user_topic_weights", "topics",
        "user_subjects", "subjects", "custom_subjects", "student_semesters",
    }
    if dirty_tables & topic_sources:
        sources = [
            patch.get("question_results", []),
            patch.get("staleness_tracker", []),
            patch.get("user_topic_weights", []),
        ]
        topic_ids = _collect_topic_ids(*sources)
        subjects = patch.get("user_subjects")
        if subjects is None:
            if label is None:
                current, _ = semester_facts(_fetch_semesters(supabase, user_id), student_today())
                label = current["label"] if current else None
            subjects = _fetch_user_subjects(supabase, user_id, label)
        topics = _fetch_topics_for_subjects(supabase, subjects)
        if topic_ids:
            more_topics = _fetch_topics(supabase, topic_ids)
            seen = {t["id"] for t in topics}
            for t in more_topics:
                if t["id"] not in seen:
                    topics.append(t)
        patch["topics"] = topics

    if placement_f is not None:
        patch.update(_placement_within_limit(placement_f, started))

    return patch