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
from projectname_sdk.config import make_config, shared_config
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.schema import OPTION, OPTSPEC

from test.runner import (
    as_given, at_home, at_path, credential, filled, path_of, place, set_ids, slot_ids, walk)


# A base of its own, so the client takes the first scheme, not a server's.
KEYLESS_BASE = "https://keyless.example.test"

OFF = {"active": False}

ENTRIES = sorted(OPTION.values(), key=lambda entry: int(entry["slot"]))

# The text a masked value reads as: the table's default, else the spec's.
MASK = OPTION["clean.mask"].get("default")
if MASK is None:
    MASK = walk(OPTSPEC, OPTION["clean.mask"]["path"])

# The options the first scheme of this SDK reads its credential from.
BOUND = slot_ids((shared_config().get("schemes") or [None])[0])[:2]

# The sets of schemes a client chooses between, and the first.
SETS = shared_config().get("sets") or []
FIRST = SETS[0] if SETS else None


def id_path(id):
    entry = OPTION.get(id)
    return entry["path"] if entry is not None else id


def _listed(*found):
    return next((each for each in found if isinstance(each, list)), [])


# What the first set is refused without, the options that set it, and
# whether a scheme of it signs, by path.
_SCHEME0 = (shared_config().get("schemes") or [{}])[0] or {}
FIRST_REQUIRED = [id_path(id) for id in FIRST.get("credential") or []] if FIRST is not None else \
    _listed(_SCHEME0.get("credential"), shared_config().get("credential"))
FIRST_NEEDS = [id_path(id) for id in FIRST.get("option") or []] if FIRST is not None else \
    _listed(_SCHEME0.get("needs"), shared_config().get("needs"))
FIRST_SIGNS = any("hmac" == s.get("kind") for s in (
    FIRST.get("scheme") or [] if FIRST is not None else (shared_config().get("schemes") or [])[:1]))

# The first of the servers the tests declare, by the name this SDK's own has
# where it requires one.
NAMED = OPTION["server.name"].get("example") or "production"

CONFIG = {
    "main": {"name": "Probe"},
    "feature": {"secrets": {}, "test": {}},
    "options": at_path({
        "base": "https://{region}.api.example.test",
        "server": {"variable": {"region": "eu"}},
    }),
    "servers": [
        {"name": NAMED, "url": "https://{region}.api.example.test",
         "variables": {"region": "eu"}},
        {"name": "sandbox", "url": "https://sandbox.example.test"},
    ],
    "credential": [OPTION[oid]["path"] for oid in BOUND],
}

# The same with station generated beside secrets.
STATIONED = dict(CONFIG, feature=dict(CONFIG["feature"], station={}))

# The config's options where the generator sets them.
CONFIGURED = at_home(shared_config().get("options") or {})

# Whether the config itself sets a credential the first set reads.
KEYED = any(isinstance(walk(CONFIGURED, oid), str) and "" != walk(CONFIGURED, oid)
            for oid in (set_ids(FIRST) if FIRST is not None else BOUND)[:1])


def resolver(options):
    """The active feature that resolves the credential, in these options."""
    for name in ["secrets", "station"]:
        if walk(options, path_of("feature." + name + ".active")) is True:
            return name
    return None


def resolved():
    """Why a config that starts such a feature leaves the keyless tests nothing to prove."""
    name = resolver(ProjectNameSDK(at_path({"base": KEYLESS_BASE, "auth": OFF})).options)
    return None if name is None else "keyless: skipped, the " + name + " feature resolves the credential"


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


def spellings(name):
    """A header name in lower case, and with its first letter upper case."""
    return [name.lower(), name[:1].upper() + name[1:].lower()]


def spelled(fetchdef):
    """A request's headers as spelled."""
    return [(str(k), str(v)) for k, v in ((fetchdef or {}).get("headers") or {}).items()]


def values_of(given, name):
    """The values a request carries under a header name, however it is spelled."""
    return [value for key, value in given if name.lower() == key.lower()]


def made(options, config=None):
    """The options make_options makes of these under a config, each at its path."""
    client = ProjectNameSDK.test(None, None)
    utility = client._utility
    ctx = utility.make_context({"options": options, "config": CONFIG if config is None else config}, None)
    ctx.client = client
    ctx.utility = utility
    return utility.make_options(ctx)


def construct(options):
    """The same, given and answered where the generator sets each option. A
    base or a scheme filled in here would replace the config's."""
    return at_home(made(filled(as_given(options), path_of("base"), path_of("auth.scheme"))))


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
    assert "station" == resolver(at_path({"feature": {"station": on}}))
    assert resolver(at_path({"feature": {"station": OFF}})) is None


def test_construction_names_a_server():
    for options, base in [
        ({"server": {"name": "sandbox"}}, "https://sandbox.example.test"),
        ({"server": {"name": NAMED}}, "https://eu.api.example.test"),
        ({"server": {"name": "sandbox"}, "base": "http://localhost:9000"}, "http://localhost:9000"),
        ({}, "https://eu.api.example.test"),
        ({"server": {"variable": {"region": "us"}}}, "https://us.api.example.test"),
    ]:
        assert base == construct(dict(options, auth=OFF))["base"], options
    refused({"auth": OFF, "server": {"name": "prod"}}, "server_unknown", "'prod'",
            NAMED + ", sandbox")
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
    required = FIRST_REQUIRED
    placing = [s for s in (FIRST.get("scheme") or [] if FIRST is not None
                           else [{"auth": CONFIGURED.get("auth") or {}}])
               if "hmac" != s.get("kind")]
    if FIRST_SIGNS:
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if resolved() is not None:
        pytest.skip(resolved())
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
    for scheme in placing:
        auth = scheme.get("auth") if isinstance(scheme.get("auth"), dict) else {}
        name = auth.get("name") if isinstance(auth.get("name"), str) else ""
        where = auth.get("in") or "header"
        for header in ["authorization", "cookie", name.lower() if "header" == where else ""]:
            assert header not in sent[0]["headers"], header + " was sent: " + seen
        if "query" == where and "" != name:
            assert name not in parse_qs(urlparse(sent[0]["url"]).query, keep_blank_values=True), \
                "the credential parameter was sent: " + seen
    assert not any(re.match(r"(?i)(basic|bearer)\b", v) for v in sent[0]["headers"].values()), \
        "a credential header was sent: " + seen
    print("keyless: sent 1 request, no credential")


# The keyless client's request answered 401, through the steps an operation
# takes from its point to its response: the error names the options the
# scheme takes that the client has not set, and only those. With auth
# switched off it says that, and with a credential it reads as it always has.
def test_construction_keyless_401():
    config = shared_config()
    options = CONFIGURED
    required = FIRST_REQUIRED
    needs = FIRST_NEEDS
    if FIRST_SIGNS:
        pytest.skip("keyless: skipped, the first scheme signs, which the hmac feature does")
    if resolved() is not None:
        pytest.skip(resolved())
    if KEYED:
        pytest.skip("keyless: skipped, this SDK's config sets a credential")

    # The headers the transport was given last, as spelled.
    given = []

    def fetcher(ctx, fullurl, fetchdef):
        given[:] = spelled(fetchdef)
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
    keys = holding(needs, "k1") if 0 < len(needs) else credential("k1")
    keyed = answer(keys)
    assert keyed == bare
    print("keyless: 401 with a credential reads " + keyed)
    # Station places the credential after the auth step, which leaves no mark.
    if OPTION["extend"].get("retired") is None and "station" not in (config.get("feature") or {}):
        assert answer({"feature": {"station": {"active": True}}, "extend": [_Station()]}) == bare
        print("keyless: 401 with station active reads bare")
    if required:
        return

    # The caller's own header under the scheme's name, in lower case and with its
    # first letter upper case: it goes out where the client places no credential
    # and gives way to the one it places, one header either way, and the refusal
    # names no option. A set of several schemes has no one name.
    lone = FIRST is None or 1 == len(FIRST.get("scheme") or [])
    auth = ((FIRST.get("scheme") or [{}])[0] if FIRST is not None else {}).get("auth")
    if not isinstance(auth, dict):
        auth = options.get("auth") or {}
    # The config omits the name where it is the default.
    lower = (auth.get("name") if isinstance(auth.get("name"), str)
             else "authorization" if needs else "").lower()
    if not lone or "header" != (auth.get("in") or "header") or "" == lower:
        print("keyless: 401 with the caller's own header: none, the scheme places no header")
        return
    sent = replaced = read = 0
    for own in spellings(lower):
        for opts in ({}, {"auth": OFF}, keys):
            which = own + " with " + json.dumps(opts) + ": "
            said = answer(dict({"headers": {own: "OWN01"}}, **opts))
            values = values_of(given, lower)
            assert 1 == len(values), which + repr(given)
            if opts is keys:
                assert "OWN01" != values[0], which + "not replaced by the credential"
                replaced += 1
            else:
                assert "OWN01" == values[0], which + repr(given)
                sent += 1
            assert said == bare, which + said
            read += 1
    print("keyless: 401 with the caller's own header: sent %d, replaced %d, bare %d" %
          (sent, replaced, read))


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


def refusal(options, config=None):
    """What make_options refuses these with: its code and message."""
    try:
        made(options, config)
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


# A client outside test mode has to set a required option, and one of a
# feature's only where it turns the feature on, however it does.
def test_construction_a_required_option():
    required = [entry for entry in ENTRIES if entry["required"] is True]
    if not required:
        pytest.skip("this SDK requires no option")

    def at(name):
        return path_of("feature." + name + ".active")

    def given(on, testmode=False):
        opts = as_given({"base": KEYLESS_BASE, "auth": OFF})
        for path in [at(name) for name in on] + ([OPTION["test.active"]["path"]] if testmode else []):
            place(opts, path, True)
        return opts

    def switched(name):
        """The config as a model that turns the feature on leaves it."""
        cfg = make_config()
        inside = path_of("feature") + "." + name + "."
        path = at(name)
        place(cfg, "feature." + name + ".options." + path[len(inside):] if path.startswith(inside)
              else "options." + path, True)
        return cfg

    # A test client is refused for none, and shows which start with no value.
    names = [name for name in dict.fromkeys(entry.get("feature") for entry in required)
             if name is not None and "test" != name]
    held = made(given(names, True), shared_config())
    unset = [entry for entry in required if walk(held, entry["path"]) in (None, "")]
    own = [name for name in names if walk(made(given([], True), shared_config()), at(name)) is True]
    counts = {"refused": 0, "created": 0}

    def judge(options, on, cfg=None):
        want = next((e for e in unset if e.get("feature") is None or e["feature"] in on), None)
        code, message = refusal(options, shared_config() if cfg is None else cfg)
        if want is None:
            assert "" == code, message
        else:
            assert "option_required" == code, message
            assert message.endswith(": the " + want["path"] + " option is required"), message
        counts["created" if want is None else "refused"] += 1

    judge(given([]), own)
    for name in names:
        others = [n for n in own if n != name]
        off = given([])
        place(off, at(name), False)
        judge(given([name]), others + [name])
        judge(given([]), others + [name], switched(name))
        judge(off, others)
        judge(off, others, switched(name))
        if at(name) == path_of("feature") + "." + name + ".active":
            listed = given([])
            place(listed, path_of("feature"), [{"name": name, "active": True}], True)
            judge(listed, others + [name])
    print("required: refused %d client(s), created %d with its feature off" %
          (counts["refused"], counts["created"]))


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


# Each scheme a set sends alone, placing a credential, reads it from the
# options its kind binds, wherever this SDK sets them; auth off sends none.
def test_construction_a_credential_goes_through_its_scheme():
    placing = [s["scheme"][0] for s in SETS if 1 == len(s.get("scheme") or [])
               and s["scheme"][0].get("kind") in ("apikey", "bearer", "basic")]
    if not placing:
        pytest.skip("this SDK declares no scheme placing a credential that a set sends alone")
    pair = base64.b64encode(b"ZZKEY01:ZZPASS01").decode()
    for scheme in placing:
        keys = credential("ZZKEY01", "ZZPASS01", scheme)
        assert keys, scheme
        wire = _sent(dict(keys, auth={"scheme": scheme["name"]}) if scheme.get("name") else keys)
        assert (pair if "basic" == scheme["kind"] else "ZZKEY01") in wire, wire
        off = _sent(dict(keys, auth=OFF))
        assert "ZZKEY01" not in off and "ZZPASS01" not in off, off
        print("credential: %s through %s, none with auth off" % (scheme["kind"], ", ".join(slot_ids(scheme))))


def chose(options):
    """The options a client of this SDK's own config makes, where the generator
    sets each. A base of its own leaves the set to the caller and the values."""
    return at_home(made(at_path(dict({"base": KEYLESS_BASE}, **options)), shared_config()))


def chosen(options):
    return (chose(options).get("auth") or {}).get("scheme")


def refused_by(options, code, *words):
    with pytest.raises(Exception) as caught:
        chose(options)
    err = caught.value
    assert code == getattr(err, "code", None), str(err)
    for word in words:
        assert word in str(err), word + ": " + str(err)


def _carries(name):
    return (shared_config().get("feature") or {}).get(name) is not None


def keys_of(found):
    """A value for each option a set's schemes read, and the signer on where the
    set signs and this SDK carries it."""
    keys = holding([id_path(id) for id in set_ids(found)], "v1")
    if any("hmac" == s.get("kind") for s in found["scheme"]) and _carries("hmac"):
        place(keys, path_of("feature.hmac.active"), True)
    return keys


def quietly(options):
    """The options with the secrets and station features off, where this SDK carries
    them: a model that switches one on exempts every client from the refusal."""
    for name in ["secrets", "station"]:
        if _carries(name):
            place(options, path_of("feature." + name + ".active"), False)
    return options


def buildable(found):
    """Whether a client of a set can be built outside test mode."""
    return not any("hmac" == s.get("kind") for s in found["scheme"]) or _carries("hmac") or \
        0 == len(found.get("credential") or [])


def answer401(options, given=None):
    """The message of a request the server refused as unauthorized, for a client of these options."""
    given = [] if given is None else given

    def fetcher(ctx, fullurl, fetchdef):
        given[:] = spelled(fetchdef)
        return {"status": 401, "statusText": "Unauthorized",
                "headers": {"content-type": "application/json"},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path(dict({"base": KEYLESS_BASE, "utility": {"fetcher": fetcher}},
                                         **options)))
    utility = client.get_utility()
    point = {"parts": [], "args": {"params": []}, "params": [], "alias": {}, "transform": {}}
    ctx = utility.make_context({"opname": "list", "point": point}, client.get_root_ctx())
    for step in (utility.make_spec, utility.make_request, utility.make_response):
        _, err = step(ctx)
        if err is not None:
            raise err
    assert 401 == ctx.result.status, str(ctx.result.err)
    return str(ctx.result.err)


# A set is named by its schemes' declared names joined by +, in any order; a
# set of one scheme by that name, or by a kind no other scheme has. A name no
# set sends alone, an unknown name and a shared kind are refused, listing the sets.
def test_construction_auth_scheme_names_a_set():
    named = [s for s in SETS if "" != s.get("name") and buildable(s)]
    if not named:
        pytest.skip("this SDK declares no named set")
    schemes = list({s["name"]: s for found in SETS for s in found["scheme"]}.values())
    kinds = [s.get("kind") for s in schemes]
    bykind = 0
    for found in named:
        names = [s["name"] for s in found["scheme"]]
        for name in (found["name"], "+".join(reversed(names))):
            assert found["name"] == chosen(dict(keys_of(found), auth={"scheme": name})), name
        kind = found["scheme"][0].get("kind")
        if 1 == len(names) and 1 == kinds.count(kind) and \
                not any(kind == s["name"] for s in schemes):
            assert found["name"] == chosen(dict(keys_of(found), auth={"scheme": kind})), kind
            bykind += 1
    refused_by({"auth": {"scheme": "zznoset"}}, "scheme_unknown", "'zznoset'",
               ", ".join(s["name"] for s in SETS))
    alone = {s["scheme"][0]["name"] for s in SETS if 1 == len(s["scheme"])}
    inner = next((s for s in schemes if s["name"] not in alone), None)
    if inner is not None:
        refused_by({"auth": {"scheme": inner["name"]}}, "scheme_unknown", "'" + inner["name"] + "'",
                   next(s for s in SETS
                        if any(inner["name"] == x["name"] for x in s["scheme"]))["name"])
    shared = next((k for k in kinds if 1 < kinds.count(k) and
                   not any(k == s["name"] for s in schemes)), None)
    if shared is not None:
        refused_by({"auth": {"scheme": shared}}, "scheme_ambiguous", "'" + shared + "'")
    print("sets: named %d set(s), %d by kind, refused %d name(s)" %
          (len(named), bykind, 1 + (0 if inner is None else 1) + (0 if shared is None else 1)))


# With none named, the server in use names the set; else the first set whose
# every option has a value; else the first, sent with what it has.
def test_construction_with_no_set_named_the_first_whose_every_option_has_a_value():
    usable = [s for s in SETS if buildable(s)]
    if len(SETS) < 2 or len(usable) < 2:
        pytest.skip("this SDK declares one set")
    met = 0
    for found in usable:
        given = set_ids(found)
        expected = next(s for s in SETS if all(id in given for id in set_ids(s)))
        assert expected["name"] == chosen(keys_of(found)), found["name"]
        if expected is found:
            met += 1
    assert FIRST["name"] == chosen({"test": {"active": True}})
    byserver = 0
    for server in [s for s in shared_config().get("servers") or [] if s.get("set") is not None]:
        found = next((s for s in SETS if server["set"] == s["name"]), None)
        if found is None or not buildable(found):
            continue
        assert found["name"] == chosen(dict(keys_of(found), server={"name": server["name"]}))
        byserver += 1
    print("sets: chose %d of %d set(s) by their values, %d by the server" %
          (met, len(usable), byserver))


# Where the project requires its credential, a client no set of which it can
# send is refused, naming every set that needs one, sets by or and options by
# and; a set the caller names is refused without its own options, by path.
def test_construction_refuses_a_client_that_can_send_no_set_naming_each():
    required = [s for s in SETS if s.get("credential")]
    if not required or not FIRST.get("credential"):
        pytest.skip("this SDK's project requires no credential of its first set")
    words = "set " + ", or ".join(" and ".join("`" + id_path(id) + "`" for id in s["credential"])
                                  for s in required) if 1 < len(required) else \
        "set the " + " and ".join(id_path(id) for id in FIRST["credential"]) + " option"
    refused_by(quietly({}), "auth_required", words, "set " + path_of("auth.active") + " to false")
    named = 0
    for found in [s for s in required if "" != s.get("name") and buildable(s)]:
        refused_by(dict(quietly({}), auth={"scheme": found["name"]}), "auth_required",
                   "set the " + " and ".join(id_path(id) for id in found["credential"]) + " option")
        chose(dict(quietly(keys_of(found)), auth={"scheme": found["name"]}))
        named += 1
    print("sets: refused naming %d set(s), and %d named set(s) without their own options" %
          (len(required), named))


# auth.name and auth.prefix place the credential of a set of one scheme; a
# set of several places each where the API declares it, and refuses either.
def test_construction_a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix():
    several = [s for s in SETS if 1 < len(s["scheme"]) and buildable(s)]
    if not several:
        pytest.skip("every set of this SDK holds one scheme")
    for found in several:
        for key in ("name", "prefix"):
            refused_by(dict(keys_of(found), auth={"scheme": found["name"], key: "zz"}),
                       "set_placement", "'" + found["name"] + "'", path_of("auth." + key))
    print("sets: refused auth.name and auth.prefix for %d set(s) of several schemes" % len(several))


def carried(wire, scheme):
    """What one request carries under a scheme, where that scheme places it."""
    auth = scheme.get("auth") or {}
    where = auth.get("in") or "header"
    name = str(auth.get("name") or "Authorization")
    headers = wire.get("headers") or {}
    found = []
    if "query" == where:
        found = parse_qs(urlparse(str(wire.get("url") or "")).query, keep_blank_values=True).get(name, [])
    elif "cookie" == where:
        for piece in str(headers.get("cookie") or "").split(";"):
            key, _, val = piece.strip().partition("=")
            if name == key:
                found.append(val)
    elif name.lower() in headers:
        found.append(headers[name.lower()])
    return None if not found else ", ".join(found)


def formed(scheme, value):
    auth = scheme.get("auth") or {}
    prefix = auth["prefix"] if "header" == (auth.get("in") or "header") and \
        isinstance(auth.get("prefix"), str) else ""
    return value if "" == prefix else prefix + " " + value


# With no feature placing it, each scheme of a set of several sends its own
# options where the API declares it, whether the set is named or chosen by
# its values.
def test_construction_a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it():
    several = [s for s in SETS if 1 < len(s["scheme"]) and
               all(x.get("kind") in ("apikey", "bearer", "basic") for x in s["scheme"])]
    if not several:
        pytest.skip("this SDK declares no set of several schemes that each place a credential")
    count = 0
    for found in several:
        own = [("ZZSET%dA" % i, "ZZSET%dB" % i) for i in range(len(found["scheme"]))]
        keys = {}
        for i, scheme in enumerate(found["scheme"]):
            keys.update(credential(own[i][0], own[i][1] if "basic" == scheme["kind"] else None, scheme))
        ways = [dict(keys, auth={"scheme": found["name"]})]
        if found["name"] == chosen(keys):
            ways.append(keys)
        for options in ways:
            wire = json.loads(_sent(quietly(options)))
            for i, scheme in enumerate(found["scheme"]):
                value = base64.b64encode((own[i][0] + ":" + own[i][1]).encode()).decode() \
                    if "basic" == scheme["kind"] else own[i][0]
                assert formed(scheme, value) == carried(wire, scheme), \
                    found["name"] + ": " + scheme["name"] + ": " + json.dumps(wire)
                count += 1
    print("sets: placed %d credential(s) of %d set(s) of several schemes, each where its scheme declares it" %
          (count, len(several)))


def headers_of(options, args=None):
    """A client of these options, and the headers of its one request as spelled."""
    seen = []

    def fetcher(ctx, fullurl, fetchdef):
        seen.append(spelled(fetchdef))
        return {"status": 200, "statusText": "OK", "headers": {},
                "json": lambda: {}, "body": "{}"}, None

    client = ProjectNameSDK(at_path(dict(options, base=KEYLESS_BASE, utility={"fetcher": fetcher})))
    res = client.direct(dict({"path": "/probe", "method": "GET"}, **(args or {})))
    assert res.get("ok") is True, "the request failed: %r" % (res.get("err"),)
    assert 1 == len(seen), "one request"
    return client, seen[0]


def declared_header(scheme):
    auth = scheme.get("auth") or {}
    return str(auth.get("name") or "Authorization") \
        if "hmac" != scheme.get("kind") and "header" == (auth.get("in") or "header") else ""


# auth.name moves the credential of a set of one scheme. The caller's header
# under either name goes out where the client places none, and is a value to
# clean; both names give way to a credential the client places.
def test_construction_a_callers_header_under_a_renamed_credential():
    declared = declared_header(FIRST["scheme"][0]) \
        if FIRST is not None and 1 == len(FIRST["scheme"]) else ""
    if "" == declared or KEYED:
        pytest.skip("the first set of this SDK places no one header a client could rename")
    if resolved() is not None:
        pytest.skip(resolved())
    renamed = "X-App-Id"
    without = [{"auth": {"name": renamed, "active": False}}]
    if not FIRST_REQUIRED:
        without.append({"auth": {"name": renamed}})
    sent = replaced = 0
    for own in spellings(declared) + spellings(renamed):
        headers = {own: "RENAMED01"}
        for options in without:
            client, given = headers_of(dict(options, headers=headers))
            assert [(own, "RENAMED01")] == [each for each in given if "RENAMED01" == each[1]], given
            cleaned = json.dumps(client.get_utility().clean(client.get_root_ctx(), {"probe": "RENAMED01"}))
            assert "RENAMED01" not in cleaned, own + " went out unregistered: " + cleaned
            sent += 1
        _, given = headers_of(dict(holding(FIRST_NEEDS, "KEYED01"), headers=headers, auth={"name": renamed}))
        assert "RENAMED01" not in repr(given), own + " went out beside the credential: " + repr(given)
        assert 1 == len(values_of(given, renamed)), given
        replaced += 1
    print("renamed: the caller's header went out %d time(s) and gave way %d time(s)" % (sent, replaced))


# A client's header replaces the default of the same name, so one goes out.
def test_construction_a_clients_header_replaces_a_default_whatever_its_case():
    names = list(walk(CONFIGURED, "headers") or {})
    if not names:
        pytest.skip("this SDK sends no header by default")
    for own in [each for name in names for each in spellings(name)]:
        _, given = headers_of({"auth": OFF, "headers": {own: "CLIENT01"}})
        assert ["CLIENT01"] == values_of(given, own), given


# A direct call's headers replace the client's of the same name, and the credential
# it would send there, so one goes out.
def test_construction_a_direct_calls_header_replaces_the_clients_whatever_its_case():
    declared = declared_header(FIRST["scheme"][0]) if FIRST is not None else ""
    cases = [("x-probe-a", {"auth": OFF})]
    if "" != declared:
        cases.append((declared, {"auth": OFF}))
    if "" != declared and 1 == len(FIRST["scheme"]):
        cases.append((declared, holding(FIRST_NEEDS, "KEYED01")))
    for name, options in cases:
        lower, upper = spellings(name)
        for own, call in ((lower, upper), (upper, lower)):
            _, given = headers_of(dict(options, headers={own: "CLIENT01"}), {"headers": {call: "CALL01"}})
            assert ["CALL01"] == values_of(given, lower), given


# In a set of several, the caller's header stands in for the scheme it names
# and goes out beside the credentials of the others. Under the first set's
# name it gives way to another set, and goes out where that one sends nothing.
def test_construction_a_callers_header_beside_a_set():
    def raw(found):
        return not found.get("credential") and \
            all(x.get("kind") in ("apikey", "bearer", "basic") for x in found["scheme"])

    several = [s for s in SETS if 1 < len(s["scheme"]) and raw(s)]
    first = [name for name in map(declared_header, FIRST["scheme"] if FIRST is not None else []) if "" != name]
    lowered = [name.lower() for name in first]
    others = [s for s in SETS[1:] if raw(s) and first and
              not any(declared_header(x).lower() in lowered for x in s["scheme"])]
    if not several and not others:
        pytest.skip("no set of this SDK leaves a header for the caller to set")
    if resolved() is not None:
        pytest.skip(resolved())
    given = []

    def send(found, own, keys):
        return answer401(dict(keys, auth={"scheme": found["name"]}, headers={own: "CALLER01"}), given)

    beside = dropped = kept = 0
    for found in several:
        for scheme in [x for x in found["scheme"] if "" != declared_header(x)]:
            rest = [x for x in found["scheme"] if x is not scheme]
            keys = {}
            for other in rest:
                keys.update(credential("SETKEY01", None, other))
            for own in spellings(declared_header(scheme)):
                said = send(found, own, keys)
                assert ["CALLER01"] == values_of(given, own), found["name"] + ": " + repr(given)
                for other in [x for x in rest if "" != declared_header(x)]:
                    assert 1 == len(values_of(given, declared_header(other))), given
                assert "request: 401: Unauthorized" == said, found["name"] + ": " + own
                beside += 1
    for found in others:
        for own in [each for name in first for each in spellings(name)]:
            send(found, own, keys_of(found))
            assert [] == values_of(given, own), found["name"] + ": " + repr(given)
            dropped += 1
            send(found, own, {})
            assert ["CALLER01"] == values_of(given, own), found["name"] + ": " + repr(given)
            kept += 1
    print("sets: the caller's header went out beside %d credential(s), gave way to %d other set(s), "
          "and went out for %d that sent none" % (beside, dropped, kept))


# A set whose scheme needs a feature that is off, the signer or the secrets
# feature that buys a token the caller does not hold, constructs where the
# project does not require its credential, and an unauthorized answer names it.
# The caller's own header under the scheme's name goes out in its place.
def test_construction_a_401_names_the_feature_a_set_needs_that_is_off():
    needing = [s for s in SETS if any(x.get("feature") is not None for x in s["scheme"])
               and "" != s.get("name")]
    if not needing:
        pytest.skip("no set of this SDK needs a feature")
    named = refused = stood = 0
    for found in needing:
        signs = any("hmac" == x.get("kind") for x in found["scheme"])
        options = holding([id_path(id) for id in set_ids(found)], "v1") if signs else {}
        for scheme in [x for x in found["scheme"] if _carries(x.get("feature"))]:
            place(options, path_of("feature." + scheme["feature"] + ".active"), False)
        options["auth"] = {"scheme": found["name"]}
        if found.get("credential"):
            refused_by(options, "hmac_inactive" if signs else "auth_required")
            refused += 1
            continue
        said = answer401(options)
        for scheme in [x for x in found["scheme"] if x.get("feature") is not None]:
            assert "the " + scheme["feature"] + " feature is not active" in said, said
        named += 1
        one = found["scheme"][0]
        header = str((one.get("hmac") or {}).get("header") or "") if signs else declared_header(one)
        for own in spellings(header) if 1 == len(found["scheme"]) and "" != header else []:
            given = []
            assert "request: 401: Unauthorized" == \
                answer401(dict(options, headers={own: "CALLER01"}), given), own
            assert ["CALLER01"] == values_of(given, own), given
            stood += 1
    print("features: %d set(s) constructed with a feature off and a 401 named it, %d refused, "
          "the caller's header sent for one on %d request(s)" % (named, refused, stood))
