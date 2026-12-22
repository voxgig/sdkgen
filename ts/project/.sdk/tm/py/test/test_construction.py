# ProjectName SDK construction test
#
# make_options over a config that declares a credential, its servers and its
# features: a client without the credential is refused unless exempt, a server
# is chosen by name, and only a generated feature can be switched on.

import base64
import re
from urllib.parse import parse_qs, urlparse

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.schema import OPTION
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from test.runner import at_home, at_path, credential, path_of, place, slot_ids


# The options the first scheme of this SDK reads its credential from.
FIRST = (shared_config().get("schemes") or [None])[0]
BOUND = slot_ids(FIRST)[:2]

CONFIG = {
    "main": {"name": "Probe"},
    "feature": {"secrets": {}, "test": {}},
    "options": at_path({
        "base": "https://{region}.api.example.test",
        "server": {"variable": {"region": "eu"}},
    }),
    "servers": [
        {"name": "production", "url": "https://{region}.api.example.test",
         "variables": {"region": "eu"}},
        {"name": "sandbox", "url": "https://sandbox.example.test"},
    ],
    "credential": [OPTION[oid]["path"] for oid in BOUND],
}

# The config's options where the generator sets them.
CONFIGURED = at_home(shared_config().get("options") or {})

# Whether the config itself sets a credential the first scheme reads.
KEYED = any(isinstance(vs.getpath(CONFIGURED, oid), str) and "" != vs.getpath(CONFIGURED, oid)
            for oid in slot_ids(FIRST)[:1])

OFF = {"active": False}


def holding(paths, value):
    """Options holding a value at each of these paths."""
    opts = {}
    for path in paths:
        place(opts, path, value)
    return opts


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
    if not BOUND:
        pytest.skip("this SDK declares no scheme, so no credential is required")
    named = " and ".join(CONFIG["credential"])
    refused({}, "auth_required", "set the " + named + " option",
            "set " + path_of("auth.active") + " to false")
    if 1 < len(BOUND):
        last = "the " + CONFIG["credential"][-1] + " option"
        refused(holding(CONFIG["credential"][:-1], "k1"), "auth_required", last)
        refused(dict(holding(CONFIG["credential"][:-1], "k1"),
                     **holding(CONFIG["credential"][-1:], "")), "auth_required", last)
    refused({"feature": {"secrets": {"active": False}}}, "auth_required")


def test_construction_exemptions():
    for options in [
        credential("k1", "s1"),
        {"auth": OFF},
        {"test": {"active": True}},
        {"feature": {"test": {"active": True}}},
        {"feature": {"secrets": {"active": True}}},
    ]:
        construct(options)


def test_construction_names_a_server():
    for options, base in [
        ({"server": {"name": "sandbox"}}, "https://sandbox.example.test"),
        ({"server": {"name": "production"}}, "https://eu.api.example.test"),
        ({"server": {"name": "sandbox"}, "base": "http://localhost:9000"}, "http://localhost:9000"),
        ({}, "https://eu.api.example.test"),
        ({"server": {"variable": {"region": "us"}}}, "https://us.api.example.test"),
    ]:
        assert base == construct(dict(options, auth=OFF))["base"], options
    refused({"auth": OFF, "server": {"name": "prod"}}, "server_unknown", "'prod'",
            "production, sandbox")
    refused({"auth": OFF, "server": {"name": "prod"}, "test": {"active": True}}, "server_unknown")


def test_construction_refuses_an_unfillable_server_variable():
    refused({"auth": OFF, "server": {"variable": {"region": ""}}}, "server_var_required",
            "the server variable 'region' is required", "https://{region}.api.example.test")
    assert "https://test-region.api.example.test" == construct(
        {"server": {"variable": {"region": ""}}, "test": {"active": True}})["base"]


def test_construction_refuses_an_invalid_option():
    refused({"auth": OFF, "base": {"zz": "ZZVALUE1"}}, "options_invalid", "base", "ZZVALUE1")
    # The value is a credential where the SDK takes one, else a value to clean.
    keys = credential("ZZSECRET1", "s1") or {"clean": {"values": ["ZZSECRET1"]}}
    with pytest.raises(Exception) as caught:
        construct(dict(keys, base={"zz": "ZZSECRET1"}))
    assert "options_invalid" == getattr(caught.value, "code", None), str(caught.value)
    assert "ZZSECRET1" not in str(caught.value) + repr(caught.value.to_json())


class _Carrier:
    name = "nosuch"


def test_construction_refuses_a_feature_the_sdk_does_not_generate():
    on = {"active": True}
    refused({"auth": OFF, "feature": {"nosuch": on}}, "feature_unknown",
            "no feature is named 'nosuch'", "the SDK generates secrets, test")
    refused({"auth": OFF, "feature": [dict(on, name="nosuch")]}, "feature_unknown", "'nosuch'")
    refused({"feature": {"nosuch": on, "secrets": on}}, "feature_unknown", "'nosuch'")
    refused({"auth": OFF, "clean": {"values": ["nosuch"]}, "feature": {"nosuch": on}},
            "feature_unknown", "no feature is named '[redacted]'")
    construct({"auth": OFF, "feature": {"nosuch": {"active": False}}})
    construct({"auth": OFF, "feature": {"nosuch": {}}})
    carried = {"auth": OFF, "feature": {"nosuch": on}, "extend": [_Carrier()]}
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
    required = scheme.get("credential")
    if not isinstance(required, list):
        required = config.get("credential") or []
    auth = scheme.get("auth")
    if not isinstance(auth, dict):
        auth = options.get("auth") or {}
    if "hmac" == scheme.get("kind"):
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if KEYED:
        pytest.skip("keyless: skipped, this SDK's config sets a credential")

    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        sent.append({"url": fullurl, "headers": {str(k).lower(): str(v) for k, v in given.items()}})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    opts = {"base": KEYLESS_BASE, "utility": {"fetcher": fetcher}}

    if required:
        with pytest.raises(Exception) as caught:
            ProjectNameSDK(at_path(opts))
        err = caught.value
        assert "auth_required" == getattr(err, "code", None), str(err)
        for name in list(required) + ["set " + path_of("auth.active") + " to false"]:
            assert name in str(err), str(err)
        assert 0 == len(sent), "a refused client sent a request"
        print("keyless: refused without " + ", ".join(required))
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
    required = scheme.get("credential")
    if not isinstance(required, list):
        required = config.get("credential") or []
    needs = scheme.get("needs")
    if not isinstance(needs, list):
        needs = config.get("needs") or []
    if "hmac" == scheme.get("kind"):
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if KEYED:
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

    if 0 == len(required):
        assert answer({}) == (bare if 0 == len(needs) else bare + unset(needs))
        print("keyless: 401 names " + ("no option" if 0 == len(needs) else named))
        if 1 < len(needs):
            assert answer(holding(needs[1:], "k1")) == bare + unset(needs[:1])
            print("keyless: 401 with " + " and ".join(needs[1:]) + " set names " + needs[0])
    if 0 < len(needs):
        assert answer({"auth": OFF}) == bare + ": auth is switched off for this client"
        print("keyless: 401 with auth off says so")
    keyed = answer(holding(needs, "k1") if 0 < len(needs) else credential("k1"))
    assert keyed == bare
    print("keyless: 401 with a credential reads " + keyed)
    if required:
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
    for off in ({}, {"auth": OFF}):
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


# The client reads its options once, from a map of its own that client.options
# copies on each read: a write into its options or its root context's, at any
# depth, or a replaced entry, changes no request, and neither takes another map.
def test_construction_a_write_into_the_options_changes_no_request():
    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        sent.append(sorted(k for k in (str(h).lower() for h in given) if k.startswith("x-probe-")))
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path({"base": KEYLESS_BASE, "auth": OFF,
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
    held = vs.getpath(client.options, path_of("headers")) or {}
    assert ["x-probe-a"] == [k for k in held if str(k).startswith("x-probe-")]


def made(options):
    """The options make_options returns for these, at this SDK's paths."""
    client = ProjectNameSDK.test(None, None)
    utility = client._utility
    ctx = utility.make_context({"options": options, "config": CONFIG}, None)
    ctx.client = client
    ctx.utility = utility
    return utility.make_options(ctx)


def placed(path, value):
    opts = {}
    place(opts, path, value)
    return opts


def refusal(options):
    with pytest.raises(Exception) as caught:
        made(options)
    return getattr(caught.value, "code", None), str(caught.value)


# The cases a constructor refuses before it validates anything: an option set
# where it was set before 5.0.0, a value of the type it had, and a retired one.
def _moved_cases():
    taken = {}
    for entry in OPTION.values():
        if entry["active"] is True:
            for was in entry.get("was") or []:
                taken.setdefault(was, []).append(entry["path"])
    return [(placed(was, "sample"), "option_moved", was,
             "has moved: set " + " or ".join(sorted(paths)) + " instead")
            for was, paths in sorted(taken.items())]


def _literal(text):
    # The form a value had, as the option's record writes it.
    if "null" == text:
        return None
    if re.fullmatch(r"-?\d+", text):
        return int(text)
    return text[1:-1] if text[:1] in "'\"" else text


_SAMPLES = {"string": "prod", "map": {"region": "eu"}}


def _earlier_cases():
    cases = []
    for entry in OPTION.values():
        earlier = entry.get("earlier")
        if entry["active"] is not True or not isinstance(earlier, dict):
            continue
        if "option_retyped" == earlier["code"]:
            value = _literal(earlier["text"].split(" in place of ")[-1])
        else:
            value = _SAMPLES[earlier["from"]]
        cases.append((placed(earlier["at"], value), earlier["code"], earlier["at"], earlier["text"]))
    return cases


def _retired_cases():
    return [(placed(entry["path"], True), "option_retired", entry["path"],
             "is retired: " + entry["retired"])
            for entry in OPTION.values() if isinstance(entry.get("retired"), str)]


# A credential no scheme reads, at its path or at a former path that only
# such options list, the first of them in the table giving the reason.
def _unused_cases():
    listed = {was for entry in OPTION.values() if entry["active"] is True
              for was in entry.get("was") or []}
    cases = {}
    for entry in sorted(OPTION.values(), key=lambda e: int(e["slot"])):
        if isinstance(entry.get("unused"), str):
            for at in [entry["path"]] + (entry.get("was") or []):
                if at not in listed and at not in cases:
                    cases[at] = (placed(at, "sample"), "option_unused", at,
                                 "is not used: " + entry["unused"])
    return list(cases.values())


def _check(cases):
    failed = []
    for options, code, at, text in cases:
        got, message = refusal(dict(options, auth=OFF) if "auth" not in options else options)
        words = ": the " + at + " option " + text
        if code != got or not message.endswith(words):
            failed.append("%r: wanted %s ending %r, got %s: %s" % (options, code, words, got, message))
    assert [] == failed, "\n".join(failed)


def test_construction_refuses_an_option_at_a_key_it_has_left():
    cases = _moved_cases() + [c for c in _earlier_cases() if "option_moved" == c[1]]
    assert cases, "this SDK's table moves no option"
    _check(cases)
    twice = [c for c in cases if " or " in c[3]]
    print("moved: refused %d key(s), %d naming more than one option" % (len(cases), len(twice)))


def test_construction_refuses_a_value_of_the_type_an_option_had():
    cases = [c for c in _earlier_cases() if "option_retyped" == c[1]]
    assert cases, "this SDK's table retypes no option"
    forms = {type(vs.getpath(c[0], c[2])).__name__ for c in cases}
    assert {"str", "NoneType"} <= forms, forms
    _check(cases)
    print("retyped: refused %d value(s)" % len(cases))


def test_construction_refuses_a_retired_option():
    cases = _retired_cases()
    assert cases, "this SDK's table retires no option"
    _check(cases)
    print("retired: refused %d option(s)" % len(cases))


def test_construction_refuses_a_credential_no_scheme_reads():
    cases = _unused_cases()
    # A path an active option lists is refused as moved, though an unused
    # option sits at it.
    moved = {c[2]: c for c in _moved_cases()}
    taken = [moved[entry["path"]] for entry in OPTION.values()
             if isinstance(entry.get("unused"), str) and entry["path"] in moved]
    if not cases and not taken:
        pytest.skip("this SDK reads every credential its table holds")
    _check(cases + taken)
    print("unused: refused %d key(s), %d an active option took over" % (len(cases), len(taken)))


# Given several keys it refuses, the constructor names the deepest, and of
# keys as deep, the first in the option table.
def test_construction_refuses_the_deepest_key_first():
    moved = {c[2]: c for c in _moved_cases()}
    retired = {c[2]: c for c in _retired_cases()}
    assert "prefix" in moved and "suffix" in moved and "auth.basic" in retired, \
        sorted(list(moved) + list(retired))
    code, message = refusal({"prefix": "x", "auth": {"basic": True}})
    assert "option_retired" == code and message.endswith(": the auth.basic option " +
                                                         retired["auth.basic"][3]), message
    slot = {}
    for entry in OPTION.values():
        if isinstance(entry.get("retired"), str):
            slot[entry["path"]] = entry["slot"]
        if entry["active"] is True:
            for was in entry.get("was") or []:
                slot[was] = entry["slot"]
    # A shallow key early in the table and a deeper one after it: the first in
    # the table alone would name the shallow one.
    cases = sorted(_moved_cases() + _retired_cases(), key=lambda c: slot[c[2]])
    shallow = next(c for c in cases if "." not in c[2])
    deep = next((c for c in cases if "." in c[2] and slot[c[2]] > slot[shallow[2]]
                 and c[2].split(".")[0] != shallow[2]), None)
    assert deep is not None, [c[2] for c in cases]
    code, message = refusal(dict(shallow[0], **deep[0]))
    assert deep[1] == code and message.endswith(": the " + deep[2] + " option " + deep[3]), message
    first = min(["prefix", "suffix"], key=lambda was: slot[was])
    code, message = refusal({"auth": OFF, "suffix": "y", "prefix": "x"})
    assert "option_moved" == code and message.endswith(": the " + first + " option " +
                                                       moved[first][3]), message


def test_construction_test_active_puts_the_client_in_test_mode():
    out = made({"test": {"active": True}})
    assert vs.getpath(out, OPTION["test.active"]["path"]) is True
    assert vs.getpath(out, "feature.test.active") is True, out.get("feature")
    client = ProjectNameSDK(at_path({"test": {"active": True}}))
    assert vs.getpath(client.options, "feature.test.active") is True


def test_construction_a_list_replaces_its_default_whole():
    path = OPTION["clean.keys"]["path"]
    assert isinstance(OPTION["clean.keys"].get("default"), list) and \
        1 < len(OPTION["clean.keys"]["default"]), OPTION["clean.keys"].get("default")
    assert ["zzkey"] == vs.getpath(made({"auth": OFF, "clean": placed("keys", ["zzkey"])}), path)
    assert OPTION["clean.keys"]["default"] == vs.getpath(made({"auth": OFF}), path)


def _sent(options):
    """What one request of a client of these options carried: its URL and headers."""
    seen = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        seen.append({"url": fullurl, "headers": {str(k).lower(): str(v) for k, v in given.items()}})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path(dict(options, base=KEYLESS_BASE, utility={"fetcher": fetcher})))
    res = client.direct({"path": "/probe", "method": "GET"})
    assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
    return seen[0]


# Each scheme of this SDK reads its credential from the options its kind
# binds, wherever this SDK sets them, and switching auth off sends none.
def test_construction_a_credential_goes_through_its_scheme():
    schemes = [s for s in shared_config().get("schemes") or []
               if s.get("kind") in ("apikey", "bearer", "basic")]
    if not schemes:
        pytest.skip("this SDK declares no scheme that places a credential")
    for scheme in schemes:
        keys = credential("ZZKEY01", "ZZPASS01", scheme)
        assert keys, scheme
        given = dict(keys, auth={"scheme": scheme["name"]}) if scheme.get("name") else keys
        wire = _sent(given)
        seen = repr(wire)
        if "basic" == scheme["kind"]:
            assert any(base64.b64encode(b"ZZKEY01:ZZPASS01").decode() in v
                       for v in wire["headers"].values()), seen
        else:
            assert "ZZKEY01" in seen, seen
        off = _sent(dict(keys, auth=OFF))
        assert "ZZKEY01" not in repr(off) and "ZZPASS01" not in repr(off), repr(off)
        print("credential: %s through %s, none with auth off" % (scheme["kind"], ", ".join(keys)))
