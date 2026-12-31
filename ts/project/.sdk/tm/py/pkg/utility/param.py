# ProjectName SDK utility: param

from __future__ import annotations
from typing import TYPE_CHECKING, Any
import re
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.plain import plain

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext
    from projectname_sdk.core.param_def import ParamDef


def param_util(ctx: ProjectNameContext, paramdef: ParamDef) -> Any:
    key = paramdef["name"]

    akey = _param_alias(ctx.point, key)
    if ctx.spec is not None and akey != "" and \
            vs.getprop(ctx.reqmatch, key) is None and vs.getprop(ctx.match, key) is None:
        ctx.spec.alias[akey] = key

    return param_value(ctx, ctx.point, key)


def _param_alias(point: dict[str, Any] | None, key: str) -> str:
    # The name a point gives a parameter in the call, if it renames it.
    if point is not None:
        alias = to_map(vs.getprop(point, "alias"))
        if alias is not None:
            ak = vs.getprop(alias, key)
            if isinstance(ak, str):
                return ak
    return ""


# The value the call or its entity gives a point's parameter, under its name
# or the point's alias for it, else the client's default for a declared one.
def param_value(ctx: ProjectNameContext, point: dict[str, Any] | None, key: str) -> Any:
    akey = _param_alias(point, key)

    val = vs.getprop(ctx.reqmatch, key)

    if val is None:
        val = vs.getprop(ctx.match, key)

    if val is None and akey != "":
        val = vs.getprop(ctx.reqmatch, akey)

    if val is None:
        val = vs.getprop(ctx.reqdata, key)

    if val is None:
        val = vs.getprop(ctx.data, key)

    if val is None and akey != "":
        val = vs.getprop(ctx.reqdata, akey)
        if val is None:
            val = vs.getprop(ctx.data, akey)

    if val is None:
        pl = vs.getpath(point, "args.params") if point is not None else None
        for pd in (pl if isinstance(pl, list) else []):
            if key == vs.getprop(pd, "name"):
                val = param_default(ctx, key, vs.getprop(pd, "orig"))
                break

    return plain(val)


# The name a call gives an argument: the model's, unless only the other is given.
def given_name(ctx: ProjectNameContext, name: str, other: str | None) -> str:
    def gives(key: str) -> bool:
        return any(vs.getprop(bag, key) is not None for bag in (ctx.reqmatch, ctx.reqdata, ctx.match, ctx.data))
    return name if other is None or gives(name) or not gives(other) else other


# The client's params option for a parameter, under the model's name for it,
# else the API's.
def param_default(ctx: ProjectNameContext, name: str, orig: str | None = None) -> Any:
    params = option(ctx, OPTION["params"])

    val = vs.getprop(params, name)

    if val is None and isinstance(orig, str) and orig != "":
        val = vs.getprop(params, orig)

    return val


# A model-names table beside the config it came from.
_model_names_memo: tuple[dict[str, Any] | None, dict[str, list[str]]] = (None, {})


# The model's names for each name the API gives a path parameter, sorted, from
# every point the config declares. Derived once per config.
def _model_names(config: dict[str, Any] | None) -> dict[str, list[str]]:
    global _model_names_memo
    memo = _model_names_memo
    if config is not None and memo[0] is config:
        return memo[1]

    found: dict[str, set[str]] = {}
    entities = vs.getprop(config, "entity")
    for entity in (entities.values() if isinstance(entities, dict) else []):
        ops = vs.getprop(entity, "op")
        for op in (ops.values() if isinstance(ops, dict) else []):
            points = vs.getprop(op, "points")
            for point in (points if isinstance(points, list) else []):
                pl = vs.getpath(point, "args.params")
                for pd in (pl if isinstance(pl, list) else []):
                    name = vs.getprop(pd, "name")
                    orig = vs.getprop(pd, "orig")
                    if isinstance(name, str) and name != "" and isinstance(orig, str) and orig != "":
                        found.setdefault(orig, set()).add(name)

    names = {orig: sorted(named) for orig, named in found.items()}
    _model_names_memo = (config, names)
    return names


# The client's params option for a placeholder of a direct call's path, which
# has no point to name its parameter: under the first model name the API's
# name stands for, in sorted order, that the option holds, else the API's.
def _direct_default(ctx: ProjectNameContext, name: str) -> Any:
    for model in _model_names(ctx.config).get(name, []):
        val = param_default(ctx, model)
        if val is not None:
            return val
    return param_default(ctx, name)


# A direct call's path parameters: the call's own, and the client's params
# option for each other placeholder its path names.
def direct_params(ctx: ProjectNameContext, path: str,
                  params: dict[str, Any] | None) -> dict[str, Any]:
    out = dict(params or {})

    for name in re.findall(r"\{([^{}/]+)\}", path if isinstance(path, str) else ""):
        if out.get(name) is None:
            val = _direct_default(ctx, name)
            if val is not None:
                out[name] = val

    return out


# The arguments a point declares in one location, query or header, each with
# the name it travels under, the value this call passes in its match or else
# its data, and whether the entity's match holds it instead. That match gives
# one only to a call through a binary handle, which takes none of its own; no
# stored data gives one.
def call_args(ctx: ProjectNameContext, kind: str) -> list[tuple[str, str, Any, bool]]:
    out: list[tuple[str, str, Any, bool]] = []
    for ad in declared_args(ctx.point, kind):
        name = vs.getprop(ad, "name")
        if not isinstance(name, str) or name == "":
            continue
        wire = vs.getprop(ad, "orig")
        if not isinstance(wire, str) or wire == "":
            wire = name
        own = vs.getprop(ctx.reqmatch or {}, name)
        if own is None:
            own = vs.getprop(ctx.reqdata or {}, name)
        own = plain(own)
        val = own if own is not None else _held_arg(ctx, ctx.point, ad)
        out.append((name, wire, val, own is None and val is not None))
    return out


def declared_args(point: dict[str, Any] | None, kind: str) -> list[Any]:
    defs = vs.getpath(point, "args." + kind) if point is not None else None
    return defs if isinstance(defs, list) else []


# The query parameter of a name: the one sent under it, else the one the model calls so.
def query_arg(point: dict[str, Any] | None, name: str) -> dict[str, Any]:
    args = [arg for arg in declared_args(point, "query") if isinstance(arg, dict)]
    return next((arg for field in ("orig", "name") for arg in args if name == arg.get(field)), {})


# Whether a binary handle, or an upload session, makes the call.
def through_handle(ctx: ProjectNameContext) -> bool:
    return getattr(getattr(ctx, "ctrl", None), "transfer", None) is not None


# Whether a handle's read sends the entity's match as its data: any but a load.
def sends_match(ctx: ProjectNameContext) -> bool:
    transfer = getattr(getattr(ctx, "ctrl", None), "transfer", None) or {}
    return "read" == transfer.get("direction") and "load" != ctx.op.name


# What the entity's match holds for an argument of a call through a handle, by
# its name or the name it is sent by, unless that is another argument's name.
def _held_arg(ctx: ProjectNameContext, point: dict[str, Any] | None, arg: Any) -> Any:
    if not through_handle(ctx):
        return None
    val = plain(vs.getprop(ctx.match, vs.getprop(arg, "name")))
    orig = vs.getprop(arg, "orig")
    if val is not None or orig is None:
        return val
    other = any(orig == vs.getprop(one, "name")
                for kind in ("params", "query", "header", "cookie")
                for one in declared_args(point, kind))
    return None if other else plain(vs.getprop(ctx.match, orig))


# That or, for a query argument, what the client's params option gives.
def handle_arg(ctx: ProjectNameContext, point: dict[str, Any] | None, kind: str,
               arg: Any) -> Any:
    held = _held_arg(ctx, point, arg)
    if held is None and "query" == kind and through_handle(ctx):
        return param_default(ctx, vs.getprop(arg, "name"), vs.getprop(arg, "orig"))
    return held
