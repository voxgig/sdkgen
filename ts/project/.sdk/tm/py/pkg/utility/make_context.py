# ProjectName SDK utility: make_context

from __future__ import annotations
from typing import Any

from projectname_sdk.core.context import ProjectNameContext


def make_context_util(ctxmap: dict[str, Any] | None,
                      basectx: ProjectNameContext | None) -> ProjectNameContext:
    return ProjectNameContext(ctxmap, basectx)
