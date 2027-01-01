# ProjectName SDK utility: op_key

from __future__ import annotations
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# The custom action a call names: `$action` in its own request argument,
# never in a response.
def op_action(ctx: ProjectNameContext) -> str | None:
    op = getattr(ctx, "op", None)
    if op is not None and "data" == getattr(op, "input", None):
        req = getattr(ctx, "reqdata", None)
    else:
        req = getattr(ctx, "reqmatch", None)
    action = req.get("$action") if isinstance(req, dict) else None
    return action if isinstance(action, str) and "" != action else None


def op_called(ctx: ProjectNameContext) -> tuple[str, str | None]:
    op = getattr(ctx, "op", None)
    name = getattr(op, "name", None) if op is not None else None
    return name or "_", op_action(ctx)


# A file that a link moves is filed as its slot's own operation.
def op_filed(ctx: ProjectNameContext) -> tuple[str, str | None]:
    filed = (getattr(ctx, "transfer", None) or {}).get("filed") or {}
    if not filed.get("op"):
        return op_called(ctx)
    return filed["op"], filed.get("action") or None


def ops_held(ctx: ProjectNameContext) -> list[tuple[str, str | None]]:
    return [op_called(ctx), op_filed(ctx)]


# The keys an operation is looked up and filed by, most specific first:
# `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
def op_keys(ctx: ProjectNameContext, held: tuple[str, str | None] | None = None) -> list[str]:
    name, action = op_called(ctx) if held is None else held
    op = getattr(ctx, "op", None)
    entity = getattr(op, "entity", None) if op is not None else None
    if not entity:
        ent = getattr(ctx, "entity", None)
        get_name = getattr(ent, "get_name", None)
        entity = get_name() if callable(get_name) else None
    base = (entity or "_") + "." + name
    if action is None:
        return [base, name, "*"]
    return [base + ":" + action, base, name, "*"]


# The name a call is filed under where a consumer reads it: the first key,
# with the action cleaned.
def op_file_key(ctx: ProjectNameContext) -> str:
    filed = op_filed(ctx)
    _, action = filed
    keys = op_keys(ctx, filed)
    if action is None:
        return keys[0]
    utility = getattr(ctx, "utility", None)
    clean = getattr(utility, "clean", None)
    if callable(clean):
        out = clean(ctx, {"action": action})
        if isinstance(out, dict) and isinstance(out.get("action"), str):
            action = out["action"]
    return keys[1] + ":" + action
