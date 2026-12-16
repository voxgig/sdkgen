# ProjectName SDK utility: option

from __future__ import annotations
from typing import Any, Callable, cast

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.schema import OPTION as OPTION


def allow_set(names: Any) -> set[str]:
    """The names a comma-separated allow option lists, upper-cased."""
    if not isinstance(names, str):
        return set()
    return {name.strip().upper() for name in names.split(",") if "" != name.strip()}


def allows(names: set[str] | None, item: Any) -> bool:
    return isinstance(item, str) and names is not None and item.upper() in names


# Each option in slot order, then what make_options derives, in the slots after.
_ENTRIES: list[dict[str, Any]] = sorted(OPTION.values(), key=lambda entry: int(entry["slot"]))
_SIZE = len(_ENTRIES)


def _derive(id: str) -> Callable[[Any], set[str]]:
    return lambda options: allow_set(vs.getpath(options, OPTION[id]["path"]))


DERIVED: dict[str, dict[str, Any]] = {
    "featureorder": {"slot": _SIZE},
    "testmode": {"slot": _SIZE + 1},
    "scheme": {"slot": _SIZE + 2},
    "allowmethod": {"slot": _SIZE + 3, "derive": _derive("allow.method")},
    "allowop": {"slot": _SIZE + 4, "derive": _derive("allow.op")},
}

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


# A context built by hand has no table: its options map is read as
# make_options would read it, else its client's table, else its client's options.
def _untabled(ctx: Any, entry: dict[str, Any]) -> Any:
    client = getattr(ctx, "client", None)
    options = getattr(ctx, "options", None)
    table = getattr(getattr(client, "_rootctx", None), "optable", None)
    if options is None and table is not None:
        return table[entry["slot"]]
    options_map = getattr(client, "options_map", None)
    if options is None and callable(options_map):
        options = options_map()
    derive = entry.get("derive")
    if derive is not None:
        return derive(options)
    if entry.get("active") is False:
        return entry.get("default")
    return None if entry.get("path") is None else vs.getpath(options, entry["path"])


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
    return feature_option(ctx, "secrets", "active") is True


def feature_options(ctx: Any, name: str) -> dict[str, Any]:
    """A feature's options in the shape its own model declares, wherever a project sets them."""
    given = vs.getprop(option(ctx, OPTION["feature"]), name)
    out: dict[str, Any] = dict(given) if isinstance(given, dict) else {}
    own = _FEATURE.get(name)
    if own is not None:
        prefix = OPTION["feature"]["path"] + "." + name + "."
        # Every moved key goes before any is restored, since options may swap paths.
        for key, entry in own.items():
            path = entry["path"]
            if path.startswith(prefix) and path != prefix + key:
                out.pop(path[len(prefix):].split(".")[0], None)
        for key, entry in own.items():
            val = option(ctx, entry)
            if val is not None:
                out[key] = val
    return out


def make_option_table(opts: dict[str, Any], derived: dict[str, Any]) -> list[Any]:
    """Each option read once at its path, or its default where it is off, then the derived values."""
    table = [vs.getpath(opts, entry["path"]) if entry["active"] is True
             else vs.clone(entry.get("default")) for entry in _ENTRIES]
    table.extend([derived["featureorder"], derived["testmode"], derived["scheme"],
                  derived["allowmethod"], derived["allowop"]])
    return table


def refused_option(opts: Any) -> tuple[dict[str, Any], str, bool] | None:
    """Where a caller set a moved or retired option: the first, by id."""
    for entry in _ENTRIES:
        for at in entry["was"]:
            if present(opts, at):
                return entry, at, True
        if entry.get("retired") is not None and present(opts, entry["path"]):
            return entry, entry["path"], False
    return None


# Set at a path, even to None.
def present(node: Any, path: str) -> bool:
    for key in path.split("."):
        if not isinstance(node, dict) or key not in node:
            return False
        node = node[key]
    return True
