# ProjectName SDK control

from __future__ import annotations
from typing import Any


# A control's own member, which takes what its call was answered.
HEARD: Any = object()


class ProjectNameControl:
    throw_err: bool | None
    err: Any
    explain: dict[str, Any] | None
    actor: Any
    paging: Any
    transfer: Any
    accept: str | None
    headers: dict[str, Any] | None
    signal: Any
    _heard: dict[str, Any] | None

    def __init__(self, opts: dict[str, Any] | None = None) -> None:
        if opts is None:
            opts = {}
        self.throw_err = opts.get("throw_err")
        self.err = None
        self.explain = opts.get("explain")
        # Per-call feature inputs (audit actor, paging cursor/page).
        self.actor = opts.get("actor")
        self.paging = opts.get("paging")
        # Set by an entity's binary handle: the slot and the direction its
        # bytes move, and the bytes a read leaves.
        self.transfer = opts.get("transfer")
        # Called as a binary transfer moves, at most every 100 ms and once at the end.
        self.progress = opts.get("progress")
        # One of the point's declared response types, sent as Accept.
        self.accept = opts.get("accept")
        # Headers for this call alone, over the client's headers option.
        self.headers = opts.get("headers")
        # Cancels the request: a threading.Event, or any object with is_set().
        self.signal = opts.get("signal")
        self._heard = opts.get(HEARD)


def signal_set(signal: Any) -> bool:
    is_set = getattr(signal, "is_set", None)
    return callable(is_set) and is_set() is True
