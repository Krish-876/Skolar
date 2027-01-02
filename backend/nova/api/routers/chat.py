import logging
import uuid
from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from nova.api.deps import get_session, get_supabase, get_supabase_and_groq, rate_limit
from nova.api.sessions import clear_history, history_epoch, save_turn_if_current
from nova.schemas.api import ChatHistoryResponse, ChatRequest, ChatResponse
from nova.services import chat_history_service, chat_traffic, suggestions_cache
from nova.services.chat_service import (
    FALLBACK_SUGGESTIONS,
    GROQ_MODEL,
    NOVA_LIMIT_MESSAGE,
    ask_nova,
    generate_starter,
    is_rate_limit_error,
)
from nova.services.proposals_service import create_proposals
from shared import request_timing
from shared.http import server_error

router = APIRouter(tags=["chat"])
logger = logging.getLogger(__name__)

# What a screen Nova points to can change. Marked for refetching once Nova has pointed there, so the
# next message sees what the student just filled in instead of a snapshot up to a minute old.
OPEN_ROUTE_TABLES: dict[str, tuple[str, ...]] = {
    "/study-hours": ("nova_config",),
    "/placement/level-check": ("student_coding_language", "student_problem_results"),
    "/profile": ("student_semesters", "student_cgpa"),
}


class SuggestionsResponse(BaseModel):
    suggestions: list[str] = Field(default_factory=list, description="4 personalized initial prompt starters.")
    opening: str | None = Field(
        default=None,
        description="Nova's first message for an empty chat; null when there is none (the app then greets itself).",
    )


class DeleteHistoryResponse(BaseModel):
    deleted: bool = True


@router.get("/chat/{user_id}/suggestions", response_model=SuggestionsResponse)
def get_suggestions(
    user_id: str,
    clients: tuple = Depends(get_supabase_and_groq),
):
    """Nova's opening message and personal starter prompts (one model call), cached per student for 6 hours (see suggestions_cache). The
    fallback list is returned when the model gives none, and is never cached. No model call is
    made while a chat request of the same student is running (see chat_traffic)."""
    request_timing.set_route("chat_suggestions")
    _supabase, groq, groq_backup = clients
    with request_timing.step("session"):
        session = get_session(user_id, clients)
    session.opening = None  # set below only when this answer carries one

    try:
        with request_timing.step("facts"):
            snapshot, _patch = session.facts_state.get()
        snapshot_dict = snapshot.model_dump(mode="json")
        cached = suggestions_cache.get(user_id, snapshot_dict)
        if cached is not None:
            request_timing.event("cache_hit")
            session.opening = cached.opening
            return SuggestionsResponse(suggestions=cached.suggestions, opening=cached.opening)
        if chat_traffic.is_chat_running(user_id):
            request_timing.event("skipped_chat_running")
            return SuggestionsResponse(suggestions=list(FALLBACK_SUGGESTIONS))
        with chat_traffic.suggestions_running(user_id):
            starter = generate_starter(groq, snapshot_dict, groq_backup, GROQ_MODEL)
        if starter:
            suggestions_cache.put(user_id, snapshot_dict, starter)
            session.opening = starter.opening
            return SuggestionsResponse(suggestions=starter.suggestions, opening=starter.opening)
    except Exception:
        logger.exception("Suggestions generation failed.")
    return SuggestionsResponse(suggestions=list(FALLBACK_SUGGESTIONS))


@router.get("/chat/{user_id}/history", response_model=ChatHistoryResponse)
def get_history(
    user_id: str,
    limit: int = Query(default=chat_history_service.HISTORY_PAGE_MAX, ge=2, le=chat_history_service.HISTORY_PAGE_MAX),
    before: datetime | None = Query(
        default=None, description="next_before from the previous page, to load older messages."
    ),
    supabase=Depends(get_supabase),
):
    """The student's saved chat, newest `limit` messages, oldest first."""
    try:
        page = chat_history_service.list_history(supabase, user_id, limit=limit, before=before)
    except Exception as e:
        logger.warning("Loading Nova chat history failed (%s).", type(e).__name__)
        raise server_error(logger, "Could not load chat history.") from None
    return ChatHistoryResponse(messages=page.messages, has_more=page.has_more, next_before=page.next_before)


@router.delete("/chat/{user_id}/history", response_model=DeleteHistoryResponse)
def delete_history(
    user_id: str,
    supabase=Depends(get_supabase),
):
    """Deletes the saved chat and the in-memory history. A reply still being generated is not saved."""
    try:
        clear_history(user_id, lambda: chat_history_service.delete_history(supabase, user_id))
    except Exception as e:
        logger.warning("Deleting Nova chat history failed (%s).", type(e).__name__)
        raise server_error(logger, "Could not clear chat history.") from None
    return DeleteHistoryResponse()


@router.post("/chat/{user_id}", response_model=ChatResponse)
def chat(
    user_id: str,
    req: ChatRequest,
    _limited: str = Depends(rate_limit("nova")),
    clients: tuple = Depends(get_supabase_and_groq),
):
    request_timing.set_route("chat")
    with chat_traffic.chat_running(user_id):
        return _chat(user_id, req, clients)


def _chat(user_id: str, req: ChatRequest, clients: tuple) -> ChatResponse:
    supabase, groq, groq_backup = clients
    with request_timing.step("session"):
        session = get_session(user_id, clients)
    epoch = history_epoch(user_id)
    # One id for the saved turn and, when there are any, its proposals, so the history can show
    # each proposal's real state later.
    turn_id = str(uuid.uuid4())

    try:
        with request_timing.step("facts"):
            snapshot, _patch = session.facts_state.get()
        snapshot_dict = snapshot.model_dump(mode="json")
        history = session.history_snapshot()
        opening = None if history else session.opening
        parsed = ask_nova(
            groq,
            snapshot_dict,
            req.question,
            history,
            groq_backup,
            GROQ_MODEL,
            # The starter-suggestions call for this student is using the primary key right now.
            backup_first=chat_traffic.are_suggestions_running(user_id),
            opening=opening,
        )
        response = parsed.response

        if parsed.raw_proposed_facts:
            with request_timing.step("proposals_save"):
                proposals = create_proposals(
                    supabase, user_id, turn_id, parsed.raw_proposed_facts, snapshot_dict, question=req.question
                )
            if proposals:
                response.turn_id = turn_id
                response.pending_proposals = proposals
    except Exception as e:
        session.facts_state.rollback()
        if is_rate_limit_error(e):
            logger.warning("Groq rate limit reached; chat reply not generated.")
            raise HTTPException(
                status_code=429, detail=NOVA_LIMIT_MESSAGE, headers={"X-Nova-Limit": "model"}
            ) from None
        raise server_error(logger, "Chat generation failed.") from None

    session.facts_state.commit()
    for table in OPEN_ROUTE_TABLES.get(response.open or "", ()):
        session.facts_state.mark_dirty(table)
    answer_model_text = chat_history_service.build_model_text(response.type, response.message, response.data)
    with request_timing.step("history_save"):
        save_turn_if_current(
            user_id,
            epoch,
            session,
            chat_history_service.question_model_text(req.question, opening),
            answer_model_text,
            save=lambda: chat_history_service.save_turn(
                supabase,
                user_id,
                turn_id,
                req.question,
                response.message,
                response.type,
                response.data,
                answer_model_text,
                opening,
            ),
        )
    return response
