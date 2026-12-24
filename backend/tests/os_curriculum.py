"""Reads the Operating Systems track from docs/curriculum/os.md and from its seed migration.

Used by test_os_curriculum.py (the two must match) and by test_os_track_planner.py (the planner is
run on the real seeded data). No network, no database.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TABLE = ROOT / "docs" / "curriculum" / "os.md"
SEED = ROOT / "supabase" / "migrations" / "20261225100000_os_track_seed.sql"


@dataclass(frozen=True)
class Row:
    key: str
    id: str
    name: str
    stage: str
    week: int  # soft target week, counted from the student's start date
    prereqs: tuple[str, ...]  # keys
    minutes: int
    basis: str
    primary: str
    backup: str
    checked: str


def table_rows() -> list[Row]:
    rows: list[Row] = []
    for line in TABLE.read_text(encoding="utf-8").splitlines():
        if not re.match(r"^\| [FI]\d+ \|", line):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        assert len(cells) == 11, line
        key, tid, name, stage, week, pre, minutes, basis, primary, backup, checked = cells
        prereqs = () if pre == "-" else tuple(p.strip() for p in pre.split(","))
        rows.append(Row(key, tid, name, stage, int(week), prereqs, int(minutes), basis, primary, backup, checked))
    return rows


def _values(sql: str, insert_into: str) -> list[tuple[str, ...]]:
    """The tuples of the VALUES list of one ``INSERT INTO <table> ... FROM (VALUES ...)``."""
    m = re.search(rf"INSERT INTO public\.{insert_into} .*?FROM \(VALUES\n(.*?)\n\) AS v", sql, re.S)
    assert m, insert_into
    out = []
    for line in m.group(1).splitlines():
        line = line.strip().rstrip(",")
        assert line.startswith("(") and line.endswith(")"), line
        parts = re.findall(r"'((?:[^']|'')*)'|(\d+)", line[1:-1])
        out.append(tuple(s.replace("''", "'") if s else n for s, n in parts))
    return out


def seed_sql() -> str:
    return SEED.read_text(encoding="utf-8")


def seed_topics() -> list[tuple[str, ...]]:
    """(id, name, stage, est_minutes, sort_order, target_week)"""
    return _values(seed_sql(), "study_topics")


def seed_prereqs() -> list[tuple[str, ...]]:
    """(topic_id, prereq_id)"""
    return _values(seed_sql(), "study_topic_prereqs")


def seed_resources() -> list[tuple[str, ...]]:
    """(id, study_topic_id, title, url, kind, source, checked_at)"""
    return _values(seed_sql(), "study_resources")


def planner_rows(progress: dict[str, str] | None = None, user_id: str | None = None) -> list[dict]:
    """The seeded topics as the planner's topics query returns them (base scope, track 'os'), with
    ``progress`` (topic id -> status) as the student's study_progress rows."""
    links: dict[str, list[str]] = {}
    for topic_id, prereq_id in seed_prereqs():
        links.setdefault(topic_id, []).append(prereq_id)
    progress = progress or {}
    rows = []
    for tid, name, stage, minutes, sort, week in seed_topics():
        rows.append({
            "id": tid, "scope": "base", "campus_id": None, "user_id": None, "subject_id": None,
            "custom_subject_id": None, "track": "os", "name": name, "est_minutes": int(minutes),
            "sort_order": int(sort), "target_week": int(week), "exam_type": None, "counter_total": None,
            "is_optional": False, "is_active": True, "stage": stage,
            "study_topic_prereqs": [{"prereq_id": p} for p in links.get(tid, [])],
            "study_progress": (
                [{"user_id": user_id, "status": progress[tid], "counter_done": 0, "target_date": None}]
                if tid in progress else []
            ),
        })
    return rows
