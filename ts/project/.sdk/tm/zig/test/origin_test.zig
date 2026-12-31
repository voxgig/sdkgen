// The API's origins are the client's base, the servers a point declares, for
// that point, the origins a link declares, for that link, and, without a base,
// the URL a direct() call was given. A request to any other origin is built
// bare and sent bare.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const sim = @import("origin.zig");

const h = sdk.h;
const testing = std.testing;
const origin = sdk.origin;
const Value = sdk.Value;
const Context = sdk.Context;
const E = sdk.h.E;
const World = sim.World;
const Stack = sim.Stack;

const BASE = "https://api.example.test";
const LANDED = sim.DECLARED ++ "/landed";

fn vnull() Value {
    return h.vnull();
}

fn skipped(why: []const u8) error{SkipZigTest} {
    std.debug.print("SKIP {s}\n", .{why});
    return error.SkipZigTest;
}

fn lacking(names: []const []const u8) error{SkipZigTest} {
    _ = fh.fh_present(names);
    return error.SkipZigTest;
}

fn same(label: []const u8, expected: []const u8, actual: []const u8) !void {
    errdefer std.debug.print("in {s}\n", .{label});
    try testing.expectEqualStrings(expected, actual);
}

fn count(label: []const u8, expected: i64, actual: anytype) !void {
    errdefer std.debug.print("in {s}\n", .{label});
    try testing.expectEqual(expected, @as(i64, @intCast(actual)));
}

fn joined(items: []const []const u8) []const u8 {
    return std.mem.join(h.A(), "\n", items) catch "";
}

fn sent_as(method: []const u8, headers: Value) Value {
    const given = h.jo(&.{ .{ "method", h.vstr(method) }, .{ "headers", headers } });
    if (std.mem.eql(u8, "PUT", method)) h.setp(given, "body", h.vstr("BYTES"));
    return given;
}

fn stated_headers() Value {
    return h.jo(&.{
        .{ "content-type", h.vstr("application/octet-stream") },
        .{ "range", h.vstr("bytes=0-9") },
    });
}

fn refused(label: []const u8, answer: sim.Answer, word: []const u8, values: []const []const u8) !void {
    errdefer std.debug.print("in {s}: {s}\n", .{ label, if (answer.err) |e| e.msg else "not refused" });
    const e = answer.err orelse return error.NotRefused;
    try testing.expectEqualStrings("binary_link_refused", e.code);
    try testing.expect(null != std.mem.indexOf(u8, e.msg, word));
    for (values) |value| try testing.expect(null == std.mem.indexOf(u8, e.msg, value));
}

fn bare(stack: Stack, url: []const u8, given: Value) sim.Answer {
    return stack.bare(stack.ctx(vnull()), url, given);
}

fn get(stack: Stack, point: Value, url: []const u8) sim.Answer {
    return stack.get(stack.ctx(point), url);
}

// --- a point carries the servers it declares -----------------------------------

test "origin: a point carries the servers it declares" {
    const list = h.ja(&.{
        h.jo(&.{.{ "url", h.vstr("https://upload.example.test/api/2.0") }}),
        h.jo(&.{
            .{ "url", h.vstr("https://eu.upload.example.test") },
            .{ "variables", h.jo(&.{.{ "region", h.vstr("eu") }}) },
        }),
    });
    const point = sdk.Point.make(h.jo(&.{.{ "servers", list }}));
    try testing.expect(h.veq(list, point.servers));
    try testing.expect(.null == sdk.Point.make(h.omap()).servers);
}

test "origin: a point carries the links its answer hands out" {
    const list = h.ja(&.{h.jo(&.{ .{ "url", h.vstr("url") }, .{ "slot", h.vstr("audio") }, .{ "dir", h.vstr("read") } })});
    try testing.expect(h.veq(list, sdk.Point.make(h.jo(&.{.{ "links", list }})).links));
    try testing.expect(.null == sdk.Point.make(h.omap()).links);
}

// --- the origins of the API ----------------------------------------------------

fn servers(declared: []const Value) Value {
    return h.jo(&.{.{ "servers", h.ja(declared) }});
}

fn server(url: []const u8) Value {
    return h.jo(&.{.{ "url", h.vstr(url) }});
}

// A call of a client with this base and these server variables, on a point.
fn reaching(base: []const u8, variable: Value, point: Value) *Context {
    return called(sim.made(h.jo(&.{
        .{ "base", h.vstr(base) },
        .{ "server", h.jo(&.{.{ "variable", variable }}) },
        .{ "auth", fh.auth_off() },
    })), point);
}

fn called(client: *sdk.SDK, point: Value) *Context {
    return client.get_utility().make_context(.{ .point = point }, client.get_root_ctx());
}

fn owned(expected: bool, ctx: *Context, url: []const u8, link: Value) !void {
    errdefer std.debug.print("in {s}\n", .{url});
    try testing.expectEqual(expected, origin.api_origin(ctx, url, link));
}

test "origin: the client's base is the API's" {
    const ctx = reaching(BASE ++ "/v1", h.omap(), vnull());
    for ([_][]const u8{
        "https://api.example.test/v2/x",
        "https://API.example.test",
        "https://api.example.test:443/x",
        "HTTPS://api.example.test/v1/a?b=c#d",
        "https://user:pw@api.example.test/x",
    }) |url| try owned(true, ctx, url, vnull());
    for ([_][]const u8{
        "http://api.example.test/v1/x",
        "https://api.example.test:8443/v1/x",
        "https://upload.example.test/v1/x",
        "https://example.test/v1",
        "https://api.example.test.evil.test/v1",
        "https://user:pw@api.example.test.evil.test/",
        "//api.example.test/x",
        "/v1/x",
        "v1/x",
        "",
        "not a url",
        "file:///etc/passwd",
    }) |url| try owned(false, ctx, url, vnull());
}

// A caller's fetch reads the URL with a parser of its own, so a text that two
// parsers could read as two hosts names no origin.
test "origin: a URL that a fetch could read another way names no origin" {
    for ([_][2][]const u8{
        .{ "https://a.example.test:443/x", "https://a.example.test" },
        .{ "http://a.example.test:80", "http://a.example.test" },
        .{ "https://a.example.test:/x", "https://a.example.test" },
        .{ "http://[::1]:8080/x", "http://[::1]:8080" },
        .{ "https://b.example.test\\@a.example.test/", "" },
        .{ "https://a.example.test\t/x", "" },
        .{ "https://%61.example.test/", "" },
        .{ "https://a.example.test:99999/", "" },
        .{ "https://a.example.test:x/", "" },
        .{ "http://[::1", "" },
        .{ "https://", "" },
    }) |pair| try same(pair[0], pair[1], origin.origin_of(pair[0]));
}

test "origin: a declared server is the API's for its point alone" {
    const declared = servers(&.{ server("https://upload.example.test/api/2.0"), server("https://{region}.example.test") });
    const ctx = reaching(BASE, h.omap(), declared);
    const upload = "https://upload.example.test/x";
    try owned(true, ctx, upload, vnull());
    try owned(false, ctx, "http://upload.example.test/x", vnull());
    try owned(false, ctx, "https://{region}.example.test/x", vnull());
    for ([_]Value{ h.omap(), vnull() }) |point| try owned(false, reaching(BASE, h.omap(), point), upload, vnull());
}

test "origin: a link's own is the API's for that link alone" {
    const ctx = reaching(BASE, h.omap(), h.omap());
    const link = h.jo(&.{.{ "origins", h.ja(&.{h.vstr("https://files.example.test")}) }});
    const file = "https://files.example.test/f";
    try testing.expect(h.veq(h.getp(link, "origins"), h.ja(origin.link_origins(link))));
    try owned(true, ctx, file, link);
    try owned(false, ctx, file, vnull());
    try owned(false, ctx, file, h.jo(&.{.{ "origins", h.ja(&.{}) }}));
    try owned(false, ctx, "https://files.example.test:444/f", link);
}

test "origin: a client without a base has none" {
    const ctx = reaching("", h.omap(), servers(&.{server("/relative")}));
    for ([_][]const u8{ BASE ++ "/x", "/relative", "" }) |url| try owned(false, ctx, url, vnull());
}

test "origin: a direct call's URL is the API's without a base" {
    for ([_][]const u8{ "", BASE }) |base| {
        const ctx = reaching(base, h.omap(), vnull());
        ctx.out_set("direct", .{ .val = h.jo(&.{
            .{ "path", h.vstr("https://files.example.test/direct") },
            .{ "query", h.omap() },
        }) });
        try owned(0 == base.len, ctx, "https://files.example.test/elsewhere", vnull());
        try owned(0 < base.len, ctx, BASE ++ "/elsewhere", vnull());
    }
}

// --- a declared server as the client reaches it --------------------------------

fn reached(ctx: *Context, declared: Value, url: []const u8, missing: []const []const u8) !void {
    const filled = origin.server_url(ctx, declared);
    try same(url, url, filled.url);
    try same(url, joined(missing), joined(filled.missing));
}

fn templated(url: []const u8, template: []const u8, variables: Value) Value {
    return h.jo(&.{ .{ "url", h.vstr(url) }, .{ "template", h.vstr(template) }, .{ "variables", variables } });
}

test "origin: a server takes the caller's variables by name" {
    const eu = "https://eu.files.example.test/v1";
    const variables = h.jo(&.{ .{ "region", h.vstr("eu") }, .{ "version", h.vstr("v1") } });
    const declared = templated(eu, "https://{region}.files.example.test/{version}", variables);
    try reached(reaching(BASE, h.omap(), vnull()), declared, eu, &.{});
    const given = reaching(BASE, h.jo(&.{ .{ "region", h.vstr("us") }, .{ "other", h.vstr("x") } }), vnull());
    try reached(given, declared, "https://us.files.example.test/v1", &.{});
    // Without the template, only a variable the URL still names can be given.
    try reached(given, h.jo(&.{ .{ "url", h.vstr(eu) }, .{ "variables", variables } }), eu, &.{});
}

test "origin: a server's variable without a value is missing" {
    const url = "https://{tenant}.example.test";
    try reached(reaching(BASE, h.omap(), vnull()), server(url), url, &.{"tenant"});
    const mock = sdk.test_sdk(vnull(), fh.at_path(h.jo(&.{.{ "base", h.vstr(BASE) }})));
    try reached(called(mock, vnull()), server(url), "https://test-tenant.example.test", &.{});
}

test "origin: a relative server is read against the base" {
    const ctx = reaching(BASE ++ "/v2/", h.omap(), vnull());
    try reached(ctx, server("/upload"), BASE ++ "/upload", &.{});
    try reached(ctx, server("upload"), BASE ++ "/v2/upload", &.{});
    const next = "/open?next=https://files.example.test/a";
    try reached(ctx, server(next), BASE ++ next, &.{});
    try reached(reaching(BASE ++ "/v2", h.omap(), vnull()), server("?version=2"), BASE ++ "/v2?version=2", &.{});
}

test "origin: a variable that opens the URL stands for its origin" {
    const files = "https://files.example.test/files";
    const declared = templated(files, "{origin}/files", h.jo(&.{.{ "origin", h.vstr("files.example.test") }}));
    const plain = reaching(BASE ++ "/v2/", h.omap(), vnull());
    try reached(plain, declared, files, &.{});
    const local = reaching(BASE ++ "/v2/", h.jo(&.{.{ "origin", h.vstr("http://localhost:9000") }}), vnull());
    try reached(local, declared, "http://localhost:9000/files", &.{});
    for ([_][2][]const u8{
        .{ "eu.example.test:8443", "https://eu.example.test:8443/v1" },
        .{ "/up", BASE ++ "/up/v1" },
    }) |pair| {
        const ctx = reaching(BASE ++ "/v2/", h.jo(&.{.{ "host", h.vstr(pair[0]) }}), vnull());
        try reached(ctx, server("{host}/v1"), pair[1], &.{});
    }
    try reached(plain, server("{host}/v1"), "{host}/v1", &.{"host"});
}

test "origin: a server's variable may be named with hyphens" {
    const url = "https://upload.box.test/api/2.0";
    const variables = h.jo(&.{.{ "box-upload-server", h.vstr("upload.box.test") }});
    const declared = templated(url, "https://{box-upload-server}/api/2.0", variables);
    const plain = reaching(BASE, h.omap(), vnull());
    try reached(plain, declared, url, &.{});
    const given = reaching(BASE, h.jo(&.{.{ "box-upload-server", h.vstr("eu.box.test") }}), vnull());
    try reached(given, declared, "https://eu.box.test/api/2.0", &.{});
    const tenant = "https://{tenant-id}.example.test";
    try reached(plain, server(tenant), tenant, &.{"tenant-id"});
}

test "origin: a server names the origin it is reached at" {
    const eu = templated("https://eu.example.test", "https://{region}.example.test", h.jo(&.{.{ "region", h.vstr("eu") }}));
    const us = reaching(BASE, h.jo(&.{.{ "region", h.vstr("us") }}), servers(&.{eu}));
    try owned(true, us, "https://us.example.test/f", vnull());
    try owned(false, us, "https://eu.example.test/f", vnull());
    const unfilled = reaching(BASE, h.omap(), servers(&.{server("https://{tenant}.example.test")}));
    try owned(false, unfilled, "https://acme.example.test/f", vnull());
}

// --- a request to another origin is built bare and sent bare -------------------

// A client that signs, and refreshes its token on these statuses.
fn signing(world: *World, statuses: []const i64, wrap: ?sim.Wrap) Stack {
    return Stack.new(world, .{
        .features = sim.signing(&.{sim.refreshing(statuses)}),
        .schemes = &.{ sim.hmac_scheme(), sim.bearer_scheme() },
        .wrap = wrap,
    });
}

// One call for the client's credentials, so what follows starts with them held.
fn resolved(world: *World, stack: Stack) !void {
    try count("the first call", 200, get(stack, vnull(), sim.API ++ "/ok").status());
    world.reset();
}

test "origin: control, the API gets every credential" {
    if (comptime !(sim.SIGNS and sim.REFRESHES)) return lacking(&.{ "hmac", "secrets" });
    const world = World.new();
    const stack = signing(world, &.{403}, null);
    try resolved(world, stack);
    try testing.expectEqual(200, get(stack, vnull(), sim.API ++ "/guarded").status());
    try testing.expectEqual(1, world.refreshes);
    var sent: std.ArrayList(sim.Arrival) = .empty;
    for (world.at(.api)) |arrival| {
        if (std.mem.eql(u8, "/guarded", arrival.url)) sent.append(h.A(), arrival) catch {};
    }
    try testing.expectEqual(2, sent.items.len);
    try testing.expect(sent.items[1].holds(sim.REFRESHED));
    for (sent.items) |arrival| {
        try testing.expect(0 < arrival.header("x-hmac").len);
        try testing.expectEqualStrings(sim.OPT, arrival.header("x-opt"));
    }
}

test "origin: another origin gets nothing of the client's" {
    if (comptime !(sim.SIGNS and sim.REFRESHES)) return lacking(&.{ "hmac", "secrets" });
    const world = World.new();
    const stack = signing(world, &.{403}, null);
    try resolved(world, stack);
    try testing.expectEqual(200, get(stack, vnull(), sim.API ++ "/guarded").status());
    try testing.expectEqual(1, world.refreshes);
    const signed = stack.signed();
    world.reset();

    const Ask = struct { method: []const u8, path: []const u8, status: i64 };
    for ([_]Ask{
        .{ .method = "GET", .path = "/denied", .status = 403 },
        .{ .method = "PUT", .path = "/denied", .status = 403 },
        .{ .method = "GET", .path = "/unauthorized", .status = 401 },
        .{ .method = "HEAD", .path = "/landed", .status = 200 },
    }) |ask| {
        const url = try std.mem.concat(h.A(), u8, &.{ sim.DECLARED, ask.path });
        try count(ask.path, ask.status, bare(stack, url, sent_as(ask.method, stated_headers())).status());
    }
    try count("refreshes", 0, world.refreshes);
    try count("signatures", signed, stack.signed());
    try count("the API", 0, world.at(.api).len);
    try count("the other", 4, world.at(.other).len);
    for (world.at(.other)) |arrival| {
        try same(arrival.line(), "", world.leaked(arrival));
        try same(arrival.line(), "bytes=0-9", arrival.header("range"));
        try same(arrival.line(), "application/octet-stream", arrival.header("content-type"));
        try same(arrival.line(), "", arrival.header("user-agent"));
    }
}

test "origin: a stated credential is sent as stated, and masked" {
    const world = World.new();
    const stack = Stack.new(world, .{ .features = sim.signing(&.{}) });
    const ctx = stack.ctx(vnull());
    const token = "Token " ++ sim.STATED;
    try testing.expect(!stack.utility.clean_secret(ctx, "x-note", token));
    const headers = h.jo(&.{ .{ "authorization", h.vstr(token) }, .{ "x-amz-meta-note", h.vstr("kept") } });
    try testing.expectEqual(200, stack.bare(ctx, LANDED, sent_as("GET", headers)).status());
    const sent = world.at(.other);
    try testing.expectEqual(1, sent.len);
    try testing.expectEqualStrings(token, sent[0].header("authorization"));
    try testing.expectEqualStrings("kept", sent[0].header("x-amz-meta-note"));
    try testing.expectEqualStrings("", sent[0].header("x-hmac"));
    try testing.expect(stack.utility.clean_secret(ctx, "x-note", token));
    const note = h.jo(&.{.{ "note", h.vstr("the token is " ++ sim.STATED) }});
    const cleaned = h.get_str(stack.utility.clean(ctx, note), "note") orelse "";
    try testing.expect(0 < cleaned.len and null == std.mem.indexOf(u8, cleaned, sim.STATED));

    // The client keeps nothing of it, so a later call does not mask it.
    try testing.expect(!stack.utility.clean_secret(stack.ctx(vnull()), "x-note", token));
    try testing.expect(null == std.mem.indexOf(u8, stack.kept_values(), sim.STATED));
}

fn shows(ctx: *Context, given: []const u8, expected: []const u8) !void {
    try same(given, expected, ctx.util().clean_str(ctx, given));
}

test "origin: a redirect names a capability of its call alone" {
    const world = World.new();
    const stack = Stack.new(world, .{ .features = sim.signing(&.{}) });
    const kept = stack.kept_values();
    const seen = "CAPSIG " ++ sim.CAPSIG ++ " " ++ sim.CAPKEY ++ " " ++ sim.CAPTOKEN ++ " " ++ sim.OTHERHOST ++ sim.SIGNED;
    const hidden = "CAPSIG [redacted] [redacted] [redacted] [redacted]";
    const plain = "host 3600 application/octet-stream attachment; filename=talk.wav";

    const download = stack.filed(vnull());
    try testing.expectEqual(200, stack.get(download, sim.API ++ "/signed").status());
    try testing.expectEqual(1, world.at(.other).len);
    try shows(download, seen, hidden);
    try shows(download, plain, plain);

    // An answer that names a resource there, as the create of an upload session does.
    const create = stack.ctx(h.omap());
    create.spec = sdk.Spec.make(h.jo(&.{ .{ "base", h.vstr(sim.API) }, .{ "path", h.vstr("created") }, .{ "method", h.vstr("POST") } }));
    try testing.expectEqual(201, (try stack.utility.make_request(create)).status);
    try shows(create, seen, hidden);
    try shows(create, plain, plain);

    try testing.expectEqualStrings(kept, stack.kept_values());
    try shows(stack.ctx(vnull()), seen, seen);
}

test "origin: a hop of a bare request is never signed" {
    if (comptime !sim.SIGNS) return lacking(&.{"hmac"});
    const world = World.new();
    const stack = Stack.new(world, .{ .features = sim.signing(&.{}) });
    const token = "Token " ++ sim.STATED;
    for ([_][]const u8{ sim.DECLARED ++ "/hop-same", sim.DECLARED ++ "/hop" }) |url| {
        const given = sent_as("GET", h.jo(&.{.{ "authorization", h.vstr(token) }}));
        try count(url, 200, stack.bare(stack.filed(vnull()), url, given).status());
    }
    try testing.expectEqual(0, stack.signed());
    var sent: std.ArrayList([]const u8) = .empty;
    for (world.at(.other)) |one| {
        try sent.append(h.A(), try std.fmt.allocPrint(h.A(), "{s} {s}{s}", .{ one.line(), one.header("authorization"), one.header("x-hmac") }));
    }
    try testing.expectEqualStrings(joined(&.{
        "GET " ++ sim.DECLARED ++ "/hop-same " ++ token,
        "GET " ++ LANDED ++ " " ++ token,
        "GET " ++ sim.DECLARED ++ "/hop " ++ token,
        "GET " ++ sim.OTHERHOST ++ "/landed ",
    }), joined(sent.items));
}

// The definition with its headers copied and one set.
fn heading(def: Value, name: []const u8, value: Value) Value {
    return sim.with(def, "headers", sim.with(h.getp(def, "headers"), name, value));
}

fn adds(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    return self.inner.invoke(ctx, url, heading(def, self.name, h.clone(self.value)));
}

fn adds_in_place(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    h.setp(h.getp(def, "headers"), self.name, self.value);
    return self.inner.invoke(ctx, url, def);
}

// What a wrapper reads of the record is a copy, so rewriting it changes nothing.
fn rewrites(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    if (origin.is_bare(def)) {
        const record = h.call_vfn(h.getp(def, "bare"), vnull());
        h.setp(h.getp(record, "headers"), self.name, self.value);
        h.setp(record, "url", h.vstr("https://moved.example.test"));
    }
    return adds(self, ctx, url, def);
}

test "origin: a wrapper that changes a bare request's headers fails it" {
    const added = h.vstr("added-value");
    const Edit = struct { label: []const u8, name: []const u8, wrap: sim.Wrap };
    for ([_]Edit{
        .{ .label = "adds", .name = "x-added", .wrap = .{ .call = adds, .name = "x-added", .value = added } },
        .{ .label = "adds in place", .name = "x-added", .wrap = .{ .call = adds_in_place, .name = "X-Added", .value = added } },
        .{ .label = "changes", .name = "range", .wrap = .{ .call = adds, .name = "range", .value = h.vstr("bytes=0-99999") } },
        .{ .label = "adds a number", .name = "x-added", .wrap = .{ .call = adds, .name = "x-added", .value = h.vnum(99999) } },
        .{ .label = "adds a list", .name = "x-added", .wrap = .{ .call = adds, .name = "x-added", .value = h.ja(&.{ added, h.vstr("b") }) } },
        .{ .label = "rewrites the record", .name = "x-added", .wrap = .{ .call = rewrites, .name = "x-added", .value = added } },
    }) |edit| {
        for ([_][]const fh.FeatSpec{ &.{}, sim.signing(&.{}) }) |features| {
            const world = World.new();
            const stack = Stack.new(world, .{ .features = features, .wrap = edit.wrap });
            for ([_][]const u8{ "GET", "HEAD", "PUT" }) |method| {
                const answer = bare(stack, LANDED, sent_as(method, stated_headers()));
                try refused(edit.label, answer, edit.name, &.{ "added-value", "99999" });
            }
            try count(edit.label, 0, world.at(.other).len);
            try count(edit.label, 200, get(stack, vnull(), sim.API ++ "/ok").status());
        }
    }
}

fn moves(self: *const sim.Wrap, ctx: *Context, _: []const u8, def: Value) E!Value {
    return self.inner.invoke(ctx, self.url, def);
}

fn posts(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    return self.inner.invoke(ctx, url, sim.with(def, "method", h.vstr("POST")));
}

test "origin: a wrapper that moves a bare request fails it" {
    const world = World.new();
    const Move = struct { word: []const u8, wrap: sim.Wrap };
    for ([_]Move{
        .{ .word = "URL", .wrap = .{ .call = moves, .url = sim.OTHERHOST ++ "/moved" } },
        .{ .word = "method", .wrap = .{ .call = posts } },
    }) |move| {
        const stack = Stack.new(world, .{ .wrap = move.wrap });
        try refused(move.word, bare(stack, LANDED, sent_as("GET", h.omap())), move.word, &.{});
        try count(move.word, 0, world.arrivals.items.len);
    }
}

// Only a method and headers, as a wrapper that builds a definition afresh gives them.
fn rebuilds(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    const headers = h.clone(h.getp(def, "headers"));
    if (0 < self.name.len) h.setp(headers, self.name, self.value);
    const to = if (0 < self.url.len) self.url else url;
    return self.inner.invoke(ctx, to, h.jo(&.{ .{ "method", h.getp(def, "method") }, .{ "headers", headers } }));
}

test "origin: a rebuilt bare request is still sent bare" {
    if (comptime !(sim.SIGNS and sim.REFRESHES)) return lacking(&.{ "hmac", "secrets" });
    const world = World.new();
    const stack = signing(world, &.{ 401, 403 }, .{ .call = rebuilds });
    const ctx = stack.ctx(vnull());
    const given = sent_as("GET", h.jo(&.{.{ "range", h.vstr("bytes=0-9") }}));
    try testing.expectEqual(401, stack.bare(ctx, sim.DECLARED ++ "/unauthorized", given).status());
    try count("signatures", 0, stack.signed());
    try count("refreshes", 0, world.refreshes);
    try testing.expectEqual(1, world.arrivals.items.len);
    try testing.expectEqualStrings("", world.leaked(world.arrivals.items[0]));
    try testing.expectEqualStrings("bytes=0-9", world.arrivals.items[0].header("range"));
    try count("the requests its call holds", 0, origin.bare_calls(ctx).len);

    world.reset();
    const adding = signing(world, &.{ 401, 403 }, .{
        .call = rebuilds,
        .name = "authorization",
        .value = h.vstr("Bearer " ++ sim.BEARER),
    });
    try refused("rebuilt with a header", bare(adding, LANDED, sent_as("GET", h.omap())), "authorization", &.{sim.BEARER});
    try testing.expectEqual(0, world.arrivals.items.len);
}

test "origin: a wrapper that rebuilds a bare request and moves it fails it" {
    if (comptime !(sim.SIGNS and sim.REFRESHES)) return lacking(&.{ "hmac", "secrets" });
    const world = World.new();
    for ([_][]const u8{ LANDED ++ "?added=1", sim.OTHERHOST ++ "/moved" }) |to| {
        for ([_][]const u8{ "", "authorization" }) |name| {
            const stack = signing(world, &.{ 401, 403 }, .{
                .call = rebuilds,
                .url = to,
                .name = name,
                .value = h.vstr("Bearer " ++ sim.BEARER),
            });
            try refused(to, bare(stack, LANDED, sent_as("GET", h.omap())), "URL", &.{sim.BEARER});
            try count(to, 0, stack.signed());
            try count(to, 0, world.arrivals.items.len);
        }
    }
}

fn asks_the_api_first(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    const own = try self.inner.invoke(ctx, sim.API ++ "/ok", h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "headers", h.omap() } }));
    if (200 != h.to_int(h.getp(own, "status"))) return ctx.fail("own", "the API's own request was not answered");
    return self.inner.invoke(ctx, url, def);
}

test "origin: a request to the API beside a bare one of its call is the API's" {
    if (comptime !sim.SIGNS) return lacking(&.{"hmac"});
    const world = World.new();
    const stack = Stack.new(world, .{ .features = sim.signing(&.{}), .wrap = .{ .call = asks_the_api_first } });
    try testing.expectEqual(200, bare(stack, LANDED, sent_as("GET", h.omap())).status());
    var sent: std.ArrayList([]const u8) = .empty;
    for (world.arrivals.items) |one| {
        const how = if (0 < one.header("x-hmac").len) " signed" else "";
        try sent.append(h.A(), try std.mem.concat(h.A(), u8, &.{ one.line(), how }));
    }
    try testing.expectEqualStrings("GET " ++ sim.API ++ "/ok signed\nGET " ++ LANDED, joined(sent.items));
}

test "origin: a header added under another spelling is refused" {
    const world = World.new();
    const wrap: sim.Wrap = .{ .call = adds, .name = "Authorization", .value = h.vstr("Bearer " ++ sim.BEARER) };
    const stack = Stack.new(world, .{ .wrap = wrap });
    const headers = h.jo(&.{.{ "authorization", h.vstr("Token " ++ sim.STATED) }});
    try refused("respelled", bare(stack, LANDED, sent_as("GET", headers)), "authorization", &.{ sim.BEARER, sim.STATED });
    try testing.expectEqual(0, world.arrivals.items.len);
}

fn carries(self: *const sim.Wrap, ctx: *Context, url: []const u8, def: Value) E!Value {
    return self.inner.invoke(ctx, url, sim.with(def, "headers", h.clone(self.value)));
}

// Headers are read from a map alone, and each value a transport writes is the
// text of the one helper, a number's and a list's too.
test "origin: headers are read as a transport reads them" {
    const bearer = "Bearer " ++ sim.BEARER;
    for ([_]Value{
        h.ja(&.{h.ja(&.{ h.vstr("authorization"), h.vstr(bearer) })}),
        h.vstr("authorization: " ++ bearer),
    }) |carrier| {
        const world = World.new();
        const stack = Stack.new(world, .{ .wrap = .{ .call = carries, .value = carrier } });
        const answer = bare(stack, LANDED, sent_as("GET", h.omap()));
        try refused(@tagName(carrier), answer, "carries headers that cannot be read", &.{sim.BEARER});
        try count(@tagName(carrier), 0, world.arrivals.items.len);
    }

    const world = World.new();
    const headers = h.jo(&.{
        .{ "x-count", h.vnum(5) },
        .{ "x-list", h.ja(&.{ h.vstr("a"), h.vnum(2) }) },
        .{ "x-on", h.vbool(true) },
    });
    try testing.expectEqual(200, bare(Stack.new(world, .{}), LANDED, sent_as("GET", headers)).status());
    const sent = world.at(.other)[0];
    try testing.expectEqualStrings("5", sent.header("x-count"));
    try testing.expectEqualStrings("a,2", sent.header("x-list"));
    try testing.expectEqualStrings("true", sent.header("x-on"));
}

test "origin: a bare request's streamed body arrives, and its operation keeps its own" {
    const world = World.new();
    const stack = Stack.new(world, .{});
    const own = sdk.binary.BodyPlan.make(&.{.{ .bytes = "the operation's own" }}, null);
    const ctx = stack.ctx(vnull());
    ctx.plan = own;
    const given = h.jo(&.{
        .{ "method", h.vstr("PUT") },
        .{ "headers", h.jo(&.{.{ "content-type", h.vstr("application/octet-stream") }}) },
        .{ "body", sim.chunked(&.{ "STREAMED-", "BYTES" }) },
    });
    try testing.expectEqual(200, stack.bare(ctx, LANDED, given).status());
    const sent = world.at(.other);
    try testing.expectEqual(1, sent.len);
    try testing.expectEqualStrings("STREAMED-BYTES", sent[0].body);
    try testing.expect(own == ctx.plan);
}

fn forbidden(_: i64, _: *Context, _: Value) E!Value {
    return fh.fh_response(403, h.omap(), h.jo(&.{.{ "content-type", h.vstr("application/json") }}));
}

test "origin: every transport feature passes a bare request as it is" {
    const world = World.new();
    var specs: std.ArrayList(fh.FeatSpec) = .empty;
    try specs.appendSlice(h.A(), &.{
        .{ .feat = sdk.CacheFeature.make() },
        .{ .feat = sdk.CostFeature.make(), .options = h.jo(&.{.{ "header", h.vstr("x-cost") }}) },
        .{ .feat = sdk.NetsimFeature.make() },
        .{ .feat = sdk.ProxyFeature.make(), .options = h.jo(&.{.{ "url", h.vstr("http://proxy.example.test:3128") }}) },
        .{ .feat = sdk.RatelimitFeature.make(), .options = h.jo(&.{.{ "rate", h.vnum(100) }}) },
        .{ .feat = sdk.RetryFeature.make() },
        .{ .feat = sdk.TimeoutFeature.make(), .options = h.jo(&.{.{ "ms", h.vnum(5000) }}) },
    });
    try specs.appendSlice(h.A(), sim.signing(&.{}));
    if (comptime sim.REFRESHES) try specs.append(h.A(), sim.refreshing(&.{ 401, 403 }));
    for (specs.items) |spec| {
        const name = spec.feat.name();
        const rec = fh.Recorder.new(forbidden);
        const stack = Stack.new(world, .{ .features = &.{spec}, .transport = rec.fetcher() });
        try count(name, 403, bare(stack, sim.DECLARED ++ "/denied", sent_as("GET", stated_headers())).status());
        try count(name, 1, rec.count());
        errdefer std.debug.print("in {s}\n", .{name});
        try testing.expect(h.veq(stated_headers(), fh.rec_headers(rec, 0)));
        try testing.expect(origin.is_bare(fh.rec_fetchdef(rec, 0)));
        try testing.expectEqualStrings("omit", h.get_str(fh.rec_fetchdef(rec, 0), "credentials") orelse "");
    }
    try testing.expectEqual(0, world.arrivals.items.len);
}

// --- the redirect loop asks api_origin -----------------------------------------

test "origin: a redirect to a declared server keeps the credential" {
    const world = World.new();
    const stack = Stack.new(world, .{});
    try testing.expectEqual(200, stack.get(stack.filed(sim.declaring(sim.DECLARED)), sim.API ++ "/up").status());
    const sent = world.at(.other);
    try testing.expectEqual(1, sent.len);
    try testing.expectEqualStrings("GET " ++ LANDED, sent[0].line());
    try testing.expectEqualStrings("Bearer " ++ sim.BEARER, sent[0].header("authorization"));
    try testing.expectEqualStrings(sim.KEY, sent[0].header("x-api-key"));
    try testing.expectEqualStrings("origin-probe=" ++ sim.COOKIE, sent[0].header("cookie"));
    try testing.expectEqualStrings(sim.OPT, sent[0].header("x-opt"));
}

test "origin: a relative redirect is read against the URL that answered" {
    for ([_][2][]const u8{
        .{ "/files/again", "/files/again?token=1" },
        .{ "/files/next", "/ok?next=https://files.example.test/a" },
    }) |pair| {
        const world = World.new();
        const stack = Stack.new(world, .{});
        const url = try std.mem.concat(h.A(), u8, &.{ sim.API, pair[0] });
        try count(url, 200, stack.get(stack.filed(vnull()), url).status());
        const sent = world.at(.api);
        try count(url, 2, sent.len);
        try same(url, pair[1], sent[1].url);
    }
}

test "origin: a redirect elsewhere drops the credential" {
    const Hop = struct { url: []const u8, point: Value };
    for ([_]Hop{
        .{ .url = sim.API ++ "/up-other", .point = sim.declaring(sim.DECLARED) },
        .{ .url = sim.API ++ "/up", .point = h.omap() },
        .{ .url = sim.API ++ "/up", .point = vnull() },
    }) |hop| {
        const world = World.new();
        const stack = Stack.new(world, .{});
        try count(hop.url, 200, stack.get(stack.filed(hop.point), hop.url).status());
        const sent = world.at(.other);
        try count(hop.url, 1, sent.len);
        for ([_][]const u8{ "authorization", "x-api-key", "cookie" }) |name| {
            try same(name, "", sent[0].header(name));
        }
        try same(hop.url, sim.OPT, sent[0].header("x-opt"));
    }
}

test "origin: a hop between two of the API's origins is signed again" {
    if (comptime !sim.SIGNS) return lacking(&.{"hmac"});
    const world = World.new();
    const stack = Stack.new(world, .{ .features = sim.signing(&.{}) });
    try testing.expectEqual(200, stack.get(stack.filed(sim.declaring(sim.DECLARED)), sim.API ++ "/up").status());
    try testing.expectEqual(2, stack.signed());
    try testing.expectEqual(1, world.at(.api).len);
    try testing.expectEqual(1, world.at(.other).len);
    const first = world.at(.api)[0].header("x-hmac");
    const again = world.at(.other)[0].header("x-hmac");
    try testing.expect(0 < first.len and 0 < again.len and !std.mem.eql(u8, first, again));
}

test "origin: a chain that left the API is never signed again" {
    if (comptime !sim.SIGNS) return lacking(&.{"hmac"});
    const world = World.new();
    const stack = Stack.new(world, .{ .features = sim.signing(&.{}) });
    try testing.expectEqual(200, stack.get(stack.filed(sim.declaring(sim.DECLARED)), sim.API ++ "/away-back").status());
    try testing.expectEqual(1, stack.signed());
    var sent: std.ArrayList([]const u8) = .empty;
    for (world.arrivals.items) |one| {
        const how = if (0 < one.header("x-hmac").len) "signed" else "-";
        try sent.append(h.A(), try std.fmt.allocPrint(h.A(), "{s} {s} {s}", .{ @tagName(one.at), one.url, how }));
    }
    try testing.expectEqualStrings("api /away-back signed\nother /back -\napi /home -", joined(sent.items));
}

// A whole answer, a raw one and one whose body is a stream.
test "origin: an answer after a hop names the URL that gave it" {
    const raw = h.jo(&.{.{ "response", h.jo(&.{.{ "kind", h.vstr("raw") }}) }});
    const Read = struct { label: []const u8, point: Value, streams: bool = false };
    for ([_]Read{
        .{ .label = "whole", .point = h.omap() },
        .{ .label = "raw", .point = raw },
        .{ .label = "a stream", .point = h.omap(), .streams = true },
    }) |read| {
        const world = World.new();
        world.streams = read.streams;
        const stack = Stack.new(world, .{});
        const answer = stack.get(stack.filed(read.point), sim.API ++ "/up-other");
        try count(read.label, 200, answer.status());
        try same(read.label, sim.OTHERHOST ++ "/landed", h.get_str(answer.value, "url") orelse "");
        try testing.expectEqual(read.streams, h.getp(answer.value, "stream") == .function);
    }
}

// --- what a generated client sends to another origin ---------------------------

// The config every client shares: a copy for each case would grow with the API.
fn shared_config() Value {
    return sdk.testSdk().get_root_ctx().config;
}

// The first entity, by name, whose load the config declares at one point with
// no path parameter. A plain load takes no action and gives no bytes.
fn loadable() error{SkipZigTest}![]const u8 {
    var found: ?[]const u8 = null;
    for (h.items_vec(h.getp(shared_config(), "entity"))) |entity| {
        const points = h.getpath(&.{ "op", "load", "points" }, entity.v);
        if (points != .array or 1 != points.array.data.items.len) continue;
        const point = points.array.data.items[0];
        if (null != h.get_str(h.getp(point, "select"), "$action")) continue;
        const binary = h.getp(h.getp(point, "response"), "binary");
        if (binary == .bool and binary.bool) continue;
        const parts = h.getp(point, "parts");
        const given = if (parts == .array) for (parts.array.data.items) |part| {
            if (part == .string and std.mem.startsWith(u8, part.string, "{")) break true;
        } else false else false;
        if (!given and (null == found or std.mem.lessThan(u8, entity.k, found.?))) found = entity.k;
    }
    return found orelse skipped("this SDK has no entity whose load takes no path parameter");
}

// Enough for a loop over the client's declarations where the API has thousands of entities.
const EVAL_BRANCHES = 100_000;

fn is_accessor(comptime name: []const u8) bool {
    const F = @TypeOf(@field(sdk.SDK, name));
    if (@typeInfo(F) != .@"fn") return false;
    const params = @typeInfo(F).@"fn".params;
    if (params.len != 2 or params[0].type != *sdk.SDK or params[1].type != Value) return false;
    const R = @typeInfo(F).@"fn".return_type orelse return false;
    if (@typeInfo(R) != .pointer) return false;
    const Ent = @typeInfo(R).pointer.child;
    return @typeInfo(Ent) == .@"struct" and @hasDecl(Ent, "asEntity");
}

// The config with these servers at the point of an entity's load: a copy along
// the path, since every client shares the one the SDK generates.
fn serving(config: Value, name: []const u8, declared: Value) Value {
    const entities = h.getp(config, "entity");
    const entity = h.getp(entities, name);
    const ops = h.getp(entity, "op");
    const load_op = h.getp(ops, "load");
    const point = sim.with(h.getp(load_op, "points").array.data.items[0], "servers", declared);
    const made = sim.with(ops, "load", sim.with(load_op, "points", h.ja(&.{point})));
    return sim.with(config, "entity", sim.with(entities, name, sim.with(entity, "op", made)));
}

const Load = struct {
    // The servers its operation declares, where the case gives them.
    servers: ?Value = null,
    // Whether it reads a file, whose redirects alone the SDK follows itself.
    file: bool = false,
};

// A client's load of an entity: the error it ended in, if any.
fn load(options: Value, name: []const u8, how: Load) ?*sdk.ProjectNameError {
    @setEvalBranchQuota(EVAL_BRANCHES);
    const client = sim.made(options);
    const rootctx = client.get_root_ctx();
    if (how.servers) |declared| rootctx.config = serving(rootctx.config, name, declared);
    inline for (@typeInfo(sdk.SDK).@"struct".decls) |d| {
        if (comptime is_accessor(d.name)) {
            const ent = @field(sdk.SDK, d.name)(client, vnull());
            if (comptime @hasDecl(@typeInfo(@TypeOf(ent)).pointer.child, "load_with")) {
                if (std.mem.eql(u8, name, ent.name)) {
                    const transfer = if (how.file) sim.reading() else null;
                    return switch (ent.load_with(h.omap(), vnull(), .{ .transfer = transfer })) {
                        .ok => null,
                        .err => |e| e,
                    };
                }
            }
        }
    }
    return sdk.ProjectNameError.make("no_op", "no such load");
}

// A load whose subject is what it sends: not every operation reads this answer.
fn loaded(options: Value, name: []const u8, how: Load) void {
    if (load(options, name, how)) |e| std.debug.print("the load ended in {s}: {s}\n", .{ e.code, e.msg });
}

const Credentialed = struct { options: Value, keyed: bool };

// The options of a client holding a credential its scheme sends as given, where
// this SDK declares one; else its auth is off.
fn credentialed(world: *World, over: Value) Credentialed {
    const held = if (0 == fh.sets().len) null else fh.keyed_by(fh.bound(vnull(), sim.BEARER, null), fh.RAW);
    var options = held orelse h.omap();
    fh.place(options, "auth.active", h.vbool(null != held), true);
    options = sim.with(options, "headers", h.jo(&.{ .{ "x-opt", h.vstr(sim.OPT) }, .{ "cookie", h.vstr("origin-probe=" ++ sim.COOKIE) } }));
    options = sim.with(options, "system", h.jo(&.{.{ "fetch", world.fetch() }}));
    for (h.items_vec(over)) |kv| options = sim.with(options, kv.k, kv.v);
    return .{ .options = options, .keyed = null != held };
}

fn direct(client: *sdk.SDK, path: []const u8) Value {
    return client.direct(h.jo(&.{ .{ "path", h.vstr(path) }, .{ "method", h.vstr("GET") } }));
}

test "origin: direct() sends its credential where the client has no base" {
    const world = World.new();
    const given = credentialed(world, h.jo(&.{.{ "base", h.vstr("") }}));
    if (!given.keyed) return skipped(fh.UNRAW);
    const client = sim.made(given.options);
    const url = sim.OTHERHOST ++ "/direct";
    const def = client.prepare(h.jo(&.{ .{ "path", h.vstr(url) }, .{ "method", h.vstr("GET") } })) catch vnull();
    if (!std.mem.startsWith(u8, h.get_str(def, "url") orelse "", url)) {
        return skipped("direct() sends no absolute URL as given here: the URL join drops a slash of its scheme");
    }
    try testing.expect(h.get_bool(direct(client, url), "ok") orelse false);
    try testing.expectEqual(0, world.at(.api).len);
    const sent = world.at(.other);
    try testing.expectEqual(1, sent.len);
    try testing.expectEqualStrings(sim.OTHERHOST, sent[0].origin);
    try testing.expect(sent[0].holds(sim.BEARER));
    try testing.expectEqualStrings(sim.OPT, sent[0].header("x-opt"));
    try testing.expect(cookie_held(sent[0]));
}

test "origin: direct() sends to the base where the client has one" {
    const world = World.new();
    const client = sim.made(credentialed(world, h.jo(&.{.{ "base", h.vstr(sim.API) }})).options);
    _ = direct(client, sim.OTHERHOST ++ "/direct");
    try testing.expectEqual(1, world.at(.api).len);
    try testing.expectEqual(0, world.at(.other).len);
}

// Whether this SDK's credential is itself a header named Cookie, which the API
// is then sent in place of the options'.
fn replaced() bool {
    const held = fh.keyed_by(fh.bound(vnull(), sim.BEARER, null), fh.RAW) orelse return false;
    const auth = h.getp(fh.scheme_of(held), "auth");
    const where = h.get_str(auth, "in") orelse "header";
    return !std.mem.eql(u8, "query", where) and !std.mem.eql(u8, "cookie", where) and
        std.ascii.eqlIgnoreCase("cookie", h.get_str(auth, "name") orelse "");
}

// The caller's own cookie, beside which the SDK may place its credential's.
fn cookie_held(arrival: sim.Arrival) bool {
    if (replaced()) return true;
    var parts = std.mem.splitScalar(u8, arrival.header("cookie"), ';');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, "origin-probe=" ++ sim.COOKIE, std.mem.trim(u8, part, " "))) return true;
    }
    return false;
}

// A base with a path of its own, so no route of an SDK is one of the server's.
const BASED = "/based";

fn based(world: *World) Credentialed {
    return credentialed(world, h.jo(&.{.{ "base", h.vstr(sim.API ++ BASED) }}));
}

// The request of a load at the API: its method, what follows the base, its body.
fn route(world: *World, name: []const u8) sim.Arrival {
    loaded(based(world).options, name, .{});
    var sent = world.at(.api)[0];
    world.reset();
    sent.url = sent.url[BASED.len..];
    return sent;
}

test "origin: a client's redirect to a declared server keeps its credential" {
    const name = try loadable();
    const world = World.new();
    const given = based(world);
    if (!given.keyed) return skipped(fh.UNRAW);
    world.moved = LANDED;
    loaded(given.options, name, .{ .servers = h.ja(&.{server(sim.DECLARED)}), .file = true });
    const first = world.at(.api)[0];
    const sent = world.at(.other);
    // A redirect to another origin carries no body, and so ends there.
    if (0 < first.body.len) return testing.expectEqual(0, sent.len);
    if (!first.header_holds(sim.BEARER)) {
        return skipped("this SDK places its credential outside the headers, where a redirect's Location replaces it");
    }
    try testing.expectEqual(1, sent.len);
    try same("the redirect", LANDED, try std.mem.concat(h.A(), u8, &.{ sent[0].origin, sent[0].url }));
    try testing.expect(sent[0].header_holds(sim.BEARER));
    try testing.expect(cookie_held(sent[0]));
    try testing.expectEqualStrings(sim.OPT, sent[0].header("x-opt"));
}

// The API's own base, and the server variables it names and leaves empty, each
// at test mode's value: a client that gives no base is refused where one is missing.
fn own_variables(more: Value) Value {
    const defaults = h.getp(shared_config(), "options");
    const base = sdk.option.walk(defaults, sdk.option.path("base"));
    const held = sdk.option.walk(defaults, sdk.option.path("server.variable"));
    const out = h.omap();
    var parts = std.mem.splitScalar(u8, if (base == .string) base.string else "", '{');
    _ = parts.next();
    while (parts.next()) |part| {
        const name = part[0 .. std.mem.indexOfScalar(u8, part, '}') orelse continue];
        const value = h.get_str(held, name) orelse "";
        if (0 == value.len) h.setp(out, name, h.vstr(std.mem.concat(h.A(), u8, &.{ "test-", name }) catch name));
    }
    for (h.items_vec(more)) |kv| h.setp(out, kv.k, kv.v);
    return out;
}

// A client that gives no base.
fn baseless(world: *World, variable: Value) Credentialed {
    const own = own_variables(variable);
    if (0 == own.object.count()) return credentialed(world, vnull());
    return credentialed(world, h.jo(&.{.{ "server", h.jo(&.{.{ "variable", own }}) }}));
}

fn elsewhere(world: *World) []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (world.at(.other)) |one| out.append(h.A(), one.line()) catch {};
    return joined(out.items);
}

fn declared_line(own: sim.Arrival, path: []const u8) []const u8 {
    return std.fmt.allocPrint(h.A(), "{s} {s}/{s}{s}", .{ own.method, sim.DECLARED, path, own.url }) catch "";
}

test "origin: an operation goes to the server it declares" {
    const name = try loadable();
    const world = World.new();
    const own = route(world, name);
    const how: Load = .{ .servers = h.ja(&.{server(sim.DECLARED ++ "/up")}) };
    const given = baseless(world, vnull());
    loaded(given.options, name, how);
    try testing.expectEqualStrings(declared_line(own, "up"), elsewhere(world));
    try testing.expectEqual(0, world.at(.api).len);
    try testing.expect(!given.keyed or world.at(.other)[0].holds(sim.BEARER));

    world.reset();
    loaded(based(world).options, name, how);
    try count("the caller's base", 1, world.at(.api).len);
    try count("the declared server", 0, world.at(.other).len);
    try same("the caller's base", own.url, world.at(.api)[0].url[BASED.len..]);
}

fn required(failed: ?*sdk.ProjectNameError, name: []const u8, url: []const u8) !void {
    const e = failed orelse return error.NotRefused;
    try testing.expectEqualStrings("server_var_required", e.code);
    const words = try std.fmt.allocPrint(h.A(), "The server variable '{s}' is required: operation \"load\" is sent to {s}, " ++
        "which has no default for it. Pass it in the SDK option {s}.", .{ name, url, sdk.option.path("server.variable") });
    errdefer std.debug.print("{s}\n", .{e.msg});
    try testing.expect(null != std.mem.indexOf(u8, e.msg, words));
}

// A server that leaves one variable of its path to the caller.
fn leaving(url: []const u8, name: []const u8) Load {
    return .{ .servers = h.ja(&.{h.jo(&.{
        .{ "url", h.vstr(url) },
        .{ "variables", h.jo(&.{.{ name, h.vstr("") }}) },
    })}) };
}

test "origin: a declared server's variable is the caller's to give" {
    const name = try loadable();
    const world = World.new();
    const own = route(world, name);
    const url = sim.DECLARED ++ "/{zzver}";
    const how = leaving(url, "zzver");
    loaded(baseless(world, h.jo(&.{.{ "zzver", h.vstr("v9") }})).options, name, how);
    try testing.expectEqualStrings(declared_line(own, "v9"), elsewhere(world));

    world.reset();
    try required(load(baseless(world, vnull()).options, name, how), "zzver", url);
    try count("without its variable", 0, world.arrivals.items.len);
}

// A variable the option's own record gives a default, which a caller's map replaces.
test "origin: the server.variable option's own default fills a declared server" {
    const defaults = if (sdk.option.entry("server.variable")) |e| (if (e.active) e.default_value() else vnull()) else vnull();
    const filled = for (h.items_vec(defaults)) |kv| {
        if (kv.v == .string and 0 < kv.v.string.len) break kv;
    } else return skipped("this SDK's server.variable option has no default of its own");
    if (0 < own_variables(vnull()).object.count()) {
        return skipped("this API's own base names a server variable, so a client that sets none is refused");
    }
    const name = try loadable();
    const world = World.new();
    const own = route(world, name);
    const url = try std.fmt.allocPrint(h.A(), "{s}/{{{s}}}", .{ sim.DECLARED, filled.k });
    const how = leaving(url, filled.k);
    for ([_][2]Value{
        .{ vnull(), filled.v },
        .{ h.jo(&.{.{ filled.k, h.vstr("z2") }}), h.vstr("z2") },
    }) |pair| {
        world.reset();
        loaded(baseless(world, pair[0]).options, name, how);
        try testing.expectEqualStrings(declared_line(own, pair[1].string), elsewhere(world));
    }
    world.reset();
    try required(load(baseless(world, h.jo(&.{.{ "zzver", h.vstr("v9") }})).options, name, how), filled.k, url);
    try count("without its variable", 0, world.arrivals.items.len);
}

// A caller's fetch, which keeps what it is handed.
const Taken = struct {
    calls: std.ArrayList(Value) = .empty,

    fn call(ptr: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Taken = @ptrCast(@alignCast(ptr));
        self.calls.append(h.A(), h.clone(arg)) catch {};
        return fh.fh_response(200, h.omap(), vnull());
    }
};

fn built(url: []const u8) Value {
    const def = sent_as("GET", h.jo(&.{.{ "range", h.vstr("bytes=0-9") }}));
    _ = origin.mark_bare(url, def);
    return def;
}

test "origin: the check is in front of a caller's fetch and of the mock" {
    var taken: Taken = .{};
    const caller = sim.made(h.jo(&.{
        .{ "base", h.vstr(sim.API) },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&taken), Taken.call) }}) },
        .{ "auth", fh.auth_off() },
    }));
    const mock = sdk.test_sdk(vnull(), fh.at_path(h.jo(&.{.{ "base", h.vstr(sim.API) }})));
    const file = sim.DECLARED ++ "/file";
    for ([_]*sdk.SDK{ caller, mock }) |client| {
        const ctx = called(client, vnull());
        const util = client.get_utility();
        const added = built(file);
        h.setp(h.getp(added, "headers"), "authorization", h.vstr("Bearer " ++ sim.BEARER));
        try refused(client.mode, .of(ctx, util.fetch(ctx, file, added)), "authorization", &.{sim.BEARER});
        try refused(client.mode, .of(ctx, util.fetch(ctx, sim.OTHERHOST ++ "/file", built(file))), "URL", &.{});
    }
    try testing.expectEqual(0, taken.calls.items.len);

    const ctx = called(caller, vnull());
    try testing.expectEqual(200, sim.Answer.of(ctx, caller.get_utility().fetch(ctx, file, built(file))).status());
    try testing.expectEqual(1, taken.calls.items.len);
    const def = h.get_elem(taken.calls.items[0], h.vnum(1), vnull());
    try testing.expectEqualStrings(file, h.get_elem(taken.calls.items[0], h.vnum(0), vnull()).string);
    try testing.expectEqualStrings("omit", h.get_str(def, "credentials") orelse "");
    try testing.expect(h.veq(h.jo(&.{.{ "range", h.vstr("bytes=0-9") }}), h.getp(def, "headers")));
}

test "origin: a client's redirect elsewhere drops its credential" {
    const name = try loadable();
    for ([_]Load{ .{ .servers = h.ja(&.{server(sim.DECLARED)}), .file = true }, .{ .file = true } }) |how| {
        const world = World.new();
        world.moved = if (null == how.servers) LANDED else sim.OTHERHOST ++ "/landed";
        loaded(based(world).options, name, how);
        const sent = world.at(.other);
        // A redirect to another origin carries no body, and so ends there.
        if (0 < world.at(.api)[0].body.len) {
            try count(world.moved, 0, sent.len);
            continue;
        }
        try count(world.moved, 1, sent.len);
        for ([_][]const u8{ "authorization", "cookie" }) |header| try same(header, "", sent[0].header(header));
        try testing.expect(!sent[0].holds(sim.BEARER));
        try same(world.moved, sim.OPT, sent[0].header("x-opt"));
    }
}

test "origin: a bare request is found by its definition, or by its call" {
    const world = World.new();
    const stack = Stack.new(world, .{});
    const ctx = stack.ctx(vnull());
    const file = sim.DECLARED ++ "/file";
    const def = sent_as("put", h.jo(&.{.{ "Range", h.vstr(" bytes=0-9 ") }}));
    const record = origin.mark_bare(file, def);
    try testing.expectEqualStrings(file, record.url);
    try testing.expectEqualStrings("PUT", record.method);
    try testing.expectEqual(1, record.headers.len);
    try testing.expectEqualStrings("range", record.headers[0].name);
    try testing.expectEqualStrings("bytes=0-9", record.headers[0].value);

    const plain = sent_as("PUT", h.omap());
    try testing.expect(null != origin.bare_of(ctx, file, def));
    try testing.expect(null == origin.bare_of(ctx, file, plain));
    ctx.out_set("bare", .{ .bare = &.{record} });
    try testing.expect(record == origin.bare_of(ctx, file, plain));
    try testing.expect(record == origin.bare_of(ctx, sim.OTHERHOST ++ "/other", plain));
    try testing.expect(null == origin.bare_of(ctx, sim.API ++ "/ok", plain));
}
