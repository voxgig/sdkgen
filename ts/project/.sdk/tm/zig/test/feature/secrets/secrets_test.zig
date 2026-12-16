// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the zig port of tm/ts/test/feature/secrets/Secrets.test.ts, following the
// go suite's shape (tm/go/test/feature/secrets/secrets_feature_test.go).
//
// The contract under test: the `apikey` OPTION keeps its exact old meaning
// and always wins, because the feature places it FIRST in the provider
// chain (a `memory` store named `options`) - explicit-beats-lookup falls
// out of sekreto's first-hit rule rather than from special-case logic. With
// the feature inactive nothing changes at all. With it active and the
// option unset, the chain supplies the credential instead.
//
// EVERY CLIENT HERE IS LIVE, and the thing counted is `system.fetch` - the
// real transport the whole fetcher chain ends at. That is deliberate, and
// it is the mistake this file exists to avoid: under `test_sdk` the test
// feature REPLACES the transport with its own in-memory mock, so a counter
// hung off `system.fetch` is never reached, and "no request was sent" would
// hold for a healthy SDK carrying no secrets feature at all. An assertion
// that cannot fail pins no rule. So each fail-closed case proves its own
// counter FIRST, with the same construction and a WORKING provider: one
// request must reach `system.fetch` carrying the resolved credential. Only
// then does a zero from the broken provider mean REFUSED rather than
// UNWIRED. And the refusal is matched on the PROVIDER'S OWN message, so an
// unrelated failure cannot stand in for fail-closed.
//
// BOTH WIRE PATHS. The entity pipeline is driven through a REAL generated
// entity op, found by comptime reflection over the client's accessors (the
// zig spelling of go's reflect-based driver), and the raw paths -
// `direct()` and `graphql()`, which run NO feature hooks - are driven too:
// for them the transport gate is the only place resolution can happen.
//
// NO ENVIRONMENT VARIABLES ARE SET. A zig test cannot set one for its own
// process without libc, so the `env` provider is exercised through the
// feature's `set_environ` seam with a map the test builds - the same seam a
// zig 0.16 application uses to hand in `init.environ_map` - and every other
// chain is a `memory` store or a scripted callable provider.
//
// This file lives in the test `feature/` container on purpose: build.zig
// names it only when the model activates `secrets`, alongside the feature
// source and the vendored library.
//
// ONE MODULE. A zig test module reaches only its own directory subtree, so
// this file cannot `@import("../../fh.zig")`; the small harness it needs is
// here, and the SDK is reached by module name.

const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;
const Value = sdk.Value;
const testing = std.testing;

const BASE = "http://secrets.test/api";

fn vnull() Value {
    return Value{ .null = {} };
}

// A route the call cannot fill is refused before the chain is consulted.
fn refusedBeforeChain(code: []const u8) bool {
    const codes = [_][]const u8{ "url_param_missing", "point_no_match", "point_action_required" };
    for (codes) |c| {
        if (std.mem.eql(u8, code, c)) return true;
    }
    return false;
}

// Every block runs only when the feature is in THIS SDK - build.zig lists
// this file only then, so this is belt and braces rather than a gate.
fn present() bool {
    const cfg = sdk.make_config();
    return h.getp(h.getp(cfg, "feature"), "secrets") == .object;
}

// Read from the config, never from a probe: an SDK whose config declares no
// auth places no credential, and these tests assert on the one it places.
fn placesCredential() bool {
    if (h.getp(h.getp(sdk.make_config(), "options"), "auth") == .object) return placesKey();
    std.debug.print("\n  SKIP secrets: this SDK's config declares no auth, so it places no credential\n", .{});
    return false;
}

// An SDK whose clients sign, and that declares no scheme to pin, places no key.
fn placesKey() bool {
    if (keyed(vnull()) != null) return true;
    std.debug.print("\n  SKIP secrets: {s}\n", .{UNKEYED});
    return false;
}

// fh.zig's keyed, which this module cannot import: where a client of these
// options would sign, they are pinned to the first declared scheme placing a
// key where the primary does; null where there is none.
const UNKEYED = "a client of these options signs, and this SDK declares no scheme " ++
    "placing a credential where its primary does";

fn placement(auth: Value) []const u8 {
    const in = h.get_str(auth, "in") orelse "";
    return if (0 == in.len) "header" else in;
}

fn keyed(opts: Value) ?Value {
    const given = h.omap();
    if (opts == .object) {
        var it = opts.object.iterator();
        while (it.next()) |kv| h.setp(given, kv.key_ptr.*, kv.value_ptr.*);
    }
    const scope = h.omap();
    for ([_][]const u8{ "auth", "server", "base" }) |key| {
        if (given.object.get(key)) |val| h.setp(scope, key, val);
    }
    const config = sdk.make_config();
    const schemes = h.getp(config, "schemes");
    if (schemes != .array) return given;
    const name = h.get_str(h.getp(sdk.test_sdk(vnull(), scope).options_map(), "auth"), "scheme") orelse return given;
    var signs = false;
    for (schemes.array.data.items) |s| {
        if (std.mem.eql(u8, h.get_str(s, "name") orelse "", name)) {
            signs = std.mem.eql(u8, h.get_str(s, "kind") orelse "", "hmac");
            break;
        }
    }
    if (!signs) return given;
    const primary = placement(h.getpath(&.{ "options", "auth" }, config));
    for (schemes.array.data.items) |s| {
        if (std.mem.eql(u8, h.get_str(s, "kind") orelse "", "hmac")) continue;
        if (!std.mem.eql(u8, placement(h.getp(s, "auth")), primary)) continue;
        const auth = h.omap();
        const was = h.getp(given, "auth");
        if (was == .object) {
            var it = was.object.iterator();
            while (it.next()) |kv| h.setp(auth, kv.key_ptr.*, kv.value_ptr.*);
        }
        h.setp(auth, "scheme", h.getp(s, "name"));
        h.setp(given, "auth", auth);
        return given;
    }
    return null;
}

// Where the API's scheme signs, each client is pinned to one placing a key.
fn keyed_or(opts: Value) Value {
    return keyed(opts) orelse opts;
}

// The header the credential travels in: the DEFAULT client's auth.name,
// lower-cased as prepare_auth sends it. Read from a default client because a
// test's `auth: null` leaves no name to read. Computed once.
var credheader: ?[]const u8 = null;

fn cred_header() []const u8 {
    if (credheader) |name| return name;
    const client = sdk.test_sdk(vnull(), keyed_or(vnull()));
    const name: []const u8 = switch (h.getpath(&.{ "auth", "name" }, client.options_map())) {
        .string => |s| if (s.len == 0) "authorization" else std.ascii.allocLowerString(h.A(), s) catch "authorization",
        else => "authorization",
    };
    credheader = name;
    return name;
}

// ---- the counted transport ---------------------------------------------

/// One recorded request, SNAPSHOT at the moment it was handed to the
/// transport. A snapshot, not the fetchdef itself: the fetchdef's headers
/// map is rewritten IN PLACE by the exchange retry, so a recorder that kept
/// the live map would report every earlier call as carrying the LAST token.
const Call = struct {
    url: []const u8,
    auth: ?[]const u8,
    values: []const u8 = "",
    body: ?[]const u8,
    redirect: ?[]const u8,
    ctype: ?[]const u8 = null,
    authz: ?[]const u8 = null,
};

/// A `system.fetch` that records every call it is handed, so "sent" is a
/// fact about the wire rather than about a mock somewhere up the chain. It
/// also plays the token endpoint for the exchange cases.
const Wire = struct {
    calls: std.ArrayList(Call) = .empty,
    /// One status per API call, the last repeating - so a case can say
    /// "401 then 200" without counting calls itself.
    apistatus: []const i64 = &.{200},
    /// The access tokens the token endpoint issues, in order.
    tokens: []const []const u8 = &.{ "ACCESS01", "ACCESS02", "ACCESS03" },
    tokenpath: []const u8 = "auth/token",
    tokenfield: []const u8 = "access_token",
    tokenstatus: []const i64 = &.{200},
    /// The expires_in each token answer states, when set.
    expires: ?i64 = null,
    issued: usize = 0,
    apicalls: usize = 0,

    fn new() *Wire {
        const w = h.A().create(Wire) catch unreachable;
        w.* = .{};
        return w;
    }

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Wire = @ptrCast(@alignCast(p));
        const url: []const u8 = if (arg == .array and 1 <= arg.array.data.items.len and arg.array.data.items[0] == .string)
            arg.array.data.items[0].string
        else
            "";
        const fetchdef: Value = if (arg == .array and 2 <= arg.array.data.items.len) arg.array.data.items[1] else vnull();
        const headers = h.getp(fetchdef, "headers");
        const auth: ?[]const u8 = if (h.get_str(headers, cred_header())) |a| (h.A().dupe(u8, a) catch a) else null;
        const body: ?[]const u8 = if (h.get_str(fetchdef, "body")) |b| (h.A().dupe(u8, b) catch b) else null;
        const redirect = h.get_str(fetchdef, "redirect");
        var values: std.ArrayList(u8) = .empty;
        if (headers == .object) {
            var it = headers.object.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.* == .string) {
                    values.appendSlice(h.A(), kv.value_ptr.*.string) catch {};
                    values.append(h.A(), '\n') catch {};
                }
            }
        }
        self.calls.append(h.A(), .{
            .url = h.A().dupe(u8, url) catch url,
            .auth = auth,
            .values = values.items,
            .body = body,
            .redirect = redirect,
            .ctype = h.get_str(headers, "content-type"),
            .authz = h.get_str(headers, "authorization"),
        }) catch {};

        const suffix = std.fmt.allocPrint(h.A(), "/{s}", .{self.tokenpath}) catch "/auth/token";
        if (std.mem.endsWith(u8, url, suffix)) {
            const token = self.tokens[@min(self.issued, self.tokens.len - 1)];
            const status = self.tokenstatus[@min(self.issued, self.tokenstatus.len - 1)];
            self.issued += 1;
            const answer = h.jo(&.{.{ self.tokenfield, h.vstr(token) }});
            if (self.expires) |seconds| h.setp(answer, "expires_in", h.vnum(seconds));
            return response(status, answer);
        }

        const status = self.apistatus[@min(self.apicalls, self.apistatus.len - 1)];
        self.apicalls += 1;
        return response(status, h.jo(&.{ .{ "ok", h.vbool(status < 400) }, .{ "id", h.vstr("s01") } }));
    }

    fn fetch_fn(self: *Wire) Value {
        return h.callable(@ptrCast(self), call);
    }

    /// The API calls (everything that was not the token endpoint).
    fn api(self: *Wire) []Call {
        var out: std.ArrayList(Call) = .empty;
        const suffix = std.fmt.allocPrint(h.A(), "/{s}", .{self.tokenpath}) catch "/auth/token";
        for (self.calls.items) |c| {
            if (!std.mem.endsWith(u8, c.url, suffix)) out.append(h.A(), c) catch {};
        }
        return out.items;
    }

    fn token_calls(self: *Wire) usize {
        return self.calls.items.len - self.api().len;
    }
};

fn response(status: i64, data: Value) Value {
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(if (status >= 400) "ERR" else "OK") },
        .{ "headers", h.omap() },
        .{ "json", h.json_thunk(data) },
        .{ "body", h.vstr("x") },
    });
}

// ---- a scripted provider ------------------------------------------------

/// A provider given as a callable (the feature's Value-shaped custom
/// provider seam): a string is a HIT, null a MISS, `{__err__}` an ERROR.
/// Scriptable per call, and it records every name it was asked.
const Scripted = struct {
    value: ?[]const u8 = null,
    err: ?[]const u8 = null,
    asked: usize = 0,
    names: std.ArrayList([]const u8) = .empty,

    fn new(value: ?[]const u8, err: ?[]const u8) *Scripted {
        const s = h.A().create(Scripted) catch unreachable;
        s.* = .{ .value = value, .err = err };
        return s;
    }

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Scripted = @ptrCast(@alignCast(p));
        self.asked += 1;
        if (arg == .string) self.names.append(h.A(), arg.string) catch {};
        if (self.err) |m| return h.jo(&.{.{ "__err__", h.vstr(m) }});
        if (self.value) |v| return h.vstr(v);
        return vnull();
    }

    fn fn_val(self: *Scripted) Value {
        return h.callable(@ptrCast(self), call);
    }
};

// ---- clients --------------------------------------------------------------

/// Feature options: `{ active: true, providers: [...], ...extra }`.
fn secrets_opts(providers: Value, extra: Value) Value {
    const fo = h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "providers", providers },
    });
    if (extra == .object) {
        var it = extra.object.iterator();
        while (it.next()) |kv| h.setp(fo, kv.key_ptr.*, kv.value_ptr.*);
    }
    return fo;
}

/// A LIVE client whose `system.fetch` is the wire, with the secrets feature
/// handed in through the `extend` seam - installed exactly once whether or
/// not the generated Config already registered it, so these tests hold in
/// any generated tree.
fn live_client(w: *Wire, sdkopts: Value) *sdk.SDK {
    const opts: Value = if (sdkopts == .object) sdkopts else h.omap();
    h.setp(opts, "base", h.vstr(BASE));
    h.setp(opts, "system", h.jo(&.{.{ "fetch", w.fetch_fn() }}));
    return sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok;
}

fn secrets_client(w: *Wire, sdkopts: Value, feature_opts: Value) *sdk.SDK {
    const opts: Value = if (sdkopts == .object) sdkopts else h.omap();
    h.setp(opts, "feature", h.jo(&.{.{ "secrets", feature_opts }}));
    return live_client(w, opts);
}

fn secrets_of(client: *sdk.SDK) ?*sdk.SecretsFeature {
    for (client.features.items) |f| {
        if (std.mem.eql(u8, f.name(), "secrets")) return @ptrCast(@alignCast(f.ptr));
    }
    return null;
}

fn count_named(client: *sdk.SDK, name: []const u8) usize {
    var n: usize = 0;
    for (client.features.items) |f| {
        if (std.mem.eql(u8, f.name(), name)) n += 1;
    }
    return n;
}

// The header value prepare_auth writes for a token, in the form the DEFAULT
// client's auth gives: under Basic the token is the key half of the encoded
// pair, and a prefix is space-joined.
fn credential(token: []const u8, secret: []const u8) []const u8 {
    const auth = h.getp(sdk.test_sdk(vnull(), keyed_or(vnull())).options_map(), "auth");
    const prefix: []const u8 = switch (h.getp(auth, "prefix")) {
        .string => |p| p,
        else => "",
    };
    const basic = switch (h.getp(auth, "basic")) {
        .bool => |b| b,
        else => false,
    };
    var value = token;
    if (basic) {
        const text = std.fmt.allocPrint(h.A(), "{s}:{s}", .{ token, secret }) catch token;
        const enc = std.base64.standard.Encoder;
        const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch unreachable;
        value = enc.encode(buf, text);
    }
    if (0 == prefix.len) return value;
    return std.fmt.allocPrint(h.A(), "{s} {s}", .{ prefix, value }) catch value;
}

fn paired_is(auth: ?[]const u8, token: []const u8, secret: []const u8) !void {
    const got = auth orelse "";
    const want = credential(token, secret);
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("expected the {s} header to carry {s} as {s}, got: {s}\n", .{ cred_header(), token, want, got });
        return error.TestUnexpectedResult;
    }
}

fn credential_is(auth: ?[]const u8, token: []const u8) !void {
    return paired_is(auth, token, "");
}

fn contains(text: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, text, needle) != null;
}

// ---- the entity driver ----------------------------------------------------

const Drive = struct {
    ran: bool,
    ok: bool,
    msg: []const u8,
};

/// Drive one REAL generated entity op through the pipeline. The client's
/// entity accessors are `pub fn <name>(self: *SDK, entopts: Value) *Ent`;
/// found by comptime reflection (the zig spelling of go's reflect-based
/// driver), and the first entity whose model op map declares `load` or
/// `list` is driven. `ran == false` means this SDK has no such entity.
fn drive_entity(client: *sdk.SDK) Drive {
    const cfg = sdk.make_config();
    const info = @typeInfo(sdk.SDK).@"struct";

    inline for (info.decls) |d| {
        const F = @TypeOf(@field(sdk.SDK, d.name));
        const fi = @typeInfo(F);
        if (fi == .@"fn") {
            const params = fi.@"fn".params;
            if (params.len == 2 and params[0].type == *sdk.SDK and params[1].type == Value) {
                if (fi.@"fn".return_type) |R| {
                    if (@typeInfo(R) == .pointer and @typeInfo(@typeInfo(R).pointer.child) == .@"struct" and
                        @hasDecl(@typeInfo(R).pointer.child, "load"))
                    {
                        const ent = @field(sdk.SDK, d.name)(client, vnull());
                        const ops = h.getpath(&.{ "entity", ent.name, "op" }, cfg);
                        // A call whose route it cannot fill is refused before
                        // the chain is consulted, so the next entity is tried.
                        if (h.getp(ops, "load") == .object) {
                            const res = ent.load(h.jo(&.{.{ "id", h.vstr("s01") }}), vnull());
                            switch (res) {
                                .err => |e| if (!refusedBeforeChain(e.code))
                                    return .{ .ran = true, .ok = false, .msg = e.msg },
                                .ok => return .{ .ran = true, .ok = true, .msg = "" },
                            }
                        } else if (h.getp(ops, "list") == .object) {
                            const res = ent.list(h.omap(), vnull());
                            switch (res) {
                                .err => |e| if (!refusedBeforeChain(e.code))
                                    return .{ .ran = true, .ok = false, .msg = e.msg },
                                .ok => return .{ .ran = true, .ok = true, .msg = "" },
                            }
                        }
                    }
                }
            }
        }
    }

    return .{ .ran = false, .ok = false, .msg = "" };
}

fn direct_probe(client: *sdk.SDK) Value {
    return client.direct(h.jo(&.{.{ "path", h.vstr("/probe") }}));
}

// ---- inactive --------------------------------------------------------------

test "secrets inactive: apikey option behaves exactly as before" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = live_client(w, h.jo(&.{ .{ "apikey", h.vstr("OPTKEY01") }, .{ "secret", h.vstr("PASS01") } }));
    // No feature options, no install: `extend` hands the feature in, but an
    // inactive feature installs nothing on the transport.
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.api().len == 1);
    try paired_is(w.api()[0].auth, "OPTKEY01", "PASS01");
}

test "secrets inactive: no apikey means no credential header" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = live_client(w, h.jo(&.{.{ "auth", vnull() }}));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 1);
    try testing.expect(w.api()[0].auth == null);
}

// ---- the chain ---------------------------------------------------------------

test "secrets active: apikey option still wins over the chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY01", null);
    const client = secrets_client(w, h.jo(&.{.{ "apikey", h.vstr("OPTKEY01") }}), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));

    const drove = drive_entity(client);
    if (!drove.ran) return error.SkipZigTest;
    try testing.expect(drove.ok);
    try testing.expect(w.api().len == 1);
    try credential_is(w.api()[0].auth, "OPTKEY01");

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    switch (sf.getfrom("options", "apikey")) {
        .ok => |v| try testing.expectEqualStrings("OPTKEY01", v),
        .err => |m| {
            std.debug.print("directed read failed: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    }
}

test "secrets active: an omitted apikey defers to the chain at the transport seam" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY02", null);
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;

    // Before any op, nothing has been resolved: resolution happens AT THE
    // TRANSPORT, not at construction.
    try testing.expectEqualStrings("", sf.credential());
    try testing.expect(chain.asked == 0);

    const drove = drive_entity(client);
    if (!drove.ran) return error.SkipZigTest;
    try testing.expect(drove.ok);
    try credential_is(w.api()[0].auth, "CHAINKEY02");
    try testing.expectEqualStrings("CHAINKEY02", sf.credential());

    // The options map is never written: the credential lives in feature
    // state and is injected on the wire.
    try testing.expectEqualStrings("", h.get_str(client.options_map(), "apikey") orelse "");
}

test "secrets active: the env provider reads the environment handed in" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var env = std.process.Environ.Map.init(h.A());
    try env.put("PROJECTENV_TEST_SECRETS_APIKEY", "ENVKEY01");
    sdk.SecretsFeature.set_environ(&env);
    defer sdk.SecretsFeature.set_environ(null);

    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{
        h.jo(&.{ .{ "kind", h.vstr("env") }, .{ "prefix", h.vstr("PROJECTENV_TEST_SECRETS_") } }),
    }), vnull()));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 1);
    try credential_is(w.api()[0].auth, "ENVKEY01");
}

test "secrets active: a memory spec map is decoded through sekreto's own specof" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{
        h.jo(&.{
            .{ "kind", h.vstr("memory") },
            .{ "name", h.vstr("literal") },
            .{ "values", h.jo(&.{.{ "APIKEY", h.vstr("MEMKEY01") }}) },
        }),
    }), vnull()));
    _ = direct_probe(client);
    try credential_is(w.api()[0].auth, "MEMKEY01");
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    switch (sf.getfrom("literal", "apikey")) {
        .ok => |v| try testing.expectEqualStrings("MEMKEY01", v),
        .err => return error.TestUnexpectedResult,
    }
}

test "secrets active: a miss everywhere leaves the header off" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new(null, null);
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));
    const drove = drive_entity(client);
    if (!drove.ran) return error.SkipZigTest;
    try testing.expect(drove.ok);
    try testing.expect(chain.asked == 1);
    // A MISS falls through: the request still goes out, unauthenticated.
    try testing.expect(w.api().len == 1);
    try testing.expect(w.api()[0].auth == null);
}

test "secrets active: a provider ERROR fails the entity op and nothing reaches the wire" {
    if (!present() or !placesCredential()) return error.SkipZigTest;

    // CONTROL FIRST, so the zero below is known to be observable at all.
    const control = Wire.new();
    const good = secrets_client(control, h.omap(), secrets_opts(h.ja(&.{Scripted.new("GOODKEY01", null).fn_val()}), vnull()));
    const cdrove = drive_entity(good);
    if (!cdrove.ran) return error.SkipZigTest;
    try testing.expect(cdrove.ok);
    try testing.expect(control.api().len == 1);
    try credential_is(control.api()[0].auth, "GOODKEY01");

    // THE RULE.
    const w = Wire.new();
    const broken = Scripted.new(null, "vault unreachable");
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{broken.fn_val()}), vnull()));
    const drove = drive_entity(client);
    try testing.expect(drove.ran);
    try testing.expect(!drove.ok);
    try testing.expect(broken.asked == 1);
    // The PROVIDER'S OWN message, and ZERO requests on the wire.
    try testing.expect(contains(drove.msg, "vault unreachable"));
    try testing.expect(w.api().len == 0);
}

test "secrets active: a provider ERROR fails direct() rather than sending" {
    if (!present() or !placesCredential()) return error.SkipZigTest;

    const control = Wire.new();
    const good = secrets_client(control, h.omap(), secrets_opts(h.ja(&.{Scripted.new("GOODKEY02", null).fn_val()}), vnull()));
    const cres = direct_probe(good);
    try testing.expect(h.get_bool(cres, "ok") orelse false);
    try testing.expect(control.api().len == 1);
    try credential_is(control.api()[0].auth, "GOODKEY02");

    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new(null, "vault unreachable").fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(res == .object);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", "vault unreachable"));
    try testing.expect(w.api().len == 0);
}

test "secrets active: a provider ERROR fails graphql() rather than sending" {
    if (!present() or !placesCredential()) return error.SkipZigTest;

    const control = Wire.new();
    const good = secrets_client(control, h.omap(), secrets_opts(h.ja(&.{Scripted.new("GOODKEY03", null).fn_val()}), vnull()));
    const cres = good.graphql("{ ok }", vnull(), vnull());
    try testing.expect(h.get_bool(cres, "ok") orelse false);
    try testing.expect(control.api().len == 1);
    try credential_is(control.api()[0].auth, "GOODKEY03");

    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new(null, "vault unreachable").fn_val()}), vnull()));
    const res = client.graphql("{ ok }", vnull(), vnull());
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", "vault unreachable"));
    try testing.expect(w.api().len == 0);
}

// FAIL CLOSED ON A CONSTRUCTION FAILURE. The chain a project configures can
// be wrong before a single lookup happens, and init cannot fail the client
// construction - so it HOLDS the error and the transport gate refuses to
// send. The entry pinned here is a bare kind name where a spec belongs: a
// switch without a fail-closed arm silently DROPS it, the chain gets SHORTER
// rather than broken, and every request goes out unauthenticated.
test "secrets active: a malformed providers entry fails closed, never dropped" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const notaprovider = "not a provider or a provider spec";

    // CONTROL FIRST.
    const control = Wire.new();
    const good = secrets_client(control, h.omap(), secrets_opts(h.ja(&.{Scripted.new("INITKEY01", null).fn_val()}), vnull()));
    const cres = direct_probe(good);
    try testing.expect(h.get_bool(cres, "ok") orelse false);
    try testing.expect(control.api().len == 1);
    try credential_is(control.api()[0].auth, "INITKEY01");

    // THE RULE: a kind NAME where a provider or spec belongs.
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{h.vstr("hashicorp")}), vnull()));

    // The feature must still be INSTALLED: a construction failure that
    // silently uninstalled it would be the same fail-open by another route.
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    try testing.expect(contains(sf.init_error() orelse "", notaprovider));

    // direct runs no feature hook at all, so the ONLY thing that can refuse
    // it is the transport gate - with sekreto's own message.
    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", notaprovider));
    try testing.expect(w.api().len == 0);

    // And the entity pipeline.
    const drove = drive_entity(client);
    if (drove.ran) {
        try testing.expect(!drove.ok);
        try testing.expect(contains(drove.msg, notaprovider));
    }
    try testing.expect(w.api().len == 0);
}

test "secrets active: an unknown provider kind is refused by name, fail-closed" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{
        h.jo(&.{.{ "kind", h.vstr("nosuchkind") }}),
    }), vnull()));
    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", "sekreto: unknown provider kind: nosuchkind"));
    try testing.expect(w.api().len == 0);
}

// A provider failure closes the gate; a later resolution that SUCCEEDS
// reopens it and the operation goes out with the FRESH credential - a failed
// resolution is never cached.
test "secrets active: the gate recovers after a transient provider failure" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const flaky = Scripted.new(null, "vault unreachable");
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{flaky.fn_val()}), vnull()));

    const first = direct_probe(client);
    try testing.expect(!(h.get_bool(first, "ok") orelse true));
    try testing.expect(w.api().len == 0);

    flaky.err = null;
    flaky.value = "FRESH01";

    const second = direct_probe(client);
    try testing.expect(h.get_bool(second, "ok") orelse false);
    try testing.expect(w.api().len == 1);
    try credential_is(w.api()[0].auth, "FRESH01");
}

test "secrets active: an uncached miss retracts a resolved credential" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const revocable = Scripted.new("REVOCABLE01", null);
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{revocable.fn_val()}), h.jo(&.{.{ "cache", h.vbool(false) }})));

    _ = direct_probe(client);
    try credential_is(w.api()[0].auth, "REVOCABLE01");

    revocable.value = null;
    _ = direct_probe(client);
    try testing.expect(w.api().len == 2);
    // After the chain reports a miss, the retracted credential must not go
    // out.
    try testing.expect(w.api()[1].auth == null);
}

test "secrets active: cache true asks the chain once, cache false every request" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const cached = Scripted.new("K", null);
    const cw = Wire.new();
    const cclient = secrets_client(cw, h.omap(), secrets_opts(h.ja(&.{cached.fn_val()}), vnull()));
    _ = direct_probe(cclient);
    _ = direct_probe(cclient);
    try testing.expect(cw.api().len == 2);
    try testing.expect(cached.asked == 1);

    const fresh = Scripted.new("K", null);
    const fw = Wire.new();
    const fclient = secrets_client(fw, h.omap(), secrets_opts(h.ja(&.{fresh.fn_val()}), h.jo(&.{.{ "cache", h.vbool(false) }})));
    _ = direct_probe(fclient);
    _ = direct_probe(fclient);
    try testing.expect(fw.api().len == 2);
    try testing.expect(fresh.asked == 2);
}

// `auth: null` - the documented way to disable auth outright, which
// prepare_auth honours before it ever reads the apikey. Pinned with an
// explicit apikey AND a resolving chain: nothing may reach the wire.
test "secrets active: auth null suppresses the credential, chain or no chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY03", null);
    const client = secrets_client(w, h.jo(&.{
        .{ "apikey", h.vstr("OPTKEY01") },
        .{ "auth", h.vnull() },
    }), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));

    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.api().len == 1);
    try testing.expect(w.api()[0].auth == null);

    // And options.auth survives validate as a PRESENT null, not a default.
    const opts = client.options_map();
    try testing.expect(opts == .object);
    const raw = opts.object.get("auth") orelse return error.TestUnexpectedResult;
    try testing.expect(raw == .null);
}

test "secrets active: a resolved key is placed as prepare_auth places it, the secret kept" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY05", null);
    const client = secrets_client(w, h.jo(&.{.{ "secret", h.vstr("PASS01") }}), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 1);
    try paired_is(w.api()[0].auth, "CHAINKEY05", "PASS01");
}

test "secrets active: the secret name is configurable" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("TOKEN01", null);
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{chain.fn_val()}), h.jo(&.{.{ "name", h.vstr("api.token") }})));
    _ = direct_probe(client);
    try credential_is(w.api()[0].auth, "TOKEN01");
    try testing.expect(chain.names.items.len == 1);
    try testing.expectEqualStrings("api.token", chain.names.items[0]);
}

test "secrets active: sekreto is live for arbitrary secrets and redaction" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{
        h.jo(&.{
            .{ "kind", h.vstr("memory") },
            .{ "values", h.jo(&.{ .{ "APIKEY", h.vstr("MEMKEY02") }, .{ "DB_PASS", h.vstr("hunter22") } }) },
        }),
    }), vnull()));
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;

    switch (sf.get("db.pass")) {
        .ok => |v| try testing.expectEqualStrings("hunter22", v),
        .err => return error.TestUnexpectedResult,
    }
    switch (sf.get("nope")) {
        .ok => return error.TestUnexpectedResult,
        .err => |m| try testing.expect(contains(m, "sekreto: unknown secret: nope")),
    }
    // Every value ever resolved is redactable.
    const redacted = sf.redact("pass=hunter22 key=MEMKEY02");
    try testing.expect(!contains(redacted, "hunter22"));
    try testing.expect(contains(redacted, "[redacted]"));
}

// The plugin VOCABULARY: a kind the model selected (Config_zig FeaturePlugins
// -> feature/secrets/plugins.zig) builds; one it did not is refused by name
// with sekreto's own "pass it in the plugins option" message. This test
// selects `hashicorp` (the `vault` group) against a closed loopback port: a
// selected kind fails CLOSED with a reach error, an unselected one fails
// closed at construction. Either way nothing reaches the wire.
test "secrets active: a selected plugin kind is in the SDK vocabulary" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{
        h.jo(&.{
            .{ "kind", h.vstr("hashicorp") },
            .{ "addr", h.vstr("http://127.0.0.1:9") },
            .{ "token", h.vstr("t") },
        }),
    }), vnull()));
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;

    if (sf.init_error()) |message| {
        // The vault group was not generated into this SDK: the kind is
        // refused BY NAME, and the suite says so rather than passing.
        try testing.expect(contains(message, "sekreto: unknown provider kind: hashicorp"));
        try testing.expect(contains(message, "pass it in the plugins option"));
        return error.SkipZigTest;
    }

    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", "sekreto: cannot reach http://127.0.0.1:9/"));
    try testing.expect(w.api().len == 0);
}

test "secrets: the extend seam installs a directly constructed feature exactly once" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new("K", null).fn_val()}), vnull()));
    try testing.expect(count_named(client, "secrets") == 1);
    // Whether Config registered it or extend supplied it, one wrapper: one
    // request reaches the wire per operation.
    _ = direct_probe(client);
    try testing.expect(w.api().len == 1);
}

// ---- the exchange ----------------------------------------------------------

fn exchange_opts(providers: Value, extra: Value) Value {
    const xo = h.jo(&.{.{ "active", h.vbool(true) }});
    if (extra == .object) {
        var it = extra.object.iterator();
        while (it.next()) |kv| h.setp(xo, kv.key_ptr.*, kv.value_ptr.*);
    }
    return secrets_opts(providers, h.jo(&.{
        .{ "name", h.vstr("refresh_token") },
        .{ "exchange", xo },
    }));
}

test "secrets exchange: the refresh token buys an access token, and the request carries it" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);

    try testing.expect(w.token_calls() == 1);
    try testing.expect(contains(w.calls.items[0].body orelse "", "\"refresh_token\":\"REFRESH01\""));
    try testing.expect(std.mem.endsWith(u8, w.calls.items[0].url, "/api/auth/token"));
    try testing.expectEqualStrings("manual", w.calls.items[0].redirect orelse "");
    try testing.expect(w.api().len == 1);
    try credential_is(w.api()[0].auth, "ACCESS01");
}

test "secrets exchange: one purchase serves many requests" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    _ = direct_probe(client);
    _ = direct_probe(client);
    try testing.expect(w.token_calls() == 1);
    try testing.expect(w.api().len == 3);
    try credential_is(w.api()[2].auth, "ACCESS01");
}

test "secrets exchange: a 401 buys another token and retries the SAME request" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.token_calls() == 2);
    try testing.expect(w.api().len == 2);
    try credential_is(w.api()[0].auth, "ACCESS01");
    try credential_is(w.api()[1].auth, "ACCESS02");
    try testing.expectEqualStrings(w.api()[0].url, w.api()[1].url);
}

test "secrets exchange: a token bought on a refusal is placed as prepare_auth places it" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    const client = secrets_client(w, h.jo(&.{.{ "secret", h.vstr("PASS01") }}), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 2);
    try paired_is(w.api()[0].auth, "ACCESS01", "PASS01");
    try paired_is(w.api()[1].auth, "ACCESS02", "PASS01");
}

// Whichever scheme the client chose, and whatever it says of Basic, the
// re-placed token is what prepare_auth places with it as the credential.
test "secrets exchange: a token bought on a refusal is re-placed as prepare_auth places it for the same options" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    for ([_]bool{ false, true }) |basic| {
        const auth = if (basic) h.jo(&.{.{ "basic", h.vbool(true) }}) else h.omap();
        const w = Wire.new();
        w.apistatus = &.{ 401, 200 };
        const client = secrets_client(w, h.jo(&.{ .{ "secret", h.vstr("PASS01") }, .{ "auth", h.clone(auth) } }), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
        _ = direct_probe(client);
        try testing.expect(w.api().len == 2);

        const prepared = sdk.test_sdk(vnull(), keyed_or(h.jo(&.{
            .{ "apikey", h.vstr("ACCESS02") },
            .{ "secret", h.vstr("PASS01") },
            .{ "auth", h.clone(auth) },
        })));
        const fetchdef = try prepared.prepare(h.jo(&.{.{ "path", h.vstr("/") }}));
        const placed = h.get_str(h.getp(fetchdef, "headers"), cred_header()) orelse "";
        if (!std.mem.eql(u8, w.api()[1].auth orelse "", placed)) {
            std.debug.print("auth {s}: the re-placed token differs from prepare_auth's: {s} against {s}\n", .{
                h.jsonify_compact(auth), w.api()[1].auth orelse "", placed,
            });
            return error.TestUnexpectedResult;
        }
    }
}

// The refresh grant renews a token past its expires_in before it is sent, as
// the client grant does, and keeps one still in its life.
test "secrets exchange: a token past its expires_in is renewed before it is sent" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var w = Wire.new();
    w.expires = 3600;
    var client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    _ = direct_probe(client);
    try testing.expect(w.token_calls() == 1);

    w = Wire.new();
    w.expires = 1;
    client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    const before = w.token_calls();
    h.sleep_ms(1100);
    _ = direct_probe(client);
    const renewed = w.token_calls() - before;
    try testing.expect(0 < renewed);
    for (w.calls.items) |c| {
        if (!std.mem.endsWith(u8, c.url, "/auth/token")) continue;
        try testing.expect(contains(c.body orelse "", "\"refresh_token\":\"REFRESH01\""));
    }
    try testing.expect(w.api().len == 2);
    const want = try std.fmt.allocPrint(h.A(), "ACCESS0{d}", .{w.token_calls()});
    try credential_is(w.api()[1].auth, want);
    std.debug.print("\nsecrets: refresh grant renewed {d} token(s) on expiry\n", .{renewed});
}

// exchange.url is the token endpoint and path is not read, and a client cannot
// be built with a url that is not absolute http(s).
test "secrets exchange: exchange.url is the token endpoint, and one not absolute http(s) is refused" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const url = "https://auth.example.com/auth/token";
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), h.jo(&.{
        .{ "url", h.vstr(url) },
        .{ "path", h.vstr("not/here") },
    })));
    _ = direct_probe(client);
    try testing.expect(w.token_calls() == 1);
    for (w.calls.items) |c| {
        if (std.mem.endsWith(u8, c.url, "/auth/token")) try testing.expectEqualStrings(url, c.url);
    }
    try testing.expect(w.api().len == 1);
    try testing.expect(std.mem.startsWith(u8, w.api()[0].url, BASE ++ "/"));
    try credential_is(w.api()[0].auth, "ACCESS01");

    const bad = [_][]const u8{ "auth/token", "/auth/token", "ftp://auth.example.com/token", "https://", "auth.example.com/token", "http://?x" };
    var refused: usize = 0;
    for (bad) |b| {
        const opts = h.jo(&.{
            .{ "base", h.vstr(BASE) },
            .{ "system", h.jo(&.{.{ "fetch", Wire.new().fetch_fn() }}) },
            .{ "feature", h.jo(&.{.{ "secrets", exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), h.jo(&.{.{ "url", h.vstr(b) }})) }}) },
        });
        const msg: []const u8 = switch (sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()})) {
            .ok => "",
            .err => |e| e.msg,
        };
        const want = try std.fmt.allocPrint(h.A(), "url:{s}", .{b});
        if (!contains(msg, "feature.secrets") or !contains(msg, want)) {
            std.debug.print("\nexchange.url {s} was not refused at construction: {s}\n", .{ b, msg });
            return error.TestUnexpectedResult;
        }
        refused += 1;
    }
    std.debug.print("\nsecrets: exchange.url bought {d} token(s) at its endpoint, and construction refused {d} url(s)\n", .{ w.token_calls(), refused });
}

test "secrets exchange: the retry happens once, not in a loop" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{401};
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(h.to_int(h.getp(res, "status")) == 401);
    try testing.expect(w.api().len == 2);
    try testing.expect(w.token_calls() == 2);
}

test "secrets exchange: a status outside exchange.statuses is not an expiry" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{500};
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 1);
    try testing.expect(w.token_calls() == 1);
}

test "secrets exchange: statuses and field names are configurable" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{ 403, 200 };
    w.tokenpath = "oauth/refresh";
    w.tokenfield = "token";
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), h.jo(&.{
        .{ "statuses", h.ja(&.{h.vnum(403)}) },
        .{ "path", h.vstr("oauth/refresh") },
        .{ "request", h.vstr("grant") },
        .{ "response", h.vstr("token") },
    })));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.token_calls() == 2);
    try testing.expect(contains(w.calls.items[0].body orelse "", "\"grant\":\"REFRESH01\""));
    try credential_is(w.api()[1].auth, "ACCESS02");
}

test "secrets exchange: an explicit apikey is spent before anything is bought" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    const client = secrets_client(w, h.jo(&.{.{ "apikey", h.vstr("HELD01") }}), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    // The held token went out first, with NO purchase; its expiry bought one.
    try credential_is(w.api()[0].auth, "HELD01");
    try credential_is(w.api()[1].auth, "ACCESS01");
    try testing.expect(w.token_calls() == 1);
}

test "secrets exchange: an explicit exchange.refresh wins over the chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("CHAINREFRESH", null).fn_val()}), h.jo(&.{.{ "refresh", h.vstr("GIVENREFRESH") }})));
    _ = direct_probe(client);
    try testing.expect(contains(w.calls.items[0].body orelse "", "GIVENREFRESH"));
}

test "secrets exchange: no refresh token anywhere is an error, not an unauthenticated call" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new(null, null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", "secrets: no refresh token"));
    try testing.expect(w.calls.items.len == 0);
}

test "secrets exchange: a failing token endpoint surfaces the API refusal, not a spin" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{401};
    w.tokenstatus = &.{ 200, 500 };
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(h.to_int(h.getp(res, "status")) == 401);
    try testing.expect(h.get_str(res, "err") == null);
    try testing.expect(w.api().len == 1);
    try testing.expect(w.token_calls() == 2);
}

test "secrets exchange: auth null suppresses the credential, refusal or not" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{401};
    const client = secrets_client(w, h.jo(&.{.{ "auth", h.vnull() }}), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 1);
    try testing.expect(w.api()[0].auth == null);
    try testing.expect(w.token_calls() == 0);
}

test "secrets exchange: exchange off leaves the feature exactly as it was" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new("PLAINKEY01", null).fn_val()}), h.jo(&.{
        .{ "exchange", h.jo(&.{.{ "active", h.vbool(false) }}) },
    })));
    _ = direct_probe(client);
    try testing.expect(w.token_calls() == 0);
    try credential_is(w.api()[0].auth, "PLAINKEY01");
}

test "secrets exchange: test mode buys nothing and needs no token endpoint" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const opts = h.jo(&.{
        .{ "system", h.jo(&.{.{ "fetch", w.fetch_fn() }}) },
        .{ "feature", h.jo(&.{.{ "secrets", exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()) }}) },
    });
    const client = sdk.test_sdk(vnull(), keyed_or(opts));
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    _ = direct_probe(client);
    try testing.expectEqualStrings("test-access_token", sf.credential());
    try testing.expect(w.calls.items.len == 0);
}

// THE BUNDLED TRANSPORT OF LAST RESORT. With no `system.fetch`, the exchange
// uses the vendored sekreto plugins' own HTTP client. A closed loopback port
// answers with sekreto's own reach error, which proves the path is wired
// and that its failure is fail-closed - no request reaches the API.
test "secrets exchange: without system.fetch the bundled HTTP transport buys the token" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const opts = h.jo(&.{
        .{ "base", h.vstr("http://127.0.0.1:9/api") },
        .{ "feature", h.jo(&.{.{ "secrets", exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()) }}) },
    });
    const client = sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok;
    const res = direct_probe(client);
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    const msg = h.get_str(res, "err") orelse "";
    try testing.expect(contains(msg, "sekreto: cannot reach http://127.0.0.1:9/api/auth/token"));
}

// A loopback listener on its own thread. The origin's token path answers
// `moved`; every other request is logged as one line and answered with a
// token. `close` wakes the blocked accept with one connection, then joins.
const Listener = struct {
    threaded: std.Io.Threaded = .init_single_threaded,
    server: std.Io.net.Server = undefined,
    port: u16 = 0,
    moved: ?[]const u8 = null,
    stop: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,
    log: [2048]u8 = undefined,
    loglen: usize = 0,
    lines: usize = 0,

    fn open(moved: ?[]const u8) !*Listener {
        const l = try std.heap.page_allocator.create(Listener);
        l.* = .{ .moved = moved };
        const io = l.threaded.io();
        const addr = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        l.server = try addr.listen(io, .{});
        l.port = l.server.socket.address.getPort();
        l.thread = try std.Thread.spawn(.{}, serve, .{l});
        return l;
    }

    fn serve(l: *Listener) void {
        const io = l.threaded.io();
        while (true) {
            const stream = l.server.accept(io) catch continue;
            defer stream.close(io);
            if (l.stop.load(.seq_cst)) return;
            l.answer(io, stream) catch {};
        }
    }

    fn answer(l: *Listener, io: std.Io, stream: std.Io.net.Stream) !void {
        var rbuf: [4096]u8 = undefined;
        var wbuf: [512]u8 = undefined;
        var reader = stream.reader(io, &rbuf);
        var writer = stream.writer(io, &wbuf);
        var first_buf: [512]u8 = undefined;
        const taken = try reader.interface.takeDelimiterInclusive('\n');
        const first = first_buf[0..@min(first_buf.len, taken.len)];
        @memcpy(first, taken[0..first.len]);
        var words = std.mem.tokenizeScalar(u8, first, ' ');
        const method: []const u8 = words.next() orelse "";
        const target: []const u8 = words.next() orelse "";
        var size: usize = 0;
        while (true) {
            const line = std.mem.trimEnd(u8, try reader.interface.takeDelimiterInclusive('\n'), "\r\n");
            if (0 == line.len) break;
            if (std.ascii.startsWithIgnoreCase(line, "content-length:")) {
                size = std.fmt.parseInt(usize, std.mem.trim(u8, line[15..], " "), 10) catch 0;
            }
        }
        const body = try reader.interface.take(size);
        if (l.moved) |moved| {
            if (std.mem.eql(u8, target, "/api/auth/token")) {
                try writer.interface.writeAll(moved);
                try writer.interface.flush();
                return;
            }
        }
        const entry = std.fmt.bufPrint(l.log[l.loglen..], "{s} {s} {s}\n", .{ method, target, body }) catch "";
        l.loglen += entry.len;
        l.lines += 1;
        try writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" ++
            "Content-Length: 30\r\nConnection: close\r\n\r\n{\"access_token\":\"ELSEWHERE01\"}");
        try writer.interface.flush();
    }

    fn close(l: *Listener) void {
        const io = l.threaded.io();
        l.stop.store(true, .seq_cst);
        const addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", l.port) catch unreachable;
        if (addr.connect(io, .{ .mode = .stream })) |wake| wake.close(io) else |_| {}
        l.thread.join();
        l.server.deinit(io);
    }
};

// Real listeners and the bundled exchange client: a stub follows nothing.
test "secrets exchange: a redirect answering the exchange is a failure, and nothing follows it" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const Case = struct { status: i64, away: bool };
    const cases = [_]Case{
        .{ .status = 307, .away = true },
        .{ .status = 308, .away = true },
        .{ .status = 302, .away = true },
        .{ .status = 307, .away = false },
    };

    var refused: usize = 0;
    var followed: usize = 0;
    var allowed: std.ArrayList([]const u8) = .empty;

    for (cases) |c| {
        const other = try Listener.open(null);
        const location = if (c.away)
            try std.fmt.allocPrint(h.A(), "http://127.0.0.1:{d}/api/auth/token", .{other.port})
        else
            "/api/moved/token";
        const moved = try std.fmt.allocPrint(h.A(), "HTTP/1.1 {d} Moved\r\nLocation: {s}\r\n" ++
            "Content-Length: 0\r\nConnection: close\r\n\r\n", .{ c.status, location });
        const origin = try Listener.open(moved);

        const base = try std.fmt.allocPrint(h.A(), "http://127.0.0.1:{d}/api", .{origin.port});
        const opts = h.jo(&.{
            .{ "base", h.vstr(base) },
            .{ "feature", h.jo(&.{.{ "secrets", h.jo(&.{
                .{ "active", h.vbool(true) },
                .{ "name", h.vstr("refresh_token") },
                .{ "exchange", h.jo(&.{ .{ "active", h.vbool(true) }, .{ "refresh", h.vstr("REFRESH01") } }) },
            }) }}) },
        });
        const client = sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok;
        const res = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));

        origin.close();
        other.close();

        const msg = h.get_str(res, "err") orelse "";
        const want = try std.fmt.allocPrint(h.A(), "token exchange failed: {d} from {s}/auth/token", .{ c.status, base });
        const failed = !(h.get_bool(res, "ok") orelse true) and contains(msg, want);
        if (failed) refused += 1;
        followed += other.lines + origin.lines;
        if (!failed or 0 < other.lines or 0 < origin.lines) {
            try allowed.append(h.A(), try std.fmt.allocPrint(h.A(), "{d} to {s}: other origin got [{s}], origin got [{s}], ended: {s}", .{
                c.status, location, other.log[0..other.loglen], origin.log[0..origin.loglen], msg,
            }));
        }
    }

    std.debug.print("secrets: exchange refused {d} redirect(s), {d} followed\n", .{ refused, followed });
    for (allowed.items) |a| std.debug.print("redirect not refused: {s}\n", .{a});
    try testing.expect(0 == allowed.items.len);
    try testing.expect(cases.len == refused);
    try testing.expect(0 == followed);
}

// A supplied fetch answering the exchange with `status` to `location`, every
// other exchange URL with a token, and the API call with a record. It keeps
// each exchange request as "url method redirect body".
const Mover = struct {
    status: i64,
    location: []const u8,
    calls: std.ArrayList([]const u8) = .empty,
    elsewhere: usize = 0,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Mover = @ptrCast(@alignCast(p));
        const url: []const u8 = if (arg.array.data.items[0] == .string) arg.array.data.items[0].string else "";
        const fetchdef = arg.array.data.items[1];
        if (!std.mem.startsWith(u8, url, "http://api.test/")) self.elsewhere += 1;
        if (std.mem.endsWith(u8, url, "/api/thing")) return response(200, h.jo(&.{.{ "ok", h.vbool(true) }}));
        try self.calls.append(h.A(), try std.fmt.allocPrint(h.A(), "{s} {s} {s} {s}", .{
            url,
            h.get_str(fetchdef, "method") orelse "",
            h.get_str(fetchdef, "redirect") orelse "",
            h.get_str(fetchdef, "body") orelse "",
        }));
        if (!std.mem.eql(u8, url, "http://api.test/api/auth/token")) {
            return response(200, h.jo(&.{.{ "access_token", h.vstr("MOVED01") }}));
        }
        return h.jo(&.{
            .{ "status", h.vnum(self.status) },
            .{ "headers", h.jo(&.{.{ "location", h.vstr(self.location) }}) },
            .{ "body", h.vstr("") },
        });
    }
};

// A supplied fetch answering by a script of statuses, each answer with a
// cancel that counts its let-go. The first answer carries `location`.
const LetGo = struct {
    status: []const i64,
    location: []const u8 = "",
    seen: std.ArrayList([]const u8) = .empty,
    released: std.ArrayList(*usize) = .empty,

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const n: *usize = @ptrCast(@alignCast(p));
        n.* += 1;
        return vnull();
    }

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *LetGo = @ptrCast(@alignCast(p));
        const url: []const u8 = if (arg.array.data.items[0] == .string) arg.array.data.items[0].string else "";
        const n = @min(self.seen.items.len, self.status.len - 1);
        const path = if (std.mem.startsWith(u8, url, BASE)) url[BASE.len..] else url;
        try self.seen.append(h.A(), try std.fmt.allocPrint(h.A(), "{d} {s}", .{ self.status[n], path }));
        const count = try h.A().create(usize);
        count.* = 0;
        try self.released.append(h.A(), count);
        const out = response(self.status[n], h.jo(&.{.{ "access_token", h.vstr("ACCESS01") }}));
        if (0 == n and 0 < self.location.len) h.setp(out, "headers", h.jo(&.{.{ "location", h.vstr(self.location) }}));
        h.setp(out, "cancel", h.callable(@ptrCast(count), cancel));
        return out;
    }

    fn direct(self: *LetGo, feature_opts: Value, sdkopts: Value) []const u8 {
        const opts: Value = if (sdkopts == .object) sdkopts else h.omap();
        h.setp(opts, "base", h.vstr(BASE));
        h.setp(opts, "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(self), call) }}));
        h.setp(opts, "feature", h.jo(&.{.{ "secrets", feature_opts }}));
        _ = direct_probe(sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok);
        var out: std.ArrayList(u8) = .empty;
        for (self.seen.items, self.released.items, 0..) |s, c, i| {
            out.print(h.A(), "{s}{s}: {d}", .{ if (0 < i) ", " else "", s, c.* }) catch {};
        }
        return out.items;
    }
};

test "secrets exchange: an answer the feature does not hand on is let go, once" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var retried: LetGo = .{ .status = &.{ 200, 401, 200, 200 } };
    var refused: LetGo = .{ .status = &.{ 401, 500 } };
    var moved: LetGo = .{ .status = &.{ 307, 200, 200 }, .location = "/api/auth/moved" };
    const got = std.fmt.allocPrint(h.A(), "retried: {s}\nrefused: {s}\nmoved: {s}", .{
        retried.direct(exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()), vnull()),
        refused.direct(exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()), h.jo(&.{.{ "apikey", h.vstr("STALE01") }})),
        moved.direct(exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), h.jo(&.{.{ "redirect", h.vstr("same-origin") }})), vnull()),
    }) catch "";
    try testing.expectEqualStrings(
        \\retried: 200 /auth/token: 0, 401 /probe: 1, 200 /auth/token: 0, 200 /probe: 0
        \\refused: 401 /probe: 0, 500 /auth/token: 1
        \\moved: 307 /auth/token: 1, 200 /auth/moved: 0, 200 /probe: 0
    , got);
}

// Through the caller's system.fetch: the exchange's own client reports no
// Location, and the SDK has no live transport for the API call.
test "secrets exchange: with the option, a redirect on the exchange's own origin is followed, and no other" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const base = "http://api.test/api";
    const sent = " POST manual {\"refresh_token\":\"REFRESH01\"}";
    const asked = base ++ "/auth/token" ++ sent;
    // The request the exchange is asked again with, null when refused; a
    // Location of a query alone keeps the path that answered.
    const Case = struct { status: i64, location: []const u8, next: ?[]const u8 };
    const cases = [_]Case{
        .{ .status = 307, .location = "/api/moved/token", .next = base ++ "/moved/token" ++ sent },
        .{ .status = 308, .location = "http://api.test/api/moved/token", .next = base ++ "/moved/token" ++ sent },
        .{ .status = 307, .location = "?step=2", .next = base ++ "/auth/token?step=2" ++ sent },
        .{ .status = 307, .location = "http://other.test/api/auth/token", .next = null },
        .{ .status = 302, .location = "/api/moved/token", .next = null },
        .{ .status = 307, .location = "/api/auth/token", .next = null },
    };

    var followed: usize = 0;
    var refused: usize = 0;
    var elsewhere: usize = 0;
    var looped: usize = 0;
    var wrong: std.ArrayList([]const u8) = .empty;

    for (cases) |c| {
        const m = try h.A().create(Mover);
        m.* = .{ .status = c.status, .location = c.location };
        const opts = h.jo(&.{
            .{ "base", h.vstr(base) },
            .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(m), Mover.call) }}) },
            .{ "feature", h.jo(&.{.{ "secrets", h.jo(&.{
                .{ "active", h.vbool(true) },
                .{ "name", h.vstr("refresh_token") },
                .{ "exchange", h.jo(&.{
                    .{ "active", h.vbool(true) },
                    .{ "refresh", h.vstr("REFRESH01") },
                    .{ "redirect", h.vstr("same-origin") },
                }) },
            }) }}) },
        });
        const client = sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok;
        const res = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));

        const ok = h.get_bool(res, "ok") orelse false;
        const msg = h.get_str(res, "err") orelse "";
        const want = try std.fmt.allocPrint(h.A(), "token exchange failed: {d} from {s}/auth/token", .{ c.status, base });
        const loop = std.mem.eql(u8, c.location, "/api/auth/token");
        if (loop) looped = m.calls.items.len;
        elsewhere += m.elsewhere;

        const follows = null != c.next;
        var right = if (c.next) |next|
            ok and 2 == m.calls.items.len and std.mem.eql(u8, m.calls.items[1], next)
        else
            !ok and contains(msg, want) and 0 < m.calls.items.len and (loop or 1 == m.calls.items.len);
        for (m.calls.items, 0..) |seen, i| {
            if ((0 == i or !follows) and !std.mem.eql(u8, seen, asked)) right = false;
        }
        if (!right) {
            try wrong.append(h.A(), try std.fmt.allocPrint(h.A(), "{d} to {s}: {s} {d} call(s)", .{ c.status, c.location, msg, m.calls.items.len }));
        } else if (follows) {
            followed += 1;
        } else {
            refused += 1;
        }
    }

    std.debug.print("secrets: exchange opt-in followed {d} redirect(s) on its own origin, refused {d}, {d} elsewhere\n", .{ followed, refused, elsewhere });
    for (wrong.items) |w| std.debug.print("same-origin not as expected: {s}\n", .{w});
    try testing.expect(0 == wrong.items.len);
    try testing.expect(0 == elsewhere);
    try testing.expect(3 == followed);
    try testing.expect(3 == refused);
    // A redirect to itself is followed five times and no more.
    try testing.expect(6 == looped);
}

// ---- the client-credentials grant -------------------------------------------

const CLIENTID = "CLIENT01";
// Each half is form-encoded before the pair is joined: the colon, the slash
// and the space must not reach the Basic value as they are.
const CLIENTSECRET = "S3CR:ET/01 x";
const CLIENTPAIR = "CLIENT01:S3CR%3AET%2F01+x";
const GRANTFORM = "grant_type=client_credentials";

// A store of its own, so the options the caller set do not carry the pair.
const ClientStore = struct {
    var anchor: u8 = 0;

    fn call(_: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const name: []const u8 = if (arg == .string) arg.string else "";
        if (std.mem.eql(u8, name, "client.id")) return h.vstr(CLIENTID);
        if (std.mem.eql(u8, name, "client.secret")) return h.vstr(CLIENTSECRET);
        return vnull();
    }

    fn fn_val() Value {
        return h.callable(@ptrCast(&anchor), call);
    }
};

fn grant_opts(extra: Value, providers: Value) Value {
    const xo = h.jo(&.{ .{ "active", h.vbool(true) }, .{ "grant", h.vstr("client_credentials") } });
    if (extra == .object) {
        var it = extra.object.iterator();
        while (it.next()) |kv| h.setp(xo, kv.key_ptr.*, kv.value_ptr.*);
    }
    const chain = if (providers == .array) providers else h.ja(&.{ClientStore.fn_val()});
    return secrets_opts(chain, h.jo(&.{.{ "exchange", xo }}));
}

fn basic_of(pair: []const u8) []const u8 {
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(pair.len)) catch unreachable;
    return std.fmt.allocPrint(h.A(), "Basic {s}", .{enc.encode(buf, pair)}) catch unreachable;
}

// Every purchase was the grant: this form body, and the client's own Basic
// credentials. Answers how many there were.
fn granted(w: *Wire, body: []const u8, pair: []const u8) !usize {
    var n: usize = 0;
    for (w.calls.items) |c| {
        if (!std.mem.endsWith(u8, c.url, "/auth/token")) continue;
        try testing.expectEqualStrings("application/x-www-form-urlencoded", c.ctype orelse "");
        try testing.expectEqualStrings(basic_of(pair), c.authz orelse "");
        try testing.expectEqualStrings(body, c.body orelse "");
        try testing.expectEqualStrings("manual", c.redirect orelse "");
        n += 1;
    }
    return n;
}

test "secrets client credentials: the grant buys a token with the client's own credentials, renewed on a refusal and on expiry" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var bought: usize = 0;

    var w = Wire.new();
    var res = direct_probe(secrets_client(w, h.omap(), grant_opts(h.jo(&.{.{ "scope", h.vstr("payments:read accounts") }}), vnull())));
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.token_calls() == 1);
    bought += try granted(w, GRANTFORM ++ "&scope=payments%3Aread+accounts", CLIENTPAIR);
    try credential_is(w.api()[0].auth, "ACCESS01");

    w = Wire.new();
    w.expires = 3600;
    var client = secrets_client(w, h.omap(), grant_opts(vnull(), vnull()));
    _ = direct_probe(client);
    _ = direct_probe(client);
    try testing.expect(w.token_calls() == 1);
    bought += try granted(w, GRANTFORM, CLIENTPAIR);
    try credential_is(w.api()[1].auth, "ACCESS01");

    w = Wire.new();
    client = secrets_client(w, h.omap(), grant_opts(h.jo(&.{
        .{ "clientid", h.vstr("EXPLICITID01") },
        .{ "clientsecret", h.vstr("EXPLICITSECRET01") },
    }), vnull()));
    _ = direct_probe(client);
    bought += try granted(w, GRANTFORM, "EXPLICITID01:EXPLICITSECRET01");
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("EXPLICITID01", switch (sf.getfrom("options", "client.id")) {
        .ok => |v| v,
        .err => |m| m,
    });

    w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    res = direct_probe(secrets_client(w, h.omap(), grant_opts(vnull(), vnull())));
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.token_calls() == 2);
    try testing.expect(w.api().len == 2);
    try credential_is(w.api()[1].auth, "ACCESS02");
    bought += try granted(w, GRANTFORM, CLIENTPAIR);
    const refusal = w.token_calls() - 1;

    w = Wire.new();
    w.expires = 1;
    client = secrets_client(w, h.omap(), grant_opts(vnull(), vnull()));
    _ = direct_probe(client);
    h.sleep_ms(1100);
    _ = direct_probe(client);
    try testing.expect(w.token_calls() == 2);
    try testing.expect(w.api().len == 2);
    try credential_is(w.api()[1].auth, "ACCESS02");
    bought += try granted(w, GRANTFORM, CLIENTPAIR);
    const expiry = w.token_calls() - 1;

    w = Wire.new();
    res = direct_probe(secrets_client(w, h.omap(), grant_opts(vnull(), h.ja(&.{}))));
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    try testing.expect(contains(h.get_str(res, "err") orelse "", "no client credentials: the provider chain has no " ++
        "'client.id', and feature.secrets.exchange.clientid is unset"));
    try testing.expect(w.calls.items.len == 0);

    // No system.fetch: a supplied one is the caller's, and is not guarded.
    // Nothing listens on port 9, so a purchase the guard let through fails
    // there. The environment std captured at startup is swapped for one that
    // sets the flag.
    var getonly: usize = 0;
    const threaded = std.Io.Threaded.global_single_threaded;
    const saved = threaded.environ.process_environ;
    if (@TypeOf(saved.block) == std.process.Environ.PosixBlock) {
        const flagged = [_:null]?[*:0]const u8{"VOXGIG_GETONLY_GUARD=TRUE"};
        threaded.environ.process_environ = .{ .block = .{ .slice = &flagged } };
        defer threaded.environ.process_environ = saved;
        const opts = h.jo(&.{
            .{ "base", h.vstr("http://127.0.0.1:9/api") },
            .{ "feature", h.jo(&.{.{ "secrets", grant_opts(vnull(), vnull()) }}) },
        });
        res = direct_probe(sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok);
        try testing.expect(!(h.get_bool(res, "ok") orelse true));
        try testing.expect(contains(h.get_str(res, "err") orelse "", "[GET-ONLY GUARD] blocked POST /api/auth/token"));
        getonly += 1;
    }

    // Bought, refused, and the second purchase fails: the refusal is the
    // answer. Then the first purchase fails.
    w = Wire.new();
    w.apistatus = &.{401};
    w.tokenstatus = &.{ 200, 500 };
    client = secrets_client(w, h.omap(), grant_opts(vnull(), vnull()));
    const failed = direct_probe(client);
    try testing.expect(w.token_calls() == 2);
    try testing.expect(!(h.get_bool(failed, "ok") orelse true));
    const wb = Wire.new();
    wb.tokenstatus = &.{500};
    const broken = direct_probe(secrets_client(wb, h.omap(), grant_opts(vnull(), vnull())));
    try testing.expect(contains(h.get_str(broken, "err") orelse "", "token exchange failed: 500"));

    const basic = basic_of(CLIENTPAIR)["Basic ".len..];
    const said = std.fmt.allocPrint(h.A(), "id {s}, secret {s}, basic {s}", .{ CLIENTID, CLIENTSECRET, basic }) catch unreachable;
    const cleaned = client.get_utility().clean(client.get_root_ctx(), h.vstr(said));
    const surfaces = [_][]const u8{
        h.stringify(client.options_map()),
        h.stringify(failed),
        h.stringify(broken),
        h.stringify(cleaned),
    };
    var leaks: usize = 0;
    for (surfaces) |text| {
        for ([_][]const u8{ CLIENTID, CLIENTSECRET, basic }) |held| {
            if (contains(text, held)) {
                std.debug.print("a client credential was carried out: {s}\n", .{text});
                leaks += 1;
                break;
            }
        }
    }
    try testing.expect(leaks == 0);

    std.debug.print("\nsecrets: client credentials grant bought {d} token(s), renewed {d} on a refusal and {d} on expiry, refused {d} under GET-only, {d} leak(s)\n", .{
        bought, refusal, expiry, getonly, leaks,
    });
}

// ---- auth off ----------------------------------------------------------------

// Off by the config where it declares no auth, else by `auth: null`: either
// way the feature places no credential, buys no token and retries nothing.
fn carries(c: Call) bool {
    if (c.auth != null) return true;
    const secrets = [_][]const u8{ "OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01" };
    for (secrets) |secret| {
        if (contains(c.values, secret)) return true;
    }
    return false;
}

test "auth off: the feature places no credential and buys no token" {
    if (!present()) return error.SkipZigTest;
    const declared = h.getp(h.getp(sdk.make_config(), "options"), "auth") == .object;
    var sent: usize = 0;
    var credentials: usize = 0;
    var bought: usize = 0;

    var scenario: usize = 0;
    while (scenario < 3) : (scenario += 1) {
        const w = Wire.new();
        const sdkopts = h.omap();
        if (declared) h.setp(sdkopts, "auth", h.vnull());
        var fopts: Value = undefined;
        if (0 == scenario) {
            fopts = secrets_opts(h.ja(&.{Scripted.new("OFFKEY01", null).fn_val()}), vnull());
        } else if (1 == scenario) {
            h.setp(sdkopts, "apikey", h.vstr("OFFKEY02"));
            fopts = secrets_opts(h.ja(&.{}), vnull());
        } else {
            w.apistatus = &.{401};
            fopts = exchange_opts(h.ja(&.{Scripted.new("OFFREFRESH01", null).fn_val()}), vnull());
        }
        const client = secrets_client(w, sdkopts, fopts);
        _ = direct_probe(client);

        try testing.expect(w.api().len == 1);
        try testing.expect(w.token_calls() == 0);
        try testing.expect(!carries(w.api()[0]));
        const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings("", sf.credential());

        for (w.api()) |c| {
            if (carries(c)) credentials += 1;
        }
        sent += w.api().len;
        bought += w.token_calls();
    }

    std.debug.print("\nsecrets: auth off by {s}: {d} request(s), {d} credential(s), {d} token(s)\n", .{
        if (declared) "option" else "config", sent, credentials, bought,
    });
}

fn bare(msg: []const u8) bool {
    const at = "request: 401: ";
    const i = std.mem.indexOf(u8, msg, at) orelse return false;
    return std.mem.indexOfScalar(u8, msg[i + at.len ..], ':') == null;
}

// With the feature active the auth step leaves no mark, since the
// credential is placed later, at the transport: a refusal reads as the
// server sent it.
test "secrets active: a refusal reads bare with the feature active" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var seen = [3]usize{ 0, 0, 0 };

    var w = Wire.new();
    w.apistatus = &.{401};
    var drove = drive_entity(secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new("BAREKEY01", null).fn_val()}), vnull())));
    if (!drove.ran) return error.SkipZigTest;
    if (!bare(drove.msg)) std.debug.print("expected a bare message, got: {s}\n", .{drove.msg});
    try testing.expect(!drove.ok and bare(drove.msg));
    try credential_is(w.api()[0].auth, "BAREKEY01");
    seen[0] += 1;

    w = Wire.new();
    w.apistatus = &.{ 401, 401 };
    drove = drive_entity(secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("BAREREFRESH01", null).fn_val()}), vnull())));
    if (!bare(drove.msg)) std.debug.print("expected a bare message, got: {s}\n", .{drove.msg});
    try testing.expect(!drove.ok and bare(drove.msg));
    try testing.expect(w.token_calls() == 2);
    try testing.expect(w.api().len == 2);
    try credential_is(w.api()[1].auth, "ACCESS02");
    seen[1] += 1;

    w = Wire.new();
    w.apistatus = &.{401};
    drove = drive_entity(secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new(null, null).fn_val()}), vnull())));
    if (!bare(drove.msg)) std.debug.print("expected a bare message, got: {s}\n", .{drove.msg});
    try testing.expect(!drove.ok and bare(drove.msg));
    try testing.expect(w.api()[0].auth == null);
    seen[2] += 1;

    std.debug.print("\nsecrets: 401 bare with a resolved credential: {d}, after a purchase: {d}, with none: {d}\n", .{ seen[0], seen[1], seen[2] });
}
