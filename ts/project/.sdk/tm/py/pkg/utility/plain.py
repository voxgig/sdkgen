# ProjectName SDK utility: plain

from __future__ import annotations
from collections.abc import Callable, Iterable, Iterator, Mapping, Sized
import dataclasses
from decimal import Decimal
from enum import Enum
from ipaddress import IPv4Address, IPv4Network, IPv6Address, IPv6Network
from itertools import chain, islice
import json
from numbers import Integral, Number, Rational, Real
import os
from typing import Any
from urllib.parse import ParseResult, SplitResult
from uuid import UUID
from zoneinfo import ZoneInfo

from projectname_sdk.core.binary_source import is_bytes, is_source, is_stream, number_text, read_once
from projectname_sdk.core.helpers import get_attr, settled


_JSON = (str, int, float, bool, type(None))

_TEXT = (UUID, IPv4Address, IPv4Network, IPv6Address, IPv6Network, ZoneInfo)


# What a program passes, as the values JSON has: a date as ISO 8601 text, a map
# of any type as a dict, a tuple or a set as a list, an object with a to_json as
# what that gives. The same value where nothing in it changes, and one JSON has
# no form for stays, or is what rest makes of it. An object whose type has a
# __str__ of its own stays too, as a URL or a header sends its text, but not in
# a body, where it is what it holds.
def plain(val: Any, rest: Callable[[Any], Any] | None = None, body: bool = False,
          kept: dict[int, tuple[Any, Any]] | None = None) -> Any:
    try:
        return val if settled(val) else _plain(val, _Walk(rest, body, kept or {}))
    except RecursionError:
        return val


# Stands where a value holds itself, so that no later walk runs on and on.
class CircularReference:
    __slots__ = ()

    def __repr__(self) -> str:
        return "a circular reference"


_LOOP = CircularReference()


# One reading of a value. The forms hold what it has reached, by id and with the
# value, which keeps its id: a loop until a form is known, and from then on
# where that form holds a loop, so what a walk gives never outgrows what it was
# given.
class _Walk:
    def __init__(self, rest: Callable[[Any], Any] | None, body: bool, kept: dict[int, tuple[Any, Any]]) -> None:
        self.rest = rest
        self.body = body
        self.forms: dict[int, tuple[Any, Any]] = {id(_LOOP): (_LOOP, _LOOP), **kept}
        self.loops = 0

    # What stands for a value JSON has no form for.
    def leave(self, val: Any) -> Any:
        return val if self.rest is None else self.rest(val)


def _plain(val: Any, walk: _Walk) -> Any:
    met = walk.forms.get(id(val))
    if met is not None:
        walk.loops += met[1] is _LOOP
        return walk.leave(_LOOP) if met[1] is _LOOP else met[1]
    walk.forms[id(val)] = (val, _LOOP)
    before = walk.loops
    if isinstance(val, dict):
        out = _plain_map(val, walk)
    elif isinstance(val, list):
        out = _plain_list(val, walk)
    else:
        form = _form(val, walk.body)
        out = form if settled(form) else _plain(form, walk) if form is not val else \
            val if isinstance(val, _JSON) else walk.leave(val)
    if before == walk.loops:
        walk.forms[id(val)] = (val, out)
    return out


def _plain_map(val: dict[Any, Any], walk: _Walk) -> Any:
    news: dict[Any, Any] = {}
    renamed = False
    for key, item in val.items():
        if not settled(item):
            form = _plain(item, walk)
            if form is not item:
                news[key] = form
        if type(key) is not str:
            name = _name(key)
            if walk.body and walk.rest is not None and not isinstance(name, str):
                return walk.leave(val)
            renamed = renamed or name is not key
    if not news and not renamed:
        return val
    return {_name(key): news.get(key, item) for key, item in val.items()}


def _plain_list(val: list[Any], walk: _Walk) -> list[Any]:
    out = val
    for at, item in enumerate(val):
        if not settled(item):
            form = _plain(item, walk)
            if form is not item:
                out = list(val) if out is val else out
                out[at] = form
    return out


# One step from a value towards JSON's, or the value itself where there is none.
def _form(val: Any, body: bool) -> Any:
    if isinstance(val, _JSON):
        return val.value if isinstance(val, Enum) else val
    if _is_file(val) or isinstance(val, type):
        return val

    form = get_attr(val, "isoformat")
    if callable(form):
        # The date that pandas has for none is not equal to itself.
        return form() if val == val else None
    # Another type's text, such as a UserString or a translation read when it is shown.
    if isinstance(val, _TEXT) or callable(get_attr(val, "casefold")):
        return str(val)
    if isinstance(val, (SplitResult, ParseResult)):
        return val.geturl()
    if not body and own_text(val):
        return val

    form = get_attr(val, "to_json")
    if callable(form):
        return form()
    if isinstance(val, Enum):
        return val.value
    if isinstance(val, Number):
        return val
    names = _names(val)
    if names is not None:
        return names
    form = get_attr(val, "model_dump")
    if callable(form):
        return form(mode="json")
    # An array of numpy's without a dimension has a length by its type, and none when asked.
    if isinstance(val, Iterator) or isinstance(val, Sized) and isinstance(val, Iterable) and \
            0 != get_attr(val, "ndim"):
        return _items(val)
    return bool(val) if "bool" == str(get_attr(val, "dtype")) else val


# Content for a file slot or a raw body, or a file's path.
def _is_file(val: Any) -> bool:
    return _is_content(val) or isinstance(val, os.PathLike)


def _is_content(val: Any) -> bool:
    return is_bytes(val) or is_source(val) or is_stream(val)


# Whether the program gave the value's type its text. A map, an array of numpy's
# or a model of pydantic's has one that is made to be read by a person.
def own_text(val: Any) -> bool:
    if isinstance(val, Enum) or get_attr(val, "keys") is not None or get_attr(val, "dtype") is not None:
        return False
    owner = _text_owner(val)
    return owner is not object and "model_dump" not in vars(owner)


def _has_text(val: Any) -> bool:
    return isinstance(val, _JSON) or is_bytes(val) or _text_owner(val) is not object


# The type that says how a value reads. Python's own text for any object tells only its type.
def _text_owner(val: Any) -> type:
    return next(kind for kind in type(val).__mro__ if "__str__" in vars(kind))


# A set has no order of its own, so its items go out sorted where they can be.
def _items(val: Iterable[Any]) -> list[Any]:
    if not isinstance(val, (set, frozenset)):
        return list(val)
    items = [plain(item) for item in val]
    try:
        return sorted(items)
    except TypeError:
        return items


# The names and values of a map of any type or of a data class, one level deep;
# None for a value that holds no names.
def _names(val: Any) -> dict[Any, Any] | None:
    if isinstance(val, Mapping) or \
            callable(get_attr(val, "keys")) and callable(get_attr(val, "__getitem__")):
        # items() of a map that repeats a name may give its first value alone.
        for name in ("multi_items", "items"):
            pairs = get_attr(val, name)
            if callable(pairs):
                return _map(pairs())
        return _map((key, val[key]) for key in val.keys())
    if isinstance(val, type):
        return None
    fields = dataclasses.fields(val) if dataclasses.is_dataclass(val) else \
        getattr(type(val), "__attrs_attrs__", None)
    return None if fields is None else \
        {field.name: getattr(val, field.name) for field in fields if hasattr(val, field.name)}


# A name given twice holds the list of its values.
def _map(pairs: Iterable[Any]) -> dict[Any, Any]:
    lists: dict[Any, list[Any]] = {}
    for key, val in pairs:
        lists.setdefault(_name(key), []).append(val)
    return {name: vals[0] if 1 == len(vals) else vals for name, vals in lists.items()}


# A name as JSON writes it. A key of any other type stays, for the writer to refuse.
def _name(key: Any) -> Any:
    if type(key) is str:
        return key
    if isinstance(key, bytes):
        return key.decode("latin-1")
    name = plain(key)
    if name is None or isinstance(name, (int, float)):
        return json.dumps(name)
    return str(name) if isinstance(name, (str, Number)) else key


# A number of another type as the int or the float whose text says the same
# value; anything else as it is.
def json_number(val: Any) -> Any:
    if isinstance(val, Integral):
        return int(val)
    if isinstance(val, Decimal) and val.is_finite() and val.adjusted() < 309:
        num = int(val) if val == val.to_integral_value() else float(val)
        return num if Decimal(repr(num)) == val else val
    if isinstance(val, Real) and not isinstance(val, Rational):
        return float(str(val))
    return val


# A value JSON has no form for, as the server that gets it reads it: a number, or text.
def sent_form(val: Any) -> Any:
    num = json_number(val)
    return num if isinstance(num, (int, float)) else text_form(val)


# Such a value as its text. One that has none stays, for the call to refuse.
def text_form(val: Any) -> Any:
    return wire_text(val) if _has_text(val) else val


# A copy of an entity's match, each value in it as its text. A match that holds
# one with no text is kept as given, for the call to refuse.
def match_form(match: Any) -> Any:
    form = plain(match, text_form)
    text = _json_text(form)
    return json.loads(text) if isinstance(text, str) else form


# A copy of a match that goes out as a call's data: each value in it as it was
# given, a file among them.
def kept_match(match: Any) -> Any:
    try:
        return _copied(match)
    except RecursionError:
        return match


def _copied(val: Any) -> Any:
    if isinstance(val, dict):
        return {name: _copied(item) for name, item in val.items()}
    return [_copied(item) for item in val] if isinstance(val, list) else val


# What a reader gets of such a match: each value as its text, and what a file or
# a whole body is, never its content.
def shown_match(match: Any) -> Any:
    kept = {id(item): (item, described(item)) for item in iterators(match)}
    form = plain(match, lambda val: described(val) if _is_content(val) else wire_text(val), True, kept)
    body = form.get("$body")
    return {**form, "$body": described(body)} if isinstance(body, str) else form


def described(val: Any) -> dict[str, Any]:
    if is_source(val):
        return val.to_json()
    data = val.encode("utf-8", "surrogatepass") if isinstance(val, str) else val
    return {"binary$": "bytes", "size": memoryview(data).nbytes} if is_bytes(data) else {"binary$": "stream"}


# The attributes of a program's own object, which a record sends; None for a value of any other kind.
def attributes(val: Any) -> dict[str, Any] | None:
    if callable(val) or _is_file(val) or isinstance(val, (Number, BaseException)):
        return None
    held = get_attr(val, "__dict__")
    own = {name: item for name, item in (held or {}).items() if not name.startswith("__")}
    return own if own or held == {} else None


# A call's match or data, from a map of any type, a data class or a program's
# own object. None for a value that holds no names. A value in pieces stays an
# iterator, which the field it is given for may take as a file.
def record(val: Any) -> dict[str, Any] | None:
    if val is None:
        return None
    out = val if isinstance(val, dict) else _form(val, True)
    if not isinstance(out, dict):
        out = plain(out)
        return record(out if isinstance(out, dict) else attributes(out))
    kept: dict[int, tuple[Any, Any]] = {}
    for item in [out.get("$body"), *iterators(out)]:
        form = item if id(item) in kept else whole_body(item)
        if form is not item:
            kept[id(item)] = (item, form if isinstance(form, Iterator) else plain(form))
    data: dict[str, Any] = plain(out, kept=kept)
    return data


# The iterators among a call's values, and among the items of a list.
def iterators(data: dict[Any, Any]) -> list[Any]:
    return [item for val in data.values() for item in (val if isinstance(val, list) else [val])
            if isinstance(item, Iterator)]


# A whole body in pieces, which gives bytes or text, stays an iterator, since a
# supplied transport can send each piece as it comes. A collection of text is a
# list, though, and any other iterator is the list of its items.
def whole_body(val: Any) -> Any:
    if isinstance(val, (str, dict, list, type)) or _is_content(val) or not isinstance(val, Iterable):
        return val
    rest = iter(val)
    head = list(islice(rest, 1))
    if isinstance(val, Sized) and not any(map(is_bytes, head)):
        return val
    if all(isinstance(piece, str) or is_bytes(piece) for piece in head):
        return chain(head, rest)
    return list(chain(head, rest)) if rest is val else val


# Names with their values, from any form that holds them: a map of any type, a
# data class or a list of pairs. None for anything else.
def name_map(val: Any) -> dict[str, Any] | None:
    out = plain(dict(val) if isinstance(val, dict) else _form(val, True))
    if isinstance(out, list) and all(isinstance(pair, list) and 2 == len(pair) and
                                     isinstance(_name(pair[0]), str) for pair in out):
        out = _map(out)
    return out if isinstance(out, dict) else None


# The names and values of a call's own headers, each value as the text that
# goes out. A None stays, since it drops the client's header of its name, and so
# does a value with no text, for the call to refuse.
def header_map(val: Any) -> dict[str, Any] | None:
    names = name_map(val)
    return None if names is None else \
        {name: item if item is None or textless(item, []) is not None else header_text(name, item)
         for name, item in names.items()}


def header_text(name: Any, val: Any) -> str:
    if type(val) is str:
        return val
    return ("; " if "cookie" == str(name).lower() else ",").join(map(wire_text, simple_items(val)))


# The simple style of a path or a header: a list's items, or a map's names and values in turn.
def simple_items(val: Any) -> list[Any]:
    val = val if own_text(val) else plain(val)
    if isinstance(val, dict):
        return [part for name in sorted(val, key=str) if val[name] is not None
                for part in (name, val[name])]
    return [item for item in (val if isinstance(val, list) and not own_text(val) else [val])
            if item is not None]


# A value's text in a header or a URL, where a boolean is JSON's word and not
# Python's, and a list or a map its JSON text.
def wire_text(val: Any) -> str:
    if val is None:
        return ""
    if isinstance(val, bool):
        return "true" if val else "false"
    if is_bytes(val):
        return bytes(val).decode("latin-1")
    if isinstance(val, Number) and not (isinstance(val, float) and own_text(val)):
        return number_text(val)
    text = json_body(val) if isinstance(val, (dict, list)) and not own_text(val) else str(val)
    return text if isinstance(text, str) else ""


# Whether a list holds no list or map, but for objects with a text of their own.
def is_flat(val: Any) -> bool:
    return isinstance(val, list) and not own_text(val) and \
        all(own_text(item) or not isinstance(item, (dict, list)) for item in val)


# Where the first value in an argument that has no text is, and what it is: an
# item goes out by its own, what is deeper as JSON, and in brackets by its own too.
def textless(val: Any, path: list[str], whole: bool = True, deep: bool = False) -> tuple[list[str], str] | None:
    val = plain(val) if whole and not own_text(val) else val
    try:
        if not isinstance(val, (dict, list)) or own_text(val):
            return None if _has_text(val) else (path, _kind(val))
        if not whole:
            return _formless(plain(val, json_number, True), path)
        for key, item in _pairs(val):
            found = _bad_name(key, path) or textless(item, path + [str(key)], deep, deep)
            if found is not None:
                return found
    except RecursionError:
        return path, "a value nested too deep"
    return None


# A raw request's arguments as the pipeline reads them: its headers, query and
# params as dicts, and its method and path as text. A query given as text joins
# the path. A ValueError names an argument that is none of these. An iterator
# can be read once, so the headers of the control are read here as well.
def direct_args(given: Any) -> dict[str, Any] | ValueError:
    if isinstance(given, ValueError):
        return given
    args = {} if given is None else dict(given) if isinstance(given, dict) else _names(given)
    if args is None:
        return ValueError("raw request: takes a map of arguments, got " + type(given).__name__)

    args["method"] = wire_text(plain(args.get("method"))) or "GET"
    args["path"] = wire_text(plain(args.get("path")))

    for name in ("headers", "query", "params"):
        held = args.get(name)
        args[name] = name_map(held)
        if held is None or args[name] is not None:
            continue
        text = plain(held) if "query" == name else None
        if not isinstance(text, str):
            return ValueError('raw request: "' + name + '" takes names with their values, got ' +
                              type(held).__name__)
        args["path"] = _with_query(args["path"], text[1:] if text[:1] in ("?", "&") else text)

    ctrl = args.get("ctrl")
    if isinstance(ctrl, dict) and ctrl.get("headers") is not None:
        args["ctrl"] = {**ctrl, "headers": header_map(ctrl["headers"])}
    return args


def _with_query(path: str, text: str) -> str:
    # Not at the top, where this module and make_url would each wait for the other.
    from projectname_sdk.utility.make_url import part_url
    if "" == text:
        return path
    route, query, fragment = part_url(path)
    return route + query + ("?" if "" == query else "" if query[-1] in "?&" else "&") + text + fragment


# A body's JSON text. A ValueError names the first value JSON has no form for.
def json_body(body: Any) -> str | ValueError:
    text = _json_text(body)
    if isinstance(text, str):
        return text
    val = plain(body, json_number, True)
    text = _json_text(val)
    return text if isinstance(text, str) else \
        _refusal(val, []) or ValueError("request body: " + str(text))


def _json_text(val: Any) -> str | Exception:
    try:
        return json.dumps(val, separators=(",", ":"))
    except (TypeError, ValueError, RecursionError) as err:
        return err


# Whether JSON has no form for a whole body, whatever it holds. A file source
# is the SDK's own, which no transport knows.
def unknown_body(body: Any) -> bool:
    form = body if isinstance(body, (dict, list)) else plain(body, json_number, True)
    return not isinstance(form, (dict, list, *_JSON)) and not is_source(form)


# A form's fields: a number of another type as its text, and a map as JSON has
# it. In place of a file, one that can be read once is the encoder's to refuse. A
# ValueError names the first value a field cannot hold.
def form_data(data: Any, files: bool = False) -> dict[str, Any] | ValueError:
    out: dict[str, Any] = {}
    for name, val in data.items() if isinstance(data, dict) else ():
        listed = isinstance(val, list)
        items = [_form_item(item, files) for item in (val if listed else [val])]
        for at, item in enumerate(items):
            refused = None if _sent_as_is(item, files) else _refusal(item, [name, str(at)] if listed else [name])
            if refused is not None:
                return refused
        out[name] = items if listed else items[0]
    return out


def _form_item(val: Any, file: bool) -> Any:
    if _sent_as_is(val, file):
        return val
    return wire_text(val) if isinstance(val, Number) and not isinstance(val, _JSON) and _has_text(val) else \
        plain(val, json_number, True)


def _sent_as_is(val: Any, file: bool) -> bool:
    return is_bytes(val) or is_source(val) or file and read_once(val)


# Names the first value of a body that JSON has no form for, and what it is.
def _refusal(val: Any, path: list[str]) -> ValueError | None:
    try:
        found = _formless(val, path)
    except RecursionError:
        return None
    return None if found is None else ValueError(
        "request body: the value" + (' of "' + ".".join(found[0]) + '"' if found[0] else "") +
        " has no JSON form (" + found[1] + ")")


def _formless(val: Any, path: list[str]) -> tuple[list[str], str] | None:
    if not isinstance(val, (dict, list)):
        return None if isinstance(val, _JSON) else (path, _kind(val))
    for key, item in _pairs(val):
        found = _bad_name(key, path) or _formless(item, path + [str(key)])
        if found is not None:
            return found
    return None


def _pairs(val: dict[Any, Any] | list[Any]) -> Iterable[tuple[Any, Any]]:
    return val.items() if isinstance(val, dict) else enumerate(val)


def _bad_name(key: Any, path: list[str]) -> tuple[list[str], str] | None:
    return None if isinstance(key, _JSON) or isinstance(_name(key), str) else \
        (path, "a name of type " + type(key).__name__)


def _kind(val: Any) -> str:
    return str(val) if val is _LOOP else type(val).__name__
