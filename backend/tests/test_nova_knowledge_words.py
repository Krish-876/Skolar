"""Knowledge levels reach the model in plain words, and the evals catch raw values. Offline."""

from __future__ import annotations

import json
from unittest.mock import MagicMock

import pytest

from nova.evals.scenarios import SCENARIOS
from nova.evals.scoring import score_mechanical
from nova.prompts.nova_system_prompt import NOVA_SYSTEM_PROMPT
from nova.services import chat_service
from nova.services.knowledge_words import LEVEL_WORDS, levels_in_plain_words
from nova.services.reasoning_service import _build_messages, _build_messages_tiered, _compress_snapshot
from shared.privacy import sanitize_for_external
from tests.test_nova_activity_context import _snapshot

LEVELS = {"os": "not_started", "dsa": "learning", "ml": "comfortable"}
PLAIN = {"os": "never learnt", "dsa": "still learning", "ml": "comfortable"}
KNOWLEDGE_IDS = ["knowledge-os-unknown", "knowledge-os-not-started", "knowledge-os-learning", "knowledge-os-comfortable"]
LEAKED_REPLY = "your OS track is still at the not_started stage"


def _text(messages: list[dict]) -> str:
    return "\n".join(str(m.get("content", "")) for m in messages)


# --------------------------------------------------------------------------- #
# Conversion
# --------------------------------------------------------------------------- #


def test_level_words():
    assert LEVEL_WORDS == {"not_started": "never learnt", "learning": "still learning", "comfortable": "comfortable"}


def test_levels_in_plain_words_copies_and_drops_unknown_values():
    snap = {"knowledge_levels": {**LEVELS, "web": "expert"}, "other": 1}
    out = levels_in_plain_words(snap)
    assert out == {"knowledge_levels": PLAIN, "other": 1}
    assert snap["knowledge_levels"]["os"] == "not_started"  # the input is not changed


def test_snapshot_without_levels_is_returned_as_is():
    snap = {"other": 1}
    assert levels_in_plain_words(snap) is snap


def test_stored_values_stay_raw_in_the_snapshot():
    assert _snapshot(knowledge_levels=LEVELS).model_dump()["knowledge_levels"] == LEVELS


# --------------------------------------------------------------------------- #
# Every path to the model
# --------------------------------------------------------------------------- #


def test_chat_facts_message_uses_plain_words():
    content = chat_service._facts_message(_snapshot(knowledge_levels=LEVELS).model_dump(mode="json"))["content"]
    assert json.dumps(PLAIN) in content
    assert "not_started" not in content


def test_ask_nova_sends_no_raw_level_anywhere():
    groq = MagicMock()
    groq.chat.completions.create.return_value.choices = [MagicMock(message=MagicMock(content='{"type":"chat","message":"ok"}'))]
    chat_service.ask_nova(groq, _snapshot(knowledge_levels=LEVELS).model_dump(mode="json"), "OS interview plan?", [])
    sent = _text(groq.chat.completions.create.call_args.kwargs["messages"])
    assert "never learnt" in sent and "still learning" in sent
    assert "not_started" not in sent


def test_initial_suggestions_use_plain_words():
    groq = MagicMock()
    groq.chat.completions.create.return_value.choices = [MagicMock(message=MagicMock(content='{"suggestions":[]}'))]
    chat_service.generate_initial_suggestions(groq, _snapshot(knowledge_levels=LEVELS).model_dump(mode="json"))
    sent = _text(groq.chat.completions.create.call_args.kwargs["messages"])
    assert "never learnt" in sent and "not_started" not in sent


@pytest.mark.parametrize("tier", [1, 2, 3])
def test_todays_plan_uses_plain_words_in_every_tier(tier):
    facts = _snapshot(knowledge_levels=LEVELS)
    snapshot_dict = facts.model_dump(mode="json") if tier == 1 else _compress_snapshot(facts, tier)
    sent = _text(_build_messages(snapshot_dict))
    assert json.dumps(PLAIN) in sent
    assert "not_started" not in sent


def test_tiered_builder_output_uses_plain_words():
    messages, _tier = _build_messages_tiered(_snapshot(knowledge_levels=LEVELS), "openai/gpt-oss-120b")
    sent = _text(messages)
    assert "never learnt" in sent and "not_started" not in sent


def test_prompt_quotes_no_stored_value():
    for raw in ("not_started", "knowledge_levels"):
        assert raw not in NOVA_SYSTEM_PROMPT
    for words in ("never learnt", "still learning", "comfortable", "Not listed"):
        assert words in NOVA_SYSTEM_PROMPT


# --------------------------------------------------------------------------- #
# The evals catch raw values
# --------------------------------------------------------------------------- #


def _scenario(sid: str) -> dict:
    return next(s for s in SCENARIOS if s["id"] == sid)


def _reply(message: str) -> dict:
    return {"type": "chat", "message": message, "data": None, "suggestions": [], "proposed_facts": []}


def test_all_four_knowledge_scenarios_exist():
    assert {s["id"] for s in SCENARIOS} >= set(KNOWLEDGE_IDS)


@pytest.mark.parametrize("sid", KNOWLEDGE_IDS)
def test_the_real_leaked_reply_fails(sid):
    results = score_mechanical(_scenario(sid)["expect"], _reply(LEAKED_REPLY))
    leak = next(r for r in results if r.rule == "must_not_contain")
    assert not leak.passed and "not_started" in leak.detail


@pytest.mark.parametrize("sid", KNOWLEDGE_IDS)
@pytest.mark.parametrize("raw", ["not_started", "knowledge_levels", "Your OS is marked as never learnt"])
def test_raw_values_fail_every_knowledge_scenario(sid, raw):
    results = score_mechanical(_scenario(sid)["expect"], _reply(f"Basics first, then interview questions? ({raw})"))
    assert not next(r for r in results if r.rule == "must_not_contain").passed


@pytest.mark.parametrize("sid", KNOWLEDGE_IDS)
def test_raw_value_in_a_suggestion_also_fails(sid):
    reply = _reply("Basics first?")
    reply["suggestions"] = ["Plan my not_started OS basics"]
    assert not next(r for r in score_mechanical(_scenario(sid)["expect"], reply) if r.rule == "must_not_contain").passed


def test_natural_reply_passes_the_leak_check():
    reply = _reply("You haven't done OS yet, so the basics come first. Want me to plan those?")
    for sid in KNOWLEDGE_IDS:
        assert next(r for r in score_mechanical(_scenario(sid)["expect"], reply) if r.rule == "must_not_contain").passed


# --------------------------------------------------------------------------- #
# Track names that are not safe to send are left out (the sanitizer never redacts keys)
# --------------------------------------------------------------------------- #

EMAIL_TRACK = "notes for priya.s@example.com"
PHONE_TRACK = "call me on +91 98765 43210"
LONG_TRACK = "a" * 41
UNSAFE = {EMAIL_TRACK: "learning", PHONE_TRACK: "not_started", LONG_TRACK: "comfortable"}
WITH_UNSAFE = {**LEVELS, **UNSAFE}
LEAKS = ("priya", "example.com", "98765", "43210", LONG_TRACK)


def _assert_only_safe_tracks(sent: str) -> None:
    assert json.dumps(PLAIN) in sent
    for leak in LEAKS:
        assert leak not in sent


def test_unsafe_track_names_are_left_out_and_stored_values_stay():
    snap = {"knowledge_levels": dict(WITH_UNSAFE)}
    assert levels_in_plain_words(snap)["knowledge_levels"] == PLAIN
    assert snap["knowledge_levels"] == WITH_UNSAFE
    assert _snapshot(knowledge_levels=WITH_UNSAFE).model_dump()["knowledge_levels"] == WITH_UNSAFE


def test_track_name_of_exactly_40_characters_is_kept():
    assert levels_in_plain_words({"knowledge_levels": {"b" * 40: "learning"}})["knowledge_levels"] == {
        "b" * 40: "still learning"
    }


def test_chat_facts_message_leaves_out_unsafe_tracks():
    content = chat_service._facts_message(_snapshot(knowledge_levels=WITH_UNSAFE).model_dump(mode="json"))["content"]
    _assert_only_safe_tracks(content)


def test_ask_nova_leaves_out_unsafe_tracks():
    groq = MagicMock()
    groq.chat.completions.create.return_value.choices = [MagicMock(message=MagicMock(content='{"type":"chat","message":"ok"}'))]
    chat_service.ask_nova(groq, _snapshot(knowledge_levels=WITH_UNSAFE).model_dump(mode="json"), "OS plan?", [])
    _assert_only_safe_tracks(_text(groq.chat.completions.create.call_args.kwargs["messages"]))


def test_initial_suggestions_leave_out_unsafe_tracks():
    groq = MagicMock()
    groq.chat.completions.create.return_value.choices = [MagicMock(message=MagicMock(content='{"suggestions":[]}'))]
    chat_service.generate_initial_suggestions(groq, _snapshot(knowledge_levels=WITH_UNSAFE).model_dump(mode="json"))
    _assert_only_safe_tracks(_text(groq.chat.completions.create.call_args.kwargs["messages"]))


@pytest.mark.parametrize("tier", [1, 2, 3])
@pytest.mark.parametrize("sanitized_first", [False, True], ids=["raw", "sanitized_first"])
def test_todays_plan_leaves_out_unsafe_tracks_in_every_tier(tier, sanitized_first):
    """Both ways a snapshot reaches _build_messages: as is, and already sanitized (what
    _build_messages_tiered passes), which redacts values but leaves the track keys."""
    facts = _snapshot(knowledge_levels=WITH_UNSAFE)
    snapshot_dict = facts.model_dump(mode="json") if tier == 1 else _compress_snapshot(facts, tier)
    if sanitized_first:
        snapshot_dict = sanitize_for_external(snapshot_dict)
    _assert_only_safe_tracks(_text(_build_messages(snapshot_dict)))


@pytest.mark.parametrize("tier", [1, 2, 3])
def test_tiered_builder_leaves_out_unsafe_tracks_whatever_the_tier(tier, monkeypatch):
    from nova.services import reasoning_service

    # Force the tier: every earlier tier counts as over the cap.
    counts = iter([reasoning_service.GROQ_TPM_CAP + 1] * (tier - 1) + [0])
    monkeypatch.setattr(reasoning_service, "_count_tokens", lambda _m, _model: next(counts))
    messages, used = _build_messages_tiered(_snapshot(knowledge_levels=WITH_UNSAFE), "openai/gpt-oss-120b")
    assert used == tier
    _assert_only_safe_tracks(_text(messages))
