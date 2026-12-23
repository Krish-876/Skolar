"""The student's local calendar date, defined once for Nova.

Skolar's students are in India, so "today" is the date in Asia/Kolkata, not
the server's UTC date: between 18:30 and 24:00 UTC the two differ by a day.

India has had no daylight saving time since 1945, so a fixed UTC+05:30 offset
is exactly Asia/Kolkata. It is used instead of ``zoneinfo.ZoneInfo`` because
that needs the ``tzdata`` package on Windows, which the backend does not ship.
"""

from datetime import date, datetime, timedelta, timezone

STUDENT_TZ = timezone(timedelta(hours=5, minutes=30), name="Asia/Kolkata")


def student_today(now: datetime | None = None) -> date:
    """Today's date in Asia/Kolkata. ``now`` must be timezone-aware; it defaults to the current time."""
    moment = now if now is not None else datetime.now(timezone.utc)
    if moment.tzinfo is None or moment.utcoffset() is None:
        raise ValueError("now must be timezone-aware")
    return moment.astimezone(STUDENT_TZ).date()
