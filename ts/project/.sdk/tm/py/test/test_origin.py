# The API's origins are the client's base, the servers a point declares, for
# that point, and the origins a link declares, for that link. A request to any
# other origin is built bare and sent bare. The second listener records every
# request it is sent; 127.0.0.1 and localhost differ as hosts, so as origins.

import importlib.util
import io
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import MappingProxyType
from email.message import Message

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.utility.fetcher import bare_request, fetcher_util
from projectname_sdk.utility.option import DERIVED
from projectname_sdk.utility.origin import api_origin, is_bare

from test.runner import at_home, at_path


KEY = "APIKEY-canary-k4f8w2"
BEARER = "BEARER-canary-b7d2x5"
REFRESH = "REFRESH-canary-r3n6y8"
BOUGHT = "BOUGHT-canary-t9q1z4"
OPT = "OPTION-canary-o5h3j7"
COOKIE = "COOKIE-canary-c2m8l6"
HSECRET = "HMAC-secret-s6v4p9"
STATED = "STATED-canary-l1k5m3"

CREDENTIAL_NAMES = ["authorization", "cookie", "x-api-key", "x-hmac"]

HMAC_SCHEME = {
    "name": "hmac", "kind": "hmac", "credential": ["apikey", "secret"],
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

NOAUTH = "auth" not in at_home(shared_config().get("options") or {})

NOREQUESTS = importlib.util.find_spec("requests") is None

TRANSPORTS = [None, pytest.param("requests", marks=pytest.mark.skipif(
    NOREQUESTS, reason="the requests package is not installed"))]


def without(name):
    features = shared_config().get("feature") or {}
    return None if name in features else "this SDK was generated without the " + name + " feature"


class World:
    def __init__(self):
        self.lock = threading.Lock()
        self.arrivals = []
        self.signatures = []
        self.tokens = 0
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
        json = {"content-type": "application/json"}
        if "api" == where:
            if "/token" == url:
                self.tokens += 1
                return 200, json, '{"access_token":"' + BOUGHT + '"}'
            if "/guarded" == url:
                held = BOUGHT in full or any(BOUGHT in value for value in headers.values())
                return (200, json, '{"ok":true}') if held else (403, json, "{}")
            if "/up" == url:
                return 307, {"location": self.declared + "/landed"}, ""
            if "/up-other" == url:
                return 307, {"location": self.otherhost + "/landed"}, ""
            return 200, json, '{"ok":true}'
        if url in ("/denied", "/unauthorized"):
            return 403 if "/denied" == url else 401, json, "{}"
        if "/hop" == url:
            return 302, {"location": self.otherhost + "/landed"}, ""
        if "/hop-same" == url:
            return 302, {"location": "/landed"}, ""
        return 200, dict(json, **{"x-cost": "5"}), '{"id":"landed","title":"Landed"}'

    def reset(self):
        with self.lock:
            self.arrivals = []
            self.tokens = 0

    def at(self, where):
        with self.lock:
            return [a for a in self.arrivals if where == a["where"]]

    # Every canary a request to another origin must not carry, wherever it hides.
    def leaked(self, arrival):
        with self.lock:
            canaries = [KEY, BEARER, REFRESH, BOUGHT, OPT, COOKIE, HSECRET] + self.signatures
        text = arrival["url"] + " " + repr(arrival["headers"]) + " " + arrival["body"]
        return [c for c in canaries if c in text] + \
            [name for name in CREDENTIAL_NAMES if name in arrival["headers"]]

    def close(self):
        for server in self.servers:
            server.shutdown()
            server.server_close()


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
        return next(f for f in self.client.features if name == f.name)


# A client as its constructor leaves it, signing with an hmac scheme of the
# test's own, its features' wrappers made again over the base transport, or
# over send where one is given.
def stack(world, features=(), send=None, wrap=None, transport=None, over=None):
    fmap = {}
    for name, fopts in features:
        reason = without(name)
        if reason is not None:
            pytest.skip(reason)
        fmap[name] = dict({"active": True}, **(fopts or {}))
    options = {
        "base": world.api, "apikey": KEY, "secret": HSECRET,
        "headers": {"x-opt": OPT, "cookie": "sid=" + COOKIE},
        "auth": {"prefix": "Bearer"}, "feature": fmap,
    }
    if "requests" == transport:
        from projectname_sdk.utility.requests_fetch import requests_fetch
        options["system"] = {"fetch": requests_fetch}
    options.update(over or {})
    client = ProjectNameSDK(at_path(options))
    utility = client._utility
    utility.fetcher = fetcher_util if send is None else send
    table = list(client.get_root_ctx().optable)
    table[DERIVED["scheme"]["slot"]] = HMAC_SCHEME
    rootctx = utility.make_context({"client": client, "utility": utility, "optable": table},
                                   client.get_root_ctx())
    for name, _ in features:
        for made in client.features:
            if name == made.name:
                made.init(rootctx, fmap[name])
    if wrap is not None:
        utility.fetcher = wrap(utility.fetcher)
    return Stack(client, utility, rootctx)


# What the pipeline gives an API request before the transport.
def api_headers():
    return {"authorization": "Bearer " + BEARER, "x-api-key": KEY, "x-opt": OPT,
            "cookie": "sid=" + COOKIE}


def stated_headers():
    return {"content-type": "application/octet-stream", "range": "bytes=0-9"}


def status(res):
    return res.get("status") if isinstance(res, dict) else None


def refused(label, err, name, *values):
    assert "binary_link_refused" == getattr(err, "code", None), label + ": not refused: " + repr(err)
    assert name in str(err), label + ": " + str(err)
    for value in values:
        assert value not in str(err), label + ": " + str(err)


def declaring(server):
    return {"servers": [{"url": server + "/api/2.0"}]}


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


def signed(world):
    if NOAUTH:
        pytest.skip("this SDK's config declares no auth, so its secrets feature buys no token")
    s = stack(world, [
        ("hmac", None),
        ("secrets", {"exchange": {"active": True, "url": world.api + "/token",
                                  "statuses": [403], "refresh": REFRESH}}),
    ])
    s.feature("secrets").resolve()
    return s


def test_bare_control(world):
    s = signed(world)
    res, err = s.utility.fetcher(s.ctx(), world.api + "/guarded",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    assert 1 == world.tokens
    guarded = [a for a in world.at("api") if "/guarded" == a["url"].split("?")[0]]
    assert 2 == len(guarded)
    assert BOUGHT in guarded[1]["url"] + repr(guarded[1]["headers"])
    for a in guarded:
        assert a["headers"].get("x-hmac"), "the API was not sent a signature"
        assert OPT == a["headers"].get("x-opt")


def test_bare_other(world):
    s = signed(world)
    s.utility.fetcher(s.ctx(), world.api + "/guarded", {"method": "GET", "headers": api_headers()})
    assert 1 == world.tokens
    count = s.client._hmac["signed"]
    world.reset()

    for method, path, code in [("GET", "/denied", 403), ("PUT", "/denied", 403),
                               ("GET", "/unauthorized", 401), ("HEAD", "/landed", 200)]:
        spec = {"method": method, "headers": stated_headers()}
        if "PUT" == method:
            spec["body"] = "BYTES"
        res, err = bare_request(s.ctx(), world.declared + path, spec)
        assert err is None and code == status(res), method + " " + path + ": " + repr((res, err))
    assert 0 == world.tokens, "a refusal from another origin bought a token"
    assert count == s.client._hmac["signed"], "a request to another origin was signed"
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


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_bare_redirected(world, transport):
    s = stack(world, [("hmac", None)], transport=transport)
    count = s.client._hmac["signed"]
    for path in ["/hop-same", "/hop"]:
        res, err = bare_request(s.ctx(), world.declared + path, {
            "method": "GET", "headers": {"authorization": "Token " + STATED}})
        assert err is None and 200 == status(res), path + ": " + repr((res, err))
    assert count == s.client._hmac["signed"]
    assert [a["origin"] + a["url"] + " " + a["headers"].get("authorization", "-")
            for a in world.at("other")] == [
        world.declared + "/hop-same Token " + STATED,
        world.declared + "/landed Token " + STATED,
        world.declared + "/hop Token " + STATED,
        world.otherhost + "/landed -",
    ]
    for a in world.at("other"):
        assert "x-hmac" not in a["headers"], a["url"]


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
        return {"status": 403, "statusText": "Forbidden",
                "headers": {"content-type": "application/json"},
                "json": lambda: {}, "body": "{}"}, None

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


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_redirect_declared(world, transport):
    s = stack(world, transport=transport)
    res, err = s.utility.fetcher(s.ctx(declaring(world.declared)), world.api + "/up",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    landed = world.at("other")
    assert 1 == len(landed)
    assert world.declared == landed[0]["origin"]
    for name, value in {"authorization": "Bearer " + BEARER, "x-api-key": KEY,
                        "cookie": "sid=" + COOKIE, "x-opt": OPT}.items():
        assert value == landed[0]["headers"].get(name), name


@pytest.mark.parametrize("transport", TRANSPORTS)
@pytest.mark.parametrize("path,point", [("/up-other", "declared"), ("/up", {}), ("/up", None)])
def test_redirect_elsewhere(world, transport, path, point):
    s = stack(world, transport=transport)
    point = declaring(world.declared) if "declared" == point else point
    res, err = s.utility.fetcher(s.ctx(point), world.api + path,
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    landed = world.at("other")
    assert 1 == len(landed)
    for name in ["authorization", "x-api-key", "cookie"]:
        assert name not in landed[0]["headers"], path + ": " + name
    assert OPT == landed[0]["headers"].get("x-opt")


# A declared server named by another host than the base's.
@pytest.mark.parametrize("transport", TRANSPORTS)
@pytest.mark.parametrize("path,kept", [("/up-other", True), ("/up", False)])
def test_redirect_host(world, transport, path, kept):
    s = stack(world, transport=transport)
    res, err = s.utility.fetcher(s.ctx(declaring(world.otherhost)), world.api + path,
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    landed = world.at("other")
    assert 1 == len(landed)
    for name in ["authorization", "x-api-key", "cookie"]:
        assert kept == (name in landed[0]["headers"]), path + ": " + name


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_redirect_not_signed_again(world, transport):
    s = stack(world, [("hmac", None)], transport=transport)
    res, err = s.utility.fetcher(s.ctx(declaring(world.declared)), world.api + "/up",
                                 {"method": "GET", "headers": api_headers()})
    assert err is None and 200 == status(res), repr((res, err))
    assert 1 == s.client._hmac["signed"]
    api, other = world.at("api"), world.at("other")
    assert api[0]["headers"].get("x-hmac")
    assert api[0]["headers"].get("x-hmac") == other[0]["headers"].get("x-hmac")
