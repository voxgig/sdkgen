// Direct unit tests for the operation-pipeline utilities (mirrors
// tm/rust/tests/pipeline_test.rs and tm/go/test/pipeline_test.go). The
// generated entity tests exercise the happy path; these drive the error and
// edge branches (missing spec/response/result, 4xx handling, transport
// failures, feature-add semantics, auth header shaping) that a normal
// success-path op never reaches.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const Value = sdk.Value;
const testing = std.testing;

fn vnull() Value {
    return Value{ .null = {} };
}

// plCtx: a load context on the given client/utility (mirrors rust pl_ctx).
fn plCtx(client: *sdk.SDK, utility: *sdk.Utility, ctrl: ?Value) *sdk.Context {
    return utility.make_context(sdk.CtxSpec{
        .opname = "load",
        .client = client,
        .utility = utility,
        .ctrl = ctrl,
    }, client.get_root_ctx());
}

fn reqSpec() *sdk.Spec {
    return sdk.Spec.make(h.jo(&.{
        .{ "base", h.vstr("http://h") },
        .{ "path", h.vstr("a") },
        .{ "method", h.vstr("GET") },
        .{ "headers", h.omap() },
        .{ "step", h.vstr("s") },
    }));
}

// A minimal fake entity for the test of a list: data() records each call and
// echoes the argument back.
const FakeEntity = struct {
    made: *i64,
    fn getName(_: *anyopaque) []const u8 {
        return "x";
    }
    fn makeFn(p: *anyopaque) sdk.Entity {
        const self: *FakeEntity = @ptrCast(@alignCast(p));
        return newEnt(self.made);
    }
    fn dataFn(p: *anyopaque, args: ?Value) Value {
        const self: *FakeEntity = @ptrCast(@alignCast(p));
        if (args) |a| {
            if (!h.is_noval(a)) {
                self.made.* += 1;
                return a;
            }
        }
        return vnull();
    }
    fn matchvFn(_: *anyopaque, _: ?Value) Value {
        return vnull();
    }
    const vt = sdk.Entity.VTable{ .get_name = getName, .make = makeFn, .data = dataFn, .matchv = matchvFn };
    fn newEnt(made: *i64) sdk.Entity {
        const s = h.A().create(FakeEntity) catch unreachable;
        s.* = .{ .made = made };
        return .{ .ptr = @ptrCast(s), .vtable = &vt };
    }
};

// Named base feature + ordering options, for the feature-add ordering test.
fn named(name: []const u8, opts: ?Value) sdk.Feature {
    const f = sdk.BaseFeature.make();
    const bf: *sdk.BaseFeature = @ptrCast(@alignCast(f.ptr));
    bf.name = name;
    if (opts) |o| bf.add_opts = o;
    return f;
}
fn names(client: *sdk.SDK) []const u8 {
    var buf: std.ArrayList(u8) = .empty;
    for (client.features.items, 0..) |f, i| {
        if (i != 0) buf.append(h.A(), ',') catch {};
        buf.appendSlice(h.A(), f.name()) catch {};
    }
    return buf.toOwnedSlice(h.A()) catch "";
}

// =====================================================================
// make_response
// =====================================================================

test "pipeline make_response: guards missing spec/response/result" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();

    var ctx = plCtx(client, utility, null);
    ctx.spec = null;
    ctx.response = sdk.Response.make(h.omap());
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = utility.make_response(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "response_no_spec"));

    ctx = plCtx(client, utility, null);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.response = null;
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = utility.make_response(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "response_no_response"));

    ctx = plCtx(client, utility, null);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.response = sdk.Response.make(h.omap());
    ctx.result = null;
    _ = utility.make_response(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "response_no_result"));
}

test "pipeline test mode: the mock offers no text" {
    const failing = h.jo(&.{.{ "net", h.jo(&.{.{ "fail", h.jo(&.{ .{ "times", h.vnum(1) }, .{ "status", h.vnum(503) } }) }}) }});
    // A project may start retry for every client, whose next attempt would succeed.
    const once = fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "retry", h.jo(&.{.{ "active", h.vbool(false) }}) }}) }}));
    for ([_]Value{ vnull(), failing }) |testopts| {
        const client = sdk.test_sdk(testopts, once);
        const res = client.direct(h.jo(&.{.{ "path", h.vstr("/ping") }}));
        try testing.expect(h.is_noval(h.getp(res, "text")));
    }
}

// An answer with a cancel that counts the times direct() lets it go: 1 for
// one whose body it does not read, 0 for one it reads.
const DirectHeld = struct {
    status: i64,
    json: bool,
    null_body: bool,
    released: usize = 0,

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *DirectHeld = @ptrCast(@alignCast(p));
        self.released += 1;
        return vnull();
    }

    fn call(p: *anyopaque, _: *sdk.Context, _: []const u8, _: Value) fh.E!Value {
        const self: *DirectHeld = @ptrCast(@alignCast(p));
        const out = h.jo(&.{ .{ "status", h.vnum(self.status) }, .{ "statusText", h.vstr("OK") }, .{ "headers", h.omap() } });
        if (self.json) h.setp(out, "json", h.json_thunk(h.omap()));
        if (self.null_body) h.setp(out, "body", vnull());
        h.setp(out, "cancel", h.callable(@ptrCast(self), cancel));
        return out;
    }

    fn released_by_direct(status: i64, json: bool, null_body: bool) usize {
        const held = h.A().create(DirectHeld) catch unreachable;
        held.* = .{ .status = status, .json = json, .null_body = null_body };
        const client = sdk.test_sdk(vnull(), vnull());
        client.sdkUtility.fetcher = .{ .ctx = @ptrCast(held), .call = call };
        _ = client.direct(h.jo(&.{.{ "path", h.vstr("/thing") }}));
        return held.released;
    }
};

test "pipeline direct: a body it does not read is let go" {
    const got = std.fmt.allocPrint(h.A(), "204 {d}, no json {d}, a null body {d}, read {d}", .{
        DirectHeld.released_by_direct(204, true, false),
        DirectHeld.released_by_direct(200, false, false),
        DirectHeld.released_by_direct(200, true, true),
        DirectHeld.released_by_direct(200, true, false),
    }) catch "";
    try testing.expectEqualStrings("204 1, no json 1, a null body 1, read 0", got);
}

// An answer to a failed call with a cancel that counts the times it is let
// go: 1 for one that offers no json, whose body no step reads, 0 for one read.
const FailedHeld = struct {
    json: bool,
    released: usize = 0,

    fn cancel(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *FailedHeld = @ptrCast(@alignCast(p));
        self.released += 1;
        return vnull();
    }

    fn call(p: *anyopaque, _: *sdk.Context, _: []const u8, _: Value) fh.E!Value {
        const self: *FailedHeld = @ptrCast(@alignCast(p));
        const out = if (self.json) fh.fh_response(503, h.omap(), h.omap()) else h.jo(&.{
            .{ "status", h.vnum(503) },
            .{ "statusText", h.vstr("ERR") },
            .{ "headers", h.omap() },
        });
        h.setp(out, "cancel", h.callable(@ptrCast(self), cancel));
        return out;
    }

    fn released_by_response(json: bool) !usize {
        const held = h.A().create(FailedHeld) catch unreachable;
        held.* = .{ .json = json };
        const client = sdk.test_sdk(vnull(), vnull());
        const utility = client.get_utility();
        utility.fetcher = .{ .ctx = @ptrCast(held), .call = call };
        const ctx = plCtx(client, utility, null);
        ctx.spec = reqSpec();
        _ = utility.make_request(ctx) catch {};
        _ = utility.make_response(ctx) catch {};
        try testing.expect(ctx.result.?.err != null);
        return held.released;
    }
};

test "pipeline make_response: an unread answer to a failed call is let go once" {
    const got = std.fmt.allocPrint(h.A(), "a failed status {d}, read by its json {d}", .{
        try FailedHeld.released_by_response(false),
        try FailedHeld.released_by_response(true),
    }) catch "";
    try testing.expectEqualStrings("a failed status 1, read by its json 0", got);
}

test "pipeline make_response: 4xx sets result err and copies headers" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.response = sdk.Response.make(fh.fh_response(404, vnull(), h.jo(&.{.{ "x-a", h.vstr("1") }})));
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = utility.make_response(ctx) catch {};
    const r = ctx.result.?;
    try testing.expect(r.err != null);
    try testing.expect(r.status == 404);
    try testing.expect(h.veq(h.getp(r.headers, "x-a"), h.vstr("1")));
}

test "pipeline make_response: 2xx parses body and marks ok" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.response = sdk.Response.make(fh.fh_response(200, h.jo(&.{.{ "v", h.vnum(1) }}), vnull()));
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = utility.make_response(ctx) catch {};
    const r = ctx.result.?;
    try testing.expect(r.ok);
    try testing.expect(h.veq(h.getp(r.body, "v"), h.vnum(1)));
}

test "pipeline make_response: records to ctrl explain" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, h.jo(&.{.{ "explain", h.omap() }}));
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.response = sdk.Response.make(fh.fh_response(200, h.jo(&.{.{ "v", h.vnum(2) }}), vnull()));
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = utility.make_response(ctx) catch {};
    try testing.expect(!h.is_noval(h.getp(ctx.ctrl.explain, "result")));
}

// =====================================================================
// make_result
// =====================================================================

test "pipeline make_result: guards missing spec/result" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();

    var ctx = plCtx(client, utility, null);
    ctx.spec = null;
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = utility.make_result(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "result_no_spec"));

    ctx = plCtx(client, utility, null);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.result = null;
    _ = utility.make_result(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "result_no_result"));
}

test "pipeline make_result: leaves the entities of a list to the operation" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    var made: i64 = 0;

    const ctx = plCtx(client, utility, null);
    ctx.op = sdk.Operation.make(h.jo(&.{ .{ "entity", h.vstr("x") }, .{ "name", h.vstr("list") } }));
    ctx.entity = FakeEntity.newEnt(&made);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.result = sdk.SdkResult.make(h.jo(&.{.{ "resdata", h.ja(&.{
        h.jo(&.{.{ "a", h.vnum(1) }}),
        h.jo(&.{.{ "a", h.vnum(2) }}),
    }) }}));

    _ = utility.make_result(ctx) catch {};
    try testing.expect(h.sizeOf(ctx.result.?.resdata) == 2);
    try testing.expect(made == 0);
}

test "pipeline make_result: empty list yields empty resdata" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    var made: i64 = 0;

    const ctx = plCtx(client, utility, null);
    ctx.op = sdk.Operation.make(h.jo(&.{ .{ "entity", h.vstr("x") }, .{ "name", h.vstr("list") } }));
    ctx.entity = FakeEntity.newEnt(&made);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("s") }}));
    ctx.result = sdk.SdkResult.make(h.jo(&.{.{ "resdata", h.olist() }}));

    _ = utility.make_result(ctx) catch {};
    try testing.expect(ctx.result.?.resdata == .array);
    try testing.expect(h.sizeOf(ctx.result.?.resdata) == 0);
}

// --- a transform that is one path --------------------------------------------

fn onePathRecord() Value {
    return h.jo(&.{
        .{ "id", h.vstr("item0") },
        .{ "list", h.ja(&.{ h.vnum(1), h.jo(&.{.{ "deep", h.vbool(true) }}) }) },
        .{ "none", vnull() },
    });
}

fn onePathChange(data: Value) void {
    h.setp(h.getp(data, "list").array.data.items[1], "deep", h.vstr("changed"));
    h.setp(data, "id", h.vstr("changed"));
}

fn onePathRead(client: *sdk.SDK, resform: Value, ctrl: ?Value) !*sdk.Context {
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, ctrl);
    ctx.spec = reqSpec();
    ctx.point = h.jo(&.{.{ "transform", h.jo(&.{.{ "res", resform }}) }});
    ctx.response = sdk.Response.make(fh.fh_response(200, h.jo(&.{.{ "items", onePathRecord() }}), vnull()));
    ctx.result = sdk.SdkResult.make(h.omap());
    _ = try utility.make_response(ctx);
    _ = try utility.make_result(ctx);
    return ctx;
}

test "pipeline one path: a result reads the record of the answer itself" {
    const ctx = try onePathRead(sdk.test_sdk(vnull(), vnull()), h.vstr("`body.items`"), null);
    const result = ctx.result.?;
    try testing.expectEqualStrings(h.jsonify_compact(onePathRecord()), h.jsonify_compact(result.resdata));
    try testing.expect(h.getp(result.body, "items").object == result.resdata.object);
}

// What a path that leads nowhere gives, and a stored null, is what a transform gives.
test "pipeline one path: one that leads nowhere gives nothing, and a map is shaped" {
    const Case = struct { form: Value, want: Value };
    for ([_]Case{
        .{ .form = h.vstr("`body.items.list.0`"), .want = h.vnum(1) },
        .{ .form = h.vstr("`body.nope`"), .want = vnull() },
        .{ .form = h.vstr("`body.items.none`"), .want = vnull() },
        .{ .form = h.jo(&.{.{ "name", h.vstr("`body.items.id`") }}), .want = h.jo(&.{.{ "name", h.vstr("item0") }}) },
    }) |case| {
        const ctx = try onePathRead(sdk.test_sdk(vnull(), vnull()), case.form, null);
        try testing.expectEqualStrings(h.jsonify_compact(case.want), h.jsonify_compact(ctx.result.?.resdata));
    }
}

test "pipeline one path: a body is a copy, which a hook may write into" {
    const client = sdk.test_sdk(vnull(), vnull());
    const ctx = plCtx(client, client.get_utility(), null);
    ctx.op = sdk.Operation.make(h.jo(&.{ .{ "name", h.vstr("create") }, .{ "input", h.vstr("data") } }));
    ctx.point = h.jo(&.{.{ "transform", h.jo(&.{.{ "req", h.vstr("`reqdata`") }}) }});
    const given = onePathRecord();
    ctx.reqdata = given;
    ctx.spec = reqSpec();
    const body = try sdk.utilmod.prepare_body_util(ctx);
    const want = h.jsonify_compact(onePathRecord());
    try testing.expectEqualStrings(want, h.jsonify_compact(body));
    onePathChange(body);
    try testing.expectEqualStrings(want, h.jsonify_compact(given));
}

test "pipeline one path: an explain record holds data of its own, with clean off too" {
    const want = h.jsonify_compact(onePathRecord());
    for ([_]bool{ true, false }) |clean| {
        errdefer std.debug.print("clean {}\n", .{clean});
        const sdkopts = fh.at_path(h.jo(&.{.{ "clean", h.jo(&.{.{ "active", h.vbool(clean) }}) }}));
        const client = sdk.test_sdk(vnull(), sdkopts);
        const ctx = try onePathRead(client, h.vstr("`body.items`"), h.jo(&.{.{ "explain", h.omap() }}));
        _ = try client.get_utility().done(ctx);
        const shown = h.getp(ctx.ctrl.explain, "result");
        for ([_]Value{ h.getp(h.getp(shown, "body"), "items"), h.getp(shown, "resdata") }) |data| {
            try testing.expectEqualStrings(want, h.jsonify_compact(data));
            onePathChange(data);
        }
        try testing.expectEqualStrings(want, h.jsonify_compact(ctx.result.?.resdata));
    }
}

// --- a value that holds itself -----------------------------------------------

fn ringRequest(client: *sdk.SDK, args: Value, code: []const u8, said: []const u8) !void {
    errdefer std.debug.print("{s}: {s}\n", .{ code, said });
    _ = client.prepare(args) catch {
        const refused = client.get_root_ctx().pending_err.?;
        try testing.expectEqualStrings(code, refused.code);
        try testing.expectEqualStrings(said, refused.msg);
        return testing.expectEqualStrings(said, h.get_str(client.direct(args), "err") orelse "");
    };
    return error.NotRefused;
}

test "pipeline a value that holds itself: a raw request that would send it is refused by name" {
    const rec = fh.Recorder.new(null);
    const client = try eventClient(vnull(), vnull());
    client.sdkUtility.fetcher = rec.fetcher();
    const held = h.jo(&.{.{ "h", fh.ring_value() }});
    const path = h.vstr("x");
    const body = h.jo(&.{ .{ "path", path }, .{ "method", h.vstr("POST") }, .{ "body", fh.ring_value() } });
    try ringRequest(client, body, "request_body_encode", fh.no_form("self"));
    for ([_]Value{
        h.jo(&.{ .{ "path", path }, .{ "query", held } }),
        h.jo(&.{ .{ "path", h.vstr("x/{h}") }, .{ "params", held } }),
        h.jo(&.{ .{ "path", path }, .{ "headers", held } }),
        h.jo(&.{ .{ "path", path }, .{ "ctrl", h.jo(&.{.{ "headers", held }}) } }),
    }) |args| {
        try ringRequest(client, args, "request_param_encode", fh.no_text("h.self"));
    }

    const res = client.graphql("query($v: V) { a(v: $v) }", h.jo(&.{.{ "v", fh.ring_value() }}), vnull());
    try testing.expectEqualStrings(fh.no_form("variables.v.self"), h.get_str(res, "err") orelse "");
    try testing.expectEqual(@as(usize, 0), rec.count());
}

fn ringOption(at: []const u8, held: Value, within: []const u8) !void {
    const given = h.omap();
    fh.place(given, at, held, false);
    const said = try std.fmt.allocPrint(h.A(), ": the {s}{s}.self option is a circular reference", .{ at, within });
    switch (sdk.SDK.new(given)) {
        .ok => return error.NotRefused,
        .err => |e| {
            errdefer std.debug.print("{s}: {s} {s}\n", .{ at, e.code, e.msg });
            try testing.expectEqualStrings("options_invalid", e.code);
            try testing.expect(std.mem.endsWith(u8, e.msg, said));
        },
    }
}

test "pipeline a value that holds itself: an option is refused by name" {
    for (sdk.option.OPTION) |entry| try ringOption(entry.path, fh.ring_value(), "");
    const feature = sdk.option.path("feature");
    const held = h.jo(&.{.{ "held", fh.ring_value() }});
    try ringOption(feature, h.jo(&.{.{ "mine", held }}), ".mine.held");
    const listed = h.jo(&.{ .{ "name", h.vstr("mine") }, .{ "held", fh.ring_value() } });
    try ringOption(feature, h.ja(&.{listed}), ".0.held");
}

// test_sdk answers no error, so it panics with this one, which no test can catch.
test "pipeline a value that holds itself: a seed is refused by name" {
    const seed = h.jo(&.{.{ "thing", h.jo(&.{.{ "a", fh.ring_value() }}) }});
    try ringOption(sdk.option.feature_path("test", "entity"), seed, ".thing.a");
}

// =====================================================================
// make_request
// =====================================================================

test "pipeline make_request: guards missing spec" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    utility.fetcher = fh.Recorder.new(null).fetcher();
    const ctx = plCtx(client, utility, null);
    ctx.spec = null;
    _ = utility.make_request(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "request_no_spec"));
}

test "pipeline make_request: transport error carried on response" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const srv = fh.ErrServer.new();
    utility.fetcher = srv.fetcher();
    const ctx = plCtx(client, utility, null);
    ctx.spec = reqSpec();
    _ = utility.make_request(ctx) catch {};
    const resp = ctx.response.?;
    try testing.expect(resp.err != null);
    try testing.expect(std.mem.eql(u8, resp.err.?.code, "boom"));
}

test "pipeline make_request: nil transport result becomes response error" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const srv = fh.NilThenOkServer.new(100);
    utility.fetcher = srv.fetcher();
    const ctx = plCtx(client, utility, null);
    ctx.spec = reqSpec();
    _ = utility.make_request(ctx) catch {};
    try testing.expect(ctx.response.?.err != null);
}

test "pipeline make_request: normal transport response wrapped" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    utility.fetcher = fh.Recorder.new(null).fetcher();
    const ctx = plCtx(client, utility, null);
    ctx.spec = reqSpec();
    _ = utility.make_request(ctx) catch {};
    try testing.expect(ctx.response.?.status == 200);
}

test "pipeline make_request: records fetchdef to ctrl explain" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    utility.fetcher = fh.Recorder.new(null).fetcher();
    const ctx = plCtx(client, utility, h.jo(&.{.{ "explain", h.omap() }}));
    ctx.spec = reqSpec();
    _ = utility.make_request(ctx) catch {};
    try testing.expect(!h.is_noval(h.getp(ctx.ctrl.explain, "fetchdef")));
}

// --- an answer and its body -------------------------------------------------
// A transport may answer with its json alone, as one that parses by itself does.

const AnswerFetch = struct {
    more: Value,
    calls: i64 = 0,
    fn call(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *AnswerFetch = @ptrCast(@alignCast(p));
        const res = h.jo(&.{
            .{ "status", h.vnum(200) },
            .{ "statusText", h.vstr("OK") },
            .{ "headers", h.omap() },
            .{ "json", h.callable(p, parsed) },
        });
        var it = self.more.object.iterator();
        while (it.next()) |kv| h.setp(res, kv.key_ptr.*, kv.value_ptr.*);
        return res;
    }
    fn parsed(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *AnswerFetch = @ptrCast(@alignCast(p));
        self.calls += 1;
        return answerRecord();
    }
};

fn answerRecord() Value {
    return h.jo(&.{.{ "id", h.vstr("mock01") }});
}

// An answer, what an operation and a raw request make of it, and the calls of
// its json in two of each, without the cache and with it.
const Answer = struct { name: []const u8, more: Value, ok: bool, body: Value, code: []const u8, calls: i64, cached: i64 };

fn readAnswers(cached: bool) !void {
    const answers = [_]Answer{
        .{ .name = "one that names no body", .more = h.omap(), .ok = true, .body = answerRecord(), .code = "", .calls = 4, .cached = 2 },
        .{ .name = "a null body", .more = h.jo(&.{.{ "body", vnull() }}), .ok = true, .body = vnull(), .code = "", .calls = 0, .cached = 0 },
        .{ .name = "a 204", .more = h.jo(&.{.{ "status", h.vnum(204) }}), .ok = true, .body = vnull(), .code = "", .calls = 0, .cached = 0 },
        .{ .name = "no length", .more = h.jo(&.{.{ "headers", h.jo(&.{.{ "Content-Length", h.vstr("0") }}) }}), .ok = true, .body = vnull(), .code = "", .calls = 0, .cached = 0 },
        .{ .name = "an HTTP failure", .more = h.jo(&.{.{ "status", h.vnum(500) }}), .ok = false, .body = answerRecord(), .code = "request_status", .calls = 4, .cached = 4 },
    };
    for (answers) |answer| {
        errdefer std.debug.print("{s}\n", .{answer.name});
        const wire = h.A().create(AnswerFetch) catch unreachable;
        wire.* = .{ .more = answer.more };
        // A project may start retry or the cache for every client.
        const feature = h.jo(&.{
            .{ "retry", h.jo(&.{.{ "active", h.vbool(false) }}) },
            .{ "cache", h.jo(&.{ .{ "active", h.vbool(cached) }, .{ "ttl", h.vnum(10000) } }) },
        });
        const client = fh.live_client(h.jo(&.{
            .{ "feature", feature },
            .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(wire), AnswerFetch.call) }}) },
        }));
        const utility = client.get_utility();
        for (0..2) |_| {
            const ctx = plCtx(client, utility, null);
            ctx.spec = reqSpec();
            _ = try utility.make_request(ctx);
            _ = try utility.make_response(ctx);
            const result = ctx.result.?;
            try testing.expectEqual(answer.ok, result.ok);
            try testing.expectEqualStrings(h.stringify(answer.body), h.stringify(result.body));
            try testing.expectEqualStrings(answer.code, fh.fh_err_code(result.err));
            const res = client.direct(h.jo(&.{.{ "path", h.vstr("b") }}));
            try testing.expectEqual(@as(?bool, answer.ok), h.get_bool(res, "ok"));
            try testing.expectEqualStrings(h.stringify(answer.body), h.stringify(h.getp(res, "data")));
            try testing.expect(h.is_noval(h.getp(res, "err")));
        }
        try testing.expectEqual(if (cached) answer.cached else answer.calls, wire.calls);
    }
}

test "pipeline answer: read by its json unless it says it has no body" {
    try readAnswers(false);
}

test "pipeline answer: reads the same through the cache" {
    if (!fh.fh_present(&.{"cache"})) return error.SkipZigTest;
    try readAnswers(true);
}

fn oneArg(kind: []const u8, wire: []const u8, orig: []const u8) Value {
    return h.ja(&.{h.jo(&.{ .{ "name", h.vstr(wire) }, .{ "orig", h.vstr(orig) }, .{ "kind", h.vstr(kind) } })});
}

// The point is what the generated config holds for an update whose definition
// declares no body.
fn undeclaredBodySpec(data: Value, call: Value) !*sdk.Spec {
    const client = sdk.test_sdk(vnull(), vnull());
    const ctx = plCtx(client, client.get_utility(), null);
    ctx.op = sdk.Operation.make(h.jo(&.{ .{ "name", h.vstr("update") }, .{ "input", h.vstr("data") } }));
    ctx.point = h.jo(&.{
        .{ "method", h.vstr("PUT") },
        .{ "parts", h.ja(&.{ h.vstr("thing"), h.vstr("{id}"), h.vstr("seen") }) },
        .{ "params", h.ja(&.{h.vstr("id")}) },
        .{ "args", h.jo(&.{
            .{ "params", oneArg("param", "id", "id") },
            .{ "header", oneArg("header", "trace", "X-Trace") },
            .{ "query", oneArg("query", "full", "full") },
            .{ "path", h.ja(&.{h.jo(&.{.{ "name", h.vstr("id") }})}) },
        }) },
        .{ "transform", h.jo(&.{ .{ "req", h.vstr("`reqdata`") }, .{ "res", h.vstr("`body`") } }) },
        .{ "body", h.jo(&.{.{ "kind", h.vstr("none") }}) },
    });
    ctx.reqdata = data;
    ctx.ctrl.headers = call;
    const spec = reqSpec();
    spec.method = "PUT";
    spec.headers = ownHeaders(call);
    ctx.spec = spec;
    spec.params = sdk.utilmod.prepare_params_util(ctx);
    spec.body = try sdk.utilmod.prepare_body_util(ctx);
    _ = try sdk.utilmod.make_fetch_def_util(ctx);
    return spec;
}

// The call's own headers, or else the client's.
fn ownHeaders(call: Value) Value {
    if (call != .object) return h.jo(&.{.{ "content-type", h.vstr("application/json") }});
    const headers = h.omap();
    for (h.keysof_vec(call)) |key| h.setp(headers, key, h.getp(call, key));
    return headers;
}

fn sentHeaders(method: []const u8, body: Value, plan: ?*sdk.binary.BodyPlan, call: Value) ![]const u8 {
    const client = sdk.test_sdk(vnull(), vnull());
    const ctx = plCtx(client, client.get_utility(), null);
    ctx.ctrl.headers = call;
    ctx.plan = plan;
    const spec = reqSpec();
    spec.method = method;
    spec.body = body;
    spec.headers = ownHeaders(call);
    ctx.spec = spec;
    return h.jsonify_compact(h.getp(try sdk.utilmod.make_fetch_def_util(ctx), "headers"));
}

test "pipeline make_fetch_def: a write or a DELETE without a body states no content type" {
    for ([_][]const u8{ "POST", "PUT", "PATCH", "DELETE" }) |method| {
        try testing.expectEqualStrings("{}", try sentHeaders(method, vnull(), null, vnull()));
    }
}

test "pipeline make_fetch_def: a DELETE without a body keeps the content type its call passes" {
    const own = h.jo(&.{.{ "Content-Type", h.vstr("text/plain") }});
    try testing.expectEqualStrings("{\"Content-Type\":\"text/plain\"}", try sentHeaders("DELETE", vnull(), null, own));
}

test "pipeline make_fetch_def: a DELETE with a body keeps that of the client, as a GET or a HEAD does without one" {
    const kept = "{\"content-type\":\"application/json\"}";
    const given = h.jo(&.{.{ "x", h.vnum(1) }});
    try testing.expectEqualStrings(kept, try sentHeaders("DELETE", given, null, vnull()));
    const plan = sdk.binary.BodyPlan.make(&.{.{ .bytes = "x" }}, null);
    try testing.expectEqualStrings(
        "{\"content-type\":\"application/json\",\"content-length\":\"1\"}",
        try sentHeaders("DELETE", vnull(), plan, vnull()),
    );
    try testing.expectEqualStrings(kept, try sentHeaders("GET", vnull(), null, vnull()));
    try testing.expectEqualStrings(kept, try sentHeaders("HEAD", vnull(), null, vnull()));
}

test "pipeline prepare_body: undeclared, the arguments go out without one" {
    const spec = try undeclaredBodySpec(h.jo(&.{
        .{ "id", h.vstr("t1") }, .{ "trace", h.vstr("a1") }, .{ "full", h.vbool(true) },
    }), vnull());
    try testing.expect(h.is_noval(spec.body));
    try testing.expectEqualStrings("{}", h.jsonify_compact(spec.headers));
    try testing.expectEqualStrings("{\"id\":\"t1\"}", h.jsonify_compact(spec.params));
}

test "pipeline prepare_body: without one, the content type a call passes itself stays" {
    const own = h.jo(&.{.{ "Content-Type", h.vstr("text/plain") }});
    const spec = try undeclaredBodySpec(h.jo(&.{.{ "id", h.vstr("t1") }}), own);
    try testing.expect(h.is_noval(spec.body));
    try testing.expectEqualStrings("{\"Content-Type\":\"text/plain\"}", h.jsonify_compact(spec.headers));
}

test "pipeline prepare_body: undeclared, one is sent for a name beyond the arguments" {
    const spec = try undeclaredBodySpec(h.jo(&.{
        .{ "id", h.vstr("t1") }, .{ "trace", h.vstr("a1") }, .{ "note", h.vstr("n") },
    }), vnull());
    try testing.expectEqualStrings("{\"note\":\"n\"}", h.jsonify_compact(spec.body));
    try testing.expectEqualStrings("{\"content-type\":\"application/json\"}", h.jsonify_compact(spec.headers));
}

// With no origin in the base, a path that starts with // names a host.
test "pipeline make_url: a followed link is sent as written, and names no host" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const cases = [_][3][]const u8{
        .{ "http://h", "/v1//a", "http://h/v1//a" },
        .{ "http://h", "//other.test/a", "http://h//other.test/a" },
        .{ "", "//other.test/a", "/other.test/a" },
    };
    for (cases) |case| {
        const ctx = plCtx(client, utility, null);
        const spec = sdk.Spec.make(h.jo(&.{ .{ "base", h.vstr(case[0]) }, .{ "path", h.vstr(case[1]) } }));
        spec.followed = true;
        ctx.spec = spec;
        ctx.result = sdk.SdkResult.make(h.omap());
        try testing.expectEqualStrings(case[2], try utility.make_url(ctx));
    }
}

test "pipeline make_url: the parameters follow the query a path holds" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const cases = [_]struct { path: []const u8, query: Value, want: []const u8 }{
        .{ .path = "/x?page=2", .query = h.omap(), .want = "http://h/x?page=2" },
        .{ .path = "/x?page=2", .query = h.jo(&.{.{ "size", h.vnum(5) }}), .want = "http://h/x?page=2&size=5" },
        .{ .path = "/x?page=2", .query = h.jo(&.{.{ "api_key", h.vstr("KEY01") }}), .want = "http://h/x?page=2&api_key=KEY01" },
        .{ .path = "/x?page=2#top", .query = h.jo(&.{.{ "size", h.vnum(5) }}), .want = "http://h/x?page=2&size=5#top" },
        .{ .path = "/x?", .query = h.jo(&.{.{ "size", h.vnum(5) }}), .want = "http://h/x?size=5" },
        .{ .path = "/x/?next=https://a/b", .query = h.omap(), .want = "http://h/x/?next=https://a/b" },
        .{ .path = "/x/{id}?user={id}", .query = h.omap(), .want = "http://h/x/u1?user=u1" },
        .{ .path = "/x?user={name}", .query = h.omap(), .want = "url_param_missing" },
        .{ .path = "/x", .query = h.jo(&.{
            .{ "m", h.jo(&.{ .{ "a", h.vnum(1) }, .{ "b", vnull() } }) },
            .{ "q", h.ja(&.{ h.vstr("a"), vnull(), h.vstr("b") }) },
        }), .want = "http://h/x?a=1&b=&q=a&q=&q=b" },
    };
    for (cases) |case| {
        const ctx = plCtx(client, utility, null);
        const spec = sdk.Spec.make(h.jo(&.{
            .{ "base", h.vstr("http://h") },
            .{ "path", h.vstr(case.path) },
            .{ "params", h.jo(&.{.{ "id", h.vstr("u1") }}) },
            .{ "query", case.query },
        }));
        spec.authquery = &.{"api_key"};
        ctx.spec = spec;
        ctx.result = sdk.SdkResult.make(h.omap());
        const url = utility.make_url(ctx) catch ctx.pending_err.?.code;
        try testing.expectEqualStrings(case.want, url);
        try testing.expect(h.is_noval(h.getp(ctx.result.?.resmatch, "api_key")));
    }
}

test "pipeline make_url: a list or a map in a path goes out in the simple style, and an empty one fills nothing" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const cases = [_]struct { id: Value, want: []const u8 }{
        .{ .id = h.ja(&.{ h.vstr("a"), h.vstr("b c") }), .want = "http://h/x/a,b%20c" },
        .{ .id = h.jo(&.{ .{ "r", h.vnum(1) }, .{ "g", h.vbool(true) }, .{ "n", vnull() } }), .want = "http://h/x/g,true,r,1" },
        .{ .id = h.vstr("a,b"), .want = "http://h/x/a%2Cb" },
        .{ .id = h.ja(&.{}), .want = "url_param_missing" },
    };
    for (cases) |case| {
        const ctx = plCtx(client, utility, null);
        ctx.spec = sdk.Spec.make(h.jo(&.{
            .{ "base", h.vstr("http://h") },
            .{ "path", h.vstr("/x/{id}") },
            .{ "params", h.jo(&.{.{ "id", case.id }}) },
        }));
        ctx.result = sdk.SdkResult.make(h.omap());
        const url = utility.make_url(ctx) catch ctx.pending_err.?.code;
        try testing.expectEqualStrings(case.want, url);
    }
}

fn jsonValue(text: []const u8) !Value {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, h.A(), text, .{});
    return sdk.vs.fromStdJson(h.A(), parsed);
}

// The one argument a point declares, named q.
fn onePoint(kind: []const u8, style: []const u8, explode: Value) Value {
    const args = oneArg(kind, "q", "q");
    h.setp(args.array.data.items[0], "style", h.vstr(style));
    h.setp(args.array.data.items[0], "explode", explode);
    return h.jo(&.{.{ "args", h.jo(&.{.{ kind, args }}) }});
}

// The path and the query of a request that sends a value in each.
fn askedWith(id: Value, val: Value, point: Value) []const u8 {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    ctx.point = point;
    ctx.spec = sdk.Spec.make(h.jo(&.{
        .{ "base", h.vstr("http://h") },
        .{ "path", h.vstr("/x/{id}") },
        .{ "params", h.jo(&.{.{ "id", id }}) },
        .{ "query", h.jo(&.{.{ "q", val }}) },
    }));
    ctx.result = sdk.SdkResult.make(h.omap());
    const url = utility.make_url(ctx) catch ctx.pending_err.?.code;
    const lead = "http://h/x/";
    return if (std.mem.startsWith(u8, url, lead)) url[lead.len..] else url;
}

fn askedQuery(val: Value, style: []const u8, explode: Value) []const u8 {
    const asked = askedWith(h.vnum(1), val, onePoint("query", style, explode));
    if (std.mem.eql(u8, asked, "1")) return "";
    const at = std.mem.indexOfScalar(u8, asked, '?') orelse return asked;
    return asked[at + 1 ..];
}

test "pipeline sent: a list or a map inside another goes out as its JSON text" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const one = "{\"t\":\"a\\\"b, c\",\"n\":null,\"d\":[1,2.5]}";
    const cases = [_]struct { val: []const u8, texts: []const []const u8, keys: []const []const u8 }{
        .{ .val = "{\"a\":{\"b\":1}}", .texts = &.{ "a", "{\"b\":1}" }, .keys = &.{"a"} },
        .{ .val = "[{\"a\":1},2]", .texts = &.{ "{\"a\":1}", "2" }, .keys = &.{ "q", "q" } },
        .{ .val = "[[1,2],[3]]", .texts = &.{ "[1,2]", "[3]" }, .keys = &.{ "q", "q" } },
        .{ .val = "{\"a\":[1,2]}", .texts = &.{ "a", "[1,2]" }, .keys = &.{"a"} },
        .{ .val = "[[],{}]", .texts = &.{ "[]", "{}" }, .keys = &.{ "q", "q" } },
        .{ .val = "[" ++ one ++ "]", .texts = &.{one}, .keys = &.{"q"} },
    };
    for (cases) |case| {
        const val = try jsonValue(case.val);
        var path: std.ArrayList([]const u8) = .empty;
        var pairs: std.ArrayList([]const u8) = .empty;
        for (case.texts) |text| try path.append(h.A(), h.esc_url(text));
        // The names of a map stand beside its values.
        for (case.keys, case.texts[case.texts.len - case.keys.len ..]) |key, text| {
            try pairs.append(h.A(), try std.fmt.allocPrint(h.A(), "{s}={s}", .{ key, h.esc_url(text) }));
        }
        const want = try std.fmt.allocPrint(h.A(), "{s}?{s}", .{
            try std.mem.join(h.A(), ",", path.items),
            try std.mem.join(h.A(), "&", pairs.items),
        });
        try testing.expectEqualStrings(want, askedWith(val, val, vnull()));

        const ctx = plCtx(client, utility, null);
        ctx.point = onePoint("cookie", "form", vnull());
        ctx.reqmatch = h.jo(&.{.{ "q", val }});
        ctx.ctrl.headers = h.jo(&.{.{ "x-a", val }});
        const headers = utility.prepare_headers(ctx);
        const text = try std.mem.join(h.A(), ",", case.texts);
        try testing.expectEqualStrings(text, h.get_str(headers, "x-a") orelse "none");
        const cookie = try std.mem.join(h.A(), "; ", pairs.items);
        try testing.expectEqualStrings(cookie, h.get_str(headers, "cookie") orelse "none");
    }
}

test "pipeline sent: a list or a map inside another goes out so under each style of a query" {
    const one = "%7B%22b%22%3A1%7D";
    const two = "%5B1%2C2%5D";
    const map = try jsonValue("{\"a\":{\"b\":1},\"c\":[1,2]}");
    const list = try jsonValue("[{\"b\":1},[1,2],3]");
    const cases = [_]struct { val: Value, style: []const u8, explode: Value, want: []const u8 }{
        .{ .val = map, .style = "form", .explode = vnull(), .want = "a=" ++ one ++ "&c=" ++ two },
        .{ .val = map, .style = "form", .explode = h.vbool(false), .want = "q=a," ++ one ++ ",c," ++ two },
        .{ .val = list, .style = "form", .explode = h.vbool(false), .want = "q=" ++ one ++ "," ++ two ++ ",3" },
        .{ .val = list, .style = "spaceDelimited", .explode = h.vbool(false), .want = "q=" ++ one ++ "%20" ++ two ++ "%203" },
        .{ .val = list, .style = "pipeDelimited", .explode = h.vbool(false), .want = "q=" ++ one ++ "%7C" ++ two ++ "%7C3" },
        .{ .val = list, .style = "tabDelimited", .explode = h.vbool(false), .want = "q=" ++ one ++ "%09" ++ two ++ "%093" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(case.want, askedQuery(case.val, case.style, case.explode));
    }
}

test "pipeline sent: under deepObject, a list of plain values in a map is its items" {
    const cases = [_]struct { val: []const u8, want: []const u8 }{
        .{ .val = "[500,1000]", .want = "500,1000" },
        .{ .val = "[\"Brand\",\"a, b\"]", .want = "Brand,a, b" },
        .{ .val = "[1,null,true]", .want = "1,true" },
        .{ .val = "null", .want = "" },
    };
    for (cases) |case| {
        const val = try jsonValue(try std.fmt.allocPrint(h.A(), "{{\"a\":{s},\"z\":1}}", .{case.val}));
        const want = try std.fmt.allocPrint(h.A(), "q%5Ba%5D={s}&q%5Bz%5D=1", .{h.esc_url(case.want)});
        try testing.expectEqualStrings(want, askedQuery(val, "deepObject", vnull()));
    }
    for ([_][]const u8{ "{\"a\":[],\"z\":1}", "{\"a\":[null],\"z\":1}" }) |text| {
        try testing.expectEqualStrings("q%5Bz%5D=1", askedQuery(try jsonValue(text), "deepObject", vnull()));
    }
}

fn bracketEdge(_: *sdk.Context) []const u8 {
    return "edge";
}

// The body of a create whose one field, q, is declared so, or the error's code.
fn bracketBody(kind: []const u8, field: Value, val: Value, sources: []const sdk.SourceEntry) []const u8 {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    utility.multipart_boundary = bracketEdge;
    const ctx = plCtx(client, utility, null);
    ctx.op = sdk.Operation.make(h.jo(&.{ .{ "name", h.vstr("create") }, .{ "input", h.vstr("data") } }));
    h.setp(field, "name", h.vstr("q"));
    h.setp(field, "style", h.vstr("deepObject"));
    ctx.point = h.jo(&.{
        .{ "transform", h.jo(&.{.{ "req", h.vstr("`reqdata`") }}) },
        .{ "body", h.jo(&.{ .{ "kind", h.vstr(kind) }, .{ "fields", h.ja(&.{field}) } }) },
    });
    ctx.reqdata = h.jo(&.{.{ "q", val }});
    ctx.passed = sources;
    ctx.spec = reqSpec();
    const body = sdk.utilmod.prepare_body_util(ctx) catch return ctx.pending_err.?.code;
    return if (body == .string) body.string else "none";
}

// The pairs of a row as a query, a form or a multipart body writes them.
fn bracketText(kind: []const u8, pairs: []const u8) ![]const u8 {
    const parted = std.mem.eql(u8, kind, "multipart");
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, pairs, '&');
    while (it.next()) |pair| {
        const at = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const lead = "--edge\r\nContent-Disposition: form-data; name=\"";
        if (parted) {
            try out.append(h.A(), try std.mem.concat(h.A(), u8, &.{ lead, pair[0..at], "\"\r\n\r\n", pair[at + 1 ..], "\r\n" }));
        } else {
            const text = try std.fmt.allocPrint(h.A(), "{s}={s}", .{ h.esc_url(pair[0..at]), h.esc_url(pair[at + 1 ..]) });
            const form = std.mem.eql(u8, kind, "form");
            try out.append(h.A(), if (form) try std.mem.replaceOwned(u8, h.A(), text, "%20", "+") else text);
        }
    }
    const joined = try std.mem.join(h.A(), if (parted) "" else "&", out.items);
    return if (parted) try std.mem.concat(h.A(), u8, &.{ joined, "--edge--\r\n" }) else joined;
}

test "pipeline sent: under deepObject, a list or a map goes out in brackets" {
    // A value, the pairs of a form and of a multipart body, and a query's where they differ.
    const cases = [_]struct { val: []const u8, sent: []const u8, asked: ?[]const u8 = null }{
        .{ .val = "\"x y\"", .sent = "q=x y" },
        .{ .val = "{\"b\":1,\"c d\":\"x y\"}", .sent = "q[b]=1&q[c d]=x y" },
        .{ .val = "{\"b\":{\"d\":{\"e\":true},\"c\":2}}", .sent = "q[b][d][e]=true&q[b][c]=2" },
        .{ .val = "[\"x y\",2,false]", .sent = "q[]=x y&q[]=2&q[]=false" },
        .{ .val = "[{\"b\":\"p\",\"c\":2},{\"b\":\"r\"}]", .sent = "q[0][b]=p&q[0][c]=2&q[1][b]=r" },
        .{ .val = "[1,{\"b\":2},\"c\"]", .sent = "q[0]=1&q[1][b]=2&q[2]=c" },
        .{ .val = "[[1,2],[3]]", .sent = "q[0][]=1&q[0][]=2&q[1][]=3" },
        .{ .val = "{\"b\":[1,\"x y\"]}", .sent = "q[b][]=1&q[b][]=x y", .asked = "q[b]=1,x y" },
        .{ .val = "{\"b\":{\"c\":[1,2]}}", .sent = "q[b][c][]=1&q[b][c][]=2" },
        .{
            .val = "{\"b\":[{\"c\":1,\"d\":[2,3]},4]}",
            .sent = "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4",
        },
        .{ .val = "{\"b\":[[1],2]}", .sent = "q[b][0][]=1&q[b][1]=2" },
        .{ .val = "[null,1]", .sent = "q[]=1" },
        .{ .val = "[null,{\"b\":1,\"c\":null}]", .sent = "q[1][b]=1" },
        .{ .val = "{\"b\":null,\"c\":{\"d\":null},\"e\":[null]}", .sent = "", .asked = "q[b]=" },
        .{ .val = "{}", .sent = "" },
        .{ .val = "[]", .sent = "" },
        .{ .val = "{\"b\":{},\"c\":[],\"d\":[{}]}", .sent = "" },
        .{ .val = "{\"b\":\"\",\"c\":[\"\"]}", .sent = "q[b]=&q[c][]=", .asked = "q[b]=&q[c]=" },
        .{ .val = "{\"b\":2.50,\"c\":[{\"d\":9007199254740993}]}", .sent = "q[b]=2.5&q[c][0][d]=9007199254740993" },
    };
    for (cases) |case| {
        errdefer std.debug.print("value {s}\n", .{case.val});
        const val = try jsonValue(case.val);
        for ([_]Value{ vnull(), h.vbool(false) }) |explode| {
            const want = try bracketText("query", case.asked orelse case.sent);
            try testing.expectEqualStrings(want, askedQuery(val, "deepObject", explode));
        }
        for ([_][]const u8{ "form", "multipart" }) |kind| {
            const got = bracketBody(kind, h.omap(), val, &.{});
            if (std.mem.eql(u8, got, "body_codec_missing")) continue;
            try testing.expectEqualStrings(try bracketText(kind, case.sent), got);
        }
    }
}

test "pipeline sent: under deepObject, the files of a list are named in brackets" {
    const one = sdk.SourceEntry{ .name = "q", .source = sdk.BinarySource.bytes("hi", null, null) };
    for ([_][]const u8{ "form", "multipart" }) |kind| {
        const lead: []const u8 = if (std.mem.eql(u8, kind, "form")) "" else "name=\"";
        const end: []const u8 = if (std.mem.eql(u8, kind, "form")) "=" else "\"";
        const single = try std.mem.concat(h.A(), u8, &.{ lead, "q", end });
        const listed = try std.mem.concat(h.A(), u8, &.{ lead, if (0 == lead.len) "q%5B%5D" else "q[]", end });
        const field = h.jo(&.{.{ "binary", h.vbool(true) }});
        const list = h.jo(&.{ .{ "binary", h.vbool(true) }, .{ "list", h.vbool(true) } });
        const alone = bracketBody(kind, field, vnull(), &.{one});
        if (std.mem.eql(u8, alone, "body_codec_missing")) continue;
        try testing.expectEqual(1, std.mem.count(u8, alone, single));
        try testing.expectEqual(2, std.mem.count(u8, bracketBody(kind, field, vnull(), &.{ one, one }), listed));
        try testing.expectEqual(1, std.mem.count(u8, bracketBody(kind, list, vnull(), &.{one}), listed));
    }
}

test "pipeline prepare_headers: a header goes out as text, whatever the call gives" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const cases = [_]struct { name: []const u8, val: Value, want: []const u8 }{
        .{ .name = "X-A", .val = h.vnum(5), .want = "5" },
        .{ .name = "X-A", .val = h.vfloat(2.5), .want = "2.5" },
        .{ .name = "X-A", .val = h.vbool(false), .want = "false" },
        .{ .name = "X-A", .val = h.ja(&.{ h.vstr("a"), h.vnum(1) }), .want = "a,1" },
        .{ .name = "X-A", .val = h.jo(&.{.{ "a", h.vnum(1) }}), .want = "a,1" },
        .{ .name = "Cookie", .val = h.ja(&.{ h.vstr("a=1"), h.vstr("b=2") }), .want = "a=1; b=2" },
    };
    for (cases) |case| {
        const ctx = plCtx(client, utility, null);
        ctx.point = h.jo(&.{.{ "args", h.jo(&.{.{ "header", oneArg("header", "tags", "X-Tags") }}) }});
        ctx.reqmatch = h.jo(&.{.{ "tags", h.ja(&.{ h.vstr("a"), h.vnum(1) }) }});
        ctx.ctrl.headers = h.jo(&.{.{ case.name, case.val }});
        const headers = utility.prepare_headers(ctx);
        try testing.expectEqualStrings(case.want, h.get_str(headers, case.name) orelse "none");
        try testing.expectEqualStrings("a,1", h.get_str(headers, "x-tags") orelse "none");
    }
}

// A double holds 2**53 and the number after it as one.
test "pipeline passed: a number goes out as JavaScript writes it" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const cases = [_]struct { val: Value, want: []const u8 }{
        .{ .val = h.vfloat(12345678.9), .want = "12345678.9" },
        .{ .val = h.vfloat(0.0005), .want = "0.0005" },
        .{ .val = h.vfloat(0.00005), .want = "0.00005" },
        .{ .val = h.vfloat(0.000001), .want = "0.000001" },
        .{ .val = h.vfloat(0.0000005), .want = "5e-7" },
        .{ .val = h.vfloat(-0.0000000015), .want = "-1.5e-9" },
        .{ .val = h.vfloat(1767225600.123456), .want = "1767225600.123456" },
        .{ .val = h.vfloat(0.30000000000000004), .want = "0.30000000000000004" },
        .{ .val = h.vfloat(2.0), .want = "2" },
        .{ .val = h.vfloat(-0.0), .want = "0" },
        .{ .val = h.vfloat(1e20), .want = "100000000000000000000" },
        .{ .val = h.vfloat(123456789012345683968.0), .want = "123456789012345680000" },
        .{ .val = h.vfloat(1e21), .want = "1e+21" },
        .{ .val = h.vfloat(1.5e300), .want = "1.5e+300" },
        .{ .val = h.vnum(9007199254740993), .want = "9007199254740993" },
        .{ .val = Value{ .number_string = "118446744073709551615" }, .want = "118446744073709551615" },
    };
    for (cases) |case| {
        const ctx = plCtx(client, utility, null);
        ctx.point = h.jo(&.{.{ "args", h.jo(&.{.{ "cookie", oneArg("cookie", "sid", "sid") }}) }});
        ctx.reqmatch = h.jo(&.{.{ "sid", case.val }});
        ctx.ctrl.headers = h.jo(&.{.{ "X-A", case.val }});
        ctx.spec = sdk.Spec.make(h.jo(&.{
            .{ "base", h.vstr("http://h") },
            .{ "path", h.vstr("/x/{id}") },
            .{ "params", h.jo(&.{.{ "id", case.val }}) },
            .{ "query", h.jo(&.{.{ "q", h.ja(&.{ case.val, h.vnum(1) }) }}) },
        }));
        ctx.result = sdk.SdkResult.make(h.omap());
        const sent = h.esc_url(case.want);
        const url = utility.make_url(ctx) catch ctx.pending_err.?.code;
        try testing.expectEqualStrings(try std.mem.concat(h.A(), u8, &.{ "http://h/x/", sent, "?q=", sent, "&q=1" }), url);
        const headers = utility.prepare_headers(ctx);
        try testing.expectEqualStrings(case.want, h.get_str(headers, "X-A") orelse "none");
        try testing.expectEqualStrings(try std.mem.concat(h.A(), u8, &.{ "sid=", sent }), h.get_str(headers, "cookie") orelse "none");
        try testing.expectEqualStrings(case.want, sdk.binary.item_text(case.val));
    }
}

test "pipeline passed: a number that is a credential is a secret in each of its texts" {
    const cfg = sdk.utilmod.make_clean_config(h.jo(&.{.{ "keys", h.ja(&.{h.vstr("apikey")}) }}));
    const given = h.vfloat(0.0000005);
    sdk.utilmod.clean_add_sensitive_cfg(cfg, h.jo(&.{.{ "apikey", given }}));
    for ([_][]const u8{ "0.0000005", h.stringify(given), "5e-7" }) |text| {
        try testing.expectEqualStrings("[redacted]", sdk.utilmod.clean_cfg_string(cfg, text));
    }
}

test "pipeline done: the cleaned explain record keeps the body size, never a sensitive field" {
    const field = "CANARY-PW-j4k8m2n6p0";
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const rec = fh.Recorder.new(null);
    utility.fetcher = rec.fetcher();
    const ctx = plCtx(client, utility, h.jo(&.{.{ "explain", h.omap() }}));
    const spec = reqSpec();
    spec.method = "POST";
    spec.body = h.jo(&.{ .{ "password", h.vstr(field) }, .{ "title", h.vstr("t") } });
    ctx.spec = spec;
    _ = utility.make_request(ctx) catch {};
    h.setp(ctx.ctrl.explain, "spec", spec.to_value());
    ctx.result = sdk.SdkResult.make(h.jo(&.{.{ "ok", h.vbool(true) }}));
    _ = utility.done(ctx) catch unreachable;
    const sent = h.get_str(fh.rec_fetchdef(rec, 0), "body") orelse "";
    try testing.expect(std.mem.indexOf(u8, sent, field) != null);
    const text = h.jsonify_compact(ctx.ctrl.explain);
    try testing.expect(std.mem.indexOf(u8, text, field) == null);
    const fetchdef = h.getp(ctx.ctrl.explain, "fetchdef");
    try testing.expect(h.veq(h.getp(fetchdef, "bodySize"), h.vnum(@intCast(sent.len))));
    try testing.expect(h.is_noval(h.getp(fetchdef, "body")));
    try testing.expect(h.veq(h.getp(fetchdef, "method"), h.vstr("POST")));
}

// =====================================================================
// done / make_error
// =====================================================================

test "pipeline done: returns resdata on success" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    ctx.result = sdk.SdkResult.make(h.jo(&.{
        .{ "ok", h.vbool(true) },
        .{ "resdata", h.jo(&.{.{ "id", h.vstr("i1") }}) },
    }));
    const out = utility.done(ctx) catch unreachable;
    try testing.expect(h.veq(h.getp(out, "id"), h.vstr("i1")));
}

test "pipeline done: errors when not ok" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, h.omap());
    ctx.result = sdk.SdkResult.make(h.jo(&.{.{ "ok", h.vbool(false) }}));
    try testing.expectError(error.Sdk, utility.done(ctx));
}

test "pipeline make_error: returns resdata when throw false" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, h.omap());
    ctx.ctrl.throw = false;
    ctx.result = sdk.SdkResult.make(h.jo(&.{
        .{ "ok", h.vbool(false) },
        .{ "resdata", h.vstr("fallback") },
    }));
    ctx.pending_err = ctx.make_error("test_code", "test message");
    const out = utility.make_error(ctx) catch unreachable;
    try testing.expect(h.veq(out, h.vstr("fallback")));
}

test "pipeline make_error: records to ctrl explain" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, h.jo(&.{.{ "explain", h.omap() }}));
    ctx.ctrl.throw = false;
    ctx.result = sdk.SdkResult.make(h.jo(&.{.{ "ok", h.vbool(false) }}));
    ctx.pending_err = ctx.make_error("x", "x");
    _ = utility.make_error(ctx) catch {};
    try testing.expect(!h.is_noval(h.getp(ctx.ctrl.explain, "err")));
}

// =====================================================================
// feature add
// =====================================================================

test "pipeline feature_add: appends by default" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    const start = client.features.items.len;
    utility.feature_add(ctx, sdk.BaseFeature.make());
    try testing.expect(client.features.items.len == start + 1);
    const last = client.features.items[client.features.items.len - 1];
    try testing.expect(std.mem.eql(u8, last.name(), "base"));
}

test "pipeline feature_add: ordering before after replace" {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    client.features.clearRetainingCapacity();

    utility.feature_add(ctx, named("a", null));
    utility.feature_add(ctx, named("b", null));
    try testing.expect(std.mem.eql(u8, names(client), "a,b"));

    utility.feature_add(ctx, named("z1", h.jo(&.{.{ "__before__", h.vstr("b") }})));
    try testing.expect(std.mem.eql(u8, names(client), "a,z1,b"));

    utility.feature_add(ctx, named("z2", h.jo(&.{.{ "__after__", h.vstr("a") }})));
    try testing.expect(std.mem.eql(u8, names(client), "a,z2,z1,b"));

    utility.feature_add(ctx, named("z3", h.jo(&.{.{ "__replace__", h.vstr("z1") }})));
    try testing.expect(std.mem.eql(u8, names(client), "a,z2,z3,b"));

    // An ordering option naming no existing feature falls back to append.
    utility.feature_add(ctx, named("z4", h.jo(&.{.{ "__before__", h.vstr("missing") }})));
    try testing.expect(std.mem.eql(u8, names(client), "a,z2,z3,b,z4"));
}

// =====================================================================
// prepare_auth
// =====================================================================

// Where this SDK's prepare_auth puts the credential. The API's own scheme
// decides the container and the name, so the cases read them from a probe
// run instead of assuming the authorization header. `pair` is the
// `<scheme>=` lead-in of a cookie credential, which rides the header bag
// under "cookie"; it is empty for a header or query credential.
const PlCred = struct {
    query: bool,
    name: []const u8,
    value: Value,
    pair: []const u8,
};

// The options auth block every case passes: the prefix alone, since the
// API's definition decides whether its scheme is HTTP Basic.
fn plAuth(prefix: []const u8) Value {
    return h.jo(&.{.{ "prefix", h.vstr(prefix) }});
}

// The credential as the scheme the cases run on sends it: under HTTP Basic
// the key is the user of the encoded pair, its password empty.
fn plSent(key: []const u8) []const u8 {
    const opts = fh.keyed(h.jo(&.{.{ "auth", plAuth("Bearer") }})) orelse return key;
    if (!std.mem.eql(u8, fh.kind_of(fh.scheme_of(opts)), "basic")) return key;
    const text = std.mem.concat(h.A(), u8, &.{ key, ":" }) catch unreachable;
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch unreachable;
    return enc.encode(buf, text);
}

// These options, on the scheme the cases run on, with the key where it binds one.
fn plKeyed(key: []const u8, opts: Value) ?Value {
    return fh.bound(fh.keyed(opts) orelse return null, key, null);
}

fn plBags() *sdk.Spec {
    return sdk.Spec.make(h.jo(&.{
        .{ "headers", h.omap() },
        .{ "query", h.omap() },
        .{ "step", h.vstr("s") },
    }));
}

fn plBag(spec: *sdk.Spec, query: bool) Value {
    return if (query) spec.query else spec.headers;
}

// A cookie credential as prepare_auth writes it for the probe key: one
// `<scheme>=K` pair and nothing else.
fn plCookiePair(text: []const u8) bool {
    const eq = std.mem.indexOfScalar(u8, text, '=') orelse return false;
    return 0 < eq and null == std.mem.indexOfScalar(u8, text, ';') and
        std.mem.eql(u8, text[eq + 1 ..], "K");
}

// Runs prepare_auth once over empty headers and query, and reports which it
// wrote to, and under what name. Null is a public API, a legitimate shape.
fn plAuthProbe(sdkopts: Value) ?PlCred {
    const client = sdk.test_sdk(vnull(), fh.at_path(sdkopts));
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    const spec = plBags();
    ctx.spec = spec;
    _ = utility.prepare_auth(ctx) catch return null;
    for ([_]bool{ false, true }) |query| {
        const bag = plBag(spec, query);
        if (bag != .object) continue;
        var it = bag.object.iterator();
        const kv = it.next() orelse continue;
        const name = kv.key_ptr.*;
        const value = kv.value_ptr.*;
        var pair: []const u8 = "";
        if (!query and std.mem.eql(u8, name, "cookie") and value == .string and
            plCookiePair(value.string))
        {
            pair = value.string[0 .. value.string.len - 1];
        }
        return .{ .query = query, .name = name, .value = value, .pair = pair };
    }
    return null;
}

// A first set of several schemes places each where the API declares it, and
// takes no auth.prefix.
fn plOneFirst() !void {
    const sets = fh.sets();
    if (0 < sets.len and 1 < fh.schemes_of(sets[0]).len) {
        std.debug.print("\n  SKIP pipeline prepare_auth: the first set of this SDK sends several schemes, each placed where the API declares it\n", .{});
        return error.SkipZigTest;
    }
}

// A client that signs leaves the credential to the hmac feature, so these
// cases run on the scheme fh.keyed pins, and skip where the API declares none.
fn plAuthKeyed() !void {
    try plOneFirst();
    if (null == fh.keyed(vnull())) {
        std.debug.print("\n  SKIP pipeline prepare_auth: {s}\n", .{fh.UNKEYED});
        return error.SkipZigTest;
    }
}

fn plAuthCredential() ?PlCred {
    return plAuthProbe(plKeyed("K", h.jo(&.{.{ "auth", plAuth("Bearer") }})) orelse return null);
}

// Every credential the scheme takes, a Basic password included, so something
// lands unless the API is public.
fn plAuthAnyCredential() ?PlCred {
    const opts = fh.keyed(h.jo(&.{.{ "auth", plAuth("Bearer") }})) orelse return null;
    return plAuthProbe(fh.bound(opts, "K", "S"));
}

// The kind of the API's primary scheme, "" where it declares none.
fn plPrimaryKind() []const u8 {
    const schemes = h.getp(sdk.make_config(), "schemes");
    if (schemes != .array or 0 == schemes.array.data.items.len) return "";
    return fh.kind_of(schemes.array.data.items[0]);
}

fn plPlaces(kind: []const u8) bool {
    for (fh.PLACING) |k| if (std.mem.eql(u8, k, kind)) return true;
    return false;
}

// Whether a Basic client of this user and password sends `Basic <pair>`.
fn plBasicSends(user: []const u8, pass: ?[]const u8, pair: []const u8) bool {
    const opts = fh.keyed(h.jo(&.{.{ "auth", plAuth("Basic") }})) orelse return false;
    const placed = plAuthPlaced(fh.bound(opts, user, pass), null) orelse return false;
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(pair.len)) catch unreachable;
    const want = std.mem.concat(h.A(), u8, &.{ "Basic ", enc.encode(buf, pair) }) catch unreachable;
    return h.veq(placed, h.vstr(want));
}

// Runs prepare_auth over fresh bags, seeding the credential's slot first
// when there is a seed, and returns what is left there: null when nothing.
fn plAuthPlaced(sdkopts: Value, seed: ?[]const u8) ?Value {
    const cred = plAuthCredential() orelse return null;
    const client = sdk.test_sdk(vnull(), fh.at_path(sdkopts));
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    const spec = plBags();
    if (seed) |s| {
        // cred.pair keeps a cookie seed from reading as a stranger's cookie.
        const seeded = std.mem.concat(h.A(), u8, &.{ cred.pair, s }) catch unreachable;
        h.setp(plBag(spec, cred.query), cred.name, h.vstr(seeded));
    }
    ctx.spec = spec;
    _ = utility.prepare_auth(ctx) catch {};
    const left = h.getp(plBag(spec, cred.query), cred.name);
    return if (h.is_noval(left)) null else left;
}

test "pipeline prepare_auth: guards missing spec" {
    try plOneFirst();
    const client = sdk.test_sdk(vnull(), fh.at_path(fh.bound(vnull(), "K", null)));
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, null);
    ctx.spec = null;
    _ = utility.prepare_auth(ctx) catch {};
    try testing.expect(std.mem.eql(u8, ctx.pending_err.?.code, "auth_no_spec"));
}

// Without this the cases below cannot fail for an SDK whose credential the
// probe misses: every one of them takes the public-API path instead.
test "pipeline prepare_auth: the probe finds the credential this SDK places" {
    try plAuthKeyed();
    try testing.expectEqual(plAuthAnyCredential() == null, plAuthCredential() == null);
    // A primary scheme that places a credential leaves no public-API path.
    if (plPlaces(plPrimaryKind())) try testing.expect(plAuthCredential() != null);
}

test "pipeline prepare_auth: apikey placed where this api puts it" {
    try plAuthKeyed();
    const cred = plAuthCredential() orelse {
        const opts = plKeyed("K", h.jo(&.{.{ "auth", plAuth("Bearer") }})) orelse return;
        try testing.expect(null == plAuthPlaced(opts, null));
        return;
    };
    if (0 < cred.pair.len) {
        // A cookie credential is a `<scheme>=<key>` pair, with no room for a prefix.
        try testing.expect(cred.value == .string and plCookiePair(cred.value.string));
        return;
    }
    // A header credential is prefix-joined; a query credential is the raw key.
    const want = if (cred.query) "K" else try std.mem.concat(h.A(), u8, &.{ "Bearer ", plSent("K") });
    try testing.expect(h.veq(cred.value, h.vstr(want)));
}

test "pipeline prepare_auth: raw apikey empty prefix as is" {
    try plAuthKeyed();
    const placed = plAuthPlaced(plKeyed("K", h.jo(&.{.{ "auth", plAuth("") }})) orelse return, null);
    const cred = plAuthCredential() orelse {
        try testing.expect(null == placed);
        return;
    };
    const want = std.mem.concat(h.A(), u8, &.{ cred.pair, if (cred.query or 0 < cred.pair.len) "K" else plSent("K") }) catch unreachable;
    try testing.expect(placed != null and h.veq(placed.?, h.vstr(want)));
}

// Where no credential is placed, what holds the scheme's name is the caller's and goes out.
fn plAuthLeft(left: ?Value) !void {
    const cred = plAuthCredential() orelse return testing.expect(null == left);
    const want = try std.mem.concat(h.A(), u8, &.{ cred.pair, "stale" });
    try testing.expect(left != null and h.veq(left.?, h.vstr(want)));
}

test "pipeline prepare_auth: empty apikey places no credential" {
    try plAuthKeyed();
    const opts = plKeyed("", h.jo(&.{.{ "auth", plAuth("Bearer") }})) orelse return;
    try plAuthLeft(plAuthPlaced(opts, "stale"));
}

test "pipeline prepare_auth: missing apikey places no credential" {
    try plAuthKeyed();
    const opts = fh.keyed(h.jo(&.{.{ "auth", plAuth("Bearer") }})) orelse return;
    const client = sdk.test_sdk(vnull(), fh.at_path(opts));
    // Skip if this SDK's options happen to carry a configured credential.
    const id = sdk.option.slot_id(fh.scheme_of(opts), null) orelse return;
    const held = sdk.option.walk(fh.at_home(client.options()), id);
    if (held == .string and held.string.len != 0) return;
    try plAuthLeft(plAuthPlaced(opts, "stale"));
}

// With auth switched off, the credential set is not sent.
test "pipeline prepare_auth: auth switched off places no credential" {
    try plAuthKeyed();
    const opts = plKeyed("K", h.jo(&.{.{ "auth", h.jo(&.{ .{ "prefix", h.vstr("Bearer") }, .{ "active", h.vbool(false) } }) }})) orelse return;
    try plAuthLeft(plAuthPlaced(opts, "stale"));
}

// A header's name has no case, the header that holds the cookies included; a
// cookie's and a query parameter's name has one. A query argument gives way.
test "pipeline prepare_auth: replaces the caller's credential, and what a call passes stays" {
    try plAuthKeyed();
    const opts = plKeyed("K", h.jo(&.{.{ "auth", plAuth("") }})) orelse return;
    const cred = plAuthCredential() orelse return;
    const where: []const u8 = if (cred.query) "query" else if (0 == cred.pair.len) "header" else "cookie";
    const name = if (0 == cred.pair.len) cred.name else cred.pair[0 .. cred.pair.len - 1];
    const lower = try std.ascii.allocLowerString(h.A(), name);
    const other = if (std.mem.eql(u8, lower, name)) try std.ascii.allocUpperString(h.A(), name) else lower;
    const seeded = h.omap();
    const wanted = h.omap();
    if (std.mem.eql(u8, where, "cookie")) {
        const kept = try std.fmt.allocPrint(h.A(), "other=1; {s}=2; {s}=", .{ other, name });
        h.setp(seeded, "Cookie", h.vstr(try std.mem.concat(h.A(), u8, &.{ kept, "stale" })));
        h.setp(wanted, "cookie", h.vstr(try std.mem.concat(h.A(), u8, &.{ kept, "K" })));
    } else {
        h.setp(seeded, "x-other", h.vstr("1"));
        h.setp(wanted, "x-other", h.vstr("1"));
        h.setp(seeded, other, h.vstr(if (cred.query) "2" else "stale"));
        if (cred.query) h.setp(wanted, other, h.vstr("2"));
        if (cred.query) h.setp(seeded, name, h.vstr("stale"));
        h.setp(wanted, name, h.vstr(if (cred.query) "K" else plSent("K")));
    }
    const arg = h.jo(&.{ .{ "name", h.vstr("own") }, .{ "orig", h.vstr(name) } });
    const matches = [_]Value{ h.omap(), h.jo(&.{.{ "own", h.vstr("stale") }}) };
    for (matches, [_]Value{ wanted, if (cred.query) wanted else seeded }) |match, want| {
        const client = sdk.test_sdk(vnull(), fh.at_path(opts));
        const utility = client.get_utility();
        const ctx = plCtx(client, utility, null);
        ctx.point = h.jo(&.{.{ "args", h.jo(&.{.{ where, h.ja(&.{arg}) }}) }});
        ctx.reqmatch = match;
        const spec = plBags();
        const bag = plBag(spec, cred.query);
        for (h.items_vec(seeded)) |kv| h.setp(bag, kv.k, kv.v);
        ctx.spec = spec;
        _ = try utility.prepare_auth(ctx);
        try testing.expectEqualStrings(h.stringify(want), h.stringify(bag));
    }
}

// HTTP Basic joins the user with a password, which may be empty (RFC 7617).
// Where the primary scheme is Basic, a probe that finds nothing fails here.
test "pipeline prepare_auth: HTTP Basic sends the user with a blank password" {
    try plOneFirst();
    if (!std.mem.eql(u8, plPrimaryKind(), "basic")) return;
    const cred = plAuthCredential();
    try testing.expect(cred != null and !cred.?.query and 0 == cred.?.pair.len);
    try testing.expect(plBasicSends("K", "S", "K:S"));
    try testing.expect(plBasicSends("K", null, "K:"));
    try testing.expect(plBasicSends("K", "", "K:"));
    const opts = fh.keyed(h.jo(&.{.{ "auth", plAuth("Basic") }})) orelse return error.TestUnexpectedResult;
    try plAuthLeft(plAuthPlaced(fh.bound(opts, "", "S"), "stale"));
}

// Each scheme a set sends alone, placing a credential, reads it from the
// options its slots bind: a key or a token as it is, a Basic user and
// password encoded as a pair. Auth off sends none.
test "pipeline prepare_auth: each scheme sends the options its slots bind" {
    if (0 == fh.sets().len) {
        std.debug.print("\n  SKIP pipeline prepare_auth binding: this SDK declares no scheme\n", .{});
        return error.SkipZigTest;
    }
    var checked: usize = 0;
    for (fh.sets()) |set| {
        const members = fh.schemes_of(set);
        if (1 != members.len or !plPlaces(fh.kind_of(members[0]))) continue;
        const scheme = members[0];
        const kind = fh.kind_of(scheme);
        const auth = h.getp(scheme, "auth");
        const name = h.get_str(set, "name") orelse "";
        const given = if (0 < name.len) h.jo(&.{.{ "auth", h.jo(&.{.{ "scheme", h.vstr(name) }}) }}) else h.omap();
        const opts = fh.bound(given, "BOUND01", "PASS01");
        const cred = plAuthProbe(opts) orelse {
            std.debug.print("the {s} scheme '{s}' placed nothing\n", .{ kind, h.get_str(scheme, "name") orelse "" });
            return error.NothingPlaced;
        };
        var raw: []const u8 = "BOUND01";
        if (std.mem.eql(u8, kind, "basic")) {
            const enc = std.base64.standard.Encoder;
            const buf = try h.A().alloc(u8, enc.calcSize("BOUND01:PASS01".len));
            raw = enc.encode(buf, "BOUND01:PASS01");
        }
        const prefix = h.get_str(auth, "prefix") orelse "";
        const want: []const u8 = if (cred.query)
            raw
        else if (std.mem.eql(u8, fh.placement(auth), "cookie"))
            try std.fmt.allocPrint(h.A(), "{s}={s}", .{ h.get_str(auth, "name") orelse "", raw })
        else if (0 < prefix.len)
            try std.fmt.allocPrint(h.A(), "{s} {s}", .{ prefix, raw })
        else
            raw;
        if (!h.veq(cred.value, h.vstr(want))) std.debug.print("{s}: {s}\n", .{ want, h.stringify(cred.value) });
        try testing.expect(h.veq(cred.value, h.vstr(want)));
        const off = h.clone(opts);
        sdk.option.place(off, fh.id_home("auth.active"), h.vbool(false));
        try testing.expect(null == plAuthProbe(off));
        std.debug.print("credential: {s} through {s}, none with auth off\n", .{ kind, try std.mem.join(h.A(), ", ", fh.slot_ids(scheme)) });
        checked += 1;
    }
    std.debug.print("pipeline prepare_auth: {d} scheme(s) send what their slots bind\n", .{checked});
}

// --- feature order (array form + test-first default) ------------------------

// The config declares each feature named here, and the server the options
// name: make_options refuses any other.
fn makeOptsFeature(feature: Value) *sdk.Context {
    const opts = fh.at_path(h.jo(&.{.{ "feature", feature }}));
    const server_name = sdk.option.walk(opts, fh.path_of("server.name"));
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{
        .utility = utility,
        .options = opts,
        .config = h.jo(&.{
            .{ "options", h.omap() },
            .{ "servers", h.ja(&.{h.jo(&.{
                .{ "name", server_name },
                .{ "url", h.vstr("https://order.example.test") },
            })}) },
            .{ "feature", h.jo(&.{
                .{ "cache", h.omap() },
                .{ "metrics", h.omap() },
                .{ "retry", h.omap() },
                .{ "test", h.omap() },
            }) },
        }),
    }, null);
    _ = utility.make_options(ctx) catch unreachable;
    return ctx;
}

// Of the active ones, as the constructor reads it: an option filled in names
// its feature too.
fn orderJoin(ctx: *sdk.Context) []const u8 {
    const order = sdk.option.held(ctx, &sdk.option.DERIVED.featureorder);
    var out: std.ArrayList(u8) = .empty;
    if (order == .array) {
        for (order.array.data.items) |v| {
            if (v != .string) continue;
            if (!h.veq(sdk.option.feature_option(ctx, v.string, "active"), h.vbool(true))) continue;
            if (out.items.len > 0) out.appendSlice(h.A(), ",") catch {};
            out.appendSlice(h.A(), v.string) catch {};
        }
    }
    return out.toOwnedSlice(h.A()) catch "";
}

test "pipeline feature order: map is test-first" {
    const opts = makeOptsFeature(h.jo(&.{
        .{ "metrics", h.jo(&.{.{ "active", h.vbool(true) }}) },
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
    }));
    try testing.expect(std.mem.eql(u8, orderJoin(opts), "test,metrics"));
}

test "pipeline feature order: array is explicit" {
    const opts = makeOptsFeature(h.ja(&.{
        h.jo(&.{ .{ "name", h.vstr("metrics") }, .{ "active", h.vbool(true) } }),
        h.jo(&.{ .{ "name", h.vstr("test") }, .{ "active", h.vbool(true) } }),
    }));
    try testing.expect(std.mem.eql(u8, orderJoin(opts), "metrics,test"));
    // the list is normalized to a map for merge/init, opts preserved.
    try testing.expect(h.veq(sdk.option.feature_option(opts, "metrics", "active"), h.vbool(true)));
    try testing.expect(h.veq(sdk.option.feature_option(opts, "test", "active"), h.vbool(true)));
}

test "pipeline feature order: map without test is sorted" {
    const opts = makeOptsFeature(h.jo(&.{
        .{ "retry", h.jo(&.{.{ "active", h.vbool(true) }}) },
        .{ "cache", h.jo(&.{.{ "active", h.vbool(true) }}) },
    }));
    try testing.expect(std.mem.eql(u8, orderJoin(opts), "cache,retry"));
}

// The point make_point chooses under an allow list, or the error code.
fn akPoint(allow: []const u8, reqmatch: Value, points: Value) []const u8 {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    // A context built by hand reads its own options, not its client's table.
    const ctx = utility.make_context(sdk.CtxSpec{
        .opname = "load",
        .client = client,
        .utility = utility,
        .options = fh.at_path(h.jo(&.{.{ "allow", h.jo(&.{.{ "op", h.ja(&.{h.vstr(allow)}) }}) }})),
    }, null);
    ctx.op = sdk.Operation.make(h.jo(&.{
        .{ "entity", h.vstr("episode") },
        .{ "name", h.vstr("load") },
        .{ "input", h.vstr("match") },
        .{ "points", points },
    }));
    ctx.reqmatch = reqmatch;
    ctx.mtch = h.omap();
    const point = utility.make_point(ctx) catch return ctx.pending_err.?.code;
    return if (h.is_noval(h.getp(h.getp(point, "select"), "$action"))) "plain" else "audio";
}

test "pipeline make_point: an allow list entry may name an action" {
    const exist = h.ja(&.{h.vstr("id")});
    const plain = h.jo(&.{
        .{ "method", h.vstr("GET") },
        .{ "parts", h.ja(&.{ h.vstr("episode"), h.vstr("{id}") }) },
        .{ "select", h.jo(&.{.{ "exist", exist }}) },
    });
    const audio = h.jo(&.{
        .{ "method", h.vstr("GET") },
        .{ "parts", h.ja(&.{ h.vstr("episode"), h.vstr("{id}"), h.vstr("audio") }) },
        .{ "select", h.jo(&.{ .{ "exist", exist }, .{ "$action", h.vstr("audio") } }) },
    });
    const points = h.ja(&.{ plain, audio });
    const a = h.jo(&.{ .{ "$action", h.vstr("audio") }, .{ "id", h.vstr("e1") } });
    const r = h.jo(&.{.{ "id", h.vstr("e1") }});
    try testing.expectEqualStrings("audio", akPoint("episode.load:audio", a, points));
    try testing.expectEqualStrings("point_op_allow", akPoint("episode.load:audio", r, points));
    try testing.expectEqualStrings("audio", akPoint("Episode.Load:AUDIO", a, points));
    try testing.expectEqualStrings("point_op_allow", akPoint("episode.load:video", a, points));
    try testing.expectEqualStrings("audio", akPoint("episode.load", a, points));
    try testing.expectEqualStrings("audio", akPoint("load", a, points));
    try testing.expectEqualStrings("plain", akPoint("load", r, points));
    try testing.expectEqualStrings("point_op_allow", akPoint("list", r, points));
}

// Kept for a project's own code: each answers as the accessor does.
test "pipeline helpers: allow_list_has and secrets_active" {
    try testing.expect(h.allow_list_has(h.ja(&.{ h.vstr("load"), h.vstr("List") }), "LIST"));
    try testing.expect(!h.allow_list_has(h.ja(&.{h.vstr("load")}), "lis"));
    try testing.expect(!h.allow_list_has(h.ja(&.{h.vstr("load")}), ""));
    try testing.expect(!h.allow_list_has(h.vstr("load,list"), "load"));
    try testing.expect(!h.allow_list_has(vnull(), "load"));
    const on = fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "secrets", h.jo(&.{.{ "active", h.vbool(true) }}) }}) }}));
    try testing.expect(h.secrets_active(on));
    try testing.expect(!h.secrets_active(h.omap()));
    // Station places the credential at the transport, as secrets does.
    const station = fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "station", h.jo(&.{.{ "active", h.vbool(true) }}) }}) }}));
    try testing.expect(h.secrets_active(station));
    try testing.expectEqualStrings("station", resolver(station) orelse "none");
    const off = fh.at_path(h.jo(&.{.{ "feature", h.jo(&.{.{ "station", h.jo(&.{.{ "active", h.vbool(false) }}) }}) }}));
    try testing.expect(!h.secrets_active(off));
    try testing.expect(resolver(off) == null);
}

// ---- construction: a client built with no credential --------------------

// A base of its own, so the client takes the first scheme, not a server's.
const KEYLESS_BASE = "https://keyless.example.test";

// Records each request, [url, fetchdef], and answers 200.
const KeylessFetch = struct {
    calls: std.ArrayList(Value),
    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *KeylessFetch = @ptrCast(@alignCast(p));
        self.calls.append(h.A(), arg) catch {};
        return fh.fh_response(200, h.omap(), h.jo(&.{.{ "content-type", h.vstr("application/json") }}));
    }
};

// A value that begins with the word basic or bearer, in any case.
fn keylessPrefixed(value: []const u8) bool {
    for ([_][]const u8{ "basic", "bearer" }) |word| {
        if (value.len < word.len or !std.ascii.eqlIgnoreCase(value[0..word.len], word)) continue;
        if (value.len == word.len) return true;
        const next = value[word.len];
        if (!(std.ascii.isAlphanumeric(next) or next == '_')) return true;
    }
    return false;
}

fn keylessQueryHas(url: []const u8, name: []const u8) bool {
    const q = std.mem.indexOfScalar(u8, url, '?') orelse return false;
    var it = std.mem.splitScalar(u8, url[q + 1 ..], '&');
    while (it.next()) |pair| {
        const key = pair[0 .. std.mem.indexOfScalar(u8, pair, '=') orelse pair.len];
        if (std.mem.eql(u8, key, name)) return true;
    }
    return false;
}

// The first set of schemes; null where the API declares none.
fn firstSet() Value {
    const sets = fh.sets();
    return if (0 < sets.len) sets[0] else h.vnull();
}

fn firstScheme() Value {
    const schemes = h.getp(sdk.make_config(), "schemes");
    return if (schemes == .array and 0 < schemes.array.data.items.len) schemes.array.data.items[0] else h.vnull();
}

fn strings(list: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (list == .array) for (list.array.data.items) |item| {
        if (item == .string) out.append(h.A(), item.string) catch {};
    };
    return out.items;
}

// Where this SDK sets the options of these ids.
fn idPaths(ids: Value) []const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (strings(ids)) |id| out.append(h.A(), sdk.option.path(id)) catch {};
    return out.items;
}

// What the first set is refused without, by path.
fn firstRequired() []const []const u8 {
    const first = firstSet();
    if (first == .object) return idPaths(h.getp(first, "credential"));
    const listed = h.getp(firstScheme(), "credential");
    return strings(if (listed == .array) listed else h.getp(sdk.make_config(), "credential"));
}

// The options that set the first set, by path.
fn firstNeeds() []const []const u8 {
    const first = firstSet();
    if (first == .object) return idPaths(h.getp(first, "option"));
    const listed = h.getp(firstScheme(), "needs");
    return strings(if (listed == .array) listed else h.getp(sdk.make_config(), "needs"));
}

fn firstSigns() bool {
    const first = firstSet();
    const members: []const Value = if (first == .object) fh.schemes_of(first) else if (firstScheme() == .object) &.{firstScheme()} else &.{};
    for (members) |s| {
        if (std.mem.eql(u8, fh.kind_of(s), "hmac")) return true;
    }
    return false;
}

// The active feature that resolves the credential, in these options.
fn resolver(options: Value) ?[]const u8 {
    if (h.veq(sdk.option.walk(options, fh.path_of("feature.secrets.active")), h.vbool(true))) return "secrets";
    if (h.veq(sdk.option.walk(options, fh.path_of("feature.station.active")), h.vbool(true))) return "station";
    return null;
}

// Whether the config starts such a feature, which leaves the keyless tests
// nothing to prove.
fn keylessResolved() !bool {
    const client = switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "base", h.vstr(KEYLESS_BASE) },
        .{ "auth", fh.auth_off() },
    })))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("no client with auth switched off: {s}\n", .{e.msg});
            return error.NoClient;
        },
    };
    const name = resolver(client.options()) orelse return false;
    std.debug.print("keyless: skipped, the {s} feature resolves the credential\n", .{name});
    return true;
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
test "construction keyless" {
    const config = sdk.make_config();
    const options = fh.at_home(h.getp(config, "options"));
    const required = firstRequired();
    const first = firstSet();
    var placing: std.ArrayList(Value) = .empty;
    if (first == .object) {
        for (fh.schemes_of(first)) |s| {
            if (!std.mem.eql(u8, fh.kind_of(s), "hmac")) try placing.append(h.A(), h.getp(s, "auth"));
        }
    } else try placing.append(h.A(), h.getp(options, "auth"));
    if (firstSigns()) {
        std.debug.print("keyless: skipped, the first scheme signs, which the hmac feature does\n", .{});
        return error.SkipZigTest;
    }
    if (try keylessResolved()) return error.SkipZigTest;
    if (fh.credentialed(options)) {
        std.debug.print("keyless: skipped, this SDK's config sets a credential\n", .{});
        return error.SkipZigTest;
    }

    const rec = h.A().create(KeylessFetch) catch unreachable;
    rec.* = .{ .calls = .empty };
    const opts = h.jo(&.{
        .{ "base", h.vstr(KEYLESS_BASE) },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(rec), KeylessFetch.call) }}) },
    });

    if (required.len > 0) {
        switch (sdk.SDK.new(fh.at_path(opts))) {
            .ok => return error.KeylessClientCreated,
            .err => |e| {
                try testing.expectEqualStrings("auth_required", e.code);
                for (required) |name| {
                    if (std.mem.indexOf(u8, e.msg, name) == null) std.debug.print("{s}: {s}\n", .{ name, e.msg });
                    try testing.expect(std.mem.indexOf(u8, e.msg, name) != null);
                }
                const off = try std.fmt.allocPrint(h.A(), "set {s} to false", .{fh.path_of("auth.active")});
                try testing.expect(std.mem.indexOf(u8, e.msg, off) != null);
                try testing.expectEqual(@as(usize, 0), rec.calls.items.len);
                std.debug.print("keyless: refused without {s}\n", .{try std.mem.join(h.A(), ", ", required)});
            },
        }
        return;
    }

    const client = switch (sdk.SDK.new(fh.at_path(opts))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("a client built without a credential was refused: {s}\n", .{e.msg});
            return error.KeylessClientRefused;
        },
    };
    const res = client.direct(h.jo(&.{ .{ "path", h.vstr("/keyless") }, .{ "method", h.vstr("GET") } }));
    try testing.expect(h.veq(h.getp(res, "ok"), h.vbool(true)));
    try testing.expectEqual(@as(usize, 1), rec.calls.items.len);

    const url: []const u8 = switch (h.get_elem(rec.calls.items[0], h.vnum(0), h.vnull())) {
        .string => |s| s,
        else => "",
    };
    const headers = h.getp(h.get_elem(rec.calls.items[0], h.vnum(1), h.vnull()), "headers");
    for (placing.items) |auth| {
        const name: []const u8 = h.get_str(auth, "name") orelse "";
        const where_in: []const u8 = h.get_str(auth, "in") orelse "";
        const where: []const u8 = if (where_in.len == 0) "header" else where_in;
        if (headers == .object) {
            var it = headers.object.iterator();
            while (it.next()) |kv| {
                const header = kv.key_ptr.*;
                const credential_header = std.ascii.eqlIgnoreCase(header, "authorization") or
                    std.ascii.eqlIgnoreCase(header, "cookie") or
                    (std.mem.eql(u8, where, "header") and name.len > 0 and std.ascii.eqlIgnoreCase(header, name));
                if (credential_header) std.debug.print("keyless: the header {s} was sent\n", .{header});
                try testing.expect(!credential_header);
            }
        }
        if (std.mem.eql(u8, where, "query") and name.len > 0) {
            try testing.expect(!keylessQueryHas(url, name));
        }
    }
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| {
            const value: []const u8 = switch (kv.value_ptr.*) {
                .string => |s| s,
                else => "",
            };
            try testing.expect(!keylessPrefixed(value));
        }
    }
    std.debug.print("keyless: sent 1 request, no credential\n", .{});
}

// Answers every request 401, with a JSON body of {}, and keeps what it was given last.
const Keyless401Fetch = struct {
    given: Value,
    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *Keyless401Fetch = @ptrCast(@alignCast(p));
        self.given = arg;
        const res = fh.fh_response(401, h.omap(), h.jo(&.{.{ "content-type", h.vstr("application/json") }}));
        h.setp(res, "statusText", h.vstr("Unauthorized"));
        return res;
    }
};

// A client, the URL and headers of the request it sent, and the message of a refused one.
const Asked = struct { client: *sdk.SDK, wire: Value, said: []const u8 = "" };

fn wireOf(call: Value) Value {
    return h.jo(&.{
        .{ "url", h.get_elem(call, h.vnum(0), h.vnull()) },
        .{ "headers", h.getp(h.get_elem(call, h.vnum(1), h.vnull()), "headers") },
    });
}

// A client of these options, with a base of its own, which leaves the set to
// the caller and the values.
fn probeClient(options: Value, fetch: Value) !*sdk.SDK {
    const given = if (options == .object) h.clone(options) else h.omap();
    sdk.option.place(given, fh.id_home("base"), h.vstr(KEYLESS_BASE));
    h.setp(given, "system", h.jo(&.{.{ "fetch", fetch }}));
    return switch (sdk.SDK.new(fh.at_path(given))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("the client was refused: {s}: {s}\n", .{ e.code, e.msg });
            return error.KeylessClientRefused;
        },
    };
}

// A request the server refuses as unauthorized, for a client of these options.
// Its operation declares the scheme's name as an argument, which the match
// gives or not.
fn answer401(options: Value, scheme: Value, match: Value) !Asked {
    return refusedCall(options, scheme, .{ .reqmatch = match });
}

fn refusedCall(options: Value, scheme: Value, given: sdk.CtxSpec) !Asked {
    const rec = h.A().create(Keyless401Fetch) catch unreachable;
    rec.* = .{ .given = h.vnull() };
    const client = try probeClient(options, h.callable(@ptrCast(rec), Keyless401Fetch.call));
    const args = h.jo(&.{.{ "params", h.olist() }});
    if (scheme == .object) {
        const at = fh.sent_at(scheme);
        const arg = h.jo(&.{ .{ "name", h.vstr(at.name) }, .{ "orig", h.vstr(at.name) }, .{ "kind", h.vstr(at.where) } });
        h.setp(args, at.where, h.ja(&.{arg}));
    }
    const utility = client.get_utility();
    var call = given;
    call.opname = "list";
    call.point = h.jo(&.{
        .{ "parts", h.olist() },
        .{ "args", args },
        .{ "params", h.olist() },
        .{ "alias", h.omap() },
        .{ "transform", h.omap() },
    });
    const ctx = utility.make_context(call, client.get_root_ctx());
    _ = try utility.make_spec(ctx);
    _ = try utility.make_request(ctx);
    _ = try utility.make_response(ctx);
    const res = ctx.result orelse return error.KeylessNoResult;
    const e = res.err orelse return error.KeylessNoError;
    try testing.expectEqualStrings("request_status", e.code);
    try testing.expectEqual(@as(i64, 401), res.status);
    return .{ .client = client, .wire = wireOf(rec.given), .said = e.msg };
}

fn keylessAnswer(options: Value) ![]const u8 {
    return (try answer401(options, h.vnull(), h.omap())).said;
}

// The client of these options, and the one request a direct call of it makes.
fn directly(options: Value, call: []const h.Pair) !Asked {
    const rec = h.A().create(KeylessFetch) catch unreachable;
    rec.* = .{ .calls = .empty };
    const client = try probeClient(options, h.callable(@ptrCast(rec), KeylessFetch.call));
    const args = h.jo(&.{ .{ "path", h.vstr("/probe") }, .{ "method", h.vstr("GET") } });
    for (call) |pair| h.setp(args, pair[0], pair[1]);
    const res = client.direct(args);
    if (!h.veq(h.getp(res, "ok"), h.vbool(true))) std.debug.print("the request failed: {s}\n", .{h.stringify(h.getp(res, "err"))});
    try testing.expect(h.veq(h.getp(res, "ok"), h.vbool(true)) and 1 == rec.calls.items.len);
    return .{ .client = client, .wire = wireOf(rec.calls.items[0]) };
}

// These options with others set over them, each at its path.
fn over(options: Value, others: []const h.Pair) Value {
    const out = h.clone(options);
    for (others) |pair| sdk.option.place(out, pair[0], pair[1]);
    return out;
}

// A key for the first set, which may need no option.
fn firstKeys(value: []const u8) Value {
    const keys = h.omap();
    const needs = firstNeeds();
    if (0 == needs.len) {
        if (sdk.option.slot_id(firstScheme(), null)) |id| sdk.option.place(keys, fh.id_home(id), h.vstr(value));
    }
    for (needs) |need| sdk.option.place(keys, fh.home_of(need), h.vstr(value));
    return keys;
}

// What one request carries under a scheme, where that scheme places it.
fn carried(wire: Value, scheme: Value) ?[]const u8 {
    return fh.found_at(h.get_str(wire, "url") orelse "", h.getp(wire, "headers"), scheme);
}

fn expectCarried(wire: Value, scheme: Value, want: []const u8) !void {
    const got = carried(wire, scheme) orelse "";
    if (!std.mem.eql(u8, want, got)) std.debug.print("{s}\n", .{h.stringify(wire)});
    try testing.expectEqualStrings(want, got);
}

// The request carries one credential under the scheme, and nowhere this value.
fn expectOne(wire: Value, scheme: Value, but: []const u8) !void {
    const got = carried(wire, scheme) orelse "";
    const text = h.stringify(wire);
    const one = 0 < got.len and null == std.mem.indexOf(u8, got, ", ") and null == std.mem.indexOf(u8, text, but);
    if (!one) std.debug.print("{s}\n", .{text});
    try testing.expect(one);
}

// A value that went out as a credential is one the cleaned copies mask.
fn expectRegistered(client: *sdk.SDK, value: []const u8) !void {
    const cleaned = sdk.utilmod.clean_str_util(client.get_root_ctx(), value);
    if (std.mem.indexOf(u8, cleaned, value) != null) std.debug.print("{s} went out unregistered\n", .{value});
    try testing.expect(null == std.mem.indexOf(u8, cleaned, value));
}

// What an unauthorized answer says where the first set lacks these options, and
// the feature that would place a credential for one of its schemes.
fn unsetText(lacks: []const []const u8) ![]const u8 {
    const last = lacks.len - 1;
    const many = 0 < last;
    const listed: []const u8 = if (many)
        try std.fmt.allocPrint(h.A(), "{s} and {s}", .{ try std.mem.join(h.A(), ", ", lacks[0..last]), lacks[last] })
    else
        lacks[0];
    const said = try std.fmt.allocPrint(h.A(), ": the {s} {s} not set", .{ listed, if (many) "options are" else "option is" });
    for (fh.schemes_of(firstSet())) |scheme| {
        const feature = h.get_str(scheme, "feature") orelse continue;
        for (fh.slot_ids(scheme)) |id| {
            if (!among(sdk.option.path(id), lacks)) continue;
            return std.fmt.allocPrint(h.A(), "{s}{s} the {s} feature is not active", .{ said, if (many) ", and" else " and", feature });
        }
    }
    return said;
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
test "construction keyless 401" {
    const config = sdk.make_config();
    const options = fh.at_home(h.getp(config, "options"));
    const required = firstRequired();
    const needs = firstNeeds();
    if (firstSigns()) {
        std.debug.print("keyless: skipped, the first scheme signs, which the hmac feature does\n", .{});
        return error.SkipZigTest;
    }
    if (try keylessResolved()) return error.SkipZigTest;
    if (fh.credentialed(options)) {
        std.debug.print("keyless: skipped, this SDK's config sets a credential\n", .{});
        return error.SkipZigTest;
    }

    const joined = try std.mem.join(h.A(), " and ", needs);
    const bare = "request: 401: Unauthorized";
    if (required.len == 0) {
        const want: []const u8 = if (needs.len == 0) bare else try std.fmt.allocPrint(h.A(), "{s}{s}", .{ bare, try unsetText(needs) });
        try testing.expectEqualStrings(want, try keylessAnswer(h.omap()));
        std.debug.print("keyless: 401 names {s}\n", .{if (needs.len == 0) "no option" else joined});
        if (needs.len > 1) {
            // Only the options the client has not set are named.
            const only = h.omap();
            for (needs[1..]) |name| sdk.option.place(only, fh.home_of(name), h.vstr("k1"));
            const one = try std.fmt.allocPrint(h.A(), "{s}{s}", .{ bare, try unsetText(needs[0..1]) });
            try testing.expectEqualStrings(one, try keylessAnswer(only));
            std.debug.print("keyless: 401 with {s} set names {s}\n", .{ try std.mem.join(h.A(), " and ", needs[1..]), needs[0] });
        }
    }
    const off = h.jo(&.{.{ "auth", fh.auth_off() }});
    if (needs.len > 0) {
        try testing.expectEqualStrings(bare ++ ": auth is switched off for this client", try keylessAnswer(off));
        std.debug.print("keyless: 401 with auth off says so\n", .{});
    }
    const keyed = try keylessAnswer(firstKeys("k1"));
    try testing.expectEqualStrings(bare, keyed);
    std.debug.print("keyless: 401 with a credential reads {s}\n", .{keyed});
    if (required.len > 0) return;

    // What the caller sets under the scheme's name goes out where the client
    // places no credential and gives way to the one it places, once either way,
    // and the refusal names no option. A set of several schemes has no one name.
    const first = firstSet();
    const scheme = if (first == .object) fh.schemes_of(first)[0] else h.jo(&.{.{ "auth", h.getp(options, "auth") }});
    const sent_name: []const u8 = h.get_str(h.getp(scheme, "auth"), "name") orelse "";
    if (1 < fh.schemes_of(first).len or (0 == sent_name.len and 0 == needs.len)) {
        std.debug.print("keyless: 401 with the caller's own credential: none, the first set has no one name\n", .{});
        return;
    }
    var sent: usize = 0;
    var replaced: usize = 0;
    for (fh.ways(scheme, "OWN01")) |way| {
        for ([_]Value{ h.omap(), off, firstKeys("k1") }, [_]bool{ false, false, true }) |given, holds| {
            const got = try answer401(over(given, &.{way}), scheme, h.omap());
            if (holds) {
                try expectOne(got.wire, scheme, "OWN01");
                replaced += 1;
            } else {
                try expectCarried(got.wire, scheme, "OWN01");
                sent += 1;
            }
            try testing.expectEqualStrings(bare, got.said);
        }
    }
    std.debug.print("keyless: 401 with the caller's own {s}: sent {d}, replaced {d}, bare {d}\n", .{ fh.sent_at(scheme).where, sent, replaced, sent + replaced });
}

// auth.name moves the credential of a set of one scheme. What the caller sets
// under either name goes out where the client places none, and is a value to
// clean; both names give way to a credential the client places.
test "construction keyless: what a caller sets under a renamed credential" {
    const placing = fh.placers(firstSet());
    const options = fh.at_home(h.getp(sdk.make_config(), "options"));
    if (1 != fh.schemes_of(firstSet()).len or 0 == placing.len or fh.credentialed(options)) {
        std.debug.print("renamed: skipped, the first set of this SDK places no one credential a client could rename\n", .{});
        return error.SkipZigTest;
    }
    if (try keylessResolved()) return error.SkipZigTest;
    const renamed = "X-App-Id";
    const name = h.Pair{ fh.id_home("auth.name"), h.vstr(renamed) };
    const where = fh.sent_at(placing[0]).where;
    const moved = fh.scheme_at(where, renamed);
    var sent: usize = 0;
    var replaced: usize = 0;
    for ([_]Value{ placing[0], moved }) |scheme| {
        for (fh.ways(scheme, "RENAMED01")) |way| {
            for ([_]bool{ false, true }) |active| {
                if (active and 0 < firstRequired().len) continue;
                const given = over(h.omap(), &.{ way, name });
                if (!active) sdk.option.place(given, fh.id_home("auth.active"), h.vbool(false));
                const kept = try answer401(given, scheme, h.omap());
                try expectCarried(kept.wire, scheme, "RENAMED01");
                try expectRegistered(kept.client, "RENAMED01");
                sent += 1;
            }
            const gave = try answer401(over(firstKeys("KEYED01"), &.{ way, name }), scheme, h.omap());
            try expectOne(gave.wire, moved, "RENAMED01");
            replaced += 1;
        }
    }
    std.debug.print("renamed: the caller's {s} went out {d} time(s) and gave way {d} time(s)\n", .{ where, sent, replaced });
}

// A client's header replaces the default of the same name, so one goes out.
test "construction keyless: a client's header replaces a default whatever its case" {
    const defaults = h.getp(fh.at_home(h.getp(sdk.make_config(), "options")), "headers");
    for (h.keysof_vec(defaults)) |name| {
        const scheme = fh.scheme_at("header", name);
        for (fh.ways(scheme, "CLIENT01")) |way| {
            const out = try directly(h.jo(&.{ .{ "auth", fh.auth_off() }, way }), &.{});
            try expectCarried(out.wire, scheme, "CLIENT01");
        }
    }
}

// What a call passes under a name, itself or as its operation's argument, goes
// out in place of the client's and of the credential, and the call is not
// changed. A query argument gives way to the credential, and is then no secret.
test "construction keyless: what a call passes replaces the client's whatever a header's case" {
    const placing = fh.placers(firstSet());
    const lone = 1 == fh.schemes_of(firstSet()).len;
    const own = if (0 < placing.len) placing[0] else h.vnull();
    var sent: usize = 0;
    for ([_]Value{ fh.scheme_at("header", "x-probe-a"), own, own }, 0..) |scheme, at| {
        if (scheme != .object or (2 == at and !lone)) continue;
        const options = if (2 == at) firstKeys("KEYED01") else h.jo(&.{.{ "auth", fh.auth_off() }});
        const name = fh.sent_at(scheme).name;
        const clients = fh.ways(scheme, "CLIENT01");
        var calls: std.ArrayList(h.Pair) = .empty;
        if (std.mem.eql(u8, fh.sent_at(scheme).where, "query")) {
            const path = try std.fmt.allocPrint(h.A(), "/probe?{s}=CALL01", .{name});
            try calls.append(h.A(), .{ "query", h.jo(&.{.{ name, h.vstr("CALL01") }}) });
            try calls.append(h.A(), .{ "path", h.vstr(path) });
        } else {
            const spelled = fh.ways(scheme, "CALL01");
            for (0..spelled.len) |i| try calls.append(h.A(), spelled[spelled.len - 1 - i]);
        }
        for (calls.items, 0..) |call, i| {
            const given = over(options, &.{clients[i % clients.len]});
            const passed = h.stringify(call[1]);
            const out = try directly(given, &.{call});
            try expectCarried(out.wire, scheme, "CALL01");
            try testing.expectEqualStrings(passed, h.stringify(call[1]));
            if (0 < at) try expectRegistered(out.client, "CALL01");
            const argued = try answer401(given, scheme, h.jo(&.{.{ name, h.vstr("CALL01") }}));
            const yields = 2 == at and std.mem.eql(u8, fh.sent_at(scheme).where, "query");
            try expectCarried(argued.wire, scheme, if (yields) "KEYED01" else "CALL01");
            const cleaned = sdk.utilmod.clean_str_util(argued.client.get_root_ctx(), "CALL01");
            if (yields) try testing.expectEqualStrings("CALL01", cleaned);
            // Through a binary handle, what the entity's match holds is the call's own.
            const transfer = h.jo(&.{ .{ "slot", h.vstr("") }, .{ "direction", h.vstr("write") } });
            const filed = try refusedCall(given, scheme, .{
                .mtch = h.jo(&.{.{ name, h.vstr("HELD01") }}),
                .ctrl = h.jo(&.{.{ "transfer", transfer }}),
            });
            try expectCarried(filed.wire, scheme, if (yields) "KEYED01" else "HELD01");
            sent += if (yields) @as(usize, 1) else 2;
        }
    }
    std.debug.print("call: what a call passed went out {d} time(s)\n", .{sent});
}

// ---- sets of schemes ----------------------------------------------------------

fn setSkip(why: []const u8) error{SkipZigTest} {
    std.debug.print("\n  SKIP construction sets: {s}\n", .{why});
    return error.SkipZigTest;
}

fn setName(set: Value) []const u8 {
    return h.get_str(set, "name") orelse "";
}

fn setSigns(set: Value) bool {
    for (fh.schemes_of(set)) |s| {
        if (std.mem.eql(u8, fh.kind_of(s), "hmac")) return true;
    }
    return false;
}

fn hasFeature(name: []const u8) bool {
    return h.getp(h.getp(sdk.make_config(), "feature"), name) == .object;
}

fn setCredential(set: Value) []const []const u8 {
    return strings(h.getp(set, "credential"));
}

// A value at each option a set's schemes read, and the signer on where the
// set signs and this SDK carries it.
fn keysOf(set: Value) Value {
    const keys = h.omap();
    for (fh.set_ids(set)) |id| sdk.option.place(keys, fh.id_home(id), h.vstr("v1"));
    if (setSigns(set) and hasFeature("hmac")) sdk.option.place(keys, fh.home_of(fh.path_of("feature.hmac.active")), h.vbool(true));
    return keys;
}

// The options with the secrets and station features off, where this SDK carries
// them: a model that switches one on exempts every client from the refusal.
fn quietly(options: Value) Value {
    if (hasFeature("secrets")) sdk.option.place(options, fh.home_of(fh.path_of("feature.secrets.active")), h.vbool(false));
    if (hasFeature("station")) sdk.option.place(options, fh.home_of(fh.path_of("feature.station.active")), h.vbool(false));
    return options;
}

// Whether a client of a set can be built outside test mode.
fn buildable(set: Value) bool {
    return !setSigns(set) or hasFeature("hmac") or 0 == setCredential(set).len;
}

fn withScheme(options: Value, name: []const u8) Value {
    const out = if (options == .object) h.clone(options) else h.omap();
    sdk.option.place(out, fh.id_home("auth.scheme"), h.vstr(name));
    return out;
}

// A client of this SDK's own config built of these options. A base of its
// own leaves the set to the caller and the values.
fn setClient(options: Value) sdk.NewResult {
    const given = if (options == .object) h.clone(options) else h.omap();
    if (null == sdk.option.lookup(given, fh.id_home("base"))) sdk.option.place(given, fh.id_home("base"), h.vstr(KEYLESS_BASE));
    return sdk.SDK.new(fh.at_path(given));
}

// The set a client of these options chose.
fn chose(options: Value) ![]const u8 {
    return switch (setClient(options)) {
        .ok => |c| switch (sdk.option.walk(fh.at_home(c.options()), fh.id_home("auth.scheme"))) {
            .string => |s| s,
            else => "",
        },
        .err => |e| {
            std.debug.print("{s}: {s}\n", .{ e.code, e.msg });
            return error.SetClientRefused;
        },
    };
}

fn refusedBy(options: Value, code: []const u8, words: []const []const u8) !void {
    switch (setClient(options)) {
        .ok => {
            std.debug.print("expected a {s} error\n", .{code});
            return error.ClientCreated;
        },
        .err => |e| {
            if (!std.mem.eql(u8, code, e.code)) std.debug.print("{s}: {s}\n", .{ e.code, e.msg });
            try testing.expectEqualStrings(code, e.code);
            for (words) |word| {
                if (std.mem.indexOf(u8, e.msg, word) == null) std.debug.print("{s}: {s}\n", .{ word, e.msg });
                try testing.expect(std.mem.indexOf(u8, e.msg, word) != null);
            }
        },
    }
}

fn among(item: []const u8, list: []const []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, item)) return true;
    }
    return false;
}

// Every scheme of every set, once, by name.
fn setSchemes() []const Value {
    var out: std.ArrayList(Value) = .empty;
    var seen: std.ArrayList([]const u8) = .empty;
    for (fh.sets()) |set| {
        for (fh.schemes_of(set)) |s| {
            const name = h.get_str(s, "name") orelse "";
            if (among(name, seen.items)) continue;
            seen.append(h.A(), name) catch {};
            out.append(h.A(), s) catch {};
        }
    }
    return out.items;
}

fn kindCount(schemes: []const Value, kind: []const u8) usize {
    var n: usize = 0;
    for (schemes) |s| {
        if (std.mem.eql(u8, fh.kind_of(s), kind)) n += 1;
    }
    return n;
}

fn schemeNamed(schemes: []const Value, name: []const u8) bool {
    for (schemes) |s| {
        if (std.mem.eql(u8, h.get_str(s, "name") orelse "", name)) return true;
    }
    return false;
}

// A set is named by its schemes' declared names joined by +, in any order; a
// set of one scheme by that name, or by a kind no other scheme has. A name no
// set sends alone, an unknown name and a shared kind are refused, listing the sets.
test "construction sets: auth.scheme names a set" {
    var picked: std.ArrayList(Value) = .empty;
    for (fh.sets()) |set| {
        if (0 < setName(set).len and buildable(set)) try picked.append(h.A(), set);
    }
    if (0 == picked.items.len) return setSkip("this SDK declares no named set");
    const schemes = setSchemes();
    var bykind: usize = 0;
    for (picked.items) |set| {
        var labels: std.ArrayList([]const u8) = .empty;
        for (fh.schemes_of(set)) |s| try labels.append(h.A(), h.get_str(s, "name") orelse "");
        std.mem.reverse([]const u8, labels.items);
        for ([_][]const u8{ setName(set), try std.mem.join(h.A(), "+", labels.items) }) |name| {
            try testing.expectEqualStrings(setName(set), try chose(withScheme(keysOf(set), name)));
        }
        const kind = fh.kind_of(fh.schemes_of(set)[0]);
        if (1 == labels.items.len and 1 == kindCount(schemes, kind) and !schemeNamed(schemes, kind)) {
            try testing.expectEqualStrings(setName(set), try chose(withScheme(keysOf(set), kind)));
            bykind += 1;
        }
    }
    var setnames: std.ArrayList([]const u8) = .empty;
    for (fh.sets()) |set| try setnames.append(h.A(), setName(set));
    try refusedBy(withScheme(h.omap(), "zznoset"), "scheme_unknown", &.{ "'zznoset'", try std.mem.join(h.A(), ", ", setnames.items) });
    var refused: usize = 1;
    var alone: std.ArrayList([]const u8) = .empty;
    for (fh.sets()) |set| {
        const members = fh.schemes_of(set);
        if (1 == members.len) try alone.append(h.A(), h.get_str(members[0], "name") orelse "");
    }
    for (schemes) |inner| {
        const name = h.get_str(inner, "name") orelse "";
        if (among(name, alone.items)) continue;
        var holder: []const u8 = "";
        for (fh.sets()) |set| {
            if (holder.len == 0 and schemeNamed(fh.schemes_of(set), name)) holder = setName(set);
        }
        try refusedBy(withScheme(h.omap(), name), "scheme_unknown", &.{ try std.fmt.allocPrint(h.A(), "'{s}'", .{name}), holder });
        refused += 1;
        break;
    }
    for (schemes) |s| {
        const kind = fh.kind_of(s);
        if (kindCount(schemes, kind) < 2 or schemeNamed(schemes, kind)) continue;
        try refusedBy(withScheme(h.omap(), kind), "scheme_ambiguous", &.{try std.fmt.allocPrint(h.A(), "'{s}'", .{kind})});
        refused += 1;
        break;
    }
    std.debug.print("sets: named {d} set(s), {d} by kind, refused {d} name(s)\n", .{ picked.items.len, bykind, refused });
}

// With none named, the server in use names the set; else the first set whose
// every option has a value; else the first, sent with what it has.
test "construction sets: with no set named, the first whose every option has a value" {
    const sets = fh.sets();
    var usable: std.ArrayList(Value) = .empty;
    for (sets) |set| {
        if (buildable(set)) try usable.append(h.A(), set);
    }
    if (sets.len < 2 or usable.items.len < 2) return setSkip("this SDK declares one set");
    var met: usize = 0;
    for (usable.items) |set| {
        const given = fh.set_ids(set);
        var expected: Value = h.vnull();
        for (sets) |s| {
            var all = true;
            for (fh.set_ids(s)) |id| {
                if (!among(id, given)) all = false;
            }
            if (all) {
                expected = s;
                break;
            }
        }
        try testing.expectEqualStrings(setName(expected), try chose(keysOf(set)));
        if (h.veq(h.getp(expected, "name"), h.getp(set, "name"))) met += 1;
    }
    const testmode = h.omap();
    sdk.option.place(testmode, fh.id_home("test.active"), h.vbool(true));
    try testing.expectEqualStrings(setName(sets[0]), try chose(testmode));
    var byserver: usize = 0;
    const servers = h.getp(sdk.make_config(), "servers");
    if (servers == .array) for (servers.array.data.items) |server| {
        const setname = h.get_str(server, "set") orelse continue;
        var found: Value = h.vnull();
        for (sets) |s| {
            if (std.mem.eql(u8, setname, setName(s))) found = s;
        }
        if (found != .object or !buildable(found)) continue;
        const opts = keysOf(found);
        sdk.option.place(opts, fh.id_home("server.name"), h.getp(server, "name"));
        try testing.expectEqualStrings(setName(found), try chose(opts));
        byserver += 1;
    };
    std.debug.print("sets: chose {d} of {d} set(s) by their values, {d} by the server\n", .{ met, usable.items.len, byserver });
}

// Where the project requires its credential, a client no set of which it can
// send is refused, naming every set that needs one, sets by or and options by
// and; a set the caller names is refused without its own options, by path.
test "construction sets: refuses a client that can send no set, naming each" {
    const sets = fh.sets();
    var required: std.ArrayList(Value) = .empty;
    for (sets) |set| {
        if (0 < setCredential(set).len) try required.append(h.A(), set);
    }
    if (0 == required.items.len or 0 == setCredential(sets[0]).len) {
        return setSkip("this SDK's project requires no credential of its first set");
    }
    const words: []const u8 = if (1 < required.items.len) blk: {
        var each: std.ArrayList([]const u8) = .empty;
        for (required.items) |set| {
            var paths: std.ArrayList([]const u8) = .empty;
            for (setCredential(set)) |id| try paths.append(h.A(), try std.fmt.allocPrint(h.A(), "`{s}`", .{sdk.option.path(id)}));
            try each.append(h.A(), try std.mem.join(h.A(), " and ", paths.items));
        }
        break :blk try std.fmt.allocPrint(h.A(), "set {s}", .{try std.mem.join(h.A(), ", or ", each.items)});
    } else try std.fmt.allocPrint(h.A(), "set the {s} option", .{try std.mem.join(h.A(), " and ", idPaths(h.getp(sets[0], "credential")))});
    const off = try std.fmt.allocPrint(h.A(), "set {s} to false", .{fh.path_of("auth.active")});
    try refusedBy(quietly(h.omap()), "auth_required", &.{ words, off });
    var bynames: usize = 0;
    for (required.items) |set| {
        if (0 == setName(set).len or !buildable(set)) continue;
        const own = try std.fmt.allocPrint(h.A(), "set the {s} option", .{try std.mem.join(h.A(), " and ", idPaths(h.getp(set, "credential")))});
        try refusedBy(withScheme(quietly(h.omap()), setName(set)), "auth_required", &.{own});
        _ = try chose(withScheme(quietly(keysOf(set)), setName(set)));
        bynames += 1;
    }
    std.debug.print("sets: refused naming {d} set(s), and {d} named set(s) without their own options\n", .{ required.items.len, bynames });
}

// auth.name and auth.prefix place the credential of a set of one scheme; a
// set of several places each where the API declares it, and refuses either.
test "construction sets: a set of several schemes takes no auth.name or auth.prefix" {
    var several: usize = 0;
    for (fh.sets()) |set| {
        if (fh.schemes_of(set).len < 2 or !buildable(set)) continue;
        for ([_][]const u8{ "name", "prefix" }) |key| {
            const id = try std.fmt.allocPrint(h.A(), "auth.{s}", .{key});
            const opts = withScheme(keysOf(set), setName(set));
            sdk.option.place(opts, fh.id_home(id), h.vstr("zz"));
            try refusedBy(opts, "set_placement", &.{ try std.fmt.allocPrint(h.A(), "'{s}'", .{setName(set)}), fh.path_of(id) });
        }
        several += 1;
    }
    if (0 == several) return setSkip("every set of this SDK holds one scheme");
    std.debug.print("sets: refused auth.name and auth.prefix for {d} set(s) of several schemes\n", .{several});
}

fn formed(gpa: std.mem.Allocator, scheme: Value, value: []const u8) ![]u8 {
    const auth = h.getp(scheme, "auth");
    const prefix: []const u8 = if (std.mem.eql(u8, fh.placement(auth), "header")) (h.get_str(auth, "prefix") orelse "") else "";
    return if (0 == prefix.len) gpa.dupe(u8, value) else std.fmt.allocPrint(gpa, "{s} {s}", .{ prefix, value });
}

// Whether each scheme of a set places a credential.
fn placesEach(set: Value) bool {
    for (fh.schemes_of(set)) |s| {
        if (!among(fh.kind_of(s), fh.PLACING)) return false;
    }
    return true;
}

// Whether another scheme of a set sends under the name of the one at this index.
fn sharesPlace(schemes: []const Value, at: usize) bool {
    const one = schemes[at .. at + 1];
    return fh.shares_name(one, schemes[0..at]) or fh.shares_name(one, schemes[at + 1 ..]);
}

// With no feature placing it, each scheme of a set of several sends its own
// options where the API declares it, whether the set is named or chosen by
// its values. Of schemes that share a place the last one's credential is there.
test "construction sets: a set of several schemes places each credential where its scheme declares it" {
    const gpa = testing.allocator;
    var several: std.ArrayList(Value) = .empty;
    defer several.deinit(gpa);
    for (fh.sets()) |set| {
        if (1 < fh.schemes_of(set).len and placesEach(set)) try several.append(gpa, set);
    }
    if (0 == several.items.len) return setSkip("this SDK declares no set of several schemes that each place a credential");
    var count: usize = 0;
    for (several.items) |set| {
        const schemes = fh.schemes_of(set);
        const own = try gpa.alloc([2][]const u8, schemes.len);
        defer gpa.free(own);
        const keys = h.omap();
        for (schemes, own, 0..) |scheme, *pair, i| {
            pair.* = .{ try std.fmt.allocPrint(h.A(), "ZZSET{d}A", .{i}), try std.fmt.allocPrint(h.A(), "ZZSET{d}B", .{i}) };
            const ids = fh.slot_ids(scheme);
            if (0 < ids.len) sdk.option.place(keys, fh.id_home(ids[0]), h.vstr(pair[0]));
            if (1 < ids.len and std.mem.eql(u8, fh.kind_of(scheme), "basic")) sdk.option.place(keys, fh.id_home(ids[1]), h.vstr(pair[1]));
        }
        var ways: std.ArrayList(Value) = .empty;
        defer ways.deinit(gpa);
        try ways.append(gpa, withScheme(keys, setName(set)));
        if (std.mem.eql(u8, setName(set), try chose(keys))) try ways.append(gpa, keys);
        for (ways.items) |options| {
            const wire = (try directly(quietly(options), &.{})).wire;
            for (schemes, own, 0..) |scheme, pair, i| {
                if (fh.shares_name(schemes[i .. i + 1], schemes[i + 1 ..])) continue;
                var joined: [64]u8 = undefined;
                var encoded: [128]u8 = undefined;
                const value = if (std.mem.eql(u8, fh.kind_of(scheme), "basic"))
                    std.base64.standard.Encoder.encode(&encoded, try std.fmt.bufPrint(&joined, "{s}:{s}", .{ pair[0], pair[1] }))
                else
                    pair[0];
                const want = try formed(gpa, scheme, value);
                defer gpa.free(want);
                const got = carried(wire, scheme);
                if (got == null or !std.mem.eql(u8, want, got.?)) std.debug.print("{s}: {s}: {s}\n", .{ setName(set), h.get_str(scheme, "name") orelse "", h.stringify(wire) });
                try testing.expectEqualStrings(want, got orelse "");
                count += 1;
            }
        }
    }
    std.debug.print("sets: placed {d} credential(s) of {d} set(s) of several schemes, each where its scheme declares it\n", .{ count, several.items.len });
}

// The refused request of a client of a set, with what the caller set beside its options.
fn callerBeside(set: Value, scheme: Value, way: h.Pair, keys: Value) !Asked {
    return answer401(over(withScheme(keys, setName(set)), &.{way}), scheme, h.omap());
}

// In a set of several, what the caller sets stands in for the one scheme it names
// and goes out beside the credentials of the others. Under the first set's
// name it gives way to another set, and goes out where that one sends nothing.
test "construction sets: what a caller sets beside a set" {
    const first = fh.placers(firstSet());
    var several: std.ArrayList(Value) = .empty;
    var others: std.ArrayList(Value) = .empty;
    for (fh.sets()) |set| {
        if (0 < setCredential(set).len or !placesEach(set)) continue;
        const schemes = fh.schemes_of(set);
        for (0..schemes.len) |i| {
            if (1 < schemes.len and !sharesPlace(schemes, i)) {
                try several.append(h.A(), set);
                break;
            }
        }
        if (0 < first.len and !fh.shares_name(first, fh.schemes_of(set))) try others.append(h.A(), set);
    }
    if (0 == several.items.len + others.items.len) return setSkip("no set of this SDK leaves a name for the caller to set");
    if (try keylessResolved()) return error.SkipZigTest;
    var beside: usize = 0;
    var dropped: usize = 0;
    var kept: usize = 0;
    for (several.items) |set| {
        const schemes = fh.schemes_of(set);
        for (schemes, 0..) |scheme, i| {
            if (sharesPlace(schemes, i)) continue;
            const keys = h.omap();
            for (schemes, 0..) |other, j| {
                if (i == j) continue;
                for (fh.slot_ids(other)) |id| sdk.option.place(keys, fh.id_home(id), h.vstr("SETKEY01"));
            }
            for (fh.ways(scheme, "CALLER01")) |way| {
                const out = try callerBeside(set, scheme, way, keys);
                try expectCarried(out.wire, scheme, "CALLER01");
                for (schemes, 0..) |other, j| {
                    if (i != j) try expectCarried(out.wire, other, carried(out.wire, other) orelse "a credential of its own");
                }
                try testing.expectEqualStrings("request: 401: Unauthorized", out.said);
                beside += 1;
            }
        }
    }
    for (others.items) |set| {
        for (first) |scheme| {
            for (fh.ways(scheme, "CALLER01")) |way| {
                const gave = try callerBeside(set, scheme, way, keysOf(set));
                if (carried(gave.wire, scheme) != null) std.debug.print("{s}: {s}\n", .{ setName(set), h.stringify(gave.wire) });
                try testing.expect(null == carried(gave.wire, scheme));
                dropped += 1;
                const alone = try callerBeside(set, scheme, way, h.omap());
                try expectCarried(alone.wire, scheme, "CALLER01");
                kept += 1;
            }
        }
    }
    std.debug.print("sets: the caller's credential went out beside {d} credential(s), gave way to {d} other set(s), and went out for {d} that sent none\n", .{ beside, dropped, kept });
}

// A set whose scheme needs a feature that is off, the signer or the secrets
// feature that refreshes a token the caller does not hold, constructs where the
// project does not require its credential, and an unauthorized answer names it.
// What the caller sets under the scheme's name goes out in its place.
test "construction sets: a 401 names the feature a set needs that is off" {
    var stood: usize = 0;
    var answered: usize = 0;
    var refused: usize = 0;
    var needing: usize = 0;
    for (fh.sets()) |set| {
        var needs = false;
        for (fh.schemes_of(set)) |s| {
            if (h.get_str(s, "feature") != null) needs = true;
        }
        if (!needs or 0 == setName(set).len) continue;
        needing += 1;
        const signs = setSigns(set);
        const options = h.omap();
        if (signs) {
            for (fh.set_ids(set)) |id| sdk.option.place(options, fh.id_home(id), h.vstr("v1"));
        }
        for (fh.schemes_of(set)) |s| {
            const feature = h.get_str(s, "feature") orelse continue;
            if (!hasFeature(feature)) continue;
            const at = try std.fmt.allocPrint(h.A(), "feature.{s}.active", .{feature});
            sdk.option.place(options, fh.home_of(fh.path_of(at)), h.vbool(false));
        }
        const given = withScheme(options, setName(set));
        if (0 < setCredential(set).len) {
            try refusedBy(given, if (signs) "hmac_inactive" else "auth_required", &.{});
            refused += 1;
            continue;
        }
        const said = try keylessAnswer(given);
        for (fh.schemes_of(set)) |s| {
            const feature = h.get_str(s, "feature") orelse continue;
            const words = try std.fmt.allocPrint(h.A(), "the {s} feature is not active", .{feature});
            if (std.mem.indexOf(u8, said, words) == null) std.debug.print("{s}\n", .{said});
            try testing.expect(std.mem.indexOf(u8, said, words) != null);
        }
        answered += 1;
        const only = fh.schemes_of(set)[0];
        const signer = h.get_str(h.getp(only, "hmac"), "header") orelse "";
        if (1 != fh.schemes_of(set).len or (signs and 0 == signer.len)) continue;
        const sender = if (signs) fh.scheme_at("header", signer) else only;
        for (fh.ways(sender, "CALLER01")) |way| {
            const out = try callerBeside(set, sender, way, options);
            try expectCarried(out.wire, sender, "CALLER01");
            try testing.expectEqualStrings("request: 401: Unauthorized", out.said);
            stood += 1;
        }
    }
    if (0 == needing) return setSkip("no set of this SDK needs a feature");
    std.debug.print("features: {d} set(s) constructed with a feature off and a 401 named it, {d} refused, the caller's credential sent for one on {d} request(s)\n", .{ answered, refused, stood });
}

// Each option the model moved, retired or finds unused: set where it was, or
// set at all, construction is refused, naming where it is set now or why it is
// not used.
test "construction: an option set where it was is refused" {
    var moved: usize = 0;
    var retired: usize = 0;
    var unused: usize = 0;
    for (sdk.option.OPTION) |*entry| {
        if (entry.active) for (entry.was) |was| {
            const given = fh.at_path(h.jo(&.{.{ "auth", fh.auth_off() }}));
            sdk.option.place(given, was, h.vstr("x"));
            const e = switch (sdk.SDK.new(given)) {
                .ok => {
                    std.debug.print("the {s} option was taken where it was\n", .{was});
                    return error.MovedOptionTaken;
                },
                .err => |refusal| refusal,
            };
            try testing.expectEqualStrings("option_moved", e.code);
            // The deepest path set is named: this one, not a moved map above it.
            var cited: ?[]const u8 = null;
            for (sdk.option.OPTION) |*other| {
                if (other.active) for (other.was) |at| {
                    const said = try std.fmt.allocPrint(h.A(), "the {s} option has moved: set {s} instead", .{ at, movedTo(at) });
                    if (std.mem.indexOf(u8, e.msg, said) != null) cited = at;
                };
            }
            const at = cited orelse {
                std.debug.print("{s}: {s}\n", .{ was, e.msg });
                return error.MovedOptionUnnamed;
            };
            try testing.expectEqualStrings(was, at);
            moved += 1;
        };
        if (entry.retired) |reason| {
            const given = fh.at_path(h.jo(&.{.{ "auth", fh.auth_off() }}));
            sdk.option.place(given, entry.path, h.vstr("x"));
            const said = try std.fmt.allocPrint(h.A(), "the {s} option is retired{s}{s}", .{
                entry.path, if (0 == reason.len) "" else ": ", reason,
            });
            try constructionRefused(given, "option_retired", said);
            retired += 1;
        }
    }
    for (try refusedKeys()) |key| {
        if (!std.mem.eql(u8, key.code, "option_unused")) continue;
        const given = fh.at_path(h.jo(&.{.{ "auth", fh.auth_off() }}));
        sdk.option.place(given, key.at, h.vstr("x"));
        try constructionRefused(given, key.code, key.said);
        unused += 1;
    }
    std.debug.print("options: refused {d} moved, {d} retired, {d} unused\n", .{ moved, retired, unused });
}

fn activePath(name: []const u8) ![]const u8 {
    return fh.path_of(try std.fmt.allocPrint(h.A(), "feature.{s}.active", .{name}));
}

// Options for a live client that turns each of these features on.
fn turningOn(features: []const []const u8, testmode: bool) !Value {
    const opts = fh.as_given(h.jo(&.{
        .{ "base", h.vstr("https://required.example.test") },
        .{ "auth", fh.auth_off() },
    }));
    for (features) |name| fh.place(opts, try activePath(name), h.vbool(true), false);
    if (testmode) fh.place(opts, fh.path_of("test.active"), h.vbool(true), false);
    return opts;
}

fn turningOff(name: []const u8) !Value {
    const opts = try turningOn(&.{}, false);
    fh.place(opts, try activePath(name), h.vbool(false), false);
    return opts;
}

// The config as a model that turns the feature on leaves it.
fn switchedOn(name: []const u8) !Value {
    const config = sdk.make_config();
    const path = try activePath(name);
    const inside = try std.fmt.allocPrint(h.A(), "{s}.{s}.", .{ fh.path_of("feature"), name });
    const at = if (std.mem.startsWith(u8, path, inside))
        try std.fmt.allocPrint(h.A(), "feature.{s}.options.{s}", .{ name, path[inside.len..] })
    else
        try std.fmt.allocPrint(h.A(), "options.{s}", .{path});
    fh.place(config, at, h.vbool(true), false);
    return config;
}

const Made = union(enum) { ok: Value, err: *sdk.ProjectNameError };

// The options a client makes of these, each at its path, under a config.
fn madeUnder(options: Value, config: Value) Made {
    const client = sdk.test_sdk(vnull(), vnull());
    const utility = client.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{
        .client = client,
        .utility = utility,
        .options = options,
        .config = config,
    }, null);
    const opts = utility.make_options(ctx) catch return .{ .err = ctx.take_err().? };
    return .{ .ok = opts };
}

// A test client is refused for no option, and shows which start with no value.
fn testModeOptions(features: []const []const u8) !Value {
    switch (madeUnder(try turningOn(features, true), sdk.make_config())) {
        .ok => |opts| return opts,
        .err => |e| {
            std.debug.print("a test client was refused: {s}\n", .{e.msg});
            return error.ClientRefused;
        },
    }
}

const RequiredCases = struct {
    held: Value,
    refused: usize = 0,
    created: usize = 0,

    // The first option a client with these features on has to set and starts without.
    fn wanted(self: *const RequiredCases, on: []const []const u8) ?*const sdk.option.OptionEntry {
        for (sdk.option.OPTION) |*entry| {
            const unset = switch (sdk.option.walk(self.held, entry.path)) {
                .null => true,
                .string => |s| 0 == s.len,
                else => false,
            };
            if (!entry.required or !unset) continue;
            const name = entry.feature orelse return entry;
            if (among(name, on)) return entry;
        }
        return null;
    }

    fn judge(self: *RequiredCases, options: Value, config: Value, on: []const []const u8) !void {
        const want = self.wanted(on);
        switch (madeUnder(options, config)) {
            .ok => {
                if (want) |entry| {
                    std.debug.print("a client without {s} was created\n", .{entry.path});
                    return error.ClientCreated;
                }
                self.created += 1;
            },
            .err => |e| {
                const entry = want orelse {
                    std.debug.print("a client that needs no required option: {s}\n", .{e.msg});
                    return error.ClientRefused;
                };
                const said = try std.fmt.allocPrint(h.A(), ": the {s} option is required", .{entry.path});
                try testing.expectEqualStrings("option_required", e.code);
                if (!std.mem.endsWith(u8, e.msg, said)) std.debug.print("{s}: {s}\n", .{ said, e.msg });
                try testing.expect(std.mem.endsWith(u8, e.msg, said));
                self.refused += 1;
            },
        }
    }
};

// A client outside test mode has to set a required option, and one of a
// feature's only where it turns the feature on, however it does.
test "construction: a required option" {
    var features: std.ArrayList([]const u8) = .empty;
    var any = false;
    for (sdk.option.OPTION) |*entry| {
        if (!entry.required) continue;
        any = true;
        const name = entry.feature orelse continue;
        if (!std.mem.eql(u8, name, "test") and !among(name, features.items)) try features.append(h.A(), name);
    }
    if (!any) {
        std.debug.print("required: skipped, this SDK requires no option\n", .{});
        return;
    }

    var cases = RequiredCases{ .held = try testModeOptions(features.items) };
    const starts = try testModeOptions(&.{});
    var own: std.ArrayList([]const u8) = .empty;
    for (features.items) |name| {
        if (h.veq(sdk.option.walk(starts, try activePath(name)), h.vbool(true))) try own.append(h.A(), name);
    }

    try cases.judge(try turningOn(&.{}, false), sdk.make_config(), own.items);
    for (features.items) |name| {
        var with: std.ArrayList([]const u8) = .empty;
        for (own.items) |one| {
            if (!std.mem.eql(u8, one, name)) try with.append(h.A(), one);
        }
        try with.append(h.A(), name);
        const on = with.items;
        const others = on[0 .. on.len - 1];
        try cases.judge(try turningOn(on[on.len - 1 ..], false), sdk.make_config(), on);
        try cases.judge(try turningOn(&.{}, false), try switchedOn(name), on);
        try cases.judge(try turningOff(name), sdk.make_config(), others);
        try cases.judge(try turningOff(name), try switchedOn(name), others);
        const beneath = try std.fmt.allocPrint(h.A(), "{s}.{s}.active", .{ fh.path_of("feature"), name });
        if (std.mem.eql(u8, try activePath(name), beneath)) {
            const listed = try turningOn(&.{}, false);
            const one = h.jo(&.{ .{ "name", h.vstr(name) }, .{ "active", h.vbool(true) } });
            fh.place(listed, fh.path_of("feature"), h.ja(&.{one}), true);
            try cases.judge(listed, sdk.make_config(), on);
        }
    }
    std.debug.print("required: refused {d} client(s), created {d} with its feature off\n", .{ cases.refused, cases.created });
}

// A key a caller may not set, and the words its refusal carries.
const RefusedKey = struct { at: []const u8, code: []const u8, said: []const u8 };

// Each key the table moves, retires or finds unused, in slot order, each path
// once: an unused credential's own path and each former path no active option
// lists, with the reason of the first entry to list it.
fn refusedKeys() ![]RefusedKey {
    var keys: std.ArrayList(RefusedKey) = .empty;
    for (sdk.option.OPTION) |*entry| {
        if (entry.active) for (entry.was) |was| try keys.append(h.A(), .{
            .at = was,
            .code = "option_moved",
            .said = try std.fmt.allocPrint(h.A(), "the {s} option has moved: set {s} instead", .{ was, movedTo(was) }),
        });
        if (entry.retired) |reason| try keys.append(h.A(), .{
            .at = entry.path,
            .code = "option_retired",
            .said = try std.fmt.allocPrint(h.A(), "the {s} option is retired{s}{s}", .{
                entry.path, if (0 == reason.len) "" else ": ", reason,
            }),
        });
        if (entry.unused) |reason| {
            var paths: std.ArrayList([]const u8) = .empty;
            try paths.append(h.A(), entry.path);
            try paths.appendSlice(h.A(), entry.was);
            for (paths.items) |at| {
                if (0 < movedTo(at).len or listedKey(keys.items, at)) continue;
                try keys.append(h.A(), .{
                    .at = at,
                    .code = "option_unused",
                    .said = try std.fmt.allocPrint(h.A(), "the {s} option is not used: {s}", .{ at, reason }),
                });
            }
        }
    }
    return keys.items;
}

fn listedKey(keys: []const RefusedKey, at: []const u8) bool {
    for (keys) |key| if (std.mem.eql(u8, key.at, at)) return true;
    return false;
}

fn pathDepth(dotted: []const u8) usize {
    return std.mem.count(u8, dotted, ".") + 1;
}

// Two keys a caller may not set, set together: the deeper key is set, and the
// shallower beside it unless the deeper sits beneath it.
fn refusedPair(shallow: RefusedKey, deep: RefusedKey) Value {
    const given = fh.at_path(h.jo(&.{.{ "auth", fh.auth_off() }}));
    sdk.option.place(given, deep.at, h.vstr("x"));
    const beneath = std.mem.startsWith(u8, deep.at, shallow.at) and deep.at.len > shallow.at.len and
        deep.at[shallow.at.len] == '.';
    if (!beneath) sdk.option.place(given, shallow.at, h.vstr("x"));
    return given;
}

// Of several keys a caller may not set, construction names the deepest, and
// of keys as deep, the first in slot order.
test "construction: of several refused keys the deepest is named" {
    const keys = try refusedKeys();
    var deeper: usize = 0;
    var level: usize = 0;
    for (keys, 0..) |first, i| {
        for (keys[i + 1 ..]) |later| {
            if (std.mem.eql(u8, first.at, later.at)) continue;
            if (0 == deeper and pathDepth(first.at) < pathDepth(later.at)) {
                try constructionRefused(refusedPair(first, later), later.code, later.said);
                deeper += 1;
            }
            if (0 == level and pathDepth(first.at) == pathDepth(later.at)) {
                try constructionRefused(refusedPair(later, first), first.code, first.said);
                level += 1;
            }
        }
    }
    std.debug.print("options: of keys set together, refused the deeper of {d} pair(s) and the first of {d} as deep\n", .{ deeper, level });
}

// The value a caller passed in an option's earlier form: a comma string for
// a list, a numeric string for an integer, else a value of the kind it was.
fn formerValue(entry: *const sdk.option.OptionEntry, from: []const u8) Value {
    if (std.mem.eql(u8, from, "null")) return vnull();
    if (std.mem.eql(u8, from, "number")) return h.vnum(20);
    if (std.mem.eql(u8, from, "boolean")) return h.vbool(true);
    if (std.mem.eql(u8, from, "list")) return h.ja(&.{h.vstr("x")});
    if (std.mem.eql(u8, from, "map")) return h.jo(&.{.{ "tenant", h.vstr("x") }});
    return h.vstr(switch (sdk.option.initial(entry.id)) {
        .array => "a,b",
        .integer => "4",
        else => "x",
    });
}

// Each option passed in its earlier form is refused before validation, with
// the code and the words its table entry carries: the first entry, in slot
// order, whose earlier form the value is.
test "construction: an option in its earlier form is refused" {
    var refused: usize = 0;
    for (sdk.option.OPTION) |*entry| {
        const earlier = entry.earlier orelse continue;
        const given = if (std.mem.eql(u8, earlier.at, fh.path_of("auth")))
            fh.at_path(h.omap())
        else
            fh.at_path(h.jo(&.{.{ "auth", fh.auth_off() }}));
        sdk.option.place(given, earlier.at, formerValue(entry, earlier.from));
        var first = earlier;
        for (sdk.option.OPTION) |*other| {
            const was = other.earlier orelse continue;
            if (std.mem.eql(u8, was.at, earlier.at) and std.mem.eql(u8, was.from, earlier.from)) {
                first = was;
                break;
            }
        }
        const said = try std.fmt.allocPrint(h.A(), "the {s} option {s}", .{ first.at, first.text });
        try constructionRefused(given, first.code, said);
        refused += 1;
    }
    std.debug.print("options: refused {d} earlier form(s)\n", .{refused});
    // The base model's lists and integers each had an earlier form.
    try testing.expect(0 < refused);
}

// `test.active` puts a client in test mode as SDK.test does: the test feature
// on, so the mock answers, unless the caller switched it off itself.
test "construction: test.active switches test mode on" {
    const client = switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
    })))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("{s}\n", .{e.msg});
            return error.TestModeRefused;
        },
    };
    try testing.expectEqualStrings("test", client.mode);
    const ctx = client.get_root_ctx();
    try testing.expect(h.veq(sdk.option.held(ctx, &sdk.option.DERIVED.testmode), h.vbool(true)));
    if (h.getp(h.getp(sdk.make_config(), "feature"), "test") == .null) return;
    try testing.expect(h.veq(sdk.option.feature_option(ctx, "test", "active"), h.vbool(true)));

    const off = switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
        .{ "feature", h.jo(&.{.{ "test", h.jo(&.{.{ "active", h.vbool(false) }}) }}) },
    })))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("{s}\n", .{e.msg});
            return error.TestModeRefused;
        },
    };
    const offctx = off.get_root_ctx();
    try testing.expect(h.veq(sdk.option.held(offctx, &sdk.option.DERIVED.testmode), h.vbool(true)));
    try testing.expect(h.veq(sdk.option.feature_option(offctx, "test", "active"), h.vbool(false)));
}

// A feature that starts has the settings the model gives it, whether its switch
// alone is given or the model starts it, and wherever this SDK sets the switch.
test "construction: a feature that starts has the model's settings" {
    const features = h.getp(sdk.make_config(), "feature");
    if (features != .object) return;
    const known = features.object.data.keys();
    var held: usize = 0;
    for (0..known.len + 1) |on| {
        const options = fh.filled(try turningOn(if (on < known.len) known[on .. on + 1] else &.{}, false));
        const made = switch (madeUnder(options, sdk.make_config())) {
            .ok => |opts| opts,
            .err => |e| {
                std.debug.print("{s}\n", .{e.msg});
                return error.ClientRefused;
            },
        };
        for (known) |name| {
            const own = h.getp(h.getp(features, name), "options");
            if (own != .object or !h.veq(sdk.option.walk(made, try activePath(name)), h.vbool(true))) continue;
            for (own.object.data.keys(), own.object.data.values()) |key, value| {
                const path = try std.fmt.allocPrint(h.A(), "{s}.{s}.{s}", .{ fh.path_of("feature"), name, key });
                if (std.mem.eql(u8, "active", key) or sdk.option.walk(options, path) != .null) continue;
                if (!h.veq(value, sdk.option.walk(made, path))) {
                    std.debug.print("{s} is not the model's\n", .{path});
                    return error.SettingLost;
                }
                held += 1;
            }
        }
    }
    std.debug.print("features: a client held {d} setting(s) of the model\n", .{held});
}

// A list a caller passes replaces the option's default whole, and one left
// unset holds the default.
test "construction: a list option replaces its default" {
    const client = switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "base", h.vstr(KEYLESS_BASE) },
        .{ "auth", fh.auth_off() },
        .{ "allow", h.jo(&.{.{ "method", h.ja(&.{h.vstr("GET")}) }}) },
        .{ "clean", h.jo(&.{.{ "values", h.ja(&.{h.vstr("zzvalue-q1w2e3")}) }}) },
    })))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("{s}\n", .{e.msg});
            return error.ListOptionRefused;
        },
    };
    const ctx = client.get_root_ctx();
    const methods = sdk.option.held(ctx, sdk.option.entry("allow.method"));
    try testing.expect(methods == .array and 1 == methods.array.data.items.len);
    const set = sdk.option.held(ctx, &sdk.option.DERIVED.allowmethod);
    try testing.expect(sdk.option.allows(set, "get"));
    try testing.expect(!sdk.option.allows(set, "POST"));
    const values = sdk.option.held(ctx, sdk.option.entry("clean.values"));
    try testing.expect(values == .array and 1 == values.array.data.items.len);
    try testing.expect(h.veq(sdk.option.held(ctx, sdk.option.entry("clean.keys")), sdk.option.initial("clean.keys")));
    try testing.expectEqualStrings("[redacted]", h.scalar_str(utility_clean(client, "zzvalue-q1w2e3")));
}

// Each map an option with a default sits in: an empty one is filled, and a
// value of another kind is refused, never replaced by the defaults. So is one
// in place of the feature map that test mode switches the mock on in.
test "construction: refuses a value given where an option takes a map" {
    var maps: std.ArrayList([]const u8) = .empty;
    for (sdk.option.OPTION) |*entry| {
        if (!entry.active or null == entry.default) continue;
        var from: usize = 0;
        while (std.mem.indexOfScalarPos(u8, entry.path, from, '.')) |dot| : (from = dot + 1) {
            const prefix = entry.path[0..dot];
            for (maps.items) |seen| {
                if (std.mem.eql(u8, seen, prefix)) break;
            } else try maps.append(h.A(), prefix);
        }
    }
    std.mem.sort([]const u8, maps.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    try testing.expect(0 < maps.items.len);

    for (maps.items) |at| {
        const given = h.omap();
        sdk.option.place(given, sdk.option.path("base"), h.vstr(KEYLESS_BASE));
        sdk.option.place(given, at, h.omap());
        sdk.option.place(given, sdk.option.path("auth.active"), h.vbool(false));
        const client = switch (sdk.SDK.new(fh.filled(given))) {
            .ok => |c| c,
            .err => |e| {
                std.debug.print("an empty {s}: {s}\n", .{ at, e.msg });
                return error.EmptyMapRefused;
            },
        };
        const ctx = client.get_root_ctx();
        for (sdk.option.OPTION) |*entry| {
            if (!entry.active or null == entry.default) continue;
            if (!std.mem.startsWith(u8, entry.path, at) or entry.path.len <= at.len or entry.path[at.len] != '.') continue;
            if (!h.veq(sdk.option.held(ctx, entry), entry.default_value())) std.debug.print("{s} is not its default\n", .{entry.path});
            try testing.expect(h.veq(sdk.option.held(ctx, entry), entry.default_value()));
        }
    }

    var refused: usize = 0;
    var cases: std.ArrayList(struct { at: []const u8, given: Value }) = .empty;
    for (maps.items) |at| {
        for ([_]Value{ h.vnum(123), h.vstr("x") }) |value| {
            const given = h.omap();
            sdk.option.place(given, at, value);
            try cases.append(h.A(), .{ .at = at, .given = given });
        }
    }
    for ([_][]const u8{ sdk.option.path("feature"), fh.path_of("feature.test") }) |at| {
        const given = h.omap();
        sdk.option.place(given, at, h.vnum(5));
        sdk.option.place(given, sdk.option.path("test.active"), h.vbool(true));
        try cases.append(h.A(), .{ .at = at, .given = given });
    }
    for (cases.items) |case| {
        switch (sdk.SDK.new(case.given)) {
            .ok => {
                std.debug.print("{s}: a client was made\n", .{case.at});
                return error.ClientCreated;
            },
            .err => |e| {
                if (!std.mem.eql(u8, "options_invalid", e.code)) std.debug.print("{s}: {s} {s}\n", .{ case.at, e.code, e.msg });
                try testing.expectEqualStrings("options_invalid", e.code);
            },
        }
        refused += 1;
    }
    std.debug.print("construction: refused {d} value(s) given where a map is expected\n", .{refused});
}

fn utility_clean(client: *sdk.SDK, text: []const u8) Value {
    return client.get_utility().clean(client.get_root_ctx(), h.vstr(text));
}

// With auth switched off a client is built without a credential even where
// the project requires one, and its requests carry none.
test "construction: auth.active false builds a client that sends no credential" {
    const rec = h.A().create(KeylessFetch) catch unreachable;
    rec.* = .{ .calls = .empty };
    const opts = h.jo(&.{
        .{ "base", h.vstr(KEYLESS_BASE) },
        .{ "auth", fh.auth_off() },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(rec), KeylessFetch.call) }}) },
    });
    const client = switch (sdk.SDK.new(fh.at_path(fh.bound(opts, "OFFKEY-z9x8", "OFFPASS-z9x8")))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("{s}\n", .{e.msg});
            return error.AuthOffRefused;
        },
    };
    const res = client.direct(h.jo(&.{ .{ "path", h.vstr("/off") }, .{ "method", h.vstr("GET") } }));
    try testing.expect(h.veq(h.getp(res, "ok"), h.vbool(true)));
    try testing.expectEqual(@as(usize, 1), rec.calls.items.len);
    const seen = h.stringify(rec.calls.items[0]);
    try testing.expect(std.mem.indexOf(u8, seen, "OFFKEY-z9x8") == null);
    try testing.expect(std.mem.indexOf(u8, seen, "OFFPASS-z9x8") == null);
}

// Every active option an earlier path became, sorted and joined as the
// refusal names them.
fn movedTo(at: []const u8) []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    for (sdk.option.OPTION) |*entry| {
        if (!entry.active) continue;
        for (entry.was) |was| {
            if (std.mem.eql(u8, was, at)) paths.append(h.A(), entry.path) catch {};
        }
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    return std.mem.join(h.A(), " or ", paths.items) catch at;
}

fn constructionRefused(given: Value, code: []const u8, said: []const u8) !void {
    switch (sdk.SDK.new(given)) {
        .ok => {
            std.debug.print("expected a {s} error\n", .{code});
            return error.ClientCreated;
        },
        .err => |e| {
            try testing.expectEqualStrings(code, e.code);
            if (std.mem.indexOf(u8, e.msg, said) == null) std.debug.print("{s}: {s}\n", .{ said, e.msg });
            try testing.expect(std.mem.indexOf(u8, e.msg, said) != null);
        },
    }
}

// Each request the client sends: its URL, and the two headers the writes
// below are about, kept on the testing allocator so the runner's leak check
// covers the recorder.
const WrittenFetch = struct {
    gpa: std.mem.Allocator,
    sent: std.ArrayList(Sent) = .empty,

    const Sent = struct { url: []u8, kept: bool, written: bool };

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *WrittenFetch = @ptrCast(@alignCast(p));
        const url = h.get_elem(arg, h.vnum(0), h.vnull());
        const headers = h.getp(h.get_elem(arg, h.vnum(1), h.vnull()), "headers");
        var kept = false;
        var written = false;
        if (headers == .object) {
            var it = headers.object.iterator();
            while (it.next()) |kv| {
                const value: []const u8 = if (kv.value_ptr.* == .string) kv.value_ptr.string else "";
                if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "x-kept")) kept = std.mem.eql(u8, value, "kept");
                if (std.ascii.eqlIgnoreCase(kv.key_ptr.*, "x-written")) written = true;
            }
        }
        const copy = try self.gpa.dupe(u8, if (url == .string) url.string else "");
        errdefer self.gpa.free(copy);
        try self.sent.append(self.gpa, .{ .url = copy, .kept = kept, .written = written });
        return fh.fh_response(200, h.omap(), h.jo(&.{.{ "content-type", h.vstr("application/json") }}));
    }

    fn deinit(self: *WrittenFetch) void {
        for (self.sent.items) |s| self.gpa.free(s.url);
        self.sent.deinit(self.gpa);
    }
};

// What a caller can write into: the root context's options, at any depth or
// a new map in their place, and the copy options() returns. None of it
// reaches a request or a later options(); the client has no options field
// to assign. The copies they hold are the SDK arena's (core/mem.zig).
test "construction: a write into the options changes no request" {
    try testing.expect(!@hasField(sdk.SDK, "options"));
    const before = "http://before.example.test";
    const after = "http://after.example.test";
    const hpath = try std.mem.concat(h.A(), u8, &.{ fh.path_of("headers"), ".x-written" });
    const bpath = fh.path_of("base");
    const Case = struct { label: []const u8, path: []const u8, value: []const u8 };
    const cases = [_]Case{
        .{ .label = "a header added inside the root context's options", .path = hpath, .value = "written" },
        .{ .label = "base replaced in the copy options() returns", .path = bpath, .value = after },
        .{ .label = "a new map assigned to the root context's options", .path = bpath, .value = after },
    };
    var rec: WrittenFetch = .{ .gpa = testing.allocator };
    defer rec.deinit();
    for (cases, 0..) |case, i| {
        const client = switch (sdk.SDK.new(fh.at_path(h.jo(&.{
            .{ "auth", fh.auth_off() },
            .{ "base", h.vstr(before) },
            .{ "path", h.jo(&.{ .{ "prefix", h.vstr("") }, .{ "suffix", h.vstr("") } }) },
            .{ "headers", h.jo(&.{.{ "x-kept", h.vstr("kept") }}) },
            .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&rec), WrittenFetch.call) }}) },
        })))) {
            .ok => |c| c,
            .err => |e| {
                std.debug.print("no client: {s}\n", .{e.msg});
                return error.NoClient;
            },
        };
        const root = client.get_root_ctx();
        var into = if (1 == i) client.options() else root.options;
        if (2 == i) {
            into = fh.at_path(h.jo(&.{
                .{ "base", h.vstr(after) },
                .{ "headers", h.jo(&.{.{ "x-written", h.vstr("written") }}) },
            }));
            root.options = into;
        } else {
            sdk.option.place(into, case.path, h.vstr(case.value));
        }
        try testing.expect(h.veq(sdk.option.walk(into, case.path), h.vstr(case.value)));

        const start = rec.sent.items.len;
        const res = client.direct(h.jo(&.{ .{ "path", h.vstr("/written") }, .{ "method", h.vstr("GET") } }));
        if (!h.veq(h.getp(res, "ok"), h.vbool(true))) std.debug.print("{s}: the request failed\n", .{case.label});
        try testing.expect(h.veq(h.getp(res, "ok"), h.vbool(true)));
        try testing.expectEqual(start + 1, rec.sent.items.len);
        const sent = rec.sent.items[start];
        if (!std.mem.eql(u8, sent.url, before ++ "/written") or !sent.kept or sent.written) {
            std.debug.print("{s}: sent {s}, x-kept {}, x-written {}\n", .{ case.label, sent.url, sent.kept, sent.written });
        }
        try testing.expectEqualStrings(before ++ "/written", sent.url);
        try testing.expect(sent.kept and !sent.written);

        const read = fh.at_home(client.options());
        try testing.expect(h.veq(h.getp(read, "base"), h.vstr(before)));
        try testing.expect(h.is_noval(h.getp(h.getp(read, "headers"), "x-written")));
    }
    std.debug.print("options: 3 writes into the root context's options and the copy the client hands out, no request changed\n", .{});
}

// The headers each request carried, as sent.
const CallFetch = struct {
    sent: std.ArrayList(Value) = .empty,

    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *CallFetch = @ptrCast(@alignCast(p));
        const headers = h.getp(h.get_elem(arg, h.vnum(1), h.vnull()), "headers");
        try self.sent.append(h.A(), h.clone(headers));
        return fh.fh_response(200, h.omap(), h.jo(&.{.{ "content-type", h.vstr("application/json") }}));
    }
};

// How often a request carried a header, in any case, and its value.
fn sentHeader(headers: Value, name: []const u8) struct { count: usize, value: []const u8 } {
    var count: usize = 0;
    var value: []const u8 = "";
    if (headers == .object) {
        var it = headers.object.iterator();
        while (it.next()) |kv| {
            if (!std.ascii.eqlIgnoreCase(kv.key_ptr.*, name)) continue;
            count += 1;
            value = if (kv.value_ptr.* == .string) kv.value_ptr.string else "";
        }
    }
    return .{ .count = count, .value = value };
}

// A call's own headers go with that call alone, over the client's of the same
// name in any case; a null one leaves the client's out of that call, and a
// credential among them is masked from then on.
test "construction: a call's own headers go with that call alone" {
    const token = "CALLTOKEN-q8w6e4r2";
    var rec: CallFetch = .{};
    const client = switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr("http://call.example.test") },
        .{ "headers", h.jo(&.{ .{ "x-kept", h.vstr("kept") }, .{ "x-over", h.vstr("client") } }) },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(&rec), CallFetch.call) }}) },
    })))) {
        .ok => |c| c,
        .err => |e| {
            std.debug.print("no client: {s}\n", .{e.msg});
            return error.NoClient;
        },
    };
    const own = h.jo(&.{
        .{ "X-Over", h.vstr("call") },
        .{ "x-kept", vnull() },
        .{ "x-call-token", h.vstr(token) },
    });
    for ([_]Value{ own, vnull() }) |headers| {
        const args = h.jo(&.{ .{ "path", h.vstr("/call") }, .{ "method", h.vstr("GET") } });
        if (headers != .null) h.setp(args, "ctrl", h.jo(&.{.{ "headers", headers }}));
        try testing.expect(h.veq(h.getp(client.direct(args), "ok"), h.vbool(true)));
    }
    try testing.expectEqual(@as(usize, 2), rec.sent.items.len);
    const first = rec.sent.items[0];
    const next = rec.sent.items[1];
    try testing.expectEqual(@as(usize, 1), sentHeader(first, "x-over").count);
    try testing.expectEqualStrings("call", sentHeader(first, "x-over").value);
    try testing.expectEqual(@as(usize, 0), sentHeader(first, "x-kept").count);
    try testing.expectEqualStrings(token, sentHeader(first, "x-call-token").value);
    try testing.expectEqualStrings("client", sentHeader(next, "x-over").value);
    try testing.expectEqualStrings("kept", sentHeader(next, "x-kept").value);
    try testing.expectEqual(@as(usize, 0), sentHeader(next, "x-call-token").count);
    const cleaned = sdk.utilmod.clean_str_util(client.get_root_ctx(), token);
    try testing.expect(null == std.mem.indexOf(u8, cleaned, token));
    std.debug.print("call headers: the first call's own went with it alone\n", .{});
}

// =====================================================================
// event stream
// =====================================================================

const EVENT_TYPE = "text/event-stream";
const EVENT_TEXT = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n";

// What a supplied fetch makes of this answer.
fn eventAnswer(status: i64, media: []const u8, text: []const u8, json: Value) Value {
    return h.jo(&.{
        .{ "status", h.vnum(status) },
        .{ "statusText", h.vstr(if (status < 400) "OK" else "ERR") },
        .{ "headers", h.jo(&.{.{ "content-type", h.vstr(media) }}) },
        .{ "json", h.json_thunk(json) },
        .{ "body", h.vstr(text) },
        .{ "unreadable", h.vbool(h.is_noval(json) and 0 < text.len) },
    });
}

// The same body as a stream: how many chunks were read, and whether it was let go.
const EventChunks = struct {
    chunks: []const []const u8,
    read: usize = 0,
    released: usize = 0,

    fn next(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *EventChunks = @ptrCast(@alignCast(p));
        if (self.chunks.len <= self.read) return h.vstr("");
        self.read += 1;
        return h.vstr(self.chunks[self.read - 1]);
    }
    fn release(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
        const self: *EventChunks = @ptrCast(@alignCast(p));
        self.released += 1;
        return h.vnull();
    }
    fn answer(self: *EventChunks) Value {
        return h.jo(&.{
            .{ "status", h.vnum(200) },
            .{ "statusText", h.vstr("OK") },
            .{ "headers", h.jo(&.{.{ "content-type", h.vstr(EVENT_TYPE) }}) },
            .{ "stream", h.callable(@ptrCast(self), next) },
            .{ "cancel", h.callable(@ptrCast(self), release) },
        });
    }
};

fn eventClient(answer: Value, sdkopts: Value) !*sdk.SDK {
    const given = if (sdkopts == .object) h.clone(sdkopts) else h.omap();
    h.setp(given, "auth", fh.auth_off());
    return probeClient(given, fh.constFn(answer));
}

// One operation through the pipeline's own steps, whose request is answered so.
fn eventCall(opname: []const u8, answer: Value, sdkopts: Value) !*sdk.Context {
    return controlledCall(opname, answer, sdkopts, null);
}

fn controlledCall(opname: []const u8, answer: Value, sdkopts: Value, ctrl: ?Value) !*sdk.Context {
    const client = try eventClient(answer, sdkopts);
    const utility = client.get_utility();
    const ctx = plCtx(client, utility, ctrl);
    ctx.op = sdk.Operation.make(h.jo(&.{.{ "name", h.vstr(opname) }}));
    ctx.point = h.jo(&.{
        .{ "response", h.jo(&.{ .{ "kind", h.vstr("json") }, .{ "media", h.vstr("application/json") } }) },
        .{ "transform", h.jo(&.{.{ "res", h.vstr("`body.item`") }}) },
    });
    ctx.spec = reqSpec();
    _ = try utility.make_request(ctx);
    _ = try utility.make_response(ctx);
    _ = try utility.make_result(ctx);
    return ctx;
}

fn eventRecord(text: []const u8) Value {
    return h.jo(&.{.{ "$body", h.vstr(text) }});
}

fn expectValue(want: Value, got: Value) !void {
    try testing.expectEqualStrings(h.jsonify_compact(want), h.jsonify_compact(got));
}

test "pipeline event stream: its text is the record, which no response transform reads" {
    for ([_][]const u8{ "load", "create", "update", "patch", "remove" }) |opname| {
        const result = (try eventCall(opname, eventAnswer(200, EVENT_TYPE, EVENT_TEXT, vnull()), vnull())).result.?;
        try testing.expect(result.ok);
        try expectValue(h.vstr(EVENT_TEXT), result.text);
        try expectValue(eventRecord(EVENT_TEXT), result.resdata);
    }
}

test "pipeline event stream: its type counts in any case, and with parameters" {
    for ([_][]const u8{ EVENT_TYPE ++ "; charset=utf-8", "TEXT/Event-Stream", EVENT_TYPE ++ ";x=y" }) |media| {
        const ctx = try eventCall("create", eventAnswer(200, media, EVENT_TEXT, vnull()), vnull());
        try expectValue(eventRecord(EVENT_TEXT), ctx.result.?.resdata);
    }
}

test "pipeline event stream: an empty one is an empty text, and a 204 has none" {
    const empty = (try eventCall("load", eventAnswer(200, EVENT_TYPE, "", vnull()), vnull())).result.?;
    try testing.expect(empty.ok);
    try expectValue(eventRecord(""), empty.resdata);
    const none = (try eventCall("load", eventAnswer(204, EVENT_TYPE, "", vnull()), vnull())).result.?;
    try testing.expect(none.ok);
    try testing.expect(h.is_noval(none.resdata));
}

// A server may send plain JSON under this type, which has always given its record.
test "pipeline event stream: a body that is one JSON value is its record, not a text" {
    const record = h.jo(&.{.{ "id", h.vstr("e1") }});
    const answer = eventAnswer(200, EVENT_TYPE, "{\"item\": {\"id\": \"e1\"}}", h.jo(&.{.{ "item", record }}));
    try expectValue(record, (try eventCall("load", answer, vnull())).result.?.resdata);
}

test "pipeline event stream: a stream a transport hands over is read once, and let go past the bound" {
    var two: EventChunks = .{ .chunks = &.{ "data: one\n\n", "data: two\n\n" } };
    const kept = (try eventCall("load", two.answer(), vnull())).result.?;
    try expectValue(eventRecord("data: one\n\ndata: two\n\n"), kept.resdata);
    try testing.expectEqual(@as(usize, 0), two.released);

    var one: EventChunks = .{ .chunks = &.{ "{\"item\": {\"id\":", " \"e1\"}}" } };
    const record = (try eventCall("load", one.answer(), vnull())).result.?;
    try expectValue(h.jo(&.{.{ "id", h.vstr("e1") }}), record.resdata);

    const chunk = "x" ** 40;
    var long: EventChunks = .{ .chunks = &.{ chunk, chunk, chunk } };
    const bound = h.jo(&.{.{ "limit", h.jo(&.{.{ "buffer", h.vnum(64) }}) }});
    const refused = (try eventCall("load", long.answer(), bound)).result.?;
    try testing.expectEqualStrings("response_too_large", refused.err.?.code);
    try testing.expectEqual(@as(usize, 2), long.read);
    try testing.expectEqual(@as(usize, 1), long.released);
}

test "pipeline event stream: one whose read fails is a failed read, or a cancelled call" {
    const Cut = struct {
        cancel: bool,
        flag: std.atomic.Value(bool) = .init(false),

        fn next(p: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
            const self: *@This() = @ptrCast(@alignCast(p));
            self.flag.store(self.cancel, .seq_cst);
            return error.ConnectionGone;
        }
    };
    const cases = [_]struct { cancel: bool, code: []const u8 }{
        .{ .cancel = false, .code = "response_body_read" },
        .{ .cancel = true, .code = "request_aborted" },
    };
    for (cases) |case| {
        var cut: Cut = .{ .cancel = case.cancel };
        const answer = h.jo(&.{
            .{ "status", h.vnum(200) },
            .{ "headers", h.jo(&.{.{ "content-type", h.vstr(EVENT_TYPE) }}) },
            .{ "stream", h.callable(@ptrCast(&cut), Cut.next) },
        });
        const ctrl = h.jo(&.{.{ "signal", sdk.cancel_signal(&cut.flag) }});
        const result = (try controlledCall("load", answer, vnull(), ctrl)).result.?;
        try testing.expect(!result.ok);
        try testing.expectEqualStrings(case.code, result.err.?.code);
    }
}

test "pipeline event stream: a list, another type and a failed status keep their errors" {
    const cases = [_]struct { opname: []const u8, status: i64, media: []const u8, code: []const u8 }{
        .{ .opname = "list", .status = 200, .media = EVENT_TYPE, .code = "response_content_type" },
        .{ .opname = "load", .status = 200, .media = "text/html", .code = "response_content_type" },
        .{ .opname = "load", .status = 200, .media = "text/plain", .code = "response_content_type" },
        .{ .opname = "load", .status = 401, .media = EVENT_TYPE, .code = "request_status" },
    };
    for (cases) |case| {
        const ctx = try eventCall(case.opname, eventAnswer(case.status, case.media, EVENT_TEXT, vnull()), vnull());
        const result = ctx.result.?;
        try testing.expect(!result.ok);
        try testing.expectEqualStrings(case.code, result.err.?.code);
        try testing.expect(null != std.mem.indexOf(u8, result.err.?.msg, "body: event: ping"));
    }
}

test "pipeline event stream: it is held to limit.buffer" {
    const bound = h.jo(&.{.{ "limit", h.jo(&.{.{ "buffer", h.vnum(64) }}) }});
    const text = "x" ** 64;
    const kept = (try eventCall("load", eventAnswer(200, EVENT_TYPE, text, vnull()), bound)).result.?;
    try expectValue(eventRecord(text), kept.resdata);
    const refused = (try eventCall("load", eventAnswer(200, EVENT_TYPE, text ++ "x", vnull()), bound)).result.?;
    try testing.expectEqualStrings("response_too_large", refused.err.?.code);
}

test "pipeline event stream: a cleaned copy masks a secret in it, and calls it no file" {
    const secret = "PIPELINE-STREAM-a1b2c3d4e5f6";
    const ctx = try eventCall("load", eventAnswer(200, EVENT_TYPE, "data: " ++ secret ++ "\n\n", vnull()), h.jo(&.{
        .{ "clean", h.jo(&.{ .{ "values", h.ja(&.{h.vstr(secret)}) }, .{ "mask", h.vstr("[redacted]") } }) },
    }));
    try expectValue(eventRecord("data: [redacted]\n\n"), ctx.client.?.get_utility().clean(ctx, ctx.result.?.body));
}

// The query of the URL a raw request asks, or the code that refuses it.
fn rawAsked(client: *sdk.SDK, args: Value) []const u8 {
    const def = client.prepare(args) catch return client.get_root_ctx().pending_err.?.code;
    const url = h.get_str(def, "url") orelse "";
    return url[std.mem.indexOfScalar(u8, url, '?') orelse 0 ..];
}

test "pipeline raw request: takes a query as text, and refuses an argument without names" {
    const client = try eventClient(vnull(), vnull());
    const path = h.vstr("x?z=0#end");
    for ([_][2][]const u8{ .{ "q=1", "?z=0&q=1#end" }, .{ "?q=1", "?z=0&q=1#end" }, .{ "", "?z=0#end" } }) |case| {
        const args = h.jo(&.{ .{ "path", path }, .{ "query", h.vstr(case[0]) } });
        try testing.expectEqualStrings(case[1], rawAsked(client, args));
    }
    for ([_][]const u8{ "headers", "query", "params" }) |name| {
        try testing.expectEqualStrings("?z=0#end", rawAsked(client, h.jo(&.{ .{ "path", path }, .{ name, vnull() } })));
        for ([_]Value{ h.ja(&.{h.vstr("a")}), h.vnum(5) }) |val| {
            const args = h.jo(&.{ .{ "path", path }, .{ name, val } });
            try testing.expectEqualStrings("request_args_invalid", rawAsked(client, args));
        }
    }
    try testing.expectEqualStrings("request_args_invalid", rawAsked(client, h.vstr("x")));
    const res = client.direct(h.jo(&.{ .{ "path", h.vstr("x") }, .{ "headers", h.vstr("X-A: 1") } }));
    const told = h.get_str(res, "err") orelse "";
    try testing.expect(null != std.mem.indexOf(u8, told, "takes names with their values, got string"));
}

test "pipeline: a failed GraphQL request gives the code of the kind its server names" {
    const cases = [_]struct { first: Value, code: []const u8, missing: bool }{
        .{ .first = h.jo(&.{.{ "type", h.vstr("NOT_FOUND") }}), .code = "request_notfound", .missing = true },
        .{ .first = h.jo(&.{.{ "extensions", h.jo(&.{.{ "code", h.vstr("THROTTLED") }}) }}), .code = "request_ratelimit", .missing = false },
        .{ .first = h.jo(&.{.{ "message", h.vstr("No kind") }}), .code = "request_graphql", .missing = false },
    };
    for (cases) |case| {
        const code = sdk.utilmod.graphql_error_code(case.first);
        try testing.expectEqualStrings(case.code, code);
        try testing.expectEqual(case.missing, sdk.ProjectNameError.make(code, "x").not_found());
    }

    const answer = h.jo(&.{.{ "errors", h.ja(&.{h.jo(&.{.{ "message", h.vstr("No such thing") }})}) }});
    const client = try eventClient(eventAnswer(200, "application/json", "{}", answer), vnull());
    const res = client.graphql("query { a }", vnull(), vnull());
    try expectValue(h.vbool(false), h.getp(res, "ok"));
    try expectValue(h.vstr("ProjectNameSDK: graphql: No such thing"), h.getp(res, "err"));
}

test "pipeline event stream: direct answers its text as the data" {
    const args = h.jo(&.{
        .{ "method", h.vstr("POST") },
        .{ "path", h.vstr("/thing") },
        .{ "body", h.jo(&.{.{ "stream", h.vbool(true) }}) },
    });
    for ([_][]const u8{ EVENT_TEXT, "" }) |text| {
        const client = try eventClient(eventAnswer(200, EVENT_TYPE ++ "; charset=utf-8", text, vnull()), vnull());
        const res = client.direct(args);
        try expectValue(h.vbool(true), h.getp(res, "ok"));
        try expectValue(h.vstr(text), h.getp(res, "data"));
        try expectValue(h.vstr(text), h.getp(res, "text"));
        try testing.expect(h.is_noval(h.getp(res, "err")));
    }

    const record = h.jo(&.{.{ "id", h.vstr("e1") }});
    const json = try eventClient(eventAnswer(200, EVENT_TYPE, "{\"id\": \"e1\"}", record), vnull());
    try expectValue(record, h.getp(json.direct(args), "data"));

    const cases = [_]struct { status: i64, media: []const u8, said: []const u8 }{
        .{ .status = 200, .media = "text/html", .said = "expected JSON, got text/html" },
        .{ .status = 401, .media = EVENT_TYPE, .said = "request: 401: ERR" },
    };
    for (cases) |case| {
        const client = try eventClient(eventAnswer(case.status, case.media, EVENT_TEXT, vnull()), vnull());
        const res = client.direct(args);
        try expectValue(h.vbool(false), h.getp(res, "ok"));
        try testing.expect(null != std.mem.indexOf(u8, h.get_str(res, "err") orelse "", case.said));
    }
}
