"""GET /forecast/{user_id}: personal placement forecast (read-only, no LLM).

Logic in placement_forecast (pure) and placement_forecast_service (reads)."""

import logging
from typing import Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field

from nova.api.deps import get_supabase, rate_limit
from nova.services.knowledge_tracks import track_for
from nova.services.local_date import student_today
from nova.services.placement_forecast import ForecastValidationError
from nova.services.placement_forecast_service import forecast_body, load_forecast_data
from nova.services.study_planner_service import PlanRequestError
from shared.http import server_error

logger = logging.getLogger(__name__)
router = APIRouter(tags=["forecast"])

Outlook = Literal["done", "safe", "likely", "at_risk", "behind", "unknown"]


class ForecastGate(BaseModel):
    kind: Literal["internship", "placement"]
    date: str
    semester: str = Field(..., description="The semester the gate is tied to: 3-1 (internships) or 4-1 (placements).")
    semester_starts_on: str
    source: Literal["semester_record", "projected"]
    basis: Literal["usual"] = Field(..., description="Always 'usual': the usual timing, never a confirmed date.")
    passed: bool


class ForecastArea(BaseModel):
    area: str
    pace: float = Field(..., description="Minutes taken per estimated minute; above 1 is slower than estimated.")
    pace_source: Literal["own", "overall"]
    evidence_hours: float
    must_have_hours_left: float
    topics_left: int
    problem_results: dict[str, int]


class ConfirmProblem(BaseModel):
    title: str
    url: str
    minutes: int


class NextTopic(BaseModel):
    id: str
    name: str
    track: str
    track_name: str
    track_state: Literal["active", "paused", "not_started"] = Field(
        ..., description="The topic's track: started and active, paused, or not started yet."
    )
    est_minutes: int
    source: Literal["active_track", "first_track", "next_track"] = Field(
        ...,
        description=(
            "Why it was chosen: from an active track; from DSA because no track is active; or from the "
            "next core track with work left (dsa, os, then the rest; not active) because the tracks "
            "above are finished."
        ),
    )
    confirm_problem: ConfirmProblem | None = Field(
        None,
        description=(
            "Only for a topic the level check made likely known: the one problem that confirms it. "
            "Solved alone, the topic is known. Left out for every other topic."
        ),
        exclude_if=lambda v: v is None,  # every other answer stays exactly as it was
    )


class ForecastCgpa(BaseModel):
    status: Literal["meets", "below", "not_known"] = Field(..., description="not_known is never a pass.")
    current: float | None
    cutoff: float = Field(..., description="Most companies ask for this CGPA or more.")
    basis: Literal["student_reported"] = Field(..., description="Where the cut-off comes from.")
    checked_on: str
    limits_verdict: bool = Field(..., description="The outlook or the provisional verdict was lowered because of it.")


class ForecastProvisional(BaseModel):
    outlook: Literal["likely", "at_risk", "behind"]
    basis: Literal["planned_hours"] = Field(..., description="Always the hours planned, never hours studied.")
    hours_per_week_needed: float
    hours_per_week_needed_cautious: float
    hours_per_week_planned: float = Field(..., description="Every stated study hour, as if all went to placement topics.")
    because: list[Literal["no_placement_time", "cgpa_below"]] = Field(..., description="What lowered it, if anything.")


class ForecastResponse(BaseModel):
    today: str
    areas_judged: list[str] = Field(
        ..., description="Areas judged: the requested ones, else the core areas and every other area with topics."
    )
    missing_core_areas: list[str] = Field(
        ...,
        description=(
            "Judged areas with no must-have topic (with no areas requested: core areas dsa, os, dbms, cn, oop, "
            "aptitude). Any here caps the outlook at 'likely'."
        ),
    )
    areas_counted: list[str] = Field(..., description="Judged areas with a must-have topic: what the verdict covers.")
    topics_left: int
    must_have_hours_left: float
    must_have_hours_left_range: list[float]
    hours_per_week: dict[str, float | None] = Field(
        ...,
        description=(
            "placement (time on placement topics), other_study and stated, by calendar week over recorded weeks; "
            "null = nothing recorded. A week with no record is unknown, never zero."
        ),
    )
    finish: dict[str, str | None] = Field(
        ..., description="early, likely and late, from placement hours really studied; null = unknown."
    )
    finish_weeks: dict[str, float | None]
    if_stated_hours: dict[str, Any] | None = Field(
        ..., description="What all stated hours on placement topics would give; null without placement study."
    )
    gate: ForecastGate | None
    weeks_to_gate: float | None
    hours_per_week_needed: float | None
    hours_per_week_needed_cautious: float | None
    outlook: Outlook
    cgpa: ForecastCgpa | None = Field(
        ...,
        description=(
            "The internship gate's CGPA check; null for placements (no cut-off known). Below the cut-off the "
            "outlook is never safe or likely; not known, never safe."
        ),
    )
    provisional: ForecastProvisional | None = Field(
        ...,
        description=(
            "A first verdict from planned hours while no placement time is recorded: needs stated hours, a gate "
            "ahead and a level-check result (year 1 needs none). outlook stays unknown and finish stays empty."
        ),
    )
    overall_pace: float
    slowest_areas: list[str]
    areas: list[ForecastArea]
    evidence: dict[str, Any]
    problem_results: dict[str, int]
    notes: list[dict[str, Any]]
    placement_seconds_today: int = Field(
        ...,
        description=(
            "Focused seconds today (the student's local date) on placement topics, counted as hours_per_week "
            "counts placement time. Today's own week is outside the forecast's window, so this is the only "
            "place it shows."
        ),
    )
    next_topic: NextTopic | None = Field(
        ...,
        description=(
            "The first unfinished must-have base topic whose prerequisites are met (done, skipped, or in a "
            "track not started or paused), from the student's active tracks (DSA when none is active); "
            "when those are finished, from the next core track with work left. Not narrowed by areas. "
            "Null only when no core track has work left either."
        ),
    )
    missing: list[str] = Field(
        ...,
        description=(
            "Facts the plan depends on that the student has not given: open semester, year of study, study hours, "
            "coding language, level check result, CGPA, goal. Empty when nothing is missing."
        ),
    )


@router.get(
    "/forecast/{user_id}",
    response_model=ForecastResponse,
    summary="When the student will finish the must-have placement topics, against their next gate",
    description=(
        "Read-only. Must-have (non-optional) track topics left; hours a week on placement topics, on other "
        "study and stated, by calendar week (a week with no record is unknown); a finish range (early, likely, "
        "late) from placement hours really studied, with what all stated hours would give shown separately; "
        "the usual internship or placement gate worked out from the student's semester records; hours a week "
        "needed; slowest areas; the areas judged and any core area with no topics yet; how much evidence "
        "it rests on; and the one topic to study next. No finish date or outlook without placement study "
        "recorded, only a provisional verdict from planned hours. For internships, the student's CGPA against "
        "the cut-off most companies ask for."
    ),
)
def get_forecast(
    user_id: str,
    kind: Literal["internship", "placement"] | None = Query(
        default=None, description="Gate to compare with; default the next one ahead."
    ),
    areas: str | None = Query(default=None, description="Comma-separated tracks (ids or names); default every track."),
    _limited: str = Depends(rate_limit("nova")),
    supabase: Any = Depends(get_supabase),
):
    chosen: list[str] | None = None
    if areas is not None:
        chosen = []
        for name in (a.strip() for a in areas.split(",")):
            if not name:
                continue
            track = track_for(name)
            if track is None:
                raise HTTPException(status_code=422, detail=f"Unknown track: {name[:40]}")
            chosen.append(track)
        if not chosen:
            raise HTTPException(status_code=422, detail="areas is empty.")
    today = student_today()
    try:
        raw = load_forecast_data(supabase, user_id, today)
        body = forecast_body(raw, user_id, today, areas=chosen, gate_kind=kind)
    except (PlanRequestError, ForecastValidationError) as e:
        raise HTTPException(status_code=422, detail=str(e)) from None
    except Exception:
        raise server_error(logger, "Forecast failed.") from None
    return body
