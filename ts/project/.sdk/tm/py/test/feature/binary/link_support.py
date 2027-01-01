# ProjectName SDK: what the suites of a file that goes by a link share
#
# Two listeners: the API, whose answers hand the links out, and the storage that they
# lead to, another origin by its port.

import functools
import hashlib
import http.server
import json
import os
import re
import shutil
import sys
import tempfile
import threading
import tracemalloc
from contextlib import contextmanager, nullcontext
from importlib.util import find_spec
from urllib.parse import urlsplit

import pytest

from projectname_sdk import ProjectNameSDK
from projectname_sdk.feature.base_feature import ProjectNameBaseFeature

from test.feature.binary.binary_support import (
    CANARY, CONFIG, PROBE, action, call_args, client_of, featured, handle, has, label, params, recorded, signature,
    stating,
)
from test.runner import at_path, place


SIZE = 70000
FILE = bytes((i * 7 + (i >> 8)) & 255 for i in range(SIZE))
ETAG = '"v1"'

HUGE = 64 << 20
# The most that a call may hold of a file which is that long.
LITTLE = 16 << 20


# A request as a listener had it, and its body once that is read.
class Arrival:
    def __init__(self, method, url, headers):
        self.method, self.url, self.body = method, url, None
        self.names = [name.lower() for name in headers]
        self.headers = {name.lower(): value for name, value in headers.items()}

    # The link that it was sent by, as the number in its signature.
    @property
    def sig(self):
        return self.url.partition(signature(""))[2]

    # None where it states none.
    @property
    def length(self):
        stated = self.headers.get("content-length")
        return None if stated is None else int(stated)


class _Listener(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 10

    # As a proxy it is asked by the whole URL.
    def _any(self):
        world, to = self.server.world, urlsplit(self.path)
        far = world.far.endswith(to.netloc) if to.netloc else self.server.far or to.path.startswith("/files/")
        self.req = Arrival(self.command, to.path + ("?" + to.query if to.query else ""), self.headers)
        nth, own = world.came(far, self.req)
        if own is None or not own(nth, self):
            (world.store if far else world.hand)(self)

    do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = _any

    def log_message(self, *args):
        pass

    # The request's body in pieces, as far as it comes.
    def pieces(self):
        if "chunked" != (self.headers.get("transfer-encoding") or "").lower():
            yield from self._pieces_of(self.req.length or 0)
            return
        size = -1
        while 0 != size:
            size = int(self.rfile.readline().strip() or b"0", 16)
            yield from self._pieces_of(size)
            self.rfile.readline()

    def _pieces_of(self, left):
        while 0 < left:
            piece = self.rfile.read(min(left, 65536))
            if not piece:
                return
            left -= len(piece)
            yield piece

    def read(self):
        if self.req.body is None:
            self.req.body = b"".join(self.pieces())
        return self.req.body

    # Answers the request once its body is read: a map as JSON.
    def say(self, status, headers=None, body=b""):
        self.read()
        media = {"content-type": "application/json"} if isinstance(body, dict) else {}
        body = json.dumps(body).encode() if isinstance(body, dict) else body
        self.begin(status, {**media, **(headers or {}), "content-length": len(body)})
        self.wfile.write(body)
        return True

    def begin(self, status, headers):
        self.send_response_only(status)
        for name, value in headers.items():
            self.send_header(name, str(value))
        self.end_headers()

    # Begins a file, and breaks the connection off.
    def cut(self):
        self.begin(200, {"content-length": SIZE, "etag": ETAG})
        self.wfile.write(FILE[:1000])
        return self.lose()

    # Ends the connection where it stands, with no answer or with half of one.
    def lose(self):
        self.close_connection = True
        return True

    # Begins a file, and waits for the client to go.
    def stall(self):
        self.cut()
        return self.wait()

    # Waits for the client to let the connection go, which `world.left` then says.
    def wait(self):
        try:
            gone = b"" == self.rfile.read(1)
        except ConnectionError:
            gone = True
        if gone:
            self.server.world.left.set()
        return self.lose()


class _Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    # A client that goes is no fault. Any other ends the case, and not its thread alone.
    def handle_error(self, request, client_address):
        fault = sys.exc_info()[1]
        if not isinstance(fault, OSError):
            self.world.fault = fault


@contextmanager
def serving(world, far):
    server = _Server(("127.0.0.1", 0), _Listener)
    server.world, server.far = world, far
    threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
    try:
        yield "http://127.0.0.1:" + str(server.server_address[1])
    finally:
        server.shutdown()
        server.server_close()


# A case's own API and storage. `states` says what the nth link states beside its URL;
# `hands` and `holds` answer the nth request at each, or leave it to the usual answer.
class LinkWorld:
    def __init__(self, ref, facts):
        self.ref, self.facts, self.api, self.far = ref, facts, "", ""
        self.states = self.hands = self.holds = self.fault = None
        self.lock, self.left = threading.Lock(), threading.Event()
        self.clear()

    # Forgets what has come so far, and the links handed out.
    def clear(self):
        with self.lock:
            self.asked, self.took, self.links = [], [], 0
        self.left.clear()

    def came(self, far, req):
        with self.lock:
            come, own = (self.took, self.holds) if far else (self.asked, self.hands)
            come.append(req)
            return len(come), own

    # How many requests came to the API, and to the storage.
    def counts(self):
        return len(self.asked), len(self.took)

    def sigs(self):
        return ",".join(req.sig for req in self.took)

    # How often the API is asked for a link: never where the record has it already.
    def asks(self):
        return 0 if "record" == self.ref["kind"] else 1

    # The API's usual answer: the record of the point that is asked, with the next link.
    def hand(self, at):
        fact, point, headers = self.facts[0], self.ref["point"], {}
        end = None if fact.get("complete") is None else ending(self.ref)
        link = {}
        if end is not None and at.command == end["method"] and at.req.url.split("?")[0] == route(end):
            point = end
        else:
            with self.lock:
                self.links += 1
                link = {"url": self.far + "/files/take?sig=" + signature(self.links)}
                link.update({} if self.states is None else self.states(self.links))
        record = {**params(point), "id": "p1"}
        for name, value in link.items():
            path = fact.get(name)
            if isinstance(path, str) and path.startswith("header:"):
                headers[path[7:]] = value
            elif isinstance(path, str):
                place(record, path, value)
        listed = "list" == self.ref["op"] and point is self.ref["point"]
        at.say(200, headers, recorded(point, [record] if listed else record))

    # The storage's usual answer: the file, or a part of it, to a GET.
    def store(self, at):
        at.read()
        if "GET" != at.command:
            return at.say(200, {"etag": ETAG})
        part = re.fullmatch(r"bytes=(\d+)-(\d+)", at.req.headers.get("range") or "")
        first, last = (0, SIZE - 1) if part is None else map(int, part.groups())
        media = (self.facts[0].get("media") or "*/*").replace("*/*", "application/octet-stream")
        return at.say(200 if part is None else 206, {
            "etag": ETAG, "content-type": media.replace("/*", "/x-take"),
            "content-disposition": 'attachment; filename="take.bin"',
            **({} if part is None else {"content-range": "bytes %d-%d/%d" % (first, last, SIZE)}),
        }, FILE[first:last + 1])

    # A client of the case's own. A project can start `retry`, so it is off where a case
    # does not ask for it.
    def client(self, binary=None, feature=None, **sdkopts):
        return client_of(self.api, binary, {"headers": {"x-canary": CANARY, "cookie": "sid=" + CANARY}, **sdkopts},
                         {"retry": {"active": False}, **(feature or {})})

    # A client in test mode, whose slot holds the file.
    def offline(self, net=None):
        given, ref, media = {"net": net}, self.ref, self.facts[0].get("media") or "*"
        if ref is not None:
            held = {"data": list(FILE), "type": "application/octet-stream" if "*" in media else media}
            given.update(entity={ref["entity"]: {"p1": {**params(ref["point"]), "id": "p1"}}},
                         binary={ref["entity"]: {"p1": {ref["slot"] or "$body": held}}})
        return ProjectNameSDK.test(given, at_path({"feature": {"binary": {"active": True}}}))

    # An entity that has what the slot's link comes from, and the slot's handle. The call
    # that answers a record is no part of a case.
    def on(self, client):
        ref = self.ref
        if "record" != ref["kind"]:
            return handle(client, ref)
        made = getattr(getattr(client, ref["accessor"])(), ref["op"])({**call_args(ref["point"]), "id": "p1"})
        ent = made[0] if isinstance(made, list) else made
        self.asked = []
        return ent, ent.binary(ref["slot"]) if ref["slot"] else ent.binary()


def route(point):
    return "/" + "/".join("p1" if str(part).startswith("{") else str(part) for part in point.get("parts") or [])


# The point of the operation that ends a write of the slot.
def ending(ref):
    end = ref["complete"]
    return next(point for point in CONFIG["entity"][ref["entity"]]["op"][end["op"]]["points"]
                if (end.get("action") or "") == (action(point) or ""))


# Runs with listeners of its own, and the slot's links stated as `more` says, or as the
# model does where it is None. With no slot there is the storage alone.
@contextmanager
def linked(ref, more=None):
    if ref is None:
        facts = [{}]
    elif more is None:
        facts = [link for link in ref["point"]["links"] if (ref["slot"], ref["way"]) == (link["slot"], link["dir"])]
    else:
        facts = [{"url": "link.href", "expires": "link.until", "method": "link.method", "headers": "link.headers",
                  "slot": ref["slot"], "dir": ref["way"], **more}]
    world = LinkWorld(ref, facts)
    world.dir = tempfile.mkdtemp(prefix="binary-link-")
    try:
        with serving(world, False) as world.api, serving(world, True) as world.far, \
                nullcontext() if ref is None else stating(ref, facts):
            yield world
    finally:
        shutil.rmtree(world.dir, ignore_errors=True)
    if world.fault is not None:
        raise world.fault


# Runs with the operation's endpoints that `points` are, in place of the model's.
@contextmanager
def routed(ref, points):
    op = CONFIG["entity"][ref["entity"]]["op"][ref["op"]]
    kept, op["points"] = op["points"], points
    try:
        yield
    finally:
        op["points"] = kept


# The cases of a block, each with what it needs: plugins, a feature, a form, an operation
# that ends the write, or a link that can be asked for again.
class Cases(list):
    def add(self, name, *needs):
        def wrap(run):
            self.append((name, needs, run))
            return run
        return wrap

    def of(self, ref):
        can = {"form": callable((PROBE.get_root_ctx().utility.codec or {}).get("multipart")),
               "end": (ref or {}).get("complete") is not None, "again": "record" != (ref or {}).get("kind"),
               "requests": find_spec("requests") is not None}
        return [(name, needs, run) for name, needs, run in self
                if all(can[need] if need in can else has(need) or featured(need) for need in needs)]


def called(ref, name):
    return label(ref) + " " + ref["way"] + ": " + name


# Runs a case of a block, whose line counts it.
def counted(ran, run, *given):
    ran["ran"] += 1
    try:
        run(*given)
    except BaseException as err:
        ran["failed"] += 0 if isinstance(err, pytest.skip.Exception) else 1
        raise


# A request at the storage has these headers and no others, each once: none of the
# client's, and of those that http.client adds only the host, an encoding and a length.
def bare(req, *names):
    others = [name for name in req.names if name not in ("accept-encoding", "host", *names)]
    assert ([], len(req.names)) == (others, len(set(req.names))), req.names
    assert CANARY not in req.url + json.dumps(req.headers)


class _Stages(ProjectNameBaseFeature):
    def __init__(self, saw):
        super().__init__()
        self.name = "stages"
        for stage in ("PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone", "PreUnexpected"):
            setattr(self, stage, functools.partial(saw, stage))


# A client with a feature of the program's own, which tells each stage of a call.
def hooked(client, saw):
    client.get_utility().feature_add(client.get_root_ctx(), _Stages(saw))
    return client


# A client whose every request goes through a wrapper of the program's own.
def wrapped(client, wrap):
    utility = client.get_root_ctx().utility
    utility.fetcher = functools.partial(wrap, utility.fetcher)
    return client


# The most that was held at once while it ran.
def held_by(run):
    tracemalloc.start()
    try:
        run()
        return tracemalloc.get_traced_memory()[1]
    finally:
        tracemalloc.stop()


# As much of a file as is read, the same each time.
class Huge:
    _PERIOD = bytes(range(256)) * 257

    def __init__(self, size=HUGE):
        self.at, self.size = 0, size

    def read(self, size=65536):
        size = min(size, 65536, self.size - self.at)
        at = self.at % 256
        self.at += size
        return self._PERIOD[at:at + size]


def digest_of(pieces):
    out = hashlib.sha256()
    for piece in pieces:
        out.update(piece)
    return out.hexdigest()


def pieces_of(reader):
    return iter(lambda: reader.read(65536), b"")


@functools.lru_cache(None)
def huge_digest():
    return digest_of(pieces_of(Huge()))


# A file to send, in each thing that can hold one: its name, what makes it, whether it can
# be sent again, and whether its request states a length.
def sources(world, file):
    path = os.path.join(world.dir, "take.wav")
    with open(path, "wb") as out:
        out.write(file)
    return [
        ("bytes", lambda _client: file, True, True),
        ("typed bytes", lambda client: client.binary.bytes(file, {"type": "audio/x-take"}), True, True),
        *([("a path", lambda client: client.binary.path(path), True, True)] if has("fs") else []),
        *([("a stream of its size", lambda client: client.binary.stream(iter([file]), {"size": len(file)}), False,
            True), ("a stream", lambda client: client.binary.stream(iter([file[:9], file[9:]])), False, False)]
          if has("stream") else []),
    ]


# 64 MB in each thing that is read as it is sent.
def huge_sources(world, client):
    path = os.path.join(world.dir, "huge.bin")
    if has("fs"):
        with open(path, "wb") as out:
            shutil.copyfileobj(Huge(), out)
    return [*([client.binary.path(path)] if has("fs") else []),
            *([client.binary.stream(Huge(), {"size": HUGE})] if has("stream") else [])]
