# ProjectName SDK utility: prepare_headers

from __future__ import annotations
from typing import TYPE_CHECKING, Any, cast
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.param import call_args
from projectname_sdk.utility.media import media_headers
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.clean import clean_add_sensitive

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# The form style of a cookie parameter: a list repeats the name, a map sends
# its own keys, and every value is percent-encoded.
def _cookie_pair(wire: str, val: Any) -> str:
    def esc(v: Any) -> str:
        return cast(str, vs.escurl(vs.stringify(v)))
    if vs.islist(val):
        pairs = [wire + "=" + esc(item) for item in val]
    elif vs.ismap(val):
        pairs = [vs.escurl(key) + "=" + esc(val[key]) for key in vs.keysof(val)]
    else:
        pairs = [wire + "=" + esc(val)]
    return "; ".join(pairs)


def prepare_headers_util(ctx: ProjectNameContext) -> dict[str, Any]:
    headers = option(ctx, OPTION["headers"])

    out: dict[str, Any] = {}
    if headers is not None:
        cloned = vs.clone(headers)
        if isinstance(cloned, dict):
            out = cloned

    # A call's own headers replace the client's of the same name, whatever its case.
    call = getattr(getattr(ctx, "ctrl", None), "headers", None)
    if isinstance(call, dict):
        clean_add_sensitive(ctx, {"headers": call})
        for name, val in call.items():
            lower = str(name).lower()
            for key in [k for k in out if isinstance(k, str) and k.lower() == lower]:
                del out[key]
            if val is not None:
                out[name] = val

    out = media_headers(ctx.point, out)

    # A header argument replaces a default of the same name, whatever its case.
    for _name, orig, val in call_args(ctx, "header"):
        if val is not None:
            wire = orig.lower()
            for key in [k for k in out if isinstance(k, str) and k.lower() == wire]:
                del out[key]
            out[wire] = vs.stringify(val)

    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a cookie of the same name among those the
    # caller's headers already send.
    sent = [(orig, val) for _name, orig, val in call_args(ctx, "cookie") if val is not None]
    if sent:
        names = [n for orig, val in sent
                 for n in ([vs.escurl(k) for k in vs.keysof(val)] if vs.ismap(val) else [orig])]
        kept: list[str] = []
        for key in [k for k in out if isinstance(k, str) and k.lower() == "cookie"]:
            given = out.pop(key)
            if isinstance(given, str):
                kept.extend(cookie_keep(given, names))
        for orig, val in sent:
            pair = _cookie_pair(orig, val)
            if pair != "":
                kept.append(pair)
        if kept:
            out["cookie"] = "; ".join(kept)

    return out


def cookie_keep(header: str, names: list[str]) -> list[str]:
    """The caller's cookie pieces with the named cookies removed.

    A cookie is one ;-delimited piece, whatever its value holds.
    """
    kept: list[str] = []
    for piece in header.split(";"):
        cookie = piece.strip()
        if cookie != "" and cookie.split("=", 1)[0].strip() not in names:
            kept.append(cookie)
    return kept
