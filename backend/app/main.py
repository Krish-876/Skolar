import logging
import os
from typing import Any, Dict, List

from dotenv import load_dotenv
from fastapi import Depends, FastAPI, HTTPException, Request, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from app.dependencies import supabase
from shared.auth import check_rate_limit, rate_limit, require_roles
from shared.http import cors_kwargs, docs_kwargs, global_exception_handler

load_dotenv()

logger = logging.getLogger(__name__)

app = FastAPI(title="Skolar Backend API", **docs_kwargs())
app.add_exception_handler(Exception, global_exception_handler)

_BYPASS_PATHS = {"/health", "/docs", "/openapi.json", "/redoc"}
_LOCAL_HOSTS = {"localhost", "127.0.0.1", "::1"}


def https_required() -> bool:
    """REQUIRE_HTTPS=true/false; defaults to true when ENV=production."""
    raw = os.getenv("REQUIRE_HTTPS")
    if raw is not None and raw.strip():
        return raw.strip().lower() in {"1", "true", "yes", "on"}
    return os.getenv("ENV", "").strip().lower() == "production"


@app.middleware("http")
async def security_gatekeeper_middleware(request: Request, call_next):
    """Transport gate + coarse per-IP rate limit. Authentication is NOT done
    here; it is enforced by route dependencies (shared.auth).

    The HTTPS check trusts only ``request.url.scheme``. Behind a reverse proxy
    run uvicorn with ``--proxy-headers`` and ``FORWARDED_ALLOW_IPS=<proxy ip>``
    so uvicorn honors X-Forwarded-Proto/-For from that proxy only; this code
    never reads X-Forwarded-Proto itself, so it can't be spoofed by clients.
    """
    if request.method == "OPTIONS" or request.url.path in _BYPASS_PATHS:
        return await call_next(request)

    try:
        client_host = request.client.host if request.client else "unknown-client"

        if https_required() and request.url.scheme.lower() != "https" and client_host not in _LOCAL_HOSTS:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Insecure transport protocol. HTTPS is strictly required.",
            )

        check_rate_limit(f"ip:{client_host}", "general")
    except HTTPException as exc:
        return JSONResponse(status_code=exc.status_code, content={"detail": exc.detail}, headers=exc.headers)

    return await call_next(request)


# Keep CORS outermost so responses rejected by the gatekeeper still carry CORS
# headers for browser clients.
app.add_middleware(CORSMiddleware, **cors_kwargs())


@app.get("/health")
def health_check():
    """Liveness probe endpoint."""
    return {"status": "ok"}


@app.get("/me")
def get_current_user_profile(profile: dict = Depends(require_roles("student", "admin", "super_admin"))):
    """Returns the caller's profile (role read from public.users)."""
    return {
        "user_id": profile["id"],
        "role": profile["role"],
        "college": profile["college"],
        "campus_id": profile["campus_id"],
    }


class TriggerCheckResponse(BaseModel):
    trigger_needed: bool
    triggers: List[Dict[str, Any]]


@app.post("/nova/trigger/check", response_model=TriggerCheckResponse)
def check_nova_trigger(
    profile: dict = Depends(require_roles("student", "admin", "super_admin")),
    _limited: str = Depends(rate_limit("nova")),
):
    """Synchronous route; the Supabase RPC call is blocking."""
    try:
        db_response = supabase.rpc("get_nova_triggers", {"p_user_id": profile["id"]}).execute()
        rows = db_response.data or []
        return TriggerCheckResponse(trigger_needed=bool(rows), triggers=rows)
    except HTTPException:
        raise
    except Exception:
        logger.exception("Failed to check Nova triggers.")
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to check Nova triggers.",
        ) from None
