# ProjectName SDK: a file that goes by a link, beyond its shared cases
#
# What data cannot say: streams and files on a disk, real sockets, a call that is given up
# on, hooks, and a wrapper or a transport of the program's own.

import functools
import io
import json
import os
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import pytest

from projectname_sdk import ProjectNameSDK

from test.feature.binary.binary_support import (
    AUTH, BASIC, CANARY, CONFIG, SECRETS, Let, action, arm, call_args, client_of, credentialed, direct_ops, has,
    in_time, kept, label, lacking, link_slots, partials, points, quoted, refused, say, settle, sha, signature,
)
from test.feature.binary.link_support import (
    ETAG, FILE, HUGE, LITTLE, SIZE, Cases, Huge, bare, called, counted, digest_of, held_by, hooked, huge_digest,
    huge_sources, linked, pieces_of, routed, serving, sources, wrapped,
)
from test.runner import UNKEYED, filled, keyed, translated


SENT = ("content-length", "content-type", "transfer-encoding")

READS, WRITES, OWN = Cases(), Cases(), Cases()


def _file(path):
    with open(path, "rb") as given:
        return given.read()


# The file by each way of reading that this SDK has.
def _by_each(h, into):
    piped, own = io.BytesIO(), os.path.join(into, "own.bin")
    yield h.bytes()
    if has("stream"):
        yield b"".join(h.stream())
        with h.open() as reader:
            yield reader.read()
        h.pipe(piped)
        yield piped.getvalue()
    if has("fs"):
        h.save(own)
        yield _file(own)
        h.save_into(into)
        yield _file(os.path.join(into, "take.bin"))


@READS.add("each way of reading gives the file, and nothing of the client's goes with it")
def _(s):
    ent, h = s.on(s.client())
    record = json.dumps(ent.data_get(), default=str)
    got = list(_by_each(h, s.dir))
    assert all(FILE == one for one in got) and len(got) == len(s.took)
    for req in s.took:
        bare(req)
        assert "identity" == req.headers["accept-encoding"]
    # The answer to a plain load is the entity's record.
    assert ("load" == s.ref["kind"]) == (record != json.dumps(ent.data_get(), default=str))
    assert (SIZE, "take.bin") == (h.info()["size"], h.info()["name"])


@READS.add("the requests transport adds its own headers alone", "requests")
def _(s):
    from projectname_sdk.utility.requests_fetch import requests_fetch
    _ent, h = s.on(s.client(system={"fetch": requests_fetch}))
    assert FILE == h.bytes()
    bare(s.took[0], "accept", "connection", "user-agent")


@READS.add("a file of 64 MB is read in constant memory")
def _(s):
    def holds(_n, at):
        at.begin(200, {"content-length": HUGE})
        for piece in pieces_of(Huge()):
            at.wfile.write(piece)
        return True
    s.holds = holds
    _ent, h = s.on(s.client())
    if has("stream"):
        got = []
        assert held_by(lambda: got.append(digest_of(h.stream()))) < LITTLE
        assert [huge_digest()] == got
    if has("fs"):
        path = os.path.join(s.dir, "huge.bin")
        assert held_by(lambda: h.save(path)) < LITTLE
        with open(path, "rb") as given:
            assert huge_digest() == digest_of(pieces_of(given))


@READS.add("a file cut short, one that stalls, and no answer at all")
def _(s):
    _ent, h = s.on(s.client({"idle": 100}))
    s.holds = lambda _n, at: at.cut()
    refused(h.bytes, "binary_truncated")
    s.holds = lambda _n, at: at.stall()
    assert "idle" == refused(h.bytes, "timeout").timeout["kind"]
    s.states = lambda _n: {"url": "http://127.0.0.1:1/files/take"}
    _ent, h = s.on(s.client())
    assert -1 == refused(h.bytes).status


# Saves the slot's file by a client of its own, and gives what its progress said.
def _save(s, binary=None, opts=None):
    seen = []
    _ent, h = s.on(s.client(binary))
    h.save(os.path.join(s.dir, "own.bin"), opts, {"progress": seen.append})
    return seen


# What a save that is cut short asks for, the links that it uses in their order, and the
# attempt that its last progress names.
def _saved(s, asked, sigs, attempt):
    last = _save(s)[-1]
    assert FILE == _file(os.path.join(s.dir, "own.bin"))
    assert (asked, sigs) == (len(s.asked), s.sigs())
    assert (attempt, SIZE) == (last["attempt"], last["count"])
    os.remove(os.path.join(s.dir, "own.bin"))


@READS.add("a save that breaks goes on by its link, from the bytes it has", "fs", "resume")
def _(s):
    s.holds = lambda n, at: 1 == n and at.cut()
    _saved(s, s.asks(), "1,1", 2)
    bare(s.took[1], "if-range", "range")
    assert ("bytes=1000-69999", ETAG) == (s.took[1].headers["range"], s.took[1].headers["if-range"])


@READS.add("one that breaks past the end of its link goes on by another", "fs", "resume", "again")
def _(s):
    # A lifetime counts from the answer: the first is over once it is used.
    s.states = lambda _n: {"expires": 1}
    s.holds = lambda n, at: 1 == n and at.cut()
    _saved(s, 2, "1,2", 2)
    s.clear()
    s.states = None
    s.holds = lambda n, at: at.cut() if 1 == n else 2 == n and at.say(403)
    _saved(s, 2, "1,1,2", 3)


@READS.add("one whose next link is refused too asks no further, and keeps what it has", "fs", "resume")
def _(s):
    s.holds = lambda n, at: at.cut() if 1 == n else at.say(403)
    err = refused(lambda: _save(s, None, {"keepPartial": True}), "binary_link_expired")
    assert (403, 2 * s.asks(), 2 + s.asks()) == (err.status, *s.counts())
    assert 1000 == err.resume["offset"] and 1 == len(partials(s.dir))


@READS.add("a kept part's token holds no link, and goes on in another client by a new one", "fs", "resume")
def _(s):
    path, s.holds = os.path.join(s.dir, "own.bin"), lambda _n, at: at.cut()
    err = refused(lambda: _save(s, {"attempts": 1}, {"keepPartial": True}), "binary_truncated")
    token = json.dumps(err.resume)
    assert "sig" not in token and "http" not in token
    s.holds = None
    _ent, h = s.on(s.client())
    s.clear()
    h.save(path, {"resume": json.loads(token)})
    assert FILE == _file(path) and ["bytes=1000-69999"] == [req.headers["range"] for req in s.took]


@READS.add("a stream closed before its end lets its connection go", "stream")
def _(s):
    s.holds = lambda _n, at: at.stall()
    _ent, h = s.on(s.client())
    for begun in (False, True):
        s.left.clear()
        with h.open() as reader:
            assert not begun or FILE[:9] == reader.read(9)
        assert s.left.wait(5), "its connection is held"


@READS.add("a redirect is followed with nothing of the client's, where hosts let it")
def _(s):
    s.holds = lambda _n, at: "/back" not in at.path and at.say(302, {"location": s.api + "/files/back"})
    _ent, h = s.on(s.client())
    assert FILE == h.bytes() and 2 == len(s.took)
    bare(s.took[1])
    s.holds = lambda _n, at: at.say(302, {"location": s.far.replace("127.0.0.1", "0.0.0.0") + "/files/next"})
    refused(h.bytes, "binary_redirect_refused")


# A request that is sent goes on to its answer, as http.client has no way to give up on
# one, and the call ends there.
@READS.add("a call given up on ends, wherever it is")
def _(s):
    client, signal = s.client(), threading.Event()

    def comes(_n, at):
        threading.Timer(0.02, signal.set).start()
        return at.stall()

    def waits(_n, at):
        threading.Timer(0.02, signal.set).start()
        s.left.set()
        return at.say(202, {"retry-after": "15"})

    def asks(_n, _at):
        signal.set()
        s.left.set()
    for holds, hands in ((comes, None), (waits, None), *([(None, asks)] if s.asks() else [])):
        s.holds = s.hands = None
        _ent, h = s.on(client)
        s.clear()
        signal.clear()
        s.holds, s.hands = holds, hands
        refused(lambda: in_time(lambda: h.bytes(None, {"signal": signal})), "request_aborted")
        assert s.left.wait(5), "its connection is held"
        assert (1 if hands is None else 0) == len(s.took)


@READS.add("a call that a hook gives up on sends no request for the file", "again")
def _(s):
    signal = threading.Event()
    _ent, h = s.on(hooked(s.client(), lambda stage, _ctx: "PreResponse" == stage and signal.set()))
    refused(lambda: h.bytes(None, {"signal": signal}), "request_aborted")
    assert (1, 0) == s.counts()


@READS.add("a call is one run of the pipeline, done after its file")
def _(s):
    stages = []
    _ent, h = s.on(hooked(s.client(), lambda stage, _ctx: stages.append((stage, len(s.took)))))
    stages.clear()
    h.bytes()
    assert [("PrePoint", 0), ("PreSpec", 0), ("PreRequest", 0), ("PreResponse", 0), ("PreResult", 1),
            ("PreDone", 1)] == stages


@READS.add("a hook that shows its whole call shows nothing that the link states for itself", "again")
def _(s):
    shown, s.states = [], lambda _n: {"headers": {"X-Ref": "ref-k3Vt8QpL"}}
    _ent, h = s.on(hooked(s.client(), lambda stage, ctx:
                          shown.append((stage, json.dumps(ctx.utility.clean(ctx, ctx), default=str)))))
    shown.clear()
    assert FILE == h.bytes()
    assert (6, []) == (len(shown), [stage for stage, text in shown if "k3Vt8QpL" in text])


@READS.add("a wrapper that adds a header to each request fails every leg")
def _(s):
    client = s.client()
    _ent, h = s.on(client)

    def traced(fetch, ctx, url, fetchdef):
        fetchdef["headers"]["x-trace"] = "t1"
        return fetch(ctx, url, fetchdef)
    wrapped(client, traced)
    refused(h.bytes, "binary_link_refused")
    assert 0 == len(s.took)


# Answers the storage's first requests with these, each a refusal or a 202 to ask again.
def _refusing(*statuses):
    return lambda n, at: n <= len(statuses) and at.say(statuses[n - 1], {"retry-after": "0"})


# The bodies of the storage's answers as readers, each given beside an error where there is one.
def _bodies(s, client, beside=None):
    bodies = []

    def watched(fetch, ctx, url, fetchdef):
        answer, err = fetch(ctx, url, fetchdef)
        if answer is None or not url.startswith(s.far):
            return answer, err
        body = answer["body"]
        bodies.append(io.BytesIO(body.encode() if isinstance(body, str) else body.read()))
        return {**answer, "body": bodies[-1]}, beside
    wrapped(client, watched)
    return bodies


@READS.add("an answer that no file is read from is let go")
def _(s):
    client, s.holds = s.client(), _refusing(202, 403)
    _ent, h = s.on(client)
    bodies = _bodies(s, client)
    if s.asks():
        assert FILE == h.bytes()
    else:
        refused(h.bytes, "binary_link_expired")
    assert [True, True] == [body.closed for body in bodies[:2]]
    bodies = _bodies(s, client, Exception("lost"))
    _ent, h = s.on(client)
    refused(h.bytes)
    assert [True] == [body.closed for body in bodies]


@READS.add("an answer that comes once its call is given up on is let go")
def _(s):
    client, signal = s.client(), threading.Event()
    _ent, h = s.on(client)
    bodies = _bodies(s, client)

    def late(fetch, ctx, url, fetchdef):
        answer, err = fetch(ctx, url, fetchdef)
        if url.startswith(s.far):
            signal.set()
        return answer, err
    wrapped(client, late)
    refused(lambda: h.bytes(None, {"signal": signal}), "request_aborted")
    assert [True] == [body.closed for body in bodies]


@READS.add("an error shows no bytes of an answer, nor a place that it names")
def _(s):
    s.holds = lambda _n, at: at.say(500, {
        "content-type": "application/octet-stream", "location": s.far + "/files/other?sig=" + signature(7)},
        b"BYTES of a take")
    _ent, h = s.on(s.client())
    err = refused(h.bytes)
    assert 500 == err.status and "BYTES" not in quoted(err) and signature(7) not in quoted(err)


@READS.add("a save is held to the digest that its link states, over each part of the file", "fs", "resume",
           "digest")
def _(s):
    with linked(s.ref, {"digest": "link.digest"}) as by:
        path = os.path.join(by.dir, "own.bin")

        def held(save):
            if file is not FILE:
                refused(save, "binary_digest_mismatch")
                return
            save()
            assert FILE == _file(path)
            os.remove(path)
        for file in (FILE, FILE[1:]):
            by.clear()
            by.states, by.holds = lambda _n: {"digest": sha("sha-256", file)}, lambda n, at: 1 == n and at.cut()
            held(lambda: _save(by))
            assert 2 == len(by.took)

            # A part that an earlier call kept counts as well.
            by.holds = lambda _n, at: at.cut()
            token = refused(lambda: _save(by, {"attempts": 1}, {"keepPartial": True}), "binary_truncated").resume
            by.holds = None
            _ent, h = by.on(by.client())
            held(lambda: h.save(path, {"resume": token}))


@READS.add("a link asked for again goes under another key of the feature's own", "idempotency", "again")
def _(s):
    made, s.holds = [], _refusing(403)

    def key():
        made.append("key" + str(len(made) + 1))
        return made[-1]
    _ent, h = s.on(s.client(None, {"idempotency": {
        "active": True, "header": "X-Once", "methods": [s.ref["point"]["method"]], "keygen": key}}))
    assert FILE == h.bytes()
    assert ["key1", "key2"] == [req.headers.get("x-once") for req in s.asked]


@READS.add("an operation that goes without a key is asked again without one", "again")
def _(s):
    s.holds = _refusing(403)
    _ent, h = s.on(s.client())
    assert FILE == h.bytes()
    first, again = [sorted(req.headers) for req in s.asked]
    assert first == again


@READS.add("an answer that is a list hands out the link of its first record", "again")
def _(s):
    client, many = s.client(), [1]
    utility = client.get_root_ctx().utility
    transform = utility.transform_response

    def listed(ctx):
        ctx.result.resdata = [transform(ctx)] * many[0]
        return ctx.result.resdata
    utility.transform_response = listed
    _ent, h = s.on(client)
    assert FILE == h.bytes()
    many[0] = 0
    refused(h.bytes, "binary_link_missing")


@READS.add("an action is asked for its link, whatever its entity holds", "again")
def _(s):
    with linked(s.ref, {}) as by:
        ent, h = by.on(by.client())
        url = by.far + "/files/take?sig=" + signature(9)
        ent.data_set({**(ent.data_get() or {}), "link": {"href": url, "until": "2999-01-01T00:00:00Z"}})
        assert FILE == h.bytes()
        assert "load" == s.ref["kind"] or 1 == len(by.asked)


@READS.add("each header that a link needs can have a place of its own in the answer")
def _(s):
    with linked(s.ref, {"headers": {"X-Way": "link.method"}}) as by:
        by.states = lambda _n: {"method": "GET"}
        _ent, h = by.on(by.client())
        assert FILE == h.bytes() and "GET" == by.took[0].headers.get("x-way")


@READS.add("a link is found in the answer to each request, in a header too", "again")
def _(s):
    with linked(s.ref, {"url": "header:x-link"}) as by:
        by.holds = _refusing(403)
        _ent, h = by.on(by.client())
        assert FILE == h.bytes() and "1,2" == by.sigs()


@READS.add("a link relative to its answer is at the place that a redirect led its request to", "again")
def _(s):
    def hands(_n, at):
        moved = at.path.startswith("/moved/")
        if "/take" in at.path:
            return at.say(200, None, FILE) if moved else at.say(404)
        return not moved and at.say(307, {"location": "/moved" + at.path})
    s.hands, s.states = hands, lambda n: {"url": "take?sig=" + signature(n)}
    _ent, h = s.on(s.client())
    assert FILE == h.bytes()


@READS.add("at the API what a link states is in place of the client's own, and no hosts hold it")
def _(s):
    s.states = lambda n: {"url": s.api + "/files/take?sig=" + signature(n), "headers": {"X-Canary": "mine"}}
    _ent, h = s.on(s.client({"hosts": ["files.example.test"]}))
    assert FILE == h.bytes()
    sent = s.took[0]
    assert ("mine", "sid=" + CANARY) == (sent.headers["x-canary"], sent.headers["cookie"])
    assert 1 == sent.names.count("x-canary")


@READS.add("a link's own credential is sent as it states it, and its refusal refreshes no token", "secrets")
def _(s):
    if not AUTH:
        pytest.skip("this SDK declares no credential")
    own = keyed(filled(translated({
        **credentialed(), "base": s.api, "path": {"prefix": "", "suffix": ""},
        "feature": {"binary": {"active": True}, "retry": {"active": False}, "secrets": {"active": True, "exchange": {
            "active": True, "refresh": "cred-w8Vz4Cs6", "url": s.api + "/token", "statuses": [401, 403]}}}})))
    if own is None:
        pytest.skip(UNKEYED)
    client, secrets = ProjectNameSDK(own), (BASIC, *SECRETS[:2])
    # Where the client's own credential goes, a link's can as well.
    client.direct({"path": "/files/take"})
    sent, refreshed = s.took[0], []

    def theirs(text):
        return functools.reduce(lambda at, secret: at.replace(secret, "cred-x9Kd2Lm5"), secrets, text)
    url, headers = theirs(sent.url), {name: theirs(value) for name, value in sent.headers.items()
                                      if theirs(value) != value}
    assert url != sent.url or headers

    def hands(_n, at):
        if "/token" == at.path:
            refreshed.append(at.path)
            return at.say(200, None, {"access_token": "cred-y1Le3Mn6"})
    s.states, s.hands = lambda _n: {"url": s.api + url, "headers": headers}, hands
    s.holds = lambda _n, at: at.say(401)
    _ent, h = s.on(client)
    s.clear()
    refused(h.bytes, "binary_link_expired")
    assert ([], 1 + s.asks()) == (refreshed, len(s.took))
    for req in s.took:
        assert url == req.url and headers == {name: req.headers.get(name) for name in headers}
        assert not any(secret in json.dumps(req.headers) for secret in secrets)


@READS.add("a wrapper that builds each request anew leaves the file's outside the deadline", "timeout")
def _(s):
    def anew(fetch, ctx, url, fetchdef):
        return fetch(ctx, url, {name: value for name, value in fetchdef.items() if "transfer" != name})
    client = wrapped(s.client(None, {"timeout": {"active": True, "ms": 300}}), anew)
    s.holds = lambda _n, _at: time.sleep(0.6)
    for at in (s.far, s.api):
        s.states = lambda n: {"url": at + "/files/take?sig=" + signature(n)}
        _ent, h = s.on(client)
        assert FILE == h.bytes(), at


@READS.add("calls of one client at once take a link each")
def _(s):
    client = s.client()
    handles = [s.on(client)[1] for _ in range(8)]
    with ThreadPoolExecutor(8) as pool:
        assert all(FILE == got for got in pool.map(lambda h: h.bytes(), handles))
    assert 8 == len({req.sig for req in s.took})


@READS.add("what a wrapper of the program's own sends once its call is over is as bare")
def _(s):
    client, release, late = s.client(), threading.Event(), []

    def later(fetch, ctx, url, fetchdef):
        if not url.startswith(s.far):
            return fetch(ctx, url, fetchdef)

        def run():
            release.wait(5)
            fetch(ctx, url, fetchdef)
        late.append(threading.Thread(target=run))
        late[0].start()
        return None, Exception("given up")
    _ent, h = s.on(wrapped(client, later))
    refused(h.bytes)
    release.set()
    late[0].join(10)
    assert 1 == len(s.took)
    bare(s.took[0])


@READS.add("of an operation's endpoints, the one that states the link is asked", "again")
def _(s):
    point = s.ref["point"]
    with routed(s.ref, [dict(point, links=None), point]):
        _ent, h = s.on(s.client())
        assert FILE == h.bytes()


@READS.add("a proxy is sent its own header with a request at a link, and nothing else", "proxy")
def _(s):
    with serving(s, False) as hop:
        _ent, h = s.on(s.client(None, {"proxy": {
            "active": True, "url": hop.replace("//", "//puser:pw-e2Hc7Dv5@")}}))
        assert FILE == h.bytes()
    bare(s.took[0], "proxy-authorization")
    assert s.took[0].headers["proxy-authorization"]


@READS.add("in test mode a file cut short goes on by its link", "fs", "resume")
def _(s):
    path = os.path.join(s.dir, "own.bin")
    _ent, h = s.on(s.offline({"body": {"cut": {"after": 1000}}}))
    h.save(path)
    assert FILE == _file(path)


@READS.add("in test mode the slot is read by a link to no real host, signed for it alone")
def _(s):
    client = s.offline()
    _ent, h = s.on(client)
    assert FILE == h.bytes()
    link = h.link("read")
    url = link["url"]
    assert ".invalid/" in url and "GET" == link["method"] and link["expires"]
    assert FILE == client.binary.link(url).bytes()
    for other in (url.replace("/p1/", "/p2/"), url.replace("expires=", "expires=9")):
        assert 403 == refused(client.binary.link(other).bytes, "binary_link_expired").status
    assert (0, 0) == s.counts()


@READS.add("in test mode a plain call answers the link as data, its end as the model names it", "again")
def _(s):
    now = time.time()
    forms = {"link.expires_in": lambda end: 0 < end <= 86400,
             "link.until": lambda end: now < datetime.fromisoformat(end.replace("Z", "+00:00")).timestamp()}
    for field in CONFIG["entity"][s.ref["entity"]]["fields"]:
        if field["type"] in ("`$INTEGER`", "`$NUMBER`"):
            forms[field["name"]] = lambda end: now < end < now + 86400
    for path, fits in forms.items():
        with linked(s.ref, {"url": "header:x-link", "expires": path}) as by:
            client = by.offline()
            got = getattr(getattr(client, s.ref["accessor"])(), s.ref["op"])({**call_args(s.ref["point"]), "id": "p1"})
            record = (got[0] if isinstance(got, list) else got).data_get()
            end = functools.reduce(lambda held, name: held[name], path.split("."), record)
            assert fits(end), (path, end)
            assert FILE == by.on(client)[1].bytes()


@READS.add("in test mode a link ends as a real one does", "again")
def _(s):
    client = s.offline()
    _ent, h = s.on(client)
    by, now = client.binary.link(h.link("read")["url"]), time.time
    assert FILE == by.bytes()
    with pytest.MonkeyPatch.context() as clock:
        clock.setattr(time, "time", lambda: now() + 86400)
        assert 403 == refused(by.bytes, "binary_link_expired").status
        assert FILE == h.bytes()


@WRITES.add("each thing that holds a file is sent as it is, with its length")
def _(s):
    client = s.client()
    ent, h = s.on(client)
    for name, make, _again, sized in sources(s, FILE):
        assert ent is h.put(make(client)), name
        req, info = s.took[-1], h.info()
        assert ("PUT", SIZE if sized else None) == (req.method, req.length) and FILE == req.body, name
        bare(req, *SENT)
        assert (SIZE, ETAG, 200) == (info["size"], info["etag"], info["status"]), name
    for source, held in (("héllo", "héllo".encode()), ("", b""),
                         *([(client.binary.stream(Let(), {"size": 0}), b"")] if has("stream") else [])):
        h.put(source)
        assert (held, len(held)) == (s.took[-1].body, s.took[-1].length)


@WRITES.add("the answer to each request is let go")
def _(s):
    client, s.holds = s.client(), _refusing(403)
    _ent, h = s.on(client)
    bodies = _bodies(s, client)
    if s.asks():
        h.put(FILE)
    else:
        refused(lambda: h.put(FILE), "binary_link_expired")
    assert [True] * (1 + s.asks()) == [body.closed for body in bodies]


@WRITES.add("the requests transport sends the same, and adds its own headers alone", "requests")
def _(s):
    from projectname_sdk.utility.requests_fetch import requests_fetch
    client = s.client(system={"fetch": requests_fetch})
    _ent, h = s.on(client)
    for name, make, _again, sized in sources(s, FILE):
        h.put(make(client))
        assert (SIZE if sized else None) == s.took[-1].length and FILE == s.took[-1].body, name
        bare(s.took[-1], "accept", "connection", "user-agent", *SENT)


@WRITES.add("a file of 64 MB is sent in constant memory")
def _(s):
    got = []

    def holds(_n, at):
        got.append(digest_of(at.pieces()))
        at.req.body = b""
        return at.say(200)
    client, s.holds = s.client(), holds
    _ent, h = s.on(client)
    for source in [*huge_sources(s, client), *([client.binary.stream(Huge())] if has("stream") else [])]:
        assert held_by(lambda: h.put(source)) < LITTLE
        assert huge_digest() == got.pop()


@WRITES.add("what is no file, or cannot be sent, is refused before a link is asked for")
def _(s):
    client = s.client()
    _ent, h = s.on(client)
    for source in (None, 7, {}, [b"take"]):
        refused(lambda: h.put(source), "binary_source_refused")
    refused(lambda: h.put(FILE, {"digest": "sha-256"}), "binary_link_refused")
    if has("stream"):
        spent = client.binary.stream(Let(FILE))
        spent.open(client.get_root_ctx())
        refused(lambda: h.put(spent), "binary_source_spent")
    assert (0, 0) == s.counts()


@WRITES.add("a link that is refused is asked for again, with what can be sent again")
def _(s):
    client, s.holds = s.client(), lambda n, at: 1 == n and at.say(403)
    for name, make, again, _sized in sources(s, FILE):
        _ent, h = s.on(client)
        s.clear()
        seen = []

        def put():
            h.put(make(client), None, {"progress": seen.append})
        if not again or not s.asks():
            assert (403, 1) == (refused(put, "binary_link_expired").status, len(s.took)), name
            continue
        put()
        assert "1,2" == s.sigs() and all(FILE == req.body for req in s.took), name
        assert (2, SIZE, "write") == (seen[-1]["attempt"], seen[-1]["count"], seen[-1]["direction"]), name


@WRITES.add("a source that fails, or is not as long as it says, ends the call by its own error", "stream")
def _(s):
    client = s.client()
    _ent, h = s.on(client)
    for why, size, *pieces in (("failed while it was sent", None, FILE[:9], OSError("/local/x")),
                               ("gave 70000 of the 70009", SIZE + 9, FILE),
                               ("gave more than the 70000", SIZE, FILE, b"more"),
                               ("gave more than the 0", 0, b"more"),
                               ("failed while it was sent", 0, OSError("/local/x"))):
        stream = Let(*pieces)
        source = client.binary.stream(stream, None if size is None else {"size": size})
        err = refused(lambda: h.put(source), "binary_source_refused")
        assert why in str(err) and -1 == err.status and "/local" not in quoted(err), why
    assert 0 not in [req.length for req in s.took], "a file of no bytes is sent"


@WRITES.add("a stream that is not read to its end is let go at each end of its call", "stream")
def _(s):
    signal = threading.Event()

    def given_up(_n, at):
        next(at.pieces())
        signal.set()
        return at.lose()
    for code, over in (("binary_link_refused", {"states": lambda _n: {"method": "GET"}}),
                       ("", {"holds": lambda _n, at: at.lose()}), ("request_aborted", {"holds": given_up}),
                       *([("request_status", {"hands": lambda _n, at: at.say(500)})] if s.asks() else [])):
        s.states, s.hands, s.holds = over.get("states"), None, over.get("holds")
        client, stream = s.client(), Let(*[bytes(1 << 20)] * 64)
        _ent, h = s.on(client)
        s.hands = over.get("hands")
        signal.clear()
        refused(lambda: in_time(lambda: h.put(client.binary.stream(stream), None, {"signal": signal})), code)
        settle(lambda: stream.released)
        assert 1 == stream.released, code


@WRITES.add("a far end that does not answer, and an answer that is lost, have no status")
def _(s):
    client = s.client({"connect": 200, "idle": 200})
    for name, make, _again, _sized in sources(s, FILE):
        for holds in (lambda _n, at: [at.read()] and at.wait(), lambda _n, at: [at.read()] and at.lose()):
            _ent, h = s.on(client)
            s.clear()
            s.holds = holds
            err = refused(lambda: h.put(make(client)))
            assert (-1, 1) == (err.status, len(s.took)), name


@WRITES.add("a file's request is tried again only where that stores it once", "retry")
def _(s):
    client = s.client(None, {"retry": {"active": True, "delay": {"min": 1, "max": 2}}})
    s.holds = lambda n, at: 1 == n and at.say(503)
    for method in ("PUT", "POST", "PATCH"):
        s.states = lambda _n: {"method": method}
        for name, make, again, _sized in sources(s, FILE):
            _ent, h = s.on(client)
            s.clear()
            if "PUT" == method and again:
                h.put(make(client))
            else:
                refused(lambda: h.put(make(client)))
            assert (2 if "PUT" == method and again else 1) == len(s.took), (method, name)
            assert FILE == s.took[-1].body


@WRITES.add("a redirect is followed with the file at the link's own origin, and no other way")
def _(s):
    client = s.client()
    for status, to, method, followed in ((307, "/files/next", "PUT", True), (308, "/files/next", "POST", True),
                                         (302, "/files/next", "POST", False), (301, "/files/next", "POST", False),
                                         (307, s.api + "/files/back", "PUT", False)):
        s.states = lambda _n: {"method": method}
        s.holds = lambda n, at: 1 == n and at.say(status, {"location": to})
        _ent, h = s.on(client)
        s.clear()
        if not followed:
            refused(lambda: h.put(FILE), "binary_redirect_refused")
            assert 1 == len(s.took), status
            continue
        h.put(FILE)
        assert [(method, True)] * 2 == [(req.method, FILE == req.body) for req in s.took], status
        bare(s.took[1], *SENT)


def _form_in(req):
    mark = b"--" + req.headers["content-type"].partition("boundary=")[2].strip('"').encode()
    parts = [part.partition(b"\r\n\r\n") for part in req.body.split(mark)[1:-1]]
    return [(re.search(rb' name="([^"]*)"', head).group(1).decode(), body[:-2]) for head, _gap, body in parts]


@WRITES.add("a link that states form fields takes the file after them, in a form", "form")
def _(s):
    client, s.states = s.client(), lambda _n: {"fields": {"key": "take/1", "policy": "cG9saWN5", "size": 7}}
    for name, make, _again, sized in sources(s, FILE):
        seen = []
        _ent, h = s.on(client)
        h.put(make(client), None, {"progress": seen.append})
        req = s.took[-1]
        bare(req, *SENT)
        assert ("POST", len(req.body) if sized else None) == (req.method, req.length), name
        assert [("key", b"take/1"), ("policy", b"cG9saWN5"), ("size", b"7"), ("file", FILE)] == _form_in(req), name
        assert SIZE == seen[-1]["count"] == h.info()["size"], name


@WRITES.add("a call given up on ends, as its file goes and as its source stalls")
def _(s):
    client, signal, on = s.client({"idle": 300}), threading.Event(), threading.Event()
    s.holds = lambda _n, _at: signal.set()
    _ent, h = s.on(client)
    refused(lambda: in_time(lambda: h.put(FILE, None, {"signal": signal})), "request_aborted")

    def stalls():
        signal.set()
        on.wait(10)
        return b""
    s.holds, begun = None, []
    hooked(client, lambda stage, _ctx: "PrePoint" == stage and begun.append(stage))
    for make in (lambda given: given, *([client.binary.stream] if has("stream") else [])):
        signal.clear()
        stream = Let(FILE[:9], stalls)
        _ent, h = s.on(client)
        begun.clear()
        refused(lambda: in_time(lambda: h.put(make(stream), None, {"signal": signal})), "request_aborted")
        assert 1 == len(begun), "a call that is no run of the pipeline"
    on.set()


@WRITES.add("the operation that ends a write is a call of its own, once the file is there", "end")
def _(s):
    stages, signal = [], threading.Event()
    client = hooked(s.client(), lambda stage, _ctx: stage in ("PrePoint", "PreDone") and
                    stages.append((stage, len(s.took))))
    ent, h = s.on(client)
    stages.clear()
    explain = {}
    assert ent is h.put(FILE, None, {"headers": {"x-call": "c1"}, "explain": explain})
    assert [("PrePoint", 0), ("PreDone", 1), ("PrePoint", 1), ("PreDone", 1)] == stages
    assert "c1" == s.asked[-1].headers["x-call"] and not explain["fetchdef"]["url"].endswith(s.asked[-1].url)

    # Given up on as it is asked for, the file is there and the call is not done.
    _ent, h = s.on(client)
    s.clear()

    def hands(n, _at):
        if n > s.asks():
            signal.set()
    s.hands = hands
    refused(lambda: in_time(lambda: h.put(FILE, None, {"signal": signal})), "request_aborted")
    assert 1 == len(s.took)


# What the mock has in the slot.
def _in_slot(client, ref):
    mock = next(one for one in client.features if "test" == one.name)
    return mock.slots()[ref["entity"]]["p1"][ref["slot"] or "$body"]


@WRITES.add("in test mode what is put at a link is kept, and is none to read by")
def _(s):
    client = s.offline()
    _ent, h = s.on(client)
    h.put(Let(b"another ", b"take"))
    assert 12 == _in_slot(client, s.ref)["size"]
    by = client.binary.link(h.link("write")["url"])
    assert by is by.put("one more")
    assert 8 == _in_slot(client, s.ref)["size"]
    refused(by.bytes, "binary_link_expired")


@WRITES.add("in test mode a file in a form is kept without the form", "form")
def _(s):
    client = s.offline()
    _ent, h = s.on(client)
    link = h.link("write")
    assert "POST" == link["method"] and link["fields"]["key"]
    h.put(client.binary.bytes("another take", {"type": "audio/x-take"}))
    held = _in_slot(client, s.ref)
    assert (12, "audio/x-take") == (held["size"], held["type"])
    by = client.binary.link(link["url"], {"headers": {"content-type": "multipart/form-data; boundary=x"}})
    assert 400 == refused(lambda: by.put("--x--")).status


# Every slot by the links that the model itself states.
def _by_the_model(s):
    fact = s.facts[0]
    _ent, h = s.on(s.client())
    stated = [name.lower() for held in (fact.get("headers"), (fact.get("send") or {}).get("headers"))
              if isinstance(held, dict) for name in held]
    if "read" == s.ref["way"]:
        assert FILE == h.bytes()
    else:
        h.put(FILE)
        assert FILE in s.took[0].body
    assert (s.asks() + (s.ref["complete"] is not None), 1) == s.counts()
    bare(s.took[0], *SENT, *stated)


# A file that states no type has the one that the slot's own operation declares, by the
# link as well.
def _own_type(s):
    ref = s.ref
    point = next(point for point in points(CONFIG["entity"][ref["entity"]]["op"], direct_ops(ref)[0])
                 if ref["slot"] == (action(point) or ""))
    media = point["body"].get("media") or "*"
    ent, h = s.on(s.client())
    link = {"op": ref["op"], "action": action(ref["point"]) or ""}
    type(h)(ent, {ref["slot"]: {"action": ref["slot"], "write": direct_ops(ref)[0], "max": 1,
                                "link": {"write": link}}}, ref["slot"]).put(FILE)
    assert ("audio/other" if "*" in media else media) == s.took[0].headers["content-type"]


# The operation that a write goes by: the slot's own up to its limit, if it has one.
def _by_limit(s):
    ref, client = s.ref, s.client()
    slot = {"action": ref["slot"], "write": direct_ops(ref)[0],
            "link": {"write": {"op": ref["op"], "action": action(ref["point"]) or "", "session": ["tus"]}}}
    for most, source, by_link in ((None, FILE, False), (SIZE, FILE, False), (SIZE - 1, FILE, True),
                                  (SIZE, Let(FILE), False), (SIZE - 1, Let(FILE), True)):
        ent, h = s.on(client)
        s.clear()
        h = type(h)(ent, {ref["slot"]: {**slot, **({} if most is None else {"max": most})}}, ref["slot"])
        h.put(source, {"size": SIZE})
        assert by_link == (FILE not in (s.asked[0].body or b"")), (most, source)
    h = type(h)(ent, {}, "none")
    for move in (h.bytes, lambda: h.put(FILE, {"resume": {}}), lambda: h.link("write")):
        refused(move, "binary_slot_unknown")


# With a link that no operation of the API handed out.
@OWN.add("each way of reading gives the file, and a printed link shows nothing")
def _(s):
    by = s.client().binary.link(s.url, {"headers": {"X-Ref": "r1"}})
    assert (None, None) == (by.info(), by.token())
    got = list(_by_each(by, s.dir))
    assert all(FILE == one for one in got) and (0, len(got)) == s.counts()
    for req in s.took:
        bare(req, "x-ref")
    for printed in (str(by), repr(by), json.dumps(by, default=vars if hasattr(by, "__dict__") else type(by).to_json)):
        assert signature("") not in printed and "127.0.0.1" not in printed
    assert (SIZE, "take.bin") == (by.info()["size"], by.info()["name"])


@OWN.add("each thing that holds a file is sent as the link says, and it answers the link")
def _(s):
    client = s.client()
    for name, make, _again, sized in sources(s, FILE):
        by = client.binary.link(s.url, {"method": "post", "type": "audio/wav"})
        assert by is by.put(make(client)), name
        req = s.took[-1]
        assert ("POST", SIZE if sized else None) == (req.method, req.length) and FILE == req.body, name
        assert ("audio/x-take" if "typed bytes" == name else "audio/wav") == req.headers["content-type"], name
        bare(req, *SENT)
        assert (SIZE, ETAG) == (by.info()["size"], by.info()["etag"]), name


@OWN.add("its end is a time, or counts from when the link was made")
def _(s):
    client, now = s.client(), datetime.now(timezone.utc)
    for end in (3600, now + timedelta(hours=1), now - timedelta(hours=1)):
        by = client.binary.link(s.url, {"expires": end})
        if end == now - timedelta(hours=1):
            refused(by.bytes, "binary_link_expired")
        else:
            assert FILE == by.bytes(), end
    assert 2 == len(s.took)


@OWN.add("its URL is the one that a browser reads in the same text")
def _(s):
    by = s.offline().binary
    for text, url in (("HTTPS://Files.example.test:443/a b/\u00e9\\take?sig='\"\u00e9",
                       "https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9"),
                      ("https://files.example.test?sig=1", "https://files.example.test/?sig=1")):
        by.link(text).put(b"take")
        assert b"take" == by.link(url).bytes(), text
    assert 404 == refused(by.link("https://files.example.test:80/?sig=1").bytes).status


@OWN.add("what the client allows holds it as it holds direct()")
def _(s):
    for allow in ({"op": ["load"]}, {"method": ["PUT"]}):
        client = s.client(allow=allow)
        raw = client.direct({"path": "/thing"})["err"]
        err = refused(client.binary.link(s.url).bytes)
        assert (getattr(raw, "code", None) or None) == (getattr(err, "code", None) or None)
        assert "op" not in allow or str(raw) == str(err)
    assert (0, 0) == s.counts()


@OWN.add("at the API it carries what direct() sends, a provider's credential among it", "secrets")
def _(s):
    if not AUTH:
        pytest.skip("this SDK declares no credential")
    found = {"lookup": lambda _name: SECRETS[0], "describe": lambda: "the case"}
    client = s.client(None, {"secrets": {"active": True, "providers": [found]}}, auth={"active": True})
    client.direct({"path": "/files/take"})
    assert FILE == client.binary.link(s.api + "/files/take").bytes()
    # A signature is of its one request.
    signer = str((((CONFIG.get("schemes") or [{}])[0] or {}).get("hmac") or {}).get("header")).lower()
    raw, own = [(req.url, {name: signer == name or value for name, value in req.headers.items()
                           if name not in ("accept", "accept-encoding")}) for req in s.took]
    assert raw == own


@OWN.add("its first refusal is final, and its error shows none of it")
def _(s):
    s.holds = lambda _n, at: at.say(403, {"content-type": "text/plain"}, ("gone: " + at.path).encode())
    client = s.client()
    shown = quoted(refused(client.binary.link(s.url).bytes, "binary_link_expired"))
    assert 1 == len(s.took) and "gone: " in shown and signature(1) not in shown + kept(client)


@OWN.add("in test mode what is put at a URL is read there, and is in no slot")
def _(s):
    client, url = s.offline(), "https://files.example.test/take?sig=" + signature(1)
    assert 404 == refused(client.binary.link(url).bytes).status
    client.binary.link(url).put(FILE)
    assert FILE == client.binary.link(url).bytes() and (0, 0) == s.counts()
    assert url not in json.dumps(next(one for one in client.features if "test" == one.name).slots())


@OWN.add("a kept part's token names the link, and goes on by one signed anew", "fs", "resume")
def _(s):
    client, path, s.holds = s.client({"attempts": 1}), os.path.join(s.dir, "own.bin"), lambda _n, at: at.cut()
    by = client.binary.link(s.url)
    err = refused(lambda: by.save(path, {"keepPartial": True}), "binary_truncated")
    token = json.loads(json.dumps(by.token()))
    assert s.url == token["url"] and signature(1) not in quoted(err)
    # A token is kept for later, so its URL is a secret from then on.
    assert signature(1) not in client.get_utility().clean(client.get_root_ctx(), s.url)
    client, s.holds = s.client(), None
    s.clear()
    refused(lambda: client.binary.link(s.url.replace("take", "other")).save(path, {"resume": token}),
            "binary_resume_invalid")
    client.binary.link(s.url.replace(signature(1), signature(2))).save(path, {"resume": token})
    assert FILE == _file(path) and ["bytes=1000-69999"] == [req.headers["range"] for req in s.took]


@OWN.add("the token that its error carries names it masked, and goes on in another client", "fs", "resume")
def _(s):
    path, s.holds = os.path.join(s.dir, "own.bin"), lambda _n, at: at.cut()
    err = refused(lambda: s.client({"attempts": 1}).binary.link(s.url).save(path, {"keepPartial": True}),
                  "binary_truncated")
    token = json.loads(json.dumps(err.resume))
    assert token["url"] and signature(1) not in token["url"]
    s.holds = None
    s.clear()
    s.client().binary.link(s.url).save(path, {"resume": token})
    assert FILE == _file(path) and ["bytes=1000-69999"] == [req.headers["range"] for req in s.took]


SLOTS = link_slots()
RAN = {"indirect": {"ran": 0, "failed": 0}, "link": {"ran": 0, "failed": 0}}
WITHOUT = None if has("indirect") else "this SDK does not have the indirect plugin active"
UNLINKED = WITHOUT or (None if SLOTS else "this SDK declares no slot that a link moves")


# The first slot of each kind takes every case, and each other the link of its own model.
def _cases():
    ran = set()
    for ref in [] if UNLINKED else SLOTS:
        if direct_ops(ref):
            if "write" == ref["way"]:
                yield ref, "a file without a type has its own operation's", {"media": "audio/other"}, _own_type
                yield ref, "its own operation takes a file up to the slot's limit", {}, _by_limit
            continue
        yield ref, "its file goes by the link that the model states", None, _by_the_model
        if (ref["way"], ref["kind"]) in ran:
            continue
        ran.add((ref["way"], ref["kind"]))
        for name, needs, run in (READS if "read" == ref["way"] else WRITES).of(ref):
            yield ref, name, {**({"fields": "link.fields"} if "form" in needs else {}),
                              **({"complete": ref["complete"]} if "end" in needs else {})}, run


CASES = list(_cases())
OWN_CASES = [] if WITHOUT else OWN.of(None)

lacking("indirect", UNLINKED)
lacking("link", WITHOUT)


@pytest.fixture(scope="module", autouse=True)
def _lines():
    yield
    for block, why in (("indirect", UNLINKED), ("link", WITHOUT)):
        if not why:
            say("binary: " + block + " ran " + str(RAN[block]["ran"]) + " case(s), " +
                str(RAN[block]["failed"]) + " failed")


@pytest.mark.parametrize("ref,name,more,run", CASES, ids=[called(ref, name) for ref, name, _more, _run in CASES])
def test_indirect(ref, name, more, run):
    with linked(ref, more) as world:
        counted(RAN["indirect"], run, world)


@pytest.mark.parametrize("name,needs,run", OWN_CASES, ids=[name for name, _needs, _run in OWN_CASES])
def test_link(name, needs, run):
    with linked(None) as world:
        world.url = world.far + "/files/take?sig=" + signature(1)
        counted(RAN["link"], run, world)


# The methods of a slot that a link moves, where this SDK cannot use one.
@pytest.mark.parametrize("opts", [{"active": False}, *([{"active": True}] if WITHOUT else [])])
def test_a_link_that_this_sdk_cannot_use(opts, tmp_path):
    url = "http://localhost:1/files/take"

    def fetch(_url, _fetchdef):
        text = json.dumps({"id": "p1", "url": url})
        return {"status": 200, "statusText": "OK", "headers": {"content-type": "application/json"},
                "json": lambda: json.loads(text), "body": text}, None
    client = client_of("http://api.test", None, {"system": {"fetch": fetch}}, {"binary": opts})

    def lacks(move):
        assert "indirect plugin" in str(refused(move, "binary_feature_inactive"))
    for ref in SLOTS:
        ent = getattr(client, ref["accessor"])()
        arm(ent, ref)
        h = ent.binary(ref["slot"]) if ref["slot"] else ent.binary()
        lacks(lambda: h.link(ref["way"]))
        if not direct_ops(ref) and "write" == ref["way"]:
            lacks(lambda: h.put(FILE))
        elif not direct_ops(ref):
            for move in (h.bytes, h.stream, h.open, lambda: h.pipe(io.BytesIO()), lambda: h.save(str(tmp_path / "x")),
                         lambda: h.save_into(str(tmp_path))):
                lacks(move)
        # The operation that hands the link out is one as any other.
        got = getattr(getattr(client, ref["accessor"])(), ref["op"])(call_args(ref["point"]))
        assert "list" == ref["op"] or url in json.dumps(got.data_get(), default=str), label(ref)
    lacks(lambda: client.binary.link(url))
