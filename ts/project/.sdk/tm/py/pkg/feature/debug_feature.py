# ProjectName SDK debug feature

from __future__ import annotations
import threading
import time

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature


# Request/response capture for debugging: a bounded ring buffer (`max`) of
# per-operation traces on `client._debug["entries"]`. Every entry passes
# through the SDK's clean rules, and `redact` ADDS header names on top of
# them. With `trace` on, each entry also holds the context, the spec and
# the fetch definition, by step. `onEntry` receives each finished entry.
class ProjectNameDebugFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "debug"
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

        client = self.client
        if getattr(client, "_debug", None) is None:
            client._debug = {"entries": []}

    # A trace opens the entry with the call, so a call that stops before its
    # request is recorded too.
    def PrePoint(self, ctx):
        if not self.active or self.options.get("trace") is not True:
            return
        self._open(ctx)["trace"]["context"] = self._context(ctx)

    def PreRequest(self, ctx):
        if not self.active:
            return

        spec = ctx.spec
        entry = self._open(ctx)
        entry["method"] = spec.method if spec is not None else None
        entry["url"] = (spec.url or spec.path) if spec is not None else None
        entry["headers"] = self._redact(ctx, spec.headers if spec is not None else None)

        # Copied now: a later hook adds to the live spec.
        trace = entry.get("trace")
        if trace is not None and spec is not None:
            trace["spec"] = {
                "method": spec.method,
                "url": spec.url or None,
                "path": spec.path,
                "params": dict(spec.params or {}),
                "query": dict(spec.query or {}),
                "headers": entry["headers"],
                "body": spec.body,
            }

    def PreResponse(self, ctx):
        if not self.active:
            return

        entry = getattr(ctx, "_debug_entry", None)
        if entry is None:
            return
        response = ctx.response
        if response is not None:
            if isinstance(response, dict):
                entry["status"] = response.get("status")
            else:
                entry["status"] = getattr(response, "status", None)
            if not entry["url"] and ctx.spec is not None:
                entry["url"] = ctx.spec.url

        # The body is serialised here, where clean cannot mask a field by its
        # name, so only its size is kept; trace.spec.body holds the payload.
        trace = entry.get("trace")
        fetchdef = ctx.out.get("fetchdef")
        if trace is not None and isinstance(fetchdef, dict):
            sent = {
                "url": fetchdef.get("url"),
                "method": fetchdef.get("method"),
                "headers": self._redact(ctx, fetchdef.get("headers")),
            }
            size = self._size(fetchdef.get("body"))
            if size is not None:
                sent["bodySize"] = size
            trace["fetchdef"] = sent

    def PreDone(self, ctx):
        if not self.active:
            return
        self._finish(ctx, True)

    def PreUnexpected(self, ctx):
        if not self.active:
            return
        entry = getattr(ctx, "_debug_entry", None)
        if entry is not None and ctx.ctrl is not None:
            err = getattr(ctx.ctrl, "err", None)
            if err is not None:
                entry["error"] = getattr(err, "msg", None) or str(err)
        self._finish(ctx, False)

    def _open(self, ctx):
        entry = getattr(ctx, "_debug_entry", None)
        if entry is None:
            opname = "_._"
            if ctx.op is not None:
                opname = (ctx.op.entity or "_") + "." + (ctx.op.name or "_")
            entry = {
                "op": opname,
                "correlationId": ctx.id,
                "method": None,
                "url": None,
                "headers": None,
                "start": self._now(),
                "status": None,
                "ok": None,
                "durationMs": None,
                "error": None,
            }
            if self.options.get("trace") is True:
                entry["trace"] = {}
            ctx._debug_entry = entry
        return entry

    # Names, never values: bounded whatever the call carries.
    def _context(self, ctx):
        def keys(val):
            return sorted(str(k) for k in val) if isinstance(val, dict) else []

        op = ctx.op
        return {
            "op": op.name if op is not None else None,
            "entity": op.entity if op is not None else None,
            "match": keys(getattr(ctx, "match", None)),
            "data": keys(getattr(ctx, "data", None)),
            "reqmatch": keys(getattr(ctx, "reqmatch", None)),
            "reqdata": keys(getattr(ctx, "reqdata", None)),
        }

    def _finish(self, ctx, ok):
        entry = getattr(ctx, "_debug_entry", None)
        if entry is None:
            return
        del ctx._debug_entry

        result = ctx.result
        entry["ok"] = ok and (result is None or result.ok is not False)
        entry["durationMs"] = max(0, self._now() - entry["start"])
        if entry["status"] is None and result is not None:
            entry["status"] = result.status

        # The whole entry leaves through the buffer and the callback: the url
        # and the error message can carry a query credential the header mask
        # above never saw.
        entry = ctx.utility.clean(ctx, entry)

        mx = 100 if self.options.get("max") is None else self.options.get("max")
        with self._lock:
            buf = self.client._debug["entries"]
            buf.append(entry)
            while buf and mx < len(buf):
                buf.pop(0)

        on_entry = self.options.get("onEntry")
        if callable(on_entry):
            try:
                on_entry(entry)
            except Exception:
                pass

    # The core clean rules apply (clean.keys, every registered value); the
    # feature's own `redact` list ADDS header names on top of them.
    def _redact(self, ctx, headers):
        if headers is None:
            return {}
        patterns = [str(n).lower() for n in (self.options.get("redact") or [])]
        out = {}
        for key in headers:
            if str(key).lower() in patterns:
                out[key] = "[redacted]"
            else:
                out[key] = headers[key]
        return ctx.utility.clean(ctx, out)

    # Characters of a string, bytes of a byte value; none for any other body.
    def _size(self, body):
        if isinstance(body, (str, bytes, bytearray)):
            return len(body)
        if isinstance(body, memoryview):
            return body.nbytes
        return None

    def _now(self):
        now = self.options.get("now")
        if callable(now):
            return now()
        return time.time() * 1000
