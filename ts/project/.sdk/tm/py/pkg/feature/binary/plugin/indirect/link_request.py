# ProjectName SDK binary feature: one request at the URL of a link

from __future__ import annotations
import calendar
import re
import time
from datetime import datetime, timedelta
from email.utils import parsedate_tz
from urllib.parse import urljoin, urlsplit

from projectname_sdk.core.control import signal_set
from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.core.response import ProjectNameResponse
from projectname_sdk.core.result import ProjectNameResult
from projectname_sdk.core.spec import ProjectNameSpec
from projectname_sdk.utility.fetcher import bare_request
from projectname_sdk.utility.media import header_value
from projectname_sdk.utility.option import DERIVED, OPTION, allows, feature_option, listed, option
from projectname_sdk.utility.origin import api_origin
from projectname_sdk.utility.plain import name_map, wire_text
from projectname_sdk.utility.prepare_headers import drop_headers, own_names
from projectname_sdk.utility.result_body import answer_detail
from projectname_sdk.utility.transfer import (
    cancel_body, link_refusal, register_capability, register_location, register_stated,
    transfer_origin)


# A number this large is a time, in milliseconds or seconds: a smaller one is
# how long the link lasts.
EPOCH_MS = 1e12
EPOCH_S = 1e9

# The last time that a date holds in every target, in milliseconds.
LAST_TIME = 8.64e15

_EPOCH = datetime(1970, 1, 1)

_NUMBER = re.compile(r"[0-9]+(?:\.[0-9]+)?")

_TIME = re.compile(
    r"([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[Tt ]([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?"
    r"\s*(?:[Zz]|([+-])([0-9]{2}):?([0-9]{2})?)?)?")


def header_texts(given):
    return {str(name).lower(): wire_text(value) for name, value in (name_map(given) or {}).items()
            if value is not None}


# The text of a URL as a JavaScript client reads it: `urlsplit` takes a
# character that no URL holds, and the transport then refuses it.
def _url_text(given):
    out, raw = [], b" \"<>`{}|^"
    for b in given.strip().encode("utf-8"):
        if b in b"\t\r\n":
            continue
        if 0x3f == b and raw != b" \"<>'":
            raw = b" \"<>'"
            out.append("?")
        elif 0x5c == b and raw != b" \"<>'":
            out.append("/")
        elif b < 0x20 or 0x7f <= b or b in raw:
            out.append("%" + format(b, "02X"))
        else:
            out.append(chr(b))
    return "".join(out)


# `urljoin` takes a URL whose host is left out for the one it stands in.
_HOSTLESS = re.compile(r"(?:https?:)?//(?:[/?#]|$)", re.IGNORECASE)


# A URL in full, resolved by the one it stands in, or None for no URL.
def parsed(given, base=None):
    text = _url_text(given)
    if _HOSTLESS.match(text):
        return None
    try:
        parts = urlsplit(urljoin(base or "", text))
        port = parts.port
    except ValueError:
        return None
    if parts.scheme not in ("http", "https"):
        return parts.geturl() if parts.scheme else None
    if not parts.hostname:
        return None
    user = parts.netloc.rpartition("@")
    host = "[" + parts.hostname + "]" if ":" in parts.hostname else parts.hostname
    plain = port is None or {"http": 80, "https": 443}[parts.scheme] == port
    return parts._replace(netloc=user[0] + user[1] + host + ("" if plain else ":" + str(port)),
                          path=parts.path or "/").geturl()


def link_refused(ctx, why):
    return ctx.make_error("binary_link_refused",
                          "The file transfer does not use its link: " + why + ".")


def url_of(ctx, given, base=None):
    url = parsed(wire_text(given), base)
    if url is None:
        raise link_refused(ctx, "it is not a URL")
    return url


def iso_time(at):
    try:
        return (_EPOCH + timedelta(milliseconds=at)).isoformat(timespec="milliseconds") + "Z"
    except OverflowError:
        return "9999-12-31T23:59:59.999Z"


# A time in milliseconds, one without an offset taken as UTC. None where the
# text is none, or is a time that no date holds.
def _time_of(text):
    m = _TIME.fullmatch(text)
    try:
        if m is not None:
            given = [int(part or 0) for part in m.groups()[:6]]
            east = 60 * int(m.group(9) or 0) + int(m.group(10) or 0)
            away = -60 * east if "-" == m.group(8) else 60 * east
            ms = int(((m.group(7) or "") + "000")[:3])
        else:
            named = parsedate_tz(text)
            if named is None:
                return None
            given, away, ms = named[:6], named[9] or 0, 0
        return 1000 * (calendar.timegm(datetime(*given).timetuple()) - away) + ms
    except (ArithmeticError, IndexError, TypeError, ValueError):
        return None


# When a link ends: at a time, or after a number of seconds from now. None
# where the text is neither.
def end_of(stated):
    text = "" if stated is None else wire_text(stated).strip()
    if _NUMBER.fullmatch(text):
        count = float(text)
        if count < EPOCH_S:
            return {"at": 1000 * (time.time() + count), "lasting": True}
        at = count if EPOCH_MS <= count else 1000 * count
        return None if LAST_TIME < at else {"at": at, "lasting": False}
    at = _time_of(text)
    return None if at is None else {"at": at, "lasting": False}


def key_header(ctx):
    return str(feature_option(ctx, "idempotency", "header") or "Idempotency-Key")


def _parts(url):
    return None if url is None else urlsplit(url)


# What must hold before a request goes to a link's URL. `unfit` is what the
# call itself has against the link.
def admit(ctx, link, method, unfit=None):
    register_capability(ctx, link["url"])
    register_stated(ctx, link["headers"])
    register_stated(ctx, (link.get("form") or {}).get("fields"))

    why = link_refusal(ctx, _parts(link.get("from")), urlsplit(link["url"]))
    if why is None:
        why = unfit
    if why is not None:
        raise link_refused(ctx, why)
    allowed = option(ctx, DERIVED["allowmethod"])
    # A HEAD asks for less than the GET does.
    if not allows(allowed, method) and not ("HEAD" == method and allows(allowed, "GET")):
        raise ctx.make_error(
            "spec_method_allow", 'Method "' + method + '" not allowed by SDK option ' +
            OPTION["allow.method"]["path"] + ' value: "' +
            listed(option(ctx, OPTION["allow.method"])) + '"')

    if signal_set(ctx.ctrl.signal):
        raise ctx.make_error("request_aborted", "request aborted")


# Sends the request as direct() would to one of the API's origins, and bare to
# any other.
def ask(ctx, link, given):
    return _own(ctx, link["url"], given) if api_origin(ctx, link["url"], link["fact"]) else \
        bare_request(ctx, link["url"], given)


def _own(ctx, url, given):
    client, utility, transfer = ctx.client, ctx.utility, given["transfer"]
    parts = urlsplit(url)
    path = parts.path
    if "" != parts.query:
        path += "?" + parts.query.replace("{", "%7B").replace("}", "%7D")
    made = utility.make_context({
        "opname": "direct", "ctrl": {"headers": ctx.ctrl.headers, "signal": ctx.ctrl.signal},
    }, client._rootctx)
    made.out["direct"] = {"path": path, "headers": given["headers"]}
    sent = utility.prepare_headers(made)
    drop_headers(sent, [key_header(ctx).lower()])
    if "read" == transfer["direction"] and "" == header_value(sent, "accept"):
        sent["accept"] = transfer["media"]
    made.spec = ProjectNameSpec({
        "base": parts.scheme + "://" + parts.netloc, "path": path, "followed": True,
        "method": given["method"], "params": {}, "query": {}, "headers": sent, "step": "start",
    })
    secrets = getattr(client, "_secrets", None)
    if secrets is not None:
        secrets.PreSpec(made)
    _spec, err = utility.prepare_auth(made)
    if err is not None:
        raise err
    fetchdef, err = utility.make_fetch_def(made)
    if err is not None:
        raise err
    headers = dict(fetchdef["headers"])
    drop_headers(headers, [name.lower() for name in given["headers"]])
    transfer["names"] = own_names(made)
    return utility.fetcher(ctx, fetchdef["url"],
                           {**fetchdef, **given, "headers": {**headers, **given["headers"]}})


# An error as one that can be raised: a transport may answer a plain text.
def raised(err):
    return err if isinstance(err, Exception) else Exception(str(err))


# The transport runs to its end: a request whose signal was set meanwhile is
# cancelled, whatever the transport returned for it.
def answered(ctx, fetched, err):
    if signal_set(ctx.ctrl.signal):
        cancel_body(fetched)
        raise ctx.make_error("request_aborted", "request aborted")
    if err is not None:
        # A transport may return an answer beside its error.
        cancel_body(fetched)
        raise raised(err)
    if fetched is None:
        raise ctx.make_error("request_no_response", "response: undefined")
    if not isinstance(fetched, dict):
        raise ctx.make_error("request_invalid_response", "response: invalid type")
    return fetched


# The call's result takes an answer without its body, which is the far end's.
def noted(ctx, link, answer):
    register_location(ctx, link["url"], answer)
    ctx.response = ProjectNameResponse({
        "status": answer.get("status"), "statusText": answer.get("statusText"),
        "headers": answer.get("headers"),
    })
    ctx.result.status, ctx.result.status_text = ctx.response.status, ctx.response.status_text


# The error for a far end's refusal, with its status and the start of its text.
def failed(ctx, answer, what, code="binary_link_failed"):
    response = ProjectNameResponse(answer)
    err = ctx.make_error(code, what + " (" + answer_detail(ctx, response) + ").")
    err.status = response.status
    return err


def direct_allowed(root):
    if not allows(option(root, DERIVED["allowop"]), "direct"):
        raise Exception("ProjectNameSDK: direct: operation not allowed by SDK option " +
                        OPTION["allow.op"]["path"] + ' value: "' +
                        listed(option(root, OPTION["allow.op"])) + '"')


# Runs a call that is no operation, so that has no hooks, and gives its
# failure as direct() does. An error is made anew: a transport may share one.
def hookless(root, ctrl, transfer, run):
    ctx = root.utility.make_context(
        {"opname": "direct", "ctrl": dict(ctrl or {}, transfer=transfer)}, root)
    ctx.result = ProjectNameResult({})
    transfer["via"] = "link"
    try:
        run(ctx)
        ctx.result.ok = True
        return
    except Exception as thrown:
        message, prefix = str(thrown), "ProjectNameSDK: direct: "
        err = ProjectNameError(getattr(thrown, "code", ""), message if message.startswith(prefix)
                               else prefix + message, ctx)
        for name in ("resume", "timeout"):
            if getattr(thrown, name, None) is not None:
                setattr(err, name, getattr(thrown, name))
    err.status = -1 if ctx.result.status is None else ctx.result.status
    ctx.ctrl.err = ctx.utility.clean(ctx, err)
    if ctx.ctrl.throw_err is not False:
        raise ctx.ctrl.err
