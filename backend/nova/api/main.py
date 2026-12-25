import logging
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware

from shared.http import cors_kwargs, docs_kwargs, global_exception_handler
from shared.log_redaction import install_log_redaction
from shared.request_timing import RequestTimingMiddleware
from nova.api.deps import require_same_user
from nova.api.routers import chat, facts, forecast, health, level_check, proposals, reasoning, study_plan, subjects
from nova.api.startup import require_env

logging.basicConfig(level=logging.WARNING)
# Error logs keep tracebacks but never exception text, which can hold chat text, tokens or names.
install_log_redaction()

# Run ONE process (one uvicorn worker, one instance): chat sessions, plan locks
# and rate limits live in this process's memory (see nova/api/sessions.py).


@asynccontextmanager
async def lifespan(_app: FastAPI) -> AsyncIterator[None]:
    require_env()  # fail at startup, naming any missing variable
    yield


app = FastAPI(title="Nova API", lifespan=lifespan, **docs_kwargs())

app.add_exception_handler(Exception, global_exception_handler)
app.add_middleware(CORSMiddleware, **cors_kwargs())
# One timing line per chat request: step names and durations only (shared/request_timing.py).
app.add_middleware(RequestTimingMiddleware)

# Health stays public. Every router below carries {user_id} paths, so the
# ownership dependency is applied once here (a route-walk test enforces it).
_owned = [Depends(require_same_user)]
app.include_router(health.router)
app.include_router(chat.router, dependencies=_owned)
app.include_router(facts.router, dependencies=_owned)
app.include_router(reasoning.router, dependencies=_owned)
app.include_router(subjects.router, dependencies=_owned)
app.include_router(proposals.router, dependencies=_owned)
app.include_router(study_plan.router, dependencies=_owned)
app.include_router(forecast.router, dependencies=_owned)
app.include_router(level_check.router, dependencies=_owned)
