# ProjectName SDK utility: make_error

from __future__ import annotations
from typing import TYPE_CHECKING, Any
from projectname_sdk.core.operation import ProjectNameOperation
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.control import ProjectNameControl
from projectname_sdk.core.error import ProjectNameError

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def make_error_util(ctx: ProjectNameContext | None, err: Any) -> Any:
    if ctx is None:
        from projectname_sdk.core.context import ProjectNameContext
        ctx = ProjectNameContext({}, None)

    op = ctx.op
    if op is None:
        op = ProjectNameOperation({})
    opname = op.name
    if opname == "" or opname == "_":
        opname = "unknown operation"

    result = ctx.result
    if result is None:
        result = ProjectNameResult({})
    result.ok = False

    if err is None:
        err = result.err
    if err is None:
        err = ctx.make_error("unknown", "unknown error")

    errmsg = ""
    if isinstance(err, ProjectNameError):
        errmsg = err.msg
    elif hasattr(err, "msg") and err.msg is not None:
        errmsg = err.msg
    elif isinstance(err, str):
        errmsg = err
    else:
        errmsg = str(err)

    msg = "ProjectNameSDK: " + opname + ": " + errmsg
    msg = ctx.utility.clean(ctx, msg)

    result.err = None

    spec = ctx.spec

    sdk_err = ProjectNameError(
        err.code if isinstance(err, ProjectNameError) else "", msg, ctx)

    # The context stays reachable for a debugger (a slot on the error), and
    # the error itself is cleaned in place; result and spec are cleaned
    # COPIES, so masking them cannot mask the pipeline's own objects.
    ctx.utility.clean(ctx, sdk_err)
    # A failed download's resume token travels with its own error.
    if isinstance(getattr(err, "resume", None), dict):
        sdk_err.resume = ctx.utility.clean(ctx, err.resume)
    if isinstance(getattr(err, "timeout", None), dict):
        sdk_err.timeout = ctx.utility.clean(ctx, err.timeout)
    sdk_err.result = ctx.utility.clean(ctx, result)
    sdk_err.spec = ctx.utility.clean(ctx, spec)

    if ctx.ctrl.explain is not None:
        ctx.ctrl.explain["err"] = {"message": msg}

    # Promote the HTTP status to the top level, so a consumer can branch on
    # `err.status` / `err.not_found` instead of reaching into `err.result`.
    sdk_err.status = -1 if result.status is None else result.status

    ctx.ctrl.err = sdk_err

    # Fire PreUnexpected so features hooked on it close/record error paths that
    # never reach PreDone (e.g. a PrePoint short-circuit). Fires after
    # ctx.ctrl.err is set so hooks can read the error; features guard against
    # double-recording when PreDone already fired.
    if getattr(ctx, "utility", None) is not None and \
            callable(getattr(ctx.utility, "feature_hook", None)):
        ctx.unexpected_fired = True
        ctx.utility.feature_hook(ctx, "PreUnexpected")

    if ctx.ctrl.throw_err is False:
        return result.resdata

    raise sdk_err
