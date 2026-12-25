"""GET /level-check/{user_id}: the student's level check and coding language (read-only, no LLM).

Rules in level_check (pure), reads in level_check_service. The app saves the language and each
result straight to Supabase (row-level security: own rows only) and reads the outcome here, so the
rules live in one place."""

import logging
from typing import Any

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from nova.api.deps import get_supabase, rate_limit
from nova.services.level_check_service import load_state, summary, topic_details
from nova.services.study_planner_service import _uuid
from shared.http import server_error

logger = logging.getLogger(__name__)
router = APIRouter(tags=["level-check"])


class LevelCheckResponse(BaseModel):
    language: str | None = Field(..., description="cpp | java | python | other; null = never asked.")
    parts: dict[str, str] = Field(
        default_factory=dict, description="Each part (programming, dsa_basics, dsa_patterns, dsa_hard): untried | in_progress | passed | failed."
    )
    next_part: str | None = Field(default=None, description="The part to offer next; null when none (not started, or ended).")
    ended: bool = False
    end_reason: str | None = None
    known: list[dict[str, Any]] = Field(default_factory=list, description="Topics that count as known: id, name.")
    likely_known: list[dict[str, Any]] = Field(
        default_factory=list,
        description="Topics to confirm with one problem: id, topic, problem_id, confirm_with, url, minutes.",
    )
    not_for_language: list[dict[str, Any]] = Field(default_factory=list, description="Topics not for the student's language.")
    failed: list[str] = Field(default_factory=list, description="Topic ids with a level-check problem not solved alone.")
    unconfirmable: list[str] = Field(
        default_factory=list, description="Likely known topic ids with no problem usable in the language: learnt normally."
    )
    topics: list[dict[str, Any]] = Field(
        default_factory=list,
        description=(
            "Per programming and DSA topic, for this language: id, name, track, standing, minutes, problem_count, "
            "move_on_check, "
            "usable_problem_ids, confirm_problem_id. Empty for a student with no language and no result."
        ),
    )


@router.get(
    "/level-check/{user_id}",
    response_model=LevelCheckResponse,
    summary="The student's level check: part results, the next part, and what each topic counts as",
)
def get_level_check(
    user_id: str,
    _limited: str = Depends(rate_limit("nova")),
    supabase: Any = Depends(get_supabase),
):
    uid = _uuid(user_id)
    if uid is None:
        raise HTTPException(status_code=422, detail="user_id must be a uuid.")
    try:
        state, catalog = load_state(supabase, uid)
    except Exception:
        raise server_error(logger, "Level check failed.") from None
    body = summary(state, catalog, with_ids=True)
    body["topics"] = topic_details(state, catalog) if catalog is not None else []
    return body
