// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.

const std = @import("std");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");
const root = @import("../root.zig");
const option = @import("../utility/option.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const Fetcher = types.Fetcher;

const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const HmacSha512 = std.crypto.auth.hmac.sha2.HmacSha512;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Sha512 = std.crypto.hash.sha2.Sha512;

pub const HmacTrack = struct {
    // Activity tracking (mirrors the ts client._hmac record).
    signed: i64 = 0,
    refused: i64 = 0,
};

pub const HmacFeature = struct {
    name: []const u8 = "hmac",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },
    track: *HmacTrack,

    // The signing primitive, for the suite's RFC 4231 check.
    pub const mac = hmac;

    pub fn make() Feature {
        const self = h.A().create(HmacFeature) catch unreachable;
        const track = h.A().create(HmacTrack) catch unreachable;
        track.* = .{};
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

        const format = signing_format(ctx) orelse return;

        // The signature's header is masked by its name, as a credential header is.
        const header = h.scalar_str(h.getp(format, "header"));
        const keys = h.getp(ctx.cleancfg, "keys");
        if (keys == .array and !ctx.util().clean_key(ctx, header)) {
            keys.array.append(h.vstr(normkey(header))) catch {};
        }

        const util = ctx.util();
        const w = h.A().create(WrapCtx) catch unreachable;
        w.* = .{ .inner = util.fetcher, .format = format, .track = self.track };
        util.fetcher = .{ .ctx = @ptrCast(w), .call = wrapCall };
        if (ctx.client) |client| client.hopSigner = .{ .ctx = @ptrCast(w), .call = signCall };
    }
    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        _ = p;
        _ = name;
        _ = ctx;
    }

    fn self_of(p: *anyopaque) *HmacFeature {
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
    format: Value,
    track: *HmacTrack,
};

fn wrapCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    const w: *WrapCtx = @ptrCast(@alignCast(p));
    const signed = try sign(w, ctx, url, fetchdef);
    return w.inner.invoke(ctx, url, signed);
}

fn signCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    return sign(@ptrCast(@alignCast(p)), ctx, url, fetchdef);
}

fn sign(w: *WrapCtx, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    const format = w.format;
    const testmode = h.veq(option.held(ctx, &option.DERIVED.testmode), h.vbool(true));

    const scheme = option.scheme(ctx);
    const held = held_credential(ctx);
    const id: []const u8 = if (0 < held.len) held else slot_text(ctx, scheme, "id");
    const secret: []const u8 = slot_text(ctx, scheme, "secret");
    if (0 == id.len or 0 == secret.len) {
        if (testmode) return fetchdef;
        const unset = slot_path(scheme, if (0 < id.len) "secret" else "id");
        return refuse(w, ctx, "hmac_credential", fmt("the hmac scheme signs with the {s} and {s} " ++
            "options, and {s} is not set", .{ slot_path(scheme, "id"), slot_path(scheme, "secret"), unset }));
    }

    const decode = h.scalar_str(h.getp(format, "decode"));
    const key = key_bytes(secret, decode) orelse
        return refuse(w, ctx, "hmac_secret", fmt("the {s} option is not {s}", .{ slot_path(scheme, "secret"), decode }));

    const sign_parts = h.getp(format, "sign");
    const value_parts = h.getp(format, "value");
    const hashed = has_part(sign_parts, "bodyhash") or has_part(value_parts, "bodyhash");
    const body: []const u8 = if (hashed) switch (body_bytes(ctx, fetchdef)) {
        .bytes => |b| b,
        .refused => |kind| return refuse(w, ctx, "hmac_body", fmt("the hmac scheme hashes the body it " ++
            "signs, and a {s} body cannot be hashed without buffering it", .{kind})),
    } else "";

    // The seams pin a signature in test mode alone.
    const seam_now: Value = if (testmode) option.held(ctx, option.entry("system.now")) else h.vnull();
    const seam_nonce: Value = if (testmode) option.held(ctx, option.entry("system.nonce")) else h.vnull();
    const nonce = h.getp(format, "nonce");
    const body_format = h.getp(format, "body");
    const at = parse_url(url);
    const query_path = std.mem.eql(u8, h.scalar_str(h.getp(format, "path")), "path+query");

    const ms: i64 = switch (seam_now) {
        .integer => |n| n * 1000,
        .float => |f| @intFromFloat(f * 1000),
        else => h.now_ms(),
    };

    var values = std.StringHashMap([]const u8).init(h.A());
    values.put("method", std.ascii.allocUpperString(h.A(), h.get_str(fetchdef, "method") orelse "GET") catch "GET") catch {};
    values.put("path", if (query_path and 0 < at.query.len) fmt("{s}?{s}", .{ at.path, at.query }) else at.path) catch {};
    values.put("query", at.query) catch {};
    values.put("host", at.host) catch {};
    // No transport here adds a type of its own, so the header given is the type sent.
    values.put("contenttype", header_value(h.getp(fetchdef, "headers"), "content-type")) catch {};
    values.put("nonce", if (seam_nonce == .string) seam_nonce.string else encode(
        random_bytes(@intCast(@max(h.to_int(h.getp(nonce, "bytes")), 0))),
        h.scalar_str(h.getp(nonce, "output")),
    )) catch {};
    values.put("timestamp", stamp(ms, h.scalar_str(h.getp(format, "time")))) catch {};
    values.put("bodyhash", if (hashed) encode(
        digest(h.scalar_str(h.getp(body_format, "digest")), body),
        h.scalar_str(h.getp(body_format, "output")),
    ) else "") catch {};
    values.put("id", id) catch {};
    values.put("signature", encode(
        hmac(h.scalar_str(h.getp(format, "digest")), key, fill(sign_parts, &values)),
        h.scalar_str(h.getp(format, "output")),
    )) catch {};

    w.track.signed += 1;
    const out = h.omap();
    if (fetchdef == .object) {
        var it = fetchdef.object.iterator();
        while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    }
    h.setp(out, "headers", with_header(
        h.getp(fetchdef, "headers"),
        h.scalar_str(h.getp(format, "header")),
        fill(value_parts, &values),
    ));
    return out;
}

fn refuse(w: *WrapCtx, ctx: *Context, code: []const u8, why: []const u8) err.E {
    w.track.refused += 1;
    return ctx.fail(code, why);
}

// The secrets feature, where this SDK carries it, holds what it resolved or
// bought; it is reached by name because a trimmed SDK has no such type.
fn held_credential(ctx: *Context) []const u8 {
    if (!@hasDecl(root, "SecretsFeature")) return "";
    const client = ctx.client orelse return "";
    for (client.features.items) |f| {
        if (std.mem.eql(u8, f.name(), "secrets") and f.active()) {
            const secrets: *root.SecretsFeature = @ptrCast(@alignCast(f.ptr));
            return secrets.credential();
        }
    }
    return "";
}

/// The chosen scheme's format; none where the client authenticates some other way.
pub fn signing_format(ctx: *Context) ?Value {
    const active = option.held(ctx, option.entry("auth.active"));
    if (active == .bool and !active.bool) return null;
    const scheme = option.held(ctx, &option.DERIVED.scheme);
    const kind = h.getp(scheme, "kind");
    if (kind != .string or !std.mem.eql(u8, kind.string, "hmac")) return null;
    const format = h.getp(scheme, "hmac");
    return if (format == .object) format else null;
}

fn str_of(v: Value) []const u8 {
    return if (v == .string) v.string else "";
}

// Where a caller sets the option a slot of the scheme binds; the slot's name where none does.
fn slot_path(scheme: Value, slot: []const u8) []const u8 {
    return option.path(option.slot_id(scheme, slot) orelse slot);
}

fn slot_text(ctx: *Context, scheme: Value, slot: []const u8) []const u8 {
    const id = option.slot_id(scheme, slot) orelse return "";
    return str_of(option.held(ctx, option.entry(id)));
}

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(h.A(), f, args) catch "";
}

fn normkey(key: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (key) |c| {
        if (c == '-' or c == '_') continue;
        out.append(h.A(), std.ascii.toLower(c)) catch {};
    }
    return out.items;
}

fn has_part(parts: Value, name: []const u8) bool {
    if (parts != .array) return false;
    for (parts.array.data.items) |part| {
        if (part == .string and std.mem.eql(u8, part.string, name)) return true;
    }
    return false;
}

const Body = union(enum) {
    bytes: []const u8,
    refused: []const u8,
};

/// The bytes the transport sends, or the kind of a body it would have to
/// buffer: a function body is one the transport reads as it sends.
pub fn body_bytes(ctx: *Context, fetchdef: Value) Body {
    const kind = h.getpath(&.{ "body", "kind" }, ctx.point);
    if ((kind == .string and std.mem.eql(u8, kind.string, "multipart")) or
        std.ascii.startsWithIgnoreCase(header_value(h.getp(fetchdef, "headers"), "content-type"), "multipart/"))
    {
        return .{ .refused = "multipart" };
    }
    const body = h.getp(fetchdef, "body");
    if (h.isfunc(body)) return .{ .refused = "stream" };
    return .{ .bytes = if (h.is_noval(body)) "" else h.scalar_str(body) };
}

pub fn key_bytes(secret: []const u8, decode: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, decode, "hex")) {
        if (0 == secret.len or 0 != secret.len % 2) return null;
        const out = h.A().alloc(u8, secret.len / 2) catch return null;
        return std.fmt.hexToBytes(out, secret) catch null;
    }
    if (std.mem.eql(u8, decode, "base64")) {
        const decoder = std.base64.standard.Decoder;
        const size = decoder.calcSizeForSlice(secret) catch return null;
        const out = h.A().alloc(u8, size) catch return null;
        decoder.decode(out, secret) catch return null;
        return out;
    }
    return secret;
}

pub fn fill(parts: Value, values: *const std.StringHashMap([]const u8)) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (parts != .array) return "";
    for (parts.array.data.items, 0..) |part, i| {
        const text = h.scalar_str(part);
        out.appendSlice(h.A(), if (0 == i % 2) text else values.get(text) orelse "") catch {};
    }
    return out.items;
}

pub fn encode(bytes: []const u8, output: []const u8) []const u8 {
    if (std.mem.eql(u8, output, "hex")) {
        const digits = "0123456789abcdef";
        const out = h.A().alloc(u8, bytes.len * 2) catch return "";
        for (bytes, 0..) |b, i| {
            out[2 * i] = digits[b >> 4];
            out[2 * i + 1] = digits[b & 0xf];
        }
        return out;
    }
    const enc = if (std.mem.eql(u8, output, "base64url")) std.base64.url_safe_no_pad.Encoder else std.base64.standard.Encoder;
    const out = h.A().alloc(u8, enc.calcSize(bytes.len)) catch return "";
    return enc.encode(out, bytes);
}

pub fn stamp(ms: i64, time: []const u8) []const u8 {
    if (std.mem.eql(u8, time, "unixms")) return fmt("{d}", .{ms});
    if (std.mem.eql(u8, time, "iso")) return iso(ms);
    return fmt("{d}", .{@divFloor(ms, 1000)});
}

// toISOString's form: milliseconds always shown.
fn iso(ms: i64) []const u8 {
    const days = @divFloor(ms, 86400000);
    const rem = ms - days * 86400000;
    // Civil date from days since the epoch (Howard Hinnant's algorithm).
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const day = doy - @divFloor(153 * mp + 2, 5) + 1;
    const month = if (mp < 10) mp + 3 else mp - 9;
    const year = yoe + era * 400 + @as(i64, if (month <= 2) 1 else 0);
    return fmt("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        @as(u64, @intCast(year)),
        @as(u64, @intCast(month)),
        @as(u64, @intCast(day)),
        @as(u64, @intCast(@divFloor(rem, 3600000))),
        @as(u64, @intCast(@mod(@divFloor(rem, 60000), 60))),
        @as(u64, @intCast(@mod(@divFloor(rem, 1000), 60))),
        @as(u64, @intCast(@mod(rem, 1000))),
    });
}

pub fn digest(name: []const u8, data: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "sha512")) {
        const out = h.A().alloc(u8, Sha512.digest_length) catch return "";
        Sha512.hash(data, out[0..Sha512.digest_length], .{});
        return out;
    }
    const out = h.A().alloc(u8, Sha256.digest_length) catch return "";
    Sha256.hash(data, out[0..Sha256.digest_length], .{});
    return out;
}

pub fn hmac(name: []const u8, key: []const u8, data: []const u8) []const u8 {
    if (std.mem.eql(u8, name, "sha512")) {
        const out = h.A().alloc(u8, HmacSha512.mac_length) catch return "";
        HmacSha512.create(out[0..HmacSha512.mac_length], data, key);
        return out;
    }
    const out = h.A().alloc(u8, HmacSha256.mac_length) catch return "";
    HmacSha256.create(out[0..HmacSha256.mac_length], data, key);
    return out;
}

fn random_bytes(n: usize) []const u8 {
    const buf = h.A().alloc(u8, n) catch return "";
    h.IO().randomSecure(buf) catch h.IO().random(buf);
    return buf;
}

const Url = struct {
    host: []const u8 = "",
    path: []const u8 = "",
    query: []const u8 = "",
};

// The URL's host, its port shown only where it is not the scheme's default.
fn parse_url(url: []const u8) Url {
    var rest = url;
    if (std.mem.indexOfScalar(u8, rest, '#')) |i| rest = rest[0..i];
    var scheme: []const u8 = "";
    var host: []const u8 = "";
    if (std.mem.indexOf(u8, rest, "://")) |i| {
        scheme = rest[0..i];
        rest = rest[i + 3 ..];
        const end = std.mem.indexOfAny(u8, rest, "/?") orelse rest.len;
        host = rest[0..end];
        rest = rest[end..];
        if (std.mem.lastIndexOfScalar(u8, host, '@')) |a| host = host[a + 1 ..];
        if (std.mem.lastIndexOfScalar(u8, host, ':')) |c| {
            const port = host[c + 1 ..];
            const dflt = (std.mem.eql(u8, scheme, "http") and std.mem.eql(u8, port, "80")) or
                (std.mem.eql(u8, scheme, "https") and std.mem.eql(u8, port, "443"));
            if (dflt or 0 == port.len) host = host[0..c];
        }
    }
    const q = std.mem.indexOfScalar(u8, rest, '?');
    return .{
        .host = host,
        .path = if (q) |i| rest[0..i] else rest,
        .query = if (q) |i| rest[i + 1 ..] else "",
    };
}

fn header_value(headers: Value, name: []const u8) []const u8 {
    if (headers != .object) return "";
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) return h.scalar_str(kv.value_ptr.*);
    }
    return "";
}

// A copy, so the signature never lands in the spec a later attempt starts from.
fn with_header(headers: Value, name: []const u8, value: []const u8) Value {
    const out = h.omap();
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| {
            if (!std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
        }
    }
    h.setp(out, name, h.vstr(value));
    return out;
}
