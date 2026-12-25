"""Keep exception text out of server logs.

An exception's message can carry what it was handed: a Postgres error quotes
the failing row, a pydantic error quotes the input, an HTTP error can quote a
request. In Nova that may be chat text, a token or a student's name. This
filter keeps the traceback (files, lines, code) and the exception's type, and
drops every message. Exceptions passed as %-style log arguments are replaced
by their type name too.

It cannot clean text already put into an f-string message: log
``type(e).__name__`` there instead of ``e``.

For local debugging, LOG_EXCEPTION_MESSAGES=1 (in the environment or .env)
leaves messages in. It is ignored when ENV=production.
"""

from __future__ import annotations

import logging
import os
import traceback
from types import TracebackType

from dotenv import dotenv_values, find_dotenv

from shared.http import _dotenv_disabled, is_production

HIDDEN = "(message hidden)"
DEFAULT_LOGGERS = ("", "uvicorn", "uvicorn.error", "uvicorn.access")
SHOW_MESSAGES_VAR = "LOG_EXCEPTION_MESSAGES"

logger = logging.getLogger(__name__)


def exception_messages_shown() -> bool:
    """True only when LOG_EXCEPTION_MESSAGES=1 and ENV is not production.

    Read from the process env, else from .env without loading it (like
    shared.http.is_production), so it works before .env is loaded."""
    value = os.getenv(SHOW_MESSAGES_VAR)
    if value is None and not _dotenv_disabled():
        value = dotenv_values(find_dotenv()).get(SHOW_MESSAGES_VAR)
    return (value or "").strip() == "1" and not is_production()


def _type_name(exc: BaseException) -> str:
    cls = type(exc)
    return cls.__qualname__ if cls.__module__ == "builtins" else f"{cls.__module__}.{cls.__qualname__}"


def safe_exception_text(
    exc_info: tuple[type[BaseException], BaseException, TracebackType | None] | tuple[None, None, None],
) -> str:
    """The traceback of ``exc_info`` and of each chained exception, with every message removed."""
    exc = exc_info[1]
    if exc is None:
        return ""
    chain: list[BaseException] = []
    seen: set[int] = set()
    current: BaseException | None = exc
    while current is not None and id(current) not in seen:
        seen.add(id(current))
        chain.append(current)
        current = current.__cause__ or (None if current.__suppress_context__ else current.__context__)
    parts: list[str] = []
    for i, link in enumerate(reversed(chain)):
        if i:
            parts.append("\nThe above exception led to the following one:\n\n")
        parts.append("Traceback (most recent call last):\n")
        parts.extend(traceback.format_tb(link.__traceback__))
        parts.append(f"{_type_name(link)}: {HIDDEN}\n")
    return "".join(parts).rstrip("\n")


def _scrub(value: object) -> object:
    return f"<{_type_name(value)}>" if isinstance(value, BaseException) else value


class RedactExceptionDetails(logging.Filter):
    """Handler filter: tracebacks without messages, exception arguments as type names."""

    def filter(self, record: logging.LogRecord) -> bool:
        if record.exc_info and record.exc_info[1] is not None:
            record.exc_text = safe_exception_text(record.exc_info)
        if isinstance(record.args, tuple):
            record.args = tuple(_scrub(a) for a in record.args)
        elif isinstance(record.args, dict):
            record.args = {k: _scrub(v) for k, v in record.args.items()}
        return True


def install_log_redaction(logger_names: tuple[str, ...] = DEFAULT_LOGGERS) -> bool:
    """Adds the filter to every handler of these loggers (once) and returns True. Call after
    logging is configured: uvicorn sets up its handlers before it imports the app.

    With LOG_EXCEPTION_MESSAGES=1 outside production it adds nothing, says so, and returns False."""
    if exception_messages_shown():
        logger.warning("%s=1: exception messages are shown in logs. For local debugging only.", SHOW_MESSAGES_VAR)
        return False
    for name in logger_names:
        for handler in logging.getLogger(name).handlers:
            if not any(isinstance(f, RedactExceptionDetails) for f in handler.filters):
                handler.addFilter(RedactExceptionDetails())
    return True
