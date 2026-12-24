"""The Operating Systems track: docs/curriculum/os.md and its seed migration must match, and the
data must be usable by the planner (prerequisites exist, no cycles, https links, stated minutes).

Offline: no network, no database. The seed's behaviour on a real database (running it twice,
never touching student rows) is checked by scripts/test_os_track.sql and
test_os_track_local_stack.py.
"""

from __future__ import annotations

import math
import re
import uuid
from urllib.parse import urlparse

from tests.os_curriculum import SEED, Row, seed_prereqs, seed_resources, seed_sql, seed_topics, table_rows

LEVEL_FREE = re.compile(r"\b(year|branch|semester|enrolled|user_subjects)\b", re.I)


def _rows() -> list[Row]:
    return table_rows()


def _by_key() -> dict[str, Row]:
    return {r.key: r for r in _rows()}


def test_twelve_foundations_then_six_interview_topics():
    rows = _rows()
    assert [r.stage for r in rows] == ["foundation"] * 12 + ["interview"] * 6
    assert [r.key for r in rows] == [f"F{i}" for i in range(1, 13)] + [f"I{i}" for i in range(1, 7)]
    assert len({r.name for r in rows}) == 18
    assert all(0 < len(r.name) <= 120 for r in rows)  # study_topics name CHECK


def test_ids_are_fixed_distinct_uuids():
    ids = [r.id for r in _rows()]
    assert len(set(ids)) == len(ids)
    for i in ids:
        assert str(uuid.UUID(i)) == i


def test_prerequisites_exist_have_no_cycles_and_foundations_come_first():
    rows, by_key = _rows(), _by_key()
    order = {r.key: n for n, r in enumerate(rows)}
    for r in rows:
        assert len(set(r.prereqs)) == len(r.prereqs), r.key
        for p in r.prereqs:
            assert p in by_key, (r.key, p)
            assert p != r.key
            assert order[p] < order[r.key], f"{r.key} lists {p}, which comes later"  # so no cycle
            if r.stage == "foundation":
                assert by_key[p].stage == "foundation", f"foundation {r.key} needs interview {p}"
    # And by an explicit search, in case the order rule above is ever relaxed.
    state: dict[str, int] = {}

    def visit(k: str) -> None:
        assert state.get(k) != 1, f"cycle through {k}"
        if state.get(k) == 2:
            return
        state[k] = 1
        for p in by_key[k].prereqs:
            visit(p)
        state[k] = 2

    for r in rows:
        visit(r.key)


def test_every_interview_topic_has_the_right_foundations():
    by_key = _by_key()

    def foundations(k: str) -> set[str]:
        return {p for p in by_key[k].prereqs if by_key[p].stage == "foundation"}

    assert foundations("I1") == {"F2", "F3"}  # processes, threads
    assert foundations("I2") >= {"F4"}  # CPU scheduling
    assert foundations("I3") == {"F6", "F7", "F8"}  # synchronization, classic problems, deadlocks
    assert foundations("I4") == {"F9", "F10"}  # paging, virtual memory
    everything = {f"F{i}" for i in range(1, 13)}
    assert foundations("I5") == everything and foundations("I6") == everything
    for k in ("I1", "I2", "I3", "I4", "I5", "I6"):
        assert foundations(k), f"{k} has no foundation prerequisite"


def test_links_are_https_distinct_per_topic_and_dated():
    for r in _rows():
        for url in (r.primary, r.backup):
            parsed = urlparse(url)
            assert parsed.scheme == "https" and parsed.netloc and not re.search(r"\s", url), url
        assert r.primary != r.backup
        assert urlparse(r.primary).netloc != urlparse(r.backup).netloc, "backup must be another source"
        assert r.checked == "2026-12-24"
    # GeeksforGeeks is the preferred primary source.
    assert all(urlparse(r.primary).netloc == "www.geeksforgeeks.org" for r in _rows())


def test_minutes_follow_their_stated_basis():
    """minutes = ceil(words / 150) + practice, as each row states it."""
    for r in _rows():
        m = re.match(r"(?:≈|at least )(\d+) words.*?: (\d+) min reading \+ (\d+) min practice", r.basis)
        assert m, f"{r.key}: basis does not state words, reading and practice: {r.basis}"
        words, reading, practice = map(int, m.groups())
        assert reading == math.ceil(words / 150), r.key
        assert r.minutes == reading + practice, r.key
        assert practice in (30, 45, 60), r.key


def test_weak_estimates_are_marked_needs_review():
    marked = {r.key for r in _rows() if "needs review" in r.basis}
    # Link-index pages, solutions on other pages, wide word-count range, loose fit.
    assert marked == {"F6", "F7", "F8", "I5", "I6"}


def test_total_in_the_document_matches_the_table():
    total = sum(r.minutes for r in _rows())
    assert total == 939
    from tests.os_curriculum import TABLE

    assert "Total: 939 minutes, about 16 hours. This is an estimate." in TABLE.read_text(encoding="utf-8")


def test_migration_topics_match_the_table():
    rows = _rows()
    assert seed_topics() == [
        (r.id, r.name, r.stage, str(r.minutes), str((n + 1) * 10), str(r.week)) for n, r in enumerate(rows)
    ]
    assert "sort_order, target_week)" in seed_sql()  # the week really is the target_week column


def test_weeks_are_the_planned_soft_weeks():
    weeks = {r.key: r.week for r in _rows()}
    expected = {**{f"F{i}": 1 for i in range(1, 6)}, **{f"F{i}": 2 for i in range(6, 10)},
                **{f"F{i}": 3 for i in range(10, 13)}, **{f"I{i}": 4 for i in range(1, 4)},
                **{f"I{i}": 5 for i in range(4, 7)}}
    assert weeks == expected
    from tests.os_curriculum import TABLE

    assert "counted from the day the student starts the track" in TABLE.read_text(encoding="utf-8")


def test_no_topic_has_an_earlier_week_than_a_prerequisite():
    by_key = _by_key()
    for r in _rows():
        for p in r.prereqs:
            assert by_key[p].week <= r.week, f"{r.key} (week {r.week}) needs {p} (week {by_key[p].week})"


def test_migration_prerequisites_match_the_table():
    by_key = _by_key()
    expected = {(r.id, by_key[p].id) for r in _rows() for p in r.prereqs}
    got = seed_prereqs()
    assert len(got) == len(set(got))
    assert set(got) == expected


def test_migration_links_match_the_table():
    expected = {(r.id, "primary", r.primary) for r in _rows()} | {(r.id, "backup", r.backup) for r in _rows()}
    got = seed_resources()
    assert {(t, kind, url) for _id, t, _title, url, kind, _src, _at in got} == expected
    assert len({g[0] for g in got}) == len(got) == 36
    for _id, _t, title, url, _kind, source, checked_at in got:
        assert title.strip()
        assert source == {"www.geeksforgeeks.org": "GeeksforGeeks", "en.wikipedia.org": "Wikipedia",
                          "pages.cs.wisc.edu": "OSTEP"}[urlparse(url).netloc]
        assert checked_at.startswith("2026-12-24")


def test_migration_is_safe_to_run_twice_and_touches_no_student_rows():
    sql = seed_sql()
    code = "\n".join(line.split("--", 1)[0] for line in sql.splitlines())
    inserts = re.findall(r"INSERT INTO public\.(\w+)", code)
    assert inserts == ["study_topics", "study_topic_prereqs", "study_resources"]
    assert code.count("ON CONFLICT") == 3 and code.count("DO NOTHING") == 3
    assert "DO UPDATE" not in code
    for word in ("UPDATE ", "DELETE", "TRUNCATE", "DROP", "ALTER"):
        assert word not in code.upper(), word
    for table in ("study_progress", "student_tracks", "student_knowledge", "tasks", "users"):
        assert not re.search(rf"\bpublic\.{table}\b", code), table
    assert "'base', 'os'" in code  # every topic is a base topic of the os track
    assert not LEVEL_FREE.search(code)  # nothing keyed on year, branch or enrolled subjects


def test_migration_is_newer_than_the_last_existing_one():
    assert SEED.name > "20261224120000"
