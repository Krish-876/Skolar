"""Nova's placement facts: the Home card's forecast, compact enough to send with every chat message.

:func:`load_placement_facts` reads and computes exactly what GET /forecast does (load_forecast_data and
forecast_body), then keeps only what Nova talks about. Nothing is worked out a second time here, so
Nova and the Home card cannot disagree.
"""

from __future__ import annotations

from datetime import date
from typing import Any

from nova.services.knowledge_tracks import SHORT_NAMES, TRACKS
from nova.services.placement_forecast_service import (
    RawForecastData,
    done_topic_names,
    forecast_body,
    load_forecast_data,
    track_states,
)

# The snapshot fields when the forecast is not available.
NO_PLACEMENT_FACTS: dict[str, Any] = {"placement": None, "tracks": {}, "missing": None}
_MAX_NAME = 80


def load_placement_facts(supabase: Any, user_id: str, today: date) -> dict[str, Any]:
    """{placement, tracks, missing} for FactsSnapshot. Raises what the reads or the forecast raise."""
    raw = load_forecast_data(supabase, user_id, today)
    body = forecast_body(raw, user_id, today)
    return {
        "placement": placement_block(body),
        "tracks": tracks_block(raw, body, user_id),
        "missing": body["missing"],
    }


def _name(track: str) -> str:
    return SHORT_NAMES.get(track, track[:_MAX_NAME])


_STANDING = {
    "done": "Every must-have topic is finished.",
    "safe": "On track, with room to spare at the current pace.",
    "likely": "Likely on track at the current pace.",
    "at_risk": "It could be tight at the current pace.",
    "behind": "Behind at the current pace.",
}
_FIRST_ESTIMATE = {
    "likely": "likely on track, if they keep to the hours they planned.",
    "behind": "behind. The hours they planned are not enough.",
}


def standing_line(
    outlook: str, provisional: dict[str, Any] | None, cgpa: dict[str, Any] | None
) -> str:
    """Pure: where the student stands, in the words of the Home card (outlookLine and provisionalLine in
    lib/features/placement/domain/placement_forecast.dart), so Nova never has to put a stored value into
    words itself."""
    if provisional is not None:
        because = provisional["because"]
        reasons = [
            text
            for code, text in (
                ("no_placement_time", "no recorded week has placement time"),
                ("cgpa_below", "their CGPA is low for internships"),
            )
            if code in because
        ]
        verdict = _FIRST_ESTIMATE.get(provisional["outlook"]) or (
            f"at risk, because {' and '.join(reasons)}."
            if reasons
            else "it could be tight with the hours they planned."
        )
        return f"First estimate: {verdict} Based on planned hours, not hours studied."
    if outlook == "at_risk" and cgpa is not None and cgpa["limits_verdict"]:
        return "At risk because of their CGPA, not their study pace."
    return _STANDING.get(outlook, "Not enough information to tell yet.")


def placement_block(body: dict[str, Any]) -> dict[str, Any]:
    """Pure: the parts of a forecast answer Nova talks about, with area names in plain words."""
    gate, cgpa, provisional, topic = (body[k] for k in ("gate", "cgpa", "provisional", "next_topic"))
    hours = body["hours_per_week"]
    out: dict[str, Any] = {
        "standing": standing_line(body["outlook"], provisional, cgpa),
        "outlook": body["outlook"],
        "provisional": None
        if provisional is None
        else {k: provisional[k] for k in ("outlook", "because")},
        "cgpa": None if cgpa is None else {k: cgpa[k] for k in ("status", "current", "cutoff", "limits_verdict")},
        "gate": None if gate is None else {k: gate[k] for k in ("kind", "date", "basis", "passed")},
        "hours_per_week": {
            "needed": body["hours_per_week_needed"],
            "needed_cautious": body["hours_per_week_needed_cautious"],
            "planned": hours["stated"],
            "studied": hours["placement"],
        },
        "topics_left": {_name(a["area"]): a["topics_left"] for a in body["areas"] if a["topics_left"]},
        "areas_not_counted": [_name(a) for a in body["missing_core_areas"]],
        "next": None,
    }
    if topic is not None:
        out["next"] = {
            "name": topic["name"],
            "area": _name(topic["track"]),
            "state": topic["track_state"],
            "minutes": topic["est_minutes"],
        }
        if "confirm_problem" in topic:
            out["next"]["confirm_with"] = topic["confirm_problem"]["title"]
    return out


def tracks_block(raw: RawForecastData, body: dict[str, Any], user_id: str) -> dict[str, dict[str, Any]]:
    """Pure: each placement track that has topics: started, paused or not started, the names of the
    topics done, and how many must-have topics are left (the forecast's own count)."""
    left = {a["area"]: a["topics_left"] for a in body["areas"]}
    states = track_states(raw, user_id)
    done = done_topic_names(raw, user_id)
    words = {"active": "started", "paused": "paused"}
    return {
        _name(track): {
            "state": words.get(states.get(track, ""), "not started"),
            "done": [name[:_MAX_NAME] for name in done.get(track, [])],
            "left": left[track],
        }
        for track in TRACKS
        if track in left
    }
