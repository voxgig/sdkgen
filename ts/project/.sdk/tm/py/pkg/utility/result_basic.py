# ProjectName SDK utility: result_basic

from __future__ import annotations
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext
    from projectname_sdk.core.result import ProjectNameResult


def result_basic_util(ctx: ProjectNameContext) -> ProjectNameResult | None:
    response = ctx.response
    result = ctx.result

    if result is not None and response is not None:
        result.status = response.status
        result.status_text = response.status_text

        if result.status >= 400:
            msg = "request: " + str(result.status) + ": " + result.status_text
            if result.err is not None:
                prevmsg = ""
                if hasattr(result.err, "msg") and result.err.msg is not None:
                    prevmsg = result.err.msg
                else:
                    prevmsg = str(result.err)
                result.err = ctx.make_error("request_status", prevmsg + ": " + msg)
            else:
                result.err = ctx.make_error("request_status", msg)
        elif response.err is not None:
            result.err = response.err

    return result
