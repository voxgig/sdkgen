// Response caching for safe (read) requests, per client (mirrors go
// feature/cache_feature.go / rust feature/cache.rs): see the features
// reference for the key, the write invalidation and the Cache-Control rules.

const std = @import("std");
const h = @import("../core/helpers.zig");
const err = @import("../core/error.zig");
const types = @import("../core/types.zig");
const sup = @import("support.zig");
const media = @import("../core/utility.zig");
const jsonparse = @import("../utility/jsonparse.zig");
const transfer = @import("../core/transfer.zig");
const origin = @import("../utility/origin.zig");

const Value = h.Value;
const Context = types.Context;
const Feature = types.Feature;
const Fetcher = types.Fetcher;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;

pub const CacheSnapshot = struct {
    url: []const u8,
    status: i64,
    status_text: []const u8,
    headers: Value,
    text: ?[]const u8 = null,
    empty: bool = false,
    // The body, where it is these values rather than the text.
    data: ?Value = null,
};

pub const CacheEntry = struct {
    expiry: i64,
    scope: []const u8,
    size: usize,
    snapshot: *CacheSnapshot,
};

pub const CacheTrack = struct {
    store: std.StringHashMap(CacheEntry),
    order: std.ArrayList([]const u8),
    // The total of the entries' sizes.
    size: usize = 0,
    secret: [32]u8 = undefined,

    // Activity tracking (mirrors the ts client._cache record).
    hit: i64 = 0,
    miss: i64 = 0,
    bypass: i64 = 0,
};

pub const CacheFeature = struct {
    name: []const u8 = "cache",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },
    track: *CacheTrack,

    pub fn make() Feature {
        const self = h.A().create(CacheFeature) catch unreachable;
        const track = h.A().create(CacheTrack) catch unreachable;
        track.* = .{
            .store = std.StringHashMap(CacheEntry).init(h.A()),
            .order = .empty,
        };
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

        h.IO().randomSecure(&self.track.secret) catch h.IO().random(&self.track.secret);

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

    fn self_of(p: *anyopaque) *CacheFeature {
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
    track: *CacheTrack,
};

fn wrapCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) err.E!Value {
    const w: *WrapCtx = @ptrCast(@alignCast(p));
    // A request to another origin is not the API's to keep.
    if (null != origin.bare_of(ctx, url, fetchdef)) return w.inner.invoke(ctx, url, fetchdef);
    return through(w.track, w.options, ctx, url, fetchdef, w.inner);
}

fn upperAlloc(s: []const u8) []const u8 {
    const buf = h.A().alloc(u8, s.len) catch return s;
    return std.ascii.upperString(buf, s);
}

fn lowerAlloc(s: []const u8) []const u8 {
    const buf = h.A().alloc(u8, s.len) catch return s;
    return std.ascii.lowerString(buf, s);
}

fn through(track: *CacheTrack, options: Value, ctx: *Context, url: []const u8, fetchdef: Value, inner: Fetcher) err.E!Value {
    const raw_method = h.get_str(fetchdef, "method") orelse "";
    const method_src = if (raw_method.len == 0) "GET" else raw_method;
    const method = upperAlloc(method_src);

    const methods: []const []const u8 = sup.fopt_str_list(options, "methods") orelse &[_][]const u8{"GET"};
    var cacheable = false;
    for (methods) |m| {
        if (std.ascii.eqlIgnoreCase(m, method)) {
            cacheable = true;
            break;
        }
    }
    if (!cacheable) {
        if (std.mem.eql(u8, method, "GET") or std.mem.eql(u8, method, "HEAD")) {
            return inner.invoke(ctx, url, fetchdef);
        }
        defer invalidate(track, url);
        return inner.invoke(ctx, url, fetchdef);
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if (h.getp(ctx.point, "links") != .null) {
        track.bypass += 1;
        return inner.invoke(ctx, url, fetchdef);
    }

    const hdigest = digest(&track.secret, ctx, h.getp(fetchdef, "headers"));
    const key = std.fmt.allocPrint(h.A(), "{s} {s} {s}", .{ method, url, hdigest }) catch method;
    const now = sup.fopt_now(options);

    if (track.store.get(key)) |hit| {
        if (hit.expiry > now) {
            track.hit += 1;
            return replay(hit.snapshot, bodyOf(hit.snapshot));
        }
        dropEntry(track, key);
    }

    const res = inner.invoke(ctx, url, fetchdef) catch |e| {
        track.bypass += 1;
        return e;
    };

    var ttl: i64 = 0;
    if (storable(res, options)) {
        ttl = lifetime(h.getp(res, "headers"), sup.fopt_int(options, "ttl", 5000));
    }
    if (ttl <= 0) {
        track.bypass += 1;
        return res;
    }

    const snap = h.A().create(CacheSnapshot) catch unreachable;
    snap.* = snapshot(res);
    const data = keep(snap, res);
    const size = sizeOf(snap);
    if (over(options, size)) {
        track.bypass += 1;
    } else {
        put(track, options, key, .{
            .expiry = now + ttl,
            .scope = urlScope(url),
            .size = size,
            .snapshot = snap,
        });
        track.miss += 1;
    }
    return replay(snap, data);
}

const HeaderPair = struct { name: []const u8, value: []const u8 };

fn pairLess(_: void, a: HeaderPair, b: HeaderPair) bool {
    const order = std.mem.order(u8, a.name, b.name);
    if (order != .eq) return order == .lt;
    return std.mem.lessThan(u8, a.value, b.value);
}

// A header that a feature writes anew for each call is no part of the request.
fn digest(secret: *const [32]u8, ctx: *Context, headers: Value) []const u8 {
    var pairs: std.ArrayList(HeaderPair) = .empty;
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| {
            if (h.is_noval(kv.value_ptr.*) or sup.fis_percall(ctx, kv.key_ptr.*)) continue;
            const text = media.header_text(kv.key_ptr.*, kv.value_ptr.*);
            pairs.append(h.A(), .{ .name = lowerAlloc(kv.key_ptr.*), .value = text }) catch {};
        }
    }
    std.mem.sort(HeaderPair, pairs.items, {}, pairLess);
    var mac = HmacSha256.init(secret);
    for (pairs.items) |p| {
        mac.update(p.name);
        mac.update(":");
        mac.update(p.value);
        mac.update("\n");
    }
    var out: [HmacSha256.mac_length]u8 = undefined;
    mac.final(&out);
    const hex = std.fmt.bytesToHex(out, .lower);
    return h.A().dupe(u8, &hex) catch "";
}

fn invalidate(track: *CacheTrack, url: []const u8) void {
    const path = urlScope(url);
    const collection = urlParent(path);
    var dropped: std.ArrayList([]const u8) = .empty;
    var it = track.store.iterator();
    while (it.next()) |kv| {
        const scope = kv.value_ptr.scope;
        if (scopeUnder(scope, path) or std.mem.eql(u8, scope, collection)) {
            dropped.append(h.A(), kv.key_ptr.*) catch {};
        }
    }
    for (dropped.items) |key| dropEntry(track, key);
}

// The oldest entries go first.
fn put(track: *CacheTrack, options: Value, key: []const u8, entry: CacheEntry) void {
    dropEntry(track, key);
    while (track.order.items.len > 0 and full(track, options, entry.size)) {
        dropEntry(track, track.order.items[0]);
    }
    track.store.put(key, entry) catch return;
    track.order.append(h.A(), key) catch {};
    track.size += entry.size;
}

fn full(track: *CacheTrack, options: Value, more: usize) bool {
    const max: usize = @intCast(@max(sup.fopt_int(options, "max", 256), 0));
    return track.store.count() >= max or over(options, track.size + more);
}

// Whether this much text is over the bound, as any is where the store may hold no entry.
fn over(options: Value, size: usize) bool {
    if (sup.fopt_int(options, "max", 256) < 1) return true;
    return sup.fopt_num(sup.fopt_map(options, "size"), "max", 33554432) < @as(f64, @floatFromInt(size));
}

fn dropEntry(track: *CacheTrack, key: []const u8) void {
    const dropped = track.store.fetchRemove(key) orelse return;
    track.size -= dropped.value.size;
    var i: usize = track.order.items.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(u8, track.order.items[i], key)) _ = track.order.orderedRemove(i);
    }
}

// The configured ttl capped by the response's Cache-Control; zero when the
// response may not be stored.
fn lifetime(headers: Value, ttl: i64) i64 {
    var control: []const u8 = "";
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| {
            if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "cache-control")) {
                control = lowerAlloc(media.header_text(kv.key_ptr.*, kv.value_ptr.*));
            }
        }
    }
    var life = ttl;
    var parts = std.mem.splitScalar(u8, control, ',');
    while (parts.next()) |part| {
        const directive = std.mem.trim(u8, part, " \t");
        if (std.mem.eql(u8, directive, "no-store") or std.mem.eql(u8, directive, "private") or
            std.mem.eql(u8, directive, "no-cache")) return 0;
        if (std.mem.startsWith(u8, directive, "max-age")) {
            const rest = std.mem.trim(u8, directive["max-age".len..], " \t");
            if (rest.len == 0 or rest[0] != '=') continue;
            const value = std.mem.trim(u8, std.mem.trim(u8, rest[1..], " \t"), "\"");
            if (value.len == 0) continue;
            var digits = true;
            for (value) |c| digits = digits and std.ascii.isDigit(c);
            if (!digits) continue;
            const secs = std.fmt.parseInt(i64, value, 10) catch continue;
            life = @min(life, secs *| 1000);
        }
    }
    return life;
}

fn urlScope(url: []const u8) []const u8 {
    var end = std.mem.indexOfAny(u8, url, "?#") orelse url.len;
    while (end > 0 and url[end - 1] == '/') end -= 1;
    return url[0..end];
}

fn urlParent(scope: []const u8) []const u8 {
    var root: usize = 0;
    if (std.mem.indexOf(u8, scope, "://")) |scheme| {
        root = std.mem.indexOfScalarPos(u8, scope, scheme + 3, '/') orelse return scope;
    }
    const cut = std.mem.lastIndexOfScalar(u8, scope, '/') orelse 0;
    return scope[0..@max(cut, root)];
}

fn scopeUnder(scope: []const u8, prefix: []const u8) bool {
    if (std.mem.eql(u8, scope, prefix)) return true;
    return scope.len > prefix.len and std.mem.startsWith(u8, scope, prefix) and scope[prefix.len] == '/';
}

// A body the transport could not read as JSON passes through, for the operation to report.
// A body that declares another type than JSON, or is too long, passes by unread.
fn storable(res: Value, options: Value) bool {
    const status = sup.fres_status(res) orelse return false;
    if (status < 200 or status >= 300) return false;
    if (h.get_bool(res, "unreadable") orelse false) return false;
    const text = h.get_str(res, "body") orelse "";
    return json(res) and !over(options, text.len);
}

fn json(res: Value) bool {
    const headers = h.getp(res, "headers");
    if (headers != .object) return true;
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (!std.ascii.eqlIgnoreCase(kv.key_ptr.*, "content-type") or kv.value_ptr.* != .string) continue;
        const declared = kv.value_ptr.*.string;
        return 0 == std.mem.trim(u8, declared, " \t").len or media.is_json_media(declared);
    }
    return true;
}

fn snapshot(res: Value) CacheSnapshot {
    const headers = h.omap();
    const rh = h.getp(res, "headers");
    if (rh == .object) {
        var it = rh.object.iterator();
        while (it.next()) |kv| {
            h.setp(headers, lowerAlloc(kv.key_ptr.*), kv.value_ptr.*);
        }
    }

    const readable = media.has_body(res);
    if (!readable or h.getp(res, "json") != .function) transfer.cancelBody(res);

    const body = h.getp(res, "body");
    return .{
        .url = h.get_str(res, "url") orelse "",
        .status = sup.fres_status(res) orelse 0,
        .status_text = h.get_str(res, "statusText") orelse "",
        .headers = headers,
        .text = if (body == .string) body.string else null,
        .empty = !readable,
    };
}

// The body of this answer, once the snapshot has it too. It keeps the text
// where reading it gives what the answer's json gave, else a copy of those
// values.
fn keep(snap: *CacheSnapshot, res: Value) Value {
    const given = if (snap.empty) h.vnull() else h.call_json(h.getp(res, "json"));
    if (snap.text != null) {
        const data = bodyOf(snap);
        if (same(data, given)) return data;
    }
    snap.data = h.clone(given);
    return bodyOf(snap);
}

// A body of one answer's own.
fn bodyOf(snap: *const CacheSnapshot) Value {
    if (snap.data) |data| return h.clone(data);
    return jsonparse.json_parse(jsonparse.json_text(snap.text orelse "")) catch h.vnull();
}

// Whether two bodies are the same in kind, in value and in order, which
// h.veq does not read. What the reader never makes is not the same.
fn same(a: Value, b: Value) bool {
    return switch (a) {
        .null => b == .null,
        .bool => |x| b == .bool and x == b.bool,
        .integer => |x| b == .integer and x == b.integer,
        .float => |x| b == .float and @as(u64, @bitCast(x)) == @as(u64, @bitCast(b.float)),
        .string => |x| b == .string and std.mem.eql(u8, x, b.string),
        .number_string => |x| b == .number_string and std.mem.eql(u8, x, b.number_string),
        .array => |x| blk: {
            if (b != .array) break :blk false;
            const y = b.array;
            if (x.data.items.len != y.data.items.len) break :blk false;
            for (x.data.items, y.data.items) |xi, yi| {
                if (!same(xi, yi)) break :blk false;
            }
            break :blk true;
        },
        .object => |x| blk: {
            if (b != .object) break :blk false;
            const y = b.object;
            if (x.count() != y.count()) break :blk false;
            var xs = x.iterator();
            var ys = y.iterator();
            while (xs.next()) |xe| {
                const ye = ys.next() orelse break :blk false;
                if (!std.mem.eql(u8, xe.key_ptr.*, ye.key_ptr.*)) break :blk false;
                if (!same(xe.value_ptr.*, ye.value_ptr.*)) break :blk false;
            }
            break :blk true;
        },
        .function => false,
    };
}

fn sizeOf(snap: *const CacheSnapshot) usize {
    const text = snap.text orelse "";
    const data = snap.data orelse return text.len;
    return text.len + h.jsonify_compact(data).len;
}

// replay builds a fresh transport-shaped response. Its body is the text the
// transport read, or chunks when it read none, so a replay offers no text the
// original did not.
fn replay(snap: *const CacheSnapshot, data: Value) Value {
    const headers = h.omap();
    if (snap.headers == .object) {
        var it = snap.headers.object.iterator();
        while (it.next()) |kv| {
            h.setp(headers, kv.key_ptr.*, kv.value_ptr.*);
        }
    }
    const unread = if (snap.empty) h.vnull() else h.ja(&.{h.vstr("not-used")});
    const answer = h.jo(&.{
        .{ "status", h.vnum(snap.status) },
        .{ "statusText", h.vstr(snap.status_text) },
        .{ "body", if (snap.text) |text| h.vstr(text) else unread },
        .{ "json", h.json_thunk(data) },
        .{ "headers", headers },
    });
    if (0 < snap.url.len) h.setp(answer, "url", h.vstr(snap.url));
    return answer;
}
