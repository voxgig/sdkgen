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
