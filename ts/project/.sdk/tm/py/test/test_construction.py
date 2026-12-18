# ProjectName SDK construction test
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

import re
from urllib.parse import parse_qs, urlparse

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.schema import OPTION
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from test.runner import at_home, at_path, home_of, path_of


CONFIG = {
    "main": {"name": "Probe"},
    "feature": {"secrets": {}, "test": {}},
    "options": at_path({
        "base": "https://{region}.api.example.test",
        "server": {"region": "eu"},
    }),
    "servers": [
        {"name": "production", "url": "https://{region}.api.example.test",
         "variables": {"region": "eu"}},
        {"name": "sandbox", "url": "https://sandbox.example.test"},
    ],
    "credential": [path_of("apikey"), path_of("secret")],
}

# The config's options where the generator sets them.
CONFIGURED = at_home(shared_config().get("options") or {})


def construct(options):
    client = ProjectNameSDK.test(None, None)
    utility = client._utility
    ctx = utility.make_context({"options": at_path(options), "config": CONFIG}, None)
    ctx.client = client
    ctx.utility = utility
    return at_home(utility.make_options(ctx))


def refused(options, code, *words):
    with pytest.raises(Exception) as caught:
        construct(options)
    err = caught.value
    assert code == getattr(err, "code", None), str(err)
    assert getattr(err, "is_sdk_error", False) is True
    for word in words:
        assert word in str(err), str(err)


def test_construction_refuses_a_client_with_no_credential():
    both = path_of("apikey") + " and " + path_of("secret") + " options"
    refused({}, "auth_required", both, '"' + path_of("auth") + '": None')
    refused({"apikey": "k1"}, "auth_required", "the " + path_of("secret") + " option")
    refused({"apikey": "k1", "secret": ""}, "auth_required", "the " + path_of("secret") + " option")
    refused({"feature": {"secrets": {"active": False}}}, "auth_required")


def test_construction_exemptions():
    for options in [
        {"apikey": "k1", "secret": "s1"},
        {"auth": None},
        {"test": {"active": True}},
        {"feature": {"test": {"active": True}}},
        {"feature": {"secrets": {"active": True}}},
    ]:
        construct(options)


def test_construction_names_a_server():
    for options, base in [
        ({"server": "sandbox"}, "https://sandbox.example.test"),
        ({"server": "production"}, "https://eu.api.example.test"),
        ({"server": "sandbox", "base": "http://localhost:9000"}, "http://localhost:9000"),
        ({}, "https://eu.api.example.test"),
        ({"server": {"region": "us"}}, "https://us.api.example.test"),
    ]:
        assert base == construct(dict(options, auth=None))["base"], options
    refused({"auth": None, "server": "prod"}, "server_unknown", "'prod'", "production, sandbox")
    refused({"auth": None, "server": "prod", "test": {"active": True}}, "server_unknown")


def test_construction_refuses_an_unfillable_server_variable():
    refused({"auth": None, "server": {"region": ""}}, "server_var_required",
            "the server variable 'region' is required", "https://{region}.api.example.test")
    assert "https://test-region.api.example.test" == construct(
        {"server": {"region": ""}, "test": {"active": True}})["base"]


def test_construction_refuses_an_invalid_option():
    refused({"auth": None, "base": {"zz": "ZZVALUE1"}}, "options_invalid", "base", "ZZVALUE1")
    with pytest.raises(Exception) as caught:
        construct({"apikey": "ZZSECRET1", "secret": "s1", "base": {"zz": "ZZSECRET1"}})
    assert "options_invalid" == getattr(caught.value, "code", None), str(caught.value)
    assert "ZZSECRET1" not in str(caught.value) + repr(caught.value.to_json())


class _Carrier:
    name = "nosuch"


def test_construction_refuses_a_feature_the_sdk_does_not_generate():
    on = {"active": True}
    refused({"auth": None, "feature": {"nosuch": on}}, "feature_unknown",
            "no feature is named 'nosuch'", "the SDK generates secrets, test")
    refused({"auth": None, "feature": [dict(on, name="nosuch")]}, "feature_unknown", "'nosuch'")
    refused({"feature": {"nosuch": on, "secrets": on}}, "feature_unknown", "'nosuch'")
    refused({"auth": None, "clean": {"values": "nosuch"}, "feature": {"nosuch": on}},
            "feature_unknown", "no feature is named '[redacted]'")
    construct({"auth": None, "feature": {"nosuch": {"active": False}}})
    construct({"auth": None, "feature": {"nosuch": {}}})
    carried = {"auth": None, "feature": {"nosuch": on}, "extend": [_Carrier()]}
    if OPTION["extend"].get("retired") is None:
        construct(carried)
    else:
        refused(carried, "option_retired", "the extend option is retired")


# A base of its own, so the client takes the first scheme, not a server's.
KEYLESS_BASE = "https://keyless.example.test"


# A client built with no credential, outside test mode, as this SDK's config
# describes it: created, with its one request carrying none, unless the
# project requires the credential, when construction is refused.
def test_construction_keyless():
    config = shared_config()
    options = CONFIGURED
    schemes = config.get("schemes") or []
    scheme = schemes[0] if schemes else {}
    credential = scheme.get("credential")
    if not isinstance(credential, list):
        credential = config.get("credential") or []
    auth = scheme.get("auth")
    if not isinstance(auth, dict):
        auth = options.get("auth") or {}
    if "hmac" == scheme.get("kind"):
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if any(isinstance(options.get(name), str) and "" != options.get(name)
           for name in ("apikey", "secret")):
        pytest.skip("keyless: skipped, this SDK's config sets a credential")

    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        sent.append({"url": fullurl, "headers": {str(k).lower(): str(v) for k, v in given.items()}})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    opts = {"base": KEYLESS_BASE, "utility": {"fetcher": fetcher}}

    if credential:
        with pytest.raises(Exception) as caught:
            ProjectNameSDK(at_path(opts))
        err = caught.value
        assert "auth_required" == getattr(err, "code", None), str(err)
        for name in list(credential) + ['"' + path_of("auth") + '": None']:
            assert name in str(err), str(err)
        assert 0 == len(sent), "a refused client sent a request"
        print("keyless: refused without " + ", ".join(credential))
        return

    res = ProjectNameSDK(at_path(opts)).direct({"path": "/keyless", "method": "GET"})
    assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
    assert 1 == len(sent), "one request"

    seen = repr(sent[0])
    name = auth.get("name") if isinstance(auth.get("name"), str) else ""
    where = auth.get("in") or "header"
    for header in ["authorization", "cookie", name.lower() if "header" == where else ""]:
        assert header not in sent[0]["headers"], header + " was sent: " + seen
    assert not any(re.match(r"(?i)(basic|bearer)\b", v) for v in sent[0]["headers"].values()), \
        "a credential header was sent: " + seen
    if "query" == where and "" != name:
        assert name not in parse_qs(urlparse(sent[0]["url"]).query, keep_blank_values=True), \
            "the credential parameter was sent: " + seen
    print("keyless: sent 1 request, no credential")


# The keyless client's request answered 401, through the steps an operation
# takes from its point to its response: the error names the options the
# scheme takes that the client has not set, and only those. With auth
# switched off it says that, and with a credential it reads as it always has.
def test_construction_keyless_401():
    config = shared_config()
    options = CONFIGURED
    schemes = config.get("schemes") or []
    scheme = schemes[0] if schemes else {}
    credential = scheme.get("credential")
    if not isinstance(credential, list):
        credential = config.get("credential") or []
    needs = scheme.get("needs")
    if not isinstance(needs, list):
        needs = config.get("needs") or []
    if "hmac" == scheme.get("kind"):
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if any(isinstance(options.get(name), str) and "" != options.get(name)
           for name in ("apikey", "secret")):
        pytest.skip("keyless: skipped, this SDK's config sets a credential")

    # What the transport was given last, by lower-cased name.
    given = {}

    def fetcher(ctx, fullurl, fetchdef):
        given.clear()
        given.update({str(k).lower(): str(v) for k, v in ((fetchdef or {}).get("headers") or {}).items()})
        return {"status": 401, "statusText": "Unauthorized",
                "headers": {"content-type": "application/json"},
                "json": lambda: {}, "body": "{}"}, None

    point = {"parts": [], "args": {"params": []}, "params": [], "alias": {}, "transform": {}}

    def answer(opts):
        client = ProjectNameSDK(at_path(dict({"base": KEYLESS_BASE, "utility": {"fetcher": fetcher}}, **opts)))
        utility = client.get_utility()
        ctx = utility.make_context({"opname": "list", "point": point}, client.get_root_ctx())
        for step in (utility.make_spec, utility.make_request, utility.make_response):
            _, err = step(ctx)
            if err is not None:
                raise err
        err = ctx.result.err if ctx.result is not None else None
        assert "request_status" == getattr(err, "code", None), str(err)
        assert 401 == ctx.result.status
        return str(err)

    bare = "request: 401: Unauthorized"
    named = " and ".join(needs)

    def unset(names):
        return ": the " + " and ".join(names) + (" options are" if 1 < len(names) else " option is") + " not set"

    if 0 == len(credential):
        assert answer({}) == (bare if 0 == len(needs) else bare + unset(needs))
        print("keyless: 401 names " + ("no option" if 0 == len(needs) else named))
        if 1 < len(needs):
            assert answer({home_of(name): "k1" for name in needs[1:]}) == bare + unset(needs[:1])
            print("keyless: 401 with " + " and ".join(needs[1:]) + " set names " + needs[0])
    if 0 < len(needs):
        assert answer({"auth": None}) == bare + ": auth is switched off for this client"
        print("keyless: 401 with auth off says so")
    keyed = answer({home_of(name): "k1" for name in (needs if 0 < len(needs) else ["apikey"])})
    assert keyed == bare
    print("keyless: 401 with a credential reads " + keyed)
    if credential:
        return

    # The caller's own header under the scheme's name, its first letter upper
    # case: where it went out, the refusal names no option.
    auth = scheme.get("auth")
    if not isinstance(auth, dict):
        auth = options.get("auth") or {}
    # The config omits the name where it is the default.
    lower = (auth.get("name") if isinstance(auth.get("name"), str)
             else "authorization" if needs else "").lower()
    if "header" != (auth.get("in") or "header") or "" == lower:
        print("keyless: 401 with the caller's own header: none, the scheme places no header")
        return
    own = lower[:1].upper() + lower[1:]
    sent = read = removed = 0
    for off in ({}, {"auth": None}):
        said = answer(dict({"headers": {own: "OWN01"}}, **off))
        if "OWN01" == given.get(lower):
            sent += 1
            assert said == bare, own + " went out, yet the refusal reads: " + said
            read += 1
        else:
            removed += 1
            assert 0 == len(needs) or said.startswith(bare + ": "), said
    print("keyless: 401 with the caller's own header: sent %d, bare %d%s" %
          (sent, read, ", removed %d" % removed if removed else ""))


# The client reads its options once, from a map of its own that options_map
# and client.options copy on each read: a write into its options or its root
# context's, at any depth, or a replaced entry, changes no request, and
# neither takes another map.
def test_construction_a_write_into_the_options_changes_no_request():
    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        sent.append(sorted(k for k in (str(h).lower() for h in given) if k.startswith("x-probe-")))
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path({"base": KEYLESS_BASE, "auth": None,
                                     "headers": {"x-probe-a": "1"},
                                     "utility": {"fetcher": fetcher}}))

    def call():
        res = client.direct({"path": "/probe", "method": "GET"})
        assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
        assert ["x-probe-a"] == sent[-1], "a write reached the request: %r" % (sent[-1],)

    call()
    vs.getpath(client.options, path_of("headers"))["x-probe-b"] = "2"
    call()
    assert "x-probe-b" not in (vs.getpath(client.options, path_of("headers")) or {}), \
        "a write stayed in the client options"
    *up, key = path_of("headers").split(".")
    parent = client.options
    for name in up:
        parent = parent[name]
    parent[key] = {"x-probe-c": "3"}
    call()
    root = client.get_root_ctx()
    vs.getpath(root.options, path_of("headers"))["x-probe-d"] = "4"
    call()
    with pytest.raises(AttributeError):
        client.options = at_path({"headers": {"x-probe-e": "5"}})
    with pytest.raises(AttributeError):
        root.options = at_path({"headers": {"x-probe-f": "6"}})
    call()
    assert [["x-probe-a"]] * 5 == sent
    held = vs.getpath(client.options_map(), path_of("headers")) or {}
    assert ["x-probe-a"] == [k for k in held if str(k).startswith("x-probe-")]
