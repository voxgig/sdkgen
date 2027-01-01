# ProjectName SDK metrics feature

from __future__ import annotations
import copy
import threading
import time

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.transfer import transfer_moved
from projectname_sdk.utility.op_key import op_file_key


# Statistics capture. Records per-operation counters and latency for every
# call: totals plus a breakdown keyed by `<entity>.<op>`, or
# `<entity>.<op>:<action>` for a custom action. Timing starts at
# endpoint resolution (PrePoint) and stops when the call returns (PreDone)
# or fails (PreUnexpected). Aggregates live on `client._metrics`. The clock
# is injectable (`now`) for deterministic tests.
class ProjectNameMetricsFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "metrics"
        self.active = True
        self.client = None
        self.options = {}
        # The client._metrics record changes under the lock.
        self._lock = threading.Lock()

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options if isinstance(options, dict) else {}

        if self.options.get("active") is True:
            self.active = True
        else:
            self.active = False

        client = self.client
        if getattr(client, "_metrics", None) is None:
            client._metrics = {
                "total": {"count": 0, "ok": 0, "err": 0, "totalMs": 0, "maxMs": 0},
                "ops": {},
            }

    def PrePoint(self, ctx):
        if not self.active:
            return
        ctx._metrics_start = self._now()

    def PreDone(self, ctx):
        if not self.active:
            return
        # Classify by the actual result: a 4xx/5xx that flows through still
        # reaches PreDone before the pipeline raises.
        result = ctx.result
        ok = result is not None and result.ok is not False and result.err is None
        self._record(ctx, ok)

    def PreUnexpected(self, ctx):
        if not self.active:
            return
        self._record(ctx, False)

    def _record(self, ctx, ok):
        # Record once per operation. When a non-2xx result reaches PreDone
        # the pipeline then raises, firing PreUnexpected too; the missing
        # start marker makes the second call a no-op.
        start = getattr(ctx, "_metrics_start", None)
        if start is None:
            return
        del ctx._metrics_start

        dur = max(0, self._now() - start)

        metrics = self.client._metrics
        key = op_file_key(ctx)
        moved = transfer_moved(ctx)
        sink = self.options.get("sink")

        with self._lock:
            op_bucket = metrics["ops"].get(key)
            if op_bucket is None:
                op_bucket = {"count": 0, "ok": 0, "err": 0, "totalMs": 0, "maxMs": 0}
                metrics["ops"][key] = op_bucket

            self._bump(metrics["total"], ok, dur)
            self._bump(op_bucket, ok, dur)

            if moved is not None and isinstance(moved.get("bytes"), int):
                way = "read" if moved["direction"] == "read" else "written"
                for bucket in (metrics["total"], op_bucket):
                    tally = bucket.setdefault("bytes", {"read": 0, "written": 0})
                    tally[way] += moved["bytes"]
            if moved is not None and "link" == moved.get("via"):
                for bucket in (metrics["total"], op_bucket):
                    bucket.setdefault("via", {"link": 0})["link"] += 1

            # The sink reads copies taken under the lock.
            counted = copy.deepcopy(metrics) if callable(sink) else None

        if counted is not None:
            try:
                sink(self._counters(ctx, counted))
            except Exception:
                pass

    # Each bucket is cleaned on its own, so a sensitive word in an operation
    # name cannot mask the counters filed under it.
    def _counters(self, ctx, metrics):
        clean = ctx.utility.clean
        ops = {name: clean(ctx, bucket) for name, bucket in metrics["ops"].items()}
        return {"total": clean(ctx, metrics["total"]), "ops": ops}

    def _bump(self, bucket, ok, dur):
        bucket["count"] += 1
        bucket["ok" if ok else "err"] += 1
        bucket["totalMs"] += dur
        if dur > bucket["maxMs"]:
            bucket["maxMs"] = dur

    def _now(self):
        now = self.options.get("now")
        if callable(now):
            return now()
        return time.time() * 1000
