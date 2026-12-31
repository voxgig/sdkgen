// Per-call control state (mirrors go core/control.go).

const std = @import("std");
const h = @import("helpers.zig");
const err = @import("error.zig");
const binary = @import("binary.zig");
const ctxmod = @import("context.zig");
const response_mod = @import("response.zig");
const Value = h.Value;

pub const Control = struct {
    throw: ?bool = null,
    err: ?*err.ProjectNameError = null,
    // explain / paging are Value maps when supplied (.null otherwise). They
    // are the caller's own maps (reference-shared), so recorded entries are
    // visible to the caller after the operation completes.
    explain: Value = .{ .null = {} },
    actor: []const u8 = "",
    paging: Value = .{ .null = {} },
    // Set by an entity's binary handle: the slot and the direction its bytes move.
    transfer: ?*Transfer = null,
    // Cancels the request: a function value answering true once cancelled,
    // such as cancel_signal over a flag another thread sets.
    signal: Value = .{ .null = {} },
    // One of the point's declared response types, sent as Accept.
    accept: ?[]const u8 = null,
    // Headers for this call alone, over the client's headers option; a null
    // removes one.
    headers: Value = .{ .null = {} },

    pub fn make() *Control {
        const c = h.A().create(Control) catch unreachable;
        c.* = .{};
        return c;
    }

    pub fn has_explain(self: *const Control) bool {
        return self.explain == .object;
    }

    pub fn cancelled(self: *const Control) bool {
        return signal_cancelled(self.signal);
    }
};

// The record of one move of an entity's bytes, made by its binary handle and
// shared by the context, the transport and the feature that moves them.
pub const Transfer = struct {
    slot: []const u8 = "",
    direction: []const u8 = "",
    bytes: ?[]const u8 = null,
    count: u64 = 0,
    total: ?u64 = null,
    attempt: u32 = 0,
    status: ?i64 = null,
    range: ?ByteRange = null,
    if_match: ?[]const u8 = null,
    if_none_match: ?[]const u8 = null,
    accept_whole: bool = false,
    repr_digest: ?[]const u8 = null,
    info: ?TransferInfo = null,
    // Set by the binary feature: its copy of a response body, and the
    // progress counter the body plan and the copy call.
    receive: ?Receive = null,
    tick: ?Tick = null,
    // Polled between chunks; set means the caller cancelled.
    cancel: ?*std.atomic.Value(bool) = null,
    signal: Value = .{ .null = {} },
    // A download stream() defers until the operation is done.
    chunks: ?binary.Reader = null,
    // The limit that lapsed while a body moved, which a read reports.
    lapse: ?*err.ProjectNameError = null,
    // A stream() handed to its caller: recorded with no byte count.
    streamed: bool = false,
    // A resume: the validator sent as If-Range, the token it continues,
    // whether a failed save keeps its partial, and whether the last answer
    // restarted the file (null: Phase 2's `attempt > 1`).
    if_range: ?[]const u8 = null,
    resume_from: ?*const ResumeToken = null,
    keep_partial: bool = false,
    restarted: ?bool = null,
    // One run of an upload session's offset read or append.
    session: ?*SessionWire = null,

    pub fn make(slot: []const u8, direction: []const u8) *Transfer {
        const t = h.A().create(Transfer) catch unreachable;
        t.* = .{ .slot = slot, .direction = direction };
        return t;
    }

    // The call's signal cancels a transfer as its flag does.
    pub fn cancelled(self: *const Transfer) bool {
        if (signal_cancelled(self.signal)) return true;
        const c = self.cancel orelse return false;
        return c.load(.seq_cst);
    }

    pub fn tickNow(self: *Transfer, last: bool) void {
        if (self.tick) |t| t.call(t.ptr, self, last);
    }
};

pub const MatchPair = struct { key: []const u8, value: []const u8 };

// The token of a kept partial download: plain data, never bytes or a path.
// `part` is the partial's base name; `sha256` binds its content. Request data
// is a closed value union, so the token is a record of its own with a JSON
// form. A copy handed to a caller is freed with `deinit` on its allocator.
pub const ResumeToken = struct {
    entity: []const u8 = "",
    match: []const MatchPair = &.{},
    slot: []const u8 = "",
    part: []const u8 = "",
    offset: u64 = 0,
    size: u64 = 0,
    etag: []const u8 = "",
    sha256: []const u8 = "",

    pub fn clone(self: ResumeToken, a: std.mem.Allocator) std.mem.Allocator.Error!ResumeToken {
        var out: ResumeToken = .{ .offset = self.offset, .size = self.size };
        errdefer out.deinit(a);
        const pairs = try a.alloc(MatchPair, self.match.len);
        for (pairs) |*p| p.* = .{ .key = "", .value = "" };
        out.match = pairs;
        for (self.match, 0..) |m, i| {
            pairs[i].key = try a.dupe(u8, m.key);
            pairs[i].value = try a.dupe(u8, m.value);
        }
        out.entity = try a.dupe(u8, self.entity);
        out.slot = try a.dupe(u8, self.slot);
        out.part = try a.dupe(u8, self.part);
        out.etag = try a.dupe(u8, self.etag);
        out.sha256 = try a.dupe(u8, self.sha256);
        return out;
    }

    pub fn deinit(self: *ResumeToken, a: std.mem.Allocator) void {
        for (self.match) |m| {
            a.free(m.key);
            a.free(m.value);
        }
        a.free(self.match);
        a.free(self.entity);
        a.free(self.slot);
        a.free(self.part);
        a.free(self.etag);
        a.free(self.sha256);
        self.* = .{};
    }

    pub fn toJson(self: ResumeToken, a: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        var aw: std.Io.Writer.Allocating = .init(a);
        errdefer aw.deinit();
        var s: std.json.Stringify = .{ .writer = &aw.writer };
        self.jsonWrite(&s) catch return error.OutOfMemory;
        return aw.toOwnedSlice();
    }

    fn jsonWrite(self: ResumeToken, s: *std.json.Stringify) std.json.Stringify.Error!void {
        try s.beginObject();
        try s.objectField("binary$");
        try s.write("resume");
        try s.objectField("entity");
        try s.write(self.entity);
        try s.objectField("match");
        try s.beginObject();
        for (self.match) |m| {
            try s.objectField(m.key);
            try s.write(m.value);
        }
        try s.endObject();
        try s.objectField("slot");
        try s.write(self.slot);
        try s.objectField("part");
        try s.write(self.part);
        try s.objectField("offset");
        try s.write(self.offset);
        try s.objectField("size");
        try s.write(self.size);
        try s.objectField("etag");
        try s.write(self.etag);
        try s.objectField("sha256");
        try s.write(self.sha256);
        try s.endObject();
    }

    pub const Read = union(enum) { ok: ResumeToken, err: *err.ProjectNameError };

    // A token read back from its JSON form; anything else is no token. An
    // offset or a size past u64 does not fit.
    pub fn fromJson(a: std.mem.Allocator, text: []const u8) Read {
        const invalid = struct {
            fn f(why: []const u8) Read {
                return .{ .err = err.ProjectNameError.make("binary_resume_invalid", std.fmt.allocPrint(h.A(), "The resume token does not fit this download: {s}.", .{why}) catch why) };
            }
        }.f;
        var parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return invalid("it is not a resume token");
        defer parsed.deinit();
        const v = parsed.value;
        if (v != .object) return invalid("it is not a resume token");
        const tag = v.object.get("binary$") orelse return invalid("it is not a resume token");
        if (tag != .string or !std.mem.eql(u8, tag.string, "resume")) return invalid("it is not a resume token");
        const offset = jsonWhole(v.object.get("offset")) orelse return invalid("its offset is not within its size");
        const size = jsonWhole(v.object.get("size")) orelse return invalid("its offset is not within its size");
        var pairs: std.ArrayList(MatchPair) = .empty;
        defer pairs.deinit(a);
        if (v.object.get("match")) |m| {
            if (m == .object) {
                var it = m.object.iterator();
                while (it.next()) |kv| {
                    if (kv.value_ptr.* != .string) return invalid("it is for another record");
                    pairs.append(a, .{ .key = kv.key_ptr.*, .value = kv.value_ptr.*.string }) catch return invalid("it is not a resume token");
                }
            }
        }
        sortPairs(pairs.items);
        const text_of = struct {
            fn f(o: std.json.ObjectMap, k: []const u8) []const u8 {
                const x = o.get(k) orelse return "";
                return if (x == .string) x.string else "";
            }
        }.f;
        const view: ResumeToken = .{
            .entity = text_of(v.object, "entity"),
            .match = pairs.items,
            .slot = text_of(v.object, "slot"),
            .part = text_of(v.object, "part"),
            .offset = offset,
            .size = size,
            .etag = text_of(v.object, "etag"),
            .sha256 = text_of(v.object, "sha256"),
        };
        return .{ .ok = view.clone(a) catch return invalid("it is not a resume token") };
    }
};

// What an upload session's run sends beyond its operation, and the headers
// of the answer it got, which the driver reads.
pub const SessionWire = struct {
    dialect: []const u8,
    phase: []const u8,
    headers: []const [2][]const u8,
    answer: Value = .{ .null = {} },
};

// The token of an upload session: plain data, and a capability. `url` is the
// create's absolute Location, `sha256` the digest of the bytes the server has
// acknowledged (both "" when there is none), `refused` the status its target
// refused the upload with. A copy handed to a caller is freed with `deinit` on
// its allocator.
pub const SessionToken = struct {
    entity: []const u8 = "",
    dialect: []const u8 = "",
    match: []const MatchPair = &.{},
    offset: u64 = 0,
    size: ?u64 = null,
    url: []const u8 = "",
    sha256: []const u8 = "",
    refused: ?i64 = null,

    pub fn clone(self: SessionToken, a: std.mem.Allocator) std.mem.Allocator.Error!SessionToken {
        var out: SessionToken = .{ .offset = self.offset, .size = self.size, .refused = self.refused };
        errdefer out.deinit(a);
        const pairs = try a.alloc(MatchPair, self.match.len);
        for (pairs) |*p| p.* = .{ .key = "", .value = "" };
        out.match = pairs;
        for (self.match, 0..) |m, i| {
            pairs[i].key = try a.dupe(u8, m.key);
            pairs[i].value = try a.dupe(u8, m.value);
        }
        out.entity = try a.dupe(u8, self.entity);
        out.dialect = try a.dupe(u8, self.dialect);
        out.url = try a.dupe(u8, self.url);
        out.sha256 = try a.dupe(u8, self.sha256);
        return out;
    }

    pub fn deinit(self: *SessionToken, a: std.mem.Allocator) void {
        for (self.match) |m| {
            a.free(m.key);
            a.free(m.value);
        }
        a.free(self.match);
        a.free(self.entity);
        a.free(self.dialect);
        a.free(self.url);
        a.free(self.sha256);
        self.* = .{};
    }

    pub fn toJson(self: SessionToken, a: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        var aw: std.Io.Writer.Allocating = .init(a);
        errdefer aw.deinit();
        var s: std.json.Stringify = .{ .writer = &aw.writer };
        self.jsonWrite(&s) catch return error.OutOfMemory;
        return aw.toOwnedSlice();
    }

    fn jsonWrite(self: SessionToken, s: *std.json.Stringify) std.json.Stringify.Error!void {
        try s.beginObject();
        try s.objectField("binary$");
        try s.write("session");
        try s.objectField("entity");
        try s.write(self.entity);
        try s.objectField("dialect");
        try s.write(self.dialect);
        try s.objectField("match");
        try s.beginObject();
        for (self.match) |m| {
            try s.objectField(m.key);
            try s.write(m.value);
        }
        try s.endObject();
        try s.objectField("offset");
        try s.write(self.offset);
        if (self.size) |n| {
            try s.objectField("size");
            try s.write(n);
        }
        if (0 < self.url.len) {
            try s.objectField("url");
            try s.write(self.url);
        }
        if (0 < self.sha256.len) {
            try s.objectField("sha256");
            try s.write(self.sha256);
        }
        if (self.refused) |status| {
            try s.objectField("refused");
            try s.write(status);
        }
        try s.endObject();
    }

    pub const Read = union(enum) { ok: SessionToken, err: *err.ProjectNameError };

    // A token read back from its JSON form: what the struct cannot hold is
    // refused here, the rest by the entity's resume. A match value is a
    // scalar, kept as its text; an offset or a size past u64 does not fit.
    pub fn fromJson(a: std.mem.Allocator, text: []const u8) Read {
        const invalid = struct {
            fn f(why: []const u8) Read {
                return .{ .err = err.ProjectNameError.make("binary_resume_invalid", std.fmt.allocPrint(h.A(), "The resume token {s}.", .{why}) catch why) };
            }
        }.f;
        var parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return invalid("is not an upload session's");
        defer parsed.deinit();
        const v = parsed.value;
        if (v != .object) return invalid("is not an upload session's");
        const tag = v.object.get("binary$") orelse return invalid("is not an upload session's");
        if (tag != .string or !std.mem.eql(u8, tag.string, "session")) return invalid("is not an upload session's");
        const text_of = struct {
            fn f(o: std.json.ObjectMap, k: []const u8) ?[]const u8 {
                const x = o.get(k) orelse return "";
                return switch (x) {
                    .string => |s| s,
                    .null => "",
                    else => null,
                };
            }
        }.f;
        var pairs: std.ArrayList(MatchPair) = .empty;
        defer pairs.deinit(a);
        var texts: std.ArrayList([]u8) = .empty;
        defer {
            for (texts.items) |t| a.free(t);
            texts.deinit(a);
        }
        const m = v.object.get("match") orelse return invalid("names no record");
        if (m != .object) return invalid("names no record");
        var it = m.object.iterator();
        while (it.next()) |kv| {
            const value: []const u8 = switch (kv.value_ptr.*) {
                .string => |s| s,
                .null => continue,
                .integer, .float, .number_string, .bool => blk: {
                    const t = std.json.Stringify.valueAlloc(a, kv.value_ptr.*, .{}) catch return invalid("names no record");
                    texts.append(a, t) catch return invalid("names no record");
                    break :blk t;
                },
                else => return invalid("names no record"),
            };
            pairs.append(a, .{ .key = kv.key_ptr.*, .value = value }) catch return invalid("names no record");
        }
        sortPairs(pairs.items);
        const offset = jsonWhole(v.object.get("offset")) orelse return invalid("holds no whole offset and size");
        const size: ?u64 = if (v.object.get("size")) |sv| (if (sv == .null) null else jsonWhole(sv) orelse return invalid("holds no whole offset and size")) else null;
        const view: SessionToken = .{
            .entity = text_of(v.object, "entity") orelse return invalid("is for another entity or dialect"),
            .dialect = text_of(v.object, "dialect") orelse return invalid("is for another entity or dialect"),
            .match = pairs.items,
            .offset = offset,
            .size = size,
            .url = text_of(v.object, "url") orelse return invalid("holds a session URL that is not http or https"),
            .sha256 = text_of(v.object, "sha256") orelse return invalid("holds a digest that is not a SHA-256 value"),
            .refused = if (v.object.get("refused")) |r| switch (r) {
                .null => null,
                .integer => |status| status,
                else => return invalid("is of an upload that was refused: open a new one"),
            } else null,
        };
        return .{ .ok = view.clone(a) catch return invalid("is not an upload session's") };
    }
};

pub fn sortPairs(pairs: []MatchPair) void {
    std.mem.sort(MatchPair, pairs, {}, struct {
        fn less(_: void, x: MatchPair, y: MatchPair) bool {
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.less);
}

fn jsonWhole(v: ?std.json.Value) ?u64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| if (0 <= i) @intCast(i) else null,
        .number_string => |s| std.fmt.parseInt(u64, s, 10) catch null,
        .float => |f| if (std.math.isFinite(f) and @floor(f) == f and 0 <= f and f < 18446744073709551616.0) @intFromFloat(f) else null,
        else => null,
    };
}

pub const Receive = struct {
    ptr: *anyopaque,
    call: *const fn (ptr: *anyopaque, ctx: *ctxmod.Context, response: *response_mod.Response) err.E!void,
};

pub const Tick = struct {
    ptr: *anyopaque,
    call: *const fn (ptr: *anyopaque, transfer: *Transfer, last: bool) void,
};

pub const ByteRange = union(enum) {
    span: struct { start: u64, length: u64 },
    last: u64,
};

pub const DigestInfo = struct {
    algorithm: []const u8,
    verified: bool,
    // Why a digest was not compared: `coded`.
    reason: ?[]const u8 = null,
};

pub const RangeInfo = struct {
    start: u64,
    end: u64,
    total: ?u64 = null,
};

// What the server said of a transfer, as plain data.
pub const TransferInfo = struct {
    status: i64 = 0,
    name: ?[]const u8 = null,
    size: ?u64 = null,
    ty: ?[]const u8 = null,
    etag: ?[]const u8 = null,
    digest: ?DigestInfo = null,
    range: ?RangeInfo = null,
};

pub const Progress = struct {
    slot: []const u8,
    direction: []const u8,
    count: u64,
    total: ?u64,
    attempt: u32,
    restarted: bool,
};

pub const ProgressFn = struct {
    ptr: *anyopaque,
    call: *const fn (ptr: *anyopaque, p: Progress) void,
};

// A binary handle's control: the operation's own control map, a progress
// callback, and the cancellation flag (zig's primitive here, polled between
// chunks).
pub const BinaryCtrl = struct {
    ctrl: Value = .{ .null = {} },
    progress: ?ProgressFn = null,
    cancel: ?*std.atomic.Value(bool) = null,
};

// True once `signal` (a function value, as above) answers true.
pub fn signal_cancelled(signal: Value) bool {
    if (signal != .function) return false;
    const answer = h.call_vfn(signal, h.vnull());
    return answer == .bool and answer.bool;
}

fn flag_read(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    const flag: *std.atomic.Value(bool) = @ptrCast(@alignCast(p));
    return h.vbool(flag.load(.seq_cst));
}

// A signal reading the flag: store true in it, from any thread, to cancel.
pub fn cancel_signal(flag: *std.atomic.Value(bool)) Value {
    return h.callable(@ptrCast(flag), flag_read);
}
