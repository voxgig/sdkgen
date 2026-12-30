# ProjectName SDK body codec: a raw body read to maxBuffer

from __future__ import annotations
from typing import TYPE_CHECKING

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.response import let_go
from projectname_sdk.utility.media import RAW_BODY
from projectname_sdk.utility.result_body import cancel, max_buffer, read_bounded, read_text
from projectname_sdk.utility.transfer import answered_file

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# A raw success body: text into the record under `$body`, and as the result's
# text; bytes only into a binary handle's read, never into the record.
def read_raw(ctx: ProjectNameContext) -> None:
    response = ctx.response
    result = ctx.result
    transfer = getattr(ctx.ctrl, "transfer", None) if ctx.ctrl is not None else None
    if response is None or result is None:
        return

    if vs.getpath(ctx.point, "response.binary") is True:
        result.body = None
        if isinstance(transfer, dict) and callable(transfer.get("receive")):
            transfer["receive"](ctx, response)
        elif isinstance(transfer, dict) and "read" == transfer.get("direction"):
            # A file is a 200's body; any other answer is its status's error.
            if 200 != response.status:
                let_go(response.stream, response.body)
                err = ctx.make_error("request_status", "request: " + str(response.status) + ": " +
                                     str(getattr(response, "status_text", "") or ""))
                err.status = response.status
                raise err
            try:
                answered_file(ctx, response.headers, True)
            except Exception:
                let_go(response.stream, response.body)
                raise
            transfer["bytes"] = read_bounded(ctx, response, max_buffer(ctx), "binary_too_large", True)
        else:
            cancel(response.body)
        return

    text = read_text(ctx, response)
    result.body = {RAW_BODY: text}
    result.text = text
