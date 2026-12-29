# ProjectName SDK utility: transform_request

from __future__ import annotations
from typing import TYPE_CHECKING, Any
import re
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.param import call_args
from projectname_sdk.utility.plain import attributes, plain
from projectname_sdk.utility.transform_response import form_path

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# `$action` selects the point (see make_point_util); it is never an API field,
# so the body is a copy without it. The caller's dict is left untouched.
def _strip_action(reqdata: Any) -> Any:
    return _omit(reqdata, ["$action"])


# A header, cookie or query argument travels where prepare_headers_util or
# prepare_query_util sends it, and a `path` one in the URL, so the body is
# built from the request data without it, unless the point marks it as a field
# the body keeps.
def _routed_arg_names(ctx: ProjectNameContext) -> list[str]:
    return [name for kind in ("header", "cookie", "query", "path")
            for name, _orig, _val, _held in call_args(ctx, kind)
            if not _field_arg(ctx, name)]


def _field_arg(ctx: ProjectNameContext, name: str) -> bool:
    for kind in ("header", "cookie", "query"):
        defs = vs.getpath(ctx.point, "args." + kind) if ctx.point is not None else None
        for arg in defs if isinstance(defs, list) else []:
            if vs.getprop(arg, "name") == name and vs.getprop(arg, "field") is True:
                return True
    return False


def _omit(reqdata: Any, names: list[str]) -> Any:
    if not isinstance(reqdata, dict) or not any(n in reqdata for n in names):
        return reqdata
    return {k: v for k, v in reqdata.items() if k not in names}


_FIELD_REF = re.compile(r"^`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`$")


# The (original, canonical) name pairs of a request transform that maps each
# top-level body field to one request data field; None for any other shape.
def _body_fields(reqform: Any) -> list[tuple[str, str]] | None:
    if not isinstance(reqform, dict) or 0 == len(reqform):
        return None
    fields: list[tuple[str, str]] = []
    for key, val in reqform.items():
        ref = _FIELD_REF.match(val) if isinstance(val, str) else None
        if ref is None:
            return None
        fields.append((key, ref.group(1)))
    return fields


# The request data with each field given only under its original name copied
# to its canonical name, which the transform reads.
def _canonical(data: Any, fields: list[tuple[str, str]] | None) -> Any:
    if fields is None or not isinstance(data, dict):
        return data
    out = data
    for orig, canon in fields:
        if orig != canon and data.get(canon) is None and data.get(orig) is not None:
            out = dict(data) if out is data else out
            out[canon] = data[orig]
    return out


# The request data read the way the transform reads it, as a copy holding each
# field of a flat transform under its canonical name only.
def canonical_request(point: dict[str, Any] | None, data: Any) -> Any:
    reqform = vs.getpath(point, "transform.req") if point is not None else None
    fields = _body_fields(reqform)
    if fields is None or not isinstance(data, dict):
        return data
    out = dict(_canonical(data, fields))
    canons = {canon for _, canon in fields}
    for orig, _ in fields:
        if orig not in canons:
            out.pop(orig, None)
    return out


# A field the point neither sends nor routes keeps the name the caller gave.
def _pass_through(ctx: ProjectNameContext, data: Any, body: Any,
                  fields: list[tuple[str, str]] | None) -> Any:
    kind = vs.getpath(ctx.point, "body.kind") if ctx.point is not None else None
    if fields is None or not isinstance(data, dict) or not isinstance(body, dict) \
            or kind in ("form", "multipart"):
        return body
    known = _point_names(ctx.point)
    for orig, canon in fields:
        known.update((orig, canon))
    for key, val in data.items():
        if key not in body and key not in known and not str(key).startswith("$"):
            body[key] = val
    return body


# Every name, in either spelling, of a point's arguments and its id alias.
def _point_names(point: dict[str, Any] | None) -> set[str]:
    names: set[str] = set()
    for kind in ("params", "header", "cookie", "query"):
        defs = vs.getpath(point, "args." + kind) if point is not None else None
        for arg in defs if isinstance(defs, list) else []:
            for key in ("name", "orig"):
                val = vs.getprop(arg, key)
                if isinstance(val, str):
                    names.add(val)
    alias = vs.getprop(point, "alias") if point is not None else None
    if isinstance(alias, dict):
        for key, val in alias.items():
            names.add(key)
            if isinstance(val, str):
                names.add(val)
    return names


# A value JSON has no form for, for the body's writer to judge: struct copies
# JSON data alone, and hands on what can be called.
class _Held:
    def __init__(self, val: Any) -> None:
        self.val = val

    def __call__(self) -> Any:
        return self.val


def _hold(val: Any) -> Any:
    own = attributes(val)
    return _Held(val) if own is None else plain(own, _Held, True)


def _release(val: Any) -> Any:
    return val.val if isinstance(val, _Held) else val


def transform_request_util(ctx: ProjectNameContext) -> Any:
    if ctx.spec is not None:
        ctx.spec.step = "reqform"

    data = _omit(ctx.reqdata, _routed_arg_names(ctx))
    held = plain(data, _hold, True)
    body = _transform(ctx, held)
    return body if held is data else plain(body, _release)


def _transform(ctx: ProjectNameContext, data: Any) -> Any:
    transform = to_map(vs.getprop(ctx.point, "transform"))
    if transform is None:
        return _strip_action(data)

    reqform = vs.getprop(transform, "req")
    if reqform is None:
        return _strip_action(data)

    path = form_path(reqform)
    if path is not None:
        # A copy, since a step or a hook may write into the body.
        return _strip_action(vs.clone(vs.getpath({"reqdata": data}, path)))

    fields = _body_fields(reqform)

    reqdata = vs.transform({
        "reqdata": _canonical(data, fields),
    }, reqform)

    return _strip_action(_pass_through(ctx, data, reqdata, fields))
