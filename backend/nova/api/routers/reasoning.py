import logging
import uuid

from fastapi import APIRouter, Depends

from nova.api.deps import get_session, get_supabase_and_groq, rate_limit
from nova.api.sessions import history_epoch, save_turn_if_current
from nova.services import chat_history_service
from nova.schemas.api import ReasoningRunRequest, ReasoningRunResponse
from nova.schemas.reasoning_why_log import DeferredPassEntry
from nova.services.reasoning_service import GROQ_MODEL, run_reasoning_pass
from nova.services.clients import get_shadow_clients
from shared.http import server_error

logger = logging.getLogger(__name__)
router = APIRouter(tags=["reasoning"])


@router.post(
    "/reasoning/{user_id}/run",
    response_model=ReasoningRunResponse,
    summary="Run a reasoning pass and get today's study plan",
    description=(
        "Generates (or re-ranks) a student's study plan from their current "
        "facts snapshot. Use trigger_type='full_pass' for a full scheduled "
        "run, or 'minor_trigger_rerank' after a single event like a new "
        "test score. Falls back to yesterday's plan (stale=True) if "
        "generation fails - never returns a blank plan."
    ),
)
def run_reasoning(
    user_id: str,
    req: ReasoningRunRequest,
    _limited: str = Depends(rate_limit("nova")),
    clients: tuple = Depends(get_supabase_and_groq),
):
    supabase, groq, groq_backup = clients
    session = get_session(user_id, clients)
    epoch = history_epoch(user_id)
    shadow = get_shadow_clients()

    try:
        snapshot, _patch = session.facts_state.get()
        # mode="json": the snapshot holds datetimes, which the Supabase client cannot encode.
        snapshot_dump = (
            snapshot.model_dump(mode="json")
            if hasattr(snapshot, "model_dump")
            else (snapshot if isinstance(snapshot, dict) else {})
        )

        def _log_deferred_pass(entry: DeferredPassEntry):
            """Persists a failed/deferred reasoning pass to nova_why_log."""
            entry_type = "minor_trigger" if req.trigger_type == "minor_trigger_rerank" else "full_pass"
            facts_snapshot = snapshot_dump if entry_type == "full_pass" else (snapshot_dump or None)
            if entry_type == "full_pass" and facts_snapshot is None:
                facts_snapshot = {}
            row = {
                "user_id": entry.user_id,
                "entry_type": entry_type,
                "facts_snapshot": facts_snapshot,
                "plan_output": None,
                "reasoning_summary": f"Deferred pass: {entry.reason}",
                "user_subject_id": None,
                "topic_id": None,
                "career_unit_id": None,
                "supersedes_id": None,
            }
            try:
                supabase.table("nova_why_log").insert(row).execute()
            except Exception as e:
                logger.error("Failed to log deferred pass to nova_why_log: %s", e, exc_info=True)

        result = run_reasoning_pass(
            groq,
            snapshot,
            session.last_good_plan,
            trigger_type=req.trigger_type,
            openrouter=shadow.get("openrouter"),
            model=GROQ_MODEL,
            user_id=user_id,
            log_deferred_pass=_log_deferred_pass,
            groq_backup=groq_backup,
        )
    except Exception:
        session.facts_state.rollback()
        raise server_error(logger, "Reasoning pass failed.") from None

    session.facts_state.commit()

    if not result.stale:
        session.last_good_plan = result.plan
        plan = result.plan
        plan_dump = plan.model_dump(mode="json") if hasattr(plan, "model_dump") else plan
        summary = plan_dump.get("summary") if isinstance(plan_dump, dict) else str(plan_dump)

        # Log the successful pass to nova_why_log
        entry_type = "minor_trigger" if req.trigger_type == "minor_trigger_rerank" else "full_pass"
        facts_snapshot = snapshot_dump if entry_type == "full_pass" else (snapshot_dump or None)
        if entry_type == "full_pass" and facts_snapshot is None:
            facts_snapshot = {}
        row = {
            "user_id": user_id,
            "entry_type": entry_type,
            "facts_snapshot": facts_snapshot,
            "plan_output": plan_dump if isinstance(plan_dump, dict) else {"plan": plan_dump},
            "reasoning_summary": summary or "Study plan generated successfully.",
            "user_subject_id": None,
            "topic_id": None,
            "career_unit_id": None,
            "supersedes_id": None,
        }
        try:
            supabase.table("nova_why_log").insert(row).execute()
        except Exception as e:
            logger.error("Failed to log successful pass to nova_why_log: %s", e, exc_info=True)

        _save_plan_turn(supabase, user_id, session, epoch, req.question, plan_dump)

    return ReasoningRunResponse(
        plan=result.plan,
        stale=result.stale,
        note=result.note,
        compression_tier=getattr(result, "compression_tier", 1),
        rate_limited=getattr(result, "rate_limited", False),
    )


def _save_plan_turn(supabase, user_id: str, session, epoch: int, question: str | None, plan_dump) -> None:
    """A fresh plan joins the chat history like any reply, so "How should I tackle Priority 1?"
    has it as context. Only called for a fresh (not stale) plan with items."""
    if not isinstance(plan_dump, dict) or not plan_dump.get("items"):
        return
    asked = " ".join((question or "").split())[: chat_history_service.MODEL_TEXT_MAX_CHARS]
    asked = asked or chat_history_service.DEFAULT_PLAN_QUESTION
    message = plan_dump.get("summary") or chat_history_service.DEFAULT_PLAN_MESSAGE
    answer_model_text = chat_history_service.build_model_text("plan", message, plan_dump)
    turn_id = str(uuid.uuid4())
    save_turn_if_current(
        user_id,
        epoch,
        session,
        chat_history_service.question_model_text(asked),
        answer_model_text,
        save=lambda: chat_history_service.save_turn(
            supabase, user_id, turn_id, asked, message, "plan", plan_dump, answer_model_text
        ),
    )
