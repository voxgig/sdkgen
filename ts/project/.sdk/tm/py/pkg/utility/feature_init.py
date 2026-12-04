# ProjectName SDK utility: feature_init

from __future__ import annotations
from typing import TYPE_CHECKING, Any

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def feature_init_util(ctx: ProjectNameContext, f: Any) -> None:
    fname = f.get_name()
    fopts: dict[str, Any] = {}

    if ctx.options is not None:
        feature_opts = vs.getprop(ctx.options, "feature")
        if isinstance(feature_opts, dict):
            fo = vs.getprop(feature_opts, fname)
            if isinstance(fo, dict):
                fopts = fo

    if fopts.get("active") is True:
        f.init(ctx, fopts)
