# ProjectName SDK utility: prepare_headers

from __future__ import annotations
from typing import TYPE_CHECKING, Any, cast
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.param import call_args
from projectname_sdk.utility.media import media_headers
from projectname_sdk.utility.option import OPTION, declared_set, option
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
            drop_headers(out, [str(name).lower()])
            if val is not None:
                out[name] = val

    out = media_headers(ctx.point, out)

    # A header argument replaces a default of the same name, whatever its case.
    for _name, orig, val in call_args(ctx, "header"):
        if val is not None:
            wire = orig.lower()
            drop_headers(out, [wire])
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


def drop_headers(headers: Any, names: list[str]) -> None:
    if isinstance(headers, dict):
        for key in [k for k in headers if isinstance(k, str) and k.lower() in names]:
            del headers[key]


# The control of a direct call, with the headers it passes beside it over the control's own.
def direct_ctrl(fetchargs: Any) -> dict[str, Any]:
    ctrl = dict(to_map(vs.getprop(fetchargs, "ctrl")) or {})
    own = vs.getprop(fetchargs, "headers")
    if isinstance(own, dict):
        headers = dict(to_map(ctrl.get("headers")) or {})
        drop_headers(headers, [str(name).lower() for name in own])
        ctrl["headers"] = {**headers, **own}
    return ctrl


# The lower-case names of the headers a call passes itself.
def own_headers(ctx: ProjectNameContext) -> list[str]:
    own = [wire.lower() for _name, wire, val in call_args(ctx, "header") if val is not None]
    call = getattr(getattr(ctx, "ctrl", None), "headers", None)
    if isinstance(call, dict):
        own += [str(name).lower() for name, val in call.items() if val is not None]
    return own


# The lower-case names of the headers the schemes send a credential in.
def scheme_headers(ctx: ProjectNameContext, schemes: list[Any], lone: bool) -> list[str]:
    asked = option(ctx, OPTION["auth.name"]) if lone else None
    names: list[Any] = []
    for scheme in schemes:
        if "hmac" == vs.getprop(scheme, "kind"):
            names.append(vs.getprop(vs.getprop(scheme, "hmac"), "header"))
            continue
        auth = vs.getprop(scheme, "auth")
        if "header" == (vs.getprop(auth, "in") or "header"):
            names += [vs.getprop(auth, "name"), asked]
    return [name.lower() for name in names if isinstance(name, str) and "" != name]


def _set_schemes(authset: Any) -> list[Any]:
    schemes = vs.getprop(authset, "scheme")
    return schemes if isinstance(schemes, list) else []


# Beside a credential of the client's, a caller's header under a scheme's name
# stays only where the call passes it or its scheme lacks a credential.
def drop_caller_headers(ctx: ProjectNameContext, headers: Any, own: list[str],
                        lacking: list[Any]) -> None:
    schemes = _set_schemes(declared_set(ctx))
    lone = 1 == len(schemes)
    kept = own + scheme_headers(ctx, lacking, lone)
    sets = vs.getprop(ctx.config, "sets")
    first = _set_schemes(sets[0]) if isinstance(sets, list) and sets else []
    names = scheme_headers(ctx, first, False) + scheme_headers(ctx, schemes, lone)
    drop_headers(headers, [name for name in names if name not in kept])


# A redirect to another origin drops only the headers the registry knows.
def register_headers(ctx: ProjectNameContext) -> None:
    schemes = _set_schemes(declared_set(ctx))
    names = scheme_headers(ctx, schemes, 1 == len(schemes))
    sets = vs.getprop(ctx.config, "sets")
    for authset in sets if isinstance(sets, list) else []:
        names += scheme_headers(ctx, _set_schemes(authset), False)
    headers = getattr(ctx.spec, "headers", None)
    if isinstance(headers, dict):
        for name, val in headers.items():
            if val is not None and str(name).lower() in names:
                ctx.utility.clean_add(ctx, vs.stringify(val))
