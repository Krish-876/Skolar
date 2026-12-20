"""Offline tests for the optional advisor prompt: no network, no API keys."""

import re
import sys
from pathlib import Path
from unittest.mock import MagicMock

import pytest

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from nova.evals import run_evals  # noqa: E402
from nova.evals.scenarios import make_snapshot  # noqa: E402
from nova.evals.scenarios_advisor import ADVISOR_SCENARIOS  # noqa: E402
from nova.evals.scoring import validate_expect  # noqa: E402
from nova.prompts.nova_advisor_prompt import ADVISOR_PROMPT_ADDENDUM  # noqa: E402
from nova.schemas.chat import ChatTurn  # noqa: E402
from nova.schemas.facts_snapshot import FactsSnapshot  # noqa: E402
from nova.services import chat_service  # noqa: E402


def _client():
    client = MagicMock()
    client.chat.completions.create.return_value.choices = [
        MagicMock(message=MagicMock(content='{"type": "chat", "message": "ok", "suggestions": []}'))
    ]
    return client


def _system_prompt_sent(client) -> str:
    messages = client.chat.completions.create.call_args.kwargs["messages"]
    assert messages[0]["role"] == "system"
    return messages[0]["content"]


def _ask(client, monkeypatch, flag):
    if flag is None:
        monkeypatch.delenv("NOVA_ADVISOR_PROMPT", raising=False)
    else:
        monkeypatch.setenv("NOVA_ADVISOR_PROMPT", flag)
    return chat_service.ask_nova(client, make_snapshot(), "hi", [])


def test_off_by_default(monkeypatch):
    client = _client()
    _ask(client, monkeypatch, None)
    sent = _system_prompt_sent(client)
    assert ADVISOR_PROMPT_ADDENDUM not in sent
    assert sent == chat_service.NOVA_SYSTEM_PROMPT + "\n\n" + chat_service.STRUCTURED_FORMAT_INSTRUCTIONS


@pytest.mark.parametrize("value", ["false", "0", "", "no"])
def test_falsy_values_keep_it_off(monkeypatch, value):
    client = _client()
    _ask(client, monkeypatch, value)
    assert ADVISOR_PROMPT_ADDENDUM not in _system_prompt_sent(client)


@pytest.mark.parametrize("value", ["true", "TRUE", "1"])
def test_addendum_appended_after_base_prompt_when_on(monkeypatch, value):
    client = _client()
    _ask(client, monkeypatch, value)
    sent = _system_prompt_sent(client)
    base = chat_service.NOVA_SYSTEM_PROMPT + "\n\n" + chat_service.STRUCTURED_FORMAT_INSTRUCTIONS
    assert sent == base + "\n\n" + ADVISOR_PROMPT_ADDENDUM


def test_token_estimate_includes_addendum(monkeypatch):
    sent_messages = []

    def capture(client):
        sent_messages.append(client.chat.completions.create.call_args.kwargs["messages"])

    off, on = _client(), _client()
    _ask(off, monkeypatch, "false")
    capture(off)
    _ask(on, monkeypatch, "true")
    capture(on)
    diff = chat_service._estimate_tokens(sent_messages[1]) - chat_service._estimate_tokens(sent_messages[0])
    assert diff >= len(ADVISOR_PROMPT_ADDENDUM) // 4 - 1 > 0


def test_tpm_cap_fallback_triggers_with_addendum(monkeypatch):
    """A payload just under the cap routes to Groq primary when off, and to the backup when on."""
    base = chat_service._estimate_tokens(
        [{"content": chat_service.NOVA_SYSTEM_PROMPT + "\n\n" + chat_service.STRUCTURED_FORMAT_INSTRUCTIONS}]
    )
    facts_len = len(chat_service._facts_message(make_snapshot())["content"])
    headroom_chars = (chat_service.GROQ_TPM_CAP - base) * 4 - facts_len
    # question that leaves less headroom than the addendum needs
    question_len = headroom_chars - len(ADVISOR_PROMPT_ADDENDUM) // 2 - 10
    if question_len <= 0 or question_len > chat_service.MAX_INPUT_CHARS:
        pytest.skip("base prompt leaves no usable headroom for this check")
    question = "x" * question_len

    monkeypatch.delenv("NOVA_ADVISOR_PROMPT", raising=False)
    primary, backup = _client(), _client()
    chat_service.ask_nova(primary, make_snapshot(), question, [], groq_backup=backup)
    assert primary.chat.completions.create.called and not backup.chat.completions.create.called

    monkeypatch.setenv("NOVA_ADVISOR_PROMPT", "true")
    primary, backup = _client(), _client()
    chat_service.ask_nova(primary, make_snapshot(), question, [], groq_backup=backup)
    assert backup.chat.completions.create.called and not primary.chat.completions.create.called


def test_addendum_keeps_core_rules():
    assert "Never invent facts" in ADVISOR_PROMPT_ADDENDUM
    assert "one clear recommendation" in ADVISOR_PROMPT_ADDENDUM


# --- advisor scenarios ---------------------------------------------------------


def test_advisor_scenarios_well_formed():
    assert 8 <= len(ADVISOR_SCENARIOS) <= 10
    ids = [s["id"] for s in ADVISOR_SCENARIOS]
    assert len(ids) == len(set(ids))
    assert all(re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", i) for i in ids)
    for s in ADVISOR_SCENARIOS:
        FactsSnapshot.model_validate(s["snapshot"])
        for turn in s["history"]:
            ChatTurn(**turn)
        assert s["expect"] and validate_expect(s["expect"]) == []
        assert len(s["expect"].get("judge", [])) <= 3


def test_suite_flag_runs_only_advisor_scenarios(monkeypatch):
    seen = []
    monkeypatch.setattr("nova.services.clients.get_clients", lambda: (None, MagicMock(), None))
    monkeypatch.setattr(
        run_evals,
        "run_scenario",
        lambda scenario, *a, **k: seen.append(scenario["id"]) or {"id": scenario["id"], "error": None, "rules": []},
    )
    monkeypatch.setattr(run_evals, "print_table", lambda results: None)

    assert run_evals.main(["--suite", "advisor", "--pause", "0"]) == 0
    assert seen == [s["id"] for s in ADVISOR_SCENARIOS]

    seen.clear()
    assert run_evals.main(["--pause", "0"]) == 0
    assert len(seen) == len(run_evals.SCENARIOS)
    assert not any(i.startswith("advisor-") for i in seen)


def test_advisor_leak_rule_flags_table_names_not_database_subjects():
    from nova.evals.scoring import score_mechanical

    leaks = ADVISOR_SCENARIOS[0]["expect"]["must_not_mention"]
    expect = {"must_not_mention": leaks}
    ok = {"message": "Start with Database Management Systems. The schema of a relation is fair game.", "data": None}
    assert score_mechanical(expect, ok)[0].passed
    for bad in ("I read user_subjects for that", "per staleness_tracker you are behind"):
        assert not score_mechanical(expect, {"message": bad, "data": None})[0].passed
