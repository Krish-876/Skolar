"""Knowledge levels in plain words, for text sent to a model.

The database and FactsSnapshot keep the stored values (not_started / learning / comfortable).
Only the copy that is serialised into a prompt is converted, so Nova never sees, and never
repeats, a raw value such as "not_started".
"""

from typing import Any

LEVEL_WORDS = {
    "not_started": "never learnt",
    "learning": "still learning",
    "comfortable": "comfortable",
}


def levels_in_plain_words(snapshot: dict[str, Any]) -> dict[str, Any]:
    """A shallow copy of ``snapshot`` with ``knowledge_levels`` values in plain words. A value that
    is not a known level is left out (the track then reads as unknown, which is what it is)."""
    levels = snapshot.get("knowledge_levels")
    if not isinstance(levels, dict):
        return snapshot
    out = dict(snapshot)
    out["knowledge_levels"] = {track: LEVEL_WORDS[lvl] for track, lvl in levels.items() if lvl in LEVEL_WORDS}
    return out
