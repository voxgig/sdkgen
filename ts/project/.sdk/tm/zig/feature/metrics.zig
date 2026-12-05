// Statistics capture (mirrors go feature/metrics_feature.go / rust
// feature/metrics.rs). Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by the operation's first key
// (`<entity>.<op>`, or `<entity>.<op>:<action>` for a custom action). Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone) or
// fails (PreUnexpected); each operation is recorded exactly once (the
// per-context start marker in ctx.out is consumed on record). The clock is
// injectable (`now`) for deterministic tests.

const std = @import("std");
const h = @import("../core/helpers.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");
const transfer = @import("../core/transfer.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const OutVal = types.OutVal;

const METRICS_START_KEY: []const u8 = "metrics_start";

pub const MetricsBucket = struct {
    count: i64 = 0,
    ok: i64 = 0,
    err: i64 = 0,
    total_ms: i64 = 0,
    max_ms: i64 = 0,
    // Bytes file transfers moved; none until one is recorded.
    bytes: ?Bytes = null,
};

pub const Bytes = struct { read: u64 = 0, written: u64 = 0 };

pub const MetricsFeature = struct {
    name: []const u8 = "metrics",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },

    // Aggregates (mirrors the ts client._metrics record).
    total: MetricsBucket = .{},
    ops: std.StringHashMap(MetricsBucket),

    pub fn make() Feature {
        const self = h.A().create(MetricsFeature) catch unreachable;
        self.* = .{ .ops = std.StringHashMap(MetricsBucket).init(h.A()) };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn self_of(p: *anyopaque) *MetricsFeature {
        return @ptrCast(@alignCast(p));
    }

    fn record(self: *MetricsFeature, ctx: *Context, ok: bool) void {
        // Record once per operation: the missing start marker makes a second
        // call (PreDone followed by PreUnexpected on failure) a no-op.
        const taken = ctx.out.fetchRemove(METRICS_START_KEY) orelse return;
        var start: i64 = 0;
        var is_num = false;
        switch (taken.value) {
            .val => |v| switch (v) {
                .integer, .float => {
                    is_num = true;
                    start = h.to_int(v);
                },
                else => {},
            },
            else => {},
        }
        if (!is_num) {
            // Put back anything unexpected (should not happen).
            ctx.out_set(METRICS_START_KEY, taken.value);
            return;
        }

        const dur = @max(sup.fopt_now(self.options) - start, 0);

        const key = h.op_file_key(ctx);

        bump(&self.total, ok, dur);
        const gop = self.ops.getOrPut(key) catch return;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        bump(gop.value_ptr, ok, dur);

        // Bytes a file transfer moved, beside the counts; never the bytes.
        if (transfer.transferMoved(ctx)) |moved| {
            // A stream handed to its caller has no count: the totals are left.
            const n = moved.bytes orelse 0;
            for ([_]*MetricsBucket{ &self.total, gop.value_ptr }) |bucket| {
                if (moved.bytes == null) break;
                var b = bucket.bytes orelse Bytes{};
                if (std.mem.eql(u8, moved.direction, "read")) b.read += n else b.written += n;
                bucket.bytes = b;
            }
        }

        const sink = h.getp(self.options, "sink");
        if (sink == .function) {
            _ = h.call_vfn(sink, self.counters(ctx));
        }
    }

    // Each bucket is cleaned on its own, so a sensitive word in an operation
    // name cannot mask the counters filed under it.
    fn counters(self: *MetricsFeature, ctx: *Context) Value {
        const ops = h.omap();
        var it = self.ops.iterator();
        while (it.next()) |e| h.setp(ops, e.key_ptr.*, ctx.util().clean(ctx, bucket_value(e.value_ptr.*)));
        return h.jo(&.{ .{ "total", ctx.util().clean(ctx, bucket_value(self.total)) }, .{ "ops", ops } });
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
        _ = ctx;
        const self = self_of(p);
        self.options = options;
        self.active = sup.fopt_bool(options, "active", false);
        self.total = .{};
        self.ops = std.StringHashMap(MetricsBucket).init(h.A());
    }
    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        const self = self_of(p);
        if (std.mem.eql(u8, name, "PrePoint")) {
            self.pre_point(ctx);
        } else if (std.mem.eql(u8, name, "PreDone")) {
            self.pre_done(ctx);
        } else if (std.mem.eql(u8, name, "PreUnexpected")) {
            self.pre_unexpected(ctx);
        }
    }

    fn pre_point(self: *MetricsFeature, ctx: *Context) void {
        if (!self.active) return;
        ctx.out_set(METRICS_START_KEY, OutVal{ .val = h.vnum(sup.fopt_now(self.options)) });
    }

    fn pre_done(self: *MetricsFeature, ctx: *Context) void {
        // Classify by the actual result: a 4xx/5xx that flows through still
        // reaches PreDone before the pipeline errors.
        const ok = if (ctx.result) |r| (r.ok and r.err == null) else false;
        self.record(ctx, ok);
    }

    fn pre_unexpected(self: *MetricsFeature, ctx: *Context) void {
        self.record(ctx, false);
    }

    const vtable = Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

fn bucket_value(b: MetricsBucket) Value {
    const out = h.jo(&.{
        .{ "count", h.vnum(b.count) },
        .{ "ok", h.vnum(b.ok) },
        .{ "err", h.vnum(b.err) },
        .{ "totalMs", h.vnum(b.total_ms) },
        .{ "maxMs", h.vnum(b.max_ms) },
    });
    if (b.bytes) |bytes| h.setp(out, "bytes", h.jo(&.{
        .{ "read", h.vnum(@intCast(bytes.read)) },
        .{ "written", h.vnum(@intCast(bytes.written)) },
    }));
    return out;
}

fn bump(bucket: *MetricsBucket, ok: bool, dur: i64) void {
    bucket.count += 1;
    if (ok) {
        bucket.ok += 1;
    } else {
        bucket.err += 1;
    }
    bucket.total_ms += dur;
    if (dur > bucket.max_ms) bucket.max_ms = dur;
}
