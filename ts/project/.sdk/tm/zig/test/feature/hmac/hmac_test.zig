// The zig port of tm/ts/test/feature/hmac/Hmac.test.ts.
//
// ONE MODULE: build.zig names this file only when the model activates hmac,
// and the SDK and the shared harness, test/fh.zig, are reached by module name.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh");
const h = sdk.h;
const Value = sdk.Value;
const testing = std.testing;

// The vendor's published example request, and the same request as a POST.
const APIKEY = "api_0c169931aa624727a6d7202ab1e9d320";
const SECRET = "6bf6b48e1794489598bbef89aab69948";
const NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67";
const NOW: i64 = 1664932648;
const BASE = "https://api.payconex.net";
const PATH = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1";
const HEADER = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " ++
    "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " ++
    "timestamp=\"1664932648\", " ++
    "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\"";

const POSTED_BODY = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}";
const POSTED_HEADER = "Hmac id=\"api_0c169931aa624727a6d7202ab1e9d320\", " ++
    "nonce=\"42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67\", " ++
    "timestamp=\"1664932648\", " ++
    "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\"";

// The vendor's format as the generator compiles it.
const VENDOR_VALUE = [_][]const u8{ "Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"", "timestamp", "\", response=\"", "signature", "\"" };
const VENDOR_SIGN = [_][]const u8{ "", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", "" };

const RFC4231_KEY = "Jefe";
const RFC4231_DATA = "what do ya want for nothing?";
const RFC4231_SHA256 = "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843";
const RFC4231_SHA512 = "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" ++
    "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737";

fn vnull() Value {
    return Value{ .null = {} };
}

fn scheme() Value {
    const schemes = h.getp(sdk.make_config(), "schemes");
    if (schemes == .array) {
        for (schemes.array.data.items) |s| {
            const kind = h.getp(s, "kind");
            if (kind == .string and std.mem.eql(u8, kind.string, "hmac")) return s;
        }
    }
    return vnull();
}

fn format() Value {
    return h.getp(scheme(), "hmac");
}

fn sign_header() []const u8 {
    return h.get_str(format(), "header") orelse "authorization";
}

fn str_is(v: Value, want: []const u8) bool {
    return v == .string and std.mem.eql(u8, v.string, want);
}

fn list_is(v: Value, want: []const []const u8) bool {
    if (v != .array or v.array.data.items.len != want.len) return false;
    for (v.array.data.items, want) |item, w| {
        if (!str_is(item, w)) return false;
    }
    return true;
}

fn has_scheme() bool {
    if (scheme() == .object) return true;
    std.debug.print("\n  SKIP hmac: this SDK's API declares no hmac scheme\n", .{});
    return false;
}

fn vendor() bool {
    if (!has_scheme()) return false;
    const f = format();
    const same = str_is(h.getp(f, "header"), "authorization") and
        list_is(h.getp(f, "value"), &VENDOR_VALUE) and list_is(h.getp(f, "sign"), &VENDOR_SIGN) and
        str_is(h.getp(f, "digest"), "sha256") and str_is(h.getp(f, "decode"), "utf8") and
        str_is(h.getp(f, "output"), "hex") and str_is(h.getpath(&.{ "body", "digest" }, f), "sha256") and
        str_is(h.getpath(&.{ "body", "output" }, f), "hex") and
        32 == h.to_int(h.getpath(&.{ "nonce", "bytes" }, f)) and
        str_is(h.getpath(&.{ "nonce", "output" }, f), "hex") and
        str_is(h.getp(f, "time"), "unix") and str_is(h.getp(f, "path"), "path");
    if (!same) std.debug.print("\n  SKIP hmac: this SDK's hmac scheme does not sign as the vendor example does\n", .{});
    return same;
}

fn hashes() bool {
    const f = format();
    for ([_][]const u8{ "sign", "value" }) |key| {
        const parts = h.getp(f, key);
        if (parts != .array) continue;
        for (parts.array.data.items) |p| {
            if (str_is(p, "bodyhash")) return true;
        }
    }
    return false;
}

// Whether the project requires the credential of the set the scheme is sent alone in.
fn required() bool {
    const sets = h.getp(sdk.make_config(), "sets");
    if (sets != .array) return false;
    for (sets.array.data.items) |set| {
        const members = h.getp(set, "scheme");
        if (members != .array or 1 != members.array.data.items.len) continue;
        if (!h.veq(h.getp(members.array.data.items[0], "name"), h.getp(scheme(), "name"))) continue;
        const credential = h.getp(set, "credential");
        return credential == .array and 0 < credential.array.data.items.len;
    }
    return false;
}

fn need(name: []const u8) bool {
    if (h.getp(h.getp(sdk.make_config(), "feature"), name) == .object) return true;
    std.debug.print("\n  SKIP hmac: this SDK was generated without the {s} feature\n", .{name});
    return false;
}

// ---- the recorded transport ------------------------------------------------

const Sent = struct {
    url: []const u8,
    method: []const u8,
    headers: Value,
    body: ?[]const u8,

    fn header(self: Sent, name: []const u8) ?[]const u8 {
        if (self.headers != .object) return null;
        var it = self.headers.object.iterator();
        while (it.next()) |kv| {
            if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name) and kv.value_ptr.* == .string) return kv.value_ptr.*.string;
        }
        return null;
    }
};

// Records what it is sent and answers with the statuses given, the last repeating.
const Wire = struct {
    sent: std.ArrayList(Sent) = .empty,
    statuses: []const i64 = &.{200},

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Wire = @ptrCast(@alignCast(p));
        const items = if (arg == .array) arg.array.data.items else &[_]Value{};
        const url: []const u8 = if (1 <= items.len and items[0] == .string) items[0].string else "";
        const fetchdef: Value = if (2 <= items.len) items[1] else vnull();
        const headers = h.omap();
        const given = h.getp(fetchdef, "headers");
        if (given == .object) {
            var it = given.object.iterator();
            while (it.next()) |kv| h.setp(headers, kv.key_ptr.*, kv.value_ptr.*);
        }
        self.sent.append(h.A(), .{
            .url = h.A().dupe(u8, url) catch url,
            .method = h.get_str(fetchdef, "method") orelse "GET",
            .headers = headers,
            .body = h.get_str(fetchdef, "body"),
        }) catch {};
        const status = self.statuses[@min(self.sent.items.len, self.statuses.len) - 1];
        return h.jo(&.{
            .{ "status", h.vnum(status) },
            .{ "statusText", h.vstr(if (status < 400) "OK" else "ERR") },
            .{ "headers", h.jo(&.{.{ "content-type", h.vstr("application/json") }}) },
            .{ "json", h.json_thunk(h.jo(&.{.{ "id", h.vstr("i1") }})) },
            .{ "body", h.vstr("{\"id\":\"i1\"}") },
        });
    }
};

const Over = struct {
    feature: ?Value = null,
    statuses: []const i64 = &.{200},
    nonce: bool = true,
    testmode: bool = true,
    id: []const u8 = APIKEY,
    secret: []const u8 = SECRET,
};

const Client = struct {
    sdk: *sdk.SDK,
    wire: *Wire,
};

fn hmac_on() Value {
    return h.jo(&.{.{ "hmac", h.jo(&.{.{ "active", h.vbool(true) }}) }});
}

// Test mode answers from the mock unless the test feature is switched off,
// as these clients' own transport must answer.
fn unmocked(feature: Value) Value {
    if (h.getp(h.getp(sdk.make_config(), "feature"), "test") != .object) return feature;
    switch (feature) {
        .array => {
            const out = h.clone(feature);
            out.array.append(h.jo(&.{ .{ "name", h.vstr("test") }, .{ "active", h.vbool(false) } })) catch {};
            return out;
        },
        .object => {
            if (h.getp(feature, "test") != .null) return feature;
            const out = h.clone(feature);
            h.setp(out, "test", h.jo(&.{.{ "active", h.vbool(false) }}));
            return out;
        },
        else => return feature,
    }
}

fn feature_list(entries: []const Value) Value {
    return h.ja(entries);
}

fn entry(name: []const u8, extra: []const h.Pair) Value {
    const e = h.jo(&.{ .{ "name", h.vstr(name) }, .{ "active", h.vbool(true) } });
    for (extra) |kv| h.setp(e, kv[0], kv[1]);
    return e;
}

// A client of the hmac scheme, in test mode unless told otherwise, whose
// transport records what it is sent and answers with the statuses given.
fn build(over: Over) sdk.NewResult {
    const wire = h.A().create(Wire) catch unreachable;
    wire.* = .{ .statuses = over.statuses };
    last_wire = wire;
    const system = h.jo(&.{
        .{ "fetch", h.callable(@ptrCast(wire), Wire.call) },
        .{ "now", h.vnum(NOW) },
    });
    if (over.nonce) h.setp(system, "nonce", h.vstr(NONCE));
    const auth = h.omap();
    const name = h.getp(scheme(), "name");
    if (name == .string) h.setp(auth, "scheme", name);
    return sdk.SDK.new(fh.at_path(fh.bound(h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(over.testmode) }}) },
        .{ "base", h.vstr(BASE) },
        .{ "path", h.jo(&.{ .{ "prefix", h.vstr("") }, .{ "suffix", h.vstr("") } }) },
        .{ "auth", auth },
        .{ "system", system },
        .{ "feature", unmocked(over.feature orelse hmac_on()) },
    }), over.id, over.secret)));
}

var last_wire: ?*Wire = null;

fn client(over: Over) !Client {
    return switch (build(over)) {
        .ok => |s| .{ .sdk = s, .wire = last_wire.? },
        .err => |e| {
            std.debug.print("the client could not be constructed: {s}: {s}\n", .{ e.code, e.msg });
            return error.TestUnexpectedResult;
        },
    };
}

fn counts(c: Client) [2]i64 {
    for (c.sdk.features.items) |f| {
        if (std.mem.eql(u8, f.name(), "hmac")) {
            const feature: *sdk.HmacFeature = @ptrCast(@alignCast(f.ptr));
            return .{ feature.track.signed, feature.track.refused };
        }
    }
    return .{ -1, -1 };
}

fn direct(c: Client, method: []const u8, body: ?[]const u8, headers: ?Value) Value {
    const args = h.jo(&.{ .{ "method", h.vstr(method) }, .{ "path", h.vstr(PATH) } });
    if (body) |b| h.setp(args, "body", h.vstr(b));
    if (headers) |hv| h.setp(args, "headers", hv);
    return c.sdk.direct(args);
}

fn expect_ok(res: Value) !void {
    if (h.get_bool(res, "ok") orelse false) return;
    std.debug.print("expected ok, got: {s}\n", .{h.jsonify_compact(res)});
    return error.TestUnexpectedResult;
}

fn expect_counts(c: Client, signed: i64, refused: i64) !void {
    const got = counts(c);
    try testing.expectEqual(signed, got[0]);
    try testing.expectEqual(refused, got[1]);
}

fn hex(bytes: []const u8) []const u8 {
    const digits = "0123456789abcdef";
    const out = h.A().alloc(u8, bytes.len * 2) catch return "";
    for (bytes, 0..) |b, i| {
        out[2 * i] = digits[b >> 4];
        out[2 * i + 1] = digits[b & 0xf];
    }
    return out;
}

fn between(text: []const u8, start: []const u8, end: []const u8) []const u8 {
    const i = (std.mem.indexOf(u8, text, start) orelse return "") + start.len;
    const j = std.mem.indexOfPos(u8, text, i, end) orelse return "";
    return text[i..j];
}

// What std.crypto signs for a request the transport received, in the vendor's format.
fn verify(req: Sent) ![]const u8 {
    return verify_keyed(req, SECRET);
}

fn verify_keyed(req: Sent, secret: []const u8) ![]const u8 {
    const value = req.header("authorization") orelse return error.TestUnexpectedResult;
    const nonce = between(value, "nonce=\"", "\"");
    const timestamp = between(value, "timestamp=\"", "\"");
    const response = between(value, "response=\"", "\"");
    var bodyhash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(req.body orelse "", &bodyhash, .{});
    const rest = req.url[(std.mem.indexOf(u8, req.url, "://") orelse 0) + 3 ..];
    const from = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const to = std.mem.indexOfScalar(u8, rest, '?') orelse rest.len;
    const signed = std.fmt.allocPrint(h.A(), "{s} {s}\n{s}\n{s}\n\n{s}", .{
        req.method, rest[from..to], nonce, timestamp, hex(&bodyhash),
    }) catch "";
    var mac: [32]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signed, secret);
    try testing.expectEqualStrings(hex(&mac), response);
    return nonce;
}

fn strs(items: []const []const u8) Value {
    var vals: std.ArrayList(Value) = .empty;
    for (items) |item| vals.append(h.A(), h.vstr(item)) catch {};
    return h.ja(vals.items);
}

// The format the client's set signs with, which the signer reads.
fn held_format(c: Client) Value {
    const members = h.getp(sdk.option.auth_set(c.sdk.get_root_ctx()), "scheme");
    if (members == .array) for (members.array.data.items) |s| {
        if (str_is(h.getp(s, "kind"), "hmac")) return h.getp(s, "hmac");
    };
    return vnull();
}

// The client signing with the vendor's format, its sign and decode given.
fn signing_as(c: Client, sign: []const []const u8, decode: []const u8) void {
    const held = held_format(c);
    h.setp(held, "header", h.vstr("authorization"));
    h.setp(held, "value", strs(&VENDOR_VALUE));
    h.setp(held, "sign", strs(sign));
    h.setp(held, "digest", h.vstr("sha256"));
    h.setp(held, "decode", h.vstr(decode));
    h.setp(held, "output", h.vstr("hex"));
    h.setp(held, "body", h.jo(&.{ .{ "digest", h.vstr("sha256") }, .{ "output", h.vstr("hex") } }));
    h.setp(held, "nonce", h.jo(&.{ .{ "bytes", h.vnum(32) }, .{ "output", h.vstr("hex") } }));
    h.setp(held, "time", h.vstr("unix"));
    h.setp(held, "path", h.vstr("path"));
}

// The fetcher beneath which the request reaches the signer untyped.
const Untyped = struct {
    var inner: sdk.Fetcher = undefined;

    fn call(_: *anyopaque, ctx: *sdk.Context, url: []const u8, fetchdef: Value) h.E!Value {
        const def = h.omap();
        if (fetchdef == .object) {
            var it = fetchdef.object.iterator();
            while (it.next()) |kv| h.setp(def, kv.key_ptr.*, kv.value_ptr.*);
        }
        const headers = h.omap();
        const given = h.getp(fetchdef, "headers");
        if (given == .object) {
            var it = given.object.iterator();
            while (it.next()) |kv| {
                if (!std.ascii.eqlIgnoreCase(kv.key_ptr.*, "content-type")) h.setp(headers, kv.key_ptr.*, kv.value_ptr.*);
            }
        }
        h.setp(def, "headers", headers);
        return inner.invoke(ctx, url, def);
    }
};

// ---- the entity driver --------------------------------------------------------

const OPS = [_][]const u8{ "create", "list", "load", "patch", "remove", "update" };

// Enough for a loop over the client's declarations where the API has thousands of entities.
const EVAL_BRANCHES = 100_000;

const Target = struct {
    accessor: []const u8,
    op: []const u8,
    match: Value,
};

fn is_accessor(comptime name: []const u8) bool {
    const F = @TypeOf(@field(sdk.SDK, name));
    const fi = @typeInfo(F);
    if (fi != .@"fn") return false;
    const params = fi.@"fn".params;
    if (params.len != 2 or params[0].type != *sdk.SDK or params[1].type != Value) return false;
    const R = fi.@"fn".return_type orelse return false;
    if (@typeInfo(R) != .pointer) return false;
    const E = @typeInfo(R).pointer.child;
    return @typeInfo(E) == .@"struct" and @hasDecl(E, "asEntity");
}

fn accessors() [][]const u8 {
    @setEvalBranchQuota(EVAL_BRANCHES);
    var out: std.ArrayList([]const u8) = .empty;
    inline for (@typeInfo(sdk.SDK).@"struct".decls) |d| {
        if (comptime is_accessor(d.name)) out.append(h.A(), d.name) catch {};
    }
    std.mem.sort([]const u8, out.items, {}, str_less);
    return out.items;
}

fn str_less(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn entity_name(c: Client, accessor: []const u8) []const u8 {
    @setEvalBranchQuota(EVAL_BRANCHES);
    inline for (@typeInfo(sdk.SDK).@"struct".decls) |d| {
        if (comptime is_accessor(d.name)) {
            if (std.mem.eql(u8, d.name, accessor)) return @field(sdk.SDK, d.name)(c.sdk, vnull()).name;
        }
    }
    return "";
}

// The op's error, or null when it completed.
fn call(c: Client, t: Target) ?*sdk.ProjectNameError {
    @setEvalBranchQuota(EVAL_BRANCHES);
    inline for (@typeInfo(sdk.SDK).@"struct".decls) |d| {
        if (comptime is_accessor(d.name)) {
            if (std.mem.eql(u8, d.name, t.accessor)) {
                const ent = @field(sdk.SDK, d.name)(c.sdk, vnull());
                const E = @typeInfo(@TypeOf(ent)).pointer.child;
                inline for (OPS) |op| {
                    if (@hasDecl(E, op) and std.mem.eql(u8, op, t.op)) {
                        return switch (@field(E, op)(ent, h.clone(t.match), vnull())) {
                            .err => |e| e,
                            .ok => null,
                        };
                    }
                }
            }
        }
    }
    return sdk.ProjectNameError.make("no_op", "no such op");
}

fn is_named(only: ?[]const []const u8, op: []const u8) bool {
    for (only orelse return true) |n| {
        if (std.mem.eql(u8, n, op)) return true;
    }
    return false;
}

// The first operation, of those named, that completes against a plain 200:
// with no arguments, else with every path parameter its points declare. Where
// none does, nothing tried of what the config declares fails the search.
fn usable_op(only: ?[]const []const u8) !?Target {
    const entities = h.getp(sdk.make_config(), "entity");
    var tried = false;
    for (accessors()) |accessor| {
        const probe = try client(.{ .feature = h.omap() });
        const opdefs = h.getp(h.getp(entities, entity_name(probe, accessor)), "op");
        if (opdefs != .object) continue;
        for (OPS) |op| {
            const opdef = h.getp(opdefs, op);
            if (!is_named(only, op) or opdef != .object) continue;
            const filled = h.omap();
            const points = h.getp(opdef, "points");
            if (points == .array) {
                for (points.array.data.items) |point| {
                    const params = h.getpath(&.{ "args", "params" }, point);
                    if (params != .array) continue;
                    for (params.array.data.items) |p| {
                        if (h.get_str(p, "name")) |name| h.setp(filled, name, h.vstr("p1"));
                    }
                }
            }
            for ([_]Value{ h.omap(), filled }) |match| {
                const target = Target{ .accessor = accessor, .op = op, .match = match };
                const err = call(try client(.{ .feature = h.omap() }), target) orelse return target;
                tried = tried or !std.mem.eql(u8, "no_op", err.code);
            }
        }
    }
    if (!tried and entities == .object) {
        var it = entities.object.iterator();
        while (it.next()) |kv| {
            for (OPS) |op| {
                if (is_named(only, op) and h.getp(h.getp(kv.value_ptr.*, "op"), op) == .object) {
                    std.debug.print("\nthe search tried none of the operations this SDK declares\n", .{});
                    return error.NothingTried;
                }
            }
        }
    }
    return null;
}

// ---- diagnostics ---------------------------------------------------------------

const Records = struct {
    items: std.ArrayList(Value) = .empty,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Records = @ptrCast(@alignCast(p));
        self.items.append(h.A(), arg) catch {};
        return vnull();
    }
};

// ---- the suite -------------------------------------------------------------------

test "a GET is signed as the vendor example is" {
    if (!vendor()) return error.SkipZigTest;
    const c = try client(.{});
    try expect_ok(direct(c, "GET", null, null));
    try testing.expectEqualStrings(HEADER, c.wire.sent.items[0].header("authorization") orelse "");
    try expect_counts(c, 1, 0);
}

test "a POST hashes its body exactly as sent" {
    if (!vendor()) return error.SkipZigTest;
    const c = try client(.{});
    try expect_ok(direct(c, "POST", POSTED_BODY, null));
    try testing.expectEqualStrings(POSTED_BODY, c.wire.sent.items[0].body orelse "");
    try testing.expectEqualStrings(POSTED_HEADER, c.wire.sent.items[0].header("authorization") orelse "");

    for ([_]Value{ h.vnum(42), h.vfloat(2.5), h.vbool(true), h.vbool(false) }, [_][]const u8{ "42", "2.5", "true", "false" }) |body, text| {
        const each = try client(.{});
        try expect_ok(each.sdk.direct(h.jo(&.{
            .{ "method", h.vstr("POST") }, .{ "path", h.vstr(PATH) }, .{ "body", body },
        })));
        try testing.expectEqualStrings(text, each.wire.sent.items[0].body orelse "");
        _ = try verify(each.wire.sent.items[0]);
    }
}

test "an untyped body is signed with the type it is sent with" {
    if (!has_scheme()) return;
    const c = try client(.{});
    signing_as(c, &.{ "", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", "" }, "utf8");
    // The request reaches the signer untyped, whatever this SDK's default headers say.
    const util = c.sdk.get_root_ctx().util();
    Untyped.inner = util.fetcher;
    util.fetcher = .{ .ctx = @ptrCast(util), .call = Untyped.call };
    try expect_ok(direct(c, "POST", POSTED_BODY, null));
    // No transport here adds a type of its own, so none is signed or sent.
    const sent = c.wire.sent.items[0];
    try testing.expect(null == sent.header("content-type"));
    const signed = std.fmt.allocPrint(h.A(), "POST {s}\n\n{s}\n{d}", .{ PATH, NONCE, NOW }) catch "";
    var mac: [32]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, signed, SECRET);
    try testing.expectEqualStrings(hex(&mac), between(sent.header("authorization") orelse "", "response=\"", "\""));
}

test "a hex key signs as the bytes it spells" {
    if (!has_scheme()) return;
    var headers: [2][]const u8 = undefined;
    for ([_][2][]const u8{ .{ "Jefe", "utf8" }, .{ "4a656665", "hex" } }, 0..) |pair, i| {
        const c = try client(.{ .secret = pair[0] });
        signing_as(c, &VENDOR_SIGN, pair[1]);
        try expect_ok(direct(c, "GET", null, null));
        try expect_counts(c, 1, 0);
        _ = try verify_keyed(c.wire.sent.items[0], "Jefe");
        headers[i] = c.wire.sent.items[0].header("authorization") orelse "";
    }
    try testing.expectEqualStrings(headers[0], headers[1]);
}

test "the signing primitive meets RFC 4231 test case 2" {
    const mac = sdk.HmacFeature.mac;
    try testing.expectEqualStrings(RFC4231_SHA256, hex(mac("sha256", RFC4231_KEY, RFC4231_DATA)));
    try testing.expectEqualStrings(RFC4231_SHA512, hex(mac("sha512", RFC4231_KEY, RFC4231_DATA)));
}

test "a retry is signed afresh, wherever hmac is activated" {
    if (!has_scheme() or !need("retry")) return error.SkipZigTest;
    const retry = [_]h.Pair{ .{ "delay", h.jo(&.{.{ "min", h.vnum(1) }}) }, .{ "jitter", h.vbool(false) } };
    const orders = [_]Value{
        feature_list(&.{ entry("hmac", &.{}), entry("retry", &retry) }),
        feature_list(&.{ entry("retry", &retry), entry("hmac", &.{}) }),
    };
    for (orders) |feature| {
        const c = try client(.{ .feature = feature, .statuses = &.{ 503, 200 }, .nonce = false });
        try expect_ok(direct(c, "GET", null, null));
        const sent = c.wire.sent.items;
        try testing.expectEqual(@as(usize, 2), sent.len);
        const first = sent[0].header(sign_header()) orelse "";
        const second = sent[1].header(sign_header()) orelse "";
        try testing.expect(!std.mem.eql(u8, first, second));
        if (vendor()) {
            try testing.expect(!std.mem.eql(u8, try verify(sent[0]), try verify(sent[1])));
        }
        try expect_counts(c, 2, 0);
    }
}

const HOME = "http://127.0.0.1:8401";
const AWAY = "http://127.0.0.1:8402";

// This SDK ships no transport for a listener to answer, so the supplied fetch
// answers for both origins, home and away, recording what it is sent.
const Chain = struct {
    wire: Wire = .{},

    fn call(p: *anyopaque, gpa: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Chain = @ptrCast(@alignCast(p));
        const answer = try Wire.call(&self.wire, gpa, arg);
        const items = if (arg == .array) arg.array.data.items else &[_]Value{};
        const url: []const u8 = if (1 <= items.len and items[0] == .string) items[0].string else "";
        const to: ?[]const u8 = if (std.mem.eql(u8, url, HOME ++ "/first")) AWAY ++ "/second" else if (std.mem.eql(u8, url, AWAY ++ "/second")) "/third" else if (std.mem.eql(u8, url, AWAY ++ "/third")) HOME ++ "/fourth" else null;
        if (to) |location| {
            h.setp(answer, "status", h.vnum(307));
            h.setp(answer, "headers", h.jo(&.{.{ "location", h.vstr(location) }}));
        }
        return answer;
    }
};

// A read transfer is the request whose redirects the SDK follows itself.
test "a redirect chain that has left its first origin is never signed again" {
    if (!has_scheme()) return error.SkipZigTest;
    const chain = h.A().create(Chain) catch unreachable;
    chain.* = .{};
    const auth = h.omap();
    const name = h.getp(scheme(), "name");
    if (name == .string) h.setp(auth, "scheme", name);
    const c: Client = switch (sdk.SDK.new(fh.at_path(fh.bound(h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(false) }}) },
        .{ "base", h.vstr(HOME) },
        .{ "path", h.jo(&.{ .{ "prefix", h.vstr("") }, .{ "suffix", h.vstr("") } }) },
        .{ "allow", h.jo(&.{.{ "op", h.ja(&.{ h.vstr("direct"), h.vstr("graphql") }) }}) },
        .{ "auth", auth },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(chain), Chain.call) }}) },
        .{ "feature", hmac_on() },
    }), APIKEY, SECRET)))) {
        .ok => |s| .{ .sdk = s, .wire = &chain.wire },
        .err => |e| {
            std.debug.print("the client could not be constructed: {s}: {s}\n", .{ e.code, e.msg });
            return error.TestUnexpectedResult;
        },
    };
    signing_as(c, &VENDOR_SIGN, "utf8");
    try expect_ok(c.sdk.direct(h.jo(&.{
        .{ "method", h.vstr("GET") },
        .{ "path", h.vstr("/first") },
        .{ "ctrl", h.jo(&.{.{ "transfer", h.jo(&.{.{ "direction", h.vstr("read") }}) }}) },
    })));
    const sent = c.wire.sent.items;
    const asked = [_][]const u8{ HOME ++ "/first", AWAY ++ "/second", AWAY ++ "/third", HOME ++ "/fourth" };
    try testing.expectEqual(asked.len, sent.len);
    for (asked, sent) |url, req| try testing.expectEqualStrings(url, req.url);
    _ = try verify(sent[0]);
    for (sent[1..]) |req| {
        if (req.header("authorization")) |_| {
            std.debug.print("{s} carries a signature\n", .{req.url});
            return error.TestUnexpectedResult;
        }
    }
    try expect_counts(c, 1, 0);
}

test "a retried write keeps its idempotency key and is signed afresh" {
    if (!has_scheme() or !need("retry") or !need("idempotency")) return error.SkipZigTest;
    const write = try usable_op(&.{ "create", "update", "remove" }) orelse {
        std.debug.print("\n  SKIP hmac: no write of this SDK completes against a plain 200\n", .{});
        return error.SkipZigTest;
    };
    const c = try client(.{ .statuses = &.{ 503, 200 }, .nonce = false, .feature = feature_list(&.{
        entry("idempotency", &.{}),
        entry("retry", &.{ .{ "delay", h.jo(&.{.{ "min", h.vnum(1) }}) }, .{ "jitter", h.vbool(false) } }),
        entry("hmac", &.{}),
    }) });
    _ = call(c, write);
    const sent = c.wire.sent.items;
    try testing.expectEqual(@as(usize, 2), sent.len);
    const key = sent[0].header("Idempotency-Key") orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(key, sent[1].header("Idempotency-Key") orelse "");
    try testing.expect(!std.mem.eql(u8, sent[0].header(sign_header()) orelse "", sent[1].header(sign_header()) orelse ""));
}

test "a response served from the cache is never signed" {
    if (!has_scheme() or !need("cache")) return error.SkipZigTest;
    const c = try client(.{ .feature = feature_list(&.{
        entry("cache", &.{.{ "ttl", h.vnum(10000) }}),
        entry("hmac", &.{}),
    }) });
    _ = direct(c, "GET", null, null);
    _ = direct(c, "GET", null, null);
    try testing.expectEqual(@as(usize, 1), c.wire.sent.items.len);
    try expect_counts(c, 1, 0);
}

test "a multipart body is refused, naming it, before it is sent" {
    if (!has_scheme()) return error.SkipZigTest;
    if (!hashes()) {
        std.debug.print("\n  SKIP hmac: this SDK's hmac scheme does not hash the body\n", .{});
        return error.SkipZigTest;
    }
    const c = try client(.{});
    const res = direct(c, "POST", "--x--", h.jo(&.{.{ "content-type", h.vstr("multipart/form-data; boundary=x") }}));
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    const msg = h.get_str(res, "err") orelse "";
    if (std.mem.indexOf(u8, msg, "a multipart body") == null) {
        std.debug.print("expected the refusal to name the body, got: {s}\n", .{msg});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 0), c.wire.sent.items.len);
    try expect_counts(c, 0, 1);

    // A function body, as a body plan hands the transport: never read here.
    var reads: usize = 0;
    const streamed = try client(.{});
    const args = h.jo(&.{ .{ "method", h.vstr("PUT") }, .{ "path", h.vstr(PATH) } });
    h.setp(args, "body", h.callable(@ptrCast(&reads), UnreadBody.call));
    const sres = streamed.sdk.direct(args);
    try testing.expect(!(h.get_bool(sres, "ok") orelse true));
    const smsg = h.get_str(sres, "err") orelse "";
    if (std.mem.indexOf(u8, smsg, "a stream body") == null) {
        std.debug.print("expected the refusal to name the stream body, got: {s}\n", .{smsg});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 0), streamed.wire.sent.items.len);
    try testing.expectEqual(@as(usize, 0), reads);
    try expect_counts(streamed, 0, 1);
}

const UnreadBody = struct {
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const reads: *usize = @ptrCast(@alignCast(p));
        reads.* += 1;
        return h.vstr("");
    }
};

test "the time and nonce options are read in test mode only" {
    if (!has_scheme()) return error.SkipZigTest;
    const first = try client(.{});
    const second = try client(.{});
    _ = direct(first, "GET", null, null);
    _ = direct(second, "GET", null, null);
    const one = first.wire.sent.items[0].header(sign_header()) orelse "";
    try testing.expectEqualStrings(one, second.wire.sent.items[0].header(sign_header()) orelse "");

    const live = try client(.{ .testmode = false });
    _ = direct(live, "GET", null, null);
    const other = live.wire.sent.items[0].header(sign_header()) orelse "";
    try testing.expect(!std.mem.eql(u8, one, other));
    try testing.expect(std.mem.indexOf(u8, other, NONCE) == null);
}

test "a test client without its credentials is sent unsigned" {
    if (!has_scheme()) return error.SkipZigTest;
    const c = try client(.{ .id = "", .secret = "" });
    try expect_ok(direct(c, "GET", null, null));
    try testing.expect(c.wire.sent.items[0].header(sign_header()) == null);
    try expect_counts(c, 0, 0);
}

// Switched off by name: an empty map keeps a model default that turns it on.
// Where the project requires the credential the client is refused; else it
// sends the request unsigned, and the refusal names the feature.
test "a live client of the scheme without the feature is refused only where its credential is required" {
    if (!has_scheme()) return error.SkipZigTest;
    const off = h.jo(&.{.{ "hmac", h.jo(&.{.{ "active", h.vbool(false) }}) }});
    if (required()) {
        switch (build(.{ .testmode = false, .feature = off })) {
            .ok => return error.TestUnexpectedResult,
            .err => |e| {
                const text = std.fmt.allocPrint(h.A(), "{s} {s}", .{ e.code, e.msg }) catch "";
                try testing.expect(std.mem.indexOf(u8, text, "hmac_inactive") != null or
                    std.mem.indexOf(u8, text, "signs every request") != null);
            },
        }
        return;
    }
    const c = try client(.{ .testmode = false, .feature = off, .statuses = &.{401} });
    const utility = c.sdk.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{
        .opname = "list",
        .point = h.jo(&.{
            .{ "parts", h.olist() },
            .{ "args", h.jo(&.{.{ "params", h.olist() }}) },
            .{ "params", h.olist() },
            .{ "alias", h.omap() },
            .{ "transform", h.omap() },
        }),
    }, c.sdk.get_root_ctx());
    _ = try utility.make_spec(ctx);
    _ = try utility.make_request(ctx);
    _ = try utility.make_response(ctx);
    try testing.expectEqual(@as(usize, 1), c.wire.sent.items.len);
    try testing.expect(c.wire.sent.items[0].header(sign_header()) == null);
    const res = ctx.result orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(i64, 401), res.status);
    const e = res.err orelse return error.TestUnexpectedResult;
    if (!std.mem.endsWith(u8, e.msg, ": the hmac feature is not active")) std.debug.print("{s}\n", .{e.msg});
    try testing.expect(std.mem.endsWith(u8, e.msg, ": the hmac feature is not active"));
    std.debug.print("hmac: a client without the feature constructed and its 401 named the feature\n", .{});
}

test "neither a credential nor a signature reaches a diagnostic" {
    if (!has_scheme()) return error.SkipZigTest;
    const canary = [_][]const u8{ "CANARY-ID-r4t7y1u3i9", "CANARY-SECRET-o2p5a8s1d4" };
    var forms: std.ArrayList([]const u8) = .empty;
    for (canary) |v| {
        const enc = std.base64.standard.Encoder;
        const buf = h.A().alloc(u8, enc.calcSize(v.len)) catch unreachable;
        // A canary of letters, digits and hyphens is its own URL encoding.
        forms.appendSlice(h.A(), &.{ v, enc.encode(buf, v) }) catch {};
    }
    const records = h.A().create(Records) catch unreachable;
    records.* = .{};
    const sink = h.callable(@ptrCast(records), Records.call);
    const feature = hmac_on();
    var diagnostics: usize = 0;
    if (h.getp(h.getp(sdk.make_config(), "feature"), "log") == .object) {
        h.setp(feature, "log", h.jo(&.{.{ "active", h.vbool(true) }}));
    }
    if (h.getp(h.getp(sdk.make_config(), "feature"), "debug") == .object) {
        h.setp(feature, "debug", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "trace", h.vbool(true) }, .{ "sink", sink } }));
        diagnostics += 1;
    }
    if (h.getp(h.getp(sdk.make_config(), "feature"), "audit") == .object) {
        h.setp(feature, "audit", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "sink", sink } }));
        diagnostics += 1;
    }
    if (h.getp(h.getp(sdk.make_config(), "feature"), "telemetry") == .object) {
        h.setp(feature, "telemetry", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "exporter", sink } }));
        diagnostics += 1;
    }

    // Each call is answered once with success and once with a failure.
    const op = try usable_op(null);
    const c = try client(.{ .id = canary[0], .secret = canary[1], .feature = feature, .statuses = &.{ 200, 401, 200, 401 } });
    var swept: std.ArrayList(u8) = .empty;
    if (op) |target| {
        for (0..2) |_| {
            if (call(c, target)) |e| {
                swept.appendSlice(h.A(), e.to_json()) catch {};
                swept.appendSlice(h.A(), e.to_string()) catch {};
            }
        }
    }
    for ([_]?[]const u8{ null, POSTED_BODY }) |body| {
        const res = direct(c, if (null == body) "GET" else "POST", body, null);
        swept.appendSlice(h.A(), h.jsonify_compact(res)) catch {};
    }
    std.debug.print("\nhmac: swept {d} operation call(s), 2 direct call(s)\n", .{@as(usize, if (null == op) 0 else 2)});

    const sent = c.wire.sent.items;
    try testing.expect(0 < sent.len);
    for (sent) |req| try testing.expect(req.header(sign_header()) != null);
    if (null != op and 0 < diagnostics) {
        try testing.expect(0 < records.items.items.len);
    }
    for (records.items.items) |rec| swept.appendSlice(h.A(), h.jsonify_compact(rec)) catch {};
    for (sent) |req| forms.append(h.A(), req.header(sign_header()).?) catch {};
    for (forms.items) |value| {
        if (std.mem.indexOf(u8, swept.items, value) != null) {
            std.debug.print("emitted: {s}\n", .{value});
            return error.TestUnexpectedResult;
        }
    }
}
