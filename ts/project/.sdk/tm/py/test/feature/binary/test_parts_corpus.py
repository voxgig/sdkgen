# ProjectName SDK: the shared cases of a file that an entity sends in numbered parts
#
# Each case runs on every upload of this SDK that it is for, with what it states in place
# of the model's facts.

import json
import math
import re
import time
from urllib.parse import parse_qs, quote, urlsplit

import pytest

from test.feature.binary.binary_support import declared, signature
from test.feature.binary.corpus_case import ABSENT, bytes_of, changed, differs, filled_in
from test.feature.binary.corpus_support import ORIGIN, Kind, answered, lacks_of, note, run_section, run_steps
from test.feature.binary.parts_uploads import (
    ACCESSOR, PartsWorld, args_of, arguments_for, facts_of, key_of, opening_of, point_of, record_of, same,
    stating, texts_of, uploads_for, value_of, values_of, word_of,
)
from test.runner import place


# The bytes of the file that a form has under a name.
def _file_in(body, field):
    start = body.index(b"\r\n\r\n", body.index(('; name="' + field + '"').encode())) + 4
    return body[start:body.index(b"\r\n" + body[:body.index(b"\r\n")], start)]


def _check(world, want, got):
    entity, file = world.entity, world.kase["file"]

    def wrong(what):
        note(world, "wire", what)
    role = "part" if "ask" == want["op"] else want["op"]
    n = len(file["parts"]) if want.get("part") is None else want["part"]
    values = values_of(world, n)

    def is_part(body):
        if body != bytes_of(world, {"from": values["offset"], "size": values["size"]}):
            wrong("its " + str(len(body)) + " byte(s) are not part " + str(n))
    if "leg" == role:
        for what in differs(got, {"url": world.url, "method": "PUT"}, "it"):
            wrong(what)
        is_part(got.body)
        return True
    args = args_of(world, role, n)
    point = point_of(world, role, args) or {}
    at = urlsplit(got.url)
    path = [quote(str(args.get(part[1:-1])), safe="") if part.startswith("{") else part
            for part in point.get("parts") or []]
    for what in differs({"method": got.method, "url": at.scheme + "://" + at.netloc + at.path},
                        {"method": point.get("method"), "url": ORIGIN["api"] + "/" + "/".join(path)}, "it"):
        wrong(what)

    bytes_to = facts_of(entity)["part"]["bytes"]
    if "part" == want["op"]:
        is_part(got.body if "raw" == bytes_to["kind"] else _file_in(got.body, bytes_to["field"]))
    data = json.loads(got.body) if got.body and \
        got.headers.get("content-type", "").startswith("application/json") else {}
    sent = parse_qs(at.query, keep_blank_values=True)
    for name, value in args.items():
        if "{" + name + "}" in (point.get("parts") or []):
            continue
        query, header = (next((arg for arg in declared(point, kind) if name == arg["name"]), None)
                         for kind in ("query", "header"))
        given = sent.get(query.get("orig") or name, [None])[0] if query is not None else \
            got.headers.get((header.get("orig") or name).lower()) if header is not None else data.get(name)
        as_sent = value if query is None and header is None else str(value)
        if given is None if "#ANY" == value else not same(given, as_sent):
            wrong("its " + name + " is " + json.dumps(given) + ", not " + json.dumps(value))
    return False


# What the API answers, where the case does not say it: a part with values for the
# completion to list, which a link's bytes are answered with in part.
def _reply(world, one, _got):
    entity, entries, req, res = world.entity, world.entries, one["req"], one["res"]
    if res.get("record") is None and (res.get("status") is not None or res.get("body") is not None):
        return res
    complete, part = facts_of(entity).get("complete"), facts_of(entity)["part"]
    role, item = "part" if "ask" == req["op"] else req["op"], (complete or {}).get("item")

    def tags(n):
        return {path[7:]: '"tag-' + str(n) + '"' for path in texts_of(item) if path.startswith("header:")}
    if "leg" == role:
        return {"headers": tags(world.asked)}

    args = world.opening if "open" == role else args_of(world, role, req.get("part") or 0)
    point, field = point_of(world, role, args), key_of(entity)[1]
    if "open" == role:
        world.uploads += 1
        world.entries, world.made = [], None
        world.record = record_of(world, "up-" + str(world.uploads), res.get("record"))
    if "load" == role:
        world.record = {**world.opening, **record_of(world, world.record[field], res.get("record"))}
    if "complete" == role:
        made = {**world.record, "title": "finished"} if complete.get("entity") is None else \
            {key_of(complete["entity"])[1]: "made-1", "title": "finished"}
        world.made = changed(made, res.get("record") or {})
        return {**res, **answered(point, world.made, res.get("headers"))}
    if "held" == role:
        # The API lists its parts in records of its own, with their tags bare of quotes. It
        # gives the number of each only where the completion lists nothing.
        records = [{"no": values_of(world, n)["number"]} if (complete or {}).get("list") is None else
                   entries[n] if isinstance(entries[n], dict) else {"tag": entries[n]} for n in res.get("parts") or []]
        return answered(point, json.loads(json.dumps(records).replace('\\"', ""))
                        if res.get("record") is None else res["record"], res.get("headers"))
    if "part" != role:
        return answered(point, world.record, res.get("headers"))

    world.asked += 1
    n, own = world.asked, complete is None and part.get("entity") is None
    record = {**(world.record if own else {"id": "part-" + str(n)}), "note": "n" + str(n)}
    for path in texts_of(item):
        if re.search(r"[{:]", path) is None and "id" != path:
            place(record, path, "value-" + str(n))
    headers = tags(n)

    def at(path):
        return headers[path[7:]] if path.startswith("header:") else \
            value_of(path, values_of(world, req["part"]), record)
    entry = dict(record) if item is None else at(item) if isinstance(item, str) else \
        {name: at(path) for name, path in item.items()}
    entries[len(entries):] = [None] * (req["part"] + 1 - len(entries))
    entries[req["part"]] = entry
    if own:
        world.made = record
    if "ask" == req["op"]:
        link = next(link for link in point["links"]
                    if "write" == link["dir"] and part["bytes"]["slot"] == link["slot"])
        world.url = ORIGIN["far"] + "/parts/" + str(n) + "?sig=" + signature(n)
        place(record, link["url"], world.url)
        if link.get("expires") is not None:
            place(record, link["expires"], time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3600)))
    return answered(point, record, headers)


# A new client's entity stands for the upload that there is.
def _begin(world):
    world.ent = getattr(world.client, ACCESSOR[world.entity])()
    if world.record is not None:
        world.ent.data_set({**world.opening, **world.record})


# In test mode a mock holds records of each entity that an upload's file can go to.
def _mocked(world, given):
    facts = facts_of(world.entity)
    others = [(facts.get(role) or {}).get("entity") for role in ("complete", "slot")]
    return {**{name: value for name, value in given.items() if "empty" != name},
            "entity": {name: {"p1": {}, "p2": {}} for name in others
                       if name is not None and given.get("empty") is not True}}


# A link is asked for each part before its bytes go, and nothing completes an upload that
# its last part ends.
def _rewired(facts, wire):
    linked, out = "link" == facts["part"]["bytes"]["kind"], []
    for one in wire:
        req, res = one["req"], one.get("res")
        leg = {"req": {"op": "leg", "part": req.get("part"), "headers": {"content-type": "#ANY"}}, "res": res}
        if "leg" == req["op"]:
            out.append(leg)
        elif linked and "part" == req["op"]:
            out += [{"req": {**req, "op": "ask"}}, leg]
        elif "ask" == req["op"] and not linked:
            out.append({"req": {**req, "op": "part"}, "res": res})
        elif "complete" != req["op"] or facts.get("complete") is not None:
            out.append(one)
    return out


def _call(world, step, ctrl):
    client, entity, opening, file = world.client, world.entity, world.opening, world.kase["file"]
    facts, (name, field) = facts_of(entity), key_of(entity)
    give, match = step.get("give") or {}, step.get("match") or {}

    def named(names):
        return {name: opening[name] for name in names if opening.get(name) is not None}
    world.before = None
    if "open" == step["do"]:
        world.record = None
        world.ent.create(changed(opening, give), ctrl)
        world.record = world.ent.data_get() if world.record is None else world.record
        world.records[str(world.record[field])] = world.record
        return None
    # A step can name another upload, by what it loads or by its match.
    key = {**give, **match}.get(name)
    if key is not None:
        world.record = {**(world.records.get(str(key)) or {}), field: key}
    if "load" == step["do"]:
        world.ent.load({**named(arguments_for(entity, "load")), name: world.record[field], **give}, ctrl)
        return None
    if "give up" == step["do"]:
        abort = facts["abort"]
        act = {} if abort.get("action") is None else {"$action": abort["action"]}
        return getattr(world.ent, abort["op"])({**named(abort.get("args") or []), **act}, ctrl)
    if "abort" == step["do"]:
        return client.binary.abort(world.token, ctrl)
    if step.get("token") is not None:
        world.ent = getattr(client, ACCESSOR[entity])().resume(changed(world.token, step["token"]))
    if match:
        world.ent.match_set({**opening, **(world.ent.match_get() or {}), **match})
    if step.get("data") is not None:
        world.ent.data_set(changed(world.ent.data_get(), step["data"]))
    file["parts"] = file["parts"] if step.get("parts") is None else step["parts"]
    world.wire = _rewired(facts, world.wire)
    before = world.ent.data_get()
    cut = dict(step.get("source") or {})
    called = {part: cut.pop(part, None) for part in ("name", "type")}
    source = bytes_of(world, {"size": file["size"], **cut})
    if called["name"] is not None:
        source = client.binary.bytes(source, called)
    answer = world.ent.send(source, step.get("opts"), ctrl)
    world.before = before
    return answer


# What send() leaves: the token, the entity that it answers, and in test mode the file.
def _outcome(world, out, got, token):
    ent, entity, file, made = world.ent, world.entity, world.kase["file"], world.made
    facts, field = facts_of(entity), key_of(entity)[1]
    complete, slot = facts.get("complete"), facts.get("slot") or {}
    wrong = differs(token, out.get("token", ABSENT), "the token")

    def holds(what, value, want):
        if not same(value, want):
            wrong.append(what + " is " + json.dumps(value, default=str) + ", not " + json.dumps(want, default=str))
    if (out.get("token") or {}).get("offset") is not None and world.entries:
        went = [n for n in range(len(file["parts"]))
                if values_of(world, n)["offset"] < token["offset"] or 0 == file["size"]]
        holds("what the token lists", token.get("parts"),
              None if (complete or {}).get("list") is None or not went else world.entries[:len(went)])
    if world.before is not None:
        other, record = (complete or {}).get("entity"), got.data_get()
        # The entity keeps its record where nothing that it sends answers one.
        own = world.before if complete is None and facts["part"].get("entity") is not None else \
            world.records.get(str(record.get(field)))
        if other is None:
            holds("what send() answers", got is ent, True)
        else:
            holds("the entity that send() answers", got.get_name(), other)
            holds("the record of the upload", ent.data_get(), world.before)
        if out.get("made") is not None:
            holds("the record of the file", record.get(key_of(other or entity)[1]), out["made"])
        elif made is not None or other is None:
            holds("the record of the file", record, own if made is None else made)
    if "slot" in out:
        want, of = dict(out["slot"] or {}), slot.get("entity") or entity
        slots = next(one for one in world.client.features if "test" == one.name).slots()
        eid = want.pop("id", ent.data_get().get(field) if of == entity else "p1")
        held = ((slots.get(of) or {}).get(eid) or {}).get(slot.get("action"))
        holds("the file in the slot", held is not None, out["slot"] is not None)
        wrong += differs(held, want, "the file in the slot")
    return wrong


PARTS = Kind(begin=_begin, mocked=_mocked, call=_call, outcome=_outcome, check=_check, reply=_reply,
             token=lambda world: world.ent.token())


def _missing(kase):
    return lacks_of(kase, ["session-parts"]) or \
        ("an upload like " + json.dumps(kase.get("upload") or {}) if not uploads_for(kase) else None)


def _run_case(raw):
    found = []
    for entity in uploads_for(raw):
        with stating(entity, raw):
            kase = {**filled_in(raw, math.ceil(time.time()), lambda word, n, of=entity: word_of(of, word, n)),
                    "origin": ORIGIN}
            world = PartsWorld(kase, PARTS, entity, opening_of(entity, kase))
            found += [what + " (" + entity + ")" for what in run_steps(world)]
    return found


@pytest.mark.parametrize("name", ["parts"])
def test_parts_corpus(name):
    run_section(name, _missing, _run_case)
