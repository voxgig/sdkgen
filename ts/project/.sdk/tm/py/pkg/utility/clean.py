# ProjectName SDK utility: clean

from __future__ import annotations
from typing import Any, Iterable
import base64
from bisect import bisect_right
import json
from numbers import Number
import re
import threading
from types import ModuleType
from urllib.parse import quote

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.binary_source import read_once
from projectname_sdk.schema import OPTION, OPTSPEC
from projectname_sdk.utility.media import RAW_BODY, header_value, is_binary_response
from projectname_sdk.utility.plain import wire_text


# Everything that leaves the pipeline passes through clean: the error, the
# explain record, the serialised context, and whatever a feature emits.
# Two layers: every registered secret VALUE (and its encoded forms) is
# replaced wherever it appears in a string, and every value under a
# sensitive KEY name is masked whatever it holds. Inside the pipeline data
# stays raw, so a hook can still read the header it must add to.

_MAXDEPTH = 32
_CIRCULAR = "[circular]"

# A dropped value (a function) - distinct from None, which is data.
_DROP = object()

# The key of what stands in for a body of bytes; its value is the kind.
_BINARY = "binary$"

# An escape that can hide what a JSON string says from a search of the text.
_ESCAPED = re.compile(r'\\["/u\\]')

# An escape that the end of a text cuts short.
_CUT = re.compile(r"\\(u[0-9a-f]{0,3})?\Z", re.IGNORECASE | re.ASCII)

# Where a URL begins, its scheme in any case: as it stands, percent-encoded or
# in base64.
_URL_START = re.compile(r"https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)",
                        re.IGNORECASE | re.ASCII)

# The search of a text for held links stays linear while no link holds more
# URLs than this.
_MOST_URLS = 8

# How many JSON strings deep a text is searched: each doubles the backslashes
# of what it holds.
_MAXNEST = 8

# What stands between a name and its value.
_COLON = re.compile(r"[\x00-\x20]*:[\x00-\x20]*")

# What to stop at in a value, and within one that is a list or a map.
_VALUE = re.compile(r'[\x00-\x20",\[\]{}]')
_NESTED = re.compile(r'"|[\[{]+|[\]}]+')

# Half of a surrogate pair, which JSON.stringify escapes and UTF-8 refuses.
_SURROGATE = re.compile("[\ud800-\udfff]")


def _normkey(key: Any) -> str:
    return str(key).lower().replace("-", "").replace("_", "")


# The names a list of keys gives, each as a key is compared.
def _clean_keys(keys: Any) -> list[str]:
    return [k for k in (_normkey(v) for v in clean_values(keys)) if k != ""]


def clean_values(values: Any) -> list[str]:
    return [v for v in values if isinstance(v, str)] if isinstance(values, list) else []


def _count(val: Any, dflt: int) -> int:
    if isinstance(val, float) and val.is_integer():
        val = int(val)
    return val if isinstance(val, int) and not isinstance(val, bool) and 0 <= val else dflt


def clean_defaults() -> dict[str, Any]:
    """Each clean setting's default: the table's where the spec holds a type, else the spec's."""
    out: dict[str, Any] = {}
    for key in ["active", "keys", "values", "mask", "hint", "min"]:
        entry = OPTION.get("clean." + key) or {}
        out[key] = vs.clone(entry["default"]) if "default" in entry else \
            vs.getpath(OPTSPEC, entry.get("path", "clean." + key))
    return out


def _prop(obj: Any, name: str) -> Any:
    if isinstance(obj, dict):
        return obj.get(name)
    return getattr(obj, name, None)


# A context without options (make_error accepts a bare one) still masks by
# the defaults.
def _clean_config(ctx: Any) -> dict[str, Any]:
    cfg = _prop(ctx, "cleancfg")
    if isinstance(cfg, dict) and isinstance(cfg.get("values"), list):
        return cfg
    return make_clean_config(clean_defaults())


# The client's registry, and what this call alone masks beside it.
def _call_config(ctx: Any) -> dict[str, Any]:
    cfg = _clean_config(ctx)
    own = _prop(_prop(ctx, "out"), "clean")
    links = _call_links(ctx, cfg["min"])
    if own is None and links is None:
        return cfg
    return {**cfg, "values": _longest_first(cfg["values"] + (own or [])), "links": links}


# The model says where a link may stand: its name need not tell a capability.
# None is registered, for a list holds many, and an entity keeps its own. The
# URLs come sorted, each with the place of the longest other that it begins
# with; the forms that name no host are told by standing alone.
def _call_links(ctx: Any, least: int) -> dict[str, Any] | None:
    entity = _prop(ctx, "entity")
    if entity is None:
        return None
    paths = _prop(_prop(_prop(_prop(ctx, "config"), "entity"), entity.get_name()), "links")
    if not isinstance(paths, list):
        return None

    met: set[str] = set()
    held: set[str] = set()
    alone: set[str] = set()

    def add(link: Any) -> None:
        if isinstance(link, str) and least <= len(link) and link not in met and \
                ("/" in link or "?" in link):
            met.add(link)
            for form in _forms(link):
                (held if _URL_START.match(form) and len(_URL_START.findall(form)) <= _MOST_URLS
                 else alone).add(form)

    fields = []
    for path in paths:
        if path.startswith("header:"):
            add(header_value(_prop(_prop(ctx, "response"), "headers"), path[7:].lower()))
        else:
            fields.append(path.split("."))

    # An answer already read has its text on the response before a result is made.
    result, response = _prop(ctx, "result"), _prop(ctx, "response")
    body, resdata, text = [_prop(result, name) for name in ("body", "resdata", "text")]
    ctype = header_value(_prop(response, "headers"), "content-type")
    if text is None and not is_binary_response(_prop(ctx, "point"), ctype):
        text = _prop(response, "body")

    # The list grows as it is walked, and each value in it is read once.
    nodes = [_prop(entity, "_data"), _prop(ctx, "reqdata"), body]
    nodes += [getattr(record, "_data", record)
              for record in (resdata if isinstance(resdata, list) else [resdata])]
    read = set()
    for node in nodes:
        if not isinstance(node, (dict, list, tuple)) or id(node) in read:
            continue
        read.add(id(node))
        if isinstance(node, dict):
            for names in fields:
                val: Any = node
                for name in names:
                    val = val.get(name) if isinstance(val, dict) else None
                add(val)
            nodes += list(node.values())
        else:
            nodes += node

    # An event stream, or an answer that did not parse, has its fields there alone.
    if isinstance(text, str) and (body is None or _prop(body, RAW_BODY) is not None):
        for link in _field_texts(text, [names[-1] for names in fields]):
            add(link)

    if not held and not alone:
        return None
    return {**_sort_links(sorted(held)), "alone": alone}


def _sort_links(urls: list[str]) -> dict[str, Any]:
    inner: list[int] = []
    for i, url in enumerate(urls):
        at = i - 1
        while -1 < at and not url.startswith(urls[at]):
            at = inner[at]
        inner.append(at)
    return {"urls": urls, "inner": inner}


# The longest URL held that a text begins with at a place. Each one that it
# does begins the last of them sorted before the text as well. A slice copies,
# so the text is read only as far as a URL held still follows it.
def _link_at(links: dict[str, Any], text: str, start: int) -> str | None:
    urls, inner = links["urls"], links["inner"]
    at, size = 0, 64
    while True:
        head = text[start:start + size]
        at = bisect_right(urls, head, at)
        if len(head) < size or len(urls) <= at or not urls[at].startswith(head):
            break
        size *= 2
    at -= 1
    while -1 < at and not head.startswith(urls[at]):
        at = inner[at]
    return urls[at] if -1 < at else None


def make_clean_config(cleanopts: Any) -> dict[str, Any]:
    opts = cleanopts if isinstance(cleanopts, dict) else {}
    mask = opts.get("mask")
    return {
        "active": opts.get("active") is not False,
        "keys": _clean_keys(opts.get("keys")),
        "values": [],
        "mask": mask if isinstance(mask, str) else "[redacted]",
        "hint": _count(opts.get("hint"), 0),
        "min": max(1, _count(opts.get("min"), 4)),
    }


# The encoded forms a value travels in: Basic and Bearer both carry base64,
# a query credential is percent-encoded, and a JSON dump escapes it.
def _forms(value: str) -> list[str]:
    out = [value]

    def add(s: str) -> None:
        if s != "" and s not in out:
            out.append(s)

    try:
        add(base64.b64encode(value.encode("utf-8")).decode("ascii"))
    except Exception:
        pass
    try:
        add(quote(value, safe="!~*'()"))
    except Exception:
        pass
    try:
        add(json.dumps(value, ensure_ascii=False)[1:-1])
        add(json.dumps(value)[1:-1])
    except Exception:
        pass
    return out


# Longest first, so a prefix of one value cannot break another.
def _longest_first(values: list[str]) -> list[str]:
    return sorted(values, key=len, reverse=True)


# Requests on other threads clean while one registers, so a registration
# publishes a new list and never changes a published one.
_REGISTERING = threading.Lock()


# Register a secret value. Idempotent; shorter than `min` is not a secret
# the SDK can mask without blanking ordinary text.
def _register(values: list[str], least: int, value: Any) -> list[str]:
    if not isinstance(value, str) or len(value) < least:
        return values
    added = [form for form in _forms(value) if least <= len(form) and form not in values]
    return _longest_first(values + added) if added else values


def clean_add_util(ctx: Any, value: Any) -> None:
    cfg = _clean_config(ctx)
    with _REGISTERING:
        cfg["values"] = _register(cfg["values"], cfg["min"], value)


# For a value that is a secret of this call alone, which ends with it: a
# client that kept each would hold and search more with every download.
def clean_add_call_util(ctx: Any, value: Any) -> None:
    out = _prop(ctx, "out")
    if out is None:
        clean_add_util(ctx, value)
    else:
        out["clean"] = _register(out.get("clean") or [], _clean_config(ctx)["min"], value)


# Every scalar under a sensitive name, at any depth and of any shape: a
# credential mistyped as a map or a number is still a credential, and the
# validation error that rejects it quotes it.
def clean_add_sensitive(ctx: Any, val: Any, under: bool = False, depth: int = 0,
                        seen: list[int] | None = None) -> None:
    if val is None or _MAXDEPTH <= depth or isinstance(val, bool):
        return
    if isinstance(val, (str, Number)):
        if under:
            clean_add_util(ctx, str(val))
            clean_add_util(ctx, wire_text(val))
        return
    if not isinstance(val, (dict, list, tuple)):
        return
    seen = [] if seen is None else seen
    if id(val) in seen:
        return
    seen.append(id(val))
    if isinstance(val, dict):
        for k, v in val.items():
            clean_add_sensitive(ctx, v, under or clean_key(ctx, k), depth + 1, seen)
    else:
        for v in val:
            clean_add_sensitive(ctx, v, under, depth + 1, seen)


def _mask_value(cfg: dict[str, Any], value: str) -> str:
    hint = cfg["hint"]
    if 0 < hint and len(value) > 2 * hint:
        return str(cfg["mask"]) + value[-hint:]
    return str(cfg["mask"])


def _clean_string(cfg: dict[str, Any], text: str, nest: int = 0) -> str:
    links = cfg.get("links")
    if links is not None and text in links["alone"]:
        return _mask_value(cfg, text)
    spans = _field_spans(cfg, text, nest)
    if links is not None:
        spans += _link_spans(cfg, links, text)
    out = _mask_spans(cfg, text, spans)
    for value in cfg["values"]:
        if value in out:
            out = out.replace(value, _mask_value(cfg, value))
    return out


# What stands in a text from one place to another, and what to write there.
_Span = tuple[int, int, str]


# The secrets of a text are masked at once: a mask could hide a name or a link
# from the next search. A registered value that holds a field, as a key file
# does, is masked whole.
def _mask_spans(cfg: dict[str, Any], text: str, spans: list[_Span]) -> str:
    if not spans:
        return text

    for value in cfg["values"]:
        at = text.find(value)
        while -1 < at:
            spans.append((at, at + len(value), _mask_value(cfg, value)))
            at = text.find(value, at + len(value))

    out: list[str] = []
    last: _Span = (0, 0, "")
    for span in sorted(spans, key=lambda s: (s[0], -s[1])):
        if last[1] <= span[0]:
            out += [last[2], text[last[1]:span[0]]]
            last = span
        elif last[1] < span[1]:
            last = (last[0], span[1], cfg["mask"])
    return "".join(out) + last[2] + text[last[1]:]


def _link_spans(cfg: dict[str, Any], links: dict[str, Any], text: str) -> list[_Span]:
    spans: list[_Span] = []
    for found in _URL_START.finditer(text):
        link = _link_at(links, text, found.start())
        if link is not None:
            spans.append((found.start(), found.start() + len(link), _mask_value(cfg, link)))
    return spans


# JSON inside a text: what stands under a sensitive name, and each string that
# holds JSON or a link in turn. A text need not begin where a string does, so
# each quote may open one: every second quote belongs to the same reading,
# which masks a value within another once.
def _field_spans(cfg: dict[str, Any], text: str, nest: int) -> list[_Span]:
    spans: list[_Span] = []
    named: dict[str, bool] = {}
    links = cfg.get("links")
    alone = None if links is None else links["alone"]
    masked = [0, 0]
    reading = 0
    at = text.find('"')
    while -1 < at:
        end = _string_end(text, at)
        token = text[at:end]
        start = _field_value(text, end)
        if masked[reading] <= start:
            secret = named.get(token)
            if secret is None:
                secret = named[token] = _sensitive_key(cfg, _unquote(token))
            if secret:
                to = masked[reading] = _value_end(text, start)
                if text[start:to] not in ("", "null"):
                    held = _unquote(text[start:to])
                    spans.append((start, to, _quote(
                        cfg["mask"] if held is None else _mask_value(cfg, held))))
        held = _unquote_cut(token) if _ESCAPED.search(token) else None
        if held is not None:
            clear = _clean_string(cfg, held, nest + 1) if nest < _MAXNEST else cfg["mask"]
            if held != clear:
                spans.append((at, end, _quote(clear)))
        link = _between(token) if alone else ""
        if alone and link in alone:
            spans.append((at + 1, at + 1 + len(link), _mask_value(cfg, link)))
        reading = 1 - reading
        at = text.find('"', max(at + 1, end - 1))
    return spans


# Where the value of a JSON field begins, for a name that ends at `end`; -1
# where no value follows it.
def _field_value(text: str, end: int) -> int:
    colon = _COLON.match(text, end)
    return -1 if colon is None else colon.end()


# What a text states, as JSON does, for each field of these names, however it
# spells them.
def _field_texts(text: str, names: list[str]) -> list[str | None]:
    out: list[str | None] = []
    at = text.find('"')
    while -1 < at:
        end = _string_end(text, at)
        start = _field_value(text, end)
        if -1 < start and text.startswith('"', start) and _unquote(text[at:end]) in names:
            out.append(_unquote_cut(text[start:_string_end(text, start)]))
        at = text.find('"', max(at + 1, end - 1))
    return out


# Past the JSON string that begins at `at`: a quote ends it unless an odd run
# of backslashes stands before that quote.
def _string_end(text: str, at: int) -> int:
    start = at + 1
    while True:
        end = text.find('"', start)
        if end < 0:
            return len(text)
        if "\\" != text[end - 1]:
            return end + 1
        part = text[start:end]
        if 0 == (len(part) - len(part.rstrip("\\"))) % 2:
            return end + 1
        start = end + 1


# Past the JSON value that begins at `at`, a list or a map whole.
def _value_end(text: str, at: int) -> int:
    depth = 0
    while True:
        found = (_NESTED if 0 < depth else _VALUE).search(text, at)
        if found is None:
            return len(text)
        at = found.end()
        if '"' == found[0]:
            at = _string_end(text, found.start())
            if 0 == depth:
                return at
        elif found[0][0] in "[{":
            depth += len(found[0])
        elif depth <= len(found[0]):
            return found.start() + depth
        else:
            depth -= len(found[0])


# What a JSON string says; None where the text is no whole one.
def _unquote(token: str) -> str | None:
    if len(token) < 2 or not token.startswith('"') or not token.endswith('"'):
        return None
    if "\\" not in token:
        return token[1:-1]
    try:
        return str(json.loads(token))
    except ValueError:
        return None


# A JSON string as JSON.stringify writes it.
def _quote(text: str) -> str:
    return _SURROGATE.sub(lambda half: "\\u%04x" % ord(half[0]), json.dumps(text, ensure_ascii=False))


# What stands between a string's quotes, the last of which a cut text lacks.
def _between(token: str) -> str:
    return token[1:-1] if 1 < len(token) and token.endswith('"') else token[1:]


# As _unquote, for a string that may run past the end of its text.
def _unquote_cut(token: str) -> str | None:
    for whole in (token, token + '"', _CUT.sub("", token) + '"'):
        held = _unquote(whole)
        if held is not None:
            return held
    return None


def _sensitive_key(cfg: dict[str, Any], key: Any) -> bool:
    if key is None or isinstance(key, bool) or isinstance(key, (int, float)):
        return False
    nk = _normkey(key)
    for k in cfg["keys"]:
        if k in nk:
            return True
    return False


# A class and a module are code as a function is, and hold no data of a request.
def _is_function(val: Any) -> bool:
    return callable(val) or isinstance(val, ModuleType)


# What a link states for itself is a secret of its call once the link is taken, so
# the text of the answer that holds the link is not shown before.
def _untaken_link(ctx: Any) -> bool:
    answered = _prop(_prop(_prop(ctx, "ctrl"), "transfer"), "answered")
    result = _prop(ctx, "result")
    return callable(answered) and result is not None and _prop(result, "body") is None


# The request body of a point the model marks binary, and a response body
# that is bytes, each with its type. A response read as text does not say
# how many bytes it was, so it is not sized. A string shorter than the
# registry accepts is not told from ordinary text.
def _binary_bodies(ctx: Any, cfg: dict[str, Any]) -> list[dict[str, Any]]:
    def known(*bodies: Any) -> list[Any]:
        return [v for v in bodies
                if v is not None and (not isinstance(v, str) or cfg["min"] <= len(v))]

    point = _prop(ctx, "point")
    bodies: list[dict[str, Any]] = []
    body = _prop(point, "body")
    if _prop(body, "kind") == "raw" and _prop(body, "binary") is True:
        media = _prop(body, "media")
        sources = _prop(ctx, "sources")
        raw = sources.get(RAW_BODY) if isinstance(sources, dict) and RAW_BODY in sources \
            else _prop(_prop(ctx, "reqdata"), RAW_BODY)
        bodies.append({"live": known(_prop(_prop(ctx, "spec"), "body"), raw, _prop(raw, "data")),
                       "type": media if isinstance(media, str) else None, "sized": True})
    # An encoded multipart body, and a form body that carries a file.
    fields = _prop(body, "fields")
    files = isinstance(fields, list) and any(_prop(f, "binary") is True for f in fields)
    if _prop(body, "kind") == "multipart" or (_prop(body, "kind") == "form" and files):
        spec = _prop(ctx, "spec")
        ctype = header_value(_prop(spec, "headers"), "content-type")
        bodies.append({"live": known(_prop(spec, "body")),
                       "type": ctype if "" != ctype else None, "sized": True})
    response = _prop(ctx, "response")
    ctype = header_value(_prop(response, "headers"), "content-type")
    if response is not None and (_untaken_link(ctx) or is_binary_response(point, ctype)):
        bodies.append({"live": known(_prop(response, "body"),
                                     _prop(_prop(ctx, "result"), "text")),
                       "type": ctype if "" != ctype else None, "sized": False})
    return [b for b in bodies if 0 < len(b["live"])]


# The live body is the same object, or for a string an equal one.
def _is_live(binary: dict[str, Any], val: Any) -> bool:
    for live in binary["live"]:
        if val is live or (isinstance(val, str) and isinstance(live, str) and val == live):
            return True
    return False


# Bytes are described, never copied (ADR-006): the kind, and the size and
# media type where they are known. A string is bytes only as a live body,
# and a request's is sent as UTF-8.
def _describe_binary(val: Any, bodies: list[dict[str, Any]]) -> dict[str, Any] | None:
    binary = next((b for b in bodies if _is_live(b, val)), None)
    desc: dict[str, Any] | None = None

    if isinstance(val, str):
        if binary is not None:
            desc = {_BINARY: "bytes"}
            if binary["sized"]:
                desc["size"] = len(val.encode("utf-8", "surrogatepass"))
    elif isinstance(val, (bytes, bytearray)):
        desc = {_BINARY: "bytes", "size": len(val)}
    elif isinstance(val, memoryview):
        desc = {_BINARY: "bytes", "size": val.nbytes}
    elif read_once(val):
        # Never read here, since the transport has yet to send it.
        desc = {_BINARY: "stream"}

    if desc is not None and binary is not None and binary["type"] is not None:
        desc["type"] = binary["type"]
    return desc


# A plain-data copy of what is about to leave: a `to_json` hook is honoured
# (a context serialises as its record), functions are dropped, cycles are
# cut, and no live object is shared with the copy - masking the copy must
# never mask the pipeline's own spec.
def _snapshot(cfg: dict[str, Any], binary: list[dict[str, Any]], val: Any, key: Any,
              depth: int, seen: list[int]) -> Any:
    if val is None:
        return None

    if isinstance(val, str):
        if _sensitive_key(cfg, key):
            return _mask_value(cfg, val)
        desc = _describe_binary(val, binary)
        return _clean_string(cfg, val) if desc is None else desc

    if isinstance(val, (bool, int, float)):
        return cfg["mask"] if _sensitive_key(cfg, key) else val

    if _is_function(val):
        return _DROP

    if _MAXDEPTH <= depth or id(val) in seen:
        return _CIRCULAR

    if _sensitive_key(cfg, key):
        return cfg["mask"]

    desc = _describe_binary(val, binary)
    if desc is not None:
        return desc

    seen.append(id(val))
    try:
        if isinstance(val, dict):
            return _plain(cfg, binary, val.items(), depth, seen)

        if isinstance(val, (list, tuple, set, frozenset)):
            out: list[Any] = []
            for i, item in enumerate(val):
                c = _snapshot(cfg, binary, item, i, depth + 1, seen)
                out.append(None if c is _DROP else c)
            return out

        if isinstance(val, BaseException):
            rec: dict[str, Any] = {"message": _clean_string(cfg, str(val))}
            for k, v in _public(val):
                c = _snapshot(cfg, binary, v, k, depth + 1, seen)
                if c is not _DROP:
                    rec[k] = c
            return rec

        to_json = getattr(val, "to_json", None)
        if callable(to_json):
            rec = to_json()
            if rec is not val:
                return _snapshot(cfg, binary, rec, key, depth + 1, seen)

        if hasattr(val, "__dict__"):
            return _plain(cfg, binary, _public(val), depth, seen)

        return _clean_string(cfg, str(val))
    finally:
        seen.pop()


# An object's own public attributes: the private ones hold the pipeline's
# live references (an entity's client, an error's context).
def _public(obj: Any) -> list[tuple[str, Any]]:
    return [(k, v) for k, v in vars(obj).items()
            if not str(k).startswith("_")]


def _plain(cfg: dict[str, Any], binary: list[dict[str, Any]], items: Iterable[tuple[Any, Any]],
           depth: int, seen: list[int]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for k, v in items:
        c = _snapshot(cfg, binary, v, k, depth + 1, seen)
        if c is not _DROP:
            out[_clean_name(cfg, out, str(k))] = c
    return out


# A registered value used as a property name is masked like any other
# string; names that mask alike take a counter, so none is lost.
def _clean_name(cfg: dict[str, Any], out: dict[str, Any], key: str) -> str:
    name = _clean_string(cfg, key)
    if name == key or name not in out:
        return name
    i = 1
    while name + "#" + str(i) in out:
        i += 1
    return name + "#" + str(i)


# An exception is cleaned IN PLACE: it is about to be raised, and its
# identity matters to the caller. The message lives in `args`.
def _clean_exception(cfg: dict[str, Any], binary: list[dict[str, Any]], err: BaseException) -> None:
    args = tuple(_clean_string(cfg, a) if isinstance(a, str) else a for a in err.args)
    if args != err.args:
        err.args = args

    for k, v in _public(err):
        if isinstance(v, str):
            v = _mask_value(cfg, v) if _sensitive_key(cfg, k) else _clean_string(cfg, v)
        elif v is not None and not isinstance(v, (bool, int, float)) and not _is_function(v):
            v = _snapshot(cfg, binary, v, k, 1, [])
        name = _clean_string(cfg, k)
        if name != k:
            delattr(err, k)
            name = _clean_name(cfg, vars(err), k)
        setattr(err, name, v)

    notes = getattr(err, "__notes__", None)
    if isinstance(notes, list):
        err.__notes__ = [_clean_string(cfg, n) if isinstance(n, str) else n for n in notes]


# Clean a value on its way out. A string is redacted; an exception is
# redacted in place; anything else comes back as a masked plain-data copy.
def clean_util(ctx: Any, val: Any) -> Any:
    if _clean_config(ctx)["active"] is False:
        return val

    cfg = _call_config(ctx)

    if isinstance(val, str):
        return _clean_string(cfg, val)

    binary = _binary_bodies(ctx, cfg)

    if isinstance(val, BaseException):
        _clean_exception(cfg, binary, val)
        return val

    out = _snapshot(cfg, binary, val, None, 0, [])
    return None if out is _DROP else out


# Is this key name sensitive under the context's clean configuration?
def clean_key(ctx: Any, key: Any) -> bool:
    return _sensitive_key(_clean_config(ctx), key)


# Whether a named value is a secret: by its name, or since clean would mask
# what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
def clean_secret_util(ctx: Any, key: Any, value: Any) -> bool:
    return clean_key(ctx, key) or \
        (isinstance(value, str) and value != _clean_string(_call_config(ctx), value))
