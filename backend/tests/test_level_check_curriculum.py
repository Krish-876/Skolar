"""The level check in docs/curriculum/programming-and-dsa.md and in its migration
(20270103090000_level_check.sql) say the same thing. No network, no database."""

from __future__ import annotations

import re
import uuid
from collections import Counter

from tests.level_check_data import (
    ID,
    KEY,
    MIGRATION,
    catalog,
    checks_not_cpp,
    est_minutes,
    migration_sql,
    part_topics,
    parts,
    problems,
)
from tests.programming_dsa_curriculum import ROOT, doc_text, level_rows, seed_resources, table_rows

PART_IDS = {"Programming": "programming", "DSA basics": "dsa_basics", "DSA patterns": "dsa_patterns", "DSA hard": "dsa_hard"}
RATES = {"guided": 10, "CF 800": 20, "CF 900-1000": 30, "LC easy": 30, "LC medium": 45, "LC hard": 75}
TIMED = {"D28", "D29"}


def _kinds() -> dict[str, list[str]]:
    """Key -> the kinds listed under "Problem kinds"."""
    text = doc_text()
    section = text[text.index("## Problem kinds"):text.index("## Must-have or extra")]
    return {m.group(1): [k.strip() for k in m.group(2).split(",")]
            for m in re.finditer(r"^\* ((?:P|PX|D|DX)\d+): (.+)$", section, re.M)}


def _checks_not_cpp() -> dict[str, str]:
    text = doc_text()
    start = text.index("Move-on checks for students not working in C++")
    section = text[start:text.index("## Stages")]
    return {m.group(1): m.group(2) for m in re.finditer(r"^\* ((?:P|PX|D|DX)\d+): (.+)$", section, re.M)}


def _linked(r) -> list:
    return [p for p in r.problems if not isinstance(p, str)]


# --------------------------------------------------------------------------- the document


def test_every_linked_problem_has_a_kind_and_the_kinds_add_up_to_the_working():
    kinds = _kinds()
    rows = table_rows()
    assert set(kinds) == {r.key for r in rows if _linked(r)}
    for r in rows:
        if not _linked(r):
            continue
        assert len(kinds[r.key]) == len(_linked(r)), r.key
        want: Counter = Counter()
        for term in re.split(r" \+ (?![^()]*\))", r.how):
            if m := re.fullmatch(r"(\d+) × (.+) (\d+)", term):
                want[m.group(2)] += int(m.group(1))
            elif m := re.fullmatch(r"1 (.+) (\d+)", term):
                want[m.group(1)] += 1
        assert Counter(kinds[r.key]) == want, r.key


def test_guided_is_hackerrank_or_d1_and_cf_and_lc_kinds_match_their_site():
    for r in table_rows():
        for p, kind in zip(_linked(r), _kinds().get(r.key, [])):
            if kind == "guided":
                assert p.source == "HackerRank" or r.key == "D1", (r.key, p.title)
            elif kind.startswith("CF"):
                assert p.source == "Codeforces", (r.key, p.title)
            else:
                assert p.source == "LeetCode", (r.key, p.title)


def test_every_topic_with_a_cpp_problem_has_a_check_for_other_languages():
    checks = _checks_not_cpp()
    with_cpp = {r.key for r in table_rows() if any(p.cpp for p in _linked(r))}
    assert set(checks) == with_cpp - {"P11"}  # P11 is skipped for other languages
    cpp_words = re.compile(r"`|\bvector\b|std::|\bint\b|\bmain\b|\bcin\b|\bcout\b|C\+\+|HackerRank")
    for key, check in checks.items():
        assert 0 < len(check) <= 300 and not cpp_words.search(check), key


def test_the_rules_decided_for_the_level_check_are_written_down():
    text = " ".join(doc_text().split())
    for sentence in (
        "A result can be corrected on the day it was recorded (the date in India).",
        "within the time shown for the part",
        "A topic counts as known when every level-check problem that tests it was solved alone",
        "it is never known or likely known, whatever any other rule below says",
        "the hardest one usable in the student's language",
        "Only that problem confirms it",
        "their must-have prerequisites in the same part, directly or through other topics of that part, are likely known",
        "once the student has any level-check result it decides",
        "never suggests switching, to C++ or to anything else",
        "the beginner steps are written in C++ for now",
        "Any DSA level-check problem solved alone (in a passed part, a failed one, or one stopped in the middle) "
        "proves programming, even when the programming part was tried and failed: P1 to P10 and P12 count as known, "
        "and P13 is likely known",
        'It also makes D1 ("Your first LeetCode problems") known',
        "It also ends when the student fails DSA basics after solving at least one DSA level-check problem alone",
        '"I know Java, not C++" saves Java; "I don\'t know Java" saves nothing',
        "If two languages remain, or they only name C, nothing is saved and Nova asks which of C++, Java, Python "
        "or another language they want to use",
    ):
        assert sentence in text, sentence
    assert "The migration does not store the level check" not in text


# --------------------------------------------------------------------------- the migration


def test_parts_match_the_level_check_table():
    times = {}
    for line in doc_text().splitlines():
        m = re.match(r"^\| (Programming|DSA basics|DSA patterns|DSA hard) \| .+? \| (\d+) minutes for", line)
        if m:
            times[m.group(1)] = int(m.group(2))
    expected = [(PART_IDS[name], n, "programming" if name == "Programming" else "dsa", name, times[name])
                for n, name in enumerate(PART_IDS, start=1)]
    assert parts() == expected


def test_problems_match_the_level_check_table_with_fixed_ids():
    expected = []
    for pn, (name, probs, tested, _known, _likely) in enumerate(level_rows(), start=1):
        for i, (p, key) in enumerate(zip(probs, tested), start=1):
            expected.append((f"b01c0000-0000-4000-8000-000000000{pn}{i:02d}", PART_IDS[name], i, p.title, p.url,
                             p.source, ID[key]))
    got = problems()
    assert got == expected
    for g in got:
        assert str(uuid.UUID(g[0])) == g[0]
    used = {r[3] for r in seed_resources()}
    assert not {g[4] for g in got} & used  # no level-check problem is a topic's linked problem


def test_part_topics_match_the_columns_and_the_rules_for_parts_below():
    expected = []
    for name, _probs, _tested, known, likely in level_rows():
        part = PART_IDS[name]
        for key in known + likely:
            if part == "programming":
                # A DSA problem solved alone: P1-P10 and P12 known, P13 confirmed, P11 offered normally.
                below = None if key == "P11" else ("likely_known" if key == "P13" else "known")
            elif part == "dsa_hard":
                below = None  # never below a passed part
            else:
                below = "likely_known"
            expected.append((part, ID[key], "known" if key in known else "likely_known", below))
    got = part_topics()
    assert got == expected
    rows = {r.key: r for r in table_rows()}
    assert all(rows[KEY[t]].must for _, t, *_ in got)  # extras are never known or likely known
    assert not {KEY[t] for _, t, *_ in got} & TIMED  # D28 and D29 never likely known


def test_problem_minutes_come_from_their_kinds():
    kinds = _kinds()
    by_topic: dict[str, list[tuple[int, str]]] = {}
    for rid, tid, _title, _url, kind, _source, _lang, sort in seed_resources():
        if kind == "practice":
            by_topic.setdefault(tid, []).append((sort, rid))
    expected = []
    for r in table_rows():
        for (_sort, rid), kind in zip(sorted(by_topic.get(r.id, [])), kinds.get(r.key, [])):
            expected.append((rid, RATES[kind]))
    assert est_minutes() == expected
    assert len(expected) == sum(len(_linked(r)) for r in table_rows())


def test_checks_for_other_languages_match_the_document():
    assert checks_not_cpp() == [(ID[k], v) for k, v in _checks_not_cpp().items()]


def test_migration_is_additive_and_touches_no_student_row():
    code = "\n".join(line.split("--", 1)[0] for line in migration_sql().splitlines())
    words = re.sub(r"'(?:[^']|'')*'", "''", code)
    up = words.upper()
    for word in ("TRUNCATE", "DROP TABLE", "DROP COLUMN", "RENAME", "DELETE FROM", "DO UPDATE SET LEVEL"):
        assert word not in up, word
    # Updates only fill the two new columns, and only where they are still empty.
    assert re.findall(r"UPDATE public\.(\w+)", code) == ["study_resources", "study_topics", "nova_unconfirmed_proposals"]
    assert "WHERE r.id = v.id::uuid AND r.est_minutes IS NULL" in code
    assert "WHERE t.id = v.id::uuid AND t.move_on_check_not_cpp IS NULL" in code
    # The only UPDATE of nova_unconfirmed_proposals resolves the proposal being confirmed.
    assert "WHERE id = p_proposal_id AND user_id = p_user_id;" in code
    # Every insert of content is safe to run twice.
    inserts = re.findall(r"INSERT INTO public\.(\w+)", code)
    assert inserts == ["level_check_parts", "level_check_problems", "level_check_part_topics", "student_coding_language"]
    assert code.count("ON CONFLICT DO NOTHING") == 3
    adds = re.findall(r"ADD COLUMN IF NOT EXISTS (\w+)", code)
    assert adds == ["est_minutes", "move_on_check_not_cpp"]
    for table in ("study_progress", "student_tracks", "student_knowledge", "tasks", "users"):
        assert not re.search(rf"\b(UPDATE|DELETE FROM|INSERT INTO) public\.{table}\b", code), table


def test_student_tables_have_row_level_security_on_their_own_rows():
    code = migration_sql()
    for table in ("student_coding_language", "student_problem_results"):
        assert f"ALTER TABLE public.{table} ENABLE ROW LEVEL SECURITY;" in code
        assert f"REVOKE ALL ON TABLE public.{table} FROM anon, authenticated, service_role;" in code
        assert not re.search(rf"GRANT[^;]*public\.{table} TO[^;]*anon", code)
        for action in ("select", "insert", "update", "delete"):
            policy = re.search(rf"CREATE POLICY {table}_{action} ON public\.{table}\n(.*?);", code, re.S)
            assert policy, (table, action)
            assert "user_id = (select auth.uid())" in policy.group(1), (table, action)
    for table in ("level_check_parts", "level_check_problems", "level_check_part_topics"):
        assert f"ALTER TABLE public.{table} ENABLE ROW LEVEL SECURITY;" in code
        assert f"GRANT SELECT ON TABLE public.{table} TO authenticated, service_role;" in code
        assert not re.search(rf"GRANT (INSERT|UPDATE|DELETE)[^;]*public\.{table}", code)
    # The backend never writes results.
    assert "GRANT SELECT ON TABLE public.student_problem_results TO service_role;" in code
    assert not re.search(r"GRANT (INSERT|UPDATE|DELETE)[^;]*student_problem_results TO service_role", code)
    assert "REVOKE ALL ON FUNCTION public.nova_confirm_coding_language(uuid, uuid) FROM PUBLIC, anon, authenticated;" in code
    assert "GRANT EXECUTE ON FUNCTION public.nova_confirm_coding_language(uuid, uuid) TO service_role;" in code


def test_migration_comes_after_the_seed_it_needs_and_is_the_newest():
    names = sorted(p.name for p in (ROOT / "supabase" / "migrations").glob("*.sql"))
    assert MIGRATION.name == "20270103090000_level_check.sql"
    # Only these later migrations, none of which touch the level check, come after it.
    assert names[names.index(MIGRATION.name) + 1:] == ["20270104090000_student_holidays.sql"]
    assert names.index("20270101090000_programming_dsa_tracks.sql") < names.index(MIGRATION.name)


def test_the_first_leetcode_topic_named_in_code_is_d1():
    from nova.services.level_check import FIRST_LEETCODE_TOPIC

    assert ID["D1"] == FIRST_LEETCODE_TOPIC
    assert catalog().topics[FIRST_LEETCODE_TOPIC].name == "Your first LeetCode problems"
