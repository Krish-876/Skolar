"""Reads the programming and DSA tracks from docs/curriculum/programming-and-dsa.md and from their
seed migration, separately, so tests can check that the two match.

Used by test_programming_dsa_curriculum.py and test_programming_dsa_planner.py. No network, no
database.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / "docs" / "curriculum" / "programming-and-dsa.md"
SEED = ROOT / "supabase" / "migrations" / "20270101090000_programming_dsa_tracks.sql"

# Section heading in the document -> the part its table belongs to.
PARTS = {
    "## Programming track (`programming`)": "programming",
    "### Basics (stage `foundation`)": "basics",
    "### Patterns (stage `foundation`)": "patterns",
    "### Hard and timed (stage `interview`)": "hard",
}
LINK = re.compile(r"^(backup: )?\[(.+?)\]\((https://[^)\s]+)\) \(([^,()]+)(, C\+\+)?\)$")


@dataclass(frozen=True)
class Link:
    title: str
    url: str
    source: str
    cpp: bool  # "C++" in the brackets: stored with language 'cpp'
    backup: bool = False


@dataclass(frozen=True)
class Row:
    key: str
    id: str
    name: str
    must: bool
    cpp_only: bool
    prereqs: tuple[str, ...]
    minutes: int
    how: str
    links: tuple[Link, ...]  # learning links, primary first
    problems: tuple[Link | str, ...]  # a Link, or plain text for an entry without a link
    counter: int
    check: str
    part: str

    @property
    def track(self) -> str:
        return "programming" if self.part == "programming" else "dsa"


@dataclass(frozen=True)
class Notes:
    why: str
    depth: str
    skip: str


def doc_text() -> str:
    return DOC.read_text(encoding="utf-8")


def _link(entry: str) -> Link:
    m = LINK.match(entry)
    assert m, entry
    return Link(title=m.group(2), url=m.group(3), source=m.group(4), cpp=bool(m.group(5)), backup=bool(m.group(1)))


def table_rows() -> list[Row]:
    rows: list[Row] = []
    part = None
    for line in doc_text().splitlines():
        if line in PARTS:
            part = PARTS[line]
            continue
        if line.startswith("## ") and line not in PARTS and part is not None and not line.startswith("## DSA track"):
            part = None
        if not re.match(r"^\| (P|PX|D|DX)\d+ \|", line):
            continue
        assert part is not None, line
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        assert len(cells) == 12, line
        key, tid, name, must, lang, pre, minutes, how, links, problems, counter, check = cells
        assert must in ("must", "extra") and lang in ("any", "C++ only"), line
        rows.append(Row(
            key=key, id=tid, name=name, must=must == "must", cpp_only=lang == "C++ only",
            prereqs=() if pre == "-" else tuple(p.strip() for p in pre.split(",")),
            minutes=int(minutes), how=how,
            links=tuple(_link(e) for e in links.split("<br>")),
            problems=tuple(_link(e) if e.startswith("[") else e for e in problems.split("<br>")),
            counter=int(counter), check=check, part=part,
        ))
    return rows


def notes() -> dict[str, Notes]:
    out = {}
    pattern = re.compile(
        r"^\*\*((?:P|PX|D|DX)\d+) [^*\n]+\*\*\n\n\* Why it matters: (.+)\n\* How deep: (.+)\n\* Skip: (.+)$", re.M)
    for m in pattern.finditer(doc_text()):
        assert m.group(1) not in out, m.group(1)
        out[m.group(1)] = Notes(m.group(2), m.group(3), m.group(4))
    return out


def level_rows() -> list[tuple[str, list[Link], list[str], list[str], list[str]]]:
    """(part, problems, tested topic keys, counts-as-known keys, likely-known keys) per level-check row."""
    out = []
    for line in doc_text().splitlines():
        m = re.match(r"^\| (Programming|DSA basics|DSA patterns|DSA hard) \| (.+) \|$", line)
        if not m:
            continue
        cells = [c.strip() for c in m.group(2).split(" | ")]
        assert len(cells) == 5, line
        probs, tested = [], []
        for entry in cells[0].split("<br>"):
            link, _, key = entry.rpartition(", tests ")
            probs.append(_link(link))
            tested.append(key)
        known = [k.strip() for k in cells[3].split(",")]
        likely = [] if cells[4] == "-" else [k.strip() for k in cells[4].split(",")]
        out.append((m.group(1), probs, tested, known, likely))
    return out


# --------------------------------------------------------------------------- the migration

def seed_sql() -> str:
    return SEED.read_text(encoding="utf-8")


_TOKEN = re.compile(r"'((?:[^']|'')*)'|(-?\d+)|\b(NULL|true|false)\b")


def _value(m: re.Match) -> object:
    if m.group(1) is not None:
        return m.group(1).replace("''", "'")
    if m.group(2) is not None:
        return int(m.group(2))
    return {"NULL": None, "true": True, "false": False}[m.group(3)]


def _values(insert_into: str) -> list[tuple]:
    """The tuples of the VALUES list of one ``INSERT INTO <table> ... FROM (VALUES ...)``."""
    m = re.search(rf"INSERT INTO public\.{insert_into} .*?FROM \(VALUES\n(.*?)\n\) AS v", seed_sql(), re.S)
    assert m, insert_into
    out = []
    for line in m.group(1).splitlines():
        line = line.strip().rstrip(",")
        assert line.startswith("(") and line.endswith(")"), line
        out.append(tuple(_value(t) for t in _TOKEN.finditer(line[1:-1])))
    return out


def seed_topics() -> list[tuple]:
    """(id, track, name, stage, est_minutes, sort_order, is_optional, counter_total, move_on_check,
    why_it_matters, how_deep, what_to_skip)"""
    return _values("study_topics")


def seed_prereqs() -> list[tuple]:
    """(topic_id, prereq_id)"""
    return _values("study_topic_prereqs")


def seed_resources() -> list[tuple]:
    """(id, study_topic_id, title, url, kind, source, language, sort_order)"""
    return _values("study_resources")


def planner_rows(progress: dict[str, str] | None = None, user_id: str | None = None) -> list[dict]:
    """The seeded topics as the planner's topics query returns them, with ``progress`` (topic id ->
    status) as the student's study_progress rows."""
    links: dict[str, list[str]] = {}
    for topic_id, prereq_id in seed_prereqs():
        links.setdefault(topic_id, []).append(prereq_id)
    progress = progress or {}
    rows = []
    for tid, track, name, stage, minutes, sort, optional, counter, *_ in seed_topics():
        rows.append({
            "id": tid, "scope": "base", "campus_id": None, "user_id": None, "subject_id": None,
            "custom_subject_id": None, "track": track, "name": name, "est_minutes": minutes,
            "sort_order": sort, "target_week": None, "exam_type": None, "counter_total": counter,
            "is_optional": optional, "is_active": True, "stage": stage,
            "study_topic_prereqs": [{"prereq_id": p} for p in links.get(tid, [])],
            "study_progress": (
                [{"user_id": user_id, "status": progress[tid], "counter_done": 0, "target_date": None}]
                if tid in progress else []
            ),
        })
    return rows
