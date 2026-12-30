# ProjectName SDK utility: option

from __future__ import annotations
from typing import Any, Callable, cast

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.schema import OPTION as OPTION


def allow_set(names: Any) -> set[str]:
    """The names an allow option lists, upper-cased."""
    if not isinstance(names, list):
        return set()
    return {name.strip().upper() for name in names
            if isinstance(name, str) and "" != name.strip()}


def allows(names: set[str] | None, item: Any) -> bool:
    return isinstance(item, str) and names is not None and item.upper() in names


def listed(value: Any) -> str:
    """An allow option as a message quotes it: its names joined by commas."""
    if isinstance(value, list):
        return ",".join("" if name is None else listed(name) for name in value)
    return str(value)


# Each option in slot order, then what make_options derives, in the slots after.
_ENTRIES: list[dict[str, Any]] = sorted(OPTION.values(), key=lambda entry: int(entry["slot"]))
_SIZE = len(_ENTRIES)


def _derive(id: str) -> Callable[[Any], set[str]]:
    return lambda options: allow_set(_given(options, OPTION[id]))


DERIVED: dict[str, dict[str, Any]] = {
    "featureorder": {"slot": _SIZE},
    "testmode": {"slot": _SIZE + 1},
    "set": {"slot": _SIZE + 2},
    "allowmethod": {"slot": _SIZE + 3, "derive": _derive("allow.method")},
    "allowop": {"slot": _SIZE + 4, "derive": _derive("allow.op")},
    # A base the caller gave wins over a point's servers; its variables fill theirs.
    "server": {"slot": _SIZE + 5,
               "derive": lambda options: {
                   "base": True, "variable": _given(options, OPTION["server.variable"])}},
}

# The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
_CREDENTIAL_SLOT = {"apikey": "key", "bearer": "token", "basic": "user", "hmac": "id",
                    "client": "token", "refresh": "token"}

# Each feature's options by the key its source reads.
_FEATURE: dict[str, dict[str, dict[str, Any]]] = {}
for _entry in _ENTRIES:
    if _entry.get("feature") is not None and _entry.get("key") is not None:
        _FEATURE.setdefault(_entry["feature"], {})[_entry["key"]] = _entry

# The active options by the path a caller sets them at.
_AT: dict[str, dict[str, Any]] = {
    entry["path"]: entry for entry in _ENTRIES if entry["active"] is True}


def option(ctx: Any, entry: dict[str, Any] | None) -> Any:
    """An option's value, from the table the client's context carries."""
    if entry is None:
        return None
    table = getattr(ctx, "optable", None)
    return table[entry["slot"]] if table is not None else _untabled(ctx, entry)


# A hand-built context has no table: read as make_options would, else from its client.
def _untabled(ctx: Any, entry: dict[str, Any]) -> Any:
    client = getattr(ctx, "client", None)
    options = getattr(ctx, "options", None)
    table = getattr(getattr(client, "_rootctx", None), "optable", None)
    if options is None and table is not None:
        return table[entry["slot"]]
    held = getattr(client, "options", None) if options is None else None
    if isinstance(held, dict):
        options = held
    derive = entry.get("derive")
    if derive is not None:
        return derive(options)
    if entry.get("active") is False:
        return entry.get("default")
    return _given(options, entry)


# The value at an option's path, else the default make_options fills there.
def _given(options: Any, entry: dict[str, Any] | None) -> Any:
    if entry is None or entry.get("path") is None:
        return None
    if not present(options, entry["path"]) and entry.get("active") is True:
        return vs.clone(entry.get("default"))
    return vs.getpath(options, entry["path"])


def config_option(ctx: Any, entry: dict[str, Any]) -> Any:
    return vs.getpath(vs.getprop(getattr(ctx, "config", None), "options"), entry["path"])


def option_at(ctx: Any, path: str) -> Any:
    """The option a caller sets at a path, as the config's `needs` names it."""
    return option(ctx, _AT.get(path))


# A feature's option by the key its source reads. The feature need not be in
# this SDK: one supplied by `extend` has only its place in the feature map.
def feature_option(ctx: Any, name: str, key: str) -> Any:
    entry = _FEATURE.get(name, {}).get(key)
    if entry is not None:
        return option(ctx, entry)
    return vs.getprop(vs.getprop(option(ctx, OPTION["feature"]), name), key)


def feature_path(name: str, key: str) -> str:
    entry = _FEATURE.get(name, {}).get(key)
    return cast(str, entry["path"]) if entry is not None else \
        OPTION["feature"]["path"] + "." + name + "." + key


def secrets_active(ctx: Any) -> bool:
    """One predicate for the constructor's credential check and the mark a call carries."""
    return (feature_option(ctx, "secrets", "active") is True
            or feature_option(ctx, "station", "active") is True)


def feature_options(ctx: Any, name: str) -> dict[str, Any]:
    """A feature's options by the keys its source reads, a dotted key as a member."""
    given = vs.getprop(option(ctx, OPTION["feature"]), name)
    out: dict[str, Any] = dict(given) if isinstance(given, dict) else {}
    own = _FEATURE.get(name)
    if own is not None:
        prefix = OPTION["feature"]["path"] + "." + name + "."
        # Every path a key replaces goes before any key is placed: a key may be another's path.
        for key, entry in own.items():
            path = entry["path"]
            if path.startswith(prefix) and path != prefix + key:
                out = _without(out, path[len(prefix):].split("."))
        for key, entry in own.items():
            val = option(ctx, entry)
            if val is not None:
                out = _within(out, key.split("."), val)
    return out


# A copy of a map without the value at a path, and without a map that held only it.
def _without(node: Any, keys: list[str]) -> Any:
    if not isinstance(node, dict) or keys[0] not in node:
        return node
    out = dict(node)
    inner = None if 1 == len(keys) else _without(node[keys[0]], keys[1:])
    if inner is None or (isinstance(inner, dict) and 0 == len(inner)):
        del out[keys[0]]
    else:
        out[keys[0]] = inner
    return out


# A copy of a map with a value at a path, making the maps on the way.
def _within(node: Any, keys: list[str], val: Any) -> dict[str, Any]:
    out: dict[str, Any] = dict(node) if isinstance(node, dict) else {}
    out[keys[0]] = val if 1 == len(keys) else _within(out.get(keys[0]), keys[1:], val)
    return out


def make_option_table(opts: dict[str, Any], derived: dict[str, Any]) -> list[Any]:
    """Each option read once at its path, or its default where it is off, then the derived values."""
    table = [vs.getpath(opts, entry["path"]) if entry["active"] is True
             else vs.clone(entry.get("default")) for entry in _ENTRIES]
    table.extend([derived["featureorder"], derived["testmode"], derived["set"],
                  derived["allowmethod"], derived["allowop"], derived.get("server")])
    return table


def refused_option(opts: Any) -> dict[str, str] | None:
    """The refusal for the deepest path a caller set in a former form or path,
    at all where retired, or as a credential no scheme reads, the first by id
    of paths as deep. A path an active option took over is refused as moved."""
    refused: dict[str, str] | None = None

    def deeper(at: str) -> bool:
        return refused is None or _depth(refused["at"]) < _depth(at)

    for entry in _ENTRIES:
        earlier = entry.get("earlier")
        if isinstance(earlier, dict) and deeper(earlier["at"]) and \
                _former(opts, earlier["at"], earlier["from"]):
            refused = {"code": earlier["code"], "at": earlier["at"], "text": earlier["text"]}
        for at in (entry.get("was") or []) if entry["active"] is True else []:
            if deeper(at) and present(opts, at):
                refused = {"code": "option_moved", "at": at,
                           "text": "has moved: set " + _moved_to(at) + " instead"}
        if entry.get("retired") is not None and deeper(entry["path"]) and \
                present(opts, entry["path"]):
            refused = {"code": "option_retired", "at": entry["path"],
                       "text": "is retired: " + str(entry["retired"])}
        unused = entry.get("unused")
        for at in [] if unused is None else [entry["path"]] + (entry.get("was") or []):
            if deeper(at) and present(opts, at) and "" == _moved_to(at):
                refused = {"code": "option_unused", "at": at, "text": "is not used: " + str(unused)}
    return refused


def _depth(path: str) -> int:
    return len(path.split("."))


# A value of the kind an option's former form took. A map where the options
# now sit beneath the same path is the former form only with a key of its own.
def _former(opts: Any, at: str, kind: str) -> bool:
    if not present(opts, at):
        return False
    val = vs.getpath(opts, at)
    if kind_of(val) != kind:
        return False
    if "map" != kind:
        return True
    keys = [entry["path"][len(at) + 1:].split(".")[0] for entry in _ENTRIES
            if entry["active"] is True and entry["path"].startswith(at + ".")]
    return 0 == len(keys) or any(key not in keys for key in val)


# Where an option set at a former path is set now: each option that names it.
def _moved_to(at: str) -> str:
    return " or ".join(sorted(entry["path"] for entry in _ENTRIES
                              if entry["active"] is True and at in (entry.get("was") or [])))


def kind_of(val: Any) -> str:
    """A value's kind as the table's former forms name it."""
    if val is None:
        return "null"
    if isinstance(val, list):
        return "list"
    if isinstance(val, dict):
        return "map"
    if isinstance(val, str):
        return "string"
    if isinstance(val, bool):
        return "boolean"
    if isinstance(val, (int, float)):
        return "number"
    return "other"


def is_map(val: Any) -> bool:
    return isinstance(val, dict)


def auth_set(ctx: Any) -> Any:
    """The client's set of schemes, none where auth is off; `declared_set` either way."""
    if option(ctx, OPTION["auth.active"]) is False:
        return None
    return declared_set(ctx)


def declared_set(ctx: Any) -> Any:
    chosen = option(ctx, DERIVED["set"])
    if chosen is not None:
        return chosen
    sets = vs.getprop(getattr(ctx, "config", None), "sets")
    return sets[0] if isinstance(sets, list) and sets else None


def held_option(ctx: Any, id: str | None) -> Any:
    """A credential's value: what the secrets feature resolved, else the option's."""
    if id is None:
        return None
    secrets = getattr(getattr(ctx, "client", None), "_secrets", None)
    held = secrets.credential(id) if secrets is not None else None
    return held if isinstance(held, str) and "" != held else option(ctx, OPTION.get(id))


def slot_id(scheme: Any, slot: str | None = None) -> str | None:
    """The id of the option a slot of a scheme reads; the credential's slot by default."""
    slots = vs.getprop(scheme, "slot")
    name = slot if slot is not None else _CREDENTIAL_SLOT.get(str(vs.getprop(scheme, "kind")))
    id = vs.getprop(slots, name) if isinstance(slots, dict) and name is not None else None
    return id if isinstance(id, str) else None


# Unused here, kept for a project's own code: the set's first scheme, a slot's option.
def auth_scheme(ctx: Any) -> Any:
    if option(ctx, OPTION["auth.active"]) is False:
        return None
    return declared_scheme(ctx)


def declared_scheme(ctx: Any) -> Any:
    chosen = declared_set(ctx)
    first = (vs.getprop(chosen, "scheme") or [None])[0]
    schemes = vs.getprop(getattr(ctx, "config", None), "schemes")
    found = next((s for s in schemes if vs.getprop(first, "name") == vs.getprop(s, "name")), None) \
        if isinstance(schemes, list) else None
    return first if found is None else found


def slot_option(ctx: Any, scheme: Any, slot: str | None = None) -> Any:
    id = slot_id(scheme, slot)
    return None if id is None else option(ctx, OPTION.get(id))


# Set at a path, even to None.
def present(node: Any, path: str) -> bool:
    for key in path.split("."):
        if not isinstance(node, dict) or key not in node:
            return False
        node = node[key]
    return True
