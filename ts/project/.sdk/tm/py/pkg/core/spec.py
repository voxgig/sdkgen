# ProjectName SDK spec

from __future__ import annotations
from typing import Any


class ProjectNameSpec:
    parts: list[Any]
    headers: dict[str, Any]
    alias: dict[str, Any]
    base: str
    prefix: str
    suffix: str
    params: dict[str, Any]
    query: dict[str, Any]
    step: str
    method: str | None
    body: Any
    url: str
    path: str
    authquery: list[str]
    followed: bool

    def __init__(self, specmap: dict[str, Any] | None = None) -> None:
        if specmap is None:
            specmap = {}

        self.parts = specmap.get("parts", [])
        self.headers = specmap.get("headers", {})
        self.alias = specmap.get("alias", {})
        self.base = specmap.get("base", "")
        self.prefix = specmap.get("prefix", "")
        self.suffix = specmap.get("suffix", "")
        self.params = specmap.get("params", {})
        self.query = specmap.get("query", {})
        self.step = specmap.get("step", "")
        self.method = specmap.get("method", "GET")
        self.body = specmap.get("body")
        self.url = specmap.get("url", "")
        self.path = specmap.get("path", "")
        # The query parameters prepare_auth placed: the credential, which the
        # request sends and the entity's match leaves out.
        self.authquery = specmap.get("authquery", [])
        # Whether the path is a followed link's, not the route's.
        self.followed = specmap.get("followed", False)
