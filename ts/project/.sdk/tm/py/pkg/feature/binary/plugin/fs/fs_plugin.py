# ProjectName SDK binary feature: the fs plugin, for path sources and the
# files a download is saved into. It is the only code in the SDK that opens
# a file.

from __future__ import annotations
import errno
import os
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

    def open(self, ctx):
        return self._read(ctx)

    # The open never blocks, so a FIFO put in its place is refused rather
    # than waited on, and what is checked is the file opened.
    def _read(self, ctx):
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
            left = self._size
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


# A temporary file beside the destination, owner-only and created afresh,
# moved into place whole or removed. Where the platform has no file mode
# (Windows) the mode is ignored and the exclusive creation still holds.
class _FileSink:
    def __init__(self, ctx, file, overwrite):
        self._ctx = ctx
        self._file = file
        self._overwrite = overwrite
        self._part = os.path.join(os.path.dirname(file), "." + cut_utf8(os.path.basename(file), 232) + "." +
                                  secrets.token_hex(8) + ".part")
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
        try:
            self._fd = os.open(self._part, flags, 0o600)
        except (OSError, ValueError) as err:
            raise _failed(ctx, "binary_path_refused", "The partial file cannot be created", err) from err

    def write(self, chunk):
        view = memoryview(chunk)
        try:
            while view:
                written = os.write(self._fd, view)
                view = view[written:]
        except (OSError, ValueError) as err:
            raise _failed(self._ctx, "binary_path_refused", "The download cannot be written",
                          err) from err

    def commit(self):
        try:
            os.fsync(self._fd)
        except (OSError, ValueError) as err:
            self._close()
            self._remove()
            raise _failed(self._ctx, "binary_path_refused", "The download cannot be written",
                          err) from err
        self._close()
        try:
            self._place()
        except (OSError, ValueError) as err:
            self._remove()
            raise _failed(self._ctx, "binary_path_refused", "The download cannot be moved into place",
                          err) from err
        except BaseException:
            self._remove()
            raise

    # No clobber by default: a hard link fails where the destination exists.
    # Where links are not supported, the check and the rename stand in.
    def _place(self):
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
        self._remove()

    def abort(self):
        self._close()
        self._remove()

    def _close(self):
        if self._fd is not None:
            fd, self._fd = self._fd, None
            os.close(fd)

    def _remove(self):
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

    def sink(self, ctx, file, overwrite):
        return _FileSink(ctx, file, overwrite)


binary_fs = _FsPlugin()
