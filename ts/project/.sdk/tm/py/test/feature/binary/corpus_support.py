# ProjectName SDK: what the runners of the binary feature's shared cases share
#
# A case is a conversation: calls, and for each the requests that it sends, with their
# answers. Every word of it is data, in .sdk/test/test.json.

import email.utils
import io
import json
import math
import os
import re
import time
from datetime import datetime, timezone
from typing import Callable, NamedTuple

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.schema import OPTION

from test.feature.binary.binary_support import (
    BASIC, CANARY, CONFIG, SECRETS, credentialed, featured, has, in_time, kept, quoted, read_all, recorded,
    signature,
)
from test.runner import filled, translated, turned_on


# What one kind of case says for itself.
class Kind(NamedTuple):
    # The entity that a new client's calls are made on, and what a mock holds in test mode.
    begin: Callable
    mocked: Callable
    # Makes a step's call. The token that this leaves, and how its outcome differs.
    call: Callable
    token: Callable
    outcome: Callable
    # Holds a request against the one expected, and says whether it leaves the API's origin.
    check: Callable
    reply: Callable


class Got(NamedTuple):
    url: str
    method: str
    headers: dict
    body: bytes


class World:
    def __init__(self, kase, kind, **more):
        self.kase, self.kind = kase, kind
        self.client = self.ent = self.token = None
        # What of the client's own the API was sent first, as it is then to be each time.
        self.own = None
        # A client of this case holds no credential.
        self.open = False
        # What a step has yet to send, and the number of the step and of its request.
        self.wire, self.at = [], [0, 0]
        self.lines, self.found = [], []
        vars(self).update(more)


def _cases():
    path = os.path.join(os.path.dirname(__file__), "..", "..", "../SDKREL/.sdk/test/test.json")
    try:
        with open(path, encoding="utf-8") as f:
            return (json.load(f).get("feature") or {}).get("binary") or {}
    except OSError:
        return {}


CASES = _cases()

# A value that a case does not state, where None is one that it states as null.
ABSENT = object()

ORIGIN = {
    "api": "https://api.example.test", "far": "https://files.example.test", "other": "https://other.example.test",
}

TRANSPORT_HEADERS = ("accept", "accept-encoding", "connection", "content-length", "host", "user-agent")

# The client's own secrets.
COOKIE = "sid-w5Nc8Jd2"
OWN = [SECRETS[0], SECRETS[1], BASIC, COOKIE]

BLOCK = bytes((i * 7 + (i >> 8)) & 255 for i in range(65536))


def _plain_time(at):
    return datetime.fromtimestamp(at, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")


TIME_AS = {
    "iso": lambda at: _plain_time(at) + ".000Z",
    "seconds": lambda at: at,
    "millis": lambda at: at * 1000,
    "local": _plain_time,
    "offset": lambda at: _plain_time(at + 7200) + "+02:00",
    "http": lambda at: email.utils.formatdate(at, usegmt=True),
}


# A case with each word replaced, as `#SIG1` by the signature of the first link, and
# `{ in: 60 }` by a time so many seconds from `now`.
def filled_in(node, now, word_of):
    if isinstance(node, str):
        def worded(m):
            word = signature(int(m[2] or 0)) if "SIG" == m[1] else word_of(m[1], int(m[2] or 0))
            return m[0] if word is None else word
        return re.sub(r"#([A-Z]+)([0-9]?)", worded, node)
    if isinstance(node, list):
        return [filled_in(one, now, word_of) for one in node]
    if not isinstance(node, dict):
        return node
    if node.get("in") is not None:
        return TIME_AS[node.get("as") or "iso"](now + node["in"])
    return {filled_in(name, now, word_of): filled_in(value, now, word_of) for name, value in node.items()}


# Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
# `from` where and how many, else to the file's end.
def bytes_of(world, body):
    if body is None or isinstance(body, str):
        return (body or "").encode()
    if "json" in body:
        return (" " * (body.get("pad") or 0) + json.dumps(body["json"])).encode()
    start = body.get("from") or 0
    end = world.kase["file"]["size"] if body.get("size") is None else start + body["size"]
    return (BLOCK * math.ceil(end / len(BLOCK)))[start:end]


# How a value differs from what a case says of it, if anything: a map names only
# what the case is about, null is nothing, and `#ANY` is anything else.
def differs(got, want, at):
    if want is ABSENT:
        return []
    if isinstance(want, (dict, list)):
        named = want.items() if isinstance(want, dict) else enumerate(want)
        return [what for name, one in named for what in differs(_member(got, name), one, at + "." + str(name))]
    same = got is not None if "#ANY" == want else got == want and isinstance(got, bool) == isinstance(want, bool)
    return [] if same else [at + " is " + json.dumps(got, default=str) + ", not " + json.dumps(want)]


def _member(node, name):
    if isinstance(node, list):
        return node[name] if isinstance(name, int) and name < len(node) else None
    return node.get(name) if isinstance(node, dict) else getattr(node, str(name), None)


# A token with what a step states in place of its own, where null takes a member out.
def changed(token, given):
    return {name: value for name, value in {**(token or {}), **given}.items() if value is not None} \
        if isinstance(given, dict) else given


# The words that a text does not have in their order, and those it is to lack.
def misses(text, want, at):
    start, lost = 0, []
    for word in want.get("has") or []:
        found = text.find(word, start)
        start = max(start, found + len(word))
        if found < 0:
            lost.append(word)
    return [at + " lacks " + word for word in lost] + \
        [at + " has " + word for word in want.get("lacks") or [] if word in text]


def note(world, kind, what):
    world.found.append(kind + ": step " + str(world.at[0]) + " request " + str(world.at[1]) + ": " + what)


# The answer of an endpoint that has this for its record, where the model takes it from.
def answered(point, record, headers=None):
    return {"headers": {"content-type": "application/json", **(headers or {})},
            "body": {"json": recorded(point, record)}}


# Holds what a request carries against the case. A bare one has nothing of the client's,
# and no header that neither the case names nor a transport adds.
def _check_carried(world, want, got, bare):
    def wrong(whats, kind="wire"):
        for what in whats:
            note(world, kind, what)
    wrong(differs(got.headers, want.get("headers", ABSENT), "its header"))
    length = str(len(got.body))
    wrong(differs(got.headers.get("content-length", length), length, "its length"))
    text = "\n".join([got.url, json.dumps(got.headers), got.body.decode("latin-1")])
    wrong(misses(text, want, "it"))
    if not bare:
        own = ",".join(secret for secret in [CANARY, *OWN] if secret in text)
        world.own = own if world.own is None else world.own
        wrong(differs(got.headers, {"x-canary": CANARY}, "its header"))
        return wrong(differs(own, world.own, "what it has of the client"))
    named = [*TRANSPORT_HEADERS, *(want.get("headers") or {})]
    wrong(["it has a header that no one stated: " + name for name in got.headers if name not in named], "bare")
    return wrong(misses(text, {"lacks": [*OWN, CANARY]}, "it"), "bare")


# A fault of the runner's own, which an SDK would take for a lost request.
def _sure(world, run):
    try:
        return run()
    except Exception as err:
        note(world, "wire", "the runner failed: " + repr(err))
        raise


# The transport of a case: holds each request against the next one expected, and answers it.
def _answer(world, url, fetchdef):
    world.at[1] += 1
    at = list(world.at)
    one = world.wire.pop(0) if world.wire else {}
    want, res = one.get("req"), one.get("res") or {}
    headers = {str(name).lower(): str(value) for name, value in (fetchdef.get("headers") or {}).items()}
    got = Got(url, str(fetchdef.get("method") or "GET").upper(), headers, read_all(fetchdef.get("body")))
    if "bare" == world.kase.get("control"):
        headers["x-added"] = CANARY
    if want is None:
        note(world, "wire", "it is one more than the case has: " + got.method + " " + got.url)
        return None, "the case answers no such request"
    _sure(world, lambda: _check_carried(world, want, got, world.kind.check(world, want, got)))
    if res.get("delay") is not None:
        time.sleep(res["delay"] / 1000)
        # A late answer comes to no call that has been given up on.
        if at != world.at:
            return None, "the call has been given up on"
    if res.get("lost") is True:
        return None, "the connection was lost"
    said = _sure(world, lambda: world.kind.reply(world, {"req": want, "res": res}, got))
    body = bytes_of(world, said.get("body"))
    text = body.decode("utf-8", errors="replace")
    status = said.get("status") or 200
    leg = (fetchdef.get("transfer") or {}).get("leg") is True
    held = {"body": io.BytesIO(body)} if leg else {"body": text, "json": lambda: json.loads(text) if text else None}
    return {"status": status, "statusText": "", "headers": dict(said.get("headers") or {}), "url": url, **held}, None


def _open_client(world, how):
    kase, how = world.kase, how if isinstance(how, dict) else {}
    line = lambda *said: world.lines.append(json.dumps(said, default=str))
    feature = [world.kind.mocked(world, one) if "test" == one["name"] else one
               for one in how.get("feature") or kase.get("feature") or []]
    if featured("log"):
        feature.append({"name": "log", "active": True, "logger": dict.fromkeys(
            ("trace", "debug", "info", "warn", "error", "fatal"), line)})
    # What the project starts for every client would add to the requests of a case.
    started = [name for name in CONFIG.get("feature") or {}
               if turned_on({}, name) and name not in [one["name"] for one in feature]]
    headers = {"x-canary": CANARY, "cookie": "sid=" + COOKIE}
    world.client = ProjectNameSDK(filled(translated({
        "base": kase["origin"]["api"], "path": {"prefix": "", "suffix": ""},
        "system": {"fetch": lambda url, fetchdef: _answer(world, url, fetchdef)},
        **({"headers": headers} if world.open else credentialed({"headers": headers})),
        **(how.get("options") or kase.get("options") or {}),
        "feature": [*feature, *({"name": name, "active": False} for name in started)],
    })))
    world.kind.begin(world)


def _run_step(world, step):
    world.at = [world.at[0] + 1, 0]
    world.wire = list(step.get("wire") or [])
    if world.client is None or step.get("client") is not None:
        _open_client(world, step.get("client"))
    explain = {}
    ctrl = {"explain": explain, **(step.get("ctrl") or {})}
    began = time.monotonic()
    got = err = None
    try:
        got = in_time(lambda: world.kind.call(world, step, ctrl))
    except Exception as raised:
        err = raised
    took = round((time.monotonic() - began) * 1000)
    out = step.get("out") or {}
    want = out.get("err")
    token = world.kind.token(world)
    world.token = world.token if token is None else token
    if world.wire:
        note(world, "wire", str(len(world.wire)) + " more were to follow")
    for what in [
        *(["it took no more than " + str(took) + " ms"] if took < (out.get("took") or 0) else []),
        *(["the call was to fail"] if want is not None and err is None else []),
        *(["the call failed: " + str(getattr(err, "code", None)) + " " + str(err)]
          if want is None and err is not None else []),
        *differs(err, {name: want[name] for name in ("code", "status") if name in (want or {})}, "the error"),
        *misses(str(err), want or {}, "the message " + str(err)),
        *(what for name, one in (out.get("kept") or {}).items()
          for what in differs(getattr(world.client, "_" + name, None), one, name)),
        *world.kind.outcome(world, out, got, token),
    ]:
        note(world, "out", what)

    # A token's own URL is all that shows a link, by what each signature begins with.
    lacks = [*OWN, signature(""), *(world.kase.get("secret") or [])]
    shown = {"error": "" if err is None else quoted(err), "explain": json.dumps(explain, default=str),
             "log": "\n".join(world.lines), "token": json.dumps({**(token or {}), "url": ""}),
             "feature": kept(world.client)}
    for name, text in shown.items():
        for what in misses(text, {"lacks": lacks}, "its " + name):
            note(world, "secret", what)


# Runs the steps of a case. What is wrong with it: a control must have a finding of
# its own, and no other case has any.
def run_steps(world):
    for step in world.kase["steps"]:
        _run_step(world, step)
    control = world.kase.get("control")
    other = [what for what in world.found if not what.startswith(str(control) + ": ")]
    return other if control is None or len(other) < len(world.found) else \
        ["the check that it is a control of found nothing"]


# The first plugin, feature or option of a case that this SDK does not have.
def lacks_of(kase, plugins):
    clients = [kase, *(step["client"] for step in kase["steps"] if isinstance(step.get("client"), dict))]
    features = [one["name"] for how in clients for one in how.get("feature") or []]
    ids = [id for how in clients for id in how.get("options") or {}]
    return next((name for name in [*plugins, *(kase.get("plugin") or [])] if not has(name)), None) or \
        next((name for name in features if not featured(name)), None) or \
        next((id for id in ids if (OPTION.get(id) or {}).get("retired") is not None), None)


# Runs each case of a section that this SDK can drive, and says how many that were.
def run_section(name, missing, run_case):
    section = "feature.binary." + name
    if CASES.get(name) is None:
        pytest.skip(section + ": no such section in this project's corpus")
    cases = CASES[name].get("set") or []
    assert 0 < len(cases), "corpus section " + section + " holds ZERO cases"
    failed, ran = [], 0
    for kase in cases:
        lacking = missing(kase)
        if lacking is not None:
            print('skip "' + kase["name"] + '": needs ' + lacking + ", which this SDK does not have")
            continue
        ran += 1
        try:
            found = run_case(kase)
        except Exception as err:
            found = ["threw: " + quoted(err)]
        failed.extend(kase["name"] + ": " + what for what in found)
    print("\n" + section + ": ran " + str(ran) + " of " + str(len(cases)) + " case(s)")
    assert [] == failed, section + ": " + str(len(failed)) + " finding(s)\n" + "\n".join(failed)
    if 0 == ran:
        pytest.skip(section + ": inert (this SDK can drive none of its cases)")
