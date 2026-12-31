# ProjectName SDK utility: make_fetch_def

from __future__ import annotations
from typing import TYPE_CHECKING, Any

from projectname_sdk.core.binary_source import BodyPlan
from projectname_sdk.utility.media import request_body
from projectname_sdk.utility.param import given_name, query_arg
from projectname_sdk.utility.plain import name_map, plain, textless
from projectname_sdk.utility.prepare_headers import carried_args, drop_headers, own_names, placed
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext
    from projectname_sdk.core.spec import ProjectNameSpec


def make_fetch_def_util(ctx: ProjectNameContext) -> tuple[dict[str, Any] | None, Exception | None]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("fetchdef_no_spec",
            "Expected context spec property to be defined.")

    from projectname_sdk.core.result import ProjectNameResult
    if ctx.result is None:
        ctx.result = ProjectNameResult({})

    spec.step = "prepare"

    # A hook may have set these.
    spec.params = plain(spec.params)
    spec.query = plain(getattr(spec, "query", None))

    refused = _refused_text(ctx, spec)
    if refused is not None:
        return None, refused

    url, err = ctx.utility.make_url(ctx)
    if err is not None:
        return None, err

    spec.url = url
    _drop_unused_type(ctx, spec)

    fetchdef: dict[str, Any] = {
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
        body = request_body(ctx.point, spec.body)
        if isinstance(body, ValueError):
            # The error holds a copy of the body, which one that holds itself would never end.
            spec.body = plain(spec.body)
            return None, ctx.make_error("request_body_encode", str(body))
        fetchdef["body"] = body

    return fetchdef, None


# The refusal of a value that the URL or a header has no text for, by the name
# its call gives it. A GraphQL operation's parameters travel in its body.
def _refused_text(ctx: ProjectNameContext, spec: ProjectNameSpec) -> Exception | None:
    point = ctx.point
    alias = vs.getprop(point, "alias") or {}
    params = {} if "graphql" == vs.getprop(point, "kind") else spec.params or {}

    given = [(given_name(ctx, name, alias.get(name)), val, False) for name, val in params.items()]
    for wire, val in (spec.query or {}).items():
        arg = query_arg(point, wire)
        given.append((given_name(ctx, arg.get("name") or wire, wire), val, "deepObject" == arg.get("style")))
    given += [(name, val, False) for kind in ("header", "cookie") for name, _wire, val in carried_args(ctx, kind)]
    for headers in (getattr(ctx.ctrl, "headers", None), spec.headers):
        given += [(name, val, False) for name, val in (name_map(headers) or {}).items()]

    for name, val, deep in given:
        found = textless(val, [str(name)], deep=deep)
        if found is not None:
            # The error holds a copy of the headers, which one that holds itself would never end.
            spec.headers = plain(spec.headers)
            return ctx.make_error("request_param_encode", 'the value of "' + ".".join(found[0]) +
                                  '" has no text (' + found[1] + ")")
    return None


# A server may refuse a content type without a body. None does for a GET or a
# HEAD, which keep the client's, and a call that passes a type itself keeps it.
def _drop_unused_type(ctx: ProjectNameContext, spec: ProjectNameSpec) -> None:
    bare = spec.body is None and spec.method not in ("GET", "HEAD")
    if bare and placed("header", "content-type") not in own_names(ctx):
        drop_headers(spec.headers, ["content-type"])


# A body streamed from its sources: sized where every part is, and opened
# again for another attempt only where every source can be read again.
def _plan_body(ctx: ProjectNameContext, plan: BodyPlan, fetchdef: dict[str, Any]) -> None:
    fetchdef["body"] = plan.open(ctx)
    headers = {k: v for k, v in (fetchdef.get("headers") or {}).items()
               if "content-length" != str(k).lower()}
    if plan.size is not None:
        headers["content-length"] = str(plan.size)
    fetchdef["headers"] = headers
    if ctx.spec is not None:
        ctx.spec.headers = headers
    if plan.replayable:
        fetchdef["reopen"] = lambda: plan.open(ctx)
