# ProjectName SDK helpers

from __future__ import annotations
from typing import Any


def to_map(v: Any) -> dict[str, Any] | None:
    return v if isinstance(v, dict) else None


def to_int(v: Any) -> int:
    return int(v) if isinstance(v, (int, float)) else -1


def get_ctx_prop(m: Any, key: str) -> Any:
    if m is None:
        return None
    return m.get(key) if isinstance(m, dict) else None
