# ProjectName SDK utility: param

from __future__ import annotations
from typing import TYPE_CHECKING, Any
import re
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.option import OPTION, option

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

    return val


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
# the name it travels under and the value this call passes in its match or
# else its data. Unlike a path parameter, the entity's stored match and data
# never supply one.
def call_args(ctx: ProjectNameContext, kind: str) -> list[tuple[str, str, Any]]:
    out: list[tuple[str, str, Any]] = []
    defs = vs.getpath(ctx.point, "args." + kind) if ctx.point is not None else None
    if isinstance(defs, list):
        for ad in defs:
            name = vs.getprop(ad, "name")
            if not isinstance(name, str) or name == "":
                continue
            wire = vs.getprop(ad, "orig")
            if not isinstance(wire, str) or wire == "":
                wire = name
            val = vs.getprop(ctx.reqmatch or {}, name)
            if val is None:
                val = vs.getprop(ctx.reqdata or {}, name)
            out.append((name, wire, val))
    return out
