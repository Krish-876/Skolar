"""The Placement check's next topic on the real seeded tracks (programming, DSA and OS, parsed from
their migrations), not made-up rows.  No network, no database."""

from __future__ import annotations

import random
from typing import Any

import pytest

from nova.services.placement_forecast import CORE_AREAS
from nova.services.placement_forecast_service import RawForecastData, forecast_input, next_topic
from tests import os_curriculum, programming_dsa_curriculum
from tests.forecast_students import TODAY

ME = "11111111-1111-4111-8111-111111111111"
OTHER = "22222222-2222-4222-8222-222222222222"
TRACKS = ("programming", "dsa", "os")


def seed_rows(progress: dict[str, str] | None = None) -> list[dict[str, Any]]:
    return programming_dsa_curriculum.planner_rows(progress, ME) + os_curriculum.planner_rows(progress, ME)


ROWS = seed_rows()
BY_ID = {r["id"]: r for r in ROWS}


def first(track: str) -> dict[str, Any]:
    return min((r for r in ROWS if r["track"] == track), key=lambda r: r["sort_order"])


def ids(track: str) -> list[str]:
    return [r["id"] for r in ROWS if r["track"] == track]


def started(track: str, paused: bool = False, user: str = ME) -> dict[str, Any]:
    return {"user_id": user, "track": track, "started_on": "2026-12-01",
            "paused_at": "2026-12-10T00:00:00Z" if paused else None}


def pick(tracks: list[dict[str, Any]] | None = None, progress: dict[str, str] | None = None) -> dict[str, Any] | None:
    raw = RawForecastData({"id": ME, "campus_id": None, "student_semesters": [], "student_tracks": tracks or []},
                          [], seed_rows(progress), [], [])
    return next_topic(raw, forecast_input(raw, ME, TODAY), ME)


def test_the_seed_is_what_these_tests_assume():
    d1 = first("dsa")
    assert d1["name"] == "Your first LeetCode problems"
    needs = {BY_ID[p["prereq_id"]]["track"] for p in d1["study_topic_prereqs"]}
    assert needs == {"programming"}  # D1 waits on programming topics
    assert first("programming")["name"] == "Your first program"
    assert len(ids("os")) == 18


def test_no_track_names_your_first_leetcode_problems_and_offers_to_start_dsa():
    got = pick()
    assert got is not None
    assert got["name"] == "Your first LeetCode problems" and got["track"] == "dsa"
    assert got["track_state"] == "not_started" and got["source"] == "first_track"
    # someone else's started tracks change nothing
    assert pick([started("programming", user=OTHER)]) == got


def test_dsa_only():
    got = pick([started("dsa")])
    assert got is not None and got["id"] == first("dsa")["id"] and got["track_state"] == "active"
    assert got["source"] == "active_track"


def test_programming_and_dsa_starts_with_programming():
    got = pick([started("dsa"), started("programming")])
    assert got is not None and got["id"] == first("programming")["id"] and got["track_state"] == "active"


def test_os_only():
    got = pick([started("os")])
    assert got is not None and got["id"] == first("os")["id"] and got["track"] == "os"


@pytest.mark.parametrize("tracks", [
    [started("programming"), started("dsa")],
    [started("programming", paused=True), started("dsa")],
    [started("dsa")],
])
def test_dsa_with_programming_finished(tracks):
    got = pick(tracks, {tid: "done" for tid in ids("programming")})
    assert got is not None and got["id"] == first("dsa")["id"]


def test_partway_through_programming_and_dsa():
    progress = {tid: "done" for tid in ids("programming")[:5]} | {first("dsa")["id"]: "skipped"}
    got = pick([started("programming"), started("dsa")], progress)
    assert got is not None and got["id"] == ids("programming")[5]
    got = pick([started("dsa")], progress)  # programming not started: its topics never block DSA
    assert got is not None and got["track"] == "dsa" and got["id"] != first("dsa")["id"]


def done(*tracks: str) -> dict[str, str]:
    return {tid: "done" for t in tracks for tid in ids(t)}


def test_programming_finished_offers_to_start_dsa():
    got = pick([started("programming")], done("programming"))
    assert got is not None and got["id"] == first("dsa")["id"]
    assert got["track_state"] == "not_started" and got["source"] == "next_track"


def test_programming_finished_and_dsa_paused_offers_to_open_dsa():
    got = pick([started("programming"), started("dsa", paused=True)], done("programming"))
    assert got is not None and got["id"] == first("dsa")["id"]
    assert got["track_state"] == "paused" and got["source"] == "next_track"


@pytest.mark.parametrize("tracks", [
    [started("programming"), started("dsa")],
    [started("dsa")],
    [started("programming")],
    None,
])
def test_programming_and_dsa_finished_offers_os(tracks):
    got = pick(tracks, done("programming", "dsa"))
    assert got is not None and got["id"] == first("os")["id"]
    assert got["track_state"] == "not_started" and got["source"] == "next_track"


def test_programming_and_dsa_finished_and_os_paused_offers_to_open_os():
    got = pick([started("dsa"), started("os", paused=True)], done("programming", "dsa"))
    assert got is not None and got["id"] == first("os")["id"]
    assert got["track_state"] == "paused" and got["source"] == "next_track"


def test_os_finished_offers_dsa_before_anything_else():
    got = pick([started("os")], done("os"))
    assert got is not None and got["id"] == first("dsa")["id"] and got["source"] == "next_track"
    # named although its programming prerequisites are not done: Programming is not started
    assert any(BY_ID[p["prereq_id"]]["track"] == "programming" for p in BY_ID[got["id"]]["study_topic_prereqs"])


def test_a_finished_core_track_is_passed_over_for_the_next_one():
    progress = done("programming", "dsa") | {ids("os")[0]: "skipped"}
    got = pick([started("programming")], progress)
    assert got is not None and got["track"] == "os" and got["id"] != ids("os")[0]


def test_nothing_only_when_no_core_track_has_work_left():
    # Programming has work left, but it is not a core track and was never started
    assert "programming" not in CORE_AREAS
    assert pick([started("os")], done("dsa", "os")) is None
    assert pick(None, done("dsa", "os")) is None


def test_everything_done_is_none():
    every = {r["id"]: "done" for r in ROWS}
    assert pick([started("os")], every) is None
    assert pick(None, every) is None


@pytest.mark.parametrize("seed", range(300))
def test_never_nothing_while_a_track_has_work_left(seed):
    rnd = random.Random(seed)  # noqa: S311 - seeded so the cases are reproducible
    tracks = [started(t, paused=s == "paused") for t in TRACKS if (s := rnd.choice(["none", "active", "paused"])) != "none"]
    share = rnd.random()
    progress = {r["id"]: rnd.choice(["done", "skipped", "in_progress", "todo"]) for r in ROWS if rnd.random() < share}
    for track in TRACKS:  # often a whole track is finished, so the next core track is reached
        if rnd.random() < 0.4:
            progress |= {tid: rnd.choice(["done", "skipped"]) for tid in ids(track)}
    active = {t["track"] for t in tracks if not t["paused_at"]} or {"dsa"}

    def unfinished(r: dict[str, Any]) -> bool:
        return progress.get(r["id"], "todo") not in ("done", "skipped")

    def open_must(in_tracks: set[str]) -> list[dict[str, Any]]:
        return [r for r in ROWS if r["track"] in in_tracks and not r["is_optional"] and unfinished(r)]

    got = pick(tracks, progress)
    if open_must(active):
        expected, source = active, "active_track" if tracks and any(not t["paused_at"] for t in tracks) else "first_track"
    else:  # finished: the first core track, not active, with work left
        later = [t for t in CORE_AREAS if t not in active and open_must({t})]
        if not later:
            assert got is None
            return
        expected, source = {later[0]}, "next_track"
    assert got is not None, (tracks, progress)
    assert got["source"] == source
    row = BY_ID[got["id"]]
    assert row["track"] in expected and unfinished(row) and not row["is_optional"]
    for link in row["study_topic_prereqs"]:  # the planner's rule
        p = BY_ID[link["prereq_id"]]
        assert p["track"] not in expected or not unfinished(p)
