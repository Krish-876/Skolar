"""
Per-user session state: FactsState cache + chat history + last good
reasoning plan.

In-memory dict, same as __main__.py's history: list[ChatTurn] was
per-process. Fine for one worker/dev; swap _STORE for Redis before running
more than one uvicorn worker or scaling past a single instance - an
in-memory dict won't survive a restart or be shared across processes.

Sessions idle for SESSION_IDLE_SECONDS are removed on the next lookup.
"""
import time
from collections.abc import Callable
from concurrent.futures import Future
from dataclasses import dataclass, field
from threading import Lock

from nova.schemas.chat import ChatTurn
from nova.services.chat_service import trim_history
from nova.services.facts_state import FactsState

SESSION_IDLE_SECONDS = 2 * 60 * 60


@dataclass
class UserSession:
    facts_state: FactsState
    history: list[ChatTurn] = field(default_factory=list)
    last_good_plan: dict | None = None
    last_used: float = field(default_factory=time.monotonic)
    history_lock: Lock = field(default_factory=Lock)

    def remember_turn(self, question: str, answer: str) -> None:
        with self.history_lock:
            self.history[:] = trim_history(
                [*self.history, ChatTurn(role="user", content=question), ChatTurn(role="assistant", content=answer)]
            )


_STORE: dict[str, UserSession] = {}
_PENDING: dict[str, Future] = {}  # first-time sessions still being fetched
_LOCK = Lock()  # guards the two dicts only, never held during a fetch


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

    session = UserSession(facts_state=facts_state, last_used=clock())
    with _LOCK:
        _STORE[user_id] = session
        del _PENDING[user_id]
    pending.set_result(session)
    return session
