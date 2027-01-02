"""
Per-user session state: FactsState cache + chat history + last good
reasoning plan.

In-memory dict, same as __main__.py's history: list[ChatTurn] was
per-process. Fine for one worker/dev; swap _STORE for Redis before running
more than one uvicorn worker or scaling past a single instance - an
in-memory dict won't survive a restart or be shared across processes.

Chat history and the last good plan are also saved in the database
(nova_chat_messages, nova_why_log): a new session loads them, so a restart
or an idle eviction loses nothing but the facts cache.

Sessions idle for SESSION_IDLE_SECONDS are removed on the next lookup.

Clearing history vs replies still being generated: each user has a history
guard (an epoch and a lock). A request takes the epoch when it starts; it
saves its turn only if the epoch is unchanged, checked under the lock that
the clear also holds while it deletes. So a reply that was in flight when
the student cleared the chat is never saved, in the database or in memory,
and a session being created while history is cleared starts empty.
"""
import logging
import time
from collections.abc import Callable
from concurrent.futures import Future
from dataclasses import dataclass, field
from threading import Lock

from nova.schemas.chat import ChatTurn
from nova.services import chat_history_service
from nova.services.chat_service import trim_history
from nova.services.facts_state import FactsState

logger = logging.getLogger(__name__)

SESSION_IDLE_SECONDS = 2 * 60 * 60


@dataclass
class UserSession:
    facts_state: FactsState
    history: list[ChatTurn] = field(default_factory=list)
    last_good_plan: dict | None = None
    opening: str | None = None  # Nova's first message in the empty chat, until the student answers it
    last_used: float = field(default_factory=time.monotonic)
    history_lock: Lock = field(default_factory=Lock)

    def remember_turn(self, question: str, answer: str) -> None:
        with self.history_lock:
            self.history[:] = trim_history(
                [*self.history, ChatTurn(role="user", content=question), ChatTurn(role="assistant", content=answer)]
            )

    def history_snapshot(self) -> list[ChatTurn]:
        with self.history_lock:
            return list(self.history)

    def forget_history(self) -> None:
        with self.history_lock:
            self.history.clear()
            self.opening = None


@dataclass
class _HistoryGuard:
    lock: Lock = field(default_factory=Lock)
    epoch: int = 0


_STORE: dict[str, UserSession] = {}
_PENDING: dict[str, Future] = {}  # first-time sessions still being fetched
# One small guard per user ever seen in this process; kept for the process's life so an epoch a
# request captured can never be reset under it.
_GUARDS: dict[str, _HistoryGuard] = {}
_LOCK = Lock()  # guards the dicts only, never held during a fetch


def _guard(user_id: str) -> _HistoryGuard:
    with _LOCK:
        return _GUARDS.setdefault(user_id, _HistoryGuard())


def history_epoch(user_id: str) -> int:
    """Take this when a request starts; pass it to save_turn_if_current."""
    guard = _guard(user_id)
    with guard.lock:
        return guard.epoch


def save_turn_if_current(
    user_id: str,
    epoch: int,
    session: UserSession,
    question_model_text: str,
    answer_model_text: str,
    save: Callable[[], object] | None = None,
) -> bool:
    """Saves (``save``, which handles its own failures) and remembers a turn, unless the history was
    cleared after ``epoch`` was taken. Returns whether the turn was kept."""
    guard = _guard(user_id)
    with guard.lock:
        if guard.epoch != epoch:
            return False
        if save is not None:
            save()
        session.remember_turn(question_model_text, answer_model_text)
        return True


def clear_history(user_id: str, delete: Callable[[], None]) -> None:
    """Bumps the epoch, runs ``delete`` (the database delete; raises on failure) and, only when it
    succeeded, clears the in-memory history of a live session."""
    guard = _guard(user_id)
    with guard.lock:
        guard.epoch += 1
        delete()
        with _LOCK:
            session = _STORE.get(user_id)
        if session is not None:
            session.forget_history()


def get_or_create_session(user_id: str, supabase, clock: Callable[[], float] = time.monotonic) -> UserSession:
    with _LOCK:
        now = clock()
        for idle_id in [uid for uid, s in _STORE.items() if now - s.last_used >= SESSION_IDLE_SECONDS]:
            del _STORE[idle_id]

        session = _STORE.get(user_id)
        if session is not None:
            session.last_used = now
            return session

        pending = _PENDING.get(user_id)
        is_first = pending is None
        if pending is None:
            pending = _PENDING[user_id] = Future()

    if not is_first:
        return pending.result()  # share the first caller's session (or its error)

    try:
        facts_state = FactsState(supabase, user_id, clock=clock)
        facts_state.get()  # initial full fetch
        facts_state.commit()
    except BaseException as e:
        with _LOCK:
            del _PENDING[user_id]
        pending.set_exception(e)
        raise

    # Saved history and plan; each loader logs a warning and returns empty on failure.
    epoch = history_epoch(user_id)
    history = chat_history_service.load_recent_turns(supabase, user_id)
    last_good_plan = chat_history_service.load_last_good_plan(supabase, user_id)

    session = UserSession(facts_state=facts_state, history=history, last_good_plan=last_good_plan, last_used=clock())
    guard = _guard(user_id)
    with guard.lock:
        if guard.epoch != epoch:
            session.history = []  # cleared while loading: what was read may be deleted rows
        with _LOCK:
            _STORE[user_id] = session
            del _PENDING[user_id]
    pending.set_result(session)
    return session
