"""Request rate limiting for the API security pipeline."""

from __future__ import annotations

import math
import threading
import time
from collections import deque
from dataclasses import dataclass
from typing import Callable, Deque, Dict, Tuple


@dataclass(frozen=True)
class RateLimitDecision:
    allowed: bool
    retry_after: int | None = None


class SlidingWindowRateLimiter:
    """Thread-safe, single-process sliding-window request limiter."""

    def __init__(
        self,
        limits: Dict[str, Tuple[int, float]],
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._limits = self._validate_limits(limits)
        self._clock = clock
        self._events: Dict[Tuple[str, str], Deque[float]] = {}
        self._lock = threading.Lock()
        self._sweep_interval = max(self._limits.values(), key=lambda v: v[1])[1] if self._limits else 60.0
        self._next_sweep = self._clock() + self._sweep_interval

    def _sweep(self, now: float) -> None:
        """Drop keys whose events have all left their window. Active keys
        (any event still inside its window) are untouched, so quotas are
        never reset. Caller holds the lock."""
        for event_key in list(self._events):
            events = self._events[event_key]
            window = self._limits[event_key[0]][1]
            if not events or events[-1] <= now - window:
                del self._events[event_key]
        self._sweep_interval = max((w for _, w in self._limits.values()), default=60.0)
        self._next_sweep = now + self._sweep_interval

    @staticmethod
    def _validate_limits(
        limits: Dict[str, Tuple[int, float]],
    ) -> Dict[str, Tuple[int, float]]:
        validated: Dict[str, Tuple[int, float]] = {}
        for category, (maximum, window_seconds) in limits.items():
            if maximum <= 0 or window_seconds <= 0:
                raise ValueError("Rate-limit maximum and window must be positive.")
            validated[category] = (maximum, float(window_seconds))
        return validated

    def ensure_category(self, category: str, maximum: int, window_seconds: float) -> None:
        """Register ``category`` if it is not configured yet (no-op otherwise)."""
        with self._lock:
            if category not in self._limits:
                self._limits.update(self._validate_limits({category: (maximum, window_seconds)}))

    def check(self, key: str, category: str) -> RateLimitDecision:
        """Reserve one request slot and return the enforcement decision."""
        if category not in self._limits:
            raise KeyError(f"Unknown rate-limit category: {category}")

        maximum, window_seconds = self._limits[category]
        now = self._clock()
        event_key = (category, key)

        with self._lock:
            if now >= self._next_sweep:
                self._sweep(now)
            events = self._events.setdefault(event_key, deque())
            cutoff = now - window_seconds
            while events and events[0] <= cutoff:
                events.popleft()

            if len(events) >= maximum:
                retry_after = max(1, math.ceil(events[0] + window_seconds - now))
                return RateLimitDecision(False, retry_after)

            events.append(now)
            return RateLimitDecision(True)

    def clear(self) -> None:
        """Clear reservations; intended for test isolation and local reset."""
        with self._lock:
            self._events.clear()
