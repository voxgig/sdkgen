// The binary feature: an entity's bytes moved through its binary handle,
// with ranges, conditional requests, verified downloads into memory or a
// plugin's sink, uploads from any source, progress and cancellation. Each
// call is one run of the entity's own operation. This target ships no
// transport: bodies move through system.fetch, as a function answering the
// next chunk each way. Its plugins reach it only through the generated table
// in binary/plugins.zig, so a trimmed one leaves nothing.

const std = @import("std");
const h = @import("../core/helpers.zig");
const types = @import("../core/types.zig");
const errmod = @import("../core/error.zig");
const binary = @import("../core/binary.zig");
const control = @import("../core/control.zig");
const response_mod = @import("../core/response.zig");
const sup = @import("support.zig");
const transfer = @import("../core/transfer.zig");
const utility = @import("../core/utility.zig");
const option = @import("../utility/option.zig");
pub const table = @import("binary/plugins.zig");
const session = @import("binary/session.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const SdkError = errmod.ProjectNameError;
const Response = response_mod.Response;
const Transfer = control.Transfer;
const TransferInfo = control.TransferInfo;
const BinaryCtrl = control.BinaryCtrl;
const ResumeToken = control.ResumeToken;
const BinaryCall = binary.BinaryCall;
const BinarySource = binary.BinarySource;
const Reader = binary.Reader;
const Res = binary.Res;

const PROGRESS_INTERVAL_MS: i64 = 100;

const DEFAULT_MAX_BYTES: u64 = 1073741824;

const CHUNK: usize = 65536;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn mk(code: []const u8, msg: []const u8) *SdkError {
    return SdkError.make(code, msg);
}

pub const StreamPlugin = struct {
    source: *const fn (reader: Reader, size: ?u64, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource),
};

pub const ChunkSink = struct {
    ptr: *anyopaque,
    write: *const fn (ptr: *anyopaque, chunk: []const u8) ?*SdkError,
    commit: *const fn (ptr: *anyopaque) ?*SdkError,
    abort: *const fn (ptr: *anyopaque) void,
    // A sink that can keep its partial for a later resume.
    kept: ?*const KeptOps = null,
};

pub const KeptOps = struct {
    // The partial's base name.
    part: *const fn (ptr: *anyopaque) []const u8,
    size: *const fn (ptr: *anyopaque) u64,
    truncate: *const fn (ptr: *anyopaque) ?*SdkError,
    // The partial's bytes so far, fed to a hasher.
    read: *const fn (ptr: *anyopaque, into: Hasher) ?*SdkError,
    // Closes the partial and leaves it in place.
    keep: *const fn (ptr: *anyopaque) void,
    // The base64 SHA-256 of what the partial holds.
    sha256: *const fn (ptr: *anyopaque) []const u8,
};

// The calls the fs plugin's sink writes and cuts its partial through: the
// platform's own where null, replaced only by this SDK's suite.
pub var file_write: ?*const fn (file: std.Io.File, bytes: []const u8, at: u64) anyerror!usize = null;
pub var file_truncate: ?*const fn (file: std.Io.File, len: u64) anyerror!void = null;

// A kept partial, opened and checked before any request; the sink made from
// it takes its handle, and `close` lets go of one no sink took.
pub const KeptPart = struct {
    ptr: *anyopaque,
    close: *const fn (ptr: *anyopaque) void,
};

pub const FsPlugin = struct {
    source: *const fn (path: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource),
    // The caller's destination, checked before any request.
    target: *const fn (path: []const u8, overwrite: bool) Res([]const u8),
    directory: *const fn (dir: []const u8) Res([]const u8),
    inside: *const fn (dir: []const u8, name: []const u8) Res([]const u8),
    sink: *const fn (file: []const u8, overwrite: bool, kept: ?KeptPart) Res(ChunkSink),
    resumePart: *const fn (file: []const u8, token: *const ResumeToken) Res(KeptPart),
};

pub const Hasher = struct {
    ptr: *anyopaque,
    update: *const fn (ptr: *anyopaque, chunk: []const u8) void,
    // The digest, base64.
    digest: *const fn (ptr: *anyopaque) []const u8,
};

pub const DigestPlugin = struct {
    hasher: *const fn (algorithm: []const u8) Hasher,
};

// The loop that resumes a broken save(), and the check of a caller's token.
pub const ResumePlugin = struct {
    check: *const fn (token: *const ResumeToken, call: BinaryCall, cleaned: []const control.MatchPair) Res(*ResumeToken),
    receive: *const fn (env: *const ResumeEnv, ctx: *Context, response: *Response, t: *Transfer, expect: Expect, out: ChunkSink) ?*SdkError,
};

// What the resume plugin needs of this module, as values, so the feature
// compiles without it.
pub const ResumeEnv = struct {
    core: *anyopaque,
    options: Value,
    digest: ?DigestPlugin,
    // An answer checked as a first answer is, into a sink.
    expect: *const fn (core: *anyopaque, ctx: *Context, response: *Response, t: *Transfer) Res(Expect),
    tokens: *binary.SlotTokens,
    entity: []const u8,
    matched: []const control.MatchPair,

    // The slot's last kept partial, a convenience: the call that kept it
    // also has it on its error.
    pub fn keepToken(self: *const ResumeEnv, token: ResumeToken) void {
        self.tokens.put(h.A(), token.slot, token) catch {};
    }

    // A call forgets the slot's token only when it is that call's own partial.
    pub fn dropToken(self: *const ResumeEnv, slot: []const u8, part: []const u8) void {
        const kept = self.tokens.get(slot) orelse return;
        if (std.mem.eql(u8, kept.part, part)) _ = self.tokens.remove(slot);
    }
};

// An upload session's wire dialect, over the answer's headers. Pinned to one
// revision by name: a later revision is a new plugin.
pub const SessionPlugin = struct {
    name: []const u8,
    dialect: []const u8,
    revision: []const u8,
    offsetHeaders: *const fn () []const [2][]const u8,
    appendHeaders: *const fn (offset: u64, length: u64, last: bool) []const [2][]const u8,
    offsetOf: *const fn (headers: Value) transfer.HeaderInt,
    sizeOf: *const fn (headers: Value) transfer.HeaderInt,
    limitOf: ?*const fn (headers: Value) ?u64 = null,
    completeOf: ?*const fn (headers: Value) ?bool = null,
};

pub const Plugins = struct {
    stream: ?StreamPlugin = null,
    fs: ?FsPlugin = null,
    digest: ?DigestPlugin = null,
    @"resume": ?ResumePlugin = null,
    session_tus: ?SessionPlugin = null,
    session_rufh: ?SessionPlugin = null,
};

// Unicode's format characters (category Cf), the bidirectional and
// zero-width ones among them; std has no category table.
const FORMAT_CHARS = [_][2]u21{
    .{ 0x00AD, 0x00AD },   .{ 0x0600, 0x0605 },   .{ 0x061C, 0x061C },   .{ 0x06DD, 0x06DD },   .{ 0x070F, 0x070F },
    .{ 0x0890, 0x0891 },   .{ 0x08E2, 0x08E2 },   .{ 0x180E, 0x180E },   .{ 0x200B, 0x200F },   .{ 0x202A, 0x202E },
    .{ 0x2060, 0x2064 },   .{ 0x2066, 0x206F },   .{ 0xFEFF, 0xFEFF },   .{ 0xFFF9, 0xFFFB },   .{ 0x110BD, 0x110BD },
    .{ 0x110CD, 0x110CD }, .{ 0x13430, 0x1343F }, .{ 0x1BCA0, 0x1BCA3 }, .{ 0x1D173, 0x1D17A }, .{ 0xE0001, 0xE0001 },
    .{ 0xE0020, 0xE007F },
};

// Controls (C0, C1), line and paragraph separators, format characters, and
// the characters a file system reserves.
fn unsafeChar(c: u21) bool {
    if (c <= 0x1f or (0x7f <= c and c <= 0x9f) or c == 0x2028 or c == 0x2029) return true;
    for (FORMAT_CHARS) |r| {
        if (r[0] <= c and c <= r[1]) return true;
    }
    return c < 0x80 and std.mem.indexOfScalar(u8, ":*?\"<>|", @intCast(c)) != null;
}

fn isSpace(c: u21) bool {
    return switch (c) {
        0x09...0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => true,
        else => false,
    };
}

// At most `max` bytes of UTF-8, never cut inside a character.
pub fn cut_utf8(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (0 < end and 0x80 == (text[end] & 0xC0)) end -= 1;
    return text[0..end];
}

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never a dotfile, `.` or `..`.
// A name that is not UTF-8 is no name.
pub fn safe_name(name: []const u8) ?[]const u8 {
    const at = std.mem.lastIndexOfAny(u8, name, "/\\");
    const last = if (at) |i| name[i + 1 ..] else name;
    const view = std.unicode.Utf8View.init(last) catch return null;
    var out: std.ArrayList(u8) = .empty;
    var it = view.iterator();
    while (it.nextCodepointSlice()) |cs| {
        const c = std.unicode.utf8Decode(cs) catch continue;
        if (!unsafeChar(c)) out.appendSlice(h.A(), cs) catch {};
    }
    var base = std.mem.trimEnd(u8, std.mem.trimStart(u8, out.items, "."), ". ");
    var blank = true;
    var bit = (std.unicode.Utf8View.init(base) catch return null).iterator();
    while (bit.nextCodepoint()) |c| {
        if (c != '.' and !isSpace(c)) blank = false;
    }
    if (blank) return null;
    const dot = std.mem.indexOfScalar(u8, base, '.') orelse base.len;
    const stem = std.ascii.allocLowerString(h.A(), base[0..dot]) catch base[0..dot];
    const reserved = std.mem.eql(u8, stem, "con") or std.mem.eql(u8, stem, "prn") or
        std.mem.eql(u8, stem, "aux") or std.mem.eql(u8, stem, "nul") or
        (4 == stem.len and (std.mem.startsWith(u8, stem, "com") or std.mem.startsWith(u8, stem, "lpt")) and
            std.ascii.isDigit(stem[3]));
    if (reserved) base = fmt("_{s}", .{base});
    return cut_utf8(base, 255);
}

fn percent_decode(text: []const u8) ?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '%') {
            if (text.len < i + 3 or !std.ascii.isHex(text[i + 1]) or !std.ascii.isHex(text[i + 2])) return null;
            out.append(h.A(), std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16) catch return null) catch {};
            i += 3;
        } else {
            out.append(h.A(), text[i]) catch {};
            i += 1;
        }
    }
    if (!std.unicode.utf8ValidateSlice(out.items)) return null;
    return out.items;
}

pub const Param = struct { name: []const u8, value: []const u8 };

// The parameters after a Content-Disposition type, by lowercased name: each
// value a token or a quoted string, so a quoted value never holds a
// parameter. The first of a repeated name counts.
pub fn disposition_params(field: []const u8) []const Param {
    var params: std.ArrayList(Param) = .empty;
    var at = std.mem.indexOfScalar(u8, field, ';');
    while (at) |semi_at| {
        const eq = std.mem.indexOfScalarPos(u8, field, semi_at + 1, '=') orelse break;
        if (std.mem.indexOfScalarPos(u8, field, semi_at + 1, ';')) |semi| {
            if (semi < eq) {
                at = semi;
                continue;
            }
        }
        const name = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, field[semi_at + 1 .. eq], " \t")) catch "";
        var i = eq + 1;
        while (i < field.len and (field[i] == ' ' or field[i] == '\t')) i += 1;
        var value: std.ArrayList(u8) = .empty;
        if (i < field.len and field[i] == '"') {
            i += 1;
            while (i < field.len and field[i] != '"') : (i += 1) {
                if (field[i] == '\\' and i + 1 < field.len) i += 1;
                value.append(h.A(), field[i]) catch {};
            }
            at = std.mem.indexOfScalarPos(u8, field, @min(i, field.len), ';');
        } else {
            at = std.mem.indexOfScalarPos(u8, field, @min(i, field.len), ';');
            value.appendSlice(h.A(), std.mem.trim(u8, field[@min(i, field.len)..(at orelse field.len)], " \t")) catch {};
        }
        var seen = false;
        for (params.items) |p| {
            if (std.mem.eql(u8, p.name, name)) seen = true;
        }
        if (!seen) params.append(h.A(), .{ .name = name, .value = value.items }) catch {};
    }
    return params.items;
}

fn param(params: []const Param, name: []const u8) ?[]const u8 {
    for (params) |p| {
        if (std.mem.eql(u8, p.name, name)) return p.value;
    }
    return null;
}

// An extended `filename*` wins over a plain `filename`, which stands in
// when the extended one does not decode as UTF-8.
pub fn disposition_name(field: []const u8) ?[]const u8 {
    const params = disposition_params(field);
    if (param(params, "filename*")) |ext| {
        if (6 <= ext.len and std.ascii.eqlIgnoreCase(ext[0..6], "utf-8'")) {
            if (std.mem.indexOfScalar(u8, ext[6..], '\'')) |q| {
                if (percent_decode(ext[6 + q + 1 ..])) |decoded| return safe_name(decoded);
            }
        }
    }
    return safe_name(param(params, "filename") orelse return null);
}

// A SHA-2 value that is not `:<base64>:` is invalid, never no digest.
pub const Offered = struct { algorithm: []const u8, value: []const u8, invalid: bool = false };

fn digestValue(text: []const u8) bool {
    if (text.len < 2 or text[0] != ':' or text[text.len - 1] != ':') return false;
    const inner = text[1 .. text.len - 1];
    if (0 == inner.len or 0 != inner.len % 4) return false;
    var pad: usize = 0;
    while (pad < inner.len and inner[inner.len - 1 - pad] == '=') pad += 1;
    if (2 < pad) return false;
    for (inner[0 .. inner.len - pad]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '/') return false;
    }
    return true;
}

// Digest fields: the strongest SHA-2 digest offered, if any. The last of a
// repeated algorithm counts.
pub fn offered_digest(field: []const u8) ?Offered {
    var sha256: ?[]const u8 = null;
    var sha512: ?[]const u8 = null;
    var items = std.mem.splitScalar(u8, field, ',');
    while (items.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        const alg = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, item[0..eq], " \t")) catch continue;
        const value = std.mem.trim(u8, item[eq + 1 ..], " \t");
        if (std.mem.eql(u8, alg, "sha-256")) sha256 = value;
        if (std.mem.eql(u8, alg, "sha-512")) sha512 = value;
    }
    for ([_]struct { []const u8, ?[]const u8 }{ .{ "sha-512", sha512 }, .{ "sha-256", sha256 } }) |pair| {
        if (pair[1]) |v| {
            if (!digestValue(v)) return .{ .algorithm = pair[0], .value = "", .invalid = true };
        }
    }
    if (sha512) |v| return .{ .algorithm = "sha-512", .value = v[1 .. v.len - 1] };
    if (sha256) |v| return .{ .algorithm = "sha-256", .value = v[1 .. v.len - 1] };
    return null;
}

fn header(headers: Value, name: []const u8) []const u8 {
    if (headers != .object) return "";
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) {
            return if (kv.value_ptr.* == .string) kv.value_ptr.*.string else h.scalar_str(kv.value_ptr.*);
        }
    }
    return "";
}

fn set_header(headers: Value, name: []const u8, value: []const u8) void {
    if (headers != .object) return;
    while (true) {
        var kit = headers.object.iterator();
        const named: ?[]const u8 = while (kit.next()) |kv| {
            if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) break kv.key_ptr.*;
        } else null;
        _ = headers.object.fetchOrderedRemove(named orelse break);
    }
    h.setp(headers, name, h.vstr(value));
}

fn range_header(range: control.ByteRange) []const u8 {
    return switch (range) {
        .last => |n| fmt("bytes=-{d}", .{n}),
        .span => |s| fmt("bytes={d}-{d}", .{ s.start, s.start + s.length - 1 }),
    };
}

fn whole(v: Value, min: i64) ?u64 {
    return switch (v) {
        .integer => |i| if (min <= i and i <= transfer.SAFE_MAX) @intCast(i) else null,
        .float => |f| if (std.math.isFinite(f) and @floor(f) == f and @as(f64, @floatFromInt(min)) <= f and f < 9007199254740992.0)
            @intFromFloat(f)
        else
            null,
        else => null,
    };
}

const RangeParse = union(enum) { ok: ?control.ByteRange, err: *SdkError };

// `{ start, length }` or `{ last }`, in whole bytes; anything else is refused.
fn parse_range(opts: Value) RangeParse {
    const range = h.getp(opts, "range");
    if (range == .null) return .{ .ok = null };
    const start = h.getp(range, "start");
    const length = h.getp(range, "length");
    const last = h.getp(range, "last");
    const invalid: RangeParse = .{ .err = mk("binary_range_invalid", "A range is { start, length } or { last }, " ++
        "in whole bytes, with length and last at least 1.") };
    if (last != .null and start == .null and length == .null) {
        const n = whole(last, 1) orelse return invalid;
        return .{ .ok = .{ .last = n } };
    }
    if (last == .null) {
        const s = whole(start, 0) orelse return invalid;
        const l = whole(length, 1) orelse return invalid;
        if (transfer.SAFE_MAX - l + 1 < s) return invalid;
        return .{ .ok = .{ .span = .{ .start = s, .length = l } } };
    }
    return invalid;
}

pub fn denied(way: []const u8) *SdkError {
    return mk("binary_denied", fmt("This SDK's binary feature is set not to {s} bytes (option {s}: false).", .{
        if (std.mem.eql(u8, way, "read")) "download" else "upload", way,
    }));
}

const Mode = enum { memory, defer_, sink };

const SinkFactory = struct {
    ptr: *anyopaque,
    make: *const fn (ptr: *anyopaque, info: TransferInfo) Res(ChunkSink),
};

pub const Expect = struct {
    length: ?u64,
    cap: ?u64,
    cap_name: []const u8,
    digest: ?Offered,
};

// A transfer of this feature's own that reports no progress of its own.
pub fn quietTransfer(ctrl: BinaryCtrl) *Transfer {
    const t = Transfer.make("", "write");
    t.cancel = ctrl.cancel;
    t.signal = h.getp(ctrl.ctrl, "signal");
    const st = h.A().create(TickState) catch unreachable;
    st.* = .{ .progress = null };
    t.tick = .{ .ptr = @ptrCast(st), .call = TickState.call };
    return t;
}

const TickState = struct {
    progress: ?control.ProgressFn,
    last: ?i64 = null,

    fn call(p: *anyopaque, t: *Transfer, last_call: bool) void {
        const self: *TickState = @ptrCast(@alignCast(p));
        const progress = self.progress orelse return;
        const now = h.now_ms();
        if (last_call or self.last == null or PROGRESS_INTERVAL_MS <= now - self.last.?) {
            self.last = now;
            progress.call(progress.ptr, .{
                .slot = t.slot,
                .direction = t.direction,
                .count = t.count,
                .total = t.total,
                .attempt = t.attempt,
                .restarted = t.restarted orelse (1 < t.attempt),
            });
        }
    }
};

// A body's bytes, counted and hashed as they pass; the last read fails when
// the count or the digest is not what the answer declared.
const Verified = struct {
    stream: Value,
    cancel: Value,
    whole: ?Reader,
    transfer: *Transfer,
    expect: Expect,
    hasher: ?Hasher,
    done: bool = false,
    released: bool = false,
    // What is left of a chunk longer than the caller's buffer.
    rest: []const u8 = "",

    fn next(self: *Verified, buf: []u8) binary.ReadResult {
        if (self.whole) |w| return w.read(buf);
        if (0 == self.rest.len) {
            switch (h.call_vfn(self.stream, h.vnull())) {
                .string => |s| self.rest = s,
                else => return .{ .err = transfer.bodyFailure(self.transfer.lapse, self.transfer.count, self.expect.length) },
            }
        }
        const n = @min(self.rest.len, buf.len);
        @memcpy(buf[0..n], self.rest[0..n]);
        self.rest = self.rest[n..];
        return .{ .n = n };
    }

    // The supplied fetch lets go of the body: on a failure, an early end,
    // or the caller's cancel. Once.
    fn release(p: *anyopaque) void {
        const self: *Verified = @ptrCast(@alignCast(p));
        if (self.released) return;
        self.released = true;
        self.done = true;
        if (self.cancel == .function) _ = h.call_vfn(self.cancel, h.vnull());
    }

    fn failed(self: *Verified, e: *SdkError) binary.ReadResult {
        release(@ptrCast(self));
        return .{ .err = e };
    }

    fn endCheck(self: *Verified) ?*SdkError {
        const t = self.transfer;
        if (transfer.lengthFailure(t.count, self.expect.length, true)) |e| return e;
        if (self.hasher) |hs| {
            const d = self.expect.digest.?;
            if (!std.mem.eql(u8, hs.digest(hs.ptr), d.value)) {
                return mk("binary_digest_mismatch", fmt("The file does not match its {s} digest.", .{d.algorithm}));
            }
            if (t.info) |*info| {
                if (info.digest) |*dg| dg.verified = true;
            }
        }
        return null;
    }

    fn read(p: *anyopaque, buf: []u8) binary.ReadResult {
        const self: *Verified = @ptrCast(@alignCast(p));
        if (self.done) return .{ .n = 0 };
        const t = self.transfer;
        if (t.cancelled()) return self.failed(binary.aborted());
        const n = switch (self.next(buf)) {
            .err => |e| return self.failed(if (t.cancelled()) binary.aborted() else e),
            .n => |n| n,
        };
        if (0 == n) {
            self.done = true;
            if (self.endCheck()) |e| return .{ .err = e };
            return .{ .n = 0 };
        }
        t.count += n;
        if (transfer.lengthFailure(t.count, self.expect.length, false)) |e| return self.failed(e);
        if (self.expect.cap) |cap| {
            if (cap < t.count) return self.failed(mk("binary_too_large", fmt("response: body is longer than {s} ({d} bytes)", .{ self.expect.cap_name, cap })));
        }
        if (self.hasher) |hs| hs.update(hs.ptr, buf[0..n]);
        t.tickNow(false);
        return .{ .n = n };
    }
};

// A body read after its operation: a failure there reaches no hook, so it
// carries the prefix the operation's own errors carry, once.
const Reported = struct {
    inner: Reader,
    prefix: []const u8,

    fn read(p: *anyopaque, buf: []u8) binary.ReadResult {
        const self: *Reported = @ptrCast(@alignCast(p));
        return switch (self.inner.read(buf)) {
            .n => |n| .{ .n = n },
            .err => |e| blk: {
                if (!std.mem.startsWith(u8, e.msg, self.prefix)) e.msg = fmt("{s}{s}", .{ self.prefix, e.msg });
                break :blk .{ .err = e };
            },
        };
    }

    fn close(p: *anyopaque) void {
        const self: *Reported = @ptrCast(@alignCast(p));
        self.inner.close();
    }
};

// One read through the feature: the receive the transfer calls, and what it
// was asked to do with the body.
const ReadJob = struct {
    core: *Core,
    transfer: *Transfer,
    mode: Mode,
    factory: ?SinkFactory = null,
    call: BinaryCall,

    fn receive(p: *anyopaque, ctx: *Context, response: *Response) errmod.E!void {
        const self: *ReadJob = @ptrCast(@alignCast(p));
        if (self.core.receive(ctx, response, self)) |e| return ctx.fail_err(e);
    }
};

fn letGo(response: *Response) void {
    if (response.cancel == .function) _ = h.call_vfn(response.cancel, h.vnull());
    response.stream = h.vnull();
}

pub const Core = struct {
    options: Value = .{ .null = {} },
    cleancfg: Value = .{ .null = {} },
    plugins: Plugins = .{},
    ext: binary.BinaryExt = undefined,

    pub fn allows(self: *Core, way: []const u8) bool {
        return sup.fopt_bool(self.options, way, true);
    }

    fn identity(self: *Core) bool {
        return sup.fopt_bool(self.options, "identity", true);
    }

    // The token an error carries is a cleaned copy, its match too.
    fn cleanedMatch(self: *Core, call: BinaryCall) []const control.MatchPair {
        const pairs = h.A().alloc(control.MatchPair, call.matched.len) catch unreachable;
        for (call.matched, pairs) |m, *p| {
            p.* = .{ .key = utility.clean_cfg_string(self.cleancfg, m.key), .value = utility.clean_cfg_string(self.cleancfg, m.value) };
        }
        control.sortPairs(pairs);
        return pairs;
    }

    fn makeTransfer(_: *Core, call: BinaryCall, opts: Value, ctrl: BinaryCtrl) *Transfer {
        const t = Transfer.make(call.slot, call.direction);
        t.if_match = h.get_str(opts, "ifMatch");
        t.if_none_match = h.get_str(opts, "ifNoneMatch");
        t.cancel = ctrl.cancel;
        t.signal = h.getp(ctrl.ctrl, "signal");
        t.keep_partial = h.getp(opts, "keepPartial") == .bool and h.getp(opts, "keepPartial").bool;
        const st = h.A().create(TickState) catch unreachable;
        st.* = .{ .progress = ctrl.progress };
        t.tick = .{ .ptr = @ptrCast(st), .call = TickState.call };
        return t;
    }

    fn record(_: *Core, call: BinaryCall, t: *Transfer) void {
        const info = t.info orelse return;
        call.infos.put(h.A(), call.slot, info) catch {};
    }

    // The record first, so the last report sees info().
    fn finish(self: *Core, call: BinaryCall, t: *Transfer) void {
        self.record(call, t);
        t.tickNow(true);
    }

    fn read(self: *Core, call: BinaryCall, opts: Value, ctrl: BinaryCtrl, mode: Mode, factory: ?SinkFactory, streamed: bool, from: ?*const ResumeToken) Res(*Transfer) {
        if (!self.allows(call.direction)) return .{ .err = denied(call.direction) };
        const range = switch (parse_range(opts)) {
            .err => |e| return .{ .err = e },
            .ok => |r| r,
        };
        const t = self.makeTransfer(call, opts, ctrl);
        t.range = range;
        t.accept_whole = h.getp(opts, "acceptWhole") == .bool and h.getp(opts, "acceptWhole").bool;
        t.streamed = streamed;
        if (from) |tok| {
            t.if_range = tok.etag;
            t.resume_from = tok;
        }
        const job = h.A().create(ReadJob) catch unreachable;
        job.* = .{ .core = self, .transfer = t, .mode = mode, .factory = factory, .call = call };
        t.receive = .{ .ptr = @ptrCast(job), .call = ReadJob.receive };
        if (call.runOp(ctrl.ctrl, .{ .transfer = t })) |e| return .{ .err = e };
        if (mode != .defer_) self.finish(call, t);
        return .{ .ok = t };
    }

    fn receive(self: *Core, ctx: *Context, response: *Response, job: *ReadJob) ?*SdkError {
        const t = job.transfer;
        const memory = job.mode == .memory;
        const expect = switch (self.expectOf(ctx, response, t, memory)) {
            .err => |e| {
                letGo(response);
                return e;
            },
            .ok => |x| x,
        };
        const hasher: ?Hasher = if (expect.digest) |d| (if (self.plugins.digest) |p| p.hasher(d.algorithm) else null) else null;
        t.attempt += 1;
        t.count = 0;
        const body_whole: ?Reader = if (response.stream == .function) null else switch (response.body) {
            .string => |s| binary.bytesReader(s),
            else => binary.bytesReader(""),
        };
        const v = h.A().create(Verified) catch unreachable;
        v.* = .{ .stream = response.stream, .cancel = response.cancel, .whole = body_whole, .transfer = t, .expect = expect, .hasher = hasher };
        const reader: Reader = .{ .ptr = @ptrCast(v), .readFn = Verified.read, .closeFn = Verified.release };

        switch (job.mode) {
            .defer_ => {
                const r = h.A().create(Reported) catch unreachable;
                r.* = .{ .inner = reader, .prefix = fmt("ProjectNameSDK: {s}: ", .{if (0 < ctx.op.name.len) ctx.op.name else "unknown operation"}) };
                t.chunks = .{ .ptr = @ptrCast(r), .readFn = Reported.read, .closeFn = Reported.close };
                return null;
            },
            .memory => {
                var out: std.ArrayList(u8) = .empty;
                if (copy(reader, &out, null)) |e| return e;
                t.bytes = out.items;
                return null;
            },
            .sink => {
                const factory = job.factory orelse return null;
                const sink = switch (factory.make(factory.ptr, t.info orelse .{})) {
                    .err => |e| {
                        reader.close();
                        return e;
                    },
                    .ok => |s| s,
                };
                // A sink that can be kept is resumed through, where the plugin is.
                if (self.plugins.@"resume") |plugin| {
                    if (sink.kept != null) {
                        const env = self.resumeEnv(job);
                        return plugin.receive(&env, ctx, response, t, expect, sink);
                    }
                }
                if (copy(reader, null, sink)) |e| {
                    reader.close();
                    sink.abort(sink.ptr);
                    return e;
                }
                if (sink.commit(sink.ptr)) |e| {
                    sink.abort(sink.ptr);
                    return e;
                }
                return null;
            },
        }
    }

    // The checks an answer must pass before a byte of it is taken, and what
    // its body must then add up to.
    fn expectOf(self: *Core, ctx: *Context, response: *Response, t: *Transfer, memory: bool) Res(Expect) {
        const headers = response.headers;
        const status = response.status;
        var info: TransferInfo = .{ .status = status };
        t.status = status;
        defer t.info = info;

        // Only a 200, or a 206 to a range, carries the file; any other answer
        // is its status's error, before a sink exists.
        if (200 != status and 206 != status) {
            const e = mk("request_status", fmt("request: {d}: {s}", .{ status, response.status_text }));
            e.status = status;
            return .{ .err = e };
        }

        const ty = switch (transfer.answeredFile(ctx.point, headers, self.identity())) {
            .err => |e| return .{ .err = e },
            .ok => |x| x,
        };
        const encoded = 0 < transfer.contentCoding(headers).len;
        info.ty = ty;
        const etag = header(headers, "etag");
        if (0 < etag.len) info.etag = etag;
        info.name = disposition_name(header(headers, "content-disposition"));

        const declared: ?u64 = if (encoded) null else switch (transfer.headerInteger(headers, "content-length")) {
            .unfit => return .{ .err = mk("binary_too_large", "response: body declares a length that does not fit a safe integer") },
            .value => |n| n,
            .absent => null,
        };
        var length = declared;

        if (206 == status) {
            const answered = transfer.contentRange(header(headers, "content-range"));
            if (!transfer.rangeAnswered(t.range, answered)) {
                if (t.resume_from != null) return .{ .err = mk("binary_resume_invalid", "The resume token does not fit " ++
                    "this download: the server answered a range other than the rest of the file.") };
                return .{ .err = mk("binary_truncated", if (t.range) |r|
                    fmt("The server answered a range other than the one asked for ({s}).", .{range_header(r)[6..]})
                else
                    "The server answered part of a file where the whole was asked for.") };
            }
            const cr = answered.?;
            length = cr.last - cr.first + 1;
            info.range = .{ .start = cr.first, .end = cr.last, .total = cr.total };
            if (cr.total) |tot| info.size = tot;
        } else if (t.range != null and !t.accept_whole) {
            return .{ .err = mk("binary_range_ignored", "The server answered the whole file where a range was asked for; " ++
                "pass acceptWhole: true to take it.") };
        } else if (declared) |d| {
            info.size = d;
        }
        t.total = length;

        const max: u64 = binary.max_buffer(ctx);
        if (memory) {
            if (length) |len| {
                if (len > max) return .{ .err = mk("binary_too_large", fmt("response: body of {d} bytes exceeds {s} ({d} bytes)", .{ len, option.path("limit.buffer"), max })) };
            }
        }

        const repr = if (206 == status) "" else header(headers, "repr-digest");
        const named = offered_digest(header(headers, "content-digest")) orelse offered_digest(repr);
        // Both digest fields cover the coded bytes, and a coded answer reaches
        // the SDK decoded: neither can be compared.
        const digest = if (encoded) null else named;
        if (digest) |d| {
            if (d.invalid) return .{ .err = mk("binary_digest_mismatch", fmt("The server's {s} digest is not a base64 value.", .{d.algorithm})) };
        }
        const require = sup.fopt_bool(self.options, "requireDigest", false);
        // A resume's partial answer: the plugin asks for a digest of the whole file.
        const resuming = 206 == status and t.resume_from != null;
        if (digest == null and require and !resuming) {
            const at = option.feature_path("binary", "requireDigest");
            return .{ .err = mk("binary_digest_required", if (encoded)
                fmt("The server answered a coded file, whose digest cannot be verified, and this SDK requires one (option {s}).", .{at})
            else
                fmt("The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option {s}).", .{at})) };
        }
        if (encoded) {
            if (named) |n| {
                if (!n.invalid) info.digest = .{ .algorithm = n.algorithm, .verified = false, .reason = "coded" };
            }
        }
        if (digest) |d| {
            if (self.plugins.digest == null and require) {
                return .{ .err = mk("binary_feature_inactive", "A digest cannot be verified without the binary feature's " ++
                    "digest plugin, which this SDK does not have active.") };
            }
            info.digest = .{ .algorithm = d.algorithm, .verified = false };
        }

        const max_bytes = transfer.numericOption(h.getp(self.options, "maxBytes"), DEFAULT_MAX_BYTES, 0);
        return .{ .ok = .{
            .length = length,
            .cap = if (memory) max else if (length == null) max_bytes else null,
            .cap_name = if (memory) option.path("limit.buffer") else option.feature_path("binary", "maxBytes"),
            .digest = if (self.plugins.digest != null) digest else null,
        } };
    }

    fn resumeEnv(self: *Core, job: *ReadJob) ResumeEnv {
        return .{
            .core = @ptrCast(self),
            .options = self.options,
            .digest = self.plugins.digest,
            .expect = expectSink,
            .tokens = job.call.tokens,
            .entity = job.call.entity_name,
            .matched = job.call.matched,
        };
    }

    fn expectSink(p: *anyopaque, ctx: *Context, response: *Response, t: *Transfer) Res(Expect) {
        const self: *Core = @ptrCast(@alignCast(p));
        return self.expectOf(ctx, response, t, false);
    }

    fn uploadDigest(self: *Core, source: BinarySource, algorithm: []const u8) Res([]const u8) {
        const plugin = self.plugins.digest orelse return .{ .err = binary.plugin_inactive("put() with a digest", "digest") };
        if (!std.mem.eql(u8, algorithm, "sha-256") and !std.mem.eql(u8, algorithm, "sha-512")) {
            return .{ .err = mk("binary_source_refused", "A digest is sha-256 or sha-512.") };
        }
        if (!source.replayable()) {
            return .{ .err = mk("binary_source_refused", "A digest is sent only for a source that can be read twice: bytes or a file.") };
        }
        const hs = plugin.hasher(algorithm);
        const reader = switch (source.open()) {
            .err => |e| return .{ .err = e },
            .ok => |r| r,
        };
        const buf = h.A().alloc(u8, CHUNK) catch unreachable;
        while (true) {
            const n = switch (reader.read(buf)) {
                .err => |e| return .{ .err = e },
                .n => |n| n,
            };
            if (0 == n) break;
            hs.update(hs.ptr, buf[0..n]);
        }
        return .{ .ok = fmt("{s}=:{s}:", .{ algorithm, hs.digest(hs.ptr) }) };
    }

    fn deferred(self: *Core, call: BinaryCall, t: *Transfer) Res(Reader) {
        self.record(call, t);
        const chunks = t.chunks orelse return .{ .err = mk("binary_truncated", "The server answered no body.") };
        t.chunks = null;
        return .{ .ok = chunks };
    }

    // The table the client and every handle reach this feature through.
    fn bind(self: *Core) void {
        self.ext = .{
            .ptr = @ptrCast(self),
            .streamSource = extStreamSource,
            .pathSource = extPathSource,
            .bytes = extBytes,
            .stream = extStream,
            .pipe = extPipe,
            .save = extSave,
            .saveResume = extSaveResume,
            .saveInto = extSaveInto,
            .put = extPut,
            .sessionSend = session.send,
            .sessionToken = session.token,
            .sessionResume = session.@"resume",
        };
    }
};

fn copy(reader: Reader, into: ?*std.ArrayList(u8), sink: ?ChunkSink) ?*SdkError {
    const buf = h.A().alloc(u8, CHUNK) catch unreachable;
    while (true) {
        const n = switch (reader.read(buf)) {
            .err => |e| return e,
            .n => |n| n,
        };
        if (0 == n) return null;
        if (into) |out| out.appendSlice(h.A(), buf[0..n]) catch {};
        if (sink) |s| {
            if (s.write(s.ptr, buf[0..n])) |e| return e;
        }
    }
}

fn core_of(p: *anyopaque) *Core {
    return @ptrCast(@alignCast(p));
}

fn extStreamSource(p: *anyopaque, reader: Reader, size: ?u64, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource) {
    const plugin = core_of(p).plugins.stream orelse return .{ .err = binary.plugin_inactive("client.binary.stream()", "stream") };
    return plugin.source(reader, size, name, ty);
}

fn extPathSource(p: *anyopaque, path: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource) {
    const plugin = core_of(p).plugins.fs orelse return .{ .err = binary.plugin_inactive("client.binary.path()", "fs") };
    return plugin.source(path, name, ty);
}

fn extBytes(p: *anyopaque, call: BinaryCall, opts: Value, ctrl: BinaryCtrl) Res([]const u8) {
    const t = switch (core_of(p).read(call, opts, ctrl, .memory, null, false, null)) {
        .err => |e| return .{ .err = e },
        .ok => |t| t,
    };
    return .{ .ok = t.bytes orelse "" };
}

fn extStream(p: *anyopaque, call: BinaryCall, opts: Value, ctrl: BinaryCtrl) Res(*binary.BinaryReadStream) {
    const core = core_of(p);
    if (core.plugins.stream == null) return .{ .err = binary.plugin_inactive("stream()", "stream") };
    const t = switch (core.read(call, opts, ctrl, .defer_, null, true, null)) {
        .err => |e| return .{ .err = e },
        .ok => |t| t,
    };
    const chunks = switch (core.deferred(call, t)) {
        .err => |e| return .{ .err = e },
        .ok => |c| c,
    };
    const rs = h.A().create(binary.BinaryReadStream) catch unreachable;
    rs.* = .{ .inner = chunks, .transfer = t };
    return .{ .ok = rs };
}

// The caller's callback is copied into once the operation is done.
fn extPipe(p: *anyopaque, call: BinaryCall, sink: binary.Sink, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    const core = core_of(p);
    if (core.plugins.stream == null) return binary.plugin_inactive("pipe()", "stream");
    const t = switch (core.read(call, opts, ctrl, .defer_, null, false, null)) {
        .err => |e| return e,
        .ok => |t| t,
    };
    const chunks = switch (core.deferred(call, t)) {
        .err => |e| return e,
        .ok => |c| c,
    };
    const buf = h.A().alloc(u8, CHUNK) catch unreachable;
    while (true) {
        const n = switch (chunks.read(buf)) {
            .err => |e| return e,
            .n => |n| n,
        };
        if (0 == n) break;
        if (sink.write(sink.ptr, buf[0..n])) |e| {
            chunks.close();
            return e;
        }
    }
    core.finish(call, t);
    return null;
}

const SaveFactory = struct {
    fs: FsPlugin,
    file: []const u8 = "",
    dir: []const u8 = "",
    fallback: ?[]const u8 = null,
    overwrite: bool,
    kept: ?KeptPart = null,

    fn file_sink(ptr: *anyopaque, _: TransferInfo) Res(ChunkSink) {
        const self: *SaveFactory = @ptrCast(@alignCast(ptr));
        return self.fs.sink(self.file, self.overwrite, self.kept);
    }

    fn named_sink(ptr: *anyopaque, info: TransferInfo) Res(ChunkSink) {
        const self: *SaveFactory = @ptrCast(@alignCast(ptr));
        const name = info.name orelse self.fallback orelse return .{ .err = mk("binary_path_refused", "The server gave no usable file name, and saveInto() was given none in its name option.") };
        const inside = switch (self.fs.inside(self.dir, name)) {
            .err => |e| return .{ .err = e },
            .ok => |f| f,
        };
        // overwrite is the caller's say over the caller's own name only.
        const own = info.name == null and self.overwrite;
        const file = switch (self.fs.target(inside, own)) {
            .err => |e| return .{ .err = if (info.name != null and std.mem.eql(u8, e.code, "binary_exists"))
                mk("binary_exists", fmt("The server named the file \"{s}\", and a file of that name exists: a name the " ++
                    "server gives never replaces a file.", .{name}))
            else
                e },
            .ok => |f| f,
        };
        return self.fs.sink(file, own, null);
    }
};

fn overwriteOf(opts: Value) bool {
    return h.getp(opts, "overwrite") == .bool and h.getp(opts, "overwrite").bool;
}

fn extSave(p: *anyopaque, call: BinaryCall, path: []const u8, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    return save(core_of(p), call, path, null, opts, ctrl);
}

fn extSaveResume(p: *anyopaque, call: BinaryCall, path: []const u8, token: *const ResumeToken, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    return save(core_of(p), call, path, token, opts, ctrl);
}

// A save, or one that continues a kept partial: its token checked against
// this call before any request, and the request it makes, from the offset,
// only if unchanged.
fn save(core: *Core, call: BinaryCall, path: []const u8, resume_: ?*const ResumeToken, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    const fs = core.plugins.fs orelse return binary.plugin_inactive("save()", "fs");
    if (!core.allows(call.direction)) return denied(call.direction);
    const from: ?*ResumeToken = if (resume_) |given| blk: {
        const plugin = core.plugins.@"resume" orelse return binary.plugin_inactive("save() with a resume token", "resume");
        break :blk switch (plugin.check(given, call, core.cleanedMatch(call))) {
            .err => |e| return e,
            .ok => |tok| tok,
        };
    } else null;
    const overwrite = overwriteOf(opts);
    const file = switch (fs.target(path, overwrite)) {
        .err => |e| return e,
        .ok => |f| f,
    };
    const kept: ?KeptPart = if (from) |tok| switch (fs.resumePart(file, tok)) {
        .err => |e| return e,
        .ok => |k| k,
    } else null;
    defer if (kept) |k| k.close(k.ptr);
    const sf = h.A().create(SaveFactory) catch unreachable;
    sf.* = .{ .fs = fs, .file = file, .overwrite = overwrite, .kept = kept };
    var given = opts;
    if (from) |tok| {
        given = h.clone(if (opts == .object) opts else h.omap());
        h.setp(given, "range", h.jo(&.{ .{ "start", h.vnum(@intCast(tok.offset)) }, .{ "length", h.vnum(@intCast(tok.size - tok.offset)) } }));
        h.setp(given, "acceptWhole", h.vbool(true));
    }
    return switch (core.read(call, given, ctrl, .sink, .{ .ptr = @ptrCast(sf), .make = SaveFactory.file_sink }, false, from)) {
        .err => |e| e,
        .ok => null,
    };
}

fn extSaveInto(p: *anyopaque, call: BinaryCall, dir: []const u8, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    const core = core_of(p);
    const fs = core.plugins.fs orelse return binary.plugin_inactive("saveInto()", "fs");
    if (!core.allows(call.direction)) return denied(call.direction);
    const into = switch (fs.directory(dir)) {
        .err => |e| return e,
        .ok => |d| d,
    };
    const sf = h.A().create(SaveFactory) catch unreachable;
    sf.* = .{
        .fs = fs,
        .dir = into,
        .overwrite = overwriteOf(opts),
        .fallback = if (h.get_str(opts, "name")) |n| safe_name(n) else null,
    };
    return switch (core.read(call, opts, ctrl, .sink, .{ .ptr = @ptrCast(sf), .make = SaveFactory.named_sink }, false, null)) {
        .err => |e| e,
        .ok => null,
    };
}

fn extPut(p: *anyopaque, call: BinaryCall, source: BinarySource, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    const core = core_of(p);
    if (!core.allows(call.direction)) return denied(call.direction);
    const t = core.makeTransfer(call, opts, ctrl);
    t.total = source.knownSize();
    if (h.get_str(opts, "digest")) |alg| {
        t.repr_digest = switch (core.uploadDigest(source, alg)) {
            .err => |e| return e,
            .ok => |d| d,
        };
    }
    const sources = h.A().alloc(binary.SourceEntry, 1) catch unreachable;
    sources[0] = .{ .name = binary.RAW_BODY, .source = source };
    if (call.runOp(ctrl.ctrl, .{ .sources = sources, .transfer = t })) |e| return e;
    sent(t);
    core.finish(call, t);
    return null;
}

// A body from memory went whole in one attempt; a streamed one counted itself.
fn sent(t: *Transfer) void {
    if (0 == t.attempt) {
        t.attempt = 1;
        t.count = t.total orelse 0;
    }
}

// Which way a plain operation moves bytes, if it does.
fn moves(ctx: *Context) ?[]const u8 {
    const res = h.getp(ctx.point, "response");
    const raw = std.mem.eql(u8, h.get_str(res, "kind") orelse "", "raw");
    if (raw and h.getp(res, "binary") == .bool and h.getp(res, "binary").bool and ctx.transfer() != null) return "read";
    const body = h.getp(ctx.point, "body");
    const lifted = if (ctx.sources) |s| 0 < s.len else false;
    const rawbin = std.mem.eql(u8, h.get_str(body, "kind") orelse "", "raw") and
        h.getp(body, "binary") == .bool and h.getp(body, "binary").bool;
    if (rawbin or lifted) return "write";
    return null;
}

pub const BinaryFeature = struct {
    name: []const u8 = "binary",
    active: bool = false,
    add_opts: Value = .{ .null = {} },
    core: *Core,

    pub fn make() Feature {
        const core = h.A().create(Core) catch unreachable;
        core.* = .{ .plugins = table.plugins() };
        core.bind();
        const self = h.A().create(BinaryFeature) catch unreachable;
        self.* = .{ .core = core };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn self_of(p: *anyopaque) *BinaryFeature {
        return @ptrCast(@alignCast(p));
    }

    // A plain operation that moves bytes is held to the switches too; a
    // transfer of this feature's also gets its headers.
    fn preRequest(self: *BinaryFeature, ctx: *Context) void {
        if (moves(ctx)) |way| {
            if (!self.core.allows(way)) {
                ctx.out_set("request", .{ .err = denied(way) });
                return;
            }
        }
        const t = ctx.transfer() orelse return;
        if (t.tick == null) return;
        const spec = ctx.spec orelse return;
        const headers = spec.headers;
        if (t.session) |wire| {
            for (wire.headers) |pair| set_header(headers, pair[0], pair[1]);
        }
        if (std.mem.eql(u8, t.direction, "read")) {
            if (t.range) |r| set_header(headers, "range", range_header(r));
            if (t.if_range) |v| set_header(headers, "if-range", v);
            if (self.core.identity()) set_header(headers, "accept-encoding", "identity");
        } else if (t.repr_digest) |d| {
            set_header(headers, "repr-digest", d);
        }
        if (t.if_match) |v| set_header(headers, "if-match", v);
        if (t.if_none_match) |v| set_header(headers, "if-none-match", v);
    }

    // What an upload's answer says of the stored version.
    fn preDone(_: *BinaryFeature, ctx: *Context) void {
        if (ctx.transfer()) |t| {
            if (t.session) |wire| {
                if (ctx.result) |r| wire.answer = r.headers;
            }
        }
        session.done(ctx);
        const t = ctx.transfer() orelse return;
        if (t.tick == null or !std.mem.eql(u8, t.direction, "write")) return;
        sent(t);
        const result = ctx.result orelse return;
        const etag = header(result.headers, "etag");
        t.status = result.status;
        t.info = .{ .status = result.status, .size = t.count, .etag = if (0 < etag.len) etag else null };
    }

    fn vname(p: *anyopaque) []const u8 {
        return self_of(p).name;
    }
    fn vactive(p: *anyopaque) bool {
        return self_of(p).active;
    }
    fn vaddopts(p: *anyopaque) Value {
        return self_of(p).add_opts;
    }
    fn vinit(p: *anyopaque, ctx: *Context, options: Value) void {
        const self = self_of(p);
        self.core.options = options;
        self.core.cleancfg = ctx.cleancfg;
        self.active = sup.fopt_bool(options, "active", false);
        if (self.active) {
            if (ctx.client) |client| client.binaryExt = &self.core.ext;
        }
    }
    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        const self = self_of(p);
        if (std.mem.eql(u8, name, "PreRequest")) self.preRequest(ctx);
        if (std.mem.eql(u8, name, "PreDone")) self.preDone(ctx);
    }

    const vtable = Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};
