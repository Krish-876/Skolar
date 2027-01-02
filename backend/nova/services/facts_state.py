"""
Tracks which parts of a student's FactsSnapshot have gone stale since it was
last built, via Realtime table-change events. Nova refetches only the
tables flagged dirty and patches them into the cached snapshot.

The API never starts the Realtime listener, so the whole snapshot is also
refetched once it is older than SNAPSHOT_MAX_AGE_SECONDS.

No lock is ever held during a network call. Each fetch takes a sequence
number when it starts; a result that finishes after a later-started fetch
has already been applied is discarded, so old data never replaces newer.
"""

import logging
import time
from collections.abc import Callable
from threading import Lock

from nova.schemas.facts_snapshot import FactsSnapshot
from nova.services import facts_service as fs

logger = logging.getLogger(__name__)

SNAPSHOT_MAX_AGE_SECONDS = 60

# What the placement forecast gives Nova (facts_service.PLACEMENT_TABLES lists the tables it reads;
# "users" is one of them, but its fields below are columns of that table).
_PLACEMENT_FIELDS = ["placement", "tracks", "missing"]

# maps table name (as it appears in a Realtime payload) -> snapshot field(s)
# it feeds, and the single-table fetcher to call for a targeted refresh.
_TABLE_TO_FIELDS = {
    "user_subjects": ["user_subjects"],
    "subjects": ["user_subjects"],  # name/short_name change on the FK side still needs a re-embed
    "custom_subjects": ["user_subjects"],
    "topics": ["topics"],
    "user_subject_exams": ["user_subject_exams"],
    "nova_capacity_log": ["capacity_today"],
    "staleness_tracker": ["staleness_tracker"],
    "standing_flags": ["standing_flags"],
    "situation_flags": ["situation_flags"],
    "nova_history": ["nova_history"],
    "career_units": ["career_units", *_PLACEMENT_FIELDS],
    "question_results": ["question_results"],
    "test_attempts": ["question_results"],  # attempt completion can flip independent of a question_results write
    "user_topic_weights": ["user_topic_weights"],
    "study_plans": ["study_plans"],
    # Activity context: fetch_partial rebuilds all four fields together for one "today".
    "tasks": ["today", "activity", "open_tasks", "study_minutes_by_weekday", *_PLACEMENT_FIELDS],
    "activity_log": ["today", "activity", "open_tasks", "study_minutes_by_weekday", *_PLACEMENT_FIELDS],
    "nova_config": ["today", "activity", "open_tasks", "study_minutes_by_weekday", *_PLACEMENT_FIELDS],
    "student_knowledge": ["knowledge_levels"],
    "student_coding_language": ["coding_language", "level_check", *_PLACEMENT_FIELDS],
    "student_problem_results": ["coding_language", "level_check", *_PLACEMENT_FIELDS],
    "student_cgpa": [*_PLACEMENT_FIELDS],
    "student_tracks": [*_PLACEMENT_FIELDS],
    "study_progress": [*_PLACEMENT_FIELDS],
    "users": ["full_name", "academic_year", "branch", "current_semester", "dual_branch", "study_capacity"],
    # The open semester decides which subjects are current.
    "student_semesters": [
        "semester", "past_semesters", "academic_year", "current_semester",
        "user_subjects", "user_subject_exams", "topics", *_PLACEMENT_FIELDS,
    ],
}


class FactsState:
    """Holds the last-built snapshot plus a set of dirty table names.
    Thread-safe since the Realtime callback fires on its own thread."""

    def __init__(self, supabase, user_id: str, clock: Callable[[], float] = time.monotonic):
        self._supabase = supabase
        self._user_id = user_id
        self._clock = clock
        self._lock = Lock()
        self._snapshot: FactsSnapshot | None = None
        self._fetched_at = 0.0  # when the last applied full fetch started
        self._started_seq = 0
        self._applied_seq = 0
        self._dirty: set[str] = set()
        self._pending_commit: set[str] = set()

    def mark_dirty(self, table: str) -> None:
        if table not in _TABLE_TO_FIELDS:
            return  # change on a table we don't surface to Nova - ignore
        with self._lock:
            self._dirty.add(table)

    def get(self) -> tuple[FactsSnapshot, dict]:
        """Returns an up-to-date snapshot, plus the patch dict of fields
        that changed since the previous call (empty dict if nothing did).
        First call's patch is the full snapshot dump - caller decides how
        to use that (ask_nova treats an empty history as "first turn" and
        sends it as full context regardless of what's passed here).

        The first fetch raises on failure. Later refetches that fail are
        logged and return the cached snapshot, to be retried next call.

        Note: this computes and applies the patch but does NOT drain the
        dirty set for good - call commit() only after the patch has actually
        been delivered (i.e. the model call succeeded), so a failed/retried
        turn doesn't lose the patch it never got to use."""
        with self._lock:
            cached = self._snapshot
            started_at = self._clock()
            full = cached is None or started_at - self._fetched_at > SNAPSHOT_MAX_AGE_SECONDS
            if cached is not None and not full and not self._dirty:
                return cached, {}

            pending = set(self._dirty)
            self._dirty.clear()
            self._started_seq += 1
            seq = self._started_seq

        fresh: FactsSnapshot | None = None
        partial: dict = {}
        try:
            if full:
                fresh = fs.get_facts_snapshot(self._supabase, self._user_id)
            else:
                partial = fs.fetch_partial(self._supabase, self._user_id, pending, _TABLE_TO_FIELDS)
        except Exception:
            with self._lock:
                self._dirty |= pending
                if self._snapshot is None:
                    raise
                logger.exception("Facts refetch failed; keeping the cached snapshot.")
                return self._snapshot, {}

        with self._lock:
            previous = self._snapshot
            if previous is not None and seq < self._applied_seq:
                self._dirty |= pending
                return previous, {}

            self._applied_seq = seq
            if fresh is not None:
                self._fetched_at = started_at
                self._snapshot = fresh
                if previous is None:
                    return fresh, fresh.model_dump()
                partial = _changed_fields(previous, fresh)
            elif previous is not None:  # a partial fetch only runs with a cached snapshot
                self._snapshot = previous.model_copy(update=partial)
            self._pending_commit |= pending
            return self._snapshot, partial

    def commit(self) -> None:
        """Call after the patch from get() has been successfully delivered
        to the model. Drains only the tables that were pending as of that
        get() call - anything marked dirty afterward (e.g. mid-flight) stays
        dirty for the next turn."""
        with self._lock:
            self._pending_commit = set()

    def rollback(self) -> None:
        with self._lock:
            self._dirty |= self._pending_commit
            self._pending_commit = set()


def _changed_fields(old: FactsSnapshot, new: FactsSnapshot) -> dict:
    before, after = old.model_dump(), new.model_dump()
    return {k: v for k, v in after.items() if k != "snapshot_taken_at" and v != before[k]}
