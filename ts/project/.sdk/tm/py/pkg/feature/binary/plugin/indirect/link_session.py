# ProjectName SDK binary feature: an upload session at the URL of a link

from __future__ import annotations
import copy
import json
import time
from types import SimpleNamespace
from urllib.parse import urlsplit

from projectname_sdk.core.binary_source import BodyPlan
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.feature.binary.BinarySession import (
    DIGEST, PARTS, REFUSAL, TOKEN, UNFIT, SessionWay, conflict, entity_fact, header_map,
    session_plugin, unfit, whole)
from projectname_sdk.feature.binary.plugin.indirect.link_request import (
    admit, answered, ask, direct_allowed, end_of, failed, header_texts, hookless, iso_time, noted,
    parsed)
from projectname_sdk.utility.make_fetch_def import plan_body
from projectname_sdk.utility.media import header_value, is_json_media, json_text
from projectname_sdk.utility.op_key import op_keys
from projectname_sdk.utility.option import DERIVED, OPTION, allows, listed, option
from projectname_sdk.utility.result_body import bounded_text
from projectname_sdk.utility.transfer import cancel_body, capability_forms, same_match


OCTET_MEDIA = "application/octet-stream"

# The most that is read of the JSON in a far end's answer.
ANSWER_MAX = 65536

# What a session that is no more answers a request to end it. A 499 is the
# answer of one that has just been cancelled.
ENDED = (404, 410, 499)


def _invalid(ctx, why):
    return ctx.make_error("binary_resume_invalid",
                          "The resume token does not fit this upload: " + why + ".")


# How the upload session that an entity is ends, by the operation that its API has for it.
def _ending(ctx, token):
    entity = token.get("entity") if isinstance(token, dict) else None
    session = entity_fact(ctx, entity).get("session") or {} if isinstance(entity, str) else {}
    abort = session.get("abort")
    if PARTS != session.get("dialect"):
        return "call its remove() to end it"
    if abort is None:
        return "its API has no operation that gives it up"
    action = "" if abort.get("action") is None else '{"$action": "' + abort["action"] + '"}'
    return "call its " + abort["op"] + "(" + action + ") to give it up"


# A slot's own session token; `rather` is what to do with an entity's.
def _slot_token(ctx, token, rather):
    if not isinstance(token, dict) or TOKEN != token.get("binary$"):
        raise _invalid(ctx, "it is not an upload session's")
    if not isinstance(token.get("slot"), str):
        raise _invalid(ctx, "it is of an entity that is itself a session: " + rather)
    return token


def _token_url(ctx, token):
    url = parsed(token["url"]) if isinstance(token.get("url"), str) else None
    if url is None or urlsplit(url).scheme not in ("http", "https"):
        raise _invalid(ctx, "its URL is not one of http or https")
    if "@" in urlsplit(url).netloc:
        raise _invalid(ctx, "its URL holds a user name or a password")
    return url


# A token the caller kept, checked against the call that would use it.
def resumed(ctx, given, call):
    token = _slot_token(ctx, given, "give it to that entity's resume()")
    entity = call["entity"]
    if entity.get_name() != token.get("entity") or call["slot"] != token["slot"]:
        raise _invalid(ctx, "it is for another entity or slot")
    if token.get("dialect") not in call["dialects"]:
        raise _invalid(ctx, "it is for another kind of upload session" if call["dialects"] else
                       "what it is given to is not written in an upload session")
    if not same_match(ctx, token.get("match"), entity.match_get()):
        raise _invalid(ctx, "it is for another record")
    if not whole(token.get("offset")) or not whole(token.get("size")) or \
            token["size"] < token["offset"]:
        raise _invalid(ctx, "it holds no whole offset within a whole size")
    sha = token.get("sha256")
    if sha is not None and not (isinstance(sha, str) and DIGEST.fullmatch(sha)):
        raise _invalid(ctx, "it holds a digest that is no SHA-256")
    url = _token_url(ctx, token)
    if getattr(entity, "_url", None) not in (None, url):
        raise _invalid(ctx, "it is of a session at another link")
    end = end_of(token.get("expires"))
    if end is not None and end["at"] <= 1000 * time.time():
        ctx.client._binary._drop_session(url)
        raise ctx.make_error("binary_session_expired", "The upload session ended at " +
                             iso_time(end["at"]) + ": open a new one.")
    return dict(token, url=url)


# The link that a token stands for, with the headers that the model states:
# what an answer stated is no part of a token.
def token_link(token, fact, base):
    completes = token.get("completes")
    return {
        "url": token["url"], "from": base, "fact": fact,
        "headers": header_texts((fact.get("send") or {}).get("headers")),
        "completes": dict(completes) if isinstance(completes, dict) else None,
    }


# What an upload session's dialect puts on the wire at a URL, by its plugin.
# It is asked for before any request, so that a file which it cannot take opens
# no session. The source is None where the call was given up on.
def session_dialect(feature, call, fact, source, size=None):
    link = feature._plugin(call, session_plugin(fact["session"]), "This upload session").link
    if source is None:
        return link
    why = None
    if not callable(getattr(source, "open_at", None)):
        why = "put() sends bytes, a string or a source built by client.binary to an upload session."
    elif size is None and getattr(link, "sized", False):
        why = "put() needs the size of what it sends to this upload session: give a source that " \
              "knows it, or the size option."
    elif 0 == size and getattr(link, "empty", True) is False:
        why = "This upload session takes no empty file."
    if why is not None:
        raise call["entity"]._entctx.make_error("binary_source_refused", why)
    return link


# One request at a session's URL, with a transfer record of its own: the call's
# is the whole upload's, and `retry` reads here which request is an append.
def _request(ctx, link, asked, source=None, size=None):
    admit(ctx, link, asked["method"])
    append = source is not None
    transfer = {
        "slot": (ctx.transfer or {}).get("slot") or "", "direction": "write", "via": "link",
        "link": link["fact"], "leg": True, "append": append, "size": size,
        "count": 0, "attempt": 0,
    }
    headers = dict({"content-type": OCTET_MEDIA} if append else {}, **link["headers"])
    headers.pop("content-length", None)
    given = {"method": asked["method"], "signal": ctx.ctrl.signal, "transfer": transfer,
             "headers": dict(headers, **asked["headers"])}

    plan = BodyPlan([source], given["headers"]["content-type"]) if append else None
    try:
        if plan is not None:
            counted = copy.copy(ctx)
            counted.transfer = transfer
            plan_body(counted, plan, given)
        answer = answered(ctx, *ask(ctx, link, given))
    except Exception as err:
        raise (None if plan is None else plan.failure) or err from None
    finally:
        if plan is not None:
            plan.release()
    noted(ctx, link, answer)
    return answer


# The JSON of an answer as data, or None where it holds none, or more than is
# read of one.
def _json_of(answer):
    mtype = header_value(answer.get("headers"), "content-type")
    if "" != mtype and not is_json_media(mtype):
        return None
    try:
        return json.loads(json_text(bounded_text(ProjectNameResponse(answer), ANSWER_MAX)))
    except (ValueError, RecursionError):
        return None


# A session reached at the URL that an answer hands out. The dialect's plugin
# says what each request is and reads what it is answered.
class LinkWay(SessionWay):
    call = "put()"

    def __init__(self, feature, ctx, call, link, dialect, size, token=None):
        self.ctx = ctx
        self.signals = dialect.signals
        self.grain = getattr(dialect, "grain", 1)
        self.most = getattr(dialect, "most", None)
        self.empty = getattr(dialect, "empty", True)
        # The answer by which the upload is complete, and the JSON that it held.
        self.last = None
        self.answer = None
        self._feature = feature
        self._of = call
        self._link = link
        self._dialect = dialect
        self._match = call["entity"].match_get() if token is None else token.get("match")
        self._size = size
        # Whether this call opened the session, and has not asked it a thing yet.
        self._opened = token is None
        end = link.get("ends") if token is None else end_of(token.get("expires"))
        self._ends = None if end is None else end["at"]
        self._registered = False

    def offset(self):
        told, err, _after = self._ask("offset", self._dialect.offset(self._size))
        if err is not None:
            raise err
        offset, size = told.get("offset"), told.get("size")
        if offset is None or offset is UNFIT or size is UNFIT:
            raise unfit(self.ctx)
        if self._opened and 0 < offset:
            self._begun(offset, self._size if size is None else size, told.get("complete"))
        self._opened = False
        self._size = size if self._size is None else self._size
        return {"offset": offset, "size": size, "limit": told.get("limit"),
                "complete": told.get("complete")}

    # A session that the API hands out with bytes in it. Nothing shows whose they
    # are, so this file follows them only where the caller resumes it.
    def _begun(self, offset, size, complete):
        if True is complete or (size is not None and size <= offset):
            raise conflict(self.ctx, "held a whole file before this call sent any of its own: ask "
                           "the API for another session")
        # No token goes without a size, and neither does the upload.
        if size is not None:
            self.keep({"size": size, "offset": offset}, True)
            raise conflict(self.ctx, "held " + str(offset) + " bytes before this call sent any: "
                           "give token() as the resume option to go on from there, or end it with "
                           "client.binary.abort() and ask the API for another")

    def append(self, cursor, offset, length, final):
        told, err, after = self._ask("append", self._dialect.append(offset, length, self._size, final),
                                     cursor.slice(offset, length))
        # An answer that does not say how far it got is as good as lost.
        if err is None and told.get("offset") is UNFIT:
            return {"err": unfit(self.ctx)}
        return {"offset": told.get("offset"), "complete": told.get("complete"),
                "err": err, "after": after}

    # The slot's token from now on. It outlives the call, so its URL is masked
    # for as long as the client lives.
    def keep(self, state, begun=False):
        ctx, url = self.ctx, self._link["url"]
        if not self._registered:
            self._registered = True
            for form in capability_forms(ctx, url):
                ctx.utility.clean_add(ctx, form)
        entity, slot = self._of["entity"], self._of["slot"]
        token = {"binary$": TOKEN, "entity": entity.get_name(), "slot": slot,
                 "dialect": self._link["fact"]["session"], "match": self._match, "url": url,
                 "size": state["size"], "offset": state["offset"]}
        if state.get("sha256") is not None:
            token["sha256"] = state["sha256"]
        if self._ends is not None:
            token["expires"] = iso_time(self._ends)
        if self._link.get("completes"):
            token["completes"] = self._link["completes"]
        self._feature._keep_session(entity, slot, token, begun)

    # What an answer says of the session, its refusal as the second, and the time
    # that the refusal asks to wait. A refusal of the SDK's own ends the upload.
    def _ask(self, phase, asked, source=None):
        ctx, dialect = self.ctx, self._dialect
        try:
            answer = _request(ctx, self._link, asked, source, self._size)
        except Exception as err:
            if REFUSAL.match(str(getattr(err, "code", ""))):
                raise
            return {}, err, None

        response = ProjectNameResponse(answer)
        headers = header_map(response.headers)
        taken = 200 <= response.status < 300 or response.status in getattr(dialect, "partial", ())
        bodied = getattr(dialect, "bodied", False)
        record = _json_of(answer) if taken and bodied else None
        told = dialect.told({"phase": phase, "status": response.status, "headers": headers,
                             "record": record, "size": self._size})
        if not taken:
            return told, failed(ctx, answer, "The file could not be written in its upload session"), \
                headers.get("retry-after")
        complete, offset = told.get("complete"), told.get("offset")
        if (offset is not None and offset == self._size) if complete is None else complete:
            self.last = response
            self.answer = record if bodied else _json_of(answer)
        cancel_body(answer)
        end = end_of(told.get("expires"))
        self._ends = self._ends if end is None else end["at"]
        return told, None, None


# The link that a token's session was handed out by, and the point that states
# it. A session has no operation of its own to end it: one that hands it out
# says whether it may be.
def _handed_by(ctx, token):
    entity, dialect = token.get("entity"), token.get("dialect")
    ops = entity_fact(ctx, entity).get("op") or {} if isinstance(entity, str) else {}
    ways = [(op, (point.get("select") or {}).get("$action") or None, fact, point)
            for op, made in ops.items() for point in made.get("points") or []
            for fact in point.get("links") or []
            if "write" == fact["dir"] and token["slot"] == fact["slot"] and
            dialect is not None and dialect == fact.get("session")]
    if not ways:
        if "link" != entity or "" != token["slot"] or session_plugin(dialect) is None:
            raise _invalid(ctx, "it is of no slot that this SDK writes in an upload session")
        direct_allowed(ctx)
        return {"url": "", "slot": "", "dir": "write", "session": dialect}, None
    named = SimpleNamespace(op=SimpleNamespace(entity=entity))
    allowed = option(ctx, DERIVED["allowop"])
    for op, action, fact, point in ways:
        if any(allows(allowed, key) for key in op_keys(named, (op, action))):
            return fact, point
    op, action = ways[0][:2]
    raise ctx.make_error("point_op_allow", 'Operation "' + op + ("" if action is None else ":" + action) +
                         '" not allowed by SDK option ' + OPTION["allow.op"]["path"] + ' value: "' +
                         listed(option(ctx, OPTION["allow.op"])) + '"')


# Ends an upload session at its URL, by a request of no operation.
def abandon(root, given, ctrl=None):
    feature = root.client._binary

    def run(ctx):
        if feature._options.get("write") is False:
            raise feature._denied(ctx, "write")
        token = _slot_token(ctx, given, _ending(ctx, given))
        fact, ctx.point = _handed_by(ctx, token)
        link = token_link(dict(token, url=_token_url(ctx, token)), fact,
                          parsed(str(option(ctx, OPTION["base"]) or "")))
        dialect = session_dialect(feature, {"entity": SimpleNamespace(_entctx=ctx)}, fact, None)
        answer = _request(ctx, link, dialect.abandon())
        status = ctx.result.status
        if not 200 <= status < 300 and status not in ENDED:
            raise failed(ctx, answer, "The upload session could not be ended")
        cancel_body(answer)
        feature._drop_session(link["url"])

    hookless(root, ctrl, {"slot": "", "direction": "write", "count": 0}, run)
