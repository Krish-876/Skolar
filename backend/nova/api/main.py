import logging

from fastapi import Depends, FastAPI
from fastapi.middleware.cors import CORSMiddleware

from shared.http import cors_kwargs, docs_kwargs, global_exception_handler
from nova.api.deps import require_same_user
from nova.api.routers import chat, facts, health, proposals, reasoning, study_plan, subjects

logging.basicConfig(level=logging.WARNING)

app = FastAPI(title="Nova API", **docs_kwargs())

app.add_exception_handler(Exception, global_exception_handler)
app.add_middleware(CORSMiddleware, **cors_kwargs())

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
