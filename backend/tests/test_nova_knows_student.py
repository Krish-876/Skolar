"""Nova sees the whole picture: the placement, tracks and missing facts, the "open" button and the
opening message of an empty chat. No network, no keys."""

from __future__ import annotations

import json
import time
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

import nova.api.main as nova_app
import nova.api.routers.forecast as forecast_route
import nova.services.clients as clients
import shared.auth as auth
from nova.api import sessions
from nova.api.deps import get_supabase, get_supabase_and_groq
from nova.evals.scenarios_placement import PLACEMENT_SCENARIOS
from nova.evals.scoring import score_mechanical, validate_expect
from nova.schemas.api import OPEN_ROUTES
from nova.schemas.facts_snapshot import FactsSnapshot
from nova.schemas.chat import ChatTurn
from nova.services import chat_service, chat_traffic, facts_state, placement_facts, suggestions_cache
from nova.services import facts_service as fs
from nova.services.chat_history_service import question_model_text
from nova.services.placement_facts import standing_line
from nova.services.reasoning_service import _compress_snapshot
from tests.nova_students import ME, TODAY, StudentDB, complete_tables, fresh_tables
from tests.test_nova_chat_history import FakeGroq

H = {"Authorization": "Bearer tok"}
ALL = ["open semester", "year of study", "study hours", "coding language", "level check result"]


@pytest.fixture(autouse=True)
def _isolated(monkeypatch):
    def reset():
        auth.rate_limiter.reset()
        auth.clear_auth_caches()
        sessions._STORE.clear()
        sessions._GUARDS.clear()
        suggestions_cache.clear_all()
        chat_traffic.clear()
        nova_app.app.dependency_overrides.clear()

    monkeypatch.setattr(auth, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(clients, "load_dotenv", lambda *a, **k: False)
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    monkeypatch.setattr(forecast_route, "student_today", lambda: TODAY)
    reset()
    yield
    reset()


def _api(monkeypatch, db, groq=None):
    user = MagicMock()
    user.auth.get_user.side_effect = lambda _t: SimpleNamespace(user=SimpleNamespace(id=ME))
    monkeypatch.setattr(auth, "get_auth_client", lambda: user)
    groq = groq or FakeGroq()
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (db, groq, None)
    nova_app.app.dependency_overrides[get_supabase] = lambda: db
    return TestClient(nova_app.app, raise_server_exceptions=False), groq


# --------------------------------------------------------------------------- the same as Home


@pytest.mark.parametrize("tables", [fresh_tables, complete_tables])
def test_the_placement_block_matches_the_forecast(monkeypatch, tables):
    db = StudentDB(tables())
    client, _ = _api(monkeypatch, db)
    home = client.get(f"/forecast/{ME}", headers=H)
    assert home.status_code == 200, home.text
    home = home.json()
    snap = fs.get_facts_snapshot(db, ME)
    block = snap.placement
    assert block["outlook"] == home["outlook"]
    assert block["standing"] == standing_line(home["outlook"], home["provisional"], home["cgpa"])
    for key in ("gate", "provisional", "cgpa"):
        if home[key] is None:
            assert block[key] is None
        else:
            assert block[key] and block[key] == {k: home[key][k] for k in block[key]}
    topic = home["next_topic"]
    assert (block["next"]["name"], block["next"]["minutes"], block["next"]["state"]) == (
        topic["name"], topic["est_minutes"], topic["track_state"])
    assert block["hours_per_week"] == {
        "needed": home["hours_per_week_needed"], "needed_cautious": home["hours_per_week_needed_cautious"],
        "planned": home["hours_per_week"]["stated"], "studied": home["hours_per_week"]["placement"]}
    assert sum(block["topics_left"].values()) == home["topics_left"]
    assert snap.missing == home["missing"]


def test_a_complete_student_gets_a_provisional_verdict_and_a_usual_gate():
    block = fs.get_facts_snapshot(StudentDB(complete_tables()), ME).placement
    assert block["gate"]["kind"] == "internship" and block["gate"]["basis"] == "usual"
    assert block["cgpa"]["status"] == "meets"


def test_tracks_say_what_is_started_paused_done_and_left():
    tracks = fs.get_facts_snapshot(StudentDB(complete_tables()), ME).tracks
    assert {n: t["state"] for n, t in tracks.items()} == {
        "Programming": "not started", "DSA": "started", "OS": "paused"}
    assert len(tracks["DSA"]["done"]) == 2 and tracks["OS"]["done"] == []
    block = fs.get_facts_snapshot(StudentDB(complete_tables()), ME).placement
    assert {n: t["left"] for n, t in tracks.items()} == block["topics_left"]


# --------------------------------------------------------------------------- missing


def test_a_fresh_student_misses_everything_that_can_be_known_and_a_complete_one_nothing():
    assert fs.get_facts_snapshot(StudentDB(fresh_tables()), ME).missing == ALL
    assert fs.get_facts_snapshot(StudentDB(complete_tables()), ME).missing == []


@pytest.mark.parametrize(
    ("column", "value", "missing"),
    [
        ("student_cgpa", {"user_id": ME, "current_cgpa": None, "credits_completed": 0}, ["CGPA"]),
        ("student_coding_language", None, ["coding language"]),
        ("student_problem_results", [], ["level check result"]),
    ],
)
def test_each_absent_fact_is_listed_alone(column, value, missing):
    tables = complete_tables()
    tables["users"][0][column] = value
    assert fs.get_facts_snapshot(StudentDB(tables), ME).missing == missing


def test_a_closed_semester_is_not_an_open_one_but_gives_the_year():
    tables = complete_tables()
    tables["users"][0]["student_semesters"][0]["closed_at"] = "2027-01-05T00:00:00Z"
    assert fs.get_facts_snapshot(StudentDB(tables), ME).missing == ["open semester"]


def _in_semester(year, semester, *, closed=False, **profile):
    """The complete student, with one semester record (open unless ``closed``)."""
    tables = complete_tables()
    row = tables["users"][0]
    row["student_semesters"][0].update(
        year_of_study=year, semester=semester, closed_at="2027-01-05T00:00:00Z" if closed else None)
    row.update({"academic_year": year, **profile})
    return tables


NO_CGPA = {"student_cgpa": None}
NO_LEVEL_CHECK = {"student_problem_results": []}


def test_a_first_semester_student_can_have_nothing_missing(monkeypatch):
    tables = _in_semester(1, 1, **NO_CGPA, **NO_LEVEL_CHECK, career_units=[])
    client, groq = _api(monkeypatch, StudentDB(tables), FakeGroq(STARTER))
    # Home hides its line on an empty list (placement_check_test.dart).
    assert client.get(f"/forecast/{ME}", headers=H).json()["missing"] == []
    # The opening is told where they stand, and to say it instead of asking.
    client.get(f"/chat/{ME}/suggestions", headers=H)
    system, facts = (m["content"] for m in groq.requests[0][:2])
    assert 'If "missing" is empty: ask nothing. Say where they stand' in system
    assert '"missing": []' in facts and '"standing": "' in facts


@pytest.mark.parametrize(
    ("year", "semester", "closed", "listed"),
    [(1, 1, False, False), (1, 1, True, True), (1, 2, False, True), (2, 1, False, True)],
)
def test_cgpa_is_listed_only_when_the_student_should_have_one(year, semester, closed, listed):
    missing = fs.get_facts_snapshot(StudentDB(_in_semester(year, semester, closed=closed, **NO_CGPA)), ME).missing
    assert ("CGPA" in missing) is listed


@pytest.mark.parametrize(
    ("year", "semester", "listed"), [(1, 1, False), (1, 2, False), (2, 1, True)])
def test_the_level_check_is_never_listed_for_a_first_year(year, semester, listed):
    missing = fs.get_facts_snapshot(StudentDB(_in_semester(year, semester, **NO_LEVEL_CHECK)), ME).missing
    assert ("level check result" in missing) is listed


def test_a_first_year_without_a_semester_record_is_known_by_their_profile():
    tables = fresh_tables()
    tables["users"][0]["academic_year"] = 1
    assert fs.get_facts_snapshot(StudentDB(tables), ME).missing == ["open semester", "study hours", "coding language"]


def test_a_goal_is_optional():
    tables = complete_tables()
    tables["users"][0]["career_units"] = tables["career_units"] = []
    assert fs.get_facts_snapshot(StudentDB(tables), ME).missing == []


# --------------------------------------------------------------------------- the forecast may fail


def test_a_failed_forecast_is_left_out_and_chat_still_answers(monkeypatch, caplog):
    db = StudentDB(complete_tables(), fail={"study_topics"})
    client, groq = _api(monkeypatch, db)
    r = client.post(f"/chat/{ME}", json={"question": "hi"}, headers=H)
    assert r.status_code == 200 and r.json()["message"] == groq.reply["message"]
    snap = sessions._STORE[ME].facts_state.get()[0]
    assert (snap.placement, snap.tracks, snap.missing) == (None, {}, None)
    assert snap.full_name == "Asha"  # the rest of the snapshot is there
    assert "placement forecast failed" in caplog.text


def test_a_slow_forecast_is_left_out_in_time(monkeypatch, caplog):
    monkeypatch.setattr(fs, "PLACEMENT_TIME_LIMIT_SECONDS", 0.2)
    started = time.monotonic()
    snap = fs.get_facts_snapshot(StudentDB(complete_tables(), delay={"study_topics": 1.5}), ME)
    # The level check reads study_topics too, so only the placement wait is bounded here.
    assert snap.placement is None and snap.missing is None
    assert "took too long" in caplog.text

    def slow(*_a):
        time.sleep(3)

    monkeypatch.setattr(fs, "load_placement_facts", slow)
    started = time.monotonic()
    assert fs.get_facts_snapshot(StudentDB(complete_tables()), ME).placement is None
    assert time.monotonic() - started < 1.5
    started = time.monotonic()
    patch = fs.fetch_partial(StudentDB(complete_tables()), ME, {"student_cgpa"}, facts_state._TABLE_TO_FIELDS)
    assert patch == placement_facts.NO_PLACEMENT_FACTS and time.monotonic() - started < 1.5


def test_every_placement_table_can_be_marked_dirty():
    assert fs.PLACEMENT_TABLES <= set(facts_state._TABLE_TO_FIELDS)


def test_the_facts_stay_far_below_the_token_cap_even_with_every_topic_done():
    tables = complete_tables()
    for row in tables["study_topics"]:
        row["study_progress"] = [{"user_id": ME, "status": "done", "counter_done": row.get("counter_total")}]
    groq = FakeGroq()
    snap = fs.get_facts_snapshot(StudentDB(tables), ME).model_dump(mode="json")
    chat_service.ask_nova(groq, snap, "plan my prep", [])
    assert chat_service._estimate_tokens(groq.requests[0]) < chat_service.GROQ_TPM_CAP / 2
    added = json.dumps({k: snap[k] for k in ("placement", "tracks", "missing")})
    assert len(added) // 4 < 900


def test_the_daily_plan_does_not_get_the_new_facts():
    snap = fs.get_facts_snapshot(StudentDB(complete_tables()), ME)
    for tier in (1, 2, 3):
        assert not {"placement", "tracks", "missing"} & set(_compress_snapshot(snap, tier))


# --------------------------------------------------------------------------- open


def _parse(**reply):
    return chat_service._parse_response_to_chat_response(json.dumps({"message": "m", **reply})).response


@pytest.mark.parametrize("route", OPEN_ROUTES)
def test_open_keeps_an_allowed_screen(route):
    assert _parse(open=route).open == route


@pytest.mark.parametrize("value", [None, "", "/dashboard", "/profile/", "https://x.test", "/study-hours?x=1", 3, ["/profile"]])
def test_open_drops_everything_else(value):
    response = _parse(open=value)
    assert response.open is None and response.message == "m"


def test_after_pointing_to_a_screen_the_next_message_sees_what_was_filled_in(monkeypatch):
    tables = complete_tables()
    config = tables.pop("nova_config")
    db = StudentDB(tables)
    client, groq = _api(monkeypatch, db)
    groq.reply = {"type": "chat", "message": "How much time do you have?", "open": "/study-hours"}
    assert client.post(f"/chat/{ME}", json={"question": "plan my prep"}, headers=H).json()["open"] == "/study-hours"
    db.tables["nova_config"] = config  # the student sets their hours on that screen
    groq.reply = {"type": "chat", "message": "ok"}
    client.post(f"/chat/{ME}", json={"question": "done"}, headers=H)
    assert '"missing": ["study hours"]' in groq.requests[0][1]["content"]
    assert '"missing": []' in groq.requests[1][1]["content"]


# --------------------------------------------------------------------------- the opening message


STARTER = {"opening": "I'm Nova. How are college and placements going?", "suggestions": ["Quiz me on OS"]}


def test_the_opening_comes_with_the_suggestions_in_one_cached_call(monkeypatch):
    client, groq = _api(monkeypatch, StudentDB(fresh_tables()), FakeGroq(STARTER))
    for _ in range(3):
        body = client.get(f"/chat/{ME}/suggestions", headers=H).json()
        assert body == {"suggestions": ["Quiz me on OS"], "opening": STARTER["opening"]}
    assert len(groq.requests) == 1
    assert json.dumps(ALL) in groq.requests[0][1]["content"]


@pytest.mark.parametrize("opening", [None, "", "  ", 5, "x" * (chat_service.MAX_OPENING_CHARS + 1)])
def test_an_unusable_opening_is_left_out_and_the_suggestions_stay(monkeypatch, opening):
    client, _ = _api(monkeypatch, StudentDB(fresh_tables()), FakeGroq({**STARTER, "opening": opening}))
    assert client.get(f"/chat/{ME}/suggestions", headers=H).json() == {
        "suggestions": ["Quiz me on OS"], "opening": None}


def test_the_answer_to_the_opening_reaches_the_model_with_it_once(monkeypatch):
    db = StudentDB(fresh_tables())
    client, groq = _api(monkeypatch, db, FakeGroq(STARTER))
    client.get(f"/chat/{ME}/suggestions", headers=H)
    groq.reply = {"type": "chat", "message": "Which language do you code in?"}
    client.post(f"/chat/{ME}", json={"question": "a bit lost honestly"}, headers=H)
    first = groq.requests[1]
    assert first[-2:] == [{"role": "assistant", "content": STARTER["opening"]},
                          {"role": "user", "content": "a bit lost honestly"}]
    client.post(f"/chat/{ME}", json={"question": "Python"}, headers=H)
    second = groq.requests[2]
    # Not sent again as its own message; the saved question still says what it answered.
    assert [m["role"] for m in second[2:]].count("assistant") == 1
    saved = next(m["content"] for m in second if m["role"] == "user")
    assert STARTER["opening"] in saved and saved.endswith("a bit lost honestly")


def test_a_question_without_an_opening_is_saved_as_it_is():
    assert question_model_text("hi") == "hi"


# --------------------------------------------------------------------------- the rules Nova is given


def test_the_prompts_hold_the_rules():
    system, opening = chat_service.NOVA_SYSTEM_PROMPT, chat_service.OPENING_INSTRUCTIONS
    assert "__" not in system and "__" not in opening
    for text in ("One question per reply", "justify low marks", "personal matters", "give it in full first"):
        assert text in system, text
    for text in ("usually around", "first estimate", "you don't know that company's cut-off"):
        assert text in system and text in opening, text
    assert "exactly one open question" in opening and "justify" not in opening
    for route in OPEN_ROUTES:
        assert route in system


@pytest.mark.parametrize("scenario", PLACEMENT_SCENARIOS, ids=lambda s: s["id"])
def test_placement_scenarios_are_well_formed(scenario):
    FactsSnapshot.model_validate(scenario["snapshot"])
    assert validate_expect(scenario["expect"]) == []


def test_question_and_open_rules():
    reply = {"type": "chat", "message": "Ready? How many hours?", "open": "/study-hours"}
    assert [r.passed for r in score_mechanical({"exact_questions": 2, "open_one_of": ["/study-hours"]}, reply)] == [
        True, True]
    assert [r.passed for r in score_mechanical({"exact_questions": 1, "open_one_of": ["none"]}, reply)] == [
        False, False]
    assert validate_expect({"exact_questions": -1}) and validate_expect({"open_one_of": []})


@pytest.mark.parametrize(
    ("outlook", "provisional", "limited", "expected"),
    [
        ("unknown", ("likely", []), False, "First estimate: likely on track, if they keep to the hours they planned."),
        ("unknown", ("behind", []), False, "First estimate: behind."),
        ("unknown", ("at_risk", []), False, "First estimate: it could be tight with the hours they planned."),
        ("unknown", ("at_risk", ["cgpa_below"]), True, "First estimate: at risk, because their CGPA is low"),
        ("unknown", ("at_risk", ["no_placement_time"]), False, "at risk, because no recorded week has placement time"),
        ("unknown", None, False, "Not enough information to tell yet."),
        ("at_risk", None, True, "At risk because of their CGPA, not their study pace."),
        ("at_risk", None, False, "It could be tight at the current pace."),
        ("likely", None, False, "Likely on track at the current pace."),
    ],
)
def test_the_standing_uses_the_home_cards_words(outlook, provisional, limited, expected):
    first = None if provisional is None else {"outlook": provisional[0], "because": provisional[1]}
    line = standing_line(outlook, first, {"limits_verdict": limited})
    assert expected in line
    assert ("Based on planned hours, not hours studied." in line) is (provisional is not None)


@pytest.mark.parametrize(
    ("missing", "history", "opening", "noted"),
    [
        (["goal"], [], None, True),
        (["goal"], [], "Hi, how is it going?", False),
        (["goal"], [ChatTurn(role="user", content="a"), ChatTurn(role="assistant", content="b")], None, False),
        ([], [], None, False),
        (None, [], None, False),
    ],
)
def test_the_first_question_of_a_chat_is_an_open_one(missing, history, opening, noted):
    groq = FakeGroq()
    chat_service.ask_nova(groq, {"missing": missing}, "plan my prep", history, opening=opening)
    notes = [m for m in groq.requests[0] if m["content"] == chat_service.FIRST_QUESTION_NOTE]
    assert bool(notes) is noted
    assert groq.requests[0][-1] == {"role": "user", "content": "plan my prep"}
