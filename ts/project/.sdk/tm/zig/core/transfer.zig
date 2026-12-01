// What a file transfer is held to beyond a record request: connect and idle
// limits instead of a deadline, a retry that never replays a spent stream,
// and the count of bytes it moved. This target ships no transport: the
// limits wrap the supplied system.fetch, which decides redirects for itself.

const std = @import("std");
const h = @import("helpers.zig");
const errmod = @import("error.zig");
const ctxmod = @import("context.zig");
const control = @import("control.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const SdkError = errmod.ProjectNameError;
const Transfer = control.Transfer;

pub const TRANSFER_CONNECT: u64 = 10000;
pub const TRANSFER_IDLE: u64 = 30000;

const IDEMPOTENT = [_][]const u8{ "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" };

fn options(ctx: *Context) Value {
    const client = ctx.client orelse return h.vnull();
    return client.options_map();
}

fn limit(v: Value, fallback: u64) u64 {
    return switch (v) {
        .integer => |i| if (0 <= i) @intCast(i) else fallback,
        .float => |f| if (std.math.isFinite(f) and 0 <= f and f <= 9.0e15) @intFromFloat(f) else fallback,
        else => fallback,
    };
}

pub const Limits = struct { connect: u64, idle: u64, now: Value = .{ .null = {} } };

// Zero switches a limit off. `now` is a suite's injected clock.
pub fn limits(ctx: *Context) Limits {
    const opts = h.getpath(&.{ "feature", "binary" }, options(ctx));
    return .{
        .connect = limit(h.getp(opts, "connect"), TRANSFER_CONNECT),
        .idle = limit(h.getp(opts, "idle"), TRANSFER_IDLE),
        .now = h.getp(opts, "now"),
    };
}

pub fn timeoutError(kind: []const u8, ms: u64) *SdkError {
    const what = if (std.mem.eql(u8, kind, "connect")) "did not start within its connect timeout" else "moved no byte within its idle timeout";
    const e = SdkError.make("timeout", std.fmt.allocPrint(h.A(), "File transfer {s} of {d}ms", .{ what, ms }) catch "File transfer timed out");
    e.timeout = h.jo(&.{ .{ "kind", h.vstr(kind) }, .{ "ms", h.vnum(@intCast(ms)) } });
    return e;
}

// One exchange's clock: connect until the first byte moves either way,
// idle while a chunk is being produced.
const Clock = struct {
    t: *Transfer,
    lim: Limits,
    start: i64,
    moved: bool = false,
    last: i64 = 0,

    fn now(self: *Clock) i64 {
        if (self.lim.now != .function) return h.now_ms();
        return switch (h.call_vfn(self.lim.now, h.vnull())) {
            .integer => |i| i,
            .float => |f| if (std.math.isFinite(f) and @abs(f) < 9.0e15) @intFromFloat(f) else h.now_ms(),
            else => h.now_ms(),
        };
    }

    fn lapse(self: *Clock, kind: []const u8, ms: u64) void {
        if (self.t.lapse == null) self.t.lapse = timeoutError(kind, ms);
    }

    // Before a request chunk: has the connect phase, or the wait since the
    // last chunk the transport took, run out?
    fn connectHeld(self: *Clock) bool {
        if (self.moved) {
            if (0 < self.lim.idle and @as(i64, @intCast(self.lim.idle)) < self.now() -| self.last) {
                self.lapse("idle", self.lim.idle);
                return false;
            }
            return true;
        }
        if (0 == self.lim.connect) return true;
        if (@as(i64, @intCast(self.lim.connect)) < self.now() -| self.start) {
            self.lapse("connect", self.lim.connect);
            return false;
        }
        return true;
    }

    // After a chunk: did producing it take longer than idle allows?
    fn idleHeld(self: *Clock, began: i64) bool {
        if (0 == self.lim.idle) return true;
        if (@as(i64, @intCast(self.lim.idle)) < self.now() -| began) {
            self.lapse("idle", self.lim.idle);
            return false;
        }
        return true;
    }
};

// A chunk function under the clock; once a limit lapses it reads no more.
const Ticking = struct {
    inner: Value,
    clock: *Clock,
    request: bool,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Ticking = @ptrCast(@alignCast(p));
        const c = self.clock;
        if (c.t.lapse != null) return h.vnull();
        if (self.request and !c.connectHeld()) return h.vnull();
        const began = c.now();
        const chunk = h.call_vfn(self.inner, h.vnull());
        if (!c.idleHeld(began)) return h.vnull();
        c.moved = true;
        c.last = c.now();
        return chunk;
    }
};

fn ticking(inner: Value, clock: *Clock, request: bool) Value {
    const w = h.A().create(Ticking) catch unreachable;
    w.* = .{ .inner = inner, .clock = clock, .request = request };
    return h.callable(@ptrCast(w), Ticking.call);
}

const Reopen = struct {
    inner: Value,
    clock: *Clock,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Reopen = @ptrCast(@alignCast(p));
        return ticking(h.call_vfn(self.inner, h.vnull()), self.clock, true);
    }
};

// Runs one exchange of a file transfer through the supplied fetch under its
// connect and idle limits. The fetch is called synchronously, so a limit is
// seen as it is crossed: at the next chunk either way, or when the fetch
// returns; the lapse then fails the call, or the read waiting on the body.
pub fn timedFetch(ctx: *Context, t: *Transfer, fetch: Value, fullurl: []const u8, fetchdef: Value) Value {
    const lim = limits(ctx);
    if (0 == lim.connect and 0 == lim.idle) {
        return h.call_vfn(fetch, h.ja(&.{ h.vstr(fullurl), fetchdef }));
    }
    const clock = h.A().create(Clock) catch unreachable;
    clock.* = .{ .t = t, .lim = lim, .start = 0 };
    clock.start = clock.now();
    t.lapse = null;

    const def = h.clone(fetchdef);
    if (h.getp(fetchdef, "body") == .function) h.setp(def, "body", ticking(h.getp(fetchdef, "body"), clock, true));
    if (h.getp(fetchdef, "reopen") == .function) {
        const r = h.A().create(Reopen) catch unreachable;
        r.* = .{ .inner = h.getp(fetchdef, "reopen"), .clock = clock };
        h.setp(def, "reopen", h.callable(@ptrCast(r), Reopen.call));
    }

    const out = h.call_vfn(fetch, h.ja(&.{ h.vstr(fullurl), def }));
    if (t.lapse) |e| return h.jo(&.{.{ "__lapse__", h.vstr(e.msg) }});
    if (!clock.moved and !clock.connectHeld()) return h.jo(&.{.{ "__lapse__", h.vstr(t.lapse.?.msg) }});
    clock.moved = true;
    if (h.getp(out, "stream") == .function) h.setp(out, "stream", ticking(h.getp(out, "stream"), clock, false));
    return out;
}

// A method whose request may be sent again with the same effect, or one the
// idempotency feature keyed.
pub fn idempotent(ctx: *Context, fetchdef: Value) bool {
    const method = h.get_str(fetchdef, "method") orelse "GET";
    for (IDEMPOTENT) |m| {
        if (std.ascii.eqlIgnoreCase(m, method)) return true;
    }
    const name = h.get_str(h.getpath(&.{ "feature", "idempotency" }, options(ctx)), "header") orelse "idempotency-key";
    const headers = h.getp(fetchdef, "headers");
    if (headers != .object) return false;
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) return true;
    }
    return false;
}

pub const Moved = struct { slot: []const u8, direction: []const u8, bytes: u64 };

// The bytes a transfer moved, for a record of it; never the bytes themselves.
pub fn transferMoved(ctx: *Context) ?Moved {
    const t = ctx.transfer() orelse return null;
    var bytes: u64 = 0;
    if (0 < t.attempt or 0 < t.count) {
        bytes = t.count;
    } else if (std.mem.eql(u8, t.direction, "read")) {
        bytes = if (t.bytes) |b| b.len else 0;
    } else if (ctx.spec) |spec| {
        bytes = switch (spec.body) {
            .string => |s| s.len,
            else => 0,
        };
    }
    return .{ .slot = t.slot, .direction = t.direction, .bytes = bytes };
}
