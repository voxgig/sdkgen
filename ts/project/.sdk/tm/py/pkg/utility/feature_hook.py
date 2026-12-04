# ProjectName SDK utility: feature_hook

from __future__ import annotations
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


def feature_hook_util(ctx: ProjectNameContext, name: str) -> None:
    client = ctx.client
    if client is None:
        return
    features = client.features
    if features is None:
        return

    for f in features:
        method = getattr(f, name, None)
        if callable(method):
            method(ctx)
