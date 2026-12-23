"""Shared fixtures for the backend unit tests."""

import pytest


@pytest.fixture(autouse=True)
def empty_reference_cache():
    """Start every test with an empty provider cache (services/cache.py)."""
    from services.cache import cache

    cache.use_redis(None)
    cache.clear_local()
    yield
    cache.clear_local()
