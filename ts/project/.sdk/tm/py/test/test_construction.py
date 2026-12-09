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


CONFIG = {
    "main": {"name": "Probe"},
    "feature": {"secrets": {}, "test": {}},
    "options": {
        "base": "https://{region}.api.example.test",
        "server": {"region": "eu"},
    },
    "servers": [
        {"name": "production", "url": "https://{region}.api.example.test",
         "variables": {"region": "eu"}},
        {"name": "sandbox", "url": "https://sandbox.example.test"},
    ],
    "credential": ["apikey", "secret"],
}


def construct(options):
    client = ProjectNameSDK.test(None, None)
    utility = client._utility
    ctx = utility.make_context({"options": options, "config": CONFIG}, None)
    ctx.client = client
    ctx.utility = utility
    return utility.make_options(ctx)


def refused(options, code, *words):
    with pytest.raises(Exception) as caught:
        construct(options)
    err = caught.value
    assert code == getattr(err, "code", None), str(err)
    assert getattr(err, "is_sdk_error", False) is True
    for word in words:
        assert word in str(err), str(err)


def test_construction_refuses_a_client_with_no_credential():
    refused({}, "auth_required", "apikey and secret options", '"auth": None')
    refused({"apikey": "k1"}, "auth_required", "the secret option")
    refused({"apikey": "k1", "secret": ""}, "auth_required", "the secret option")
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
    construct({"auth": None, "feature": {"nosuch": on}, "extend": [_Carrier()]})


# A base of its own, so the client takes the first scheme, not a server's.
KEYLESS_BASE = "https://keyless.example.test"


# A client built with no credential, outside test mode, as this SDK's config
# describes it: created, with its one request carrying none, unless the
# project requires the credential, when construction is refused.
def test_construction_keyless():
    config = shared_config()
    options = config.get("options") or {}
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
            ProjectNameSDK(opts)
        err = caught.value
        assert "auth_required" == getattr(err, "code", None), str(err)
        for name in list(credential) + ['"auth": None']:
            assert name in str(err), str(err)
        assert 0 == len(sent), "a refused client sent a request"
        print("keyless: refused without " + ", ".join(credential))
        return

    res = ProjectNameSDK(opts).direct({"path": "/keyless", "method": "GET"})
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
