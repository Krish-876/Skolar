"""Seeded simulation comparing the placement planner with simpler schedulers.

Usage (from backend/):
    python -m nova.evals.simulate_planner
    python -m nova.evals.simulate_planner --seeds 3 --days 42

Everything is deterministic for a given seed.  Every method gets the same
curriculum, the same stated weekday minutes and the very same student: the
student's true daily hours, speed, timer habit and behaviour are generated once
per (seed, student) and replayed identically for every method.

Methods
-------
nova            placement_planner.plan_placement, re-planned every morning.
template        template order, prerequisites respected, re-planned every morning.
roll_to_today   template-order weekly plan; every missed piece is moved to today.
edf             earliest *own* deadline, prerequisites respected, re-planned daily.
moore_hodgson   Moore-Hodgson (fewest late topics) in capacity-minute space,
                adapted so removing a topic also removes its dependents.

Fairness / how each method's daily capacity is computed
--------------------------------------------------------
Every method sees the same curriculum, the same *stated* weekday minutes
(``Student.stated``) and the same real student (``Student.real``, speed, timer
habit), and receives the same per-topic progress view (timer minutes only if the
student uses the timer, counters always).  What differs is how they size a day:

* baselines (template, roll_to_today, edf, moore_hodgson): capacity = the stated
  minutes for that weekday, 100%, with raw estimates (no pace) -- no learning.
* nova: capacity = the stated minutes at 100% (``schedule_capacity="stated"``),
  the same hours as the baselines.  Its learned estimate (stated shrunk towards
  observed) only feeds status/warnings, which the simulation does not score.
  Nova still differs from the baselines in learned *pace*, session pockets,
  the subject limit, prerequisite-inherited deadlines and plan stability.
  ``--legacy`` runs the original rule 4 (learned x 0.85, no pockets/stability);
  ``nova_learned_schedule`` / ``nova_buffer_85`` are the ablation rows for it.

Student-created tasks are not simulated.

Metrics
-------
on_time       topics with a deadline finished on or before it
worst_late    worst lateness in days (unfinished topics count to the end + 1)
overloaded    days whose planned minutes exceeded what the student really had
idle          minutes min(stated, real) left unplanned while unfinished,
              available work existed
changes       plan entries for today-or-later that disappeared/changed between
              consecutive mornings (missed pieces moved forward count too)

Curricula: ``random`` (the original), plus two where prerequisites matter by
construction -- ``deep_chain`` (A->B->C->D, deadline only on D, competing filler
topics with their own earlier deadlines) and ``fan_out`` (one deadline-less root
with four deadline-carrying dependents).  The same nine students run all three.
Scenario definitions are fixed and not tuned; losses are printed as they come.
"""

from __future__ import annotations

import argparse
import math
import os
import random
from concurrent.futures import ProcessPoolExecutor
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field, replace
from datetime import date, timedelta

from nova.services.placement_planner import (
    DEFAULT_CONFIG,
    CounterProgress,
    DayHistory,
    ExistingTask,
    PlannerConfig,
    PlannerInput,
    Topic,
    choose_piece,
    plan_placement,
)

START = date(2027, 1, 4)  # a Monday
HORIZON = 7
Piece = tuple[str, date, int]  # topic id, day, minutes


# --------------------------------------------------------------------------- #
# World
# --------------------------------------------------------------------------- #


@dataclass
class Curriculum:
    topics: list[Topic]


def make_curriculum(rng: random.Random) -> Curriculum:
    """Eleven topics, three subjects, chains of prerequisites, staggered deadlines.

    Deadlines are set from cumulative work at 90 stated minutes/day times a
    random slack factor, identical for every student.
    """
    subjects = ["maths", "physics", "chem"]
    n = 11
    est = [rng.choice([60, 75, 90, 100, 120, 150]) for _ in range(n)]
    topics: list[Topic] = []
    cum = 0
    for i in range(n):
        subj = subjects[i % 3]
        prereq: tuple[str, ...] = ()
        if i >= 3 and rng.random() < 0.6:
            prereq = (f"t{i - 3}",)  # previous topic of the same subject
        cum += est[i]
        deadline = None
        if rng.random() < 0.75:
            day = int(cum / 90 * rng.uniform(1.15, 1.7)) + 3
            deadline = START + timedelta(days=day)
        counter = rng.choice([8, 10, 12]) if rng.random() < 0.4 else None
        topics.append(
            Topic(
                id=f"t{i}",
                subject=subj,
                est_minutes=est[i],
                prerequisites=prereq,
                deadline=deadline,
                template_order=i,
                counter_done=0 if counter else None,
                counter_total=counter,
            )
        )
    return Curriculum(topics)


@dataclass
class Student:
    name: str
    stated: dict[int, int]
    real: list[int]  # real focused minutes available per sim day
    speed: float  # true work = est * speed
    uses_timer: bool = True
    single_subject: bool = False
    clash: bool = False


def make_students(rng: random.Random, days: int) -> list[Student]:
    def wk(weekday: int, weekend: int) -> dict[int, int]:
        return {w: (weekend if w >= 5 else weekday) for w in range(7)}

    base = wk(90, 120)

    def real_from(stated: dict[int, int], f: Callable[[int, int], float]) -> list[int]:
        return [max(0, int(round(f(d, stated[(START + timedelta(days=d)).weekday()])))) for d in range(days)]

    out = [
        Student("steady", base, real_from(base, lambda d, s: s), 1.0),
        Student("inconsistent", base, real_from(base, lambda d, s: s * rng.uniform(0.0, 1.4)), 1.2),
        Student("overestimates", wk(150, 180), real_from(wk(150, 180), lambda d, s: s * 0.5), 1.0),
        Student("disappears_week", base, real_from(base, lambda d, s: 0 if 8 <= d <= 14 else s), 1.0),
        Student("exam_clash", base, real_from(base, lambda d, s: s * 0.2 if 12 <= d <= 17 else s), 1.0, clash=True),
        Student("late_starter", base, real_from(base, lambda d, s: 0 if d < 10 else s), 1.0),
        Student("never_timer", base, real_from(base, lambda d, s: s), 1.4, uses_timer=False),
        Student("20_min_day", wk(20, 20), real_from(wk(20, 20), lambda d, s: s), 1.0),
        Student("one_subject", base, real_from(base, lambda d, s: s), 1.0, single_subject=True),
    ]
    return out


# --------------------------------------------------------------------------- #
# Student state
# --------------------------------------------------------------------------- #


@dataclass
class Progress:
    prog: dict[str, float] = field(default_factory=dict)  # 0..1
    focused: dict[str, float] = field(default_factory=dict)
    done: dict[str, int] = field(default_factory=dict)  # topic -> sim day finished

    def topic_view(self, base: list[Topic], student: Student) -> list[Topic]:
        out = []
        for t in base:
            p = self.prog.get(t.id, 0.0)
            subj = "single" if student.single_subject else t.subject
            counter_done = None
            if t.counter_total:
                counter_done = min(t.counter_total, int(p * t.counter_total + 1e-9))
            out.append(
                Topic(
                    id=t.id,
                    subject=subj,
                    est_minutes=t.est_minutes,
                    prerequisites=t.prerequisites,
                    deadline=t.deadline,
                    template_order=t.template_order,
                    status="done" if t.id in self.done else "todo",
                    focused_minutes=self.focused.get(t.id, 0.0) if student.uses_timer else 0.0,
                    counter_done=counter_done if t.counter_total else None,
                    counter_total=t.counter_total,
                )
            )
        return out


@dataclass
class DayResult:
    planned: int = 0
    real: int = 0
    stated: int = 0
    done_pieces: set[int] = field(default_factory=set)
    focused: float = 0.0
    counter_units: dict[str, float] = field(default_factory=dict)
    finished_all: bool = False


def execute_day(student: Student, topics: dict[str, Topic], prog: Progress, day: int, pieces: list[Piece]) -> DayResult:
    """Student works through today's pieces in order with their real minutes."""
    today = START + timedelta(days=day)
    res = DayResult(stated=student.stated[today.weekday()], real=student.real[day])
    left = float(student.real[day])
    res.planned = sum(m for _, d, m in pieces if d == today)
    todays = [(i, p) for i, p in enumerate(pieces) if p[1] == today]
    for i, (tid, _, minutes) in todays:
        t = topics[tid]
        if tid in prog.done:
            res.done_pieces.add(i)
            continue
        if any(p not in prog.done for p in t.prerequisites):
            continue
        need = (1 - prog.prog.get(tid, 0.0)) * t.est_minutes * student.speed
        spend = min(left, minutes, need)
        if spend <= 0:
            continue
        left -= spend
        delta = spend / (t.est_minutes * student.speed)
        prog.prog[tid] = prog.prog.get(tid, 0.0) + delta
        prog.focused[tid] = prog.focused.get(tid, 0.0) + spend
        res.focused += spend
        if t.counter_total:
            res.counter_units[tid] = res.counter_units.get(tid, 0.0) + delta * t.counter_total
        if spend + 1e-9 >= minutes:
            res.done_pieces.add(i)
        if prog.prog[tid] >= 1 - 1e-9:
            prog.done[tid] = day
    res.finished_all = bool(todays) and all(i in res.done_pieces for i, _ in todays)
    return res


# --------------------------------------------------------------------------- #
# Planning methods
# --------------------------------------------------------------------------- #


def baseline_remaining(t: Topic) -> int:
    if t.status == "done":
        return 0
    if t.counter_total:
        return math.ceil(t.est_minutes * (1 - (t.counter_done or 0) / t.counter_total))
    return max(DEFAULT_CONFIG.session_min, math.ceil(t.est_minutes - t.focused_minutes))


def fill(
    topics: list[Topic],
    today: date,
    stated: dict[int, int],
    rank: dict[str, int],
    cap_left_today: int | None = None,
    already: Counter[str] | None = None,
    preset: dict[date, int] | None = None,
) -> list[Piece]:
    """Greedy day filler for the baselines: highest-ranked available topic first."""
    cfg = DEFAULT_CONFIG
    rem = {t.id: baseline_remaining(t) - (already or Counter())[t.id] for t in topics}
    rem = {k: max(0, v) for k, v in rem.items()}
    by_id = {t.id: t for t in topics}
    out: list[Piece] = []
    for i in range(HORIZON):
        d = today + timedelta(days=i)
        left = stated[d.weekday()] - (preset or {}).get(d, 0)
        if i == 0 and cap_left_today is not None:
            left = cap_left_today
        left = max(0, left)
        short = left < cfg.session_min
        while left > 0:
            best = None
            for tid in sorted(rem, key=lambda x: (rank.get(x, 10**6), x)):
                if rem[tid] > 0 and all(rem.get(p, 0) == 0 for p in by_id[tid].prerequisites):
                    p = choose_piece(rem[tid], left, short, cfg)
                    if p > 0:
                        best = (tid, p)
                        break
            if best is None:
                break
            tid, p = best
            rem[tid] -= p
            left -= p
            out.append((tid, d, p))
    return out


def depth_of(topics: list[Topic]) -> dict[str, int]:
    by_id = {t.id: t for t in topics}
    memo: dict[str, int] = {}

    def dp(t: str) -> int:
        if t not in memo:
            memo[t] = 1 + max((dp(p) for p in by_id[t].prerequisites), default=-1)
        return memo[t]

    return {t.id: dp(t.id) for t in topics}


def rank_template(topics: list[Topic]) -> dict[str, int]:
    return {t.id: t.template_order for t in sorted(topics, key=lambda t: (t.template_order, t.id))}


def rank_edf(topics: list[Topic]) -> dict[str, int]:
    dep = depth_of(topics)
    ordered = sorted(topics, key=lambda t: (t.deadline or date.max, dep[t.id], t.template_order, t.id))
    return {t.id: i for i, t in enumerate(ordered)}


def rank_moore_hodgson(topics: list[Topic], today: date, stated: dict[int, int]) -> dict[str, int]:
    """Moore-Hodgson over cumulative capacity minutes, removing dependents with a removed topic."""
    by_id = {t.id: t for t in topics}
    dep = depth_of(topics)
    rem = {t.id: baseline_remaining(t) for t in topics}
    active = [t for t in topics if rem[t.id] > 0]
    edf = sorted(active, key=lambda t: (t.deadline or date.max, dep[t.id], t.template_order, t.id))

    def cum_cap(dl: date) -> float:
        if dl == date.max:
            return math.inf
        total = 0
        for i in range((dl - today).days + 1):
            total += stated[(today + timedelta(days=i)).weekday()]
        return total

    def descendants(tid: str, within: set[str]) -> set[str]:
        out = {tid}
        grew = True
        while grew:
            grew = False
            for s in within:
                if s not in out and any(p in out for p in by_id[s].prerequisites):
                    out.add(s)
                    grew = True
        return out

    selected: list[str] = []
    late: list[str] = []
    for t in edf:
        if any(p in late for p in by_id[t.id].prerequisites):
            late.append(t.id)
            continue
        selected.append(t.id)
        while (
            selected
            and sum(rem[s] for s in selected) > cum_cap(by_id[selected[-1]].deadline or date.max)
            and (selected)
        ):
            # Check feasibility of every prefix; remove the biggest (with dependents) among the violating prefix.
            total, victim_pool = 0, []
            violated = False
            for s in selected:
                total += rem[s]
                victim_pool.append(s)
                if total > cum_cap(by_id[s].deadline or date.max):
                    violated = True
                    break
            if not violated:
                break
            victim = max(victim_pool, key=lambda s: (sum(rem[x] for x in descendants(s, set(selected))), s))
            gone = descendants(victim, set(selected))
            selected = [s for s in selected if s not in gone]
            late.extend(sorted(gone, key=lambda s: edf.index(by_id[s])))
    ordered = selected + [x for x in late if x not in selected]
    rank = {tid: i for i, tid in enumerate(ordered)}
    for t in topics:
        rank.setdefault(t.id, 10**5 + t.template_order)
    return rank


class Method:
    name = ""

    def plan(
        self, view: list[Topic], today: date, stated: dict[int, int], pending: list[Piece], hist: list[DayHistory]
    ) -> list[Piece]:
        raise NotImplementedError


LEGACY_CONFIG = PlannerConfig(
    schedule_capacity="learned",
    schedule_fraction=0.85,
    pocket_sessions=False,
    stable_replan=False,
    finished_all_censors=False,
)


class NovaMethod(Method):
    def __init__(self, name: str = "nova", config: PlannerConfig | None = None):
        self.name = name
        self.config = config

    def plan(self, view, today, stated, pending, hist):  # type: ignore[no-untyped-def]
        existing = [ExistingTask(f"p{i}", tid, d, m) for i, (tid, d, m) in enumerate(pending)]
        result = plan_placement(PlannerInput(view, today, stated, existing, hist), self.config)
        return [(x.topic_id, x.day, x.minutes) for x in result.tasks if not x.fixed and x.topic_id]  # type: ignore[misc]


class RankedMethod(Method):
    def __init__(self, name: str, rank_fn: Callable[[list[Topic], date, dict[int, int]], dict[str, int]]):
        self.name = name
        self.rank_fn = rank_fn

    def plan(self, view, today, stated, pending, hist):  # type: ignore[no-untyped-def]
        return fill(view, today, stated, self.rank_fn(view, today, stated))


class RollToToday(Method):
    """Weekly template-order plan, refreshed on Mondays; missed pieces all move to today."""

    name = "roll_to_today"

    def plan(self, view, today, stated, pending, hist):  # type: ignore[no-untyped-def]
        open_ids = {t.id for t in view if t.status != "done"}
        kept = [(tid, today if d < today else d, m) for tid, d, m in pending if tid in open_ids]
        if today.weekday() != 0 and pending:
            return kept
        covered: Counter[str] = Counter()
        for tid, _, m in kept:
            covered[tid] += m
        preset: dict[date, int] = {}
        for _, d, m in kept:
            preset[d] = preset.get(d, 0) + m
        extra = fill(view, today, stated, rank_template(view), already=covered, preset=preset)
        return kept + extra


def make_methods(legacy: bool = False) -> list[Method]:
    """Baselines plus nova and its ablations (``legacy``: nova as before the fixes)."""
    base = LEGACY_CONFIG if legacy else DEFAULT_CONFIG
    nova = [
        NovaMethod("nova_full", base),
        NovaMethod("nova_learned_schedule", replace(base, schedule_capacity="learned")),
        NovaMethod("nova_buffer_85", replace(base, schedule_fraction=0.85)),
        NovaMethod("nova_no_variety", replace(base, subject_cap=None)),
        NovaMethod("nova_no_pace", replace(base, learn_pace=False)),
    ]
    if not legacy:
        nova += [
            NovaMethod("nova_no_stability", replace(base, stable_replan=False)),
            NovaMethod("nova_no_pocket", replace(base, pocket_sessions=False)),
        ]
    return [
        *nova[:1],
        RankedMethod("template", lambda v, t, s: rank_template(v)),
        RollToToday(),
        RankedMethod("edf", lambda v, t, s: rank_edf(v)),
        RankedMethod("moore_hodgson", rank_moore_hodgson),
        *nova[1:],
    ]


# --------------------------------------------------------------------------- #
# Run
# --------------------------------------------------------------------------- #


@dataclass
class Metrics:
    on_time: int = 0
    with_deadline: int = 0
    worst_late: int = 0  # clipped at 0 (as before)
    signed_late: int | None = None  # negative = days to spare; None = no deadlines
    overloaded: int = 0
    idle: int = 0
    changes: int = 0


def run_one(method: Method, student: Student, curriculum: Curriculum, days: int) -> Metrics:
    base = curriculum.topics
    if student.single_subject:
        base = [replace(t, subject="single") for t in base]
    by_id = {t.id: t for t in base}
    prog = Progress()
    hist: list[DayHistory] = []
    pending: list[Piece] = []  # not yet fully executed, any date
    m = Metrics()
    for day in range(days):
        today = START + timedelta(days=day)
        view = prog.topic_view(base, student)
        new = method.plan(view, today, student.stated, pending, hist)
        old_future = Counter(p for p in pending if p[1] >= today)
        old_missed = [p for p in pending if p[1] < today]
        if day > 0:
            changed = old_future - Counter(new)
            m.changes += sum(changed.values()) + len(old_missed if method.name == "roll_to_today" else [])
        res = execute_day(student, by_id, prog, day, new)
        if res.planned > res.real:
            m.overloaded += 1
        unfinished_available = any(t.id not in prog.done and all(p in prog.done for p in t.prerequisites) for t in base)
        if unfinished_available:
            m.idle += max(0, min(res.stated, res.real) - res.planned)
        hist.append(
            DayHistory(
                today,
                res.planned,
                res.focused if student.uses_timer else 0.0,
                tuple(CounterProgress(k, v) for k, v in sorted(res.counter_units.items())),
                res.finished_all,
            )
        )
        pending = [p for i, p in enumerate(new) if not (p[1] == today and i in res.done_pieces)]
        pending = [p for p in pending if p[1] > today or p[0] not in prog.done]
    end = START + timedelta(days=days)
    for t in base:
        if t.deadline is None:
            continue
        m.with_deadline += 1
        if t.id in prog.done:
            done_day = START + timedelta(days=prog.done[t.id])
        else:
            done_day = end
        late = (done_day - t.deadline).days
        if late <= 0:
            m.on_time += 1
        m.worst_late = max(m.worst_late, late)
        m.signed_late = late if m.signed_late is None else max(m.signed_late, late)
    return m


def make_deep_chain(rng: random.Random) -> Curriculum:
    """A->B->C->D with a deadline only on D; three fillers carry their own deadlines."""
    est = [rng.choice([90, 100, 110]) for _ in range(7)]
    topics = []
    for i, name in enumerate("ABCD"):
        topics.append(
            Topic(
                id=name,
                subject="maths",
                est_minutes=est[i],
                prerequisites=(("ABCD"[i - 1],) if i else ()),
                deadline=START + timedelta(days=11) if name == "D" else None,
                template_order=i,
            )
        )
    for j, (subj, day) in enumerate([("physics", 8), ("chem", 12), ("physics", 16)]):
        topics.append(
            Topic(
                id=f"F{j + 1}",
                subject=subj,
                est_minutes=est[4 + j],
                deadline=START + timedelta(days=day),
                template_order=4 + j,
            )
        )
    return Curriculum(topics)


def make_fan_out(rng: random.Random) -> Curriculum:
    """Root R (no deadline) unlocks four dependents with deadlines; two fillers compete."""
    est = [rng.choice([90, 100, 110]) for _ in range(7)]
    topics = [Topic(id="R", subject="maths", est_minutes=est[0] + 50, template_order=0)]
    for i, day in enumerate([9, 11, 13, 15]):
        topics.append(
            Topic(
                id=f"D{i + 1}",
                subject="maths" if i % 2 == 0 else "physics",
                est_minutes=est[1 + i],
                prerequisites=("R",),
                deadline=START + timedelta(days=day),
                template_order=1 + i,
            )
        )
    for j, day in enumerate([7, 10]):
        topics.append(
            Topic(
                id=f"F{j + 1}",
                subject="chem",
                est_minutes=est[5 + j],
                deadline=START + timedelta(days=day),
                template_order=5 + j,
            )
        )
    return Curriculum(topics)


SCENARIOS: list[tuple[str, Callable[[random.Random], Curriculum]]] = [
    ("random", make_curriculum),
    ("deep_chain", make_deep_chain),
    ("fan_out", make_fan_out),
]


CORE = ("nova_full", "template", "roll_to_today", "edf", "moore_hodgson")
FIELDS = ("on_time", "worst_late", "signed_late", "changes")


def run_seed(
    seed: int,
    days: int,
    legacy: bool,
    only: tuple[str, ...] | None,
    tolerance: int | None = None,
    nova_tolerance: int | None = None,
):
    """Run every scenario x student x method for one seed (executed in a worker process)."""
    methods = [m for m in make_methods(legacy) if only is None or m.name in only]
    if tolerance is not None:
        methods = [NovaMethod(f"nova_tol{tolerance}", replace(DEFAULT_CONFIG, stability_tolerance_days=tolerance))] + [
            m for m in methods if not m.name.startswith("nova")
        ]
    if nova_tolerance is not None:
        methods = [
            NovaMethod("nova_full", replace(DEFAULT_CONFIG, stability_tolerance_days=nova_tolerance))
            if m.name == "nova_full"
            else m
            for m in methods
        ]
    rng = random.Random(1000 + seed)
    curricula = {"random": make_curriculum(rng)}
    students = make_students(rng, days)  # same students for every scenario
    for sc, fn in SCENARIOS[1:]:
        curricula[sc] = fn(random.Random(2000 + seed))
    out: dict[tuple[str, str, str], Metrics] = {}
    prereq: dict[str, tuple[int, int]] = {}
    for sc, cur in curricula.items():
        prereq[sc] = (sum(1 for t in cur.topics if t.prerequisites), len(cur.topics))
        for stu in students:
            for mt in methods:
                out[(sc, stu.name, mt.name)] = run_one(mt, stu, cur, days)
    return seed, out, prereq


def _mean(xs: list[float]) -> float:
    return sum(xs) / len(xs)


def bootstrap_ci(xs: list[float], reps: int = 4000, rng_seed: int = 12345) -> tuple[float, float]:
    """95% percentile bootstrap CI of the mean over seeds (seeded, deterministic)."""
    r = random.Random(rng_seed)
    n = len(xs)
    means = sorted(sum(xs[r.randrange(n)] for _ in range(n)) / n for _ in range(reps))
    return means[int(0.025 * reps)], means[int(0.975 * reps) - 1]


def _value(m: Metrics, f: str) -> float:
    v = getattr(m, f)
    return 0.0 if v is None else float(v)


def main(argv: list[str] | None = None) -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seed-from", type=int, default=101, help="first seed (reporting set is 101-200)")
    ap.add_argument("--seed-to", type=int, default=200)
    ap.add_argument("--days", type=int, default=42)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 1)
    ap.add_argument("--legacy", action="store_true", help="nova before the fixes (learned x 0.85 etc.)")
    ap.add_argument("--all-methods", action="store_true", help="include the ablation rows")
    ap.add_argument("--nova-tolerance", type=int, default=None, help="override stability_tolerance_days for nova_full")
    ap.add_argument("--versus", default="edf", help="baseline for the paired differences")
    ap.add_argument(
        "--tolerance-sweep", type=int, nargs="*", help="calibration: run nova with these stability tolerances"
    )
    args = ap.parse_args(argv)

    only = None if args.all_methods else CORE
    seeds = list(range(args.seed_from, args.seed_to + 1))
    results: dict[int, dict[tuple[str, str, str], Metrics]] = {}
    prereq_counts: dict[str, list[tuple[int, int]]] = {n: [] for n, _ in SCENARIOS}

    def collect(tol: int | None) -> dict[int, dict[tuple[str, str, str], Metrics]]:
        res: dict[int, dict[tuple[str, str, str], Metrics]] = {}
        with ProcessPoolExecutor(max_workers=args.jobs) as pool:
            futs = [pool.submit(run_seed, sd, args.days, args.legacy, only, tol, args.nova_tolerance) for sd in seeds]
            for fu in futs:
                sd, out, pre = fu.result()
                res[sd] = out
                if tol is None or tol == args.tolerance_sweep[0]:
                    for sc, v in pre.items():
                        prereq_counts[sc].append(v)
        return res

    sweeps = args.tolerance_sweep
    if sweeps:
        print(f"CALIBRATION (seeds {seeds[0]}-{seeds[-1]}): stability_tolerance_days vs {args.versus}")
        for tol in sweeps:
            res = collect(tol)
            line = []
            for f in FIELDS:
                diffs = [
                    _mean(
                        [
                            _value(res[sd][(sc, stu, f"nova_tol{tol}")], f) - _value(res[sd][(sc, stu, args.versus)], f)
                            for sc, _ in SCENARIOS
                            for stu in {k[1] for k in res[sd]}
                        ]
                    )
                    for sd in seeds
                ]
                line.append(f"{f} {_mean(diffs):+.3f}")
            print(f"  tolerance={tol}: " + "  ".join(line))
        return
    results = collect(None)
    students = sorted({k[1] for k in results[seeds[0]]})
    names = sorted({k[2] for k in results[seeds[0]]}, key=lambda n: (not n.startswith("nova_full"), n))
    scen = [n for n, _ in SCENARIOS]

    print(f"seeds {seeds[0]}-{seeds[-1]} ({len(seeds)} seeds) days={args.days} jobs={args.jobs}")
    print("topics with prerequisites / topics, mean over seeds:")
    for sc, counts in prereq_counts.items():
        print(f"  {sc:<11} {_mean([c[0] for c in counts]):.1f} / {_mean([c[1] for c in counts]):.1f}")

    head = f"{'scenario':<12}{'method':<22}{'on_time':>10}{'worst_late':>12}{'signed':>9}{'overloaded':>12}{'idle_min':>10}{'changes':>9}"
    for sc in [*scen, "overall"]:
        print(f"\n=== {sc}: mean per student over {len(seeds)} seeds ===")
        print(head)
        print("-" * len(head))
        for n in names:
            cells = [
                results[sd][(c, stu, n)]
                for sd in seeds
                for c in (scen if sc == "overall" else [sc])
                for stu in students
            ]
            ot = f"{_mean([x.on_time for x in cells]):.2f}/{_mean([x.with_deadline for x in cells]):.1f}"
            print(
                f"{sc:<12}{n:<22}{ot:>10}{_mean([x.worst_late for x in cells]):>12.2f}"
                f"{_mean([_value(x, 'signed_late') for x in cells]):>9.2f}"
                f"{_mean([x.overloaded for x in cells]):>12.2f}{_mean([x.idle for x in cells]):>10.0f}"
                f"{_mean([x.changes for x in cells]):>9.1f}"
            )

    versus = args.versus
    print(
        f"\nPAIRED DIFFERENCE nova_full - {versus}  (mean over seeds of per-seed mean over students; 95% bootstrap CI over seeds)"
    )
    print("on_time: + is better for nova; worst_late / signed_late / changes: - is better for nova")
    print(f"{'scenario':<12}" + "".join(f"{f:>30}" for f in FIELDS))
    for sc in [*scen, "overall"]:
        cols = []
        for f in FIELDS:
            diffs = []
            for sd in seeds:
                vals = [
                    _value(results[sd][(c, stu, "nova_full")], f) - _value(results[sd][(c, stu, versus)], f)
                    for c in (scen if sc == "overall" else [sc])
                    for stu in students
                ]
                diffs.append(_mean(vals))
            lo, hi = bootstrap_ci(diffs)
            cols.append(f"{_mean(diffs):+.3f} [{lo:+.3f}, {hi:+.3f}]")
        print(f"{sc:<12}" + "".join(f"{c:>30}" for c in cols))


if __name__ == "__main__":
    main()
