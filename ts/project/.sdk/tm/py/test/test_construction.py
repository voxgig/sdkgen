# ProjectName SDK construction test
#
# A client at construction: make_options over a config that declares a
# credential, its servers and its features, and over the option keys this
# SDK's own table moves, retypes, retires or does not use.

import base64
import copy
import json
import re
from urllib.parse import parse_qs, urlparse

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.schema import OPTION, OPTSPEC

from test.runner import at_home, at_path, credential, path_of, place, slot_ids, walk


# A base of its own, so the client takes the first scheme, not a server's.
KEYLESS_BASE = "https://keyless.example.test"

OFF = {"active": False}

ENTRIES = sorted(OPTION.values(), key=lambda entry: int(entry["slot"]))

# The text a masked value reads as: the table's default, else the spec's.
MASK = OPTION["clean.mask"].get("default")
if MASK is None:
    MASK = walk(OPTSPEC, OPTION["clean.mask"]["path"])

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

# The same with station generated beside secrets.
STATIONED = dict(CONFIG, feature=dict(CONFIG["feature"], station={}))

# The config's options where the generator sets them.
CONFIGURED = at_home(shared_config().get("options") or {})

# Whether the config itself sets a credential the first scheme reads.
KEYED = any(isinstance(walk(CONFIGURED, oid), str) and "" != walk(CONFIGURED, oid)
            for oid in slot_ids(FIRST)[:1])


def holding(paths, value):
    """Options holding a value at each of these paths."""
    opts = {}
    for path in paths:
        place(opts, path, value)
    return opts


def placed(path, value):
    opts = {}
    place(opts, path, value)
    return opts


def made(options, config=None):
    """The options make_options makes of these under a config, each at its path."""
    client = ProjectNameSDK.test(None, None)
    utility = client._utility
    ctx = utility.make_context({"options": options, "config": CONFIG if config is None else config}, None)
    ctx.client = client
    ctx.utility = utility
    return utility.make_options(ctx)


def construct(options):
    """The same, given and answered where the generator sets each option."""
    return at_home(made(at_path(options)))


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
    paths = CONFIG["credential"]
    refused({}, "auth_required", "set the " + " and ".join(paths) + " option",
            "set " + path_of("auth.active") + " to false")
    if 1 < len(paths):
        last = "the " + paths[-1] + " option"
        some = holding(paths[:-1], "k1")
        refused(some, "auth_required", last)
        place(some, paths[-1], "")
        refused(some, "auth_required", last)
    refused({"feature": {"secrets": {"active": False}}}, "auth_required")
    refused({"feature": {"station": {"active": False}}}, "auth_required")


def test_construction_exemptions():
    if not BOUND:
        pytest.skip("this SDK declares no scheme, so no credential is required")
    for options in [
        credential("k1", "s1"),
        {"auth": OFF},
        {"test": {"active": True}},
        {"feature": {"test": {"active": True}}},
        {"feature": {"secrets": {"active": True}}},
    ]:
        construct(options)


class _Station(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.name = "station"


# Station places the credential at the transport, as secrets does: generated,
# or carried by an extend instance, which is how station adopts a client.
def test_construction_an_active_station_exempts_it():
    if not BOUND:
        pytest.skip("this SDK declares no scheme, so no credential is required")
    on = {"active": True}
    at_home(made(at_path({"feature": {"station": on}}), STATIONED))
    with pytest.raises(Exception) as caught:
        made(at_path({"feature": {"station": OFF}}), STATIONED)
    assert "auth_required" == getattr(caught.value, "code", None), str(caught.value)
    refused({"feature": {"station": on}}, "feature_unknown", "no feature is named 'station'")
    if OPTION["extend"].get("retired") is None:
        construct({"feature": {"station": on}, "extend": [_Station()]})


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
    refused({"auth": OFF, "base": {"zz": "ZZVALUE1"}}, "options_invalid",
            path_of("base").split(".")[-1], "ZZVALUE1")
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
            "feature_unknown", "no feature is named '" + MASK + "'")
    construct({"auth": OFF, "feature": {"nosuch": {"active": False}}})
    construct({"auth": OFF, "feature": {"nosuch": {}}})
    carried = {"auth": OFF, "feature": {"nosuch": on}, "extend": [_Carrier()]}
    if OPTION["extend"].get("retired") is None:
        construct(carried)
    else:
        refused(carried, "option_retired", "the " + OPTION["extend"]["path"] + " option is retired")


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
    # Station places the credential after the auth step, which leaves no mark.
    if OPTION["extend"].get("retired") is None and "station" not in (config.get("feature") or {}):
        assert answer({"feature": {"station": {"active": True}}, "extend": [_Station()]}) == bare
        print("keyless: 401 with station active reads bare")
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


# client.options copies the map the client reads: a write into the copy, at
# any depth, or a replaced entry, changes no request, sent directly or by an
# operation's steps, and no later copy holds it. A write into its root
# context's options changes none either, and neither takes another map.
def test_construction_a_write_into_the_options_changes_no_request():
    sent = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        probe = sorted(k for k in (str(h).lower() for h in given) if k.startswith("x-probe-"))
        sent.append(urlparse(fullurl).netloc + " " + ",".join(probe))
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path({"base": KEYLESS_BASE, "auth": OFF,
                                     "headers": {"x-probe-a": "1"},
                                     "utility": {"fetcher": fetcher}}))
    point = {"parts": [], "args": {"params": []}, "params": [], "alias": {}, "transform": {}}

    def call():
        res = client.direct({"path": "/probe", "method": "GET"})
        assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
        utility = client.get_utility()
        ctx = utility.make_context({"opname": "list", "point": point}, client.get_root_ctx())
        for step in (utility.make_spec, utility.make_request, utility.make_response):
            _, err = step(ctx)
            if err is not None:
                raise err
        err = ctx.result.err if ctx.result is not None else None
        assert err is None, str(err)

    written = "https://written.example.test"
    call()
    held = client.options
    walk(held, path_of("headers"))["x-probe-b"] = "2"
    place(held, path_of("base"), written)
    call()
    place(held, path_of("headers"), {"x-probe-c": "3"}, True)
    call()
    root = client.get_root_ctx()
    walk(root.options, path_of("headers"))["x-probe-d"] = "4"
    place(root.options, path_of("base"), written)
    call()
    with pytest.raises(AttributeError):
        client.options = at_path({"headers": {"x-probe-e": "5"}})
    with pytest.raises(AttributeError):
        root.options = at_path({"headers": {"x-probe-f": "6"}})
    call()
    assert [urlparse(KEYLESS_BASE).netloc + " x-probe-a"] * 10 == sent
    read = client.options
    assert KEYLESS_BASE == walk(read, path_of("base"))
    assert ["x-probe-a"] == [k for k in (walk(read, path_of("headers")) or {})
                             if str(k).startswith("x-probe-")]


def refusal(options):
    """What make_options refuses these with: its code and message."""
    try:
        made(options)
    except Exception as err:
        return getattr(err, "code", None), str(err)
    return "", "nothing was refused: %r" % (options,)


def _check(cases):
    """Each refused alone, auth off beside it where that is another key."""
    off = path_of("auth.active")
    failed = []
    for options, code, at, text in cases:
        given = copy.deepcopy(options)
        if off.split(".")[0] != at.split(".")[0]:
            place(given, off, False)
        got, message = refusal(given)
        words = ": the " + at + " option " + text
        if code != got or not message.endswith(words):
            failed.append("%r: wanted %s ending %r, got %s: %s" % (options, code, words, got, message))
    assert [] == failed, "\n".join(failed)


def _moved_cases():
    """Each former path an active option lists, naming each option set there now."""
    taken = {}
    for entry in ENTRIES:
        if entry["active"] is True:
            for was in entry.get("was") or []:
                taken.setdefault(was, []).append(entry["path"])
    return [(placed(was, "sample"), "option_moved", was,
             "has moved: set " + " or ".join(sorted(paths)) + " instead")
            for was, paths in sorted(taken.items())]


def _literal(text):
    """A value as an option's record writes it: null, an integer, or a quoted string."""
    if "null" == text:
        return None
    if re.fullmatch(r"-?\d+", text):
        return int(text)
    return text[1:-1] if text[:1] in ("'", '"') else text


_SAMPLES = {"string": "prod", "map": {"region": "eu"}, "number": 1, "null": None}


def _earlier_cases():
    """A value in the form an option had, at the path it had it."""
    cases = []
    for entry in ENTRIES:
        earlier = entry.get("earlier")
        if entry["active"] is not True or not isinstance(earlier, dict):
            continue
        if "option_retyped" == earlier["code"]:
            value = _literal(earlier["text"].split(" in place of ")[-1])
        else:
            value = _SAMPLES.get(earlier["from"])
        cases.append((placed(earlier["at"], value), earlier["code"], earlier["at"], earlier["text"]))
    return cases


def _retired_cases():
    return [(placed(entry["path"], True), "option_retired", entry["path"],
             "is retired: " + entry["retired"])
            for entry in ENTRIES if isinstance(entry.get("retired"), str)]


def _unused_cases():
    """A credential no scheme reads, at its path or at a former path only such
    options list, the first of them in the table giving the reason."""
    listed = {was for entry in ENTRIES if entry["active"] is True
              for was in entry.get("was") or []}
    cases = {}
    for entry in ENTRIES:
        if isinstance(entry.get("unused"), str):
            for at in [entry["path"]] + (entry.get("was") or []):
                if at not in listed and at not in cases:
                    cases[at] = (placed(at, "sample"), "option_unused", at,
                                 "is not used: " + entry["unused"])
    return list(cases.values())


def test_construction_refuses_an_option_at_a_key_it_has_left():
    cases = _moved_cases() + [c for c in _earlier_cases() if "option_moved" == c[1]]
    assert cases, "this SDK's table moves no option"
    _check(cases)
    twice = [c for c in cases if " or " in c[3]]
    print("moved: refused %d key(s), %d naming more than one option" % (len(cases), len(twice)))


def test_construction_refuses_a_value_of_the_type_an_option_had():
    cases = [c for c in _earlier_cases() if "option_retyped" == c[1]]
    assert cases, "this SDK's table retypes no option"
    values = [walk(c[0], c[2]) for c in cases]
    assert any(isinstance(v, str) for v in values) and None in values, values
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
    taken = [moved[entry["path"]] for entry in ENTRIES
             if isinstance(entry.get("unused"), str) and entry["path"] in moved]
    if not cases and not taken:
        pytest.skip("this SDK reads every credential its table holds")
    _check(cases + taken)
    print("unused: refused %d key(s), %d an active option took over" % (len(cases), len(taken)))


# Given several keys it refuses, the constructor names the deepest, and of
# keys as deep, the first in the option table, whatever order they are given in.
def test_construction_refuses_the_deepest_key_first():
    first = {}
    for entry in ENTRIES:
        for at in ((entry.get("was") or []) if entry["active"] is True else []) + \
                ([entry["path"]] if isinstance(entry.get("retired"), str) else []):
            first.setdefault(at, entry["slot"])
    cases = sorted(_moved_cases() + _retired_cases(), key=lambda c: first[c[2]])

    def depth(c):
        return len(c[2].split("."))

    def apart(a, b):
        return a[2].split(".")[0] != b[2].split(".")[0]

    def pair(deeper):
        for a in cases:
            b = next((c for c in cases if first[c[2]] > first[a[2]] and apart(a, c) and
                      (depth(c) > depth(a) if deeper else depth(c) == depth(a))), None)
            if b is not None:
                return a, b
        raise AssertionError("no two keys to compare: " + ", ".join(c[2] for c in cases))

    def names(want, options):
        code, message = refusal(options)
        assert want[1] == code, message
        assert message.endswith(": the " + want[2] + " option " + want[3]), message

    # A shallow key early in the table and a deeper one after it: the first in
    # the table alone would name the shallow one.
    shallow, deep = pair(True)
    early, late = pair(False)
    for want, other in ((deep, shallow), (early, late)):
        names(want, {**want[0], **other[0]})
        names(want, {**other[0], **want[0]})
    print("deepest: %s over %s, %s over %s" % (deep[2], shallow[2], early[2], late[2]))


def test_construction_test_active_puts_the_client_in_test_mode():
    testmode = placed(OPTION["test.active"]["path"], True)
    out = made(testmode)
    assert walk(out, OPTION["test.active"]["path"]) is True
    assert walk(out, path_of("feature.test.active")) is True, walk(out, OPTION["feature"]["path"])
    client = ProjectNameSDK(testmode)
    assert walk(client.options, path_of("feature.test.active")) is True


# A caller's list replaces the default whole, never merged with it by index,
# whether the option's own default or a config's list sits beneath it.
def test_construction_a_list_replaces_its_default_whole():
    lists = [entry for entry in ENTRIES if entry["active"] is True
             and isinstance(entry.get("default"), list) and 1 < len(entry["default"])]
    assert lists, "this SDK's table has no list of two or more defaults"
    listed = copy.deepcopy(CONFIG["options"])
    for entry in lists:
        place(listed, entry["path"], list(reversed(entry["default"])))
    for entry in lists:
        for cfg in (CONFIG, dict(CONFIG, options=listed)):
            beneath = walk(cfg["options"], entry["path"])
            beneath = entry["default"] if beneath is None else beneath
            given = placed(path_of("auth.active"), False)
            place(given, entry["path"], [entry["default"][0]])
            assert [entry["default"][0]] == walk(made(given, cfg), entry["path"]), entry["path"]
            assert beneath == walk(made(placed(path_of("auth.active"), False), cfg),
                                   entry["path"]), entry["path"]
    print("lists: " + ", ".join(entry["path"] for entry in lists) + " replaced whole")


# Each map an option with a default sits in: an empty one is filled, and a
# value of another kind is refused, never replaced by the defaults. So is one
# in place of the feature map that test mode switches the mock on in.
def test_construction_refuses_a_value_given_where_an_option_takes_a_map():
    typed = [entry for entry in ENTRIES if entry["active"] is True and "default" in entry]
    keys = [entry["path"].split(".") for entry in typed]
    maps = sorted({".".join(k[:i + 1]) for k in keys for i in range(len(k) - 1)})
    assert maps, "this SDK's table has no option with a default inside a map"

    for path in maps:
        given = placed(path, {})
        place(given, path_of("auth.active"), False)
        out = made(given)
        for entry in typed:
            if entry["path"].startswith(path + "."):
                assert entry["default"] == walk(out, entry["path"]), entry["path"]

    def testmode(opts):
        place(opts, OPTION["test.active"]["path"], True)
        return opts

    cases = [placed(path, value) for path in maps for value in (123, "x")] + \
        [testmode(placed(path, 5)) for path in (OPTION["feature"]["path"], path_of("feature.test"))]
    for opts in cases:
        with pytest.raises(Exception) as caught:
            made(opts)
        assert "options_invalid" == getattr(caught.value, "code", None), \
            json.dumps(opts) + ": " + str(caught.value)
    print("construction: refused %d value(s) given where a map is expected" % len(cases))


def _sent(options):
    """What one request of a client of these options carried."""
    seen = []

    def fetcher(ctx, fullurl, fetchdef):
        given = (fetchdef or {}).get("headers") or {}
        seen.append({"url": fullurl, "headers": {str(k).lower(): str(v) for k, v in given.items()}})
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path(dict(options, base=KEYLESS_BASE, utility={"fetcher": fetcher})))
    res = client.direct({"path": "/probe", "method": "GET"})
    assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
    return json.dumps(seen[0])


# Each scheme placing a credential where the primary does reads it from the
# options its kind binds, wherever this SDK sets them; auth off sends none.
def test_construction_a_credential_goes_through_its_scheme():
    schemes = shared_config().get("schemes") or []

    def where(scheme):
        return ((scheme or {}).get("auth") or {}).get("in") or "header"

    placing = [s for s in schemes if s.get("kind") in ("apikey", "bearer", "basic")
               and where(s) == where(schemes[0])]
    if not placing:
        pytest.skip("this SDK declares no scheme placing a credential where its primary does")
    pair = base64.b64encode(b"ZZKEY01:ZZPASS01").decode()
    for scheme in placing:
        keys = credential("ZZKEY01", "ZZPASS01", scheme)
        assert keys, scheme
        wire = _sent(dict(keys, auth={"scheme": scheme["name"]}) if scheme.get("name") else keys)
        assert (pair if "basic" == scheme["kind"] else "ZZKEY01") in wire, wire
        off = _sent(dict(keys, auth=OFF))
        assert "ZZKEY01" not in off and "ZZPASS01" not in off, off
        print("credential: %s through %s, none with auth off" % (scheme["kind"], ", ".join(slot_ids(scheme))))
