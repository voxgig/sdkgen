# ProjectName SDK utility: clean

from __future__ import annotations
from typing import Any, Iterable
import base64
import json
from numbers import Number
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


# What a copy does not enter: the values it is within, by id, and each it cut
# short, as the ways through many that all hold one another are countless.
class _Seen:
    def __init__(self) -> None:
        self.held: dict[int, Any] = {}
        self.cuts = 0


# A dropped value (a function) - distinct from None, which is data.
_DROP = object()

# The key of what stands in for a body of bytes; its value is the kind.
_BINARY = "binary$"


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


# Requests on other threads clean while one registers, so a registration
# publishes a new list and never changes a published one.
_REGISTERING = threading.Lock()


# Register a secret value. Idempotent; shorter than `min` is not a secret
# the SDK can mask without blanking ordinary text.
def clean_add_util(ctx: Any, value: Any) -> None:
    cfg = _clean_config(ctx)
    if not isinstance(value, str) or len(value) < cfg["min"]:
        return
    with _REGISTERING:
        values = cfg["values"]
        added = [form for form in _forms(value)
                 if len(form) >= cfg["min"] and form not in values]
        if added:
            cfg["values"] = sorted(values + added, key=len, reverse=True)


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


def _clean_string(cfg: dict[str, Any], text: str) -> str:
    out = text
    for value in cfg["values"]:
        if value in out:
            out = out.replace(value, _mask_value(cfg, value))
    return out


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
    if response is not None and is_binary_response(point, ctype):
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
              depth: int, seen: _Seen) -> Any:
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

    if _MAXDEPTH <= depth:
        return _CIRCULAR
    if id(val) in seen.held:
        seen.cuts += 1
        return _CIRCULAR

    if _sensitive_key(cfg, key):
        return cfg["mask"]

    desc = _describe_binary(val, binary)
    if desc is not None:
        return desc

    cuts = seen.cuts
    seen.held[id(val)] = val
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
        if cuts == seen.cuts:
            del seen.held[id(val)]


# An object's own public attributes: the private ones hold the pipeline's
# live references (an entity's client, an error's context).
def _public(obj: Any) -> list[tuple[str, Any]]:
    return [(k, v) for k, v in vars(obj).items()
            if not str(k).startswith("_")]


def _plain(cfg: dict[str, Any], binary: list[dict[str, Any]], items: Iterable[tuple[Any, Any]],
           depth: int, seen: _Seen) -> dict[str, Any]:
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
            v = _snapshot(cfg, binary, v, k, 1, _Seen())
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
    cfg = _clean_config(ctx)

    if cfg["active"] is False:
        return val

    if isinstance(val, str):
        return _clean_string(cfg, val)

    binary = _binary_bodies(ctx, cfg)

    if isinstance(val, BaseException):
        _clean_exception(cfg, binary, val)
        return val

    out = _snapshot(cfg, binary, val, None, 0, _Seen())
    return None if out is _DROP else out


# Is this key name sensitive under the context's clean configuration?
def clean_key(ctx: Any, key: Any) -> bool:
    return _sensitive_key(_clean_config(ctx), key)


# Whether a named value is a secret: by its name, or by a registered value
# it holds. Answered with clean off too: a redirect asks, not a diagnostic.
def clean_secret_util(ctx: Any, key: Any, value: Any) -> bool:
    cfg = _clean_config(ctx)
    if _sensitive_key(cfg, key):
        return True
    return isinstance(value, str) and any(v in value for v in cfg["values"])
