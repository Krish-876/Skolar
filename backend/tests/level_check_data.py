"""The level check as the database holds it, read from the two migrations (no database), for tests.

* :func:`catalog_rows` -- the rows level_check_service.load_catalog's two queries return.
* :func:`catalog` -- those rows parsed (level_check.parse_catalog).
* :data:`KEY` / :data:`ID` -- topic key ("P11", "D4") <-> topic id; :data:`PROBLEM` -- level-check
  problem id per (part, position).
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any

from nova.services.level_check import Catalog, parse_catalog
from tests.programming_dsa_curriculum import ROOT, notes, seed_prereqs, seed_resources, seed_topics, table_rows

MIGRATION = ROOT / "supabase" / "migrations" / "20270103090000_level_check.sql"
_TOKEN = re.compile(r"'((?:[^']|'')*)'|(-?\d+)|\b(NULL|true|false)\b")


def migration_sql() -> str:
    return MIGRATION.read_text(encoding="utf-8")


def _value(m: re.Match) -> object:
    if m.group(1) is not None:
        return m.group(1).replace("''", "'")
    if m.group(2) is not None:
        return int(m.group(2))
    return {"NULL": None, "true": True, "false": False}[m.group(3)]


def values(alias_columns: str, sql: str | None = None) -> list[tuple]:
    """The tuples of the ``FROM (VALUES ...) AS v(<alias_columns>)`` block of the migration."""
    sql = sql or migration_sql()
    blocks = {alias: body for body, alias in re.findall(r"FROM \(VALUES\n(.*?)\n\) AS v\(([^)]*)\)", sql, re.S)}
    assert alias_columns in blocks, alias_columns
    out = []
    for line in blocks[alias_columns].splitlines():
        line = line.strip().rstrip(",")
        assert line.startswith("(") and line.endswith(")"), line
        out.append(tuple(_value(t) for t in _TOKEN.finditer(line[1:-1])))
    return out


def parts() -> list[tuple]:
    """(part, position, track, name, minutes)"""
    return values("part, position, track, name, minutes")


def problems() -> list[tuple]:
    """(id, part, position, title, url, source, tests_topic_id)"""
    return values("id, part, position, title, url, source, tests_topic_id")


def part_topics() -> list[tuple]:
    """(part, study_topic_id, when_passed, when_below_passed)"""
    return values("part, study_topic_id, when_passed, when_below_passed")


def est_minutes() -> list[tuple]:
    """(study_resources id, est_minutes)"""
    return values("id, est_minutes")


def checks_not_cpp() -> list[tuple]:
    """(study_topics id, check_text)"""
    return values("id, check_text")


KEY = {r.id: r.key for r in table_rows()}
ID = {r.key: r.id for r in table_rows()}


def catalog_rows() -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    minutes = dict(est_minutes())
    not_cpp = dict(checks_not_cpp())
    all_notes = notes()
    links: dict[str, list[str]] = {}
    for tid, pid in seed_prereqs():
        links.setdefault(tid, []).append(pid)
    resources: dict[str, list[dict[str, Any]]] = {}
    for rid, tid, title, url, kind, source, lang, sort in seed_resources():
        if kind == "practice":
            resources.setdefault(tid, []).append({
                "id": rid, "title": title, "url": url, "kind": kind, "language": lang,
                "est_minutes": minutes.get(rid), "sort_order": sort, "is_active": True,
            })
    topic_rows = []
    for tid, track, name, stage, est, sort, optional, counter, check, *_ in seed_topics():
        topic_rows.append({
            "id": tid, "track": track, "name": name, "is_optional": optional, "is_active": True,
            "est_minutes": est, "counter_total": counter, "sort_order": sort,
            "why_it_matters": all_notes[KEY[tid]].why, "move_on_check": check,
            "move_on_check_not_cpp": not_cpp.get(tid),
            "study_topic_prereqs": [{"prereq_id": p} for p in links.get(tid, [])],
            "study_resources": resources.get(tid, []),
        })
    part_rows = []
    for part, position, track, name, mins in parts():
        part_rows.append({
            "part": part, "position": position, "track": track, "name": name, "minutes": mins,
            "level_check_problems": [
                {"id": i, "part": p, "position": n, "title": t, "url": u, "source": s, "tests_topic_id": tt,
                 "is_active": True}
                for i, p, n, t, u, s, tt in problems() if p == part
            ],
            "level_check_part_topics": [
                {"part": p, "study_topic_id": t, "when_passed": w, "when_below_passed": b}
                for p, t, w, b in part_topics() if p == part
            ],
        })
    return part_rows, topic_rows


def catalog() -> Catalog:
    parsed = parse_catalog(*catalog_rows())
    assert parsed is not None
    return parsed


def problem_id(part: str, position: int) -> str:
    return next(i for i, p, n, *_ in problems() if p == part and n == position)


def part_problem_ids(part: str) -> list[str]:
    return [i for i, p, *_ in problems() if p == part]


def path(p: str) -> Path:
    return ROOT / p
