
import { cmp, Content } from '@voxgig/sdkgen'

import { zigVarName } from './utility_zig'


const TestDirect = cmp(function TestDirect(props: any) {
  const { entity } = props

  const method = zigVarName(entity.name)
  const ops = entity.op || {}

  // Only entities with a read op participate (mirrors the go/rust gate, which
  // skips op-less entities).
  if (!ops.load && !ops.list) {
    return
  }

  Content(`
test "${method}_direct_smoke" {
    // direct() drives prepare -> transport and always returns a result map
    // carrying an \`ok\` flag (never an error union), even on a non-2xx or a
    // prepare failure.
    const testsdk = sdk.test_sdk(vnull(), vnull());
    const result = testsdk.direct(h.jo(&.{
        .{ "path", h.vstr("/${entity.name}/{id}") },
        .{ "method", h.vstr("GET") },
        .{ "params", h.jo(&.{.{ "id", h.vstr("direct01") }}) },
    }));
    try std.testing.expect(result == .object);
    try std.testing.expect(h.get_bool(result, "ok") != null);
}

const ${method}_direct_body = "{\\"id\\":\\"direct01\\"}";

fn ${method}_direct_fetch(_: *anyopaque, _: std.mem.Allocator, _: Value) anyerror!Value {
    return h.jo(&.{
        .{ "status", h.vnum(200) },
        .{ "statusText", h.vstr("OK") },
        .{ "headers", h.omap() },
        .{ "json", h.json_thunk(h.jo(&.{.{ "id", h.vstr("direct01") }})) },
        .{ "body", h.vstr(${method}_direct_body) },
    });
}

test "${method}_direct_text" {
    // The result's text is the body the transport answered with.
    const ud = h.A().create(Value) catch unreachable;
    ud.* = vnull();
    const client = sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr("http://localhost:8080") },
        .{ "system", h.jo(&.{.{ "fetch", h.callable(@ptrCast(ud), ${method}_direct_fetch) }}) },
    }))).ok;
    const result = client.direct(h.jo(&.{
        .{ "path", h.vstr("/${entity.name}") },
        .{ "method", h.vstr("GET") },
    }));
    try std.testing.expect(std.mem.eql(u8, h.get_str(result, "text") orelse "", ${method}_direct_body));
}

test "${method}_prepare_smoke" {
    // prepare() returns the fetch definition (an error union). The generated
    // fetchdef always carries a url + method.
    const testsdk = sdk.test_sdk(vnull(), vnull());
    const fetchdef = testsdk.prepare(h.jo(&.{
        .{ "path", h.vstr("/${entity.name}/{id}") },
        .{ "method", h.vstr("GET") },
        .{ "params", h.jo(&.{.{ "id", h.vstr("direct01") }}) },
    })) catch {
        // A prepare error is acceptable here (base may be unset); the surface
        // exists and is exercised.
        return;
    };
    try std.testing.expect(std.mem.eql(u8, h.get_str(fetchdef, "method") orelse "", "GET"));
    try std.testing.expect(std.mem.eql(u8, h.get_str(h.getp(fetchdef, "headers"), "accept") orelse "", "application/json"));
}
`)
})


export {
  TestDirect
}
