# ProjectName SDK: a file that an entity sends in numbered parts, beyond its shared cases
#
# What data cannot say: streams and files on a disk, real sockets, a call that is given up
# on, uploads at once, memory, and what a program runs by hand in test mode. Every upload
# of this SDK goes to a listener that is the API, and to one that is the storage its links
# lead to.

import base64
import hashlib
import json
import os
import re
import shutil
import tempfile
import threading
import time
from collections import namedtuple
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from copy import deepcopy
from types import FunctionType, MethodType, ModuleType
from urllib.parse import parse_qs, unquote, urlsplit

import pytest

from projectname_sdk import ProjectNameSDK

from test.feature.binary.binary_support import (
    Let, call_args, client_of, credentialed, declared, featured, has, in_time, lacking, recorded, refused, say,
    signature,
)
from test.feature.binary.link_support import (
    HUGE, bare, counted, held_by, hooked, huge_digest, huge_sources, serving, sources, wrapped,
)
from test.feature.binary.parts_uploads import (
    ACCESSOR, HASHES, ROLES, arguments_for, facts_of, inside, key_of, kind_of, opening_of, points_of, record_of,
    stating, texts_of, value_of,
)
from test.runner import at_path, place


PART = 1000
SIZE = 2600
# No run of these bytes comes twice, so a part says itself where it stands.
TAPE = b"".join(hashlib.sha256(b"block %d" % i).digest() for i in range(90))[:SIZE]
SUMS = ("md5", "sha1", "sha256", "sha512")

ONCE = {"session": {"attempts": 1}}
# The size of the parts alone is the case's, so the one that the record states is its own.
SIZE_IN = {"size": {"part": PART, "total": "bytes"}}

UPLOADS = [entity for entity in sorted(ACCESSOR) if "parts" == facts_of(entity).get("dialect")]

# A part that the API has: where it stands, what came, and what the completion is to list.
Piece = namedtuple("Piece", "offset size data entry")

CASES = []


# A case runs on each upload that has what it needs: a plugin, a feature, or what `kind_of`
# says of one. `file` is the length of its file, and that of its parts.
def _case(name, *needs, of=("raw", "form", "link"), file=(SIZE, PART), more=None):
    def wrap(run):
        kase = {"file": dict(zip(("size", "part"), file)), **(more or {})}
        CASES.append((name, needs, of, kase, run))
        return run
    return wrap


def _digest(data):
    return base64.b64encode(hashlib.sha256(data).digest()).decode()


# What the braces of a hash stand for, in both of its forms.
def _hashes(sums):
    return {**{name: base64.b64encode(one.digest()).decode() for name, one in sums.items()},
            **{name + ":hex": one.hexdigest() for name, one in sums.items()}}


def _wire(arg):
    return arg.get("orig") or arg["name"]


# An upload that the API has open, with the digest of all that came for it.
class _Upload:
    def __init__(self, id, record):
        self.id, self.record, self.pieces, self.sum, self.gone = id, record, [], hashlib.sha256(), False

    # The last version of each part, in the order of the file.
    def held(self):
        last = {piece.offset: piece for piece in self.pieces}
        return [last[offset] for offset in sorted(last)]


# The ends of an answer to a request that was taken: none, one that comes too late, and one
# that breaks off.
def _lost(at, _headers, _body):
    at.lose()


def _late(at, _headers, _body):
    at.wait()


def _cut(at, headers, body):
    at.begin(200, {**headers, "content-length": len(body) + 10})
    at.wfile.write(body)
    at.lose()


# One upload of the SDK, as the model states it, and the listeners that take it.
class _World:
    def __init__(self, entity, kase):
        self.entity, self.kase, self.opening = entity, kase, opening_of(entity, kase)
        self.size, self.part = kase["file"]["size"], kase["file"]["part"]
        self.api = self.far = self.dir = ""
        self.uploads, self.links, self.parts = [], {}, 0
        # What each part's record has beside its own, and an upload's in the answer to a kind.
        self.more, self.tells = {}, {}
        self.wrong, self.fault = [], None
        self.lock, self.left = threading.Lock(), threading.Event()
        self.clear()

    # Forgets the requests so far, and what the case says to them.
    def clear(self):
        with self.lock:
            self.asked, self.took, self.names, self.says = [], [], [], None

    @property
    def facts(self):
        return facts_of(self.entity)

    @property
    def kind(self):
        return kind_of(self.entity)

    # A client with its credential, but where a signer would refuse the parts: a form has no
    # hash of its bytes, nor has a body that is read as it goes.
    def client(self, binary=None, feature=None, **sdkopts):
        unsigned = HASHES and ("form" == self.kind["bytes"] or "limit" in sdkopts)
        return client_of(self.api, binary, sdkopts if unsigned else credentialed(sdkopts),
                         {"retry": {"active": False}, **(feature or {})})

    # The entities beside its own that the file goes to, or is completed into.
    def beside(self):
        found = [(self.facts.get(role) or {}).get("entity") for role in ("complete", "slot")]
        return [name for name in found if name is not None]

    # What names the record of each that an upload is for.
    def naming(self, id):
        return {name + "_id": id for name in self.beside()}

    # A client in test mode, with records for a file to go to.
    def offline(self, *ids, **binary):
        return ProjectNameSDK.test({"entity": {name: {id: {} for id in ids} for name in self.beside()}}, at_path(
            {"feature": {"binary": {"active": True, **binary}, "retry": {"active": False}}}))

    def fresh(self, client):
        return getattr(client, ACCESSOR[self.entity])()

    # An entity whose upload is open, with the requests before it forgotten.
    def opened(self, client, more=None):
        ent = self.fresh(client)
        ent.create({**self.opening, **(more or {})})
        self.clear()
        return ent

    # Another entity that loads the last upload, by what the endpoint takes.
    def loaded(self, client):
        ent, names = self.fresh(client), arguments_for(self.entity, "load")
        ent.load({**{name: self.opening[name] for name in names if name in self.opening},
                  key_of(self.entity)[0]: self.uploads[-1].id})
        self.clear()
        return ent

    # Refuses these requests of a kind.
    def refusing(self, status, role, *nths):
        self.says = lambda at_role, n, at: role == at_role and n in nths and at.say(status)

    # The requests so far, but for those that ask for a link.
    def roles(self):
        return [role for role, _req in self.asked if "ask" != role]

    # The requests of so many parts of an upload, and of its completion.
    def flow(self, parts=3):
        return ["part"] * parts + (["complete"] if self.kind["complete"] else [])

    def file(self, upload=None):
        return b"".join(piece.data for piece in (upload or self.uploads[-1]).held())

    def sizes(self):
        return [piece.size for piece in self.uploads[-1].held()]

    # Has the API lose a part of the last upload by the time that it is to complete it.
    def lose(self, index):
        upload = self.uploads[-1]
        upload.pieces = [piece for piece in upload.pieces if index * self.part != piece.offset]

    # Sends a file whose requests are to be these, after which the API has it whole.
    def sends(self, ent, source, want, ctrl=None):
        answer = ent.send(source, None, ctrl)
        assert want == self.roles()
        assert TAPE[:self.size] == self.file(), self.sizes()
        return answer

    # Holds a refusal to its code, to what it names, and to the requests before it.
    def refuses(self, call, code, naming="", want=()):
        err = refused(call, code)
        assert naming in str(err)
        assert list(want) == self.roles()
        return err

    # Holds the file in the slot that an upload is for, of the record beside where it names one.
    def in_slot(self, client, ent, beside="p1", file=TAPE):
        slot = self.facts["slot"]
        of = slot.get("entity") or self.entity
        id = ent.data_get()[key_of(self.entity)[1]] if of == self.entity else beside
        held = _mock(client).slots()[of][id][slot["action"]]
        assert ('"' + hashlib.sha256(file).hexdigest()[:32] + '"', len(file)) == (held["etag"], held["size"])

    # What `link_support`'s listeners ask of a world: who a request came to.
    def came(self, far, req):
        with self.lock:
            self.took += [req] if far else []
        return 0, None

    # Counts a request, which the case may answer.
    def _answered(self, role, at):
        with self.lock:
            self.asked.append((role, at.req))
            n, says = sum(role == one for one, _req in self.asked), self.says
        return says is not None and says(role, n, at)

    # Ends a request as the case has it, or with its usual answer.
    def _say(self, at, status, headers=None, body=b""):
        if at.ends is None:
            at.say(status, headers, body)
        else:
            at.ends(at, headers or {}, body)

    def _tell(self, at, point, record, headers=None):
        self._say(at, 200, {"content-type": "application/json", **(headers or {})},
                  json.dumps(recorded(point, record)).encode())

    # The API: a part, or the link that its bytes are to go to, and what is beside the parts.
    def hand(self, at):
        at.ends = None
        role, op, point, args = self._meant(at, self._members(at))
        if role is None:
            self.wrong.append(at.command + " " + at.req.url + " is no request of this upload's")
            return at.say(404)
        if self._answered("ask" if "part" == role and "link" == self.kind["bytes"] else role, at):
            return None
        if "open" == role:
            return self._open(at, point)
        upload = self._upload_in(args)
        if upload is None:
            return at.say(404, None, {"reason": "no such upload"})
        for name in arguments_for(self.entity, role) if op.get("args") is None else op["args"]:
            if self.opening.get(name) is not None:
                self._same(name, role, args, self.opening[name])
        if "part" == role:
            return self._take(at, op, point, args, upload)
        if "complete" == role:
            return self._complete(at, op, point, args, upload)
        if "held" == role:
            return self._tell(at, point, self._listed(upload))
        if "load" == role:
            # The record has what opened the upload, but not what the path says already.
            told = {name: value for name, value in self.opening.items()
                    if "{" + name + "}" not in (point.get("parts") or [])}
            return self._tell(at, point, {**told, **upload.record, **self.tells.get(role, {})})
        upload.gone = True
        return self._tell(at, point, upload.record)

    # The storage, which takes the bytes of a part at the link that it was asked for.
    def store(self, at):
        at.ends = None
        if at.req.url not in self.links:
            self.wrong.append("no link leads to " + at.req.url)
            return at.say(404)
        if not self._answered("part", at):
            upload, args, record = self.links[at.req.url]
            self._say(at, 200, self._keep(at, args, upload, at.pieces(), record))
        return None

    # What a request has in a form or as JSON, by name.
    def _members(self, at):
        media, out = at.req.headers.get("content-type") or "", {}
        if media.startswith("application/json"):
            return json.loads(at.read() or b"{}")
        if media.startswith("multipart/"):
            mark = b"--" + re.search(r'boundary="?([^";]+)', media)[1].encode()
            for member in at.read().split(mark)[1:-1]:
                head, _, data = member.removesuffix(b"\r\n").partition(b"\r\n\r\n")
                name, file, mtype = (re.search(rule, head.decode(), re.I | re.M) for rule in (
                    r'; name="([^"]*)"', r'; filename="([^"]*)"', r"^content-type: *(\S+)"))
                out[name[1]] = data.decode() if file is None and mtype is None else data
                self.names += [] if file is None else [(file[1], mtype[1])]
        return out

    # The operation that a request is of: the one whose endpoint asks for the most of what it
    # is given, and that of a part before the plain load that it can share one with.
    def _meant(self, at, sent):
        found, most = (None, None, None, None), -1
        ops = {**{role: self.facts.get(role) for role in ROLES}, "open": {"op": "create"}, "load": {"op": "load"}}
        for role, op in ops.items():
            for point in points_of(self.entity, op) if op is not None else []:
                asks, args = (point.get("select") or {}).get("exist") or [], self._given(at, point, sent)
                if args is not None and most < len(asks) and all(args.get(name) is not None for name in asks):
                    found, most = (role, op, point, args), len(asks)
        return found

    # What a request gives an endpoint, by the model's names, or None where it is another's.
    def _given(self, at, point, sent):
        to, parts = urlsplit(at.req.url), point.get("parts") or []
        path, query = to.path.split("/")[1:], parse_qs(to.query, keep_blank_values=True)
        if at.command != point["method"] or len(path) != len(parts) or \
                any(part != one and not part.startswith("{") for part, one in zip(parts, path)):
            return None
        return {**sent, **{part[1:-1]: unquote(one) for part, one in zip(parts, path) if part.startswith("{")},
                **{arg["name"]: query[_wire(arg)][0] for arg in declared(point, "query") if _wire(arg) in query},
                **{arg["name"]: at.req.headers[_wire(arg).lower()] for arg in declared(point, "header")
                   if _wire(arg).lower() in at.req.headers}}

    # The open upload that a request names, by a value that begins with its key.
    def _upload_in(self, args):
        return next((upload for upload in self.uploads if not upload.gone and any(
            re.match(upload.id + r"(-|\Z)", str(value)) for value in args.values())), None)

    def _same(self, name, role, args, want):
        if str(want) != str(args.get(name)):
            self.wrong.append("the " + name + " of a " + role + " is " + str(args.get(name)) + ", not " + str(want))

    # Holds what the model's braces stand for in an operation against what it was given.
    def _stated(self, role, op, args, values):
        for name, text in (op.get("fields") or {}).items():
            if "{" in text:
                self._same(name, role, args, value_of(text, values, None))

    def _open(self, at, point):
        with self.lock:
            id = "up-" + str(len(self.uploads) + 1)
            self.uploads.append(_Upload(id, record_of(self, id, None)))
        return self._tell(at, point, {**self.uploads[-1].record, **self.tells.get("open", {})})

    def _take(self, at, op, point, args, upload):
        with self.lock:
            self.parts += 1
            n = self.parts
        own = not self.kind["complete"] and not self.kind["apart"]
        record = {**(deepcopy(upload.record) if own else {"id": "part-" + str(n)}), **self.more}
        for path in texts_of((self.facts.get("complete") or {}).get("item")):
            if "id" != path and re.search(r"[{:]", path) is None:
                place(record, path, "value-" + str(n))
        if "link" == self.kind["bytes"]:
            to = "/parts/" + str(n) + "?sig=" + signature(n)
            self.links[to] = upload, args, deepcopy(record)
            return self._tell(at, point, self.linked(record, point["links"], to))
        pieces = at.pieces() if "raw" == self.kind["bytes"] else [args[op["bytes"]["field"]]]
        return self._tell(at, point, record, self._keep(at, args, upload, pieces, record))

    # A record with the link in it that the bytes of a part go to, which is good for an hour.
    def linked(self, record, links, to):
        link = next(link for link in links if "write" == link["dir"] and
                    self.facts["part"]["bytes"]["slot"] == link["slot"])
        place(record, link["url"], self.far + to)
        if link.get("expires") is not None:
            place(record, link["expires"], time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 3600)))
        return record

    # Holds what a request states of its bytes against them. Gives the headers that the
    # completion is to list.
    def _keep(self, at, args, upload, pieces, record):
        sums, data, size = {name: hashlib.new(name) for name in SUMS}, [], 0
        for piece in pieces:
            for one in (upload.sum, *sums.values()):
                one.update(piece)
            size += len(piece)
            data += [piece] if self.size <= SIZE else []
        at.req.body = at.req.body or b""
        offset = TAPE.index(b"".join(data)) if data else sum(piece.size for piece in upload.held())
        part, item = self.facts["part"], (self.facts.get("complete") or {}).get("item")
        number = part.get("first", 1) + offset // self.part
        values = {"number": number, "offset": offset, "size": size, **_hashes(sums),
                  "range": "bytes %d-%d/%d" % (offset, offset + size - 1, self.size)}
        self._stated("part", part, args, values)
        tags = {path[7:]: '"tag-%d"' % number for path in texts_of(item) if path.startswith("header:")}

        def told(path):
            return tags[path[7:]] if path.startswith("header:") else value_of(path, values, record)
        entry = record if item is None else told(item) if isinstance(item, str) else \
            {name: told(path) for name, path in item.items()}
        with self.lock:
            upload.pieces.append(Piece(offset, size, b"".join(data), entry))
        return tags

    # The API lists its parts in records of its own, with their tags bare of quotes, and
    # without what is null. It gives the number of each only where no completion lists them.
    def _listed(self, upload):
        first = self.facts["part"].get("first", 1)
        records = [{"no": first + piece.offset // self.part} if not self.kind["list"] else
                   {name: value for name, value in piece.entry.items() if value is not None}
                   if isinstance(piece.entry, dict) else {"tag": piece.entry} for piece in upload.held()]
        return json.loads(json.dumps(records).replace('\\"', ""))

    def _complete(self, at, op, point, args, upload):
        held = upload.held()
        listed = op.get("list") is None or [piece.entry for piece in held] == args.get(op["list"])
        if not listed or self.size != sum(piece.size for piece in held):
            return at.say(400, None, {"reason": "not every part is here"})
        if self.size <= SIZE:
            sums = {name: hashlib.new(name, self.file(upload)) for name in SUMS}
            self._stated("complete", op, args, {"size": self.size, **_hashes(sums)})
        made = upload.record if op.get("entity") is None else {key_of(op["entity"])[1]: "made-" + upload.id}
        return self._tell(at, point, {**made, "title": "finished"})


def _stream(client, file=TAPE):
    return client.binary.stream(iter([file]), {"size": len(file)})


def _dumped(token):
    return json.loads(json.dumps(token))


def _mock(client):
    return next(one for one in client.features if "test" == one.name)


# Runs what a case does as the nth request with a part's bytes comes, whose answer it can
# give, and lists those requests.
def _meeting(client, nth, does):
    met = []

    def wrap(inner, ctx, url, fetchdef):
        if fetchdef.get("body") is not None and "write" == (fetchdef.get("transfer") or {}).get("direction"):
            met.append(url)
            own = does() if nth == len(met) else None
            if own is not None:
                return own
        return inner(ctx, url, fetchdef)
    wrapped(client, wrap)
    return met


# How many members each map, list and object has that is reached from a value, by the way
# to it.
def _sizes(value, at="", seen=None):
    seen = set() if seen is None else seen
    members = value if isinstance(value, dict) else dict(enumerate(value)) \
        if isinstance(value, (list, set, tuple)) else getattr(value, "__dict__", None)
    if members is None or id(value) in seen or isinstance(value, (type, FunctionType, MethodType, ModuleType)):
        return []
    seen.add(id(value))
    return [(at, len(members))] + [each for name, one in list(members.items())
                                   for each in _sizes(one, at + "." + str(name), seen)]


@_case("each thing that holds a file goes as it is, in requests that state their length")
def _(s):
    client = s.client()
    for name, make, _again, sized in sources(s, TAPE):
        ent = s.opened(client)
        if not sized:
            s.refuses(lambda: ent.send(make(client)), "binary_source_refused", "size")
            continue
        s.sends(ent, make(client), s.flow())
        assert [PART, PART, 600] == s.sizes(), name
        assert [PART, PART, 600] == [req.length for role, req in s.asked if "part" == role] or \
            "form" == s.kind["bytes"] and None not in [req.length for _role, req in s.asked], name
        for req in s.took:
            bare(req, "content-length", "content-type")


@_case("a stream of no size goes by the one that the upload's record states", "stream", more=SIZE_IN)
def _(s):
    client = s.client()
    ent = s.opened(client)
    # An API can write a whole number with a point.
    ent.data_set({**ent.data_get(), "bytes": float(SIZE)})
    s.sends(ent, client.binary.stream(iter([TAPE])), s.flow())


@_case("a file of 64 MB goes in the memory of its parts, and in less where that holds none", of=("raw", "link"),
       file=(HUGE, 4 << 20))
def _(s):
    for source in huge_sources(s, s.client()):
        for buffer in (16 << 20, 1 << 20) if source.replayable else (16 << 20,):
            ent = s.opened(s.client(limit={"buffer": buffer}))
            most = held_by(lambda: ent.send(source))
            assert (s.flow(16), huge_digest()) == (s.roles(), s.uploads[-1].sum.hexdigest())
            assert most < (2 << 20 if buffer < s.part else 12 << 20), buffer


@_case("a part that memory holds is read once, and a larger one each time it goes")
def _(s):
    for buffer in (PART, PART - 1):
        client, opens = s.client(limit={"buffer": buffer}), []
        source = client.binary.bytes(TAPE)
        source.open_at = lambda ctx, at, inner=source.open_at, opens=opens: opens.append(at) or inner(ctx, at)
        ent = s.opened(client)
        s.refusing(500, "part", 2)
        s.sends(ent, source, s.flow(4))
        assert (PART == buffer) == (opens.count(PART) < 2), opens
        if PART != buffer and has("stream"):
            ent = s.opened(client)
            s.refuses(lambda: ent.send(_stream(client)), "binary_source_refused", "raise it")


@_case("a stream goes where its whole alone is over limit.buffer, and where its one part is not", "stream")
def _(s):
    for buffer, size in ((PART, SIZE), (PART - 1, 600)):
        client = s.client(limit={"buffer": buffer})
        ent = s.opened(client)
        s.size = size
        s.sends(ent, _stream(client, TAPE[:size]), s.flow(1 + size // PART))


@_case("each part in a form has the name of the file and its type", of=("form",))
def _(s):
    path, typed = os.path.join(s.dir, "tape.wav"), {"type": "audio/wav"}
    with open(path, "wb") as out:
        out.write(TAPE)
    for buffer in (PART, PART - 1):
        client = s.client(limit={"buffer": buffer})
        for file in [client.binary.bytes(TAPE, {"name": "tape.wav", **typed}),
                     *([client.binary.path(path, typed)] if has("fs") else [])]:
            s.sends(s.opened(client), file, s.flow())
            assert [("tape.wav", b"audio/wav")] * 3 == [(name, mtype.encode()) for name, mtype in s.names]


@_case("a part goes again, alone, where its answer is lost, late or cut, as does a completion")
def _(s):
    client = s.client({"connect": 500, "idle": 500})
    turns = [("part", 2, _lost), ("part", 2, _late)]
    # What a storage says beside its headers is not read.
    turns += [("part", 2, _cut)] if "link" != s.kind["bytes"] else []
    turns += [("complete", 1, _lost), ("complete", 1, _cut)] if s.kind["complete"] else []
    for role, nth, ends in turns:
        ent = s.opened(client)
        s.says = lambda at_role, n, at: (role, nth) == (at_role, n) and setattr(at, "ends", ends)
        s.sends(ent, TAPE, s.flow(4) if "part" == role else [*s.flow(), role])
        token = ent.token()
        assert ([PART, PART, 600], SIZE, _digest(TAPE)) == (s.sizes(), token["offset"], token["sha256"])


@_case("a stream is read once, and a part of it that failed goes again", "stream")
def _(s):
    client = s.client()
    ent = s.opened(client)
    s.refusing(503, "part", 2, 4)
    s.sends(ent, _stream(client), s.flow(5))
    assert _digest(TAPE) == ent.token()["sha256"]


@_case("of a stream, the last part alone goes again once the API has lost it", "stream", "held")
def _(s):
    client = s.client()

    def losing(index, nth):
        def says(role, n, at):
            if "complete" == role and n < nth:
                return at.say(500)
            return "complete" == role and n == nth and s.lose(index)
        s.says = says
    # Also after a completion that failed for now.
    for nth in (1, 2):
        ent = s.opened(client)
        losing(2, nth)
        s.sends(ent, _stream(client), [*s.flow(), *["complete"] * (nth - 1), "held", "part", "complete"])
    ent = s.opened(client)
    losing(1, 1)
    err = s.refuses(lambda: ent.send(_stream(client)), "binary_parts_incomplete", "stream", [*s.flow(), "held"])
    assert (400, "request_status", 400) == (err.status, err.__cause__.code, err.__cause__.status)


@_case("a stream whose parts are all there is asked for its size alone, also where the completion failed", "stream",
       "complete")
def _(s):
    ent = s.opened(s.client(ONCE))
    s.refusing(500, "complete", 1)
    s.refuses(lambda: ent.send(TAPE), "request_status", "500", s.flow())
    assert _digest(TAPE) == ent.token()["sha256"]
    client = s.client()
    by = s.fresh(client).resume(_dumped(ent.token()))
    s.clear()
    s.refusing(500, "complete", 1)
    # A hash of the whole file takes the bytes as well.
    hashed = re.search(r"\{(md5|sha\d+)", ",".join(texts_of(s.facts["complete"].get("fields"))))
    unread = client.binary.stream(Let(OSError("it is read")), {"size": SIZE})
    s.sends(by, unread if hashed is None else _stream(client), ["complete"] * 2)


@_case("a part that the API's list gives without what is null is not missing", "held", "list")
def _(s):
    s.more = {"kind": "part", "until": None}
    ent = s.opened(s.client())
    s.says = lambda role, n, _at: ("complete", 1) == (role, n) and s.lose(1)
    s.sends(ent, TAPE, [*s.flow(), "held", "part", "complete"])


@_case("a stream is let go at each end of its upload, and where that is complete before", "stream")
def _(s):
    client = s.client()
    ent = s.opened(client)
    for _ in range(2):
        stream = Let(TAPE)
        s.sends(ent, client.binary.stream(stream, {"size": SIZE}), s.flow())
        assert 1 == stream.released
    ent, stream = s.opened(client), Let(TAPE)
    s.refusing(422, "part", 1, 2)
    assert 422 == refused(lambda: ent.send(client.binary.stream(stream, {"size": SIZE}))).status
    assert 1 == stream.released


@_case("a source that breaks ends the upload by what broke it, and another goes on from there", "stream")
def _(s):
    client, broken = s.client(), Let(TAPE[:700], TAPE[700:1400], OSError("the tape broke"))
    ent = s.opened(client)
    err = s.refuses(lambda: ent.send(client.binary.stream(broken, {"size": SIZE})), "binary_source_refused", "",
                    ["part"])
    assert "the tape broke" == str(err.__cause__)
    token = _dumped(ent.token())
    assert PART == token["offset"]
    by = s.fresh(client).resume(token)
    s.clear()
    s.sends(by, _stream(client), s.flow(2))
    ent = s.opened(client)
    short = client.binary.stream(iter([TAPE[:1500]]), {"size": SIZE})
    s.refuses(lambda: ent.send(short), "binary_source_refused", "", ["part"])


@_case("progress names the part under way and counts whole parts, and a token fits it")
def _(s):
    ent, seen, first = s.opened(s.client()), [], s.facts["part"].get("first", 1)

    def progress(p):
        token = ent.token()
        seen.append((p.get("part"), p["attempt"], p["count"], p["total"], token["offset"],
                     len(token.get("parts") or [])))
    s.refusing(500, "part", 2)
    s.sends(ent, TAPE, s.flow(4), {"progress": progress})
    assert [(first + n, attempt, n * PART, SIZE, n * PART, n if s.kind["list"] else 0)
            for n, attempt in ((0, 1), (1, 1), (1, 2), (2, 2))] == [one for one in seen if one[0] is not None]
    assert (None, SIZE, SIZE, SIZE) == (seen[-1][0], *seen[-1][2:5])


@_case("a token changes with no upload, and an upload with no token")
def _(s):
    client = s.client(ONCE)
    ent = s.opened(client)
    s.refusing(500, "part", 3)
    assert 500 == refused(lambda: ent.send(TAPE)).status
    token = ent.token()
    text, given = json.dumps(token, sort_keys=True), _dumped(token)
    other = s.fresh(client).resume(given)
    for one in (given, ent.token(), other.token()):
        for part in one.get("parts") or []:
            if isinstance(part, dict):
                part.clear()
        one.get("parts", []).clear()
        one["match"].clear()
    assert [text, text] == [json.dumps(one.token(), sort_keys=True) for one in (ent, other)]
    for one in (other, ent):
        s.clear()
        s.sends(one, TAPE, s.flow(1))
        assert text == json.dumps(token, sort_keys=True)


@_case("what a hook does to the answer of a part that went changes nothing that the completion lists", "complete")
def _(s):
    told = []

    def saw(stage, ctx):
        if "PrePoint" == stage:
            for one in told:
                one.clear()
            told.clear()
        elif "PreDone" == stage and isinstance(getattr(ctx.result, "resdata", None), dict):
            told.append(ctx.result.resdata)
    ent = s.opened(hooked(s.client(), saw))
    told.clear()
    s.sends(ent, TAPE, s.flow())


@_case("explain has the last request of an upload and what ended one, and its control can serve again")
def _(s):
    control = {"explain": {}}
    s.sends(s.opened(s.client()), TAPE, s.flow(), control)
    assert ["explain"] == list(control)
    assert control["explain"]["fetchdef"]["url"].endswith(s.asked[-1][1].url)
    ent = s.opened(s.client())
    s.refusing(403, "part", 1, 2)
    err = refused(lambda: ent.send(TAPE, None, control))
    assert str(err) == control["explain"]["err"]["message"]
    assert ent is ent.create(s.opening, control)


@_case("a token names its upload, also where no operation takes the key")
def _(s):
    s.facts["part"] = {name: fact for name, fact in s.facts["part"].items() if name not in ("args", "fields")}
    for name in ("complete", "abort", "held", "loads"):
        s.facts.pop(name, None)
    client = s.client()
    token, name = s.opened(client).token(), key_of(s.entity)[0]
    by = s.fresh(client).resume(token)
    assert [s.uploads[-1].id] * 2 == [token["match"][name], by.match_get()[name]]


@_case("a call that fails leaves the upload as it was")
def _(s):
    ent = s.opened(s.client())
    s.refusing(422, "part", 2, 3)
    assert 422 == refused(lambda: ent.send(TAPE)).status
    token = ent.token()
    s.clear()
    s.refusing(422, "open", 1)
    s.refuses(lambda: ent.create(s.opening), "request_status", "422", ["open"])
    assert (token, PART) == (ent.token(), token["offset"])
    s.clear()
    s.sends(ent, TAPE, s.flow(2))


@_case("an upload that another entity loads goes on with what the path of that load has", "loads")
def _(s):
    client = s.client()
    s.opened(client)
    # The record says nothing of what it was loaded by.
    s.tells = {"load": {name: None for name in arguments_for(s.entity, "load") if name in s.opening}}
    ent = s.loaded(client)
    match = ent.match_get()
    assert match == s.fresh(client).resume(ent.token()).match_get()
    s.sends(ent, TAPE, s.flow())
    assert match == ent.match_get()


@_case("a size that the upload's record alone states is loaded once, before a part goes", "stream", "loads",
       more=SIZE_IN)
def _(s):
    s.tells = {"load": {"bytes": SIZE}}
    client = s.client()
    ent = s.opened(client)
    s.refusing(500, "part", 1)
    s.sends(ent, client.binary.stream(iter([TAPE])), ["load", *s.flow(4)])


@_case("a link is asked for with each part, whatever the upload's own record holds", "reads", "loads", of=("link",))
def _(s):
    part, own = s.facts["part"], points_of(s.entity, {"op": "load"})[0]
    links, kept = points_of(s.entity, part)[0]["links"], own.get("links")
    s.tells = {"open": s.linked({}, links, "/parts/none")}
    itself = {"entity": None, "accessor": None, "args": [*(part.get("args") or []), key_of(s.entity)[0]]}
    args = {name: {"load": False} for name in part["fields"]}
    own["links"] = links
    try:
        # The completion then lists each answer whole, but for its link.
        session = {"part": itself, "complete": {"item": None}}
        with stating(s.entity, {"args": args, "file": {"part": PART}, "session": session}):
            s.sends(s.opened(s.client()), TAPE, s.flow())
            assert 3 == len(s.took)
    finally:
        own["links"] = kept
        if kept is None:
            del own["links"]


@_case("a call given up on ends with the request under way, and leaves a token to go on by")
def _(s):
    client, turns = s.client(), [("part", 2, None, PART), ("part", 2, 503, PART)]
    turns += [("complete", 1, 503, SIZE), ("complete", 1, 202, SIZE)] if s.kind["complete"] else []
    for role, nth, status, offset in turns:
        ent, signal = s.opened(client), threading.Event()

        def says(at_role, n, at):
            if (role, nth) != (at_role, n):
                return False
            if status is None:
                return signal.set()
            threading.Timer(0.05, signal.set).start()
            return at.say(status, {"retry-after": "20"})
        s.says = says
        in_time(lambda: refused(lambda: ent.send(TAPE, None, {"signal": signal}), "request_aborted"))
        token = ent.token()
        assert (offset, _digest(TAPE[:offset])) == (token["offset"], token["sha256"])
        s.clear()
        s.sends(ent, TAPE, s.flow(2 if PART == offset else 0))
    ent = s.opened(client)
    s.refuses(lambda: ent.send(TAPE, None, {"signal": signal}), "request_aborted")


@_case("the retry feature sends a part again by itself, which the upload does not count", "retry")
def _(s):
    client = s.client(ONCE, {"retry": {"active": True, "delay": {"min": 1, "max": 2}}})
    for _name, make, _again, sized in sources(s, TAPE):
        if sized:
            ent = s.opened(client)
            s.refusing(503, "part", 2)
            s.sends(ent, make(client), s.flow(4))


@_case("what an upload leaves on its client and its calls does not grow with its parts", file=(SIZE, 100))
def _(s):
    left = []
    for count in (3, 12):
        outs = []
        client = hooked(s.client(), lambda stage, ctx, outs=outs:
                        outs.append(_sizes(ctx.out)) if "PreDone" == stage else None)
        ent = s.opened(client)
        outs.clear()
        s.size = 100 * count
        s.sends(ent, TAPE[:s.size], s.flow(count))
        left.append((outs[count - 1], _sizes(client)))
    assert left[0] == left[1]


@_case("a plugin that an upload needs is named before any request, and no other is needed")
def _(s):
    token, needed = s.opened(s.client()).token(), ["session-parts", *s.kind["plugins"]]
    for name in ("session-parts", "digest", "indirect"):
        client = s.client()
        ent = s.opened(client)
        client._binary._plugins.pop(name, None)
        if name not in needed:
            s.sends(ent, TAPE, s.flow())
            continue
        others = [ent.token, lambda: s.fresh(client).resume(token)] if "session-parts" == name else []
        for call in (lambda: ent.send(TAPE), *others):
            s.refuses(call, "binary_feature_inactive", name)


@_case("a hash that the completion alone states needs its plugin before anything is loaded", "digest", "complete",
       "loads", more={"session": {"complete": {"fields": {"x-sum": "{sha256}"}}}, "size": {"part": "limits.part"}})
def _(s):
    client = s.client()
    ent, plugins = s.opened(client), client._binary._plugins
    ent.data_set({name: value for name, value in ent.data_get().items() if "limits" != name})
    digest = plugins.pop("digest")
    s.refuses(lambda: ent.send(TAPE), "binary_feature_inactive", "digest")
    plugins["digest"] = digest
    s.sends(ent, TAPE, ["load", *s.flow()])


@_case("uploads of one client at once do not mix, and their tokens can be read")
def _(s):
    client = s.client()
    ents = [s.opened(client) for _ in range(4)]
    with ThreadPoolExecutor(4) as pool:
        sends = [pool.submit(ent.send, TAPE) for ent in ents]
        while not all(one.done() for one in sends):
            for ent in ents:
                ent.token()
        for one in sends:
            one.result()
    assert [TAPE] * 4 == [s.file(upload) for upload in s.uploads]
    assert [(SIZE, _digest(TAPE))] * 4 == [(one["offset"], one["sha256"]) for one in (ent.token() for ent in ents)]


@_case("in test mode a stream goes in parts to the slot that its upload is for, beside another", "stream")
def _(s):
    client, files = s.offline("p1", "p2"), {"p1": TAPE, "p2": TAPE[::-1]}
    ents = {id: s.opened(client, s.naming(id)) for id in files}
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda id: ents[id].send(_stream(client, files[id])), files))
    for id, file in files.items():
        s.in_slot(client, ents[id], id, file)


@_case("in test mode a call of the same operations by hand is answered as any, and changes no upload")
def _(s):
    client = s.offline("p1")
    ent = s.opened(client, s.naming("p1"))
    for op in (s.facts["part"], s.facts.get("complete") or {}):
        if "create" == op.get("op"):
            own = op.get("entity") is None
            other = s.fresh(client) if own else getattr(client, op["accessor"])()
            named = {name: inside(ent.data_get(), path) for name, path in (op.get("fields") or {}).items()
                     if "{" not in path}
            listed = {} if op.get("list") is None else {op["list"]: []}
            assert other is other.create({**call_args(points_of(s.entity, op)[0]),
                                          **(ent.data_get() if own else {}), **named, **listed})
    assert {} == _mock(client).slots()
    ent.send(TAPE)
    s.in_slot(client, ent)


@_case("in test mode an upload that is given up as the bytes of a part come is no file", "abort")
def _(s):
    client, abort = s.offline("p1"), s.facts["abort"]
    ent = s.opened(client, s.naming("p1"))

    def given_up():
        other = s.fresh(client)
        other.data_set(ent.data_get())
        getattr(other, abort["op"])({} if abort.get("action") is None else {"$action": abort["action"]})
    _meeting(client, 2, given_up)
    refused(lambda: ent.send(TAPE), "binary_session_expired")
    assert {} == _mock(client).slots()


@_case("in test mode a part that the mock has lost goes again, and no other", "held")
def _(s):
    client = s.offline("p1")
    ent = s.opened(client, s.naming("p1"))

    def lose():
        for parts in _mock(client)._uploads.values():
            del parts[1]
    met = _meeting(client, 3, lose)
    ent.send(TAPE)
    assert 4 == len(met)
    s.in_slot(client, ent)


@_case("in test mode an upload is its entity's, and another's with its key changes nothing of it")
def _(s):
    client = s.offline("p1", **ONCE)
    ent = s.opened(client, s.naming("p1"))
    _meeting(client, 2, lambda: (None, OSError("the connection was lost")))
    refused(lambda: ent.send(TAPE))
    key = ent.data_get()[key_of(s.entity)[1]]
    for name in UPLOADS:
        if name != s.entity:
            getattr(client, ACCESSOR[name])().create(
                {**opening_of(name, {"file": {"part": PART}}), key_of(name)[1]: key})
    ent.send(TAPE)
    s.in_slot(client, ent)


@_case("in test mode what a hook does to an answer changes no record of the mock")
def _(s):
    told = []
    client = hooked(s.offline("p1"), lambda stage, ctx:
                    told.append(getattr(ctx.result, "resdata", None)) if "PreDone" == stage else None)
    s.opened(client, s.naming("p1")).send(TAPE)
    records = _mock(client)._records
    text = json.dumps(records)
    for one in told:
        if isinstance(one, dict):
            one.clear()
    assert text == json.dumps(records)


# What an upload says that needs a plugin which this SDK lacks.
def _lacks(name):
    def run(s):
        ent = s.opened(s.client())
        s.refuses(lambda: ent.send(TAPE), "binary_feature_inactive", name)
    return run


# Every case on each upload, or the one of a plugin that the upload lacks here.
def _cases():
    for entity in UPLOADS:
        kind = kind_of(entity)
        lacks = next((name for name in ("session-parts", *kind["plugins"]) if not has(name)), None)
        if lacks is not None:
            yield entity, "an upload is refused for the plugin that this SDK lacks", CASES[0][3], _lacks(lacks)
            continue
        for name, needs, of, kase, run in CASES:
            if kind["bytes"] in of and all(kind.get(need) or has(need) or featured(need) for need in needs):
                yield entity, name, kase, run


RUNS = list(_cases())
RAN = {"ran": 0, "failed": 0}

lacking("uploads in parts", None if RUNS else "this SDK declares no upload in parts")


@pytest.fixture(scope="module", autouse=True)
def _lines():
    yield
    if RUNS:
        say("binary: uploads in parts ran " + str(RAN["ran"]) + " case(s), " + str(RAN["failed"]) + " failed")


# Runs with an upload's facts as the case states them, and with listeners of its own.
@contextmanager
def _world(entity, kase):
    with stating(entity, kase):
        world = _World(entity, kase)
        world.dir = tempfile.mkdtemp(prefix="binary-parts-")
        try:
            with serving(world, False) as world.api, serving(world, True) as world.far:
                yield world
        finally:
            shutil.rmtree(world.dir, ignore_errors=True)


@pytest.mark.parametrize("entity,kase,run", [(entity, kase, run) for entity, _name, kase, run in RUNS],
                         ids=[entity + ": " + name for entity, name, _kase, _run in RUNS])
def test_upload(entity, kase, run):
    def judged(world):
        run(world)
        assert ([], None) == (world.wrong, world.fault)
    with _world(entity, kase) as world:
        counted(RAN, judged, world)
