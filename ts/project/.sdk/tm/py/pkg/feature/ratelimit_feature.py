# ProjectName SDK ratelimit feature

from __future__ import annotations
import math
import threading
import time

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.origin import bare_of


# Client-side rate limiting via a token bucket. Each request consumes a
# token; when the bucket is empty the request waits until the bucket
# refills at `rate` tokens per second (with capacity `burst`, default:
# `rate`). This keeps the client under a server's published quota rather
# than discovering it via 429s. The clock (`now`) and the wait (`sleep`)
# are injectable so the accounting can be tested deterministically without
# wall-clock timing.
class ProjectNameRatelimitFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "ratelimit"
        self.active = True
        self.client = None
        self.options = {}
        self.tokens = 0
        self.last = 0
        self._lock = threading.Lock()

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}

        if self.options.get("active") is True:
            self.active = True
        else:
            self.active = False

        if not self.active:
            return

        rate = self.options.get("rate") or 5
        burst = rate if self.options.get("burst") is None else self.options.get("burst")
        self.tokens = burst
        self.last = self._now()

        utility = ctx.utility
        inner = utility.fetcher

        # A request to another origin is not the API's to pace.
        def ratelimit_fetcher(fctx, fullurl, fetchdef):
            if bare_of(fctx, fullurl, fetchdef) is None and self._acquire(fctx, fetchdef):
                return None, self._aborted(fctx)
            return inner(fctx, fullurl, fetchdef)

        utility.fetcher = ratelimit_fetcher

    def _acquire(self, ctx, fetchdef=None):
        rate = self.options.get("rate") or 5
        burst = rate if self.options.get("burst") is None else self.options.get("burst")

        # Refill, then reserve this call's token before any wait: a negative
        # count is the calls already queued, so overlapping calls pace in turn.
        with self._lock:
            now = self._now()
            elapsed = now - self.last
            self.last = now
            self.tokens = min(burst, self.tokens + (elapsed / 1000.0) * rate) - 1
            if self.tokens >= 0:
                return False
            wait_ms = int(math.ceil((-self.tokens / rate) * 1000))
            self._track(ctx, wait_ms)
        return self._sleep(wait_ms, fetchdef)

    def _now(self):
        now = self.options.get("now")
        if callable(now):
            return now()
        return time.time() * 1000

    def _sleep(self, ms, fetchdef=None):
        signal = fetchdef.get("signal") if isinstance(fetchdef, dict) else None
        return self._wait(ms, self.options.get("sleep"), signal)

    def _track(self, ctx, wait_ms):
        client = self.client
        track = getattr(client, "_ratelimit", None)
        if track is None:
            track = {"throttled": 0, "waitMs": 0}
            client._ratelimit = track
        track["throttled"] += 1
        track["waitMs"] += wait_ms
