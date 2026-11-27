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
pub const table = @import("binary/plugins.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const SdkError = errmod.ProjectNameError;
const Response = response_mod.Response;
const Transfer = control.Transfer;
const TransferInfo = control.TransferInfo;
const BinaryCtrl = control.BinaryCtrl;
const BinaryCall = binary.BinaryCall;
const BinarySource = binary.BinarySource;
const Reader = binary.Reader;
const Res = binary.Res;

const PROGRESS_INTERVAL_MS: i64 = 100;

const DEFAULT_MAX_BYTES: f64 = 1073741824.0;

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
};

pub const FsPlugin = struct {
    source: *const fn (path: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource),
    // The caller's destination, checked before any request.
    target: *const fn (path: []const u8, overwrite: bool) Res([]const u8),
    directory: *const fn (dir: []const u8) Res([]const u8),
    inside: *const fn (dir: []const u8, name: []const u8) Res([]const u8),
    sink: *const fn (file: []const u8, overwrite: bool) Res(ChunkSink),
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

pub const Plugins = struct {
    stream: ?StreamPlugin = null,
    fs: ?FsPlugin = null,
    digest: ?DigestPlugin = null,
};

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never `.` or `..`.
pub fn safe_name(name: []const u8) ?[]const u8 {
    const at = std.mem.lastIndexOfAny(u8, name, "/\\");
    const last = if (at) |i| name[i + 1 ..] else name;
    var out: std.ArrayList(u8) = .empty;
    for (last) |c| {
        if (c < 0x20 or c == 0x7f or std.mem.indexOfScalar(u8, ":*?\"<>|", c) != null) continue;
        out.append(h.A(), c) catch {};
    }
    var base = std.mem.trimEnd(u8, out.items, ". ");
    var dotless = true;
    for (base) |c| {
        if (c != '.' and c != ' ') dotless = false;
    }
    if (0 == base.len or dotless) return null;
    const dot = std.mem.indexOfScalar(u8, base, '.') orelse base.len;
    const stem = std.ascii.allocLowerString(h.A(), base[0..dot]) catch base[0..dot];
    const reserved = std.mem.eql(u8, stem, "con") or std.mem.eql(u8, stem, "prn") or
        std.mem.eql(u8, stem, "aux") or std.mem.eql(u8, stem, "nul") or
        (4 == stem.len and (std.mem.startsWith(u8, stem, "com") or std.mem.startsWith(u8, stem, "lpt")) and
        std.ascii.isDigit(stem[3]));
    if (reserved) base = fmt("_{s}", .{base});
    if (255 < base.len) base = base[0..255];
    return base;
}

fn percent_decode(text: []const u8) ?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '%') {
            if (text.len < i + 3) return null;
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

// RFC 6266: an extended `filename*` wins over a plain `filename`.
pub fn disposition_name(field: []const u8) ?[]const u8 {
    const lower = std.ascii.allocLowerString(h.A(), field) catch field;
    if (std.mem.indexOf(u8, lower, "filename*")) |at| {
        const rest = field[at + 9 ..];
        if (std.mem.indexOfScalar(u8, rest, '=')) |eq| {
            const end = std.mem.indexOfScalar(u8, rest[eq + 1 ..], ';') orelse rest.len - eq - 1;
            const value = std.mem.trim(u8, rest[eq + 1 .. eq + 1 + end], " \t");
            var quotes = std.mem.splitScalar(u8, value, '\'');
            _ = quotes.next();
            _ = quotes.next();
            if (quotes.next()) |encoded| {
                if (percent_decode(std.mem.trim(u8, encoded, " \t"))) |decoded| return safe_name(decoded);
            }
        }
    }
    var search: usize = 0;
    while (std.mem.indexOfPos(u8, lower, search, "filename")) |found| {
        const at = found + 8;
        search = at;
        const rest = std.mem.trimStart(u8, field[at..], " \t");
        if (rest.len == 0 or rest[0] != '=') continue;
        const value = std.mem.trimStart(u8, rest[1..], " \t");
        if (0 < value.len and value[0] == '"') {
            var out: std.ArrayList(u8) = .empty;
            var i: usize = 1;
            while (i < value.len) : (i += 1) {
                if (value[i] == '\\' and i + 1 < value.len) {
                    i += 1;
                    out.append(h.A(), value[i]) catch {};
                } else if (value[i] == '"') {
                    break;
                } else {
                    out.append(h.A(), value[i]) catch {};
                }
            }
            return safe_name(out.items);
        }
        const end = std.mem.indexOfScalar(u8, value, ';') orelse value.len;
        return safe_name(std.mem.trim(u8, value[0..end], " \t"));
    }
    return null;
}

pub const Offered = struct { algorithm: []const u8, value: []const u8 };

// Digest fields: the strongest SHA-2 digest offered, if any.
pub fn offered_digest(field: []const u8) ?Offered {
    var sha256: ?[]const u8 = null;
    var sha512: ?[]const u8 = null;
    var items = std.mem.splitScalar(u8, field, ',');
    while (items.next()) |item| {
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse continue;
        const alg = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, item[0..eq], " \t")) catch continue;
        const value = std.mem.trim(u8, item[eq + 1 ..], " \t");
        if (value.len < 2 or value[0] != ':' or value[value.len - 1] != ':') continue;
        if (std.mem.eql(u8, alg, "sha-256")) sha256 = value[1 .. value.len - 1];
        if (std.mem.eql(u8, alg, "sha-512")) sha512 = value[1 .. value.len - 1];
    }
    if (sha512) |v| return .{ .algorithm = "sha-512", .value = v };
    if (sha256) |v| return .{ .algorithm = "sha-256", .value = v };
    return null;
}

fn essence(media: []const u8) []const u8 {
    const semi = std.mem.indexOfScalar(u8, media, ';') orelse media.len;
    return std.ascii.allocLowerString(h.A(), std.mem.trim(u8, media[0..semi], " \t")) catch media;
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

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
fn declared_type(point: Value, answered: []const u8) bool {
    if (0 == answered.len) return false;
    const res = h.getp(point, "response");
    var declared: std.ArrayList([]const u8) = .empty;
    if (h.get_str(res, "media")) |m| declared.append(h.A(), essence(m)) catch {};
    const alts = h.getp(res, "alternatives");
    if (alts == .array) {
        for (alts.array.data.items) |alt| {
            if (h.get_str(alt, "media")) |m| declared.append(h.A(), essence(m)) catch {};
        }
    }
    for (declared.items) |m| {
        if (0 == m.len) continue;
        if (std.mem.eql(u8, m, answered) or std.mem.eql(u8, m, "*/*")) return true;
        if (std.mem.endsWith(u8, m, "/*") and std.mem.startsWith(u8, answered, m[0 .. m.len - 1])) return true;
    }
    return false;
}

fn range_header(range: control.ByteRange) []const u8 {
    return switch (range) {
        .last => |n| fmt("bytes=-{d}", .{n}),
        .span => |s| fmt("bytes={d}-{d}", .{ s.start, s.start + s.length - 1 }),
    };
}

fn whole(v: Value, min: i64) ?u64 {
    return switch (v) {
        .integer => |i| if (min <= i) @intCast(i) else null,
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
        return .{ .ok = .{ .span = .{ .start = s, .length = l } } };
    }
    return invalid;
}

fn denied(way: []const u8) *SdkError {
    return mk("binary_denied", fmt("This SDK's binary feature is set not to {s} bytes (option {s}: false).", .{
        if (std.mem.eql(u8, way, "read")) "download" else "upload", way,
    }));
}

const Mode = enum { memory, defer_, sink };

const SinkFactory = struct {
    ptr: *anyopaque,
    make: *const fn (ptr: *anyopaque, info: TransferInfo) Res(ChunkSink),
};

const Expect = struct {
    length: ?u64,
    cap: ?u64,
    cap_name: []const u8,
    digest: ?Offered,
};

const InfoEntry = struct { entity: usize, slot: []const u8, info: TransferInfo };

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
                .restarted = 1 < t.attempt,
            });
        }
    }
};

// A body's bytes, counted and hashed as they pass; the last read fails when
// the count or the digest is not what the answer declared.
const Verified = struct {
    stream: Value,
    whole: ?Reader,
    transfer: *Transfer,
    expect: Expect,
    hasher: ?Hasher,
    done: bool = false,
    // What is left of a chunk longer than the caller's buffer.
    rest: []const u8 = "",

    fn next(self: *Verified, buf: []u8) binary.ReadResult {
        if (self.whole) |w| return w.read(buf);
        if (0 == self.rest.len) {
            switch (h.call_vfn(self.stream, h.vnull())) {
                .string => |s| self.rest = s,
                else => return .{ .err = mk("response_body_read", "response: body could not be read") },
            }
        }
        const n = @min(self.rest.len, buf.len);
        @memcpy(buf[0..n], self.rest[0..n]);
        self.rest = self.rest[n..];
        return .{ .n = n };
    }

    fn endCheck(self: *Verified) ?*SdkError {
        const t = self.transfer;
        if (self.expect.length) |len| {
            if (t.count != len) return mk("binary_truncated", fmt("The server sent {d} of the {d} bytes it declared.", .{ t.count, len }));
        }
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
        if (t.cancelled()) return .{ .err = binary.aborted() };
        const n = switch (self.next(buf)) {
            .err => |e| return .{ .err = e },
            .n => |n| n,
        };
        if (0 == n) {
            self.done = true;
            if (self.endCheck()) |e| return .{ .err = e };
            return .{ .n = 0 };
        }
        t.count += n;
        if (self.expect.length) |len| {
            if (len < t.count) return .{ .err = mk("binary_truncated", fmt("The server sent more than the {d} bytes it declared.", .{len})) };
        }
        if (self.expect.cap) |cap| {
            if (cap < t.count) return .{ .err = mk("binary_too_large", fmt("response: body is longer than {s} ({d} bytes)", .{ self.expect.cap_name, cap })) };
        }
        if (self.hasher) |hs| hs.update(hs.ptr, buf[0..n]);
        t.tickNow(false);
        return .{ .n = n };
    }
};

// One read through the feature: the receive the transfer calls, and what it
// was asked to do with the body.
const ReadJob = struct {
    core: *Core,
    transfer: *Transfer,
    mode: Mode,
    factory: ?SinkFactory = null,

    fn receive(p: *anyopaque, ctx: *Context, response: *Response) errmod.E!void {
        const self: *ReadJob = @ptrCast(@alignCast(p));
        if (self.core.receive(ctx, response, self)) |e| return ctx.fail_err(e);
    }
};

pub const Core = struct {
    options: Value = .{ .null = {} },
    plugins: Plugins = .{},
    infos: std.ArrayList(InfoEntry) = .empty,
    ext: binary.BinaryExt = undefined,

    fn allows(self: *Core, way: []const u8) bool {
        return sup.fopt_bool(self.options, way, true);
    }

    fn identity(self: *Core) bool {
        return sup.fopt_bool(self.options, "identity", true);
    }

    fn makeTransfer(_: *Core, call: BinaryCall, opts: Value, ctrl: BinaryCtrl) *Transfer {
        const t = Transfer.make(call.slot, call.direction);
        t.if_match = h.get_str(opts, "ifMatch");
        t.if_none_match = h.get_str(opts, "ifNoneMatch");
        t.cancel = ctrl.cancel;
        const st = h.A().create(TickState) catch unreachable;
        st.* = .{ .progress = ctrl.progress };
        t.tick = .{ .ptr = @ptrCast(st), .call = TickState.call };
        return t;
    }

    fn record(self: *Core, call: BinaryCall, t: *Transfer) void {
        const info = t.info orelse return;
        for (self.infos.items) |*e| {
            if (e.entity == call.entity and std.mem.eql(u8, e.slot, call.slot)) {
                e.info = info;
                return;
            }
        }
        self.infos.append(h.A(), .{ .entity = call.entity, .slot = call.slot, .info = info }) catch {};
    }

    fn finish(self: *Core, call: BinaryCall, t: *Transfer) void {
        t.tickNow(true);
        self.record(call, t);
    }

    fn read(self: *Core, call: BinaryCall, opts: Value, ctrl: BinaryCtrl, mode: Mode, factory: ?SinkFactory) Res(*Transfer) {
        if (!self.allows(call.direction)) return .{ .err = denied(call.direction) };
        const range = switch (parse_range(opts)) {
            .err => |e| return .{ .err = e },
            .ok => |r| r,
        };
        const t = self.makeTransfer(call, opts, ctrl);
        t.range = range;
        t.accept_whole = h.getp(opts, "acceptWhole") == .bool and h.getp(opts, "acceptWhole").bool;
        const job = h.A().create(ReadJob) catch unreachable;
        job.* = .{ .core = self, .transfer = t, .mode = mode, .factory = factory };
        t.receive = .{ .ptr = @ptrCast(job), .call = ReadJob.receive };
        if (call.runOp(ctrl.ctrl, .{ .transfer = t })) |e| return .{ .err = e };
        if (mode != .defer_) self.finish(call, t);
        return .{ .ok = t };
    }

    fn receive(self: *Core, ctx: *Context, response: *Response, job: *ReadJob) ?*SdkError {
        const t = job.transfer;
        const memory = job.mode == .memory;
        const expect = switch (self.expectOf(ctx, response, t, memory)) {
            .err => |e| return e,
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
        v.* = .{ .stream = response.stream, .whole = body_whole, .transfer = t, .expect = expect, .hasher = hasher };
        const reader: Reader = .{ .ptr = @ptrCast(v), .readFn = Verified.read };

        switch (job.mode) {
            .defer_ => {
                t.chunks = reader;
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
                    .err => |e| return e,
                    .ok => |s| s,
                };
                if (copy(reader, null, sink)) |e| {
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

        const encoding = essence(header(headers, "content-encoding"));
        const encoded = 0 < encoding.len and !std.mem.eql(u8, encoding, "identity");
        if (encoded and self.identity()) {
            return .{ .err = mk("binary_type_unexpected", fmt("The server answered a file compressed (content-encoding {s}), " ++
                "which a file transfer never decodes.", .{encoding})) };
        }

        const ty = essence(header(headers, "content-type"));
        if (!declared_type(ctx.point, ty)) {
            return .{ .err = mk("binary_type_unexpected", fmt("The server answered {s} where the operation declares {s}.", .{
                if (0 == ty.len) "no media type" else ty, essence(h.get_str(h.getp(ctx.point, "response"), "media") orelse ""),
            })) };
        }
        info.ty = ty;
        const etag = header(headers, "etag");
        if (0 < etag.len) info.etag = etag;
        info.name = disposition_name(header(headers, "content-disposition"));

        const length_text = std.mem.trim(u8, header(headers, "content-length"), " \t");
        var digits = 0 < length_text.len;
        for (length_text) |c| {
            if (!std.ascii.isDigit(c)) digits = false;
        }
        const declared: ?u64 = if (!encoded and digits) std.fmt.parseInt(u64, length_text, 10) catch null else null;
        var length = declared;

        if (206 == status) {
            const parsed = parse_content_range(std.mem.trim(u8, header(headers, "content-range"), " \t"));
            var asked = false;
            if (t.range) |range| {
                if (parsed) |cr| {
                    asked = switch (range) {
                        .last => |n| if (cr.total) |tot| cr.last + 1 == tot and cr.last - cr.first + 1 == @min(n, tot) else cr.last - cr.first + 1 <= n,
                        .span => |s| cr.first == s.start and cr.first <= cr.last and (cr.last == s.start + s.length - 1 or
                            (cr.total != null and cr.last + 1 == cr.total.? and cr.last < s.start + s.length - 1)),
                    };
                }
            }
            if (!asked or parsed == null) {
                return .{ .err = mk("binary_truncated", if (t.range) |r|
                    fmt("The server answered a range other than the one asked for ({s}).", .{range_header(r)[6..]})
                else
                    "The server answered part of a file where the whole was asked for.") };
            }
            const cr = parsed.?;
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
                if (len > max) return .{ .err = mk("binary_too_large", fmt("response: body of {d} bytes exceeds maxBuffer ({d} bytes)", .{ len, max })) };
            }
        }

        const repr = if (206 == status) "" else header(headers, "repr-digest");
        const digest = offered_digest(header(headers, "content-digest")) orelse offered_digest(repr);
        const require = sup.fopt_bool(self.options, "requireDigest", false);
        if (digest == null and require) {
            return .{ .err = mk("binary_digest_required", "The server offered no SHA-256 or SHA-512 digest, and this SDK " ++
                "requires one (option requireDigest).") };
        }
        if (digest) |d| {
            if (self.plugins.digest == null and require) {
                return .{ .err = mk("binary_feature_inactive", "A digest cannot be verified without the binary feature's " ++
                    "digest plugin, which this SDK does not have active.") };
            }
            info.digest = .{ .algorithm = d.algorithm, .verified = false };
        }

        const max_bytes: u64 = @intFromFloat(sup.fopt_num(self.options, "maxBytes", DEFAULT_MAX_BYTES));
        return .{ .ok = .{
            .length = length,
            .cap = if (memory) max else if (length == null) max_bytes else null,
            .cap_name = if (memory) "maxBuffer" else "maxBytes",
            .digest = if (self.plugins.digest != null) digest else null,
        } };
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
            .saveInto = extSaveInto,
            .put = extPut,
            .info = extInfo,
        };
    }
};

const ContentRange = struct { first: u64, last: u64, total: ?u64 };

fn parse_content_range(text: []const u8) ?ContentRange {
    if (!std.mem.startsWith(u8, text, "bytes")) return null;
    const rest = std.mem.trimStart(u8, text[5..], " \t");
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    const dash = std.mem.indexOfScalar(u8, rest[0..slash], '-') orelse return null;
    const total_text = std.mem.trim(u8, rest[slash + 1 ..], " \t");
    const out: ContentRange = .{
        .first = std.fmt.parseInt(u64, std.mem.trim(u8, rest[0..dash], " "), 10) catch return null,
        .last = std.fmt.parseInt(u64, std.mem.trim(u8, rest[dash + 1 .. slash], " "), 10) catch return null,
        .total = if (std.mem.eql(u8, total_text, "*")) null else std.fmt.parseInt(u64, total_text, 10) catch return null,
    };
    return if (out.first <= out.last) out else null;
}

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
    const t = switch (core_of(p).read(call, opts, ctrl, .memory, null)) {
        .err => |e| return .{ .err = e },
        .ok => |t| t,
    };
    return .{ .ok = t.bytes orelse "" };
}

fn extStream(p: *anyopaque, call: BinaryCall, opts: Value, ctrl: BinaryCtrl) Res(*binary.BinaryReadStream) {
    const core = core_of(p);
    if (core.plugins.stream == null) return .{ .err = binary.plugin_inactive("stream()", "stream") };
    const t = switch (core.read(call, opts, ctrl, .defer_, null)) {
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
    const t = switch (core.read(call, opts, ctrl, .defer_, null)) {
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
        if (sink.write(sink.ptr, buf[0..n])) |e| return e;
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

    fn file_sink(ptr: *anyopaque, _: TransferInfo) Res(ChunkSink) {
        const self: *SaveFactory = @ptrCast(@alignCast(ptr));
        return self.fs.sink(self.file, self.overwrite);
    }

    fn named_sink(ptr: *anyopaque, info: TransferInfo) Res(ChunkSink) {
        const self: *SaveFactory = @ptrCast(@alignCast(ptr));
        const name = info.name orelse self.fallback orelse return .{ .err = mk("binary_path_refused",
            "The server gave no usable file name, and saveInto() was given none in its name option.") };
        const inside = switch (self.fs.inside(self.dir, name)) {
            .err => |e| return .{ .err = e },
            .ok => |f| f,
        };
        const file = switch (self.fs.target(inside, self.overwrite)) {
            .err => |e| return .{ .err = e },
            .ok => |f| f,
        };
        return self.fs.sink(file, self.overwrite);
    }
};

fn overwriteOf(opts: Value) bool {
    return h.getp(opts, "overwrite") == .bool and h.getp(opts, "overwrite").bool;
}

fn extSave(p: *anyopaque, call: BinaryCall, path: []const u8, opts: Value, ctrl: BinaryCtrl) ?*SdkError {
    const core = core_of(p);
    const fs = core.plugins.fs orelse return binary.plugin_inactive("save()", "fs");
    if (!core.allows(call.direction)) return denied(call.direction);
    const overwrite = overwriteOf(opts);
    const file = switch (fs.target(path, overwrite)) {
        .err => |e| return e,
        .ok => |f| f,
    };
    const sf = h.A().create(SaveFactory) catch unreachable;
    sf.* = .{ .fs = fs, .file = file, .overwrite = overwrite };
    return switch (core.read(call, opts, ctrl, .sink, .{ .ptr = @ptrCast(sf), .make = SaveFactory.file_sink })) {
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
    return switch (core.read(call, opts, ctrl, .sink, .{ .ptr = @ptrCast(sf), .make = SaveFactory.named_sink })) {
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
    if (0 == t.attempt) {
        t.attempt = 1;
        t.count = t.total orelse 0;
    }
    core.finish(call, t);
    return null;
}

fn extInfo(p: *anyopaque, entity: usize, slot: []const u8) ?TransferInfo {
    for (core_of(p).infos.items) |e| {
        if (e.entity == entity and std.mem.eql(u8, e.slot, slot)) return e.info;
    }
    return null;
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
        if (std.mem.eql(u8, t.direction, "read")) {
            if (t.range) |r| set_header(headers, "range", range_header(r));
            if (self.core.identity()) set_header(headers, "accept-encoding", "identity");
        } else if (t.repr_digest) |d| {
            set_header(headers, "repr-digest", d);
        }
        if (t.if_match) |v| set_header(headers, "if-match", v);
        if (t.if_none_match) |v| set_header(headers, "if-none-match", v);
    }

    // What an upload's answer says of the stored version.
    fn preDone(_: *BinaryFeature, ctx: *Context) void {
        const t = ctx.transfer() orelse return;
        if (t.tick == null or !std.mem.eql(u8, t.direction, "write")) return;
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
