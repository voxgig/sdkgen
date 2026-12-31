// Primary utility tests — direct-assertion coverage of the SDK pipeline
// utility surface (mirrors tm/rust/tests/primary_utility_test.rs and
// tm/go/test/primary_utility_test.go). The donors also drive the shared
// test.json `primary` subtree through a data runner; here the same utilities
// are exercised with explicit inputs and assertions, which keeps the zig
// suite hermetic (no external fixture parsing) while covering every primary
// utility method.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const util = sdk.utilmod;
const Value = sdk.Value;
const testing = std.testing;

fn vnull() Value {
    return Value{ .null = {} };
}

fn baseClient() *sdk.SDK {
    return sdk.test_sdk(vnull(), vnull());
}

// Auth off, in test mode as baseClient is, so a server variable the API
// leaves empty takes its test value rather than refusing the options.
fn testmodeOptions() Value {
    return fh.at_path(h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
    }));
}

fn makeTestCtx(client: *sdk.SDK, utility: *sdk.Utility) *sdk.Context {
    return utility.make_context(sdk.CtxSpec{
        .opname = "load",
        .client = client,
        .utility = utility,
    }, client.get_root_ctx());
}

fn makeTestFullCtx(client: *sdk.SDK, utility: *sdk.Utility) *sdk.Context {
    const ctx = makeTestCtx(client, utility);
    ctx.point = h.jo(&.{
        .{ "parts", h.ja(&.{ h.vstr("items"), h.vstr("{id}") }) },
        .{ "args", h.jo(&.{.{ "params", h.ja(&.{h.jo(&.{
            .{ "name", h.vstr("id") },
            .{ "reqd", h.vbool(true) },
        })}) }}) },
        .{ "params", h.ja(&.{h.vstr("id")}) },
        .{ "alias", h.omap() },
        .{ "select", h.omap() },
        .{ "active", h.vbool(true) },
        .{ "transform", h.omap() },
    });
    ctx.mtch = h.jo(&.{.{ "id", h.vstr("item01") }});
    ctx.reqmatch = h.jo(&.{.{ "id", h.vstr("item01") }});
    return ctx;
}

// A probe feature that records init + a named hook dispatch.
const ProbeFeature = struct {
    nm: []const u8,
    active_: bool,
    hooked: *bool,
    inited: *bool,

    fn make(nm: []const u8, active_: bool, hooked: *bool, inited: *bool) sdk.Feature {
        const s = h.A().create(ProbeFeature) catch unreachable;
        s.* = .{ .nm = nm, .active_ = active_, .hooked = hooked, .inited = inited };
        return .{ .ptr = @ptrCast(s), .vtable = &vt };
    }
    fn s_of(p: *anyopaque) *ProbeFeature {
        return @ptrCast(@alignCast(p));
    }
    fn vname(p: *anyopaque) []const u8 {
        return s_of(p).nm;
    }
    fn vactive(p: *anyopaque) bool {
        return s_of(p).active_;
    }
    fn vaddopts(_: *anyopaque) Value {
        return vnull();
    }
    fn vinit(p: *anyopaque, _: *sdk.Context, _: Value) void {
        s_of(p).inited.* = true;
    }
    fn vdispatch(p: *anyopaque, name: []const u8, _: *sdk.Context) void {
        if (std.mem.eql(u8, name, "TestHook")) s_of(p).hooked.* = true;
    }
    const vt = sdk.Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

// A system.fetch mock that records each call and replies 200.
const FetchRec = struct {
    calls: std.ArrayList(Value),
    fn call(p: *anyopaque, _: std.mem.Allocator, arg: Value) anyerror!Value {
        const self: *FetchRec = @ptrCast(@alignCast(p));
        self.calls.append(h.A(), arg) catch {};
        return h.jo(&.{ .{ "status", h.vnum(200) }, .{ "statusText", h.vstr("OK") } });
    }
    fn new() *FetchRec {
        const s = h.A().create(FetchRec) catch unreachable;
        s.* = .{ .calls = .empty };
        return s;
    }
    fn fn_val(self: *FetchRec) Value {
        return h.callable(@ptrCast(self), call);
    }
};

// =====================================================================

test "primary utility exists" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestCtx(client, utility);
    try testing.expect(std.mem.eql(u8, util.prepare_method_util(ctx), "GET"));
    try testing.expect(utility.prepare_headers(ctx) == .object);
    try testing.expect(util.prepare_query_util(ctx) == .object);
    try testing.expect(util.prepare_params_util(ctx) == .object);
    ctx.options = testmodeOptions();
    try testing.expect((try utility.make_options(ctx)) == .object);
    _ = utility.clean(ctx, h.vstr("x"));
}

test "primary clean basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestCtx(client, utility);
    const val = h.jo(&.{ .{ "key", h.vstr("secret123") }, .{ "name", h.vstr("test") } });
    try testing.expect(!h.is_noval(utility.clean(ctx, val)));
}

test "primary prepare_method by op" {
    const client = baseClient();
    const utility = client.get_utility();
    const load = utility.make_context(sdk.CtxSpec{ .opname = "load", .client = client, .utility = utility }, client.get_root_ctx());
    const create = utility.make_context(sdk.CtxSpec{ .opname = "create", .client = client, .utility = utility }, client.get_root_ctx());
    const remove = utility.make_context(sdk.CtxSpec{ .opname = "remove", .client = client, .utility = utility }, client.get_root_ctx());
    try testing.expect(std.mem.eql(u8, util.prepare_method_util(load), "GET"));
    try testing.expect(std.mem.eql(u8, util.prepare_method_util(create), "POST"));
    try testing.expect(std.mem.eql(u8, util.prepare_method_util(remove), "DELETE"));
}

test "primary make_options basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestCtx(client, utility);
    ctx.options = testmodeOptions();
    const opts = fh.at_home(try utility.make_options(ctx));
    try testing.expect(opts == .object);
    try testing.expect(!h.is_noval(h.getp(opts, "base")));
}

test "primary make_fetch_def basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.spec = sdk.Spec.make(h.jo(&.{
        .{ "base", h.vstr("http://localhost:8080") },
        .{ "prefix", h.vstr("/api") },
        .{ "path", h.vstr("items/item01") },
        .{ "suffix", h.vstr("") },
        .{ "params", h.jo(&.{.{ "id", h.vstr("item01") }}) },
        .{ "query", h.omap() },
        .{ "headers", h.jo(&.{.{ "content-type", h.vstr("application/json") }}) },
        .{ "method", h.vstr("GET") },
        .{ "step", h.vstr("start") },
    }));
    ctx.result = sdk.SdkResult.make(h.omap());

    const fetchdef = utility.make_fetch_def(ctx) catch unreachable;
    try testing.expect(h.veq(h.getp(fetchdef, "method"), h.vstr("GET")));
    const url = h.get_str(fetchdef, "url") orelse "";
    try testing.expect(std.mem.indexOf(u8, url, "/api/items/item01") != null);
    try testing.expect(h.veq(h.getp(h.getp(fetchdef, "headers"), "content-type"), h.vstr("application/json")));
    try testing.expect(h.is_noval(h.getp(fetchdef, "body")));
}

test "primary make_fetch_def with body" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.spec = sdk.Spec.make(h.jo(&.{
        .{ "base", h.vstr("http://localhost:8080") },
        .{ "prefix", h.vstr("") },
        .{ "path", h.vstr("items") },
        .{ "suffix", h.vstr("") },
        .{ "params", h.omap() },
        .{ "query", h.omap() },
        .{ "headers", h.omap() },
        .{ "method", h.vstr("POST") },
        .{ "step", h.vstr("start") },
        .{ "body", h.jo(&.{.{ "name", h.vstr("test") }}) },
    }));
    ctx.result = sdk.SdkResult.make(h.omap());

    const fetchdef = utility.make_fetch_def(ctx) catch unreachable;
    try testing.expect(h.veq(h.getp(fetchdef, "method"), h.vstr("POST")));
    const body = h.get_str(fetchdef, "body") orelse "";
    try testing.expect(std.mem.indexOf(u8, body, "\"name\"") != null);
}

test "primary make_fetch_def number digits" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.spec = sdk.Spec.make(h.jo(&.{
        .{ "base", h.vstr("http://localhost:8080") },
        .{ "prefix", h.vstr("") },
        .{ "path", h.vstr("items") },
        .{ "suffix", h.vstr("") },
        .{ "params", h.omap() },
        .{ "query", h.omap() },
        .{ "headers", h.omap() },
        .{ "method", h.vstr("POST") },
        .{ "step", h.vstr("start") },
        .{ "body", h.jo(&.{.{ "n", h.ja(&.{
            h.vfloat(1234567.89),
            h.vfloat(0.1234567890123456),
            h.vnum(9007199254740993),
        }) }}) },
    }));
    ctx.result = sdk.SdkResult.make(h.omap());

    const fetchdef = utility.make_fetch_def(ctx) catch unreachable;
    try testing.expectEqualStrings(
        "{\"n\":[1234567.89,0.1234567890123456,9007199254740993]}",
        h.get_str(fetchdef, "body") orelse "",
    );
}

test "primary make_result basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.spec = sdk.Spec.make(h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "step", h.vstr("start") } }));
    ctx.result = sdk.SdkResult.make(h.jo(&.{
        .{ "ok", h.vbool(true) },
        .{ "status", h.vnum(200) },
        .{ "statusText", h.vstr("OK") },
        .{ "headers", h.omap() },
        .{ "resdata", h.jo(&.{ .{ "id", h.vstr("item01") }, .{ "name", h.vstr("Test") } }) },
    }));
    const result = utility.make_result(ctx) catch unreachable;
    try testing.expect(result.status == 200);
}

test "primary make_result no spec" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.spec = null;
    ctx.result = sdk.SdkResult.make(h.jo(&.{ .{ "ok", h.vbool(true) }, .{ "status", h.vnum(200) } }));
    try testing.expectError(error.Sdk, utility.make_result(ctx));
}

test "primary make_result no result" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.spec = sdk.Spec.make(h.jo(&.{.{ "step", h.vstr("start") }}));
    ctx.result = null;
    try testing.expectError(error.Sdk, utility.make_result(ctx));
}

test "primary make_point basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestCtx(client, utility);
    const point = h.jo(&.{
        .{ "parts", h.ja(&.{ h.vstr("items"), h.vstr("{id}") }) },
        .{ "args", h.jo(&.{.{ "params", h.olist() }}) },
        .{ "params", h.olist() },
        .{ "alias", h.omap() },
        .{ "select", h.omap() },
        .{ "active", h.vbool(true) },
        .{ "transform", h.omap() },
    });
    ctx.op = sdk.Operation.make(h.jo(&.{
        .{ "entity", h.vstr("x") },
        .{ "name", h.vstr("load") },
        .{ "points", h.ja(&.{point}) },
    }));
    _ = utility.make_point(ctx) catch unreachable;
    try testing.expect(!h.is_noval(ctx.point));
}

test "primary prepare_path basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.point = h.jo(&.{
        .{ "parts", h.ja(&.{ h.vstr("api"), h.vstr("planet"), h.vstr("{id}") }) },
        .{ "args", h.jo(&.{.{ "params", h.olist() }}) },
    });
    try testing.expect(std.mem.eql(u8, util.prepare_path_util(ctx), "api/planet/{id}"));
}

test "primary prepare_path single" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestFullCtx(client, utility);
    ctx.point = h.jo(&.{
        .{ "parts", h.ja(&.{h.vstr("items")}) },
        .{ "args", h.jo(&.{.{ "params", h.olist() }}) },
    });
    try testing.expect(std.mem.eql(u8, util.prepare_path_util(ctx), "items"));
}

test "primary feature_hook basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = makeTestCtx(client, utility);

    var hooked = false;
    var inited = false;
    client.features.clearRetainingCapacity();
    client.features.append(h.A(), ProbeFeature.make("probe", true, &hooked, &inited)) catch unreachable;

    utility.feature_hook(ctx, "TestHook");
    try testing.expect(hooked);
}

// A context built by hand reads its own options, not its client's table.
fn featureCtx(client: *sdk.SDK, utility: *sdk.Utility, feature: Value) *sdk.Context {
    return utility.make_context(sdk.CtxSpec{
        .opname = "load",
        .client = client,
        .utility = utility,
        .options = fh.at_path(h.jo(&.{.{ "feature", feature }})),
    }, null);
}

test "primary feature_init basic" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = featureCtx(client, utility, h.jo(&.{.{ "initfeat", h.jo(&.{.{ "active", h.vbool(true) }}) }}));

    var hooked = false;
    var inited = false;
    const feat = ProbeFeature.make("initfeat", true, &hooked, &inited);
    utility.feature_init(ctx, feat);
    try testing.expect(inited);
}

test "primary feature_init inactive" {
    const client = baseClient();
    const utility = client.get_utility();
    const ctx = featureCtx(client, utility, h.jo(&.{.{ "nofeat", h.jo(&.{.{ "active", h.vbool(false) }}) }}));

    var hooked = false;
    var inited = false;
    const feat = ProbeFeature.make("nofeat", false, &hooked, &inited);
    utility.feature_init(ctx, feat);
    try testing.expect(!inited);
}

test "primary fetcher live" {
    const rec = FetchRec.new();
    const client = fh.live_client(h.jo(&.{.{ "system", h.jo(&.{.{ "fetch", rec.fn_val() }}) }}));
    const utility = client.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{ .opname = "load", .client = client, .utility = utility }, client.get_root_ctx());
    const fetchdef = h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "headers", h.omap() } });
    _ = utility.fetch(ctx, "http://example.com/test", fetchdef) catch unreachable;
    try testing.expect(rec.calls.items.len == 1);
    const url = h.get_elem(rec.calls.items[0], h.vnum(0), vnull());
    try testing.expect(h.veq(url, h.vstr("http://example.com/test")));
}

test "primary fetcher blocked test mode" {
    const rec = FetchRec.new();
    const client = fh.live_client(h.jo(&.{.{ "system", h.jo(&.{.{ "fetch", rec.fn_val() }}) }}));
    client.mode = "test";
    const utility = client.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{ .opname = "load", .client = client, .utility = utility }, client.get_root_ctx());
    const fetchdef = h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "headers", h.omap() } });
    try testing.expectError(error.Sdk, utility.fetch(ctx, "http://example.com/test", fetchdef));
    try testing.expect(std.ascii.indexOfIgnoreCase(ctx.pending_err.?.msg, "blocked") != null);
}

// Nothing listens on port 9; this target has no transport of its own, so a
// request the guard let through fails as fetch_transport. The environment
// std captured at startup is swapped for one that sets the flag.
test "primary fetcher getonly guard" {
    const threaded = std.Io.Threaded.global_single_threaded;
    const saved = threaded.environ.process_environ;
    if (@TypeOf(saved.block) != std.process.Environ.PosixBlock) return error.SkipZigTest;
    const flagged = [_:null]?[*:0]const u8{"VOXGIG_GETONLY_GUARD=TRUE"};
    threaded.environ.process_environ = .{ .block = .{ .slice = &flagged } };
    defer threaded.environ.process_environ = saved;

    const client = fh.live_client(h.jo(&.{.{ "base", h.vstr("http://127.0.0.1:9") }}));
    const utility = client.get_utility();
    const ctx = utility.make_context(sdk.CtxSpec{ .opname = "create", .client = client, .utility = utility }, client.get_root_ctx());
    const url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01";

    const post = h.jo(&.{ .{ "method", h.vstr("POST") }, .{ "headers", h.omap() } });
    try testing.expectError(error.Sdk, utility.fetch(ctx, url, post));
    const refused = ctx.pending_err.?;
    try testing.expectEqualStrings("fetch_getonly_block", refused.code);
    try testing.expect(std.mem.indexOf(u8, refused.msg, "[GET-ONLY GUARD] blocked POST /planet/p1") != null);
    try testing.expect(std.mem.indexOf(u8, refused.msg, "GUARDKEY01") == null);

    const get = h.jo(&.{ .{ "method", h.vstr("GET") }, .{ "headers", h.omap() } });
    try testing.expectError(error.Sdk, utility.fetch(ctx, url, get));
    try testing.expectEqualStrings("fetch_transport", ctx.pending_err.?.code);
}

test "primary new sdk smoke" {
    // A client with no options is refused where the model requires one, where
    // the base URL is templated with no default, or where the API requires a
    // credential.
    switch (sdk.new()) {
        .ok => |client| try testing.expect(std.mem.eql(u8, client.mode, "live")),
        .err => |e| try testing.expect(std.mem.eql(u8, "option_required", e.code) or
            std.mem.eql(u8, "server_var_required", e.code) or
            std.mem.eql(u8, "auth_required", e.code)),
    }
}

// ---------------------------------------------------------------------------
// THE SHARED CORPUS.
//
// Everything above asserts against inputs written here; this drives
// .sdk/test/test.json -> "primary" through the same utilities, so the cases
// cannot drift from the reference implementation. That is what moves zig from
// the MIRRORED parity tier to FULL: a mirrored suite cannot notice a corpus
// case that changed, or one that was added.
//
// The ENGINE is vendored @voxgig/omni, driven through test/omniresolver.zig
// (its header carries the adapter decisions). A subject here receives omni's
// own argument list - the contextified `ctx`, the entry's `args`, or its `in`
// - builds the typed SDK context at the call site, and publishes the
// observable ctx state back through `po` so a `match: {ctx: ...}` assertion
// has something to read.
// ---------------------------------------------------------------------------

const omni = @import("omni");
const omnirun = @import("omniresolver.zig");
const vs = @import("voxgig-struct");

const StdJson = std.json.Value;

/// A LIVE context from a corpus map: the utilities read and MUTATE spec,
/// result and response through their types, so a bare value leaves them
/// nothing to work on and every match reads null.
fn corpusCtx(alloc: std.mem.Allocator, ctxstd: StdJson) !*sdk.Context {
    return corpusCtxOpts(alloc, ctxstd, sdk.Value{ .null = {} });
}

/// As corpusCtx, with SDK options — make_spec and prepare_auth read their
/// defaults off the CLIENT (client.options()), as the ts reference does
/// via client.options(), so a section's DEF.setup cannot reach them through
/// ctx.options.
fn corpusCtxOpts(alloc: std.mem.Allocator, ctxstd: StdJson, sdkopts: sdk.Value) !*sdk.Context {
    const client = sdk.test_sdk(sdk.Value{ .null = {} }, sdkopts);
    const utility = client.get_utility();

    // Only when the corpus names one. Defaulting to "load" made the SDK report
    // the wrong operation in the error messages the corpus matches on — it
    // expects "unknown operation" where no op is named.
    const opname: ?[]const u8 = blk: {
        if (ctxstd == .object) {
            if (ctxstd.object.get("opname")) |o| {
                if (o == .string) break :blk o.string;
            }
        }
        break :blk null;
    };

    const ctx = utility.make_context(sdk.CtxSpec{
        .opname = opname,
        .client = client,
        .utility = utility,
    }, client.get_root_ctx());

    if (ctxstd != .object) return ctx;

    if (ctxstd.object.get("spec")) |v| {
        ctx.spec = sdk.Spec.make(try vs.fromStdJson(alloc, v));
    }
    if (ctxstd.object.get("result")) |v| {
        const r = sdk.SdkResult.make(try vs.fromStdJson(alloc, v));
        // SdkResult.make does not carry `err` across, so a corpus result that
        // declares one arrives empty and make_error reports "unknown error".
        if (v == .object) {
            if (v.object.get("err")) |ev| {
                if (ev == .object) {
                    if (ev.object.get("message")) |m| {
                        if (m == .string and 0 < m.string.len) {
                            r.err = sdk.ProjectNameError.make("", m.string);
                        }
                    }
                }
            }
        }
        ctx.result = r;
    }
    if (ctxstd.object.get("response")) |v| {
        const rs = sdk.Response.make(try vs.fromStdJson(alloc, v));
        // result_body_util requires response.json to be CALLABLE; the corpus
        // supplies a plain `body`, so wrap it, as every other port's driver
        // does. Without it every ctx.result.body match reads empty.
        if (!h.is_noval(rs.body)) rs.json = h.json_thunk(rs.body);
        // Header names arrive from the wire in any case and the contract is
        // lowercase; result_headers_util copies them verbatim, so the corpus's
        // mixed-case fixture never matches unless the driver normalises.
        if (v == .object) {
            if (v.object.get("headers")) |hv| {
                if (hv == .object) {
                    const low = h.omap();
                    var it = hv.object.iterator();
                    while (it.next()) |kv| {
                        const lk = try std.ascii.allocLowerString(alloc, kv.key_ptr.*);
                        h.setp(low, lk, try vs.fromStdJson(alloc, kv.value_ptr.*));
                    }
                    rs.headers = low;
                }
            }
        }
        ctx.response = rs;
    }
    if (ctxstd.object.get("point")) |v| {
        ctx.point = try vs.fromStdJson(alloc, v);
    }
    if (ctxstd.object.get("reqdata")) |v| {
        ctx.reqdata = try vs.fromStdJson(alloc, v);
    }
    if (ctxstd.object.get("reqmatch")) |v| {
        ctx.reqmatch = try vs.fromStdJson(alloc, v);
    }
    // A context starts with no step output; a case may set some, such as the auth step's mark.
    if (ctxstd.object.get("out")) |v| {
        if (v == .object) {
            var it = v.object.iterator();
            while (it.next()) |kv| {
                ctx.out_set(kv.key_ptr.*, .{ .val = try vs.fromStdJson(alloc, kv.value_ptr.*) });
            }
        }
    }
    return ctx;
}

/// Publish a neutral-named view of the mutated ctx, for `match: ctx.*`.
fn publishCtx(alloc: std.mem.Allocator, ctx: *sdk.Context) !StdJson {
    var out: std.json.ObjectMap = .empty;
    if (ctx.spec) |sp| try out.put(alloc, "spec", try vs.toStdJson(alloc, sp.to_value()));
    if (ctx.result) |rt| try out.put(alloc, "result", try vs.toStdJson(alloc, rt.to_value()));
    if (ctx.response) |rs| {
        // makeRequest asserts `ctx.response: __EXISTS__`, so the response has
        // to appear here at all; publish a neutral view of it while we are at
        // it, since the corpus is camelCase and this port stores status_text.
        var r: std.json.ObjectMap = .empty;
        try r.put(alloc, "status", StdJson{ .integer = @intCast(rs.status) });
        try r.put(alloc, "statusText", StdJson{ .string = rs.status_text });
        try r.put(alloc, "headers", try vs.toStdJson(alloc, rs.headers));
        try r.put(alloc, "body", try vs.toStdJson(alloc, rs.body));
        try out.put(alloc, "response", StdJson{ .object = r });
    }
    return StdJson{ .object = out };
}

/// A section's DEF.setup.a block, as SDK options at the paths this SDK takes
/// them. Read straight off the loaded spec, BEFORE omni's null normalisation —
/// a DEF block is configuration, not a test entry.
fn setupOpts(r: *const omnirun.Runner, name: []const u8) !sdk.Value {
    // The SDK's own arena, not the testing allocator: these values outlive the
    // call and are owned by the SDK for the run, so allocating them from the
    // test allocator reports a leak at teardown.
    const a = h.A();
    const setup = omni.jget(omni.jget(omni.jget(r.spec(), name), "DEF"), "setup");
    const aa = omni.jget(setup, "a") orelse return sdk.Value{ .null = {} };
    return try vs.fromStdJson(a, aa);
}

/// A runner over the primary section, its options as this SDK takes them.
fn primaryRunner() !omnirun.Runner {
    var run = try omnirun.makeRunner(testing.allocator, "primary");
    errdefer run.deinit();
    try translatedCorpus(&run);
    return run;
}

// What a case that gives no option expects: this SDK's own defaults, which
// its project may set.
fn ownDefaults(out: Value, spec: Value) Value {
    const own = h.omap();
    var it = out.object.iterator();
    while (it.next()) |kv| {
        const given = h.getp(spec, kv.key_ptr.*);
        h.setp(own, kv.key_ptr.*, if (kv.value_ptr.* == .object) ownDefaults(kv.value_ptr.*, given) else given);
    }
    return own;
}

// The corpus names options by id or by a path they were set at, some in an
// earlier form: each case's options in today's, at this SDK's paths, with
// what make_options returns, and an error naming an option by a former name.
fn translatedCorpus(run: *omnirun.Runner) !void {
    const a = run.alloc;
    if (run.pack.spec != .object) return;
    var sections = run.pack.spec.object.iterator();
    while (sections.next()) |section| {
        const node = section.value_ptr;
        if (jptr(jptr(node, "DEF"), "setup")) |setup| {
            if (setup.* == .object) {
                var it = setup.*.object.iterator();
                while (it.next()) |kv| kv.value_ptr.* = try translatedJson(a, kv.value_ptr.*);
            }
        }
        if (node.* != .object) continue;
        var groups = node.*.object.iterator();
        while (groups.next()) |group| {
            const set = jptr(group.value_ptr, "set") orelse continue;
            if (set.* != .array) continue;
            for (set.*.array.items) |*kase| {
                for ([_][]const []const u8{ &.{"ctx"}, &.{"in"}, &.{ "in", "config" } }) |keys| {
                    var holder: ?*StdJson = kase;
                    for (keys) |key| holder = jptr(holder, key);
                    const opts = jptr(holder, "options") orelse continue;
                    if (opts.* == .object) opts.* = try translatedJson(a, opts.*);
                }
                if (std.mem.eql(u8, section.key_ptr.*, "makeOptions")) {
                    if (jptr(jptr(kase, "match"), "out")) |out| {
                        if (out.* == .object) out.* = try translatedJson(a, out.*);
                        const vin = jptr(kase, "in");
                        const given = for ([_]?*StdJson{ jptr(vin, "options"), jptr(jptr(vin, "config"), "options") }) |opts| {
                            if (opts) |o| if (o.* == .object and 0 < o.*.object.count()) break true;
                        } else false;
                        if (!given and out.* == .object) {
                            out.* = try vs.toStdJson(a, ownDefaults(try vs.fromStdJson(h.A(), out.*), sdk.schema.shared_optspec()));
                        }
                    }
                }
                if (jptr(kase, "err")) |err| {
                    if (err.* == .string) err.* = StdJson{ .string = fh.renamed_text(err.*.string) };
                }
            }
        }
    }
}

fn jptr(node: ?*StdJson, key: []const u8) ?*StdJson {
    const n = node orelse return null;
    if (n.* != .object) return null;
    return n.*.object.getPtr(key);
}

fn translatedJson(a: std.mem.Allocator, j: StdJson) !StdJson {
    return try vs.toStdJson(a, fh.translated(try vs.fromStdJson(h.A(), j)));
}

/// One positional argument of the entry, as omni resolved it: the
/// contextified `ctx`, an element of `args`, or `in`. Absent reads as null,
/// which is what every one of these subjects did with a missing field.
fn entryarg(args: []const StdJson, index: usize) StdJson {
    if (index < args.len) return args[index];
    return StdJson{ .null = {} };
}

var setup_spec: sdk.Value = .{ .null = {} };
var setup_auth: sdk.Value = .{ .null = {} };

// The shared primary corpus is the same fixture set in every SDK, so these
// are real numbers rather than token ones. A legitimate drop below them is a
// corpus change worth reading.
const CASES_FLOOR = 60;
const SECTIONS_FLOOR = 20;

test "primary corpus: the shared cases drive this SDK's utilities" {
    var run = try primaryRunner();
    defer run.deinit();

    setup_spec = try setupOpts(&run, "makeSpec");

    const S = struct {
        fn ctxOf(a: std.mem.Allocator, args: []const StdJson) anyerror!*sdk.Context {
            return corpusCtx(a, entryarg(args, 0));
        }

        /// Record the SDK's own message before letting the error propagate.
        fn sdkfail(ctx: *sdk.Context, em: *?[]const u8, e: anyerror) anyerror {
            if (ctx.pending_err) |pe| em.* = pe.msg;
            return e;
        }

        fn done(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try ctxOf(a, args);
            const v = util.done_util(ctx) catch |er| return sdkfail(ctx, em, er);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn makeContext(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try corpusCtx(a, entryarg(args, 0));
            po.* = try publishCtx(a, ctx);
            var out: std.json.ObjectMap = .empty;
            var op: std.json.ObjectMap = .empty;
            try op.put(a, "entity", StdJson{ .string = ctx.op.entity });
            try op.put(a, "name", StdJson{ .string = ctx.op.name });
            try op.put(a, "input", StdJson{ .string = ctx.op.input });
            try op.put(a, "points", try vs.toStdJson(a, ctx.op.points));
            try out.put(a, "op", StdJson{ .object = op });
            return StdJson{ .object = out };
        }

        fn makeError(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try corpusCtx(a, entryarg(args, 0));

            // make_error_util takes no error argument — it reads one off the
            // ctx (pending_err, else result.err). The corpus passes it as
            // args[1], so put it where the utility will find it, or every case
            // reports "unknown error".
            const errarg = entryarg(args, 1);
            if (errarg == .object) {
                if (errarg.object.get("message")) |m| {
                    if (m == .string and 0 < m.string.len) {
                        const r: *sdk.SdkResult = ctx.result orelse blk: {
                            const rr = sdk.SdkResult.make(h.omap());
                            ctx.result = rr;
                            break :blk rr;
                        };
                        r.err = sdk.ProjectNameError.make("", m.string);
                    }
                }
            }

            po.* = try publishCtx(a, ctx);
            const v = util.make_error_util(ctx) catch |er| return sdkfail(ctx, em, er);
            return try vs.toStdJson(a, v);
        }

        fn makeOptions(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            // `in` is {config, options}, not a ctx — the utility reads them off
            // the context, so split them out rather than passing the wrapper.
            const inv = entryarg(args, 0);
            const ctx = try corpusCtx(a, StdJson{ .null = {} });
            ctx.options = h.omap();
            if (inv == .object) {
                if (inv.object.get("config")) |c| {
                    ctx.config = try vs.fromStdJson(a, c);
                }
                if (inv.object.get("options")) |o| {
                    if (o == .object) ctx.options = try vs.fromStdJson(a, o);
                }
            }
            // Test mode, so a case may leave out an option this SDK requires.
            fh.place(ctx.options, fh.path_of("test.active"), h.vbool(true), false);
            const v = util.make_options_util(ctx) catch |er| return sdkfail(ctx, em, er);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn makeRequest(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try ctxOf(a, args);
            _ = util.make_request_util(ctx) catch |er| return sdkfail(ctx, em, er);
            po.* = try publishCtx(a, ctx);
            return StdJson{ .null = {} };
        }

        fn makeResponse(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try ctxOf(a, args);
            _ = util.make_response_util(ctx) catch |er| return sdkfail(ctx, em, er);
            po.* = try publishCtx(a, ctx);
            return StdJson{ .null = {} };
        }

        fn makeSpec(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try corpusCtxOpts(a, entryarg(args, 0), setup_spec);
            const sp = util.make_spec_util(ctx) catch |er| return sdkfail(ctx, em, er);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, sp.to_value());
        }

        fn url(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try ctxOf(a, args);
            const u = util.make_url_util(ctx) catch |er| return sdkfail(ctx, em, er);
            po.* = try publishCtx(a, ctx);
            return StdJson{ .string = u };
        }

        fn operator(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = po;
            _ = em;
            const op = sdk.Operation.make(try vs.fromStdJson(a, entryarg(args, 0)));
            var out: std.json.ObjectMap = .empty;
            try out.put(a, "entity", StdJson{ .string = op.entity });
            try out.put(a, "input", StdJson{ .string = op.input });
            try out.put(a, "name", StdJson{ .string = op.name });
            try out.put(a, "points", try vs.toStdJson(a, op.points));
            return StdJson{ .object = out };
        }

        fn param(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try corpusCtx(a, entryarg(args, 0));
            // The corpus names the parameter; param takes its record.
            const named = try vs.fromStdJson(a, entryarg(args, 1));
            const pd: sdk.ParamDef = switch (named) {
                .string => |s| .{ .name = s },
                else => sdk.ParamDef.from_value(named),
            };
            const v = util.param_util(ctx, pd);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn body(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            const ctx = try ctxOf(a, args);
            const v = util.prepare_body_util(ctx) catch |e| return sdkfail(ctx, em, e);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn headers(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const v = util.prepare_headers_util(ctx);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn method(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const m = util.prepare_method_util(ctx);
            po.* = try publishCtx(a, ctx);
            if (m.len == 0) return StdJson{ .null = {} };
            return StdJson{ .string = m };
        }

        fn params(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const v = util.prepare_params_util(ctx);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn path(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const v = util.prepare_path_util(ctx);
            po.* = try publishCtx(a, ctx);
            return StdJson{ .string = v };
        }

        fn query(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const v = util.prepare_query_util(ctx);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn rbasic(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const r = util.result_basic_util(ctx);
            po.* = try publishCtx(a, ctx);
            if (r) |rr| return try vs.toStdJson(a, rr.to_value());
            return StdJson{ .null = {} };
        }

        fn rbody(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const r = util.result_body_util(ctx);
            po.* = try publishCtx(a, ctx);
            if (r) |rr| return try vs.toStdJson(a, rr.to_value());
            return StdJson{ .null = {} };
        }

        fn rheaders(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const r = util.result_headers_util(ctx);
            po.* = try publishCtx(a, ctx);
            if (r) |rr| return try vs.toStdJson(a, rr.to_value());
            return StdJson{ .null = {} };
        }

        fn treq(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const v = util.transform_request_util(ctx);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        // corpusCtx carries no data, match, options, config or entity, so the
        // op is resolved here as Context resolves it; a refusal is read as its code.
        fn point(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const m = entryarg(args, 0);
            if (m == .object) {
                if (m.object.get("data")) |v| ctx.data = try vs.fromStdJson(a, v);
                if (m.object.get("match")) |v| ctx.mtch = try vs.fromStdJson(a, v);
                if (m.object.get("options")) |v| {
                    // A context given options of its own reads them, not its client's table.
                    ctx.options = try vs.fromStdJson(a, v);
                    ctx.optable = null;
                }
                if (m.object.get("config")) |v| ctx.config = try vs.fromStdJson(a, v);
            }
            const map = try vs.fromStdJson(a, m);
            const entname = h.get_str(h.getp(map, "entity"), "name") orelse "";
            const opname = h.get_str(map, "opname") orelse "";
            const input = if (std.mem.eql(u8, opname, "update") or std.mem.eql(u8, opname, "create") or
                std.mem.eql(u8, opname, "patch")) "data" else "match";
            const opcfg = h.getp(h.getp(h.getp(h.getp(ctx.config, "entity"), entname), "op"), opname);
            ctx.op = sdk.Operation.make(h.jo(&.{
                .{ "entity", h.vstr(entname) },
                .{ "name", h.vstr(opname) },
                .{ "input", h.vstr(input) },
                .{ "points", h.getp(opcfg, "points") },
            }));
            const v = util.make_point_util(ctx) catch |er| {
                if (ctx.pending_err) |pe| return try vs.toStdJson(a, h.jo(&.{.{ "code", h.vstr(pe.code) }}));
                return er;
            };
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }

        fn tres(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
            _ = em;
            const ctx = try ctxOf(a, args);
            const v = util.transform_response_util(ctx);
            po.* = try publishCtx(a, ctx);
            return try vs.toStdJson(a, v);
        }
    };

    // Every section the corpus carries, looked up in `primary` and driven.
    try run.runsetctx(run.group("done", "basic"), .{ .name = "done" }, S.done);
    try run.runsetctx(run.group("makeContext", "basic"), .{ .name = "makeContext" }, S.makeContext);
    try run.runsetctx(run.group("makeError", "basic"), .{ .name = "makeError" }, S.makeError);
    try run.runsetctx(run.group("makeOptions", "basic"), .{ .name = "makeOptions" }, S.makeOptions);
    try run.runsetctx(run.group("makeRequest", "basic"), .{ .name = "makeRequest" }, S.makeRequest);
    try run.runsetctx(run.group("makeResponse", "basic"), .{ .name = "makeResponse" }, S.makeResponse);
    try run.runsetctx(run.group("makeSpec", "basic"), .{ .name = "makeSpec" }, S.makeSpec);
    try run.runsetctx(run.group("makeUrl", "basic"), .{ .name = "makeUrl" }, S.url);
    try run.runsetctx(run.group("makePoint", "basic"), .{ .name = "makePoint" }, S.point);
    try run.runsetctx(run.group("operator", "basic"), .{ .name = "operator" }, S.operator);
    try run.runsetctx(run.group("param", "basic"), .{ .name = "param" }, S.param);
    try run.runsetctx(run.group("prepareBody", "basic"), .{ .name = "prepareBody" }, S.body);
    try run.runsetctx(run.group("prepareHeaders", "basic"), .{ .name = "prepareHeaders" }, S.headers);
    try run.runsetctx(run.group("prepareMethod", "basic"), .{ .name = "prepareMethod" }, S.method);
    try run.runsetctx(run.group("prepareParams", "basic"), .{ .name = "prepareParams" }, S.params);
    try run.runsetctx(run.group("preparePath", "basic"), .{ .name = "preparePath" }, S.path);
    try run.runsetctx(run.group("prepareQuery", "basic"), .{ .name = "prepareQuery" }, S.query);
    try run.runsetctx(run.group("resultBasic", "basic"), .{ .name = "resultBasic" }, S.rbasic);
    try run.runsetctx(run.group("resultBody", "basic"), .{ .name = "resultBody" }, S.rbody);
    try run.runsetctx(run.group("resultHeaders", "basic"), .{ .name = "resultHeaders" }, S.rheaders);
    try run.runsetctx(run.group("transformRequest", "basic"), .{ .name = "transformRequest" }, S.treq);
    try run.runsetctx(run.group("transformResponse", "basic"), .{ .name = "transformResponse" }, S.tres);

    // The count is the guard: every section above compared its SUBJECT
    // INVOCATIONS against the entries its group declares (omniresolver
    // decision 6), and the census holds the whole file to a floor. A
    // primary section that stopped driving the SDK, or a driver list that
    // lost a line, shows up here as a number rather than as silence.
    std.debug.print(
        "\n  primary corpus: {d} cases across {d} sections\n",
        .{ omnirun.CASES, omnirun.GROUPS },
    );

    if (omnirun.CASES < CASES_FLOOR or omnirun.GROUPS < SECTIONS_FLOOR) {
        std.debug.print(
            "  EXPECTED at least {d} cases across {d} sections\n",
            .{ CASES_FLOOR, SECTIONS_FLOOR },
        );
        return error.CorpusUnderRun;
    }
}

// Where this SDK's prepare_auth puts the credential, probed once over empty
// headers and query. `pair` is the `<scheme>=` lead-in of a cookie
// credential, which rides the header bag under "cookie". A `scheme` given is
// the one the section's own client was pinned to.
const AuthCred = struct { query: bool, name: []const u8, pair: []const u8, basic: bool = false };

fn basicPair(user: []const u8) []const u8 {
    const text = std.mem.concat(h.A(), u8, &.{ user, ":" }) catch unreachable;
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch unreachable;
    return enc.encode(buf, text);
}

fn authCredential(scheme: Value) ?AuthCred {
    const auth = h.jo(&.{.{ "prefix", h.vstr("") }});
    if (scheme == .string) h.setp(auth, "scheme", scheme);
    const client = sdk.test_sdk(vnull(), fh.at_path(fh.bound(h.jo(&.{.{ "auth", auth }}), "PROBE", null)));
    const ctx = makeTestCtx(client, client.get_utility());
    const spec = sdk.Spec.make(h.jo(&.{
        .{ "headers", h.omap() },
        .{ "query", h.omap() },
        .{ "step", h.vstr("s") },
    }));
    ctx.spec = spec;
    _ = util.prepare_auth_util(ctx) catch return null;
    for ([_]bool{ false, true }) |query| {
        const bag = if (query) spec.query else spec.headers;
        if (bag != .object) continue;
        var it = bag.object.iterator();
        const kv = it.next() orelse continue;
        const name = kv.key_ptr.*;
        const value = kv.value_ptr.*;
        var pair: []const u8 = "";
        if (!query and std.mem.eql(u8, name, "cookie") and value == .string and
            std.mem.endsWith(u8, value.string, "=PROBE"))
        {
            pair = value.string[0 .. value.string.len - "PROBE".len];
        }
        // An HTTP Basic scheme sends the key as the user of an encoded pair.
        const basic = value == .string and std.mem.eql(u8, value.string, basicPair("PROBE"));
        return .{ .query = query, .name = name, .pair = pair, .basic = basic };
    }
    return null;
}

// The corpus states the credential as `headers.authorization`, a placeholder
// for wherever this SDK puts it. Only that entry moves, under the real name
// and into the real container, and a cookie credential's value becomes its
// pair: every other header and query parameter stays where it was.
fn authRetarget(a: std.mem.Allocator, node: StdJson, cred: AuthCred) !StdJson {
    switch (node) {
        .array => |items| {
            var out = std.json.Array.init(a);
            for (items.items) |item| try out.append(try authRetarget(a, item, cred));
            return StdJson{ .array = out };
        },
        .object => |entries| {
            var out: std.json.ObjectMap = .empty;
            var placed: ?StdJson = null;
            var it = entries.iterator();
            while (it.next()) |kv| {
                const key = kv.key_ptr.*;
                const val = kv.value_ptr.*;
                if (!std.mem.eql(u8, key, "headers") or val != .object) {
                    try out.put(a, key, try authRetarget(a, val, cred));
                    continue;
                }
                var bag: std.json.ObjectMap = .empty;
                var bit = val.object.iterator();
                while (bit.next()) |bkv| {
                    const bv = bkv.value_ptr.*;
                    if (!std.mem.eql(u8, bkv.key_ptr.*, "authorization")) {
                        try bag.put(a, bkv.key_ptr.*, bv);
                    } else if (bv == .string) {
                        const sent = if (cred.basic) basicPair(bv.string) else bv.string;
                        placed = StdJson{ .string = try std.mem.concat(a, u8, &.{ cred.pair, sent }) };
                    } else {
                        placed = bv;
                    }
                }
                try out.put(a, key, StdJson{ .object = bag });
            }
            if (placed) |value| {
                const dest = if (cred.query) "query" else "headers";
                if (out.getPtr(dest)) |slot| {
                    if (slot.* == .object) {
                        try slot.object.put(a, cred.name, value);
                        return StdJson{ .object = out };
                    }
                }
                var bag: std.json.ObjectMap = .empty;
                try bag.put(a, cred.name, value);
                try out.put(a, dest, StdJson{ .object = bag });
            }
            return StdJson{ .object = out };
        },
        else => return node,
    }
}

fn authSubject(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
    const ctx = try corpusCtxOpts(a, entryarg(args, 0), setup_auth);
    _ = util.prepare_auth_util(ctx) catch |er| {
        if (ctx.pending_err) |pe| em.* = pe.msg;
        return er;
    };
    po.* = try publishCtx(a, ctx);
    return StdJson{ .null = {} };
}

// prepare_auth reads its defaults off the CLIENT, so the section's own
// DEF.setup block configures it.
// Read from the config, never from a probe: a probe that finds no credential
// is the regression this section exists to catch.
test "primary corpus: prepareAuth, on this SDK's own credential" {
    if (h.getp(fh.at_home(h.getp(sdk.make_config(), "options")), "auth") != .object) {
        std.debug.print("\n  SKIP primary prepareAuth: this SDK's config declares no auth, so it places no credential\n", .{});
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var run = try primaryRunner();
    defer run.deinit();

    // The case sends its key as given: a scheme that encodes or signs it cannot.
    // fh keys options where the generator sets them, so the setup goes there and back.
    const setup = fh.at_home(try setupOpts(&run, "prepareAuth"));
    const pinned = fh.keyed_by(setup, fh.RAW) orelse {
        std.debug.print("\n  SKIP primary prepareAuth: {s}\n", .{if (null == fh.keyed(setup)) fh.UNKEYED else fh.UNRAW});
        return error.SkipZigTest;
    };
    setup_auth = fh.at_path(pinned);
    const cred = authCredential(sdk.option.walk(pinned, fh.id_home("auth.scheme"))) orelse {
        std.debug.print("\n  prepare_auth placed no credential in headers or query\n", .{});
        return error.NoCredentialPlaced;
    };
    const group = run.group("prepareAuth", "basic") orelse return error.SkipZigTest;

    const before = omnirun.CASES;
    try run.runsetctx(try authRetarget(arena.allocator(), group, cred), .{ .name = "prepareAuth" }, authSubject);
    std.debug.print("\n  primary prepareAuth: {d} case(s)\n", .{omnirun.CASES - before});
}

// ---------------------------------------------------------------------------
// THE CODEC SECTIONS. A section a project's corpus has not pulled yet is a
// skip, as is one for a codec this SDK was generated without.
// ---------------------------------------------------------------------------

// Cases a closed value union cannot state: the data and the match are a
// `Value`, which holds no source, so a source sits only beside the data, by
// field name. One passed under a field not declared binary is refused, as the
// sections' other cases check.
const INEXPRESSIBLE = [_][]const u8{
    "multipart: a source nested in other data is refused",
    "multipart: a source in the match is refused",
    "a source in a record",
};

fn hasCodec(name: []const u8) bool {
    for (sdk.codec.CODECS) |c| {
        if (std.mem.eql(u8, c, name)) return true;
    }
    return false;
}

fn expressible(a: std.mem.Allocator, group: StdJson) !StdJson {
    var out: std.json.ObjectMap = .empty;
    var it = group.object.iterator();
    while (it.next()) |kv| {
        if (!std.mem.eql(u8, kv.key_ptr.*, "set") or kv.value_ptr.* != .array) {
            try out.put(a, kv.key_ptr.*, kv.value_ptr.*);
            continue;
        }
        var kept = std.json.Array.init(a);
        for (kv.value_ptr.*.array.items) |entry| {
            const name: []const u8 = if (entry == .object)
                (if (entry.object.get("name")) |n| (if (n == .string) n.string else "") else "")
            else
                "";
            var drop = false;
            for (INEXPRESSIBLE) |x| {
                if (std.mem.eql(u8, x, name)) drop = true;
            }
            if (!drop) try kept.append(entry);
        }
        try out.put(a, "set", StdJson{ .array = kept });
    }
    return StdJson{ .object = out };
}

fn runCodec(section: []const u8, kind: []const u8, codec: ?[]const u8, subject: omnirun.CtxSubject) !void {
    var run = try primaryRunner();
    defer run.deinit();
    const group = run.group(section, kind) orelse {
        std.debug.print("\n  SKIP primary {s}.{s}: this project's test.json has no such section\n", .{ section, kind });
        return error.SkipZigTest;
    };
    if (codec) |c| {
        if (!hasCodec(c)) {
            std.debug.print("\n  SKIP primary {s}.{s}: this SDK was generated without a {s} codec\n", .{ section, kind, c });
            return error.SkipZigTest;
        }
    }
    const name = try std.fmt.allocPrint(h.A(), "{s}.{s}", .{ section, kind });
    try run.runsetctx(try expressible(h.A(), group), .{ .name = name }, subject);
    std.debug.print("\n  primary {s}: ran\n", .{name});
}

// `source$` and `bytes$` are latin1: one char per byte.
fn latin1Bytes(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var view = try std.unicode.Utf8View.init(text);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| try out.append(a, @intCast(cp & 0xff));
    return out.items;
}

fn bytesLatin1(a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (bytes) |b| {
        var buf: [4]u8 = undefined;
        const n = try std.unicode.utf8Encode(b, &buf);
        try out.appendSlice(a, buf[0..n]);
    }
    return out.items;
}

fn marker(node: StdJson, key: []const u8) ?[]const u8 {
    if (node != .object) return null;
    const v = node.object.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

// A `bytes$` marker as the string of bytes the pipeline carries.
fn sourcedBytes(a: std.mem.Allocator, node: StdJson) !StdJson {
    if (marker(node, "bytes$")) |m| return StdJson{ .string = try latin1Bytes(a, m) };
    return node;
}

fn markedSource(a: std.mem.Allocator, node: StdJson) !?sdk.BinarySource {
    const data = marker(node, "source$") orelse marker(node, "bytes$") orelse return null;
    const named = marker(node, "source$") != null;
    return sdk.BinarySource.bytes(try latin1Bytes(a, data), if (named) marker(node, "name") else null, if (named) marker(node, "type") else null);
}

fn withKey(a: std.mem.Allocator, node: StdJson, key: []const u8, val: StdJson) !StdJson {
    var out: std.json.ObjectMap = .empty;
    var it = node.object.iterator();
    while (it.next()) |kv| try out.put(a, kv.key_ptr.*, kv.value_ptr.*);
    try out.put(a, key, val);
    return StdJson{ .object = out };
}

fn fixedBoundary(_: *sdk.Context) []const u8 {
    return "BOUNDARY";
}

fn codecCtx(a: std.mem.Allocator, raw: StdJson) !*sdk.Context {
    const ctx = try corpusCtx(a, raw);
    ctx.ctrl = sdk.Control.make();
    if (raw == .object) {
        if (raw.object.get("options")) |o| {
            // A context given options of its own reads them, not its client's table.
            ctx.options = try vs.fromStdJson(a, o);
            ctx.optable = null;
        }
        if (raw.object.get("ctrl")) |c| {
            if (c == .object) {
                if (c.object.get("transfer")) |t| {
                    ctx.ctrl.transfer = sdk.Transfer.make(marker(t, "slot") orelse "", marker(t, "direction") orelse "");
                }
            }
        }
    }
    return ctx;
}

const Codec = struct {
    // The data's top-level sources move beside it, as a caller passes them.
    fn body(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
        _ = po;
        var raw = entryarg(args, 0);
        var sources: std.ArrayList(sdk.SourceEntry) = .empty;
        if (raw == .object) {
            if (raw.object.get("reqdata")) |rd| {
                if (rd == .object) {
                    var kept: std.json.ObjectMap = .empty;
                    var it = rd.object.iterator();
                    while (it.next()) |kv| {
                        const v = kv.value_ptr.*;
                        if (try markedSource(a, v)) |src| {
                            try sources.append(a, .{ .name = kv.key_ptr.*, .source = src });
                        } else if (v == .array and 0 < v.array.items.len and (try markedSource(a, v.array.items[0])) != null) {
                            for (v.array.items) |item| {
                                if (try markedSource(a, item)) |src| try sources.append(a, .{ .name = kv.key_ptr.*, .source = src });
                            }
                        } else {
                            try kept.put(a, kv.key_ptr.*, v);
                        }
                    }
                    raw = try withKey(a, raw, "reqdata", StdJson{ .object = kept });
                }
            }
        }
        const ctx = try codecCtx(a, raw);
        ctx.passed = sources.items;
        ctx.spec = sdk.Spec.make(h.jo(&.{.{ "headers", h.omap() }}));
        ctx.util().multipart_boundary = fixedBoundary;
        const v = util.prepare_body_util(ctx) catch |e| {
            if (ctx.pending_err) |pe| em.* = pe.msg;
            return e;
        };
        var out: std.json.ObjectMap = .empty;
        try out.put(a, "body", if (v == .string) StdJson{ .string = try bytesLatin1(a, v.string) } else try vs.toStdJson(a, v));
        if (h.get_str(ctx.spec.?.headers, "content-type")) |t| try out.put(a, "type", StdJson{ .string = t });
        return StdJson{ .object = out };
    }

    fn resbody(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
        var raw = entryarg(args, 0);
        if (raw == .object) {
            if (raw.object.get("response")) |r| {
                if (r == .object) {
                    if (r.object.get("body")) |b| raw = try withKey(a, raw, "response", try withKey(a, r, "body", try sourcedBytes(a, b)));
                }
            }
        }
        const ctx = try codecCtx(a, raw);
        const result = util.result_body_util(ctx) orelse return error.NoResult;
        if (result.err) |e| {
            em.* = e.msg;
            return error.Sdk;
        }
        var published = try publishCtx(a, ctx);
        if (ctx.ctrl.transfer) |t| {
            if (t.bytes) |b| {
                var tr: std.json.ObjectMap = .empty;
                try tr.put(a, "bytes", StdJson{ .string = try bytesLatin1(a, b) });
                var ctrl: std.json.ObjectMap = .empty;
                try ctrl.put(a, "transfer", StdJson{ .object = tr });
                published = try withKey(a, published, "ctrl", StdJson{ .object = ctrl });
            }
        }
        po.* = published;
        return StdJson{ .null = {} };
    }

    fn fetchdef(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
        _ = po;
        var raw = entryarg(args, 0);
        if (raw == .object) {
            if (raw.object.get("spec")) |s| {
                if (s == .object) {
                    if (s.object.get("body")) |b| raw = try withKey(a, raw, "spec", try withKey(a, s, "body", try sourcedBytes(a, b)));
                }
            }
        }
        const ctx = try codecCtx(a, raw);
        const fd = util.make_fetch_def_util(ctx) catch |e| {
            if (ctx.pending_err) |pe| em.* = pe.msg;
            return e;
        };
        const sent = h.getp(fd, "body");
        if (sent == .string) h.setp(fd, "body", h.vstr(try bytesLatin1(a, sent.string)));
        return try vs.toStdJson(a, fd);
    }

    fn clean(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
        _ = po;
        _ = em;
        var raw = entryarg(args, 0);
        var spec: StdJson = StdJson{ .null = {} };
        if (raw == .object) {
            if (raw.object.get("spec")) |s| {
                if (s == .object) {
                    spec = if (s.object.get("body")) |b| try withKey(a, s, "body", try sourcedBytes(a, b)) else s;
                    raw = try withKey(a, raw, "spec", spec);
                }
            }
        }
        const ctx = try codecCtx(a, raw);
        const arg = entryarg(args, 1);
        const val = if (arg == .string and std.mem.eql(u8, arg.string, "spec$")) spec else arg;
        return try vs.toStdJson(a, util.clean_util(ctx, try vs.fromStdJson(a, val)));
    }
};

test "primary corpus: prepareBody.form" {
    try runCodec("prepareBody", "form", "form", Codec.body);
}

test "primary corpus: prepareBody.multipart" {
    try runCodec("prepareBody", "multipart", "multipart", Codec.body);
}

test "primary corpus: prepareBody.raw" {
    try runCodec("prepareBody", "raw", null, Codec.body);
}

test "primary corpus: resultBody.raw" {
    try runCodec("resultBody", "raw", "raw", Codec.resbody);
}

test "primary corpus: makeFetchDef.encoded" {
    try runCodec("makeFetchDef", "encoded", null, Codec.fetchdef);
}

test "primary corpus: clean.binary" {
    try runCodec("clean", "binary", null, Codec.clean);
}

// The entity of a call, which holds a record as its own does.
const Held = struct {
    record: Value,

    fn getName(_: *anyopaque) []const u8 {
        return "file";
    }
    fn makeFn(p: *anyopaque) sdk.Entity {
        return .{ .ptr = p, .vtable = &vt };
    }
    fn copied(_: *anyopaque, _: ?Value) Value {
        @panic("clean reads the record without a copy or a hook");
    }
    fn heldData(p: *anyopaque) Value {
        const self: *Held = @ptrCast(@alignCast(p));
        return self.record;
    }
    const vt = sdk.Entity.VTable{ .get_name = getName, .make = makeFn, .data = copied, .matchv = copied, .held_data = heldData };
};

// The clean settings a case is written for, whatever this project sets.
fn cleaning(given: Value) Value {
    const keys = h.olist();
    for ([_][]const u8{ "key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie", "credential", "signature" }) |key| {
        keys.array.append(h.vstr(key)) catch unreachable;
    }
    const out = h.jo(&.{
        .{ "active", h.vbool(true) },
        .{ "hint", h.vnum(0) },
        .{ "keys", keys },
        .{ "mask", h.vstr("[redacted]") },
        .{ "min", h.vnum(4) },
    });
    if (given == .object) {
        var it = given.object.iterator();
        while (it.next()) |kv| h.setp(out, kv.key_ptr.*, kv.value_ptr.*);
    }
    return out;
}

// A call that holds what a case says it does: its client's clean settings, the
// places of its entity's links, the entity's data, and the answer.
fn cleanHeld(a: std.mem.Allocator, args: []const StdJson, po: *?StdJson, em: *?[]const u8) anyerror!StdJson {
    _ = po;
    _ = em;
    const raw = entryarg(args, 0);
    const held = try vs.fromStdJson(a, raw);
    const ctx = try corpusCtxOpts(a, raw, fh.at_path(h.jo(&.{.{ "clean", cleaning(h.getp(held, "clean")) }})));
    ctx.config = h.jo(&.{.{ "entity", h.jo(&.{.{ "file", h.jo(&.{.{ "links", h.getp(held, "links") }}) }}) }});
    var entity = Held{ .record = h.getp(held, "data") };
    ctx.entity = .{ .ptr = &entity, .vtable = &Held.vt };
    return try vs.toStdJson(a, util.clean_util(ctx, h.getp(held, "value")));
}

test "primary corpus: clean.text" {
    try runCodec("clean", "text", null, cleanHeld);
}

test "primary corpus: clean.link" {
    try runCodec("clean", "link", null, cleanHeld);
}
