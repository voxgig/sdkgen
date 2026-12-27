# ProjectName SDK response

from __future__ import annotations
from typing import Any, Callable
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


class ProjectNameResponse:
    status: int
    status_text: str
    headers: Any
    json_func: Callable[[], Any] | None
    body: Any
    unreadable: bool
    err: Any

    def __init__(self, resmap: dict[str, Any] | None = None) -> None:
        if resmap is None:
            resmap = {}

        self.status = -1
        s = vs.getprop(resmap, "status")
        if s is not None and isinstance(s, (int, float)):
            self.status = int(s)

        self.status_text = ""
        st = vs.getprop(resmap, "statusText")
        if isinstance(st, str):
            self.status_text = st

        self.headers = vs.getprop(resmap, "headers")

        self.json_func = None
        jf = vs.getprop(resmap, "json")
        if callable(jf):
            self.json_func = jf

        self.body = vs.getprop(resmap, "body")

        # A reader of the body, its headers readable before the first byte.
        self.stream = vs.getprop(resmap, "stream")
        if self.stream is None and not isinstance(self.body, type) and \
                callable(getattr(self.body, "read", None)):
            self.stream = self.body

        # Set by a transport that could not read a non-blank body as JSON.
        self.unreadable = vs.getprop(resmap, "unreadable") is True

        self.err = None
        e = vs.getprop(resmap, "err")
        if e is not None:
            self.err = e


# The readers of an answer no one reads are closed; one reader held as both
# its stream and its body is closed once.
def let_go(stream: Any, body: Any) -> None:
    for held in (stream,) if body is stream else (stream, body):
        close = getattr(held, "close", None)
        if callable(close):
            try:
                close()
            except Exception:
                pass
