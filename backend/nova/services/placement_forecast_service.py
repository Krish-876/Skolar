"""Reads for the personal placement forecast (GET /forecast/{user_id}).  Read-only: no writes, no LLM.

* :func:`load_forecast_data` -- the only reads: users (with semester records), nova_config
  (stated hours), track study_topics (with prerequisites and this student's progress), tasks of
  the history window and activity_log.  A table above one page costs one more query per page.
* :func:`forecast_input` -- pure: rows in, :class:`placement_forecast.ForecastInput` out.  The
  backend reads with the service role, so every row is checked again for this student.
* :func:`next_topic` -- pure: the one topic to study next (see its docstring).

Track topics are the placement track: base topics with a track, own-campus college topics with a
track and the student's own topics with a track.  Areas are their ``track`` ids; must-have means
``is_optional`` is false.  Every track with topics counts unless the request names some.  Focused time
per topic comes from task-linked sessions (as the week planner counts it); a day's focused time
is split into time on placement (track) topics -- sessions of tasks linked to a loaded track topic --
and other study (every other session).  A day's planned minutes are its tasks' timers, dropped tasks
left out; they make the day a record even when nothing was studied.  Only complete calendar weeks
before today's week are read (see placement_forecast rule 3).  Placement time counts every track
topic, even when the request names only some areas.  Problem results are not stored yet, so none
are passed (see placement_forecast rule 9).
"""

from __future__ import annotations

from collections.abc import Collection, Mapping
from dataclasses import dataclass
from datetime import date, timedelta
from typing import Any, cast

from nova.services.knowledge_tracks import TRACKS
from nova.services.placement_forecast import (
    CORE_AREAS,
    DEFAULT_FORECAST_CONFIG,
    ForecastInput,
    GateKind,
    SemesterRecord,
    StudyDay,
    TrackTopic,
    week_start,
)
from nova.services.placement_planner import Topic
from nova.services.study_planner_service import (
    CAPACITY_KEY,
    FOCUS_MIN_KEY,
    PlanRequestError,
    _break_cycles,
    _capacity,
    _date,
    _fetch_all,
    _int,
    _readable,
    _task_minutes,
    _uuid,
)

_PROFILE_SELECT = (
    "id, campus_id, student_semesters(user_id, year_of_study, semester, starts_on, ends_on, closed_at), "
    "student_tracks(user_id, track, started_on, paused_at)"
)
_TOPIC_SELECT = (
    "id, scope, campus_id, user_id, track, name, est_minutes, sort_order, counter_total, is_optional, is_active, "
    "study_topic_prereqs!topic_id(prereq_id), "
    "study_progress(user_id, status, counter_done)"
)
_TASK_SELECT = "id, user_id, planned_for, status, timer_seconds"
_ACTIVITY_SELECT = "id, user_id, duration_seconds, completed_on, task_id, tasks(study_topic_id)"
STATUSES = ("todo", "in_progress", "done", "skipped")


def window(today: date) -> tuple[date, date]:
    """(first day, day after the last) of the complete calendar weeks the forecast reads."""
    end = week_start(today)
    return end - timedelta(weeks=DEFAULT_FORECAST_CONFIG.history_weeks), end


@dataclass
class RawForecastData:
    profile: dict[str, Any] | None
    config: list[dict[str, Any]]
    topics: list[dict[str, Any]]
    tasks: list[dict[str, Any]]
    activity: list[dict[str, Any]]


def load_forecast_data(supabase: Any, user_id: str, today: date) -> RawForecastData:
    uid = _uuid(user_id)
    if uid is None:
        raise PlanRequestError("user_id must be a uuid.")
    profile_rows = cast(
        list[dict[str, Any]],
        supabase.table("users").select(_PROFILE_SELECT).eq("id", uid).limit(1).execute().data or [],
    )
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
        clauses = [f"and(scope.eq.student,user_id.eq.{uid},track.not.is.null)", "and(scope.eq.base,track.not.is.null)"]
        campus = _uuid(profile.get("campus_id"))
        if campus:
            clauses.append(f"and(scope.eq.college,campus_id.eq.{campus},track.not.is.null)")
        filt = ",".join(clauses)
        topics = _fetch_all(
            lambda: supabase.table("study_topics")
            .select(_TOPIC_SELECT, count="exact")
            .eq("is_active", True)
            .or_(filt)
            .eq("study_progress.user_id", uid)
            .order("id")
        )
    start, end = window(today)
    since = start.isoformat()
    tasks = _fetch_all(
        lambda: supabase.table("tasks")
        .select(_TASK_SELECT, count="exact")
        .eq("user_id", uid)
        .gte("planned_for", since)
        .lt("planned_for", end.isoformat())
        .order("id")
    )
    activity = _fetch_all(
        lambda: supabase.table("activity_log")
        .select(_ACTIVITY_SELECT, count="exact")
        .eq("user_id", uid)
        .or_(f"task_id.not.is.null,completed_on.gte.{since}")
        .order("id")
    )
    return RawForecastData(profile, config, topics, tasks, activity)


def _track_rows(raw: RawForecastData, uid: str, campus: str | None) -> dict[str, Mapping[str, Any]]:
    """This student's readable track topic rows by id, first row of an id winning."""
    rows: dict[str, Mapping[str, Any]] = {}
    for raw_row in raw.topics:
        tid = _uuid(raw_row.get("id"))
        track = raw_row.get("track")
        if tid is None or tid in rows or not isinstance(track, str) or not track.strip():
            continue
        if _readable(raw_row, uid, campus):
            rows[tid] = raw_row
    return rows


def forecast_input(
    raw: RawForecastData,
    user_id: str,
    today: date,
    *,
    areas: Collection[str] | None = None,
    gate_kind: GateKind | None = None,
) -> ForecastInput:
    """Pure: the forecast's input from the rows, keeping only this student's rows."""
    uid = _uuid(user_id) or user_id
    profile = raw.profile or {}
    if _uuid(profile.get("id")) not in (None, uid):
        profile = {}
    campus = _uuid(profile.get("campus_id"))

    semesters: list[SemesterRecord] = []
    for s in profile.get("student_semesters") or []:
        year, sem = _int(s.get("year_of_study")), _int(s.get("semester"))
        starts, ends = _date(s.get("starts_on")), _date(s.get("ends_on"))
        if _uuid(s.get("user_id")) not in (None, uid) or year is None or sem not in (1, 2) or not starts or not ends:
            continue
        if not 1 <= year <= 5:
            continue
        semesters.append(SemesterRecord(year, sem, starts, ends, is_open=s.get("closed_at") is None))

    rows = _track_rows(raw, uid, campus)
    links: dict[str, list[str]] = {}
    for tid, topic_row in rows.items():
        ps: list[str] = []
        for link in topic_row.get("study_topic_prereqs") or []:
            p = _uuid(link.get("prereq_id"))
            if p and p in rows and p != tid and p not in ps:
                ps.append(p)
        links[tid] = sorted(ps)
    links, _stuck = _break_cycles(links)

    # Focused seconds per topic (task-linked sessions, any date) and, per day of the window, on
    # placement (track) topics and on everything else.
    since, end = window(today)
    per_topic: dict[str, float] = {}
    placement_day: dict[date, float] = {}
    other_day: dict[date, float] = {}
    for a in raw.activity:
        if _uuid(a.get("user_id")) != uid:
            continue
        secs = min(86400, max(0, _int(a.get("duration_seconds")) or 0))
        if secs <= 0:
            continue
        task = a.get("tasks") if isinstance(a.get("tasks"), Mapping) else None
        linked = _uuid(task.get("study_topic_id")) if task else None
        if linked:
            per_topic[linked] = per_topic.get(linked, 0.0) + secs
        day = _date(a.get("completed_on"))
        if day is not None and since <= day < end:
            bucket = placement_day if linked is not None and linked in rows else other_day
            bucket[day] = bucket.get(day, 0.0) + secs

    topics: list[TrackTopic] = []
    for tid, row in rows.items():
        progress: Mapping[str, Any] = next(
            (p for p in row.get("study_progress") or [] if _uuid(p.get("user_id")) == uid), {}
        )
        status = progress.get("status") if progress.get("status") in STATUSES else "todo"
        total = _int(row.get("counter_total"))
        total = total if total is not None and total > 0 else None
        done = min(total, max(0, _int(progress.get("counter_done")) or 0)) if total is not None else None
        topics.append(
            TrackTopic(
                topic=Topic(
                    id=tid,
                    subject=str(row.get("track")),
                    est_minutes=min(6000, max(1, _int(row.get("est_minutes")) or 1)),
                    prerequisites=tuple(links[tid]),
                    template_order=_int(row.get("sort_order")) or 0,
                    status=status,
                    focused_minutes=per_topic.get(tid, 0.0) / 60.0,
                    counter_done=done,
                    counter_total=total,
                ),
                area=str(row.get("track")).strip(),
                must_have=row.get("is_optional") is not True,
            )
        )
    topics.sort(key=lambda t: (t.area, t.topic.template_order, t.topic.id))

    planned: dict[date, int] = {}
    for t in raw.tasks:
        day = _date(t.get("planned_for"))
        if _uuid(t.get("user_id")) != uid or day is None or not since <= day < end or t.get("status") == "dropped":
            continue
        planned[day] = planned.get(day, 0) + _task_minutes(t)
    history = [
        StudyDay(d, placement_day.get(d, 0.0) / 60.0, other_day.get(d, 0.0) / 60.0, float(planned.get(d, 0)))
        for d in sorted(set(planned) | set(placement_day) | set(other_day))
    ]

    return ForecastInput(
        today=today,
        topics=topics,
        stated_minutes=_capacity(raw.config, uid),
        history=history,
        semesters=semesters,
        areas=areas,
        gate_kind=gate_kind,
    )


DEFAULT_TRACK = "dsa"
_FINISHED = ("done", "skipped")


def next_topic(raw: RawForecastData, inp: ForecastInput, user_id: str) -> dict[str, Any] | None:
    """Pure: the one topic to study next, and why it was chosen (``source``).

    1. "active_track": the first unfinished must-have topic whose prerequisites are met, from the
       student's active (started, not paused) tracks.
    2. "first_track": with no active track, the same from DSA (as if started: the app offers to
       start it, or to open it when paused).
    3. "next_track": when the tracks of 1 or 2 have no unfinished must-have topic left, the first
       core track (:data:`placement_forecast.CORE_AREAS` order: dsa, os, then the rest) that is not
       active and still has one, with its first topic as in 1.  The app offers to start that track,
       or to open it when paused.

    Within the tracks chosen from, tracks are taken in :data:`knowledge_tracks.TRACKS` order and
    topics in ``sort_order`` then id.  Done and skipped topics are never named.  A prerequisite is
    met as the weekly planner counts it: done, skipped, or in a track the student has not started or
    has paused (here: any track not chosen from).  Only base topics with a name are named, as the
    app's track pages show and open only those; a prerequisite that could never be named counts as
    met too.  If every unfinished must-have topic still waits on something (only possible through an
    optional prerequisite), the first one's chain is followed down to the topic that is ready, so a
    track with unfinished must-have topics always gives a topic.  None only when neither the tracks
    of 1 or 2 nor any core track has an unfinished must-have topic.  ``track_state`` says whether the
    topic's track is "active", "paused" or "not_started".
    """
    uid = _uuid(user_id) or user_id
    profile = raw.profile or {}
    if _uuid(profile.get("id")) not in (None, uid):
        profile = {}
    states: dict[str, str] = {}
    for tr in profile.get("student_tracks") or []:
        name = tr.get("track")
        if _uuid(tr.get("user_id")) not in (None, uid) or name not in TRACKS or not _date(tr.get("started_on")):
            continue
        state = "paused" if tr.get("paused_at") else "active"
        if states.get(name) != "active":
            states[name] = state
    active = [t for t in TRACKS if states.get(t) == "active"]

    rows = _track_rows(raw, uid, _uuid(profile.get("campus_id")))
    by_id = {t.topic.id: t for t in inp.topics}

    def name_of(tid: str) -> str:
        return str(rows.get(tid, {}).get("name") or "").strip()

    def nameable(tid: str) -> bool:
        return rows.get(tid, {}).get("scope") == "base" and bool(name_of(tid))

    def first_in(tracks: list[str]) -> TrackTopic | None:
        """The topic to name from ``tracks``; None when they have no unfinished must-have topic."""

        def open_(tid: str) -> bool:
            """Still to do in one of ``tracks``, and something the app can open."""
            t = by_id.get(tid)
            return t is not None and t.area in tracks and t.topic.status not in _FINISHED and nameable(tid)

        def order(t: TrackTopic) -> tuple[int, int, str]:
            return (tracks.index(t.area), t.topic.template_order, t.topic.id)

        def waiting_on(t: TrackTopic) -> list[TrackTopic]:
            return sorted((by_id[p] for p in t.topic.prerequisites if open_(p)), key=order)

        must = sorted((t for t in inp.topics if t.must_have and open_(t.topic.id)), key=order)
        pick = next((t for t in must if not waiting_on(t)), None)
        if pick is None and must:
            pick, seen = must[0], {must[0].topic.id}
            while blockers := [b for b in waiting_on(pick) if b.topic.id not in seen]:
                pick = blockers[0]
                seen.add(pick.topic.id)
        return pick

    source = "active_track" if active else "first_track"
    pick = first_in(active or [DEFAULT_TRACK])
    if pick is None:
        source = "next_track"
        for track in CORE_AREAS:
            if track not in active and (pick := first_in([track])) is not None:
                break
    if pick is None:
        return None
    return {
        "id": pick.topic.id,
        "name": name_of(pick.topic.id),
        "track": pick.area,
        "track_name": TRACKS[pick.area],
        "track_state": states.get(pick.area, "not_started"),
        "est_minutes": pick.topic.est_minutes,
        "source": source,
    }
