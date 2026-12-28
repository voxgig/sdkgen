# ProjectName SDK utility: result_body

from __future__ import annotations
from typing import TYPE_CHECKING, Any, Iterator

import json
import re

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from projectname_sdk.core.binary_source import is_bytes, to_bytes
from projectname_sdk.core.response import let_go
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.media import (
    RAW_BODY, header_value, is_binary_response, is_event_stream, json_text)
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.transfer import (
    body_failure, header_integer, length_failure, numeric_option)

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext
    from projectname_sdk.core.response import ProjectNameResponse
    from projectname_sdk.core.result import ProjectNameResult


PREVIEW_LENGTH = 160

# What an error answer to a file point is read to; the rest is never read.
ERROR_BODY_MAX = 65536


def result_body_util(ctx: ProjectNameContext) -> ProjectNameResult | None:
    response = ctx.response
    result = ctx.result

    if result is not None:
        raw = (getattr(ctx.utility, "codec", None) or {}).get("raw")
        if response is not None and "raw" == vs.getpath(ctx.point, "response.kind") and \
                callable(raw) and result.err is None and response.err is None and \
                result.status < 400:
            raw(ctx)
            return result
        if response is not None and vs.getpath(ctx.point, "response.binary") is True and \
                400 <= result.status:
            text = _bounded_text(response, ERROR_BODY_MAX)
            try:
                result.body = None if "" == text.strip() else json.loads(json_text(text))
            except ValueError:
                pass
            return result
        if response is not None and response.body is not None and result.err is None and \
                event_answer(ctx, result.status, response.headers):
            _read_events(ctx, response, result)
            return result
        if response is not None and response.json_func is not None and \
                (response.body is not None or getattr(response, "json_only", False)):
            json_data = response.json_func()
            result.body = json_data
        elif response is not None and result.err is not None:
            let_go(response.stream, response.body)
        if response is not None and isinstance(response.body, str):
            result.text = response.body
        if response is not None and getattr(response, "unreadable", False):
            sent = ctx.spec.headers if ctx.spec is not None else None
            result.err = unreadable_body(ctx, result.status, result.headers, response.body,
                                         sent, result.err)

    return result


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
    data = read_bounded(ctx, response, max_buffer(ctx), "response_too_large")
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


# Cleaned whole: a secret the bound would split could leave its prefix.
def _preview(ctx: ProjectNameContext, text: Any) -> str:
    flat = ctx.utility.clean(ctx, re.sub(r"\s+", " ", str(text)).strip())
    flat = str(flat)
    return flat[:PREVIEW_LENGTH] + "..." if len(flat) > PREVIEW_LENGTH else flat


# A body's first max bytes as text; the rest is never read, and the body is
# let go.
def _bounded_text(response: Any, limit: int) -> str:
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
