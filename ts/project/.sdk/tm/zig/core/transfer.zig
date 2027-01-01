// What a file transfer is held to beyond a record request: connect and idle
// limits instead of a deadline, a retry that never replays a spent stream,
// and the count of bytes it moved. This target ships no transport: the
// limits wrap the supplied system.fetch, which decides redirects for itself.

const std = @import("std");
const h = @import("helpers.zig");
const errmod = @import("error.zig");
const ctxmod = @import("context.zig");
const control = @import("control.zig");
const option = @import("../utility/option.zig");
const origin_mod = @import("../utility/origin.zig");

const Value = h.Value;
const Context = ctxmod.Context;
const SdkError = errmod.ProjectNameError;
const Transfer = control.Transfer;

pub const TRANSFER_CONNECT: u64 = 10000;
pub const TRANSFER_IDLE: u64 = 30000;

const IDEMPOTENT = [_][]const u8{ "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE" };

pub const SAFE_MAX: u64 = 9007199254740991;
pub const ERROR_BODY_MAX: usize = 65536;
pub const REDIRECT_MAX: usize = 5;

// A numeric option: a whole number within a safe integer, at least `min`;
// anything else takes the default and never "no limit".
pub fn numericOption(v: Value, fallback: u64, min: u64) u64 {
    const n: ?u64 = switch (v) {
        .integer => |i| if (0 <= i and @as(u64, @intCast(i)) <= SAFE_MAX) @intCast(i) else null,
        .float => |f| if (std.math.isFinite(f) and @floor(f) == f and 0 <= f and f <= @as(f64, @floatFromInt(SAFE_MAX))) @intFromFloat(f) else null,
        else => null,
    };
    return if (n) |x| (if (min <= x) x else fallback) else fallback;
}

fn limit(v: Value, fallback: u64) u64 {
    return numericOption(v, fallback, 0);
}

pub fn header(headers: Value, name: []const u8) []const u8 {
    if (headers != .object) return "";
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) {
            return if (kv.value_ptr.* == .string) kv.value_ptr.*.string else h.scalar_str(kv.value_ptr.*);
        }
    }
    return "";
}

pub const HeaderInt = union(enum) { absent, value: u64, unfit };

// A numeric header, digits only: absent when missing or not all digits,
// unfit when it does not fit the integer.
pub fn headerInteger(headers: Value, name: []const u8) HeaderInt {
    const text = std.mem.trim(u8, header(headers, name), " \t");
    if (0 == text.len) return .absent;
    for (text) |c| {
        if (!std.ascii.isDigit(c)) return .absent;
    }
    return .{ .value = std.fmt.parseInt(u64, text, 10) catch return .unfit };
}

fn digits(text: []const u8) ?u64 {
    if (0 == text.len) return null;
    for (text) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    const n = std.fmt.parseInt(u64, text, 10) catch return null;
    return if (n <= SAFE_MAX) n else null;
}

pub const ContentRange = struct { first: u64, last: u64, total: ?u64 };

// `bytes <first>-<last>/<total or *>`, digits only and within a safe integer,
// first <= last < total; null for anything else.
pub fn contentRange(field: []const u8) ?ContentRange {
    const text = std.mem.trim(u8, field, " \t");
    if (!std.mem.startsWith(u8, text, "bytes ")) return null;
    const rest = text[6..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    const dash = std.mem.indexOfScalar(u8, rest[0..slash], '-') orelse return null;
    const first = digits(rest[0..dash]) orelse return null;
    const last = digits(rest[dash + 1 .. slash]) orelse return null;
    const tail = rest[slash + 1 ..];
    const total: ?u64 = if (std.mem.eql(u8, tail, "*")) null else (digits(tail) orelse return null);
    if (last < first) return null;
    if (total) |t| {
        if (t <= last) return null;
    }
    return .{ .first = first, .last = last, .total = total };
}

// A 206's range is the one asked for: `{ start, length }` from its start to
// its end, or the file's end; `{ last }` the file's last bytes, all of them.
// A range was validated before the request, so its end fits.
pub fn rangeAnswered(asked: ?control.ByteRange, answered: ?ContentRange) bool {
    const a = asked orelse return false;
    const cr = answered orelse return false;
    return switch (a) {
        .last => |n| if (cr.total) |t| cr.last == t - 1 and cr.first == t -| n else false,
        .span => |s| blk: {
            const end = s.start + s.length - 1;
            break :blk cr.first == s.start and cr.last == (if (cr.total) |t| @min(end, t - 1) else end);
        },
    };
}

// A failure while a body was read, as the SDK's own: one it already coded
// stands; anything else is a truncated transfer.
pub fn bodyFailure(found: ?*SdkError, count: u64, total: ?u64) *SdkError {
    if (found) |e| {
        if (std.mem.startsWith(u8, e.code, "binary_") or std.mem.eql(u8, e.code, "timeout") or
            std.mem.eql(u8, e.code, "request_aborted")) return e;
    }
    const of = if (total) |t| std.fmt.allocPrint(h.A(), " of {d}", .{t}) catch "" else "";
    return SdkError.make("binary_truncated", std.fmt.allocPrint(h.A(), "The transfer stopped after {d}{s} bytes.", .{ count, of }) catch "");
}

pub fn essence(media: []const u8) []const u8 {
    const semi = std.mem.indexOfScalar(u8, media, ';') orelse media.len;
    return std.ascii.allocLowerString(h.A(), std.mem.trim(u8, media[0..semi], " \t")) catch media;
}

// The codings an answer lists, '' where it lists none but identity.
pub fn contentCoding(headers: Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, header(headers, "content-encoding"), ',');
    while (it.next()) |raw| {
        const c = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, raw, " \t")) catch continue;
        if (0 == c.len or std.mem.eql(u8, c, "identity")) continue;
        if (0 < out.items.len) out.appendSlice(h.A(), ", ") catch {};
        out.appendSlice(h.A(), c) catch {};
    }
    return out.items;
}

// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
pub fn declaredType(point: Value, answered: []const u8) bool {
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

pub const Answered = union(enum) { ok: []const u8, err: *SdkError };

// What a file answer must be before a byte of it is taken: uncoded where
// `identity` holds, and of a type the operation declares. Its essence.
pub fn answeredFile(point: Value, headers: Value, identity: bool) Answered {
    const coding = contentCoding(headers);
    if (0 < coding.len and identity) {
        return .{ .err = SdkError.make("binary_type_unexpected", std.fmt.allocPrint(h.A(), "The server answered a file " ++
            "compressed (content-encoding {s}), which a file transfer never decodes.", .{coding}) catch "") };
    }
    const ty = essence(header(headers, "content-type"));
    if (!declaredType(point, ty)) {
        return .{ .err = SdkError.make("binary_type_unexpected", std.fmt.allocPrint(h.A(), "The server answered {s} where " ++
            "the operation declares {s}.", .{ if (0 == ty.len) "no media type" else ty, essence(h.get_str(h.getp(point, "response"), "media") orelse "") }) catch "") };
    }
    return .{ .ok = ty };
}

// A body's count against its declared length: past it as it arrives, short
// of it at the end.
pub fn lengthFailure(count: u64, length: ?u64, ended: bool) ?*SdkError {
    const len = length orelse return null;
    if (len < count) {
        return SdkError.make("binary_truncated", std.fmt.allocPrint(h.A(), "The server sent more than the {d} bytes it declared.", .{len}) catch "");
    }
    if (ended and count != len) {
        return SdkError.make("binary_truncated", std.fmt.allocPrint(h.A(), "The server sent {d} of the {d} bytes it declared.", .{ count, len }) catch "");
    }
    return null;
}

// A response's optional `cancel`: the supplied fetch lets go of the body it
// holds. Called on every refusal and abandonment; a fetch without one holds
// nothing the SDK can release.
pub fn cancelBody(response: Value) void {
    const c = h.getp(response, "cancel");
    if (c == .function) _ = h.call_vfn(c, h.vnull());
}

pub const Limits = struct { connect: u64, idle: u64, now: Value = .{ .null = {} } };

// Zero switches a limit off. `now` is a suite's injected clock.
pub fn limits(ctx: *Context) Limits {
    return .{
        .connect = limit(option.feature_option(ctx, "binary", "connect"), TRANSFER_CONNECT),
        .idle = limit(option.feature_option(ctx, "binary", "idle"), TRANSFER_IDLE),
        .now = option.feature_option(ctx, "binary", "now"),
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
    if (t.lapse) |e| {
        cancelBody(out);
        return h.jo(&.{.{ "__lapse__", h.vstr(e.msg) }});
    }
    if (!clock.moved and !clock.connectHeld()) {
        cancelBody(out);
        return h.jo(&.{.{ "__lapse__", h.vstr(t.lapse.?.msg) }});
    }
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
    const name = switch (option.feature_option(ctx, "idempotency", "header")) {
        .string => |s| if (0 < s.len) s else "idempotency-key",
        else => "idempotency-key",
    };
    const headers = h.getp(fetchdef, "headers");
    if (headers != .object) return false;
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) return true;
    }
    return false;
}

// The error of a request that failed and cannot go again, with its failure, an
// error or else the answer, as the cause.
pub fn bodySpent(res: Value, failed: ?*SdkError, again: []const u8) *SdkError {
    const status: i64 = if (h.getp(res, "status") == .null) -1 else h.to_int(h.getp(res, "status"));
    const what = if (failed) |f| f.msg else std.fmt.allocPrint(h.A(), "status {d}", .{status}) catch "";
    const e = SdkError.make("binary_source_spent", std.fmt.allocPrint(h.A(), "The request failed ({s}) and is not {s}: " ++
        "its body is a stream, which cannot be sent again.", .{ what, again }) catch "");
    e.cause = if (failed) |f| h.jo(&.{ .{ "code", h.vstr(f.code) }, .{ "message", h.vstr(f.msg) } }) else h.jo(&.{.{ "status", h.vnum(status) }});
    return e;
}

// The definition for another attempt: a body that streams is a fresh copy, null
// where its sources can be read only once.
pub fn resend(fetchdef: Value) ?Value {
    if (h.getp(fetchdef, "body") != .function) return fetchdef;
    const reopen = h.getp(fetchdef, "reopen");
    if (reopen != .function) return null;
    const def = h.clone(fetchdef);
    h.setp(def, "body", h.call_vfn(reopen, h.vnull()));
    return def;
}

pub const Moved = struct { slot: []const u8, direction: []const u8, bytes: ?u64 };

// The bytes a transfer moved, for a record of it; never the bytes themselves.
// A stream handed to its caller is read after the record: it has no count.
pub fn transferMoved(ctx: *Context) ?Moved {
    const t = ctx.transfer() orelse return null;
    if (t.streamed) return .{ .slot = t.slot, .direction = t.direction, .bytes = null };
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

// --- the hop rule, around whatever fetch is supplied --------------------------

const LOOPBACK = [_][]const u8{ "127.0.0.1", "[::1]", "localhost" };
const REDIRECT_STATUS = [_]i64{ 301, 302, 303, 307, 308 };
const FILE_REDIRECT = [_]i64{ 301, 302, 307, 308 };
const CREDENTIAL_HEADERS = [_][]const u8{ "authorization", "cookie", "proxy-authorization" };

// The scheme, the host as a URL writes it, and its port when named.
pub const Origin = struct { scheme: []const u8, hostname: []const u8, host: []const u8 };

pub fn originOf(url: []const u8) ?Origin {
    const sep = std.mem.indexOf(u8, url, "://") orelse return null;
    const scheme = std.ascii.allocLowerString(h.A(), url[0..sep]) catch return null;
    const rest = url[sep + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    var authority = rest[0..end];
    if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| authority = authority[at + 1 ..];
    authority = std.ascii.allocLowerString(h.A(), authority) catch return null;
    if (0 == authority.len) return null;
    const hostname = if (authority[0] == '[')
        authority[0 .. (std.mem.indexOfScalar(u8, authority, ']') orelse authority.len - 1) + 1]
    else
        authority[0 .. std.mem.indexOfScalar(u8, authority, ':') orelse authority.len];
    const default: ?[]const u8 = if (std.mem.eql(u8, scheme, "http")) ":80" else if (std.mem.eql(u8, scheme, "https")) ":443" else null;
    const host = if (default != null and std.mem.endsWith(u8, authority, default.?) and authority.len > hostname.len) hostname else authority;
    return .{ .scheme = scheme, .hostname = hostname, .host = host };
}

fn loopback(o: Origin) bool {
    for (LOOPBACK) |l| {
        if (std.mem.eql(u8, o.hostname, l)) return true;
    }
    return false;
}

pub fn crossOrigin(from: []const u8, to: []const u8) bool {
    const at = origin_mod.origin_of(from);
    return 0 == at.len or !std.mem.eql(u8, at, origin_mod.origin_of(to));
}

pub fn transferHosts(ctx: *Context) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const hosts = option.feature_option(ctx, "binary", "hosts");
    if (hosts == .array) {
        for (hosts.array.data.items) |v| {
            if (v != .string) continue;
            const t = std.ascii.allocLowerString(h.A(), std.mem.trim(u8, v.string, " \t")) catch continue;
            if (0 < t.len) out.append(h.A(), t) catch {};
        }
    }
    return out.items;
}

// Why a file transfer may not take a redirect hop from `from` to `to`.
pub fn hopRefusal(from: []const u8, to: []const u8, upload: bool, hosts: []const []const u8) ?[]const u8 {
    const f = originOf(from) orelse return "it leaves http and https";
    const t = originOf(to) orelse return "it leaves http and https";
    if (!std.mem.eql(u8, t.scheme, "http") and !std.mem.eql(u8, t.scheme, "https")) return "it leaves http and https";
    if (std.mem.eql(u8, f.scheme, "https") and std.mem.eql(u8, t.scheme, "http")) return "it leaves https for http";
    if (!crossOrigin(from, to)) return null;
    var listed = false;
    for (hosts) |name| {
        if (std.mem.eql(u8, name, t.hostname) or std.mem.eql(u8, name, t.host)) listed = true;
    }
    if (upload and !listed) return "an upload never follows a redirect to another origin";
    if (0 < hosts.len and !listed) return "its host is not one the binary feature's hosts option names";
    if (std.mem.eql(u8, t.scheme, "http") and !listed and !(loopback(f) and loopback(t))) return "another origin is reached only over https";
    return null;
}

pub fn redirectRefused(status: i64, why: []const u8) *SdkError {
    return SdkError.make("binary_redirect_refused", std.fmt.allocPrint(h.A(), "The file transfer was answered by a " ++
        "redirect ({d}) that it does not follow: {s}.", .{ status, why }) catch "");
}

// The shortest text in a URL's query that is taken for a secret by its length.
const SECRET_LENGTH = 16;

const MEDIA_TYPE = [_][]const u8{
    "application/", "audio/", "font/", "image/", "message/", "model/", "multipart/", "text/", "video/",
};

// What a capability URL holds that is a secret: the whole of it, its query, and
// each value there that may be one.
pub fn capabilityForms(ctx: *Context, url: []const u8) []const []const u8 {
    var forms: std.ArrayList([]const u8) = .empty;
    forms.append(h.A(), url) catch {};
    const rest = if (std.mem.indexOf(u8, url, "://")) |i| url[i + 3 ..] else url;
    const plain = rest[0 .. std.mem.indexOfScalar(u8, rest, '#') orelse rest.len];
    const authority = plain[0 .. std.mem.indexOfAny(u8, plain, "/?") orelse plain.len];
    const host = if (std.mem.lastIndexOfScalar(u8, authority, '@')) |i| plain[i + 1 ..] else plain;
    forms.append(h.A(), host) catch {};
    const q = std.mem.indexOfScalar(u8, host, '?') orelse return forms.items;
    if (q + 1 == host.len) return forms.items;
    forms.append(h.A(), host[q + 1 ..]) catch {};
    var pairs = std.mem.tokenizeScalar(u8, host[q + 1 ..], '&');
    while (pairs.next()) |pair| {
        const e = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const value = decoded(pair[e + 1 ..]);
        if (secretValue(ctx, decoded(pair[0..e]), value)) forms.append(h.A(), value) catch {};
    }
    return forms.items;
}

// As a form gives it: a plus sign is a space.
fn decoded(text: []const u8) []const u8 {
    const out = h.A().dupe(u8, text) catch return text;
    std.mem.replaceScalar(u8, out, '+', ' ');
    return std.Uri.percentDecodeInPlace(out);
}

// By its name, or as text too long for a word. A signed URL states plain values
// too, such as `host` and `3600`, which a mask would hide wherever they occur.
fn secretValue(ctx: *Context, name: []const u8, value: []const u8) bool {
    const util = @import("utility.zig");
    if (util.clean_key_util(ctx, name)) return true;
    for (MEDIA_TYPE) |media| {
        if (std.mem.startsWith(u8, value, media)) return false;
    }
    return SECRET_LENGTH <= util.clean_characters(value) and
        null == std.mem.indexOfAny(u8, value, &std.ascii.whitespace);
}

// A capability URL on another origin is a secret of this call from the moment
// it is seen.
fn registerCapability(ctx: *Context, url: []const u8) void {
    for (capabilityForms(ctx, url)) |form| @import("utility.zig").clean_add_call_util(ctx, form);
}

// A Location an answer gives on another origin than the request's is a
// secret from the moment it arrives, whatever feature is on.
pub fn registerLocation(ctx: *Context, requested: []const u8, headers: Value) void {
    const location = header(headers, "location");
    if (0 == location.len) return;
    const to = joinUrl(requested, location) orelse return;
    if (crossOrigin(requested, to)) registerCapability(ctx, to);
}

// Where a Location leads from the URL that answered with it.
pub fn joinUrl(base: []const u8, location: []const u8) ?[]const u8 {
    for (location) |c| {
        if (c <= 0x20 or c == 0x7f) return null;
    }
    if (0 < origin_mod.scheme_len(location)) return if (originOf(location) != null) location else null;
    const sep = std.mem.indexOf(u8, base, "://") orelse return null;
    if (std.mem.startsWith(u8, location, "//")) return std.fmt.allocPrint(h.A(), "{s}:{s}", .{ base[0..sep], location }) catch null;
    const rest = base[sep + 3 ..];
    const path_at = sep + 3 + (std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len);
    if (std.mem.startsWith(u8, location, "/")) return std.fmt.allocPrint(h.A(), "{s}{s}", .{ base[0..path_at], location }) catch null;
    const path = base[path_at..(path_at + (std.mem.indexOfAny(u8, base[path_at..], "?#") orelse base.len - path_at))];
    // A query alone keeps the whole path, as RFC 3986 resolves it.
    if (std.mem.startsWith(u8, location, "?")) {
        const kept = if (0 < path.len) path else "/";
        return std.fmt.allocPrint(h.A(), "{s}{s}{s}", .{ base[0..path_at], kept, location }) catch null;
    }
    const dir = path[0..(std.mem.lastIndexOfScalar(u8, path, '/') orelse 0)];
    return std.fmt.allocPrint(h.A(), "{s}{s}/{s}", .{ base[0..path_at], dir, location }) catch null;
}

// A request that lifted a value under a binary name: a source, or data, null included.
pub fn carriesFile(ctx: *Context) bool {
    const lifted = ctx.sources orelse return false;
    return 0 < lifted.len;
}

// A transfer, or a request that carries a file: held to the hop rule
// whatever fetch is supplied.
pub fn governed(ctx: *Context) bool {
    return ctx.transfer() != null or carriesFile(ctx);
}

// What another origin is not sent: a secret, by its name or by its value.
pub fn isCredential(ctx: *Context, name: []const u8, value: []const u8) bool {
    for (CREDENTIAL_HEADERS) |c| {
        if (std.ascii.eqlIgnoreCase(c, name)) return true;
    }
    return @import("utility.zig").clean_secret_util(ctx, name, value);
}

pub const HopAsk = struct {
    url: []const u8,
    method: []const u8,
    status: i64,
    location: []const u8,
    hops: usize,
    body: bool,
    replayable: bool,
    redirected: bool,
    final_url: []const u8,
};

pub const Hop = union(enum) {
    answer,
    refuse: []const u8,
    follow: struct { next: []const u8, method: []const u8, toget: bool, cross: bool },
};

fn among(status: i64, list: []const i64) bool {
    for (list) |s| {
        if (s == status) return true;
    }
    return false;
}

// What a governed request does with an answer: takes it, refuses it, or asks
// again where it points.
pub fn nextHop(ctx: *Context, ask: HopAsk) Hop {
    if (ask.redirected or (0 < ask.final_url.len and crossOrigin(ask.url, ask.final_url))) {
        return .{ .refuse = "the transport followed a redirect itself" };
    }
    const t = ctx.transfer();
    const file = carriesFile(ctx);
    const filed = t == null and file and among(ask.status, &FILE_REDIRECT);
    const unfollowed = struct {
        fn f(fl: bool, why: []const u8) Hop {
            return if (fl) .{ .refuse = why } else .answer;
        }
    }.f;
    if (0 == ask.location.len) return unfollowed(filed, "it names no location");
    if (!among(ask.status, &REDIRECT_STATUS)) return .answer;
    if (REDIRECT_MAX <= ask.hops) return unfollowed(filed, "it is past the redirect limit");
    const next = joinUrl(ask.url, ask.location) orelse return unfollowed(filed, "its location is not a URL");

    const getish = std.ascii.eqlIgnoreCase(ask.method, "GET") or std.ascii.eqlIgnoreCase(ask.method, "HEAD");
    const toget = if (303 == ask.status) !getish else std.ascii.eqlIgnoreCase(ask.method, "POST") and 307 != ask.status and 308 != ask.status;
    if (toget and 303 != ask.status and file) return .{ .refuse = "it would send the request again without its file" };

    const cross = crossOrigin(ask.url, next);
    const direction: ?[]const u8 = if (t) |tr| tr.direction else if (ask.body and file) "write" else null;
    if (direction) |dir| {
        if (cross) registerCapability(ctx, next);
        const upload = std.mem.eql(u8, dir, "write") or ask.body;
        const spent = ask.body and !toget and !ask.replayable;
        if (hopRefusal(ask.url, next, upload, transferHosts(ctx))) |why| return .{ .refuse = why };
        if (spent) return .{ .refuse = "its body, a stream, cannot be sent again" };
    } else if (ask.body and cross) {
        return .answer;
    }
    return .{ .follow = .{ .next = next, .method = if (toget) "GET" else ask.method, .toget = toget, .cross = cross } };
}

// --- faults inside a body, for a simulated network ----------------------------

// The body fails after N bytes, waits T ms after N bytes, or has byte N
// flipped, for the next `times` answers to a file transfer with a 2xx status
// and a body; any other answer passes untouched and spends nothing. The
// stream contract has no slot for an error: a cut reads as a failed read.
pub const BodyFaults = struct {
    spec: Value,
    // The options holding `sleep`, an injected clock's wait.
    options: Value,
    left: [3]u64,

    const KINDS = [_][]const u8{ "cut", "stall", "corrupt" };

    pub fn make(spec: Value, options_: Value) *BodyFaults {
        const f = h.A().create(BodyFaults) catch unreachable;
        f.* = .{ .spec = spec, .options = options_, .left = .{ 0, 0, 0 } };
        if (spec == .object) {
            for (KINDS, 0..) |kind, i| {
                const fault = h.getp(spec, kind);
                if (fault != .null) f.left[i] = numericOption(h.getp(fault, "times"), 1, 0);
            }
        }
        return f;
    }

    pub fn apply(self: *BodyFaults, ctx: *Context, res: Value) Value {
        if (self.spec != .object or ctx.transfer() == null or res != .object) return res;
        const status = h.to_int(h.getp(res, "status"));
        const stream = h.getp(res, "stream");
        const body = h.getp(res, "body");
        if (status < 200 or 300 <= status or (stream != .function and body != .string)) return res;
        var apply_: [3]bool = .{ false, false, false };
        var any = false;
        for (&self.left, 0..) |*n, i| {
            if (0 < n.*) {
                n.* -= 1;
                apply_[i] = true;
                any = true;
            }
        }
        if (!any) return res;
        const at = struct {
            fn f(spec: Value, kind: []const u8, field: []const u8) u64 {
                return numericOption(h.getp(h.getp(spec, kind), field), 0, 0);
            }
        }.f;
        const fb = h.A().create(FaultyBody) catch unreachable;
        fb.* = .{
            .inner = stream,
            .whole = if (stream == .function) null else body.string,
            .options = self.options,
            .cut = if (apply_[0]) at(self.spec, "cut", "after") else null,
            .stall = if (apply_[1]) at(self.spec, "stall", "after") else null,
            .stall_ms = if (apply_[1]) at(self.spec, "stall", "ms") else 0,
            .corrupt = if (apply_[2]) at(self.spec, "corrupt", "at") else null,
        };
        h.setp(res, "stream", h.callable(@ptrCast(fb), FaultyBody.call));
        return res;
    }
};

const FaultyBody = struct {
    inner: Value,
    whole: ?[]const u8,
    options: Value,
    cut: ?u64,
    stall: ?u64,
    stall_ms: u64,
    corrupt: ?u64,
    at: u64 = 0,
    pending: []const u8 = "",
    ended: bool = false,
    stalled: bool = false,

    // Each chunk split at the marks, so a cut or a stall falls on its byte.
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *FaultyBody = @ptrCast(@alignCast(p));
        while (0 == self.pending.len) {
            if (self.ended) {
                if (self.cut) |c| {
                    if (c <= self.at) return h.vnull();
                }
                return h.vstr("");
            }
            if (self.whole) |w| {
                self.pending = w;
                self.whole = null;
                self.ended = true;
                continue;
            }
            const got = h.call_vfn(self.inner, h.vnull());
            if (got != .string) return got;
            if (0 == got.string.len) self.ended = true else self.pending = got.string;
        }
        var end = self.pending.len;
        for ([_]?u64{ self.cut, self.stall }) |mark| {
            const m = mark orelse continue;
            if (self.at < m and m < self.at + end) end = @intCast(m - self.at);
        }
        var piece = self.pending[0..end];
        self.pending = self.pending[end..];
        if (self.corrupt) |c| {
            if (self.at <= c and c < self.at + piece.len) {
                const copy = h.A().dupe(u8, piece) catch unreachable;
                copy[@intCast(c - self.at)] ^= 0xff;
                piece = copy;
            }
        }
        if (self.cut) |c| {
            if (c <= self.at) {
                self.pending = "";
                self.ended = true;
                return h.vnull();
            }
        }
        if (self.stall) |s| {
            if (!self.stalled and s <= self.at) {
                self.stalled = true;
                const sleep = h.getp(self.options, "sleep");
                const ms: i64 = @intCast(@min(self.stall_ms, std.math.maxInt(i64)));
                if (sleep == .function) _ = h.call_vfn(sleep, h.vnum(ms)) else if (0 < ms) h.sleep_ms(ms);
            }
        }
        self.at += piece.len;
        return h.vstr(piece);
    }
};
