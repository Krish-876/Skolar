import sys
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import MagicMock, patch

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import nova.__main__ as cli_main  # noqa: E402
from nova.schemas.api import ChatResponse  # noqa: E402
from nova.schemas.chat import ChatTurn  # noqa: E402
from nova.schemas.facts_snapshot import FactsSnapshot  # noqa: E402
from nova.services.chat_service import ParsedChatResponse  # noqa: E402
from shared.privacy import sanitize_for_external  # noqa: E402


def test_cli_main_extracts_message_string_into_history(monkeypatch, capsys):
    test_user_id = "test-user-cli"
    monkeypatch.setattr(sys, "argv", ["nova_agent.py", test_user_id])

    fake_supabase = MagicMock()
    fake_groq = MagicMock()
    monkeypatch.setattr(cli_main, "get_clients", lambda: (fake_supabase, fake_groq, None))
    monkeypatch.setattr(cli_main, "get_supabase_credentials", lambda: ("http://fake", "key"))
    monkeypatch.setattr(cli_main, "start_facts_listener_threaded", MagicMock())

    mock_facts_state = MagicMock()
    mock_facts_snapshot = MagicMock()
    mock_facts_snapshot.model_dump.return_value = {"user_id": test_user_id}
    mock_facts_state.get.return_value = (mock_facts_snapshot, {})
    monkeypatch.setattr(cli_main, "FactsState", lambda _sb, _uid: mock_facts_state)

    # Input: one question, then EOFError to break loop
    user_inputs = iter(["Explain quicksort"])

    def mock_input(_prompt=""):
        try:
            return next(user_inputs)
        except StopIteration:
            raise EOFError

    monkeypatch.setattr("builtins.input", mock_input)

    parsed_response = ParsedChatResponse(
        response=ChatResponse(
            type="chat",
            message="Quicksort is a divide-and-conquer sorting algorithm.",
            data=None,
            suggestions=["Give me an example"],
        ),
        raw_proposed_facts=[],
    )

    with patch("nova.__main__.ask_nova", return_value=parsed_response) as mock_ask:
        with patch("nova.__main__.ChatTurn", wraps=ChatTurn) as mock_chat_turn:
            cli_main.main()

    assert mock_ask.called
    captured = capsys.readouterr().out
    # CLI must print the message string, not the ParsedChatResponse object representation
    assert "Quicksort is a divide-and-conquer sorting algorithm." in captured
    assert "ParsedChatResponse" not in captured

    # Verify ChatTurn received str for role="assistant", not ParsedChatResponse
    assistant_calls = [
        call for call in mock_chat_turn.call_args_list if call.kwargs.get("role") == "assistant"
    ]
    assert len(assistant_calls) == 1
    assert assistant_calls[0].kwargs["content"] == "Quicksort is a divide-and-conquer sorting algorithm."
    assert isinstance(assistant_calls[0].kwargs["content"], str)


def test_chat_turn_accepts_str_only():
    turn = ChatTurn(role="assistant", content="Direct string content")
    assert isinstance(turn.content, str)


def test_cli_main_serializes_real_facts_snapshot_for_ask_nova(monkeypatch):
    monkeypatch.setattr(sys, "argv", ["nova_agent.py", "test-user-cli"])
    monkeypatch.setattr(cli_main, "get_clients", lambda: (MagicMock(), MagicMock(), None))
    monkeypatch.setattr(cli_main, "get_supabase_credentials", lambda: ("http://fake", "key"))
    monkeypatch.setattr(cli_main, "start_facts_listener_threaded", MagicMock())

    snapshot = FactsSnapshot(
        snapshot_taken_at=datetime(2026, 12, 20, 12, 0, tzinfo=timezone.utc),
        full_name="Asha",
        academic_year=2,
        branch="CSE",
        current_semester=4,
        dual_branch=None,
        study_capacity=None,
        user_subjects=[],
        user_subject_exams=[],
        capacity_today=[],
        staleness_tracker=[],
        standing_flags=[],
        situation_flags=[],
        nova_history=[],
        career_units=[],
        question_results=[],
        user_topic_weights=[],
        study_plans=[],
        topics=[],
    )
    mock_facts_state = MagicMock()
    mock_facts_state.get.return_value = (snapshot, {})
    monkeypatch.setattr(cli_main, "FactsState", lambda _sb, _uid: mock_facts_state)

    user_inputs = iter(["Explain rolling friction"])

    def mock_input(_prompt=""):
        try:
            return next(user_inputs)
        except StopIteration:
            raise EOFError

    monkeypatch.setattr("builtins.input", mock_input)
    parsed_response = ParsedChatResponse(
        response=ChatResponse(type="chat", message="Ok", data=None, suggestions=[]),
        raw_proposed_facts=[],
    )

    with patch("nova.__main__.ask_nova", return_value=parsed_response) as mock_ask:
        cli_main.main()

    passed_snapshot = mock_ask.call_args.args[1]
    assert isinstance(passed_snapshot["snapshot_taken_at"], str)
    assert sanitize_for_external(passed_snapshot)["snapshot_taken_at"] == passed_snapshot["snapshot_taken_at"]
