# ProjectName SDK utility: done

from __future__ import annotations
from typing import TYPE_CHECKING, Any

import copy

from projectname_sdk.core.helpers import copy_value

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def done_util(ctx: ProjectNameContext) -> Any:
    clean_explain_util(ctx)

    if ctx.result is not None and ctx.result.ok:
        return ctx.result.resdata

    # make_error raises on the default (throw) path; only returns bare
    # resdata when throw_err is explicitly disabled.
    return ctx.utility.make_error(ctx, None)


# In place: the caller holds this very dict (ctrl is built from it), and a
# stream copies only its ctrl, so a reassignment would leave the raw record
# in their hands.
def clean_explain_util(ctx: ProjectNameContext) -> None:
    explain = ctx.ctrl.explain
    if not isinstance(explain, dict):
        return
    cleaned = ctx.utility.clean(ctx, explain)
    if isinstance(cleaned, dict) and cleaned is not explain:
        live = explain.get("fetchdef")
        if isinstance(live, dict) and isinstance(cleaned.get("fetchdef"), dict):
            cleaned["fetchdef"] = _sent_fetchdef(cleaned["fetchdef"], live)
        explain.clear()
        explain.update(cleaned)
    # With clean off, explain.result is the live result object, not a dict: the
    # record holds one with data of its own, since the entity holds the live one's.
    result = explain.get("result")
    if isinstance(result, dict):
        explain["result"] = {k: v for k, v in result.items() if k != "err"}
    elif result is not None and result is ctx.result:
        explain["result"] = own = copy.copy(ctx.result)
        own.body, own.resdata = copy_value(own.body), copy_value(own.resdata)


# The body is serialised here, where clean cannot mask a field by its name,
# so only its size is kept; explain.spec.body holds the payload. A record
# cleaned before has no body left, and keeps the size it was given.
def _sent_fetchdef(cleaned: dict[str, Any], live: dict[str, Any]) -> dict[str, Any]:
    fetchdef: dict[str, Any] = {key: cleaned[key] for key in ("url", "method", "headers") if key in cleaned}
    size = _body_size(live.get("body"))
    if size is None:
        size = live.get("bodySize")
    if size is not None:
        fetchdef["bodySize"] = size
    return fetchdef


# Characters of a string, bytes of a byte value; none for any other body.
def _body_size(body: Any) -> int | None:
    if isinstance(body, (str, bytes, bytearray)):
        return len(body)
    if isinstance(body, memoryview):
        return body.nbytes
    return None
