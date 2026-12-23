"""Offline checks of the student_knowledge migration text (no database).

The behaviour itself (a student cannot read or write another student's levels, anon gets nothing)
is tested against a real database by scripts/test_student_knowledge.sql.
"""

from __future__ import annotations

import re
from pathlib import Path

MIGRATION = Path(__file__).resolve().parents[2] / "supabase" / "migrations" / "20261224100000_student_knowledge.sql"
OWN = r"user_id\s*=\s*\(select auth\.uid\(\)\)"


def _sql() -> str:
    text = MIGRATION.read_text(encoding="utf-8")
    return "\n".join(line.split("--", 1)[0] for line in text.splitlines())  # drop comments


def _policy(sql: str, name: str) -> str:
    m = re.search(rf"CREATE POLICY {name} ON public\.student_knowledge(.*?);", sql, re.S)
    assert m, name
    return m.group(1)


def test_stage_is_nullable_with_two_values_and_no_default():
    sql = _sql()
    m = re.search(r"ADD COLUMN stage text CHECK \(stage IN \('foundation', 'interview'\)\);", sql)
    assert m
    assert "NOT NULL" not in m.group(0) and "DEFAULT" not in m.group(0)
    assert "UPDATE public.study_topics" not in sql  # no existing topic is classified


def test_table_shape():
    sql = _sql()
    assert "level text NOT NULL CHECK (level IN ('not_started', 'learning', 'comfortable'))" in sql
    assert "track text NOT NULL CHECK (btrim(track) <> '')" in sql  # same CHECK as study_topics.track
    assert "PRIMARY KEY (user_id, track)" in sql
    assert "INSERT INTO public.student_knowledge" not in sql  # no level is ever seeded or inferred


def test_rls_own_rows_only_and_nothing_for_anon():
    sql = _sql()
    assert "ALTER TABLE public.student_knowledge ENABLE ROW LEVEL SECURITY;" in sql
    assert re.search(r"REVOKE ALL ON TABLE public\.student_knowledge FROM PUBLIC, anon, authenticated;", sql)
    grants = re.findall(r"GRANT [^;]* ON TABLE public\.student_knowledge TO ([^;]*);", sql)
    assert grants == ["authenticated"]
    for name, clause in [("select", "USING"), ("insert", "WITH CHECK"), ("delete", "USING")]:
        body = _policy(sql, f"student_knowledge_{name}")
        assert "TO authenticated" in body
        assert re.search(rf"{clause}\s*\(\s*{OWN}\s*\)", body), name
    update = _policy(sql, "student_knowledge_update")
    assert re.search(rf"USING\s*\(\s*{OWN}\s*\)", update) and re.search(rf"WITH CHECK\s*\(\s*{OWN}\s*\)", update)
    assert len(re.findall(r"CREATE POLICY \w+ ON public\.student_knowledge", sql)) == 4
