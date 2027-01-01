# Behavioural tests for the secrets feature (vendored voxgig_sekreto).
#
# The contract under test: the credential OPTION keeps its exact old meaning
# and always wins, because the secrets feature places it FIRST in the
# provider chain (a provider named 'options') - explicit-beats-lookup
# falls out of sekreto's first-hit rule rather than from special-case
# logic. With the feature inactive nothing changes at all. With it active
# and the option unset, the chain (env, dotenv, a custom provider, a
# vault) supplies the credential instead.
#
# Every wire assertion here reads the header A MOCKED TRANSPORT RECEIVES,
# not the options map: the options map cannot tell a suppressed credential
# from a missing one, and the auth-null defect this suite pins was
# invisible to it.
#
# The feature instance is CONSTRUCTED HERE when this SDK was generated
# without the secrets class (the active-path proof cannot depend on the
# project having switched the feature on): `extend` carries it into the
# constructor, where feature_init runs it against the model options like
# any generated feature.
#
# This file lives in the test/feature/ container on purpose: `target add`
# trims it, along with the feature source and the vendored library, for a
# project whose model does not select `secrets`.

import base64
import contextlib
import io
import json
import os
import http.server
import threading
import time
import unittest
import urllib.parse

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.features import _has_feature
from projectname_sdk.feature.secrets_feature import ProjectNameSecretsFeature
from projectname_sdk.schema import OPTION

from test.runner import (
    askable, at_home, at_path, calls, credential as bound, extended_client, keyed, path_of, place,
    scheme_of, set_ids, set_of, slot_ids, walk, UNCALLED, UNKEYED)


ENVPREFIX = "PROJECTENV_TEST_SECRETS_"


# Read from the config, never from a probe: an SDK whose config declares no
# auth places no credential, and these tests assert on the one it places.
NOAUTH = "auth" not in at_home(shared_config().get("options") or {})
placing = pytest.mark.skipif(
    NOAUTH, reason="this SDK's config declares no auth, so it places no credential")

# Where the API's scheme signs, each client is pinned to one placing a key.
keying = pytest.mark.skipif(keyed() is None, reason=UNKEYED)

calling = pytest.mark.skipif(not askable(), reason=UNCALLED)

# The scheme these clients use, the option it reads its credential from, and
# the variable an env provider finds it in.
SCHEME = None if keyed() is None else scheme_of(keyed({}))
CREDID = (slot_ids(SCHEME) or ["apikey"])[0]
CREDENV = ENVPREFIX + CREDID.replace(".", "_").upper()


def cred(value, second=None):
    """The credential at its option, for the scheme these clients use."""
    return bound(value, second, SCHEME)


def cred_option(sdk):
    return walk(sdk.options, path_of(CREDID))


# Where the credential travels, as the scheme places it.
CREDIN = ((SCHEME or {}).get("auth") or {}).get("in") or "header"


def cred_name():
    """The name the credential travels under: the DEFAULT client's
    auth.name, a header's lower-cased as prepare_auth sends it. Read from a
    default client because a test's auth switched off leaves no name to read."""
    default = {"base": "http://localhost:8080", "test": {"active": True}}
    sdk = ProjectNameSDK(keyed(at_path(default)) or at_path(default))
    name = (at_home(sdk.options).get("auth") or {}).get("name")
    if isinstance(name, str) and "" != name:
        return name.lower() if "header" == CREDIN else name
    return "authorization"


CREDNAME = cred_name()


def placed(url, headers):
    """The credential a request carries where the scheme places it. A second
    copy reads as both, joined, so a request still holding the refused one
    fails."""
    headers = headers if isinstance(headers, dict) else {}
    found = []
    if "query" == CREDIN:
        query = url.partition("?")[2] if isinstance(url, str) else ""
        for pair in query.split("&") if "" != query else []:
            key, _, val = pair.partition("=")
            if CREDNAME == urllib.parse.unquote(key):
                found.append(urllib.parse.unquote(val))
    elif "cookie" == CREDIN:
        for piece in str(headers.get("cookie") or "").split(";"):
            key, _, val = piece.strip().partition("=")
            if CREDNAME == key:
                found.append(val)
    elif CREDNAME in headers:
        found.append(str(headers[CREDNAME]))
    return ", ".join(found) if found else None


def cred_form():
    """The form prepare_auth writes, from the DEFAULT client's auth: under
    Basic the token is the key half of the encoded pair, and a prefix is
    space-joined. The query and the cookie take the key as it is."""
    if "header" != CREDIN:
        return ("", False)
    default = {"base": "http://localhost:8080", "test": {"active": True}}
    sdk = ProjectNameSDK(keyed(at_path(default)) or at_path(default))
    auth = at_home(sdk.options).get("auth") or {}
    prefix = auth.get("prefix")
    return (prefix if isinstance(prefix, str) else "", "basic" == (SCHEME or {}).get("kind"))


CREDFORM = cred_form()


def credential(token, secret=""):
    """The header value prepare_auth writes for a token."""
    value = token
    if CREDFORM[1]:
        value = base64.b64encode((token + ":" + secret).encode("utf-8")).decode("ascii")
    return value if "" == CREDFORM[0] else CREDFORM[0] + " " + value


def secrets_sdk(sdkopts):
    """An SDK with the secrets feature ACTIVE.

    When this SDK was generated with the feature, the ordinary factory
    path builds it; otherwise the instance rides in via `extend`, which is
    the constructor's documented adopt path - init and the PreSpec hook
    then run exactly as generated code would run them.
    """
    sdkopts = keyed(at_path(sdkopts)) or at_path(sdkopts)
    if not _has_feature("secrets"):
        sdkopts = dict(sdkopts)
        sdkopts["extend"] = [ProjectNameSecretsFeature()]
    return extended_client(sdkopts)


# Two real listeners: the origin answers the exchange as `answer` says and
# records what else it gets.
@contextlib.contextmanager
def _origins():
    o = {"elsewhere": [], "followed": [], "exchanged": [0], "answer": [307, ""]}

    def _recorder(log, respond, token):
        class _Handler(http.server.BaseHTTPRequestHandler):
            def _any(self):
                raw = self.rfile.read(
                    int(self.headers.get("content-length") or 0))
                if respond(self):
                    return
                log.append((self.command, self.path, raw.decode("utf-8")))
                out = json.dumps({"access_token": token}).encode("utf-8")
                self.send_response(200)
                self.send_header("content-type", "application/json")
                self.send_header("content-length", str(len(out)))
                self.end_headers()
                self.wfile.write(out)

            do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _any

            def log_message(self, *args):
                pass
        return _Handler

    def _exchange(handler):
        if "/api/auth/token" != handler.path:
            return False
        o["exchanged"][0] += 1
        handler.send_response(o["answer"][0])
        handler.send_header("location", o["answer"][1])
        handler.send_header("content-length", "0")
        handler.end_headers()
        return True

    origin = http.server.HTTPServer(
        ("127.0.0.1", 0), _recorder(o["followed"], _exchange, "MOVED01"))
    other = http.server.HTTPServer(
        ("127.0.0.1", 0), _recorder(o["elsewhere"], lambda h: False, "ELSEWHERE01"))
    for srv in (origin, other):
        threading.Thread(target=srv.serve_forever, daemon=True).start()

    o["origin"] = "http://127.0.0.1:%d" % origin.server_port
    o["base"] = o["origin"] + "/api"
    o["away"] = "http://127.0.0.1:%d/api/auth/token" % other.server_port

    try:
        yield o
    finally:
        for srv in (origin, other):
            srv.shutdown()
            srv.server_close()


def _redirect_sdk(o, exchange=None):
    return secrets_sdk({
        "base": o["base"],
        "refresh": "REFRESH01",
        "feature": {"secrets": {
            "active": True,
            "name": "refresh_token",
            # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
            "exchange": dict({"active": True, "url": o["base"] + "/auth/token"}, **(exchange or {})),
        }},
    })


def envchain(extra=None):
    """The feature options most of these tests use: an env provider."""
    secrets = {
        "active": True,
        "providers": [{"kind": "env", "prefix": ENVPREFIX}],
    }
    if extra:
        secrets.update(extra)
    return {"feature": {"secrets": secrets}}


class RecordingTransport:
    """A live-mode system.fetch that records what reaches the wire."""

    def __init__(self):
        self.calls = []

    def __call__(self, url, fetchdef):
        self.calls.append({"url": url, "fetchdef": fetchdef,
                           "auth": placed(url, fetchdef.get("headers"))})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None


class StubFetch:
    """A live-mode system.fetch answering the token endpoint and the API, the
    API by a script of statuses whose last repeats. Each call keeps a copy
    of its headers, since a retry rewrites them in place."""

    def __init__(self, statuses=None, expires=None, tokenok=None, path="auth/token"):
        self.calls = []
        self.path = "/" + path
        self.statuses = statuses or [200]
        self.tokens = ["ACCESS01", "ACCESS02", "ACCESS03"]
        self.issued = 0
        self.apicalls = 0
        # expires_in on each token, when set; past `tokenok` refreshes the
        # token endpoint answers 500.
        self.expires = expires
        self.tokenok = tokenok
        # The token endpoint answers by its text alone, after a byte-order mark.
        self.marked = False

    def __call__(self, url, fetchdef):
        self.calls.append({"url": url, "headers": dict(fetchdef.get("headers") or {}),
                           "auth": placed(url, fetchdef.get("headers")),
                           "body": fetchdef.get("body"), "redirect": fetchdef.get("redirect")})
        if url.endswith(self.path):
            if self.tokenok is not None and self.tokenok <= self.issued:
                return {"status": 500, "statusText": "X", "headers": {},
                        "json": lambda: {}, "body": ""}, None
            token = self.tokens[min(self.issued, len(self.tokens) - 1)]
            self.issued += 1
            payload = {"access_token": token}
            if self.expires is not None:
                payload["expires_in"] = self.expires
            if self.marked:
                return {"status": 200, "headers": {}, "body": "\ufeff" + json.dumps(payload)}, None
            return {"status": 200, "statusText": "OK", "headers": {},
                    "json": lambda: payload, "body": ""}, None
        status = self.statuses[min(self.apicalls, len(self.statuses) - 1)]
        self.apicalls += 1
        return {"status": status, "statusText": "X", "headers": {},
                "json": lambda: {"ok": status < 400}, "body": "{}"}, None

    def api(self):
        return [c for c in self.calls if not c["url"].endswith(self.path)]

    def token(self):
        return [c for c in self.calls if c["url"].endswith(self.path)]

    def answering(self, answer):
        """This transport with a token endpoint `answer` has the last word on:
        given what a refresh sent, it gives the fields it adds, or None to
        refuse it."""
        def fetch(url, fetchdef):
            res, err = self(url, fetchdef)
            if url.endswith(self.path):
                added = answer(json.loads(fetchdef["body"]))
                payload = {} if added is None else {**res["json"](), **added}
                res = {**res, "status": 401 if added is None else 200, "json": lambda: payload}
            return res, err
        return fetch


class HeldBody:
    """An answer's body that counts the times it is let go."""

    def __init__(self):
        self.released = 0

    def read(self, _size=-1):
        return b""

    def close(self):
        self.released += 1


@keying
@placing
class TestSecrets(unittest.TestCase):

    def setUp(self):
        os.environ.pop(CREDENV, None)

    tearDown = setUp

    def _sdk(self, sdkopts):
        transport = RecordingTransport()
        opts = {
            # Concrete base: a live construction must satisfy any server
            # variables a templated base URL declares.
            "base": "http://localhost:8080",
            "system": {"fetch": transport},
        }
        opts.update(sdkopts)
        sdk = secrets_sdk(opts)
        return sdk, transport

    def _send(self, sdk, transport):
        """Resolve through the ENTITY-OP SEAM (the PreSpec feature hook -
        exactly the call every generated entity op emits before
        make_spec), build the request, and put it on the mocked wire."""
        utility = sdk._utility
        ctx = utility.make_context({"opname": "load"}, sdk.get_root_ctx())
        utility.feature_hook(ctx, "PreSpec")

        fetchdef = sdk.prepare({"path": "/"})
        res, err = utility.fetcher(ctx, fetchdef["url"], fetchdef)
        self.assertIsNone(err)
        self.assertEqual(1, len(transport.calls))
        return transport.calls[0]

    def _lastwire(self, sdk, transport):
        """Drive one operation and read the LAST call, so a test can operate
        more than once on the same client."""
        utility = sdk._utility
        ctx = utility.make_context({"opname": "load"}, sdk.get_root_ctx())
        utility.feature_hook(ctx, "PreSpec")

        fetchdef = sdk.prepare({"path": "/"})
        res, err = utility.fetcher(ctx, fetchdef["url"], fetchdef)
        self.assertIsNone(err)
        return transport.calls[-1]

    def assert_credential(self, call, token, secret=""):
        self.assertEqual(credential(token, secret), call["auth"],
                         "expected the %s %s to carry %s" % (CREDIN, CREDNAME, token))

    # --- the chain ---

    def test_option_wins_over_chain(self):
        os.environ[CREDENV] = "ENVKEY01"
        opts = cred("OPTKEY01")
        opts.update(envchain())
        sdk, transport = self._sdk(opts)

        call = self._send(sdk, transport)
        self.assert_credential(call, "OPTKEY01")

        # The explicit option is a real store, not a special case: a
        # directed read names it like any other.
        self.assertEqual(
            "OPTKEY01", sdk._secrets.sekreto().getfrom("options", CREDID))

    def test_env_provider_supplies_the_credential(self):
        os.environ[CREDENV] = "ENVKEY01"
        sdk, transport = self._sdk(envchain())

        call = self._send(sdk, transport)
        self.assert_credential(call, "ENVKEY01")

    def test_a_resolved_key_is_placed_as_prepare_auth_places_it(self):
        os.environ[CREDENV] = "ENVKEY03"
        opts = cred(None, "PASS01")
        opts.update(envchain())
        sdk, transport = self._sdk(opts)

        call = self._send(sdk, transport)
        self.assert_credential(call, "ENVKEY03", "PASS01")

    def test_custom_provider_supplies_the_credential(self):
        # A custom provider is a MAP of callables (the exact parallel of
        # ts's verbatim object-with-functions: python's options clone
        # flattens a class instance, so the map shape is the contract).
        asked = []

        def lookup(name):
            asked.append(name)
            return "CUSTKEY01" if CREDID == name else None

        sdk, transport = self._sdk({
            "feature": {"secrets": {
                "active": True,
                "providers": [{
                    "lookup": lookup,
                    "describe": lambda: "custom:test",
                }],
            }},
        })

        call = self._send(sdk, transport)
        self.assert_credential(call, "CUSTKEY01")
        self.assertEqual(slot_ids(SCHEME), asked)

    # --- miss vs error ---

    def test_a_miss_falls_through_to_no_credential(self):
        # No env var, no option: the chain answers None, and the request
        # goes out UNAUTHENTICATED - a miss is an answer, not a failure.
        sdk, transport = self._sdk(envchain())

        call = self._send(sdk, transport)
        self.assertIsNone(call["auth"])

    def test_a_provider_error_fails_the_op(self):
        # A broken store is NOT a miss: resolution must raise (failing the
        # op at the PreSpec seam), never fall through to an
        # unauthenticated request because a vault was unreachable.
        def broken_lookup(name):
            raise RuntimeError("vault unreachable")

        sdk, _transport = self._sdk({
            "feature": {"secrets": {
                "active": True,
                "providers": [{
                    "lookup": broken_lookup,
                    "describe": lambda: "broken",
                }],
            }},
        })

        utility = sdk._utility
        ctx = utility.make_context({"opname": "load"}, sdk.get_root_ctx())
        with self.assertRaises(RuntimeError):
            utility.feature_hook(ctx, "PreSpec")

    # --- a miss is not a cacheable answer ---

    # sekreto's own rule, which this feature used to override from the
    # layer above: `A miss is never cached: the next read asks again`.
    #
    # DEFAULT caching in both tests below, which is the whole point.
    # `cache: True` is about holding a HIT; holding the settled miss meant
    # the chain was never asked again for the life of the client, so a
    # secret provisioned after startup (a mounted file, a vault policy
    # granted a minute late) was invisible forever.
    def test_a_cached_miss_is_reasked(self):
        state = {"present": False, "calls": 0}

        def lookup(name):
            if CREDID != name:
                return None
            state["calls"] += 1
            return "LATEKEY01" if state["present"] else None

        sdk, transport = self._sdk({
            "feature": {"secrets": {
                "active": True,
                "providers": [{"lookup": lookup, "describe": lambda: "late:test"}],
            }},
        })

        call = self._lastwire(sdk, transport)
        self.assertIsNone(call["auth"],
                          "the chain has nothing yet, so no credential "
                          "should go out")

        asked = state["calls"]
        self.assertLess(0, asked)

        # The secret is provisioned while the client is live.
        state["present"] = True

        call = self._lastwire(sdk, transport)
        self.assert_credential(call, "LATEKEY01")

        self.assertLess(asked, state["calls"],
                        "the MISS was cached: a secret that appears later "
                        "can never be picked up")

    def test_a_cached_hit_is_kept(self):
        # The other half of the same rule: a HIT is still cached by
        # default, so the fix above must not turn every request into a
        # chain walk.
        state = {"calls": 0}

        def lookup(name):
            if CREDID != name:
                return None
            state["calls"] += 1
            return "STABLEKEY01"

        sdk, transport = self._sdk({
            "feature": {"secrets": {
                "active": True,
                "providers": [{"lookup": lookup, "describe": lambda: "counting:test"}],
            }},
        })

        self._lastwire(sdk, transport)
        self._lastwire(sdk, transport)

        self.assertEqual(1, state["calls"],
                         "a hit must be cached under the default cache: True")

    # --- auth switched off ---

    def test_auth_switched_off_still_suppresses_the_credential(self):
        # `auth.active: False` is the documented way to send NO credential,
        # and it must beat BOTH the explicit option and the chain: the
        # feature may hold a resolved value, but prepare_auth honours the
        # switch before it ever reads a credential. Pinned at the
        # transport, where a leak would actually happen.
        os.environ[CREDENV] = "ENVKEY01"
        opts = {**cred("LEAKKEY01"), "auth": {"active": False}}
        opts.update(envchain())
        sdk, transport = self._sdk(opts)

        call = self._send(sdk, transport)
        self.assertIsNone(call["auth"])

        # The switch survives option validation.
        self.assertIs(False, at_home(sdk.options)["auth"]["active"])


if __name__ == "__main__":
    unittest.main()


# ---------------------------------------------------------------------
# Review-hardening pins (vendor-tag rollout, PR review): the exchange
# works with ORDINARY options (no custom transport: the SDK's own default
# transport carries the refresh), and an uncached miss retracts the
# credential.

class _TokenEndpoint(http.server.BaseHTTPRequestHandler):
    refresh_seen = None

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("content-length") or 0))
        try:
            body = json.loads(raw.decode("utf-8"))
        except Exception:
            body = {}
        _TokenEndpoint.refresh_seen = body.get("refresh_token")
        out = json.dumps({"access_token": "RAWTOK01"}).encode("utf-8")
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass


@keying
@placing
class TestSecretsReviewPins(unittest.TestCase):

    def test_exchange_uses_the_default_transport_and_marshals_the_body(self):
        # A refresh token full of JSON-hostile characters must arrive at
        # the endpoint as its literal value, through the SDK's default
        # transport - ordinary options carry no system.fetch for it.
        tricky = 're"fresh\\to\nken'
        _TokenEndpoint.refresh_seen = None

        srv = http.server.HTTPServer(("127.0.0.1", 0), _TokenEndpoint)
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        try:
            # NO system.fetch anywhere: with the seam set, the refresh
            # rightly prefers it - the point of this pin is the OTHER
            # case, ordinary options, where the default transport must
            # carry the exchange. Only PreSpec runs, so no API call ever
            # leaves; the one HTTP request is the refresh.
            base = "http://127.0.0.1:%d/api" % srv.server_port
            sdk = secrets_sdk({
                "base": base,
                "refresh": tricky,
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                    "exchange": {"active": True, "url": base + "/auth/token"},
                }},
            })

            utility = sdk._utility
            ctx = utility.make_context({"opname": "load"}, sdk.get_root_ctx())
            utility.feature_hook(ctx, "PreSpec")

            self.assertEqual(tricky, _TokenEndpoint.refresh_seen)
            self.assertEqual("RAWTOK01", sdk._secrets.credential())
        finally:
            srv.shutdown()
            srv.server_close()

    def test_auth_switched_off_refreshes_no_token_at_all(self):
        # Auth switched off SUPPRESSES THE REFRESH, not just the retry.
        #
        # resolve() runs before _with_refresh's suppression check, so the
        # refresh token used to go to the token endpoint in a request body
        # even here. Stopping the retry does not unsend it - and only the
        # token endpoint can see this, which is why the API-header
        # assertion above is not enough.
        tricky = "REFRESH01"
        _TokenEndpoint.refresh_seen = None

        srv = http.server.HTTPServer(("127.0.0.1", 0), _TokenEndpoint)
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        try:
            sdk = secrets_sdk({
                "base": "http://127.0.0.1:%d/api" % srv.server_port,
                "auth": {"active": False},
                "refresh": tricky,
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "exchange": {"active": True},
                }},
            })

            utility = sdk._utility
            ctx = utility.make_context({"opname": "load"}, sdk.get_root_ctx())
            utility.feature_hook(ctx, "PreSpec")

            self.assertIsNone(_TokenEndpoint.refresh_seen,
                              "auth off suppressed the credential but the "
                              "refresh token was still POSTed to the "
                              "exchange endpoint")
        finally:
            srv.shutdown()
            srv.server_close()

    # Real listeners and the default transport: a stub follows nothing.
    def test_a_redirect_answering_the_exchange_is_a_failure(self):
        with _origins() as o:
            answers = [[307, o["away"]], [308, o["away"]], [302, o["away"]],
                       [307, "/api/moved/token"]]
            allowed = []
            refused = 0

            for case in answers:
                o["answer"][:] = case

                res = _redirect_sdk(o).direct({"path": "/thing"})
                err = res.get("err") if isinstance(res, dict) else None
                message = str(res if err is None else err)

                if ("token exchange failed: %d from %s/auth/token"
                        % (case[0], o["base"])) in message:
                    refused += 1
                else:
                    allowed.append("%d to %s: %s" % (case[0], case[1], message))

            print("secrets: exchange refused %d redirect(s), %d followed"
                  % (refused, len(o["elsewhere"]) + len(o["followed"])))

            self.assertEqual([], o["elsewhere"], "the exchange reached another origin")
            self.assertEqual([], o["followed"], "a request followed a refused exchange")
            self.assertEqual([], allowed, "a redirect was not a failed exchange")
            self.assertEqual(len(answers), refused)

    def test_with_the_option_a_redirect_on_the_exchange_s_own_origin_is_followed(self):
        with _origins() as o:
            # Each case: the status, the Location, and the path the exchange is
            # asked again at, or None where the redirect is refused.
            cases = [
                (307, "/api/moved/token", "/api/moved/token"),
                (308, o["origin"] + "/api/moved/token", "/api/moved/token"),
                # A Location of a query alone keeps the path that answered.
                (307, "?step=2", "/api/auth/token?step=2"),
                (307, o["away"], None),
                (302, "/api/moved/token", None),
                (307, "/api/auth/token", None),
            ]

            wrong = []
            followed = refused = looped = 0

            for status, location, path in cases:
                o["answer"][:] = [status, location]
                o["followed"].clear()
                o["exchanged"][0] = 0

                sdk = _redirect_sdk(o, {"redirect": "same-origin"})
                res = sdk.direct({"path": "/thing"})
                err = res.get("err") if isinstance(res, dict) else None
                message = str(res if err is None else err)
                seen = "%d to %s: %s %s" % (status, location, message, o["followed"])

                if path is not None:
                    first = o["followed"][0] if o["followed"] else None
                    called = (isinstance(res, dict) and res.get("ok") is True
                              and 2 == len(o["followed"]))
                    if (first is not None
                            and ("POST", path) == first[:2]
                            and {"refresh_token": "REFRESH01"} == json.loads(first[2])
                            and "MOVED01" == sdk._secrets.credential()
                            and called):
                        followed += 1
                    else:
                        wrong.append(seen)
                elif 0 == len(o["followed"]) and (
                        "token exchange failed: %d from %s/auth/token"
                        % (status, o["base"])) in message:
                    refused += 1
                else:
                    wrong.append(seen)

                if "/api/auth/token" == location:
                    looped = o["exchanged"][0]

            print("secrets: exchange opt-in followed %d redirect(s) on its own "
                  "origin, refused %d, %d elsewhere"
                  % (followed, refused, len(o["elsewhere"])))

            self.assertEqual([], o["elsewhere"], "the exchange reached another origin")
            self.assertEqual([], wrong)
            self.assertEqual(3, followed)
            self.assertEqual(3, refused)
            # A redirect to itself is followed five times and no more.
            self.assertEqual(6, looped)

    def test_an_exchange_answered_by_its_text_alone_is_read_past_a_byte_order_mark(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            stub = StubFetch()
            stub.marked = True
            sdk = secrets_sdk({
                "base": "http://exchange.test/api",
                **cred(None, "PASS01"),
                "system": {"fetch": stub},
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                    "exchange": {"active": True},
                }},
            })

            sdk.direct({"path": "/thing"})

            self.assertEqual([credential("ACCESS01", "PASS01")], [call["auth"] for call in stub.api()])
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_a_token_refreshed_on_a_refusal_is_placed_as_prepare_auth_places_it(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            stub = StubFetch([401, 200])
            sdk = secrets_sdk({
                "base": "http://exchange.test/api",
                **cred(None, "PASS01"),
                "system": {"fetch": stub},
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                    "exchange": {"active": True},
                }},
            })

            sdk.direct({"path": "/thing"})

            api = stub.api()
            self.assertEqual(2, len(api), "expected the request to be retried")
            self.assertEqual(credential("ACCESS01", "PASS01"), api[0]["auth"])
            self.assertEqual(credential("ACCESS02", "PASS01"), api[1]["auth"])
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    # A body that is read once goes out again only from a fresh copy; the calls
    # after it carry the renewed token either way.
    def test_a_refused_stream_goes_out_again_from_a_fresh_copy_or_not_at_all(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"

        def sent(**given):
            stub, bodies = StubFetch([401, 200]), []

            def fetch(url, fetchdef):
                if not url.endswith(stub.path):
                    body = fetchdef.get("body", "none")
                    bodies.append(body.read() if hasattr(body, "read") else body)
                return stub(url, fetchdef)

            sdk = secrets_sdk({
                "base": "http://exchange.test/api",
                "system": {"fetch": fetch},
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                    "exchange": {"active": True},
                }},
            })
            ctx = sdk._utility.make_context({"opname": "direct"}, sdk.get_root_ctx())
            fetchdef = {**sdk.prepare({"path": "/thing"}), "method": "PUT", **given}
            res, err = sdk._utility.fetcher(ctx, fetchdef["url"], fetchdef)
            return sdk, stub, bodies, res, err

        try:
            _, stub, bodies, res, err = sent(body=io.BytesIO(b"FILE"), reopen=lambda: io.BytesIO(b"FILE"))
            self.assertIsNone(err)
            self.assertEqual((200, [b"FILE", b"FILE"], 2), (res["status"], bodies, len(stub.token())))
            self.assertEqual(credential("ACCESS02"), stub.api()[1]["auth"])

            sdk, stub, bodies, _, err = sent(body=io.BytesIO(b"FILE"))
            self.assertEqual(("binary_source_spent", [b"FILE"], 2),
                             (getattr(err, "code", None), bodies, len(stub.token())))
            self.assertIn("(status 401)", str(err))
            sdk.direct({"path": "/thing"})
            self.assertEqual(2, len(stub.token()))
            self.assertEqual(credential("ACCESS02"), stub.api()[1]["auth"])

            _, _, bodies, res, _ = sent()
            self.assertEqual((200, ["none", "none"]), (res["status"], bodies))
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    # Whichever scheme the client chose, the re-placed token is what
    # prepare_auth places with it as the credential.
    def test_a_token_refreshed_on_a_refusal_is_re_placed_as_prepare_auth_places_it_for_the_same_options(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            def where(scheme):
                return ((scheme or {}).get("auth") or {}).get("in") or "header"

            schemes = shared_config().get("schemes") or []
            auths = [{}] + [{"scheme": s.get("name")} for s in schemes
                            if "" != s.get("name") and SCHEME != s
                            and s.get("kind") in ("apikey", "bearer", "basic")
                            and where(s) == where(schemes[0])]
            for auth in auths:
                chosen = next((s for s in schemes if auth.get("scheme") == s.get("name")), None) \
                    or SCHEME
                sdkopts = {**bound(None, "PASS01", chosen), "auth": auth}
                stub = StubFetch([401, 200])
                secrets_sdk({
                    **sdkopts,
                    "base": "http://exchange.test/api",
                    "system": {"fetch": stub},
                    "feature": {"secrets": {
                        "active": True,
                        "name": "refresh_token",
                        "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                        "exchange": {"active": True},
                    }},
                }).direct({"path": "/thing"})

                keyopts = {**sdkopts, **bound("ACCESS02", "PASS01", chosen)}
                fetchdef = ProjectNameSDK.test(None, keyed(at_path(keyopts)) or at_path(keyopts)) \
                    .prepare({"path": "/"})

                api = stub.api()
                self.assertEqual(2, len(api), "expected the request to be retried")
                self.assertEqual(placed(fetchdef["url"], fetchdef["headers"]),
                                 api[1]["auth"],
                                 "auth " + str(auth) + ": the re-placed token differs from prepare_auth's")
            print("secrets: re-placed %d refreshed token(s) in the %s as prepareAuth places one"
                  % (len(auths), CREDIN))
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    # A project's own hook rewrites what prepare_auth placed, so a request
    # carries its token in no form the feature writes. Each call begins with a
    # token the API has ended.
    def test_a_refusal_of_a_credential_a_hook_rewrote_refreshes_the_token(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            stub = StubFetch()
            taken = [None]

            def fetch(url, fetchdef):
                res, err = stub(url, fetchdef)
                carried = placed(url, fetchdef["headers"]) or ""
                if not url.endswith(stub.path) and not carried.endswith(taken[0]):
                    res = {**res, "status": 401}
                return res, err

            sdk = secrets_sdk({
                "base": "http://exchange.test/api",
                **cred("STALE01"),
                "system": {"fetch": fetch},
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                    # Pinned, since a scheme holding `refresh` is exchanged
                    # where its definition says.
                    "exchange": {"active": True, "url": "http://exchange.test/api/auth/token"},
                }},
            })

            send = sdk._utility.fetcher

            def rewriting(ctx, url, fetchdef):
                headers = fetchdef["headers"]
                carried = placed(url, headers)
                for name, value in headers.items():
                    headers[name] = str(value).replace(carried, "hook." + carried)
                return send(ctx, url.replace(carried, "hook." + carried), fetchdef)

            sdk._utility.fetcher = rewriting

            for nth, held in enumerate(["STALE01", "ACCESS01"], 1):
                taken[0] = credential("ACCESS0%d" % nth)
                res = sdk.direct({"path": "/thing"})
                sent = [call["auth"] for call in stub.api()]
                self.assertIs(True, res.get("ok"), "call %d failed, having sent %s" % (nth, sent))
                self.assertEqual(["hook." + credential(held), taken[0]], sent[-2:])
                self.assertEqual(nth, len(stub.token()))
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_a_token_past_its_expires_in_is_renewed_before_it_is_sent(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            def exchange_sdk(stub):
                return secrets_sdk({
                    "base": "http://exchange.test/api",
                    "system": {"fetch": stub},
                    "feature": {"secrets": {
                        "active": True,
                        "name": "refresh_token",
                        "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                        "exchange": {"active": True},
                    }},
                })

            lasting = StubFetch(expires=3600)
            held = exchange_sdk(lasting)
            held.direct({"path": "/one"})
            held.direct({"path": "/two"})
            self.assertEqual(1, len(lasting.token()), "a token still in its life was refreshed")

            stub = StubFetch(expires=1)
            sdk = exchange_sdk(stub)
            sdk.direct({"path": "/one"})
            before = len(stub.token())

            time.sleep(1.1)
            sdk.direct({"path": "/two"})

            renewed = len(stub.token()) - before
            self.assertGreater(renewed, 0, "an expired token went out instead of a new one")
            for call in stub.token():
                self.assertIn("REFRESH01", str(call["body"]))
            self.assertEqual(2, len(stub.api()), "the renewal waited for a refusal")
            self.assertEqual(credential("ACCESS0%d" % len(stub.token())),
                             stub.api()[1]["auth"])
            print("secrets: refresh grant renewed %d token(s) on expiry" % renewed)
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_a_new_refresh_token_an_answer_gives_is_the_one_sent_next_until_the_store_changes_its_own(self):
        def exchange_sdk(fetch, extra):
            return secrets_sdk({
                "base": "http://exchange.test/api",
                "system": {"fetch": fetch},
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                    "exchange": {"active": True},
                    **extra,
                }},
            })

        def store(token):
            os.environ[ENVPREFIX + "REFRESH_TOKEN"] = token

        # What each refresh sends a token endpoint that takes each refresh token
        # once, and answers with the next.
        def rotated(cache):
            takes = ["REFRESH01"]
            sent = []

            def rotate(body):
                sent.append(body["refresh_token"])
                if takes[-1] != sent[-1]:
                    return None
                takes.append("ROTATED0%d" % len(sent))
                return {"refresh_token": takes[-1]}

            store("REFRESH01")
            stub = StubFetch([401, 200, 401, 200, 401, 200])
            sdk = exchange_sdk(stub.answering(rotate), {"cache": cache})

            def direct(path):
                res = sdk.direct({"path": path})
                self.assertIs(True, res.get("ok"), "%s, cache %s: sent %s" % (path, cache, sent))

            direct("/one")
            direct("/two")
            self.assertEqual(["REFRESH01", "ROTATED01", "ROTATED02"], sent, "cache %s" % cache)
            said = sdk._utility.clean(sdk.get_root_ctx(), "sent ROTATED01, then ROTATED02")
            self.assertNotIn("ROTATED0", said, "the clean registry lacks a new refresh token")

            if not cache:
                store("REFRESH02")
                takes.append("REFRESH02")
                direct("/three")
            return sent[1:]

        try:
            held, uncached = rotated(True), rotated(False)
            self.assertEqual("REFRESH02", uncached[2])

            # What each kind of request sends next, by what the answer holds.
            store("REFRESH01")
            kept = 0
            for request, answer, following in [
                    ("refresh", {"refresh": "NEXT01"}, "NEXT01"),
                    ("refreshToken", {"refreshToken": "NEXT01", "refresh_token": "OTHER01"}, "NEXT01"),
                    ("refreshToken", {"refresh_token": "NEXT01"}, "NEXT01"),
                    ("refresh_token", {"refresh_token": ""}, "REFRESH01"),
                    ("api_key", {"api_key": "OTHER01", "refresh_token": "OTHER01"}, "REFRESH01")]:
                stub = StubFetch([401, 200])
                exchange_sdk(stub.answering(lambda _body: answer),
                             {"exchange": {"active": True, "request": request}}) \
                    .direct({"path": "/thing"})
                self.assertEqual([{request: "REFRESH01"}, {request: following}],
                                 [json.loads(call["body"]) for call in stub.token()],
                                 "%s answered %s" % (request, answer))
                kept += "REFRESH01" == following

            print("secrets: rotated refresh tokens: sent next %d of 2, with cache off %d of 2, "
                  "a changed store's %d of 1, another kind's kept %d of 2"
                  % (len(held), len(uncached[:2]), len(uncached[2:]), kept))
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_exchange_url_is_the_token_endpoint_and_a_relative_one_is_refused(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            def exchange_sdk(stub, exchange):
                return secrets_sdk({
                    "base": "http://exchange.test/api",
                    "system": {"fetch": stub},
                    "feature": {"secrets": {
                        "active": True,
                        "name": "refresh_token",
                        "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                        "exchange": dict({"active": True}, **exchange),
                    }},
                })

            url = "https://auth.example.com/auth/token"
            stub = StubFetch()
            exchange_sdk(stub, {"url": url, "path": "not/here"}).direct({"path": "/thing"})

            self.assertEqual([url], [c["url"] for c in stub.token()])
            self.assertEqual(1, len(stub.api()))
            self.assertTrue(stub.api()[0]["url"].startswith("http://exchange.test/api/"),
                            "the API left the base: " + stub.api()[0]["url"])
            self.assertEqual(credential("ACCESS01"), stub.api()[0]["auth"])

            refused = 0
            for bad in ["auth/token", "/auth/token", "ftp://auth.example.com/token",
                        "https://", "auth.example.com/token", "http://?x"]:
                message = ""
                try:
                    exchange_sdk(StubFetch(), {"url": bad})
                except Exception as err:
                    message = str(err)
                self.assertTrue("feature.secrets" in message and ("url:" + bad) in message,
                                "exchange.url %r was not refused at construction: %s"
                                % (bad, message))
                refused += 1

            print("secrets: exchange.url refreshed %d token(s) at its endpoint, and "
                  "construction refused %d url(s)" % (len(stub.token()), refused))
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_a_refreshed_token_is_held_by_the_feature_not_the_options(self):
        # client.options returns what the caller set, and the clean
        # registry, not the options, masks every token refreshed.
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            # Refused once, so the client refreshes twice.
            stub = StubFetch([401, 200])
            sdk = secrets_sdk({
                "base": "http://exchange.test/api",
                "system": {"fetch": stub},
                "feature": {"secrets": {
                    "active": True,
                    "name": "refresh_token",
                    "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                    "exchange": {"active": True},
                }},
            })

            sdk.direct({"path": "/thing"})

            api = stub.api()
            self.assertEqual(2, len(api), "expected the request to be retried")
            self.assertEqual(credential("ACCESS02"), api[1]["auth"])
            self.assertEqual("ACCESS02", sdk._secrets.credential())

            held = json.dumps(sdk.options, default=str)
            for secret in ("REFRESH01", "ACCESS01", "ACCESS02"):
                self.assertNotIn(secret, held, "client.options carries " + secret)

            said = sdk._utility.clean(sdk.get_root_ctx(), "refreshed ACCESS01, then ACCESS02")
            self.assertNotRegex(said, "ACCESS0[12]", "the clean registry lost a refreshed token")
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_a_supplied_fetch_is_asked_not_to_follow_the_exchange(self):
        calls = []

        def fetch(url, fetchdef):
            calls.append({"url": url, "fetchdef": dict(fetchdef)})
            return {"status": 307, "statusText": "Temporary Redirect",
                    "headers": {"location": "http://other.test/api/auth/token"},
                    "json": lambda: {}, "body": ""}, None

        sdk = secrets_sdk({
            "base": "http://exchange.test/api",
            "refresh": "REFRESH01",
            "system": {"fetch": fetch},
            "feature": {"secrets": {
                "active": True,
                "name": "refresh_token",
                # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                "exchange": {"active": True, "url": "http://exchange.test/api/auth/token"},
            }},
        })

        res = sdk.direct({"path": "/thing"})
        err = res.get("err") if isinstance(res, dict) else None

        self.assertEqual(1, len(calls), "a redirect was followed through system.fetch")
        self.assertEqual("http://exchange.test/api/auth/token", calls[0]["url"])
        self.assertEqual("manual", calls[0]["fetchdef"].get("redirect"))
        self.assertIn(
            "token exchange failed: 307 from http://exchange.test/api/auth/token",
            str(err))

    # An answer the exchange or its retry does not hand on is let go once: a
    # refusal retried, a refresh refused, a hop followed, an answer beside an
    # error. One handed on, or read for its token, is not.
    def test_an_answer_the_exchange_or_its_retry_does_not_hand_on_is_let_go_once(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            def held(fetch, exchange):
                seen = []

                def counting(url, fetchdef):
                    res, err = fetch(url, fetchdef)
                    if res is not None:
                        body = HeldBody()
                        res["body"] = body
                        path = url.replace("http://exchange.test/api", "").split("?")[0]
                        seen.append((str(res["status"]) + " " + path, body))
                    return res, err

                secrets_sdk({
                    "base": "http://exchange.test/api",
                    # The project may give every client a prefix, which the
                    # paths below leave out.
                    "path": {"prefix": ""},
                    "system": {"fetch": counting},
                    "feature": {"secrets": {
                        "active": True,
                        "name": "refresh_token",
                        "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                        "exchange": exchange,
                    }},
                }).direct({"path": "/thing"})
                return [name + ": " + str(body.released) for name, body in seen]

            moved = StubFetch()

            def movedfetch(url, fetchdef):
                if url.endswith("/auth/token"):
                    return {"status": 307, "statusText": "Temporary Redirect",
                            "headers": {"location": "/api/moved/token"}}, None
                return moved(url.replace("/moved/token", "/auth/token"), fetchdef)

            beside = StubFetch()

            def besidefetch(url, fetchdef):
                res, err = beside(url, fetchdef)
                if url.endswith("/auth/token"):
                    return res, "read: connection reset by peer"
                return res, err

            got = {
                "retried": held(StubFetch([401, 200]), {"active": True}),
                "refused": held(StubFetch([401], tokenok=1), {"active": True}),
                "moved": held(movedfetch, {"active": True, "redirect": "same-origin"}),
                "beside": held(besidefetch, {"active": True}),
            }
            self.assertEqual({
                "retried": ["200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0",
                            "200 /thing: 0"],
                "refused": ["200 /auth/token: 0", "401 /thing: 0", "500 /auth/token: 1"],
                "moved": ["307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 0"],
                "beside": ["200 /auth/token: 1"],
            }, got, "the answers were let go %s time(s)" % got)
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    # An exchange answer json() does not read is let go once, its token taken
    # or not, and a body that is data is let go to no harm.
    def test_an_exchange_answer_json_does_not_read_is_let_go_once(self):
        class HeldData(dict):
            def __init__(self, *args, **kw):
                super().__init__(*args, **kw)
                self.released = 0

            def close(self):
                self.released += 1

        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        try:
            def answering(body, with_json=False):
                stub = StubFetch()

                def fetch(url, fetchdef):
                    res, err = stub(url, fetchdef)
                    if url.endswith("/auth/token"):
                        if not with_json:
                            del res["json"]
                        res["body"] = body
                    return res, err

                secrets_sdk({
                    "base": "http://exchange.test/api",
                    "system": {"fetch": fetch},
                    "feature": {"secrets": {
                        "active": True,
                        "name": "refresh_token",
                        "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                        "exchange": {"active": True},
                    }},
                }).direct({"path": "/thing"})
                return stub, body

            shapes = {
                "a reader": answering(HeldBody()),
                "data": answering(HeldData(access_token="ACCESS01")),
                "read by its json": answering(HeldBody(), True),
            }
            self.assertEqual(credential("ACCESS01"), shapes["data"][0].api()[0]["auth"])
            got = {shape: body.released for shape, (_stub, body) in shapes.items()}
            self.assertEqual({"a reader": 1, "data": 1, "read by its json": 0}, got,
                             "the answers were let go %s time(s)" % got)
        finally:
            os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def test_uncached_miss_retracts_the_credential(self):
        # `cache: False` re-asks the chain per operation; when a provider
        # that answered once reports a MISS (a revoked secret), the value
        # this feature wrote must stop going out on the wire.
        state = {"have": True}

        def lookup(name):
            return "REVOCABLE01" if state["have"] and CREDID == name else None

        sdk, transport = self._pair({
            "feature": {"secrets": {
                "active": True,
                "cache": False,
                "providers": [{"lookup": lookup, "describe": lambda: "revocable"}],
            }},
        })

        call = self._wire(sdk, transport)
        self.assert_credential(call, "REVOCABLE01")

        state["have"] = False
        call = self._wire(sdk, transport)
        self.assertEqual("", str(call["auth"] or ""),
                         "after the chain reports a miss, the retracted "
                         "credential must not go out")

    # Local mirrors of TestSecrets' helpers (kept self-contained so this
    # class needs none of its state).
    def _pair(self, sdkopts):
        transport = RecordingTransport()
        opts = {
            "base": "http://localhost:8080",
            "system": {"fetch": transport},
        }
        opts.update(sdkopts)
        return secrets_sdk(opts), transport

    def _wire(self, sdk, transport):
        utility = sdk._utility
        ctx = utility.make_context({"opname": "load"}, sdk.get_root_ctx())
        utility.feature_hook(ctx, "PreSpec")
        fetchdef = sdk.prepare({"path": "/"})
        res, err = utility.fetcher(ctx, fetchdef["url"], fetchdef)
        self.assertIsNone(err)
        return transport.calls[-1]

    def assert_credential(self, call, token):
        self.assertEqual(credential(token), call["auth"],
                         "expected the %s %s to carry %s" % (CREDIN, CREDNAME, token))


# Off by the config where it declares no auth, else by the auth.active
# option: either way the feature places no credential, refreshes no token and
# retries nothing.
AUTHOFF = ("config", {}) if NOAUTH else ("option", {"auth": {"active": False}})


_CLIENTID = "CLIENT01"
# Each half is form-encoded before the pair is joined: the colon, the slash
# and the space must not reach the Basic value as they are.
_CLIENTSECRET = "S3CR:ET/01 x"
_PAIR = base64.b64encode(b"CLIENT01:S3CR%3AET%2F01+x").decode("ascii")
_GRANT = "grant_type=client_credentials"


@keying
@placing
class TestSecretsClientCredentials(unittest.TestCase):

    seen = {"refreshed": 0, "refusal": 0, "expiry": 0, "getonly": 0, "leaks": 0}

    def setUp(self):
        os.environ[ENVPREFIX + "CLIENT_ID"] = _CLIENTID
        os.environ[ENVPREFIX + "CLIENT_SECRET"] = _CLIENTSECRET

    def tearDown(self):
        os.environ.pop(ENVPREFIX + "CLIENT_ID", None)
        os.environ.pop(ENVPREFIX + "CLIENT_SECRET", None)

    @classmethod
    def tearDownClass(cls):
        seen = cls.seen
        print("secrets: client credentials grant refreshed %d token(s), renewed %d on a refusal "
              "and %d on expiry, refused %d under GET-only, %d leak(s)"
              % (seen["refreshed"], seen["refusal"], seen["expiry"], seen["getonly"], seen["leaks"]))

    def _sdk(self, stub, exchange=None, base="http://grant.test/api", sdkopts=None):
        opts = {
            **(sdkopts or {}),
            "base": base,
            "feature": {"secrets": {
                "active": True,
                "providers": [{"kind": "env", "prefix": ENVPREFIX}],
                "exchange": dict({"active": True, "grant": "client_credentials"},
                                 **(exchange or {})),
            }},
        }
        if stub is not None:
            opts["system"] = {"fetch": stub}
        return secrets_sdk(opts)

    def _granted(self, stub, body, pair=_PAIR):
        """Every refresh was the grant: this form body, and the client's own
        Basic credentials."""
        for call in stub.token():
            self.assertEqual("application/x-www-form-urlencoded",
                             call["headers"].get("content-type"))
            self.assertEqual("Basic " + pair, call["headers"].get("authorization"))
            self.assertEqual(body, call["body"])
            self.assertEqual("manual", call["redirect"])
        TestSecretsClientCredentials.seen["refreshed"] += len(stub.token())

    def test_the_grant_posts_a_form_body_with_basic_client_authentication(self):
        stub = StubFetch()
        self._sdk(stub, sdkopts={"client": {"scope": "payments:read accounts"}}) \
            .direct({"path": "/thing"})

        self.assertEqual(1, len(stub.token()))
        self._granted(stub, _GRANT + "&scope=payments%3Aread+accounts")
        self.assertEqual(1, len(stub.api()))
        self.assertEqual(credential("ACCESS01"), stub.api()[0]["auth"])

    def test_without_a_scope_a_token_with_a_life_serves_the_next_request(self):
        stub = StubFetch(expires=3600)
        sdk = self._sdk(stub)
        sdk.direct({"path": "/one"})
        sdk.direct({"path": "/two"})

        self.assertEqual(1, len(stub.token()), "a token still in its life was refreshed")
        self._granted(stub, _GRANT)
        self.assertEqual(credential("ACCESS01"), stub.api()[1]["auth"])

    def test_an_explicit_client_id_and_secret_win_over_the_chain(self):
        explicit = {"client": {"id": "EXPLICITID01", "secret": "EXPLICITSECRET01"}}
        base = "http://grant.test/api"
        # The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
        found = set_of(at_path(dict(explicit, base=base)))
        exchange = next((s["exchange"] for s in (found or {}).get("scheme") or []
                         if s.get("exchange") is not None), {})
        stub = StubFetch(path=exchange_path(exchange))
        sdk = self._sdk(stub, base=base, sdkopts=explicit)
        res = sdk.direct({"path": "/thing"})

        self.assertTrue(res.get("ok"), res)
        self.assertEqual(1, len(stub.token()), "expected one refresh")
        if exchange.get("url") is not None:
            self.assertEqual(exchange["url"], stub.token()[0]["url"])
        scope = "" if exchange.get("scope") is None else \
            "&" + urllib.parse.urlencode({"scope": exchange["scope"]})
        self._granted(stub, _GRANT + scope,
                      base64.b64encode(b"EXPLICITID01:EXPLICITSECRET01").decode("ascii"))
        self.assertEqual("EXPLICITID01", sdk._secrets.sekreto().getfrom("options", "client.id"))

    def test_a_401_refreshes_another_token_with_the_grant_and_retries(self):
        stub = StubFetch([401, 200])
        res = self._sdk(stub).direct({"path": "/thing"})

        self.assertEqual(2, len(stub.token()), "expected a second refresh")
        self._granted(stub, _GRANT)
        self.assertEqual(2, len(stub.api()), "expected the request to be retried")
        self.assertEqual(credential("ACCESS02"), stub.api()[1]["auth"])
        self.assertTrue(res.get("ok"))
        TestSecretsClientCredentials.seen["refusal"] += 1

    def test_a_token_past_its_expires_in_is_renewed_before_it_is_sent(self):
        stub = StubFetch(expires=1)
        sdk = self._sdk(stub)
        sdk.direct({"path": "/one"})
        before = len(stub.token())

        time.sleep(1.1)
        sdk.direct({"path": "/two"})

        self.assertGreater(len(stub.token()), before,
                           "an expired token went out instead of a new one")
        self._granted(stub, _GRANT)
        self.assertEqual(2, len(stub.api()), "the renewal waited for a refusal")
        self.assertEqual(credential("ACCESS0%d" % len(stub.token())),
                         stub.api()[1]["auth"])
        TestSecretsClientCredentials.seen["expiry"] += 1

    def test_no_client_credentials_anywhere_is_an_error(self):
        os.environ.pop(ENVPREFIX + "CLIENT_SECRET", None)
        stub = StubFetch()
        res = self._sdk(stub).direct({"path": "/thing"})

        self.assertFalse(res.get("ok"))
        self.assertIn("no client credentials: the provider chain has no 'client.secret'",
                      str(res.get("err")))
        self.assertEqual(0, len(stub.calls), "a request went out without the client credentials")

    def test_a_getonly_run_refuses_the_refresh_before_anything_is_sent(self):
        kept = os.environ.get("VOXGIG_GETONLY_GUARD")
        os.environ["VOXGIG_GETONLY_GUARD"] = "TRUE"
        try:
            # No system.fetch: a supplied one is the caller's, and is not
            # guarded. Nothing listens on port 9, so a refresh the guard let
            # through fails there.
            res = self._sdk(None, base="http://127.0.0.1:9/api").direct({"path": "/thing"})
        finally:
            if kept is None:
                os.environ.pop("VOXGIG_GETONLY_GUARD", None)
            else:
                os.environ["VOXGIG_GETONLY_GUARD"] = kept

        err = res.get("err")
        self.assertFalse(res.get("ok"))
        self.assertEqual("fetch_getonly_block", getattr(err, "code", None), str(err))
        self.assertIn("blocked POST /api/auth/token", str(err))
        TestSecretsClientCredentials.seen["getonly"] += 1

    def test_the_client_credentials_stay_in_the_feature(self):
        # Refreshed, refused, and the second refresh fails: the refusal is the answer.
        stub = StubFetch([401], tokenok=1)
        sdk = self._sdk(stub)
        failed = sdk.direct({"path": "/thing"})
        self.assertEqual(2, len(stub.token()))
        self.assertFalse(failed.get("ok"))

        # The first refresh fails: that error is the answer.
        broken = self._sdk(StubFetch(tokenok=0)).direct({"path": "/thing"})
        self.assertFalse(broken.get("ok"))
        self.assertIn("token exchange failed: 500", str(broken.get("err")))

        surfaces = [
            json.dumps(sdk.options, default=str),
            json.dumps(failed, default=str),
            json.dumps(broken, default=str),
            str(broken.get("err")),
            repr(broken.get("err")),
            str(sdk._utility.clean(sdk.get_root_ctx(), "id " + _CLIENTID + ", secret "
                                   + _CLIENTSECRET + ", basic " + _PAIR)),
        ]
        leaked = [s for s in surfaces
                  if any(held in s for held in (_CLIENTID, _CLIENTSECRET, _PAIR))]
        TestSecretsClientCredentials.seen["leaks"] += len(leaked)
        self.assertEqual([], leaked, "a client credential was carried out")


class TestSecretsAuthOff(unittest.TestCase):

    SECRETS = ["OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"]
    sent = []
    refreshed = 0
    unnamed = 0

    def setUp(self):
        os.environ.pop(CREDENV, None)
        os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    tearDown = setUp

    @classmethod
    def tearDownClass(cls):
        print("secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)"
              % (AUTHOFF[0], len(cls.sent),
                 len([c for c in cls.sent if cls.carries(c)]), cls.refreshed))
        print("secrets: auth off with an unnamed exchange: %d client(s) built" % cls.unnamed)

    @classmethod
    def carries(cls, call):
        """The credential prepare_auth places, or a header or URL holding a secret."""
        return call["auth"] is not None or any(
            secret in str(value) for value in [call["url"], *call["headers"].values()]
            for secret in cls.SECRETS)

    def _offsdk(self, stub, sdkopts, fopts):
        opts = {"base": "http://authoff.test/api", "system": {"fetch": stub}}
        opts.update(sdkopts)
        opts.update(AUTHOFF[1])
        secrets = {"active": True, "providers": [{"kind": "env", "prefix": ENVPREFIX}]}
        secrets.update(fopts)
        opts["feature"] = {"secrets": secrets}
        sdk = secrets_sdk(opts)
        sdk.direct({"path": "/thing"})
        TestSecretsAuthOff.sent.extend(stub.api())
        TestSecretsAuthOff.refreshed += len(stub.token())
        return sdk

    def test_a_key_the_chain_resolves_is_not_placed(self):
        os.environ[CREDENV] = "OFFKEY01"
        stub = StubFetch()
        sdk = self._offsdk(stub, {}, {})

        self.assertEqual(1, len(stub.api()))
        self.assertFalse(self.carries(stub.api()[0]), "a credential was sent with auth off")
        self.assertIsNone(sdk._secrets.credential(),
                          "the resolved key was placed where prepare_auth reads it")

    def test_an_explicit_credential_is_not_placed(self):
        stub = StubFetch()
        self._offsdk(stub, bound("OFFKEY02"), {})

        self.assertEqual(1, len(stub.api()))
        self.assertFalse(self.carries(stub.api()[0]), "a credential was sent with auth off")

    def test_a_refusal_refreshes_no_token_and_is_not_retried(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "OFFREFRESH01"
        stub = StubFetch([401])
        self._offsdk(stub, {}, {"name": "refresh_token", "exchange": {"active": True}})

        self.assertEqual(0, len(stub.token()), "a token was refreshed with auth off")
        self.assertEqual(1, len(stub.api()), "a refusal was retried with auth off")
        self.assertFalse(self.carries(stub.api()[0]), "a credential was sent with auth off")

    # The secret is named as with auth on, by the scheme's credential option, or
    # not at all where the API declares no scheme: either way the client is built.
    def test_an_unnamed_exchange_builds_a_client_that_sends_no_credential(self):
        for sdkopts, exchange in (
                ({"refresh": "OFFREFRESH01"}, {"active": True}),
                ({"client": {"id": "OFFKEY01", "secret": "OFFKEY02"}},
                 {"active": True, "grant": "client_credentials"})):
            stub = StubFetch([401])
            self._offsdk(stub, sdkopts, {"exchange": exchange})
            TestSecretsAuthOff.unnamed += 1

            self.assertEqual(0, len(stub.token()), "a token was refreshed with auth off")
            self.assertEqual(1, len(stub.api()), "a refusal was retried with auth off")
            self.assertFalse(self.carries(stub.api()[0]), "a credential was sent with auth off")


@calling
@keying
@placing
class TestSecretsRefusalReadsBare(unittest.TestCase):
    """With the feature active the auth step leaves no mark, since the
    credential is placed later, at the transport: a refusal reads as the
    server sent it."""

    seen = {"resolved": 0, "refreshed": 0, "none": 0}
    BARE = r"request: 401: [^:]*$"

    def setUp(self):
        os.environ.pop(CREDENV, None)
        os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    def tearDown(self):
        os.environ.pop(CREDENV, None)
        os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    @classmethod
    def tearDownClass(cls):
        print("secrets: 401 bare with a resolved credential: %d, after a refresh: %d, "
              "with none: %d" % (cls.seen["resolved"], cls.seen["refreshed"], cls.seen["none"]))

    def _refused(self, stub, fopts):
        """The message of the first entity operation that reaches the API and fails."""
        secrets = {"active": True, "providers": [{"kind": "env", "prefix": ENVPREFIX}]}
        secrets.update(fopts)
        sdk = secrets_sdk({"base": "http://bare.test/api", "system": {"fetch": stub},
                           "feature": {"secrets": secrets}})
        for call in calls(sdk):
            before = len(stub.api())
            try:
                call()
            except Exception as err:
                if before < len(stub.api()):
                    self.assertRegex(str(err), self.BARE)
                    return str(err)
        self.fail("no entity operation reached the API and failed")

    def test_a_credential_the_chain_resolved(self):
        os.environ[CREDENV] = "BAREKEY01"
        stub = StubFetch([401])
        self._refused(stub, {})
        self.assertEqual(credential("BAREKEY01"), stub.api()[0]["auth"])
        TestSecretsRefusalReadsBare.seen["resolved"] += 1

    def test_a_token_the_exchange_refreshed(self):
        os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "BAREREFRESH01"
        stub = StubFetch([401, 401])
        self._refused(stub, {"name": "refresh_token", "exchange": {"active": True}})
        self.assertEqual(2, len(stub.token()), "expected the first refresh and one on the refusal")
        self.assertEqual(2, len(stub.api()), "expected the request to be retried once")
        self.assertEqual(credential("ACCESS02"), stub.api()[1]["auth"])
        TestSecretsRefusalReadsBare.seen["refreshed"] += 1

    def test_a_chain_that_resolves_nothing(self):
        stub = StubFetch([401])
        self._refused(stub, {})
        self.assertIsNone(stub.api()[0]["auth"],
                          "nothing resolved, yet a credential went out")
        TestSecretsRefusalReadsBare.seen["none"] += 1


def values_of(headers, name):
    """The values a request carries under a header name, however it is spelled."""
    return [str(v) for k, v in (headers or {}).items() if name.lower() == str(k).lower()]


def spellings(name):
    """A header name in lower case, and with its first letter upper case."""
    return [name.lower(), name[:1].upper() + name[1:].lower()]


def where_of(scheme):
    return (scheme.get("auth") or {}).get("in") or "header"


def name_of(scheme):
    return str((scheme.get("auth") or {}).get("name") or "Authorization")


def ways(scheme, value):
    """The options that set a value under a scheme's name for every call: a header
    or a cookie, in each spelling of the header, or a parameter's default."""
    where, name = where_of(scheme), name_of(scheme)
    if "query" == where:
        return [{"params": {name: value}}]
    if "cookie" == where:
        name, value = "cookie", "theme=dark; " + name + "=" + value
    return [{"headers": {own: value}} for own in spellings(name)]


def registered(sdk, value):
    """Whether a value that went out as a credential is one the cleaned copies mask."""
    return value not in repr(sdk.get_utility().clean(sdk.get_root_ctx(), {"probe": value}))


def operate(sdk, scheme, match=None):
    """An operation that declares the scheme's name as an argument, which its match
    gives or not, through the steps it takes to its response."""
    utility = sdk._utility
    where, name = where_of(scheme), name_of(scheme)
    args = {"params": [], where: [{"name": name, "orig": name, "kind": where}]}
    ctx = utility.make_context({
        "opname": "load",
        "point": {"parts": ["thing"], "args": args, "params": [], "alias": {}, "transform": {}},
        "reqmatch": match,
    }, sdk.get_root_ctx())
    utility.feature_hook(ctx, "PreSpec")
    for step in (utility.make_spec, utility.make_request):
        _, err = step(ctx)
        if err is not None:
            raise err


@keying
@placing
class TestSecretsBesideACredentialTheCallerSet(unittest.TestCase):

    BASE = "http://own.test/api"
    OWNED = {"auth": {"in": CREDIN, "name": CREDNAME}}
    seen = {"own": 0, "kept": 0, "sent": 0, "replaced": 0}

    def setUp(self):
        os.environ.pop(CREDENV, None)
        os.environ.pop(ENVPREFIX + "REFRESH_TOKEN", None)

    tearDown = setUp

    @classmethod
    def tearDownClass(cls):
        seen = cls.seen
        print("secrets: the call's own %s kept on %d of %d request(s)" % (CREDIN, seen["kept"], seen["own"]))
        print("secrets: the client's %s sent on %d request(s), replaced on %d" %
              (CREDIN, seen["sent"], seen["replaced"]))

    def _chained(self, state):
        """The key as the client's option with the feature off, or the feature on
        with a chain that resolves nothing, the key, or a refresh token that gets
        one."""
        self.setUp()
        if "key" == state:
            os.environ[CREDENV] = "HELDKEY01"
        if "token" == state:
            os.environ[ENVPREFIX + "REFRESH_TOKEN"] = "REFRESH01"
        return cred("HELDKEY01", "PASS01") if "option" == state else \
            envchain({"name": "refresh_token", "exchange": {"active": True}} if "token" == state else None)

    def _ownsdk(self, stub, sdkopts):
        return secrets_sdk(dict(sdkopts, base=self.BASE, system={"fetch": stub}))

    def test_what_a_call_passes_itself_goes_out_as_passed_and_its_refusal_refreshes_nothing(self):
        seen = TestSecretsBesideACredentialTheCallerSet.seen
        for state in ("option", "empty", "key", "token"):
            for way in ways(self.OWNED, "OWN01"):
                stub = StubFetch([401])
                sdk = self._ownsdk(stub, self._chained(state))
                calls = [{"query": {CREDNAME: "OWN01"}}, {"path": "/thing?" + CREDNAME + "=OWN01"}] \
                    if "query" == CREDIN else [{"ctrl": way}, way]
                for call in calls:
                    sdk.direct(dict({"path": "/thing"}, **call))
                # A query argument is not the call's own.
                if "query" != CREDIN:
                    operate(sdk, self.OWNED, {CREDNAME: "OWN01"})

                self.assertEqual(0, len(stub.token()), state + ": a token was refreshed")
                self.assertEqual(2 if "query" == CREDIN else 3, len(stub.api()), state + ": a refusal was retried")
                seen["own"] += len(stub.api())
                for call in stub.api():
                    self.assertEqual("OWN01", carried(call, self.OWNED), state + ": " + repr(way))
                    seen["kept"] += 1

    def test_what_the_client_sets_gives_way_to_a_credential_the_client_holds_and_to_nothing_else(self):
        seen = TestSecretsBesideACredentialTheCallerSet.seen
        given = [(way, {}) for way in ways(self.OWNED, "OWN01")]
        # A query argument does as the client's own parameter.
        if "query" == CREDIN:
            given.append(({}, {CREDNAME: "OWN01"}))
        for auth in ({}, {"auth": {"active": False}}):
            for state in ("option", "empty", "key", "token"):
                for way, match in given:
                    stub = StubFetch([401])
                    sdk = self._ownsdk(stub, {**auth, **way, **self._chained(state)})
                    operate(sdk, self.OWNED, match)

                    held = not auth and "empty" != state
                    refused = held and "token" == state
                    which = repr([auth, state, way, match])
                    self.assertEqual(2 if refused else 0, len(stub.token()), which)
                    self.assertEqual(2 if refused else 1, len(stub.api()), which)
                    for i, call in enumerate(stub.api()):
                        value = "OWN01" if not held else \
                            credential("ACCESS0%d" % (1 + i) if refused else "HELDKEY01",
                                       "PASS01" if "option" == state else "")
                        self.assertEqual(value, carried(call, self.OWNED), which)
                        seen["replaced" if held else "sent"] += 1
                    if match:
                        self.assertEqual(not held, registered(sdk, "OWN01"), which)


# The sets of schemes this SDK chooses between.
SETS = shared_config().get("sets") or []


def carried(fetchdef, scheme):
    """What a request carries under one scheme of a set, where that scheme places it."""
    where, name = where_of(scheme), name_of(scheme)
    url = str((fetchdef or {}).get("url") or "")
    headers = (fetchdef or {}).get("headers") or {}
    found = []
    if "query" == where:
        query = url.partition("?")[2]
        for pair in query.split("&") if "" != query else []:
            key, _, val = pair.partition("=")
            if name == urllib.parse.unquote(key):
                found.append(urllib.parse.unquote(val))
    elif "cookie" == where:
        for piece in ", ".join(values_of(headers, "cookie")).split(";"):
            key, _, val = piece.strip().partition("=")
            if name == key:
                found.append(val)
    else:
        found = values_of(headers, name)
    return ", ".join(found) if found else None


def formed(scheme, value):
    auth = scheme.get("auth") or {}
    prefix = auth.get("prefix") if "header" == (auth.get("in") or "header") and \
        isinstance(auth.get("prefix"), str) else ""
    return value if "" == prefix else prefix + " " + value


def env_of(id):
    return ENVPREFIX + "_".join(id.split(".")).upper()


def holding(entries):
    opts = {}
    for id, value in entries:
        place(opts, OPTION[id]["path"], value)
    return opts


def exchange_path(exchange):
    url = exchange.get("url")
    return "auth/token" if url is None else urllib.parse.urlsplit(url).path.lstrip("/")


# The kinds of scheme that send a key as given, and those that refresh a token.
RAWKINDS = ("apikey", "bearer")
REFRESHING = ("client", "refresh")


@keying
@placing
class TestSecretsSets(unittest.TestCase):

    seen = {"records": 0, "several": 0, "basic": 0, "signing": 0, "first": 0,
            "refresh": 0, "credname": 0, "given": 0, "scope": 0, "again": 0,
            "beside": 0, "gave": 0, "alone": 0}

    @classmethod
    def tearDownClass(cls):
        seen = cls.seen
        print("secrets: sets asked the chain for %d record(s) of %d set(s) of several schemes, "
              "%d Basic set(s) and %d signing set(s), and spent the caller's token first in "
              "%d client set(s)" % (seen["records"], seen["several"], seen["basic"],
                                    seen["signing"], seen["first"]))
        print("secrets: refresh sets asked the chain for the refresh token by its own id in "
              "%d set(s), and by the credential's name where that held none in %d" %
              (seen["refresh"], seen["credname"]))
        print("secrets: %d value(s) given in code reached their own scheme, %d token request(s) "
              "carried their scheme's scope, and %d set(s) resolved in part were asked again" %
              (seen["given"], seen["scope"], seen["again"]))
        print("secrets: the caller's credential went out beside %d set(s) resolved in part, gave way to "
              "%d other set(s), and went out for %d that resolved none" %
              (seen["beside"], seen["gave"], seen["alone"]))

    def test_each_record_of_a_set_of_several_schemes_is_asked_of_the_chain_by_its_own_id(self):
        # Records that meet as environment names are one variable there.
        found = next((s for s in SETS if 1 < len(s["scheme"]) and
                      all(x.get("kind") in RAWKINDS for x in s["scheme"]) and
                      len({env_of(id) for id in set_ids(s)}) == len(set_ids(s))), None)
        if found is None:
            self.skipTest("no set of this SDK sends several schemes that each place a key")
        ids = set_ids(found)
        for i, id in enumerate(ids):
            os.environ[env_of(id)] = "CHAINED0" + str(i)
        try:
            sdk = ProjectNameSDK.test(None, at_path(dict({"auth": {"scheme": found["name"]}},
                                                         **envchain())))
            fetchdef = sdk.prepare({"path": "/"})
            for scheme in found["scheme"]:
                id = slot_ids(scheme)[0]
                self.assertEqual(formed(scheme, "CHAINED0" + str(ids.index(id))),
                                 carried(fetchdef, scheme), scheme["name"])
            TestSecretsSets.seen["records"] += len(ids)
            TestSecretsSets.seen["several"] += 1
        finally:
            for id in ids:
                os.environ.pop(env_of(id), None)

    def test_feature_secrets_name_is_refused_where_the_chosen_set_asks_for_several_records(self):
        found = next((s for s in SETS if 1 < len(s["scheme"])), None)
        if found is None:
            self.skipTest("every set of this SDK holds one scheme")
        with self.assertRaises(Exception) as caught:
            ProjectNameSDK.test(None, at_path(dict({"auth": {"scheme": found["name"]}},
                                                   **envchain({"name": "zzname"}))))
        self.assertEqual("secrets_name", getattr(caught.exception, "code", None),
                         str(caught.exception))
        self.assertIn("'" + found["name"] + "'", str(caught.exception))

    def test_a_basic_set_asks_the_chain_for_its_user_and_its_password_by_their_ids(self):
        found = next((s for s in SETS if 1 == len(s["scheme"]) and
                      "basic" == s["scheme"][0].get("kind")), None)
        if found is None:
            self.skipTest("no set of this SDK sends HTTP Basic alone")
        scheme = found["scheme"][0]
        user, password = slot_ids(scheme)[:2]
        os.environ[env_of(user)] = "CHAINUSER01"
        os.environ[env_of(password)] = "CHAINPASS01"
        try:
            sdk = ProjectNameSDK.test(None, at_path(dict({"auth": {"scheme": found["name"]}},
                                                         **envchain())))
            fetchdef = sdk.prepare({"path": "/"})
            self.assertEqual(
                formed(scheme, base64.b64encode(b"CHAINUSER01:CHAINPASS01").decode("ascii")),
                carried(fetchdef, scheme))
            TestSecretsSets.seen["records"] += 2
            TestSecretsSets.seen["basic"] += 1
        finally:
            os.environ.pop(env_of(user), None)
            os.environ.pop(env_of(password), None)

    def test_the_signer_asks_the_chain_for_its_key_by_each_records_id(self):
        features = shared_config().get("feature") or {}
        found = next((s for s in SETS if 1 == len(s["scheme"]) and
                      "hmac" == s["scheme"][0].get("kind")), None)
        if found is None or features.get("hmac") is None:
            self.skipTest("no set of this SDK signs alone with the hmac feature generated")
        scheme = found["scheme"][0]
        id, secret = slot_ids(scheme)[:2]
        header = str((scheme.get("hmac") or {}).get("header") or "authorization").lower()
        signed = []

        def signed_by(opts):
            sent = []

            def fetch(url, fetchdef):
                sent.append([(str(k).lower(), str(v)) for k, v in (fetchdef.get("headers") or {}).items()])
                return {"status": 200, "statusText": "OK",
                        "headers": {"content-type": "application/json"},
                        "json": lambda: {}, "body": "{}"}, None

            feature = dict(opts.get("feature") or {}, hmac={"active": True})
            if features.get("test") is not None:
                feature["test"] = {"active": False}
            sdk = ProjectNameSDK(at_path(dict(opts, **{
                "test": {"active": True},
                "base": "http://sign.test", "path": {"prefix": "", "suffix": ""},
                "auth": {"scheme": found["name"]},
                "system": {"fetch": fetch, "now": 1664932648, "nonce": "n0"},
                "feature": feature,
            })))
            sdk.direct({"method": "GET", "path": "/thing"})
            signed.extend(sent)
            return dict(sent[0]).get(header) if sent else None

        given = signed_by(holding([(id, "SIGNID01"), (secret, "SIGNSECRET01")]))
        os.environ[env_of(id)] = "SIGNID01"
        os.environ[env_of(secret)] = "SIGNSECRET01"
        try:
            chained = signed_by(envchain())
            # With the exchange on, the set has no scheme to place a refreshed token:
            # it refreshes none, and its request goes out signed as before.
            exchanged = signed_by(dict(
                holding([(id, "SIGNID01"), (secret, "SIGNSECRET01")]),
                refresh="REFRESH01",
                feature={"secrets": {"active": True, "exchange": {"active": True}}}))
            self.assertTrue(isinstance(given, str) and "" != given,
                            "the signer signed nothing with its key given")
            self.assertEqual(given, chained)
            self.assertEqual(given, exchanged,
                             "with the exchange on, the signing set did not sign as without it")
            beside = [name for request in signed for name, val in request if name != header and (
                "authorization" == name or any(held in val for held in ("SIGNID01", "SIGNSECRET01", "ACCESS")))]
            self.assertEqual(3, len(signed), "expected one request of each client")
            self.assertEqual([], beside, "a header beside the signature carried a credential")
            print("secrets: signed %d request(s) in %s, %d credential header(s) beside it" %
                  (len(signed), header, len(beside)))
            TestSecretsSets.seen["records"] += 2
            TestSecretsSets.seen["signing"] += 1
        finally:
            os.environ.pop(env_of(id), None)
            os.environ.pop(env_of(secret), None)

    # As the auth step has it for the options' own credentials: what the caller
    # sets stands in for the scheme it names, and under the first set's name
    # gives way to another set the chain resolves.
    def test_what_the_caller_sets_goes_out_beside_a_set_the_chain_resolves_in_part_and_not_beside_another(self):
        def raw(found):
            return all(x.get("kind") in RAWKINDS for x in found["scheme"]) and \
                len({env_of(id) for id in set_ids(found)}) == len(set_ids(found))

        def named(scheme):
            """Where a scheme sends, and under what name, whatever a header's case."""
            where, name = where_of(scheme), name_of(scheme)
            return where, name.lower() if "header" == where else name

        several = [s for s in SETS if 1 < len(s["scheme"]) and raw(s)]
        first = [x for x in (SETS[0]["scheme"] if SETS else []) if "hmac" != x.get("kind")]
        others = [s for s in SETS[1:] if raw(s) and first and
                  not any(named(x) in [named(one) for one in first] for x in s["scheme"])]
        if not several and not others:
            self.skipTest("no set of this SDK leaves a name for the caller to set")

        def send(found, scheme, way, ids):
            for id in ids:
                os.environ[env_of(id)] = "CHAINED01"
            try:
                stub = StubFetch()
                operate(ProjectNameSDK(at_path(dict({
                    "base": "http://set.test/api", "system": {"fetch": stub},
                    "auth": {"scheme": found["name"]},
                }, **dict(way, **envchain())))), scheme)
                self.assertEqual(1, len(stub.api()), found["name"])
                return stub.api()[0]
            finally:
                for id in ids:
                    os.environ.pop(env_of(id), None)

        seen = TestSecretsSets.seen
        for found in several:
            for scheme in found["scheme"]:
                rest = [x for x in found["scheme"] if x is not scheme]
                for way in ways(scheme, "CALLER01"):
                    call = send(found, scheme, way, [id for x in rest for id in slot_ids(x)])
                    self.assertEqual("CALLER01", carried(call, scheme), found["name"] + ": " + repr(call))
                    for other in rest:
                        self.assertEqual(formed(other, "CHAINED01"), carried(call, other), other["name"])
                    seen["beside"] += 1
        for found in others:
            for scheme in first:
                for way in ways(scheme, "CALLER01"):
                    which = found["name"] + ": " + repr(way)
                    self.assertIsNone(carried(send(found, scheme, way, set_ids(found)), scheme), which)
                    seen["gave"] += 1
                    self.assertEqual("CALLER01", carried(send(found, scheme, way, []), scheme), which)
                    seen["alone"] += 1

    def test_a_client_scheme_spends_the_callers_token_first_then_refreshes_with_its_declared_exchange(self):
        found = next((s for s in SETS if 1 == len(s["scheme"]) and
                      "client" == s["scheme"][0].get("kind") and
                      s["scheme"][0].get("exchange") is not None), None)
        if found is None:
            self.skipTest("no set of this SDK sends a client credentials scheme with a declared exchange")
        scheme = found["scheme"][0]
        exchange = scheme["exchange"]
        stub = StubFetch([401, 200], path=exchange_path(exchange))
        slot = scheme["slot"]
        opts = {"base": "http://grant.test/api", "system": {"fetch": stub},
                "auth": {"scheme": found["name"]}}
        opts.update(holding([(slot["token"], "CALLER01"), (slot["id"], "CLIENT01"),
                             (slot["secret"], "SECRET01")]))
        opts["feature"] = {"secrets": {"active": True, "providers": [],
                                       "exchange": {"active": True}}}
        sdk = ProjectNameSDK(at_path(opts))

        res = sdk.direct({"path": "/thing"})

        self.assertTrue(res.get("ok"), repr(res.get("err") or res))
        api = stub.api()
        self.assertEqual(2, len(api), "expected the refused request and its retry")
        self.assertEqual(formed(scheme, "CALLER01"), carried(api[0], scheme))
        self.assertEqual(formed(scheme, "ACCESS01"), carried(api[1], scheme))
        refreshed = stub.token()
        self.assertEqual(1, len(refreshed), "expected one refresh, on the refusal")
        if exchange.get("url") is not None:
            self.assertEqual(exchange["url"], refreshed[0]["url"])
        self.assertTrue(str(refreshed[0]["body"]).startswith("grant_type=client_credentials"),
                        refreshed[0]["body"])
        self.assertEqual("Basic " + base64.b64encode(b"CLIENT01:SECRET01").decode("ascii"),
                         {str(k).lower(): v for k, v in refreshed[0]["headers"].items()}
                         .get("authorization"))
        TestSecretsSets.seen["first"] += 1

    def test_a_refresh_scheme_asks_the_chain_for_its_refresh_token_by_that_records_id(self):
        found = next((s for s in SETS if 1 == len(s["scheme"]) and
                      "refresh" == s["scheme"][0].get("kind") and
                      s["scheme"][0].get("exchange") is not None and
                      isinstance((s["scheme"][0].get("slot") or {}).get("refresh"), str)), None)
        if found is None:
            self.skipTest("no set of this SDK sends a refresh scheme with a declared exchange")
        scheme = found["scheme"][0]
        exchange = scheme["exchange"]
        path = exchange_path(exchange)
        field = exchange["request"] if isinstance(exchange.get("request"), str) else "refresh_token"
        refreshname = env_of(scheme["slot"]["refresh"])
        tokenname = env_of(scheme["slot"]["token"])

        def refreshed_with(stub):
            opts = {"base": "http://grant.test/api", "system": {"fetch": stub},
                    "auth": {"scheme": found["name"]}}
            opts.update(holding([(scheme["slot"]["token"], "CALLER01")]))
            opts.update(envchain({"exchange": {"active": True}}))
            res = ProjectNameSDK(at_path(opts)).direct({"path": "/thing"})
            self.assertTrue(res.get("ok"), repr(res.get("err") or res))
            refreshed = stub.token()
            self.assertEqual(1, len(refreshed), "expected one refresh, on the refusal")
            return json.loads(str(refreshed[0]["body"]))[field]

        os.environ[refreshname] = "CHAINREFRESH01"
        os.environ[tokenname] = "WRONGREFRESH01"
        try:
            stub = StubFetch([401, 200], path=path)
            self.assertEqual("CHAINREFRESH01", refreshed_with(stub))
            api = stub.api()
            self.assertEqual(2, len(api), "expected the refused request and its retry")
            self.assertEqual(formed(scheme, "CALLER01"), carried(api[0], scheme))
            self.assertEqual(formed(scheme, "ACCESS01"), carried(api[1], scheme))
            TestSecretsSets.seen["refresh"] += 1

            # Where the chain holds it under the credential's name alone, as 5.1.0
            # asked for it, the exchange still finds it.
            os.environ.pop(refreshname, None)
            os.environ[tokenname] = "OLDREFRESH01"
            self.assertEqual("OLDREFRESH01", refreshed_with(StubFetch([401, 200], path=path)))
            TestSecretsSets.seen["credname"] += 1
        finally:
            os.environ.pop(refreshname, None)
            os.environ.pop(tokenname, None)

    def test_each_value_given_in_code_reaches_its_own_scheme_where_two_records_meet_as_environment_names(self):
        found = next((s for s in SETS if 1 < len(s["scheme"]) and
                      all(x.get("kind") in RAWKINDS for x in s["scheme"]) and
                      len({env_of(id) for id in set_ids(s)}) < len(set_ids(s))), None)
        if found is None:
            self.skipTest("no set of this SDK sends two keys whose records meet as environment names")
        ids = set_ids(found)
        opts = {"auth": {"scheme": found["name"]}}
        opts.update(holding([(id, "GIVEN0" + str(i)) for i, id in enumerate(ids)]))
        opts["feature"] = {"secrets": {"active": True, "providers": []}}
        sdk = ProjectNameSDK.test(None, at_path(opts))
        fetchdef = sdk.prepare({"path": "/"})
        for scheme in found["scheme"]:
            self.assertEqual(formed(scheme, "GIVEN0" + str(ids.index(slot_ids(scheme)[0]))),
                             carried(fetchdef, scheme), scheme["name"])
        TestSecretsSets.seen["given"] += len(ids)

    def test_each_client_scheme_asks_for_its_token_with_the_scope_its_own_exchange_declares(self):
        sets = [s for s in SETS if 1 == len(s["scheme"]) and "client" == s["scheme"][0].get("kind") and
                isinstance((s["scheme"][0].get("exchange") or {}).get("scope"), str) and
                "" != s["scheme"][0]["exchange"]["scope"]]
        if not sets:
            self.skipTest("no set of this SDK sends a client scheme whose exchange declares a scope")
        for found in sets:
            scheme = found["scheme"][0]
            stub = StubFetch(path=exchange_path(scheme["exchange"]))
            opts = {"base": "http://grant.test/api", "system": {"fetch": stub},
                    "auth": {"scheme": found["name"]}}
            opts.update(holding([(scheme["slot"]["id"], "CLIENT01"),
                                 (scheme["slot"]["secret"], "SECRET01")]))
            opts["feature"] = {"secrets": {"active": True, "providers": [],
                                           "exchange": {"active": True}}}

            res = ProjectNameSDK(at_path(opts)).direct({"path": "/thing"})

            self.assertTrue(res.get("ok"), found["name"] + ": " + repr(res.get("err") or res))
            refreshed = stub.token()
            self.assertEqual(1, len(refreshed), found["name"] + ": expected one refresh")
            self.assertEqual(scheme["exchange"]["scope"],
                             (urllib.parse.parse_qs(str(refreshed[0]["body"])).get("scope") or [None])[0],
                             found["name"] + ": " + str(refreshed[0]["body"]))
            TestSecretsSets.seen["scope"] += 1

    def test_a_set_the_chain_resolves_in_part_is_asked_again_on_the_next_request(self):
        sets = [s for s in SETS if 2 == len(s["scheme"]) and
                any(x.get("kind") in REFRESHING and x.get("exchange") is not None for x in s["scheme"]) and
                any(x.get("kind") in RAWKINDS for x in s["scheme"])]
        if not sets:
            self.skipTest("no set of this SDK sends a key beside a scheme that refreshes its token")
        for found in sets:
            refresher = next(x for x in found["scheme"] if x.get("kind") in REFRESHING)
            key = next(x for x in found["scheme"] if x.get("kind") in RAWKINDS)
            keyenv = env_of(slot_ids(key)[0])
            given = [(refresher["slot"]["id"], "CLIENT01"), (refresher["slot"]["secret"], "SECRET01")] \
                if "client" == refresher["kind"] else [(refresher["slot"]["refresh"], "REFRESH01")]
            stub = StubFetch(path=exchange_path(refresher["exchange"]))
            os.environ.pop(keyenv, None)
            try:
                opts = {"base": "http://grant.test/api", "system": {"fetch": stub},
                        "auth": {"scheme": found["name"]}}
                opts.update(holding(given))
                opts.update(envchain({"exchange": {"active": True}}))
                sdk = ProjectNameSDK(at_path(opts))

                first = sdk.direct({"path": "/one"})
                os.environ[keyenv] = "LATEKEY01"
                second = sdk.direct({"path": "/two"})

                self.assertTrue(first.get("ok"), found["name"] + ": " + repr(first.get("err") or first))
                self.assertTrue(second.get("ok"), found["name"] + ": " + repr(second.get("err") or second))
                api = stub.api()
                self.assertEqual(2, len(api), found["name"] + ": expected two requests")
                self.assertIsNone(carried(api[0], key), found["name"])
                self.assertEqual(formed(key, "LATEKEY01"), carried(api[1], key),
                                 found["name"] + ": the second request")
                self.assertEqual(formed(refresher, "ACCESS01"), carried(api[1], refresher), found["name"])
                TestSecretsSets.seen["again"] += 1
            finally:
                os.environ.pop(keyenv, None)
