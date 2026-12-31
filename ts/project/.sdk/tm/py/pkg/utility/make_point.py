# ProjectName SDK utility: make_point

from __future__ import annotations
from typing import TYPE_CHECKING, Any
import re

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.param import _param_alias, declared_args, handle_arg, param_value
from projectname_sdk.utility.option import DERIVED, OPTION, allows, listed, option
from projectname_sdk.utility.op_key import op_action, op_keys
from projectname_sdk.utility.binary import bytes_refused, lift_sources

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


_PATH_PARAM = re.compile(r"\{([^{}/]+)\}")


def _parts_len(point: dict[str, Any]) -> int:
    parts = vs.getprop(point, "parts")
    return len(parts) if isinstance(parts, list) else 0


def _terminal_param(point: dict[str, Any]) -> bool:
    # A record route ends in the record's identifier (/boards/{id}); a
    # cross-reference that also returns the entity ends in the
    # relationship's name (/posts/{id}/author).
    parts = vs.getprop(point, "parts")
    if not isinstance(parts, list) or 0 == len(parts):
        return False
    return str(parts[-1]).startswith("{")


def _own_point(points: list[dict[str, Any]]) -> dict[str, Any]:
    # The entity's OWN route: a terminal parameter first, then the fewest
    # path segments. Ties keep the earlier point, so the model's sorted-key
    # order decides. The same rule runs at generation time, in
    # helpers/opShape.ts — both sides must move together.
    best = points[0]
    for cand in points:
        cand_term = _terminal_param(cand)
        best_term = _terminal_param(best)
        if cand_term != best_term:
            if cand_term:
                best = cand
        elif _parts_len(cand) < _parts_len(best):
            best = cand
    return best


def _unfilled(ctx: ProjectNameContext, point: dict[str, Any]) -> list[str]:
    # The path parameters of a point that neither the call nor the entity
    # gives a value for, looked up as prepare_params looks them up.
    missing: list[str] = []
    parts = vs.getprop(point, "parts")
    for part in (parts if isinstance(parts, list) else []):
        found = _PATH_PARAM.fullmatch(str(part))
        if found is not None and param_value(ctx, point, found.group(1)) is None:
            missing.append(found.group(1))
    return missing


def _path_params(point: dict[str, Any]) -> list[str]:
    pl = vs.getpath(point, "args.params")
    names = [vs.getprop(pd, "name") for pd in (pl if isinstance(pl, list) else [])]
    return [name for name in names if isinstance(name, str)]


# Whether the call or its entity holds a select.exist key of a point: one of
# the point's path parameters wherever param() would find it, any other key in
# the call's argument, the entity's selector or what a handle's call takes.
def _present(ctx: ProjectNameContext, reqselector: Any, selector: Any,
             point: dict[str, Any], key: str) -> bool:
    if key in _path_params(point):
        return param_value(ctx, point, key) is not None
    return vs.getprop(reqselector, key) is not None or \
        vs.getprop(selector, key) is not None or \
        any(key == vs.getprop(arg, "name") and handle_arg(ctx, point, kind, arg) is not None
            for kind in ("query", "header", "cookie") for arg in declared_args(point, kind))


# Whether the call gives what another point asks for beyond all this one does.
def _outdone(ctx: ProjectNameContext, reqselector: Any, point: dict[str, Any]) -> bool:
    unless = vs.getpath(point, "select.unless")
    return isinstance(unless, list) and any(
        all(_present(ctx, reqselector, None, point, name) for name in names) for names in unless)


# How many of a point's path parameters the call's own argument names, under
# the parameter's name or the point's alias for it.
def _named(reqselector: Any, point: dict[str, Any]) -> int:
    count = 0
    for name in _path_params(point):
        akey = _param_alias(point, name)
        if vs.getprop(reqselector, name) is not None or \
                ("" != akey and vs.getprop(reqselector, akey) is not None):
            count += 1
    return count


# The fields the points' select.exist lists that neither the call nor the
# entity holds, each named once.
def _absent(ctx: ProjectNameContext, reqselector: Any, selector: Any,
            points: list[dict[str, Any]]) -> list[str]:
    missing: list[str] = []
    for cand in points:
        exist = vs.getprop(vs.getprop(cand, "select"), "exist")
        for key in (exist if isinstance(exist, list) else []):
            key = str(key)
            if not _present(ctx, reqselector, selector, cand, key) and key not in missing:
                missing.append(key)
    return missing


# A handle's call chooses only among the points that move its file.
def _eligible(ctx: ProjectNameContext) -> list[dict[str, Any]]:
    transfer = getattr(ctx.ctrl, "transfer", None) if ctx.ctrl is not None else None
    way = (transfer or {}).get("direction")
    if way is None or transfer.get("session") is not None:
        return ctx.op.points

    def moved(point):
        side = vs.getprop(point, "response" if "read" == way else "body")
        return "raw" == vs.getprop(side, "kind") and vs.getprop(side, "binary") is True
    return [point for point in ctx.op.points if moved(point)]


# Once the point is known, a body of bytes it answers is refused and the
# sources its binary fields carry are lifted out of the data.
def make_point_util(ctx: ProjectNameContext) -> tuple[dict[str, Any] | None, Any]:
    point, err = _select_point(ctx)
    if err is not None:
        return None, err
    err = bytes_refused(ctx) or lift_sources(ctx)
    if err is not None:
        return None, err
    return point, None


def _select_point(ctx: ProjectNameContext) -> tuple[dict[str, Any] | None, Any]:
    pre = ctx.out.get("point")
    if pre is not None:
        # A feature hook (e.g. rbac) short-circuits endpoint resolution by
        # placing an error in ctx.out["point"] (mirrors the ts pipeline
        # where `ctx.out.point instanceof Error` aborts the operation).
        if isinstance(pre, Exception):
            return None, pre
        ctx.point = pre
        return ctx.point, None

    op = ctx.op

    allow_op = option(ctx, DERIVED["allowop"])
    if not any(allows(allow_op, key) for key in op_keys(ctx)):
        action = op_action(ctx)
        return None, ctx.make_error("point_op_allow",
            'Operation "' + op.name + ('' if action is None else ':' + action) +
            '" not allowed by SDK option ' + OPTION["allow.op"]["path"] + ' value: "' +
            listed(option(ctx, OPTION["allow.op"])) + '"')

    if len(op.points) == 0:
        return None, ctx.make_error("point_no_points",
            'Operation "' + op.name + '" has no endpoint definitions.')

    points = _eligible(ctx)

    if op.input == "data":
        reqselector = ctx.reqdata
        selector = ctx.data
    else:
        reqselector = ctx.reqmatch
        selector = ctx.match

    # A lone point still needs the call's action to agree with its own; the
    # selection below refuses a mismatch either way.
    if len(op.points) == 1 and \
            vs.getprop(reqselector, "$action") == \
            vs.getprop(vs.getprop(op.points[0], "select"), "$action"):
        ctx.point = op.points[0]
    else:
        # Of the points the call satisfies, the one whose path it names most
        # closely; the first of equals.
        point = None
        best = -1
        for cand in points:
            select_def = to_map(vs.getprop(cand, "select"))
            found = True

            if selector is not None and select_def is not None:
                exist = vs.getprop(select_def, "exist")
                if isinstance(exist, list):
                    for ek in exist:
                        if not _present(ctx, reqselector, selector, cand, str(ek)):
                            found = False
                            break

            if found:
                req_action = vs.getprop(reqselector, "$action")
                select_action = vs.getprop(select_def, "$action")
                if req_action != select_action:
                    found = False

            if found and not _outdone(ctx, reqselector, cand):
                score = _named(reqselector, cand)
                if best < score:
                    point = cand
                    best = score
        matched = -1 < best

        # select.exist can list more than the params needed to pick a point,
        # so nothing matches — fall back to the entity's own route rather
        # than whichever point came last.
        if not matched:
            # A request naming an action reaches here only because that
            # action's own point failed its exist test, so it is unbuildable
            # whatever we pick. Refuse it BEFORE choosing a fallback: the
            # guard below compares the chosen point's $action and would wave
            # the request through whenever the fallback lands on the action
            # point itself.
            req_action = vs.getprop(reqselector, "$action") \
                if reqselector is not None else None
            if req_action is not None:
                acting = [cand for cand in points
                          if req_action == vs.getprop(vs.getprop(cand, "select"), "$action")]
                if 0 == len(acting):
                    return None, ctx.make_error("point_action_invalid",
                        'Operation "' + op.name + '" action "' +
                        vs.stringify(req_action) + '" is not valid.')
                return None, ctx.make_error("point_no_match",
                    'Operation "' + op.name + '" action "' + vs.stringify(req_action) +
                    '" has no endpoint whose required fields are all given (missing: ' +
                    ", ".join(_absent(ctx, reqselector, selector, acting)) + ').')

            # A call without an action falls back to a point without one, as
            # generation does, and only to a route the call can fill.
            plain = [cand for cand in points
                     if vs.getprop(to_map(vs.getprop(cand, "select")), "$action") is None]
            if 0 == len(plain):
                return None, ctx.make_error("point_action_required",
                    'Operation "' + op.name +
                    '" has only action endpoints; pass $action to choose one.')

            fillable = [cand for cand in plain if 0 == len(_unfilled(ctx, cand))]

            if 0 == len(fillable):
                return None, ctx.make_error("point_no_match",
                    'Operation "' + op.name +
                    '" has no endpoint whose path parameters are all given (missing: ' +
                    ", ".join(_unfilled(ctx, _own_point(plain))) + ').')

            point = _own_point(fillable)

        if reqselector is not None:
            req_action = vs.getprop(reqselector, "$action")
            if req_action is not None and point is not None:
                point_select = to_map(vs.getprop(point, "select"))
                point_action = vs.getprop(point_select, "$action")
                if req_action != point_action:
                    return None, ctx.make_error("point_action_invalid",
                        'Operation "' + op.name +
                        '" action "' + vs.stringify(req_action) + '" is not valid.')

        ctx.point = point

    return ctx.point, None
