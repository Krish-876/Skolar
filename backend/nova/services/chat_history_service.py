"""Nova chat history in ``nova_chat_messages``: save a turn, load recent turns, list and delete.

One turn is two rows with the same ``turn_id``: position 0 is the student's question, position 1
Nova's answer, written in one INSERT so a turn is never half saved. ``model_text`` is the short
plain-text version the model sees in later turns (see :func:`build_model_text`).

Every query filters by ``user_id``: the backend uses the service-role key, so RLS does not apply.

Chat text never goes into a log: failures log only the exception type, because a database error
message can echo the row it refused.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any

from nova.schemas.api import StudyPlan
from nova.schemas.chat import ChatTurn
from nova.services.chat_service import trim_history

logger = logging.getLogger(__name__)

TABLE = "nova_chat_messages"
RESPONSE_TYPES = ("chat", "quiz", "plan", "flashcard", "practice_problem")

# model_text caps. ask_nova refuses a history turn longer than MAX_INPUT_CHARS (32000), and
# trim_history keeps only whole pairs within HISTORY_TOKEN_BUDGET (2000 tokens, about 8000
# characters), so both caps sit well below either limit.
MODEL_TEXT_MAX_CHARS = 3000  # a question, or a plain chat answer
STRUCTURED_MODEL_TEXT_MAX_CHARS = 1200  # plans, quizzes, flashcards, practice problems
_MAX_LINES = 8  # items/questions/cards listed in a structured model_text
_FIELD_CHARS = 160  # one field inside a structured model_text

LOAD_ROWS = 40  # rows read for a new session, newest first, before trimming to the token budget
HISTORY_PAGE_MAX = 50
DEFAULT_PLAN_QUESTION = "Make my study plan for today."
DEFAULT_PLAN_MESSAGE = "Here is your daily study roadmap:"


def _clip(text: Any, limit: int) -> str:
    s = " ".join(str(text or "").split())
    return s if len(s) <= limit else s[: limit - 1].rstrip() + "…"


def _clip_block(text: str, limit: int) -> str:
    """Keeps line breaks; cuts at ``limit`` characters."""
    text = text.strip()
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def _items(data: dict, key: str) -> list[dict]:
    raw = data.get(key)
    return [x for x in raw if isinstance(x, dict)] if isinstance(raw, list) else []


def _plan_lines(data: dict) -> list[str]:
    def rank(item: dict) -> int:
        p = item.get("priority")
        return p if isinstance(p, int) else 10**6

    items = sorted(_items(data, "items"), key=rank)
    lines = []
    for n, item in enumerate(items[:_MAX_LINES], start=1):
        prio = item.get("priority") if isinstance(item.get("priority"), int) else n
        subject = _clip(item.get("subject"), 60) or "General"
        task = _clip(item.get("task"), _FIELD_CHARS)
        lines.append(f"Priority {prio}: {subject} - {task}" if task else f"Priority {prio}: {subject}")
    if len(items) > _MAX_LINES:
        lines.append(f"(+{len(items) - _MAX_LINES} more)")
    return lines


def _quiz_lines(data: dict) -> list[str]:
    lines = []
    questions = _items(data, "questions")
    for n, q in enumerate(questions[:_MAX_LINES], start=1):
        raw_options = q.get("options")
        options: list[Any] = raw_options if isinstance(raw_options, list) else []
        idx = q.get("correct_index")
        answer = options[idx] if isinstance(idx, int) and 0 <= idx < len(options) else None
        line = f"Q{n}: {_clip(q.get('question'), _FIELD_CHARS)}"
        if answer is not None:
            line += f" (answer: {_clip(answer, 80)})"
        lines.append(line)
    if len(questions) > _MAX_LINES:
        lines.append(f"(+{len(questions) - _MAX_LINES} more questions)")
    return lines


def _flashcard_lines(data: dict) -> list[str]:
    cards = _items(data, "cards")
    lines = [f"- {_clip(c.get('front'), 80)}: {_clip(c.get('back'), 100)}" for c in cards[:_MAX_LINES]]
    if len(cards) > _MAX_LINES:
        lines.append(f"(+{len(cards) - _MAX_LINES} more cards)")
    return lines


def _problem_lines(data: dict) -> list[str]:
    meta = ", ".join(x for x in (_clip(data.get("topic"), 60), _clip(data.get("difficulty"), 20)) if x)
    lines = [f"Problem: {_clip(data.get('problem_statement'), 400)}"]
    if meta:
        lines.insert(0, f"({meta})")
    return lines


_TITLES = {"plan": "Study plan", "quiz": "Quiz", "flashcard": "Flashcards", "practice_problem": "Practice problem"}


def build_model_text(response_type: str, message: str, data: Any) -> str:
    """What the model sees of an answer in later turns: plain text, capped.

    A chat answer is its message. A plan, quiz, flashcard deck or practice problem becomes a short
    summary, e.g. ``Priority 1: DBMS - revise normalization``, so "How should I tackle Priority 1?"
    has the context it needs without sending the whole payload again."""
    if response_type not in _TITLES or not isinstance(data, dict):
        return _clip_block(str(message or ""), MODEL_TEXT_MAX_CHARS)

    title = _clip(data.get("title") or data.get("summary"), 120)
    head = f"{_TITLES[response_type]}: {title}" if title else _TITLES[response_type]
    lines = [head]
    intro = _clip(message, 300)
    if intro and intro != title:
        lines.insert(0, intro)
    lines += {
        "plan": _plan_lines,
        "quiz": _quiz_lines,
        "flashcard": _flashcard_lines,
        "practice_problem": _problem_lines,
    }[response_type](data)
    return _clip_block("\n".join(lines), STRUCTURED_MODEL_TEXT_MAX_CHARS)


def question_model_text(question: str, opening: str | None = None) -> str:
    """What the model sees of a question in later turns. ``opening`` is Nova's first message when this
    question answers it: it has no row of its own, and an answer makes no sense without it."""
    text = _clip_block(str(question or ""), MODEL_TEXT_MAX_CHARS)
    return f'(Answering your opening message: "{_clip(opening, 700)}")\n{text}' if opening else text


def _rows(result: Any) -> list[dict[str, Any]]:
    data = getattr(result, "data", None)
    return [r for r in data if isinstance(r, dict)] if isinstance(data, list) else []


def save_turn(
    supabase: Any,
    user_id: str,
    turn_id: str,
    question: str,
    answer_message: str,
    response_type: str = "chat",
    data: dict[str, Any] | None = None,
    answer_model_text: str | None = None,
    opening: str | None = None,
) -> bool:
    """Saves the question and the answer together (one INSERT). On failure logs a warning without
    any chat text and returns False; the caller still returns the reply."""
    if response_type not in RESPONSE_TYPES:
        response_type = "chat"
    if answer_model_text is None:
        answer_model_text = build_model_text(response_type, answer_message, data)
    rows = [
        {
            "user_id": user_id,
            "turn_id": turn_id,
            "position": 0,
            "role": "user",
            "content": question,
            "response_type": "chat",
            "data": None,
            "model_text": question_model_text(question, opening),
        },
        {
            "user_id": user_id,
            "turn_id": turn_id,
            "position": 1,
            "role": "assistant",
            "content": answer_message or "",
            "response_type": response_type,
            "data": data if isinstance(data, dict) else None,
            "model_text": answer_model_text,
        },
    ]
    try:
        supabase.table(TABLE).insert(rows).execute()
        return True
    except Exception as e:
        logger.warning("Saving a Nova chat turn failed (%s); the reply was still returned.", type(e).__name__)
        return False


def load_recent_turns(supabase: Any, user_id: str) -> list[ChatTurn]:
    """The newest whole question-and-answer pairs that fit the history token budget, oldest first,
    as the model sees them (model_text). Any failure: an empty history and a warning."""
    try:
        result = (
            supabase.table(TABLE)
            .select("turn_id, position, role, model_text, created_at")
            .eq("user_id", user_id)
            .order("created_at", desc=True)
            .order("position", desc=True)
            .limit(LOAD_ROWS)
            .execute()
        )
        rows = list(reversed(_rows(result)))
        turns: list[ChatTurn] = []
        for i in range(len(rows) - 1):
            q, a = rows[i], rows[i + 1]
            if (
                q.get("turn_id") == a.get("turn_id")
                and q.get("position") == 0
                and a.get("position") == 1
                and q.get("role") == "user"
                and a.get("role") == "assistant"
            ):
                turns.append(ChatTurn(role="user", content=_clip_block(str(q.get("model_text") or ""), MODEL_TEXT_MAX_CHARS)))
                turns.append(
                    ChatTurn(role="assistant", content=_clip_block(str(a.get("model_text") or ""), MODEL_TEXT_MAX_CHARS))
                )
        return trim_history(turns)
    except Exception as e:
        logger.warning("Loading Nova chat history failed (%s); starting with an empty history.", type(e).__name__)
        return []


def _valid_plan(plan_output: Any) -> dict[str, Any] | None:
    """A reasoning-pass plan: exactly StudyPlan's keys and at least one item. The weekly planner's
    rows share entry_type 'full_pass' but have another shape (status/tasks/options), so the key
    check rejects them even before validation."""
    if not isinstance(plan_output, dict) or not plan_output or set(plan_output) - {"items", "summary"}:
        return None
    try:
        plan = StudyPlan.model_validate(plan_output)
    except Exception:
        return None
    return plan.model_dump() if plan.items else None


def load_last_good_plan(supabase: Any, user_id: str) -> dict[str, Any] | None:
    """The newest nova_why_log row that holds a valid reasoning plan with items, or None."""
    try:
        result = (
            supabase.table("nova_why_log")
            .select("plan_output, facts_snapshot, created_at")
            .eq("user_id", user_id)
            .in_("entry_type", ["full_pass", "minor_trigger"])
            .not_.is_("plan_output", "null")
            .order("created_at", desc=True)
            .limit(20)
            .execute()
        )
        for row in _rows(result):
            snap = row.get("facts_snapshot")
            if isinstance(snap, dict) and snap.get("source") == "study_planner":
                continue
            plan = _valid_plan(row.get("plan_output"))
            if plan is not None:
                return plan
        return None
    except Exception as e:
        logger.warning("Restoring the last good plan failed (%s); starting without one.", type(e).__name__)
        return None


@dataclass
class HistoryPage:
    messages: list[dict[str, Any]] = field(default_factory=list)
    has_more: bool = False
    next_before: str | None = None


def _proposal_states(supabase: Any, user_id: str, turn_ids: list[str]) -> dict[str, list[dict[str, Any]]]:
    """turn_id -> its proposals with their real status. A failed read leaves them out (a warning);
    the history is still returned."""
    if not turn_ids:
        return {}
    try:
        result = (
            supabase.table("nova_unconfirmed_proposals")
            .select("id, turn_id, proposal_type, proposed_summary, status, created_at")
            .eq("user_id", user_id)
            .in_("turn_id", turn_ids)
            .order("created_at", desc=False)
            .execute()
        )
    except Exception as e:
        logger.warning("Loading proposal states for chat history failed (%s).", type(e).__name__)
        return {}
    out: dict[str, list[dict[str, Any]]] = {}
    for r in _rows(result):
        if r.get("status") not in ("pending", "confirmed", "rejected"):
            continue
        out.setdefault(str(r.get("turn_id")), []).append(
            {
                "id": str(r.get("id")),
                "turn_id": str(r.get("turn_id")),
                "kind": r.get("proposal_type"),
                "summary": r.get("proposed_summary") or "",
                "status": r.get("status"),
            }
        )
    return out


def list_history(supabase: Any, user_id: str, limit: int = HISTORY_PAGE_MAX, before: datetime | None = None) -> HistoryPage:
    """The newest ``limit`` messages (older than ``before`` when given), oldest first, whole turns
    only. ``next_before`` is passed back as ``before`` for the next, older page. Raises on a failed
    read (the route answers with an error; the app then starts with an empty chat)."""
    limit = max(2, min(HISTORY_PAGE_MAX, int(limit)))  # 2: one whole turn always fits
    query = supabase.table(TABLE).select(
        "id, turn_id, position, role, content, response_type, data, created_at"
    ).eq("user_id", user_id)
    if before is not None:
        query = query.lt("created_at", before.isoformat())
    rows = _rows(query.order("created_at", desc=True).order("position", desc=True).limit(limit + 1).execute())

    has_more = len(rows) > limit
    page = rows[:limit]
    # Never split a turn across pages: drop a turn whose question did not fit, it starts the next page.
    if has_more and page and page[-1].get("position") != 0:
        cut = page[-1].get("turn_id")
        page = [r for r in page if r.get("turn_id") != cut]
    page.reverse()

    proposals = _proposal_states(
        supabase, user_id, sorted({str(r.get("turn_id")) for r in page if r.get("role") == "assistant"})
    )
    messages = []
    for r in page:
        turn_id = str(r.get("turn_id"))
        msg: dict[str, Any] = {
            "id": str(r.get("id")),
            "turn_id": turn_id,
            "role": r.get("role"),
            "content": r.get("content") or "",
            "type": r.get("response_type") if r.get("response_type") in RESPONSE_TYPES else "chat",
            "data": r.get("data") if isinstance(r.get("data"), dict) else None,
            "created_at": r.get("created_at"),
            "proposals": proposals.get(turn_id, []) if r.get("role") == "assistant" else [],
        }
        messages.append(msg)
    next_before = _cursor(page[0].get("created_at")) if (has_more and page) else None
    return HistoryPage(messages=messages, has_more=has_more and bool(page), next_before=next_before)


def _cursor(created_at: Any) -> str | None:
    """created_at as a UTC timestamp ending in Z: safe in a query string (no '+')."""
    if not isinstance(created_at, str):
        return None
    try:
        parsed = datetime.fromisoformat(created_at.replace("Z", "+00:00"))
    except ValueError:
        return created_at
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def delete_history(supabase: Any, user_id: str) -> None:
    """Deletes every saved message of this student. Raises on failure."""
    supabase.table(TABLE).delete().eq("user_id", user_id).execute()
