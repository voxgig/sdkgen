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
            msg = ("request: " + str(result.status) + ": " + result.status_text +
                   _credential_hint(ctx, result.status))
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


# A 401 or 403 to a request the auth step marked as sent without a
# credential says so, and names the options that set one. No mark, no hint.
def _credential_hint(ctx: ProjectNameContext, status: int) -> str:
    out = getattr(ctx, "out", None)
    mark = out.get("credential") if isinstance(out, dict) else None
    mark = mark if isinstance(mark, dict) else {}
    needs = mark.get("needs") if isinstance(mark.get("needs"), list) else []
    if status not in (401, 403) or mark.get("sent") is not False or 0 == len(needs):
        return ""
    return ": no credential was sent: " + (
        "auth is switched off for this client" if mark.get("off") is True else
        "set the " + " and ".join(str(n) for n in needs) + " option" +
        ("s" if 1 < len(needs) else "") + " to send one")
