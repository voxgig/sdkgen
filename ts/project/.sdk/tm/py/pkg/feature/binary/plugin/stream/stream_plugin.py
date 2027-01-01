# ProjectName SDK binary feature: the stream plugin, for stream sources, a
# download read as it arrives, and writer or callable sinks.

from __future__ import annotations

from projectname_sdk.core.binary_source import BinarySourceBase, to_bytes
from projectname_sdk.utility.transfer import error_name


def _whole(value):
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value


# Content read as it is sent, once: a file object, or any iterable of bytes
# or strings. It is never buffered to be sent again.
class BinaryStreamSource(BinarySourceBase):
    kind = "stream"

    def __init__(self, ctx, stream, opts=None):
        opts = opts if isinstance(opts, dict) else {}
        super().__init__(opts)
        if isinstance(stream, (str, bytes, bytearray)) or not (
                callable(getattr(stream, "read", None)) or hasattr(stream, "__iter__")):
            raise ctx.make_error("binary_source_refused",
                                 "binary.stream() takes a file object or an iterable.")
        if opts.get("size") is not None and not _whole(opts.get("size")):
            raise ctx.make_error("binary_source_refused", "The size given to binary.stream() is "
                                 "not a whole number of bytes.")
        self._stream = stream
        self._size = opts.get("size")
        self._spent = False

    @property
    def size(self):
        return self._size

    @property
    def replayable(self):
        return False

    @property
    def spent(self):
        return self._spent

    # From an offset, the bytes before it are read and dropped: a stream
    # cannot seek, and is read once either way.
    def open_at(self, ctx, offset):
        if self._spent:
            raise ctx.make_error("binary_source_spent", "A stream source is read once, and this "
                                 "one has been: build a new one to send it again.")
        self._spent = True
        return self._read(ctx, offset)

    # A request that never read this source still lets the caller's go.
    def release(self):
        if self._spent:
            return
        self._spent = True
        _let_go(self._stream)

    def _read(self, ctx, offset):
        count = 0
        last = None
        ended = False
        chunks = _chunks(self._stream)
        try:
            while True:
                try:
                    chunk = next(chunks)
                except StopIteration:
                    break
                except Exception as err:
                    ended = True
                    made = ctx.make_error("binary_source_refused", "The stream source failed while "
                                          "it was sent (" + error_name(err) + ").")
                    made.__cause__ = err
                    raise made from err
                count += len(chunk)
                if self._size is not None and self._size < count:
                    raise ctx.make_error("binary_source_refused", "A stream source gave more than the " +
                                         str(self._size) + " bytes it declared.")
                skip = max(0, offset - (count - len(chunk)))
                if skip < len(chunk):
                    rest = chunk if 0 == skip else chunk[skip:]
                    # A request is whole with the bytes declared, so the last go once
                    # the source has ended.
                    if count == self._size:
                        last = rest
                    else:
                        yield rest
            if last is not None:
                yield last
            ended = True
        finally:
            if not ended:
                _let_go(self._stream)
        if self._size is not None and count != self._size:
            raise ctx.make_error("binary_source_refused", "A stream source gave " + str(count) +
                                 " of the " + str(self._size) + " bytes it declared.")


# A caller's stream left before its end: closed, a file object and a
# generator alike.
def _let_go(stream):
    close = getattr(stream, "close", None)
    if callable(close):
        try:
            close()
        except Exception:
            pass


def _chunks(stream):
    read = getattr(stream, "read", None)
    if callable(read):
        while True:
            chunk = read(65536)
            if not chunk:
                return
            yield to_bytes(chunk)
    else:
        for chunk in stream:
            yield to_bytes(chunk)


# A download as it arrives, one chunk in memory. Its last read verifies the
# length and the digest; it does not resume. Iterate it, read() it, or use
# it in a `with` block, which closes it.
class BinaryReadStream:
    def __init__(self, chunks, transfer, cancel):
        self._chunks = chunks
        self._transfer = transfer
        self._cancel = cancel
        self._taken = False
        self._pending = b""

    @property
    def info(self):
        return self._transfer.get("info")

    def __iter__(self):
        if self._taken:
            return
        self._taken = True
        for chunk in self._chunks:
            yield chunk
        self._transfer["tick"](True)

    # With no size, the rest of the download, as a file's read() is.
    def read(self, size=-1):
        if not hasattr(self, "_iter"):
            self._iter = iter(self)
        if size is None or size < 0:
            out, self._pending = [self._pending], b""
            out.extend(self._iter)
            return b"".join(out)
        while not self._pending:
            try:
                self._pending = next(self._iter)
            except StopIteration:
                return b""
        if len(self._pending) <= size:
            out, self._pending = self._pending, b""
        else:
            out, self._pending = self._pending[:size], self._pending[size:]
        return out

    def close(self):
        self._taken = True
        self._cancel()

    def cancel(self):
        self.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
        return False


class _Sink:
    def __init__(self, write):
        self._write = write

    def write(self, chunk):
        self._write(chunk)

    def commit(self):
        pass

    def abort(self):
        pass


class _StreamPlugin:
    name = "stream"

    def source(self, ctx, stream, opts=None):
        return BinaryStreamSource(ctx, stream, opts)

    def readable(self, chunks, transfer, cancel):
        return BinaryReadStream(chunks, transfer, cancel)

    # Where pipe() writes: an object with write(), or a callable per chunk.
    # The caller's writer is theirs to close.
    def sink(self, ctx, target):
        write = getattr(target, "write", None)
        if callable(write):
            return _Sink(write)
        if callable(target):
            return _Sink(target)
        raise ctx.make_error("binary_sink_required",
                             "pipe() takes an object with write() or a callable.")


binary_stream = _StreamPlugin()
