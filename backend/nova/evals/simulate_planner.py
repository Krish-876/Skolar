"""Seeded simulation comparing the placement planner with simpler schedulers.

Usage (from backend/):
    python -m nova.evals.simulate_planner                      # seeds 101-200, all cores
    python -m nova.evals.simulate_planner --seed-from 201 --seed-to 400 --only edf effective_edf \\
        --candidate effective_edf --versus edf                  # the pre-registered test

Seed policy: constants are chosen on seeds 1-100, results are reported on 101-200, and
the one pre-registered comparison (effective_edf vs edf) used fresh seeds 201-400.
Paired differences use per-seed means over students and a seeded 95% bootstrap CI over seeds.

Everything is deterministic for a given seed.  Every method gets the same curriculum, the same
stated weekday minutes and the very same student: the student's true daily hours, speed, timer
habit and behaviour are generated once per (seed, student) and replayed identically for every method.

Methods
-------
nova            placement_planner.plan_placement (own-deadline EDF), re-planned every morning.
template        template order, prerequisites respected, re-planned every morning.
roll_to_today   template-order weekly plan; every missed piece is moved to today.
edf             earliest *own* deadline, prerequisites respected, re-planned daily.
effective_edf   earliest *effective* deadline (own or earliest dependent's); a baseline
                only -- the planner-based version failed its pre-registered test.

Fairness
--------
Every method sees the same curriculum, the same *stated* weekday minutes (``Student.stated``)
and the same real student, and receives the same per-topic progress view (timer minutes only if
the student uses the timer, counters always).  Every method sizes a day with the stated minutes at
100%.  Nova differs by learned *pace* and by what it reports; the baselines use raw estimates.
A student who writes their own tasks (``own_tasks``) hands the same tasks to every method: the
tasks are never moved or dropped, their minutes are reserved, and they count towards the topic's work.

Metrics
-------
on_time       topics with a deadline that were FINISHED on or before it (unfinished is never on time)
worst_late    worst lateness in days (an unfinished topic counts as finishing the day after the run)
overloaded    days whose planned minutes exceeded what the student really had
idle          minutes min(stated, real) left unplanned while unfinished, available work existed
changes       plan entries for today-or-later that disappeared/changed between consecutive mornings,
              plus every session missed the day before (it has to move), the same for every method

A session counts as done when its minutes are spent or when its topic finishes.

Curricula: ``random``, plus two where prerequisites matter by construction -- ``deep_chain``
(A->B->C->D, deadline only on D, competing filler topics with their own earlier deadlines) and
``fan_out`` (one deadline-less root with four deadline-carrying dependents).  The same ten
students run all three.  Scenario definitions are fixed and not tuned; losses are printed as they come.
"""

from __future__ import annotations

import argparse
import math
import os
import random
from concurrent.futures import ProcessPoolExecutor
from collections import Counter
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field, replace
from datetime import date, timedelta

from nova.services.placement_planner import (
    DEFAULT_CONFIG,
    CounterProgress,
    DayHistory,
    ExistingTask,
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
    own_tasks: bool = False  # also writes tasks for itself, see own_tasks()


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
        Student("own_tasks", base, real_from(base, lambda d, s: s), 1.0, own_tasks=True),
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


def own_tasks(cur: Curriculum) -> list[Piece]:
    """The tasks the ``own_tasks`` student writes for themselves, built from the curriculum.

    One topic is started early (day 0, far ahead of its deadline), one is scheduled after its
    deadline, one gets more minutes than it needs (the second task is extra), and three topics
    share a Friday that holds more minutes than the day allows.  Some of these topics may have
    prerequisites that are not done yet; the student then cannot do the task, as in real life.
    """
    roots = [t for t in cur.topics if not t.prerequisites]
    dated = sorted((t for t in roots if t.deadline), key=lambda t: (t.deadline or date.max, t.id))
    dated = dated or sorted((t for t in cur.topics if t.deadline), key=lambda t: (t.deadline or date.max, t.id))
    out: list[Piece] = []
    if dated:
        out.append((dated[-1].id, START, 45))  # early
        late = dated[0]
        out.append((late.id, (late.deadline or START) + timedelta(days=2), 45))  # after its deadline
    first = roots[0]
    out.append((first.id, START + timedelta(days=2), first.est_minutes))  # all of the topic ...
    out.append((first.id, START + timedelta(days=3), 40))  # ... and then some
    out.extend((t.id, START + timedelta(days=4), 60) for t in roots[:3])  # 180 minutes in a 90-minute day
    return sorted(out, key=lambda x: (x[1], x[0]))


def execute_day(
    student: Student, topics: dict[str, Topic], prog: Progress, day: int, pieces: list[Piece], own: Sequence[Piece] = ()
) -> DayResult:
    """Student works through today's tasks in order with their real minutes: their own first."""
    today = START + timedelta(days=day)
    res = DayResult(stated=student.stated[today.weekday()], real=student.real[day])
    left = float(student.real[day])
    todays = [(-1 - j, p) for j, p in enumerate(q for q in own if q[1] == today)]  # own tasks: -1, -2, ...
    todays += [(i, p) for i, p in enumerate(pieces) if p[1] == today]
    res.planned = sum(p[2] for _, p in todays)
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
        if prog.prog[tid] >= 1 - 1e-9:
            prog.done[tid] = day
        if spend + 1e-9 >= minutes or tid in prog.done:  # a session is done when its topic finishes
            res.done_pieces.add(i)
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


def rank_effective_edf(topics: list[Topic]) -> dict[str, int]:
    """Earliest *effective* deadline (own or earliest dependent's), prerequisites respected.

    Baseline only.  A planner-based version of this ordering was tested on seeds 201-400
    (see placement_planner rule 5) and rejected by a pre-registered decision rule.
    """
    by_id = {t.id: t for t in topics}
    dep = depth_of(topics)
    eff: dict[str, date | None] = {}

    def effective(tid: str) -> date | None:
        if tid not in eff:
            best = by_id[tid].deadline
            for t in topics:
                if tid in t.prerequisites:
                    d = effective(t.id)
                    if d is not None and (best is None or d < best):
                        best = d
            eff[tid] = best
        return eff[tid]

    ordered = sorted(topics, key=lambda t: (effective(t.id) or date.max, dep[t.id], t.template_order, t.id))
    return {t.id: i for i, t in enumerate(ordered)}


def own_load(own: list[Piece]) -> tuple[Counter[str], dict[date, int]]:
    """Per topic the minutes the student's own tasks cover, and per day the minutes they reserve."""
    covered: Counter[str] = Counter()
    reserved: dict[date, int] = {}
    for tid, day, minutes in own:
        covered[tid] += minutes
        reserved[day] = reserved.get(day, 0) + minutes
    return covered, reserved


class Method:
    name = ""

    def plan(
        self,
        view: list[Topic],
        today: date,
        stated: dict[int, int],
        pending: list[Piece],
        hist: list[DayHistory],
        own: list[Piece],
    ) -> list[Piece]:
        raise NotImplementedError


class NovaMethod(Method):
    name = "nova"

    def plan(self, view, today, stated, pending, hist, own):  # type: ignore[no-untyped-def]
        existing = [ExistingTask(f"p{i}", tid, d, m) for i, (tid, d, m) in enumerate(pending)]
        existing += [ExistingTask(f"s{i}", tid, d, m, student_created=True) for i, (tid, d, m) in enumerate(own)]
        result = plan_placement(PlannerInput(view, today, stated, existing, hist))
        return [(x.topic_id, x.day, x.minutes) for x in result.generated() if x.topic_id is not None]


class RankedMethod(Method):
    def __init__(self, name: str, rank_fn: Callable[[list[Topic]], dict[str, int]]):
        self.name = name
        self.rank_fn = rank_fn

    def plan(self, view, today, stated, pending, hist, own):  # type: ignore[no-untyped-def]
        covered, reserved = own_load(own)
        return fill(view, today, stated, self.rank_fn(view), already=covered, preset=reserved)


class RollToToday(Method):
    """Weekly template-order plan, refreshed on Mondays; missed pieces all move to today."""

    name = "roll_to_today"

    def plan(self, view, today, stated, pending, hist, own):  # type: ignore[no-untyped-def]
        open_ids = {t.id for t in view if t.status != "done"}
        kept = [(tid, today if d < today else d, m) for tid, d, m in pending if tid in open_ids]
        if today.weekday() != 0 and pending:
            return kept
        covered, reserved = own_load([*own, *kept])
        return kept + fill(view, today, stated, rank_template(view), already=covered, preset=reserved)


def make_methods() -> list[Method]:
    return [
        NovaMethod(),
        RankedMethod("template", rank_template),
        RollToToday(),
        RankedMethod("edf", rank_edf),
        RankedMethod("effective_edf", rank_effective_edf),
    ]


METHOD_NAMES = tuple(m.name for m in make_methods())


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
    own = own_tasks(curriculum) if student.own_tasks else []
    m = Metrics()
    for day in range(days):
        today = START + timedelta(days=day)
        view = prog.topic_view(base, student)
        new = method.plan(view, today, student.stated, pending, hist, [p for p in own if p[1] >= today])
        old_future = Counter(p for p in pending if p[1] >= today)
        old_missed = [p for p in pending if p[1] < today]
        if day > 0:
            changed = old_future - Counter(new)
            m.changes += sum(changed.values()) + len(old_missed)  # a missed session has to move: for every method
        res = execute_day(student, by_id, prog, day, new, own)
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
        finished = t.id in prog.done
        done_day = START + timedelta(days=prog.done[t.id]) if finished else end
        late = (done_day - t.deadline).days
        if finished and late <= 0:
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


FIELDS = ("on_time", "worst_late", "signed_late", "changes")


def run_seed(
    seed: int, days: int, only: tuple[str, ...] | None
) -> tuple[int, dict[tuple[str, str, str], Metrics], dict[str, tuple[int, int]]]:
    """Run every scenario x student x method for one seed (executed in a worker process)."""
    methods = [m for m in make_methods() if only is None or m.name in only]
    rng = random.Random(1000 + seed)  # noqa: S311 - seeded simulation data, not security
    curricula = {"random": make_curriculum(rng)}
    students = make_students(rng, days)  # same students for every scenario
    for sc, fn in SCENARIOS[1:]:
        curricula[sc] = fn(random.Random(2000 + seed))  # noqa: S311 - seeded simulation data, not security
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
    r = random.Random(rng_seed)  # noqa: S311 - seeded bootstrap, not security
    n = len(xs)
    means = sorted(sum(xs[r.randrange(n)] for _ in range(n)) / n for _ in range(reps))
    return means[int(0.025 * reps)], means[int(0.975 * reps) - 1]


def _value(m: Metrics, f: str) -> float:
    v = getattr(m, f)
    return 0.0 if v is None else float(v)


def parse_args(argv: list[str] | None) -> argparse.Namespace:
    """Parse and check the command line; a bad combination exits before anything runs."""
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seed-from", type=int, default=101, help="first seed (reporting set is 101-200)")
    ap.add_argument("--seed-to", type=int, default=200)
    ap.add_argument("--days", type=int, default=42)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 1)
    ap.add_argument("--versus", default="edf", help="baseline for the paired differences")
    ap.add_argument("--candidate", default="nova", help="method compared with --versus")
    ap.add_argument("--only", nargs="+", help=f"restrict to these methods ({', '.join(METHOD_NAMES)})")
    args = ap.parse_args(argv)
    args.only = tuple(dict.fromkeys(args.only or METHOD_NAMES))
    unknown = sorted({n for n in (*args.only, args.candidate, args.versus) if n not in METHOD_NAMES})
    if unknown:
        ap.error(f"unknown method {', '.join(unknown)}; choose from {', '.join(METHOD_NAMES)}")
    for flag, name in (("--candidate", args.candidate), ("--versus", args.versus)):
        if name not in args.only:
            ap.error(f"{flag} {name} is not among the methods being run ({', '.join(args.only)})")
    if args.candidate == args.versus:
        ap.error("--candidate and --versus must be different methods")
    if args.seed_from > args.seed_to:
        ap.error("--seed-from must not be after --seed-to")
    if args.days < 1 or args.jobs < 1:
        ap.error("--days and --jobs must be at least 1")
    return args


def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    only = args.only
    seeds = list(range(args.seed_from, args.seed_to + 1))
    prereq_counts: dict[str, list[tuple[int, int]]] = {n: [] for n, _ in SCENARIOS}

    def collect() -> dict[int, dict[tuple[str, str, str], Metrics]]:
        res: dict[int, dict[tuple[str, str, str], Metrics]] = {}
        with ProcessPoolExecutor(max_workers=args.jobs) as pool:
            futs = [pool.submit(run_seed, sd, args.days, only) for sd in seeds]
            for fu in futs:
                sd, out, pre = fu.result()
                res[sd] = out
                for sc, v in pre.items():
                    prereq_counts[sc].append(v)
        return res

    results = collect()
    students = sorted({k[1] for k in results[seeds[0]]})
    names = sorted({k[2] for k in results[seeds[0]]}, key=lambda n: (n != args.candidate, n))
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
        f"\nPAIRED DIFFERENCE {args.candidate} - {versus}  (mean over seeds of per-seed mean over students; 95% bootstrap CI over seeds)"
    )
    print("on_time: + is better for nova; worst_late / signed_late / changes: - is better for nova")
    print(f"{'scenario':<12}" + "".join(f"{f:>30}" for f in FIELDS))
    for sc in [*scen, "overall"]:
        cols = []
        for f in FIELDS:
            diffs = []
            for sd in seeds:
                vals = [
                    _value(results[sd][(c, stu, args.candidate)], f) - _value(results[sd][(c, stu, versus)], f)
                    for c in (scen if sc == "overall" else [sc])
                    for stu in students
                ]
                diffs.append(_mean(vals))
            lo, hi = bootstrap_ci(diffs)
            cols.append(f"{_mean(diffs):+.3f} [{lo:+.3f}, {hi:+.3f}]")
        print(f"{sc:<12}" + "".join(f"{c:>30}" for c in cols))


if __name__ == "__main__":
    main()
