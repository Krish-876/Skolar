"""SlidingWindowRateLimiter evicts inactive keys without resetting active quotas."""

from shared.rate_limiting import SlidingWindowRateLimiter


def test_inactive_keys_are_evicted_active_quota_kept():
    now = [0.0]
    lim = SlidingWindowRateLimiter({"g": (2, 60.0)}, clock=lambda: now[0])
    for i in range(50):
        lim.check(f"old-{i}", "g")
    now[0] = 50.0
    assert lim.check("active", "g").allowed
    assert lim.check("active", "g").allowed

    now[0] = 61.0  # old keys idle > window; sweep runs on this call
    assert not lim.check("active", "g").allowed  # active quota NOT reset
    assert set(k[1] for k in lim._events) == {"active"}


def test_evicted_key_starts_fresh():
    now = [0.0]
    lim = SlidingWindowRateLimiter({"g": (1, 10.0)}, clock=lambda: now[0])
    assert lim.check("a", "g").allowed
    assert not lim.check("a", "g").allowed
    now[0] = 100.0
    assert lim.check("a", "g").allowed
