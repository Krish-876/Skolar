"""
Unit tests for scripts/dsa_problems_to_sql.py: the url key (same cases as
scripts/test_dsa_daily_tasks.sql checks for public.dsa_url_key), sheet
parsing, duplicate removal and the generated SQL. Made-up rows only.
"""

import csv
import io
import sys
from pathlib import Path

import pytest

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from scripts.dsa_problems_to_sql import (  # noqa: E402
    SheetError,
    dedupe,
    main,
    read_sheet,
    to_sql,
    url_key,
)

UID = "aaaaaaaa-0000-0000-0000-0000000000d1"


@pytest.mark.parametrize(
    ("url", "key"),
    [
        ("https://leetcode.com/problems/two-sum/", "https://leetcode.com/problems/two-sum"),
        ("https://leetcode.com/problems/two-sum/description/", "https://leetcode.com/problems/two-sum"),
        ("http://www.LeetCode.com/problems/Two-Sum?envType=study-plan#x", "https://leetcode.com/problems/two-sum"),
        ("  https://leetcode.com/problems/two-sum  ", "https://leetcode.com/problems/two-sum"),
        ("https://www.geeksforgeeks.org/problems/kadane/1/", "https://www.geeksforgeeks.org/problems/kadane/1"),
        ("https://site.example/p?id=3&utm_source=x#top", "https://site.example/p?id=3"),
        ("https://site.example/p/?utm_source=x&UTM_medium=y", "https://site.example/p"),
        ("https://site.example/p?id=3", "https://site.example/p?id=3"),
        ("https://site.example/p?id=4", "https://site.example/p?id=4"),
        ("https://site.example/", "https://site.example"),
        ("https://Site.Example/P", "https://Site.Example/P"),
    ],
)
def test_url_key_matches_the_database_rule(url, key):
    assert url_key(url) == key


def _rows(text: str) -> list[list[str]]:
    return list(csv.reader(io.StringIO(text)))


def test_read_sheet_skips_header_and_blank_rows():
    problems = read_sheet(_rows("topic,title,url,kind\nArrays,Two Sum,https://leetcode.com/problems/two-sum,New\n\n"))
    assert [(p.line, p.topic, p.title, p.kind) for p in problems] == [(2, "Arrays", "Two Sum", "new")]


def test_read_sheet_header_after_blank_rows_keeps_line_numbers():
    problems = read_sheet(_rows("\n,,,\ntopic,title,url,kind\nArrays,Two Sum,https://x.test/a,new\n"))
    assert [(p.line, p.title) for p in problems] == [(4, "Two Sum")]


def test_read_sheet_header_words_after_a_problem_are_a_bad_row():
    with pytest.raises(SheetError, match="line 2: url"):
        read_sheet(_rows("Arrays,Two Sum,https://x.test/a,new\ntopic,title,url,kind\n"))


def test_read_sheet_without_header():
    assert len(read_sheet(_rows("Arrays,Two Sum,https://x.test/a,revision\n"))) == 1


@pytest.mark.parametrize(
    "line",
    [
        "Arrays,Two Sum,https://x.test/a",
        "Arrays,Two Sum,ftp://x.test/a,new",
        "Arrays,Two Sum,https://x.test/a,easy",
        ",Two Sum,https://x.test/a,new",
        "Arrays,,https://x.test/a,new",
    ],
)
def test_read_sheet_rejects_bad_rows(line):
    with pytest.raises(SheetError, match="line 1"):
        read_sheet(_rows(line + "\n"))


def test_dedupe_keeps_first_and_prefers_new():
    problems = read_sheet(
        _rows(
            "Arrays,Two Sum,https://leetcode.com/problems/two-sum/,new\n"
            "Arrays,Two Sum again,https://leetcode.com/problems/two-sum/description/,new\n"
            "Old,Kadane,https://x.test/kadane?utm_source=sheet,revision\n"
            "DP,Kadane,https://x.test/kadane/,new\n"
            "Old,Other,https://x.test/other?id=1,revision\n"
            "Old,Other 2,https://x.test/other?id=2,revision\n"
        )
    )
    unique, removed = dedupe(problems)
    assert [(p.line, p.kind) for p in unique] == [(1, "new"), (4, "new"), (5, "revision"), (6, "revision")]
    assert [(d.removed.line, d.kept.line) for d in removed] == [(2, 1), (3, 4)]


def test_to_sql_escapes_and_numbers_rows():
    problems = read_sheet(_rows("Strings,It's a trap,https://x.test/a,new\nStrings,B,https://x.test/b,revision\n"))
    sql = to_sql(problems, UID)
    assert "(1, 'Strings', 'It''s a trap', 'https://x.test/a', 'new')" in sql
    assert "(2, 'Strings', 'B', 'https://x.test/b', 'revision')" in sql
    assert f"WHERE user_id = '{UID}'" in sql
    assert "ON CONFLICT (user_id, url_key)" in sql
    assert sql.startswith("-- DSA problem list import: 2 problems")


def test_to_sql_rejects_a_bad_user_id():
    with pytest.raises(ValueError):
        to_sql([], "not-a-uuid")


def test_main_prints_duplicates_and_writes_sql(tmp_path, capsys):
    sheet = tmp_path / "sheet.csv"
    sheet.write_text(
        "topic,title,url,kind\n"
        "Arrays,Two Sum,https://leetcode.com/problems/two-sum,revision\n"
        "Arrays,Two Sum,https://leetcode.com/problems/two-sum/,new\n",
        encoding="utf-8-sig",
    )
    out = tmp_path / "import.sql"
    assert main([str(sheet), "--user-id", UID, "-o", str(out)]) == 0
    err = capsys.readouterr().err
    assert "removed duplicate: line 2 (revision)" in err
    assert "1 duplicate(s) removed" in err
    assert "(1, 'Arrays', 'Two Sum', 'https://leetcode.com/problems/two-sum/', 'new')" in out.read_text(
        encoding="utf-8"
    )


def test_main_reports_a_bad_sheet(tmp_path, capsys):
    sheet = tmp_path / "sheet.csv"
    sheet.write_text("Arrays,Two Sum,not a url,new\n", encoding="utf-8")
    assert main([str(sheet), "--user-id", UID]) == 1
    assert "line 1" in capsys.readouterr().err
