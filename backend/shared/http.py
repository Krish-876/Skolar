"""Small HTTP helpers shared by app and nova: CORS origins and safe 500s."""

from __future__ import annotations

import logging
import os
import uuid

from dotenv import dotenv_values, find_dotenv
from fastapi import HTTPException, Request
from fastapi.responses import JSONResponse

logger = logging.getLogger(__name__)

DEFAULT_ALLOWED_ORIGINS = (
    "http://localhost",
    "http://localhost:3000",
    "http://localhost:5173",
    "http://localhost:8080",
    "http://127.0.0.1",
    "http://127.0.0.1:3000",
    "http://127.0.0.1:5173",
    "http://127.0.0.1:8080",
)

GENERIC_ERROR = "An internal server error occurred."


def allowed_origins() -> list[str]:
    """ALLOWED_ORIGINS (comma separated); defaults to localhost origins."""
    raw = os.getenv("ALLOWED_ORIGINS", "")
    origins = [o.strip() for o in raw.split(",") if o.strip()]
    return origins or list(DEFAULT_ALLOWED_ORIGINS)


def cors_kwargs() -> dict:
    """CORSMiddleware kwargs. Credentials are never combined with a wildcard."""
    origins = allowed_origins()
    return {
        "allow_origins": origins,
        "allow_credentials": "*" not in origins,
        "allow_methods": ["*"],
        "allow_headers": ["*"],
    }


def _dotenv_disabled() -> bool:
    """PYTHON_DOTENV_DISABLED, read the way python-dotenv reads it."""
    return os.getenv("PYTHON_DOTENV_DISABLED", "").casefold() in {"1", "true", "t", "yes", "y"}


def is_production() -> bool:
    """True when ENV=production, from the process env or else from .env.

    Reads .env without loading it into os.environ, so calling this at import
    time changes no other setting."""
    env = os.getenv("ENV")
    if env is None and not _dotenv_disabled():
        env = dotenv_values(find_dotenv()).get("ENV")
    return (env or "").strip().lower() == "production"


def docs_kwargs() -> dict:
    """FastAPI kwargs that turn off /docs, /redoc and /openapi.json in production."""
    if is_production():
        return {"docs_url": None, "redoc_url": None, "openapi_url": None}
    return {}


def request_id_for(request: Request | None = None) -> str:
    rid = getattr(getattr(request, "state", None), "request_id", None) if request else None
    return rid or uuid.uuid4().hex


def server_error(logger_: logging.Logger, message: str = "Unable to process the request.") -> HTTPException:
    """Log the active exception server-side; return a generic 500 with a request id.

    Call from inside an ``except`` block."""
    rid = uuid.uuid4().hex
    logger_.exception("%s (request id %s)", message, rid)
    return HTTPException(
        status_code=500,
        detail=f"{message} (request id: {rid})",
        headers={"X-Request-ID": rid},
    )


async def global_exception_handler(request: Request, exc: Exception) -> JSONResponse:
    rid = request_id_for(request)
    logger.error(
        "Unhandled exception on %s %s (request id %s)",
        request.method,
        request.url.path,
        rid,
        exc_info=(type(exc), exc, exc.__traceback__),
    )
    return JSONResponse(
        status_code=500,
        content={"detail": GENERIC_ERROR, "request_id": rid},
        headers={"X-Request-ID": rid},
    )
