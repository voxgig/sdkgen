# ProjectName SDK utility: prepare_path

from __future__ import annotations
from typing import TYPE_CHECKING, Any, cast
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def prepare_path_util(ctx: ProjectNameContext) -> str:
    point = ctx.point

    parts: list[Any] = []
    if point is not None:
        p = vs.getprop(point, "parts")
        if isinstance(p, list):
            parts = p

    return cast(str, vs.join(parts, "/", True))
