"""Placement planner -- deterministic study-plan scheduling for Nova.

Pure Python: no database, network, LLM or clock.  ``today`` is always passed in and every
tunable number lives in :class:`PlannerConfig`.  This module is the only place that decides
scheduling; it does not call ``tasks_service.reschedule_missed_tasks``.

PERSISTENCE (not implemented here): a later change will persist a :class:`PlacementPlan` through
``tasks_service.replan_weekly_tasks``, which marks every *omitted* pending task of a week as
``dropped`` (so the caller must include or protect the fixed tasks, which keep their ids) and
handles one ``week_start`` at a time (so a plan crossing a week boundary must be split).

RULES
-----
1. ``validate`` rejects cycles, unknown ids and ``counter_done > counter_total``.  Topics outside
   the syllabus are excluded; a prerequisite that is excluded is treated as satisfied and reported
   in ``blocked_by_excluded``.
2. Remaining minutes: :func:`remaining_minutes`.  3. Pace: :func:`estimate_pace`.
4. Scheduling uses the stated weekday minutes at 100%.  The learned estimate
   (:func:`estimate_capacity`) only drives ``status`` (on_track at 85% of it, at_risk at 100%) and
   the ``above_usual_pace`` warning, so a good day is never starved of work because of an average.
5. Plain earliest-deadline-first on each topic's OWN deadline, ties by prerequisite depth then
   template order, no deadline last.  A topic is available once its prerequisites are complete, and
   a topic is complete only when its own work is done AND every prerequisite is complete: the whole
   chain counts.  The effective deadline (earliest of own and dependents') feeds reasons, slack,
   lateness and status, never the order.  Known limitation: a prerequisite without a deadline is
   scheduled after deadline-bearing topics, so callers should date it no later than its dependents.
   The planner warns (``prerequisite_missing_deadline``, ``prerequisite_deadline_too_late``,
   reporting the dependent with the earliest deadline) instead of reordering.
6. Slack is counted in cumulative study minutes: capacity up to the deadline day, with the latest
   finish propagated back through prerequisites.
7. Sessions are 25-50 minutes; a day under 25 gets one shorter session (min 10); a topic's final
   piece may be shorter; days under 10 usable minutes are listed in ``days_below_min``.
8. Student-created tasks (and pending tasks without a topic) are fixed: never moved or dropped,
   subtracted from capacity, and no duplicate work is generated for them.  Fixed tasks of a topic
   are added in date order until they cover its remaining work; the topic's fixed work is complete
   on that date.  Later tasks are extra: they use capacity but never delay dependents.  Tasks dated
   before ``today`` are kept in the output but cover nothing and use no capacity.
9. Status covers the full remaining work, projected past the horizon: on_track = deadlines met at
   85%, at_risk = met at 100% only, infeasible = missed at 100%.  For status and shortfall only, a
   day's fixed minutes count up to that day's capacity (tasks in id order).  ``minutes_short``
   counts every minute once: generated minutes placed late or not at all, plus counted fixed
   minutes dated after the effective deadline.
10. :func:`replan_missed` keeps *today's* pending tasks fixed and re-plans the rest.
11. Every task carries a machine-readable ``reason`` dict.

Leftover pockets under 10 minutes are reported as ``idle_minutes``.
"""

from __future__ import annotations

import math
from collections import Counter
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from datetime import date, timedelta
from typing import Any

# --------------------------------------------------------------------------- #
# Configuration and inputs
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class PlannerConfig:
    """Every tunable constant of the planner."""

    horizon_days: int = 7
    session_min: int = 25
    session_max: int = 50
    short_session_min: int = 10
    status_fraction: float = 0.85  # on_track needs deadlines met at this share; NEVER caps scheduling
    full_fraction: float = 1.0  # at_risk vs infeasible is decided at this share
    pace_min: float = 0.5
    pace_max: float = 2.0
    pace_prior_minutes: float = 120.0  # weight of the "pace = 1.0" prior
    timed_coverage_min: float = 0.5
    capacity_prior_days: float = 2.0  # weight of the stated minutes
    max_projection_days: int = 120
    done_status: str = "done"


DEFAULT_CONFIG = PlannerConfig()


@dataclass(frozen=True)
class Topic:
    id: str
    subject: str
    est_minutes: int
    prerequisites: tuple[str, ...] = ()
    deadline: date | None = None
    template_order: int = 0
    in_syllabus: bool = True
    status: str = "todo"
    focused_minutes: float = 0.0
    counter_done: int | None = None
    counter_total: int | None = None


@dataclass(frozen=True)
class ExistingTask:
    id: str
    topic_id: str | None
    planned_for: date
    minutes: int
    student_created: bool = False


@dataclass(frozen=True)
class CounterProgress:
    topic_id: str
    units: float


@dataclass(frozen=True)
class DayHistory:
    day: date
    planned_minutes: float
    focused_minutes: float
    counter_progress: tuple[CounterProgress, ...] = ()
    finished_all_planned: bool = False  # every planned task of the day was completed


@dataclass(frozen=True)
class PlannerInput:
    topics: Sequence[Topic]
    today: date
    stated_minutes: Mapping[int, int]  # weekday (Mon=0) -> minutes
    existing_tasks: Sequence[ExistingTask] = ()
    history: Sequence[DayHistory] = ()


class PlannerValidationError(ValueError):
    def __init__(self, problems: list[str]):
        super().__init__("; ".join(problems))
        self.problems = problems


# --------------------------------------------------------------------------- #
# Outputs
# --------------------------------------------------------------------------- #


@dataclass(frozen=True)
class PlannedTask:
    day: date
    topic_id: str | None
    subject: str | None
    minutes: int
    fixed: bool
    student_created: bool
    task_id: str | None
    reason: dict[str, Any]


@dataclass(frozen=True)
class TopicSummary:
    topic_id: str
    remaining_minutes: int
    planned_minutes: int
    effective_deadline: date | None
    completion: date | None
    lateness_days: int  # vs the topic's own deadline, 0 when on time / no deadline
    slack_minutes: int | None


@dataclass(frozen=True)
class PlacementPlan:
    tasks: tuple[PlannedTask, ...]
    status: str
    minutes_short: int
    minutes_short_at_plan: int
    minutes_short_at_full: int
    affected_topics: tuple[str, ...]
    unscheduled_minutes: dict[str, int]
    days_below_min: tuple[tuple[date, int], ...]
    overloaded_fixed_days: tuple[date, ...]
    idle_minutes: int
    excluded_topics: tuple[str, ...]
    blocked_by_excluded: tuple[tuple[str, str], ...]
    pace: float
    capacity: dict[int, float]  # weekday -> learned estimate in minutes (100%); drives status/warnings
    scheduled_capacity: dict[int, float]  # weekday -> stated minutes the scheduler may use
    warnings: tuple[dict[str, Any], ...]  # machine-readable, e.g. code=above_usual_pace
    summaries: dict[str, TopicSummary]
    tasks_moved: int
    dropped_task_ids: tuple[str, ...]
    missed_deadlines: int = 0  # topics finishing after their effective deadline in the scheduled plan
    worst_lateness_days: int | None = None  # signed: negative = days to spare; None = no deadlines

    def generated(self) -> list[PlannedTask]:
        return [t for t in self.tasks if not t.fixed]


# --------------------------------------------------------------------------- #
# Validation
# --------------------------------------------------------------------------- #


def validate(inp: PlannerInput) -> None:
    problems: list[str] = []
    ids: set[str] = set()
    for t in inp.topics:
        if t.id in ids:
            problems.append(f"duplicate topic id {t.id}")
        ids.add(t.id)
        if t.est_minutes <= 0:
            problems.append(f"topic {t.id}: est_minutes must be positive")
        if t.focused_minutes < 0:
            problems.append(f"topic {t.id}: negative focused_minutes")
        if (t.counter_done is None) != (t.counter_total is None):
            problems.append(f"topic {t.id}: counter_done and counter_total must be given together")
        elif t.counter_total is not None and t.counter_done is not None:
            if t.counter_total <= 0:
                problems.append(f"topic {t.id}: counter_total must be positive")
            if t.counter_done < 0:
                problems.append(f"topic {t.id}: negative counter_done")
            if t.counter_done > t.counter_total:
                problems.append(f"topic {t.id}: counter_done {t.counter_done} > counter_total {t.counter_total}")
    for t in inp.topics:
        for p in t.prerequisites:
            if p not in ids:
                problems.append(f"topic {t.id}: unknown prerequisite {p}")
    for task in inp.existing_tasks:
        if task.topic_id is not None and task.topic_id not in ids:
            problems.append(f"task {task.id}: unknown topic {task.topic_id}")
        if task.minutes <= 0:
            problems.append(f"task {task.id}: minutes must be positive")
    for h in inp.history:
        for c in h.counter_progress:
            if c.topic_id not in ids:
                problems.append(f"history {h.day}: unknown topic {c.topic_id}")
    if not problems:
        ordered = _topological({t.id: tuple(t.prerequisites) for t in inp.topics}, {})
        if len(ordered) < len(inp.topics):
            problems.append("prerequisite cycle involving " + ", ".join(sorted(ids - set(ordered))))
    if problems:
        raise PlannerValidationError(problems)


# --------------------------------------------------------------------------- #
# Pace, remaining work, capacity
# --------------------------------------------------------------------------- #


def estimate_pace(topics: Sequence[Topic], cfg: PlannerConfig = DEFAULT_CONFIG) -> float:
    """Rule 3: focused / estimated minutes of *timed* completed work.

    Completed work is the whole estimate of a done topic or the done fraction of a counter
    topic.  A topic only qualifies when its timed minutes cover at least ``timed_coverage_min``
    of that completed estimate, so untimed work is never read as fast work.  The ratio is
    shrunk towards 1.0 by a prior of ``pace_prior_minutes`` estimated minutes, then clamped.
    """
    sum_est, sum_focus = timed_evidence(topics, cfg)
    pace = (cfg.pace_prior_minutes + sum_focus) / (cfg.pace_prior_minutes + sum_est)
    return min(cfg.pace_max, max(cfg.pace_min, pace))


def timed_evidence(topics: Sequence[Topic], cfg: PlannerConfig = DEFAULT_CONFIG) -> tuple[float, float]:
    """(estimated, focused) minutes of the timed completed work that :func:`estimate_pace` uses."""
    sum_est = 0.0
    sum_focus = 0.0
    for t in topics:
        if not t.in_syllabus:
            continue
        if t.status == cfg.done_status:
            completed = float(t.est_minutes)
        elif t.counter_total:
            completed = t.est_minutes * (t.counter_done or 0) / t.counter_total
        else:
            continue
        if completed <= 0 or t.focused_minutes < cfg.timed_coverage_min * completed:
            continue
        sum_est += completed
        sum_focus += t.focused_minutes
    return sum_est, sum_focus


def remaining_minutes(t: Topic, pace: float, cfg: PlannerConfig = DEFAULT_CONFIG) -> int:
    """Rule 2."""
    if t.status == cfg.done_status:
        return 0
    if t.counter_total:
        frac_left = 1.0 - (t.counter_done or 0) / t.counter_total
        return max(0, math.ceil(t.est_minutes * pace * frac_left - 1e-9))
    return max(cfg.session_min, math.ceil(t.est_minutes * pace - t.focused_minutes - 1e-9))


def estimate_capacity(
    stated: Mapping[int, int],
    history: Sequence[DayHistory],
    topics: Sequence[Topic],
    pace: float,
    cfg: PlannerConfig = DEFAULT_CONFIG,
) -> dict[int, float]:
    """Rule 4: stated minutes per weekday shrunk towards observed minutes.

    Observed = max(focused, counter progress converted to minutes).  Days with nothing planned
    are ignored.  A day on which everything planned was finished (observed >= planned, or
    ``finished_all_planned``) is censored: the student may have had more time, so it counts as
    evidence of capacity >= planned and can only raise the estimate.
    """
    by_id = {t.id: t for t in topics}
    samples: dict[int, list[float]] = {w: [] for w in range(7)}
    censored: dict[int, list[float]] = {w: [] for w in range(7)}
    for h in history:
        if h.planned_minutes <= 0:
            continue
        w = h.day.weekday()
        counter_min = 0.0
        for c in h.counter_progress:
            t = by_id.get(c.topic_id)
            if t is not None and t.counter_total:
                counter_min += t.est_minutes * pace * c.units / t.counter_total
        observed = max(h.focused_minutes, counter_min)
        if observed >= h.planned_minutes or h.finished_all_planned:
            censored[w].append(max(observed, h.planned_minutes, float(stated.get(w, 0))))
        else:
            samples[w].append(observed)
    k = cfg.capacity_prior_days
    out: dict[int, float] = {}
    for w in range(7):
        s = float(stated.get(w, 0))
        used = list(samples[w])
        est = (k * s + sum(used)) / (k + len(used))
        for v in sorted(censored[w], reverse=True):
            if v > est:  # a censored day can only raise the estimate, never lower it
                used.append(v)
                est = (k * s + sum(used)) / (k + len(used))
        out[w] = est
    return out


# --------------------------------------------------------------------------- #
# Session sizing (shared by the simulation baselines)
# --------------------------------------------------------------------------- #


def choose_piece(remaining: int, left: int, short_day: bool, cfg: PlannerConfig = DEFAULT_CONFIG) -> int:
    """Size of the next session for a topic, or 0 if none is legal.

    Rule 7.  The final piece of a topic may be any size.  Non-final pieces are 25-50, or on a
    short day (< 25 planned minutes) one session of at least 10.  Avoids stranding a 1-24 minute
    pocket and avoids a final piece < 10.
    """
    if remaining <= 0 or left <= 0:
        return 0
    if remaining <= min(left, cfg.session_max):
        return remaining
    if short_day:
        return left if left >= cfg.short_session_min else 0
    p = min(cfg.session_max, left)
    if p < cfg.session_min:
        return 0
    fallback = p
    if 0 < remaining - p < cfg.short_session_min and remaining - cfg.short_session_min >= cfg.session_min:
        p = remaining - cfg.short_session_min
    rest = left - p
    if 0 < rest < cfg.session_min:
        p = left - cfg.session_min
        if p < cfg.session_min:
            p = fallback
    return p


# --------------------------------------------------------------------------- #
# Internal scheduling machinery
# --------------------------------------------------------------------------- #

NO_DEADLINES = -(10**6)  # signed worst lateness of a plan with no deadline-bearing work


@dataclass(frozen=True)
class _Info:
    id: str
    subject: str
    own: date | None
    eff: date | None
    eff_from: str | None
    depth: int
    order: int
    prereqs: tuple[str, ...]
    dependents: tuple[str, ...]
    remaining: int


@dataclass(frozen=True)
class _Cover:
    """What a topic's fixed tasks do for its remaining work in one projection."""

    gen: int  # minutes still to generate
    done: date | None  # date of the last fixed task that counts (it covers the work, or the last one there is)
    late: int  # counted fixed minutes dated after the effective deadline


@dataclass(frozen=True)
class _Day:
    day: date
    avail: int  # capacity left after fixed tasks
    fixed_min: int
    in_horizon: bool


@dataclass
class _State:
    rem: dict[str, int]  # generated minutes still to place
    open: int  # topics with generated minutes still to place
    late_min: dict[str, int] = field(default_factory=dict)  # generated minutes placed after the effective deadline
    comp: dict[str, date] = field(default_factory=dict)  # day of a topic's latest generated piece
    done: dict[str, date] = field(default_factory=dict)  # day a topic is complete, prerequisite chain included
    fin: dict[str, int] = field(default_factory=dict)  # cumulative generated minutes at a topic's last piece
    pieces: list[tuple[_Day, str, int, bool]] = field(default_factory=list)
    cum: int = 0
    idle: int = 0


def _cover(need: int, tasks: Sequence[tuple[date, int]], eff: date | None) -> _Cover:
    """Add fixed tasks (already in date order) until they cover ``need``; later ones are extra."""
    covered = late = 0
    last: date | None = None
    for day, minutes in tasks:
        take = min(minutes, need - covered)
        if take <= 0:
            break
        covered += take
        last = day
        if eff is not None and day > eff:
            late += take
    return _Cover(need - covered, last, late)


class _Ctx:
    """One projection: a day-by-day earliest-deadline-first run over a fixed set of days."""

    def __init__(
        self, cfg: PlannerConfig, info: dict[str, _Info], days: list[_Day], cover: dict[str, _Cover], topo: list[str]
    ):
        self.cfg = cfg
        self.info = info
        self.days = days
        self.cover = cover
        self.topo = topo
        self.order = sorted(info, key=lambda t: (info[t].own or date.max, info[t].depth, info[t].order, t))

    def initial_state(self) -> _State:
        st = _State({t: c.gen for t, c in self.cover.items()}, sum(1 for c in self.cover.values() if c.gen > 0))
        st.late_min = dict.fromkeys(self.info, 0)
        self.settle(st)
        return st

    def settle(self, st: _State) -> None:
        """Date every topic that is now complete: its generated work placed, its counted fixed
        tasks dated and every prerequisite complete (so a fixed topic never beats its chain)."""
        for t in self.topo:
            if t in st.done or st.rem[t] > 0:
                continue
            i = self.info[t]
            if i.remaining == 0:
                st.done[t] = date.min
            elif all(p in st.done for p in i.prereqs):
                dates = [st.comp.get(t), self.cover[t].done, *(st.done[p] for p in i.prereqs)]
                st.done[t] = max((x for x in dates if x is not None), default=date.min)

    def ready(self, st: _State, t: str, day: date) -> bool:
        return all(p in st.done and st.done[p] <= day for p in self.info[t].prereqs)

    def completion(self, st: _State, t: str) -> date | None:
        return st.done.get(t) if self.info[t].remaining > 0 else None

    def metric(self, st: _State) -> tuple[int, int, int]:
        """(missed deadlines, SIGNED worst lateness in days, minutes finishing late).

        Negative worst lateness means days to spare.  Late minutes are generated minutes placed
        late or not placed, plus counted fixed minutes dated after the deadline, each once.
        """
        late = minutes = 0
        worst = NO_DEADLINES
        end = self.days[-1].day
        for t, i in self.info.items():
            if i.eff is None or i.remaining == 0:
                continue
            short = st.late_min[t] + self.cover[t].late
            c = st.done.get(t)
            if c is None:
                late += 1
                worst = max(worst, (end - i.eff).days + 1)
                minutes += st.rem[t] + short
            else:
                worst = max(worst, (c - i.eff).days)
                if c > i.eff:
                    late += 1
                    minutes += short
        return (late, worst, minutes)

    def late_topics(self, st: _State) -> tuple[str, ...]:
        out = []
        for t, i in self.info.items():
            if i.eff is None or i.remaining == 0:
                continue
            c = st.done.get(t)
            if c is None or c > i.eff:
                out.append(t)
        return tuple(sorted(out))

    def pick(self, st: _State, day: date, left: int, short: bool) -> tuple[str, int] | None:
        for t in self.order:
            if st.rem[t] > 0 and self.ready(st, t, day):
                p = choose_piece(st.rem[t], left, short, self.cfg)
                if p > 0:
                    return t, p
        return None

    def place(self, st: _State, day: _Day, t: str, p: int, collect: bool) -> None:
        eff = self.info[t].eff
        st.rem[t] -= p
        st.cum += p
        st.comp[t] = day.day
        if eff is not None and day.day > eff:
            st.late_min[t] += p
        final = st.rem[t] == 0
        if final:
            st.fin[t] = st.cum
            st.open -= 1
            self.settle(st)
        if collect:
            st.pieces.append((day, t, p, final))

    def run(self, collect: bool) -> _State:
        cfg = self.cfg
        st = self.initial_state()
        for day in self.days:
            if st.open == 0:
                break
            left = day.avail
            short = left < cfg.session_min
            while left > 0 and st.open > 0:
                choice = self.pick(st, day.day, left, short)
                if choice is None and left >= cfg.short_session_min:
                    choice = self.pick(st, day.day, left, True)  # fill a pocket with a shorter session
                if choice is None:
                    break
                self.place(st, day, choice[0], choice[1], collect)
                left -= choice[1]
            if collect and day.in_horizon and st.open > 0:
                st.idle += left
        return st


# --------------------------------------------------------------------------- #
# Planning
# --------------------------------------------------------------------------- #


def _graph(active: Mapping[str, Topic], remaining: Mapping[str, int]) -> tuple[dict[str, _Info], list[str]]:
    """Prerequisite depth and effective deadlines (earliest of own and all dependents')."""
    prereqs = {t: tuple(p for p in topic.prerequisites if p in active) for t, topic in active.items()}
    topo = _topological(prereqs, {t: topic.template_order for t, topic in active.items()})
    depth: dict[str, int] = {}
    for t in topo:
        depth[t] = 1 + max((depth[p] for p in prereqs[t]), default=-1)
    dependents: dict[str, list[str]] = {t: [] for t in active}
    for t, ps in prereqs.items():
        for p in ps:
            dependents[p].append(t)
    eff: dict[str, date | None] = {}
    eff_from: dict[str, str | None] = {}
    for t in reversed(topo):
        best, src = active[t].deadline, (t if active[t].deadline else None)
        for s in dependents[t]:
            e = eff[s]
            if e is not None and (best is None or e < best):
                best, src = e, eff_from[s]
        eff[t], eff_from[t] = best, src
    info = {
        t: _Info(
            id=t,
            subject=topic.subject,
            own=topic.deadline,
            eff=eff[t],
            eff_from=eff_from[t],
            depth=depth[t],
            order=topic.template_order,
            prereqs=prereqs[t],
            dependents=tuple(sorted(dependents[t], key=lambda s: (active[s].template_order, s))),
            remaining=remaining[t],
        )
        for t, topic in active.items()
    }
    return info, topo


def _build(
    cfg: PlannerConfig,
    today: date,
    n: int,
    cap: Mapping[int, float],
    fraction: float,
    fixed_by_day: Mapping[date, list[tuple[str | None, int]]],
    info: Mapping[str, _Info],
    truncate: bool,
) -> tuple[list[_Day], dict[str, _Cover]]:
    """Days and fixed-task cover for one projection.

    ``truncate`` (status runs only): a day's fixed minutes count up to that day's capacity.  The
    scheduled plan never truncates: the student's tasks are never moved, dropped or duplicated.
    """
    days: list[_Day] = []
    counted: dict[str, list[tuple[date, int]]] = {}
    for i in range(n):
        day = today + timedelta(days=i)
        usable = math.floor(cap[day.weekday()] * fraction + 1e-9)
        tasks = fixed_by_day.get(day, [])
        room = usable
        for tid, minutes in tasks:
            take = min(minutes, room) if truncate else minutes
            room -= take
            if tid is not None and tid in info and take > 0:
                counted.setdefault(tid, []).append((day, take))
        fixed_min = sum(m for _, m in tasks)
        days.append(_Day(day, max(0, usable - fixed_min), fixed_min, i < cfg.horizon_days))
    return days, {t: _cover(i.remaining, counted.get(t, []), i.eff) for t, i in info.items()}


def plan_placement(
    inp: PlannerInput, config: PlannerConfig | None = None, *, _fix_today: bool = False
) -> PlacementPlan:
    """Plan the horizon with earliest-deadline-first (the only scheduling method).

    Existing non-student pending tasks are re-planned from scratch; ``tasks_moved`` counts those
    whose (topic, day, minutes) was not reproduced.  ``_fix_today`` is used by :func:`replan_missed`.
    """
    cfg = config or DEFAULT_CONFIG
    validate(inp)
    today = inp.today
    topics = {t.id: t for t in inp.topics}
    active = {t.id: t for t in inp.topics if t.in_syllabus}
    excluded = tuple(sorted(t for t in topics if t not in active))
    blocked = tuple(
        sorted((t.id, p) for t in active.values() for p in t.prerequisites if p in topics and p not in active)
    )

    pace = estimate_pace(inp.topics, cfg)
    learned = estimate_capacity(inp.stated_minutes, inp.history, inp.topics, pace, cfg)  # status/warnings only
    stated = {w: float(inp.stated_minutes.get(w, 0)) for w in range(7)}

    # --- fixed vs free existing tasks -------------------------------------
    fixed: list[ExistingTask] = []
    free: list[ExistingTask] = []
    for task in inp.existing_tasks:
        keep = task.student_created or task.topic_id is None or (_fix_today and task.planned_for == today)
        (fixed if keep else free).append(task)
    fixed.sort(key=lambda x: (x.planned_for, x.id))
    fixed_by_day: dict[date, list[tuple[str | None, int]]] = {}
    for task in fixed:
        if task.planned_for >= today:  # an earlier task cannot deliver work any more; it is only kept
            fixed_by_day.setdefault(task.planned_for, []).append((task.topic_id, task.minutes))

    remaining = {t: remaining_minutes(topic, pace, cfg) for t, topic in active.items()}
    info, topo = _graph(active, remaining)

    # --- projection window -------------------------------------------------
    n = max(cfg.max_projection_days, cfg.horizon_days)
    last_deadline = max((i.eff for i in info.values() if i.eff and i.remaining > 0), default=None)
    if last_deadline is not None:
        n = max(n, (last_deadline - today).days + 8)
    if fixed_by_day:
        n = max(n, (max(fixed_by_day) - today).days + 1)

    # --- the scheduled plan: stated minutes, every fixed minute kept -------
    days, cover = _build(cfg, today, n, stated, 1.0, fixed_by_day, info, truncate=False)
    ctx = _Ctx(cfg, info, days, cover, topo)
    st = ctx.run(collect=True)
    metric_sched = ctx.metric(st)

    # --- moved tasks: existing free tasks whose (topic, day, minutes) is not reproduced ----
    reproduced: Counter[tuple[str | None, date, int]] = Counter(
        (t, day.day, size) for day, t, size, _ in st.pieces if day.in_horizon
    )
    moved = 0
    dropped: list[str] = []
    for task in sorted(free, key=lambda x: x.id):
        sig = (task.topic_id, task.planned_for, task.minutes)
        if reproduced[sig] > 0:
            reproduced[sig] -= 1
            continue
        moved += 1
        if task.topic_id not in info or cover[task.topic_id].gen == 0:
            dropped.append(task.id)

    # --- status: the buffer fraction never caps scheduled minutes ------------
    def status_run(fraction: float) -> tuple[_Ctx, _State, tuple[int, int, int]]:
        sdays, scover = _build(cfg, today, n, learned, fraction, fixed_by_day, info, truncate=True)
        sctx = _Ctx(cfg, info, sdays, scover, topo)
        sst = sctx.run(collect=False)
        return sctx, sst, sctx.metric(sst)

    ctx_plan, st_plan, metric_plan = status_run(cfg.status_fraction)
    ctx_full, st_full, metric_full = status_run(cfg.full_fraction)
    if metric_plan[0] == 0:
        status = "on_track"
    elif metric_full[0] == 0:
        status = "at_risk"
    else:
        status = "infeasible"
    short_plan, short_full = metric_plan[2], metric_full[2]
    if status == "on_track":
        affected: tuple[str, ...] = ()
    elif status == "infeasible":
        affected = ctx_full.late_topics(st_full)
    else:
        affected = ctx_plan.late_topics(st_plan)
    minutes_short = 0 if status == "on_track" else (short_full if status == "infeasible" else short_plan)

    # --- slack in minutes --------------------------------------------------
    cum_cap: list[int] = []
    run_total = 0
    for d in days:
        run_total += d.avail
        cum_cap.append(run_total)

    def cap_through(dl: date) -> int:
        k = (dl - today).days
        return 0 if k < 0 else cum_cap[min(k, len(cum_cap) - 1)]

    latest: dict[str, float] = {}
    for t in reversed(topo):
        own = info[t].own
        lf = float(cap_through(own)) if own is not None else math.inf
        for s in info[t].dependents:
            lf = min(lf, latest[s] - cover[s].gen)
        latest[t] = lf
    slack: dict[str, int | None] = {
        t: None if math.isinf(latest[t]) else int(latest[t] - st.fin.get(t, 0)) for t in info
    }

    # --- tasks ---------------------------------------------------------------
    def reason_for(t: str, piece: int | None, final: bool | None) -> dict[str, Any]:
        i = info[t]
        return {
            "kind": "planned",
            "effective_deadline": i.eff.isoformat() if i.eff else None,
            "deadline_from": i.eff_from,
            "slack_minutes": slack[t],
            "unlocks": [s for s in i.dependents if info[s].remaining > 0],
            "piece_minutes": piece,
            "final_piece": final,
        }

    out: list[PlannedTask] = []
    per_topic_planned: Counter[str] = Counter()
    for day, t, size, final in st.pieces:
        if day.in_horizon:
            per_topic_planned[t] += size
            out.append(PlannedTask(day.day, t, info[t].subject, size, False, False, None, reason_for(t, size, final)))
    for task in fixed:
        tid = task.topic_id
        if tid is not None and tid in info:
            r = reason_for(tid, task.minutes, None)
            r["kind"] = "fixed"
        else:
            r = {
                "kind": "fixed",
                "effective_deadline": None,
                "deadline_from": None,
                "slack_minutes": None,
                "unlocks": [],
                "piece_minutes": task.minutes,
                "final_piece": None,
            }
        subject = topics[tid].subject if tid else None
        out.append(PlannedTask(task.planned_for, tid, subject, task.minutes, True, task.student_created, task.id, r))
    out.sort(key=lambda x: (x.day, 0 if x.reason["kind"] != "planned" else 1))  # stable: keeps placement order

    # --- report ---------------------------------------------------------------
    horizon = days[: cfg.horizon_days]
    days_below = tuple((d.day, d.avail) for d in horizon if d.avail < cfg.short_session_min)
    overloaded = tuple(d.day for d in horizon if d.fixed_min > math.floor(stated[d.day.weekday()] + 1e-9))

    summaries: dict[str, TopicSummary] = {}
    for t, i in info.items():
        comp = ctx.completion(st, t)
        late_days = 0
        if i.own and comp and comp > i.own:
            late_days = (comp - i.own).days
        elif i.own and comp is None and i.remaining > 0:
            late_days = max(1, (days[-1].day - i.own).days + 1)
        summaries[t] = TopicSummary(t, i.remaining, per_topic_planned[t], i.eff, comp, late_days, slack[t])

    warnings: list[dict[str, Any]] = []
    scheduled_by_day: Counter[date] = Counter()
    for x in out:
        if x.day < today + timedelta(days=cfg.horizon_days):
            scheduled_by_day[x.day] += x.minutes
    for d in horizon:
        usual = math.floor(learned[d.day.weekday()] * cfg.full_fraction + 1e-9)
        if scheduled_by_day[d.day] > usual:
            warnings.append(
                {
                    "code": "above_usual_pace",
                    "day": d.day.isoformat(),
                    "planned_minutes": scheduled_by_day[d.day],
                    "usual_minutes": usual,
                }
            )
    warnings.extend(_date_warnings(info))

    return PlacementPlan(
        tasks=tuple(out),
        status=status,
        minutes_short=minutes_short,
        minutes_short_at_plan=short_plan,
        minutes_short_at_full=short_full,
        affected_topics=affected,
        unscheduled_minutes={t: r for t, r in sorted(st.rem.items()) if r > 0},
        days_below_min=days_below,
        overloaded_fixed_days=overloaded,
        idle_minutes=st.idle,
        excluded_topics=excluded,
        blocked_by_excluded=blocked,
        pace=pace,
        capacity=learned,
        scheduled_capacity=stated,
        warnings=tuple(warnings),
        summaries=summaries,
        tasks_moved=moved,
        dropped_task_ids=tuple(dropped),
        missed_deadlines=metric_sched[0],
        worst_lateness_days=None if metric_sched[1] == NO_DEADLINES else metric_sched[1],
    )


def _date_warnings(info: Mapping[str, _Info]) -> list[dict[str, Any]]:
    """Date-consistency warnings: they never change the scheduling order."""

    def all_dependents(t: str) -> set[str]:
        found: set[str] = set()
        todo = list(info[t].dependents)
        while todo:
            u = todo.pop()
            if u not in found:
                found.add(u)
                todo.extend(info[u].dependents)
        return found

    out: list[dict[str, Any]] = []
    for t in sorted(info, key=lambda x: (info[x].order, x)):
        if info[t].remaining <= 0:
            continue
        timed: list[tuple[date, str]] = []
        for u in all_dependents(t):
            dl = info[u].own
            if dl is not None and info[u].remaining > 0:
                timed.append((dl, u))
        if not timed:
            continue
        mine = info[t].own
        first_deadline, first = min(timed)
        if mine is None:
            code = "prerequisite_missing_deadline"
        elif mine > first_deadline:
            code = "prerequisite_deadline_too_late"
        else:
            continue
        out.append(
            {
                "code": code,
                "prerequisite": t,
                "dependent": first,
                "prerequisite_deadline": mine.isoformat() if mine else None,
                "dependent_deadline": first_deadline.isoformat(),
            }
        )
    return out


def replan_missed(inp: PlannerInput, config: PlannerConfig | None = None) -> PlacementPlan:
    """Rule 10: today's pending tasks stay fixed; everything else is re-planned."""
    return plan_placement(inp, config, _fix_today=True)


def _topological(prereqs: Mapping[str, tuple[str, ...]], order: Mapping[str, int]) -> list[str]:
    indeg = {t: len(ps) for t, ps in prereqs.items()}
    dependents: dict[str, list[str]] = {t: [] for t in prereqs}
    for t, ps in prereqs.items():
        for p in ps:
            dependents[p].append(t)
    key: Callable[[str], tuple[int, str]] = lambda t: (order.get(t, 0), t)  # noqa: E731
    ready = sorted((t for t, d in indeg.items() if d == 0), key=key)
    out: list[str] = []
    while ready:
        t = ready.pop(0)
        out.append(t)
        for s in dependents[t]:
            indeg[s] -= 1
            if indeg[s] == 0:
                ready.append(s)
        ready.sort(key=key)
    return out
