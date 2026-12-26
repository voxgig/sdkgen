# ProjectName Data — data() with no credential, outside test mode.
#
# Built as the SDK's own keyless construction test builds its client: created,
# with its one request carrying no credential, unless the project requires the
# credential, when the SDK refuses and data() says where to set it. Where the
# SDK exempts a client from that refusal, data() builds it too.

from __future__ import annotations

import base64
import re
from urllib.parse import parse_qs, urlparse

import pytest

from projectname_data import auth, data
from projectname_data.options import OPTION, feature_path, option_at, with_default, with_option
from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature


# A base of its own, so the client takes the first scheme, not a server's.
KEYLESS_BASE = "https://keyless.example.test"

# The key a secrets provider holds, which no other part of the test sets.
HELD = "HELDKEY01"


# An option the SDK's config sets, by its id.
def configured(options, id):
    return option_at(options, OPTION[id]["path"])


# Keyword arguments for data(), each value at the path the SDK reads it from,
# with the options the project requires that a live client leaves out.
def placed(*pairs):
    out = {}
    for path, value in pairs:
        out = with_option(out, path, value)
    if option_at(out, feature_path("test", "active")) is True:
        return out
    for entry in OPTION.values():
        if entry.get("example") is not None and turned_on(out, entry.get("feature")):
            out = with_default(out, entry["path"], entry["example"])
    return out


# Whether a client has the feature an option is of, where it is of one: the
# caller, the model or, for paging, data() itself turns it on.
def turned_on(options, name):
    if name is None:
        return True
    path = feature_path(name, "active")
    given = option_at(options, path)
    if given is None:
        given = "paging" == name or option_at(ProjectNameSDK.test().options, path)
    return given is True


# The SDK's config as its keyless test reads it, or a skip where that test
# skips: a signing scheme, or a credential the config itself sets.
def keyless_config():
    config = shared_config()
    options = config.get("options") or {}
    schemes = config.get("schemes") or []
    scheme = schemes[0] if schemes else {}
    credential = scheme.get("credential")
    if not isinstance(credential, list):
        credential = config.get("credential") or []
    sdkauth = scheme.get("auth")
    if not isinstance(sdkauth, dict):
        sdkauth = configured(options, "auth") or {}
    if "hmac" == scheme.get("kind"):
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if any(isinstance(configured(options, id), str) and "" != configured(options, id)
           for id in bound(scheme)):
        pytest.skip("keyless: skipped, this SDK's config sets a credential")
    return config, credential, sdkauth


# The options a scheme reads its credential from, by their ids.
def bound(scheme):
    slots = scheme.get("slot") if isinstance(scheme, dict) else None
    return [id for id in (slots or {}).values() if isinstance(id, str)]


def has_feature(config, name):
    return name in (config.get("feature") or {})


# Nothing to find: no Colab secret and no environment variable.
def find_nothing(monkeypatch):
    monkeypatch.setattr(auth, "from_colab", lambda key: auth.NOT_FOUND)
    monkeypatch.setattr(auth, "from_env", lambda key: auth.NOT_FOUND)


def stub():
    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        sent.append({"url": fullurl, "headers": {str(k).lower(): str(v) for k, v in given.items()}})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    return fetcher, sent


def send_one(ad, sent):
    res = ad.sdk.direct({"path": "/keyless", "method": "GET"})
    assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
    assert 1 == len(sent), "one request"
    return sent[0]


def assert_no_credential(request, sdkauth):
    seen = repr(request)
    name = sdkauth.get("name") if isinstance(sdkauth.get("name"), str) else ""
    where = sdkauth.get("in") or "header"
    for header in ["authorization", "cookie", name.lower() if "header" == where else ""]:
        assert header not in request["headers"], header + " was sent: " + seen
    assert not any(re.match(r"(?i)(basic|bearer)\b", v) for v in request["headers"].values()), \
        "a credential header was sent: " + seen
    if "query" == where and "" != name:
        assert name not in parse_qs(urlparse(request["url"]).query, keep_blank_values=True), \
            "the credential parameter was sent: " + seen


# The key, as a header or parameter value, or inside a Basic header.
def carries(request, key):
    values = list(request["headers"].values()) + [
        v for vs in parse_qs(urlparse(request["url"]).query).values() for v in vs]
    for value in values:
        if key in value:
            return True
        basic = re.match(r"(?i)basic\s+(\S+)", value)
        if basic and key in base64.b64decode(basic.group(1) + "==").decode("utf-8", "replace"):
            return True
    return False


def test_data_keyless(monkeypatch):
    _config, credential, sdkauth = keyless_config()
    find_nothing(monkeypatch)
    off = data(base_url=KEYLESS_BASE, **placed((OPTION["auth.active"]["path"], False)))
    for name in ["secrets", "station"]:
        if option_at(off.sdk.options, feature_path(name, "active")) is True:
            pytest.skip("keyless: skipped, the " + name + " feature resolves the credential")
    fetcher, sent = stub()

    if credential:
        with pytest.raises(ValueError) as caught:
            data(base_url=KEYLESS_BASE, **placed((OPTION["utility"]["path"], {"fetcher": fetcher})))
        assert "No API credential found" in str(caught.value), str(caught.value)
        assert "auth_required" == getattr(caught.value.__cause__, "code", None), \
            "the refusal is not the SDK's: %r" % (caught.value.__cause__,)
        assert 0 == len(sent), "a refused client sent a request"
        print("keyless: refused without " + ", ".join(credential))
        return

    ad = data(base_url=KEYLESS_BASE, **placed((OPTION["utility"]["path"], {"fetcher": fetcher})))
    assert_no_credential(send_one(ad, sent), sdkauth)
    print("keyless: sent 1 request, no credential")


# The SDK's exemptions from its refusal, which data() follows.

def test_data_keyless_auth_off(monkeypatch):
    _config, _credential, sdkauth = keyless_config()
    find_nothing(monkeypatch)
    fetcher, sent = stub()
    ad = data(base_url=KEYLESS_BASE, **placed((OPTION["auth.active"]["path"], False),
                                              (OPTION["utility"]["path"], {"fetcher": fetcher})))
    assert_no_credential(send_one(ad, sent), sdkauth)
    print("keyless: auth off, sent 1 request, no credential")


def test_data_keyless_test_mode(monkeypatch):
    config, _credential, _sdkauth = keyless_config()
    if not has_feature(config, "test"):
        pytest.skip("keyless: skipped test mode, this SDK has no test feature")
    find_nothing(monkeypatch)
    ad = data(base_url=KEYLESS_BASE, **placed((feature_path("test", "active"), True)))
    assert ad.sdk is not None
    print("keyless: test mode, built the client")


def test_data_keyless_secrets(monkeypatch):
    config, _credential, _sdkauth = keyless_config()
    if not has_feature(config, "secrets"):
        pytest.skip("keyless: skipped secrets, this SDK has no secrets feature")
    # The feature asks for each credential by the id of the option it fills.
    ids = bound(((config.get("schemes") or [None])[0]))
    if not ids:
        pytest.skip("keyless: skipped secrets, no scheme of this SDK reads a credential option")
    find_nothing(monkeypatch)
    fetcher, sent = stub()
    held = [{
        "lookup": lambda name: HELD if name in ids else None,
        "describe": lambda: "keyless:held",
    }]
    ad = data(base_url=KEYLESS_BASE, **placed((feature_path("secrets", "active"), True),
                                              (feature_path("secrets", "providers"), held),
                                              (OPTION["utility"]["path"], {"fetcher": fetcher})))
    request = send_one(ad, sent)
    assert carries(request, HELD), "the held credential was not sent: " + repr(request)
    print("keyless: secrets, sent 1 request with the credential it held")


class _Station(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.name = "station"


# Station places the credential at the transport, as secrets does. An extend
# instance carries it, as station's adopt() does; this one places nothing, and
# secrets is off, where a config that starts it would place one.
def test_data_keyless_station(monkeypatch):
    config, _credential, sdkauth = keyless_config()
    if has_feature(config, "station"):
        pytest.skip("keyless: skipped station, this SDK generates the feature")
    if OPTION["extend"].get("retired") is not None:
        pytest.skip("keyless: skipped station, this SDK takes no extend instance")
    find_nothing(monkeypatch)
    fetcher, sent = stub()
    quiet = [(feature_path("secrets", "active"), False)] if has_feature(config, "secrets") else []
    ad = data(base_url=KEYLESS_BASE, **placed((feature_path("station", "active"), True),
                                              (OPTION["extend"]["path"], [_Station()]),
                                              (OPTION["utility"]["path"], {"fetcher": fetcher}), *quiet))
    assert_no_credential(send_one(ad, sent), sdkauth)
    print("keyless: station, sent 1 request, no credential")
