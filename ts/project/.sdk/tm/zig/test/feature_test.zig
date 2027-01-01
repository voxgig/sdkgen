// Behavioural tests for the enterprise features shipped with this SDK
// (mirrors tm/rust/tests/feature_test.rs and tm/go/test/feature_test.go).
// Each feature is driven through a faithful miniature of the real operation
// pipeline (test/fh.zig) against a configurable mock transport — the same
// hook order and short-circuit rules as the generated entity op code, but
// with no live server and no API-specific fixtures. Injected deterministic
// clocks/idgens/keygens keep timing and id assertions exact. Every block runs
// only when its feature is present in this SDK (fh.fh_present).

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const sim = @import("origin.zig");
const h = sdk.h;
const Value = sdk.Value;
const testing = std.testing;

fn vnull() Value {
    return Value{ .null = {} };
}

// ---- reply hooks (used by recorder-backed transports) -------------------

fn reply404(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(404, vnull(), vnull());
}
fn reply500(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(500, vnull(), vnull());
}
fn reply503(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(503, vnull(), vnull());
}
fn replyPaging(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(
        200,
        h.jo(&.{.{ "items", h.ja(&.{ h.vnum(1), h.vnum(2) }) }}),
        h.jo(&.{
            .{ "x-next-page", h.vstr("2") },
            .{ "x-total-count", h.vstr("5") },
            .{ "link", h.vstr("</w?page=2>; rel=\"next\"") },
        }),
    );
}
fn replyNextCursor(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const next = if (n == 1) h.vstr("c3") else if (n == 2) h.vstr("c6") else vnull();
    return fh.fh_response(200, h.jo(&.{.{ "next", next }}), vnull());
}
fn replyNextUrl(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const next = if (n == 1) h.vstr("http://api.test/v2/w?cursor=c%2F3&limit=3") else if (n == 2) h.vstr("/v2/w?cursor=c6") else vnull();
    return fh.fh_response(200, h.jo(&.{.{ "next", next }}), vnull());
}
fn replyLinkNext(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const headers = if (n == 1) h.jo(&.{.{ "link", h.vstr("<http://api.test/w?after=b3>; rel=\"next\"") }}) else if (n == 2) h.jo(&.{.{ "link", h.vstr("</w?after=b6>; rel=\"next\"") }}) else vnull();
    return fh.fh_response(200, h.ja(&.{}), headers);
}
fn replyQueryOnlyLink(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const headers = if (n == 1) h.jo(&.{.{ "link", h.vstr("</v1/items?page=2>; rel=\"next\"") }}) else if (n == 2) h.jo(&.{.{ "link", h.vstr("<?page=3>; rel=\"next\"") }}) else vnull();
    return fh.fh_response(200, h.ja(&.{}), headers);
}
fn replyPathRelativeLink(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const headers = if (n == 1) h.jo(&.{.{ "link", h.vstr("</v1/items?page=2>; rel=\"next\"") }}) else if (n == 2) h.jo(&.{.{ "link", h.vstr("<more?page=3>; rel=\"next\"") }}) else vnull();
    return fh.fh_response(200, h.ja(&.{}), headers);
}
fn replyForeignLink(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(200, h.ja(&.{}), h.jo(&.{.{ "link", h.vstr("<https://elsewhere.test/w?after=b3>; rel=\"next\"") }}));
}
fn replySlashCursor(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const next = if (n == 1) h.vstr("/c3") else vnull();
    return fh.fh_response(200, h.jo(&.{.{ "next", next }}), vnull());
}
fn replyEmptyList(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(200, h.ja(&.{}), vnull());
}
fn replyCursor(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(
        200,
        h.jo(&.{ .{ "nextCursor", h.vstr("abc") }, .{ "hasMore", h.vbool(true) } }),
        vnull(),
    );
}
fn replyStreamItems(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(200, h.ja(&.{ h.vstr("a"), h.vstr("b"), h.vstr("c") }), vnull());
}
fn replyStreamNums(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(200, h.ja(&.{ h.vnum(1), h.vnum(2), h.vnum(3), h.vnum(4), h.vnum(5) }), vnull());
}

// What a feature that lists its records on the client keeps of them: the
// records made, those kept, and its max. The default keeps a thousand.
const MaxCase = struct { records: i64, kept: usize, max: ?i64 };

const max_cases = [_]MaxCase{
    .{ .records = 3, .kept = 2, .max = 2 },
    .{ .records = 3, .kept = 0, .max = 0 },
    .{ .records = 1001, .kept = 1000, .max = null },
};

fn withMax(max: ?i64, options: Value) Value {
    if (max) |n| h.setp(options, "max", h.vnum(n));
    return options;
}

// What the oldest record the feature still has says under a key.
fn oldest(records: []const Value, key: []const u8) Value {
    return if (records.len == 0) vnull() else h.getp(records[0], key);
}

// small casting helpers keep each test terse.
fn asNetsim(f: sdk.Feature) *sdk.NetsimFeature {
    return @ptrCast(@alignCast(f.ptr));
}

// =====================================================================
// netsim
// =====================================================================

// Faults inside a body, through netsim, on a body that arrives in halves. The
// stream contract has no slot for an error: a cut reads as a chunk that is
// not a string.
const Halves = struct {
    n: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Halves = @ptrCast(@alignCast(p));
        self.n += 1;
        return h.vstr(switch (self.n) {
            1 => "abcde",
            2 => "fghij",
            else => "",
        });
    }
};

var fault_status: i64 = 200;
var fault_bodied: bool = true;

fn replyHalves(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const out = h.jo(&.{
        .{ "status", h.vnum(fault_status) },
        .{ "statusText", h.vstr("x") },
        .{ "headers", h.omap() },
    });
    if (fault_bodied) {
        const halves = h.A().create(Halves) catch unreachable;
        halves.* = .{};
        h.setp(out, "stream", h.callable(@ptrCast(halves), Halves.call));
    }
    return out;
}

const Read = struct { got: []const u8, failed: bool };

fn readBody(res: Value) Read {
    var got: std.ArrayList(u8) = .empty;
    const stream = h.getp(res, "stream");
    if (stream != .function) return .{ .got = got.items, .failed = false };
    while (true) {
        const chunk = h.call_vfn(stream, vnull());
        if (chunk != .string) return .{ .got = got.items, .failed = true };
        if (0 == chunk.string.len) return .{ .got = got.items, .failed = false };
        got.appendSlice(h.A(), chunk.string) catch {};
    }
}

// One fetch through the harness's transport, as a file transfer's.
fn faultFetch(hh: *fh.FhHarness, transfer: bool) Value {
    const ctx = hh.utility.make_context(sdk.CtxSpec{ .opname = "load", .ctrl = h.omap() }, hh.rootctx);
    if (transfer) ctx.ctrl.transfer = sdk.control.Transfer.make("", "read");
    return hh.utility.fetch(ctx, "http://api.test/f", h.jo(&.{.{ "method", h.vstr("GET") }})) catch vnull();
}

fn faulted(body: Value, extra: []const struct { []const u8, Value }) *fh.FhHarness {
    const opts = h.jo(&.{.{ "body", body }});
    for (extra) |kv| h.setp(opts, kv[0], kv[1]);
    return fh.fh_make(fh.Recorder.new(replyHalves).fetcher(), &.{.{ .feat = sdk.NetsimFeature.make(), .options = opts }});
}

test "feature netsim: a body cut after N bytes fails there, once" {
    if (!fh.fh_present(&.{"netsim"})) return;
    fault_status = 200;
    fault_bodied = true;
    const hh = faulted(h.jo(&.{.{ "cut", h.jo(&.{ .{ "after", h.vnum(4) }, .{ "times", h.vnum(1) } }) }}), &.{});
    const first = faultFetch(hh, true);
    try testing.expectEqual(@as(i64, 200), h.to_int(h.getp(first, "status")));
    const one = readBody(first);
    try testing.expectEqualStrings("abcd", one.got);
    try testing.expect(one.failed);
    const two = readBody(faultFetch(hh, true));
    try testing.expectEqualStrings("abcdefghij", two.got);
    try testing.expect(!two.failed);
}

test "feature netsim: a corrupt byte is flipped in the answers it counts" {
    if (!fh.fh_present(&.{"netsim"})) return;
    fault_status = 200;
    fault_bodied = true;
    const hh = faulted(h.jo(&.{.{ "corrupt", h.jo(&.{ .{ "at", h.vnum(6) }, .{ "times", h.vnum(2) } }) }}), &.{});
    const flipped = [_]u8{ 'a', 'b', 'c', 'd', 'e', 'f', 'g' ^ 0xff, 'h', 'i', 'j' };
    for (0..2) |_| try testing.expectEqualSlices(u8, &flipped, readBody(faultFetch(hh, true)).got);
    try testing.expectEqualStrings("abcdefghij", readBody(faultFetch(hh, true)).got);
}

var fault_slept: std.ArrayList(i64) = .empty;
var fault_sleep_anchor: u8 = 0;

fn faultSleep(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
    fault_slept.append(h.A(), h.to_int(arg)) catch {};
    return vnull();
}

test "feature netsim: a stall waits through the injected sleep" {
    if (!fh.fh_present(&.{"netsim"})) return;
    fault_status = 200;
    fault_bodied = true;
    fault_slept.clearRetainingCapacity();
    const hh = faulted(h.jo(&.{.{ "stall", h.jo(&.{ .{ "after", h.vnum(3) }, .{ "ms", h.vnum(250) } }) }}), &.{
        .{ "sleep", h.callable(@ptrCast(&fault_sleep_anchor), faultSleep) },
    });
    const got = readBody(faultFetch(hh, true));
    try testing.expectEqualStrings("abcdefghij", got.got);
    try testing.expect(!got.failed);
    try testing.expectEqualSlices(i64, &.{250}, fault_slept.items);
}

test "feature netsim: a body fault leaves an error answer, an empty one and a record request untouched" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const hh = faulted(h.jo(&.{.{ "cut", h.jo(&.{.{ "after", h.vnum(1) }}) }}), &.{});
    fault_status = 404;
    fault_bodied = true;
    try testing.expectEqualStrings("abcdefghij", readBody(faultFetch(hh, true)).got);
    fault_status = 200;
    fault_bodied = false;
    try testing.expect(h.getp(faultFetch(hh, true), "stream") != .function);
    fault_bodied = true;
    try testing.expectEqualStrings("abcdefghij", readBody(faultFetch(hh, false)).got);
    // None of them spent the fault.
    const cut = readBody(faultFetch(hh, true));
    try testing.expectEqualStrings("a", cut.got);
    try testing.expect(cut.failed);
}

test "feature netsim: keeps the last max records" {
    if (!fh.fh_present(&.{"netsim"})) return;
    for (max_cases) |case| {
        const f = sdk.NetsimFeature.make();
        const nf = asNetsim(f);
        const hh = fh.fh_make(null, &.{.{ .feat = f, .options = withMax(case.max, h.jo(&.{
            .{ "errorTimes", h.vnum(1) },
            .{ "failTimes", h.vnum(2) },
        })) }});
        var n: i64 = 0;
        while (n < case.records) : (n += 1) _ = hh.op(.{ .op = "load" });
        try testing.expect(nf.track.calls == case.records);
        try testing.expect(nf.track.applied.items.len == case.kept);
        const want = if (case.kept > 0) h.vnum(503) else vnull();
        try testing.expect(h.veq(want, oldest(nf.track.applied.items, "failStatus")));
    }
}

test "feature netsim: fixed latency then delegate" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.NetsimFeature.make();
    const nf: *sdk.NetsimFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "latency", h.vnum(250) },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    const res = hh.op(.{ .op = "load", .ctrl = h.jo(&.{.{ "explain", h.omap() }}) });
    try testing.expect(res.ok);
    try testing.expect(clock.now() == 250);
    try testing.expect(nf.track.calls == 1);
}

test "feature netsim: ranged latency in min max" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "latency", h.jo(&.{ .{ "min", h.vnum(100) }, .{ "max", h.vnum(300) } }) },
        .{ "seed", h.vnum(7) },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(clock.now() >= 100 and clock.now() < 300);
}

test "feature netsim: equal min max latency exact" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "latency", h.jo(&.{ .{ "min", h.vnum(50) }, .{ "max", h.vnum(50) } }) },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(clock.now() == 50);
}

test "feature netsim: fail times returns retryable status" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "failTimes", h.vnum(2) },
        .{ "failStatus", h.vnum(503) },
    }) }});
    try testing.expect(hh.op(.{ .op = "load" }).result.?.status == 503);
    try testing.expect(hh.op(.{ .op = "load" }).result.?.status == 503);
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

test "feature netsim: fail every fails every nth" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "failEvery", h.vnum(2) }}) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
    try testing.expect(!hh.op(.{ .op = "load" }).ok);
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

test "feature netsim: fail rate with seed deterministic" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "failRate", h.vfloat(1.0) },
        .{ "seed", h.vnum(5) },
    }) }});
    try testing.expect(!hh.op(.{ .op = "load" }).ok);
}

test "feature netsim: error times connection error" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "errorTimes", h.vnum(1) }}) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(std.mem.eql(u8, fh.fh_err_code(res.err), "netsim_conn"));
}

test "feature netsim: offline fails every call" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "offline", h.vbool(true) }}) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(std.mem.eql(u8, fh.fh_err_code(res.err), "netsim_offline"));
}

test "feature netsim: rate limit times 429 retry-after" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rateLimitTimes", h.vnum(1) },
        .{ "retryAfter", h.vnum(3) },
    }) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(res.result.?.status == 429);
    try testing.expect(h.veq(h.getp(res.result.?.headers, "retry-after"), h.vstr("3")));
}

test "feature netsim: inactive does not wrap" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const f = sdk.NetsimFeature.make();
    const nf = asNetsim(f);
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "active", h.vbool(false) },
        .{ "offline", h.vbool(true) },
    }) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
    try testing.expect(nf.track.calls == 0);
}

// =====================================================================
// retry
// =====================================================================

var busy_calls: i64 = 0;

fn replyBusy(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(if (n <= busy_calls) 503 else 200, h.omap(), vnull());
}

test "feature retry: keeps the last max records" {
    if (!fh.fh_present(&.{"retry"})) return;
    for (max_cases) |case| {
        busy_calls = case.records;
        const clock = fh.FhClock.new();
        const rec = fh.Recorder.new(replyBusy);
        const f = sdk.RetryFeature.make();
        const rf: *sdk.RetryFeature = @ptrCast(@alignCast(f.ptr));
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = withMax(case.max, h.jo(&.{
            .{ "retries", h.vnum(case.records) },
            .{ "minDelay", h.vnum(1) },
            .{ "factor", h.vnum(1) },
            .{ "jitter", h.vbool(false) },
            .{ "sleep", clock.sleep_fn() },
        })) }});
        try testing.expect(hh.op(.{ .op = "load" }).ok);
        const retries = rf.track.retries.array.data.items;
        try testing.expect(rf.track.attempts == case.records);
        try testing.expect(retries.len == case.kept);
        const want = if (case.kept > 0) h.vnum(2) else vnull();
        try testing.expect(h.veq(want, oldest(retries, "attempt")));
    }
}

test "feature retry: retries transient then succeeds" {
    if (!fh.fh_present(&.{ "retry", "netsim" })) return;
    const clock = fh.FhClock.new();
    const rf_feat = sdk.RetryFeature.make();
    const rf: *sdk.RetryFeature = @ptrCast(@alignCast(rf_feat.ptr));
    const nf_feat = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "failTimes", h.vnum(2) }, .{ "failStatus", h.vnum(503) } }) },
        .{ .feat = rf_feat, .options = h.jo(&.{
            .{ "retries", h.vnum(3) },
            .{ "minDelay", h.vnum(10) },
            .{ "jitter", h.vbool(false) },
            .{ "sleep", clock.sleep_fn() },
        }) },
    });
    const res = hh.op(.{ .op = "load" });
    try testing.expect(res.ok);
    try testing.expect(rf.track.attempts == 2);
}

test "feature retry: gives up after budget" {
    if (!fh.fh_present(&.{ "retry", "netsim" })) return;
    const clock = fh.FhClock.new();
    const nf_feat = sdk.NetsimFeature.make();
    const rf_feat = sdk.RetryFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "failTimes", h.vnum(9) }, .{ "failStatus", h.vnum(500) } }) },
        .{ .feat = rf_feat, .options = h.jo(&.{
            .{ "retries", h.vnum(2) },
            .{ "minDelay", h.vnum(1) },
            .{ "jitter", h.vbool(false) },
            .{ "sleep", clock.sleep_fn() },
        }) },
    });
    const res = hh.op(.{ .op = "load" });
    try testing.expect(res.result.?.status == 500);
}

test "feature retry: does not retry non-retryable status" {
    if (!fh.fh_present(&.{"retry"})) return;
    const rec = fh.Recorder.new(reply404);
    const rf = sdk.RetryFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = rf, .options = h.jo(&.{
        .{ "retries", h.vnum(3) },
        .{ "minDelay", h.vnum(0) },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(rec.count() == 1);
}

// A signal that answers true soon after the call starts ends each wait at
// once, and the call fails as request_aborted. The harness runs on one thread,
// so the signal reads the clock where a caller's would read a flag another
// thread sets.
fn after_deadline(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    const deadline: *i64 = @ptrCast(@alignCast(p));
    return h.vbool(h.now_ms() >= deadline.*);
}

fn cancelled_ctrl() Value {
    const deadline = h.A().create(i64) catch unreachable;
    deadline.* = h.now_ms() + 50;
    return h.jo(&.{.{ "signal", h.callable(@ptrCast(deadline), after_deadline) }});
}

fn expect_aborted(res: anytype, started: i64) !void {
    try testing.expect(!res.ok);
    try testing.expectEqualStrings("request_aborted", fh.fh_err_code(res.err));
    try testing.expect(h.now_ms() - started < 5000);
}

test "feature cancel: ends the retry backoff" {
    if (!fh.fh_present(&.{"retry"})) return;
    const rec = fh.Recorder.new(reply503);
    const rf = sdk.RetryFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = rf, .options = h.jo(&.{
        .{ "retries", h.vnum(3) },
        .{ "minDelay", h.vnum(20000) },
        .{ "maxDelay", h.vnum(20000) },
        .{ "jitter", h.vbool(false) },
    }) }});
    const started = h.now_ms();
    try expect_aborted(hh.op(.{ .op = "load", .ctrl = cancelled_ctrl() }), started);
    try testing.expect(rec.count() == 1);
}

test "feature cancel: ends the netsim latency" {
    if (!fh.fh_present(&.{"netsim"})) return;
    const hh = fh.fh_make(null, &.{.{ .feat = sdk.NetsimFeature.make(), .options = h.jo(&.{.{ "latency", h.vnum(20000) }}) }});
    const started = h.now_ms();
    try expect_aborted(hh.op(.{ .op = "load", .ctrl = cancelled_ctrl() }), started);
}

test "feature cancel: ends the ratelimit wait" {
    if (!fh.fh_present(&.{"ratelimit"})) return;
    const hh = fh.fh_make(null, &.{.{ .feat = sdk.RatelimitFeature.make(), .options = h.jo(&.{
        .{ "rate", h.vfloat(0.05) },
        .{ "burst", h.vnum(1) },
    }) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
    const started = h.now_ms();
    try expect_aborted(hh.op(.{ .op = "load", .ctrl = cancelled_ctrl() }), started);
}

test "feature cancel: a cancel signal reads its flag" {
    var flag = std.atomic.Value(bool).init(false);
    const signal = sdk.cancel_signal(&flag);
    try testing.expect(!sdk.signal_cancelled(signal));
    flag.store(true, .seq_cst);
    try testing.expect(sdk.signal_cancelled(signal));
}

test "feature retry: retries transport error then returns it" {
    if (!fh.fh_present(&.{"retry"})) return;
    const clock = fh.FhClock.new();
    const srv = fh.ErrServer.new();
    const rf = sdk.RetryFeature.make();
    const hh = fh.fh_make(srv.fetcher(), &.{.{ .feat = rf, .options = h.jo(&.{
        .{ "retries", h.vnum(2) },
        .{ "minDelay", h.vnum(1) },
        .{ "jitter", h.vbool(false) },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(!res.ok);
    try testing.expect(srv.n == 3);
}

// The code replyFailing fails with.
var failing_code: []const u8 = "";

fn replyFailing(_: i64, ctx: *sdk.Context, _: Value) fh.E!Value {
    return ctx.fail(failing_code, "no answer");
}

test "feature retry: a refusal of the SDK's own is not repeated, a failure is" {
    if (!fh.fh_present(&.{"retry"})) return;
    const cases = [_]struct { code: []const u8, sent: usize, records: usize, ms: i64 }{
        .{ .code = "fetch_getonly_block", .sent = 1, .records = 0, .ms = 0 },
        .{ .code = "fetch_invalid", .sent = 1, .records = 0, .ms = 0 },
        .{ .code = "hmac_secret", .sent = 1, .records = 0, .ms = 0 },
        .{ .code = "request_aborted", .sent = 1, .records = 0, .ms = 0 },
        .{ .code = "timeout", .sent = 3, .records = 2, .ms = 3 },
        .{ .code = "netsim_conn", .sent = 3, .records = 2, .ms = 3 },
        .{ .code = "custom", .sent = 3, .records = 2, .ms = 3 },
    };
    for (cases) |c| {
        failing_code = c.code;
        const clock = fh.FhClock.new();
        const rec = fh.Recorder.new(replyFailing);
        const f = sdk.RetryFeature.make();
        const rf: *sdk.RetryFeature = @ptrCast(@alignCast(f.ptr));
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
            .{ "retries", h.vnum(2) },
            .{ "minDelay", h.vnum(1) },
            .{ "jitter", h.vbool(false) },
            .{ "sleep", clock.sleep_fn() },
        }) }});
        try testing.expectEqualStrings(c.code, fh.fh_err_code(hh.op(.{ .op = "load" }).err));
        try testing.expectEqual(c.sent, rec.count());
        try testing.expectEqual(c.records, rf.track.retries.array.data.items.len);
        try testing.expectEqual(c.ms, clock.t);
    }
}

fn replyQuotesSecret(_: i64, ctx: *sdk.Context, _: Value) fh.E!Value {
    return ctx.fail("boom", "no answer from http://h.test/item?key=" ++ AK_SECRET);
}

test "feature retry: the record masks a secret its error quotes" {
    if (!fh.fh_present(&.{"retry"})) return;
    const rec = fh.Recorder.new(replyQuotesSecret);
    const f = sdk.RetryFeature.make();
    const rf: *sdk.RetryFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "retries", h.vnum(1) },
        .{ "minDelay", h.vnum(0) },
    }) }});
    hh.utility.clean_add(hh.rootctx, AK_SECRET);
    _ = hh.op(.{ .op = "load" });
    try testing.expect(std.mem.indexOf(u8, h.stringify(rf.track.retries), "?key=[redacted]") != null);
}

test "feature retry: retries nil transport result" {
    if (!fh.fh_present(&.{"retry"})) return;
    const srv = fh.NilThenOkServer.new(2);
    const rf = sdk.RetryFeature.make();
    const hh = fh.fh_make(srv.fetcher(), &.{.{ .feat = rf, .options = h.jo(&.{
        .{ "retries", h.vnum(3) },
        .{ "minDelay", h.vnum(0) },
    }) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(res.ok);
    try testing.expect(srv.n == 2);
}

test "feature retry: honours server retry-after" {
    if (!fh.fh_present(&.{ "retry", "netsim" })) return;
    const clock = fh.FhClock.new();
    const nf_feat = sdk.NetsimFeature.make();
    const rf_feat = sdk.RetryFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "rateLimitTimes", h.vnum(1) }, .{ "retryAfter", h.vnum(2) } }) },
        .{ .feat = rf_feat, .options = h.jo(&.{
            .{ "retries", h.vnum(2) },
            .{ "minDelay", h.vnum(10) },
            .{ "maxDelay", h.vnum(60000) },
            .{ "jitter", h.vbool(false) },
            .{ "sleep", clock.sleep_fn() },
        }) },
    });
    const res = hh.op(.{ .op = "load" });
    try testing.expect(res.ok);
    try testing.expect(clock.now() == 2000);
}

test "feature retry: inactive does not wrap" {
    if (!fh.fh_present(&.{"retry"})) return;
    const rec = fh.Recorder.new(reply503);
    const rf = sdk.RetryFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = rf, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(rec.count() == 1);
}

// =====================================================================
// timeout
// =====================================================================

test "feature timeout: slow request times out" {
    if (!fh.fh_present(&.{"timeout"})) return;
    const clock = fh.FhSeqClock.new(&.{ 0, 200 });
    const f = sdk.TimeoutFeature.make();
    const tf: *sdk.TimeoutFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ms", h.vnum(10) },
        .{ "now", clock.now_fn() },
    }) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(std.mem.eql(u8, fh.fh_err_code(res.err), "timeout"));
    try testing.expect(tf.track.count == 1);
}

test "feature timeout: fast request passes" {
    if (!fh.fh_present(&.{"timeout"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.TimeoutFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ms", h.vnum(1000) },
        .{ "now", clock.now_fn() },
    }) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

test "feature timeout: ms zero disables" {
    if (!fh.fh_present(&.{"timeout"})) return;
    const f = sdk.TimeoutFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "ms", h.vnum(0) }}) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

test "feature timeout: inactive does not wrap" {
    if (!fh.fh_present(&.{"timeout"})) return;
    const f = sdk.TimeoutFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

// =====================================================================
// let go: an answer the SDK does not hand on
// =====================================================================

// Answers by a script of statuses, each with a cancel that counts its
// let-go: 1 for an answer dropped, 0 for one handed on.
const LetGo = struct {
    statuses: []const i64,
    released: std.ArrayList(*usize) = .empty,

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const n: *usize = @ptrCast(@alignCast(p));
        n.* += 1;
        return vnull();
    }

    fn call(p: *anyopaque, _: *sdk.Context, _: []const u8, _: Value) fh.E!Value {
        const self: *LetGo = @ptrCast(@alignCast(p));
        const status = self.statuses[@min(self.released.items.len, self.statuses.len - 1)];
        const count = h.A().create(usize) catch unreachable;
        count.* = 0;
        self.released.append(h.A(), count) catch {};
        const res = fh.fh_response(status, h.omap(), vnull());
        h.setp(res, "cancel", h.callable(@ptrCast(count), cancel));
        return res;
    }

    fn make(statuses: []const i64) *LetGo {
        const g = h.A().create(LetGo) catch unreachable;
        g.* = .{ .statuses = statuses };
        return g;
    }

    fn fetcher(self: *LetGo) fh.Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }

    fn counts(self: *LetGo) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (self.released.items, 0..) |c, i| out.print(h.A(), "{s}{d}", .{ if (0 < i) " " else "", c.* }) catch {};
        return out.items;
    }
};

fn letGoRetry(g: *LetGo, delay: i64) *fh.FhHarness {
    return fh.fh_make(g.fetcher(), &.{.{ .feat = sdk.RetryFeature.make(), .options = h.jo(&.{
        .{ "retries", h.vnum(3) },
        .{ "minDelay", h.vnum(delay) },
        .{ "maxDelay", h.vnum(delay) },
        .{ "jitter", h.vbool(false) },
    }) }});
}

test "feature retry: an answer it does not hand on is let go, once" {
    if (!fh.fh_present(&.{"retry"})) return;
    const retried = LetGo.make(&.{ 503, 503, 200 });
    try testing.expect(letGoRetry(retried, 0).op(.{ .op = "load" }).ok);

    const spent = LetGo.make(&.{503});
    const res = letGoRetry(spent, 0).op(.{ .op = "update", .method = "PUT", .body = chunkBody(&.{"x"}) });
    try testing.expectEqualStrings("binary_source_spent", fh.fh_err_code(res.err));

    const aborted = LetGo.make(&.{503});
    const started = h.now_ms();
    try expect_aborted(letGoRetry(aborted, 20000).op(.{ .op = "load", .ctrl = cancelled_ctrl() }), started);

    const got = std.fmt.allocPrint(h.A(), "retried {s}, spent {s}, aborted {s}", .{ retried.counts(), spent.counts(), aborted.counts() }) catch "";
    try testing.expectEqualStrings("retried 1 1 0, spent 1, aborted 1", got);
}

test "feature timeout: a late answer is let go, once" {
    if (!fh.fh_present(&.{"timeout"})) return;
    const late = LetGo.make(&.{200});
    const clock = fh.FhSeqClock.new(&.{ 0, 200 });
    const hh = fh.fh_make(late.fetcher(), &.{.{ .feat = sdk.TimeoutFeature.make(), .options = h.jo(&.{
        .{ "ms", h.vnum(10) },
        .{ "now", clock.now_fn() },
    }) }});
    try testing.expectEqualStrings("timeout", fh.fh_err_code(hh.op(.{ .op = "load" }).err));
    try testing.expectEqualStrings("1", late.counts());
}

// An answer in one shape, with a cancel that counts its let-go: 1 for one
// that offers no json, whose body the cache's snapshot does not read, 0 for
// one it reads or passes by unread.
const Cached = struct {
    shape: []const u8,
    released: usize = 0,

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Cached = @ptrCast(@alignCast(p));
        self.released += 1;
        return vnull();
    }

    fn call(p: *anyopaque, _: *sdk.Context, _: []const u8, _: Value) fh.E!Value {
        const self: *Cached = @ptrCast(@alignCast(p));
        const headers = if (std.mem.eql(u8, self.shape, "another type than JSON"))
            h.jo(&.{.{ "content-type", h.vstr("audio/wav") }})
        else
            h.omap();
        const null_body = std.mem.eql(u8, self.shape, "a null body");
        const res = if (null_body or std.mem.eql(u8, self.shape, "read by its json"))
            fh.fh_response(200, h.jo(&.{.{ "id", h.vstr("w1") }}), headers)
        else
            h.jo(&.{ .{ "status", h.vnum(200) }, .{ "statusText", h.vstr("OK") }, .{ "headers", headers } });
        if (null_body) h.setp(res, "body", vnull());
        h.setp(res, "cancel", h.callable(@ptrCast(self), cancel));
        return res;
    }

    fn released_by_cache(shape: []const u8) usize {
        const c = h.A().create(Cached) catch unreachable;
        c.* = .{ .shape = shape };
        const hh = fh.fh_make(.{ .ctx = @ptrCast(c), .call = call }, &.{.{ .feat = sdk.CacheFeature.make(), .options = vnull() }});
        _ = hh.op(.{ .op = "load", .path = "/w/1" });
        return c.released;
    }
};

test "feature cache: the answer a replay stands in for, its body unread, is let go once" {
    if (!fh.fh_present(&.{"cache"})) return;
    const got = std.fmt.allocPrint(h.A(), "no reader {d}, a null body {d}, read by its json {d}, another type than JSON {d}", .{
        Cached.released_by_cache("no reader"),
        Cached.released_by_cache("a null body"),
        Cached.released_by_cache("read by its json"),
        Cached.released_by_cache("another type than JSON"),
    }) catch "";
    try testing.expectEqualStrings("no reader 1, a null body 1, read by its json 0, another type than JSON 0", got);
}

// =====================================================================
// ratelimit
// =====================================================================

test "feature ratelimit: throttles once burst spent" {
    if (!fh.fh_present(&.{"ratelimit"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.RatelimitFeature.make();
    const rf: *sdk.RatelimitFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rate", h.vnum(1) },
        .{ "burst", h.vnum(2) },
        .{ "now", clock.now_fn() },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "load" });
    try testing.expect(rf.track.throttled == 1);
    try testing.expect(clock.now() > 0);
}

test "feature ratelimit: burst defaults to rate and refills" {
    if (!fh.fh_present(&.{"ratelimit"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.RatelimitFeature.make();
    const rf: *sdk.RatelimitFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rate", h.vnum(2) },
        .{ "now", clock.now_fn() },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "load" });
    clock.advance(1000); // refill
    _ = hh.op(.{ .op = "load" });
    try testing.expect(rf.track.throttled == 0);
}

test "feature ratelimit: inactive does not wrap" {
    if (!fh.fh_present(&.{"ratelimit"})) return;
    const f = sdk.RatelimitFeature.make();
    const rf: *sdk.RatelimitFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
    try testing.expect(rf.track.throttled == 0);
}

// =====================================================================
// cache
// =====================================================================

test "feature cache: serves repeated read from cache" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
    const a = hh.op(.{ .op = "load", .path = "/w/1" });
    const b = hh.op(.{ .op = "load", .path = "/w/1" });
    try testing.expect(rec.count() == 1);
    try testing.expect(h.veq(a.data, b.data));
    try testing.expect(cf.track.hit == 1);
}

test "feature cache: does not cache non-get" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "create", .path = "/w" });
    _ = hh.op(.{ .op = "create", .path = "/w" });
    try testing.expect(rec.count() == 2);
}

test "feature cache: does not cache non-2xx" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(reply500);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "load", .path = "/w" });
    _ = hh.op(.{ .op = "load", .path = "/w" });
    try testing.expect(rec.count() == 2);
    try testing.expect(cf.track.bypass == 2);
}

var audio_sent: [2]Value = undefined;
var audio_n: usize = 0;

fn replyAudio(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const res = fh.fh_response(200, vnull(), h.jo(&.{.{ "content-type", h.vstr("audio/wav") }}));
    if (audio_n < audio_sent.len) audio_sent[audio_n] = res;
    audio_n += 1;
    return res;
}

// The response's headers are the transport's own map; a rebuilt copy has another.
fn handedIs(r: fh.FhOpResult, i: usize) bool {
    const res = r.ctx.response orelse return false;
    if (i >= audio_n) return false;
    const own = h.getp(audio_sent[i], "headers");
    return res.headers == .object and own == .object and res.headers.object == own.object;
}

test "feature cache: a body that declares another type than JSON passes by, unread" {
    if (!fh.fh_present(&.{"cache"})) return;
    audio_n = 0;
    const rec = fh.Recorder.new(replyAudio);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    const a = hh.op(.{ .op = "load", .path = "/w/1/audio" });
    const b = hh.op(.{ .op = "load", .path = "/w/1/audio" });
    try testing.expect(rec.count() == 2);
    try testing.expect(handedIs(a, 0));
    try testing.expect(handedIs(b, 1));
    try testing.expect(cf.track.bypass == 2);
}

test "feature cache: refetches after ttl" {
    if (!fh.fh_present(&.{"cache"})) return;
    const clock = fh.FhClock.new();
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ttl", h.vnum(1000) },
        .{ "now", clock.now_fn() },
    }) }});
    _ = hh.op(.{ .op = "load", .path = "/w" });
    clock.advance(1500);
    _ = hh.op(.{ .op = "load", .path = "/w" });
    try testing.expect(rec.count() == 2);
}

test "feature cache: evicts oldest past max" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ttl", h.vnum(10000) },
        .{ "max", h.vnum(1) },
    }) }});
    _ = hh.op(.{ .op = "load", .path = "/a" });
    _ = hh.op(.{ .op = "load", .path = "/b" }); // evicts /a
    _ = hh.op(.{ .op = "load", .path = "/a" }); // miss again
    try testing.expect(rec.count() == 3);
}

test "feature cache: inactive does not wrap" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load", .path = "/x" });
    _ = hh.op(.{ .op = "load", .path = "/x" });
    try testing.expect(rec.count() == 2);
}

var cache_control: []const u8 = "";

fn replyControl(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_response(200, h.jo(&.{.{ "ok", h.vbool(true) }}), h.jo(&.{.{ "Cache-Control", h.vstr(cache_control) }}));
}

var served_text: []const u8 = "";

fn replyText(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return fh.fh_texted(served_text, vnull());
}

// Changes an answer where a later one would show it: at its top and below it.
fn change(data: Value) void {
    const list = h.getp(data, "list");
    if (list == .array and list.array.data.items.len > 1) {
        h.setp(list.array.data.items[1], "deep", h.vstr("changed"));
    }
    h.setp(data, "id", h.vstr("changed"));
}

test "feature cache: each answer has a body of its own" {
    if (!fh.fh_present(&.{"cache"})) return;
    served_text = "{\"id\":\"w1\",\"list\":[1,{\"deep\":true}],\"whole\":3,\"part\":1.5," ++
        "\"none\":null,\"empty\":[],\"bare\":{}}";
    const rec = fh.Recorder.new(replyText);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
    const miss = hh.op(.{ .op = "load", .path = "/w/1" });
    const hit = hh.op(.{ .op = "load", .path = "/w/1" });
    for ([_]Value{ miss.data, hit.data }) |data| {
        try testing.expectEqualStrings(served_text, h.jsonify_compact(data));
        change(data);
        const later = hh.op(.{ .op = "load", .path = "/w/1" });
        try testing.expectEqualStrings(served_text, h.jsonify_compact(later.data));
    }
    try testing.expect(rec.count() == 1);
    try testing.expect(h.veq(hit.ctx.response.?.body, h.vstr(served_text)));
    // An entry counts the values it holds beside its text.
    try testing.expect(cf.track.size == served_text.len);
}

fn replyMarked(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const res = fh.fh_texted("{\"id\":\"w1\"}", vnull());
    h.setp(res, "body", h.vstr(served_text));
    return res;
}

test "feature cache: a byte-order mark stays in the text alone" {
    if (!fh.fh_present(&.{"cache"})) return;
    served_text = "\u{FEFF}{\"id\":\"w1\"}";
    const rec = fh.Recorder.new(replyMarked);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
    for (0..2) |_| {
        const answer = hh.op(.{ .op = "load", .path = "/w/1" });
        try testing.expectEqualStrings("{\"id\":\"w1\"}", h.jsonify_compact(answer.data));
        try testing.expect(h.veq(answer.ctx.response.?.body, h.vstr(served_text)));
    }
    try testing.expect(rec.count() == 1);
    try testing.expect(cf.track.size == served_text.len);
}

// Read from its text, each number would be an integer.
fn floatSeed() Value {
    return h.jo(&.{
        .{ "id", h.vstr("w1") },
        .{ "moons", h.vfloat(3.0) },
        .{ "list", h.ja(&.{ h.vnum(1), h.jo(&.{.{ "deep", h.vbool(true) }}) }) },
    });
}

var served_value: Value = .{ .null = {} };

fn replyServed(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    return served_value;
}

test "feature cache: values come back as the transport gave them" {
    if (!fh.fh_present(&.{"cache"})) return;
    const want = h.jsonify_compact(floatSeed());
    const texts = [_][]const u8{ "not-used", "{\"id\":\"w1\",\"moons\":3,\"list\":[1,{\"deep\":true}]}" };
    for (texts) |text| {
        const seed = floatSeed();
        served_value = fh.fh_response(200, seed, vnull());
        h.setp(served_value, "body", h.vstr(text));
        const rec = fh.Recorder.new(replyServed);
        const f = sdk.CacheFeature.make();
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
        for (0..2) |_| {
            const seen = hh.op(.{ .op = "load", .path = "/w/1" }).data;
            try testing.expectEqualStrings(want, h.jsonify_compact(seen));
            try testing.expect(h.getp(seen, "moons") == .float);
            change(seen);
            // The transport's own value has none of the change.
            try testing.expectEqualStrings(want, h.jsonify_compact(seed));
        }
        h.setp(seed, "id", h.vstr("theirs"));
        const later = hh.op(.{ .op = "load", .path = "/w/1" });
        try testing.expectEqualStrings(want, h.jsonify_compact(later.data));
        try testing.expect(rec.count() == 1);
    }
}

var wraps_in_place = false;

fn replyWrapped(_: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const res = fh.fh_texted("{\"id\":\"w1\",\"name\":\"theirs\"}", vnull());
    if (wraps_in_place) {
        h.setp(h.call_json(h.getp(res, "json")), "name", h.vstr("ours"));
    } else {
        h.setp(res, "json", h.json_thunk(h.jo(&.{ .{ "id", h.vstr("w1") }, .{ "name", h.vstr("ours") } })));
    }
    return res;
}

test "feature cache: keeps what a wrapper beneath it changed" {
    if (!fh.fh_present(&.{"cache"})) return;
    for ([_]bool{ true, false }) |in_place| {
        wraps_in_place = in_place;
        const rec = fh.Recorder.new(replyWrapped);
        const f = sdk.CacheFeature.make();
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
        for (0..2) |_| {
            const seen = hh.op(.{ .op = "load", .path = "/w/1" }).data;
            try testing.expectEqualStrings("{\"id\":\"w1\",\"name\":\"ours\"}", h.jsonify_compact(seen));
        }
        try testing.expect(rec.count() == 1);
    }
}

// Counts how often an answer's values are read.
const CountedRead = struct {
    data: Value,
    n: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *CountedRead = @ptrCast(@alignCast(p));
        self.n += 1;
        return self.data;
    }
};

test "feature cache: hands on unread what it will not store" {
    if (!fh.fh_present(&.{"cache"})) return;
    const over = "x" ** 99;
    const cases = [_]struct { res: Value, reads: usize }{
        .{ .res = fh.fh_texted("\"" ++ over ++ "\"", vnull()), .reads = 0 },
        .{ .res = fh.fh_texted("\"x\"", h.jo(&.{.{ "cache-control", h.vstr("no-store") }})), .reads = 0 },
        // How long values are shows only once they are read.
        .{ .res = fh.fh_response(200, h.vstr(over), vnull()), .reads = 1 },
    };
    for (cases) |case| {
        var counted = CountedRead{ .data = h.call_json(h.getp(case.res, "json")) };
        h.setp(case.res, "json", h.callable(@ptrCast(&counted), CountedRead.call));
        served_value = case.res;
        const rec = fh.Recorder.new(replyServed);
        const f = sdk.CacheFeature.make();
        const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
            .{ "ttl", h.vnum(10000) },
            .{ "size", h.jo(&.{.{ "max", h.vnum(100) }}) },
        }) }});
        const get = h.jo(&.{.{ "method", h.vstr("GET") }});
        const answer = try hh.utility.fetch(hh.rootctx, "http://api.test/w/1", get);
        try testing.expect(counted.n == case.reads);
        try testing.expect(h.veq(counted.data, h.call_json(h.getp(answer, "json"))));
        try testing.expect(cf.track.bypass == 1);
        try testing.expect(cf.track.size == 0);
    }
}

fn replyLinked(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const link = "https://files.example.test/e1?sig=";
    return fh.fh_texted(std.fmt.allocPrint(h.A(), "{{\"url\":\"{s}{d}\"}}", .{ link, n }) catch unreachable, vnull());
}

test "feature cache: asks each time for an answer that hands out a link" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(replyLinked);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    const link = h.jo(&.{ .{ "url", h.vstr("url") }, .{ "slot", h.vstr("audio") }, .{ "dir", h.vstr("read") } });
    const steps = [_]struct { point: Value, sig: []const u8 }{
        .{ .point = h.jo(&.{.{ "links", h.ja(&.{link}) }}), .sig = "1" },
        .{ .point = h.jo(&.{.{ "links", h.ja(&.{link}) }}), .sig = "2" },
        // Another point's answer is stored as before.
        .{ .point = h.omap(), .sig = "3" },
        .{ .point = h.omap(), .sig = "3" },
    };
    for (steps, 1..) |step, i| {
        const seen = hh.op(.{ .op = "load", .path = "/episode/e1/audio-link", .point = step.point }).data;
        const want = std.fmt.allocPrint(h.A(), "https://files.example.test/e1?sig={s}", .{step.sig}) catch unreachable;
        try testing.expectEqualStrings(want, h.get_str(seen, "url") orelse "");
        try testing.expect(cf.track.bypass == @min(2, i));
        try testing.expect((0 == cf.track.size) == (i < 3));
    }
    try testing.expect(rec.count() == 3);
}

// How long the text of a path's answer is.
fn textLen(url: []const u8) usize {
    if (std.mem.endsWith(u8, url, "/large")) return 90;
    if (std.mem.endsWith(u8, url, "/over")) return 101;
    return 40;
}

fn replySized(_: i64, _: *sdk.Context, fetchdef: Value) fh.E!Value {
    const text = h.A().alloc(u8, textLen(h.get_str(fetchdef, "url") orelse "")) catch unreachable;
    @memset(text, 'x');
    text[0] = '"';
    text[text.len - 1] = '"';
    return fh.fh_texted(text, vnull());
}

test "feature cache: bounds the text of the store" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(replySized);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ttl", h.vnum(10000) },
        .{ "size", h.jo(&.{.{ "max", h.vnum(100) }}) },
    }) }});
    const steps = [_]struct { path: []const u8, calls: usize, size: usize }{
        .{ .path = "/a", .calls = 1, .size = 40 },
        .{ .path = "/b", .calls = 2, .size = 80 },
        // The oldest goes, and the two newest stay.
        .{ .path = "/c", .calls = 3, .size = 80 },
        .{ .path = "/b", .calls = 3, .size = 80 },
        .{ .path = "/c", .calls = 3, .size = 80 },
        // Longer than the bound by itself: handed on whole, and nothing goes.
        .{ .path = "/over", .calls = 4, .size = 80 },
        .{ .path = "/b", .calls = 4, .size = 80 },
        .{ .path = "/large", .calls = 5, .size = 90 },
        .{ .path = "/large", .calls = 5, .size = 90 },
        .{ .path = "/b", .calls = 6, .size = 40 },
    };
    for (steps) |step| {
        const seen = hh.op(.{ .op = "load", .path = step.path }).data;
        try testing.expect(seen == .string and seen.string.len + 2 == textLen(step.path));
        try testing.expect(rec.count() == step.calls);
        try testing.expect(cf.track.size == step.size);
    }
    try testing.expect(cf.track.bypass == 1);
}

fn replyNumbered(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    if (n == 9) return fh.fh_response(500, vnull(), vnull());
    return fh.fh_texted(std.fmt.allocPrint(h.A(), "\"{d}\"", .{n}) catch unreachable, vnull());
}

test "feature cache: a max of zero or below stores nothing" {
    if (!fh.fh_present(&.{"cache"})) return;
    for ([_]i64{ 0, -1 }) |bound| {
        const f = sdk.CacheFeature.make();
        const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
        const rec = fh.Recorder.new(replyNumbered);
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "max", h.vnum(bound) }}) }});
        for ([_][]const u8{ "1", "2" }) |read| {
            try testing.expect(h.veq(hh.op(.{ .op = "load" }).data, h.vstr(read)));
        }
        try testing.expect(cf.track.hit == 0 and cf.track.miss == 0 and cf.track.bypass == 2);
        try testing.expect(cf.track.size == 0);
    }
}

test "feature cache: an entry gives its text back" {
    if (!fh.fh_present(&.{"cache"})) return;
    const clock = fh.FhClock.new();
    const rec = fh.Recorder.new(replyNumbered);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ttl", h.vnum(10000) },
        .{ "max", h.vnum(2) },
        .{ "now", clock.now_fn() },
    }) }});
    const steps = [_]struct { op: []const u8, path: []const u8, wait: i64, size: usize }{
        .{ .op = "load", .path = "/a", .wait = 0, .size = 3 },
        .{ .op = "load", .path = "/a", .wait = 20000, .size = 3 }, // replaces the expired one
        .{ .op = "load", .path = "/b", .wait = 0, .size = 6 },
        .{ .op = "load", .path = "/c", .wait = 0, .size = 6 }, // evicts /a
        .{ .op = "update", .path = "/b", .wait = 0, .size = 3 },
        .{ .op = "update", .path = "/c", .wait = 0, .size = 0 },
        .{ .op = "load", .path = "/d", .wait = 0, .size = 3 },
        .{ .op = "load", .path = "/e", .wait = 20000, .size = 6 },
        .{ .op = "load", .path = "/d", .wait = 0, .size = 3 }, // expired, and the read then failed
    };
    for (steps) |step| {
        clock.advance(step.wait);
        _ = hh.op(.{ .op = step.op, .path = step.path });
        try testing.expect(cf.track.size == step.size);
    }
}

test "feature cache: keys on request headers" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
    _ = hh.op(.{ .op = "load", .path = "/w/1", .headers = h.jo(&.{.{ "x-tenant", h.vstr("tenant-a") }}) });
    _ = hh.op(.{ .op = "load", .path = "/w/1", .headers = h.jo(&.{.{ "X-Tenant", h.vstr("tenant-b") }}) });
    try testing.expect(rec.count() == 2);
    _ = hh.op(.{ .op = "load", .path = "/w/1", .headers = h.jo(&.{.{ "x-tenant", h.vstr("tenant-b") }}) });
    try testing.expect(rec.count() == 2);
    for ([_][]const u8{ "b", "c", "c" }) |last| {
        const tenants = h.ja(&.{ h.vstr("a"), h.vstr(last) });
        _ = hh.op(.{ .op = "load", .path = "/w/1", .headers = h.jo(&.{.{ "x-tenant", tenants }}) });
    }
    try testing.expect(rec.count() == 4);
}

test "feature cache: a header written anew for each call stays out of the key" {
    if (!fh.fh_present(&.{ "cache", "clienttrack", "telemetry" })) return;
    // Each writer, under names of its own as well, and a header of the caller's.
    const cases = [_]struct { writer: sdk.Feature, names: Value, own: []const u8 }{
        .{ .writer = sdk.ClienttrackFeature.make(), .names = h.omap(), .own = "X-Client-Id" },
        .{ .writer = sdk.ClienttrackFeature.make(), .names = h.jo(&.{.{ "request", h.vstr("X-Call") }}), .own = "X-Request-Id" },
        .{ .writer = sdk.TelemetryFeature.make(), .names = h.omap(), .own = "X-Mine" },
        .{ .writer = sdk.TelemetryFeature.make(), .names = h.jo(&.{ .{ "trace", h.vstr("X-A") }, .{ "span", h.vstr("X-B") }, .{ "parent", h.vstr("X-C") } }), .own = "traceparent" },
    };
    for (cases) |c| {
        const rec = fh.Recorder.new(null);
        const hh = fh.fh_make(rec.fetcher(), &.{
            .{ .feat = sdk.CacheFeature.make(), .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) },
            .{ .feat = c.writer, .options = h.jo(&.{.{ "headers", c.names }}) },
        });
        const mine = [_][]const u8{ "", "", "a", "b", "b" };
        const want = [_]usize{ 1, 1, 2, 3, 3 };
        for (mine, want) |value, sent| {
            const headers = h.omap();
            if (0 < value.len) h.setp(headers, c.own, h.vstr(value));
            _ = hh.op(.{ .op = "load", .path = "/w/1", .headers = headers });
            try testing.expectEqual(sent, rec.count());
        }
    }
}

test "feature cache: idempotency keys keep two equal writes apart" {
    if (!fh.fh_present(&.{ "cache", "idempotency" })) return;
    const rec = fh.Recorder.new(null);
    const hh = fh.fh_make(rec.fetcher(), &.{
        .{ .feat = sdk.CacheFeature.make(), .options = h.jo(&.{.{ "methods", h.ja(&.{ h.vstr("GET"), h.vstr("POST") }) }}) },
        .{ .feat = sdk.IdempotencyFeature.make(), .options = vnull() },
    });
    _ = hh.op(.{ .op = "create", .path = "/w" });
    _ = hh.op(.{ .op = "create", .path = "/w" });
    try testing.expect(rec.count() == 2);
}

test "feature cache: a write drops its collection" {
    if (!fh.fh_present(&.{"cache"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.CacheFeature.make();
    const cf: *sdk.CacheFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
    const paths = [_][]const u8{ "/w/1", "/w", "/w/1/part", "/other/1", "/w/2" };
    for (paths) |p| _ = hh.op(.{ .op = "load", .path = p });
    _ = hh.op(.{ .op = "update", .method = "PUT", .path = "/w/1" });
    for (paths) |p| _ = hh.op(.{ .op = "load", .path = p });
    try testing.expect(rec.count() == 9);
    try testing.expect(cf.track.hit == 2);
}

test "feature cache: Cache-Control prevents storing" {
    if (!fh.fh_present(&.{"cache"})) return;
    const controls = [_][]const u8{ "no-store", "private", "No-Cache", "max-age=60, private" };
    for (controls) |control| {
        cache_control = control;
        const rec = fh.Recorder.new(replyControl);
        const f = sdk.CacheFeature.make();
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) }});
        _ = hh.op(.{ .op = "load", .path = "/w" });
        _ = hh.op(.{ .op = "load", .path = "/w" });
        try testing.expect(rec.count() == 2);
    }
}

test "feature cache: max-age caps the ttl" {
    if (!fh.fh_present(&.{"cache"})) return;
    cache_control = "max-age=1";
    const clock = fh.FhClock.new();
    const rec = fh.Recorder.new(replyControl);
    const f = sdk.CacheFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "ttl", h.vnum(10000) },
        .{ "now", clock.now_fn() },
    }) }});
    _ = hh.op(.{ .op = "load", .path = "/w" });
    clock.advance(500);
    _ = hh.op(.{ .op = "load", .path = "/w" });
    try testing.expect(rec.count() == 1);
    clock.advance(600);
    _ = hh.op(.{ .op = "load", .path = "/w" });
    try testing.expect(rec.count() == 2);
}

// =====================================================================
// idempotency
// =====================================================================

test "feature idempotency: adds key to mutating ops" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.IdempotencyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "create", .path = "/w" });
    try testing.expect(!h.is_noval(h.getp(fh.rec_headers(rec, 0), "Idempotency-Key")));
}

test "feature idempotency: adds key by http method" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.IdempotencyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "act", .method = "PUT", .path = "/w" });
    try testing.expect(!h.is_noval(h.getp(fh.rec_headers(rec, 0), "Idempotency-Key")));
}

test "feature idempotency: leaves reads untouched" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.IdempotencyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "load", .path = "/w/1" });
    try testing.expect(h.is_noval(h.getp(fh.rec_headers(rec, 0), "Idempotency-Key")));
}

test "feature idempotency: preserves caller key custom header" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.IdempotencyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "header", h.vstr("X-Idem") }}) }});
    _ = hh.op(.{ .op = "create", .path = "/w", .headers = h.jo(&.{.{ "X-Idem", h.vstr("caller-1") }}) });
    try testing.expect(h.veq(h.getp(fh.rec_headers(rec, 0), "X-Idem"), h.vstr("caller-1")));
}

test "feature idempotency: injected keygen" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.IdempotencyFeature.make();
    const idf: *sdk.IdempotencyFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "keygen", fh.constFn(h.vstr("K1")) }}) }});
    _ = hh.op(.{ .op = "create", .path = "/w" });
    try testing.expect(h.veq(h.getp(fh.rec_headers(rec, 0), "Idempotency-Key"), h.vstr("K1")));
    try testing.expect(std.mem.eql(u8, idf.last, "K1"));
    try testing.expect(idf.issued == 1);
}

// A generator that carries its state from one draw to the next is given away
// by the draws of one key.
test "feature idempotency: the draws of a key do not follow from each other" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = sdk.IdempotencyFeature.make(), .options = vnull() }});
    _ = hh.op(.{ .op = "create", .path = "/w" });
    const key = h.get_str(fh.rec_headers(rec, 0), "Idempotency-Key") orelse "";
    try testing.expectEqual(@as(usize, 24), key.len);
    var draws: [4]u64 = undefined;
    for (&draws, 0..) |*draw, i| draw.* = try std.fmt.parseInt(u64, key[i * 6 ..][0..6], 16);
    for (draws[0..3], draws[1..]) |draw, next| {
        try testing.expect(next != (draw * 1103515245 + 12345) & 0xffffff);
    }
}

test "feature idempotency: inactive is noop" {
    if (!fh.fh_present(&.{"idempotency"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.IdempotencyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "create", .path = "/w" });
    try testing.expect(h.is_noval(h.getp(fh.rec_headers(rec, 0), "Idempotency-Key")));
}

// =====================================================================
// rbac
// =====================================================================

test "feature rbac: denies before any call" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.RbacFeature.make();
    const rf: *sdk.RbacFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rules", h.jo(&.{.{ "widget.remove", h.vstr("admin") }}) },
        .{ "permissions", h.olist() },
    }) }});
    const res = hh.op(.{ .op = "remove", .path = "/w/1" });
    try testing.expect(std.mem.eql(u8, fh.fh_err_code(res.err), "rbac_denied"));
    try testing.expect(rec.count() == 0);
    try testing.expect(rf.denied == 1);
}

test "feature rbac: allows held permission" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rules", h.jo(&.{.{ "widget.remove", h.vstr("admin") }}) },
        .{ "permissions", h.ja(&.{h.vstr("admin")}) },
    }) }});
    try testing.expect(hh.op(.{ .op = "remove", .path = "/w/1" }).ok);
}

test "feature rbac: op rule and wildcard grant" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rules", h.jo(&.{.{ "load", h.vstr("read") }}) },
        .{ "permissions", h.ja(&.{h.vstr("*")}) },
    }) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

test "feature rbac: default allow and deny true" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const fa = sdk.RbacFeature.make();
    const allow = fh.fh_make(null, &.{.{ .feat = fa, .options = h.jo(&.{.{ "permissions", h.olist() }}) }});
    try testing.expect(allow.op(.{ .op = "load" }).ok);

    const fd = sdk.RbacFeature.make();
    const deny = fh.fh_make(null, &.{.{ .feat = fd, .options = h.jo(&.{
        .{ "deny", h.vbool(true) },
        .{ "permissions", h.olist() },
    }) }});
    const res = deny.op(.{ .op = "load" });
    try testing.expect(std.mem.eql(u8, fh.fh_err_code(res.err), "rbac_denied"));
}

test "feature rbac: inactive is noop" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "active", h.vbool(false) },
        .{ "deny", h.vbool(true) },
    }) }});
    try testing.expect(hh.op(.{ .op = "load" }).ok);
}

// =====================================================================
// metrics
// =====================================================================

test "feature metrics: counts ok and err per op" {
    if (!fh.fh_present(&.{ "metrics", "netsim" })) return;
    const mf_feat = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(mf_feat.ptr));
    const nf_feat = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "failTimes", h.vnum(1) }, .{ "failStatus", h.vnum(500) } }) },
        .{ .feat = mf_feat, .options = vnull() },
    });
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "list" });
    try testing.expect(mf.total.count == 3 and mf.total.ok == 2 and mf.total.err == 1);
    const wl = mf.ops.get("widget.load") orelse unreachable;
    try testing.expect(wl.count == 2);
}

test "feature metrics: injected clock" {
    if (!fh.fh_present(&.{"metrics"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "now", clock.now_fn() }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(mf.total.count == 1);
    try testing.expect(mf.total.total_ms == 0);
}

test "feature metrics: inactive records nothing" {
    if (!fh.fh_present(&.{"metrics"})) return;
    const f = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(mf.total.count == 0);
}

// =====================================================================
// sensitive names: clean masks a value by the name of its field, and an
// operation or an actor is no field, so a name holding a sensitive word
// reaches the sink in full.
// =====================================================================

test "feature sensitive names: metrics sink gets the counters of each such operation" {
    if (!fh.fh_present(&.{"metrics"})) return;
    const seen = fh.Collector.new();
    const f = sdk.MetricsFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "sink", seen.fn_val() }}) }});
    _ = hh.op(.{ .entity = "api_key_scope", .op = "list" });
    _ = hh.op(.{ .entity = "token", .op = "load" });
    try testing.expect(seen.len() == 2);
    const ops = h.getp(seen.at(1), "ops");
    try testing.expect(h.veq(h.getp(h.getp(ops, "api_key_scope.list"), "count"), h.vnum(1)));
    try testing.expect(h.veq(h.getp(h.getp(ops, "token.load"), "count"), h.vnum(1)));
    try testing.expect(h.veq(h.getp(h.getp(seen.at(1), "total"), "count"), h.vnum(2)));
}

test "feature sensitive names: cost sink gets each such actor and operation" {
    if (!fh.fh_present(&.{"cost"})) return;
    const sunk = fh.Collector.new();
    const f = sdk.CostFeature.make();
    const cf: *sdk.CostFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "unit", h.vnum(1) },
        .{ "sink", sunk.fn_val() },
    }) }});
    _ = hh.op(.{
        .entity = "api_key_scope",
        .op = "list",
        .ctrl = h.jo(&.{.{ "actor", h.vstr("token-bot") }}),
    });
    try testing.expect(sunk.len() == 1);
    try testing.expect(h.veq(h.getp(sunk.at(0), "entity"), h.vstr("api_key_scope")));
    try testing.expect(h.veq(h.getp(sunk.at(0), "actor"), h.vstr("token-bot")));
    const op = cf.track.ops.get("api_key_scope.list") orelse unreachable;
    try testing.expect(op.calls == 1 and op.amount == 1);
    const actor = cf.track.actors.get("token-bot") orelse unreachable;
    try testing.expect(actor.calls == 1 and actor.amount == 1);
}

// =====================================================================
// telemetry
// =====================================================================

test "feature telemetry: keeps the last max spans" {
    if (!fh.fh_present(&.{"telemetry"})) return;
    for (max_cases) |case| {
        const exp = fh.Collector.new();
        const f = sdk.TelemetryFeature.make();
        const tf: *sdk.TelemetryFeature = @ptrCast(@alignCast(f.ptr));
        const options = withMax(case.max, h.jo(&.{.{ "exporter", exp.fn_val() }}));
        const hh = fh.fh_make(null, &.{.{ .feat = f, .options = options }});
        var n: i64 = 1;
        while (n <= case.records) : (n += 1) {
            const entity = try std.fmt.allocPrint(h.A(), "w{d}", .{n});
            _ = hh.op(.{ .entity = entity, .op = "load" });
        }
        try testing.expect(@as(i64, @intCast(exp.len())) == case.records);
        try testing.expect(tf.spans.items.len == case.kept);
        try testing.expect(tf.active_spans == 0);
        const want = if (case.kept > 0) h.vstr("w2.load") else vnull();
        try testing.expect(h.veq(want, oldest(tf.spans.items, "name")));
    }
}

test "feature telemetry: opens spans and propagates headers" {
    if (!fh.fh_present(&.{"telemetry"})) return;
    const rec = fh.Recorder.new(null);
    const exp = fh.Collector.new();
    const f = sdk.TelemetryFeature.make();
    const tf: *sdk.TelemetryFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "exporter", exp.fn_val() }}) }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(res.ok);
    try testing.expect(tf.spans.items.len == 1);
    try testing.expect(exp.len() == 1);
    const sent = fh.rec_headers(rec, 0);
    try testing.expect(h.veq(h.getp(sent, "X-Trace-Id"), h.getp(tf.spans.items[0], "traceId")));
    const tp = h.get_str(sent, "traceparent") orelse "";
    try testing.expect(std.mem.startsWith(u8, tp, "00-") and std.mem.endsWith(u8, tp, "-01"));
}

test "feature telemetry: records failed span" {
    if (!fh.fh_present(&.{ "telemetry", "netsim" })) return;
    const f = sdk.TelemetryFeature.make();
    const tf: *sdk.TelemetryFeature = @ptrCast(@alignCast(f.ptr));
    const nf_feat = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "failTimes", h.vnum(1) }, .{ "failStatus", h.vnum(500) } }) },
        .{ .feat = f, .options = vnull() },
    });
    _ = hh.op(.{ .op = "load" });
    try testing.expect(tf.spans.items.len == 1);
    try testing.expect((h.get_bool(tf.spans.items[0], "ok") orelse true) == false);
}

test "feature telemetry: injected idgen and clock" {
    if (!fh.fh_present(&.{"telemetry"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.TelemetryFeature.make();
    const tf: *sdk.TelemetryFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "idgen", fh.suffixFn("-X") },
        .{ "now", clock.now_fn() },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.veq(h.getp(tf.spans.items[0], "traceId"), h.vstr("trace-X")));
    try testing.expect(h.veq(h.getp(tf.spans.items[0], "durationMs"), h.vnum(0)));
}

test "feature telemetry: inactive records nothing" {
    if (!fh.fh_present(&.{"telemetry"})) return;
    const f = sdk.TelemetryFeature.make();
    const tf: *sdk.TelemetryFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(tf.spans.items.len == 0);
}

// =====================================================================
// debug
// =====================================================================

test "feature debug: a max of zero or below keeps nothing" {
    if (!fh.fh_present(&.{"debug"})) return;
    for ([_]i64{ 0, -1 }) |bound| {
        const seen = fh.Collector.new();
        const f = sdk.DebugFeature.make();
        const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
        const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
            .{ "max", h.vnum(bound) },
            .{ "onEntry", seen.fn_val() },
        }) }});
        _ = hh.op(.{ .op = "load" });
        _ = hh.op(.{ .op = "list" });
        try testing.expect(df.entries.items.len == 0);
        try testing.expect(seen.len() == 2);
    }
}

test "feature debug: redacts and honours onentry max" {
    if (!fh.fh_present(&.{"debug"})) return;
    const seen = fh.Collector.new();
    const f = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "max", h.vnum(1) },
        .{ "onEntry", seen.fn_val() },
    }) }});
    _ = hh.op(.{ .op = "load", .headers = h.jo(&.{.{ "authorization", h.vstr("Bearer secret") }}) });
    _ = hh.op(.{ .op = "list" });
    try testing.expect(df.entries.items.len == 1);
    try testing.expect(seen.len() == 2);
    const hdrs = h.getp(seen.at(0), "headers");
    try testing.expect(h.veq(h.getp(hdrs, "authorization"), h.vstr("[redacted]")));
}

test "feature debug: captures failures" {
    if (!fh.fh_present(&.{ "debug", "netsim" })) return;
    const f = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
    const nf_feat = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "failTimes", h.vnum(1) }, .{ "failStatus", h.vnum(500) } }) },
        .{ .feat = f, .options = vnull() },
    });
    _ = hh.op(.{ .op = "load" });
    try testing.expect(df.entries.items.len == 1);
    try testing.expect((h.get_bool(df.entries.items[0], "ok") orelse true) == false);
}

test "feature debug: injected clock and custom redact" {
    if (!fh.fh_present(&.{"debug"})) return;
    const clock = fh.FhClock.new();
    const f = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "now", clock.now_fn() },
        .{ "redact", h.ja(&.{h.vstr("x-secret")}) },
    }) }});
    _ = hh.op(.{ .op = "load", .headers = h.jo(&.{
        .{ "x-secret", h.vstr("hide") },
        .{ "x-ok", h.vstr("show") },
    }) });
    const hdrs = h.getp(df.entries.items[0], "headers");
    try testing.expect(h.veq(h.getp(hdrs, "x-secret"), h.vstr("[redacted]")));
    try testing.expect(h.veq(h.getp(hdrs, "x-ok"), h.vstr("show")));
}

test "feature debug: inactive records nothing" {
    if (!fh.fh_present(&.{"debug"})) return;
    const f = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(df.entries.items.len == 0);
}

test "feature debug: trace off by default, on records context, spec and fetch definition" {
    if (!fh.fh_present(&.{"debug"})) return;
    const off = sdk.DebugFeature.make();
    const doff: *sdk.DebugFeature = @ptrCast(@alignCast(off.ptr));
    _ = fh.fh_make(null, &.{.{ .feat = off, .options = vnull() }}).op(.{ .op = "load" });
    try testing.expect(h.is_noval(h.getp(doff.entries.items[0], "trace")));

    const f = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "trace", h.vbool(true) }}) }});
    _ = hh.op(.{
        .op = "create",
        .reqdata = h.jo(&.{.{ "name", h.vstr("w1") }}),
        .query = h.jo(&.{.{ "q", h.vstr("x") }}),
        .body = h.jo(&.{.{ "name", h.vstr("w1") }}),
        .headers = h.jo(&.{
            .{ "authorization", h.vstr("Bearer secret") },
            .{ "x-plain", h.vstr("kept") },
        }),
    });
    const trace = h.getp(df.entries.items[0], "trace");
    const context = h.getp(trace, "context");
    const spec = h.getp(trace, "spec");
    const fetchdef = h.getp(trace, "fetchdef");
    try testing.expect(h.veq(h.getp(context, "op"), h.vstr("create")));
    try testing.expect(h.veq(h.getp(context, "reqdata"), h.ja(&.{h.vstr("name")})));
    try testing.expect(h.veq(h.getp(spec, "method"), h.vstr("POST")));
    try testing.expect(h.veq(h.getp(h.getp(spec, "query"), "q"), h.vstr("x")));
    try testing.expect(h.veq(h.getp(h.getp(spec, "body"), "name"), h.vstr("w1")));
    try testing.expect(h.veq(h.getp(h.getp(spec, "headers"), "authorization"), h.vstr("[redacted]")));
    try testing.expect(h.veq(h.getp(fetchdef, "method"), h.vstr("POST")));
    try testing.expect(std.mem.indexOf(u8, h.get_str(fetchdef, "url") orelse "", "q=x") != null);
    try testing.expect(h.veq(h.getp(h.getp(fetchdef, "headers"), "x-plain"), h.vstr("kept")));
}

test "feature debug: trace keeps the size of the body sent, never a field under a sensitive name" {
    if (!fh.fh_present(&.{"debug"})) return;
    const field = "CANARY-PW-j4k8m2n6p0";
    const seen = fh.Collector.new();
    const rec = fh.Recorder.new(null);
    const f = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "trace", h.vbool(true) },
        .{ "onEntry", seen.fn_val() },
    }) }});
    const data = h.jo(&.{ .{ "name", h.vstr("w1") }, .{ "password", h.vstr(field) } });
    _ = hh.op(.{ .op = "create", .reqdata = data, .body = data });
    const sent = h.get_str(fh.rec_fetchdef(rec, 0), "body") orelse "";
    try testing.expect(std.mem.indexOf(u8, sent, field) != null);
    try testing.expect(seen.len() == 1);
    for ([_]Value{ df.entries.items[0], seen.at(0) }) |out| {
        const text = h.jsonify_compact(out);
        try testing.expect(std.mem.indexOf(u8, text, "fetchdef") != null);
        try testing.expect(std.mem.indexOf(u8, text, field) == null);
    }
    const fetchdef = h.getp(h.getp(df.entries.items[0], "trace"), "fetchdef");
    try testing.expect(h.veq(h.getp(fetchdef, "bodySize"), h.vnum(@intCast(sent.len))));
    try testing.expect(h.is_noval(h.getp(fetchdef, "body")));
}

// =====================================================================
// audit
// =====================================================================

test "feature audit: a max of zero or below keeps nothing" {
    if (!fh.fh_present(&.{"audit"})) return;
    for ([_]i64{ 0, -1 }) |bound| {
        const sunk = fh.Collector.new();
        const f = sdk.AuditFeature.make();
        const af: *sdk.AuditFeature = @ptrCast(@alignCast(f.ptr));
        const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
            .{ "max", h.vnum(bound) },
            .{ "sink", sunk.fn_val() },
        }) }});
        _ = hh.op(.{ .op = "load" });
        _ = hh.op(.{ .op = "list" });
        try testing.expect(af.records.items.len == 0);
        try testing.expect(sunk.len() == 2);
    }
}

test "feature audit: one record per op sink actor" {
    if (!fh.fh_present(&.{ "audit", "netsim" })) return;
    const sunk = fh.Collector.new();
    const f = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(f.ptr));
    const nf_feat = sdk.NetsimFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{ .{ "failTimes", h.vnum(1) }, .{ "failStatus", h.vnum(500) } }) },
        .{ .feat = f, .options = h.jo(&.{
            .{ "actor", h.vstr("svc") },
            .{ "max", h.vnum(5) },
            .{ "sink", sunk.fn_val() },
        }) },
    });
    _ = hh.op(.{ .op = "remove", .path = "/w/1" });
    _ = hh.op(.{ .op = "load", .ctrl = h.jo(&.{.{ "actor", h.vstr("per-call") }}) });
    try testing.expect(af.records.items.len == 2);
    try testing.expect(h.veq(h.getp(af.records.items[0], "outcome"), h.vstr("error")));
    try testing.expect(h.veq(h.getp(af.records.items[0], "actor"), h.vstr("svc")));
    try testing.expect(h.veq(h.getp(af.records.items[1], "actor"), h.vstr("per-call")));
    try testing.expect(sunk.len() == 2);
}

test "feature audit: default actor anonymous" {
    if (!fh.fh_present(&.{"audit"})) return;
    const f = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.veq(h.getp(af.records.items[0], "actor"), h.vstr("anonymous")));
}

test "feature audit: injected clock" {
    if (!fh.fh_present(&.{"audit"})) return;
    const f = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "now", fh.constFn(h.vnum(42)) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.veq(h.getp(af.records.items[0], "ts"), h.vnum(42)));
}

test "feature audit: inactive records nothing" {
    if (!fh.fh_present(&.{"audit"})) return;
    const f = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(af.records.items.len == 0);
}

// =====================================================================
// action keys: a custom action is `$action` in the request argument, and
// its keys name it: `<entity>.<op>:<action>`, most specific first.
// =====================================================================

fn akAudio() Value {
    return h.jo(&.{ .{ "$action", h.vstr("audio") }, .{ "id", h.vstr("e1") } });
}

fn akRecord() Value {
    return h.jo(&.{.{ "id", h.vstr("e1") }});
}

fn akLoad(reqmatch: Value) fh.FhOpSpec {
    return .{ .entity = "episode", .op = "load", .reqmatch = reqmatch };
}

fn akRules(perms: Value) Value {
    return h.jo(&.{
        .{ "rules", h.jo(&.{
            .{ "episode.load", h.vstr("read") },
            .{ "episode.load:audio", h.vstr("audio") },
        }) },
        .{ "permissions", perms },
    });
}

fn hasKey(v: Value, key: []const u8) bool {
    return v == .object and v.object.get(key) != null;
}

test "feature action-keys: rbac grants the record and refuses the action" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.RbacFeature.make();
    const rf: *sdk.RbacFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = akRules(h.ja(&.{h.vstr("read")})) }});
    try testing.expect(hh.op(akLoad(akRecord())).ok);
    const res = hh.op(akLoad(akAudio()));
    try testing.expectEqualStrings("rbac_denied", fh.fh_err_code(res.err));
    try testing.expect(rec.count() == 1);
    try testing.expect(h.veq(h.getp(rf.last, "action"), h.vstr("audio")));
    try testing.expect(std.mem.indexOf(u8, res.err.?.msg, "operation \"load:audio\"") != null);
}

test "feature action-keys: rbac grants the action and refuses the record" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = akRules(h.ja(&.{h.vstr("audio")})) }});
    try testing.expectEqualStrings("rbac_denied", fh.fh_err_code(hh.op(akLoad(akRecord())).err));
    try testing.expect(hh.op(akLoad(akAudio())).ok);
}

test "feature action-keys: rbac with no action rule falls back to the operation" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rules", h.jo(&.{.{ "episode.load", h.vstr("read") }}) },
        .{ "permissions", h.olist() },
    }) }});
    try testing.expectEqualStrings("rbac_denied", fh.fh_err_code(hh.op(akLoad(akAudio())).err));
}

test "feature action-keys: rbac reads a data op's action from reqdata only" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rules", h.jo(&.{.{ "episode.create:upload", h.vstr("write") }}) },
        .{ "permissions", h.olist() },
    }) }});
    const upload = h.jo(&.{.{ "$action", h.vstr("upload") }});
    const res = hh.op(.{ .entity = "episode", .op = "create", .reqdata = upload });
    try testing.expectEqualStrings("rbac_denied", fh.fh_err_code(res.err));
    try testing.expect(hh.op(.{ .entity = "episode", .op = "create", .reqmatch = upload }).ok);
}

test "feature action-keys: metrics counts an action apart from its operation" {
    if (!fh.fh_present(&.{"metrics"})) return;
    const f = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(akLoad(akRecord()));
    _ = hh.op(akLoad(akAudio()));
    _ = hh.op(akLoad(akAudio()));
    try testing.expect(mf.total.count == 3);
    try testing.expect((mf.ops.get("episode.load") orelse unreachable).count == 1);
    try testing.expect((mf.ops.get("episode.load:audio") orelse unreachable).count == 2);
}

test "feature action-keys: audit names the action, and a plain record has none" {
    if (!fh.fh_present(&.{"audit"})) return;
    const f = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(akLoad(akRecord()));
    _ = hh.op(akLoad(akAudio()));
    try testing.expect(!hasKey(af.records.items[0], "action"));
    try testing.expect(h.veq(h.getp(af.records.items[0], "op"), h.vstr("load")));
    try testing.expect(h.veq(h.getp(af.records.items[1], "action"), h.vstr("audio")));
    try testing.expect(h.veq(h.getp(af.records.items[1], "op"), h.vstr("load")));
}

test "feature action-keys: cost prices and attributes an action apart" {
    if (!fh.fh_present(&.{"cost"})) return;
    const sunk = fh.Collector.new();
    const f = sdk.CostFeature.make();
    const cf: *sdk.CostFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rates", h.jo(&.{
            .{ "episode.load", h.vnum(1) },
            .{ "episode.load:audio", h.vnum(5) },
        }) },
        .{ "sink", sunk.fn_val() },
    }) }});
    _ = hh.op(akLoad(akRecord()));
    _ = hh.op(akLoad(akAudio()));
    const t = cf.track;
    try testing.expect(t.total.amount == 6);
    const plain = t.ops.get("episode.load") orelse unreachable;
    try testing.expect(plain.calls == 1 and plain.amount == 1);
    const audio = t.ops.get("episode.load:audio") orelse unreachable;
    try testing.expect(audio.calls == 1 and audio.amount == 5);
    try testing.expect(sunk.len() == 2);
    try testing.expect(!hasKey(sunk.at(0), "action"));
    try testing.expect(h.veq(h.getp(sunk.at(1), "action"), h.vstr("audio")));
    try testing.expect(h.veq(h.getp(t.last, "action"), h.vstr("audio")));
}

test "feature action-keys: cost prices an action at its operation's rate" {
    if (!fh.fh_present(&.{"cost"})) return;
    const f = sdk.CostFeature.make();
    const cf: *sdk.CostFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{
        .{ "rates", h.jo(&.{ .{ "episode.load", h.vnum(2) }, .{ "*", h.vnum(9) } }) },
    }) }});
    _ = hh.op(akLoad(akAudio()));
    const audio = cf.track.ops.get("episode.load:audio") orelse unreachable;
    try testing.expect(audio.calls == 1 and audio.amount == 2);
}

// A caller's action can hold a registered secret: what a consumer reads is
// cleaned, while rules and rates still match the raw action.
const AK_SECRET = "ak-secret-0123456789";

fn akSecretClient(feats: []const fh.FeatSpec) *fh.FhHarness {
    const hh = fh.fh_make(null, feats);
    hh.utility.clean_add(hh.rootctx, AK_SECRET);
    return hh;
}

fn akSecretLoad() fh.FhOpSpec {
    return akLoad(h.jo(&.{ .{ "$action", h.vstr(AK_SECRET) }, .{ "id", h.vstr("e1") } }));
}

fn noKeyHolds(map: anytype, needle: []const u8) bool {
    var it = map.keyIterator();
    while (it.next()) |k| {
        if (std.mem.indexOf(u8, k.*, needle) != null) return false;
    }
    return true;
}

test "feature action-keys: rbac cleans the action on its record" {
    if (!fh.fh_present(&.{"rbac"})) return;
    const f = sdk.RbacFeature.make();
    const rf: *sdk.RbacFeature = @ptrCast(@alignCast(f.ptr));
    const hh = akSecretClient(&.{.{ .feat = f, .options = h.jo(&.{
        .{ "rules", h.jo(&.{.{ "episode.load:" ++ AK_SECRET, h.vstr("audio") }}) },
        .{ "permissions", h.olist() },
    }) }});
    try testing.expectEqualStrings("rbac_denied", fh.fh_err_code(hh.op(akSecretLoad()).err));
    const masked = hh.utility.clean_str(hh.rootctx, AK_SECRET);
    try testing.expect(h.veq(h.getp(rf.last, "action"), h.vstr(masked)));
    try testing.expect(std.mem.indexOf(u8, h.stringify(rf.last), AK_SECRET) == null);
}

test "feature action-keys: metrics files an action under its cleaned name" {
    if (!fh.fh_present(&.{"metrics"})) return;
    const f = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(f.ptr));
    const hh = akSecretClient(&.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(akSecretLoad());
    _ = hh.op(akLoad(akAudio()));
    try testing.expect(mf.total.count == 2);
    try testing.expect(noKeyHolds(mf.ops, AK_SECRET));
    try testing.expect((mf.ops.get("episode.load:audio") orelse unreachable).count == 1);
}

test "feature action-keys: cost attributes an action under its cleaned name" {
    if (!fh.fh_present(&.{"cost"})) return;
    const f = sdk.CostFeature.make();
    const cf: *sdk.CostFeature = @ptrCast(@alignCast(f.ptr));
    const hh = akSecretClient(&.{.{ .feat = f, .options = h.jo(&.{
        .{ "rates", h.jo(&.{
            .{ "episode.load:" ++ AK_SECRET, h.vnum(7) },
            .{ "episode.load:audio", h.vnum(5) },
        }) },
    }) }});
    _ = hh.op(akSecretLoad());
    _ = hh.op(akLoad(akAudio()));
    try testing.expect(cf.track.total.amount == 12);
    try testing.expect(noKeyHolds(cf.track.ops, AK_SECRET));
    const audio = cf.track.ops.get("episode.load:audio") orelse unreachable;
    try testing.expect(audio.calls == 1 and audio.amount == 5);
}

// With `action` a sensitive key name, even a plain action is masked where a
// consumer reads it.
test "feature action-keys: a sensitive action key masks a plain action" {
    if (!fh.fh_present(&.{ "rbac", "metrics", "cost" })) return;
    const rfeat = sdk.RbacFeature.make();
    const rf: *sdk.RbacFeature = @ptrCast(@alignCast(rfeat.ptr));
    const mfeat = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(mfeat.ptr));
    const cfeat = sdk.CostFeature.make();
    const cf: *sdk.CostFeature = @ptrCast(@alignCast(cfeat.ptr));
    const hh = fh.fh_make(null, &.{
        .{ .feat = rfeat, .options = akRules(h.ja(&.{h.vstr("audio")})) },
        .{ .feat = mfeat, .options = vnull() },
        .{ .feat = cfeat, .options = h.jo(&.{.{ "rates", h.jo(&.{.{ "episode.load:audio", h.vnum(5) }}) }}) },
    });
    const keys = h.getp(hh.rootctx.cleancfg, "keys");
    try testing.expect(keys == .array);
    keys.array.append(h.vstr("action")) catch unreachable;
    const masked = h.get_str(hh.utility.clean(hh.rootctx, h.jo(&.{.{ "action", h.vstr("audio") }})), "action") orelse "";
    try testing.expect(!std.mem.eql(u8, masked, "audio"));

    try testing.expect(hh.op(akLoad(akAudio())).ok);
    const bucket = std.fmt.allocPrint(h.A(), "episode.load:{s}", .{masked}) catch unreachable;
    try testing.expect(h.veq(h.getp(rf.last, "action"), h.vstr(masked)));
    try testing.expect((mf.ops.get(bucket) orelse return error.NoMetricsBucket).count == 1);
    const cb = cf.track.ops.get(bucket) orelse return error.NoCostBucket;
    try testing.expect(cb.calls == 1 and cb.amount == 5);
}

// =====================================================================
// one call, one id
// =====================================================================

test "feature telemetry, debug and audit: carry one call's context id" {
    if (!fh.fh_present(&.{ "telemetry", "debug", "audit" })) return;
    const tfeat = sdk.TelemetryFeature.make();
    const tf: *sdk.TelemetryFeature = @ptrCast(@alignCast(tfeat.ptr));
    const dfeat = sdk.DebugFeature.make();
    const df: *sdk.DebugFeature = @ptrCast(@alignCast(dfeat.ptr));
    const afeat = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(afeat.ptr));
    const hh = fh.fh_make(null, &.{
        .{ .feat = tfeat, .options = vnull() },
        .{ .feat = dfeat, .options = vnull() },
        .{ .feat = afeat, .options = vnull() },
    });
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "list" });
    const calls = af.records.items;
    try testing.expect(calls.len == 2);
    for (calls) |rec| {
        const id = h.get_str(rec, "correlationId") orelse "";
        try testing.expect(id.len != 0);
    }
    try testing.expect(!h.veq(h.getp(calls[0], "correlationId"), h.getp(calls[1], "correlationId")));
    try testing.expect(tf.spans.items.len == calls.len);
    try testing.expect(df.entries.items.len == calls.len);
    for (calls, tf.spans.items, df.entries.items) |rec, span, entry| {
        const id = h.getp(rec, "correlationId");
        try testing.expect(h.veq(h.getp(span, "correlationId"), id));
        try testing.expect(h.veq(h.getp(entry, "correlationId"), id));
    }
}

// =====================================================================
// clienttrack
// =====================================================================

test "feature clienttrack: stable client id unique request ids ua" {
    if (!fh.fh_present(&.{"clienttrack"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ClienttrackFeature.make();
    const cf: *sdk.ClienttrackFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "clientName", h.vstr("Acme") },
        .{ "clientVersion", h.vstr("2.0.0") },
    }) }});
    _ = hh.op(.{ .op = "load" });
    _ = hh.op(.{ .op = "load" });
    const h0 = fh.rec_headers(rec, 0);
    const h1 = fh.rec_headers(rec, 1);
    try testing.expect(h.veq(h.getp(h0, "User-Agent"), h.vstr("Acme/2.0.0")));
    try testing.expect(h.veq(h.getp(h0, "X-Client-Id"), h.getp(h1, "X-Client-Id")));
    try testing.expect(!h.veq(h.getp(h0, "X-Request-Id"), h.getp(h1, "X-Request-Id")));
    try testing.expect(cf.requests == 2);
}

test "feature clienttrack: does not clobber caller ua" {
    if (!fh.fh_present(&.{"clienttrack"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ClienttrackFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "load", .headers = h.jo(&.{.{ "User-Agent", h.vstr("mine") }}) });
    try testing.expect(h.veq(h.getp(fh.rec_headers(rec, 0), "User-Agent"), h.vstr("mine")));
}

test "feature clienttrack: injected idgen fixed session" {
    if (!fh.fh_present(&.{"clienttrack"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ClienttrackFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "sessionId", h.vstr("S1") },
        .{ "idgen", fh.suffixFn("-1") },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.veq(h.getp(fh.rec_headers(rec, 0), "X-Client-Id"), h.vstr("S1")));
    try testing.expect(h.veq(h.getp(fh.rec_headers(rec, 0), "X-Request-Id"), h.vstr("request-1")));
}

test "feature clienttrack: inactive stamps nothing" {
    if (!fh.fh_present(&.{"clienttrack"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ClienttrackFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.is_noval(h.getp(fh.rec_headers(rec, 0), "X-Client-Id")));
}

// =====================================================================
// paging
// =====================================================================

// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. One with `answers` gets them in
// turn, and its record is that of the last one.
const paging_cases =
    \\[
    \\  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    \\    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    \\    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
    \\  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    \\    "res": {"cursor": "c1", "meta": {"after": ""}},
    \\    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    \\    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    \\    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    \\    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
    \\  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    \\    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    \\    "bodies": [{"page": 1}, {"page": 2}]},
    \\  {"name": "a more flag that wins over a cursor",
    \\    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    \\    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    \\    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
    \\  {"name": "a total", "page": {"total": "body.meta.count"},
    \\    "res": {"meta": {"count": 240}},
    \\    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
    \\  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    \\    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    \\    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
    \\  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    \\    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    \\    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
    \\  {"name": "a route that takes a cursor", "query": ["cursor"],
    \\    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
    \\  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    \\    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
    \\  {"name": "a blank cursor",
    \\    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    \\    "urls": ["/w", "/w?cursor=c2"],
    \\    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a blank header",
    \\    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
    \\      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    \\    "urls": ["/w", "/w?page=2"],
    \\    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
    \\  {"name": "a cursor of 0", "query": ["cursor"],
    \\    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    \\    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a next page of 0",
    \\    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
    \\      {"res": {}, "headers": {"x-next-page": "0"}}],
    \\    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    \\  {"name": "a next page of false",
    \\    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    \\    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    \\  {"name": "more pages by their number", "query": ["page"],
    \\    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
    \\      {"res": {"has_more": false}}],
    \\    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "more pages by their number in the body", "fields": ["page"],
    \\    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    \\    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    \\    "bodies": [{"page": 1}, {"page": 2}]},
    \\  {"name": "more pages and nothing to ask with",
    \\    "answers": [{"res": {"has_more": true}}],
    \\    "urls": ["/w"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
    \\  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    \\    "answers": [{"res": {"next": "/w?page=1"}}],
    \\    "urls": ["/w?limit=5&page=1"],
    \\    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
    \\  {"name": "the page number just asked for", "query": ["page"],
    \\    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    \\    "urls": ["/w?page=1", "/w?page=2"],
    \\    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
    \\  {"name": "a cursor that comes back",
    \\    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    \\    "urls": ["/w", "/w?cursor=c2"],
    \\    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
    \\  {"name": "a scroll until a page is empty", "query": ["cursor"],
    \\    "page": {"cursor": "headers.x-cursor"},
    \\    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
    \\      {"res": [2], "headers": {"x-cursor": "s1"}},
    \\      {"res": [], "headers": {"x-cursor": "s1"}}],
    \\    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    \\    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "an empty page with a new cursor", "query": ["cursor"],
    \\    "page": {"cursor": "headers.x-cursor"},
    \\    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    \\    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    \\    "answers": [{"res": {"next_cursor": "c2"}},
    \\      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    \\    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    \\    "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    \\    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    \\    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
    \\  {"name": "a cursor beside an empty next cursor",
    \\    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    \\    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a link to another origin",
    \\    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    \\    "urls": ["/w"],
    \\    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
    \\      "hasMore": false, "unreachable": true}},
    \\  {"name": "a URL for the next page",
    \\    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    \\    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
    \\  {"name": "a path for the next page",
    \\    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    \\    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
    \\  {"name": "a page number where a next is a link", "options": {"next": "url"},
    \\    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    \\    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
    \\  {"name": "a next that is a page number", "query": ["page"],
    \\    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    \\    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    \\    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
    \\  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    \\    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    \\    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    \\    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    \\    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    \\    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    \\    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a link inside a next",
    \\    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
    \\      {"res": {"next": {"page": 4}}}],
    \\    "urls": ["/w", "/w?after=2", "/w?after=3"],
    \\    "paging": {"next": null, "cursor": null, "hasMore": false}},
    \\  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    \\    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    \\    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
    \\  {"name": "a next that is a flag", "query": ["page"],
    \\    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    \\    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
    \\  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    \\    "answers": [{"res": {"meta": {"after": true}}}],
    \\    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    \\    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    \\    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    \\    "body": {"about": "x"},
    \\    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
    \\      {"res": {"next_cursor": {}}}],
    \\    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    \\    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
    \\  {"name": "a page count", "query": ["page"],
    \\    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    \\    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    \\    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    \\    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    \\    "bodies": [{"page": 1}, {"page": 2}]},
    \\  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    \\    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
    \\      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    \\    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
    \\  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    \\    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
    \\      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    \\    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
    \\  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    \\    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    \\    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
    \\  {"name": "a page size of 0", "query": ["page"],
    \\    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    \\    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
    \\  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    \\    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    \\    "urls": ["/w?page=1", "/w?page=2"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a next link whose URL holds a comma", "query": ["page"],
    \\    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    \\    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a next page given as an object", "query": ["page"],
    \\    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
    \\      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    \\    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    \\    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    \\    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count beside a link that is not next", "query": ["page"],
    \\    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    \\    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count beside an empty header", "query": ["page"],
    \\    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    \\    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count beside a next of null", "query": ["page"],
    \\    "answers": [{"res": {"totalPages": 3, "next": null}}],
    \\    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    \\    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    \\    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count on a route that takes no page",
    \\    "answers": [{"res": {"totalPages": 3}}],
    \\    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    \\    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
    \\      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    \\    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    \\    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
    \\      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    \\    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    \\  {"name": "a cursor under the name the model records", "query": ["marker"],
    \\    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    \\    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    \\    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    \\    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    \\    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    \\    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    \\    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    \\    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    \\    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    \\    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    \\    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    \\    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    \\    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    \\    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
    \\  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    \\    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    \\    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    \\    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    \\    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    \\  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    \\    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    \\  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    \\    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
    \\      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    \\    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    \\    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
    \\  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    \\    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    \\    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
    \\  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    \\    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    \\    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
    \\]
;

// The case a reply answers for, as a reply is a plain function.
var paging_case: Value = .{ .null = {} };

fn pagingAnswers() []const Value {
    const answers = h.getp(paging_case, "answers");
    if (answers == .array) return answers.array.data.items;
    return (&paging_case)[0..1];
}

fn replyPagingCase(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
    const answers = pagingAnswers();
    const answer = answers[@min(@as(usize, @intCast(n)), answers.len) - 1];
    return fh.fh_response(200, h.getp(answer, "res"), h.getp(answer, "headers"));
}

fn jsonValue(text: []const u8) !Value {
    const parsed = try std.json.parseFromSlice(std.json.Value, h.A(), text, .{});
    return sdk.vs.fromStdJson(h.A(), parsed.value);
}

// A point as the generated config writes it.
fn pagingPoint(c: Value) !Value {
    const names_of_vars = h.getp(c, "vars");
    if (names_of_vars == .array) {
        const vars = h.olist();
        for (names_of_vars.array.data.items) |name| {
            try vars.array.append(h.jo(&.{.{ "name", name }}));
        }
        const places = h.jo(&.{
            .{ "connpath", h.vstr("data.w") },
            .{ "cursor", h.vstr("pageInfo.endCursor") },
            .{ "more", h.vstr("pageInfo.hasNextPage") },
        });
        return h.jo(&.{
            .{ "kind", h.vstr("graphql") },
            .{ "method", h.vstr("POST") },
            .{ "graphql", h.jo(&.{ .{ "vars", vars }, .{ "page", places } }) },
        });
    }
    const transform = h.jo(&.{.{ "res", h.vstr("`body.items`") }});
    const page = h.getp(c, "page");
    if (page == .object) {
        const parts = h.omap();
        var it = page.object.iterator();
        while (it.next()) |kv| {
            const held = kv.value_ptr.*;
            const part = if (held == .string) h.vstr(try std.mem.concat(h.A(), u8, &.{ "`", held.string, "`" })) else held;
            h.setp(parts, kv.key_ptr.*, part);
        }
        h.setp(transform, "page", parts);
    }
    const query = h.olist();
    const names = h.getp(c, "query");
    if (names == .array) {
        for (names.array.data.items) |name| {
            try query.array.append(h.jo(&.{ .{ "name", name }, .{ "orig", name }, .{ "kind", h.vstr("query") } }));
        }
    }
    const point = h.jo(&.{
        .{ "kind", h.vstr("http") },
        .{ "method", h.vstr("GET") },
        .{ "args", h.jo(&.{.{ "query", query }}) },
        .{ "transform", transform },
    });
    const fields = h.getp(c, "fields");
    if (fields == .array) {
        h.setp(point, "method", h.vstr("POST"));
        h.setp(point, "fields", fields);
    }
    return point;
}

fn numberedPoint() !Value {
    return pagingPoint(h.jo(&.{.{ "query", h.ja(&.{h.vstr("page")}) }}));
}

test "feature paging: follows what the config says" {
    if (!fh.fh_present(&.{"paging"})) return;
    const cases = try jsonValue(paging_cases);
    for (cases.array.data.items) |c| {
        paging_case = c;
        const pages = pagingAnswers().len;
        const rec = fh.Recorder.new(replyPagingCase);
        const f = sdk.PagingFeature.make();
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.getp(c, "options") }});
        const paging = h.omap();
        for (h.getp(c, "urls").array.data.items, 0..) |path, n| {
            const point = try pagingPoint(c);
            _ = hh.op(.{
                .op = "list",
                .method = h.get_str(point, "method").?,
                .path = "/w",
                .point = point,
                .body = h.clone(h.getp(c, "body")),
                .ctrl = h.jo(&.{.{ "paging", paging }}),
            });
            errdefer std.debug.print("{s}: request {d}\n", .{ h.get_str(c, "name").?, n + 1 });
            const url = try std.mem.concat(h.A(), u8, &.{ "http://api.test", path.string });
            try testing.expectEqualStrings(url, fh.rec_url(rec, n));
            const bodies = h.getp(c, "bodies");
            if (bodies == .array) {
                const sent = try jsonValue(h.get_str(fh.rec_fetchdef(rec, n), "body").?);
                try testing.expect(h.veq(sent, bodies.array.data.items[n]));
            }
            if (n + 1 < pages) try testing.expect(h.get_bool(paging, "hasMore").?);
            if (n + 1 == pages) {
                var it = h.getp(c, "paging").object.iterator();
                while (it.next()) |kv| {
                    testing.expect(h.veq(h.getp(paging, kv.key_ptr.*), kv.value_ptr.*)) catch |err| {
                        std.debug.print("{s}: {s}\n", .{ h.get_str(c, "name").?, kv.key_ptr.* });
                        return err;
                    };
                }
            }
        }
    }
}

test "feature paging: stamps page limit and reads headers" {
    if (!fh.fh_present(&.{"paging"})) return;
    const rec = fh.Recorder.new(replyPaging);
    const f = sdk.PagingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "limit", h.vnum(2) }}) }});
    const res = hh.op(.{ .op = "list", .path = "/w", .point = try numberedPoint() });
    const url = fh.rec_url(rec, 0);
    try testing.expect(std.mem.indexOf(u8, url, "page=1") != null);
    try testing.expect(std.mem.indexOf(u8, url, "limit=2") != null);
    const paging = res.result.?.paging;
    try testing.expect(h.veq(h.getp(paging, "nextPage"), h.vnum(2)));
    try testing.expect(h.veq(h.getp(paging, "totalCount"), h.vnum(5)));
    try testing.expect(h.veq(h.getp(paging, "next"), h.vstr("/w?page=2")));
}

test "feature paging: body cursor and explicit cursor" {
    if (!fh.fh_present(&.{"paging"})) return;
    const rec = fh.Recorder.new(replyCursor);
    const f = sdk.PagingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    const res = hh.op(.{
        .op = "list",
        .path = "/w",
        .ctrl = h.jo(&.{.{ "paging", h.jo(&.{.{ "cursor", h.vstr("xyz") }}) }}),
    });
    try testing.expect(std.mem.indexOf(u8, fh.rec_url(rec, 0), "cursor=xyz") != null);
    const paging = res.result.?.paging;
    try testing.expect(h.veq(h.getp(paging, "cursor"), h.vstr("abc")));
    try testing.expect(h.veq(h.getp(paging, "hasMore"), h.vbool(true)));
}

// The documented hasMore loop, one request per page.
fn pagingWalk(reply: fh.ReplyFn, want: []const []const u8) !void {
    _ = try pagingWalkWith(reply, vnull(), want);
}

fn pagingWalkWith(reply: fh.ReplyFn, options: Value, want: []const []const u8) !Value {
    return pagingWalkAt(reply, options, vnull(), want);
}

// The operation takes a page number and declares the servers of the point given.
fn pagingWalkAt(reply: fh.ReplyFn, options: Value, point: Value, want: []const []const u8) !Value {
    const rec = fh.Recorder.new(reply);
    const f = sdk.PagingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = options }});
    const paging = h.omap();
    const ctrl = h.jo(&.{.{ "paging", paging }});
    const asked = try numberedPoint();
    if (!h.is_noval(point)) h.setp(asked, "servers", h.getp(point, "servers"));
    _ = hh.op(.{ .op = "list", .path = "/w", .point = asked, .ctrl = ctrl });
    while (h.veq(h.getp(paging, "hasMore"), h.vbool(true)) and rec.calls.items.len < 4) {
        _ = hh.op(.{ .op = "list", .path = "/w", .point = asked, .ctrl = ctrl });
    }
    try testing.expectEqual(want.len, rec.calls.items.len);
    for (want, 0..) |url, i| try testing.expectEqualStrings(url, fh.rec_url(rec, i));
    try testing.expect(h.veq(h.getp(paging, "hasMore"), h.vbool(false)));
    return paging;
}

test "feature paging: a link to another origin ends the walk" {
    if (!fh.fh_present(&.{"paging"})) return;
    const paging = try pagingWalkWith(replyForeignLink, vnull(), &.{"http://api.test/w?page=1"});
    try testing.expect(h.veq(h.getp(paging, "foreign"), h.vstr("https://elsewhere.test/w?after=b3")));
}

// A page that links to each of these in turn, then to nothing.
fn linking(comptime links: []const []const u8) fh.ReplyFn {
    return struct {
        fn reply(n: i64, _: *sdk.Context, _: Value) fh.E!Value {
            const at: usize = @intCast(n - 1);
            if (links.len <= at) return fh.fh_response(200, h.ja(&.{}), vnull());
            const link = std.fmt.allocPrint(h.A(), "<{s}>; rel=\"next\"", .{links[at]}) catch "";
            return fh.fh_response(200, h.ja(&.{}), h.jo(&.{.{ "link", h.vstr(link) }}));
        }
    }.reply;
}

fn filesServer(comptime path: []const u8) Value {
    return h.jo(&.{.{ "servers", h.ja(&.{h.jo(&.{.{ "url", h.vstr("https://files.api.test" ++ path) }})}) }});
}

test "feature paging: a link to a server the operation declares is followed there" {
    if (!fh.fh_present(&.{"paging"})) return;
    const next = "https://files.api.test/v1/w?after=b3";
    const declared = try pagingWalkAt(linking(&.{next}), vnull(), filesServer("/v1"), &.{ "http://api.test/w?page=1", next });
    try testing.expect(h.is_noval(h.getp(declared, "foreign")));
    const without = try pagingWalkWith(linking(&.{next}), vnull(), &.{"http://api.test/w?page=1"});
    try testing.expect(h.veq(h.getp(without, "foreign"), h.vstr(next)));
}

test "feature paging: one path on two of the servers is two requests" {
    if (!fh.fh_present(&.{"paging"})) return;
    const again = "https://files.api.test/w?page=1";
    const paging = try pagingWalkAt(linking(&.{ again, again, again }), vnull(), filesServer(""), &.{ "http://api.test/w?page=1", again });
    try testing.expect(h.veq(h.getp(paging, "unreachable"), h.vbool(true)));
}

test "feature paging: a path in a link from a declared server it followed stays on that server" {
    if (!fh.fh_present(&.{"paging"})) return;
    _ = try pagingWalkAt(linking(&.{ "https://files.api.test/v1/w?after=b3", "/v1/w?after=c4" }), vnull(), filesServer("/v1"), &.{
        "http://api.test/w?page=1",
        "https://files.api.test/v1/w?after=b3",
        "https://files.api.test/v1/w?after=c4",
    });
}

test "feature paging: next cursor sends a value starting with a slash as the cursor" {
    if (!fh.fh_present(&.{"paging"})) return;
    _ = try pagingWalkWith(replySlashCursor, h.jo(&.{.{ "next", h.vstr("cursor") }}), &.{ "http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3" });
}

test "feature paging: a body next is sent back as the cursor" {
    if (!fh.fh_present(&.{"paging"})) return;
    try pagingWalk(replyNextCursor, &.{ "http://api.test/w?page=1", "http://api.test/w?cursor=c3", "http://api.test/w?cursor=c6" });
}

test "feature paging: a body next URL is the next request" {
    if (!fh.fh_present(&.{"paging"})) return;
    try pagingWalk(replyNextUrl, &.{ "http://api.test/w?page=1", "http://api.test/v2/w?cursor=c%2F3&limit=3", "http://api.test/v2/w?cursor=c6" });
}

test "feature paging: a Link next URL is the next request" {
    if (!fh.fh_present(&.{"paging"})) return;
    try pagingWalk(replyLinkNext, &.{ "http://api.test/w?page=1", "http://api.test/w?after=b3", "http://api.test/w?after=b6" });
}

test "feature paging: a query-only Link keeps the path" {
    if (!fh.fh_present(&.{"paging"})) return;
    try pagingWalk(replyQueryOnlyLink, &.{ "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/items?page=3" });
}

test "feature paging: a path-relative Link resolves against the request" {
    if (!fh.fh_present(&.{"paging"})) return;
    try pagingWalk(replyPathRelativeLink, &.{ "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/more?page=3" });
}

test "feature paging: non-list not paged" {
    if (!fh.fh_present(&.{"paging"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.PagingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "load", .path = "/w/1", .point = try numberedPoint() });
    try testing.expect(std.mem.indexOf(u8, fh.rec_url(rec, 0), "page=") == null);
}

test "feature paging: inactive stamps nothing" {
    if (!fh.fh_present(&.{"paging"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.PagingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    _ = hh.op(.{ .op = "list", .path = "/w", .point = try numberedPoint() });
    try testing.expect(std.mem.indexOf(u8, fh.rec_url(rec, 0), "page=") == null);
}

// =====================================================================
// streaming
// =====================================================================

test "feature streaming: streams list items" {
    if (!fh.fh_present(&.{"streaming"})) return;
    const clock = fh.FhClock.new();
    const rec = fh.Recorder.new(replyStreamItems);
    const f = sdk.StreamingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "chunkDelay", h.vnum(5) },
        .{ "sleep", clock.sleep_fn() },
    }) }});
    const res = hh.op(.{ .op = "list", .path = "/w" });
    try testing.expect(res.result.?.streaming);
    const sf = res.result.?.stream orelse unreachable;
    const seen = sf.call(sf.ctx);
    try testing.expect(h.veq(h.ja(seen), h.ja(&.{ h.vstr("a"), h.vstr("b"), h.vstr("c") })));
    try testing.expect(clock.now() == 15);
}

test "feature streaming: batches with chunksize" {
    if (!fh.fh_present(&.{"streaming"})) return;
    const rec = fh.Recorder.new(replyStreamNums);
    const f = sdk.StreamingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "chunkSize", h.vnum(2) }}) }});
    const res = hh.op(.{ .op = "list", .path = "/w" });
    const sf = res.result.?.stream orelse unreachable;
    const batches = sf.call(sf.ctx);
    const want = h.ja(&.{
        h.ja(&.{ h.vnum(1), h.vnum(2) }),
        h.ja(&.{ h.vnum(3), h.vnum(4) }),
        h.ja(&.{h.vnum(5)}),
    });
    try testing.expect(h.veq(h.ja(batches), want));
}

test "feature streaming: a failed result keeps no stream" {
    if (!fh.fh_present(&.{"streaming"})) return;
    const rec = fh.Recorder.new(reply503);
    const f = sdk.StreamingFeature.make();
    const sf: *sdk.StreamingFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    const res = hh.op(.{ .op = "list", .path = "/w" });
    try testing.expect(!res.result.?.streaming);
    try testing.expect(res.result.?.stream == null);
    try testing.expect(sf.opened == 0);
}

test "feature streaming: an empty list streams nothing" {
    if (!fh.fh_present(&.{"streaming"})) return;
    const rec = fh.Recorder.new(replyEmptyList);
    const f = sdk.StreamingFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    const res = hh.op(.{ .op = "list", .path = "/w" });
    const sf = res.result.?.stream orelse unreachable;
    try testing.expectEqual(@as(usize, 0), sf.call(sf.ctx).len);
}

test "feature streaming: non-list not streamed" {
    if (!fh.fh_present(&.{"streaming"})) return;
    const f = sdk.StreamingFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = vnull() }});
    const res = hh.op(.{ .op = "load" });
    try testing.expect(!res.result.?.streaming);
    try testing.expect(res.result.?.stream == null);
}

test "feature streaming: inactive is noop" {
    if (!fh.fh_present(&.{"streaming"})) return;
    const f = sdk.StreamingFeature.make();
    const sf: *sdk.StreamingFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(null, &.{.{ .feat = f, .options = h.jo(&.{.{ "active", h.vbool(false) }}) }});
    const res = hh.op(.{ .op = "list", .path = "/w" });
    try testing.expect(!res.result.?.streaming);
    try testing.expect(sf.opened == 0);
}

// =====================================================================
// proxy
// =====================================================================

test "feature proxy: routes through proxy" {
    if (!fh.fh_present(&.{"proxy"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ProxyFeature.make();
    const pf: *sdk.ProxyFeature = @ptrCast(@alignCast(f.ptr));
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{.{ "url", h.vstr("http://proxy:8080") }}) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.veq(h.getp(fh.rec_fetchdef(rec, 0), "proxy"), h.vstr("http://proxy:8080")));
    try testing.expect(pf.track.routed == 1);
}

test "feature proxy: bypasses noproxy hosts" {
    if (!fh.fh_present(&.{"proxy"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ProxyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "url", h.vstr("http://proxy:8080") },
        .{ "noProxy", h.ja(&.{h.vstr("api.test")}) },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.is_noval(h.getp(fh.rec_fetchdef(rec, 0), "proxy")));
}

test "feature proxy: fromenv respects explicit url" {
    if (!fh.fh_present(&.{"proxy"})) return;
    // fromEnv only consults the environment when no explicit url is given.
    const rec = fh.Recorder.new(null);
    const f = sdk.ProxyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "fromEnv", h.vbool(true) },
        .{ "url", h.vstr("http://proxy:8080") },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.veq(h.getp(fh.rec_fetchdef(rec, 0), "proxy"), h.vstr("http://proxy:8080")));
}

test "feature proxy: fromenv fills an empty option" {
    if (!fh.fh_present(&.{"proxy"})) return;
    const threaded = std.Io.Threaded.global_single_threaded;
    const saved = threaded.environ.process_environ;
    if (@TypeOf(saved.block) != std.process.Environ.PosixBlock) return error.SkipZigTest;
    const vars = [_:null]?[*:0]const u8{ "HTTPS_PROXY=http://env-proxy:8080", "NO_PROXY=api.test" };
    threaded.environ.process_environ = .{ .block = .{ .slice = &vars } };
    defer threaded.environ.process_environ = saved;

    for ([_]Value{ h.ja(&.{}), h.ja(&.{h.vstr("other.test")}) }, 0..) |no_proxy, listed| {
        const rec = fh.Recorder.new(null);
        const f = sdk.ProxyFeature.make();
        const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
            .{ "fromEnv", h.vbool(true) },
            .{ "url", h.vstr("") },
            .{ "noProxy", no_proxy },
        }) }});
        _ = hh.op(.{ .op = "load" });
        const proxy = h.getp(fh.rec_fetchdef(rec, 0), "proxy");
        try testing.expect(if (listed == 0) h.is_noval(proxy) else h.veq(proxy, h.vstr("http://env-proxy:8080")));
    }
}

test "feature proxy: an empty url is no url" {
    if (!fh.fh_present(&.{"proxy"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ProxyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "url", h.vstr("") },
        .{ "noProxy", h.ja(&.{}) },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.is_noval(h.getp(fh.rec_fetchdef(rec, 0), "proxy")));
}

test "feature proxy: no url is noop" {
    if (!fh.fh_present(&.{"proxy"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ProxyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = vnull() }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.is_noval(h.getp(fh.rec_fetchdef(rec, 0), "proxy")));
}

test "feature proxy: inactive does not wrap" {
    if (!fh.fh_present(&.{"proxy"})) return;
    const rec = fh.Recorder.new(null);
    const f = sdk.ProxyFeature.make();
    const hh = fh.fh_make(rec.fetcher(), &.{.{ .feat = f, .options = h.jo(&.{
        .{ "active", h.vbool(false) },
        .{ "url", h.vstr("http://proxy:8080") },
    }) }});
    _ = hh.op(.{ .op = "load" });
    try testing.expect(h.is_noval(h.getp(fh.rec_fetchdef(rec, 0), "proxy")));
}

// =====================================================================
// composition + support
// =====================================================================

test "feature composition: cache hit skips simulated failure" {
    if (!fh.fh_present(&.{ "cache", "netsim" })) return;
    const nf_feat = sdk.NetsimFeature.make();
    const nf: *sdk.NetsimFeature = @ptrCast(@alignCast(nf_feat.ptr));
    const cf_feat = sdk.CacheFeature.make();
    const hh = fh.fh_make(null, &.{
        .{ .feat = nf_feat, .options = h.jo(&.{.{ "failEvery", h.vnum(2) }}) },
        .{ .feat = cf_feat, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) },
    });
    try testing.expect(hh.op(.{ .op = "load", .path = "/w" }).ok);
    try testing.expect(hh.op(.{ .op = "load", .path = "/w" }).ok);
    try testing.expect(nf.track.calls == 1);
}

test "feature support smoke" {
    try testing.expect(std.mem.eql(u8, h.stringify(h.vstr("x")), "x"));
}

// =====================================================================
// file transfers: the test feature's byte store
// =====================================================================

fn docPoint(way: []const u8) Value {
    const point = h.jo(&.{
        .{ "parts", h.ja(&.{ h.vstr("doc"), h.vstr("{id}"), h.vstr("file") }) },
        .{ "select", h.jo(&.{.{ "$action", h.vstr("file") }}) },
    });
    if (std.mem.eql(u8, way, "read")) {
        h.setp(point, "response", h.jo(&.{ .{ "kind", h.vstr("raw") }, .{ "binary", h.vbool(true) } }));
    } else if (std.mem.eql(u8, way, "write")) {
        h.setp(point, "body", h.jo(&.{ .{ "kind", h.vstr("raw") }, .{ "binary", h.vbool(true) } }));
    } else {
        h.setp(point, "body", h.jo(&.{
            .{ "kind", h.vstr("multipart") },
            .{ "fields", h.ja(&.{
                h.jo(&.{ .{ "name", h.vstr("file") }, .{ "binary", h.vbool(true) } }),
                h.jo(&.{.{ "name", h.vstr("title") }}),
            }) },
        }));
    }
    return point;
}

const Answer = struct {
    status: i64,
    headers: Value,
    body: []const u8,
    record: Value,

    fn header(self: Answer, name: []const u8) []const u8 {
        if (self.headers != .object) return "";
        var it = self.headers.object.iterator();
        while (it.next()) |kv| {
            if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name) and kv.value_ptr.* == .string) return kv.value_ptr.*.string;
        }
        return "";
    }
};

const Store = struct {
    client: *sdk.SDK,

    fn make(seed: bool) Store {
        const testopts = h.jo(&.{.{ "entity", h.jo(&.{.{ "doc", h.jo(&.{.{ "d1", h.jo(&.{.{ "title", h.vstr("one") }}) }}) }}) }});
        if (seed) h.setp(testopts, "binary", h.jo(&.{.{ "doc", h.jo(&.{.{ "d1", h.jo(&.{.{ "file", h.jo(&.{
            .{ "data", h.vstr("0123456789") },
            .{ "type", h.vstr("text/plain") },
        }) }}) }}) }}));
        return .{ .client = sdk.test_sdk(testopts, vnull()) };
    }

    fn call(self: Store, op: []const u8, way: []const u8, id: ?[]const u8, pairs: []const [2][]const u8, body: Value) !Answer {
        const utility = self.client.get_utility();
        const explain = h.omap();
        const ctx = utility.make_context(sdk.CtxSpec{
            .opname = op,
            .ctrl = h.jo(&.{.{ "explain", explain }}),
            .point = docPoint(way),
        }, self.client.get_root_ctx());
        ctx.op = sdk.Operation.make(h.jo(&.{
            .{ "entity", h.vstr("doc") },
            .{ "name", h.vstr(op) },
            .{ "input", h.vstr(if (std.mem.eql(u8, op, "load")) "match" else "data") },
        }));
        if (id) |i| {
            ctx.reqmatch = h.jo(&.{.{ "id", h.vstr(i) }});
            if (!std.mem.eql(u8, op, "load")) ctx.reqdata = h.jo(&.{.{ "id", h.vstr(i) }});
        } else {
            ctx.reqdata = h.jo(&.{.{ "title", h.vstr("made") }});
        }
        const headers = h.omap();
        for (pairs) |p| h.setp(headers, p[0], h.vstr(p[1]));
        const fetchdef = h.jo(&.{.{ "headers", headers }});
        if (!h.is_noval(body)) h.setp(fetchdef, "body", body);
        const out = try utility.fetch(ctx, "http://mock/doc", fetchdef);
        var bytes: std.ArrayList(u8) = .empty;
        const stream = h.getp(out, "stream");
        if (stream == .function) {
            while (true) {
                const chunk = h.call_vfn(stream, vnull());
                if (chunk != .string or 0 == chunk.string.len) break;
                try bytes.appendSlice(h.A(), chunk.string);
            }
        }
        const text = h.jsonify_compact(out);
        const said = h.jsonify_compact(explain);
        try testing.expect(std.mem.indexOf(u8, text, "0123456789") == null);
        try testing.expect(std.mem.indexOf(u8, said, "0123456789") == null);
        const status = h.getp(out, "status");
        return .{
            .status = if (status == .integer) status.integer else @intFromFloat(status.float),
            .headers = h.getp(out, "headers"),
            .body = bytes.items,
            .record = h.call_json(h.getp(out, "json")),
        };
    }

    fn get(self: Store, pairs: []const [2][]const u8) !Answer {
        return self.call("load", "read", "d1", pairs, vnull());
    }

    fn put(self: Store, pairs: []const [2][]const u8, body: Value) !Answer {
        return self.call("update", "write", "d1", pairs, body);
    }
};

test "feature test: the store answers a slot as a server would" {
    const s = Store.make(true);
    const whole = try s.get(&.{});
    try testing.expectEqual(@as(i64, 200), whole.status);
    try testing.expectEqualStrings("0123456789", whole.body);
    try testing.expectEqualStrings("10", whole.header("content-length"));
    try testing.expectEqualStrings("bytes", whole.header("accept-ranges"));
    const etag = whole.header("etag");
    try testing.expectEqual(@as(usize, 34), etag.len);
    try testing.expect(std.mem.startsWith(u8, whole.header("repr-digest"), "sha-256=:"));

    const Row = struct { range: []const u8, status: i64, body: []const u8, cr: []const u8 };
    for ([_]Row{
        .{ .range = "bytes=2-4", .status = 206, .body = "234", .cr = "bytes 2-4/10" },
        .{ .range = "bytes=7-", .status = 206, .body = "789", .cr = "bytes 7-9/10" },
        .{ .range = "bytes=-3", .status = 206, .body = "789", .cr = "bytes 7-9/10" },
        .{ .range = "bytes=8-20", .status = 206, .body = "89", .cr = "bytes 8-9/10" },
        .{ .range = "bytes=-20", .status = 206, .body = "0123456789", .cr = "bytes 0-9/10" },
        .{ .range = "bytes=10-", .status = 416, .body = "", .cr = "bytes */10" },
        .{ .range = "bytes=-0", .status = 416, .body = "", .cr = "bytes */10" },
        .{ .range = "bytes=4-2", .status = 200, .body = "0123456789", .cr = "" },
        .{ .range = "bytes=0-1,4-5", .status = 200, .body = "0123456789", .cr = "" },
    }) |row| {
        const a = try s.get(&.{.{ "range", row.range }});
        try testing.expectEqual(row.status, a.status);
        try testing.expectEqualStrings(row.body, a.body);
        try testing.expectEqualStrings(row.cr, a.header("content-range"));
    }
    try testing.expectEqualStrings("3", (try s.get(&.{.{ "range", "bytes=2-4" }})).header("content-length"));

    const weak = try std.fmt.allocPrint(h.A(), "\"other\", W/{s}", .{etag});
    try testing.expectEqual(@as(i64, 304), (try s.get(&.{.{ "if-none-match", etag }})).status);
    try testing.expectEqual(@as(i64, 304), (try s.get(&.{.{ "if-none-match", weak }})).status);
    try testing.expectEqual(@as(i64, 200), (try s.get(&.{.{ "if-none-match", "\"other\"" }})).status);
    try testing.expectEqual(@as(i64, 412), (try s.get(&.{.{ "if-match", "\"other\"" }})).status);
    try testing.expectEqual(@as(i64, 200), (try s.get(&.{.{ "if-match", etag }})).status);
    const weak_match = try std.fmt.allocPrint(h.A(), "W/{s}", .{etag});
    try testing.expectEqual(@as(i64, 412), (try s.get(&.{.{ "if-match", weak_match }})).status);
    const nm = try s.get(&.{.{ "if-none-match", etag }});
    try testing.expectEqualStrings(etag, nm.header("etag"));
    try testing.expectEqual(@as(i64, 200), (try s.get(&.{ .{ "range", "bytes=0-0" }, .{ "if-range", "\"other\"" } })).status);
    try testing.expectEqual(@as(i64, 206), (try s.get(&.{ .{ "range", "bytes=0-0" }, .{ "if-range", etag } })).status);
}

const ChunkBody = struct {
    parts: []const []const u8,
    at: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *ChunkBody = @ptrCast(@alignCast(p));
        if (self.parts.len <= self.at) return h.vstr("");
        self.at += 1;
        return h.vstr(self.parts[self.at - 1]);
    }
};

fn chunkBody(parts: []const []const u8) Value {
    const c = h.A().create(ChunkBody) catch unreachable;
    c.* = .{ .parts = parts };
    return h.callable(@ptrCast(c), ChunkBody.call);
}

test "feature test: the store takes a write under its conditions" {
    const s = Store.make(true);
    const etag = (try s.get(&.{})).header("etag");
    try testing.expectEqual(@as(i64, 412), (try s.put(&.{.{ "if-match", "\"other\"" }}, h.vstr("x"))).status);
    try testing.expectEqual(@as(i64, 412), (try s.put(&.{.{ "if-none-match", "*" }}, h.vstr("x"))).status);
    try testing.expectEqual(@as(i64, 400), (try s.put(&.{.{ "repr-digest", "sha-256=:AAAA:" }}, h.vstr("x"))).status);

    const put = try s.put(&.{ .{ "content-type", "image/png" }, .{ "if-match", etag } }, h.vstr("\x00\xff\x01"));
    try testing.expectEqual(@as(i64, 200), put.status);
    try testing.expectEqualStrings("d1", h.get_str(put.record, "id") orelse "");
    try testing.expectEqualStrings("one", h.get_str(put.record, "title") orelse "");
    const got = try s.get(&.{});
    try testing.expectEqualStrings("\x00\xff\x01", got.body);
    try testing.expectEqualStrings("image/png", got.header("content-type"));
    try testing.expect(!std.mem.eql(u8, etag, got.header("etag")));

    var sum: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &sum, .{});
    var b64: [44]u8 = undefined;
    const digest = try std.fmt.allocPrint(h.A(), "sha-256=:{s}:", .{std.base64.standard.Encoder.encode(&b64, &sum)});
    try testing.expectEqual(@as(i64, 200), (try s.put(&.{.{ "repr-digest", digest }}, chunkBody(&.{ "a", "bc" }))).status);
    try testing.expectEqualStrings("abc", (try s.get(&.{})).body);
}

test "feature test: the store misses, and fills slots from multipart" {
    const s = Store.make(false);
    try testing.expectEqual(@as(i64, 404), (try s.get(&.{})).status);
    try testing.expectEqual(@as(i64, 404), (try s.get(&.{.{ "if-match", "*" }})).status);
    try testing.expectEqual(@as(i64, 404), (try s.call("update", "write", "nope", &.{}, h.vstr("x"))).status);

    const body = "--BOUNDARYx1\r\nContent-Disposition: form-data; name=\"file\"; filename=\"f.png\"\r\nContent-Type: image/png\r\n\r\n\x00PART\r\n" ++
        "--BOUNDARYx1\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nT\r\n--BOUNDARYx1--\r\n";
    const made = try s.call("create", "parts", null, &.{.{ "content-type", "multipart/form-data; boundary=BOUNDARYx1" }}, h.vstr(body));
    try testing.expectEqual(@as(i64, 200), made.status);
    const id = h.get_str(made.record, "id") orelse return error.NoRecord;
    const got = try s.call("load", "read", id, &.{}, vnull());
    try testing.expectEqualStrings("\x00PART", got.body);
    try testing.expectEqualStrings("image/png", got.header("content-type"));

    const view = h.call_vfn(h.getp(s.client.get_utility().custom, "testSlots"), vnull());
    const one = h.getp(h.getp(h.getp(view, "doc"), id), "file");
    try testing.expectEqual(@as(usize, 3), one.object.count());
    try testing.expect(h.getp(one, "etag") == .string and h.getp(one, "type") == .string and h.getp(one, "size") != .null);
}

test "feature test: a record created where nothing was seeded is kept" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const Call = struct {
        fn run(u: *sdk.Utility, c: *sdk.SDK, op: []const u8, data: Value, mtch: Value) !Value {
            const ctx = u.make_context(sdk.CtxSpec{ .opname = op, .point = h.omap() }, c.get_root_ctx());
            ctx.op = sdk.Operation.make(h.jo(&.{
                .{ "entity", h.vstr("fresh") },
                .{ "name", h.vstr(op) },
                .{ "input", h.vstr(if (std.mem.eql(u8, op, "create")) "data" else "match") },
            }));
            ctx.reqdata = data;
            ctx.reqmatch = mtch;
            return u.fetch(ctx, "http://mock/fresh", h.omap());
        }
    };
    const made = try Call.run(utility, client, "create", h.jo(&.{.{ "title", h.vstr("kept") }}), h.omap());
    const id = h.get_str(h.call_json(h.getp(made, "json")), "id") orelse return error.NoId;
    const found = try Call.run(utility, client, "load", h.omap(), h.jo(&.{.{ "id", h.vstr(id) }}));
    try testing.expect(h.veq(h.getp(found, "status"), h.vnum(200)));
}

// =====================================================================
// file transfers: retry, metrics, audit, validate
// =====================================================================

// A body as the transport reads it: the next chunk per call, opened afresh
// by each reopen.
const Opens = struct {
    n: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Opens = @ptrCast(@alignCast(p));
        self.n += 1;
        return chunkBody(&.{ "stream", "ed" });
    }
};

// A server that reads each streamed body whole, answering by the list given.
const Reading = struct {
    statuses: []const i64,
    bodies: std.ArrayList([]const u8) = .empty,

    fn call(p: *anyopaque, _: *sdk.Context, _: []const u8, fetchdef: Value) fh.E!Value {
        const self: *Reading = @ptrCast(@alignCast(p));
        var body: std.ArrayList(u8) = .empty;
        const b = h.getp(fetchdef, "body");
        if (b == .function) {
            while (true) {
                const chunk = h.call_vfn(b, vnull());
                if (chunk != .string or 0 == chunk.string.len) break;
                body.appendSlice(h.A(), chunk.string) catch {};
            }
        }
        self.bodies.append(h.A(), body.items) catch {};
        const n = self.bodies.items.len;
        const status = if (n <= self.statuses.len) self.statuses[n - 1] else 200;
        return fh.fh_response(status, h.jo(&.{.{ "ok", h.vbool(true) }}), vnull());
    }

    fn make(statuses: []const i64) *Reading {
        const r = h.A().create(Reading) catch unreachable;
        r.* = .{ .statuses = statuses };
        return r;
    }

    fn fetcher(self: *Reading) fh.Fetcher {
        return .{ .ctx = @ptrCast(self), .call = call };
    }
};

fn retryHarness(server: *Reading) *fh.FhHarness {
    return fh.fh_make(server.fetcher(), &.{.{ .feat = sdk.RetryFeature.make(), .options = h.jo(&.{
        .{ "retries", h.vnum(3) },
        .{ "minDelay", h.vnum(0) },
        .{ "jitter", h.vbool(false) },
    }) }});
}

test "feature retry: a stream is sent again only from its reopen" {
    if (!fh.fh_present(&.{"retry"})) return;
    // D1: a reopen, PUT, 503, 503, 200.
    {
        const server = Reading.make(&.{ 503, 503, 200 });
        const opens = h.A().create(Opens) catch unreachable;
        opens.* = .{};
        const res = retryHarness(server).op(.{ .op = "update", .method = "PUT", .body = chunkBody(&.{ "stream", "ed" }), .reopen = h.callable(@ptrCast(opens), Opens.call) });
        try testing.expect(res.ok);
        try testing.expectEqual(@as(usize, 2), opens.n);
        try testing.expectEqual(@as(usize, 3), server.bodies.items.len);
        for (server.bodies.items) |b| try testing.expectEqualStrings("streamed", b);
    }
    // D2: no reopen, PUT, 503.
    {
        const server = Reading.make(&.{503});
        const res = retryHarness(server).op(.{ .op = "update", .method = "PUT", .body = chunkBody(&.{"x"}) });
        const e = res.err orelse return error.NotRefused;
        try testing.expectEqualStrings("binary_source_spent", e.code);
        try testing.expect(std.mem.indexOf(u8, e.msg, "status 503") != null and std.mem.indexOf(u8, e.msg, "cannot be sent again") != null);
        try testing.expect(h.veq(h.getp(e.cause, "status"), h.vnum(503)));
        try testing.expectEqual(@as(usize, 1), server.bodies.items.len);
    }
    // D3: POST is not repeated.
    {
        const server = Reading.make(&.{ 503, 200 });
        const opens = h.A().create(Opens) catch unreachable;
        opens.* = .{};
        const res = retryHarness(server).op(.{ .op = "create", .method = "POST", .body = chunkBody(&.{"x"}), .reopen = h.callable(@ptrCast(opens), Opens.call) });
        try testing.expect(!res.ok);
        try testing.expectEqual(@as(i64, 503), res.result.?.status);
        try testing.expectEqual(@as(usize, 1), server.bodies.items.len);
    }
    // D4: unless the idempotency key names it.
    {
        const server = Reading.make(&.{ 503, 200 });
        const opens = h.A().create(Opens) catch unreachable;
        opens.* = .{};
        const res = retryHarness(server).op(.{ .op = "create", .method = "POST", .body = chunkBody(&.{"x"}), .reopen = h.callable(@ptrCast(opens), Opens.call), .headers = h.jo(&.{.{ "Idempotency-Key", h.vstr("k1") }}) });
        try testing.expect(res.ok);
        try testing.expectEqual(@as(usize, 2), server.bodies.items.len);
    }
    // D5: bytes keep today's retry.
    {
        const server = Reading.make(&.{ 503, 503, 200 });
        const res = retryHarness(server).op(.{ .op = "create", .method = "POST", .body = h.vstr("bytes") });
        try testing.expect(res.ok);
        try testing.expectEqual(@as(usize, 3), server.bodies.items.len);
    }
}

test "feature retry: an empty idempotency header option reads as the default" {
    if (!fh.fh_present(&.{"retry"})) return;
    const opts = h.omap();
    sdk.option.place(opts, sdk.option.feature_path("idempotency", "header"), h.vstr(""));
    const server = Reading.make(&.{ 503, 200 });
    const opens = h.A().create(Opens) catch unreachable;
    opens.* = .{};
    const harness = fh.fh_make_with(server.fetcher(), &.{.{ .feat = sdk.RetryFeature.make(), .options = h.jo(&.{
        .{ "retries", h.vnum(3) },
        .{ "minDelay", h.vnum(0) },
        .{ "jitter", h.vbool(false) },
    }) }}, opts);
    const res = harness.op(.{ .op = "create", .method = "POST", .body = chunkBody(&.{"x"}), .reopen = h.callable(@ptrCast(opens), Opens.call), .headers = h.jo(&.{.{ "Idempotency-Key", h.vstr("k1") }}) });
    try testing.expect(res.ok);
    try testing.expectEqual(@as(usize, 2), server.bodies.items.len);
}

// D6: a body that fails inside is not requested again: its read comes
// after the fetch, which answered 200.
const HalfServer = struct {
    n: usize = 0,

    fn half(_: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        return h.vnull();
    }

    fn call(p: *anyopaque, _: *sdk.Context, _: []const u8, _: Value) fh.E!Value {
        const self: *HalfServer = @ptrCast(@alignCast(p));
        self.n += 1;
        const out = fh.fh_response(200, vnull(), vnull());
        h.setp(out, "stream", h.callable(@ptrCast(self), half));
        return out;
    }
};

test "feature retry: never asks again for a body that fails inside" {
    if (!fh.fh_present(&.{"retry"})) return;
    const server = h.A().create(HalfServer) catch unreachable;
    server.* = .{};
    const hh = fh.fh_make(.{ .ctx = @ptrCast(server), .call = HalfServer.call }, &.{.{ .feat = sdk.RetryFeature.make(), .options = h.jo(&.{.{ "minDelay", h.vnum(0) }}) }});
    const res = hh.op(.{ .op = "load", .ctrl = h.jo(&.{.{ "transfer", h.jo(&.{ .{ "slot", h.vstr("audio") }, .{ "direction", h.vstr("read") } }) }}) });
    try testing.expect(res.ok);
    try testing.expectEqual(@as(usize, 1), server.n);
    try testing.expect(h.call_vfn(res.ctx.response.?.stream, vnull()) != .string);
}

const Mover = struct {
    fn call(_: *anyopaque, ctx: *sdk.Context, _: []const u8, _: Value) fh.E!Value {
        if (ctx.transfer()) |t| {
            if (std.mem.eql(u8, t.direction, "read") and std.mem.eql(u8, t.slot, "first")) {
                t.attempt = 1;
                t.count = 5;
            } else if (std.mem.eql(u8, t.direction, "read")) {
                t.bytes = "abc";
            }
        }
        return fh.fh_response(200, h.jo(&.{.{ "id", h.vstr("p1") }}), vnull());
    }
};

var mover_anchor: u8 = 0;

test "feature metrics and audit: the bytes a transfer moved" {
    if (!fh.fh_present(&.{ "metrics", "audit" })) return;
    const mf_feat = sdk.MetricsFeature.make();
    const mf: *sdk.MetricsFeature = @ptrCast(@alignCast(mf_feat.ptr));
    const af_feat = sdk.AuditFeature.make();
    const af: *sdk.AuditFeature = @ptrCast(@alignCast(af_feat.ptr));
    const hh = fh.fh_make(.{ .ctx = @ptrCast(&mover_anchor), .call = Mover.call }, &.{
        .{ .feat = mf_feat, .options = vnull() },
        .{ .feat = af_feat, .options = vnull() },
    });
    const transfer = struct {
        fn of(slot: []const u8, way: []const u8) Value {
            return h.jo(&.{.{ "transfer", h.jo(&.{ .{ "slot", h.vstr(slot) }, .{ "direction", h.vstr(way) } }) }});
        }
    }.of;
    _ = hh.op(.{ .entity = "episode", .op = "load", .ctrl = transfer("first", "read") });
    _ = hh.op(.{ .entity = "episode", .op = "load", .ctrl = transfer("audio", "read") });
    _ = hh.op(.{ .entity = "episode", .op = "update", .ctrl = transfer("audio", "write"), .body = h.vstr("wxyz") });
    _ = hh.op(.{ .entity = "episode", .op = "list" });

    const total = mf.total.bytes orelse return error.NoBytes;
    try testing.expectEqual(@as(u64, 8), total.read);
    try testing.expectEqual(@as(u64, 4), total.written);
    const load = (mf.ops.get("episode.load") orelse return error.NoBucket).bytes orelse return error.NoBytes;
    try testing.expectEqual(@as(u64, 8), load.read);
    try testing.expectEqual(@as(u64, 0), load.written);
    try testing.expect((mf.ops.get("episode.list") orelse return error.NoBucket).bytes == null);

    const recs = af.records.items;
    try testing.expectEqual(@as(usize, 4), recs.len);
    try testing.expectEqualStrings("first", h.get_str(recs[0], "slot") orelse "");
    try testing.expect(h.veq(h.getp(recs[0], "bytes"), h.vnum(5)));
    try testing.expect(h.veq(h.getp(recs[1], "bytes"), h.vnum(3)));
    try testing.expect(h.veq(h.getp(recs[2], "bytes"), h.vnum(4)));
    try testing.expect(h.getp(recs[3], "slot") == .null and h.getp(recs[3], "bytes") == .null);
}

test "feature validate: a binary field is checked as file content" {
    if (!@hasDecl(sdk, "ValidateFeature")) return;
    const client = sdk.test_sdk(vnull(), vnull());
    const Check = struct {
        fn run(c: *sdk.SDK, lifted: ?[]const sdk.binary.Lifted, strict: bool) !struct { errs: ?[]const u8, payload: Value } {
            const ctx = c.get_utility().make_context(sdk.CtxSpec{}, c.get_root_ctx());
            ctx.sources = lifted;
            const spec = h.jo(&.{ .{ "title", h.vstr("`$STRING`") }, .{ "audio", h.vstr("`$STRING`") } });
            if (!strict) h.setp(spec, "`$OPEN`", h.vbool(true));
            const payload = h.jo(&.{.{ "title", h.vstr("t") }});
            const got = sdk.ValidateFeature.lifted(ctx, spec, payload);
            const res = try sdk.vs.validate(h.A(), payload, got.spec);
            const errs = if (got.errs) |c2| (if (res.err) |e| try std.fmt.allocPrint(h.A(), "{s} | {s}", .{ c2, e }) else c2) else res.err;
            return .{ .errs = errs, .payload = payload };
        }
    };
    const src = sdk.binary.Lifted{ .name = "audio", .source = sdk.BinarySource.bytes("\x00secret-bytes", null, null) };
    for ([_]bool{ false, true }) |strict| {
        const got = try Check.run(client, &.{src}, strict);
        try testing.expect(got.errs == null);
        try testing.expect(std.mem.indexOf(u8, h.jsonify_compact(got.payload), "secret-bytes") == null);
    }
    const two = try Check.run(client, &.{ src, .{ .name = "audio", .data = h.vstr("text") } }, false);
    try testing.expect(two.errs == null);
    const seven = try Check.run(client, &.{.{ .name = "audio", .data = h.vnum(7) }}, false);
    try testing.expect(std.mem.indexOf(u8, seven.errs orelse "", "audio to be file content") != null);
    const none = try Check.run(client, null, false);
    try testing.expect(std.mem.indexOf(u8, none.errs orelse "", "audio") != null);
}

test "feature validate: an action is held to what its own route takes" {
    if (!@hasDecl(sdk, "ValidateFeature")) return;
    const feat = sdk.ValidateFeature.make();
    const hh = fh.fh_make(null, &.{.{ .feat = feat, .options = vnull() }});
    const vf: *sdk.ValidateFeature = @ptrCast(@alignCast(feat.ptr));
    vf.spec = h.jo(&.{.{ "episode", h.jo(&.{
        .{ "op", h.jo(&.{.{ "create", h.jo(&.{ .{ "`$OPEN`", h.vbool(true) }, .{ "title", h.vstr("`$STRING`") } }) }}) },
        .{ "action", h.jo(&.{.{ "create", h.jo(&.{.{ "publish", h.jo(&.{
            .{ "title", h.vstr("`$ANY`") }, .{ "shelf", h.vstr("`$STRING`") },
        }) }}) }}) },
    }) }});
    const cases = [_][3][]const u8{
        .{ "publish", "shelf", "" },     .{ "publish", "title", "field shelf" },
        .{ "", "shelf", "field title" }, .{ "copy", "title", "" },
    };
    for (cases) |c| {
        const ctx = hh.utility.make_context(sdk.CtxSpec{ .opname = "create" }, hh.rootctx);
        ctx.op = sdk.Operation.make(h.jo(&.{ .{ "entity", h.vstr("episode") }, .{ "name", h.vstr("create") }, .{ "input", h.vstr("data") } }));
        if (c[0].len != 0) ctx.point = h.jo(&.{.{ "select", h.jo(&.{.{ "$action", h.vstr(c[0]) }}) }});
        ctx.reqdata = h.jo(&.{.{ c[1], h.vstr("a") }});
        hh.utility.feature_hook(ctx, "PreSpec");
        const said: []const u8 = if (ctx.out_get("spec")) |ov| switch (ov) {
            .err => |e| e.msg,
            else => "",
        } else "";
        try testing.expectEqual(c[2].len == 0, said.len == 0);
        try testing.expect(std.mem.indexOf(u8, said, c[2]) != null);
    }
}

test "feature lift: a source in a field that is not binary is refused" {
    const client = sdk.test_sdk(vnull(), vnull());
    const ctx = client.get_utility().make_context(sdk.CtxSpec{ .point = docPoint("parts") }, client.get_root_ctx());
    ctx.passed = &.{.{ .name = "title", .source = sdk.BinarySource.bytes("x", null, null) }};
    sdk.binary.lift_sources(ctx) catch {
        try testing.expectEqualStrings("binary_source_refused", ctx.pending_err.?.code);
        return;
    };
    return error.NotRefused;
}

// --- the origins of the API ----------------------------------------------------

// A transport that prices itself, and marks each call as bare or the API's.
const Marked = struct {
    sent: std.ArrayList([]const u8) = .empty,

    fn call(ptr: *anyopaque, ctx: *sdk.Context, _: []const u8, def: Value) fh.E!Value {
        const self: *Marked = @ptrCast(@alignCast(ptr));
        self.sent.append(h.A(), if (sdk.origin.is_bare(def)) "bare" else "api") catch {};
        return sim.priced(0, ctx, def);
    }
};

test "feature cost, ratelimit and cache leave a bare request out of what they count" {
    if (!fh.fh_present(&.{ "cost", "ratelimit", "cache" })) return;
    const costed = sdk.CostFeature.make();
    const limited = sdk.RatelimitFeature.make();
    const cached = sdk.CacheFeature.make();
    const cost = @as(*sdk.CostFeature, @ptrCast(@alignCast(costed.ptr))).track;
    const rate = @as(*sdk.RatelimitFeature, @ptrCast(@alignCast(limited.ptr))).track;
    const cache = @as(*sdk.CacheFeature, @ptrCast(@alignCast(cached.ptr))).track;
    var marked: Marked = .{};
    const stack = sim.Stack.new(sim.World.new(), .{
        .features = &.{
            .{ .feat = costed, .options = h.jo(&.{.{ "header", h.vstr("x-cost") }}) },
            .{ .feat = limited, .options = h.jo(&.{ .{ "rate", h.vnum(100) }, .{ "burst", h.vnum(3) } }) },
            .{ .feat = cached, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) },
        },
        .transport = .{ .ctx = @ptrCast(&marked), .call = Marked.call },
    });
    for (0..2) |_| {
        const given = h.jo(&.{.{ "method", h.vstr("GET") }});
        try testing.expectEqual(200, stack.bare(stack.ctx(vnull()), sim.DECLARED ++ "/file", given).status());
    }
    try testing.expectEqualStrings("bare bare", try std.mem.join(h.A(), " ", marked.sent.items));
    try testing.expectEqual(0, cost.total.attempts);
    try testing.expect(cost.last == .null);
    try testing.expectEqual(3, rate.tokens);
    try testing.expectEqual(0, cache.miss + cache.hit);
    for (0..2) |_| {
        try testing.expectEqual(200, stack.get(stack.ctx(vnull()), sim.API ++ "/ok").status());
    }
    try testing.expectEqualStrings("bare bare api", try std.mem.join(h.A(), " ", marked.sent.items));
    try testing.expectEqual(1, cost.total.attempts);
    try testing.expectEqualStrings("header", h.get_str(cost.last, "source") orelse "");
    try testing.expect(rate.tokens < 3);
    try testing.expectEqual(1, cache.miss);
    try testing.expectEqual(1, cache.hit);
}

fn pricing() fh.FeatSpec {
    return .{ .feat = sdk.CostFeature.make(), .options = h.jo(&.{ .{ "header", h.vstr("x-cost") }, .{ "unit", h.vnum(1) } }) };
}

fn pricedBy(cost: fh.FeatSpec) []const u8 {
    const cf: *sdk.CostFeature = @ptrCast(@alignCast(cost.feat.ptr));
    return h.get_str(cf.track.last, "source") orelse "";
}

test "feature cost: reads a price only from an answer on the API's origins" {
    if (!fh.fh_present(&.{"cost"})) return;
    const Hop = struct { url: []const u8, point: Value, source: []const u8 };
    for ([_]Hop{
        .{ .url = sim.API ++ "/up", .point = sim.declaring(sim.DECLARED), .source = "header" },
        .{ .url = sim.API ++ "/up-other", .point = sim.declaring(sim.DECLARED), .source = "unit" },
        .{ .url = sim.API ++ "/up", .point = h.omap(), .source = "unit" },
    }) |hop| {
        const cost = pricing();
        const stack = sim.Stack.new(sim.World.new(), .{ .features = &.{cost} });
        try testing.expectEqual(200, stack.get(stack.filed(hop.point), hop.url).status());
        try testing.expectEqualStrings(hop.source, pricedBy(cost));
    }
}

test "feature cost: reads a price from an answer that names no origin" {
    if (!fh.fh_present(&.{"cost"})) return;
    for ([_][]const u8{ "", sim.API }) |base| {
        const cost = pricing();
        const stack = sim.Stack.new(sim.World.new(), .{
            .features = &.{cost},
            .transport = fh.Recorder.new(sim.priced).fetcher(),
            .options = h.jo(&.{.{ "base", h.vstr(base) }}),
        });
        try testing.expectEqual(200, stack.get(stack.ctx(vnull()), "/planet/p01").status());
        try testing.expectEqualStrings("header", pricedBy(cost));
    }
}

test "feature cost: behind the cache it reads no price from another origin's answer" {
    if (!fh.fh_present(&.{ "cache", "cost" })) return;
    const cached = sdk.CacheFeature.make();
    const cost = pricing();
    const stack = sim.Stack.new(sim.World.new(), .{ .features = &.{
        .{ .feat = cached, .options = h.jo(&.{.{ "ttl", h.vnum(10000) }}) },
        cost,
    } });
    for ([_][]const u8{ "stored", "replayed" }) |round| {
        errdefer std.debug.print("in {s}\n", .{round});
        const answer = stack.get(stack.filed(sim.declaring(sim.DECLARED)), sim.API ++ "/up-other");
        try testing.expectEqual(200, answer.status());
        try testing.expectEqualStrings(sim.OTHERHOST ++ "/landed", h.get_str(answer.value, "url") orelse "");
        try testing.expectEqualStrings("unit", pricedBy(cost));
    }
    const track = @as(*sdk.CacheFeature, @ptrCast(@alignCast(cached.ptr))).track;
    try testing.expectEqual(1, track.miss);
    try testing.expectEqual(1, track.hit);
}
