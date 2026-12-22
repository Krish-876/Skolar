"""Placement planner -- deterministic study-plan scheduling for Nova.

Pure Python: no database, network, LLM or clock.  ``today`` is always passed
in.  Every tunable number lives in :class:`PlannerConfig`.

OWNERSHIP
---------
This module is the only place that decides scheduling.  It deliberately does
not call or copy ``tasks_service.reschedule_missed_tasks``.

PERSISTENCE (not implemented here)
----------------------------------
A later change will persist a :class:`PlacementPlan` through
``tasks_service.replan_weekly_tasks``.  Two properties of that function matter:

(a) It marks every *omitted* pending task of the week as ``dropped``.
    Student-created tasks are fixed here and are returned in
    ``PlacementPlan.tasks`` (``fixed=True``), but the caller must make sure
    they are included in -- or protected from -- the payload, otherwise the
    persistence layer would drop them.
(b) It handles one ``week_start`` at a time, so a 7-day plan that crosses a
    week boundary has to be split by ``week_start`` and sent in two calls.

RULES (numbers refer to the specification)
------------------------------------------
1. ``validate``: cycles, unknown ids, ``counter_done > counter_total`` raise
   :class:`PlannerValidationError`.  Topics outside the syllabus are excluded;
   topics whose prerequisite is excluded are reported in
   ``blocked_by_excluded`` and the excluded prerequisite is treated as
   satisfied (it cannot be studied, so it must not block).
2. Remaining minutes: see :func:`remaining_minutes`.
3. Pace: see :func:`estimate_pace`.
4. Capacity per weekday.  DELIBERATE CHANGE from the original rule ("stated
   minutes shrunk towards observed, plan to 85%"): *scheduling* uses the stated
   minutes at 100% (``schedule_capacity="stated"``).  The learned estimate
   (:func:`estimate_capacity`: stated shrunk towards observed) is kept only to
   produce ``status`` (on_track at 85% of it, at_risk at 100%) and
   ``warnings`` (``above_usual_pace``).  Why: the ablation in
   ``nova/evals/simulate_planner.py`` showed that capping the schedule at 85% of a
   learned estimate caused most of Nova's idle time.  Mean idle minutes per
   simulated student: 490 (learned x 0.85, original), 361 (learned x 0.85, after
   the other fixes), 152 (learned x 1.0), 19 (stated x 1.0); the baselines sit at
   ~25-40.  On-time topics did not improve with the learned cap either.  A student who has more time on a good day should not be starved of
   work because of an average; the plan stays honest through status/warnings.
   ``DayHistory.finished_all_planned`` therefore only matters for the learned
   estimate (status/warnings), no longer for what gets scheduled; it stays so the
   estimate never drops because a student finished everything they were given.
5. Effective deadline = earliest of own and all dependents' deadlines.  The
   day loop is "earliest effective calendar date first", ties by prerequisite
   depth then template order; topics without a deadline come last.
6. Slack is computed in cumulative study minutes (never date arithmetic):
   deadline day -> cumulative net capacity from today to the end of that day,
   then latest-finish is propagated backwards through prerequisites in
   minutes.  ``slack = latest_finish - cumulative generated minutes at the
   moment the topic's last piece is placed``.
7. Sessions 25-50 minutes.  A day with < 25 planned minutes gets one shorter
   session (minimum 10).  The final piece of a topic may be shorter.  Days
   below 10 usable minutes are reported in ``days_below_min``.
8. Subject variety (60% of a day) is a soft preference applied only inside the
   horizon: a deviation from deadline order is accepted only if projecting the
   rest of the plan without the limit shows no worse lateness.  Time is never
   left idle because of it.
9. Student-created tasks (and pending tasks with no topic) are fixed.  Their
   minutes are subtracted from capacity; if linked to a topic they count
   towards that topic's remaining work.  Fixed tasks dated before ``today``
   cannot deliver work any more: they are kept (never dropped) but neither
   consume capacity nor count towards remaining work.
10. Status covers the full remaining work (projected past the horizon):
    on_track = all deadlines met at 85% capacity; at_risk = met at 100% but
    not at 85%; infeasible = missed even at 100%.
11. :func:`replan_missed` keeps *today's* pending tasks fixed and re-plans the
    rest with identical rules, reporting ``tasks_moved``.
12. Every task carries a machine-readable ``reason`` dict.

Known approximation: the 100% status run ignores the subject limit, and
leftover pockets (< 25 minutes after a final piece when nothing else can end
inside the pocket) are reported as ``idle_minutes`` rather than filled with an
illegal session.
"""

from __future__ import annotations

import math
from collections import Counter
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field, replace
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
    schedule_capacity: str = "stated"  # "stated" (default) or "learned" (the original rule 4, ablation)
    schedule_fraction: float = 1.0  # share of the scheduling capacity that may be scheduled
    status_fraction: float = 0.85  # on_track needs deadlines met at this share; NEVER caps scheduling
    full_fraction: float = 1.0  # at_risk vs infeasible is decided at this share
    learn_capacity: bool = True  # False: capacity = stated minutes (ablation)
    learn_pace: bool = True  # False: pace fixed at 1.0 (ablation)
    pocket_sessions: bool = True  # fill a 10-24 minute pocket with a shorter session instead of idling
    stable_replan: bool = True  # build the "repaired existing plan" candidate
    use_moore_hodgson: bool = True  # build the Moore-Hodgson candidate
    stability_tolerance_days: int = 1  # repaired plan wins if within this many days of the best
    finished_all_censors: bool = True  # a day with every planned task finished only ever raises capacity
    subject_cap: float | None = 0.6  # None disables the soft subject limit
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
    scheduled_capacity: dict[int, float]  # weekday -> minutes the scheduler may use
    warnings: tuple[dict[str, Any], ...]  # machine-readable, e.g. code=above_usual_pace
    summaries: dict[str, TopicSummary]
    tasks_moved: int
    dropped_task_ids: tuple[str, ...]
    locked_count: int = 0  # existing Nova tasks kept in place by the repaired candidate
    missed_deadlines: int = 0  # topics finishing after their effective deadline in the scheduled plan
    worst_lateness_days: int | None = None  # signed: negative = days to spare; None = no deadlines
    chosen_candidate: str = "edf"  # edf | moore_hodgson | repaired
    candidates: tuple[dict[str, Any], ...] = ()  # (name, missed, worst_lateness_days, changes) of each candidate

    def generated(self) -> list[PlannedTask]:
        return [t for t in self.tasks if not t.fixed]


# --------------------------------------------------------------------------- #
# Validation
# --------------------------------------------------------------------------- #


def _find_cycle_members(prereqs: Mapping[str, tuple[str, ...]]) -> list[str]:
    indeg = {t: 0 for t in prereqs}
    dependents: dict[str, list[str]] = {t: [] for t in prereqs}
    for t, ps in prereqs.items():
        for p in ps:
            if p in prereqs:
                indeg[t] += 1
                dependents[p].append(t)
    queue = sorted(t for t, d in indeg.items() if d == 0)
    seen = 0
    while queue:
        t = queue.pop()
        seen += 1
        for s in dependents[t]:
            indeg[s] -= 1
            if indeg[s] == 0:
                queue.append(s)
    if seen == len(prereqs):
        return []
    return sorted(t for t, d in indeg.items() if d > 0)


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
        cyc = _find_cycle_members({t.id: tuple(t.prerequisites) for t in inp.topics})
        if cyc:
            problems.append("prerequisite cycle involving " + ", ".join(cyc))
    if problems:
        raise PlannerValidationError(problems)


# --------------------------------------------------------------------------- #
# Pace, remaining work, capacity
# --------------------------------------------------------------------------- #


def estimate_pace(topics: Sequence[Topic], cfg: PlannerConfig = DEFAULT_CONFIG) -> float:
    """Rule 3: focused / estimated minutes of *timed* completed work.

    Completed work is the whole estimate of a done topic or the done fraction of
    a counter topic.  A topic only qualifies when its timed minutes cover at
    least ``timed_coverage_min`` of that completed estimate, so untimed work is
    never read as fast work.  The ratio is shrunk towards 1.0 by a prior of
    ``pace_prior_minutes`` estimated minutes, then clamped.
    """
    if not cfg.learn_pace:
        return 1.0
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
    pace = (cfg.pace_prior_minutes + sum_focus) / (cfg.pace_prior_minutes + sum_est)
    return min(cfg.pace_max, max(cfg.pace_min, pace))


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

    Observed = max(focused, counter progress converted to minutes).  Days with
    nothing planned are ignored.  If everything planned was finished the day
    is censored (the student may have had more time): with
    ``finished_all_censors`` it counts as evidence of capacity >= planned and can
    only raise the estimate; ``DayHistory.finished_all_planned`` marks days where
    every task was completed even though fewer minutes were timed.
    """
    if not cfg.learn_capacity:
        return {w: float(stated.get(w, 0)) for w in range(7)}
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
        s = float(stated.get(w, 0))
        finished = observed >= h.planned_minutes or (cfg.finished_all_censors and h.finished_all_planned)
        if not finished:
            samples[w].append(observed)
        elif cfg.finished_all_censors:
            # Finished everything planned: capacity >= planned (never <= planned).
            censored[w].append(max(observed, h.planned_minutes, s))
        else:
            samples[w].append(max(observed, s))
    k = cfg.capacity_prior_days
    out: dict[int, float] = {}
    for w in range(7):
        s = float(stated.get(w, 0))
        without = (k * s + sum(samples[w])) / (k + len(samples[w]))
        used = list(samples[w])
        est = without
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

    Rule 7.  The final piece of a topic may be any size.  Non-final pieces are
    25-50, or on a short day (< 25 planned minutes) one session of at least 10.
    Avoids stranding a 1-24 minute pocket and avoids a final piece < 10.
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


@dataclass
class _Info:
    id: str
    subject: str
    gen: int  # generated minutes still to place at the start
    own: date | None
    eff: date | None
    eff_from: str | None
    depth: int
    order: int
    prereqs: tuple[str, ...]
    dependents: list[str] = field(default_factory=list)
    fixed_last: date | None = None
    fixed_cover: int = 0
    remaining: int = 0


@dataclass
class _Day:
    idx: int
    day: date
    avail: int  # net planned capacity after fixed tasks
    fixed_min: int
    fixed_subj: dict[str, int]
    in_horizon: bool


class _State:
    __slots__ = (
        "i",
        "left",
        "subj",
        "total",
        "short",
        "rem",
        "comp",
        "late_min",
        "cum",
        "fin",
        "pieces",
        "open",
        "idle",
    )

    def __init__(self) -> None:
        self.i = 0
        self.left: int | None = None
        self.subj: dict[str, int] = {}
        self.total = 0
        self.short = False
        self.rem: dict[str, int] = {}
        self.comp: dict[str, date] = {}
        self.late_min: dict[str, int] = {}
        self.cum = 0
        self.fin: dict[str, int] = {}
        self.pieces: list[tuple[int, str, int, bool]] = []
        self.open = 0
        self.idle = 0

    def copy(self, pieces: bool = False) -> _State:
        s = _State()
        s.i, s.left, s.total, s.short, s.cum, s.open, s.idle = (
            self.i,
            self.left,
            self.total,
            self.short,
            self.cum,
            self.open,
            self.idle,
        )
        s.subj = dict(self.subj)
        s.rem = dict(self.rem)
        s.comp = dict(self.comp)
        s.late_min = dict(self.late_min)
        s.fin = dict(self.fin)
        if pieces:
            s.pieces = list(self.pieces)
        return s


NO_DEADLINES = -(10**6)  # signed worst lateness of a plan with no deadline-bearing work


def edf_order(info: Mapping[str, _Info]) -> list[str]:
    """Earliest effective deadline, then prerequisite depth, then template order."""
    return sorted(info, key=lambda t: (info[t].eff or date.max, info[t].depth, info[t].order, t))


def mh_order(info: Mapping[str, _Info], days: Sequence[_Day]) -> list[str]:
    """Moore-Hodgson (fewest late topics) in capacity-minute space, adapted for prerequisites.

    Topics are taken in EDF order; whenever the running work exceeds the cumulative
    capacity at some topic's effective deadline, the topic with the largest total work
    (itself plus its selected dependents) in the violating prefix is moved to the late
    set together with all its selected dependents.  Topics behind a late prerequisite
    are late too.  Result: on-time set in EDF order, then the late set in EDF order.
    """
    base = edf_order(info)
    cum: list[int] = []
    total = 0
    for d in days:
        total += d.avail
        cum.append(total)
    start = days[0].day

    def cap_at(dl: date | None) -> float:
        if dl is None:
            return math.inf
        k = (dl - start).days
        return 0.0 if k < 0 else float(cum[min(k, len(cum) - 1)])

    gen = {t: info[t].gen for t in info}
    jobs = [t for t in base if gen[t] > 0]
    selected: list[str] = []
    late: list[str] = []

    def descendants(root: str) -> set[str]:
        out = {root}
        grew = True
        while grew:
            grew = False
            for u in selected:
                if u not in out and any(p in out for p in info[u].prereqs):
                    out.add(u)
                    grew = True
        return out

    for t in jobs:
        if any(p in late for p in info[t].prereqs):
            late.append(t)
            continue
        selected.append(t)
        while True:
            running, violator = 0, None
            for u in selected:
                running += gen[u]
                if running > cap_at(info[u].eff):
                    violator = u
                    break
            if violator is None:
                break
            pool = selected[: selected.index(violator) + 1]
            victim = max(pool, key=lambda u: (sum(gen[x] for x in descendants(u)), u))
            gone = descendants(victim)
            selected = [u for u in selected if u not in gone]
            late.extend(sorted(gone, key=base.index))
    late_sorted = sorted(late, key=base.index)
    rest = [t for t in base if gen[t] <= 0]
    return selected + late_sorted + rest


class _Ctx:
    def __init__(self, cfg: PlannerConfig, info: dict[str, _Info], days: list[_Day], order: list[str] | None = None):
        self.cfg = cfg
        self.info = info
        self.days = days
        self.order = order or edf_order(info)

    def initial_state(self) -> _State:
        st = _State()
        for t, i in self.info.items():
            st.rem[t] = i.gen
            st.late_min[t] = 0
            if i.gen > 0:
                st.open += 1
        return st

    def ready(self, st: _State, t: str, d: date) -> bool:
        for p in self.info[t].prereqs:
            if st.rem[p] > 0:
                return False
            fl = self.info[p].fixed_last
            if fl is not None and fl > d:
                return False
        return True

    def completion(self, st: _State, t: str) -> date | None:
        c = st.comp.get(t)
        fl = self.info[t].fixed_last
        if c is None:
            return fl
        return max(c, fl) if fl else c

    def metric(self, st: _State) -> tuple[int, int, int]:
        """(missed deadlines, SIGNED worst lateness in days, minutes finishing late).

        Negative worst lateness means days to spare, so a plan with 5 spare days scores
        lower (better) than one that finishes exactly on the deadline.
        """
        late = minutes = 0
        worst = NO_DEADLINES
        end = self.days[-1].day
        for t, i in self.info.items():
            if i.eff is None:
                continue
            if st.rem[t] > 0:
                late += 1
                worst = max(worst, (end - i.eff).days + 1)
                minutes += st.rem[t] + st.late_min[t]
                continue
            c = self.completion(st, t)
            if c is None:
                continue
            worst = max(worst, (c - i.eff).days)
            if c > i.eff:
                late += 1
                minutes += st.late_min[t]
        return (late, worst, minutes)

    def cap_metric(self, st: _State) -> tuple[int, int, int]:
        """Criterion for the soft subject limit: deadlines must not get *later than on time*."""
        late, worst, minutes = self.metric(st)
        return (late, max(0, worst), minutes)

    def place(self, st: _State, day: _Day, t: str, p: int, collect: bool) -> None:
        i = self.info[t]
        st.rem[t] -= p
        st.left = (st.left or 0) - p
        st.cum += p
        st.subj[i.subject] = st.subj.get(i.subject, 0) + p
        st.comp[t] = day.day
        if i.eff is not None and day.day > i.eff:
            st.late_min[t] += p
        done = st.rem[t] == 0
        if done:
            st.fin[t] = st.cum
            st.open -= 1
        if collect:
            st.pieces.append((day.idx, t, p, done))

    def run(self, st: _State, use_cap: bool, collect: bool) -> None:
        cfg = self.cfg
        while st.i < len(self.days) and st.open > 0:
            day = self.days[st.i]
            if st.left is None:
                st.left = day.avail
                st.subj = dict(day.fixed_subj)
                st.total = day.avail + day.fixed_min
                st.short = day.avail < cfg.session_min
            while st.left > 0 and st.open > 0:
                cands: list[tuple[str, int]] = []
                for t in self.order:
                    if st.rem[t] > 0 and self.ready(st, t, day.day):
                        p = choose_piece(st.rem[t], st.left, st.short, cfg)
                        if p > 0:
                            cands.append((t, p))
                if not cands and cfg.pocket_sessions and st.left >= cfg.short_session_min:
                    for t in self.order:
                        if st.rem[t] > 0 and self.ready(st, t, day.day):
                            p = choose_piece(st.rem[t], st.left, True, cfg)
                            if p > 0:
                                cands.append((t, p))
                if not cands:
                    break
                t, p = cands[0]
                if use_cap and cfg.subject_cap is not None and day.in_horizon:
                    t, p = self._apply_cap(st, day, cands)
                self.place(st, day, t, p, collect)
            if collect and day.in_horizon and st.open > 0 and st.left:
                st.idle += st.left
            st.i += 1
            st.left = None

    def _room(self, st: _State, subject: str) -> float:
        assert self.cfg.subject_cap is not None
        return self.cfg.subject_cap * st.total - st.subj.get(subject, 0)

    def _apply_cap(self, st: _State, day: _Day, cands: list[tuple[str, int]]) -> tuple[str, int]:
        cfg = self.cfg
        t, p = cands[0]
        room = self._room(st, self.info[t].subject)
        if p <= room:
            return t, p
        # Partial piece of the same topic that stays within the limit.
        if p < st.rem[t] and room >= cfg.session_min:
            p2 = choose_piece(st.rem[t], int(room), False, cfg)
            if cfg.session_min <= p2 <= room:
                return t, p2
        base = st.copy()
        self.run(base, False, False)
        base_metric = self.cap_metric(base)
        for t2, p2 in cands[1:]:
            subj2 = self.info[t2].subject
            if subj2 == self.info[t].subject or p2 > self._room(st, subj2):
                continue
            trial = st.copy()
            self.place(trial, day, t2, p2, False)
            self.run(trial, False, False)
            if self.cap_metric(trial) <= base_metric:
                return t2, p2
        return t, p  # nothing safe to swap in: never idle because of variety


# --------------------------------------------------------------------------- #
# Planning
# --------------------------------------------------------------------------- #


def _build_days(
    cfg: PlannerConfig,
    today: date,
    n: int,
    cap: Mapping[int, float],
    fraction: float,
    fixed_by_day: Mapping[date, list[tuple[str | None, int]]],
    subject_of: Mapping[str, str],
) -> list[_Day]:
    days = []
    for i in range(n):
        d = today + timedelta(days=i)
        fixed = fixed_by_day.get(d, [])
        fmin = sum(m for _, m in fixed)
        fsubj: dict[str, int] = {}
        for tid, m in fixed:
            if tid is not None and tid in subject_of:
                fsubj[subject_of[tid]] = fsubj.get(subject_of[tid], 0) + m
        avail = max(0, int(math.floor(cap[d.weekday()] * fraction + 1e-9)) - fmin)
        days.append(_Day(i, d, avail, fmin, fsubj, i < cfg.horizon_days))
    return days


def plan_placement(
    inp: PlannerInput, config: PlannerConfig | None = None, *, _fix_today: bool = False
) -> PlacementPlan:
    """Plan the horizon from three candidates built with the same hours.

    * ``edf``: earliest effective deadline first.
    * ``moore_hodgson``: Moore-Hodgson adapted for prerequisites (fewest late topics).
    * ``repaired``: the existing pending plan kept as it is and repaired with the fewest
      moves (today is never moved).

    Choice: fewest missed deadlines, then lowest *signed* worst lateness (days to spare
    beat exactly-on-time), then fewest changes.  Stability: the repaired plan is preferred
    when it misses no more deadlines than the best plan and its signed worst lateness is
    within ``stability_tolerance_days`` of it.
    """
    cfg = config or DEFAULT_CONFIG
    validate(inp)
    names = ["edf"] + (["moore_hodgson"] if cfg.use_moore_hodgson else [])
    results: dict[str, tuple[tuple[int, int, int], int, frozenset[str] | None]] = {}
    for name in names:
        _, metric, moved = _plan_once(inp, cfg, _fix_today, None, name, light=True)
        results[name] = (metric, moved, None)

    def key(name: str) -> tuple[int, int, int, int]:
        metric, moved, _ = results[name]
        return (metric[0], metric[1], moved, ["edf", "moore_hodgson", "repaired"].index(name))

    if cfg.stable_replan:
        pending = [
            t
            for t in inp.existing_tasks
            if not (t.student_created or t.topic_id is None or (_fix_today and t.planned_for == inp.today))
            and t.planned_for >= inp.today
        ]
        if pending:
            best = min(names, key=key)
            repaired = _repair(inp, cfg, _fix_today, pending, results[best][0])
            results["repaired"] = repaired
    best = min(results, key=key)
    chosen = best
    if "repaired" in results:
        rm = results["repaired"][0]
        bm = results[best][0]
        if rm[0] <= bm[0] and rm[1] <= bm[1] + cfg.stability_tolerance_days:
            chosen = "repaired"
    lock_ids = results[chosen][2]
    order_name = chosen if chosen != "repaired" else "edf"
    plan, _, _ = _plan_once(inp, cfg, _fix_today, lock_ids, order_name, light=False)
    assert plan is not None
    summary = tuple(
        {
            "name": n,
            "missed_deadlines": results[n][0][0],
            "worst_lateness_days": None if results[n][0][1] == NO_DEADLINES else results[n][0][1],
            "changes": results[n][1],
        }
        for n in ("edf", "moore_hodgson", "repaired")
        if n in results
    )
    return replace(plan, chosen_candidate=chosen, candidates=summary)


def _repair(
    inp: PlannerInput,
    cfg: PlannerConfig,
    fix_today: bool,
    pending: Sequence[ExistingTask],
    target: tuple[int, int, int],
) -> tuple[tuple[int, int, int], int, frozenset[str]]:
    """Keep every pending task, then unlock the fewest (never today's) to match the target.

    Greedy: while the plan is worse than ``target`` (more misses, or signed worst
    lateness more than the tolerance above it), unlock the single future task whose
    release improves (missed, signed worst lateness) the most.
    """
    today = inp.today
    locks = {t.id for t in pending}
    pinned = {t.id for t in pending if t.planned_for == today}
    by_id = {t.id: t for t in pending}

    def light(ids: set[str]) -> tuple[tuple[int, int, int], int]:
        _, metric, moved = _plan_once(inp, cfg, fix_today, frozenset(ids), "edf", light=True)
        return metric, moved

    metric, moved = light(locks)

    def acceptable(m: tuple[int, int, int]) -> bool:
        return m[0] <= target[0] and m[1] <= target[1] + cfg.stability_tolerance_days

    while not acceptable(metric):
        movable = sorted((i for i in locks if i not in pinned), key=lambda i: (by_id[i].planned_for, i))
        if not movable:
            break
        scored = []
        for i in movable:
            m, mv = light(locks - {i})
            scored.append(((m[0], m[1], mv, by_id[i].planned_for.toordinal() * -1, i), i, m, mv))
        _, pick, metric, moved = min(scored, key=lambda x: x[0])
        locks.discard(pick)
    return metric, moved, frozenset(locks)


def _plan_once(
    inp: PlannerInput,
    cfg: PlannerConfig,
    fix_today: bool,
    lock_ids: frozenset[str] | None,
    order_name: str,
    light: bool = False,
) -> tuple[PlacementPlan | None, tuple[int, int, int], int]:
    """One planning pass.  ``lock_ids``: existing Nova tasks to keep exactly as they are
    (as far as they still serve remaining work).  ``order_name``: edf | moore_hodgson.
    ``light`` stops after the scheduling run and returns (None, metric, tasks moved)."""
    today = inp.today
    topics = {t.id: t for t in inp.topics}
    active = {t.id: t for t in inp.topics if t.in_syllabus}
    excluded = tuple(sorted(t for t in topics if t not in active))
    blocked = tuple(
        sorted((t.id, p) for t in active.values() for p in t.prerequisites if p in topics and p not in active)
    )

    pace = estimate_pace(inp.topics, cfg)
    cap = estimate_capacity(inp.stated_minutes, inp.history, inp.topics, pace, cfg)  # learned: status/warnings
    cap_sched = (
        cap if cfg.schedule_capacity == "learned" else {w: float(inp.stated_minutes.get(w, 0)) for w in range(7)}
    )

    # --- fixed vs free existing tasks -------------------------------------
    hard_fixed: list[ExistingTask] = []
    free_tasks: list[ExistingTask] = []
    for task in inp.existing_tasks:
        keep = task.student_created or task.topic_id is None or (fix_today and task.planned_for == today)
        (hard_fixed if keep else free_tasks).append(task)

    remaining = {t: remaining_minutes(topic, pace, cfg) for t, topic in active.items()}

    # Locked = existing Nova tasks kept as they are, as far as they still serve remaining work.
    locked: list[ExistingTask] = []
    if lock_ids:
        covered: Counter[str] = Counter()
        for task in hard_fixed:
            if task.topic_id in active and task.planned_for >= today:
                covered[task.topic_id] += task.minutes
        for task in sorted(free_tasks, key=lambda x: (x.planned_for, x.id)):
            tid = task.topic_id
            if task.id not in lock_ids or tid not in active or task.planned_for < today:
                continue
            if covered[tid] >= remaining[tid]:
                continue  # topic already covered: this task is surplus
            covered[tid] += task.minutes
            locked.append(task)
    fixed_tasks = hard_fixed + locked
    locked_ids = {t.id for t in locked}

    # --- remaining work ---------------------------------------------------
    fixed_cover: dict[str, int] = {}
    fixed_last: dict[str, date] = {}
    fixed_by_day: dict[date, list[tuple[str | None, int]]] = {}
    for task in fixed_tasks:
        if task.planned_for < today:
            continue  # cannot deliver work any more; kept in output only
        fixed_by_day.setdefault(task.planned_for, []).append((task.topic_id, task.minutes))
        if task.topic_id in active:
            fixed_cover[task.topic_id] = fixed_cover.get(task.topic_id, 0) + task.minutes
            fixed_last[task.topic_id] = max(fixed_last.get(task.topic_id, task.planned_for), task.planned_for)

    # --- graph: depth, effective deadlines --------------------------------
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
            if eff[s] is not None and (best is None or eff[s] < best):  # type: ignore[operator]
                best, src = eff[s], eff_from[s]
        eff[t], eff_from[t] = best, src

    info: dict[str, _Info] = {}
    for t, topic in active.items():
        gen = max(0, remaining[t] - fixed_cover.get(t, 0))
        info[t] = _Info(
            id=t,
            subject=topic.subject,
            gen=gen,
            own=topic.deadline,
            eff=eff[t],
            eff_from=eff_from[t],
            depth=depth[t],
            order=topic.template_order,
            prereqs=prereqs[t],
            dependents=sorted(dependents[t], key=lambda s: (active[s].template_order, s)),
            fixed_last=fixed_last.get(t),
            fixed_cover=fixed_cover.get(t, 0),
            remaining=remaining[t],
        )

    # --- projection window -------------------------------------------------
    last_deadline = max((d.eff for d in info.values() if d.eff and d.gen > 0), default=None)
    n = max(cfg.max_projection_days, cfg.horizon_days)
    if last_deadline is not None:
        n = max(n, (last_deadline - today).days + 8)
    subject_of = {t: topic.subject for t, topic in topics.items()}

    days85 = _build_days(cfg, today, n, cap_sched, cfg.schedule_fraction, fixed_by_day, subject_of)
    order = mh_order(info, days85) if order_name == "moore_hodgson" else None
    ctx = _Ctx(cfg, info, days85, order)
    st = ctx.initial_state()
    ctx.run(st, True, True)
    metric_sched = ctx.metric(st)

    # --- moved tasks: existing free tasks whose (topic, day, minutes) is not reproduced ----
    sig_new: Counter[tuple[str | None, date, int]] = Counter(
        (t, days85[di].day, size) for di, t, size, _ in st.pieces if days85[di].in_horizon
    )
    for task in locked:
        sig_new[(task.topic_id, task.planned_for, task.minutes)] += 1
    moved = 0
    dropped: list[str] = []
    for task in sorted(free_tasks, key=lambda x: x.id):
        sig = (task.topic_id, task.planned_for, task.minutes)
        if sig_new[sig] > 0:
            sig_new[sig] -= 1
            continue
        moved += 1
        if task.topic_id not in info or info[task.topic_id].gen == 0:
            dropped.append(task.id)
    if light:
        return None, metric_sched, moved

    # Status only: the buffer fraction never caps scheduled minutes.
    ctx_status = _Ctx(cfg, info, _build_days(cfg, today, n, cap, cfg.status_fraction, fixed_by_day, subject_of))
    st_status = ctx_status.initial_state()
    ctx_status.run(st_status, False, False)
    metric_plan = ctx_status.metric(st_status)

    ctx_full = _Ctx(cfg, info, _build_days(cfg, today, n, cap, cfg.full_fraction, fixed_by_day, subject_of))
    st_full = ctx_full.initial_state()
    ctx_full.run(st_full, False, False)
    metric_full = ctx_full.metric(st_full)

    if metric_plan[0] == 0:
        status = "on_track"
    elif metric_full[0] == 0:
        status = "at_risk"
    else:
        status = "infeasible"

    def late_topics(c: _Ctx, s: _State) -> tuple[str, ...]:
        out = []
        for t, i in info.items():
            if i.eff is None:
                continue
            comp = c.completion(s, t)
            if s.rem[t] > 0 or (comp is not None and comp > i.eff):
                out.append(t)
        return tuple(sorted(out))

    short_plan, short_full = metric_plan[2], metric_full[2]
    if status == "on_track":
        affected: tuple[str, ...] = ()
    elif status == "infeasible":
        affected = late_topics(ctx_full, st_full)
    else:
        affected = late_topics(ctx_status, st_status)
    minutes_short = 0 if status == "on_track" else (short_full if status == "infeasible" else short_plan)

    # --- slack in minutes --------------------------------------------------
    cum_cap: list[int] = []
    run_total = 0
    for d in days85:
        run_total += d.avail
        cum_cap.append(run_total)

    def cap_through(dl: date) -> int:
        k = (dl - today).days
        if k < 0:
            return 0
        return cum_cap[min(k, len(cum_cap) - 1)]

    latest: dict[str, float] = {}
    for t in reversed(topo):
        own = info[t].own
        lf = float(cap_through(own)) if own is not None else math.inf
        for s in info[t].dependents:
            lf = min(lf, latest[s] - info[s].gen)
        latest[t] = lf
    slack: dict[str, int | None] = {}
    for t in info:
        slack[t] = None if math.isinf(latest[t]) else int(latest[t] - st.fin.get(t, 0))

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
    for di, t, size, final in st.pieces:
        d = days85[di]
        if not d.in_horizon:
            continue
        per_topic_planned[t] += size
        out.append(PlannedTask(d.day, t, info[t].subject, size, False, False, None, reason_for(t, size, final)))
    for task in sorted(fixed_tasks, key=lambda x: x.id):
        tid = task.topic_id
        if tid is not None and tid in info:
            r = reason_for(tid, task.minutes, None)
            r["kind"] = "kept" if task.id in locked_ids else "fixed"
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
        out.append(
            PlannedTask(
                task.planned_for,
                tid,
                subject_of.get(tid) if tid else None,
                task.minutes,
                task.id not in locked_ids,
                task.student_created,
                task.id,
                r,
            )
        )
    out.sort(
        key=lambda x: (x.day, 0 if x.reason["kind"] != "planned" else 1)
    )  # stable: keeps placement order within a day

    # --- report ---------------------------------------------------------------
    days_below = tuple((d.day, d.avail) for d in days85[: cfg.horizon_days] if d.avail < cfg.short_session_min)
    overloaded = tuple(
        d.day
        for d in days85[: cfg.horizon_days]
        if d.fixed_min > math.floor(cap_sched[d.day.weekday()] * cfg.schedule_fraction + 1e-9)
    )
    unscheduled = {t: st.rem[t] for t in sorted(st.rem) if st.rem[t] > 0}

    summaries: dict[str, TopicSummary] = {}
    for t, i in info.items():
        comp = ctx.completion(st, t) if st.rem[t] == 0 else None
        late_days = 0
        if i.own and comp and comp > i.own:
            late_days = (comp - i.own).days
        elif i.own and st.rem[t] > 0:
            late_days = max(1, (days85[-1].day - i.own).days + 1)
        summaries[t] = TopicSummary(t, i.remaining, per_topic_planned[t], i.eff, comp, late_days, slack[t])

    warnings: list[dict[str, Any]] = []
    scheduled_by_day: Counter[date] = Counter()
    for x in out:
        if x.day < today + timedelta(days=cfg.horizon_days):
            scheduled_by_day[x.day] += x.minutes
    for dd in days85[: cfg.horizon_days]:
        usual = math.floor(cap[dd.day.weekday()] * cfg.full_fraction + 1e-9)
        if scheduled_by_day[dd.day] > usual:
            warnings.append(
                {
                    "code": "above_usual_pace",
                    "day": dd.day.isoformat(),
                    "planned_minutes": scheduled_by_day[dd.day],
                    "usual_minutes": usual,
                }
            )

    plan = PlacementPlan(
        tasks=tuple(out),
        status=status,
        minutes_short=minutes_short,
        minutes_short_at_plan=short_plan,
        minutes_short_at_full=short_full,
        affected_topics=affected,
        unscheduled_minutes=unscheduled,
        days_below_min=days_below,
        overloaded_fixed_days=overloaded,
        idle_minutes=st.idle,
        excluded_topics=excluded,
        blocked_by_excluded=blocked,
        pace=pace,
        capacity=cap,
        scheduled_capacity=cap_sched,
        warnings=tuple(warnings),
        summaries=summaries,
        tasks_moved=moved,
        dropped_task_ids=tuple(dropped),
        locked_count=len(locked),
        missed_deadlines=metric_sched[0],
        worst_lateness_days=None if metric_sched[1] == NO_DEADLINES else metric_sched[1],
    )
    return plan, metric_sched, moved


def replan_missed(inp: PlannerInput, config: PlannerConfig | None = None) -> PlacementPlan:
    """Rule 11: today's pending tasks stay fixed; everything else is re-planned."""
    return plan_placement(inp, config, _fix_today=True)


def _topological(prereqs: Mapping[str, tuple[str, ...]], order: Mapping[str, int]) -> list[str]:
    indeg = {t: len(ps) for t, ps in prereqs.items()}
    dependents: dict[str, list[str]] = {t: [] for t in prereqs}
    for t, ps in prereqs.items():
        for p in ps:
            dependents[p].append(t)
    key: Callable[[str], tuple[int, str]] = lambda t: (order[t], t)  # noqa: E731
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
