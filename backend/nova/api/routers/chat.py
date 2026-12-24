import logging
import uuid
from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from nova.api.deps import get_session, get_supabase, get_supabase_and_groq, rate_limit
from nova.api.sessions import clear_history, history_epoch, save_turn_if_current
from nova.schemas.api import ChatHistoryResponse, ChatRequest, ChatResponse
from nova.services import chat_history_service, suggestions_cache
from nova.services.chat_service import (
    FALLBACK_SUGGESTIONS,
    GROQ_MODEL,
    NOVA_LIMIT_MESSAGE,
    ask_nova,
    generate_model_suggestions,
    is_rate_limit_error,
)
from nova.services.proposals_service import create_proposals
from shared.http import server_error

router = APIRouter(tags=["chat"])
logger = logging.getLogger(__name__)


class SuggestionsResponse(BaseModel):
    suggestions: list[str] = Field(default_factory=list, description="4 personalized initial prompt starters.")


class DeleteHistoryResponse(BaseModel):
    deleted: bool = True


@router.get("/chat/{user_id}/suggestions", response_model=SuggestionsResponse)
def get_suggestions(
    user_id: str,
    clients: tuple = Depends(get_supabase_and_groq),
):
    """Personal starter prompts, cached per student for 6 hours (see suggestions_cache). The
    fallback list is returned when the model gives none, and is never cached."""
    _supabase, groq, groq_backup = clients
    session = get_session(user_id, clients)

    try:
        snapshot, _patch = session.facts_state.get()
        snapshot_dict = snapshot.model_dump(mode="json")
        cached = suggestions_cache.get(user_id, snapshot_dict)
        if cached is not None:
            return SuggestionsResponse(suggestions=cached)
        suggestions = generate_model_suggestions(groq, snapshot_dict, groq_backup, GROQ_MODEL)
        if suggestions:
            suggestions_cache.put(user_id, snapshot_dict, suggestions)
            return SuggestionsResponse(suggestions=suggestions)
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
    supabase, groq, groq_backup = clients
    session = get_session(user_id, clients)
    epoch = history_epoch(user_id)
    # One id for the saved turn and, when there are any, its proposals, so the history can show
    # each proposal's real state later.
    turn_id = str(uuid.uuid4())

    try:
        snapshot, _patch = session.facts_state.get()
        snapshot_dict = snapshot.model_dump(mode="json")
        parsed = ask_nova(
            groq,
            snapshot_dict,
            req.question,
            session.history_snapshot(),
            groq_backup,
            GROQ_MODEL,
        )
        response = parsed.response

        if parsed.raw_proposed_facts:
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
    answer_model_text = chat_history_service.build_model_text(response.type, response.message, response.data)
    save_turn_if_current(
        user_id,
        epoch,
        session,
        chat_history_service.question_model_text(req.question),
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
        ),
    )
    return response
