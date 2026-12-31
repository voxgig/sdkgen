# ProjectName SDK utility: make_spec

from __future__ import annotations
from typing import TYPE_CHECKING, Any
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.utility.graphql import GRAPHQL_CONTENT_TYPE
from projectname_sdk.utility.option import DERIVED, OPTION, allows, listed, option
from projectname_sdk.utility.media import chosen_media, declared_media
from projectname_sdk.utility.prepare_headers import config_sets, credential_names, placed

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def make_spec_util(ctx: ProjectNameContext) -> tuple[ProjectNameSpec | None, Any]:
    pre = ctx.out.get("spec")
    if pre is not None:
        # A feature hook may short-circuit with an error (see make_point).
        if isinstance(pre, Exception):
            return None, pre
        ctx.spec = pre
        return ctx.spec, None

    point = ctx.point
    utility = ctx.utility

    base = ""
    b = option(ctx, OPTION["base"])
    if isinstance(b, str):
        base = b

    prefix = ""
    p = option(ctx, OPTION["path.prefix"])
    if isinstance(p, str):
        prefix = p

    suffix = ""
    s = option(ctx, OPTION["path.suffix"])
    if isinstance(s, str):
        suffix = s

    parts: list[Any] = []
    if point is not None:
        pt = vs.getprop(point, "parts")
        if isinstance(pt, list):
            parts = pt

    ctx.spec = ProjectNameSpec({
        "base": base,
        "prefix": prefix,
        "parts": parts,
        "suffix": suffix,
        "step": "start",
    })

    ctx.spec.method = utility.prepare_method(ctx)

    if not allows(option(ctx, DERIVED["allowmethod"]), ctx.spec.method):
        return None, ctx.make_error("spec_method_allow",
            'Method "' + str(ctx.spec.method) + '" not allowed by SDK option ' +
            OPTION["allow.method"]["path"] + ' value: "' +
            listed(option(ctx, OPTION["allow.method"])) + '"')

    ctx.spec.params = utility.prepare_params(ctx)
    ctx.spec.query = utility.prepare_query(ctx)
    ctx.spec.headers = utility.prepare_headers(ctx)

    # A call's accept names one declared response type, and wins over the client's.
    want = getattr(ctx.ctrl, "accept", None) if ctx.ctrl is not None else None
    if want is not None:
        accept = chosen_media(point, want)
        if accept is None:
            return None, ctx.make_error("spec_accept_undeclared",
                'Accept "' + str(want) + '" is not a response type operation "' +
                ctx.op.name + '" declares (declared: ' +
                (", ".join(declared_media(point)) or "none") + ').')
        headers = ctx.spec.headers if isinstance(ctx.spec.headers, dict) else {}
        for key in [k for k in headers if "accept" == str(k).lower()]:
            del headers[key]
        headers["accept"] = accept
        ctx.spec.headers = headers

    if "graphql" == vs.getprop(point, "kind"):
        # GraphQL addresses one endpoint: no path parts, no query string,
        # and the body carries the operation. prepare_body is skipped
        # deliberately — it builds only a REST body, whereas
        # every GraphQL op posts one, including load/list/remove.
        ctx.spec.body = utility.graphql_body(ctx)
        ctx.spec.path = ""
        # prepare_query already copied the op's match arguments into the
        # query string. Those same values are bound as operation
        # variables, so leaving them would send /graphql?id=i1.
        ctx.spec.query = {}
        ctx.spec.headers["content-type"] = GRAPHQL_CONTENT_TYPE
    else:
        ctx.spec.body = utility.prepare_body(ctx)
        ctx.spec.path = utility.prepare_path(ctx)

    if ctx.ctrl.explain is not None:
        ctx.ctrl.explain["spec"] = ctx.spec

    # Whatever prepare_auth sets in the query, under whichever name, is a
    # credential, and so is what the caller sends under a scheme's name.
    query = dict(ctx.spec.query or {})

    spec, err = utility.prepare_auth(ctx)
    if err is not None:
        return None, err

    names = credential_names(ctx, config_sets(ctx))
    spec.authquery = [k for k, v in (spec.query or {}).items()
                      if k not in query or query[k] != v or placed("query", k) in names]

    ctx.spec = spec
    return spec, None
