"""
Run with (from backend/):
    uvicorn pyq.rag.main:app --reload --port 8090

Endpoints:
    POST /generate               → one AI-generated open-ended question
    POST /generate-batch         → N MCQs (Compre Part A / Quiz MCQ mode)
    POST /generate-open-batch    → N open-ended questions + model answers (Quiz / Midsem / Compre Part B)
    POST /upload-pyq             → PDF → extract → insert into Supabase
    GET  /health                 → sanity check
    GET  /stats                  → question bank stats (scoped by college)
    GET  /questions              → browse / filter the question bank (scoped by college)

BREAKING CHANGE: /generate-batch and /generate-open-batch used to always
persist generated questions to the question bank + published feed
(save_generated_test) as a side effect of generating them. They now take a
`persist` field (default False) and only write when it's explicitly true.
Any caller that relied on the implicit write must now pass persist=true.
"""

import logging
import os

import uvicorn
from fastapi import APIRouter, Depends, FastAPI, File, Form, HTTPException, Query, Request, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from shared.auth import get_current_profile, get_current_user_id, get_fresh_role, rate_limit
from shared.http import docs_kwargs

from .llm.extraction import ExamTypeUndeterminedError
from .services.generate import run_generate, run_generate_mcq_batch, run_generate_open_batch
from .services.upload import run_upload_pyq
from .store.supabase import load_bank_and_embeddings, save_generated_test

logger = logging.getLogger(__name__)

# ── Config helpers ────────────────────────────────────────────────────────────

_DEFAULT_ALLOWED_ORIGINS = [
    "http://localhost",
    "http://127.0.0.1",
    "http://localhost:3000",
    "http://127.0.0.1:3000",
    "http://localhost:8000",
    "http://127.0.0.1:8000",
    "http://localhost:8080",
    "http://127.0.0.1:8080",
    "http://localhost:8090",
    "http://127.0.0.1:8090",
]

_DEFAULT_MAX_UPLOAD_MB = 25
_UPLOAD_CHUNK_BYTES = 1024 * 1024  # 1 MiB


def _get_allowed_origins() -> list[str]:
    raw = os.getenv("ALLOWED_ORIGINS", "")
    origins = [origin.strip() for origin in raw.split(",") if origin.strip()]
    return origins or list(_DEFAULT_ALLOWED_ORIGINS)


def _max_upload_bytes() -> int:
    raw = os.getenv("MAX_UPLOAD_MB")
    if raw is None or raw.strip() == "":
        return _DEFAULT_MAX_UPLOAD_MB * 1024 * 1024
    try:
        mb = float(raw)
    except ValueError:
        logger.warning("[config] invalid MAX_UPLOAD_MB=%r; falling back to %d MB", raw, _DEFAULT_MAX_UPLOAD_MB)
        return _DEFAULT_MAX_UPLOAD_MB * 1024 * 1024
    if mb <= 0:
        logger.warning("[config] non-positive MAX_UPLOAD_MB=%r; falling back to %d MB", raw, _DEFAULT_MAX_UPLOAD_MB)
        return _DEFAULT_MAX_UPLOAD_MB * 1024 * 1024
    return int(mb * 1024 * 1024)


def _uploaded_as_from_role(role: str | None) -> str:
    return "admin" if role in {"admin", "super_admin"} else "student"


def _size_limit_detail(max_bytes: int) -> str:
    if max_bytes >= 1024 * 1024:
        return f"File exceeds maximum allowed size of {max_bytes / (1024 * 1024):g} MB."
    return "File exceeds maximum allowed size."


async def _read_upload_limited(file: UploadFile, max_bytes: int) -> bytes:
    if file.size is not None and file.size > max_bytes:
        raise HTTPException(status_code=413, detail=_size_limit_detail(max_bytes))

    chunks: list[bytes] = []
    total = 0
    chunk_size = min(_UPLOAD_CHUNK_BYTES, max_bytes + 1)
    while True:
        chunk = await file.read(chunk_size)
        if not chunk:
            break
        total += len(chunk)
        if total > max_bytes:
            raise HTTPException(status_code=413, detail=_size_limit_detail(max_bytes))
        chunks.append(chunk)
    return b"".join(chunks)


# ── App setup ─────────────────────────────────────────────────────────────────

app = FastAPI(
    title="Skolar AI API",
    description="DICL-based exam question generation using college PYQs",
    version="2.2.0",
    **docs_kwargs(),
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=_get_allowed_origins(),
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.exception_handler(Exception)
async def _unhandled_exception_handler(request: Request, exc: Exception) -> JSONResponse:
    logger.exception("[unhandled] %s %s failed", request.method, request.url.path)
    return JSONResponse(status_code=500, content={"detail": "Internal server error."})


# Every route except GET /health is registered on protected_router so new
# routes inherit authentication automatically.
protected_router = APIRouter(dependencies=[Depends(get_current_user_id)])
_upload_rate_limit = rate_limit("pyq_upload")
_generate_rate_limit = rate_limit("pyq_generate")

# ── Valid exam types (mirrors schema CHECK constraint) ────────────────────────

_VALID_EXAM_TYPES = {"quiz1", "midsem", "quiz2", "compre", "generated"}

# ── Valid doc types (mirrors uploaded_pdfs CHECK constraint) ──────────────────

_VALID_DOC_TYPES = {"pyq", "tutorial", "solution", "lab", "misc"}

# ── Request / Response models ─────────────────────────────────────────────────

class GenerateRequest(BaseModel):
    subject: str
    college: str
    year_from: int | None = None
    year_to: int | None = None
    k: int | None = 5

class GenerateResponse(BaseModel):
    question: str
    subject: str
    examples_used: int

class McqQuestion(BaseModel):
    question: str
    options: list[str]       # always length 4
    correct_index: int       # 0-3
    subject: str
    marks: int

class GenerateBatchRequest(BaseModel):
    subject: str
    college: str
    count: int | None = 5
    exam_type: str | None = None
    year_from: int | None = None
    year_to: int | None = None
    k: int | None = 5
    published_by: str | None = None
    persist: bool = False   # write to the question bank / published feed; opt-in, not implied by generating

class GenerateBatchResponse(BaseModel):
    questions: list[McqQuestion]
    subject: str
    requested: int
    generated: int

# ── Open-ended batch (Quiz / Midsem / Compre Part B) ──────────────────────────

class OpenQuestion(BaseModel):
    question: str
    subject: str
    marks: int
    model_answer: str

class GenerateOpenBatchRequest(BaseModel):
    subject: str
    college: str
    count: int | None = 5
    exam_type: str | None = None
    year_from: int | None = None
    year_to: int | None = None
    k: int | None = 5
    with_answers: bool | None = True
    published_by: str | None = None
    persist: bool = False   # write to the question bank / published feed; opt-in, not implied by generating

class GenerateOpenBatchResponse(BaseModel):
    questions: list[OpenQuestion]
    subject: str
    requested: int
    generated: int

# ── Upload / Stats / Questions ────────────────────────────────────────────────

class UploadResponse(BaseModel):
    message: str
    added: int
    total: int
    preview: list[str]
    pdf_id: str | None = None   # uploaded_pdfs row uuid, useful for client-side status polling

class StatsResponse(BaseModel):
    total_questions: int
    subjects: dict
    paper_years: list[int]

class QuestionItem(BaseModel):
    question_text: str
    marks: int
    question_type: str
    subject: str
    paper_year: int
    exam_type: str

class QuestionsResponse(BaseModel):
    total: int
    questions: list[QuestionItem]

# ── Routes ────────────────────────────────────────────────────────────────────

@app.get("/health")
def health():
    return {"status": "ok", "service": "Skolar AI API", "version": "2.2.0"}


@protected_router.get("/stats", response_model=StatsResponse)
def stats(college: str = Query(...)):
    try:
        questions, _ = load_bank_and_embeddings(college)
    except Exception:
        logger.exception("[stats] failed to load question bank for college=%s", college)
        raise HTTPException(status_code=500, detail="Failed to load question bank stats.") from None

    subjects: dict[str, int] = {}
    paper_years: set[int] = set()
    for q in questions:
        subj = q.get("subject", "Unknown")
        subjects[subj] = subjects.get(subj, 0) + 1
        yr = q.get("paper_year")
        if yr:
            paper_years.add(yr)

    return StatsResponse(
        total_questions=len(questions),
        subjects=subjects,
        paper_years=sorted(paper_years),
    )


@protected_router.get("/questions", response_model=QuestionsResponse)
def get_questions(
    college: str = Query(...),
    subject: str | None = Query(None),
    paper_year: int | None = Query(None),
    exam_type: str | None = Query(None),
    question_type: str | None = Query(None),
):
    try:
        questions, _ = load_bank_and_embeddings(college)
    except Exception:
        logger.exception("[questions] failed to load questions for college=%s", college)
        raise HTTPException(status_code=500, detail="Failed to load questions.") from None

    if subject:
        questions = [q for q in questions if q.get("subject", "").lower() == subject.lower()]
    if paper_year:
        questions = [q for q in questions if q.get("paper_year") == paper_year]
    if exam_type:
        questions = [q for q in questions if q.get("exam_type", "").lower() == exam_type.lower()]
    if question_type:
        questions = [q for q in questions if q.get("question_type", "").lower() == question_type.lower()]

    return QuestionsResponse(
        total=len(questions),
        questions=[
            QuestionItem(
                question_text=q.get("question_text", ""),
                marks=round(q.get("marks", 0)),
                question_type=q.get("question_type", "unknown"),
                subject=q.get("subject", "Unknown"),
                paper_year=q.get("paper_year", 0),
                exam_type=q.get("exam_type", "unknown"),
            )
            for q in questions
        ],
    )


@protected_router.post(
    "/generate",
    response_model=GenerateResponse,
    dependencies=[Depends(_generate_rate_limit)],
)
def generate(req: GenerateRequest):
    year_range = None
    if req.year_from and req.year_to:
        if req.year_from > req.year_to:
            raise HTTPException(status_code=400, detail="year_from must be <= year_to")
        year_range = (req.year_from, req.year_to)

    k = max(1, min(req.k or 5, 10))

    try:
        question = run_generate(
            subject=req.subject,
            college=req.college,
            year_range=year_range,
            k=k,
        )
    except ValueError:
        logger.warning("[generate] no matching questions for subject=%s college=%s", req.subject, req.college)
        raise HTTPException(status_code=404, detail="No matching questions found.") from None
    except Exception:
        logger.exception("[generate] pipeline error for subject=%s college=%s", req.subject, req.college)
        raise HTTPException(status_code=500, detail="Question generation failed. Please try again later.") from None

    return GenerateResponse(question=question, subject=req.subject, examples_used=k)


@protected_router.post(
    "/generate-batch",
    response_model=GenerateBatchResponse,
    dependencies=[Depends(_generate_rate_limit)],
)
def generate_batch(
    req: GenerateBatchRequest,
    profile: dict = Depends(get_current_profile),
):
    """
    Generate N MCQ questions for Compre Part A practice.

    Body:
        {
          "subject": "Artificial Intelligence",
          "college": "BPHC",
          "count":   5,
          "exam_type": "compre"
        }
    """
    if req.exam_type and req.exam_type not in _VALID_EXAM_TYPES:
        raise HTTPException(
            status_code=400,
            detail=f"Invalid exam_type '{req.exam_type}'. Must be one of: {sorted(_VALID_EXAM_TYPES)}",
        )

    count = max(1, min(req.count or 5, 20))

    year_range = None
    if req.year_from and req.year_to:
        if req.year_from > req.year_to:
            raise HTTPException(status_code=400, detail="year_from must be <= year_to")
        year_range = (req.year_from, req.year_to)

    k = max(1, min(req.k or 5, 10))

    try:
        raw = run_generate_mcq_batch(
            subject=req.subject,
            college=req.college,
            count=count,
            exam_type=req.exam_type,
            year_range=year_range,
            k=k,
        )
    except ValueError:
        logger.warning("[generate_batch] no matching questions for subject=%s college=%s", req.subject, req.college)
        raise HTTPException(status_code=404, detail="No matching questions found.") from None
    except Exception:
        logger.exception("[generate_batch] pipeline error for subject=%s college=%s", req.subject, req.college)
        raise HTTPException(status_code=500, detail="Question generation failed. Please try again later.") from None

    if req.persist:
        try:
            save_generated_test(
                questions=raw,
                college=req.college,
                subject=req.subject,
                exam_type=req.exam_type or "generated",
                # Always derive publisher identity from the verified profile;
                # client-supplied req.published_by is accepted for compatibility and ignored.
                published_by=profile["id"],
            )
        except Exception:
            logger.exception("[generate_batch] failed to save to feed")

    return GenerateBatchResponse(
        questions=[
            McqQuestion(
                question=q["question"],
                options=q["options"],
                correct_index=q["correct_index"],
                subject=q["subject"],
                marks=q["marks"],
            )
            for q in raw
        ],
        subject=req.subject,
        requested=count,
        generated=len(raw),
    )


@protected_router.post(
    "/generate-open-batch",
    response_model=GenerateOpenBatchResponse,
    dependencies=[Depends(_generate_rate_limit)],
)
def generate_open_batch(
    req: GenerateOpenBatchRequest,
    profile: dict = Depends(get_current_profile),
):
    """
    Generate N open-ended questions with pre-generated model answers.
    Used for Quiz, Midsem, and Compre Part B practice modes.

    Body:
        {
          "subject":      "Artificial Intelligence",
          "college":      "BPHC",
          "count":        5,
          "exam_type":    "midsem",
          "with_answers": true
        }

    Longer timeout needed on the client — each question makes 2 Groq calls.
    Expect ~8-12s for 5 questions with 3 parallel workers.
    """
    if req.exam_type and req.exam_type not in _VALID_EXAM_TYPES:
        raise HTTPException(
            status_code=400,
            detail=f"Invalid exam_type '{req.exam_type}'. Must be one of: {sorted(_VALID_EXAM_TYPES)}",
        )

    count = max(1, min(req.count or 5, 15))

    year_range = None
    if req.year_from and req.year_to:
        if req.year_from > req.year_to:
            raise HTTPException(status_code=400, detail="year_from must be <= year_to")
        year_range = (req.year_from, req.year_to)

    k = max(1, min(req.k or 5, 10))

    try:
        raw = run_generate_open_batch(
            subject=req.subject,
            college=req.college,
            count=count,
            exam_type=req.exam_type,
            year_range=year_range,
            k=k,
            with_answers=req.with_answers if req.with_answers is not None else True,
        )
    except ValueError:
        logger.warning(
            "[generate_open_batch] no matching questions for subject=%s college=%s",
            req.subject,
            req.college,
        )
        raise HTTPException(status_code=404, detail="No matching questions found.") from None
    except Exception:
        logger.exception("[generate_open_batch] pipeline error for subject=%s college=%s", req.subject, req.college)
        raise HTTPException(status_code=500, detail="Question generation failed. Please try again later.") from None

    if req.persist:
        try:
            save_generated_test(
                questions=raw,
                college=req.college,
                subject=req.subject,
                exam_type=req.exam_type or "generated",
                # Always derive publisher identity from the verified profile;
                # client-supplied req.published_by is accepted for compatibility and ignored.
                published_by=profile["id"],
            )
        except Exception:
            logger.exception("[generate_open_batch] failed to save to feed")

    return GenerateOpenBatchResponse(
        questions=[
            OpenQuestion(
                question=q["question"],
                subject=q["subject"],
                marks=q["marks"],
                model_answer=q.get("model_answer", ""),
            )
            for q in raw
        ],
        subject=req.subject,
        requested=count,
        generated=len(raw),
    )


@protected_router.post(
    "/upload-pyq",
    response_model=UploadResponse,
    dependencies=[Depends(_upload_rate_limit)],
)
async def upload_pyq(
    file: UploadFile = File(...),
    subject: str = Form(...),
    paper_year: int = Form(...),
    exam_type: str | None = Form(None),
    college: str = Form(...),
    # ── New optional fields wired to uploaded_pdfs + questions tables ─────────
    # All optional so existing clients that don't send them continue to work.
    subject_id:  str | None = Form(None),   # uuid from subjects table
    campus_id:   str | None = Form(None),   # uuid from campuses table
    uploaded_by: str | None = Form(None),   # accepted for backwards compatibility; ignored
    doc_type:    str | None = Form("pyq"),  # pyq | tutorial | solution | lab | misc
    profile: dict = Depends(get_current_profile),
):
    if not file.filename or not file.filename.lower().endswith(".pdf"):
        raise HTTPException(status_code=400, detail="Only PDF files are accepted.")

    resolved_doc_type = doc_type or "pyq"
    if resolved_doc_type not in _VALID_DOC_TYPES:
        raise HTTPException(
            status_code=400,
            detail=f"Invalid doc_type '{resolved_doc_type}'. Must be one of: {sorted(_VALID_DOC_TYPES)}",
        )

    if resolved_doc_type == "pyq":
        if not exam_type or exam_type not in _VALID_EXAM_TYPES:
            raise HTTPException(
                status_code=400,
                detail=f"exam_type required for pyq. Must be one of: {sorted(_VALID_EXAM_TYPES)}",
            )

    max_bytes = _max_upload_bytes()
    pdf_bytes = await _read_upload_limited(file, max_bytes)
    if len(pdf_bytes) == 0:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")

    resolved_uploaded_by = profile["id"]
    # Attribution uses the live DB role, not the (up to 60s stale) cached profile.
    resolved_uploaded_as = _uploaded_as_from_role(get_fresh_role(resolved_uploaded_by))

    try:
        result = run_upload_pyq(
            pdf_bytes=pdf_bytes,
            subject=subject,
            paper_year=paper_year,
            exam_type=exam_type if resolved_doc_type == "pyq" else None,
            college=college,
            subject_id=subject_id,
            campus_id=campus_id,
            uploaded_by=resolved_uploaded_by,
            uploaded_as=resolved_uploaded_as,
            doc_type=resolved_doc_type,
            storage_path=file.filename,   # use filename as storage_path for now
        )
    except ExamTypeUndeterminedError:
        logger.warning("[upload_pyq] could not determine exam_type for filename=%s", file.filename)
        raise HTTPException(
            status_code=422,
            detail="Could not determine exam_type from the uploaded file.",
        ) from None
    except ValueError:
        logger.warning("[upload_pyq] validation error for filename=%s", file.filename, exc_info=True)
        raise HTTPException(status_code=422, detail="Could not process the uploaded file.") from None
    except Exception:
        logger.exception("[upload_pyq] upload error for filename=%s", file.filename)
        raise HTTPException(status_code=500, detail="Upload failed. Please try again later.") from None

    try:
        all_questions, _ = load_bank_and_embeddings(college, subject)
        bank_total = len(all_questions)
    except Exception:
        bank_total = result["added"]

    return UploadResponse(
        message=f"Successfully added {result['added']} questions from {file.filename}",
        added=result["added"],
        total=bank_total,
        preview=result["new_questions"],
        pdf_id=result.get("pdf_id"),
    )


app.include_router(protected_router)


# ── Dev entrypoint ────────────────────────────────────────────────────────────
# Run from backend/ with: python -m pyq.rag.main

if __name__ == "__main__":
    uvicorn.run("pyq.rag.main:app", host="0.0.0.0", port=8090, reload=True)  # noqa: S104 -- local dev server, intentional