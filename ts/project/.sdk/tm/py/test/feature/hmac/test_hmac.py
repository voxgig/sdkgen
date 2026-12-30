# Behavioural tests for the hmac feature: each request the transport sends is
# signed as the API's scheme describes, afresh on every attempt.

import base64
import hashlib
import hmac as _hmac
import importlib.util
import io
import json
import re
import threading
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote, urlsplit

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.feature.hmac_feature import hmac

from test.runner import at_path, credential


# The vendor's published example request, and the same request as a POST.
VENDOR = {
    "id": "api_0c169931aa624727a6d7202ab1e9d320",
    "secret": "6bf6b48e1794489598bbef89aab69948",
    "nonce": "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67",
    "now": 1664932648,
    "base": "https://api.payconex.net",
    "path": "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1",
    "header": 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", '
              'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", '
              'timestamp="1664932648", '
              'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"',
}

POSTED = {
    "body": '{"url":"https://example.test/hook","events":["payment.created"]}',
    "header": 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", '
              'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", '
              'timestamp="1664932648", '
              'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"',
}

# The vendor's format as the generator compiles it.
VENDOR_FORMAT = {
    "header": "authorization",
    "value": ['Hmac id="', "id", '", nonce="', "nonce", '", timestamp="', "timestamp",
              '", response="', "signature", '"'],
    "sign": ["", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""],
    "digest": "sha256", "decode": "utf8", "output": "hex",
    "body": {"digest": "sha256", "output": "hex"},
    "nonce": {"bytes": 32, "output": "hex"},
    "time": "unix", "path": "path",
}

RFC4231_2 = {
    "key": "Jefe",
    "data": "what do ya want for nothing?",
    "sha256": "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
    "sha512": "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99"
              "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
}


SCHEME = next((s for s in (shared_config().get("schemes") or []) if "hmac" == s.get("kind")), None)

NO_SCHEME = "this SDK's API declares no hmac scheme" if SCHEME is None else None

NO_VENDOR = NO_SCHEME or (None if SCHEME["hmac"] == VENDOR_FORMAT else
                          "this SDK's hmac scheme does not sign as the vendor example does")

HASHES = SCHEME is not None and "bodyhash" in SCHEME["hmac"]["sign"] + SCHEME["hmac"]["value"]

# Whether the project requires the credential of the set the scheme is sent alone in.
REQUIRED = SCHEME is not None and 0 < len(next(
    (s for s in shared_config().get("sets") or [] if 1 == len(s.get("scheme") or [])
     and SCHEME["name"] == s["scheme"][0].get("name")), {}).get("credential") or [])


def without(*names):
    features = shared_config().get("feature") or {}
    missing = next((n for n in names if n not in features), None)
    return None if missing is None else "this SDK was generated without the " + missing + " feature"


def skip_unless(reason):
    return pytest.mark.skipif(reason is not None, reason=reason or "")


def client(feature=None, statuses=None, seam=None, test=True, id=None, secret=None):
    """A client of the hmac scheme, in test mode unless told otherwise, whose
    transport records what it is sent and answers with the statuses given."""
    sent = []
    statuses = statuses or [200]
    lock = threading.Lock()

    def fetch(url, fetchdef):
        with lock:
            sent.append({"url": url, "method": fetchdef.get("method"),
                         "headers": dict(fetchdef.get("headers") or {}), "body": fetchdef.get("body")})
            status = statuses[min(len(sent), len(statuses)) - 1]
        return {"status": status, "statusText": "", "headers": {"content-type": "application/json"},
                "json": lambda: {"id": "i1"}, "body": '{"id":"i1"}'}, None

    system = dict({"fetch": fetch}, **({"now": VENDOR["now"], "nonce": VENDOR["nonce"]}
                                        if seam is None else seam))
    sdk = ProjectNameSDK(at_path({
        "test": {"active": test},
        **credential(VENDOR["id"] if id is None else id,
                     VENDOR["secret"] if secret is None else secret, SCHEME),
        "base": VENDOR["base"], "path": {"prefix": "", "suffix": ""},
        "auth": {"scheme": None if SCHEME is None else SCHEME["name"]},
        "system": system,
        "feature": unmocked({"hmac": {"active": True}} if feature is None else feature),
    }))
    return sdk, sent


def unmocked(feature):
    """Test mode answers from the mock unless the test feature is switched
    off, as these clients' own transport must answer."""
    if "test" not in (shared_config().get("feature") or {}):
        return feature
    if isinstance(feature, list):
        return list(feature) + [{"name": "test", "active": False}]
    return dict({"test": {"active": False}}, **feature)


def signing_as(sdk, fmt):
    """The client signing with the format given in place of its API's."""
    next(f for f in sdk.features if "hmac" == f.name)._format = fmt
    return sdk


def sending_as_transfer(sdk):
    """The client marking each request a transfer, whose redirects the SDK
    follows itself rather than its transport."""
    fetcher = sdk._utility.fetcher
    sdk._utility.fetcher = lambda ctx, url, fetchdef: fetcher(
        ctx, url, dict(fetchdef, transfer={"slot": "", "direction": "read"}))
    return sdk


def signed_parts(req):
    return re.search(r'nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"',
                     req["headers"]["authorization"]).group(1, 2, 3)


def verify(req, secret=VENDOR["secret"]):
    """What hashlib signs for a request the transport received, in the vendor's format."""
    nonce, timestamp, response = signed_parts(req)
    body = req["body"] or ""
    bodyhash = hashlib.sha256(body if isinstance(body, bytes) else body.encode("utf-8")).hexdigest()
    signed = req["method"] + " " + urlsplit(req["url"]).path + "\n" + nonce + "\n" + \
        timestamp + "\n\n" + bodyhash
    assert response == _hmac.new(secret.encode("utf-8"), signed.encode("utf-8"),
                                 hashlib.sha256).hexdigest()
    return nonce


@contextmanager
def serving(redirects=None, seen=None):
    """A local server recording each request into seen: a path in redirects
    answers 307 to its location (/first to /second unless told otherwise),
    anything else 200."""
    seen = [] if seen is None else seen
    redirects = {"/first": "/second"} if redirects is None else redirects

    class Handler(BaseHTTPRequestHandler):
        def _answer(self):
            length = int(self.headers.get("content-length") or 0)
            seen.append({"url": "http://" + self.headers["host"] + self.path,
                         "method": self.command,
                         "headers": {k.lower(): v for k, v in self.headers.items()},
                         "body": self.rfile.read(length) if length else b""})
            if self.path in redirects:
                self.send_response(307)
                self.send_header("location", redirects[self.path])
                self.send_header("content-length", "0")
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", "11")
            self.end_headers()
            self.wfile.write(b'{"id":"i1"}')

        do_GET = do_POST = _answer

        def log_message(self, *_args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield "http://127.0.0.1:%d" % server.server_address[1], seen
    finally:
        server.shutdown()
        server.server_close()


def live_client(base, **system):
    return ProjectNameSDK(at_path({
        "test": {"active": False},
        **credential(VENDOR["id"], VENDOR["secret"], SCHEME),
        "base": base, "path": {"prefix": "", "suffix": ""},
        "auth": {"scheme": SCHEME["name"]},
        "system": system,
        "feature": {"hmac": {"active": True}},
    }))


def transports():
    """The client's own transport, and the opt-in requests one where requests is installed.
    Only a missing requests skips it: the SDK's own module failing to import fails."""
    out = [{}]
    if importlib.util.find_spec("requests") is not None:
        from projectname_sdk.utility.requests_fetch import requests_fetch
        out.append({"fetch": requests_fetch})
    return out


OPS = ["create", "list", "load", "patch", "remove", "update"]


def usable_op(only=OPS):
    """The first operation, of those named, that completes against a plain
    200: with no arguments, else with every path parameter its points declare.
    Where none does, an error not the SDK's own, or nothing tried, fails the
    search."""
    probe, _ = client(feature={})
    entities = shared_config().get("entity") or {}
    failures = []
    for attr in sorted(dir(probe)):
        if not attr[:1].isupper() or not callable(getattr(probe, attr, None)):
            continue
        try:
            inst = getattr(probe, attr)()
        except Exception:
            continue
        name = inst.get_name() if callable(getattr(inst, "get_name", None)) else None
        opdefs = ((entities.get(name) or {}).get("op")) or {}
        for op in (o for o in only if o in opdefs):
            filled = {}
            for point in opdefs[op].get("points") or []:
                for p in ((point or {}).get("args") or {}).get("params") or []:
                    if isinstance((p or {}).get("name"), str):
                        filled[p["name"]] = "p1"
            for match in ({}, filled):
                try:
                    fresh, _ = client(feature={})
                    getattr(getattr(fresh, attr)(), op)(dict(match), {})
                except Exception as err:
                    failures.append(err)
                    continue
                return lambda sdk, attr=attr, op=op, match=match: \
                    getattr(getattr(sdk, attr)(), op)(dict(match), {})
    for err in failures:
        if not getattr(err, "is_sdk_error", False):
            raise err
    assert failures or not any(op in (e.get("op") or {}) for e in entities.values() for op in only), \
        "the search tried none of the operations this SDK declares"
    return None


@skip_unless(NO_VENDOR)
def test_a_get_is_signed_as_the_vendor_example_is():
    sdk, sent = client()
    res = sdk.direct({"method": "GET", "path": VENDOR["path"]})
    assert res["ok"] is True, str(res.get("err"))
    assert sent[0]["headers"]["authorization"] == VENDOR["header"]
    assert sdk._hmac == {"signed": 1, "refused": 0}


@skip_unless(NO_VENDOR)
def test_a_post_hashes_its_body_exactly_as_sent():
    sdk, sent = client()
    res = sdk.direct({"method": "POST", "path": VENDOR["path"], "body": POSTED["body"]})
    assert res["ok"] is True, str(res.get("err"))
    assert sent[0]["body"] == POSTED["body"]
    assert sent[0]["headers"]["authorization"] == POSTED["header"]

    for body in (42, 2.5, True, False):
        sdk, sent = client()
        res = sdk.direct({"method": "POST", "path": VENDOR["path"], "body": body})
        assert res["ok"] is True, str(res.get("err"))
        assert sent[0]["body"] == json.dumps(body)
        verify(sent[0])


@skip_unless(NO_SCHEME)
def test_an_untyped_body_is_signed_with_the_type_it_is_sent_with():
    # The standard library's transport adds no Content-Type of its own, so an
    # untyped body is signed, and sent, with none.
    with serving() as (base, seen):
        sdk = signing_as(live_client(base), dict(
            VENDOR_FORMAT, sign=["", "method", " ", "path", "\n", "contenttype", "\n",
                                 "nonce", "\n", "timestamp", ""]))
        # The request reaches the signer untyped, whatever this SDK's default headers say.
        signing = sdk._utility.fetcher
        sdk._utility.fetcher = lambda ctx, url, fetchdef: signing(ctx, url, dict(
            fetchdef, headers={k: v for k, v in (fetchdef.get("headers") or {}).items()
                               if "content-type" != k.lower()}))
        res = sdk.direct({"method": "POST", "path": "/typed", "body": POSTED["body"]})
        assert res["ok"] is True, str(res.get("err"))
        assert 1 == len(seen)
        sent_type = seen[0]["headers"].get("content-type", "")
        nonce, timestamp, response = signed_parts(seen[0])
        signed = "POST /typed\n" + sent_type + "\n" + nonce + "\n" + timestamp
        assert response == _hmac.new(VENDOR["secret"].encode("utf-8"), signed.encode("utf-8"),
                                     hashlib.sha256).hexdigest()


def test_the_signing_primitive_meets_rfc_4231_test_case_2():
    for digest in ("sha256", "sha512"):
        mac = hmac(digest, RFC4231_2["key"].encode("utf-8"), RFC4231_2["data"].encode("utf-8"))
        assert mac.hex() == RFC4231_2[digest], digest


@skip_unless(NO_SCHEME)
def test_a_hex_key_signs_as_the_bytes_it_spells():
    headers = []
    for secret, decode in ((RFC4231_2["key"], "utf8"), ("4a656665", "hex")):
        sdk, sent = client(secret=secret)
        signing_as(sdk, dict(VENDOR_FORMAT, decode=decode))
        res = sdk.direct({"method": "GET", "path": VENDOR["path"]})
        assert res["ok"] is True, str(res.get("err"))
        assert sdk._hmac == {"signed": 1, "refused": 0}, decode
        verify(sent[0], RFC4231_2["key"])
        headers.append(sent[0]["headers"]["authorization"])
    assert headers[0] == headers[1]


@skip_unless(NO_SCHEME or without("retry"))
def test_a_retry_is_signed_afresh_wherever_hmac_is_activated():
    retry = {"name": "retry", "active": True, "delay": {"min": 1}, "jitter": False}
    signer = {"name": "hmac", "active": True}
    for feature in ([signer, retry], [retry, signer]):
        sdk, sent = client(feature=feature, statuses=[503, 200], seam={"now": VENDOR["now"]})
        res = sdk.direct({"method": "GET", "path": VENDOR["path"]})
        assert res["ok"] is True, str(res.get("err"))
        assert len(sent) == 2
        header = SCHEME["hmac"]["header"]
        assert sent[0]["headers"][header] != sent[1]["headers"][header], "one signature per attempt"
        if NO_VENDOR is None:
            assert verify(sent[0]) != verify(sent[1])
        assert sdk._hmac == {"signed": 2, "refused": 0}


@skip_unless(NO_SCHEME)
def test_a_redirect_on_the_same_origin_is_signed_afresh_for_its_own_path():
    for system in transports():
        with serving() as (base, seen):
            sdk = signing_as(live_client(base, **system), VENDOR_FORMAT)
            res = sdk.direct({"method": "GET", "path": "/first"})
            assert res["ok"] is True, str(res.get("err"))
            assert [urlsplit(req["url"]).path for req in seen] == ["/first", "/second"]
            assert verify(seen[0]) != verify(seen[1])
            assert sdk._hmac == {"signed": 2, "refused": 0}


@skip_unless(NO_SCHEME)
def test_a_redirect_chain_that_has_left_its_first_origin_is_never_signed_again():
    for system, transfer in [(s, False) for s in transports()] + [({}, True)]:
        routes, seen = {}, []
        with serving(routes, seen) as (home, _), serving(routes, seen) as (away, _):
            routes.update({"/first": away + "/second", "/second": "/third",
                           "/third": home + "/fourth"})
            sdk = signing_as(live_client(home, **system), VENDOR_FORMAT)
            if transfer:
                sending_as_transfer(sdk)
            res = sdk.direct({"method": "GET", "path": "/first"})
            assert res["ok"] is True, str(res.get("err"))
            assert [req["url"] for req in seen] == [
                home + "/first", away + "/second", away + "/third", home + "/fourth"]
            verify(seen[0])
            for req in seen[1:]:
                assert VENDOR_FORMAT["header"] not in req["headers"], "signed: " + req["url"]
            assert sdk._hmac == {"signed": 1, "refused": 0}


@skip_unless(NO_SCHEME or without("retry", "idempotency"))
def test_a_retried_write_keeps_its_idempotency_key_and_is_signed_afresh():
    write = usable_op(["create", "update", "remove"])
    if write is None:
        pytest.skip("no write of this SDK completes against a plain 200")
    sdk, sent = client(statuses=[503, 200], seam={"now": VENDOR["now"]}, feature=[
        {"name": "idempotency", "active": True},
        {"name": "retry", "active": True, "delay": {"min": 1}, "jitter": False},
        {"name": "hmac", "active": True},
    ])
    write(sdk)
    assert len(sent) == 2
    keys = [req["headers"].get("Idempotency-Key") for req in sent]
    assert isinstance(keys[0], str) and keys[0] == keys[1], "one key for both"
    header = SCHEME["hmac"]["header"]
    assert sent[0]["headers"][header] != sent[1]["headers"][header], "one signature per attempt"


@skip_unless(NO_SCHEME or without("cache"))
def test_a_response_served_from_the_cache_is_never_signed():
    sdk, sent = client(feature=[{"name": "cache", "active": True, "ttl": 10000},
                                {"name": "hmac", "active": True}])
    sdk.direct({"method": "GET", "path": VENDOR["path"]})
    sdk.direct({"method": "GET", "path": VENDOR["path"]})
    assert len(sent) == 1
    assert sdk._hmac == {"signed": 1, "refused": 0}


@skip_unless(NO_SCHEME)
def test_a_stream_body_is_refused_naming_it_before_it_is_sent():
    if not HASHES:
        pytest.skip("this SDK's hmac scheme does not hash the body")
    for body in (io.BytesIO(b"\x01\x02\x03"), iter([b"\x01", b"\x02\x03"])):
        sdk, sent = client()
        res = sdk.direct({"method": "POST", "path": VENDOR["path"], "body": body})
        assert res["ok"] is False
        assert res["err"].code == "hmac_body"
        assert "a stream body" in str(res["err"])
        assert len(sent) == 0
        assert sdk._hmac == {"signed": 0, "refused": 1}


@skip_unless(NO_SCHEME)
def test_the_time_and_nonce_options_are_read_in_test_mode_only():
    first, first_sent = client()
    second, second_sent = client()
    first.direct({"method": "GET", "path": VENDOR["path"]})
    second.direct({"method": "GET", "path": VENDOR["path"]})
    header = SCHEME["hmac"]["header"]
    assert first_sent[0]["headers"][header] == second_sent[0]["headers"][header]

    live, live_sent = client(test=False)
    live.direct({"method": "GET", "path": VENDOR["path"]})
    assert live_sent[0]["headers"][header] != first_sent[0]["headers"][header]
    assert VENDOR["nonce"] not in live_sent[0]["headers"][header]


@skip_unless(NO_SCHEME)
def test_a_test_client_without_its_credentials_is_sent_unsigned():
    sdk, sent = client(id="", secret="")
    assert sdk.direct({"method": "GET", "path": VENDOR["path"]})["ok"] is True
    assert SCHEME["hmac"]["header"] not in sent[0]["headers"]
    assert sdk._hmac == {"signed": 0, "refused": 0}


# Switched off by name: an empty map keeps a model default that turns it on.
# Where the project requires the credential the client is refused; else it
# sends the request unsigned, and the refusal names the feature.
@skip_unless(NO_SCHEME)
def test_a_live_client_of_the_scheme_without_the_feature_is_refused_only_where_its_credential_is_required():
    if REQUIRED:
        with pytest.raises(Exception, match="hmac_inactive|signs every request"):
            client(test=False, feature={"hmac": {"active": False}})
        return
    sdk, sent = client(test=False, feature={"hmac": {"active": False}}, statuses=[401])
    utility = sdk.get_utility()
    point = {"parts": [], "args": {"params": []}, "params": [], "alias": {}, "transform": {}}
    ctx = utility.make_context({"opname": "list", "point": point}, sdk.get_root_ctx())
    for step in (utility.make_spec, utility.make_request, utility.make_response):
        _, err = step(ctx)
        if err is not None:
            raise err
    assert 1 == len(sent)
    assert SCHEME["hmac"]["header"].lower() not in [str(k).lower() for k in sent[0]["headers"]]
    assert 401 == ctx.result.status
    assert re.search(r": the hmac feature is not active$", str(ctx.result.err)), str(ctx.result.err)
    print("hmac: a client without the feature constructed and its 401 named the feature")


@skip_unless(NO_SCHEME)
def test_neither_a_credential_nor_a_signature_reaches_a_diagnostic():
    canary = {"id": "CANARY-ID-r4t7y1u3i9", "secret": "CANARY-SECRET-o2p5a8s1d4"}
    forms = [f for v in canary.values()
             for f in (v, base64.b64encode(v.encode("utf-8")).decode("ascii"), quote(v, safe=""))]
    records = []

    def sink(rec, *rest):
        records.append(rec)

    feature = {"hmac": {"active": True}}
    if without("log") is None:
        feature["log"] = {"active": True, "logger": {
            level: sink for level in ("trace", "debug", "info", "warn", "error", "fatal")}}
    if without("debug") is None:
        feature["debug"] = {"active": True, "trace": True, "sink": sink}
    if without("audit") is None:
        feature["audit"] = {"active": True, "sink": sink}
    if without("telemetry") is None:
        feature["telemetry"] = {"active": True, "exporter": sink}

    # Each call is answered once with success and once with a failure.
    op = usable_op()
    sdk, sent = client(id=canary["id"], secret=canary["secret"], feature=feature,
                       statuses=[200, 401, 200, 401])
    results = []
    for call in ([] if op is None else [op, op]):
        try:
            results.append(call(sdk))
        except Exception as err:
            results.append(err)
    for body in (None, POSTED["body"]):
        res = sdk.direct({"method": "GET" if body is None else "POST", "path": VENDOR["path"],
                          "body": body})
        results.extend([res, res.get("err")])
    print("hmac: swept %d operation call(s), 2 direct call(s)" % (0 if op is None else 2))

    header = SCHEME["hmac"]["header"]
    assert 0 < len(sent) and all(isinstance(req["headers"].get(header), str) for req in sent)
    if op is not None and 1 < len(feature):
        assert 0 < len(records), "the diagnostics recorded the calls they are swept for"

    def text(value):
        return repr(value) + " " + str(value) + " " + json.dumps(value, default=repr)

    swept = text([records, results, vars(sdk)])
    for value in forms + [req["headers"][header] for req in sent]:
        assert value not in swept, "emitted: " + value
