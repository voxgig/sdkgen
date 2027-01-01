# ProjectName SDK: what the suites of the binary feature share
#
# The slots come from the client's own config, so no suite names an entity.

import base64
import hashlib
import json
import os
import re
import threading
import traceback
from contextlib import contextmanager

from projectname_sdk import ProjectNameSDK
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs

from test.runner import at_home, at_path, credential, place


PROBE = ProjectNameSDK(at_path({"base": "http://127.0.0.1:1", "auth": {"active": False}}))
CONFIG = PROBE.get_root_ctx().config
# The plugins this SDK was generated with, as the active feature holds them.
PLUGINS = sorted(p for p in ProjectNameSDK(at_path({
    "base": "http://127.0.0.1:1", "auth": {"active": False}, "feature": {"binary": {"active": True}},
}))._binary._plugins if p is not None)


# pytest's progress dots share stdout, so a suite line starts a line of its own.
def say(*lines):
    print("\n" + "\n".join(lines))


# A block that needs what this SDK lacks is left out, and says so once, with
# its counted line at zero.
def lacking(block, why):
    if why:
        at = "binary: " + ("" if "" == block else block + " ")
        say(at + "skipped, " + why, at + "ran 0 case(s), 0 failed")
    return why


def has(plugin):
    return plugin in PLUGINS


def featured(name):
    return name in (CONFIG.get("feature") or {})


def accessors(client):
    out = {}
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
        if callable(getname) and getname() in (CONFIG.get("entity") or {}):
            out[getname()] = attr
    return out


# What a call on the point needs: its path parameters, and the fields its
# selector requires.
def params(point):
    out = {}
    for part in point.get("parts") or []:
        m = re.fullmatch(r"\{(.+)\}", str(part))
        if m is not None:
            out[m.group(1)] = "p1"
    for param in (point.get("args") or {}).get("params") or []:
        if isinstance(param, dict) and isinstance(param.get("name"), str):
            out[param["name"]] = "p1"
    for key in (point.get("select") or {}).get("exist") or []:
        out[key] = "p1"
    return out


# The arguments of an operation's call on the point, beside the extra given.
def call_args(point, extra=None):
    name = action(point)
    return dict(params(point), **({} if name is None else {"$action": name}), **(extra or {}))


def action(point):
    return (point.get("select") or {}).get("$action")


def points(ops, opname):
    return [p for p in (ops.get(opname) or {}).get("points") or [] if p.get("active") is not False]


def raw_binary(side):
    return "raw" == (side or {}).get("kind") and (side or {}).get("binary") is True


# Headers that state a transfer's length, range or condition.
TRANSFER_HEADERS = ("accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range")


# Headers that the client, a transfer, or a feature that is on, sends by itself.
SET_HEADERS = (*TRANSFER_HEADERS, "accept", "content-digest", "content-type", "cookie",
               "idempotency-key", "repr-digest", "traceparent", "user-agent", "x-client-id",
               "x-request-id", "x-span-id", "x-trace-id",
               *(name.lower() for name in (CONFIG.get("options") or {}).get("headers") or {}))


def declared(point, kind):
    return [arg for arg in (point.get("args") or {}).get(kind) or [] if isinstance(arg, dict)]


# The listener finds a file by its route, to which a project may add a prefix.
def client_of(base, opts=None, sdkopts=None, feature=None):
    plain = {"auth": {"active": False}, "path": {"prefix": "", "suffix": ""}}
    return ProjectNameSDK(at_path(dict({**plain, **(sdkopts or {})}, base=base,
                                       feature={"binary": dict(opts or {}, active=True), **(feature or {})})))


# What a slot's entity holds: what the endpoint requires, less each transfer header, and
# less any other header sent by itself where the endpoint is its operation's only one.
def held(slot):
    out = params(slot["point"])
    lone = 1 == len(points(CONFIG["entity"][slot["entity"]]["op"], slot["op"]))
    for arg in declared(slot["point"], "header"):
        if str(arg.get("orig") or arg["name"]).lower() in (SET_HEADERS if lone else TRANSFER_HEADERS):
            out.pop(arg["name"], None)
    return out


def arm(ent, slot):
    ent.data_set(held(slot))
    ent.match_set(held(slot))


def handle(sdk, slot):
    ent = getattr(sdk, slot["accessor"])()
    arm(ent, slot)
    return ent, (ent.binary() if "" == slot["slot"] else ent.binary(slot["slot"]))


def refused(fn, code=None):
    try:
        fn()
    except Exception as err:
        if code is not None:
            assert code == getattr(err, "code", None), (code, getattr(err, "code", None), str(err))
        return err
    raise AssertionError("expected a refusal")


# Runs a call on a thread of its own, so one that never returns fails its case.
def in_time(call):
    out = []

    def run():
        try:
            out.append((call(), None))
        except BaseException as err:
            out.append((None, err))

    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    thread.join(20)
    assert out, "the call did not return"
    if out[0][1] is not None:
        raise out[0][1]
    return out[0][0]


def settle(until):
    for _ in range(200):
        if until():
            return
        threading.Event().wait(0.005)


# A body that gives its pieces a read at a time and counts each time it is
# let go. A piece that is an exception is raised; a function is called.
class Let:
    def __init__(self, *pieces):
        self.pieces, self.released = list(pieces), 0

    def read(self, _size=-1):
        if not self.pieces:
            return b""
        piece = self.pieces.pop(0)
        if callable(piece):
            piece = piece()
        if isinstance(piece, BaseException):
            raise piece
        return piece

    def close(self):
        self.released += 1


def partials(directory):
    return [n for n in os.listdir(directory) if n.endswith(".part")]


# The bytes of a request's body, as a transport reads them.
def read_all(body):
    if callable(getattr(body, "read", None)):
        return b"".join(iter(lambda: body.read(65536), b""))
    return b"" if body is None else body.encode() if isinstance(body, str) else bytes(body)


def sha(alg, body):
    return alg + "=:" + base64.b64encode(hashlib.new(alg.replace("-", ""), body).digest()).decode() + ":"


def label(slot):
    return slot["entity"] + "." + slot["op"] + ("" if "" == slot["slot"] else ":" + slot["slot"])


# The slots that a link moves, as the generator makes them: each link a point states,
# by its slot and direction, an action's first, then a plain load's, then a plain
# create's. One that opens an upload session of `sessions` comes after any to the file.
# An action hands a link out at each call, a load answers the record that states one,
# and what a create or an update answered is the only record that will.
def link_slots(sessions=()):
    found_by = accessors(PROBE)
    out = []
    for entity in sorted(CONFIG.get("entity") or {}):
        if entity not in found_by:
            continue
        found = []
        for op in ("load", "list", "create", "update", "patch", "remove"):
            for point in points(CONFIG["entity"][entity].get("op") or {}, op):
                kind = "action" if action(point) is not None else "load" if "load" == op else "record"
                rank = 0 if "action" == kind else {"load": 1, "create": 2}.get(op, 3)
                for link in point.get("links") or []:
                    session = link.get("session")
                    if session is not None and ("write" != link["dir"] or session not in sessions):
                        continue
                    found.append((rank + (0 if session is None else 4), {
                        "entity": entity, "accessor": found_by[entity], "slot": link["slot"], "op": op,
                        "point": point, "way": link["dir"], "kind": kind, "complete": link.get("complete"),
                    }))
        for _rank, one in sorted(found, key=lambda held: held[0]):
            if not any(entity == o["entity"] and one["slot"] == o["slot"] and one["way"] == o["way"] for o in out):
                out.append(one)
    return out


# The first of these slots that takes a file of any size at its own endpoint, by no link.
def takes_any(slots):
    linked = [(one["entity"], one["slot"]) for one in link_slots(("graph", "google", "ietf", "tus"))
              if "write" == one["way"]] if has("indirect") else []
    return next((slot for slot in slots if (slot["entity"], slot["slot"]) not in linked), None)


# The operations that move the slot's bytes themselves.
def direct_ops(ref):
    side, ops = ("response", ("load",)) if "read" == ref["way"] else ("body", ("create", "update", "patch"))
    held_ops = CONFIG["entity"][ref["entity"]].get("op") or {}
    return [op for op in ops if any(raw_binary(point.get(side)) and ref["slot"] == (action(point) or "")
                                    for point in points(held_ops, op))]


# Runs with the slot's links stated as `facts`, in place of the model's.
@contextmanager
def stating(ref, facts):
    entity, point = CONFIG["entity"][ref["entity"]], ref["point"]
    kept_links = [(node, "links" in node, node.get("links")) for node in (point, entity)]
    point["links"] = facts
    entity["links"] = [*(entity.get("links") or []), *(fact.get("url") for fact in facts)]
    try:
        yield
    finally:
        for node, had, links in kept_links:
            node["links"] = links
            if not had:
                del node["links"]


# Each link's own signature, a secret by its length.
def signature(n):
    return "Zq8tLmW2xYb4Rk0c" + str(n)


# The credential the client's scheme sends, as the scheme places it.
CANARY = "canary-t7Yh3Kq9"
SECRETS = ("cred-t5Rw8Zp1", "cred-u6Sx9Aq2", "cred-bought-m3Nj7", CANARY)
BASIC = base64.b64encode((SECRETS[0] + ":" + SECRETS[1]).encode()).decode()
AUTH = (at_home(CONFIG.get("options") or {}) or {}).get("auth") is not None


def credentialed(extra=None):
    opts = credential(SECRETS[0], SECRETS[1]) if AUTH else {}
    if AUTH:
        place(opts, "auth.active", True)
    return {**opts, "headers": {"x-canary": CANARY, "cookie": "sid=" + CANARY}, **(extra or {})}


def quoted(err):
    shown = err.to_json() if callable(getattr(err, "to_json", None)) else vars(err)
    return "\n".join([str(err), repr(err), "".join(traceback.format_exception(err)), json.dumps(shown, default=str)])


# What a feature keeps, and what a link call is filed under.
def kept(sdk):
    return json.dumps({name: getattr(sdk, "_" + name, None) for name in (
        "audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "proxy", "rbac",
        "retry", "telemetry")}, default=str)


# The record of an answer, where the response transform of a point takes it from.
def recorded(point, record):
    path = re.fullmatch(r"`(body.*)`", str(vs.getpath(point, "transform.res") or ""))
    out = {}
    place(out, path.group(1) if path is not None else "body", record)
    return out["body"]
