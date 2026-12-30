# ProjectName SDK utility: transform_response

from __future__ import annotations
from typing import TYPE_CHECKING, Any
import re
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.result_body import event_record

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


_FORM_PATH = re.compile(r"`([^`$.]+(?:\.[^`$.]+)*)`")


# The path of a transform that is one plain path: it reads a value and shapes
# none, so its reader takes the value as it stands.
def form_path(form: Any) -> str | None:
    ref = _FORM_PATH.fullmatch(form) if isinstance(form, str) else None
    return None if ref is None else ref.group(1)


def transform_response_util(ctx: ProjectNameContext) -> Any:
    spec = ctx.spec
    result = ctx.result
    point = ctx.point

    if spec is not None:
        spec.step = "resform"

    if result is None or not result.ok:
        return None

    if event_record(ctx):
        result.resdata = result.body
        return result.resdata

    transform = to_map(vs.getprop(point, "transform"))
    if transform is None:
        return None

    resform = vs.getprop(transform, "res")
    if resform is None:
        return None

    source = {
        "ok": result.ok,
        "status": result.status,
        "statusText": result.status_text,
        "headers": result.headers,
        "body": result.body,
        "err": result.err,
        "resdata": result.resdata,
        "resmatch": result.resmatch,
    }
    path = form_path(resform)
    resdata = vs.transform(source, resform) if path is None else vs.getpath(source, path)

    result.resdata = resdata
    return resdata
