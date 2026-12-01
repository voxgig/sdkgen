# ProjectName SDK utility: make_fetch_def

from __future__ import annotations
from projectname_sdk.core.binary_source import BodyPlan
from projectname_sdk.utility.media import request_body


def make_fetch_def_util(ctx):
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("fetchdef_no_spec",
            "Expected context spec property to be defined.")

    from projectname_sdk.core.result import ProjectNameResult
    if ctx.result is None:
        ctx.result = ProjectNameResult({})

    spec.step = "prepare"

    url, err = ctx.utility.make_url(ctx)
    if err is not None:
        return None, err

    spec.url = url

    fetchdef = {
        "url": url,
        "method": spec.method,
        "headers": spec.headers,
    }

    if getattr(ctx, "transfer", None) is not None:
        fetchdef["transfer"] = ctx.transfer

    # The core read, without the binary feature, asks for the bytes as stored.
    transfer = getattr(ctx, "transfer", None)
    if isinstance(transfer, dict) and "read" == transfer.get("direction") and \
            not callable(transfer.get("receive")):
        headers = {k: v for k, v in (fetchdef.get("headers") or {}).items()
                   if "accept-encoding" != str(k).lower()}
        headers["accept-encoding"] = "identity"
        fetchdef["headers"] = headers

    if getattr(ctx.ctrl, "signal", None) is not None:
        fetchdef["signal"] = ctx.ctrl.signal

    if isinstance(spec.body, BodyPlan):
        if spec.body.spent:
            return None, ctx.make_error("binary_source_spent", "A stream source is read once, and "
                                        "this one has been: build a new one to send it again.")
        _plan_body(ctx, spec.body, fetchdef)
    elif spec.body is not None:
        fetchdef["body"] = request_body(ctx.point, spec.body)

    return fetchdef, None


# A body streamed from its sources: sized where every part is, and opened
# again for another attempt only where every source can be read again.
def _plan_body(ctx, plan, fetchdef):
    fetchdef["body"] = plan.open(ctx)
    headers = {k: v for k, v in (fetchdef.get("headers") or {}).items()
               if "content-length" != str(k).lower()}
    if plan.size is not None:
        headers["content-length"] = str(plan.size)
    fetchdef["headers"] = headers
    ctx.spec.headers = headers
    if plan.replayable:
        fetchdef["reopen"] = lambda: plan.open(ctx)
