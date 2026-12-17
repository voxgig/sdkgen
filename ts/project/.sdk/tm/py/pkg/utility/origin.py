# ProjectName SDK utility: origin

from __future__ import annotations
from collections.abc import Mapping
from types import MappingProxyType
from typing import Any
import re
from urllib.parse import urlsplit

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.option import OPTION, option


# Scheme, host and port; a URL that names no port is on its scheme's own.
def origin_of(url: Any) -> Any:
    try:
        parts = urlsplit(url)
        return (parts.scheme, parts.hostname,
                parts.port or {"http": 80, "https": 443}.get(parts.scheme))
    except ValueError:
        return url


# An absolute http or https URL's origin; None for any other text.
def _url_origin(url: Any) -> Any:
    if not isinstance(url, str):
        return None
    try:
        parts = urlsplit(url)
        parts.port
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return None
    return origin_of(url)


# The origins a link declares for itself; the model's bn.link.origins.
def link_origins(link: Any) -> list[Any]:
    origins = link.get("origins") if isinstance(link, dict) else None
    return origins if isinstance(origins, list) else []


# The API's origins: the client's base, a server the context's point
# declares, and an origin the link declares, compared by exact origin. A URL
# that does not parse, and a server still naming a variable, name none.
def api_origin(ctx: Any, url: Any, link: Any = None) -> bool:
    origin = _url_origin(url)
    if origin is None:
        return False
    servers = vs.getprop(getattr(ctx, "point", None), "servers")
    declared = [option(ctx, OPTION["base"])] + \
        [vs.getprop(server, "url") for server in (servers if isinstance(servers, list) else [])] + \
        link_origins(link)
    return any(isinstance(one, str) and re.search(r"[{}]", one) is None and
               origin == _url_origin(one) for one in declared)


# A bare request is a fetch definition whose `bare` key holds its headers as
# the transport sends them. No wrapper adds to it, signs it or answers its
# refusal with a credential; the base transport refuses it unless its
# headers still read the same, and sends that record.
def mark_bare(fetchdef: dict[str, Any]) -> dict[str, Any]:
    record = _header_record(fetchdef.get("headers"))
    fetchdef["bare"] = MappingProxyType({} if record is None else record)
    return fetchdef


def is_bare(fetchdef: Any) -> bool:
    return isinstance(fetchdef, dict) and isinstance(fetchdef.get("bare"), Mapping)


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


def bare_refusal(ctx: Any, fetchdef: dict[str, Any]) -> Any:
    built = fetchdef["bare"]
    now = _header_record(fetchdef.get("headers"))
    if now is None:
        return ctx.make_error("binary_link_refused",
                              "a request to another origin carries headers that cannot be read")
    names = sorted(name for name in set(built) | set(now) if built.get(name) != now.get(name))
    if not names:
        return None
    return ctx.make_error("binary_link_refused",
                          "a request to another origin had its headers changed after it was built: " +
                          ", ".join(names))
