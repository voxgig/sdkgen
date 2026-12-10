# ProjectName SDK binary feature: the fs plugin, for path sources and the
# files a download is saved into. It is the only code in the SDK that opens
# a file.

from __future__ import annotations
import base64
import errno
import hashlib
import os
import re
import secrets
import stat as statmod

from projectname_sdk.core.binary_source import BinarySourceBase
from projectname_sdk.utility.transfer import cut_utf8, error_name


CHUNK = 65536

# Windows has no such flag: there a source's size is what binds it.
_NONBLOCK = getattr(os, "O_NONBLOCK", 0)

# Where a hard link cannot be made: the rename fallback.
_NO_LINK = (errno.EPERM, errno.ENOTSUP, errno.EOPNOTSUPP, errno.EXDEV, errno.ENOSYS, errno.EACCES)


# A local file the caller named in their own code. The only reader of a
# path in the SDK: a string anywhere else is content.
class BinaryPathSource(BinarySourceBase):
    kind = "path"

    def __init__(self, ctx, path, opts=None):
        opts = dict(opts) if isinstance(opts, dict) else {}
        if not isinstance(path, str) or "" == path:
            raise ctx.make_error("binary_source_refused", "binary.path() takes the path of a file.")
        if not isinstance(opts.get("name"), str):
            opts["name"] = os.path.basename(path)
        super().__init__(opts)
        try:
            info = os.stat(path)
        except (OSError, ValueError):
            raise ctx.make_error("binary_source_refused",
                                 "The file given to binary.path() cannot be read.") from None
        if not statmod.S_ISREG(info.st_mode):
            raise ctx.make_error("binary_source_refused", "The path given to binary.path() is not a file.")
        self._path = path
        self._size = info.st_size
        self._id = info

    @property
    def size(self):
        return self._size

    def open_at(self, ctx, offset):
        return self._read(ctx, offset)

    # The open never blocks, so a FIFO put in its place is refused rather
    # than waited on, and what is checked is the file opened.
    def _read(self, ctx, offset):
        def changed():
            return ctx.make_error("binary_source_refused", "The file given to binary.path() "
                                  "changed size since it was named.")
        try:
            fd = os.open(self._path, os.O_RDONLY | _NONBLOCK | getattr(os, "O_BINARY", 0))
        except (OSError, ValueError) as err:
            raise _failed(ctx, "binary_source_refused",
                          "The file given to binary.path() cannot be opened", err) from err
        with os.fdopen(fd, "rb") as file:
            info = os.fstat(fd)
            if not statmod.S_ISREG(info.st_mode) or not os.path.samestat(info, self._id):
                raise ctx.make_error("binary_source_refused", "The path given to binary.path() is "
                                     "no longer the file it named.")
            if info.st_size != self._size:
                raise changed()
            left = self._size - offset
            file.seek(offset)
            while 0 < left:
                try:
                    chunk = file.read(min(CHUNK, left))
                except (OSError, ValueError) as err:
                    raise _failed(ctx, "binary_source_refused",
                                  "The file given to binary.path() cannot be read", err) from err
                if not chunk:
                    raise changed()
                left -= len(chunk)
                yield chunk


# A file system failure as the SDK's own error, named by its errno alone:
# a platform message holds the path. The cause is kept, unserialised.
def _failed(ctx, code, what, err):
    made = ctx.make_error(code, what + " (" + error_name(err) + ").")
    made.__cause__ = err
    return made


def _exists(ctx):
    return ctx.make_error("binary_exists", "The destination exists; pass overwrite: True to replace it.")


# Where the platform has no such flag (Windows) the name is held to the
# file opened instead.
_NOFOLLOW = getattr(os, "O_NOFOLLOW", 0)

_PART_TAIL = re.compile(r"[0-9a-f]{16}\.part")


def _part_prefix(file):
    return "." + cut_utf8(os.path.basename(file), 232) + "."


# A platform with no inode number reports 0: that counts as the same file.
def _same_file(a, b):
    return 0 == a.st_ino or 0 == b.st_ino or (a.st_dev == b.st_dev and a.st_ino == b.st_ino)


# Windows has no positioned write: there the offset is set before each write.
def _write_at(fd, view, position):
    if hasattr(os, "pwrite"):
        return os.pwrite(fd, view, position)
    os.lseek(fd, position, os.SEEK_SET)
    return os.write(fd, view)


def _read_at(fd, size, position):
    if hasattr(os, "pread"):
        return os.pread(fd, size, position)
    os.lseek(fd, position, os.SEEK_SET)
    return os.read(fd, size)


# The partial a resume token names, opened and checked on the open handle.
class _Kept:
    def __init__(self, part, fd, info, hasher):
        self.part = part
        self.fd = fd
        self.id = info
        self.size = info.st_size
        self.hash = hasher

    def close(self):
        if self.fd is not None:
            fd, self.fd = self.fd, None
            try:
                os.close(fd)
            except OSError:
                pass


# The partial a resume token names, opened before any request and checked
# on the open handle: this destination's own, never through a link, a
# regular file with one name, of the process's user, holding exactly the
# bytes the token binds. Everything after uses the handle.
def _resume_part(ctx, file, token):
    def refused(why):
        return ctx.make_error("binary_resume_invalid", "The resume token does not fit this "
                              "download: " + why + ".")
    name = token.get("part")
    prefix = _part_prefix(file)
    # Stricter than the reference's pattern: the rest after this
    # destination's prefix is the random tail and nothing else, so a
    # partial of "k.bin" is never taken for a destination "k".
    if not isinstance(name, str) or not name.startswith(prefix) or \
            _PART_TAIL.fullmatch(name[len(prefix):]) is None:
        raise refused("it names no partial file of this destination")
    part = os.path.join(os.path.dirname(file), name)
    try:
        fd = os.open(part, os.O_RDWR | _NOFOLLOW | getattr(os, "O_BINARY", 0))
    except (OSError, ValueError) as err:
        raise refused("its partial file cannot be opened (" + error_name(err) + ")") from None
    kept = _Kept(part, fd, os.fstat(fd), None)
    try:
        info = kept.id
        uid = os.getuid() if hasattr(os, "getuid") else None
        if not statmod.S_ISREG(info.st_mode) or 1 != info.st_nlink or \
                (uid is not None and uid != info.st_uid):
            raise refused("its partial file is not a file of this download alone")
        try:
            named = os.lstat(part)
        except OSError:
            named = None
        if named is None or statmod.S_ISLNK(named.st_mode) or not _same_file(named, info):
            raise refused("its partial file is not a file of this download alone")
        if info.st_size != token.get("offset"):
            raise refused("its partial file holds " + str(info.st_size) + " bytes, not " +
                          str(token.get("offset")))
        hasher = hashlib.sha256()
        at = 0
        while at < info.st_size:
            chunk = _read_at(fd, min(CHUNK, info.st_size - at), at)
            if not chunk:
                break
            hasher.update(chunk)
            at += len(chunk)
        if base64.b64encode(hasher.digest()).decode("ascii") != token.get("sha256"):
            raise refused("its partial file does not hold the bytes it was kept with")
        kept.hash = hasher
        return kept
    except BaseException:
        kept.close()
        raise


# A temporary file beside the destination, owner-only and created afresh,
# or a kept partial already opened, moved into place whole or removed, or
# kept for a later resume. A running SHA-256 of what it holds binds a
# token. Where the platform has no file mode (Windows) the mode is ignored
# and the exclusive creation still holds.
class _FileSink:
    def __init__(self, ctx, file, overwrite, kept=None):
        self._ctx = ctx
        self._file = file
        self._overwrite = overwrite
        self._kept = kept
        if kept is not None:
            self._part = kept.part
            self._fd = kept.fd
            self._id = kept.id
            self._hash = kept.hash
            self._position = kept.size
        else:
            self._part = os.path.join(os.path.dirname(file), _part_prefix(file) +
                                      secrets.token_hex(8) + ".part")
            flags = os.O_RDWR | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
            try:
                self._fd = os.open(self._part, flags, 0o600)
            except (OSError, ValueError) as err:
                raise _failed(ctx, "binary_path_refused", "The partial file cannot be created",
                              err) from err
            try:
                self._id = os.fstat(self._fd)
            except OSError as err:
                self._close()
                self._remove()
                raise _failed(ctx, "binary_path_refused", "The partial file cannot be created",
                              err) from err
            self._hash = hashlib.sha256()
            self._position = 0
        self.part = os.path.basename(self._part)

    def size(self):
        return self._position

    def write(self, chunk):
        view = memoryview(chunk)
        start = self._position
        try:
            while view:
                written = _write_at(self._fd, view, self._position)
                view = view[written:]
                self._position += written
        except (OSError, ValueError) as err:
            # A chunk is kept whole or not at all; a partial that cannot be cut
            # back keeps the position of what it holds.
            if start < self._position:
                try:
                    os.ftruncate(self._fd, start)
                    self._position = start
                except (OSError, ValueError):
                    pass
            raise _failed(self._ctx, "binary_path_refused", "The download cannot be written",
                          err) from err
        self._hash.update(chunk)

    def truncate(self):
        os.ftruncate(self._fd, 0)
        self._position = 0
        self._hash = hashlib.sha256()

    def sha256(self):
        return base64.b64encode(self._hash.copy().digest()).decode("ascii")

    # The partial's bytes so far, for a digest carried over from a token.
    def read(self):
        at = 0
        while at < self._position:
            chunk = _read_at(self._fd, min(CHUNK, self._position - at), at)
            if not chunk:
                return
            at += len(chunk)
            yield chunk

    def keep(self):
        try:
            os.fsync(self._fd)
        except (OSError, ValueError):
            pass
        self._close()

    def commit(self):
        try:
            os.fsync(self._fd)
            self._close()
        except (OSError, ValueError) as err:
            self.abort()
            raise _failed(self._ctx, "binary_path_refused", "The download cannot be written",
                          err) from err
        try:
            self._place()
        except (OSError, ValueError) as err:
            self._remove()
            raise _failed(self._ctx, "binary_path_refused", "The download cannot be moved into place",
                          err) from err
        except BaseException:
            self._remove()
            raise

    # Only the file this sink wrote is ever moved into place or removed.
    def _ours(self, path):
        try:
            now = os.lstat(path)
        except OSError:
            return False
        return statmod.S_ISREG(now.st_mode) and _same_file(now, self._id)

    def _replaced(self):
        return self._ctx.make_error("binary_path_refused" if self._kept is None else
                                    "binary_resume_invalid",
                                    "The partial file was replaced while it was written.")

    def _place(self):
        if not self._ours(self._part):
            raise self._replaced()
        self._move()
        if not self._ours(self._file):
            try:
                os.unlink(self._file)
            except OSError:
                pass
            raise self._replaced()

    # No clobber by default: a hard link fails where the destination exists.
    # Where links are not supported, the check and the rename stand in.
    def _move(self):
        if self._overwrite:
            try:
                info = os.lstat(self._file)
                if not statmod.S_ISREG(info.st_mode):
                    raise self._ctx.make_error("binary_path_refused",
                                               "The destination became a link or a directory.")
            except FileNotFoundError:
                pass
            os.replace(self._part, self._file)
            return
        try:
            os.link(self._part, self._file)
        except FileExistsError:
            raise _exists(self._ctx) from None
        except OSError as err:
            if err.errno not in _NO_LINK:
                raise
            if os.path.lexists(self._file):
                raise _exists(self._ctx) from None
            os.rename(self._part, self._file)
            return
        self._unlink()

    def abort(self):
        self._close()
        self._remove()

    def _close(self):
        if self._fd is not None:
            fd, self._fd = self._fd, None
            if self._kept is not None:
                self._kept.fd = None
            os.close(fd)

    def _remove(self):
        if self._ours(self._part):
            self._unlink()

    def _unlink(self):
        try:
            os.unlink(self._part)
        except OSError:
            pass


class _FsPlugin:
    name = "fs"

    def source(self, ctx, path, opts=None):
        return BinaryPathSource(ctx, path, opts)

    # The caller's destination, checked before any request: a link, a
    # directory or a special file there is refused, and an existing file is
    # kept unless overwrite.
    def target(self, ctx, path, overwrite):
        if not isinstance(path, str) or "" == path:
            raise ctx.make_error("binary_path_refused", "save() takes the path of the file to write.")
        file = os.path.abspath(path)
        try:
            parent = os.stat(os.path.dirname(file))
        except (OSError, ValueError) as err:
            raise _failed(ctx, "binary_path_refused", "The destination's directory cannot be used",
                          err) from err
        if not statmod.S_ISDIR(parent.st_mode):
            raise ctx.make_error("binary_path_refused", "The destination's directory is not a directory.")
        try:
            info = os.lstat(file)
        except FileNotFoundError:
            return file
        except (OSError, ValueError) as err:
            raise _failed(ctx, "binary_path_refused", "The destination cannot be inspected", err) from err
        if not statmod.S_ISREG(info.st_mode):
            what = "link" if statmod.S_ISLNK(info.st_mode) else \
                "directory" if statmod.S_ISDIR(info.st_mode) else "special file"
            raise ctx.make_error("binary_path_refused", "The destination is a " + what +
                                 ", which a download never writes through.")
        if not overwrite:
            raise _exists(ctx)
        return file

    def directory(self, ctx, directory):
        try:
            real = os.path.realpath(str(directory), strict=True)
            if os.path.isdir(real):
                return real
        except OSError:
            pass
        raise ctx.make_error("binary_path_refused", "save_into() takes an existing directory.")

    # A name joined to the directory, which the result must stay inside.
    def inside(self, ctx, directory, name):
        file = os.path.abspath(os.path.join(directory, name))
        rel = os.path.relpath(file, directory)
        if "." == rel or rel.startswith("..") or os.path.isabs(rel) or os.sep in rel:
            raise ctx.make_error("binary_path_refused", "The file name does not stay inside the directory.")
        return file

    def resume_part(self, ctx, file, token):
        return _resume_part(ctx, file, token)

    def sink(self, ctx, file, overwrite, kept=None):
        return _FileSink(ctx, file, overwrite, kept)


binary_fs = _FsPlugin()
