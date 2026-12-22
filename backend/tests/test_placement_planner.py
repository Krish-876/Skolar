"""Tests for nova.services.placement_planner (pure, deterministic scheduling)."""

from __future__ import annotations

import itertools
import random
import re
from collections import Counter
from dataclasses import replace
from datetime import date, timedelta
from pathlib import Path

import pytest

from nova.evals import simulate_planner as sim
from nova.services import placement_planner as pp
from nova.services.placement_planner import (
    CounterProgress,
    DayHistory,
    ExistingTask,
    PlannerConfig,
    PlannerInput,
    PlannerValidationError,
    Topic,
    estimate_capacity,
    estimate_pace,
    plan_placement,
    remaining_minutes,
    replan_missed,
)

MON = date(2027, 1, 4)  # a Monday


def d(n: int) -> date:
    return MON + timedelta(days=n)


def stated(mins: int = 100) -> dict[int, int]:
    return {w: mins for w in range(7)}


def T(
    id: str, est: int = 100, subject: str = "M", pre: tuple[str, ...] = (), dl: int | None = None, order: int = 0, **kw
):
    return Topic(
        id=id,
        subject=subject,
        est_minutes=est,
        prerequisites=pre,
        deadline=None if dl is None else d(dl),
        template_order=order,
        **kw,
    )


def run(topics, mins=100, tasks=(), history=(), cfg=None, today=MON):
    st = mins if isinstance(mins, dict) else stated(mins)
    return plan_placement(PlannerInput(topics, today, st, tuple(tasks), tuple(history)), cfg)


def minutes_by_day(plan):
    c: Counter[date] = Counter()
    for t in plan.generated():
        c[t.day] += t.minutes
    return c


# ---------------------------------------------------------------- rule 1 ----


def test_cycle_rejected():
    with pytest.raises(PlannerValidationError, match="cycle"):
        run([T("a", pre=("b",)), T("b", pre=("a",))])


def test_self_cycle_rejected():
    with pytest.raises(PlannerValidationError, match="cycle"):
        run([T("a", pre=("a",))])


def test_unknown_ids_rejected():
    with pytest.raises(PlannerValidationError, match="unknown prerequisite"):
        run([T("a", pre=("zzz",))])
    with pytest.raises(PlannerValidationError, match="unknown topic"):
        run([T("a")], tasks=[ExistingTask("x", "nope", d(0), 30)])
    with pytest.raises(PlannerValidationError, match="unknown topic"):
        run([T("a")], history=[DayHistory(d(-1), 30, 30, (CounterProgress("nope", 1),))])


def test_counter_done_over_total_rejected():
    with pytest.raises(PlannerValidationError, match="counter_done"):
        run([T("a", counter_done=11, counter_total=10)])


def test_out_of_syllabus_excluded_and_reported():
    p = run([T("a", in_syllabus=False), T("b", pre=("a",)), T("c")])
    assert p.excluded_topics == ("a",)
    assert p.blocked_by_excluded == (("b", "a"),)
    assert {t.topic_id for t in p.generated()} == {"b", "c"}  # b is not blocked by an unreachable prerequisite


# ---------------------------------------------------------------- rule 2 ----


def test_remaining_counter_uses_pace_and_fraction():
    t = T("a", 100, counter_done=3, counter_total=10)
    assert remaining_minutes(t, 1.5) == 105  # 100 * 1.5 * 0.7


def test_remaining_plain_subtracts_focus_with_session_floor():
    assert remaining_minutes(T("a", 100, focused_minutes=30), 1.0) == 70
    assert remaining_minutes(T("a", 100, focused_minutes=90), 1.0) == 25  # at least one session until done
    assert remaining_minutes(T("a", 100, focused_minutes=500), 1.0) == 25


def test_remaining_done_is_zero():
    assert remaining_minutes(T("a", 100, status="done"), 1.0) == 0
    assert remaining_minutes(T("a", 100, status="done", counter_done=2, counter_total=5), 1.0) == 0
    p = run([T("a", status="done")])
    assert p.tasks == ()


# ---------------------------------------------------------------- rule 3 ----


def test_pace_default_is_one():
    assert estimate_pace([T("a")]) == 1.0


def test_pace_ignores_untimed_work():
    # Done topics with no timer data must not read as infinitely fast.
    topics = [T(f"d{i}", 100, status="done", focused_minutes=0) for i in range(5)]
    assert estimate_pace(topics) == 1.0
    # Barely timed (< 50% of the estimate) is also ignored.
    assert estimate_pace([T("x", 100, status="done", focused_minutes=40)]) == 1.0


def test_pace_counter_coverage_uses_completed_fraction():
    # 50% done of a 200 estimate = 100 completed minutes; 60 timed covers >= 50%.
    t = T("c", 200, counter_done=5, counter_total=10, focused_minutes=60)
    cfg = PlannerConfig(pace_prior_minutes=0.0001)
    assert estimate_pace([t], cfg) == pytest.approx(0.6, abs=1e-3)


def test_pace_shrinks_toward_one_and_clamps():
    slow = [T("a", 100, status="done", focused_minutes=200)]
    assert 1.0 < estimate_pace(slow) < 2.0
    assert estimate_pace(slow) == pytest.approx((120 + 200) / (120 + 100))
    many = [T(f"d{i}", 600, status="done", focused_minutes=3000) for i in range(10)]
    assert estimate_pace(many) == 2.0
    quick = [T(f"q{i}", 600, status="done", focused_minutes=300) for i in range(30)]
    assert estimate_pace(quick) > 0.5
    ultra = [T(f"u{i}", 6000, status="done", focused_minutes=3000) for i in range(30)]
    assert estimate_pace(ultra) == pytest.approx(0.5, abs=0.02)


def test_pace_scales_remaining_work_in_plan():
    done = T("x", 100, status="done", focused_minutes=200)
    p = run([done, T("a", 100)], 1000)
    assert p.pace == pytest.approx(320 / 220)
    assert p.summaries["a"].remaining_minutes == pytest.approx(100 * p.pace, abs=1)


# ---------------------------------------------------------------- rule 4 ----


def test_capacity_defaults_to_stated():
    cap = estimate_capacity({0: 60}, [], [], 1.0)
    assert cap[0] == 60 and cap[1] == 0


def test_capacity_shrinks_toward_observed():
    hist = [DayHistory(d(-7), 100, 40, ())]  # a Monday, planned 100, did 40
    cap = estimate_capacity({0: 100}, hist, [], 1.0)
    assert 40 < cap[0] < 100
    assert cap[0] == pytest.approx((2 * 100 + 40) / 3)
    many = [DayHistory(d(-7 * k), 100, 40, ()) for k in range(1, 30)]
    assert estimate_capacity({0: 100}, many, [], 1.0)[0] < 45  # converges to observed


def test_capacity_ignores_days_with_nothing_planned():
    hist = [DayHistory(d(-7), 0, 0, ())]
    assert estimate_capacity({0: 100}, hist, [], 1.0)[0] == 100


def test_capacity_never_lowered_when_everything_planned_was_finished():
    hist = [DayHistory(d(-7), 30, 30, ())]  # finished the 30 planned; stated is 100
    assert estimate_capacity({0: 100}, hist, [], 1.0)[0] == 100
    hist2 = [DayHistory(d(-7), 30, 150, ())]
    assert estimate_capacity({0: 100}, hist2, [], 1.0)[0] > 100  # can still go up


def test_capacity_observed_is_max_of_focus_and_counter_minutes():
    t = T("a", 100, counter_done=0, counter_total=10)
    hist = [DayHistory(d(-7), 100, 10, (CounterProgress("a", 5),))]  # counter: 5/10 * 100 = 50 min
    cap = estimate_capacity({0: 100}, hist, [t], 1.0)
    assert cap[0] == pytest.approx((200 + 50) / 3)


def test_schedule_uses_full_estimated_capacity_not_85_percent():
    p = run([T("a", 1000)], 100)
    assert minutes_by_day(p)[d(0)] == 100
    assert p.idle_minutes == 0


def test_85_percent_only_decides_status_never_caps_minutes():
    p = run([T("a", 95, dl=0)], 100)
    assert minutes_by_day(p)[d(0)] == 95  # scheduled in full, on time
    assert p.summaries["a"].lateness_days == 0
    assert p.status == "at_risk"  # but it would not survive a 15% shortfall
    assert p.minutes_short_at_plan == 10 and p.minutes_short_at_full == 0


def test_finished_everything_planned_never_lowers_capacity():
    # Planned 40, finished it (even though little was timed): evidence capacity >= planned.
    base = {0: 100}
    done = [DayHistory(d(-7 * k), 40, 10, (), True) for k in range(1, 20)]
    assert estimate_capacity(base, done, [], 1.0)[0] >= 100
    no_flag = [DayHistory(d(-7 * k), 40, 10, ()) for k in range(1, 20)]
    assert estimate_capacity(base, no_flag, [], 1.0)[0] < 30
    # A censored day never drags down an estimate that earlier days raised.
    high = DayHistory(d(-14), 100, 190, ())
    low_done = DayHistory(d(-7), 40, 40, (), True)
    assert estimate_capacity(base, [high, low_done], [], 1.0)[0] >= estimate_capacity(base, [high], [], 1.0)[0]


def test_pocket_is_filled_with_a_shorter_session_instead_of_idling():
    topics = [T("a", 75, order=0), T("b", 100, order=1)]
    p = run(topics, 85)
    day0 = [(t.topic_id, t.minutes) for t in p.generated() if t.day == d(0)]
    assert day0 == [("a", 50), ("a", 25), ("b", 10)]
    assert p.idle_minutes == 0


# ---------------------------------------------------------------- rule 5 ----


def test_effective_deadline_is_min_over_dependents():
    topics = [T("a", dl=6, order=0), T("b", pre=("a",), dl=2, order=1), T("c", pre=("b",), dl=4, order=2)]
    p = run(topics)
    assert p.summaries["a"].effective_deadline == d(2)
    assert p.summaries["b"].effective_deadline == d(2)
    assert p.summaries["c"].effective_deadline == d(4)
    first = p.generated()[0]
    assert first.topic_id == "a" and first.reason["effective_deadline"] == d(2).isoformat()
    assert first.reason["deadline_from"] == "b"


def test_scheduled_by_own_deadline_then_depth_then_template():
    topics = [
        T("late", 50, dl=5, order=0),
        T("early", 50, dl=1, order=1),
        T("none", 50, order=2),
        T("tie_b", 50, dl=3, order=4),
        T("tie_a", 50, dl=3, order=3),
    ]
    p = run(topics, 1000)
    order = [t.topic_id for t in p.generated()]
    assert order == ["early", "tie_a", "tie_b", "late", "none"]


def test_prerequisite_depth_breaks_ties_before_template_order():
    topics = [T("child", 50, pre=("root",), dl=3, order=0), T("root", 50, dl=3, order=5)]
    order = [t.topic_id for t in run(topics, 1000).generated()]
    assert order == ["root", "child"]


def test_prerequisite_finishes_before_dependent_starts_next_session():
    topics = [T("b", 50, pre=("a",), dl=1, order=0), T("a", 100, dl=5, order=1)]
    seq = [(t.topic_id, t.day) for t in run(topics, 1000).generated()]
    first_b = next(i for i, x in enumerate(seq) if x[0] == "b")
    last_a = max(i for i, x in enumerate(seq) if x[0] == "a")
    assert last_a < first_b


# ---------------------------------------------------------------- rule 6 ----


def test_slack_in_minutes_with_backward_propagation():
    # 100 a day.  B (85 min) due day 1 -> cumulative 200.
    # A (50 min) is B's prerequisite: latest finish = 200 - 85 = 115; finishes at 50 -> slack 65.
    topics = [T("a", 50, dl=None, order=0), T("b", 85, pre=("a",), dl=1, order=1)]
    p = run(topics, 100)
    assert p.summaries["a"].slack_minutes == 65
    assert p.summaries["b"].slack_minutes == 200 - 135
    for t in p.generated():
        assert t.reason["slack_minutes"] == p.summaries[t.topic_id].slack_minutes


def test_slack_counts_minutes_not_dates_across_a_closed_weekend():
    mins = {0: 100, 1: 100, 2: 100, 3: 100, 4: 100, 5: 0, 6: 0}
    # Deadline Sunday (day 6): cumulative capacity is Mon-Fri = 5 * 100 whatever the date gap.
    p = run([T("a", 100, dl=6)], mins)
    assert p.summaries["a"].slack_minutes == 5 * 100 - 100


def test_negative_slack_when_deadline_cannot_be_met():
    p = run([T("a", 200, dl=0)], 100)
    assert p.summaries["a"].slack_minutes == 100 - 200


# ---------------------------------------------------------------- rule 7 ----


def test_sessions_between_25_and_50_except_final_piece():
    p = run([T("a", 130), T("b", 95, order=1), T("c", 80, order=2)], 200)
    for t in p.generated():
        assert t.minutes <= 50
        if not t.reason["final_piece"]:
            assert t.minutes >= 25
    per = Counter()
    for t in p.generated():
        per[t.topic_id] += t.minutes
    assert per == {"a": 130, "b": 95, "c": 80}


def test_short_day_uses_one_shorter_session():
    p = run([T("a", 200), T("b", 200, order=1)], {w: 24 for w in range(7)})  # 24 planned < 25
    day0 = [t for t in p.generated() if t.day == d(0)]
    assert [t.minutes for t in day0] == [24]


def test_days_below_ten_minutes_are_reported_and_get_no_session():
    p = run([T("a", 200)], {w: 9 for w in range(7)})  # 9 planned
    assert len(p.days_below_min) == 7 and all(m == 9 for _, m in p.days_below_min)
    assert p.generated() == []
    assert p.unscheduled_minutes["a"] == 200  # not dropped silently


def test_final_piece_may_be_shorter_than_a_session():
    p = run([T("a", 105)], 1000)
    # 105 -> 50, then 45 + 10 (avoids a 5-minute sliver by trimming the previous piece)
    assert [t.minutes for t in p.generated()] == [50, 45, 10]
    assert [t.reason["final_piece"] for t in p.generated()] == [False, False, True]


# --------------------------------------------------------------- rule 8 ----


def test_student_tasks_are_fixed_and_reduce_capacity():
    fixed = ExistingTask("s1", None, d(1), 40, student_created=True)
    p = run([T("a", 500)], 100, tasks=[fixed])
    kept = [t for t in p.tasks if t.fixed]
    assert [(t.task_id, t.day, t.minutes, t.student_created) for t in kept] == [("s1", d(1), 40, True)]
    assert minutes_by_day(p)[d(1)] == 100 - 40


def test_student_tasks_survive_even_when_overloaded():
    fixed = [ExistingTask(f"s{i}", None, d(0), 60, True) for i in range(3)]
    p = run([T("a", 100)], 100, tasks=fixed)
    assert {t.task_id for t in p.tasks if t.fixed} == {"s0", "s1", "s2"}
    assert d(0) in p.overloaded_fixed_days
    assert minutes_by_day(p)[d(0)] == 0


def test_linked_student_task_counts_towards_remaining_work():
    fixed = ExistingTask("s1", "a", d(2), 60, student_created=True)
    p = run([T("a", 100, dl=5)], 1000, tasks=[fixed])
    assert sum(t.minutes for t in p.generated()) == 40
    assert p.summaries["a"].completion == d(2)


def test_stale_student_task_is_kept_but_not_counted():
    stale = ExistingTask("s1", "a", d(-3), 60, student_created=True)
    p = run([T("a", 100)], 1000, tasks=[stale])
    assert sum(t.minutes for t in p.generated()) == 100
    assert any(t.task_id == "s1" for t in p.tasks)


def test_existing_nova_tasks_are_replanned_not_fixed():
    old = ExistingTask("n1", "a", d(3), 50)
    p = run([T("a", 100)], 1000, tasks=[old])
    assert all(not t.fixed for t in p.tasks)
    assert p.tasks_moved == 1  # re-planned from scratch: it now sits on day 0


# --------------------------------------------------------------- rule 9 ----


def test_status_on_track():
    p = run([T("a", 100, dl=3)], 100)
    assert (p.status, p.minutes_short, p.affected_topics) == ("on_track", 0, ())


def test_status_at_risk_met_at_full_but_not_at_85():
    p = run([T("a", 95, dl=0)], 100)  # 95 needed today: 85 planned, 100 available
    assert p.status == "at_risk"
    assert p.affected_topics == ("a",)
    assert p.minutes_short == 10
    assert p.minutes_short_at_full == 0


def test_status_infeasible_reports_shortfall_and_topics():
    p = run([T("a", 150, dl=0), T("b", 50, dl=30, order=1)], 100)
    assert p.status == "infeasible"
    assert p.affected_topics == ("a",)
    assert p.minutes_short == 50  # 150 due today, 100 available at full capacity
    assert sum(t.minutes for t in p.generated()) == 200  # all work is still planned, none dropped
    assert p.summaries["a"].lateness_days >= 1


def test_status_covers_work_beyond_the_horizon():
    p = run([T("a", 100 * 12, dl=10)], 100)  # 1200 min by day 10: 1100 available at 100%
    assert p.status == "infeasible"
    assert p.minutes_short == 100


def test_never_drop_work_silently():
    p = run([T("a", 100, dl=0)], {w: 0 for w in range(7)})
    assert p.status == "infeasible"
    assert p.unscheduled_minutes == {"a": 100}
    assert p.minutes_short == 100


def test_dependent_deadline_is_inherited_by_prerequisite():
    p = run([T("a", 100, order=0), T("b", 100, pre=("a",), dl=0, order=1)], 100)
    assert p.status == "infeasible"
    assert p.affected_topics == ("b",)  # at 100% the prerequisite fits in day 0, its dependent does not
    assert p.minutes_short == 100
    assert p.summaries["a"].effective_deadline == d(0)  # inherited from b


# -------------------------------------------------------------- rule 10 ----


def test_replan_keeps_todays_tasks_and_moves_missed_work():
    tasks = [
        ExistingTask("t_today", "a", d(0), 30),
        ExistingTask("t_missed", "b", d(-1), 50),
        ExistingTask("t_future", "a", d(2), 40),
    ]
    topics = [T("a", 100, dl=6), T("b", 50, dl=2, order=1)]
    r = replan_missed(PlannerInput(topics, d(0), stated(100), tuple(tasks)))
    fixed = [(t.task_id, t.day, t.minutes) for t in r.tasks if t.fixed]
    assert fixed == [("t_today", d(0), 30)]
    assert sum(t.minutes for t in r.generated() if t.topic_id == "b") == 50
    assert sum(t.minutes for t in r.generated() if t.topic_id == "a") == 70  # 100 - 30 kept today
    assert r.tasks_moved >= 1  # the missed task changed day
    plain = plan_placement(PlannerInput(topics, d(0), stated(100), tuple(tasks)))
    assert all(not t.fixed for t in plain.tasks)


def test_replan_reports_unchanged_tasks_as_not_moved():
    topics = [T("a", 100, dl=6)]
    first = run(topics, 100)
    existing = [ExistingTask(f"n{i}", t.topic_id, t.day, t.minutes) for i, t in enumerate(first.generated())]
    again = plan_placement(PlannerInput(topics, MON, stated(100), tuple(existing)))
    assert again.tasks_moved == 0


def test_dropped_task_ids_for_finished_topics():
    p = run([T("a", status="done")], 100, tasks=[ExistingTask("n1", "a", d(1), 30)])
    assert p.dropped_task_ids == ("n1",)


# -------------------------------------------------------------- rule 11 ----


def test_every_task_has_machine_readable_reason():
    topics = [T("a", 60, dl=3, order=0), T("b", 60, pre=("a",), dl=5, order=1)]
    p = run(topics, 100, tasks=[ExistingTask("s", None, d(1), 20, True)])
    keys = {"kind", "effective_deadline", "deadline_from", "slack_minutes", "unlocks", "piece_minutes", "final_piece"}
    for t in p.tasks:
        assert keys <= set(t.reason)
    a = next(t for t in p.generated() if t.topic_id == "a")
    assert a.reason["unlocks"] == ["b"]
    assert a.reason["effective_deadline"] == d(3).isoformat()
    assert isinstance(a.reason["slack_minutes"], int)


# ------------------------------------------------------------ determinism ----


def test_deterministic_and_input_order_independent():
    rng = random.Random(3)  # noqa: S311 - seeded so the test is reproducible
    topics = [
        T(f"t{i}", rng.choice([50, 75, 100]), rng.choice("MPC"), dl=rng.choice([None, 2, 5, 9]), order=i)
        for i in range(8)
    ]
    a = run(topics, 120)
    b = run(topics, 120)
    c = run(list(reversed(topics)), 120)
    assert a == b
    assert a.tasks == c.tasks and a.status == c.status


def test_module_never_reads_the_clock_or_io():
    src = Path(pp.__file__).read_text(encoding="utf-8")
    assert not re.search(r"today\(\)|datetime\.now|time\.time|import (requests|httpx|supabase|random)", src)


# ------------------------------------------------------- brute-force check ----


def _brute_best_lateness(sizes, pre, deadlines, caps):
    """Best achievable SIGNED worst lateness (days) over all prerequisite-respecting orders."""
    ids = list(sizes)

    def valid(order):
        pos = {t: i for i, t in enumerate(order)}
        return all(pos[p] < pos[t] for t in ids for p in pre[t])

    best = None
    for order in itertools.permutations(ids):
        if not valid(order):
            continue
        cum = 0
        worst = None
        for t in order:
            cum += sizes[t]
            total, day = 0, 0
            while True:
                total += caps[day % 7]
                if total >= cum:
                    break
                day += 1
            if deadlines[t] is not None:
                late = day - deadlines[t]
                worst = late if worst is None else max(worst, late)
        if worst is not None:
            best = worst if best is None else min(best, worst)
    return best


def _random_small_case(seed):
    """Small random case.  Deadlines are consistent (a prerequisite never has a later or
    missing deadline when its dependent has one), the regime where plain EDF is optimal."""
    rng = random.Random(seed)  # noqa: S311 - seeded so the cases are reproducible
    n = rng.randint(2, 5)
    ids = [f"t{i}" for i in range(n)]
    sizes = {t: rng.choice([25, 50, 75, 100, 150]) for t in ids}
    pre = {t: tuple(p for p in ids[:i] if rng.random() < 0.35) for i, t in enumerate(ids)}
    deadlines = {t: (rng.randint(0, 6) if rng.random() < 0.8 else None) for t in ids}
    for t in reversed(ids):  # push each dependent's deadline down to its prerequisites
        for p in pre[t]:
            if deadlines[t] is not None and (deadlines[p] is None or deadlines[p] > deadlines[t]):
                deadlines[p] = deadlines[t]
    caps = [rng.choice([25, 50, 75, 100]) for _ in range(7)]
    # Shuffle template order so it carries no hidden information.
    order = list(range(n))
    rng.shuffle(order)
    topics = [
        Topic(t, "M", sizes[t], pre[t], None if deadlines[t] is None else d(deadlines[t]), order[i])
        for i, t in enumerate(ids)
    ]
    return topics, sizes, pre, deadlines, caps


# ---------------------------------------- scheduling vs learned capacity ----


def _slow_mondays(n: int = 10) -> list[DayHistory]:
    # Planned 100, only 20 minutes done and not everything finished: a low learned Monday.
    return [DayHistory(d(-7 * k), 100, 20, ()) for k in range(1, n + 1)]


def test_scheduling_uses_stated_minutes_even_when_history_says_less():
    p = run([T("a", 1000)], 100, history=_slow_mondays())
    assert p.capacity[0] < 40  # learned estimate is low ...
    assert minutes_by_day(p)[d(0)] == 100  # ... but the schedule still uses the stated 100
    assert p.scheduled_capacity[0] == 100


def test_learned_capacity_drives_status_and_warnings_only():
    p = run([T("a", 100, dl=0)], 100, history=_slow_mondays())
    assert p.summaries["a"].lateness_days == 0  # the stated-minutes schedule meets it
    assert p.status == "infeasible"  # but the learned pace says it will not be met
    assert p.minutes_short > 0 and p.affected_topics == ("a",)
    assert {"code": "above_usual_pace", "day": d(0).isoformat()}.items() <= p.warnings[0].items()
    assert p.warnings[0]["planned_minutes"] == 100 and p.warnings[0]["usual_minutes"] < 40


def test_no_warning_or_status_change_without_history():
    p = run([T("a", 100, dl=1)], 100)
    assert p.status == "on_track" and p.warnings == ()


def test_finished_all_planned_changes_status_inputs_not_the_schedule():
    slow = _slow_mondays()
    done = [replace(h, finished_all_planned=True) for h in slow]
    a = run([T("a", 1000)], 100, history=slow)
    b = run([T("a", 1000)], 100, history=done)
    assert minutes_by_day(a) == minutes_by_day(b)  # schedule identical
    assert b.capacity[0] >= 100 > a.capacity[0]  # estimate (status/warnings) differs


# ------------------------------------- signed lateness, candidates, stability ----


def test_signed_worst_lateness_negative_means_days_to_spare():
    spare = run([T("a", 100, dl=5)], 100)
    exact = run([T("a", 100, dl=0)], 100)
    late = run([T("a", 200, dl=0)], 100)
    assert (spare.worst_lateness_days, exact.worst_lateness_days, late.worst_lateness_days) == (-5, 0, 1)
    assert spare.missed_deadlines == exact.missed_deadlines == 0 and late.missed_deadlines == 1
    assert run([T("a", 100)], 100).worst_lateness_days is None  # no deadline at all


@pytest.mark.parametrize("seed", range(120))
def test_edf_signed_worst_lateness_is_optimal_vs_brute_force(seed):
    topics, sizes, pre, deadlines, caps = _random_small_case(seed)
    cfg = PlannerConfig(max_projection_days=60)
    plan = plan_placement(PlannerInput(topics, MON, {w: caps[w] for w in range(7)}), cfg)
    assert not plan.unscheduled_minutes
    best = _brute_best_lateness(sizes, pre, deadlines, caps)
    assert plan.worst_lateness_days == best  # signed, None when there is no deadline
    if best is not None:
        achieved = max([0] + [x.lateness_days for x in plan.summaries.values()])
        assert achieved == max(0, best)


def test_known_limitation_prerequisite_without_own_deadline_is_scheduled_late():
    # Own-deadline EDF: the root has no deadline of its own, so the filler with one goes first
    # and the root's dependent misses a deadline it could have met.  Documented trade-off.
    topics = [
        T("root", 100, order=0),
        T("child", 100, pre=("root",), dl=1, order=1),
        T("filler", 100, dl=5, order=2),
    ]
    p = run(topics, 100)
    assert [t.topic_id for t in p.generated()][0] == "filler"
    assert p.missed_deadlines >= 1 and p.summaries["child"].lateness_days >= 1
    assert p.summaries["root"].effective_deadline == d(1)  # still reported for reasons/slack/status


# ------------------------------------------------------ date-consistency warnings ----


def _date_warnings(plan):
    return [w for w in plan.warnings if w["code"].startswith("prerequisite_")]


def test_warns_when_a_needed_prerequisite_has_no_deadline():
    topics = [T("root", 50, order=0), T("mid", 50, pre=("root",), order=1), T("leaf", 50, pre=("mid",), dl=3, order=2)]
    w = _date_warnings(run(topics, 100))
    assert [(x["code"], x["prerequisite"], x["dependent"]) for x in w] == [
        ("prerequisite_missing_deadline", "root", "leaf"),  # indirect: root -> mid -> leaf
        ("prerequisite_missing_deadline", "mid", "leaf"),
    ]
    assert w[0]["prerequisite_deadline"] is None and w[0]["dependent_deadline"] == d(3).isoformat()


def test_warns_when_a_prerequisite_deadline_is_after_its_dependent():
    topics = [T("a", 50, dl=5, order=0), T("b", 50, pre=("a",), dl=2, order=1)]
    w = _date_warnings(run(topics, 100))
    assert w == [
        {
            "code": "prerequisite_deadline_too_late",
            "prerequisite": "a",
            "dependent": "b",
            "prerequisite_deadline": d(5).isoformat(),
            "dependent_deadline": d(2).isoformat(),
        }
    ]


def test_reports_the_dependent_with_the_earliest_deadline():
    topics = [
        T("r", 50, dl=9, order=0),
        T("x", 50, pre=("r",), dl=6, order=1),
        T("y", 50, pre=("r",), dl=3, order=2),
    ]
    assert [w["dependent"] for w in _date_warnings(run(topics, 100))] == ["y"]


def test_no_date_warnings_when_dates_are_consistent():
    topics = [
        T("a", 50, dl=2, order=0),
        T("b", 50, pre=("a",), dl=2, order=1),  # same day is consistent
        T("c", 50, pre=("b",), dl=5, order=2),
        T("free", 50, order=3),  # no deadline and nobody with a deadline depends on it
        T("tail", 50, order=4),
        T("tail2", 50, pre=("tail",), order=5),  # chain with no deadlines anywhere
    ]
    assert _date_warnings(run(topics, 100)) == []


def test_date_warnings_ignore_finished_work_and_never_change_the_order():
    done = [T("a", 50, status="done", order=0), T("b", 50, pre=("a",), dl=1, order=1)]
    assert _date_warnings(run(done, 100)) == []
    bad = [T("root", 100, order=0), T("child", 100, pre=("root",), dl=1, order=1), T("f", 100, dl=5, order=2)]
    consistent = [replace(t, deadline=d(1)) if t.id == "root" else t for t in bad]
    assert _date_warnings(run(bad, 100)) and not _date_warnings(run(consistent, 100))
    # Same own-deadline EDF order is used either way for topics that have deadlines.
    assert [t.topic_id for t in run(bad, 100).generated()][0] == "f"


# ================================================= review fixes (PR #155) ====
# Planner ------------------------------------------------------------------


def test_fixed_topics_wait_for_their_whole_prerequisite_chain():
    # A is open work.  B and C are fully covered by the student's tasks on day 0, but neither
    # is complete before A is, so D (which needs C) must not start before A is done.
    topics = [
        T("A", 200, dl=3, order=0),
        T("B", 50, pre=("A",), dl=3, order=1),
        T("C", 50, pre=("B",), dl=3, order=2),
        T("D", 50, pre=("C",), dl=1, order=3),
    ]
    fixed = [ExistingTask("sb", "B", d(0), 50, True), ExistingTask("sc", "C", d(0), 50, True)]
    p = run(topics, 150, tasks=fixed)
    a_done = p.summaries["A"].completion
    assert a_done == d(1)
    assert p.summaries["B"].completion == a_done and p.summaries["C"].completion == a_done
    assert min(t.day for t in p.generated() if t.topic_id == "D") >= a_done


def test_extra_fixed_tasks_use_capacity_but_never_delay_dependents():
    topics = [T("A", 50, order=0), T("B", 50, pre=("A",), dl=3, order=1), T("F", 2000, order=2)]
    # Given out of date order on purpose: the early task covers A, the late one is extra.
    tasks = [ExistingTask("late", "A", d(4), 30, True), ExistingTask("early", "A", d(1), 50, True)]
    p = run(topics, 100, tasks=tasks)
    assert p.summaries["A"].completion == d(1)
    assert {t.day for t in p.generated() if t.topic_id == "B"} == {d(1)}
    assert minutes_by_day(p)[d(4)] == 100 - 30  # the extra task still uses its capacity


def test_fixed_minutes_beyond_a_days_capacity_do_not_count_for_status():
    p = run([T("a", 150, dl=0)], 100, tasks=[ExistingTask("s1", "a", d(0), 150, True)])
    assert [(t.task_id, t.day, t.minutes) for t in p.tasks] == [("s1", d(0), 150)]  # kept, never duplicated
    assert p.generated() == [] and p.unscheduled_minutes == {}
    assert p.status == "infeasible"  # only 100 of the 150 minutes fit in the day
    assert p.minutes_short == 50 and p.affected_topics == ("a",)


def test_fixed_minutes_after_the_deadline_count_in_minutes_short():
    p = run([T("a", 100, dl=0)], 100, tasks=[ExistingTask("s1", "a", d(3), 100, True)])
    assert p.status == "infeasible" and p.affected_topics == ("a",)
    assert p.minutes_short == 100


def test_late_fixed_minutes_are_counted_once_even_with_extra_tasks():
    tasks = [ExistingTask("s1", "a", d(3), 100, True), ExistingTask("s2", "a", d(5), 50, True)]
    p = run([T("a", 100, dl=1)], 100, tasks=tasks)
    assert p.generated() == [] and p.minutes_short == 100  # not 150: s2 is extra


def test_only_the_late_part_of_the_fixed_cover_counts():
    tasks = [ExistingTask("s1", "a", d(0), 40, True), ExistingTask("s2", "a", d(3), 60, True)]
    p = run([T("a", 100, dl=0)], 100, tasks=tasks)
    assert p.minutes_short == 60


def test_there_is_no_subject_limit():
    p = run([T("m", 400, "M", dl=20, order=0), T("p", 400, "P", dl=20, order=1)], 100)
    assert {(t.topic_id, t.minutes) for t in p.generated() if t.day == d(0)} == {("m", 50)}
    assert minutes_by_day(p)[d(0)] == 100


@pytest.mark.parametrize(
    "name",
    [
        "subject_cap",
        "schedule_capacity",
        "schedule_fraction",
        "learn_capacity",
        "learn_pace",
        "pocket_sessions",
        "finished_all_censors",
    ],
)
def test_ablation_only_settings_are_gone(name):
    assert not hasattr(PlannerConfig(), name)


# Simulation -----------------------------------------------------------------


class _Stub(sim.Method):
    """Plans whatever ``fn(today)`` says, ignoring everything else."""

    def __init__(self, name, fn):
        self.name = name
        self.fn = fn

    def plan(self, view, today, stated, pending, hist, *rest):
        return self.fn(today)


def _student(speed=1.0, real=None, days=14):
    return sim.Student("s", {w: 90 for w in range(7)}, real if real is not None else [90] * days, speed)


def test_a_session_is_done_when_its_topic_finishes():
    prog = sim.Progress()
    res = sim.execute_day(_student(0.5), {"t": Topic("t", "M", 100)}, prog, 0, [("t", sim.START, 100)])
    assert "t" in prog.done  # at speed 0.5 the 100-minute session needed only 50 minutes
    assert res.done_pieces == {0} and res.finished_all


def test_an_unfinished_topic_is_never_on_time():
    cur = sim.Curriculum([Topic("t", "M", 60, deadline=sim.START + timedelta(days=100))])
    m = sim.run_one(_Stub("idle", lambda today: []), _student(days=10), cur, 10)
    assert (m.with_deadline, m.on_time) == (1, 0)


def test_missed_sessions_count_the_same_for_every_method():
    cur = sim.Curriculum([Topic("t", "M", 60)])
    nobody_home = _student(real=[0] * 5)
    one = lambda today: [("t", today, 30)]  # noqa: E731
    a = sim.run_one(_Stub("roll_to_today", one), nobody_home, cur, 5).changes
    b = sim.run_one(_Stub("edf", one), nobody_home, cur, 5).changes
    assert a == b == 4


def test_the_removed_methods_are_gone():
    assert [m.name for m in sim.make_methods()] == ["nova", "template", "roll_to_today", "edf", "effective_edf"]
    assert not hasattr(sim, "rank_moore_hodgson")


_QUICK = ["--seed-from", "1", "--seed-to", "1", "--days", "3", "--jobs", "1"]


@pytest.mark.parametrize(
    "argv",
    [
        [*_QUICK, "--only", "edf", "--candidate", "nova"],  # candidate not among the methods run
        [*_QUICK, "--only", "edf", "nova", "--versus", "template"],  # versus not among them
        [*_QUICK, "--only", "edf", "template"],  # default candidate (nova) not among them
        [*_QUICK, "--only", "nope"],
        [*_QUICK, "--candidate", "nope"],
        [*_QUICK, "--versus", "nope"],
        [*_QUICK, "--candidate", "edf", "--versus", "edf"],
        ["--seed-from", "5", "--seed-to", "4"],
    ],
)
def test_bad_command_line_combinations_are_rejected_before_running(argv):
    with pytest.raises(SystemExit):
        sim.main(argv)


@pytest.mark.parametrize("scenario", [n for n, _ in sim.SCENARIOS])
def test_own_task_student_creates_early_late_extra_and_overloaded_tasks(scenario):
    cur = dict(sim.SCENARIOS)[scenario](random.Random(5))  # noqa: S311 - seeded so the test is reproducible
    by_id = {t.id: t for t in cur.topics}
    own = sim.own_tasks(cur)
    early = [x for x in own if by_id[x[0]].deadline and (by_id[x[0]].deadline - x[1]).days >= 5]
    late = [x for x in own if by_id[x[0]].deadline and x[1] > by_id[x[0]].deadline]
    per_topic: Counter[str] = Counter()
    per_day: Counter[date] = Counter()
    for tid, day, minutes in own:
        per_topic[tid] += minutes
        per_day[day] += minutes
    assert early and late
    assert any(m > by_id[tid].est_minutes for tid, m in per_topic.items())  # extra
    assert any(m > 90 for m in per_day.values())  # more than the 90 stated minutes of the day
    assert "own_tasks" in {s.name for s in sim.make_students(random.Random(1), 10)}  # noqa: S311 - seeded, reproducible


def test_every_method_leaves_the_students_own_tasks_alone():
    topic = Topic("t", "M", 100, deadline=sim.START + timedelta(days=3))
    view = sim.Progress().topic_view([topic], _student())
    own = [("t", sim.START + timedelta(days=1), 100)]  # covers the whole topic
    for method in sim.make_methods():
        assert method.plan(view, sim.START, {w: 90 for w in range(7)}, [], [], own) == [], method.name


def test_the_own_task_student_runs_for_every_scenario():
    _, out, _ = sim.run_seed(1, 10, None)
    assert {sc for sc, stu, _ in out if stu == "own_tasks"} == {n for n, _ in sim.SCENARIOS}
