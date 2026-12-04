# ProjectName SDK construction test
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

import pytest

from projectname_sdk import ProjectNameSDK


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
