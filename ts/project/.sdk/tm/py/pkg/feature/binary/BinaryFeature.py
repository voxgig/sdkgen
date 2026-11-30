# ProjectName SDK binary feature

from __future__ import annotations
import base64
import copy
import re
import time
from urllib.parse import unquote

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.core.binary_source import is_bytes, is_source, is_stream, to_bytes
from projectname_sdk.utility.media import RAW_BODY, header_value


PROGRESS_INTERVAL = 0.1

DIGESTS = ("sha-512", "sha-256")

_UNSAFE = re.compile(r'[\x00-\x1f\x7f:*?"<>|]')
_TRAILING = re.compile(r"[. ]+$")
_RESERVED = re.compile(r"^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)", re.I)


# The name a server gives a file, made safe to join to a directory: its base
# name, without control or reserved characters, never `.` or `..`.
def safe_name(name):
    if not isinstance(name, str):
        return None
    base = re.split(r"[\\/]", name)[-1]
    base = _TRAILING.sub("", _UNSAFE.sub("", base))
    if "" == base.replace(".", "").strip():
        return None
    if _RESERVED.match(base):
        base = "_" + base
    while 255 < len(base.encode("utf-8")):
        base = base[:-1]
    return base


_EXT_NAME = re.compile(r"filename\*\s*=\s*[^']*'[^']*'([^;]*)", re.I)
_PLAIN_NAME = re.compile(r'filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))', re.I)


# RFC 6266: an extended `filename*` wins over a plain `filename`.
def disposition_name(header):
    ext = _EXT_NAME.search(header or "")
    if ext is not None:
        try:
            return safe_name(unquote(ext.group(1).strip(), errors="strict"))
        except UnicodeDecodeError:
            pass
    plain = _PLAIN_NAME.search(header or "")
    if plain is None:
        return None
    if plain.group(1) is not None:
        return safe_name(re.sub(r"\\(.)", r"\1", plain.group(1)))
    return safe_name(plain.group(2).strip())


_DIGEST_ITEM = re.compile(r"^\s*([a-z0-9-]+)\s*=\s*:([A-Za-z0-9+/=]*):\s*$", re.I)


# Digest fields: the strongest SHA-2 digest offered, if any.
def offered_digest(header):
    found = {}
    for item in (header or "").split(","):
        m = _DIGEST_ITEM.match(item)
        if m is not None:
            found[m.group(1).lower()] = m.group(2)
    for algorithm in DIGESTS:
        if algorithm in found:
            return {"algorithm": algorithm, "value": found[algorithm]}
    return None


def _essence(mtype):
    return str("" if mtype is None else mtype).split(";")[0].strip().lower()


# A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
def _declared_type(point, answered):
    res = (point or {}).get("response") or {}
    declared = [res.get("media")] + [alt.get("media") for alt in (res.get("alternatives") or [])
                                     if isinstance(alt, dict)]
    declared = [m for m in (_essence(d) for d in declared) if "" != m]
    return "" != answered and any(
        media == answered or "*/*" == media or
        (media.endswith("/*") and answered.startswith(media[:-1])) for media in declared)


def _range_header(rng):
    if rng.get("last") is not None:
        return "bytes=-" + str(rng["last"])
    return "bytes=" + str(rng["start"]) + "-" + str(rng["start"] + rng["length"] - 1)


def _whole(n, least):
    return isinstance(n, int) and not isinstance(n, bool) and least <= n


def _valid_range(rng):
    if not isinstance(rng, dict):
        return False
    if rng.get("last") is not None:
        return _whole(rng["last"], 1) and rng.get("start") is None and rng.get("length") is None
    return _whole(rng.get("start"), 0) and _whole(rng.get("length"), 1)


# Every chunk of a response body, as bytes: from its reader where it has one.
def _body_chunks(response):
    stream = getattr(response, "stream", None)
    if stream is not None:
        read = getattr(stream, "read", None)
        if callable(read):
            while True:
                chunk = read(65536)
                if not chunk:
                    return
                yield to_bytes(chunk)
        else:
            for chunk in stream:
                yield to_bytes(chunk)
        return
    body = getattr(response, "body", None)
    if body is not None:
        data = to_bytes(body) if is_bytes(body) or isinstance(body, str) else to_bytes(str(body))
        if data:
            yield data


def _cancel_body(response):
    for body in (getattr(response, "stream", None), getattr(response, "body", None)):
        close = getattr(body, "close", None)
        if callable(close):
            try:
                close()
            except Exception:
                pass


def _signalled(ctrl):
    signal = (ctrl or {}).get("signal")
    return signal is not None and signal.is_set()


# A transfer record: plain data, marked with the feature that made it.
class _Transfer(dict):
    owner = None


# Collects a download in memory, within maxBuffer.
class _MemorySink:
    def __init__(self, into):
        self._into = into
        self._chunks = []

    def write(self, chunk):
        self._chunks.append(chunk)

    def commit(self):
        self._into["bytes"] = b"".join(self._chunks)

    def abort(self):
        self._chunks = []


# Moves an entity's bytes through its binary handle: ranges, conditional
# requests, verified downloads into memory or a plugin's sink, uploads from
# any source, progress and cancellation. Each call is one run of the
# entity's own operation.
class ProjectNameBinaryFeature(ProjectNameBaseFeature):
    def __init__(self):
        super().__init__()
        self.version = "0.1.0"
        self.name = "binary"
        self.active = True
        self._options = {}
        self._plugins = {}

    def init(self, ctx, options):
        # The config imports the plugins, so it is read once the feature runs.
        from projectname_sdk.config import FEATURE_PLUGINS
        self._options = options or {}
        self.active = True is self._options.get("active")
        self._plugins = {getattr(p, "name", None): p for p in (FEATURE_PLUGINS.get(self.name) or [])}
        if self.active and ctx.client is not None:
            ctx.client._binary = self

    # A source constructor of an active plugin, for the client's `binary`.
    def source(self, kind):
        plugin = self._plugins.get("stream") if "stream" == kind else \
            self._plugins.get("fs") if "path" == kind else None
        return None if plugin is None else plugin.source

    def info(self, entity, slot):
        info = (getattr(entity, "_binary_info", None) or {}).get(slot)
        return None if info is None else copy.deepcopy(info)

    # A plain operation that moves bytes is held to the switches too; a
    # transfer of this feature's also gets its headers.
    def PreRequest(self, ctx):
        way = self._moves(ctx)
        if way is not None and self._options.get(way) is False:
            ctx.out["request"] = self._denied(ctx, way)
            return

        transfer = getattr(ctx, "transfer", None)
        if not self._owns(transfer) or ctx.spec is None:
            return

        if ctx.spec.headers is None:
            ctx.spec.headers = {}
        headers = ctx.spec.headers

        def put(name, value):
            for key in [k for k in headers if str(k).lower() == name]:
                del headers[key]
            headers[name] = str(value)

        if "read" == transfer["direction"]:
            if transfer.get("range") is not None:
                put("range", _range_header(transfer["range"]))
            if self._options.get("identity") is not False:
                put("accept-encoding", "identity")
        elif transfer.get("reprDigest") is not None:
            put("repr-digest", transfer["reprDigest"])

        if transfer.get("ifMatch") is not None:
            put("if-match", transfer["ifMatch"])
        if transfer.get("ifNoneMatch") is not None:
            put("if-none-match", transfer["ifNoneMatch"])

    # What an upload's answer says of the stored version.
    def PreDone(self, ctx):
        transfer = getattr(ctx, "transfer", None)
        if not self._owns(transfer) or "write" != transfer["direction"]:
            return
        result = ctx.result
        info = {"status": None if result is None else result.status, "size": transfer["count"]}
        etag = header_value(None if result is None else result.headers, "etag")
        if "" != etag:
            info["etag"] = etag
        transfer["status"] = info["status"]
        transfer["info"] = info

    def bytes(self, call, opts=None, ctrl=None):
        transfer = self._read(call, opts, ctrl, lambda _ctx, into: _MemorySink(into), "memory")
        return transfer.get("bytes") or b""

    def stream(self, call, opts=None, ctrl=None):
        plugin = self._plugin(call, "stream", "stream()")
        transfer = self._read(call, opts, ctrl, None, "defer")
        self._record(call, transfer)
        chunks = transfer.get("chunks") or iter(())
        return plugin.readable(chunks, transfer, transfer.get("cancel") or (lambda: None))

    def pipe(self, call, sink, opts=None, ctrl=None):
        plugin = self._plugin(call, "stream", "pipe()")
        target = plugin.sink(call["entity"]._entctx, sink)
        self._read(call, opts, ctrl, lambda _ctx, _t: target, "sink")
        return call["entity"]

    def save(self, call, path, opts=None, ctrl=None):
        plugin = self._plugin(call, "fs", "save()")
        self._allowed(call)
        overwrite = True is (opts or {}).get("overwrite")
        file = plugin.target(call["entity"]._entctx, path, overwrite)
        self._read(call, opts, ctrl, lambda ctx, _t: plugin.sink(ctx, file, overwrite), "sink")
        return call["entity"]

    def save_into(self, call, directory, opts=None, ctrl=None):
        plugin = self._plugin(call, "fs", "save_into()")
        self._allowed(call)
        into = plugin.directory(call["entity"]._entctx, directory)
        overwrite = True is (opts or {}).get("overwrite")

        def sink(ctx, transfer):
            name = transfer["info"].get("name") or safe_name((opts or {}).get("name"))
            if name is None:
                raise ctx.make_error("binary_path_refused", "The server gave no usable file name, "
                                     "and save_into() was given none in its name option.")
            file = plugin.target(ctx, plugin.inside(ctx, into, name), overwrite)
            return plugin.sink(ctx, file, overwrite)

        self._read(call, opts, ctrl, sink, "sink")
        return call["entity"]

    def put(self, call, source, opts=None, ctrl=None):
        opts = opts or {}
        self._allowed(call)
        transfer = self._transfer(call, opts, ctrl)
        transfer["total"] = source.size if is_source(source) else \
            len(to_bytes(source)) if is_bytes(source) or isinstance(source, str) else None

        if opts.get("digest") is not None:
            transfer["reprDigest"] = self._upload_digest(call, source, opts["digest"])

        getattr(call["entity"], call["op"])(dict(call["select"], **{RAW_BODY: source}),
                                            dict(ctrl or {}, transfer=transfer))

        if 0 == transfer["attempt"]:
            transfer["attempt"] = 1
            transfer["count"] = transfer["total"] or 0
        self._finish(call, transfer)
        return call["entity"]

    def _moves(self, ctx):
        point = ctx.point or {}
        res = point.get("response") or {}
        if "raw" == res.get("kind") and res.get("binary") is True and \
                getattr(ctx, "transfer", None) is not None:
            return "read"
        body = point.get("body") or {}
        if ("raw" == body.get("kind") and body.get("binary") is True) or \
                0 < len(getattr(ctx, "sources", None) or {}):
            return "write"
        return None

    def _denied(self, ctx, way):
        return ctx.make_error("binary_denied", "This SDK's binary feature is set not to " +
                              ("download" if "read" == way else "upload") +
                              " bytes (option " + way + ": false).")

    def _allowed(self, call):
        if self._options.get(call["direction"]) is False:
            raise self._denied(call["entity"]._entctx, call["direction"])

    def _plugin(self, call, name, what):
        plugin = self._plugins.get(name)
        if plugin is None:
            raise call["entity"]._entctx.make_error(
                "binary_feature_inactive", what + " needs the binary feature's " + name +
                " plugin, which this SDK does not have active.")
        return plugin

    def _transfer(self, call, opts, ctrl):
        transfer = _Transfer({"slot": call["slot"], "direction": call["direction"],
                              "count": 0, "attempt": 0})
        for key in ("ifMatch", "ifNoneMatch"):
            if isinstance((opts or {}).get(key), str):
                transfer[key] = opts[key]
        progress = (ctrl or {}).get("progress")
        last = [0.0]

        def tick(final=False):
            now = time.monotonic()
            if callable(progress) and (final or PROGRESS_INTERVAL <= now - last[0]):
                last[0] = now
                progress({
                    "slot": transfer["slot"], "direction": transfer["direction"],
                    "count": transfer["count"], "total": transfer.get("total"),
                    "attempt": transfer["attempt"], "restarted": 1 < transfer["attempt"],
                })

        transfer["tick"] = tick
        transfer.owner = self
        return transfer

    # The feature knows its own records by identity, without keeping them.
    def _owns(self, transfer):
        return isinstance(transfer, _Transfer) and transfer.owner is self

    def _read(self, call, opts, ctrl, sink, mode):
        opts = opts or {}
        self._allowed(call)
        if opts.get("range") is not None and not _valid_range(opts["range"]):
            raise call["entity"]._entctx.make_error(
                "binary_range_invalid", "A range is { start, length } or { last }, in whole "
                "bytes, with length and last at least 1.")
        transfer = self._transfer(call, opts, ctrl)
        if opts.get("range") is not None:
            transfer["range"] = dict(opts["range"])
        transfer["acceptWhole"] = True is opts.get("acceptWhole")
        transfer["receive"] = lambda ctx, response: self._receive(ctx, response, transfer, sink,
                                                                  mode, ctrl)

        getattr(call["entity"], call["op"])(call["select"], dict(ctrl or {}, transfer=transfer))

        if "defer" != mode:
            self._finish(call, transfer)
        return transfer

    def _finish(self, call, transfer):
        transfer["tick"](True)
        self._record(call, transfer)

    def _record(self, call, transfer):
        if transfer.get("info") is not None:
            # A slot's info lives on its entity, as long as the entity does.
            entity = call["entity"]
            if getattr(entity, "_binary_info", None) is None:
                entity._binary_info = {}
            entity._binary_info[call["slot"]] = transfer["info"]

    def _receive(self, ctx, response, transfer, sink, mode, ctrl):
        try:
            expect = self._expect(ctx, response, transfer, mode)
        except BaseException:
            _cancel_body(response)
            raise

        chunks = self._verified(ctx, response, transfer, expect, ctrl)
        if "defer" == mode or sink is None:
            transfer["chunks"] = chunks
            transfer["cancel"] = lambda: (chunks.close(), _cancel_body(response))
            return

        try:
            out = sink(ctx, transfer)
        except BaseException:
            _cancel_body(response)
            raise
        try:
            for chunk in chunks:
                out.write(chunk)
            out.commit()
        except BaseException:
            out.abort()
            chunks.close()
            _cancel_body(response)
            raise

    # The checks an answer must pass before a byte of it is taken, and what
    # its body must then add up to.
    def _expect(self, ctx, response, transfer, mode):
        headers = getattr(response, "headers", None)
        status = getattr(response, "status", None)
        info = {"status": status}
        transfer["status"] = status
        transfer["info"] = info

        encoding = _essence(header_value(headers, "content-encoding"))
        encoded = "" != encoding and "identity" != encoding
        if encoded and self._options.get("identity") is not False:
            raise ctx.make_error("binary_type_unexpected", "The server answered a file compressed "
                                 "(content-encoding " + encoding + "), which a file transfer "
                                 "never decodes.")

        mtype = _essence(header_value(headers, "content-type"))
        if not _declared_type(ctx.point, mtype):
            raise ctx.make_error("binary_type_unexpected", "The server answered " +
                                 ("no media type" if "" == mtype else mtype) +
                                 " where the operation declares " +
                                 _essence(((ctx.point or {}).get("response") or {}).get("media")) + ".")
        info["type"] = mtype

        etag = header_value(headers, "etag")
        if "" != etag:
            info["etag"] = etag
        name = disposition_name(header_value(headers, "content-disposition"))
        if name is not None:
            info["name"] = name

        clen = header_value(headers, "content-length").strip()
        declared = int(clen) if re.fullmatch(r"\d+", clen) and not encoded else None
        length = declared
        rng = transfer.get("range")

        if 206 == status:
            m = re.fullmatch(r"bytes\s+(\d+)-(\d+)/(\d+|\*)",
                             header_value(headers, "content-range").strip(), re.I)
            first = None if m is None else int(m.group(1))
            lastbyte = None if m is None else int(m.group(2))
            total = None if m is None or "*" == m.group(3) else int(m.group(3))
            asked = False
            if m is not None and rng is not None:
                if rng.get("last") is not None:
                    asked = (lastbyte - first + 1 <= rng["last"]) if total is None else \
                        (lastbyte == total - 1 and lastbyte - first + 1 == min(rng["last"], total))
                else:
                    end = rng["start"] + rng["length"] - 1
                    asked = first == rng["start"] and first <= lastbyte and (
                        lastbyte == end or (total is not None and lastbyte == total - 1 and lastbyte < end))
            if not asked:
                raise ctx.make_error("binary_truncated",
                                     "The server answered part of a file where the whole was "
                                     "asked for." if rng is None else
                                     "The server answered a range other than the one asked for (" +
                                     _range_header(rng).replace("bytes=", "") + ").")
            length = lastbyte - first + 1
            info["range"] = {"start": first, "end": lastbyte}
            if total is not None:
                info["range"]["total"] = total
                info["size"] = total
        elif rng is not None and not transfer["acceptWhole"]:
            raise ctx.make_error("binary_range_ignored", "The server answered the whole file where "
                                 "a range was asked for; pass acceptWhole: True to take it.")
        elif declared is not None:
            info["size"] = declared

        transfer["total"] = length

        memory = "memory" == mode
        limit = (ctx.options or {}).get("maxBuffer")
        limit = limit if _whole(limit, 0) else 16777216
        if memory and length is not None and length > limit:
            raise ctx.make_error("binary_too_large", "response: body of " + str(length) +
                                 " bytes exceeds maxBuffer (" + str(limit) + " bytes)")

        offered = None if 206 == status else header_value(headers, "repr-digest")
        digest = offered_digest(header_value(headers, "content-digest")) or \
            (None if offered is None else offered_digest(offered))
        require = True is self._options.get("requireDigest")
        if digest is None and require:
            raise ctx.make_error("binary_digest_required", "The server offered no SHA-256 or "
                                 "SHA-512 digest, and this SDK requires one (option requireDigest).")
        if digest is not None:
            if self._plugins.get("digest") is None and require:
                raise ctx.make_error("binary_feature_inactive", "A digest cannot be verified "
                                     "without the binary feature's digest plugin, which this SDK "
                                     "does not have active.")
            info["digest"] = {"algorithm": digest["algorithm"], "verified": False}

        max_bytes = self._options.get("maxBytes")
        return {
            "length": length,
            "cap": limit if memory else
            (max_bytes if _whole(max_bytes, 0) else 1073741824) if length is None else None,
            "capName": "maxBuffer" if memory else "maxBytes",
            "digest": None if self._plugins.get("digest") is None else digest,
        }

    # The body's chunks, counted and hashed as they pass; the last read
    # fails when the count or the digest is not what the answer declared.
    def _verified(self, ctx, response, transfer, expect, ctrl):
        hasher = None if expect["digest"] is None else \
            self._plugins["digest"].hasher(expect["digest"]["algorithm"])
        transfer["attempt"] += 1
        transfer["count"] = 0

        for chunk in _body_chunks(response):
            if _signalled(ctrl):
                raise ctx.make_error("request_aborted", "request: aborted by the caller's signal")
            transfer["count"] += len(chunk)
            if expect["length"] is not None and expect["length"] < transfer["count"]:
                raise ctx.make_error("binary_truncated", "The server sent more than the " +
                                     str(expect["length"]) + " bytes it declared.")
            if expect["cap"] is not None and expect["cap"] < transfer["count"]:
                raise ctx.make_error("binary_too_large", "response: body is longer than " +
                                     expect["capName"] + " (" + str(expect["cap"]) + " bytes)")
            if hasher is not None:
                hasher.update(chunk)
            transfer["tick"]()
            yield chunk
            if _signalled(ctrl):
                raise ctx.make_error("request_aborted", "request: aborted by the caller's signal")

        if expect["length"] is not None and transfer["count"] != expect["length"]:
            raise ctx.make_error("binary_truncated", "The server sent " + str(transfer["count"]) +
                                 " of the " + str(expect["length"]) + " bytes it declared.")

        if hasher is not None:
            if base64.b64encode(hasher.digest()).decode("ascii") != expect["digest"]["value"]:
                raise ctx.make_error("binary_digest_mismatch", "The file does not match its " +
                                     expect["digest"]["algorithm"] + " digest.")
            transfer["info"]["digest"]["verified"] = True

    def _upload_digest(self, call, source, algorithm):
        plugin = self._plugin(call, "digest", "put() with a digest")
        ctx = call["entity"]._entctx
        hasher = plugin.hasher(algorithm)
        if hasher is None:
            raise ctx.make_error("binary_source_refused", "A digest is sha-256 or sha-512.")
        src = source if is_source(source) else \
            call["entity"]._client.binary.bytes(source) if is_bytes(source) or isinstance(source, str) \
            else None
        if src is None or not src.replayable or is_stream(source):
            raise ctx.make_error("binary_source_refused", "A digest is sent only for a source "
                                 "that can be read twice: bytes or a file.")
        for chunk in src.open(ctx):
            hasher.update(to_bytes(chunk))
        return algorithm + "=:" + base64.b64encode(hasher.digest()).decode("ascii") + ":"
