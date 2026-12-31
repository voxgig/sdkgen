# ProjectName SDK primary utility test
#
# Corpus sections run through the vendored omni runner, via the resolver
# in test/omni.py (struct-runner shape over native voxgig_omni). The
# inline corpus engine this file used to carry is retired: omni resolves
# arguments, applies the null rules, and enforces out/err/match - the
# subjects below only adapt each utility's calling convention.
#
# Two conventions to know when adding a section:
#
# - Utilities that answer as a (value, err) TUPLE go through _unwrap,
#   which raises the err so omni can match it against `err:` expectations.
#   Utilities that answer bare values (or raise) are passed straight in.
#
# - `match: {ctx: ...}` assertions read the LIVE context after the
#   subject ran - the resolver's CtxView takes care of presenting the
#   context object as the map omni walks, camelCase keys included.

import base64
import hashlib
import http.server
import importlib.util
import json
import os
import subprocess
import sys
import threading
import time

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.operation import ProjectNameOperation
from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature

from test.omni import CtxView, _enrich, makeRunner
from test.runner import (
    at_home, at_path, credential, keyed, path_of, place, RAW, renamed_text, translated, UNKEYED,
    UNRAW)
from projectname_sdk.schema import OPTION, OPTSPEC
from projectname_sdk.core.utility_type import ProjectNameUtility


# Resolved against test/omni.py's own directory, so the suite works from
# any working directory.
TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json'


# The client options of each transport: the default, and the opt-in
# requests transport where requests is installed. Only a missing requests
# skips it: the SDK's own module failing to import fails the suite.
def _transports():
    out = [{}]
    if importlib.util.find_spec("requests") is not None:
        from projectname_sdk.utility.requests_fetch import requests_fetch
        out.append({"system": {"fetch": requests_fetch}})
    return out


def _defaults(out, spec):
    """What a case that gives no option expects: this SDK's own defaults, which
    its project may set."""
    return {key: _defaults(val, spec[key]) if isinstance(val, dict) else spec[key]
            for key, val in out.items()}


def _translated_corpus(corpus):
    """The options a case gives, by id or by a former path, where this SDK
    sets them, with what make_options returns; an error naming an option by
    a former name names it by today's."""
    def at(node, keys):
        for key in keys:
            node = node.get(key) if isinstance(node, dict) else None
        return node

    for name, section in corpus.items():
        if not isinstance(section, dict):
            continue
        setup = at(section, ["DEF", "setup"])
        for key, opts in (setup or {}).items():
            setup[key] = translated(opts)
        for group in section.values():
            cases = group.get("set") if isinstance(group, dict) else None
            for kase in cases if isinstance(cases, list) else []:
                for keys in (["ctx"], ["in"], ["in", "config"]):
                    holder = at(kase, keys)
                    if isinstance(holder, dict) and isinstance(holder.get("options"), dict):
                        holder["options"] = translated(holder["options"])
                out = at(kase, ["match", "out"])
                if "makeOptions" == name and out is not None:
                    given = at(kase, ["in", "options"]) or at(kase, ["in", "config", "options"])
                    kase["match"]["out"] = translated(out) if given else _defaults(translated(out), OPTSPEC)
                if isinstance(kase.get("err"), str):
                    kase["err"] = renamed_text(kase["err"])


_runner = makeRunner(TEST_JSON_FILE, ProjectNameSDK.test(None, None))
_run = _runner('primary')

spec = _run['spec']
_translated_corpus(spec)
runset = _run['runset']
runsetflags = _run['runsetflags']

# Under the old inline runner the suite drove the SDK directly; under omni
# the runpack's client is the provider wrapping it. This suite treats the
# client as the SDK - so unwrap the real instance (mirrors ts).
client = _run['client']['sdk']
utility = client._utility


def _auth_bag(spec_obj, where):
    # A cookie credential rides the header bag, because a cookie IS a header.
    return spec_obj.query if "query" == where else spec_obj.headers


def _auth_credential(auth_client):
    """Where a client's credential goes, as prepare_auth places it on a blank
    spec: which container, and under what name. The name is the API's OWN
    scheme name, so it is discovered by running prepare_auth once rather than
    assumed."""
    ctx = _make_test_ctx(auth_client, utility)
    ctx.spec = ProjectNameSpec({"headers": {}, "query": {}})
    try:
        utility.prepare_auth(ctx)
    except Exception:
        return None
    for where in ("headers", "query"):
        bag = _auth_bag(ctx.spec, where)
        for name in bag:
            return {"where": where, "name": name}
    return None


def _retarget_auth(node, cred):
    """Rename the corpus's `headers` bag to the real container, and the
    `authorization` key inside it to the real credential name. Applied only
    to the prepareAuth section, so real header assertions elsewhere are
    untouched."""
    if isinstance(node, list):
        return [_retarget_auth(n, cred) for n in node]
    if not isinstance(node, dict):
        return node
    out = {}
    for key in node:
        if "headers" == key:
            bag = {}
            inner = node[key] if isinstance(node[key], dict) else {}
            for bagkey in inner:
                name = cred["name"] if "authorization" == bagkey else bagkey
                bag[name] = _retarget_auth(inner[bagkey], cred)
            out[cred["where"]] = bag
        else:
            out[key] = _retarget_auth(node[key], cred)
    return out


# Sections deliberately left empty in the shared corpus
# (.sdk/test/primary/<name>.aontu carries a PENDING header). Everything else
# MUST contribute cases.
PENDING = {
    'fetcher', 'makeFetchDef', 'makeResult',
    'featureAdd', 'featureHook', 'featureInit',
}


def runsection(name, subject):
    """Run one corpus section, failing loudly when it would run ZERO
    cases. A renamed section or a fixture that compiled to an empty `set`
    used to pass silently, which defeats the point of a shared oracle.
    EVERY corpus-backed test goes through here (mirrors ts)."""
    section = spec.get(name) if isinstance(spec, dict) else None
    assert section is not None, (
        "test corpus section '%s' missing - check the name against "
        ".sdk/test/primary/" % name)
    basic = section.get('basic') if isinstance(section, dict) else None
    assert isinstance(basic, dict) and isinstance(basic.get('set'), list), (
        "test corpus section '%s' has no basic.set list" % name)
    if 0 == len(basic['set']) and name not in PENDING:
        raise AssertionError(
            "test corpus section '%s' is EMPTY - zero cases would run; "
            "add cases, or mark the fixture PENDING in .sdk/test/primary/"
            % name)
    return runset(basic, subject)


def _unwrap(pair):
    """(value, err) tuple convention -> value-or-raise, omni's shape."""
    val, err = pair
    if err is not None:
        raise err
    return val


def _err_from_map(m):
    if m is None:
        return None
    msg = m.get("message", "")
    if msg == "":
        return None
    code = m.get("code", "")
    return ProjectNameError(code, msg)


def _make_test_ctx(client, utility, overrides=None):
    ctxmap = {
        "opname": "load",
        "client": client,
        "utility": utility,
    }
    if overrides is not None:
        for k, v in overrides.items():
            ctxmap[k] = v
    return utility.make_context(ctxmap, client.get_root_ctx())


def _make_test_full_ctx(client, utility):
    ctx = _make_test_ctx(client, utility)
    ctx.point = {
        "parts": ["items", "{id}"],
        "args": {"params": [{"name": "id", "reqd": True}]},
        "params": ["id"],
        "alias": {},
        "select": {},
        "active": True,
        "transform": {},
    }
    ctx.match = {"id": "item01"}
    ctx.reqmatch = {"id": "item01"}
    return ctx


class TestPrimaryUtility:

    def test_exists(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility

        assert utility.clean is not None
        assert utility.clean_add is not None
        assert utility.done is not None
        assert utility.make_error is not None
        assert utility.feature_add is not None
        assert utility.feature_hook is not None
        assert utility.feature_init is not None
        assert utility.fetcher is not None
        assert utility.make_fetch_def is not None
        assert utility.make_context is not None
        assert utility.make_options is not None
        assert utility.make_request is not None
        assert utility.make_response is not None
        assert utility.make_result is not None
        assert utility.make_point is not None
        assert utility.make_spec is not None
        assert utility.make_url is not None
        assert utility.param is not None
        assert utility.prepare_auth is not None
        assert utility.prepare_body is not None
        assert utility.prepare_headers is not None
        assert utility.prepare_method is not None
        assert utility.prepare_params is not None
        assert utility.prepare_path is not None
        assert utility.prepare_query is not None
        assert utility.result_basic is not None
        assert utility.result_body is not None
        assert utility.result_headers is not None
        assert utility.transform_request is not None
        assert utility.transform_response is not None

    def test_clean_basic(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_ctx(client, utility)
        val = {"key": "secret123", "name": "test"}
        cleaned = utility.clean(ctx, val)
        assert cleaned is not None

    def test_done_basic(self):
        runsection('done', lambda ctx: utility.done(ctx))

    def test_make_error_basic(self):
        def subject(ctx, errmap=None):
            err = _err_from_map(errmap) if isinstance(errmap, dict) else None
            # make_error() raises the constructed exception on the default
            # (throw) path; omni matches it against the entry's err.
            return utility.make_error(ctx, err)

        runsection('makeError', subject)

    def test_make_error_no_throw(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        ctx.ctrl.throw_err = False
        ctx.result = ProjectNameResult({
            "ok": False,
            "resdata": {"id": "safe01"},
        })

        # throw_err is False: make_error returns the bare result data instead
        # of raising (the result-object / no-throw escape hatch).
        out = utility.make_error(ctx, ctx.make_error("test_code", "test message"))
        assert isinstance(out, dict)
        assert out["id"] == "safe01"

    def test_feature_add_basic(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_ctx(client, utility)
        start_len = len(client.features)

        feature = ProjectNameBaseFeature()
        utility.feature_add(ctx, feature)

        assert len(client.features) == start_len + 1

    def test_feature_hook_basic(self):
        hook_client = ProjectNameSDK.test(None, None)
        hook_utility = hook_client._utility
        ctx = _make_test_ctx(hook_client, hook_utility)

        state = {"called": False}

        class TestHookFeature(ProjectNameBaseFeature):
            def TestHook(self, ctx):
                state["called"] = True

        hook_feature = TestHookFeature()
        hook_client.features = [hook_feature]

        hook_utility.feature_hook(ctx, "TestHook")
        assert state["called"] is True

    def test_feature_init_basic(self):
        init_client = ProjectNameSDK.test(None, None)
        init_utility = init_client._utility
        ctx = _make_test_ctx(init_client, init_utility)
        # The context reads the options it holds, not its client's table.
        ctx.optable = None
        ctx.options = {"feature": {"initfeat": {"active": True}}}

        state = {"called": False}

        class TestInitFeature(ProjectNameBaseFeature):
            def __init__(self):
                super().__init__()
                self.name = "initfeat"
                self.active = True

            def init(self, ctx, options):
                state["called"] = True

        feature = TestInitFeature()
        init_utility.feature_init(ctx, feature)
        assert state["called"] is True

    def test_feature_init_inactive(self):
        init_client = ProjectNameSDK.test(None, None)
        init_utility = init_client._utility
        ctx = _make_test_ctx(init_client, init_utility)
        ctx.options["feature"]["nofeat"] = {"active": False}

        state = {"called": False}

        class TestInitFeatureInactive(ProjectNameBaseFeature):
            def __init__(self):
                super().__init__()
                self.name = "nofeat"
                self.active = False

            def init(self, ctx, options):
                state["called"] = True

        feature = TestInitFeatureInactive()
        init_utility.feature_init(ctx, feature)
        assert state["called"] is False

    def test_fetcher_live(self):
        calls = []

        def mock_fetch(url, fetchdef):
            calls.append({"url": url, "init": fetchdef})
            return {"status": 200, "statusText": "OK"}, None

        live_client = ProjectNameSDK(at_path({
            "auth": {"active": False},
            # Concrete base: a live construction must satisfy any server
            # variables a templated base URL declares; a literal base
            # sidesteps the requirement.
            "base": "http://localhost:8080",
            "system": {
                "fetch": mock_fetch,
            },
        }))
        live_utility = live_client._utility
        ctx = live_utility.make_context({
            "opname": "load",
            "client": live_client,
            "utility": live_utility,
        }, None)

        fetchdef = {"method": "GET", "headers": {}}
        _, err = live_utility.fetcher(ctx, "http://example.com/test", fetchdef)
        assert err is None
        assert len(calls) == 1
        assert calls[0]["url"] == "http://example.com/test"

    def test_fetcher_blocked_test_mode(self):
        def mock_fetch(url, fetchdef):
            return {}, None

        blocked_client = ProjectNameSDK(at_path({
            "auth": {"active": False},
            "base": "http://localhost:8080",
            "system": {
                "fetch": mock_fetch,
            },
        }))
        blocked_client.mode = "test"

        blocked_utility = blocked_client._utility
        ctx = blocked_utility.make_context({
            "opname": "load",
            "client": blocked_client,
            "utility": blocked_utility,
        }, None)

        fetchdef = {"method": "GET", "headers": {}}
        _, err = blocked_utility.fetcher(ctx, "http://example.com/test", fetchdef)
        assert err is not None
        assert "blocked" in str(err).lower()

    # Nothing listens on port 9: a request the guard let through fails there.
    # A Django route answers its slashless form with a relative Location. The
    # transport follows each hop, and answers a "manual" fetch with the 3xx.
    def test_fetcher_redirect(self):
        seen = []
        moved = {"/redirect/r1": (301, "/redirect/r1/"), "/redirect/r1/": (308, "done")}

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                seen.append(self.path)
                hop = moved.get(self.path)
                done = "/redirect/r1/done" == self.path
                body = b'{"id":"r1"}' if done else b""
                self.send_response(hop[0] if hop else 200 if done else 404)
                if hop:
                    self.send_header("Location", hop[1])
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        base = "http://127.0.0.1:%d" % server.server_address[1]
        try:
            for transport in _transports():
                # A project may start cache for every client, which would answer the second.
                live_client = ProjectNameSDK(at_path(dict(transport, base=base, auth={"active": False},
                                                          feature={"cache": {"active": False}})))
                live_utility = live_client._utility
                ctx = live_utility.make_context({
                    "opname": "load",
                    "client": live_client,
                    "utility": live_utility,
                }, None)

                del seen[:]
                res, err = live_utility.fetcher(ctx, base + "/redirect/r1", {"method": "GET", "headers": {}})
                assert err is None and res["status"] == 200
                assert res["json"]() == {"id": "r1"}
                assert seen == ["/redirect/r1", "/redirect/r1/", "/redirect/r1/done"]

                res, err = live_utility.fetcher(ctx, base + "/redirect/r1",
                                                {"method": "GET", "headers": {}, "redirect": "manual"})
                assert err is None and res["status"] == 301

            # The default transport with requests unimportable, as a machine
            # without it has it.
            del seen[:]
            probe = (
                "import sys\n"
                "sys.modules['requests'] = None\n"
                "from projectname_sdk.utility.fetcher import _default_http_fetch\n"
                "res, err = _default_http_fetch(sys.argv[1], {'method': 'GET', 'headers': {}})\n"
                "assert err is None and res['json']() == {'id': 'r1'}, (res, err)\n"
                "print('fetched without requests')\n")
            env = dict(os.environ, PYTHONPATH=os.pathsep.join(p for p in sys.path if p))
            ran = subprocess.run([sys.executable, "-c", probe, base + "/redirect/r1"],
                                 capture_output=True, text=True, env=env, timeout=60)
            assert "fetched without requests" in ran.stdout, ran.stdout + ran.stderr
            assert seen == ["/redirect/r1", "/redirect/r1/", "/redirect/r1/done"]
        finally:
            server.shutdown()
            server.server_close()

    # A CONNECT proxy, plain and over TLS, in front of an https server. An
    # https proxy is spoken to in TLS before CONNECT, so its credential never
    # crosses in the clear, and the server is then verified under the tls
    # option through the tunnel. An untrusted proxy is sent nothing.
    def test_fetcher_connect_proxy(self, tmp_path, monkeypatch):
        import shutil
        import socket
        import ssl
        from projectname_sdk.utility import fetcher as transport_module
        openssl = shutil.which("openssl")
        if openssl is None:
            pytest.skip("no openssl to make a test certificate")

        def cert(name):
            subprocess.run([openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                            "-subj", "/CN=" + name, "-addext", "subjectAltName=IP:127.0.0.1",
                            "-keyout", str(tmp_path / (name + ".key")),
                            "-out", str(tmp_path / (name + ".pem"))],
                           check=True, capture_output=True)
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(str(tmp_path / (name + ".pem")), str(tmp_path / (name + ".key")))
            return ctx, (tmp_path / (name + ".pem")).read_text()

        server_ctx, server_pem = cert("server")
        proxy_ctx, proxy_pem = cert("proxy")
        bundle = tmp_path / "bundle.pem"
        bundle.write_text(server_pem + proxy_pem)
        untrusted = tmp_path / "server-only.pem"
        untrusted.write_text(server_pem)
        der = ssl.PEM_cert_to_DER_cert(server_pem)
        pin = hashlib.sha256(der).hexdigest()

        seen = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen.append("server " + self.path)
                self.send_response(200)
                self.send_header("content-type", "application/json")
                self.send_header("content-length", "16")
                self.end_headers()
                # The body a beat after the headers, as macOS delivers it: the
                # client has closed its connection by then and must still read it.
                time.sleep(0.05)
                self.wfile.write(b'{"over":"proxy"}')

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.socket = server_ctx.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        port = server.server_address[1]

        def relay(src, dst):
            try:
                while True:
                    data = src.recv(65536)
                    if not data:
                        break
                    dst.sendall(data)
            except OSError:
                pass
            finally:
                for end in (src, dst):
                    try:
                        end.close()
                    except OSError:
                        pass

        def proxy(scheme):
            listener = socket.create_server(("127.0.0.1", 0))

            def serve():
                while True:
                    try:
                        client, _ = listener.accept()
                    except OSError:
                        return
                    threading.Thread(target=tunnel, args=(client,), daemon=True).start()

            def tunnel(client):
                try:
                    if "https" == scheme:
                        client = proxy_ctx.wrap_socket(client, server_side=True)
                    head = b""
                    while b"\r\n\r\n" not in head:
                        chunk = client.recv(1)
                        if not chunk:
                            raise OSError("closed")
                        head += chunk
                except (OSError, ssl.SSLError):
                    seen.append(scheme + " refused")
                    client.close()
                    return
                lines = head.decode("latin-1").split("\r\n")
                auth = [l.split(":", 1)[1].strip() for l in lines if l.lower().startswith("proxy-authorization:")]
                seen.append(scheme + " " + lines[0] + " " + (auth[0] if auth else "-"))
                upstream = socket.create_connection(("127.0.0.1", port))
                client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                threading.Thread(target=relay, args=(upstream, client), daemon=True).start()
                relay(client, upstream)

            threading.Thread(target=serve, daemon=True).start()
            return listener

        plain = proxy("http")
        secure = proxy("https")
        target = "https://127.0.0.1:%d/cat/c1" % port
        creds = "Basic " + base64.b64encode(b"pu:pw").decode()
        connect = "CONNECT 127.0.0.1:%d HTTP/1.1 %s" % (port, creds)

        def fetch(via, tls=None, extra=None):
            transport_module._pool_close()
            options = dict(extra or {}, base="https://127.0.0.1:%d" % port, auth={"active": False},
                           feature={"retry": {"active": False}})
            if tls is not None:
                options["tls"] = tls
            live_client = ProjectNameSDK(at_path(options))
            live_utility = live_client._utility
            ctx = live_utility.make_context({"opname": "load"}, live_client.get_root_ctx())
            del seen[:]
            return live_utility.fetcher(ctx, target, {
                "method": "GET", "headers": {},
                "proxy": "%s://pu:pw@127.0.0.1:%d" % (via, (plain if "http" == via else secure).getsockname()[1])})

        try:
            monkeypatch.setenv("SSL_CERT_FILE", str(bundle))
            monkeypatch.setenv("REQUESTS_CA_BUNDLE", str(bundle))
            for transport in _transports():
                for via in ("http", "https"):
                    res, err = fetch(via, extra=transport)
                    assert err is None and res["status"] == 200, (via, transport, err)
                    assert res["json"]() == {"over": "proxy"}
                    assert seen == [via + " " + connect, "server /cat/c1"], (via, transport, seen)

            for via in ("http", "https"):
                for tls in ({"ca": server_pem}, {"fingerprint": pin}):
                    res, err = fetch(via, tls)
                    assert err is None and res["status"] == 200, (via, tls, err)
                    assert seen[-1] == "server /cat/c1" and via + " " + connect in seen, (via, tls, seen)

            res, err = fetch("https", {"fingerprint": "00" * 32})
            assert res is None and OPTION["tls.fingerprint"]["path"] in str(err), err
            assert "server /cat/c1" not in seen, seen

            monkeypatch.setenv("SSL_CERT_FILE", str(untrusted))
            for tls in (None, {"fingerprint": pin}):
                res, err = fetch("https", tls)
                assert res is None and err is not None, (tls, res)
                # The proxy notes the refused handshake after the client gives up.
                for _ in range(100):
                    if seen:
                        break
                    threading.Event().wait(0.02)
                assert seen == ["https refused"], (tls, seen)
        finally:
            transport_module._pool_close()
            plain.close()
            secure.close()
            server.shutdown()
            server.server_close()


    # The API's origin redirects; another port is another origin, and records
    # what reaches it. A credential, under any name, is sent to neither that
    # origin nor any hop after it, and a body is not sent on.
    def test_fetcher_redirect_origin(self):
        secret = "REDIRECT-SECRET-q7w3e9r1"
        arrived = []
        bases = {}

        def recorder(where):
            class Handler(http.server.BaseHTTPRequestHandler):
                def log_message(self, *args):
                    pass

                def answer(self):
                    length = int(self.headers.get("Content-Length") or 0)
                    path = self.path.split("?")[0]
                    arrived.append({
                        "line": where + " " + self.command + " " + path,
                        "body": self.rfile.read(length).decode("utf-8"),
                        "headers": {k.lower(): v for k, v in self.headers.items()},
                    })
                    hop = {
                        "/out": (302, bases["other"] + "/landed"),
                        "/out307": (307, bases["other"] + "/landed"),
                        "/chain": (302, bases["other"] + "/in"),
                        "/back": (302, bases["other"] + "/home"),
                        "/home": (302, bases["api"] + "/landed"),
                        "/in": (302, "/landed"),
                        "/in307": (307, "/landed"),
                    }.get(path)
                    out = b"" if hop else b'{"id":"r1"}'
                    self.send_response(hop[0] if hop else 200)
                    if hop:
                        self.send_header("Location", hop[1])
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(out)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(out)

                do_GET = answer
                do_PUT = answer

            return Handler

        servers = {}
        for where in ["api", "other"]:
            servers[where] = http.server.ThreadingHTTPServer(("127.0.0.1", 0), recorder(where))
            threading.Thread(target=servers[where].serve_forever, daemon=True).start()
            bases[where] = "http://127.0.0.1:%d" % servers[where].server_address[1]

        def headers(more=None):
            out = {
                "authorization": "Bearer " + secret,
                "cookie": "sid=" + secret,
                "x-api-key": secret,
                "private-token": "pt-12345",
                # Not a sensitive name: a credential by the value it holds.
                "x-acme-auth": "v1 " + secret,
                "x-tenant": "acme",
            }
            out.update(more or {})
            return out

        credentials = ["authorization", "cookie", "x-api-key", "private-token", "x-acme-auth"]

        # The secret is registered as a caller's is: it is the client's
        # credential, or, where the client takes none, a value to clean.
        keys = credential(secret)

        def fetch(path, fetchdef, cleanactive=True):
            live_client = ProjectNameSDK(at_path(dict(transport, **{
                "base": bases["api"], **keys, "auth": {"active": False},
                "clean": dict({"active": cleanactive}, **({} if keys else {"values": [secret]}))})))
            live_utility = live_client._utility
            ctx = live_utility.make_context({"opname": "load"}, live_client.get_root_ctx())
            del arrived[:]
            res, err = live_utility.fetcher(ctx, bases["api"] + path, fetchdef)
            assert err is None, path + ": " + str(err)
            return res["status"], list(arrived)

        def lines(got):
            return [a["line"] for a in got]

        # From `start` on, no request carries a credential; each still says
        # whose it is, and nothing the client adds quotes the secret.
        def stripped(path, got, start):
            for name in credentials:
                assert name in got[0]["headers"], path + ": the API itself was not sent " + name
            for a in got[start:]:
                for name in credentials:
                    assert name not in a["headers"], path + ": " + a["line"] + " was sent " + name
                assert a["headers"].get("x-tenant") == "acme", path + ": " + a["line"] + " lost x-tenant"
                assert secret not in str(a["headers"]), path + ": " + a["line"] + " was sent the secret"

        try:
            for transport in _transports():
                for cleanactive in [True, False]:
                    path = "/out?api_key=" + secret
                    status, got = fetch(path, {"method": "GET", "headers": headers()}, cleanactive)
                    assert status == 200 and lines(got) == ["api GET /out", "other GET /landed"], lines(got)
                    stripped(path, got, 1)

                status, got = fetch("/chain", {"method": "GET", "headers": headers()})
                assert status == 200 and lines(got) == [
                    "api GET /chain", "other GET /in", "other GET /landed"], lines(got)
                stripped("/chain", got, 1)

                status, got = fetch("/back", {"method": "GET", "headers": headers()})
                assert status == 200 and lines(got) == [
                    "api GET /back", "other GET /home", "api GET /landed"], lines(got)
                stripped("/back", got, 1)

                status, got = fetch("/in", {"method": "GET", "headers": headers()})
                assert status == 200 and lines(got) == ["api GET /in", "api GET /landed"], lines(got)
                for name in credentials + ["x-tenant"]:
                    assert name in got[1]["headers"], "/in: the same origin lost " + name

                def upload(body):
                    return {"method": "PUT", "body": body, "headers": headers({"content-type": "audio/wav"})}

                status, got = fetch("/out307", upload("BODY-" + secret))
                assert status == 307 and lines(got) == ["api PUT /out307"], (status, lines(got))

                status, got = fetch("/in307", upload("BODY-1"))
                assert status == 200 and lines(got) == ["api PUT /in307", "api PUT /landed"], lines(got)
                assert got[1]["body"] == "BODY-1" and got[1]["headers"].get("content-type") == "audio/wav"
        finally:
            for server in servers.values():
                server.shutdown()
                server.server_close()

    def test_fetcher_getonly_guard(self, monkeypatch):
        live_client = ProjectNameSDK(at_path({"base": "http://127.0.0.1:9", "auth": {"active": False}}))
        live_utility = live_client._utility
        ctx = live_utility.make_context({
            "opname": "create",
            "client": live_client,
            "utility": live_utility,
        }, None)
        url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"
        monkeypatch.setenv("VOXGIG_GETONLY_GUARD", "TRUE")

        _, err = live_utility.fetcher(ctx, url, {"method": "POST", "headers": {}})
        assert isinstance(err, ProjectNameError)
        assert err.code == "fetch_getonly_block"
        assert "[GET-ONLY GUARD] blocked POST /planet/p1" in err.msg
        assert "GUARDKEY01" not in err.msg

        _, err = live_utility.fetcher(ctx, url, {"method": "GET", "headers": {}})
        assert err is not None and not isinstance(err, ProjectNameError)

    def test_make_context_basic(self):
        def subject(vin):
            if not isinstance(vin, dict):
                return None
            ctx = utility.make_context(vin, None)
            out = {
                "id": ctx.id,
            }
            if ctx.op is not None:
                out["op"] = {
                    "name": ctx.op.name,
                    "input": ctx.op.input,
                }
            return out

        runsection('makeContext', subject)

    def test_make_fetch_def_basic(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        ctx.spec = ProjectNameSpec({
            "base": "http://localhost:8080",
            "prefix": "/api",
            "path": "items/{id}",
            "suffix": "",
            "params": {"id": "item01"},
            "query": {},
            "headers": {"content-type": "application/json"},
            "method": "GET",
            "step": "start",
        })
        ctx.result = ProjectNameResult({})

        fetchdef, err = utility.make_fetch_def(ctx)
        assert err is None
        assert fetchdef["method"] == "GET"
        url = fetchdef.get("url", "")
        assert "/api/items/item01" in url
        assert fetchdef["headers"]["content-type"] == "application/json"
        assert fetchdef.get("body") is None

    def test_make_fetch_def_with_body(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        ctx.spec = ProjectNameSpec({
            "base": "http://localhost:8080",
            "prefix": "",
            "path": "items",
            "suffix": "",
            "params": {},
            "query": {},
            "headers": {},
            "method": "POST",
            "step": "start",
            "body": {"name": "test"},
        })
        ctx.result = ProjectNameResult({})

        fetchdef, err = utility.make_fetch_def(ctx)
        assert err is None
        assert fetchdef["method"] == "POST"
        body_str = fetchdef.get("body")
        assert isinstance(body_str, str)
        assert '"name"' in body_str

    def test_make_fetch_def_compact_body(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        body = {"thing": {"items": [1, True, {"box": "a  b"}]}}
        ctx.spec = ProjectNameSpec({
            "base": "http://localhost:8080", "prefix": "", "path": "items", "suffix": "",
            "params": {}, "query": {}, "headers": {}, "method": "POST", "step": "start",
            "body": body,
        })
        ctx.result = ProjectNameResult({})

        fetchdef, err = utility.make_fetch_def(ctx)
        assert err is None
        assert fetchdef["body"] == '{"thing":{"items":[1,true,{"box":"a  b"}]}}'
        assert json.loads(fetchdef["body"]) == body

        # A string or bytes on a point that declares no JSON body go as given.
        for given in ['{\n  "box": 1\n}', b'{\n  }']:
            ctx.spec.body = given
            fetchdef, err = utility.make_fetch_def(ctx)
            assert err is None
            assert fetchdef["body"] is given

    def test_make_fetch_def_number_digits(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        body = {"n": [1234567.89, 0.1234567890123456, 9007199254740993]}
        ctx.spec = ProjectNameSpec({
            "base": "http://localhost:8080", "prefix": "", "path": "items", "suffix": "",
            "params": {}, "query": {}, "headers": {}, "method": "POST", "step": "start",
            "body": body,
        })
        ctx.result = ProjectNameResult({})

        fetchdef, err = utility.make_fetch_def(ctx)
        assert err is None
        assert fetchdef["body"] == '{"n":[1234567.89,0.1234567890123456,9007199254740993]}'
        assert json.loads(fetchdef["body"]) == body

    def test_make_options_basic(self):
        def subject(vin):
            if not isinstance(vin, dict):
                vin = {}
            # Test mode, so a case may leave out an option this SDK requires.
            options = dict(vin.get("options") or {})
            place(options, path_of("test.active"), True)
            ctx = utility.make_context({
                "options": options,
                "config": vin.get("config"),
            }, None)
            ctx.client = client
            ctx.utility = utility
            return utility.make_options(ctx)

        runsection('makeOptions', subject)

    def test_make_request_basic(self):
        runsection('makeRequest',
                   lambda ctx: _unwrap(utility.make_request(ctx)))

    def test_make_response_basic(self):
        runsection('makeResponse',
                   lambda ctx: _unwrap(utility.make_response(ctx)))

    def test_make_result_basic(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        ctx.spec = ProjectNameSpec({
            "base": "http://localhost:8080",
            "prefix": "/api",
            "path": "items/{id}",
            "suffix": "",
            "params": {"id": "item01"},
            "query": {},
            "headers": {},
            "method": "GET",
            "step": "start",
        })
        ctx.result = ProjectNameResult({
            "ok": True,
            "status": 200,
            "statusText": "OK",
            "headers": {},
            "resdata": {"id": "item01", "name": "Test"},
        })

        result, err = utility.make_result(ctx)
        assert err is None
        assert result.status == 200

    def test_make_result_no_spec(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        ctx.spec = None
        ctx.result = ProjectNameResult({
            "ok": True,
            "status": 200,
            "statusText": "OK",
            "headers": {},
        })

        _, err = utility.make_result(ctx)
        assert err is not None

    def test_make_result_no_result(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_full_ctx(client, utility)
        ctx.spec = ProjectNameSpec({"step": "start"})
        ctx.result = None

        _, err = utility.make_result(ctx)
        assert err is not None

    def test_make_spec_basic(self):
        setup = spec.get('makeSpec', {}).get('DEF', {}).get('setup', {})
        spec_client = ProjectNameSDK.test(None, setup.get('a') or {})

        def subject(ctx):
            ctx.client = spec_client
            ctx.options = spec_client.options
            return _unwrap(utility.make_spec(ctx))

        runsection('makeSpec', subject)

    def test_make_point_basic(self):
        # Driven from the corpus like every other section (was one
        # hand-written case covering one of this utility's branches; the
        # single-point sanity case is kept below).
        def subject(ctx):
            point, err = utility.make_point(ctx)
            # The corpus asserts refusals by code (`match: {out: {code:
            # ...}}`), so an error is the RESULT here, as in ts where
            # makePoint answers with an Error value.
            return err if err is not None else point

        runsection('makePoint', subject)

    def test_make_point_single(self):
        client = ProjectNameSDK.test(None, None)
        utility = client._utility
        ctx = _make_test_ctx(client, utility)
        point = {
            "parts": ["items", "{id}"],
            "args": {"params": []},
            "params": [],
            "alias": {},
            "select": {},
            "active": True,
            "transform": {},
        }
        ctx.op.points = [point]

        _, err = utility.make_point(ctx)
        assert err is None
        assert ctx.point is not None

    def test_make_url_basic(self):
        def subject(ctx):
            if ctx.result is None:
                ctx.result = ProjectNameResult({})
            return _unwrap(utility.make_url(ctx))

        runsection('makeUrl', subject)

    def test_operator_basic(self):
        def subject(vin):
            if not isinstance(vin, dict):
                vin = {}
            op = ProjectNameOperation(vin)
            return {
                "entity": op.entity,
                "name": op.name,
                "input": op.input,
                "points": op.points,
            }

        runsection('operator', subject)

    def test_param_basic(self):
        # The corpus names the parameter; param takes its record.
        runsection('param', lambda ctx, name=None: utility.param(
            ctx, {"name": name} if isinstance(name, str) else name))

    def test_prepare_auth_basic(self):
        # Read from the config, never from a probe: a probe that finds no
        # credential is the regression this section exists to catch.
        if "auth" not in at_home(shared_config().get("options") or {}):
            pytest.skip("this SDK's config declares no auth, so it places no credential")

        # The case sends its key as given: a scheme that encodes or signs it cannot.
        setup = (spec.get('prepareAuth', {}).get('DEF', {}).get('setup', {}) or {}).get('a') or {}
        sdkopts = keyed(setup, RAW)
        if sdkopts is None:
            pytest.skip(UNKEYED if keyed(setup) is None else UNRAW)
        auth_client = ProjectNameSDK.test(None, sdkopts)

        # The client's own option table, scheme and all. The case's context
        # copied the suite client's table when it was made, so it drops that
        # and reads its client's.
        def subject(ctx):
            ctx.client = auth_client
            ctx.options = None
            ctx.optable = None
            return _unwrap(utility.prepare_auth(ctx))

        # The corpus writes the credential as `headers.authorization`: a
        # PLACEHOLDER each runner points at the container and name this API
        # actually uses.
        cred = _auth_credential(auth_client)
        assert cred is not None, \
            'prepare_auth placed no credential in headers or query'

        # An absent section is runsection's report to make.
        section = spec.get('prepareAuth') if isinstance(spec, dict) else None
        swap = isinstance(section, dict) and (
            'headers' != cred['where'] or 'authorization' != cred['name'])
        original = section['basic'] if swap else None
        if swap:
            section['basic'] = _retarget_auth(original, cred)
        try:
            runsection('prepareAuth', subject)
        finally:
            if swap:
                section['basic'] = original

    def test_prepare_body_basic(self):
        runsection('prepareBody', lambda ctx: utility.prepare_body(ctx))

    def test_prepare_headers_basic(self):
        runsection('prepareHeaders', lambda ctx: utility.prepare_headers(ctx))

    def test_prepare_method_basic(self):
        runsection('prepareMethod', lambda ctx: utility.prepare_method(ctx))

    def test_prepare_params_basic(self):
        runsection('prepareParams', lambda ctx: utility.prepare_params(ctx))

    def test_prepare_path_basic(self):
        runsection('preparePath', lambda ctx: utility.prepare_path(ctx))

    def test_prepare_query_basic(self):
        runsection('prepareQuery', lambda ctx: utility.prepare_query(ctx))

    def test_result_basic_basic(self):
        def subject(ctx):
            result = utility.result_basic(ctx)
            out = {
                "status": result.status,
                "statusText": result.status_text,
            }
            if result.err is not None:
                out["err"] = {
                    "message": str(result.err),
                }
            return out

        runsection('resultBasic', subject)

    def test_result_body_basic(self):
        runsection('resultBody', lambda ctx: utility.result_body(ctx))

    def test_result_headers_basic(self):
        runsection('resultHeaders', lambda ctx: utility.result_headers(ctx))

    def test_transform_request_basic(self):
        runsection('transformRequest',
                   lambda ctx: utility.transform_request(ctx))

    def test_transform_response_basic(self):
        runsection('transformResponse',
                   lambda ctx: utility.transform_response(ctx))

    # A codec section a project's corpus has not pulled yet is skipped, as is
    # one for a codec this SDK was generated without: its model has no such
    # point.
    def _runcodec(self, name, kind, codec, subject):
        section = (spec.get(name) or {}).get(kind) if isinstance(spec, dict) else None
        if section is None:
            pytest.skip("this project's test.json has no %s.%s section" % (name, kind))
        if codec is not None and not callable((utility.codec or {}).get(codec)):
            pytest.skip("this SDK was generated without a %s codec" % codec)
        assert isinstance(section.get("set"), list) and 0 < len(section["set"]), (
            "test corpus section '%s.%s' is EMPTY" % (name, kind))
        return runset(section, subject)

    @pytest.mark.parametrize("kind", ["form", "multipart", "raw"])
    def test_body_codec(self, kind):
        def subject(ctx):
            ctx.reqdata = _sourced(ctx.reqdata)
            ctx.reqmatch = _sourced(ctx.reqmatch)
            ctx.spec = ProjectNameSpec({"headers": {}})
            body = _latin1(utility.prepare_body(ctx))
            ctype = ctx.spec.headers.get("content-type")
            return {"body": body} if ctype is None else {"type": ctype, "body": body}

        boundary = utility.multipart_boundary
        utility.multipart_boundary = lambda _ctx: "BOUNDARY"
        try:
            self._runcodec("prepareBody", kind, None if "raw" == kind else kind, subject)
        finally:
            utility.multipart_boundary = boundary

    def test_resbody_raw(self):
        def subject(ctx):
            ctx.response.body = _sourced(ctx.response.body)
            utility.result_body(ctx)
            transfer = getattr(ctx.ctrl, "transfer", None)
            if isinstance(transfer, dict) and transfer.get("bytes") is not None:
                transfer["bytes"] = _latin1(transfer["bytes"])
            return None

        self._runcodec("resultBody", "raw", "raw", subject)

    def test_fetchdef_encoded(self):
        def subject(ctx):
            ctx.spec.body = _sourced(ctx.spec.body)
            byurl = ProjectNameUtility.copy(utility)
            byurl.make_url = lambda c: (c.spec.url, None)
            ctx.utility = byurl
            fetchdef = _unwrap(byurl.make_fetch_def(ctx))
            return dict(fetchdef, body=_latin1(fetchdef.get("body")))

        self._runcodec("makeFetchDef", "encoded", None, subject)

    def test_clean_binary(self):
        def subject(cctx, val):
            if isinstance(cctx, CtxView):
                ctx = object.__getattribute__(cctx, "_target")
                if ctx.spec is not None:
                    ctx.spec.body = _sourced(ctx.spec.body)
            else:
                ctxmap = _sourced(dict(cctx))
                ctx = utility.make_context(ctxmap, None)
                _enrich(ctxmap, ctx)
                ctx.utility = utility
            if "spec$" == val:
                return utility.clean(ctx, {"headers": ctx.spec.headers, "body": ctx.spec.body})
            return utility.clean(ctx, _sourced(val))

        self._runcodec("clean", "binary", None, subject)

    @pytest.mark.parametrize("kind", ["text", "link"])
    def test_clean(self, kind):
        self._runcodec("clean", kind, None,
                       lambda held: utility.clean(_holding(held), held.get("value")))


# The clean settings a case is written for, whatever this project sets.
CLEANING = {
    "active": True,
    "hint": 0,
    "keys": ["key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
             "credential", "signature"],
    "mask": "[redacted]",
    "min": 4,
}


# A call that holds what a case says it does: its client's clean settings,
# the places of its entity's links, the entity's data, and the answer.
def _holding(held):
    settings = translated({"clean": dict(CLEANING, **(held.get("clean") or {}))})
    return {
        "cleancfg": ProjectNameSDK.test(None, settings).get_root_ctx().cleancfg,
        "reqdata": held.get("reqdata"),
        "result": held.get("result"),
        "response": held.get("response"),
        "out": {},
        "config": {"entity": {"file": {"links": held.get("links")}}},
        "entity": _HeldEntity(held.get("data")),
    }


class _HeldEntity:
    def __init__(self, data):
        self._data = data

    def get_name(self):
        return "file"


# `source$` is a source built by binary.bytes, `bytes$` bytes; both latin1.
# A blob source is a plain one here: the language has no blob.
def _sourced(val):
    if isinstance(val, list):
        return [_sourced(v) for v in val]
    if isinstance(val, dict) and not isinstance(val, CtxView):
        if isinstance(val.get("source$"), str):
            return client.binary.bytes(val["source$"].encode("latin-1"),
                                       {"name": val.get("name"), "type": val.get("type")})
        if isinstance(val.get("bytes$"), str):
            return val["bytes$"].encode("latin-1")
        return {k: _sourced(v) for k, v in val.items()}
    return val


def _latin1(body):
    if isinstance(body, (bytes, bytearray, memoryview)):
        return bytes(body).decode("latin-1")
    return body

