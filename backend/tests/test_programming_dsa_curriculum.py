"""The programming and DSA tracks: docs/curriculum/programming-and-dsa.md and its seed migration must
match, and the data must be usable by the planner (prerequisites exist, no cycles, https links,
stated minutes, note lengths within the columns' limits).

Offline: no network, no database. The migration's behaviour on a real database (running it twice,
never touching other rows) is checked by scripts/test_programming_dsa_tracks.sql.
"""

from __future__ import annotations

import re
import uuid
from pathlib import Path

from tests.programming_dsa_curriculum import (
    DOC,
    ROOT,
    SEED,
    Link,
    Row,
    doc_text,
    level_rows,
    notes,
    seed_prereqs,
    seed_resources,
    seed_sql,
    seed_topics,
    table_rows,
)

from nova.services.knowledge_tracks import SHORT_NAMES, TRACKS, track_for

RATES = {"guided": 10, "CF 800": 20, "CF 900-1000": 30, "LC easy": 30, "LC medium": 45, "LC hard": 75}
LEARN = {20, 30, 45, 60}
BIG_O = re.compile(r"O\(|Big-O|complexity", re.I)
TIMED = {"D28", "D29"}  # speed and explaining aloud: the level check cannot show them
CHECKED = "2026-12-25"
LEVEL_PARTS = {"Programming": "programming", "DSA basics": "basics", "DSA patterns": "patterns", "DSA hard": "hard"}


def _rows() -> list[Row]:
    return table_rows()


def _by_key() -> dict[str, Row]:
    return {r.key: r for r in _rows()}


def _ancestors(key: str, by_key: dict[str, Row]) -> set[str]:
    seen: set[str] = set()
    todo = list(by_key[key].prereqs)
    while todo:
        k = todo.pop()
        if k not in seen:
            seen.add(k)
            todo.extend(by_key[k].prereqs)
    return seen


def _linked(r: Row) -> list[Link]:
    return [p for p in r.problems if isinstance(p, Link)]


# --------------------------------------------------------------------------- the document

def test_fifteen_programming_then_thirty_four_dsa_topics_in_four_parts():
    rows = _rows()
    assert [r.part for r in rows].count("programming") == 15
    assert [r.track for r in rows].count("dsa") == 34
    parts = [r.part for r in rows]
    assert parts == sorted(parts, key=["programming", "basics", "patterns", "hard"].index)
    assert sum(r.must for r in rows if r.track == "programming") == 13
    assert sum(r.must for r in rows if r.track == "dsa") == 29
    assert len({r.key for r in rows}) == len(rows)
    assert len({r.name for r in rows}) == len(rows)
    assert all(0 < len(r.name) <= 120 for r in rows)  # study_topics name CHECK


def test_ids_are_fixed_distinct_uuids_with_a_prefix_per_track():
    rows = _rows()
    assert len({r.id for r in rows}) == len(rows)
    for r in rows:
        assert str(uuid.UUID(r.id)) == r.id
        assert r.id.startswith("b0a00000-" if r.track == "programming" else "b0d5a000-"), r.key


def test_minutes_follow_their_stated_working():
    for r in _rows():
        total, count = 0, 0
        for term in re.split(r" \+ (?![^()]*\))", r.how):  # not inside "(90 + 30 review)"
            if term == "10 × CF 800":  # PX2: ten problems the student picks, one entry in the row
                total, count = total + 10 * RATES["CF 800"], count + 1
            elif m := re.fullmatch(r"learn (\d+)", term):
                assert int(m.group(1)) in LEARN, r.key
                total += int(m.group(1))
            elif m := re.fullmatch(r"(\d+) × (.+) (\d+)|1 (.+) (\d+)", term):
                n, kind, rate = (int(m.group(1)), m.group(2), int(m.group(3))) if m.group(1) else (1, m.group(4), int(m.group(5)))
                assert RATES[kind] == rate, (r.key, term)
                total, count = total + n * rate, count + n
            elif m := re.fullmatch(r"(\d+) sessions? × \((\d+) \+ (\d+) review\)", term):
                n = int(m.group(1))
                total, count = total + n * (int(m.group(2)) + int(m.group(3))), count + n
            elif term in ("written 30", "redo one wrong answer 30"):  # P11 and P12
                total += 30
                count += term.startswith("redo")
            else:
                raise AssertionError(f"{r.key}: unknown term {term!r}")
        assert total == r.minutes, r.key
        assert count == len(r.problems), f"{r.key}: the working counts {count} problems, the row lists {len(r.problems)}"
        assert 0 < r.minutes <= 6000  # est_minutes CHECK


def test_totals_at_the_top_are_the_sums_of_the_table():
    rows = _rows()

    def total(track: str, must: bool) -> int:
        return sum(r.minutes for r in rows if r.track == track and r.must == must)

    pm, px, dm, dx = total("programming", True), total("programming", False), total("dsa", True), total("dsa", False)
    assert (pm, px, dm, dx) == (1235, 265, 5435, 1050)
    text = doc_text()
    assert f"| `programming` (13 must + 2 extra topics) | {pm} min ≈ 21 h | {px} min ≈ 4 h |" in text
    assert f"| `dsa` (29 must + 5 extra topics) | {dm} min ≈ 91 h | {dx} min ≈ 18 h |" in text
    assert f"| **Both** | **{pm + dm} min ≈ 111 h** | {px + dx} min ≈ 22 h |" in text
    assert "The\nhours exclude revision" in text


def test_prerequisites_exist_come_first_and_have_no_cycles():
    rows, by_key = _rows(), _by_key()
    order = {r.key: n for n, r in enumerate(rows)}
    for r in rows:
        assert len(set(r.prereqs)) == len(r.prereqs), r.key
        for p in r.prereqs:
            assert p in by_key and p != r.key, (r.key, p)
            assert order[p] < order[r.key], f"{r.key} lists {p}, which comes later"  # so no cycle
            if r.must:
                assert by_key[p].must, f"must-have {r.key} needs extra {p}"
            if r.track == "programming":
                assert by_key[p].track == "programming", f"{r.key} needs dsa topic {p}"
    for r in rows:
        _ancestors(r.key, by_key)  # terminates: the order rule above rules out cycles


def test_every_topic_using_big_o_needs_p13():
    by_key = _by_key()
    all_notes = notes()
    order = list(by_key)
    for r in _rows():
        n = all_notes[r.key]
        text = " ".join([r.check, n.why, n.depth, n.skip])
        if r.key != "P13" and BIG_O.search(text):
            assert "P13" in _ancestors(r.key, by_key), f"{r.key} uses Big-O without needing P13"
        if r.track == "programming" and order.index(r.key) < order.index("P13"):
            assert not BIG_O.search(text), f"{r.key} uses Big-O before P13"


def test_timed_contests_need_every_must_have_basic_and_pattern():
    by_key = _by_key()
    needed = {r.key for r in _rows() if r.must and r.part in ("basics", "patterns")}
    assert needed <= _ancestors("D28", by_key)
    assert _ancestors("D29", by_key) >= {"D28"}


def test_hard_and_timed_topics_have_foundation_prerequisites():
    by_key = _by_key()
    for r in _rows():
        if r.part == "hard":
            assert any(by_key[p].part in ("basics", "patterns") for p in _ancestors(r.key, by_key)), r.key


def test_every_topic_has_a_check_and_three_short_notes():
    all_notes = notes()
    rows = _rows()
    assert set(all_notes) == {r.key for r in rows}
    for r in rows:
        assert r.check.strip() and len(r.check) <= 300, r.key  # move_on_check CHECK
        n = all_notes[r.key]
        for value in (n.why, n.depth, n.skip):
            assert value.strip() and len(value) <= 200, r.key  # the notes' CHECKs
    assert "senior" not in doc_text().lower()


def test_only_p11_is_cpp_only_and_its_note_says_so():
    rows = _rows()
    assert [r.key for r in rows if r.cpp_only] == ["P11"]
    assert notes()["P11"].why.startswith("C++ only. ")
    assert not any(notes()[r.key].why.startswith("C++ only") for r in rows if r.key != "P11")


def test_names_and_checks_are_language_neutral():
    cpp_words = re.compile(r"`|\bvector\b|std::|\bint\b|\bmain\b|\bcin\b|\bcout\b")
    for r in _rows():
        if not r.cpp_only:
            assert not cpp_words.search(r.name + " " + r.check), r.key


def test_links_are_https_tagged_with_their_source_and_language():
    sources = {
        "www.learncpp.com": "Learn C++", "en.cppreference.com": "cppreference", "usaco.guide": "USACO Guide",
        "www.programiz.com": "Programiz", "www.geeksforgeeks.org": "GeeksforGeeks",
        "www.techinterviewhandbook.org": "Tech Interview Handbook", "codeforces.com": "Codeforces",
        "leetcode.com": "LeetCode", "www.hackerrank.com": "HackerRank",
    }
    cpp_hosts = {"www.learncpp.com", "en.cppreference.com", "www.hackerrank.com"}
    for r in _rows():
        assert r.links and not r.links[0].backup and all(link.backup for link in r.links[1:]), r.key
        for link in [*r.links, *_linked(r)]:
            host = re.match(r"https://([^/]+)/", link.url)
            assert host and not re.search(r"\s", link.url), link.url
            assert link.source == sources[host.group(1)], link.url
            assert link.cpp == (host.group(1) in cpp_hosts), link.url
            assert link.title.strip()
        urls = [link.url for link in [*r.links, *_linked(r)]]
        if r.key == "D1":  # its learning link is its first problem's page, on purpose
            urls = urls[1:]
        assert len(urls) == len(set(urls)), r.key
    assert f"Links checked on {CHECKED}" in doc_text()


def test_counter_counts_every_linked_problem():
    for r in _rows():
        expected = 10 if r.key == "PX2" else len(r.problems)
        assert r.counter == expected, r.key
        assert len(_linked(r)) <= r.counter


def test_no_target_weeks_and_no_pace_proposal():
    text = doc_text()
    assert "Every topic has `target_week` empty." in text
    assert "spreads the remaining" not in text


# --------------------------------------------------------------------------- the level check

def test_level_check_tests_topics_of_its_own_part_with_problems_no_topic_uses():
    rows, by_key = _rows(), _by_key()
    used = {p.url for r in rows for p in _linked(r)}
    levels = level_rows()
    assert [name for name, *_ in levels] == list(LEVEL_PARTS)
    for name, probs, tested, known, likely in levels:
        part = LEVEL_PARTS[name]
        assert 2 <= len(probs) <= 3, name
        assert all(p.url not in used for p in probs), name
        assert all(by_key[k].part == part and by_key[k].must for k in tested), name
        assert known == list(dict.fromkeys(tested)), name
        assert likely == [r.key for r in rows if r.part == part and r.must and r.key not in tested
                          and r.key not in TIMED], name


def test_level_check_rules_are_written_down():
    text = doc_text()
    assert "**Passing a part means \"likely known\", not known.**" in text
    assert "The student chooses which part to start with." in text
    assert "If they fail it, go down one part." in text
    assert "must not count those topics as done until they are confirmed" in text


# --------------------------------------------------------------------------- the migration

def test_migration_topics_match_the_document():
    rows, all_notes = _rows(), notes()
    sort = {"programming": 0, "dsa": 0}
    expected = []
    for r in rows:
        sort[r.track] += 10
        n = all_notes[r.key]
        expected.append((r.id, r.track, r.name, "interview" if r.part == "hard" else "foundation", r.minutes,
                         sort[r.track], not r.must, r.counter, r.check, n.why, n.depth, n.skip))
    assert seed_topics() == expected
    assert "target_week" in seed_sql() and "v.sort_order, NULL," in seed_sql()  # no week for any topic


def test_migration_prerequisites_match_the_document():
    by_key = _by_key()
    expected = [(r.id, by_key[p].id) for r in _rows() for p in r.prereqs]
    got = seed_prereqs()
    assert len(got) == len(set(got)) == 80
    assert got == expected


def test_migration_links_match_the_document():
    expected = []
    for r in _rows():
        entries = [("backup" if link.backup else "primary", link) for link in r.links]
        entries += [("practice", p) for p in _linked(r)]
        for n, (kind, link) in enumerate(entries, start=1):
            expected.append((r.id, link.title, link.url, kind, link.source, "cpp" if link.cpp else None, n))
    got = seed_resources()
    assert [g[1:] for g in got] == expected
    assert len({g[0] for g in got}) == len(got) == 208
    for g in got:
        assert str(uuid.UUID(g[0])) == g[0]
    assert f"'{CHECKED} 00:00:00+00'::timestamptz" in seed_sql()


def test_migration_is_additive_safe_to_run_twice_and_touches_no_student_rows():
    code = "\n".join(line.split("--", 1)[0] for line in seed_sql().splitlines())
    words = re.sub(r"'(?:[^']|'')*'", "''", code)  # SQL without its text values (notes say "delete")
    assert re.findall(r"INSERT INTO public\.(\w+)", code) == ["study_topics", "study_topic_prereqs", "study_resources"]
    assert code.count("ON CONFLICT") == 3 and code.count("DO NOTHING") == 3
    for word in ("DO UPDATE", "UPDATE ", "DELETE", "TRUNCATE", "DROP TABLE", "DROP COLUMN", "RENAME"):
        assert word not in words.upper(), word
    # The only DROP replaces the kind CHECK by a wider one, and only while it lacks 'practice'.
    assert words.upper().count("DROP") == 1
    assert "DROP CONSTRAINT IF EXISTS study_resources_kind_check" in code
    assert "CHECK (kind IN ('primary', 'backup', 'practice'))" in code
    assert "LIKE '%practice%'" in code
    assert set(re.findall(r"ALTER TABLE public\.(\w+)", code)) == {"study_topics", "study_resources"}
    adds = re.findall(r"ADD COLUMN( IF NOT EXISTS)? (\w+)", code)
    assert sorted(name for _, name in adds) == sorted(
        ["move_on_check", "why_it_matters", "how_deep", "what_to_skip", "sort_order", "language"])
    assert all(if_not_exists for if_not_exists, _ in adds)
    for limit, column in [(300, "move_on_check"), (200, "why_it_matters"), (200, "how_deep"), (200, "what_to_skip")]:
        assert f"CHECK (btrim({column}) <> '' AND char_length({column}) <= {limit})" in code, column
    for table in ("study_progress", "student_tracks", "student_knowledge", "tasks", "users"):
        assert not re.search(rf"\bpublic\.{table}\b", code), table
    assert not re.search(r"\b(year|branch|semester|enrolled|user_subjects)\b", words, re.I)


def test_migration_is_newer_than_every_other_one():
    # Nothing comes before it unseen: later are only those building on it (the level check needs its
    # topics) and the ones named below.
    builds_on_it = {"20270103090000_level_check.sql"}
    # Later migrations that neither touch the curriculum nor build on it, named so none slips in unseen.
    unrelated_later = {"20270104090000_student_holidays.sql"}
    later = builds_on_it | unrelated_later
    others = [p.name for p in (ROOT / "supabase" / "migrations").glob("*.sql") if p != SEED]
    assert later <= set(others)
    assert SEED.name > max(n for n in others if n not in later)
    assert all(n > SEED.name for n in later)


# --------------------------------------------------------------------------- track names

def test_programming_is_a_track_in_the_backend():
    assert TRACKS["programming"] == "Programming" and SHORT_NAMES["programming"] == "Programming"
    assert list(TRACKS).index("programming") < list(TRACKS).index("dsa")
    for name in ("programming", "Programming basics", "learn to code", "cpp"):
        assert track_for(name) == "programming", name
    assert track_for("c++") is None  # normalised to "c": not guessed


def test_the_app_lists_the_same_tracks_in_the_same_order():
    dart = (ROOT / "lib" / "features" / "placement" / "domain" / "placement.dart").read_text(encoding="utf-8")
    block = re.search(r"const placementTrackNames = <String, String>\{(.*?)\};", dart, re.S)
    assert block
    app = re.findall(r"'(\w+)': '([^']+)'", block.group(1))
    assert app == list(TRACKS.items())


def test_paths_named_in_the_document_exist():
    text = DOC.read_text(encoding="utf-8")
    for path in re.findall(r"`((?:backend|lib|supabase|scripts)/[\w/.\-]+)`", text):
        assert Path(ROOT / path).exists(), path
