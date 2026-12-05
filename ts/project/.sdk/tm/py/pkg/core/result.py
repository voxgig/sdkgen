# ProjectName SDK result

from __future__ import annotations
from typing import Any
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


class ProjectNameResult:
    ok: bool
    status: int
    status_text: str
    headers: dict[str, Any]
    body: Any
    text: Any
    err: Any
    resdata: Any
    resmatch: dict[str, Any] | None

    def __init__(self, resmap: dict[str, Any] | None = None) -> None:
        if resmap is None:
            resmap = {}

        self.ok = False
        if vs.getprop(resmap, "ok") is True:
            self.ok = True

        self.status = -1
        s = vs.getprop(resmap, "status")
        if s is not None:
            if isinstance(s, (int, float)):
                self.status = int(s)

        self.status_text = ""
        st = vs.getprop(resmap, "statusText")
        if isinstance(st, str):
            self.status_text = st

        self.headers = {}
        h = vs.getprop(resmap, "headers")
        if isinstance(h, dict):
            self.headers = h

        self.body = vs.getprop(resmap, "body")
        # The body verbatim, where the transport read it as text.
        self.text = vs.getprop(resmap, "text")

        self.err = None
        e = vs.getprop(resmap, "err")
        if e is not None:
            self.err = e

        self.resdata = vs.getprop(resmap, "resdata")

        self.resmatch = None
        rm = vs.getprop(resmap, "resmatch")
        if isinstance(rm, dict):
            self.resmatch = rm
