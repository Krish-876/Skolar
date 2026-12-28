"""Pure activity-summary builder and thin Supabase fetcher for Nova.

Reads ``tasks`` and ``activity_log`` for the last 30 days and derives compact
numeric/label facts without exposing raw IDs or free text from other users.
"""

from __future__ import annotations

import logging
from collections.abc import Iterable, Mapping
from datetime import date, datetime, timedelta
from typing import Any, cast

from nova.services.week_utils import week_start_for
from supabase import Client

logger = logging.getLogger(__name__)

_MAX_TOPICS = 10
_MAX_TOPIC_LEN = 60
_LOOKBACK_DAYS = 30


def _parse_date(value: Any) -> date | None:
    if value is None:
        return None
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return None
        try:
            return date.fromisoformat(text[:10])
        except ValueError:
            return None
    return None


def _holiday_ranges(rows: Iterable[Mapping[str, Any]]) -> list[tuple[date, date | None]]:
    """``student_holidays`` rows as (first day, day turned off or None while on). Unreadable rows
    are left out."""
    ranges: list[tuple[date, date | None]] = []
    for row in rows:
        started = _parse_date(row.get("started_on"))
        if started is None:
            continue
        ranges.append((started, _parse_date(row.get("ended_on"))))
    return ranges


def _on_holiday(day: date, ranges: Iterable[tuple[date, date | None]]) -> bool:
    """A holiday covers its first day up to the day before it was turned off: that day is a
    normal day again."""
    return any(started <= day and (ended is None or day < ended) for started, ended in ranges)


def _is_in_this_week(row: dict[str, Any], this_week_start: date, this_week_end: date) -> bool:
    task_week_start = _parse_date(row.get("week_start"))
    if task_week_start is not None:
        return task_week_start == this_week_start
    planned_for = _parse_date(row.get("planned_for"))
    if planned_for is not None:
        return this_week_start <= planned_for <= this_week_end
    return False


def build_activity_facts(
    tasks_rows: list[dict[str, Any]],
    activity_rows: list[dict[str, Any]],
    today: date,
    week_start_day: int,
    holiday_rows: Iterable[Mapping[str, Any]] = (),
) -> dict[str, Any]:
    """Build derived activity facts from raw ``tasks`` and ``activity_log`` rows.

    ``holiday_rows`` (``student_holidays``, past ones too): their days neither grow nor break
    the streak."""
    this_week_start = week_start_for(today, week_start_day)
    this_week_end = this_week_start + timedelta(days=6)
    last_week_start = this_week_start - timedelta(days=7)
    last_week_end = this_week_start - timedelta(days=1)
    window_start = today - timedelta(days=_LOOKBACK_DAYS - 1)

    tasks_planned_this_week = 0
    tasks_done_this_week = 0
    tasks_missed_this_week = 0
    tasks_rescheduled_this_week = 0
    topics_touched_this_week: list[str] = []
    seen_topics: set[str] = set()

    for row in tasks_rows:
        if not _is_in_this_week(row, this_week_start, this_week_end):
            continue

        status = str(row.get("status") or "").strip().lower()
        if status != "dropped":
            tasks_planned_this_week += 1

        if status == "done":
            tasks_done_this_week += 1
            topic = str(row.get("topic") or "").strip()
            if topic:
                short_topic = topic[:_MAX_TOPIC_LEN]
                if short_topic not in seen_topics and len(topics_touched_this_week) < _MAX_TOPICS:
                    seen_topics.add(short_topic)
                    topics_touched_this_week.append(short_topic)
        elif status == "missed":
            tasks_missed_this_week += 1

        reschedule_count = int(row.get("reschedule_count") or 0)
        if reschedule_count > 0:
            tasks_rescheduled_this_week += 1

    focus_seconds_this_week = 0
    focus_seconds_last_week = 0
    active_dates: set[date] = set()

    for row in activity_rows:
        completed_on = _parse_date(row.get("completed_on"))
        duration_seconds = int(row.get("duration_seconds") or 0)
        if completed_on is None or duration_seconds <= 0:
            continue

        if this_week_start <= completed_on <= this_week_end and completed_on <= today:
            focus_seconds_this_week += duration_seconds
        elif last_week_start <= completed_on <= last_week_end:
            focus_seconds_last_week += duration_seconds

        if window_start <= completed_on <= today:
            active_dates.add(completed_on)

    holidays = _holiday_ranges(holiday_rows)
    current_streak_days = 0
    cursor = today
    while cursor >= window_start:
        if not _on_holiday(cursor, holidays):
            if cursor not in active_dates:
                break
            current_streak_days += 1
        cursor -= timedelta(days=1)

    longest_gap_days_last_30 = 0
    current_gap = 0
    for offset in range(_LOOKBACK_DAYS):
        day = window_start + timedelta(days=offset)
        if day in active_dates:
            current_gap = 0
        else:
            current_gap += 1
            if current_gap > longest_gap_days_last_30:
                longest_gap_days_last_30 = current_gap

    days_elapsed = (today - this_week_start).days
    behind_schedule = (
        days_elapsed > 3
        and tasks_planned_this_week > 0
        and tasks_done_this_week * 2 < tasks_planned_this_week
    )

    return {
        "tasks_planned_this_week": tasks_planned_this_week,
        "tasks_done_this_week": tasks_done_this_week,
        "tasks_missed_this_week": tasks_missed_this_week,
        "tasks_rescheduled_this_week": tasks_rescheduled_this_week,
        "focus_minutes_this_week": focus_seconds_this_week // 60,
        "focus_minutes_last_week": focus_seconds_last_week // 60,
        "current_streak_days": current_streak_days,
        "longest_gap_days_last_30": longest_gap_days_last_30,
        "active_days_last_30": len(active_dates),
        "topics_touched_this_week": topics_touched_this_week,
        "behind_schedule": behind_schedule,
    }


def fetch_activity_rows(
    supabase: Client,
    user_id: str,
    today: date,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    """Fetch ``tasks`` and ``activity_log`` rows for *user_id* over the last 30 days, and the
    ``student_holidays`` that cover any of those days (for the streak)."""
    since = (today - timedelta(days=_LOOKBACK_DAYS)).isoformat()

    try:
        tasks_rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("tasks")
                .select("week_start, planned_for, topic, status, reschedule_count, completed_at")
                .eq("user_id", user_id)
                .gte("planned_for", since)
                .execute()
                .data
            )
            or [],
        )
    except Exception:
        logger.warning("Could not fetch tasks for activity facts.", exc_info=True)
        tasks_rows = []

    try:
        activity_rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("activity_log")
                .select("completed_on, duration_seconds")
                .eq("user_id", user_id)
                .gte("completed_on", since)
                .execute()
                .data
            )
            or [],
        )
    except Exception:
        logger.warning("Could not fetch activity_log for activity facts.", exc_info=True)
        activity_rows = []

    try:
        # A holiday covers up to the day before ended_on; ``since`` is a date, never free text.
        holiday_rows = cast(
            list[dict[str, Any]],
            (
                supabase.table("student_holidays")
                .select("started_on, ended_on")
                .eq("user_id", user_id)
                .or_(f"ended_on.is.null,ended_on.gt.{since}")
                .execute()
                .data
            )
            or [],
        )
    except Exception:
        logger.warning("Could not fetch student_holidays for activity facts.", exc_info=True)
        holiday_rows = []

    return tasks_rows, activity_rows, holiday_rows
