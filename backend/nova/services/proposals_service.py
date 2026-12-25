"""
Conversation propose/confirm layer - spec §5.

Chat never writes standing_flags/situation_flags/nova_history/career_units
directly. It stages a candidate row in nova_unconfirmed_proposals, which has
zero effect on facts_service/reasoning (it isn't one of the fetched tables).
Only confirm_proposal()/confirm_turn() ever touch the real destination
tables, and only in response to an explicit student action - never inferred
from free text.

knowledge_level proposals (a student's own level in a track) follow the same
gate. Code, not the model, maps the track name and the plain-words level to
stored values, and a proposal is kept only when the student's own words in
this message state it; anything that does not match is dropped, never guessed.
Confirming runs nova_confirm_knowledge_level, which upserts student_knowledge
in one transaction unless a newer level was saved after the proposal was made.

coding_language proposals (the one language the student codes in) follow the same gate: code
matches the language in the student's own words in this message (coding_language_words), never the
model's word for it alone, and drops anything that does not name exactly one language. Confirming
runs nova_confirm_coding_language, which saves the same student_coding_language row the app writes
unless a newer one was saved after the proposal was made. For programming and DSA the level check
decides, so a knowledge_level proposal for those tracks is dropped: Nova offers the check instead.

Supersession (spec §2a's contradiction rule) is resolved at confirm time,
not at proposal-creation time, so a proposal sitting unconfirmed for a while
never goes stale against facts that changed in the meantime.
"""

import logging
import re
import uuid
from datetime import datetime, timezone
from typing import Any, cast

from supabase import Client

from nova.schemas.proposals import (
    PendingProposal,
    ProposalResolution,
    ProposalSummary,
    RawProposedFact,
)
from nova.services.coding_language_words import language_from_words, mentions
from nova.services.knowledge_tracks import track_for, track_name
from nova.services.knowledge_words import LEVEL_WORDS, level_from_words
from nova.services.level_check import CHECK_TRACKS

logger = logging.getLogger(__name__)

_TABLE_FOR_KIND: dict[str, str] = {
    "standing_flag": "standing_flags",
    "situation_flag": "situation_flags",
    "nova_history": "nova_history",
}

_TEXT_FIELD_FOR_KIND: dict[str, str] = {
    "standing_flag": "instruction_text",
    "situation_flag": "flag_text",
    "nova_history": "content",
}


def _resolve_subject_id(snapshot: dict, name: str | None) -> str | None:
    if not name:
        return None
    needle = name.strip().lower()
    for row in snapshot.get("user_subjects", []):
        subj = row.get("subjects") or {}
        custom = row.get("custom_subjects") or {}
        candidates = [subj.get("name"), subj.get("short_name"), custom.get("name")]
        if any(c and c.strip().lower() == needle for c in candidates):
            return row.get("id")
    return None


def _resolve_career_unit_id(snapshot: dict, name: str | None) -> str | None:
    if not name:
        return None
    needle = name.strip().lower()
    for row in snapshot.get("career_units", []):
        if (row.get("name") or "").strip().lower() == needle:
            return row.get("id")
    return None


_MIN_STUDENT_WORDS = 3  # characters, after normalising


def _normalise_words(text: str) -> str:
    text = text.lower().replace("\u2019", "'").replace("\u2018", "'")
    text = re.sub(r"[^\w' ]+", " ", text)
    return " ".join(text.split())


def _stated_in(student_words: str | None, question: str | None) -> bool:
    """The model must quote the student's own words from this message; they must really be there."""
    if not student_words or not question:
        return False
    words = _normalise_words(student_words)
    return len(words) >= _MIN_STUDENT_WORDS and words in _normalise_words(question)


def _knowledge_level_payload(
    fact: RawProposedFact, snapshot: dict, question: str | None, seen: set[str]
) -> tuple[dict[str, Any], str] | None:
    """(payload, summary) for a knowledge_level proposal, or None to drop it. Logs only why,
    never any chat text."""
    track = track_for(fact.track)
    level = level_from_words(fact.level)
    reason = None
    if track is None:
        reason = "unknown track"
    elif level is None:
        reason = "unknown level"
    elif track in CHECK_TRACKS:
        reason = "the level check decides for this track"
    elif not _stated_in(fact.student_words, question):
        reason = "not stated by the student in this message"
    elif track in seen:
        reason = "duplicate track in one turn"
    else:
        levels = snapshot.get("knowledge_levels")
        if isinstance(levels, dict) and levels.get(track) == level:
            reason = "level already saved"
    if reason is not None or track is None or level is None:
        logger.info("Dropped a knowledge_level proposal: %s", reason)
        return None
    seen.add(track)
    return {"track": track, "level": level}, f"{track_name(track)}: {LEVEL_WORDS[level]}"


CODING_LANGUAGE_SUMMARY = {
    "cpp": "You code in C++",
    "java": "You code in Java",
    "python": "You code in Python",
    "other": "You code in a language other than C++, Java or Python",
}


def _coding_language_payload(
    fact: RawProposedFact, snapshot: dict, question: str | None, seen: set[str]
) -> tuple[dict[str, Any], str] | None:
    """(payload, summary) for a coding_language proposal, or None to drop it. The language comes
    from the student's whole message (languages they reject left out), so a quote cut from "not
    C++" never saves C++; the quote may name no other language, and the model's ``language`` may
    only agree. Logs only why, never any chat text."""
    language = language_from_words(question if question else fact.student_words)
    quoted = {m.language for m in mentions(fact.student_words) if not m.rejected}
    named = language_from_words(fact.language) if fact.language else None
    reason = None
    if language is None:
        reason = "no single language in the student's words"
    elif not quoted <= {language}:
        reason = "the quoted words name another language"
    elif fact.language and named != language:
        reason = "the model named a different language"
    elif not _stated_in(fact.student_words, question):
        reason = "not stated by the student in this message"
    elif "coding_language" in seen:
        reason = "duplicate in one turn"
    elif snapshot.get("coding_language") == language:
        reason = "language already saved"
    if reason is not None or language is None:
        logger.info("Dropped a coding_language proposal: %s", reason)
        return None
    seen.add("coding_language")
    return {"language": language}, CODING_LANGUAGE_SUMMARY[language]


def _summarize(fact: RawProposedFact, subject_name: str | None, career_name: str | None) -> str:
    target = subject_name or career_name
    suffix = f" ({target})" if target else ""
    labels = {
        "standing_flag": "Remember",
        "situation_flag": "Note",
        "nova_history": "Remember what's worked",
        "career_unit": "Start tracking",
    }
    return f"{labels[fact.kind]}{suffix}: {fact.text}"


def create_proposals(
    supabase: Client,
    user_id: str,
    turn_id: str,
    raw_facts: list[RawProposedFact],
    snapshot: dict,
    question: str | None = None,
) -> list[ProposalSummary]:
    """Stages each candidate fact as a pending row. Never writes to the
    real destination tables - that only happens on confirm.

    ``question`` is the student's message of this turn: a knowledge_level
    proposal is kept only when its student_words are found in it."""
    created: list[ProposalSummary] = []
    seen_tracks: set[str] = set()

    for fact in raw_facts:
        if fact.kind in ("knowledge_level", "coding_language"):
            staged = (
                _knowledge_level_payload(fact, snapshot, question, seen_tracks)
                if fact.kind == "knowledge_level"
                else _coding_language_payload(fact, snapshot, question, seen_tracks)
            )
            if staged is None:
                continue
            payload, summary = staged
            user_subject_id = career_unit_id = None
        else:
            user_subject_id = _resolve_subject_id(snapshot, fact.target_subject_name)
            career_unit_id = (
                None if fact.kind == "career_unit" else _resolve_career_unit_id(snapshot, fact.target_career_unit_name)
            )

            if fact.kind == "career_unit":
                payload = {"name": fact.text, "description": fact.description}
            else:
                payload = {_TEXT_FIELD_FOR_KIND[fact.kind]: fact.text}

            summary = _summarize(fact, fact.target_subject_name, fact.target_career_unit_name)

        row = cast(
            dict[str, Any],
            (
                supabase.table("nova_unconfirmed_proposals")
                .insert(
                    {
                        "user_id": user_id,
                        "turn_id": turn_id,
                        "proposal_type": fact.kind,
                        "user_subject_id": user_subject_id,
                        "career_unit_id": career_unit_id,
                        "payload": payload,
                        "proposed_summary": summary,
                    }
                )
                .execute()
                .data[0]
            ),
        )
        created.append(
            ProposalSummary(id=row["id"], turn_id=turn_id, kind=fact.kind, summary=summary)
        )

    return created


def get_pending_proposals(supabase: Client, user_id: str) -> list[PendingProposal]:
    rows = cast(
        list[dict[str, Any]],
        (
            supabase.table("nova_unconfirmed_proposals")
            .select("*")
            .eq("user_id", user_id)
            .eq("status", "pending")
            .order("created_at", desc=False)
            .execute()
            .data
        ),
    )
    return [
        PendingProposal(
            id=r["id"],
            turn_id=r["turn_id"],
            kind=r["proposal_type"],
            summary=r["proposed_summary"],
            created_at=r["created_at"],
        )
        for r in rows
    ]


def _claim_pending_proposal(
    supabase: Client,
    user_id: str,
    proposal_id: str,
    new_status: str,
    now: str,
    resulting_row_id: str | None = None,
) -> dict[str, Any]:
    """Atomically move a pending proposal to ``new_status``.

    The UPDATE is filtered on id, user_id and status='pending', so of two
    concurrent callers exactly one gets a returned row; the other gets
    ValueError (-> 404). Doubles as the ownership check.

    status, resolved_at and resulting_row_id are set in this one UPDATE
    because the table's status-consistency CHECK requires a confirmed row to
    carry all of them (rejected rows must have resulting_row_id NULL)."""
    rows = cast(
        list[dict[str, Any]],
        (
            supabase.table("nova_unconfirmed_proposals")
            .update({"status": new_status, "resolved_at": now, "resulting_row_id": resulting_row_id})
            .eq("id", proposal_id)
            .eq("user_id", user_id)
            .eq("status", "pending")
            .execute()
            .data
        ),
    )
    if not rows:
        raise ValueError(f"No pending proposal {proposal_id} for this student")
    return rows[0]


def _release_claim(supabase: Client, user_id: str, proposal_id: str) -> None:
    supabase.table("nova_unconfirmed_proposals").update({"status": "pending", "resolved_at": None, "resulting_row_id": None}).eq(
        "id", proposal_id
    ).eq("user_id", user_id).eq("status", "confirmed").execute()


def _find_active_row(
    supabase: Client, table: str, user_id: str, user_subject_id: str | None, career_unit_id: str | None
) -> str | None:
    """Same-unit match for the supersession rule: same table, same
    (user_subject_id, career_unit_id) pair, including both-null for a
    user-level fact. Only the most recent currently-active row matters."""
    query = (
        supabase.table(table)
        .select("id")
        .eq("user_id", user_id)
        .is_("superseded_at", "null")
        .not_.is_("confirmed_at", "null")
    )
    query = query.eq("user_subject_id", user_subject_id) if user_subject_id else query.is_("user_subject_id", "null")
    query = query.eq("career_unit_id", career_unit_id) if career_unit_id else query.is_("career_unit_id", "null")
    rows = cast(
        list[dict[str, Any]],
        query.order("created_at", desc=True).limit(1).execute().data,
    )
    return rows[0]["id"] if rows else None


def _confirm_flag_or_history(
    supabase: Client, user_id: str, proposal: dict[str, Any], new_id: str
) -> str:
    table = _TABLE_FOR_KIND[proposal["proposal_type"]]
    user_subject_id = proposal.get("user_subject_id")
    career_unit_id = proposal.get("career_unit_id")

    superseded_id = _find_active_row(supabase, table, user_id, user_subject_id, career_unit_id)

    now = datetime.now(timezone.utc).isoformat()
    insert_payload: dict[str, Any] = {
        "id": new_id,
        "user_id": user_id,
        "user_subject_id": user_subject_id,
        "career_unit_id": career_unit_id,
        **proposal["payload"],
        "confirmed_at": now,
        "supersedes_id": superseded_id,
    }
    if table != "situation_flags":
        insert_payload["source"] = "conversation"

    new_row = cast(
        dict[str, Any],
        (
            supabase.table(table)
            .insert(insert_payload)
            .execute()
            .data[0]
        ),
    )

    if superseded_id:
        supabase.table(table).update({"superseded_at": now}).eq("id", superseded_id).execute()

    return new_row["id"]


def _career_unit_rank(row: dict[str, Any]) -> tuple[int, int]:
    """Which same-name unit a confirmation goes to: the weekly goal (weekly_minutes set; at most
    one per name) first, then an unpaused unit. Ties keep the newest first."""
    return (0 if row.get("weekly_minutes") is not None else 1, 0 if row.get("paused_at") is None else 1)


def pause_same_name_units(supabase: Client, user_id: str, goal_id: str, name: str, now: str) -> list[str]:
    """Before a weekly goal is resumed: pause the student's other active units with the same name
    (trimmed, ignoring case) and no weekly_minutes, such as one onboarding added while the goal
    was paused. Otherwise resuming could break career_units_user_active_name_uidx (one unpaused
    unit per exact name). Rows are never deleted or merged. Safe to run again: a retry after a
    failed resume finds nothing left to pause. Returns the ids it paused."""
    needle = name.strip().lower()
    active = cast(
        list[dict[str, Any]],
        (
            supabase.table("career_units")
            .select("id, name")
            .eq("user_id", user_id)
            .is_("paused_at", "null")
            .is_("weekly_minutes", "null")
            .execute()
            .data
        ),
    )
    ids = [r["id"] for r in active if r["id"] != goal_id and (r.get("name") or "").strip().lower() == needle]
    if ids:
        (
            supabase.table("career_units")
            .update({"paused_at": now, "updated_at": now})
            .eq("user_id", user_id)
            .in_("id", ids)
            .is_("paused_at", "null")
            .is_("weekly_minutes", "null")
            .execute()
        )
    return ids


def _find_existing_career_unit(supabase: Client, user_id: str, name: str) -> dict[str, Any] | None:
    needle = name.strip().lower()

    # Exact case-insensitive match done in Python, not via .ilike(): ILIKE
    # treats % and _ in `name` as SQL wildcards, which would cross-match
    # unrelated rows (e.g. "100% Placement Prep" wildcard-matching "100X
    # Placement Prep"). Mirrors _resolve_career_unit_id's comparison.
    all_rows = cast(
        list[dict[str, Any]],
        (
            supabase.table("career_units")
            .select("id, name, weekly_minutes, paused_at, confirmed_at, created_at")
            .eq("user_id", user_id)
            .order("created_at", desc=True)
            .execute()
            .data
        ),
    )
    existing = [row for row in all_rows if (row.get("name") or "").strip().lower() == needle]
    existing.sort(key=_career_unit_rank)  # stable: newest first within a rank
    return existing[0] if existing else None


def _confirm_career_unit(
    supabase: Client,
    user_id: str,
    proposal: dict[str, Any],
    new_id: str,
    existing: dict[str, Any] | None,
) -> str:
    """Career units use pause/resume, not supersession (README's stated
    design) - a repeated interest un-pauses the existing row (``existing``,
    whose id was already recorded as resulting_row_id) instead of creating a
    duplicate. Resuming a paused weekly goal first pauses the other active units of the same name
    (see pause_same_name_units). weekly_minutes is never touched."""
    name = proposal["payload"]["name"]
    description = proposal["payload"].get("description")
    now = datetime.now(timezone.utc).isoformat()

    if existing:
        row = existing
        update: dict[str, Any] = {"updated_at": now}
        if row["paused_at"] is not None:
            if row.get("weekly_minutes") is not None:
                pause_same_name_units(supabase, user_id, row["id"], row.get("name") or name, now)
            update["paused_at"] = None
        if row["confirmed_at"] is None:
            update["confirmed_at"] = now
        if description:
            update["description"] = description
        supabase.table("career_units").update(update).eq("id", row["id"]).execute()
        return row["id"]

    new_row = cast(
        dict[str, Any],
        (
            supabase.table("career_units")
            .insert(
                {
                    "id": new_id,
                    "user_id": user_id,
                    "name": name,
                    "description": description,
                    "confirmed_at": now,
                    "source": "conversation",
                }
            )
            .execute()
            .data[0]
        ),
    )
    return new_row["id"]


def _confirm_knowledge_level(supabase: Client, user_id: str, proposal_id: str) -> ProposalResolution:
    """One transaction in the database (nova_confirm_knowledge_level): lock the pending proposal,
    upsert the level unless a newer one was saved after the proposal was made, resolve it."""
    result = supabase.rpc(
        "nova_confirm_knowledge_level", {"p_user_id": user_id, "p_proposal_id": proposal_id}
    ).execute()
    outcome = result.data
    if isinstance(outcome, list):
        outcome = outcome[0] if outcome else None
    if outcome == "confirmed":
        return ProposalResolution(id=proposal_id, kind="knowledge_level", status="confirmed")
    if outcome == "superseded":
        return ProposalResolution(id=proposal_id, kind="knowledge_level", status="rejected", superseded=True)
    raise ValueError(f"No pending proposal {proposal_id} for this student")


def _confirm_coding_language(supabase: Client, user_id: str, proposal_id: str) -> ProposalResolution:
    """One transaction in the database (nova_confirm_coding_language), as for knowledge_level."""
    result = supabase.rpc(
        "nova_confirm_coding_language", {"p_user_id": user_id, "p_proposal_id": proposal_id}
    ).execute()
    outcome = result.data
    if isinstance(outcome, list):
        outcome = outcome[0] if outcome else None
    if outcome == "confirmed":
        return ProposalResolution(id=proposal_id, kind="coding_language", status="confirmed")
    if outcome == "superseded":
        return ProposalResolution(id=proposal_id, kind="coding_language", status="rejected", superseded=True)
    raise ValueError(f"No pending proposal {proposal_id} for this student")


def confirm_proposal(supabase: Client, user_id: str, proposal_id: str) -> ProposalResolution:
    now = datetime.now(timezone.utc).isoformat()

    # Peek at the proposal (owner-scoped) to decide the destination row id up
    # front: the status CHECK demands resulting_row_id on a confirmed row, so
    # it must be set by the claiming UPDATE itself.
    peek = cast(
        list[dict[str, Any]],
        (
            supabase.table("nova_unconfirmed_proposals")
            .select("*")
            .eq("id", proposal_id)
            .eq("user_id", user_id)
            .eq("status", "pending")
            .execute()
            .data
        ),
    )
    if not peek:
        raise ValueError(f"No pending proposal {proposal_id} for this student")

    if peek[0]["proposal_type"] == "knowledge_level":
        return _confirm_knowledge_level(supabase, user_id, proposal_id)
    if peek[0]["proposal_type"] == "coding_language":
        return _confirm_coding_language(supabase, user_id, proposal_id)

    existing_unit: dict[str, Any] | None = None
    new_id = str(uuid.uuid4())
    if peek[0]["proposal_type"] == "career_unit":
        existing_unit = _find_existing_career_unit(supabase, user_id, peek[0]["payload"]["name"])
        if existing_unit:
            new_id = existing_unit["id"]

    # Claim: only the caller whose UPDATE matched may apply the write.
    proposal = _claim_pending_proposal(supabase, user_id, proposal_id, "confirmed", now, resulting_row_id=new_id)

    try:
        if proposal["proposal_type"] == "career_unit":
            resulting_row_id = _confirm_career_unit(supabase, user_id, proposal, new_id, existing_unit)
        else:
            resulting_row_id = _confirm_flag_or_history(supabase, user_id, proposal, new_id)
    except Exception:
        try:
            _release_claim(supabase, user_id, proposal_id)
        except Exception:
            logger.exception("Failed to release claim on proposal %s", proposal_id)
        raise

    return ProposalResolution(
        id=proposal_id,
        kind=proposal["proposal_type"],
        status="confirmed",
        resulting_row_id=resulting_row_id,
    )


def reject_proposal(supabase: Client, user_id: str, proposal_id: str) -> ProposalResolution:
    now = datetime.now(timezone.utc).isoformat()
    proposal = _claim_pending_proposal(supabase, user_id, proposal_id, "rejected", now)  # ValueError -> 404
    return ProposalResolution(id=proposal_id, kind=proposal["proposal_type"], status="rejected")


def _pending_ids_for_turn(supabase: Client, user_id: str, turn_id: str) -> list[str]:
    rows = cast(
        list[dict[str, Any]],
        (
            supabase.table("nova_unconfirmed_proposals")
            .select("id")
            .eq("user_id", user_id)
            .eq("turn_id", turn_id)
            .eq("status", "pending")
            .execute()
            .data
        ),
    )
    return [r["id"] for r in rows]


def _pending_ids_or_404(supabase: Client, user_id: str, turn_id: str) -> list[str]:
    ids = _pending_ids_for_turn(supabase, user_id, turn_id)
    if not ids:
        raise ValueError(f"No pending proposals for turn {turn_id}")
    return ids


def confirm_turn(supabase: Client, user_id: str, turn_id: str) -> list[ProposalResolution]:
    return [confirm_proposal(supabase, user_id, pid) for pid in _pending_ids_or_404(supabase, user_id, turn_id)]


def reject_turn(supabase: Client, user_id: str, turn_id: str) -> list[ProposalResolution]:
    return [reject_proposal(supabase, user_id, pid) for pid in _pending_ids_or_404(supabase, user_id, turn_id)]


PROPOSAL_KIND_TO_DIRTY_TABLE: dict[str, str] = {
    "standing_flag": "standing_flags",
    "situation_flag": "situation_flags",
    "nova_history": "nova_history",
    "career_unit": "career_units",
    "knowledge_level": "student_knowledge",
    "coding_language": "student_coding_language",
}
