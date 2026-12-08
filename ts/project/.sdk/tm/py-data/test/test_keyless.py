# ProjectName Data — data() with no credential, outside test mode.
#
# Built as the SDK's own keyless construction test builds its client: created,
# with its one request carrying no credential, unless the project requires the
# credential, when data() refuses before the SDK is built.

from __future__ import annotations

import re
from urllib.parse import parse_qs, urlparse

import pytest

from projectname_data import auth, data
from projectname_sdk.config import shared_config


# A base of its own, so the client takes the first scheme, not a server's.
KEYLESS_BASE = "https://keyless.example.test"


def test_data_keyless(monkeypatch):
    config = shared_config()
    options = config.get("options") or {}
    schemes = config.get("schemes") or []
    scheme = schemes[0] if schemes else {}
    credential = scheme.get("credential")
    if not isinstance(credential, list):
        credential = config.get("credential") or []
    sdkauth = scheme.get("auth")
    if not isinstance(sdkauth, dict):
        sdkauth = options.get("auth") or {}
    if "hmac" == scheme.get("kind"):
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if any(isinstance(options.get(name), str) and "" != options.get(name)
           for name in ("apikey", "secret")):
        pytest.skip("keyless: skipped, this SDK's config sets a credential")

    # Nothing to find: no Colab secret and no environment variable.
    monkeypatch.setattr(auth, "from_colab", lambda key: auth.NOT_FOUND)
    monkeypatch.setattr(auth, "from_env", lambda key: auth.NOT_FOUND)

    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        sent.append({"url": fullurl, "headers": {str(k).lower(): str(v) for k, v in given.items()}})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    if credential:
        with pytest.raises(ValueError) as caught:
            data(base_url=KEYLESS_BASE, utility={"fetcher": fetcher})
        assert "No API credential found" in str(caught.value), str(caught.value)
        assert 0 == len(sent), "a refused client sent a request"
        print("keyless: refused without " + ", ".join(credential))
        return

    ad = data(base_url=KEYLESS_BASE, utility={"fetcher": fetcher})
    res = ad.sdk.direct({"path": "/keyless", "method": "GET"})
    assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
    assert 1 == len(sent), "one request"

    seen = repr(sent[0])
    name = sdkauth.get("name") if isinstance(sdkauth.get("name"), str) else ""
    where = sdkauth.get("in") or "header"
    for header in ["authorization", "cookie", name.lower() if "header" == where else ""]:
        assert header not in sent[0]["headers"], header + " was sent: " + seen
    assert not any(re.match(r"(?i)(basic|bearer)\b", v) for v in sent[0]["headers"].values()), \
        "a credential header was sent: " + seen
    if "query" == where and "" != name:
        assert name not in parse_qs(urlparse(sent[0]["url"]).query, keep_blank_values=True), \
            "the credential parameter was sent: " + seen
    print("keyless: sent 1 request, no credential")
