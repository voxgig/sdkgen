# ProjectName SDK utility: transfer

from __future__ import annotations
import threading
import time
from urllib.parse import parse_qsl, urlsplit

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


# A file transfer is bounded by connect and idle time, never by a deadline on
# the whole exchange.
TRANSFER_CONNECT = 10000
TRANSFER_IDLE = 30000

_LOOPBACK = ("127.0.0.1", "::1", "localhost")


# The transfer record a request carries: the fetch definition's mark, else
# the call's own.
def transfer_of(ctx, fetchdef):
    transfer = (fetchdef or {}).get("transfer")
    if isinstance(transfer, dict):
        return transfer
    transfer = getattr(ctx, "transfer", None)
    if isinstance(transfer, dict):
        return transfer
    transfer = getattr(getattr(ctx, "ctrl", None), "transfer", None)
    return transfer if isinstance(transfer, dict) else None


# The binary feature's options as the client was given them: the rule holds
# whether or not the feature is active.
def binary_options(ctx):
    options = getattr(ctx, "options", None)
    client = getattr(ctx, "client", None)
    if options is None and client is not None:
        options = client.options_map()
    opts = vs.getpath(options, ["feature", "binary"])
    return opts if isinstance(opts, dict) else {}


def _limit(value, fallback):
    if isinstance(value, (int, float)) and not isinstance(value, bool) and 0 <= value:
        return int(value)
    return fallback


# Zero switches a limit off.
def transfer_limits(ctx):
    opts = binary_options(ctx)
    return _limit(opts.get("connect"), TRANSFER_CONNECT), _limit(opts.get("idle"), TRANSFER_IDLE)


def _hosts(ctx):
    hosts = binary_options(ctx).get("hosts")
    if not isinstance(hosts, list):
        return []
    return [h.strip().lower() for h in hosts if isinstance(h, str) and h.strip()]


def _upload(transfer, fetchdef):
    return (transfer or {}).get("direction") == "write" or (fetchdef or {}).get("body") is not None


def _origin(parts):
    return (parts.scheme, (parts.hostname or "").lower(),
            parts.port or {"http": 80, "https": 443}.get(parts.scheme))


# A capability URL on another origin is a secret from the moment it is seen:
# the whole of it, and what its query carries.
def register_capability(ctx, url):
    add = getattr(getattr(ctx, "utility", None), "clean_add", None)
    if not callable(add):
        return
    parts = urlsplit(url)
    search = "?" + parts.query if parts.query else ""
    for value in [url, parts.netloc + parts.path + search, parts.query] + \
            [v for _, v in parse_qsl(parts.query, keep_blank_values=True)]:
        if value:
            add(ctx, value)


def _loopback(parts):
    return (parts.hostname or "").lower() in _LOOPBACK


# Why a file transfer may not take a redirect hop, or None.
def hop_refusal(ctx, transfer, fetchdef, from_url, to_url):
    src, dst = urlsplit(from_url), urlsplit(to_url)
    if dst.scheme not in ("http", "https"):
        return "it leaves http and https"
    if src.scheme == "https" and dst.scheme == "http":
        return "it leaves https for http"
    if _origin(src) == _origin(dst):
        return None
    hosts = _hosts(ctx)
    host = (dst.hostname or "").lower()
    listed = host in hosts or dst.netloc.lower() in hosts
    if _upload(transfer, fetchdef) and not listed:
        return "an upload never follows a redirect to another origin"
    if hosts and not listed:
        return "its host is not one the binary feature's hosts option names"
    if dst.scheme == "http" and not listed and not (_loopback(src) and _loopback(dst)):
        return "another origin is reached only over https"
    return None


def redirect_refused(ctx, status, why):
    return ctx.make_error("binary_redirect_refused", "The file transfer was answered by a "
                          "redirect (" + str(status) + ") that it does not follow: " + why + ".")


def timeout_error(ctx, kind, ms):
    what = "did not start within its connect timeout" if kind == "connect" else \
        "moved no byte within its idle timeout"
    err = ctx.make_error("timeout", "File transfer " + what + " of " + str(ms) + "ms")
    err.timeout = {"kind": kind, "ms": ms}
    return err


# The connect and idle limits of one exchange: "connect" ends at the first
# byte moved either way, then "idle" runs between bytes.
class _Timer:
    def __init__(self, ctx, connect, idle):
        self.ctx = ctx
        self.connect = connect
        self.idle = idle
        self.lock = threading.Lock()
        self.moved_at = None
        self.started = time.monotonic()
        self.expired = None

    def moved(self):
        with self.lock:
            self.moved_at = time.monotonic()

    # The limit that runs now, and the seconds left of it.
    def remaining(self):
        with self.lock:
            if self.moved_at is None:
                kind, ms, since = "connect", self.connect, self.started
            else:
                kind, ms, since = "idle", self.idle, self.moved_at
        if ms <= 0:
            return kind, ms, None
        return kind, ms, since + ms / 1000.0 - time.monotonic()

    def expire(self, kind, ms):
        with self.lock:
            if self.expired is None:
                self.expired = timeout_error(self.ctx, kind, ms)
            return self.expired


def _timeout_kind(err):
    name = type(err).__name__
    text = str(err).lower()
    if "ConnectTimeout" in name:
        return "connect"
    if "Timeout" in name or "timed out" in text:
        return "idle"
    return None


# A body read under the limits: each chunk is a byte moved, and once a limit
# has expired no read is taken again.
class _TickingBody:
    def __init__(self, inner, timer, release=None):
        self._inner = inner
        self._timer = timer
        self._release = release

    def read(self, size=-1):
        if self._timer.expired is not None:
            raise self._timer.expired
        try:
            chunk = self._inner.read(size)
        except Exception as err:
            kind = _timeout_kind(err)
            if kind is None:
                raise
            raise self._timer.expire("idle", self._timer.idle) from None
        if self._timer.expired is not None:
            raise self._timer.expired
        if chunk:
            self._timer.moved()
        else:
            self.close()
        return chunk

    def __iter__(self):
        while True:
            chunk = self.read(65536)
            if not chunk:
                return
            yield chunk

    def close(self):
        if self._release is not None:
            self._release()
            self._release = None
        close = getattr(self._inner, "close", None)
        if callable(close):
            close()


# The same body, with the length a transport reads to send it unchunked.
class _SizedTickingBody(_TickingBody):
    def __len__(self):
        return len(self._inner)


def _ticking(body, timer):
    sized = hasattr(body, "__len__")
    return (_SizedTickingBody if sized else _TickingBody)(body, timer)


# Runs one exchange of a file transfer under its connect and idle limits.
# requests times the TCP connect and each socket read itself; the watch here
# ends "connect" at the first byte moved either way (a request-body chunk
# pulled, or the response headers), as every target can, so the limits read
# the same everywhere. Each expiry fails the exchange with `timeout`.
def timed_transfer(ctx, fetchdef, send):
    connect, idle = transfer_limits(ctx)
    if fetchdef.get("timed") is True or (connect <= 0 and idle <= 0):
        return send(fetchdef)

    timer = _Timer(ctx, connect, idle)
    fdef = dict(fetchdef)
    fdef["timed"] = True
    fdef["limits"] = (connect / 1000.0 if 0 < connect else None,
                      idle / 1000.0 if 0 < idle else None)
    body = fdef.get("body")
    if callable(getattr(body, "read", None)):
        fdef["body"] = _ticking(body, timer)
    reopen = fetchdef.get("reopen")
    if callable(reopen):
        fdef["reopen"] = lambda: _ticking(reopen(), timer)

    landed = {}
    done = threading.Event()

    def run():
        try:
            landed["out"] = send(fdef)
        except BaseException as err:
            landed["out"] = (None, err)
        done.set()

    threading.Thread(target=run, daemon=True).start()
    while not done.is_set():
        kind, ms, left = timer.remaining()
        if left is not None and left <= 0:
            return None, timer.expire(kind, ms)
        done.wait(0.05 if left is None else min(left, 0.05))

    if timer.expired is not None:
        return None, timer.expired
    res, err = landed["out"]
    if err is not None:
        kind = _timeout_kind(err)
        if kind is not None and not getattr(err, "is_sdk_error", False):
            return None, timer.expire(kind, connect if kind == "connect" else idle)
        return res, err
    timer.moved()

    if not isinstance(res, dict):
        return res, None
    stream = res.get("body")
    if not callable(getattr(stream, "read", None)):
        return res, None
    answer = dict(res)
    answer["body"] = _TickingBody(stream, timer)
    return answer, None


# What a file transfer moved, for a record of it; never the bytes themselves.
def transfer_moved(ctx):
    transfer = getattr(ctx, "transfer", None)
    if not isinstance(transfer, dict):
        transfer = getattr(getattr(ctx, "ctrl", None), "transfer", None)
    if not isinstance(transfer, dict):
        return None
    count = transfer.get("count")
    if isinstance(count, (int, float)) and not isinstance(count, bool):
        moved = int(count)
    elif transfer.get("direction") == "read":
        moved = len(transfer.get("bytes") or b"")
    else:
        body = getattr(getattr(ctx, "spec", None), "body", None)
        size = getattr(body, "size", None)
        moved = size if isinstance(size, int) else \
            len(body) if isinstance(body, (bytes, bytearray, str)) else 0
    return {"slot": transfer.get("slot"), "direction": transfer.get("direction"), "bytes": moved}
