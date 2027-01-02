"""Starter cache (suggestions and Nova's opening message, made by one call): one Groq call per student
per SUGGESTIONS_TTL_SECONDS at most.

Only real model suggestions are stored, never the fallback list. An entry is also cleared when what
they are based on changes: the student's subjects, exams, knowledge levels, missing facts or where
they stand (outlook, season, next topic). Each entry
keeps a fingerprint of those facts and is a miss as soon as the current facts differ, so a change
made anywhere (the app writes subjects and exams directly) clears it the next time Nova reads them;
a confirmed knowledge-level proposal also clears it at once (:func:`clear`).

In memory, per process, like the sessions: a restart starts with an empty cache.
"""

from __future__ import annotations

import hashlib
import json
import time
from collections.abc import Callable
from threading import Lock
from typing import Any

from nova.services.chat_service import Starter

SUGGESTIONS_TTL_SECONDS = 6 * 60 * 60
MAX_ENTRIES = 10_000

_CACHE: dict[str, tuple[float, str, Starter]] = {}  # user_id -> (expires_at, fingerprint, starter)
_LOCK = Lock()


def _subject_key(row: Any) -> Any:
    if not isinstance(row, dict):
        return None
    raw_subj, raw_custom = row.get("subjects"), row.get("custom_subjects")
    subj: dict = raw_subj if isinstance(raw_subj, dict) else {}
    custom: dict = raw_custom if isinstance(raw_custom, dict) else {}
    return [row.get("id"), row.get("semester"), subj.get("name"), subj.get("short_name"), custom.get("name")]


def _exam_key(row: Any) -> Any:
    if not isinstance(row, dict):
        return None
    return [row.get("id"), row.get("user_subject_id"), row.get("exam_type"), str(row.get("exam_date"))]


def _standing_key(placement: Any) -> Any:
    if not isinstance(placement, dict):
        return None
    provisional, gate, topic = (placement.get(k) or {} for k in ("provisional", "gate", "next"))
    return [placement.get("outlook"), provisional.get("outlook"), gate.get("date"), topic.get("name")]


def fingerprint(snapshot: dict[str, Any]) -> str:
    """A hash of the facts the starter depends on: subjects, exams, knowledge levels, the open semester,
    what is missing and where the student stands."""
    levels = snapshot.get("knowledge_levels")
    basis = {
        "subjects": sorted(
            (json.dumps(_subject_key(r), default=str) for r in snapshot.get("user_subjects") or []),
        ),
        "exams": sorted(json.dumps(_exam_key(r), default=str) for r in snapshot.get("user_subject_exams") or []),
        "levels": sorted((str(k), str(v)) for k, v in levels.items()) if isinstance(levels, dict) else [],
        "semester": (snapshot.get("semester") or {}).get("label") if isinstance(snapshot.get("semester"), dict) else None,
        "missing": snapshot.get("missing"),
        "standing": _standing_key(snapshot.get("placement")),
    }
    return hashlib.sha256(json.dumps(basis, sort_keys=True).encode()).hexdigest()


def get(user_id: str, snapshot: dict[str, Any], clock: Callable[[], float] = time.monotonic) -> Starter | None:
    with _LOCK:
        entry = _CACHE.get(user_id)
        if entry is None:
            return None
        expires_at, fp, starter = entry
        if clock() >= expires_at or fp != fingerprint(snapshot):
            del _CACHE[user_id]
            return None
        return Starter(list(starter.suggestions), starter.opening)


def put(
    user_id: str, snapshot: dict[str, Any], starter: Starter, clock: Callable[[], float] = time.monotonic
) -> None:
    """Stores a real model answer. Never call this with the fallback list."""
    if not starter.suggestions:
        return
    now = clock()
    with _LOCK:
        if len(_CACHE) >= MAX_ENTRIES:
            for uid in [u for u, (exp, _fp, _s) in _CACHE.items() if exp <= now]:
                del _CACHE[uid]
            if len(_CACHE) >= MAX_ENTRIES:
                _CACHE.pop(next(iter(_CACHE)))
        _CACHE[user_id] = (now + SUGGESTIONS_TTL_SECONDS, fingerprint(snapshot), starter)


def clear(user_id: str) -> None:
    with _LOCK:
        _CACHE.pop(user_id, None)


def clear_all() -> None:
    with _LOCK:
        _CACHE.clear()
