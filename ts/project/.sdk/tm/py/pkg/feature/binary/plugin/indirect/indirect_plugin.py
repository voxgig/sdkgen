# ProjectName SDK binary feature: a file that moves by a link

from __future__ import annotations
import base64
import re
import time
from types import SimpleNamespace

from projectname_sdk.core.binary_source import BodyPlan, as_source, in_memory, is_stream
from projectname_sdk.core.control import signal_set
from projectname_sdk.core.helpers import random_hex
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.feature.binary.BinarySession import session_plugin, whole
from projectname_sdk.feature.binary.plugin.indirect.link_request import (
    admit, answered, ask, direct_allowed, end_of, failed, header_texts, hookless, iso_time,
    key_header, link_refused, noted, parsed, raised, url_of)
from projectname_sdk.feature.binary.plugin.indirect.link_session import (
    LinkWay, abandon, resumed, session_dialect, token_link)
from projectname_sdk.utility.make_fetch_def import plan_body
from projectname_sdk.utility.media import header_value, stream_bytes
from projectname_sdk.utility.option import OPTION, option
from projectname_sdk.utility.plain import name_map, wire_text
from projectname_sdk.utility.prepare_headers import drop_headers
from projectname_sdk.utility.transfer import cancel_body, numeric_option, register_capability
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs


ATTEMPTS = 5

# This near its end, in milliseconds, a link that has been used, or that a
# record held, is asked for again.
MARGIN = 60000

# Another link would be answered the same: too large, a wrong range, too often.
STANDING = (413, 416, 429)

GONE = (401, 403, 410)

# The methods that move a file, by its direction.
METHODS = {"read": ("GET",), "write": ("PUT", "POST", "PATCH")}

FORM_FILE = "file"

# Begins the path of a part that stands in a header of the answer.
HEADER = "header:"

# A URL, or a path from the root of its server: any other text is relative to
# the path of the answer that it stands in.
_ROOTED = re.compile(r"\s*(?:[a-z][a-z0-9+.-]*:)?[/\\]", re.IGNORECASE)

OCTET_MEDIA = "application/octet-stream"

_HEX = {64: "sha-256", 128: "sha-512"}
_BASE64 = {43: "sha-256", 86: "sha-512"}
_DIGEST_FIELD = re.compile(r"sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):", re.IGNORECASE)


# The value a part's path names, in an answer's record or among its headers.
def _value_at(path, record, headers):
    if not isinstance(path, str) or "" == path:
        return None
    if path.startswith(HEADER):
        return header_value(headers, path[len(HEADER):].lower()) or None
    at = record
    for name in path.split("."):
        at = vs.getprop(at, name)
    return at


# None where the link states no field, and names none for the file.
def _form_of(stated, named=None):
    file = named or FORM_FILE
    fields = {name: value for name, value in (name_map(stated) or {}).items()
              if value is not None and file != name}
    return None if named is None and not fields else {"fields": fields, "file": file}


# A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
# Anything else counts as none.
def _digest_of(stated):
    text = stated.strip() if isinstance(stated, str) else ""
    field = _DIGEST_FIELD.fullmatch(text)
    if re.fullmatch(r"[0-9a-fA-F]+", text) and len(text) in _HEX:
        return {"algorithm": _HEX[len(text)],
                "value": base64.b64encode(bytes.fromhex(text)).decode("ascii")}
    bare = (text if field is None else field.group(1)).rstrip("=")
    algorithm = _BASE64.get(len(bare)) if re.fullmatch(r"[A-Za-z0-9+/]+", bare) else None
    if algorithm is None or (field is not None and not text.lower().startswith(algorithm)):
        return None
    return {"algorithm": algorithm, "value": bare + "=" * (-len(bare) % 4)}


def _points_of(ctx, entity, op):
    entities = (ctx.config or {}).get("entity") or {}
    ops = (entities.get(entity.get_name()) or {}).get("op") or {}
    return (ops.get(op) or {}).get("points") or []


def _action_of(select):
    return (select or {}).get("$action") or ""


# One call by a link: the operation that hands the link out, and within its
# run the leg, the request at the link's URL, or the requests of the upload
# session that it opens.
class _LinkCall:
    def __init__(self, feature, call, transfer, peek=False):
        self._feature = feature
        self._call = call
        self._transfer = transfer
        self._peek = peek
        self._link = None
        # Whether the link is one the entity's record held before the call.
        self._held = False
        self._links = 0
        self._legs = 0
        # What a write was given for an upload session: its options, and the
        # token of one that it takes up again.
        self._opts = {}
        self._token = None
        # The operation's own context: its control keeps what it failed with.
        self._ran = None

    def run(self, opts=None, ctrl=None):
        if isinstance(self._call["entity"], BinaryLink):
            self._alone(ctrl)
        else:
            self._operate(opts, ctrl)

    def write(self, source, opts=None, ctrl=None):
        transfer = self._transfer
        self._opts = opts or {}
        held = self._source_of(source, self._opts.get("digest"), (ctrl or {}).get("signal"))
        transfer["source"] = held
        transfer["total"] = None if held is None else held.size
        try:
            self._sessions()
            self.run(opts, ctrl)
        finally:
            # A stream that no request came to read is let go all the same.
            release = getattr(held, "release", None)
            if callable(release):
                release()

    # What a write was handed, checked before a link to it is asked for. None
    # where the call is given up on as its stream is read: its run then says so.
    def _source_of(self, given, digest, signal):
        ctx = self._call["entity"]._entctx
        if digest is not None:
            raise ctx.make_error("binary_link_refused", "The digest option sends a header, and a "
                                 "file sent to a link goes with none but those that the link states.")
        if is_stream(given):
            given, err = stream_bytes(ctx, given, signal)
            if err is not None:
                if signal_set(signal):
                    return None
                raise err
        source = as_source(given)
        if source is None:
            raise ctx.make_error("binary_source_refused", "put() takes bytes, a string, a stream "
                                 "or a source built by client.binary.")
        if source.spent:
            raise ctx.make_error("binary_source_spent", "A stream source is read once, and this "
                                 "one has been: build a new one to send it again.")
        return source

    # What the upload sessions that this call may open ask of it, checked before
    # any request: a file that none of its links takes is refused at once.
    def _sessions(self):
        entity, select = self._call["entity"], self._call["select"]
        ctx = entity._entctx
        points = [{"links": [entity._fact("write")]}] if isinstance(entity, BinaryLink) else \
            [point for point in _points_of(ctx, entity, self._call["op"])
             if _action_of(select) == _action_of(point.get("select"))]

        def stated():
            return [fact for point in points for fact in self._facts(point)]

        if self._opts.get("resume") is not None:
            dialects = [fact["session"] for fact in stated() if fact.get("session") is not None]
            self._token = resumed(ctx, self._opts["resume"], {
                "entity": entity, "slot": self._call["slot"], "dialects": dialects})
        refusal = None
        for fact in stated():
            try:
                if fact.get("session") is not None:
                    self._dialect(fact)
                return
            except Exception as err:
                refusal = refusal or err
        if refusal is not None:
            raise refusal

    def _dialect(self, fact):
        return session_dialect(self._feature, self._call, fact, self._transfer.get("source"),
                               self._size())

    def _size(self):
        source, token = self._transfer.get("source"), self._token
        given = (self._opts.get("size"), None if source is None else source.size,
                 None if token is None else token["size"])
        return next((n for n in given if whole(n)), None)

    # The run of the link's own operation, which the leg is a part of.
    def _operate(self, opts, ctrl):
        call, transfer = self._call, self._transfer
        entity, args = call["entity"], (opts or {}).get("args")
        if args is not None and not isinstance(args, dict):
            raise entity._entctx.make_error("request_args_invalid", "The args option is a plain "
                                            "object: the fields that the operation which answers "
                                            "the link takes.")
        transfer.update(
            via="link", filed=call["filed"], held=self._token is not None or not self._asks(),
            linking=lambda point: 0 < len(self._facts(point)),
            before=self._before, answered=self._answered, again=self._again)
        getattr(entity, call["op"])(dict(args or {}, **call["select"]),
                                    dict(ctrl or {}, transfer=transfer))
        ran = self._ran is not None and self._ran.ctrl.err is None
        if self._writes() and not self._peek and ran and self._complete(ctrl):
            self._ended()

    def _again(self, ctx, headers):
        return ProjectNameResponse(self._fetch(ctx, self._asking(headers)))

    # A session that has done all it was opened for leaves no token.
    def _ended(self):
        if self._link is not None and self._link["fact"].get("session") is not None:
            self._feature._drop_session(self._link["url"])

    # The operation that tells the API its bytes have arrived, as any other call
    # of it: False where that fails without a raise. The entity takes the answer
    # only where that is its own record.
    def _complete(self, ctrl):
        entity, link = self._call["entity"], self._link
        end = None if link is None else link["fact"].get("complete")
        if end is None:
            return True
        ctx = entity._entctx
        told = entity.make()
        told._data, told._match = vs.clone(entity._data), vs.clone(entity._match)

        # The control never shows its error to its caller here, so each failure
        # is raised, and dropped where the caller asked for none.
        passed = {name: value for name, value in (ctrl or {}).items()
                  if name not in ("accept", "explain", "progress", "throw", "throw_err")}
        passed["throw_err"] = True
        if passed.get("headers") is not None:
            passed["headers"] = dict(name_map(passed["headers"]) or {})
            drop_headers(passed["headers"], [key_header(ctx).lower()])
        try:
            getattr(told, end["op"])(_end_args(link), passed)
        except Exception:
            if False is self._ran.ctrl.throw_err:
                return False
            raise

        field = ((ctx.config["entity"].get(entity.get_name()) or {}).get("id") or {}).get("field")
        own = (entity._data or {}).get(field)
        own = (entity._match or {}).get(field) if own is None else own
        if own is not None and wire_text(own) == wire_text((told._data or {}).get(field)):
            entity._data, entity._match = told._data, told._match
        return True

    # A link the caller gave: no operation, so no hooks, and held by the
    # client's allow options as direct() is.
    def _alone(self, ctrl):
        transfer, link = self._transfer, self._call["entity"]
        root = link._client._rootctx
        direct_allowed(root)
        transfer["owner"] = link
        transfer["again"] = self._again

        def run(ctx):
            if transfer.get("ifMatch") is not None or transfer.get("ifNoneMatch") is not None:
                raise ctx.make_error("binary_link_refused", "ifMatch and ifNoneMatch go with the "
                                     "request for a link, and none is asked for here.")
            self._take(link._link(ctx, self._call["direction"], self._token is not None))
            self._move(ctx)
            self._ended()

        hookless(root, ctrl, transfer, run)

    def _writes(self):
        return "write" == self._call["direction"]

    def _plain(self):
        return "" == _action_of(self._call["select"])

    # Whether asking again changes nothing at the API: an action hands out
    # links, and a plain load reads.
    def _asks(self):
        return not self._plain() or "load" == self._call["op"]

    # Another link and its leg stay within the attempts a transfer has.
    def _renewable(self):
        return self._asks() and max(self._links, self._legs) < \
            numeric_option(self._feature._options.get("attempts"), ATTEMPTS, 1)

    # The URL of the operation's own request, which a link in its answer may be
    # relative to.
    def _asked_at(self, ctx):
        result, ctx.result = ctx.result, ProjectNameResult({})
        url, err = ctx.utility.make_url(ctx)
        ctx.result = result
        if err is not None:
            raise link_refused(ctx, "it is relative to the URL of an answer, and the entity does "
                               "not hold what that URL is made of")
        return url

    # Before the operation's request: the entity's record may hold the link, and
    # a token does. Then nothing is asked, and the answer the steps after it read
    # is empty.
    def _before(self, ctx):
        self._ran = ctx
        transfer, token = self._transfer, self._token
        if (token is None and not self._plain()) or ctx.out.get("request") is not None:
            return
        asks = token is None and self._asks()
        if transfer.get("ifMatch") is not None or transfer.get("ifNoneMatch") is not None:
            if not asks:
                ctx.out["request"] = ctx.make_error("binary_link_refused", "ifMatch and "
                                                    "ifNoneMatch go with the request for a link, "
                                                    "and this link is one the entity holds already.")
            return
        base = str(ctx.spec.base or "")

        def read(at):
            return self._read(ctx, ctx.entity._data, None, at) if token is None else \
                dict(token_link(token, self._facts(ctx.point)[0], parsed(base)), used=False)

        try:
            link = read(base)
            # Which answer a record came from is not known: a list's has another URL.
            if asks and (link is None or link.get("relative") or not _fresh(link, ctx.entity._data)):
                return
            if link is None:
                raise self._missing(ctx)
            self._take(read(self._asked_at(ctx)) if link.get("relative") else link)
            self._held = True
            ctx.result = ProjectNameResult({})
            ctx.response = ProjectNameResponse({"status": 200})
            ctx.out["request"] = ctx.response
        except Exception as err:
            ctx.out["request"] = err

    def _answered(self, ctx):
        kept = False
        try:
            if not self._held:
                self._take(self._given(ctx))
            if self._peek:
                self._transfer["stated"] = _shown(self._link)
            else:
                self._move(ctx)
                # The answer to a plain load is the entity's record.
                kept = not self._held and self._plain() and "load" == ctx.op.name
        finally:
            if not kept:
                result = ctx.result
                result.body = result.text = result.resdata = result.resmatch = None
                ctx.out["result"] = result

    def _move(self, ctx):
        transfer = self._transfer
        try:
            if self._link["fact"].get("session") is not None:
                self._session(ctx)
                return
            answer = self._fetch(ctx, self._asking())
            if self._writes():
                cancel_body(answer)
                self._feature._stored(transfer, ProjectNameResponse(answer))
                return
            # The reader counts the body it reads as an attempt.
            transfer["attempt"] = self._legs - 1
            transfer["receive"](ctx, ProjectNameResponse(answer))
        finally:
            transfer["leg"] = False

    # The file goes to an upload session in appends. All of them are this one
    # transfer, and one that fails for good leaves the slot its token.
    def _session(self, ctx):
        feature, transfer, token, link = self._feature, self._transfer, self._token, self._link
        way = LinkWay(feature, ctx, self._call, link, self._dialect(link["fact"]), self._size(), token)
        state = {} if token is None else {"size": token["size"], "offset": token["offset"],
                                          "sha256": token.get("sha256"), "resumed": True}
        transfer["link"] = link["fact"]
        transfer["leg"] = True
        try:
            feature._sessions.drive(way, state, transfer["source"], transfer, self._opts,
                                    {"signal": ctx.ctrl.signal})
        except Exception as err:
            status = getattr(err, "status", None)
            ctx.result.status = -1 if status is None else status
            if state.get("refused") is not None or \
                    "binary_session_expired" == getattr(err, "code", None):
                self._ended()
            raise
        feature._stored(transfer, way.last)
        if way.answer is not None:
            transfer["info"]["answer"] = way.answer

    # What a read's leg asks of the file, a resume's own part and validator over
    # the call's.
    def _asking(self, over=None):
        return {} if self._writes() else dict(self._feature._file_headers(self._transfer),
                                              **(over or {}))

    # The link in the answer the operation has just had.
    def _given(self, ctx):
        result = ctx.result
        if 300 <= result.status:
            raise ctx.make_error("request_status", "request: " + str(result.status) + ": " +
                                 result.status_text)
        result.ok = True
        ctx.utility.transform_response(ctx)
        result.ok = False
        record = result.resdata
        if isinstance(record, list):
            record = record[0] if record else None
        link = self._read(ctx, record, result.headers, ctx.out.get("answer_url") or ctx.spec.url)
        if link is None:
            raise self._missing(ctx)
        return link

    # The links a point states for this slot, in this direction: to the file,
    # then to an upload session that the SDK knows. A token goes by one of its
    # own kind alone.
    def _facts(self, point):
        facts = [fact for fact in (point or {}).get("links") or []
                 if self._call["slot"] == fact["slot"] and self._call["direction"] == fact["dir"]]
        session = [fact for fact in facts
                   if self._writes() and session_plugin(fact.get("session")) is not None]
        if self._token is not None:
            return [fact for fact in session if self._token["dialect"] == fact["session"]]
        return [fact for fact in facts if fact.get("session") is None] + session

    # The first of them that the record holds.
    def _read(self, ctx, record, headers, at):
        def stated(path):
            return _value_at(path, record, headers)

        def each(paths):
            held = {name: stated(path) for name, path in (paths or {}).items()}
            return {name: value for name, value in held.items() if value is not None}

        fact = next((fact for fact in self._facts(ctx.point)
                     if stated(fact["url"]) not in (None, "")), None)
        if fact is None:
            return None
        base, send, named, writes = parsed(at), fact.get("send") or {}, fact.get("headers"), self._writes()
        form = _form_of(stated(fact.get("fields")), send.get("file")) \
            if writes and fact.get("session") is None else None
        return {
            "url": url_of(ctx, stated(fact["url"]), base),
            # The request that answered it, where there was one.
            "from": base,
            "relative": _ROOTED.match(wire_text(stated(fact["url"]))) is None,
            "fact": fact,
            "method": str(stated(fact.get("method")) or send.get("method") or
                          ("GET" if not writes else "PUT" if form is None else "POST")).upper(),
            "headers": dict(header_texts(send.get("headers")),
                            **header_texts(stated(named) if isinstance(named, str) else each(named))),
            "form": form,
            "completes": each((fact.get("complete") or {}).get("fields")),
            "digest": _digest_of(stated(fact.get("digest"))),
            "ends": end_of(stated(fact.get("expires"))),
            "used": False,
        }

    def _missing(self, ctx):
        call, action = self._call, _action_of(self._call["select"])
        places = [fact["url"] for fact in self._facts(ctx.point)]
        return ctx.make_error(
            "binary_link_missing", 'The binary slot "' + call["slot"] + '" of entity "' +
            call["entity"].get_name() + '" is ' + ("written" if self._writes() else "read") +
            " by a link, and " + ("the answer to " if self._asks() else
                                  "the record that the entity has from ") + call["op"] +
            ("" if "" == action else " (" + action + ")") + " holds none at " +
            (" or ".join(places) or "the place the model names") + ".")

    def _take(self, link):
        self._links += 1
        self._link = link
        self._transfer["media"] = link["fact"].get("media") or "*/*"
        self._transfer["digest"] = link.get("digest")

    # Asks the link's operation again, for a link under a key of its own.
    def _renew(self, ctx):
        utility, result = ctx.utility, ctx.result
        self._transfer["leg"] = False
        self._transfer["link"] = None
        _rekey(ctx)
        ctx.out["request"] = None
        ctx.out["request"], err = utility.make_request(ctx)
        # The step that waits on this one holds the call's result.
        vars(result).update(vars(ctx.result))
        ctx.result = result
        if err is not None:
            raise raised(err)
        utility.result_basic(ctx)
        utility.result_headers(ctx)
        utility.result_body(ctx)
        utility.graphql_errors(ctx)
        if result.err is not None:
            raise raised(result.err)
        self._held = False
        self._take(self._given(ctx))

    # The answer that carries the file, or takes it, by a new link where one used
    # before is about to end or the far end refuses the one in hand: once each.
    def _fetch(self, ctx, headers):
        writes, renewed = self._writes(), False
        if self._link["used"] and _due(self._link) and self._renewable():
            self._renew(ctx)
        while True:
            answer = self._leg(ctx, headers)
            status = ctx.result.status
            if status in (200, 206) or (writes and 200 <= status < 300):
                return answer
            if not renewed and 400 <= status < 500 and status not in STANDING and \
                    self._renewable() and (not writes or self._transfer["source"].replayable):
                cancel_body(answer)
                self._renew(ctx)
                renewed = True
                continue
            if status in GONE:
                raise failed(ctx, answer, "The link to the file is no longer accepted",
                             "binary_link_expired")
            raise failed(ctx, answer, "The file could not be " + ("written" if writes else "read") +
                         " by its link")

    def _leg(self, ctx, headers):
        link, transfer, writes = self._link, self._transfer, self._writes()
        method, moving = link["method"], METHODS[self._call["direction"]]
        admit(ctx, link, method, None if method in moving else "it is for a " + method +
              ", and a file is " + ("written" if writes else "read") + " with " + " or ".join(moving))

        link["used"] = True
        self._legs += 1
        transfer["link"] = link["fact"]
        transfer["leg"] = True
        ctx.result.status = -1

        sent = {"method": method, "signal": ctx.ctrl.signal, "headers": dict(link["headers"], **headers)}
        plan = None
        try:
            if writes:
                plan = self._load(ctx, link, sent)
            else:
                transfer["attempt"] = self._legs
            # An attempt past its limit goes on in another thread, and reads this.
            sent["transfer"] = dict(transfer)
            answer = answered(ctx, *self._feature._ready(ctx, transfer, method,
                                                         lambda: ask(ctx, link, sent)))
        except Exception as err:
            # A source that failed as it was read says why; the transport names itself.
            raise (None if plan is None else plan.failure) or err from None
        finally:
            if plan is not None:
                plan.release()
        if writes and plan is None:
            transfer["count"] = transfer["total"]
        noted(ctx, link, answer)
        return answer

    # Puts the file into a write's request, as it is or in the link's form. A
    # source read as it is sent goes by a plan, any other from memory.
    def _load(self, ctx, link, sent):
        transfer, form, headers = self._transfer, link.get("form"), sent["headers"]
        source, media = transfer["source"], self._media(ctx, link["fact"])
        if form is None:
            headers["content-type"] = headers.get("content-type") or source.type or media or OCTET_MEDIA
            body = source.data if in_memory(source) else BodyPlan([source], headers["content-type"])
        else:
            encoded = _encode_form(ctx, form, source, media)
            headers["content-type"], body = encoded["type"], encoded["body"]
        headers.pop("content-length", None)
        if isinstance(body, BodyPlan):
            plan_body(ctx, body, sent)
            return body
        transfer["attempt"] += 1
        transfer["count"] = 0
        sent["body"] = body
        return None

    # The type the model declares for the slot, where it is one and no pattern:
    # that of the operation that writes it directly, else the link's.
    def _media(self, ctx, fact):
        call = self._call
        direct = next((point["body"] for point in
                       _points_of(ctx, call["entity"], call["filed"].get("op"))
                       if "raw" == (point.get("body") or {}).get("kind") and
                       call["slot"] == _action_of(point.get("select"))), {})
        return next((media for media in (direct.get("media"), fact.get("media"))
                     if isinstance(media, str) and "" != media and "*" not in media), None)


# The form that a link takes its file in, by the encoder that the SDK's own
# multipart bodies have.
def _encode_form(ctx, form, source, media):
    encode = (getattr(ctx.utility, "codec", None) or {}).get("multipart")
    if not callable(encode):
        raise ctx.make_error("body_codec_missing", "This SDK was generated without a multipart encoder.")
    fields = [{"name": name} for name in form["fields"]]
    fields.append({"name": form["file"], "binary": True, "media": media})
    encoded, err = encode(SimpleNamespace(
        utility=ctx.utility, make_error=ctx.make_error,
        point={"body": {"kind": "multipart", "fields": fields}}), form["fields"], {form["file"]: source})
    if err is not None:
        raise err
    return encoded


# Whether a link the entity's record held can still be used: it states no end,
# or a time that is not near. A lifetime counts from an answer long past, and an
# end in a header went with that answer.
def _fresh(link, record):
    expires, ends = link["fact"].get("expires"), link["ends"]
    if ends is not None:
        return not ends["lasting"] and not _due(link)
    return not str(expires).startswith(HEADER) and _value_at(expires, record, None) is None


def _due(link):
    return link.get("ends") is not None and link["ends"]["at"] - 1000 * time.time() < MARGIN


def _shown(link):
    fact, form = link["fact"], link.get("form")
    out = {"url": link["url"]}
    if fact.get("session") is None:
        out["method"] = link["method"]
    else:
        out["session"] = fact["session"]
    out["headers"] = dict(link["headers"])
    if form is not None:
        out["fields"], out["file"] = dict(form["fields"]), form["file"]
    if link.get("ends") is not None:
        out["expires"] = iso_time(link["ends"]["at"])
    if "write" == fact["dir"] and fact.get("complete") is not None:
        out["complete"] = _end_args(link)
    return out


# What the operation that ends a write takes beside the arguments of the match.
def _end_args(link):
    action = (link["fact"].get("complete") or {}).get("action")
    return dict({} if action is None else {"$action": action}, **(link.get("completes") or {}))


# A server that honours the first request's key would answer it again, with
# the link that has just been refused.
def _rekey(ctx):
    name = key_header(ctx).lower()
    sent = next((key for key in ctx.spec.headers or {} if name == str(key).lower()), None)
    if sent is None:
        return
    ctx.spec.headers = dict(ctx.spec.headers)
    drop_headers(ctx.spec.headers, [name])
    for feature in ctx.client.features:
        if "idempotency" == getattr(feature, "name", None):
            feature.PreRequest(ctx)
    if "" == header_value(ctx.spec.headers, name):
        ctx.spec.headers[sent] = random_hex(12)


def _base_of(ctx):
    return parsed(str(option(ctx, OPTION["base"]) or ""))


# A file at a URL the caller holds, with a slot handle's methods. There is no
# operation to ask for another link, so its first refusal fails. Its URL is a
# secret, which slots keep out of `vars()`.
class BinaryLink:
    __slots__ = ("_entctx", "_client", "_url", "_opts", "_ends", "_binary_info", "_binary_tokens",
                 "__weakref__")

    def __init__(self, ctx, url, opts=None):
        self._entctx = ctx.utility.make_context({"opname": "direct"}, ctx)
        self._client = ctx.client
        self._url = url_of(self._entctx, url, _base_of(ctx))
        self._opts = dict(opts or {})
        session = self._opts.get("session")
        if session is not None and session_plugin(session) is None:
            raise self._entctx.make_error("binary_link_refused", "The session option of "
                                          "client.binary.link() names no upload session that this "
                                          "SDK knows.")
        # A number of seconds counts from here, not from each call.
        end = end_of(self._opts.get("expires"))
        self._ends = None if end is None else end["at"]
        register_capability(self._entctx, self._url)

    def bytes(self, opts=None, ctrl=None):
        return self._client._binary.bytes(self._call("read"), opts, ctrl)

    def put(self, source, opts=None, ctrl=None):
        return self._client._binary.put(self._call("write"), source, opts, ctrl)

    def stream(self, opts=None, ctrl=None):
        return self._client._binary.stream(self._call("read"), opts, ctrl)

    def open(self, opts=None, ctrl=None):
        return self.stream(opts, ctrl)

    def pipe(self, sink, opts=None, ctrl=None):
        return self._client._binary.pipe(self._call("read"), sink, opts, ctrl)

    def save(self, path, opts=None, ctrl=None):
        return self._client._binary.save(self._call("read"), path, opts, ctrl)

    def save_into(self, directory, opts=None, ctrl=None):
        return self._client._binary.save_into(self._call("read"), directory, opts, ctrl)

    def info(self):
        return self._client._binary.info(self, "")

    def token(self):
        return self._client._binary.token(self, "")

    def get_name(self):
        return "link"

    def match_get(self):
        return {}

    def _fact(self, direction):
        fact = {"url": "", "slot": "", "dir": direction, "media": self._opts.get("type")}
        if self._opts.get("session") is not None:
            fact["session"] = self._opts["session"]
        return fact

    # The link as a call uses it, one past the end its caller stated refused: an
    # upload that is taken up again goes by the end in its token. The method
    # given is that of a write.
    def _link(self, ctx, direction, resumes):
        opts, read, ends = self._opts, "read" == direction, self._ends
        if opts.get("session") is not None and read:
            raise link_refused(ctx, "it opens an upload session, which is written and never read")
        if not resumes and ends is not None and ends <= 1000 * time.time():
            raise ctx.make_error("binary_link_expired", "The link to the file ended at " +
                                 iso_time(ends) + ".")
        return {
            "url": self._url, "from": _base_of(ctx), "fact": self._fact(direction),
            "method": "GET" if read else str(opts.get("method") or "PUT").upper(),
            "headers": header_texts(opts.get("headers")),
            "digest": _digest_of(opts.get("digest")),
            "ends": None if opts.get("session") is None or ends is None else
            {"at": ends, "lasting": False},
            "used": False,
        }

    # Never the URL, which is a secret.
    def to_json(self):
        return {"binary$": "link"}

    def __repr__(self):
        return "BinaryLink()"

    def _call(self, direction):
        return {"entity": self, "slot": "", "op": "direct", "select": {}, "direction": direction,
                "filed": {}}


class _IndirectPlugin:
    name = "indirect"

    def source(self, ctx, url, opts=None):
        return BinaryLink(ctx, url, opts)

    def read(self, feature, call, opts, ctrl, transfer):
        _LinkCall(feature, call, transfer).run(opts, ctrl)

    def write(self, feature, call, source, opts, ctrl, transfer):
        _LinkCall(feature, call, transfer).write(source, opts, ctrl)

    # The link as data; no byte moves.
    def show(self, feature, call, opts, ctrl, transfer):
        _LinkCall(feature, call, transfer, True).run(opts, ctrl)

    def abort(self, root, given, ctrl=None):
        abandon(root, given, ctrl)


binary_indirect = _IndirectPlugin()
