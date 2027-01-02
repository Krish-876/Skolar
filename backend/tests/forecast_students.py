"""Made-up students for the placement forecast tests (no real person or data).

Every student shares one placement track (must-have DSA, OS, DBMS, CN, OOP and aptitude topics,
plus optional system design) and differs in semester records, progress and study history.
Today is Friday 2026-12-25; the forecast reads the eight complete weeks from Monday 2026-10-26
to Sunday 2026-12-20.
"""

from __future__ import annotations

from collections.abc import Collection
from dataclasses import replace
from datetime import date, timedelta

from nova.services.placement_forecast import ForecastInput, SemesterRecord, StudyDay, TrackTopic
from nova.services.placement_planner import Topic

TODAY = date(2026, 12, 25)
WINDOW_START = date(2026, 10, 26)  # Monday, eight weeks before today's week
WINDOW_END = date(2026, 12, 21)  # Monday of today's week (exclusive)

# area -> (number of must-have topics, estimated minutes each)
CURRICULUM: dict[str, tuple[int, int]] = {
    "dsa": (20, 180),
    "os": (8, 120),
    "dbms": (8, 120),
    "cn": (6, 120),
    "oop": (5, 90),
    "aptitude": (6, 60),
}
OPTIONAL: dict[str, tuple[int, int]] = {"system_design": (4, 180)}


def track() -> list[TrackTopic]:
    """The whole track, nothing done.  Within an area each topic needs the one before it."""
    out: list[TrackTopic] = []
    for spec, must in ((CURRICULUM, True), (OPTIONAL, False)):
        for area, (n, est) in spec.items():
            for i in range(n):
                prereq = (f"{area}-{i - 1}",) if i else ()
                out.append(TrackTopic(Topic(f"{area}-{i}", area, est, prereq, template_order=i), area, must))
    return out


def done(topics: list[TrackTopic], area: str, n: int, pace: float | None) -> list[TrackTopic]:
    """Mark the first ``n`` topics of ``area`` done; ``pace`` = focused / estimate (None = untimed)."""
    out = []
    for t in topics:
        i = int(t.topic.id.rsplit("-", 1)[1])
        if t.area == area and i < n:
            focus = t.topic.est_minutes * pace if pace is not None else 0.0
            t = replace(t, topic=replace(t.topic, status="done", focused_minutes=focus))
        out.append(t)
    return out


def days(
    start: date,
    end: date,
    placement: float,
    other: float = 0.0,
    planned: float = 0.0,
    skip: tuple[date, date] | None = None,
    on: Collection[int] | None = None,
) -> list[StudyDay]:
    """One record per day from ``start`` to ``end`` (exclusive), on weekdays ``on`` (Mon=0; None =
    every day), leaving out ``skip`` (exclusive end)."""
    out = []
    d = start
    while d < end:
        gap = skip is not None and skip[0] <= d < skip[1]
        if not gap and (on is None or d.weekday() in on):
            out.append(StudyDay(d, placement, other, planned))
        d += timedelta(days=1)
    return out


def sem(year: int, s: int, starts: date, ends: date, is_open: bool = False) -> SemesterRecord:
    return SemesterRecord(year, s, starts, ends, is_open)


def weekly(weekday_minutes: int, weekend_minutes: int) -> dict[int, int]:
    return {w: (weekday_minutes if w < 5 else weekend_minutes) for w in range(7)}


SECOND_YEAR_ODD = [sem(2, 1, date(2026, 8, 1), date(2026, 12, 18), is_open=True)]


# --------------------------------------------------------------------------- #
# The students
# --------------------------------------------------------------------------- #


def first_year() -> ForecastInput:
    """1-1, just started: four DSA topics done at about the estimate, two weeks logged."""
    return ForecastInput(
        today=TODAY,
        topics=done(track(), "dsa", 4, 1.1),
        stated_minutes=weekly(60, 120),  # 9 h a week
        history=days(date(2026, 12, 7), TODAY, placement=40, other=60),
        semesters=[sem(1, 1, date(2026, 8, 1), date(2026, 12, 18), is_open=True)],
    )


def slow_2_2() -> ForecastInput:
    """2-2 (on break before it starts): slow in DSA, says 14 h a week, really does ~4 h of placement."""
    topics = done(track(), "dsa", 8, 1.9)
    topics = done(topics, "os", 4, 1.3)
    topics = done(topics, "oop", 3, 1.4)
    return ForecastInput(
        today=TODAY,
        topics=topics,
        stated_minutes=weekly(120, 120),  # 14 h a week
        history=days(WINDOW_START, TODAY, placement=35, other=60, planned=90),
        semesters=[
            sem(1, 1, date(2025, 8, 1), date(2025, 12, 18)),
            sem(1, 2, date(2026, 1, 6), date(2026, 5, 15)),
            sem(2, 1, date(2026, 8, 1), date(2026, 12, 18)),
            sem(2, 2, date(2027, 1, 6), date(2027, 5, 15), is_open=True),
        ],
    )


def third_year_3_2() -> ForecastInput:
    """3-2: most of the track done at about the estimate, a steady 15 h a week of placement work."""
    topics = done(track(), "dsa", 16, 1.0)
    topics = done(topics, "os", 6, 0.9)
    topics = done(topics, "dbms", 6, 1.05)
    topics = done(topics, "oop", 5, 0.9)
    topics = done(topics, "cn", 2, 1.3)
    return ForecastInput(
        today=TODAY,
        topics=topics,
        stated_minutes=weekly(120, 150),  # 15 h a week
        history=days(WINDOW_START, TODAY, placement=130),
        semesters=[
            sem(1, 1, date(2024, 8, 1), date(2024, 12, 18)),
            sem(1, 2, date(2025, 1, 6), date(2025, 5, 15)),
            sem(2, 1, date(2025, 8, 1), date(2025, 12, 18)),
            sem(2, 2, date(2026, 1, 6), date(2026, 5, 15)),
            sem(3, 1, date(2026, 8, 3), date(2026, 12, 18)),
            sem(3, 2, date(2027, 1, 6), date(2027, 5, 15), is_open=True),
        ],
    )


def no_history() -> ForecastInput:
    """2-1, set up the app and stated 10 h a week, nothing done or logged yet."""
    return ForecastInput(TODAY, track(), weekly(60, 150), [], SECOND_YEAR_ODD)


def sundays_only() -> ForecastInput:
    """2-1, two hours of placement work every Sunday and nothing else recorded."""
    return ForecastInput(TODAY, done(track(), "dsa", 3, 1.0), weekly(60, 150),
                         days(WINDOW_START, TODAY, placement=120, on={6}), SECOND_YEAR_ODD)


def mon_wed_fri() -> ForecastInput:
    """2-1, two hours of placement work every Monday, Wednesday and Friday."""
    return ForecastInput(TODAY, done(track(), "dsa", 3, 1.0), weekly(60, 150),
                         days(WINDOW_START, TODAY, placement=120, on={0, 2, 4}), SECOND_YEAR_ODD, cgpa=8.0)


def heavy_coursework() -> ForecastInput:
    """2-1, three hours of coursework a day but only ten minutes of placement work."""
    return ForecastInput(TODAY, done(track(), "dsa", 3, 1.0), weekly(180, 240),
                         days(WINDOW_START, TODAY, placement=10, other=180), SECOND_YEAR_ODD)


GAP = (date(2026, 11, 30), TODAY)  # the last three complete weeks, and this week so far


def _steady_2_1(history: list[StudyDay]) -> ForecastInput:
    topics = done(track(), "dsa", 10, 1.2)
    topics = done(topics, "os", 3, 1.1)
    return ForecastInput(TODAY, topics, weekly(90, 120), history, SECOND_YEAR_ODD, cgpa=8.0)  # 11.5 h a week


def missed_three_weeks() -> ForecastInput:
    """2-1, studied steadily, then nothing recorded at all for the last three weeks (app not opened)."""
    return _steady_2_1(days(WINDOW_START, TODAY, placement=85, other=30, skip=GAP))


def missed_three_weeks_with_plans() -> ForecastInput:
    """Same student, but the three weeks had planned tasks that were not done (recorded zero)."""
    steady = days(WINDOW_START, TODAY, placement=85, other=30, skip=GAP)
    return _steady_2_1(steady + days(*GAP, placement=0, planned=90))


def same_student_without_gap() -> ForecastInput:
    """Same student, eight unbroken weeks: the baseline for the gap comparison."""
    return _steady_2_1(days(WINDOW_START, TODAY, placement=85, other=30))


STUDENTS = {
    "first-year (1-1)": first_year,
    "slow 2-2": slow_2_2,
    "3-2": third_year_3_2,
    "no history (2-1)": no_history,
    "2 h on Sundays only": sundays_only,
    "2 h on Mon/Wed/Fri": mon_wed_fri,
    "heavy coursework, little placement": heavy_coursework,
    "3-week gap, nothing recorded": missed_three_weeks,
    "3-week gap, planned but not done": missed_three_weeks_with_plans,
    "same student, no gap": same_student_without_gap,
}
