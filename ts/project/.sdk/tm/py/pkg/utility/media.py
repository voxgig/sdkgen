# ProjectName SDK utility: media

# The media types a point declares: `response` (the model's `rs`) for the
# Accept header, and `body` (the model's `rb`) for the request body.

from __future__ import annotations
import calendar
import re
import threading
from typing import TYPE_CHECKING, Any
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.binary_source import read_once
from projectname_sdk.core.control import signal_set
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.plain import digits_number, json_body, unknown_body, whole_body

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# The data key holding a raw request body. Like `$action`, it can never be a
# declared argument name.
RAW_BODY = "$body"


# A body's text as the JSON parser takes it, without a byte-order mark at its
# start.
def json_text(text: str) -> str:
    return text.removeprefix("\ufeff")


# The json of an answer whose text its transport has read already. It is unread
# until the value is taken, which its taker may write into.
class TextJson:
    def __init__(self, text: str, value: Any) -> None:
        self._text = text
        self._value = value
        self._unread = True

    def __call__(self) -> Any:
        self._unread = False
        return self._value

    # Whether to read this body's text would give what a call gives.
    def reads(self, body: Any) -> bool:
        return self._unread and body is self._text


def is_json_media(media: Any) -> bool:
    m = str(media if media is not None else "").split(";")[0].strip().lower()
    return m == "application/json" or m == "text/json" or m.endswith("+json")


_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
           "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

_IMF_FIXDATE = re.compile(
    r"(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) "
    r"([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT")


# RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else None.
def retry_after_ms(value: str, now: float) -> Any:
    s = value.strip(" \t")
    if re.fullmatch(r"[0-9]+", s):
        return digits_number(s) * 1000
    m = _IMF_FIXDATE.fullmatch(s)
    if m is None or m.group(2) not in _MONTHS:
        return None
    day, year, hour, minute, sec = (int(m.group(i)) for i in (1, 3, 4, 5, 6))
    if day < 1 or day > 31 or hour > 23 or minute > 59 or sec > 60:
        return None
    month = _MONTHS.index(m.group(2)) + 1
    at = calendar.timegm((year, month, day, hour, minute, sec, 0, 0, 0)) * 1000
    return max(0, at - now)


# Every response type a point declares, in model order.
def declared_media(point: dict[str, Any] | None) -> list[str]:
    res = vs.getprop(point, "response")
    types: list[str] = []
    media = vs.getprop(res, "media")
    if isinstance(media, str) and media != "":
        types.append(media)
    alts = vs.getprop(res, "alternatives")
    if isinstance(alts, list):
        for alt in alts:
            m = vs.getprop(alt, "media")
            if isinstance(m, str) and m != "":
                types.append(m)
    return types


# The declared type a call names with ctrl.accept, in its declared spelling.
def chosen_media(point: dict[str, Any] | None, accept: Any) -> str | None:
    want = str(accept).strip().lower()
    for media in declared_media(point):
        if want == media.lower():
            return media
    return None


# The declared JSON type alone, else every declared type in the model's
# order; None when no success response declares a body.
def accept_of(point: dict[str, Any] | None) -> str | None:
    res = vs.getprop(point, "response")
    media = vs.getprop(res, "media")
    if not isinstance(media, str) or media == "":
        return None
    if vs.getprop(res, "kind") == "json":
        return media
    types = [media]
    alts = vs.getprop(res, "alternatives")
    if isinstance(alts, list):
        for alt in alts:
            m = vs.getprop(alt, "media")
            if isinstance(m, str) and m != "":
                types.append(m)
    return ", ".join(types)


# Whether an answer has a body to read. A None one is no content; one left out
# is read by the answer's json, unless its status or its length says none.
def has_body(res: dict[str, Any]) -> bool:
    if "body" in res:
        return res["body"] is not None
    return res.get("status") not in (204, 304) and \
        "0" != header_value(res.get("headers"), "content-length")


# A header's value, from a map in any spelling of its name.
def header_value(headers: Any, name: str) -> str:
    if not isinstance(headers, dict):
        return ""
    for key, val in headers.items():
        if name == str(key).lower():
            return str(val)
    return ""


_TEXT_MEDIA = ("json", "xml", "html", "javascript", "ecmascript", "yaml", "urlencoded", "graphql")


# A response whose body is bytes: by the model, or by the type it declares.
# Text is no declared type, text/*, or a structured text format.
def is_binary_response(point: Any, ctype: Any) -> bool:
    response = point.get("response") if isinstance(point, dict) else None
    if isinstance(response, dict) and response.get("binary") is True:
        return True
    media = str(ctype or "").split(";", 1)[0].strip().lower()
    return not (media == "" or media.startswith("text/")
                or any(part in media for part in _TEXT_MEDIA))


# A server's event stream: text, and no record. A 204 or a 304 has no body.
def is_event_stream(status: int, headers: Any) -> bool:
    return status < 400 and status not in (204, 304) and \
        "text/event-stream" == header_value(headers, "content-type").split(";")[0].strip().lower()


def is_raw_request(point: dict[str, Any] | None) -> bool:
    return bool(vs.getpath(point, "body.kind") == "raw")


def is_json_request(point: dict[str, Any] | None) -> bool:
    return bool(vs.getpath(point, "body.kind") == "json")


# Bytes, a file object or a body in pieces go as given. So do text and a body
# of a type JSON has no form for, on a point that declares no JSON body: the
# transport decides. Anything else is JSON; a ValueError says what cannot be.
def request_body(point: dict[str, Any] | None, body: Any) -> Any:
    body = whole_body(body)
    if isinstance(body, (bytes, bytearray, memoryview)) or read_once(body):
        return body
    if not is_json_request(point) and (isinstance(body, str) or unknown_body(body)):
        return body
    return json_body(body)


def _has_header(headers: dict[str, Any], name: str) -> bool:
    return any(isinstance(k, str) and k.lower() == name for k in headers)


# A caller's accept wins. A declared request type replaces each JSON
# content-type, the SDK default, and leaves any other the caller set.
def media_headers(point: dict[str, Any] | None, headers: dict[str, Any]) -> dict[str, Any]:
    accept = accept_of(point)
    if accept is not None and not _has_header(headers, "accept"):
        headers["accept"] = accept

    body = vs.getprop(point, "body")
    kind = vs.getprop(body, "kind")
    media = vs.getprop(body, "media")
    if kind in ("raw", "json") and isinstance(media, str) and media != "":
        for key in [k for k in headers if isinstance(k, str) and k.lower() == "content-type"
                    and is_json_media(headers[k])]:
            del headers[key]
        if not _has_header(headers, "content-type"):
            headers["content-type"] = media

    return headers


# Bytes, a file object or a string, sent as they are. A file object can be read
# once, so it is read here, before the first attempt, within maxBuffer, and a
# retry sends the same bytes again.
def raw_body(ctx: ProjectNameContext, sources: Any) -> Any:
    body = sources.get(RAW_BODY) if isinstance(sources, dict) else None
    if body is None or not callable(getattr(body, "read", None)):
        return body, None
    return stream_bytes(ctx, body, getattr(getattr(ctx, "ctrl", None), "signal", None))


# A caller's bare stream, read into memory within maxBuffer and no further.
# Once the signal is set the read is given up, however long the stream stalls.
def stream_bytes(ctx: ProjectNameContext, body: Any, signal: Any = None) -> tuple[bytes | None, Any]:
    if signal is None:
        return _read_within(ctx, body)
    read: dict[str, Any] = {}
    done = threading.Event()

    def run() -> None:
        try:
            read["out"] = _read_within(ctx, body)
        except BaseException as err:
            read["raised"] = err
        done.set()

    if not signal_set(signal):
        threading.Thread(target=run, daemon=True).start()
        while not done.wait(0.02) and not signal_set(signal):
            pass
    if signal_set(signal):
        # A read on another thread can hold the stream's own lock for good.
        threading.Thread(target=_close, args=(body,), daemon=True).start()
        return None, ctx.make_error("request_aborted", "request aborted")
    if "raised" in read:
        raise read["raised"]
    out: tuple[bytes | None, Any] = read["out"]
    return out


def _close(body: Any) -> None:
    close = getattr(body, "close", None)
    if callable(close):
        try:
            close()
        except Exception:
            pass


def _read_within(ctx: ProjectNameContext, body: Any) -> tuple[bytes | None, Any]:
    limit = _max_buffer(ctx)
    chunks: list[bytes] = []
    total = 0
    while True:
        chunk = body.read(min(65536, limit + 1 - total))
        if not chunk:
            return b"".join(chunks), None
        chunk = chunk.encode("utf-8") if isinstance(chunk, str) else bytes(chunk)
        chunks.append(chunk)
        total += len(chunk)
        if limit < total:
            _close(body)
            return None, ctx.make_error(
                "binary_too_large", "A stream given as the body is read into memory before it is "
                "sent, and this one is longer than " + OPTION["limit.buffer"]["path"] + " (" +
                str(limit) + " bytes): send it as client.binary.stream(...), which the binary "
                "feature streams.")


def _max_buffer(ctx: ProjectNameContext) -> int:
    for val in (option(ctx, OPTION["limit.buffer"]),
                vs.getpath(OPTSPEC, OPTION["limit.buffer"]["path"])):
        if isinstance(val, (int, float)) and not isinstance(val, bool) and 0 <= val:
            return int(val)
    return 16777216
