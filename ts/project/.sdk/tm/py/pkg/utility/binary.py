# ProjectName SDK utility: binary

from __future__ import annotations
from typing import TYPE_CHECKING, Any

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.binary_source import source_at
from projectname_sdk.utility.media import RAW_BODY
from projectname_sdk.utility.plain import iterators, plain

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# The data keys whose values are file content: a multipart or form body's
# binary fields, and the whole of a raw body.
def binary_names(point: dict[str, Any] | None) -> list[str]:
    body = vs.getprop(point, "body")
    kind = vs.getprop(body, "kind")
    if "raw" == kind:
        return [RAW_BODY]
    if kind in ("multipart", "form"):
        fields = vs.getprop(body, "fields")
        return [f["name"] for f in (fields if isinstance(fields, list) else [])
                if isinstance(f, dict) and f.get("binary") is True and isinstance(f.get("name"), str)]
    return []


# Moves the values of binary fields out of the request data, before a hook,
# a transform, validation or clean reads it. A source anywhere else is refused,
# and a value in pieces is the list of them.
def lift_sources(ctx: ProjectNameContext) -> Exception | None:
    if getattr(ctx, "sources", None) is not None:
        return None

    names = binary_names(ctx.point)
    lifted: dict[str, Any] = {}
    reqdata = ctx.reqdata

    if isinstance(reqdata, dict) and any(name in reqdata for name in names):
        reqdata = dict(reqdata)
        for name in names:
            if name in reqdata:
                lifted[name] = reqdata.pop(name)
    if isinstance(reqdata, dict) and iterators(reqdata):
        reqdata = plain(reqdata)

    stray = source_at(reqdata)
    if stray is None:
        stray = source_at(ctx.reqmatch)
    if stray is not None:
        return ctx.make_error("binary_source_refused", 'A binary source was passed in "' +
                              stray + '", which is not a field the operation declares binary.')

    ctx.reqdata = reqdata
    ctx.sources = lifted
    return None


# A response the model declares to be bytes is read only through the entity's
# binary handle, never into its data.
def bytes_refused(ctx: ProjectNameContext) -> Exception | None:
    response = vs.getprop(ctx.point, "response")
    transfer = getattr(ctx.ctrl, "transfer", None) if ctx.ctrl is not None else None
    if "raw" != vs.getprop(response, "kind") or vs.getprop(response, "binary") is not True \
            or transfer is not None:
        return None
    action = vs.getprop(vs.getprop(ctx.point, "select"), "$action")
    call = "binary()" if action is None else "binary('" + str(action) + "')"
    op = ctx.op
    return ctx.make_error("binary_sink_required", 'Operation "' + str(getattr(op, "name", None)) +
                          '" on entity "' + str(getattr(op, "entity", None)) +
                          "\" answers bytes, which never enter the entity's data: read them with " +
                          "entity." + call + ".bytes().")
