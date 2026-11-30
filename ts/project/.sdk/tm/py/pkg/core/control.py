# ProjectName SDK control

from __future__ import annotations


class ProjectNameControl:
    def __init__(self, opts=None):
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
        # Cancels the request: a threading.Event, or any object with is_set().
        self.signal = opts.get("signal")


def signal_set(signal):
    is_set = getattr(signal, "is_set", None)
    return callable(is_set) and is_set() is True
