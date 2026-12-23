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
