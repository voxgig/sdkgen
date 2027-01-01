# ProjectName SDK utility: prepare_headers

from __future__ import annotations
import re
from typing import TYPE_CHECKING, Any
from urllib.parse import unquote
from projectname_sdk.core.helpers import to_map
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.param import call_args
from projectname_sdk.utility.media import media_headers
from projectname_sdk.utility.option import OPTION, declared_set, option
from projectname_sdk.utility.clean import clean_add_sensitive
from projectname_sdk.utility.make_url import escaped, part_url
from projectname_sdk.utility.plain import header_map, header_text, own_text, wire_text

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# The form style of a cookie parameter: a list repeats the name, a map sends
# its own keys, and every value is percent-encoded.
def _cookie_pair(wire: str, val: Any) -> str:
    def esc(v: Any) -> str:
        return escaped("null" if v is None else v)
    if vs.islist(val) and not own_text(val):
        pairs = [wire + "=" + esc(item) for item in val]
    elif vs.ismap(val):
        pairs = [vs.escurl(wire_text(key)) + "=" + esc(val[key]) for key in vs.keysof(val)]
    else:
        pairs = [wire + "=" + esc(val)]
    return "; ".join(pairs)


def prepare_headers_util(ctx: ProjectNameContext) -> dict[str, Any]:
    out = header_map(option(ctx, OPTION["headers"])) or {}

    # A call's own headers replace the client's of the same name, whatever its case.
    call = _call_headers(ctx)
    if call is not None:
        clean_add_sensitive(ctx, {"headers": call})
        for name, val in call.items():
            drop_headers(out, [str(name).lower()])
            if val is not None:
                out[name] = val

    out = media_headers(ctx.point, out)

    # A header argument replaces a default of the same name, whatever its case.
    for _name, orig, val in carried_args(ctx, "header"):
        wire = orig.lower()
        drop_headers(out, [wire])
        out[wire] = header_text(wire, val)

    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a same-named cookie the caller's headers send.
    sent = carried_args(ctx, "cookie")
    if sent:
        names = [n for _name, orig, val in sent
                 for n in ([escaped(k) for k in vs.keysof(val)] if vs.ismap(val) else [orig])]
        pairs = [_cookie_pair(orig, val) for _name, orig, val in sent]
        set_cookies(out, sent_cookies(out, names) + [pair for pair in pairs if "" != pair])

    # One cookie header goes out, however often the caller spells its name.
    if 1 < len([key for key in out if isinstance(key, str) and "cookie" == key.lower()]):
        set_cookies(out, sent_cookies(out, []))

    return out


def _call_headers(ctx: ProjectNameContext) -> dict[str, Any] | None:
    return header_map(getattr(getattr(ctx, "ctrl", None), "headers", None))


# The arguments of one kind that go out, each with the name it is sent under. One
# that the entity's match holds gives way to the call's own headers.
def carried_args(ctx: ProjectNameContext, kind: str) -> list[tuple[str, str, Any]]:
    headers = _call_headers(ctx)
    own = [placed("header", name) for name in headers or {}] + \
        _cookie_names(sent_cookies(headers, []))
    return [(name, wire, val) for name, wire, val, held in call_args(ctx, kind)
            if val is not None and not (held and placed(kind, wire) in own)]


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


# The cookies these headers send, however the header is spelled, less the named ones.
def sent_cookies(headers: Any, names: list[str]) -> list[str]:
    if not isinstance(headers, dict):
        return []
    return [cookie for key, val in headers.items()
            if isinstance(key, str) and "cookie" == key.lower() and isinstance(val, str)
            for cookie in cookie_keep(val, names)]


def set_cookies(headers: Any, cookies: list[str]) -> None:
    drop_headers(headers, ["cookie"])
    if cookies:
        headers["cookie"] = "; ".join(cookies)


def drop_headers(headers: Any, names: list[str]) -> None:
    if isinstance(headers, dict):
        for key in [k for k in headers if isinstance(k, str) and k.lower() in names]:
            del headers[key]


# The control of a direct call, with the headers it passes beside it over the control's own.
def direct_ctrl(fetchargs: Any) -> dict[str, Any]:
    ctrl = dict(to_map(vs.getprop(fetchargs, "ctrl")) or {})
    own = vs.getprop(fetchargs, "headers")
    if isinstance(own, dict):
        headers = header_map(ctrl.get("headers")) or {}
        drop_headers(headers, [str(name).lower() for name in own])
        ctrl["headers"] = {**headers, **own}
    return ctrl


# A name after the place it is sent in. A header's has no case; a cookie's
# and a query parameter's have one.
def placed(where: str, name: Any) -> str:
    return where + ":" + (str(name).lower() if "header" == where else str(name))


def _parted(pair: str) -> tuple[str, str]:
    name, _, value = pair.partition("=")
    return name.strip(), value.strip()


def _path_query(path: Any) -> list[tuple[str, str]]:
    query = part_url(path)[1][1:] if isinstance(path, str) else ""
    pairs = [_parted(pair) for pair in query.split("&") if "" != pair]
    return [(unquote(name), value) for name, value in pairs]


def _cookie_names(cookies: list[str]) -> list[str]:
    return [placed("cookie", _parted(cookie)[0]) for cookie in cookies]


def _names_in(headers: Any, query: Any, path: Any) -> list[str]:
    def given(bag: Any) -> list[Any]:
        return [key for key, val in bag.items() if val is not None] if isinstance(bag, dict) else []

    params = given(query) + [name for name, _value in _path_query(path)]
    return ([placed("header", name) for name in given(headers)]
            + _cookie_names(sent_cookies(headers, []))
            + [placed("query", name) for name in params])


# The names a call passes itself: in its headers, its declared header and
# cookie arguments, the query of a direct call or of the path, and the headers
# that its link states. A query argument gives way to the client's credential:
# the types name it, so a call may pass a placeholder there.
def own_names(ctx: ProjectNameContext) -> list[str]:
    point = getattr(ctx, "point", None)

    cookies = [_cookie_pair(wire, val) for _name, wire, val in carried_args(ctx, "cookie")]
    direct = (getattr(ctx, "out", None) or {}).get("direct") or {}
    path = direct.get("path")
    return ([placed("header", wire) for _name, wire, _val in carried_args(ctx, "header")]
            + _cookie_names(cookie_keep(";".join(cookies), []))
            + _names_in(_call_headers(ctx), direct.get("query"),
                        vs.getprop(point, "orig") if path is None else path)
            + _names_in(direct.get("headers"), None, None))


def sent_names(ctx: ProjectNameContext) -> list[str]:
    spec = ctx.spec
    return _names_in(getattr(spec, "headers", None), getattr(spec, "query", None),
                     getattr(spec, "path", None))


def scheme_names(ctx: ProjectNameContext, schemes: list[Any], lone: bool) -> list[str]:
    asked = option(ctx, OPTION["auth.name"]) if lone else None
    names: list[str] = []
    for scheme in schemes:
        auth = vs.getprop(scheme, "auth")
        where = vs.getprop(auth, "in") or "header"
        sent = [vs.getprop(auth, "name"), asked]
        if "hmac" == vs.getprop(scheme, "kind"):
            where, sent = "header", [vs.getprop(vs.getprop(scheme, "hmac"), "header")]
        names += [placed(where, name) for name in sent if isinstance(name, str) and "" != name]
    return names


def _set_schemes(authset: Any) -> list[Any]:
    schemes = vs.getprop(authset, "scheme")
    return schemes if isinstance(schemes, list) else []


def config_sets(ctx: ProjectNameContext) -> list[Any]:
    sets = vs.getprop(ctx.config, "sets")
    return sets if isinstance(sets, list) else []


# The names these sets and the client's own send a credential under.
def credential_names(ctx: ProjectNameContext, sets: list[Any]) -> list[str]:
    schemes = _set_schemes(declared_set(ctx))
    names = scheme_names(ctx, schemes, 1 == len(schemes))
    for authset in sets:
        names += scheme_names(ctx, _set_schemes(authset), False)
    return names


# Beside a credential of the client's, what the caller set under a scheme's
# name stays only where the call passes it or its scheme lacks a credential.
# Takes the rest out of the headers, and returns the query parameters that go.
def drop_caller(ctx: ProjectNameContext, headers: Any, own: list[str],
                lacking: list[Any]) -> list[str]:
    kept = own + scheme_names(ctx, lacking, 1 == len(_set_schemes(declared_set(ctx))))
    names = [name for name in credential_names(ctx, config_sets(ctx)[:1]) if name not in kept]

    def sent_in(where: str) -> list[str]:
        return [name[len(where) + 1:] for name in names if name.startswith(where + ":")]

    drop_headers(headers, sent_in("header"))
    cookies = sent_cookies(headers, sent_in("cookie"))
    if len(cookies) < len(sent_cookies(headers, [])):
        set_cookies(headers, cookies)
    return sent_in("query")


# A value the caller sends under a scheme's name is a credential: a redirect
# to another origin and a cleaned copy drop only what the registry knows.
def register_caller(ctx: ProjectNameContext) -> None:
    names = credential_names(ctx, config_sets(ctx))
    spec = ctx.spec
    headers = getattr(spec, "headers", None)

    def add(where: str, name: Any, *values: Any) -> None:
        for val in values if placed(where, name) in names else ():
            if val is not None:
                ctx.utility.clean_add(ctx, wire_text(val))

    for name, val in (headers or {}).items():
        add("header", name, val)
    for name, val in map(_parted, sent_cookies(headers, [])):
        add("cookie", name, val, unquote(val))
    for name, val in (getattr(spec, "query", None) or {}).items():
        add("query", name, val)
    for name, val in _path_query(getattr(spec, "path", None)):
        param = re.fullmatch(r"\{(.*)\}", val)
        if param is None:
            add("query", name, val, unquote(val))
        else:
            add("query", name, vs.getprop(getattr(spec, "params", None), param.group(1)))
