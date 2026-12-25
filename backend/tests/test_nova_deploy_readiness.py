"""Nova is ready to run on a host: startup check, /health, log redaction, proxy safety, image files."""

import io
import logging
import re
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from fastapi.testclient import TestClient

import nova.api.main as nova_app
import nova.api.startup as startup
import shared.auth as auth
from nova.api.deps import get_supabase_and_groq
import shared.http as http
import shared.log_redaction as log_redaction
from shared.log_redaction import (
    HIDDEN,
    RedactExceptionDetails,
    install_log_redaction,
    safe_exception_text,
)
from shared.rate_limiting import SlidingWindowRateLimiter

BACKEND = Path(__file__).resolve().parent.parent
REPO = BACKEND.parent
DUMMY = {
    "SUPABASE_URL": "http://dummy-supabase.invalid",
    "SUPABASE_KEY": "dummy-supabase-key-value",
    "GROQ_API_KEY": "dummy-groq-key-value",
}


@pytest.fixture
def env(monkeypatch):
    """No .env is read; the required variables start unset."""
    monkeypatch.setattr(startup, "load_dotenv", lambda *a, **k: False)
    for name in (*startup.REQUIRED_ENV_VARS, "GROQ_API_KEY_2"):
        monkeypatch.delenv(name, raising=False)
    return monkeypatch


# --- startup check ------------------------------------------------------------


def test_missing_env_vars_lists_unset_and_blank_names_in_order():
    assert startup.missing_env_vars({"SUPABASE_KEY": "x", "GROQ_API_KEY": "  "}) == ["SUPABASE_URL", "GROQ_API_KEY"]
    assert startup.missing_env_vars(DUMMY) == []


def test_startup_fails_naming_missing_variables_but_no_values(env, caplog):
    env.setenv("SUPABASE_URL", DUMMY["SUPABASE_URL"])
    with caplog.at_level(logging.CRITICAL, logger="nova.api.startup"):
        with pytest.raises(startup.MissingConfigError) as err:
            with TestClient(nova_app.app):
                pass
    message = str(err.value)
    assert "SUPABASE_KEY" in message and "GROQ_API_KEY" in message
    assert "SUPABASE_URL" not in message  # it is set
    assert DUMMY["SUPABASE_URL"] not in message
    assert "SUPABASE_KEY, GROQ_API_KEY" in caplog.text  # visible in the logs, not only in the exception


def test_startup_succeeds_with_every_required_variable(env):
    for name, value in DUMMY.items():
        env.setenv(name, value)
    with TestClient(nova_app.app) as client:
        assert client.get("/health").status_code == 200


# --- /health --------------------------------------------------------------------


def test_health_is_public_and_shows_no_values(env):
    for name, value in DUMMY.items():
        env.setenv(name, value)
    resp = TestClient(nova_app.app).get("/health")
    assert resp.status_code == 200
    assert resp.json() == {"status": "ok", "supabase": True, "groq": True, "groq_backup": False}
    for value in DUMMY.values():
        assert value not in resp.text


def test_health_builds_no_client(env, monkeypatch):
    for name, value in DUMMY.items():
        env.setenv(name, value)

    def boom(*a, **k):
        raise AssertionError("health must not build clients or call the network")

    monkeypatch.setattr("nova.services.clients.get_clients", boom)
    monkeypatch.setattr("supabase.create_client", boom)
    assert TestClient(nova_app.app).get("/health").json()["status"] == "ok"


def test_health_says_degraded_without_groq(env):
    env.setenv("SUPABASE_URL", DUMMY["SUPABASE_URL"])
    env.setenv("SUPABASE_KEY", DUMMY["SUPABASE_KEY"])
    body = TestClient(nova_app.app).get("/health").json()
    assert body["status"] == "degraded" and body["groq"] is False


# --- logs never carry exception text --------------------------------------------


# Values come from variables: a traceback shows source lines, so a literal would appear as code.
_CHAT_TEXT = "student Asha Rao said: my secret question"
_ROW = "Failing row contains (token-abc123)"


def _raise_chained():
    try:
        raise ValueError(_CHAT_TEXT)
    except ValueError as inner:
        raise RuntimeError(_ROW) from inner


def _log_to_string(logger_name: str, emit) -> str:
    stream = __import__("io").StringIO()
    handler = logging.StreamHandler(stream)
    handler.addFilter(RedactExceptionDetails())
    log = logging.getLogger(logger_name)
    log.addHandler(handler)
    log.propagate = False
    try:
        emit(log)
    finally:
        log.removeHandler(handler)
        log.propagate = True
    return stream.getvalue()


def test_exception_messages_are_hidden_but_traceback_kept():
    try:
        _raise_chained()
    except RuntimeError:
        import sys

        text = safe_exception_text(sys.exc_info())
    assert "Asha" not in text and "token-abc123" not in text and "secret" not in text
    assert f"ValueError: {HIDDEN}" in text and f"RuntimeError: {HIDDEN}" in text
    assert "_raise_chained" in text  # frames stay, so errors can still be found


def test_logger_exception_and_exception_args_are_redacted():
    def emit(log):
        try:
            _raise_chained()
        except RuntimeError as e:
            log.exception("Chat failed")
            log.error("Failed to log pass: %s", e)  # the pattern still in routers/reasoning.py

    out = _log_to_string("test.redaction", emit)
    assert "Asha" not in out and "token-abc123" not in out
    assert "Chat failed" in out and "Failed to log pass: <RuntimeError>" in out


@pytest.fixture
def no_dotenv(monkeypatch):
    """Only the process env counts: a developer's .env cannot change these tests."""
    monkeypatch.setenv("PYTHON_DOTENV_DISABLED", "1")
    monkeypatch.delenv(log_redaction.SHOW_MESSAGES_VAR, raising=False)
    monkeypatch.delenv("ENV", raising=False)
    return monkeypatch


def _fresh_logger(name: str) -> logging.Handler:
    handler = logging.StreamHandler(io.StringIO())
    log = logging.getLogger(name)
    log.handlers = [handler]
    return handler


def test_app_import_installs_redaction_on_root_handlers(no_dotenv):
    assert install_log_redaction() is True  # idempotent
    root_handlers = logging.getLogger().handlers
    assert root_handlers
    for handler in root_handlers:
        assert sum(isinstance(f, RedactExceptionDetails) for f in handler.filters) == 1


def test_nova_logs_no_exception_text_in_f_strings():
    """f-string messages bypass the filter: Nova code must log type(e).__name__ instead."""
    pattern = re.compile(r"logg(?:er|ing)\.\w+\(\s*f[\"'][^\"']*\{e(?:_\w+)?\}")
    offenders = [
        str(p.relative_to(BACKEND))
        for root in ("nova/api", "nova/services", "shared")
        for p in (BACKEND / root).rglob("*.py")
        if pattern.search(p.read_text(encoding="utf-8"))
    ]
    assert offenders == []


# --- LOG_EXCEPTION_MESSAGES=1: opt-in for local debugging --------------------------


def test_messages_stay_hidden_by_default(no_dotenv):
    assert log_redaction.exception_messages_shown() is False
    handler = _fresh_logger("test.optin.default")
    assert install_log_redaction(("test.optin.default",)) is True
    assert any(isinstance(f, RedactExceptionDetails) for f in handler.filters)


def test_opt_in_shows_messages_locally(no_dotenv, caplog):
    no_dotenv.setenv("LOG_EXCEPTION_MESSAGES", "1")
    handler = _fresh_logger("test.optin.on")
    with caplog.at_level(logging.WARNING, logger="shared.log_redaction"):
        assert install_log_redaction(("test.optin.on",)) is False
    assert handler.filters == []
    assert "LOG_EXCEPTION_MESSAGES=1" in caplog.text  # never silent

    def emit(log):
        try:
            _raise_chained()
        except RuntimeError:
            log.exception("Chat failed")

    stream = io.StringIO()
    plain = logging.StreamHandler(stream)
    log = logging.getLogger("test.optin.output")
    log.handlers, log.propagate = [plain], False
    emit(log)
    assert _ROW in stream.getvalue()  # without the filter the message is there


@pytest.mark.parametrize("env_value", ["production", " Production "])
def test_opt_in_is_ignored_in_production(no_dotenv, env_value):
    no_dotenv.setenv("LOG_EXCEPTION_MESSAGES", "1")
    no_dotenv.setenv("ENV", env_value)
    assert log_redaction.exception_messages_shown() is False
    handler = _fresh_logger("test.optin.prod")
    assert install_log_redaction(("test.optin.prod",)) is True
    assert any(isinstance(f, RedactExceptionDetails) for f in handler.filters)


@pytest.mark.parametrize("value", ["0", "true", "yes", "", " 2 "])
def test_only_exactly_1_opts_in(no_dotenv, value):
    no_dotenv.setenv("LOG_EXCEPTION_MESSAGES", value)
    assert log_redaction.exception_messages_shown() is False


def test_opt_in_can_live_in_local_dotenv(monkeypatch, tmp_path):
    monkeypatch.delenv("PYTHON_DOTENV_DISABLED", raising=False)
    monkeypatch.delenv("LOG_EXCEPTION_MESSAGES", raising=False)
    monkeypatch.delenv("ENV", raising=False)
    dotenv = tmp_path / ".env"
    monkeypatch.setattr(log_redaction, "find_dotenv", lambda: str(dotenv))
    monkeypatch.setattr(http, "find_dotenv", lambda: str(dotenv))

    dotenv.write_text("LOG_EXCEPTION_MESSAGES=1\n", encoding="utf-8")
    assert log_redaction.exception_messages_shown() is True

    dotenv.write_text("LOG_EXCEPTION_MESSAGES=1\nENV=production\n", encoding="utf-8")
    assert log_redaction.exception_messages_shown() is False


def test_the_image_never_opts_in():
    assert "LOG_EXCEPTION_MESSAGES" not in _dockerfile()


# --- safe behind a host's proxy ---------------------------------------------------


@pytest.fixture
def authed(monkeypatch):
    fs = MagicMock()
    fs.auth.get_user.side_effect = lambda t: SimpleNamespace(user=SimpleNamespace(id="user-a"))
    monkeypatch.setattr(auth, "get_auth_client", lambda: fs)
    nova_app.app.dependency_overrides[get_supabase_and_groq] = lambda: (MagicMock(), MagicMock(), None)
    yield TestClient(nova_app.app, raise_server_exceptions=False)
    nova_app.app.dependency_overrides.clear()


def test_rate_limit_follows_the_user_not_the_proxy_address(authed, monkeypatch):
    """Behind a proxy every request can share one address, or a client can send any
    X-Forwarded-For; the Nova limit is keyed on the verified user id, so neither matters."""
    monkeypatch.setattr(auth, "rate_limiter", SlidingWindowRateLimiter({"nova": (1, 60.0)}))
    h = {"Authorization": "Bearer tok"}
    authed.post("/chat/user-a", json={"question": "hi"}, headers={**h, "X-Forwarded-For": "10.0.0.1"})
    resp = authed.post("/chat/user-a", json={"question": "hi"}, headers={**h, "X-Forwarded-For": "10.0.0.2"})
    assert resp.status_code == 429


def test_unknown_origin_gets_no_cors_grant(authed):
    resp = authed.options(
        "/health",
        headers={"Origin": "https://evil.example", "Access-Control-Request-Method": "GET"},
    )
    assert "access-control-allow-origin" not in {k.lower() for k in resp.headers}


# --- image files ------------------------------------------------------------------


def _dockerfile() -> str:
    return (BACKEND / "nova" / "Dockerfile").read_text(encoding="utf-8")


def test_dockerfile_runs_one_non_root_worker_on_port():
    text = _dockerfile()
    assert re.search(r"^USER (?!root|0\b)\S+", text, re.M)
    assert "PORT=8080" in text and "${PORT:-8080}" in text
    assert "--workers 1" in text
    assert "nova.api.main:app" in text
    assert "nova/requirements.txt" in text
    assert "ONE PROCESS" in text
    assert "ENV=production" in text  # API docs off
    assert "PYTHON_DOTENV_DISABLED=1" in text


def test_dockerfile_copies_only_code_and_never_secrets_or_tests():
    copies = [line for line in _dockerfile().splitlines() if line.startswith("COPY")]
    assert copies
    for line in copies:
        assert ".env" not in line and "tests" not in line and line.split()[1] != "."


def test_dockerignore_keeps_env_and_tests_out():
    rules = [r.strip() for r in (BACKEND / ".dockerignore").read_text(encoding="utf-8").splitlines()]
    assert rules[rules.index("*") + 1 :][:2] == ["!nova/", "!shared/"]
    for rule in ("**/.env", "**/.env.*", "**/tests/", "**/test_*.py"):
        assert rule in rules


def test_nova_requirements_include_the_server():
    reqs = (BACKEND / "nova" / "requirements.txt").read_text(encoding="utf-8")
    assert re.search(r"^uvicorn==", reqs, re.M)


def test_deploy_doc_names_variables_and_the_one_process_rule():
    doc = (REPO / "DEPLOY.md").read_text(encoding="utf-8")
    for name in (*startup.REQUIRED_ENV_VARS, "API_BASE_URL", "PYQ_API_BASE_URL"):
        assert name in doc
    assert "one process" in doc.lower()
    assert "rollback" in doc.lower()


def test_deploy_doc_covers_logging_opt_in_and_groq_plan():
    doc = (REPO / "DEPLOY.md").read_text(encoding="utf-8")
    assert "LOG_EXCEPTION_MESSAGES" in doc
    assert "100 requests a day" in doc
    assert "paid plan" in doc
    assert "same organization" in doc
