# ProjectName SDK parameter definition

from __future__ import annotations
from typing import Any, TypedDict


class _ParamDefFields(TypedDict):
    name: str
    orig: str
    type: str
    kind: str
    reqd: bool


# One entry of a point's `args.params`, as the model declares it.
class ParamDef(_ParamDefFields, total=False):
    example: Any
