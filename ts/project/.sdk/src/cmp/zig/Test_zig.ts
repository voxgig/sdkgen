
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


// Nothing counts the readers of a value here, and a transport may free what it
// answered with once the operation is over, so an entity keeps a copy.
function OwnDataTest({ entity }: { entity: any[] }) {
  const calls = ['load', 'create', 'update', 'patch', 'remove'].flatMap((opname: string) => {
    const e: any = entity.find((e: any) => each(e.op?.[opname]?.points || []).some((pt: any) => false !== pt?.a))
    return null == e ? [] : [{ opname, accessor: zigAccessor(e.name) }]
  })
  if (0 === calls.length) {
    return
  }

  Content(`
// Gives each operation an endpoint of the test's own, and answers it.
const Served = struct {
    var items: Value = .{ .null = {} };
    var body: []const u8 = "";
    var write = false;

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
        return fh.fh_response(200, h.jo(&.{.{ "items", items }}), vnull());
    }

    fn hook(_: *anyopaque, name: []const u8, ctx: *sdk.Context) void {
        if (std.mem.eql(u8, name, "PrePoint")) {
            ctx.out_set("point", sdk.OutVal{ .val = h.jo(&.{
                .{ "method", h.vstr(if (std.mem.eql(u8, ctx.op.name, "load")) "GET" else "POST") },
                .{ "parts", h.ja(&.{h.vstr("a")}) },
                .{ "params", h.olist() },
                .{ "args", h.omap() },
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


export {
  Test
}
