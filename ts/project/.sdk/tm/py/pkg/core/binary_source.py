# ProjectName SDK binary sources

from __future__ import annotations
import json
import math


# What every source answers: its size when known, whether it can be read
# again for another attempt, and a fresh reader of its content. A source
# serialised anywhere is described, never copied, and never names a path.
class BinarySourceBase:
    kind = "bytes"

    def __init__(self, opts=None):
        opts = opts if isinstance(opts, dict) else {}
        name = opts.get("name")
        self.name = name if isinstance(name, str) else None
        mtype = opts.get("type")
        self.type = mtype if isinstance(mtype, str) and "" != mtype else None

    @property
    def size(self):
        return None

    @property
    def replayable(self):
        return True

    # A source that is not replayable and has been read.
    @property
    def spent(self):
        return False

    # A fresh iterator of the content's chunks, for one attempt.
    def open(self, ctx):
        return self.open_at(ctx, 0)

    # The same, from a byte offset of the content.
    def open_at(self, ctx, offset):
        raise NotImplementedError

    def to_json(self):
        desc = {"binary$": self.kind}
        if self.size is not None:
            desc["size"] = self.size
        if self.type is not None:
            desc["type"] = self.type
        return desc

    def __repr__(self):
        return type(self).__name__ + "(" + json.dumps(self.to_json()) + ")"


# File content a caller hands the SDK, held as given. A string is content,
# sent encoded as UTF-8: nothing here reads a path.
class BinarySource(BinarySourceBase):
    kind = "bytes"

    def __init__(self, data, opts=None):
        super().__init__(opts)
        self.data = data

    @property
    def size(self):
        return len(self.data)

    def open_at(self, ctx, offset):
        return iter([bytes(self.data[offset:])])


def is_bytes(value):
    return isinstance(value, (bytes, bytearray, memoryview))


def is_stream(value):
    return not isinstance(value, type) and callable(getattr(value, "read", None))


def is_source(value):
    return isinstance(value, BinarySourceBase)


# A source read from memory: core sends its bytes as they are.
def in_memory(value):
    return isinstance(value, BinarySource)


def to_bytes(value):
    if isinstance(value, bytes):
        return value
    if isinstance(value, (bytearray, memoryview)):
        return bytes(value)
    if isinstance(value, str):
        return value.encode("utf-8")
    return item_text(value).encode("utf-8")


_MAXDEPTH = 32


# The path of the first source in a value, or None.
def _source_at(value, path, depth, seen):
    if value is None or _MAXDEPTH <= depth or id(value) in seen:
        return None
    if is_source(value):
        return path
    if is_bytes(value) or is_stream(value) or isinstance(value, str):
        return None
    if isinstance(value, dict):
        entries = [(str(k), v) for k, v in value.items()]
    elif isinstance(value, (list, tuple)):
        entries = [(str(i), v) for i, v in enumerate(value)]
    else:
        return None
    seen = seen | {id(value)}
    for key, item in entries:
        found = _source_at(item, key if "" == path else path + "." + key, depth + 1, seen)
        if found is not None:
            return found
    return None


# The dotted path of the first source anywhere in a value, or None.
def source_at(value):
    return _source_at(value, "", 0, frozenset())


# The one source core builds: bytes, or a string's UTF-8.
class BinaryMaker:
    def bytes(self, data, opts=None):
        return BinarySource(to_bytes(data), opts)


binary = BinaryMaker()


# A client's source constructors. Those beyond bytes belong to a plugin of
# the binary feature, reached through the client while it is active.
class ClientBinary(BinaryMaker):
    def __init__(self, client):
        self._client = client

    def _make(self, plugin, kind, value, opts):
        feature = getattr(self._client, "_binary", None)
        source = feature.source(kind) if feature is not None else None
        ctx = self._client.get_root_ctx()
        if source is None:
            raise ctx.make_error("binary_feature_inactive", "client.binary." + kind +
                                 "() needs the binary feature's " + plugin +
                                 ", which this SDK does not have active.")
        return source(ctx, value, opts)

    def stream(self, stream, opts=None):
        return self._make("stream plugin", "stream", stream, opts)

    def path(self, path, opts=None):
        return self._make("fs plugin", "path", path, opts)


# A body that streams from its sources, read part by part per attempt. Only
# a source of the binary feature's plugins makes one.
class BodyPlan:
    def __init__(self, parts, mtype=None):
        self.parts = parts
        self.type = mtype
        # What a source raised while the transport read it.
        self.failure = None
        self._bodies = []

    @property
    def size(self):
        total = 0
        for part in self.parts:
            n = part.size if is_source(part) else len(part)
            if n is None:
                return None
            total += n
        return total

    @property
    def replayable(self):
        return all(part.replayable for part in self.parts if is_source(part))

    @property
    def spent(self):
        return any(part.spent for part in self.parts if is_source(part))

    def open(self, ctx):
        transfer = getattr(ctx, "transfer", None)
        if isinstance(transfer, dict):
            transfer["attempt"] = transfer.get("attempt", 0) + 1
            transfer["count"] = 0
        body = PlanBody(self, ctx, transfer)
        self._bodies.append(body)
        size = self.size
        return SizedPlanBody(body, size) if size else body

    # Once a request ends, every body opened for it is closed, and a source
    # no body reached is let go: a caller's stream is closed, read or not.
    def release(self):
        bodies, self._bodies = self._bodies, []
        for body in bodies:
            body.close()
        for part in self.parts:
            release = getattr(part, "release", None)
            if is_source(part) and callable(release):
                release()

    def to_json(self):
        desc = {"binary$": "stream"}
        if self.size is not None:
            desc["size"] = self.size
        if self.type is not None:
            desc["type"] = self.type
        return desc

    def __repr__(self):
        return "BodyPlan(" + json.dumps(self.to_json()) + ")"


# One attempt's body as a file object the transport reads: every chunk is
# counted into the transfer, and a source's failure is kept for the
# transport to report.
class PlanBody:
    def __init__(self, plan, ctx, transfer):
        self._plan = plan
        self._ctx = ctx
        self._transfer = transfer
        self._chunks = self._walk()
        self._pending = b""

    def _walk(self):
        for part in self._plan.parts:
            if is_source(part):
                for chunk in part.open(self._ctx):
                    yield to_bytes(chunk)
            elif 0 < len(part):
                yield bytes(part)

    def _next(self):
        try:
            chunk = next(self._chunks)
        except StopIteration:
            return None
        except Exception as err:
            self._plan.failure = err
            raise
        if isinstance(self._transfer, dict):
            self._transfer["count"] = self._transfer.get("count", 0) + len(chunk)
            tick = self._transfer.get("tick")
            if callable(tick):
                tick(False)
        return chunk

    def read(self, size=-1):
        while not self._pending:
            chunk = self._next()
            if chunk is None:
                return b""
            self._pending = chunk
        if size is None or size < 0 or len(self._pending) <= size:
            out, self._pending = self._pending, b""
        else:
            out, self._pending = self._pending[:size], self._pending[size:]
        return out

    def __iter__(self):
        while True:
            chunk = self.read()
            if not chunk:
                return
            yield chunk

    def close(self):
        try:
            self._chunks.close()
        except Exception:
            pass

    def to_json(self):
        return self._plan.to_json()


# The same body, with a length a transport reads to send it unchunked.
class SizedPlanBody(PlanBody):
    def __init__(self, body, size):
        self.__dict__.update(body.__dict__)
        self._size = size

    def __len__(self):
        return self._size


# The shortest text that reads back as the number, with an exponent only
# where JavaScript would write one.
def _number_text(f):
    if math.isnan(f) or math.isinf(f):
        return json.dumps(None)
    if f.is_integer() and abs(f) < 1e21:
        return str(int(f))
    text = repr(f)
    if "e" in text:
        mant, exp = text.split("e")
        sign = exp[0] if exp[0] in "+-" else "+"
        return mant + "e" + sign + exp.lstrip("+-").lstrip("0")
    return text


# A plain value as the text of a form pair or a multipart part.
def item_text(value):
    if isinstance(value, str):
        return value
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        return _number_text(value)
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False, default=str)


# The values a form or multipart body carries, in wire order: the fields the
# model declares, in its order, then any other key of the data, in code point
# order. A list repeats its field per item, or is one value joined by the
# field's `join`; an absent or None value sends nothing.
def body_items(body, data, lifted):
    fields = body.get("fields") if isinstance(body, dict) else None
    fields = [f for f in (fields if isinstance(fields, list) else [])
              if isinstance(f, dict) and isinstance(f.get("name"), str)]
    declared = [f["name"] for f in fields]
    plain = data if isinstance(data, dict) else {}
    lifted = lifted if isinstance(lifted, dict) else {}

    names = []
    for name in declared:
        if (name in plain or name in lifted) and name not in names:
            names.append(name)
    names += sorted(k for k in plain if k not in declared)

    items = []
    for name in names:
        field = next((f for f in fields if f["name"] == name), {"name": name})
        value = lifted[name] if name in lifted else plain.get(name)
        file = field.get("binary") is True
        if value is None:
            continue
        if isinstance(value, (list, tuple)):
            present = [item for item in value if item is not None]
            if not file and isinstance(field.get("join"), str):
                items.append({"name": name, "field": field, "binary": file,
                              "value": field["join"].join(item_text(i) for i in present)})
            else:
                for item in present:
                    items.append({"name": name, "field": field, "value": item, "binary": file})
        else:
            items.append({"name": name, "field": field, "value": value, "binary": file})
    return items
