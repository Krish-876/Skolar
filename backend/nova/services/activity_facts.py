"""Pure activity-summary builder and thin Supabase fetcher for Nova.

Reads ``tasks`` for the last 30 days and the daily focus totals of the last year (the
``activity_daily`` RPC, the same days the app shows), and derives compact numeric/label facts
without exposing raw IDs or free text from other users.

Focus time is counted on the day each timer block was done, not the day its task was completed,
with the app's focus threshold (``focus_min_duration_seconds``). A day is active when it has
counted focus time. The streak follows the app's rule (lib/features/dashboard/data/streak.dart):
consecutive active days ending today, or yesterday while today has nothing yet, and a weekday with
0 study minutes (``capacity_hour_mapping``) is a rest day that neither breaks nor extends it.
"""

from __future__ import annotations

import logging
from collections.abc import Mapping
from datetime import date, datetime, timedelta
from typing import Any, cast

from nova.services.week_utils import week_start_for
from supabase import Client

logger = logging.getLogger(__name__)

_MAX_TOPICS = 10
_MAX_TOPIC_LEN = 60
_LOOKBACK_DAYS = 30
# Daily totals loaded for the streak, as the app loads them.
_STREAK_DAYS = 365
_WEEKDAY_KEYS = ("mon", "tue", "wed", "thu", "fri", "sat", "sun")  # date.weekday() order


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


def _is_in_this_week(row: dict[str, Any], this_week_start: date, this_week_end: date) -> bool:
    task_week_start = _parse_date(row.get("week_start"))
    if task_week_start is not None:
        return task_week_start == this_week_start
    planned_for = _parse_date(row.get("planned_for"))
    if planned_for is not None:
        return this_week_start <= planned_for <= this_week_end
    return False


def current_streak(
    active_dates: set[date],
    today: date,
    since: date,
    weekday_minutes: Mapping[str, int] | None = None,
) -> int:
    """Consecutive active days ending today, or yesterday while today has nothing yet, over
    ``since`` .. ``today``. A weekday whose ``weekday_minutes`` entry is 0 is a rest day: it
    neither breaks the streak nor adds to it. Mirrors the app's ``currentStreak``."""
    streak = 0
    day = today
    while day >= since:
        rest = weekday_minutes is not None and weekday_minutes.get(_WEEKDAY_KEYS[day.weekday()]) == 0
        if not rest:
            if day in active_dates:
                streak += 1
            elif day != today:
                break
        day -= timedelta(days=1)
    return streak


def build_activity_facts(
    tasks_rows: list[dict[str, Any]],
    daily_rows: list[dict[str, Any]],
    today: date,
    week_start_day: int,
    weekday_minutes: Mapping[str, int] | None = None,
) -> dict[str, Any]:
    """Build derived activity facts from raw ``tasks`` rows and ``activity_daily`` rows
    (``day``, ``counted_focus_seconds``)."""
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
    active_dates: set[date] = set()  # every loaded day with counted focus time, up to today

    for row in daily_rows:
        day = _parse_date(row.get("day"))
        focus_seconds = int(row.get("counted_focus_seconds") or 0)
        if day is None or focus_seconds <= 0 or day > today:
            continue

        if this_week_start <= day <= this_week_end:
            focus_seconds_this_week += focus_seconds
        elif last_week_start <= day <= last_week_end:
            focus_seconds_last_week += focus_seconds

        active_dates.add(day)

    current_streak_days = current_streak(
        active_dates, today, today - timedelta(days=_STREAK_DAYS - 1), weekday_minutes
    )
    active_dates = {d for d in active_dates if d >= window_start}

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
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Fetch ``tasks`` rows of the last 30 days and the ``activity_daily`` rows of the last year
    for *user_id*."""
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

    # Focus seconds by the day each block was done, with the app's threshold: the same days as the
    # app's get_activity_daily, which is this function for the signed-in student.
    try:
        daily_rows = cast(
            list[dict[str, Any]],
            (
                supabase.rpc(
                    "activity_daily",
                    {
                        "p_user_id": user_id,
                        "p_from": (today - timedelta(days=_STREAK_DAYS - 1)).isoformat(),
                        "p_to": today.isoformat(),
                    },
                )
                .execute()
                .data
            )
            or [],
        )
    except Exception:
        logger.warning("Could not fetch activity_daily for activity facts.", exc_info=True)
        daily_rows = []

    return tasks_rows, daily_rows
