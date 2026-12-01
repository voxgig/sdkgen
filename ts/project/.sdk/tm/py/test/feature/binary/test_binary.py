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
import shutil
import sys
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
            err = _refused(lambda: h.put(sdk.binary.stream(broken())), "binary_source_refused")
            assert "the source broke mid-send" not in _err_text(err), str(err)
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
                   "etag": PLAN.tag(PLAN.version), "accept-ranges": "bytes",
                   "repr-digest": _sha("sha-256", body)}
        m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("range") or "")
        if_range = self.headers.get("if-range")
        honour = m is not None and not PLAN.norange and \
            (if_range is None or if_range == PLAN.tag(PLAN.version))
        status, part = 200, body
        if honour or (PLAN.lie and m is not None):
            start = int(m.group(1))
            end = RSIZE - 1 if "" == m.group(2) else int(m.group(2))
            part = body[start:end + 1]
            status = 206
            headers["content-range"] = "bytes " + str(start) + "-" + str(end) + "/" + str(RSIZE)
        headers["content-length"] = str(len(part))
        self.send_response(status)
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        if cut is None:
            self.wfile.write(part)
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
            }, {"feature": {"binary": {"active": True}}})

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


@pytest.fixture(scope="module")
def resume():
    server, base = _serve(_ResumeHandler)
    RESUME["base"] = base
    yield RESUME
    server.shutdown()
    server.server_close()
    print("binary: resume ran " + str(RESUME["ran"]) + " case(s), " + str(RESUME["failed"]) + " failed")


def test_this_sdk_has_a_save_to_resume():
    assert 0 < len(RESUME_CASES) or not FOUND["read"] or not has("fs"), "no resume case was built"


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


def _partials(directory):
    return [n for n in os.listdir(directory) if n.endswith(".part")]


def _mkfifo(path):
    try:
        os.mkfifo(path)
        return True
    except (AttributeError, OSError):
        return False


def _settle(until):
    for _ in range(200):
        if until():
            return
        threading.Event().wait(0.005)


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

            k, h, err, before = resumed({"content-digest": part("sha-256")}, {"requireDigest": True})
            assert "binary_digest_required" == getattr(err, "code", None), \
                "a digest of the part stood for the file"
            assert not os.path.exists(k["file"])
            assert before == k["bytes"]()

            k, h, err, before = resumed({"content-digest": part("sha-256")})
            assert err is None, err
            assert True is not (h.info().get("digest") or {}).get("verified"), \
                "a digest of the part verified the file"

            for alg in ("sha-256", "sha-512"):
                k, h, err, before = resumed({"repr-digest": _sha(alg, full)}, {"requireDigest": True})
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
            print("binary: hardening: no symbolic link can be made here; the link half is not run")
        os.rename(k["part"] + ".away", k["part"])

        try:
            os.link(k["part"], victim + ".hard")
            linked = True
        except OSError:
            linked = False
            print("binary: hardening: no hard link can be made here; the second-link half is not run")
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
        print("binary: hardening: no symbolic link can be made here; the swap case is not run")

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
        assert err.resume == h.token()
        h.save(os.path.join(directory, "b.bin"))
        assert err.resume == h.token()
        h.save(os.path.join(directory, "a.bin"), {"resume": err.resume})
        assert full == content(os.path.join(directory, "a.bin"))
        assert h.token() is None
        assert ["a.bin", "b.bin"] == sorted(os.listdir(directory))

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
                    assert file == b"".join(_handle(_via(s, {"maxBytes": bad}), read)[1].stream()), bad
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
            _refused(lambda: _handle(_via(s, {"identity": False, "requireDigest": True}), read)[1].bytes(),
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
                print("binary: hardening: no FIFO can be made here; the destination half is not run")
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
                    print("binary: hardening: this file system encoding cannot hold the wide name; "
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
                    print("binary: hardening: no FIFO can be made here; the FIFO half is not run")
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

        if has("stream"):
            @add("a stream source declaring more bytes than it yields, or fewer, is refused")
            def _():
                for size, said in ((10, "gave 5 of the 10 bytes"), (3, "more than the 3 bytes")):
                    sdk = _via(_Scripted(ok200, True))
                    source = sdk.binary.stream(iter([bytes(5)]), {"size": size})
                    err = _refused(lambda: _handle(sdk, write)[1].put(source), "binary_source_refused")
                    assert said in str(err), str(err)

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
            _ent, h = _handle(sdk, write)
            sizes = []

            def progress(_p):
                sizes.append((h.info() or {}).get("size"))
                raise RuntimeError("CALLER-CALLBACK")
            h.put(bytes(300), None, {"progress": progress})
            assert 300 == h.info()["size"] and sizes and 300 == sizes[-1], (h.info(), sizes)
            if has("stream"):
                h.put(sdk.binary.stream(iter([bytes(400)]), {"size": 400}), None, {"progress": progress})
                assert 400 == h.info()["size"], h.info()

    if FOUND["multipart"]:
        multi = FOUND["multipart"][0]
        field = next(f for f in multi["point"]["body"]["fields"] if f.get("binary") is True)
        select = {} if _action(multi["point"]) is None else {"$action": _action(multi["point"])}

        @add("H21: a multipart create answered 302 is refused; a 303 is followed")
        def _():
            for status in (302, 301):
                sdk = _via(_Scripted(lambda u, d, n: _answer(status, {"location": "/elsewhere"}, "")
                                     if "POST" == d.get("method") else _json_answer(200, '{"id":"p1"}'), True))
                _refused(lambda: getattr(getattr(sdk, multi["accessor"])(), multi["op"])(
                    dict(_params(multi["point"]), **select, **{field["name"]: sdk.binary.bytes(file)})),
                    "binary_redirect_refused")
            see = _Scripted(lambda u, d, n: _answer(303, {"location": "/done"}, "")
                            if "POST" == d.get("method") else _json_answer(200, '{"id":"p1"}'), True)
            sdk = _via(see)
            getattr(getattr(sdk, multi["accessor"])(), multi["op"])(
                dict(_params(multi["point"]), **select, **{field["name"]: sdk.binary.bytes(file)}))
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
                opts = {"idle": 200}
                got = 0
                for chunk in _handle(_client(flood_base, opts), read)[1].stream():
                    got += len(chunk)
                    time.sleep(0.3)
                assert CUT == got, got
                piped = [0]

                def write(chunk):
                    piped[0] += len(chunk)
                    time.sleep(0.3)
                _handle(_client(flood_base, opts), read)[1].pipe(write)
                assert CUT == piped[0], piped[0]
                unread = _handle(_client(flood_base, opts), read)[1].stream()
                time.sleep(0.5)
                assert CUT == len(b"".join(unread))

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
            assert 2 == len(near.calls) and "http://api.test/moved" == near.calls[1]["url"], near.calls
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
        select = {} if _action(multi["point"]) is None else {"$action": _action(multi["point"])}

        @add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails")
        def _():
            redirected(lambda sdk, source: getattr(getattr(sdk, multi["accessor"])(), multi["op"])(
                dict(_params(multi["point"]), **select, **{field["name"]: source})),
                field.get("media") or "application/octet-stream")

    if FOUND["write"]:
        write = FOUND["write"][0]
        select = {} if "" == write["slot"] else {"$action": write["slot"]}

        @add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails")
        def _():
            redirected(lambda sdk, source: getattr(getattr(sdk, write["accessor"])(), write["op"])(
                dict(_params(write["point"]), **select, **{"$body": source})),
                (write["point"].get("body") or {}).get("media") or "application/octet-stream")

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
    print("binary: hardening ran " + str(HARDENING["ran"]) + " case(s), " + str(HARDENING["failed"]) +
          " failed")


HARDENING_CASES = _hardening_cases(None)


def test_this_sdk_has_a_slot_to_harden():
    assert 0 < len(HARDENING_CASES), "no binary slot was found"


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


# A raw listener, no HTTP library: it declares the whole file, sends part of
# it, and closes the connection once that part is flushed. A range is
# answered with the rest of the file, whole.
def _early_listener():
    import socket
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
    print("binary: transport ran " + str(TRANSPORT["ran"]) + " case(s), " + str(TRANSPORT["failed"]) +
          " failed")


TRANSPORT_CASES = _transport_cases(None, None)


def test_this_sdk_has_a_slot_to_send_over_the_wire():
    assert 0 < len(TRANSPORT_CASES), "no binary slot was found"


@pytest.mark.parametrize("name", [c[0] for c in TRANSPORT_CASES])
def test_binary_transport(transport, name):
    run = next(c[1] for c in _transport_cases(*transport["bases"]) if c[0] == name)
    transport["ran"] += 1
    try:
        run()
    except BaseException:
        transport["failed"] += 1
        raise
