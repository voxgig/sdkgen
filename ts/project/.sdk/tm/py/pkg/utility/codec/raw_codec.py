# ProjectName SDK body codec: a raw body read to maxBuffer

from __future__ import annotations
from typing import TYPE_CHECKING, Any, Iterator

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.binary_source import is_bytes, to_bytes
from projectname_sdk.utility.media import RAW_BODY
from projectname_sdk.schema import OPTSPEC
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.transfer import (
    answered_file, body_failure, header_integer, length_failure, numeric_option)

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext
    from projectname_sdk.core.response import ProjectNameResponse


DEFAULT_MAX_BUFFER = 16777216

_CHUNK = 65536


def max_buffer(ctx: ProjectNameContext) -> int:
    path = OPTION["limit.buffer"]["path"]
    limit: int = numeric_option(option(ctx, OPTION["limit.buffer"]),
                                numeric_option(vs.getpath(OPTSPEC, path), DEFAULT_MAX_BUFFER))
    return limit


def _cancel(body: Any) -> None:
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
        _cancel(body)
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
        _cancel(body)
    if file:
        short = length_failure(ctx, count, declared, True)
        if short is not None:
            raise short
    return b"".join(parts)


# A raw success body: text into the record under `$body`, and as the result's
# text; bytes only into a binary handle's read, never into the record.
def read_raw(ctx: ProjectNameContext) -> None:
    response = ctx.response
    result = ctx.result
    transfer = getattr(ctx.ctrl, "transfer", None) if ctx.ctrl is not None else None
    limit = max_buffer(ctx)
    if response is None or result is None:
        return

    if vs.getpath(ctx.point, "response.binary") is True:
        result.body = None
        if isinstance(transfer, dict) and callable(transfer.get("receive")):
            transfer["receive"](ctx, response)
        elif isinstance(transfer, dict) and "read" == transfer.get("direction"):
            # A file is a 200's body; any other answer is its status's error.
            if 200 != response.status:
                _cancel(response.stream)
                _cancel(response.body)
                err = ctx.make_error("request_status", "request: " + str(response.status) + ": " +
                                     str(getattr(response, "status_text", "") or ""))
                err.status = response.status
                raise err
            try:
                answered_file(ctx, response.headers, True)
            except Exception:
                _cancel(response.stream)
                _cancel(response.body)
                raise
            transfer["bytes"] = read_bounded(ctx, response, limit, "binary_too_large", True)
        else:
            _cancel(response.body)
        return

    data = read_bounded(ctx, response, limit, "response_too_large")
    text = data.decode("utf-8", errors="replace")
    result.body = {RAW_BODY: text}
    result.text = text
