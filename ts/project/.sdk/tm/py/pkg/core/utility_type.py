# ProjectName SDK utility type

from __future__ import annotations
from typing import Any, Callable


class ProjectNameUtility:
    _registrar: Callable[[ProjectNameUtility], None] | None = None

    def __init__(self) -> None:
        self.custom: dict[str, Any] = {}

        # All utility functions are set by the register module
        self.clean: Any = None
        self.clean_add: Any = None
        self.clean_add_call: Any = None
        self.clean_secret: Any = None
        self.clean_explain: Any = None
        self.done: Any = None
        self.make_error: Any = None
        self.feature_add: Any = None
        self.feature_hook: Any = None
        self.feature_init: Any = None
        self.fetcher: Any = None
        self.make_fetch_def: Any = None
        self.make_context: Any = None
        self.make_options: Any = None
        self.make_request: Any = None
        self.make_response: Any = None
        self.make_result: Any = None
        self.make_point: Any = None
        self.make_spec: Any = None
        self.make_url: Any = None
        self.param: Any = None
        self.prepare_auth: Any = None
        self.prepare_body: Any = None
        self.prepare_headers: Any = None
        self.prepare_method: Any = None
        self.prepare_params: Any = None
        self.prepare_path: Any = None
        self.graphql_body: Any = None
        self.graphql_errors: Any = None
        self.prepare_query: Any = None
        self.result_basic: Any = None
        self.result_body: Any = None
        self.result_headers: Any = None
        self.transform_request: Any = None
        self.transform_response: Any = None

        # The body codecs this SDK was generated with; see utility/codec.
        self.codec: dict[str, Any] = {}
        self.multipart_boundary: Any = None

        # Let the registrar fill in all functions
        if ProjectNameUtility._registrar is not None:
            ProjectNameUtility._registrar(self)

    @classmethod
    def copy(cls, src: ProjectNameUtility) -> ProjectNameUtility:
        u = cls()
        vars(u).update(vars(src))
        u.custom = dict(src.custom)
        return u
