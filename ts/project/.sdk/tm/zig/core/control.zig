// Per-call control state (mirrors go core/control.go).

const std = @import("std");
const h = @import("helpers.zig");
const err = @import("error.zig");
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

pub const Transfer = struct {
    slot: []const u8 = "",
    direction: []const u8 = "",
    bytes: ?[]const u8 = null,

    pub fn make(slot: []const u8, direction: []const u8) *Transfer {
        const t = h.A().create(Transfer) catch unreachable;
        t.* = .{ .slot = slot, .direction = direction };
        return t;
    }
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
