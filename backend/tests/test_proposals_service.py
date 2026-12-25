import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import pytest

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from nova.schemas.proposals import RawProposedFact  # noqa: E402
from nova.services.proposals_service import (  # noqa: E402
    confirm_proposal,
    confirm_turn,
    create_proposals,
    get_pending_proposals,
    reject_proposal,
    reject_turn,
)


class _FakeResult:
    def __init__(self, data: list[dict[str, Any]]):
        self.data = data


class _NotHelper:
    def __init__(self, query: "_FakeQuery"):
        self._query = query

    def is_(self, col: str, val: Any) -> "_FakeQuery":
        if val == "null" or val is None:
            self._query.rows = [r for r in self._query.rows if r.get(col) is not None]
        else:
            self._query.rows = [r for r in self._query.rows if r.get(col) != val]
        return self._query


class _FakeQuery:
    def __init__(self, table: "_FakeTable", rows: list[dict[str, Any]], update_payload: dict[str, Any] | None = None):
        self.table = table
        self.rows = rows
        self.update_payload = update_payload
        self.not_ = _NotHelper(self)

    def select(self, *_args: Any, **_kwargs: Any) -> "_FakeQuery":
        return self

    def eq(self, col: str, val: Any) -> "_FakeQuery":
        self.rows = [r for r in self.rows if r.get(col) == val]
        return self

    def in_(self, col: str, values: list[Any]) -> "_FakeQuery":
        self.rows = [r for r in self.rows if r.get(col) in values]
        return self

    def is_(self, col: str, val: Any) -> "_FakeQuery":
        if val == "null" or val is None:
            self.rows = [r for r in self.rows if r.get(col) is None]
        else:
            self.rows = [r for r in self.rows if r.get(col) == val]
        return self

    def order(self, col: str, desc: bool = False) -> "_FakeQuery":
        def sort_key(r: dict[str, Any]) -> Any:
            v = r.get(col)
            return ("" if v is None else str(v))

        self.rows.sort(key=sort_key, reverse=desc)
        return self

    def limit(self, count: int) -> "_FakeQuery":
        self.rows = self.rows[:count]
        return self

    def execute(self) -> _FakeResult:
        if self.update_payload is not None:
            if self.table.fail_update is not None and self.table.fail_update(self.update_payload, self.rows):
                raise RuntimeError("simulated update failure")
            if self.table.name == "nova_unconfirmed_proposals":
                # Enforce the CHECK on the post-update state, like Postgres
                # (a violating UPDATE changes nothing).
                for r in self.rows:
                    _assert_status_consistency({**r, **self.update_payload})
            for r in self.rows:
                r.update(self.update_payload)
            return _FakeResult(self.rows)
        return _FakeResult(self.rows)


def _assert_status_consistency(row: dict[str, Any]) -> None:
    """Mirrors nova_unconfirmed_proposals_status_consistency_chk."""
    status = row.get("status")
    resolved = row.get("resolved_at") is not None
    result = row.get("resulting_row_id") is not None
    ok = (
        (status == "pending" and not resolved and not result)
        or (status == "rejected" and resolved and not result)
        or (status == "confirmed" and resolved and result)
    )
    if not ok:
        raise AssertionError(f"CHECK nova_unconfirmed_proposals_status_consistency_chk violated: {row}")


class _FakeTable:
    def __init__(self, name: str = "") -> None:
        self.name = name
        self.fail_inserts = False
        # Called with (payload, matched rows) before an UPDATE; True makes it raise, changing nothing.
        self.fail_update: Any = None
        self.rows: list[dict[str, Any]] = []

    def select(self, *_args: Any, **_kwargs: Any) -> _FakeQuery:
        return _FakeQuery(self, self.rows.copy())

    def insert(self, payload: dict[str, Any]) -> _FakeQuery:
        if self.fail_inserts:
            raise RuntimeError("simulated destination write failure")
        row = dict(payload)
        if "id" not in row:
            row["id"] = str(uuid.uuid4())
        if "created_at" not in row:
            row["created_at"] = datetime.now(timezone.utc).isoformat()
        if self.name == "nova_unconfirmed_proposals":
            row.setdefault("status", "pending")
            row.setdefault("resolved_at", None)
            row.setdefault("resulting_row_id", None)
            _assert_status_consistency(row)
        self.rows.append(row)
        return _FakeQuery(self, [row])

    def update(self, payload: dict[str, Any]) -> _FakeQuery:
        return _FakeQuery(self, self.rows, update_payload=dict(payload))


class _FakeSupabase:
    def __init__(self) -> None:
        self._tables: dict[str, _FakeTable] = {
            n: _FakeTable(n)
            for n in (
                "nova_unconfirmed_proposals",
                "standing_flags",
                "situation_flags",
                "nova_history",
                "career_units",
            )
        }

    def table(self, name: str) -> _FakeTable:
        if name not in self._tables:
            self._tables[name] = _FakeTable(name)
        return self._tables[name]


@pytest.fixture
def fake_supabase() -> _FakeSupabase:
    return _FakeSupabase()


@pytest.fixture
def dummy_snapshot() -> dict[str, Any]:
    return {
        "user_subjects": [
            {
                "id": "subj-cs-1",
                "subjects": {"name": "Computer Networks", "short_name": "CN"},
            }
        ],
        "career_units": [
            {
                "id": "cu-quant-1",
                "name": "Quant Trading",
            }
        ],
    }


def test_stage_proposals(fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]) -> None:
    user_id = "user-test"
    turn_id = "turn-1"
    facts = [
        RawProposedFact(kind="standing_flag", text="Always explain derivations", target_subject_name="CN"),
        RawProposedFact(kind="situation_flag", text="Exams starting Monday"),
        RawProposedFact(kind="career_unit", text="Robotics Engineer", description="Hardware and control"),
    ]

    summaries = create_proposals(fake_supabase, user_id, turn_id, facts, dummy_snapshot)  # type: ignore[arg-type]
    assert len(summaries) == 3

    pending = get_pending_proposals(fake_supabase, user_id)  # type: ignore[arg-type]
    assert len(pending) == 3

    # Staging only: destination tables must remain empty
    assert len(fake_supabase.table("standing_flags").rows) == 0
    assert len(fake_supabase.table("situation_flags").rows) == 0
    assert len(fake_supabase.table("career_units").rows) == 0


def test_confirm_situation_flag_drops_source_column(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    user_id = "user-test"
    turn_id = "turn-sf"
    facts = [RawProposedFact(kind="situation_flag", text="Recovering from flu")]

    summaries = create_proposals(fake_supabase, user_id, turn_id, facts, dummy_snapshot)  # type: ignore[arg-type]
    pid = summaries[0].id

    res = confirm_proposal(fake_supabase, user_id, pid)  # type: ignore[arg-type]
    assert res.status == "confirmed"

    sf_rows = fake_supabase.table("situation_flags").rows
    assert len(sf_rows) == 1
    sf_row = sf_rows[0]
    assert sf_row["id"] == res.resulting_row_id
    assert sf_row["flag_text"] == "Recovering from flu"
    # CRITICAL: situation_flags schema does NOT have source column
    assert "source" not in sf_row


def test_confirm_and_supersede_all_four_kinds(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    user_id = "user-test"

    # 1. standing_flag
    now = datetime.now(timezone.utc).isoformat()
    old_sf = fake_supabase.table("standing_flags").insert({
        "user_id": user_id,
        "user_subject_id": None,
        "career_unit_id": None,
        "instruction_text": "Prefer bullet points",
        "confirmed_at": now,
        "superseded_at": None,
        "source": "conversation",
    }).execute().data[0]

    p1 = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t1",
        [RawProposedFact(kind="standing_flag", text="Prefer detailed paragraphs")],
        dummy_snapshot,
    )[0]
    res1 = confirm_proposal(fake_supabase, user_id, p1.id)  # type: ignore[arg-type]

    new_sf = [r for r in fake_supabase.table("standing_flags").rows if r["id"] == res1.resulting_row_id][0]
    assert new_sf["source"] == "conversation"
    assert new_sf["supersedes_id"] == old_sf["id"]
    assert old_sf["superseded_at"] is not None

    # 2. situation_flag
    old_sit = fake_supabase.table("situation_flags").insert({
        "user_id": user_id,
        "user_subject_id": None,
        "career_unit_id": None,
        "flag_text": "Mild headache",
        "confirmed_at": now,
        "superseded_at": None,
    }).execute().data[0]

    p2 = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t2",
        [RawProposedFact(kind="situation_flag", text="Severe migraine")],
        dummy_snapshot,
    )[0]
    res2 = confirm_proposal(fake_supabase, user_id, p2.id)  # type: ignore[arg-type]

    new_sit = [r for r in fake_supabase.table("situation_flags").rows if r["id"] == res2.resulting_row_id][0]
    assert "source" not in new_sit
    assert new_sit["supersedes_id"] == old_sit["id"]
    assert old_sit["superseded_at"] is not None

    # 3. nova_history
    old_hist = fake_supabase.table("nova_history").insert({
        "user_id": user_id,
        "user_subject_id": None,
        "career_unit_id": None,
        "content": "Flashcards worked well for Organic Chem",
        "confirmed_at": now,
        "superseded_at": None,
        "source": "conversation",
    }).execute().data[0]

    p3 = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t3",
        [RawProposedFact(kind="nova_history", text="Mind maps worked better for Organic Chem")],
        dummy_snapshot,
    )[0]
    res3 = confirm_proposal(fake_supabase, user_id, p3.id)  # type: ignore[arg-type]

    new_hist = [r for r in fake_supabase.table("nova_history").rows if r["id"] == res3.resulting_row_id][0]
    assert new_hist["source"] == "conversation"
    assert new_hist["supersedes_id"] == old_hist["id"]
    assert old_hist["superseded_at"] is not None

    # 4. career_unit (new unit created with source="conversation")
    p4 = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t4",
        [RawProposedFact(kind="career_unit", text="Data Scientist")],
        dummy_snapshot,
    )[0]
    res4 = confirm_proposal(fake_supabase, user_id, p4.id)  # type: ignore[arg-type]
    cu_rows = [r for r in fake_supabase.table("career_units").rows if r["id"] == res4.resulting_row_id]
    assert len(cu_rows) == 1
    assert cu_rows[0]["source"] == "conversation"


def test_career_unit_unpause_by_name(fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]) -> None:
    user_id = "user-test"
    paused_time = "2026-01-01T00:00:00Z"
    existing_cu = fake_supabase.table("career_units").insert({
        "user_id": user_id,
        "name": "Machine Learning Engineer",
        "description": "Old description",
        "paused_at": paused_time,
        "confirmed_at": paused_time,
        "source": "conversation",
    }).execute().data[0]

    # New proposal with whitespace and different casing
    p = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t-unpause",
        [RawProposedFact(kind="career_unit", text="  machine learning engineer  ", description="New description")],
        dummy_snapshot,
    )[0]

    res = confirm_proposal(fake_supabase, user_id, p.id)  # type: ignore[arg-type]
    assert res.resulting_row_id == existing_cu["id"]

    # Verify no duplicate row was created
    all_cus = fake_supabase.table("career_units").rows
    assert len(all_cus) == 1
    # Verify unpaused
    assert all_cus[0]["paused_at"] is None
    assert all_cus[0]["description"] == "New description"


def test_confirming_an_existing_weekly_goal_keeps_its_minutes(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    """A goal the student made in the app (weekly_minutes set) that Nova proposes again: confirming
    updates the same row and never touches weekly_minutes."""
    user_id = "user-test"
    goal = fake_supabase.table("career_units").insert({
        "user_id": user_id,
        "name": "Open source",
        "weekly_minutes": 150,
        "paused_at": None,
        "confirmed_at": "2026-12-01T00:00:00Z",
        "source": "student",
    }).execute().data[0]

    p = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t-goal",
        [RawProposedFact(kind="career_unit", text="open source", description="Contributing to OSS")],
        dummy_snapshot,
    )[0]
    res = confirm_proposal(fake_supabase, user_id, p.id)  # type: ignore[arg-type]

    assert res.resulting_row_id == goal["id"]
    rows = fake_supabase.table("career_units").rows
    assert len(rows) == 1
    assert rows[0]["weekly_minutes"] == 150
    assert rows[0]["source"] == "student"
    assert rows[0]["description"] == "Contributing to OSS"


def _unit(fake: _FakeSupabase, name: str, created: str, *, minutes: int | None = None,
          paused: bool = False, user_id: str = "user-test") -> dict[str, Any]:
    return fake.table("career_units").insert({
        "user_id": user_id,
        "name": name,
        "weekly_minutes": minutes,
        "paused_at": "2026-11-01T00:00:00Z" if paused else None,
        "confirmed_at": "2026-07-01T00:00:00Z",
        "source": "conversation",
        "created_at": created,
    }).execute().data[0]


def _confirm_name(fake: _FakeSupabase, snapshot: dict[str, Any], text: str) -> Any:
    p = create_proposals(
        fake,  # type: ignore[arg-type]
        "user-test",
        f"t-{uuid.uuid4().hex[:6]}",
        [RawProposedFact(kind="career_unit", text=text)],
        snapshot,
    )[0]
    return p, (lambda: confirm_proposal(fake, "user-test", p.id))  # type: ignore[arg-type]


def test_confirm_prefers_the_weekly_goal_then_unpaused_then_newest(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    newer_interest = _unit(fake_supabase, "DSA", "2026-12-01T00:00:00Z")
    goal = _unit(fake_supabase, "dsa ", "2026-07-01T00:00:00Z", minutes=120)
    _, confirm = _confirm_name(fake_supabase, dummy_snapshot, "DSA")
    assert confirm().resulting_row_id == goal["id"]
    assert newer_interest["paused_at"] is None  # the goal was active: nothing to pause

    # No weekly goal: an unpaused unit beats a newer paused one; among equals, the newest.
    old_active = _unit(fake_supabase, "Kotlin", "2026-07-01T00:00:00Z")
    _unit(fake_supabase, "kotlin", "2026-09-01T00:00:00Z", paused=True)
    _, confirm = _confirm_name(fake_supabase, dummy_snapshot, "KOTLIN")
    assert confirm().resulting_row_id == old_active["id"]
    _unit(fake_supabase, "Swift", "2026-07-01T00:00:00Z", paused=True)
    newest = _unit(fake_supabase, "swift", "2026-08-01T00:00:00Z", paused=True)
    _, confirm = _confirm_name(fake_supabase, dummy_snapshot, "Swift")
    assert confirm().resulting_row_id == newest["id"]


def test_resuming_a_paused_weekly_goal_pauses_the_active_same_name_unit(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    """Two rows: a paused weekly goal and an active unit of the same name with no weekly minutes
    (as onboarding can add). Confirming resumes the goal, keeps its minutes, pauses the other,
    and deletes or merges nothing."""
    goal = _unit(fake_supabase, "DSA", "2026-07-01T00:00:00Z", minutes=120, paused=True)
    onboarding = _unit(fake_supabase, " dsa", "2026-12-01T00:00:00Z")
    other_name = _unit(fake_supabase, "DSA practice", "2026-12-01T00:00:00Z")
    other_student = _unit(fake_supabase, "DSA", "2026-12-01T00:00:00Z", user_id="someone-else")

    _, confirm = _confirm_name(fake_supabase, dummy_snapshot, "dsa")
    assert confirm().resulting_row_id == goal["id"]
    assert goal["paused_at"] is None and goal["weekly_minutes"] == 120
    assert onboarding["paused_at"] is not None
    assert other_name["paused_at"] is None and other_student["paused_at"] is None
    assert len(fake_supabase.table("career_units").rows) == 4
    # At most one unpaused unit per exact name and student (the index the resume used to break).
    active = [(r["user_id"], r["name"]) for r in fake_supabase.table("career_units").rows if r["paused_at"] is None]
    assert len(active) == len(set(active))


def test_a_failed_resume_can_be_confirmed_again(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    goal = _unit(fake_supabase, "DSA", "2026-07-01T00:00:00Z", minutes=120, paused=True)
    onboarding = _unit(fake_supabase, "DSA", "2026-12-01T00:00:00Z")
    failures = iter([True])
    fake_supabase.table("career_units").fail_update = (
        lambda payload, rows: payload.get("paused_at", "x") is None and next(failures, False)
    )

    p, confirm = _confirm_name(fake_supabase, dummy_snapshot, "DSA")
    with pytest.raises(RuntimeError):
        confirm()
    # The first step stays done; the goal is still paused and the proposal pending again.
    assert onboarding["paused_at"] is not None and goal["paused_at"] is not None
    pending = [r for r in fake_supabase.table("nova_unconfirmed_proposals").rows if r["id"] == p.id]
    assert pending[0]["status"] == "pending"

    res = confirm()
    assert res.resulting_row_id == goal["id"]
    assert goal["paused_at"] is None and goal["weekly_minutes"] == 120
    assert onboarding["paused_at"] is not None
    assert len(fake_supabase.table("career_units").rows) == 2


def test_reject_proposal(fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]) -> None:
    user_id = "user-test"
    p = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "t-rej",
        [RawProposedFact(kind="standing_flag", text="Unwanted advice")],
        dummy_snapshot,
    )[0]

    res = reject_proposal(fake_supabase, user_id, p.id)  # type: ignore[arg-type]
    assert res.status == "rejected"

    prop_row = fake_supabase.table("nova_unconfirmed_proposals").rows[0]
    assert prop_row["status"] == "rejected"
    assert prop_row.get("resulting_row_id") is None
    assert len(fake_supabase.table("standing_flags").rows) == 0


def test_turn_batch_confirm_and_reject(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    user_id = "user-test"
    turn_id = "turn-batch"
    facts = [
        RawProposedFact(kind="standing_flag", text="Note 1"),
        RawProposedFact(kind="situation_flag", text="Note 2"),
    ]
    create_proposals(fake_supabase, user_id, turn_id, facts, dummy_snapshot)  # type: ignore[arg-type]

    results = confirm_turn(fake_supabase, user_id, turn_id)  # type: ignore[arg-type]
    assert len(results) == 2
    assert all(r.status == "confirmed" for r in results)

    # Batch reject on a second turn
    turn_2 = "turn-batch-2"
    create_proposals(fake_supabase, user_id, turn_2, facts, dummy_snapshot)  # type: ignore[arg-type]
    rej_results = reject_turn(fake_supabase, user_id, turn_2)  # type: ignore[arg-type]
    assert len(rej_results) == 2
    assert all(r.status == "rejected" for r in rej_results)


def test_supersession_scoped_to_table_and_units(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    user_id = "user-test"
    now = datetime.now(timezone.utc).isoformat()

    # Scope 1: standing_flags for Subject A
    row_subj_a = fake_supabase.table("standing_flags").insert({
        "user_id": user_id,
        "user_subject_id": "subj-cs-1",
        "career_unit_id": None,
        "instruction_text": "Networks old rule",
        "confirmed_at": now,
        "superseded_at": None,
        "source": "conversation",
    }).execute().data[0]

    # Scope 2: standing_flags for Subject B
    row_subj_b = fake_supabase.table("standing_flags").insert({
        "user_id": user_id,
        "user_subject_id": "subj-diff",
        "career_unit_id": None,
        "instruction_text": "Different subject rule",
        "confirmed_at": now,
        "superseded_at": None,
        "source": "conversation",
    }).execute().data[0]

    # Scope 3: standing_flags global (user-level)
    row_global = fake_supabase.table("standing_flags").insert({
        "user_id": user_id,
        "user_subject_id": None,
        "career_unit_id": None,
        "instruction_text": "Global rule",
        "confirmed_at": now,
        "superseded_at": None,
        "source": "conversation",
    }).execute().data[0]

    # Scope 4: situation_flags for Subject A (different table)
    row_sit = fake_supabase.table("situation_flags").insert({
        "user_id": user_id,
        "user_subject_id": "subj-cs-1",
        "career_unit_id": None,
        "flag_text": "Networks situation",
        "confirmed_at": now,
        "superseded_at": None,
    }).execute().data[0]

    # Propose new standing flag for Subject A ("CN" resolves to "subj-cs-1")
    p = create_proposals(
        fake_supabase,  # type: ignore[arg-type]
        user_id,
        "turn-scope",
        [RawProposedFact(kind="standing_flag", text="Networks NEW rule", target_subject_name="CN")],
        dummy_snapshot,
    )[0]

    res = confirm_proposal(fake_supabase, user_id, p.id)  # type: ignore[arg-type]

    new_row = [r for r in fake_supabase.table("standing_flags").rows if r["id"] == res.resulting_row_id][0]
    # Only row_subj_a should be superseded
    assert new_row["supersedes_id"] == row_subj_a["id"]
    assert row_subj_a["superseded_at"] is not None

    # Other scopes must NOT be touched
    assert row_subj_b["superseded_at"] is None
    assert row_global["superseded_at"] is None
    assert row_sit["superseded_at"] is None


def _stage_flag(fake_supabase: _FakeSupabase, snapshot: dict[str, Any], user_id: str = "u1"):
    fact = RawProposedFact(kind="standing_flag", text="Prefer short answers")
    return create_proposals(fake_supabase, user_id, "turn-x", [fact], snapshot)[0]


def test_double_confirm_second_is_404_and_one_destination_row(fake_supabase, dummy_snapshot) -> None:
    prop = _stage_flag(fake_supabase, dummy_snapshot)

    confirm_proposal(fake_supabase, "u1", prop.id)
    with pytest.raises(ValueError):
        confirm_proposal(fake_supabase, "u1", prop.id)

    assert len(fake_supabase.table("standing_flags").rows) == 1


def test_confirm_other_users_proposal_is_404(fake_supabase, dummy_snapshot) -> None:
    prop = _stage_flag(fake_supabase, dummy_snapshot, user_id="u1")
    with pytest.raises(ValueError):
        confirm_proposal(fake_supabase, "intruder", prop.id)
    with pytest.raises(ValueError):
        reject_proposal(fake_supabase, "intruder", prop.id)
    assert fake_supabase.table("nova_unconfirmed_proposals").rows[0]["status"] == "pending"
    assert fake_supabase.table("standing_flags").rows == []


def test_failed_destination_write_releases_claim(fake_supabase, dummy_snapshot, monkeypatch) -> None:
    prop = _stage_flag(fake_supabase, dummy_snapshot)

    def boom(*a: Any, **k: Any) -> str:
        raise RuntimeError("db down")

    monkeypatch.setattr("nova.services.proposals_service._confirm_flag_or_history", boom)
    with pytest.raises(RuntimeError):
        confirm_proposal(fake_supabase, "u1", prop.id)
    assert fake_supabase.table("nova_unconfirmed_proposals").rows[0]["status"] == "pending"

    monkeypatch.undo()
    confirm_proposal(fake_supabase, "u1", prop.id)  # retry now succeeds
    assert len(fake_supabase.table("standing_flags").rows) == 1


def test_reject_after_confirm_is_404(fake_supabase, dummy_snapshot) -> None:
    prop = _stage_flag(fake_supabase, dummy_snapshot)
    confirm_proposal(fake_supabase, "u1", prop.id)
    with pytest.raises(ValueError):
        reject_proposal(fake_supabase, "u1", prop.id)


def test_unknown_turn_is_404(fake_supabase) -> None:
    with pytest.raises(ValueError):
        confirm_turn(fake_supabase, "u1", "no-such-turn")
    with pytest.raises(ValueError):
        reject_turn(fake_supabase, "u1", "no-such-turn")


# ── Schema-aware confirm behaviour (status/resolved_at/resulting_row_id CHECK) ──


def test_confirm_sets_resulting_row_id_in_claiming_update(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    p = create_proposals(
        fake_supabase, "u1", "t", [RawProposedFact(kind="standing_flag", text="x")], dummy_snapshot  # type: ignore[arg-type]
    )[0]
    res = confirm_proposal(fake_supabase, "u1", p.id)  # type: ignore[arg-type]
    prop = fake_supabase.table("nova_unconfirmed_proposals").rows[0]
    assert prop["status"] == "confirmed"
    assert prop["resolved_at"] is not None
    assert prop["resulting_row_id"] == res.resulting_row_id
    assert fake_supabase.table("standing_flags").rows[0]["id"] == res.resulting_row_id


def test_double_confirm_second_caller_gets_404(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    p = create_proposals(
        fake_supabase, "u1", "t", [RawProposedFact(kind="situation_flag", text="x")], dummy_snapshot  # type: ignore[arg-type]
    )[0]
    confirm_proposal(fake_supabase, "u1", p.id)  # type: ignore[arg-type]
    with pytest.raises(ValueError):
        confirm_proposal(fake_supabase, "u1", p.id)  # type: ignore[arg-type]
    assert len(fake_supabase.table("situation_flags").rows) == 1


@pytest.mark.parametrize(
    ("kind", "table"),
    [("standing_flag", "standing_flags"), ("career_unit", "career_units")],
)
def test_destination_failure_releases_claim_to_pending(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any], kind: str, table: str
) -> None:
    p = create_proposals(
        fake_supabase, "u1", "t", [RawProposedFact(kind=kind, text="Thing")], dummy_snapshot  # type: ignore[arg-type]
    )[0]
    fake_supabase.table(table).fail_inserts = True
    with pytest.raises(RuntimeError):
        confirm_proposal(fake_supabase, "u1", p.id)  # type: ignore[arg-type]

    prop = fake_supabase.table("nova_unconfirmed_proposals").rows[0]
    assert (prop["status"], prop["resolved_at"], prop["resulting_row_id"]) == ("pending", None, None)
    assert fake_supabase.table(table).rows == []

    # Retry succeeds once the destination recovers.
    fake_supabase.table(table).fail_inserts = False
    res = confirm_proposal(fake_supabase, "u1", p.id)  # type: ignore[arg-type]
    assert res.status == "confirmed"


def test_unpause_existing_unit_records_existing_id_under_check(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    existing = fake_supabase.table("career_units").insert(
        {"user_id": "u1", "name": "Robotics", "paused_at": "2026-01-01T00:00:00Z", "confirmed_at": "2026-01-01T00:00:00Z"}
    ).execute().data[0]
    p = create_proposals(
        fake_supabase, "u1", "t", [RawProposedFact(kind="career_unit", text="robotics")], dummy_snapshot  # type: ignore[arg-type]
    )[0]
    res = confirm_proposal(fake_supabase, "u1", p.id)  # type: ignore[arg-type]
    assert res.resulting_row_id == existing["id"]
    assert fake_supabase.table("nova_unconfirmed_proposals").rows[0]["resulting_row_id"] == existing["id"]


def test_confirm_turn_satisfies_check_for_every_proposal(
    fake_supabase: _FakeSupabase, dummy_snapshot: dict[str, Any]
) -> None:
    facts = [
        RawProposedFact(kind="standing_flag", text="a"),
        RawProposedFact(kind="nova_history", text="b"),
        RawProposedFact(kind="career_unit", text="New Unit"),
    ]
    create_proposals(fake_supabase, "u1", "turn-x", facts, dummy_snapshot)  # type: ignore[arg-type]
    results = confirm_turn(fake_supabase, "u1", "turn-x")  # type: ignore[arg-type]
    rows = fake_supabase.table("nova_unconfirmed_proposals").rows
    assert {r["resulting_row_id"] for r in rows} == {r.resulting_row_id for r in results}
    assert all(r["status"] == "confirmed" and r["resulting_row_id"] for r in rows)
    with pytest.raises(ValueError):
        confirm_turn(fake_supabase, "u1", "turn-x")  # type: ignore[arg-type]
