// Automatic retry of transient failures with exponential backoff and jitter
// (mirrors go feature/retry_feature.go / rust feature/retry.rs). Wraps the
// active transport so a single operation call may make several attempts. A
// failure is retryable when the transport errors, or responds with a status
// in `statuses` (default 408,425,429,500,502,503,504). A 429/503 with a
// Retry-After header overrides the computed backoff. `sleep` is injectable.

const std = @import("std");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");
const transfer = @import("../core/transfer.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const Fetcher = types.Fetcher;

pub const RetryTrack = struct {
    attempts: i64 = 0,
    retries: Value,
};

pub const RetryFeature = struct {
    name: []const u8 = "retry",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },
    track: *RetryTrack,

    pub fn make() Feature {
        const self = h.A().create(RetryFeature) catch unreachable;
        const track = h.A().create(RetryTrack) catch unreachable;
        track.* = .{ .retries = h.olist() };
        self.* = .{ .track = track };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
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
        self.options = options;
        self.active = sup.fopt_bool(options, "active", false);
        if (!self.active) return;

        const util = ctx.util();
        const w = h.A().create(WrapCtx) catch unreachable;
        w.* = .{ .inner = util.fetcher, .options = options, .track = self.track };
        util.fetcher = .{ .ctx = @ptrCast(w), .call = wrapCall };
    }
    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        _ = p;
        _ = name;
        _ = ctx;
    }

    fn self_of(p: *anyopaque) *RetryFeature {
        return @ptrCast(@alignCast(p));
    }

    const vtable = Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

const WrapCtx = struct {
    inner: Fetcher,
    options: Value,
    track: *RetryTrack,
};

fn wrapCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    const w: *WrapCtx = @ptrCast(@alignCast(p));
    return with_retry(w.track, w.options, ctx, url, fetchdef, w.inner);
}

fn with_retry(track: *RetryTrack, options: Value, ctx: *Context, url: []const u8, fetchdef: Value, inner: Fetcher) err.E!Value {
    const max = sup.fopt_int(options, "retries", 2);
    const min_delay = sup.fopt_int(options, "minDelay", 50);
    const max_delay = sup.fopt_int(options, "maxDelay", 2000);
    const factor = sup.fopt_num(options, "factor", 2.0);

    // A stream body is sent again only from its reopen, and only where the
    // method may be repeated; nothing buffers it to make it so.
    const streamed = h.getp(fetchdef, "body") == .function;
    const reopen = h.getp(fetchdef, "reopen");
    var def = fetchdef;

    var attempt: i64 = 0;
    while (true) {
        if (inner.invoke(ctx, url, def)) |res| {
            if (sup.fcancelled(fetchdef) or !retryable_ok(options, res) or attempt >= max) return res;
            if (streamed and !transfer.idempotent(ctx, fetchdef)) return res;
            if (streamed and reopen != .function) {
                const status = sup.fres_status(res) orelse -1;
                transfer.cancelBody(res);
                return ctx.fail_err(spent(std.fmt.allocPrint(h.A(), "status {d}", .{status}) catch "", h.jo(&.{.{ "status", h.vnum(status) }})));
            }
            const wait = backoff(options, res, attempt, min_delay, max_delay, factor);
            track_attempt_ok(track, options, attempt + 1, res, wait);
            transfer.cancelBody(res);
            if (sup.fwait(options, fetchdef, wait)) return ctx.fail("request_aborted", "request aborted");
            attempt += 1;
        } else |e| {
            if (sup.fcancelled(fetchdef) or refused(ctx.pending_err) or attempt >= max) return e;
            if (streamed and !transfer.idempotent(ctx, fetchdef)) return e;
            if (streamed and reopen != .function) {
                const failed = ctx.pending_err;
                const cause = if (failed) |f| h.jo(&.{ .{ "code", h.vstr(f.code) }, .{ "message", h.vstr(f.msg) } }) else h.vnull();
                return ctx.fail_err(spent(if (failed) |f| f.msg else "", cause));
            }
            const wait = backoff(options, null, attempt, min_delay, max_delay, factor);
            track_attempt_err(ctx, track, options, attempt + 1, ctx.pending_err, wait);
            if (sup.fwait(options, fetchdef, wait)) return ctx.fail("request_aborted", "request aborted");
            attempt += 1;
        }
        if (streamed) {
            def = h.clone(fetchdef);
            h.setp(def, "body", h.call_vfn(reopen, h.vnull()));
        }
    }
}

fn spent(failed: []const u8, cause: Value) *err.ProjectNameError {
    const e = err.ProjectNameError.make("binary_source_spent", std.fmt.allocPrint(h.A(), "The request failed ({s}) and is not retried: its body is a stream, which cannot be sent again.", .{failed}) catch "");
    e.cause = cause;
    return e;
}

// The SDK's own refusals: another attempt would be refused the same way.
const REFUSED = [_][]const u8{
    "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
    "fetch_getonly_block",     "fetch_invalid",         "fetch_mode_block",
    "fetch_no_client",         "fetch_test_block",      "hmac_body",
    "hmac_credential",         "hmac_secret",           "request_aborted",
};

fn refused(failed: ?*err.ProjectNameError) bool {
    const own = failed orelse return false;
    for (REFUSED) |code| {
        if (std.mem.eql(u8, code, own.code)) return true;
    }
    return false;
}

fn retryable_ok(options: Value, res: Value) bool {
    if (h.is_noval(res)) return true;
    const status = sup.fres_status(res) orelse return false;
    const statuses = sup.fopt_list(options, "statuses");
    if (statuses == .array) {
        for (statuses.array.data.items) |v| {
            switch (v) {
                .integer => |n| if (n == status) return true,
                .float => |f| if (@as(i64, @intFromFloat(f)) == status) return true,
                else => {},
            }
        }
        return false;
    }
    const defaults = [_]i64{ 408, 425, 429, 500, 502, 503, 504 };
    for (defaults) |d| {
        if (d == status) return true;
    }
    return false;
}

fn backoff(options: Value, res_opt: ?Value, attempt: i64, min_delay: i64, max_delay: i64, factor: f64) i64 {
    if (res_opt) |res| {
        if (retry_after(res)) |ra| return @min(ra, max_delay);
    }
    const base = @as(f64, @floatFromInt(min_delay)) * std.math.pow(f64, factor, @as(f64, @floatFromInt(attempt)));
    const jitter: i64 = if (sup.fopt_bool(options, "jitter", true) and min_delay > 0) h.rand_int(min_delay) else 0;
    const wait = @as(i64, @intFromFloat(base)) + jitter;
    return @min(wait, max_delay);
}

fn retry_after(res: Value) ?i64 {
    const v = sup.fres_header(res, "retry-after") orelse return null;
    return retry_after_ms(v, h.now_ms());
}

fn digits(s: []const u8) ?i64 {
    if (s.len == 0) return null;
    var n: i64 = 0;
    for (s) |c| {
        if (c < '0' or c > '9') return null;
        if (n < 1_000_000_000_000) n = n * 10 + @as(i64, c - '0');
    }
    return n;
}

// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else null.
pub fn retry_after_ms(value: []const u8, now: i64) ?i64 {
    const s = std.mem.trim(u8, value, " \t");
    if (digits(s)) |seconds| return seconds * 1000;
    if (s.len != 29 or !std.mem.eql(u8, s[3..5], ", ") or s[7] != ' ' or s[11] != ' ' or
        s[16] != ' ' or s[19] != ':' or s[22] != ':' or !std.mem.eql(u8, s[25..29], " GMT")) return null;
    const days = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };
    var known = false;
    for (days) |d| {
        if (std.mem.eql(u8, d, s[0..3])) known = true;
    }
    if (!known) return null;
    const mi = std.mem.indexOf(u8, "JanFebMarAprMayJunJulAugSepOctNovDec", s[8..11]) orelse return null;
    if (mi % 3 != 0) return null;
    const day = digits(s[5..7]) orelse return null;
    const year = digits(s[12..16]) orelse return null;
    const hour = digits(s[17..19]) orelse return null;
    const minute = digits(s[20..22]) orelse return null;
    const sec = digits(s[23..25]) orelse return null;
    if (day < 1 or day > 31 or hour > 23 or minute > 59 or sec > 60) return null;
    const m: i64 = @as(i64, @intCast(mi / 3)) + 1;
    const y = if (m <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const doy = @divTrunc(153 * @mod(m + 9, 12) + 2, 5) + day - 1;
    const doe = yoe * 365 + @divTrunc(yoe, 4) - @divTrunc(yoe, 100) + doy;
    const at = ((((era * 146097 + doe - 719468) * 24 + hour) * 60 + minute) * 60 + sec) * 1000;
    return if (at > now) at - now else 0;
}

fn track_attempt_ok(track: *RetryTrack, options: Value, attempt: i64, res: Value, wait: i64) void {
    const entry = h.omap();
    h.setp(entry, "attempt", h.vnum(attempt));
    h.setp(entry, "wait", h.vnum(wait));
    if (sup.fres_status(res)) |status| h.setp(entry, "status", h.vnum(status));
    track_retry(track, options, entry);
}

fn track_attempt_err(ctx: *Context, track: *RetryTrack, options: Value, attempt: i64, e: ?*err.ProjectNameError, wait: i64) void {
    const entry = h.omap();
    h.setp(entry, "attempt", h.vnum(attempt));
    h.setp(entry, "wait", h.vnum(wait));
    if (e) |pe| h.setp(entry, "error", h.vstr(ctx.util().clean_str(ctx, pe.msg)));
    track_retry(track, options, entry);
}

fn track_retry(track: *RetryTrack, options: Value, entry: Value) void {
    track.attempts += 1;
    const retries = track.retries.array;
    retries.append(entry) catch {};
    const max: usize = @intCast(@max(sup.fopt_int(options, "max", 1000), 0));
    while (retries.data.items.len > max) {
        _ = retries.orderedRemove(0);
    }
}
