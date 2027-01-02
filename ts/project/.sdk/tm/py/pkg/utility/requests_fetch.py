# ProjectName SDK utility: the requests transport, an opt-in
#
#   from projectname_sdk.utility.requests_fetch import requests_fetch
#   client = ProjectNameSDK({"system": {"fetch": requests_fetch}})
#
# The default transport is the standard library's (utility/fetcher.py).
# This one needs the requests package, imported here so a missing one
# fails at the import rather than at the first request.

from __future__ import annotations
from typing import Any
import io
import threading
from http.cookiejar import DefaultCookiePolicy
from contextvars import ContextVar
from urllib.parse import urljoin

import requests

from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.fetcher import (
    _REDIRECT_MAX, _SENDING, _getonly_refusal, _is_credential, _read_events,
    _request_data, _request_headers, _response, _time_left, _TimedReads)
from projectname_sdk.utility.origin import api_origin, is_bare, link_of, origin_of
from projectname_sdk.utility.result_body import event_answer, max_buffer
from projectname_sdk.utility.transfer import transfer_of


_SESSION: _Session | None = None
_SESSION_LOCK = threading.Lock()

# Whether the request being sent is bare, whether the machine's netrc file has
# no part in it, for the hops requests follows, and whether it follows none.
_BARE: ContextVar[bool] = ContextVar("bare", default=False)
_OWN_AUTH: ContextVar[bool] = ContextVar("own_auth", default=False)
_MANUAL: ContextVar[bool] = ContextVar("manual", default=False)


# A hop the client's signer refused, carried out of requests' redirect loop.
class _Refused(Exception):
    def __init__(self, err: Any) -> None:
        super().__init__(str(err))
        self.err = err


# Given to a request as its auth: with none, requests looks in the netrc
# file, whose credential is not for a bare request, and would replace the
# Authorization of one that states it.
def _own_headers(request: requests.PreparedRequest) -> requests.PreparedRequest:
    return request


# requests rebuilds each hop from the one before it, without its Cookie
# and, on a change of host or port, without its Authorization, and adds the
# netrc credential of the next host.
class _Session(requests.Session):
    # A credential crosses origins only between two of the API's own, under
    # any name; a hop that keeps it keeps the Cookie and Authorization too.
    def rebuild_auth(self, prepared_request: requests.PreparedRequest,
                     response: requests.Response) -> None:
        sent = response.request
        headers = prepared_request.headers
        ctx = _SENDING.get()
        link = link_of(ctx)
        crosses = origin_of(prepared_request.url) != origin_of(sent.url)
        leaves = crosses and \
            not (api_origin(ctx, sent.url, link) and api_origin(ctx, prepared_request.url, link))
        if leaves:
            for name in list(headers):
                if _is_credential(ctx, name, headers[name]):
                    del headers[name]
        elif "Cookie" in sent.headers:
            headers.setdefault("Cookie", sent.headers["Cookie"])
        if not _OWN_AUTH.get():
            super().rebuild_auth(prepared_request, response)
        if not leaves and "Authorization" in sent.headers:
            headers.setdefault("Authorization", sent.headers["Authorization"])

        # A signature covers one request, so a hop is signed afresh while the
        # chain stays on the API's origins; once it has left them, no hop is
        # signed, and a bare request's never is. requests can give a hop a
        # history without its first response, so each request carries whether
        # its chain has left.
        left = leaves or getattr(sent, "_chain_left", False)
        setattr(prepared_request, "_chain_left", left)
        signer = None if _BARE.get() else getattr(getattr(ctx, "client", None), "_signer", None)
        if not left and signer is not None:
            signed, refused = signer(ctx, prepared_request.url, {
                "method": prepared_request.method, "headers": dict(headers),
                "body": prepared_request.body})
            if refused is not None:
                raise _Refused(refused)
            headers.clear()
            headers.update(signed["headers"])

    # A body is not sent on to another origin: the 3xx is the answer. So it is where
    # no hop is followed: requests would read its text whole to prepare one.
    def get_redirect_target(self, resp: requests.Response) -> str | None:
        target = None if _MANUAL.get() else super().get_redirect_target(resp)
        crosses = target is not None and \
            origin_of(urljoin(resp.url, target)) != origin_of(resp.url)
        if crosses and resp.request.body is not None and resp.status_code in (307, 308):
            return None
        return target


# A body still to be read, decoded as it arrives; closing it releases the
# connection.
class _StreamBody:
    def __init__(self, resp: requests.Response) -> None:
        self._resp = resp

    # What has arrived, up to size, without waiting for the rest of it; with
    # no size, the whole of what is left.
    def read(self, size: int = -1) -> bytes:
        raw = self._resp.raw
        if size is None or size < 0:
            out: bytes = raw.read(decode_content=True)
            return out
        read1 = getattr(raw, "read1", None)
        if callable(read1):
            got: bytes = read1(size, decode_content=True)
            return got
        part: bytes = raw.read(size, decode_content=True)
        return part

    def close(self) -> None:
        self._resp.close()


# Holds a body still to be read to one deadline. requests has no such limit,
# so the file it reads the socket through is replaced, where it can be found.
def _hold(resp: requests.Response, until: float) -> None:
    answer = getattr(resp.raw, "_fp", None)
    source = getattr(answer, "fp", None)
    sock = getattr(getattr(source, "raw", None), "_sock", None)
    if answer is not None and sock is not None:
        answer.fp = io.BufferedReader(_TimedReads(sock, source, until))


# Pooled connections, retaining no response cookie between calls.
def _session() -> _Session:
    global _SESSION
    if _SESSION is None:
        with _SESSION_LOCK:
            if _SESSION is None:
                session = _Session()
                session.max_redirects = _REDIRECT_MAX
                session.cookies.set_policy(DefaultCookiePolicy(allowed_domains=[]))
                _SESSION = session
    return _SESSION


def requests_fetch(fullurl: str, fetchdef: dict[str, Any]) -> tuple[dict[str, Any] | None, Any]:
    method = fetchdef.get("method", "GET")
    refused = _getonly_refusal(fullurl, method)
    if refused is not None:
        return None, refused

    headers = _request_headers(fetchdef)
    data = _request_data(fetchdef.get("body"))
    if isinstance(data, ProjectNameError):
        return None, data
    # A socket's limit is that of one write, so a transfer's bytes go in pieces.
    held = io.BytesIO(data) if data and isinstance(data, bytes) and fetchdef.get("timed") is not None \
        else None

    manual = "manual" == fetchdef.get("redirect")
    kwargs: dict[str, Any] = {"allow_redirects": not manual}
    own_auth = is_bare(fetchdef) or any("authorization" == name.lower() for name in headers)
    if own_auth:
        kwargs["auth"] = _own_headers

    proxy = fetchdef.get("proxy")
    if isinstance(proxy, str) and proxy:
        kwargs["proxies"] = {"http": proxy, "https": proxy}

    timeout, until = fetchdef.get("timeout"), fetchdef.get("deadline")
    if until is not None:
        kwargs["timeout"] = _time_left(until)
    elif isinstance(timeout, (int, float)) and timeout > 0:
        kwargs["timeout"] = timeout
    elif isinstance(fetchdef.get("limits"), tuple):
        kwargs["timeout"] = fetchdef["limits"]

    # A raw success body is left unread: the raw codec reads it to maxBuffer.
    # What a link's URL answers is the file transfer's to read, and so is what
    # one is refused with.
    ctx = _SENDING.get()
    point = getattr(ctx, "point", None)
    raw = "raw" == vs.getpath(point, "response.kind")
    transfer = transfer_of(ctx, fetchdef)
    leg = (transfer or {}).get("leg") is True
    reads = transfer is not None and vs.getpath(point, "response.binary") is True
    if point is not None or until is not None or leg:
        kwargs["stream"] = True

    bare, own, held_back = _BARE.set(is_bare(fetchdef)), _OWN_AUTH.set(own_auth), _MANUAL.set(manual)
    try:
        resp = _session().request(method, fullurl, data=held or data, headers=headers, **kwargs)
        if until is not None:
            _hold(resp, until)
        resp_headers = {k.lower(): v for k, v in resp.headers.items()}
        if leg or (raw if resp.status_code < 400 else reads):
            return {
                "status": resp.status_code,
                "statusText": resp.reason or "OK",
                "headers": resp_headers,
                "body": _StreamBody(resp),
                "url": resp.url,
            }, None
        events = point is not None and event_answer(ctx, resp.status_code, resp_headers)
        content = _read_events(_StreamBody(resp), max_buffer(ctx)) if events else resp.content
        # Bytes that are not text still reach the unreadable-body error.
        body = content.decode("utf-8", errors="replace")
    except _Refused as e:
        return None, e.err
    except Exception as e:
        # The limits of a timed transfer read the kind of a timeout from it.
        if fetchdef.get("timed") is not None and "Timeout" in type(e).__name__:
            # A handshake out of time is named as a read, but no byte had gone.
            return None, requests.ConnectTimeout(str(e)) if held is not None and 0 == held.tell() else e
        return None, str(e)
    finally:
        _BARE.reset(bare)
        _OWN_AUTH.reset(own)
        _MANUAL.reset(held_back)

    return dict(_response(resp.status_code, resp.reason, resp_headers, body), url=resp.url), None
