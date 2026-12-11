# ProjectName Data — the SDK's options, where its model sets each one.
#
# A project's model may move an option from where the generator puts it, and
# the SDK reads each one only at its path in the SDK's own option table. So
# everything this package sets or reads on a client's options goes through
# that table, never through a literal key.

from __future__ import annotations

from typing import Any

from projectname_sdk.schema import OPTION
from projectname_sdk.utility.option import feature_path

__all__ = ["OPTION", "feature_path", "keyword", "option_at", "with_default", "with_option"]


def option_at(options: Any, path: str) -> Any:
    """The value set at a path, or None."""
    node = options
    for key in path.split("."):
        node = node.get(key) if isinstance(node, dict) else None
    return node


def with_option(options: dict, path: str, value: Any) -> dict:
    """The options with the value at the path. Each map on the way is copied,
    so the caller's own maps never change."""
    out = dict(options)
    node = out
    keys = path.split(".")
    for key in keys[:-1]:
        node[key] = dict(node[key]) if isinstance(node.get(key), dict) else {}
        node = node[key]
    node[keys[-1]] = value
    return out


def with_default(options: dict, path: str, value: Any) -> dict:
    """The options with the value at the path where the caller set nothing
    there, nor anything but a map on the way to it."""
    node: Any = options
    for key in path.split("."):
        if not isinstance(node, dict):
            return options
        if key not in node:
            return with_option(options, path, value)
        node = node[key]
    return options


def keyword(path: str, value: Any) -> str:
    """The keyword argument a caller passes to set a value at a path."""
    keys = path.split(".")
    shown = repr(value)
    for key in reversed(keys[1:]):
        shown = "{" + repr(key) + ": " + shown + "}"
    return keys[0] + "=" + shown
