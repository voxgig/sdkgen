# ProjectName SDK binary feature test
#
# Every binary slot this SDK has, moved through the binary feature against a
# local listener that honours ranges and validators, serves digests and a
# file name, and misbehaves when a case asks it to. The slots come from the
# client's own config, so no case names an entity.

import base64
import errno
import gc
import gzip
import hashlib
import http.client
import http.server
import io
import json
import os
import re
import shutil
import sys
import tempfile
import threading
import weakref
from unittest import mock
from urllib.parse import parse_qsl, quote, urlsplit

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.utility.fetcher import _POOL

from test.feature.binary.binary_support import (
    CONFIG,
    PROBE,
    SET_HEADERS,
    TRANSFER_HEADERS,
    has,
    Let as _Let,
    accessors as _accessors,
    action as _action,
    arm as _arm,
    call_args as _call,
    client_of as _client,
    declared as _declared,
    featured,
    handle as _handle,
    held as _held,
    in_time as _in_time,
    label as _label,
    lacking as _lacking,
    params as _params,
    partials as _partials,
    points as _points,
    raw_binary as _raw_binary,
    refused as _refused,
    say as _say,
    settle as _settle,
    sha as _sha,
    takes_any as _takes_any,
)
from test.runner import at_path


ETAG = '"v1"'
SIZE = 70000

RAN = {"ran": 0, "failed": 0}


def _url(point):
    return "/" + "/".join("p1" if str(p).startswith("{") else str(p) for p in point.get("parts") or [])


# An upload session entity's model fact, as its class carries it.
def _session_of(accessor):
    return getattr(getattr(PROBE, accessor)(), "BINARY_SESSION", None)


# The slots, as the generator defines them: an action's (or the entity's own)
# raw binary load, and its raw binary upload by update, patch or create. An
# unnamed upload beside no unnamed load is no slot: it is a session's append,
# or a plain operation's body.
def _slots():
    acc = _accessors(PROBE)
    out = {"read": [], "write": [], "multipart": []}
    entities = CONFIG.get("entity") or {}
    for ename in sorted(entities):
        accessor = acc.get(ename)
        if accessor is None:
            continue
        ops = entities[ename].get("op") or {}

        def one(opname, point):
            return {"entity": ename, "accessor": accessor, "slot": _action(point) or "", "op": opname,
                    "point": point}
        reads = [one("load", p) for p in _points(ops, "load") if _raw_binary(p.get("response"))]
        out["read"].extend(reads)
        named = set(r["slot"] for r in reads)
        for opname in ("update", "patch", "create"):
            for point in _points(ops, opname):
                slot = _action(point) or ""
                if _raw_binary(point.get("body")) and slot not in [
                        w["slot"] for w in out["write"] if w["entity"] == ename] and \
                        ("" != slot or "" in named):
                    out["write"].append(one(opname, point))
        for opname in ("create", "patch", "update"):
            for point in _points(ops, opname):
                rb = point.get("body") or {}
                if "multipart" == rb.get("kind") and any(
                        f.get("binary") is True for f in rb.get("fields") or []):
                    out["multipart"].append(one(opname, point))
    return {way: [slot for slot in found if _reached(slot)] for way, found in out.items()}


# Whether a call reaches a slot's endpoint without a transfer header, for which the
# suite has no value: else it is left out, by name. A call reaches its operation's
# only endpoint, and the only one without an action, whatever it lacks.
def _reached(slot):
    point = slot["point"]
    points = _points(CONFIG["entity"][slot["entity"]]["op"], slot["op"])
    if 1 < len([one for one in points if "" != slot["slot"] or _action(one) is None]):
        for arg in _declared(point, "header"):
            wire = str(arg.get("orig") or arg["name"])
            if wire.lower() in TRANSFER_HEADERS and \
                    arg["name"] in ((point.get("select") or {}).get("exist") or []):
                _say("binary: " + slot["entity"] + "." + slot["op"] +
                     ("" if "" == slot["slot"] else ":" + slot["slot"]) +
                     " left out, its endpoint requires " + wire)
                return False
    return True


# A value of its own for the nth argument, where its type is a plain one.
def _plain_value(arg, n):
    values = {"STRING": "a" + str(n), "ANY": "a" + str(n), "INTEGER": 10 + n, "NUMBER": 10 + n}
    return values.get(re.sub("[^A-Z]", "", str(arg.get("type"))))


# The arguments an endpoint takes outside its path that hold one plain value,
# each by a name no other one has.
def _slot_args(point):
    out = []
    names = _arg_names(point)
    for kind in ("query", "header", "cookie"):
        for arg in _declared(point, kind):
            wire, value = str(arg.get("orig") or arg["name"]), _plain_value(arg, len(out))
            if value is not None and 1 == names.count(str(arg["name"])) and \
                    not ("header" == kind and wire.lower() in SET_HEADERS):
                out.append({"kind": kind, "name": arg["name"], "wire": wire, "value": value,
                            "needed": arg["name"] in ((point.get("select") or {}).get("exist") or [])})
    return out


def _changed(arg):
    return dict(arg, value=arg["value"] + (100 if isinstance(arg["value"], int) else "x"))


def _arg_names(point):
    return [str(arg["name"]) for kind in ("params", "query", "header", "cookie")
            for arg in _declared(point, kind)]


# What a request carries under any name of these arguments, and what it is to.
def _carried(url, headers, args):
    out = []

    def note(kind, name, value):
        def key(one):
            return one.lower() if "header" == kind else one
        if "header" == kind and key(name) in SET_HEADERS:
            return
        if any(key(name) in (key(arg["name"]), key(arg["wire"])) for arg in args):
            out.append(kind + " " + key(name) + "=" + value)

    for name, value in parse_qsl(urlsplit(url).query, keep_blank_values=True):
        note("query", name, value)
    for name, value in (headers or {}).items():
        note("header", name, str(value))
        for pair in str(value).split(";") if "cookie" == name.lower() else []:
            note("cookie", pair.partition("=")[0].strip(), pair.partition("=")[2])
    return sorted(out)


def _expected(args):
    return sorted(arg["kind"] + " " + (arg["wire"].lower() if "header" == arg["kind"] else arg["wire"]) +
                  "=" + str(arg["value"]) for arg in args)


_TMPDIRS = []


def _tmpdir():
    made = tempfile.mkdtemp(prefix="binary-test-")
    _TMPDIRS.append(made)
    return made


# Every directory a case made is removed when the module ends, passed or
# failed.
@pytest.fixture(scope="module", autouse=True)
def _cleanup():
    yield
    while _TMPDIRS:
        shutil.rmtree(_TMPDIRS.pop(), ignore_errors=True)


# One plain exchange with the listener: status, reason, headers and body.
def _plain(fullurl, fetchdef, body=None):
    parts = urlsplit(fullurl)
    conn = http.client.HTTPConnection(parts.hostname, parts.port, timeout=30)
    try:
        conn.request(fetchdef.get("method", "GET"),
                     parts.path + ("?" + parts.query if parts.query else ""), body=body,
                     headers={k: str(v) for k, v in (fetchdef.get("headers") or {}).items()})
        res = conn.getresponse()
        return res.status, res.reason, {k.lower(): v for k, v in res.getheaders()}, res.read()
    finally:
        conn.close()


# A transport that answers with the listener's headers and fewer bytes than
# they declare, as a reader: the response stream of the transport contract.
def _short_fetch(fullurl, fetchdef):
    status, reason, headers, body = _plain(fullurl, fetchdef)
    return {
        "status": status, "statusText": reason, "headers": headers,
        "stream": io.BytesIO(body[:-1]),
    }, None


# A transport that keeps each fetch definition it is handed, then sends it.
class _Recording:
    def __init__(self):
        self.defs = []

    def fetch(self, fullurl, fetchdef):
        self.defs.append(fetchdef)
        body = fetchdef.get("body")
        if callable(getattr(body, "read", None)):
            body = b"".join(iter(lambda: body.read(65536), b""))
        status, reason, headers, raw = _plain(fullurl, fetchdef, body)
        text = raw.decode("utf-8", errors="replace")
        return {"status": status, "statusText": reason, "headers": headers,
                "json": lambda: json.loads(text), "body": text}, None


def _read_cases(slot):
    url = _url(slot["point"])
    out = []

    def add(name):
        def wrap(fn):
            out.append((_label(slot) + ": " + name, fn))
            return fn
        return wrap

    @add("bytes() reads the whole file, verified")
    def _(net):
        _ent, h = _handle(_client(net.base), slot)
        assert h.bytes() == net.file(url)
        info = h.info()
        assert SIZE == info["size"] and ETAG == info["etag"] and "take.bin" == info["name"]
        assert has("digest") == info["digest"]["verified"]
        assert "identity" == net.arrivals[0]["headers"].get("accept-encoding")

    @add("bytes() reads a range { start, length }")
    def _(net):
        _ent, h = _handle(_client(net.base), slot)
        assert h.bytes({"range": {"start": 10, "length": 5}}) == net.file(url)[10:15]
        assert "bytes=10-14" == net.arrivals[0]["headers"].get("range")
        assert {"start": 10, "end": 14, "total": SIZE} == h.info()["range"]

    @add("bytes() reads a range { last }")
    def _(net):
        _ent, h = _handle(_client(net.base), slot)
        assert h.bytes({"range": {"last": 4}}) == net.file(url)[SIZE - 4:]

    @add("a range the server ignores is refused, unless taken whole")
    def _(net):
        net.set_fault("norange")
        _ent, h = _handle(_client(net.base), slot)
        _refused(lambda: h.bytes({"range": {"start": 0, "length": 4}}), "binary_range_ignored")
        assert SIZE == len(h.bytes({"range": {"start": 0, "length": 4}, "acceptWhole": True}))

    @add("a 206 for another range is refused")
    def _(net):
        net.set_fault("badrange")
        _ent, h = _handle(_client(net.base), slot)
        _refused(lambda: h.bytes({"range": {"start": 0, "length": 4}}), "binary_truncated")

    @add("an invalid range is refused before any request")
    def _(net):
        _ent, h = _handle(_client(net.base), slot)
        _refused(lambda: h.bytes({"range": {"start": -1, "length": 4}}), "binary_range_invalid")
        assert 0 == len(net.arrivals)

    @add("an undeclared media type is refused")
    def _(net):
        net.set_fault("wrongtype")
        _ent, h = _handle(_client(net.base), slot)
        _refused(lambda: h.bytes(), "binary_type_unexpected")

    @add("a compressed answer is refused")
    def _(net):
        net.set_fault("gzip")
        _ent, h = _handle(_client(net.base), slot)
        _refused(lambda: h.bytes(), "binary_type_unexpected")

    @add("fewer bytes than declared is a failed transfer")
    def _(net):
        _ent, h = _handle(_client(net.base, None, {"system": {"fetch": _short_fetch}}), slot)
        _refused(lambda: h.bytes(), "binary_truncated")

    @add("past limit.buffer is refused in memory")
    def _(net):
        _ent, h = _handle(_client(net.base, None, {"limit": {"buffer": 100}}), slot)
        _refused(lambda: h.bytes(), "binary_too_large")

    @add("past limit.buffer with no declared length is refused as it arrives")
    def _(net):
        net.set_fault("chunked")
        _ent, h = _handle(_client(net.base, None, {"limit": {"buffer": 100}}), slot)
        _refused(lambda: h.bytes(), "binary_too_large")

    @add("a digest that does not match fails closed")
    def _(net):
        net.set_fault("corrupt")
        _ent, h = _handle(_client(net.base), slot)
        if has("digest"):
            _refused(lambda: h.bytes(), "binary_digest_mismatch")
        else:
            h.bytes()
            assert h.info()["digest"]["verified"] is False

    @add("a SHA-512 Content-Digest is verified")
    def _(net):
        net.set_fault("sha512")
        _ent, h = _handle(_client(net.base), slot)
        h.bytes()
        assert {"algorithm": "sha-512", "verified": has("digest")} == h.info()["digest"]

    @add("digest.required refuses a file with no digest")
    def _(net):
        net.set_fault("nodigest")
        _ent, h = _handle(_client(net.base, {"digest": {"required": True}}), slot)
        _refused(lambda: h.bytes(), "binary_digest_required")

    @add("read: false refuses before any request")
    def _(net):
        _ent, h = _handle(_client(net.base, {"read": False}), slot)
        _refused(lambda: h.bytes(), "binary_denied")
        if has("fs"):
            d = _tmpdir()
            with open(os.path.join(d, "kept.bin"), "w") as f:
                f.write("mine")
            _refused(lambda: h.save(os.path.join(d, "kept.bin")), "binary_denied")
        assert 0 == len(net.arrivals)

    @add("progress reports the count, and once at the end")
    def _(net):
        seen = []
        _ent, h = _handle(_client(net.base), slot)
        h.bytes(None, {"progress": seen.append})
        assert 0 < len(seen)
        assert {"slot": slot["slot"], "direction": "read", "count": SIZE, "total": SIZE,
                "attempt": 1, "restarted": False} == seen[-1]

    if has("stream"):
        @add("stream() yields the file a chunk at a time")
        def _(net):
            _ent, h = _handle(_client(net.base), slot)
            reader = h.stream()
            assert b"".join(reader) == net.file(url)
            assert SIZE == reader.info["size"]

        @add("open() is a reader in a with block")
        def _(net):
            _ent, h = _handle(_client(net.base), slot)
            with h.open() as reader:
                assert reader.read() + b"".join(iter(lambda: reader.read(), b"")) == net.file(url)

        @add("stream() fails on its last read when bytes are missing")
        def _(net):
            _ent, h = _handle(_client(net.base, None, {"system": {"fetch": _short_fetch}}), slot)
            reader = h.stream()
            _refused(lambda: b"".join(reader), "binary_truncated")

        @add("read() with no size is the rest of the download, verified")
        def _(net):
            _ent, h = _handle(_client(net.base), slot)
            with h.open() as reader:
                first = reader.read(10)
                assert net.file(url) == first + reader.read()
                assert b"" == reader.read()
            _ent, h = _handle(_client(net.base, None, {"system": {"fetch": _short_fetch}}), slot)
            with h.open() as reader:
                _refused(lambda: reader.read(), "binary_truncated")

        @add("pipe() writes into a callable and a writable object")
        def _(net):
            ent, h = _handle(_client(net.base), slot)
            got = []
            assert h.pipe(got.append) is ent
            assert b"".join(got) == net.file(url)
            written = io.BytesIO()
            h.pipe(written)
            assert written.getvalue() == net.file(url)
    else:
        @add("stream() and pipe() name the stream plugin")
        def _(net):
            _ent, h = _handle(_client(net.base), slot)
            for err in (_refused(lambda: h.stream()), _refused(lambda: h.pipe(lambda c: None))):
                assert "binary_feature_inactive" == err.code
                assert "stream plugin" in str(err)

    if has("fs"):
        @add("save() writes the file whole, owner-only, and never over one")
        def _(net):
            d = _tmpdir()
            file = os.path.join(d, "out.bin")
            ent, h = _handle(_client(net.base), slot)
            assert h.save(file) is ent
            with open(file, "rb") as f:
                assert f.read() == net.file(url)
            if "nt" != os.name:
                assert 0o600 == os.stat(file).st_mode & 0o777
            with open(file, "w") as f:
                f.write("mine")
            net.arrivals.clear()
            _refused(lambda: h.save(file), "binary_exists")
            with open(file) as f:
                assert "mine" == f.read()
            assert 0 == len(net.arrivals), "an existing file is refused before any request"
            h.save(file, {"overwrite": True})
            with open(file, "rb") as f:
                assert f.read() == net.file(url)
            assert ["out.bin"] == os.listdir(d)

        for name, base in (
                ("save() takes a 255-byte name, its partial cut to fit", "a" * 251 + ".bin"),
                ("save() takes a 255-byte name of multi-byte characters, its partial cut between them",
                 "\u20ac" * 85)):
            @add(name)
            def _(net, base=base):
                d = _tmpdir()
                file = os.path.join(d, base)
                try:
                    open(file, "wb").close()
                except (OSError, UnicodeError):
                    pytest.skip("the temporary directory cannot hold a 255-byte name")
                os.remove(file)
                _ent, h = _handle(_client(net.base), slot)
                h.save(file)
                with open(file, "rb") as f:
                    assert f.read() == net.file(url)
                assert [base] == os.listdir(d)

        @add("save() never writes through a link")
        def _(net):
            d = _tmpdir()
            aim = os.path.join(d, "aim.txt")
            with open(aim, "w") as f:
                f.write("kept")
            link = os.path.join(d, "link.bin")
            try:
                os.symlink(aim, link)
            except OSError:
                return
            _ent, h = _handle(_client(net.base), slot)
            _refused(lambda: h.save(link, {"overwrite": True}), "binary_path_refused")
            with open(aim) as f:
                assert "kept" == f.read()
            assert 0 == len(net.arrivals), "a link is refused before any request"

        @add("a failed save leaves no partial file")
        def _(net):
            d = _tmpdir()
            _ent, h = _handle(_client(net.base, None, {"system": {"fetch": _short_fetch}}), slot)
            _refused(lambda: h.save(os.path.join(d, "x.bin")), "binary_truncated")
            assert [] == os.listdir(d)

        @add("an undeclared length past size.max fails, and leaves no partial file")
        def _(net):
            net.set_fault("chunked")
            d = _tmpdir()
            _ent, h = _handle(_client(net.base, {"size": {"max": 100}}), slot)
            _refused(lambda: h.save(os.path.join(d, "x.bin")), "binary_too_large")
            assert [] == os.listdir(d)

        @add("a cancelled save leaves no partial file")
        def _(net):
            net.set_fault("stall")
            d = _tmpdir()
            signal = threading.Event()
            _ent, h = _handle(_client(net.base), slot)
            _refused(lambda: h.save(os.path.join(d, "x.bin"), None,
                                    {"signal": signal, "progress": lambda p: signal.set()}),
                     "request_aborted")
            assert [] == os.listdir(d)

        for given, expected in [
            ("../../etc/passwd", "passwd"), ("/abs/x.wav", "x.wav"), ("C:\\dir\\y.wav", "y.wav"),
            ("CON.wav", "_CON.wav"), ("a\u0001b\r\n.wav", "ab.wav"), ("..", None),
        ]:
            @add("save_into() makes the name " + json.dumps(given) + " safe")
            def _(net, given=given, expected=expected):
                net.set_fault(None, given)
                d = _tmpdir()
                _ent, h = _handle(_client(net.base), slot)
                if expected is None:
                    _refused(lambda: h.save_into(d), "binary_path_refused")
                    h.save_into(d, {"name": "mine.bin"})
                    assert ["mine.bin"] == os.listdir(d)
                else:
                    h.save_into(d)
                    assert [expected] == os.listdir(d)
                    with open(os.path.join(d, expected), "rb") as f:
                        assert f.read() == net.file(url)
    else:
        @add("save() and save_into() name the fs plugin")
        def _(net):
            _ent, h = _handle(_client(net.base), slot)
            for err in (_refused(lambda: h.save("x")), _refused(lambda: h.save_into("."))):
                assert "binary_feature_inactive" == err.code
                assert "fs plugin" in str(err)

    return out


def _write_cases(slot):
    out = []
    content = ("RIFF\u0000\u00ff" + _label(slot) + "\r\n--").encode("latin-1")

    def add(name):
        def wrap(fn):
            out.append((_label(slot) + ": " + name, fn))
            return fn
        return wrap

    @add("info() outlives a collection, belongs to its entity, and a finished record is not kept")
    def _(net):
        seen = []

        def answer(_url, fetchdef):
            seen.append(weakref.ref(fetchdef["transfer"]))
            return {"status": 200, "statusText": "OK",
                    "headers": {"etag": '"v9"', "content-type": "application/json"},
                    "json": lambda: {"id": "p1"}, "body": '{"id":"p1"}'}, None

        sdk = _client(net.base, None, {"system": {"fetch": answer}})
        _ent, h = _handle(sdk, slot)
        h.put(sdk.binary.bytes(content))
        gc.collect()
        assert '"v9"' == h.info()["etag"]
        assert seen and seen[0]() is None, "the transfer record is still retained"
        _other, fresh = _handle(sdk, slot)
        assert fresh.info() is None
        # An entity made where a collected one was, at the same id(), has no info of its own.
        _ent2, h2 = _handle(sdk, slot)
        h2.put(sdk.binary.bytes(content))
        gone = id(_ent2)
        del _ent2, h2
        gc.collect()
        for _ in range(50):
            ent3, h3 = _handle(sdk, slot)
            if id(ent3) == gone:
                assert h3.info() is None
                break

    @add("put() sends bytes and answers the entity")
    def _(net):
        sdk = _client(net.base)
        ent, h = _handle(sdk, slot)
        assert h.put(sdk.binary.bytes(content)) is ent
        assert content == net.arrivals[0]["body"]
        assert '"v2"' == h.info()["etag"]

    @add("a string is content, never a path")
    def _(net):
        _ent, h = _handle(_client(net.base), slot)
        h.put("/etc/passwd")
        assert b"/etc/passwd" == net.arrivals[0]["body"]

    @add("put() is conditional")
    def _(net):
        sdk = _client(net.base)
        _ent, h = _handle(sdk, slot)
        assert 412 == _refused(lambda: h.put(sdk.binary.bytes(content), {"ifMatch": '"other"'})).status
        h.put(sdk.binary.bytes(content), {"ifMatch": ETAG})
        assert ETAG == net.arrivals[1]["headers"].get("if-match")
        assert 412 == _refused(lambda: h.put(sdk.binary.bytes(content), {"ifNoneMatch": "*"})).status

    @add("write: false refuses before any request, by handle and by operation")
    def _(net):
        sdk = _client(net.base, {"write": False})
        ent, h = _handle(sdk, slot)
        _refused(lambda: h.put(sdk.binary.bytes(content)), "binary_denied")
        _refused(lambda: getattr(ent, slot["op"])(_call(slot["point"], {"$body": sdk.binary.bytes(content)})),
                 "binary_denied")
        assert 0 == len(net.arrivals)

    if has("digest"):
        @add("put() sends a digest of the content")
        def _(net):
            sdk = _client(net.base)
            _ent, h = _handle(sdk, slot)
            h.put(sdk.binary.bytes(content), {"digest": "sha-256"})
            assert _sha("sha-256", content) == net.arrivals[0]["headers"].get("repr-digest")

    if has("fs"):
        @add("put() streams a file named in code")
        def _(net):
            file = os.path.join(_tmpdir(), "up.bin")
            with open(file, "wb") as f:
                f.write(content)
            sdk = _client(net.base)
            _ent, h = _handle(sdk, slot)
            seen = []
            h.put(sdk.binary.path(file), None, {"progress": seen.append})
            assert content == net.arrivals[0]["body"]
            assert str(len(content)) == net.arrivals[0]["headers"].get("content-length")
            assert len(content) == seen[-1]["count"]

        @add("a failed upload of a file carries neither its bytes nor its path")
        def _(net):
            file = os.path.join(_tmpdir(), "secret-name.bin")
            with open(file, "wb") as f:
                f.write(content)
            sdk = _client(net.base)
            _ent, h = _handle(sdk, slot)
            err = _refused(lambda: h.put(sdk.binary.path(file), {"ifMatch": '"other"'}))
            text = str(err) + repr(err) + repr(vars(err)) + json.dumps(
                {"result": err.result, "spec": err.spec}, default=str)
            assert _label(slot) not in text, text
            assert "secret-name" not in text, text

        @add("a file that holds no bytes arrives with a length of zero")
        def _(net):
            file = os.path.join(_tmpdir(), "empty.bin")
            open(file, "wb").close()
            sdk = _client(net.base)
            _handle(sdk, slot)[1].put(sdk.binary.path(file))
            sent = net.arrivals[0]
            assert (b"", "0") == (sent["body"], sent["headers"].get("content-length"))

        @add("a file upload is marked a transfer, with a reopen for another attempt")
        def _(net):
            file = os.path.join(_tmpdir(), "up.bin")
            with open(file, "wb") as f:
                f.write(content)
            rec = _Recording()
            sdk = _client(net.base, None, {"system": {"fetch": rec.fetch}})
            _ent, h = _handle(sdk, slot)
            h.put(sdk.binary.path(file))
            sent = rec.defs[0]
            assert "write" == sent["transfer"]["direction"]
            assert callable(sent.get("reopen"))
            again = sent["reopen"]()
            assert content == b"".join(iter(lambda: again.read(65536), b""))
    else:
        @add("binary.path() names the fs plugin")
        def _(net):
            err = _refused(lambda: _client(net.base).binary.path("x"), "binary_feature_inactive")
            assert "fs plugin" in str(err)

    if has("stream"):
        @add("put() streams a source once, and refuses it spent")
        def _(net):
            sdk = _client(net.base)
            _ent, h = _handle(sdk, slot)
            src = sdk.binary.stream(iter([content[:3], content[3:]]))
            h.put(src)
            assert content == net.arrivals[0]["body"]
            _refused(lambda: h.put(src), "binary_source_spent")

        @add("a stream that holds no bytes arrives with a length of zero")
        def _(net):
            sdk = _client(net.base)
            _handle(sdk, slot)[1].put(sdk.binary.stream(iter(()), {"size": 0}))
            sent = net.arrivals[0]
            assert (b"", "0") == (sent["body"], sent["headers"].get("content-length"))

        @add("a streamed upload is marked a transfer, with no reopen")
        def _(net):
            rec = _Recording()
            sdk = _client(net.base, None, {"system": {"fetch": rec.fetch}})
            _ent, h = _handle(sdk, slot)
            h.put(sdk.binary.stream(iter([content])))
            sent = rec.defs[0]
            assert "write" == sent["transfer"]["direction"] and slot["slot"] == sent["transfer"]["slot"]
            assert "reopen" not in sent

        @add("a stream source past limit.buffer still moves, unbuffered")
        def _(net):
            sdk = _client(net.base, None, {"limit": {"buffer": 1024}})
            _ent, h = _handle(sdk, slot)
            h.put(sdk.binary.stream(bytes([i & 255]) * 512 for i in range(64)))
            body = net.arrivals[0]["body"]
            assert 64 * 512 == len(body) and 63 == body[-1]

        @add("a source that fails mid-send under its transfer limits reports its own error")
        def _(net):
            sdk = _client(net.base, {"idle": 5000, "connect": 5000})
            _ent, h = _handle(sdk, slot)

            def broken():
                yield bytes(65536)
                raise RuntimeError("the source broke mid-send")
            err = _refused(lambda: h.put(sdk.binary.stream(broken())), "binary_source_refused")
            assert "the source broke mid-send" not in _err_text(err), str(err)
    else:
        @add("binary.stream() names the stream plugin")
        def _(net):
            err = _refused(lambda: _client(net.base).binary.stream(iter(())), "binary_feature_inactive")
            assert "stream plugin" in str(err)

    return out


def _multipart_cases(slot):
    field = next(f for f in slot["point"]["body"]["fields"] if f.get("binary") is True)
    content = ("part\u0000\u00ff" + _label(slot)).encode("latin-1")

    def run(net):
        sdk = _client(net.base)
        if has("fs"):
            file = os.path.join(_tmpdir(), "part.bin")
            with open(file, "wb") as f:
                f.write(content)
            src = sdk.binary.path(file, {"type": "application/octet-stream"})
        elif has("stream"):
            src = sdk.binary.stream(iter([content]), {"name": "part.bin"})
        else:
            src = sdk.binary.bytes(content, {"name": "part.bin"})
        getattr(getattr(sdk, slot["accessor"])(), slot["op"])(_call(slot["point"], {field["name"]: src}))
        body = net.arrivals[0]["body"]
        assert b'filename="part.bin"' in body, body
        assert content in body, body

    return [(_label(slot) + ": a multipart body carries its file part", run)]


FOUND = _slots()

# An SDK built with every feature need not declare a binary slot; the binary
# lane requires the `ran` line, so a skip there still fails it.
NOSLOT = not (FOUND["read"] or FOUND["write"] or FOUND["multipart"])
slotted = pytest.mark.skipif(NOSLOT, reason="this SDK declares no binary slot")
READ = False if FOUND["read"] else "this SDK declares no binary slot to read"


CASES = [c for s in FOUND["read"] for c in _read_cases(s)] + \
    [c for s in FOUND["write"] for c in _write_cases(s)] + \
    [c for s in FOUND["multipart"] for c in _multipart_cases(s)]


class _Net:
    def __init__(self):
        self.base = ""
        self.fault = None
        self.name = "take.bin"
        self.arrivals = []
        self.files = {}
        self.points = {}
        self.stopping = threading.Event()

    def set_fault(self, fault, name=None):
        self.fault = fault
        self.name = "take.bin" if name is None else name

    def file(self, url):
        if url not in self.files:
            self.files[url] = bytes((i * 7 + len(url)) & 255 for i in range(SIZE))
        return self.files[url]


NET = _Net()
for s in FOUND["read"] + FOUND["write"]:
    NET.points.setdefault(_url(s["point"]), s["point"])


class _Handler(http.server.BaseHTTPRequestHandler):
    def _any(self):
        length = int(self.headers.get("content-length") or 0)
        if "chunked" == (self.headers.get("transfer-encoding") or "").lower():
            body = b""
            while True:
                line = self.rfile.readline()
                # A request its client abandoned mid-body is not an arrival,
                # and may end after the next case has begun.
                if not line:
                    return
                size = int(line.strip() or b"0", 16)
                if 0 == size:
                    self.rfile.readline()
                    break
                chunk = self.rfile.read(size)
                if len(chunk) < size:
                    return
                body += chunk
                self.rfile.readline()
        else:
            body = self.rfile.read(length) if 0 < length else b""
        url = self.path.split("?")[0]
        headers = {k.lower(): v for k, v in self.headers.items()}
        NET.arrivals.append({"method": self.command, "url": url, "headers": headers, "body": body})
        fault, name = NET.fault, NET.name

        if "GET" != self.command:
            if (headers.get("if-match") is not None and ETAG != headers.get("if-match")) or \
                    "*" == headers.get("if-none-match"):
                return self._send(412, {"content-type": "application/json"}, b'{"error":"precondition"}')
            return self._send(200, {"content-type": "application/json", "etag": '"v2"'}, b'{"id":"p1"}')

        file = NET.file(url)
        media = ((NET.points.get(url) or {}).get("response") or {}).get("media") or \
            "application/octet-stream"
        out = {
            "content-type": "text/html" if "wrongtype" == fault else media,
            "etag": ETAG,
            "accept-ranges": "bytes",
            "content-disposition": 'attachment; filename="' + re.sub(r'(["\\])', r"\\\1", name) + '"'
            if re.fullmatch(r"[\x20-\x7e]*", name) else
            "attachment; filename*=UTF-8''" + quote(name, safe=""),
        }
        if fault not in ("nodigest", "sha512"):
            out["repr-digest"] = _sha("sha-256", b"x" if "corrupt" == fault else file)
        if "sha512" == fault:
            out["content-digest"] = _sha("sha-512", file)

        m = re.fullmatch(r"bytes=(\d*)-(\d*)", headers.get("range") or "")
        if m is not None and "norange" != fault:
            if "" == m.group(1):
                start, end = SIZE - int(m.group(2)), SIZE - 1
            else:
                start, end = int(m.group(1)), min(int(m.group(2)), SIZE - 1)
            if "badrange" == fault:
                start, end = start + 1, end + 1
            part = file[start:end + 1]
            out["content-range"] = "bytes " + str(start) + "-" + str(end) + "/" + str(SIZE)
            return self._send(206, out, part)

        if "gzip" == fault:
            out["content-encoding"] = "gzip"
            return self._send(200, out, gzip.compress(file))

        if "chunked" == fault:
            self._head(200, out)
            self.wfile.write(file[:1000])
            self.wfile.flush()
            self.wfile.write(file[1000:])
            self.close_connection = True
            return

        if "stall" == fault:
            out["content-length"] = str(len(file))
            self._head(200, out)
            self.wfile.write(file[:1000])
            self.wfile.flush()
            NET.stopping.wait(5)
            self.close_connection = True
            return

        self._send(200, out, file)

    def _head(self, status, headers):
        self.send_response(status)
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()

    def _send(self, status, headers, body):
        self._head(status, dict(headers, **{"content-length": str(len(body))}))
        self.wfile.write(body)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _any

    def log_message(self, *args):
        pass


@pytest.fixture(scope="module")
def net():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    NET.base = "http://127.0.0.1:" + str(server.server_address[1])
    yield NET
    NET.stopping.set()
    server.shutdown()
    server.server_close()
    _say("binary: ran " + str(RAN["ran"]) + " case(s), " + str(RAN["failed"]) + " failed")


@slotted
def test_this_sdk_has_a_binary_slot_to_drive():
    assert 0 < len(CASES), "no binary slot was found"


@slotted
@pytest.mark.parametrize("name,run", CASES, ids=[c[0] for c in CASES])
def test_binary(net, name, run):
    RAN["ran"] += 1
    net.arrivals.clear()
    net.set_fault(None)
    try:
        run(net)
    except pytest.skip.Exception:
        raise
    except BaseException:
        RAN["failed"] += 1
        raise


STORE_SIZE = 1000
STORE = {"ran": 0, "failed": 0}


def _store_seed(slot):
    return bytes((i * 13 + len(slot["slot"])) & 255 for i in range(STORE_SIZE))


# A test client whose slot holds the seed, served as the point declares.
def _store_client(slot, extra=None, faults=None):
    media = (slot["point"].get("response") or {}).get("media") or \
        (slot["point"].get("body") or {}).get("media") or "application/octet-stream"
    seed = dict({"data": list(_store_seed(slot)), "type": media}, **(extra or {}))
    net, attempts = ({}, {}) if faults is None else ({"net": {"body": faults}}, {"attempts": 1})
    return ProjectNameSDK.test(dict({
        "entity": {slot["entity"]: {"p1": _params(slot["point"])}},
        "binary": {slot["entity"]: {"p1": {slot["slot"] or "$body": seed}}},
    }, **net), at_path({"feature": {"binary": dict({"active": True}, **attempts)}}))


# The handle that writes a slot, on an entity whose match serves its read too.
def _store_handle(sdk, slot, read):
    ent, h = _handle(sdk, slot)
    ent.match_set(dict(_held(read), **_held(slot)))
    return h


def _store_cases():
    out = []

    def add(slot, name):
        def wrap(fn):
            out.append((slot["entity"] + ":" + (slot["slot"] or "(unnamed)") + ": " + name, fn))
            return fn
        return wrap

    for slot in FOUND["read"]:
        @add(slot, "bytes() reads the seeded slot, verified where it can be")
        def _(slot=slot):
            _ent, h = _handle(_store_client(slot), slot)
            assert _store_seed(slot) == h.bytes()
            info = h.info()
            assert STORE_SIZE == info["size"] and 34 == len(info["etag"])
            assert has("digest") == (info.get("digest") or {}).get("verified")

        @add(slot, "bytes() reads a range of each form")
        def _(slot=slot):
            _ent, h = _handle(_store_client(slot), slot)
            assert _store_seed(slot)[10:15] == h.bytes({"range": {"start": 10, "length": 5}})
            assert {"start": 10, "end": 14, "total": STORE_SIZE} == h.info()["range"]
            assert _store_seed(slot)[-4:] == h.bytes({"range": {"last": 4}})

        @add(slot, "ifMatch reads the version named, and refuses another")
        def _(slot=slot):
            _ent, h = _handle(_store_client(slot), slot)
            h.bytes()
            assert _store_seed(slot) == h.bytes({"ifMatch": h.info()["etag"]})
            assert 412 == _refused(lambda: h.bytes({"ifMatch": '"other"'})).status

        @add(slot, "a seeded digest that does not match fails closed")
        def _(slot=slot):
            _ent, h = _handle(_store_client(slot, {"digest": _sha("sha-256", b"not the content")}), slot)
            if has("digest"):
                _refused(lambda: h.bytes(), "binary_digest_mismatch")
            else:
                h.bytes()
                assert False is h.info()["digest"]["verified"]

        if has("stream"):
            @add(slot, "stream() and pipe() read the slot")
            def _(slot=slot):
                _ent, h = _handle(_store_client(slot), slot)
                assert _store_seed(slot) == b"".join(h.stream())
                into = io.BytesIO()
                h.pipe(into)
                assert _store_seed(slot) == into.getvalue()

        if has("fs"):
            @add(slot, "save() writes the slot to a file")
            def _(slot=slot):
                ent, h = _handle(_store_client(slot), slot)
                file = os.path.join(_tmpdir(), "saved.bin")
                assert h.save(file) is ent
                with open(file, "rb") as f:
                    assert _store_seed(slot) == f.read()

    for slot in FOUND["write"]:
        read = next((r for r in FOUND["read"] if r["entity"] == slot["entity"] and
                     r["slot"] == slot["slot"]), None)
        if read is None:
            continue
        content = ("stored\u0000\u00ff" + slot["slot"]).encode("latin-1")

        @add(slot, "put() stores what bytes() then reads, under its conditions")
        def _(slot=slot, read=read, content=content):
            sdk = _store_client(read)
            h = _store_handle(sdk, slot, read)
            assert 412 == _refused(lambda: h.put(sdk.binary.bytes(content), {"ifMatch": '"other"'})).status
            assert 412 == _refused(lambda: h.put(sdk.binary.bytes(content), {"ifNoneMatch": "*"})).status
            h.bytes()
            before = h.info()["etag"]
            h.put(sdk.binary.bytes(content), {"ifMatch": before})
            assert before != h.info()["etag"]
            assert content == h.bytes()

        @add(slot, "a fault inside a body strikes the next read, not the answer to a put()")
        def _(slot=slot, read=read, content=content):
            sdk = _store_client(read, faults={"cut": {"after": 3}})
            h = _store_handle(sdk, slot, read)
            h.put(sdk.binary.bytes(content))
            _refused(lambda: h.bytes(), "binary_truncated")
            assert content == h.bytes()

        if has("digest"):
            @add(slot, "put() with a digest is checked by the store")
            def _(slot=slot, read=read, content=content):
                sdk = _store_client(read)
                h = _store_handle(sdk, slot, read)
                h.put(sdk.binary.bytes(content), {"digest": "sha-256"})
                assert content == h.bytes()

        if has("stream"):
            @add(slot, "put() of a stream source stores it whole")
            def _(slot=slot, read=read, content=content):
                sdk = _store_client(read)
                h = _store_handle(sdk, slot, read)
                h.put(sdk.binary.stream(iter([content[:3], content[3:]])))
                assert content == h.bytes()

            @add(slot, "put() of a source that reads from the same client stores it whole")
            def _(slot=slot, read=read, content=content):
                sdk = _store_client(read)
                h = _store_handle(sdk, slot, read)

                def copied():
                    yield _store_handle(sdk, slot, read).bytes()
                    yield content
                _in_time(lambda: h.put(sdk.binary.stream(copied())))
                assert _store_seed(read) + content == h.bytes()

    for slot in FOUND["multipart"] if has("stream") and FOUND["read"] else []:
        field = next(f["name"] for f in slot["point"]["body"]["fields"] if f.get("binary") is True)

        @add(slot, "a file part whose source writes with the same client is stored whole")
        def _(slot=slot, field=field):
            sdk = ProjectNameSDK.test({"entity": {slot["entity"]: {"p1": _params(slot["point"])}}},
                                      at_path({"feature": {"binary": {"active": True}}}))

            def write(chunks):
                src = sdk.binary.stream(iter(chunks), {"name": "part.bin"})
                return getattr(getattr(sdk, slot["accessor"])(), slot["op"])(
                    _call(slot["point"], {field: src}))

            def copied():
                yield b"whole "
                write([b"other"])
                yield b"part"
            got = _in_time(lambda: write(copied()))
            store = next(f for f in sdk.features if "test" == f.name).slots()
            assert 10 == store[slot["entity"]][got.data_get()["id"]][field]["size"]

    return out


STORE_CASES = _store_cases()
if not NOSLOT and not _lacking("store", READ) and not STORE_CASES:
    _say("binary: store ran 0 case(s), 0 failed")


@pytest.fixture(scope="module")
def store():
    yield STORE
    _say("binary: store ran " + str(STORE["ran"]) + " case(s), " + str(STORE["failed"]) + " failed")


@slotted
def test_this_sdk_has_a_slot_to_store():
    assert 0 < len(STORE_CASES) or not FOUND["read"], "no binary slot was found"


@slotted
@pytest.mark.parametrize("name,run", STORE_CASES, ids=[c[0] for c in STORE_CASES])
def test_binary_store(store, name, run):
    store["ran"] += 1
    try:
        run()
    except BaseException:
        store["failed"] += 1
        raise


# The slots whose endpoint takes an argument outside its path, where no other
# endpoint of the operation serves the slot.
ARGUED = [(slot, _slot_args(slot["point"])) for slot in FOUND["read"] + FOUND["write"]
          if _slot_args(slot["point"]) and [slot["slot"]] == [
              _action(p) or "" for p in _points(CONFIG["entity"][slot["entity"]]["op"], slot["op"])
              if slot["slot"] == (_action(p) or "")]]
ARGUMENTS = {"ran": 0, "failed": 0}


# Each call through a slot's handle takes the query, header and cookie
# arguments of its endpoint from the entity's match. The transport is
# scripted: it keeps what each request carried of them.
def _argument_cases():
    out = []
    file = b"FILE-" + b"z" * 995

    # The slot's handle on an entity that holds `match` alone, and what each
    # request carried. A read is cut short at each of `cuts` in turn, or
    # answered by a record.
    def opened(slot, args, match, opts=None, params=None, feature=None, cuts=(), record=False):
        sent, cut = [], list(cuts)

        def fetch(fullurl, fetchdef):
            sent.append(_carried(fullurl, fetchdef.get("headers"), args))
            if record or "load" != slot["op"]:
                return _json_answer(200, '{"id":"p1"}'), None
            asked = re.fullmatch(r"bytes=(\d+)-(\d+)", _header_of(fetchdef.get("headers"), "range"))
            start, end = (0, len(file)) if asked is None else (int(asked[1]), int(asked[2]) + 1)
            headers = {"content-type": _media(slot), "content-length": str(end - start), "etag": ETAG}
            if asked is not None:
                headers["content-range"] = f"bytes {start}-{end - 1}/{len(file)}"
            return _answer(200 if asked is None else 206, headers,
                           file[start:end][:cut.pop(0) if cut else None]), None

        sdk = _client("http://api.test", opts, {"params": params or {}, "system": {"fetch": fetch}}, feature)
        ent = getattr(sdk, slot["accessor"])()
        ent.match_set(match)
        h = ent.binary() if "" == slot["slot"] else ent.binary(slot["slot"])

        def send(ctrl=None):
            return h.bytes(None, ctrl) if "load" == slot["op"] else \
                h.put(sdk.binary.bytes(file), None, ctrl)
        return sent, ent, h, send

    def named(given):
        return {arg["name"]: arg["value"] for arg in given}

    def cases_of(slot, args):
        points = CONFIG["entity"][slot["entity"]]["op"]
        needed = [arg for arg in args if arg["needed"]]
        others = [_changed(arg) for arg in args]

        def add(name):
            def wrap(fn):
                out.append((slot["entity"] + "." + slot["op"] + ":" + (slot["slot"] or "(unnamed)") +
                            ": " + name, fn))
                return fn
            return wrap

        def matching(given):
            return dict(_held(slot), **named(given))

        @add("each argument the match holds is sent once, by its own name")
        def _():
            sent, _ent, h, send = opened(slot, args, matching(args))
            send()
            if "load" == slot["op"]:
                h.bytes({"range": {"start": 0, "length": 5}})
                if has("stream"):
                    b"".join(h.stream())
            assert (1 if "load" != slot["op"] else 3 if has("stream") else 2) == len(sent)
            assert [_expected(args)] * len(sent) == sent

        @add("an argument the match leaves out is not sent")
        def _():
            sent, _ent, _h, send = opened(slot, args, matching(needed))
            send()
            assert [_expected(needed)] == sent

        renamed = [arg for arg in args if arg["wire"] not in _arg_names(slot["point"])]
        if renamed:
            @add("the match may hold an argument by the name it is sent under")
            def _():
                match = matching(args)
                for arg in renamed:
                    del match[arg["name"]]
                    match[arg["wire"]] = arg["value"]
                sent, _ent, _h, send = opened(slot, args, match)
                send()
                assert [_expected(args)] == sent

        @add("a call leaves the match as it was, and the next one sends what it then holds")
        def _():
            sent, ent, _h, send = opened(slot, args, matching(args))
            send()
            send()
            assert matching(args) == ent.match_get()
            ent.match_set(matching(others))
            send()
            assert [_expected(args), _expected(args), _expected(others)] == sent

        header = next((arg for arg in args if "header" == arg["kind"]), None)
        if header is not None:
            @add("a header the call passes itself is sent instead")
            def _():
                sent, _ent, _h, send = opened(slot, args, matching(args))
                send({"headers": {header["wire"]: "own"}})
                assert [_expected([dict(arg, value="own") if arg is header else arg
                                   for arg in args])] == sent

        query = [arg for arg in args if "query" == arg["kind"]]
        if query:
            @add("the match comes before the client's params, which give what it lacks")
            def _():
                sent, ent, _h, send = opened(slot, args, matching(args),
                                             params=named([_changed(arg) for arg in query]))
                send()
                ent.match_set({name: val for name, val in matching(args).items()
                               if name not in named(query)})
                send()
                assert [_expected(args), _expected([_changed(arg) if "query" == arg["kind"] else arg
                                                    for arg in args])] == sent

        # An operation's only endpoint is taken whatever the match lacks.
        if needed and "" != slot["slot"] and 1 < len(_points(points, slot["op"])):
            @add("a required argument the match lacks stops the call before a request")
            def _():
                match = matching(args)
                del match[needed[-1]["name"]]
                sent, _ent, _h, send = opened(slot, args, match)
                _refused(send, "point_no_match")
                assert [] == sent

        plain = next((p for p in _points(points, "load") if _action(p) is None and
                      (p.get("response") or {}).get("binary") is not True), {})
        shared = [arg for arg in args if arg["name"] in [a["name"] for a in _declared(plain, arg["kind"])] and
                  arg["name"] not in ((plain.get("select") or {}).get("exist") or [])]
        if shared:
            @add("the entity's own load takes them from its call alone")
            def _():
                sent, ent, _h, _send = opened(slot, shared, matching(args), record=True)
                ent.load(_params(plain))
                ent.load(dict(_params(plain), **named(shared)))
                assert [[], _expected(shared)] == sent

        # What every call gives, each a value of its type where that is a plain one.
        every = [{"name": arg["name"], "value": _plain_value(arg, 0)}
                 for kind in ("params", "query", "header", "cookie")
                 for arg in _declared(slot["point"], kind) if arg["name"] in _held(slot)]
        if "validate" in (CONFIG.get("feature") or {}) and all(arg["value"] is not None for arg in every):
            @add("validate passes what the match holds, strict or not")
            def _():
                for strict in (False, True):
                    sent, _ent, _h, send = opened(slot, args, matching(every + args),
                                                  feature={"validate": {"active": True, "strict": strict}})
                    send()
                    assert [_expected(args)] == sent

        if "load" == slot["op"] and has("fs") and has("resume"):
            @add("a save that is resumed sends them on each request, from a kept token too")
            def _():
                path = os.path.join(_tmpdir(), "args.bin")

                def saved():
                    with open(path, "rb") as f:
                        return f.read()
                sent, _ent, h, _send = opened(slot, args, matching(args), cuts=(400,))
                h.save(path)
                assert file == saved()
                assert [_expected(args), _expected(args)] == sent

                os.unlink(path)
                _sent, _ent, h, _send = opened(slot, args, matching(args), {"attempts": 1}, cuts=(400,))
                token = _refused(lambda: h.save(path, {"keepPartial": True})).resume
                sent, _ent, h, _send = opened(slot, args, matching(args))
                h.save(path, {"resume": token})
                assert file == saved()
                assert [_expected(args)] == sent

    for slot, args in ARGUED:
        cases_of(slot, args)
    return out


ARGUMENT_CASES = _argument_cases()
UNARGUED = False if ARGUMENT_CASES else \
    "this SDK declares no binary slot that takes an argument outside its path"
if not NOSLOT:
    _lacking("arguments", UNARGUED)


@pytest.fixture(scope="module")
def arguments():
    yield ARGUMENTS
    _say("binary: arguments ran " + str(ARGUMENTS["ran"]) + " case(s), " +
         str(ARGUMENTS["failed"]) + " failed")


@slotted
@pytest.mark.parametrize("name,run", ARGUMENT_CASES, ids=[c[0] for c in ARGUMENT_CASES])
def test_binary_arguments(arguments, name, run):
    arguments["ran"] += 1
    try:
        run()
    except BaseException:
        arguments["failed"] += 1
        raise


# A save() broken inside its body and resumed: against a listener that
# serves one file per version and cuts its answers where a case says, and
# against the test store's simulated body faults.
RSIZE = 70000
RESUME = {"ran": 0, "failed": 0, "base": ""}


def _version(v):
    return bytes((i * 7 + v * 31) & 255 for i in range(RSIZE))


class _Plan:
    def __init__(self):
        self.reset()

    def reset(self):
        self.cuts = []
        self.version = 1
        self.weak = False
        self.norange = False
        self.lie = False
        self.retag_after = None
        self.unsized = False
        self.short_range = 0
        self.star_short = None
        self.nodigest = False
        self.gets = []

    def tag(self, v):
        return ("W/" if self.weak else "") + '"r' + str(v) + '"'


PLAN = _Plan()


class _ResumeHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        import socket
        import time
        PLAN.gets.append({k.lower(): v for k, v in self.headers.items()})
        # Taken before anything is answered: once the client has the headers,
        # the next case may have set its own.
        cut = PLAN.cuts.pop(0) if PLAN.cuts else None
        if PLAN.retag_after is not None and PLAN.retag_after < len(PLAN.gets):
            PLAN.version = 2
        body = _version(PLAN.version)
        read = FOUND["read"][0] if FOUND["read"] else None
        headers = {"content-type": _media(read) if read else "application/octet-stream",
                   "etag": PLAN.tag(PLAN.version), "accept-ranges": "bytes"}
        if not PLAN.nodigest:
            headers["repr-digest"] = _sha("sha-256", body)
        m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("range") or "")
        if_range = self.headers.get("if-range")
        honour = m is not None and not PLAN.norange and \
            (if_range is None or if_range == PLAN.tag(PLAN.version))
        status, part, star = 200, body, False
        if honour or (PLAN.lie and m is not None):
            start = int(m.group(1))
            end = (RSIZE - 1 if "" == m.group(2) else int(m.group(2))) - PLAN.short_range
            part = body[start:end + 1]
            status = 206
            star = PLAN.star_short is not None
            headers["content-range"] = "bytes " + str(start) + "-" + str(end) + "/" + \
                ("*" if star else str(RSIZE))
            if star:
                part = part[:len(part) - PLAN.star_short]
                PLAN.star_short = None
        # A body of no declared length is one chunk, so that a cut in it
        # still reads as a cut.
        chunked = star or (PLAN.unsized and 200 == status)
        if chunked:
            headers["transfer-encoding"] = "chunked"
        else:
            headers["content-length"] = str(len(part))
        self.send_response(status)
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        if chunked:
            self.wfile.write(("%x\r\n" % len(part)).encode("ascii"))
        if cut is None:
            self.wfile.write(part)
            if chunked:
                self.wfile.write(b"\r\n0\r\n\r\n")
            return
        self.wfile.write(part[:cut])
        self.wfile.flush()
        time.sleep(0.02)
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.close_connection = True

    def log_message(self, *args):
        pass


def _resume_cases():
    out = []

    def add(name):
        def wrap(fn):
            out.append((name, fn))
            return fn
        return wrap

    read = FOUND["read"][0] if FOUND["read"] else None
    if read is None or not has("fs"):
        return out

    def client(opts=None):
        return _client(RESUME["base"], opts)

    def file_in(directory=None):
        return os.path.join(directory or _tmpdir(), "r.bin")

    def content(path):
        with open(path, "rb") as f:
            return f.read()

    if has("resume"):
        @add("a cut body is asked again from where it stopped, If-Range on its validator")
        def _():
            PLAN.cuts = [1000]
            _ent, h = _handle(client(), read)
            file = file_in()
            seen = []
            h.save(file, None, {"progress": seen.append})
            assert _version(1) == content(file)
            assert 2 == len(PLAN.gets), len(PLAN.gets)
            assert "bytes=1000-" + str(RSIZE - 1) == PLAN.gets[1].get("range"), PLAN.gets[1]
            assert '"r1"' == PLAN.gets[1].get("if-range"), PLAN.gets[1]
            last = seen[-1]
            assert (RSIZE, 2, False) == (last["count"], last["attempt"], last["restarted"]), last
            assert [] == _partials(os.path.dirname(file))

        @add("three cuts at different offsets still make one whole file")
        def _():
            PLAN.cuts = [500, 20000, 9000]
            _ent, h = _handle(client(), read)
            file = file_in()
            h.save(file)
            assert _version(1) == content(file)
            assert 4 == len(PLAN.gets), len(PLAN.gets)
            assert ["bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999"] == \
                [g.get("range") for g in PLAN.gets[1:]]

        @add("a server that ignores the range restarts the file from zero, and says so")
        def _():
            PLAN.cuts = [4000]
            PLAN.norange = True
            _ent, h = _handle(client(), read)
            file = file_in()
            seen = []
            h.save(file, None, {"progress": seen.append})
            assert _version(1) == content(file)
            assert True is seen[-1]["restarted"], seen[-1]

        @add("a file that changes between attempts is never joined: it restarts whole")
        def _():
            PLAN.cuts = [30000]
            PLAN.retag_after = 1
            _ent, h = _handle(client(), read)
            file = file_in()
            h.save(file)
            assert _version(2) == content(file)
            assert '"r1"' == PLAN.gets[1].get("if-range")

        @add("with restart: false a changed file fails binary_changed, and leaves nothing")
        def _():
            PLAN.cuts = [30000]
            PLAN.retag_after = 1
            _ent, h = _handle(client({"restart": False}), read)
            directory = _tmpdir()
            _refused(lambda: h.save(file_in(directory)), "binary_changed")
            assert [] == os.listdir(directory)

        @add("a server that answers a resume with another version is refused")
        def _():
            PLAN.cuts = [30000]
            PLAN.retag_after = 1
            PLAN.lie = True
            _ent, h = _handle(client(), read)
            directory = _tmpdir()
            _refused(lambda: h.save(file_in(directory)), "binary_truncated")
            assert [] == os.listdir(directory)

        @add("a cut body of no declared length takes its length from the resume")
        def _():
            PLAN.cuts = [1000]
            PLAN.unsized = True
            _ent, h = _handle(client(), read)
            file = file_in()
            seen = []
            h.save(file, None, {"progress": seen.append})
            assert _version(1) == content(file)
            assert "bytes=1000-" == PLAN.gets[1].get("range"), PLAN.gets[1]
            assert RSIZE == seen[-1]["total"], seen[-1]

        @add("a resume of no declared length that stops short of the file is refused")
        def _():
            PLAN.cuts = [1000]
            PLAN.unsized = True
            PLAN.short_range = 100
            PLAN.nodigest = True
            _ent, h = _handle(client(), read)
            directory = _tmpdir()
            _refused(lambda: h.save(file_in(directory)), "binary_truncated")
            assert [] == os.listdir(directory)

        @add("a resume of unknown total is held to its own range, and asked again")
        def _():
            PLAN.cuts = [1000]
            PLAN.unsized = True
            PLAN.star_short = 2000
            PLAN.nodigest = True
            _ent, h = _handle(client(), read)
            file = file_in()
            h.save(file)
            assert _version(1) == content(file)
            assert ["bytes=1000-", "bytes=" + str(RSIZE - 2000) + "-" + str(RSIZE - 1)] == \
                [g.get("range") for g in PLAN.gets[1:]]

        @add("a weak validator means no resume: one request, and the failure is final")
        def _():
            PLAN.cuts = [1000]
            PLAN.weak = True
            _ent, h = _handle(client(), read)
            directory = _tmpdir()
            _refused(lambda: h.save(file_in(directory), {"keepPartial": True}))
            assert 1 == len(PLAN.gets)
            assert [] == os.listdir(directory)
            assert h.token() is None

        @add("the attempts option bounds the loop")
        def _():
            PLAN.cuts = [100, 100, 100, 100]
            _ent, h = _handle(client({"attempts": 3}), read)
            directory = _tmpdir()
            _refused(lambda: h.save(file_in(directory)))
            assert 3 == len(PLAN.gets), len(PLAN.gets)
            assert [] == os.listdir(directory)

        if has("digest"):
            @add("the digest is verified over the whole resumed file")
            def _():
                PLAN.cuts = [33333]
                _ent, h = _handle(client(), read)
                h.save(file_in())
                assert {"algorithm": "sha-256", "verified": True} == h.info()["digest"]

        @add("a kept partial resumes in another client from its token")
        def _():
            PLAN.cuts = [5000]
            directory = _tmpdir()
            file = file_in(directory)
            first = _handle(client({"attempts": 1}), read)[1]
            _refused(lambda: first.save(file, {"keepPartial": True}))
            token = first.token()
            assert (5000, RSIZE, '"r1"') == (token["offset"], token["size"], token["etag"]), token
            assert directory not in json.dumps(token), "the token names a path"
            assert 1 == len(_partials(directory))

            other = _handle(client(), read)[1]
            for bad in (dict(token, slot="other"), dict(token, offset=4000),
                        dict(token, etag='W/"r1"'), dict(token, part="../x.part")):
                _refused(lambda: other.save(file, {"resume": bad}), "binary_resume_invalid")
            assert 1 == len(PLAN.gets)
            other.save(file, {"resume": token})
            assert _version(1) == content(file)
            assert "bytes=5000-69999" == PLAN.gets[1].get("range")
            assert '"r1"' == PLAN.gets[1].get("if-range")
            assert [] == _partials(directory)

        if has("stream"):
            @add("stream() is not resumed: a cut stream fails once")
            def _():
                PLAN.cuts = [1000]
                _ent, h = _handle(client(), read)
                reader = h.stream()
                _refused(lambda: b"".join(reader))
                assert 1 == len(PLAN.gets)

        # The same loop against the store and its simulated faults: no socket.
        seed = _version(3)

        def offline(net):
            return ProjectNameSDK.test({
                "entity": {read["entity"]: {"p1": _params(read["point"])}},
                "binary": {read["entity"]: {"p1": {read["slot"] or "$body": {
                    "data": list(seed), "type": _media(read)}}}},
                "net": net,
            }, at_path({"feature": {"binary": {"active": True}}}))

        @add("offline: a cut in the store's answer is resumed to the whole file")
        def _():
            _ent, h = _handle(offline({"body": {"cut": {"after": 12345, "times": 2}}}), read)
            file = file_in()
            h.save(file)
            assert seed == content(file)
            if has("digest"):
                assert True is h.info()["digest"]["verified"], h.info()

        if has("digest"):
            @add("offline: a corrupt byte fails the digest, and nothing is kept")
            def _():
                _ent, h = _handle(offline({"body": {"corrupt": {"at": 777}}}), read)
                directory = _tmpdir()
                _refused(lambda: h.save(file_in(directory), {"keepPartial": True}),
                         "binary_digest_mismatch")
                assert [] == os.listdir(directory)

        @add("offline: a stall shorter than the idle limit is waited through")
        def _():
            slept = []
            _ent, h = _handle(offline({"sleep": slept.append,
                                       "body": {"stall": {"after": 100, "ms": 5}}}), read)
            file = file_in()
            h.save(file)
            assert seed == content(file)
            assert [5] == slept, slept
    else:
        @add("without the resume plugin a cut save fails once, and a token is refused")
        def _():
            PLAN.cuts = [1000]
            _ent, h = _handle(client(), read)
            directory = _tmpdir()
            _refused(lambda: h.save(file_in(directory), {"keepPartial": True}))
            assert 1 == len(PLAN.gets)
            assert [] == os.listdir(directory)
            err = _refused(lambda: h.save(file_in(directory), {"resume": {"binary$": "resume"}}),
                           "binary_feature_inactive")
            assert "resume plugin" in str(err), str(err)
    return out


RESUME_CASES = _resume_cases()
if not NOSLOT and not _lacking("resume", READ) and not RESUME_CASES:
    _say("binary: resume ran 0 case(s), 0 failed")


@pytest.fixture(scope="module")
def resume():
    server, base = _serve(_ResumeHandler)
    RESUME["base"] = base
    yield RESUME
    server.shutdown()
    server.server_close()
    _say("binary: resume ran " + str(RESUME["ran"]) + " case(s), " + str(RESUME["failed"]) + " failed")


@slotted
def test_this_sdk_has_a_save_to_resume():
    assert 0 < len(RESUME_CASES) or not FOUND["read"] or not has("fs"), "no resume case was built"


@slotted
@pytest.mark.parametrize("name,run", RESUME_CASES, ids=[c[0] for c in RESUME_CASES])
def test_binary_resume(resume, name, run):
    resume["ran"] += 1
    PLAN.reset()
    try:
        run()
    except BaseException:
        resume["failed"] += 1
        raise


# What a server, the path or a caller's callback may do to a transfer, each
# case on a scripted system.fetch unless it names a listener.
class _Scripted:
    def __init__(self, reply, drain=False):
        self.reply = reply
        self.drain = drain
        self.calls = []

    def fetch(self, fullurl, fetchdef):
        size = 0
        body = fetchdef.get("body")
        if self.drain and body is not None:
            data = b"".join(iter(lambda: body.read(65536), b"")) if callable(getattr(body, "read", None)) \
                else body if isinstance(body, bytes) else str(body).encode("utf-8")
            size = len(data)
        self.calls.append({"url": fullurl, "def": fetchdef, "size": size})
        return self.reply(fullurl, fetchdef, len(self.calls)), None


def _answer(status, headers=None, body=None):
    res = {"status": status, "statusText": http.client.responses.get(status, ""),
           "headers": {k.lower(): v for k, v in (headers or {}).items()}}
    if status not in (204, 304) and body is not None:
        res["stream"] = io.BytesIO(body) if isinstance(body, bytes) else \
            io.BytesIO(body.encode("utf-8")) if isinstance(body, str) else body
    return res


def _json_answer(status, text):
    return {"status": status, "statusText": http.client.responses.get(status, ""),
            "headers": {"content-type": "application/json"}, "json": lambda: json.loads(text),
            "body": text}


def _media(slot):
    return (slot["point"].get("response") or {}).get("media") or "application/octet-stream"


def _via(scripted, opts=None, sdkopts=None):
    return _client("http://api.test", opts, dict(sdkopts or {}, system={"fetch": scripted.fetch}))


# A body that counts what its consumer pulled, and whether it was closed.
class _Counted:
    def __init__(self, chunks, size):
        self.chunks, self.size, self.pulls, self.closed = chunks, size, 0, False

    def read(self, _size=-1):
        if self.closed:
            raise ValueError("read of a closed body")
        self.pulls += 1
        return b"" if self.chunks < self.pulls else bytes([self.pulls & 255]) * self.size

    def close(self):
        self.closed = True


# A body that gives head and then fails with a platform error naming a path.
class _Failing:
    def __init__(self, head):
        self.head, self.done = head, False

    def read(self, _size=-1):
        if not self.done:
            self.done = True
            return self.head
        raise ConnectionResetError("read /local/x: connection reset by peer")


class _Closing(io.BytesIO):
    was_closed = False

    def close(self):
        self.was_closed = True
        super().close()


# A caller's stream that records being closed and yields forever.
class _Endless:
    def __init__(self):
        self.produced, self.closed = 0, False

    def read(self, _size=-1):
        if self.closed:
            raise ValueError("read of a closed stream")
        self.produced += 1
        return bytes(1024)

    def close(self):
        self.closed = True


def _err_text(err):
    return str(err) + repr(err) + json.dumps({"result": getattr(err, "result", None),
                                              "spec": getattr(err, "spec", None)}, default=str)


def _mkfifo(path):
    try:
        os.mkfifo(path)
        return True
    except (AttributeError, OSError):
        return False


# The hardening of a resumed download: a token's partial, its continuation
# and its digest, each on a scripted system.fetch.
def _resume_hardening_cases():
    out = []

    def add(name):
        def wrap(fn):
            out.append((name, fn))
            return fn
        return wrap

    if not FOUND["read"] or not has("fs") or not has("resume"):
        return out
    read = FOUND["read"][0]
    media = _media(read)
    size = 20000
    full = bytes((i * 11 + 17) & 255 for i in range(size))

    def typed(extra=None):
        return dict({"content-type": media}, **(extra or {}))

    def scripted(reply):
        return _Scripted(lambda u, d, n: reply(u, d, n))

    def cut(at, headers=None):
        return _answer(200, typed(dict({"etag": '"k1"', "content-length": str(size)}, **(headers or {}))),
                       _Failing(full[:at]))

    # A 206 for the rest of the file from `first`, each header overridable,
    # or left out when given as None.
    def rest(first, over=None, body=None):
        headers = typed({"etag": '"k1"', "content-range": "bytes " + str(first) + "-" + str(size - 1) +
                         "/" + str(size), "content-length": str(size - first)})
        for name, value in (over or {}).items():
            if value is None:
                headers.pop(name, None)
            else:
                headers[name] = value
        return _answer(206, headers, full[first:] if body is None else body)

    def content(path):
        with open(path, "rb") as f:
            return f.read()

    # A save broken at `at` bytes that kept its partial.
    def kept(at=5000):
        directory = _tmpdir()
        file = os.path.join(directory, "k.bin")
        _ent, h = _handle(_via(scripted(lambda u, d, n: cut(at)), {"attempts": 1}), read)
        err = _refused(lambda: h.save(file, {"keepPartial": True}))
        token = h.token()
        part = os.path.join(directory, str((token or {}).get("part")))
        return {"dir": directory, "file": file, "err": err, "token": token, "part": part, "h": h,
                "bytes": lambda: content(part)}

    def link_made(aim, link):
        try:
            os.symlink(aim, link)
            return True
        except (OSError, NotImplementedError):
            return False

    @add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was")
    def _():
        k = kept()
        assert "binary_truncated" == k["err"].code, k["err"].code
        before = k["bytes"]()
        others = (("no etag", lambda: rest(5000, {"etag": None})),
                  ("a weak etag", lambda: rest(5000, {"etag": 'W/"k1"'})),
                  ("another etag", lambda: rest(5000, {"etag": '"k2"'})),
                  ("another first byte", lambda: rest(4000)),
                  ("another total", lambda: rest(5000, {"content-range": "bytes 5000-19999/30000"})),
                  ("no total", lambda: rest(5000, {"content-range": "bytes 5000-19999/*"})))
        for name, reply in others:
            s = scripted(lambda u, d, n: reply())
            err = _refused(lambda: _handle(_via(s), read)[1].save(k["file"], {"resume": k["token"]}))
            assert "binary_resume_invalid" == err.code, (name, err.code, str(err))
            assert before == k["bytes"](), name
            assert not os.path.exists(k["file"]), name
        whole = scripted(lambda u, d, n: _answer(200, typed({"etag": '"k2"', "content-length": str(size)}),
                                                 full))
        _refused(lambda: _handle(_via(whole, {"restart": False}), read)[1].save(
            k["file"], {"resume": k["token"]}), "binary_changed")
        assert before == k["bytes"]()
        elsewhere = dict(k["token"], match=dict(k["token"]["match"], other="p2"))
        s = scripted(lambda u, d, n: rest(5000))
        _refused(lambda: _handle(_via(s), read)[1].save(k["file"], {"resume": elsewhere}),
                 "binary_resume_invalid")
        assert 0 == len(s.calls)
        t = scripted(lambda u, d, n: rest(5000, {"content-digest": _sha("sha-256", full[5000:])}))
        _ent, h = _handle(_via(t), read)
        h.save(k["file"], {"resume": k["token"]})
        assert full == content(k["file"])
        assert True is not (h.info().get("digest") or {}).get("verified"), "a digest of the part verified the file"
        assert [] == _partials(k["dir"])

    @add("H24: a continuation that sends more than it declared, or starts elsewhere, is final")
    def _():
        k = kept()
        more = scripted(lambda u, d, n: rest(5000, {}, full[5000:] + bytes(100)))
        _refused(lambda: _handle(_via(more), read)[1].save(k["file"], {"resume": k["token"]}),
                 "binary_truncated")
        assert 1 == len(more.calls), len(more.calls)
        assert not os.path.exists(k["file"])
        directory = _tmpdir()
        s = scripted(lambda u, d, n: cut(5000) if 1 == n else rest(6000))
        _refused(lambda: _handle(_via(s), read)[1].save(os.path.join(directory, "g.bin")),
                 "binary_truncated")
        assert 2 == len(s.calls), len(s.calls)
        assert [] == os.listdir(directory)

    @add("H40: a continuation is checked as the first answer is: its media type and its coding")
    def _():
        for name, over in (("another media type", {"content-type": "text/html"}),
                           ("a coded answer", {"content-encoding": "gzip"})):
            directory = _tmpdir()
            file = os.path.join(directory, "g.bin")
            s = scripted(lambda u, d, n: cut(5000) if 1 == n else rest(5000, over))
            err = _refused(lambda: _handle(_via(s), read)[1].save(file, {"keepPartial": True}),
                           "binary_type_unexpected")
            assert 2 == len(s.calls), name
            assert not os.path.exists(file), name
            assert full[:5000] == content(os.path.join(directory, str(getattr(err, "resume", {}).get("part")))), \
                name + ": the continuation was written"

            bare = _tmpdir()
            t = scripted(lambda u, d, n: cut(5000) if 1 == n else rest(5000, over))
            _refused(lambda: _handle(_via(t), read)[1].save(os.path.join(bare, "g.bin")),
                     "binary_type_unexpected")
            assert [] == os.listdir(bare), name

            k = kept()
            before = k["bytes"]()
            u = scripted(lambda u_, d, n: rest(5000, over))
            _refused(lambda: _handle(_via(u), read)[1].save(k["file"], {"resume": k["token"]}),
                     "binary_type_unexpected")
            assert before == k["bytes"](), name
            assert not os.path.exists(k["file"]), name

    if has("digest"):
        @add("H41: a digest on a resumed download is verified, or it does not count")
        def _():
            def part(alg):
                return _sha(alg, full[5000:])
            wrong = _sha("sha-256", b"another file")

            def resumed(over, opts=None):
                k = kept()
                before = k["bytes"]()
                _ent, h = _handle(_via(scripted(lambda u, d, n: rest(5000, over)), opts), read)
                err = None
                try:
                    h.save(k["file"], {"resume": k["token"]})
                except Exception as e:
                    err = e
                return k, h, err, before

            k, h, err, before = resumed({"content-digest": wrong})
            assert "binary_digest_mismatch" == getattr(err, "code", None), "a wrong digest of the part passed"
            assert not os.path.exists(k["file"])

            k, h, err, before = resumed({"content-digest": part("sha-256")}, {"digest": {"required": True}})
            assert "binary_digest_required" == getattr(err, "code", None), \
                "a digest of the part stood for the file"
            assert not os.path.exists(k["file"])
            assert before == k["bytes"]()

            k, h, err, before = resumed({"content-digest": part("sha-256")})
            assert err is None, err
            assert True is not (h.info().get("digest") or {}).get("verified"), \
                "a digest of the part verified the file"

            for alg in ("sha-256", "sha-512"):
                k, h, err, before = resumed({"repr-digest": _sha(alg, full)}, {"digest": {"required": True}})
                assert err is None, (alg, err)
                assert full == content(k["file"]), alg
                assert {"algorithm": alg, "verified": True} == h.info()["digest"], alg

            k, h, err, before = resumed({"repr-digest": wrong})
            assert "binary_digest_mismatch" == getattr(err, "code", None)
            assert not os.path.exists(k["file"])

            directory = _tmpdir()
            s = scripted(lambda u, d, n: cut(5000) if 1 == n else rest(5000, {"content-digest": wrong}))
            _refused(lambda: _handle(_via(s), read)[1].save(os.path.join(directory, "g.bin")),
                     "binary_digest_mismatch")
            assert [] == os.listdir(directory)
            t = scripted(lambda u, d, n: cut(5000, {"repr-digest": _sha("sha-256", full)}) if 1 == n else
                         rest(5000, {"content-digest": part("sha-256")}))
            _ent, h = _handle(_via(t), read)
            h.save(os.path.join(directory, "g.bin"))
            assert full == content(os.path.join(directory, "g.bin"))
            assert True is h.info()["digest"]["verified"]

    @add("H25: a kept partial that is a link, has another name, or other content is refused")
    def _():
        k = kept()
        assert isinstance(k["token"].get("sha256"), str), "the token binds no content"
        before = k["bytes"]()
        victim = os.path.join(_tmpdir(), "victim.bin")

        def resume(file=None, token=None):
            s = scripted(lambda u, d, n: rest(5000))
            err = _refused(lambda: _handle(_via(s), read)[1].save(file or k["file"],
                                                                 {"resume": token or k["token"]}))
            assert 0 == len(s.calls)
            return err.code

        with open(victim, "wb") as f:
            f.write(before)
        os.rename(k["part"], k["part"] + ".away")
        if link_made(victim, k["part"]):
            assert "binary_resume_invalid" == resume(), "a link"
            assert before == content(victim)
            os.unlink(k["part"])
        else:
            _say("binary: hardening: no symbolic link can be made here; the link half is not run")
        os.rename(k["part"] + ".away", k["part"])

        try:
            os.link(k["part"], victim + ".hard")
            linked = True
        except OSError:
            linked = False
            _say("binary: hardening: no hard link can be made here; the second-link half is not run")
        if linked:
            assert "binary_resume_invalid" == resume(), "a second link"
            os.unlink(victim + ".hard")

        other = bytearray(before)
        other[100] ^= 0xFF
        with open(k["part"], "wb") as f:
            f.write(other)
        assert "binary_resume_invalid" == resume(), "other content"
        assert bytes(other) == k["bytes"]()
        with open(k["part"], "wb") as f:
            f.write(before)

        assert "binary_resume_invalid" == resume(os.path.join(k["dir"], "z.bin")), "another destination"
        assert "binary_resume_invalid" == resume(os.path.join(k["dir"], "k")), "a destination it prefixes"
        assert "binary_resume_invalid" == resume(k["file"], dict(k["token"], sha256=None)), "no hash"
        assert before == k["bytes"]()
        assert not os.path.exists(k["file"])

    probe = os.path.join(_tmpdir(), "probe")
    if link_made(probe + ".aim", probe):
        @add("H25: a partial swapped for a link while it is written is never moved into place")
        def _():
            k = kept()
            victim = os.path.join(_tmpdir(), "victim.bin")
            with open(victim, "w") as f:
                f.write("VICTIM")
            swapped = []

            def progress(_p):
                if swapped:
                    return
                swapped.append(True)
                os.rename(k["part"], k["part"] + ".away")
                os.symlink(victim, k["part"])
            s = scripted(lambda u, d, n: rest(5000))
            _refused(lambda: _handle(_via(s), read)[1].save(k["file"], {"resume": k["token"]},
                                                            {"progress": progress}),
                     "binary_resume_invalid")
            assert swapped, "no progress was reported"
            with open(victim) as f:
                assert "VICTIM" == f.read()
            assert not os.path.exists(k["file"]), "the destination was written"
    else:
        _say("binary: hardening: no symbolic link can be made here; the swap case is not run")

    @add("H26: a failed save's token is on its error, and a later save of the slot keeps it")
    def _():
        directory = _tmpdir()
        s = scripted(lambda u, d, n: cut(7000) if 1 == n else
                     rest(7000) if any("range" == str(h).lower() for h in (d.get("headers") or {})) else
                     _answer(200, typed({"etag": '"k1"'}), full))
        _ent, h = _handle(_via(s, {"attempts": 1}), read)
        err = _refused(lambda: h.save(os.path.join(directory, "a.bin"), {"keepPartial": True}))
        assert 7000 == (getattr(err, "resume", None) or {}).get("offset"), getattr(err, "resume", None)
        assert directory not in _err_text(err) + json.dumps(err.resume), "the error names a path"
        # The error masks a credential that the token's match holds.
        token = h.token()
        assert dict(err.resume, match=token["match"]) == token
        h.save(os.path.join(directory, "b.bin"))
        assert token == h.token()
        h.save(os.path.join(directory, "a.bin"), {"resume": err.resume})
        assert full == content(os.path.join(directory, "a.bin"))
        assert h.token() is None
        assert ["a.bin", "b.bin"] == sorted(os.listdir(directory))

    # The sink's file calls are faulted where it makes them: its positioned
    # write and read, and the platform's ftruncate, fsync and close.
    fsmod = sys.modules[type(_client("http://api.test")._binary._plugins["fs"]).__module__]

    def oserror(code):
        return OSError(code, os.strerror(code))

    # A disk that fills: the first write passes, the second writes half of
    # what it is given, and every one after fails.
    def filling():
        real = fsmod._write_at
        calls = []

        def write_at(fd, view, position):
            calls.append(position)
            if 2 < len(calls):
                raise oserror(errno.ENOSPC)
            return real(fd, view[:len(view) // 2] if 2 == len(calls) else view, position)
        return mock.patch.object(fsmod, "_write_at", write_at)

    def stuck():
        return mock.patch.object(os, "ftruncate", side_effect=oserror(errno.EIO))

    def failed_sync():
        return mock.patch.object(os, "fsync", side_effect=oserror(errno.EIO))

    # A close that fails has still let its descriptor go.
    def failed_close():
        real = os.close

        def close(fd):
            real(fd)
            raise oserror(errno.EIO)
        return mock.patch.object(os, "close", close)

    # The whole file, with a strong validator, a quarter at a time.
    def quarters():
        return _Let(*[full[at:at + size // 4] for at in range(0, size, size // 4)])

    def entire(body, etag='"k1"'):
        return _answer(200, typed({"etag": etag, "content-length": str(size)}), body)

    @add("H44: a write that fails partway through a chunk keeps the partial its token resumes")
    def _():
        directory = _tmpdir()
        file = os.path.join(directory, "w.bin")
        with filling():
            err = _refused(lambda: _handle(_via(scripted(lambda u, d, n: entire(quarters()))),
                                           read)[1].save(file, {"keepPartial": True}))
        assert "binary_path_refused" == getattr(err, "code", None), (getattr(err, "code", None), str(err))
        token = getattr(err, "resume", None)
        assert 0 < (token or {}).get("offset", 0), "the error carries no token"
        part = os.path.join(directory, str(token["part"]))
        assert os.path.exists(part), "the token's partial is gone"
        held = os.path.getsize(part)
        assert token["offset"] == held, "the partial holds %d bytes, its token %d" % (held, token["offset"])
        _handle(_via(scripted(lambda u, d, n: rest(token["offset"]))), read)[1].save(file, {"resume": token})
        assert full == content(file)
        assert [] == _partials(directory)

    @add("H44: a partial that cannot be rolled back is not kept")
    def _():
        directory = _tmpdir()
        file = os.path.join(directory, "w.bin")
        _ent, h = _handle(_via(scripted(lambda u, d, n: entire(quarters()))), read)
        with filling(), stuck() as cutback:
            err = _refused(lambda: h.save(file, {"keepPartial": True}))
        assert "binary_path_refused" == getattr(err, "code", None), (getattr(err, "code", None), str(err))
        kept_token = getattr(err, "resume", None)
        assert kept_token is None, "the error carries a token from %s" % kept_token.get("offset")
        assert h.token() is None, "the client holds a token for the slot"
        assert [] == _partials(directory), "a partial is left beside the destination"
        assert not os.path.exists(file), "the destination was written"
        assert 0 < cutback.call_count, "the partial was never cut back"

    @add("H44: a restart whose truncation fails lets its answer go")
    def _():
        directory = _tmpdir()
        restarted = quarters()
        s = scripted(lambda u, d, n: cut(5000) if 1 == n else entire(restarted, '"k2"'))
        _ent, h = _handle(_via(s), read)
        with stuck():
            err = _refused(lambda: h.save(os.path.join(directory, "g.bin"), {"keepPartial": True}))
        assert os.strerror(errno.EIO) in str(err), str(err)
        assert 2 == len(s.calls), len(s.calls)
        assert 1 == restarted.released, "the restart's answer was let go %d time(s)" % restarted.released
        assert [] == _partials(directory), "a partial is left beside the destination"
        assert h.token() is None, "the client holds a token for the slot"

    if has("digest"):
        @add("H44: a resume whose partial cannot be re-read lets its answer go")
        def _():
            k = kept()
            continued = _Let(full[5000:])
            armed = []

            def reply(_u, _d, _n):
                armed.append(True)
                return rest(5000, {"repr-digest": _sha("sha-256", full)}, continued)
            real = fsmod._read_at

            def read_at(fd, count, position):
                if armed:
                    raise oserror(errno.EIO)
                return real(fd, count, position)
            with mock.patch.object(fsmod, "_read_at", read_at):
                err = _refused(lambda: _handle(_via(scripted(reply)), read)[1].save(
                    k["file"], {"resume": k["token"]}))
            assert os.strerror(errno.EIO) in str(err), str(err)
            assert 1 == continued.released, "the continuation was let go %d time(s)" % continued.released

    @add("H45: a save whose final sync or close fails places nothing")
    def _():
        for call, fault in (("sync", failed_sync), ("close", failed_close)):
            directory = _tmpdir()
            file = os.path.join(directory, "c.bin")
            _ent, h = _handle(_via(scripted(lambda u, d, n: _answer(200, typed(), full))), read)
            with fault():
                err = _refused(lambda: h.save(file))
            assert "binary_path_refused" == getattr(err, "code", None), (call, getattr(err, "code", None), str(err))
            assert not os.path.exists(file), call + ": the destination was written"
            assert [] == _partials(directory), call + ": a partial is left beside the destination"
        k = kept()
        _ent, h = _handle(_via(scripted(lambda u, d, n: rest(5000))), read)
        with failed_close():
            err = _refused(lambda: h.save(k["file"], {"resume": k["token"]}))
        assert "binary_path_refused" == getattr(err, "code", None), ("resumed", getattr(err, "code", None), str(err))
        assert not os.path.exists(k["file"]), "resumed: the destination was written"
        assert [] == _partials(k["dir"]), "resumed: a partial is left beside the destination"

    # Every answer the loop leaves behind is let go once: a cut one before
    # the rest is asked for, a refused continuation as it fails, an aborted
    # one where the signal stopped it.
    @add("every answer the loop leaves is let go once, a broken one before the rest is asked for")
    def _():
        import time
        head = 5000
        problems = []

        def expect(good, what):
            if not good:
                problems.append(what)

        def whole(body):
            return _answer(200, typed({"etag": '"k1"', "content-length": str(size)}), body)

        def reset():
            return ConnectionResetError("read: connection reset by peer")

        a = _Let(full[:head], reset())
        b = _Let(full[head:2 * head], reset())
        c = _Let(full[2 * head:])
        seen = []

        def twice(_u, _d, n):
            if 1 == n:
                return whole(a)
            if 2 == n:
                seen.append(a.released)
                return rest(head, None, b)
            seen.append(b.released)
            return rest(2 * head, None, c)
        file = os.path.join(_tmpdir(), "r.bin")
        _handle(_via(scripted(twice)), read)[1].save(file)
        assert full == content(file), "the file is not the whole"
        expect([1, 1] == seen, "cut: released before each ask " + str(seen))
        expect([1, 1, 1] == [a.released, b.released, c.released],
               "cut: released %d, %d, %d" % (a.released, b.released, c.released))

        d = _Let(full[:head], reset())
        e = _Let(full[head + 1:])
        refused = scripted(lambda _u, _d, n: whole(d) if 1 == n else rest(head + 1, None, e))
        _refused(lambda: _handle(_via(refused), read)[1].save(os.path.join(_tmpdir(), "r.bin")),
                 "binary_truncated")
        expect(1 == d.released and 1 == e.released, "refused: released %d, %d" % (d.released, e.released))

        f = _Let(full[:head], full[head:])
        signal = threading.Event()
        aborted = scripted(lambda _u, _d, _n: whole(f))
        _refused(lambda: _handle(_via(aborted), read)[1].save(
            os.path.join(_tmpdir(), "r.bin"), None, {"signal": signal, "progress": lambda _p: signal.set()}),
            "request_aborted")
        expect(1 == f.released, "aborted: released %d" % f.released)

        # The stalled body is given as the transport gives one, so the idle
        # limit times it; a read past that limit times out, as a socket's does.
        limits = []

        def stall():
            idle = limits[0][1]
            time.sleep(min(0.8, idle))
            return TimeoutError("timed out") if idle < 0.8 else full[head:]
        g = _Let(full[:head], stall)
        h2 = _Let(full[head:])
        stall_seen = []

        def stalled(_u, d_, n):
            if 1 == n:
                limits.append(d_.get("limits"))
                return dict(whole(None), body=g)
            stall_seen.append(g.released)
            return rest(head, None, h2)
        saved = os.path.join(_tmpdir(), "r.bin")
        _handle(_via(scripted(stalled), {"idle": 200}), read)[1].save(saved)
        assert full == content(saved), "the stalled file is not the whole"
        expect([1] == stall_seen and 1 == g.released and 1 == h2.released,
               "stall: at ask %s, released %d, %d" % (stall_seen, g.released, h2.released))

        s1 = _Let(full[:head])
        s2 = _Let(full[head:])
        short_seen = []

        def short(_u, _d, n):
            if 1 == n:
                return whole(s1)
            short_seen.append(s1.released)
            return rest(head, None, s2)
        ended = os.path.join(_tmpdir(), "r.bin")
        _handle(_via(scripted(short)), read)[1].save(ended)
        assert full == content(ended), "the short file is not the whole"
        expect([1] == short_seen and 1 == s1.released and 1 == s2.released,
               "short: at ask %s, released %d, %d" % (short_seen, s1.released, s2.released))

        # A whole body given as the transport gives one is read under the
        # limits, by a reader that closes it at its end.
        w = _Let(full)
        timed = os.path.join(_tmpdir(), "r.bin")
        _handle(_via(scripted(lambda _u, _d, _n: dict(whole(None), body=w))), read)[1].save(timed)
        assert full == content(timed), "the timed file is not the whole"
        expect(1 == w.released, "timed: released %d" % w.released)
        assert not problems, "; ".join(problems)

    # A transport of the caller's may return an answer and an error at once. The project
    # may start retry for every client: one body serves one attempt.
    def beside_error(given, first=None):
        calls = []

        def fetch(_u, _d):
            calls.append(1)
            if first is not None and 1 == len(calls):
                return first(), None
            return given(), ConnectionResetError("read: connection reset by peer")
        sdk = _client("http://api.test", {"attempts": 2}, {"system": {"fetch": fetch}},
                      {"retry": {"active": False}})
        err = _refused(lambda: _handle(sdk, read)[1].save(os.path.join(_tmpdir(), "e.bin")))
        return len(calls), err

    def same(err, alone):
        assert getattr(alone, "code", None) == getattr(err, "code", None) and str(alone) == str(err), \
            "the save failed with %s (%s), the error alone with %s (%s)" % (
                getattr(err, "code", None), err, getattr(alone, "code", None), alone)

    @add("H46: an answer returned beside an error is let go")
    def _():
        _asked, alone = beside_error(lambda: None, lambda: cut(5000))
        beside = _Let(full[5000:])
        asked, err = beside_error(lambda: rest(5000, None, beside), lambda: cut(5000))
        assert 2 == asked, "%d request(s)" % asked
        same(err, alone)
        assert 1 == beside.released, \
            "the answer returned beside the error was let go %d time(s)" % beside.released

    @add("H46: an answer returned beside an error to a save's first request is let go")
    def _():
        _asked, alone = beside_error(lambda: None)
        beside = _Let(full)
        _asked, err = beside_error(lambda: _answer(
            200, typed({"etag": '"k1"', "content-length": str(size)}), beside))
        same(err, alone)
        assert 1 == beside.released, \
            "the answer returned beside the error was let go %d time(s)" % beside.released

    return out


def _hardening_cases(stall_base):
    out = []
    file = b"FILE-" + b"x" * 995

    def add(name):
        def wrap(fn):
            out.append((name, fn))
            return fn
        return wrap

    def scripted(reply, drain=False):
        return _Scripted(lambda u, d, n: reply(u, d, n), drain)

    if FOUND["read"]:
        read = FOUND["read"][0]
        media = _media(read)

        def typed(extra=None):
            return dict({"content-type": media}, **(extra or {}))

        @add("H1: a 204, a 300 and a redirect past the hop limit are their status errors")
        def _():
            for status in (204, 300):
                s = scripted(lambda u, d, n: _answer(status, typed(), "CHOICES"))
                err = _refused(lambda: _handle(_via(s), read)[1].bytes(), "request_status")
                assert status == err.status, (status, err.status)
            loop = scripted(lambda u, d, n: _answer(302, typed({"location": u}), "NOT-THE-FILE"))
            err = _refused(lambda: _handle(_via(loop), read)[1].bytes(), "request_status")
            assert 302 == err.status and 6 == len(loop.calls), (err.status, len(loop.calls))

        @add("H2: a Content-Range other than the range asked, or unparsable, is refused")
        def _():
            for rng, header in (({"last": 10}, "bytes 0-9/*"), ({"start": 0, "length": 10}, "bytes 0-9/5"),
                                ({"start": 5, "length": 3}, "bytes 7-5/*"),
                                ({"start": 0, "length": 10}, "bytes 0-9/99999999999999999999"),
                                ({"start": 0, "length": 10}, "bytes +0-9/10"),
                                ({"start": 0, "length": 10}, "bytes 0x0-9/10")):
                s = scripted(lambda u, d, n: _answer(206, typed({"content-range": header,
                                                                 "content-length": "10"}), file[:10]))
                _refused(lambda: _handle(_via(s), read)[1].bytes({"range": rng}), "binary_truncated")
            s = scripted(lambda u, d, n: _answer(206, typed({"content-range": "bytes 0-9/1000",
                                                             "content-length": "10"}), file[:10]))
            assert file[:10] == _handle(_via(s), read)[1].bytes({"range": {"start": 0, "length": 10}})

        @add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large")
        def _():
            s = scripted(lambda u, d, n: _answer(200, typed({"content-length": "0x10"}), file))
            assert len(file) == len(_handle(_via(s), read)[1].bytes())
            for length in ("99999999999999999999", "9007199254740993"):
                s = scripted(lambda u, d, n: _answer(200, typed({"content-length": length}), file))
                err = _refused(lambda: _handle(_via(s), read)[1].bytes(), "binary_too_large")
                assert "does not fit a safe integer" in str(err), str(err)

        @add("H4: a body that ends before its declared length is binary_truncated, its cause unseen")
        def _():
            s = scripted(lambda u, d, n: _answer(200, typed({"content-length": "10"}), _Failing(bytes(5))))
            err = _refused(lambda: _handle(_via(s), read)[1].bytes(), "binary_truncated")
            assert "/local/x" not in _err_text(err), _err_text(err)

        @add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid")
        def _():
            if has("stream"):
                for bad in (-1, float("nan"), float("inf"), 1.5):
                    s = scripted(lambda u, d, n: _answer(200, typed(), file))
                    assert file == b"".join(_handle(_via(s, {"size": {"max": bad}}), read)[1].stream()), bad
            for bad in (-1, 1.5, float("nan")):
                s = scripted(lambda u, d, n: _answer(200, typed(), file))
                assert file == _handle(_via(s, {"idle": bad, "connect": bad}), read)[1].bytes(), bad
            s = scripted(lambda u, d, n: _answer(200, typed(), file))
            _refused(lambda: _handle(_via(s), read)[1].bytes(
                {"range": {"start": 2 ** 53 - 1, "length": 2}}), "binary_range_invalid")
            assert 0 == len(s.calls)

        @add("H6: a digest that does not parse fails closed; of two, the last counts")
        def _():
            s = scripted(lambda u, d, n: _answer(200, typed({"repr-digest": "sha-256=:not base64!:"}), file))
            err = _refused(lambda: _handle(_via(s), read)[1].bytes(), "binary_digest_mismatch")
            assert "sha-256 digest is not a base64 value" in str(err), str(err)
            s = scripted(lambda u, d, n: _answer(200, typed({"repr-digest": _sha("sha-256", b"x") + ", " +
                                                             _sha("sha-256", file)}), file))
            _ent, h = _handle(_via(s), read)
            assert file == h.bytes()
            assert has("digest") == h.info()["digest"]["verified"]

        @add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled")
        def _():
            body = _Counted(1024, 1024)
            s = scripted(lambda u, d, n: _answer(500, {"content-type": "application/json"}, body))
            err = _refused(lambda: _handle(_via(s), read)[1].bytes())
            assert 500 == err.status, err.status
            assert body.pulls <= 64 + 3 and body.closed, (body.pulls, body.closed)

        @add("H13: the explain record never holds the transfer record")
        def _():
            canary = b"H13-CANARY-" + b"z" * 40
            s = scripted(lambda u, d, n: _answer(200, typed(), canary))
            explain = {}
            _handle(_via(s), read)[1].bytes(None, {"explain": explain})
            assert explain.get("fetchdef") is not None, explain
            assert "transfer" not in explain["fetchdef"] and "reopen" not in explain["fetchdef"]
            assert canary.decode() not in json.dumps(explain, default=str)

        @add("H16: a refused or abandoned download releases its body")
        def _():
            wrong = _Counted(10, 100)
            s = scripted(lambda u, d, n: _answer(200, {"content-type": "text/html"}, wrong))
            _refused(lambda: _handle(_via(s), read)[1].bytes(), "binary_type_unexpected")
            assert wrong.closed, "the refused body was not closed"
            if has("stream"):
                left = _Counted(10, 100)
                s = scripted(lambda u, d, n: _answer(200, typed(), left))
                reader = _handle(_via(s), read)[1].stream()
                for _c in reader:
                    break
                reader.close()
                assert left.closed, "an abandoned stream() did not close its body"

        @add("H17: the feature knows its records by identity, without keeping them")
        def _():
            seen = []

            def fetch(_u, d):
                seen.append(weakref.ref(d["transfer"]))
                return _answer(200, typed(), file), None
            sdk = _client("http://api.test", None, {"system": {"fetch": fetch}})
            _ent, h = _handle(sdk, read)
            h.bytes()
            gc.collect()
            assert seen and seen[0]() is None, "the transfer record is still retained"
            assert h.info() is not None

        if has("stream"):
            @add("H42: a stream() that was never read is let go by cancel()")
            def _():
                for times in (1, 2):
                    body = _Counted(64, 1024)
                    s = scripted(lambda u, d, n: _answer(200, typed(), body))
                    reader = _handle(_via(s), read)[1].stream()
                    for _i in range(times):
                        reader.cancel()
                    assert body.closed and 0 == body.pulls, (times, body.closed, body.pulls)

            @add("H19: a slow reader holds the download back")
            def _():
                body = _Counted(64, 1024)
                s = scripted(lambda u, d, n: _answer(200, typed(), body))
                reader = _handle(_via(s), read)[1].stream()
                taken = 0
                for _c in reader:
                    taken += 1
                    if 3 <= taken:
                        break
                assert body.pulls <= taken + 3, (body.pulls, taken)
                reader.close()

        @add("H20: a supplied fetch is asked not to follow, and its own redirect is refused")
        def _():
            hop = scripted(lambda u, d, n: _answer(302, typed({"location": "http://elsewhere.test/f"}), ""))
            _refused(lambda: _handle(_via(hop), read)[1].bytes(), "binary_redirect_refused")
            assert "manual" == hop.calls[0]["def"].get("redirect"), hop.calls[0]["def"].get("redirect")
            for extra in ({"redirected": True, "url": "http://elsewhere.test/f"},
                          {"url": "http://elsewhere.test/f"}):
                s = scripted(lambda u, d, n: dict(_answer(200, typed(), file), **extra))
                _refused(lambda: _handle(_via(s), read)[1].bytes(), "binary_redirect_refused")

        @add("H47: an answer that comes once the transfer timer has lapsed is let go")
        def _():
            shapes = {}
            for shape in ("after the lapse", "beside a timeout"):
                body = _Let(file)
                returned = threading.Event()

                def fetch(_u, _d, shape=shape, body=body, returned=returned):
                    if "beside a timeout" == shape:
                        return _answer(200, typed(), body), TimeoutError("timed out")
                    returned.wait(5)
                    return _answer(200, typed(), body), None
                # A project may start retry for every client: one body serves one attempt.
                sdk = _client("http://api.test", {"connect": 20}, {"system": {"fetch": fetch}},
                              {"retry": {"active": False}})
                _refused(lambda: _handle(sdk, read)[1].bytes(), "timeout")
                returned.set()
                _settle(lambda: 0 < body.released)
                shapes[shape] = body.released
            assert {"after the lapse": 1, "beside a timeout": 1} == shapes, \
                "the answers were let go %s time(s)" % shapes

        @add("H22: a progress callback that throws or returns a failing coroutine never changes a read")
        def _():
            def throwing(_p):
                raise RuntimeError("CALLER-CALLBACK")

            async def rejecting(_p):
                raise RuntimeError("CALLER-CALLBACK")
            import warnings
            with warnings.catch_warnings(record=True) as caught:
                warnings.simplefilter("always")
                for progress in (throwing, rejecting):
                    s = scripted(lambda u, d, n: _answer(200, typed(), file))
                    assert file == _handle(_via(s), read)[1].bytes(None, {"progress": progress})
                    assert 1 == len(s.calls)
                    if has("stream"):
                        t = scripted(lambda u, d, n: _answer(200, typed(), file))
                        assert file == b"".join(_handle(_via(t), read)[1].stream(None, {"progress": progress}))
                gc.collect()
            assert [] == [str(w.message) for w in caught if "never awaited" in str(w.message)]

        @add("H29: a coded answer is never digest-verified; identity listed twice is identity")
        def _():
            coded = gzip.compress(file)
            digests = {"content-encoding": "gzip", "content-digest": _sha("sha-256", coded),
                       "repr-digest": _sha("sha-256", coded)}
            s = scripted(lambda u, d, n: _answer(200, typed(digests), file))
            _ent, h = _handle(_via(s, {"identity": False}), read)
            assert file == h.bytes()
            assert {"algorithm": "sha-256", "verified": False, "reason": "coded"} == h.info()["digest"]
            s = scripted(lambda u, d, n: _answer(200, typed(digests), file))
            _refused(lambda: _handle(_via(s, {"identity": False, "digest": {"required": True}}), read)[1].bytes(),
                     "binary_digest_required")
            for listed in ("identity, identity", " IDENTITY ,identity"):
                s = scripted(lambda u, d, n: _answer(200, typed({"content-encoding": listed,
                                                                 "repr-digest": _sha("sha-256", file)}), file))
                _ent, h = _handle(_via(s), read)
                assert file == h.bytes(), listed
                assert has("digest") == h.info()["digest"]["verified"], listed

        @add("A11: a slot name is never a key of a plain table, nor is a digest name")
        def _():
            s = scripted(lambda u, d, n: _answer(200, typed({"repr-digest": "__proto__=:AAAA:, constructor=x, " +
                                                             _sha("sha-256", file)}), file))
            _ent, h = _handle(_via(s), read)
            h.bytes()
            assert has("digest") == h.info()["digest"]["verified"]
            named = next((r for r in FOUND["read"] if "" != r["slot"]), None)
            if named is not None:
                t = scripted(lambda u, d, n: _answer(200, {"content-type": _media(named)}, file))
                ent, _h = _handle(_via(t), named)
                ent.binary(named["slot"]).bytes()
                for name in ("toString", "__proto__", "__class__", "get"):
                    _refused(lambda: ent.binary(name).info(), "binary_slot_unknown")

        @add("A11: an unread body is closed, a 304 and a refusal alike")
        def _():
            for status in (304, 200):
                body = _Closing(bytes(10))
                s = scripted(lambda u, d, n: dict(_answer(200, {"content-type": media if 304 == status
                                                                else "text/html"}), status=status, stream=body))
                _refused(lambda: _handle(_via(s), read)[1].bytes())
                assert body.was_closed, "the body of a %d was not closed" % status

        if has("stream") and has("digest"):
            @add("A6: a stream() that fails while it is read is the SDK's error, with its prefix")
            def _():
                s = scripted(lambda u, d, n: _answer(200, typed({"repr-digest": _sha("sha-256", b"other")}), file))
                reader = _handle(_via(s), read)[1].stream()
                err = _refused(lambda: b"".join(reader), "binary_digest_mismatch")
                assert re.match(r"^\w+SDK: \w+: The file does not match", str(err)), str(err)
                assert 1 == str(err).count("SDK: "), str(err)

    if FOUND["read"] and has("fs"):
        read = FOUND["read"][0]
        media = _media(read)

        def typed(extra=None):
            return dict({"content-type": media}, **(extra or {}))

        @add("H1: a 304 to a conditional save leaves the file and creates nothing")
        def _():
            directory = _tmpdir()
            dest = os.path.join(directory, "keep.wav")
            with open(dest, "w") as f:
                f.write("PRECIOUS-LOCAL-COPY")
            s = scripted(lambda u, d, n: _answer(304, typed({"etag": '"v1"'})))
            err = _refused(lambda: _handle(_via(s), read)[1].save(
                dest, {"overwrite": True, "ifNoneMatch": '"v1"'}), "request_status")
            assert 304 == err.status
            with open(dest) as f:
                assert "PRECIOUS-LOCAL-COPY" == f.read()
            assert [] == _partials(directory)

        @add("H8 H9: a missing directory and a long name are refused before any request, naming no path")
        def _():
            directory = _tmpdir()
            for dest, secret in ((os.path.join(directory, "no-such-sub", "x.wav"), "no-such-sub"),
                                 (os.path.join(directory, "n" * 300 + ".wav"), "nnnnnnnnnn")):
                s = scripted(lambda u, d, n: _answer(200, typed(), file))
                explain = {}
                err = _refused(lambda: _handle(_via(s), read)[1].save(dest, None, {"explain": explain}),
                               "binary_path_refused")
                assert 0 == len(s.calls)
                text = _err_text(err) + json.dumps(explain, default=str)
                assert directory not in text and secret not in text, text
            blocker = os.path.join(directory, "a-file")
            with open(blocker, "w") as f:
                f.write("x")
            s = scripted(lambda u, d, n: _answer(200, typed(), file))
            err = _refused(lambda: _handle(_via(s), read)[1].save(os.path.join(blocker, "x.wav")),
                           "binary_path_refused")
            assert 0 == len(s.calls) and directory not in _err_text(err)
            assert "directory is not a directory" in str(err), str(err)

        @add("H9: a special file is never a destination, nor a source")
        def _():
            directory = _tmpdir()
            fifo = os.path.join(directory, "pipe")
            if _mkfifo(fifo):
                s = scripted(lambda u, d, n: _answer(200, typed(), file))
                _refused(lambda: _handle(_via(s), read)[1].save(fifo, {"overwrite": True}),
                         "binary_path_refused")
                assert 0 == len(s.calls)
            else:
                _say("binary: hardening: no FIFO can be made here; the destination half is not run")
            if os.path.exists("/dev/zero"):
                _refused(lambda: _client("http://api.test").binary.path("/dev/zero"), "binary_source_refused")

        @add("H10: a server name of 250 bytes saves whole; of 300, cut at a character")
        def _():
            for name in ("a" * 246 + ".wav", "\u00e9" * 150 + ".wav"):
                directory = _tmpdir()
                header = "attachment; filename*=UTF-8''" + quote(name, safe="")
                s = scripted(lambda u, d, n: _answer(200, typed({"content-disposition": header}), file))
                try:
                    name.encode(sys.getfilesystemencoding())
                except UnicodeEncodeError:
                    err = _refused(lambda: _handle(_via(s), read)[1].save_into(directory),
                                   "binary_path_refused")
                    assert directory not in _err_text(err) and [] == os.listdir(directory), str(err)
                    _say("binary: hardening: this file system encoding cannot hold the wide name; "
                         "it is refused")
                    continue
                _handle(_via(s), read)[1].save_into(directory)
                saved = os.listdir(directory)
                assert 1 == len(saved) and len(saved[0].encode("utf-8")) <= 255, saved
                assert name.startswith(saved[0]), saved

        @add("H11 A11: controls, format characters and dotfiles never reach a saved name; the header is read parameter by parameter")
        def _():
            table = (
                ('attachment; filename=".bashrc"', "bashrc"),
                ("attachment; filename*=UTF-8''" + quote("invoice\u202etxt.exe", safe=""), "invoicetxt.exe"),
                ("attachment; filename*=UTF-8''" + quote("a\u0085b\u2028c.wav", safe=""), "abc.wav"),
                ("attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"),
                ("attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%FF.wav", "plain.wav"),
                ("attachment; filename*=UTF-8''%E3%80%80", None),
                ("attachment; filename*=UTF-8''" + quote("invoice\u061ctxt.exe", safe=""), "invoicetxt.exe"),
                ("attachment; filename*=UTF-8''" + quote("pay\u200bpal.exe", safe=""), "paypal.exe"),
                ("attachment; filename*=UTF-8''" + quote("\ufeffreport.pdf", safe=""), "report.pdf"),
                ("attachment; filename*=UTF-8''" + quote("\u200b", safe=""), None),
                ("attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"),
                ('attachment; xfilename="chosen.exe"', None),
                ("attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"),
            )
            for header, want in table:
                directory = _tmpdir()
                s = scripted(lambda u, d, n: _answer(200, typed({"content-disposition": header}), file))
                if want is None:
                    _refused(lambda: _handle(_via(s), read)[1].save_into(directory), "binary_path_refused")
                else:
                    _handle(_via(s), read)[1].save_into(directory)
                    assert [want] == os.listdir(directory), (header, os.listdir(directory))

        @add("H12 H22: a progress callback that throws is ignored; a body that breaks leaves no partial")
        def _():
            directory = _tmpdir()
            s = scripted(lambda u, d, n: _answer(200, typed({"etag": '"k1"'}), file))
            _ent, h = _handle(_via(s), read)
            seen = []

            def progress(_p):
                seen.append((h.info() or {}).get("status"))
                raise RuntimeError("CALLER-CALLBACK")
            h.save(os.path.join(directory, "p.wav"), None, {"progress": progress})
            assert ["p.wav"] == os.listdir(directory) and 1 == len(s.calls)
            with open(os.path.join(directory, "p.wav"), "rb") as f:
                assert file == f.read()
            assert 200 == seen[-1], "the final report came before the record"
            broken = _tmpdir()
            t = scripted(lambda u, d, n: _answer(200, typed({"content-length": str(len(file))}),
                                                 _Failing(file[:100])))
            _refused(lambda: _handle(_via(t), read)[1].save(os.path.join(broken, "p.wav")),
                     "binary_truncated")
            assert [] == os.listdir(broken)

        @add("H14: a cancel from another thread interrupts a stalled save, and leaves nothing")
        def _():
            import time
            directory = _tmpdir()
            signal = threading.Event()
            fired = []

            def progress(_p):
                if not fired:
                    fired.append(True)
                    threading.Timer(0.05, signal.set).start()
            _ent, h = _handle(_client(stall_base), read)
            began = time.monotonic()
            _refused(lambda: h.save(os.path.join(directory, "s.wav"), None,
                                    {"signal": signal, "progress": progress}), "request_aborted")
            assert time.monotonic() - began < 10, "the stalled read was not interrupted"
            assert [] == os.listdir(directory)

        @add("H27: a name the server gives never replaces a file, whatever overwrite says")
        def _():
            directory = _tmpdir()
            with open(os.path.join(directory, "keep-me.cfg"), "w") as f:
                f.write("LOCAL")
            s = scripted(lambda u, d, n: _answer(200, typed({"content-disposition":
                                                             'attachment; filename="keep-me.cfg"'}), file))
            err = _refused(lambda: _handle(_via(s), read)[1].save_into(
                directory, {"overwrite": True, "name": "mine.bin"}), "binary_exists")
            assert "keep-me.cfg" in str(err) and "server" in str(err) and directory not in str(err), str(err)
            with open(os.path.join(directory, "keep-me.cfg")) as f:
                assert "LOCAL" == f.read()
            assert ["keep-me.cfg"] == os.listdir(directory)
            with open(os.path.join(directory, "mine.bin"), "w") as f:
                f.write("OLD")
            t = scripted(lambda u, d, n: _answer(200, typed(), file))
            _handle(_via(t), read)[1].save_into(directory, {"overwrite": True, "name": "mine.bin"})
            with open(os.path.join(directory, "mine.bin"), "rb") as f:
                assert file == f.read()

    if FOUND["write"]:
        write = FOUND["write"][0]

        def ok200(u, d, n):
            return _json_answer(200, "{}")

        if has("fs"):
            @add("H8: a path source removed after it was made fails naming no path")
            def _():
                directory = _tmpdir()
                src = os.path.join(directory, "secret-source-name.wav")
                with open(src, "wb") as f:
                    f.write(file)
                sdk = _via(_Scripted(ok200, True))
                source = sdk.binary.path(src)
                os.unlink(src)
                err = _refused(lambda: _handle(sdk, write)[1].put(source), "binary_source_refused")
                text = _err_text(err)
                assert directory not in text and "secret-source-name" not in text, text

            @add("H37: a path source replaced by a FIFO or another file is refused, without blocking")
            def _():
                import time
                directory = _tmpdir()
                src = os.path.join(directory, "src.bin")
                sdk = _via(_Scripted(ok200, True))
                with open(src, "wb") as f:
                    f.write(file)
                same = sdk.binary.path(src)
                with open(src + ".new", "wb") as f:
                    f.write(b"\x01" * len(file))
                os.replace(src + ".new", src)
                _refused(lambda: _handle(sdk, write)[1].put(same), "binary_source_refused")
                fifo = sdk.binary.path(src)
                os.unlink(src)
                if not _mkfifo(src):
                    _say("binary: hardening: no FIFO can be made here; the FIFO half is not run")
                    return
                done = []

                def run():
                    done.append(_refused(lambda: _handle(sdk, write)[1].put(fifo)))
                began = time.monotonic()
                worker = threading.Thread(target=run, daemon=True)
                worker.start()
                worker.join(5)
                if worker.is_alive():
                    fd = os.open(src, os.O_WRONLY | getattr(os, "O_NONBLOCK", 0))
                    os.close(fd)
                    worker.join(5)
                    raise AssertionError("the open blocked")
                assert time.monotonic() - began < 5
                assert "binary_source_refused" == done[0].code, str(done[0])

            @add("an empty file that has grown when it is sent again is refused")
            def _():
                src = os.path.join(_tmpdir(), "grown.bin")
                open(src, "wb").close()

                def reply(u, d, n):
                    with open(src, "wb") as f:
                        f.write(b"late")
                    return _answer(307, {"location": "/moved"})

                s = _Scripted(reply)
                sdk = _via(s)
                source = sdk.binary.path(src)
                _refused(lambda: _handle(sdk, write)[1].put(source), "binary_source_refused")
                assert 1 == len(s.calls), len(s.calls)

        if has("stream"):
            @add("a stream source declaring more bytes than it yields, or fewer, is refused")
            def _():
                for size, said in ((10, "gave 5 of the 10 bytes"), (3, "more than the 3 bytes")):
                    sdk = _via(_Scripted(ok200, True))
                    source = sdk.binary.stream(iter([bytes(5)]), {"size": size})
                    err = _refused(lambda: _handle(sdk, write)[1].put(source), "binary_source_refused")
                    assert said in str(err), str(err)

            @add("a stream that declares no bytes and gives some sends nothing")
            def _():
                s = _Scripted(ok200)
                sdk = _via(s)
                source = sdk.binary.stream(iter([bytes(3)]), {"size": 0})
                _refused(lambda: _handle(sdk, write)[1].put(source), "binary_source_refused")
                assert [] == s.calls, len(s.calls)

            @add("a source that fills one buffer again for each piece has every piece sent as it was given")
            def _():
                def refill():
                    piece = bytearray(1000)
                    for n in (1, 2, 3, 0):
                        piece[:] = bytes([n]) * 1000
                        if n:
                            yield piece

                want = b"".join(bytes([n]) * 1000 for n in (1, 2, 3))
                for opts in ({"size": 3000}, {}):
                    s, got = _Scripted(ok200), []

                    def fetch(fullurl, fetchdef):
                        got.extend(iter(lambda: fetchdef["body"].read(65536), b""))
                        return s.reply(fullurl, fetchdef, 1), None

                    s.fetch = fetch
                    sdk = _via(s)
                    _handle(sdk, write)[1].put(sdk.binary.stream(refill(), opts))
                    assert want == b"".join(got), opts

            @add("a stream longer than it declares gives no request the whole of that length")
            def _():
                s, got = _Scripted(ok200), []

                def fetch(fullurl, fetchdef):
                    for piece in iter(lambda: fetchdef["body"].read(65536), b""):
                        got.append(len(piece))
                    return s.reply(fullurl, fetchdef, 1), None

                s.fetch = fetch
                sdk = _via(s)
                source = sdk.binary.stream(iter([bytes(3), bytes(2)]), {"size": 3})
                _refused(lambda: _handle(sdk, write)[1].put(source), "binary_source_refused")
                assert sum(got) < 3, got

            @add("H15: an upload answered early releases its stream source")
            def _():
                caller = _Endless()
                sdk = _via(_Scripted(lambda u, d, n: _json_answer(413, "{}")))
                err = _refused(lambda: _handle(sdk, write)[1].put(sdk.binary.stream(caller)))
                assert 413 == err.status, err.status
                assert caller.closed, "the caller's stream was not closed"

            @add("H19: a slow transport holds the upload back")
            def _():
                caller = _Endless()
                seen = []

                def reply(u, d, n):
                    d["body"].read(1024)
                    d["body"].read(1024)
                    seen.append(caller.produced)
                    return _json_answer(413, "{}")
                sdk = _via(_Scripted(reply))
                _refused(lambda: _handle(sdk, write)[1].put(sdk.binary.stream(caller)))
                assert seen and seen[0] <= 2 + 3, seen

        @add("H22 B10: a progress callback that throws never changes a put; info() has the bytes sent")
        def _():
            sdk = _via(_Scripted(ok200, True))
            ent, h = _handle(sdk, write)
            sizes = []

            def progress(_p):
                sizes.append((h.info() or {}).get("size"))
                raise RuntimeError("CALLER-CALLBACK")
            h.put(bytes(300), None, {"progress": progress})
            assert 300 == h.info()["size"] and sizes and 300 == sizes[-1], (h.info(), sizes)
            if has("stream"):
                _arm(ent, write)
                h.put(sdk.binary.stream(iter([bytes(400)]), {"size": 400}), None, {"progress": progress})
                assert 400 == h.info()["size"], h.info()

    if FOUND["multipart"]:
        multi = FOUND["multipart"][0]
        field = next(f for f in multi["point"]["body"]["fields"] if f.get("binary") is True)

        @add("H21: a multipart create answered 302 is refused; a 303 is followed")
        def _():
            for status in (302, 301):
                sdk = _via(_Scripted(lambda u, d, n: _answer(status, {"location": "/elsewhere"}, "")
                                     if "POST" == d.get("method") else _json_answer(200, '{"id":"p1"}'), True))
                _refused(lambda: getattr(getattr(sdk, multi["accessor"])(), multi["op"])(
                    _call(multi["point"], {field["name"]: sdk.binary.bytes(file)})),
                    "binary_redirect_refused")
            see = _Scripted(lambda u, d, n: _answer(303, {"location": "/done"}, "")
                            if "POST" == d.get("method") else _json_answer(200, '{"id":"p1"}'), True)
            sdk = _via(see)
            getattr(getattr(sdk, multi["accessor"])(), multi["op"])(
                _call(multi["point"], {field["name"]: sdk.binary.bytes(file)}))
            assert ["POST", "GET"] == [c["def"].get("method") for c in see.calls]

    return out + _resume_hardening_cases()


BIG = 1048576
CUT = 200000


def _whole():
    return bytes((i * 13 + 5) & 255 for i in range(BIG))


def _serve(handler):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, "http://127.0.0.1:" + str(server.server_address[1])


def _transport_cases(early_base, flood_base):
    out = []
    file = b"FILE-" + b"y" * 995

    def add(name):
        def wrap(fn):
            out.append((name, fn))
            return fn
        return wrap

    if FOUND["read"]:
        read = FOUND["read"][0]
        media = _media(read)

        def typed(extra=None):
            return dict({"content-type": media}, **(extra or {}))

        if has("stream"):
            @add("H23: a body closed early under a slow reader fails the call, not the process")
            def _():
                import time
                took = [0]

                def write(chunk):
                    took[0] += len(chunk)
                    time.sleep(0.015)
                _refused(lambda: _handle(_client(early_base), read)[1].pipe(write), "binary_truncated")
                assert took[0] < BIG, took[0]

        if has("fs"):
            @add("H23: a body closed early fails a save and leaves nothing behind")
            def _():
                directory = _tmpdir()
                _refused(lambda: _handle(_client(early_base, {"attempts": 1}), read)[1].save(
                    os.path.join(directory, "early.bin")), "binary_truncated")
                assert [] == os.listdir(directory)

        if has("fs") and has("resume"):
            @add("H23: a body closed early is asked again from where it stopped, and completes")
            def _():
                del ASKED[:]
                file = os.path.join(_tmpdir(), "resumed.bin")
                _handle(_client(early_base), read)[1].save(file)
                assert 2 == len(ASKED), ASKED
                assert "" == ASKED[0], ASKED
                assert 0 < int(ASKED[1]) <= CUT, ASKED
                with open(file, "rb") as f:
                    assert _sha("sha-256", f.read()) == _sha("sha-256", _whole())

        @add("a refusal keeps its status and a redirect is followed, whatever becomes of their text")
        def _():
            import gzip
            import socket
            import time
            why = b'{"why":"held"}'

            def say(status, kind, text):
                return ("HTTP/1.1 " + status + "\r\nconnection: close\r\ncontent-type: " + kind +
                        "\r\n\r\n").encode("latin-1") + text

            def coded(text):
                return say("403 Forbidden", "application/json\r\ncontent-encoding: gzip\r\ncontent-length: " +
                           str(len(text)), text)
            # What states no length has no end either.
            says = {"open": say("403 Forbidden", "application/json", why), "coded": coded(gzip.compress(why)),
                    "cut": say("403 Forbidden", "application/json\r\ncontent-length: 99", why), "false": coded(why),
                    "moved": say("302 Found", "application/json\r\nlocation: /file", why),
                    "file": say("200 OK", media + "\r\ncontent-length: 4", b"FILE")}

            def serve(conn):
                with conn:
                    kind = conn.recv(65536).split(b"/")[1].split(b" ")[0].decode("latin-1")
                    conn.sendall(says[kind])
                    while "cut" != kind and conn.recv(65536):
                        pass

            def listen(server):
                while True:
                    try:
                        conn, _addr = server.accept()
                    except OSError:
                        return
                    threading.Thread(target=serve, args=(conn,), daemon=True).start()
            with socket.create_server(("127.0.0.1", 0)) as server:
                threading.Thread(target=listen, args=(server,), daemon=True).start()
                base = "http://127.0.0.1:" + str(server.getsockname()[1])
                for own in _transports():
                    held = {"why": "held"}
                    for path, body in (("/open", held), ("/cut", held), ("/coded", held), ("/false", None)):
                        sdk = _client(base + path, {"connect": 1000, "idle": 1000}, own)
                        err = _refused(lambda: _handle(sdk, read)[1].bytes(), "request_status")
                        assert (403, body) == (err.status, err.result["body"]), (path, own)

                    def breaks():
                        yield why
                        raise OSError("cut")
                    sdk = _via(_Scripted(lambda *_: _answer(403, {"content-type": "application/json"}, breaks())))
                    err = _refused(lambda: _handle(sdk, read)[1].bytes(), "request_status")
                    assert (403, held) == (err.status, err.result["body"])
                    began = time.monotonic()
                    sdk = _client(base + "/moved", {"connect": 20000, "idle": 20000}, own)
                    assert b"FILE" == _handle(sdk, read)[1].bytes()
                    assert time.monotonic() - began < 10, time.monotonic() - began

        @add("H28: a suffix range is answered whole, or refused")
        def _():
            s = _Scripted(lambda u, d, n: _answer(206, typed({"content-range": "bytes 998-999/1000",
                                                              "content-length": "2"}), file[:2]))
            _refused(lambda: _handle(_via(s), read)[1].bytes({"range": {"last": 100}}), "binary_truncated")
            s = _Scripted(lambda u, d, n: _answer(206, typed({"content-range": "bytes 0-69/70",
                                                              "content-length": "70"}), file[:70]))
            assert file[:70] == _handle(_via(s), read)[1].bytes({"range": {"last": 100}})

        if has("stream"):
            @add("H30: the idle limit times the network, not a reader that waits")
            def _():
                import time
                from concurrent.futures import ThreadPoolExecutor
                # Each reader waits once, half as long again as the limit; the
                # three run side by side.
                opts = {"idle": 1000}
                wait = 1.5

                def streamed():
                    got = 0
                    for chunk in _handle(_client(flood_base, opts), read)[1].stream():
                        if 0 == got:
                            time.sleep(wait)
                        got += len(chunk)
                    assert CUT == got, got

                def piped():
                    took = [0]

                    def write(chunk):
                        if 0 == took[0]:
                            time.sleep(wait)
                        took[0] += len(chunk)
                    _handle(_client(flood_base, opts), read)[1].pipe(write)
                    assert CUT == took[0], took[0]

                def unread():
                    reader = _handle(_client(flood_base, opts), read)[1].stream()
                    time.sleep(wait)
                    assert CUT == len(b"".join(reader))

                with ThreadPoolExecutor(3) as pool:
                    for run in [pool.submit(f) for f in (streamed, piped, unread)]:
                        run.result()

        @add("A11: a redirect's body is closed, followed or refused")
        def _():
            hop_body = _Closing(b"x")
            hop = _Scripted(lambda u, d, n: _answer(200, typed(), file) if u.endswith("/g") else
                            dict(_answer(302, {"location": "/g"}), stream=hop_body))
            assert file == _handle(_via(hop), read)[1].bytes()
            away_body = _Closing(b"x")
            away = _Scripted(lambda u, d, n: dict(_answer(302, {"location": "http://elsewhere.test/f"}),
                                                  stream=away_body))
            _refused(lambda: _handle(_via(away), read)[1].bytes(), "binary_redirect_refused")
            assert hop_body.was_closed and away_body.was_closed, (hop_body.was_closed, away_body.was_closed)

    # A request that carries a file follows a 307 or 308 by the upload rule,
    # or fails; the redirect is never its answer.
    def redirected(send, mtype):
        for status in (307, 308):
            near = _Scripted(lambda u, d, n: _json_answer(200, '{"id":"p1"}') if u.endswith("/moved") else
                             _answer(status, {"location": "/moved"}, ""), True)
            sdk = _via(near)
            if has("fs"):
                path = os.path.join(_tmpdir(), "up.bin")
                with open(path, "wb") as f:
                    f.write(file)
                source = sdk.binary.path(path, {"type": mtype})
            else:
                source = sdk.binary.bytes(file, {"type": mtype})
            send(sdk, source)
            assert ["http://api.test/moved"] == [call["url"] for call in near.calls[1:]], near.calls
            assert near.calls[0]["size"] == near.calls[1]["size"] and len(file) <= near.calls[1]["size"]
            for location in ("https://elsewhere.test/moved", None):
                far = _Scripted(lambda u, d, n: _answer(status, {} if location is None else
                                                        {"location": location}, ""), True)
                sdk = _via(far)
                _refused(lambda: send(sdk, sdk.binary.bytes(file, {"type": mtype})), "binary_redirect_refused")
                assert 1 == len(far.calls)

    if FOUND["multipart"]:
        multi = FOUND["multipart"][0]
        field = next(f for f in multi["point"]["body"]["fields"] if f.get("binary") is True)

        @add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails")
        def _():
            redirected(lambda sdk, source: getattr(getattr(sdk, multi["accessor"])(), multi["op"])(
                _call(multi["point"], {field["name"]: source})),
                field.get("media") or "application/octet-stream")

    if FOUND["write"]:
        write = FOUND["write"][0]

        @add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails")
        def _():
            redirected(lambda sdk, source: getattr(getattr(sdk, write["accessor"])(), write["op"])(
                _call(write["point"], {"$body": source})),
                (write["point"].get("body") or {}).get("media") or "application/octet-stream")

    direct = _takes_any(FOUND["write"])
    if direct is not None:
        # More than the sockets take at once.
        large = bytes(1 << 24)

        @add("an upload answered before it was read whole ends with that answer")
        def _():
            def sent(base, make):
                sdk = _client(base)
                try:
                    _handle(sdk, direct)[1].put(make(sdk))
                    return 200
                except ProjectNameError as err:
                    return err.status
            for base, status in ((early_base, 413), (early_base + "/done", 200)):
                sources = [lambda sdk: large] + ([
                    lambda sdk: sdk.binary.stream(iter([large]), {"size": len(large)}),
                    lambda sdk: sdk.binary.stream(iter([large]))] if has("stream") else [])
                got = [sent(base, make) for make in sources]
                # Elsewhere than on Linux a reset can take the answer with it before it is read.
                if sys.platform.startswith("linux"):
                    assert [status] * len(sources) == got, got
                else:
                    assert {status, -1} >= set(got), got
            port = urlsplit(early_base).port
            assert [] == [key for key, idle in _POOL.items() if idle and port == key[2]], "a broken connection is kept"

        # The error names the limit that the transfer ran into.
        def limited(sdk, source, kind, ms):
            err = _refused(lambda: _handle(sdk, direct)[1].put(source), "timeout")
            assert {"kind": kind, "ms": ms} == err.timeout, err.timeout

        @add("an upload from memory runs on past the connect limit while it moves")
        def _():
            file = _whole()[:200000]
            for own in _transports():
                TOOK.clear()
                _handle(_client(early_base + "/late", {"connect": 1000, "idle": 20000}, own), direct)[1].put(file)
                head, _, body = TOOK[0].partition(b"\r\n\r\n")
                assert re.search(rb"\r\ncontent-length: 200000\r\n", head + b"\r\n", re.I), head
                assert file == body, len(body)
                limited(_client(early_base + "/waits", {"connect": 20000, "idle": 300}, own), file, "idle", 300)

        @add("an upload from memory ends with its caller's signal")
        def _():
            import socket
            import time
            signal, took = threading.Event(), []

            # Reads bit by bit, and has the call cancelled by the first of them.
            def slowly(server):
                conn, _addr = server.accept()
                with conn:
                    size = 0
                    while part := conn.recv(65536):
                        size += len(part)
                        signal.set()
                        time.sleep(0.01)
                    took.append(size)
            with socket.create_server(("127.0.0.1", 0)) as server:
                reads = threading.Thread(target=slowly, args=(server,), daemon=True)
                reads.start()
                sdk = _client("http://127.0.0.1:" + str(server.getsockname()[1]))
                _refused(lambda: _handle(sdk, direct)[1].put(large, None, {"signal": signal}), "request_aborted")
                reads.join(20)
            assert took and took[0] < len(large), took

        @add("a connection that is never made ends at the connect limit")
        def _():
            runs = [(own, []) for own in _transports()] + [({}, ["timeout"]), ({}, ["timeout", "retry"])]
            for own, others in runs:
                sdk = _client(early_base.replace("http:", "https:"), {"connect": 300, "idle": 20000}, own,
                              {name: {"active": name in others} for name in ("timeout", "retry") if featured(name)})
                # A retry sends no stream again.
                sources = [b"FILE"] + ([sdk.binary.stream(iter([b"FILE"]), {"size": 4})]
                                       if has("stream") and "retry" not in others else [])
                for source in sources:
                    limited(sdk, source, "connect", 300)

        @add("a supplied fetch has the time that an upload from memory may take")
        def _():
            import time

            def after(seconds):
                return _Scripted(lambda *_: time.sleep(seconds) or _json_answer(200, '{"id":"p1"}'))
            _handle(_via(after(0.4), {"connect": 100, "idle": 20000}), direct)[1].put(b"FILE")
            limited(_via(after(1), {"connect": 100, "idle": 200}), b"FILE", "idle", 200)

        @add("a body that a connection of its own breaks is reported at once")
        def _():
            import time

            class Broken:
                def read(self, _size=-1):
                    raise ConnectionResetError("its own")
            start = time.monotonic()
            out = _client(early_base).direct({"path": "/waits/x", "method": "PUT", "body": Broken()})
            assert False is out["ok"] and "its own" in str(out["err"]), out
            assert time.monotonic() - start < 2, "an answer was waited for"

    return out


# A listener that declares a file, sends its first bytes, and then waits for
# its client to go.
class _StallHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        media = _media(FOUND["read"][0]) if FOUND["read"] else "application/octet-stream"
        self.send_response(200)
        self.send_header("content-type", media)
        self.send_header("content-length", str(SIZE))
        self.end_headers()
        self.wfile.write(bytes(1000))
        self.wfile.flush()
        HARDENING["stopping"].wait(10)
        self.close_connection = True

    def log_message(self, *args):
        pass


HARDENING = {"ran": 0, "failed": 0, "stopping": threading.Event()}


@pytest.fixture(scope="module")
def hardening():
    server, base = _serve(_StallHandler)
    HARDENING["base"] = base
    yield HARDENING
    HARDENING["stopping"].set()
    server.shutdown()
    server.server_close()
    _say("binary: hardening ran " + str(HARDENING["ran"]) + " case(s), " + str(HARDENING["failed"]) +
         " failed")


HARDENING_CASES = _hardening_cases(None)


@slotted
def test_this_sdk_has_a_slot_to_harden():
    assert 0 < len(HARDENING_CASES), "no binary slot was found"


@slotted
@pytest.mark.parametrize("name", [c[0] for c in HARDENING_CASES])
def test_binary_hardening(hardening, name):
    run = next(c[1] for c in _hardening_cases(hardening["base"]) if c[0] == name)
    hardening["ran"] += 1
    try:
        run()
    except BaseException:
        hardening["failed"] += 1
        raise


ASKED = []
TOOK = []


# The SDK's own transport, and the one over requests where that package is here.
def _transports():
    try:
        from projectname_sdk.utility.requests_fetch import requests_fetch
    except ImportError:
        return [{}]
    return [{}, {"system": {"fetch": requests_fetch}}]


# A raw listener, no HTTP library: it declares the whole file, sends part of
# it, and closes the connection once that part is flushed. A range is
# answered with the rest of the file, whole. An upload is answered unread.
def _early_listener():
    import socket
    import time
    data = _whole()
    media = _media(FOUND["read"][0]) if FOUND["read"] else "application/octet-stream"
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(("127.0.0.1", 0))
    sock.listen(8)

    def serve():
        while True:
            try:
                conn, _addr = sock.accept()
            except OSError:
                return
            threading.Thread(target=answer, args=(conn,), daemon=True).start()

    def answer(conn):
        with conn:
            head = b""
            while b"\r\n\r\n" not in head:
                part = conn.recv(65536)
                if not part:
                    return
                head += part
            if not head.startswith(b"GET "):
                return unread(conn, head)
            m = re.search(rb"\r\nrange: *bytes=(\d+)-", head, re.I)
            ASKED.append("" if m is None else m.group(1).decode("ascii"))
            start = 0 if m is None else int(m.group(1))
            conn.sendall(("HTTP/1.1 " + ("200 OK" if m is None else "206 Partial Content") +
                          "\r\ncontent-type: " + media + "\r\ncontent-length: " +
                          str(BIG - start) + "\r\netag: \"t1\"\r\naccept-ranges: bytes\r\nrepr-digest: " +
                          _sha("sha-256", data) + "\r\nconnection: close\r\n" +
                          ("" if m is None else "content-range: bytes " + str(start) + "-" + str(BIG - 1) +
                           "/" + str(BIG) + "\r\n") + "\r\n").encode("latin-1"))
            try:
                conn.sendall(data[:CUT] if m is None else data[start:])
            except OSError:
                pass

    def unread(conn, head):
        path = head.split(b" ")[1]
        try:
            if path.startswith(b"/late/"):
                conn.settimeout(1.5)
                try:
                    while part := conn.recv(65536):
                        head += part
                except TimeoutError:
                    TOOK.append(head)
            conn.settimeout(3)
            while path.startswith(b"/waits/"):
                if not conn.recv(65536):
                    return
            conn.sendall(b"HTTP/1.1 " + (b"200 OK" if path.startswith((b"/done/", b"/late/")) else
                                         b"413 Content Too Large") +
                         b"\r\ncontent-type: application/json\r\ncontent-length: 2\r\n\r\n{}")
            conn.shutdown(socket.SHUT_WR)
            time.sleep(0.3)
        except OSError:
            pass

    threading.Thread(target=serve, daemon=True).start()
    return sock, "http://127.0.0.1:" + str(sock.getsockname()[1])


class _FloodHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        media = _media(FOUND["read"][0]) if FOUND["read"] else "application/octet-stream"
        self.send_response(200)
        self.send_header("content-type", media)
        self.send_header("content-length", str(CUT))
        self.end_headers()
        self.wfile.write(_whole()[:CUT])

    def log_message(self, *args):
        pass


TRANSPORT = {"ran": 0, "failed": 0}


@pytest.fixture(scope="module")
def transport():
    early, early_base = _early_listener()
    flood, flood_base = _serve(_FloodHandler)
    TRANSPORT["bases"] = (early_base, flood_base)
    yield TRANSPORT
    early.close()
    flood.shutdown()
    flood.server_close()
    _say("binary: transport ran " + str(TRANSPORT["ran"]) + " case(s), " + str(TRANSPORT["failed"]) +
         " failed")


TRANSPORT_CASES = _transport_cases(None, None)


@slotted
def test_this_sdk_has_a_slot_to_send_over_the_wire():
    assert 0 < len(TRANSPORT_CASES), "no binary slot was found"


@slotted
@pytest.mark.parametrize("name", [c[0] for c in TRANSPORT_CASES])
def test_binary_transport(transport, name):
    run = next(c[1] for c in _transport_cases(*transport["bases"]) if c[0] == name)
    transport["ran"] += 1
    try:
        run()
    except BaseException:
        transport["failed"] += 1
        raise


# Every upload session entity this SDK has, sent through the binary feature's
# session driver in its dialect, against a listener that serves both dialects
# by path and misbehaves when a case asks it to.
SESSION_SIZE = 5000
SESSION_SIGNED = "q8Zt4LmW2xYb"
SESSION = {"ran": 0, "failed": 0}


def _sessions():
    acc = _accessors(PROBE)
    out = []
    for ename in sorted(CONFIG.get("entity") or {}):
        accessor = acc.get(ename)
        fact = None if accessor is None else _session_of(accessor)
        points = (((CONFIG["entity"][ename].get("op") or {}).get("create") or {}).get("points") or [])
        # An upload in parts has a suite of its own.
        if fact is None or not points or "parts" == fact.get("dialect"):
            continue
        out.append({"entity": ename, "accessor": accessor, "dialect": fact.get("dialect"),
                    "path": "/" + "/".join(str(p) for p in points[0].get("parts") or [])})
    return out


SESSIONS = _sessions()
# An SDK that declares no binary slot and no upload session has nothing to
# drive: every block skips, and one line says why.
if NOSLOT and not SESSIONS:
    _say("binary: skipped, this SDK declares no binary slot",
         *("binary: " + _block + "ran 0 case(s), 0 failed"
           for _block in ("", "store ", "arguments ", "resume ", "session ", "hardening ",
                          "transport ")))
elif NOSLOT:
    for _block in ("", "hardening", "transport"):
        _lacking(_block, "this SDK declares no binary slot, only upload sessions")
    _lacking("arguments", UNARGUED)
    for _block in ("store", "resume"):
        _lacking(_block, READ)
elif not SESSIONS:
    _lacking("session", "this SDK declares no upload session")


def _session_content(seed):
    return bytes((i * 13 + seed) & 255 for i in range(SESSION_SIZE))


def _session_plugin(ref):
    return "session-tus" if "tus" == ref["dialect"] else "session-rufh"


class _SessionNet:
    def __init__(self):
        self.lock = threading.Lock()
        self.base = ""
        self.other = ""
        self.reset()

    def reset(self):
        with self.lock:
            self.fault = None
            self.patches = []
            self.reads = []

    def set_fault(self, fault):
        with self.lock:
            self.fault = fault

    # What a case planned for this request, taken as it arrives: a one-shot
    # fault is spent on the request that takes it.
    def arrive(self, method):
        with self.lock:
            fault = self.fault
            if fault in ("drop", "advance") and "PATCH" == method:
                self.fault = None
            return fault


SNET = _SessionNet()
KEPT = {}


def _session_dialect(url):
    return next((r["dialect"] for r in SESSIONS if url.startswith(r["path"])), None)


class _SessionHandler(http.server.BaseHTTPRequestHandler):
    def _any(self):
        import socket
        url = self.path.split("?")[0]
        fault = SNET.arrive(self.command)
        dialect = _session_dialect(url)
        own = {"tus-resumable": "1.0.0"} if "tus" == dialect else {}
        length = int(self.headers.get("content-length") or 0)
        sid = url.rsplit("/", 1)[-1]

        if "drop" == fault and "PATCH" == self.command:
            got = self.rfile.read(min(1000, length))
            with SNET.lock:
                if sid in KEPT:
                    KEPT[sid]["bytes"] += got[:600]
            try:
                self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.close_connection = True
            return

        body = self.rfile.read(length) if 0 < length else b""
        headers = {k.lower(): v for k, v in self.headers.items()}

        if "POST" == self.command:
            spec = json.loads(body.decode("utf-8") or "{}")
            with SNET.lock:
                sid = "s" + str(len(KEPT))
                location = SNET.other + url + "/" + sid + "?signature=" + SESSION_SIGNED \
                    if "elsewhere" == fault else url + "/" + sid
                KEPT[sid] = {"id": sid, "size": int(spec.get("size")), "bytes": b"",
                             "dialect": dialect, "location": location}
            return self._json(201, dict(own, location=location), {"id": sid, "size": int(spec.get("size")),
                                                                  "offset": 0})

        k = KEPT.get(sid)
        if k is None or "expire" == fault or ("lapse" == fault and "PATCH" == self.command):
            return self._json(404, {}, {"error": "gone"})
        if "GET" == self.command:
            with SNET.lock:
                SNET.reads.append(sid)
            out = dict(own)
            if "ietf" == k["dialect"]:
                out["upload-offset"] = str(len(k["bytes"]))
            if "limit" == fault:
                out["upload-limit"] = "max-append-size=1024"
            return self._json(200, out, {"id": sid, "size": k["size"], "offset": len(k["bytes"])})
        if "DELETE" == self.command:
            with SNET.lock:
                KEPT.pop(sid, None)
            return self._send(204, own, b"")

        with SNET.lock:
            SNET.patches.append({"headers": headers, "length": len(body)})
        ctype = headers.get("content-type", "")
        offset = int(headers.get("upload-offset") or -1)
        if "tus" == k["dialect"] and ("1.0.0" != headers.get("tus-resumable") or
                                      "application/offset+octet-stream" != ctype):
            return self._send(412, own, b"")
        if "ietf" == k["dialect"] and ("11" != headers.get("upload-draft-interop-version") or
                                       "application/partial-upload" != ctype):
            return self._send(400, {}, b"")
        if "advance" == fault:
            k["bytes"] += body[:100]
        ietf = "ietf" == k["dialect"]
        if offset != len(k["bytes"]):
            return self._send(409, dict(own, **{"upload-offset": str(len(k["bytes"]))},
                                        **({"upload-complete": "?0"} if ietf else {})), b"")
        k["bytes"] += body
        complete = len(k["bytes"]) == k["size"]
        if ietf and complete != ("?1" == headers.get("upload-complete")):
            return self._send(400, {}, b"")
        return self._send(204, dict(own, **{"upload-offset": str(len(k["bytes"]))},
                                    **({"upload-complete": "?1" if complete else "?0"} if ietf else {})), b"")

    def _json(self, status, headers, body):
        self._send(status, dict(headers, **{"content-type": "application/json"}),
                   json.dumps(body).encode("utf-8"))

    def _send(self, status, headers, body):
        self.send_response(status)
        for k, v in dict(headers, **{"content-length": str(len(body))}).items():
            self.send_header(k, v)
        self.end_headers()
        if body:
            self.wfile.write(body)

    do_GET = do_POST = do_PATCH = do_DELETE = _any

    def log_message(self, *args):
        pass


class _ElsewhereHandler(http.server.BaseHTTPRequestHandler):
    def _any(self):
        self.send_response(500)
        self.send_header("content-length", "0")
        self.end_headers()

    do_GET = do_POST = do_PATCH = _any

    def log_message(self, *args):
        pass


def _opened(sdk, ref, size=SESSION_SIZE):
    ent = getattr(sdk, ref["accessor"])()
    ent.create({"size": size})
    return ent


def _stored(ent):
    return (KEPT.get(ent.data_get().get("id")) or {}).get("bytes")


def _cleaned(sdk, value):
    return json.dumps(sdk.get_utility().clean(sdk.get_root_ctx(), value))


def _conflicted(fn, why):
    err = _refused(fn)
    assert "binary_session_conflict" == getattr(err, "code", None), (why, str(err))
    assert 409 == err.status, why
    return err


def _ietf_done(ref, done):
    return {"upload-complete": "?1" if done else "?0"} if "ietf" == ref["dialect"] else {}


def _header_of(headers, name):
    return next((str(v) for k, v in (headers or {}).items() if name == str(k).lower()), "")


def _body_of(body):
    if body is None:
        return b""
    if callable(getattr(body, "read", None)):
        return b"".join(iter(lambda: body.read(65536), b""))
    return body if isinstance(body, bytes) else str(body).encode("utf-8")


# A session server that keeps one upload and answers as its dialect does,
# unless the case's script answers first.
class _ScriptedSession:
    def __init__(self, ref, read=None, append=None, location=None):
        self.ref, self.read, self.append = ref, read, append
        self.location, self.asked = location, ""
        self.size, self.bytes, self.patches, self.reads = 0, b"", 0, 0
        self.puts, self.complete = [], False

    def say(self, status, headers=None, body=None):
        text = None if body is None else json.dumps(body)
        res = {"status": status, "statusText": http.client.responses.get(status, ""),
               "headers": dict({"content-type": "application/json"},
                               **({"tus-resumable": "1.0.0"} if "tus" == self.ref["dialect"] else {}),
                               **{k.lower(): v for k, v in (headers or {}).items()})}
        if text is not None:
            res["json"] = lambda: json.loads(text)
            res["body"] = text
        return res

    def fetch(self, fullurl, fetchdef):
        method = str(fetchdef.get("method") or "GET").upper()
        body = _body_of(fetchdef.get("body"))
        tus = "tus" == self.ref["dialect"]
        if "POST" == method:
            self.size = int(json.loads(body.decode("utf-8") or "{}").get("size"))
            self.complete = tus and 0 == self.size
            self.asked = fullurl
            return self.say(201, {"location": self.location or urlsplit(fullurl).path + "/s1"},
                            {"id": "s1", "size": self.size, "offset": 0}), None
        if "GET" == method:
            self.reads += 1
            said = None if self.read is None else self.read(self)
            return (self.say(*said) if said is not None else self.say(
                200, dict({"upload-offset": str(len(self.bytes))}, **_ietf_done(self.ref, self.complete)),
                {"id": "s1", "size": self.size, "offset": len(self.bytes)})), None
        self.patches += 1
        headers = fetchdef.get("headers")
        self.puts.append(_header_of(headers, "upload-complete"))
        offset = int(_header_of(headers, "upload-offset") or -1)
        last = "?1" == _header_of(headers, "upload-complete")
        said = None if self.append is None else self.append(self, offset, body, last)
        if said is not None:
            return self.say(*said), None
        if offset != len(self.bytes):
            return self.say(409, {"upload-offset": str(len(self.bytes))}), None
        self.bytes += body
        self.complete = len(self.bytes) == self.size and (tus or last)
        return self.say(204, dict({"upload-offset": str(len(self.bytes))},
                                  **_ietf_done(self.ref, self.complete))), None


def _scripted_open(ref, s, opts=None, size=SESSION_SIZE, sdkopts=None):
    sdk = _client("http://api.test", opts, dict(sdkopts or {}, system={"fetch": s.fetch}))
    return sdk, _opened(sdk, ref, size)


# A caller's stream that says whether it was let go.
class _CallerStream:
    def __init__(self, total):
        self.total, self.given, self.closed = total, 0, False

    def __iter__(self):
        return self

    def __next__(self):
        if self.total <= self.given:
            raise StopIteration
        chunk = bytes([self.given & 255]) * 500
        self.given += 500
        return chunk

    def close(self):
        self.closed = True


def _session_stream(sdk, content, step=500):
    return sdk.binary.stream((content[i:i + step] for i in range(0, len(content), step)),
                             {"size": len(content)})


def _sha256_of(data):
    return base64.b64encode(hashlib.sha256(data).digest()).decode("ascii")


# The arguments outside their path that both endpoints send() calls declare.
def _session_args(ref):
    ops = CONFIG["entity"][ref["entity"]]["op"]
    append = next((p for opname in ("update", "patch", "create") for p in _points(ops, opname)
                   if _raw_binary(p.get("body"))), {})
    others = [(arg["kind"], arg["name"], arg["wire"]) for arg in _slot_args(append)]
    return [arg for arg in _slot_args((_points(ops, "load") or [{}])[0])
            if (arg["kind"], arg["name"], arg["wire"]) in others]


def _session_cases():
    out = []

    def add(name):
        def wrap(fn):
            out.append((name, fn))
            return fn
        return wrap

    @add("send() moves the whole source in chunks, with the dialect's own headers")
    def _(ref):
        sdk = _client(SNET.base, {"session": {"chunk": 1000}})
        ent = _opened(sdk, ref)
        seen = []
        assert ent.send(_session_content(1), None, {"progress": seen.append}) is ent
        assert _stored(ent) == _session_content(1)
        assert 5 == len(SNET.patches)
        last = SNET.patches[-1]["headers"]
        if "tus" == ref["dialect"]:
            assert "1.0.0" == last.get("tus-resumable")
        else:
            assert "?1" == last.get("upload-complete")
            assert "?0" == SNET.patches[0]["headers"].get("upload-complete")
        assert SESSION_SIZE == seen[-1]["count"]

    @add("send() takes the arguments its entity's match holds")
    def _(ref):
        args, sent = _session_args(ref), []
        s = _ScriptedSession(ref)
        fetch = s.fetch

        def noted(fullurl, fetchdef):
            if "POST" != str(fetchdef.get("method")).upper():
                sent.append(_carried(fullurl, fetchdef.get("headers"), args))
            return fetch(fullurl, fetchdef)
        s.fetch = noted
        _sdk, ent = _scripted_open(ref, s, {"session": {"chunk": 2000}})
        ent.match_set(dict(ent.match_get(), **{arg["name"]: arg["value"] for arg in args}))
        ent.send(_session_content(16))
        assert SESSION_SIZE == len(s.bytes) and 0 < s.reads and 0 < s.patches, (s.reads, s.patches)
        assert [_expected(args)] * (s.reads + s.patches) == sent

    @add("a dropped append resumes from the offset the server holds")
    def _(ref):
        if not has("fs"):
            return
        file = os.path.join(_tmpdir(), "up.bin")
        with open(file, "wb") as f:
            f.write(_session_content(2))
        sdk = _client(SNET.base, {"session": {"chunk": 2000}})
        ent = _opened(sdk, ref)
        SNET.set_fault("drop")
        ent.send(sdk.binary.path(file))
        assert _stored(ent) == _session_content(2)

    @add("a stream source that failed after bytes left is spent, never buffered")
    def _(ref):
        if not has("stream"):
            return
        sdk = _client(SNET.base, {"session": {"chunk": 2000}})
        ent = _opened(sdk, ref)
        SNET.set_fault("drop")
        _refused(lambda: ent.send(_session_stream(sdk, _session_content(3))), "binary_source_spent")
        assert 1 == len(SNET.reads), SNET.reads

    @add("a 409 moves the append to the offset read after it")
    def _(ref):
        sdk = _client(SNET.base, {"session": {"chunk": 1000}})
        ent = _opened(sdk, ref)
        SNET.set_fault("advance")
        ent.send(_session_content(4))
        assert _stored(ent) == _session_content(4)
        assert 2 == len(SNET.reads), SNET.reads

    @add("an expired session is final, with its status")
    def _(ref):
        for lapse in ("expire", "lapse"):
            sdk = _client(SNET.base)
            ent = _opened(sdk, ref)
            SNET.set_fault(lapse)
            err = _refused(lambda: ent.send(_session_content(5)), "binary_session_expired")
            assert 404 == err.status, lapse

    @add("a token resumes the session in another client")
    def _(ref):
        sdk = _client(SNET.base, {"session": {"chunk": 2000, "attempts": 1}})
        ent = _opened(sdk, ref)
        SNET.set_fault("drop")
        _refused(lambda: ent.send(_session_content(6)))
        token = json.loads(json.dumps(ent.token()))
        assert "session" == token["binary$"]
        assert ref["entity"] == token["entity"]
        again = getattr(_client(SNET.base, {"session": {"chunk": 2000}}), ref["accessor"])().resume(token)
        again.send(_session_content(6))
        assert KEPT[token["match"]["id"]]["bytes"] == _session_content(6)

    @add("a token on the server its operations declare resumes there")
    def _(ref):
        points = [point for op in CONFIG["entity"][ref["entity"]]["op"].values() for point in op["points"]]
        held = [point.get("servers") for point in points]
        for point in points:
            point["servers"] = [{"url": SNET.base}]
        try:
            def own():
                return getattr(_client("", {"session": {"chunk": 2000, "attempts": 1}}), ref["accessor"])()
            ent = own()
            ent.create({"size": SESSION_SIZE})
            SNET.set_fault("drop")
            _refused(lambda: ent.send(_session_content(10)))
            token = json.loads(json.dumps(ent.token()))
            assert token["url"].startswith(SNET.base), token["url"]
            own().resume(token).send(_session_content(10))
            assert KEPT[token["match"]["id"]]["bytes"] == _session_content(10)
            _refused(lambda: own().resume(dict(token, url=SNET.other + "/x")), "binary_resume_invalid")
        finally:
            for point, servers in zip(points, held):
                point.pop("servers")
                if servers is not None:
                    point["servers"] = servers

    @add("a token for another entity, or none, is refused")
    def _(ref):
        ent = getattr(_client(SNET.base), ref["accessor"])()
        for token in [None,
                      {"binary$": "session", "entity": "other", "dialect": ref["dialect"], "match": {},
                       "offset": 0},
                      {"binary$": "session", "entity": ref["entity"], "dialect": ref["dialect"],
                       "match": {"id": {}}, "offset": 0},
                      {"binary$": "session", "entity": ref["entity"], "dialect": ref["dialect"],
                       "match": {}, "offset": -1}]:
            _refused(lambda: ent.resume(token), "binary_resume_invalid")

    @add("a session on another origin is refused, and its URL is a secret")
    def _(ref):
        sdk = _client(SNET.base)
        SNET.set_fault("elsewhere")
        ent = _opened(sdk, ref)
        SNET.set_fault(None)
        told = KEPT[ent.data_get()["id"]]["location"]
        assert told not in _cleaned(sdk, {"told": told})

        def masked(own):
            forms = [told, told[len("http://"):], "signature=" + SESSION_SIGNED, SESSION_SIGNED]
            assert ["[redacted]"] * 4 == json.loads(_cleaned(own, forms))

        masked(sdk)
        _refused(lambda: ent.send(_session_content(7)), "binary_redirect_refused")
        url = ent.token()["url"]
        assert url.startswith(SNET.other), url
        assert url not in _cleaned(sdk, {"url": url})
        assert told == url
        later = _client(SNET.base, {"hosts": ["localhost"]})
        getattr(later, ref["accessor"])().resume(ent.token())
        masked(later)

    @add("write: false refuses before any request")
    def _(ref):
        ent = _opened(_client(SNET.base, {"write": False}), ref)
        SNET.reset()
        _refused(lambda: ent.send(_session_content(8)), "binary_denied")
        assert 0 == len(SNET.patches)

    @add("a server's max-append-size bounds each append")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return
        sdk = _client(SNET.base, {"session": {"chunk": 4000}})
        ent = _opened(sdk, ref)
        SNET.set_fault("limit")
        ent.send(_session_content(9))
        assert all(p["length"] <= 1024 for p in SNET.patches), [p["length"] for p in SNET.patches]
        assert _stored(ent) == _session_content(9)

    @add("send() names the dialect's plugin when the SDK lacks it")
    def _(ref):
        if has(_session_plugin(ref)):
            return
        ent = _opened(_client(SNET.base), ref)
        err = _refused(lambda: ent.send(_session_content(10)), "binary_feature_inactive")
        assert _session_plugin(ref) + " plugin" in str(err), str(err)

    # What a session server, a token or the caller's own code may not do to
    # a send(): each case scripts the server on system.fetch, so none
    # depends on the listener above or on a clock.

    @add("H32: an append answered with an offset past what it sent is refused for good")
    def _(ref):
        def append(s, _offset, body, _last):
            s.bytes += body
            return 204, {"upload-offset": str(SESSION_SIZE)}
        s = _ScriptedSession(ref, append=append)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
        _conflicted(lambda: ent.send(_session_content(11)), "offset past the bytes sent")
        assert 1 == s.patches
        assert 1000 == len(s.bytes)

    @add("H32: an offset read past the size is refused before any append")
    def _(ref):
        s = _ScriptedSession(ref, read=lambda s: (200, {"upload-offset": "999999"},
                                                  {"id": "s1", "size": s.size, "offset": 999999}))
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
        _conflicted(lambda: ent.send(_session_content(12)), "read past the size")
        assert 0 == s.patches

    @add("H32: an offset that does not fit a safe integer is refused, read or answered")
    def _(ref):
        huge = "99999999999999999999"
        read = _ScriptedSession(ref, read=lambda s: (200, {"upload-offset": huge},
                                                     {"id": "s1", "size": s.size}))
        _, ent = _scripted_open(ref, read)
        _conflicted(lambda: ent.send(_session_content(13)), "read")
        assert 0 == read.patches
        answered = _ScriptedSession(ref, append=lambda s, o, b, l: (204, {"upload-offset": huge}))
        _, ent = _scripted_open(ref, answered, {"session": {"chunk": 1000}})
        err = _conflicted(lambda: ent.send(_session_content(13)), "answered")
        assert "safe integer" in str(err), str(err)
        assert 1 == answered.patches

    @add("H32: a 409 is judged by the offset read after it, never by its own header")
    def _(ref):
        s = _ScriptedSession(ref, append=lambda s, o, b, l: (409, {"upload-offset": str(SESSION_SIZE)}))
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000, "attempts": 3}})
        _refused(lambda: ent.send(_session_content(14)))
        assert 0 == len(s.bytes)
        assert 3 == s.patches
        assert 3 == s.reads

    @add("H32: an append answered without the offset it reached is refused")
    def _(ref):
        def append(s, _offset, body, _last):
            s.bytes += body
            return (204,)
        s = _ScriptedSession(ref, append=append)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
        err = _conflicted(lambda: ent.send(_session_content(15)), "no offset")
        assert "without the offset" in str(err), str(err)
        assert 1 == s.patches

    @add("H32: an offset short of what was sent is continued from")
    def _(ref):
        def append(s, offset, body, last):
            if offset != len(s.bytes):
                return None
            s.bytes += body if len(body) <= 100 else body[:len(body) - 100]
            s.complete = len(s.bytes) == s.size and ("tus" == ref["dialect"] or last)
            return 204, dict({"upload-offset": str(len(s.bytes))}, **_ietf_done(ref, s.complete))
        s = _ScriptedSession(ref, append=append)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
        ent.send(_session_content(16))
        assert s.bytes == _session_content(16)

    @add("H32: an append the server takes no bytes of is a failure")
    def _(ref):
        s = _ScriptedSession(ref, append=lambda s, o, b, l: (410, None, {}) if 20 < s.patches else
                             (204, dict({"upload-offset": str(len(s.bytes))}, **_ietf_done(ref, False))))
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000, "attempts": 3}})
        _conflicted(lambda: ent.send(_session_content(17)), "no advance")
        assert 3 == s.patches

    @add("H32: an empty source completes the session the dialect's way")
    def _(ref):
        for streamed in (False, True) if has("stream") else (False,):
            s = _ScriptedSession(ref)
            sdk, ent = _scripted_open(ref, s, {}, 0)
            source = sdk.binary.stream(iter(()), {"size": 0}) if streamed else b""
            assert ent.send(source) is ent
            assert s.puts == (["?1"] if "ietf" == ref["dialect"] else [])
            assert s.complete, "the server does not hold the upload complete"

    @add("a stream that declares no bytes and gives some is refused by send()")
    def _(ref):
        if not has("stream"):
            return
        s = _ScriptedSession(ref)
        sdk, ent = _scripted_open(ref, s, {}, 0)
        source = sdk.binary.stream(iter([bytes(3)]), {"size": 0})
        _refused(lambda: ent.send(source), "binary_source_refused")
        assert 0 == s.patches

    @add("H32: the IETF upload ends only when the server says it is complete")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return

        def unconfirmed(s, offset, body, last):
            if offset != len(s.bytes):
                return None
            s.bytes += body
            return 204, dict({"upload-offset": str(len(s.bytes))},
                             **({"upload-complete": "?0"} if last else {}))
        first = _ScriptedSession(ref, append=unconfirmed)
        _, ent = _scripted_open(ref, first, {"session": {"chunk": 1000}})
        _conflicted(lambda: ent.send(_session_content(18)), "unconfirmed")
        assert 2 == first.reads

        def confirmed(s, offset, body, last):
            if offset != len(s.bytes):
                return None
            s.bytes += body
            s.complete = last
            return (200, {"upload-complete": "?1"}, {"id": "s1"}) if last else \
                (204, {"upload-offset": str(len(s.bytes))})
        second = _ScriptedSession(ref, append=confirmed)
        _, ent = _scripted_open(ref, second, {"session": {"chunk": 1000}})
        assert ent.send(_session_content(18)) is ent
        assert second.bytes == _session_content(18)

    @add("H32: an IETF append answered with Upload-Complete alone took all it was sent")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return

        def append(s, offset, body, last):
            if offset != len(s.bytes):
                return None
            s.bytes += body
            s.complete = last
            return 204, _ietf_done(ref, last)
        s = _ScriptedSession(ref, append=append)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
        assert ent.send(_session_content(18)) is ent
        assert s.bytes == _session_content(18)
        assert (5, 1) == (s.patches, s.reads)

    @add("H32: an IETF upload whose target refuses it is over")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return
        for status, at in ((403, 1), (422, 5)):
            def append(s, _offset, body, _last, status=status, at=at):
                if at != s.patches:
                    return None
                s.bytes += body
                s.complete = True
                return status, _ietf_done(ref, True), {"message": "refused"}
            s = _ScriptedSession(ref, append=append)
            sdk, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
            assert status == _refused(lambda ent=ent: ent.send(_session_content(18))).status
            again = _conflicted(lambda ent=ent: ent.send(_session_content(18)), "sent again")
            assert "ended with HTTP " + str(status) in str(again), str(again)
            assert (at, 1) == (s.patches, s.reads), status
            token = json.loads(json.dumps(ent.token()))
            assert status == token["refused"]
            _refused(lambda sdk=sdk, token=token: getattr(sdk, ref["accessor"])().resume(token),
                     "binary_resume_invalid")

    @add("H32: an IETF upload that is complete before its last byte is refused")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return

        def early(patches, **script):
            s = _ScriptedSession(ref, **script)
            _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
            err = _conflicted(lambda: ent.send(_session_content(18)), "complete early")
            assert "before its last byte" in str(err), str(err)
            assert (patches, 1) == (s.patches, s.reads)

        for stated in ({"upload-offset": "1000"}, {}):
            early(1, append=lambda s, o, b, l, stated=stated: (204, dict(stated, **_ietf_done(ref, True))))
        early(0, read=lambda s: (200, dict({"upload-offset": "1000"}, **_ietf_done(ref, True)),
                                 {"id": "s1", "size": s.size, "offset": 1000}))

    @add("H32: a parameter on a header of the IETF dialect changes nothing")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return

        def stated(s):
            return {"upload-offset": str(len(s.bytes)) + ";a=1", "upload-length": str(s.size) + ";a",
                    "upload-complete": ("?1" if s.complete else "?0") + ';a="b;c"',
                    "upload-limit": 'max-size=9000;a, max-append-size=2000;a="b"'}

        def append(s, offset, body, last):
            if offset != len(s.bytes):
                return None
            s.bytes += body
            s.complete = last
            return 204, stated(s)
        s = _ScriptedSession(ref, append=append,
                             read=lambda s: (200, stated(s), {"id": "s1", "offset": len(s.bytes)}))
        _, ent = _scripted_open(ref, s)
        assert ent.send(_session_content(18)) is ent
        assert s.bytes == _session_content(18)
        assert (3, 1) == (s.patches, s.reads)

    @add("H33: a server that rewinds after every success fails within attempts")
    def _(ref):
        def append(s, offset, body, _last):
            if 50 < s.patches:
                return None
            if 0 != offset:
                s.bytes = b""
                return 409, {"upload-offset": "0"}
            s.bytes = bytes(body)
            return 204, dict({"upload-offset": str(len(s.bytes))}, **_ietf_done(ref, False))
        s = _ScriptedSession(ref, append=append)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000, "attempts": 3}})
        _conflicted(lambda: ent.send(_session_content(19)), "rewinds")
        assert s.patches <= 6, "appends sent: " + str(s.patches)

    @add("H22: a progress callback that throws, or rejects, changes nothing in send()")
    def _(ref):
        sources = [("bytes", lambda sdk: _session_content(20))]
        if has("stream"):
            sources.append(("stream", lambda sdk: _session_stream(sdk, _session_content(20))))

        def throws(_state):
            raise RuntimeError("caller bug")

        async def rejects(_state):
            raise RuntimeError("caller bug")

        for kind, make in sources:
            for progress in (throws, rejects):
                s = _ScriptedSession(ref)
                sdk, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
                calls = []

                def counted(state, progress=progress, calls=calls):
                    calls.append(state)
                    return progress(state)
                assert ent.send(make(sdk), None, {"progress": counted}) is ent, kind
                assert s.bytes == _session_content(20), kind
                assert 1 == s.reads, kind
                assert 0 < len(calls), kind

    @add("H22: a progress callback that throws does not cut a put()'s body")
    def _(ref):
        write = FOUND["write"][0] if FOUND["write"] else None
        if ref is not SESSIONS[0] or write is None:
            return
        content = bytes([7]) * 70000
        file = os.path.join(_tmpdir(), "up.bin")
        with open(file, "wb") as f:
            f.write(content)
        sources = []
        if has("stream"):
            sources.append(("stream", lambda sdk: _session_stream(sdk, content, 7000)))
        if has("fs"):
            sources.append(("path", lambda sdk: sdk.binary.path(file)))
        for kind, make in sources:
            arrived = []

            def fetch(_url, fetchdef, arrived=arrived):
                arrived.append(len(_body_of(fetchdef.get("body"))))
                return _json_answer(200, "{}"), None
            sdk = _client("http://api.test", {}, {"system": {"fetch": fetch}})
            ent, h = _handle(sdk, write)

            def throws(_state):
                raise RuntimeError("caller bug")
            assert h.put(make(sdk), None, {"progress": throws}) is ent, kind
            assert [len(content)] == arrived, kind

    @add("H35: send() lets the caller's stream go, whatever the end")
    def _(ref):
        if not has("stream"):
            return
        for status in (410, 413):
            s = _ScriptedSession(ref, append=lambda s, o, b, l, status=status: (status, None, {}))
            sdk, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
            caller = _CallerStream(SESSION_SIZE)
            _refused(lambda: ent.send(sdk.binary.stream(caller, {"size": SESSION_SIZE})))
            assert caller.closed, str(status) + ": the caller's stream was kept"

        unread = _ScriptedSession(ref, read=lambda s: (410, None, {}))
        sdk, ent = _scripted_open(ref, unread)
        caller = _CallerStream(SESSION_SIZE)
        _refused(lambda: ent.send(sdk.binary.stream(caller, {"size": SESSION_SIZE})),
                 "binary_session_expired")
        assert caller.closed, "the unread stream was kept"

        s = _ScriptedSession(ref)
        sdk, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}}, 3000)
        caller = _CallerStream(SESSION_SIZE)
        assert ent.send(sdk.binary.stream(caller), {"size": 3000}) is ent
        assert 3000 == len(s.bytes)
        assert caller.closed, "the longer stream was kept after the send"

    # A session the server dropped after its first append, and its token.
    def dropped(ref, content):
        s = _ScriptedSession(ref, append=lambda s, o, b, l: (500, None, {}) if 2 == s.patches else None)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000, "attempts": 1}})
        _refused(lambda: ent.send(content))
        return s, json.loads(json.dumps(ent.token()))

    @add("H36: a resumed session refuses a source of another size")
    def _(ref):
        s, token = dropped(ref, _session_content(21))
        assert 1000 == token["offset"]
        again = getattr(_client("http://api.test", {}, {"system": {"fetch": s.fetch}}), ref["accessor"])()
        patches = s.patches
        bigger = _session_content(21) * 2
        _refused(lambda: again.resume(token).send(bigger), "binary_resume_invalid")
        _refused(lambda: again.resume(token).send(_session_content(21), {"size": 6000}),
                 "binary_resume_invalid")
        assert patches == s.patches

        fresh = _ScriptedSession(ref)
        _, ent = _scripted_open(ref, fresh)
        _refused(lambda: ent.send(_session_content(21), {"size": 6000}), "binary_source_refused")
        told = _ScriptedSession(ref, read=lambda s: (200, {"upload-offset": "0", "upload-length": "6000"},
                                                     {"id": "s1", "size": s.size, "offset": 0}))
        _, ent = _scripted_open(ref, told)
        _refused(lambda: ent.send(_session_content(21)), "binary_source_refused")
        assert 0 == fresh.patches + told.patches

    @add("H36: a resumed session refuses a source of other content, and takes its own")
    def _(ref):
        s, token = dropped(ref, _session_content(22))
        assert _sha256_of(_session_content(22)[:1000]) == token["sha256"]
        again = getattr(_client("http://api.test", {"session": {"chunk": 1000}},
                                {"system": {"fetch": s.fetch}}), ref["accessor"])()
        patches = s.patches
        _refused(lambda: again.resume(token).send(_session_content(23)), "binary_resume_invalid")
        assert patches == s.patches
        resumed = again.resume(token)
        assert resumed.send(_session_content(22)) is resumed
        assert s.bytes == _session_content(22)
        assert _sha256_of(_session_content(22)) == resumed.token()["sha256"]

    @add("H39: a token naming credentials, another scheme or an unlisted origin is refused")
    def _(ref):
        def token(**extra):
            return dict({"binary$": "session", "entity": ref["entity"], "dialect": ref["dialect"],
                         "match": {"id": "s1"}, "offset": 0, "size": 10}, **extra)
        ent = getattr(_client("http://api.test", {"hosts": ["cdn.test"]}), ref["accessor"])()
        for extra in [{"url": "http://user:pw@api.test/upload/s1"}, {"url": "ftp://api.test/upload/s1"},
                      {"url": "ftp://cdn.test/upload/s1"}, {"url": "javascript:alert(1)"},
                      {"url": "http://elsewhere.test/upload/s1"}, {"offset": 11},
                      {"sha256": "not a digest"}]:
            err = _refused(lambda: ent.resume(token(**extra)))
            assert "binary_resume_invalid" == getattr(err, "code", None), (extra, str(err))
        for url in ("http://api.test/upload/s1", "https://cdn.test/upload/s1"):
            assert url == ent.resume(token(url=url)).token()["url"]

    @add("H39: a session whose Location is a query alone keeps the path of its create")
    def _(ref):
        s = _ScriptedSession(ref, location="?upload_id=s1")
        _, ent = _scripted_open(ref, s)
        assert s.asked.split("?")[0] + "?upload_id=s1" == ent.token()["url"]

    @add("H39: resume() makes the token's URL and record a secret of the client")
    def _(ref):
        sdk = _client("http://api.test")
        url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
        sid = "CAPID-o9i8u7y6t5"
        getattr(sdk, ref["accessor"])().resume({"binary$": "session", "entity": ref["entity"],
                                               "dialect": ref["dialect"], "match": {"id": sid},
                                               "offset": 0, "url": url})
        seen = _cleaned(sdk, {"url": url, "id": sid})
        assert "CAPSIG" not in seen and sid not in seen, seen

    @add("H39: an append limit below the floor is refused; a limit of zero is none")
    def _(ref):
        if "ietf" != ref["dialect"]:
            return
        for limit, patches in (("500", 0), ("0", 5)):
            s = _ScriptedSession(ref, read=lambda s, limit=limit: (
                200, dict({"upload-offset": str(len(s.bytes)), "upload-limit": "max-append-size=" + limit},
                          **_ietf_done(ref, s.complete)),
                {"id": "s1", "size": s.size, "offset": len(s.bytes)}))
            _, ent = _scripted_open(ref, s, {"session": {"chunk": 1000}})
            if "500" == limit:
                assert "500" in str(_conflicted(lambda: ent.send(_session_content(24)), "limit"))
            else:
                ent.send(_session_content(24))
            assert patches == s.patches, "max-append-size=" + limit

    @add("a chunk option of 0 takes the default chunk")
    def _(ref):
        s = _ScriptedSession(ref)
        _, ent = _scripted_open(ref, s, {"session": {"chunk": 0}})
        ent.send(_session_content(25))
        assert 1 == s.patches
        assert s.bytes == _session_content(25)

    @add("a source in a field the operation does not declare binary is refused, unsent")
    def _(ref):
        s = _ScriptedSession(ref)
        sdk = _client("http://api.test", {}, {"system": {"fetch": s.fetch}})
        _refused(lambda: getattr(sdk, ref["accessor"])().create({"size": 5, "note": sdk.binary.bytes("x")}),
                 "binary_source_refused")
        assert 0 == s.size

    @add("a source that changes, says more than it has, or is spent is refused")
    def _(ref):
        write = FOUND["write"][0] if FOUND["write"] else None
        if ref is not SESSIONS[0] or write is None:
            return
        calls = []

        def fetch(_url, fetchdef):
            calls.append(len(_body_of(fetchdef.get("body"))))
            return _json_answer(200, "{}"), None
        sdk = _client("http://api.test", {}, {"system": {"fetch": fetch}})
        if has("stream"):
            more = sdk.binary.stream(iter([bytes(4000)]), {"size": 3000})
            err = _refused(lambda: _handle(sdk, write)[1].put(more), "binary_source_refused")
            assert "more than the 3000 bytes" in str(err), str(err)

            calls.clear()
            once = sdk.binary.stream(iter([bytes(100)]), {"size": 100})
            _handle(sdk, write)[1].put(once)
            _refused(lambda: _handle(sdk, write)[1].put(once), "binary_source_spent")
            assert [100] == calls
        if has("fs"):
            file = os.path.join(_tmpdir(), "grows.bin")
            with open(file, "wb") as f:
                f.write(bytes([1]) * 3000)
            named = sdk.binary.path(file)
            with open(file, "ab") as f:
                f.write(bytes([2]) * 10)
            err = _refused(lambda: _handle(sdk, write)[1].put(named), "binary_source_refused")
            assert "changed size" in str(err), str(err)

    return out


# A case that is one dialect's only, or needs a plugin the SDK lacks,
# returns at once and still counts as run; the plugin-naming case runs only
# where the dialect's plugin is absent.
SESSION_CASES = [(r["entity"] + " (" + r["dialect"] + "): " + name, r, fn)
                 for r in SESSIONS for name, fn in _session_cases()
                 if name.startswith("send() names") != has(_session_plugin(r)) and
                 (_session_args(r) or not name.startswith("send() takes the arguments"))]


@pytest.fixture(scope="module")
def session():
    server, SNET.base = _serve(_SessionHandler)
    elsewhere = http.server.ThreadingHTTPServer(("localhost", 0), _ElsewhereHandler)
    elsewhere.daemon_threads = True
    threading.Thread(target=elsewhere.serve_forever, daemon=True).start()
    SNET.other = "http://localhost:" + str(elsewhere.server_address[1])
    yield SNET
    server.shutdown()
    server.server_close()
    elsewhere.shutdown()
    elsewhere.server_close()
    _say("binary: session ran " + str(SESSION["ran"]) + " case(s), " + str(SESSION["failed"]) +
         " failed")


@pytest.mark.parametrize("name,ref,run", SESSION_CASES, ids=[c[0] for c in SESSION_CASES])
def test_binary_session(session, name, ref, run):
    SESSION["ran"] += 1
    session.reset()
    try:
        run(ref)
    except BaseException:
        SESSION["failed"] += 1
        raise
