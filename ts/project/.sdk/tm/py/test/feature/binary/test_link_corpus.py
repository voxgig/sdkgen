# ProjectName SDK: the shared cases of a file that goes by a link
#
# A link is one that an answer hands out, and the file goes by it alone, or in an upload
# session at it: calls on a slot's handle.

import math
import re
import time
from urllib.parse import urljoin, urlsplit

import pytest

from test.feature.binary.binary_support import (
    CONFIG, PROBE, action, call_args, direct_ops, held, link_slots, params, signature, stating,
)
from test.feature.binary.corpus_case import ABSENT, bytes_of, changed, differs, filled_in
from test.feature.binary.corpus_support import (
    ORIGIN, Kind, World, answered, lacks_of, note, run_section, run_steps,
)
from test.runner import place


SESSION_PLUGIN = {"graph": "session-graph", "google": "session-google", "ietf": "session-rufh", "tus": "session-tus"}

SLOTS = link_slots(SESSION_PLUGIN)


# What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
# `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
# hands its link out, and `#ENDOP` for that of the one that completes a write.
def _words_of(ref, origin):
    words = {}
    for name, url in origin.items():
        words[name.upper()] = url
        words[name.upper() + "HOST"] = urlsplit(url).hostname

    def key(op, name):
        return ref["entity"] + "." + str(op) + (":" + name if name else "")
    writes = ref["op"] if ref["op"] in ("create", "update", "patch") else "update"
    end = ref["complete"] or {}
    words["SLOTOP"] = key("load" if "read" == ref["way"] else writes, ref["slot"])
    words["LINKOP"] = key(ref["op"], action(ref["point"]))
    words["ENDOP"] = key(end.get("op"), end.get("action"))
    return words


# The point that a request calls: of the link, of a completion, or of the slot's own operation.
def _point_of(ref, which):
    if which in (None, "link"):
        return ref["point"]
    op, name = (ref["complete"]["op"], ref["complete"].get("action")) if "complete" == which else \
        (direct_ops(ref)[0], ref["slot"])
    return next(one for one in CONFIG["entity"][ref["entity"]]["op"][op]["points"]
                if (name or "") == (action(one) or ""))


# What the API answers with a record: the case's own, and in it each part of a
# link where the model says that it stands, as the operation's answer holds it.
def _reply(world, one, got):
    ref, res = world.ref, one["res"]
    link = res.get("link")
    if link is None and res.get("record") is None:
        return res
    point = _point_of(ref, one["req"].get("op"))
    record = {**params(point), "id": "p1", **(res.get("record") or {})}
    headers = {}
    if link is not None:
        world.links += 1
        parts = {"url": world.kase["origin"]["far"] + "/files/take?sig=" + signature(world.links), **link}
        world.url = _joined(got.url, parts["url"])

        def put(path, value):
            if not isinstance(path, str) or value is None:
                return
            if path.startswith("header:"):
                headers[path[7:]] = value
            else:
                place(record, path, value)
        fact = world.facts[0]
        for name, value in parts.items():
            if "complete" != name:
                put(fact.get(name), value)
        for path in ((fact.get("complete") or {}).get("fields") or {}).values():
            put(path, link.get("part"))
    listed = "list" == ref["op"] and point is ref["point"]
    return {"status": res.get("status"), **answered(point, [record] if listed else record, headers)}


# A URL as a request names it, with the path that one of a host alone leaves out.
def _joined(base, url):
    try:
        out = urlsplit(urljoin(base, url))
        return out._replace(path=out.path or "/").geturl() if out.hostname else ""
    except (TypeError, ValueError):
        return ""


def _check(world, want, got):
    def wrong(what):
        note(world, "wire", what)
    api = world.kase["origin"]["api"]
    if "api" == want.get("to") and want.get("url") is None and "file" != want.get("op"):
        point = _point_of(world.ref, want.get("op"))
        parts, path = point.get("parts") or [], re.split("[?]", got.url)[0][len(api) + 1:].split("/")
        if not got.url.startswith(api + "/") or len(path) != len(parts) or \
                any(not part.startswith("{") and part != path[i] for i, part in enumerate(parts)):
            wrong("it goes to " + got.url + ", not to " + "/".join(parts))
        whats = differs(got.method, want.get("method") or point.get("method"), "its method")
    else:
        whats = differs(got, {"url": want.get("url") or world.url,
                              **({} if want.get("method") is None else {"method": want["method"]})}, "it")
    bare = want["bare"] if want.get("bare") is not None else "api" != want.get("to")
    body = want["body"] if want.get("body") is not None else "" if bare else "#ANY"
    if "#ANY" != body and got.body != bytes_of(world, body):
        whats.append("its body of " + str(len(got.body)) + " byte(s) is not " + repr(body))
    for what in whats:
        wrong(what)
    return bare


# In test mode a mock holds a record of the slot's entity, and a file in the slot.
def _mocked(world, given):
    ref, file = world.ref, given.get("file")

    def at(one):
        return {ref["entity"]: {"p1": one}}
    return {**{name: value for name, value in given.items() if name not in ("file", "record")},
            "entity": at({**params(ref["point"]), **(given.get("record") or {})}),
            "binary": {} if file is None else
            at({ref["slot"] or "$body": {"type": file.get("type"), "data": list(bytes_of(world, file.get("body")))}})}


# The entity is one that names its record: that of a token, where there is one.
def _begin(world):
    world.handle = None
    world.ent = getattr(world.client, world.ref["accessor"])()
    if world.token is not None:
        world.ent.match_set(world.token["match"])
    elif "record" != world.ref["kind"]:
        world.ent.data_set(held(world.ref))
        world.ent.match_set(held(world.ref))


# The handle that a step calls: a link of the caller's own, by default the last, or the
# slot by its link alone, but where the case is about one that an operation writes as well.
def _handle_of(world, step):
    ref, asked = world.ref, world.kase["slot"]
    if step.get("own") is not None:
        opts = dict(step["own"])
        world.url = opts.pop("url", world.url)
        return world.client.binary.link(world.url, opts)
    link = {"op": ref["op"], "action": action(ref["point"]) or "",
            **({} if asked.get("session") is None else {"session": [asked["session"]]})}
    definition = {"action": ref["slot"], "link": {fact["dir"]: link for fact in world.facts},
                  **({} if asked.get("direct") is None else
                     {ref["way"]: direct_ops(ref)[0], "max": asked["direct"]})}
    made = world.ent.binary() if "" == ref["slot"] else world.ent.binary(ref["slot"])
    return type(made)(world.ent, {ref["slot"]: definition}, ref["slot"])


def _call(world, step, ctrl):
    ref, source, opts = world.ref, step.get("source"), step.get("opts")
    # The last token, or else the last link's URL.
    token = changed({"url": world.url, **(world.token or {})}, step["token"]) if "token" in step else ABSENT
    if "abort" == step["do"]:
        return world.client.binary.abort({"url": world.url, **(world.token or {})} if token is ABSENT else token, ctrl)
    if "call" == step["do"]:
        made = getattr(world.ent, ref["op"])(call_args(ref["point"]), ctrl)
        world.ent = made[0] if isinstance(made, list) else made
        return None
    handle = world.handle = _handle_of(world, step)
    if "link" == step["do"]:
        link = handle.link(ref["way"], opts, ctrl)
        world.url = (link or {}).get("url") or world.url
        return link
    if "put" != step["do"]:
        return handle.bytes(opts, ctrl)
    given = source if isinstance(source, str) else bytes_of(world, source or {})
    if isinstance(source, dict) and source.get("type") is not None:
        given = world.client.binary.bytes(given, {"type": source["type"]})
    return handle.put(given, opts if token is ABSENT else {**(opts or {}), "resume": token}, ctrl)


def _outcome(world, out, got, token):
    handle = world.handle
    wrong = [
        *differs(got, out.get("link", ABSENT), "the link"),
        *differs(token, out.get("token", ABSENT), "the token"),
        *differs(None if handle is None else handle.info(), out.get("info", ABSENT), "info"),
        *differs(world.ent.data_get(), out.get("record", ABSENT), "the record"),
    ]
    if "bytes" in out and bytes_of(world, out["bytes"]) != (got or b""):
        wrong.append("the " + str(len(got or b"")) + " byte(s) read are not " + repr(out["bytes"]))
    return wrong


LINKS = Kind(begin=_begin, mocked=_mocked, call=_call, outcome=_outcome, check=_check, reply=_reply,
             token=lambda world: None if world.handle is None else world.handle.token())


# The slot that a case runs on: the first of its kind, by default of one whose link can
# be asked for again, which no operation moves the bytes of. `apart` says whether its
# own operation has another key than the one that hands out its link.
def _slot_of(want):
    # A link's form takes the encoder that only an SDK with such a body has.
    forms = callable((PROBE.get_root_ctx().utility.codec or {}).get("multipart"))

    def fits(ref):
        words = _words_of(ref, {})
        return want["way"] == ref["way"] and \
            ("record" != ref["kind"] if want.get("kind") is None else want["kind"] == ref["kind"]) and \
            want.get("method") in (None, ref["point"].get("method")) and \
            (want.get("direct") is not None) == (0 < len(direct_ops(ref))) and \
            (want.get("complete") is not True or ref["complete"] is not None) and \
            (want.get("form") is not True or forms) and \
            want.get("apart") in (None, words["SLOTOP"] != words["LINKOP"])
    return next((ref for ref in SLOTS if fits(ref)), None)


def _missing(kase):
    session = SESSION_PLUGIN.get(kase["slot"].get("session"), "indirect")
    return lacks_of(kase, ["indirect", session]) or \
        ("a slot like " + repr(kase["slot"]) if _slot_of(kase["slot"]) is None else None)


def _run_case(raw):
    origin = {**ORIGIN, **(raw.get("origin") or {})}
    ref = _slot_of(raw["slot"])
    words = _words_of(ref, origin)
    kase = {**filled_in(raw, math.ceil(time.time()), lambda word, _n: words.get(word)), "origin": origin}
    given = kase.get("fact") or {}
    facts = [{"url": "link.href", "slot": ref["slot"], "dir": ref["way"], "session": kase["slot"].get("session"),
              "complete": ref["complete"] if kase["slot"].get("complete") is True else None, **fact}
             for fact in (given if isinstance(given, list) else [given])]
    # How many links the API gave, and the URL of the last.
    world = World(kase, LINKS, ref=ref, facts=facts, handle=None, links=0, url="")
    with stating(ref, facts):
        return run_steps(world)


@pytest.mark.parametrize("name", ["link", "session"])
def test_link_corpus(name):
    run_section(name, _missing, _run_case)
