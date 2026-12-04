# ProjectName SDK utility: prepare_params

from __future__ import annotations
from typing import TYPE_CHECKING, Any
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def prepare_params_util(ctx: ProjectNameContext) -> dict[str, Any]:
    utility = ctx.utility
    point = ctx.point

    params: list[Any] = []
    if point is not None:
        args = vs.getprop(point, "args")
        if isinstance(args, dict):
            p = vs.getprop(args, "params")
            if isinstance(p, list):
                params = p

    out: dict[str, Any] = {}
    for pd in params:
        if not isinstance(pd, dict) or not isinstance(pd.get("name"), str) or "" == pd["name"]:
            continue
        val = utility.param(ctx, pd)
        if val is not None:
            out[pd["name"]] = val

    return out
