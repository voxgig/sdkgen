# ProjectName SDK pipeline test
#
# Direct unit tests for the operation-pipeline utilities. The generated
# entity tests exercise the happy path; these drive the error and edge
# branches (missing spec/response/result, 4xx handling, transport
# failures, feature ordering, auth header shaping) that a normal
# success-path op never reaches. All utilities are reached through the
# client's utility object, so this suite is API-agnostic.
#
# Deliberate differences from the ts pipeline suite (genuinely
# inapplicable here):
# - a body-parse exception is not captured on result.err by the py
#   result_body utility (it has no parse guard), so that ts case is
#   omitted.

import base64
from collections import UserString, deque
from collections.abc import Iterator
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta, timezone
from decimal import Decimal
from email.message import Message
from enum import Enum
from fractions import Fraction
import gzip
import http.server
import importlib.util
import io
from ipaddress import ip_address
import json
from pathlib import PurePosixPath
import re
import socket
import threading
from time import monotonic
from types import MappingProxyType, SimpleNamespace
from urllib.parse import quote, urlsplit
from uuid import UUID
import zlib

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.core.binary_source import binary, item_text, source_at
from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.core.operation import ProjectNameOperation
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.clean import clean_add_sensitive
from projectname_sdk.utility.codec import CODEC
from projectname_sdk.utility.fetcher import _request_data, _request_headers
from projectname_sdk.utility.media import request_body
from projectname_sdk.utility.option import DERIVED, OPTION, feature_option, feature_path, option
from projectname_sdk.utility.plain import header_text, plain, record
from projectname_sdk.utility.result_body import read_text
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from test.feature_harness import LetGo, held, make_response
from test.runner import at_home, at_path, credential, path_of, place, walk


def _client():
    return ProjectNameSDK.test(None, None)


def _ctx(client, opname="load", ctrl=None):
    ctxmap = {"opname": opname}
    if ctrl is not None:
        ctxmap["ctrl"] = ctrl
    return client._utility.make_context(ctxmap, client.get_root_ctx())


def _own(ctx, options):
    """A context with options of its own, read as make_options would read
    them: at this SDK's paths, and without the client's table."""
    ctx.options = at_path(options)
    ctx.optable = None
    return ctx


def _full_spec():
    return ProjectNameSpec({
        "base": "http://h",
        "prefix": "",
        "suffix": "",
        "path": "a",
        "method": "GET",
        "params": {},
        "query": {},
        "headers": {},
        "step": "s",
    })


def _resp(status, data=None, headers=None):
    lower = {}
    for key, val in (headers or {}).items():
        lower[str(key).lower()] = val
    return ProjectNameResponse({
        "status": status,
        "statusText": "OK" if status < 400 else "ERR",
        "headers": lower,
        "json": lambda: data,
        "body": "body",
    })


class TestMakePointAndMakeSpec:

    def test_make_point_rejects_a_disallowed_operation(self):
        client = _client()
        ctx = _own(_ctx(client, opname="nope"), {"allow": {"op": ["load"]}})
        _, err = client._utility.make_point(ctx)
        assert err is not None
        assert err.code == "point_op_allow"

    def test_make_point_rejects_an_operation_with_no_endpoints(self):
        client = _client()
        ctx = _ctx(client, opname="load")
        _, err = client._utility.make_point(ctx)
        assert err is not None
        assert err.code == "point_no_points"

    def test_make_point_returns_the_single_point(self):
        client = _client()
        ctx = _ctx(client, opname="load")
        point = {"method": "GET", "parts": ["a"]}
        ctx.op.points = [point]
        out, err = client._utility.make_point(ctx)
        assert err is None
        assert out is point
        assert ctx.point is point

    def test_make_point_short_circuits_a_feature_supplied_point(self):
        client = _client()
        ctx = _ctx(client, opname="load")
        preset = {"method": "GET"}
        ctx.out["point"] = preset
        out, err = client._utility.make_point(ctx)
        assert err is None
        assert out is preset

    def test_make_point_surfaces_a_feature_supplied_error(self):
        # The rbac feature short-circuits by placing an error in
        # ctx.out["point"]; make_point must abort with that error so the
        # pipeline never touches the network.
        client = _client()
        ctx = _ctx(client, opname="load")
        denied = ctx.make_error("rbac_denied", "no permission")
        ctx.out["point"] = denied
        out, err = client._utility.make_point(ctx)
        assert out is None
        assert err is denied

    def test_an_allow_list_entry_may_name_an_action(self):
        # `<entity>.<op>:<action>` names one action; `<entity>.<op>` and
        # `<op>` name every action of the operation.
        client = _client()
        plain = {"method": "GET", "parts": ["episode", "{id}"],
                 "select": {"exist": ["id"]}}
        audio = {"method": "GET", "parts": ["episode", "{id}", "audio"],
                 "select": {"exist": ["id"], "$action": "audio"}}

        def point(allow, reqmatch):
            ctx = _ctx(client, opname="load")
            ctx.op = ProjectNameOperation({"name": "load", "entity": "episode",
                                           "input": "match",
                                           "points": [plain, audio]})
            _own(ctx, {"allow": {"op": [allow]}})
            ctx.reqmatch = reqmatch
            ctx.match = {}
            out, err = client._utility.make_point(ctx)
            return err if err is not None else out

        AUDIO = {"$action": "audio", "id": "e1"}
        RECORD = {"id": "e1"}
        assert point("episode.load:audio", AUDIO) is audio
        assert point("episode.load:audio", RECORD).code == "point_op_allow"
        assert point("Episode.Load:AUDIO", AUDIO) is audio
        refused = point("episode.load:video", AUDIO)
        assert refused.code == "point_op_allow"
        assert 'Operation "load:audio"' in str(refused)
        assert point("episode.load", AUDIO) is audio
        assert point("load", AUDIO) is audio
        assert point("load", RECORD) is plain
        assert point("list", RECORD).code == "point_op_allow"

    def test_a_create_reaches_the_route_its_match_or_a_default_fills(self):
        client = _client()
        byid = {"method": "POST", "parts": ["pet", "{id}"],
                "args": {"params": [{"name": "id", "orig": "petId"}]},
                "select": {"exist": ["id"]}}
        plain = {"method": "POST", "parts": ["pet"], "args": {"params": []}, "select": {}}

        def create(params=None, match=None, reqdata=None):
            ctx = _ctx(client, opname="create")
            ctx.op = ProjectNameOperation({"name": "create", "entity": "pet",
                                           "input": "data", "points": [byid, plain]})
            _own(ctx, {**at_home(ctx.options), "params": params or {}})
            ctx.match = match or {}
            ctx.reqmatch = {}
            ctx.reqdata = reqdata or {}
            ctx.data = {}
            out, err = client._utility.make_point(ctx)
            assert err is None
            return out

        assert create(match={"id": 101}) is byid
        assert create(params={"id": 101}) is byid
        assert create(params={"petId": 101}) is byid
        assert create(reqdata={"id": 101}) is byid
        assert create() is plain

    def test_the_route_the_call_names_most_closely_wins(self):
        client = _client()
        header = [{"name": "lw_client", "orig": "Lw-Client"}]
        users = {"method": "GET", "parts": ["v2", "users"],
                 "args": {"header": header, "params": []},
                 "select": {"exist": ["lw_client"]}}
        seat = {"method": "GET", "parts": ["v2", "seats", "{seat_id}", "users"],
                "args": {"header": header, "params": [{"name": "seat_id", "orig": "id"}]},
                "select": {"exist": ["seat_id"]}}
        ctx = _ctx(client, opname="list")
        ctx.op = ProjectNameOperation({"name": "list", "entity": "user",
                                       "input": "match", "points": [users, seat]})
        ctx.reqmatch = {"seat_id": "p1", "lw_client": "h1"}
        ctx.match = {}
        out, err = client._utility.make_point(ctx)
        assert err is None
        assert out is seat

    def test_make_spec_short_circuits_a_feature_supplied_spec(self):
        client = _client()
        ctx = _ctx(client, opname="load")
        preset = ProjectNameSpec({"method": "GET"})
        ctx.out["spec"] = preset
        out, err = client._utility.make_spec(ctx)
        assert err is None
        assert out is preset

    def test_make_spec_surfaces_a_feature_supplied_error(self):
        client = _client()
        ctx = _ctx(client, opname="load")
        boom = ctx.make_error("boom", "boom")
        ctx.out["spec"] = boom
        out, err = client._utility.make_spec(ctx)
        assert out is None
        assert err is boom


class TestMakeResponse:

    def test_guards_missing_spec_response_result(self):
        client = _client()
        utility = client._utility

        ctx = _ctx(client)
        ctx.spec = None
        ctx.response = _resp(200)
        ctx.result = ProjectNameResult({})
        _, err = utility.make_response(ctx)
        assert err.code == "response_no_spec"

        ctx = _ctx(client)
        ctx.spec = _full_spec()
        ctx.response = None
        ctx.result = ProjectNameResult({})
        _, err = utility.make_response(ctx)
        assert err.code == "response_no_response"

        ctx = _ctx(client)
        ctx.spec = _full_spec()
        ctx.response = _resp(200)
        ctx.result = None
        _, err = utility.make_response(ctx)
        assert err.code == "response_no_result"

    def test_a_4xx_response_sets_result_err_and_copies_headers(self):
        client = _client()
        ctx = _ctx(client)
        ctx.spec = _full_spec()
        ctx.response = _resp(404, None, {"x-a": "1"})
        ctx.result = ProjectNameResult({})
        _, err = client._utility.make_response(ctx)
        assert err is None
        assert ctx.result.err is not None
        assert ctx.result.status == 404
        assert ctx.result.headers["x-a"] == "1"
        assert ctx.result.ok is False

    def test_a_2xx_response_parses_the_body_and_marks_ok(self):
        client = _client()
        ctx = _ctx(client)
        ctx.spec = _full_spec()
        ctx.response = _resp(200, {"v": 1})
        ctx.result = ProjectNameResult({})
        _, err = client._utility.make_response(ctx)
        assert err is None
        assert ctx.result.ok is True
        assert ctx.result.body == {"v": 1}

    def test_records_to_ctrl_explain_when_explain_is_on(self):
        client = _client()
        ctx = _ctx(client, ctrl={"explain": {}})
        ctx.spec = _full_spec()
        ctx.response = _resp(200, {"v": 2})
        ctx.result = ProjectNameResult({})
        client._utility.make_response(ctx)
        assert ctx.ctrl.explain.get("result") is not None

    def test_short_circuits_a_feature_supplied_response(self):
        client = _client()
        ctx = _ctx(client)
        preset = _resp(299)
        ctx.out["response"] = preset
        out, err = client._utility.make_response(ctx)
        assert err is None
        assert out is preset

    # A failed call's answer that offers no json(): no step reads its body.
    def test_an_unread_answer_to_a_failed_call_is_let_go_once(self):
        shapes = {}
        for shape, status, reads in (("its own error", 200, False),
                                     ("a failed status", 503, False),
                                     ("read by its json", 503, True)):
            body = LetGo()
            client = _client()
            ctx = _ctx(client)
            answer = held(status, body)
            if not reads:
                del answer["json"]
            if 200 == status:
                answer["err"] = ctx.make_error("own", "own")
            utility = client.get_utility()
            utility.fetcher = lambda _c, _u, _fd, answer=answer: (answer, None)
            ctx.utility = utility
            ctx.spec = _full_spec()
            utility.make_request(ctx)
            _, err = utility.make_response(ctx)
            assert err is None and ctx.result.err is not None, shape
            shapes[shape] = body.released
        assert {"its own error": 1, "a failed status": 1, "read by its json": 0} == shapes, \
            "the answers were let go %s time(s)" % shapes


class TestMakeResult:

    class _EntityFactory:
        def __init__(self):
            self.made = []
            self.factory = self

        def get_name(self):
            return "x"

        def make(self):
            outer = self

            class _Ent:
                def data_set(self, data):
                    outer.made.append(data)

            return _Ent()

    def test_guards_missing_spec_and_result(self):
        client = _client()
        utility = client._utility

        ctx = _ctx(client)
        ctx.spec = None
        ctx.result = ProjectNameResult({})
        _, err = utility.make_result(ctx)
        assert err.code == "result_no_spec"

        ctx = _ctx(client)
        ctx.spec = _full_spec()
        ctx.result = None
        _, err = utility.make_result(ctx)
        assert err.code == "result_no_result"

    def test_list_op_wraps_resdata_into_entity_instances(self):
        client = _client()
        ctx = _ctx(client, opname="list")
        entity = self._EntityFactory()
        ctx.entity = entity
        ctx.spec = _full_spec()
        ctx.result = ProjectNameResult({"resdata": [{"a": 1}, "b.md"]})
        result, err = client._utility.make_result(ctx)
        assert err is None
        assert len(result.resdata) == 2
        assert entity.made == [{"a": 1}, "b.md"]

    def test_an_empty_list_yields_an_empty_resdata_array(self):
        client = _client()
        ctx = _ctx(client, opname="list")
        ctx.entity = self._EntityFactory()
        ctx.spec = _full_spec()
        ctx.result = ProjectNameResult({"resdata": []})
        result, err = client._utility.make_result(ctx)
        assert err is None
        assert result.resdata == []

    def test_short_circuits_on_a_preset_result(self):
        client = _client()
        ctx = _ctx(client)
        preset = ProjectNameResult({"ok": True})
        ctx.out["result"] = preset
        out, err = client._utility.make_result(ctx)
        assert err is None
        assert out is preset


class TestListedRecords:

    ITEMS = [{"id": "item0"}, {"id": "item1"}, {"id": "item2"}]

    # The first entity the client makes that has an operation, whatever this
    # API names it.
    @staticmethod
    def _entity(client, op="make"):
        for attr in sorted(dir(client)):
            acc = getattr(client, attr, None) if attr[:1].isupper() else None
            if not callable(acc):
                continue
            try:
                ent = acc()
            except Exception:
                continue
            if callable(getattr(ent, op, None)):
                return ent
        pytest.skip("this SDK has no entity with a " + op)

    # A hook that records each name it fires, in front of the client's own.
    @staticmethod
    def _recording(utility, fired):
        hook = utility.feature_hook

        def recording(ctx, name):
            fired.append(name)
            return hook(ctx, name)
        utility.feature_hook = recording

    def test_each_record_is_one_entity_on_the_client_utility_with_each_hook_once(self):
        client = _client()
        ent = self._entity(client)
        utility = client.get_root_ctx().utility
        fired = []
        self._recording(utility, fired)

        ctx = utility.make_context({"opname": "list"}, ent._entctx)
        ctx.spec = _full_spec()
        ctx.result = ProjectNameResult({"resdata": [dict(item) for item in self.ITEMS]})
        result, err = utility.make_result(ctx)
        assert err is None

        counts = [fired.count(name) for name in ("PostConstructEntity", "SetData", "GetData")]
        assert counts == [3, 3, 0]
        for listed in result.resdata:
            assert listed._utility is utility
        assert [listed.data_get() for listed in result.resdata] == self.ITEMS

    def test_an_entity_context_makes_its_maps_when_first_read(self):
        ctx = self._entity(_client())._entctx
        for name in ("out", "data", "reqdata", "match", "reqmatch"):
            assert vars(ctx).get("_" + name, {}) is None, name + " was made before it was read"
            made = getattr(ctx, name)
            assert made == {}
            assert getattr(ctx, name) is made

    def test_an_entity_sees_a_utility_member_the_client_sets_after_the_entity_was_made(self):
        client = _client()
        ent = self._entity(client)
        seen = []
        self._recording(client.get_root_ctx().utility, seen)
        ent.data_set({"id": "item0"})
        assert seen == ["SetData"]


class TestGetUtility:

    def test_the_copy_holds_every_member_the_client_utility_holds(self):
        client = _client()
        utility = client._utility
        markers = {name: "marker:" + name for name in vars(utility) if "custom" != name}
        for name, marker in markers.items():
            setattr(utility, name, marker)
        utility.custom = {"extra": "marker:custom"}

        copied = client.get_utility()
        assert {name: getattr(copied, name, None) for name in markers} == markers
        assert copied.custom == utility.custom
        assert copied.custom is not utility.custom


class TestMakeRequest:

    def _util_with_fetcher(self, client, fetcher):
        utility = client.get_utility()
        utility.fetcher = fetcher
        return utility

    def test_guards_a_missing_spec(self):
        client = _client()
        ctx = _ctx(client)
        ctx.spec = None
        _, err = client._utility.make_request(ctx)
        assert err.code == "request_no_spec"

    def test_a_transport_error_is_carried_on_the_response(self):
        client = _client()
        ctx = _ctx(client)
        boom = ctx.make_error("boom", "boom")
        ctx.utility = self._util_with_fetcher(
            client, lambda _c, _u, _fd: (None, boom))
        ctx.spec = _full_spec()
        response, err = ctx.utility.make_request(ctx)
        assert err is None
        assert response.err is boom

    def test_a_null_transport_result_becomes_a_response_error(self):
        client = _client()
        ctx = _ctx(client)
        ctx.utility = self._util_with_fetcher(
            client, lambda _c, _u, _fd: (None, None))
        ctx.spec = _full_spec()
        response, err = ctx.utility.make_request(ctx)
        assert err is None
        assert response.err is not None
        assert response.err.code == "request_no_response"

    def test_a_normal_transport_response_is_wrapped(self):
        client = _client()
        ctx = _ctx(client)
        fetched = {
            "status": 200,
            "statusText": "OK",
            "headers": {},
            "json": lambda: {"a": 1},
            "body": "body",
        }
        ctx.utility = self._util_with_fetcher(
            client, lambda _c, _u, _fd: (fetched, None))
        ctx.spec = _full_spec()
        response, err = ctx.utility.make_request(ctx)
        assert err is None
        assert response.status == 200

    def test_records_the_fetchdef_to_ctrl_explain(self):
        client = _client()
        ctx = _ctx(client, ctrl={"explain": {}})
        ctx.utility = self._util_with_fetcher(
            client, lambda _c, _u, _fd: ({"status": 200,
                                          "statusText": "OK"}, None))
        ctx.spec = _full_spec()
        ctx.utility.make_request(ctx)
        assert ctx.ctrl.explain.get("fetchdef") is not None

    def test_the_cleaned_explain_record_keeps_the_body_size_never_a_sensitive_field(self):
        field = "CANARY-PW-j4k8m2n6p0"
        sent = {}

        def fetcher(_ctx, _url, fetchdef):
            sent["body"] = fetchdef.get("body")
            return ({"status": 200, "statusText": "OK"}, None)

        client = _client()
        ctx = _ctx(client, ctrl={"explain": {}})
        ctx.utility = self._util_with_fetcher(client, fetcher)
        ctx.spec = _full_spec()
        ctx.spec.method = "POST"
        ctx.spec.body = {"password": field, "title": "t"}
        ctx.utility.make_request(ctx)
        ctx.ctrl.explain["spec"] = ctx.spec
        ctx.result.ok = True
        ctx.utility.done(ctx)
        assert isinstance(sent["body"], str) and field in sent["body"]
        assert field not in repr(ctx.ctrl.explain)
        fetchdef = ctx.ctrl.explain["fetchdef"]
        assert "body" not in fetchdef
        assert fetchdef["bodySize"] == len(sent["body"])
        assert fetchdef["method"] == "POST"

    def test_a_fetchdef_error_surfaces_as_a_response_error(self):
        client = _client()
        ctx = _ctx(client)
        utility = client.get_utility()
        boom = ctx.make_error("fetchdef_boom", "boom")
        utility.make_fetch_def = lambda _ctx: (None, boom)
        ctx.utility = utility
        ctx.spec = _full_spec()
        response, err = utility.make_request(ctx)
        assert err is None
        assert response.err is boom

    def test_short_circuits_a_feature_supplied_request(self):
        client = _client()
        ctx = _ctx(client)
        preset = ProjectNameResponse({"status": 201, "statusText": "OK"})
        ctx.out["request"] = preset
        out, err = client._utility.make_request(ctx)
        assert err is None
        assert out is preset

    def test_an_answer_beside_an_error_held_as_stream_and_body_is_let_go_once(self):
        body = LetGo()
        client = _client()
        ctx = _ctx(client)
        boom = ctx.make_error("boom", "boom")
        ctx.utility = self._util_with_fetcher(
            client, lambda _c, _u, _fd: (dict(held(200, body), stream=body), boom))
        ctx.spec = _full_spec()
        response, err = ctx.utility.make_request(ctx)
        assert err is None and response.err is boom
        assert 1 == body.released, "the answer was let go %d time(s)" % body.released

    def test_an_answer_whose_stream_reads_its_body_closes_each_reader_once(self):
        class Reading(LetGo):
            def __init__(self, body):
                super().__init__()
                self.body = body

            def read(self, size=-1):
                return self.body.read(size)

            def close(self):
                super().close()
                self.body.close()

        body = LetGo()
        stream = Reading(body)
        client = _client()
        ctx = _ctx(client)
        boom = ctx.make_error("boom", "boom")
        ctx.utility = self._util_with_fetcher(
            client, lambda _c, _u, _fd: (dict(held(200, body), stream=stream), boom))
        ctx.spec = _full_spec()
        response, err = ctx.utility.make_request(ctx)
        assert err is None and response.err is boom
        got = {"stream": stream.released, "body": body.released}
        assert {"stream": 1, "body": 1} == got, "the readers were closed %s time(s)" % got

    def test_an_answer_that_comes_as_the_signal_is_set_is_let_go_once(self):
        body = LetGo()
        signal = threading.Event()

        def fetcher(_c, _u, _fd):
            signal.set()
            return held(200, body), None

        client = _client()
        ctx = _ctx(client, ctrl={"signal": signal})
        ctx.utility = self._util_with_fetcher(client, fetcher)
        ctx.spec = _full_spec()
        response, err = ctx.utility.make_request(ctx)
        assert err is None and "request_aborted" == getattr(response.err, "code", None)
        assert 1 == body.released, "the answer was let go %d time(s)" % body.released


class TestDirect:

    @staticmethod
    def _direct(fetch):
        # A cache would read the answer itself, and retry ask for another.
        client = ProjectNameSDK(at_path({"auth": {"active": False},
                                         "base": "http://direct.test/api",
                                         "feature": {"cache": {"active": False},
                                                     "retry": {"active": False}},
                                         "system": {"fetch": fetch}}))
        return client.direct({"path": "/thing"})

    def test_an_answer_returned_beside_an_error_is_let_go_once(self):
        body = LetGo()
        res = self._direct(lambda _u, _fd: (held(200, body), "read: connection reset by peer"))
        assert res["ok"] is False and res.get("err") is not None, res
        assert 1 == body.released, \
            "the answer returned beside the error was let go %d time(s)" % body.released

    def test_an_answer_whose_body_direct_does_not_read_is_let_go_once(self):
        shapes = {}
        for shape, status, reads in (("no content", 204, True), ("no reader", 200, False),
                                     ("a null body", 200, True), ("read", 200, True)):
            body = LetGo()
            answer = held(status, body)
            if not reads:
                del answer["json"]
            if "a null body" == shape:
                answer.update(stream=body, body=None)
            res = self._direct(lambda _u, _fd, answer=answer: (answer, None))
            assert res["ok"] is True, (shape, res)
            shapes[shape] = body.released
        assert {"no content": 1, "no reader": 1, "a null body": 1, "read": 0} == shapes, \
            "the answers were let go %s time(s)" % shapes


DAY = datetime(2026, 1, 2, 3, 4, 5, tzinfo=timezone(timedelta(hours=9)))
DAY_TEXT = "2026-01-02T03:04:05+09:00"


class _Level(Enum):
    LOW = "low"
    TWO = 2


@dataclass
class _Home:
    street: str
    since: list


class _Own:
    """An object of the program's own, with a text of its own."""

    def __init__(self):
        self.at = DAY
        self.cost = Decimal("1.50")

    def __str__(self):
        return "own"


class _Model:
    """As a model of pydantic, whose text is for a person to read."""

    def __str__(self):
        return "at=DAY"

    def model_dump(self, mode):
        return {"at": DAY, "mode": mode}


class _Fields:
    """As a class of attrs, with a field that holds nothing yet."""

    __attrs_attrs__ = (SimpleNamespace(name="at"), SimpleNamespace(name="unset"))

    def __init__(self):
        self.at = DAY


class _Array:
    """As an array of numpy, or a boolean of it, which has no dimension."""

    def __init__(self, items, ndim=1, dtype="object"):
        self.items, self.ndim, self.dtype = items, ndim, dtype

    def __str__(self):
        return "[ ... ]"

    def __len__(self):
        return len(self.items)

    def __iter__(self):
        return iter(self.items)


class _Never:
    """As the date that pandas has for none."""

    def __eq__(self, other):
        return False

    def isoformat(self):
        return "NaT"


class _Written:
    def to_json(self):
        return {"written": DAY}


class _Digits(list):
    """A list with a text of its own."""

    def __str__(self):
        return "".join(map(str, self))


class _Strict:
    """Raises an error of its own for a name it does not know."""

    def __getattr__(self, name):
        raise KeyError(name)

    def __str__(self):
        return "strict"


# Whether this SDK's model settles one of the options that hold names.
_SETTLED = any((OPTION.get(id) or {}).get("active") is not True for id in ("headers", "params"))


# The values of a call's own types, and what goes out for them.
class TestWhatACallPasses:

    def test_a_value_is_read_as_the_one_json_has_for_it(self):
        for given, want in (
            (DAY, DAY_TEXT), (datetime(2026, 1, 2), "2026-01-02T00:00:00"),
            (datetime(2026, 1, 2, 3, 4, 5, 250000), "2026-01-02T03:04:05.250000"),
            (date(2026, 1, 2), "2026-01-02"), (time(3, 4), "03:04:00"),
            (UUID(int=1), "00000000-0000-0000-0000-000000000001"), (_Level.LOW, "low"), (_Level.TWO, 2),
            (ip_address("10.0.0.1"), "10.0.0.1"), (urlsplit("http://h/x?q=1"), "http://h/x?q=1"),
            (("a", 1), ["a", 1]), ({3, 1, 2}, [1, 2, 3]), (range(2), [0, 1]), (deque([1]), [1]),
            ({"a": 1}.keys(), ["a"]), ((name for name in "ab"), ["a", "b"]),
            (MappingProxyType({"a": (DAY,)}), {"a": [DAY_TEXT]}),
            ({2: "x", None: "y", True: "z", _Level.LOW: 0}, {"2": "x", "null": "y", "true": "z", "low": 0}),
            (_Home("s", [date(2026, 1, 2)]), {"street": "s", "since": ["2026-01-02"]}),
        ):
            assert repr(plain({"deep": [given, None]})) == repr({"deep": [want, None]})

    def test_a_value_of_a_library_is_read_by_the_methods_its_type_has(self):
        for given, want, text in (
            (_Model(), {"at": DAY_TEXT, "mode": "json"}, "at," + DAY_TEXT + ",mode,json"),
            (_Fields(), {"at": DAY_TEXT}, "at," + DAY_TEXT), (_Array([1, DAY]), [1, DAY_TEXT], "1," + DAY_TEXT),
            (_Array([0], 0, "bool"), True, "true"), (_Never(), None, ""), (UserString("a"), "a", "a"),
            (_Written(), {"written": DAY_TEXT}, "written," + DAY_TEXT),
        ):
            assert json.dumps(plain({"deep": [given]})) == json.dumps({"deep": [want]})
            assert header_text("x", given) == text

    def test_a_value_that_needs_no_change_bytes_and_a_stream_stay_the_same_object(self):
        stream, path = io.BytesIO(b"a"), PurePosixPath("/a")
        given = {"a": 1, "b": [{"c": None}], "bytes": b"ab", "stream": stream, "path": path}
        assert plain(given) is given
        changed = plain({"stream": stream, "path": path, "at": DAY})
        assert changed["stream"] is stream and changed["path"] is path
        assert changed["at"] == DAY_TEXT

    def test_an_operation_reads_its_match_and_its_data_so(self):
        client = _client()

        def read(reqdata, reqmatch):
            ctx = client._utility.make_context({"opname": "update", "reqdata": reqdata, "reqmatch": reqmatch},
                                               client.get_root_ctx())
            return ctx.reqdata, ctx.reqmatch

        assert read({"due": DAY}, {"id": (1, 2)}) == ({"due": DAY_TEXT}, {"id": [1, 2]})
        assert read(_Home("s", []), MappingProxyType({"id": _Level.LOW})) == \
            ({"street": "s", "since": []}, {"id": "low"})
        assert list(read({"$body": iter([b"a", b"b"])}, {})[0]["$body"]) == [b"a", b"b"]

    @staticmethod
    def _body(body):
        """The body a request goes out with, or the code and the text of its error."""
        client = _client()
        ctx = _ctx(client)
        ctx.spec = _full_spec()
        ctx.spec.method = "POST"
        ctx.spec.body = body
        fetchdef, err = client._utility.make_fetch_def(ctx)
        return fetchdef.get("body") if err is None else (err.code, str(err))

    def test_a_body_of_them_is_written_as_json_and_a_text_goes_as_it_is(self):
        for body, want in (
            ({"at": DAY, "cost": Decimal("1.50"), "many": Decimal("7")},
             '{"at":"' + DAY_TEXT + '","cost":1.5,"many":7}'),
            ({"rate": float("nan")}, '{"rate":NaN}'), ((1, 2), "[1,2]"), ({5}, "[5]"),
            (_Home("s", None), '{"street":"s","since":null}'), (5, "5"), (2.5, "2.5"), (True, "true"),
            (0, "0"), (False, "false"), ("a=1", "a=1"), (b"ab", b"ab"), (iter([1, 2]), "[1,2]"), (None, None),
        ):
            assert self._body(body) == want, repr(body)

    def test_a_body_in_pieces_goes_on_unread_and_the_sdks_own_transport_sends_it_whole(self):
        read = []

        def pieces(given):
            for piece in given:
                read.append(piece)
                yield piece

        class Chunks:
            def __iter__(self):
                return pieces([b"a", b"b"])

        for body, want in ((pieces([b"a", b"b"]), [b"a", b"b"]), (pieces(["a", "b"]), ["a", "b"]),
                           (Chunks(), [b"a", b"b"]), ((b"a", b"b"), [b"a", b"b"])):
            read.clear()
            sent = self._body(body)
            assert isinstance(sent, Iterator) and read == ([] if isinstance(body, tuple) else want[:1])
            assert list(sent) == want
        assert _request_data(self._body(pieces(["a", "b"]))) == b"ab"
        assert list(self._record({"$body": pieces([b"a", b"b"])}, "raw")) == [b"a", b"b"]

    def test_a_body_with_a_value_json_has_no_form_for_is_refused_and_the_error_names_the_place(self):
        class Endless:
            def keys(self):
                return ["more"]

            def __getitem__(self, name):
                return Endless()

        loop = {"n": 1}
        loop["self"] = loop
        file = _client().binary.bytes(b"hi")
        for body, said in (
            ({"items": [{"v": object()}]}, 'the value of "items.0.v" has no JSON form (object)'),
            ({"file": b"ab"}, 'the value of "file" has no JSON form (bytes)'),
            ({"cost": Decimal("0.12345678901234567890")}, 'the value of "cost" has no JSON form (Decimal)'),
            ({"v": {None: 0, DAY: 1, (1, 2): 2}}, 'the value of "v" has no JSON form (a name of type tuple)'),
            ({"v": _Strict()}, 'the value of "v" has no JSON form (_Strict)'),
            (loop, 'the value of "self" has no JSON form (a circular reference)'),
            ({"v": Endless()}, 'the value of "v" has no JSON form (Endless)'),
            ({"list": [file]}, 'the value of "list.0" has no JSON form (BinarySource)'),
            ({"file": io.BytesIO(b"hi")}, 'the value of "file" has no JSON form (BytesIO)'),
            (file, "the value has no JSON form (BinarySource)"),
            ({"v": json}, 'the value of "v" has no JSON form (module)'),
            ({"v": ProjectNameError}, 'the value of "v" has no JSON form (type)'),
        ):
            code, text = self._body(body)
            assert "request_body_encode" == code and "request body: " + said in text, text

    # Read once for each way to them, these would take days.
    @staticmethod
    def _linked():
        """The first of forty maps that each hold them all."""
        maps = [{"id": at} for at in range(40)]
        for one in maps:
            one["near"] = list(maps)
        return maps[0]

    def test_values_that_hold_each_other_are_each_read_once(self):
        linked, began = self._linked(), monotonic()
        _, text = self._body(linked)
        assert 'the value of "near.0" has no JSON form (a circular reference)' in text
        assert source_at(linked) is None
        assert monotonic() - began < 5
        around = [1]
        around.append(around)
        assert "1,a circular reference" == header_text("x", around)

    @pytest.mark.parametrize("hooked", [False, True])
    @pytest.mark.parametrize("op", ["load", "create", "update", "patch", "remove"])
    def test_an_operation_reads_values_that_hold_each_other_at_once(self, monkeypatch, op, hooked):
        sdk, began = _Driven(monkeypatch, _PATHS), monotonic()
        if hooked:
            sdk.hooks["PreRequest"] = lambda ctx: setattr(ctx.spec, "body", self._linked())
        code, has = ("request_param_encode", "text") if not hooked and op in ("load", "remove") else \
            ("request_body_encode", "JSON form")
        with pytest.raises(ProjectNameError) as raised:
            sdk.run(op, {} if hooked else self._linked())
        assert code == raised.value.code
        assert f'the value of "near.0" has no {has} (a circular reference)' in str(raised.value)
        assert [] == sdk.sent and monotonic() - began < 5

    @pytest.mark.parametrize("op, stage, place, sent", [
        ("create", "PreSpec", ["reqdata"], '{"v":"2026-01-02T03:04:00+00:00","w":[1,2]}'),
        ("load", "PreSpec", ["reqmatch"], "?v=2026-01-02T03%3A04%3A00%2B00%3A00&w=1&w=2"),
        ("load", "PreRequest", ["spec", "query"], "?v=2026-01-02T03%3A04%3A00%2B00%3A00&w=1&w=2"),
        ("load", "PreRequest", ["spec", "params"], "/2026-01-02T03%3A04%3A00%2B00%3A00/1,2"),
        ("load", "PreSpec", ["ctrl", "headers"], " 2026-01-02T03:04:00+00:00 1,2"),
        # The SDK's own transport writes the text of these.
        ("load", "PreRequest", ["spec", "headers"], "")])
    def test_what_a_hook_sets_is_read_as_what_a_call_passes(self, monkeypatch, op, stage, place, sent):
        sdk, held = _Driven(monkeypatch, _PATHS), []

        def hook(ctx):
            setattr(getattr(ctx, place[0]) if 1 < len(place) else ctx, place[-1], held[-1])
            if "params" == place[-1]:
                ctx.spec.path += "/{v}/{w}"
        sdk.hooks[stage] = hook
        held.append({"v": datetime(2026, 1, 2, 3, 4, tzinfo=timezone.utc), "w": (1, 2)})
        sdk.run(op, {})
        url, fetchdef = sdk.asked
        assert sent in f"{url} {fetchdef.get('body')} {fetchdef['headers'].get('v')} {fetchdef['headers'].get('w')}"

        held.append({"v": self._linked(), "w": 1})
        began, has = monotonic(), "JSON form" if "create" == op else "text"
        with pytest.raises(ProjectNameError, match='"v.near.0" has no ' + has + " [(]a circular reference[)]"):
            sdk.run(op, {}, {"explain": {"on": True}})
        assert monotonic() - began < 5

    def test_a_whole_body_json_has_no_form_for_goes_on_and_the_sdks_own_transports_refuse_it(self):
        options = {"base": "http://127.0.0.1:1", "auth": {"active": False}}
        for body in (object(), print, Fraction(1, 2)):
            assert self._record({"$body": body}, "raw") is body
            args = {"path": "x", "method": "PUT", "body": body}
            given = []

            def fetch(url, fetchdef):
                given.append(fetchdef["body"])
                return make_response(200, {}), None

            client = ProjectNameSDK(at_path({**options, "system": {"fetch": fetch}}))
            assert client.prepare(args)["body"] is body
            client.direct(args)
            assert len(given) == 1 and given[0] is body
            for own in _transports():
                err = ProjectNameSDK(at_path({**options, **own})).direct(args)["err"]
                assert "request_body_encode" == err.code
                assert "the value has no JSON form (" + type(body).__name__ + ")" in str(err)
        refused = request_body({"body": {"kind": "json"}}, object())
        assert "request body: the value has no JSON form (object)" == str(refused)

    @staticmethod
    def _record(data, kind="json", **field):
        """What an operation sends for a record: the body, or the error's code and text."""
        client = _client()
        utility = client._utility
        ctx = _ctx(client, opname="create")
        ctx.op = ProjectNameOperation({"name": "create", "entity": "x", "input": "data"})
        ctx.point = {"method": "POST", "parts": ["x"], "transform": {"req": "`reqdata`", "res": "`body`"},
                     "body": {"kind": kind, "field": [], "fields": [{"name": "file", "binary": True, **field},
                                                                    {"name": "q", **field}]}}
        ctx.reqdata = record(data)
        ctx.spec = _full_spec()
        ctx.spec.method = "POST"
        try:
            ctx.spec.body = utility.prepare_body(ctx)
        except ProjectNameError as err:
            return err.code, str(err)
        fetchdef, err = utility.make_fetch_def(ctx)
        return fetchdef["body"] if err is None else (err.code, str(err))

    def test_a_record_sends_an_object_as_its_attributes_and_refuses_what_json_has_no_form_for(self):
        assert self._record({"own": _Own(), "many": Decimal("7")}) == \
            '{"own":{"at":"' + DAY_TEXT + '","cost":1.5},"many":7}'
        code, text = self._record({"items": [{"v": b"ab"}]})
        assert "request_body_encode" == code and '"items.0.v" has no JSON form (bytes)' in text, text

    @pytest.mark.skipif("form" not in CODEC, reason="this SDK sends no form")
    def test_a_form_field_keeps_a_numbers_text_and_refuses_what_has_none(self):
        assert self._record({"cost": Decimal("1.50"), "at": DAY}, "form") == \
            "at=2026-01-02T03%3A04%3A05%2B09%3A00&cost=1.50"
        assert self._record({"l": [{"a": Decimal("2")}, [3]], "m": {"at": DAY}}, "form") == \
            "l=" + "&l=".join(map(quote, ('{"a":2}', "[3]"))) + "&m=" + quote('{"at":"' + DAY_TEXT + '"}')
        loop = {"n": 1}
        loop["self"] = loop
        assert self._record({"file": [{"a": 1}, "b", b"c"]}, "form") == "file=" + quote('{"a":1}') + "&file=b&file=c"
        for val, at, kind in (([1, object()], ".1", "object"), (loop, ".self", "a circular reference"),
                              ([[loop]], ".0.0.self", "a circular reference"), (print, "", "builtin_function_or_method")):
            for name in ("v", "file"):
                code, text = self._record({name: val}, "form")
                assert "request_body_encode" == code and f'"{name}{at}" has no JSON form ({kind})' in text, text

    @pytest.mark.skipif("multipart" not in CODEC, reason="this SDK sends no multipart")
    def test_a_file_in_a_multipart_is_taken_or_refused_as_a_whole_body_is(self):
        def parts(val):
            sent = self._record({"file": val}, "multipart")
            return sent if isinstance(sent, tuple) else \
                [part.split(b"\r\n\r\n", 1)[1] for part in sent.split(b"\r\n--")[:-1]]

        for val, want in (("hi", [b"hi"]), (b"hi", [b"hi"]), (binary.bytes("hi"), [b"hi"]), (7, [b"7"]), (True, [b"true"]),
                          ({"a": [1]}, [b'{"a":[1]}']), (["a", b"b", None, 2], [b"a", b"b", b"2"])):
            assert want == parts(val), val
        for val in (io.BytesIO(b"hi"), (part for part in (b"h", b"i")), iter(["h"]), iter([]), ["a", iter(["h"])]):
            code, text = parts(val)
            assert "binary_feature_inactive" == code and text.endswith(
                '"file" holds a stream, which needs the binary feature: pass bytes or a source.'), text
        for val, at, kind in ((PurePosixPath("a.txt"), "", "PurePosixPath"), (_Own(), "", "_Own"), (object(), "", "object"),
                              (print, "", "builtin_function_or_method"), (["a", PurePosixPath("b")], ".1", "PurePosixPath"),
                              ({"of": io.BytesIO(b"hi")}, ".of", "BytesIO")):
            code, text = parts(val)
            assert "request_body_encode" == code and f'"file{at}" has no JSON form ({kind})' in text, text
        code, text = self._record({"v": io.BytesIO(b"hi")}, "multipart")
        assert "request_body_encode" == code and '"v" has no JSON form (BytesIO)' in text, text

    @pytest.mark.skipif("form" not in CODEC, reason="this SDK sends no form")
    def test_a_value_in_pieces_is_a_list_in_any_other_field(self):
        assert "v=a&v=b" == self._record({"v": iter(["a", "b"])}, "form")
        code, _ = self._record({"file": iter(["a", "b"])}, "form")
        assert "binary_source_refused" == code

    def test_test_mode_keeps_a_record_as_a_server_reads_it(self):
        client = _client()
        ctx = _ctx(client, opname="create")
        ctx.entity = TestListedRecords._entity(client)
        ctx.op = ProjectNameOperation({"name": "create", "entity": "x", "input": "data"})
        ctx.reqdata = {"id": "e1", "cost": Decimal("1.50"), "own": _Own(), "tags": [_Level.LOW]}
        res, err = ctx.utility.fetcher(ctx, "", {})
        assert err is None
        assert res["json"]() == {
            "id": "e1", "cost": 1.5, "own": {"at": DAY_TEXT, "cost": 1.5}, "tags": ["low"]}

    def test_test_mode_knows_a_record_by_the_text_its_id_has(self):
        name = TestListedRecords._entity(_client()).get_name()
        client = ProjectNameSDK.test({"entity": {name: {}}}, None)

        def ran(opname, arg):
            ctx = _ctx(client, opname=opname)
            ctx.entity = TestListedRecords._entity(client)
            ctx.op = ProjectNameOperation({"name": opname, "entity": name, "input": "data"})
            ctx.point = {"args": {"params": [{"name": "id", "reqd": True}]}}
            ctx.reqdata = ctx.reqmatch = arg
            res, err = ctx.utility.fetcher(ctx, "", {})
            assert err is None
            # The mock answers the key under the API's own name for it as well.
            record = res["json"]() or {}
            return res["status"], {field: val for field, val in record.items() if "id" == field or val != record.get("id")}

        assert (200, {"id": "own"}) == ran("create", {"id": _Own()})
        assert (200, {"id": "own", "n": 2}) == ran("update", {"id": _Own(), "n": 2})
        assert (200, {"id": "own", "n": 2}) == ran("load", {"id": "own"})
        assert 200 == ran("remove", {"id": _Own()})[0]
        assert 404 == ran("load", {"id": "own"})[0]

    def test_a_graphql_argument_is_its_text_and_an_input_object_is_not(self):
        ctx = _ctx(_client(), opname="update")
        ctx.op = ProjectNameOperation({"name": "update", "entity": "x", "input": "data"})
        ctx.point = {"args": {"params": [{"name": "id"}, {"name": "cost"}, {"name": "line"}]}, "graphql": {
            "doc": "doc", "vars": [
                {"name": "noteId", "from": "id"}, {"name": "cost", "from": "cost"},
                {"name": "line", "from": "line", "json": True}, {"name": "input", "from": ""}]}}
        own = _Own()
        ctx.reqdata = {"id": own, "cost": Decimal("1.50"), "line": own, "n": own}
        assert ctx.utility.graphql_body(ctx) == {
            "query": "doc", "variables": {"noteId": "own", "cost": 1.5, "line": own, "input": {"n": own}}}

    def test_a_graphql_variable_is_the_calls_else_the_entitys_and_else_left_out(self):
        ctx = _ctx(_client(), opname="update")
        ctx.op = ProjectNameOperation({"name": "update", "entity": "x", "input": "data"})
        ctx.point = {"args": {"params": [{"name": "id"}, {"name": "after"}]}, "graphql": {"doc": "doc", "vars": [
            {"name": "id", "from": "id"}, {"name": "after", "from": "after"}, {"name": "input", "from": ""}]}}
        ctx.reqdata, ctx.data = {"title": "T"}, {"id": "i1", "title": "S"}
        assert ctx.utility.graphql_body(ctx) == {"query": "doc", "variables": {"id": "i1", "input": {"title": "T"}}}

    def test_an_entity_keeps_its_data_and_its_match_so(self):
        ent = TestListedRecords._entity(_client())
        ent.data_set({"at": DAY, "cost": Decimal("1.50")})
        ent.match_set(MappingProxyType({"at": DAY, "cost": Decimal("1.50")}))
        assert ent.data_get() == {"at": DAY_TEXT, "cost": 1.5}
        assert ent.match_get() == {"at": DAY_TEXT, "cost": "1.50"}

    def test_an_entity_in_a_record_goes_out_as_its_data(self):
        ent = TestListedRecords._entity(_client())
        ent.data_set({"id": "e1", "at": DAY})
        assert self._body({"held": ent, "list": [ent]}) == \
            '{"held":%s,"list":[%s]}' % (('{"id":"e1","at":"' + DAY_TEXT + '"}',) * 2)

    @staticmethod
    def _asked(args, opts=None):
        """What a direct call sends: its method, URL and x-a header, or its error's code."""
        out = []

        def fetch(url, fetchdef):
            headers = {name.lower(): val for name, val in fetchdef["headers"].items()}
            out.append((fetchdef["method"], url, headers.get("x-a")))
            return make_response(200, {}), None

        client = ProjectNameSDK(at_path({"base": "http://direct.test", "auth": {"active": False},
                                         "feature": {"cache": {"active": False}},
                                         "system": {"fetch": fetch}, **(opts or {})}))
        res = client.direct(args)
        return res["err"].code if res.get("err") is not None else out[0]

    def test_a_direct_call_takes_its_arguments_in_any_form_that_holds_names(self):
        wanted = self._asked({"path": "x/{id}", "method": "POST", "headers": {"x-a": "one"},
                              "query": {"q": [1, 2]}, "params": {"id": 7}})
        assert wanted[0] == "POST" and wanted[1].endswith("x/7?q=1&q=2") and wanted[2] == "one", wanted
        message = Message()
        message["X-A"] = "one"
        for headers, query, params in (
            (message, [("q", 1), ("q", 2)], MappingProxyType({"id": 7})),
            (MappingProxyType({"x-a": "one"}), "q=1&q=2", [("id", 7)]),
            ([("x-a", "one")], "?q=1&q=2", {"id": Decimal("7")}),
            ({b"x-a": b"one"}, MappingProxyType({"q": (1, 2)}), {"id": "7"}),
        ):
            args = {"path": "x/{id}", "method": "post", "query": query, "params": params}
            assert self._asked({**args, "headers": headers}) == wanted
            assert self._asked({**args, "ctrl": {"headers": headers}}) == wanted
            assert self._asked(MappingProxyType({**args, "headers": headers})) == wanted

    def test_a_direct_call_reads_an_iterator_once_and_keeps_what_it_gave(self):
        seen = []

        def fetcher(ctx, url, fetchdef):
            seen.append((ctx.ctrl.headers, ctx.out["direct"]["query"], url, fetchdef["headers"].get("x-a")))
            return make_response(200, {}), None

        client = ProjectNameSDK(at_path({"base": "http://direct.test", "auth": {"active": False},
                                         "feature": {"cache": {"active": False}}, "utility": {"fetcher": fetcher}}))
        client.direct({"path": "x/{id}", "headers": iter([("x-a", "one")]), "query": iter([("q", 1)]),
                       "params": iter([("id", 7)])})
        client.direct({"path": "x/{id}", "ctrl": {"headers": iter([("x-a", "one")])}, "query": iter([("q", 1)]),
                       "params": iter([("id", 7)])})
        assert len(seen) == 2 and seen[0] == seen[1], seen
        headers, query, url, sent = seen[0]
        assert (headers, query, sent) == ({"x-a": "one"}, {"q": 1}, "one") and url.endswith("x/7?q=1"), seen

    def test_a_direct_call_reads_a_null_argument_as_one_not_given(self):
        given = dict.fromkeys(("path", "method", "headers", "query", "params", "body"))
        assert self._asked(given) == self._asked({}) == self._asked(None)

    def test_a_query_given_as_text_follows_the_one_in_the_path(self):
        url = self._asked({"path": "x?z=0#end", "query": "q=1"})[1]
        assert url[url.index("?"):] == "?z=0&q=1#end"

    def test_a_null_in_a_list_or_a_map_of_the_query_goes_out_empty_and_a_null_alone_is_not_sent(self):
        url = self._asked({"path": "x", "query": {"m": {"a": 1, "b": None}, "q": ["a", None, "b"], "z": None}})[1]
        assert url.endswith("x?a=1&b=&q=a&q=&q=b"), url

    def test_a_list_or_a_map_in_a_path_goes_out_in_the_simple_style_and_an_empty_one_fills_nothing(self):
        for id, route in ((["a", "b c"], "a,b%20c"), ((1, None, 2.5), "1,2.5"),
                          ({"r": 1, "g": True, "n": None}, "g,true,r,1"), ("a,b", "a%2Cb"), (_Own(), "own"),
                          (_Strict(), "strict"), (_Digits([1, 2]), "12")):
            url = self._asked({"path": "x/{id}", "params": {"id": id}})[1]
            assert url.endswith("x/" + route), url
        for id in ([], [None], None):
            assert self._asked({"path": "x/{id}", "params": {"id": id}}) == "url_param_missing"

    def test_a_header_goes_out_as_text_whatever_the_call_gives(self):
        for given, text in ((5, "5"), (2.5, "2.5"), (False, "false"), (["a", 1], "a,1"), ({"a": 1}, "a,1"),
                            (DAY, DAY_TEXT), (_Level.LOW, "low"), (_Own(), "own"), (_Strict(), "strict")):
            assert self._asked({"path": "x", "headers": {"x-a": given}})[2] == text
        client = _client()
        ctx = _ctx(client, ctrl={"headers": MappingProxyType({"Cookie": ["a=1", "b=2"]})})
        ctx.reqmatch = {"tags": ["a", "b"]}
        ctx.point = {"args": {"header": [{"name": "tags", "orig": "X-Tags", "kind": "header"}]}}
        headers = client._utility.prepare_headers(ctx)
        assert (headers["Cookie"], headers["x-tags"]) == ("a=1; b=2", "a,b")

    def test_a_cookie_argument_goes_out_as_text_whatever_the_call_or_a_hook_gives(self):
        client = _client()
        for given, text in (("a b", "sid=a%20b"), (DAY, "sid=2026-01-02T03%3A04%3A05%2B09%3A00"),
                            ((1, None, _Level.LOW), "sid=1; sid=null; sid=low"), (_Own(), "sid=own"),
                            (_Digits([1, 2]), "sid=12"),
                            (MappingProxyType({"b": 2.5, "a": True}), "a=true; b=2.5"), ([], None), (None, None)):
            ctx = _ctx(client)
            ctx.reqmatch = {"sid": given}
            ctx.point = {"args": {"cookie": [{"name": "sid", "orig": "sid", "kind": "cookie"}]}}
            assert client._utility.prepare_headers(ctx).get("cookie") == text

    # A double holds 2**53 and the number after it as one.
    def test_a_number_goes_out_as_javascript_writes_it(self):
        client = _client()
        for given, text in (
            (12345678.9, "12345678.9"), (0.0005, "0.0005"), (0.00005, "0.00005"), (0.000001, "0.000001"),
            (0.0000005, "5e-7"), (-0.0000000015, "-1.5e-9"), (1767225600.123456, "1767225600.123456"),
            (0.1 + 0.2, "0.30000000000000004"), (2.0, "2"), (-0.0, "0"), (1e20, "100000000000000000000"),
            (123456789012345683968.0, "123456789012345680000"), (1e21, "1e+21"), (1.5e300, "1.5e+300"),
            (9007199254740993, "9007199254740993"), (10 ** 30, "1" + "0" * 30),
            (Decimal("0.00005"), "0.00005"), (Decimal("5E-7"), "5e-7"), (Decimal("1E+3"), "1000"),
            (Decimal("2.50"), "2.50"), (Decimal("1E+30"), "1e+30"),
            (Decimal("12345678901234567890.5"), "12345678901234567890.5")):
            sent = quote(text, safe="")
            _, url, header = self._asked({"path": "x/{id}", "params": {"id": given}, "query": {"q": [given, 1]},
                                          "headers": {"x-a": given}})
            assert url.endswith("x/" + sent + "?q=" + sent + "&q=1") and header == text, (text, url, header)
            ctx = _ctx(client)
            ctx.reqmatch = {"sid": given}
            ctx.point = {"args": {"cookie": [{"name": "sid", "orig": "sid", "kind": "cookie"}]}}
            assert client._utility.prepare_headers(ctx).get("cookie") == "sid=" + sent
            assert item_text(given) == text, "a form"

    def test_a_number_that_is_a_credential_is_a_secret_in_each_of_its_texts(self):
        client = _client()
        ctx = _ctx(client)
        clean_add_sensitive(ctx, {"apikey": 0.00005})
        for text in (str(0.00005), vs.stringify(0.00005), "0.00005"):
            assert client._utility.clean(ctx, "q=" + text) == "q=[redacted]", text

    def test_a_number_that_is_not_finite_goes_out_as_javascript_writes_it(self):
        for given, text in ((float("nan"), "NaN"), (float("inf"), "Infinity"), (float("-inf"), "-Infinity")):
            sent = self._asked({"path": "x/{id}", "params": {"id": given}, "query": {"q": given},
                                "headers": {"x-a": [given, 1]}})
            assert sent[1].endswith("x/" + text + "?q=" + text) and text + ",1" == sent[2], sent

    @staticmethod
    def _without_text():
        """What has no text, with where in it that is and what the error calls it."""
        ring, listed = {"n": 1}, []
        ring["self"] = ring
        listed.append(listed)
        source = _client().binary.bytes(b"hi")
        return [
            (lambda: 1, "", "function"), (print, "", "builtin_function_or_method"), (object(), "", "object"),
            (object, "", "type"), (io.BytesIO(b"hi"), "", "BytesIO"), (1 + 2j, "", "complex"),
            (json, "", "module"), (ProjectNameError, "", "type"),
            (ring, ".self", "a circular reference"), (listed, ".0", "a circular reference"),
            ([1, print], ".1", "builtin_function_or_method"), ({"a": object()}, ".a", "object"),
            ([ring], ".0.self", "a circular reference"), ({"a": [{"b": object()}]}, ".a.0.b", "object"),
            ({"a": {"b": b"hi"}}, ".a.b", "bytes"), ({(1, 2): 3}, "", "a name of type tuple"),
            ([{"k": {(1, 2): 3}}], ".0.k", "a name of type tuple"), (source, "", "BinarySource"),
            ((MappingProxyType({"k": source}),), ".0.k", "BinarySource"),
        ]

    @staticmethod
    def _refusal(err):
        return err.code, str(err)[str(err).find("the value of "):]

    def test_a_raw_request_refuses_a_value_that_has_no_text_and_names_its_place(self):
        calls = []

        def fetch(url, fetchdef):
            calls.append(url)
            return make_response(200, {}), None

        client = ProjectNameSDK(at_path({"base": "http://direct.test", "auth": {"active": False},
                                         "feature": {"cache": {"active": False}}, "system": {"fetch": fetch}}))
        for val, at, kind in self._without_text():
            want = "request_param_encode", f'the value of "v{at}" has no text ({kind})'
            for args in ({"path": "x/{v}", "params": {"v": val}}, {"path": "x", "query": {"q": 1, "v": val}},
                         {"path": "x", "headers": {"v": val}}, {"path": "x", "ctrl": {"headers": {"v": val}}}):
                res = client.direct(args)
                assert res["ok"] is False and want == self._refusal(res["err"])
                with pytest.raises(ProjectNameError) as raised:
                    client.prepare(args)
                assert want == self._refusal(raised.value)
        assert [] == calls

    @pytest.mark.parametrize("op", ["load", "create", "update", "patch", "remove"])
    def test_so_does_an_operation_under_the_name_the_call_gives_the_argument(self, monkeypatch, op):
        sdk = _Driven(monkeypatch, _PATHS)

        def declared(name):
            return [{"name": name, "orig": "X-" + name}]
        sdk.hooks["PrePoint"] = lambda ctx: ctx.out["point"].update(parts=["a", "{id}"], args={
            "params": [{"name": "id", "orig": "id"}], "query": declared("filter"), "header": declared("trace"),
            "cookie": declared("sid")})

        def refused(name, run):
            with pytest.raises(ProjectNameError) as raised:
                run()
            # A source given as an argument is refused earlier, as one in any field that is not binary.
            return self._refusal(raised.value) == ("request_param_encode", f'the value of "{name}{at}" has no text ({kind})') \
                or "BinarySource" == kind and "binary_source_refused" == raised.value.code

        def write(ctx):
            setattr(ctx.spec, place, {**(getattr(ctx.spec, place) or {}), "v": val})

        for val, at, kind in self._without_text():
            for name in ("id", "filter", "trace", "sid"):
                assert refused(name, lambda: sdk.run(op, {"id": "i1", name: val})), (name, val)
            assert refused("x-a", lambda: sdk.run(op, {"id": "i1"}, {"headers": {"x-a": val}})), val
            # An entity's match holds bytes as their text.
            if "bytes" != kind:
                ent = TestListedRecords._entity(sdk.client, op)
                ent.match_set({"id": val})
                assert ent.match_get() is not None and refused("id", lambda: getattr(ent, op)({})), val
            for place in ("params", "query", "headers"):
                sdk.hooks["PreRequest"] = write
                assert refused("v", lambda: sdk.run(op, {"id": "i1"})), (place, val)
                del sdk.hooks["PreRequest"]
        assert [] == sdk.sent

    @pytest.mark.parametrize("op", ["load", "remove"])
    def test_test_mode_refuses_it_too_and_retry_does_not_repeat_it(self, monkeypatch, op):
        waits, known = [], shared_config()["feature"]
        sdk = _Driven(monkeypatch, _PATHS, {"feature": {
            "test": {"active": True}, "cache": {"active": "cache" in known},
            "retry": {"active": "retry" in known, "sleep": waits.append}}})
        with pytest.raises(ProjectNameError) as raised:
            sdk.run(op, {"q": print})
        assert self._refusal(raised.value) == (
            "request_param_encode", 'the value of "q" has no text (builtin_function_or_method)')
        assert [] == waits

    def test_a_list_or_a_map_inside_another_goes_out_as_its_json_text(self):
        client = _client()
        for given, items, query in (
            ({"a": {"b": 1}}, ["a", '{"b":1}'], [("a", '{"b":1}')]),
            ([{"a": 1}, 2], ['{"a":1}', "2"], [("q", '{"a":1}'), ("q", "2")]),
            (((1, 2), [3]), ["[1,2]", "[3]"], [("q", "[1,2]"), ("q", "[3]")]),
            ({"a": [1, 2]}, ["a", "[1,2]"], [("a", "[1,2]")]),
            ([[], {}], ["[]", "{}"], [("q", "[]"), ("q", "{}")]),
            ([{"t": 'a"b, c', "n": None, "d": DAY}], ['{"t":"a\\"b, c","n":null,"d":"' + DAY_TEXT + '"}'],
             [("q", '{"t":"a\\"b, c","n":null,"d":"' + DAY_TEXT + '"}')]),
            (MappingProxyType({"a": ({"n": Decimal("2.50")},)}), ["a", '[{"n":2.5}]'], [("a", '[{"n":2.5}]')]),
            ([_Own(), 2], ["own", "2"], [("q", "own"), ("q", "2")]),
            ({"a": _Own()}, ["a", "own"], [("a", "own")]),
        ):
            pairs = ["=".join(quote(part, safe="") for part in pair) for pair in query]
            _, url, header = self._asked({"path": "x/{id}", "params": {"id": given}, "query": {"q": given},
                                          "headers": {"x-a": given}})
            assert url.endswith("x/" + ",".join(quote(item, safe="") for item in items) + "?" + "&".join(pairs)), url
            assert ",".join(items) == header
            ctx = _ctx(client)
            ctx.reqmatch = {"q": given}
            ctx.point = {"args": {"cookie": [{"name": "q", "orig": "q", "kind": "cookie"}]}}
            assert client._utility.prepare_headers(ctx)["cookie"] == "; ".join(pairs)

    # The query of a request whose one argument is declared so, or the error's message.
    def _query_of(self, val, **arg):
        client = _client()
        ctx = _ctx(client)
        ctx.point = {"args": {"query": [{"name": "q", "orig": "q", **arg}]}}
        ctx.spec = ProjectNameSpec({"base": "http://h", "path": "a", "params": {}, "query": {"q": val}})
        fetchdef, err = client._utility.make_fetch_def(ctx)
        return self._refusal(err)[1] if fetchdef is None else fetchdef["url"].partition("?")[2]

    def test_it_does_so_under_every_style_of_a_query(self):
        one, two = quote('{"b":1}'), quote("[1,2]")
        given = {"a": {"b": 1}, "c": [1, 2]}
        assert self._query_of(given, style="form", explode=False) == f"q=a,{one},c,{two}"
        assert self._query_of(given) == f"a={one}&c={two}"
        for style, sep in (("form", ","), ("spaceDelimited", "%20"), ("pipeDelimited", "%7C"), ("tabDelimited", "%09")):
            assert self._query_of([{"b": 1}, [1, 2], 3], style=style, explode=False) == "q=" + sep.join((one, two, "3"))

    @pytest.mark.parametrize("val, text", [
        ([500, 1000], "500,1000"), (("Brand", "a, b"), "Brand,a, b"), ([1, None, True], "1,true"),
        ([_Own(), DAY, Decimal("2.50")], "own," + DAY_TEXT + ",2.50"), (None, "")])
    def test_under_deep_object_a_list_of_plain_values_in_a_map_is_its_items(self, val, text):
        sent = self._query_of({"a": val, "z": 1}, style="deepObject")
        assert sent == f"q%5Ba%5D={quote(text, safe='')}&q%5Bz%5D=1"

    def test_under_deep_object_a_list_without_an_item_is_not_sent_and_one_without_a_text_is_refused(self):
        for none in ([], [None]):
            assert "q%5Bz%5D=1" == self._query_of({"a": none, "z": 1}, style="deepObject")
        assert 'the value of "q.a.1" has no text (object)' == self._query_of({"a": [1, object()]}, style="deepObject")

    # A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    @pytest.mark.parametrize("val, sent, query", [
        ("x y", "q=x y", None), ({"b": 1, "c d": "x y"}, "q[b]=1&q[c d]=x y", None),
        ({"b": {"d": {"e": True}, "c": 2}}, "q[b][d][e]=true&q[b][c]=2", None), (["x y", 2, True], "q[]=x y&q[]=2&q[]=true", None),
        ([{"b": "p", "c": 2}, {"b": "r"}], "q[0][b]=p&q[0][c]=2&q[1][b]=r", None),
        ([1, {"b": 2}, "c"], "q[0]=1&q[1][b]=2&q[2]=c", None), (([1, 2], (3,)), "q[0][]=1&q[0][]=2&q[1][]=3", None),
        ({"b": [1, "x y"]}, "q[b][]=1&q[b][]=x y", "q[b]=1,x y"), ({"b": {"c": [1, 2]}}, "q[b][c][]=1&q[b][c][]=2", None),
        ({"b": [{"c": 1, "d": [2, 3]}, 4]}, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", None),
        ({"b": [[1], 2]}, "q[b][0][]=1&q[b][1]=2", None), ([None, 1], "q[]=1", None),
        ([None, {"b": 1, "c": None}], "q[1][b]=1", None), ({"b": None, "c": {"d": None}, "e": [None]}, "", "q[b]="),
        ({}, "", None), ([], "", None), ({"b": {}, "c": [], "d": [{}]}, "", None),
        ({"b": "", "c": [""]}, "q[b]=&q[c][]=", "q[b]=&q[c]="),
        ({"b": DAY, "c": [{"d": 2 ** 53}]}, "q[b]=" + DAY_TEXT + "&q[c][0][d]=9007199254740992", None),
        ({"b": _Own(), "c": [{"d": _Own()}]}, "&".join("q[%s][at]=%s&q[%s][cost]=1.5" % (at, DAY_TEXT, at)
                                                     for at in ("b", "c][0][d")), "q[b]=own&q[c][0][d]=own"),
    ])
    def test_under_deep_object_a_list_or_a_map_goes_out_in_brackets(self, val, sent, query):
        def pairs(text):
            return [pair.split("=") for pair in text.split("&") if pair]

        want = "&".join("=".join(quote(part, safe="") for part in pair) for pair in pairs(sent if query is None else query))
        for explode in ({}, {"explode": False}):
            assert want == self._query_of(val, style="deepObject", **explode)
        if "form" in CODEC:
            assert self._record({"q": val}, "form", style="deepObject") == \
                "&".join("=".join(quote(part, safe="").replace("%20", "+") for part in pair) for pair in pairs(sent))
        if "multipart" in CODEC:
            body = self._record({"q": val}, "multipart", style="deepObject")
            edge = body.split(b"\r\n", 1)[0].removesuffix(b"--").decode()
            assert body.decode() == "".join(f'{edge}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{part}\r\n'
                                            for name, part in pairs(sent)) + edge + "--\r\n"

    def test_in_brackets_a_value_without_a_text_is_refused_with_its_place(self):
        assert 'the value of "q.a.0.b" has no text (object)' == \
            self._query_of({"a": [{"b": object()}]}, style="deepObject")
        for kind in ("form", "multipart"):
            for name, val, at, what in (("q", [{"b": object()}], "0.b", "object"), ("file", {"b": binary.bytes("x")}, "b", "BinarySource")):
                if kind in CODEC:
                    code, text = self._record({name: val}, kind, style="deepObject")
                    assert "request_body_encode" == code and f'"{name}.{at}" has no JSON form ({what})' in text, text

    def test_a_transport_writes_a_header_a_hook_set_as_its_text(self):
        sent = _request_headers({"headers": {"x-a": ["a", 1], "x-b": True, "x-c": None, "x-d": b"d"}})
        assert {name: val for name, val in sent.items() if name.startswith("x-")} == \
            {"x-a": "a,1", "x-b": "true", "x-d": b"d"}

    def test_a_direct_call_refuses_an_argument_that_holds_no_names(self):
        for args in ("x", [1], {"path": "x", "headers": "X-A: 1"}, {"path": "x", "query": 5},
                     {"path": "x", "params": ["id"]}):
            assert self._asked(args) == "request_args_invalid", args

    @pytest.mark.skipif(_SETTLED, reason="this SDK settles one of the options itself")
    def test_the_headers_and_params_options_take_the_same_forms(self):
        args = {"path": "x/{id}"}
        wanted = self._asked(args, {"headers": {"x-a": "one"}, "params": {"id": 7}})
        assert wanted[1].endswith("x/7") and wanted[2] == "one", wanted
        for headers, params in ((MappingProxyType({"x-a": "one"}), [("id", 7)]),
                                ([("x-a", "one")], MappingProxyType({"id": Decimal("7")}))):
            assert self._asked(args, {"headers": headers, "params": params}) == wanted


class TestPrepareBody:

    # What the generated config holds for an update whose definition declares no body.
    POINT = {
        "method": "PUT", "parts": ["thing", "{id}", "seen"], "params": ["id"],
        "args": {
            "params": [{"name": "id", "orig": "id", "kind": "param"}],
            "header": [{"name": "trace", "orig": "X-Trace", "kind": "header"}],
            "query": [{"name": "full", "orig": "full", "kind": "query"}],
            "path": [{"name": "id"}],
        },
        "transform": {"req": "`reqdata`", "res": "`body`"},
        "body": {"kind": "none"},
    }

    def _spec(self, data, call=None):
        client = _client()
        ctx = _ctx(client, opname="update", ctrl={"headers": call})
        ctx.op = ProjectNameOperation({"name": "update", "entity": "x", "input": "data"})
        ctx.point = self.POINT
        ctx.reqdata = data
        ctx.spec = _full_spec()
        ctx.spec.method = "PUT"
        ctx.spec.headers = dict(call or {"content-type": "application/json"})
        ctx.spec.params = client._utility.prepare_params(ctx)
        ctx.spec.body = client._utility.prepare_body(ctx)
        _, err = client._utility.make_fetch_def(ctx)
        assert err is None
        return ctx.spec

    def test_an_operation_that_declares_no_body_sends_its_arguments_without_one(self):
        spec = self._spec({"id": "t1", "trace": "a1", "full": True})
        assert spec.body is None
        assert spec.headers == {}
        assert spec.params == {"id": "t1"}

    def test_without_a_body_the_content_type_a_call_passes_itself_stays(self):
        spec = self._spec({"id": "t1"}, {"Content-Type": "text/plain"})
        assert spec.body is None
        assert spec.headers == {"Content-Type": "text/plain"}

    def test_a_name_beyond_the_arguments_is_sent_as_the_body(self):
        spec = self._spec({"id": "t1", "trace": "a1", "note": "n"})
        assert spec.body == {"note": "n"}
        assert spec.headers == {"content-type": "application/json"}


class TestMakeFetchDef:

    def test_guards_a_missing_spec(self):
        client = _client()
        ctx = _ctx(client)
        ctx.spec = None
        _, err = client._utility.make_fetch_def(ctx)
        assert err.code == "fetchdef_no_spec"

    def test_serialises_an_object_body_and_inits_a_missing_result(self):
        client = _client()
        ctx = _ctx(client)
        ctx.result = None
        spec = _full_spec()
        spec.method = "POST"
        spec.body = {"x": 1}
        ctx.spec = spec
        fetchdef, err = client._utility.make_fetch_def(ctx)
        assert err is None
        assert isinstance(fetchdef["body"], str)
        assert '"x"' in fetchdef["body"]
        assert "http://h" in fetchdef["url"]
        assert ctx.result is not None  # result was lazily created

    def _sent(self, method, body=None, call=None):
        """The headers a request goes out with: the call's own, or else the client's."""
        client = _client()
        ctx = _ctx(client, ctrl={"headers": call})
        ctx.spec = _full_spec()
        ctx.spec.method = method
        ctx.spec.body = body
        ctx.spec.headers = dict(call or {"content-type": "application/json"})
        fetchdef, err = client._utility.make_fetch_def(ctx)
        assert err is None
        return fetchdef["headers"]

    def test_a_write_or_a_delete_without_a_body_states_no_content_type(self):
        for method in ("POST", "PUT", "PATCH", "DELETE"):
            assert self._sent(method) == {}, method

    def test_a_delete_without_a_body_keeps_the_content_type_its_call_passes(self):
        own = {"Content-Type": "text/plain"}
        assert self._sent("DELETE", call=own) == own

    def test_a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does_without_one(self):
        assert self._sent("DELETE", {"x": 1}) == {"content-type": "application/json"}
        assert self._sent("GET") == {"content-type": "application/json"}
        assert self._sent("HEAD") == {"content-type": "application/json"}


class TestMakeUrl:

    # With no origin in the base, a path that starts with // names a host.
    def test_a_followed_link_is_sent_as_written_and_names_no_host(self):
        client = _client()
        for base, path, url in [
            ("http://h", "/v1//a", "http://h/v1//a"),
            ("http://h", "//other.test/a", "http://h//other.test/a"),
            ("", "//other.test/a", "/other.test/a"),
        ]:
            ctx = _ctx(client)
            ctx.result = ProjectNameResult({})
            ctx.spec = ProjectNameSpec({"base": base, "path": path, "followed": True})
            assert client._utility.make_url(ctx) == (url, None)

    def test_the_parameters_follow_the_query_a_path_holds(self):
        client = _client()

        def asked(path, query=None):
            ctx = _ctx(client)
            ctx.result = ProjectNameResult({})
            ctx.spec = ProjectNameSpec({"base": "http://h", "path": path, "params": {"id": "u1"},
                                        "query": query or {}, "authquery": ["api_key"]})
            url, err = client._utility.make_url(ctx)
            assert "api_key" not in (ctx.result.resmatch or {})
            return url if err is None else err.code

        assert asked("/x?page=2") == "http://h/x?page=2"
        assert asked("/x?page=2", {"size": 5}) == "http://h/x?page=2&size=5"
        assert asked("/x?page=2", {"api_key": "KEY01"}) == "http://h/x?page=2&api_key=KEY01"
        assert asked("/x?page=2#top", {"size": 5}) == "http://h/x?page=2&size=5#top"
        assert asked("/x?", {"size": 5}) == "http://h/x?size=5"
        assert asked("/x/?next=https://a/b") == "http://h/x/?next=https://a/b"
        assert asked("/x/{id}?user={id}") == "http://h/x/u1?user=u1"
        assert asked("/x?user={name}") == "url_param_missing"

    def test_a_boolean_goes_out_as_true_or_false(self):
        client = _client()
        for on, word in [(True, "true"), (False, "false")]:
            ctx = _ctx(client)
            ctx.point = {
                "method": "GET", "parts": ["lamp", "{on}"],
                "args": {"params": [{"name": "on", "orig": "on", "kind": "param"}]},
            }
            ctx.reqmatch = {"on": on, "archived": on, "flags": [True, False]}
            ctx.result = ProjectNameResult({})
            ctx.spec = ProjectNameSpec({"base": "http://h", "path": "/lamp/{on}"})
            ctx.spec.params = client._utility.prepare_params(ctx)
            ctx.spec.query = client._utility.prepare_query(ctx)
            assert client._utility.make_url(ctx) == (
                "http://h/lamp/" + word + "?archived=" + word + "&flags=true&flags=false", None)


class TestMakeErrorAndDone:

    def test_done_returns_resdata_on_success(self):
        client = _client()
        ctx = _ctx(client)
        ctx.result = ProjectNameResult({"ok": True, "resdata": 42})
        assert client._utility.done(ctx) == 42

    def test_done_raises_the_error_when_not_ok(self):
        client = _client()
        ctx = _ctx(client)
        ctx.result = ProjectNameResult({"ok": False})
        with pytest.raises(ProjectNameError):
            client._utility.done(ctx)

    def test_done_cleans_ctrl_explain_on_success(self):
        client = _client()
        ctx = _ctx(client, ctrl={"explain": {"result": {"err": "x"}}})
        ctx.result = ProjectNameResult({"ok": True, "resdata": 7})
        assert client._utility.done(ctx) == 7

    def test_make_error_returns_resdata_when_throw_is_disabled(self):
        client = _client()
        ctx = _ctx(client, ctrl={"throw_err": False})
        ctx.result = ProjectNameResult({"ok": False, "resdata": "fallback"})
        assert client._utility.make_error(ctx, None) == "fallback"

    def test_make_error_records_to_ctrl_explain(self):
        client = _client()
        ctx = _ctx(client, ctrl={"throw_err": False, "explain": {}})
        ctx.result = ProjectNameResult({"ok": False})
        client._utility.make_error(ctx, None)
        assert ctx.ctrl.explain.get("err") is not None


class TestFeatureOrdering:

    def _named_feature(self, name):
        feature = ProjectNameBaseFeature()
        feature.name = name
        return feature

    def test_feature_add_appends_in_call_order(self):
        client = _client()
        ctx = _ctx(client)
        utility = client._utility
        start = [f.get_name() for f in client.features]
        utility.feature_add(ctx, self._named_feature("aaa"))
        utility.feature_add(ctx, self._named_feature("zzz"))
        assert [f.get_name() for f in client.features] == start + ["aaa", "zzz"]

    def test_feature_add_ordering_before_after_replace(self):
        # `_options` on an extend-feature instance positions it relative to
        # an already-added feature (mirrors the ts featureAdd).
        client = _client()
        ctx = _ctx(client)
        utility = client._utility
        client.features.clear()

        def names():
            return [f.get_name() for f in client.features]

        utility.feature_add(ctx, self._named_feature("a"))
        utility.feature_add(ctx, self._named_feature("b"))
        assert names() == ["a", "b"]

        before = self._named_feature("z1")
        before._options = {"__before__": "b"}
        utility.feature_add(ctx, before)
        assert names() == ["a", "z1", "b"]

        after = self._named_feature("z2")
        after._options = {"__after__": "a"}
        utility.feature_add(ctx, after)
        assert names() == ["a", "z2", "z1", "b"]

        replace = self._named_feature("z3")
        replace._options = {"__replace__": "z1"}
        utility.feature_add(ctx, replace)
        assert names() == ["a", "z2", "z3", "b"]

        # An ordering option naming no existing feature falls back to append.
        miss = self._named_feature("z4")
        miss._options = {"__before__": "missing"}
        utility.feature_add(ctx, miss)
        assert names() == ["a", "z2", "z3", "b", "z4"]

    def test_later_inits_wrap_earlier_ones_on_the_transport(self):
        # Transport-wrapping features compose by init order: the feature
        # initialized last is outermost. This ordering is what lets retry
        # wrap netsim (and cache wrap everything) in the generated client.
        client = _client()
        ctx = client.get_root_ctx()
        utility = client._utility
        order = []

        def server(_ctx, _url, _fetchdef):
            order.append("server")
            return {"status": 200, "statusText": "OK"}, None

        utility.fetcher = server

        def make_wrapper(tag):
            inner = utility.fetcher

            def wrapper(fctx, url, fetchdef):
                order.append(tag)
                return inner(fctx, url, fetchdef)

            return wrapper

        utility.fetcher = make_wrapper("first")
        utility.fetcher = make_wrapper("second")

        utility.fetcher(ctx, "http://h/a", {"method": "GET", "headers": {}})
        assert order == ["second", "first", "server"]


# A first set of several schemes places each where the API declares it, and
# takes no auth.prefix.
SEVERAL = 1 < len(((shared_config().get("sets") or [{}])[0] or {}).get("scheme") or [None])


@pytest.mark.skipif(SEVERAL, reason="the first set of this SDK sends several schemes, "
                    "each placed where the API declares it")
class TestPrepareAuth:

    # A cookie credential as prepare_auth writes it: `<scheme>=K` for the
    # probe key, with no scheme prefix and nothing else in the bag.
    COOKIE_PAIR = re.compile(r"^[^=;]+=K$")

    # The first scheme decides what goes out: a key or a token as it is, HTTP
    # Basic the user and password joined and base64-encoded (RFC 7617).
    BASIC = "basic" == ((shared_config().get("schemes") or [{}])[0] or {}).get("kind")

    # A key, a token or a Basic pair: a static scheme that does not sign, so
    # prepare_auth places it.
    STATIC = ((shared_config().get("schemes") or [{}])[0] or {}).get("kind") in (
        "apikey", "bearer", "basic")

    @staticmethod
    def _b64(text):
        return base64.b64encode(text.encode("utf-8")).decode("ascii")

    def _sent(self, key, password=None):
        return self._b64(key + ":" + (password or "")) if self.BASIC else key

    class _AuthClient:
        def __init__(self, options):
            self.options = options

    # Fake client so the exact options shape is controlled. A context with no
    # table and no options of its own reads its client's.
    def _auth_ctx(self, client, options, spec):
        utility = client._utility
        ctx = utility.make_context({"opname": "load"}, client.get_root_ctx())
        ctx.client = self._AuthClient(at_path(options))
        ctx.options = None
        ctx.optable = None
        ctx.spec = spec
        return ctx

    @staticmethod
    def _bags():
        return ProjectNameSpec({"headers": {}, "query": {}})

    @staticmethod
    def _bag(spec, where):
        # A cookie credential rides the header bag, because a cookie IS a
        # header.
        return spec.query if "query" == where else spec.headers

    # Run prepare_auth with both containers present and see which one the
    # generated utility writes to, and under what name. None means this SDK
    # places no credential at all - a public API - which is a legitimate
    # shape, and the tests below assert exactly that instead. `pair` is the
    # `<scheme>=` lead-in of a COOKIE credential, which rides the header bag
    # under the key `cookie` instead of taking a header of its own.
    def _probe(self, client, options):
        ctx = self._auth_ctx(client, options, self._bags())
        client._utility.prepare_auth(ctx)
        for where in ("headers", "query"):
            bag = self._bag(ctx.spec, where)
            for name in bag:
                value = bag[name]
                pair = ""
                if ("headers" == where and "cookie" == name
                        and isinstance(value, str)
                        and self.COOKIE_PAIR.match(value)):
                    pair = value[:-1]
                return {"where": where, "name": name, "value": value, "pair": pair}
        return None

    def _credential(self, client):
        return self._probe(client, {**credential("K"), "auth": {"prefix": "Bearer"}})

    # Every credential this SDK could place: each slot its scheme binds set,
    # so something lands unless the API is public.
    def _any_credential(self, client):
        return self._probe(client, {**credential("K", "S"), "auth": {"prefix": "Bearer"}})

    def _placed(self, client, options, seed=None):
        cred = self._credential(client)
        spec = self._bags()
        if cred is not None and seed is not None:
            # Seed what prepare_auth would have written: cred["pair"] is the
            # "<scheme>=" lead-in for a cookie and "" for header or query.
            self._bag(spec, cred["where"])[cred["name"]] = cred["pair"] + seed
        ctx = self._auth_ctx(client, options, spec)
        client._utility.prepare_auth(ctx)
        if cred is None:
            return None
        return self._bag(ctx.spec, cred["where"]).get(cred["name"])

    def test_guards_a_missing_spec(self):
        client = _client()
        ctx = self._auth_ctx(client, {"auth": {"prefix": ""}, **credential("K")}, None)
        _, err = client._utility.prepare_auth(ctx)
        assert err.code == "auth_no_spec"

    # Without this the cases below cannot fail for an SDK whose credential the
    # probe misses: every one of them takes the public-API path instead.
    def test_the_probe_finds_the_credential_this_sdk_places(self):
        client = _client()
        cred = self._credential(client)
        assert (cred is None) == (self._any_credential(client) is None)
        assert cred is not None or not self.STATIC, \
            "the probe found nothing where the primary scheme places a credential"

    def test_the_credential_is_placed_where_this_api_puts_it(self):
        client = _client()
        cred = self._credential(client)
        if cred is None:
            # A public API places nothing, and that is the whole assertion.
            assert self._placed(
                client, {**credential("K"), "auth": {"prefix": "Bearer"}}) is None
            return
        assert cred["where"] in ("headers", "query")
        if "" != cred["pair"]:
            # A cookie credential is a `<scheme>=<key>` pair, and the scheme
            # name leaves no room for the option's prefix.
            assert self.COOKIE_PAIR.match(cred["value"]), cred["value"]
            return
        # A header credential is prefix-joined; a query credential is the raw
        # key, because a query parameter has nowhere to put a scheme name.
        assert cred["value"] == ("Bearer " + self._sent("K") if "headers" == cred["where"] else "K")

    def test_a_raw_credential_goes_in_as_is(self):
        client = _client()
        cred = self._credential(client)
        expected = None if cred is None else cred["pair"] + self._sent("K")
        assert self._placed(client, {**credential("K"), "auth": {"prefix": ""}}) == expected

    # Where no credential is placed, what holds the scheme's name is the caller's and goes out.
    def _left(self, client):
        cred = self._credential(client)
        return None if cred is None else cred["pair"] + "stale"

    def test_an_empty_credential_places_none(self):
        client = _client()
        assert self._left(client) == self._placed(
            client, {**credential(""), "auth": {"prefix": "Bearer"}}, "stale")

    def test_auth_switched_off_places_no_credential(self):
        client = _client()
        assert self._left(client) == self._placed(
            client, {**credential("K"), "auth": {"active": False}}, "stale")

    def test_a_missing_credential_option_places_no_credential(self):
        client = _client()
        assert self._left(client) == self._placed(client, {"auth": {"prefix": "Bearer"}}, "stale")

    # A header's name has no case, the header that holds the cookies included; a
    # cookie's and a query parameter's name has one. A query argument gives way.
    def test_a_credential_replaces_the_callers_under_its_name_and_what_a_call_passes_stays(self):
        client = _client()
        cred = self._credential(client)
        if cred is None:
            return
        kind = "cookie" if "" != cred["pair"] else "query" if "query" == cred["where"] else "header"
        name = cred["pair"][:-1] if "cookie" == kind else cred["name"]
        upper = name.lower() if name.upper() == name else name.upper()
        seeded = {
            "header": {"x-other": "1", upper: "stale"},
            "cookie": {"Cookie": "other=1; " + upper + "=2; " + name + "=stale"},
            "query": {"other": "1", upper: "2", name: "stale"},
        }[kind]
        wanted = {
            "header": {"x-other": "1", name: self._sent("K")},
            "cookie": {"cookie": "other=1; " + upper + "=2; " + name + "=K"},
            "query": {"other": "1", upper: "2", name: "K"},
        }[kind]
        for given, want in (({}, wanted), ({"own": "stale"}, wanted if "query" == kind else seeded)):
            ctx = self._auth_ctx(client, {**credential("K"), "auth": {"prefix": ""}}, self._bags())
            ctx.point = {"args": {kind: [{"name": "own", "orig": name}]}}
            ctx.reqmatch = given
            bag = self._bag(ctx.spec, cred["where"])
            bag.update(seeded)
            client._utility.prepare_auth(ctx)
            assert want == bag, given

    # HTTP Basic joins the user with a password, which may be empty (RFC
    # 7617): Lob documents its key as the user with a blank password.
    def test_http_basic_sends_the_user_with_a_blank_password(self):
        if not self.BASIC:
            return
        client = _client()
        cred = self._credential(client)
        assert cred is not None and "headers" == cred["where"] and "" == cred["pair"], \
            "the probe did not find the Basic credential in the headers: " + repr(cred)
        basic = {"prefix": "Basic"}
        assert self._placed(client, {**credential("K", "S"), "auth": basic}) == \
            "Basic " + self._b64("K:S")
        assert self._placed(client, {**credential("K"), "auth": basic}) == "Basic " + self._b64("K:")
        assert self._placed(client, {**credential("K", ""), "auth": basic}) == \
            "Basic " + self._b64("K:")
        assert self._placed(client, {**credential("", "S"), "auth": basic}, "stale") == "stale"


class TestResultHelpers:

    def test_result_headers_with_no_headers_yields_an_empty_map(self):
        client = _client()
        ctx = _ctx(client)
        ctx.response = ProjectNameResponse({"status": 200})
        ctx.result = ProjectNameResult({})
        client._utility.result_headers(ctx)
        assert ctx.result.headers == {}

    def test_result_body_skips_parsing_when_the_body_is_none(self):
        client = _client()
        ctx = _ctx(client)
        ctx.response = ProjectNameResponse({"status": 200, "body": None,
                                            "json": lambda: {"a": 1}})
        ctx.result = ProjectNameResult({})
        client._utility.result_body(ctx)
        assert ctx.result.body is None

    def test_result_body_reads_a_file_points_json_error_past_a_byte_order_mark(self):
        client = _client()
        ctx = _ctx(client)
        ctx.point = {"response": {"kind": "raw", "binary": True}}
        ctx.response = ProjectNameResponse({"status": 422, "body": '\ufeff{"id":"e1"}'})
        ctx.result = ProjectNameResult({"status": 422})
        client._utility.result_body(ctx)
        assert ctx.result.body == {"id": "e1"}


ITEM = {"id": "mock01"}


def _no_json():
    return json.loads("no json")


def _cut():
    raise ConnectionResetError("cut off")


# An answer, its json, what an operation and a raw request make of it, and the
# calls of json in two of each, without the cache and with it.
ANSWERS = {
    "names-no-body": ({}, lambda: ITEM, (True, ITEM, None), (True, ITEM, None), 4, 2),
    "null-body": ({"body": None}, lambda: ITEM, (True, None, None), (True, None, None), 0, 0),
    "status-204": ({"status": 204}, lambda: ITEM, (True, None, None), (True, None, None), 0, 0),
    "no-length": ({"headers": {"Content-Length": "0"}}, lambda: ITEM,
                  (True, None, None), (True, None, None), 0, 0),
    "json-fails": ({}, _no_json, (False, None, "response_json_invalid"),
                   (False, None, "response_json_invalid"), 4, 4),
    "body-cut-off": ({}, _cut, (False, None, "response_body_read"),
                     (False, None, "response_body_read"), 4, 4),
    "http-failure": ({"status": 500}, _no_json, (False, None, "request_status"),
                     (False, None, "request_status"), 4, 4),
    "http-failure-cut-off": ({"status": 500}, _cut, (False, None, "request_status"),
                             (False, None, "request_status"), 4, 4),
    "http-failure-body": ({"status": 500, "body": "x"}, _no_json, (False, None, "request_status"),
                          (False, None, "request_status"), 4, 4),
}


# A transport may answer with its json alone, as the README's does.
class TestAnAnswerAndItsBody:

    def _read(self, more, json_func, feature):
        calls = []

        def fetch(url, fetchdef):
            def read():
                calls.append(url)
                return json_func()
            return {"status": 200, "statusText": "OK", "headers": {}, "json": read, **more}, None

        # A project may start retry or the cache for every client.
        feature = {"retry": {"active": False}, "cache": {"active": False}, **feature}
        client = ProjectNameSDK(at_path({
            "base": "http://h", "auth": {"active": False}, "feature": feature, "system": {"fetch": fetch}}))
        utility = client._utility
        operated, asked = [], []
        for _ in range(2):
            ctx = _ctx(client)
            ctx.spec = _full_spec()
            utility.make_request(ctx)
            utility.make_response(ctx)
            operated.append((ctx.result.ok, ctx.result.body, getattr(ctx.result.err, "code", None)))
        for _ in range(2):
            res = client.direct({"path": "b"})
            assert res["status"] == more.get("status", 200)
            asked.append((res["ok"], res["data"], getattr(res.get("err"), "code", None)))
        return operated, asked, len(calls)

    @pytest.mark.parametrize("name", ANSWERS)
    def test_is_read_by_its_json_unless_it_says_it_has_none(self, name):
        more, json_func, operation, direct, calls, _ = ANSWERS[name]
        assert self._read(more, json_func, {}) == ([operation] * 2, [direct] * 2, calls)

    @pytest.mark.skipif("cache" not in shared_config()["feature"], reason="no cache in this SDK")
    @pytest.mark.parametrize("name", ANSWERS)
    def test_reads_the_same_through_the_cache(self, name):
        more, json_func, operation, direct, _, calls = ANSWERS[name]
        assert self._read(more, json_func, {"cache": {"active": True, "ttl": 10000}}) == \
            ([operation] * 2, [direct] * 2, calls)


_TEXT = 'event: ping\ndata: {"id": "e1"}\n\ndata: [DONE]\n\n'
_EVENTS = "text/event-stream"


# The client options of each transport: the default, and the opt-in requests
# transport where requests is installed.
def _transports():
    out = [{}]
    if importlib.util.find_spec("requests") is not None:
        from projectname_sdk.utility.requests_fetch import requests_fetch
        out.append({"system": {"fetch": requests_fetch}})
    return out


def _half(data):
    return data[:len(data) // 2]


def _chunk(data):
    return b"%x\r\n%s\r\n" % (len(data), data)


# The headers that say where a body ends, and what is sent of it.
_ENDS = {
    "at its end": lambda data: ("Content-Length: %d" % len(data), data),
    "short of its length": lambda data: ("Content-Length: %d" % len(data), _half(data)),
    "between two chunks": lambda data: ("Transfer-Encoding: chunked", _chunk(_half(data))),
    "inside a chunk": lambda data: ("Transfer-Encoding: chunked", _half(_chunk(data))),
    "at the end of its gzip data": lambda data: ("Content-Encoding: gzip", gzip.compress(data)),
    "inside its gzip data": lambda data: ("Content-Encoding: gzip", _half(gzip.compress(data))),
    "inside its deflate data": lambda data: ("Content-Encoding: deflate", _half(zlib.compress(data))),
}

_RECORD = {"id": "mock01", "title": "x" * 300}
_LINES = "data: one\n\n" * 40

_KINDS = {
    "a JSON answer": ("application/json", json.dumps(_RECORD), {"kind": "json"}, _RECORD),
    "an event stream": (_EVENTS, _LINES, {"kind": "json"}, {"$body": _LINES}),
    "a declared text": ("text/csv", _LINES, {"kind": "raw", "media": "text/csv"}, {"$body": _LINES}),
}


# A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
@pytest.mark.parametrize("transport", _transports())
class TestTheMethodOfADirectRequest:

    METHODS = ["HEAD", "OPTIONS", "PURGE"]

    def _asked(self, transport, method):
        server = socket.create_server(("127.0.0.1", 0))

        def serve():
            try:
                sock = server.accept()[0]
            except OSError:
                return
            heard = sock.recv(65536).split(b" ")[0]
            sock.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n"
                         b"X-Asked: " + heard + b"\r\nConnection: close\r\n\r\n" +
                         (b"" if b"HEAD" == heard else b'{"id":"e1"}'))
            sock.close()

        threading.Thread(target=serve, daemon=True).start()
        try:
            return ProjectNameSDK(at_path({
                "base": "http://127.0.0.1:%d" % server.getsockname()[1], "auth": {"active": False},
                "allow": {"method": self.METHODS}, "feature": {
                    "retry": {"active": False}, "cache": {"active": False}}, **transport,
            })).direct({"path": "a", "method": method})
        finally:
            server.close()

    @pytest.mark.parametrize("method", METHODS)
    def test_goes_out_as_it_is(self, transport, method):
        res = self._asked(transport, method)
        assert (res["ok"], res["status"], res["headers"]["x-asked"], res["data"]) == (
            True, 200, method, None if "HEAD" == method else {"id": "e1"})

    def test_the_client_does_not_allow_is_refused_by_the_names_it_does(self, transport):
        res = self._asked(transport, "TRACE")
        assert (res["ok"], res["err"].code) == (False, "spec_method_allow")
        assert '"HEAD,OPTIONS,PURGE"' in str(res["err"])


# A connection that ends in the middle of an answer.
@pytest.mark.parametrize("transport", _transports())
class TestAnAnswerThatBreaksOff:

    @pytest.mark.parametrize("form", _ENDS)
    @pytest.mark.parametrize("kind", _KINDS)
    def test_is_an_error(self, transport, kind, form):
        ctype, text, response, body = _KINDS[kind]
        end, data = _ENDS[form](text.encode("utf-8"))
        # requests does not say that a gzip or deflate body stopped early.
        if transport and form.startswith("inside its"):
            pytest.skip("requests reads it as if it were whole")
        server = socket.create_server(("127.0.0.1", 0))
        base = "http://127.0.0.1:%d" % server.getsockname()[1]

        def serve():
            try:
                while True:
                    sock = server.accept()[0]
                    sock.recv(65536)
                    sock.sendall(("HTTP/1.1 200 OK\r\nContent-Type: %s\r\n%s\r\nConnection: close\r\n\r\n" %
                                  (ctype, end)).encode("ascii") + data)
                    sock.close()
            except OSError:
                pass

        threading.Thread(target=serve, daemon=True).start()
        try:
            client = ProjectNameSDK(at_path({
                "base": base, "auth": {"active": False}, "feature": {
                    "retry": {"active": False}, "cache": {"active": False}}, **transport}))
            utility = client._utility
            ctx = _ctx(client)
            # Only an SDK with an operation that answers a text carries its reader.
            if "raw" == response["kind"] and "raw" not in (getattr(utility, "codec", None) or {}):
                pytest.skip("no declared text in this SDK")
            ctx.point = {"response": response}
            ctx.spec = _full_spec()
            ctx.spec.base = base
            fetched, failed = utility.make_request(ctx)
            if failed is None:
                _, failed = utility.make_response(ctx)
            result = ctx.result
            if form.startswith("at "):
                assert (failed, result.ok, result.err, result.body) == (None, True, None, body)
                return
            assert (failed, result.ok, result.err is None) == (None, False, False)
            if "raw" == response["kind"]:
                assert result.err.code == "response_body_read"
                assert result.err.__cause__ is not None
            res = client.direct({"path": "a"})
            assert (res["ok"], res["err"] is None) == (False, False)
        finally:
            server.close()

    def test_once_its_call_is_cancelled_is_a_cancelled_call(self, transport):
        signal = threading.Event()

        class Body:
            def read(self, _size=-1):
                signal.set()
                raise OSError("the connection is gone")

        client = _client()
        ctx = _ctx(client, ctrl={"signal": signal})
        response = ProjectNameResponse({"status": 200, "headers": {"content-type": "text/csv"}, "body": Body()})
        with pytest.raises(ProjectNameError) as refused:
            read_text(ctx, response)
        assert refused.value.code == "request_aborted"


# A server that answers with an event stream where the model gives JSON: its
# text is the record.
@pytest.mark.parametrize("transport", _transports())
class TestEventStream:

    class _Server:
        def __init__(self, status, ctype, text, parts=1, length=None):
            self.sent = 0
            outer = self

            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    self.do_POST()

                def do_POST(self):
                    self.rfile.read(int(self.headers.get("Content-Length") or 0))
                    self.send_response(status)
                    self.send_header("Content-Type", ctype)
                    if length is not None:
                        self.send_header("Content-Length", str(length))
                    self.end_headers()
                    try:
                        for _ in range(parts):
                            self.wfile.write(text.encode("utf-8"))
                            outer.sent += 1
                    except OSError:
                        pass

                def log_message(self, *_args):
                    pass

            self._http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            self.base = "http://127.0.0.1:%d" % self._http.server_port

        def __enter__(self):
            threading.Thread(target=self._http.serve_forever, args=(0.01,), daemon=True).start()
            return self

        def __exit__(self, *_exc):
            self._http.shutdown()
            self._http.server_close()

    def _ran(self, transport, opname, server, options=None):
        client = ProjectNameSDK(at_path({**transport, "base": server.base, **(options or {})}))
        utility = client._utility
        ctx = _ctx(client, opname=opname)
        ctx.point = {
            "response": {"kind": "json", "media": "application/json"},
            "transform": {"res": "`body.item`"},
        }
        with server:
            ctx.spec = ProjectNameSpec({
                "base": server.base, "path": "thing", "method": "POST", "headers": {}, "step": "s"})
            for step in (utility.make_request, utility.make_response, utility.make_result):
                _, err = step(ctx)
                assert err is None
        return ctx

    def test_its_text_is_the_record_which_no_response_transform_reads(self, transport):
        for opname in ("load", "create", "update", "patch", "remove"):
            result = self._ran(transport, opname, self._Server(200, _EVENTS, _TEXT)).result
            assert (result.err, result.ok, result.text) == (None, True, _TEXT)
            assert result.resdata == {"$body": _TEXT}

    def test_its_type_counts_in_any_case_and_with_parameters(self, transport):
        for ctype in (_EVENTS + "; charset=utf-8", "TEXT/Event-Stream", _EVENTS + ";x=y"):
            result = self._ran(transport, "create", self._Server(200, ctype, _TEXT)).result
            assert result.resdata == {"$body": _TEXT}

    def test_an_empty_one_is_an_empty_text_and_a_204_has_none(self, transport):
        result = self._ran(transport, "load", self._Server(200, _EVENTS, "")).result
        assert (result.ok, result.resdata) == (True, {"$body": ""})
        result = self._ran(transport, "load", self._Server(204, _EVENTS, "")).result
        assert (result.ok, result.resdata) == (True, None)

    # A server may send plain JSON under this type, which has always given its record.
    def test_a_body_that_is_one_json_value_is_its_record_not_a_text(self, transport):
        server = self._Server(200, _EVENTS, '{"item": {"id": "e1"}}')
        assert self._ran(transport, "load", server).result.resdata == {"id": "e1"}

    def test_a_list_another_type_and_a_failed_status_keep_their_errors(self, transport):
        for opname, status, ctype, code in (
                ("list", 200, _EVENTS, "response_content_type"),
                ("load", 200, "text/html", "response_content_type"),
                ("load", 200, "text/plain", "response_content_type"),
                ("load", 401, _EVENTS, "request_status")):
            result = self._ran(transport, opname, self._Server(status, ctype, _TEXT)).result
            assert result.ok is False
            assert result.err.code == code
            assert "body: event: ping" in str(result.err)

    # The long one ends far past what the sockets hold.
    def test_it_is_held_to_limit_buffer_and_a_long_one_is_let_go(self, transport):
        options = {"limit": {"buffer": 64}}
        result = self._ran(transport, "load", self._Server(200, _EVENTS, "x" * 64), options).result
        assert result.resdata == {"$body": "x" * 64}
        server = self._Server(200, _EVENTS, _TEXT * 1024, 1024)
        result = self._ran(transport, "load", server, options).result
        assert result.err.code == "response_too_large"
        assert server.sent < 1024

    def test_one_cut_short_is_an_error_not_a_shorter_text(self, transport):
        result = self._ran(transport, "load", self._Server(200, _EVENTS, _TEXT, length=500)).result
        assert result.ok is False
        assert re.search("IncompleteRead|before its declared length", str(result.err))

    def test_a_cleaned_copy_masks_a_secret_in_it_and_calls_it_no_file(self, transport):
        secret = "PIPELINE-STREAM-a1b2c3d4e5f6"
        ctx = self._ran(transport, "load", self._Server(200, _EVENTS, "data: " + secret + "\n\n"),
                        {"clean": {"values": [secret], "mask": "[redacted]"}})
        assert json.dumps(ctx.utility.clean(ctx, ctx.result.body)) == \
            json.dumps({"$body": "data: [redacted]\n\n"})

    def test_direct_answers_its_text_as_the_data(self, transport):
        def direct(status, ctype, text):
            with self._Server(status, ctype, text) as server:
                client = ProjectNameSDK(at_path({**transport, "base": server.base}))
                return client.direct({"method": "POST", "path": "thing", "body": {"stream": True}})

        for text in (_TEXT, ""):
            res = direct(200, _EVENTS + "; charset=utf-8", text)
            assert (res["ok"], res["data"], res["text"], res.get("err")) == (True, text, text, None)
        assert direct(200, _EVENTS, '{"id": "e1"}')["data"] == {"id": "e1"}
        for status, ctype, code in ((200, "text/html", "response_content_type"),
                                    (401, _EVENTS, "request_status")):
            res = direct(status, ctype, _TEXT)
            assert (res["ok"], res["err"].code, res["err"].status) == (False, code, status)

    def test_a_failed_graphql_request_gives_the_code_of_the_kind_its_server_names(self, transport):
        for first, code, missing in (
                ({"type": "NOT_FOUND", "message": "No such thing"}, "request_notfound", True),
                ({"extensions": {"code": "THROTTLED"}, "message": "Too fast"}, "request_ratelimit", False),
                ({"message": "No kind"}, "request_graphql", False)):
            answer = json.dumps({"data": None, "errors": [first]})
            with self._Server(200, "application/json", answer) as server:
                res = ProjectNameSDK(at_path({**transport, "base": server.base})).graphql("query { a }")
            err = res["err"]
            assert (res["ok"], err.code, err.status, err.not_found, str(err)) == \
                (False, code, 200, missing, "ProjectNameSDK: graphql: " + str(first["message"]))


# Spaced, so that no copy of the body is this text again.
_RECORD_TEXT = '{ "items": { "id": "item0", "b": [1, { "x": null }], "a": 2.5 } }'
_RECORD = json.loads(_RECORD_TEXT)["items"]
_PATHS = {"req": "`reqdata`", "res": "`body.items`"}
_SINGLE = {"load": "GET", "create": "POST", "update": "PUT", "patch": "PATCH", "remove": "DELETE"}


# A client whose every operation takes the test's transform and answer. Its
# hooks are the test's alone, so that no feature of the project takes a part.
class _Driven:
    def __init__(self, monkeypatch, transform, options=None):
        self.sent, self.asked, self.hooks, self.transforms, self.ctx = [], None, {}, 0, None
        self._transform = transform
        feature = {"retry": {"active": False}, "cache": {"active": False}}
        given = {"base": "http://h", "auth": {"active": False}, "system": {"fetch": self._fetch}, **(options or {})}
        self.client = ProjectNameSDK(at_path({**given, "feature": {**feature, **given.get("feature", {})}}))
        self.client.get_root_ctx().utility.feature_hook = self._hook
        shape = vs.transform

        def counted(*args):
            self.transforms += 1
            return shape(*args)
        monkeypatch.setattr(vs, "transform", counted)

    def _fetch(self, url, fetchdef):
        self.sent.append(fetchdef.get("body"))
        self.asked = url, fetchdef
        return {"status": 200, "statusText": "OK", "headers": {}, "body": _RECORD_TEXT,
                "json": lambda: json.loads(_RECORD_TEXT)}, None

    def _hook(self, ctx, name):
        if "PrePoint" == name:
            self.ctx = ctx
            ctx.out["point"] = {"method": _SINGLE[ctx.op.name], "parts": ["a"], "params": [], "args": {},
                                "transform": self._transform}
        if name in self.hooks:
            self.hooks[name](ctx)

    def run(self, op, *args):
        ent = TestListedRecords._entity(self.client, op)
        getattr(ent, op)(*args)
        return ent


class TestTransformThatIsOnePath:

    @pytest.mark.parametrize("op", _SINGLE)
    def test_an_entity_holds_the_value_itself_and_hands_out_copies(self, monkeypatch, op):
        sdk = _Driven(monkeypatch, _PATHS)
        ent = sdk.run(op, {})
        assert _RECORD == sdk.ctx.result.resdata
        assert ent._data is sdk.ctx.result.body["items"], "the record was copied"
        given = ent.data_get()
        given["id"] = given["b"][1]["x"] = "changed"
        assert _RECORD == ent.data_get(), "a change to what data_get gave reached the entity"
        assert 0 == sdk.transforms

    @pytest.mark.parametrize("res, want", [
        ("`body.nope`", None), ("`body.items.b.1.x`", None), ("`body.items.id`", "item0"),
        ({"id": "`body.items.id`", "none": "`body.nope`"}, {"id": "item0"})])
    def test_a_path_that_leads_nowhere_gives_nothing_and_a_map_is_shaped(self, monkeypatch, res, want):
        sdk = _Driven(monkeypatch, {"req": "`reqdata`", "res": res})
        sdk.run("load")
        assert want == sdk.ctx.result.resdata
        assert (0 < sdk.transforms) is isinstance(res, dict)

    @pytest.mark.parametrize("op", ["create", "update", "patch"])
    def test_a_body_is_a_copy_of_the_callers_data_which_a_hook_may_write_into(self, monkeypatch, op):
        def make():
            return {"name": "n", "list": [{"n": 1.5}], "none": None}

        def hook(ctx):
            ctx.spec.body["name"] = ctx.spec.body["list"][0]["n"] = "hook"
        sdk, data = _Driven(monkeypatch, _PATHS), make()
        sdk.run(op, data)
        sdk.hooks["PreRequest"] = hook
        sdk.run(op, data)
        assert ['{"name":"n","list":[{"n":1.5}],"none":null}',
                '{"name":"hook","list":[{"n":"hook"}],"none":null}'] == sdk.sent
        assert make() == data, "a hook changed the data of the caller"
        assert 0 == sdk.transforms

    @pytest.mark.parametrize("active", [True, False])
    def test_an_explain_record_holds_data_of_its_own_with_clean_off_too(self, monkeypatch, active):
        ctrl = {"explain": {}}
        ent = _Driven(monkeypatch, _PATHS, {"clean": {"active": active}}).run("load", None, ctrl)
        result = ctrl["explain"]["result"]
        held = result if isinstance(result, dict) else vars(result)
        for data in (held["resdata"], held["body"]["items"]):
            assert _RECORD == data
            data["id"] = data["b"][1]["x"] = "changed"
        assert _RECORD == ent.data_get(), "a change to the record reached the entity"

    @pytest.mark.parametrize("transport", _transports())
    @pytest.mark.parametrize("wrapped", ["", "cache", "timeout"])
    def test_an_answer_is_parsed_once_from_the_server_as_a_miss_and_as_a_hit(
            self, monkeypatch, transport, wrapped):
        if wrapped not in ("", *shared_config()["feature"]):
            pytest.skip("no " + wrapped + " in this SDK")
        cached = "" != wrapped and "cache" in shared_config()["feature"]
        texts, loads = [], json.loads
        monkeypatch.setattr(json, "loads", lambda text, *a, **kw: texts.append(text) or loads(text, *a, **kw))
        with TestEventStream._Server(200, "application/json", _RECORD_TEXT) as server:
            sdk = _Driven(monkeypatch, _PATHS, {
                "base": server.base, "system": {"fetch": None}, **transport,
                "feature": {"cache": {"active": cached, "ttl": 10000},
                            "timeout": {"active": "timeout" == wrapped}}})
            for read in (lambda: sdk.client.direct({"path": "b"})["data"]["items"], lambda: sdk.run("load")._data):
                for _ in range(3):
                    del texts[:]
                    record = read()
                    assert 1 == texts.count(_RECORD_TEXT)
                    assert _RECORD == record, "a change made to an answer before it is here"
                    record["id"] = record["b"][1]["x"] = "changed"
        assert (2 if cached else 6) == server.sent


class TestAValueThatHoldsItself:

    @staticmethod
    def _ring():
        ring = {"list": [1]}
        ring["self"] = ring
        return ring

    @staticmethod
    def _nested(levels):
        val = "end"
        for _ in range(levels):
            val = {"in": val}
        return val

    @classmethod
    def _levels(cls, val):
        return 1 + cls._levels(val["in"]) if isinstance(val, dict) else 0

    @staticmethod
    def _entities(client, arg):
        """Every entity the client makes of one argument."""
        made = [getattr(client, attr)(arg) for attr in dir(client) if attr[:1].isupper()]
        return [ent for ent in made if hasattr(ent, "match_get")]

    @staticmethod
    def _no_text(at):
        return "request_param_encode", f'the value of "{at}.self" has no text (a circular reference)'

    @staticmethod
    def _no_form(at):
        return "request_body_encode", f'the value of "{at}" has no JSON form (a circular reference)'

    @staticmethod
    def _circular(path):
        return "options_invalid", shared_config()["main"]["name"] + ": the " + path + \
            ".self option is a circular reference"

    @staticmethod
    def _refused(run, *args):
        with pytest.raises(ProjectNameError) as raised:
            run(*args)
        return TestWhatACallPasses._refusal(raised.value) if "the value of " in str(raised.value) else \
            (raised.value.code, str(raised.value))

    @staticmethod
    def _by_id(monkeypatch):
        sdk = _Driven(monkeypatch, _PATHS)
        sdk.hooks["PrePoint"] = lambda ctx: ctx.out["point"].update(
            parts=["a", "{id}"], args={"params": [{"name": "id", "orig": "id"}]})
        return sdk

    def test_an_entity_keeps_it(self):
        client, given = _client(), self._ring()
        ent = TestListedRecords._entity(client)
        for put, get in ((ent.data_set, ent.data_get), (ent.match_set, ent.match_get)):
            put(given)
            handed = get()
            given["late"] = handed["mine"] = True
            again = get()
            del given["late"]
            assert handed["self"] is handed and again["self"] is again
            assert ["list", "self"] == list(again)
        for ent in self._entities(client, given):
            held = ent.match_get()
            assert held["self"] is held, ent.get_name()

    @pytest.mark.parametrize("op", _SINGLE)
    def test_a_call_that_would_send_it_is_refused_by_name(self, monkeypatch, op):
        sdk = self._by_id(monkeypatch)
        given = self._no_form("more.self") if op in ("create", "update", "patch") else self._no_text("more")
        for want, args in (
            (given, [{"id": "i1", "more": self._ring()}]), (self._no_text("id"), [{"id": self._ring()}]),
            (self._no_text("x-a"), [{"id": "i1"}, {"headers": {"x-a": self._ring()}}]),
        ):
            assert want == self._refused(sdk.run, op, *args)
        for put in ("data_set", "match_set"):
            ent = TestListedRecords._entity(sdk.client, op)
            getattr(ent, put)({"id": self._ring()})
            assert self._no_text("id") == self._refused(getattr(ent, op), {}), put
        assert [] == sdk.sent

    @pytest.mark.parametrize("op", _SINGLE)
    def test_a_call_that_does_not_send_it_succeeds(self, monkeypatch, op):
        sdk = self._by_id(monkeypatch)
        ent = TestListedRecords._entity(sdk.client, op)
        ent.data_set(self._ring())
        ent.match_set(self._ring())
        getattr(ent, op)({"id": "i1"})
        assert 1 == len(sdk.sent)

    @pytest.mark.parametrize("op", _SINGLE)
    def test_what_is_written_of_it_ends(self, monkeypatch, op):
        sdk, linked = self._by_id(monkeypatch), TestWhatACallPasses._linked
        ent = TestListedRecords._entity(sdk.client, op)
        explain = {"mine": self._ring(), "all": linked()}
        with pytest.raises(ProjectNameError) as raised:
            getattr(ent, op)({"id": "i1", "more": linked()}, {"explain": explain})
        ent.data_set(self._ring())
        written = {"error": raised.value.to_json(), "explain": explain, "context": sdk.ctx.to_json(),
                   "entity": ent.to_json()}
        for name, val in written.items():
            assert "circular" in json.dumps(val, default=str), name

    def test_a_raw_request_that_would_send_it_is_refused_by_name(self, monkeypatch):
        sdk = _Driven(monkeypatch, _PATHS)
        for want, args in (
            (self._no_form("self"), {"method": "POST", "body": self._ring()}),
            (self._no_text("q"), {"query": {"q": self._ring()}}),
            (self._no_text("v"), {"path": "x/{v}", "params": {"v": self._ring()}}),
            (self._no_text("h"), {"headers": {"h": self._ring()}}),
            (self._no_text("h"), {"ctrl": {"headers": {"h": self._ring()}}}),
        ):
            args = {"path": "x", **args}
            assert want == TestWhatACallPasses._refusal(sdk.client.direct(args)["err"])
            assert want == self._refused(sdk.client.prepare, args)
        refused = sdk.client.graphql("query($v: V) { a(v: $v) }", {"v": self._ring()})["err"]
        assert self._no_form("variables.v.self") == TestWhatACallPasses._refusal(refused)
        assert [] == sdk.sent

    def test_an_option_is_refused_by_name(self):
        feature = OPTION["feature"]["path"]
        for at, path, val in (
            *((entry["path"], entry["path"], self._ring()) for entry in OPTION.values()),
            (feature + ".mine.held", feature, {"mine": {"held": self._ring()}}),
            (feature + ".0.held", feature, [{"name": "mine", "held": self._ring()}]),
        ):
            opts = {}
            place(opts, path, val)
            assert self._circular(at) == self._refused(ProjectNameSDK, opts)

    def test_a_seed_is_refused_by_name(self):
        seed = {"entity": {"thing": {"a": self._ring()}}}
        assert self._circular(feature_path("test", "entity") + ".thing.a") == self._refused(ProjectNameSDK.test, seed)

    def test_200_levels_work_everywhere(self, monkeypatch):
        given = {"id": "i1", "deep": self._nested(200)}
        ProjectNameSDK.test({"entity": {"thing": {"a": given}}})
        sdk = _Driven(monkeypatch, _PATHS)
        for ent in self._entities(sdk.client, given):
            assert 200 == self._levels(ent.match_get()["deep"]), ent.get_name()
            ent.match_set(given)
            ent.data_set(given)
            assert [200, 200] == [self._levels(held["deep"]) for held in (ent.match_get(), ent.data_get())]
        sdk.run("create", given)
        assert 200 == sdk.sent[0].count('{"in":')


class TestFeatureOrder:
    # options["feature"] accepts an ordered LIST (developer
    # add-order) or a map (defaults test-first); make_options records the
    # resolved order in the option table.

    # The config declares each feature named here, and the server the options
    # name: make_options refuses any other. The order is of the active ones, as
    # the constructor reads it: an option filled in names its feature too.
    def _resolve(self, feature):
        client = _client()
        options = at_path({"feature": feature})
        ctx = client._utility.make_context({
            "client": client,
            "utility": client._utility,
            "options": options,
            "config": {"options": {},
                       "servers": [{"name": walk(options, path_of("server.name")),
                                    "url": "https://order.example.test"}],
                       "feature": {"cache": {}, "metrics": {}, "retry": {}, "test": {}}},
        }, None)
        client._utility.make_options(ctx)
        return ",".join(name for name in option(ctx, DERIVED["featureorder"])
                        if feature_option(ctx, name, "active") is True)

    def test_map_form_is_test_first(self):
        assert self._resolve(
            {"metrics": {"active": True}, "test": {"active": True}}) == "test,metrics"

    def test_list_form_preserves_order(self):
        assert self._resolve(
            [{"name": "metrics", "active": True},
             {"name": "test", "active": True}]) == "metrics,test"

    def test_map_form_no_test_deterministic(self):
        assert self._resolve(
            {"retry": {"active": True}, "cache": {"active": True}}) == "cache,retry"
