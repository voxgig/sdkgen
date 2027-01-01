# ProjectName SDK: an upload session at a link, beyond its shared cases
#
# What data cannot say: streams and files on a disk, real sockets, a call that is given up
# on, calls at once, and what a client keeps of an upload once it is over.

import gc
import hashlib
import io
import json
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor

import pytest

from test.feature.binary.binary_support import (
    Let, accessors, action, direct_ops, featured, has, in_time, lacking, link_slots, quoted, refused, say, settle,
    signature,
)
from test.feature.binary.link_support import (
    HUGE, LITTLE, SIZE as WHOLE, Cases, bare, called, counted, held_by, hooked, huge_digest, huge_sources, linked,
    routed, sources, wrapped,
)


SIZE = 10 * WHOLE
FILE = bytes((i * 7 + (i >> 8)) & 255 for i in range(SIZE))
STEP = 327680

# The sizes that a dialect takes appends in are whole numbers of these.
GRAINS = {"graph": 327680, "google": 262144, "ietf": 1, "tus": 1}
PLUGINS = {"graph": "session-graph", "google": "session-google", "ietf": "session-rufh", "tus": "session-tus"}
DIALECTS = [name for name in GRAINS if has("indirect") and has(PLUGINS[name])]

SENT = ("content-length", "content-range", "content-type", "tus-resumable", "upload-complete",
        "upload-draft-interop-version", "upload-offset")

STEPS = {"session": {"chunk": STEP}}
ONCE = {"session": {"chunk": STEP, "attempts": 1}}

CASES = Cases()


# What a session at the storage has of its file.
class _Held:
    def __init__(self):
        self.digest, self.at, self.done, self.gone, self.took = hashlib.sha256(), 0, False, False, []


# The storage as the far end of upload sessions, each at a URL of its own. Of the nth
# append it keeps the bytes that `keeps` says, and `breaks` can answer it instead.
class _Far:
    def __init__(self, dialect):
        self.dialect, self.held, self.size, self.lock = dialect, {}, None, threading.Lock()
        self.afresh()

    def afresh(self, keeps=None, breaks=None):
        self.keeps, self.breaks, self.appends = keeps, breaks, 0

    # The session that the nth link opens.
    def of(self, n=1):
        return next(one for url, one in self.held.items() if url.endswith(signature(n)))

    def __call__(self, _nth, at):
        req = at.req
        with self.lock:
            one = self.held.setdefault(req.url, _Held())
        if one.gone or "DELETE" == at.command:
            gone, one.gone = one.gone, True
            return at.say(404 if gone else 204)
        part = re.fullmatch(r"bytes (\d+)-\d+/(\d+)", req.headers.get("content-range") or "")
        if part is None and "PATCH" != at.command:
            return self._say(at, one)
        first = int(req.headers["upload-offset"] if part is None else part.group(1))
        with self.lock:
            self.appends += 1
            nth = self.appends
        if first != one.at:
            return at.say(409)
        left = HUGE if self.keeps is None else self.keeps(nth)
        for piece in at.pieces():
            kept = piece[:left]
            left -= len(kept)
            one.digest.update(kept)
            one.at += len(kept)
        req.body = b""
        one.took.append(one.at - first)
        one.done = one.at == int(part.group(2)) if part is not None else \
            "?1" == req.headers.get("upload-complete") and req.length == one.at - first
        return self.breaks is not None and self.breaks(nth, at) or self._say(at, one, 202)

    def _say(self, at, one, status=200):
        if self.dialect in ("google", "graph") and one.done:
            return at.say(201, None, {"id": "far-1", "name": "take.bin"})
        if "graph" == self.dialect:
            return at.say(status, None, {"nextExpectedRanges": [str(one.at) + "-"]})
        if "google" == self.dialect:
            return at.say(308, {"range": "bytes=0-" + str(one.at - 1)} if one.at else None)
        return at.say(204, {
            "upload-offset": one.at, "tus-resumable": "1.0.0",
            **({"upload-complete": "?1" if one.done else "?0"} if "ietf" == self.dialect else {}),
            **({} if self.size is None else {"upload-length": self.size}),
        })


# The slot's handle on an entity of its own, which opens a session of the dialect.
def _on(s, client):
    ent, h = s.on(client)
    link = {"op": s.ref["op"], "action": action(s.ref["point"]) or "", "session": [s.far_end.dialect]}
    return ent, type(h)(ent, {s.ref["slot"]: {"action": s.ref["slot"], "link": {"write": link}}}, s.ref["slot"])


def _whole(s, n=1, file=FILE):
    one = s.far_end.of(n)
    assert (len(file), hashlib.sha256(file).hexdigest()) == (one.at, one.digest.hexdigest())


def _dumped(token):
    assert token is not None
    return json.loads(json.dumps(token))


# Sends half of the file, and gives the token of the upload, as text holds it.
def _halved(s, client=None):
    signal = threading.Event()
    s.far_end.afresh(None, lambda nth, _at: 2 == nth and signal.set())
    ent, h = _on(s, client or s.client(STEPS))
    refused(lambda: h.put(FILE, None, {"signal": signal}), "request_aborted")
    s.far_end.afresh()
    token = _dumped(h.token())
    assert SIZE == token["size"] and 0 < token["offset"] < SIZE
    return ent, h, token


@CASES.add("each thing that holds a file goes in appends of a stated length, and nothing of the client's with it")
def _(s):
    client = s.client(STEPS)
    for name, make, _again, sized in sources(s, FILE):
        ent, h = _on(s, client)
        s.clear()
        s.far_end.held.clear()
        if not sized:
            refused(lambda: h.put(make(client)), "binary_source_refused")
            assert (0, 0) == s.counts() or s.far_end.dialect in ("ietf", "tus") and 1 == len(s.took), name
            continue
        assert ent is h.put(make(client)), name
        _whole(s)
        appends = [req for req in s.took if req.length]
        assert 3 == len(appends) and SIZE == sum(req.length for req in appends), name
        for req in s.took:
            bare(req, *SENT)
        assert SIZE == h.info()["size"] and h.token() is None, name


@CASES.add("a file of 64 MB goes in constant memory, and no more at once than its dialect takes")
def _(s):
    client = s.client({"session": {"chunk": 2 * HUGE}})
    for source in huge_sources(s, client):
        _ent, h = _on(s, client)
        s.clear()
        s.far_end.held.clear()
        assert held_by(lambda: h.put(source)) < LITTLE
        one = s.far_end.of()
        assert huge_digest() == one.digest.hexdigest()
        assert ([62586880, HUGE - 62586880] if "graph" == s.far_end.dialect else [HUGE]) == one.took


@CASES.add("a stream of no size goes by the one that the option, its token or the session states", "stream")
def _(s):
    client = s.client(STEPS)
    _ent, h = _on(s, client)
    h.put(client.binary.stream(io.BytesIO(FILE)), {"size": SIZE})
    _whole(s)
    s.clear()
    s.far_end.held.clear()
    _ent, h, token = _halved(s)
    h.put(client.binary.stream(io.BytesIO(FILE)), {"resume": token})
    _whole(s)
    if s.far_end.dialect in ("ietf", "tus"):
        s.clear()
        s.far_end.held.clear()
        s.far_end.size = SIZE
        _ent, h = _on(s, client)
        h.put(client.binary.stream(io.BytesIO(FILE)))
        _whole(s)


@CASES.add("a source that breaks ends the upload by its own error, and another goes on from there", "stream")
def _(s):
    client, stream = s.client(ONCE), Let(FILE[:400000], OSError("/local/x"))
    _ent, h = _on(s, client)
    err = refused(lambda: h.put(client.binary.stream(stream, {"size": SIZE})), "binary_source_refused")
    assert "failed while it was sent" in str(err) and "/local" not in quoted(err)
    token, grain = _dumped(h.token()), GRAINS[s.far_end.dialect]
    assert STEP // grain * grain == token["offset"] <= s.far_end.of().at
    _on(s, s.client(STEPS))[1].put(FILE, {"resume": token})
    _whole(s)


@CASES.add("a stream is read once, so what an append loses of it another file has to bring", "stream")
def _(s):
    client = s.client(STEPS)
    _ent, h = _on(s, client)
    s.far_end.afresh(lambda nth: 1000 if 1 == nth else HUGE, lambda nth, at: 1 == nth and at.lose())
    refused(lambda: h.put(client.binary.stream(io.BytesIO(FILE), {"size": SIZE})), "binary_source_spent")
    s.far_end.afresh()
    _on(s, s.client(STEPS))[1].put(FILE, {"resume": _dumped(h.token())})
    _whole(s)


@CASES.add("an append whose answer is lost or late, or that is cut in two, goes on from what the session has")
def _(s):
    client = s.client({**STEPS, "connect": 300, "idle": 300})

    def late(nth, at):
        return 1 == nth and at.wait()
    for name, make, again, _sized in sources(s, FILE):
        for keeps, breaks in ((None, lambda nth, at: 1 == nth and at.lose()), (None, late),
                              (lambda nth: 100000 if 1 == nth else HUGE, None)) if again else ():
            _ent, h = _on(s, client)
            s.clear()
            s.far_end.held.clear()
            s.far_end.afresh(keeps, breaks)
            h.put(make(client))
            _whole(s)
            assert h.token() is None, name


@CASES.add("a call given up on ends, and leaves what it has to another client")
def _(s):
    _ent, h, token = _halved(s)
    assert s.far + "/files/take?sig=" + signature(1) == token["url"]
    _ent, other = _on(s, s.client(STEPS))
    s.clear()
    other.put(FILE, {"resume": token})
    _whole(s)
    assert 0 == len(s.asked) and other.token() is None

    signal = threading.Event()
    s.far_end.held.clear()
    s.far_end.afresh(None, lambda nth, at: 2 == nth and [signal.set()] and at.say(503, {"retry-after": "15"}))
    _ent, h = _on(s, s.client(STEPS))
    s.clear()
    refused(lambda: in_time(lambda: h.put(FILE, None, {"signal": signal})), "request_aborted")
    assert h.token() is not None
    s.clear()
    refused(lambda: h.put(FILE, None, {"signal": signal}), "request_aborted")
    assert (0, 0) == s.counts()


@CASES.add("the answers and the file are let go, whatever a transport of the program's own leaves")
def _(s):
    answers, leaves = [], []

    def watched(fetch, ctx, url, fetchdef):
        if leaves and (fetchdef.get("transfer") or {}).get("append"):
            fetchdef["body"].read(1000)
            return {"status": 400, "statusText": "Bad Request", "headers": {}, "body": ""}, None
        answer, err = fetch(ctx, url, fetchdef)
        if answer is not None and url.startswith(s.far):
            # One that closes at its end by itself would tell nothing.
            body = answer["body"]
            answers.append(io.BytesIO(body.encode() if isinstance(body, str) else body.read()))
            answer = {**answer, "body": answers[-1]}
        return answer, err
    client = wrapped(s.client(ONCE), watched)
    for _name, make, _again, sized in sources(s, FILE):
        if sized:
            _on(s, client)[1].put(make(client))
    (_ent, h), token = _on(s, client), {}
    h.put(FILE, None, {"progress": lambda _at: token or token.update(h.token())})
    client.binary.abort(token)
    for leaves in ([], [True]) if has("stream") else ():
        stream = Let(*[FILE[at:at + 50000] for at in range(0, SIZE, 50000)])
        _ent, h = _on(s, client)

        def put():
            h.put(client.binary.stream(stream, {"size": SIZE}))
        if leaves:
            refused(put, "binary_source_spent")
        else:
            put()
        assert 1 == stream.released
    assert answers and all(body.closed for body in answers)


@CASES.add("what an upload leaves on its call does not grow with its appends")
def _(s):
    on = {name: {"active": True} for name in ("audit", "cache", "clienttrack", "cost", "debug", "idempotency",
                                              "metrics", "ratelimit", "retry", "telemetry", "timeout")
          if featured(name)}
    left = []

    def leaves(stage, ctx):
        if "PreDone" == stage:
            left.append({name: len(held) for name, held in ctx.out.items() if hasattr(held, "__len__")})
    for size in (2 * STEP, 8 * STEP):
        _ent, h = _on(s, hooked(s.client(STEPS, on), leaves))
        h.put(bytes(size))
        s.far_end.held.clear()
    assert left[-1] == left[-3 if "record" == s.ref["kind"] else -2]


@CASES.add("abort() ends the session, and takes its token from every slot that holds it")
def _(s):
    client = s.client(STEPS)
    _ent, h, token = _halved(s, client)
    _ent, other = _on(s, client)
    signal = threading.Event()
    s.far_end.afresh(None, lambda _nth, _at: signal.set())
    refused(lambda: other.put(FILE, {"resume": token}, {"signal": signal}), "request_aborted")
    assert other.token() is not None and h.token() is not None
    s.clear()
    client.binary.abort(token)
    assert ["DELETE"] == [req.method for req in s.took] and s.far_end.of().gone
    bare(s.took[0], *SENT)
    assert other.token() is None and h.token() is None

    # One of no slot is ended as direct() asks, where the client allows that.
    client = s.client(allow={"op": ["load"]})
    raw = client.direct({"path": "/thing"})["err"]
    assert str(raw) == str(refused(lambda: client.binary.abort({**token, "entity": "link", "slot": ""})))


@CASES.add("a client holds nothing of an upload that is done, or whose entity is gone")
def _(s):
    client, held = s.client(STEPS), []
    for done in (True, False, True, False):
        if done:
            held.append(_on(s, client)[1])
            held[-1].put(FILE)
        else:
            held.append(_halved(s, client)[1])
        s.far_end.held.clear()
    gc.collect()
    assert 2 == len(client._binary._open)
    # One that is gone goes from the list as the next comes.
    held.clear()
    settle(lambda: [gc.collect()] and not any(one() for one in client._binary._open.values()))
    held.append(_halved(s, client))
    assert 1 == len(client._binary._open)


@CASES.add("uploads of one client at once go each by a session of its own, and their tokens can be read", "again")
def _(s):
    client = s.client(STEPS)
    handles = [_on(s, client)[1] for _ in range(6)]
    with ThreadPoolExecutor(6) as pool:
        puts = [pool.submit(h.put, FILE) for h in handles]
        while not all(put.done() for put in puts):
            for h in handles:
                h.token()
            time.sleep(0.001)
        for put in puts:
            put.result()
    for n in range(6):
        _whole(s, n + 1)


@CASES.add("an upload is one run of the pipeline, and its progress is the file's")
def _(s):
    stages, counts = [], []
    client = hooked(s.client(STEPS), lambda stage, _ctx: stages.append(stage))
    _ent, h = _on(s, client)
    stages.clear()
    h.put(FILE, None, {"progress": lambda p: counts.append(p["count"])})
    assert ["PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone"] == stages
    assert sorted(counts) == counts and SIZE == counts[-1]
    # Its token can outlive the call, so the session's URL is a secret of the client's.
    assert signature("") not in client.get_utility().clean(client.get_root_ctx(), s.far + s.took[-1].url)


@CASES.add("an upload that goes on needs no route, and takes no other endpoint's session")
def _(s):
    point, (_ent, _h, token) = s.ref["point"], _halved(s)

    def asking(name):
        select = point.get("select") or {}
        return {**point, "select": {**select, "exist": [*(select.get("exist") or []), name]}}
    with routed(s.ref, [asking("quality"), asking("bitrate")]):
        _ent, h = _on(s, s.client(STEPS))
        s.clear()
        if s.asks():
            refused(lambda: h.put(FILE), "point_no_match")
        h.put(FILE, {"resume": token})
        assert 0 == len(s.asked)
    _whole(s)
    others = [name for name in DIALECTS if name != s.far_end.dialect]
    if others and "action" == s.ref["kind"]:
        other = {**point, "links": [{**s.facts[0], "session": others[0]}],
                 "select": {**(point.get("select") or {}), "$action": "other"}}
        with routed(s.ref, [point, other]):
            _ent, h = _on(s, s.client(STEPS))
            s.clear()
            refused(lambda: h.put(FILE, {"resume": {**token, "dialect": others[0]}}), "binary_resume_invalid")
            assert (0, 0) == s.counts()


@CASES.add("a token of a slot is none of an entity's own session")
def _(s):
    client, (_ent, _h, token) = s.client(), _halved(s)
    for name in accessors(client).values():
        ent = getattr(client, name)()
        if callable(getattr(ent, "resume", None)):
            refused(lambda: ent.resume({**token, "entity": ent.get_name()}), "binary_resume_invalid")


@CASES.add("a request without a body states that length, once", "session-google")
def _(s):
    client = s.client(ONCE)
    _ent, h = _on(s, client)
    s.far_end.afresh(None, lambda _nth, at: at.say(500))
    assert 500 == refused(lambda: h.put(FILE)).status
    client.binary.abort(h.token())
    if "google" == s.far_end.dialect:
        assert [("PUT", 0), ("PUT", 262144), ("DELETE", 0)] == [(req.method, req.length) for req in s.took]
    for req in s.took:
        bare(req, *SENT)


def _in_slot(client, s):
    mock = next(one for one in client.features if "test" == one.name)
    held = mock.slots()[s.ref["entity"]]["p1"][s.ref["slot"] or "$body"]
    assert (SIZE, '"' + hashlib.sha256(FILE).hexdigest()[:32] + '"') == (held["size"], held["etag"])


@CASES.add("in test mode a file goes in a session of the mock's, and one that is ended is gone")
def _(s):
    client, signal, appends = s.offline(), threading.Event(), []
    _ent, h = _on(s, client)
    h.put(FILE, {"chunk": STEP})
    _in_slot(client, s)

    def second(fetch, ctx, url, fetchdef):
        if (fetchdef.get("transfer") or {}).get("append"):
            appends.append(url)
            if 2 == len(appends):
                signal.set()
        return fetch(ctx, url, fetchdef)
    wrapped(client, second)
    _ent, h = _on(s, client)
    refused(lambda: h.put(FILE, {"chunk": STEP}, {"signal": signal}), "request_aborted")
    token = _dumped(h.token())
    client.binary.abort(token)
    assert 404 == refused(lambda: h.put(FILE, {"resume": token}), "binary_session_expired").status


@CASES.add("in test mode a session is one of the mock's own, and takes each byte once")
def _(s):
    client, dialect = s.offline(), s.far_end.dialect
    _ent, h = _on(s, client)

    def put(url, kind=dialect):
        return client.binary.link(url, {"session": kind}).put(FILE, {"chunk": STEP})
    url = h.link("write")["url"]
    assert not s.asks() or url != h.link("write")["url"]
    for other in ("https://files.example.test/take", url.split("?")[0], url.replace("/p1/", "/p2/"),
                  url.replace("expires=", "expires=9"), url.replace("upload=", "upload=9")):
        assert 404 == refused(lambda: put(other), "binary_session_expired").status, other
    for other in DIALECTS:
        if other != dialect:
            refused(lambda: put(url, other), "binary_session_expired")

    # Neither appends before each has read that the session holds nothing.
    both, seen = threading.Barrier(2), threading.local()

    def together(fetch, ctx, to, fetchdef):
        if (fetchdef.get("transfer") or {}).get("append") and not hasattr(seen, "waited"):
            seen.waited = both.wait(10)
        return fetch(ctx, to, fetchdef)
    utility = client.get_root_ctx().utility
    fetcher = utility.fetcher
    wrapped(client, together)
    with ThreadPoolExecutor(2) as pool:
        puts = [pool.submit(put, url) for _ in range(2)]
        assert 1 <= sum(one.exception() is None for one in puts), [str(one.exception()) for one in puts]
    utility.fetcher = fetcher
    _in_slot(client, s)
    refused(lambda: put(url), "binary_session_expired" if "graph" == dialect else "binary_session_conflict")


@CASES.add("a link of the caller's own opens a session, and its token names it")
def _(s):
    url, opts, signal = s.far + "/files/take?sig=" + signature(1), {"session": s.far_end.dialect}, threading.Event()
    by = s.client(STEPS).binary.link(url, opts)
    s.far_end.afresh(None, lambda nth, _at: 2 == nth and signal.set())
    err = refused(lambda: by.put(FILE, None, {"signal": signal}), "request_aborted")
    token = _dumped(by.token())
    assert url == token["url"] and signature(1) not in quoted(err)
    by = s.client(STEPS).binary.link(url, opts)
    assert by is by.put(FILE, {"resume": token})
    _whole(s)
    assert 0 == len(s.asked) and SIZE == by.info()["size"]
    refused(by.bytes, "binary_link_refused")


SLOTS = sorted((ref for ref in link_slots(DIALECTS) if "write" == ref["way"]), key=lambda ref: len(direct_ops(ref)))
RAN = {"ran": 0, "failed": 0}
WITHOUT = None if has("indirect") else "this SDK does not have the indirect plugin active"
UNLINKED = WITHOUT or (None if SLOTS else "this SDK declares no slot that such a session writes") or \
    (None if DIALECTS else "this SDK has the plugin of no session that a link opens")


# A slot of each kind takes the first case, and the first of them every one, for each dialect.
def _cases():
    ran = set()
    for ref in [] if UNLINKED else SLOTS:
        if ref["kind"] in ran:
            continue
        for dialect in DIALECTS:
            for name, needs, run in CASES.of(ref)[:1 if ran else None]:
                if not set(needs) & set(PLUGINS.values()) or PLUGINS[dialect] in needs:
                    yield ref, dialect, name, run
        ran.add(ref["kind"])


RUNS = list(_cases())

lacking("linked sessions", UNLINKED)


@pytest.fixture(scope="module", autouse=True)
def _lines():
    yield
    if not UNLINKED:
        say("binary: linked sessions ran " + str(RAN["ran"]) + " case(s), " + str(RAN["failed"]) + " failed")


@pytest.mark.parametrize("ref,dialect,name,run", RUNS,
                         ids=[called(ref, dialect + " " + name) for ref, dialect, name, _run in RUNS])
def test_session(ref, dialect, name, run):
    with linked(ref, {"session": dialect}) as world:
        world.holds = world.far_end = _Far(dialect)
        counted(RAN, run, world)


# Each slot by the session that its own model states.
@pytest.mark.parametrize("ref", [] if UNLINKED else [ref for ref in SLOTS if not direct_ops(ref)],
                         ids=lambda ref: called(ref, "its own model"))
def test_a_session_that_the_model_states(ref):
    def run(s):
        s.holds = s.far_end = _Far(s.facts[0]["session"])
        _ent, h = s.on(s.client(STEPS))
        h.put(FILE)
        _whole(s)
    with linked(ref) as world:
        if world.facts[0].get("session") in DIALECTS:
            counted(RAN, run, world)


# A link that opens a session of a dialect that this SDK has no plugin for.
@pytest.mark.skipif(bool(WITHOUT), reason=str(WITHOUT))
@pytest.mark.parametrize("dialect", [name for name in GRAINS if name not in DIALECTS])
def test_a_dialect_that_this_sdk_cannot_use(dialect):
    with linked(None) as world:
        by = world.client().binary.link(world.far + "/files/take", {"session": dialect})
        assert PLUGINS[dialect] in str(refused(lambda: by.put(FILE), "binary_feature_inactive"))
        assert (0, 0) == world.counts()
