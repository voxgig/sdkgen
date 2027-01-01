# ProjectName SDK binary feature: the session-parts plugin
#
# An entity whose upload goes in numbered parts: each append is one part, run
# as an operation of its own, and the last is followed by the operation that
# completes the file.
#
# Its folder is spelled with an underscore: a Python module path holds no hyphen.

from __future__ import annotations
from keyword import iskeyword
import re
import time

from projectname_sdk.core.binary_source import BinarySource, item_text
from projectname_sdk.core.control import HEARD
from projectname_sdk.feature.binary.BinarySession import (
    ATTEMPTS, REFUSAL, SessionWay, conflict, copy_of, entity_fact, inner_ctrl, key_header,
    status_of, value_at, whole)
from projectname_sdk.feature.binary.plugin.session_parts.parts_far import PartsFar
from projectname_sdk.utility.media import RAW_BODY, retry_after_ms
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.param import call_args
from projectname_sdk.utility.plain import wire_text
from projectname_sdk.utility.transfer import numeric_option
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


MAX_BUFFER = 16777216

# The answers after which the same request can succeed, beside a 5xx and none.
PASSING = (408, 425, 429)

# The refusals of a completion that no list of parts explains.
UNEXPLAINED = (401, 403, 404, 410)

WRITES = ("create", "update", "patch")

HASHES = ("md5", "sha1", "sha256", "sha512")

# The values that the model names in braces. One alone is sent as the number it is.
BRACES = re.compile(r"\{([A-Za-z0-9_]+)(:hex)?\}")
LONE = re.compile(r"\{(number|offset|size)\}")

ARGUMENTS = ("params", "query", "header", "cookie")


def _scalar(value):
    return isinstance(value, (str, int, float, bool))


# A count, which an API may state as text.
def _counted(value):
    if isinstance(value, str) and re.fullmatch(r"0*[0-9]{1,16}", value):
        value = int(value.lstrip("0") or "0")
    elif isinstance(value, float) and value.is_integer():
        value = int(value)
    return value if whole(value) else None


# a / b, rounded up.
def _times(a, b):
    return -(-a // b)


def _session_of(entity):
    return entity_fact(entity._entctx, entity.get_name())["session"]


# The endpoints of an operation, whichever entity has it.
def _points_of(entity, op):
    ops = entity_fact(entity._entctx, op.get("entity") or entity.get_name()).get("op") or {}
    return (ops.get(op["op"]) or {}).get("points") or []


def _args_of(entity, op):
    return [arg for point in _points_of(entity, op)
            if (op.get("action") or "") == ((point.get("select") or {}).get("$action") or "")
            for kind in ARGUMENTS for arg in (point.get("args") or {}).get(kind) or []]


# The operations of an upload, and the plain load of its entity with what that requires.
def _operations(entity):
    session = _session_of(entity)
    load = {"op": "load"}
    load["args"] = [arg["name"] for arg in _args_of(entity, load) if True is arg.get("reqd")]
    return [op for op in (*map(session.get, ("part", "complete", "abort", "held")), load)
            if op is not None]


def _braced(text):
    return BRACES.search(str(text)) is not None


# The paths of the values that operations take from the session's record.
def _record_paths(ops):
    return [path for op in ops for path in (op.get("fields") or {}).values() if not _braced(path)]


# An entity's key: its name in a match, and its field in a record.
def _key_of(entity):
    key = entity_fact(entity._entctx, entity.get_name()).get("id") or {}
    return key.get("name") or "id", key.get("field") or key.get("name") or "id"


# The key of the record that an entity stands for, which its match names first.
def _record_key(entity):
    name, field = _key_of(entity)
    held = ((entity._match or {}).get(name), (entity._data or {}).get(field))
    return next((key for key in held if _scalar(key)), None)


# The record that an entity holds, unless its match names another.
def _record_of(entity):
    key = (entity._data or {}).get(_key_of(entity)[1])
    return entity._data if not _scalar(key) or \
        wire_text(key) == wire_text(_record_key(entity)) else None


# The value at a path of the session's record, from the entity or else from what a load
# told. A token holds each under the whole of its path.
def _record_value(entity, path, told=None):
    key = _record_key(entity) if path == _key_of(entity)[1] else None
    if key is not None:
        return key
    for record in (_record_of(entity), told):
        value = record.get(path) if isinstance(record, dict) else None
        value = value_at(path, record, None) if value is None else value
        if value is not None:
            return value
    return None


# The size of each part that the API fixes, by a number or in the session's record.
def _fixed_part(entity, told=None):
    part = (_session_of(entity).get("size") or {}).get("part")
    size = _counted(_record_value(entity, part, told) if isinstance(part, str) else part)
    return size if whole(size, 1) else None


# The size of the parts that an upload has begun with, which the rest of it keeps.
def _begun(state):
    return state.get("part") if True is state.get("resumed") or 0 < (state.get("offset") or 0) else None


# Whether a call must give an argument, for each endpoint that takes one of that name.
def _args_named(entity, op, name):
    return [True is arg.get("reqd") for arg in _args_of(entity, op) if name == arg.get("name")]


# What the caller gave for an argument that the session leaves open. One that the
# operation requires can also stand in the record, or in what opened the upload.
def _arg_of(entity, state, op, name):
    if name == _key_of(entity)[0]:
        return _record_key(entity)
    places = [entity._match, state.get("given")]
    required = _args_named(entity, op, name)
    if not required or True in required:
        places += [_record_of(entity), state.get("sent")]
    return next((place[name] for place in places if (place or {}).get(name) is not None), None)


def _hashes_in(texts):
    names = {name for text in texts for name, _ in BRACES.findall(str(text))}
    return [name for name in HASHES if name in names]


def _texts_of(item):
    return [item] if isinstance(item, str) else list((item or {}).values())


# What the braces of a text stand for: of one part, or of the whole file.
def _filled(text, values):
    lone = LONE.fullmatch(text)
    if lone is not None:
        return values.get(lone.group(1))
    return BRACES.sub(lambda found: values["sums"][found.group(1)].digest(found.group(2) is not None)
                      if found.group(1) in HASHES else wire_text(values.get(found.group(1))), text)


# Whether another request can be answered otherwise: none answered this one, or
# its answer says so.
def _passing(err):
    status = status_of(err)
    return status in PASSING or 500 <= status or \
        (status < 300 and not REFUSAL.match(str(getattr(err, "code", ""))))


# A value as it is compared: an entity tag without its quotes or its mark as weak.
def _plain(value):
    if value is None or isinstance(value, (dict, list)):
        return item_text(value)
    text = wire_text(value).removeprefix("W/")
    return text[1:-1] if 1 < len(text) and text[0] == text[-1] == '"' else text


def _values_in(record):
    return [text for value in (record or {}).values()
            for text in (_plain(value), *(_values_in(value) if isinstance(value, dict) else ()))]


# Whether a record of the API's own list is of the part that an entry names.
def _lists(record, entry):
    values = _values_in(record)
    if not isinstance(entry, dict):
        return _plain(entry) in values
    return all(_plain(value) in values if (record or {}).get(name) is None else
               _plain(value) == _plain(record[name])
               for name, value in entry.items() if value is not None)


# A record without its link, which is a secret that no receipt holds.
def _unlinked(entity, op, record):
    out = vs.clone(record)
    for link in [link for point in _points_of(entity, op) for link in point.get("links") or []]:
        for path in (link.get("url"), link.get("expires"), link.get("method"),
                     *_texts_of(link.get("headers")), link.get("fields"), link.get("digest")):
            at, _, last = str(path or "").rpartition(".")
            held = out if "" == at else value_at(at, out, None)
            if isinstance(held, dict):
                held.pop(last, None)
    return out


# The client's method for another entity has `_` after it where the name is one that
# no method can have, such as None.
def _instance(client, accessor):
    return getattr(client, accessor + "_" if iskeyword(accessor) else accessor)()


class _PartsWay(SessionWay):
    call = "send()"
    signals = True

    def __init__(self, to):
        self._to = to
        self.ctx = to.entity._entctx
        self._session = _session_of(to.entity)
        self._most = numeric_option(option(self.ctx, OPTION["limit.buffer"]), MAX_BUFFER)
        self._size = 0
        # The session's record as a load told it, for what the entity does not hold.
        self._record = None
        self._ready = False
        # The hashes of the whole file, once the first append has begun them.
        self._sums = None
        # What the last call was to the upload, and what it was answered.
        self._heard = {}
        self._failures = 0
        self._emptied = False
        self._last = None
        # The parts that the API does not hold, and those of them that are still to go again.
        self._lacked = []
        self._owed = []

    # How far the SDK itself has counted: no request asks the API for it.
    def offset(self):
        entity, state, sizes = self._to.entity, self._to.state, self._session.get("size") or {}
        if not self._ready:
            self._plugins()
            paths = _record_paths([op for op in (self._session["part"], self._session.get("complete"))
                                   if op is not None])
            if _begun(state) is None:
                paths.append(sizes.get("part"))
            if self._to.source.size is None and state.get("size") is None:
                paths.append(sizes.get("total"))
            self._reach([path for path in paths if isinstance(path, str)])
            self._ready = True
        total = None if sizes.get("total") is None else _record_value(entity, sizes["total"], self._record)
        return {"offset": state.get("offset") or 0, "size": _counted(total), "own": True}

    # The size of each part but the last: the token's, the one that the API fixes, or
    # one that its limits allow.
    def cut(self, size, chunk):
        entity, state, source = self._to.entity, self._to.state, self._to.source
        part = _begun(state) or _fixed_part(entity, self._record) or self._chosen(size, chunk)
        if self._most < min(part, size - (state.get("offset") or 0)) and not source.replayable:
            raise self.ctx.make_error("binary_source_refused", "A stream is sent in parts that " +
                                      OPTION["limit.buffer"]["path"] + " (" + str(self._most) +
                                      " bytes) can hold, and each of this upload has " + str(part) +
                                      ": raise it, or give a source that can be read again (bytes "
                                      "or a file).")
        if 0 == size and any("{range}" in text for text in self._stated()):
            raise self.ctx.make_error("binary_source_refused", "This upload states the range of each "
                                      "part, and an empty file has none.")
        self._size = size
        state["part"] = part
        return part

    def append(self, cursor, offset, length, final):
        state = self._to.state
        self._heard = {}
        try:
            self._sum(cursor, offset)
            if 0 < length or (0 == self._size and not self._emptied and not state.get("parts")):
                self._send(cursor, offset // state["part"])
            elif not cursor.again(offset):
                cursor.hold(self.ctx, offset, 0)
            if final:
                self._finish(cursor)
        except Exception as err:
            return self._failed(err)
        return {"offset": offset + length, "complete": final}

    # A failure that another request can mend goes to the loop, as does a session that
    # is gone. Any other ends the call, and the token stays as good as it was.
    def _failed(self, err):
        gone = status_of(err) in (404, 410) and not str(getattr(err, "code", "")).startswith("binary_link_")
        if True is not self._heard.get("sent") or not (_passing(err) or gone):
            raise err
        self._failures += 1
        return {"err": err, "after": (self._heard.get("headers") or {}).get("retry-after")}

    # What the model says of one part, to its own operation and to the completion.
    def _stated(self):
        return _texts_of(self._session["part"].get("fields")) + \
            _texts_of((self._session.get("complete") or {}).get("item"))

    def _plugins(self):
        feature, call = self._to.feature, {"entity": self._to.entity}
        whole_file = _texts_of((self._session.get("complete") or {}).get("fields"))
        if _hashes_in(self._stated() + whole_file):
            feature._plugin(call, "digest", "An upload in parts that states a hash")
        if "link" == self._session["part"]["bytes"]["kind"]:
            feature._plugin(call, "indirect", "An upload whose parts go to a link")

    # Loads the session once where the entity lacks one of these values.
    def _reach(self, paths):
        entity = self._to.entity
        if True is self._session.get("loads") and \
                any(_record_value(entity, path) is None for path in paths):
            load = {"op": "load"}
            load["args"] = [arg["name"] for arg in _args_of(entity, load)]
            self._record = self._ask("load", self._args(load))._data

    def _chosen(self, size, chunk):
        stated = self._session.get("size") or {}
        multiple, most = stated.get("multiple") or 1, stated.get("max")
        least = max(stated.get("min") or 1, 1 if stated.get("count") is None else
                    _times(size, stated["count"]))
        least = multiple * _times(least, multiple)
        most = None if most is None else most - most % multiple
        if most is None or least <= most:
            part = max(least, chunk - chunk % multiple)
            return part if most is None else min(most, part)
        if size <= stated["max"]:
            return max(size, 1)
        limits = [before + str(stated[name]) + after for name, before, after in (
            ("min", "at least ", " bytes"), ("max", "at most ", " bytes"),
            ("multiple", "a multiple of ", " bytes"), ("count", "at most ", " of them"))
            if stated.get(name) is not None]
        raise self.ctx.make_error("binary_source_refused", "No size of a part suits a file of " +
                                  str(size) + " bytes here: this upload takes parts of " +
                                  ", ".join(limits) + ".")

    def _checksums(self, names):
        digest = self._to.feature._plugins.get("digest")
        return {name: digest.checksum(name) for name in names}

    # Begins the hashes of the whole file, of which another call can have sent the first parts.
    def _sum(self, cursor, offset):
        if self._sums is not None:
            return
        names = _hashes_in(_texts_of((self._session.get("complete") or {}).get("fields")))
        self._sums = self._checksums(names)
        cursor.taps = list(self._sums.values())
        if names and 0 < offset:
            for _chunk in cursor.read(self.ctx, 0, offset):
                pass

    # Sends one part, from memory where it fits there. What it counts as it lands is
    # set at once, so that a token taken at any time is whole.
    def _send(self, cursor, index):
        state, source, transfer = self._to.state, self._to.source, self._to.transfer
        part, complete = self._session["part"], self._session.get("complete") or {}
        offset = index * state["part"]
        size = min(state["part"], self._size - offset)
        end = offset + size
        self._heard = {}
        piece = cursor.slice(offset, size) if self._most < size else BinarySource(
            cursor.hold(self.ctx, offset, size), {"name": source.name, "type": source.type})
        sums = self._checksums(_hashes_in(self._stated()))
        if sums:
            for chunk in piece.open(self.ctx):
                for hashed in sums.values():
                    hashed.update(chunk)
        number = part.get("first", 1) + index
        values = {"number": number, "offset": offset, "size": size, "sums": sums,
                  "range": "bytes " + str(offset) + "-" + str(end - 1) + "/" + str(self._size)}
        transfer.update(part=number, count=state.get("offset") or 0, total=self._size,
                        attempt=1 + self._failures)
        transfer["tick"](True)

        told = self._ask("part", self._args(part, values), piece, index)
        entry = None if complete.get("list") is None else self._entry(values)
        if (state.get("offset") or 0) < end:
            digest = cursor.settled(self.ctx, end)
            state["offset"], state["sha256"] = end, digest
        if entry is not None:
            parts = state.setdefault("parts", [])
            parts[index:index + 1] = [entry]
        transfer["part"] = None
        self._last = told
        self._emptied = 0 == self._size

    # What the completion will list of the part that has just been answered.
    def _entry(self, values):
        item = self._session["complete"].get("item")
        record, headers = self._heard.get("record"), self._heard.get("headers")

        def at(path):
            value = _filled(path, values) if _braced(path) else value_at(path, record, headers)
            if value is None:
                raise conflict(self.ctx, "answered part " + str(values["number"]) + " without its " +
                               path + ", which the completion lists")
            return value

        if item is not None:
            return at(item) if isinstance(item, str) else {name: at(path) for name, path in item.items()}
        if record is None:
            raise conflict(self.ctx, "answered part " + str(values["number"]) + " without a record, "
                           "which the completion lists")
        return _unlinked(self._to.entity, self._session["part"], record)

    # What an operation is given: what found the upload, then what the model names.
    def _args(self, op, values=None):
        entity, state = self._to.entity, self._to.state
        args = {name: _arg_of(entity, state, op, name) for name in op.get("args") or []}
        for name, text in (op.get("fields") or {}).items():
            value = _filled(text, values) if values is not None and _braced(text) else \
                _record_value(entity, text, self._record)
            if value is not None:
                args[name] = wire_text(value) if name in (op.get("text") or []) else value
        return {name: value for name, value in args.items() if value is not None}

    # Runs an operation of the upload on an instance of its own, which the caller's
    # entity learns nothing from, and hears what it was answered.
    def _ask(self, role, args, piece=None, index=None, control=None):
        feature, entity = self._to.feature, self._to.entity
        op = self._session.get(role) or {"op": role}
        told = copy_of(entity) if op.get("entity") is None else _instance(entity._client, op["accessor"])
        select = {} if op.get("action") is None else {"$action": op["action"]}
        control = self._control() if control is None else control
        self._heard = control[HEARD]
        self._heard["of"] = {"entity": entity.get_name(), "key": _record_key(entity), "role": role,
                             "index": index, "count": self._count()}
        if piece is None:
            answer = getattr(told, op["op"])(dict(args, **select), control)
            return answer if isinstance(answer, list) else told
        to = self._session["part"]["bytes"]
        transfer = feature._transfer({"slot": "", "direction": "write"}, {}, None)
        transfer["total"] = piece.size
        if "link" == to["kind"]:
            filed = {"op": op["op"] if op["op"] in WRITES else "update", "action": op.get("action") or ""}
            feature._plugins["indirect"].write(feature, {
                "entity": told, "slot": to["slot"], "op": op["op"], "select": select,
                "direction": "write", "filed": filed, "parts": True,
            }, piece, {"args": args}, control, transfer)
        else:
            body = RAW_BODY if "raw" == to["kind"] else to["field"]
            getattr(told, op["op"])(dict(args, **select, **{body: piece}), dict(control, transfer=transfer))
        return told

    # How many parts the file has. An empty one is a part.
    def _count(self):
        return max(1, _times(self._size, self._to.state.get("part") or 1))

    def _control(self):
        ctrl = self._to.ctrl
        control = inner_ctrl(self.ctx, ctrl)
        control.pop("paging", None)
        control[HEARD] = {}
        if ctrl.get("explain") is not None:
            control["explain"] = ctrl["explain"]
        return control

    # The end of the upload: its completion where it has one, else its last part.
    def _finish(self, cursor):
        entity, state, complete = self._to.entity, self._to.state, self._session.get("complete")
        told = self._last if complete is None else None
        while complete is not None and told is None:
            while self._owed:
                self._send(cursor, self._owed[0])
                self._owed.pop(0)
            try:
                told = self._complete()
            except Exception as err:
                self._lack(cursor, err)
        if (complete or self._session["part"]).get("entity") is not None:
            state["answer"] = entity if complete is None else told
            return
        if told is not None:
            key = _record_key(entity)
            entity._match = dict(entity._match or {}, **({} if key is None else {_key_of(entity)[0]: key}))
            entity._data = told._data
        state["answer"] = entity

    # An API that still puts the parts together says when to ask again.
    def _complete(self):
        feature, state, complete = self._to.feature, self._to.state, self._session["complete"]
        options = feature._options.get("session")
        attempts = numeric_option((options if isinstance(options, dict) else {}).get("attempts"), ATTEMPTS, 1)
        args = self._args(complete, {"size": self._size, "sums": self._sums})
        if complete.get("list") is not None:
            args[complete["list"]] = vs.clone(state.get("parts") or [])
        asked = 0
        while True:
            told = self._ask("complete", args)
            status, after = self._heard.get("status"), (self._heard.get("headers") or {}).get("retry-after")
            wait = retry_after_ms(after or "", time.time() * 1000) if 202 == status else None
            if wait is None:
                return told
            asked += 1
            if attempts <= asked:
                err = conflict(self.ctx, "holds every part, and the API still works on them: send "
                               "again later, with the token, to ask it once more")
                err.status = status
                raise err
            feature._pause(self.ctx, wait, self._to.ctrl.get("signal"))

    # A completion that was refused goes again after the parts that the API's own list
    # lacks. Without one, or where it lacks none, the refusal stands.
    def _lack(self, cursor, refusal):
        state, held, heard = self._to.state, self._session.get("held"), self._heard
        status = status_of(refusal)
        if not 400 <= status < 500 or _passing(refusal) or status in UNEXPLAINED:
            raise refusal
        if self._lacked:
            raise self._incomplete(refusal, "also after they were sent again")
        if held is None:
            raise refusal
        try:
            records = self._listed(held)
        except Exception as err:
            if True is self._heard.get("sent") and _passing(err):
                raise
            self._heard = heard
            raise refusal from None
        first = self._session["part"].get("first", 1)
        listed = self._session["complete"].get("list") is not None
        lacked = [index for index in range(self._count()) if not any(
            _lists(record, state["parts"][index] if listed else first + index) for record in records)]
        self._heard = heard
        if not lacked:
            raise refusal
        self._lacked = [first + index for index in lacked]
        if not all(cursor.again(index * state["part"]) for index in lacked):
            raise self._incomplete(refusal, "and the source, a stream, cannot give them again")
        self._owed = lacked

    # The API's own list of the parts. Each page holds one at least, which bounds how
    # many are asked for.
    def _listed(self, held):
        control, args, records = self._control(), self._args(held), []
        # The paging feature keeps its place in the caller's own map.
        paging = control["paging"] = {}
        for _ in range(self._count()):
            page = self._ask("held", args, control=control)
            records += [one.data_get() for one in (page if isinstance(page, list) else [page])]
            if True is not paging.get("hasMore"):
                break
        return records

    def _incomplete(self, refusal, why):
        err = self.ctx.make_error("binary_parts_incomplete", "The API does not hold these parts of the "
                                  "upload: " + ", ".join(map(str, self._lacked)) + ". It refused to "
                                  "complete it (HTTP " + str(status_of(refusal)) + "), " + why + ".")
        err.__cause__, err.status = refusal, status_of(refusal)
        return err


class _PartsPlugin:
    name = "session-parts"
    dialect = "parts"
    far = PartsFar()

    def way(self, to):
        return _PartsWay(to)

    # An upload begins with a create, or goes on with the record that a load finds, and
    # its other operations take what either was given, but for the key of that call.
    def found(self, ctx, state):
        entity, opname = ctx.entity, getattr(ctx.op, "name", None)
        if opname not in ("create", "load") or \
                ((ctx.point or {}).get("select") or {}).get("$action") is not None:
            return state
        name, field = _key_of(entity)
        key = vs.getprop(ctx.result.resdata, field)
        of = wire_text(key) if _scalar(key) else None
        args = [arg for kind in ("query", "header", "cookie") for arg in call_args(ctx, kind)]
        own = key_header(ctx).lower()
        keys = [arg for arg, wire, _val, _held in args if own == wire.lower()]
        given = dict(getattr(ctx.spec, "params", None) or {})
        given.update({arg: val for arg, _wire, val, _held in args if _scalar(val)})
        given = {arg: val for arg, val in given.items() if _scalar(val) and arg not in keys}
        if "create" == opname:
            # A match from before this create would name another record.
            if of is not None and (entity._match or {}).get(name) is not None:
                entity._match = dict(entity._match, **{name: key})
            sent = {arg: vs.getprop(ctx.reqdata, arg)
                    for op in _operations(entity) for arg in op.get("args") or [] if arg not in keys}
            return {"of": of, "given": given,
                    "sent": {arg: val for arg, val in sent.items() if val is not None}}
        if of is not None and state.get("of") is not None and of != state["of"]:
            return {"of": of, "given": given}
        state["of"] = of if state.get("of") is None else state["of"]
        state["given"] = dict(state.get("given") or {}, **given)
        return state

    # The count of an upload is that of one record: an entity that stands for another
    # begins afresh.
    def counted(self, entity, state):
        key = _record_key(entity)
        of = None if key is None else wire_text(key)
        if of is not None and state.get("of") is not None and of != state["of"]:
            return {"of": of}
        state["of"] = of if state.get("of") is None else state["of"]
        return state

    # What another client needs to go on: all that the operations take from this entity.
    def token(self, entity, state):
        total = (_session_of(entity).get("size") or {}).get("total")
        ops, key = _operations(entity), _record_key(entity)
        match = {name: _arg_of(entity, state, op, name) for op in ops for name in op.get("args") or []}
        match.update({path: _record_value(entity, path) for path in _record_paths(ops)})
        match[_key_of(entity)[0]] = key
        match.update(entity.match_get() or {})
        token = {"match": {name: value for name, value in match.items() if _scalar(value)},
                 "offset": state.get("offset") or 0}
        size = state.get("size")
        if size is None and total is not None:
            size = _counted(_record_value(entity, total))
        part = _fixed_part(entity) if state.get("part") is None else state["part"]
        for name, value in (("size", size), ("sha256", state.get("sha256")), ("part", part),
                            ("parts", vs.clone(state.get("parts")))):
            if value is not None:
                token[name] = value
        return token, key

    # The entity that a token stands for. Its match takes what found the upload alone, so
    # that a value of the record fills no argument that happens to have its name.
    def resume(self, entity, given, invalid):
        offset, size, part, parts = map(given.get, ("offset", "size", "part", "parts"))
        listed = (_session_of(entity).get("complete") or {}).get("list")
        if part is not None and not whole(part, 1):
            raise invalid("holds a size of its parts that is no whole number above 0")
        if 0 < offset if part is None else 0 != offset % part and offset != size:
            raise invalid("holds an offset that no part ends at")
        if parts is not None and (not isinstance(parts, list) or None in parts):
            raise invalid("holds parts that are no list of what each was answered")
        sent = 0 if part is None else _times(offset, part)
        if 0 < sent and listed is not None if parts is None else \
                sent != len(parts) and not (0 == size and part is not None and 1 == len(parts)):
            raise invalid("holds another number of parts than its offset says")

        name, ops = _key_of(entity)[0], _operations(entity)
        recorded = _record_paths(ops) + [arg for op in ops for arg in op.get("args") or []
                                         if not _args_named(entity, op, arg)]
        fresh = entity.make()
        fresh.data_set(dict(given["match"]))
        fresh.match_set({arg: value for arg, value in given["match"].items()
                         if name == arg or arg not in recorded})
        state = {"offset": offset, "size": size, "sha256": given.get("sha256"), "part": part,
                 "resumed": True}
        if parts is not None:
            state["parts"] = vs.clone(parts)
        return fresh, self.counted(fresh, state), _record_key(fresh)


binary_session_parts = _PartsPlugin()
