"""The weekly planner with the programming and DSA topics seeded (the migration, parsed).

Existing students, who have not started either track, must get exactly the plan they got before
the seed. A student who starts one of the tracks gets its topics in prerequisite order. No network,
no keys.
"""

from __future__ import annotations

from datetime import timedelta

import pytest

from tests.os_curriculum import planner_rows as os_rows
from tests.programming_dsa_curriculum import planner_rows, seed_topics
from tests.test_study_planner_service import ME, SUBJ, TODAY, all_tasks, build, profile, raw, topic

IDS = {t[2]: t[0] for t in seed_topics()}  # name -> id
TRACK = {t[0]: t[1] for t in seed_topics()}
STAGE = {t[0]: t[3] for t in seed_topics()}


def _track(name: str, paused: bool = False) -> dict:
    return {"user_id": ME, "track": name, "started_on": (TODAY - timedelta(days=2)).isoformat(),
            "paused_at": "2026-12-20T00:00:00+00:00" if paused else None}


def _raw(topics, tracks, knowledge=()):
    r = raw(topics, prof=profile(tracks=tracks))
    r.knowledge = list(knowledge)
    r.knowledge_loaded = True
    return r


def _planned(week) -> list[str]:
    return [t["study_topic_id"] for t in all_tasks(week) if not t["fixed"]]


# Students as they are today: own subject topics, the OS track (started, paused or not at all).
OWN = [topic(name="Own revision", subject=SUBJ, est=120), topic(name="Own notes", subject=None, track="mine", est=45)]
STUDENTS = {
    "no tracks": ([], []),
    "os started": ([_track("os")], [{"user_id": ME, "track": "os", "level": "learning"}]),
    "os paused": ([_track("os", paused=True)], []),
    "os started, dsa level set": ([_track("os")], [{"user_id": ME, "track": "dsa", "level": "comfortable"}]),
}


@pytest.mark.parametrize("who", list(STUDENTS))
def test_students_who_started_neither_track_get_the_same_plan(who):
    tracks, knowledge = STUDENTS[who]
    before = build(_raw([*OWN, *os_rows()], tracks, knowledge))
    after = build(_raw([*OWN, *os_rows(), *planner_rows()], tracks, knowledge))
    assert after.as_response() == before.as_response()
    assert after.payload == before.payload
    assert not set(_planned(after)) & set(TRACK)
    # levels_used names the track of every loaded interview topic (see its docstring), so `dsa`
    # joins it with the student's own level (None = no row, as stored). The save then also checks
    # that this level did not change while planning; the plan itself is the same.
    if before.levels_used is None:
        assert after.levels_used is None
    else:
        own = {k["track"]: k["level"] for k in knowledge}
        assert after.levels_used == {**before.levels_used, "dsa": own.get("dsa")}


def test_a_beginner_who_starts_programming_begins_with_the_first_program():
    week = build(_raw(planner_rows(), [_track("programming")]))
    planned = _planned(week)
    assert planned and planned[0] == IDS["Your first program"]
    assert {TRACK[t] for t in planned} == {"programming"}


def test_a_student_who_starts_dsa_without_programming_is_not_blocked_by_programming_topics():
    week = build(_raw(planner_rows(), [_track("dsa")]))
    planned = _planned(week)
    assert planned and planned[0] == IDS["Your first LeetCode problems"]
    assert {TRACK[t] for t in planned} == {"dsa"}
    assert all(STAGE[t] == "foundation" for t in planned)  # hard and timed topics wait


def test_programming_comes_before_dsa_for_a_student_who_starts_both():
    planned = _planned(build(_raw(planner_rows(), [_track("programming"), _track("dsa")])))
    assert planned[0] == IDS["Your first program"]
    if IDS["Your first LeetCode problems"] in planned:
        first_dsa = planned.index(IDS["Your first LeetCode problems"])
        assert IDS["Functions"] in planned[:first_dsa] and IDS["Arrays and lists"] in planned[:first_dsa]
