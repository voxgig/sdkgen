# ProjectName SDK utility: the requests transport, an opt-in
#
#   from projectname_sdk.utility.requests_fetch import requests_fetch
#   client = ProjectNameSDK({"system": {"fetch": requests_fetch}})
#
# The default transport is the standard library's (utility/fetcher.py).
# This one needs the requests package, imported here so a missing one
# fails at the import rather than at the first request.

from __future__ import annotations
import threading
from http.cookiejar import DefaultCookiePolicy
from urllib.parse import urljoin

import requests

from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.fetcher import (
    _REDIRECT_MAX, _REDIRECT_STATUS, _SENDING, _getonly_refusal, _is_credential, _origin_of,
    _request_data, _request_headers, _response, _transfer_hop)
from projectname_sdk.utility.transfer import transfer_of


_SESSION = None
_SESSION_LOCK = threading.Lock()


# A hop the client's signer refused, carried out of requests' redirect loop.
class _Refused(Exception):
    def __init__(self, err):
        super().__init__(str(err))
        self.err = err


# requests rebuilds each hop from the one before it, without its Cookie
# and, on a change of host or port, without its Authorization.
class _Session(requests.Session):
    # Another origin is sent no credential, under any name; the same origin
    # keeps the Cookie it was sent, and is signed afresh.
    def rebuild_auth(self, prepared_request, response):
        sent = response.request
        headers = prepared_request.headers
        ctx = _SENDING.get()
        crosses = _origin_of(prepared_request.url) != _origin_of(sent.url)
        if crosses:
            for name in list(headers):
                if _is_credential(ctx, name, headers[name]):
                    del headers[name]
        elif "Cookie" in sent.headers:
            headers.setdefault("Cookie", sent.headers["Cookie"])
        super().rebuild_auth(prepared_request, response)

        signer = getattr(getattr(ctx, "client", None), "_signer", None)
        if not crosses and signer is not None:
            signed, refused = signer(ctx, prepared_request.url, {
                "method": prepared_request.method, "headers": dict(headers),
                "body": prepared_request.body})
            if refused is not None:
                raise _Refused(refused)
            headers.clear()
            headers.update(signed["headers"])

    # A body is not sent on to another origin: the 3xx is the answer.
    def get_redirect_target(self, resp):
        target = super().get_redirect_target(resp)
        crosses = target is not None and \
            _origin_of(urljoin(resp.url, target)) != _origin_of(resp.url)
        if crosses and resp.request.body is not None and resp.status_code in (307, 308):
            return None
        return target


# A body still to be read, decoded as it arrives; closing it releases the
# connection.
class _StreamBody:
    def __init__(self, resp):
        self._resp = resp

    # What has arrived, up to size, without waiting for the rest of it; with
    # no size, the whole of what is left.
    def read(self, size=-1):
        raw = self._resp.raw
        if size is None or size < 0:
            return raw.read(decode_content=True)
        read1 = getattr(raw, "read1", None)
        if callable(read1):
            return read1(size, decode_content=True)
        return raw.read(size, decode_content=True)

    def close(self):
        self._resp.close()


# Pooled connections, retaining no response cookie between calls.
def _session():
    global _SESSION
    if _SESSION is None:
        with _SESSION_LOCK:
            if _SESSION is None:
                session = _Session()
                session.max_redirects = _REDIRECT_MAX
                session.cookies.set_policy(DefaultCookiePolicy(allowed_domains=[]))
                _SESSION = session
    return _SESSION


# A file transfer follows its redirects itself rather than through requests'
# own loop, so each hop is decided before it is sent, by the default
# transport's rule.
def _follow_transfer(ctx, transfer, fetchdef, method, url, data, headers, kwargs):
    session = _session()
    headers = dict(headers)
    for hops in range(_REDIRECT_MAX + 1):
        resp = session.request(method, url, data=data, headers=headers, **kwargs)
        location = resp.headers.get("location")
        if resp.status_code not in _REDIRECT_STATUS or not location:
            return resp, None
        resp.close()
        if _REDIRECT_MAX <= hops:
            return None, "Exceeded %d redirects." % _REDIRECT_MAX
        nxt = urljoin(url, location.strip()).split("#", 1)[0]
        hop, refused = _transfer_hop(ctx, transfer, fetchdef, url, nxt, resp.status_code,
                                     method, data, headers)
        if refused is not None:
            return None, refused
        method, data, headers = hop
        if _origin_of(nxt) != _origin_of(url):
            headers = {k: v for k, v in headers.items() if not _is_credential(ctx, k, v)}
        refused = _getonly_refusal(nxt, method)
        if refused is not None:
            return None, refused
        url = nxt
    return resp, None


def requests_fetch(fullurl, fetchdef):
    method = fetchdef.get("method", "GET")
    refused = _getonly_refusal(fullurl, method)
    if refused is not None:
        return None, refused

    headers = _request_headers(fetchdef)
    data = _request_data(fetchdef.get("body"))

    kwargs = {"allow_redirects": fetchdef.get("redirect") != "manual"}

    proxy = fetchdef.get("proxy")
    if isinstance(proxy, str) and proxy:
        kwargs["proxies"] = {"http": proxy, "https": proxy}

    timeout = fetchdef.get("timeout")
    if isinstance(timeout, (int, float)) and timeout > 0:
        kwargs["timeout"] = timeout
    elif isinstance(fetchdef.get("limits"), tuple):
        kwargs["timeout"] = fetchdef["limits"]

    # A raw success body is left unread: the raw codec reads it to maxBuffer.
    ctx = _SENDING.get()
    raw = ctx is not None and "raw" == vs.getpath(getattr(ctx, "point", None), "response.kind")
    if raw:
        kwargs["stream"] = True

    transfer = transfer_of(ctx, fetchdef)
    try:
        if transfer is not None and kwargs["allow_redirects"]:
            kwargs["allow_redirects"] = False
            resp, refused = _follow_transfer(ctx, transfer, fetchdef, method, fullurl, data,
                                             headers, kwargs)
            if refused is not None:
                return None, refused
        else:
            resp = _session().request(method, fullurl, data=data, headers=headers, **kwargs)
        if raw and resp.status_code < 400:
            return {
                "status": resp.status_code,
                "statusText": resp.reason or "OK",
                "headers": {k.lower(): v for k, v in resp.headers.items()},
                "body": _StreamBody(resp),
            }, None
        # Bytes that are not text still reach the unreadable-body error.
        body = resp.content.decode("utf-8", errors="replace")
    except _Refused as e:
        return None, e.err
    except Exception as e:
        # The limits of a timed transfer read the kind of a timeout from it.
        if fetchdef.get("timed") is True and "Timeout" in type(e).__name__:
            return None, e
        return None, str(e)

    resp_headers = {k.lower(): v for k, v in resp.headers.items()}
    return _response(resp.status_code, resp.reason, resp_headers, body), None
