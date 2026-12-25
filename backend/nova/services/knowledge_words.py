"""Knowledge levels in plain words, for text sent to a model.

The database and FactsSnapshot keep the stored values (not_started / learning / comfortable).
Only the copy that is serialised into a prompt is converted, so Nova never sees, and never
repeats, a raw value such as "not_started". Once the student has tried the level check, the levels
they stated for programming and DSA are left out of that copy: the check decides for those.
"""

from typing import Any

from nova.services.level_check import CHECK_TRACKS
from shared.privacy import sanitize_for_external

LEVEL_WORDS = {
    "not_started": "never learnt",
    "learning": "still learning",
    "comfortable": "comfortable",
}
MAX_TRACK_NAME_LENGTH = 40

# What the model may write for a level, in plain words -> the stored value. Code, never the model,
# does this conversion; anything else is not a level and the proposal is dropped.
WORDS_TO_LEVEL = {
    "never learnt": "not_started",
    "never learned": "not_started",
    "not started": "not_started",
    "haven't started": "not_started",
    "have not started": "not_started",
    "not learnt": "not_started",
    "not learned": "not_started",
    "new to it": "not_started",
    "still learning": "learning",
    "learning": "learning",
    "in progress": "learning",
    "comfortable": "comfortable",
}


def level_from_words(words: Any) -> str | None:
    """The stored level for the plain words the model used ("never learnt" -> "not_started"),
    or None when they are not one of WORDS_TO_LEVEL."""
    if not isinstance(words, str):
        return None
    key = " ".join(words.strip().lower().replace("’", "'").split())
    return WORDS_TO_LEVEL.get(key)


def _safe_track_name(track: Any) -> bool:
    """sanitize_for_external redacts values, never dictionary keys, so a track name goes out only
    when the sanitizer would leave it as it is (no email, phone or roll number) and it is short."""
    return isinstance(track, str) and len(track) <= MAX_TRACK_NAME_LENGTH and sanitize_for_external(track) == track


def levels_in_plain_words(snapshot: dict[str, Any]) -> dict[str, Any]:
    """A shallow copy of ``snapshot`` with ``knowledge_levels`` values in plain words. A value that
    is not a known level is left out (the track then reads as unknown, which is what it is), and so
    is a track whose name is not safe to send (see :func:`_safe_track_name`)."""
    levels = snapshot.get("knowledge_levels")
    if not isinstance(levels, dict):
        return snapshot
    out = dict(snapshot)
    checked = _level_check_tried(snapshot)
    out["knowledge_levels"] = {
        track: LEVEL_WORDS[lvl] for track, lvl in levels.items()
        if lvl in LEVEL_WORDS and _safe_track_name(track) and not (checked and track in CHECK_TRACKS)
    }
    return out


def _level_check_tried(snapshot: dict[str, Any]) -> bool:
    """Any level-check part answered: then the check decides for programming and DSA, and the level
    the student stated for those tracks is left out of what Nova sees."""
    check = snapshot.get("level_check")
    parts = check.get("parts") if isinstance(check, dict) else None
    return isinstance(parts, dict) and any(status != "untried" for status in parts.values())
