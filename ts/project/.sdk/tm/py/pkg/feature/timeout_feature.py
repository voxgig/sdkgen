# ProjectName SDK timeout feature

from __future__ import annotations
import threading
import time

from projectname_sdk.core.control import signal_set
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.result_body import read_ahead
from projectname_sdk.utility.transfer import cancel_body, transfer_of


# The signal of a request under a deadline, set with the caller's or past it, which a
# retry beneath ends at.
class _Deadline:
    def __init__(self, end, signal):
        self.end = end
        self.signal = signal

    def is_set(self):
        return self.end <= time.monotonic() or signal_set(self.signal)

    def wait(self, timeout=None):
        end = self.end if timeout is None else min(self.end, time.monotonic() + timeout)
        while not self.is_set() and time.monotonic() < end:
            time.sleep(min(0.01, max(0.0, end - time.monotonic())))
        return self.is_set()


# Per-request timeout. Wraps the active transport with a deadline of `ms`
# milliseconds (default 30000; <= 0 disables), the answer's body included.
# The transport is synchronous in Python, so the fetch definition carries a
# `timeout` in seconds, and a `deadline` that the SDK's own transports hold
# every read to. An attempt that ends past it is a `timeout` error.
class ProjectNameTimeoutFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "timeout"
        self.active = True
        self.client = None
        self.options = {}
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

        utility = ctx.utility
        inner = utility.fetcher

        def timeout_fetcher(fctx, fullurl, fetchdef):
            return self._with_timeout(fctx, fullurl, fetchdef, inner)

        utility.fetcher = timeout_fetcher

    def _with_timeout(self, ctx, url, fetchdef, inner):
        ms = 30000 if self.options.get("ms") is None else self.options.get("ms")
        # A file transfer is timed by the core fetcher's connect and idle limits.
        if ms <= 0 or transfer_of(ctx, fetchdef) is not None:
            return inner(ctx, url, fetchdef)

        # Annotate the fetch definition so a real transport can cancel the
        # request itself (Python-idiomatic analog of an abort signal).
        fetchdef = dict(fetchdef) if isinstance(fetchdef, dict) else {}
        fetchdef["timeout"] = ms / 1000.0

        start = self._now()
        fetchdef["deadline"] = time.monotonic() + fetchdef["timeout"]
        fetchdef["signal"] = _Deadline(fetchdef["deadline"], fetchdef.get("signal"))

        def late():
            return self._now() - start > ms

        res, err = inner(ctx, url, fetchdef)
        if err is None:
            res = read_ahead(ctx, res, late)

        if late():
            self._track(ctx, ms)
            cancel_body(res)
            return None, ctx.make_error("timeout",
                "Request exceeded timeout of " + str(ms) + "ms")

        return res, err

    def _now(self):
        now = self.options.get("now")
        if callable(now):
            return now()
        return time.monotonic() * 1000

    def _track(self, ctx, ms):
        client = self.client
        with self._lock:
            track = getattr(client, "_timeout", None)
            if track is None:
                track = {"count": 0, "ms": ms}
                client._timeout = track
            track["count"] += 1
