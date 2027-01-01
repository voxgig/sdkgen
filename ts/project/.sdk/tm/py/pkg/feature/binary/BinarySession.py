# ProjectName SDK binary feature: upload sessions
#
# send() is a loop over the entity's own operations, reading the offset and
# appending from it in chunks, each one run of the pipeline; the dialect's
# plugin, read from the feature's plugin table, says what goes on the wire.

from __future__ import annotations
import base64
import hashlib
import re
import time
from urllib.parse import urljoin, urlsplit

from projectname_sdk.core.binary_source import BinarySourceBase, is_bytes, is_source, to_bytes
from projectname_sdk.core.control import signal_set
from projectname_sdk.utility.media import RAW_BODY, header_value
from projectname_sdk.utility.origin import api_origin, server_url
from projectname_sdk.utility.transfer import (
    MAX_SAFE_INTEGER, capability_forms, numeric_option, transfer_hosts, transfer_origin)


PLUGIN = {"tus": "session-tus", "ietf": "session-rufh"}

CHUNK = 8388608

ATTEMPTS = 5

PROGRESS_INTERVAL = 0.1

TOKEN = "session"

# The least a server may hold an append to while more than that is left.
APPEND_FLOOR = 1024

DIGEST = re.compile(r"[A-Za-z0-9+/]{43}=")

# What a plugin answers for a value past a safe integer.
_UNFIT = object()


def _whole(n, least=0):
    return isinstance(n, int) and not isinstance(n, bool) and least <= n <= MAX_SAFE_INTEGER


def _scalar(value):
    return value is None or isinstance(value, (str, int, float, bool))


# A plugin's (value, unfit) reading of a header, as one value.
def _told(pair):
    value, unfit = pair
    return _UNFIT if unfit else value


# SHA-256 where the runtime has it; without it a session keeps no digest.
def _sha256():
    try:
        return hashlib.sha256()
    except (AttributeError, ValueError):
        return None


def _gone(ctx, status):
    err = ctx.make_error("binary_session_expired", "The upload session is gone (HTTP " +
                         str(status) + "): it expired or was abandoned; open a new one.")
    err.status = status
    return err


def _conflict(ctx, why):
    err = ctx.make_error("binary_session_conflict", "The session " + why + ".")
    err.status = 409
    return err


def _unfit(ctx):
    return _conflict(ctx, "answered an offset or a length that does not fit a safe integer")


def _spent(ctx):
    return ctx.make_error("binary_source_spent", "A stream source is read once: an append that "
                          "failed after its bytes left cannot be sent again. Send a source that "
                          "can be read again (bytes or a file) to resume.")


def _status(err):
    status = getattr(err, "status", None)
    return status if isinstance(status, int) and not isinstance(status, bool) else -1


def _origin(url):
    try:
        parts = urlsplit(url)
        if not parts.hostname:
            return None
        scheme, host, port = transfer_origin(parts)
        return scheme + "://" + host + ":" + str(port)
    except ValueError:
        return None


# The URL is on an origin the entity's operations go to: the client's base, or
# a server one of them declares.
def _own_origin(ctx, entity, url):
    ops = (((ctx.config or {}).get("entity") or {}).get(entity) or {}).get("op") or {}
    servers = [server for op in ops.values() for point in op.get("points") or []
               for server in point.get("servers") or []]
    return api_origin(ctx, url, {"origins": [server_url(ctx, server)["url"] for server in servers]})


# The API's own origin, or a host the hosts option names.
def _reachable(ctx, own, url):
    if own:
        return True
    parts = urlsplit(url)
    hosts = transfer_hosts(ctx)
    return (parts.hostname or "").lower() in hosts or parts.netloc.lower() in hosts


def _close(it):
    close = getattr(it, "close", None)
    if callable(close):
        try:
            close()
        except Exception:
            pass


# A running SHA-256 of a source's bytes from its start: `base` holds the
# bytes the server has acknowledged, `run` those read in order beyond them.
class _Prefix:
    def __init__(self, hasher):
        self._base = hasher
        self._run = hasher.copy()
        self.at = 0
        self._run_at = 0

    def feed(self, at, chunk):
        if at <= self._run_at < at + len(chunk):
            self._run.update(chunk[self._run_at - at:])
            self._run_at = at + len(chunk)

    # The digest moves to a stated offset; False when the bytes up to it
    # cannot be read again.
    def settle(self, ctx, cursor, offset):
        if offset != self._run_at:
            if not cursor.replayable:
                return False
            start = 0 if offset < self.at else self.at
            self._run = _sha256() if 0 == start else self._base.copy()
            self._run_at = start
            if self._run_at < offset:
                chunks = cursor.source.open_at(ctx, start)
                try:
                    for chunk in chunks:
                        part = to_bytes(chunk)[:max(0, offset - self._run_at)]
                        self._run.update(part)
                        self._run_at += len(part)
                        if offset <= self._run_at:
                            break
                finally:
                    _close(chunks)
            if offset != self._run_at:
                return False
        self._base = self._run.copy()
        self.at = offset
        return True

    def digest(self):
        return base64.b64encode(self._base.copy().digest()).decode("ascii")


# The bytes of a source from an offset, one attempt each. A source that can
# be read again opens there afresh; a stream is read once, by every slice in
# turn, and is spent the moment a slice it fed fails.
class _SourceCursor:
    def __init__(self, source):
        self.source = source
        self.prefix = None
        self.failed = False
        self._reader = None
        self._pending = None
        self._at = 0

    @property
    def replayable(self):
        return True is self.source.replayable

    def slice(self, start, length):
        return _SliceSource(self, start, length, self.source.type)

    # No append reads a source that declares no bytes: what it gives is seen
    # here.
    def check_empty(self, ctx):
        if self.source.size != 0:
            return
        for _chunk in self.source.open_at(ctx, 0):
            pass
        if not self.replayable:
            self._reader = iter(())

    def read(self, ctx, start, length):
        left = length
        if self.replayable:
            if 0 < left:
                chunks = self.source.open_at(ctx, start)
                try:
                    for chunk in chunks:
                        chunk = to_bytes(chunk)
                        part = chunk[:left] if len(chunk) > left else chunk
                        if self.prefix is not None:
                            self.prefix.feed(start + length - left, part)
                        left -= len(part)
                        yield part
                        if left <= 0:
                            break
                finally:
                    _close(chunks)
        else:
            if self._reader is None:
                self._reader = iter(self.source.open_at(ctx, start))
                self._at = start
            if self.failed or start != self._at:
                raise _spent(ctx)
            while 0 < left:
                chunk, self._pending = self._pending, None
                if chunk is None:
                    try:
                        chunk = to_bytes(next(self._reader))
                    except StopIteration:
                        break
                if len(chunk) > left:
                    chunk, self._pending = chunk[:left], chunk[left:]
                left -= len(chunk)
                if self.prefix is not None:
                    self.prefix.feed(self._at, chunk)
                self._at += len(chunk)
                yield chunk
        if 0 < left:
            raise ctx.make_error("binary_source_refused", "The source ended " + str(left) +
                                 " bytes before the size the session was given.")

    # The caller's source is let go: a stream closed, a file closed.
    def release(self):
        reader, self._reader = self._reader, None
        self.failed = True
        if reader is not None:
            _close(reader)
        release = getattr(self.source, "release", None)
        if callable(release):
            try:
                release()
            except Exception:
                pass


# One append's share of a source. It has no release of its own, so the end
# of one append's body never lets the caller's stream go.
class _SliceSource(BinarySourceBase):
    kind = "bytes"

    def __init__(self, cursor, start, length, mtype):
        super().__init__({"type": mtype})
        self._cursor = cursor
        self._start = start
        self._length = length

    @property
    def size(self):
        return self._length

    @property
    def replayable(self):
        return self._cursor.replayable

    def open_at(self, ctx, offset):
        return self._cursor.read(ctx, self._start + offset, self._length - offset)


# The record a session transfer's answer leaves for the driver.
def session_answer(transfer, headers):
    session = transfer.get("session") if isinstance(transfer, dict) else None
    if isinstance(session, dict):
        session["answer"] = {str(k).lower(): str(v) for k, v in (headers or {}).items()} \
            if isinstance(headers, dict) else {}


# An upload session's driver: send(), token() and resume() of a session
# entity, over the entity's own operations.
class BinarySessions:
    def __init__(self, feature, report):
        self._feature = feature
        self._report = report

    # What the SDK knows of one session lives on its entity instance, as the
    # feature's slot records do: it goes when the instance does.
    def state(self, entity):
        state = getattr(entity, "_binary_session_state", None)
        if state is None:
            state = {}
            entity._binary_session_state = state
        return state

    def driver(self, entity, sdef):
        return {
            "send": lambda source, opts=None, ctrl=None: self.send(entity, sdef, source, opts, ctrl),
            "token": lambda: self.token(entity, sdef),
            "resume": lambda token: self.resume(entity, sdef, token),
        }

    # A create of a session entity says where the session is.
    def done(self, ctx):
        entity = getattr(ctx, "entity", None)
        result = getattr(ctx, "result", None)
        if "create" != getattr(getattr(ctx, "op", None), "name", None) or \
                not callable(getattr(entity, "_binary_session", None)) or \
                result is None or result.ok is False:
            return
        state = self.state(entity)
        url = str(getattr(getattr(ctx, "spec", None), "url", "") or "")
        origin = _origin(url)
        if origin is None:
            return
        state["origin"] = origin
        location = header_value(result.headers, "location")
        if "" != location:
            state["location"] = urljoin(url, location)
            # The session keeps this URL, so its mask outlives the call that met it.
            if _origin(state["location"]) != origin:
                self._capability(ctx, {"url": state["location"]})

    def token(self, entity, sdef):
        state = self.state(entity)
        record = entity.data_get() or {}
        match = {} if record.get("id") is None else {"id": record["id"]}
        match.update(entity.match_get() or {})
        # resume() takes no list and no map in a token's match.
        match = {name: val for name, val in match.items() if _scalar(val)}
        token = {
            "binary$": TOKEN,
            "entity": entity.get_name(),
            "dialect": sdef["dialect"],
            "match": match,
            "offset": state["offset"] if _whole(state.get("offset")) else 0,
        }
        size = state["size"] if _whole(state.get("size")) else \
            record["size"] if _whole(record.get("size")) else None
        if size is not None:
            token["size"] = size
        if state.get("location") is not None:
            token["url"] = state["location"]
        if state.get("sha256") is not None and _whole(state.get("offset")):
            token["sha256"] = state["sha256"]
        if state.get("refused") is not None:
            token["refused"] = state["refused"]
        self._capability(entity._entctx, token)
        return token

    def resume(self, entity, sdef, token):
        ctx = entity._entctx

        def invalid(why):
            return ctx.make_error("binary_resume_invalid", "The resume token " + why + ".")

        if not isinstance(token, dict) or TOKEN != token.get("binary$"):
            raise invalid("is not an upload session's")
        if entity.get_name() != token.get("entity") or sdef["dialect"] != token.get("dialect"):
            raise invalid("is for another entity or dialect")
        match = token.get("match")
        if not isinstance(match, dict) or not all(_scalar(v) for v in match.values()):
            raise invalid("names no record")
        if not _whole(token.get("offset")) or (token.get("size") is not None and
                                               not _whole(token.get("size"))):
            raise invalid("holds no whole offset and size")
        if token.get("size") is not None and token["size"] < token["offset"]:
            raise invalid("holds an offset past its size")
        sha = token.get("sha256")
        if sha is not None and not (isinstance(sha, str) and DIGEST.fullmatch(sha)):
            raise invalid("holds a digest that is not a SHA-256 value")
        if token.get("refused") is not None:
            raise invalid("is of an upload that was refused: open a new one")
        url = token.get("url")
        if url is not None:
            if not isinstance(url, str) or _origin(url) is None or \
                    urlsplit(url).scheme.lower() not in ("http", "https"):
                raise invalid("holds a session URL that is not http or https")
            parts = urlsplit(url)
            if parts.username is not None or parts.password is not None:
                raise invalid("holds a session URL with credentials in it")
            if not _reachable(ctx, _own_origin(ctx, entity.get_name(), url), url):
                raise invalid("holds a session URL on an origin this client does not reach")
        self._capability(ctx, token)

        fresh = entity.make()
        fresh.match_set(dict(match))
        fresh.data_set(dict(match))
        state = self.state(fresh)
        state["offset"] = token["offset"]
        state["size"] = token.get("size")
        state["sha256"] = sha
        state["location"] = url
        state["origin"] = None if url is None else _origin(url)
        state["resumed"] = True
        return fresh

    def send(self, entity, sdef, source, opts=None, ctrl=None):
        ctx = entity._entctx
        feature = self._feature
        name = PLUGIN.get(sdef.get("dialect"))
        dialect = None if name is None else feature._plugins.get(name)
        if dialect is None:
            raise ctx.make_error("binary_feature_inactive", "send() needs the binary feature's " +
                                 (name or "session") + " plugin, which this SDK does not have active.")
        if feature._options.get("write") is False:
            raise feature._denied(ctx, "write")

        state = self.state(entity)
        self._origins(ctx, state)

        src = source if is_source(source) else \
            entity._client.binary.bytes(source) if is_bytes(source) or isinstance(source, str) else None
        if src is None or not callable(getattr(src, "open_at", None)):
            raise ctx.make_error("binary_source_refused", "send() takes bytes, a string or a "
                                 "source built by client.binary.")
        cursor = _SourceCursor(src)
        try:
            return self._run(entity, sdef, dialect, state, cursor, opts or {}, ctrl or {})
        finally:
            cursor.release()

    def _run(self, entity, sdef, dialect, state, cursor, opts, ctrl):
        ctx = entity._entctx
        if state.get("refused") is not None:
            raise _conflict(ctx, "ended with HTTP " + str(state["refused"]) + " and takes no more "
                            "bytes: open a new one")
        options = self._feature._options.get("session")
        options = options if isinstance(options, dict) else {}
        attempts = numeric_option(options.get("attempts"), ATTEMPTS, 1)
        chunk = numeric_option(opts.get("chunk"), numeric_option(options.get("chunk"), CHUNK, 1), 1)
        signals = callable(getattr(dialect, "complete_of", None))
        signal = ctrl.get("signal")

        progress = ctrl.get("progress")
        last = [None]
        attempt = [1]

        def report(offset, size, final=False):
            now = time.monotonic()
            if callable(progress) and (final or last[0] is None or PROGRESS_INTERVAL <= now - last[0]):
                last[0] = now
                self._report(progress, {"slot": "", "direction": "write", "count": offset,
                                        "total": size, "attempt": attempt[0],
                                        "restarted": 1 < attempt[0]})

        first = self._offset(entity, sdef, dialect, ctrl)
        known = [n for n in (opts.get("size"), cursor.source.size, state.get("size"), first["size"])
                 if _whole(n)]
        if not known:
            raise ctx.make_error("binary_source_refused", "send() needs the size of what it sends: "
                                 "give a source that knows it, or the size option.")
        size = known[0]
        if any(n != size for n in known):
            raise ctx.make_error("binary_resume_invalid", "The source is not the file the session "
                                 "holds: their sizes differ.") if True is state.get("resumed") else \
                ctx.make_error("binary_source_refused", "The source's size, the size option and the "
                               "session's size do not agree.")
        if size < first["offset"]:
            raise _conflict(ctx, "answered an offset past the size of the upload")
        limit = first["limit"]
        if limit is not None:
            if limit < APPEND_FLOOR and limit < size - first["offset"]:
                raise _conflict(ctx, "limits an append to " + str(limit) + " bytes, below the least "
                                "this SDK sends (" + str(APPEND_FLOOR) + ")")
            chunk = min(chunk, limit)
        state["size"] = size

        self._verify(ctx, state, cursor, first["offset"])
        cursor.check_empty(ctx)

        run = {"offset": first["offset"], "acked": first["offset"], "sent": first["offset"],
               "complete": False}
        failures = 0
        rewinds = [0]

        # An offset the server states: whole, within what was sent and the
        # size; one behind what it acknowledged is a rewind, which no later
        # success forgives.
        def stated(told):
            if told is _UNFIT:
                raise _unfit(ctx)
            if not _whole(told) or size < told or max(run["sent"], run["acked"]) < told:
                raise _conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
            if told < run["acked"]:
                rewinds[0] += 1
                if attempts <= rewinds[0]:
                    raise _conflict(ctx, "moved its offset back behind bytes it had acknowledged, "
                                    "more often than the attempts option allows")
            run["acked"] = max(run["acked"], told)
            return told

        # The server's word completes an upload at its last byte, and refuses one before it.
        def judge(said):
            if True is said and run["offset"] < size:
                raise _conflict(ctx, "marked the upload complete before its last byte")
            run["complete"] = run["offset"] == size and (not signals or True is said)

        def settle(at):
            run["offset"] = at
            state["offset"] = at
            prefix = cursor.prefix
            state["sha256"] = prefix.digest() if prefix is not None and \
                prefix.settle(ctx, cursor, at) else None
            if state["sha256"] is None:
                cursor.prefix = None

        def reread():
            read = self._offset(entity, sdef, dialect, ctrl)
            settle(stated(read["offset"]))
            judge(read["complete"])

        judge(first["complete"])
        while not run["complete"]:
            offset = run["offset"]
            length = min(chunk, size - offset)
            end = offset + length
            final = end == size
            run["sent"] = max(run["sent"], end)
            transfer = self._transfer(dialect, "append", dialect.append_headers(offset, length, final))
            try:
                self._append(entity, sdef, transfer, cursor, offset, length, ctrl)
            except Exception as err:
                if "request_aborted" == getattr(err, "code", None) or signal_set(signal):
                    raise
                status = _status(err)
                # The upload is whole, and what it was for refused it: no append changes that.
                if 400 <= status and signals and \
                        True is dialect.complete_of(transfer["session"].get("answer") or {}):
                    state["refused"] = status
                    raise
                if status in (404, 410):
                    raise _gone(ctx, status) from None
                if not cursor.replayable:
                    cursor.failed = True
                    if "binary_source_spent" == getattr(err, "code", None):
                        raise
                    raise _spent(ctx) from None
                failures += 1
                attempt[0] += 1
                if attempts <= failures:
                    raise
                reread()
                continue

            answer = transfer["session"].get("answer") or {}
            moved = _told(dialect.offset_of(answer))
            confirms = dialect.complete_of(answer) if signals else None
            # An answer that says only whether the upload is complete took the whole append.
            if moved is None and not final and confirms is not None:
                moved = end
            if moved is None:
                if not (signals and final):
                    raise _conflict(ctx, "answered an append without the offset it reached")
                if True is not confirms:
                    reread()
                    if not run["complete"]:
                        raise _conflict(ctx, "did not confirm the upload complete")
                    break
                moved = size
            was = run["offset"]
            settle(stated(moved))
            if True is confirms:
                judge(True)
            if final and run["offset"] == size:
                if not signals or confirms is not False:
                    run["complete"] = True
                else:
                    reread()
                    if not run["complete"]:
                        raise _conflict(ctx, "did not confirm the upload complete")
            elif run["offset"] <= was:
                failures += 1
                attempt[0] += 1
                if attempts <= failures:
                    raise _conflict(ctx, "took no bytes of an append, more often than the attempts "
                                    "option allows")
                continue
            else:
                failures = 0
            report(run["offset"], size)

        report(run["offset"], size, True)
        return entity

    # A source that can be read from its start must begin with the bytes the
    # session already holds, as far as a digest of them was kept.
    def _verify(self, ctx, state, cursor, offset):
        hasher = _sha256()
        if hasher is None:
            return
        cursor.prefix = _Prefix(hasher)
        if state.get("sha256") is not None and _whole(state.get("offset")) and cursor.replayable:
            if not cursor.prefix.settle(ctx, cursor, state["offset"]) or \
                    state["sha256"] != cursor.prefix.digest():
                raise ctx.make_error("binary_resume_invalid", "The source is not the file the "
                                     "session holds: its first " + str(state["offset"]) +
                                     " bytes differ.")
        state["offset"] = offset
        state["sha256"] = cursor.prefix.digest() if cursor.prefix.settle(ctx, cursor, offset) else None
        if state["sha256"] is None:
            cursor.prefix = None

    # A session URL is a capability and no request follows it. One on another
    # origin refuses the session unless the hosts option names its host.
    def _origins(self, ctx, state):
        if state.get("location") is None:
            return
        if not _reachable(ctx, _origin(state["location"]) == state.get("origin"), state["location"]):
            raise ctx.make_error("binary_redirect_refused", "The upload session is on another "
                                 "origin, which no append reaches unless the binary feature's hosts "
                                 "option names it.")

    def _capability(self, ctx, token):
        add = getattr(getattr(ctx, "utility", None), "clean_add", None)
        if not callable(add):
            return
        if token.get("url") is not None:
            for form in capability_forms(ctx, token["url"]):
                add(ctx, form)
        for value in (token.get("match") or {}).values():
            if isinstance(value, str):
                add(ctx, value)

    def _transfer(self, dialect, phase, headers):
        transfer = self._feature._transfer({"slot": "", "direction": "write"}, {}, None)
        transfer["session"] = {"dialect": dialect.dialect, "phase": phase, "headers": headers}
        return transfer

    # The caller's control for one run of an operation, less its progress,
    # which only send() reports to.
    def _ctrl(self, ctrl, transfer):
        return dict(ctrl, progress=None, transfer=transfer)

    def _offset(self, entity, sdef, dialect, ctrl):
        transfer = self._transfer(dialect, "offset", dialect.offset_headers())
        try:
            getattr(entity, sdef["offset"])({}, self._ctrl(ctrl, transfer))
        except Exception as err:
            if _status(err) in (404, 410):
                raise _gone(entity._entctx, _status(err)) from None
            raise
        answer = transfer["session"].get("answer") or {}
        record = entity.data_get() or {}
        told = _told(dialect.offset_of(answer))
        given = _told(dialect.size_of(answer))
        if told is _UNFIT or given is _UNFIT:
            raise _unfit(entity._entctx)
        limit_of = getattr(dialect, "limit_of", None)
        complete_of = getattr(dialect, "complete_of", None)
        return {
            "offset": told if told is not None else
            record["offset"] if _whole(record.get("offset")) else 0,
            "size": given if given is not None else
            record["size"] if _whole(record.get("size")) else None,
            "limit": limit_of(answer) if callable(limit_of) else None,
            "complete": complete_of(answer) if callable(complete_of) else None,
        }

    def _append(self, entity, sdef, transfer, cursor, offset, length, ctrl):
        body = cursor.slice(offset, length)
        transfer["total"] = length
        getattr(entity, sdef["append"])({RAW_BODY: body}, self._ctrl(ctrl, transfer))
