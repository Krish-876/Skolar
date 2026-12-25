"""Keeps a student's starter-suggestions call from competing with their chat on one Groq key.

The app asks for starter suggestions when the chat page opens with no saved chat, so a student
who types at once sends their first message while that call is still running. Both used the
primary key, which has a small per-minute token limit, and the facts block alone is several
thousand tokens: the chat call could get a 429 because of the suggestions call.

So, per student:
- a suggestions request that finds a chat request running makes no model call (the app shows
  starter suggestions only before the first message, so they would not be shown anyway);
- a chat request that finds a suggestions model call running starts on the backup key.

In memory, per process, like the sessions.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from threading import Lock

_LOCK = Lock()
_CHATS: dict[str, int] = {}  # user_id -> chat requests running
_SUGGESTIONS: dict[str, int] = {}  # user_id -> suggestions model calls running


@contextmanager
def _running(counts: dict[str, int], user_id: str) -> Iterator[None]:
    with _LOCK:
        counts[user_id] = counts.get(user_id, 0) + 1
    try:
        yield
    finally:
        with _LOCK:
            left = counts.get(user_id, 1) - 1
            if left > 0:
                counts[user_id] = left
            else:
                counts.pop(user_id, None)


def chat_running(user_id: str):
    """Hold for the whole chat request."""
    return _running(_CHATS, user_id)


def suggestions_running(user_id: str):
    """Hold for the suggestions model call."""
    return _running(_SUGGESTIONS, user_id)


def is_chat_running(user_id: str) -> bool:
    with _LOCK:
        return user_id in _CHATS


def are_suggestions_running(user_id: str) -> bool:
    with _LOCK:
        return user_id in _SUGGESTIONS


def clear() -> None:
    """Test isolation helper."""
    with _LOCK:
        _CHATS.clear()
        _SUGGESTIONS.clear()
