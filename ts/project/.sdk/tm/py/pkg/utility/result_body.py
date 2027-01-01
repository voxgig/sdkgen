# ProjectName SDK utility: result_body

from __future__ import annotations
from typing import TYPE_CHECKING, Any, Callable, Iterator

import json
import re

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from projectname_sdk.core.binary_source import is_bytes, to_bytes
from projectname_sdk.core.control import signal_set
from projectname_sdk.core.response import ProjectNameResponse, let_go
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.media import (
    RAW_BODY, TextJson, has_body, header_value, is_binary_response, is_event_stream, json_text)
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.transfer import (
    body_failure, header_integer, length_failure, numeric_option)

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext
    from projectname_sdk.core.result import ProjectNameResult


PREVIEW_LENGTH = 160

# What an error answer to a file point is read to; the rest is never read.
ERROR_BODY_MAX = 65536


def result_body_util(ctx: ProjectNameContext) -> ProjectNameResult | None:
    response = ctx.response
    result = ctx.result

    if result is not None:
        reader = "" if response is None else answer_reader(ctx, result.status, response.headers)[0]
        raw = (getattr(ctx.utility, "codec", None) or {}).get("raw")
        if response is not None and reader in ("text", "file") and callable(raw) and \
                result.err is None and response.err is None:
            raw(ctx)
            return result
        if response is not None and "failed" == reader:
            text = bounded_text(response, ERROR_BODY_MAX)
            try:
                result.body = None if "" == text.strip() else json.loads(json_text(text))
            except ValueError:
                pass
            return result
        if response is not None and response.body is not None and result.err is None and \
                "events" == reader:
            try:
                _read_events(ctx, response, result)
            except Exception as err:
                result.err = _read_error(ctx, result.status, result.headers, err)
            return result
        sent = ctx.spec.headers if ctx.spec is not None else None
        raised = False
        if response is not None and response.json_func is not None and \
                (response.body is not None or getattr(response, "json_only", False)):
            try:
                result.body = response.json_func()
            except Exception as err:
                raised = True
                result.err = body_error(ctx, result.status, result.headers, sent, result.err, err)
        elif response is not None and result.err is not None:
            let_go(response.stream, response.body)
        if response is not None and isinstance(response.body, str):
            result.text = response.body
        if response is not None and not raised and getattr(response, "unreadable", False):
            result.err = unreadable_body(ctx, result.status, result.headers, response.body,
                                         sent, result.err)

    return result


# Which reader takes an answer's body, and the most bytes it takes: none of a
# text whose stated length is past the bound, and of a longer one the byte
# that refuses it. A raw request reads every answer whole.
def answer_reader(ctx: ProjectNameContext, status: int, headers: Any) -> tuple[str, int]:
    file = vs.getpath(ctx.point, "response.binary") is True
    if file and 400 <= status:
        return "failed", ERROR_BODY_MAX
    text = "raw" == vs.getpath(ctx.point, "response.kind") and status < 400
    if text and file:
        return "file", 0
    if not text and ("direct" in ctx.out or not event_answer(ctx, status, headers)):
        return "json", 0
    most = max_buffer(ctx)
    length, unfit = header_integer(headers, "content-length")
    return "text" if text else "events", 0 if unfit or most < (length or 0) else most + 1


# An answer whose body is read now, as far as its reader takes it or until it
# is late, and read again by whoever comes next, the failure of this read
# included. The body is still let go once.
def read_ahead(ctx: ProjectNameContext, res: Any, late: Callable[[], bool]) -> Any:
    if not isinstance(res, dict):
        return res
    response = ProjectNameResponse(res)
    if response.status in (204, 304) or 0 == header_integer(response.headers, "content-length")[0]:
        return res
    reader, takes = answer_reader(ctx, response.status, response.headers)
    source = response.stream
    if source is None and reader in ("text", "events") and not isinstance(response.body, str) and \
            not is_bytes(response.body):
        source = response.body
    if response.json_func is not None and has_body(res) and \
            ("json" == reader or ("events" == reader and response.stream is None)):
        return res if isinstance(res.get("json"), TextJson) else \
            dict(res, json=_kept(response.json_func))
    if source is None or 0 == takes:
        return res
    held = _HeldBody(source)
    held.fill(takes, late)
    return dict(res, **{name: held for name in ("stream", "body") if res.get(name) is source})


# A read made now, its value or its failure for every later call.
def _kept(read: Callable[[], Any]) -> Callable[[], Any]:
    value, failed = None, None
    try:
        value = read()
    except Exception as err:
        failed = err

    def again() -> Any:
        if failed is not None:
            raise failed
        return value

    return again


# What was read of a body, then the failure that came or what is still
# unread. Its source is let go once.
class _HeldBody:
    def __init__(self, source: Any) -> None:
        self._source = source
        self._chunks = _chunks(source)
        self._ahead = bytearray()
        self._failed: Exception | None = None
        self._ended = False

    def _take(self) -> None:
        try:
            chunk = next(self._chunks, None)
            self._ended = chunk is None
            if chunk is not None:
                self._ahead += to_bytes(chunk)
        except Exception as err:
            self._failed = err

    def _open(self) -> bool:
        return self._failed is None and not self._ended

    def fill(self, takes: int, late: Callable[[], bool]) -> None:
        while self._open() and len(self._ahead) < takes and not late():
            self._take()

    def read(self, size: int = -1) -> bytes:
        whole = size is None or size < 0
        while self._open() and (whole or not self._ahead):
            self._take()
        if self._failed is not None and (whole or not self._ahead):
            raise self._failed
        most = len(self._ahead) if whole else size
        out = bytes(self._ahead[:most])
        del self._ahead[:most]
        return out

    # The failure holds the frames of its read, and so the connection.
    def close(self) -> None:
        source, self._source, self._failed = self._source, None, None
        let_go(source, None)


# An event stream where the model gives JSON. A list keeps its error: a
# stream is no list of records.
def event_answer(ctx: ProjectNameContext, status: int, headers: Any) -> bool:
    return "list" != getattr(ctx.op, "name", None) and \
        "raw" != vs.getpath(ctx.point, "response.kind") and is_event_stream(status, headers)


# An event stream's text as the record. JSON sent under this type is read as
# JSON. A stream is read once, so its text comes first.
def _read_events(ctx: ProjectNameContext, response: ProjectNameResponse,
                 result: ProjectNameResult) -> None:
    if response.stream is None and response.json_func is not None:
        try:
            result.body = response.json_func()
        except ValueError:
            pass
    if result.body is not None:
        result.text = response.body if isinstance(response.body, str) else None
        return
    result.text = read_text(ctx, response)
    try:
        result.body = json.loads(json_text(result.text))
    except ValueError:
        pass
    if result.body is None:
        result.body = {RAW_BODY: result.text}


# Whether the record is an event stream's text, which no response transform reads.
def event_record(ctx: ProjectNameContext) -> bool:
    response, result = ctx.response, ctx.result
    return response is not None and result is not None and isinstance(result.body, dict) and \
        isinstance(result.body.get(RAW_BODY), str) and \
        event_answer(ctx, result.status, response.headers)


# The whole body as text, within the bound.
def read_text(ctx: ProjectNameContext, response: ProjectNameResponse) -> str:
    try:
        data = read_bounded(ctx, response, max_buffer(ctx), "response_too_large")
    except Exception as err:
        raise _read_error(ctx, response.status, response.headers, err)
    return data.decode("utf-8", errors="replace")


DEFAULT_MAX_BUFFER = 16777216

_CHUNK = 65536


def max_buffer(ctx: ProjectNameContext) -> int:
    path = OPTION["limit.buffer"]["path"]
    limit: int = numeric_option(option(ctx, OPTION["limit.buffer"]),
                                numeric_option(vs.getpath(OPTSPEC, path), DEFAULT_MAX_BUFFER))
    return limit


def cancel(body: Any) -> None:
    close = getattr(body, "close", None)
    if callable(close):
        try:
            close()
        except Exception:
            pass


def _too_large(ctx: ProjectNameContext, code: str, limit: int, declared: int | None = None) -> Exception:
    what = "is longer than" if declared is None else "of " + str(declared) + " bytes exceeds"
    return ctx.make_error(code, "response: body " + what + " " + OPTION["limit.buffer"]["path"] +
                          " (" + str(limit) + " bytes)")


def _chunks(body: Any) -> Iterator[Any]:
    read = getattr(body, "read", None)
    if callable(read):
        while True:
            chunk = read(_CHUNK)
            if not chunk:
                return
            yield chunk
    else:
        yield from body


# The whole body, refused past the bound: by its declared length before a
# byte is read, else by the count as it arrives. A file is held to its
# declared length as well, and a failed read of it is the SDK's.
def read_bounded(ctx: ProjectNameContext, response: ProjectNameResponse, limit: int, code: str,
                 file: bool = False) -> bytes:
    body = response.stream if getattr(response, "stream", None) is not None else response.body
    declared, unfit = header_integer(response.headers, "content-length")

    if unfit or (declared is not None and limit < declared):
        cancel(body)
        raise _too_large(ctx, code, limit, declared)

    parts: list[bytes] = []
    count = 0
    refused = None
    try:
        whole = body is None or isinstance(body, str) or is_bytes(body)
        chunks = iter([] if body is None else [body]) if whole else _chunks(body)
        for chunk in chunks:
            data = to_bytes(chunk)
            count += len(data)
            if limit < count:
                refused = _too_large(ctx, code, limit)
                raise refused
            if file:
                refused = length_failure(ctx, count, declared, False)
                if refused is not None:
                    raise refused
            parts.append(data)
    except Exception as err:
        if file and err is not refused:
            raise body_failure(ctx, err, count, declared)
        raise
    finally:
        cancel(body)
    if file:
        short = length_failure(ctx, count, declared, True)
        if short is not None:
            raise short
    return b"".join(parts)


# A body that is not JSON. An HTTP failure keeps its own error, with the
# response described; otherwise the code tells a wrong content type from
# malformed JSON.
def unreadable_body(ctx: ProjectNameContext, status: int, headers: Any, text: Any,
                    sent: Any, failed: Any) -> Any:
    ctype = header_value(headers, "content-type")
    agent = ctx.utility.clean(ctx, header_value(sent, "user-agent")) or "transport default"
    # Only text is quoted: bytes are a file's.
    quoted = text is not None and not is_binary_response(getattr(ctx, "point", None), ctype)
    detail = ("HTTP " + str(status) + ", content-type " + (ctype or "none") +
              ", user-agent " + str(agent) +
              (", body: " + _preview(ctx, text) if quoted else ""))

    if failed is not None:
        if isinstance(failed, str):
            return failed + " (" + detail + ")"
        message = str(failed) + " (" + detail + ")"
        if hasattr(failed, "msg"):
            failed.msg = message
        failed.args = (message,)
        return failed

    if "" == ctype or "json" in ctype.lower():
        return ctx.make_error("response_json_invalid",
                              "response: body is not valid JSON (" + detail + ")")
    return ctx.make_error("response_content_type",
                          "response: expected JSON, got " + ctype + " (" + detail + ")")


# What a transport's json raised, as a call reports it. Each JSON library has a
# JSONDecodeError of its own.
def body_error(ctx: ProjectNameContext, status: int, headers: Any, sent: Any, failed: Any,
               err: Exception) -> Any:
    if isinstance(err, UnicodeDecodeError) or \
            "JSONDecodeError" in [cls.__name__ for cls in type(err).__mro__]:
        return unreadable_body(ctx, status, headers, None, sent, failed)
    return _read_error(ctx, status, headers, err) if failed is None else failed


# A body that stopped before its end, named by the failure's kind alone: its
# message can carry a value.
def _read_error(ctx: ProjectNameContext, status: int, headers: Any, err: Exception) -> Any:
    if getattr(err, "is_sdk_error", False):
        return err
    if signal_set(getattr(getattr(ctx, "ctrl", None), "signal", None)):
        return ctx.make_error("request_aborted", "request: aborted by the caller's signal")
    out = ctx.make_error("response_body_read", "response: body could not be read (" +
                         type(err).__name__ + ") (HTTP " + str(status) + ", content-type " +
                         (header_value(headers, "content-type") or "none") + ")")
    out.__cause__ = err
    return out


# Cleaned whole: a secret the bound would split could leave its prefix.
def _preview(ctx: ProjectNameContext, text: Any) -> str:
    flat = ctx.utility.clean(ctx, re.sub(r"\s+", " ", str(text)).strip())
    flat = str(flat)
    return flat[:PREVIEW_LENGTH] + "..." if len(flat) > PREVIEW_LENGTH else flat


# What an answer that carries no file says of it: the start of a text body, and
# none of any other.
def answer_detail(ctx: ProjectNameContext, response: Any) -> str:
    ctype = header_value(response.headers, "content-type")
    text = ""
    if is_binary_response(None, ctype):
        let_go(getattr(response, "stream", None), getattr(response, "body", None))
    else:
        text = bounded_text(response, ERROR_BODY_MAX)
    return "HTTP " + str(response.status) + ", content-type " + (ctype or "none") + \
        ("" if "" == text.strip() else ", body: " + _preview(ctx, text))


# A body's first max bytes as text; the rest is never read, and the body is
# let go.
def bounded_text(response: Any, limit: int) -> str:
    source = response.stream if getattr(response, "stream", None) is not None else response.body
    data = b""
    try:
        if isinstance(source, str):
            data = source.encode("utf-8")[:limit]
        elif isinstance(source, (bytes, bytearray)):
            data = bytes(source[:limit])
        elif callable(getattr(source, "read", None)):
            while len(data) < limit:
                chunk = source.read(limit - len(data))
                if not chunk:
                    break
                data += chunk if isinstance(chunk, bytes) else str(chunk).encode("utf-8")
    except Exception:
        pass
    finally:
        let_go(getattr(response, "stream", None), getattr(response, "body", None))
    return data.decode("utf-8", errors="replace")
