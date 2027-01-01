# ProjectName SDK utility: make_request

from __future__ import annotations
from typing import TYPE_CHECKING, Any
from projectname_sdk.core.control import signal_set
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.binary_source import BodyPlan
from projectname_sdk.utility.transfer import cancel_body, register_location

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def make_request_util(ctx: ProjectNameContext) -> tuple[ProjectNameResponse | None, Any]:
    pre = ctx.out.get("request")
    if pre is not None:
        # A feature hook may short-circuit with an error (see make_point).
        if isinstance(pre, Exception):
            return None, pre
        return pre, None

    spec = ctx.spec
    utility = ctx.utility

    response = ProjectNameResponse({})
    result = ProjectNameResult({})
    ctx.result = result

    if spec is None:
        return None, ctx.make_error("request_no_spec",
            "Expected context spec property to be defined.")

    fetchdef, err = utility.make_fetch_def(ctx)
    if err is not None:
        response.err = err
        ctx.response = response
        spec.step = "postrequest"
        return response, None

    # The transfer record later holds a read's bytes: the record never has it.
    if ctx.ctrl.explain is not None:
        ctx.ctrl.explain["fetchdef"] = {k: v for k, v in fetchdef.items()
                                        if k not in ("transfer", "reopen")}

    # What the transport is handed, for the hooks after this step.
    ctx.out["fetchdef"] = fetchdef

    spec.step = "prerequest"

    url = fetchdef.get("url", "")
    signal = getattr(ctx.ctrl, "signal", None)
    if signal_set(signal):
        fetched, fetch_err = None, True
    else:
        ready = (getattr(ctx.ctrl, "transfer", None) or {}).get("ready")

        def ask() -> Any:
            return utility.fetcher(ctx, url, fetchdef)

        fetched, fetch_err = ready(ctx, fetchdef.get("method"), ask) if callable(ready) else ask()

    # The transport runs to its end: a request whose signal was set meanwhile
    # is cancelled, whatever the transport returned for it.
    if signal_set(signal):
        cancel_body(fetched)
        response.err = ctx.make_error("request_aborted", "request aborted")
    elif fetch_err is not None:
        cancel_body(fetched)
        response.err = fetch_err
    elif fetched is None:
        response = ProjectNameResponse({
            "err": ctx.make_error("request_no_response", "response: undefined"),
        })
    elif isinstance(fetched, dict):
        ctx.out["answer_url"] = fetched.get("url") or url
        register_location(ctx, url, fetched)
        response = ProjectNameResponse(fetched)
    else:
        response.err = ctx.make_error("request_invalid_response", "response: invalid type")

    # A source that failed while the transport read it says why; the
    # transport's own report names only itself.
    failure = getattr(spec.body, "failure", None) if isinstance(spec.body, BodyPlan) else None
    if failure is not None and response.err is not None and not signal_set(signal):
        response.err = failure

    # A source the request did not take to its end is let go.
    if isinstance(spec.body, BodyPlan):
        spec.body.release()

    spec.step = "postrequest"
    ctx.response = response

    return response, None
