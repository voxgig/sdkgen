# ProjectName SDK codec test
#
# Every form, multipart and raw point this SDK has, driven through a real
# entity operation against a local listener that decodes what arrives. The
# cases come from the client's own config, so no case names an entity.

import base64
import hashlib
import http.server
import io
import json
import re
import threading
import time
from urllib.parse import unquote_to_bytes

import pytest

from projectname_sdk import ProjectNameSDK
from test.runner import at_home, at_path, credential, signed, signs


PROBE = ProjectNameSDK(at_path({"base": "http://127.0.0.1:1", "auth": {"active": False}}))
CONFIG = PROBE.get_root_ctx().config

RAN = {"ran": 0, "failed": 0}


# pytest's progress dots share stdout, so a suite line starts a line of its own.
def _say(*lines):
    print("\n" + "\n".join(lines))


def _accessors(client):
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


# An upload session entity, by the model fact its class carries.
def _session(accessor):
    return getattr(getattr(PROBE, accessor)(), "BINARY_SESSION", None) is not None


# Headers that state a transfer's length, range or condition. A value of a
# test's own there would spoil it, so a point that requires one goes without.
TRANSFER_HEADERS = ("accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range")

LEFT = []

WRITES = ("create", "update", "patch")

# The operations that may read a slot, in the order the generator asks them.
READERS = ("load", "create", "update", "patch", "remove")


def _label(ename, opname, point):
    return ename + "." + opname + ("" if _action(point) is None else ":" + _action(point))


# An endpoint that answers bytes is read through its slot: its plain call is refused.
def _reads_slot(ops, opname, point):
    return _raw_binary(point.get("response")) and opname == _readers(ops).get(_action(point) or "")


# Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
# sends the body of a write, and reads the answer of a load or a slot.
def _coded():
    out = []
    for ename, entcfg in sorted((CONFIG.get("entity") or {}).items()):
        ops = entcfg.get("op") or {}
        for opname in sorted(ops):
            for point in ops[opname].get("points") or []:
                sends = (point.get("body") or {}).get("kind") in ("form", "multipart", "raw")
                answers = "raw" == (point.get("response") or {}).get("kind")
                if sends or answers:
                    out.append((_label(ename, opname, point),
                                _reads_slot(ops, opname, point) if _raw_binary(point.get("response")) else
                                (sends and opname in WRITES) or (answers and "load" == opname)))
    return out


# The transfer header a call must give to reach an endpoint. The suite has no value for
# one, so it leaves the endpoint out and says so. A call reaches its operation's only
# endpoint, and the only one without an action, whatever it lacks.
def _transfer_header(points, point):
    named = _action(point) is not None
    if 2 > len([one for one in points if named or _action(one) is None]):
        return None
    for arg in (point.get("args") or {}).get("header") or []:
        wire = str(arg.get("orig") or arg["name"])
        if wire.lower() in TRANSFER_HEADERS and \
                arg["name"] in ((point.get("select") or {}).get("exist") or []):
            return wire
    return None


# A value for each path parameter a point names, and each field its
# selector requires.
def _params(point):
    out = {}
    for part in point.get("parts") or []:
        m = re.fullmatch(r"\{(.+)\}", str(part))
        if m is not None:
            out[m.group(1)] = "p1"
    for param in (point.get("args") or {}).get("params") or []:
        if isinstance(param, dict) and isinstance(param.get("name"), str):
            out[param["name"]] = "p1"
    left = [arg["name"] for arg in (point.get("args") or {}).get("header") or []
            if str(arg.get("orig") or arg["name"]).lower() in TRANSFER_HEADERS]
    for key in (point.get("select") or {}).get("exist") or []:
        if key not in left:
            out[key] = "p1"
    return out


def _points(ops, opname):
    return [p for p in (ops.get(opname) or {}).get("points") or [] if p.get("active") is not False]


def _left_out(ops, opname, point):
    return _transfer_header(_points(ops, opname), point) is not None


def _raw_binary(side):
    return "raw" == (side or {}).get("kind") and (side or {}).get("binary") is True


# The operation that reads each slot, by the slot's action: the first that may.
def _readers(ops):
    out = {}
    for opname in READERS:
        for point in _points(ops, opname):
            if _raw_binary(point.get("response")):
                out.setdefault(_action(point) or "", opname)
    return out


# An entity's slots as the generator defines them: by action, the raw binary
# answer that reads it and the raw binary upload that writes it, each with its
# operation. An unnamed upload beside no unnamed read is no slot: it is a
# session's append, or a plain operation's body.
def _entity_slots(ops):
    readers, reads, writes = _readers(ops), {}, {}
    for slot, opname in readers.items():
        for point in _points(ops, opname):
            if _raw_binary(point.get("response")) and slot == (_action(point) or "") and \
                    not _left_out(ops, opname, point):
                reads.setdefault(slot, (opname, point))
    for opname in ("update", "patch", "create"):
        for point in _points(ops, opname):
            slot = _action(point) or ""
            if _raw_binary(point.get("body")) and slot not in writes and ("" != slot or "" in readers):
                writes[slot] = (opname, point)
    return reads, {slot: write for slot, write in writes.items() if not _left_out(ops, *write)}


# The last path argument that every endpoint of a slot asks for, where its operation has
# others: a call without it reaches none of them.
def _lacked_arg(points, point, moves):
    def names(one):
        return [m.group(1) for m in (re.fullmatch(r"\{(.+)\}", str(part)) for part in one.get("parts") or [])
                if m is not None]
    own = [one for one in points if moves(one) and _action(one) == _action(point)]
    shared = [name for name in names(point) if all(name in names(one) for one in own)]
    return shared[-1] if 1 < len(points) and shared else None


# The load a created record is read back by: no action, and a record rather
# than bytes or text.
def _plain_load(ops):
    for point in _points(ops, "load"):
        if _action(point) is None and "raw" != (point.get("response") or {}).get("kind") and \
                not _left_out(ops, "load", point):
            return point
    return None


def _is_slot(table, point):
    return table.get(_action(point) or "", (None, None))[1] is point


# Whether the entity has the point's slot: one by its action, or its own file's by a plain read.
def _has_slot(ops, point):
    return _action(point) is not None or "" in _readers(ops)


def _action(point):
    return (point.get("select") or {}).get("$action")


def _select(point):
    action = _action(point)
    return {} if action is None else {"$action": action}


def _content(name):
    return ("file:" + name + "\u0000ÿ\r\n--").encode("latin-1")


# The data a form or multipart point is sent, and the parts it must arrive as.
def _plan(client, body):
    data = {}
    expect = []
    form = "form" == body.get("kind")
    for field in body.get("fields") or []:
        name = field.get("name")
        if not isinstance(name, str):
            continue
        if field.get("binary") is True:
            mtype = None if form else (field.get("media") or "application/octet-stream")
            data[name] = client.binary.bytes(_content(name),
                                             {"name": "/local/dir/" + name + ".bin", "type": mtype})
            expect.append({"name": name, "value": _content(name)} if form else
                          {"name": name, "file": _content(name),
                           "filename": re.split(r"[\\/]", name)[-1] + ".bin", "type": mtype})
        elif "deepObject" == field.get("style"):
            listed = field.get("list") is True
            data[name] = ["a", "b c"] if listed else {"a": "b c", "d": [{"e": ["f"]}]}
            expect += [{"name": name + at, "value": value} for at, value in (
                (("[]", b"a"), ("[]", b"b c")) if listed else (("[a]", b"b c"), ("[d][0][e][]", b"f")))]
        elif field.get("list") is True:
            data[name] = ["a", "b c"]
            expect += [{"name": name, "value": b"a"}, {"name": name, "value": b"b c"}]
        elif isinstance(field.get("join"), str):
            data[name] = ["a", "b"]
            expect.append({"name": name, "value": ("a" + field["join"] + "b").encode("utf-8")})
        else:
            data[name] = 'v"' + name + "\r\n"
            expect.append({"name": name, "value": ('v"' + name + "\r\n").encode("utf-8")})
    return data, expect


def _multipart(arrived):
    ctype = arrived["headers"].get("content-type", "")
    m = re.search(r"boundary=([^;]+)", ctype)
    assert m is not None, "no boundary in " + ctype
    boundary = m.group(1).encode("latin-1")
    body = arrived["body"]
    assert body.endswith(b"--" + boundary + b"--\r\n"), "the body does not close"
    parts = []
    for chunk in body.split(b"--" + boundary)[1:-1]:
        at = chunk.index(b"\r\n\r\n")
        head = chunk[2:at].decode("latin-1").replace("\r\n", "\n")
        content = chunk[at + 4:-2]
        disp = re.search(r'^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?$',
                         head, re.M)
        assert disp is not None, "a part without a disposition: " + repr(head)
        ctype = re.search(r"^Content-Type: (.*)$", head, re.M)
        if disp.group(2) is None:
            parts.append({"name": disp.group(1), "value": content})
        else:
            parts.append({"name": disp.group(1), "file": content, "filename": disp.group(2),
                          "type": None if ctype is None else ctype.group(1)})
    return parts


def _form(body):
    out = []
    for pair in [p for p in body.split(b"&") if p != b""]:
        name, _, value = pair.partition(b"=")
        out.append({"name": unquote_to_bytes(name.replace(b"+", b" ")).decode("utf-8"),
                    "value": unquote_to_bytes(value.replace(b"+", b" "))})
    return out


def _sent(got, expect):
    names = {e["name"] for e in expect}
    return [g for g in got if g["name"] in names]


def _op(ent, opname, args):
    return getattr(ent, opname)(args)


def _arrived_as(body, arrived, expect):
    if "form" == body["kind"]:
        assert arrived["headers"].get("content-type") == body.get("media")
        assert _sent(_form(arrived["body"]), expect) == expect
    else:
        assert _sent(_multipart(arrived), expect) == expect


# What a slot's read is given for its body beside its path, and the check of what arrives: a
# value for each part it declares, its bytes or text, or one name of JSON.
def _filled(client, opname, point, label):
    body = point.get("body") or {}
    kind = body.get("kind")
    if kind in ("form", "multipart"):
        data, expect = _plan(client, body)
        return data, lambda arrived: _arrived_as(body, arrived, expect)
    if "raw" == kind:
        text = 'text "' + label + '"\n'
        given = client.binary.bytes(_content(label), {"type": body.get("media")}) \
            if body.get("binary") is True else text

        def check(arrived):
            assert arrived["body"] == (_content(label) if body.get("binary") is True else text.encode("utf-8"))
            assert arrived["headers"].get("content-type") == body.get("media")
        return {"$body": given}, check
    if "none" == kind or opname not in WRITES or "`reqdata`" != (point.get("transform") or {}).get("req"):
        def empty(arrived):
            assert "none" != kind or b"" == arrived["body"]
        return {}, empty

    def noted(arrived):
        assert 'v"' + label == json.loads(arrived["body"]).get("codec_note")
    return {"codec_note": 'v"' + label}, noted


def _cases():
    out = []
    acc = _accessors(PROBE)
    entities = CONFIG.get("entity") or {}

    for ename in sorted(entities):
        accessor = acc.get(ename)
        if accessor is None:
            continue
        ops = entities[ename].get("op") or {}
        _reads, slot_writes = _entity_slots(ops)
        for opname in sorted(ops):
            for point in ops[opname].get("points") or []:
                label = _label(ename, opname, point)
                rb = point.get("body") or {}
                rs = point.get("response") or {}
                writes = opname in WRITES

                header = _transfer_header(_points(ops, opname), point)
                if header is not None:
                    if rb.get("kind") in ("form", "multipart", "raw") or "raw" == rs.get("kind"):
                        LEFT.append(label)
                        _say("codec: " + label + " left out, its endpoint requires " + header)
                    continue

                made = "load" != opname and _raw_binary(rs)
                if made and not _reads_slot(ops, opname, point):
                    continue

                if made:
                    def run(client, net, accessor=accessor, opname=opname, point=point, label=label, rs=rs):
                        data, check = _filled(client, opname, point, label)
                        ent = getattr(client, accessor)()
                        ent.match_set({**_params(point), **data})
                        net.answer(rs.get("media"), _content(label))
                        assert _content(label) == _binary(ent, _action(point) or "").bytes()
                        check(net.arrived())
                        with pytest.raises(Exception) as refused:
                            _op(ent, opname, {**_params(point), **_select(point),
                                              **_filled(client, opname, point, label)[0]})
                        assert "binary_sink_required" == getattr(refused.value, "code", None)
                        assert 1 == len(net.arrivals)
                    out.append((label + " sends what the match holds, and reads its answer through a slot", run))

                if not made and rb.get("kind") in ("form", "multipart") and writes:
                    def run(client, net, accessor=accessor, opname=opname, point=point, rb=rb):
                        data, expect = _plan(client, rb)
                        net.answer("application/json", b'{"id":"p1"}')
                        _op(getattr(client, accessor)(), opname,
                            {**_params(point), **_select(point), **data})
                        _arrived_as(rb, net.arrived(), expect)
                    out.append((label + " sends a " + rb["kind"] + " body", run))

                # An upload session's append is its driver's, not a slot.
                slot = _is_slot(slot_writes, point)
                if "raw" == rb.get("kind") and writes and (slot or not made) and not _session(accessor):
                    def run(client, net, accessor=accessor, opname=opname, point=point, rb=rb,
                            label=label, slot=slot):
                        net.answer("application/json", b'{"id":"p1"}')
                        ent = getattr(client, accessor)()
                        ent.data_set(_params(point))
                        ent.match_set(_params(point))
                        if rb.get("binary") is True and not slot:
                            _op(ent, opname, {**_params(point), **_select(point),
                                              "$body": client.binary.bytes(_content(label), {"type": rb.get("media")})})
                            assert net.arrived()["body"] == _content(label)
                        elif rb.get("binary") is True:
                            got = ent.binary(*([] if _action(point) is None else [_action(point)])) \
                                .put(client.binary.bytes(_content(label), {"type": rb.get("media")}))
                            assert got is ent
                            assert net.arrived()["body"] == _content(label)
                        else:
                            text = 'text "' + label + '"\n'
                            _op(ent, opname, {**_select(point), "$body": text})
                            assert net.arrived()["body"].decode("utf-8") == text
                        assert net.arrived()["headers"].get("content-type") == rb.get("media")
                    kind = "binary" if rb.get("binary") is True else "text"
                    out.append((label + " sends a raw " + kind + " body", run))

                if "raw" == rb.get("kind") and writes:
                    def run(client, net, accessor=accessor, opname=opname, point=point, made=made, rs=rs):
                        bounded = ProjectNameSDK(at_path({"base": at_home(client.options).get("base"),
                                                          "auth": {"active": False},
                                                          "limit": {"buffer": 1024}}))
                        net.answer(*((rs.get("media"), b"MADE") if made else ("application/json", b'{"id":"p1"}')))
                        ent = getattr(bounded, accessor)()
                        ent.data_set(_params(point))

                        def send(stream):
                            if not made:
                                return _op(ent, opname, {**_params(point), **_select(point), "$body": stream})
                            ent.match_set({**_params(point), "$body": stream})
                            return _binary(ent, _action(point) or "").bytes()
                        stream = _Counting(64)
                        with pytest.raises(Exception) as refused:
                            send(stream)
                        assert "binary_too_large" == getattr(refused.value, "code", None)
                        assert "client.binary.stream(" in str(refused.value)
                        assert stream.reads <= 4 and stream.closed
                        assert 0 == len(net.arrivals)
                        send(_Counting(2))
                        assert 1024 == len(net.arrived()["body"])
                    out.append((label + " refuses a bare stream past limit.buffer, read no further", run))

                lacked = {
                    "read": _raw_binary(rs) and _lacked_arg(
                        _points(ops, opname), point, lambda one: _raw_binary(one.get("response"))),
                    "write": slot and not _session(accessor) and _lacked_arg(
                        _points(ops, opname), point, lambda one: _raw_binary(one.get("body"))),
                }
                for way, name in [(way, name) for way, name in lacked.items() if name]:
                    def run(client, net, accessor=accessor, point=point, rb=rb, label=label, way=way, name=name):
                        ent = getattr(client, accessor)()
                        ent.match_set({k: v for k, v in _params(point).items() if k != name})
                        handle = _binary(ent, _action(point) or "")
                        with pytest.raises(Exception) as refused:
                            handle.bytes() if "read" == way else handle.put(
                                client.binary.bytes(_content(label), {"type": rb.get("media")}))
                        assert "point_no_match" == getattr(refused.value, "code", None)
                        assert name in str(refused.value)
                        assert 0 == len(net.arrivals)
                    out.append((label + " names the path argument that a " + way +
                                " of its slot lacks, and asks for nothing", run))

                if "raw" == rs.get("kind") and "load" == opname:
                    def run(client, net, accessor=accessor, point=point, rs=rs, label=label):
                        ent = getattr(client, accessor)()
                        ent.data_set(_params(point))
                        ent.match_set(_params(point))
                        if rs.get("binary") is True:
                            net.answer(rs.get("media"), _content(label))
                            got = ent.binary(*([] if _action(point) is None else [_action(point)])) \
                                .bytes()
                            assert got == _content(label)
                            with pytest.raises(Exception) as refused:
                                ent.load({**_params(point), **_select(point)})
                            assert "binary_sink_required" == getattr(refused.value, "code", None)
                        else:
                            net.answer(rs.get("media"), ("café " + label).encode("utf-8"))
                            explain = {}
                            got = ent.load({**_params(point), **_select(point)}, {"explain": explain})
                            assert got is ent
                            assert ent.data_get().get("$body") == "café " + label
                            assert explain["result"]["text"] == "café " + label
                    kind = "binary" if rs.get("binary") is True else "text"
                    out.append((label + " reads a raw " + kind + " body", run))
    return out + _store_cases(acc, entities)


# A bare caller stream, handed out 512 bytes a read.
class _Counting:
    def __init__(self, chunks):
        self.left = chunks
        self.reads = 0
        self.closed = False

    def read(self, _size=-1):
        self.reads += 1
        if 0 == self.left:
            return b""
        self.left -= 1
        return bytes(512)

    def close(self):
        self.closed = True


def _offline(ename, accessor, point, seeds=None):
    testopts = {"entity": {ename: {"p1": _params(point)}}}
    if seeds is not None:
        testopts["binary"] = {ename: {"p1": seeds}}
    client = ProjectNameSDK.test(testopts)
    ent = getattr(client, accessor)()
    ent.data_set(_params(point))
    ent.match_set(_params(point))
    return client, ent


def _binary(ent, slot):
    return ent.binary(*([] if "" == slot else [slot]))


def _store(client):
    feature = next(f for f in client.features if "test" == getattr(f, "name", None))
    return feature


# The test feature's byte store, offline: the record never holds a slot's
# bytes, and a slot is read back as it was written.
def _store_cases(acc, entities):
    out = []
    for ename in sorted(entities):
        accessor = acc.get(ename)
        if accessor is None:
            continue
        ops = entities[ename].get("op") or {}
        reads, writes = _entity_slots(ops)

        if reads:
            def run(client, net, accessor=accessor):
                ent = getattr(client, accessor)()
                ent.data_set({"title": "kept"})
                with pytest.raises(Exception) as refused:
                    ent.data_set({"title": "lost", "meta": {"file": client.binary.bytes(b"x")}})
                assert "binary_source_refused" == getattr(refused.value, "code", None)
                assert "meta.file" in str(refused.value)
                assert {"title": "kept"} == ent.data_get()
            out.append((ename + ": data_set() refuses a binary source, and keeps the record it had", run))

        for slot in sorted(reads):
            reader, point = reads[slot]

            def run(client, net, ename=ename, accessor=accessor, point=point, slot=slot):
                _c, ent = _offline(ename, accessor, point)
                with pytest.raises(Exception) as missing:
                    _binary(ent, slot).bytes()
                assert 404 == getattr(missing.value, "status", None)
                _c, seeded = _offline(ename, accessor, point, {slot or "$body": {
                    "data": "seed\u0000" + slot, "type": (point.get("response") or {}).get("media")}})
                assert ("seed\u0000" + slot).encode("utf-8") == _binary(seeded, slot).bytes()
            out.append((ename + ': slot "' + slot + '" never written answers 404, and a seeded one its bytes', run))

            if slot not in writes:
                continue
            opname, wpoint = writes[slot]

            def run(client, net, ename=ename, accessor=accessor, rpoint=point, point=wpoint, slot=slot):
                tclient, ent = _offline(ename, accessor, point)
                ent.match_set({**_params(rpoint), **_params(point)})
                data = _content("offline " + slot)
                got = _binary(ent, slot).put(tclient.binary.bytes(
                    data, {"type": (point.get("body") or {}).get("media")}))
                assert got is ent
                assert data == _binary(ent, slot).bytes()
                assert "offline" not in json.dumps(ent.data_get(), default=str)
                desc = _store(tclient).slots()[ename]["p1"][slot]
                assert ["etag", "size", "type"] == sorted(desc) and len(data) == desc["size"]
            out.append((ename + "." + opname + ': slot "' + slot + '" round-trips offline, outside the record', run))

            if "load" != reader:
                continue

            def run(client, net, ename=ename, accessor=accessor, rpoint=point, wpoint=wpoint, slot=slot):
                _mock_table(ename, accessor, slot, rpoint, wpoint)
            out.append((ename + ': slot "' + slot + '" answers each range and condition at the mock transport', run))

        # A raw binary body that is no slot is the operation's own: in test
        # mode it answers as declared, a record or text, and no bytes are kept.
        for opname in ("create", "update", "patch"):
            for point in _points(ops, opname):
                if not _raw_binary(point.get("body")) or _has_slot(ops, point) or \
                        _session(accessor) or _left_out(ops, opname, point):
                    continue

                def run(client, net, ename=ename, accessor=accessor, opname=opname, point=point):
                    tclient = ProjectNameSDK.test({"entity": {ename: {"p1": _params(point)}}})
                    ent = getattr(tclient, accessor)()
                    if "create" != opname:
                        ent.data_set(_params(point))
                        ent.match_set(_params(point))
                    got = _op(ent, opname, {**_params(point), **_select(point), "$body": tclient.binary.bytes(
                        _content("plain " + opname), {"type": (point.get("body") or {}).get("media")})})
                    assert got is ent
                    record = ent.data_get()
                    assert isinstance(record, dict), record
                    if "raw" != (point.get("response") or {}).get("kind"):
                        assert record.get("id") is not None, record
                    assert "plain " not in json.dumps(record, default=str)
                    assert {} == (_store(tclient).slots().get(ename) or {})
                out.append((ename + "." + opname + ": a plain raw binary body answers a record offline", run))

        for point in (ops.get("create") or {}).get("points") or []:
            rb = point.get("body") or {}
            if "multipart" != rb.get("kind") or _raw_binary(point.get("response")) or \
                    _left_out(ops, "create", point):
                continue

            def run(client, net, ename=ename, accessor=accessor, point=point):
                tclient = ProjectNameSDK.test({"entity": {ename: {}}})
                with pytest.raises(Exception) as refused:
                    getattr(tclient, accessor)().create(
                        {**_params(point), **_select(point), "title": tclient.binary.bytes(b"x")})
                assert "binary_source_refused" == getattr(refused.value, "code", None)
                assert '"title"' in str(refused.value)
            out.append((ename + ".create: a source in a field that is not binary is refused before validate", run))

            load = _plain_load(ops)
            if load is not None and "raw" != (point.get("response") or {}).get("kind"):
                def run(client, net, accessor=accessor, point=point, load=load):
                    ent = getattr(ProjectNameSDK.test(), accessor)()
                    carried = {k: v for k, v in _params(load).items() if k != "id"}
                    ent.create({**carried, **_params(point), **_select(point), "title": "kept"})
                    ent.load({**_params(load), "id": ent.data_get()["id"]})
                    assert "kept" == ent.data_get().get("title")
                out.append((ename + ".create: a record created where nothing was seeded is kept", run))

            for field in rb.get("fields") or []:
                name = field.get("name")
                if field.get("binary") is not True or name not in reads:
                    continue

                def run(client, net, ename=ename, accessor=accessor, point=point, name=name,
                        field=field, readpoint=reads[name][1]):
                    tclient = ProjectNameSDK.test({"entity": {ename: {}}})
                    data = _content("part " + name)
                    ent = getattr(tclient, accessor)()
                    ent.create({**_params(point), **_select(point),
                                name: tclient.binary.bytes(data, {"type": field.get("media")})})
                    made = ent.data_get()
                    assert "part " not in json.dumps(made, default=str)
                    ent.match_set({p: made.get(p, made.get("id")) for p in _params(readpoint)})
                    assert data == _binary(ent, name).bytes()
                out.append((ename + '.create: multipart field "' + name + '" fills its slot offline', run))
    return out


def _sha256(data):
    return "sha-256=:" + base64.b64encode(hashlib.sha256(data).digest()).decode("ascii") + ":"


# The test feature's byte store, asked directly at the mock transport.
def _mock_table(ename, accessor, slot, readpoint, writepoint):
    key = slot or "$body"
    client = ProjectNameSDK.test({
        "entity": {ename: {"p1": _params(readpoint), "p2": {}}},
        "binary": {ename: {"p1": {key: {"data": "0123456789", "type": "text/plain"}}}},
    })
    # A route with no path parameter names the one record held, so a record
    # not held is asked of a client that holds none.
    bare = ProjectNameSDK.test({"entity": {ename: {}}})

    def ask(method, headers=None, body=None, rid="p1"):
        opname, point = ("load", readpoint) if "GET" == method else ("update", writepoint)
        match = {param: rid for param in _params(point)}
        in_path = any(str(part).startswith("{") for part in point.get("parts") or [])
        held = client if "p1" == rid or in_path else bare
        utility = held.get_utility()
        ctx = utility.make_context({"opname": opname, "ctrl": {}, "reqmatch": match,
                                    "reqdata": match, "entity": getattr(held, accessor)()},
                                   held.get_root_ctx())
        ctx.point = point
        fetchdef = {"method": method, "headers": dict(headers or {})}
        if body is not None:
            fetchdef["body"] = body
        res, err = utility.fetcher(ctx, "http://mock.test/", fetchdef)
        assert err is None, err
        return res

    def check(method, status, headers=None, body=None, rid="p1", want=None, tags=None):
        res = ask(method, headers, body, rid)
        assert status == res["status"], (method, headers, res["status"])
        for name, value in (tags or {}).items():
            assert value == str((res.get("headers") or {}).get(name)), (method, headers, name, res)
        if "GET" == method and 200 <= status < 300:
            assert want == res["body"].read(), (headers, want)
        return res

    first = check("GET", 200, want=b"0123456789", tags={
        "content-length": "10", "accept-ranges": "bytes", "content-type": "text/plain",
        "repr-digest": _sha256(b"0123456789")})
    etag = first["headers"]["etag"]
    assert 34 == len(etag) and etag.startswith('"')
    whole = b"0123456789"
    for headers, status, want, tags in [
        ({"range": "bytes=2-4"}, 206, b"234", {"content-range": "bytes 2-4/10", "content-length": "3"}),
        ({"range": "bytes=7-"}, 206, b"789", {"content-range": "bytes 7-9/10"}),
        ({"range": "bytes=-3"}, 206, b"789", {"content-range": "bytes 7-9/10"}),
        ({"range": "bytes=8-20"}, 206, b"89", {"content-range": "bytes 8-9/10"}),
        ({"range": "bytes=-20"}, 206, whole, {"content-range": "bytes 0-9/10"}),
        ({"range": "bytes=10-"}, 416, None, {"content-range": "bytes */10"}),
        ({"range": "bytes=-0"}, 416, None, {"content-range": "bytes */10"}),
        ({"range": "bytes=4-2"}, 200, whole, {"content-length": "10"}),
        ({"range": "bytes=0-1,4-5"}, 200, whole, {"content-length": "10"}),
        ({"if-none-match": etag}, 304, None, {"etag": etag}),
        ({"if-none-match": '"other", W/' + etag}, 304, None, None),
        ({"if-none-match": '"other"'}, 200, whole, None),
        ({"if-match": '"other"'}, 412, None, None),
        ({"if-match": etag}, 200, whole, None),
        ({"if-match": "W/" + etag}, 412, None, None),
        ({"range": "bytes=0-0", "if-range": '"other"'}, 200, whole, None),
        ({"range": "bytes=0-0", "if-range": etag}, 206, b"0", None),
    ]:
        check("GET", status, headers, want=want, tags=tags)
    check("GET", 404, rid="p2")
    check("GET", 404, {"if-match": "*"}, rid="p2")

    check("PUT", 412, {"if-match": '"other"'}, b"\x00\xff\x01")
    check("PUT", 412, {"if-none-match": "*"}, b"\x00\xff\x01")
    check("PUT", 400, {"repr-digest": "sha-256=:AAAA:"}, b"\x00\xff\x01")
    check("PUT", 404, None, b"\x00\xff\x01", rid="p9")
    put = check("PUT", 200, {"content-type": "image/png", "if-match": etag}, b"\x00\xff\x01")
    assert etag != put["headers"]["etag"]
    check("GET", 200, want=b"\x00\xff\x01",
          tags={"content-type": "image/png", "etag": put["headers"]["etag"]})
    check("PUT", 200, {"repr-digest": _sha256(b"abc")}, io.BytesIO(b"abc"))
    check("GET", 200, want=b"abc")

    described = json.dumps(_store(client).slots())
    assert "abc" not in described and "0123456789" not in described


CASES = _cases()


class _Net:
    def __init__(self):
        self.reply = {}
        self.arrivals = []

    def answer(self, mtype, body):
        self.reply = {"type": mtype, "body": body}

    def arrived(self):
        assert 0 < len(self.arrivals), "nothing arrived"
        return self.arrivals[-1]


NET = _Net()


class _Handler(http.server.BaseHTTPRequestHandler):
    def _any(self):
        length = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(length) if 0 < length else b""
        NET.arrivals.append({"method": self.command, "url": self.path, "body": body,
                             "headers": {k.lower(): v for k, v in self.headers.items()}})
        reply = NET.reply.get("body") or b""
        self.send_response(NET.reply.get("status") or 200)
        self.send_header("content-type", NET.reply.get("type") or "application/json")
        self.send_header("content-length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _any

    def log_message(self, *args):
        pass


# For every test: the tally is printed where the suite drives no case too.
@pytest.fixture(scope="module", autouse=True)
def base():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    yield "http://127.0.0.1:" + str(server.server_address[1])
    server.shutdown()
    server.server_close()
    _say("codec: ran " + str(RAN["ran"]) + " case(s), " + str(RAN["failed"]) + " failed")


def test_this_sdk_has_a_point_to_drive():
    coded = _coded()
    assert 0 < len(coded), "no form, multipart or raw point was found"
    missed = [label for label, driven in coded if driven and label not in LEFT and
              not any(name.startswith(label + " ") for name, _run in CASES)]
    assert [] == missed, "no case drives these"
    if not any(driven for _name, driven in coded):
        pytest.skip("the suite sends what a write sends and reads what a load or a slot reads, so it drives none of " +
                    ", ".join(label for label, _driven in coded))


@pytest.mark.parametrize("name,run", CASES, ids=[c[0] for c in CASES])
def test_codec(base, name, run):
    RAN["ran"] += 1
    NET.arrivals.clear()
    NET.reply = {}
    try:
        run(ProjectNameSDK(at_path({"base": base, "auth": {"active": False}})), NET)
    except BaseException:
        RAN["failed"] += 1
        raise


ORIGIN_SECRET = "ORIGIN-SECRET-w2e3r4t5"
CAPABILITY = "CAPSIG-q1w2e3r4t5"


class _Origins:
    def __init__(self):
        self.arrivals = []
        self.far = ""
        self.lock = threading.Lock()

    def landed(self):
        with self.lock:
            return list(self.arrivals)

    def places(self):
        return ",".join(a["where"] + " " + a["path"] for a in self.landed())


def _origin_handler(origins, where):
    class Handler(http.server.BaseHTTPRequestHandler):
        def _any(self):
            length = int(self.headers.get("content-length") or 0)
            if "chunked" == (self.headers.get("transfer-encoding") or "").lower():
                body = b""
                while True:
                    size = int(self.rfile.readline().strip() or b"0", 16)
                    if 0 == size:
                        self.rfile.readline()
                        break
                    body += self.rfile.read(size)
                    self.rfile.readline()
            else:
                body = self.rfile.read(length) if 0 < length else b""
            path = self.path.split("?")[0]
            with origins.lock:
                origins.arrivals.append({"where": where, "path": path, "url": self.path,
                                         "method": self.command, "body": body,
                                         "headers": {k.lower(): v for k, v in self.headers.items()}})
            # A slot's own path is sent to the other origin, as a store's
            # signed URL would be, with the status the case asks for.
            hop = {"/dl-out": (302, origins.far + "/file?sig=" + CAPABILITY + "&x=1"),
                   "/dl-in": (302, "/file"), "/up-out": (307, origins.far + "/up"),
                   "/up-in": (307, "/up-landed"), "/up-landed": None, "/file": None}.get(
                path, (int(self.headers.get("x-hop") or 302), origins.far + "/far?sig=" + CAPABILITY))
            if "api" == where and hop is not None:
                self.send_response(hop[0])
                self.send_header("location", hop[1])
                self.send_header("content-length", "0")
                self.end_headers()
                return
            reply = b"FAR-BYTES" if "/far" == path and "GET" == self.command else \
                b"{}" if "GET" != self.command else b"BYTES"
            self.send_response(200)
            self.send_header("content-type", self.headers.get("x-want") or "application/octet-stream")
            self.send_header("content-length", str(len(reply)))
            self.end_headers()
            self.wfile.write(reply)

        do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _any

        def log_message(self, *args):
            pass
    return Handler


def _serve(handler):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, "http://127.0.0.1:" + str(server.server_address[1])


# A live client, and a context to call its fetcher with directly.
# Retry, where this SDK carries it: it repeats no refusal.
RETRY = {"retry": {"active": True, "delay": {"min": 1}}} if "retry" in (CONFIG.get("feature") or {}) else {}


def _live(base, binary=None, feature=None):
    options = {"base": base, "auth": {"active": False}, "clean": {"values": [ORIGIN_SECRET]},
               "feature": dict(feature or {})}
    if binary is not None:
        options["feature"]["binary"] = binary
    client = ProjectNameSDK(at_path(options))

    def at(raw=True):
        ctx = client.get_utility().make_context({"opname": "load", "ctrl": {}},
                                                client.get_root_ctx())
        ctx.point = {"response": {"kind": "raw", "binary": True}} if raw else None
        return ctx
    return client, at


def _fetch(ctx, url, method="GET", body=None, transfer=None, extra=None):
    fetchdef = {"method": method, "headers": {"authorization": "Bearer " + ORIGIN_SECRET,
                                              "x-api-key": ORIGIN_SECRET}}
    if body is not None:
        fetchdef["body"] = body
    if transfer is not None:
        fetchdef["transfer"] = transfer
    fetchdef.update(extra or {})
    return ctx.utility.fetcher(ctx, url, fetchdef)


def _body(res):
    body = (res or {}).get("body")
    if callable(getattr(body, "read", None)):
        chunks = []
        while True:
            chunk = body.read(65536)
            if not chunk:
                return b"".join(chunks)
            chunks.append(chunk)
    return body.encode("utf-8") if isinstance(body, str) else body


def _read():
    return {"slot": "file", "direction": "read"}


def _write():
    return {"slot": "file", "direction": "write"}


# The rule for other origins: at the fetcher itself (an API and another
# origin on one machine, the API redirecting to the other by path), then
# through each slot's handle.
def test_binary_origins():
    slots = _origin_slots()
    # Without a slot the fetcher's half still runs, uncounted.
    if not slots:
        _say("binary: origins skipped, this SDK declares no binary slot",
             "binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)")
    lack = [why for way, why in (("read", "no read slot to follow"), ("write", "no write slot to refuse"))
            if not any(way == s[4] for s in slots)]
    if slots and lack:
        _say("binary: origins has " + " and ".join(lack))
    counts = {"refused": 0, "followed": 0, "leaked": 0}
    origins = _Origins()
    other, other_base = _serve(_origin_handler(origins, "other"))
    api, api_base = _serve(_origin_handler(origins, "api"))
    origins.far = other_base.replace("127.0.0.1", "localhost")
    try:
        _fetcher_origins(origins, api_base, counts)
        _handle_origins(origins, api_base, counts, slots)
    finally:
        api.shutdown()
        other.shutdown()
        api.server_close()
        other.server_close()
        if slots:
            _say("binary: origins refused " + str(counts["refused"]) + " redirect(s), followed " +
                 str(counts["followed"]) + ", leaked " + str(counts["leaked"]) + " credential(s)")


# The credential where a listener may see it: where this API's own auth puts
# it (a header, a Basic pair, a cookie, the query), or in the header these
# cases set, which is all an API declaring no auth carries.
def _carries(a):
    if ORIGIN_SECRET in json.dumps(a["headers"]) or ORIGIN_SECRET in a["url"]:
        return True
    basic = re.match(r"(?i)basic\s+(\S+)", a["headers"].get("authorization", ""))
    if basic is None:
        return False
    try:
        pair = base64.b64decode(basic.group(1) + "==")
    except ValueError:
        return False
    return ORIGIN_SECRET.encode("utf-8") in pair


def _no_leak(origins, counts):
    for a in origins.landed():
        if "other" == a["where"] and _carries(a):
            counts["leaked"] += 1
            raise AssertionError("the other origin received a credential: " + repr(a["headers"]))


def _refused_by(err, says, counts):
    assert "binary_redirect_refused" == getattr(err, "code", None), err
    assert says in str(err), str(err)
    assert CAPABILITY not in str(err)
    counts["refused"] += 1


def _fetcher_origins(origins, api, counts):
    from projectname_sdk.utility.transfer import hop_refusal

    # O1 a download follows to another origin, bare, and masks the capability.
    origins.arrivals.clear()
    _client, at = _live(api)
    ctx = at()
    res, err = _fetch(ctx, api + "/dl-out", transfer=_read())
    assert err is None and 200 == res["status"] and b"BYTES" == _body(res), err
    assert "api /dl-out,other /file" == origins.places()
    _no_leak(origins, counts)
    cleaned = str(ctx.utility.clean(ctx, "went to " + origins.far + "/file?sig=" + CAPABILITY + "&x=1"))
    assert CAPABILITY not in cleaned, cleaned
    counts["followed"] += 1

    # O2 a request that is not a transfer keeps the rule it had.
    origins.arrivals.clear()
    _client, at = _live(api)
    ctx = at(False)
    res, err = _fetch(ctx, api + "/dl-out")
    assert err is None and 200 == res["status"], err
    assert CAPABILITY in str(ctx.utility.clean(ctx, "sig=" + CAPABILITY))
    res, err = _fetch(ctx, api + "/up-out", "PUT", b"UP")
    assert err is None and 307 == res["status"], (res, err)

    # O3 an upload never follows to another origin.
    _client, at = _live(api, feature=RETRY)
    for body, transfer in ((b"UP", _write()), (io.BytesIO(b"UP"), _write()), (b"UP", _read())):
        origins.arrivals.clear()
        _res, err = _fetch(at(), api + "/up-out", "PUT", body, transfer)
        _refused_by(err, "an upload never follows a redirect to another origin", counts)
        assert "api /up-out" == origins.places()

    # O4 an upload follows to a listed host, bare.
    origins.arrivals.clear()
    _client, at = _live(api, {"hosts": ["localhost"]})
    res, err = _fetch(at(), api + "/up-out", "PUT", b"UP", _write())
    assert err is None and 200 == res["status"], err
    landed = origins.landed()
    assert 2 == len(landed) and "other" == landed[1]["where"] and b"UP" == landed[1]["body"]
    _no_leak(origins, counts)
    counts["followed"] += 1

    # O5 a stream with no fresh body is not sent again.
    origins.arrivals.clear()
    _client, at = _live(api)
    _res, err = _fetch(at(), api + "/up-in", "PUT", io.BytesIO(b"UP"), _write())
    _refused_by(err, "cannot be sent again", counts)
    assert "api /up-in" == origins.places()

    # O6 a stream is sent again from reopen on the same origin.
    origins.arrivals.clear()
    reopened = []

    def reopen():
        reopened.append(1)
        return io.BytesIO(b"UP")
    res, err = _fetch(at(), api + "/up-in", "PUT", io.BytesIO(b"UP"), _write(), {"reopen": reopen})
    assert err is None and 200 == res["status"] and 1 == len(reopened), err
    landed = origins.landed()
    assert "api /up-in,api /up-landed" == origins.places()
    assert b"UP" == landed[0]["body"] and b"UP" == landed[1]["body"]
    assert ORIGIN_SECRET in landed[1]["headers"].get("authorization", "")
    counts["followed"] += 1

    # O7 a download follows only to a listed host when hosts names any.
    origins.arrivals.clear()
    _client, at = _live(api, {"hosts": ["cdn.example.com"]})
    _res, err = _fetch(at(), api + "/dl-out", transfer=_read())
    _refused_by(err, "not one the binary feature's hosts option names", counts)
    assert "api /dl-out" == origins.places()

    # O8 the hop rule itself.
    _client, at = _live(api, {"hosts": ["files.example.com"]})
    listed = at()
    for ctx, transfer, src, dst, refused in [
        (None, _read(), "https://api.example.com/a", "https://cdn.example.net/b", False),
        (None, _read(), "https://api.example.com/a", "http://cdn.example.net/b", True),
        (None, _read(), "https://api.example.com/a", "http://api.example.com/b", True),
        (None, _read(), "https://127.0.0.1:1/a", "http://localhost:2/b", True),
        (None, _read(), "http://api.example.com/a", "http://cdn.example.net/b", True),
        (None, _read(), "https://api.example.com/a", "ftp://cdn.example.net/b", True),
        (None, _read(), "http://127.0.0.1:1/a", "http://localhost:2/b", False),
        (listed, _read(), "http://api.example.com/a", "http://files.example.com/b", False),
        (listed, _read(), "https://api.example.com/a", "http://files.example.com/b", True),
        (None, _write(), "https://api.example.com/a", "https://cdn.example.net/b", True),
        (None, _write(), "https://api.example.com/a", "https://api.example.com/b", False),
    ]:
        why = hop_refusal(ctx, transfer, {}, src, dst)
        assert refused == (why is not None), (transfer, src, dst, why)


# The raw binary slots, read and written, that another origin can be tried with. A read
# that sends data is tried by a 303, which drops its body, and by a 307, which keeps it.
def _origin_slots():
    probe = ProjectNameSDK(at_path({"base": "http://127.0.0.1:1", "auth": {"active": False}}))
    acc = _accessors(probe)
    slots = []
    for ename in sorted(CONFIG.get("entity") or {}):
        if ename not in acc or _session(acc[ename]):
            continue
        ops = CONFIG["entity"][ename].get("op") or {}
        reads, writes = _entity_slots(ops)
        for opname in ("load", "update", "patch", "create", "remove"):
            for point in _points(ops, opname):
                slot = (acc[ename], _action(point) or "", opname, point)
                if _is_slot(reads, point) and opname == reads[slot[1]][0]:
                    slots.append((*slot, "read", 302 if "load" == opname else 303))
                    if "load" != opname and _filled(probe, opname, point, "origin")[0]:
                        slots.append((*slot, "send", 307))
                if "load" != opname and _is_slot(writes, point):
                    slots.append((*slot, "write", 307))
    return slots


def _handle_origins(origins, api, counts, slots):
    for accessor, slot, opname, point, way, hop in slots:
        origins.arrivals.clear()
        want = "application/json" if "write" == way else (point.get("response") or {}).get("media")
        opts = {"base": api, **credential(ORIGIN_SECRET, ORIGIN_SECRET),
                "clean": {"values": [ORIGIN_SECRET]},
                "headers": {"authorization": "Bearer " + ORIGIN_SECRET, "x-want": want, "x-hop": str(hop)},
                "feature": RETRY}
        # A signer refuses a form it cannot hash, so there the header is the credential.
        unsigned = "multipart" == (point.get("body") or {}).get("kind") and signs(opts)
        client = ProjectNameSDK(at_path({**opts, "auth": {"active": False}} if unsigned else signed(opts)))
        ent = getattr(client, accessor)()
        ent.data_set(_params(point))
        ent.match_set({**_params(point), **({} if "write" == way or "load" == opname else
                                            _filled(client, opname, point, "origin")[0])})
        handle = _binary(ent, slot)
        explain = {}
        if "read" == way:
            got = handle.bytes(None, {"explain": explain})
            assert b"FAR-BYTES" == got
            landed = origins.landed()
            assert ["api", "other"] == [a["where"] for a in landed]
            assert ("GET", b"") == (landed[1]["method"], landed[1]["body"])
            assert _carries(landed[0])
            _no_leak(origins, counts)
            counts["followed"] += 1
            continue
        with pytest.raises(Exception) as refused:
            if "send" == way:
                handle.bytes(None, {"explain": explain})
            else:
                handle.put(client.binary.bytes(b"UP", {"type": (point.get("body") or {}).get("media")}),
                           None, {"explain": explain})
        assert "binary_redirect_refused" == getattr(refused.value, "code", None), refused.value
        assert ["api"] == [a["where"] for a in origins.landed()]
        assert explain, "the explain record is empty"
        raw = json.dumps({"err": str(refused.value), "repr": repr(refused.value),
                          "explain": explain}, default=str)
        assert CAPABILITY not in raw, raw
        counts["refused"] += 1


# Section 3's limit listener: each path stalls a different part of the
# exchange until the test ends, or for STALL seconds. Nothing waits for a
# stall, so a case ends when its limit fires.
STALL = 10


def test_binary_limits():
    quit = threading.Event()

    class Handler(http.server.BaseHTTPRequestHandler):
        def _any(self):
            path = self.path.split("?")[0]
            if path in ("/silent", "/stall-upload"):
                quit.wait(STALL)
                return
            self.send_response(200)
            self.send_header("content-type", "application/octet-stream")
            self.end_headers()
            self.wfile.flush()
            if "/stall-body" == path:
                self.wfile.write(b"abc")
                self.wfile.flush()
            if "/trickle" == path:
                for _ in range(8):
                    self.wfile.write(b"x")
                    self.wfile.flush()
                    time.sleep(0.025)
                self.close_connection = True
                return
            quit.wait(STALL)
            self.close_connection = True

        do_GET = do_PUT = _any

        def log_message(self, *args):
            pass

    server, base = _serve(Handler)

    def timed_out(err, kind, ms):
        assert "timeout" == getattr(err, "code", None), err
        assert {"kind": kind, "ms": ms} == getattr(err, "timeout", None), getattr(err, "timeout", None)

    def endless():
        class Endless:
            def read(self, size=-1):
                return b"z" * 65536
        return Endless()

    try:
        # L1 nothing answers within connect.
        _c, at = _live(base, {"connect": 60})
        _res, err = _fetch(at(), base + "/silent", transfer=_read())
        timed_out(err, "connect", 60)

        # L2 and L3: the headers come within idle, late as a loaded machine
        # may send them, and then the body stops moving within it.
        for path in ("/stall-headers", "/stall-body"):
            _c, at = _live(base, {"idle": 1000})
            res, err = _fetch(at(), base + path, transfer=_read())
            assert err is None and 200 == res["status"], err
            with pytest.raises(Exception) as stalled:
                _body(res)
            timed_out(stalled.value, "idle", 1000)

        # L4 an upload the server never reads stops within idle. With retry off:
        # another attempt would find its stream spent.
        _c, at = _live(base, {"idle": 100}, {"retry": {"active": False}})
        _res, err = _fetch(at(), base + "/stall-upload", "PUT", endless(), _write())
        timed_out(err, "idle", 100)

        # L5 a trickle within idle is read whole; the idle limit is well
        # above the trickle's pace, so a loaded machine cannot stall it.
        _c, at = _live(base, {"idle": 1500})
        res, err = _fetch(at(), base + "/trickle", transfer=_read())
        assert err is None and b"xxxxxxxx" == _body(res), err

        # L6 a record request is never timed by the limits.
        _c, at = _live(base, {"connect": 1, "idle": 1})
        res, err = _fetch(at(False), base + "/trickle")
        assert err is None and b"xxxxxxxx" == _body(res), err
    finally:
        quit.set()
        server.shutdown()
        server.server_close()


# Without the binary feature, a slot's bytes() holds the same type, identity
# and length rules as the feature, through the same functions. A load's comes first.
def _core_read():
    acc = _accessors(PROBE)
    found = []
    for ename in sorted(CONFIG.get("entity") or {}):
        if acc.get(ename) is None or _session(acc[ename]):
            continue
        reads, _writes = _entity_slots(CONFIG["entity"][ename].get("op") or {})
        found += [(opname, acc[ename], point) for opname, point in reads.values()]
    for _op_, accessor, point in sorted(found, key=lambda it: "load" != it[0])[:1]:
        return accessor, point
    return None, None


def test_core_read():
    accessor, point = _core_read()
    if point is None:
        pytest.skip("this SDK has no binary read")
    file = b"CORE-" + b"c" * 95
    media = point["response"]["media"]

    def core(status, headers, body):
        sent = []

        def fetch(_url, fetchdef):
            sent.append(fetchdef.get("headers") or {})
            return {"status": status, "statusText": "OK", "headers": headers, "stream": body}, None
        client = ProjectNameSDK(at_path({"base": "http://api.test", "auth": {"active": False},
                                         "system": {"fetch": fetch}}))
        ent = getattr(client, accessor)()
        ent.data_set(_params(point))
        ent.match_set(_params(point))
        return sent, _binary(ent, _action(point) or "")

    def refusal(run):
        try:
            run()
        except Exception as err:
            return err
        raise AssertionError("expected a refusal")

    typed = {"content-type": media, "content-length": str(len(file))}

    sent, handle = core(200, dict(typed, **{"content-encoding": "identity, IDENTITY"}), io.BytesIO(file))
    assert file == handle.bytes()
    assert ["identity"] == [v for k, v in sent[0].items() if "accept-encoding" == k.lower()], sent

    err = refusal(core(200, dict(typed, **{"content-encoding": "gzip"}), io.BytesIO(file))[1].bytes)
    assert "binary_type_unexpected" == err.code and "content-encoding gzip" in str(err), str(err)

    err = refusal(core(200, {"content-type": "text/html"}, io.BytesIO(b"<b>x"))[1].bytes)
    assert "binary_type_unexpected" == err.code, str(err)

    err = refusal(core(200, dict(typed, **{"content-length": "200"}), io.BytesIO(file))[1].bytes)
    assert "binary_truncated" == err.code and "100 of the 200 bytes" in str(err), str(err)

    class Broken:
        def __init__(self):
            self.given = False

        def read(self, _size=-1):
            if not self.given:
                self.given = True
                return file[:40]
            raise ConnectionResetError("socket hang up")

    err = refusal(core(200, typed, Broken())[1].bytes)
    assert "binary_truncated" == err.code and "socket hang up" not in str(err), str(err)


# The numbers a transfer reads, by the one function each.
def test_transfer_numbers():
    from projectname_sdk.utility.transfer import (
        content_range, header_integer, numeric_option, range_answered)
    for header in ("bytes 5-2/*", "bytes 0-9/5", "bytes 0-9/9", "bytes +0-9/10", "bytes 0x0-9/10",
                   "bytes 0-9/99999999999999999999", "bytes 0-9/9007199254740993", "bytes 0-9",
                   "Bytes 0-9/10", "bytes  0-9/10", "bytes \u0661-9/10"):
        assert content_range(header) is None, header
    assert {"first": 0, "last": 9, "total": 10} == content_range("bytes 0-9/10")
    assert {"first": 3, "last": 4, "total": None} == content_range("bytes 3-4/*")
    for asked, header, taken in (
            ({"start": 0, "length": 10}, "bytes 0-9/*", True),
            ({"start": 5, "length": 10}, "bytes 5-7/8", True),
            ({"start": 5, "length": 10}, "bytes 5-7/*", False),
            ({"last": 4}, "bytes 6-9/10", True),
            ({"last": 10}, "bytes 0-9/*", False),
            ({"last": 3}, "bytes 6-9/10", False),
            ({"last": 100}, "bytes 900-999/1000", True),
            ({"last": 100}, "bytes 998-999/1000", False),
            ({"last": 100}, "bytes 0-69/70", True)):
        assert taken == range_answered(asked, content_range(header)), (asked, header)
    assert not range_answered(None, content_range("bytes 0-9/10"))
    for bad in (-1, float("nan"), float("inf"), 1.5, "10", None, True, 2 ** 53, float(2 ** 53)):
        assert 7 == numeric_option(bad, 7), bad
    assert 0 == numeric_option(0, 7) and 7 == numeric_option(0, 7, 1) and 3 == numeric_option(3.0, 7, 1)
    for value, expect in (("10", (10, False)), (" 10 ", (10, False)), ("0x10", (None, False)),
                          ("-1", (None, False)), ("1e3", (None, False)), ("", (None, False)),
                          ("\u0661\u0660", (None, False)),
                          ("9007199254740991", (9007199254740991, False)),
                          ("9007199254740992", (None, True)), ("99999999999999999999", (None, True))):
        assert expect == header_integer({"content-length": value}, "content-length"), value
