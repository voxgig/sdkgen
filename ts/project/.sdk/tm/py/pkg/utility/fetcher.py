# ProjectName SDK utility: fetcher

from __future__ import annotations
from typing import TYPE_CHECKING, Any, Callable, Iterator, cast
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
import time
import zlib
from contextvars import ContextVar
from urllib.parse import SplitResult, unquote, urljoin, urlsplit
from urllib.request import getproxies_environment, proxy_bypass_environment  # type: ignore[attr-defined]
from projectname_sdk.utility.voxgig_struct import voxgig_struct as vs
from projectname_sdk.utility.media import TextJson, json_text
from projectname_sdk.utility.option import OPTION, feature_option, option
from projectname_sdk.utility.origin import (
    BareRecord, api_origin, bare_checked, is_bare, link_of, mark_bare, origin_of, trust_holds,
)
from projectname_sdk.utility.plain import header_text, json_body
from projectname_sdk.core.binary_source import join_pieces, read_once
from projectname_sdk.core.control import signal_set
from projectname_sdk.core.error import ProjectNameError
from projectname_sdk.utility.result_body import event_answer, max_buffer
from projectname_sdk.utility.transfer import (
    PIECE, cancel_body, check_empty, hop_refusal, redirect_refused, register_capability, resend_body,
    timed_transfer, transfer_of, watch_signal)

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
_FILE_REDIRECT = (301, 302, 307, 308)

# What an error answer to a file point is read to; the rest is never read.
_ERROR_BODY_MAX = 65536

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
    fingerprint = option(ctx, OPTION["tls.fingerprint"])
    ca = option(ctx, OPTION["tls.ca"])
    fingerprint = fingerprint.strip() if isinstance(fingerprint, str) else ""
    ca = ca.strip() if isinstance(ca, str) else ""
    if fingerprint == "":
        return None, ca, None
    hexpin = fingerprint.lower()
    if hexpin.startswith("sha256:"):
        hexpin = hexpin[len("sha256:"):]
    hexpin = hexpin.replace(":", "")
    if re.fullmatch(r"[0-9a-f]{64}", hexpin) is None:
        return None, "", OPTION["tls.fingerprint"]["path"] + \
            " is not a SHA-256 fingerprint of 64 hex digits"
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
            raise ssl.SSLError("the server's certificate is not the one " +
                               OPTION["tls.fingerprint"]["path"] + " names")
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
# gzip body sent as several members is read whole, every member. What does
# not decode is left as it came.
def _decode(raw: bytes, coding: str | None, whole: bool) -> bytes:
    coding = (coding or "").strip().lower()
    if not raw or coding not in ("gzip", "x-gzip", "deflate"):
        return raw
    try:
        if "deflate" == coding:
            return _member(zlib.decompressobj(_deflate_bits(raw)), raw, coding, whole)[0]
        out: list[bytes] = []
        rest = raw
        while rest[:2] == _GZIP_MAGIC:
            data, rest = _member(zlib.decompressobj(16 + zlib.MAX_WBITS), rest, coding, whole)
            out.append(data)
        return b"".join(out) if out else raw
    except zlib.error:
        return raw


# The rest of a member, and what follows it. zlib says nothing of data that
# stops before its end.
def _member(inflate: zlib._Decompress | None, data: bytes, coding: str,
            whole: bool) -> tuple[bytes, bytes]:
    out = b"" if inflate is None else inflate.decompress(data) + inflate.flush()
    if whole and (inflate is None or not inflate.eof):
        raise EOFError("response body ended inside its %s data" % coding)
    return out, b"" if inflate is None else inflate.unused_data


# Deflate data with a zlib header, or raw as some servers send it.
def _deflate_bits(data: bytes) -> int:
    wrapped = 2 <= len(data) and 8 == data[0] & 15 and 0 == (data[0] << 8 | data[1]) % 31
    return zlib.MAX_WBITS if wrapped else -zlib.MAX_WBITS


# A body whose content coding does not decode: a fault of the body, raised
# as a failed read, which a transfer reports as its own.
class _BodyFault(OSError):
    pass


_GZIP_MAGIC = b"\x1f\x8b"


# A body still to be read, decoded from its content coding as it arrives.
# Its connection is not pooled again: closing the body closes it. No step
# decodes more than a read asks for, so a small coded chunk never inflates
# whole in memory; and bytes after the last gzip member that are not
# another member are dropped, as _decode drops them.
class _StreamBody:
    def __init__(self, resp: http.client.HTTPResponse, conn: http.client.HTTPConnection,
                 sock: socket.socket | None = None) -> None:
        self._resp: http.client.HTTPResponse | None
        self._resp = resp
        self._conn = conn
        self._sock = sock
        self._coding = ""
        self._inflate: zlib._Decompress | None = None
        self._input = b""
        self._more = False
        self._trailing = False
        self._out = b""

    def decode(self, coding: str | None) -> None:
        self._coding = (coding or "").strip().lower()

    def _inflated(self, limit: int) -> bytes:
        data, self._input = self._input, b""
        if self._trailing:
            return b""
        if self._coding in ("gzip", "x-gzip"):
            if self._inflate is not None and self._inflate.eof:
                if not data.startswith(_GZIP_MAGIC[:len(data)]):
                    self._trailing = True
                    return b""
                if len(data) < 2:
                    self._input, self._more = data, True
                    return b""
                self._inflate = None
            if self._inflate is None:
                self._inflate = zlib.decompressobj(16 + zlib.MAX_WBITS)
            out = self._inflate.decompress(data, limit)
            self._input = self._inflate.unconsumed_tail or \
                (self._inflate.unused_data if self._inflate.eof else b"")
            return out
        if "deflate" == self._coding:
            if self._inflate is None:
                if len(data) < 2:
                    self._input, self._more = data, True
                    return b""
                self._inflate = zlib.decompressobj(_deflate_bits(data))
            out = self._inflate.decompress(data, limit)
            self._input = self._inflate.unconsumed_tail
            return out
        return data

    # What has arrived, up to size, without waiting for the rest of it; with
    # no size, the whole of what is left.
    def read(self, size: int = -1) -> bytes:
        whole = size is None or size < 0
        if 0 == size:
            return b""
        step = 65536 if whole else max(size, 1)
        while self._resp is not None and (whole or not self._out):
            if not self._input or self._more:
                data = self._resp.read1(65536)
                if not data:
                    # http.client ends a body that was cut short as if it were whole.
                    left = self._resp.length
                    self.close()
                    if left:
                        raise EOFError("response body ended %d bytes before its declared length" % left)
                    if (self._inflate is not None or self._input) and not self._trailing:
                        try:
                            self._out += _member(self._inflate, b"", self._coding, True)[0]
                        except zlib.error as e:
                            raise _BodyFault("response body is not valid %s data: %s" %
                                             (self._coding, e)) from None
                    break
                self._input, self._more = self._input + data, False
            try:
                self._out += self._inflated(step)
            except zlib.error as e:
                self.close()
                raise _BodyFault("response body is not valid %s data: %s" % (self._coding, e)) from None
        if whole or len(self._out) <= size:
            out, self._out = self._out, b""
        else:
            out, self._out = self._out[:size], self._out[size:]
        return out

    @property
    def closed(self) -> bool:
        return self._resp is None

    # A read blocked on the socket returns once it is shut down. The socket
    # is the one the request was sent on: http.client lets go of it once a
    # response that will not keep the connection has its headers.
    def abort(self) -> None:
        sock = self._sock or getattr(self._conn, "sock", None)
        if sock is not None:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        self.close()

    def close(self) -> None:
        if self._resp is not None:
            self._resp = None
            self._conn.close()


# A connect that ran out of time, told apart from a read that did.
class _ConnectTimeout(TimeoutError):
    pass


# How far the clock of a deadline moves at once: 16 ms on Windows, where a
# wait that ends with the deadline can end before the clock says so.
_CLOCK_STEP = time.get_clock_info("monotonic").resolution


# How long to wait for a deadline, an instant of time.monotonic(): the clock
# has passed it when the wait is over.
def _time_left(until: float) -> float:
    return max(until - time.monotonic(), 0.001) + _CLOCK_STEP


# The reads of an answer under one deadline: each waits for what is left of it.
class _TimedReads(io.RawIOBase):
    def __init__(self, sock: Any, source: Any, until: float) -> None:
        super().__init__()
        self._sock = sock
        self._source = source
        self._until = until

    def makefile(self, *_args: Any, **_kw: Any) -> io.BufferedReader:
        return io.BufferedReader(self)

    def readable(self) -> bool:
        return True

    def readinto(self, into: Any) -> Any:
        if self._until < time.monotonic():
            raise TimeoutError("timed out")
        self._sock.settimeout(_time_left(self._until))
        return self._source.readinto1(into)

    def close(self) -> None:
        if not self.closed:
            self._source.close()
        super().close()


# What a server said before it closed on a request it had not read whole, as one
# that refuses a file does. It has arrived by then, so none is waited for, and
# no failure of this look replaces why the sending failed.
def _early_answer(conn: http.client.HTTPConnection) -> http.client.HTTPResponse | None:
    try:
        if not _dropped(conn):
            return None
        conn.sock.settimeout(1)
        return conn.getresponse()
    except Exception:
        return None


# What a file transfer holds in memory, in pieces: the clock is told of each,
# and a socket's limit is that of one.
def _pieces(data: bytes, moved: Callable[[], None]) -> Iterator[memoryview]:
    whole = memoryview(data)
    for at in range(0, len(whole), PIECE):
        moved()
        yield whole[at:at + PIECE]


# One request and its response, read whole, on a pooled connection; an answer
# `unread` names keeps its body unread. A timeout is seconds, or a pair: the
# connect's, then each read's. Both are cut to what is left until a deadline.
def _exchange(method: str, url: str, data: Any, headers: dict[str, Any], proxy: str | None,
              timeout: Any, trust: tuple[bytes | None, str] | None = None,
              unread: Callable[[http.client.HTTPResponse], bool] | None = None,
              bound: int | None = None,
              until: float | None = None,
              moved: Callable[[], None] | None = None,
              ) -> tuple[http.client.HTTPResponse, bytes | _StreamBody]:
    connect_t, read_t = timeout if isinstance(timeout, tuple) else (timeout, timeout)
    told = moved if isinstance(data, bytes) and data else None

    def within(limit: Any) -> Any:
        return limit if until is None else _time_left(until)

    def answered(sock: Any, *args: Any, **kw: Any) -> http.client.HTTPResponse:
        if until is not None:
            sock = _TimedReads(sock, sock.makefile("rb"), until)
        return http.client.HTTPResponse(sock, *args, **kw)

    parts = urlsplit(url)
    key = (parts.scheme, parts.hostname, parts.port, proxy, trust)
    target = (parts.path or "/") + ("?" + parts.query if parts.query else "")
    sent = dict(headers)
    if told is not None and not any("content-length" == name.lower() for name in sent):
        sent["Content-Length"] = str(len(data))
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
            conn = _connect(parts, proxy, within(connect_t), trust)
        conn.timeout = within(connect_t)
        cast(Any, conn).response_class = answered
        try:
            if conn.sock is None:
                try:
                    conn.connect()
                except TimeoutError as e:
                    raise _ConnectTimeout(str(e) or "connect timed out") from e
            conn.sock.settimeout(within(read_t))
            sock = conn.sock
            early = None
            try:
                conn.request(method, target, body=data if told is None else _pieces(data, told),
                             headers=sent)
            except (ConnectionError, ssl.SSLEOFError):
                early = _early_answer(conn)
                if early is None:
                    raise
            resp = early or conn.getresponse()
            if unread is not None and unread(resp):
                return resp, _StreamBody(resp, conn, sock)
            if bound is not None and 400 <= resp.status:
                raw = resp.read(bound)
                conn.close()
                return resp, raw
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
        if early is not None or resp.will_close:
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


# Text as UTF-8, a body in pieces as one, bytes or a file object as they are, and
# any other as JSON, or as the error that says what cannot be.
def _request_data(body: Any) -> Any:
    if isinstance(body, str):
        return body.encode("utf-8")
    if isinstance(body, (bytearray, memoryview)):
        return bytes(body)
    if body is None or isinstance(body, bytes) or hasattr(body, "read"):
        return body
    if read_once(body):
        return join_pieces(body)
    text = json_body(body)
    return ProjectNameError("request_body_encode", str(text)) if isinstance(text, ValueError) else \
        text.encode("utf-8")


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
# named one or the request is bare; the agent is recorded in the fetch
# definition too.
def _request_headers(fetchdef: dict[str, Any]) -> dict[str, Any]:
    headers = fetchdef.get("headers", {})
    out: dict[str, Any] = {}
    for k, v in headers.items():
        if v is not None:
            out[k] = v if isinstance(v, (str, bytes)) else header_text(k, v)
    if not is_bare(fetchdef) and not any(k.lower() == "user-agent" for k in out):
        out["User-Agent"] = _DEFAULT_USER_AGENT
        headers["user-agent"] = _DEFAULT_USER_AGENT
    return out


def _response(status: int, reason: str | None, headers: dict[str, str], body: str) -> dict[str, Any]:
    json_body: Any = None
    unreadable = False
    text = json_text(body)
    if text.strip():
        try:
            json_body = json.loads(text)
        except Exception:
            unreadable = True

    return {
        "status": status,
        "statusText": reason or ("OK" if status < 400 else "Error"),
        "headers": headers,
        "json": TextJson(body, json_body),
        "body": body,
        "unreadable": unreadable,
    }


# An event stream need not end: this reads one byte past the bound, and the
# result step refuses the text by that byte.
def _read_events(body: Any, bound: int) -> bytes:
    data = bytearray()
    try:
        while len(data) <= bound:
            chunk = body.read(bound + 1 - len(data))
            if not chunk:
                break
            data += chunk
    finally:
        body.close()
    return bytes(data)


# The standard library's transport: pooled keep-alive connections, no
# cookie store, and redirects followed by hand. A credential goes on only
# between the API's own origins, and a body is not sent on to another
# origin: the 3xx is the answer. fetchdef["redirect"] == "manual" answers
# with the 3xx itself. `first` is where the chain began, if not here.
def _default_http_fetch(fullurl: str, fetchdef: dict[str, Any],
                        ctx: ProjectNameContext | None = None,
                        first: str | None = None) -> tuple[dict[str, Any] | None, Any]:
    method = str(fetchdef.get("method", "GET") or "GET").upper()
    refused = _getonly_refusal(fullurl, method)
    if refused is not None:
        return None, refused

    headers = _request_headers(fetchdef)
    data = _request_data(fetchdef.get("body"))
    if isinstance(data, ProjectNameError):
        return None, data
    follow = fetchdef.get("redirect") != "manual"

    timeout = fetchdef.get("timeout")
    timeout = timeout if isinstance(timeout, (int, float)) and timeout > 0 else None
    if timeout is None and isinstance(fetchdef.get("limits"), tuple):
        timeout = fetchdef["limits"]
    until = fetchdef.get("deadline")
    moved = fetchdef["timed"] if callable(fetchdef.get("timed")) else None

    pin, ca, untrusted = _tls_trust(ctx)
    if ctx is not None and untrusted is not None:
        return None, ctx.make_error("fetch_tls", untrusted)

    # A raw success body is left unread: the raw codec reads it to maxBuffer.
    # An error answer to a file point is read to _ERROR_BODY_MAX. What a file
    # transfer is refused with is its own to read, and so is all that a link's URL
    # answers: the status stands, whatever ends the wait for the text.
    point = getattr(ctx, "point", None)
    transfer = None if ctx is None else transfer_of(ctx, fetchdef)
    leg = (transfer or {}).get("leg") is True
    stream = leg or (ctx is not None and "raw" == vs.getpath(point, "response.kind"))
    bound = _ERROR_BODY_MAX if ctx is not None and vs.getpath(point, "response.binary") is True else None

    def unread(resp: http.client.HTTPResponse) -> bool:
        if leg or transfer is not None and bound is not None and 400 <= resp.status:
            return 0 != resp.length
        return resp.status < 400 if stream else \
            ctx is not None and point is not None and event_answer(ctx, resp.status, _headers_of(resp))

    url = fullurl
    link = link_of(ctx, fetchdef)
    raw: bytes | _StreamBody | None = None
    hops = 0
    left = False
    try:
        while True:
            trust = (pin, ca) if (pin is not None or ca != "") and url.lower().startswith("https:") and \
                trust_holds(ctx, url, first or fullurl, fetchdef) else None
            proxy = _proxy_for(url, fetchdef, trust is None)
            resp, raw = _exchange(method, url, data, headers, proxy, timeout, trust, unread, bound,
                                  until, moved)
            resp_headers = _headers_of(resp)
            location = resp_headers.get("location")
            if not follow or resp.status not in _REDIRECT_STATUS or not location:
                break
            nxt = urljoin(url, location.strip()).split("#", 1)[0]
            crosses = origin_of(nxt) != origin_of(url)
            # A credential crosses origins only between two of the API's own.
            leaves = crosses and not (api_origin(ctx, url, link) and api_origin(ctx, nxt, link))
            if crosses and data is not None and resp.status in (307, 308):
                break
            if isinstance(raw, _StreamBody):
                raw.close()
            if hops >= _REDIRECT_MAX:
                return None, "Exceeded %d redirects." % _REDIRECT_MAX
            method, data, headers = _redirected(method, resp.status, data, headers)
            if leaves:
                headers = {k: v for k, v in headers.items()
                           if not _is_credential(ctx, k, v)}
            refused = _getonly_refusal(nxt, method)
            if refused is not None:
                return None, refused
            # A signature covers one request, so a hop is signed afresh while
            # the chain stays on the API's origins; once it has left them, no
            # hop is signed, and a bare request never is.
            left = left or leaves
            signer = None if is_bare(fetchdef) else \
                getattr(getattr(ctx, "client", None), "_signer", None)
            if not left and signer is not None:
                signed, refused = signer(ctx, nxt, dict(
                    fetchdef, method=method, headers=headers, body=data))
                if refused is not None:
                    return None, refused
                headers = signed["headers"]
            url = nxt
            hops += 1
        if isinstance(raw, _StreamBody):
            raw.decode(resp_headers.get("content-encoding"))
            if ctx is not None and not stream:
                raw = _read_events(raw, max_buffer(ctx))
        else:
            raw = _decode(raw, resp_headers.get("content-encoding"), bound is None or resp.status < 400)
    except Exception as e:
        if isinstance(raw, _StreamBody):
            raw.close()
        # The limits of a timed transfer read the kind of a timeout from it.
        if fetchdef.get("timed") is not None and "Timeout" in type(e).__name__:
            return None, e
        return None, str(e) or e.__class__.__name__

    if isinstance(raw, _StreamBody):
        return {
            "status": resp.status,
            "statusText": resp.reason or "OK",
            "headers": resp_headers,
            "body": raw,
            "url": url,
        }, None

    # Bytes that are not text still reach the unreadable-body error.
    body = raw.decode("utf-8", errors="replace")
    return dict(_response(resp.status, resp.reason, resp_headers, body), url=url), None


# A transfer, or a request whose body was built from a binary source.
def _governed(ctx: ProjectNameContext, fetchdef: dict[str, Any]) -> bool:
    return transfer_of(ctx, fetchdef) is not None or _carries_file(ctx)


def _carries_file(ctx: ProjectNameContext) -> bool:
    return 0 < len(getattr(ctx, "sources", None) or {})


# Whether a request's body is a file, its operation's or one written by a link.
def _sends_file(ctx: ProjectNameContext, fetchdef: dict[str, Any]) -> bool:
    return _carries_file(ctx) or (fetchdef.get("body") is not None and
                                  "write" == (transfer_of(ctx, fetchdef) or {}).get("direction"))


# Followed here, whatever fetch sends the request, for a transfer or a
# request carrying a file: each hop passes the transfer's rule and the
# GET-only guard; a redirect the fetch followed itself is refused, and one
# that leaves a file behind is never the answer.
def _follow_redirects(ctx: ProjectNameContext, fetch: Callable[[str, dict[str, Any]], Any],
                      fullurl: str, fetchdef: dict[str, Any]) -> tuple[Any, Any]:
    url = fullurl
    link = link_of(ctx, fetchdef)
    fdef = dict(fetchdef, redirect="manual")
    hops = 0
    left = False
    while True:
        res, err = fetch(url, fdef)
        if err is not None or not isinstance(res, dict):
            return res, err
        status = res.get("status")

        def refuse(why: str) -> tuple[None, Any]:
            cancel_body(res)
            return None, redirect_refused(ctx, status, why)

        final = res.get("url")
        if res.get("redirected") is True or \
                (isinstance(final, str) and "" != final and origin_of(final) != origin_of(url)):
            return refuse("the transport followed a redirect itself")

        filed = transfer_of(ctx, fdef) is None and _carries_file(ctx) and status in _FILE_REDIRECT
        location = ((res.get("headers") or {}).get("location") or "").strip() \
            if isinstance(res.get("headers"), dict) else ""
        if "" == location or status not in _REDIRECT_STATUS or _REDIRECT_MAX <= hops:
            if not filed:
                return res, None
            return refuse("it names no location" if "" == location else "it is past the redirect limit")
        try:
            nxt = urljoin(url, location).split("#", 1)[0]
            urlsplit(nxt).port
        except ValueError:
            if not filed:
                return res, None
            return refuse("its location is not a URL")

        # As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
        method = str(fdef.get("method") or "GET").upper()
        toget = method not in ("HEAD", "GET") if 303 == status else \
            "POST" == method and status not in (307, 308)
        cross = origin_of(nxt) != origin_of(url)
        # A credential crosses origins only between two of the API's own.
        leaves = cross and not (api_origin(ctx, url, link) and api_origin(ctx, nxt, link))
        body = None if toget else fdef.get("body")

        if toget and 303 != status and _sends_file(ctx, fdef):
            return refuse("it would send the request again without its file")

        transfer = transfer_of(ctx, fdef)
        if transfer is None and body is not None and _carries_file(ctx):
            transfer = {"direction": "write"}
        if transfer is not None:
            if cross:
                register_capability(ctx, nxt)
            spent = False
            if body is not None:
                body, spent = resend_body(fdef)
            why = hop_refusal(ctx, transfer, fdef, url, nxt)
            if why is None and spent:
                why = "its body, a stream, cannot be sent again"
            if why is not None:
                return refuse(why)
        elif body is not None and (cross or read_once(body)):
            return res, None

        headers: dict[str, Any] = {}
        for name, value in (fdef.get("headers") or {}).items():
            dropped = (toget and str(name).lower().startswith("content-")) or \
                (leaves and _is_credential(ctx, name, value))
            if not dropped:
                headers[name] = value
        nextdef = dict(fdef, method="GET" if toget else method, headers=headers)
        if body is None:
            nextdef.pop("body", None)
            nextdef.pop("reopen", None)
        else:
            nextdef["body"] = body

        refused = _getonly_refusal(nxt, nextdef["method"])
        if refused is not None:
            cancel_body(res)
            return None, refused

        # As the platform loop: a hop is signed afresh while the chain stays
        # on the API's origins, and a bare request's never.
        left = left or leaves
        signer = None if is_bare(fdef) else \
            getattr(getattr(ctx, "client", None), "_signer", None)
        if not left and signer is not None:
            signed, refused = signer(ctx, nxt, nextdef)
            if refused is not None:
                cancel_body(res)
                return None, refused
            nextdef = signed

        cancel_body(res)
        url = nxt
        fdef = nextdef
        hops += 1


def fetcher_util(ctx: ProjectNameContext, fullurl: str,
                 fetchdef: dict[str, Any]) -> tuple[dict[str, Any] | None, Any]:
    checked, changed = bare_checked(ctx, fullurl, fetchdef)
    if checked is None:
        return None, changed
    fetchdef = checked

    if signal_set(getattr(getattr(ctx, "ctrl", None), "signal", None)):
        return None, ctx.make_error("request_aborted", "request: aborted by the caller's signal")

    if ctx.client.mode != "live":
        return None, ctx.make_error("fetch_mode_block",
            'Request blocked by mode: "' + ctx.client.mode +
            '" (URL was: "' + fullurl + '")')

    if feature_option(ctx, "test", "active") is True:
        return None, ctx.make_error("fetch_test_block",
            'Request blocked as test feature is active'
            ' (URL was: "' + fullurl + '")')

    sys_fetch = option(ctx, OPTION["system.fetch"])

    # A transfer, or a request carrying a file, is held to the hop rule
    # whatever fetch sends it; a supplied fetch is asked not to follow.
    follows = _governed(ctx, fetchdef) and fetchdef.get("redirect") in (None, "follow")

    def send(ctx: ProjectNameContext, fdef: dict[str, Any]) -> Any:
        # Every attempt and every hop: a file can have grown since the last one.
        def fetch(target: str, fdef: dict[str, Any]) -> Any:
            failure = check_empty(fdef)
            if failure is not None:
                return None, failure
            if sys_fetch is None:
                return _default_http_fetch(target, fdef, ctx, fullurl)
            if callable(sys_fetch):
                sending = _SENDING.set(ctx)
                try:
                    return sys_fetch(target, fdef)
                finally:
                    _SENDING.reset(sending)
            return None, ctx.make_error("fetch_invalid",
                                        OPTION["system.fetch"]["path"] + " is not a valid function")

        if follows:
            return _follow_redirects(ctx, fetch, fullurl, fdef)
        return fetch(fullurl, fdef)

    if transfer_of(ctx, fetchdef) is None:
        out: tuple[dict[str, Any] | None, Any] = send(ctx, fetchdef)
        return out
    return watch_signal(fetchdef.get("signal"),
                        *timed_transfer(ctx, fetchdef, send, tells=sys_fetch is None))


# The one way to send a request to another origin: bare, with the headers
# given and nothing of the client's. A credential among them is the link's
# own, sent as stated and masked for this call.
def bare_request(ctx: ProjectNameContext, url: str,
                 spec: dict[str, Any] | None = None) -> tuple[dict[str, Any] | None, Any]:
    spec = spec if isinstance(spec, dict) else {}
    headers: dict[str, str] = {}
    for name, value in (spec.get("headers") or {}).items():
        value = str(value)
        headers[str(name).lower()] = value
        if _is_credential(ctx, name, value):
            _stated(ctx, value)
    fetchdef: dict[str, Any] = {
        "method": str(spec.get("method") or "GET").upper(),
        "headers": headers,
        "credentials": "omit",
    }
    for key in ("body", "signal", "transfer", "reopen"):
        if spec.get(key) is not None:
            fetchdef[key] = spec[key]
    record = mark_bare(url, fetchdef)["bare"]
    # New lists, as an attempt that timed out reads those of its own copy.
    ctx.out["bare"] = [*_records(ctx, "bare"), record]
    # What bare_of asks once this has returned: the last request to each URL.
    ctx.out["bared"] = [*(one for one in _records(ctx, "bared") if url != one.url), record]
    try:
        out: tuple[dict[str, Any] | None, Any] = ctx.utility.fetcher(ctx, url, fetchdef)
        return out
    finally:
        ctx.out["bare"] = [one for one in _records(ctx, "bare") if one is not record]


def _records(ctx: ProjectNameContext, name: str) -> list[BareRecord]:
    held = ctx.out.get(name)
    return held if isinstance(held, list) else []


_SCHEME_TOKEN = re.compile(r"^[A-Za-z][\w.+-]*\s+(\S+)$", re.ASCII)


# The whole value, and the token after a scheme word.
def _stated(ctx: Any, value: str) -> None:
    add = getattr(getattr(ctx, "utility", None), "clean_add_call", None)
    if not callable(add):
        return
    add(ctx, value)
    found = _SCHEME_TOKEN.match(value.strip())
    if found is not None:
        add(ctx, found.group(1))
