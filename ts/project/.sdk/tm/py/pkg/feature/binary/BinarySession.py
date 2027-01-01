# ProjectName SDK binary feature: upload sessions
#
# An upload is a loop that reads the offset and appends from it in chunks,
# whichever way the session is reached: by its entity's own operations, or at a
# link. The dialect's plugin, read from the feature's plugin table, says what
# goes on the wire.

from __future__ import annotations
import base64
import hashlib
import re
import time
from types import SimpleNamespace
from urllib.parse import urljoin, urlsplit

from projectname_sdk.core.binary_source import BinarySourceBase, as_source, to_bytes
from projectname_sdk.core.control import HEARD, signal_set
from projectname_sdk.utility.media import RAW_BODY, header_value, retry_after_ms
from projectname_sdk.utility.option import feature_option
from projectname_sdk.utility.origin import api_origin, server_url
from projectname_sdk.utility.plain import name_map
from projectname_sdk.utility.prepare_headers import drop_headers
from projectname_sdk.utility.transfer import (
    MAX_SAFE_INTEGER, capability_forms, numeric_option, transfer_hosts, transfer_origin)
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


PLUGIN = {"tus": "session-tus", "ietf": "session-rufh",
          "graph": "session-graph", "google": "session-google"}

# An upload in parts is reached by its entity's operations alone, and never at a link.
PARTS = "parts"
PARTS_PLUGIN = "session-parts"

CHUNK = 8388608

ATTEMPTS = 5

TOKEN = "session"

# The least a server may hold an append to while more than that is left.
APPEND_FLOOR = 1024

DIGEST = re.compile(r"[A-Za-z0-9+/]{43}=")

# The refusals that say how long to wait before another request.
WAITED = (429, 503)

# The SDK's own refusals, which another request would meet again.
REFUSAL = re.compile(r"(binary|cost|fetch|hmac|spec|url)_")

# Begins the path of a value that stands in a header of the answer.
HEADER = "header:"

# What a plugin answers for a value that cannot be read, or past a safe integer.
UNFIT = object()


# The plugin that speaks a dialect, None for one that this SDK does not know.
def session_plugin(dialect):
    return PLUGIN.get(dialect) if isinstance(dialect, str) else None


def whole(n, least=0):
    return isinstance(n, int) and not isinstance(n, bool) and least <= n <= MAX_SAFE_INTEGER


def _scalar(value):
    return value is None or isinstance(value, (str, int, float, bool))


# A (value, unfit) reading of a header, as one value.
def reading(pair):
    value, unfit = pair
    return UNFIT if unfit else value


# SHA-256 where the runtime has it; without it a session keeps no digest.
def _sha256():
    try:
        return hashlib.sha256()
    except (AttributeError, ValueError):
        return None


# `sent` says that the file's last bytes went to the session before.
def _gone(ctx, status, sent):
    err = ctx.make_error("binary_session_expired", "The upload session is gone (HTTP " +
                         str(status) + "): it expired or was abandoned; open a new one." +
                         (" The last bytes of the file had been sent to it, so the file may have "
                          "arrived." if sent else ""))
    err.status = status
    return err


def conflict(ctx, why):
    err = ctx.make_error("binary_session_conflict", "The session " + why + ".")
    err.status = 409
    return err


def unfit(ctx):
    return conflict(ctx, "answered no offset that can be read, or an offset or a length that does "
                    "not fit a safe integer")


def _spent(ctx):
    return ctx.make_error("binary_source_spent", "A stream source is read once: an append that "
                          "failed after its bytes left cannot be sent again. Send a source that "
                          "can be read again (bytes or a file) to resume.")


def status_of(err):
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


# What the generated config says of an entity.
def entity_fact(ctx, name):
    return ((ctx.config or {}).get("entity") or {}).get(name) or {}


# The URL is on an origin the entity's operations go to: the client's base, or
# a server one of them declares.
def _own_origin(ctx, entity, url):
    ops = entity_fact(ctx, entity).get("op") or {}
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
        if offset == self.at:
            self._run = self._base.copy()
            self._run_at = offset
            return True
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
        # Each takes every byte once and in order, however often it is read.
        self.taps = []
        self.failed = False
        self._tapped = 0
        self._held = None
        self._reader = None
        self._pending = None
        self._at = 0

    @property
    def replayable(self):
        return True is self.source.replayable

    def slice(self, start, length):
        return _SliceSource(self, start, length)

    # The bytes of one append, which are kept until those of another are asked for.
    def hold(self, ctx, start, length):
        if self._held is not None and (start, length) == (self._held[0], len(self._held[1])):
            if self.prefix is not None:
                self.prefix.feed(start, self._held[1])
            return self._held[1]
        self._held = None
        data = b"".join(self.read(ctx, start, length)) if 0 < length else b""
        self._held = (start, data)
        return data

    # Whether an append from this offset can be made again.
    def again(self, at):
        held = self._held
        return self.replayable or (held is not None and at in (held[0], held[0] + len(held[1])))

    # The digest of the bytes before an offset, for as long as one can be kept.
    def settled(self, ctx, at):
        if self.prefix is None or not self.prefix.settle(ctx, self, at):
            self.prefix = None
            return None
        return self.prefix.digest()

    def _feed(self, at, chunk):
        if self.prefix is not None:
            self.prefix.feed(at, chunk)
        end = at + len(chunk)
        if at <= self._tapped < end:
            fresh = chunk[self._tapped - at:]
            for tap in self.taps:
                tap.update(fresh)
            self._tapped = end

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
                        self._feed(start + length - left, part)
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
                self._feed(self._at, chunk)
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

    def __init__(self, cursor, start, length):
        super().__init__({"name": cursor.source.name, "type": cursor.source.type})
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


def header_map(headers):
    items = getattr(headers, "items", None)
    return {str(k).lower(): str(v) for k, v in items()} if callable(items) else {}


# The record a session transfer's answer leaves for the driver.
def session_answer(transfer, headers):
    session = transfer.get("session") if isinstance(transfer, dict) else None
    if isinstance(session, dict):
        session["answer"] = header_map(headers)


# The value at a path of an answer: in its record, or among its headers.
def value_at(path, record, headers):
    if not isinstance(path, str) or "" == path:
        return None
    if path.startswith(HEADER):
        return header_value(headers, path[len(HEADER):].lower()) or None
    at = record
    for name in path.split("."):
        at = vs.getprop(at, name)
    return at


def key_header(ctx):
    return str(feature_option(ctx, "idempotency", "header") or "Idempotency-Key")


# What the caller's control says to a call that the SDK makes for another one:
# all but what is that one's own, such as its idempotency key.
def inner_ctrl(ctx, ctrl):
    passed = {name: value for name, value in (ctrl or {}).items()
              if name not in ("accept", "explain", "progress", "throw", HEARD)}
    # The control never shows its error to its caller here, so each failure is raised.
    passed["throw_err"] = True
    if passed.get("headers") is not None:
        passed["headers"] = dict(name_map(passed["headers"]) or {})
        drop_headers(passed["headers"], [key_header(ctx).lower()])
    return passed


# An instance with an entity's record and match, which a call changes in its place.
def copy_of(entity):
    copy = entity.make()
    copy._data, copy._match = vs.clone(entity._data), vs.clone(entity._match)
    return copy


# How the loop reaches a session.
class SessionWay:
    ctx = None
    # The call that the loop runs for, as its messages name it.
    call = ""
    # Whether the dialect says when an upload is complete.
    signals = False
    # Each append but the last is a multiple of `grain`, and none is over `most`.
    grain = 1
    most = None
    # False where the dialect has no empty append.
    empty = True

    # The size of each append but the last.
    def cut(self, _size, chunk):
        return max(self.grain, chunk - chunk % self.grain)

    # {offset, size, limit, complete, own}: an offset is `own` where the SDK counted
    # it, which says nothing of a lost answer.
    def offset(self):
        raise NotImplementedError

    # What the answer says of the session: {offset, complete, err, after}, its
    # refusal as `err`, and as `after` the time that the refusal asks to wait.
    def append(self, cursor, offset, length, final):
        raise NotImplementedError

    # Told of each offset that the loop goes on from.
    def keep(self, state):
        pass


# A session reached by its entity's own operations, each request one run of the
# pipeline.
class _EntityWay(SessionWay):
    call = "send()"

    def __init__(self, feature, entity, sdef, dialect, ctrl):
        self.ctx = entity._entctx
        self.signals = callable(getattr(dialect, "complete_of", None))
        self._feature = feature
        self._entity = entity
        self._def = sdef
        self._dialect = dialect
        self._ctrl = ctrl

    def offset(self):
        entity, dialect = self._entity, self._dialect
        transfer = self._transfer("offset", dialect.offset_headers())
        getattr(entity, self._def["offset"])({}, self._passed(transfer))
        answer = transfer["session"].get("answer") or {}
        record = entity.data_get() or {}
        told = reading(dialect.offset_of(answer))
        given = reading(dialect.size_of(answer))
        if told is UNFIT or given is UNFIT:
            raise unfit(self.ctx)
        limit_of = getattr(dialect, "limit_of", None)
        return {
            "offset": told if told is not None else
            record["offset"] if whole(record.get("offset")) else 0,
            "size": given if given is not None else
            record["size"] if whole(record.get("size")) else None,
            "limit": limit_of(answer) if callable(limit_of) else None,
            "complete": dialect.complete_of(answer) if self.signals else None,
        }

    def append(self, cursor, offset, length, final):
        dialect = self._dialect
        transfer = self._transfer("append", dialect.append_headers(offset, length, final))
        transfer["total"] = length
        failed = None
        try:
            getattr(self._entity, self._def["append"])(
                {RAW_BODY: cursor.slice(offset, length)}, self._passed(transfer))
        except Exception as err:
            failed = err
        answer = transfer["session"].get("answer") or {}
        return {
            "offset": reading(dialect.offset_of(answer)),
            "complete": dialect.complete_of(answer) if self.signals else None,
            "err": failed, "after": answer.get("retry-after"),
        }

    # The caller's control for one run of an operation, less its progress,
    # which is the whole upload's.
    def _passed(self, transfer):
        return dict(self._ctrl or {}, progress=None, transfer=transfer)

    def _transfer(self, phase, headers):
        transfer = self._feature._transfer({"slot": "", "direction": "write"}, {}, None)
        transfer["session"] = {"dialect": self._dialect.dialect, "phase": phase, "headers": headers}
        return transfer


# An upload session's driver: send() is a loop that reads the offset and
# appends from it in chunks, whichever way the session is reached.
class BinarySessions:
    def __init__(self, feature):
        self._feature = feature

    # What the SDK knows of one session lives on its entity instance, as the
    # feature's slot records do: it goes when the instance does.
    def state(self, entity):
        state = getattr(entity, "_binary_session_state", None)
        return self._keep(entity, {}) if state is None else state

    def _keep(self, entity, state):
        entity._binary_session_state = state
        return state

    # An upload in parts counts for itself, and its plugin says of which record.
    def _state_of(self, entity, sdef, what):
        state = self.state(entity)
        return state if PARTS != sdef["dialect"] else \
            self._keep(entity, self._spoken(entity, sdef, what).counted(entity, state))

    def _spoken(self, entity, sdef, what):
        name = PARTS_PLUGIN if PARTS == sdef["dialect"] else session_plugin(sdef["dialect"])
        dialect = None if name is None else self._feature._plugins.get(name)
        if dialect is None:
            raise entity._entctx.make_error("binary_feature_inactive", what + " needs the binary "
                                            "feature's " + (name or "session") + " plugin, which this "
                                            "SDK does not have active.")
        return dialect

    def driver(self, entity, sdef):
        return {
            "send": lambda source, opts=None, ctrl=None: self.send(entity, sdef, source, opts, ctrl),
            "token": lambda: self.token(entity, sdef),
            "resume": lambda token: self.resume(entity, sdef, token),
        }

    # A call that is one of a loop's says what it was answered, and a create of a
    # session entity where the session is.
    def done(self, ctx):
        entity = getattr(ctx, "entity", None)
        result = getattr(ctx, "result", None)
        heard = getattr(getattr(ctx, "ctrl", None), "_heard", None)
        if heard is not None:
            heard.update(sent=ctx.out.get("fetchdef") is not None, status=getattr(result, "status", None),
                         record=getattr(result, "resdata", None),
                         headers=header_map(getattr(ctx.response, "headers", None)))
        if not callable(getattr(entity, "_binary_session", None)) or result is None or result.ok is False:
            return
        if PARTS == (entity_fact(ctx, entity.get_name()).get("session") or {}).get("dialect"):
            parts = self._feature._plugins.get(PARTS_PLUGIN)
            if parts is not None:
                self._keep(entity, parts.found(ctx, self.state(entity)))
            return
        if "create" != getattr(getattr(ctx, "op", None), "name", None):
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
        state = self._state_of(entity, sdef, "token()")
        if PARTS == sdef["dialect"]:
            token, key = self._spoken(entity, sdef, "token()").token(entity, state)
            self._capability(entity._entctx, {"match": {"key": key}})
            return dict({"binary$": TOKEN, "entity": entity.get_name(), "dialect": PARTS}, **token)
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
            "offset": state["offset"] if whole(state.get("offset")) else 0,
        }
        size = state["size"] if whole(state.get("size")) else \
            record["size"] if whole(record.get("size")) else None
        if size is not None:
            token["size"] = size
        if state.get("location") is not None:
            token["url"] = state["location"]
        if state.get("sha256") is not None and whole(state.get("offset")):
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
        if "slot" in token:
            raise invalid("is a binary slot's: give it to the slot's put() as its resume option")
        if entity.get_name() != token.get("entity") or sdef["dialect"] != token.get("dialect"):
            raise invalid("is for another entity or dialect")
        match = token.get("match")
        if not isinstance(match, dict) or not all(_scalar(v) for v in match.values()):
            raise invalid("names no record")
        if not whole(token.get("offset")) or (token.get("size") is not None and
                                               not whole(token.get("size"))):
            raise invalid("holds no whole offset and size")
        if token.get("size") is not None and token["size"] < token["offset"]:
            raise invalid("holds an offset past its size")
        sha = token.get("sha256")
        if sha is not None and not (isinstance(sha, str) and DIGEST.fullmatch(sha)):
            raise invalid("holds a digest that is not a SHA-256 value")
        if token.get("refused") is not None:
            raise invalid("is of an upload that was refused: open a new one")
        if PARTS == sdef["dialect"]:
            fresh, state, key = self._spoken(entity, sdef, "resume()").resume(entity, token, invalid)
            self._capability(ctx, {"match": {"key": key}})
            self._keep(fresh, state)
            return fresh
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
        dialect = self._spoken(entity, sdef, "send()")
        if feature._options.get("write") is False:
            raise feature._denied(ctx, "write")

        state = self._state_of(entity, sdef, "send()")
        self._origins(ctx, state)

        src = as_source(source)
        if src is None or not callable(getattr(src, "open_at", None)):
            raise ctx.make_error("binary_source_refused", "send() takes bytes, a string or a "
                                 "source built by client.binary.")
        if state.get("answer") is not None:
            _SourceCursor(src).release()
            return state["answer"]
        transfer = feature._transfer({"slot": "", "direction": "write"}, {}, ctrl)
        way = _EntityWay(feature, entity, sdef, dialect, ctrl) if PARTS != sdef["dialect"] else \
            dialect.way(SimpleNamespace(feature=feature, entity=entity, state=state, source=src,
                                        transfer=transfer, ctrl=ctrl or {}))
        self.drive(way, state, src, transfer, opts, ctrl)
        transfer["tick"](True)
        return entity if state.get("answer") is None else state["answer"]

    # Sends a source to a session, however it is reached, and lets the source go.
    def drive(self, way, state, source, transfer, opts=None, ctrl=None):
        cursor = _SourceCursor(source)
        try:
            self._send(way, state, cursor, transfer, opts or {}, ctrl or {})
        finally:
            cursor.release()

    # The transfer is the whole upload's: what it has moved is what was acknowledged.
    def _send(self, way, state, cursor, transfer, opts, ctrl):
        ctx, signals = way.ctx, way.signals
        if state.get("refused") is not None:
            raise conflict(ctx, "ended with HTTP " + str(state["refused"]) + " and takes no more "
                           "bytes: open a new one")
        options = self._feature._options.get("session")
        options = options if isinstance(options, dict) else {}
        attempts = numeric_option(options.get("attempts"), ATTEMPTS, 1)
        chunk = numeric_option(opts.get("chunk"), numeric_option(options.get("chunk"), CHUNK, 1), 1)
        signal = ctrl.get("signal")

        # Whether the session may hold the file's last bytes: they were sent to it.
        tail = whole(state.get("size"), 1) and state["size"] == state.get("offset")

        def read():
            try:
                return way.offset()
            except Exception as err:
                if status_of(err) in (404, 410):
                    raise _gone(ctx, status_of(err), tail) from None
                raise

        first = read()
        known = [n for n in (opts.get("size"), cursor.source.size, state.get("size"), first.get("size"))
                 if whole(n)]
        if not known:
            raise ctx.make_error("binary_source_refused", way.call + " needs the size of what it "
                                 "sends: give a source that knows it, or the size option.")
        size = known[0]
        if any(n != size for n in known):
            raise ctx.make_error("binary_resume_invalid", "The source is not the file the session "
                                 "holds: their sizes differ.") if True is state.get("resumed") else \
                ctx.make_error("binary_source_refused", "The source's size, the size option and the "
                               "session's size do not agree.")
        if size < first["offset"]:
            raise conflict(ctx, "answered an offset past the size of the upload")
        limit = first.get("limit")
        if limit is not None:
            if limit < APPEND_FLOOR and limit < size - first["offset"]:
                raise conflict(ctx, "limits an append to " + str(limit) + " bytes, below the least "
                               "this SDK sends (" + str(APPEND_FLOOR) + ")")
            chunk = min(chunk, limit)
        chunk = chunk if way.most is None else min(chunk, way.most)
        chunk = way.cut(size, chunk)
        state["size"] = size

        self._verify(ctx, state, cursor, first["offset"])
        cursor.check_empty(ctx)
        way.keep(state)

        offset = acked = sent = first["offset"]
        attempt = 1
        failures = rewinds = 0
        complete = False
        refusal = None

        def counted():
            transfer.update(count=offset, total=size, attempt=attempt)

        # An offset the server states: whole, within what was sent and the
        # size; one behind what it acknowledged is a rewind, which no later
        # success forgives.
        def stated(told):
            nonlocal acked, rewinds
            if told is UNFIT:
                raise unfit(ctx)
            if not whole(told) or size < told or max(sent, acked) < told:
                raise conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
            if told < acked:
                rewinds += 1
                if attempts <= rewinds:
                    raise conflict(ctx, "moved its offset back behind bytes it had acknowledged, "
                                   "more often than the attempts option allows")
            acked = max(acked, told)
            return told

        # The server's word completes an upload at its last byte, and refuses one before it.
        def judge(said):
            nonlocal complete
            if True is said and offset < size:
                raise conflict(ctx, "marked the upload complete before its last byte")
            complete = offset == size and (not signals or True is said)

        def settle(at):
            nonlocal offset
            digest = cursor.settled(ctx, at)
            offset = at
            state["offset"], state["sha256"] = at, digest
            way.keep(state)

        def reread():
            nonlocal tail
            again = read()
            settle(stated(again["offset"]))
            judge(again.get("complete"))
            tail = offset == size or (True is again.get("own") and tail)

        judge(first.get("complete"))
        while not complete:
            length = min(chunk, size - offset)
            if 0 == length and way.empty is False:
                raise refusal or conflict(ctx, "holds the whole file and has not completed it")
            end = offset + length
            final = end == size
            before = tail
            tail = tail or final
            sent = max(sent, end)
            said = way.append(cursor, offset, length, final)
            err, confirms = said.get("err"), said.get("complete")
            if err is not None:
                if "request_aborted" == getattr(err, "code", None) or signal_set(signal):
                    raise err
                status = status_of(err)
                # The upload is whole, and what it was for refused it: no append changes that.
                if 400 <= status and True is confirms:
                    state["refused"] = status
                    raise err
                if status in (404, 410):
                    raise _gone(ctx, status, before) from None
                if not cursor.again(offset):
                    cursor.failed = True
                    if "binary_source_spent" == getattr(err, "code", None):
                        raise err
                    raise _spent(ctx) from None
                failures += 1
                attempt += 1
                if attempts <= failures:
                    raise err
                refusal = err if 400 <= status else None
                self._wait(ctx, status, said.get("after"), signal)
                reread()
                continue

            moved = said.get("offset")
            # An answer that says only whether the upload is complete took the whole append.
            if moved is None and not final and confirms is not None:
                moved = end
            if moved is None:
                if not (signals and final):
                    raise conflict(ctx, "answered an append without the offset it reached")
                if True is not confirms:
                    reread()
                    if not complete:
                        raise conflict(ctx, "did not confirm the upload complete")
                    break
                moved = size
            was = offset
            settle(stated(moved))
            if True is confirms:
                judge(True)
            if final and offset == size:
                if not signals or confirms is not False:
                    complete = True
                else:
                    reread()
                    if not complete:
                        raise conflict(ctx, "did not confirm the upload complete")
            elif offset <= was:
                failures += 1
                attempt += 1
                if attempts <= failures:
                    raise conflict(ctx, "took no bytes of an append, more often than the attempts "
                                   "option allows")
                continue
            else:
                failures = 0
            counted()
            transfer["tick"]()
        counted()

    # The time that a refusal names passes before the session is asked again, by a
    # request that fails at once where the call was given up on.
    def _wait(self, ctx, status, after, signal):
        ms = retry_after_ms(str(after or ""), time.time() * 1000) if status in WAITED else None
        if ms is not None:
            self._feature._pause(ctx, ms, signal)

    # A source that can be read from its start must begin with the bytes the
    # session already holds, as far as a digest of them was kept.
    def _verify(self, ctx, state, cursor, offset):
        hasher = _sha256()
        cursor.prefix = None if hasher is None else _Prefix(hasher)
        if cursor.prefix is not None and state.get("sha256") is not None and \
                whole(state.get("offset")) and cursor.replayable:
            if not cursor.prefix.settle(ctx, cursor, state["offset"]) or \
                    state["sha256"] != cursor.prefix.digest():
                raise ctx.make_error("binary_resume_invalid", "The source is not the file the "
                                     "session holds: its first " + str(state["offset"]) +
                                     " bytes differ.")
        state["offset"], state["sha256"] = offset, cursor.settled(ctx, offset)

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
