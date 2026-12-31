# ProjectName SDK feature corpus test
#
# Feature behaviour, driven by the SHARED corpus.
#
# The same route test_primary_utility.py takes for the utilities:
# language-neutral cases in .sdk/test/test.json, executed against THIS
# generated SDK. The feature is the ordinary class, built by the generated
# config, installed by the generated constructor, and driven by a real entity
# operation. Not a miniature of the pipeline - that is what feature_harness.py
# does, and a miniature can only be as right as the miniature.
#
# Everything in a case is data. The one piece python writes for itself is
# turning scripted responses into a fetcher, through the documented
# `utility.fetcher` override.

import inspect
import io
import json
import os
import re
import threading
import time
from urllib.parse import parse_qsl, urlsplit

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.config import shared_config
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.schema import OPTION
from test.runner import filled, path_of, place, translated as translate_options, turned_on, walk

_TEST_DIR = os.path.dirname(os.path.abspath(__file__))

# Features with a corpus section — read from the corpus itself, so a
# project-authored section (a custom feature added under
# .sdk/test/feature/) runs without editing this file. Read eagerly:
# parametrize needs the names at collection time. An SDK generated
# without a listed feature still skips, not fails.
def _corpus_section_names(family):
    try:
        with open(os.path.join(_TEST_DIR, "../SDKREL/.sdk/test/test.json"), "r", encoding="utf-8") as f:
            return sorted((json.loads(f.read()).get(family) or {}).keys())
    except OSError:
        return []


FEATURE_CORPUS_NAMES = _corpus_section_names("feature")
OPTION_CORPUS_NAMES = _corpus_section_names("option")

# The standard operation names, in the order the runner prefers them.
FEATURE_CORPUS_OPS = ["load", "list", "create", "update", "patch", "remove"]

DIRECT = {"key": "direct", "accessor": "", "entity": "", "op": "direct"}


def _load_corpus():
    with open(os.path.join(_TEST_DIR, "../SDKREL/.sdk/test/test.json"), "r", encoding="utf-8") as f:
        return json.loads(f.read())


def _scripted_fetcher(res, sent=None, at=None, got=None):
    """A scripted transport built from a case's `res` list.

    Responses are consumed in order and the last one repeats, so a case that
    does not care how many attempts happen need only declare one. Each URL it
    is sent is kept in `sent`, when it arrived in `at`, and its method, headers
    and body in `got`; a `cut` response is one whose body stops before its end.
    """
    state = {"n": -1}
    lock = threading.Lock()
    sent = [] if sent is None else sent
    at = [] if at is None else at
    got = [] if got is None else got

    def fetcher(ctx, fullurl, fetchdef):
        with lock:
            state["n"] += 1
            n = state["n"]
            sent.append(fullurl)
            at.append(time.monotonic() * 1000)
            got.append({"method": (fetchdef or {}).get("method"),
                        "headers": dict((fetchdef or {}).get("headers") or {}),
                        "body": (fetchdef or {}).get("body")})
        spec = {}
        if res:
            i = n
            if i >= len(res):
                i = len(res) - 1
            spec = res[i] or {}

        status = spec.get("status")
        status = 200 if status is None else int(status)
        body = spec.get("body")
        body = {} if body is None else body

        # The shape the real fetcher returns: a (response, err) PAIR, with the
        # parsed body behind a `json` thunk and `body` as the raw string. A
        # bare dict here unpacks as "too many values", and a script that only
        # set `body` would look like an empty result - either reads as a
        # feature defect rather than a mis-shaped script.
        # A delay answers that many ms later: this transport cannot be stopped.
        if spec.get("delay") is not None:
            time.sleep(spec["delay"] / 1000.0)

        if spec.get("throw") is True:
            return None, RuntimeError("scripted transport failure")

        if spec.get("cut") is True:
            raw = json.dumps(body)
            return {
                "status": status,
                "statusText": "OK" if status < 400 else "ERR",
                "headers": dict(spec.get("headers") or {}),
                "json": (lambda: None),
                "body": raw[:len(raw) // 2],
                "unreadable": True,
            }, None

        return {
            "status": status,
            "statusText": "OK" if status < 400 else "ERR",
            "headers": dict(spec.get("headers") or {}),
            "json": (lambda: body),
            "body": json.dumps(body),
        }, None

    return fetcher


def _translated(kase):
    """A case names an option by its id, or a path it was set at, and may give
    it in a former form: each is placed where this SDK sets it, before tokens
    are read, so a token stays as the case wrote it."""
    options = translate_options(dict(kase.get("options") or {}, feature=kase.get("feature")))
    keys = path_of("feature").split(".")
    holder = options
    for key in keys[:-1]:
        holder = holder.get(key) if isinstance(holder, dict) else None
    feature = holder.pop(keys[-1], None) if isinstance(holder, dict) else None
    return dict(kase, options=options, feature=feature)


def _scripted(opts, feature):
    """A case's features, and off where the case does not name it: the mock
    transport, so test mode answers from the case's script, and each feature the
    project starts for every client."""
    listed = feature is None or isinstance(feature, list)
    named = [item.get("name") for item in feature or [] if isinstance(item, dict)] if listed \
        else list(feature)
    off = {}
    for name in shared_config().get("feature") or {}:
        if name in named or not (listed if "test" == name else turned_on({}, name)):
            continue
        path = path_of("feature." + name + ".active")
        own = path_of("feature") + "." + name + "."
        if path.startswith(own):
            place(off, name + "." + path[len(own):], False)
        else:
            place(opts, path, False)
    if off:
        feature = {**feature, **off} if not listed else \
            list(feature or []) + [{"name": name, **own} for name, own in off.items()]
    place(opts, path_of("feature"), feature, True)


def _client(kase, sent=None, at=None, got=None):
    """Build a client the way a caller would.

    A case's `options` are client options beside its features: a credential,
    a seam, even `test` itself. A key a token became is a dotted path.
    """
    opts = {}
    place(opts, path_of("test.active"), True)
    given = {}
    for key, val in (kase.get("options") or {}).items():
        place(given, key, val)
    _extended(given)
    opts.update(given)
    _server_variables(opts)
    _scripted(opts, kase.get("feature"))
    place(opts, path_of("utility"),
          {"fetcher": _scripted_fetcher(kase.get("res"), sent, at, got)}, True)
    # Outside test mode each required option is set, but the one a refusal names.
    left = re.search(r"the (\S+) option is required", kase.get("refused") or "")
    return ProjectNameSDK(filled(opts, left and left.group(1)))


def _server_variables(opts):
    """A live client is refused without a server variable its base URL names
    and the API leaves empty, so each one a case leaves out takes test mode's
    value."""
    def at(node, path):
        for key in path.split("."):
            node = node.get(key) if isinstance(node, dict) else None
        return node
    if at(opts, path_of("test.active")) is not False:
        return
    own = shared_config().get("options") or {}
    base = at(opts, path_of("base"))
    if base is None:
        base = at(own, path_of("base"))
    for name in re.findall(r"\{([A-Za-z0-9_]+)\}", base if isinstance(base, str) else ""):
        path = path_of("server.variable") + "." + name
        if at(opts, path) in (None, "") and at(own, path) in (None, ""):
            place(opts, path, "test-" + name)


def _candidates(client):
    """Every operation this SDK declares, in a stable order.

    The corpus cannot name an entity - it is shared by SDKs with none in
    common - so the runner finds them here. An entity accessor is a
    capitalised, single-optional-argument client method whose result answers
    get_name().
    """
    found = {}
    for attr in dir(client):
        if not attr[:1].isupper():
            continue
        acc = getattr(client, attr, None)
        if not callable(acc):
            continue
        try:
            ent = acc()
        except Exception:
            continue
        getname = getattr(ent, "get_name", None)
        if not callable(getname):
            continue
        try:
            name = getname()
        except Exception:
            continue
        if isinstance(name, str) and name != "":
            found[name] = (attr, ent)

    out = []
    for name in sorted(found):
        accessor, ent = found[name]
        for opname in FEATURE_CORPUS_OPS:
            if callable(getattr(ent, opname, None)):
                out.append({
                    "key": name + "." + opname,
                    "accessor": accessor,
                    "op": opname,
                })

    safe = {"list": 0, "load": 1}
    out.sort(key=lambda o: (safe.get(o["op"], 2), o["key"]))
    return out


def _invoke(client, op, ctrl, args=None):
    ent = getattr(client, op["accessor"])()
    return getattr(ent, op["op"])(dict(args or {}), ctrl)


def _request_sent(cand, args=None):
    """The method and the path of the request an operation sends against a
    plain 200 with no feature active; None for both where the call does not
    complete."""
    sent, got = [], []
    try:
        _invoke(_client({}, sent, None, got), cand, {}, args)
    except Exception:
        return None, None
    return (got[0]["method"], re.split(r"[?#]", sent[0])[0].rstrip("/")) if got else (None, None)


def _drops(write, path):
    """Whether a write to one path drops what a cache holds of another: the
    same path, one below it, or its parent."""
    return path == write or path.startswith(write + "/") or path == write.rpartition("/")[0]


ITEM_ARGS = {"id": "corpus-item"}


def _usable_item(read, cached):
    """A write of the read's entity (#ITEM) that completes when driven with
    ITEM_ARGS. In a case with a cache, it drops the read."""
    for cand in _candidates(_client({})):
        if cand["accessor"] != read["accessor"] or cand["op"] not in ("update", "patch", "remove"):
            continue
        method, path = _request_sent(cand, ITEM_ARGS)
        if method not in (None, "GET") and (not cached or _drops(path, read["path"])):
            return cand
    return None


def _usable_ops(want, acts, fits=None):
    """Pick operations by DRIVING them.

    Declared operations are not all callable with no arguments (a required
    path parameter, a body), and a case failing for that reason would read as
    a feature defect. So would one driving an op that a feature of the case
    does not act on.
    """
    ops, methods, numbered, whole = acts
    picked = []
    probe = _client({})
    for cand in _candidates(probe):
        if not all(cand["op"] in named for named in ops):
            continue
        if numbered and not _pages_by_number(probe, cand):
            continue
        if whole and not _answers_whole(probe, cand):
            continue
        method, path = _request_sent(cand)
        if method is None or not all(method in named for named in methods):
            continue
        if fits is not None and not fits(cand, path):
            continue
        picked.append(cand)
        if len(picked) >= want:
            break
    return picked


READ_OPS = ("list", "load")
WRITE_OPS = ("create", "update", "patch", "remove")


def _usable_pair(cached):
    """A read and a write of one entity (#READ, #WRITE), a read being sent as
    a GET and a write as anything else. In a case with a cache, the write
    drops the read."""
    reads = []
    for cand in _candidates(_client({})):
        reading = cand["op"] in READ_OPS
        own = [r for r in reads if r["accessor"] == cand["accessor"]]
        if not reading and (not own or cand["op"] not in WRITE_OPS):
            continue
        method, path = _request_sent(cand)
        if method is None or reading != (method == "GET"):
            continue
        op = dict(cand, path=path)
        if reading:
            reads.append(op)
            continue
        read = next((r for r in own if not cached or _drops(path, r["path"])), None)
        if read is not None:
            return {"read": read, "write": op, "item": _usable_item(read, cached)}
    return None


def _usable_other(pair, acts, cached):
    """#OTHER: an operation of another entity, one that every feature of the
    case acts on. In a case with a cache, the write of the pair drops nothing
    of it."""
    found = _usable_ops(1, acts, lambda cand, path: cand["accessor"] != pair["read"]["accessor"]
                        and not (cached and _drops(pair["write"]["path"], path)))
    return found[0] if found else None


def _points(client, op):
    """An operation's endpoints, read from the client's config."""
    entity, opname = op["key"].split(".", 1)
    node = client._rootctx.config
    for key in ("entity", entity, "op", opname, "points"):
        node = node.get(key) if isinstance(node, dict) else None
    return node if isinstance(node, list) else []


def _action(point):
    select = (point or {}).get("select") or {}
    return select.get("$action"), select.get("exist") or []


def _usable_action():
    """#ACTION and #ACTNAME: an operation with an action every endpoint
    carrying it needs a field for. An operation's only endpoint is taken
    without that check."""
    probe = _client({})
    for cand in _candidates(probe):
        points = _points(probe, cand)
        if len(points) < 2:
            continue
        for point in points:
            name = _action(point)[0]
            if isinstance(name, str) and name != "" and all(
                    _action(other)[0] != name or len(_action(other)[1]) > 0 for other in points):
                return cand, name
    return None


def _usable_alt():
    """#ALT and #ACCEPT: an operation whose one endpoint declares a response
    type beside its first, driven as _usable_ops drives an op."""
    probe = _client({})
    for cand in _candidates(probe):
        points = _points(probe, cand)
        alts = ((points[0].get("response") or {}).get("alternatives") or []) if len(points) == 1 else []
        accept = (alts[0] or {}).get("media") if alts else None
        if not isinstance(accept, str) or accept == "":
            continue
        try:
            _invoke(_client({}), cand, {})
        except Exception:
            continue
        return cand, accept
    return None


def _sinks(node, sunk):
    """Each option written #SINK or #FAILSINK becomes a function keeping what
    it is called with in `sunk`; #FAILSINK then raises."""
    if node in ("#SINK", "#FAILSINK"):
        def sink(value):
            sunk.append(value)
            if node == "#FAILSINK":
                raise RuntimeError("corpus sink failure")
        return sink
    if isinstance(node, list):
        return [_sinks(n, sunk) for n in node]
    if isinstance(node, dict):
        return {k: _sinks(v, sunk) for k, v in node.items()}
    return node


def _from_page_one(features):
    """The cases of `paging` name the page and the cursor in their usual way and
    start at page 1. A model or a project can name them otherwise."""
    if not isinstance(features, list):
        return features
    usual = {"start": 1, "param": {"page": "page", "cursor": "cursor"}}
    return [{**usual, **item} if isinstance(item, dict) and "paging" == item.get("name") else item
            for item in features]


def _refusal(kase, label):
    """A `refused` case builds no client: construction fails, naming the text."""
    try:
        _client({"feature": _sinks(kase.get("feature"), []), "options": kase.get("options"),
                 "refused": kase["refused"]})
    except Exception as err:
        assert kase["refused"] in str(err), \
            "{}: refused with {!r}, which does not name {}".format(label, str(err), kase["refused"])
        return
    raise AssertionError("{}: the client was built, want it refused naming {}".format(
        label, kase["refused"]))


def _stream(client, op, ctrl, args=None):
    """Read one operation through the entity's stream(); how many it yields."""
    ent = getattr(client, op["accessor"])()
    return sum(1 for _ in ent.stream(op["op"], dict(args or {}), {"ctrl": ctrl}))


def _signing_scheme(client, fmt):
    """#HMAC: the name of a declared scheme that signs, sent alone; where the
    case carries `format`, one that signs with exactly that compiled format."""
    config = client._rootctx.config
    sets = config.get("sets")
    alone = [s["scheme"][0].get("name") for s in sets if 1 == len(s.get("scheme") or [])] \
        if isinstance(sets, list) else None
    return next((s for s in (config.get("schemes") or [])
                 if "hmac" == s.get("kind") and (alone is None or s.get("name") in alone)
                 and (fmt is None or s.get("hmac") == fmt)), None)


# The other scheme tokens: the first declared scheme of the kind that a set
# sends alone, read from the sets, where a scheme that refreshes its token has its
# own kind.
_KIND_TOKENS = {"#APIKEY": "apikey", "#BEARER": "bearer", "#BASIC": "basic",
                "#CLIENT": "client", "#REFRESH": "refresh"}

_SCHEME_TOKENS = list(_KIND_TOKENS) + ["#HMAC"]


def _sets(client):
    sets = client._rootctx.config.get("sets")
    return sets if isinstance(sets, list) else []


def _scheme_tokens(client, fmt):
    alone = [s["scheme"][0] for s in _sets(client) if 1 == len(s.get("scheme") or [])]
    tokens = {}
    for tok, kind in _KIND_TOKENS.items():
        scheme = next((s for s in alone if kind == s.get("kind")), None)
        if scheme is not None:
            tokens[tok] = scheme["name"]
    signing = _signing_scheme(client, fmt)
    if signing is not None:
        tokens["#HMAC"] = signing["name"]
    return tokens


def _declared_schemes(client):
    """Every scheme a set sends, once."""
    out = []
    for s in _sets(client):
        for scheme in s.get("scheme") or []:
            if all(scheme.get("name") != o.get("name") for o in out):
                out.append(scheme)
    return out


def _credential_options(client, credential, tokens):
    """A case's `credential` gives values by scheme token and slot, each set by
    the id of the option the slot binds; or names the first token whose scheme
    binds no option for a slot the case gives."""
    options = {}
    for tok, slots in (credential or {}).items():
        scheme = next((s for s in _declared_schemes(client) if tokens.get(tok) == s.get("name")), None)
        for slot, value in (slots or {}).items():
            id = ((scheme or {}).get("slot") or {}).get(slot)
            if not isinstance(id, str):
                return options, tok
            options[id] = value
    return options, None


def _required_lacking(client, kase):
    """A case with `required: true` runs only where a client made without its
    credential is refused: a set lists one, and no feature the model switches
    on supplies it later. With `required: false`, only where the sets list
    none."""
    if not isinstance(kase.get("required"), bool):
        return None
    sets = _sets(client)
    listed = any(0 < len(s.get("credential") or []) for s in sets)
    supplied = any(turned_on({}, name) for name in ("secrets", "station"))
    if kase["required"]:
        return None if listed and not supplied else "a credential the project requires"
    return None if 0 < len(sets) and not listed else "a credential the project does not require"


def _header_of(headers, name):
    key = next((k for k in (headers or {}) if k.lower() == name.lower()), None)
    return None if key is None else headers[key]


def _carried(url, headers, scheme):
    """What a request carries where a scheme places its credential: a header,
    query parameter or cookie by name, or the header a signature goes in."""
    signs = "hmac" == scheme.get("kind")
    auth = scheme.get("auth") if isinstance(scheme.get("auth"), dict) else {}
    where = "header" if signs else ("header" if auth.get("in") is None else auth["in"])
    name = str((scheme.get("hmac") or {}).get("header") if signs else
               ("Authorization" if auth.get("name") is None else auth["name"]))
    if "query" == where:
        found = [v for k, v in parse_qsl(url.query, keep_blank_values=True) if k == name]
    elif "cookie" == where:
        found = [piece.strip()[len(name) + 1:] for piece in str(_header_of(headers, "cookie") or "").split(";")
                 if piece.strip().startswith(name + "=")]
    else:
        have = _header_of(headers, name)
        found = [] if have is None else [str(have)]
    held = [value for value in found if "" != value]
    return ", ".join(held) if held else None


def _formed(scheme, value):
    auth = scheme.get("auth") if isinstance(scheme.get("auth"), dict) else {}
    where = "header" if auth.get("in") is None else auth["in"]
    prefix = auth["prefix"] if "header" == where and isinstance(auth.get("prefix"), str) else ""
    return value if "" == prefix else prefix + " " + value


def _decoded(headers, body):
    """A body stated as a map is compared as the map the request's body
    encodes, by the content type it names."""
    text = body if isinstance(body, str) else ""
    if re.match(r"application/x-www-form-urlencoded\b", str(_header_of(headers, "content-type") or ""), re.I):
        return dict(parse_qsl(text, keep_blank_values=True))
    try:
        return json.loads(text)
    except ValueError:
        return body


def _exchange_fetch(res, sent, got):
    """A token endpoint scripted as the case's own `res` scripts the API. A
    feature asks it through system.fetch, beneath the transport."""
    answer = _scripted_fetcher(res or [{"status": 200, "body": {}}], sent, None, got)
    return lambda url, fetchdef: answer(None, url, fetchdef)


def _extended(given):
    """An `extend` entry a case names becomes a feature of that name whose
    stages do nothing, as an instance a caller extends the client with."""
    keys = path_of("extend").split(".")
    holder = given
    for key in keys[:-1]:
        holder = holder.get(key) if isinstance(holder, dict) else None
    entries = holder.get(keys[-1]) if isinstance(holder, dict) else None
    if not isinstance(entries, list):
        return

    def carrier(entry):
        if not isinstance(entry, dict) or not isinstance(entry.get("name"), str):
            return entry
        feature = ProjectNameBaseFeature()
        feature.version = "0.0.0"
        for key, value in entry.items():
            setattr(feature, key, value)
        return feature

    holder[keys[-1]] = [carrier(entry) for entry in entries]


def _check_sent(sent, got, expect, label, schemes=()):
    """Each request a case expects, in order: its path, its whole query, the
    headers it names, matched in any case and None where one must be absent,
    its body, and the credential each scheme it names places. A path is
    compared without its leading slash, which an SDK with no base omits."""
    assert len(sent) == len(expect), \
        "{}: {} request(s) sent, want {}: {}".format(label, len(sent), len(expect), " | ".join(sent))
    for i, want in enumerate(expect):
        url = urlsplit(sent[i])
        if want.get("path") is not None:
            assert url.path.lstrip("/") == want["path"].lstrip("/"), \
                "{}: request {} path: got {!r}, want {!r}".format(label, i, url.path, want["path"])
        if want.get("query") is not None:
            query = dict(parse_qsl(url.query, keep_blank_values=True))
            assert query == want["query"], \
                "{}: request {} query: got {!r}, want {!r}".format(label, i, query, want["query"])
        for hname, hwant in (want.get("headers") or {}).items():
            have = got[i]["headers"]
            key = next((k for k in have if k.lower() == hname.lower()), None)
            assert (None if key is None else have[key]) == hwant, \
                "{}: request {} header {}: got {!r}, want {!r}".format(
                    label, i, hname, None if key is None else have[key], hwant)
        if want.get("body") is not None:
            body = got[i]["body"] if isinstance(want["body"], str) else \
                _decoded(got[i]["headers"], got[i]["body"])
            assert body == want["body"], \
                "{}: request {} body: got {!r}, want {!r}".format(label, i, body, want["body"])
        if "credential" in want:
            # None: no declared scheme's place carries anything.
            each = [(s.get("name"), None) for s in schemes] if want["credential"] is None \
                else list(want["credential"].items())
            for sname, value in each:
                scheme = next((s for s in schemes if sname == s.get("name")), None)
                assert scheme is not None, "{}: request {}: no declared scheme {}".format(label, i, sname)
                has = _carried(url, got[i]["headers"], scheme)
                if value is True:
                    assert has is not None, \
                        "{}: request {} carries no credential for {}".format(label, i, sname)
                else:
                    wanted = None if value is None else _formed(scheme, str(value))
                    assert has == wanted, "{}: request {} credential for {}: got {!r}, want {!r}".format(
                        label, i, sname, has, wanted)


def _step(client, op, step, ctrl):
    """One step: it may wait before its call, may add request headers for
    its call, may cancel its call `cancel` ms after it starts, and may pass
    `args` as the operation's first argument. A `stream` step reads the
    operation through stream(), and `items` is how many it yields. The call
    must settle `within` ms of its start."""
    if step.get("wait") is not None:
        time.sleep(step["wait"] / 1000.0)
    started = time.monotonic()
    timer = None
    if step.get("cancel") is not None:
        signal = threading.Event()
        ctrl = dict(ctrl, signal=signal)
        timer = threading.Timer(step["cancel"] / 1000.0, signal.set)
        timer.start()
    try:
        return _step_call(client, op, step, ctrl)
    finally:
        if timer is not None:
            timer.cancel()
        took = (time.monotonic() - started) * 1000
        assert step.get("within") is None or took <= step["within"], \
            "{}: settled after {:.0f} ms, want within {} ms".format(op["key"], took, step["within"])


def _step_call(client, op, step, ctrl):
    # A step's headers are its call's own, passed through the control.
    if step.get("headers") is not None:
        ctrl = dict(ctrl, headers={**(ctrl.get("headers") or {}), **step["headers"]})
    # A `direct` step is a raw request, which fails unless it answers 2xx.
    if step.get("direct") is not None:
        res = client.direct(dict(step["direct"], ctrl=ctrl))
        if res.get("ok") is not True:
            raise res.get("err") or RuntimeError("direct: {}".format(res.get("status")))
        return res
    if step.get("stream") is True:
        items = _stream(client, op, ctrl, step.get("args"))
        if step.get("items") is not None:
            assert items == step["items"], \
                "{}: streamed {} item(s), want {}".format(op["key"], items, step["items"])
        return items
    return _invoke(client, op, ctrl, step.get("args"))


def _calls(client, op, step, ctrl):
    """Run a step once, or with `together: N` as N overlapping calls, and
    return each call's exception or None."""
    errs = [None] * int(step.get("together") or 1)

    def call(i):
        try:
            _step(client, op, step, ctrl)
        except Exception as err:
            errs[i] = err

    threads = [threading.Thread(target=call, args=(i,)) for i in range(len(errs))]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return errs


def _busiest(sent, ms):
    """The most requests seen in any window of `ms`."""
    return max([len([t for t in sent if start <= t < start + ms]) for start in sent], default=0)


def _resolve(node, tokens):
    """Replace #OPn throughout a case, keys included."""
    if isinstance(node, str):
        out = node
        for tok, val in tokens.items():
            out = out.replace(tok, val)
        return out
    if isinstance(node, list):
        return [_resolve(n, tokens) for n in node]
    if isinstance(node, dict):
        return {_resolve(k, tokens): _resolve(v, tokens) for k, v in node.items()}
    return node


def _tokens_used(kase):
    """The highest #OPn a case mentions."""
    found = re.findall(r"#OP(\d+)", json.dumps(kase))
    return max([int(n) for n in found], default=0)


def _member(actual, key):
    if actual is None:
        return (None, False)
    if isinstance(actual, dict):
        if key in actual:
            return (actual[key], True)
        return (None, False)
    if hasattr(actual, key):
        return (getattr(actual, key), True)
    return (None, False)


def _subset(actual, expect, path):
    """Assert that `actual` contains `expect`, recursively.

    Cases assert only the fields they are about, so a full equality check
    would force every case to restate the whole record.
    """
    if isinstance(expect, dict):
        for k, want in expect.items():
            got, found = _member(actual, k)
            assert found, "{}.{}: no such member".format(path, k)
            _subset(got, want, "{}.{}".format(path, k))
        return

    if isinstance(expect, list):
        assert isinstance(actual, list) and len(actual) == len(expect), \
            "{}: want {} item(s), got {!r}".format(path, len(expect), actual)
        for i, want in enumerate(expect):
            _subset(actual[i], want, "{}[{}]".format(path, i))
        return

    if isinstance(expect, bool) or not isinstance(expect, (int, float)):
        assert actual == expect, "{}: got {!r}, want {!r}".format(path, actual, expect)
        return

    # Money is float arithmetic; compare with a tolerance far below any
    # amount a case states.
    assert isinstance(actual, (int, float)) and not isinstance(actual, bool), \
        "{}: expected a number, got {!r}".format(path, actual)
    assert abs(float(actual) - float(expect)) < 1e-9, \
        "{}: got {!r}, want {!r}".format(path, actual, expect)


# Whether this SDK was generated with the feature: a client switching on one
# it was not is refused at construction.
def _generated(name):
    feature = shared_config().get("feature")
    return isinstance(feature, dict) and feature.get(name) is not None


def _acts_on(features):
    """What some features act on: a list for each `ops` option, which names
    operations, and for each `methods` option, which names request methods. The
    cases of `paging` script a list that is asked for by page number, and those
    of `streaming` an answer that is the list alone."""
    config = shared_config().get("feature") or {}
    options = [(config.get(name) or {}).get("options") or {} for name in features]
    ops, methods = ([opts[key] for opts in options if isinstance(opts.get(key), list)]
                    for key in ("ops", "methods"))
    return (ops, methods, "paging" in features and _generated("paging"),
            "streaming" in features and _generated("streaming"))


def _pages_by_number(client, op):
    """Whether every endpoint of an operation is asked for by page number and
    keeps the parts of a page where the cases of `paging` script them."""
    def numbered(point):
        form = (point.get("transform") or {}).get("page") or {}
        at = {part: str(form.get(part) or "").replace("`", "") for part in ("cursor", "next", "more")}
        query = [name for arg in (point.get("args") or {}).get("query") or []
                 for name in (arg.get("name"), arg.get("orig"))]
        body = point.get("fields") or []
        return (point.get("kind") != "graphql" and at["cursor"] == ""
                and at["next"] in ("", "body.next") and at["more"] in ("", "body.has_more")
                and "page" not in body and "cursor" not in body
                and ("page" in query or "cursor" not in query))

    return all(numbered(point) for point in _points(client, op))


def _answers_whole(client, op):
    """Whether every endpoint of an operation answers with its records alone, and
    not under a field of the body, as many APIs and all of GraphQL do."""
    return all((point.get("transform") or {}).get("res") in (None, "", "`body`")
               for point in _points(client, op))


_FOUND = {}


def _acting_ops(*features):
    """What a case may drive as `#OP1` and `#OP2`: each of its features acts on them."""
    acts = _acts_on(features)
    key = json.dumps(acts)
    if key not in _FOUND:
        _FOUND[key] = _usable_ops(2, acts)
    return _FOUND[key]


def _record(client, name):
    return getattr(client, "_" + name, None)


def _features_of(kase):
    spec = kase.get("feature")
    if isinstance(spec, list):
        return [f.get("name") for f in spec if isinstance(f, dict)]
    return sorted(spec.keys()) if isinstance(spec, dict) else []


# The first feature a case composes that this SDK neither generates nor is
# extended with by the case. Such a case is skipped rather than failed.
def _missing_feature(kase, have):
    extend = (kase.get("options") or {}).get("extend")
    carried = [f.get("name") for f in extend if isinstance(f, dict)] if isinstance(extend, list) else []
    for name in _features_of(kase):
        if not isinstance(name, str) or name in carried:
            continue
        if name not in have:
            have[name] = _generated(name)
        if not have[name]:
            return name
    return None


# The first option a case sets that the model switched off: one retired, or a
# feature's own, which validation refuses. The case is skipped too. It may name
# the option by the key the feature's source reads.
def _missing_option(kase):
    given = set()

    def visit(node, prefix):
        for key, value in node.items() if isinstance(node, dict) else []:
            given.add(prefix + key)
            visit(value, prefix + key + ".")

    feature = kase.get("feature")
    visit(kase.get("options"), "")
    visit(feature, "feature.")
    for item in feature if isinstance(feature, list) else []:
        visit(item, "feature.{}.".format(item.get("name")))

    def off(entry):
        return entry.get("retired") is not None or (
            entry.get("feature") is not None and not entry.get("active"))

    def names(id, entry):
        return {id, entry["path"], "feature.{}.{}".format(entry.get("feature"), entry.get("key"))}

    return next((id for id in sorted(OPTION)
                 if off(OPTION[id]) and given & names(id, OPTION[id])), None)


# Every case of a section was skipped, each for the reason printed: this SDK
# lacks what they need, which is no failure of it.
def _inert(section):
    print("{}: inert (this SDK can drive none of its cases)".format(section))
    pytest.skip("this SDK can drive no {} case".format(section))


def _slot_of(point):
    action = (point.get("select") or {}).get("$action")
    return "" if action is None else str(action)


def _raw_binary(part):
    return isinstance(part, dict) and "raw" == part.get("kind") and part.get("binary") is True


# A value for each parameter in the paths of some endpoints; None where one of
# them needs an argument besides, which no case gives.
def _path_params(points):
    params = {}
    for point in points:
        found = [re.match(r"^\{(.+)\}$", str(part)) for part in point.get("parts") or []]
        names = [m.group(1) for m in found if m is not None]
        if any(name not in names for name in (point.get("select") or {}).get("exist") or []):
            return None
        params.update((name, "p1") for name in names)
    return params


# The slot the corpus drives: the first read slot, by entity then slot name,
# that its entity can also write, neither way needing an argument outside its
# path. `#SLOT1` names it, and `#MEDIA` is the media type its read declares.
def _slot_for(client):
    entities = shared_config().get("entity") or {}
    accessor = {}
    for op in _candidates(client):
        accessor[op["key"].split(".")[0]] = op["accessor"]
    for name in sorted(entities):
        if name not in accessor:
            continue
        ops = (entities[name] or {}).get("op") or {}

        def points(opname):
            return [pt for pt in ((ops.get(opname) or {}).get("points") or [])
                    if isinstance(pt, dict)]

        reads = [pt for pt in points("load") if _raw_binary(pt.get("response"))]
        writes = [pt for opname in ("update", "patch", "create")
                  for pt in points(opname) if _raw_binary(pt.get("body"))]
        for slot in sorted({_slot_of(pt) for pt in reads}):
            read, write = [[pt for pt in pts if slot == _slot_of(pt)] for pts in (reads, writes)]
            params = _path_params(read + write)
            if not write or params is None:
                continue
            return {"accessor": accessor[name], "slot": slot,
                    "media": str(read[0]["response"].get("media")), "params": params}
    return None


# The text a case states as a string or as a repeat rule.
def _case_text(body):
    if isinstance(body, str):
        return body
    if isinstance(body, dict) and body.get("repeat") is not None:
        return str(body["repeat"]) * int(body.get("times") or 0)
    return ""


def _sent_text(body):
    if body is None:
        return ""
    if isinstance(body, str):
        return body
    if isinstance(body, (bytes, bytearray, memoryview)):
        return bytes(body).decode("utf-8")
    read = getattr(body, "read", None)
    if callable(read):
        data = read()
        return data.decode("utf-8") if isinstance(data, (bytes, bytearray)) else str(data)
    if hasattr(body, "__iter__"):
        return b"".join(bytes(chunk) if not isinstance(chunk, str) else chunk.encode("utf-8")
                        for chunk in body).decode("utf-8")
    return str(body)


def _bytes_fetcher(res, sent):
    """A scripted transport for byte bodies, answering as the real fetcher does.

    A raw success body is a reader over the case's bytes; anything else is
    text with a JSON thunk. Every request is kept as it was sent.
    """
    state = {"n": -1}

    def fetcher(ctx, fullurl, fetchdef):
        state["n"] += 1
        headers = {str(k).lower(): str(v) for k, v in (fetchdef.get("headers") or {}).items()}
        sent.append({"headers": headers, "body": _sent_text(fetchdef.get("body"))})
        spec = res[min(state["n"], len(res) - 1)] or {}
        status = 200 if spec.get("status") is None else int(spec["status"])
        answer = {str(k).lower(): str(v) for k, v in (spec.get("headers") or {}).items()}
        text = _case_text(spec.get("body"))
        point = getattr(ctx, "point", None) or {}
        if status < 400 and "raw" == (point.get("response") or {}).get("kind"):
            return {
                "status": status,
                "statusText": "OK",
                "headers": answer,
                "body": io.BytesIO(text.encode("utf-8")),
            }, None
        parsed = None
        unreadable = False
        if text.strip():
            try:
                parsed = json.loads(text)
            except Exception:
                unreadable = True
        return {
            "status": status,
            "statusText": "OK" if status < 400 else "ERR",
            "headers": answer,
            "json": (lambda: parsed),
            "body": text,
            "unreadable": unreadable,
        }, None

    return fetcher


def _run_binary_case(kase, ref):
    """A feature.binary case: one handle call on #SLOT1.

    What it resolved to, what it refused with, what the handle records, and
    what was sent.
    """
    label = kase.get("name")
    sent = []
    opts = {}
    for key, val in (kase.get("options") or {}).items():
        place(opts, key, val)
    place(opts, path_of("test.active"), True)
    _scripted(opts, kase.get("feature"))
    place(opts, path_of("utility"),
          {"fetcher": _bytes_fetcher(kase.get("res") or [{"status": 200, "body": ""}], sent)}, True)
    client = ProjectNameSDK(opts)

    ent = getattr(client, ref["accessor"])()
    ent.data_set(ref["params"])
    ent.match_set(ref["params"])
    named = 0 < len(inspect.signature(ent.binary).parameters)
    handle = ent.binary(ref["slot"]) if named else ent.binary()
    call = kase.get("slot") or {}

    got = None
    err = None
    try:
        if "put" == call.get("call"):
            handle.put(_case_text(call.get("source")), call.get("opts"), call.get("ctrl"))
        else:
            got = handle.bytes(call.get("opts"), call.get("ctrl"))
    except Exception as e:
        err = e

    out = kase.get("out") or {}
    if out.get("err") is None:
        assert err is None, "{}: failed unexpectedly: {!r}".format(label, err)
    else:
        assert err is not None, "{}: was expected to fail, and did not".format(label)
        status = re.match(r"^status:(\d+)$", str(out["err"]))
        if status is not None:
            assert getattr(err, "status", None) == int(status.group(1)), \
                "{}: wrong status: got {!r}".format(label, err)
        else:
            assert getattr(err, "code", None) == out["err"], \
                "{}: wrong error code: got {!r}, want {!r}".format(label, err, out["err"])
    if out.get("bytes") is not None:
        text = bytes(got or b"").decode("utf-8")
        assert text == _case_text(out["bytes"]), \
            "{}: bytes: got {!r}, want {!r}".format(label, text, _case_text(out["bytes"]))
    if out.get("info") is not None:
        _subset(handle.info(), out["info"], "{}: info".format(label))
    sent_want = out.get("sent")
    if isinstance(sent_want, (int, float)) and not isinstance(sent_want, bool):
        assert len(sent) == sent_want, \
            "{}: requests sent: got {}, want {}".format(label, len(sent), sent_want)
    elif sent_want is not None:
        assert 0 < len(sent), "{}: nothing was sent".format(label)
        _subset(sent[-1], sent_want, "{}: sent".format(label))


def _run_binary(cases):
    ref = _slot_for(_client({}))
    if ref is None:
        print("feature.binary: this SDK has no binary slot to drive")
        pytest.skip("this SDK has no binary slot the corpus can drive")
    ran = 0
    failed = []
    for raw in cases:
        off = _missing_option(raw)
        if off is not None:
            print('skip "{}": needs the {} option, which this SDK does not have'.format(
                raw.get("name"), off))
            continue
        kase = _resolve(_translated(raw), {"#SLOT1": ref["slot"], "#MEDIA": ref["media"]})
        label = kase.get("name")
        ran += 1
        try:
            _run_binary_case(kase, ref)
        except Exception as err:
            msg = str(err)
            failed.append(msg if msg.startswith(str(label)) else "{}: {}".format(label, msg))
    if 0 == ran:
        _inert("feature.binary")
    print("feature.binary: ran {} of {} case(s) against slot {}".format(
        ran, len(cases), json.dumps(ref["slot"])))
    assert not failed, "feature.binary: {} case(s) failed:\n  {}".format(
        len(failed), "\n  ".join(failed))


def _run_case(kase, by_key, feature=None):
    """One case: refused at construction, or its steps run against a client of
    its options, then what it expects of the requests, the sink and, for a
    feature section, the feature's own record."""
    label = kase.get("name")
    if kase.get("refused") is not None:
        _refusal(kase, label)
        return

    sent = []
    at = []
    got = []
    sunk = []
    xsent = []
    xgot = []
    options = dict(kase.get("options") or {})
    if kase.get("exchange") is not None:
        place(options, path_of("system.fetch"), _exchange_fetch(kase["exchange"].get("res"), xsent, xgot))
    features = _from_page_one(_sinks(kase.get("feature"), sunk))
    client = _client(dict(kase, feature=features, options=options), sent, at, got)
    schemes = _declared_schemes(client)

    # A case-level ctrl is one control object every step shares.
    shared = kase.get("ctrl")
    for step in (kase.get("op") or []):
        op = DIRECT if step.get("direct") is not None else by_key.get(step.get("op"))
        assert op is not None, "{}: no operation {}".format(label, step.get("op"))
        ctrl = step.get("ctrl") or (shared if shared is not None else {})
        wanterr = step.get("err")

        for err in _calls(client, op, step, ctrl):
            if err is None:
                assert wanterr is None, \
                    "{}: {} was expected to fail, and did not".format(label, op["key"])
                continue
            assert wanterr is not None, \
                "{}: {} failed unexpectedly: {}".format(label, op["key"], err)
            if isinstance(wanterr, str):
                # The CODE, not the message: makeError prefixes and
                # humanises the text, so matching it would pass on any
                # error that happened to mention the word.
                code = getattr(err, "code", None)
                assert code == wanterr, \
                    "{}: wrong error code: got {!r} ({}), want {!r}".format(
                        label, code, err, wanterr)

    pace = kase.get("pace")
    if pace is not None:
        most = _busiest(at, pace["ms"])
        assert most <= pace["max"], \
            "{}: {} requests within {} ms, want at most {}".format(
                label, most, pace["ms"], pace["max"])

    if kase.get("sent") is not None:
        _check_sent(sent, got, kase["sent"], label, schemes)
    if (kase.get("exchange") or {}).get("sent") is not None:
        _check_sent(xsent, xgot, kase["exchange"]["sent"], "{}: exchange".format(label), schemes)
    if kase.get("sink") is not None:
        _subset(sunk, kase["sink"], "{}: sink".format(label))
    if feature is not None:
        _subset(_record(client, feature), kase.get("out"), "{}: _{}".format(label, feature))


def _option_tokens():
    """#WAS and #NOW: a former path of one option alone, and the path that
    option is set at now; #RETIRED: an option that is retired; #REQUIRED: a
    required one that a test client, which is refused for none, starts without.
    Each is one a case's options can hold: none is in the feature or utility
    map, which its client is given whole."""
    whole = [path_of("feature"), path_of("utility")]

    def held(path):
        return not any(path == at or path.startswith(at + ".") for at in whole)

    entries = [OPTION[id] for id in sorted(OPTION)]

    def sole(path):
        return held(path) and 1 == len([e for e in entries
                                        if e["active"] is True and path in (e.get("was") or [])])

    tokens = {}
    moved = next((e for e in entries if e["active"] is True and held(e["path"])
                  and any(sole(was) for was in e.get("was") or [])), None)
    if moved is not None:
        tokens["#WAS"] = next(was for was in moved["was"] if sole(was))
        tokens["#NOW"] = moved["path"]
    retired = next((e for e in entries if e.get("retired") is not None and held(e["path"])), None)
    if retired is not None:
        tokens["#RETIRED"] = retired["path"]
    start = ProjectNameSDK.test().options
    required = next((e for e in entries if e["active"] is True and e["required"] is True
                     and e.get("feature") is None and held(e["path"])
                     and walk(start, e["path"]) in (None, "")), None)
    if required is not None:
        tokens["#REQUIRED"] = required["path"]
    return tokens


class TestFeatureCorpus:

    def test_corpus_carries_a_feature_section(self):
        # A corpus with no `feature` section is a SKIP, not a failure. Each
        # project carries its OWN materialised copy of .sdk/test/test.json, so a
        # project scaffolded before the section existed legitimately has no cases
        # to run - and a hard assertion here turned that into a red suite in every
        # SDK on the fleet, for a corpus the project had simply not re-pulled yet.
        # The strict check belongs where the corpus is CONTROLLED: sdkgen's own
        # end-to-end lane supplies one and requires the cases to actually run.
        if _load_corpus().get("feature") is None:
            pytest.skip("this project's test.json has no `feature` section - re-scaffold the "
                        "project with the current create-sdkgen to add it")

    def test_sdk_has_an_operation_the_corpus_can_drive(self):
        # With every operation needing an argument there is nothing to drive:
        # skip and say so, as the clean test does, rather than fail.
        if not _acting_ops():
            pytest.skip("no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive")
        assert len(_acting_ops()) > 0

    @pytest.mark.parametrize("name", FEATURE_CORPUS_NAMES)
    def test_feature(self, name):
        section = (_load_corpus().get("feature") or {}).get(name)
        if section is None:
            pytest.skip("no corpus section for {}".format(name))

        cases = ((section.get("basic") or {}).get("set")) or []
        assert len(cases) > 0, (
            "corpus section feature.{} ran ZERO cases - a renamed section or "
            "an emptied fixture must fail loudly, not pass silently".format(name))

        if not _generated(name):
            # The one line every runner prints for an inert section.
            print("feature.{}: inert (this SDK does not generate the feature)".format(name))
            pytest.skip("this SDK was generated without the {} feature".format(name))

        if "binary" == name:
            _run_binary(cases)
            return

        by_key = {}
        pairs = {}
        action = _usable_action()
        alt = _usable_alt()
        for found in (action, alt):
            if found is not None:
                by_key[found[0]["key"]] = found[0]

        on_ops, on_methods, numbered, whole = _acts_on([name])
        acted_on = [act for named in on_ops + on_methods for act in named]
        usable = _acting_ops(name)
        if acted_on and not usable:
            print("feature.{}: inert (this SDK has no usable operation the feature acts on: {}{}{})".format(
                name, ", ".join(acted_on), ", by page number" if numbered else "",
                ", answered with the records alone" if whole else ""))
            pytest.skip("this SDK has no usable operation the {} feature acts on".format(name))

        ran = 0
        failed = []
        have = {}
        probe = _client({})
        for raw in cases:
            unmet = _required_lacking(probe, raw)
            if unmet is not None:
                print('skip "{}": needs {}, which this SDK does not have'.format(raw.get("name"), unmet))
                continue
            need = _tokens_used(raw)
            features = [name, *_features_of(raw)]
            ops = _acting_ops(*features)
            by_key.update((o["key"], o) for o in ops)
            if need > len(ops):
                print('skip "{}": needs {} operation(s) its features act on, this SDK offers {}'.format(
                    raw.get("name"), need, len(ops)))
                continue

            cached, pair = "cache" in features, None
            roles = re.findall(r"#(?:READ|WRITE|ITEM|OTHER)\b", json.dumps(raw))
            if roles:
                if cached not in pairs:
                    pairs[cached] = _usable_pair(cached)
                if pairs[cached] is None:
                    print('skip "{}": needs a read and a write of one entity{}, this SDK offers none'.format(
                        raw.get("name"), " that drops it from a cache" if cached else ""))
                    continue
                pair = dict(pairs[cached], other=_usable_other(
                    pairs[cached], _acts_on(features), cached) if "#OTHER" in roles else None)
                by_key.update((o["key"], o) for o in pair.values() if o is not None)
            schemes = _scheme_tokens(probe, raw.get("format"))
            lacking = next((tok for tok, found in (
                ("#ITEM", pair and pair["item"]), ("#OTHER", pair and pair["other"]),
                ("#ACTION", action), ("#ACTNAME", action), ("#ALT", alt), ("#ACCEPT", alt))
                + tuple((tok, schemes.get(tok)) for tok in _SCHEME_TOKENS)
                if found is None and re.search(tok + r"\b", json.dumps(raw))), None)
            if lacking is not None:
                print('skip "{}": needs {}, which this SDK cannot drive'.format(raw.get("name"), lacking))
                continue
            credential, unslotted = _credential_options(probe, raw.get("credential"), schemes)
            if unslotted is not None:
                print('skip "{}": needs {}, which this SDK cannot drive'.format(raw.get("name"), unslotted))
                continue
            raw = dict(raw, options=dict(raw.get("options") or {}, **credential))

            missing = _missing_feature(raw, have)
            if missing is not None:
                print('skip "{}": needs the {} feature, which this SDK does not generate'.format(
                    raw.get("name"), missing))
                continue
            off = _missing_option(raw)
            if off is not None:
                print('skip "{}": needs the {} option, which this SDK does not have'.format(
                    raw.get("name"), off))
                continue

            tokens = {}
            for i in range(need):
                tokens["#OP{}".format(i + 1)] = ops[i]["key"]
            if pair is not None:
                tokens["#READ"] = pair["read"]["key"]
                tokens["#WRITE"] = pair["write"]["key"]
                for tok, role in (("#ITEM", "item"), ("#OTHER", "other")):
                    if pair[role] is not None:
                        tokens[tok] = pair[role]["key"]
            if action is not None:
                tokens["#ACTION"], tokens["#ACTNAME"] = action[0]["key"], action[1]
            if alt is not None:
                tokens["#ALT"], tokens["#ACCEPT"] = alt[0]["key"], alt[1]
            tokens.update(schemes)
            kase = _resolve(_translated(raw), tokens)
            label = kase.get("name")
            ran += 1

            # Every failing case is reported, not only the first.
            try:
                _run_case(kase, by_key, name)
            except Exception as err:
                msg = str(err)
                failed.append(msg if msg.startswith(str(label)) else "{}: {}".format(label, msg))

        # A section whose every case composes a feature this SDK does not
        # generate is inert, as one naming such a feature is.
        absent = [_missing_feature(c, have) for c in cases] if ran == 0 else []
        if absent and all(f is not None for f in absent):
            print("feature.{}: inert (every case needs a feature this SDK does not generate: {})".format(
                name, ", ".join(sorted(set(absent)))))
            pytest.skip("every {} case needs a feature this SDK was generated without".format(name))
        if 0 == ran:
            _inert("feature." + name)

        # Say how many ran. A partial run is legitimate (an SDK with one
        # operation skips the cases needing two) but it should be visible
        # rather than inferred from a green tick.
        print("feature.{}: ran {} of {} case(s) against {} operation(s)".format(
            name, ran, len(cases), len(usable)))
        assert not failed, "feature.{}: {} case(s) failed:\n  {}".format(
            name, len(failed), "\n  ".join(failed))


    def test_corpus_carries_an_option_section(self):
        if _load_corpus().get("option") is None:
            pytest.skip("this project's test.json has no `option` section - re-scaffold the "
                        "project with the current create-sdkgen to add it")

    # A case needing an option this SDK does not have (#WAS, #RETIRED,
    # #REQUIRED) skips by name, and a section whose every case does is inert.
    @pytest.mark.parametrize("name", OPTION_CORPUS_NAMES)
    def test_option(self, name):
        section = (_load_corpus().get("option") or {}).get(name) or {}
        cases = ((section.get("basic") or {}).get("set")) or []
        assert len(cases) > 0, "corpus section option.{} ran ZERO cases".format(name)

        options = _option_tokens()
        probe = _client({})
        ran = 0
        lacking = []
        failed = []
        have = {}
        for raw in cases:
            text = json.dumps(raw)
            need = _tokens_used(raw)
            unmet = _required_lacking(probe, raw)
            if unmet is not None:
                print('skip "{}": needs {}, which this SDK does not have'.format(raw.get("name"), unmet))
                continue
            absent = next((tok for tok in ("#WAS", "#NOW", "#RETIRED", "#REQUIRED")
                           if tok not in options and re.search(tok + r"\b", text)), None)
            if absent is not None:
                print('skip "{}": needs {}, which this SDK does not have'.format(raw.get("name"), absent))
                lacking.append(absent)
                continue
            schemes = _scheme_tokens(probe, raw.get("format"))
            unschemed = next((tok for tok in _SCHEME_TOKENS
                              if tok not in schemes and re.search(tok + r"\b", text)), None)
            credential, unslotted = _credential_options(probe, raw.get("credential"), schemes)
            undriven = unschemed if unschemed is not None else unslotted
            if undriven is not None:
                print('skip "{}": needs {}, which this SDK cannot drive'.format(raw.get("name"), undriven))
                continue
            raw = dict(raw, options=dict(raw.get("options") or {}, **credential))
            ops = _acting_ops(*_features_of(raw))
            if need > len(ops):
                print('skip "{}": needs {} operation(s) its features act on, this SDK offers {}'.format(
                    raw.get("name"), need, len(ops)))
                continue
            missing = _missing_feature(raw, have)
            if missing is not None:
                print('skip "{}": needs the {} feature, which this SDK does not generate'.format(
                    raw.get("name"), missing))
                continue
            off = _missing_option(raw)
            if off is not None:
                print('skip "{}": needs the {} option, which this SDK does not have'.format(
                    raw.get("name"), off))
                continue

            tokens = dict(options, **schemes)
            for i in range(need):
                tokens["#OP{}".format(i + 1)] = ops[i]["key"]
            kase = _resolve(_translated(raw), tokens)
            label = kase.get("name")
            ran += 1
            try:
                _run_case(kase, {o["key"]: o for o in ops})
            except Exception as err:
                msg = str(err)
                failed.append(msg if msg.startswith(str(label)) else "{}: {}".format(label, msg))

        if 0 == ran and len(lacking) == len(cases):
            print("option.{}: inert (every case needs an option this SDK does not have: {})".format(
                name, ", ".join(sorted(set(lacking)))))
            pytest.skip("every option.{} case needs an option this SDK does not have".format(name))
        if 0 == ran:
            _inert("option." + name)
        print("option.{}: ran {} of {} case(s)".format(name, ran, len(cases)))
        assert not failed, "option.{}: {} case(s) failed:\n  {}".format(
            name, len(failed), "\n  ".join(failed))
