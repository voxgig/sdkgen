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
