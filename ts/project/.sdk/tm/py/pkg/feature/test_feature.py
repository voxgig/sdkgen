# ProjectName SDK test feature

from __future__ import annotations
import base64
from datetime import datetime, timezone
from functools import partial
import hashlib
import io
import json
import re
import random
import threading
import time
from urllib.parse import parse_qs, quote, unquote, urlsplit

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.binary_source import is_stream, join_pieces, read_once
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.utility.transfer import body_faults, transfer_of
from projectname_sdk.utility.param import param_value
from projectname_sdk.utility.plain import attributes, plain, sent_form, wire_text


# Where the links that the mock hands out point, and how long one lasts.
LINK_ORIGIN = "https://files.test.invalid"
LINK_LASTS = 3600000

# The `body.<key>` form of an op's response transform: the mock wraps its
# payload in <key> so the transform can unwrap it again.
ENVELOPE_RES_RE = re.compile(r"^`body\.(.+)`$")

# The key a list's response transform
# ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
ITEM_ENVELOPE_RE = re.compile(r"^`\.([^.`$]+)`$")


def item_envelope_key(restf):
    if not isinstance(restf, list) or 3 != len(restf) or \
            "`$EACH`" != restf[0] or "body" != restf[1]:
        return None
    merge = restf[2].get("`$MERGE`") if isinstance(restf[2], dict) else None
    m = ITEM_ENVELOPE_RE.match(merge) if isinstance(merge, str) else None
    return None if m is None else m.group(1)


# The entity's declared identity field (`entity.id.field`), where it names
# one other than the `id` every record already carries.
def _declared_id_field(config, entity_name):
    field = vs.getpath(config, ["entity", entity_name, "id", "field"])
    return field if isinstance(field, str) and field not in ("", "id") else None


# The keys besides `id` a record is found by: declared field, then route
# parameter.
def _own_id_fields(config, entity_name):
    fields = [_declared_id_field(config, entity_name), _route_id_field(config, entity_name)]
    return [f for i, f in enumerate(fields) if f not in (None, "id") and i == fields.index(f)]


# The parameter the entity's own route ends in, else the one query parameter
# it requires. A route that ends in a literal gives its last parameter, where
# no operation has a better answer.
def _route_id_field(config, entity_name):
    fallback = None
    for opname in ("load", "remove", "update", "patch"):
        points = vs.getpath(config, ["entity", entity_name, "op", opname, "points"]) or []
        canonical = [p for p in points if vs.getpath(p, ["select", "$action"]) is None] or points
        routes = [([str(part) for part in p.get("parts") or []], p) for p in canonical]
        if not routes:
            continue
        parts, point = min(routes, key=lambda r: (not (r[0] and r[0][-1].startswith("{")), len(r[0])))
        names = [m.group(1) for m in map(_PATH_PARAM.match, parts) if m is not None]
        if names and parts[-1].startswith("{"):
            return names[-1]
        reqd = [q for q in vs.getpath(point, ["args", "query"]) or [] if q.get("reqd") is True]
        if 1 == len(reqd):
            return reqd[0].get("name")
        if fallback is None and names:
            fallback = names[-1]
    return "id" if fallback is None else fallback


def _seed_id(config, key, val, path):
    if len(path) == 2 and isinstance(val, dict) and key is not None:
        val["id"] = key
        declared = _declared_id_field(config, path[0])
        for id_field in _own_id_fields(config, path[0]):
            # A seed that says what its route's parameter holds keeps it.
            if id_field == declared or val.get(id_field) is None:
                val[id_field] = key
    return val


# An id is compared as text: the call or the record may hold it as a number.
def _id_forms(val):
    val = plain(val, wire_text)
    text = wire_text(val)
    if re.fullmatch("[0-9]+", text):
        return [{"`$LIKE`": "^" + text + "$"}]
    numeric = isinstance(val, (int, float)) and not isinstance(val, bool)
    return [val, text] if numeric else [val]


def _action_of(point):
    return vs.getpath(point, ["select", "$action"])


# The record the mock keeps: the request data without `$body`, which only the
# wire carries, and `$action`. What the path names is the text it has there.
def _record(ctx):
    reqdata = ctx.reqdata
    if not isinstance(reqdata, dict):
        return reqdata
    named = [param["name"] for param in vs.getpath(ctx.point, ["args", "params"]) or []]

    def sent(val):
        own = attributes(val)
        return sent_form(val) if own is None else plain(own, sent_form, True)

    return {k: plain(v, wire_text) if k in named else plain(v, sent, True)
            for k, v in reqdata.items() if k not in ("$body", "$action")}


# Merges what a call gives into a stored record. A list takes the stored one's
# place, where struct's merge joins the two item by item.
def _take_over(held, given):
    def clear(had, sent):
        for key, val in sent.items():
            old = had.get(key)
            if vs.islist(val) and vs.islist(old):
                had[key] = []
            elif isinstance(val, dict) and isinstance(old, dict):
                clear(old, val)

    clear(held, given)
    return vs.merge([held, given])


# Shapes the mock payload the way the real API would, so the op's response
# transform recovers the entity from it. A point carrying transform.res of
# `body.item` describes an API that answers {"item": {...}}; handing back the
# bare entity means the transform unwraps a property that is not there and the
# caller gets None. The mock has to agree with the model, or it only ever
# simulates APIs whose responses happen to be unwrapped. Mirrors the ts mock.
def _envelope(ctx, data):
    point = getattr(ctx, "point", None)
    if data is None or not isinstance(point, dict):
        return data
    transform = point.get("transform")
    if not isinstance(transform, dict):
        return data
    restf = transform.get("res")
    key = item_envelope_key(restf)
    if key is not None and isinstance(data, list):
        return [{key: item} for item in data]
    if not isinstance(restf, str):
        return data
    m = ENVELOPE_RES_RE.match(restf)
    if m is None:
        return data
    # Multi-segment on purpose: GraphQL ops unwrap body.data.<field>
    # (and body.data.<field>.<entity> for mutations), not just one level.
    out = data
    for seg in reversed(m.group(1).split(".")):
        out = {seg: out}
    return out


def _mint_id():
    return "%04x%04x%04x%04x" % tuple(random.randint(0, 0xFFFF) for _ in range(4))


class ProjectNameTestFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.0.1"
        self.name = "test"
        self.active = True
        self.client = None
        self.options = None
        # Requests at once share the records and the call count, under this lock.
        self._mock_lock = threading.Lock()
        # A slot's bytes, beside the records and never in them.
        self._slots_lock = threading.Lock()
        self._bytes = {}
        # By URL. None where the session was ended.
        self._uploads = {}
        self._secret = _mint_id()
        self._records = {}

    def init(self, ctx, options):
        self.client = ctx.client
        self.options = options
        own = options if isinstance(options, dict) else {}

        entity = own.get("entity")
        if not isinstance(entity, dict):
            entity = {}
        self._records = entity
        self._bytes = {}
        self._uploads = {}
        self.seed_slots(own.get("binary"))

        self.client.mode = "test"

        # Ensure entity ids are correct.
        vs.walk(entity, lambda key, val, parent, path: _seed_id(ctx.config, key, val, path))

        test_self = self

        # Answers None where it needs the request's body and was not given it.
        def answer(fctx, _fetchdef, data):
            respond = partial(test_self._respond, fctx)

            # What an operation answers, with the links that its point hands out.
            def handed(data):
                if not (fctx.point or {}).get("links"):
                    return respond(200, data)
                headers = test_self._linked(fctx, data)
                return respond(200, data, {"headers": headers})

            op = fctx.op
            # A record created for an entity nothing seeded is kept for the next call.
            entmap = vs.getprop(entity, op.entity)
            if not isinstance(entmap, dict):
                entmap = {}
                entity[op.entity] = entmap

            slotkind = _slot_kind(fctx.config, op.entity, getattr(fctx, "point", None), op.name)
            if slotkind in ("read", "write"):
                return test_self._slot_answer(fctx, op, entmap, _fetchdef, slotkind, respond, data)

            if op.name == "load":
                found = test_self._matching(fctx, op, entmap, fctx.reqmatch)
                ent = vs.getelem(found, 0)
                if ent is None:
                    return respond(404, None, {"statusText": "Not found"})
                vs.delprop(ent, "$KEY")
                out = vs.clone(ent)
                return handed(out)

            elif op.name == "list":
                found = test_self._matching(fctx, op, entmap, fctx.reqmatch)
                if found is None:
                    return respond(404, None, {"statusText": "Not found"})
                if isinstance(found, list):
                    for item in found:
                        vs.delprop(item, "$KEY")
                out = vs.clone(found)
                return handed(out)

            elif op.name == "update" or op.name == "patch":
                found = test_self._matching(fctx, op, entmap, _record(fctx))
                ent = vs.getelem(found, 0)
                if ent is None:
                    # update miss: 404, never another record
                    return respond(404, None, {"statusText": "Not found"})
                if slotkind == "parts" and data is None:
                    return None
                if isinstance(ent, dict) and isinstance(fctx.reqdata, dict):
                    _take_over(ent, _record(fctx))
                vs.delprop(ent, "$KEY")
                out = vs.clone(ent)
                if slotkind == "parts":
                    return test_self._parts_answer(fctx, op.entity, vs.getprop(ent, "id"),
                                                   _fetchdef, lambda: handed(out), data)
                return handed(out)

            elif op.name == "remove":
                found = test_self._matching(fctx, op, entmap, fctx.reqmatch)
                ent = vs.getelem(found, 0)
                # Remove only the first matched entity. If nothing matches,
                # succeed as a no-op rather than erroring. An action has an
                # endpoint of its own, which leaves the record.
                if isinstance(ent, dict) and _action_of(fctx.point) is None:
                    eid = vs.getprop(ent, "id")
                    vs.delprop(entmap, eid)
                return respond(200, None)

            elif op.name == "create":
                if slotkind == "parts" and data is None:
                    return None
                test_self.build_args(fctx, op, fctx.reqdata)
                eid = plain(param_value(fctx, fctx.point, "id"), wire_text)
                if eid is None:
                    eid = _mint_id()

                ent = vs.clone(_record(fctx))
                if isinstance(ent, dict):
                    held = None if _action_of(fctx.point) is None else vs.getprop(entmap, eid)
                    if isinstance(held, dict):
                        ent = _take_over(held, ent)
                    ent["id"] = eid
                    for id_field in _own_id_fields(fctx.config, op.entity):
                        if ent.get(id_field) is None:
                            ent[id_field] = eid
                    far = _parts_far(fctx)
                    if far is not None:
                        far.opened(test_self, fctx, ent)
                    vs.setprop(entmap, eid, ent)
                    vs.delprop(ent, "$KEY")
                    out = vs.clone(ent)
                    if slotkind == "parts":
                        return test_self._parts_answer(fctx, op.entity, eid, _fetchdef,
                                                       lambda: handed(out), data)
                    return handed(out)
                return respond(200, ent)

            return respond(404, None, {"statusText": "Unknown operation"})

        def test_fetcher(fctx, fullurl, fetchdef):
            leg = transfer_of(fctx, fetchdef) or {}
            if str(fullurl).startswith(LINK_ORIGIN) or leg.get("leg") is True:
                return test_self._link_answer(fctx, str(fullurl), fetchdef, leg)
            far = _parts_far(fctx)
            told = None if far is None else \
                far.answer(test_self, fctx, fetchdef, partial(test_self._respond, fctx))
            if told is not None:
                return told
            with test_self._mock_lock:
                out = answer(fctx, fetchdef, None)
            if out is not None:
                return out
            # A body is read only for a record that is there, and outside the
            # lock, as its source can make a request of its own; the answer
            # then looks the record up again.
            data = _body_bytes(fetchdef.get("body"))
            with test_self._mock_lock:
                return answer(fctx, fetchdef, data)

        # Optional network behaviour simulation over the mock transport.
        # Enable per test via SDK.test({"net": {"latency": ..., ...}}). When
        # "net" is absent the mock behaves exactly as before (no wrapping),
        # so existing generated tests are unaffected.
        net = own.get("net")
        if isinstance(net, dict):
            ctx.utility.fetcher = self.make_netsim(net, test_fetcher)
        else:
            ctx.utility.fetcher = test_fetcher

    def _respond(self, ctx, status, data, extra=None):
        payload = _envelope(ctx, data)
        out = {
            "status": status,
            "statusText": "OK",
            "json": lambda: payload,
            # Bytes, not text: the mock offers no text.
            "body": b"not-used",
        }
        if isinstance(extra, dict):
            for k, v in extra.items():
                out[k] = v
        return out, None

    # `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
    # where content is a string (its UTF-8), bytes, or a list of byte values.
    # The entity's unnamed slot is seeded as `$body`. A seeded digest is
    # answered as given, so a test can serve one that does not match. A test
    # seeds more the same way. The test options are cloned as JSON, so bytes
    # reach the store through them as a list of byte values, and as bytes only
    # by a call here.
    def seed_slots(self, seeds):
        if not isinstance(seeds, dict):
            return
        with self._slots_lock:
            for entity, ids in seeds.items():
                for eid, slots in (ids or {}).items():
                    for slot, seed in (slots or {}).items():
                        # Seeded with no type: served as the type the point declares.
                        stored = {"type": "application/octet-stream", "untyped": True}
                        if isinstance(seed, dict):
                            stored["data"] = _seed_bytes(seed.get("data"))
                            if isinstance(seed.get("type"), str):
                                stored["type"] = seed["type"]
                                stored.pop("untyped")
                            if isinstance(seed.get("digest"), str):
                                stored["digest"] = seed["digest"]
                        else:
                            stored["data"] = _seed_bytes(seed)
                        self._bytes[_slot_key(entity, eid, "" if slot == "$body" else slot)] = stored

    # Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
    # A file at a URL that a caller gave is in none.
    def slots(self):
        out = {}
        with self._slots_lock:
            for key, stored in self._bytes.items():
                if isinstance(key, tuple):
                    entity, eid, slot = key
                    out.setdefault(entity, {}).setdefault(eid, {})[slot] = _describe(_tagged(stored))
        return out

    # The record a slot point names by its path parameters. A point with none
    # names the entity's one record: the first by key, where more are held.
    def _slot_record(self, ctx, op, entmap):
        args = {}
        for part in vs.getprop(ctx.point, "parts") or []:
            m = _PATH_PARAM.match(str(part))
            if m is not None:
                args[m.group(1)] = param_value(ctx, ctx.point, m.group(1))
        if not args:
            keys = vs.keysof(entmap)
            ent = vs.getprop(entmap, keys[0]) if keys else None
        else:
            ent = vs.getelem(self._matching(ctx, op, entmap, args), 0)
        if ent is not None:
            vs.delprop(ent, "$KEY")
        return ent

    def _slot_answer(self, ctx, op, entmap, fetchdef, way, respond, data):
        ent = self._slot_record(ctx, op, entmap)
        if ent is None:
            return respond(404, None, {"statusText": "Not found"})
        slot = vs.getpath(ctx.point, ["select", "$action"])
        key = _slot_key(op.entity, vs.getprop(ent, "id"), slot if isinstance(slot, str) else "")
        headers = fetchdef.get("headers")
        with self._slots_lock:
            stored = self._bytes.get(key)
            if stored is not None:
                _tagged(stored)

        if way == "write":
            if data is None:
                return None
            if 0 != _precondition(stored, headers, False):
                return respond(412, None, {"statusText": "Precondition Failed"})
            if not _digest_holds(_header(headers, "repr-digest"), data):
                return respond(400, None, {"statusText": "Digest Mismatch"})
            stored = self._keep(key, data, _header(headers, "content-type").strip())
            _explain_slot(ctx, stored)
            return respond(200, vs.clone(ent), {"headers": {"etag": stored["etag"]}})

        if stored is None:
            return respond(404, None, {"statusText": "Not found"})
        return self._read_answer(ctx, stored, headers, vs.getpath(ctx.point, "response.media"))

    # A stored slot, whole or a range of it, as the request's conditions ask.
    def _read_answer(self, ctx, stored, headers, media):
        _explain_slot(ctx, stored)

        size = len(stored["data"])
        cond = _precondition(stored, headers, True)
        if cond == 412:
            return _bytes_answer(412, "Precondition Failed", {}, None), None
        if cond == 304:
            return _bytes_answer(304, "Not Modified", {"etag": stored["etag"]}, None), None

        mtype = media if stored.get("untyped") and isinstance(media, str) else stored["type"]
        tags = {"etag": stored["etag"], "accept-ranges": "bytes", "repr-digest": stored["digest"],
                "content-type": mtype}
        if_range = _header(headers, "if-range").strip()
        if if_range == "" or if_range == stored["etag"]:
            bounds = _range_of(_header(headers, "range"), size)
            if bounds == "none":
                return _bytes_answer(416, "Range Not Satisfiable",
                                     {"content-range": "bytes */" + str(size)}, None), None
            if bounds is not None:
                start, end = bounds
                tags["content-length"] = str(end - start + 1)
                tags["content-range"] = "bytes %d-%d/%d" % (start, end, size)
                return _bytes_answer(206, "Partial Content", tags,
                                     stored["data"][start:end + 1]), None
        tags["content-length"] = str(size)
        return _bytes_answer(200, "OK", tags, stored["data"]), None

    # Puts a link into the record, or its headers, for each slot the point names,
    # and with one to write by what its form and its completion take. An action's
    # is always new. Any other record keeps the one it states, and has none for
    # a slot that holds nothing to read.
    def _linked(self, ctx, answer):
        headers = {}

        def put(record, path, value):
            if path.startswith("header:"):
                headers[path[7:].lower()] = str(value)
            else:
                vs.setpath(record, path, value)

        for record in answer if isinstance(answer, list) else [answer]:
            for fact in ctx.point["links"]:
                key = _slot_key(ctx.op.entity, vs.getprop(record, "id"), fact["slot"])
                if self._leaves_out(ctx, record, fact, key):
                    continue
                at = int(time.time() * 1000) + LINK_LASTS
                dialect, expires = fact.get("session"), fact.get("expires")
                put(record, fact["url"], self._minted(
                    key, dialect or fact["dir"], at, "" if dialect is None else _mint_id()))
                if expires is not None:
                    fields = vs.getpath(ctx.config, ["entity", ctx.op.entity, "fields"]) or []
                    put(record, expires, _end_stated(
                        expires, next((f.get("type") for f in fields if expires == f.get("name")), None), at))
                if fact.get("fields") is not None:
                    put(record, fact["fields"], {"key": _mint_id()})
                for path in ((fact.get("complete") or {}).get("fields") or {}).values():
                    if vs.getpath(record, path) is None:
                        put(record, path, _mint_id())
        return headers

    def _leaves_out(self, ctx, record, fact, key):
        seam, dialect = getattr(ctx.client, "_binary", None), fact.get("session")
        if dialect is not None and (
                "write" != fact["dir"] or seam is None or seam._spoken(dialect) is None):
            return True
        if _action_of(ctx.point) is not None:
            return False
        with self._slots_lock:
            empty = "read" == fact["dir"] and key not in self._bytes
        return empty or vs.getpath(record, fact["url"]) is not None

    # The link to a slot, for a direction or a kind of upload session, until a
    # time: signed, as storage signs one. Each session has a name of its own.
    def _minted(self, key, use, at, upload):
        path = "/" + "/".join(quote(part, safe="") for part in key)
        text = " ".join([self._secret, use, path, str(at), upload])
        return LINK_ORIGIN + path + "?" + ("" if "" == upload else "upload=" + upload + "&") + \
            "expires=" + str(at) + "&signature=" + hashlib.sha256(text.encode("utf-8")).digest()[:16].hex()

    # What storage beside the API answers at a link: a minted one for the slot
    # it was signed for, one that an answer held for the slot of its call, and
    # one that the caller gave for what was put there.
    def _link_answer(self, ctx, url, fetchdef, leg):
        fact = leg.get("link") or {}
        if fact.get("session") is not None:
            return self._session_answer(ctx, url, fetchdef, fact["session"], leg.get("size"))
        writes = "GET" != (fetchdef.get("method") or "GET")
        key = url
        if ctx.entity is not None:
            held = getattr(ctx.result, "resdata", None)
            held = ctx.entity._data if held is None else held
            key = _slot_key(ctx.op.entity, vs.getprop(held, "id"), fact.get("slot") or "")
        if url.startswith(LINK_ORIGIN):
            key, ends, _ = _link_named(url)
            if url != self._minted(key, "write" if writes else "read", ends, ""):
                return _text_answer(403, "Forbidden", "The signature does not match.")
            if ends <= time.time() * 1000:
                return _text_answer(403, "Forbidden", "The link has expired.")
        if writes:
            return self._link_takes(ctx, key, (fact.get("send") or {}).get("file"), fetchdef)
        with self._slots_lock:
            stored = self._bytes.get(key)
        return _text_answer(404, "Not found", "The link names no file.") if stored is None else \
            self._read_answer(ctx, _tagged(stored), fetchdef.get("headers"), fact.get("media"))

    # What the far end of an upload session answers, at a URL that the mock handed
    # out for one: the plugin of its dialect reads the request and words the answer.
    # The slot gets its file once the whole size is here.
    def _session_answer(self, ctx, url, fetchdef, dialect, size):
        link = ctx.client._binary._spoken(dialect)
        gone = _text_answer(404, "Not found", "The URL names no upload session.")
        key, ends, named = _link_named(url)
        if not named or ends <= time.time() * 1000 or url != self._minted(key, dialect, ends, named):
            return gone
        asked = link.far.asked(str(fetchdef.get("method")), fetchdef.get("headers"))
        phase = asked["phase"]
        data = _body_bytes(fetchdef.get("body")) if "append" == phase else b""
        with self._slots_lock:
            upload = self._uploads.setdefault(url, {"data": bytearray(), "held": 0, "complete": False})
            if upload is None:
                return gone
            if "abandon" == phase:
                self._uploads[url] = None
            if "append" == phase and not upload["complete"]:
                if asked["offset"] != upload["held"]:
                    return _text_answer(409, "Conflict",
                                        "The session holds " + str(upload["held"]) + " bytes.")
                upload["data"] += data
                upload["held"] += len(data)
            if not upload["complete"] and size == upload["held"] and ("append" == phase or not link.signals):
                upload["complete"] = True
                self._bytes[key] = _tagged(
                    {"data": bytes(upload["data"]), "type": "application/octet-stream", "untyped": True})
                upload["data"] = bytearray()
            held, complete = upload["held"], upload["complete"]
        with self._mock_lock:
            record = vs.clone(vs.getpath(self._records, [key[0], key[1]]))
        said = link.far.answer({"phase": phase, "offset": held, "size": size, "complete": complete,
                                "expires": _iso_time(ends), "record": record})
        return _json_answer(said["status"], said.get("headers") or {}, said.get("json"))

    # The file that a write carries: its body, or that part of a form. None where
    # the form has none.
    def file_sent(self, fetchdef, field=None):
        sent = _header(fetchdef.get("headers"), "content-type").strip()
        body = _body_bytes(fetchdef.get("body"))
        if not re.match("multipart/form-data", sent, re.I):
            return _stored(body, sent)
        return next((_stored(data, mtype) for name, mtype, data in _multipart_parts(body, sent) or []
                     if name == (field or "file")), None)

    # Keeps the file that a write at a link carries, or the part of one.
    def _link_takes(self, ctx, key, field, fetchdef):
        stored = self.file_sent(fetchdef, field)
        if stored is None:
            return _text_answer(400, "Bad Request", "The form holds no file.")
        far = _parts_far(ctx)
        headers = None if far is None else far.takes(self, ctx, stored)
        if headers is None:
            with self._slots_lock:
                self._bytes[key] = stored
        return _bytes_answer(200, "OK", {"etag": stored["etag"], **(headers or {})}, None), None

    def _keep(self, key, data, mtype):
        stored = _stored(data, mtype)
        with self._slots_lock:
            self._bytes[key] = stored
        return stored

    # Gives a slot the file that was put together for it.
    def fill(self, entity, eid, slot, data):
        stored = _tagged({"data": data, "type": "application/octet-stream", "untyped": True})
        with self._slots_lock:
            self._bytes[_slot_key(entity, eid, slot)] = stored

    # A multipart write fills a slot per binary field, named for the field.
    def _parts_answer(self, ctx, entity, eid, fetchdef, answer, data):
        parts = _multipart_parts(data, _header(fetchdef.get("headers"), "content-type"))
        if parts is None:
            return {"status": 400, "statusText": "Bad Request", "headers": {}}, None
        binary = _binary_fields(ctx.point)
        for name, mtype, content in parts:
            if name in binary:
                self._keep(_slot_key(entity, eid, name), content, mtype)
        return answer()

    # Wrap a transport with simulated network conditions: latency (fixed or
    # {min,max}), a budget of first-N failures (failTimes -> failStatus),
    # first-N connection errors (errorTimes), or a hard offline outage.
    # Counter-driven, so simulations are deterministic across a test.
    def make_netsim(self, net, inner):
        self._netcalls = 0

        def pick_latency():
            latency = vs.getprop(net, "latency")
            if latency is None:
                return 0
            if isinstance(latency, (int, float)) and not isinstance(latency, bool):
                return 0 if latency < 0 else latency
            if not isinstance(latency, dict):
                return 0
            mn = int(vs.getprop(latency, "min") or 0)
            mx = vs.getprop(latency, "max")
            mx = mn if mx is None else int(mx)
            return mn if mx <= mn else mn + ((mx - mn) >> 1)

        def sleep(ms, fetchdef):
            signal = fetchdef.get("signal") if isinstance(fetchdef, dict) else None
            return self._wait(ms, vs.getprop(net, "sleep"), signal)

        faults = body_faults(vs.getprop(net, "body"),
            lambda ms: self._wait(ms, vs.getprop(net, "sleep")))

        def netsim_fetcher(fctx, url, fetchdef):
            with self._mock_lock:
                self._netcalls += 1
                call = self._netcalls

            if vs.getprop(net, "offline") is True:
                if sleep(pick_latency(), fetchdef):
                    return None, self._aborted(fctx)
                return None, fctx.make_error("netsim_offline",
                    'Simulated network offline (URL was: "' + url + '")')

            if call <= int(vs.getprop(net, "errorTimes") or 0):
                if sleep(pick_latency(), fetchdef):
                    return None, self._aborted(fctx)
                return None, fctx.make_error("netsim_conn",
                    "Simulated connection error (call " + str(call) + ")")

            if call <= int(vs.getprop(net, "failTimes") or 0):
                if sleep(pick_latency(), fetchdef):
                    return None, self._aborted(fctx)
                status = vs.getprop(net, "failStatus")
                status = 503 if status is None else status
                return {
                    "status": status,
                    "statusText": "Simulated Failure",
                    "body": b"not-used",
                    "json": lambda: None,
                    "headers": {},
                }, None

            if sleep(pick_latency(), fetchdef):
                return None, self._aborted(fctx)
            res, err = inner(fctx, url, fetchdef)
            if err is not None:
                return res, err
            return faults(fctx, res, fetchdef), None

        return netsim_fetcher

    # The entity's own endpoint: a terminal `{param}` marks a record route,
    # and among equals the shallower path wins (the same rule as make_point).
    @staticmethod
    def pick_point(points):
        if not isinstance(points, list) or len(points) == 0:
            return None
        points = [p for p in points if _action_of(p) is None] or points

        def terminal(p):
            parts = vs.getprop(p, "parts")
            return isinstance(parts, list) and len(parts) > 0 and \
                isinstance(parts[-1], str) and parts[-1].startswith("{")

        def depth(p):
            parts = vs.getprop(p, "parts")
            return len(parts) if isinstance(parts, list) else 0

        point = points[0]
        for cand in points[1:]:
            if terminal(cand) != terminal(point):
                if terminal(cand):
                    point = cand
            elif depth(cand) < depth(point):
                point = cand
        return point

    # The stored records a call means. The route it took may ask for more than
    # the one build_args reads, or take it from the entity. Most seeds name no
    # parent, so that rules out only a record that holds another value.
    def _matching(self, ctx, op, entmap, args):
        found = vs.select(entmap, self.build_args(ctx, op, args))
        point = getattr(ctx, "point", None)
        if point is None or vs.getpath(point, ["select", "$action"]) is not None:
            return found

        needs = []
        for kind in ("params", "query"):
            for arg in vs.getpath(point, ["args", kind]) or []:
                name = vs.getprop(arg, "name")
                val = vs.getprop(args, name) if "query" == kind else param_value(ctx, point, name)
                if vs.getprop(arg, "reqd") is True and "id" != name and val is not None:
                    needs.append((name, wire_text(val)))

        idfrom = vs.getpath(ctx.config, ["entity", op.entity, "id", "from"])

        def means(ent):
            for name, val in needs:
                held = [wire_text(one) for one in (
                    vs.getprop(ent, name), vs.getpath(ent, vs.getprop(idfrom, name)))
                    if one is not None and not vs.isnode(one)]
                if held and val not in held:
                    return False
            return True

        return [ent for ent in found if means(ent)]

    def build_args(self, ctx, op, args):
        opname = op.name

        points = vs.getpath(ctx.config, "entity." + ctx.entity.get_name() + ".op." + opname + ".points")
        point = self.pick_point(points)

        # Path AND query: a path-only read misses a query-addressed record
        # (e.g. GET /result?trace_id=), which has no path param at all.
        # select marks each child it reads, and the point is the shared config's.
        params_path = vs.clone(vs.getpath(point, "args.params"))
        reqd_params = vs.select(params_path, {"reqd": True})
        query_path = vs.clone(vs.getpath(point, "args.query"))
        reqd_query = vs.select(query_path, {"reqd": True})
        reqd = (vs.transform(reqd_params, ["`$EACH`", "", "`$KEY.name`"]) or []) + \
            (vs.transform(reqd_query, ["`$EACH`", "", "`$KEY.name`"]) or [])

        qand = []
        q = {"`$AND`": qand}

        ename = ctx.entity.get_name()
        idfrom = vs.getpath(ctx.config, "entity." + ename + ".id.from")
        if not isinstance(idfrom, dict):
            idfrom = {}

        names = list(vs.keysof(args) or []) if args is not None else []

        # With no id in the call, the entity's held id (or composite parts) stands in.
        if vs.getprop(args, "id") is None:
            parts = vs.getpath(ctx.config, "entity." + ename + ".id.parts")
            if not isinstance(parts, list):
                parts = [] if opname == "list" else ["id"]
            for part in parts:
                pname = str(part)
                if pname not in names and (_held(getattr(ctx, "match", None), pname) or
                                           _held(getattr(ctx, "data", None), pname)):
                    names.append(pname)

        for key in names:
            if key == "id" or key in reqd:
                v = param_value(ctx, ctx.point, key)
                ka = None
                if op.alias is not None:
                    ka = vs.getprop(op.alias, key)

                kf = idfrom.get(key)

                qor = []
                for form in _id_forms(v):
                    qor.append({key: form})
                    if ka is not None and isinstance(ka, str):
                        qor.append({ka: form})

                    # An alternative, never a replacement: a seed keeping the
                    # parameter flat is still found.
                    if isinstance(kf, str) and kf != key:
                        qor.append(_nest(kf, form))

                qand.append({"`$OR`": qor})

        q["`$AND`"] = qand

        if ctx.ctrl.explain is not None:
            ctx.ctrl.explain["test"] = {"query": q}

        return q


_PATH_PARAM = re.compile(r"^\{([^{}/]+)\}$")
_BOUNDARY = re.compile(r'boundary=(?:"([^"]+)"|([^;\s]+))', re.I)
_PART_NAME = re.compile(r'^content-disposition:[^\r\n]*;\s*name="([^"]*)"', re.I | re.M)
_PART_TYPE = re.compile(r"^content-type:\s*([^\r\n]*)$", re.I | re.M)
_RANGE = re.compile(r"^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$", re.I)


# What a point moves: bytes out of a slot, bytes into one, or a multipart
# body whose binary fields each fill a slot. An unnamed raw binary body is a
# slot's only where the entity also reads an unnamed slot; elsewhere it is
# the operation's own body, and the operation answers as any other.
def _slot_kind(config, entity, point, opname):
    if not isinstance(point, dict):
        return None
    writes = opname in ("create", "update", "patch")
    response = point.get("response") if isinstance(point.get("response"), dict) else {}
    body = point.get("body") if isinstance(point.get("body"), dict) else {}
    if opname == "load" and response.get("kind") == "raw" and response.get("binary") is True:
        return "read"
    if writes and body.get("kind") == "raw" and body.get("binary") is True:
        named = isinstance(point.get("select"), dict) and point["select"].get("$action")
        return "write" if named or _unnamed_read(config, entity) else None
    if writes and body.get("kind") == "multipart" and _binary_fields(point):
        return "parts"
    return None


def _unnamed_read(config, entity):
    points = vs.getpath(config, ["entity", entity, "op", "load", "points"])
    return any(isinstance(p, dict) and p.get("active") is not False and
               not (p.get("select") or {}).get("$action") and
               (p.get("response") or {}).get("kind") == "raw" and
               (p.get("response") or {}).get("binary") is True for p in points or [])


def _binary_fields(point):
    fields = vs.getpath(point, ["body", "fields"])
    return [f["name"] for f in fields or [] if isinstance(f, dict) and f.get("binary") is True
            and isinstance(f.get("name"), str)]


def _slot_key(entity, eid, slot):
    return (entity, str(eid), slot)


def _seed_bytes(value):
    if isinstance(value, str):
        return value.encode("utf-8")
    if isinstance(value, (bytes, bytearray, memoryview)):
        return bytes(value)
    if isinstance(value, list):
        return bytes(int(b) & 255 for b in value)
    return b""


def _describe(stored):
    return {"size": len(stored["data"]), "type": stored["type"], "etag": stored["etag"]}


# The strong etag and the digest, computed once.
def _tagged(stored):
    if "etag" not in stored:
        sum256 = hashlib.sha256(stored["data"]).digest()
        stored.setdefault("digest", "sha-256=:" + base64.b64encode(sum256).decode("ascii") + ":")
        stored["etag"] = '"' + sum256[:16].hex() + '"'
    return stored


def _stored(data, mtype):
    return _tagged({"data": data, "type": mtype or "application/octet-stream"})


# The far end of uploads in parts, where this SDK has their plugin.
def _parts_far(ctx):
    seam = getattr(ctx.client, "_binary", None)
    plugin = None if seam is None else seam._plugins.get("session-parts")
    return None if plugin is None else plugin.far


# The whole request body as bytes, copied: the caller keeps its own buffer.
def _body_bytes(body):
    if body is None:
        return b""
    if isinstance(body, str):
        return body.encode("utf-8")
    if isinstance(body, (bytes, bytearray, memoryview)):
        return bytes(body)
    if is_stream(body):
        chunks = []
        while True:
            chunk = body.read(65536)
            if not chunk:
                return b"".join(chunks)
            chunks.append(chunk if isinstance(chunk, bytes) else bytes(chunk))
    return join_pieces(body) if read_once(body) else str(body).encode("utf-8")


def _header(headers, name):
    if not isinstance(headers, dict):
        return ""
    for key, val in headers.items():
        if name == str(key).lower():
            return str(val)
    return ""


def _etags(header):
    return [tag.strip() for tag in header.split(",") if tag.strip()]


# The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), or 0.
def _precondition(stored, headers, read):
    if_match = _header(headers, "if-match").strip()
    if if_match and not (stored is not None and any(
            tag == "*" or tag == stored["etag"] for tag in _etags(if_match))):
        return 412
    if_none = _header(headers, "if-none-match").strip()
    if if_none and stored is not None:
        for tag in _etags(if_none):
            if tag == "*" or _weakless(tag) == _weakless(stored["etag"]):
                return 304 if read else 412
    return 0


def _weakless(tag):
    return tag[2:] if tag.startswith("W/") else tag


# One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`: its bounds, "none"
# when it cannot be satisfied, or None to answer the whole, as a server may.
def _range_of(header, size):
    m = _RANGE.match(header or "")
    if m is None or (m.group(1) == "" and m.group(2) == ""):
        return None
    if m.group(1) == "":
        last = int(m.group(2))
        if last == 0 or size == 0:
            return "none"
        return max(size - last, 0), size - 1
    start = int(m.group(1))
    end = int(m.group(2)) if m.group(2) != "" else size - 1
    if size <= start:
        return "none"
    if end < start:
        return None
    return start, min(end, size - 1)


# An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
# match what arrived.
def _digest_holds(header, data):
    for alg, fn in (("sha-256", hashlib.sha256), ("sha-512", hashlib.sha512)):
        m = re.search(r"(?:^|,)\s*" + alg + r"\s*=\s*:([^:]*):", header or "", re.I)
        if m is not None:
            return m.group(1) == base64.b64encode(fn(data).digest()).decode("ascii")
    return True


# An answer of bytes, as a body the transport would stream.
def _bytes_answer(status, status_text, headers, data):
    out = {"status": status, "statusText": status_text, "headers": headers}
    if data is not None:
        out["body"] = io.BytesIO(bytes(data))
    return out


def _text_answer(status, status_text, text):
    return _bytes_answer(status, status_text, {"content-type": "text/plain"}, text.encode("utf-8")), None


def _json_answer(status, headers, value):
    typed = {} if value is None else {"content-type": "application/json"}
    data = b"" if value is None else json.dumps(value).encode("utf-8")
    return _bytes_answer(status, "", {**typed, **headers}, data), None


# The parts of a multipart body, each as its name, its type and its bytes.
def _multipart_parts(data, mtype):
    m = _BOUNDARY.search(mtype)
    if m is None:
        return None
    parts = []
    for chunk in data.split(("--" + (m.group(1) or m.group(2))).encode("latin-1"))[1:]:
        if chunk.startswith(b"--"):
            break
        head, found, content = chunk.partition(b"\r\n\r\n")
        text = head[2:].decode("latin-1")
        name, kind = _PART_NAME.search(text), _PART_TYPE.search(text)
        if found and name is not None:
            parts.append((name.group(1), "" if kind is None else kind.group(1).strip(),
                          content[:-2] if content.endswith(b"\r\n") else content))
    return parts


def _iso_time(at):
    day = datetime.fromtimestamp(at // 1000, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")
    return day + ".%03dZ" % (at % 1000)


# When a link ends, as an answer states it there: how many seconds are left
# where the name says so, else a time, as a number where the field holds one.
def _end_stated(path, kind, at):
    if re.search("(?:in|seconds|ttl)$", path, re.I):
        return -int((time.time() * 1000 - at) // 1000)
    return at // 1000 if re.search("NUMBER|INTEGER", str(kind)) else _iso_time(at)


# What a link of the mock's names, and when it ends.
def _link_named(url):
    at = urlsplit(url)
    query = {name: values[0] for name, values in parse_qs(at.query).items()}
    ends = query.get("expires", "")
    return tuple(unquote(part) for part in at.path[1:].split("/")), \
        int(ends) if re.fullmatch("[0-9]{1,15}", ends) else 0, query.get("upload", "")


def _explain_slot(ctx, stored):
    explain = getattr(getattr(ctx, "ctrl", None), "explain", None)
    if isinstance(explain, dict):
        test = explain.get("test") if isinstance(explain.get("test"), dict) else {}
        test["slot"] = _describe(stored)
        explain["test"] = test


def _held(src, key):
    v = vs.getprop(src, key) if src is not None else None
    return v is not None and v != "__UNDEFINED__"


# The value under a dotted record path, as a nested dict.
def _nest(path, value):
    out = value
    for key in reversed(path.split(".")):
        out = {key: out}
    return out
