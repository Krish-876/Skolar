"""POST /study-plan/{user_id}/week: rule-based weekly plan (no LLM). Logic in study_planner_service."""

import logging
import uuid
from datetime import datetime
from typing import Any, Literal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from nova.api.deps import get_supabase, rate_limit
from nova.services.study_planner_service import PlanConflictError, PlanRequestError, plan_week
from shared.http import server_error

logger = logging.getLogger(__name__)
router = APIRouter(tags=["study-plan"])

PlanStatus = Literal["needs_hours", "needs_topics", "on_track", "at_risk", "infeasible"]


class WeekPlanRequest(BaseModel):
    local_now: datetime = Field(..., description="Device time with its UTC offset, e.g. 2026-12-22T21:05:00+05:30.")
    request_id: uuid.UUID = Field(..., description="Client-made id; repeating it with the same data changes nothing.")
    dry_run: bool = Field(default=False, description="Plan and report, but write nothing.")


class PlanTask(BaseModel):
    id: str
    day: str
    title: str
    subject: str | None = None
    study_topic_id: str | None = None
    minutes: int
    fixed: bool
    source: Literal["nova", "student"]
    reason: str


class MovedTask(BaseModel):
    id: str
    from_: str = Field(..., alias="from")
    to: str

    model_config = {"populate_by_name": True}


class PlanChanges(BaseModel):
    added: list[str]
    moved: list[MovedTask]
    updated: list[str]
    dropped: list[str]
    missed: list[str]
    skipped: list[str] = Field(..., description="Tasks finished while the plan was being saved.")
    unchanged: int


class WeekPlanResponse(BaseModel):
    status: PlanStatus
    today: str
    until: str
    days: dict[str, list[PlanTask]]
    changes: PlanChanges
    exams_without_topics: list[dict[str, Any]]
    behind_weeks: dict[str, int] = Field(
        default_factory=dict,
        description="Per active track: whole weeks behind. Its remaining topics are planned that much later (not saved).",
    )
    options: list[dict[str, Any]]
    warnings: list[dict[str, Any]]
    minutes_short: int
    knowledge_gaps: list[dict[str, Any]] = Field(
        default_factory=list,
        description=(
            "Per track with interview topics held back or missing foundations: track, track_name (a short "
            "name to show, null for a track outside the known list), level ('unknown' "
            "without a saved level), held_topics (each with has_kept_task: true when a pending task of it "
            "stays in the plan and is counted), missing_foundations (an inactive or unreadable one has status "
            "'unavailable', no name and no minutes) and foundation_minutes (sum of the known estimates). "
            "Empty when no interview-stage topic is involved."
        ),
    )
    level_check: dict[str, Any] | None = Field(
        default=None,
        description=(
            "Only for a student with a saved coding language or a level-check result: language, "
            "known_left_out and not_for_language_left_out (topic ids not planned), confirming (likely known "
            "topics planned as one problem: id, problem_id, problem) and stated_level_not_used (tracks whose "
            "self-stated level the level check replaces)."
        ),
    )
    saved: bool
    dry_run: bool
    why_log_id: str | None = None


@router.post(
    "/study-plan/{user_id}/week",
    response_model=WeekPlanResponse,
    response_model_by_alias=True,
    summary="Plan the next 7 days of study topics",
    description=(
        "Chooses the student's open topics, plans them around their own tasks and study hours, and "
        "saves the result through apply_study_plan when anything changed. dry_run writes nothing. "
        "Weekly goal minimums (career_units.weekly_minutes, confirmed and not paused) are reserved first, as Nova "
        "tasks without a study topic; "
        "a minimum that does not fit is warned as goal_minimum_short, and an infeasible plan that would "
        "fit without them offers pause_goal_minimums."
    ),
)
def plan_study_week(
    user_id: str,
    req: WeekPlanRequest,
    _limited: str = Depends(rate_limit("nova")),
    supabase: Any = Depends(get_supabase),
):
    try:
        return plan_week(supabase, user_id, req.local_now, str(req.request_id), req.dry_run)
    except PlanRequestError as e:
        raise HTTPException(status_code=422, detail=str(e)) from None
    except PlanConflictError as e:
        raise HTTPException(status_code=409, detail=str(e)) from None
    except Exception:
        raise server_error(logger, "Study plan failed.") from None
