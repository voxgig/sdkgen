# ProjectName SDK utility: transfer

from __future__ import annotations
import copy
import errno as errnos
import json
import math
import re
import threading
import time
from typing import TYPE_CHECKING, Any, Callable, Iterator
from urllib.parse import SplitResult, parse_qsl, urljoin, urlsplit

from projectname_sdk.core.binary_source import is_stream, read_once
from projectname_sdk.core.control import signal_set
from projectname_sdk.core.response import let_go
from projectname_sdk.utility.option import feature_options
from projectname_sdk.utility.plain import digits_number, wire_text

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# A file transfer is bounded by connect and idle time, never by a deadline on
# the whole exchange.
TRANSFER_CONNECT = 10000
TRANSFER_IDLE = 30000

_LOOPBACK = ("127.0.0.1", "::1", "localhost")

# The shortest text in a URL's query that is taken for a secret by its length.
_SECRET_LENGTH = 16
_STATED_LENGTH = 8
_NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")

_MEDIA_TYPE = re.compile(r"(application|audio|font|image|message|model|multipart|text|video)/")


# The transfer record a request carries: the fetch definition's mark, else
# the call's own. A call by a link also sends the request that asks for the
# link, which carries none: its record is the leg's, while one is on its way.
def transfer_of(ctx: Any, fetchdef: dict[str, Any] | None) -> dict[str, Any] | None:
    marked = (fetchdef or {}).get("transfer")
    if isinstance(marked, dict):
        return marked
    own = call_transfer(ctx)
    return None if own is not None and "link" == own.get("via") and own.get("leg") is not True else own


def call_transfer(ctx: Any) -> dict[str, Any] | None:
    for held in (ctx, getattr(ctx, "ctrl", None)):
        transfer = getattr(held, "transfer", None)
        if isinstance(transfer, dict):
            return transfer
    return None


# The binary feature's options as the client was given them: the rule holds
# whether or not the feature is active.
def binary_options(ctx: Any) -> dict[str, Any]:
    return feature_options(ctx, "binary")


# The largest whole number every target holds exactly: no length, offset or
# range past it is taken.
MAX_SAFE_INTEGER = 2 ** 53 - 1

_CONTENT_RANGE = re.compile(r"bytes ([0-9]+)-([0-9]+)/([0-9]+|\*)")


# A whole number within MAX_SAFE_INTEGER, at least `least`; anything else, a
# string included, takes the default and never "no limit".
def numeric_option(value: Any, fallback: Any, least: int = 0) -> Any:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return fallback
    if isinstance(value, float):
        if not math.isfinite(value) or value != math.floor(value):
            return fallback
        value = int(value)
    return value if least <= value <= MAX_SAFE_INTEGER else fallback


# A numeric header: digits only. (None, False) where it is absent or not
# all digits; (None, True) where it is digits past MAX_SAFE_INTEGER.
def header_integer(headers: Any, name: str) -> tuple[int | None, bool]:
    from projectname_sdk.utility.media import header_value
    text = header_value(headers, name).strip()
    if not re.fullmatch(r"[0-9]+", text):
        return None, False
    n = digits_number(text)
    return (None, True) if MAX_SAFE_INTEGER < n else (n, False)


# `bytes <first>-<last>/<total or *>`, digits only and within a safe
# integer, first <= last < total; None for anything else.
def content_range(header: Any) -> dict[str, int | None] | None:
    m = _CONTENT_RANGE.fullmatch(str(header or "").strip())
    if m is None:
        return None
    first, last = digits_number(m.group(1)), digits_number(m.group(2))
    total: int | None = None if "*" == m.group(3) else digits_number(m.group(3))
    if MAX_SAFE_INTEGER < max(first, last) or last < first or \
            (total is not None and (MAX_SAFE_INTEGER < total or total <= last)):
        return None
    return {"first": first, "last": last, "total": total}


# A 206's range is the one asked for: { start, length } from its start to
# its end, or the file's end; { last } the file's last bytes, all of them.
def range_answered(asked: dict[str, Any] | None, answered: dict[str, Any] | None) -> bool:
    if asked is None or answered is None:
        return False
    total = answered["total"]
    if asked.get("last") is not None:
        return bool(total is not None and answered["last"] == total - 1 and
                    answered["first"] == max(0, total - asked["last"]))
    end = asked["start"] + asked["length"] - 1
    return bool(answered["first"] == asked["start"] and
                answered["last"] == (end if total is None else min(end, total - 1)))


# A platform failure named by its errno, else by its class: never by its
# text, which holds the path.
def error_name(err: BaseException) -> str:
    number = getattr(err, "errno", None)
    if isinstance(number, int) and number in errnos.errorcode:
        return errnos.errorcode[number]
    return type(err).__name__


# A failure while a body was read, as the SDK's own: one it already coded
# stands; anything else is a truncated transfer, the cause kept unseen.
def body_failure(ctx: ProjectNameContext, err: BaseException, count: int,
                 total: int | None = None) -> Any:
    code = str(getattr(err, "code", "") or "")
    if getattr(err, "is_sdk_error", False) and (code.startswith("binary_") or
                                                code in ("timeout", "request_aborted")):
        return err
    failed = ctx.make_error("binary_truncated", "The transfer stopped after " + str(count) +
                            ("" if total is None else " of " + str(total)) + " bytes.")
    failed.__cause__ = err
    return failed


def essence(mtype: Any) -> str:
    return str("" if mtype is None else mtype).split(";")[0].strip().lower()


# The codings an answer lists, "" where it lists none but identity.
def content_coding(headers: Any) -> str:
    from projectname_sdk.utility.media import header_value
    codings = [c.strip().lower() for c in header_value(headers, "content-encoding").split(",")]
    return ", ".join(c for c in codings if "" != c and "identity" != c)


# A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
def declared_type(point: Any, answered: str) -> bool:
    res = (point or {}).get("response") or {}
    named = [res.get("media")] + [alt.get("media") for alt in (res.get("alternatives") or [])
                                  if isinstance(alt, dict)]
    declared = [m for m in (essence(d) for d in named) if "" != m]
    return "" != answered and any(
        media == answered or "*/*" == media or
        (media.endswith("/*") and answered.startswith(media[:-1])) for media in declared)


# What a file answer must be before a byte of it is taken: uncoded where
# identity holds, and of a type the operation, or its link, declares. A link
# that takes any type takes a file whose server states none. Its essence.
def answered_file(ctx: ProjectNameContext, headers: Any, identity: bool, linked: str | None = None) -> str:
    from projectname_sdk.utility.media import header_value
    coding = content_coding(headers)
    if "" != coding and identity:
        raise ctx.make_error("binary_type_unexpected", "The server answered a file compressed "
                             "(content-encoding " + coding + "), which a file transfer never decodes.")
    mtype = essence(header_value(headers, "content-type"))
    point = getattr(ctx, "point", None) if linked is None else {"response": {"media": linked}}
    if "*/*" != linked and not declared_type(point, mtype):
        raise ctx.make_error("binary_type_unexpected", "The server answered " +
                             ("no media type" if "" == mtype else mtype) + " where the " +
                             ("operation" if linked is None else "link") + " declares " +
                             essence(((point or {}).get("response") or {}).get("media")) + ".")
    return mtype


# A body's count against its declared length: past it as it arrives, short
# of it at the end.
def length_failure(ctx: ProjectNameContext, count: int, length: int | None, ended: bool) -> Any:
    if length is None:
        return None
    if length < count:
        return ctx.make_error("binary_truncated", "The server sent more than the " + str(length) +
                              " bytes it declared.")
    if ended and count != length:
        return ctx.make_error("binary_truncated", "The server sent " + str(count) + " of the " +
                              str(length) + " bytes it declared.")
    return None


# The longest prefix of text within max bytes of UTF-8, never inside a character.
def cut_utf8(text: str, max: int) -> str:
    raw = text.encode("utf-8", "surrogateescape")
    if len(raw) <= max:
        return text
    end = max
    while 0 < end and 0x80 == raw[end] & 0xC0:
        end -= 1
    return raw[:end].decode("utf-8", "surrogateescape")


# Zero switches a limit off.
def transfer_limits(ctx: Any) -> tuple[int, int]:
    opts = binary_options(ctx)
    return numeric_option(opts.get("connect"), TRANSFER_CONNECT), \
        numeric_option(opts.get("idle"), TRANSFER_IDLE)


def transfer_hosts(ctx: Any) -> list[str]:
    hosts = binary_options(ctx).get("hosts")
    if not isinstance(hosts, list):
        return []
    return [h.strip().lower() for h in hosts if isinstance(h, str) and h.strip()]


def _upload(transfer: dict[str, Any] | None, fetchdef: dict[str, Any] | None) -> bool:
    return (transfer or {}).get("direction") == "write" or (fetchdef or {}).get("body") is not None


def transfer_origin(parts: SplitResult) -> tuple[str, str, int | None]:
    return (parts.scheme, (parts.hostname or "").lower(),
            parts.port or {"http": 80, "https": 443}.get(parts.scheme))


# What a capability URL holds that is a secret: the whole of it, its query, and
# each value there that may be one.
def capability_forms(ctx: Any, url: str) -> list[str]:
    parts = urlsplit(url)
    if "" == parts.query:
        return [url, parts.netloc + parts.path]
    forms = [url, parts.netloc + parts.path + "?" + parts.query, parts.query]
    for name, value in parse_qsl(parts.query, keep_blank_values=True):
        if _secret_value(ctx, name, value):
            forms.append(value)
    return forms


# A capability URL on another origin is a secret of this call from the moment
# it is seen.
def register_capability(ctx: Any, url: str) -> None:
    add = getattr(getattr(ctx, "utility", None), "clean_add_call", None)
    if not callable(add):
        return
    for form in capability_forms(ctx, url):
        add(ctx, form)


# What a link states as a header or a form field is a secret of its call too,
# but for a media type, a short word, or a number whose name does not say so.
def register_stated(ctx: Any, stated: dict[str, Any] | None) -> None:
    add = getattr(getattr(ctx, "utility", None), "clean_add_call", None)
    if not callable(add):
        return
    for name, given in (stated or {}).items():
        value = wire_text(given)
        held = [part for part in value.split() if _secret_value(
            ctx, name, part, MAX_SAFE_INTEGER if _NUMBER.fullmatch(part) else _STATED_LENGTH)]
        for form in [value, *held] if held else []:
            add(ctx, form)


# By its name, or as text too long for a word. A signed URL states plain values
# too, such as `host` and `3600`, which a mask would hide wherever they occur.
def _secret_value(ctx: Any, name: str, value: str, length: int = _SECRET_LENGTH) -> bool:
    secret = getattr(ctx.utility, "clean_secret", None)
    return (callable(secret) and secret(ctx, name, "") is True) or \
        (length <= len(value) and re.search(r"\s", value) is None and
         _MEDIA_TYPE.match(value) is None)


# A Location an answer gives on another origin than the request's names a
# resource there, such as an upload session: a capability from the moment
# the answer arrives.
def register_location(ctx: Any, requested: Any, response: Any) -> None:
    from projectname_sdk.utility.media import header_value
    location = header_value((response or {}).get("headers"), "location")
    if "" == location:
        return
    try:
        target = urljoin(str(requested), location)
        if transfer_origin(urlsplit(target)) != transfer_origin(urlsplit(str(requested))):
            register_capability(ctx, target)
    except ValueError:
        pass


# An answer a step does not keep is let go.
def cancel_body(res: Any) -> None:
    if isinstance(res, dict):
        let_go(res.get("stream"), res.get("body"))


# The body for another attempt: a stream only from its reopen, never a
# stream read twice and never one buffered to make it re-sendable.
def resend_body(fetchdef: dict[str, Any]) -> tuple[Any, bool]:
    body = fetchdef.get("body")
    if not read_once(body):
        return body, False
    reopen = fetchdef.get("reopen")
    if callable(reopen):
        return reopen(), False
    return None, True


# A request that failed and cannot go again, with its failure as the cause.
def body_spent(ctx: ProjectNameContext, res: Any, failure: Any, again: str) -> Any:
    status = res.get("status") if isinstance(res, dict) else None
    why = str(failure) if failure is not None else "status " + str(status)
    spent = ctx.make_error("binary_source_spent", "The request failed (" + why + ") and is not " +
                           again + ": its body is a stream, which cannot be sent again.")
    spent.__cause__ = failure if isinstance(failure, BaseException) else _FailedStatus(status, why)
    return spent


# A failure that was an answer, not an error: its status, as the cause.
class _FailedStatus(Exception):
    def __init__(self, status: Any, why: str) -> None:
        super().__init__(why)
        self.status = status


# A request that states no bytes is whole with its headers, so what its body
# gives is read before they go.
def check_empty(fetchdef: dict[str, Any]) -> BaseException | None:
    from projectname_sdk.utility.media import header_value
    body: Any = fetchdef.get("body")
    if is_stream(body) and "0" == header_value(fetchdef.get("headers"), "content-length"):
        try:
            body.read(1)
        except Exception as err:
            return err
    return None


def _loopback(parts: SplitResult) -> bool:
    return (parts.hostname or "").lower() in _LOOPBACK


def _host_listed(ctx: Any, parts: SplitResult) -> bool:
    hosts = transfer_hosts(ctx)
    return (parts.hostname or "").lower() in hosts or parts.netloc.lower() in hosts


# Why a file transfer may not go from one URL to another by its scheme.
def _scheme_refusal(src: SplitResult | None, dst: SplitResult) -> str | None:
    if dst.scheme not in ("http", "https"):
        return "it leaves http and https"
    return "it leaves https for http" if src is not None and "https" == src.scheme and \
        "http" == dst.scheme else None


# Why a file transfer may not reach a URL on another origin.
def _host_refusal(ctx: Any, src: SplitResult | None, dst: SplitResult) -> str | None:
    listed = _host_listed(ctx, dst)
    if transfer_hosts(ctx) and not listed:
        return "its host is not one the binary feature's hosts option names"
    if "http" == dst.scheme and not listed and \
            not (src is not None and _loopback(src) and _loopback(dst)):
        return "another origin is reached only over https"
    return None


# Why a file transfer may not take a redirect hop, or None.
def hop_refusal(ctx: Any, transfer: dict[str, Any] | None, fetchdef: dict[str, Any] | None,
                from_url: str, to_url: str) -> str | None:
    src, dst = urlsplit(from_url), urlsplit(to_url)
    scheme = _scheme_refusal(src, dst)
    if scheme is not None or transfer_origin(src) == transfer_origin(dst):
        return scheme
    return "an upload never follows a redirect to another origin" \
        if _upload(transfer, fetchdef) and not _host_listed(ctx, dst) else _host_refusal(ctx, src, dst)


# Why a file transfer may not go to the URL a link states, or None. `src` is
# the request that answered the link, where its URL can be read. An upload may
# go to another origin: the API's own answer names it.
def link_refusal(ctx: Any, src: SplitResult | None, dst: SplitResult) -> str | None:
    scheme = _scheme_refusal(src, dst)
    if scheme is not None:
        return scheme
    if "@" in dst.netloc:
        return "it holds a user name or a password"
    return None if src is not None and transfer_origin(src) == transfer_origin(dst) else \
        _host_refusal(ctx, src, dst)


# Whether a token's match is the call's. The token that an error carries is a
# cleaned copy, its match too.
def same_match(ctx: Any, held: Any, match: Any) -> bool:
    def text(value: Any) -> str:
        return json.dumps(value or {}, sort_keys=True, default=str)

    return text(held) in (text(match), text(ctx.utility.clean(ctx, match or {})))


def redirect_refused(ctx: ProjectNameContext, status: Any, why: str) -> Any:
    return ctx.make_error("binary_redirect_refused", "The file transfer was answered by a "
                          "redirect (" + str(status) + ") that it does not follow: " + why + ".")


def timeout_error(ctx: ProjectNameContext, kind: str, ms: int) -> Any:
    what = "did not start within its connect timeout" if kind == "connect" else \
        "moved no byte within its idle timeout"
    err = ctx.make_error("timeout", "File transfer " + what + " of " + str(ms) + "ms")
    err.timeout = {"kind": kind, "ms": ms}
    return err


# The bytes that a body held in memory is sent by at a time.
PIECE = 65536


# The connect and idle limits of one exchange: "connect" ends at the first
# byte moved either way, then "idle" runs between bytes. Where nothing tells
# how far a body held in memory has got, its answer has the time that its
# `unseen` pieces may take.
class _Timer:
    def __init__(self, ctx: ProjectNameContext, connect: int, idle: int, unseen: int) -> None:
        self.ctx = ctx
        self.connect = connect
        self.idle = idle
        self.unseen = unseen
        self.lock = threading.Lock()
        self.moved_at: float | None = None
        self.started = time.monotonic()
        self.expired: Any = None

    def moved(self) -> None:
        with self.lock:
            self.moved_at = time.monotonic()

    # Called for each piece of a body held in memory before it goes: none does
    # once the exchange has ended.
    def told(self) -> None:
        if self.expired is not None:
            raise self.expired
        self.moved()

    # The limit that runs now, and the seconds left of it.
    def remaining(self) -> tuple[str, int, float | None]:
        with self.lock:
            if self.moved_at is not None:
                kind, ms, since, wait = "idle", self.idle, self.moved_at, self.idle
            elif 0 < self.unseen:
                kind, ms, since = "idle", self.idle, self.started
                wait = self.connect + self.idle * self.unseen
            else:
                kind, ms, since, wait = "connect", self.connect, self.started, self.connect
        if ms <= 0:
            return kind, ms, None
        return kind, ms, since + wait / 1000.0 - time.monotonic()

    def expire(self, kind: str, ms: int) -> Any:
        return self.end(timeout_error(self.ctx, kind, ms))

    def end(self, err: Any) -> Any:
        with self.lock:
            if self.expired is None:
                self.expired = err
            return self.expired


def _timeout_kind(err: Any) -> str | None:
    name = type(err).__name__
    text = str(err).lower()
    if "ConnectTimeout" in name:
        return "connect"
    if "Timeout" in name or "timed out" in text:
        return "idle"
    return None


# A body read under the limits: each chunk is a byte moved, and once a limit
# has expired no read is taken again. Its end closes it, and it is closed once.
class _TickingBody:
    def __init__(self, inner: Any, timer: _Timer,
                 release: Callable[[], None] | None = None) -> None:
        self._inner = inner
        self._timer = timer
        self._release = release
        self._shut = False

    def read(self, size: int = -1) -> Any:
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

    def __iter__(self) -> Iterator[Any]:
        while True:
            chunk = self.read(65536)
            if not chunk:
                return
            yield chunk

    @property
    def closed(self) -> bool:
        return bool(getattr(self._inner, "closed", True))

    def abort(self) -> None:
        abort = getattr(self._inner, "abort", None)
        if callable(abort):
            abort()
        self.close()

    def close(self) -> None:
        if self._release is not None:
            self._release()
            self._release = None
        if self._shut:
            return
        self._shut = True
        close = getattr(self._inner, "close", None)
        if callable(close):
            close()


# The same body, with the length a transport reads to send it unchunked.
class _SizedTickingBody(_TickingBody):
    def __len__(self) -> int:
        return len(self._inner)


def _ticking(body: Any, timer: _Timer) -> _TickingBody:
    sized = hasattr(body, "__len__")
    return (_SizedTickingBody if sized else _TickingBody)(body, timer)


# Runs one exchange of a file transfer under its connect and idle limits.
# requests times the TCP connect and each socket read itself; the watch here
# ends "connect" at the first byte moved either way (a request-body chunk
# pulled, or the response headers), as every target can, so the limits read
# the same everywhere. Each expiry fails the exchange with `timeout`, and the
# caller's signal ends it too. A transport that `tells` of each piece of a body
# held in memory calls `timed`.
def timed_transfer(ctx: ProjectNameContext, fetchdef: dict[str, Any],
                   send: Callable[[Any, dict[str, Any]], Any],
                   tells: bool = False) -> tuple[Any, Any]:
    connect, idle = transfer_limits(ctx)
    if fetchdef.get("timed") is not None or (connect <= 0 and idle <= 0):
        out: tuple[Any, Any] = send(ctx, fetchdef)
        return out

    held = fetchdef.get("body")
    unseen = len(held) if not tells and isinstance(held, (bytes, bytearray, str)) else 0
    timer = _Timer(ctx, connect, idle, -(-unseen // PIECE))
    fdef = dict(fetchdef)
    fdef["timed"] = timer.told if tells else True
    fdef["limits"] = (connect / 1000.0 if 0 < connect else None,
                      idle / 1000.0 if 0 < idle else None)
    body = fdef.get("body")
    if callable(getattr(body, "read", None)):
        fdef["body"] = _ticking(body, timer)
    reopen = fetchdef.get("reopen")
    if callable(reopen):
        fdef["reopen"] = lambda: _ticking(reopen(), timer)

    # Past a limit the exchange can go on beside its call, so what it writes
    # there is its own until the call takes its answer.
    own = copy.copy(ctx)
    own.out = dict(ctx.out)

    landed: dict[str, Any] = {}
    done = threading.Event()
    lock = threading.Lock()

    def run() -> None:
        try:
            out = send(own, fdef)
        except BaseException as err:
            out = (None, err)
        # An answer that lands once the limit has lapsed is let go.
        with lock:
            if landed.get("gone"):
                cancel_body(out[0])
                return
            landed["out"] = out
        done.set()

    threading.Thread(target=run, daemon=True).start()
    while not done.is_set():
        kind, ms, left = timer.remaining()
        aborted = signal_set(fetchdef.get("signal"))
        if aborted or left is not None and left <= 0:
            with lock:
                landed["gone"] = True
                if "out" in landed:
                    cancel_body(landed["out"][0])
            return None, timer.end(ctx.make_error("request_aborted", "request aborted")) if aborted \
                else timer.expire(kind, ms)
        done.wait(0.05 if left is None else min(left, 0.05))

    res, err = landed["out"]
    if timer.expired is not None:
        cancel_body(res)
        return None, timer.expired
    ctx.out.update(own.out)
    if err is not None:
        failed = _timeout_kind(err)
        if failed is not None and not getattr(err, "is_sdk_error", False):
            cancel_body(res)
            return None, timer.expire(failed, connect if failed == "connect" else idle)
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


# A transfer's body is let go the moment its call's signal is set, so a read
# blocked on the network returns at once rather than at the idle limit.
def watch_signal(signal: Any, res: Any, err: Any) -> tuple[Any, Any]:
    wait = getattr(signal, "wait", None)
    body = None
    if isinstance(res, dict):
        body = res.get("body") if callable(getattr(res.get("body"), "read", None)) else res.get("stream")
    if err is not None or not callable(wait) or not hasattr(body, "closed"):
        return res, err

    held: Any = body

    def watch() -> None:
        while not held.closed:
            if wait(0.05):
                abort: Any = getattr(held, "abort", None) or getattr(held, "close", None)
                try:
                    abort()
                except Exception:
                    pass
                return

    threading.Thread(target=watch, daemon=True).start()
    return res, err


# What a file transfer moved, for a record of it; never the bytes themselves.
# A stream handed to the caller is read after the record: it has no count.
def transfer_moved(ctx: Any) -> dict[str, Any] | None:
    transfer = call_transfer(ctx)
    if transfer is None:
        return None
    moved: dict[str, Any] = {"slot": transfer.get("slot"), "direction": transfer.get("direction")}
    if "link" == transfer.get("via"):
        moved["via"] = "link"
    if transfer.get("streamed") is True:
        return dict(moved, streamed=True)
    count = transfer.get("count")
    if isinstance(count, (int, float)) and not isinstance(count, bool):
        moved["bytes"] = int(count)
    elif transfer.get("direction") == "read":
        moved["bytes"] = len(transfer.get("bytes") or b"")
    else:
        body = getattr(getattr(ctx, "spec", None), "body", None)
        size = getattr(body, "size", None)
        moved["bytes"] = size if isinstance(size, int) else \
            len(body) if isinstance(body, (bytes, bytearray, str)) else 0
    return moved


# The body that a mock answers beside a record: neither a text nor a file.
STAND_IN = b"not-used"


# Faults inside an answer's body, for a simulated network: the body fails
# after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
# applies to the next `times` answers (default 1) to a file transfer that
# have a 2xx status and a body of bytes or a stream; any other answer passes
# untouched and leaves the count as it was.
def body_faults(spec: Any, sleep: Callable[[int], Any]) -> Callable[..., Any]:
    kinds = ("cut", "stall", "corrupt")
    left: dict[str, int] = {}
    for kind in kinds:
        fault = spec.get(kind) if isinstance(spec, dict) else None
        left[kind] = numeric_option(fault.get("times"), 1) if isinstance(fault, dict) else 0

    def apply(ctx: Any, res: Any, fetchdef: dict[str, Any] | None = None) -> Any:
        if not isinstance(spec, dict) or not isinstance(res, dict) or \
                transfer_of(ctx, fetchdef) is None:
            return res
        raw = res.get("stream")
        if raw is None:
            raw = res.get("body")
        bodied = raw is not STAND_IN and (
            isinstance(raw, (bytes, bytearray)) or callable(getattr(raw, "read", None)))
        status = res.get("status")
        if not bodied or isinstance(status, bool) or not isinstance(status, int) or \
                not (200 <= status < 300):
            return res
        applied: dict[str, Any] = {}
        for kind in kinds:
            if 0 < left[kind]:
                left[kind] -= 1
                applied[kind] = spec[kind]
        if not applied:
            return res
        body = _FaultyBody(ctx, raw, applied, sleep)
        out = dict(res)
        out["body"] = body
        if res.get("stream") is not None:
            out["stream"] = body
        return out

    return apply


def _fault_mark(fault: Any, key: str) -> int | None:
    return None if not isinstance(fault, dict) else numeric_option(fault.get(key), 0)


class _FaultyBody:
    def __init__(self, ctx: Any, raw: Any, applied: dict[str, Any],
                 sleep: Callable[[int], Any]) -> None:
        self._ctx = ctx
        self._raw = raw
        self._cut = _fault_mark(applied.get("cut"), "after")
        self._stall = _fault_mark(applied.get("stall"), "after")
        self._corrupt = _fault_mark(applied.get("corrupt"), "at")
        self._ms = _fault_mark(applied.get("stall"), "ms") or 0
        self._sleep = sleep
        self._stalled = False
        self._ended = False
        self._at = 0
        self._pending = b""

    def _cut_error(self) -> Any:
        return self._ctx.make_error("netsim_cut",
            "Simulated connection cut after " + str(self._cut) + " bytes")

    def _next(self) -> bytes:
        if isinstance(self._raw, (bytes, bytearray)):
            self._ended = True
            return bytes(self._raw)
        chunk = self._raw.read(65536)
        if not chunk:
            self._ended = True
            return b""
        return chunk.encode() if isinstance(chunk, str) else bytes(chunk)

    # Each chunk split at the marks, so a cut or a stall falls on its byte.
    def read(self, size: int = -1) -> bytes:
        while not self._pending:
            if self._ended:
                if self._cut is not None and self._cut <= self._at:
                    raise self._cut_error()
                return b""
            self._pending = self._next()
        piece = self._pending
        for mark in (self._cut, self._stall):
            if mark is not None and self._at < mark < self._at + len(piece):
                piece = piece[:mark - self._at]
        if self._cut is not None and self._cut <= self._at:
            raise self._cut_error()
        if self._stall is not None and not self._stalled and self._stall <= self._at:
            self._stalled = True
            self._sleep(self._ms)
        if 0 <= size < len(piece):
            piece = piece[:size]
        if self._corrupt is not None and self._at <= self._corrupt < self._at + len(piece):
            flipped = bytearray(piece)
            flipped[self._corrupt - self._at] ^= 0xFF
            piece = bytes(flipped)
        self._pending = self._pending[len(piece):]
        self._at += len(piece)
        return piece

    def __iter__(self) -> Iterator[bytes]:
        while True:
            chunk = self.read(65536)
            if not chunk:
                return
            yield chunk

    def close(self) -> None:
        close = getattr(self._raw, "close", None)
        if callable(close):
            close()
