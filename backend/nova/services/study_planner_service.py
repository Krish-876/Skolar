"""Weekly study plan: choose a student's topics, plan them with the placement planner, save the result.

No LLM: every decision below is a fixed rule. The module has three layers:

* :func:`load_plan_data` -- the only reads. Five queries when every table fits in one page
  (users with embedded tracks / subjects / exams, nova_config, study_topics with embedded
  prerequisites and progress, tasks, activity_log); a table above one page costs one more query
  per page. Nothing is queried per topic.
* :func:`build_week_plan` -- pure: raw rows in, plan out. No database, clock or network.
* :func:`save_week_plan` -- the only writes: one ``nova_why_log`` row, then ``apply_study_plan``.

The backend reads with the service role, so RLS does not apply: every query filters to what this
student may read, and :func:`build_week_plan` checks ownership again on every row it uses.

RULES
-----
Topics: active, and readable by this student: own student topics, base topics and own-campus
college topics. A topic with a subject needs that subject enrolled, whatever its scope (see
:func:`enrolled_subjects`: the subjects of the student's open ``student_semesters`` row once it has started, plus any subject of an older semester
with an exam today or later; before the open semester's ``starts_on`` the student is on break and
no subject of it is planned, while goals, deadlines and track topics continue). One exception: the
student's own topic with a ``target_date`` today or later is planned even when its subject is not
enrolled, because the student set that date. Topics without a subject need no enrolment. A topic with a ``track`` also needs that track in ``student_tracks``, not paused. Done and skipped topics are left out, and so are topics whose matching exam is before
today, unless the student set a ``target_date``. A prerequisite that is not planned (done,
skipped, unreadable, not enrolled) counts as met. Prerequisite cycles are broken, never fatal:
only the links between topics of one cycle are dropped; links from topics outside it stay.

Exam dates: a subject's dates come from all of its enrolled ``user_subjects`` rows (a subject can be
enrolled this semester, as a retake, and with an exam still ahead in an older one). Per
``exam_type`` the earliest date from today on counts; when every date of that type has passed, the
latest one. The open semester's row (else the newest) gives the task's ``user_subject_id`` and the
subject's name.

Deadline: ``target_date``; else the day before the matching exam (same subject, same
``exam_type``), or today when that day is already past; else the last day of ``target_week``
counted from the track's ``started_on`` (ignored with a ``target_week_ignored`` warning when that
day is not a real date); else none.

Plan: ``placement_planner.replan_missed`` over the next 7 days, with weekday minutes from
``nova_config.capacity_hour_mapping`` (stored 1 = Monday, the planner uses 0 = Monday). Fixed:
the student's pending tasks, the pending nova tasks planned for today, and one block for today
covering what is already used up: ``max(focused today, today's minutes - minutes left before
23:00)``. The block is removed from the output.

Ids: a planned piece reuses the id of a pending nova task for the same topic: first one planned
on the same day, then an overdue one (latest first), then any other. A task is reused only when its
new timer is the same or shorter: a phone may hold an offline completion of the old timer, and
complete_task refuses a session shorter than the current timer. Other pieces get
``uuid5(user, request_id, position)``, skipping any id already seen, so a repeated request maps to
the same ids and changes nothing. A task not reused is left as it is: overdue ones stay pending
(until apply_study_plan marks them missed), future ones in the week are dropped. Done, dropped and
missed ids are never sent.

Weekly goal minimums: the student's ``career_units`` rows with ``weekly_minutes`` set that are
confirmed and not paused, embedded in the profile read (so no extra query, and only this student's
rows). A paused goal reserves no time. With no goals the plan is exactly as above. Goal time is
reserved before topics are planned (see :func:`reserve_goal_time`): per calendar week (Monday to
Sunday), ``weekly_minutes`` minus the focused minutes on the goal's tasks that week, spread over the
remaining study days in 15-minute steps (blocks of at least 25 minutes where possible), never more
than a day's minutes left after the student's tasks. Today's pending goal tasks are frozen and count,
so nothing is reserved twice. Reserved blocks are fixed tasks to the planner, so they count in the
status. Goal tasks are Nova tasks with ``study_topic_id`` null and ``title`` = ``topic`` = the goal's
title; a goal is matched to its tasks and focused time by title (trimmed, ignoring case), so renaming
a goal resets the current week's count. A block reuses the id of a pending task of the same goal on
the same day when its timer stays the same or gets shorter; otherwise ``uuid5(user, request_id,
goal, day)``. A minimum that does not fit is reported (``goal_minimum_short``); when the plan is
infeasible and :func:`evaluate` proves it works without the reserved blocks, the option
``pause_goal_minimums`` is offered. A minimum is never removed by the planner.

Latest safe start (``start_by`` in the response, never saved): when the plan is on_track and has
hard-dated work, the latest day the student can start dated topics, doing none before it, and the
planner still returns on_track (see :func:`start_by`). Hard dates only, judged on
``dated_prerequisites(hard_view(topics))`` with every topic kept. Waiting is modelled by in-memory
blocks that fill each earlier day; the student's tasks, today's frozen tasks and goal blocks stay.
``limited_by`` is the earliest hard date missed or at risk when starting a day later. Computing it
changes nothing in the plan, ids, payload or status.

Knowledge levels: only topics with ``stage = 'interview'`` are affected; a NULL stage plans exactly
as above. See :func:`apply_knowledge`. When an interview topic that could be planned is loaded (one
without a track, or in a track the student started and has not paused), two more reads run:
``student_knowledge`` (the student's level per track; no row = unknown) and the interview topics'
prerequisites that the topics query did not return. A failed read fails the request like the other
reads, so nothing is saved (chat and today's plan treat a failed level read as unknown instead). Held
topics are reported in ``knowledge_gaps``. A plan made from those reads is saved with
``apply_study_plan_checked``, which applies it only if the levels are still the ones read (see
:func:`levels_used`); a level that changed meanwhile is a PlanConflictError and nothing is saved.
Track topics are written with the track's name ("Operating Systems"), never its id.

Level check and coding language: the profile read embeds the student's student_coding_language
row and student_problem_results rows (no extra query). Only when the student has a saved language
or any result are two more reads made (level_check_service.load_catalog), and only when that
changes something (a language other than C++, or a result) do the rules of
:func:`level_check_state` apply; otherwise the plan is exactly what it was before. Known and
not-for-language topics are not planned; a likely known topic is planned as its one confirming
problem. The response then carries ``level_check``.

Concurrency: :func:`plan_week` holds a per-user lock from loading to saving, so two requests of one
student never both plan from the same tasks. The lock lives in this process only: with several
server processes or machines, two requests of one student can still overlap (apply_study_plan then
still applies each plan whole, but may save two sets).
"""

from __future__ import annotations

import logging
import math
import re
import threading
import uuid
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from datetime import date, datetime, time, timedelta, timezone
from typing import Any, cast

from nova.services.knowledge_tracks import track_name, track_short_name
from nova.services.level_check import (
    CHECK_TRACKS,
    KNOWN,
    LIKELY,
    NOT_FOR_LANGUAGE,
    Catalog,
    LevelCheckState,
    topic_view,
)
from nova.services.level_check import evaluate as evaluate_level_check
from nova.services.level_check_service import PROFILE_EMBED, load_catalog, needs_catalog, student_from_profile
from nova.services.placement_planner import (
    DEFAULT_CONFIG,
    ExistingTask,
    PlacementPlan,
    PlannedTask,
    PlannerInput,
    PlannerValidationError,
    Topic,
    estimate_pace,
    remaining_minutes,
    replan_missed,
)

logger = logging.getLogger(__name__)

HORIZON_DAYS = 7  # today .. today + 6, the planner's default horizon
DAY_END = time(23, 0)  # no new work is planned after this local time
MAX_DAY_MINUTES = 720  # same cap as the app's study-hours screen
MINUTE_STEP = 15  # the app's step for study minutes
MAX_DATE_SHIFT_DAYS = 60
SMALL_PIECE_MINUTES = 25  # a piece under this is merged into a neighbouring piece of its topic
MERGED_PIECE_MAX = 75  # ... as long as the merged piece is at most this long
MAX_OPTIONAL_TRIES = 25
MAX_PLAN_TASKS = 100  # apply_study_plan refuses more
OVERDUE_MISSED_AFTER_DAYS = 7  # apply_study_plan marks older unlisted pending nova tasks missed
MAX_CLOCK_SKEW_DAYS = 1
PLAN_LOCK_TIMEOUT_SECONDS = 60.0  # a request that waits longer for the student's other plan gets a 409
PAGE_SIZE = 1000
FOCUS_FLOOR_SECONDS = 60
CAPACITY_KEY = "capacity_hour_mapping"
FOCUS_MIN_KEY = "focus_min_duration_seconds"
ELAPSED_BLOCK_ID = "__elapsed_today__"
LEVELS_CHANGED_CODE = "SP003"  # apply_study_plan_checked: a knowledge level changed while planning
STAGE_FOUNDATION = "foundation"
STAGE_INTERVIEW = "interview"
KNOWLEDGE_LEVELS = ("not_started", "learning", "comfortable")
ID_NAMESPACE = uuid.UUID("6f3c1f8e-5d0a-4c8e-9a51-2b7f0e6d4c11")

_SEMESTER_RE = re.compile(r"^(\d{4})-S([12])$")
EXAM_LABELS = {"quiz1": "Quiz 1", "midsem": "Midsem", "quiz2": "Quiz 2", "compre": "Compre"}
_COMPARED_FIELDS = (
    "planned_for",
    "title",
    "topic",
    "timer_seconds",
    "priority",
    "reason",
    "user_subject_id",
    "study_topic_id",
)


class PlanRequestError(ValueError):
    """The request itself is unusable (for example local_now is too far from the server)."""


class PlanConflictError(RuntimeError):
    """The tasks changed while the plan was being saved; nothing was applied."""


# --------------------------------------------------------------------------- #
# Small pure helpers
# --------------------------------------------------------------------------- #


def _int(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float) and math.isfinite(value):
        return int(value)
    if isinstance(value, str):
        try:
            return int(value.strip().lstrip("+"))
        except ValueError:
            return None
    return None


def _date(value: Any) -> date | None:
    if isinstance(value, date) and not isinstance(value, datetime):
        return value
    if isinstance(value, str):
        try:
            return date.fromisoformat(value[:10])
        except ValueError:
            return None
    return None


def _uuid(value: Any) -> str | None:
    try:
        return str(uuid.UUID(str(value)))
    except (ValueError, TypeError, AttributeError):
        return None


def weekday_minutes(value: Any) -> dict[int, int] | None:
    """``capacity_hour_mapping`` value -> planner minutes keyed 0 = Monday .. 6 = Sunday.

    The stored keys are "1" (Monday) .. "7" (Sunday), like Dart's ``DateTime.weekday``. Missing or
    unreadable days count as 0 and values are clamped to 0..720, as the app does. None when there is
    no ``minutes_by_weekday`` map at all.
    """
    days = value.get("minutes_by_weekday") if isinstance(value, Mapping) else None
    if not isinstance(days, Mapping) or not days:
        return None
    out: dict[int, int] = {}
    for iso_day in range(1, 8):
        raw = days.get(str(iso_day), days.get(iso_day))
        minutes = _int(raw) if raw is not None else 0
        out[iso_day - 1] = min(MAX_DAY_MINUTES, max(0, minutes or 0))
    return out


def semester_key(label: Any) -> tuple[int, int] | None:
    """Chronological sort key of a "YYYY-S1" / "YYYY-S2" label; None when it is not one.

    In a year, S2 (January to May) comes before S1 (June to December)."""
    if not isinstance(label, str):
        return None
    m = _SEMESTER_RE.match(label.strip())
    if m is None:
        return None
    return (int(m.group(1)), 1 if m.group(2) == "1" else 0)


def _has_exam_from(us: Mapping[str, Any], today: date) -> bool:
    for ex in us.get("user_subject_exams") or []:
        day = _date(ex.get("exam_date"))
        if day is not None and day >= today and ex.get("exam_type") in EXAM_LABELS:
            return True
    return False


def open_semester(semesters: Iterable[Mapping[str, Any]], user_id: str) -> Mapping[str, Any] | None:
    """The student's open ``student_semesters`` row (``closed_at`` null): the only source of the
    current semester. None when there is none, or when the rows are not this student's."""
    rows = [
        s for s in semesters
        if _uuid(s.get("user_id")) in (None, user_id) and s.get("closed_at") is None and isinstance(s.get("label"), str)
    ]
    return rows[0] if len(rows) == 1 else None


def on_break(semester: Mapping[str, Any] | None, today: date) -> bool:
    """True before the open semester's ``starts_on``: no college subject of it is planned."""
    starts = _date(semester.get("starts_on")) if semester else None
    return starts is not None and today < starts


def enrolled_subjects(
    user_subjects: Iterable[Mapping[str, Any]],
    user_id: str,
    today: date,
    semesters: Iterable[Mapping[str, Any]] = (),
) -> list[Mapping[str, Any]]:
    """The student's subjects for planning, current semester first.

    The subjects of the open semester (see :func:`open_semester`), unless the student is on break
    before it starts; plus any subject of another semester with an exam today or later, newest
    semester first. No semester is worked out from the date, ``users.current_semester`` or the
    labels: without an open semester only subjects with an exam ahead are planned.
    """
    own = [us for us in user_subjects if _uuid(us.get("user_id")) in (None, user_id)]
    sem = open_semester(semesters, user_id)
    label = sem.get("label") if sem else None
    current = [us for us in own if label is not None and us.get("semester") == label]
    if on_break(sem, today):
        current = []
    with_exam = [us for us in own if us.get("semester") != label and _has_exam_from(us, today)]
    with_exam.sort(key=lambda us: semester_key(us.get("semester")) or (0, 0), reverse=True)
    return current + with_exam


def minutes_left_today(local_now: datetime) -> int:
    """Whole minutes from ``local_now`` until 23:00 on its own calendar day, never negative."""
    end = datetime.combine(local_now.date(), DAY_END, tzinfo=local_now.tzinfo)
    return max(0, int((end - local_now).total_seconds() // 60))


def plan_dates(local_now: datetime, server_now: datetime) -> tuple[date, date]:
    """(today, until) for a request; raises PlanRequestError when local_now is unusable."""
    if local_now.tzinfo is None or local_now.utcoffset() is None:
        raise PlanRequestError("local_now must include a UTC offset.")
    today = local_now.date()
    server_today = server_now.astimezone(timezone.utc).date()
    if abs((today - server_today).days) > MAX_CLOCK_SKEW_DAYS:
        raise PlanRequestError("local_now is more than 1 day from the server date.")
    return today, today + timedelta(days=HORIZON_DAYS - 1)


def new_task_id(user_id: str, request_id: str, position: int, attempt: int = 0) -> str:
    name = f"{user_id}:{request_id}:{position}" + (f":{attempt}" if attempt else "")
    return str(uuid.uuid5(ID_NAMESPACE, name))


def _days(n: int) -> str:
    return "1 day" if n == 1 else f"{n} days"


# --------------------------------------------------------------------------- #
# Loading
# --------------------------------------------------------------------------- #


@dataclass
class RawPlanData:
    """Rows exactly as the five queries return them, plus the knowledge reads (see
    :func:`load_plan_data`), which only run when an interview-stage topic was loaded."""

    profile: dict[str, Any] | None
    config: list[dict[str, Any]]
    topics: list[dict[str, Any]]
    tasks: list[dict[str, Any]]
    activity: list[dict[str, Any]]
    knowledge: list[dict[str, Any]] = field(default_factory=list)  # student_knowledge rows; [] = every level unknown
    knowledge_loaded: bool = False  # student_knowledge was read: the save then checks the levels again
    # Prerequisite topics of interview topics that the topics query did not return (not enrolled,
    # inactive, unreadable).
    prereq_topics: list[dict[str, Any]] = field(default_factory=list)
    # The level check's content, read only for a student with a saved coding language or a
    # level-check result (see apply_level_check); None = not read, nothing changes.
    level_check_catalog: Catalog | None = None


# The holiday tables come from the 20270104090000 migration. Where it is not applied yet the profile
# is read again without them, and planning goes on as with no holiday (see _read_profile).
_HOLIDAY_EMBED = (
    "student_holidays(user_id, started_on, ended_on, keep_prep, prep_minutes_per_week, "
    "student_holiday_exams(exam_id, keep_prep)), "
)
_PROFILE_SELECT_BASE = (
    "id, campus_id, "
    "student_tracks(user_id, track, started_on, paused_at), "
    "user_subjects(id, user_id, semester, subject_id, custom_subject_id, "
    "subjects(name, short_name), custom_subjects(name, course_code), "
    "user_subject_exams(id, exam_type, exam_date)), "
    # Named by its foreign key: other tables (student_gates, staleness_tracker, nova_why_log, ...)
    # link to both users and career_units.
    "career_units!career_units_user_id_fkey(id, user_id, name, weekly_minutes, confirmed_at, paused_at, created_at), "
    "student_semesters(user_id, label, starts_on, ends_on, closed_at), "
)
_PROFILE_SELECT = _PROFILE_SELECT_BASE + _HOLIDAY_EMBED + PROFILE_EMBED
_PROFILE_SELECT_NO_HOLIDAYS = _PROFILE_SELECT_BASE + PROFILE_EMBED
# PostgREST's answer when an embedded table does not exist (PGRST200, "Could not find a
# relationship between 'a' and 'b' in the schema cache"): the only error read as "no migration".
_MISSING_HOLIDAY_RELATIONS = (
    "between 'users' and 'student_holidays' ",
    "between 'student_holidays' and 'student_holiday_exams' ",
)
_TOPIC_SELECT = (
    "id, scope, campus_id, user_id, subject_id, custom_subject_id, track, name, est_minutes, "
    "sort_order, target_week, exam_type, counter_total, is_optional, is_active, stage, "
    "study_topic_prereqs!topic_id(prereq_id), "
    "study_progress(user_id, status, counter_done, target_date)"
)
_TASK_SELECT = (
    "id, user_id, planned_for, status, origin, study_topic_id, user_subject_id, timer_seconds, "
    "title, topic, reason, priority"
)
_ACTIVITY_SELECT = "id, user_id, duration_seconds, completed_on, task_id, tasks(study_topic_id, origin, title)"
_PREREQ_SELECT = (
    "id, scope, campus_id, user_id, subject_id, custom_subject_id, track, name, est_minutes, stage, is_active, "
    "study_progress(user_id, status)"
)


def _fetch_all(make_query: Callable[[], Any]) -> list[dict[str, Any]]:
    """Every row of a query, one request per page.

    The first page asks for an exact count, so the loop stops at the right place even when the
    server's max-rows setting is smaller than PAGE_SIZE. ``make_query`` must order by a unique key.
    """
    rows: list[dict[str, Any]] = []
    total: int | None = None
    while True:
        res = make_query().range(len(rows), len(rows) + PAGE_SIZE - 1).execute()
        page = cast(list[dict[str, Any]], res.data or [])
        if total is None:
            total = getattr(res, "count", None)
        rows.extend(page)
        if not page:
            break
        if total is not None:
            if len(rows) >= total:
                break
        elif len(page) < PAGE_SIZE:
            break
    return rows


def _topic_filter(user_id: str, campus_id: str | None, subject_ids: list[str], custom_ids: list[str]) -> str:
    """PostgREST ``or`` filter for the topics this student may read and might plan.

    Only uuids go into the string (each one re-parsed), never free text: track topics are fetched
    by ``track IS NOT NULL`` and matched to the student's tracks in Python.
    """
    clauses = [f"and(scope.eq.student,user_id.eq.{user_id})", "and(scope.eq.base,track.not.is.null)"]
    subjects = ",".join(subject_ids)
    customs = ",".join(custom_ids)
    if subjects:
        clauses.append(f"and(scope.eq.base,subject_id.in.({subjects}))")
    if customs:
        clauses.append(f"and(scope.eq.base,custom_subject_id.in.({customs}))")
    if campus_id:
        clauses.append(f"and(scope.eq.college,campus_id.eq.{campus_id},track.not.is.null)")
        if subjects:
            clauses.append(f"and(scope.eq.college,campus_id.eq.{campus_id},subject_id.in.({subjects}))")
        if customs:
            clauses.append(f"and(scope.eq.college,campus_id.eq.{campus_id},custom_subject_id.in.({customs}))")
    return ",".join(clauses)


def _holiday_tables_missing(error: Exception) -> bool:
    """Whether ``error`` is PostgREST saying the holiday tables are not there (migration not applied)."""
    message = getattr(error, "message", None) or ""
    return getattr(error, "code", None) == "PGRST200" and any(m in message for m in _MISSING_HOLIDAY_RELATIONS)


def _read_profile(supabase: Any, uid: str) -> list[dict[str, Any]]:
    """The profile row, with the student's holidays. Without the holiday tables it is read again
    without them and has no ``student_holidays``: the same as a student with no holiday. Any other
    error is raised."""
    from postgrest.exceptions import APIError

    def read(select: str) -> list[dict[str, Any]]:
        return cast(
            list[dict[str, Any]],
            supabase.table("users").select(select).eq("id", uid).limit(1).execute().data or [],
        )

    try:
        return read(_PROFILE_SELECT)
    except APIError as e:
        if not _holiday_tables_missing(e):
            raise
        logger.warning("student_holidays is not in the database yet; planning without holidays.")
        return read(_PROFILE_SELECT_NO_HOLIDAYS)


def load_plan_data(supabase: Any, user_id: str, today: date) -> RawPlanData:
    """All reads for one plan. See the module docstring for the query count."""
    uid = _uuid(user_id)
    if uid is None:
        raise PlanRequestError("user_id must be a uuid.")

    profile_rows = _read_profile(supabase, uid)
    profile = profile_rows[0] if profile_rows else None

    config = cast(
        list[dict[str, Any]],
        supabase.table("nova_config")
        .select("user_id, key, value")
        .in_("key", [CAPACITY_KEY, FOCUS_MIN_KEY])
        .or_(f"user_id.eq.{uid},user_id.is.null")
        .execute()
        .data
        or [],
    )

    topics: list[dict[str, Any]] = []
    if profile is not None:
        enrolled = enrolled_subjects(
            profile.get("user_subjects") or [], uid, today, profile.get("student_semesters") or []
        )
        subject_ids = sorted({s for s in (_uuid(us.get("subject_id")) for us in enrolled) if s})
        custom_ids = sorted({s for s in (_uuid(us.get("custom_subject_id")) for us in enrolled) if s})
        filt = _topic_filter(uid, _uuid(profile.get("campus_id")), subject_ids, custom_ids)
        topics = _fetch_all(
            lambda: supabase.table("study_topics")
            .select(_TOPIC_SELECT, count="exact")
            .eq("is_active", True)
            .or_(filt)
            .eq("study_progress.user_id", uid)
            .order("id")
        )

    # Pending tasks of any date (an old one is about to be marked missed), and every task from
    # the start of the overdue window on, whatever its status (so a new id never repeats one).
    since = (today - timedelta(days=OVERDUE_MISSED_AFTER_DAYS + 1)).isoformat()
    tasks = _fetch_all(
        lambda: supabase.table("tasks")
        .select(_TASK_SELECT, count="exact")
        .eq("user_id", uid)
        .or_(f"planned_for.gte.{since},status.eq.pending")
        .order("id")
    )

    # Task-linked sessions of any date (focused time per topic) and every session of today.
    activity = _fetch_all(
        lambda: supabase.table("activity_log")
        .select(_ACTIVITY_SELECT, count="exact")
        .eq("user_id", uid)
        .or_(f"task_id.not.is.null,completed_on.eq.{today.isoformat()}")
        .order("id")
    )
    raw = RawPlanData(profile, config, topics, tasks, activity)
    if needs_catalog(*student_from_profile(profile, uid)):
        raw.level_check_catalog = load_catalog(supabase)
    if any(_may_plan_interview(t, profile) for t in topics):
        raw.knowledge = _load_knowledge(supabase, uid)
        raw.knowledge_loaded = True
        raw.prereq_topics = _load_prereq_topics(supabase, uid, topics)
    return raw


def _active_tracks(profile: Mapping[str, Any] | None) -> set[str]:
    """Tracks the student has started and not paused."""
    out: set[str] = set()
    for tr in (profile or {}).get("student_tracks") or []:
        name = tr.get("track")
        if isinstance(name, str) and _date(tr.get("started_on")) and not tr.get("paused_at"):
            out.add(name)
    return out


def _may_plan_interview(row: Mapping[str, Any], profile: Mapping[str, Any] | None) -> bool:
    """An interview topic that choose_topics could pick: no track, or a track the student has
    started and not paused. Base track topics are loaded for every student, so without the track
    check a student who never started a track would pay for the knowledge reads."""
    if row.get("stage") != STAGE_INTERVIEW:
        return False
    track = row.get("track")
    return not isinstance(track, str) or track in _active_tracks(profile)


def _load_knowledge(supabase: Any, uid: str) -> list[dict[str, Any]]:
    """The student's student_knowledge rows; a track with no row is unknown. A failed read raises,
    like the planner's other reads, so a plan is never saved from levels it could not read."""
    rows = _fetch_all(
        lambda: supabase.table("student_knowledge")
        .select("user_id, track, level", count="exact")
        .eq("user_id", uid)
        .order("track")  # unique per student: (user_id, track) is the key
    )
    return [r for r in rows if _uuid(r.get("user_id")) == uid]


def _load_prereq_topics(supabase: Any, uid: str, topics: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Prerequisites of interview topics that the topics query did not return, with this student's
    progress only. Their stage decides whether they are foundations; a topic the student may not read
    is used for that and for nothing else. A failed read raises, like the planner's other reads."""
    loaded = {_uuid(t.get("id")) for t in topics}
    wanted = sorted(
        {
            p
            for t in topics
            if t.get("stage") == STAGE_INTERVIEW
            for p in (_uuid(link.get("prereq_id")) for link in t.get("study_topic_prereqs") or [])
            if p and p not in loaded
        }
    )
    if not wanted:
        return []
    rows = _fetch_all(
        lambda: supabase.table("study_topics")
        .select(_PREREQ_SELECT, count="exact")
        .in_("id", wanted)
        .eq("study_progress.user_id", uid)
        .order("id")
    )
    return [r for r in rows if _uuid(r.get("id")) in wanted]


# --------------------------------------------------------------------------- #
# Choosing topics
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class Deadline:
    day: date
    kind: str  # "target" | "exam" | "week"
    label: str = ""  # exam label ("DSA Quiz 1") or track name
    exam_date: date | None = None
    week: int | None = None  # the topic's own target_week
    shifted_weeks: int = 0  # soft track dates moved this many weeks later (never saved)

    @property
    def hard(self) -> bool:
        """Exam dates and the student's own target_date are hard; track weeks are soft."""
        return self.kind in ("target", "exam")


@dataclass(frozen=True)
class StudyTopic:
    id: str
    name: str
    group: str  # subject or track name, written to tasks.topic
    user_subject_id: str | None
    est_minutes: int
    prereqs: tuple[str, ...]
    deadline: Deadline | None
    sort_order: int
    status: str
    focused_minutes: float
    counter_done: int | None
    counter_total: int | None
    is_optional: bool


@dataclass
class TopicChoice:
    topics: list[StudyTopic]
    exams_without_topics: list[dict[str, Any]]
    warnings: list[dict[str, Any]] = field(default_factory=list)
    behind_weeks: dict[str, int] = field(default_factory=dict)  # per active track
    knowledge_gaps: list[dict[str, Any]] = field(default_factory=list)  # see apply_knowledge
    held_topics: set[str] = field(default_factory=set)  # interview topics left out (see build_week_plan)
    level_check: dict[str, Any] | None = None  # see level_check_state; None = not used
    # Holiday mode (see choose_topics); all empty without a holiday.
    holiday_exam_topics: dict[str, dict[str, Any]] = field(default_factory=dict)  # topic id -> its kept exam
    holiday_left_out: list[dict[str, Any]] = field(default_factory=list)  # dated topics not planned
    holiday_undecided: list[dict[str, Any]] = field(default_factory=list)  # exams with no choice saved


def _subject_name(us: Mapping[str, Any], short: bool) -> str:
    sub = us.get("subjects") if isinstance(us.get("subjects"), Mapping) else None
    cus = us.get("custom_subjects") if isinstance(us.get("custom_subjects"), Mapping) else None
    if sub:
        name = (sub.get("short_name") if short else None) or sub.get("name")
    elif cus:
        name = (cus.get("course_code") if short else None) or cus.get("name")
    else:
        name = None
    return str(name).strip() if name else ""


def _readable(row: Mapping[str, Any], user_id: str, campus_id: str | None) -> bool:
    if row.get("is_active") is not True:
        return False
    scope = row.get("scope")
    if scope == "base":
        return row.get("campus_id") is None and row.get("user_id") is None
    if scope == "college":
        return campus_id is not None and _uuid(row.get("campus_id")) == campus_id and row.get("user_id") is None
    if scope == "student":
        return _uuid(row.get("user_id")) == user_id
    return False


def _cycle_groups(prereqs: Mapping[str, Sequence[str]]) -> list[set[str]]:
    """Strongly connected components of more than one topic (iterative Tarjan): the topics of each
    prerequisite cycle. Self links are never passed in."""
    index: dict[str, int] = {}
    low: dict[str, int] = {}
    on_stack: set[str] = set()
    stack: list[str] = []
    groups: list[set[str]] = []
    for root in sorted(prereqs):
        if root in index:
            continue
        work: list[tuple[str, Iterator[str]]] = [(root, iter(prereqs[root]))]
        index[root] = low[root] = len(index)
        stack.append(root)
        on_stack.add(root)
        while work:
            node, edges = work[-1]
            nxt = next((p for p in edges if p in prereqs), None)
            if nxt is not None:
                if nxt not in index:
                    index[nxt] = low[nxt] = len(index)
                    stack.append(nxt)
                    on_stack.add(nxt)
                    work.append((nxt, iter(prereqs[nxt])))
                elif nxt in on_stack:
                    low[node] = min(low[node], index[nxt])
                continue
            work.pop()
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[node])
            if low[node] == index[node]:
                group: set[str] = set()
                while True:
                    member = stack.pop()
                    on_stack.discard(member)
                    group.add(member)
                    if member == node:
                        break
                if len(group) > 1:
                    groups.append(group)
    return groups


def _break_cycles(prereqs: dict[str, list[str]]) -> tuple[dict[str, list[str]], list[str]]:
    """Drop only the prerequisite links between topics of one cycle; links from a topic outside the
    cycle (or from a cycle topic to one outside it) stay. Returns the links and the cycle topics."""
    groups = _cycle_groups(prereqs)
    if not groups:
        return prereqs, []
    group_of = {t: i for i, g in enumerate(groups) for t in g}
    fixed = {
        t: [p for p in ps if t not in group_of or group_of.get(p) != group_of[t]]
        for t, ps in prereqs.items()
    }
    return fixed, sorted(group_of)


def _week_end(started: date, week: int) -> date | None:
    """Last day of track week ``week`` (1 = the week starting ``started``); None when that is not a
    real date."""
    try:
        return started + timedelta(days=7 * (week - 1) + 6)
    except OverflowError:
        return None


def level_check_state(raw: RawPlanData, user_id: str) -> LevelCheckState | None:
    """The level check and coding language for this plan, or None when they change nothing (no
    language other than C++ and no level-check result): the plan is then exactly what it was
    before they existed.

    With a state, for programming and DSA base topics only (see level_check):
    * known and not-for-language topics are left out, like done ones, and count as met wherever a
      prerequisite or a foundation is checked;
    * a likely known topic is planned as its one confirming problem ("Confirm <topic>: <problem>",
      that problem's minutes, a counter of 1); links from other topics to it are dropped, so they
      do not wait for it, and it counts as a met foundation; it is never marked done;
    * a student not coding in C++ gets each topic's minutes and problem count without the problems
      stored as 'cpp' (level_check.topic_view);
    * with any level-check result, the level stated for programming and DSA is not used:
      apply_knowledge treats those tracks as 'learning' (held only by unmet foundations).
    """
    if raw.level_check_catalog is None:
        return None
    profile = raw.profile or {}
    if _uuid(profile.get("id")) not in (None, user_id):
        return None
    language, results = student_from_profile(profile, user_id)
    state = evaluate_level_check(raw.level_check_catalog, language, results)
    return state if state.active else None


def choose_topics(raw: RawPlanData, user_id: str, today: date, holiday: Holiday | None = None) -> TopicChoice:
    """Topics to plan, with deadlines and progress. Pure.

    With a ``holiday`` only these are kept: track (placement) topics when the student keeps
    prepping, and topics of an exam still ahead whose prep the student kept (or never decided on).
    Every other topic is left out; those with a hard date are reported in ``holiday_left_out``.
    Without a holiday the result is exactly what it was before holiday mode."""
    uid = _uuid(user_id) or user_id
    profile = raw.profile or {}
    if _uuid(profile.get("id")) not in (None, uid):
        profile = {}
    campus_id = _uuid(profile.get("campus_id"))
    lc = level_check_state(raw, uid)
    catalog = raw.level_check_catalog if lc is not None else None
    left_out: dict[str, list[str]] = {KNOWN: [], NOT_FOR_LANGUAGE: []}

    tracks: dict[str, date] = {}
    for tr in profile.get("student_tracks") or []:
        name, started = tr.get("track"), _date(tr.get("started_on"))
        if _uuid(tr.get("user_id")) in (None, uid) and isinstance(name, str) and started and not tr.get("paused_at"):
            tracks[name] = started

    enrolled = enrolled_subjects(
        profile.get("user_subjects") or [], uid, today, profile.get("student_semesters") or []
    )
    by_subject: dict[tuple[str, str], Mapping[str, Any]] = {}  # the newest row of each subject
    exam_days: dict[tuple[str, str], dict[str, list[date]]] = {}  # every enrolled row's dates
    exam_ids: dict[tuple[tuple[str, str], str, date], list[str | None]] = {}  # (subject, type, date) -> exam ids
    for e_us in enrolled:  # current semester first, so its row wins for a subject listed twice (a retake)
        keys = []
        if _uuid(e_us.get("subject_id")):
            keys.append(("subject", str(_uuid(e_us.get("subject_id")))))
        if _uuid(e_us.get("custom_subject_id")):
            keys.append(("custom", str(_uuid(e_us.get("custom_subject_id")))))
        for key in keys:
            by_subject.setdefault(key, e_us)
            days_of = exam_days.setdefault(key, {})
            for ex in e_us.get("user_subject_exams") or []:
                kind, day = ex.get("exam_type"), _date(ex.get("exam_date"))
                if kind in EXAM_LABELS and day is not None:
                    days_of.setdefault(kind, []).append(day)
                    exam_ids.setdefault((key, kind, day), []).append(_uuid(ex.get("id")))

    def exams_of(key: tuple[str, str] | None) -> dict[str, date]:
        """Per exam type: the earliest date from today on, else the latest (passed) one."""
        out: dict[str, date] = {}
        for kind, days in exam_days.get(key, {}).items() if key else ():
            ahead = [d for d in days if d >= today]
            out[kind] = min(ahead) if ahead else max(days)
        return out

    # Focused minutes per topic, through tasks.study_topic_id.
    focused_s: dict[str, float] = {}
    for a in raw.activity:
        if _uuid(a.get("user_id")) != uid:
            continue
        task = a.get("tasks") if isinstance(a.get("tasks"), Mapping) else None
        tid = _uuid(task.get("study_topic_id")) if task else None
        secs = _int(a.get("duration_seconds")) or 0
        if tid and secs > 0:
            focused_s[tid] = focused_s.get(tid, 0.0) + min(secs, 86400)

    exam_topics: set[tuple[tuple[str, str], str]] = set()  # (subject key, exam_type) with any readable topic
    picked: list[tuple[Mapping[str, Any], Mapping[str, Any] | None, Deadline | None, str, Mapping[str, Any]]] = []
    warnings: list[dict[str, Any]] = []
    holiday_exam_topics: dict[str, dict[str, Any]] = {}
    holiday_left_out: list[dict[str, Any]] = []
    holiday_undecided: dict[tuple[str, str, str], dict[str, Any]] = {}
    bad_weeks: list[str] = []  # topics whose target_week is not a real date
    seen_ids: set[str] = set()
    for row in raw.topics:
        tid = _uuid(row.get("id"))
        if tid is None or tid in seen_ids or not _readable(row, uid, campus_id):
            continue
        seen_ids.add(tid)
        subject_key: tuple[str, str] | None = None
        if _uuid(row.get("subject_id")):
            subject_key = ("subject", str(_uuid(row.get("subject_id"))))
        elif _uuid(row.get("custom_subject_id")):
            subject_key = ("custom", str(_uuid(row.get("custom_subject_id"))))
        us = by_subject.get(subject_key) if subject_key else None
        track = row.get("track") if isinstance(row.get("track"), str) else None

        progress: Mapping[str, Any] = next(
            (p for p in row.get("study_progress") or [] if _uuid(p.get("user_id")) == uid),
            {},
        )
        target = _date(progress.get("target_date"))
        if subject_key is not None and us is None:
            # Subject not enrolled (e.g. its semester is closed). The student's own topic still
            # counts while its target_date is ahead: the student set that date.
            if not (row.get("scope") == "student" and target is not None and target >= today):
                continue
        if track is not None and track not in tracks:
            continue  # no such track, or paused

        exam_type = row.get("exam_type") if row.get("exam_type") in EXAM_LABELS else None
        if us is not None and subject_key is not None and exam_type:
            exam_topics.add((subject_key, exam_type))

        status = progress.get("status") if progress.get("status") in ("todo", "in_progress", "done", "skipped") else "todo"
        if status in ("done", "skipped"):
            continue
        standing = lc.standings.get(tid) if lc is not None and row.get("scope") == "base" else None
        if standing is not None and standing.kind in (KNOWN, NOT_FOR_LANGUAGE):
            left_out[standing.kind].append(tid)
            continue  # known, or not for the student's language: never planned again

        exam_date = exams_of(subject_key).get(exam_type) if (us is not None and exam_type) else None
        if exam_date is not None and exam_date < today and target is None:
            continue  # its exam has passed

        deadline: Deadline | None = None
        if target is not None:
            deadline = Deadline(target, "target")
        elif exam_date is not None and exam_type:
            name = _subject_name(us or {}, short=True)
            label_text = f"{name} {EXAM_LABELS[exam_type]}".strip()
            deadline = Deadline(max(today, exam_date - timedelta(days=1)), "exam", label_text, exam_date=exam_date)
        else:
            week = _int(row.get("target_week"))
            if week is not None and week > 0 and track is not None:
                end = _week_end(tracks[track], week)
                if end is None:
                    bad_weeks.append(tid)
                else:
                    deadline = Deadline(end, "week", track, week=week)

        if holiday is not None:
            keep = False
            if track is not None:
                keep = holiday.keep_prep  # placement prep
            elif us is not None and subject_key is not None and exam_type and exam_date is not None and exam_date >= today:
                decided = holiday_exam_choice(exam_ids.get((subject_key, exam_type, exam_date), []), holiday)
                exam = {"user_subject_id": _uuid(us.get("id")), "subject": _subject_name(us, short=False),
                        "exam_type": exam_type, "exam_date": exam_date.isoformat()}
                if decided is None:
                    holiday_undecided[(str(exam["user_subject_id"]), exam_type, exam["exam_date"])] = exam
                if decided is not False:
                    keep = True
                    holiday_exam_topics[tid] = exam
            if not keep:
                if deadline is not None and deadline.hard and deadline.day >= today:
                    holiday_left_out.append({"id": tid, "name": str(row.get("name") or "").strip() or "Study topic",
                                             "deadline": deadline.day.isoformat(), "kind": deadline.kind,
                                             "label": deadline.label})
                continue

        # A track is shown by its name ("Operating Systems"), never its id; an unknown id is kept.
        group = _subject_name(us, short=False) if us is not None else (track_name(track) or track or "")
        picked.append((row, us, deadline, group or "Study", progress))

    paused = {
        tr.get("track")
        for tr in profile.get("student_tracks") or []
        if _uuid(tr.get("user_id")) in (None, uid) and isinstance(tr.get("track"), str) and tr.get("paused_at")
    }
    met = {tid: s.kind for tid, s in lc.standings.items()} if lc is not None else {}
    likely_ids = {tid for tid, kind in met.items() if kind == LIKELY}
    knowledge = apply_knowledge(
        [r for r, *_ in picked], raw, uid, campus_id, tracks, paused - set(tracks), by_subject,
        met=met, checked_tracks=set(CHECK_TRACKS) if lc is not None and lc.has_results else set(),
    )
    if knowledge.held:
        # Held work is not in the plan, so the status does not count it; build_week_plan warns.
        picked = [entry for entry in picked if str(_uuid(entry[0].get("id"))) not in knowledge.held]

    # Track weeks are soft. When a track still has topics from weeks that have ended, every
    # week-dated topic of that track moves later by the same whole number of weeks, so the earliest
    # is due at the end of the current track week; order and spacing stay as they were.
    behind_weeks: dict[str, int] = {}
    for name, started in sorted(tracks.items()):
        current_week = (today - started).days // 7 + 1
        past = [
            d.week for _r, _u, d, _g, _p in picked
            if d is not None and d.kind == "week" and d.label == name and d.week is not None and d.week < current_week
        ]
        behind_weeks[name] = current_week - min(past) if past else 0
    if any(behind_weeks.values()):
        moved: list[tuple[Mapping[str, Any], Mapping[str, Any] | None, Deadline | None, str, Mapping[str, Any]]] = []
        for m_row, m_us, m_deadline, m_group, m_progress in picked:
            n = behind_weeks.get(m_deadline.label, 0) if m_deadline is not None and m_deadline.kind == "week" else 0
            if n and m_deadline is not None and m_deadline.week is not None:
                end = _week_end(tracks[m_deadline.label], m_deadline.week + n)
                if end is None:
                    bad_weeks.append(str(_uuid(m_row.get("id"))))
                    m_deadline = None
                else:
                    m_deadline = replace(m_deadline, day=end, shifted_weeks=n)
            moved.append((m_row, m_us, m_deadline, m_group, m_progress))
        picked = moved

    if bad_weeks:
        warnings.append({"code": "target_week_ignored", "topics": sorted(bad_weeks)})

    ids = {str(_uuid(r.get("id"))) for r, *_ in picked}
    prereqs: dict[str, list[str]] = {}
    for picked_row, *_ in picked:
        tid = str(_uuid(picked_row.get("id")))
        ps: list[str] = []
        unlocked = knowledge.unlocked.get(tid, set())
        for link in picked_row.get("study_topic_prereqs") or []:
            p = _uuid(link.get("prereq_id"))
            if p and p in ids and p != tid and p not in ps and p not in unlocked and p not in likely_ids:
                ps.append(p)  # a prerequisite that is not planned counts as met
        prereqs[tid] = sorted(ps)
    prereqs, stuck = _break_cycles(prereqs)
    if stuck:
        warnings.append({"code": "prerequisite_cycle_ignored", "topics": stuck})

    topics: list[StudyTopic] = []
    confirming: list[dict[str, Any]] = []
    for picked_row, us, deadline, group, progress in picked:
        tid = str(_uuid(picked_row.get("id")))
        est = min(6000, max(1, _int(picked_row.get("est_minutes")) or 1))
        total = _int(picked_row.get("counter_total"))
        total = total if total is not None and total > 0 else None
        cat = catalog.topics.get(tid) if catalog is not None and lc is not None and picked_row.get("scope") == "base" else None
        if cat is not None and catalog is not None and lc is not None:
            est, total = topic_view(cat, catalog.practice.get(tid, ()), lc.language)
        done = _int(progress.get("counter_done")) if total is not None else None
        if total is not None:
            done = min(total, max(0, done or 0))
        name = str(picked_row.get("name") or "").strip() or "Study topic"
        status = "in_progress" if progress.get("status") == "in_progress" else "todo"
        standing = lc.standings.get(tid) if cat is not None and lc is not None else None
        if standing is not None and standing.kind == LIKELY and standing.confirm is not None:
            problem = standing.confirm
            confirming.append({"id": tid, "problem_id": problem.id, "problem": problem.title})
            name = f"Confirm {name}: {problem.title}"
            est, total, done, status = min(6000, max(1, problem.est_minutes or 1)), 1, 0, "todo"
        topics.append(
            StudyTopic(
                id=tid,
                name=name,
                group=group,
                user_subject_id=_uuid(us.get("id")) if us is not None else None,
                est_minutes=est,
                prereqs=tuple(prereqs[tid]),
                deadline=deadline,
                sort_order=_int(picked_row.get("sort_order")) or 0,
                status=status,
                focused_minutes=max(0.0, focused_s.get(tid, 0.0) / 60.0),
                counter_done=done,
                counter_total=total,
                is_optional=picked_row.get("is_optional") is True,
            )
        )
    level_report: dict[str, Any] | None = None
    if lc is not None:
        level_report = {
            "language": lc.language,
            "known_left_out": sorted(left_out[KNOWN]),
            "not_for_language_left_out": sorted(left_out[NOT_FOR_LANGUAGE]),
            "confirming": sorted(confirming, key=lambda c: c["id"]),
            "stated_level_not_used": sorted(CHECK_TRACKS) if lc.has_results else [],
        }

    exams_without: list[dict[str, Any]] = []
    for key, us in by_subject.items():
        if key[0] == "custom" and _uuid(us.get("subject_id")):
            continue  # listed once, under its subject
        for kind, day in sorted(exams_of(key).items(), key=lambda kv: (kv[1], kv[0])):
            if day >= today and (key, kind) not in exam_topics:
                exams_without.append(
                    {
                        "user_subject_id": _uuid(us.get("id")),
                        "subject": _subject_name(us, short=False),
                        "exam_type": kind,
                        "exam_date": day.isoformat(),
                    }
                )
    exams_without.sort(key=lambda e: (e["exam_date"], e["subject"], e["exam_type"]))
    planned_ids = {t.id for t in topics}
    holiday_left_out.sort(key=lambda t: (t["deadline"], t["name"], t["id"]))
    return TopicChoice(
        topics, exams_without, warnings, behind_weeks, knowledge.gaps, set(knowledge.held), level_report,
        holiday_exam_topics={k: v for k, v in holiday_exam_topics.items() if k in planned_ids},
        holiday_left_out=holiday_left_out,
        holiday_undecided=sorted(holiday_undecided.values(),
                                 key=lambda e: (e["exam_date"], e["subject"], e["exam_type"])),
    )


# --------------------------------------------------------------------------- #
# Knowledge levels (interview-stage topics only)
# --------------------------------------------------------------------------- #


_MET_STATES = ("done", KNOWN, LIKELY, NOT_FOR_LANGUAGE)  # a foundation in one of these is met


@dataclass
class KnowledgeResult:
    held: set[str] = field(default_factory=set)  # interview topics left out of this plan
    unlocked: dict[str, set[str]] = field(default_factory=dict)  # interview topic -> foundation links dropped
    gaps: list[dict[str, Any]] = field(default_factory=list)


def knowledge_levels(rows: Iterable[Mapping[str, Any]], user_id: str) -> dict[str, str]:
    """track -> level from student_knowledge rows of this student. A track without a valid row is
    unknown, and is simply absent here."""
    out: dict[str, str] = {}
    for r in rows:
        track, level = r.get("track"), r.get("level")
        if _uuid(r.get("user_id")) == user_id and isinstance(track, str) and track.strip() and level in KNOWLEDGE_LEVELS:
            out[track] = str(level)
    return out


def apply_knowledge(
    picked_rows: Sequence[Mapping[str, Any]],
    raw: RawPlanData,
    uid: str,
    campus_id: str | None,
    active_tracks: Mapping[str, date],
    paused_tracks: set[Any],
    by_subject: Mapping[tuple[str, str], Mapping[str, Any]],
    *,
    met: Mapping[str, str] | None = None,
    checked_tracks: set[str] | None = None,
) -> KnowledgeResult:
    """The knowledge rules. They apply only to picked topics with stage 'interview'; with no such
    topic this returns an empty result and the plan is exactly what it was without them.

    ``met`` (topic -> known | likely_known | not_for_language, from the level check) and
    ``checked_tracks`` (tracks whose stated level the level check replaces) are empty unless
    level_check_state applies: a foundation in ``met`` is met and reported with that status, and an
    interview topic of a checked track is judged as 'learning' (reported as level 'level_check').

    * A foundation prerequisite (a prerequisite with stage 'foundation') is met only when this
      student's progress on it is 'done'. Skipped, unreadable, inactive, not enrolled or in a track
      that is paused or not started does NOT count as met (unlike other prerequisites). An inactive
      or unreadable one is reported only as 'unavailable', with no name and no minutes.
    * Held: a foundation prerequisite is unmet and the track's level is not 'comfortable'; or the
      level is unknown or 'not_started' and the topic lists no foundation prerequisite. A held topic
      is left out of this plan and reported; it can be planned once its foundations are done.
    * 'comfortable' unlocks the topic: its links to unmet foundations are dropped, so it does not wait
      for them. The foundations are not marked done and stay in the plan when otherwise plannable.
    * Foundations are planned by the ordinary rules: readable, unfinished ones of enrolled subjects
      and active tracks. Ones in a paused or not-started track are never added, only reported.
    * Holds cascade: an interview topic is also held ('prerequisite_held') when a prerequisite is a
      held interview topic, directly or through other interview topics, whatever its own level. It is
      reported with the missing foundations of those topics. NULL-stage and foundation topics keep the
      old rule (an unplanned prerequisite counts as met).
    * Only interview topics with a track have a level; one without a track is always unknown.
    """
    result = KnowledgeResult()
    interview = [r for r in picked_rows if r.get("stage") == STAGE_INTERVIEW]
    if not interview:
        return result

    met = met or {}
    levels = knowledge_levels(raw.knowledge, uid)
    for checked in checked_tracks or ():
        levels[checked] = "learning"
    planned_ids = {str(_uuid(r.get("id"))) for r in picked_rows}
    rows_by_id: dict[str, Mapping[str, Any]] = {}
    for r in [*raw.topics, *raw.prereq_topics]:
        rid = _uuid(r.get("id"))
        if rid and rid not in rows_by_id:
            rows_by_id[rid] = r

    def own_status(row: Mapping[str, Any]) -> str | None:
        progress: Mapping[str, Any] = next(
            (p for p in row.get("study_progress") or [] if _uuid(p.get("user_id")) == uid), {}
        )
        return progress.get("status") if isinstance(progress.get("status"), str) else None

    def foundation_state(fid: str) -> dict[str, Any] | None:
        """None when ``fid`` is not a foundation (or does not exist); else its report entry, with
        status 'done' when met."""
        row = rows_by_id.get(fid)
        if row is None or row.get("stage") != STAGE_FOUNDATION:
            return None
        status = own_status(row)
        # Inactive and unreadable look the same to the student: one neutral status, nothing else.
        visible = row.get("is_active") is True and _readable(row, uid, campus_id)
        if status == "done":
            state = "done"
        elif fid in met:
            state = met[fid]
        elif fid in planned_ids:
            state = status if status in ("todo", "in_progress") else "todo"
        elif not visible:
            state = "unavailable"
        elif status == "skipped":
            state = "skipped"
        elif isinstance(row.get("track"), str) and row.get("track") in paused_tracks:
            state = "track_paused"
        elif isinstance(row.get("track"), str) and row.get("track") not in active_tracks:
            state = "track_not_started"
        elif row.get("scope") != "student" and _subject_key(row) is not None and _subject_key(row) not in by_subject:
            state = "not_enrolled"
        else:
            state = "not_planned"  # e.g. its exam has passed
        return {
            "id": fid,
            "name": (str(row.get("name") or "").strip() or None) if visible else None,
            "status": state,
            "minutes": min(6000, max(1, _int(row.get("est_minutes")) or 1)) if visible else None,
            "in_plan": fid in planned_ids,
        }

    # 1. Each interview topic on its own: its foundations, and whether it is held.
    info: dict[str, dict[str, Any]] = {}
    for row in interview:
        tid = str(_uuid(row.get("id")))
        track = row.get("track") if isinstance(row.get("track"), str) else None
        level = levels.get(track) if track is not None else None
        foundations: list[dict[str, Any]] = []
        links: list[str] = []
        for link in row.get("study_topic_prereqs") or []:
            p = _uuid(link.get("prereq_id"))
            if p and p != tid:
                links.append(p)
                state = foundation_state(p)
                if state is not None and all(f["id"] != p for f in foundations):
                    foundations.append(state)
        unmet = [f for f in foundations if f["status"] not in _MET_STATES]
        reason: str | None = None
        if unmet and level != "comfortable":
            reason = "foundations_not_done"
        elif not foundations and level in (None, "not_started"):
            reason = "level_unknown" if level is None else "level_not_started"
        shown = "level_check" if track in (checked_tracks or ()) else level
        info[tid] = {"row": row, "track": track, "level": shown, "unmet": unmet, "reason": reason, "links": links}

    # 2. Cascade: an interview topic is also held when a prerequisite is a held interview topic,
    # directly or through other interview topics. Only links between interview topics count; a
    # NULL-stage or foundation topic in between keeps the old rule. The held set only grows, so this
    # ends after at most len(info) rounds, prerequisite cycles included.
    iv_links = {tid: [p for p in i["links"] if p in info] for tid, i in info.items()}
    held = {tid for tid, i in info.items() if i["reason"] is not None}
    changed = True
    while changed:
        changed = False
        for tid in sorted(info):
            if tid not in held and any(p in held for p in iv_links[tid]):
                held.add(tid)
                info[tid]["reason"] = "prerequisite_held"
                changed = True

    def inherited(tid: str) -> tuple[list[dict[str, Any]], list[str]]:
        """Unmet foundations of every held interview topic this one depends on, through held
        interview topics only (visited set: safe on cycles), and the held prerequisites it names."""
        found: list[dict[str, Any]] = []
        seen = {tid}
        stack = [p for p in iv_links[tid] if p in held]
        direct = sorted(set(stack))
        while stack:
            p = stack.pop()
            if p in seen:
                continue
            seen.add(p)
            found.extend(info[p]["unmet"])
            stack.extend(q for q in iv_links[p] if q in held and q not in seen)
        return found, direct

    # 3. Report.
    gaps: dict[str | None, dict[str, Any]] = {}
    for tid in sorted(info):
        i = info[tid]
        reason, unmet = i["reason"], list(i["unmet"])
        held_prereqs: list[str] = []
        if reason == "prerequisite_held":
            extra, held_prereqs = inherited(tid)
            unmet += extra
        if reason is None and not unmet:
            continue  # nothing held, nothing missing
        if reason is None:  # comfortable with unmet foundations: planned without waiting for them
            result.unlocked[tid] = {f["id"] for f in unmet}
        else:
            result.held.add(tid)

        track, row = i["track"], i["row"]
        gap = gaps.setdefault(
            track,
            {"track": track, "track_name": track_short_name(track), "level": i["level"] or "unknown",
             "held_topics": [], "missing_foundations": []},
        )
        if reason is not None:
            entry: dict[str, Any] = {"id": tid, "name": str(row.get("name") or "").strip() or "Study topic",
                                     "reason": reason, "_sort": (_int(row.get("sort_order")) or 0, tid)}
            if held_prereqs:
                entry["held_prerequisites"] = held_prereqs
            gap["held_topics"].append(entry)
        for f in unmet:
            if all(m["id"] != f["id"] for m in gap["missing_foundations"]):
                gap["missing_foundations"].append(dict(f))

    for gap in gaps.values():
        gap["held_topics"].sort(key=lambda h: h.pop("_sort"))
        gap["missing_foundations"].sort(key=lambda f: (f["name"] is None, f["name"] or "", f["id"]))
        known = [f["minutes"] for f in gap["missing_foundations"] if f["minutes"] is not None]
        gap["foundation_minutes"] = sum(known) if known else None
        gap["foundation_minutes_complete"] = len(known) == len(gap["missing_foundations"])
    result.gaps = sorted(gaps.values(), key=lambda g: (g["track"] is None, g["track"] or ""))
    return result


def _subject_key(row: Mapping[str, Any]) -> tuple[str, str] | None:
    if _uuid(row.get("subject_id")):
        return ("subject", str(_uuid(row.get("subject_id"))))
    if _uuid(row.get("custom_subject_id")):
        return ("custom", str(_uuid(row.get("custom_subject_id"))))
    return None


# --------------------------------------------------------------------------- #
# Planning
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class PlanSetup:
    """Everything the planner needs apart from topics, so options can re-run it."""

    today: date
    stated: dict[int, int]
    fixed: tuple[ExistingTask, ...]  # student tasks and today's nova tasks (not the elapsed block)
    focused_today: int
    minutes_left: int


def elapsed_block_minutes(setup: PlanSetup, stated: Mapping[int, int]) -> int:
    """Today's minutes that are already used up: focused, or past the point where 23:00 still fits."""
    cap = stated.get(setup.today.weekday(), 0)
    return max(0, setup.focused_today, cap - setup.minutes_left)


def run_planner(
    topics: Sequence[StudyTopic],
    setup: PlanSetup,
    *,
    stated: Mapping[int, int] | None = None,
    skip: Iterable[str] = (),
    shift: Mapping[str, int] | None = None,
) -> PlacementPlan:
    """One planner run. ``skip`` leaves topics out (a skipped prerequisite counts as met);
    ``shift`` moves topic deadlines by a number of days."""
    stated = dict(stated if stated is not None else setup.stated)
    skipped = set(skip)
    kept = {t.id for t in topics if t.id not in skipped}
    shift = shift or {}
    planner_topics = [
        Topic(
            id=t.id,
            subject=t.group,
            est_minutes=t.est_minutes,
            prerequisites=tuple(p for p in t.prereqs if p in kept),
            deadline=(t.deadline.day + timedelta(days=shift.get(t.id, 0))) if t.deadline else None,
            template_order=t.sort_order,
            status=t.status,
            focused_minutes=t.focused_minutes,
            counter_done=t.counter_done,
            counter_total=t.counter_total,
        )
        for t in topics
        if t.id in kept
    ]
    fixed = [
        task if task.topic_id is None or task.topic_id in kept else replace(task, topic_id=None)
        for task in setup.fixed
    ]
    block = elapsed_block_minutes(setup, stated)
    if block > 0:
        fixed.append(ExistingTask(ELAPSED_BLOCK_ID, None, setup.today, block, student_created=True))
    return replan_missed(
        PlannerInput(topics=planner_topics, today=setup.today, stated_minutes=stated, existing_tasks=fixed)
    )


def hard_view(topics: Sequence[StudyTopic]) -> list[StudyTopic]:
    """The topics with their soft (track week) dates taken away."""
    return [replace(t, deadline=None) if t.deadline is not None and not t.deadline.hard else t for t in topics]


def needed_before(topics: Sequence[StudyTopic]) -> dict[str, tuple[date, str]]:
    """For each prerequisite: the earliest hard date among the topics that need it, directly or
    indirectly, and the name of that topic."""
    by_id = {t.id: t for t in topics}
    out: dict[str, tuple[date, str]] = {}
    for t in sorted(topics, key=lambda x: (x.sort_order, x.id)):
        if t.deadline is None or not t.deadline.hard:
            continue
        mark = (t.deadline.day, t.name)
        stack, seen = list(t.prereqs), set()
        while stack:
            p = stack.pop()
            if p in seen or p not in by_id:
                continue
            seen.add(p)
            if p not in out or mark[0] < out[p][0]:
                out[p] = mark
            stack.extend(by_id[p].prereqs)
    return out


def dated_prerequisites(topics: Sequence[StudyTopic]) -> list[StudyTopic]:
    """Each prerequisite takes the earliest hard date among the topics that need it, when that is
    earlier than its own date (or it has none). The planner orders by a topic's OWN date, so an
    undated or later-dated prerequisite is otherwise planned after unrelated dated work."""
    marks = needed_before(topics)
    out = []
    for t in topics:
        mark = marks.get(t.id)
        if mark is not None and (t.deadline is None or t.deadline.day > mark[0]):
            t = replace(t, deadline=Deadline(mark[0], "needed", mark[1]))
        out.append(t)
    return out


def _modified(topics: Sequence[StudyTopic], skip: Iterable[str] = (), shift: Mapping[str, int] | None = None
              ) -> list[StudyTopic]:
    """The topics with some left out (a left-out prerequisite counts as met) and some dates moved."""
    skipped, shift = set(skip), shift or {}
    out = []
    for t in topics:
        if t.id in skipped:
            continue
        n = shift.get(t.id, 0)
        if n and t.deadline is not None:
            t = replace(t, deadline=replace(t.deadline, day=t.deadline.day + timedelta(days=n)))
        out.append(t)
    return out


def _missed(plan: PlacementPlan, topics: Sequence[StudyTopic]) -> tuple[tuple[str, ...], tuple[str, ...]]:
    """(hard, soft) topics whose OWN date the scheduled plan misses, completion projected past the
    week. One pass over the topics per plan."""
    hard: list[str] = []
    soft: list[str] = []
    for t in topics:
        if t.deadline is None:
            continue
        summary = plan.summaries.get(t.id)
        if summary is None or summary.remaining_minutes == 0:
            continue
        if summary.completion is None or summary.completion > t.deadline.day:
            (hard if t.deadline.hard else soft).append(t.id)
    return tuple(hard), tuple(soft)


@dataclass(frozen=True)
class Evaluation:
    plan: PlacementPlan
    status: str
    hard_missed: tuple[str, ...]
    soft_missed: tuple[str, ...]
    variant: str  # "normal", "no_track_dates", "dated_prerequisites", "no_track_dates+dated_prerequisites"


def evaluate(topics: Sequence[StudyTopic], setup: PlanSetup, *, stated: Mapping[int, int] | None = None) -> Evaluation:
    """The plan to use and its status, judged on ``topics``' own dates.

    When the normal plan misses a hard date (exam or own target_date), other plans are tried, and
    one is used only if it misses fewer hard dates: without track dates (track work yields), with
    prerequisites dated early (see :func:`dated_prerequisites`), and both. Status comes from the
    plan used: infeasible when it misses a hard date; missing only track dates is at_risk.
    """
    plan = run_planner(topics, setup, stated=stated)
    hard, soft = _missed(plan, topics)
    variant = "normal"
    if hard:
        tries: list[tuple[str, list[StudyTopic]]] = []
        no_tracks = hard_view(topics)
        has_soft = no_tracks != list(topics)
        if has_soft:
            tries.append(("no_track_dates", no_tracks))
        tries.append(("dated_prerequisites", dated_prerequisites(topics)))
        if has_soft:
            tries.append(("no_track_dates+dated_prerequisites", dated_prerequisites(no_tracks)))
        for name, alt in tries:
            if alt == list(topics):
                continue  # nothing to change: same plan
            alt_plan = run_planner(alt, setup, stated=stated)
            alt_hard, alt_soft = _missed(alt_plan, topics)
            if len(alt_hard) < len(hard):
                plan, hard, soft, variant = alt_plan, alt_hard, alt_soft, name
            if not hard:
                break
    if hard:
        status = "infeasible"
    elif plan.status == "infeasible":
        status = "at_risk"  # only track dates are missed
    else:
        status = plan.status
    if status == "on_track" and soft:
        status = "at_risk"
    return Evaluation(plan, status, hard, soft, variant)


def _works(ev: Evaluation) -> bool:
    return ev.status != "infeasible"


def _smallest(lo: int, hi: int, works: Callable[[int], bool]) -> int | None:
    """Smallest n in lo..hi with works(n), by bisection (more never hurts in practice).

    Whatever it returns has itself been run through ``works``, so the answer is proved even if the
    search skipped past a smaller one."""
    seen: dict[int, bool] = {}

    def ok(n: int) -> bool:
        if n not in seen:
            seen[n] = works(n)
        return seen[n]

    if hi < lo or not ok(hi):
        return None
    while lo < hi:
        mid = (lo + hi) // 2
        if ok(mid):
            hi = mid
        else:
            lo = mid + 1
    return lo if ok(lo) else None


def infeasible_options(topics: Sequence[StudyTopic], setup: PlanSetup, ev: Evaluation) -> list[dict[str, Any]]:
    """Computed ways out of an infeasible plan (one that misses a hard date). Each option is proved
    by :func:`evaluate`, the same procedure that chose the plan, so it is judged the same way."""
    names = {t.id: t.name for t in topics}
    options: list[dict[str, Any]] = []

    # 1. Fewest extra minutes per study day, in steps of 15 (rest days stay rest days).
    study_days = [w for w, m in setup.stated.items() if m > 0]
    if study_days:
        max_steps = max(0, math.ceil((MAX_DAY_MINUTES - min(setup.stated[w] for w in study_days)) / MINUTE_STEP))

        def more(steps: int) -> dict[int, int]:
            return {
                w: (min(MAX_DAY_MINUTES, m + steps * MINUTE_STEP) if w in study_days else m)
                for w, m in setup.stated.items()
            }

        steps = _smallest(1, max_steps, lambda k: _works(evaluate(topics, setup, stated=more(k))))
        if steps is not None:
            options.append({"kind": "more_minutes", "extra_minutes_per_day": steps * MINUTE_STEP})

    # 2. Optional topics to skip: all of them first, then put back what still fits. Every set
    # kept below has passed. The planner orders by deadline and puts undated work last, so an
    # optional topic with no date that nothing depends on never makes anything late.
    needed_by_others = {p for t in topics for p in t.prereqs}
    optional = [t for t in topics if t.is_optional and (t.deadline is not None or t.id in needed_by_others)]
    if optional and _works(evaluate(_modified(topics, skip=[t.id for t in optional]), setup)):
        skip = [t.id for t in optional]
        # Put back the ones due soonest first: skipping late-dated work is the smaller loss.
        order = sorted(optional, key=lambda t: (t.deadline.day if t.deadline else date.max, t.sort_order, t.id))
        for t in order[:MAX_OPTIONAL_TRIES]:
            trial = [x for x in skip if x != t.id]
            if _works(evaluate(_modified(topics, skip=trial), setup)):
                skip = trial
        if skip:
            options.append(
                {
                    "kind": "skip_optional",
                    "topic_ids": sorted(skip),
                    "topics": [names[x] for x in sorted(skip, key=lambda x: names[x])],
                }
            )

    # 3. Move the missed hard dates by the fewest days (track dates are never offered).
    movable = sorted(ev.hard_missed)
    if movable:

        def shifted(n: int) -> dict[str, int]:
            return dict.fromkeys(movable, n)

        days = _smallest(1, MAX_DATE_SHIFT_DAYS, lambda n: _works(evaluate(_modified(topics, shift=shifted(n)), setup)))
        if days is not None:
            options.append(
                {
                    "kind": "move_date",
                    "days": days,
                    "topic_ids": movable,
                    "topics": [names[x] for x in sorted(movable, key=lambda x: names[x])],
                }
            )
    return options


def binding_deadlines(topics: Sequence[StudyTopic]) -> dict[str, Deadline]:
    """For each topic: the earliest hard date among itself and the topics that need it, directly or
    indirectly. Ties go to the topic first in sort order, as in :func:`needed_before`."""
    by_id = {t.id: t for t in topics}
    out: dict[str, Deadline] = {}
    for t in sorted(topics, key=lambda x: (x.sort_order, x.id)):
        d = t.deadline
        if d is None or not d.hard:
            continue
        if d.kind == "target" and not d.label:
            d = replace(d, label=t.name)
        stack, seen = [t.id], set()
        while stack:
            p = stack.pop()
            if p in seen or p not in by_id:
                continue
            seen.add(p)
            if p not in out or d.day < out[p].day:
                out[p] = d
            stack.extend(by_id[p].prereqs)
    return out


def _with_waiting(setup: PlanSetup, start: date) -> PlanSetup:
    """``setup`` with every day before ``start`` filled up: one block per day takes the minutes its
    fixed tasks (and today's used-up time) leave free, so the planner places nothing there. The
    blocks have no topic and ids that sort after every real id, so the status run counts the real
    tasks of a day first. In memory only: never saved or returned."""
    taken: dict[date, int] = {setup.today: elapsed_block_minutes(setup, setup.stated)}
    for f in setup.fixed:
        taken[f.planned_for] = taken.get(f.planned_for, 0) + f.minutes
    filler: list[ExistingTask] = []
    day = setup.today
    while day < start:
        free = setup.stated.get(day.weekday(), 0) - taken.get(day, 0)
        if free > 0:
            filler.append(ExistingTask(f"~waiting~{day.isoformat()}", None, day, free))
        day += timedelta(days=1)
    return replace(setup, fixed=setup.fixed + tuple(filler))


def _latest_start_bound(view: Sequence[StudyTopic], setup: PlanSetup) -> date:
    """A day the start can never be later than, from minutes alone: all work due by a hard date must
    fit in the minutes the status run has free (85% of a day) from the start to that date. Work is
    counted low (every fixed minute of a topic counts as done) and room high (no piece sizes), so a
    start after this day misses a date in every planner run. It only narrows the search; every
    answer is still proved by :func:`evaluate`. ``today - 1`` when even today cannot fit."""
    cfg = DEFAULT_CONFIG
    planner_topics = [
        Topic(id=t.id, subject=t.group, est_minutes=t.est_minutes, status=t.status, focused_minutes=t.focused_minutes,
              counter_done=t.counter_done, counter_total=t.counter_total)
        for t in view
    ]
    pace = estimate_pace(planner_topics, cfg)
    fixed_on_topic: dict[str, int] = {}
    fixed_on_day: dict[date, int] = {setup.today: elapsed_block_minutes(setup, setup.stated)}
    for f in setup.fixed:
        if f.planned_for < setup.today:
            continue
        fixed_on_day[f.planned_for] = fixed_on_day.get(f.planned_for, 0) + f.minutes
        if f.topic_id is not None:
            fixed_on_topic[f.topic_id] = fixed_on_topic.get(f.topic_id, 0) + f.minutes
    due: dict[date, int] = {}
    for t, pt in zip(view, planner_topics, strict=True):
        if t.deadline is None:
            continue
        work = max(0, remaining_minutes(pt, pace, cfg) - fixed_on_topic.get(t.id, 0))
        if work:
            due[t.deadline.day] = due.get(t.deadline.day, 0) + work
    if not due:
        return max(setup.today, max((t.deadline.day for t in view if t.deadline), default=setup.today))

    def room(day: date) -> int:
        usable = math.floor(setup.stated.get(day.weekday(), 0) * cfg.status_fraction + 1e-9)
        return max(0, usable - fixed_on_day.get(day, 0))

    # Per date: the latest start whose room up to that date holds all work due by it.
    bound = max(due)
    total = 0
    for dl in sorted(due):
        total += due[dl]
        start, have = dl, room(dl)
        while have < total and start >= setup.today:
            start -= timedelta(days=1)
            have += room(start)
        if start < setup.today:
            return setup.today - timedelta(days=1)
        bound = min(bound, start)
    return bound


@dataclass(frozen=True)
class StartBy:
    day: date
    limited_by: Deadline


def start_by(topics: Sequence[StudyTopic], setup: PlanSetup) -> StartBy | None:
    """The latest day the student can start dated work, doing none of it before, and the plan is
    still on_track; and the earliest hard date at risk when starting a day later.

    Judged on hard dates only: track dates are taken away and prerequisites dated early
    (:func:`dated_prerequisites`), with every topic kept so the learned pace is the same. Waiting is
    modelled by blocks that fill each earlier day (see :func:`_with_waiting`); the student's tasks,
    today's frozen tasks and goal blocks stay. The day is found by search up to the last hard date,
    each try run through :func:`evaluate`. None when there is no hard-dated work or no study hours.
    Pure: the plan that is returned is never touched.
    """
    view = dated_prerequisites(hard_view(topics))
    hard = [t.deadline for t in hard_view(topics) if t.deadline is not None]
    if not hard or sum(setup.stated.values()) <= 0:
        return None
    binding = binding_deadlines(topics)
    last = max(d.day for d in hard)
    tried: dict[date, Evaluation] = {}

    def run(start: date) -> Evaluation:
        if start not in tried:
            tried[start] = evaluate(view, _with_waiting(setup, start))
        return tried[start]

    def works(start: date) -> bool:
        return run(start).status == "on_track"

    # Largest start in today..hi that works: try the bound first, then step down in doubling steps
    # and bisect. A later start never makes the plan easier, so the answer is the last day that works.
    hi = min(last, _latest_start_bound(view, setup))
    found: date | None = None
    if hi >= setup.today:
        if works(hi):
            found = hi
        else:
            bad, step = hi, 1
            while found is None:
                probe = max(setup.today, hi - timedelta(days=step))
                if works(probe):
                    found = probe
                elif probe == setup.today:
                    break
                else:
                    bad, step = probe, step * 2
            if found is not None:
                lo = found
                while (bad - lo).days > 1:
                    mid = lo + timedelta(days=(bad - lo).days // 2)
                    if works(mid):
                        lo = mid
                    else:
                        bad = mid
                found = lo
    day = found or setup.today

    after = run(day + timedelta(days=1))
    late = set(after.hard_missed) | set(after.soft_missed) | set(after.plan.affected_topics)
    at_risk = [binding[t] for t in late if t in binding]
    if at_risk:
        limit = min(at_risk, key=lambda d: (d.day, d.label))
    else:  # not expected: a later start that fails names some hard date; take the next one due
        upcoming = sorted(set(binding.values()), key=lambda d: (d.day < day, d.day, d.label))
        limit = upcoming[0]
    return StartBy(day, limit)


def start_by_response(found: StartBy | None) -> dict[str, Any] | None:
    if found is None:
        return None
    d = found.limited_by
    shown = d.exam_date if d.kind == "exam" and d.exam_date is not None else d.day
    return {"date": found.day.isoformat(), "limited_by": {"label": d.label, "date": shown.isoformat()}}


def merge_small_pieces(pieces: Sequence[PlannedTask]) -> list[PlannedTask]:
    """Fold a planned piece under 25 minutes into the nearest piece of the same topic on the same
    day (the one before it, else the one after), when the result is at most 75 minutes.

    Fixed tasks are never touched, and minutes only move between pieces of one day, so every
    day's total stays the same."""
    out = list(pieces)
    changed = True
    while changed:
        changed = False
        for i, small in enumerate(out):
            if small.fixed or small.minutes >= SMALL_PIECE_MINUTES:
                continue
            same = [j for j, q in enumerate(out)
                    if j != i and not q.fixed and q.day == small.day and q.topic_id == small.topic_id]
            near = [j for j in same if j < i][-1:] + [j for j in same if j > i][:1]
            for j in near:
                target = out[j]
                if target.minutes + small.minutes <= MERGED_PIECE_MAX:
                    reason = dict(target.reason)
                    reason["piece_minutes"] = target.minutes + small.minutes
                    reason["final_piece"] = bool(target.reason.get("final_piece") or small.reason.get("final_piece"))
                    out[j] = replace(target, minutes=target.minutes + small.minutes, reason=reason)
                    del out[i]
                    changed = True
                    break
            if changed:
                break
    return out


# --------------------------------------------------------------------------- #
# Reasons
# --------------------------------------------------------------------------- #


def reason_text(
    topic: StudyTopic,
    day: date,
    by_id: Mapping[str, StudyTopic],
    plan_reason: Mapping[str, Any],
    needed: Mapping[str, tuple[date, str]] | None = None,
) -> str:
    """One short plain sentence from a fixed template, relative to the task's own day, so the text of
    an unchanged task never changes from one day to the next."""
    d = topic.deadline
    if d is not None:
        if d.kind == "exam" and d.exam_date is not None:
            n = (d.exam_date - day).days
            if n <= 0:
                return f"{d.label} is today"
            return f"{d.label} is tomorrow" if n == 1 else f"{d.label} is in {_days(n)}"
        n = (d.day - day).days
        label = (track_name(d.label) or d.label) if d.kind == "week" else d.label
        if d.kind == "week" and d.shifted_weeks:
            what = f"Catching up on {label}"
            if n < 0:
                return f"{what}: {_days(-n)} late"
            if n == 0:
                return f"{what}: due today"
            return f"{what}: due tomorrow" if n == 1 else f"{what}: due in {_days(n)}"
        if d.kind == "week":
            what = f"Week {d.week} of {label}"
            if n < 0:
                return f"{what} ended {_days(-n)} ago"
            return f"{what} ends today" if n == 0 else f"{what} ends in {_days(n)}"
        if n < 0:
            return f"Was due {_days(-n)} ago"
        if n == 0:
            return "Due today"
        return "Due tomorrow" if n == 1 else f"Due in {_days(n)}"
    if needed and topic.id in needed:
        return f"Needed before {needed[topic.id][1]}"
    source = plan_reason.get("deadline_from")
    if isinstance(source, str) and source in by_id and source != topic.id:
        return f"Needed before {by_id[source].name}"
    unlocks = [u for u in plan_reason.get("unlocks") or [] if u in by_id]
    if unlocks:
        return f"Unlocks {by_id[unlocks[0]].name}"
    return "No set date: steady progress"


# --------------------------------------------------------------------------- #
# Weekly goal minimums
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class Goal:
    """A weekly goal of this student: a confirmed, unpaused ``career_units`` row with
    ``weekly_minutes`` set. ``title`` is the unit's name."""

    id: str
    title: str
    weekly_minutes: int

    @property
    def key(self) -> str:
        """How a goal is matched to its tasks: the title, trimmed, ignoring case."""
        return goal_key(self.title)


@dataclass(frozen=True)
class GoalBlock:
    goal: Goal
    day: date
    minutes: int


@dataclass
class GoalReservation:
    blocks: list[GoalBlock] = field(default_factory=list)  # in goal order, then day order
    short: dict[str, int] = field(default_factory=dict)  # goal id -> minutes of its minimum not placed


def goal_key(title: Any) -> str:
    return title.strip().lower() if isinstance(title, str) else ""


def student_goals(profile: Mapping[str, Any] | None, user_id: str) -> list[Goal]:
    """The student's weekly goals from the profile read (``career_units``), oldest first. Only
    confirmed, unpaused units with ``weekly_minutes`` set count: a paused goal reserves no time.
    Rows of another student (or with no owner) are never used; a row that breaks the table's checks
    is skipped, and so is a second row with the same name ignoring case."""
    if not profile or _uuid(profile.get("id")) not in (None, user_id):
        return []
    rows = [
        g for g in profile.get("career_units") or []
        if isinstance(g, Mapping) and _uuid(g.get("user_id")) == user_id
        and g.get("confirmed_at") is not None and g.get("paused_at") is None
        and g.get("weekly_minutes") is not None
    ]
    rows.sort(key=lambda g: (str(g.get("created_at") or ""), str(_uuid(g.get("id")) or "")))
    out: list[Goal] = []
    seen: set[str] = set()
    for g in rows:
        gid, title, minutes = _uuid(g.get("id")), g.get("name"), _int(g.get("weekly_minutes"))
        if gid is None or not isinstance(title, str) or minutes is None:
            continue
        title = title.strip()
        if not 1 <= len(title) <= 60 or not 15 <= minutes <= 3000 or goal_key(title) in seen:
            continue
        seen.add(goal_key(title))
        out.append(Goal(gid, title, minutes))
    return out


def goal_task_key(task: Mapping[str, Any] | None) -> str | None:
    """The goal key of a task that may belong to a goal (a Nova task with no study topic); None
    for any other task."""
    if not task or task.get("origin") != "nova" or task.get("study_topic_id") is not None:
        return None
    return goal_key(task.get("title")) or None


def _round_up_step(minutes: int) -> int:
    return -(-max(0, minutes) // MINUTE_STEP) * MINUTE_STEP


def _round_down_step(minutes: int) -> int:
    return max(0, minutes) // MINUTE_STEP * MINUTE_STEP


def spread_minutes(total: int, days: Sequence[date]) -> dict[date, int]:
    """``total`` minutes (rounded up to 15) over ``days`` in 15-minute steps, earliest days first.
    Each block is at least 30 minutes (the smallest step of 15 that is 25 or more) when ``total``
    allows it: fewer days are used rather than blocks under 25."""
    units = _round_up_step(total) // MINUTE_STEP
    if units == 0 or not days:
        return {}
    per_block = -(-SMALL_PIECE_MINUTES // MINUTE_STEP)
    k = min(len(days), max(1, units // per_block))
    q, r = divmod(units, k)
    return {d: (q + (1 if i < r else 0)) * MINUTE_STEP for i, d in enumerate(days[:k])}


def reserve_goal_time(
    goals: Sequence[Goal],
    today: date,
    stated: Mapping[int, int],
    free: Mapping[date, int],
    focused_before: Mapping[str, int],
    held_today: Mapping[str, int],
) -> GoalReservation:
    """Time for each goal, before any topic is planned. Pure.

    Per calendar week (Monday to Sunday) in the plan's 7 days, a goal needs ``weekly_minutes`` minus
    its focused minutes earlier that week (``focused_before``, current week only). Today counts what
    is already done or planned today (``held_today``: focused today plus today's pending goal tasks,
    which are frozen), so a repeated request adds nothing. The need is spread over the week's
    remaining study days (see :func:`spread_minutes`); a day never gets more than ``free``, its
    minutes left after the student's own tasks (and today's fixed tasks and used-up time), shared by
    the goals in order. What does not fit on its day moves to another day of the same week; what fits
    nowhere is ``short``. Days of next week after the plan's last day keep their share for a later
    plan. Goals with nothing left this week get no blocks.
    """
    until = today + timedelta(days=HORIZON_DAYS - 1)
    room = {d: max(0, m) for d, m in free.items()}
    mondays = sorted({today + timedelta(days=i - (today + timedelta(days=i)).weekday()) for i in range(HORIZON_DAYS)})
    out = GoalReservation()
    for goal in goals:
        placed: dict[date, int] = {}
        short = 0
        for monday in mondays:
            current = monday <= today
            study = [
                d for d in (monday + timedelta(days=i) for i in range(7))
                if d >= today and stated.get(d.weekday(), 0) > 0
            ]
            base = max(0, goal.weekly_minutes - (focused_before.get(goal.key, 0) if current else 0))
            have = held_today.get(goal.key, 0) if current else 0
            need = max(0, base - have)
            if need == 0:
                continue
            got: dict[date, int] = {}

            def put(day: date, minutes: int, small_ok: bool = False) -> int:
                """Place up to ``minutes`` on ``day``. A block cut below 25 minutes by the day's room
                is left out unless ``small_ok``: the time goes to another day instead."""
                p = min(minutes, _round_down_step(room.get(day, 0)))
                if p < minutes and p < SMALL_PIECE_MINUTES and not small_ok and day not in got:
                    return 0
                if p > 0:
                    got[day] = got.get(day, 0) + p
                    room[day] -= p
                return p

            later = study
            if today in study:
                # Today's share of the whole week, less what today already holds.
                want = _round_up_step(spread_minutes(base, study).get(today, 0) - have)
                put(today, want)
                later = [d for d in study if d != today]
            rest = max(0, need - sum(got.values()))
            deferred = 0
            leftover = 0
            for d, share in spread_minutes(rest, later).items():
                if d > until:
                    deferred += share  # planned by a later request
                else:
                    leftover += share - put(d, share)
            inside = [d for d in later if d <= until]
            # Days that already have a block first, then new blocks of 25 minutes or more, and only
            # then short blocks: meeting the minimum comes before the block size.
            for small_ok in (False, True):
                for d in [d for d in inside if d in got] + [d for d in inside if d not in got]:
                    if leftover <= 0:
                        break
                    leftover -= put(d, leftover, small_ok)
            if leftover > 0 and any(d > until for d in later):
                deferred += leftover
                leftover = 0
            short += max(0, need - sum(got.values()) - deferred)
            for d, m in got.items():
                placed[d] = placed.get(d, 0) + m
        out.blocks.extend(GoalBlock(goal, d, m) for d, m in sorted(placed.items()))
        if short > 0:
            out.short[goal.id] = short
    return out


def goal_task_id(user_id: str, request_id: str, goal_id: str, day: date, attempt: int = 0) -> str:
    name = f"{user_id}:{request_id}:goal:{goal_id}:{day.isoformat()}" + (f":{attempt}" if attempt else "")
    return str(uuid.uuid5(ID_NAMESPACE, name))


def goal_reason(goal: Goal) -> str:
    """Fixed text: it changes only when the goal's minutes change."""
    return f"Weekly goal: {goal.weekly_minutes} min a week"


# --------------------------------------------------------------------------- #
# Holiday mode
# --------------------------------------------------------------------------- #

HOLIDAY_MIN_PREP, HOLIDAY_MAX_PREP = 30, 4200  # student_holidays_prep_check
_STATUS_RANK = {"on_track": 0, "at_risk": 1, "infeasible": 2}


@dataclass(frozen=True)
class Holiday:
    """The student's open ``student_holidays`` row (see the 20270104090000 migration)."""

    started_on: date
    keep_prep: bool
    prep_minutes_per_week: int | None
    exam_choices: Mapping[str, bool]  # exam id -> "Still prepare for this exam"

    def as_response(self) -> dict[str, Any]:
        return {"started_on": self.started_on.isoformat(), "keep_prep": self.keep_prep,
                "prep_minutes_per_week": self.prep_minutes_per_week}


def active_holiday(profile: Mapping[str, Any] | None, user_id: str, today: date) -> Holiday | None:
    """The holiday on today, from the profile read: this student's row with no ``ended_on`` that
    started today or earlier. A row that breaks the table's checks is ignored, so the plan is the
    normal one. None without a holiday."""
    if not profile or _uuid(profile.get("id")) not in (None, user_id):
        return None
    found: list[Holiday] = []
    for row in profile.get("student_holidays") or []:
        if not isinstance(row, Mapping) or _uuid(row.get("user_id")) != user_id or row.get("ended_on") is not None:
            continue
        started, keep = _date(row.get("started_on")), row.get("keep_prep")
        minutes = _int(row.get("prep_minutes_per_week"))
        if started is None or started > today or not isinstance(keep, bool):
            continue
        if keep and (minutes is None or not HOLIDAY_MIN_PREP <= minutes <= HOLIDAY_MAX_PREP):
            continue
        choices: dict[str, bool] = {}
        for e in row.get("student_holiday_exams") or []:
            eid = _uuid(e.get("exam_id")) if isinstance(e, Mapping) else None
            if eid and isinstance(e.get("keep_prep"), bool):
                choices[eid] = e["keep_prep"]
        found.append(Holiday(started, keep, minutes if keep else None, choices))
    if not found:
        return None
    return max(found, key=lambda h: h.started_on)  # the table allows one; the newest if not


def holiday_exam_choice(exam_ids: Iterable[str | None], holiday: Holiday) -> bool | None:
    """Whether a kept exam's prep stays planned: True when any of its rows was ticked, False when
    one was unticked and none ticked, None when no choice was saved (added after the holiday
    started; planned, as ticked is the default, and reported)."""
    saved = [holiday.exam_choices[e] for e in exam_ids if e and e in holiday.exam_choices]
    if any(saved):
        return True
    return False if saved else None


def holiday_capacity(weekly_minutes: int, stated: Mapping[int, int]) -> dict[int, int]:
    """The holiday prep minutes a week spread over the student's usual study days, in proportion
    to their usual minutes, in 15-minute steps (largest remainder first, ties to the earlier
    weekday), at most MAX_DAY_MINUTES a day. A day whose share is above that cap gets the cap,
    and the rest is shared the same way over the other study days. Days without usual study get
    none. What fits on no day is left out: the total is then below the minutes asked for (see
    plan_holiday's ``holiday_prep_over_day_cap``)."""
    days = [d for d in range(7) if stated.get(d, 0) > 0]
    out = {d: 0 for d in range(7)}
    total = sum(stated.get(d, 0) for d in days)
    if not days or total <= 0 or weekly_minutes <= 0:
        return out
    units = _round_down_step(weekly_minutes) // MINUTE_STEP
    cap = MAX_DAY_MINUTES // MINUTE_STEP
    got: dict[int, int] = {}
    free = list(days)  # days not yet at the cap
    share: dict[int, float] = {}
    while free:
        free_total = sum(stated[d] for d in free)
        left_units = units - sum(got.values())
        share = {d: left_units * stated[d] / free_total for d in free}
        over = [d for d in free if share[d] >= cap]
        if not over:
            break
        for d in over:
            got[d] = cap
        free = [d for d in free if d not in over]
    for d in free:
        got[d] = math.floor(share[d])
    left = units - sum(got.values())
    # Each free day's share is below the cap, so one more step still fits.
    for d in sorted(free, key=lambda d: (-(share[d] - math.floor(share[d])), d)):
        if left <= 0:
            break
        got[d] += 1
        left -= 1
    for d in days:
        out[d] = got[d] * MINUTE_STEP
    return out


# --------------------------------------------------------------------------- #
# Building the week
# --------------------------------------------------------------------------- #


@dataclass
class WeekPlan:
    status: str
    today: date
    until: date
    days: dict[str, list[dict[str, Any]]]
    payload: list[dict[str, Any]]  # what apply_study_plan receives
    changes: dict[str, Any]
    should_save: bool
    exams_without_topics: list[dict[str, Any]]
    options: list[dict[str, Any]]
    warnings: list[dict[str, Any]]
    minutes_short: int
    stats: dict[str, Any]
    behind_weeks: dict[str, int] = field(default_factory=dict)
    knowledge_gaps: list[dict[str, Any]] = field(default_factory=list)
    # The levels this plan was made with (track -> level, None = unknown), when they were read; the
    # save then refuses to apply the plan if any changed (apply_study_plan_checked). Not returned.
    levels_used: dict[str, str | None] | None = None
    # The latest day dated work can wait until (see start_by_response); None when not on_track.
    start_by: dict[str, Any] | None = None
    # What the level check and coding language changed (see level_check_state); None = not used,
    # and then the key is left out of the response.
    level_check: dict[str, Any] | None = None
    # What holiday mode changed (see plan_holiday); None without a holiday, and then the key is left
    # out of the response.
    holiday: dict[str, Any] | None = None

    def as_response(self) -> dict[str, Any]:
        body = {
            "status": self.status,
            "today": self.today.isoformat(),
            "until": self.until.isoformat(),
            "days": self.days,
            "changes": self.changes,
            "exams_without_topics": self.exams_without_topics,
            "behind_weeks": self.behind_weeks,
            "options": self.options,
            "warnings": self.warnings,
            "minutes_short": self.minutes_short,
            "knowledge_gaps": self.knowledge_gaps,
            "start_by": self.start_by,
        }
        if self.level_check is not None:
            body["level_check"] = self.level_check
        if self.holiday is not None:
            body["holiday"] = self.holiday
        return body


def _focus_floor(config: Sequence[Mapping[str, Any]], user_id: str) -> int:
    own = [c for c in config if c.get("key") == FOCUS_MIN_KEY and _uuid(c.get("user_id")) == user_id]
    glob = [c for c in config if c.get("key") == FOCUS_MIN_KEY and c.get("user_id") is None]
    for row in own + glob:
        v = _int(row.get("value"))
        if v is not None:
            return min(86400, max(FOCUS_FLOOR_SECONDS, v))
    return FOCUS_FLOOR_SECONDS


def _capacity(config: Sequence[Mapping[str, Any]], user_id: str) -> dict[int, int] | None:
    own = [c for c in config if c.get("key") == CAPACITY_KEY and _uuid(c.get("user_id")) == user_id]
    glob = [c for c in config if c.get("key") == CAPACITY_KEY and c.get("user_id") is None]
    for row in own + glob:
        minutes = weekday_minutes(row.get("value"))
        if minutes is not None:
            return minutes
    return None


def _task_minutes(task: Mapping[str, Any], logged_seconds: int = 0) -> int:
    """The task's timer in minutes, less [logged_seconds] already logged for it (timer blocks of a
    task not finished yet), never below 1."""
    remaining = max(0, (_int(task.get("timer_seconds")) or 60) - logged_seconds)
    return max(1, math.ceil(remaining / 60))


def _logged_by_task(activity: Sequence[Mapping[str, Any]], uid: str) -> dict[str, int]:
    """Seconds logged per task, every day: a task's timer blocks count on the day each was done,
    before the task is finished. The plan reserves only what is left of a pending task, so time
    already in today's focused minutes is not counted again."""
    out: dict[str, int] = {}
    for a in activity:
        tid = _uuid(a.get("task_id"))
        if tid is None or _uuid(a.get("user_id")) != uid:
            continue
        out[str(tid)] = out.get(str(tid), 0) + min(86400, max(0, _int(a.get("duration_seconds")) or 0))
    return out


@dataclass
class HolidayRun:
    planned: list[PlannedTask]
    status: str
    minutes_short: int
    warnings: list[dict[str, Any]]


def _as_fixed_pieces(tasks: Iterable[ExistingTask]) -> list[PlannedTask]:
    return [PlannedTask(t.planned_for, t.topic_id, None, t.minutes, True, t.student_created, t.id, {"kind": "fixed"})
            for t in tasks]


def plan_holiday(choice: TopicChoice, setup: PlanSetup, holiday: Holiday, placement_focused_today: int) -> HolidayRun:
    """The week during a holiday: two planner runs whose minutes never mix. Pure.

    * Kept exams: their topics on the student's usual hours (``setup.stated``), with the student's
      own tasks and every fixed task that is not placement prep, only as much as each topic still
      needs. A piece on or after its exam's date is not planned; an exam whose prep misses its date
      is reported (``holiday_exam_prep_short``), never dropped.
    * Placement prep (only when the student keeps prepping): track topics on
      :func:`holiday_capacity` of the chosen minutes a week, with today's pending prep tasks fixed.

    The status is the worse of the two runs (on_track with nothing to plan)."""
    exam_of = choice.holiday_exam_topics
    exam_topics = [t for t in choice.topics if t.id in exam_of]
    prep_topics = [t for t in choice.topics if t.id not in exam_of]
    prep_ids = {t.id for t in prep_topics}
    prep_fixed = tuple(f for f in setup.fixed if not f.student_created and f.topic_id in prep_ids)
    prep_fixed_ids = {f.id for f in prep_fixed}
    other_fixed = tuple(f for f in setup.fixed if f.id not in prep_fixed_ids)

    planned: list[PlannedTask] = []
    statuses: list[str] = []
    short = 0
    warnings: list[dict[str, Any]] = []

    if exam_topics:
        exam_setup = replace(setup, fixed=other_fixed,
                             focused_today=max(0, setup.focused_today - placement_focused_today))
        ev = evaluate(exam_topics, exam_setup)
        statuses.append(ev.status)
        short += ev.plan.minutes_short
        late: dict[tuple[str, str, str], int] = {}
        for piece in ev.plan.tasks:
            exam = exam_of.get(piece.topic_id or "") if not piece.fixed else None
            if exam is not None and piece.day.isoformat() >= exam["exam_date"]:
                key = (str(exam["user_subject_id"]), exam["exam_type"], exam["exam_date"])
                late[key] = late.get(key, 0) + piece.minutes
                continue
            planned.append(piece)
        missed: dict[tuple[str, str, str], dict[str, Any]] = {}
        for tid in ev.hard_missed:
            exam = exam_of.get(tid)
            if exam is not None:
                missed[(str(exam["user_subject_id"]), exam["exam_type"], exam["exam_date"])] = exam
        for t in exam_topics:  # exams with pieces past their date, even if the projection met it
            exam = exam_of[t.id]
            key = (str(exam["user_subject_id"]), exam["exam_type"], exam["exam_date"])
            if key in late:
                missed[key] = exam
        for key, exam in sorted(missed.items(), key=lambda kv: (kv[1]["exam_date"], kv[1]["subject"], kv[1]["exam_type"])):
            warnings.append({"code": "holiday_exam_prep_short", **exam, "minutes_not_planned": late.get(key, 0)})
        warnings.extend(w for w in ev.plan.warnings if w.get("code") != "above_usual_pace")
    else:
        planned.extend(_as_fixed_pieces(other_fixed))

    if prep_topics and holiday.keep_prep and holiday.prep_minutes_per_week:
        capacity = holiday_capacity(holiday.prep_minutes_per_week, setup.stated)
        asked, placed = _round_down_step(holiday.prep_minutes_per_week), sum(capacity.values())
        if placed < asked:  # more than MAX_DAY_MINUTES on every usual study day
            warnings.append({"code": "holiday_prep_over_day_cap", "minutes_per_week": asked,
                             "minutes_placed": placed, "minutes_not_planned": asked - placed})
        prep_setup = PlanSetup(setup.today, capacity, prep_fixed, placement_focused_today, setup.minutes_left)
        ev_prep = evaluate(prep_topics, prep_setup)
        statuses.append(ev_prep.status)
        short += ev_prep.plan.minutes_short
        planned.extend(ev_prep.plan.tasks)
        warnings.extend(w for w in ev_prep.plan.warnings if w.get("code") != "above_usual_pace")
    else:
        planned.extend(_as_fixed_pieces(prep_fixed))

    status = max(statuses, key=lambda st: _STATUS_RANK.get(st, 0)) if statuses else "on_track"
    return HolidayRun(planned, status, short, warnings)


def build_week_plan(
    raw: RawPlanData,
    user_id: str,
    local_now: datetime,
    request_id: str,
    server_today: date,
) -> WeekPlan:
    """Pure: the plan, the ids, the apply_study_plan payload and what would change."""
    uid = _uuid(user_id) or user_id
    today = local_now.date()
    until = today + timedelta(days=HORIZON_DAYS - 1)
    day_keys = [(today + timedelta(days=i)).isoformat() for i in range(HORIZON_DAYS)]

    own_tasks = [t for t in raw.tasks if _uuid(t.get("user_id")) == uid and _uuid(t.get("id"))]
    known_ids = {str(_uuid(t.get("id"))) for t in own_tasks}
    pending_nova = [
        {**t, "_day": _date(t.get("planned_for"))}
        for t in own_tasks
        if t.get("origin") == "nova" and t.get("status") == "pending" and _date(t.get("planned_for"))
    ]

    focused_today = 0
    for a in raw.activity:
        if _uuid(a.get("user_id")) == uid and _date(a.get("completed_on")) == today:
            focused_today += min(86400, max(0, _int(a.get("duration_seconds")) or 0))
    focused_today_min = focused_today // 60
    logged = _logged_by_task(raw.activity, uid)

    holiday = active_holiday(raw.profile, uid, today)
    choice = choose_topics(raw, uid, today, holiday)
    by_id = {t.id: t for t in choice.topics}
    stated = _capacity(raw.config, uid)
    floor = _focus_floor(raw.config, uid)

    def knowledge_report(
        days: Mapping[str, Sequence[Mapping[str, Any]]],
    ) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        """The gaps and the warnings, given the days returned. A held topic can still have a
        pending fixed task in those days (today's nova task, or the student's own task): such a
        topic is counted, so the warning names only held topics with nothing in the returned
        days. Only the report changes; which tasks are kept, saved or dropped does not."""
        kept_topics = {
            str(item.get("study_topic_id"))
            for day in days.values()
            for item in day
            if item.get("fixed") and item.get("study_topic_id") in choice.held_topics
        }
        report_warnings = list(choice.warnings)
        not_counted = len(choice.held_topics - kept_topics)
        if not_counted:
            report_warnings.append({"code": "held_topics_not_counted", "count": not_counted})
        return _mark_kept_tasks(choice.knowledge_gaps, kept_topics), report_warnings

    def empty(status: str) -> WeekPlan:
        no_days: dict[str, list[dict[str, Any]]] = {k: [] for k in day_keys}
        gaps, report_warnings = knowledge_report(no_days)
        return WeekPlan(status, today, until, no_days, [], _empty_changes(), False,
                        choice.exams_without_topics, [], report_warnings, 0, {"topics": len(choice.topics)},
                        dict(choice.behind_weeks), gaps, levels_used(raw, uid), level_check=choice.level_check)

    if not stated or sum(stated.values()) == 0:
        return empty("needs_hours")

    # Fixed: the student's pending tasks from today on, and today's pending nova tasks.
    fixed: list[ExistingTask] = []
    fixed_rows: dict[str, Mapping[str, Any]] = {}
    for t in own_tasks:
        day = _date(t.get("planned_for"))
        if day is None or not _is_fixed(t, today):
            continue
        is_student = t.get("origin") != "nova"
        topic_id = _uuid(t.get("study_topic_id"))
        tid = str(_uuid(t.get("id")))
        minutes = _task_minutes(t, logged.get(tid, 0))
        fixed.append(ExistingTask(tid, topic_id if topic_id in by_id else None, day, minutes, is_student))
        fixed_rows[tid] = t
    base_setup = PlanSetup(today, stated, tuple(fixed), focused_today_min, minutes_left_today(local_now))

    def goal_timer(minutes: int) -> int:
        return min(86400, max(floor, minutes * 60))

    # --- weekly goal minimums: reserved before topics, as fixed blocks the planner works around ---
    goals = student_goals(raw.profile, uid)
    paused_goals: list[Goal] = []
    if holiday is not None:
        # No goal is marked as placement prep, so every weekly goal waits until the holiday ends.
        # Nothing is written: the goals come back exactly as they were.
        paused_goals, goals = goals, []
    reservation = GoalReservation()
    goal_blocks: dict[str, GoalBlock] = {}  # task id -> block
    used: set[str] = set()  # task ids already given out in this plan
    if goals:
        keys = {g.key for g in goals}
        monday = today - timedelta(days=today.weekday())
        focused_before: dict[str, int] = {}  # seconds, this week before today
        held_today: dict[str, int] = {}  # minutes: focused today, then today's pending goal tasks
        for a in raw.activity:
            day = _date(a.get("completed_on"))
            task_row = a.get("tasks") if isinstance(a.get("tasks"), Mapping) else None
            key = goal_task_key(task_row)
            if _uuid(a.get("user_id")) != uid or key not in keys or day is None or not monday <= day <= today:
                continue
            secs = min(86400, max(0, _int(a.get("duration_seconds")) or 0))
            bucket = held_today if day == today else focused_before
            bucket[str(key)] = bucket.get(str(key), 0) + secs
        focused_before = {k: v // 60 for k, v in focused_before.items()}
        held_today = {k: v // 60 for k, v in held_today.items()}
        for t in pending_nova:
            key = goal_task_key(t)
            if key in keys and t["_day"] == today:
                left = _task_minutes(t, logged.get(str(_uuid(t.get("id"))), 0))
                held_today[str(key)] = held_today.get(str(key), 0) + left
        elapsed = elapsed_block_minutes(base_setup, stated)
        free: dict[date, int] = {}
        for i in range(HORIZON_DAYS):
            day = today + timedelta(days=i)
            taken = sum(f.minutes for f in fixed if f.planned_for == day) + (elapsed if day == today else 0)
            free[day] = max(0, stated.get(day.weekday(), 0) - taken)
        reservation = reserve_goal_time(goals, today, stated, free, focused_before, held_today)

        # Ids: a pending goal task of the same goal on the same day (not today's: those are frozen),
        # when its timer stays the same or gets shorter; else uuid5(user, request_id, goal, day).
        goal_candidates: dict[tuple[str, date], list[Mapping[str, Any]]] = {}
        for t in pending_nova:
            key = goal_task_key(t)
            if key in keys and today < t["_day"] <= until:
                goal_candidates.setdefault((str(key), t["_day"]), []).append(t)
        for block in reservation.blocks:
            fits = sorted(
                (r for r in goal_candidates.get((block.goal.key, block.day), [])
                 if str(_uuid(r.get("id"))) not in used and goal_timer(block.minutes) <= (_int(r.get("timer_seconds")) or 0)),
                key=lambda r: (abs(_task_minutes(r) - block.minutes), str(r.get("id"))),
            )
            if fits:
                gid = str(_uuid(fits[0].get("id")))
            else:
                attempt = 0
                gid = goal_task_id(uid, request_id, block.goal.id, block.day)
                while gid in known_ids or gid in used:
                    attempt += 1
                    gid = goal_task_id(uid, request_id, block.goal.id, block.day, attempt)
            used.add(gid)
            goal_blocks[gid] = block
    setup = replace(
        base_setup,
        fixed=base_setup.fixed + tuple(ExistingTask(gid, None, b.day, b.minutes) for gid, b in goal_blocks.items()),
    )

    ev: Evaluation | None = None
    holiday_run: HolidayRun | None = None
    if not choice.topics:
        plan = None
        status = "needs_topics" if holiday is None else "on_track"
        planned: list[PlannedTask] = []
        for task in fixed:  # still show the student's own tasks
            planned.append(PlannedTask(task.planned_for, task.topic_id, None, task.minutes, True,
                                       task.student_created, task.id, {"kind": "fixed"}))
    elif holiday is not None:
        placement_ids = {t.id for t in choice.topics if t.id not in choice.holiday_exam_topics}
        placement_focused = 0
        for a in raw.activity:
            task_row = a.get("tasks") if isinstance(a.get("tasks"), Mapping) else None
            if (_uuid(a.get("user_id")) == uid and _date(a.get("completed_on")) == today and task_row
                    and _uuid(task_row.get("study_topic_id")) in placement_ids):
                placement_focused += min(86400, max(0, _int(a.get("duration_seconds")) or 0))
        try:
            holiday_run = plan_holiday(choice, setup, holiday, placement_focused // 60)
        except PlannerValidationError:
            logger.exception("Planner rejected cleaned input")
            raise
        plan = None
        status = holiday_run.status
        planned = list(holiday_run.planned)
    else:
        try:
            ev = evaluate(choice.topics, setup)
        except PlannerValidationError:  # choose_topics cleans the data, so this is a bug, not bad input
            logger.exception("Planner rejected cleaned input")
            raise
        plan, status = ev.plan, ev.status
        planned = list(plan.tasks)

    # Pieces inside the week, without the elapsed block. Fixed tasks of a day keep their saved
    # order (the planner lists them by id); planned pieces keep the planner's order after them.
    pieces = [
        p for p in planned
        if p.task_id != ELAPSED_BLOCK_ID and p.task_id not in goal_blocks and today <= p.day <= until
    ]

    def fixed_key(p: PlannedTask) -> tuple[int, str]:
        row = fixed_rows.get(p.task_id or "", {})
        return (_int(row.get("priority")) or 0, p.task_id or "")

    pieces = sorted(
        pieces,
        key=lambda p: (p.day, 0 if p.fixed else 1, fixed_key(p) if p.fixed else (0, "")),
    )
    pieces = merge_small_pieces(pieces)
    needed = needed_before(choice.topics)
    generated = [p for p in pieces if not p.fixed]

    def timer(p: PlannedTask) -> int:
        return min(86400, max(floor, p.minutes * 60))

    # --- ids: reuse pending nova tasks of the same topic -------------------------------------
    # Only a task whose timer would stay the same or get shorter: a phone may hold an offline
    # completion of the old timer, and complete_task refuses a session shorter than the timer.
    candidates: dict[str, list[Mapping[str, Any]]] = {}
    for t in pending_nova:
        topic_id = _uuid(t.get("study_topic_id"))
        if topic_id and t["_day"] != today:
            candidates.setdefault(topic_id, []).append(t)
    assigned: dict[int, Mapping[str, Any]] = {}

    def take(i: int, rows: list[Mapping[str, Any]]) -> None:
        for row in rows:
            rid = str(_uuid(row.get("id")))
            if rid not in used:
                used.add(rid)
                assigned[i] = row
                return

    rules: list[Callable[[PlannedTask, list[Mapping[str, Any]]], list[Mapping[str, Any]]]] = [
        # Same day: the closest timer first, so two pieces of one topic on one day keep their ids.
        lambda p, rows: sorted(
            (r for r in rows if r["_day"] == p.day),
            key=lambda r: (abs(_task_minutes(r) - p.minutes), str(r.get("id"))),
        ),
        lambda p, rows: sorted((r for r in rows if r["_day"] < today), key=lambda r: (-r["_day"].toordinal(), str(r.get("id")))),
        lambda p, rows: sorted(rows, key=lambda r: (abs((r["_day"] - p.day).days), str(r.get("id")))),
    ]
    for rule in rules:
        for i, p in enumerate(generated):
            if i not in assigned and p.topic_id in candidates:
                fits = [r for r in candidates[p.topic_id] if timer(p) <= (_int(r.get("timer_seconds")) or 0)]
                take(i, rule(p, fits))

    ids: dict[int, str] = {}
    for i in range(len(generated)):
        if i in assigned:
            ids[i] = str(_uuid(assigned[i].get("id")))
            continue
        attempt = 0
        new = new_task_id(uid, request_id, i)
        while new in known_ids or new in used:
            attempt += 1
            new = new_task_id(uid, request_id, i, attempt)
        used.add(new)
        ids[i] = new

    # Goal blocks go after the day's fixed tasks and before its topic pieces (a stable sort keeps
    # the order inside each group).
    if goal_blocks:
        pieces = sorted(
            pieces + [
                PlannedTask(b.day, None, b.goal.title, b.minutes, False, False, gid, {"kind": "goal"})
                for gid, b in goal_blocks.items()
            ],
            key=lambda p: (p.day, 0 if p.fixed else (1 if p.task_id in goal_blocks else 2)),
        )

    # --- output and payload ----------------------------------------------------------------------
    days: dict[str, list[dict[str, Any]]] = {k: [] for k in day_keys}
    payload: list[dict[str, Any]] = []
    gen_index = {id(p): i for i, p in enumerate(generated)}
    for p in pieces:
        key = p.day.isoformat()
        goal_block = goal_blocks.get(p.task_id or "") if not p.fixed else None
        if goal_block is not None:
            gid = str(p.task_id)
            goal_item = {
                "id": gid,
                "planned_for": key,
                "title": goal_block.goal.title,
                "topic": goal_block.goal.title,
                "timer_seconds": goal_timer(goal_block.minutes),
                "priority": len(days[key]) + 1,
                "reason": goal_reason(goal_block.goal),
                "user_subject_id": None,
                "study_topic_id": None,
            }
            payload.append(goal_item)
            days[key].append(
                {
                    "id": gid,
                    "day": key,
                    "title": goal_block.goal.title,
                    "subject": goal_block.goal.title,
                    "study_topic_id": None,
                    "minutes": goal_block.minutes,
                    "fixed": False,
                    "source": "nova",
                    "reason": goal_item["reason"],
                }
            )
            continue
        priority = len(days[key]) + 1
        if p.fixed:
            row = fixed_rows.get(p.task_id or "", {})
            source = "student" if p.student_created else "nova"
            topic = by_id.get(p.topic_id or "")
            days[key].append(
                {
                    "id": p.task_id,
                    "day": key,
                    "title": row.get("title") or (topic.name if topic else "Task"),
                    "subject": row.get("topic") or (topic.group if topic else None),
                    "study_topic_id": _uuid(row.get("study_topic_id")),
                    "minutes": p.minutes,
                    "fixed": True,
                    "source": source,
                    "reason": "Your own task" if source == "student" else (row.get("reason") or "Planned for today"),
                }
            )
            continue
        topic = by_id[p.topic_id or ""]
        tid = ids[gen_index[id(p)]]
        reason = reason_text(topic, p.day, by_id, p.reason, needed)
        item = {
            "id": tid,
            "planned_for": key,
            "title": topic.name,
            "topic": topic.group,
            "timer_seconds": timer(p),
            "priority": priority,
            "reason": reason,
            "user_subject_id": topic.user_subject_id,
            "study_topic_id": topic.id,
        }
        payload.append(item)
        days[key].append(
            {
                "id": tid,
                "day": key,
                "title": topic.name,
                "subject": topic.group,
                "study_topic_id": topic.id,
                "minutes": p.minutes,
                "fixed": False,
                "source": "nova",
                "reason": reason,
            }
        )

    # --- what changes --------------------------------------------------------------------------
    rows_by_id = {str(_uuid(t.get("id"))): t for t in own_tasks}
    changes = _empty_changes()
    listed = {item["id"] for item in payload}
    for item in payload:
        old = rows_by_id.get(item["id"])
        if old is None:
            changes["added"].append(item["id"])
            continue
        old_day = _date(old.get("planned_for"))
        if old_day is not None and old_day.isoformat() != item["planned_for"]:
            changes["moved"].append({"id": item["id"], "from": old_day.isoformat(), "to": item["planned_for"]})
        elif any(_norm(old.get(f)) != _norm(item[f]) for f in _COMPARED_FIELDS):
            changes["updated"].append(item["id"])
        else:
            changes["unchanged"] += 1
    missed_before = min(today, server_today) - timedelta(days=OVERDUE_MISSED_AFTER_DAYS)
    for t in pending_nova:
        rid = str(_uuid(t.get("id")))
        if rid in listed:
            continue
        if today < t["_day"] <= until:
            changes["dropped"].append(rid)
        elif t["_day"] < missed_before:
            changes["missed"].append(rid)
    for k in ("added", "updated", "dropped", "missed"):
        changes[k].sort()
    changes["moved"].sort(key=lambda m: m["id"])
    should_save = bool(changes["added"] or changes["moved"] or changes["updated"] or changes["dropped"] or changes["missed"])

    options: list[dict[str, Any]] = []
    if ev is not None and status == "infeasible":
        options = infeasible_options(choice.topics, setup, ev)
        # The minimums are never removed here; the student is only told that pausing them would
        # make the plan fit, proved by the same evaluate() that judged this plan.
        if goal_blocks and _works(evaluate(choice.topics, base_setup)):
            paused = sorted({b.goal.id: b.goal for b in goal_blocks.values()}.values(), key=lambda g: goals.index(g))
            options.append({"kind": "pause_goal_minimums", "goal_ids": [g.id for g in paused],
                            "goals": [g.title for g in paused]})

    knowledge_gaps, warnings = knowledge_report(days)
    behind = {k: v for k, v in choice.behind_weeks.items() if v}
    if behind:
        warnings.append({"code": "track_behind", "behind_weeks": behind})
    if ev is not None and ev.soft_missed:
        late = set(ev.soft_missed)
        warnings.append({"code": "track_dates_missed",
                         "tracks": sorted({t.deadline.label for t in choice.topics if t.id in late and t.deadline})})
    if ev is not None and ev.variant != "normal":
        warnings.append({"code": "plan_variant", "variant": ev.variant})
    if plan is not None:
        warnings.extend(w for w in plan.warnings if w.get("code") != "above_usual_pace")
    for goal in goals:
        if reservation.short.get(goal.id):
            warnings.append({"code": "goal_minimum_short", "goal_id": goal.id, "goal": goal.title,
                             "minutes_short": reservation.short[goal.id]})
    holiday_report: dict[str, Any] | None = None
    if holiday is not None:
        if holiday_run is not None:
            warnings.extend(holiday_run.warnings)
        if choice.holiday_left_out:
            warnings.append({"code": "holiday_deadlines_affected", "topics": choice.holiday_left_out})
        if choice.holiday_undecided:
            warnings.append({"code": "holiday_exam_undecided", "exams": choice.holiday_undecided})
        kept = {(str(e["user_subject_id"]), e["exam_type"], e["exam_date"]): e for e in choice.holiday_exam_topics.values()}
        holiday_report = {
            **holiday.as_response(),
            "paused_goals": [{"id": g.id, "title": g.title} for g in paused_goals],
            "exams_kept": sorted(kept.values(), key=lambda e: (e["exam_date"], e["subject"], e["exam_type"])),
        }
    if len(payload) > MAX_PLAN_TASKS:
        warnings.append({"code": "too_many_tasks", "tasks": len(payload), "limit": MAX_PLAN_TASKS})
        should_save = False

    return WeekPlan(
        status=status,
        today=today,
        until=until,
        days=days,
        payload=payload,
        changes=changes,
        should_save=should_save,
        exams_without_topics=choice.exams_without_topics,
        options=options,
        warnings=warnings,
        minutes_short=plan.minutes_short if plan is not None else (holiday_run.minutes_short if holiday_run else 0),
        stats={"topics": len(choice.topics), "generated": len(generated)},
        behind_weeks=dict(choice.behind_weeks),
        knowledge_gaps=knowledge_gaps,
        levels_used=levels_used(raw, uid),
        # Computed on copies after everything above, so it never changes the plan, ids or payload.
        start_by=start_by_response(start_by(choice.topics, setup)) if ev is not None and status == "on_track" else None,
        level_check=choice.level_check,
        holiday=holiday_report,
    )


def levels_used(raw: RawPlanData, user_id: str) -> dict[str, str | None] | None:
    """track -> level (None = unknown) for every track whose level the plan read or could use: each
    track of a loaded interview topic and each track with a saved level. None when the levels were
    not read, so the save is exactly what it was before levels existed."""
    if not raw.knowledge_loaded:
        return None
    levels = knowledge_levels(raw.knowledge, user_id)
    tracks = set(levels) | {
        str(t["track"]) for t in raw.topics
        if t.get("stage") == STAGE_INTERVIEW and isinstance(t.get("track"), str) and t["track"].strip()
    }
    return {track: levels.get(track) for track in sorted(tracks)}


def _is_fixed(task: Mapping[str, Any], today: date) -> bool:
    """A pending task the plan keeps as it is: the student's own from today on, or today's nova task."""
    day = _date(task.get("planned_for"))
    if task.get("status") != "pending" or day is None or day < today:
        return False
    return task.get("origin") != "nova" or day == today


def _mark_kept_tasks(gaps: Sequence[Mapping[str, Any]], kept_topics: set[str]) -> list[dict[str, Any]]:
    """A copy of the gaps where every held topic says whether it still has a task in the plan."""
    out: list[dict[str, Any]] = []
    for gap in gaps:
        copy = dict(gap)
        copy["held_topics"] = [{**h, "has_kept_task": h["id"] in kept_topics} for h in gap.get("held_topics") or []]
        out.append(copy)
    return out


def _norm(v: Any) -> Any:
    if v is None:
        return None
    if isinstance(v, str):
        return v.strip()
    return v


def _empty_changes() -> dict[str, Any]:
    return {"added": [], "moved": [], "updated": [], "dropped": [], "missed": [], "skipped": [], "unchanged": 0}


# --------------------------------------------------------------------------- #
# Saving
# --------------------------------------------------------------------------- #


def save_week_plan(supabase: Any, user_id: str, week: WeekPlan) -> dict[str, Any]:
    """One nova_why_log row, then apply_study_plan for today..until (apply_study_plan_checked when the
    plan was made with knowledge levels). Returns the RPC's summary. A level that changed meanwhile is
    a PlanConflictError and nothing is applied."""
    summary = (
        f"Rule-based weekly plan ({week.status}): {len(week.payload)} tasks, "
        f"{len(week.changes['added'])} added, {len(week.changes['moved'])} moved, "
        f"{len(week.changes['dropped'])} dropped."
    )
    row = {
        "user_id": user_id,
        "entry_type": "full_pass",
        "facts_snapshot": {"source": "study_planner", "today": week.today.isoformat(), **week.stats},
        "plan_output": {
            "status": week.status,
            "until": week.until.isoformat(),
            "tasks": [
                {"id": p["id"], "day": p["planned_for"], "study_topic_id": p["study_topic_id"],
                 "minutes": p["timer_seconds"] // 60}
                for p in week.payload
            ],
            "options": week.options,
        },
        "reasoning_summary": summary,
    }
    inserted = cast(list[dict[str, Any]], supabase.table("nova_why_log").insert(row).execute().data or [])
    if not inserted or not inserted[0].get("id"):
        raise RuntimeError("nova_why_log insert returned no id")
    why_log_id = inserted[0]["id"]

    from postgrest.exceptions import APIError

    params: dict[str, Any] = {
        "p_user_id": user_id,
        "p_today": week.today.isoformat(),
        "p_until": week.until.isoformat(),
        "p_tasks": week.payload,
        "p_why_log_id": why_log_id,
        "p_allow_empty": len(week.payload) == 0,
    }
    # A plan made with knowledge levels is saved only if those levels are still current: checked under
    # the same per-user lock that apply_study_plan and every student_knowledge write take.
    rpc = "apply_study_plan"
    if week.levels_used is not None:
        rpc = "apply_study_plan_checked"
        params["p_levels"] = week.levels_used
    try:
        result = supabase.rpc(rpc, params).execute()
    except APIError as e:
        if e.code in ("TK002", "TK003", "42501", LEVELS_CHANGED_CODE):
            raise PlanConflictError("Tasks changed while saving; nothing was applied.") from e
        if e.code == "22023":
            raise PlanRequestError("The plan dates were rejected by the server.") from e
        raise
    data = result.data if isinstance(result.data, dict) else {}
    return {"why_log_id": why_log_id, **data}


def _apply_result(week: WeekPlan, result: Mapping[str, Any]) -> None:
    """Replace the predicted changes with what apply_study_plan reports, and take out tasks the
    student finished while the plan was being built (the RPC reports them as skipped)."""
    skipped = sorted(str(x) for x in result.get("skipped_ids") or [])
    added = sorted(str(x) for x in result.get("added_ids") or [])
    updated = {str(x) for x in result.get("updated_ids") or []}
    week.changes["skipped"] = skipped
    week.changes["added"] = added
    week.changes["moved"] = [m for m in week.changes["moved"] if m["id"] in updated]
    moved = {m["id"] for m in week.changes["moved"]}
    week.changes["updated"] = sorted(updated - moved)
    week.changes["dropped"] = sorted(str(x) for x in result.get("dropped_ids") or [])
    week.changes["missed"] = sorted(str(x) for x in result.get("missed_ids") or [])
    if skipped:
        gone = set(skipped)
        for key in week.days:
            week.days[key] = [t for t in week.days[key] if t["id"] not in gone]


class _UserLocks:
    """One lock per user, in this process only; an entry exists only while a request holds or
    waits for it, so the table never grows past the requests in flight. Different users never wait
    for each other (the table's own guard is held only to look up an entry)."""

    def __init__(self) -> None:
        self._guard = threading.Lock()
        self._locks: dict[str, tuple[threading.Lock, list[int]]] = {}  # user -> (lock, [holders + waiters])

    @contextmanager
    def hold(self, user_id: str, timeout: float = PLAN_LOCK_TIMEOUT_SECONDS) -> Iterator[None]:
        with self._guard:
            entry = self._locks.setdefault(user_id, (threading.Lock(), [0]))
            entry[1][0] += 1
        try:
            if not entry[0].acquire(timeout=timeout):
                raise PlanConflictError("Another plan for this student is still being made; try again.")
            try:
                yield
            finally:
                entry[0].release()
        finally:
            with self._guard:
                entry[1][0] -= 1
                if entry[1][0] == 0:
                    del self._locks[user_id]


_PLAN_LOCKS = _UserLocks()


def plan_week(
    supabase: Any,
    user_id: str,
    local_now: datetime,
    request_id: str,
    dry_run: bool,
    server_now: datetime | None = None,
) -> dict[str, Any]:
    """Load, plan and (unless dry_run or nothing changed) save. Returns the response body.

    A saving request holds the student's lock from loading to saving, so a second request of the
    same student plans from the first one's saved tasks instead of adding a second set. The lock
    covers ONE server process (see the module docstring); a dry run takes no lock."""
    server_now = server_now or datetime.now(timezone.utc)
    today, _until = plan_dates(local_now, server_now)
    uid = _uuid(user_id)
    if uid is None:
        raise PlanRequestError("user_id must be a uuid.")
    if dry_run:
        return _plan_week(supabase, uid, local_now, request_id, dry_run, server_now, today)
    with _PLAN_LOCKS.hold(uid):
        return _plan_week(supabase, uid, local_now, request_id, dry_run, server_now, today)


def _plan_week(
    supabase: Any,
    user_id: str,
    local_now: datetime,
    request_id: str,
    dry_run: bool,
    server_now: datetime,
    today: date,
) -> dict[str, Any]:
    raw = load_plan_data(supabase, user_id, today)
    week = build_week_plan(raw, user_id, local_now, request_id, server_now.astimezone(timezone.utc).date())
    saved = False
    why_log_id = None
    if week.should_save and not dry_run:
        result = save_week_plan(supabase, user_id, week)
        why_log_id = result.get("why_log_id")
        _apply_result(week, result)
        saved = True
    body = week.as_response()
    body.update({"saved": saved, "dry_run": dry_run, "why_log_id": why_log_id})
    return body
