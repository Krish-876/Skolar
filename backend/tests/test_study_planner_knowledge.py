"""Knowledge levels in the weekly planner: interview-stage topics wait for their foundations.

No network, no keys. Reuses the helpers and the filter-ignoring fake client of
test_study_planner_service.py.
"""

from __future__ import annotations

import json
from datetime import timedelta
from pathlib import Path
from typing import Any

import pytest

from nova.services import study_planner_service as sps
from nova.services.study_planner_service import RawPlanData, choose_topics, load_plan_data
from tests.planner_null_stage_scenarios import null_stage_scenarios
from tests.test_study_planner_service import (
    ME,
    OTHER,
    OTHER_CAMPUS,
    SUBJ,
    TODAY,
    FakeSupabase,
    all_tasks,
    build,
    call,
    profile,
    raw,
    task,
    topic,
    uid,
    world,
)

GOLDEN = Path(__file__).parent / "fixtures" / "planner_null_stage_golden.json"
I1, I2, F1, F2 = uid(70001), uid(70002), uid(70011), uid(70012)


def _track(name: str, paused: bool = False) -> dict:
    return {"user_id": ME, "track": name, "started_on": (TODAY - timedelta(days=3)).isoformat(),
            "paused_at": "2026-12-01T00:00:00+00:00" if paused else None}


def staged(stage: str | None, **kw: Any) -> dict:
    return {**topic(**kw), "stage": stage}


def interview(tid: str = I1, prereqs: tuple[str, ...] = (), track: str | None = "os", **kw: Any) -> dict:
    return staged("interview", tid=tid, scope="base", subject=None if track else SUBJ, track=track,
                  name=kw.pop("name", "OS interview questions"), est=90, prereqs=prereqs, **kw)


def foundation(tid: str = F1, track: str | None = "os", **kw: Any) -> dict:
    kw.setdefault("scope", "base")
    return staged("foundation", tid=tid, subject=None if track else kw.pop("subject", SUBJ), track=track,
                  name=kw.pop("name", "Processes and threads"), est=kw.pop("est", 120), **kw)


def level(track: str, lvl: str, user: str = ME) -> dict:
    return {"user_id": user, "track": track, "level": lvl}


def plan_raw(topics, knowledge=(), prereq_topics: list | None = None, tracks=None, **kw) -> RawPlanData:
    r = raw(topics, prof=profile(tracks=[_track("os")] if tracks is None else tracks), **kw)
    r.knowledge = list(knowledge)
    r.prereq_topics = list(prereq_topics or [])
    return r


def picked(r: RawPlanData) -> dict:
    return {t.id: t for t in choose_topics(r, ME, TODAY).topics}


def gaps(r: RawPlanData) -> list[dict]:
    return choose_topics(r, ME, TODAY).knowledge_gaps


# --------------------------------------------------------------------------- #
# NULL stage: identical to the planner before knowledge levels
# --------------------------------------------------------------------------- #


def _without_gaps(body: dict) -> dict:
    out = dict(body)
    assert out.pop("knowledge_gaps") == []
    out.pop("start_by")  # added later, beside the plan; the plan itself must stay identical
    return json.loads(json.dumps(out, sort_keys=True, default=str))


@pytest.mark.parametrize("name", sorted(null_stage_scenarios()))
def test_null_stage_output_is_identical_to_before(name):
    golden = json.loads(GOLDEN.read_text(encoding="utf-8"))
    assert _without_gaps(build(null_stage_scenarios()[name]).as_response()) == golden[name]


@pytest.mark.parametrize("name", sorted(null_stage_scenarios()))
def test_null_stage_ignores_levels(name):
    """Explicit stage NULL on every topic and levels for every track still give the same plan."""
    golden = json.loads(GOLDEN.read_text(encoding="utf-8"))
    r = null_stage_scenarios()[name]
    r.topics = [{**t, "stage": None} for t in r.topics]
    r.knowledge = [level(tr, "not_started") for tr in ("dsa", "web", "ml")]
    assert _without_gaps(build(r).as_response()) == golden[name]


def test_null_stage_load_still_runs_five_queries():
    db = world([topic(est=90), {**topic(est=60), "stage": None}])
    call(db)
    assert db.queries() == 5
    assert ("student_knowledge", "select") not in db.log


# --------------------------------------------------------------------------- #
# Levels, with no foundation listed
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize(
    ("knowledge", "held_reason"),
    [
        ([], "level_unknown"),
        ([level("os", "not_started")], "level_not_started"),
        ([level("os", "learning")], None),
        ([level("os", "comfortable")], None),
    ],
)
def test_levels_without_foundations(knowledge, held_reason):
    r = plan_raw([interview()], knowledge)
    if held_reason is None:
        assert I1 in picked(r)
        assert gaps(r) == []
    else:
        assert I1 not in picked(r)
        [gap] = gaps(r)
        expected_level = knowledge[0]["level"] if knowledge else "unknown"
        assert gap["track"] == "os" and gap["level"] == expected_level
        assert gap["held_topics"] == [{"id": I1, "name": "OS interview questions", "reason": held_reason}]
        assert gap["missing_foundations"] == [] and gap["foundation_minutes"] is None


def test_other_students_level_is_ignored():
    r = plan_raw([interview()], [level("os", "comfortable", user=OTHER)])
    assert I1 not in picked(r)
    assert gaps(r)[0]["level"] == "unknown"


def test_unknown_level_value_counts_as_unknown():
    r = plan_raw([interview()], [level("os", "expert")])
    assert I1 not in picked(r)
    assert gaps(r)[0]["level"] == "unknown"


def test_interview_topic_without_a_track_has_no_level():
    r = plan_raw([interview(track=None)], [level("os", "comfortable")])
    assert I1 not in picked(r)
    assert gaps(r)[0]["track"] is None and gaps(r)[0]["level"] == "unknown"


# --------------------------------------------------------------------------- #
# Foundations
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize("lvl", [None, "not_started", "learning"])
def test_unfinished_foundation_is_planned_and_holds_the_interview_topic(lvl):
    r = plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", lvl)] if lvl else [])
    chosen = picked(r)
    assert F1 in chosen and I1 not in chosen
    [gap] = gaps(r)
    assert gap["held_topics"][0]["reason"] == "foundations_not_done"
    assert gap["missing_foundations"] == [
        {"id": F1, "name": "Processes and threads", "status": "todo", "minutes": 120, "in_plan": True}
    ]
    assert gap["foundation_minutes"] == 120 and gap["foundation_minutes_complete"] is True


def test_comfortable_unlocks_but_does_not_mark_foundations_done():
    r = plan_raw([interview(prereqs=(F1,)), foundation(progress={"status": "in_progress"})],
                 [level("os", "comfortable")])
    chosen = picked(r)
    assert I1 in chosen and F1 in chosen  # the foundation stays in the plan
    assert chosen[I1].prereqs == ()  # ... but the interview topic does not wait for it
    [gap] = gaps(r)
    assert gap["level"] == "comfortable" and gap["held_topics"] == []
    assert gap["missing_foundations"][0]["status"] == "in_progress"


@pytest.mark.parametrize("lvl", [None, "not_started", "learning", "comfortable"])
def test_done_foundation_releases_the_interview_topic(lvl):
    r = plan_raw([interview(prereqs=(F1,)), foundation(progress={"status": "done"})],
                 [level("os", lvl)] if lvl else [])
    chosen = picked(r)
    assert I1 in chosen and F1 not in chosen
    assert gaps(r) == []


def test_other_students_done_progress_does_not_count():
    f = foundation()
    f["study_progress"] = [{"user_id": OTHER, "status": "done", "counter_done": 0, "target_date": None}]
    r = plan_raw([interview(prereqs=(F1,)), f], [level("os", "learning")])
    assert I1 not in picked(r)


def test_skipped_foundation_is_not_met():
    r = plan_raw([interview(prereqs=(F1,)), foundation(progress={"status": "skipped"})], [level("os", "learning")])
    assert I1 not in picked(r) and F1 not in picked(r)
    assert gaps(r)[0]["missing_foundations"][0]["status"] == "skipped"


def test_skipped_foundation_with_comfortable_is_reported_but_not_held():
    r = plan_raw([interview(prereqs=(F1,)), foundation(progress={"status": "skipped"})], [level("os", "comfortable")])
    assert I1 in picked(r)
    [gap] = gaps(r)
    assert gap["held_topics"] == [] and gap["missing_foundations"][0]["status"] == "skipped"


def test_foundation_of_a_subject_not_enrolled():
    f = foundation(track=None, subject=uid(29))  # not one of the student's subjects
    r = plan_raw([interview(prereqs=(F1,))], [level("os", "learning")], prereq_topics=[f])
    assert I1 not in picked(r)
    assert gaps(r)[0]["missing_foundations"][0]["status"] == "not_enrolled"


def test_foundation_of_a_subject_not_enrolled_but_done_is_met():
    f = foundation(track=None, subject=uid(29), progress={"status": "done"})
    r = plan_raw([interview(prereqs=(F1,))], [level("os", "learning")], prereq_topics=[f])
    assert I1 in picked(r) and gaps(r) == []


def test_unreadable_foundation_is_not_met_and_reveals_nothing():
    f = foundation(track=None, scope="college", campus=OTHER_CAMPUS, name="Secret other-campus topic")
    r = plan_raw([interview(prereqs=(F1,))], [level("os", "learning")], prereq_topics=[f])
    assert I1 not in picked(r)
    [missing] = gaps(r)[0]["missing_foundations"]
    assert missing == {"id": F1, "name": None, "status": "unavailable", "minutes": None, "in_plan": False}
    assert gaps(r)[0]["foundation_minutes"] is None
    assert "Secret" not in json.dumps(gaps(r))


def test_inactive_foundation_is_not_met_and_reveals_nothing():
    f = foundation(active=False, name="Retired topic", est=75)
    r = plan_raw([interview(prereqs=(F1,))], [level("os", "learning")], prereq_topics=[f])
    assert I1 not in picked(r)
    [missing] = gaps(r)[0]["missing_foundations"]
    assert missing == {"id": F1, "name": None, "status": "unavailable", "minutes": None, "in_plan": False}
    assert "Retired" not in json.dumps(gaps(r))


@pytest.mark.parametrize("hidden", [
    {"active": False},
    {"track": None, "scope": "college", "campus": OTHER_CAMPUS},
    {"active": False, "track": None, "scope": "college", "campus": OTHER_CAMPUS},
])
@pytest.mark.parametrize("lvl", ["learning", "comfortable"])
def test_inactive_and_unreadable_report_the_same_and_hold_as_before(hidden, lvl):
    r = plan_raw([interview(prereqs=(F1,))], [level("os", lvl)], prereq_topics=[foundation(**hidden)])
    assert (I1 in picked(r)) is (lvl == "comfortable")  # the hold decision does not change
    [missing] = gaps(r)[0]["missing_foundations"]
    assert missing == {"id": F1, "name": None, "status": "unavailable", "minutes": None, "in_plan": False}


@pytest.mark.parametrize("hidden", [{"active": False}, {"track": None, "scope": "college", "campus": OTHER_CAMPUS}])
def test_inactive_or_unreadable_but_done_is_still_met(hidden):
    f = foundation(progress={"status": "done"}, **hidden)
    r = plan_raw([interview(prereqs=(F1,))], [level("os", "learning")], prereq_topics=[f])
    assert I1 in picked(r) and gaps(r) == []


def test_non_foundation_prerequisites_keep_the_old_rule():
    other = staged(None, tid=F2, scope="base", progress={"status": "skipped"})
    r = plan_raw([interview(prereqs=(F2,)), other], [level("os", "learning")])
    assert I1 in picked(r)  # a skipped NULL-stage prerequisite still counts as met
    assert picked(r)[I1].prereqs == ()


@pytest.mark.parametrize(("paused", "status"), [(True, "track_paused"), (False, "track_not_started")])
def test_foundations_of_a_paused_or_unstarted_track_are_reported_never_planned(paused, status):
    tracks = [_track("os"), _track("basics", paused=True)] if paused else [_track("os")]
    f = foundation(track="basics")
    r = plan_raw([interview(prereqs=(F1,)), f], [level("os", "learning")], tracks=tracks)
    chosen = picked(r)
    assert F1 not in chosen and I1 not in chosen
    [missing] = gaps(r)[0]["missing_foundations"]
    assert missing["status"] == status and missing["in_plan"] is False and missing["minutes"] == 120


def test_foundation_in_a_paused_track_but_done_is_met():
    tracks = [_track("os"), _track("basics", paused=True)]
    r = plan_raw([interview(prereqs=(F1,)), foundation(track="basics", progress={"status": "done"})],
                 [level("os", "learning")], tracks=tracks)
    assert I1 in picked(r)


def test_interview_topics_of_a_paused_track_stay_out_as_before():
    r = plan_raw([interview()], [level("os", "comfortable")], tracks=[_track("os", paused=True)])
    assert picked(r) == {} and gaps(r) == []


def test_gap_totals_known_minutes_and_flags_unknown_ones():
    hidden = foundation(tid=F2, track=None, scope="college", campus=OTHER_CAMPUS)
    r = plan_raw([interview(prereqs=(F1, F2)), foundation(est=200)], [level("os", "learning")],
                 prereq_topics=[hidden])
    [gap] = gaps(r)
    assert gap["foundation_minutes"] == 200 and gap["foundation_minutes_complete"] is False
    assert [m["id"] for m in gap["missing_foundations"]] == [F1, F2]  # named first, unreadable last


# --------------------------------------------------------------------------- #
# The week plan
# --------------------------------------------------------------------------- #


def test_held_topic_is_not_planned_and_is_reported_in_the_response():
    r = plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")])
    body = build(r).as_response()
    titles = {t["title"] for t in all_tasks(build(r))}
    assert "Processes and threads" in titles and "OS interview questions" not in titles
    assert body["knowledge_gaps"][0]["held_topics"][0]["id"] == I1


def test_everything_held_gives_needs_topics_with_the_gap():
    body = build(plan_raw([interview()])).as_response()
    assert body["status"] == "needs_topics"
    assert body["knowledge_gaps"][0]["held_topics"][0]["reason"] == "level_unknown"


def test_needs_hours_still_reports_gaps():
    body = build(plan_raw([interview()], config=[])).as_response()
    assert body["status"] == "needs_hours" and body["knowledge_gaps"]


def test_comfortable_interview_topic_is_planned_in_the_week():
    r = plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "comfortable")])
    titles = {t["title"] for t in all_tasks(build(r))}
    assert {"Processes and threads", "OS interview questions"} <= titles


# --------------------------------------------------------------------------- #
# Loading
# --------------------------------------------------------------------------- #


class _FailingTables(FakeSupabase):
    def __init__(self, tables, fail: set[str]):
        super().__init__(tables)
        self.fail = fail

    def table(self, name):
        if name in self.fail:
            raise RuntimeError(f"{name} unavailable")
        return super().table(name)


def _knowledge_world(knowledge: list[dict], extra_topics=()) -> dict[str, list[dict]]:
    db = world([interview(prereqs=(F1,)), *extra_topics], prof=profile(tracks=[_track("os")]))
    db.tables["student_knowledge"] = knowledge
    return db.tables


class _HiddenTopics(FakeSupabase):
    """study_topics answers the topics query with its rows, and an ``in_("id", ...)`` read with the
    matching rows of ``hidden`` (topics the topics query would not return)."""

    def __init__(self, tables, hidden: list[dict]):
        super().__init__(tables)
        self.hidden = hidden

    def table(self, name):
        q = super().table(name)
        if name != "study_topics":
            return q
        db = self
        ids: list[str] = []

        def in_(col, vals):
            if col == "id":
                ids.extend(vals)
            return q

        real_execute = q.execute

        def execute():
            res = real_execute()
            if ids:
                res.data = [t for t in db.hidden if t["id"] in ids]
                res.count = len(res.data) if res.count is not None else None
            return res

        q.in_, q.execute = in_, execute  # type: ignore[method-assign]
        return q


def test_interview_topics_add_the_two_knowledge_reads_and_ignore_other_students():
    hidden = foundation(tid=F2, track=None, subject=uid(29), progress={"status": "done"})
    tables = _knowledge_world([level("os", "learning"), level("os", "comfortable", user=OTHER)])
    tables["study_topics"] = [interview(prereqs=(F2,))]
    db = _HiddenTopics(tables, [hidden])
    r = load_plan_data(db, ME, TODAY)
    assert db.queries() == 7
    assert r.knowledge == [level("os", "learning")]
    assert r.prereq_topics is not None and [t["id"] for t in r.prereq_topics] == [F2]
    body = call(_HiddenTopics(tables, [hidden]))
    assert body["knowledge_gaps"] == []  # the not-enrolled foundation is done: nothing held
    assert "OS interview questions" in {t["title"] for day in body["days"].values() for t in day}


def test_not_enrolled_unfinished_foundation_holds_through_the_full_load():
    hidden = foundation(tid=F2, track=None, subject=uid(29))
    tables = _knowledge_world([level("os", "learning")])
    tables["study_topics"] = [interview(prereqs=(F2,))]
    body = call(_HiddenTopics(tables, [hidden]))
    [gap] = body["knowledge_gaps"]
    assert gap["held_topics"][0]["id"] == I1
    assert gap["missing_foundations"][0]["status"] == "not_enrolled"


class _RecordingKnowledge(FakeSupabase):
    """Records how student_knowledge is queried: select's count, order columns and ranges."""

    def __init__(self, tables, max_rows: int = 1000):
        super().__init__(tables, max_rows=max_rows)
        self.knowledge_calls: list[tuple[str, Any]] = []

    def table(self, name):
        q = super().table(name)
        if name != "student_knowledge":
            return q
        calls = self.knowledge_calls
        real_select, real_range = q.select, q.range

        def select(*a, count=None, **k):
            calls.append(("count", count))
            return real_select(*a, count=count, **k)

        def order(col, *_a, **_k):
            calls.append(("order", col))
            return q

        def range_(start, end):
            calls.append(("range", (start, end)))
            return real_range(start, end)

        q.select, q.order, q.range = select, order, range_  # type: ignore[method-assign]
        return q


@pytest.mark.parametrize("max_rows", [1000, 300])
def test_knowledge_read_takes_every_page(max_rows):
    # 2500 rows: the one that matters comes last, past the first page (and past max_rows).
    rows = [level(f"t{i:04d}", "learning") for i in range(2499)] + [level("os", "comfortable")]
    tables = _knowledge_world(rows, extra_topics=[foundation()])
    db = _RecordingKnowledge(tables, max_rows=max_rows)
    r = load_plan_data(db, ME, TODAY)
    assert len(r.knowledge) == 2500 and r.knowledge[-1] == level("os", "comfortable")
    assert ("count", "exact") in db.knowledge_calls and ("order", "track") in db.knowledge_calls
    ranges = [v for k, v in db.knowledge_calls if k == "range"]
    assert ranges[0] == (0, 999) and len(ranges) > 1
    body = call(_RecordingKnowledge(tables, max_rows=max_rows), dry_run=True)
    assert body["knowledge_gaps"][0]["level"] == "comfortable"
    assert body["knowledge_gaps"][0]["held_topics"] == []  # comfortable: not held


def test_knowledge_read_with_no_row_means_unknown():
    db = FakeSupabase(_knowledge_world([level("os", "comfortable", user=OTHER)]))
    r = load_plan_data(db, ME, TODAY)
    assert ("student_knowledge", "select") in db.log and r.knowledge == []
    body = call(FakeSupabase(_knowledge_world([])), dry_run=True)
    assert body["knowledge_gaps"][0]["level"] == "unknown"


def _flaky_prereq_read(monkeypatch):
    calls = {"n": 0}
    real = sps._fetch_all

    def flaky(make_query):
        calls["n"] += 1
        if calls["n"] == 4:  # topics, tasks, activity, then the prerequisite read
            raise RuntimeError("study_topics prerequisite read down")
        return real(make_query)

    monkeypatch.setattr(sps, "_fetch_all", flaky)


def _prereq_world() -> dict[str, list[dict]]:
    tables = _knowledge_world([level("os", "learning")], extra_topics=[foundation()])
    tables["study_topics"] = [interview(prereqs=(F2,)), foundation()]  # F2 is not loaded: a second read
    return tables


def test_failed_knowledge_read_raises():
    db = _FailingTables(_knowledge_world([level("os", "comfortable")]), {"student_knowledge"})
    with pytest.raises(RuntimeError, match="student_knowledge"):
        load_plan_data(db, ME, TODAY)


def test_failed_prerequisite_read_raises(monkeypatch):
    _flaky_prereq_read(monkeypatch)
    with pytest.raises(RuntimeError, match="prerequisite"):
        load_plan_data(FakeSupabase(_prereq_world()), ME, TODAY)


def _assert_nothing_saved(db: FakeSupabase) -> None:
    assert ("nova_why_log", "insert") not in db.log
    assert ("apply_study_plan", "rpc") not in db.log
    assert "nova_why_log" not in db.tables


def test_failed_knowledge_read_saves_nothing():
    tables = _knowledge_world([level("os", "comfortable")], extra_topics=[foundation()])
    tasks_before = json.dumps(tables["tasks"], sort_keys=True)
    db = _FailingTables(tables, {"student_knowledge"})
    with pytest.raises(RuntimeError, match="student_knowledge"):
        call(db)
    _assert_nothing_saved(db)
    assert json.dumps(db.tables["tasks"], sort_keys=True) == tasks_before


def test_failed_prerequisite_read_saves_nothing(monkeypatch):
    _flaky_prereq_read(monkeypatch)
    db = FakeSupabase(_prereq_world())
    tasks_before = json.dumps(db.tables["tasks"], sort_keys=True)
    with pytest.raises(RuntimeError, match="prerequisite"):
        call(db)
    _assert_nothing_saved(db)
    assert json.dumps(db.tables["tasks"], sort_keys=True) == tasks_before


def test_same_worlds_save_when_the_reads_work():
    """Control for the two tests above: without the failure the plan is saved."""
    db = FakeSupabase(_knowledge_world([level("os", "comfortable")], extra_topics=[foundation()]))
    assert call(db)["saved"]
    # Made with a level, so saved through the checked RPC (the levels must still match).
    assert ("nova_why_log", "insert") in db.log and ("apply_study_plan_checked", "rpc") in db.log


# --------------------------------------------------------------------------- #
# Cascading holds
# --------------------------------------------------------------------------- #

I3, N1 = uid(70003), uid(70021)


def _held(r: RawPlanData) -> dict[str, dict]:
    return {h["id"]: h for g in gaps(r) for h in g["held_topics"]}


def test_chain_of_three_interview_topics_all_held_with_the_same_missing_foundations():
    r = plan_raw(
        [interview(prereqs=(F1,)), interview(tid=I2, prereqs=(I1,), name="OS round 2"),
         interview(tid=I3, prereqs=(I2,), name="OS round 3"), foundation()],
        [level("os", "learning")],  # learning alone would not hold I2 or I3: no foundations listed
    )
    chosen = picked(r)
    assert F1 in chosen and not {I1, I2, I3} & set(chosen)
    held = _held(r)
    assert held[I1]["reason"] == "foundations_not_done" and "held_prerequisites" not in held[I1]
    assert held[I2]["reason"] == "prerequisite_held" and held[I2]["held_prerequisites"] == [I1]
    assert held[I3]["reason"] == "prerequisite_held" and held[I3]["held_prerequisites"] == [I2]
    [gap] = gaps(r)
    assert [f["id"] for f in gap["missing_foundations"]] == [F1]


def test_cascade_crosses_tracks_whatever_the_dependents_level():
    r = plan_raw(
        [interview(prereqs=(F1,)), interview(tid=I2, track="dsa", prereqs=(I1,), name="DSA systems round"),
         foundation()],
        [level("os", "learning"), level("dsa", "comfortable")],
        tracks=[_track("os"), _track("dsa")],
    )
    assert I2 not in picked(r)
    dsa = next(g for g in gaps(r) if g["track"] == "dsa")
    assert dsa["level"] == "comfortable"
    assert dsa["held_topics"][0]["reason"] == "prerequisite_held"
    assert [f["id"] for f in dsa["missing_foundations"]] == [F1]
    assert dsa["foundation_minutes"] == 120


def test_cascade_stops_at_a_null_stage_topic():
    middle = staged(None, tid=N1, scope="base", name="Plain topic", prereqs=(I1,))
    r = plan_raw([interview(prereqs=(F1,)), middle, interview(tid=I3, prereqs=(N1,), name="OS round 3"),
                  foundation()], [level("os", "learning")])
    chosen = picked(r)
    assert I1 not in chosen
    assert N1 in chosen and chosen[N1].prereqs == ()  # old rule: an unplanned prerequisite counts as met
    assert I3 in chosen  # only links between interview topics cascade
    assert set(_held(r)) == {I1}


def test_foundation_and_null_topics_depending_on_a_held_topic_keep_todays_behaviour():
    later = foundation(tid=F2, name="Advanced foundation", prereqs=(I1,))
    r = plan_raw([interview(prereqs=(F1,)), foundation(), later], [level("os", "learning")])
    chosen = picked(r)
    assert I1 not in chosen and F2 in chosen and chosen[F2].prereqs == ()


def test_cycle_with_a_held_member_holds_the_whole_cycle_and_ends():
    r = plan_raw(
        [interview(prereqs=(F1, I3)), interview(tid=I2, prereqs=(I1,), name="OS round 2"),
         interview(tid=I3, prereqs=(I2,), name="OS round 3"), foundation()],
        [level("os", "learning")],
    )
    chosen = picked(r)
    assert not {I1, I2, I3} & set(chosen) and F1 in chosen
    held = _held(r)
    assert held[I1]["reason"] == "foundations_not_done"
    assert held[I2]["reason"] == held[I3]["reason"] == "prerequisite_held"
    assert held[I2]["held_prerequisites"] == [I1] and held[I3]["held_prerequisites"] == [I2]
    # Reached through the cycle, F1 is still the one missing foundation.
    assert [f["id"] for f in gaps(r)[0]["missing_foundations"]] == [F1]


def test_cycle_without_a_held_member_is_planned_as_before():
    r = plan_raw([interview(prereqs=(I2,)), interview(tid=I2, prereqs=(I1,), name="OS round 2")],
                 [level("os", "learning")])
    choice = choose_topics(r, ME, TODAY)
    assert {t.id for t in choice.topics} == {I1, I2}
    assert choice.knowledge_gaps == []
    assert {"code": "prerequisite_cycle_ignored", "topics": sorted([I1, I2])} in choice.warnings


# --------------------------------------------------------------------------- #
# held_topics_not_counted
# --------------------------------------------------------------------------- #


def _codes(body: dict) -> list[str]:
    return [w["code"] for w in body["warnings"]]


def test_held_topics_warning_counts_every_held_topic_including_cascaded():
    r = plan_raw([interview(prereqs=(F1,)), interview(tid=I2, prereqs=(I1,), name="OS round 2"), foundation()],
                 [level("os", "learning")])
    body = build(r).as_response()
    assert {"code": "held_topics_not_counted", "count": 2} in body["warnings"]


def test_held_topics_do_not_change_the_status():
    with_held = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")])).as_response()
    without = build(plan_raw([foundation()], [level("os", "learning")])).as_response()
    assert with_held["status"] == without["status"]
    assert with_held["days"] == without["days"]
    assert [w for w in with_held["warnings"] if w["code"] != "held_topics_not_counted"] == without["warnings"]


def test_held_topics_warning_on_needs_topics_and_needs_hours():
    assert "held_topics_not_counted" in _codes(build(plan_raw([interview()])).as_response())
    assert "held_topics_not_counted" in _codes(build(plan_raw([interview()], config=[])).as_response())


def test_no_held_topics_warning_when_nothing_is_held():
    comfortable = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "comfortable")]))
    assert "held_topics_not_counted" not in _codes(comfortable.as_response())


@pytest.mark.parametrize("name", sorted(null_stage_scenarios()))
def test_null_stage_golden_still_matches_with_cascade_and_no_held_warning(name):
    golden = json.loads(GOLDEN.read_text(encoding="utf-8"))
    body = build(null_stage_scenarios()[name]).as_response()
    assert "held_topics_not_counted" not in _codes(body)
    assert _without_gaps(body) == golden[name]


# --------------------------------------------------------------------------- #
# Held topics that still have a task in the plan
# --------------------------------------------------------------------------- #


def _held_flags(body: dict) -> dict[str, bool]:
    return {h["id"]: h["has_kept_task"] for g in body["knowledge_gaps"] for h in g["held_topics"]}


def _held_count(body: dict) -> int | None:
    return next((w["count"] for w in body["warnings"] if w["code"] == "held_topics_not_counted"), None)


@pytest.mark.parametrize(
    "kept",
    [
        {"origin": "nova", "day": TODAY},  # today's nova task
        {"origin": "student", "day": TODAY},  # the student's own task, today
        {"origin": "student", "day": TODAY + timedelta(days=3)},  # ... or later in the week
        {"origin": "student", "day": TODAY + timedelta(days=6)},  # ... up to the last returned day
    ],
)
def test_held_topic_with_a_kept_task_is_counted_and_marked(kept):
    t = task(topic_id=I1, minutes=45, title="My OS questions", **kept)
    week = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")], tasks=[t]))
    body = week.as_response()
    assert _held_count(body) is None  # count 0: no warning
    assert _held_flags(body) == {I1: True}
    assert body["knowledge_gaps"][0]["held_topics"][0]["reason"] == "foundations_not_done"
    assert kept["day"] <= week.until
    [shown] = [x for x in all_tasks(week) if x["id"] == t["id"]]  # the kept task stays where it was, untouched
    assert shown["day"] == kept["day"].isoformat() and shown["fixed"] is True and shown["minutes"] == 45
    assert t["id"] not in {p["id"] for p in week.payload}
    assert t["id"] not in week.changes["dropped"] + week.changes["missed"]
    assert all(m["id"] != t["id"] for m in week.changes["moved"])


@pytest.mark.parametrize(
    "not_kept",
    [
        {"origin": "nova", "day": TODAY + timedelta(days=1)},  # a future nova task is not kept
        {"origin": "nova", "day": TODAY - timedelta(days=1)},  # nor an overdue one
        {"origin": "student", "day": TODAY - timedelta(days=1)},  # nor the student's own from before today
        {"origin": "student", "day": TODAY, "status": "done"},  # nor a finished one
        {"origin": "nova", "day": TODAY, "status": "dropped"},
    ],
)
def test_held_topic_without_a_kept_task_is_still_not_counted(not_kept):
    t = task(topic_id=I1, **not_kept)
    body = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")], tasks=[t])).as_response()
    assert _held_count(body) == 1
    assert _held_flags(body) == {I1: False}


def test_another_students_task_does_not_keep_a_held_topic():
    t = task(topic_id=I1, origin="student", day=TODAY, user=OTHER)
    body = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")], tasks=[t])).as_response()
    assert _held_count(body) == 1 and _held_flags(body) == {I1: False}


def test_only_held_topics_without_a_kept_task_are_counted():
    topics = [interview(prereqs=(F1,)), interview(tid=I2, prereqs=(I1,), name="OS round 2"),
              interview(tid=I3, prereqs=(I2,), name="OS round 3"), foundation()]
    kept = [task(topic_id=I2, origin="nova", day=TODAY), task(topic_id=I2, origin="student", day=TODAY)]
    body = build(plan_raw(topics, [level("os", "learning")], tasks=kept)).as_response()
    assert _held_count(body) == 2
    assert _held_flags(body) == {I1: False, I2: True, I3: False}  # I2 stays reported


@pytest.mark.parametrize("config", [None, []], ids=["needs_topics", "needs_hours"])
def test_kept_task_counts_only_when_it_is_in_the_returned_days(config):
    """needs_topics still returns the student's own tasks; needs_hours returns no days at all, so
    nothing there has a kept task."""
    t = task(topic_id=I1, origin="student", day=TODAY)
    week = build(plan_raw([interview()], tasks=[t], config=config))
    body = week.as_response()
    if config == []:
        assert body["status"] == "needs_hours" and all_tasks(week) == []
        assert _held_count(body) == 1 and _held_flags(body) == {I1: False}
    else:
        assert body["status"] == "needs_topics" and [x["id"] for x in all_tasks(week)] == [t["id"]]
        assert _held_count(body) is None and _held_flags(body) == {I1: True}
    without = build(plan_raw([interview()], config=config)).as_response()
    assert _held_count(without) == 1 and _held_flags(without) == {I1: False}


def test_kept_task_after_until_does_not_count_and_is_not_touched():
    t = task(topic_id=I1, origin="student", day=TODAY + timedelta(days=30), title="Later OS questions")
    r = plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")], tasks=[t])
    week = build(r)
    body = week.as_response()
    assert TODAY + timedelta(days=30) > week.until
    assert t["id"] not in {x["id"] for x in all_tasks(week)}
    assert _held_count(body) == 1 and _held_flags(body) == {I1: False}
    # The task is neither sent nor dropped: the same as without it.
    assert t["id"] not in {p["id"] for p in week.payload}
    assert t["id"] not in week.changes["dropped"] + week.changes["missed"]
    without = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")]))
    assert week.payload == without.payload and week.days == without.days


def test_kept_task_in_and_after_the_week_counts_once():
    later = task(topic_id=I1, origin="student", day=TODAY + timedelta(days=30))
    now = task(topic_id=I1, origin="nova", day=TODAY)
    body = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")],
                          tasks=[later, now])).as_response()
    assert _held_count(body) is None and _held_flags(body) == {I1: True}


def test_needs_hours_with_todays_nova_task_has_no_kept_task():
    t = task(topic_id=I1, origin="nova", day=TODAY)
    week = build(plan_raw([interview(prereqs=(F1,)), foundation()], [level("os", "learning")], tasks=[t], config=[]))
    body = week.as_response()
    assert body["status"] == "needs_hours"
    assert _held_count(body) == 1 and _held_flags(body) == {I1: False}
    assert week.payload == [] and not week.should_save


def test_marking_kept_tasks_does_not_change_the_topic_choice():
    r = plan_raw([interview()], tasks=[task(topic_id=I1, origin="student", day=TODAY)])
    build(r)
    assert "has_kept_task" not in json.dumps(choose_topics(r, ME, TODAY).knowledge_gaps)


@pytest.mark.parametrize(("track", "name"), [("os", "OS"), ("system_design", "System Design"), ("web", None)])
def test_gap_carries_a_display_name_never_the_raw_id(track, name):
    """The app shows track_name; a track outside the known list has none (the app then words it
    generically) instead of showing the stored id."""
    r = plan_raw([interview(track=track)], tracks=[_track(track)])
    [gap] = gaps(r)
    assert gap["track"] == track and gap["track_name"] == name
