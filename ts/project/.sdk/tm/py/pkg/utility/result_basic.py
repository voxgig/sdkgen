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
# credential names the options the set takes that the client has not set,
# and the feature it needed that is off, or says auth is switched off. No
# mark, no hint.
def _credential_hint(ctx: ProjectNameContext, status: int) -> str:
    out = getattr(ctx, "out", None)
    mark = out.get("credential") if isinstance(out, dict) else None
    mark = mark if isinstance(mark, dict) else {}
    needs = mark.get("needs")
    needs = needs if isinstance(needs, list) else []
    unset = mark.get("unset")
    unset = [str(n) for n in unset] if isinstance(unset, list) else []
    if status not in (401, 403) or mark.get("sent") is not False or 0 == len(needs):
        return ""
    if mark.get("off") is True:
        return ": auth is switched off for this client"
    named = ", ".join(unset[:-1]) + " and " + unset[-1] if 2 < len(unset) else " and ".join(unset)
    missing = ([] if 0 == len(unset) else
               ["the " + named + (" options are" if 1 < len(unset) else " option is") + " not set"]) + \
        (["the " + mark["feature"] + " feature is not active"]
         if isinstance(mark.get("feature"), str) else [])
    return "" if 0 == len(missing) else ": " + (", and " if 1 < len(unset) else " and ").join(missing)
