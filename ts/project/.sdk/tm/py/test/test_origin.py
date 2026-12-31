# The API's origins are the client's base, the servers a point declares, for
# that point, the origins a link declares, for that link, and, without a base,
# the URL a direct() call was given. A request to any other origin is built
# bare and sent bare. The second listener records every request it is sent;
# 127.0.0.1 and localhost differ as hosts, so as origins.

import importlib.util
import io
import json
import os
import re
import threading
from email.message import Message
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import MappingProxyType
from urllib.parse import quote

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.utility.fetcher import bare_request, fetcher_util
from projectname_sdk.utility.option import DERIVED, OPTION
from projectname_sdk.utility.origin import (
    api_origin, bare_guard, is_bare, mark_bare, server_url, trust_holds)
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from test.feature_harness import make_response
from test.runner import RAW, UNRAW, at_home, at_path, credential, keyed, path_of, scheme_of, signed


KEY = "APIKEY-canary-k4f8w2"
BEARER = "BEARER-canary-b7d2x5"
REFRESH = "REFRESH-canary-r3n6y8"
REFRESHED = "REFRESHED-canary-t9q1z4"
OPT = "OPTION-canary-o5h3j7"
COOKIE = "COOKIE-canary-c2m8l6"
HSECRET = "HMAC-secret-s6v4p9"
STATED = "STATED-canary-l1k5m3"
CAPSIG = "CAPSIG-p9o8i7u6y5"
CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
CAPTOKEN = "captok-7"

# As a store signs a download, plain values beside the secret ones.
SIGNED_LINK = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=" + quote(CAPKEY, safe="") + \
    "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" + CAPTOKEN + \
    "&X-Amz-Signature=" + CAPSIG + "&response-content-type=application%2Foctet-stream" + \
    "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

CREDENTIAL_NAMES = ["authorization", "cookie", "x-api-key", "x-hmac"]

# PayConex's format, signing into a header of its own.
HMAC_SCHEME = {
    "name": "hmac", "kind": "hmac",
    "slot": {"id": "key.id", "secret": "key.secret"},
    "credential": ["key.id", "key.secret"],
    "hmac": {
        "header": "x-hmac",
        "value": ['Hmac id="', "id", '", nonce="', "nonce", '", timestamp="', "timestamp",
                  '", response="', "signature", '"'],
        "sign": ["", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n",
                 "bodyhash", ""],
        "digest": "sha256", "decode": "utf8", "output": "hex",
        "body": {"digest": "sha256", "output": "hex"},
        "nonce": {"bytes": 32, "output": "hex"},
        "time": "unix", "path": "path",
    },
}

# The scheme a refreshed token goes to, beside the one that signs.
BEARER_TOKEN = {
    "name": "bearer", "kind": "bearer",
    "slot": {"token": "token"},
    "credential": ["token"],
    "auth": {"in": "header", "name": "Authorization", "prefix": "Bearer"},
}

NOAUTH = "auth" not in at_home(shared_config().get("options") or {})

NOREQUESTS = importlib.util.find_spec("requests") is None

TRANSPORTS = [None, pytest.param("requests", marks=pytest.mark.skipif(
    NOREQUESTS, reason="the requests package is not installed"))]


def scheme_set(*schemes):
    return {"name": "+".join(s["name"] for s in schemes), "scheme": list(schemes),
            "option": [], "credential": []}


def without(name):
    features = shared_config().get("feature") or {}
    return None if name in features else "this SDK was generated without the " + name + " feature"


class World:
    def __init__(self):
        self.lock = threading.Lock()
        self.arrivals = []
        self.signatures = []
        self.tokens = 0
        self.guarded = 0
        # Where the API sends any request no route of its own answers.
        self.move = ""
        self.servers = [self._serve("api"), self._serve("other")]
        self.api = "http://127.0.0.1:%d" % self.servers[0].server_port
        self.declared = "http://127.0.0.1:%d" % self.servers[1].server_port
        self.otherhost = "http://localhost:%d" % self.servers[1].server_port

    def _serve(self, where):
        world = self

        class Handler(BaseHTTPRequestHandler):
            def _any(self):
                headers = {}
                for name, value in self.headers.items():
                    name = name.lower()
                    headers[name] = headers[name] + ", " + value if name in headers else value
                body = _read_body(self).decode("utf-8", errors="replace")
                with world.lock:
                    world.arrivals.append({
                        "where": where, "origin": "http://" + self.headers["host"],
                        "method": self.command, "url": self.path, "headers": headers, "body": body})
                    if "api" == where and "x-hmac" in headers:
                        world.signatures.append(headers["x-hmac"])
                    status, out, text = world.route(where, self.path, headers)
                data = text.encode("utf-8")
                self.send_response(status)
                for name, value in out.items():
                    self.send_header(name, value)
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                if "HEAD" != self.command:
                    self.wfile.write(data)

            do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = _any

            def log_message(self, *_args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02},
                         daemon=True).start()
        return server

    def route(self, where, full, headers):
        url = full.split("?")[0]
        json_type = {"content-type": "application/json"}
        if "api" == where:
            if "/token" == url:
                self.tokens += 1
                return 200, json_type, '{"access_token":"' + REFRESHED + '"}'
            if "/guarded" == url:
                # The token a client holds before its first call there is spent.
                self.guarded += 1
                if 1 < self.guarded and holds(full, headers, REFRESHED):
                    return 200, json_type, '{"ok":true}'
                return 403, json_type, "{}"
            if "/up" == url:
                return 307, {"location": self.declared + "/landed"}, ""
            if "/up-other" == url:
                return 307, {"location": self.otherhost + "/landed"}, ""
            if "/away-back" == url:
                return 307, {"location": self.otherhost + "/back"}, ""
            if "/signed" == url:
                return 302, {"location": self.otherhost + SIGNED_LINK}, ""
            if "/created" == url:
                return 201, dict(json_type, location=self.otherhost + SIGNED_LINK), '{"id":"c1"}'
            if url in ("/home", "/ok"):
                return 200, json_type, '{"ok":true}'
            if "" != self.move:
                return 307, {"location": self.move}, ""
            return 200, json_type, '{"ok":true}'
        if url in ("/denied", "/unauthorized"):
            return 403 if "/denied" == url else 401, json_type, "{}"
        if "/hop" == url:
            return 302, {"location": self.otherhost + "/landed"}, ""
        if "/hop-same" == url:
            return 302, {"location": "/landed"}, ""
        if "/back" == url:
            return 307, {"location": self.api + "/home"}, ""
        return 200, dict(json_type, **{"x-cost": "5"}), '{"id":"landed","title":"Landed"}'

    def reset(self):
        with self.lock:
            self.arrivals = []
            self.tokens = 0

    def all(self):
        with self.lock:
            return list(self.arrivals)

    def at(self, where):
        return [a for a in self.all() if where == a["where"]]

    def refreshed(self):
        with self.lock:
            return self.tokens

    # Every canary a request to another origin must not carry, wherever it hides.
    def leaked(self, arrival):
        with self.lock:
            canaries = [KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET] + self.signatures
        text = arrival["url"] + " " + repr(arrival["headers"]) + " " + arrival["body"]
        return [c for c in canaries if c in text] + \
            [name for name in CREDENTIAL_NAMES if name in arrival["headers"]]

    def close(self):
        for server in self.servers:
            server.shutdown()
            server.server_close()


# Wherever the config places the credential: a header, the query or the cookie.
def holds(full, headers, value):
    return value in full or any(value in one for one in headers.values())


def _read_body(handler):
    if "chunked" == (handler.headers.get("transfer-encoding") or "").lower():
        out = b""
        while True:
            size = int(handler.rfile.readline().split(b";")[0].strip() or b"0", 16)
            if 0 == size:
                while handler.rfile.readline() not in (b"\r\n", b"\n", b""):
                    pass
                return out
            out += handler.rfile.read(size)
            handler.rfile.readline()
    length = int(handler.headers.get("content-length") or 0)
    return handler.rfile.read(length) if length else b""


@pytest.fixture
def world():
    w = World()
    yield w
    w.close()


class Stack:
    def __init__(self, client, utility, rootctx):
        self.client = client
        self.utility = utility
        self.rootctx = rootctx

    def ctx(self, point=None):
        return self.utility.make_context({"point": point}, self.rootctx)

    def feature(self, name):
        return next(f for f in self.client.features if name == f.get_name())

    def signed(self):
        return (getattr(self.client, "_hmac", None) or {}).get("signed", 0)

    def cost_source(self):
        return ((getattr(self.client, "_cost", None) or {}).get("last") or {}).get("source")


# A client as the generated constructor leaves it: the option table, the clean
# registry, the check of a bare request in front of the transport, and the
# features' wrappers over it, in the order given. The constructor is given
# each feature on; its options go to the init below, as a project's model
# would give them.
def stack(world, features=(), send=None, wrap=None, transport=None, over=None,
          set=None, testmode=False):
    fmap = {}
    given = {}
    for name, fopts in features:
        reason = without(name)
        if reason is not None:
            pytest.skip(reason)
        fmap[name] = {"active": True}
        given[name] = dict({"active": True}, **(fopts or {}))
    # Auth is off where no feature supplies the credential, which this SDK may
    # require, and on in the table the features read.
    options = {
        "base": world.api,
        "headers": {"x-opt": OPT, "cookie": "origin-probe=" + COOKIE},
        "feature": fmap,
        "auth": {"active": "secrets" in fmap},
    }
    if "requests" == transport:
        from projectname_sdk.utility.requests_fetch import requests_fetch
        options["system"] = {"fetch": requests_fetch}
    options.update(over or {})
    client = ProjectNameSDK(at_path(signed(options)))
    utility = client.get_utility()
    utility.fetcher = bare_guard(fetcher_util if send is None else send)
    table = list(client.get_root_ctx().optable)
    table[DERIVED["set"]["slot"]] = scheme_set(HMAC_SCHEME) if set is None else set
    table[DERIVED["testmode"]["slot"]] = testmode
    table[OPTION["auth.active"]["slot"]] = True
    table[DERIVED["server"]["slot"]] = {
        "base": True, "variable": ((over or {}).get("server") or {}).get("variable")}
    table[OPTION["key.id"]["slot"]] = KEY
    table[OPTION["key.secret"]["slot"]] = HSECRET
    rootctx = utility.make_context({"client": client, "utility": utility, "optable": table},
                                   client.get_root_ctx())
    for value in [KEY, HSECRET, "origin-probe=" + COOKIE]:
        utility.clean_add(rootctx, value)
    for name, _ in features:
        for made in client.features:
            if name == made.get_name():
                made.init(rootctx, given[name])
    if wrap is not None:
        utility.fetcher = wrap(utility.fetcher)
    return Stack(client, utility, rootctx)


# What the pipeline gives an API request before the transport.
def api_headers():
    return {"authorization": "Bearer " + BEARER, "x-api-key": KEY, "x-opt": OPT,
            "cookie": "origin-probe=" + COOKIE}


def stated_headers():
    return {"content-type": "application/octet-stream", "range": "bytes=0-9"}


def status(res):
    return res.get("status") if isinstance(res, dict) else None


# An answer that prices itself, from no origin.
def priced():
    return make_response(200, {}, {"content-type": "application/json", "x-cost": "5"})


def skip_without_auth():
    if NOAUTH:
        pytest.skip("this SDK's config declares no auth, so its secrets feature refreshes no token")


def refused(label, err, name, *values):
    assert "binary_link_refused" == getattr(err, "code", None), label + ": not refused: " + repr(err)
    assert name in str(err), label + ": the refusal does not name " + name + ": " + str(err)
    for value in values:
        assert value not in str(err), label + ": the refusal names a value: " + str(err)


# --- apiOrigin ------------------------------------------------------------------

def test_api_origin_base(world):
    s = stack(world, over={"base": "https://api.example.test/v1"})
    ctx = s.ctx()
    for url in ["https://api.example.test/v2/x", "https://API.example.test",
                "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d"]:
        assert api_origin(ctx, url) is True, url
    for url in ["http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
                "https://upload.example.test/v1/x", "https://example.test/v1",
                "https://api.example.test.evil.test/v1", "https://user:pw@api.example.test.evil.test/",
                "//api.example.test/x", "/v1/x", "v1/x", "", "not a url", "file:///etc/passwd",
                "http://[::1", "https://api.example.test:99999/x", None, 42]:
        assert api_origin(ctx, url) is False, repr(url)


def test_api_origin_server(world):
    s = stack(world, over={"base": "https://api.example.test"})
    point = {"servers": [{"url": "https://upload.example.test/api/2.0"},
                         {"url": "https://{region}.example.test"}]}
    assert api_origin(s.ctx(point), "https://upload.example.test/x") is True
    assert api_origin(s.ctx({}), "https://upload.example.test/x") is False
    assert api_origin(s.ctx(), "https://upload.example.test/x") is False
    assert api_origin(s.ctx(point), "http://upload.example.test/x") is False
    assert api_origin(s.ctx(point), "https://{region}.example.test/x") is False


def test_api_origin_link(world):
    s = stack(world, over={"base": "https://api.example.test"})
    link = {"origins": ["https://files.example.test"]}
    assert api_origin(s.ctx(), "https://files.example.test/f/1", link) is True
    assert api_origin(s.ctx(), "https://files.example.test/f/1") is False
    assert api_origin(s.ctx(), "https://files.example.test/f/1", {"origins": []}) is False
    assert api_origin(s.ctx(), "https://files.example.test:444/f/1", link) is False


def test_api_origin_no_base(world):
    s = stack(world, over={"base": ""})
    assert api_origin(s.ctx(), world.api + "/x") is False
    assert api_origin(s.ctx({"servers": [{"url": "/relative"}]}), world.api + "/x") is False


def test_api_origin_direct_without_base(world):
    bare = stack(world, over={"base": ""})
    ctx = bare.ctx()
    ctx.out["direct"] = {"path": world.otherhost + "/direct", "query": {}}
    assert api_origin(ctx, world.otherhost + "/elsewhere") is True
    assert api_origin(ctx, world.api + "/elsewhere") is False
    based = stack(world)
    bctx = based.ctx()
    bctx.out["direct"] = {"path": world.otherhost + "/direct", "query": {}}
    assert api_origin(bctx, world.otherhost + "/elsewhere") is False


def test_trust_holds(world):
    s = stack(world, over={"base": "https://api.example.test"})
    api, files, moved = ("https://api.example.test/x", "https://files.example.test/f",
                         "https://eu.example.test/x")
    bare = mark_bare(files, {"headers": {}})
    declared = {"servers": [{"url": "https://files.example.test"}]}
    for url, first, fetchdef, point, held in [
            (api, api, {}, None, True), (files, api, {}, None, False),
            ("http://api.example.test/x", api, {}, None, False),
            # A chain that comes back, and a server that the operation declares.
            (api, files, {}, None, True), (files, api, {}, declared, True),
            # A request that a feature sent elsewhere, credentials and all.
            (moved, moved, {}, None, True), (files, moved, {}, None, False),
            (files, files, bare, None, False), (api, files, bare, None, True)]:
        assert trust_holds(s.ctx(point), url, first, fetchdef) is held, (url, first, fetchdef, point)


# --- a server a point declares, as the client reaches it -------------------------

FILES_SERVER = {
    "url": "https://eu.files.example.test/v1",
    "template": "https://{region}.files.example.test/{version}",
    "variables": {"region": "eu", "version": "v1"},
}


def reached(s, server, url, *missing):
    assert server_url(s.ctx(), server) == {"url": url, "missing": list(missing)}, server


def variables(variable, **over):
    return dict({"server": {"variable": variable}}, **over)


def test_server_variables(world):
    plain = stack(world)
    reached(plain, FILES_SERVER, "https://eu.files.example.test/v1")
    given = stack(world, over=variables({"region": "us", "other": "x"}))
    reached(given, FILES_SERVER, "https://us.files.example.test/v1")
    # Without the template, only a variable the URL still names can be given.
    reached(given, {"url": FILES_SERVER["url"], "variables": FILES_SERVER["variables"]},
            "https://eu.files.example.test/v1")


def test_server_missing(world):
    open_server = {"url": "https://{tenant}.example.test", "variables": {}}
    reached(stack(world), open_server, "https://{tenant}.example.test", "tenant")
    reached(stack(world, testmode=True), open_server, "https://test-tenant.example.test")


def test_server_relative(world):
    s = stack(world, over={"base": "https://api.example.test/v2/"})
    reached(s, {"url": "/upload"}, "https://api.example.test/upload")
    reached(s, {"url": "upload"}, "https://api.example.test/v2/upload")
    reached(s, {"url": "/open?next=https://files.example.test/a"}, "https://api.example.test/open?next=https://files.example.test/a")
    bare = stack(world, over={"base": "https://api.example.test/v2"})
    reached(bare, {"url": "?version=2"}, "https://api.example.test/v2?version=2")


def test_server_origin_variable(world):
    lead = {"url": "https://files.example.test/files", "template": "{origin}/files",
            "variables": {"origin": "files.example.test"}}
    plain = stack(world)
    reached(plain, lead, "https://files.example.test/files")
    local = stack(world, over=variables({"origin": "http://localhost:9000"}))
    reached(local, lead, "http://localhost:9000/files")
    host = stack(world, over=variables({"host": "eu.example.test:8443"},
                                       base="https://api.example.test/v2/"))
    reached(host, {"url": "{host}/v1"}, "https://eu.example.test:8443/v1")
    path = stack(world, over=variables({"host": "/up"}, base="https://api.example.test/v2/"))
    reached(path, {"url": "{host}/v1"}, "https://api.example.test/up/v1")
    reached(plain, {"url": "{host}/v1"}, "{host}/v1", "host")


def test_server_hyphen_name(world):
    box = {"url": "https://upload.box.test/api/2.0", "template": "https://{box-upload-server}/api/2.0",
           "variables": {"box-upload-server": "upload.box.test"}}
    plain = stack(world)
    reached(plain, box, "https://upload.box.test/api/2.0")
    given = stack(world, over=variables({"box-upload-server": "eu.box.test"}))
    reached(given, box, "https://eu.box.test/api/2.0")
    reached(plain, {"url": "https://{tenant-id}.example.test"},
            "https://{tenant-id}.example.test", "tenant-id")


def test_server_as_filled(world):
    given = stack(world, over=variables({"region": "us"}, base="https://api.example.test"))
    point = {"servers": [FILES_SERVER]}
    assert api_origin(given.ctx(point), "https://us.files.example.test/f") is True
    assert api_origin(given.ctx(point), "https://eu.files.example.test/f") is False
    open_client = stack(world, over={"base": "https://api.example.test"})
    tenant = {"servers": [{"url": "https://{tenant}.example.test"}]}
    assert api_origin(open_client.ctx(tenant), "https://acme.example.test/f") is False


# --- a bare request -------------------------------------------------------------

def secured(world, statuses=(403,)):
    skip_without_auth()
    return stack(world, [
        ("hmac", None),
        ("secrets", {"exchange": {"active": True, "url": world.api + "/token",
                                  "statuses": list(statuses), "refresh": REFRESH}}),
    ], set=scheme_set(HMAC_SCHEME, BEARER_TOKEN))


# The chain resolves the refresh token before the first call.
def resolved(world, s):
    s.feature("secrets").resolve()
    res, err = s.utility.fetcher(s.ctx(), world.api + "/ok",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    world.reset()


def test_bare_control(world):
    s = secured(world)
    resolved(world, s)
    res, err = s.utility.fetcher(s.ctx(), world.api + "/guarded",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), "the API refused its own credential: " + repr((res, err))
    assert 1 == world.refreshed()
    guarded = [a for a in world.at("api") if "/guarded" == a["url"].split("?")[0]]
    assert 2 == len(guarded) and holds(guarded[1]["url"], guarded[1]["headers"], REFRESHED), guarded
    for a in guarded:
        assert a["headers"].get("x-hmac"), "the API was not sent a signature"
        assert OPT == a["headers"].get("x-opt")


def test_bare_other(world):
    s = secured(world)
    resolved(world, s)
    res, err = s.utility.fetcher(s.ctx(), world.api + "/guarded",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None, repr(err)
    assert 1 == world.refreshed()
    count = s.signed()
    world.reset()

    for method, path, code in [("GET", "/denied", 403), ("PUT", "/denied", 403),
                               ("GET", "/unauthorized", 401), ("HEAD", "/landed", 200)]:
        spec = {"method": method, "headers": stated_headers()}
        if "PUT" == method:
            spec["body"] = "BYTES"
        res, err = bare_request(s.ctx(), world.declared + path, spec)
        assert err is None and code == status(res), method + " " + path + ": " + repr((res, err))
    assert 0 == world.refreshed(), "a refusal from another origin refreshed a token"
    assert count == s.signed(), "a request to another origin was signed"
    assert 0 == len(world.at("api"))
    assert 4 == len(world.at("other"))
    for a in world.at("other"):
        assert [] == world.leaked(a), a["method"] + " " + a["url"]
        assert "bytes=0-9" == a["headers"].get("range")
        assert "application/octet-stream" == a["headers"].get("content-type")
        assert "PROJECTUSERAGENT" not in a["headers"].get("user-agent", "")


def test_bare_stated(world):
    s = stack(world, [("hmac", None)])
    ctx = s.ctx()
    assert s.utility.clean_secret(ctx, "x-note", "Token " + STATED) is False
    res, err = bare_request(ctx, world.declared + "/landed", {
        "method": "GET", "headers": {"authorization": "Token " + STATED, "x-amz-meta-note": "kept"}})
    assert err is None and 200 == status(res), repr((res, err))
    other = world.at("other")
    assert 1 == len(other)
    assert "Token " + STATED == other[0]["headers"].get("authorization")
    assert "kept" == other[0]["headers"].get("x-amz-meta-note")
    assert "x-hmac" not in other[0]["headers"]
    assert s.utility.clean_secret(ctx, "x-note", "Token " + STATED) is True
    assert STATED not in repr(s.utility.clean(ctx, {"note": "the token is " + STATED}))
    assert s.utility.clean_secret(s.ctx(), "x-note", "Token " + STATED) is False
    assert [] == [value for value in s.rootctx.cleancfg["values"] if STATED in value]


def test_redirect_named(world):
    s = stack(world)
    kept = list(s.rootctx.cleancfg["values"])
    seen = "CAPSIG " + " ".join([CAPSIG, CAPKEY, CAPTOKEN, world.otherhost + SIGNED_LINK])
    hidden = "CAPSIG" + " [redacted]" * 4
    plain = "host 3600 application/octet-stream attachment; filename=talk.wav"

    download = s.ctx()
    res, err = s.utility.fetcher(download, world.api + "/signed", {
        "method": "GET", "headers": api_headers(), "transfer": {"slot": "file", "direction": "read"}})
    assert err is None and 200 == status(res), repr((res, err))
    assert 1 == len(world.at("other"))
    assert hidden == s.utility.clean(download, seen)
    assert plain == s.utility.clean(download, plain)

    # An answer that names a resource there, as the create of an upload session does.
    create = s.ctx({})
    create.spec = ProjectNameSpec({"base": world.api, "path": "created", "method": "POST"})
    create.result = ProjectNameResult({})
    response, err = s.utility.make_request(create)
    assert err is None and 201 == response.status, repr((response, err))
    assert hidden == s.utility.clean(create, seen)
    assert plain == s.utility.clean(create, plain)

    assert kept == s.rootctx.cleancfg["values"]
    assert seen == s.utility.clean(s.ctx(), seen)


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_bare_redirected(world, transport):
    s = stack(world, [("hmac", None)], transport=transport)
    count = s.signed()
    for path in ["/hop-same", "/hop"]:
        res, err = bare_request(s.ctx(), world.declared + path, {
            "method": "GET", "headers": {"authorization": "Token " + STATED}})
        assert err is None and 200 == status(res), path + ": " + repr((res, err))
    assert count == s.signed(), "a hop of a bare request was signed"
    assert [a["origin"] + a["url"] + " " + a["headers"].get("authorization", "-")
            for a in world.at("other")] == [
        world.declared + "/hop-same Token " + STATED,
        world.declared + "/landed Token " + STATED,
        world.declared + "/hop Token " + STATED,
        world.otherhost + "/landed -",
    ]
    for a in world.at("other"):
        assert "x-hmac" not in a["headers"], a["url"]


# A credential of the machine's own, for every host.
@pytest.fixture
def ambient(monkeypatch, tmp_path):
    netrc = tmp_path / "netrc"
    netrc.write_text("default login ambient password ambient-secret\n")
    monkeypatch.setenv("NETRC", str(netrc))


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_bare_ambient(world, transport, ambient):
    s = stack(world, transport=transport)
    for headers in [{}, {"authorization": "Token " + STATED}]:
        res, err = bare_request(s.ctx(), world.declared + "/hop", {"method": "GET", "headers": headers})
        assert err is None and 200 == status(res), repr((res, err))
    assert [a["url"] + " " + a["headers"].get("authorization", "-") for a in world.all()] == [
        "/hop -", "/landed -", "/hop Token " + STATED, "/landed -"]


@pytest.mark.parametrize("transport", TRANSPORTS)
@pytest.mark.parametrize("path,lands", [("/moved", "/home"), ("/up", "/landed")])
def test_api_ambient(world, transport, path, lands, ambient):
    world.move = "/home"
    s = stack(world, transport=transport)
    res, err = s.utility.fetcher(s.ctx(declaring(world.declared)), world.api + path,
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    assert [a["url"] + " " + a["headers"].get("authorization", "-") for a in world.all()] == [
        path + " Bearer " + BEARER, lands + " Bearer " + BEARER]


def adds(inner):
    def fetcher(ctx, url, fetchdef):
        headers = dict(fetchdef["headers"], **{"x-added": "added-value"})
        return inner(ctx, url, dict(fetchdef, headers=headers))
    return fetcher


def adds_in_place(inner):
    def fetcher(ctx, url, fetchdef):
        fetchdef["headers"]["X-Added"] = "added-value"
        return inner(ctx, url, fetchdef)
    return fetcher


def changes(inner):
    def fetcher(ctx, url, fetchdef):
        headers = dict(fetchdef["headers"], range="bytes=0-99999")
        return inner(ctx, url, dict(fetchdef, headers=headers))
    return fetcher


@pytest.mark.parametrize("label,wrap,name", [
    ("adds", adds, "x-added"), ("adds in place", adds_in_place, "x-added"),
    ("changes", changes, "range")])
@pytest.mark.parametrize("features", [(), (("hmac", None),)])
def test_bare_wrapped(world, label, wrap, name, features):
    s = stack(world, features, wrap=wrap)
    for method in ["GET", "HEAD", "PUT"]:
        spec = {"method": method, "headers": stated_headers()}
        if "PUT" == method:
            spec["body"] = "BYTES"
        res, err = bare_request(s.ctx(), world.declared + "/landed", spec)
        refused(label + " " + method, err, name, "added-value", "99999")
    assert 0 == len(world.at("other")), label + ": a refused request was sent"
    res, err = s.utility.fetcher(s.ctx(), world.api + "/ok", {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), label + ": the wrapper broke an API request"
    assert 1 == len(world.at("api"))


def test_bare_moved(world):
    def moved(inner):
        def fetcher(ctx, _url, fetchdef):
            return inner(ctx, world.otherhost + "/moved", fetchdef)
        return fetcher

    def posted(inner):
        def fetcher(ctx, url, fetchdef):
            return inner(ctx, url, dict(fetchdef, method="POST", headers=dict(fetchdef["headers"])))
        return fetcher

    for label, wrap, word in [("moves", moved, "URL"), ("posts", posted, "method")]:
        world.reset()
        s = stack(world, wrap=wrap)
        res, err = bare_request(s.ctx(), world.declared + "/landed", {"method": "GET"})
        refused(label, err, word)
        assert 0 == len(world.all()), label + ": a refused request was sent"


def test_bare_rebuilt(world):
    def rebuilt(inner):
        def fetcher(ctx, url, fetchdef):
            return inner(ctx, url, {"method": fetchdef["method"], "headers": dict(fetchdef["headers"])})
        return fetcher

    def added(inner):
        def fetcher(ctx, url, fetchdef):
            headers = dict(fetchdef["headers"], authorization="Bearer " + BEARER)
            return inner(ctx, url, {"method": fetchdef["method"], "headers": headers})
        return fetcher

    def features():
        return [("hmac", None),
                ("secrets", {"exchange": {"active": True, "url": world.api + "/token",
                                          "statuses": [401, 403]}})]

    s = stack(world, features(), wrap=rebuilt, set=scheme_set(HMAC_SCHEME, BEARER_TOKEN))
    ctx = s.ctx()
    res, err = bare_request(ctx, world.declared + "/unauthorized",
                            {"method": "GET", "headers": {"range": "bytes=0-9"}})
    assert err is None and 401 == status(res), repr((res, err))
    assert 0 == s.signed(), "a request to another origin was signed"
    assert 0 == world.refreshed(), "a refusal from another origin refreshed a token"
    other = world.at("other")
    assert 1 == len(other) and [] == world.leaked(other[0]), other
    assert "bytes=0-9" == other[0]["headers"].get("range")
    assert [] == ctx.out.get("bare"), "the call holds a request it sent: " + repr(ctx.out.get("bare"))

    world.reset()
    u = stack(world, features(), wrap=added, set=scheme_set(HMAC_SCHEME, BEARER_TOKEN))
    res, err = bare_request(u.ctx(), world.declared + "/landed", {"method": "GET"})
    refused("added", err, "authorization", BEARER)
    assert 0 == len(world.all()), "a refused request was sent"


def test_bare_rebuilt_moved(world):
    for label, move in [("adds a query", lambda url: url + "?added=1"),
                        ("another host", lambda url: world.otherhost + "/moved")]:
        for added in [{}, {"authorization": "Bearer " + BEARER}]:
            def wrap(inner):
                def fetcher(ctx, url, fetchdef):
                    return inner(ctx, move(url), {"method": fetchdef["method"],
                                                  "headers": dict(fetchdef["headers"], **added)})
                return fetcher

            world.reset()
            s = stack(world, [("hmac", None),
                              ("secrets", {"exchange": {"active": True, "url": world.api + "/token",
                                                        "statuses": [401, 403]}})],
                      wrap=wrap, set=scheme_set(HMAC_SCHEME, BEARER_TOKEN))
            res, err = bare_request(s.ctx(), world.declared + "/landed", {"method": "GET"})
            refused(label, err, "URL", BEARER)
            assert 0 == s.signed(), label + ": a request to another origin was signed"
            assert 0 == len(world.all()), label + ": a refused request was sent"


def test_bare_beside_api(world):
    def wrap(inner):
        def fetcher(ctx, url, fetchdef):
            own, err = inner(ctx, world.api + "/ok", {"method": "GET", "headers": {}})
            assert err is None and 200 == status(own), repr((own, err))
            return inner(ctx, url, fetchdef)
        return fetcher

    s = stack(world, [("hmac", None)], wrap=wrap)
    res, err = bare_request(s.ctx(), world.declared + "/landed", {"method": "GET"})
    assert err is None and 200 == status(res), repr((res, err))
    assert [("api", "/ok", True), ("other", "/landed", False)] == \
        [(a["where"], a["url"], "x-hmac" in a["headers"]) for a in world.all()]


def test_bare_uncounted(world):
    sent = []

    def answer(_ctx, url, fetchdef):
        sent.append(("bare " if fetchdef.get("bare") is not None else "api ") + url)
        return priced(), None

    s = stack(world, [("cost", {"header": "x-cost"}),
                      ("ratelimit", {"rate": 100, "burst": 3}),
                      ("cache", {"ttl": 10000})], send=answer)
    for _ in range(2):
        res, err = bare_request(s.ctx(), world.declared + "/file", {"method": "GET"})
        assert err is None and 200 == status(res), repr((res, err))
    assert ["bare " + world.declared + "/file"] * 2 == sent
    cost = s.client._cost
    assert 0 == cost["total"]["attempts"] and cost["last"] is None, "cost counted a bare request"
    assert 3 == s.feature("ratelimit").tokens, "ratelimit spent a token on a bare request"
    assert 0 == len(s.feature("cache").store), "cache stored a bare request's answer"

    for _ in range(2):
        res, err = s.utility.fetcher(s.ctx(), world.api + "/ok",
                                     {"method": "GET", "headers": api_headers()})
        assert err is None, repr(err)
    assert ["api " + world.api + "/ok"] == sent[2:]
    assert 1 == cost["total"]["attempts"] and "header" == s.cost_source()
    assert 3 > s.feature("ratelimit").tokens, "ratelimit spent no token on an API request"
    assert 1 == len(s.feature("cache").store), "cache did not store an API answer"


def test_bare_respelled(world):
    def respelled(inner):
        def fetcher(ctx, url, fetchdef):
            return inner(ctx, url, dict(fetchdef, headers=dict(
                fetchdef["headers"], Authorization="Bearer " + BEARER)))
        return fetcher
    s = stack(world, wrap=respelled)
    res, err = bare_request(s.ctx(), world.declared + "/landed", {
        "method": "GET", "headers": {"authorization": "Token " + STATED}})
    refused("respelled", err, "authorization", BEARER, STATED)
    assert 0 == len(world.at("other")), "a refused request was sent"


def _message(headers):
    message = Message()
    for name, value in (headers or {}).items():
        message[name] = value
    message["authorization"] = "Bearer " + BEARER
    return message


# The transport sends whatever pairs a header map's items give.
@pytest.mark.parametrize("label,carry", [
    ("a message", _message),
    ("a read-only mapping", lambda headers: MappingProxyType(
        dict(headers or {}, authorization="Bearer " + BEARER))),
    ("a value in bytes", lambda headers: dict(
        headers or {}, authorization=("Bearer " + BEARER).encode("latin-1"))),
])
def test_bare_carried(world, label, carry):
    def wrap(inner):
        def fetcher(ctx, url, fetchdef):
            fetchdef["headers"] = carry(fetchdef["headers"])
            return inner(ctx, url, fetchdef)
        return fetcher
    s = stack(world, wrap=wrap)
    res, err = bare_request(s.ctx(), world.declared + "/landed", {"method": "GET"})
    refused(label, err, "authorization", BEARER)
    assert 0 == len(world.at("other")), label + ": a refused request was sent"


def test_bare_unreadable(world):
    def wrap(inner):
        def fetcher(ctx, url, fetchdef):
            return inner(ctx, url, dict(fetchdef, headers=[("authorization", "Bearer " + BEARER)]))
        return fetcher
    s = stack(world, wrap=wrap)
    res, err = bare_request(s.ctx(), world.declared + "/landed", {"method": "GET"})
    refused("a list of pairs", err, "", BEARER)
    assert 0 == len(world.at("other")), "a refused request was sent"


def _piped():
    read, write = os.pipe()

    def writer():
        with os.fdopen(write, "wb") as out:
            out.write(b"STREAMED-BYTES")
    threading.Thread(target=writer, daemon=True).start()
    return os.fdopen(read, "rb")


@pytest.mark.parametrize("label,body", [
    ("a file object", lambda: io.BytesIO(b"STREAMED-BYTES")),
    ("a pipe", _piped),
])
def test_bare_stream(world, label, body):
    s = stack(world)
    res, err = bare_request(s.ctx(), world.declared + "/landed", {
        "method": "PUT", "headers": {"content-type": "application/octet-stream"}, "body": body()})
    assert err is None and 200 == status(res), label + ": " + repr((res, err))
    other = world.at("other")
    assert 1 == len(other), label
    assert "STREAMED-BYTES" == other[0]["body"], label


@pytest.mark.parametrize("name,fopts", [
    ("cache", None),
    ("cost", {"header": "x-cost"}),
    ("hmac", None),
    ("netsim", None),
    ("proxy", {"url": "http://proxy.example.test:3128"}),
    ("ratelimit", {"rate": 100}),
    ("retry", None),
    ("secrets", {"exchange": {"active": True, "statuses": [401, 403]}}),
    ("timeout", {"ms": 5000}),
])
def test_bare_features(world, name, fopts):
    sent = []

    def recorder(_ctx, url, fetchdef):
        sent.append(fetchdef)
        return make_response(403, {}, {"content-type": "application/json"}), None

    if "secrets" == name:
        fopts = {"exchange": dict(fopts["exchange"], url=world.api + "/token")}
    s = stack(world, [(name, fopts)], send=recorder)
    res, err = bare_request(s.ctx(), world.declared + "/denied",
                            {"method": "GET", "headers": stated_headers()})
    assert err is None and 403 == status(res), repr((res, err))
    assert 1 == len(sent), name + ": sent " + str(len(sent)) + " times"
    assert stated_headers() == sent[0]["headers"]
    assert is_bare(sent[0]) is True
    assert "omit" == sent[0]["credentials"]


# --- the redirect loop asks apiOrigin -------------------------------------------

def declaring(server):
    return {"servers": [{"url": server + "/api/2.0"}]}


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_redirect_declared(world, transport):
    s = stack(world, transport=transport)
    res, err = fetcher_util(s.ctx(declaring(world.declared)), world.api + "/up",
                            {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    landed = world.at("other")
    assert 1 == len(landed)
    assert world.declared == landed[0]["origin"]
    for name, value in {"authorization": "Bearer " + BEARER, "x-api-key": KEY,
                        "cookie": "origin-probe=" + COOKIE, "x-opt": OPT}.items():
        assert value == landed[0]["headers"].get(name), name


@pytest.mark.parametrize("transport", TRANSPORTS)
@pytest.mark.parametrize("path,point", [("/up-other", "declared"), ("/up", {}), ("/up", None)])
def test_redirect_elsewhere(world, transport, path, point):
    s = stack(world, transport=transport)
    point = declaring(world.declared) if "declared" == point else point
    res, err = fetcher_util(s.ctx(point), world.api + path,
                            {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    landed = world.at("other")
    assert 1 == len(landed)
    for name in ["authorization", "x-api-key", "cookie"]:
        assert name not in landed[0]["headers"], path + ": " + name
    assert OPT == landed[0]["headers"].get("x-opt")


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_redirect_signed_again(world, transport):
    s = stack(world, [("hmac", None)], transport=transport)
    res, err = s.utility.fetcher(s.ctx(declaring(world.declared)), world.api + "/up",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    assert 2 == s.signed()
    api, other = world.at("api"), world.at("other")
    assert 1 == len(api) and 1 == len(other), repr((api, other))
    first, again = api[0]["headers"].get("x-hmac"), other[0]["headers"].get("x-hmac")
    assert first and again and first != again, "not signed afresh: " + repr((first, again))


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_redirect_left_never_signed(world, transport):
    s = stack(world, [("hmac", None)], transport=transport)
    res, err = s.utility.fetcher(s.ctx(declaring(world.declared)), world.api + "/away-back",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    assert 1 == s.signed()
    assert [a["where"] + " " + a["url"] + " " + ("signed" if a["headers"].get("x-hmac") else "-")
            for a in world.all()] == ["api /away-back signed", "other /back -", "api /home -"]


@pytest.mark.parametrize("transport", TRANSPORTS)
@pytest.mark.parametrize("path,declares,source", [
    ("/up", True, "header"), ("/up-other", True, "unit"), ("/up", False, "unit")])
def test_redirect_cost_price(world, transport, path, declares, source):
    s = stack(world, [("cost", {"header": "x-cost", "unit": 1})], transport=transport)
    point = declaring(world.declared) if declares else {}
    res, err = s.utility.fetcher(s.ctx(point), world.api + path,
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    assert source == s.cost_source(), path + " " + repr(point)


def test_redirect_cost_no_origin(world):
    for base in ["", world.api]:
        s = stack(world, [("cost", {"header": "x-cost", "unit": 1})],
                  send=lambda _ctx, _url, _fetchdef: (priced(), None), over={"base": base})
        res, err = s.utility.fetcher(s.ctx(), "/planet/p01", {"method": "GET", "headers": {}})
        assert err is None and 200 == status(res), repr((base, res, err))
        assert "header" == s.cost_source(), repr(base)


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_redirect_cost_cached(world, transport):
    s = stack(world, [("cache", {"ttl": 10000}), ("cost", {"header": "x-cost", "unit": 1})],
              transport=transport)
    for round in ["stored", "replayed"]:
        res, err = s.utility.fetcher(s.ctx(declaring(world.declared)), world.api + "/up-other",
                                     {"method": "GET", "headers": api_headers()})
        assert err is None and 200 == status(res), round + ": " + repr((res, err))
        assert world.otherhost + "/landed" == res.get("url"), round
        assert "unit" == s.cost_source(), round
    assert 1 == len(s.feature("cache").store)


# --- what a generated client sends to another origin ----------------------------

# The first entity, by name, whose load the config declares at one point with
# no path parameter, and that point; None where none. A plain load takes no
# action and gives no bytes.
def load_point(client):
    entities = client.get_root_ctx().config.get("entity") or {}
    for name in sorted(entities):
        points = vs.getpath(entities, [name, "op", "load", "points"])
        if not isinstance(points, list) or 1 != len(points):
            continue
        point = points[0]
        if (point.get("select") or {}).get("$action") or (point.get("response") or {}).get("binary"):
            continue
        if not any(str(part).startswith("{") for part in point.get("parts") or []):
            return name, point
    return None, None


# Every client reads one config, so this client gets its own copy along the
# path to its entity's load point, which declares these servers.
def declare(client, name, point, servers):
    rootctx = client.get_root_ctx()
    config = dict(rootctx.config)
    entities = config["entity"] = dict(config["entity"])
    entity = entities[name] = dict(entities[name])
    ops = entity["op"] = dict(entity["op"])
    load = ops["load"] = dict(ops["load"])
    load["points"] = [dict(point, servers=servers)]
    rootctx.config = config


# A client of these options, its auth off unless they say otherwise, whose
# entity's load declares these servers, and the load itself, which answers the
# error it raised.
def entity(options, servers=None):
    client = ProjectNameSDK(at_path(dict({"auth": {"active": False}}, **options)))
    name, point = load_point(client)
    if name is None:
        pytest.skip("this SDK has no entity whose load takes no path parameter")
    if servers is not None:
        declare(client, name, point, servers)

    def load():
        for attr in dir(client):
            accessor = getattr(client, attr, None) if attr[:1].isupper() else None
            if not callable(accessor):
                continue
            ent = accessor()
            if name != getattr(ent, "get_name", lambda: None)():
                continue
            try:
                ent.load({})
            except Exception as err:
                return err
            return None
        raise AssertionError("no accessor for " + name)

    return client, load


# The options of a client holding a credential its scheme sends as given,
# where this SDK declares one; else its auth is off.
def credentialed(over=None):
    options = {"headers": {"x-opt": OPT, "cookie": "origin-probe=" + COOKIE}, "auth": {"active": False}}
    found = False
    if shared_config().get("sets"):
        opts = keyed(credential(BEARER), RAW)
        if opts is not None:
            options.update(dict({"auth": {"active": True}}, **opts))
            found = True
    options.update(over or {})
    return options, found


def skip_unkeyed(found):
    if not found:
        pytest.skip(UNRAW)


def test_client_direct_with_base(world):
    options, _found = credentialed({"base": world.api})
    client = ProjectNameSDK(at_path(options))
    client.direct({"path": world.otherhost + "/direct", "method": "GET"})
    assert 0 == len(world.at("other")) and 1 == len(world.at("api")), repr(world.all())


# Where the SDK places its credential in a header, a redirect carries it.
def header_held(arrival):
    return any(BEARER in one for one in arrival["headers"].values())


# Whether this SDK's credential is itself a header named Cookie, which the API
# is then sent in place of the options'.
def replaced():
    auth = (scheme_of(keyed(credential(BEARER), RAW)) or {}).get("auth") or {}
    return auth.get("in") not in ("query", "cookie") and "cookie" == str(auth.get("name")).lower()


# The caller's own cookie, beside which the SDK may place its credential's.
def cookie_held(arrival):
    return replaced() or "origin-probe=" + COOKIE in arrival["headers"].get("cookie", "").split("; ")


def test_client_redirect_declared(world):
    options, found = credentialed({"base": world.api})
    skip_unkeyed(found)
    _client, load = entity(options, [{"url": world.declared}])
    world.move = world.declared + "/landed"
    assert load() is None
    api, got = world.at("api"), world.at("other")
    if 1 != len(api) or not header_held(api[0]):
        pytest.skip("this SDK places its credential outside the headers, "
                    "where a redirect's Location replaces it")
    # A redirect to another origin carries no body, and so ends there.
    if api[0]["body"]:
        assert 0 == len(got), repr(world.all())
        return
    assert 1 == len(got) and world.declared + "/landed" == got[0]["origin"] + got[0]["url"], \
        repr(world.all())
    assert header_held(got[0]), "not carried to the declared server: " + repr(got[0]["headers"])
    assert cookie_held(got[0]), repr(got[0]["headers"])
    assert OPT == got[0]["headers"].get("x-opt")


def test_client_declared_server(world):
    options, found = credentialed(baseless())
    _client, control = entity(dict(options, base=world.api))
    assert control() is None
    path = world.at("api")[0]["url"]
    world.reset()

    _client, load = entity(options, [{"url": world.declared}])
    assert load() is None
    got = world.at("other")
    assert 0 == len(world.at("api")) and 1 == len(got) and \
        world.declared + path == got[0]["origin"] + got[0]["url"], \
        "not sent to the declared server: " + repr(world.all())
    if found:
        assert holds(got[0]["url"], got[0]["headers"], BEARER), "sent without its credential"

    world.reset()
    _client, load = entity(dict(options, base=world.api), [{"url": world.declared}])
    assert load() is None
    assert 0 == len(world.at("other")) and 1 == len(world.at("api")) and \
        path == world.at("api")[0]["url"], "the caller's base did not win: " + repr(world.all())


# The server variables the API's own base names and leaves empty, each at test
# mode's value: a client that gives no base is refused where one is missing.
def own_variables(more=None):
    own = shared_config().get("options") or {}
    base = vs.getpath(own, path_of("base"))
    held = vs.getpath(own, path_of("server.variable")) or {}
    names = re.findall(r"\{([A-Za-z0-9_]+)\}", base if isinstance(base, str) else "")
    out = {name: "test-" + name for name in names if held.get(name) in (None, "")}
    return dict(out, **(more or {}))


OWN_BASE = "this API's own base names a server variable, so a client that sets none is refused"


# Options that give no base.
def baseless(variable=None):
    own = own_variables(variable)
    return variables(own) if own else {}


# An operation with no route of its own, as a GraphQL one has none, arrives at
# "/", and at a server's own path without that slash.
def own_route(arrival):
    return "" if "/" == arrival["url"] else arrival["url"]


def sent_elsewhere(world):
    return [a["method"] + " " + a["origin"] + a["url"] for a in world.at("other")]


def required(err, name):
    assert "server_var_required" == getattr(err, "code", None), repr(err)
    assert "'" + name + "'" in str(err), str(err)
    assert OPTION["server.variable"]["path"] in str(err), str(err)


def test_client_server_variable(world):
    _client, control = entity({"base": world.api})
    assert control() is None
    arrival = world.at("api")[0]
    world.reset()

    servers = [{"url": world.declared + "/{ver}", "variables": {"ver": ""}}]
    _client, load = entity(baseless({"ver": "v9"}), servers)
    assert load() is None
    assert [arrival["method"] + " " + world.declared + "/v9" + own_route(arrival)] == sent_elsewhere(world)

    world.reset()
    _client, load = entity(baseless(), servers)
    required(load(), "ver")
    assert 0 == len(world.all()), "a call without its server variable was sent"


def test_client_server_variable_default(world, monkeypatch):
    entry = OPTION.get("server.variable")
    if entry is None or entry.get("active") is not True:
        pytest.skip("this SDK has no server.variable option")
    if own_variables():
        pytest.skip(OWN_BASE)
    monkeypatch.setitem(entry, "default", {"zone": "z1"})

    _client, control = entity({"base": world.api})
    assert control() is None
    arrival = world.at("api")[0]

    def at(zone):
        return [arrival["method"] + " " + world.declared + "/" + zone + own_route(arrival)]

    servers = [{"url": world.declared + "/{zone}", "variables": {"zone": ""}}]

    world.reset()
    _client, load = entity({}, servers)
    assert load() is None
    assert at("z1") == sent_elsewhere(world)

    world.reset()
    _client, load = entity(baseless({"zone": "z2"}), servers)
    assert load() is None
    assert at("z2") == sent_elsewhere(world)

    world.reset()
    _client, load = entity(baseless({"ver": "v9"}), servers)
    required(load(), "zone")
    assert 0 == len(world.all()), "a call without its server variable was sent"


def test_client_guarded(world):
    sent = []

    def mine(_ctx, url, fetchdef):
        sent.append(str(fetchdef.get("credentials")) + " " + url + " " +
                    json.dumps(fetchdef.get("headers"), separators=(",", ":"), sort_keys=True))
        return make_response(200, {}, {"content-type": "application/json"}), None

    def built():
        return mark_bare(world.declared + "/file",
                         {"method": "GET", "headers": {"range": "bytes=0-9"}})

    caller = ProjectNameSDK(at_path({
        "base": world.api, "auth": {"active": False}, "utility": {"fetcher": mine}}))
    for client in [caller, ProjectNameSDK.test()]:
        utility = client.get_utility()
        ctx = utility.make_context({"opname": "direct"}, client.get_root_ctx())
        added = built()
        added["headers"]["authorization"] = "Bearer " + BEARER
        for url, fetchdef in [(world.declared + "/file", added), (world.otherhost + "/file", built())]:
            res, err = utility.fetcher(ctx, url, fetchdef)
            refused(url, err, "", BEARER)
    assert [] == sent

    utility = caller.get_utility()
    ctx = utility.make_context({"opname": "direct"}, caller.get_root_ctx())
    res, err = utility.fetcher(ctx, world.declared + "/file", built())
    assert err is None and 200 == status(res), repr((res, err))
    assert ["omit " + world.declared + '/file {"range":"bytes=0-9"}'] == sent


@pytest.mark.parametrize("declares", [True, False])
def test_client_redirect_elsewhere(world, declares):
    options, _found = credentialed({"base": world.api})
    servers = None
    if declares:
        servers = [{"url": world.declared}]
        world.move = world.otherhost + "/landed"
    else:
        world.move = world.declared + "/landed"
    _client, load = entity(options, servers)
    assert load() is None
    got = world.at("other")
    # A redirect to another origin carries no body, and so ends there.
    if world.at("api")[0]["body"]:
        assert 0 == len(got), repr(world.all())
        return
    assert 1 == len(got), repr(world.all())
    for name in ["authorization", "cookie"]:
        assert name not in got[0]["headers"], name
    assert not holds(got[0]["url"], got[0]["headers"], BEARER), "carried the credential"
    assert OPT == got[0]["headers"].get("x-opt")
