# ProjectName SDK utility: make_fetch_def

from __future__ import annotations
from typing import TYPE_CHECKING, Any
from projectname_sdk.utility.media import request_body

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def make_fetch_def_util(ctx: ProjectNameContext) -> tuple[dict[str, Any] | None, Exception | None]:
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

    fetchdef: dict[str, Any] = {
        "url": url,
        "method": spec.method,
        "headers": spec.headers,
    }

    if getattr(ctx.ctrl, "signal", None) is not None:
        fetchdef["signal"] = ctx.ctrl.signal

    if spec.body is not None:
        fetchdef["body"] = request_body(ctx.point, spec.body)

    return fetchdef, None
