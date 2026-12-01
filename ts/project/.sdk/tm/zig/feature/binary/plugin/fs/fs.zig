// The binary feature's fs plugin: path sources, save and saveInto, atomic
// writes. The only code in the SDK that opens a file: a string anywhere else
// is content.

const std = @import("std");
const builtin = @import("builtin");
const h = @import("../../../../core/helpers.zig");
const errmod = @import("../../../../core/error.zig");
const binary = @import("../../../../core/binary.zig");
const feature = @import("../../../binary.zig");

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

// A local file the caller named in their own code, sized when named.
const PathContent = struct {
    path: []const u8,
    size: u64,
    file: ?File = null,
    left: u64 = 0,

    fn open(p: *anyopaque) binary.OpenResult {
        const self: *PathContent = @ptrCast(@alignCast(p));
        const io = h.IO();
        const file = Dir.cwd().openFile(io, self.path, .{}) catch
            return .{ .err = mk("binary_source_refused", "The file given to binary.path() cannot be read.") };
        const stat = file.stat(io) catch {
            file.close(io);
            return .{ .err = changed() };
        };
        if (stat.size != self.size) {
            file.close(io);
            return .{ .err = changed() };
        }
        const reader = h.A().create(PathContent) catch unreachable;
        reader.* = .{ .path = self.path, .size = self.size, .file = file, .left = self.size };
        return .{ .ok = .{ .ptr = @ptrCast(reader), .readFn = read } };
    }

    // Exactly the stat'd size, or the source changed under the transfer.
    fn read(p: *anyopaque, buf: []u8) binary.ReadResult {
        const self: *PathContent = @ptrCast(@alignCast(p));
        const io = h.IO();
        const file = self.file orelse return .{ .n = 0 };
        if (0 == self.left) {
            file.close(io);
            self.file = null;
            return .{ .n = 0 };
        }
        const want: usize = @intCast(@min(@as(u64, buf.len), @min(self.left, 65536)));
        const n = file.readStreaming(io, &.{buf[0..want]}) catch 0;
        if (0 == n) {
            file.close(io);
            self.file = null;
            return .{ .err = changed() };
        }
        self.left -= n;
        return .{ .n = n };
    }
};

fn source(path: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(binary.BinarySource) {
    if (0 == path.len) return .{ .err = mk("binary_source_refused", "binary.path() takes the path of a file.") };
    const stat = Dir.cwd().statFile(h.IO(), path, .{}) catch
        return .{ .err = mk("binary_source_refused", "The file given to binary.path() cannot be read.") };
    if (stat.kind != .file) return .{ .err = mk("binary_source_refused", "The path given to binary.path() is not a file.") };
    const content = h.A().create(PathContent) catch unreachable;
    content.* = .{ .path = h.A().dupe(u8, path) catch path, .size = stat.size };
    var src = binary.BinarySource.bytes("", name orelse Path.basename(path), ty);
    src.content = .{
        .ptr = @ptrCast(content),
        .kind = "path",
        .size = stat.size,
        .replayable = true,
        .openFn = PathContent.open,
    };
    return .{ .ok = src };
}

// A link, a directory or a special file there is refused, and an existing
// file is kept unless overwrite.
fn target(path: []const u8, overwrite: bool) Res([]const u8) {
    if (0 == path.len) return .{ .err = mk("binary_path_refused", "save() takes the path of the file to write.") };
    const stat = Dir.cwd().statFile(h.IO(), path, .{ .follow_symlinks = false }) catch |e| switch (e) {
        error.FileNotFound => return .{ .ok = path },
        else => return .{ .err = mk("binary_path_refused", "The destination cannot be inspected.") },
    };
    if (stat.kind != .file) {
        const what = switch (stat.kind) {
            .sym_link => "link",
            .directory => "directory",
            else => "special file",
        };
        return .{ .err = mk("binary_path_refused", std.fmt.allocPrint(h.A(),
            "The destination is a {s}, which a download never writes through.", .{what}) catch "") };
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

fn partName(file: []const u8) []const u8 {
    var bytes: [8]u8 = undefined;
    h.IO().randomSecure(&bytes) catch @panic("no source of random bytes for a partial file name");
    const hex = std.fmt.bytesToHex(bytes, .lower);
    const dir = Path.dirname(file) orelse ".";
    const name = std.fmt.allocPrint(h.A(), ".{s}.{s}.part", .{ partBase(Path.basename(file)), &hex }) catch "";
    return Path.join(h.A(), &.{ dir, name }) catch name;
}

// A temporary file beside the destination, created afresh, moved into place
// whole or removed.
const PartSink = struct {
    file: ?File,
    part: []const u8,
    target: []const u8,
    overwrite: bool,

    fn write(p: *anyopaque, chunk: []const u8) ?*SdkError {
        const self: *PartSink = @ptrCast(@alignCast(p));
        const file = self.file orelse return null;
        file.writeStreamingAll(h.IO(), chunk) catch return mk("binary_path_refused", "The file could not be written.");
        return null;
    }

    fn place(self: *PartSink) ?*SdkError {
        const io = h.IO();
        const cwd = Dir.cwd();
        if (self.overwrite) {
            if (cwd.statFile(io, self.target, .{ .follow_symlinks = false })) |stat| {
                if (stat.kind != .file) return mk("binary_path_refused", "The destination became a link or a directory.");
            } else |_| {}
            cwd.rename(self.part, cwd, self.target, io) catch return mk("binary_path_refused", "The file could not be placed.");
            return null;
        }
        cwd.hardLink(self.part, cwd, self.target, io, .{}) catch |e| switch (e) {
            error.PathAlreadyExists => return exists(),
            // Where a hard link cannot be made: check, then rename.
            else => {
                if (cwd.statFile(io, self.target, .{ .follow_symlinks = false })) |_| {
                    return exists();
                } else |_| {}
                cwd.rename(self.part, cwd, self.target, io) catch return mk("binary_path_refused", "The file could not be placed.");
                return null;
            },
        };
        cwd.deleteFile(io, self.part) catch {};
        return null;
    }

    fn commit(p: *anyopaque) ?*SdkError {
        const self: *PartSink = @ptrCast(@alignCast(p));
        const io = h.IO();
        if (self.file) |file| {
            file.sync(io) catch return mk("binary_path_refused", "The file could not be written.");
            file.close(io);
            self.file = null;
        }
        const placed = self.place();
        if (placed != null) Dir.cwd().deleteFile(io, self.part) catch {};
        return placed;
    }

    fn abort(p: *anyopaque) void {
        const self: *PartSink = @ptrCast(@alignCast(p));
        const io = h.IO();
        if (self.file) |file| file.close(io);
        self.file = null;
        Dir.cwd().deleteFile(io, self.part) catch {};
    }
};

fn sink(file: []const u8, overwrite: bool) Res(feature.ChunkSink) {
    const part = partName(file);
    const handle = Dir.cwd().createFile(h.IO(), part, .{ .exclusive = true, .permissions = OWNER_ONLY }) catch
        return .{ .err = mk("binary_path_refused", "The file could not be created.") };
    const s = h.A().create(PartSink) catch unreachable;
    s.* = .{ .file = handle, .part = part, .target = file, .overwrite = overwrite };
    return .{ .ok = .{ .ptr = @ptrCast(s), .write = PartSink.write, .commit = PartSink.commit, .abort = PartSink.abort } };
}

pub fn plugin() feature.FsPlugin {
    return .{
        .source = source,
        .target = target,
        .directory = directory,
        .inside = inside,
        .sink = sink,
    };
}
