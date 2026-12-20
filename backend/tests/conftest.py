"""Test-wide setup: clean auth state between tests."""

import pytest


@pytest.fixture(autouse=True)
def _reset_auth_state():
    from shared.auth import clear_auth_caches, rate_limiter

    clear_auth_caches()
    rate_limiter.clear()
    yield
    clear_auth_caches()
    rate_limiter.clear()
