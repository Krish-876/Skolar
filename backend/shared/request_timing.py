"""Per-request step timings, logged as one line when the request ends.

Only step names, durations, short event names and the response status are
logged: never message text, student data, tokens, keys or ids.

RequestTimingMiddleware gives each HTTP request its own RequestTimings in a
context variable. Starlette runs sync dependencies and endpoints in worker
threads with a copy of that context, so ``step()`` and ``event()`` reach the
same object from the auth dependency, the endpoint and the services it calls.
A request is logged only when something called ``set_route()``; everywhere
else (and outside a request, as in tests or the CLI) these calls do nothing.
"""

from __future__ import annotations

import logging
import time
from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from threading import Lock
from typing import Any

logger = logging.getLogger("nova.timing")
# The app sets the root logger to WARNING; these lines are wanted at INFO.
logger.setLevel(logging.INFO)


class RequestTimings:
    def __init__(self) -> None:
        self.route: str | None = None
        self._steps: list[tuple[str, float]] = []
        self._events: list[str] = []
        self._lock = Lock()

    def add_step(self, name: str, ms: float) -> None:
        with self._lock:
            self._steps.append((name, ms))

    def add_event(self, name: str) -> None:
        with self._lock:
            self._events.append(name)

    def steps(self) -> list[tuple[str, float]]:
        with self._lock:
            return list(self._steps)

    def events(self) -> list[str]:
        with self._lock:
            return list(self._events)

    def summary(self, status: int | None, total_ms: float) -> str:
        parts = [f"route={self.route}", f"status={status}", f"total_ms={total_ms:.0f}"]
        parts += [f"{name}_ms={ms:.0f}" for name, ms in self.steps()]
        events = self.events()
        if events:
            parts.append("events=" + ",".join(events))
        return " ".join(parts)


_CURRENT: ContextVar[RequestTimings | None] = ContextVar("request_timings", default=None)


def current() -> RequestTimings | None:
    return _CURRENT.get()


def set_route(name: str) -> None:
    """Marks the current request to be logged under ``name``."""
    timings = _CURRENT.get()
    if timings is not None:
        timings.route = name


@contextmanager
def step(name: str) -> Iterator[None]:
    """Times the block as step ``name`` (recorded even when the block raises)."""
    start = time.perf_counter()
    try:
        yield
    finally:
        timings = _CURRENT.get()
        if timings is not None:
            timings.add_step(name, (time.perf_counter() - start) * 1000)


def event(name: str) -> None:
    """Records a short event name, such as a rate limit or a fallback."""
    timings = _CURRENT.get()
    if timings is not None:
        timings.add_event(name)


class RequestTimingMiddleware:
    """Pure ASGI middleware (no extra task, so the context reaches the endpoint)."""

    def __init__(self, app: Any) -> None:
        self.app = app

    async def __call__(self, scope: Any, receive: Any, send: Any) -> None:
        if scope.get("type") != "http":
            await self.app(scope, receive, send)
            return
        timings = RequestTimings()
        token = _CURRENT.set(timings)
        start = time.perf_counter()
        status: int | None = None

        async def send_with_status(message: Any) -> None:
            nonlocal status
            if message.get("type") == "http.response.start":
                status = message.get("status")
            await send(message)

        try:
            await self.app(scope, receive, send_with_status)
        finally:
            _CURRENT.reset(token)
            if timings.route is not None:
                logger.info("request timings %s", timings.summary(status, (time.perf_counter() - start) * 1000))
