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
        u.clean = src.clean
        u.clean_add = src.clean_add
        u.clean_secret = src.clean_secret
        u.clean_explain = src.clean_explain
        u.done = src.done
        u.make_error = src.make_error
        u.feature_add = src.feature_add
        u.feature_hook = src.feature_hook
        u.feature_init = src.feature_init
        u.fetcher = src.fetcher
        u.make_fetch_def = src.make_fetch_def
        u.make_context = src.make_context
        u.make_options = src.make_options
        u.make_request = src.make_request
        u.make_response = src.make_response
        u.make_result = src.make_result
        u.make_point = src.make_point
        u.make_spec = src.make_spec
        u.make_url = src.make_url
        u.param = src.param
        u.prepare_auth = src.prepare_auth
        u.prepare_body = src.prepare_body
        u.prepare_headers = src.prepare_headers
        u.prepare_method = src.prepare_method
        u.prepare_params = src.prepare_params
        u.prepare_path = src.prepare_path
        u.prepare_query = src.prepare_query
        u.result_basic = src.result_basic
        u.result_body = src.result_body
        u.result_headers = src.result_headers
        u.transform_request = src.transform_request
        u.transform_response = src.transform_response
        u.codec = src.codec
        u.multipart_boundary = src.multipart_boundary
        u.custom = {}
        for k, v in src.custom.items():
            u.custom[k] = v
        return u
