"""Startup check: Nova refuses to start without the settings every request needs.

The error names each missing variable and never prints a value."""

from __future__ import annotations

import logging
import os
from collections.abc import Mapping

from dotenv import load_dotenv

logger = logging.getLogger(__name__)

REQUIRED_ENV_VARS = ("SUPABASE_URL", "SUPABASE_KEY", "GROQ_API_KEY")


class MissingConfigError(RuntimeError):
    pass


def missing_env_vars(environ: Mapping[str, str] | None = None) -> list[str]:
    """Required variables that are unset or blank, in REQUIRED_ENV_VARS order."""
    env = os.environ if environ is None else environ
    return [name for name in REQUIRED_ENV_VARS if not (env.get(name) or "").strip()]


def require_env() -> None:
    """Raises MissingConfigError naming every missing variable.

    Loads .env first for local runs (variables already set win). The image has
    no .env and sets PYTHON_DOTENV_DISABLED, so there only the real environment counts."""
    load_dotenv()
    missing = missing_env_vars()
    if missing:
        message = "Nova API cannot start. Missing required environment variable(s): " + ", ".join(missing)
        # Logged as a plain message: exception text is hidden from the logs (shared.log_redaction).
        logger.critical(message)
        raise MissingConfigError(message)
