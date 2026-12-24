"""Offline checks of 20261225110000_apply_study_plan_checked.sql (no database).

Behaviour is tested on a real database by scripts/test_os_track.sql and, with two sessions, by
test_os_track_local_stack.py.
"""

from __future__ import annotations

import re
from pathlib import Path

MIGRATIONS = Path(__file__).resolve().parents[2] / "supabase" / "migrations"
MIGRATION = MIGRATIONS / "20261225110000_apply_study_plan_checked.sql"
ORIGINAL = MIGRATIONS / "20261222120000_study_topics_and_apply_study_plan.sql"
LOCK = "hashtextextended('apply_study_plan:' || {}::text, 0)"


def _code(path: Path) -> str:
    return "\n".join(line.split("--", 1)[0] for line in path.read_text(encoding="utf-8").splitlines())


def test_uses_the_same_lock_as_apply_study_plan():
    assert "pg_advisory_xact_lock(" + LOCK.format("p_user_id") + ")" in _code(ORIGINAL)
    code = _code(MIGRATION)
    for who in ("p_user_id", "v_uid", "OLD.user_id", "NEW.user_id"):
        assert "pg_advisory_xact_lock(" + LOCK.format(who) + ")" in code, who


def test_apply_study_plan_itself_is_not_changed():
    code = _code(MIGRATION)
    assert not re.search(r"CREATE (OR REPLACE )?FUNCTION public\.apply_study_plan\(", code)
    assert "ALTER FUNCTION" not in code and "DROP" not in code
    assert "RETURN public.apply_study_plan(p_user_id, p_today, p_until, p_tasks, p_why_log_id, p_allow_empty);" in code


def test_lock_is_taken_before_the_levels_are_compared():
    code = _code(MIGRATION)
    body = code[code.index("CREATE FUNCTION public.apply_study_plan_checked"):]
    assert body.index("pg_advisory_xact_lock") < body.index("FROM public.student_knowledge")
    assert body.index("FROM public.student_knowledge") < body.index("RETURN public.apply_study_plan(")
    assert "ERRCODE = 'SP003'" in body


def test_every_student_knowledge_write_takes_the_lock():
    code = _code(MIGRATION)
    for kind in ("STATEMENT", "ROW"):
        assert re.search(
            rf"BEFORE INSERT OR UPDATE OR DELETE ON public\.student_knowledge\s+FOR EACH {kind}", code
        ), kind


def test_backend_only():
    code = _code(MIGRATION)
    sig = r"public\.apply_study_plan_checked\(uuid, date, date, jsonb, uuid, jsonb, boolean\)"
    assert re.search(rf"REVOKE ALL ON FUNCTION {sig} FROM PUBLIC, anon, authenticated;", code)
    assert re.findall(rf"GRANT EXECUTE ON FUNCTION {sig} TO (\w+);", code) == ["service_role"]


def test_newer_than_the_last_existing_migration():
    assert MIGRATION.name > "20261224120000"
