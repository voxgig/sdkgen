# ProjectName SDK: what the runners of the binary feature's shared cases share
#
# A case is a conversation: calls, and for each the requests that it sends, with their
# answers. Every word of it is data, in .sdk/test/test.json.

import io
import json
import os
import time
from typing import Callable, NamedTuple

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.schema import OPTION

from test.feature.binary.binary_support import (
    BASIC, CANARY, CONFIG, SECRETS, credentialed, featured, has, in_time, kept, quoted, read_all, recorded,
    signature,
)
from test.feature.binary.corpus_case import ABSENT, bytes_of, differs, misses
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

ORIGIN = {
    "api": "https://api.example.test", "far": "https://files.example.test", "other": "https://other.example.test",
}

TRANSPORT_HEADERS = ("accept", "accept-encoding", "connection", "content-length", "host", "user-agent")

# The client's own secrets.
COOKIE = "sid-w5Nc8Jd2"
OWN = [SECRETS[0], SECRETS[1], BASIC, COOKIE]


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
    status = said.get("status") or 200
    leg = (fetchdef.get("transfer") or {}).get("leg") is True
    held = {"body": io.BytesIO(body)} if leg else _read(body.decode("utf-8", errors="replace"))
    return {"status": status, "statusText": "", "headers": dict(said.get("headers") or {}), "url": url, **held}, None


# An answer as the SDK's own transport hands it on: its text, and what that is as JSON.
def _read(text):
    try:
        value, unreadable = json.loads(text) if text else None, False
    except ValueError:
        value, unreadable = None, True
    return {"body": text, "json": lambda: value, "unreadable": unreadable}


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
