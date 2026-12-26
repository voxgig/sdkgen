# ProjectName SDK utility: prepare_body

from __future__ import annotations
from typing import TYPE_CHECKING, Any

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.binary_source import BodyPlan, in_memory, is_source
from projectname_sdk.utility.binary import lift_sources
from projectname_sdk.utility.media import RAW_BODY, is_raw_request, raw_body
from projectname_sdk.utility.prepare_headers import drop_headers, own_names, placed

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def prepare_body_util(ctx: ProjectNameContext) -> Any:
    op = ctx.op
    kind = vs.getpath(ctx.point, "body.kind")
    body: Any = None

    if op.input == "data":
        refused = lift_sources(ctx)
        if refused is not None:
            return ctx.utility.make_error(ctx, refused)

        if is_raw_request(ctx.point):
            raw = (ctx.sources or {}).get(RAW_BODY)
            if in_memory(raw):
                return raw.data
            if is_source(raw):
                return BodyPlan([raw], raw.type)
            data, err = raw_body(ctx, ctx.sources)
            return ctx.utility.make_error(ctx, err) if err is not None else data

        body = ctx.utility.transform_request(ctx)

        if kind in ("form", "multipart"):
            return _encode_body(ctx, kind, body)
    else:
        fields = vs.getprop(ctx.point, "fields") if ctx.point is not None else None
        if isinstance(fields, list) and 0 < len(fields):
            body = _match_body(ctx, fields)

    return _undeclared_body(ctx, body) if "none" == kind else body


# The definition declares no body, so one goes out only where the call gives more
# than the operation's arguments. Without one, no content type is left to declare it.
def _undeclared_body(ctx: ProjectNameContext, body: Any) -> Any:
    if not vs.isempty(body):
        return body
    if ctx.spec is not None and placed("header", "content-type") not in own_names(ctx):
        drop_headers(ctx.spec.headers, ["content-type"])
    return None


# The encoded body, with its content type replacing any the headers carry:
# a multipart boundary is the encoder's alone to choose.
def _encode_body(ctx: ProjectNameContext, kind: str, data: Any) -> Any:
    encode = (ctx.utility.codec or {}).get(kind)
    if not callable(encode):
        return ctx.utility.make_error(ctx, ctx.make_error(
            "body_codec_missing", "This SDK was generated without a " + kind + " encoder."))

    encoded, err = encode(ctx, data, ctx.sources or {})
    if err is not None:
        return ctx.utility.make_error(ctx, err)

    headers = ctx.spec.headers if ctx.spec is not None else None
    if isinstance(headers, dict):
        for key in [k for k in headers if isinstance(k, str) and "content-type" == k.lower()]:
            del headers[key]
        headers["content-type"] = encoded["type"]

    return encoded["body"]


# A list, load or remove routed to a method with a body sends the match
# fields that body declares, never a path parameter, and never a header,
# cookie or query argument the body does not also declare as a field.
def _match_body(ctx: ProjectNameContext, fields: list[Any]) -> dict[str, Any]:
    point = ctx.point
    params = vs.getprop(point, "params")
    routed = list(params) if isinstance(params, list) else []
    for kind in ("params", "header", "cookie", "query"):
        defs = vs.getpath(point, "args." + kind)
        if isinstance(defs, list):
            routed += [vs.getprop(ad, "name") for ad in defs
                       if kind == "params" or vs.getprop(ad, "field") is not True]

    body: dict[str, Any] = {}
    for name in fields:
        val = vs.getprop(ctx.reqmatch or {}, name)
        if val is not None and name != "$action" and name not in routed:
            body[name] = val
    return body
