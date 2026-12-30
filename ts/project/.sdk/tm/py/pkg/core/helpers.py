# ProjectName SDK helpers

from __future__ import annotations
import os
from typing import Any


def to_map(v: Any) -> dict[str, Any] | None:
    return v if isinstance(v, dict) else None


# Only dicts and lists are copied: any other object is handed on as it is.
def copy_value(val: Any) -> Any:
    if type(val) is dict:
        return {key: copy_value(item) for key, item in val.items()}
    if type(val) in (list, tuple):
        return type(val)(copy_value(item) for item in val)
    return val


_SCALARS = frozenset((str, int, float, bool, type(None)))
_NAMES = frozenset((str,))


# Whether JSON has a value as it is, a few levels of maps and lists included.
# Most of a body is that, so a walk need not remember one.
def settled(val: Any, levels: int = 4) -> bool:
    kind = type(val)
    if kind is not list and (kind is not dict or not _NAMES.issuperset(map(type, val))):
        return kind in _SCALARS
    items = val if kind is list else val.values()
    if _SCALARS.issuperset(map(type, items)):
        return True
    if 1 == levels:
        return False
    for item in items:
        if type(item) not in _SCALARS and not settled(item, levels - 1):
            return False
    return True


# An attribute of a value, or None. A class with a __getattr__ of its own may
# raise any error for a name it does not know.
def get_attr(val: Any, name: str) -> Any:
    try:
        return getattr(val, name, None)
    except Exception:
        return None


def to_int(v: Any) -> int:
    return int(v) if isinstance(v, (int, float)) else -1


def get_ctx_prop(m: Any, key: str) -> Any:
    if m is None:
        return None
    return m.get(key) if isinstance(m, dict) else None


# Bytes of the system's random source as hex digits, never all zeros. The
# random module repeats in a program that seeds it.
def random_hex(nbytes: int) -> str:
    while True:
        buf = os.urandom(nbytes)
        if any(buf):
            return buf.hex()
