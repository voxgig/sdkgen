// The API, another server beside it, and a client whose features and transport
// a test chooses. This target ships no transport, so both servers answer as the
// client's `system.fetch`, which follows no redirect itself. 127.0.0.1 and
// localhost differ as hosts, so as origins.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");

const h = sdk.h;
const Value = sdk.Value;
const Context = sdk.Context;
const Fetcher = sdk.Fetcher;
const E = sdk.h.E;

pub const KEY = "APIKEY-canary-k4f8w2";
pub const BEARER = "BEARER-canary-b7d2x5";
pub const REFRESH = "REFRESH-canary-r3n6y8";
pub const REFRESHED = "REFRESHED-canary-t9q1z4";
pub const OPT = "OPTION-canary-o5h3j7";
pub const COOKIE = "COOKIE-canary-c2m8l6";
pub const HSECRET = "HMAC-secret-s6v4p9";
pub const STATED = "STATED-canary-l1k5m3";
pub const CAPSIG = "CAPSIG-p9o8i7u6y5";
pub const CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request";
pub const CAPTOKEN = "captok-7";

/// As a store signs a download, plain values beside the secret ones.
pub const SIGNED = "/file?X-Amz-Algorithm=HMAC-SHA256" ++
    "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600" ++
    "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=captok-7&X-Amz-Signature=CAPSIG-p9o8i7u6y5" ++
    "&response-content-type=application%2Foctet-stream" ++
    "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav";

const CREDENTIAL_NAMES = [_][]const u8{ "authorization", "cookie", "x-api-key", "x-hmac" };

pub const API = "http://127.0.0.1:41000";
/// The other server, at the address an operation may declare, and under a name
/// that nothing declares.
pub const DECLARED = "http://127.0.0.1:42000";
pub const OTHERHOST = "http://localhost:42000";

/// The gated features this SDK holds, which its root exports only then.
pub const SIGNS = @hasDecl(sdk, "HmacFeature");
pub const REFRESHES = @hasDecl(sdk, "SecretsFeature");

// The options that hold the signing key here: every SDK has them, and nothing
// these cases send reads them.
const KEY_ID = "path.prefix";
const KEY_SECRET = "path.suffix";

fn parsed(text: []const u8) Value {
    const json = std.json.parseFromSliceLeaky(std.json.Value, h.A(), text, .{}) catch unreachable;
    return sdk.vs.fromStdJson(h.A(), json) catch unreachable;
}

/// PayConex's format, signing into a header of its own.
pub fn hmac_scheme() Value {
    return parsed("{\"name\":\"hmac\",\"kind\":\"hmac\"," ++
        "\"slot\":{\"id\":\"" ++ KEY_ID ++ "\",\"secret\":\"" ++ KEY_SECRET ++ "\"}," ++
        "\"credential\":[\"" ++ KEY_ID ++ "\",\"" ++ KEY_SECRET ++ "\"]," ++
        \\"hmac":{"header":"x-hmac",
        \\"value":["Hmac id=\"","id","\", nonce=\"","nonce","\", timestamp=\"","timestamp",
        \\"\", response=\"","signature","\""],
        \\"sign":["","method"," ","path","\n","nonce","\n","timestamp","\n\n","bodyhash",""],
        \\"digest":"sha256","decode":"utf8","output":"hex",
        \\"body":{"digest":"sha256","output":"hex"},"nonce":{"bytes":32,"output":"hex"},
        \\"time":"unix","path":"path"}}
    );
}

/// The scheme a refreshed token goes to, beside the one that signs.
pub fn bearer_scheme() Value {
    return parsed(
        \\{"name":"bearer","kind":"bearer","slot":{"token":"token"},"credential":["token"],
        \\"auth":{"in":"header","name":"Authorization","prefix":"Bearer"}}
    );
}

/// A copy of a map with one value of its own: the generated config is shared.
pub fn with(map: Value, key: []const u8, value: Value) Value {
    const out = h.omap();
    for (h.items_vec(map)) |kv| h.setp(out, kv.k, kv.v);
    h.setp(out, key, value);
    return out;
}

/// A client of these options, each where this SDK sets it.
pub fn made(options: Value) *sdk.SDK {
    return switch (sdk.SDK.new(fh.at_path(options))) {
        .ok => |client| client,
        .err => |e| std.debug.panic("{s}", .{e.msg}),
    };
}

pub const At = enum { api, other };

/// One request as a server received it, its header names in lower case.
pub const Arrival = struct {
    at: At,
    origin: []const u8,
    method: []const u8,
    url: []const u8,
    headers: Value,
    body: []const u8,

    pub fn header(self: Arrival, name: []const u8) []const u8 {
        return h.get_str(self.headers, name) orelse "";
    }

    pub fn holds(self: Arrival, text: []const u8) bool {
        return null != std.mem.indexOf(u8, self.url, text) or self.header_holds(text);
    }

    pub fn header_holds(self: Arrival, text: []const u8) bool {
        for (h.items_vec(self.headers)) |kv| {
            if (null != std.mem.indexOf(u8, kv.v.string, text)) return true;
        }
        return false;
    }

    /// Its method and its whole URL.
    pub fn line(self: Arrival) []const u8 {
        return std.fmt.allocPrint(h.A(), "{s} {s}{s}", .{ self.method, self.origin, self.url }) catch "";
    }
};

pub const World = struct {
    arrivals: std.ArrayList(Arrival) = .empty,
    signatures: std.ArrayList([]const u8) = .empty,
    refreshes: usize = 0,
    spent: bool = false,
    /// Where the API redirects a request for any other path of its own.
    moved: []const u8 = "",
    /// Whether an answer's body is a stream, as a file's is.
    streams: bool = false,

    pub fn new() *World {
        const world = h.A().create(World) catch unreachable;
        world.* = .{};
        return world;
    }

    pub fn fetch(self: *World) Value {
        return h.callable(@ptrCast(self), call);
    }

    pub fn reset(self: *World) void {
        self.arrivals = .empty;
        self.refreshes = 0;
    }

    pub fn at(self: *World, where: At) []const Arrival {
        var out: std.ArrayList(Arrival) = .empty;
        for (self.arrivals.items) |arrival| {
            if (where == arrival.at) out.append(h.A(), arrival) catch {};
        }
        return out.items;
    }

    /// Every canary a request to another origin must not carry, wherever it hides.
    pub fn leaked(self: *World, arrival: Arrival) []const u8 {
        var found: std.ArrayList([]const u8) = .empty;
        var canaries: std.ArrayList([]const u8) = .empty;
        canaries.appendSlice(h.A(), &.{ KEY, BEARER, REFRESH, REFRESHED, OPT, COOKIE, HSECRET }) catch {};
        canaries.appendSlice(h.A(), self.signatures.items) catch {};
        for (canaries.items) |canary| {
            if (arrival.holds(canary) or null != std.mem.indexOf(u8, arrival.body, canary)) found.append(h.A(), canary) catch {};
        }
        for (CREDENTIAL_NAMES) |name| {
            if (h.getp(arrival.headers, name) != .null) found.append(h.A(), name) catch {};
        }
        return std.mem.join(h.A(), ", ", found.items) catch "";
    }

    fn call(ptr: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *World = @ptrCast(@alignCast(ptr));
        const sent = received(h.get_elem(arg, h.vnum(0), h.vnull()).string, h.get_elem(arg, h.vnum(1), h.vnull()));
        self.arrivals.append(h.A(), sent) catch {};
        const signature = sent.header("x-hmac");
        if (sent.at == .api and 0 < signature.len) self.signatures.append(h.A(), signature) catch {};
        const path = sent.url[0 .. std.mem.indexOfScalar(u8, sent.url, '?') orelse sent.url.len];
        const answer = if (sent.at == .api) self.api_reply(sent, path) else other_reply(path);
        if (self.streams) h.setp(answer, "stream", chunked(&.{"BYTES"}));
        return answer;
    }

    fn api_reply(self: *World, sent: Arrival, path: []const u8) Value {
        if (std.mem.eql(u8, "/token", path)) {
            self.refreshes += 1;
            return json_reply(200, h.jo(&.{.{ "access_token", h.vstr(REFRESHED) }}));
        }
        // The token a client holds before its first call there is spent.
        if (std.mem.eql(u8, "/guarded", path)) {
            defer self.spent = true;
            return if (self.spent and sent.holds(REFRESHED)) ok_reply() else json_reply(403, h.omap());
        }
        if (std.mem.eql(u8, "/up", path)) return moved_to(307, DECLARED ++ "/landed");
        if (std.mem.eql(u8, "/up-other", path)) return moved_to(307, OTHERHOST ++ "/landed");
        if (std.mem.eql(u8, "/away-back", path)) return moved_to(307, OTHERHOST ++ "/back");
        if (std.mem.eql(u8, "/signed", path)) return moved_to(302, OTHERHOST ++ SIGNED);
        if (std.mem.eql(u8, "/created", path)) {
            const record = h.jo(&.{.{ "id", h.vstr("c1") }});
            return fh.fh_response(201, record, with(json_type(), "location", h.vstr(OTHERHOST ++ SIGNED)));
        }
        if (std.mem.eql(u8, "/files/next", path)) return moved_to(307, "/ok?next=https://files.example.test/a");
        const again = std.mem.eql(u8, "/files/again", path);
        if (again and null == std.mem.indexOfScalar(u8, sent.url, '?')) return moved_to(307, "?token=1");
        const own = again or std.mem.eql(u8, "/home", path) or std.mem.eql(u8, "/ok", path);
        return if (own or 0 == self.moved.len) ok_reply() else moved_to(307, self.moved);
    }
};

fn other_reply(path: []const u8) Value {
    if (std.mem.eql(u8, "/denied", path)) return json_reply(403, h.omap());
    if (std.mem.eql(u8, "/unauthorized", path)) return json_reply(401, h.omap());
    if (std.mem.eql(u8, "/hop", path)) return moved_to(302, OTHERHOST ++ "/landed");
    if (std.mem.eql(u8, "/hop-same", path)) return moved_to(302, "/landed");
    if (std.mem.eql(u8, "/back", path)) return moved_to(307, API ++ "/home");
    const record = h.jo(&.{ .{ "id", h.vstr("landed") }, .{ "title", h.vstr("Landed") } });
    return fh.fh_response(200, record, with(json_type(), "x-cost", h.vstr("5")));
}

fn json_type() Value {
    return h.jo(&.{.{ "content-type", h.vstr("application/json") }});
}

fn json_reply(status: i64, data: Value) Value {
    return fh.fh_response(status, data, json_type());
}

fn ok_reply() Value {
    return json_reply(200, h.jo(&.{.{ "ok", h.vbool(true) }}));
}

fn moved_to(status: i64, to: []const u8) Value {
    return fh.fh_response(status, h.vnull(), h.jo(&.{.{ "location", h.vstr(to) }}));
}

fn received(url: []const u8, def: Value) Arrival {
    const start = "http://".len;
    const path = std.mem.indexOfAnyPos(u8, url, start, "/?#") orelse url.len;
    const rest = url[path .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
    const headers = h.omap();
    for (h.items_vec(h.getp(def, "headers"))) |kv| {
        if (h.is_noval(kv.v)) continue;
        const name = std.ascii.allocLowerString(h.A(), kv.k) catch kv.k;
        const text = sdk.utilmod.header_text(name, kv.v);
        const sent = h.get_str(headers, name) orelse {
            h.setp(headers, name, h.vstr(text));
            continue;
        };
        h.setp(headers, name, h.vstr(std.fmt.allocPrint(h.A(), "{s}, {s}", .{ sent, text }) catch text));
    }
    return .{
        .at = if (std.mem.eql(u8, API, url[0..path])) .api else .other,
        .origin = url[0..path],
        .method = h.get_str(def, "method") orelse "GET",
        .url = if (std.mem.startsWith(u8, rest, "/")) rest else std.mem.concat(h.A(), u8, &.{ "/", rest }) catch rest,
        .headers = headers,
        .body = body_text(h.getp(def, "body")),
    };
}

fn body_text(body: Value) []const u8 {
    if (body == .string) return body.string;
    var out: std.ArrayList(u8) = .empty;
    while (body == .function) {
        const chunk = h.call_vfn(body, h.vnull());
        if (chunk != .string or 0 == chunk.string.len) break;
        out.appendSlice(h.A(), chunk.string) catch {};
    }
    return out.items;
}

const Chunks = struct {
    left: []const []const u8,

    fn call(ptr: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *Chunks = @ptrCast(@alignCast(ptr));
        if (0 == self.left.len) return h.vstr("");
        defer self.left = self.left[1..];
        return h.vstr(self.left[0]);
    }
};

/// A body read a chunk at a time, the empty one its end.
pub fn chunked(parts: []const []const u8) Value {
    const chunks = h.A().create(Chunks) catch unreachable;
    chunks.* = .{ .left = h.A().dupe([]const u8, parts) catch unreachable };
    return h.callable(@ptrCast(chunks), Chunks.call);
}

/// A wrapper over the client's transport, which hands `inner` what it will.
pub const Wrap = struct {
    call: *const fn (self: *const Wrap, ctx: *Context, url: []const u8, def: Value) E!Value,
    name: []const u8 = "",
    value: Value = .{ .null = {} },
    url: []const u8 = "",
    inner: Fetcher = undefined,

    fn over(self: Wrap, inner: Fetcher) Fetcher {
        const held = h.A().create(Wrap) catch unreachable;
        held.* = self;
        held.inner = inner;
        return .{ .ctx = @ptrCast(held), .call = through };
    }

    fn through(ptr: *anyopaque, ctx: *Context, url: []const u8, def: Value) E!Value {
        const self: *const Wrap = @ptrCast(@alignCast(ptr));
        return self.call(self, ctx, url, def);
    }
};

/// What a request came to: the transport's answer, or the error it ended in.
pub const Answer = struct {
    value: Value = .{ .null = {} },
    err: ?*sdk.ProjectNameError = null,

    pub fn of(ctx: *Context, got: E!Value) Answer {
        return .{ .value = got catch return .{ .err = ctx.take_err() } };
    }

    pub fn status(self: Answer) i64 {
        const code = h.getp(self.value, "status");
        return if (code == .null) -1 else h.to_int(code);
    }
};

/// What a case gives its client beside the world's API as its base.
pub const Case = struct {
    features: []const fh.FeatSpec = &.{},
    transport: ?Fetcher = null,
    wrap: ?Wrap = null,
    options: Value = .{ .null = {} },
    schemes: ?[]const Value = null,
};

pub const Stack = struct {
    client: *sdk.SDK,
    utility: *sdk.Utility,
    rootctx: *Context,

    /// A client as the generated constructor leaves it: the options, the clean
    /// registry, the check of a bare request in front of the transport, and the
    /// features' wrappers over it, in the order given. Its schemes are the
    /// case's, which this SDK need not declare.
    pub fn new(world: *World, case: Case) Stack {
        const cookie = "origin-probe=" ++ COOKIE;
        const given = h.jo(&.{
            .{ "base", h.vstr(API) },
            .{ "headers", h.jo(&.{ .{ "x-opt", h.vstr(OPT) }, .{ "cookie", h.vstr(cookie) } }) },
            .{ "auth", fh.auth_off() },
            .{ "system", h.jo(&.{.{ "fetch", world.fetch() }}) },
        });
        for (h.items_vec(case.options)) |kv| h.setp(given, kv.k, kv.v);
        const client = made(given);
        client.features.clearRetainingCapacity();
        client.hopSigner = null;

        const options = fh.at_path(given);
        const place = sdk.option.place;
        place(options, sdk.option.path("auth.active"), h.vbool(true));
        place(options, sdk.option.path(KEY_ID), h.vstr(KEY));
        place(options, sdk.option.path(KEY_SECRET), h.vstr(HSECRET));

        const own = client.get_root_ctx().config;
        const kept = h.getp(own, "options");
        const defaults = if (kept == .object) h.clone(kept) else h.omap();
        place(defaults, sdk.option.path("auth"), h.jo(&.{.{ "active", h.vbool(true) }}));
        const set = h.jo(&.{
            .{ "name", h.vstr("origin") },
            .{ "scheme", h.ja(case.schemes orelse &.{hmac_scheme()}) },
        });

        const utility = client.get_utility();
        utility.fetcher = sdk.origin.bare_guard(case.transport orelse sdk.Utility.new().fetcher);
        const rootctx = utility.make_context(.{
            .client = client,
            .utility = utility,
            .config = with(with(own, "options", defaults), "sets", h.ja(&.{set})),
            .options = options,
            .shared = h.omap(),
            .cleancfg = client.get_root_ctx().cleancfg,
        }, null);
        for ([_][]const u8{ KEY, HSECRET, cookie }) |secret| utility.clean_add(rootctx, secret);

        for (case.features) |one| {
            var on = h.jo(&.{.{ "active", h.vbool(true) }});
            for (h.items_vec(one.options)) |kv| on = with(on, kv.k, kv.v);
            one.feat.callInit(rootctx, on);
            client.features.append(h.A(), one.feat) catch unreachable;
        }
        if (case.wrap) |wrap| utility.fetcher = wrap.over(utility.fetcher);
        return .{ .client = client, .utility = utility, .rootctx = rootctx };
    }

    pub fn ctx(self: Stack, point: Value) *Context {
        return self.utility.make_context(.{ .point = point }, self.rootctx);
    }

    /// The context of a file's transfer, whose redirects alone the SDK follows
    /// itself: any other request's are the supplied fetch's own.
    pub fn filed(self: Stack, point: Value) *Context {
        const ctrl = sdk.Control.make();
        ctrl.transfer = reading();
        return self.utility.make_context(.{ .point = point, .ctrl_obj = ctrl }, self.rootctx);
    }

    /// An API request, as the pipeline hands one to the transport.
    pub fn get(self: Stack, on: *Context, url: []const u8) Answer {
        const def = h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "headers", api_headers() } });
        return .of(on, self.utility.fetch(on, url, def));
    }

    pub fn bare(self: Stack, on: *Context, url: []const u8, given: Value) Answer {
        _ = self;
        return .of(on, sdk.utilmod.bare_request(on, url, given));
    }

    /// What the client masks in every call.
    pub fn kept_values(self: Stack) []const u8 {
        return h.stringify(h.getp(self.rootctx.cleancfg, "values"));
    }

    pub fn signed(self: Stack) i64 {
        if (comptime !SIGNS) return 0;
        for (self.client.features.items) |f| {
            if (!std.mem.eql(u8, "hmac", f.name())) continue;
            return @as(*sdk.HmacFeature, @ptrCast(@alignCast(f.ptr))).track.signed;
        }
        return 0;
    }
};

pub fn reading() *sdk.Transfer {
    return sdk.Transfer.make("body", "read");
}

/// The signer, where this SDK holds one, and what is given beside it.
pub fn signing(more: []const fh.FeatSpec) []const fh.FeatSpec {
    var out: std.ArrayList(fh.FeatSpec) = .empty;
    if (comptime SIGNS) out.append(h.A(), .{ .feat = sdk.HmacFeature.make(), .options = h.vnull() }) catch {};
    out.appendSlice(h.A(), more) catch {};
    return out.items;
}

/// The secrets feature, whose chain reads the signing key off the options,
/// exchanging its refresh token on these statuses.
pub fn refreshing(statuses: []const i64) fh.FeatSpec {
    const on = h.olist();
    for (statuses) |status| on.array.append(h.vnum(status)) catch {};
    return .{ .feat = sdk.SecretsFeature.make(), .options = h.jo(&.{.{ "exchange", h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "url", h.vstr(API ++ "/token") },
        .{ "statuses", on },
        .{ "refresh", h.vstr(REFRESH) },
    }) }}) };
}

/// What the pipeline gives an API request before the transport.
pub fn api_headers() Value {
    return h.jo(&.{
        .{ "authorization", h.vstr("Bearer " ++ BEARER) },
        .{ "x-api-key", h.vstr(KEY) },
        .{ "x-opt", h.vstr(OPT) },
        .{ "cookie", h.vstr("origin-probe=" ++ COOKIE) },
    });
}

/// A point that declares a server on an origin of its own.
pub fn declaring(server: []const u8) Value {
    const url = std.mem.concat(h.A(), u8, &.{ server, "/api/2.0" }) catch server;
    return h.jo(&.{.{ "servers", h.ja(&.{h.jo(&.{.{ "url", h.vstr(url) }})}) }});
}

/// An answer that prices itself, from no origin.
pub fn priced(_: i64, _: *Context, _: Value) E!Value {
    return fh.fh_response(200, h.omap(), with(json_type(), "x-cost", h.vstr("5")));
}
