# ProjectName SDK response

from __future__ import annotations
from typing import Any, Callable
from projectname_sdk.utility.media import has_body
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


class ProjectNameResponse:
    status: int
    status_text: str
    headers: Any
    json_func: Callable[[], Any] | None
    json_only: bool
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

        # An answer that names no body is read by its json alone, and stays an
        # HTTP failure where that raises.
        self.json_only = self.body is None and has_body(resmap)
        if self.json_only and self.json_func is not None and 400 <= self.status:
            self.json_func = _quiet(self.json_func)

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


def _quiet(json_func: Callable[[], Any]) -> Callable[[], Any]:
    def read() -> Any:
        try:
            return json_func()
        except Exception:
            return None

    return read


# The reader of an answer no one reads is closed: its stream, which stands for
# its body, or else its body.
def let_go(stream: Any, body: Any) -> None:
    close = getattr(body if stream is None else stream, "close", None)
    if callable(close):
        try:
            close()
        except Exception:
            pass
