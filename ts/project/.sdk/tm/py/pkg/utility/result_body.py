# ProjectName SDK utility: result_body

from __future__ import annotations
from typing import TYPE_CHECKING, Any

import json
import re

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from projectname_sdk.utility.media import header_value, is_binary_response, json_text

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
        if response is not None and response.json_func is not None and \
                (response.body is not None or getattr(response, "json_only", False)):
            json_data = response.json_func()
            result.body = json_data
        if response is not None and isinstance(response.body, str):
            result.text = response.body
        if response is not None and getattr(response, "unreadable", False):
            sent = ctx.spec.headers if ctx.spec is not None else None
            result.err = unreadable_body(ctx, result.status, result.headers, response.body,
                                         sent, result.err)

    return result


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
        for body in (getattr(response, "stream", None), getattr(response, "body", None)):
            close = getattr(body, "close", None)
            if callable(close):
                try:
                    close()
                except Exception:
                    pass
    return data.decode("utf-8", errors="replace")
