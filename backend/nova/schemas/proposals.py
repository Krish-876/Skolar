from datetime import datetime
from typing import Literal

from pydantic import BaseModel, Field, model_validator

ProposalKind = Literal[
    "standing_flag", "situation_flag", "nova_history", "career_unit", "knowledge_level", "coding_language"
]
_NO_TEXT_KINDS = ("knowledge_level", "coding_language")


class RawProposedFact(BaseModel):
    """What the model is allowed to emit inline in a chat response, before
    any DB write happens. Subject/career-unit references are names, not
    ids - the model never gets to name a row id directly, the caller
    resolves these against the already-fetched snapshot."""

    kind: ProposalKind
    text: str = Field(
        default="",
        description=(
            "instruction_text / flag_text / content / career unit name. Required for every kind but "
            "knowledge_level and coding_language."
        ),
    )
    description: str | None = Field(
        default=None, description="career_unit only - short description of the interest."
    )
    target_subject_name: str | None = Field(
        default=None, description="Subject/custom-subject name this attaches to, if any."
    )
    target_career_unit_name: str | None = Field(
        default=None, description="Career unit name this attaches to, if any (not used for kind=career_unit itself)."
    )
    track: str | None = Field(
        default=None, description="knowledge_level only - the area as named in the chat, e.g. 'operating systems'."
    )
    level: str | None = Field(
        default=None, description="knowledge_level only - plain words: never learnt | still learning | comfortable."
    )
    language: str | None = Field(
        default=None,
        description="coding_language only - the language as the student named it, e.g. 'Java'. Never trusted alone.",
    )
    student_words: str | None = Field(
        default=None,
        description=(
            "knowledge_level and coding_language - the student's own words in this message that state the "
            "level or name the language."
        ),
    )

    @model_validator(mode="after")
    def _text_required_except_knowledge_level(self) -> "RawProposedFact":
        # Same rule as before knowledge_level existed: other kinds must carry a text field.
        if self.kind not in _NO_TEXT_KINDS and "text" not in self.model_fields_set:
            raise ValueError("text is required")
        return self


class ProposalSummary(BaseModel):
    """What the client actually renders as a confirm/reject chip."""

    id: str
    turn_id: str
    kind: ProposalKind
    summary: str


class PendingProposal(ProposalSummary):
    created_at: datetime


class ProposalResolution(BaseModel):
    id: str
    kind: ProposalKind
    status: Literal["confirmed", "rejected"]
    resulting_row_id: str | None = None
    superseded: bool = Field(
        default=False,
        description=(
            "knowledge_level and coding_language only: a newer level or language was saved after this "
            "proposal was made, so it was kept and this proposal was resolved as rejected."
        ),
    )
