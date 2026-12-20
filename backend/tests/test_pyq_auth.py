"""Authentication, authorization, rate-limiting, upload-cap, CORS, and error-handling tests for PYQ RAG service."""

import ast
import inspect
import sys
from pathlib import Path
from unittest.mock import MagicMock

import pytest
from fastapi import HTTPException
from fastapi.middleware.cors import CORSMiddleware
from fastapi.testclient import TestClient

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import pyq.rag.main as main_mod  # noqa: E402
import shared.auth as auth  # noqa: E402
from pyq.rag.store.supabase import _create_pdf_record  # noqa: E402
from shared.auth import get_current_profile, get_current_user_id  # noqa: E402

_STUDENT_PROFILE = {
    "id": "student-uuid-1",
    "role": "student",
    "college": "BPHC",
    "campus_id": "campus-1",
}

_ADMIN_PROFILE = {
    "id": "admin-uuid-1",
    "role": "admin",
    "college": "BPHC",
    "campus_id": "campus-1",
}

_SUPER_ADMIN_PROFILE = {
    "id": "super-admin-uuid-1",
    "role": "super_admin",
    "college": "BPHC",
    "campus_id": "campus-1",
}

_MCQ_ROW = {
    "question": "What is a deadlock?",
    "options": ["A", "B", "C", "D"],
    "correct_index": 0,
    "subject": "OS",
    "marks": 2,
}

_OPEN_ROW = {
    "question": "Explain virtual memory.",
    "subject": "OS",
    "marks": 5,
    "model_answer": "An abstraction over physical memory.",
}


def _non_health_operations() -> list[tuple[str, str]]:
    """(method, path) for every non-health operation via OpenAPI schema.

    FastAPI >= 0.14x wraps include_router() results in lazy _IncludedRouter
    objects, so app.routes no longer lists included endpoints directly;
    app.openapi()["paths"] is the stable way to enumerate them.
    """
    ops: list[tuple[str, str]] = []
    for path, item in main_mod.app.openapi()["paths"].items():
        for method in item:
            if method in {"get", "post", "put", "patch", "delete"}:
                if path == "/health" and method == "get":
                    continue
                ops.append((method, path))
    return ops


@pytest.fixture
def clean_client():
    main_mod.app.dependency_overrides.clear()
    auth.clear_auth_caches()
    yield TestClient(main_mod.app, raise_server_exceptions=False)
    main_mod.app.dependency_overrides.clear()
    auth.clear_auth_caches()


def _override_auth(profile: dict = _STUDENT_PROFILE, disable_rate_limit: bool = True):
    main_mod.app.dependency_overrides[get_current_user_id] = lambda: profile["id"]
    main_mod.app.dependency_overrides[get_current_profile] = lambda: profile
    if disable_rate_limit:
        main_mod.app.dependency_overrides[main_mod._upload_rate_limit] = lambda: None
        main_mod.app.dependency_overrides[main_mod._generate_rate_limit] = lambda: None


# ── Route coverage ────────────────────────────────────────────────────────────


def test_every_non_health_route_requires_authentication(clean_client):
    ops = _non_health_operations()
    assert len(ops) >= 6, ops

    unguarded = []
    for method, path in ops:
        resp = clean_client.request(method, path)
        if resp.status_code != 401:
            unguarded.append((method, path, resp.status_code))

    assert not unguarded, f"Non-health routes missing auth: {unguarded}"


def test_auth_and_rate_limit_attached_at_router_level():
    src = inspect.getsource(main_mod)
    assert "protected_router = APIRouter(dependencies=[Depends(get_current_user_id)])" in src
    assert "app.include_router(protected_router)" in src
    assert '_upload_rate_limit = rate_limit("pyq_upload")' in src
    assert '_generate_rate_limit = rate_limit("pyq_generate")' in src
    assert "dependencies=[Depends(_upload_rate_limit)]" in src
    assert src.count("dependencies=[Depends(_generate_rate_limit)]") == 3


# ── Public health & 401 without token ─────────────────────────────────────────


def test_health_is_public(clean_client):
    resp = clean_client.get("/health")
    assert resp.status_code == 200
    assert resp.json()["status"] == "ok"


@pytest.mark.parametrize(
    ("method", "path", "kwargs"),
    [
        ("GET", "/stats", {"params": {"college": "BPHC"}}),
        ("GET", "/questions", {"params": {"college": "BPHC"}}),
        ("POST", "/generate", {"json": {"subject": "OS", "college": "BPHC"}}),
        ("POST", "/generate-batch", {"json": {"subject": "OS", "college": "BPHC"}}),
        ("POST", "/generate-open-batch", {"json": {"subject": "OS", "college": "BPHC"}}),
        (
            "POST",
            "/upload-pyq",
            {
                "files": {"file": ("paper.pdf", b"%PDF-1.4\n%", "application/pdf")},
                "data": {
                    "subject": "OS",
                    "paper_year": "2024",
                    "exam_type": "midsem",
                    "college": "BPHC",
                },
            },
        ),
    ],
)
def test_protected_routes_return_401_without_token(clean_client, method, path, kwargs):
    resp = clean_client.request(method, path, **kwargs)
    assert resp.status_code == 401


# ── Identity derived from token/profile; spoofed fields ignored ───────────────


@pytest.mark.parametrize(
    ("profile", "expected_uploaded_as"),
    [
        (_STUDENT_PROFILE, "student"),
        (_ADMIN_PROFILE, "admin"),
        (_SUPER_ADMIN_PROFILE, "admin"),
    ],
)
def test_upload_ignores_spoofed_uploaded_by_and_derives_uploaded_as(
    clean_client, monkeypatch, profile, expected_uploaded_as
):
    _override_auth(profile)
    monkeypatch.setattr(main_mod, "get_fresh_role", lambda uid: profile["role"])
    captured = {}

    def fake_upload(**kwargs):
        captured.update(kwargs)
        return {"added": 1, "new_questions": ["Q1..."], "pdf_id": "pdf-1"}

    monkeypatch.setattr(main_mod, "run_upload_pyq", fake_upload)
    monkeypatch.setattr(main_mod, "load_bank_and_embeddings", lambda *a, **kw: ([{}], None))

    resp = clean_client.post(
        "/upload-pyq",
        files={"file": ("paper.pdf", b"%PDF-1.4\nhello", "application/pdf")},
        data={
            "subject": "OS",
            "paper_year": "2024",
            "exam_type": "midsem",
            "college": "BPHC",
            "uploaded_by": "spoofed-attacker-id",
        },
    )

    assert resp.status_code == 200
    assert captured["uploaded_by"] == profile["id"]
    assert captured["uploaded_as"] == expected_uploaded_as


def test_create_pdf_record_respects_and_sanitizes_uploaded_as():
    inserted_rows = []
    sb = MagicMock()
    sb.table.return_value.insert.side_effect = lambda row: (
        inserted_rows.append(row) or MagicMock(execute=lambda: MagicMock(data=[{"id": "pdf-1"}]))
    )

    _create_pdf_record(
        sb=sb,
        uploaded_by="u1",
        storage_path="paper.pdf",
        doc_type="pyq",
        subject_id=None,
        campus_id=None,
        exam_type="midsem",
        paper_year=2024,
        uploaded_as="admin",
    )
    _create_pdf_record(
        sb=sb,
        uploaded_by="u2",
        storage_path="paper2.pdf",
        doc_type="pyq",
        subject_id=None,
        campus_id=None,
        exam_type="midsem",
        paper_year=2024,
        uploaded_as="super_admin",  # invalid DB value should coerce to 'student'
    )

    assert inserted_rows[0]["uploaded_as"] == "admin"
    assert inserted_rows[1]["uploaded_as"] == "student"


def test_generate_batch_ignores_spoofed_published_by(clean_client, monkeypatch):
    _override_auth(_STUDENT_PROFILE)
    captured = {}

    monkeypatch.setattr(main_mod, "run_generate_mcq_batch", lambda **kw: [_MCQ_ROW])

    def fake_save(**kwargs):
        captured.update(kwargs)
        return "test-1"

    monkeypatch.setattr(main_mod, "save_generated_test", fake_save)

    resp = clean_client.post(
        "/generate-batch",
        json={
            "subject": "OS",
            "college": "BPHC",
            "count": 1,
            "persist": True,
            "published_by": "spoofed-attacker-id",
        },
    )

    assert resp.status_code == 200
    assert captured["published_by"] == _STUDENT_PROFILE["id"]


def test_generate_open_batch_ignores_spoofed_published_by(clean_client, monkeypatch):
    _override_auth(_ADMIN_PROFILE)
    captured = {}

    monkeypatch.setattr(main_mod, "run_generate_open_batch", lambda **kw: [_OPEN_ROW])

    def fake_save(**kwargs):
        captured.update(kwargs)
        return "test-2"

    monkeypatch.setattr(main_mod, "save_generated_test", fake_save)

    resp = clean_client.post(
        "/generate-open-batch",
        json={
            "subject": "OS",
            "college": "BPHC",
            "count": 1,
            "persist": True,
            "published_by": "spoofed-attacker-id",
        },
    )

    assert resp.status_code == 200
    assert captured["published_by"] == _ADMIN_PROFILE["id"]


# ── 409 for authenticated user with no public.users row ───────────────────────


@pytest.mark.parametrize(
    ("path", "kwargs"),
    [
        (
            "/upload-pyq",
            {
                "files": {"file": ("paper.pdf", b"%PDF-1.4\nhello", "application/pdf")},
                "data": {
                    "subject": "OS",
                    "paper_year": "2024",
                    "exam_type": "midsem",
                    "college": "BPHC",
                    "uploaded_by": "spoofed-id",
                },
            },
        ),
        (
            "/generate-batch",
            {"json": {"subject": "OS", "college": "BPHC", "count": 1, "persist": True}},
        ),
        (
            "/generate-open-batch",
            {"json": {"subject": "OS", "college": "BPHC", "count": 1, "persist": True}},
        ),
    ],
)
def test_no_profile_user_gets_409_before_insert(clean_client, monkeypatch, path, kwargs):
    main_mod.app.dependency_overrides[get_current_user_id] = lambda: "orphan-auth-uid"
    main_mod.app.dependency_overrides[main_mod._upload_rate_limit] = lambda: None
    main_mod.app.dependency_overrides[main_mod._generate_rate_limit] = lambda: None

    # Mock Supabase client so real get_current_profile sees zero public.users rows -> 409.
    sb = MagicMock()
    sb.table.return_value.select.return_value.eq.return_value.limit.return_value.execute.return_value.data = []
    monkeypatch.setattr(auth, "get_auth_client", lambda: sb)

    called = False

    def fail_if_called(**kw):
        nonlocal called
        called = True
        raise AssertionError("Should not execute insert or pipeline for 409 user")

    monkeypatch.setattr(main_mod, "run_upload_pyq", fail_if_called)
    monkeypatch.setattr(main_mod, "run_generate_mcq_batch", fail_if_called)
    monkeypatch.setattr(main_mod, "run_generate_open_batch", fail_if_called)
    monkeypatch.setattr(main_mod, "save_generated_test", fail_if_called)

    resp = clean_client.post(path, **kwargs)
    assert resp.status_code == 409
    assert not called


# ── Upload size cap ───────────────────────────────────────────────────────────


def test_upload_rejects_oversize_file_without_calling_pipeline(clean_client, monkeypatch):
    _override_auth(_STUDENT_PROFILE)
    monkeypatch.setenv("MAX_UPLOAD_MB", "0.001")  # ~1 KiB

    called = False

    def fake_upload(**kwargs):
        nonlocal called
        called = True
        return {"added": 0, "new_questions": [], "pdf_id": None}

    monkeypatch.setattr(main_mod, "run_upload_pyq", fake_upload)

    oversize = b"%PDF-1.4\n" + (b"x" * 2048)
    resp = clean_client.post(
        "/upload-pyq",
        files={"file": ("big.pdf", oversize, "application/pdf")},
        data={
            "subject": "OS",
            "paper_year": "2024",
            "exam_type": "midsem",
            "college": "BPHC",
        },
    )

    assert resp.status_code == 413
    assert not called


@pytest.mark.anyio
async def test_read_upload_limited_stops_before_reading_full_stream():
    class _ChunkedFile:
        size = None

        def __init__(self, total_chunks: int, chunk_size: int):
            self.remaining = total_chunks
            self.chunk_size = chunk_size
            self.reads = 0

        async def read(self, n: int = -1) -> bytes:
            if self.remaining <= 0:
                return b""
            self.remaining -= 1
            self.reads += 1
            return b"a" * min(self.chunk_size, n if n > 0 else self.chunk_size)

    fake_file = _ChunkedFile(total_chunks=100, chunk_size=1024)
    with pytest.raises(HTTPException) as exc_info:
        await main_mod._read_upload_limited(fake_file, max_bytes=2000)

    assert exc_info.value.status_code == 413
    # Stops as soon as accumulated bytes exceed max_bytes, never reading all 100 chunks.
    assert fake_file.reads < 10


# ── Rate limit 429 propagation ────────────────────────────────────────────────


def test_rate_limit_429_preserves_retry_after(clean_client):
    _override_auth(_STUDENT_PROFILE, disable_rate_limit=False)

    def _reject():
        raise HTTPException(status_code=429, detail="Rate limit exceeded.", headers={"Retry-After": "42"})

    main_mod.app.dependency_overrides[main_mod._generate_rate_limit] = _reject

    resp = clean_client.post("/generate", json={"subject": "OS", "college": "BPHC"})
    assert resp.status_code == 429
    assert resp.headers.get("Retry-After") == "42"


# ── CORS configuration ────────────────────────────────────────────────────────


def test_cors_defaults_to_localhost_and_disables_credentials(monkeypatch):
    monkeypatch.delenv("ALLOWED_ORIGINS", raising=False)
    defaults = main_mod._get_allowed_origins()
    assert defaults
    assert "*" not in defaults
    assert all("localhost" in o or "127.0.0.1" in o for o in defaults)

    monkeypatch.setenv("ALLOWED_ORIGINS", "https://app.example.com, https://admin.example.com ")
    assert main_mod._get_allowed_origins() == ["https://app.example.com", "https://admin.example.com"]

    cors_entries = [m for m in main_mod.app.user_middleware if m.cls is CORSMiddleware]
    assert len(cors_entries) == 1
    assert cors_entries[0].kwargs.get("allow_credentials") is False
    assert cors_entries[0].kwargs.get("allow_origins") != ["*"]


# ── Error messages never leak internals ───────────────────────────────────────


def test_errors_return_generic_messages_without_exception_text(clean_client, monkeypatch):
    _override_auth(_STUDENT_PROFILE)
    secret_detail = "SUPER_SECRET_INTERNAL_TOKEN_12345"  # noqa: S105

    def boom(*args, **kwargs):
        raise RuntimeError(secret_detail)

    monkeypatch.setattr(main_mod, "load_bank_and_embeddings", boom)
    monkeypatch.setattr(main_mod, "run_generate", boom)
    monkeypatch.setattr(main_mod, "run_generate_mcq_batch", boom)
    monkeypatch.setattr(main_mod, "run_generate_open_batch", boom)
    monkeypatch.setattr(main_mod, "run_upload_pyq", boom)

    responses = [
        clean_client.get("/stats", params={"college": "BPHC"}),
        clean_client.get("/questions", params={"college": "BPHC"}),
        clean_client.post("/generate", json={"subject": "OS", "college": "BPHC"}),
        clean_client.post("/generate-batch", json={"subject": "OS", "college": "BPHC"}),
        clean_client.post("/generate-open-batch", json={"subject": "OS", "college": "BPHC"}),
        clean_client.post(
            "/upload-pyq",
            files={"file": ("paper.pdf", b"%PDF-1.4\nhello", "application/pdf")},
            data={
                "subject": "OS",
                "paper_year": "2024",
                "exam_type": "midsem",
                "college": "BPHC",
            },
        ),
    ]

    for resp in responses:
        assert resp.status_code == 500
        body = resp.text
        assert secret_detail not in body
        assert "Traceback" not in body


# ── Isolation from nova ───────────────────────────────────────────────────────


def test_pyq_does_not_import_from_nova():
    pyq_dir = BACKEND_DIR / "pyq"
    offenders = []
    for path in pyq_dir.rglob("*.py"):
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    if alias.name == "nova" or alias.name.startswith("nova."):
                        offenders.append(f"{path.relative_to(BACKEND_DIR)}: import {alias.name}")
            elif isinstance(node, ast.ImportFrom) and node.module:
                if node.module == "nova" or node.module.startswith("nova."):
                    offenders.append(f"{path.relative_to(BACKEND_DIR)}: from {node.module} import ...")

    assert not offenders, f"PYQ must not import from nova: {offenders}"


def test_upload_attribution_uses_fresh_role_not_cached_profile(clean_client, monkeypatch):
    # Cached profile still says student, but the DB role is now admin.
    _override_auth(_STUDENT_PROFILE)
    monkeypatch.setattr(main_mod, "get_fresh_role", lambda uid: "admin")
    captured = {}
    monkeypatch.setattr(main_mod, "run_upload_pyq", lambda **kw: captured.update(kw) or {"added": 0, "new_questions": [], "pdf_id": "p"})
    monkeypatch.setattr(main_mod, "load_bank_and_embeddings", lambda *a, **kw: ([{}], None))
    resp = clean_client.post(
        "/upload-pyq",
        files={"file": ("paper.pdf", b"%PDF-1.4\nhello", "application/pdf")},
        data={"subject": "OS", "paper_year": "2024", "exam_type": "midsem", "college": "BPHC"},
    )
    assert resp.status_code == 200
    assert captured["uploaded_as"] == "admin"
