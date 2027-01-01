// File content a caller hands the SDK, the lift of the point's binary fields
// out of the request data, and the item order a form or multipart body
// carries (the zig port of tm/ts/src/utility/BinaryUtility.ts).

const std = @import("std");
const h = @import("helpers.zig");
const err = @import("error.zig");
const control_mod = @import("control.zig");
const ctxmod = @import("context.zig");
const schema = @import("schema.zig");
const option = @import("../utility/option.zig");
const types = @import("types.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const E = err.E;

pub const RAW_BODY = "$body";

pub const DEFAULT_MAX_BUFFER: usize = 16777216;

pub const SdkError = err.ProjectNameError;

pub const ReadResult = union(enum) {
    n: usize,
    err: *SdkError,
};

// A reader of bytes: a source's content, a plan, a response body. Zero is
// the end.
pub const Reader = struct {
    ptr: *anyopaque,
    readFn: *const fn (ptr: *anyopaque, buf: []u8) ReadResult,
    // Lets go of what the reader holds (a file, a body); called once.
    closeFn: ?*const fn (ptr: *anyopaque) void = null,

    pub fn read(self: Reader, buf: []u8) ReadResult {
        return self.readFn(self.ptr, buf);
    }

    pub fn close(self: Reader) void {
        if (self.closeFn) |f| f(self.ptr);
    }
};

pub const OpenResult = union(enum) {
    ok: Reader,
    err: *SdkError,
};

// What a source beyond bytes answers: its size when known, whether it can
// be read again for another attempt, and a fresh reader for one attempt. Only
// a plugin of the binary feature makes one.
pub const SourceContent = struct {
    ptr: *anyopaque,
    kind: []const u8,
    size: ?u64,
    replayable: bool,
    spentFn: ?*const fn (ptr: *anyopaque) bool = null,
    openFn: *const fn (ptr: *anyopaque) OpenResult,
    // A fresh reader from an offset; a source without one is read from its
    // start and skips there, once.
    openAtFn: ?*const fn (ptr: *anyopaque, offset: u64) OpenResult = null,
    // Lets go of what the source holds once its request has ended, read or not.
    releaseFn: ?*const fn (ptr: *anyopaque) void = null,
};

// Held as given. A string is content, sent as it is: nothing here reads a
// path. `content` is a plugin's stream or file, read only as it is sent.
pub const BinarySource = struct {
    data: []const u8,
    name: ?[]const u8 = null,
    ty: ?[]const u8 = null,
    content: ?SourceContent = null,

    // The one source core builds: `BinarySource.bytes(data, name, type)`.
    pub fn bytes(data: []const u8, name: ?[]const u8, ty: ?[]const u8) BinarySource {
        const t: ?[]const u8 = if (ty) |s| (if (0 == s.len) null else s) else null;
        return .{ .data = data, .name = name, .ty = t };
    }

    pub fn size(self: BinarySource) usize {
        return self.data.len;
    }

    pub fn kind(self: BinarySource) []const u8 {
        return if (self.content) |c| c.kind else "bytes";
    }

    pub fn knownSize(self: BinarySource) ?u64 {
        return if (self.content) |c| c.size else self.data.len;
    }

    pub fn replayable(self: BinarySource) bool {
        return if (self.content) |c| c.replayable else true;
    }

    pub fn spent(self: BinarySource) bool {
        const c = self.content orelse return false;
        const f = c.spentFn orelse return false;
        return f(c.ptr);
    }

    // Read as it is sent, never held whole: a plugin's stream or file.
    pub fn streams(self: BinarySource) bool {
        return self.content != null;
    }

    pub fn open(self: BinarySource) OpenResult {
        if (self.content) |c| return c.openFn(c.ptr);
        return .{ .ok = bytesReader(self.data) };
    }

    // A reader of the content from `offset`, for one attempt.
    pub fn openAt(self: BinarySource, offset: u64) OpenResult {
        const c = self.content orelse
            return .{ .ok = bytesReader(self.data[@intCast(@min(offset, @as(u64, self.data.len)))..]) };
        if (c.openAtFn) |f| return f(c.ptr, offset);
        const reader = switch (c.openFn(c.ptr)) {
            .err => |e| return .{ .err = e },
            .ok => |r| r,
        };
        var left = offset;
        var buf: [16384]u8 = undefined;
        while (0 < left) {
            const want: usize = @intCast(@min(left, @as(u64, buf.len)));
            switch (reader.read(buf[0..want])) {
                .err => |e| {
                    reader.close();
                    return .{ .err = e };
                },
                .n => |n| {
                    if (0 == n) break;
                    left -= n;
                },
            }
        }
        return .{ .ok = reader };
    }

    // Lets go of what the source holds; a stream never read is let go too.
    pub fn release(self: BinarySource) void {
        const c = self.content orelse return;
        if (c.releaseFn) |f| f(c.ptr);
    }

    // A source serialised anywhere is described, never copied, and never
    // names a path.
    pub fn to_value(self: BinarySource) Value {
        const desc = h.jo(&.{.{ "binary$", h.vstr(self.kind()) }});
        if (self.knownSize()) |n| h.setp(desc, "size", h.vnum(@intCast(n)));
        if (self.ty) |t| h.setp(desc, "type", h.vstr(t));
        return desc;
    }
};

const BytesReader = struct {
    data: []const u8,
    at: usize = 0,

    fn read(p: *anyopaque, buf: []u8) ReadResult {
        const self: *BytesReader = @ptrCast(@alignCast(p));
        const n = @min(buf.len, self.data.len - self.at);
        @memcpy(buf[0..n], self.data[self.at .. self.at + n]);
        self.at += n;
        return .{ .n = n };
    }
};

pub fn bytesReader(data: []const u8) Reader {
    const r = h.A().create(BytesReader) catch unreachable;
    r.* = .{ .data = data };
    return .{ .ptr = @ptrCast(r), .readFn = BytesReader.read };
}

pub fn plugin_inactive(what: []const u8, plugin: []const u8) *SdkError {
    return SdkError.make("binary_feature_inactive", fmt("{s} needs the binary feature's {s} plugin, " ++
        "which this SDK does not have active.", .{ what, plugin }));
}

pub fn aborted() *SdkError {
    return SdkError.make("request_aborted", "The request was aborted.");
}

pub const PlanPart = union(enum) {
    bytes: []const u8,
    source: BinarySource,
};

// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
pub const BodyPlan = struct {
    parts: []const PlanPart,
    ty: ?[]const u8 = null,
    // What a source returned while the transport read it, which the
    // transport reports as its own failure.
    failure: ?*SdkError = null,
    opened: std.ArrayList(*PlanReader) = .empty,

    pub fn make(parts: []const PlanPart, ty: ?[]const u8) *BodyPlan {
        const p = h.A().create(BodyPlan) catch unreachable;
        p.* = .{ .parts = parts, .ty = ty };
        return p;
    }

    pub fn size(self: *const BodyPlan) ?u64 {
        var total: u64 = 0;
        for (self.parts) |part| {
            total += switch (part) {
                .bytes => |b| b.len,
                .source => |s| s.knownSize() orelse return null,
            };
        }
        return total;
    }

    pub fn replayable(self: *const BodyPlan) bool {
        for (self.parts) |part| {
            if (part == .source and !part.source.replayable()) return false;
        }
        return true;
    }

    pub fn spent(self: *const BodyPlan) bool {
        for (self.parts) |part| {
            if (part == .source and part.source.spent()) return true;
        }
        return false;
    }

    // One attempt's body, at constant memory.
    pub fn open(self: *BodyPlan, transfer: ?*control_mod.Transfer) Reader {
        if (transfer) |t| {
            t.attempt += 1;
            t.count = 0;
        }
        const r = h.A().create(PlanReader) catch unreachable;
        r.* = .{ .plan = self, .transfer = transfer };
        self.opened.append(h.A(), r) catch {};
        return .{ .ptr = @ptrCast(r), .readFn = PlanReader.read, .closeFn = PlanReader.close };
    }

    // A request that declares no bytes is whole with its headers, so what its
    // sources give is seen before they go.
    pub fn checkEmpty(self: *BodyPlan) ?*SdkError {
        if (0 != (self.size() orelse 1)) return null;
        const reader = self.opened.getLastOrNull() orelse return null;
        var one: [1]u8 = undefined;
        return switch (PlanReader.read(@ptrCast(reader), &one)) {
            .err => |e| e,
            .n => null,
        };
    }

    // Every reader the plan opened closes what it holds, and each source lets
    // go of what it was never asked for.
    pub fn release(self: *BodyPlan) void {
        for (self.opened.items) |r| PlanReader.close(@ptrCast(r));
        for (self.parts) |part| {
            if (part != .source) continue;
            const c = part.source.content orelse continue;
            if (c.releaseFn) |f| f(c.ptr);
        }
    }

    pub fn to_value(self: *const BodyPlan) Value {
        const desc = h.jo(&.{.{ "binary$", h.vstr("stream") }});
        if (self.size()) |n| h.setp(desc, "size", h.vnum(@intCast(n)));
        if (self.ty) |t| h.setp(desc, "type", h.vstr(t));
        return desc;
    }
};

const PlanReader = struct {
    plan: *BodyPlan,
    transfer: ?*control_mod.Transfer,
    at: usize = 0,
    cur: ?Reader = null,

    fn close(p: *anyopaque) void {
        const self: *PlanReader = @ptrCast(@alignCast(p));
        if (self.cur) |cur| cur.close();
        self.cur = null;
        self.at = self.plan.parts.len;
    }

    fn fail(self: *PlanReader, e: *SdkError) ReadResult {
        self.plan.failure = e;
        return .{ .err = e };
    }

    fn read(p: *anyopaque, buf: []u8) ReadResult {
        const self: *PlanReader = @ptrCast(@alignCast(p));
        while (true) {
            if (self.transfer) |t| {
                if (t.cancelled()) return self.fail(aborted());
            }
            if (self.cur) |cur| {
                switch (cur.read(buf)) {
                    .err => |e| return self.fail(e),
                    .n => |n| {
                        if (0 < n) {
                            if (self.transfer) |t| {
                                t.count += n;
                                t.tickNow(false);
                            }
                            return .{ .n = n };
                        }
                        cur.close();
                        self.cur = null;
                    },
                }
            }
            if (self.plan.parts.len <= self.at) return .{ .n = 0 };
            const part = self.plan.parts[self.at];
            self.at += 1;
            self.cur = switch (part) {
                .bytes => |b| bytesReader(b),
                .source => |src| switch (src.open()) {
                    .err => |e| return self.fail(e),
                    .ok => |rd| rd,
                },
            };
        }
    }
};

// What the last transfer of each slot recorded, kept by the entity so it
// lives exactly as long as the entity does.
pub const SlotInfos = std.StringHashMapUnmanaged(control_mod.TransferInfo);

// The token of each slot's last kept partial, kept beside the infos.
pub const SlotTokens = std.StringHashMapUnmanaged(control_mod.ResumeToken);

// An upload session as the entity's model fact says: its dialect and the
// operations that append and read its offset.
pub const SessionDef = struct {
    dialect: []const u8,
    append: []const u8,
    offset: []const u8,
};

// What the SDK knows of one upload session, kept on its entity instance and
// gone with it: where the create said it is, and how far it has gone.
pub const SessionState = struct {
    location: ?[]const u8 = null,
    origin: ?[]const u8 = null,
    size: ?u64 = null,
    offset: ?u64 = null,
    sha256: ?[]const u8 = null,
    resumed: bool = false,
    refused: ?i64 = null,
};

// The call a session entity hands the feature: its record, its fact, its
// context, and one run of one of its own operations.
pub const SessionCall = struct {
    state: *SessionState,
    def: SessionDef,
    entity_name: []const u8,
    ctx: *Context,
    entity: types.Entity,
    run_ptr: *anyopaque,
    run: *const fn (ptr: *anyopaque, op: []const u8, ctrl: Value, opwith: OpWith) ?*SdkError,

    pub fn runOp(self: SessionCall, op: []const u8, ctrl: Value, opwith: OpWith) ?*SdkError {
        return self.run(self.run_ptr, op, ctrl, opwith);
    }
};

// The call a binary handle hands the feature: the slot, its direction and
// point selection, and one run of the entity's own operation.
pub const BinaryCall = struct {
    // The entity's own.
    ctx: *Context,
    infos: *SlotInfos,
    tokens: *SlotTokens,
    entity_name: []const u8,
    // The entity's match, sorted by key, which a resume token names.
    matched: []const control_mod.MatchPair = &.{},
    slot: []const u8,
    direction: []const u8,
    select: Value,
    run_ptr: *anyopaque,
    run: *const fn (ptr: *anyopaque, select: Value, ctrl: Value, opwith: OpWith) ?*SdkError,

    pub fn runOp(self: BinaryCall, ctrl: Value, opwith: OpWith) ?*SdkError {
        return self.run(self.run_ptr, self.select, ctrl, opwith);
    }
};

// Where pipe() writes: a callback per chunk.
pub const Sink = struct {
    ptr: *anyopaque,
    write: *const fn (ptr: *anyopaque, chunk: []const u8) ?*SdkError,
};

// A download as it arrives, one chunk in memory. Its last read verifies the
// length and the digest; it does not resume.
pub const BinaryReadStream = struct {
    inner: ?Reader,
    transfer: *control_mod.Transfer,

    pub fn read(self: *BinaryReadStream, buf: []u8) ReadResult {
        const inner = self.inner orelse return .{ .n = 0 };
        const got = inner.read(buf);
        if (got == .n and 0 == got.n) {
            self.inner = null;
            self.transfer.tickNow(true);
        }
        return got;
    }

    pub fn info(self: *const BinaryReadStream) ?control_mod.TransferInfo {
        return self.transfer.info;
    }

    // Lets the response go whether or not a chunk was read; twice is harmless.
    pub fn cancel(self: *BinaryReadStream) void {
        if (self.inner) |inner| inner.close();
        self.inner = null;
    }
};

pub fn Res(comptime T: type) type {
    return union(enum) {
        ok: T,
        err: *SdkError,
    };
}

// The active binary feature, as the client holds it: the seam the handle and
// the client's source constructors delegate to.
pub const BinaryExt = struct {
    ptr: *anyopaque,
    streamSource: *const fn (ptr: *anyopaque, reader: Reader, size: ?u64, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource),
    pathSource: *const fn (ptr: *anyopaque, path: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource),
    bytes: *const fn (ptr: *anyopaque, call: BinaryCall, opts: Value, ctrl: control_mod.BinaryCtrl) Res([]const u8),
    stream: *const fn (ptr: *anyopaque, call: BinaryCall, opts: Value, ctrl: control_mod.BinaryCtrl) Res(*BinaryReadStream),
    pipe: *const fn (ptr: *anyopaque, call: BinaryCall, sink: Sink, opts: Value, ctrl: control_mod.BinaryCtrl) ?*SdkError,
    save: *const fn (ptr: *anyopaque, call: BinaryCall, path: []const u8, opts: Value, ctrl: control_mod.BinaryCtrl) ?*SdkError,
    saveResume: *const fn (ptr: *anyopaque, call: BinaryCall, path: []const u8, token: *const control_mod.ResumeToken, opts: Value, ctrl: control_mod.BinaryCtrl) ?*SdkError,
    saveInto: *const fn (ptr: *anyopaque, call: BinaryCall, dir: []const u8, opts: Value, ctrl: control_mod.BinaryCtrl) ?*SdkError,
    put: *const fn (ptr: *anyopaque, call: BinaryCall, source: BinarySource, opts: Value, ctrl: control_mod.BinaryCtrl) ?*SdkError,
    sessionSend: *const fn (ptr: *anyopaque, call: SessionCall, source: BinarySource, opts: Value, ctrl: control_mod.BinaryCtrl) ?*SdkError,
    sessionToken: *const fn (ptr: *anyopaque, call: SessionCall) control_mod.SessionToken,
    // Checks a token and makes `call`'s fresh instance the session it names.
    sessionResume: *const fn (ptr: *anyopaque, call: SessionCall, token: *const control_mod.SessionToken) ?*SdkError,
};

// A client's source constructors, `client.binary()`. Those beyond bytes
// belong to a plugin of the binary feature, reached while it is active.
pub const Binary = struct {
    ext: ?*const BinaryExt,

    pub fn bytes(_: Binary, data: []const u8, name: ?[]const u8, ty: ?[]const u8) BinarySource {
        return BinarySource.bytes(data, name, ty);
    }

    pub fn stream(self: Binary, reader: Reader, size: ?u64, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource) {
        const ext = self.ext orelse return .{ .err = plugin_inactive("client.binary.stream()", "stream") };
        return ext.streamSource(ext.ptr, reader, size, name, ty);
    }

    pub fn path(self: Binary, p: []const u8, name: ?[]const u8, ty: ?[]const u8) Res(BinarySource) {
        const ext = self.ext orelse return .{ .err = plugin_inactive("client.binary.path()", "fs") };
        return ext.pathSource(ext.ptr, p, name, ty);
    }
};

// The request data is a closed value union with no variant for a source, so
// sources travel beside it, by field name; a repeated name is a list.
pub const SourceEntry = struct {
    name: []const u8,
    source: BinarySource,
};

pub const Sources = []const SourceEntry;

// What an operation's with-form takes beside its data and control.
pub const OpWith = struct {
    sources: Sources = &.{},
    transfer: ?*control_mod.Transfer = null,
};

// A value moved out of the request data: a source the caller passed, or the
// data's own value under a binary name, which is content.
pub const Lifted = struct {
    name: []const u8,
    source: ?BinarySource = null,
    data: Value = .{ .null = {} },
};

pub const Encoded = struct {
    ty: []const u8,
    body: Value,
    plan: ?*BodyPlan = null,
};

pub const EncodeFn = *const fn (ctx: *Context, data: Value, lifted: []const Lifted) E!Encoded;

pub const ReadFn = *const fn (ctx: *Context) E!void;

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn as_size(v: Value) ?usize {
    return switch (v) {
        .integer => |i| if (0 <= i) @intCast(i) else null,
        .float => |f| if (std.math.isFinite(f) and 0 <= f) @intFromFloat(f) else null,
        else => null,
    };
}

pub fn max_buffer(ctx: *Context) usize {
    const transfer = @import("transfer.zig");
    const spec = transfer.numericOption(option.walk(schema.shared_optspec(), option.path("limit.buffer")), DEFAULT_MAX_BUFFER, 0);
    return @intCast(transfer.numericOption(option.option(ctx, option.entry("limit.buffer")), spec, 0));
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| {
        if (eql(n, name)) return true;
    }
    return false;
}

fn is_true(v: Value) bool {
    return v == .bool and v.bool;
}

// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
pub fn binary_names(point: Value) []const []const u8 {
    const body = h.getp(point, "body");
    const kind = h.get_str(body, "kind") orelse return &.{};
    if (eql(kind, "raw")) {
        const one = h.A().alloc([]const u8, 1) catch return &.{};
        one[0] = RAW_BODY;
        return one;
    }
    if (!eql(kind, "multipart") and !eql(kind, "form")) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    const fields = h.getp(body, "fields");
    if (fields == .array) {
        for (fields.array.data.items) |f| {
            if (!is_true(h.getp(f, "binary"))) continue;
            const name = h.get_str(f, "name") orelse continue;
            out.append(h.A(), name) catch {};
        }
    }
    return out.toOwnedSlice(h.A()) catch &.{};
}

// Moves the values of binary fields out of the request data, before a hook,
// a transform, validation or clean reads it. A source passed under any other
// name is refused. The data and the match hold no source, so the ts walk of
// them has nothing to find here.
pub fn lift_sources(ctx: *Context) E!void {
    if (ctx.sources != null) return;

    const names = binary_names(ctx.point);
    const passed = ctx.passed;
    ctx.passed = &.{};

    for (passed) |entry| {
        if (!contains(names, entry.name)) {
            return ctx.fail("binary_source_refused", fmt("A binary source was passed in \"{s}\", " ++
                "which is not a field the operation declares binary.", .{entry.name}));
        }
    }

    var lifted: std.ArrayList(Lifted) = .empty;
    if (ctx.reqdata == .object) {
        var any = false;
        for (names) |name| {
            if (ctx.reqdata.object.get(name) != null) any = true;
        }
        if (any) {
            const copy = h.omap();
            var it = ctx.reqdata.object.iterator();
            while (it.next()) |kv| {
                if (contains(names, kv.key_ptr.*)) {
                    lifted.append(h.A(), .{ .name = kv.key_ptr.*, .data = kv.value_ptr.* }) catch {};
                } else {
                    h.setp(copy, kv.key_ptr.*, kv.value_ptr.*);
                }
            }
            ctx.reqdata = copy;
        }
    }
    for (passed) |entry| {
        lifted.append(h.A(), .{ .name = entry.name, .source = entry.source }) catch {};
    }
    ctx.sources = lifted.toOwnedSlice(h.A()) catch &.{};
}

// A response the model declares to be bytes is read only through the entity's
// binary handle, never into its data.
pub fn bytes_refused(ctx: *Context) E!void {
    const response = h.getp(ctx.point, "response");
    const kind = h.get_str(response, "kind") orelse return;
    if (!eql(kind, "raw") or !is_true(h.getp(response, "binary")) or ctx.ctrl.transfer != null) return;
    const call = if (h.get_str(h.getp(ctx.point, "select"), "$action")) |a|
        fmt("binary(\"{s}\")", .{a})
    else
        "binary(\"\")";
    return ctx.fail("binary_sink_required", fmt("Operation \"{s}\" on entity \"{s}\" answers bytes, " ++
        "which never enter the entity's data: read them with entity.{s}.bytes().", .{ ctx.op.name, ctx.op.entity, call }));
}

// A plain value as the text of a form pair or a multipart part.
pub fn item_text(value: Value) []const u8 {
    return switch (value) {
        .string => |s| s,
        .number_string => |s| s,
        .bool => |b| if (b) "true" else "false",
        .integer => |i| fmt("{d}", .{i}),
        .float => |f| h.float_str(f),
        else => h.jsonify_compact(value),
    };
}

// One value a form or multipart body carries for a field.
pub const ItemValue = union(enum) {
    source: BinarySource,
    data: Value,
};

pub const BodyItem = struct {
    name: []const u8,
    field: Value,
    value: ItemValue,
    binary: bool,
};

fn str_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn lifted_has(lifted: []const Lifted, name: []const u8) bool {
    for (lifted) |l| {
        if (eql(l.name, name)) return true;
    }
    return false;
}

// Whether a value is a list that holds no list or map.
pub fn is_flat(value: Value) bool {
    if (value != .array) return false;
    for (value.array.data.items) |item| {
        if (item == .array or item == .object) return false;
    }
    return true;
}

pub const DeepPair = struct { name: []const u8, value: Value };

fn push_deep(pairs: *std.ArrayList(DeepPair), name: []const u8, value: Value) void {
    switch (value) {
        .null, .function => {},
        .array => |l| {
            const plain = is_flat(value);
            for (l.data.items, 0..) |item, at| {
                push_deep(pairs, if (plain) fmt("{s}[]", .{name}) else fmt("{s}[{d}]", .{ name, at }), item);
            }
        },
        .object => |m| {
            var it = m.iterator();
            while (it.next()) |kv| push_deep(pairs, fmt("{s}[{s}]", .{ name, kv.key_ptr.* }), kv.value_ptr.*);
        },
        else => pairs.append(h.A(), .{ .name = name, .value = value }) catch {},
    }
}

// A value as the pairs that brackets send: a map's under each name, a list's
// under [] where every item is plain, else under its position. A null sends
// nothing, nor does a function.
pub fn deep_pairs(name: []const u8, value: Value) []const DeepPair {
    var pairs: std.ArrayList(DeepPair) = .empty;
    push_deep(&pairs, name, value);
    return pairs.items;
}

// The values a form or multipart body carries, in wire order: the fields the
// model declares, in its order, then any other key of the data, in code point
// order. An array repeats its field per item, or is one value joined by the
// field's `join`; an absent or null value sends nothing.
pub fn body_items(body: Value, data: Value, lifted: []const Lifted) []const BodyItem {
    var fields: std.ArrayList(Value) = .empty;
    var declared: std.ArrayList([]const u8) = .empty;
    const fl = h.getp(body, "fields");
    if (fl == .array) {
        for (fl.array.data.items) |f| {
            const name = h.get_str(f, "name") orelse continue;
            fields.append(h.A(), f) catch {};
            declared.append(h.A(), name) catch {};
        }
    }

    var names: std.ArrayList([]const u8) = .empty;
    for (declared.items) |name| {
        const in_data = data == .object and data.object.get(name) != null;
        if (in_data or lifted_has(lifted, name)) names.append(h.A(), name) catch {};
    }
    var rest: std.ArrayList([]const u8) = .empty;
    if (data == .object) {
        var it = data.object.iterator();
        while (it.next()) |kv| {
            if (!contains(declared.items, kv.key_ptr.*)) rest.append(h.A(), kv.key_ptr.*) catch {};
        }
    }
    std.mem.sort([]const u8, rest.items, {}, str_less);
    names.appendSlice(h.A(), rest.items) catch {};

    var items: std.ArrayList(BodyItem) = .empty;
    for (names.items) |name| {
        var field: Value = h.jo(&.{.{ "name", h.vstr(name) }});
        for (fields.items, declared.items) |f, d| {
            if (eql(d, name)) {
                field = f;
                break;
            }
        }
        const binary = is_true(h.getp(field, "binary"));
        const deep = eql(h.get_str(field, "style") orelse "", "deepObject");

        var given: std.ArrayList(BinarySource) = .empty;
        for (lifted) |l| {
            if (!eql(l.name, name)) continue;
            if (l.source) |src| given.append(h.A(), src) catch {};
        }
        const many = 1 < given.items.len or is_true(h.getp(field, "list"));
        const wire = if (deep and many) fmt("{s}[]", .{name}) else name;
        for (given.items) |src| {
            items.append(h.A(), .{ .name = wire, .field = field, .value = .{ .source = src }, .binary = binary }) catch {};
        }
        if (0 < given.items.len) continue;

        var value: Value = h.vnull();
        var found = false;
        for (lifted) |l| {
            if (eql(l.name, name) and l.source == null) {
                value = l.data;
                found = true;
                break;
            }
        }
        if (!found) value = h.getp(data, name);

        if (deep) {
            for (deep_pairs(name, value)) |pair| {
                items.append(h.A(), .{ .name = pair.name, .field = field, .value = .{ .data = pair.value }, .binary = binary }) catch {};
            }
            continue;
        }

        switch (value) {
            .null => {},
            .array => |l| {
                const join = h.get_str(field, "join");
                if (!binary and join != null) {
                    var text: std.ArrayList(u8) = .empty;
                    var first = true;
                    for (l.data.items) |v| {
                        if (v == .null) continue;
                        if (!first) text.appendSlice(h.A(), join.?) catch {};
                        text.appendSlice(h.A(), item_text(v)) catch {};
                        first = false;
                    }
                    const joined = text.toOwnedSlice(h.A()) catch "";
                    items.append(h.A(), .{ .name = name, .field = field, .value = .{ .data = h.vstr(joined) }, .binary = binary }) catch {};
                } else {
                    for (l.data.items) |v| {
                        if (v == .null) continue;
                        items.append(h.A(), .{ .name = name, .field = field, .value = .{ .data = v }, .binary = binary }) catch {};
                    }
                }
            },
            else => items.append(h.A(), .{ .name = name, .field = field, .value = .{ .data = value }, .binary = binary }) catch {},
        }
    }
    return items.toOwnedSlice(h.A()) catch &.{};
}

// The bytes an item sends: a source's data, else the value's text.
pub fn item_bytes(value: ItemValue) []const u8 {
    return switch (value) {
        .source => |s| s.data,
        .data => |v| item_text(v),
    };
}
