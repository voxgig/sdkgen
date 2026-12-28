# ProjectName SDK utility: make_url

from __future__ import annotations
from typing import TYPE_CHECKING, Any
import re

from projectname_sdk.utility.param import through_handle
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


_PLACEHOLDER = re.compile(r"\{[^{}/]+\}")


def make_url_util(ctx: ProjectNameContext) -> tuple[str, Exception | None]:
    spec = ctx.spec
    result = ctx.result

    if spec is None:
        return "", ctx.make_error("url_no_spec",
            "Expected context spec property to be defined.")
    if result is None:
        return "", ctx.make_error("url_no_result",
            "Expected context result property to be defined.")

    # join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
    path = spec.path if isinstance(spec.path, str) else ""
    route = part_url(path)[0]
    tail = path[len(route):]
    url = vs.join([spec.base, spec.prefix, route, spec.suffix], "/", True)
    if getattr(spec, "followed", False):
        url = spec.base + "/" + (route.removeprefix("/") if spec.base else route.lstrip("/"))
    handled = through_handle(ctx)
    resmatch: dict[str, Any] = dict(ctx.match or {}) if handled else {}

    # Sent with the request, never recorded as the entity's match.
    authquery = getattr(spec, "authquery", None) or []

    # A route ending in a slash keeps it, as defined or as passed to direct(), for
    # Django, and a host with no path takes /, or luasocket reads a query as the host.
    # A followed link keeps its own ending, whatever the route's.
    orig = None if ctx.point is None or getattr(spec, "followed", False) else \
        vs.getprop(ctx.point, "orig")
    slashed = (isinstance(orig, str) and part_url(orig)[0].endswith("/")) or route.endswith("/")
    if slashed and not spec.suffix and not url.endswith("/"):
        url += "/"
    authority = url.find("://")
    if 0 < authority and not any(c in url[authority + 3:] for c in "/?#"):
        url += "/"

    param_items = vs.items(spec.params)
    if param_items is not None:
        for item in param_items:
            key = item[0]
            val = item[1]
            if val is not None and isinstance(key, str):
                val_str = _text(val)
                # A whole . or .. is a dot segment, which moves the request to another route.
                if val_str in (".", ".."):
                    return "", ctx.make_error("url_param_invalid",
                        "URL path parameter " + key + " cannot be \"" + val_str + "\".")
                encoded = vs.escurl(val_str)
                url = url.replace("{" + key + "}", encoded)
                tail = tail.replace("{" + key + "}", encoded)
                resmatch[key] = val

    # A placeholder left in the route would send the request to the wrong route.
    # The base's own placeholders are server variables, resolved with the options.
    base = spec.base.rstrip("/") if isinstance(spec.base, str) else ""
    unfilled = _PLACEHOLDER.findall((url[len(base):] if url.startswith(base) else url) + tail)
    if 0 < len(unfilled):
        return "", ctx.make_error("url_param_missing",
            "URL path has no value for " + ", ".join(unfilled) + ".")

    # Append query string from spec.query.
    _, own, fragment = part_url(tail)
    url += own
    qsep = "?" if "" == own else "" if own[-1] in "?&" else "&"
    query_items = vs.items(getattr(spec, "query", None))
    if query_items is not None:
        for item in query_items:
            key = item[0]
            val = item[1]
            if val is not None and isinstance(key, str):
                for pair in _query_pairs(ctx, key, val):
                    url += qsep + pair
                    qsep = "&"
                if not handled and key not in authquery:
                    resmatch[key] = val

    result.resmatch = resmatch

    return url + fragment, None


# A URL's or a path's route, its query with the ?, and its fragment with the #.
def part_url(url: str) -> tuple[str, str, str]:
    bare = url.partition("#")[0]
    route = bare.partition("?")[0]
    return route, bare[len(route):], url[len(bare):]


_QUERY_DELIMITER = {
    "spaceDelimited": "%20", "pipeDelimited": "%7C", "tabDelimited": "%09",
}


# A value as its text in a URL, where a boolean is JSON's word and not Python's.
def _text(val: Any) -> str:
    return ("true" if val else "false") if isinstance(val, bool) else str(val)


def _esc(val: Any) -> str:
    return str(vs.escurl(_text(val)))


# A query value as its parameter's style and explode send it, where OpenAPI's
# default is form and exploded. An empty list or map sends nothing.
def _query_pairs(ctx: ProjectNameContext, key: str, val: Any) -> list[str]:
    if not vs.islist(val) and not vs.ismap(val):
        return [_esc(key) + "=" + _esc(val)]
    args = vs.getpath(ctx.point, "args.query") if ctx.point is not None else None
    args = args if isinstance(args, list) else []
    arg = next((a for a in args if isinstance(a, dict) and key == a.get("orig")), None) or \
        next((a for a in args if isinstance(a, dict) and key == a.get("name")), None) or {}
    style_val = arg.get("style")
    style = style_val if isinstance(style_val, str) else "form"
    explode = arg.get("explode") if isinstance(arg.get("explode"), bool) else "form" == style
    entries = vs.items(val) or []
    if vs.ismap(val) and "deepObject" == style:
        return [_esc(key + "[" + k + "]") + "=" + _esc(v) for k, v in entries]
    if explode:
        return [_esc(key if vs.islist(val) else k) + "=" + _esc(v) for k, v in entries]
    parts = [p for k, v in entries for p in ([_esc(v)] if vs.islist(val) else [_esc(k), _esc(v)])]
    return [_esc(key) + "=" + _QUERY_DELIMITER.get(style, ",").join(parts)] if parts else []
