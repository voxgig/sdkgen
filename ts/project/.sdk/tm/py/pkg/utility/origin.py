# ProjectName SDK utility: origin

from __future__ import annotations
from dataclasses import dataclass
from types import MappingProxyType
from typing import Any, Callable, Mapping
import re
from urllib.parse import urljoin, urlsplit

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.option import DERIVED, OPTION, option
from projectname_sdk.utility.transfer import call_transfer


_DEFAULT_PORT = {"http": 80, "https": 443}


# Scheme, host and port, a scheme's own port left out; empty for text that
# names no host.
def origin_of(url: Any) -> str:
    if not isinstance(url, str):
        return ""
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError:
        return ""
    host = parts.hostname
    if "" == parts.scheme or not host:
        return ""
    host = "[" + host + "]" if ":" in host else host
    shown = "" if port is None or port == _DEFAULT_PORT.get(parts.scheme) else ":" + str(port)
    return parts.scheme + "://" + host + shown


def link_origins(link: Any) -> list[Any]:
    origins = link.get("origins") if isinstance(link, dict) else None
    return origins if isinstance(origins, list) else []


# The link whose URL a transfer is at: its definition's, else its call's.
def link_of(ctx: Any, fetchdef: Any = None) -> Any:
    marked = fetchdef.get("transfer") if isinstance(fetchdef, dict) else None
    return ((marked if isinstance(marked, dict) else call_transfer(ctx)) or {}).get("link")


_SERVER_VARIABLE = re.compile(r"\{([^{}]+)\}")
# A variable that opens the URL stands for its origin, as apidef reads it.
_ORIGIN_VARIABLE = re.compile(r"^\{[^{}]+\}($|[/?#])")
_SCHEME_AUTHORITY = re.compile(r"^([a-z][a-z0-9+.-]*:)?//", re.IGNORECASE)
_SCHEME = re.compile(r"^[a-z][a-z0-9+.-]*:", re.IGNORECASE)


def _text(value: Any) -> str:
    return value if isinstance(value, str) else ""


def _own(node: Any, name: str) -> str:
    return _text(node.get(name)) if isinstance(node, dict) else ""


# A point's server as the client reaches it: each variable at the caller's
# value by its name, else its default, else, in test mode, a stand-in.
def server_url(ctx: Any, server: Any) -> dict[str, Any]:
    given = vs.getprop(option(ctx, DERIVED["server"]), "variable")
    testmode = option(ctx, DERIVED["testmode"]) is True
    missing: list[str] = []
    declared = _text(vs.getprop(server, "template")) or _text(vs.getprop(server, "url"))

    def fill(found: re.Match[str]) -> str:
        name = found.group(1)
        value = _own(given, name) or _own(vs.getprop(server, "variables"), name)
        if "" != value:
            return value
        if testmode:
            return "test-" + name
        missing.append(name)
        return found.group(0)

    url = _SERVER_VARIABLE.sub(fill, declared)
    if 0 < len(missing):
        return {"url": url, "missing": missing}
    if _ORIGIN_VARIABLE.search(declared) is not None and \
            _SCHEME_AUTHORITY.search(url) is None and not url.startswith("/"):
        url = "https://" + url
    base = _text(option(ctx, OPTION["base"]))
    if "" != url and _SCHEME.search(url) is None and "" != base:
        try:
            url = urljoin(base, url)
        except ValueError:
            pass
    return {"url": url, "missing": missing}


# The API's origins: the client's base, a server the point declares, an
# origin the link declares, and, without a base, a direct() call's URL. A
# server with a variable left names none.
def api_origin(ctx: Any, url: Any, link: Any = None) -> bool:
    origin = origin_of(url)
    # A transport called without a client's context knows none.
    if "" == origin or ctx is None:
        return False
    base = option(ctx, OPTION["base"])
    declared = vs.getprop(getattr(ctx, "point", None), "servers")
    filled = [server_url(ctx, server) for server in (declared if isinstance(declared, list) else [])]
    servers = [server["url"] for server in filled if 0 == len(server["missing"])]
    direct = vs.getpath(getattr(ctx, "out", None), "direct.path") if "" == _text(base) else None
    return any(isinstance(one, str) and re.search(r"[{}]", one) is None and origin == origin_of(one)
               for one in [base, *servers, *link_origins(link), direct])


@dataclass(frozen=True)
class BareRecord:
    url: str
    method: str
    headers: Mapping[str, str]


# A bare request's `bare` key holds its URL, method and headers as built,
# and bare_request records the same on its call, so a wrapper that rebuilds
# the definition does not lose it. No wrapper signs it or adds to it, and it
# is refused unless all three still read as built.
def mark_bare(url: str, fetchdef: dict[str, Any]) -> dict[str, Any]:
    record = _header_record(fetchdef.get("headers"))
    fetchdef["bare"] = BareRecord(url, _method_of(fetchdef),
                                  MappingProxyType({} if record is None else record))
    return fetchdef


def is_bare(fetchdef: Any) -> bool:
    return isinstance(fetchdef, dict) and isinstance(fetchdef.get("bare"), BareRecord)


# The client's own tls trust judges the API's origins, and where a request that
# is not bare began, as its credentials went there.
def trust_holds(ctx: Any, url: Any, first: Any, fetchdef: Any) -> bool:
    return (not is_bare(fetchdef) and origin_of(first) == origin_of(url)) or \
        api_origin(ctx, url, link_of(ctx, fetchdef))


# The record of a bare request: its definition's, else its call's latest for
# the URL, an ended one too: an attempt given up on can still come. One to
# neither such a URL nor one of the API's origins is bare with its URL changed.
def bare_of(ctx: Any, url: Any, fetchdef: Any) -> BareRecord | None:
    if is_bare(fetchdef):
        record: BareRecord = fetchdef["bare"]
        return record
    out = getattr(ctx, "out", None)
    live, ended = vs.getprop(out, "bare"), vs.getprop(out, "bared")
    live = live if isinstance(live, list) else []
    calls = [*(ended if isinstance(ended, list) else []), *live][::-1]
    held = next((one for one in calls if url == one.url), None)
    if held is not None or 0 == len(calls):
        return held
    ours = api_origin(ctx, url, link_of(ctx, fetchdef)) or (0 == len(live) and "" == origin_of(url))
    return None if ours else calls[0]


def _method_of(fetchdef: dict[str, Any]) -> str:
    return str(fetchdef.get("method") or "GET").upper()


# The transport sends each pair a header map's items give, so a name spelled
# twice is read joined, in the order the map gives them.
def _header_record(headers: Any) -> dict[str, str] | None:
    if headers is None:
        return {}
    items = getattr(headers, "items", None)
    if not callable(items):
        return None
    out: dict[str, str] = {}
    try:
        for name, value in items():
            if value is None:
                continue
            if isinstance(name, bytes):
                name = name.decode("latin-1")
            if not isinstance(name, str):
                return None
            name = name.lower()
            value = value.decode("latin-1") if isinstance(value, bytes) else str(value)
            out[name] = out[name] + ", " + value if name in out else value
    except Exception:
        return None
    return out


def bare_refusal(ctx: Any, url: Any, fetchdef: dict[str, Any], built: BareRecord) -> Any:
    changed = "URL" if url != built.url else \
        "method" if _method_of(fetchdef) != built.method else None
    if changed is not None:
        return ctx.make_error("binary_link_refused",
                              "a request to another origin had its " + changed +
                              " changed after it was built")
    now = _header_record(fetchdef.get("headers"))
    if now is None:
        return ctx.make_error("binary_link_refused",
                              "a request to another origin carries headers that cannot be read")
    names = sorted(name for name in set(built.headers) | set(now)
                   if built.headers.get(name) != now.get(name))
    if not names:
        return None
    return ctx.make_error("binary_link_refused",
                          "a request to another origin had its headers changed after it was built: " +
                          ", ".join(names))


# A bare request as sent, with its own headers and none of the platform's
# credentials, else refused; any other request as it is.
def bare_checked(ctx: Any, url: Any, fetchdef: dict[str, Any]) -> tuple[dict[str, Any] | None, Any]:
    bare = bare_of(ctx, url, fetchdef)
    if bare is None:
        return fetchdef, None
    refused = bare_refusal(ctx, url, fetchdef, bare)
    if refused is not None:
        return None, refused
    return dict(fetchdef, headers=dict(bare.headers), credentials="omit", bare=bare), None


# The check in front of the transport the client installed: its own, the
# test feature's mock or a caller's fetcher.
def bare_guard(inner: Callable[[Any, Any, Any], Any]) -> Callable[[Any, Any, Any], Any]:
    def guarded(ctx: Any, url: Any, fetchdef: Any) -> Any:
        checked, refused = bare_checked(ctx, url, fetchdef)
        if refused is not None:
            return None, refused
        return inner(ctx, url, checked)
    return guarded
