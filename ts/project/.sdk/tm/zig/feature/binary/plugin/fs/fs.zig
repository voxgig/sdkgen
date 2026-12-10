// The binary feature's fs plugin: path sources, save and saveInto, atomic
// writes. The only code in the SDK that opens a file: a string anywhere else
// is content.

const std = @import("std");
const builtin = @import("builtin");
const h = @import("../../../../core/helpers.zig");
const errmod = @import("../../../../core/error.zig");
const binary = @import("../../../../core/binary.zig");
const feature = @import("../../../binary.zig");
const control = @import("../../../../core/control.zig");

const Dir = std.Io.Dir;
const File = std.Io.File;
const Path = std.fs.path;
const SdkError = errmod.ProjectNameError;
const Res = binary.Res;

// Owner-only where the platform has modes; Windows has none.
const OWNER_ONLY: File.Permissions = if (builtin.os.tag == .windows) .default_file else @enumFromInt(0o600);

fn mk(code: []const u8, msg: []const u8) *SdkError {
    return SdkError.make(code, msg);
}

fn changed() *SdkError {
    return mk("binary_source_refused", "The file given to binary.path() changed size since it was named.");
}

fn exists() *SdkError {
    return mk("binary_exists", "The destination exists; pass overwrite: true to replace it.");
}

// A file system failure named by its errno alone: a platform message holds
// the path.
fn errnoName(e: anyerror) []const u8 {
    return switch (e) {
        error.FileNotFound => "ENOENT",
        error.AccessDenied, error.PermissionDenied => "EACCES",
        error.NotDir => "ENOTDIR",
        error.IsDir => "EISDIR",
        error.NameTooLong => "ENAMETOOLONG",
        error.SymLinkLoop => "ELOOP",
        error.PathAlreadyExists => "EEXIST",
        error.NoSpaceLeft => "ENOSPC",
        error.ReadOnlyFileSystem => "EROFS",
        else => @errorName(e),
    };
}

fn failed(code: []const u8, what: []const u8, e: anyerror) *SdkError {
    return mk(code, std.fmt.allocPrint(h.A(), "{s} ({s}).", .{ what, errnoName(e) }) catch what);
}

// A local file the caller named in their own code, sized and identified
// when named.
const PathContent = struct {
    path: []const u8,
    size: u64,
    inode: ?File.INode = null,
    file: ?File = null,
    left: u64 = 0,
    at: u64 = 0,
    // The reader each open made, so a request that ends early closes it.
    reader: ?*PathContent = null,

    // The open file is what is checked. std.Io opens no file without
    // blocking, so the path's kind is checked just before the open: a FIFO
    // put there between the two can still block it.
    fn open(p: *anyopaque) binary.OpenResult {
        return openAt(p, 0);
    }

    // Read at a position from `offset`, which every platform std.Io serves.
    fn openAt(p: *anyopaque, offset: u64) binary.OpenResult {
        const self: *PathContent = @ptrCast(@alignCast(p));
        const io = h.IO();
        const gone = mk("binary_source_refused", "The path given to binary.path() is no longer the file it named.");
        if (Dir.cwd().statFile(io, self.path, .{})) |st| {
            if (st.kind != .file) return .{ .err = gone };
        } else |_| {}
        const file = Dir.cwd().openFile(io, self.path, .{ .allow_directory = false }) catch |e|
            return .{ .err = failed("binary_source_refused", "The file given to binary.path() cannot be opened", e) };
        const stat = file.stat(io) catch |e| {
            file.close(io);
            return .{ .err = failed("binary_source_refused", "The file given to binary.path() cannot be read", e) };
        };
        if (stat.kind != .file or (self.inode != null and stat.inode != self.inode.?)) {
            file.close(io);
            return .{ .err = gone };
        }
        if (stat.size != self.size) {
            file.close(io);
            return .{ .err = changed() };
        }
        const reader = h.A().create(PathContent) catch unreachable;
        const at = @min(offset, self.size);
        reader.* = .{ .path = self.path, .size = self.size, .file = file, .left = self.size - at, .at = at };
        if (self.reader) |prev| close(@ptrCast(prev));
        self.reader = reader;
        return .{ .ok = .{ .ptr = @ptrCast(reader), .readFn = read, .closeFn = close } };
    }

    fn close(p: *anyopaque) void {
        const self: *PathContent = @ptrCast(@alignCast(p));
        if (self.file) |f| f.close(h.IO());
        self.file = null;
    }

    fn release(p: *anyopaque) void {
        const self: *PathContent = @ptrCast(@alignCast(p));
        if (self.reader) |r| close(@ptrCast(r));
        self.reader = null;
    }

    // Exactly the stat'd size, or the source changed under the transfer.
    fn read(p: *anyopaque, buf: []u8) binary.ReadResult {
        const self: *PathContent = @ptrCast(@alignCast(p));
        const io = h.IO();
        if (0 == buf.len) return .{ .n = 0 };
        const file = self.file orelse return .{ .n = 0 };
        if (0 == self.left) {
            close(p);
            return .{ .n = 0 };
        }
        const want: usize = @intCast(@min(@as(u64, buf.len), @min(self.left, 65536)));
        const n = file.readPositional(io, &.{buf[0..want]}, self.at) catch |e| {
            close(p);
            return .{ .err = failed("binary_source_refused", "The file given to binary.path() cannot be read", e) };
        };
        if (0 == n) {
            close(p);
            return .{ .err = changed() };
        }
        self.left -= n;
        self.at += n;
        return .{ .n = n };
    }
};

fn source(path: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(binary.BinarySource) {
    if (0 == path.len) return .{ .err = mk("binary_source_refused", "binary.path() takes the path of a file.") };
    const stat = Dir.cwd().statFile(h.IO(), path, .{}) catch
        return .{ .err = mk("binary_source_refused", "The file given to binary.path() cannot be read.") };
    if (stat.kind != .file) return .{ .err = mk("binary_source_refused", "The path given to binary.path() is not a file.") };
    const content = h.A().create(PathContent) catch unreachable;
    // Windows reports no inode: there only the size holds the source.
    const inode: ?File.INode = if (builtin.os.tag == .windows) null else stat.inode;
    content.* = .{ .path = h.A().dupe(u8, path) catch path, .size = stat.size, .inode = inode };
    var src = binary.BinarySource.bytes("", name orelse Path.basename(path), ty);
    src.content = .{
        .ptr = @ptrCast(content),
        .kind = "path",
        .size = stat.size,
        .replayable = true,
        .openFn = PathContent.open,
        .openAtFn = PathContent.openAt,
        .releaseFn = PathContent.release,
    };
    return .{ .ok = src };
}

// A link, a directory or a special file there is refused, and an existing
// file is kept unless overwrite.
fn target(path: []const u8, overwrite: bool) Res([]const u8) {
    if (0 == path.len) return .{ .err = mk("binary_path_refused", "save() takes the path of the file to write.") };
    // std.Io treats a name past the limit as its own bug and panics in a
    // debug build: a long name is refused before any call sees it.
    var names = std.mem.splitAny(u8, path, "/\\");
    while (names.next()) |name| {
        if (255 < name.len) return .{ .err = failed("binary_path_refused", "The destination cannot be inspected", error.NameTooLong) };
    }
    const parent = Path.dirname(path) orelse ".";
    const dir = Dir.cwd().statFile(h.IO(), parent, .{}) catch |e|
        return .{ .err = failed("binary_path_refused", "The destination's directory cannot be used", e) };
    if (dir.kind != .directory) return .{ .err = mk("binary_path_refused", "The destination's directory is not a directory.") };
    const stat = Dir.cwd().statFile(h.IO(), path, .{ .follow_symlinks = false }) catch |e| switch (e) {
        error.FileNotFound => return .{ .ok = path },
        else => return .{ .err = failed("binary_path_refused", "The destination cannot be inspected", e) },
    };
    if (stat.kind != .file) {
        const what = switch (stat.kind) {
            .sym_link => "link",
            .directory => "directory",
            else => "special file",
        };
        return .{ .err = mk("binary_path_refused", std.fmt.allocPrint(h.A(), "The destination is a {s}, which a download never writes through.", .{what}) catch "") };
    }
    if (!overwrite) return .{ .err = exists() };
    return .{ .ok = path };
}

fn directory(dir: []const u8) Res([]const u8) {
    const refused: Res([]const u8) = .{ .err = mk("binary_path_refused", "saveInto() takes an existing directory.") };
    const real = Dir.cwd().realPathFileAlloc(h.IO(), dir, h.A()) catch return refused;
    const stat = Dir.cwd().statFile(h.IO(), real, .{}) catch return refused;
    if (stat.kind != .directory) return refused;
    return .{ .ok = real };
}

// A name joined to the directory, which the result must stay inside.
fn inside(dir: []const u8, name: []const u8) Res([]const u8) {
    const single = 0 < name.len and std.mem.indexOfAny(u8, name, "/\\") == null and
        !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..");
    if (!single) return .{ .err = mk("binary_path_refused", "The file name does not stay inside the directory.") };
    return .{ .ok = Path.join(h.A(), &.{ dir, name }) catch name };
}

// The base inside a partial's name is cut so the whole fits a file system's
// name limit, never inside a UTF-8 sequence.
const PART_BASE_MAX: usize = 232;

fn partBase(base: []const u8) []const u8 {
    if (base.len <= PART_BASE_MAX) return base;
    var end: usize = PART_BASE_MAX;
    while (0 < end and 0x80 == (base[end] & 0xC0)) end -= 1;
    return base[0..end];
}

// The start of every partial of a destination.
fn partPrefix(file: []const u8) []const u8 {
    return std.fmt.allocPrint(h.A(), ".{s}.", .{partBase(Path.basename(file))}) catch "";
}

fn partName(file: []const u8) []const u8 {
    var bytes: [8]u8 = undefined;
    h.IO().randomSecure(&bytes) catch @panic("no source of random bytes for a partial file name");
    const hex = std.fmt.bytesToHex(bytes, .lower);
    const dir = Path.dirname(file) orelse ".";
    const name = std.fmt.allocPrint(h.A(), "{s}{s}.part", .{ partPrefix(file), &hex }) catch "";
    return Path.join(h.A(), &.{ dir, name }) catch name;
}

// What follows a destination's prefix in its partial's name.
fn partTail(tail: []const u8) bool {
    if (tail.len != 16 + ".part".len or !std.mem.endsWith(u8, tail, ".part")) return false;
    for (tail[0..16]) |c| {
        if (!std.ascii.isDigit(c) and !('a' <= c and c <= 'f')) return false;
    }
    return true;
}

// std reports no inode on Windows, and no device anywhere: a missing inode
// counts as the same file, and a partial lives in its destination's own
// directory, so the inode alone holds a name to its file.
fn idOf(stat: File.Stat) ?File.INode {
    return if (builtin.os.tag == .windows) null else stat.inode;
}

fn sameFile(a: ?File.INode, b: ?File.INode) bool {
    if (a == null or b == null) return true;
    return a.? == b.?;
}

// The user the open file belongs to is held to the process's own where std
// can tell: Linux, through statx on the handle. Elsewhere it is not checked.
fn ownedHere(file: File) bool {
    if (builtin.os.tag != .linux) return true;
    const linux = std.os.linux;
    var st: linux.Statx = undefined;
    const rc = linux.statx(file.handle, "", linux.AT.EMPTY_PATH, .{ .UID = true }, &st);
    if (linux.errno(rc) != .SUCCESS or !st.mask.UID) return true;
    return st.uid == linux.getuid();
}

const Sha256 = std.crypto.hash.sha2.Sha256;

fn sha256Of(hash: Sha256) []const u8 {
    var copy = hash;
    var out: [Sha256.digest_length]u8 = undefined;
    copy.final(&out);
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(out.len)) catch return "";
    return enc.encode(buf, &out);
}

// The partial a resume token names, opened before any request and checked on
// the open handle: this destination's own, never through a link, a regular
// file with one name, of the process's user, holding exactly the bytes the
// token binds. Everything after uses the handle.
const Kept = struct {
    part: []const u8,
    file: ?File,
    inode: ?File.INode,
    size: u64,
    hash: Sha256,

    fn close(p: *anyopaque) void {
        const self: *Kept = @ptrCast(@alignCast(p));
        if (self.file) |f| f.close(h.IO());
        self.file = null;
    }
};

fn resumePart(file: []const u8, token: *const control.ResumeToken) Res(feature.KeptPart) {
    const refused = struct {
        fn f(why: []const u8) Res(feature.KeptPart) {
            return .{ .err = mk("binary_resume_invalid", std.fmt.allocPrint(h.A(), "The resume token does not fit this download: {s}.", .{why}) catch why) };
        }
    }.f;
    const io = h.IO();
    const prefix = partPrefix(file);
    const name = token.part;
    if (!std.mem.startsWith(u8, name, prefix) or !partTail(name[prefix.len..])) {
        return refused("it names no partial file of this destination");
    }
    const part = Path.join(h.A(), &.{ Path.dirname(file) orelse ".", name }) catch name;
    const handle = Dir.cwd().openFile(io, part, .{ .mode = .read_write, .follow_symlinks = false, .allow_directory = false }) catch |e|
        return refused(std.fmt.allocPrint(h.A(), "its partial file cannot be opened ({s})", .{errnoName(e)}) catch "");
    var kept: ?*Kept = h.A().create(Kept) catch unreachable;
    kept.?.* = .{ .part = part, .file = handle, .inode = null, .size = 0, .hash = Sha256.init(.{}) };
    defer if (kept) |k| Kept.close(@ptrCast(k));
    const alone = "its partial file is not a file of this download alone";
    const stat = handle.stat(io) catch return refused(alone);
    if (stat.kind != .file or 1 != stat.nlink or !ownedHere(handle)) return refused(alone);
    // Where the open cannot refuse a link, the name is held to the file that
    // was opened.
    const named = Dir.cwd().statFile(io, part, .{ .follow_symlinks = false }) catch return refused(alone);
    if (named.kind != .file or !sameFile(idOf(named), idOf(stat))) return refused(alone);
    if (stat.size != token.offset) {
        return refused(std.fmt.allocPrint(h.A(), "its partial file holds {d} bytes, not {d}", .{ stat.size, token.offset }) catch "");
    }
    var hash = Sha256.init(.{});
    var buf: [65536]u8 = undefined;
    var at: u64 = 0;
    while (at < stat.size) {
        const want: usize = @intCast(@min(@as(u64, buf.len), stat.size - at));
        const n = handle.readPositional(io, &.{buf[0..want]}, at) catch return refused(alone);
        if (0 == n) break;
        hash.update(buf[0..n]);
        at += n;
    }
    if (!std.mem.eql(u8, sha256Of(hash), token.sha256)) return refused("its partial file does not hold the bytes it was kept with");
    const out = kept.?;
    out.inode = idOf(stat);
    out.size = stat.size;
    out.hash = hash;
    kept = null;
    return .{ .ok = .{ .ptr = @ptrCast(out), .close = Kept.close } };
}

fn writeAt(file: File, bytes: []const u8, at: u64) anyerror!usize {
    if (feature.file_write) |call| return call(file, bytes, at);
    return file.writePositional(h.IO(), &.{bytes}, at);
}

fn setLength(file: File, len: u64) anyerror!void {
    if (feature.file_truncate) |call| return call(file, len);
    return file.setLength(h.IO(), len);
}

// A temporary file beside the destination, owner-only and created afresh, or
// a kept partial already opened, moved into place whole or removed, or kept
// for a later resume. Writes are positioned; a running SHA-256 of what it
// holds binds a token.
const PartSink = struct {
    file: ?File,
    part: []const u8,
    target: []const u8,
    overwrite: bool,
    inode: ?File.INode,
    resumed: bool,
    position: u64,
    hash: Sha256,

    fn of(p: *anyopaque) *PartSink {
        return @ptrCast(@alignCast(p));
    }

    fn write(p: *anyopaque, chunk: []const u8) ?*SdkError {
        const self = of(p);
        const file = self.file orelse return null;
        const start = self.position;
        var at: usize = 0;
        while (at < chunk.len) {
            const n = writeAt(file, chunk[at..], self.position) catch |e| {
                // A chunk is kept whole or not at all; a partial that cannot
                // be cut back keeps the position of what it holds.
                if (start < self.position) {
                    if (setLength(file, start)) |_| {
                        self.position = start;
                    } else |_| {}
                }
                return failed("binary_path_refused", "The download cannot be written", e);
            };
            at += n;
            self.position += n;
        }
        self.hash.update(chunk);
        return null;
    }

    fn truncate(p: *anyopaque) ?*SdkError {
        const self = of(p);
        const file = self.file orelse return null;
        setLength(file, 0) catch |e| return failed("binary_path_refused", "The download cannot be written", e);
        self.position = 0;
        self.hash = Sha256.init(.{});
        return null;
    }

    // The partial's bytes so far, for a digest carried over from a token.
    fn read(p: *anyopaque, into: feature.Hasher) ?*SdkError {
        const self = of(p);
        const file = self.file orelse return null;
        var buf: [65536]u8 = undefined;
        var at: u64 = 0;
        while (at < self.position) {
            const want: usize = @intCast(@min(@as(u64, buf.len), self.position - at));
            const n = file.readPositional(h.IO(), &.{buf[0..want]}, at) catch |e| return failed("binary_path_refused", "The partial file cannot be read", e);
            if (0 == n) break;
            into.update(into.ptr, buf[0..n]);
            at += n;
        }
        return null;
    }

    fn partOf(p: *anyopaque) []const u8 {
        return Path.basename(of(p).part);
    }

    fn sizeOf(p: *anyopaque) u64 {
        return of(p).position;
    }

    fn sha256(p: *anyopaque) []const u8 {
        return sha256Of(of(p).hash);
    }

    fn keep(p: *anyopaque) void {
        const self = of(p);
        if (self.file) |file| {
            file.sync(h.IO()) catch {};
            file.close(h.IO());
        }
        self.file = null;
    }

    // Only the file this sink wrote is ever moved into place or removed.
    fn ours(self: *PartSink, path: []const u8) bool {
        const now = Dir.cwd().statFile(h.IO(), path, .{ .follow_symlinks = false }) catch return false;
        return now.kind == .file and sameFile(idOf(now), self.inode);
    }

    fn replaced(self: *PartSink) *SdkError {
        return mk(if (self.resumed) "binary_resume_invalid" else "binary_path_refused", "The partial file was replaced while it was written.");
    }

    fn place(self: *PartSink) ?*SdkError {
        if (!self.ours(self.part)) return self.replaced();
        if (self.move()) |e| return e;
        if (!self.ours(self.target)) {
            Dir.cwd().deleteFile(h.IO(), self.target) catch {};
            return self.replaced();
        }
        return null;
    }

    fn move(self: *PartSink) ?*SdkError {
        const io = h.IO();
        const cwd = Dir.cwd();
        if (self.overwrite) {
            if (cwd.statFile(io, self.target, .{ .follow_symlinks = false })) |stat| {
                if (stat.kind != .file) return mk("binary_path_refused", "The destination became a link or a directory.");
            } else |_| {}
            cwd.rename(self.part, cwd, self.target, io) catch |e| return failed("binary_path_refused", "The download cannot be moved into place", e);
            return null;
        }
        cwd.hardLink(self.part, cwd, self.target, io, .{}) catch |e| switch (e) {
            error.PathAlreadyExists => return exists(),
            // Where a hard link cannot be made: check, then rename.
            else => {
                if (cwd.statFile(io, self.target, .{ .follow_symlinks = false })) |_| {
                    return exists();
                } else |_| {}
                cwd.rename(self.part, cwd, self.target, io) catch |re| return failed("binary_path_refused", "The download cannot be moved into place", re);
                return null;
            },
        };
        cwd.deleteFile(io, self.part) catch {};
        return null;
    }

    fn commit(p: *anyopaque) ?*SdkError {
        const self = of(p);
        const io = h.IO();
        if (self.file) |file| {
            file.sync(io) catch |e| return failed("binary_path_refused", "The download cannot be written", e);
            file.close(io);
            self.file = null;
        }
        return self.place();
    }

    fn abort(p: *anyopaque) void {
        const self = of(p);
        const io = h.IO();
        if (self.file) |file| file.close(io);
        self.file = null;
        if (self.ours(self.part)) Dir.cwd().deleteFile(io, self.part) catch {};
    }

    const kept_ops: feature.KeptOps = .{
        .part = partOf,
        .size = sizeOf,
        .truncate = truncate,
        .read = read,
        .keep = keep,
        .sha256 = sha256,
    };
};

fn sink(file: []const u8, overwrite: bool, kept: ?feature.KeptPart) Res(feature.ChunkSink) {
    const s = h.A().create(PartSink) catch unreachable;
    if (kept) |k| {
        const from: *Kept = @ptrCast(@alignCast(k.ptr));
        s.* = .{ .file = from.file, .part = from.part, .target = file, .overwrite = overwrite, .inode = from.inode, .resumed = true, .position = from.size, .hash = from.hash };
        // The sink owns the handle from here.
        from.file = null;
    } else {
        const part = partName(file);
        const handle = Dir.cwd().createFile(h.IO(), part, .{ .exclusive = true, .permissions = OWNER_ONLY, .read = true }) catch |e|
            return .{ .err = failed("binary_path_refused", "The partial file cannot be created", e) };
        const stat = handle.stat(h.IO()) catch |e| {
            handle.close(h.IO());
            Dir.cwd().deleteFile(h.IO(), part) catch {};
            return .{ .err = failed("binary_path_refused", "The partial file cannot be created", e) };
        };
        s.* = .{ .file = handle, .part = part, .target = file, .overwrite = overwrite, .inode = idOf(stat), .resumed = false, .position = 0, .hash = Sha256.init(.{}) };
    }
    return .{ .ok = .{ .ptr = @ptrCast(s), .write = PartSink.write, .commit = PartSink.commit, .abort = PartSink.abort, .kept = &PartSink.kept_ops } };
}

pub fn plugin() feature.FsPlugin {
    return .{
        .source = source,
        .target = target,
        .directory = directory,
        .inside = inside,
        .sink = sink,
        .resumePart = resumePart,
    };
}
