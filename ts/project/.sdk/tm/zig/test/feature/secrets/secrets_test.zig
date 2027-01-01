// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the zig port of tm/ts/test/feature/secrets/Secrets.test.ts, following the
// go suite's shape (tm/go/test/feature/secrets/secrets_feature_test.go).
//
// The contract under test: the credential OPTION, the one the client's
// scheme binds, keeps its meaning and always wins, because the feature
// places it FIRST in the provider chain (a store named `options`) -
// explicit-beats-lookup falls out of sekreto's first-hit rule rather than
// from special-case logic. With the feature inactive nothing changes at all.
// With it active and the option unset, the chain supplies the credential
// instead.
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
// A zig test module reaches only its own directory subtree, so the SDK and
// the shared harness, test/fh.zig, are reached by module name.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh");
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
    if (h.getp(fh.at_home(h.getp(sdk.make_config(), "options")), "auth") == .object) return placesKey();
    std.debug.print("\n  SKIP secrets: this SDK's config declares no auth, so it places no credential\n", .{});
    return false;
}

// An SDK whose clients sign, and that declares no scheme to pin, places no key.
fn placesKey() bool {
    if (fh.keyed(vnull()) != null) return true;
    std.debug.print("\n  SKIP secrets: {s}\n", .{fh.UNKEYED});
    return false;
}

// Where the API's scheme signs, each client is pinned to one placing a key,
// and the options go where this SDK's model sets them.
fn keyed_or(opts: Value) Value {
    return fh.at_path(fh.keyed(opts) orelse opts);
}

// The scheme these clients send by, and the option its credential slot binds:
// the name the provider chain is asked for.
var credscheme: ?Value = null;

fn cred_scheme() Value {
    if (credscheme) |scheme| return scheme;
    const scheme = fh.scheme_of(fh.keyed(vnull()) orelse vnull());
    credscheme = scheme;
    return scheme;
}

fn cred_id() []const u8 {
    return sdk.option.slot_id(cred_scheme(), null) orelse "";
}

// Where an env or memory store holds a secret: `key.id` as `KEY_ID`.
fn env_key(name: []const u8) []const u8 {
    const out = h.A().alloc(u8, name.len) catch return name;
    for (name, 0..) |ch, i| out[i] = if ('.' == ch) '_' else std.ascii.toUpper(ch);
    return out;
}

// Options with the credential at the option the scheme binds, and a Basic
// password where the scheme takes one.
fn with_cred(opts: Value, key: ?[]const u8, pass: ?[]const u8) Value {
    const given: Value = if (opts == .object) opts else h.omap();
    return fh.bound(fh.keyed(given) orelse given, key, pass);
}

// The credential option as a client holds it.
fn held_cred(client: *sdk.SDK) []const u8 {
    return switch (sdk.option.walk(client.options(), sdk.option.path(cred_id()))) {
        .string => |v| v,
        else => "",
    };
}

// Where the credential travels, as the scheme these clients send by places
// it, and under the DEFAULT client's auth.name, a header's lower-cased.
// Computed once.
var credin: ?[]const u8 = null;
var credname: ?[]const u8 = null;

fn cred_in() []const u8 {
    if (credin) |in| return in;
    const in = fh.placement(h.getp(cred_scheme(), "auth"));
    credin = in;
    return in;
}

fn cred_name() []const u8 {
    if (credname) |name| return name;
    const client = sdk.test_sdk(vnull(), keyed_or(vnull()));
    const header = std.mem.eql(u8, cred_in(), "header");
    const name: []const u8 = switch (h.getpath(&.{ "auth", "name" }, fh.at_home(client.options()))) {
        .string => |s| if (s.len == 0) "authorization" else if (!header) s else std.ascii.allocLowerString(h.A(), s) catch "authorization",
        else => "authorization",
    };
    credname = name;
    return name;
}

fn pct_decode(text: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if ('%' == text[i] and i + 2 < text.len and std.ascii.isHex(text[i + 1]) and std.ascii.isHex(text[i + 2])) {
            out.append(h.A(), std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16) catch 0) catch {};
            i += 2;
        } else {
            out.append(h.A(), text[i]) catch {};
        }
    }
    return out.items;
}

// The credential a request carries where the scheme places it. A request
// carrying it more than once reads as every copy, joined, so one still
// holding the refused credential fails.
fn placed(url: []const u8, headers: Value) ?[]const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    if (std.mem.eql(u8, cred_in(), "query")) {
        if (std.mem.indexOfScalar(u8, url, '?')) |at| {
            var pairs = std.mem.splitScalar(u8, url[at + 1 ..], '&');
            while (pairs.next()) |pair| {
                const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
                if (!std.mem.eql(u8, pct_decode(pair[0..eq]), cred_name())) continue;
                found.append(h.A(), pct_decode(pair[@min(eq + 1, pair.len)..])) catch {};
            }
        }
    } else if (std.mem.eql(u8, cred_in(), "cookie")) {
        var pieces = std.mem.splitScalar(u8, h.get_str(headers, "cookie") orelse "", ';');
        while (pieces.next()) |piece| {
            const cookie = std.mem.trim(u8, piece, " \t");
            const eq = std.mem.indexOfScalar(u8, cookie, '=') orelse cookie.len;
            if (!std.mem.eql(u8, cookie[0..eq], cred_name())) continue;
            found.append(h.A(), cookie[@min(eq + 1, cookie.len)..]) catch {};
        }
    } else if (h.get_str(headers, cred_name())) |value| {
        found.append(h.A(), value) catch {};
    }
    if (0 == found.items.len) return null;
    return std.mem.join(h.A(), ", ", found.items) catch null;
}

// A URL as sent, but for the query where the credential rides in it.
fn sans_query(url: []const u8) []const u8 {
    if (!std.mem.eql(u8, cred_in(), "query")) return url;
    return url[0 .. std.mem.indexOfScalar(u8, url, '?') orelse url.len];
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
    timeout: i64 = 0,
    ctype: ?[]const u8 = null,
    authz: ?[]const u8 = null,
    headers: Value = .{ .null = {} },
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
    /// What each token answer holds beside the token.
    answer: []const h.Pair = &.{},
    /// The one refresh token it takes, each answer giving the next, when set.
    /// An answer is written over the last.
    takes: ?[]const u8 = null,
    given: [16]u8 = undefined,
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
        const auth = placed(url, headers);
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
            .timeout = h.to_int(h.getp(fetchdef, "timeout")),
            .ctype = h.get_str(headers, "content-type"),
            .authz = h.get_str(headers, "authorization"),
            .headers = if (headers == .object) h.clone(headers) else h.omap(),
        }) catch {};

        const suffix = std.fmt.allocPrint(h.A(), "/{s}", .{self.tokenpath}) catch "/auth/token";
        if (std.mem.endsWith(u8, url, suffix)) {
            const token = self.tokens[@min(self.issued, self.tokens.len - 1)];
            const status = self.tokenstatus[@min(self.issued, self.tokenstatus.len - 1)];
            self.issued += 1;
            const answer = h.jo(self.answer);
            h.setp(answer, self.tokenfield, h.vstr(token));
            if (self.expires) |seconds| h.setp(answer, "expires_in", h.vnum(seconds));
            if (self.takes) |takes| {
                const takeable = std.fmt.allocPrint(h.A(), "{{\"refresh_token\":\"{s}\"}}", .{takes}) catch "";
                if (!std.mem.eql(u8, takeable, body orelse "")) return response(401, h.omap());
                self.takes = std.fmt.bufPrint(&self.given, "ROTATED0{d}", .{self.issued}) catch "";
                h.setp(answer, "refresh_token", h.vstr(self.takes.?));
            }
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
// Another record of the scheme these clients send by, such as a Basic
// password, which a chain holding the credential alone misses.
fn other_record(name: []const u8) bool {
    for (fh.slot_ids(cred_scheme())) |id| {
        if (!std.mem.eql(u8, id, cred_id()) and std.mem.eql(u8, id, name)) return true;
    }
    return false;
}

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
        // It holds the credential alone, as an env store holding CREDENV does.
        if (arg == .string and other_record(arg.string)) return vnull();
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

// The feature switched off, whatever the project's model says.
fn off() Value {
    return h.jo(&.{.{ "active", h.vbool(false) }});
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

// The value prepare_auth writes for a token, in the form the DEFAULT
// client's scheme gives: under Basic the token is the user half of the
// encoded pair, and a prefix is space-joined. The query and the cookie take
// the key as it is.
fn credential(token: []const u8, secret: []const u8) []const u8 {
    if (!std.mem.eql(u8, cred_in(), "header")) return token;
    const auth = h.getp(fh.at_home(sdk.test_sdk(vnull(), keyed_or(vnull())).options()), "auth");
    const prefix: []const u8 = switch (h.getp(auth, "prefix")) {
        .string => |p| p,
        else => "",
    };
    const basic = std.mem.eql(u8, fh.kind_of(cred_scheme()), "basic");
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
        std.debug.print("expected the {s} {s} to carry {s} as {s}, got: {s}\n", .{ cred_in(), cred_name(), token, want, got });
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
    ok: bool,
    msg: []const u8,
};

/// Drive the REAL generated entity ops, read off the config because no
/// entity's name is known to a TEMPLATE, until one gets past its route: a
/// call refused before the chain is consulted says nothing of the chain.
fn drive_entity(client: *sdk.SDK) !Drive {
    const calls = try fh.calls(client);
    if (0 == calls.len) return setSkip(fh.UNCALLED);
    var last: []const u8 = "";
    for (calls) |call| {
        const e = call.run(client) orelse return .{ .ok = true, .msg = "" };
        if (!refusedBeforeChain(e.code)) return .{ .ok = false, .msg = e.msg };
        last = e.msg;
    }
    std.debug.print("no entity operation got past its route - nothing to assert on: {s}\n", .{last});
    return error.TestUnexpectedResult;
}

fn direct_at(client: *sdk.SDK, path: []const u8) Value {
    return client.direct(h.jo(&.{.{ "path", h.vstr(path) }}));
}

fn direct_probe(client: *sdk.SDK) Value {
    return direct_at(client, "/probe");
}

// ---- inactive --------------------------------------------------------------

test "secrets inactive: the credential option behaves exactly as before" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    // `extend` hands the feature in, but an inactive feature installs nothing
    // on the transport.
    const client = secrets_client(w, with_cred(h.omap(), "OPTKEY01", "PASS01"), off());
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.api().len == 1);
    try paired_is(w.api()[0].auth, "OPTKEY01", "PASS01");
}

// prepare returns the fetchdef the transport would receive, in test mode,
// which a project requiring its credential exempts.
test "secrets inactive: no credential option means no credential" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const opts = h.jo(&.{.{ "feature", h.jo(&.{.{ "secrets", off() }}) }});
    const client = sdk.test_sdk(vnull(), keyed_or(opts));
    const fetchdef = try client.prepare(h.jo(&.{.{ "path", h.vstr("/") }}));
    try testing.expect(placed(h.get_str(fetchdef, "url") orelse "", h.getp(fetchdef, "headers")) == null);
}

// ---- the chain ---------------------------------------------------------------

test "secrets active: the credential option still wins over the chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY01", null);
    const client = secrets_client(w, with_cred(h.omap(), "OPTKEY01", null), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));

    const drove = try drive_entity(client);
    try testing.expect(drove.ok);
    try testing.expect(w.api().len == 1);
    try credential_is(w.api()[0].auth, "OPTKEY01");

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    switch (sf.getfrom("options", cred_id())) {
        .ok => |v| try testing.expectEqualStrings("OPTKEY01", v),
        .err => |m| {
            std.debug.print("directed read failed: {s}\n", .{m});
            return error.TestUnexpectedResult;
        },
    }
}

test "secrets active: an omitted credential option defers to the chain at the transport seam" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY02", null);
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;

    // Before any op, nothing has been resolved: resolution happens AT THE
    // TRANSPORT, not at construction.
    try testing.expectEqualStrings("", sf.credential());
    try testing.expect(chain.asked == 0);

    const drove = try drive_entity(client);
    try testing.expect(drove.ok);
    try credential_is(w.api()[0].auth, "CHAINKEY02");
    try testing.expectEqualStrings("CHAINKEY02", sf.credential());

    // The options map is never written: the credential lives in feature
    // state and is injected on the wire.
    try testing.expectEqualStrings("", held_cred(client));
}

test "secrets active: the env provider reads the environment handed in" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var env = std.process.Environ.Map.init(h.A());
    try env.put(try std.fmt.allocPrint(h.A(), "PROJECTENV_TEST_SECRETS_{s}", .{env_key(cred_id())}), "ENVKEY01");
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
            .{ "values", h.jo(&.{.{ env_key(cred_id()), h.vstr("MEMKEY01") }}) },
        }),
    }), vnull()));
    _ = direct_probe(client);
    try credential_is(w.api()[0].auth, "MEMKEY01");
    const sf = secrets_of(client) orelse return error.TestUnexpectedResult;
    switch (sf.getfrom("literal", cred_id())) {
        .ok => |v| try testing.expectEqualStrings("MEMKEY01", v),
        .err => return error.TestUnexpectedResult,
    }
}

test "secrets active: a miss everywhere leaves the header off" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new(null, null);
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));
    const drove = try drive_entity(client);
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
    const cdrove = try drive_entity(good);
    try testing.expect(cdrove.ok);
    try testing.expect(control.api().len == 1);
    try credential_is(control.api()[0].auth, "GOODKEY01");

    // THE RULE.
    const w = Wire.new();
    const broken = Scripted.new(null, "vault unreachable");
    const client = secrets_client(w, h.omap(), secrets_opts(h.ja(&.{broken.fn_val()}), vnull()));
    const drove = try drive_entity(client);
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
    const drove = try drive_entity(client);
    try testing.expect(!drove.ok);
    try testing.expect(contains(drove.msg, notaprovider));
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
    _ = direct_at(cclient, "/next");
    try testing.expect(cw.api().len == 2);
    try testing.expect(cached.asked == 1);

    const fresh = Scripted.new("K", null);
    const fw = Wire.new();
    const fclient = secrets_client(fw, h.omap(), secrets_opts(h.ja(&.{fresh.fn_val()}), h.jo(&.{.{ "cache", h.vbool(false) }})));
    _ = direct_probe(fclient);
    _ = direct_at(fclient, "/next");
    try testing.expect(fw.api().len == 2);
    try testing.expect(fresh.asked == 2);
}

// `auth.active: false` - the documented way to switch auth off, which
// prepare_auth honours before it ever reads the credential. Pinned with an
// explicit credential AND a resolving chain: nothing may reach the wire.
test "secrets active: auth switched off suppresses the credential, chain or no chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY03", null);
    const client = secrets_client(w, with_cred(h.jo(&.{.{ "auth", fh.auth_off() }}), "OPTKEY01", null), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));

    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.api().len == 1);
    try testing.expect(w.api()[0].auth == null);
    try testing.expect(!contains(w.api()[0].values, "OPTKEY01"));

    // And auth.active survives validate as the caller set it.
    try testing.expect(h.veq(sdk.option.walk(client.options(), sdk.option.path("auth.active")), h.vbool(false)));
}

test "secrets active: a resolved key is placed as prepare_auth places it, the secret kept" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const chain = Scripted.new("CHAINKEY05", null);
    const client = secrets_client(w, with_cred(h.omap(), null, "PASS01"), secrets_opts(h.ja(&.{chain.fn_val()}), vnull()));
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
            .{ "values", h.jo(&.{ .{ env_key(cred_id()), h.vstr("MEMKEY02") }, .{ "DB_PASS", h.vstr("hunter22") } }) },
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

test "secrets exchange: the refresh token refreshes an access token, and the request carries it" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);

    try testing.expect(w.token_calls() == 1);
    try testing.expect(contains(w.calls.items[0].body orelse "", "\"refresh_token\":\"REFRESH01\""));
    try testing.expect(std.mem.endsWith(u8, w.calls.items[0].url, "/api/auth/token"));
    try testing.expectEqualStrings("manual", w.calls.items[0].redirect orelse "");
    try testing.expectEqual(@as(i64, 30000), w.calls.items[0].timeout);
    try testing.expect(w.api().len == 1);
    try credential_is(w.api()[0].auth, "ACCESS01");
}

test "secrets exchange: one refresh serves many requests" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    const client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    _ = direct_at(client, "/next");
    _ = direct_at(client, "/last");
    try testing.expect(w.token_calls() == 1);
    try testing.expect(w.api().len == 3);
    try credential_is(w.api()[2].auth, "ACCESS01");
}

test "secrets exchange: a 401 refreshes the token and retries the SAME request" {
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
    try testing.expectEqualStrings(sans_query(w.api()[0].url), sans_query(w.api()[1].url));
}

// A PUT with the body and reopen given, refused once: what it came to.
const Again = struct {
    wire: *Wire,
    client: *sdk.SDK,
    bodies: std.ArrayList(u8) = .empty,
    came: []const u8 = "",
    failed: []const u8 = "",

    var any: u8 = 0;

    fn read(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const given: *bool = @ptrCast(@alignCast(p));
        defer given.* = true;
        return h.vstr(if (given.*) "" else "FILE");
    }

    fn open(_: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const given = h.A().create(bool) catch unreachable;
        given.* = false;
        return h.callable(@ptrCast(given), read);
    }

    fn stream() Value {
        return open(&any, h.A(), vnull()) catch unreachable;
    }

    fn fetch(p: *anyopaque, a: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Again = @ptrCast(@alignCast(p));
        const url = h.get_elem(arg, h.vnum(0), vnull()).string;
        const body = h.getp(h.get_elem(arg, h.vnum(1), vnull()), "body");
        if (!std.mem.endsWith(u8, url, self.wire.tokenpath)) {
            if (0 < self.bodies.items.len) try self.bodies.append(h.A(), ',');
            if (body != .function) try self.bodies.appendSlice(h.A(), "none");
            while (body == .function) {
                const piece = h.call_vfn(body, vnull());
                if (piece != .string or 0 == piece.string.len) break;
                try self.bodies.appendSlice(h.A(), piece.string);
            }
        }
        return Wire.call(@ptrCast(self.wire), a, arg);
    }

    fn sent(body: Value, reopen: Value) !*Again {
        const self = try h.A().create(Again);
        self.* = .{ .wire = Wire.new(), .client = undefined };
        self.wire.apistatus = &.{ 401, 200 };
        const providers = h.ja(&.{Scripted.new("REFRESH01", null).fn_val()});
        const opts = h.jo(&.{
            .{ "base", h.vstr(BASE) },
            .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(self), fetch) }}) },
            .{ "feature", h.jo(&.{.{ "secrets", exchange_opts(providers, vnull()) }}) },
        });
        self.client = sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok;

        const utility = self.client.get_utility();
        const ctx = utility.make_context(.{ .opname = "direct" }, self.client.get_root_ctx());
        const prepared = try self.client.prepare(h.jo(&.{.{ "path", h.vstr("/thing") }}));
        const fetchdef = h.jo(&.{
            .{ "url", h.getp(prepared, "url") },
            .{ "headers", h.getp(prepared, "headers") },
            .{ "method", h.vstr("PUT") },
        });
        if (body != .null) h.setp(fetchdef, "body", body);
        if (reopen != .null) h.setp(fetchdef, "reopen", reopen);

        var status: []const u8 = "";
        if (utility.fetch(ctx, h.get_str(fetchdef, "url").?, fetchdef)) |res| {
            status = try std.fmt.allocPrint(h.A(), "{d}", .{h.to_int(h.getp(res, "status"))});
        } else |_| {
            status = ctx.pending_err.?.code;
            self.failed = ctx.pending_err.?.msg;
        }
        self.came = try std.fmt.allocPrint(h.A(), "{s} {s} {d}", .{ status, self.bodies.items, self.wire.token_calls() });
        return self;
    }
};

// A body that is read once goes out again only from a fresh copy; the calls
// after it carry the renewed token either way.
test "secrets exchange: a refused stream goes out again from a fresh copy, or not at all" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const whole = try Again.sent(Again.stream(), h.callable(&Again.any, Again.open));
    try testing.expectEqualStrings("200 FILE,FILE 2", whole.came);
    try credential_is(whole.wire.api()[1].auth, "ACCESS02");

    const once = try Again.sent(Again.stream(), vnull());
    try testing.expectEqualStrings("binary_source_spent FILE 2", once.came);
    try testing.expect(contains(once.failed, "(status 401)"));
    _ = direct_probe(once.client);
    try testing.expect(once.wire.token_calls() == 2);
    try credential_is(once.wire.api()[1].auth, "ACCESS02");

    try testing.expectEqualStrings("200 none,none 2", (try Again.sent(vnull(), vnull())).came);
}

test "secrets exchange: a token refreshed on a refusal is placed as prepare_auth places it" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    const client = secrets_client(w, with_cred(h.omap(), null, "PASS01"), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    try testing.expect(w.api().len == 2);
    try paired_is(w.api()[0].auth, "ACCESS01", "PASS01");
    try paired_is(w.api()[1].auth, "ACCESS02", "PASS01");
}

// Whichever scheme the client chose, Basic or not, the re-placed token is
// what prepare_auth places with it as the credential.
test "secrets exchange: a token refreshed on a refusal is re-placed as prepare_auth places it for the same options" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const own = h.get_str(h.getp(cred_scheme(), "auth"), "name") orelse "";
    var replaced: usize = 0;
    for (h.getp(sdk.make_config(), "schemes").array.data.items) |scheme| {
        if (std.mem.eql(u8, fh.kind_of(scheme), "hmac")) continue;
        if (!std.mem.eql(u8, fh.placement(h.getp(scheme, "auth")), cred_in())) continue;
        if (!std.mem.eql(u8, h.get_str(h.getp(scheme, "auth"), "name") orelse "", own)) continue;
        // A lone scheme can have no name to choose it by.
        const chosen = h.getp(scheme, "name");
        const auth = if (h.veq(chosen, h.vstr(""))) h.omap() else h.jo(&.{.{ "scheme", chosen }});
        const w = Wire.new();
        w.apistatus = &.{ 401, 200 };
        const client = secrets_client(w, with_cred(h.jo(&.{.{ "auth", h.clone(auth) }}), null, "PASS01"), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
        _ = direct_probe(client);
        try testing.expect(w.api().len == 2);

        const prepared = sdk.test_sdk(vnull(), keyed_or(with_cred(h.jo(&.{.{ "auth", h.clone(auth) }}), "ACCESS02", "PASS01")));
        const fetchdef = try prepared.prepare(h.jo(&.{.{ "path", h.vstr("/") }}));
        const expected = placed(h.get_str(fetchdef, "url") orelse "", h.getp(fetchdef, "headers")) orelse "";
        if (!std.mem.eql(u8, w.api()[1].auth orelse "", expected)) {
            std.debug.print("auth {s}: the re-placed token differs from prepare_auth's: {s} against {s}\n", .{
                h.jsonify_compact(auth), w.api()[1].auth orelse "", expected,
            });
            return error.TestUnexpectedResult;
        }
        replaced += 1;
    }
    std.debug.print("\nsecrets: re-placed {d} refreshed token(s) in the {s} as prepareAuth places one\n", .{ replaced, cred_in() });
}

// The refresh grant renews a token past its expires_in before it is sent, as
// the client grant does, and keeps one still in its life.
test "secrets exchange: a token past its expires_in is renewed before it is sent" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var w = Wire.new();
    w.expires = 3600;
    var client = secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    _ = direct_probe(client);
    _ = direct_at(client, "/next");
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

// The refresh token a refresh sent, under the name its request gives it, which
// is the one thing its body holds.
fn sent_as(c: Call, field: []const u8) []const u8 {
    const body = c.body orelse "";
    const head = std.fmt.allocPrint(h.A(), "{{\"{s}\":\"", .{field}) catch "";
    if (!std.mem.startsWith(u8, body, head) or !std.mem.endsWith(u8, body, "\"}")) return body;
    return body[head.len .. body.len - 2];
}

test "secrets exchange: a new refresh token an answer gives is the one sent next, until the store changes its own" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var next = [_]usize{ 0, 0 };
    var changed: usize = 0;
    var kept: usize = 0;

    for ([_]bool{ false, true }) |cache| {
        // The endpoint takes each refresh token once, and answers with the next.
        const w = Wire.new();
        w.takes = "REFRESH01";
        w.apistatus = &.{ 401, 200, 401, 200, 401, 200 };
        const store = Scripted.new("REFRESH01", null);
        const fopts = exchange_opts(h.ja(&.{store.fn_val()}), vnull());
        h.setp(fopts, "cache", h.vbool(cache));
        const client = secrets_client(w, h.omap(), fopts);
        for ([_][]const u8{ "/one", "/two" }) |path| {
            try testing.expect(h.get_bool(direct_at(client, path), "ok") orelse false);
        }
        const sent = token_calls(w);
        try testing.expectEqual(@as(usize, 3), sent.len);
        try testing.expectEqualStrings("REFRESH01", sent_as(sent[0], "refresh_token"));
        for (sent[1..], [_][]const u8{ "ROTATED01", "ROTATED02" }) |c, want| {
            try testing.expectEqualStrings(want, sent_as(c, "refresh_token"));
            next[@intFromBool(cache)] += 1;
            const cleaned = client.get_utility().clean(client.get_root_ctx(), h.vstr(want));
            try testing.expect(!contains(h.stringify(cleaned), want));
        }

        if (!cache) {
            store.value = "REFRESH02";
            w.takes = "REFRESH02";
            try testing.expect(h.get_bool(direct_at(client, "/three"), "ok") orelse false);
            try testing.expectEqualStrings("REFRESH02", sent_as(token_calls(w)[3], "refresh_token"));
            changed += 1;
        }
    }

    // What each kind of request sends next, by what the answer holds.
    const Kind = struct { request: []const u8, answer: []const h.Pair, next: []const u8 };
    for ([_]Kind{
        .{ .request = "refresh", .answer = &.{.{ "refresh", h.vstr("NEXT01") }}, .next = "NEXT01" },
        .{ .request = "refreshToken", .answer = &.{ .{ "refreshToken", h.vstr("NEXT01") }, .{ "refresh_token", h.vstr("OTHER01") } }, .next = "NEXT01" },
        .{ .request = "refreshToken", .answer = &.{.{ "refresh_token", h.vstr("NEXT01") }}, .next = "NEXT01" },
        .{ .request = "refresh_token", .answer = &.{.{ "refresh_token", h.vstr("") }}, .next = "REFRESH01" },
        .{ .request = "api_key", .answer = &.{ .{ "api_key", h.vstr("OTHER01") }, .{ "refresh_token", h.vstr("OTHER01") } }, .next = "REFRESH01" },
    }) |kind| {
        const w = Wire.new();
        w.apistatus = &.{ 401, 200 };
        w.answer = kind.answer;
        _ = direct_probe(secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), h.jo(&.{.{ "request", h.vstr(kind.request) }}))));
        const sent = token_calls(w);
        try testing.expectEqual(@as(usize, 2), sent.len);
        try testing.expectEqualStrings("REFRESH01", sent_as(sent[0], kind.request));
        try testing.expectEqualStrings(kind.next, sent_as(sent[1], kind.request));
        if (std.mem.eql(u8, kind.next, "REFRESH01")) kept += 1;
    }

    std.debug.print("\nsecrets: rotated refresh tokens: sent next {d} of 2, with cache off {d} of 2, a changed store's {d} of 1, another kind's kept {d} of 2\n", .{ next[1], next[0], changed, kept });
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
    std.debug.print("\nsecrets: exchange.url refreshed {d} token(s) at its endpoint, and construction refused {d} url(s)\n", .{ w.token_calls(), refused });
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
    w.apistatus = &.{403};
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

test "secrets exchange: an explicit credential option is used before anything is refreshed" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    const client = secrets_client(w, with_cred(h.omap(), "HELD01", null), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    // The held token went out first, with NO refresh; its expiry led to one.
    try credential_is(w.api()[0].auth, "HELD01");
    try credential_is(w.api()[1].auth, "ACCESS01");
    try testing.expect(w.token_calls() == 1);
}

test "secrets exchange: an explicit refresh option wins over the chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    const client = secrets_client(w, h.jo(&.{.{ "refresh", h.vstr("GIVENREFRESH") }}), exchange_opts(h.ja(&.{Scripted.new("CHAINREFRESH", null).fn_val()}), h.jo(&.{
        .{ "url", h.vstr(BASE ++ "/auth/token") },
    })));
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

test "secrets exchange: auth switched off suppresses the credential, refusal or not" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const w = Wire.new();
    w.apistatus = &.{401};
    const client = secrets_client(w, h.jo(&.{.{ "auth", fh.auth_off() }}), exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()));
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

test "secrets exchange: test mode refreshes nothing and needs no token endpoint" {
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
test "secrets exchange: without system.fetch the bundled HTTP transport refreshes the token" {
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
            .{ "refresh", h.vstr("REFRESH01") },
            .{
                "feature",
                h.jo(&.{.{
                    "secrets",
                    h.jo(&.{
                        .{ "active", h.vbool(true) },
                        .{ "name", h.vstr("refresh_token") },
                        // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                        .{ "exchange", h.jo(&.{
                            .{ "active", h.vbool(true) },
                            .{ "url", h.vstr(try std.fmt.allocPrint(h.A(), "{s}/auth/token", .{base})) },
                        }) },
                    }),
                }}),
            },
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
        if (std.mem.endsWith(u8, sans_query(url), "/thing")) return response(200, h.jo(&.{.{ "ok", h.vbool(true) }}));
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
        const at = if (std.mem.startsWith(u8, url, BASE)) url[BASE.len..] else url;
        const path = at[0 .. std.mem.indexOfScalar(u8, at, '?') orelse at.len];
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
        // The project may give every client a prefix, which the paths a test names leave out.
        h.setp(opts, "path", h.jo(&.{.{ "prefix", h.vstr("") }}));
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
        refused.direct(exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()), with_cred(h.omap(), "STALE01", null)),
        moved.direct(exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), h.jo(&.{.{ "redirect", h.vstr("same-origin") }})), vnull()),
    }) catch "";
    try testing.expectEqualStrings(
        \\retried: 200 /auth/token: 0, 401 /probe: 1, 200 /auth/token: 0, 200 /probe: 0
        \\refused: 401 /probe: 0, 500 /auth/token: 1
        \\moved: 307 /auth/token: 1, 200 /auth/moved: 0, 200 /probe: 0
    , got);
}

// The exchange answers 2xx in one shape: a reader alone, data beside it, or
// json, with a cancel that counts the times that answer is let go.
const Unread = struct {
    shape: []const u8,
    released: usize = 0,

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Unread = @ptrCast(@alignCast(p));
        self.released += 1;
        return vnull();
    }

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Unread = @ptrCast(@alignCast(p));
        const url: []const u8 = if (arg.array.data.items[0] == .string) arg.array.data.items[0].string else "";
        if (std.mem.indexOf(u8, url, "/auth/token") == null) return response(200, h.jo(&.{.{ "ok", h.vbool(true) }}));
        const token = h.jo(&.{.{ "access_token", h.vstr("ACCESS01") }});
        const out = if (std.mem.eql(u8, self.shape, "read by its json")) response(200, token) else h.jo(&.{
            .{ "status", h.vnum(200) },
            .{ "statusText", h.vstr("OK") },
            .{ "headers", h.omap() },
        });
        if (std.mem.eql(u8, self.shape, "data")) h.setp(out, "body", token);
        h.setp(out, "cancel", h.callable(@ptrCast(self), cancel));
        return out;
    }

    fn direct(self: *Unread) bool {
        const opts = h.omap();
        h.setp(opts, "base", h.vstr(BASE));
        h.setp(opts, "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(self), call) }}));
        h.setp(opts, "feature", h.jo(&.{.{ "secrets", exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()) }}));
        const res = direct_probe(sdk.SDK.new_with(keyed_or(opts), &.{sdk.SecretsFeature.make()}).ok);
        return h.get_bool(res, "ok") orelse false;
    }
};

test "secrets exchange: an answer json does not read is let go, once" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var reader: Unread = .{ .shape = "a reader" };
    var data: Unread = .{ .shape = "data" };
    var json: Unread = .{ .shape = "read by its json" };
    const ok = [_]bool{ reader.direct(), data.direct(), json.direct() };
    try testing.expect(!ok[0] and ok[1] and ok[2]);
    const got = std.fmt.allocPrint(h.A(), "a reader {d}, data {d}, read by its json {d}", .{
        reader.released, data.released, json.released,
    }) catch "";
    try testing.expectEqualStrings("a reader 1, data 1, read by its json 0", got);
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
            .{ "refresh", h.vstr("REFRESH01") },
            .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(m), Mover.call) }}) },
            .{
                "feature",
                h.jo(&.{.{
                    "secrets",
                    h.jo(&.{
                        .{ "active", h.vbool(true) },
                        .{ "name", h.vstr("refresh_token") },
                        // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                        .{ "exchange", h.jo(&.{
                            .{ "active", h.vbool(true) },
                            .{ "url", h.vstr(try std.fmt.allocPrint(h.A(), "{s}/auth/token", .{base})) },
                            .{ "redirect", h.vstr("same-origin") },
                        }) },
                    }),
                }}),
            },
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

// Every refresh was the grant: this form body, and the client's own Basic
// credentials. Answers how many there were.
fn granted(w: *Wire, body: []const u8, pair: []const u8) !usize {
    const refreshed = token_calls(w);
    for (refreshed) |c| {
        try testing.expectEqualStrings("application/x-www-form-urlencoded", c.ctype orelse "");
        try testing.expectEqualStrings(basic_of(pair), c.authz orelse "");
        try testing.expectEqualStrings(body, c.body orelse "");
        try testing.expectEqualStrings("manual", c.redirect orelse "");
        try testing.expectEqual(@as(i64, 30000), c.timeout);
    }
    return refreshed.len;
}

// The exchange the set these options meet declares, from the first of its
// schemes that declares one; null where none does.
fn declared_exchange(opts: Value) Value {
    const meets = h.clone(opts);
    h.setp(meets, "base", h.vstr(BASE));
    for (fh.schemes_of(fh.set_of(meets))) |s| {
        const exchange = h.getp(s, "exchange");
        if (exchange == .object) return exchange;
    }
    return vnull();
}

// A value as a form body writes it, by the rules URLSearchParams follows.
fn form(value: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (value) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '*' or c == '-' or c == '.' or c == '_') {
            out.append(h.A(), c) catch {};
        } else if (c == ' ') {
            out.append(h.A(), '+') catch {};
        } else {
            out.print(h.A(), "%{X:0>2}", .{c}) catch {};
        }
    }
    return out.items;
}

test "secrets client credentials: the grant refreshes a token with the client's own credentials, renewed on a refusal and on expiry" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var refreshed: usize = 0;

    var w = Wire.new();
    var res = direct_probe(secrets_client(w, h.jo(&.{.{ "client", h.jo(&.{.{ "scope", h.vstr("payments:read accounts") }}) }}), grant_opts(vnull(), vnull())));
    try testing.expect(h.get_bool(res, "ok") orelse false);
    try testing.expect(w.token_calls() == 1);
    refreshed += try granted(w, GRANTFORM ++ "&scope=payments%3Aread+accounts", CLIENTPAIR);
    try credential_is(w.api()[0].auth, "ACCESS01");

    w = Wire.new();
    w.expires = 3600;
    var client = secrets_client(w, h.omap(), grant_opts(vnull(), vnull()));
    _ = direct_probe(client);
    _ = direct_at(client, "/next");
    try testing.expect(w.token_calls() == 1);
    refreshed += try granted(w, GRANTFORM, CLIENTPAIR);
    try credential_is(w.api()[1].auth, "ACCESS01");

    const explicit = h.jo(&.{.{ "client", h.jo(&.{
        .{ "id", h.vstr("EXPLICITID01") },
        .{ "secret", h.vstr("EXPLICITSECRET01") },
    }) }});
    // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
    const exchange = declared_exchange(explicit);
    w = Wire.new();
    w.tokenpath = token_path(exchange);
    client = secrets_client(w, explicit, grant_opts(vnull(), vnull()));
    res = direct_probe(client);
    if (!(h.get_bool(res, "ok") orelse false)) std.debug.print("{s}\n", .{h.jsonify_compact(res)});
    try testing.expect(h.get_bool(res, "ok") orelse false);
    const refreshes = token_calls(w);
    try testing.expectEqual(@as(usize, 1), refreshes.len);
    if (h.get_str(exchange, "url")) |url| try testing.expectEqualStrings(url, refreshes[0].url);
    const scope: []const u8 = if (h.get_str(exchange, "scope")) |sc| try std.fmt.allocPrint(h.A(), "&scope={s}", .{form(sc)}) else "";
    refreshed += try granted(w, try std.fmt.allocPrint(h.A(), "{s}{s}", .{ GRANTFORM, scope }), "EXPLICITID01:EXPLICITSECRET01");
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
    refreshed += try granted(w, GRANTFORM, CLIENTPAIR);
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
    refreshed += try granted(w, GRANTFORM, CLIENTPAIR);
    const expiry = w.token_calls() - 1;

    w = Wire.new();
    res = direct_probe(secrets_client(w, h.omap(), grant_opts(vnull(), h.ja(&.{}))));
    try testing.expect(!(h.get_bool(res, "ok") orelse true));
    const unset = std.fmt.allocPrint(h.A(), "no client credentials: the provider chain has no " ++
        "'client.id', and {s} is unset", .{sdk.option.path("client.id")}) catch unreachable;
    try testing.expect(contains(h.get_str(res, "err") orelse "", unset));
    try testing.expect(w.calls.items.len == 0);

    // No system.fetch: a supplied one is the caller's, and is not guarded.
    // Nothing listens on port 9, so a refresh the guard let through fails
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

    // Refreshed, refused, and the second refresh fails: the refusal is the
    // answer. Then the first refresh fails.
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
        h.stringify(client.options()),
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

    std.debug.print("\nsecrets: client credentials grant refreshed {d} token(s), renewed {d} on a refusal and {d} on expiry, refused {d} under GET-only, {d} leak(s)\n", .{
        refreshed, refusal, expiry, getonly, leaks,
    });
}

// ---- auth off ----------------------------------------------------------------

// Off by the config where it declares no auth, else by `auth.active: false`:
// either way the feature places no credential, refreshes no token and retries
// nothing.
fn carries(c: Call) bool {
    if (c.auth != null) return true;
    const secrets = [_][]const u8{ "OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01" };
    for (secrets) |secret| {
        if (contains(c.values, secret) or contains(c.url, secret)) return true;
    }
    return false;
}

// An unnamed exchange names its secret as with auth on, by the scheme's
// credential option, or not at all where the API declares no scheme.
test "auth off: the feature places no credential and refreshes no token" {
    if (!present()) return error.SkipZigTest;
    const declared = h.getp(fh.at_home(h.getp(sdk.make_config(), "options")), "auth") == .object;
    var sent: usize = 0;
    var credentials: usize = 0;
    var refreshed: usize = 0;
    var unnamed: usize = 0;

    var scenario: usize = 0;
    while (scenario < 5) : (scenario += 1) {
        const w = Wire.new();
        const sdkopts = h.omap();
        if (declared) h.setp(sdkopts, "auth", fh.auth_off());
        var fopts: Value = undefined;
        if (0 == scenario) {
            fopts = secrets_opts(h.ja(&.{Scripted.new("OFFKEY01", null).fn_val()}), vnull());
        } else if (1 == scenario) {
            if (0 < cred_id().len) sdk.option.place(sdkopts, fh.id_home(cred_id()), h.vstr("OFFKEY02"));
            fopts = secrets_opts(h.ja(&.{}), vnull());
        } else if (2 == scenario) {
            w.apistatus = &.{401};
            fopts = exchange_opts(h.ja(&.{Scripted.new("OFFREFRESH01", null).fn_val()}), vnull());
        } else if (3 == scenario) {
            w.apistatus = &.{401};
            sdk.option.place(sdkopts, fh.id_home("refresh"), h.vstr("OFFREFRESH01"));
            fopts = secrets_opts(h.ja(&.{}), h.jo(&.{.{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) }}));
        } else {
            w.apistatus = &.{401};
            sdk.option.place(sdkopts, fh.id_home("client.id"), h.vstr("OFFKEY01"));
            sdk.option.place(sdkopts, fh.id_home("client.secret"), h.vstr("OFFKEY02"));
            fopts = secrets_opts(h.ja(&.{}), h.jo(&.{.{ "exchange", h.jo(&.{
                .{ "active", h.vbool(true) },
                .{ "grant", h.vstr("client_credentials") },
            }) }}));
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
        refreshed += w.token_calls();
        if (3 <= scenario) unnamed += 1;
    }

    std.debug.print("\nsecrets: auth off by {s}: {d} request(s), {d} credential(s), {d} token(s)\n", .{
        if (declared) "option" else "config", sent, credentials, refreshed,
    });
    std.debug.print("secrets: auth off with an unnamed exchange: {d} client(s) built\n", .{unnamed});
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
    var drove = try drive_entity(secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new("BAREKEY01", null).fn_val()}), vnull())));
    if (!bare(drove.msg)) std.debug.print("expected a bare message, got: {s}\n", .{drove.msg});
    try testing.expect(!drove.ok and bare(drove.msg));
    try credential_is(w.api()[0].auth, "BAREKEY01");
    seen[0] += 1;

    w = Wire.new();
    w.apistatus = &.{ 401, 401 };
    drove = try drive_entity(secrets_client(w, h.omap(), exchange_opts(h.ja(&.{Scripted.new("BAREREFRESH01", null).fn_val()}), vnull())));
    if (!bare(drove.msg)) std.debug.print("expected a bare message, got: {s}\n", .{drove.msg});
    try testing.expect(!drove.ok and bare(drove.msg));
    try testing.expect(w.token_calls() == 2);
    try testing.expect(w.api().len == 2);
    try credential_is(w.api()[1].auth, "ACCESS02");
    seen[1] += 1;

    w = Wire.new();
    w.apistatus = &.{401};
    drove = try drive_entity(secrets_client(w, h.omap(), secrets_opts(h.ja(&.{Scripted.new(null, null).fn_val()}), vnull())));
    if (!bare(drove.msg)) std.debug.print("expected a bare message, got: {s}\n", .{drove.msg});
    try testing.expect(!drove.ok and bare(drove.msg));
    try testing.expect(w.api()[0].auth == null);
    seen[2] += 1;

    std.debug.print("\nsecrets: 401 bare with a resolved credential: {d}, after a refresh: {d}, with none: {d}\n", .{ seen[0], seen[1], seen[2] });
}

// ---- beside a credential the caller set -----------------------------------------

const Holds = enum { option, empty, key, token };
const STATES = [_]Holds{ .option, .empty, .key, .token };

// A client: the key as its option with the feature off, or the feature on with
// a chain that resolves nothing, the key, or a refresh token that gets one.
fn client_in(w: *Wire, state: Holds, sdkopts: Value) *sdk.SDK {
    const given = if (.option == state) with_cred(sdkopts, "HELDKEY01", "PASS01") else sdkopts;
    return secrets_client(w, given, switch (state) {
        .option => h.jo(&.{.{ "active", h.vbool(false) }}),
        .empty => secrets_opts(h.ja(&.{}), vnull()),
        .key => secrets_opts(h.ja(&.{Scripted.new("HELDKEY01", null).fn_val()}), vnull()),
        .token => exchange_opts(h.ja(&.{Scripted.new("REFRESH01", null).fn_val()}), vnull()),
    });
}

// The placement of the credential this SDK sends first.
fn owned() Value {
    return fh.scheme_at(cred_in(), cred_name());
}

// An operation that declares the scheme's name as an argument, which its match
// gives or not, through the steps it takes to its response.
fn operate(client: *sdk.SDK, scheme: Value, match: Value) !void {
    const at = fh.sent_at(scheme);
    const arg = h.jo(&.{ .{ "name", h.vstr(at.name) }, .{ "orig", h.vstr(at.name) }, .{ "kind", h.vstr(at.where) } });
    const utility = client.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{
        .opname = "load",
        .point = h.jo(&.{
            .{ "parts", h.ja(&.{h.vstr("thing")}) },
            .{ "args", h.jo(&.{ .{ "params", h.olist() }, .{ at.where, h.ja(&.{arg}) } }) },
            .{ "params", h.olist() },
            .{ "alias", h.omap() },
            .{ "transform", h.omap() },
        }),
        .reqmatch = match,
    }, client.get_root_ctx());
    _ = try utility.make_spec(ctx);
    _ = try utility.make_request(ctx);
}

test "secrets active: what a call passes itself goes out as passed, and its refusal refreshes nothing" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const scheme = owned();
    const name = cred_name();
    var own: usize = 0;
    var kept: usize = 0;
    for (STATES) |state| {
        for (fh.ways(scheme, "OWN01")) |way| {
            const w = Wire.new();
            w.apistatus = &.{401};
            const client = client_in(w, state, h.omap());
            var calls: std.ArrayList(h.Pair) = .empty;
            if (std.mem.eql(u8, cred_in(), "query")) {
                const path = try std.fmt.allocPrint(h.A(), "/thing?{s}=OWN01", .{name});
                try calls.append(h.A(), .{ "query", h.jo(&.{.{ name, h.vstr("OWN01") }}) });
                try calls.append(h.A(), .{ "path", h.vstr(path) });
            } else {
                try calls.append(h.A(), .{ "ctrl", h.jo(&.{way}) });
                try calls.append(h.A(), way);
            }
            for (calls.items) |call| {
                const args = h.jo(&.{.{ "path", h.vstr("/thing") }});
                h.setp(args, call[0], call[1]);
                _ = client.direct(args);
            }
            // A query argument is not the call's own.
            const argued = !std.mem.eql(u8, cred_in(), "query");
            if (argued) try operate(client, scheme, h.jo(&.{.{ name, h.vstr("OWN01") }}));
            const requests: usize = if (argued) 3 else 2;

            if (0 != w.token_calls() or requests != w.api().len) std.debug.print("{s}, {s}: {d} token(s), {d} request(s)\n", .{ @tagName(state), h.stringify(way[1]), w.token_calls(), w.api().len });
            try testing.expectEqual(@as(usize, 0), w.token_calls());
            try testing.expectEqual(requests, w.api().len);
            for (w.api()) |c| {
                own += 1;
                try carried_is(c, scheme, "OWN01");
                kept += 1;
            }
        }
    }
    std.debug.print("\nsecrets: the call's own {s} kept on {d} of {d} request(s)\n", .{ cred_in(), kept, own });
}

test "secrets active: what the client sets gives way to a credential the client holds, and to nothing else" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const scheme = owned();
    const Case = struct { set: Value, match: Value };
    var cases: std.ArrayList(Case) = .empty;
    for (fh.ways(scheme, "OWN01")) |way| try cases.append(h.A(), .{ .set = h.jo(&.{way}), .match = h.omap() });
    // A query argument does as the client's own parameter.
    const argued = std.mem.eql(u8, cred_in(), "query");
    if (argued) try cases.append(h.A(), .{ .set = h.omap(), .match = h.jo(&.{.{ cred_name(), h.vstr("OWN01") }}) });
    var sent: usize = 0;
    var replaced: usize = 0;
    for ([_]bool{ true, false }) |on| {
        for (STATES) |state| {
            for (cases.items, 0..) |case, at| {
                const given = h.clone(case.set);
                if (!on) h.setp(given, "auth", fh.auth_off());
                const w = Wire.new();
                w.apistatus = &.{401};
                const client = client_in(w, state, given);
                try operate(client, scheme, case.match);

                const refreshed = on and state == .token;
                const holds = on and state != .empty;
                const tokens: usize = if (refreshed) 2 else 0;
                const requests: usize = if (refreshed) 2 else 1;
                if (requests != w.api().len) std.debug.print("auth {}, {s}, {s}: {d} request(s)\n", .{ on, @tagName(state), h.stringify(case.set), w.api().len });
                try testing.expectEqual(tokens, w.token_calls());
                try testing.expectEqual(requests, w.api().len);
                for (w.api(), 0..) |c, i| {
                    if (holds) {
                        const pass: []const u8 = if (state == .option) "PASS01" else "";
                        try paired_is(carried(c, scheme), if (refreshed) w.tokens[i] else "HELDKEY01", pass);
                        replaced += 1;
                    } else {
                        try carried_is(c, scheme, "OWN01");
                        sent += 1;
                    }
                }
                if (argued and at == cases.items.len - 1) {
                    const cleaned = sdk.utilmod.clean_str_util(client.get_root_ctx(), "OWN01");
                    try testing.expectEqual(holds, std.mem.eql(u8, cleaned, "OWN01"));
                }
            }
        }
    }
    std.debug.print("\nsecrets: the client's {s} sent on {d} request(s), replaced on {d}\n", .{ cred_in(), sent, replaced });
}

// ---- sets ---------------------------------------------------------------------

// A test of what this SDK lacks skips, saying so by name.
fn setSkip(why: []const u8) error{SkipZigTest} {
    std.debug.print("\n  SKIP secrets: {s}\n", .{why});
    return error.SkipZigTest;
}

const SetSeen = struct {
    records: usize = 0,
    several: usize = 0,
    basic: usize = 0,
    signing: usize = 0,
    first: usize = 0,
    refresh: usize = 0,
    credname: usize = 0,
    given: usize = 0,
    scope: usize = 0,
    again: usize = 0,
    beside: usize = 0,
    gave: usize = 0,
    alone: usize = 0,
};

var set_seen = SetSeen{};

fn kind_is(scheme: Value, kind: []const u8) bool {
    return std.mem.eql(u8, fh.kind_of(scheme), kind);
}

fn several_keys(set: Value) bool {
    const members = fh.schemes_of(set);
    if (members.len < 2) return false;
    for (members) |s| {
        if (!kind_is(s, "apikey") and !kind_is(s, "bearer")) return false;
    }
    return true;
}

// Whether each record of a set has an environment name of its own.
fn apart(set: Value) bool {
    const ids = fh.set_ids(set);
    for (ids, 0..) |id, i| {
        for (ids[0..i]) |prior| {
            if (std.mem.eql(u8, env_key(id), env_key(prior))) return false;
        }
    }
    return true;
}

// Records that meet as environment names share a variable there.
fn several_apart(set: Value) bool {
    return several_keys(set) and apart(set);
}

fn several_met(set: Value) bool {
    return several_keys(set) and !apart(set);
}

fn several(set: Value) bool {
    return 1 < fh.schemes_of(set).len;
}

fn raw_kind(scheme: Value) bool {
    return kind_is(scheme, "apikey") or kind_is(scheme, "bearer");
}

fn refreshing_kind(scheme: Value) bool {
    return kind_is(scheme, "client") or kind_is(scheme, "refresh");
}

fn client_scoped(set: Value) bool {
    if (!client_alone(set)) return false;
    const scope = h.getpath(&.{ "exchange", "scope" }, fh.schemes_of(set)[0]);
    return scope == .string and 0 < scope.string.len;
}

// A key beside a scheme that refreshes its token with a declared exchange.
fn key_beside_refresher(set: Value) bool {
    const members = fh.schemes_of(set);
    if (2 != members.len) return false;
    var refresher = false;
    var key = false;
    for (members) |s| {
        if (refreshing_kind(s) and h.getp(s, "exchange") == .object) refresher = true;
        if (raw_kind(s)) key = true;
    }
    return refresher and key;
}

fn basic_alone(set: Value) bool {
    const members = fh.schemes_of(set);
    return 1 == members.len and kind_is(members[0], "basic");
}

fn signs_alone(set: Value) bool {
    const members = fh.schemes_of(set);
    return 1 == members.len and kind_is(members[0], "hmac");
}

fn client_alone(set: Value) bool {
    const members = fh.schemes_of(set);
    return 1 == members.len and kind_is(members[0], "client") and h.getp(members[0], "exchange") == .object;
}

fn refresh_alone(set: Value) bool {
    const members = fh.schemes_of(set);
    return 1 == members.len and kind_is(members[0], "refresh") and h.getp(members[0], "exchange") == .object and
        h.getpath(&.{ "slot", "refresh" }, members[0]) == .string;
}

fn find_set(pred: *const fn (Value) bool) ?Value {
    for (fh.sets()) |set| {
        if (pred(set)) return set;
    }
    return null;
}

fn header_of(headers: Value, name: []const u8) ?[]const u8 {
    if (headers != .object) return null;
    var it = headers.object.iterator();
    while (it.next()) |kv| {
        if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, name) and kv.value_ptr.* == .string) return kv.value_ptr.*.string;
    }
    return null;
}

// What a request carries under one scheme of a set, where that scheme places it.
fn carried(c: Call, scheme: Value) ?[]const u8 {
    return fh.found_at(c.url, c.headers, scheme);
}

fn formed(scheme: Value, value: []const u8) []const u8 {
    const auth = h.getp(scheme, "auth");
    const prefix: []const u8 = if (std.mem.eql(u8, fh.placement(auth), "header")) (h.get_str(auth, "prefix") orelse "") else "";
    if (0 == prefix.len) return value;
    return std.fmt.allocPrint(h.A(), "{s} {s}", .{ prefix, value }) catch value;
}

fn carried_is(c: Call, scheme: Value, want: []const u8) !void {
    const got = carried(c, scheme) orelse "";
    if (!std.mem.eql(u8, got, want)) std.debug.print("the {s} scheme '{s}' carried [{s}], expected [{s}]\n", .{
        fh.kind_of(scheme), h.get_str(scheme, "name") orelse "", got, want,
    });
    try testing.expectEqualStrings(want, got);
}

// A memory store holding each value under the record id it answers.
fn memory(entries: []const [2][]const u8) Value {
    const values = h.omap();
    for (entries) |e| h.setp(values, env_key(e[0]), h.vstr(e[1]));
    return h.ja(&.{h.jo(&.{
        .{ "kind", h.vstr("memory") },
        .{ "name", h.vstr("literal") },
        .{ "values", values },
    })});
}

// A live client of these options as written, its secrets feature given.
fn set_client(w: *Wire, base: []const u8, sdkopts: Value, feature_opts: ?Value) !*sdk.SDK {
    h.setp(sdkopts, "base", h.vstr(base));
    h.setp(sdkopts, "system", h.jo(&.{.{ "fetch", w.fetch_fn() }}));
    if (feature_opts) |fo| h.setp(sdkopts, "feature", h.jo(&.{.{ "secrets", fo }}));
    return switch (sdk.SDK.new_with(fh.at_path(sdkopts), &.{sdk.SecretsFeature.make()})) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("the client could not be built: {s}: {s}\n", .{ e.code, e.msg });
            return error.TestUnexpectedResult;
        },
    };
}

fn named(set: Value) Value {
    return h.jo(&.{.{ "auth", h.jo(&.{.{ "scheme", h.getp(set, "name") }}) }});
}

fn holding(opts: Value, entries: []const [2][]const u8) Value {
    for (entries) |e| sdk.option.place(opts, fh.id_home(e[0]), h.vstr(e[1]));
    return opts;
}

fn index_of(id: []const u8, ids: []const []const u8) usize {
    for (ids, 0..) |x, i| {
        if (std.mem.eql(u8, x, id)) return i;
    }
    return ids.len;
}

// The path of an exchange URL, as the wire matches it.
fn token_path(exchange: Value) []const u8 {
    const url = h.get_str(exchange, "url") orelse return "auth/token";
    const rest = url[(std.mem.indexOf(u8, url, "://") orelse 0) + 3 ..];
    const at = std.mem.indexOfScalar(u8, rest, '/') orelse return "";
    return std.mem.trimStart(u8, rest[at..], "/");
}

fn token_calls(w: *Wire) []Call {
    var out: std.ArrayList(Call) = .empty;
    const suffix = std.fmt.allocPrint(h.A(), "/{s}", .{w.tokenpath}) catch "/auth/token";
    for (w.calls.items) |c| {
        if (std.mem.endsWith(u8, c.url, suffix)) out.append(h.A(), c) catch {};
    }
    return out.items;
}

test "secrets sets: each record of a set of several schemes is asked of the chain by its own id" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(several_apart) orelse return setSkip("no set of this SDK sends several schemes that each place a key");
    const ids = fh.set_ids(set);
    var entries: std.ArrayList([2][]const u8) = .empty;
    for (ids, 0..) |id, i| try entries.append(h.A(), .{ id, try std.fmt.allocPrint(h.A(), "CHAINED0{d}", .{i}) });
    const w = Wire.new();
    const client = try set_client(w, BASE, named(set), secrets_opts(memory(entries.items), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    for (fh.schemes_of(set)) |scheme| {
        const id = fh.slot_ids(scheme)[0];
        try carried_is(w.api()[0], scheme, formed(scheme, try std.fmt.allocPrint(h.A(), "CHAINED0{d}", .{index_of(id, ids)})));
    }
    set_seen.records += ids.len;
    set_seen.several += 1;
}

test "secrets sets: feature.secrets.name is refused where the chosen set asks for several records" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(several) orelse return setSkip("every set of this SDK holds one scheme");
    const opts = named(set);
    h.setp(opts, "test", h.jo(&.{.{ "active", h.vbool(true) }}));
    h.setp(opts, "feature", h.jo(&.{.{ "secrets", secrets_opts(memory(&.{}), h.jo(&.{.{ "name", h.vstr("zzname") }})) }}));
    switch (sdk.SDK.new_with(fh.at_path(opts), &.{sdk.SecretsFeature.make()})) {
        .ok => return error.TestUnexpectedResult,
        .err => |e| {
            try testing.expectEqualStrings("secrets_name", e.code);
            const quoted = try std.fmt.allocPrint(h.A(), "'{s}'", .{h.get_str(set, "name") orelse ""});
            if (!contains(e.msg, quoted)) std.debug.print("{s}\n", .{e.msg});
            try testing.expect(contains(e.msg, quoted));
        },
    }
}

test "secrets sets: a Basic set asks the chain for its user and its password by their ids" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(basic_alone) orelse return setSkip("no set of this SDK sends HTTP Basic alone");
    const scheme = fh.schemes_of(set)[0];
    const ids = fh.slot_ids(scheme);
    const w = Wire.new();
    const client = try set_client(w, BASE, named(set), secrets_opts(memory(&.{
        .{ ids[0], "CHAINUSER01" },
        .{ ids[1], "CHAINPASS01" },
    }), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    const enc = std.base64.standard.Encoder;
    const pair = "CHAINUSER01:CHAINPASS01";
    const buf = try h.A().alloc(u8, enc.calcSize(pair.len));
    try carried_is(w.api()[0], scheme, formed(scheme, enc.encode(buf, pair)));
    set_seen.records += 2;
    set_seen.basic += 1;
}

// The signature a client of the set sends, signing in test mode with the
// seams fixed.
fn signed_by(set: Value, header: []const u8, opts: Value, chain: ?Value, sent: *std.ArrayList(Call)) !?[]const u8 {
    const w = Wire.new();
    const feature = h.jo(&.{.{ "hmac", h.jo(&.{.{ "active", h.vbool(true) }}) }});
    if (chain) |fo| h.setp(feature, "secrets", fo);
    if (h.getp(h.getp(sdk.make_config(), "feature"), "test") == .object) h.setp(feature, "test", h.jo(&.{.{ "active", h.vbool(false) }}));
    h.setp(opts, "test", h.jo(&.{.{ "active", h.vbool(true) }}));
    h.setp(opts, "base", h.vstr("http://sign.test"));
    h.setp(opts, "path", h.jo(&.{ .{ "prefix", h.vstr("") }, .{ "suffix", h.vstr("") } }));
    h.setp(opts, "auth", h.jo(&.{.{ "scheme", h.getp(set, "name") }}));
    h.setp(opts, "system", h.jo(&.{ .{ "fetch", w.fetch_fn() }, .{ "now", h.vnum(1664932648) }, .{ "nonce", h.vstr("n0") } }));
    h.setp(opts, "feature", feature);
    const client = switch (sdk.SDK.new_with(fh.at_path(opts), &.{sdk.SecretsFeature.make()})) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("the signing client could not be built: {s}: {s}\n", .{ e.code, e.msg });
            return error.TestUnexpectedResult;
        },
    };
    _ = client.direct(h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "path", h.vstr("/thing") } }));
    if (0 == w.calls.items.len) return null;
    try sent.appendSlice(h.A(), w.api());
    return header_of(w.calls.items[0].headers, header);
}

test "secrets sets: the signer asks the chain for its key by each record's id" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(signs_alone) orelse return setSkip("no set of this SDK signs alone with the hmac feature generated");
    if (h.getp(h.getp(sdk.make_config(), "feature"), "hmac") != .object) {
        return setSkip("no set of this SDK signs alone with the hmac feature generated");
    }
    const scheme = fh.schemes_of(set)[0];
    const ids = fh.slot_ids(scheme);
    const header = h.getpath(&.{ "hmac", "header" }, scheme);
    const name: []const u8 = if (header == .string) header.string else "authorization";
    var sent: std.ArrayList(Call) = .empty;
    const given = try signed_by(set, name, holding(h.omap(), &.{ .{ ids[0], "SIGNID01" }, .{ ids[1], "SIGNSECRET01" } }), null, &sent);
    const chained = try signed_by(set, name, h.omap(), secrets_opts(memory(&.{ .{ ids[0], "SIGNID01" }, .{ ids[1], "SIGNSECRET01" } }), vnull()), &sent);
    // With the exchange on, the set has no scheme to place a refreshed token:
    // it refreshes none, and its request goes out signed as before.
    const exchanging = holding(h.omap(), &.{ .{ ids[0], "SIGNID01" }, .{ ids[1], "SIGNSECRET01" } });
    h.setp(exchanging, "refresh", h.vstr("REFRESH01"));
    const exchanged = try signed_by(set, name, exchanging, h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) },
    }), &sent);
    if (given == null or 0 == given.?.len) std.debug.print("the signer signed nothing with its key given\n", .{});
    try testing.expect(given != null and 0 < given.?.len);
    try testing.expectEqualStrings(given.?, chained orelse "");
    if (!std.mem.eql(u8, given.?, exchanged orelse "")) std.debug.print("with the exchange on, the signing set did not sign as without it\n", .{});
    try testing.expectEqualStrings(given.?, exchanged orelse "");
    var beside: usize = 0;
    for (sent.items) |c| {
        for (h.items_vec(c.headers)) |kv| {
            if (std.ascii.eqlIgnoreCase(kv.k, name)) continue;
            const text = if (kv.v == .string) kv.v.string else "";
            const holds = contains(text, "SIGNID01") or contains(text, "SIGNSECRET01") or contains(text, "ACCESS");
            if (!holds and !std.ascii.eqlIgnoreCase(kv.k, "authorization")) continue;
            std.debug.print("{s} beside the signature: {s}\n", .{ kv.k, text });
            beside += 1;
        }
    }
    try testing.expectEqual(@as(usize, 3), sent.items.len);
    try testing.expectEqual(@as(usize, 0), beside);
    std.debug.print("\nsecrets: signed {d} request(s) in {s}, {d} credential header(s) beside it\n", .{
        sent.items.len, try std.ascii.allocLowerString(h.A(), name), beside,
    });
    set_seen.records += 2;
    set_seen.signing += 1;
}

// Whether each scheme of a set places a key as given, from a variable of its own.
fn raw_apart(set: Value) bool {
    for (fh.schemes_of(set)) |s| {
        if (!raw_kind(s)) return false;
    }
    return apart(set);
}

// The one request of a client of a set, with what the caller set and a chain
// that holds these options.
fn caller_beside(set: Value, scheme: Value, way: h.Pair, ids: []const []const u8) !Call {
    var entries: std.ArrayList([2][]const u8) = .empty;
    for (ids) |id| try entries.append(h.A(), .{ id, "CHAINED01" });
    const w = Wire.new();
    const opts = named(set);
    h.setp(opts, way[0], way[1]);
    const client = try set_client(w, BASE, opts, secrets_opts(memory(entries.items), vnull()));
    try operate(client, scheme, h.omap());
    try testing.expectEqual(@as(usize, 1), w.api().len);
    return w.api()[0];
}

// As the auth step has it for the options' own credentials: what the caller
// sets stands in for the scheme it names, and under the first set's name gives
// way to another set the chain resolves.
test "secrets sets: what the caller sets goes out beside a set the chain resolves in part, and not beside another" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const first: []const Value = if (0 < fh.sets().len) fh.placers(fh.sets()[0]) else &.{};
    for (fh.sets()) |set| {
        if (!raw_apart(set)) continue;
        if (several(set)) {
            for (fh.schemes_of(set), 0..) |scheme, i| {
                var ids: std.ArrayList([]const u8) = .empty;
                for (fh.schemes_of(set), 0..) |other, j| {
                    if (i != j) try ids.appendSlice(h.A(), fh.slot_ids(other));
                }
                for (fh.ways(scheme, "CALLER01")) |way| {
                    const c = try caller_beside(set, scheme, way, ids.items);
                    try carried_is(c, scheme, "CALLER01");
                    for (fh.schemes_of(set), 0..) |other, j| {
                        if (i != j) try carried_is(c, other, formed(other, "CHAINED01"));
                    }
                    set_seen.beside += 1;
                }
            }
        }
        if (fh.shares_name(first, fh.schemes_of(set))) continue;
        for (first) |scheme| {
            for (fh.ways(scheme, "CALLER01")) |way| {
                const gave = try caller_beside(set, scheme, way, fh.set_ids(set));
                try testing.expect(null == carried(gave, scheme));
                set_seen.gave += 1;
                try carried_is(try caller_beside(set, scheme, way, &.{}), scheme, "CALLER01");
                set_seen.alone += 1;
            }
        }
    }
    if (0 == set_seen.beside + set_seen.gave) return setSkip("no set of this SDK leaves a name for the caller to set");
}

test "secrets sets: a client scheme spends the caller's token first, then refreshes with its declared exchange" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(client_alone) orelse return setSkip("no set of this SDK sends a client credentials scheme with a declared exchange");
    const scheme = fh.schemes_of(set)[0];
    const exchange = h.getp(scheme, "exchange");
    const slot = h.getp(scheme, "slot");
    const w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    w.tokenpath = token_path(exchange);
    w.tokenfield = h.get_str(exchange, "response") orelse "access_token";
    const opts = holding(named(set), &.{
        .{ h.get_str(slot, "token") orelse "", "CALLER01" },
        .{ h.get_str(slot, "id") orelse "", "CLIENT01" },
        .{ h.get_str(slot, "secret") orelse "", "SECRET01" },
    });
    const client = try set_client(w, "http://grant.test/api", opts, secrets_opts(h.ja(&.{}), h.jo(&.{
        .{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) },
    })));
    const res = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));
    if (!(h.get_bool(res, "ok") orelse false)) std.debug.print("{s}\n", .{h.jsonify_compact(res)});
    try testing.expect(h.get_bool(res, "ok") orelse false);
    const api = w.api();
    try testing.expectEqual(@as(usize, 2), api.len);
    try carried_is(api[0], scheme, formed(scheme, "CALLER01"));
    try carried_is(api[1], scheme, formed(scheme, "ACCESS01"));
    const refreshed = token_calls(w);
    try testing.expectEqual(@as(usize, 1), refreshed.len);
    if (h.get_str(exchange, "url")) |url| try testing.expectEqualStrings(url, refreshed[0].url);
    try testing.expect(std.mem.startsWith(u8, refreshed[0].body orelse "", "grant_type=client_credentials"));
    const enc = std.base64.standard.Encoder;
    const pair = "CLIENT01:SECRET01";
    const buf = try h.A().alloc(u8, enc.calcSize(pair.len));
    try testing.expectEqualStrings(try std.fmt.allocPrint(h.A(), "Basic {s}", .{enc.encode(buf, pair)}), refreshed[0].authz orelse "");
    set_seen.first += 1;
}

// The refresh token a refresh sent, under the field the exchange names.
fn refresh_sent(c: Call, field: []const u8, want: []const u8) !void {
    const pair = try std.fmt.allocPrint(h.A(), "\"{s}\":\"{s}\"", .{ field, want });
    if (!contains(c.body orelse "", pair)) std.debug.print("expected {s} in {s}\n", .{ pair, c.body orelse "" });
    try testing.expect(contains(c.body orelse "", pair));
}

test "secrets sets: a refresh scheme asks the chain for its refresh token by that record's id" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(refresh_alone) orelse return setSkip("no set of this SDK sends a refresh scheme with a declared exchange");
    const scheme = fh.schemes_of(set)[0];
    const exchange = h.getp(scheme, "exchange");
    const slot = h.getp(scheme, "slot");
    const token = h.get_str(slot, "token") orelse "";
    const refresh = h.get_str(slot, "refresh") orelse "";
    const field = h.get_str(exchange, "request") orelse "refresh_token";

    var w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    w.tokenpath = token_path(exchange);
    w.tokenfield = h.get_str(exchange, "response") orelse "access_token";
    var client = try set_client(w, "http://grant.test/api", holding(named(set), &.{.{ token, "CALLER01" }}), secrets_opts(memory(&.{
        .{ refresh, "CHAINREFRESH01" },
        .{ token, "WRONGREFRESH01" },
    }), h.jo(&.{.{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) }})));
    var res = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));
    if (!(h.get_bool(res, "ok") orelse false)) std.debug.print("{s}\n", .{h.jsonify_compact(res)});
    try testing.expect(h.get_bool(res, "ok") orelse false);
    const api = w.api();
    try testing.expectEqual(@as(usize, 2), api.len);
    try carried_is(api[0], scheme, formed(scheme, "CALLER01"));
    try carried_is(api[1], scheme, formed(scheme, "ACCESS01"));
    var refreshed = token_calls(w);
    try testing.expectEqual(@as(usize, 1), refreshed.len);
    try refresh_sent(refreshed[0], field, "CHAINREFRESH01");
    set_seen.refresh += 1;

    // Where the chain holds it under the credential's name alone, as 5.1.0
    // asked for it, the exchange still finds it.
    w = Wire.new();
    w.apistatus = &.{ 401, 200 };
    w.tokenpath = token_path(exchange);
    w.tokenfield = h.get_str(exchange, "response") orelse "access_token";
    client = try set_client(w, "http://grant.test/api", holding(named(set), &.{.{ token, "CALLER01" }}), secrets_opts(memory(&.{
        .{ token, "OLDREFRESH01" },
    }), h.jo(&.{.{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) }})));
    res = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));
    if (!(h.get_bool(res, "ok") orelse false)) std.debug.print("{s}\n", .{h.jsonify_compact(res)});
    try testing.expect(h.get_bool(res, "ok") orelse false);
    refreshed = token_calls(w);
    try testing.expectEqual(@as(usize, 1), refreshed.len);
    try refresh_sent(refreshed[0], field, "OLDREFRESH01");
    set_seen.credname += 1;
}

// The feature places what it resolved at the transport, so the wire is read.
test "secrets sets: each value given in code reaches its own scheme where two records meet as environment names" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    const set = find_set(several_met) orelse return setSkip("no set of this SDK sends two keys whose records meet as environment names");
    const ids = fh.set_ids(set);
    var entries: std.ArrayList([2][]const u8) = .empty;
    for (ids, 0..) |id, i| try entries.append(h.A(), .{ id, try std.fmt.allocPrint(h.A(), "GIVEN0{d}", .{i}) });
    const w = Wire.new();
    const client = try set_client(w, BASE, holding(named(set), entries.items), secrets_opts(h.ja(&.{}), vnull()));
    const res = direct_probe(client);
    try testing.expect(h.get_bool(res, "ok") orelse false);
    for (fh.schemes_of(set)) |scheme| {
        const id = fh.slot_ids(scheme)[0];
        try carried_is(w.api()[0], scheme, formed(scheme, try std.fmt.allocPrint(h.A(), "GIVEN0{d}", .{index_of(id, ids)})));
    }
    set_seen.given += ids.len;
}

// A field of a form body, decoded.
fn form_field(body: []const u8, key: []const u8) ?[]const u8 {
    var pairs = std.mem.splitScalar(u8, body, '&');
    while (pairs.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
        if (!std.mem.eql(u8, pct_decode(pair[0..eq]), key)) continue;
        const raw = h.A().dupe(u8, if (eq < pair.len) pair[eq + 1 ..] else "") catch return null;
        std.mem.replaceScalar(u8, raw, '+', ' ');
        return pct_decode(raw);
    }
    return null;
}

test "secrets sets: each client scheme asks for its token with the scope its own exchange declares" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var any = false;
    for (fh.sets()) |set| {
        if (!client_scoped(set)) continue;
        any = true;
        const scheme = fh.schemes_of(set)[0];
        const exchange = h.getp(scheme, "exchange");
        const slot = h.getp(scheme, "slot");
        const w = Wire.new();
        w.tokenpath = token_path(exchange);
        w.tokenfield = h.get_str(exchange, "response") orelse "access_token";
        const opts = holding(named(set), &.{
            .{ h.get_str(slot, "id") orelse "", "CLIENT01" },
            .{ h.get_str(slot, "secret") orelse "", "SECRET01" },
        });
        const client = try set_client(w, "http://grant.test/api", opts, secrets_opts(h.ja(&.{}), h.jo(&.{
            .{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) },
        })));
        const res = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));
        if (!(h.get_bool(res, "ok") orelse false)) std.debug.print("{s}: {s}\n", .{ h.get_str(set, "name") orelse "", h.jsonify_compact(res) });
        try testing.expect(h.get_bool(res, "ok") orelse false);
        const refreshed = token_calls(w);
        try testing.expectEqual(@as(usize, 1), refreshed.len);
        const scope = form_field(refreshed[0].body orelse "", "scope") orelse "";
        const want = h.get_str(exchange, "scope") orelse "";
        if (!std.mem.eql(u8, want, scope)) std.debug.print("{s}: {s}\n", .{ h.get_str(set, "name") orelse "", refreshed[0].body orelse "" });
        try testing.expectEqualStrings(want, scope);
        set_seen.scope += 1;
    }
    if (!any) return setSkip("no set of this SDK sends a client scheme whose exchange declares a scope");
}

// A provider holding a record's value, which a case sets between requests.
const Late = struct {
    name: []const u8,
    value: ?[]const u8 = null,

    fn new(name: []const u8) *Late {
        const l = h.A().create(Late) catch unreachable;
        l.* = .{ .name = name };
        return l;
    }

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Late = @ptrCast(@alignCast(p));
        if (arg == .string and std.mem.eql(u8, arg.string, self.name)) {
            if (self.value) |v| return h.vstr(v);
        }
        return vnull();
    }

    fn fn_val(self: *Late) Value {
        return h.callable(@ptrCast(self), call);
    }
};

test "secrets sets: a set the chain resolves in part is asked again on the next request" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    var any = false;
    for (fh.sets()) |set| {
        if (!key_beside_refresher(set)) continue;
        any = true;
        var refresher: Value = vnull();
        var key: Value = vnull();
        for (fh.schemes_of(set)) |s| {
            if (refreshing_kind(s)) refresher = s;
            if (raw_kind(s)) key = s;
        }
        const exchange = h.getp(refresher, "exchange");
        const slot = h.getp(refresher, "slot");
        var given: std.ArrayList([2][]const u8) = .empty;
        if (kind_is(refresher, "client")) {
            try given.append(h.A(), .{ h.get_str(slot, "id") orelse "", "CLIENT01" });
            try given.append(h.A(), .{ h.get_str(slot, "secret") orelse "", "SECRET01" });
        } else {
            try given.append(h.A(), .{ h.get_str(slot, "refresh") orelse "", "REFRESH01" });
        }
        const w = Wire.new();
        w.tokenpath = token_path(exchange);
        w.tokenfield = h.get_str(exchange, "response") orelse "access_token";
        // The environment is copied at construction, so the chain's value
        // changes between the requests in a provider of the case's own.
        const late = Late.new(fh.slot_ids(key)[0]);
        const client = try set_client(w, "http://grant.test/api", holding(named(set), given.items), secrets_opts(h.ja(&.{late.fn_val()}), h.jo(&.{
            .{ "exchange", h.jo(&.{.{ "active", h.vbool(true) }}) },
        })));

        const first = client.direct(h.jo(&.{.{ "path", h.vstr("/one") }}));
        late.value = "LATEKEY01";
        const second = client.direct(h.jo(&.{.{ "path", h.vstr("/two") }}));

        if (!(h.get_bool(first, "ok") orelse false)) std.debug.print("{s}: {s}\n", .{ h.get_str(set, "name") orelse "", h.jsonify_compact(first) });
        try testing.expect(h.get_bool(first, "ok") orelse false);
        if (!(h.get_bool(second, "ok") orelse false)) std.debug.print("{s}: {s}\n", .{ h.get_str(set, "name") orelse "", h.jsonify_compact(second) });
        try testing.expect(h.get_bool(second, "ok") orelse false);
        const api = w.api();
        try testing.expectEqual(@as(usize, 2), api.len);
        try testing.expect(carried(api[0], key) == null);
        try carried_is(api[1], key, formed(key, "LATEKEY01"));
        try carried_is(api[1], refresher, formed(refresher, "ACCESS01"));
        set_seen.again += 1;
    }
    if (!any) return setSkip("no set of this SDK sends a key beside a scheme that refreshes its token");
}

test "secrets sets: what the set tests asked of the chain" {
    if (!present() or !placesCredential()) return error.SkipZigTest;
    std.debug.print("\nsecrets: sets asked the chain for {d} record(s) of {d} set(s) of several schemes, {d} Basic set(s) and {d} signing set(s), and spent the caller's token first in {d} client set(s)\n", .{
        set_seen.records, set_seen.several, set_seen.basic, set_seen.signing, set_seen.first,
    });
    std.debug.print("secrets: refresh sets asked the chain for the refresh token by its own id in {d} set(s), and by the credential's name where that held none in {d}\n", .{
        set_seen.refresh, set_seen.credname,
    });
    std.debug.print("secrets: {d} value(s) given in code reached their own scheme, {d} token request(s) carried their scheme's scope, and {d} set(s) resolved in part were asked again\n", .{
        set_seen.given, set_seen.scope, set_seen.again,
    });
    std.debug.print("secrets: the caller's credential went out beside {d} set(s) resolved in part, gave way to {d} other set(s), and went out for {d} that resolved none\n", .{
        set_seen.beside, set_seen.gave, set_seen.alone,
    });
}
