"""Small shared cache for reference data from third-party providers.

What belongs here: answers that are the SAME for every user and rarely change
(city name -> IATA code, exchange rates, route prices). Never store anything
user-specific, any credential, or anything that authorizes a request; keys
carry no user id, so an entry is by design visible to every account.

Storage: Redis when ``REDIS_URL`` is configured (the same client the rate
limiter uses, so all workers share entries), plus a bounded per-process store.
Redis is optional: on any error it is skipped for ``RETRY_SECONDS`` and the
per-process store keeps working. A cache problem never fails a request.

Every entry has a TTL. Values must be JSON-serializable.
"""

import hashlib
import json
import logging
import threading
import time
from collections import OrderedDict

logger = logging.getLogger(__name__)

PREFIX = "tripora:cache:v1:"
RETRY_SECONDS = 30
MAX_LOCAL_ENTRIES = 512
MAX_VALUE_BYTES = 64 * 1024


class Cache:

    def __init__(self):
        self._lock = threading.Lock()
        self._local = OrderedDict()  # key -> (expires_at, json text)
        self._redis = None
        self._redis_down_until = 0.0

    def use_redis(self, client):
        """Share entries through ``client`` (None = per-process only)."""
        self._redis = client
        self._redis_down_until = 0.0

    @staticmethod
    def key(namespace, *parts):
        """Build a key. Parts are hashed: they can be free user input."""
        digest = hashlib.sha256(
            json.dumps([str(part) for part in parts]).encode("utf-8")
        ).hexdigest()
        return "{}{}:{}".format(PREFIX, namespace, digest)

    def get(self, key):
        """Return the cached value, or None on a miss."""
        now = time.time()
        with self._lock:
            entry = self._local.get(key)
            if entry is not None:
                if entry[0] > now:
                    self._local.move_to_end(key)
                    return json.loads(entry[1])
                del self._local[key]

        def read(client):
            pipe = client.pipeline(transaction=False)
            pipe.get(key)
            pipe.pttl(key)
            return pipe.execute()

        result = self._redis_call(read)
        if not result or result[0] is None or result[1] <= 0:
            return None
        try:
            raw = result[0]
            text = raw.decode("utf-8") if isinstance(raw, bytes) else raw
            value = json.loads(text)
        except ValueError:
            return None
        # Keep the remaining Redis TTL, so a local copy never outlives it.
        self._store_local(key, text, now + result[1] / 1000.0)
        return value

    def set(self, key, value, ttl_seconds):
        """Store ``value`` for ``ttl_seconds``."""
        text = json.dumps(value)
        if len(text) > MAX_VALUE_BYTES:
            return
        self._store_local(key, text, time.time() + ttl_seconds)
        self._redis_call(
            lambda client: client.set(key, text, ex=int(ttl_seconds))
        )

    def clear_local(self):
        """Drop this process's entries (tests)."""
        with self._lock:
            self._local.clear()

    def _store_local(self, key, text, expires_at):
        with self._lock:
            self._local[key] = (expires_at, text)
            self._local.move_to_end(key)
            while len(self._local) > MAX_LOCAL_ENTRIES:
                self._local.popitem(last=False)

    def _redis_call(self, operation):
        client = self._redis
        if client is None or time.time() < self._redis_down_until:
            return None
        try:
            return operation(client)
        except Exception as error:  # noqa: BLE001 - cache is best-effort
            self._redis_down_until = time.time() + RETRY_SECONDS
            logger.warning(
                "Shared cache unavailable (%s); using per-process cache.",
                type(error).__name__,
            )
            return None


cache = Cache()
