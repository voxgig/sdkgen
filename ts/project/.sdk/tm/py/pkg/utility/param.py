# ProjectName SDK utility: param

from __future__ import annotations
import re
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.helpers import to_map


def param_util(ctx, paramdef):
    pt = vs.typify(paramdef)
    key = ""

    if (vs.T_string & pt) > 0:
        key = paramdef
    else:
        k = vs.getprop(paramdef, "name")
        if isinstance(k, str):
            key = k

    akey = _param_alias(ctx.point, key)
    if ctx.spec is not None and akey != "" and \
            vs.getprop(ctx.reqmatch, key) is None and vs.getprop(ctx.match, key) is None:
        ctx.spec.alias[akey] = key

    return param_value(ctx, ctx.point, key)


def _param_alias(point, key):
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
def param_value(ctx, point, key):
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
def param_default(ctx, name, orig=None):
    params = vs.getprop(ctx.options, "params")

    val = vs.getprop(params, name)

    if val is None and isinstance(orig, str) and orig != "":
        val = vs.getprop(params, orig)

    return val


# A direct call's path parameters: the call's own, and the client's params
# option for each other placeholder its path names.
def direct_params(ctx, path, params):
    out = dict(params or {})

    for name in re.findall(r"\{([^{}/]+)\}", path if isinstance(path, str) else ""):
        if out.get(name) is None:
            val = param_default(ctx, name)
            if val is not None:
                out[name] = val

    return out


# The arguments a point declares in one location, query or header, each with
# the name it travels under and the value this call passes in its match or
# else its data. Unlike a path parameter, the entity's stored match and data
# never supply one.
def call_args(ctx, kind):
    out = []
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
