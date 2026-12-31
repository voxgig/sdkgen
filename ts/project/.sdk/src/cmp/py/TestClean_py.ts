import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'test_clean.' + target.ext }, () => Content(render(model.const.Name, auth, cleanSkips(model))))
})


function render(Name: string, auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  const pkg = Name.toLowerCase() + '_sdk'

  return `# ${Name} SDK clean test
#
# The canary sweep: no credential leaves the SDK in any form, nor a body
# of bytes.

import base64
import contextlib
import http.client
import io
import json
import re
import traceback
from urllib.parse import quote

import pytest

from ${pkg} import ${Name}SDK
from ${pkg}.core.error import ${Name}Error
from ${pkg}.feature.base_feature import ${Name}BaseFeature
from ${pkg}.schema import OPTION
from ${pkg}.utility import fetcher as _fetcher
from test.feature_harness import has_feature
from test.runner import (
    at_home, at_path, credential, extended_client, path_of, place, set_ids, set_of, setting_path,
    walk)


# Generated: the credential's wire placement is fixed when the SDK is built.
AUTH = ${JSON.stringify(auth)
    .replace(/true/g, 'True').replace(/false/g, 'False')}

CANARY = {
    "credential": "CANARY-APIKEY-k9x2m7q4p1",
    "secret": "CANARY-SECRET-w3e8r5t2y6",
    "header": "CANARY-HEADER-z1x4c7v0b3",
    "value": "CANARY-VALUE-n5m8b2v9c4",
    "config": "CANARY-CONFIG-h6j3k8l2m5",
}

MASK = "[redacted]"

NO_OP = "no operation of this SDK completes against a plain 200; nothing to sweep"

# Generated: why no body of bytes is swept, "" where a write sends one, and why
# no answer is.
NO_BODY = ${JSON.stringify(skips.body)}
NO_ANSWER = ${JSON.stringify(skips.answer)}

# Generated: the operations that answer a plain call with text or bytes.
RAW_ANSWERS = ${JSON.stringify(skips.raw)}

NO_LINK = "no answer of this SDK hands out a link to a file; nothing to sweep"

NO_SLOT = "no slot of this SDK moves bytes; nothing to sweep"


# pytest's progress dots share stdout, so a suite line starts a line of its own.
def _say(*lines):
    print("\\n" + "\\n".join(lines))


def _b64(s):
    return base64.b64encode(s.encode("utf-8")).decode("ascii")


# Every form a canary can travel in.
FORMS = []
for _v in CANARY.values():
    FORMS.extend([_v, _b64(_v), quote(_v, safe="")])
FORMS.append(_b64(CANARY["credential"] + ":" + CANARY["secret"]))

# Every other credential record holds a canary of its own, which the client
# registers by the record's secret flag, wherever the model moves it.
_FILLED = [id for id in OPTION
           if walk(credential(CANARY["credential"], CANARY["secret"]), setting_path(id)) is not None]
RECORDS = [(id, "CANARY-RECORD" + str(i) + "-" + re.sub(r"[^A-Za-z0-9]", "", id) + "-q7w3e1")
           for i, id in enumerate(id for id in OPTION if OPTION[id]["active"] is True
                                  and OPTION[id]["secret"] is True and id not in _FILLED)]
for _id, _v in RECORDS:
    FORMS.extend([_v, _b64(_v), quote(_v, safe="")])

# The marker a body of bytes carries.
CONTENT = "CANARY-CONTENT-b7n3v9x1c5"
CONTENT_BYTES = CONTENT.encode("ascii")

# The marker a response of bytes carries, as the default transport hands the
# body on: read into text.
RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0"

# A secret that the SDK is never told of, which only its field's name gives away.
FIELD = "CANARY-FIELD-h4g7j2k9l1"


# A file object whose state is public: what a walk into it would copy.
class _OpenFile:
    def __init__(self, data):
        self.data = data
        self.at = 0

    def read(self, size=-1):
        out = self.data[self.at:]
        self.at = len(self.data)
        return out


# A caller's own object, whose public attributes clean walks.
class _Holder:
    def __init__(self, label, image, source):
        self.label = label
        self.image = image
        self.source = source


# Every value this SDK accepts as a raw body.
CARRIERS = {
    "bytes": lambda: CONTENT_BYTES,
    "bytearray": lambda: bytearray(CONTENT_BYTES),
    "memoryview": lambda: memoryview(CONTENT_BYTES),
    "str": lambda: CONTENT,
    "file": lambda: io.BytesIO(CONTENT_BYTES),
    "file:text": lambda: io.StringIO(CONTENT),
    "file:open": lambda: _OpenFile(CONTENT_BYTES),
}


# Header maps keep the caller's spelling; the assertion should not care.
def _header(m, name):
    for k in (m or {}):
        if str(k).lower() == name.lower():
            return m[k]
    return None


def _leaks(text):
    return [f for f in FORMS if f in text]


# The forms bytes travel in once copied: the text, which is also how a
# bytes object prints, a list of byte values, hex, base64.
def _content_leaks(text, marker=CONTENT):
    flat = "".join(text.split())
    raw = marker.encode("ascii")
    found = []
    if marker in text:
        found.append("text")
    if ",".join(str(b) for b in raw) in flat:
        found.append("byte values")
    if raw.hex() in flat:
        found.append("hex")
    if base64.b64encode(raw).decode("ascii") in flat:
        found.append("base64")
    return found


def _plain(v):
    return v if isinstance(v, dict) or v is None else vars(v)


# Every default print of a value: json, str and repr, plus what an
# exception shows a traceback and an attribute dump.
def _forms(name, val):
    out = []

    def push(kind, fn):
        try:
            out.append((name + ":" + kind, fn()))
        except Exception:
            pass

    push("json", lambda: json.dumps(val, default=str))
    push("str", lambda: str(val))
    push("repr", lambda: repr(val))
    if isinstance(val, BaseException):
        push("message", lambda: str(val.args))
        push("traceback", lambda: "".join(traceback.format_exception(val)))
        push("vars", lambda: json.dumps(vars(val), default=str))
        push("spec", lambda: json.dumps(_plain(getattr(val, "spec", None)), default=str))
        push("result", lambda: json.dumps(_plain(getattr(val, "result", None)), default=str))
    if callable(getattr(val, "to_json", None)):
        push("to_json", lambda: json.dumps(val.to_json(), default=str))
    if callable(getattr(val, "data_get", None)):
        push("data", lambda: json.dumps(val.data_get(), default=str))
    return out


# Captures the serialised context from inside the pipeline: what a hook
# author would hand to a logger.
class _CaptureFeature(${Name}BaseFeature):
    def __init__(self, sinks):
        super().__init__()
        self.name = "capture"
        self.version = "0.0.1"
        self.active = True
        self._sinks = sinks

    def init(self, ctx, options):
        pass

    def PreRequest(self, ctx):
        self._sinks.extend(_forms("ctx@PreRequest", ctx))

    def PreResponse(self, ctx):
        self._sinks.extend(_forms("ctx@PreResponse", ctx))

    # The SDK's own error as a hook reads it, which an observability
    # feature logs.
    def PreUnexpected(self, ctx):
        self._sinks.extend(_forms("ctx@PreUnexpected", ctx))
        if isinstance(ctx.ctrl.err, ${Name}Error):
            self._sinks.extend(_forms("ctrl.err@PreUnexpected", ctx.ctrl.err))


# Captures the request data as a hook would log it, cleaned: where a file
# object stays once the spec holds what was read from it.
class _DataCapture(${Name}BaseFeature):
    def __init__(self, sinks):
        super().__init__()
        self.name = "datacapture"
        self.version = "0.0.1"
        self.active = True
        self.seen = {}
        self._sinks = sinks

    def init(self, ctx, options):
        pass

    def _take(self, name, ctx):
        cleaned = ctx.utility.clean(ctx, ctx.reqdata)
        self.seen[name] = cleaned
        self._sinks.extend(_forms("reqdata@" + name, cleaned))

    def PreSpec(self, ctx):
        self._take("PreSpec", ctx)

    def PreRequest(self, ctx):
        self._take("PreRequest", ctx)

    def PreResponse(self, ctx):
        self._take("PreResponse", ctx)


def _response(status, data, headers=None):
    h = {"content-type": "application/json"}
    h.update(headers or {})
    return {
        "status": status,
        "statusText": "OK" if status < 400 else "ERR",
        "headers": h,
        "json": lambda: data,
        "body": json.dumps(data),
    }


# A response under the type it declares, as the default transport hands one
# on: read into text, and marked where it did not read as JSON. Bytes unless
# the caller says what it holds.
def _text_response(status, ctype, text=RESPONSE):
    data, unreadable = None, False
    try:
        data = json.loads(text)
    except ValueError:
        unreadable = True
    return {
        "status": status,
        "statusText": "OK" if status < 400 else "ERR",
        "headers": {"content-type": ctype},
        "json": lambda: data,
        "body": text,
        "unreadable": unreadable,
    }


def _notjson():
    def raise_json():
        raise ValueError("Unexpected token < in JSON")
    return {
        "status": 200,
        "statusText": "OK",
        "headers": {},
        "json": raise_json,
        "body": "<html>",
    }


# The transport answers a (response, error) pair; a transport error is the
# pair with the error set, and its message quotes the URL.
SCENARIOS = [
    ("ok", lambda url, fetchdef: (_response(200, {"id": "i1", "name": "n1"},
                                            {"x-session-token": "RESP-TOKEN-a1b2c3d4e5"}), None)),
    ("notfound", lambda url, fetchdef: (_response(404, {"error": "no such record"}), None)),
    ("server", lambda url, fetchdef: (_response(500, {"error": "boom"}), None)),
    # The URL of a client whose key goes in the query.
    ("transport", lambda url, fetchdef: (None, RuntimeError(
        'socket hang up (URL was: "' + url + "?key=" + CANARY["credential"] + '")'))),
    # The SDK's own error, its code quoting a registered value.
    ("coded", lambda url, fetchdef: (None, ${Name}Error("denied_" + CANARY["credential"], "coded failure"))),
    ("notjson", lambda url, fetchdef: (_notjson(), None)),
]

VARIANTS = [
    ("throw", lambda: {}),
    ("explain", lambda: {"explain": {}}),
    ("nothrow", lambda: {"throw": False, "explain": {}}),
]


# Offline, as every generated suite is: test mode resolves a required server
# variable to test-<name>, and with the test feature off the scenario's own
# transport answers.
def _offline(opts):
    if has_feature("test"):
        feature = dict(opts.get("feature") or {})
        feature["test"] = dict({"active": False}, **(feature.get("test") or {}))
        opts = dict(opts, feature=feature)
    return dict(opts, test={"active": True})


# A client the sweep cannot build leaves nothing swept: a harness error, not a leak.
def _construct(opts):
    try:
        return extended_client(_offline(opts))
    except Exception as e:
        raise RuntimeError(
            "clean harness: the client could not be constructed, so nothing was swept: "
            + str(e)) from e


# A signing scheme places no credential in the request: its signature is
# written on the transport's own copy, which no diagnostic reads.
def _signs():
    sdk = _construct(credential(CANARY["credential"], CANARY["secret"]))
    name = (at_home(sdk.options).get("auth") or {}).get("scheme")
    sets = (sdk.get_root_ctx().config or {}).get("sets") or []
    found = next((s for s in sets if name == s.get("name")), None)
    return found is not None and all("hmac" == s.get("kind") for s in found.get("scheme") or [])


# The options the client's set binds, its credential's first.
KEYS = set_ids(set_of())

# The values a sweep's client registers. Where the client takes no
# credential, nothing else registers the credential canary the scenarios quote.
VALUES = [CANARY["value"]] + ([] if KEYS else [CANARY["credential"]])

SIGNS = _signs()


# Every diagnostic feature this SDK ships, each with a capturing sink.
def _diagnostics(sinks):
    def capture(name):
        return lambda rec, *a: sinks.extend(_forms(name, rec))

    feature = {}
    if has_feature("log"):
        logger = {}
        for level in ["trace", "debug", "info", "warn", "error", "fatal"]:
            logger[level] = capture("log." + level)
        feature["log"] = {"active": True, "logger": logger}
    if has_feature("debug"):
        feature["debug"] = {"active": True, "trace": True, "sink": capture("debug")}
    if has_feature("audit"):
        feature["audit"] = {"active": True, "sink": capture("audit")}
    if has_feature("telemetry"):
        feature["telemetry"] = {"active": True, "exporter": capture("telemetry")}
    if has_feature("cost"):
        feature["cost"] = {"active": True, "sink": capture("cost")}
    if has_feature("metrics"):
        feature["metrics"] = {"active": True}
    if has_feature("clienttrack"):
        feature["clienttrack"] = {"active": True}
    if has_feature("retry"):
        feature["retry"] = {"active": True, "count": 1, "delay": {"min": 0}}
    return feature


def _make_sdk(respond, sinks, cleanopts=None, extra=None, auth=None):
    feature = _diagnostics(sinks)

    clean = {"values": VALUES}
    clean.update(cleanopts or {})

    opts = {
        **credential(CANARY["credential"], CANARY["secret"]),
        "headers": {"X-Custom-Token": CANARY["header"]},
        "clean": clean,
        "feature": feature,
        "extend": [_CaptureFeature(sinks)] + list(extra or []),
        "utility": {"fetcher": lambda ctx, url, fetchdef: respond(url, fetchdef)},
    }
    for id, value in RECORDS:
        place(opts, setting_path(id), value)
    if auth is not None:
        opts["auth"] = auth
    return _construct(opts)


# Each entity this client makes, by name: its accessor and an instance.
def _accessors(client):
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
        name = getname()
        if isinstance(name, str) and name != "":
            found[name] = (attr, ent)
    return found


# The first operation that completes against a plain 200: with no
# arguments, else with every path parameter its points declare filled in.
# With data asked for, the first whose answer the SDK reads.
def _usable_op(data=False):
    def plain():
        return _construct({
            **credential(CANARY["credential"]),
            "utility": {"fetcher": lambda ctx, url, fetchdef: (_response(200, {"id": "i1"}), None)},
        })

    client = plain()
    entities = (client.get_root_ctx().config or {}).get("entity") or {}
    found = _accessors(client)

    safe = {"list": 0, "load": 1}
    for name in sorted(found):
        accessor, ent = found[name]
        ops = [op for op in ["list", "load", "create", "update", "patch", "remove"]
               if callable(getattr(ent, op, None))]
        ops.sort(key=lambda o: safe.get(o, 2))
        opdefs = (entities.get(name) or {}).get("op") or {}
        for op in ops:
            if data and name + "." + op in RAW_ANSWERS:
                continue
            filled = {}
            for point in (opdefs.get(op) or {}).get("points") or []:
                for p in ((point or {}).get("args") or {}).get("params") or []:
                    if isinstance((p or {}).get("name"), str):
                        filled[p["name"]] = "p1"
            for match in [{}, filled]:
                try:
                    getattr(getattr(plain(), accessor)(), op)(dict(match), {})
                    return (accessor, op, match)
                except Exception:
                    continue
    return None


# The first operation with a point that is wanted, with all that a call on
# that point needs filled in and its action named; and that point.
def _point_op(wanted):
    client = _construct(credential(CANARY["credential"]))
    entities = (client.get_root_ctx().config or {}).get("entity") or {}
    found = _accessors(client)
    for name in sorted(found):
        accessor, ent = found[name]
        opdefs = (entities.get(name) or {}).get("op") or {}
        for op in sorted(opdefs):
            if not callable(getattr(ent, op, None)):
                continue
            for point in (opdefs.get(op) or {}).get("points") or []:
                if not wanted(point or {}, op):
                    continue
                match = _call_args(point)
                action = ((point or {}).get("select") or {}).get("$action")
                if action is not None:
                    match["$action"] = action
                return (accessor, op, match), point
    return None


# A write that sends a raw body the model marks binary; and the media type the
# point declares.
def _binary_op():
    def sends(point, op):
        body = point.get("body") or {}
        return op in ["create", "patch", "update"] and "raw" == body.get("kind") and body.get("binary") is True

    found = _point_op(sends)
    return None if found is None else (found[0], found[1]["body"].get("media"))


# One whose answer hands out a link to a file.
def _link_op():
    return _point_op(lambda point, _op: isinstance(point.get("links"), list))


# Skips a sweep of a body of bytes, where no write sends one.
def _skip_body():
    assert "" != NO_BODY, "a write of this SDK sends a binary body, and no accessor reaches it"
    pytest.skip(NO_BODY)


def _with_body(target, body):
    match = dict(target[2])
    match["$body"] = body
    return (target[0], target[1], match)


# A capability URL: another origin's presigned address, with a marker in its
# path and in a query value.
CAP_HOST = "files.example.net"
CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5"
CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3"
# What a signed URL states beside its signature, which no mask may hide.
PLAIN = ["host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin"]
CAPABILITY = "https://" + CAP_HOST + "/" + CAP_PATH + "/object.bin?sig=" + CAP_SIG + \\
    "".join("&x" + str(i) + "=" + quote(word, safe="") for i, word in enumerate(PLAIN))

CAP_FORMS = []
for _v in [CAP_PATH, CAP_SIG]:
    CAP_FORMS.extend([_v, _b64(_v), quote(_v, safe="")])


def _capability_leaks(text):
    return [f for f in CAP_FORMS if f in text]


# How many of the texts a client masks are ones that the capability URL holds.
def _kept(client):
    return sum(any(value in held for held in [CAPABILITY] + PLAIN)
               for value in client.get_root_ctx().cleancfg["values"])


# Asks each call, once it has its answer, whether it hides the plain words.
class _PlainFeature(${Name}BaseFeature):
    def __init__(self, seen):
        super().__init__()
        self.name = "plain"
        self.version = "0.0.1"
        self.active = True
        self._seen = seen

    def init(self, ctx, options):
        pass

    def PreResponse(self, ctx):
        self._seen.append(ctx.utility.clean(ctx, " ".join(PLAIN)))


# Every transfer this SDK can make: a slot's read and a slot's write, a slot
# as the generator defines it. An unnamed upload beside no unnamed load is no
# slot: it is a session's append, or a plain operation's body.
def _binary_slots():
    client = _construct(credential(CANARY["credential"]))
    entities = (client.get_root_ctx().config or {}).get("entity") or {}
    found = _accessors(client)
    out = []
    for name in sorted(found):
        accessor, ent = found[name]
        if not callable(getattr(ent, "binary", None)):
            continue
        opdefs = (entities.get(name) or {}).get("op") or {}
        reads, writes = set(), set()
        for op in ["load", "update", "patch", "create"]:
            for point in (opdefs.get(op) or {}).get("points") or []:
                if False is (point or {}).get("active"):
                    continue
                res = (point or {}).get("response") or {}
                body = (point or {}).get("body") or {}
                slot = ((point or {}).get("select") or {}).get("$action") or ""
                read = "load" == op and "raw" == res.get("kind") and res.get("binary") is True and \\
                    slot not in reads
                write = "load" != op and "raw" == body.get("kind") and body.get("binary") is True and \\
                    slot not in writes and ("" != slot or "" in reads)
                if not read and not write:
                    continue
                (reads if read else writes).add(slot)
                out.append({
                    "accessor": accessor,
                    "slot": slot,
                    "way": "read" if read else "write",
                    "match": _call_args(point),
                    "media": res.get("media") if read else body.get("media"),
                })
    return out


# What a call on the point needs: its path parameters, and the fields its
# selector requires.
def _call_args(point):
    match = {}
    for p in ((point or {}).get("args") or {}).get("params") or []:
        if isinstance((p or {}).get("name"), str):
            match[p["name"]] = "p1"
    for key in ((point or {}).get("select") or {}).get("exist") or []:
        match[key] = "p1"
    return match


# A response as it arrives on the wire, for http.client to read.
def _wire(status, reason, headers, body=b""):
    head = "HTTP/1.1 " + str(status) + " " + reason + "\\r\\n"
    for k, v in list(headers.items()) + [("content-length", str(len(body))), ("connection", "close")]:
        head += k + ": " + v + "\\r\\n"
    return head.encode("latin-1") + b"\\r\\n" + body


def _far_ok(url, slot):
    if "read" == slot["way"]:
        return _wire(200, "OK", {"content-type": slot["media"] or "application/octet-stream",
                                 "content-location": url}, CONTENT_BYTES)
    return _wire(200, "OK", {"content-type": "application/json", "content-location": url},
                 json.dumps({"id": "p1"}).encode("utf-8"))


def _far_denied(url, slot):
    return _wire(403, "Forbidden", {"content-type": "application/json", "content-location": url},
                 json.dumps({"error": "signature expired", "url": url}).encode("utf-8"))


def _far_transport(url, slot):
    raise ConnectionRefusedError('connect failed (URL was: "' + url + '")')


# What the other origin answers once the redirect is followed.
FAR = [("ok", _far_ok), ("denied", _far_denied), ("transport", _far_transport)]


class _WireSocket:
    def __init__(self, raw=b""):
        self._raw = raw

    def makefile(self, mode="rb", buffering=-1, **_kw):
        return io.BytesIO(self._raw)

    def settimeout(self, timeout):
        pass

    def shutdown(self, how):
        pass

    def close(self):
        pass


# A connection the transport opens, scripted: the API redirects every
# request to the capability URL, and that origin answers as far does.
# Everything above it, the redirect loop included, is the transport's own.
class _ScriptedConnection:
    def __init__(self, parts, far, slot, hops):
        self._origin = parts.scheme + "://" + parts.netloc
        self._far = far
        self._slot = slot
        self._hops = hops
        self._raw = None
        self._method = "GET"
        self.sock = None
        self.timeout = None

    def connect(self):
        self.sock = _WireSocket()

    def request(self, method, target, body=None, headers=None):
        url = self._origin + target
        self._hops.append(url)
        self._method = method
        if callable(getattr(body, "read", None)):
            while body.read(65536):
                pass
        elif body is not None and not isinstance(body, (bytes, bytearray, str)):
            for _chunk in body:
                pass
        if not url.startswith("https://" + CAP_HOST + "/"):
            status = 302 if "GET" == method.upper() else 307
            self._raw = _wire(status, "Redirect", {"location": CAPABILITY})
            return
        self._raw = self._far(url, self._slot)

    def getresponse(self):
        resp = http.client.HTTPResponse(_WireSocket(self._raw), method=self._method)
        resp.begin()
        return resp

    def close(self):
        self.sock = None


# The transport's connections, scripted for one transfer.
@contextlib.contextmanager
def _scripted(far, slot, hops):
    connect = _fetcher._connect
    _fetcher._connect = lambda parts, *a, **k: _ScriptedConnection(parts, far, slot, hops)
    try:
        yield
    finally:
        _fetcher._connect = connect


# A live client, built the ordinary way: a transfer's redirect is followed
# only by the SDK's own transport. The other origin is one a write may
# follow to when listed.
def _capability_sdk(sinks, listed, cleanopts=None, extra=None):
    feature = _diagnostics(sinks)
    feature["binary"] = {"active": False, "hosts": [CAP_HOST] if listed else []}
    # Live, a signing scheme is refused without its feature.
    if SIGNS:
        feature["hmac"] = {"active": True}
    clean = {"values": VALUES}
    clean.update(cleanopts or {})
    return extended_client({
        "base": "https://api.example.test",
        **credential(CANARY["credential"], CANARY["secret"]),
        "feature": feature,
        "extend": [_CaptureFeature(sinks)] + list(extra or []),
        "clean": clean,
    })


def _transfer(sdk, slot, ctrl, sinks):
    held = ctrl.get("explain")
    entity = getattr(sdk, slot["accessor"])()
    entity.data_set(dict(slot["match"]))
    entity.match_set(dict(slot["match"]))
    handle = entity.binary() if "" == slot["slot"] else entity.binary(slot["slot"])
    out = None
    err = None
    try:
        out = handle.bytes(None, ctrl) if "read" == slot["way"] else \\
            handle.put(CONTENT_BYTES, None, ctrl)
    except Exception as e:
        err = e
    if err is not None:
        sinks.extend(_forms("error", err))
    if out is not None:
        sinks.extend(_forms("result", out))
    sinks.extend(_forms("match", entity.match_get()))
    if ctrl.get("explain") is not None:
        sinks.extend(_forms("explain", ctrl["explain"]))
    if held is not None and held is not ctrl.get("explain"):
        sinks.extend(_forms("explain:held", held))
    sinks.extend(_forms("sdk", sdk))
    sinks.append(("sdk:vars", json.dumps(vars(sdk), default=repr)))
    return err


# A feature that raises from inside the pipeline, quoting the request it
# saw: an error make_error never handled. Its PreUnexpected variant raises
# where that hook fires: make_error, and the catch path before its cleaning.
class _ThrowFeature(${Name}BaseFeature):
    def __init__(self, response=True, unexpected=False):
        super().__init__()
        self.name = "throwhook"
        self.version = "0.0.1"
        self.active = True
        self._response = response
        self._unexpected = unexpected

    def init(self, ctx, options):
        pass

    def PreResponse(self, ctx):
        if self._response:
            raise RuntimeError("hook saw " + json.dumps(vars(ctx.spec), default=str))

    def PreUnexpected(self, ctx):
        if self._unexpected:
            raise RuntimeError("hook saw " + json.dumps(vars(ctx.spec), default=str))


# A stream that fails while the caller iterates it, quoting a credential.
class _StreamThrowFeature(${Name}BaseFeature):
    def __init__(self):
        super().__init__()
        self.name = "streamthrow"
        self.version = "0.0.1"
        self.active = True

    def init(self, ctx, options):
        pass

    def PreDone(self, ctx):
        def fail():
            raise RuntimeError("stream saw " + CANARY["credential"])
            yield
        ctx.result.stream = fail


# A stream that succeeds, so the pipeline's terminal step never runs.
class _StreamOkFeature(${Name}BaseFeature):
    def __init__(self):
        super().__init__()
        self.name = "streamok"
        self.version = "0.0.1"
        self.active = True

    def init(self, ctx, options):
        pass

    def PreDone(self, ctx):
        data = ctx.result.resdata
        items = data if isinstance(data, list) else ([] if data is None else [data])
        ctx.result.stream = lambda: iter(items)


def _drive(sdk, target, ctrl, sinks):
    # A caller may keep the record it passed rather than read ctrl["explain"].
    held = ctrl.get("explain")
    entity = getattr(sdk, target[0])()
    out = None
    err = None
    try:
        out = getattr(entity, target[1])(dict(target[2]), ctrl)
    except Exception as e:
        err = e
    if err is not None:
        sinks.extend(_forms("error", err))
    if out is not None:
        sinks.extend(_forms("result", out))
    # Raw, as a caller copying the match into another query reads it.
    sinks.extend(_forms("match", entity.match_get()))
    if ctrl.get("explain") is not None:
        sinks.extend(_forms("explain", ctrl["explain"]))
        # By itself too: a print of the record shows an object in it as an address.
        sinks.extend(_forms("explain.result", _plain(ctrl["explain"].get("result"))))
    if held is not None and held is not ctrl.get("explain"):
        sinks.extend(_forms("explain:held", held))
    return err


# Each text states the canary in a field that a cleaned structure masks by name.
ANSWERS = {
    "json": ("application/json",
             '{ "id":"i1", "access_token" : "' + FIELD + '", "size": 12345678901234567890 }'),
    "nested": ("application/json", json.dumps({"id": "i1", "note": json.dumps({"password": FIELD})})),
    "events": ("text/event-stream", 'data: {"token":"' + FIELD + '"}\\n\\ndata: {"id":"i1"}\\n'),
    "lines": ("application/json", '{"id":"i1"}\\n{"apikey":"' + FIELD + '"}\\n'),
    "cut": ("application/json", '{"id":"i1","access_token":"' + FIELD),
}


# An answer that holds the link wherever the point says one stands, in the
# record its response transform takes.
def _handed(target, point, status):
    record = {"id": "i1"}
    headers = {}
    for link in point["links"]:
        if link["url"].startswith("header:"):
            # Another URL than the record's, which its mask would hide.
            headers[link["url"][len("header:"):].lower()] = CAPABILITY.replace(CAP_HOST, "other.example.net")
        else:
            place(record, link["url"], CAPABILITY)
    body = [record] if "list" == target[1] else record
    at = re.match(r"\`body\\.(.+)\`\\Z", str((point.get("transform") or {}).get("res")))
    if at is not None:
        whole = {}
        place(whole, at[1], body)
        body = whole
    return _response(status, body, headers)


# The entity that a call resolves to is the caller's data, not a diagnostic.
def _diagnostic(sinks):
    return [(name, text) for name, text in sinks if not name.startswith("result:")]


class TestClean:

    def test_no_credential_leaves_the_sdk_in_any_form(self):
        target = _usable_op()
        if target is None:
            pytest.skip(NO_OP)

        sinks = []
        errors = {}
        explains = {}

        for sname, respond in SCENARIOS:
            for vname, make_ctrl in VARIANTS:
                sdk = _make_sdk(respond, sinks)
                ctrl = make_ctrl()
                err = _drive(sdk, target, ctrl, sinks)
                key = sname + "/" + vname
                if err is not None:
                    errors[key] = err
                if ctrl.get("explain") is not None:
                    explains[key] = ctrl["explain"]
                sinks.extend(_forms("sdk", sdk))
                sinks.append(("sdk:vars", json.dumps(vars(sdk), default=repr)))

        # A name given at run time replaces the declared one: the match
        # leaves out whichever name prepare_auth placed. A set of several
        # schemes takes no name.
        if len((set_of() or {}).get("scheme") or []) < 2:
            _drive(_make_sdk(SCENARIOS[0][1], sinks, auth={"name": "zzcred"}), target, {}, sinks)

        # A credential mistyped as a map is rejected by validation, whose
        # message quotes the value it rejected.
        for cleanblock in [{"clean": {"values": [CANARY["value"]]}}, {}] if KEYS else []:
            rejected = None
            try:
                ${Name}SDK(at_path(_offline(
                    dict(credential({"value": CANARY["credential"]}), **cleanblock))))
            except Exception as e:
                rejected = e
            assert rejected is not None, "a credential mistyped as a map should be rejected"
            sinks.extend(_forms("rejected", rejected))

        # An error a feature hook raises, quoting the request, skips make_error,
        # as does the explain record it interrupts. The variant raising only in
        # PreUnexpected reaches make_error's own firing through a 404.
        for respond, hook in [
                (SCENARIOS[0][1], _ThrowFeature()),
                (SCENARIOS[0][1], _ThrowFeature(unexpected=True)),
                (SCENARIOS[1][1], _ThrowFeature(response=False, unexpected=True))]:
            hooked = _make_sdk(respond, sinks, None, [hook])
            hookerr = _drive(hooked, target, {"explain": {}}, sinks)
            assert hookerr is not None, "the throwing hook should fail the operation"

        # Iterating a stream runs inside the same catch path as the operation,
        # and the explain record the caller passed is cleaned however it ends.
        for name, extra in [("stream", [_StreamThrowFeature()]),
                            ("stream-ok", [_StreamOkFeature()]), ("stream-plain", [])]:
            streamed = _make_sdk(SCENARIOS[0][1], sinks, None, extra)
            explain = {}
            streamerr = None
            try:
                for _item in getattr(streamed, target[0])().stream(
                        target[1], {"reqmatch": dict(target[2])}, {"ctrl": {"explain": explain}}):
                    pass
            except Exception as e:
                streamerr = e
            assert ("stream" == name) == (streamerr is not None), name + ": only the failing stream raises"
            if streamerr is not None:
                sinks.extend(_forms(name, streamerr))
            assert 0 < len(explain), name + ": the explain record was not filled"
            sinks.extend(_forms(name + ":explain", explain))

        # A registered value used as a property name is masked; names that
        # mask alike are kept apart.
        util = hooked.get_utility()
        rootctx = hooked.get_root_ctx()
        named = util.clean(rootctx, {CANARY["value"]: 1, CANARY["header"]: 2, "plain": 3})
        sinks.extend(_forms("named", named))
        assert named == {MASK: 1, MASK + "#1": 2, "plain": 3}, named
        err = RuntimeError("boom")
        setattr(err, CANARY["value"], "x")
        util.clean(rootctx, err)
        sinks.extend(_forms("named-error", err))
        assert CANARY["value"] not in vars(err) and vars(err).get(MASK) == "x", vars(err)

        # The generated config's own clean block is read beside the caller's,
        # and is not changed by it. In test mode, where a required option is not
        # asked for.
        cfgclean = {"keys": ["zzsens"], "values": [CANARY["config"]]}
        cfgctx = util.make_context({
            "utility": util,
            "config": {"options": at_path({"clean": cfgclean})},
            "options": at_path({"clean": {"values": [CANARY["value"]]}, "test": {"active": True}}),
        }, None)
        cfgctx.options = util.make_options(cfgctx)
        seeded = util.clean(cfgctx, "config " + CANARY["config"] + " caller " + CANARY["value"])
        sinks.append(("config-clean", seeded))
        assert seeded == "config " + MASK + " caller " + MASK, seeded
        bykey = util.clean(cfgctx, {"my_zzsens": "x", "other": "y"})
        assert bykey == {"my_zzsens": MASK, "other": "y"}, bykey
        assert cfgclean == {"keys": ["zzsens"], "values": [CANARY["config"]]}, cfgclean

        # With no clean option at all, the schema defaults still apply.
        bare = _construct({
            **credential(CANARY["credential"], CANARY["secret"]),
            "headers": {"X-Custom-Token": CANARY["header"]},
            "utility": {"fetcher": lambda ctx, url, fetchdef: SCENARIOS[1][1](url, fetchdef)},
        })
        assert _drive(bare, target, {"explain": {}}, sinks) is not None, "the 404 should fail"

        # A feature's name is not a field name: only the sensitive names
        # inside its settings register. Seeded records keyed by entity name and
        # id are not read, and nor are rbac's rules, keyed by entity and
        # operation names.
        featured = _construct({
            **credential(CANARY["credential"]),
            "feature": {
                "zzsecrets": {"active": False, "kind": "PLAINSETTING-q8w2e4r6"},
                "zzfeat": {"active": False, "apitoken": "FEATTOKEN-z9y8x7w6"},
                "rbac": {"active": False, "rules": {"zztoken.load": "PLAINRULE-k7j5h3g1"}},
                "test": {"active": False, "entity": {
                    "zztoken": {"ZZTOKEN01": {"note": "PLAINRECORD-t5r3e1w9"}}}},
            },
        })
        fclean = featured.get_utility().clean
        froot = featured.get_root_ctx()
        fplain = fclean(froot, "kind PLAINSETTING-q8w2e4r6")
        ftoken = fclean(froot, "token FEATTOKEN-z9y8x7w6")
        frecord = fclean(froot, "record PLAINRECORD-t5r3e1w9")
        frule = fclean(froot, "rule PLAINRULE-k7j5h3g1")

        # The clean registry holds every credential in plain form, and is no option.
        held = at_home(_construct(credential(CANARY["credential"])).options)
        optsjson = json.dumps(held, default=str)
        if KEYS:
            assert walk(held, KEYS[0]) == CANARY["credential"], optsjson
        assert _leaks(optsjson.replace(json.dumps(CANARY["credential"]), "", 1)) == [], \\
            "client.options carries a credential beyond the option the caller set: " + optsjson

        leaked = [(name, _leaks(text)) for name, text in sinks]
        leaked = [(name, found) for name, found in leaked if 0 < len(found)]

        _say("clean: swept " + str(len(sinks)) + " surface(s), " + str(len(leaked)) + " leak(s)")
        _say("clean: " + str(len(RECORDS)) + " other credential record(s) carried a canary" +
             ("" if 0 == len(RECORDS) else ": " + ", ".join(path_of(id) for id, _v in RECORDS)))

        assert len(leaked) == 0, "credential leaked through: " + "; ".join(
            name + " [" + ", ".join(found) + "]" for name, found in leaked)

        # The positive half: the slot the credential travelled in is masked,
        # and an unregistered token in a response header is masked by name.
        notfound = errors.get("notfound/throw")
        assert notfound is not None, "the 404 scenario must raise"
        assert notfound.status == 404
        spec = notfound.spec or {}
        if not AUTH["suppressed"] and not SIGNS:
            if "query" == AUTH["where"]:
                assert _header(spec.get("query"), AUTH["name"]) == MASK
            elif "cookie" == AUTH["where"]:
                cookie = str(_header(spec.get("headers"), "cookie"))
                assert MASK in cookie, "cookie: " + cookie
            else:
                cred = str(_header(spec.get("headers"), AUTH["name"]))
                assert cred.endswith(MASK), AUTH["name"] + ": " + cred
        assert _header(spec.get("headers"), "x-custom-token") == MASK

        coded = errors.get("coded/throw")
        assert coded is not None and coded.code == "denied_" + MASK, repr(coded)

        if has_feature("retry"):
            retried = _make_sdk(SCENARIOS[3][1], [])
            _drive(retried, target, {}, [])
            kept = retried._retry["retries"][0]["error"]
            assert "?key=" + MASK in kept, "the retry record reads: " + kept

        assert fplain == "kind PLAINSETTING-q8w2e4r6", fplain
        assert ftoken == "token " + MASK, ftoken
        assert frecord == "record PLAINRECORD-t5r3e1w9", frecord
        assert frule == "rule PLAINRULE-k7j5h3g1", frule

        explained = explains.get("ok/explain") or {}
        assert explained.get("result") is not None, "the explain record should carry the result"
        assert _header(explained["result"].get("headers"), "x-session-token") == MASK

    def test_the_sweep_can_see_a_leak_with_clean_switched_off(self):
        target = _usable_op()
        if target is None:
            pytest.skip(NO_OP)

        sinks = []
        sdk = _make_sdk(SCENARIOS[1][1], sinks, {"active": False})
        err = _drive(sdk, target, {}, sinks)
        assert err is not None

        # Explaining a failure must not cost it its error.
        explained = _drive(_make_sdk(SCENARIOS[1][1], [], {"active": False}), target, {"explain": {}}, [])
        assert str(explained) == str(err), "with clean off, explain lost the error: " + str(explained)

        leaked = [name for name, text in sinks if 0 < len(_leaks(text))]
        assert 0 < len(leaked), "with clean off, nothing showed the canary: the sweep is blind"

        if not AUTH["suppressed"] and not SIGNS:
            text = json.dumps(_plain(err.spec), default=str)
            # Of two schemes that share a name, only the later one's value goes out.
            given = [CANARY["credential"], CANARY["secret"], *[v for _id, v in RECORDS],
                     _b64(CANARY["credential"] + ":" + CANARY["secret"])]
            assert any(v in text for v in given), \\
                "the raw spec should carry the credential when clean is off"

    def test_no_body_of_bytes_leaves_the_sdk_in_any_form(self):
        found = _binary_op()
        if found is None:
            _skip_body()
        target, media = found

        sinks = []
        sent = {}
        errors = {}
        explains = {}
        logged = {}

        for carrier, make in CARRIERS.items():
            for sname, respond in SCENARIOS[:4]:
                for vname, make_ctrl in VARIANTS:
                    key = carrier + "/" + sname + "/" + vname

                    # The transport is where the bytes are meant to arrive, whole.
                    def seen(url, fetchdef, key=key, respond=respond):
                        sent[key] = fetchdef.get("body")
                        return respond(url, fetchdef)

                    capture = _DataCapture(sinks)
                    sdk = _make_sdk(seen, sinks, None, [capture])
                    ctrl = make_ctrl()
                    err = _drive(sdk, _with_body(target, make()), ctrl, sinks)
                    if err is not None:
                        errors[key] = err
                    if ctrl.get("explain") is not None:
                        explains[key] = ctrl["explain"]
                    logged[key] = capture.seen.get("PreRequest")
                    sinks.extend(_forms("sdk", sdk))

        # Beside the operation: a sensitive name still masks, bytes a caller's
        # own object holds are described, and a file object stays unread.
        probe = _construct(credential(CANARY["credential"]))
        util = probe.get_utility()

        def sending(body):
            return util.make_context(
                {"point": {"body": body}, "reqdata": {"$body": CONTENT}}, probe.get_root_ctx())

        binary = {"kind": "raw", "binary": True, "media": media}
        unread = io.BytesIO(CONTENT_BYTES)
        ruled = util.clean(sending(binary), {
            "note": CONTENT,
            "apitoken": bytearray(CONTENT_BYTES),
            "held": _Holder("l1", bytearray(CONTENT_BYTES), unread),
        })
        sinks.extend(_forms("rules", ruled))

        leaked = [(name, _content_leaks(text)) for name, text in sinks]
        leaked = [(name, found) for name, found in leaked if 0 < len(found)]

        _say("clean: content swept " + str(len(sinks)) + " surface(s), " + str(len(leaked)) + " leak(s)")

        assert len(leaked) == 0, "a body of bytes leaked through: " + "; ".join(
            name + " [" + ", ".join(found) + "]" for name, found in leaked)

        # The request itself is untouched: what the transport was handed is the body.
        for carrier in CARRIERS:
            body = sent.get(carrier + "/notfound/throw")
            assert body is not None, carrier + ": the transport was not handed a body"
            text = body if isinstance(body, str) else bytes(body).decode("ascii")
            assert text == CONTENT, carrier + ": the transport was handed something else"

        # The positive half: where the body was, what describes it now is. A
        # file object is read before the first attempt, so the spec holds what
        # was read; the body is lifted out of the request data before any
        # hook sees it.
        desc = {"binary$": "bytes", "size": len(CONTENT_BYTES)}
        if isinstance(media, str):
            desc["type"] = media
        for carrier in CARRIERS:
            failed = errors.get(carrier + "/notfound/throw")
            assert failed is not None, carrier + ": the 404 scenario must raise"
            assert (failed.spec or {}).get("body") == desc, \\
                carrier + ": the raised spec: " + repr(failed.spec)
            explained = (explains.get(carrier + "/ok/explain") or {}).get("spec") or {}
            assert explained.get("body") == desc, carrier + ": the explain record: " + repr(explained)
            data = logged.get(carrier + "/notfound/throw")
            assert isinstance(data, dict), carrier + ": the request data was not captured"
            assert "$body" not in data, carrier + ": the request data still holds the body: " + \
                repr(data)

        assert ruled == {
            "note": desc,
            "apitoken": MASK,
            "held": {
                "label": "l1",
                "image": {"binary$": "bytes", "size": len(CONTENT_BYTES)},
                "source": {"binary$": "stream"},
            },
        }, ruled
        assert 0 == unread.tell(), "a file object was read to be described"

        # A raw body the model does not mark binary is text, and stays data;
        # so does a string cleaned on its own.
        texted = util.clean(sending({"kind": "raw", "media": "text/plain"}), {"note": CONTENT})
        assert texted == {"note": CONTENT}, texted
        assert util.clean(sending(binary), CONTENT) == CONTENT

    def test_the_sweep_can_see_a_body_with_clean_switched_off(self):
        found = _binary_op()
        if found is None:
            _skip_body()
        target = found[0]

        for carrier, make in CARRIERS.items():
            # A memoryview prints as its address: no surface shows its bytes.
            if "memoryview" == carrier:
                continue
            sinks = []
            sdk = _make_sdk(SCENARIOS[1][1], sinks, {"active": False})
            err = _drive(sdk, _with_body(target, make()), {}, sinks)
            assert err is not None, carrier + ": the 404 scenario must raise"
            leaked = [name for name, text in sinks if 0 < len(_content_leaks(text))]
            assert 0 < len(leaked), \\
                carrier + ": with clean off, nothing showed the bytes: the sweep is blind"

    def test_no_response_of_bytes_leaves_the_sdk_in_any_form(self):
        target = _usable_op(True)
        if target is None:
            pytest.skip(NO_ANSWER)

        sinks = []
        errors = {}

        for status in [200, 404, 500]:
            for vname, make_ctrl in VARIANTS:
                def respond(url, fetchdef, status=status):
                    return _text_response(status, "audio/wav"), None

                sdk = _make_sdk(respond, sinks)
                err = _drive(sdk, target, make_ctrl(), sinks)
                if err is not None:
                    errors[str(status) + "/" + vname] = err
                sinks.extend(_forms("sdk", sdk))

        leaked = [(name, _content_leaks(text, RESPONSE)) for name, text in sinks]
        leaked = [(name, found) for name, found in leaked if 0 < len(found)]

        _say("clean: response swept " + str(len(sinks)) + " surface(s), " + str(len(leaked)) + " leak(s)")

        assert len(leaked) == 0, "a response of bytes leaked through: " + "; ".join(
            name + " [" + ", ".join(found) + "]" for name, found in leaked)

        # The failure still names what it could not read.
        failed = errors.get("200/throw")
        assert failed is not None, "a response of bytes must fail the operation"
        assert failed.code == "response_content_type", repr(failed)
        assert "audio/wav" in str(failed), "the error does not name the type: " + str(failed)

    def test_the_sweep_can_see_a_response(self):
        target = _usable_op(True)
        if target is None:
            pytest.skip(NO_ANSWER)

        # Clean off leaves the response an object, printed as its address, so
        # the sight is proved by a response of text, which clean leaves as it is.
        sinks = []
        sdk = _make_sdk(lambda url, fetchdef: (_text_response(200, "text/plain"), None), sinks)
        err = _drive(sdk, target, {}, sinks)
        assert err is not None, "a response that is not JSON must fail the operation"
        leaked = [name for name, text in sinks if 0 < len(_content_leaks(text, RESPONSE))]
        assert 0 < len(leaked), "a response of text showed nowhere: the sweep is blind"

    def test_no_field_of_an_answer_leaves_the_sdk_in_its_text(self):
        target = _usable_op(True)
        if target is None:
            pytest.skip(NO_ANSWER)

        sinks = []
        texts = {}

        for name, answer in ANSWERS.items():
            for status in [200, 404]:
                for _vname, make_ctrl in VARIANTS:
                    def respond(url, fetchdef, status=status, answer=answer):
                        return _text_response(status, *answer), None

                    ctrl = make_ctrl()
                    _drive(_make_sdk(respond, sinks), target, ctrl, sinks)
                    result = (ctrl.get("explain") or {}).get("result")
                    if result is not None:
                        texts[name + "/" + str(status)] = _plain(result).get("text")

        left = _diagnostic(sinks)
        leaked = [(name, _content_leaks(text, FIELD)) for name, text in left]
        leaked = [(name, found) for name, found in leaked if 0 < len(found)]

        _say("clean: answer swept " + str(len(left)) + " surface(s), " + str(len(leaked)) + " leak(s)")

        assert len(leaked) == 0, "a field of an answer leaked through: " + "; ".join(
            name + " [" + ", ".join(found) + "]" for name, found in leaked)

        # The rest of the text is kept as the server wrote it.
        for status in [200, 404]:
            assert texts["json/" + str(status)] == ANSWERS["json"][1].replace(FIELD, MASK)

    def test_the_sweep_can_see_a_field_with_clean_switched_off(self):
        target = _usable_op(True)
        if target is None:
            pytest.skip(NO_ANSWER)

        for name, answer in ANSWERS.items():
            sinks = []
            sdk = _make_sdk(lambda url, fetchdef: (_text_response(404, *answer), None), sinks,
                            {"active": False})
            _drive(sdk, target, {"explain": {}}, sinks)
            assert any(0 < len(_content_leaks(text, FIELD)) for _name, text in sinks), \\
                name + ": with clean off, nothing showed the field: the sweep is blind"

    def test_no_link_to_a_file_leaves_the_sdk_in_any_form(self):
        found = _link_op()
        if found is None:
            _say("clean: link skipped, no answer of this SDK hands out a link to a file",
                 "clean: link swept 0 surface(s), 0 leak(s)")
            pytest.skip(NO_LINK)
        target, point = found

        sinks = []
        kept = 0

        for status in [200, 404]:
            for _vname, make_ctrl in VARIANTS:
                sdk = _make_sdk(lambda url, fetchdef: (_handed(target, point, status), None), sinks)
                _drive(sdk, target, make_ctrl(), sinks)
                sinks.extend(_forms("sdk", sdk))
                kept += _kept(sdk)

        left = _diagnostic(sinks)
        leaked = [(name, _capability_leaks(text)) for name, text in left]
        leaked = [(name, forms) for name, forms in leaked if 0 < len(forms)]

        _say("clean: link swept " + str(len(left)) + " surface(s), " + str(len(leaked)) + " leak(s)")

        assert len(leaked) == 0, "a link to a file leaked through: " + "; ".join(
            name + " [" + ", ".join(forms) + "]" for name, forms in leaked)
        assert 0 == kept, "a client kept what a link holds after its call"

    def test_the_sweep_can_see_a_link_with_clean_switched_off(self):
        found = _link_op()
        if found is None:
            pytest.skip(NO_LINK)
        target, point = found

        sinks = []
        sdk = _make_sdk(lambda url, fetchdef: (_handed(target, point, 200), None), sinks,
                        {"active": False})
        _drive(sdk, target, {"explain": {}}, sinks)
        assert any(0 < len(_capability_leaks(text)) for _name, text in _diagnostic(sinks)), \\
            "with clean off, nothing showed the link: the sweep is blind"

    def test_no_capability_url_leaves_the_sdk_in_any_form(self):
        slots = _binary_slots()
        if 0 == len(slots):
            _say("clean: capability skipped, this SDK declares no binary slot",
                 "clean: capability swept 0 surface(s), 0 leak(s)")
            pytest.skip(NO_SLOT)

        sinks = []
        hops = []
        errors = {}
        seen = []
        kept = 0

        for slot in slots:
            # A write follows to another origin only where its host is listed.
            for listed in ([True, False] if "write" == slot["way"] else [False]):
                for fname, far in FAR:
                    for vname, make_ctrl in VARIANTS:
                        key = slot["way"] + "/" + slot["slot"] + "/" + \\
                            ("listed" if listed else "unlisted") + "/" + fname + "/" + vname
                        with _scripted(far, slot, hops):
                            sdk = _capability_sdk(sinks, listed, None, [_PlainFeature(seen)])
                            err = _transfer(sdk, slot, make_ctrl(), sinks)
                            kept += _kept(sdk)
                        if err is not None:
                            errors[key] = err

        leaked = [(name, _capability_leaks(text)) for name, text in sinks]
        leaked = [(name, found) for name, found in leaked if 0 < len(found)]

        _say("clean: capability swept " + str(len(sinks)) + " surface(s), " + str(len(leaked)) + " leak(s)")

        assert len(leaked) == 0, "a capability URL leaked through: " + "; ".join(
            name + " [" + ", ".join(found) + "]" for name, found in leaked)

        # The URL is a secret of its call: the client keeps none of it, and the
        # plain words beside its signature stay readable.
        hid = [text for text in seen if " ".join(PLAIN) != text]
        _say("clean: capability left " + str(kept) + " value(s) with the client, hid plain words in " +
             str(len(hid)) + " call(s)")
        assert 0 == kept, "a client kept what a capability URL holds after its call"
        assert 0 < len(seen), "no call was asked what it hides"
        assert 0 == len(hid), "a call hides plain words: " + hid[0]

        # The positive half: the redirect was followed, and what was refused says so.
        assert CAPABILITY in hops, "no transfer reached the other origin: the sweep followed nothing"
        for slot in [s for s in slots if "write" == s["way"]]:
            refused = errors.get("write/" + slot["slot"] + "/unlisted/ok/throw")
            assert "binary_redirect_refused" == getattr(refused, "code", None), \\
                "an unlisted write must refuse the redirect: " + repr(refused)

    def test_the_sweep_can_see_a_capability_url_with_clean_switched_off(self):
        slots = _binary_slots()
        if 0 == len(slots):
            pytest.skip(NO_SLOT)

        sinks = []
        slot = slots[0]
        with _scripted(_far_transport, slot, []):
            err = _transfer(_capability_sdk(sinks, True, {"active": False}), slot, {"explain": {}}, sinks)
        assert err is not None, "a transport failure at the other origin must fail the transfer"
        leaked = [name for name, text in sinks if 0 < len(_capability_leaks(text))]
        assert 0 < len(leaked), "with clean off, nothing showed the capability URL: the sweep is blind"
`
}


export {
  TestClean
}
