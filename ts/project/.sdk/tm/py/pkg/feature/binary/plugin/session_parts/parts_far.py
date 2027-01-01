# ProjectName SDK binary feature: the far end of an upload in parts
#
# The API where a file goes in parts, as the mock of test mode stands for it.
# The mock has a lock for its records and one for its files, and neither is
# held while this calls it.

from __future__ import annotations
from types import SimpleNamespace

from projectname_sdk.feature.binary.BinarySession import HEADER, PARTS, entity_fact
from projectname_sdk.utility.param import param_value
from projectname_sdk.utility.plain import wire_text
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


# How large the parts are of an upload whose create says nothing of it.
PART_SIZE = 8388608


def _upload_key(entity, key):
    return entity, wire_text(key)


def _action_of(point):
    return ((point or {}).get("select") or {}).get("$action")


# The session that the config says an entity opens, and the name and the field of its key.
def _session_of(ctx, entity):
    fact = entity_fact(ctx, entity)
    key = fact.get("id") or {}
    return fact.get("session") or {}, key.get("name") or "id", key.get("field") or "id"


# What a call of the way's says that it is.
def _heard_of(ctx):
    heard = getattr(getattr(ctx, "ctrl", None), "_heard", None)
    return None if heard is None else heard.get("of")


# What the way says of its call, with what the mock has of the upload: its record, and
# by their place the parts, one of which has no data while only its link was asked for.
# None where the upload has ended, or its record is gone.
def _upload_of(mock, ctx, of):
    session, _, field = _session_of(ctx, of["entity"])
    at, own = _upload_key(of["entity"], of["key"]), wire_text(of["key"])
    with mock._mock_lock:
        records = (mock._records.get(of["entity"]) or {}).values()
        record = vs.clone(next((one for one in records if own == wire_text(one.get(field))), None))
    with mock._slots_lock:
        parts = mock._uploads.setdefault(at, {})
    return None if record is None or parts is None else \
        SimpleNamespace(**of, at=at, record=record, session=session, parts=parts)


def _there(upload):
    parts = (upload.parts.get(index) or {} for index in range(upload.count))
    return [part for part in parts if part.get("data") is not None]


# The paths that an operation, or an entry of a list, takes its values from.
def _paths_in(texts):
    held = [texts] if isinstance(texts, str) else (texts or {}).values()
    return [path for path in held if "{" not in path]


# Puts a value at each of these paths where the record has none, as the API would.
def _fill(record, paths, value=None):
    for path in paths:
        if not path.startswith(HEADER) and vs.getpath(record, path) is None:
            vs.setpath(record, path, wire_text(record["id"]) + "-" + path if value is None else value)


# The record of another entity that an upload's own names, else the first there is.
def _beside(mock, entity, record):
    with mock._mock_lock:
        held = mock._records.get(entity) or {}
        named = held.get(wire_text(record.get(entity + "_id")))
        return vs.clone(held[min(held)] if named is None and held else named)


# The call with which the model gives an upload up is the caller's own.
def _ended(mock, ctx):
    op, point = ctx.op, ctx.point
    session, name, _ = _session_of(ctx, op.entity)
    abort = session.get("abort") or {}
    if op.name == abort.get("op") and _action_of(point) == abort.get("action") and \
            abort.get("entity") is None:
        with mock._slots_lock:
            mock._uploads[_upload_key(op.entity, param_value(ctx, point, name))] = None


def _part(mock, ctx, upload, fetchdef, respond):
    part, complete = upload.session["part"], upload.session.get("complete")
    number = part.get("first", 1) + upload.index
    told = upload.record if complete is None and part.get("entity") is None else \
        {"id": wire_text(upload.record["id"]) + "-" + str(number)}
    _fill(told, _paths_in((complete or {}).get("item")))
    with mock._slots_lock:
        upload.parts[upload.index] = {"record": {"number": number, **told}}
    headers = mock._linked(ctx, told) if "link" == part["bytes"]["kind"] else \
        _keep(mock, upload, mock.file_sent(fetchdef, part["bytes"].get("field")))
    return respond(200, told, {"headers": headers})


# The last part ends an upload that no operation completes.
def _keep(mock, upload, sent):
    complete = upload.session.get("complete")
    headers = {path[len(HEADER):].lower(): sent["etag"]
               for path in _paths_in((complete or {}).get("item")) if path.startswith(HEADER)}
    with mock._slots_lock:
        asked = (upload.parts.get(upload.index) or {}).get("record") or {}
        upload.parts[upload.index] = {"data": sent["data"], "record": {**asked, **headers}}
    if complete is None and upload.index + 1 == upload.count == len(_there(upload)):
        _join(mock, upload)
        with mock._slots_lock:
            mock._uploads.pop(upload.at, None)
    return headers


def _complete(mock, upload, respond):
    entity, has = upload.session["complete"].get("entity"), len(_there(upload))
    made = upload.record if entity is None else _beside(mock, entity, upload.record)
    if has < upload.count or made is None:
        return respond(400, None, {"statusText": "The upload has " + str(has) + " of its " +
                                   str(upload.count) + " parts" if has < upload.count else
                                   "The mock has no " + entity + " for the upload to go to"})
    _join(mock, upload)
    with mock._slots_lock:
        mock._uploads[upload.at] = None
    return respond(200, made)


# Gives the slot that the upload is for its file, where the mock has the record.
def _join(mock, upload):
    slot = upload.session.get("slot")
    to = (slot or {}).get("entity") or upload.entity
    made = upload.record if to == upload.entity else _beside(mock, to, upload.record)
    if slot is not None and made is not None:
        mock.fill(to, made["id"], slot.get("action") or "",
                  b"".join(part["data"] for part in _there(upload)))


class PartsFar:
    # Answers a call of the way's. Any other is the mock's to answer.
    def answer(self, mock, ctx, fetchdef, respond):
        of = _heard_of(ctx)
        if of is None:
            return _ended(mock, ctx)
        upload = _upload_of(mock, ctx, of)
        if upload is None:
            return respond(404, None, {"statusText": "Not found"})
        if "part" == of["role"]:
            return _part(mock, ctx, upload, fetchdef, respond)
        if "complete" == of["role"]:
            return _complete(mock, upload, respond)
        return respond(200, [vs.clone(part["record"]) for part in _there(upload)]) \
            if "held" == of["role"] else None

    # An upload begins with its record, which has what its operations take from it.
    def opened(self, mock, ctx, record):
        session, _, field = _session_of(ctx, ctx.op.entity)
        if PARTS != session.get("dialect") or _action_of(ctx.point) is not None:
            return
        with mock._slots_lock:
            mock._uploads.pop(_upload_key(ctx.op.entity, record.get(field)), None)
        for role in ("part", "complete", "abort", "held"):
            _fill(record, _paths_in((session.get(role) or {}).get("fields")))
        size = session.get("size") or {}
        if isinstance(size.get("part"), str):
            _fill(record, [size["part"]], min(size.get("max") or PART_SIZE, PART_SIZE))

    # Takes the bytes of a part at its link. None where they are of no part.
    def takes(self, mock, ctx, sent):
        of = _heard_of(ctx)
        if of is None:
            return None
        upload = _upload_of(mock, ctx, of)
        return {} if upload is None else _keep(mock, upload, sent)
