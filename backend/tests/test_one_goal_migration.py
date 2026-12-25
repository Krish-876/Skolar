"""20261231090000_one_goal.sql takes student_goals out of client hands without losing a goal.

Locking, revoking client writes and copying run in one DO block, in that order: a goal saved
while the migration runs either commits before the lock (and is copied) or is refused. A
top-level LOCK TABLE (or a copy outside the block) would split the steps. No database needed.
"""

from __future__ import annotations

import re
from pathlib import Path

MIGRATION = Path(__file__).resolve().parents[2] / "supabase" / "migrations" / "20261231090000_one_goal.sql"


def _code() -> str:
    """The migration without comments, whitespace collapsed."""
    text = re.sub(r"--[^\n]*", "", MIGRATION.read_text(encoding="utf-8"))
    return re.sub(r"\s+", " ", text)


def _do_blocks(code: str) -> list[str]:
    return re.findall(r"DO \$\$(.*?)\$\$;", code)


def test_lock_revoke_and_copy_run_in_one_do_block_in_that_order():
    blocks = [b for b in _do_blocks(_code()) if "student_goals" in b]
    assert len(blocks) == 1
    block = blocks[0]
    lock = block.find("LOCK TABLE public.student_goals IN EXCLUSIVE MODE")
    revoke = block.find("REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.student_goals")
    copy = block.find("PERFORM public.copy_student_goals_to_career_units()")
    assert -1 < lock < revoke < copy


def test_no_lock_revoke_or_copy_outside_the_block():
    code = _code()
    outside = code
    for block in _do_blocks(code):
        outside = outside.replace(block, "")
    assert "LOCK TABLE" not in outside
    assert "copy_student_goals_to_career_units()" not in outside  # only its definition takes (uuid[])
    assert not re.search(r"(REVOKE|GRANT) [^;]* ON TABLE public\.student_goals", outside)
