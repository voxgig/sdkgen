# ProjectName SDK error

from __future__ import annotations
from typing import Any


class ProjectNameError(Exception):
    # The context holds the live spec and options, and an error is what gets
    # logged: a slot keeps it reachable for a debugger and out of `vars()`,
    # pickling and every attribute dump.
    __slots__ = ("_ctx",)

    is_sdk_error: bool
    sdk: str
    code: str
    msg: str
    status: int
    result: Any
    spec: Any
    # A failed download's resume token, and a transfer timeout's kind and limit.
    resume: Any
    timeout: Any

    def __init__(self, code: str = "", msg: str = "", ctx: Any = None) -> None:
        super().__init__(msg)
        self.is_sdk_error = True
        self.sdk = "ProjectName"
        self.code = code
        self.msg = msg
        self._ctx = ctx
        self.status = -1
        self.result = None
        self.spec = None

    @property
    def ctx(self) -> Any:
        return getattr(self, "_ctx", None)

    @ctx.setter
    def ctx(self, value: Any) -> None:
        self._ctx = value

    # `err.not_found` rather than a magic number at every call site. A GraphQL
    # server says so in its errors, under any status.
    @property
    def not_found(self) -> bool:
        return 404 == self.status or "request_notfound" == self.code

    # What make_error attached is already cleaned; the context is not part
    # of the record.
    def to_json(self) -> dict[str, Any]:
        return {
            "sdk": self.sdk,
            "code": self.code,
            "message": self.msg,
            "status": self.status,
            "result": self.result,
            "spec": self.spec,
        }

    def __str__(self) -> str:
        return self.msg

    def __repr__(self) -> str:
        return (self.__class__.__name__ + "(code=" + repr(self.code) +
                ", msg=" + repr(self.msg) + ", status=" + repr(self.status) + ")")

    def __getstate__(self) -> dict[str, Any]:
        return dict(self.__dict__)

    def __reduce__(self) -> tuple[Any, ...]:
        return (self.__class__, (self.code, self.msg), self.__getstate__())
