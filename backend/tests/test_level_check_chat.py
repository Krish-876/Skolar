"""Chat and the level check: the coding language is proposed only from the student's own words and
saved on confirm; a claim to know DSA or programming is not saved as a level; Nova sees the language
and the level check, and no stated programming or DSA level once the check was tried."""

from __future__ import annotations

import re
from typing import Any

import pytest

from nova.prompts.nova_system_prompt import NOVA_SYSTEM_PROMPT
from nova.schemas.proposals import RawProposedFact
from nova.services import facts_service as fs
from nova.services import facts_state
from nova.services import proposals_service as ps
from nova.services.chat_service import STRUCTURED_FORMAT_INSTRUCTIONS
from nova.services.coding_language_words import language_from_words
from nova.services.knowledge_words import levels_in_plain_words
from tests.level_check_data import catalog_rows, part_problem_ids
from tests.test_nova_knowledge_proposals import (  # noqa: F401  (fixtures)
    H,
    P,
    USER,
    _never_read_env,
    _reply_with,
    client,
    db,
    level_fact,
    stage,
)

L = "student_coding_language"


def _confirm_language_rpc(fake, params: dict) -> str:
    """Python mirror of nova_confirm_coding_language (the real one: scripts/test_level_check.sql)."""
    rows = [r for r in fake.rows(P) if r["id"] == params["p_proposal_id"] and r["user_id"] == params["p_user_id"]
            and r["status"] == "pending" and r["proposal_type"] == "coding_language"]
    if not rows:
        return "not_found"
    prop = rows[0]
    existing = next((r for r in fake.rows(L) if r["user_id"] == prop["user_id"]), None)
    now = fake.tick()
    saved = existing is None or existing["updated_at"] <= prop["created_at"]
    if existing is None:
        fake.rows(L).append({"user_id": prop["user_id"], "language": prop["payload"]["language"], "updated_at": now})
    elif saved:
        existing.update(language=prop["payload"]["language"], updated_at=now)
    prop.update(status="confirmed" if saved else "rejected", resolved_at=now, resulting_row_id=None)
    return "confirmed" if saved else "superseded"


@pytest.fixture(autouse=True)
def _language_rpc(db):  # noqa: F811
    db.rpcs["nova_confirm_coding_language"] = _confirm_language_rpc


def lang_fact(words="I know Java", language="Java"):
    return RawProposedFact(kind="coding_language", language=language, student_words=words)


# --------------------------------------------------------------------------- the student's words


@pytest.mark.parametrize("words,language", [
    ("I know Java", "java"), ("I want to do DSA in Java", "java"), ("i code in python3", "python"),
    ("Python is what I use", "python"), ("I know C++", "cpp"), ("mostly cpp", "cpp"), ("c plus plus", "cpp"),
    ("I write JavaScript", "other"), ("golang mostly", "other"), ("I know C#", "other"),
])
def test_one_language_named_is_matched(words, language):
    assert language_from_words(words) == language


@pytest.mark.parametrize("words", [
    "", "I know DSA", "I want to learn coding", "I know C and Java", "Java or Python?", "I know Haskell", None,
    "section c-2", "I know C++ and Python", "I only know C",
])
def test_none_or_two_languages_are_never_guessed(words):
    assert language_from_words(words) is None


@pytest.mark.parametrize("words,language", [
    ("I know Java, not C++", "java"),
    ("I know Java and not C++", "java"),
    ("I don't want C++, I want to do DSA in Python", "python"),
    ("I don’t want to use C++. Python please", "python"),
    ("Instead of C++ I'd like to use Java for DSA", "java"),
    ("can we do it in java instead of c++?", "java"),
    ("I'd rather use Python than C++", "python"),
    ("I want to switch from C++ to Java", "java"),
    ("I don't know Java but I know Python", "python"),
    ("I can't code in C++, only Java", "java"),
    ("not c++ pls, python", "python"),
    ("I learnt C in first year but now I code in Python", None),  # C and Python both remain
])
def test_rejected_languages_are_left_out(words, language):
    assert language_from_words(words) == language


@pytest.mark.parametrize("words,ask", [
    ("I don't know Java", False),
    ("I don't know Java or Python", False),
    ("I know C", True),
    ("I only know C, not C++", True),
    ("I know C and Java", True),
    ("I'm okay with C++ or Python, whatever", True),
    ("I learnt C in first year but now I code in Python", True),
    ("what's the difference between Java and Python?", False),  # not about themselves
    ("I got a C in DSA", False),  # a grade, not a language
    ("I know Java, not C++", False),
])
def test_nothing_is_saved_and_nova_asks_when_unclear(words, ask):
    from nova.services.coding_language_words import language_needs_question

    if ask or words.startswith("I don't know"):
        assert language_from_words(words) is None
    assert language_needs_question(words) is ask


# --------------------------------------------------------------------------- proposals


def test_a_named_language_is_staged_and_saved_on_confirm(db):  # noqa: F811
    [s] = stage(db, [lang_fact()], question="I know Java, can we do DSA in it?")
    assert s.kind == "coding_language" and s.summary == "You code in Java"
    [row] = [r for r in db.rows(P)]
    assert row["payload"] == {"language": "java"} and row["user_subject_id"] is None
    assert db.rows(L) == []  # nothing saved before confirm
    res = ps.confirm_proposal(db, USER, s.id)
    assert (res.status, res.kind, res.resulting_row_id) == ("confirmed", "coding_language", None)
    assert [(r["user_id"], r["language"]) for r in db.rows(L)] == [(USER, "java")]
    assert ps.PROPOSAL_KIND_TO_DIRTY_TABLE["coding_language"] == L
    assert facts_state._TABLE_TO_FIELDS[L] == [
        "coding_language", "level_check", "placement", "tracks", "missing"]


@pytest.mark.parametrize("fact,question", [
    (lang_fact(words="I know Java", language="Python"), "I know Java"),  # the model named another
    (lang_fact(words="I know Java"), "what is Java?"),  # not the student's words
    (lang_fact(words="I know C and Java", language=None), "I know C and Java"),  # two languages
    (lang_fact(words="I like coding", language="C++"), "I like coding"),  # the model guessed
])
def test_a_language_not_named_by_the_student_is_dropped(db, fact, question):  # noqa: F811
    assert stage(db, [fact], question=question) == []
    assert db.rows(P) == []


@pytest.mark.parametrize("question,words,model_language,saved", [
    ("I know Java, not C++", "I know Java, not C++", "Java", "java"),
    ("I know Java, not C++", "I know Java", "Java", "java"),
    ("I know Java, not C++", "not C++", "Java", "java"),
    ("I know Java, not C++", "C++", "C++", None),  # a quote cut from "not C++"
    ("I know Java, not C++", "C++", "Java", None),
    ("I don't know Java", "I don't know Java", "Java", None),
    ("I know C", "I know C", "C", None),
    ("I know C and Java", "I know C and Java", "Java", None),
    ("I don't want C++, I want to do DSA in Python", "I want to do DSA in Python", "Python", "python"),
])
def test_real_sentences_save_only_the_language_the_student_kept(db, question, words, model_language, saved):  # noqa: F811
    staged = stage(db, [lang_fact(words=words, language=model_language)], question=question)
    if saved is None:
        assert staged == [] and db.rows(P) == []
        return
    [s] = staged
    ps.confirm_proposal(db, USER, s.id)
    assert [r["language"] for r in db.rows(L)] == [saved]


def test_nova_is_told_to_ask_when_two_languages_remain(client):  # noqa: F811
    from nova.services.chat_service import LANGUAGE_QUESTION_NOTE

    c, groq = client
    c.post(f"/chat/{USER}", json={"question": "I know C and Java"}, headers=H)
    c.post(f"/chat/{USER}", json={"question": "I know Java, not C++"}, headers=H)
    first, second = groq.requests[-2], groq.requests[-1]
    assert first[-2] == {"role": "system", "content": LANGUAGE_QUESTION_NOTE} and first[-1]["role"] == "user"
    assert LANGUAGE_QUESTION_NOTE not in [m["content"] for m in second]
    assert "Do not recommend one" in LANGUAGE_QUESTION_NOTE and "C++, Java, Python" in LANGUAGE_QUESTION_NOTE


def test_a_language_already_saved_is_not_proposed_again(db):  # noqa: F811
    assert stage(db, [lang_fact()], question="I know Java", snap={"coding_language": "java"}) == []


def test_a_language_saved_in_the_app_after_the_proposal_is_kept(db):  # noqa: F811
    [s] = stage(db, [lang_fact()], question="I know Java")
    db.rows(L).append({"user_id": USER, "language": "python", "updated_at": db.tick()})
    res = ps.confirm_proposal(db, USER, s.id)
    assert res.status == "rejected" and res.superseded
    assert db.rows(L)[0]["language"] == "python"


@pytest.mark.parametrize("track,words", [("DSA", "I know DSA well"), ("programming", "I am comfortable with programming")])
def test_a_claim_to_know_dsa_or_programming_is_not_saved_as_a_level(db, track, words):  # noqa: F811
    fact = level_fact(track=track, level="comfortable", words=words)
    assert stage(db, [fact], question=words) == []


def test_other_areas_still_take_a_stated_level(db):  # noqa: F811
    assert len(stage(db, [level_fact()])) == 1


def test_chat_route_proposes_the_language(client, db):  # noqa: F811
    c, groq = client
    groq.reply = _reply_with({"kind": "coding_language", "language": "Python",
                              "student_words": "I want to do DSA in Python"})
    body = c.post(f"/chat/{USER}", json={"question": "I want to do DSA in Python"}, headers=H).json()
    [p] = body["pending_proposals"]
    assert p["kind"] == "coding_language" and p["summary"] == "You code in Python"


# --------------------------------------------------------------------------- what Nova is told


def test_the_prompt_never_pushes_cpp_and_offers_the_check_for_dsa_claims():
    assert "Never suggest switching languages, to C++ or to anything else" in NOVA_SYSTEM_PROMPT
    assert "never treat C++ as the default" in NOVA_SYSTEM_PROMPT
    assert "offer the level check in the app" in NOVA_SYSTEM_PROMPT
    areas = re.search(r"one of these areas: (.*?)\.\n", STRUCTURED_FORMAT_INSTRUCTIONS).group(1).split(", ")
    assert "Operating Systems" in areas
    assert "Data Structures and Algorithms" not in areas and "Programming" not in areas
    text = " ".join(STRUCTURED_FORMAT_INSTRUCTIONS.split())
    assert "Never propose it for Programming or Data Structures and Algorithms" in text
    assert '"kind": "coding_language"' in STRUCTURED_FORMAT_INSTRUCTIONS


def test_stated_dsa_and_programming_levels_are_hidden_once_the_check_was_tried():
    snap = {"knowledge_levels": {"dsa": "comfortable", "programming": "learning", "os": "learning"},
            "level_check": {"parts": {"programming": "passed", "dsa_basics": "untried"}}}
    assert levels_in_plain_words(snap)["knowledge_levels"] == {"os": "still learning"}
    untried = dict(snap, level_check={"parts": {"programming": "untried"}})
    assert set(levels_in_plain_words(untried)["knowledge_levels"]) == {"dsa", "programming", "os"}


class _Rows:
    """Returns a table's rows whatever the filters (the level-check reads filter by this student)."""

    def __init__(self, tables: dict[str, list[dict[str, Any]]]):
        self.tables, self.read = tables, []

    def table(self, name):
        self.read.append(name)
        rows = self.tables.get(name, [])

        class Q:
            def __getattr__(self, _attr):
                return lambda *a, **k: self

            def execute(self):
                return type("R", (), {"data": rows})()

        return Q()


ME = "aaaaaaaa-0000-4000-8000-000000000001"


def test_facts_name_the_language_and_the_level_check():
    parts, topics = catalog_rows()
    results = [{"user_id": ME, "level_check_problem_id": i, "study_resource_id": None, "outcome": "alone",
                "recorded_on": "2027-01-04", "created_at": f"2027-01-04T10:0{n}:00+00:00"}
               for n, i in enumerate(part_problem_ids("programming"))]
    rows_db = _Rows({L: [{"user_id": ME, "language": "java"}], "student_problem_results": results,
                "level_check_parts": parts, "study_topics": topics})
    facts = fs._fetch_level_check(rows_db, ME)
    assert facts["coding_language"] == "java"
    check = facts["level_check"]
    assert check["parts"]["programming"] == "passed" and check["next_part"] == "dsa_basics"
    assert set(check["known"]) == {"Arrays and lists", "Strings"}
    assert {"topic": "Arithmetic, number types and overflow", "confirm_with": "1A Theatre Square"} in check["likely_known"]
    assert check["not_for_language"] == ["References and pointers"]


def test_facts_of_a_student_with_nothing_saved_read_only_two_small_tables():
    rows_db = _Rows({})
    assert fs._fetch_level_check(rows_db, ME) == {"coding_language": None, "level_check": {}}
    assert rows_db.read == [L, "student_problem_results"]


def test_a_failed_level_check_read_is_not_known():
    class Broken:
        def table(self, _name):
            raise RuntimeError("down")

    assert fs._fetch_level_check(Broken(), ME) == {"coding_language": None, "level_check": {}}


# --------------------------------------------------------------------------- GET /level-check


def test_level_check_route_returns_the_state_for_the_signed_in_student(client, monkeypatch):  # noqa: F811
    import nova.api.main as nova_app
    from nova.api.deps import get_supabase

    c, _ = client
    parts, topics = catalog_rows()
    rows = [{"user_id": "11111111-1111-4111-8111-111111111111", "level_check_problem_id": i,
             "study_resource_id": None, "outcome": "alone", "recorded_on": "2027-01-04",
             "created_at": f"2027-01-04T10:0{n}:00+00:00"} for n, i in enumerate(part_problem_ids("dsa_hard"))]
    me = "11111111-1111-4111-8111-111111111111"
    import shared.auth as auth
    from types import SimpleNamespace
    from unittest.mock import MagicMock

    fake_auth = MagicMock()
    fake_auth.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id=me))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fake_auth)
    nova_app.app.dependency_overrides[get_supabase] = lambda: _Rows({
        L: [{"user_id": me, "language": "python"}], "student_problem_results": rows,
        "level_check_parts": parts, "study_topics": topics})
    body = c.get(f"/level-check/{me}", headers=H).json()
    assert body["language"] == "python" and body["ended"] and body["end_reason"] == "passed_top"
    assert body["parts"] == {"programming": "untried", "dsa_basics": "untried", "dsa_patterns": "untried",
                             "dsa_hard": "passed"}
    assert {k["name"] for k in body["known"]} >= {'Hard problems: arrays and strings', 'Hard problems: lists, trees, heaps and graphs'}
    likely = {e["topic"]: e for e in body["likely_known"]}
    assert "Your first LeetCode problems" in {k["name"] for k in body["known"]}  # a DSA problem solved alone
    arrays = likely["Arrays: walking through and changing in place"]
    assert arrays["confirm_with"] == "Best Time to Buy and Sell Stock" and arrays["minutes"] == 30
    p2 = next(t for t in body["topics"] if t["id"] == "b0a00000-0000-4000-8000-000000001002")
    assert (p2["minutes"], p2["problem_count"], p2["move_on_check"]) == (65, 1, "50A accepted.")
    assert len(p2["usable_problem_ids"]) == 1
    assert (p2["name"], p2["track"]) == ("Input, output and variables", "programming")
    # Another student's state is refused before anything is read.
    assert c.get(f"/level-check/{'22222222-2222-4222-8222-222222222222'}", headers=H).status_code == 403
