"""The one list of knowledge tracks, their plain names, and the names students use for them.

``student_knowledge.track`` and ``study_topics.track`` store the ids below. Code that turns a
name the model or the student wrote into a track uses :func:`track_for`; a name that matches no
track gives None, and callers drop what they were doing instead of guessing.
"""

from __future__ import annotations

import re

# track id -> the name shown to students
TRACKS: dict[str, str] = {
    "programming": "Programming",
    "dsa": "Data Structures and Algorithms",
    "os": "Operating Systems",
    "dbms": "Database Management Systems",
    "cn": "Computer Networks",
    "oop": "Object-Oriented Programming",
    "aptitude": "Aptitude",
    "system_design": "System Design",
}

# Short names for one line of text ("OS interview questions").
SHORT_NAMES: dict[str, str] = {
    "programming": "Programming",
    "dsa": "DSA",
    "os": "OS",
    "dbms": "DBMS",
    "cn": "Computer Networks",
    "oop": "OOP",
    "aptitude": "Aptitude",
    "system_design": "System Design",
}

# Other names for a track, compared after _normalise (lowercase, "&" -> "and", punctuation and
# extra spaces removed). The track id and its full and short names always match too.
ALIASES: dict[str, tuple[str, ...]] = {
    # "c++" is left out: _normalise turns it into "c", which names no track for sure.
    "programming": ("programming basics", "basic programming", "coding basics", "learn to code", "cpp"),
    "dsa": (
        "data structures",
        "algorithms",
        "data structures and algorithms",
        "data structures algorithms",
        "ds and algo",
        "ds algo",
        "dsa and algorithms",
        "ds",
        "algo",
        "dsa coding",
    ),
    "os": ("operating system", "operating systems", "o s"),
    "dbms": (
        "database",
        "databases",
        "database management",
        "database management system",
        "database management systems",
        "db",
        "rdbms",
    ),
    "cn": (
        "computer network",
        "computer networks",
        "networks",
        "networking",
        "computer networking",
        "network",
    ),
    "oop": (
        "oops",
        "object oriented programming",
        "object oriented",
        "object oriented programming system",
        "oop concepts",
    ),
    "aptitude": ("quant", "quantitative aptitude", "aptitude tests", "logical reasoning"),
    "system_design": ("system design", "systems design", "sys design", "hld", "lld", "low level design",
                      "high level design"),
}


def _normalise(name: str) -> str:
    s = name.strip().lower().replace("&", " and ").replace("_", " ").replace("-", " ").replace("/", " ")
    s = re.sub(r"[^a-z0-9 ]+", "", s)
    return " ".join(s.split())


def _build_index() -> dict[str, str]:
    index: dict[str, str] = {}
    for track in TRACKS:
        for name in (track, TRACKS[track], SHORT_NAMES[track], *ALIASES.get(track, ())):
            key = _normalise(name)
            if key in index and index[key] != track:
                raise ValueError(f"track alias {name!r} is ambiguous")
            index[key] = track
    return index


_INDEX = _build_index()


def track_for(name: object) -> str | None:
    """The track id for a name ("Operating Systems", "os", "OOPs"), or None when it matches none."""
    if not isinstance(name, str) or not name.strip() or len(name) > 80:
        return None
    return _INDEX.get(_normalise(name))


def track_name(track: object) -> str | None:
    """The full name of a known track id, else None (never the raw id)."""
    return TRACKS.get(track) if isinstance(track, str) else None


def track_short_name(track: object) -> str | None:
    return SHORT_NAMES.get(track) if isinstance(track, str) else None


def names_for_prompt(exclude: tuple[str, ...] = ()) -> str:
    """'Data Structures and Algorithms, Operating Systems, ...' for the model's instructions, without
    the tracks in ``exclude``."""
    return ", ".join(name for track, name in TRACKS.items() if track not in exclude)
