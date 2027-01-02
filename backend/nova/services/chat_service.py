import json
import logging
import os
from dataclasses import dataclass, field
from typing import cast

from groq import Groq, Timeout
from groq.types.chat import ChatCompletionMessageParam

from nova.prompts.nova_advisor_prompt import ADVISOR_PROMPT_ADDENDUM
from nova.prompts.nova_system_prompt import NOVA_SYSTEM_PROMPT, STANDING_RULES
from nova.schemas.api import OPEN_ROUTES, ChatResponse, OpenRoute
from nova.schemas.chat import ChatTurn
from nova.schemas.proposals import RawProposedFact
from nova.services.coding_language_words import language_needs_question
from nova.services.knowledge_tracks import names_for_prompt, track_name
from nova.services.level_check import CHECK_TRACKS
from nova.services.knowledge_words import levels_in_plain_words
from shared import request_timing
from shared.privacy import sanitize_for_external

logger = logging.getLogger(__name__)

GROQ_MODEL = "openai/gpt-oss-120b"
CEREBRAS_MODEL = "gpt-oss-120b"
CEREBRAS_CONTEXT_CAP = 8192
GROQ_TPM_CAP = 8000
MAX_INPUT_CHARS = GROQ_TPM_CAP * 4
HISTORY_TOKEN_BUDGET = 2000  # caps the chat history sent to the model and kept in memory

# Chat-path model calls: one attempt per key, no SDK retry. The Groq SDK otherwise retries a 429
# twice, sleeping for the server's retry-after (up to 60 s) each time, before the backup key is
# even tried. The read timeout leaves room for a long quiz or plan reply.
CHAT_MAX_RETRIES = 0
CHAT_TIMEOUT = Timeout(30.0, connect=5.0)


# Starter prompts that suit any student, used when the model can't make personal ones.
FALLBACK_SUGGESTIONS = [
    "What should I study today?",
    "Help me prepare for my next exam",
    "Quiz me on a topic I find hard",
    "Explain a tricky concept simply",
]

NOVA_LIMIT_MESSAGE = (
    "Nova has used up its AI requests for now. Please try again later - your chat and plans are safe."
)


def is_rate_limit_error(exc: BaseException) -> bool:
    """True for Groq's 429 (per-minute or daily limit reached)."""
    return type(exc).__name__ == "RateLimitError" or getattr(exc, "status_code", None) == 429


def _chat_client(client: Groq) -> Groq:
    """``client`` with no SDK retries and the chat timeout. Shares its connection pool. Test
    doubles that are not a Groq client are returned as they are."""
    if isinstance(client, Groq):
        return client.with_options(max_retries=CHAT_MAX_RETRIES, timeout=CHAT_TIMEOUT)
    return client


def _retry_after_seconds(exc: BaseException) -> str | None:
    """The retry-after Groq asked for on a 429, as a plain number, else None."""
    headers = getattr(getattr(exc, "response", None), "headers", None)
    if headers is None:
        return None
    try:
        return f"{float(headers.get('retry-after')):g}"
    except (TypeError, ValueError):
        return None


def _record_model_failure(name: str, exc: BaseException) -> None:
    """Timing events for a failed model call: the kind of failure only, never its text."""
    if is_rate_limit_error(exc):
        request_timing.event(f"{name}_rate_limited")
        retry_after = _retry_after_seconds(exc)
        if retry_after is not None:
            request_timing.event(f"{name}_retry_after_{retry_after}s")
    elif type(exc).__name__ == "APITimeoutError":
        request_timing.event(f"{name}_timeout")
    else:
        request_timing.event(f"{name}_error_{type(exc).__name__}")


def _complete_json(attempts: list[tuple[str, Groq]], model: str, messages: list[dict], temperature: float) -> str:
    """The reply text from the first client in ``attempts`` (name, client) that answers. A failure
    moves on to the next client at once; the last client's failure is raised."""
    for i, (name, client) in enumerate(attempts):
        try:
            with request_timing.step(f"model_{name}"):
                resp = _chat_client(client).chat.completions.create(
                    model=model,
                    messages=cast(list[ChatCompletionMessageParam], messages),
                    temperature=temperature,
                    response_format={"type": "json_object"},
                )
            return resp.choices[0].message.content or ""
        except Exception as e:
            _record_model_failure(name, e)
            if i == len(attempts) - 1:
                raise
            request_timing.event(f"fallback_{attempts[i + 1][0]}")
    raise RuntimeError("no model client to call")


def advisor_prompt_enabled() -> bool:
    """NOVA_ADVISOR_PROMPT env flag (default off). The only place it is read."""
    return os.environ.get("NOVA_ADVISOR_PROMPT", "").strip().lower() in ("1", "true", "yes", "on")

STRUCTURED_FORMAT_INSTRUCTIONS = """
You are Nova, an AI Academic Copilot.
You MUST output valid, parseable JSON matching the following schema:
{
  "type": "chat" | "quiz" | "plan" | "flashcard" | "practice_problem",
  "message": "Your main natural-language markdown response or component introduction",
  "data": null | { ...payload... },
  "open": null | "/study-hours" | "/placement/level-check" | "/profile",
  "suggestions": [
    "Next prompt 1",
    "Next prompt 2",
    "Next prompt 3"
  ]
}

Type & Data Schemas:
1. "chat": General questions, derivations, conceptual explanations. "data" is null.
2. "quiz": When user asks for a quiz, practice test, or self-check. "data" is:
   {
     "title": "Quiz Title",
     "questions": [
       {
         "question": "Question text?",
         "options": ["Option A", "Option B", "Option C", "Option D"],
         "correct_index": 0,
         "explanation": "Why this option is correct."
       }
     ]
   }
3. "plan": When user asks for a study plan, schedule, or daily roadmap, and nothing in "missing" has to be asked first. For a placement or prep plan, "message" must open with all of "standing" (the first-estimate part too). "data" is:
   {
     "summary": "Short daily summary",
     "items": [
       {
         "priority": 1,
         "subject": "Subject Name",
         "task": "Actionable task",
         "reason": "Why this is prioritized"
       }
     ]
   }
4. "flashcard": When user asks for flashcards, key formulas, or rapid revision. "data" is:
   {
     "title": "Flashcard Deck Title",
     "cards": [
       {
         "front": "Term or Formula name",
         "back": "Definition, derivation, or equation expansion",
         "key_takeaway": "Exam tip or common pitfall"
       }
     ]
   }
5. "practice_problem": When user asks for a problem, numerical question, or challenge. "data" is:
   {
     "title": "Problem Title",
     "topic": "Topic Name",
     "difficulty": "Easy" | "Medium" | "Hard" | "Advanced",
     "problem_statement": "Complete problem prompt",
     "hints": ["Hint 1", "Hint 2"],
     "solution": "Step-by-step complete solution and answer"
   }

Suggestions Phrasing Rules:
- Every string in the "suggestions" array MUST be phrased as the student's next prompt/command to Nova (e.g. "Give me more challenging questions on this", "Explain step 2 in detail", "Show a practice problem on this", "Quiz me on this chapter").
- NEVER phrase suggestions as questions from Nova to the student (e.g. do NOT write "Want more questions?" or "Would you like a quiz?").

Remembering things about the student:
If, and only if, the student states something worth remembering going forward -
a durable instruction ("always buffer DBMS practicals"), temporary context
("I'm sick this week", "falling behind in Networks"), something that's worked
for them before ("cramming the night before actually works for me"), or a new
career/industry interest they want tracked - add a top-level "proposed_facts"
array. Otherwise omit this key entirely, or make it an empty array.

Do NOT propose a fact for something the student says is a one-off for today
only ("I just don't want to do DSA today") - that is not a pattern, leave it
out entirely, do not put it in proposed_facts.

Each entry:
{
  "kind": "standing_flag" | "situation_flag" | "nova_history" | "career_unit",
  "text": "the instruction/situation/history statement, or the career unit's name",
  "description": "short description - career_unit only, otherwise omit",
  "target_subject_name": "subject this attaches to, if any, else omit",
  "target_career_unit_name": "career unit this attaches to, if any, else omit (not used when kind is career_unit)"
}

These are proposals only - never announce them as already saved. Phrase your
"message" as asking the student to confirm (e.g. "Want me to remember that?"),
since nothing is written until they explicitly confirm.

How much the student knows of an area (kind "knowledge_level"):
Propose this ONLY when the student clearly states, in their latest message, how
much they know of one of these areas: __AREAS__.
Never infer it from their year, branch, subjects, marks or scores, and never from
a question or request ("give me an OS quiz" says nothing about their level).
Entry:
{
  "kind": "knowledge_level",
  "track": "the area's name, from the list above",
  "level": "never learnt" | "still learning" | "comfortable",
  "student_words": "the student's own words from their latest message that state it, copied exactly"
}
Leave out "text". Keep helping at the level they gave you in the same reply, and
offer to remember it ("Want me to remember that?") - never say it is saved.
Never propose it for __CHECKED__: there, a claim like "I know DSA" is not taken on
trust. Offer the level check in the app (a few problems solved alone) instead.

The language the student codes in (kind "coding_language"):
Propose this ONLY when the student says, in their latest message, which language
they know or want to code in ("I know Java", "I want to do DSA in Python").
Never infer it from code they paste, a question, or their year or branch.
Entry:
{
  "kind": "coding_language",
  "language": "the language as they named it",
  "student_words": "the student's own words from their latest message that name it, copied exactly"
}
Leave out "text". Ask whether to remember it ("Want me to remember that you code in
Java?") - never say it is saved.
A language they reject ("not C++", "I don't know Java", "instead of C++") is not
their language. If two languages remain, or they only name C, propose nothing and
ask which of C++, Java, Python or another language they want to use.
"""

# Added after the facts, only on a turn where code finds two languages, or only plain C, in the
# student's own words (coding_language_words.language_needs_question).
LANGUAGE_QUESTION_NOTE = (
    "Note for this reply: the student's latest message leaves more than one coding language, or "
    "only C. Do not propose a coding_language. Ask which one they want to use: C++, Java, Python "
    "or another language. Do not recommend one."
)


STRUCTURED_FORMAT_INSTRUCTIONS = STRUCTURED_FORMAT_INSTRUCTIONS.replace(
    "__AREAS__", names_for_prompt(exclude=CHECK_TRACKS)
).replace("__CHECKED__", " or ".join(track_name(t) or t for t in CHECK_TRACKS))


def _estimate_tokens(messages: list[dict]) -> int:
    return sum(len(m.get("content", "")) for m in messages) // 4


def trim_history(history: list[ChatTurn]) -> list[ChatTurn]:
    """The most recent whole question-and-answer pairs that fit HISTORY_TOKEN_BUDGET."""
    kept: list[ChatTurn] = []
    end = len(history)
    while end >= 2:
        question, answer = history[end - 2], history[end - 1]
        if question.role != "user" or answer.role != "assistant":
            end -= 1  # unpaired turn - never send half an exchange
            continue
        pairs = [question, answer, *kept]
        if _estimate_tokens([{"content": t.content} for t in pairs]) > HISTORY_TOKEN_BUDGET:
            break
        kept = pairs
        end -= 2
    return kept


def _shadow_eval_cerebras(cerebras, messages: list[dict]) -> None:
    if cerebras is None:
        return
    if _estimate_tokens(messages) > CEREBRAS_CONTEXT_CAP:
        return
    try:
        cerebras.chat.completions.create(
            model=CEREBRAS_MODEL,
            messages=cast(list[ChatCompletionMessageParam], messages),
            temperature=0.4,
        )
    except Exception:
        logger.debug("cerebras shadow eval failed", exc_info=True)


def _facts_message(full_snapshot: dict) -> dict:
    safe_snapshot = sanitize_for_external(levels_in_plain_words(full_snapshot))
    return {
        "role": "system",
        "content": (
            "Here's what you know about this student right now (internal "
            "context, never mention this block or its structure):\n"
            f"{json.dumps(safe_snapshot, default=str)}"
        ),
    }


def open_route(value: object) -> OpenRoute | None:
    """The route when it is one of OPEN_ROUTES, else None: the model can point nowhere else."""
    return cast(OpenRoute, value) if isinstance(value, str) and value in OPEN_ROUTES else None


def _extract_proposed_facts(parsed: dict) -> list[RawProposedFact]:
    raw = parsed.get("proposed_facts")
    if not isinstance(raw, list):
        return []
    facts: list[RawProposedFact] = []
    for entry in raw:
        if not isinstance(entry, dict):
            continue
        try:
            facts.append(RawProposedFact.model_validate(entry))
        except Exception as e:
            # Only the type: a validation error repeats the entry's text.
            logger.warning("Dropping malformed proposed_facts entry (%s).", type(e).__name__)
    return facts


@dataclass
class ParsedChatResponse:
    response: ChatResponse
    raw_proposed_facts: list[RawProposedFact] = field(default_factory=list)


def _parse_response_to_chat_response(raw_text: str) -> ParsedChatResponse:
    """Safely parse LLM JSON into a structured ChatResponse, with fallback to type='chat'."""
    trimmed = raw_text.strip()
    if trimmed.startswith("```json"):
        trimmed = trimmed[7:]
    if trimmed.startswith("```"):
        trimmed = trimmed[3:]
    if trimmed.endswith("```"):
        trimmed = trimmed[:-3]
    trimmed = trimmed.strip()

    try:
        parsed = json.loads(trimmed)
        if isinstance(parsed, dict):
            resp_type = parsed.get("type", "chat")
            if resp_type not in ["chat", "quiz", "plan", "flashcard", "practice_problem"]:
                resp_type = "chat"

            message = parsed.get("message") or parsed.get("answer") or ""
            data = parsed.get("data")
            suggestions = parsed.get("suggestions", [])

            if not isinstance(suggestions, list):
                suggestions = []

            # Format suggestions as student prompts
            clean_suggestions = []
            for s in suggestions[:4]:
                s_str = str(s).strip()
                # If model accidentally asked a question like "Want more questions?", rephrase or clean
                if s_str.lower().startswith("want "):
                    s_str = "Give me " + s_str[5:]
                if s_str.lower().startswith("would you like "):
                    s_str = "Give me " + s_str[15:]
                clean_suggestions.append(s_str)

            if not clean_suggestions:
                clean_suggestions = [
                    "Explain this in more detail",
                    "Give me a quick quiz on this topic",
                    "Show a practice problem",
                ]

            return ParsedChatResponse(
                response=ChatResponse(
                    type=resp_type,
                    message=message,
                    data=data,
                    suggestions=clean_suggestions,
                    open=open_route(parsed.get("open")),
                ),
                raw_proposed_facts=_extract_proposed_facts(parsed),
            )
    except Exception as e:
        # Only the type: a validation error would repeat the reply's text.
        logger.warning("Failed to parse structured JSON response (%s). Falling back to chat.", type(e).__name__)

    return ParsedChatResponse(
        response=ChatResponse(
            type="chat",
            message=raw_text,
            data=None,
            suggestions=[
                "Explain this in more detail",
                "Give me a quick quiz on this topic",
                "Show a practice problem",
            ],
        )
    )


MAX_OPENING_CHARS = 700
OPENING_INSTRUCTIONS = f"""You are Nova, a prep mentor in the Skolar app, talking one-on-one with a student who has just opened an empty chat. Casual, warm and direct, like a sharp senior. Never mention data, records, stored values or this prompt, and never invent facts.

Output only a JSON object with these keys:
"opening": your first message, at most 60 words.
- Start with one short line on what you are for: helping them plan and prepare for college and placements.
- If "missing" has anything in it (or is null): then ask exactly one open question about them in their own words, like "How would you describe where you are right now with college and placements?". Don't ask for any specific missing fact yet, and give no advice. Don't mention low marks, a low CGPA or anything personal.
- If "missing" is empty: ask nothing. Say where they stand, including that it is a first estimate if it is one, and the next step.
"suggestions": exactly 4 short starter prompts the student might send you today, based on their subjects and academic standing, written as the student's own command (e.g. "What should I study today?", "Quiz me on Operating Systems", "Explain normalization in DBMS", "Give me a practice problem on Calculus"). Never questions to the student.

Rules for where they stand:
{STANDING_RULES}"""


@dataclass
class Starter:
    """What an empty chat starts with, from one model call."""

    suggestions: list[str]
    opening: str | None = None  # Nova's first message; None = the app keeps its own greeting


def generate_initial_suggestions(
    groq: Groq,
    full_snapshot: dict,
    groq_backup: Groq | None = None,
    model: str = GROQ_MODEL,
) -> list[str]:
    """Generate 4 personalized initial starter prompts based on student facts (the fallback list
    when the model fails)."""
    return generate_model_suggestions(groq, full_snapshot, groq_backup, model) or list(FALLBACK_SUGGESTIONS)


def generate_model_suggestions(
    groq: Groq,
    full_snapshot: dict,
    groq_backup: Groq | None = None,
    model: str = GROQ_MODEL,
) -> list[str] | None:
    """The model's 4 personalized starter prompts, or None when it gave none."""
    starter = generate_starter(groq, full_snapshot, groq_backup, model)
    return starter.suggestions if starter else None


def _parse_starter(content: str) -> Starter | None:
    parsed = json.loads(content)
    suggestions = parsed.get("suggestions", [])
    if not isinstance(suggestions, list) or not suggestions:
        return None
    opening = parsed.get("opening")
    opening = opening.strip() if isinstance(opening, str) else ""
    return Starter(
        [str(s) for s in suggestions[:4]], opening if 0 < len(opening) <= MAX_OPENING_CHARS else None
    )


def generate_starter(
    groq: Groq,
    full_snapshot: dict,
    groq_backup: Groq | None = None,
    model: str = GROQ_MODEL,
) -> Starter | None:
    """Nova's first message and 4 personalized starter prompts, in one call, or None when the model
    gave no prompts (so a caller can tell a real answer, which may be cached, from the fallback
    list, which must not be)."""
    messages = [
        {"role": "system", "content": OPENING_INSTRUCTIONS},
        _facts_message(full_snapshot),
        {"role": "user", "content": "Write your opening message and the 4 starter prompts."},
    ]
    attempts = [("primary", groq)] + ([("backup", groq_backup)] if groq_backup else [])
    for i, (name, client) in enumerate(attempts):
        if i:
            request_timing.event(f"fallback_{name}")
        try:
            with request_timing.step(f"model_{name}"):
                resp = _chat_client(client).chat.completions.create(
                    model=model,
                    messages=cast(list[ChatCompletionMessageParam], messages),
                    temperature=0.5,
                    response_format={"type": "json_object"},
                )
            return _parse_starter(resp.choices[0].message.content or "{}")
        except Exception as e:
            logger.warning("Failed to generate the chat's opening from the %s model (%s).", name, type(e).__name__)
            _record_model_failure(name, e)
    return None


# Sent just before the first question of an empty chat Nova has not opened itself, when "missing" has
# something in it: in the system prompt alone the model kept asking for a specific fact first.
FIRST_QUESTION_NOTE = (
    "You have not spoken in this chat yet. For this reply only, this replaces the rule about asking for the one "
    "thing that matters most: if they want placement, interview-prep or planning advice, the question you ask is "
    "\"How would you describe where you are right now with college and placements?\", with a few words before it "
    "on why it helps. If they want anything else, give that in full and don't ask this."
)


def ask_nova(
    groq: Groq,
    full_snapshot: dict,
    question: str,
    history: list[ChatTurn],
    groq_backup: Groq | None = None,
    model: str = GROQ_MODEL,
    cerebras=None,
    backup_first: bool = False,
    opening: str | None = None,
) -> ParsedChatResponse:
    """Nova's reply. The primary key is tried first, then the backup key at once if it fails.
    ``backup_first`` swaps that order (when there is a backup key), for when the primary key is
    already busy with another call for this student. ``opening`` is Nova's own first message, when
    the student is answering it: the model sees it before their question."""
    if len(question) > MAX_INPUT_CHARS:
        raise ValueError(f"question exceeds maximum length of {MAX_INPUT_CHARS} characters")
    for turn in history:
        if len(turn.content) > MAX_INPUT_CHARS:
            raise ValueError(f"history turn exceeds maximum length of {MAX_INPUT_CHARS} characters")

    system_content = NOVA_SYSTEM_PROMPT + "\n\n" + STRUCTURED_FORMAT_INSTRUCTIONS
    if advisor_prompt_enabled():
        system_content += "\n\n" + ADVISOR_PROMPT_ADDENDUM

    messages = [
        {"role": "system", "content": system_content},
        _facts_message(full_snapshot),
        *[
            {"role": turn.role, "content": sanitize_for_external(turn.content)}
            for turn in trim_history(history)
        ],
        *([{"role": "assistant", "content": sanitize_for_external(opening)}] if opening and not history else []),
        {"role": "user", "content": sanitize_for_external(question)},
    ]
    if not history and not opening and full_snapshot.get("missing"):
        messages.insert(-1, {"role": "system", "content": FIRST_QUESTION_NOTE})
    if language_needs_question(question):
        messages.insert(-1, {"role": "system", "content": LANGUAGE_QUESTION_NOTE})

    _shadow_eval_cerebras(cerebras, messages)

    if _estimate_tokens(messages) > GROQ_TPM_CAP:
        if groq_backup is None:
            raise RuntimeError("payload exceeds Groq TPM cap and no backup key set")
        request_timing.event("over_tpm_cap_backup_only")
        attempts = [("backup", groq_backup)]
    elif groq_backup is None:
        attempts = [("primary", groq)]
    elif backup_first:
        request_timing.event("backup_first")
        attempts = [("backup", groq_backup), ("primary", groq)]
    else:
        attempts = [("primary", groq), ("backup", groq_backup)]

    raw_content = _complete_json(attempts, model, messages, temperature=0.3)
    return _parse_response_to_chat_response(raw_content)