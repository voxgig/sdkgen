# ProjectName SDK binary feature test
#
# Every binary slot this SDK has, moved through the binary feature against a
# local listener that honours ranges and validators, serves digests and a
# file name, and misbehaves when a case asks it to. The slots come from the
# client's own config, so no case names an entity.

import base64
import gc
import gzip
import hashlib
import http.client
import http.server
import io
import json
import os
import re
import tempfile
import threading
import weakref
from urllib.parse import quote, urlsplit

import pytest

from projectname_sdk import ProjectNameSDK


ETAG = '"v1"'
SIZE = 70000

PROBE = ProjectNameSDK({"base": "http://127.0.0.1:1"})
CONFIG = PROBE.get_root_ctx().config
# The plugins this SDK was generated with, as the active feature holds them.
PLUGINS = sorted(p for p in ProjectNameSDK({
    "base": "http://127.0.0.1:1", "feature": {"binary": {"active": True}},
})._binary._plugins if p is not None)

RAN = {"ran": 0, "failed": 0}


def has(plugin):
    return plugin in PLUGINS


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


def _params(point):
    out = {}
    for part in point.get("parts") or []:
        m = re.fullmatch(r"\{(.+)\}", str(part))
        if m is not None:
            out[m.group(1)] = "p1"
    return out


def _url(point):
    return "/" + "/".join("p1" if str(p).startswith("{") else str(p) for p in point.get("parts") or [])


def _action(point):
    return (point.get("select") or {}).get("$action")


# The slots: an action's (or the entity's own) raw binary load, and its raw
# binary upload by update, patch or create.
def _slots():
    acc = _accessors(PROBE)
    out = {"read": [], "write": [], "multipart": []}
    entities = CONFIG.get("entity") or {}
    for ename in sorted(entities):
        accessor = acc.get(ename)
        if accessor is None:
            continue
        ops = entities[ename].get("op") or {}
        for opname in sorted(ops):
            for point in ops[opname].get("points") or []:
                slot = _action(point) or ""
                one = {"entity": ename, "accessor": accessor, "slot": slot, "op": opname,
                       "point": point}
                rs = point.get("response") or {}
                rb = point.get("body") or {}
                if "load" == opname and "raw" == rs.get("kind") and rs.get("binary") is True:
                    out["read"].append(one)
                writer = opname in ("update", "patch", "create")
                if writer and "raw" == rb.get("kind") and rb.get("binary") is True and not any(
                        w["entity"] == ename and w["slot"] == slot for w in out["write"]):
                    out["write"].append(one)
                if writer and "multipart" == rb.get("kind") and any(
                        f.get("binary") is True for f in rb.get("fields") or []):
                    out["multipart"].append(one)
    return out


def _client(base, opts=None, sdkopts=None):
    return ProjectNameSDK(dict(sdkopts or {}, base=base,
                               feature={"binary": dict(opts or {}, active=True)}))


def _handle(sdk, slot):
    ent = getattr(sdk, slot["accessor"])()
    ent.data_set(_params(slot["point"]))
    ent.match_set(_params(slot["point"]))
    return ent, (ent.binary() if "" == slot["slot"] else ent.binary(slot["slot"]))


def _refused(fn, code=None):
    try:
        fn()
    except Exception as err:
        if code is not None:
            assert code == getattr(err, "code", None), (code, getattr(err, "code", None), str(err))
        return err
    raise AssertionError("expected a refusal")


def _sha(alg, body):
    return alg + "=:" + base64.b64encode(hashlib.new(alg.replace("-", ""), body).digest()).decode() + ":"


def _tmpdir():
    return tempfile.mkdtemp(prefix="binary-test-")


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


def _label(slot):
    return slot["entity"] + "." + slot["op"] + ("" if "" == slot["slot"] else ":" + slot["slot"])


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

    @add("past maxBuffer is refused in memory")
    def _(net):
        _ent, h = _handle(_client(net.base, None, {"maxBuffer": 100}), slot)
        _refused(lambda: h.bytes(), "binary_too_large")

    @add("past maxBuffer with no declared length is refused as it arrives")
    def _(net):
        net.set_fault("chunked")
        _ent, h = _handle(_client(net.base, None, {"maxBuffer": 100}), slot)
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

    @add("requireDigest refuses a file with no digest")
    def _(net):
        net.set_fault("nodigest")
        _ent, h = _handle(_client(net.base, {"requireDigest": True}), slot)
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

        @add("an undeclared length past maxBytes fails, and leaves no partial file")
        def _(net):
            net.set_fault("chunked")
            d = _tmpdir()
            _ent, h = _handle(_client(net.base, {"maxBytes": 100}), slot)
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
        select = {} if "" == slot["slot"] else {"$action": slot["slot"]}
        _refused(lambda: getattr(ent, slot["op"])(dict(_params(slot["point"]), **select,
                                                       **{"$body": sdk.binary.bytes(content)})),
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

        @add("a streamed upload is marked a transfer, with no reopen")
        def _(net):
            rec = _Recording()
            sdk = _client(net.base, None, {"system": {"fetch": rec.fetch}})
            _ent, h = _handle(sdk, slot)
            h.put(sdk.binary.stream(iter([content])))
            sent = rec.defs[0]
            assert "write" == sent["transfer"]["direction"] and slot["slot"] == sent["transfer"]["slot"]
            assert "reopen" not in sent

        @add("a stream source past maxBuffer still moves, unbuffered")
        def _(net):
            sdk = _client(net.base, None, {"maxBuffer": 1024})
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
            err = _refused(lambda: h.put(sdk.binary.stream(broken())))
            assert "the source broke mid-send" in str(err), str(err)
    else:
        @add("binary.stream() names the stream plugin")
        def _(net):
            err = _refused(lambda: _client(net.base).binary.stream(iter(())), "binary_feature_inactive")
            assert "stream plugin" in str(err)

    return out


def _multipart_cases(slot):
    if not has("fs") and not has("stream"):
        return []
    field = next(f for f in slot["point"]["body"]["fields"] if f.get("binary") is True)
    content = ("part\u0000\u00ff" + _label(slot)).encode("latin-1")

    def run(net):
        sdk = _client(net.base)
        if has("fs"):
            file = os.path.join(_tmpdir(), "part.bin")
            with open(file, "wb") as f:
                f.write(content)
            src = sdk.binary.path(file, {"type": "application/octet-stream"})
        else:
            src = sdk.binary.stream(iter([content]), {"name": "part.bin"})
        select = {} if _action(slot["point"]) is None else {"$action": _action(slot["point"])}
        getattr(getattr(sdk, slot["accessor"])(), slot["op"])(
            dict(_params(slot["point"]), **select, **{field["name"]: src}))
        body = net.arrivals[0]["body"]
        assert b'filename="part.bin"' in body, body
        assert content in body, body

    return [(_label(slot) + ": a multipart body streams its file part", run)]


FOUND = _slots()

# An SDK built with every feature need not declare a binary slot; the binary
# lane requires the `ran` line, so a skip there still fails it.
NOSLOT = not (FOUND["read"] or FOUND["write"] or FOUND["multipart"])
pytestmark = pytest.mark.skipif(NOSLOT, reason="this SDK declares no binary slot")
if NOSLOT:
    print("binary: skipped, this SDK declares no binary slot")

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
    print("binary: ran " + str(RAN["ran"]) + " case(s), " + str(RAN["failed"]) + " failed")


def test_this_sdk_has_a_binary_slot_to_drive():
    assert 0 < len(CASES), "no binary slot was found"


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
def _store_client(slot, extra=None):
    media = (slot["point"].get("response") or {}).get("media") or \
        (slot["point"].get("body") or {}).get("media") or "application/octet-stream"
    seed = dict({"data": list(_store_seed(slot)), "type": media}, **(extra or {}))
    return ProjectNameSDK.test({
        "entity": {slot["entity"]: {"p1": _params(slot["point"])}},
        "binary": {slot["entity"]: {"p1": {slot["slot"] or "$body": seed}}},
    }, {"feature": {"binary": {"active": True}}})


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
            _ent, h = _handle(sdk, slot)
            assert 412 == _refused(lambda: h.put(sdk.binary.bytes(content), {"ifMatch": '"other"'})).status
            assert 412 == _refused(lambda: h.put(sdk.binary.bytes(content), {"ifNoneMatch": "*"})).status
            h.bytes()
            before = h.info()["etag"]
            h.put(sdk.binary.bytes(content), {"ifMatch": before})
            assert before != h.info()["etag"]
            assert content == h.bytes()

        if has("digest"):
            @add(slot, "put() with a digest is checked by the store")
            def _(slot=slot, read=read, content=content):
                sdk = _store_client(read)
                _ent, h = _handle(sdk, slot)
                h.put(sdk.binary.bytes(content), {"digest": "sha-256"})
                assert content == h.bytes()

        if has("stream"):
            @add(slot, "put() of a stream source stores it whole")
            def _(slot=slot, read=read, content=content):
                sdk = _store_client(read)
                _ent, h = _handle(sdk, slot)
                h.put(sdk.binary.stream(iter([content[:3], content[3:]])))
                assert content == h.bytes()
    return out


STORE_CASES = _store_cases()


@pytest.fixture(scope="module")
def store():
    yield STORE
    print("binary: store ran " + str(STORE["ran"]) + " case(s), " + str(STORE["failed"]) + " failed")


def test_this_sdk_has_a_slot_to_store():
    assert 0 < len(STORE_CASES), "no binary slot was found"


@pytest.mark.parametrize("name,run", STORE_CASES, ids=[c[0] for c in STORE_CASES])
def test_binary_store(store, name, run):
    store["ran"] += 1
    try:
        run()
    except BaseException:
        store["failed"] += 1
        raise
