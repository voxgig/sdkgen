# ProjectName SDK utility: ring

from __future__ import annotations
from typing import Any, Iterator

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


# Stands in a form where a value holds itself, so that no later walk runs on
# and on, and knows the form of the value it stands for.
class CircularReference:
    __slots__ = ("form",)

    def __init__(self) -> None:
        self.form: Any = None

    def __repr__(self) -> str:
        return "a circular reference"


# A copy of one's own of a value or its form, as vs.clone makes it. That refuses
# one that holds itself, whose copy here does so too.
def own_copy(val: Any) -> Any:
    try:
        return vs.clone(val)
    except (TypeError, ValueError, RecursionError):
        if ring_at(val) is None:
            raise
        return _ring_copy(val)


def _ring_copy(val: Any) -> Any:
    made: dict[int, Any] = {}
    unread: list[Any] = []

    def copy_of(one: Any) -> Any:
        held = one.form if isinstance(one, CircularReference) else one
        if not isinstance(held, (dict, list, tuple)):
            return held
        if id(held) not in made:
            made[id(held)] = {} if isinstance(held, dict) else []
            unread.append(held)
        return made[id(held)]

    out = copy_of(val)
    for held in unread:
        if isinstance(held, dict):
            made[id(held)].update({key: copy_of(item) for key, item in held.items()})
        else:
            made[id(held)].extend([copy_of(item) for item in held])
    return out


# The dotted place where a value first meets one that holds it. The walk keeps its
# own steps, as a deep value would end one that calls itself.
def ring_at(val: Any) -> str | None:
    within: dict[int, bool] = {}  # false once the walk has left it
    steps: list[tuple[int, Iterator[tuple[Any, Any]]]] = []
    names: list[Any] = []
    item = val
    while True:
        if isinstance(item, CircularReference) or within.get(id(item)):
            return ".".join(map(str, names))
        if isinstance(item, (dict, list, tuple)) and id(item) not in within:
            within[id(item)] = True
            steps.append((id(item), iter(item.items() if isinstance(item, dict) else enumerate(item))))
            names.append("")
        while steps:
            step = next(steps[-1][1], None)
            if step is not None:
                break
            within[steps.pop()[0]] = False
            names.pop()
        else:
            return None
        names[-1], item = step
