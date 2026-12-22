"""/docs, /redoc and /openapi.json are served locally and off in production."""

import runpy

import pytest
from fastapi.testclient import TestClient

from shared import http

APPS = ["app.main", "nova.api.main", "pyq.rag.main"]

# runpy warns that the module is already imported; running a second copy is the point.
pytestmark = pytest.mark.filterwarnings("ignore:.*found in sys.modules:RuntimeWarning")
DOC_PATHS = ["/docs", "/redoc", "/openapi.json"]


def _client(module: str) -> TestClient:
    # A fresh copy of the module, so ENV is re-read and sys.modules (and the
    # app objects other tests hold) stay untouched.
    return TestClient(runpy.run_module(module)["app"])


@pytest.fixture(autouse=True)
def _supabase_placeholders(monkeypatch):
    # app.dependencies builds a client at import and needs these to exist.
    monkeypatch.setenv("SUPABASE_URL", "http://localhost:54321")
    monkeypatch.setenv("SUPABASE_KEY", "header.payload.signature")


@pytest.mark.parametrize("module", APPS)
@pytest.mark.parametrize("env", ["production", " Production "])
def test_docs_off_in_production(monkeypatch, module, env):
    monkeypatch.setenv("ENV", env)
    monkeypatch.setenv("REQUIRE_HTTPS", "false")
    client = _client(module)
    for path in DOC_PATHS:
        assert client.get(path).status_code == 404, path


@pytest.mark.parametrize("module", APPS)
@pytest.mark.parametrize("env", ["development", ""])
def test_docs_on_locally(monkeypatch, module, env):
    monkeypatch.setenv("ENV", env)
    client = _client(module)
    for path in DOC_PATHS:
        assert client.get(path).status_code == 200, path


def _use_dotenv(monkeypatch, path: str):
    """Point the production check at `path` ("" means no .env file exists)."""
    monkeypatch.delenv("PYTHON_DOTENV_DISABLED", raising=False)  # CI sets it
    monkeypatch.setattr(http, "find_dotenv", lambda: path)
    # Keep the apps from loading a developer's real .env into the test run.
    monkeypatch.setattr("dotenv.load_dotenv", lambda *args, **kwargs: False)
    monkeypatch.setenv("REQUIRE_HTTPS", "false")


def _write_dotenv(tmp_path, env: str) -> str:
    path = tmp_path / ".env"
    path.write_text(f"ENV={env}\n", encoding="utf-8")
    return str(path)


def _statuses(module: str) -> list[int]:
    client = _client(module)
    return [client.get(path).status_code for path in DOC_PATHS]


@pytest.mark.parametrize("module", APPS)
def test_env_var_production_without_dotenv_file(monkeypatch, module):
    _use_dotenv(monkeypatch, "")
    monkeypatch.setenv("ENV", "production")
    assert _statuses(module) == [404, 404, 404]


@pytest.mark.parametrize("module", APPS)
@pytest.mark.parametrize(
    ("env_var", "file_value", "expected"),
    [("production", "development", 404), ("development", "production", 200)],
)
def test_env_var_wins_over_dotenv_file(monkeypatch, tmp_path, module, env_var, file_value, expected):
    _use_dotenv(monkeypatch, _write_dotenv(tmp_path, file_value))
    monkeypatch.setenv("ENV", env_var)
    assert _statuses(module) == [expected] * 3


@pytest.mark.parametrize("module", APPS)
def test_dotenv_file_applies_when_env_var_unset(monkeypatch, tmp_path, module):
    _use_dotenv(monkeypatch, _write_dotenv(tmp_path, "production"))
    monkeypatch.delenv("ENV", raising=False)
    assert _statuses(module) == [404, 404, 404]


@pytest.mark.parametrize("value", ["1", "true", "t", "yes", "y", "TRUE", "Yes"])
def test_dotenv_disabled_values_skip_the_file(monkeypatch, tmp_path, value):
    _use_dotenv(monkeypatch, _write_dotenv(tmp_path, "production"))
    monkeypatch.delenv("ENV", raising=False)
    monkeypatch.setenv("PYTHON_DOTENV_DISABLED", value)
    assert not http.is_production()


@pytest.mark.parametrize("value", ["", "0", "false", "no", "n", "off", "on", " 1"])
def test_other_values_leave_dotenv_enabled(monkeypatch, tmp_path, value):
    _use_dotenv(monkeypatch, _write_dotenv(tmp_path, "production"))
    monkeypatch.delenv("ENV", raising=False)
    monkeypatch.setenv("PYTHON_DOTENV_DISABLED", value)
    assert http.is_production()
