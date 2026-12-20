import json
import time
from types import SimpleNamespace

import pytest

from nova.services.chat_service import MAX_INPUT_CHARS, ask_nova
from shared.privacy import PrivacyPolicyError, sanitize_for_external


class FakeGroq:
    def __init__(self):
        self.messages = None
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def create(self, **kwargs):
        self.messages = kwargs["messages"]
        return SimpleNamespace(
            choices=[
                SimpleNamespace(
                    message=SimpleNamespace(
                        content=json.dumps(
                            {
                                "type": "chat",
                                "message": "Safe response",
                                "data": None,
                                "suggestions": [],
                            }
                        )
                    )
                )
            ]
        )


def _message_text(messages):
    return "\n".join(message["content"] for message in messages)


def test_chat_outbound_payload_redacts_structured_and_free_text_pii():
    groq = FakeGroq()
    snapshot = {
        "full_name": "Asha Student",
        "email": "asha.student@example.com",
        "branch": "Computer Science",
        "current_semester": 4,
        "nested": {"phone_number": "+91 98765 43210"},
    }

    ask_nova(
        groq,
        snapshot,
        "Contact me at asha.student@example.com or +91 98765 43210",
        [SimpleNamespace(role="user", content="My roll number is CSE-2024-007")],
    )

    outbound = _message_text(groq.messages)
    assert "Asha Student" not in outbound
    assert "asha.student@example.com" not in outbound
    assert "98765 43210" not in outbound
    assert "CSE-2024-007" not in outbound
    assert "Computer Science" in outbound
    assert "current_semester" in outbound


def test_privacy_shield_preserves_permitted_academic_attributes_and_nested_data():
    payload = {
        "branch": "Mathematics",
        "semester": 3,
        "nested": {"roll_number": "ROLL-22", "topic": "Calculus"},
    }

    safe = sanitize_for_external(payload)

    assert safe["branch"] == "Mathematics"
    assert safe["semester"] == 3
    assert safe["nested"]["roll_number"] == "[REDACTED]"
    assert safe["nested"]["topic"] == "Calculus"


@pytest.mark.parametrize("value", [object(), {"field": object()}])
def test_privacy_shield_fails_closed_for_unsupported_values(value):
    with pytest.raises(PrivacyPolicyError):
        sanitize_for_external(value)


@pytest.mark.parametrize("value", ["Exam date: 2026-11-03", "Solve 12 + 34 = 46"])
def test_privacy_shield_preserves_academic_numeric_text(value):
    assert sanitize_for_external(value) == value


def test_privacy_shield_handles_missing_and_null_values():
    assert sanitize_for_external({"email": None, "phone": None}) == {
        "email": "[REDACTED]",
        "phone": "[REDACTED]",
    }


def test_privacy_shield_adversarial_email_scan_is_linear():
    adversarial = "a." * 10_000
    start = time.perf_counter()
    result = sanitize_for_external(adversarial)
    elapsed = time.perf_counter() - start
    assert result == adversarial
    assert elapsed < 0.2


@pytest.mark.parametrize(
    "text",
    [
        "Explain rolling friction",
        "Roll the dice",
        "Registration for physics exam",
    ],
)
def test_privacy_shield_does_not_redact_non_roll_phrases(text):
    assert sanitize_for_external(text) == text


@pytest.mark.parametrize(
    "text",
    [
        "My roll no: 24A71A0501",
        "Roll number is CSE-2024-007",
        "Registration no. 2024/CS/001",
    ],
)
def test_privacy_shield_redacts_labelled_roll_numbers(text):
    assert "[REDACTED_ROLL_NUMBER]" in sanitize_for_external(text)


def test_ask_nova_rejects_oversized_input_before_sanitizing(monkeypatch):
    groq = FakeGroq()
    called = False

    def _spy(payload):
        nonlocal called
        called = True
        return payload

    monkeypatch.setattr("nova.services.chat_service.sanitize_for_external", _spy)
    with pytest.raises(ValueError, match="maximum length"):
        ask_nova(groq, {}, "x" * (MAX_INPUT_CHARS + 1), [])
    assert called is False
    assert groq.messages is None
