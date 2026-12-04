# ProjectName SDK utility: fetcher

from __future__ import annotations
from typing import TYPE_CHECKING, Any, Callable, cast
import base64
import http.client
import io
import json
import os
import re
import hashlib
import select
import socket
import ssl
import threading
import zlib
from contextvars import ContextVar
from urllib.parse import SplitResult, unquote, urljoin, urlsplit
from urllib.request import getproxies_environment, proxy_bypass_environment  # type: ignore[attr-defined]
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.core.error import ProjectNameError

if TYPE_CHECKING:
    from projectname_sdk.core.context import ProjectNameContext


# Default User-Agent — many CDNs (notably Cloudflare) reject requests with
# a library's default UA, returning 403 before the request even reaches
# the origin. The project's agent (main.kit.http.useragent) is browser-shaped
# unless the model says otherwise. Users can still override by passing a
# User-Agent header in fetchdef.
_DEFAULT_USER_AGENT = "PROJECTUSERAGENT"


_CREDENTIAL_HEADERS = ("authorization", "cookie", "proxy-authorization")

# The context of the request being sent, for the hops a transport follows
# inside that one call.
_SENDING: ContextVar[Any] = ContextVar("sending", default=None)

_REDIRECT_MAX = 5
_REDIRECT_STATUS = (301, 302, 303, 307, 308)

# Methods a stale pooled connection may send again: they change nothing.
_REPLAYABLE = ("GET", "HEAD", "OPTIONS")


# What another origin is not sent: the names every client drops, and
# whatever the SDK holds as a secret, by its name or by its value.
def _is_credential(ctx: Any, name: Any, value: Any) -> bool:
    if str(name).lower() in _CREDENTIAL_HEADERS:
        return True
    if isinstance(value, bytes):
        value = value.decode("latin-1")
    secret = getattr(getattr(ctx, "utility", None), "clean_secret", None)
    return callable(secret) and secret(ctx, name, value) is True


# Scheme, host and port; a URL that names no port is on its scheme's own.
def _origin_of(url: Any) -> Any:
    try:
        parts = urlsplit(url)
        return (parts.scheme, parts.hostname,
                parts.port or {"http": 80, "https": 443}.get(parts.scheme))
    except ValueError:
        return url


# Idle connections, keyed by scheme, host, port and proxy. An
# http.client connection serves one request at a time, so a request
# checks one out and returns it once its response is read whole.
_POOL: dict[Any, list[http.client.HTTPConnection]] = {}
_POOL_LOCK = threading.Lock()
_POOL_IDLE_MAX = 4


def _pool_close() -> None:
    with _POOL_LOCK:
        idle = [conn for conns in _POOL.values() for conn in conns]
        _POOL.clear()
    for conn in idle:
        conn.close()


# An idle connection the server has closed reads as ready: its EOF.
def _dropped(conn: http.client.HTTPConnection) -> bool:
    sock = conn.sock
    if sock is None:
        return True
    try:
        ready, _, _ = select.select([sock], [], [], 0)
    except (OSError, ValueError):
        return True
    return bool(ready)


def _checkout(key: Any) -> http.client.HTTPConnection | None:
    with _POOL_LOCK:
        idle = _POOL.get(key) or []
        while idle:
            conn = idle.pop()
            if not _dropped(conn):
                return conn
            conn.close()
    return None


def _checkin(key: Any, conn: http.client.HTTPConnection) -> None:
    with _POOL_LOCK:
        idle = _POOL.setdefault(key, [])
        if len(idle) < _POOL_IDLE_MAX:
            idle.append(conn)
            return
    conn.close()


def _basic(user: str | None, password: str | None) -> str:
    pair = unquote(user or "") + ":" + unquote(password or "")
    return "Basic " + base64.b64encode(pair.encode("utf-8")).decode("ascii")


# The proxy a request goes through: the fetch definition's, else the
# environment's, as other HTTP clients read it. A pinned or trusted
# connection takes no proxy from the environment.
def _proxy_for(fullurl: str, fetchdef: dict[str, Any], env: bool = True) -> str | None:
    proxy = fetchdef.get("proxy")
    if isinstance(proxy, str) and proxy:
        return proxy
    if not env:
        return None
    parts = urlsplit(fullurl)
    found = getproxies_environment()
    chosen = found.get(parts.scheme)
    if not chosen or proxy_bypass_environment(parts.hostname or "", found):
        return None
    return chosen


# The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
# the authority. Empty is unset.
def _tls_trust(ctx: Any) -> tuple[bytes | None, str, str | None]:
    client = getattr(ctx, "client", None)
    options = client.options_map() if client is not None else {}
    fingerprint = vs.getpath(options, "tls.fingerprint")
    ca = vs.getpath(options, "tls.ca")
    fingerprint = fingerprint.strip() if isinstance(fingerprint, str) else ""
    ca = ca.strip() if isinstance(ca, str) else ""
    if fingerprint == "":
        return None, ca, None
    hexpin = fingerprint.lower()
    if hexpin.startswith("sha256:"):
        hexpin = hexpin[len("sha256:"):]
    hexpin = hexpin.replace(":", "")
    if re.fullmatch(r"[0-9a-f]{64}", hexpin) is None:
        return None, "", "tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits"
    return bytes.fromhex(hexpin), ca, None


# A pin is checked by a handshake that sends nothing (verified against the
# ca where one is given); the connection then trusts exactly that
# certificate, so its own handshake still verifies the name and the dates.
# dial opens the route to the server: direct, or a proxy's tunnel.
def _tls_context(host: str, trust: tuple[bytes | None, str] | None,
                 dial: Callable[[], socket.socket]) -> ssl.SSLContext:
    if trust is None:
        return ssl.create_default_context()
    pin, ca = trust
    anchor = ca
    if pin is not None:
        if ca:
            probe = ssl.create_default_context(cadata=ca)
        else:
            probe = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            probe.check_hostname = False
            probe.verify_mode = ssl.CERT_NONE
        with _wrap(dial(), probe, host) as tls:
            der = tls.getpeercert(binary_form=True)
        if der is None or hashlib.sha256(der).digest() != pin:
            raise ssl.SSLError("the server's certificate is not the one tls.fingerprint names")
        anchor = ssl.DER_cert_to_PEM_cert(der)
    context = ssl.create_default_context(cadata=anchor)
    context.verify_flags |= getattr(ssl, "VERIFY_X509_PARTIAL_CHAIN", 0)
    return context


def _wrap(sock: socket.socket, context: ssl.SSLContext, host: str) -> Any:
    if isinstance(sock, ssl.SSLSocket):
        return _Nested(sock, context, host)
    try:
        return context.wrap_socket(sock, server_hostname=host)
    except BaseException:
        sock.close()
        raise


# TLS to the server inside TLS to an https proxy. The ssl module cannot wrap
# an SSLSocket, so the inner session runs on memory BIOs over the outer one.
# close() keeps a socket's meaning: http.client closes the connection once a
# response that will not keep it alive has its headers, then reads the body
# through the file makefile() gave it, so the outer socket closes with the
# last of those files.
class _Nested:
    def __init__(self, outer: ssl.SSLSocket, context: ssl.SSLContext, host: str) -> None:
        self._outer = outer
        self._io_refs = 0
        self._closed = False
        self._incoming = ssl.MemoryBIO()
        self._outgoing = ssl.MemoryBIO()
        self._tls = context.wrap_bio(self._incoming, self._outgoing, server_hostname=host)
        try:
            self._run(self._tls.do_handshake)
        except BaseException:
            outer.close()
            raise

    def _run(self, step: Callable[..., Any], *args: Any) -> Any:
        try:
            while True:
                try:
                    out = step(*args)
                except ssl.SSLWantReadError:
                    self._flush()
                    data = self._outer.recv(65536)
                    if data:
                        self._incoming.write(data)
                    else:
                        self._incoming.write_eof()
                    continue
                self._flush()
                return out
        except ssl.SSLError:
            raise
        except OSError as e:
            # The outer socket's failure, named for the step it failed under.
            raise OSError(e.errno, "%s (on the proxy tunnel during %s)" %
                          (e.strerror or e, getattr(step, "__name__", "the inner TLS"))) from e

    def _flush(self) -> None:
        data = self._outgoing.read()
        if data:
            self._outer.sendall(data)

    def recv_into(self, buffer: Any, nbytes: int = 0) -> int:
        nbytes = nbytes or len(buffer)
        try:
            data = self._run(self._tls.read, nbytes)
        except (ssl.SSLZeroReturnError, ssl.SSLEOFError):
            return 0
        buffer[:len(data)] = data
        return len(data)

    def recv(self, nbytes: int) -> bytes:
        buffer = bytearray(nbytes)
        return bytes(buffer[:self.recv_into(buffer)])

    def send(self, data: Any) -> int:
        return cast(int, self._run(self._tls.write, data))

    def sendall(self, data: Any) -> None:
        view = memoryview(data).cast("B")
        while view:
            view = view[self.send(view):]

    def makefile(self, mode: str = "rb", buffering: int = -1, **_kw: Any) -> Any:
        self._io_refs += 1
        raw = socket.SocketIO(cast(socket.socket, self), "rb")
        return raw if 0 == buffering else io.BufferedReader(raw)

    def _decref_socketios(self) -> None:
        if 0 < self._io_refs:
            self._io_refs -= 1
        if self._closed:
            self.close()

    def getpeercert(self, binary_form: bool = False) -> Any:
        return self._tls.getpeercert(binary_form)

    def settimeout(self, timeout: float | None) -> None:
        self._outer.settimeout(timeout)

    def fileno(self) -> int:
        return self._outer.fileno()

    def close(self) -> None:
        self._closed = True
        if self._io_refs <= 0:
            self._outer.close()

    def __enter__(self) -> _Nested:
        return self

    def __exit__(self, *_exc: Any) -> None:
        self.close()


def _proxy_port(via: SplitResult) -> int:
    return via.port or (443 if "https" == via.scheme else 80)


# A tunnel to host:port through the proxy, over TLS to an https one, which
# is verified under the normal trust: the tls option is the server's.
def _tunnel(via: SplitResult, host: str, port: int, timeout: float | None) -> socket.socket:
    sock = socket.create_connection((via.hostname, _proxy_port(via)), timeout=timeout)
    try:
        if "https" == via.scheme:
            sock = ssl.create_default_context().wrap_socket(sock, server_hostname=via.hostname)
        authority = ("[%s]" % host if ":" in host else host) + ":" + str(port)
        head = "CONNECT %s HTTP/1.1\r\nHost: %s\r\n" % (authority, authority)
        if via.username:
            head += "Proxy-Authorization: " + _basic(via.username, via.password) + "\r\n"
        sock.sendall((head + "\r\n").encode("latin-1"))
        answer = b""
        while b"\r\n\r\n" not in answer:
            byte = sock.recv(1)
            if not byte or 65536 < len(answer):
                raise OSError("the proxy gave no answer to CONNECT")
            answer += byte
        status = answer.split(b"\r\n", 1)[0].decode("latin-1")
        if 2 > len(status.split()) or "200" != status.split()[1]:
            raise OSError("the proxy refused CONNECT: " + status)
        return sock
    except BaseException:
        sock.close()
        raise


class _TunnelledHTTPS(http.client.HTTPSConnection):
    def __init__(self, host: str, port: int, via: SplitResult,
                 trust: tuple[bytes | None, str] | None, timeout: float | None) -> None:
        super().__init__(host, port, timeout=timeout)
        self._via = via
        self._trust = trust

    def connect(self) -> None:
        def dial() -> socket.socket:
            return _tunnel(self._via, self.host, self.port, self.timeout)
        context = _tls_context(self.host, self._trust, dial)
        self.sock = _wrap(dial(), context, self.host)


def _connect(parts: SplitResult, proxy: str | None, timeout: float | None,
             trust: tuple[bytes | None, str] | None = None) -> http.client.HTTPConnection:
    host = cast(str, parts.hostname)
    port = parts.port or (443 if "https" == parts.scheme else 80)
    if proxy is None:
        if "https" == parts.scheme:
            def dial() -> socket.socket:
                return socket.create_connection((host, port), timeout=timeout or 30)
            return http.client.HTTPSConnection(
                host, port, timeout=timeout, context=_tls_context(host, trust, dial))
        return http.client.HTTPConnection(host, port, timeout=timeout)

    via = urlsplit(proxy if "://" in proxy else "http://" + proxy)
    if "https" == parts.scheme:
        return _TunnelledHTTPS(host, port, via, trust, timeout)
    if "https" == via.scheme:
        return http.client.HTTPSConnection(
            cast(str, via.hostname), _proxy_port(via), timeout=timeout,
            context=ssl.create_default_context())
    return http.client.HTTPConnection(cast(str, via.hostname), _proxy_port(via), timeout=timeout)


# The body of a response, decoded from the content coding it names. A
# gzip body sent as several members is read whole, every member.
def _decode(raw: bytes, coding: str | None) -> bytes:
    coding = (coding or "").strip().lower()
    if not raw or coding not in ("gzip", "x-gzip", "deflate"):
        return raw
    try:
        if "deflate" == coding:
            try:
                return zlib.decompress(raw)
            except zlib.error:
                return zlib.decompress(raw, -zlib.MAX_WBITS)
        out: list[bytes] = []
        rest = raw
        while rest[:2] == b"\x1f\x8b":
            member = zlib.decompressobj(16 + zlib.MAX_WBITS)
            out.append(member.decompress(rest))
            out.append(member.flush())
            rest = member.unused_data
        return b"".join(out)
    except zlib.error:
        return raw


# A body still to be read, decoded from its content coding as it arrives.
# Its connection is not pooled again: closing the body closes it.
class _StreamBody:
    def __init__(self, resp: http.client.HTTPResponse, conn: http.client.HTTPConnection) -> None:
        self._resp: http.client.HTTPResponse | None
        self._resp = resp
        self._conn = conn
        self._coding = ""
        self._inflate: zlib._Decompress | None = None
        self._out = b""

    def decode(self, coding: str | None) -> None:
        self._coding = (coding or "").strip().lower()

    def _inflated(self, data: bytes) -> bytes:
        if self._coding in ("gzip", "x-gzip"):
            out = b""
            while data:
                if self._inflate is None or self._inflate.eof:
                    self._inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
                out += self._inflate.decompress(data)
                data = self._inflate.unused_data if self._inflate.eof else b""
            return out
        if "deflate" == self._coding:
            if self._inflate is None:
                wrapped = 2 <= len(data) and 0x78 == data[0] and 0 == (data[0] << 8 | data[1]) % 31
                self._inflate = zlib.decompressobj(zlib.MAX_WBITS if wrapped else -zlib.MAX_WBITS)
            return self._inflate.decompress(data)
        return data

    def read(self, size: int = -1) -> bytes:
        while self._resp is not None and (size < 0 or len(self._out) < size):
            data = self._resp.read(65536)
            if not data:
                if self._inflate is not None:
                    self._out += self._inflate.flush()
                self.close()
                break
            try:
                self._out += self._inflated(data)
            except zlib.error as e:
                self.close()
                raise ValueError("response body is not valid %s data: %s" % (self._coding, e))
        if size < 0 or len(self._out) <= size:
            out, self._out = self._out, b""
        else:
            out, self._out = self._out[:size], self._out[size:]
        return out

    def close(self) -> None:
        if self._resp is not None:
            self._resp = None
            self._conn.close()


# One request and its response, read whole, on a pooled connection; under
# `stream`, a success body is left unread.
def _exchange(method: str, url: str, data: Any, headers: dict[str, Any], proxy: str | None,
              timeout: float | None, trust: tuple[bytes | None, str] | None = None,
              stream: bool = False) -> tuple[http.client.HTTPResponse, bytes | _StreamBody]:
    parts = urlsplit(url)
    key = (parts.scheme, parts.hostname, parts.port, proxy, trust)
    target = (parts.path or "/") + ("?" + parts.query if parts.query else "")
    sent = dict(headers)
    if proxy is not None and "https" != parts.scheme:
        via = urlsplit(proxy if "://" in proxy else "http://" + proxy)
        target = parts.scheme + "://" + parts.netloc.rsplit("@", 1)[-1] + target
        if via.username:
            sent["Proxy-Authorization"] = _basic(via.username, via.password)

    replay = method in _REPLAYABLE and not hasattr(data, "read")
    conn = _checkout(key)
    while True:
        reused = conn is not None
        if conn is None:
            conn = _connect(parts, proxy, timeout, trust)
        elif conn.sock is not None:
            conn.sock.settimeout(timeout)
        conn.timeout = timeout
        try:
            conn.request(method, target, body=data, headers=sent)
            resp = conn.getresponse()
            if stream and resp.status < 400:
                return resp, _StreamBody(resp, conn)
            raw = resp.read()
        except (http.client.RemoteDisconnected, ConnectionResetError, BrokenPipeError):
            conn.close()
            if reused and replay:
                conn = None
                continue
            raise
        except BaseException:
            conn.close()
            raise
        if resp.will_close:
            conn.close()
        else:
            _checkin(key, conn)
        return resp, raw


# The hop a redirect asks for, as other HTTP clients make it: a 302 or 303
# answering anything but HEAD, and a 301 answering a POST, become a GET
# with no body.
def _redirected(method: str, status: int, data: Any,
                headers: dict[str, Any]) -> tuple[str, Any, dict[str, Any]]:
    if status in (307, 308):
        return method, data, headers
    if status in (302, 303) and "HEAD" != method or 301 == status and "POST" == method:
        method = "GET"
    dropped = ("content-length", "content-type", "transfer-encoding")
    return method, None, {k: v for k, v in headers.items() if k.lower() not in dropped}


def _headers_of(resp: http.client.HTTPResponse) -> dict[str, str]:
    out: dict[str, str] = {}
    for name, value in resp.getheaders():
        name = name.lower()
        out[name] = out[name] + ", " + value if name in out else value
    return out


# Text as UTF-8, and bytes or a file object as they are.
def _request_data(body: Any) -> Any:
    if isinstance(body, str):
        return body.encode("utf-8")
    if isinstance(body, (bytearray, memoryview)):
        return bytes(body)
    if isinstance(body, bytes) or hasattr(body, "read"):
        return body
    return None


_GETONLY_ENV = "VOXGIG_GETONLY_GUARD"


# A GET-only live run refuses any other method before it is sent. The error
# names the path alone: the query can carry a credential.
def _getonly_refusal(fullurl: str, method: Any) -> ProjectNameError | None:
    method = str(method or "GET").upper()
    if os.environ.get(_GETONLY_ENV) != "TRUE" or method == "GET":
        return None
    rest = fullurl
    if "://" in rest:
        rest = re.sub(r"^[^/?#]*", "", rest.split("://", 1)[1])
    path = re.split(r"[?#]", rest, maxsplit=1)[0] or "/"
    return ProjectNameError(
        "fetch_getonly_block", "[GET-ONLY GUARD] blocked " + method + " " + path)


# The request headers as sent, with the project's agent unless the caller
# named one; the agent is recorded in the fetch definition too.
def _request_headers(fetchdef: dict[str, Any]) -> dict[str, Any]:
    headers = fetchdef.get("headers", {})
    out: dict[str, Any] = {}
    for k, v in headers.items():
        if v is not None:
            out[k] = v if isinstance(v, (str, bytes)) else str(v)
    if not any(k.lower() == "user-agent" for k in out):
        out["User-Agent"] = _DEFAULT_USER_AGENT
        headers["user-agent"] = _DEFAULT_USER_AGENT
    return out


def _response(status: int, reason: str | None, headers: dict[str, str], body: str) -> dict[str, Any]:
    json_body: Any = None
    unreadable = False
    if body.strip():
        try:
            json_body = json.loads(body)
        except Exception:
            unreadable = True

    return {
        "status": status,
        "statusText": reason or ("OK" if status < 400 else "Error"),
        "headers": headers,
        "json": lambda: json_body,
        "body": body,
        "unreadable": unreadable,
    }


# The standard library's transport: pooled keep-alive connections, no
# cookie store, and redirects followed by hand. Another origin is sent no
# credential, and a body is not sent on to it: the 3xx is the answer.
# fetchdef["redirect"] == "manual" answers with the 3xx itself.
def _default_http_fetch(fullurl: str, fetchdef: dict[str, Any],
                        ctx: ProjectNameContext | None = None) -> tuple[dict[str, Any] | None, Any]:
    method = str(fetchdef.get("method", "GET") or "GET").upper()
    refused = _getonly_refusal(fullurl, method)
    if refused is not None:
        return None, refused

    headers = _request_headers(fetchdef)
    data = _request_data(fetchdef.get("body"))
    follow = fetchdef.get("redirect") != "manual"

    timeout = fetchdef.get("timeout")
    timeout = timeout if isinstance(timeout, (int, float)) and timeout > 0 else None

    pin, ca, untrusted = _tls_trust(ctx)
    if untrusted is not None:
        return None, untrusted

    # A raw success body is left unread: the raw codec reads it to maxBuffer.
    stream = ctx is not None and "raw" == vs.getpath(getattr(ctx, "point", None), "response.kind")

    url = fullurl
    raw: bytes | _StreamBody | None = None
    hops = 0
    try:
        while True:
            trust = (pin, ca) if (pin is not None or ca != "") and url.lower().startswith("https:") else None
            proxy = _proxy_for(url, fetchdef, trust is None)
            resp, raw = _exchange(method, url, data, headers, proxy, timeout, trust, stream)
            resp_headers = _headers_of(resp)
            location = resp_headers.get("location")
            if not follow or resp.status not in _REDIRECT_STATUS or not location:
                break
            nxt = urljoin(url, location.strip()).split("#", 1)[0]
            crosses = _origin_of(nxt) != _origin_of(url)
            if crosses and data is not None and resp.status in (307, 308):
                break
            if isinstance(raw, _StreamBody):
                raw.close()
            if hops >= _REDIRECT_MAX:
                return None, "Exceeded %d redirects." % _REDIRECT_MAX
            method, data, headers = _redirected(method, resp.status, data, headers)
            if crosses:
                headers = {k: v for k, v in headers.items()
                           if not _is_credential(ctx, k, v)}
            refused = _getonly_refusal(nxt, method)
            if refused is not None:
                return None, refused
            # A signature covers one request, so a same-origin hop is signed
            # afresh; a cross-origin hop has already lost it with the credentials.
            signer = getattr(getattr(ctx, "client", None), "_signer", None)
            if not crosses and signer is not None:
                signed, refused = signer(ctx, nxt, dict(
                    fetchdef, method=method, headers=headers, body=data))
                if refused is not None:
                    return None, refused
                headers = signed["headers"]
            url = nxt
            hops += 1
    except Exception as e:
        if isinstance(raw, _StreamBody):
            raw.close()
        return None, str(e) or e.__class__.__name__

    if isinstance(raw, _StreamBody):
        raw.decode(resp_headers.get("content-encoding"))
        return {
            "status": resp.status,
            "statusText": resp.reason or "OK",
            "headers": resp_headers,
            "body": raw,
        }, None

    # Bytes that are not text still reach the unreadable-body error.
    body = _decode(raw, resp_headers.get("content-encoding")).decode("utf-8", errors="replace")
    return _response(resp.status, resp.reason, resp_headers, body), None


def fetcher_util(ctx: ProjectNameContext, fullurl: str,
                 fetchdef: dict[str, Any]) -> tuple[dict[str, Any] | None, Any]:
    if ctx.client.mode != "live":
        return None, ctx.make_error("fetch_mode_block",
            'Request blocked by mode: "' + ctx.client.mode +
            '" (URL was: "' + fullurl + '")')

    options = ctx.client.options_map()
    if vs.getpath(options, "feature.test.active") is True:
        return None, ctx.make_error("fetch_test_block",
            'Request blocked as test feature is active'
            ' (URL was: "' + fullurl + '")')

    sys_fetch = vs.getpath(options, "system.fetch")

    if sys_fetch is None:
        return _default_http_fetch(fullurl, fetchdef, ctx)

    if callable(sys_fetch):
        sending = _SENDING.set(ctx)
        try:
            return cast(tuple[dict[str, Any] | None, Any], sys_fetch(fullurl, fetchdef))
        finally:
            _SENDING.reset(sending)

    return None, ctx.make_error("fetch_invalid", "system.fetch is not a valid function")
