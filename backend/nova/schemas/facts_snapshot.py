from datetime import datetime
from typing import Any

from pydantic import BaseModel, Field


class FactsSnapshot(BaseModel):
    snapshot_taken_at: datetime
    full_name: str | None
    academic_year: str | int | None
    branch: str | None
    current_semester: str | int | None
    dual_branch: str | None
    study_capacity: str | int | None
    user_subjects: list[dict]
    user_subject_exams: list[dict]
    capacity_today: list[dict]
    staleness_tracker: list[dict]
    standing_flags: list[dict]
    situation_flags: list[dict]
    nova_history: list[dict]
    career_units: list[dict]
    question_results: list[dict]
    user_topic_weights: list[dict]
    study_plans: list[dict]
    topics: list[dict]
    # Activity context. Defaults keep older snapshots (evals, tests, cached dumps) valid.
    # today: the student's date (Asia/Kolkata, ISO) the activity fields were built for.
    today: str | None = None
    # build_activity_facts() output; {} when there are no task or focus rows (or the fetch failed).
    activity: dict[str, Any] = Field(default_factory=dict)
    # Pending tasks, today .. today + 6, soonest first, at most 20:
    # {title, subject, planned_for, minutes, origin}. No ids.
    open_tasks: list[dict] = Field(default_factory=list)
    # Planned study minutes per weekday, {"mon": 120, ..., "sun": 0}; {} when not set.
    study_minutes_by_weekday: dict[str, int] = Field(default_factory=dict)
    # The student's own level per track: {"os": "learning", ...}, levels not_started | learning |
    # comfortable. A track that is absent is UNKNOWN; {} when nothing is saved (or the read failed).
    knowledge_levels: dict[str, str] = Field(default_factory=dict)
    # The one language the student codes in: cpp | java | python | other; None = never asked (or
    # the read failed). Code, examples and links follow it; Nova never suggests another.
    coding_language: str | None = None
    # The level check for programming and DSA (level_check_service.summary): parts (status of
    # each), next_part, ended, known (topic names), likely_known ({topic, confirm_with}: the one
    # problem that confirms it), not_for_language (names). {} when the student has no language and
    # no result (or the read failed). With any part tried, the level check decides for programming
    # and DSA instead of knowledge_levels.
    level_check: dict[str, Any] = Field(default_factory=dict)
    # The open semester, the only "current" one: {label, name ("3-1"), year_of_study, semester,
    # starts_on, ends_on, credits, on_break, ended}; None when the student has none. user_subjects
    # and user_subject_exams hold this semester's subjects only.
    semester: dict[str, Any] | None = None
    # Closed semesters, newest first: {label, name, summary}. The summary (dates, subjects with
    # credits, exam dates, focused minutes and topics done, totals, goals, deadlines, CGPA at
    # closing, and any result added later) is all Nova knows about an old semester.
    past_semesters: list[dict] = Field(default_factory=list)
    # The Home card's placement forecast, compact (placement_facts.placement_block); None when it
    # failed or took too long.
    placement: dict[str, Any] | None = None
    # Each placement track with topics, by short name: {"DSA": {state, done (topic names), left}}.
    tracks: dict[str, dict[str, Any]] = Field(default_factory=dict)
    # Facts the plan depends on that the student has not given (placement_forecast_service
    # .missing_facts); [] when none, None when they could not be checked.
    missing: list[str] | None = None

    def row_count(self) -> int:
        return sum(
            len(v) for k, v in self.model_dump().items() if isinstance(v, list)
        )
