# ProjectName SDK binary sources

from __future__ import annotations
import json
import math
from collections.abc import Callable, Iterable, Iterator
from decimal import Decimal
from numbers import Number, Rational, Real
from typing import Any, TypeGuard

from projectname_sdk.core.helpers import get_attr, settled


# What every source answers: its size when known, whether it can be read
# again for another attempt, and a fresh reader of its content. A source
# serialised anywhere is described, never copied, and never names a path.
class BinarySourceBase:
    kind = "bytes"

    name: str | None
    type: str | None

    def __init__(self, opts: Any = None) -> None:
        opts = opts if isinstance(opts, dict) else {}
        name = opts.get("name")
        self.name = name if isinstance(name, str) else None
        mtype = opts.get("type")
        self.type = mtype if isinstance(mtype, str) and "" != mtype else None

    @property
    def size(self) -> int | None:
        return None

    @property
    def replayable(self) -> bool:
        return True

    # A source that is not replayable and has been read.
    @property
    def spent(self) -> bool:
        return False

    # A fresh iterator of the content's chunks, for one attempt.
    def open(self, ctx: Any) -> Iterator[Any]:
        return self.open_at(ctx, 0)

    # The same, from a byte offset of the content.
    def open_at(self, ctx: Any, offset: int) -> Iterator[Any]:
        raise NotImplementedError

    def to_json(self) -> dict[str, Any]:
        desc: dict[str, Any] = {"binary$": self.kind}
        if self.size is not None:
            desc["size"] = self.size
        if self.type is not None:
            desc["type"] = self.type
        return desc

    def __repr__(self) -> str:
        return type(self).__name__ + "(" + json.dumps(self.to_json()) + ")"


# File content a caller hands the SDK, held as given. A string is content,
# sent encoded as UTF-8: nothing here reads a path.
class BinarySource(BinarySourceBase):
    kind = "bytes"

    data: Any

    def __init__(self, data: Any, opts: Any = None) -> None:
        super().__init__(opts)
        self.data = data

    @property
    def size(self) -> int:
        return len(self.data)

    def open_at(self, ctx: Any, offset: int) -> Iterator[Any]:
        return iter([bytes(self.data[offset:])])


def is_bytes(value: Any) -> bool:
    return isinstance(value, (bytes, bytearray, memoryview))


def is_stream(value: Any) -> bool:
    return not isinstance(value, type) and callable(get_attr(value, "read"))


# A body that can be sent once: a stream, or an iterator that gives it in pieces.
def read_once(value: Any) -> bool:
    return is_stream(value) or isinstance(value, Iterator)


def join_pieces(pieces: Iterable[Any]) -> bytes:
    return b"".join(map(to_bytes, pieces))


def is_source(value: Any) -> TypeGuard[BinarySourceBase]:
    return isinstance(value, BinarySourceBase)


# A source read from memory: core sends its bytes as they are.
def in_memory(value: Any) -> TypeGuard[BinarySource]:
    return isinstance(value, BinarySource)


def to_bytes(value: Any) -> bytes:
    if isinstance(value, bytes):
        return value
    if isinstance(value, (bytearray, memoryview)):
        return bytes(value)
    if isinstance(value, str):
        return value.encode("utf-8")
    return item_text(value).encode("utf-8")


_MAXDEPTH = 32


# The path of the first source in a value, or None.
def _source_at(value: Any, path: str, depth: int, seen: set[int]) -> str | None:
    if settled(value) or _MAXDEPTH <= depth or id(value) in seen:
        return None
    if is_source(value):
        return path
    if is_bytes(value) or is_stream(value) or isinstance(value, str):
        return None
    if not isinstance(value, (dict, list, tuple)):
        return None
    seen.add(id(value))
    for key, item in value.items() if isinstance(value, dict) else enumerate(value):
        if not settled(item):
            found = _source_at(item, str(key) if "" == path else path + "." + str(key), depth + 1, seen)
            if found is not None:
                return found
    return None


# The dotted path of the first source anywhere in a value, or None.
def source_at(value: Any) -> str | None:
    return _source_at(value, "", 0, set())


# The one source core builds: bytes, or a string's UTF-8.
class BinaryMaker:
    def bytes(self, data: Any, opts: Any = None) -> BinarySource:
        return BinarySource(to_bytes(data), opts)


binary = BinaryMaker()


# What a write was handed, as a source. None for what is none, such as a bare
# stream.
def as_source(value: Any) -> BinarySourceBase | None:
    if is_source(value):
        return value
    return binary.bytes(value) if is_bytes(value) or isinstance(value, str) else None


# A client's source constructors, the file at a link, and the end of an upload
# session. Those beyond bytes belong to a plugin of the binary feature,
# reached through the client while it is active.
class ClientBinary(BinaryMaker):
    def __init__(self, client: Any) -> None:
        self._client = client

    def _make(self, plugin: str, kind: str, *args: Any) -> Any:
        feature = getattr(self._client, "_binary", None)
        source = feature.source(kind) if feature is not None else None
        ctx = self._client.get_root_ctx()
        if source is None:
            raise ctx.make_error("binary_feature_inactive", "client.binary." + kind +
                                 "() needs the binary feature's " + plugin +
                                 ", which this SDK does not have active.")
        return source(ctx, *args)

    def stream(self, stream: Any, opts: Any = None) -> Any:
        return self._make("stream plugin", "stream", stream, opts)

    def path(self, path: Any, opts: Any = None) -> Any:
        return self._make("fs plugin", "path", path, opts)

    # A file at a URL the caller holds, moved as a slot handle moves an
    # entity's. `opts`: method, headers, type, digest, expires, and session,
    # the kind of upload session that the URL opens (graph, google, tus or
    # ietf).
    def link(self, url: str, opts: Any = None) -> Any:
        return self._make("indirect plugin", "link", url, opts)

    # Ends the upload session that a slot's token names, with what it holds.
    def abort(self, token: Any, ctrl: Any = None) -> None:
        self._make("indirect plugin", "abort", token, ctrl)


# A body that streams from its sources, read part by part per attempt. Only
# a source of the binary feature's plugins makes one.
class BodyPlan:
    def __init__(self, parts: list[Any], mtype: str | None = None) -> None:
        self.parts = parts
        self.type = mtype
        # What a source raised while the transport read it.
        self.failure: BaseException | None = None
        self._bodies: list[PlanBody] = []

    @property
    def size(self) -> int | None:
        total = 0
        for part in self.parts:
            n: int | None = part.size if is_source(part) else len(part)
            if n is None:
                return None
            total += n
        return total

    @property
    def replayable(self) -> bool:
        return all(part.replayable for part in self.parts if is_source(part))

    @property
    def spent(self) -> bool:
        return any(part.spent for part in self.parts if is_source(part))

    def open(self, ctx: Any) -> PlanBody:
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
    def release(self) -> None:
        bodies, self._bodies = self._bodies, []
        for body in bodies:
            body.close()
        for part in self.parts:
            release = getattr(part, "release", None)
            if is_source(part) and callable(release):
                release()

    def to_json(self) -> dict[str, Any]:
        desc: dict[str, Any] = {"binary$": "stream"}
        if self.size is not None:
            desc["size"] = self.size
        if self.type is not None:
            desc["type"] = self.type
        return desc

    def __repr__(self) -> str:
        return "BodyPlan(" + json.dumps(self.to_json()) + ")"


# One attempt's body as a file object the transport reads: every chunk of its
# sources is counted into the transfer, not those of a form around them, and a
# source's failure is kept for the transport to report.
class PlanBody:
    def __init__(self, plan: BodyPlan, ctx: Any, transfer: Any) -> None:
        self._plan = plan
        self._ctx = ctx
        self._transfer = transfer
        self._chunks = self._walk()
        self._pending = b""

    def _walk(self) -> Iterator[bytes]:
        for part in self._plan.parts:
            if is_source(part):
                chunks = part.open(self._ctx)
                try:
                    for chunk in chunks:
                        yield self._counted(to_bytes(chunk))
                finally:
                    # Python 3.12 leaves them open when this generator is closed.
                    close = getattr(chunks, "close", None)
                    if callable(close):
                        close()
            elif 0 < len(part):
                yield bytes(part)

    def _counted(self, chunk: bytes) -> bytes:
        if isinstance(self._transfer, dict):
            self._transfer["count"] = self._transfer.get("count", 0) + len(chunk)
            tick = self._transfer.get("tick")
            if callable(tick):
                tick(False)
        return chunk

    def _next(self) -> bytes | None:
        try:
            return next(self._chunks)
        except StopIteration:
            return None
        except Exception as err:
            self._plan.failure = err
            raise

    def read(self, size: int | None = -1) -> bytes:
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

    def __iter__(self) -> Iterator[bytes]:
        while True:
            chunk = self.read()
            if not chunk:
                return
            yield chunk

    def close(self) -> None:
        try:
            self._chunks.close()  # type: ignore[attr-defined]
        except Exception:
            pass

    def to_json(self) -> dict[str, Any]:
        return self._plan.to_json()


# The same body, with a length a transport reads to send it unchunked.
class SizedPlanBody(PlanBody):
    def __init__(self, body: PlanBody, size: int) -> None:
        self.__dict__.update(body.__dict__)
        self._size = size

    def __len__(self) -> int:
        return self._size


# A number as JavaScript writes it: an exponent only below 0.000001 and from 1e21 on.
def number_text(num: Any) -> str:
    dec = num
    if isinstance(num, Real) and not isinstance(num, Rational):
        val = float(num if isinstance(num, float) else str(num))
        dec = Decimal(repr(val or 0.0).removesuffix(".0"))
    if not isinstance(dec, Decimal) or not dec.is_finite():
        return str(dec)
    return format(dec, "f") if not dec or -7 < dec.adjusted() < 21 else str(dec).lower()


# A plain value as the text of a form pair or a multipart part.
def item_text(value: Any) -> str:
    if isinstance(value, str):
        return value
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, float) and not math.isfinite(value):
        return "null"
    if isinstance(value, Number):
        return number_text(value)
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False, default=str)


# A value as the pairs that brackets send: a map's under each name, a list's
# under [] where every item is plain, else under its position. A None sends
# nothing, and a list or a map that whole names stays one value.
def deep_pairs(name: str, value: Any, whole: Callable[[Any], bool] = lambda _value: False) -> list[tuple[str, Any]]:
    def holds(item: Any) -> bool:
        return isinstance(item, (dict, list)) and not whole(item)

    if value is None:
        return []
    if not holds(value):
        return [(name, value)]
    if isinstance(value, dict):
        return [pair for key, item in value.items() for pair in deep_pairs(name + "[" + str(key) + "]", item, whole)]
    nested = any(map(holds, value))
    return [pair for at, item in enumerate(value)
            for pair in deep_pairs(name + "[" + (str(at) if nested else "") + "]", item, whole)]


# The values a form or multipart body carries, in wire order: the fields the
# model declares, in its order, then any other key of the data, in code point
# order. A list repeats its field per item, or is one value joined by the
# field's `join`; an absent or None value sends nothing.
def body_items(body: Any, data: Any, lifted: Any) -> list[dict[str, Any]]:
    fields = body.get("fields") if isinstance(body, dict) else None
    fields = [f for f in (fields if isinstance(fields, list) else [])
              if isinstance(f, dict) and isinstance(f.get("name"), str)]
    declared = [f["name"] for f in fields]
    plain = data if isinstance(data, dict) else {}
    lifted = lifted if isinstance(lifted, dict) else {}

    names: list[str] = []
    for name in declared:
        if (name in plain or name in lifted) and name not in names:
            names.append(name)
    names += sorted(k for k in plain if k not in declared)

    items: list[dict[str, Any]] = []
    for name in names:
        field = next((f for f in fields if f["name"] == name), {"name": name})
        value = lifted[name] if name in lifted else plain.get(name)
        file = field.get("binary") is True
        if "deepObject" == field.get("style"):
            items += [{"name": key, "field": field, "value": item, "binary": file}
                      for key, item in deep_pairs(name, value)]
        elif value is None:
            continue
        elif isinstance(value, (list, tuple)):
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
