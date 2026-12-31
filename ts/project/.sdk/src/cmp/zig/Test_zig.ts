
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Folder, File, Content, entityCollection, routeParams } from '@voxgig/sdkgen'

import { TestEntity } from './TestEntity_zig'
import { TestDirect } from './TestDirect_zig'
import { TestClean } from './TestClean_zig'
import { TestCodec } from './TestCodec_zig'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_zig'
import { zigAccessor } from './Language_zig'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const entity = each(entityCollection(model))
    .filter((e: any) => false !== e.active)

  Folder({ name: 'test' }, () => {
    File({ name: 'generated_test.' + target.ext }, () => {

      Content(`// Generated smoke tests (model-driven). Drive each entity through the
// offline test transport and assert a non-error result.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const Value = sdk.Value;

fn vnull() Value {
    return Value{ .null = {} };
}

test "sdk_constructs_in_test_mode" {
    const testsdk = sdk.testSdk();
    try std.testing.expect(std.mem.eql(u8, testsdk.mode, "test"));
}
`)

      each(entity, (ent: ModelEntity) => {
        TestEntity({ target, entity: ent })
        TestDirect({ target, entity: ent })
      })

      // Validate the documented zig quick-start examples run.
      ReadmeExamplesTest({ target })

      SharedConfigTest({ entity })
      OwnDataTest({ entity })
      RingTest({ entity })
    })

    // The canary sweep, its own file: build.zig names every test file, and
    // the generator's compile lane runs this one alone as `test-clean`.
    TestClean({ target })

    TestCodec({ target })
  })
})


// The suites run as several test artifacts, each a process, so no test runs
// after them all: this one loads through a route whose path parameter the
// mock selects, then compares.
function SharedConfigTest({ entity }: { entity: any[] }) {
  const found = entity.find((e: any) => 0 < routeParams(e.op?.load).length)
  const load = null == found ? '' : '    _ = testsdk.' + zigAccessor(found.name) + '(vnull()).load(h.jo(&.{' +
    routeParams(found.op.load).map((p) => '.{ ' + JSON.stringify(p.name) + ', ' +
      ('number' === typeof p.value ? 'h.vnum(' + p.value + ')' : 'h.vstr(' + JSON.stringify(p.value) + ')') +
      ' }').join(', ') + '}), vnull());\n'

  Content(`
// Every client reads one config, so an operation that wrote into it changed
// what each client after it read.
test "test_mode_operations_leave_the_shared_config_as_built" {
    const testsdk = sdk.test_sdk(vnull(), vnull());
${load}    try std.testing.expect(h.veq(testsdk.get_root_ctx().config, sdk.make_config()));
}
`)
}


// Each operation on one record that this SDK has, with the first entity that has it.
function singleCalls(entity: any[]) {
  return ['load', 'create', 'update', 'patch', 'remove'].flatMap((opname: string) => {
    const e: any = entity.find((e: any) => each(e.op?.[opname]?.points || []).some((pt: any) => false !== pt?.a))
    return null == e ? [] : [{ opname, accessor: zigAccessor(e.name) }]
  })
}


// Nothing counts the readers of a value here, and a transport may free what it
// answered with once the operation is over, so an entity keeps a copy.
function OwnDataTest({ entity }: { entity: any[] }) {
  const calls = singleCalls(entity)
  if (0 === calls.length) {
    return
  }

  Content(`
// Gives each operation an endpoint of the test's own, and answers it.
const Served = struct {
    var items: Value = .{ .null = {} };
    var body: []const u8 = "";
    var write = false;
    var by_id = false;
    var sent: usize = 0;
    var last: ?*sdk.Context = null;

    fn record() Value {
        return h.jo(&.{ .{ "id", h.vstr("item0") }, .{ "deep", h.jo(&.{.{ "a", h.vnum(1) }}) } });
    }

    fn change(data: Value) void {
        h.setp(h.getp(data, "deep"), "a", h.vnum(2));
        h.setp(data, "id", h.vstr("changed"));
    }

    fn answer(_: *anyopaque, _: *sdk.Context, _: []const u8, fetchdef: Value) fh.E!Value {
        items = record();
        body = h.get_str(fetchdef, "body") orelse "";
        sent += 1;
        return fh.fh_response(200, h.jo(&.{.{ "items", items }}), vnull());
    }

    fn named(name: []const u8, orig: []const u8) Value {
        return h.ja(&.{h.jo(&.{ .{ "name", h.vstr(name) }, .{ "orig", h.vstr(orig) } })});
    }

    fn hook(_: *anyopaque, name: []const u8, ctx: *sdk.Context) void {
        if (std.mem.eql(u8, name, "PrePoint")) {
            last = ctx;
            const parts = if (by_id) h.ja(&.{ h.vstr("a"), h.vstr("{id}") }) else h.ja(&.{h.vstr("a")});
            const args = if (by_id) h.jo(&.{
                .{ "params", named("id", "id") },
                .{ "query", named("page", "Page") },
                .{ "header", named("trace", "X-Trace") },
                .{ "cookie", named("seen", "Seen") },
            }) else h.omap();
            ctx.out_set("point", sdk.OutVal{ .val = h.jo(&.{
                .{ "method", h.vstr(if (std.mem.eql(u8, ctx.op.name, "load")) "GET" else "POST") },
                .{ "parts", parts },
                .{ "params", h.olist() },
                .{ "args", args },
                .{ "transform", h.jo(&.{ .{ "req", h.vstr("\`reqdata\`") }, .{ "res", h.vstr("\`body.items\`") } }) },
            }) });
        }
        if (write and std.mem.eql(u8, name, "PreRequest")) change(ctx.spec.?.body);
    }

    // Its hooks and its transport are the test's alone.
    fn start() *sdk.SDK {
        const client = sdk.test_sdk(vnull(), vnull());
        const base = sdk.BaseFeature.make();
        const vtable = h.A().create(sdk.Feature.VTable) catch unreachable;
        vtable.* = base.vtable.*;
        vtable.dispatch = hook;
        client.features.clearRetainingCapacity();
        client.features.append(h.A(), .{ .ptr = base.ptr, .vtable = vtable }) catch unreachable;
        client.sdkUtility.fetcher = .{ .ctx = @ptrCast(client), .call = answer };
        return client;
    }

    fn keeps(op: []const u8, res: anytype) !void {
        errdefer std.debug.print("{s}\\n", .{op});
        const ent = switch (res) {
            .ok => |done| done.asEntity(),
            .err => |er| {
                std.debug.print("{s}\\n", .{er.msg});
                return error.OperationFailed;
            },
        };
        const want = h.jsonify_compact(record());
        change(ent.data(null));
        try std.testing.expectEqualStrings(want, h.jsonify_compact(ent.data(null)));
        change(items);
        try std.testing.expectEqualStrings(want, h.jsonify_compact(ent.data(null)));
    }
};

test "an_entity_keeps_data_of_its_own_and_hands_out_copies" {
${calls.map(({ opname, accessor }) =>
    `    try Served.keeps("${opname}", Served.start().${accessor}(vnull()).${opname}(h.omap(), vnull()));\n`).join('')}}
`)

  const sends = calls.filter(({ opname }) => ['create', 'update', 'patch'].includes(opname))
  if (0 === sends.length) {
    return
  }

  Content(`
test "a_body_is_a_copy_which_a_hook_may_write_into" {
    defer Served.write = false;
    for ([_]bool{ false, true }) |write| {
        Served.write = write;
        const want = if (write) "{\\"id\\":\\"changed\\",\\"deep\\":{\\"a\\":2}}" else "{\\"id\\":\\"item0\\",\\"deep\\":{\\"a\\":1}}";
${sends.map(({ opname, accessor }) => `        {
            const data = Served.record();
            _ = Served.start().${accessor}(vnull()).${opname}(data, vnull());
            try std.testing.expectEqualStrings(want, Served.body);
            try std.testing.expectEqualStrings(h.jsonify_compact(Served.record()), h.jsonify_compact(data));
        }
`).join('')}    }
}
`)
}


// What an entity and a call do with a value that holds itself.
function RingTest({ entity }: { entity: any[] }) {
  const calls = singleCalls(entity)
  if (0 === calls.length) {
    return
  }

  Content(`
// Runs an operation where its endpoint takes an id in the path, and an argument in
// each other place.
const Ringed = struct {
    const OPS = [_][]const u8{ ${calls.map(({ opname }) => JSON.stringify(opname)).join(', ')} };
    const ARG = "request_param_encode";

    // What its entity is given first, and what the call passes.
    const Given = struct {
        data: Value = .{ .null = {} },
        mtch: Value = .{ .null = {} },
        arg: Value = .{ .null = {} },
        ctrl: Value = .{ .null = {} },
    };

    fn hand(ent: sdk.Entity, given: Given) void {
        if (given.data != .null) _ = ent.data(given.data);
        if (given.mtch != .null) _ = ent.matchv(given.mtch);
    }

    fn error_of(res: anytype) ?*h.SdkError {
        return switch (res) {
            .ok => null,
            .err => |e| e,
        };
    }

    // The operation's error, or null when it completed.
    fn run(op: []const u8, given: Given) ?*h.SdkError {
        const client = Served.start();
        Served.by_id = true;
        defer Served.by_id = false;
        Served.sent = 0;
        const arg = if (given.arg == .null) h.omap() else given.arg;
${calls.map(({ opname, accessor }) => `        if (std.mem.eql(u8, op, "${opname}")) {
            const ent = client.${accessor}(vnull());
            hand(ent.asEntity(), given);
            return error_of(ent.${opname}(arg, given.ctrl));
        }
`).join('')}        unreachable;
    }

    fn refused(op: []const u8, given: Given, code: []const u8, said: []const u8) !void {
        errdefer std.debug.print("{s}: {s}\\n", .{ op, said });
        const failed = run(op, given) orelse return error.NotRefused;
        errdefer std.debug.print("{s}: {s}\\n", .{ failed.code, failed.msg });
        try std.testing.expectEqualStrings(code, failed.code);
        try std.testing.expect(std.mem.endsWith(u8, failed.msg, said));
        try std.testing.expectEqual(@as(usize, 0), Served.sent);
    }

    fn whole(val: Value) bool {
        const inner = h.getp(val, "self");
        return inner == .object and inner.object == val.object;
    }

    fn keeps(ent: sdk.Entity) !void {
        errdefer std.debug.print("{s}\\n", .{ent.get_name()});
        try std.testing.expect(whole(ent.matchv(null)));
        for ([_]bool{ true, false }) |data| {
            const given = fh.ring_value();
            const handed = if (data) ent.data(given) else ent.matchv(given);
            h.setp(handed, "mine", h.vbool(true));
            h.setp(given, "late", h.vbool(true));
            const again = if (data) ent.data(null) else ent.matchv(null);
            try std.testing.expect(whole(handed) and whole(again) and whole(given));
            for ([_][]const u8{ "mine", "late" }) |key| {
                try std.testing.expect(h.is_noval(h.getp(again, key)));
            }
        }
    }

    // Maps that all hold one another, along more ways than a walk could take.
    fn linked() Value {
        const maps = h.olist();
        for (0..40) |_| maps.array.append(h.omap()) catch unreachable;
        for (maps.array.data.items) |map| h.setp(map, "all", h.ja(maps.array.data.items));
        return maps.array.data.items[0];
    }

    fn levels_of(val: Value) usize {
        var levels: usize = 0;
        var at = h.getp(val, "deep");
        while (at == .object) : (at = h.getp(at, "in")) levels += 1;
        return levels;
    }

    fn deepens(ent: sdk.Entity, deep: Value) !void {
        errdefer std.debug.print("{s}\\n", .{ent.get_name()});
        for ([_]Value{ ent.matchv(null), ent.matchv(deep), ent.data(deep) }) |held| {
            try std.testing.expectEqual(@as(usize, 200), levels_of(held));
        }
    }
};

test "a_value_that_holds_itself_an_entity_keeps_it" {
    const client = Served.start();
${entity.map((e: any) => `    try Ringed.keeps(client.${zigAccessor(e.name)}(fh.ring_value()).asEntity());
`).join('')}}

test "a_value_that_holds_itself_a_call_that_would_send_it_is_refused_by_name" {
    const id = h.vstr("i1");
    const ring_id = h.jo(&.{.{ "id", fh.ring_value() }});
    for (Ringed.OPS) |op| {
        const more = h.jo(&.{ .{ "id", id }, .{ "more", fh.ring_value() } });
        if (std.mem.eql(u8, op, "load") or std.mem.eql(u8, op, "remove")) {
            try Ringed.refused(op, .{ .arg = more }, Ringed.ARG, fh.no_text("more.self"));
        } else {
            try Ringed.refused(op, .{ .arg = more }, "request_body_encode", fh.no_form("more.self"));
        }
        for ([_][]const u8{ "page", "trace", "seen" }) |name| {
            const arg = h.jo(&.{ .{ "id", id }, .{ name, fh.ring_value() } });
            const at = try std.fmt.allocPrint(h.A(), "{s}.self", .{name});
            try Ringed.refused(op, .{ .arg = arg }, Ringed.ARG, fh.no_text(at));
        }
        try Ringed.refused(op, .{ .arg = ring_id }, Ringed.ARG, fh.no_text("id.self"));
        try Ringed.refused(op, .{ .data = ring_id }, Ringed.ARG, fh.no_text("id.self"));
        try Ringed.refused(op, .{ .mtch = ring_id }, Ringed.ARG, fh.no_text("id.self"));
        const ctrl = h.jo(&.{.{ "headers", h.jo(&.{.{ "x-a", fh.ring_value() }}) }});
        try Ringed.refused(op, .{ .arg = h.jo(&.{.{ "id", id }}), .ctrl = ctrl }, Ringed.ARG, fh.no_text("x-a.self"));
    }
}

test "a_value_that_holds_itself_a_call_that_does_not_send_it_succeeds" {
    for (Ringed.OPS) |op| {
        errdefer std.debug.print("{s}\\n", .{op});
        const arg = h.jo(&.{.{ "id", h.vstr("i1") }});
        if (Ringed.run(op, .{ .data = fh.ring_value(), .mtch = fh.ring_value(), .arg = arg })) |failed| {
            std.debug.print("{s}\\n", .{failed.msg});
            return error.OperationFailed;
        }
        try std.testing.expectEqual(@as(usize, 1), Served.sent);
    }
}

test "a_value_that_holds_itself_what_is_written_of_it_ends" {
    for (Ringed.OPS) |op| {
        const explain = h.jo(&.{.{ "mine", Ringed.linked() }});
        const arg = h.jo(&.{ .{ "id", h.vstr("i1") }, .{ "more", Ringed.linked() } });
        const ctrl = h.jo(&.{.{ "explain", explain }});
        const failed = Ringed.run(op, .{ .arg = arg, .ctrl = ctrl }) orelse return error.NotRefused;
        for ([_][]const u8{ failed.to_json(), h.jsonify_compact(explain), Served.last.?.to_json() }) |text| {
            errdefer std.debug.print("{s}: {s}\\n", .{ op, text });
            try std.testing.expect(null != std.mem.indexOf(u8, text, "[circular]"));
        }
    }
}

test "a_value_that_holds_itself_200_levels_work_everywhere" {
    var nested = h.vstr("end");
    for (0..200) |_| nested = h.jo(&.{.{ "in", nested }});
    const deep = h.jo(&.{ .{ "id", h.vstr("i1") }, .{ "deep", nested } });
    const seed = h.jo(&.{.{ "entity", h.jo(&.{.{ "thing", h.jo(&.{.{ "a", deep }}) }}) }});
    const client = sdk.test_sdk(seed, fh.at_path(vnull()));
${entity.map((e: any) => `    try Ringed.deepens(client.${zigAccessor(e.name)}(deep).asEntity(), deep);
`).join('')}` +
    (calls.some(({ opname }) => 'create' === opname) ? `    if (Ringed.run("create", .{ .arg = deep })) |failed| {
        std.debug.print("{s}\\n", .{failed.msg});
        return error.OperationFailed;
    }
    try std.testing.expectEqual(@as(usize, 200), std.mem.count(u8, Served.body, "{\\"in\\":"));
` : '') + `}
`)
}


export {
  Test
}
