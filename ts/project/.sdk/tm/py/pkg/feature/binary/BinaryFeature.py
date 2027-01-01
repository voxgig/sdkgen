# ProjectName SDK binary feature

from __future__ import annotations
import base64
import copy
import inspect
import re
import threading
import time
import unicodedata
import weakref
from urllib.parse import unquote

from projectname_sdk.feature.base_feature import ProjectNameBaseFeature
from projectname_sdk.feature.binary.BinarySession import (
    BinarySessions, session_answer, session_plugin)
from projectname_sdk.core.binary_source import is_bytes, is_source, is_stream, to_bytes
from projectname_sdk.core.response import let_go
from projectname_sdk.utility.media import RAW_BODY, header_value, retry_after_ms
from projectname_sdk.utility.option import OPTION, feature_path, option
from projectname_sdk.utility.transfer import (
    MAX_SAFE_INTEGER, answered_file, body_failure, cancel_body, content_coding, content_range,
    cut_utf8, header_integer, length_failure, numeric_option, range_answered, transfer_limits)


PROGRESS_INTERVAL = 0.1

ATTEMPTS = 5

# A lock waits no longer than this, in milliseconds.
_MAX_WAIT = int(threading.TIMEOUT_MAX * 1000)

DIGESTS = ("sha-512", "sha-256")

# Controls (C0, C1), line and paragraph separators, format characters (the
# bidirectional and zero-width ones among them), and the characters a file
# system reserves.
_RESERVED = re.compile(r"^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)", re.I)
_TRAILING = re.compile(r"[. ]+$")


def _unsafe(ch):
    return ch in ':*?"<>|  ' or ord(ch) < 0x20 or 0x7f <= ord(ch) <= 0x9f or \
        "Cf" == unicodedata.category(ch)


# The name a server gives a file, made safe to join to a directory: its base
# name, without control or reserved characters, never a dotfile, `.` or `..`.
def safe_name(name):
    if not isinstance(name, str):
        return None
    base = re.split(r"[\\/]", name)[-1]
    base = "".join(ch for ch in base if not _unsafe(ch))
    base = _TRAILING.sub("", base.lstrip("."))
    if "" == "".join(ch for ch in base if "." != ch and not ch.isspace()):
        return None
    if _RESERVED.match(base):
        base = "_" + base
    return cut_utf8(base, 255)


# The parameters after a Content-Disposition type, by lowercased name: each
# value a token or a quoted string, so a quoted value never holds a
# parameter. The first of a repeated name counts.
def _disposition_params(header):
    params = {}
    at = header.find(";")
    while 0 <= at:
        eq = header.find("=", at + 1)
        semi = header.find(";", at + 1)
        if eq < 0:
            break
        if 0 <= semi < eq:
            at = semi
            continue
        name = header[at + 1:eq].strip().lower()
        i = eq + 1
        while i < len(header) and header[i] in " \t":
            i += 1
        if i < len(header) and '"' == header[i]:
            value = []
            i += 1
            while i < len(header) and '"' != header[i]:
                if "\\" == header[i] and i + 1 < len(header):
                    i += 1
                value.append(header[i])
                i += 1
            value = "".join(value)
            at = header.find(";", i)
        else:
            at = header.find(";", i)
            value = header[i:None if at < 0 else at].strip()
        params.setdefault(name, value)
    return params


_EXT_VALUE = re.compile(r"utf-8'[^']*'(.*)", re.I | re.S)


# RFC 6266: an extended `filename*` wins over a plain `filename`, unless it
# does not decode (a bad escape, or bytes that are not UTF-8).
def disposition_name(header):
    params = _disposition_params(header or "")
    ext = _EXT_VALUE.fullmatch(params.get("filename*", ""))
    if ext is not None:
        try:
            if re.search(r"%(?![0-9A-Fa-f]{2})", ext.group(1)) is None:
                return safe_name(unquote(ext.group(1), errors="strict"))
        except UnicodeDecodeError:
            pass
    return safe_name(params.get("filename"))


_DIGEST_ITEM = re.compile(r"^\s*([a-z0-9-]+)\s*=\s*(.*?)\s*$", re.I)

_DIGEST_VALUE = re.compile(
    r":(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):")


# Digest fields: the strongest SHA-2 digest offered, if any. An offered
# SHA-2 value that is not `:<base64>:` fails closed: it is answered as
# invalid, never as no digest. The last of a repeated key counts.
def offered_digest(header):
    found = {}
    for item in (header or "").split(","):
        m = _DIGEST_ITEM.match(item)
        if m is not None:
            found[m.group(1).lower()] = m.group(2)
    offered = [alg for alg in DIGESTS if alg in found]
    bad = next((alg for alg in offered if _DIGEST_VALUE.fullmatch(found[alg]) is None), None)
    if bad is not None:
        return {"algorithm": bad, "value": "", "invalid": True}
    if not offered:
        return None
    return {"algorithm": offered[0], "value": found[offered[0]][1:-1]}


def _range_header(rng):
    if rng.get("last") is not None:
        return "bytes=-" + str(rng["last"])
    return "bytes=" + str(rng["start"]) + "-" + str(rng["start"] + rng["length"] - 1)


def _whole(n, least):
    return isinstance(n, int) and not isinstance(n, bool) and least <= n <= MAX_SAFE_INTEGER


def _valid_range(rng):
    if not isinstance(rng, dict):
        return False
    if rng.get("last") is not None:
        return _whole(rng["last"], 1) and rng.get("start") is None and rng.get("length") is None
    return _whole(rng.get("start"), 0) and _whole(rng.get("length"), 1) and \
        rng["start"] <= MAX_SAFE_INTEGER - rng["length"] + 1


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
    let_go(getattr(response, "stream", None), getattr(response, "body", None))


# An upload whose body went from memory counts its bytes as sent once the
# answer arrives, before anything records the count.
def _sent(transfer):
    if 0 == transfer["attempt"]:
        transfer["attempt"] = 1
        transfer["count"] = transfer.get("total") or 0


# A report to the caller never changes the transfer it reports on: what it
# raises is dropped, and a coroutine it returns is closed, never awaited.
def _report(progress, state):
    try:
        answer = progress(state)
        if inspect.iscoroutine(answer):
            answer.close()
    except Exception:
        pass


# A stream() completes its operation before it is read, so a failure while
# it is read takes the operation's prefix here, as any other call's does.
def _reported(ctx, chunks):
    op = getattr(getattr(ctx, "op", None), "name", None)
    prefix = "ProjectNameSDK: " + (op if op and "_" != op else "unknown operation") + ": "
    try:
        yield from chunks
    except Exception as err:
        message = str(err)
        if getattr(err, "code", None) and not message.startswith(prefix):
            err.msg = prefix + message
            err.args = (err.msg,)
        raise


def _signalled(ctrl):
    signal = (ctrl or {}).get("signal")
    return signal is not None and signal.is_set()


# A resume's own transfer fields, out of reach of a caller's options.
_RESUMING = object()


# What the resume plugin's loop needs of this module.
RESUME_ENV = {"body_chunks": _body_chunks, "cancel_body": _cancel_body,
              "offered_digest": offered_digest, "header_value": header_value}


# A transfer record: plain data, marked with the feature that made it.
class _Transfer(dict):
    owner = None


# A token, in a holder that each slot which keeps the same upload session
# shares: what ends the session empties it.
class _Kept:
    token = None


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
        self._sessions = BinarySessions(self)
        # The holder of each upload session at a link, by its URL.
        self._open = {}

    def init(self, ctx, options):
        # The config imports the plugins, so it is read once the feature runs.
        from projectname_sdk.config import FEATURE_PLUGINS
        self._options = options or {}
        self.active = True is self._options.get("active")
        self._plugins = {getattr(p, "name", None): p for p in (FEATURE_PLUGINS.get(self.name) or [])}
        if self.active and ctx.client is not None:
            ctx.client._binary = self

    # What an active plugin adds to the client's `binary`.
    def source(self, kind):
        if "abort" == kind:
            return getattr(self._plugins.get("indirect"), "abort", None)
        plugin = self._plugins.get({"stream": "stream", "path": "fs", "link": "indirect"}.get(kind))
        return None if plugin is None else plugin.source

    # How an upload session at a link is spoken, where this SDK has its dialect.
    def _spoken(self, dialect):
        return getattr(self._plugins.get(session_plugin(dialect)), "link", None)

    # An upload session entity's driver: send(), token() and resume().
    def session(self, entity, sdef):
        return self._sessions.driver(entity, sdef)

    def info(self, entity, slot):
        info = (getattr(entity, "_binary_info", None) or {}).get(slot)
        return None if info is None else copy.deepcopy(info)

    def token(self, entity, slot):
        held = (getattr(entity, "_binary_tokens", None) or {}).get(slot)
        return None if held is None or held["kept"].token is None else \
            copy.deepcopy(dict(held["kept"].token, **held["own"]))

    # The slot's last kept partial, a convenience: the call that kept it also
    # has it on its error. It lives on its entity, as info does. `own` is what
    # of a token is this slot's, whoever filled its holder.
    def _keep_token(self, entity, slot, token, kept=None, own=None):
        kept = _Kept() if kept is None else kept
        kept.token = token
        if getattr(entity, "_binary_tokens", None) is None:
            entity._binary_tokens = {}
        entity._binary_tokens[slot] = {"kept": kept, "own": own or {}}

    # An upload session's token, which its URL alone finds again. One that is
    # `begun`, so of bytes that this call has not sent, gives way to any that is
    # there, which may hold their digest. A holder that no slot has any more is
    # let go as the next session opens.
    def _keep_session(self, entity, slot, token, begun=False):
        held = self._open.get(token["url"])
        kept = None if held is None else held()
        if kept is None:
            for url, one in list(self._open.items()):
                if one() is None:
                    self._open.pop(url, None)
            kept = _Kept()
            self._open[token["url"]] = weakref.ref(kept)
        own = {name: token[name] for name in ("entity", "slot", "match", "completes")
               if token.get(name) is not None}
        self._keep_token(entity, slot, kept.token if begun and kept.token is not None else token,
                         kept, own)

    def _drop_session(self, url):
        held = self._open.pop(url, None)
        kept = None if held is None else held()
        if kept is not None:
            kept.token = None

    # A call forgets the slot's token only when it is that call's own partial.
    def _drop_token(self, entity, slot, part):
        slots = getattr(entity, "_binary_tokens", None)
        held = None if slots is None else slots.get(slot)
        if held is not None and (held["kept"].token or {}).get("part") == part:
            del slots[slot]

    # A plain operation that moves bytes is held to the switches too; a
    # transfer of this feature's also gets its headers. By a link, those of the
    # file are the leg's, and this request is only the one that asks for it.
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

        for name, value in ((transfer.get("session") or {}).get("headers") or {}).items():
            put(str(name).lower(), value)

        if "link" == transfer.get("via"):
            transfer["before"](ctx)
        elif "read" == transfer["direction"]:
            for name, value in self._file_headers(transfer).items():
                put(name, value)
        elif transfer.get("reprDigest") is not None:
            put("repr-digest", transfer["reprDigest"])

        if transfer.get("ifMatch") is not None:
            put("if-match", transfer["ifMatch"])
        if transfer.get("ifNoneMatch") is not None:
            put("if-none-match", transfer["ifNoneMatch"])

    # What a request for a file asks of it: a part, unchanged, uncoded.
    def _file_headers(self, transfer):
        headers = {}
        if transfer.get("range") is not None:
            headers["range"] = _range_header(transfer["range"])
        if self._options.get("identity") is not False:
            headers["accept-encoding"] = "identity"
        if transfer.get("ifRange") is not None:
            headers["if-range"] = transfer["ifRange"]
        return headers

    def PreDone(self, ctx):
        transfer = getattr(ctx, "transfer", None)
        session_answer(transfer, None if ctx.result is None else ctx.result.headers)
        self._sessions.done(ctx)
        if not self._owns(transfer) or "write" != transfer["direction"] or \
                "link" == transfer.get("via"):
            return
        _sent(transfer)
        self._stored(transfer, ctx.result)

    # What an upload's answer says of the stored version.
    def _stored(self, transfer, answer):
        info = {"status": getattr(answer, "status", None), "size": transfer["count"]}
        etag = header_value(getattr(answer, "headers", None), "etag")
        if "" != etag:
            info["etag"] = etag
        transfer["status"] = info["status"]
        transfer["info"] = info

    def bytes(self, call, opts=None, ctrl=None):
        transfer = self._read(call, opts, ctrl, lambda _ctx, into: _MemorySink(into), "memory")
        return transfer.get("bytes") or b""

    # Where a slot's bytes move, as its link states it; none of them moves.
    def link(self, call, opts=None, ctrl=None):
        self._allowed(call)
        transfer = self._transfer(call, opts, ctrl)
        self._plugins["indirect"].show(self, call, opts, ctrl, transfer)
        return transfer.get("stated")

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
        resume = self._resume_from(call, opts)
        file = plugin.target(call["entity"]._entctx, path, overwrite)
        kept = None if resume is None else \
            plugin.resume_part(call["entity"]._entctx, file, resume["token"])
        try:
            self._read(call, opts if resume is None else resume["opts"], ctrl,
                       lambda ctx, _t: plugin.sink(ctx, file, overwrite, kept), "sink")
        finally:
            if kept is not None:
                kept.close()
        return call["entity"]

    # A save asked to continue a kept partial: its token checked against
    # this call, and the request it makes, from the offset, only if unchanged.
    def _resume_from(self, call, opts):
        if (opts or {}).get("resume") is None:
            return None
        plugin = self._plugin(call, "resume", "save() with a resume token")
        token = plugin.check(call["entity"]._entctx, opts["resume"], {
            "entity": call["entity"].get_name(), "match": call["entity"].match_get(),
            "slot": call["slot"], "url": getattr(call["entity"], "_url", None)})
        resumed = dict(opts, range={"start": token["offset"], "length": token["size"] - token["offset"]},
                       acceptWhole=True)
        resumed[_RESUMING] = {"ifRange": token["etag"], "resumeFrom": token}
        return {"token": token, "opts": resumed}

    def save_into(self, call, directory, opts=None, ctrl=None):
        plugin = self._plugin(call, "fs", "save_into()")
        self._allowed(call)
        if (opts or {}).get("resume") is not None:
            raise call["entity"]._entctx.make_error(
                "binary_resume_invalid", "save_into() takes no resume token: resume with save() and "
                "the path the partial belongs to.")
        into = plugin.directory(call["entity"]._entctx, directory)

        def sink(ctx, transfer):
            given = transfer["info"].get("name")
            name = given or safe_name((opts or {}).get("name"))
            if name is None:
                raise ctx.make_error("binary_path_refused", "The server gave no usable file name, "
                                     "and save_into() was given none in its name option.")
            # overwrite is the caller's say over the caller's own name only.
            overwrite = given is None and True is (opts or {}).get("overwrite")
            try:
                file = plugin.target(ctx, plugin.inside(ctx, into, name), overwrite)
            except Exception as err:
                if given is not None and "binary_exists" == getattr(err, "code", None):
                    raise ctx.make_error("binary_exists", 'The server named the file "' + name +
                                         '", and a file of that name exists: a name the server '
                                         "gives never replaces a file.") from None
                raise
            return plugin.sink(ctx, file, overwrite)

        self._read(call, opts, ctrl, sink, "sink")
        return call["entity"]

    def put(self, call, source, opts=None, ctrl=None):
        opts = opts or {}
        self._allowed(call)
        transfer = self._transfer(call, opts, ctrl)
        if call.get("filed") is not None:
            self._plugins["indirect"].write(self, call, source, opts, ctrl, transfer)
            self._finish(call, transfer)
            return call["entity"]
        transfer["total"] = source.size if is_source(source) else \
            len(to_bytes(source)) if is_bytes(source) or isinstance(source, str) else None

        if opts.get("digest") is not None:
            transfer["reprDigest"] = self._upload_digest(call, source, opts["digest"])

        getattr(call["entity"], call["op"])(dict(call["select"], **{RAW_BODY: source}),
                                            dict(ctrl or {}, transfer=transfer))

        _sent(transfer)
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
        if "read" == call["direction"]:
            transfer["ready"] = lambda ctx, method, ask: self._ready(ctx, transfer, method, ask)
        progress = (ctrl or {}).get("progress")
        last = [0.0]

        def tick(final=False):
            now = time.monotonic()
            if callable(progress) and (final or PROGRESS_INTERVAL <= now - last[0]):
                last[0] = now
                part = transfer.get("part")
                _report(progress, {
                    "slot": transfer["slot"], "direction": transfer["direction"],
                    "count": transfer["count"], "total": transfer.get("total"),
                    "attempt": transfer["attempt"], **({} if part is None else {"part": part}),
                    "restarted": 1 < transfer["attempt"] if transfer.get("restarted") is None else
                    transfer["restarted"],
                })

        transfer["tick"] = tick
        transfer.owner = self
        return transfer

    # The API answers for a file that is still to be made with status 202 and a
    # time to wait. A GET is then sent again, after `idle` at the latest, and in
    # one call fewer times than `attempts`.
    def _ready(self, ctx, transfer, method, ask):
        attempts = numeric_option(self._options.get("attempts"), ATTEMPTS, 1)
        while True:
            answer, err = ask()
            asked = isinstance(answer, dict) and 202 == answer.get("status") and \
                "GET" == str(method or "GET").upper()
            wait = retry_after_ms(header_value(answer.get("headers"), "retry-after"),
                                  time.time() * 1000) if asked else None
            waits = 1 + transfer.get("waits", 0)
            if err is not None or wait is None or attempts <= waits:
                return answer, err
            transfer["waits"] = waits
            cancel_body(answer)
            if self._pause(ctx, wait, getattr(ctx.ctrl, "signal", None)):
                return None, ctx.make_error("request_aborted",
                                            "request: aborted by the caller's signal")

    # Waits as long as an answer asks, after `idle` at the latest: True where the
    # call was given up on.
    def _pause(self, ctx, wait, signal):
        idle = transfer_limits(ctx)[1]
        return self._wait(min(wait, idle or _MAX_WAIT, _MAX_WAIT), None, signal)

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
        transfer.update(opts.get(_RESUMING) or {})
        transfer["acceptWhole"] = True is opts.get("acceptWhole")
        transfer["keepPartial"] = True is opts.get("keepPartial")
        if "defer" == mode:
            transfer["streamed"] = True
        transfer["receive"] = lambda ctx, response: self._receive(ctx, response, transfer, sink,
                                                                  mode, ctrl)

        if call.get("filed") is not None:
            self._plugins["indirect"].read(self, call, opts, ctrl, transfer)
        else:
            getattr(call["entity"], call["op"])(call["select"], dict(ctrl or {}, transfer=transfer))

        if "defer" != mode:
            self._finish(call, transfer)
        return transfer

    def _finish(self, call, transfer):
        self._record(call, transfer)
        transfer["tick"](True)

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
            transfer["chunks"] = _reported(ctx, chunks)
            transfer["cancel"] = lambda: (chunks.close(), _cancel_body(response))
            return

        try:
            out = sink(ctx, transfer)
        except BaseException:
            _cancel_body(response)
            raise

        # A sink that can be kept is resumed through, where the plugin is.
        resume = self._plugins.get("resume")
        if resume is not None and callable(getattr(out, "keep", None)):
            chunks.close()
            return resume.receive(self, RESUME_ENV, ctx, response, transfer, expect, out)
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

        # Only a 200, or a 206 to a range, carries the file; any other answer
        # is its status's error, before a sink exists.
        if status not in (200, 206):
            err = ctx.make_error("request_status", "request: " + str(status) + ": " +
                                 str(getattr(response, "status_text", "") or ""))
            err.status = status
            raise err

        info["type"] = answered_file(ctx, headers, self._options.get("identity") is not False,
                                     transfer.get("media"))
        encoded = "" != content_coding(headers)

        etag = header_value(headers, "etag")
        if "" != etag:
            info["etag"] = etag
        name = disposition_name(header_value(headers, "content-disposition"))
        if name is not None:
            info["name"] = name

        declared, unfit = (None, False) if encoded else header_integer(headers, "content-length")
        if unfit:
            raise ctx.make_error("binary_too_large", "response: body declares a length that does "
                                 "not fit a safe integer")
        length = declared
        rng = transfer.get("range")

        if 206 == status:
            answered = content_range(header_value(headers, "content-range"))
            if not range_answered(rng, answered):
                if transfer.get("resumeFrom") is not None:
                    raise ctx.make_error("binary_resume_invalid", "The resume token does not fit this "
                                         "download: the server answered a range other than the rest "
                                         "of the file.")
                raise ctx.make_error("binary_truncated",
                                     "The server answered part of a file where the whole was "
                                     "asked for." if rng is None else
                                     "The server answered a range other than the one asked for (" +
                                     _range_header(rng).replace("bytes=", "") + ").")
            length = answered["last"] - answered["first"] + 1
            info["range"] = {"start": answered["first"], "end": answered["last"]}
            if answered["total"] is not None:
                info["range"]["total"] = answered["total"]
                info["size"] = answered["total"]
        elif rng is not None and not transfer["acceptWhole"]:
            raise ctx.make_error("binary_range_ignored", "The server answered the whole file where "
                                 "a range was asked for; pass acceptWhole: True to take it.")
        elif declared is not None:
            info["size"] = declared

        transfer["total"] = length

        memory = "memory" == mode
        limit = numeric_option(option(ctx, OPTION["limit.buffer"]), 16777216)
        if memory and length is not None and length > limit:
            raise ctx.make_error("binary_too_large", "response: body of " + str(length) +
                                 " bytes exceeds " + OPTION["limit.buffer"]["path"] + " (" +
                                 str(limit) + " bytes)")

        # Of the whole file: what its link states, and a Repr-Digest.
        whole = 200 == status
        named = (transfer.get("digest") if whole else None) or \
            offered_digest(header_value(headers, "content-digest")) or \
            (offered_digest(header_value(headers, "repr-digest")) if whole else None)
        # Both digest fields cover the coded bytes (RFC 9530), and a coded
        # answer reaches the SDK decoded: neither can be compared.
        digest = None if encoded else named
        if digest is not None and digest.get("invalid"):
            raise ctx.make_error("binary_digest_mismatch", "The server's " + digest["algorithm"] +
                                 " digest is not a base64 value.")
        require = True is self._options.get("requireDigest")
        # A resume's partial answer: the plugin asks for a digest of the whole file.
        resuming = 206 == status and transfer.get("resumeFrom") is not None
        if digest is None and require and not resuming:
            raise ctx.make_error("binary_digest_required", "The server answered a coded file, "
                                 "whose digest cannot be verified, and this SDK requires one "
                                 "(option " + feature_path("binary", "requireDigest") + ")."
                                 if encoded else
                                 "The server offered no SHA-256 or SHA-512 digest, and this SDK "
                                 "requires one (option " + feature_path("binary", "requireDigest") +
                                 ").")
        if encoded and named is not None and not named.get("invalid"):
            info["digest"] = {"algorithm": named["algorithm"], "verified": False, "reason": "coded"}
        if digest is not None:
            if self._plugins.get("digest") is None and require:
                raise ctx.make_error("binary_feature_inactive", "A digest cannot be verified "
                                     "without the binary feature's digest plugin, which this SDK "
                                     "does not have active.")
            info["digest"] = {"algorithm": digest["algorithm"], "verified": False}

        return {
            "length": length,
            "cap": limit if memory else
            numeric_option(self._options.get("maxBytes"), 1073741824) if length is None else None,
            "capName": OPTION["limit.buffer"]["path"] if memory else
            feature_path("binary", "maxBytes"),
            "digest": None if self._plugins.get("digest") is None else digest,
            "coded": encoded,
        }

    # The body's chunks, counted and hashed as they pass; the last read
    # fails when the count or the digest is not what the answer declared.
    def _verified(self, ctx, response, transfer, expect, ctrl):
        hasher = None if expect["digest"] is None else \
            self._plugins["digest"].hasher(expect["digest"]["algorithm"])
        transfer["attempt"] += 1
        transfer["count"] = 0

        body = _body_chunks(response)
        try:
            while True:
                if _signalled(ctrl):
                    raise ctx.make_error("request_aborted", "request: aborted by the caller's signal")
                try:
                    chunk = next(body)
                except StopIteration:
                    if _signalled(ctrl):
                        raise ctx.make_error("request_aborted",
                                             "request: aborted by the caller's signal") from None
                    break
                except Exception as err:
                    if _signalled(ctrl):
                        raise ctx.make_error("request_aborted",
                                             "request: aborted by the caller's signal") from None
                    raise body_failure(ctx, err, transfer["count"], expect["length"])
                transfer["count"] += len(chunk)
                more = length_failure(ctx, transfer["count"], expect["length"], False)
                if more is not None:
                    raise more
                if expect["cap"] is not None and expect["cap"] < transfer["count"]:
                    raise ctx.make_error("binary_too_large", "response: body is longer than " +
                                         expect["capName"] + " (" + str(expect["cap"]) + " bytes)")
                if hasher is not None:
                    hasher.update(chunk)
                transfer["tick"]()
                yield chunk
        finally:
            body.close()

        short = length_failure(ctx, transfer["count"], expect["length"], True)
        if short is not None:
            raise short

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
