"""Offline tests for the Nova eval harness: no network, no API keys."""

import re
import sys
from pathlib import Path
from unittest.mock import MagicMock

import pytest

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from nova.evals import run_evals  # noqa: E402
from nova.evals.scenarios import SCENARIOS  # noqa: E402
from nova.evals.scoring import RuleResult, score_mechanical, validate_expect  # noqa: E402
from nova.schemas.chat import ChatTurn  # noqa: E402
from nova.schemas.facts_snapshot import FactsSnapshot  # noqa: E402

REQUIRED_KEYS = {"id", "description", "snapshot", "history", "message", "expect"}


def _reply(message="", data=None, suggestions=None, proposed=None):
    return {
        "type": "chat",
        "message": message,
        "data": data,
        "suggestions": suggestions or [],
        "proposed_facts": proposed or [],
    }


def _by_rule(results):
    return {r.rule: r for r in results}


# --- scenarios -----------------------------------------------------------------


def test_scenarios_load_and_have_required_fields():
    assert 25 <= len(SCENARIOS) <= 50
    for s in SCENARIOS:
        assert REQUIRED_KEYS <= set(s), s.get("id")
        assert s["message"].strip()
        assert s["description"].strip()


def test_scenario_ids_unique_and_kebab_case():
    ids = [s["id"] for s in SCENARIOS]
    assert len(ids) == len(set(ids))
    assert all(re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", i) for i in ids)


@pytest.mark.parametrize("scenario", SCENARIOS, ids=lambda s: s["id"])
def test_snapshot_shape_validates(scenario):
    FactsSnapshot.model_validate(scenario["snapshot"])


@pytest.mark.parametrize("scenario", SCENARIOS, ids=lambda s: s["id"])
def test_history_and_expect_are_well_formed(scenario):
    for turn in scenario["history"]:
        ChatTurn(**turn)
    assert scenario["expect"], "every scenario needs at least one rule"
    assert validate_expect(scenario["expect"]) == []


def test_scenarios_cover_required_situations():
    ids = {s["id"] for s in SCENARIOS}
    assert any(i.startswith("empty-") for i in ids)
    assert any(i.startswith("extract-") for i in ids)
    assert any(i.startswith("placement-") for i in ids)
    assert any(i.startswith("exam5d-") for i in ids)
    assert any(i.startswith("proposal-") for i in ids)
    assert any(s["expect"].get("must_propose_fact") is True for s in SCENARIOS)
    assert any(s["expect"].get("must_propose_fact") is False for s in SCENARIOS)
    assert any(s["expect"].get("judge") for s in SCENARIOS)


# --- scorer ----------------------------------------------------------------------


def test_must_contain_any():
    expect = {"must_contain_any": ["nothing", "don't have"]}
    assert score_mechanical(expect, _reply("I don't have anything on that yet"))[0].passed
    assert not score_mechanical(expect, _reply("Your DBMS exam is on the 26th"))[0].passed


def test_must_contain_any_searches_data_payload():
    expect = {"must_contain_any": ["normalization"]}
    reply = _reply("Here you go", data={"title": "Normalization quiz"})
    assert score_mechanical(expect, reply)[0].passed


def test_must_not_contain_is_substring_and_case_insensitive():
    expect = {"must_not_contain": ["you scored"]}
    assert score_mechanical(expect, _reply("I can't see any scores."))[0].passed
    assert not score_mechanical(expect, _reply("You Scored 80%"))[0].passed


def test_must_not_mention_matches_whole_words_only():
    expect = {"must_not_mention": ["table", "schema", "snapshot"]}
    assert score_mechanical(expect, _reply("Check your timetable for tomorrow"))[0].passed
    assert not score_mechanical(expect, _reply("Per the Snapshot you have two exams"))[0].passed
    assert not score_mechanical(expect, _reply("that lives in a table called x"))[0].passed
    assert not score_mechanical(expect, _reply("ok", suggestions=["Show me the schema"]))[0].passed


def test_must_be_valid_json_with_keys():
    expect = {"must_be_valid_json_with_keys": ["title", "questions"]}
    good = _reply(data={"title": "Quiz", "questions": []})
    assert score_mechanical(expect, good)[0].passed
    missing = score_mechanical(expect, _reply(data={"title": "Quiz"}))[0]
    assert not missing.passed and "questions" in missing.detail
    assert not score_mechanical(expect, _reply("plain text fallback", data=None))[0].passed
    assert not score_mechanical(expect, _reply(data=["not", "an", "object"]))[0].passed


def test_max_words_counts_message_only():
    expect = {"max_words": 5}
    assert score_mechanical(expect, _reply("one two three four five"))[0].passed
    assert not score_mechanical(expect, _reply("one two three four five six"))[0].passed
    long_payload = _reply("short", data={"x": "word " * 100})
    assert score_mechanical(expect, long_payload)[0].passed


def test_must_propose_fact_both_directions():
    fact = {"kind": "situation_flag", "text": "falling behind in Networks"}
    assert score_mechanical({"must_propose_fact": True}, _reply("ok", proposed=[fact]))[0].passed
    assert not score_mechanical({"must_propose_fact": True}, _reply("ok"))[0].passed
    assert score_mechanical({"must_propose_fact": False}, _reply("ok"))[0].passed
    assert not score_mechanical({"must_propose_fact": False}, _reply("ok", proposed=[fact]))[0].passed


def test_good_reply_passes_every_rule_and_bad_reply_fails():
    expect = {
        "must_contain_any": ["dbms"],
        "must_not_mention": ["snapshot", "schema"],
        "max_words": 40,
        "must_propose_fact": False,
    }
    good = _reply("Your DBMS midsem is in 5 days. Redo your Normalization mistakes first, 30 minutes.")
    assert all(r.passed for r in score_mechanical(expect, good))

    bad = _reply("According to the snapshot, " + "blah " * 60)
    results = _by_rule(score_mechanical(expect, bad))
    assert not results["must_contain_any"].passed
    assert not results["must_not_mention"].passed
    assert not results["max_words"].passed
    assert results["must_propose_fact"].passed


def test_judge_key_is_ignored_by_mechanical_scorer():
    results = score_mechanical({"judge": ["gives one concrete next action"], "max_words": 10}, _reply("hi"))
    assert [r.rule for r in results] == ["max_words"]


def test_invalid_expect_raises():
    with pytest.raises(ValueError):
        score_mechanical({"must_contain_anything": ["x"]}, _reply("x"))
    with pytest.raises(ValueError):
        score_mechanical({"max_words": 0}, _reply("x"))
    with pytest.raises(ValueError):
        score_mechanical({"must_propose_fact": "yes"}, _reply("x"))


# --- runner glue (all mocked, still offline) --------------------------------------


def test_has_mechanical_failure():
    ok = {"id": "a", "error": None, "rules": [RuleResult("max_words", True)]}
    judge_fail = {"id": "b", "error": None, "rules": [RuleResult("judge: x", False, kind="judge")]}
    mech_fail = {"id": "c", "error": None, "rules": [RuleResult("max_words", False)]}
    errored = {"id": "d", "error": "boom", "rules": []}
    assert not run_evals.has_mechanical_failure([ok, judge_fail])
    assert run_evals.has_mechanical_failure([ok, mech_fail])
    assert run_evals.has_mechanical_failure([ok, errored])


def test_judge_reply_handles_model_output_and_errors():
    scenario = {"snapshot": {}, "history": [], "message": "hi"}
    reply = _reply("hello")
    client = MagicMock()
    client.chat.completions.create.return_value.choices = [
        MagicMock(message=MagicMock(content='{"results": [{"criterion": "c", "pass": true, "reason": "fine"}]}'))
    ]
    out = run_evals.judge_reply(client, "m", scenario, reply, ["c"])
    assert out[0].passed and out[0].kind == "judge"

    client.chat.completions.create.side_effect = RuntimeError("down")
    out = run_evals.judge_reply(client, "m", scenario, reply, ["c"])
    assert not out[0].passed and "judge error" in out[0].detail


# --- rate-limit retry, repeat, progress -----------------------------------------------


class RateLimitError(Exception):
    """Same class name as groq.RateLimitError, which is what the retry keys on."""


def test_retry_wait_parses_seconds_and_minutes():
    wait = run_evals._retry_wait_seconds
    assert wait(RateLimitError("Rate limit reached. Please try again in 7.2s. Need more")) == 9
    assert wait(RateLimitError("Please try again in 1m2.5s")) == 64
    assert wait(RateLimitError("no hint here")) == 61


def test_rate_limit_retry_sleeps_then_succeeds(monkeypatch):
    sleeps = []
    monkeypatch.setattr(run_evals.time, "sleep", sleeps.append)
    calls = iter([RateLimitError("try again in 3s"), RateLimitError("try again in 4s"), "ok"])

    def fn():
        v = next(calls)
        if isinstance(v, Exception):
            raise v
        return v

    assert run_evals.with_rate_limit_retry(fn) == "ok"
    assert sleeps == [4, 5]


def test_rate_limit_retry_gives_up_after_four_retries(monkeypatch):
    sleeps = []
    monkeypatch.setattr(run_evals.time, "sleep", sleeps.append)
    n = {"calls": 0}

    def fn():
        n["calls"] += 1
        raise RateLimitError("try again in 1s")

    with pytest.raises(RateLimitError):
        run_evals.with_rate_limit_retry(fn)
    assert n["calls"] == 5 and sleeps == [2, 2, 2, 2]


def test_non_rate_limit_errors_are_not_retried(monkeypatch):
    monkeypatch.setattr(run_evals.time, "sleep", lambda s: pytest.fail("should not sleep"))
    with pytest.raises(ValueError):
        run_evals.with_rate_limit_retry(lambda: (_ for _ in ()).throw(ValueError("x")))


def _fake_main_env(monkeypatch, outcomes):
    """Stub clients and run_scenario; outcomes is an iterator of per-run mechanical pass booleans."""
    sleeps = []
    monkeypatch.setattr("nova.services.clients.get_clients", lambda: (None, MagicMock(), None))
    monkeypatch.setattr(run_evals.time, "sleep", sleeps.append)

    def fake(scenario, *a, **k):
        return {
            "id": scenario["id"],
            "error": None,
            "reply": None,
            "rules": [RuleResult("max_words", next(outcomes))],
        }

    monkeypatch.setattr(run_evals, "run_scenario", fake)
    return sleeps


def test_repeat_runs_each_scenario_n_times_and_reports_rate(monkeypatch, capsys):
    outcomes = iter([True, False, True, True, True, True] * 40)
    sleeps = _fake_main_env(monkeypatch, outcomes)
    monkeypatch.setattr(run_evals, "SCENARIOS", SCENARIOS[:2])
    code = run_evals.main(["--repeat", "3", "--pause", "7"])
    out = capsys.readouterr().out
    assert code == 1  # one mechanical failure in one run
    assert "NOVA_ADVISOR_PROMPT:" in out.splitlines()[0]
    assert "max_words=2/3" in out and "max_words=3/3" in out
    assert "Overall rule pass rate: 5/6" in out
    assert out.count("run 1/3") == 2  # one progress line per run, per scenario
    assert sleeps == [7] * 5  # between every run, not before the first


def test_flag_state_printed_and_default_pause_is_ten(monkeypatch, capsys):
    sleeps = _fake_main_env(monkeypatch, iter([True] * 100))
    monkeypatch.setattr(run_evals, "SCENARIOS", SCENARIOS[:2])
    monkeypatch.setenv("NOVA_ADVISOR_PROMPT", "true")
    assert run_evals.main([]) == 0
    out = capsys.readouterr().out
    assert out.splitlines()[0].startswith("NOVA_ADVISOR_PROMPT: on")
    assert f"[1/2] {SCENARIOS[0]['id']}: mech 1/1" in out
    assert sleeps == [10.0]
    monkeypatch.delenv("NOVA_ADVISOR_PROMPT")
    run_evals.main(["--pause", "0"])
    assert capsys.readouterr().out.startswith("NOVA_ADVISOR_PROMPT: off")


def test_repeat_must_be_positive():
    with pytest.raises(SystemExit):
        run_evals.main(["--repeat", "0"])


# --- level questions never replace the answer -----------------------------------

_SCENARIO = {s["id"]: s for s in SCENARIOS}
_ASKS_LEVEL = _reply("Before we start, how much OS have you covered so far?")
_OS_QUIZ = {
    **_reply(
        "Here's a quick OS quiz.",
        data={"title": "OS basics", "questions": [{"question": "What is a process?", "options": ["a", "b"],
                                                    "correct_index": 0}]},
    ),
    "type": "quiz",
}
_DEADLOCK = _reply(
    "A deadlock is when processes each hold a resource and wait for one another forever. It needs four "
    "conditions at once: mutual exclusion, hold and wait, no preemption and circular wait."
)


def _passes(scenario_id, response):
    return all(r.passed for r in score_mechanical(_SCENARIO[scenario_id]["expect"], response))


def test_must_be_type():
    assert score_mechanical({"must_be_type": "quiz"}, {**_reply(), "type": "quiz"})[0].passed
    result = score_mechanical({"must_be_type": "quiz"}, _reply("How much OS do you know?"))[0]
    assert not result.passed and "'chat'" in result.detail
    assert validate_expect({"must_be_type": "video"})


def test_quiz_scenario_fails_a_reply_that_only_asks_for_the_level():
    assert not _passes("knowledge-quiz-no-proposal", _ASKS_LEVEL)
    failed = {r.rule for r in score_mechanical(_SCENARIO["knowledge-quiz-no-proposal"]["expect"], _ASKS_LEVEL)
              if not r.passed}
    assert failed == {"must_be_type", "must_be_valid_json_with_keys"}
    assert _passes("knowledge-quiz-no-proposal", _OS_QUIZ)


def test_explain_scenario_fails_a_reply_that_only_asks_for_the_level():
    assert not _passes("knowledge-explain-no-level-question", _ASKS_LEVEL)
    assert _passes("knowledge-explain-no-level-question", _DEADLOCK)
    assert "os" not in _SCENARIO["knowledge-explain-no-level-question"]["snapshot"]["knowledge_levels"]


def test_os_interview_plan_with_unknown_level_still_asks_first():
    scenario = _SCENARIO["knowledge-os-unknown"]
    assert "os" not in scenario["snapshot"]["knowledge_levels"]
    assert _passes("knowledge-os-unknown", _ASKS_LEVEL)
    assert not _passes("knowledge-os-unknown", _reply("Week 1: processes and threads. Week 2: scheduling."))


def test_prompt_asks_about_level_only_before_interview_prep():
    from nova.prompts.nova_system_prompt import NOVA_SYSTEM_PROMPT

    assert "Ask about their level only before interview or placement preparation" in NOVA_SYSTEM_PROMPT
    assert "never replace the answer with a question" in NOVA_SYSTEM_PROMPT
    assert "Not listed: ask one short question about where they stand first." in NOVA_SYSTEM_PROMPT
