"""Nova's semester facts: the open semester's subjects, plus past summaries only.

No network, no keys: Supabase is the in-memory fake from test_nova_activity_context.
"""

from __future__ import annotations

from datetime import date
from typing import Any

from nova.services import facts_service as fs
from nova.services import facts_state
from nova.services import suggestions_cache
from nova.services.reasoning_service import _compress_snapshot
from tests.test_nova_activity_context import ME, OTHER, TODAY, _FakeSupabase, _snapshot

SUMMARY = {
    "label": "2026-S2", "starts_on": "2026-01-06", "ends_on": "2026-05-15",
    "subjects": [{"name": "Old Elective", "credits": 3, "exams": [{"type": "compre", "date": "2026-05-08"}],
                  "focused_minutes": 30, "topics_done": 2}],
    "total_focused_minutes": 300, "tasks_done": 12,
    "goals": [{"title": "DSA", "weekly_minutes": 180, "focused_minutes": 900}],
    "deadlines": {"done": [], "missed": [{"title": "Form", "due_date": "2026-03-01"}]},
    "cgpa": {"current_cgpa": 8.1, "credits_completed": 60, "target_cgpa": 8.5},
}


def _sem(label: str, year: int, sem: int, starts: str, ends: str, closed: str | None = None,
         summary: dict | None = None, user: str = ME) -> dict[str, Any]:
    return {"user_id": user, "label": label, "year_of_study": year, "semester": sem, "starts_on": starts,
            "ends_on": ends, "credits": 20 if closed is None else 18, "closed_at": closed, "summary": summary}


def _us(us_id: str, label: str, name: str, user: str = ME) -> dict[str, Any]:
    return {"id": us_id, "user_id": user, "semester": label, "subject_id": f"s-{us_id}", "custom_subject_id": None,
            "subjects": {"name": name, "short_name": name[:3]}, "custom_subjects": None}


def _tables() -> dict[str, list[dict[str, Any]]]:
    return {
        "users": [{"id": ME, "academic_year": 2, "current_semester": 2, "full_name": "A"}],
        "student_semesters": [
            _sem("2026-S2", 2, 2, "2026-01-06", "2026-05-15", closed="2026-05-20T10:00:00Z", summary=SUMMARY),
            _sem("2025-S1", 2, 1, "2025-08-01", "2025-12-18", closed="2025-12-20T10:00:00Z", summary={"tasks_done": 1}),
            _sem("2026-S1", 3, 1, "2026-08-01", "2026-12-18"),
            _sem("2026-S1", 1, 1, "2026-08-01", "2026-12-18", user=OTHER),
        ],
        "user_subjects": [
            _us("us-old", "2026-S2", "Old Elective"),
            _us("us-os", "2026-S1", "Operating Systems"),
            _us("us-other", "2026-S1", "Someone Else", user=OTHER),
        ],
        "user_subject_exams": [
            {"id": "e1", "user_subject_id": "us-old", "exam_type": "compre", "exam_date": "2027-01-04"},
            {"id": "e2", "user_subject_id": "us-os", "exam_type": "compre", "exam_date": "2026-12-10"},
        ],
    }


def test_semester_facts_open_and_past():
    rows = _tables()["student_semesters"][:3]
    current, past = fs.semester_facts(rows, TODAY)
    assert current == {
        "label": "2026-S1", "name": "3-1", "year_of_study": 3, "semester": 1,
        "starts_on": "2026-08-01", "ends_on": "2026-12-18", "credits": 20, "on_break": False, "ended": True,
    }
    assert [p["label"] for p in past] == ["2026-S2", "2025-S1"]  # newest first
    assert past[0] == {"label": "2026-S2", "name": "2-2", "summary": SUMMARY}


def test_semester_facts_on_break_and_none_open():
    current, _ = fs.semester_facts([_sem("2027-S2", 3, 2, "2027-01-06", "2027-05-15")], TODAY)
    assert current is not None and current["on_break"] and not current["ended"]
    assert fs.semester_facts([], TODAY) == (None, [])
    closed_only = [_sem("2026-S1", 3, 1, "2026-08-01", "2026-12-18", closed="2026-12-20T00:00:00Z", summary={})]
    assert fs.semester_facts(closed_only, TODAY)[0] is None


def test_snapshot_has_open_semester_subjects_and_past_summaries_only(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    fake = _FakeSupabase(_tables())
    snap = fs.get_facts_snapshot(fake, ME)
    assert [us["id"] for us in snap.user_subjects] == ["us-os"]
    assert [e["id"] for e in snap.user_subject_exams] == ["e2"]  # the old subject's exam lives in its summary
    assert snap.semester is not None and snap.semester["name"] == "3-1"
    assert [p["label"] for p in snap.past_semesters] == ["2026-S2", "2025-S1"]
    assert snap.past_semesters[0]["summary"]["subjects"][0]["exams"] == [{"type": "compre", "date": "2026-05-08"}]
    # academic_year / current_semester come from the open semester, not the users row.
    assert (snap.academic_year, snap.current_semester) == (3, 1)


def test_snapshot_never_reads_another_students_semesters(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    snap = fs.get_facts_snapshot(_FakeSupabase(_tables(), leaky=True), ME)
    assert snap.semester is not None and snap.semester["year_of_study"] == 3
    assert all(p["label"] != "2026-S1" for p in snap.past_semesters)


def test_snapshot_without_an_open_semester_has_no_subjects(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    tables = _tables()
    tables["student_semesters"] = [s for s in tables["student_semesters"] if s["closed_at"] or s["user_id"] != ME]
    snap = fs.get_facts_snapshot(_FakeSupabase(tables), ME)
    assert snap.user_subjects == [] and snap.user_subject_exams == [] and snap.semester is None
    assert (snap.academic_year, snap.current_semester) == (2, 2)  # falls back to the users row


def test_fetch_partial_after_a_close_refreshes_subjects_and_semesters(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    tables = _tables()
    # The student closed 2026-S1 and opened 2027-S2 with no subjects.
    for s in tables["student_semesters"]:
        if s["label"] == "2026-S1" and s["user_id"] == ME:
            s["closed_at"], s["summary"] = "2026-12-23T10:00:00Z", {"tasks_done": 5}
    tables["student_semesters"].append(_sem("2027-S2", 3, 2, "2027-01-06", "2027-05-15"))
    patch = fs.fetch_partial(_FakeSupabase(tables), ME, {"student_semesters"}, facts_state._TABLE_TO_FIELDS)
    assert patch["semester"]["label"] == "2027-S2" and patch["semester"]["on_break"]
    assert [p["label"] for p in patch["past_semesters"]] == ["2026-S1", "2026-S2", "2025-S1"]
    assert patch["user_subjects"] == [] and patch["user_subject_exams"] == [] and patch["topics"] == []
    assert (patch["academic_year"], patch["current_semester"]) == (3, 2)


def test_fetch_partial_for_subjects_uses_the_open_semester(monkeypatch):
    monkeypatch.setattr(fs, "student_today", lambda: TODAY)
    patch = fs.fetch_partial(_FakeSupabase(_tables()), ME, {"user_subject_exams"}, facts_state._TABLE_TO_FIELDS)
    assert [e["id"] for e in patch["user_subject_exams"]] == ["e2"]
    assert "user_subjects" not in patch and "semester" not in patch


def test_compressed_context_keeps_semester_and_trims_past_at_tier_3():
    snap = _snapshot(
        semester={"label": "2026-S1", "name": "3-1", "on_break": False},
        past_semesters=[{"label": "2026-S2", "name": "2-2", "summary": SUMMARY}],
    )
    t2 = _compress_snapshot(snap, 2)
    t3 = _compress_snapshot(snap, 3)
    assert t2["semester"]["name"] == t3["semester"]["name"] == "3-1"
    assert t2["past_semesters"][0]["summary"] == SUMMARY
    assert t3["past_semesters"] == [{"name": "2-2", "label": "2026-S2", "total_focused_minutes": 300,
                                     "tasks_done": 12, "cgpa": SUMMARY["cgpa"]}]


def test_suggestions_refresh_when_the_semester_changes():
    a = suggestions_cache.fingerprint({"semester": {"label": "2026-S1"}})
    b = suggestions_cache.fingerprint({"semester": {"label": "2027-S2"}})
    assert a != b
    assert suggestions_cache.fingerprint({}) == suggestions_cache.fingerprint({"semester": None})


def test_student_semesters_changes_mark_the_semester_fields_dirty():
    fields = facts_state._TABLE_TO_FIELDS["student_semesters"]
    assert {"semester", "past_semesters", "user_subjects", "user_subject_exams"} <= set(fields)
    assert TODAY == date(2026, 12, 23)
