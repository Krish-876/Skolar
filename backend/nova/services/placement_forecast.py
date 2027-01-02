"""Personal placement forecast: when will a student finish the must-have topics of a placement
track, compared with their next gate (internship or placement season)?

Pure Python: no database, network, LLM or clock.  ``today`` is always passed in and every tunable
number lives in :class:`ForecastConfig`.  Nothing here schedules or saves anything; it reuses the
placement planner's pace estimate and minutes left, and never changes how the planner behaves.

The forecast must never reassure a student without evidence: with no placement study recorded it
gives no finish date and no outlook, only the hours a week needed and, when rule 12 allows it, a
separate provisional verdict from planned hours.

RULES
-----
1. Work left.  The required topics are the must-have topics of the chosen areas that are not done
   or skipped, plus every prerequisite of them (in any area, optional or not) that is not done or
   skipped.  Each topic's minutes left are :func:`placement_planner.remaining_minutes` at its
   area's pace.  Revision is not included (a ``revision_not_included`` note says so).  A topic the
   level check made known, or one not for the student's coding language (``TrackTopic.standing``),
   is left out like a done one (a ``level_check_left_out`` note counts them).  A likely known topic
   arrives already sized as its one confirming problem (``confirm_problem``; see
   placement_forecast_service), so nothing here treats it specially.
2. Pace.  The overall pace is :func:`placement_planner.estimate_pace` over every track topic.  An
   area's pace is its own timed evidence shrunk towards the OVERALL pace by
   ``area_prior_minutes``, so an area with little evidence falls back to the overall pace.
   ``pace_source`` is "own" from ``area_min_evidence_minutes`` of timed completed work.
3. Hours, by calendar week (Monday to Sunday).  The window is the last ``history_weeks`` complete
   weeks before today's week.  A week with any record (study time or planned tasks on any day) is
   recorded: its placement and other study minutes are added up.  A week with no record at all
   is unknown and left out, never counted as zero.  Placement hours a week = the mean over
   recorded weeks of time on placement (track) topics; other study time is returned separately.
4. Likely.  likely weeks = minutes left / placement minutes a week really studied.  Stated hours
   never feed "likely"; what they would give (all stated hours on placement topics) is shown
   separately as ``if_stated_hours``.  With no placement time recorded there is no finish date,
   no ``if_stated_hours`` date and the outlook is "unknown".
5. Range.  early = likely / (1 + early spread), late = likely * (1 + late spread), each spread
   ``hypot(pace spread, hours spread)`` and each part ``min + extra * prior / (prior + evidence)``.
   The late hours spread counts recorded weeks; the early one counts the weeks since the first
   record.  So a gap in the records (weeks unknown) only moves the late end later: it never makes
   the finish earlier or the range narrower than the same student without the gap.  Dates are
   counted in weeks of arithmetic, never simulated day by day, so there is no 120-day limit (the
   planner's ``max_projection_days`` does not apply); a finish more than ``max_forecast_weeks``
   away is reported as None.
6. Gate.  Internships: ``internship_lead_days`` before 3-1 starts.  Placements: the start of 4-1.
   A 3-1 or 4-1 record gives its own start date; otherwise the start is projected from the open
   semester (else the latest record) with the usual odd-semester start day.  Always
   ``basis = "usual"``: the usual timing, never a confirmed date.  With no kind asked for, the
   next gate on or after today is used.
7. Evidence.  Pace evidence = minutes of timed completed work; hours evidence = recorded weeks.
   Each is "none", "little", "some" or "good".
8. Outlook: done, safe (even the late end is before the gate), likely, at_risk, behind, unknown.
   "safe" needs at least "some" evidence for BOTH pace and hours and no recent gap of
   ``recent_gap_weeks`` or more; otherwise the best outlook is "likely" (``outlook_capped``).
   Missing areas cap it too: a judged area with no must-have topic at all (done ones count) means
   the work left is not known, so neither "safe" nor "done" may be said; the outlook is at most
   "likely" ("unknown" without a gate ahead).
10. Judged areas.  With no areas requested, the judged areas are the core areas
   (:data:`CORE_AREAS`) plus every other area that has topics, and ``missing_core_areas`` lists
   the core areas with no must-have topic.  With areas requested, only those are judged and
   ``missing_core_areas`` lists the requested ones with no must-have topic.
9. Problem results (alone, with help, could not) are stored (student_problem_results), counted per
   area and in the evidence, but do not move any date yet: there is nothing to calibrate them against.
11. CGPA, for the internship gate only (no cut-off is known for placements).  Most companies ask for
   ``internship_cgpa_cutoff`` or more: student-reported, checked on ``internship_cgpa_checked_on``.
   Below it the outlook is never "safe" or "likely" but at most "at_risk".  Not recorded is
   "not_known", never a pass: "safe" becomes "likely".  "done" stays (it is about topics only) and
   "unknown" stays; ``Forecast.cgpa`` is given with every outlook so the app can always say it.
12. Provisional verdict (``Forecast.provisional``), from planned hours, never studied ones.  Given only
   with no placement time in the window, work left, stated hours, a gate ahead, and a level-check
   result; a student in year 1 (who may skip the check) needs no result.  It compares the hours a week
   needed with all stated hours: "likely" when they cover the cautious need (never "safe"), "at_risk"
   when they cover only the likely need, else "behind".  With recorded weeks but no placement time in
   them it is at most "at_risk" (the plan was not followed), and rule 11's cap applies.  It changes
   neither the outlook ("unknown") nor any finish date.
"""

from __future__ import annotations

import math
from collections.abc import Collection, Mapping, Sequence
from dataclasses import dataclass, field, replace
from datetime import date, timedelta
from typing import Any, Literal

from nova.services.placement_planner import (
    DEFAULT_CONFIG,
    PlannerConfig,
    PlannerInput,
    Topic,
    estimate_pace,
    remaining_minutes,
    timed_evidence,
    validate,
)

GateKind = Literal["internship", "placement"]
Outcome = Literal["alone", "with_help", "could_not"]
OUTCOMES: tuple[str, ...] = ("alone", "with_help", "could_not")
GATE_SEMESTER: dict[str, int] = {"internship": 3, "placement": 4}  # year of study whose odd semester sets the gate
LEVELS = ("none", "little", "some", "good")
CORE_AREAS: tuple[str, ...] = ("dsa", "os", "dbms", "cn", "oop", "aptitude")
SKIPPED = "skipped"
LEFT_OUT_STANDINGS = ("known", "not_for_language")  # rule 1: left out like done topics


# --------------------------------------------------------------------------- #
# Configuration and inputs
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class ForecastConfig:
    """Every tunable constant of the forecast."""

    area_prior_minutes: float = 240.0  # weight of the overall pace in an area's pace
    area_min_evidence_minutes: float = 120.0  # an area's pace counts as its own from here
    pace_spread_min: float = 0.10
    pace_spread_extra: float = 0.60
    pace_spread_prior_minutes: float = 240.0
    hours_spread_min: float = 0.10
    hours_spread_extra: float = 0.60
    hours_spread_prior_weeks: float = 3.0
    history_weeks: int = 8  # complete calendar weeks before today's week
    little_pace_minutes: float = 300.0  # below: little pace evidence
    good_pace_minutes: float = 1200.0  # from here: good pace evidence
    little_weeks: int = 3  # fewer recorded weeks: little hours evidence
    good_weeks: int = 6  # from here: good hours evidence
    recent_gap_weeks: int = 2  # this many unrecorded weeks at the end of the window: no "safe"
    internship_lead_days: int = 30  # internships: this long before 3-1 starts
    usual_odd_start: tuple[int, int] = (8, 1)  # (month, day): nova_config usual_semester_dates "odd.start"
    max_forecast_weeks: int = 520  # a finish further away is reported as None
    max_slowest_areas: int = 3
    internship_cgpa_cutoff: float = 7.0  # most companies ask for this or more (student-reported)
    internship_cgpa_checked_on: date = date(2026, 12, 25)
    planner: PlannerConfig = DEFAULT_CONFIG


DEFAULT_FORECAST_CONFIG = ForecastConfig()


@dataclass(frozen=True)
class TrackTopic:
    """A topic of a placement track.  ``area`` groups it (the ``study_topics.track`` id, e.g. "dsa")."""

    topic: Topic
    area: str
    must_have: bool = True
    # level check: "known" | "not_for_language" (left out) | "likely_known" | "failed" (a problem testing
    # it was not solved alone; learnt normally, next_topic offers it first)
    standing: str | None = None
    confirm_problem: str | None = None  # likely_known: the one problem that confirms it (topic sized to it)
    confirm_url: str | None = None  # that problem's link


@dataclass(frozen=True)
class StudyDay:
    """What was recorded on one day.  A day that is not given is unknown."""

    day: date
    placement_minutes: float = 0.0  # focused time on placement (track) topics
    other_minutes: float = 0.0  # every other focused study time (coursework, own tasks)
    planned_minutes: float = 0.0  # tasks planned for the day: a record even when nothing was studied


@dataclass(frozen=True)
class SemesterRecord:
    """One ``student_semesters`` row."""

    year_of_study: int
    semester: int  # 1 = odd (August to December), 2 = even (January to May)
    starts_on: date
    ends_on: date
    is_open: bool = False


@dataclass(frozen=True)
class ProblemResult:
    """One attempt at a practice problem.  Not stored anywhere yet; see rule 9."""

    day: date
    area: str
    outcome: Outcome
    topic_id: str | None = None


@dataclass(frozen=True)
class ForecastInput:
    today: date
    topics: Sequence[TrackTopic]
    stated_minutes: Mapping[int, int] | None  # weekday (Mon=0) -> minutes of all study; None = never stated
    history: Sequence[StudyDay] = ()
    semesters: Sequence[SemesterRecord] = ()
    problem_results: Sequence[ProblemResult] = ()
    areas: Collection[str] | None = None  # areas whose must-have topics count; None = every area
    gate_kind: GateKind | None = None  # None = the next gate on or after today
    cgpa: float | None = None  # the student's recorded CGPA; None = not known
    level_checked: bool = False  # at least one level-check result is stored


class ForecastValidationError(ValueError):
    def __init__(self, problems: list[str]):
        super().__init__("; ".join(problems))
        self.problems = problems


# --------------------------------------------------------------------------- #
# Outputs
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class AreaForecast:
    area: str
    pace: float
    pace_source: str  # "own" | "overall"
    evidence_minutes: float  # timed completed work in this area
    must_have_minutes_left: int  # required minutes of this area at its pace (prerequisites included)
    topics_left: int
    problem_results: dict[str, int]


@dataclass(frozen=True)
class Gate:
    kind: str  # "internship" | "placement"
    day: date
    semester: str  # "3-1" or "4-1": the semester the gate is tied to
    semester_starts_on: date
    source: str  # "semester_record" (that semester's own start) | "projected" (usual start day)
    passed: bool
    basis: str = "usual"  # always: the usual timing, never a confirmed date


@dataclass(frozen=True)
class Range:
    early: float | None
    likely: float | None
    late: float | None


@dataclass(frozen=True)
class WeeklyHours:
    """Rule 3, in minutes a week."""

    placement: float | None  # None = no recorded week
    other: float | None
    recorded_weeks: int
    weeks_since_first_record: int  # recorded + unknown weeks from the first recorded week on
    trailing_gap_weeks: int  # unrecorded weeks at the end of the window (after the last record)
    window_weeks: int
    window_start: date
    window_end: date  # exclusive: the Monday of today's week


@dataclass(frozen=True)
class CgpaCheck:
    """Rule 11."""

    status: str  # "meets" | "below" | "not_known"
    current: float | None
    cutoff: float
    checked_on: date
    limits_verdict: bool = False  # the outlook or the provisional verdict was lowered because of it
    basis: str = "student_reported"  # always: where the cut-off comes from


@dataclass(frozen=True)
class Provisional:
    """Rule 12."""

    outlook: str  # likely | at_risk | behind
    needed_minutes: float  # a week, at the likely pace
    needed_minutes_cautious: float  # a week, at the slow pace
    planned_minutes: float  # a week, every stated study hour
    because: tuple[str, ...]  # what lowered it: "no_placement_time", "cgpa_below"
    basis: str = "planned_hours"  # always


@dataclass(frozen=True)
class Forecast:
    today: date
    areas_judged: tuple[str, ...]
    missing_core_areas: tuple[str, ...]  # judged areas with no must-have topic
    areas_counted: tuple[str, ...]  # judged areas with a must-have topic: what the verdict covers
    topics_left: int
    must_have_minutes_left: int  # at the likely pace
    must_have_minutes_range: tuple[int, int]  # (fast pace, slow pace)
    hours: WeeklyHours
    stated_weekly_minutes: float | None
    finish_weeks: Range
    finish: dict[str, date | None]  # early / likely / late, from the placement hours really studied
    if_stated: dict[str, Any] | None  # what all stated hours on placement topics would give
    gate: Gate | None
    weeks_to_gate: float | None
    hours_per_week_needed: float | None  # likely minutes left over the weeks to the gate
    hours_per_week_needed_cautious: float | None  # at the slow pace
    outlook: str  # done | safe | likely | at_risk | behind | unknown
    overall_pace: float
    slowest_areas: tuple[str, ...]
    areas: tuple[AreaForecast, ...]
    evidence: dict[str, Any]
    notes: tuple[dict[str, Any], ...]
    problem_results: dict[str, int] = field(default_factory=dict)
    cgpa: CgpaCheck | None = None  # None unless the gate is the internship one
    provisional: Provisional | None = None

    def to_dict(self) -> dict[str, Any]:
        def d(x: date | None) -> str | None:
            return x.isoformat() if x else None

        def r(x: float | None, n: int = 1) -> float | None:
            return None if x is None else round(x, n)

        def hrs(minutes: float | None) -> float | None:
            return None if minutes is None else round(minutes / 60, 1)

        return {
            "today": d(self.today),
            "areas_judged": list(self.areas_judged),
            "missing_core_areas": list(self.missing_core_areas),
            "areas_counted": list(self.areas_counted),
            "topics_left": self.topics_left,
            "must_have_hours_left": hrs(self.must_have_minutes_left),
            "must_have_hours_left_range": [hrs(m) for m in self.must_have_minutes_range],
            "hours_per_week": {
                "placement": hrs(self.hours.placement),
                "other_study": hrs(self.hours.other),
                "stated": hrs(self.stated_weekly_minutes),
            },
            "finish": {k: d(v) for k, v in self.finish.items()},
            "finish_weeks": {
                "early": r(self.finish_weeks.early),
                "likely": r(self.finish_weeks.likely),
                "late": r(self.finish_weeks.late),
            },
            "if_stated_hours": None
            if self.if_stated is None
            else {
                "hours_per_week": hrs(self.if_stated["minutes_per_week"]),
                "finish_likely": d(self.if_stated["finish_likely"]),
                "weeks": r(self.if_stated["weeks"]),
            },
            "gate": None
            if self.gate is None
            else {
                "kind": self.gate.kind,
                "date": d(self.gate.day),
                "semester": self.gate.semester,
                "semester_starts_on": d(self.gate.semester_starts_on),
                "source": self.gate.source,
                "basis": self.gate.basis,
                "passed": self.gate.passed,
            },
            "weeks_to_gate": r(self.weeks_to_gate),
            "hours_per_week_needed": r(self.hours_per_week_needed),
            "hours_per_week_needed_cautious": r(self.hours_per_week_needed_cautious),
            "outlook": self.outlook,
            "cgpa": None
            if self.cgpa is None
            else {
                "status": self.cgpa.status,
                "current": self.cgpa.current,
                "cutoff": self.cgpa.cutoff,
                "basis": self.cgpa.basis,
                "checked_on": d(self.cgpa.checked_on),
                "limits_verdict": self.cgpa.limits_verdict,
            },
            "provisional": None
            if self.provisional is None
            else {
                "outlook": self.provisional.outlook,
                "basis": self.provisional.basis,
                "hours_per_week_needed": hrs(self.provisional.needed_minutes),
                "hours_per_week_needed_cautious": hrs(self.provisional.needed_minutes_cautious),
                "hours_per_week_planned": hrs(self.provisional.planned_minutes),
                "because": list(self.provisional.because),
            },
            "overall_pace": r(self.overall_pace, 2),
            "slowest_areas": list(self.slowest_areas),
            "areas": [
                {
                    "area": a.area,
                    "pace": r(a.pace, 2),
                    "pace_source": a.pace_source,
                    "evidence_hours": hrs(a.evidence_minutes),
                    "must_have_hours_left": hrs(a.must_have_minutes_left),
                    "topics_left": a.topics_left,
                    "problem_results": dict(a.problem_results),
                }
                for a in self.areas
            ],
            "evidence": dict(self.evidence),
            "problem_results": dict(self.problem_results),
            "notes": [dict(n) for n in self.notes],
        }


# --------------------------------------------------------------------------- #
# Pieces
# --------------------------------------------------------------------------- #


def validate_input(inp: ForecastInput) -> None:
    problems: list[str] = []
    try:
        validate(PlannerInput(topics=[t.topic for t in inp.topics], today=inp.today,
                              stated_minutes=inp.stated_minutes or {}))
    except ValueError as e:
        problems.extend(getattr(e, "problems", [str(e)]))
    for t in inp.topics:
        if not t.area.strip():
            problems.append(f"topic {t.topic.id}: empty area")
    for h in inp.history:
        if h.placement_minutes < 0 or h.other_minutes < 0 or h.planned_minutes < 0:
            problems.append(f"history {h.day}: negative minutes")
    for p in inp.problem_results:
        if p.outcome not in OUTCOMES:
            problems.append(f"problem result {p.day}: unknown outcome {p.outcome!r}")
    if inp.gate_kind is not None and inp.gate_kind not in GATE_SEMESTER:
        problems.append(f"unknown gate kind {inp.gate_kind!r}")
    if inp.cgpa is not None and not 0 <= inp.cgpa <= 10:
        problems.append("cgpa: out of range")
    for s in inp.semesters:
        if s.semester not in (1, 2) or not 1 <= s.year_of_study <= 5:
            problems.append(f"semester {s.year_of_study}-{s.semester}: out of range")
    if problems:
        raise ForecastValidationError(problems)


def area_paces(
    topics: Sequence[TrackTopic], cfg: ForecastConfig = DEFAULT_FORECAST_CONFIG
) -> tuple[float, dict[str, tuple[float, float, str]]]:
    """(overall pace, {area: (pace, timed evidence minutes, "own" | "overall")}).  Rule 2."""
    pc = cfg.planner
    overall = estimate_pace([t.topic for t in topics], pc)
    by_area: dict[str, list[Topic]] = {}
    for t in topics:
        by_area.setdefault(t.area, []).append(t.topic)
    out: dict[str, tuple[float, float, str]] = {}
    k = cfg.area_prior_minutes
    for area, ts in by_area.items():
        est, focus = timed_evidence(ts, pc)
        pace = (k * overall + focus) / (k + est)
        pace = min(pc.pace_max, max(pc.pace_min, pace))
        out[area] = (pace, est, "own" if est >= cfg.area_min_evidence_minutes else "overall")
    return overall, out


def required_topics(inp: ForecastInput, cfg: ForecastConfig = DEFAULT_FORECAST_CONFIG) -> list[TrackTopic]:
    """Rule 1: must-have topics of the chosen areas, and their prerequisites, not done or skipped."""
    done = cfg.planner.done_status
    by_id = {t.topic.id: t for t in inp.topics}

    def open_(t: TrackTopic) -> bool:
        return t.topic.status not in (done, SKIPPED) and t.standing not in LEFT_OUT_STANDINGS

    chosen = set(inp.areas) if inp.areas is not None else None
    todo = [t.topic.id for t in inp.topics if t.must_have and (chosen is None or t.area in chosen) and open_(t)]
    seen: set[str] = set()
    while todo:
        tid = todo.pop()
        if tid in seen:
            continue
        seen.add(tid)
        for p in by_id[tid].topic.prerequisites:
            if p in by_id and open_(by_id[p]):
                todo.append(p)
    return [t for t in inp.topics if t.topic.id in seen]


def week_start(day: date) -> date:
    return day - timedelta(days=day.weekday())


def weekly_hours(
    today: date, history: Sequence[StudyDay], cfg: ForecastConfig = DEFAULT_FORECAST_CONFIG
) -> WeeklyHours:
    """Rule 3: placement and other study minutes a week, by calendar week."""
    end = week_start(today)
    start = end - timedelta(weeks=cfg.history_weeks)
    placement: dict[date, float] = {}
    other: dict[date, float] = {}
    for h in history:
        if not start <= h.day < end:
            continue
        if h.placement_minutes <= 0 and h.other_minutes <= 0 and h.planned_minutes <= 0:
            continue  # nothing recorded that day
        w = week_start(h.day)
        placement[w] = placement.get(w, 0.0) + h.placement_minutes
        other[w] = other.get(w, 0.0) + h.other_minutes
    weeks = sorted(placement)
    n = len(weeks)
    if not weeks:
        return WeeklyHours(None, None, 0, 0, 0, cfg.history_weeks, start, end)
    since_first = (end - weeks[0]).days // 7
    trailing = (end - weeks[-1]).days // 7 - 1
    return WeeklyHours(
        placement=sum(placement.values()) / n,
        other=sum(other.values()) / n,
        recorded_weeks=n,
        weeks_since_first_record=since_first,
        trailing_gap_weeks=trailing,
        window_weeks=cfg.history_weeks,
        window_start=start,
        window_end=end,
    )


def _level(value: float, little: float, good: float) -> str:
    if value <= 0:
        return "none"
    if value < little:
        return "little"
    if value < good:
        return "some"
    return "good"


def _spread(minimum: float, extra: float, prior: float, evidence: float) -> float:
    return minimum + extra * prior / (prior + max(0.0, evidence))


def _current_semester(records: Sequence[SemesterRecord]) -> SemesterRecord | None:
    """The open semester, else the latest record."""
    opened = [s for s in records if s.is_open]
    return opened[0] if len(opened) == 1 else (max(records, key=lambda s: s.starts_on) if records else None)


def _semester_start(
    target_year: int, records: Sequence[SemesterRecord], cfg: ForecastConfig
) -> tuple[date, str] | None:
    """Start of the odd semester of ``target_year`` of study: its own record, else projected."""
    own = [s for s in records if s.year_of_study == target_year and s.semester == 1]
    if own:
        return max(own, key=lambda s: s.starts_on).starts_on, "semester_record"
    base = _current_semester(records)
    if base is None:
        return None
    # An odd semester starts in the calendar year of its own starts_on; the odd semester after an
    # even one starts in the even one's calendar year.
    year = base.starts_on.year + (target_year - base.year_of_study) - (1 if base.semester == 2 else 0)
    month, day = cfg.usual_odd_start
    try:
        return date(year, month, day), "projected"
    except ValueError:
        return None


def find_gate(
    today: date,
    records: Sequence[SemesterRecord],
    kind: GateKind | None = None,
    cfg: ForecastConfig = DEFAULT_FORECAST_CONFIG,
) -> Gate | None:
    """Rule 6.  None without any semester record (or when no gate can be dated)."""
    gates: dict[str, Gate] = {}
    for k, year in GATE_SEMESTER.items():
        found = _semester_start(year, records, cfg)
        if found is None:
            continue
        start, source = found
        day = start - timedelta(days=cfg.internship_lead_days) if k == "internship" else start
        gates[k] = Gate(k, day, f"{year}-1", start, source, passed=day < today)
    if kind is not None:
        return gates.get(kind)
    upcoming = [g for g in gates.values() if not g.passed]
    if upcoming:
        return min(upcoming, key=lambda g: g.day)
    return gates.get("placement")  # both passed: report the last one, marked passed


def _outlook(finish: Range, weeks_to_gate: float | None) -> str:
    """Rule 8 before the evidence cap."""
    if finish.likely == 0:
        return "done"
    if weeks_to_gate is None or weeks_to_gate < 0 or finish.likely is None or finish.early is None:
        return "unknown"
    if finish.late is not None and finish.late <= weeks_to_gate:
        return "safe"
    if finish.likely <= weeks_to_gate:
        return "likely"
    if finish.early <= weeks_to_gate:
        return "at_risk"
    return "behind"


def _cgpa_check(cgpa: float | None, gate: Gate | None, cfg: ForecastConfig) -> CgpaCheck | None:
    """Rule 11.  None unless the gate is the internship one."""
    if gate is None or gate.kind != "internship":
        return None
    status = "not_known" if cgpa is None else "meets" if cgpa >= cfg.internship_cgpa_cutoff else "below"
    return CgpaCheck(status, cgpa, cfg.internship_cgpa_cutoff, cfg.internship_cgpa_checked_on)


def _provisional(
    inp: ForecastInput, hours: WeeklyHours, needed: float | None, needed_cautious: float | None,
    stated: float | None, cgpa: CgpaCheck | None,
) -> Provisional | None:
    """Rule 12.  ``needed`` and ``stated`` are minutes a week."""
    if hours.placement or not needed or needed_cautious is None or not stated:
        return None
    semester = _current_semester(inp.semesters)
    if not inp.level_checked and (semester is None or semester.year_of_study != 1):
        return None
    outlook = "likely" if stated >= needed_cautious else "at_risk" if stated >= needed else "behind"
    because: list[str] = []
    if outlook == "likely":
        if hours.recorded_weeks:
            because.append("no_placement_time")
        if cgpa is not None and cgpa.status == "below":
            because.append("cgpa_below")
        if because:
            outlook = "at_risk"
    return Provisional(outlook, needed, needed_cautious, stated, tuple(because))


# --------------------------------------------------------------------------- #
# The forecast
# --------------------------------------------------------------------------- #


def forecast(inp: ForecastInput, config: ForecastConfig | None = None) -> Forecast:
    cfg = config or DEFAULT_FORECAST_CONFIG
    validate_input(inp)
    pc = cfg.planner
    notes: list[dict[str, Any]] = [
        {"code": "revision_not_included", "message": "Hours left cover first-time study only, not revision."}
    ]
    today = inp.today

    overall, paces = area_paces(inp.topics, cfg)
    required = required_topics(inp, cfg)
    with_must_have = {t.area for t in inp.topics if t.must_have}
    if inp.areas is not None:
        judged = sorted(set(inp.areas))
    else:
        judged = sorted(set(CORE_AREAS) | {t.area for t in inp.topics})
    missing = tuple(a for a in (judged if inp.areas is not None else CORE_AREAS) if a not in with_must_have)
    if missing:
        notes.append({"code": "missing_core_areas", "areas": list(missing),
                      "message": "Some areas have no topics yet, so the work left is not fully known."})

    # --- work left ----------------------------------------------------------
    left_by_area: dict[str, int] = {}
    count_by_area: dict[str, int] = {}
    total_left = 0
    for t in required:
        m = remaining_minutes(t.topic, paces[t.area][0], pc)
        left_by_area[t.area] = left_by_area.get(t.area, 0) + m
        count_by_area[t.area] = count_by_area.get(t.area, 0) + 1
        total_left += m
    skipped = [
        t.topic.id for t in inp.topics
        if t.must_have and t.topic.status == SKIPPED and (inp.areas is None or t.area in inp.areas)
    ]
    if skipped:
        notes.append({"code": "skipped_must_have_left_out", "topics": len(skipped)})
    checked = [
        t.topic.id for t in inp.topics
        if t.must_have and t.standing in LEFT_OUT_STANDINGS and (inp.areas is None or t.area in inp.areas)
    ]
    if checked:
        notes.append({"code": "level_check_left_out", "topics": len(checked)})
    if not any(t.must_have and (inp.areas is None or t.area in inp.areas) for t in inp.topics):
        notes.append({"code": "no_must_have_topics", "areas": judged})

    # --- evidence -------------------------------------------------------------
    pace_evidence = sum(e for _p, e, _s in paces.values())
    hours = weekly_hours(today, inp.history, cfg)
    pace_level = _level(pace_evidence, cfg.little_pace_minutes, cfg.good_pace_minutes)
    hours_level = _level(hours.recorded_weeks, cfg.little_weeks, cfg.good_weeks)
    level = min(pace_level, hours_level, key=LEVELS.index)
    s_pace = _spread(cfg.pace_spread_min, cfg.pace_spread_extra, cfg.pace_spread_prior_minutes, pace_evidence)

    def s_hours(weeks: int) -> float:
        return _spread(cfg.hours_spread_min, cfg.hours_spread_extra, cfg.hours_spread_prior_weeks, weeks)

    spread_late = math.hypot(s_pace, s_hours(hours.recorded_weeks))
    spread_early = math.hypot(s_pace, s_hours(hours.weeks_since_first_record))  # <= spread_late
    if LEVELS.index(level) < LEVELS.index("some"):
        notes.append({"code": "little_evidence", "level": level, "pace": pace_level, "hours": hours_level,
                      "message": "Few records so far: the range is wide and will narrow as you log study time."})
    unknown_weeks = hours.window_weeks - hours.recorded_weeks
    if unknown_weeks:
        notes.append({"code": "unrecorded_weeks_unknown", "weeks": unknown_weeks,
                      "window_weeks": hours.window_weeks,
                      "message": "Weeks with nothing recorded are treated as unknown, not as zero study."})
    if hours.recorded_weeks and hours.trailing_gap_weeks >= 1:
        notes.append({"code": "no_recent_records", "weeks": hours.trailing_gap_weeks})

    # --- hours a week ------------------------------------------------------------
    stated_w: float | None = None
    if inp.stated_minutes is not None and any(v > 0 for v in inp.stated_minutes.values()):
        stated_w = float(sum(max(0, inp.stated_minutes.get(w, 0)) for w in range(7)))
    else:
        notes.append({"code": "no_stated_hours"})
    placement_w = hours.placement
    if hours.recorded_weeks and stated_w is not None:
        studied_total = (hours.placement or 0.0) + (hours.other or 0.0)
        if studied_total < 0.8 * stated_w:
            notes.append({"code": "studied_below_stated", "studied_hours": round(studied_total / 60, 1),
                          "stated_hours": round(stated_w / 60, 1)})
    if placement_w is not None and hours.other is not None and hours.other > 2 * max(placement_w, 1.0):
        notes.append({"code": "mostly_other_study", "placement_hours": round(placement_w / 60, 1),
                      "other_hours": round(hours.other / 60, 1)})

    # --- finish range -------------------------------------------------------------
    low_left = math.floor(total_left / (1 + s_pace))
    high_left = math.ceil(total_left * (1 + s_pace))
    early_w: float | None
    likely_w: float | None
    late_w: float | None
    if total_left == 0:
        early_w = likely_w = late_w = 0.0
    elif not placement_w:
        early_w = likely_w = late_w = None
        notes.append({"code": "no_placement_study_yet",
                      "message": "No time on placement topics recorded yet, so there is no finish date."})
    else:
        likely_w = total_left / placement_w
        early_w = likely_w / (1 + spread_early)
        late_w = likely_w * (1 + spread_late)
    finish_w = Range(early_w, likely_w, late_w)

    def when(weeks: float | None, key: str) -> date | None:
        if weeks is None:
            return None
        if weeks > cfg.max_forecast_weeks:
            notes.append({"code": "beyond_forecast_range", "which": key, "weeks": round(weeks)})
            return None
        return today + timedelta(days=math.ceil(weeks * 7 - 1e-9))

    finish = {"early": when(early_w, "early"), "likely": when(likely_w, "likely"), "late": when(late_w, "late")}

    if_stated: dict[str, Any] | None = None
    if stated_w and placement_w and total_left > 0:
        weeks = total_left / stated_w
        if_stated = {"minutes_per_week": stated_w, "weeks": weeks, "finish_likely": when(weeks, "if_stated")}
        notes.append({"code": "if_stated_assumes_all_hours_on_placement",
                      "message": "if_stated_hours assumes every stated study hour goes to placement topics."})

    # --- gate ------------------------------------------------------------------------
    gate = find_gate(today, inp.semesters, inp.gate_kind, cfg)
    weeks_to_gate: float | None = None
    needed = needed_cautious = None
    if gate is None:
        notes.append({"code": "no_gate", "message": "No semester records, so the gate cannot be worked out."}
                     if not inp.semesters else {"code": "no_gate"})
    else:
        notes.append({"code": "gate_usual", "kind": gate.kind,
                      "message": f"The {gate.kind} gate is the usual timing, not a confirmed date."})
        if gate.passed:
            notes.append({"code": "gate_passed", "kind": gate.kind, "date": gate.day.isoformat()})
        else:
            weeks_to_gate = (gate.day - today).days / 7
            if weeks_to_gate > 0:
                needed = total_left / weeks_to_gate
                needed_cautious = high_left / weeks_to_gate

    # --- outlook ----------------------------------------------------------------------
    outlook = _outlook(finish_w, weeks_to_gate)
    if outlook == "safe":
        why = [k for k, lv in (("pace", pace_level), ("hours", hours_level)) if LEVELS.index(lv) < LEVELS.index("some")]
        if hours.trailing_gap_weeks >= cfg.recent_gap_weeks:
            why.append("recent_gap")
        if why:
            outlook = "likely"
            notes.append({"code": "outlook_capped", "to": "likely", "because": why})
    if missing and outlook in ("safe", "done"):
        capped = "likely" if weeks_to_gate is not None else "unknown"
        notes.append({"code": "outlook_capped", "to": capped, "because": ["missing_core_areas"]})
        outlook = capped
    cgpa = _cgpa_check(inp.cgpa, gate, cfg)
    if cgpa is not None and cgpa.status != "meets":
        notes.append({"code": f"cgpa_{cgpa.status}", "cutoff": cgpa.cutoff})
        lowered = {"below": {"safe": "at_risk", "likely": "at_risk"}, "not_known": {"safe": "likely"}}[cgpa.status]
        if outlook in lowered:
            outlook = lowered[outlook]
            notes.append({"code": "outlook_capped", "to": outlook, "because": [f"cgpa_{cgpa.status}"]})
            cgpa = replace(cgpa, limits_verdict=True)
    provisional = _provisional(inp, hours, needed, needed_cautious, stated_w, cgpa)
    if provisional is not None:
        notes.append({"code": "provisional_from_planned_hours",
                      "message": "Based on all the study hours planned, not on hours studied."})
        if cgpa is not None and "cgpa_below" in provisional.because:
            cgpa = replace(cgpa, limits_verdict=True)

    # --- areas -------------------------------------------------------------------------
    results: dict[str, dict[str, int]] = {}
    for p in inp.problem_results:
        results.setdefault(p.area, dict.fromkeys(OUTCOMES, 0))[p.outcome] += 1
    total_results = dict.fromkeys(OUTCOMES, 0)
    for counts in results.values():
        for k, v in counts.items():
            total_results[k] += v
    if inp.problem_results:
        notes.append({"code": "problem_results_not_used_in_dates", "count": len(inp.problem_results)})
    areas = sorted(
        (
            AreaForecast(
                area=a,
                pace=paces[a][0],
                pace_source=paces[a][2],
                evidence_minutes=paces[a][1],
                must_have_minutes_left=left_by_area.get(a, 0),
                topics_left=count_by_area.get(a, 0),
                problem_results=results.get(a, dict.fromkeys(OUTCOMES, 0)),
            )
            for a in sorted(paces)
        ),
        key=lambda a: (-a.pace, a.area),
    )
    slowest = tuple(
        a.area for a in areas if a.pace_source == "own" and a.must_have_minutes_left > 0
    )[: cfg.max_slowest_areas]
    if not slowest and total_left > 0:
        notes.append({"code": "no_area_has_enough_evidence"})

    evidence = {
        "level": level,
        "pace_level": pace_level,
        "hours_level": hours_level,
        "timed_completed_hours": round(pace_evidence / 60, 1),
        "recorded_weeks": hours.recorded_weeks,
        "unrecorded_weeks": unknown_weeks,
        "window_weeks": hours.window_weeks,
        "window": [hours.window_start.isoformat(), (hours.window_end - timedelta(days=1)).isoformat()],
        "problem_results": len(inp.problem_results),
        "spread_early": round(spread_early, 2),
        "spread_late": round(spread_late, 2),
    }

    return Forecast(
        today=today,
        areas_judged=tuple(judged),
        missing_core_areas=missing,
        areas_counted=tuple(a for a in judged if a in with_must_have),
        topics_left=len(required),
        must_have_minutes_left=total_left,
        must_have_minutes_range=(low_left, high_left),
        hours=hours,
        stated_weekly_minutes=stated_w,
        finish_weeks=finish_w,
        finish=finish,
        if_stated=if_stated,
        gate=gate,
        weeks_to_gate=weeks_to_gate,
        hours_per_week_needed=None if needed is None else needed / 60,
        hours_per_week_needed_cautious=None if needed_cautious is None else needed_cautious / 60,
        outlook=outlook,
        overall_pace=overall,
        slowest_areas=slowest,
        areas=tuple(areas),
        evidence=evidence,
        notes=tuple(notes),
        problem_results=total_results,
        cgpa=cgpa,
        provisional=provisional,
    )
