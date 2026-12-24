"""knowledge_levels in Nova's facts snapshot. No network, no keys."""

from __future__ import annotations

import json
import logging

import pytest

from nova.services import facts_service as fs
from nova.services import facts_state
from nova.services.reasoning_service import _compress_snapshot
from tests.test_nova_activity_context import ME, OTHER, TODAY, _FakeSupabase, _snapshot


def _row(track: str, level: str, user: str = ME) -> dict:
    return {"user_id": user, "track": track, "level": level}


def test_default_is_empty_meaning_unknown():
    assert _snapshot().knowledge_levels == {}


def test_levels_are_a_compact_track_map_with_only_valid_levels():
    rows = [_row("os", "learning"), _row("dsa", "comfortable"), _row("ml", "not_started"), _row("web", "expert"),
            _row(" ", "learning")]
    levels = fs._fetch_knowledge_levels(_FakeSupabase({"student_knowledge": rows}), ME)
    assert levels == {"os": "learning", "dsa": "comfortable", "ml": "not_started"}


def test_other_students_levels_are_excluded_even_if_the_query_leaks():
    rows = [_row("os", "learning"), _row("os", "comfortable", user=OTHER), _row("dsa", "comfortable", user=OTHER)]
    fake = _FakeSupabase({"student_knowledge": rows}, leaky=True)
    assert fs._fetch_knowledge_levels(fake, ME) == {"os": "learning"}
    assert ("eq", "user_id", ME) in fake.queries[0][1]


def test_failed_read_is_unknown_and_logged(caplog):
    with caplog.at_level(logging.WARNING):
        assert fs._fetch_knowledge_levels(_FakeSupabase(fail={"student_knowledge"}), ME) == {}
    assert "student_knowledge" in caplog.text


def test_non_uuid_user_is_not_queried():
    fake = _FakeSupabase({"student_knowledge": [_row("os", "learning", user="x")]})
    assert fs._fetch_knowledge_levels(fake, "x") == {}
    assert fake.queries == []


def test_snapshot_carries_levels_and_no_ids(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    snap = fs.get_facts_snapshot(_FakeSupabase({"student_knowledge": [_row("os", "not_started")]}), ME)
    assert snap.knowledge_levels == {"os": "not_started"}
    assert ME not in json.dumps(snap.knowledge_levels)


def test_snapshot_survives_a_failed_read(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    assert fs.get_facts_snapshot(_FakeSupabase(fail={"student_knowledge"}), ME).knowledge_levels == {}


def test_fetch_partial_and_table_map():
    fake = _FakeSupabase({"student_knowledge": [_row("os", "comfortable")]})
    patch = fs.fetch_partial(fake, ME, {"student_knowledge"}, facts_state._TABLE_TO_FIELDS)
    assert patch == {"knowledge_levels": {"os": "comfortable"}}
    assert facts_state._TABLE_TO_FIELDS["student_knowledge"] == ["knowledge_levels"]
    other = fs.fetch_partial(_FakeSupabase(), ME, {"study_plans"}, facts_state._TABLE_TO_FIELDS)
    assert "knowledge_levels" not in other


def test_facts_state_accepts_student_knowledge():
    state = facts_state.FactsState(_FakeSupabase(), ME)
    state.mark_dirty("student_knowledge")
    assert state._dirty == {"student_knowledge"}


@pytest.mark.parametrize("tier", [2, 3])
def test_tiers_2_and_3_keep_levels(tier):
    snap = _snapshot(knowledge_levels={"os": "learning", "dsa": "comfortable"})
    assert _compress_snapshot(snap, tier)["knowledge_levels"] == {"os": "learning", "dsa": "comfortable"}
    assert _compress_snapshot(_snapshot(), tier)["knowledge_levels"] == {}
