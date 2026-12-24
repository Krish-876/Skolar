"""The weekly planner on the real Operating Systems data (the seed migration, parsed).

Covers the four levels (unknown, never learnt, still learning, comfortable), finishing the basics,
a student who has not started (or paused) the track, other students' rows, and a level that
changes while the plan is being saved. No network, no keys.
"""

from __future__ import annotations

from datetime import timedelta

import pytest

from nova.services import study_planner_service as sps
from nova.services.study_planner_service import PlanConflictError
from tests.os_curriculum import planner_rows, seed_topics
from tests.test_study_planner_service import (  # noqa: F401 - api is a fixture
    ME,
    OTHER,
    TODAY,
    _body,
    all_tasks,
    api,
    build,
    call,
    hours,
    profile,
    raw,
    topic,
    world,
)

FOUNDATIONS = [t[0] for t in seed_topics() if t[2] == "foundation"]
INTERVIEW = [t[0] for t in seed_topics() if t[2] == "interview"]
NAMES = {t[0]: t[1] for t in seed_topics()}
F1, F2, F3, F4 = FOUNDATIONS[:4]
I1, I2, I3, I4, I5, I6 = INTERVIEW
LEVELS = [None, "not_started", "learning", "comfortable"]


def _track(paused: bool = False) -> dict:
    return {"user_id": ME, "track": "os", "started_on": (TODAY - timedelta(days=2)).isoformat(),
            "paused_at": "2026-12-20T00:00:00+00:00" if paused else None}


def _raw(level: str | None, done: tuple[str, ...] = (), tracks=None, extra=()):
    r = raw([*planner_rows({t: "done" for t in done}, ME), *extra],
            prof=profile(tracks=[_track()] if tracks is None else tracks))
    r.knowledge = [] if level is None else [{"user_id": ME, "track": "os", "level": level}]
    r.knowledge_loaded = True
    return r


def _planned(week) -> list[str]:
    """Topic ids of the generated pieces, in plan order (day, then position)."""
    return [t["study_topic_id"] for t in all_tasks(week) if not t["fixed"]]


def _held(week) -> dict[str, str]:
    return {h["id"]: h["reason"] for g in week.knowledge_gaps for h in g["held_topics"]}


@pytest.mark.parametrize("level", [None, "not_started", "learning"])
def test_basics_first_and_interview_topics_held_until_basics_are_done(level):
    week = build(_raw(level))
    planned = _planned(week)
    assert planned and planned[0] == F1  # the first basic comes first
    assert set(planned) <= set(FOUNDATIONS)  # nothing from interview prep yet
    # Basics are planned in prerequisite order: a topic never starts before its prerequisites end.
    first = {t: planned.index(t) for t in set(planned)}
    last = {t: len(planned) - 1 - planned[::-1].index(t) for t in set(planned)}
    for row in planner_rows():
        for link in row["study_topic_prereqs"]:
            if row["id"] in first and link["prereq_id"] in last:
                assert last[link["prereq_id"]] < first[row["id"]], NAMES[row["id"]]
    assert _held(week) == dict.fromkeys(INTERVIEW, "foundations_not_done")
    [gap] = week.knowledge_gaps
    assert gap["track"] == "os" and gap["track_name"] == "OS"
    assert gap["level"] == (level or "unknown")
    assert week.levels_used == {"os": level}


def test_comfortable_plans_interview_topics_without_waiting_and_keeps_the_basics():
    week = build(_raw("comfortable"))
    planned = _planned(week)
    assert _held(week) == {}
    assert set(INTERVIEW) & set(planned)  # interview prep is in this week
    assert F1 in planned  # the basics are not marked done or dropped
    # Interview topics still follow each other: mixed questions only after the four specific ones.
    if I5 in planned:
        assert all(planned.index(i) < planned.index(I5) for i in (I1, I2, I3, I4) if i in planned)
    assert week.levels_used == {"os": "comfortable"}


@pytest.mark.parametrize("level", LEVELS)
def test_finishing_the_basics_releases_the_interview_topics(level):
    week = build(_raw(level, done=tuple(FOUNDATIONS)))
    planned = _planned(week)
    assert _held(week) == {}
    assert planned[0] == I1 and set(planned) <= set(INTERVIEW)


@pytest.mark.parametrize("level", [None, "learning"])
def test_finishing_some_basics_releases_only_the_topics_they_unlock(level):
    week = build(_raw(level, done=(F1, F2, F3)))
    held = _held(week)
    assert I1 not in held and I1 in _planned(week)  # processes and threads are done
    assert held[I2] == "foundations_not_done"  # CPU scheduling is not


def test_plain_names_only():
    week = build(_raw("learning"))
    for t in all_tasks(week):
        assert t["subject"] == "Operating Systems"
        for field in ("title", "subject", "reason"):
            text = str(t[field])
            assert text.split()[0] not in ("os", "foundation", "interview", "not_started"), text
    for item in week.payload:
        assert item["topic"] == "Operating Systems" and item["title"] in NAMES.values()


# --------------------------------------------------------------------------- #
# Additive: no change for a student who has not started (or paused) the track
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize("tracks", [[], [_track(paused=True)]], ids=["not_started", "paused"])
def test_a_student_without_the_track_gets_exactly_the_plan_they_had(tracks):
    mine = [topic(est=90, name="Arrays"), topic(est=60, name="Heaps")]
    before = raw(mine, prof=profile(tracks=tracks))
    with_os = raw([*mine, *planner_rows()], prof=profile(tracks=tracks))
    assert build(with_os).as_response() == build(before).as_response()
    assert build(with_os).payload == build(before).payload
    assert build(with_os).levels_used is None


def test_without_the_track_the_load_costs_no_extra_reads_and_saves_as_before():
    db = world([topic(est=90), *planner_rows()])
    body = call(db)
    assert db.queries() == 5  # no student_knowledge or prerequisite reads
    assert [e for e in db.log if e[1] != "select"] == [("nova_why_log", "insert"), ("apply_study_plan", "rpc")]
    assert not {t["study_topic_id"] for d in body["days"].values() for t in d} & set(FOUNDATIONS + INTERVIEW)


def test_with_the_track_the_levels_are_read_and_checked_when_saving():
    db = world(planner_rows(), prof=profile(tracks=[_track()]))
    db.tables["student_knowledge"] = [{"user_id": ME, "track": "os", "level": "learning"},
                                      {"user_id": OTHER, "track": "os", "level": "comfortable"}]
    body = call(db)
    assert body["saved"] and db.queries() == 6  # + student_knowledge; every prerequisite is loaded
    assert ("apply_study_plan_checked", "rpc") in db.log and ("apply_study_plan", "rpc") not in db.log
    planned = {t["study_topic_id"] for d in body["days"].values() for t in d}
    assert planned and planned <= set(FOUNDATIONS)  # another student's 'comfortable' is not mine


def test_another_students_progress_does_not_count():
    rows = planner_rows({f: "done" for f in FOUNDATIONS}, OTHER)  # OTHER finished the basics
    r = raw(rows, prof=profile(tracks=[_track()]))
    r.knowledge_loaded = True
    week = build(r)
    assert _held(week) == dict.fromkeys(INTERVIEW, "foundations_not_done")


# --------------------------------------------------------------------------- #
# A level that changes while the plan is being saved
# --------------------------------------------------------------------------- #


def _changing_world(new_level: str | None):
    db = world(planner_rows(), prof=profile(tracks=[_track()]))
    db.tables["student_knowledge"] = [{"user_id": ME, "track": "os", "level": "learning"}]

    def change(d):
        d.tables["student_knowledge"] = (
            [] if new_level is None else [{"user_id": ME, "track": "os", "level": new_level}]
        )

    db.before_apply = change
    return db


@pytest.mark.parametrize("new_level", ["comfortable", "not_started", None])
def test_a_level_changed_while_saving_saves_nothing(new_level):
    db = _changing_world(new_level)
    with pytest.raises(PlanConflictError):
        call(db)
    assert not [t for t in db.tables["tasks"] if t["user_id"] == ME]  # nothing applied


def test_a_level_conflict_is_the_existing_tasks_changed_answer(api):  # noqa: F811 - fixture
    """The route answers 409, which the app shows as its existing "your tasks changed" message."""
    client, holder, _ = api
    holder["db"] = _changing_world("comfortable")
    resp = client.post(f"/study-plan/{ME}/week", json=_body(dry_run=False), headers={"Authorization": "Bearer tok"})
    assert resp.status_code == 409, resp.text
    assert "nothing was applied" in resp.json()["detail"]
    assert not [t for t in holder["db"].tables["tasks"] if t["user_id"] == ME]


def test_unchanged_levels_save_normally():
    db = _changing_world("learning")
    assert call(db)["saved"]


def test_levels_used_lists_every_track_read_or_used():
    r = _raw("learning")
    r.knowledge.append({"user_id": ME, "track": "dbms", "level": "comfortable"})
    r.knowledge.append({"user_id": OTHER, "track": "cn", "level": "learning"})
    assert sps.levels_used(r, ME) == {"dbms": "comfortable", "os": "learning"}
    r.knowledge = []
    assert sps.levels_used(r, ME) == {"os": None}
    r.knowledge_loaded = False
    assert sps.levels_used(r, ME) is None


# --------------------------------------------------------------------------- #
# Soft target weeks (target_week counts from the student's started_on)
# --------------------------------------------------------------------------- #


def _just_started(minutes: int, level: str = "learning"):
    """The real OS track, started today, at ``level``, with ``minutes`` every day."""
    started = {"user_id": ME, "track": "os", "started_on": TODAY.isoformat(), "paused_at": None}
    r = _raw(level, tracks=[started])
    r.config = hours(minutes)
    return r


def test_seeded_weeks_reach_the_planner():
    weeks = {row["id"]: row["target_week"] for row in planner_rows()}
    assert [weeks[t] for t in FOUNDATIONS] == [1] * 5 + [2] * 4 + [3] * 3
    assert [weeks[t] for t in INTERVIEW] == [4] * 3 + [5] * 3


def test_fifteen_minutes_a_day_just_started_is_at_risk_with_track_dates_missed():
    week = build(_just_started(15))
    assert week.status == "at_risk"
    assert any(w["code"] == "track_dates_missed" and w["tracks"] == ["os"] for w in week.warnings), week.warnings
    assert _planned(week) and _planned(week)[0] == F1  # the work is still planned, basics first


def test_sixty_minutes_a_day_just_started_is_on_track():
    week = build(_just_started(60))
    assert week.status == "on_track", week.warnings
    assert not any(w["code"] == "track_dates_missed" for w in week.warnings)


def test_no_topic_has_an_earlier_week_than_any_of_its_prerequisites():
    rows = planner_rows()
    weeks = {row["id"]: row["target_week"] for row in rows}
    for row in rows:
        for link in row["study_topic_prereqs"]:
            assert weeks[link["prereq_id"]] <= weeks[row["id"]], (NAMES[row["id"]], NAMES[link["prereq_id"]])


@pytest.mark.parametrize("tracks", [[], [_track(paused=True)]], ids=["not_started", "paused"])
def test_with_weeks_and_level_learning_a_student_without_the_track_has_an_unchanged_plan(tracks):
    mine = [topic(est=90, name="Arrays"), topic(est=60, name="Heaps")]
    before = raw(mine, prof=profile(tracks=tracks), config=hours(15))
    with_os = raw([*mine, *planner_rows()], prof=profile(tracks=tracks), config=hours(15))
    with_os.knowledge = [{"user_id": ME, "track": "os", "level": "learning"}]
    assert all(row["target_week"] for row in planner_rows())  # the weeks really are there
    assert build(with_os).as_response() == build(before).as_response()
    assert build(with_os).payload == build(before).payload
    assert not any(w["code"] == "track_dates_missed" for w in build(with_os).warnings)
