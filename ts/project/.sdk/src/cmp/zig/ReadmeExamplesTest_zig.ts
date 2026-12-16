
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_zig'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeExamplesTest = cmp(function ReadmeExamplesTest(props: any) {
  const { ctx$: { model } } = props
  const dx = directRoute(model)

  Content(`
// Documented quick-start surface (README.md / REFERENCE.md). Exercises the
// test-mode constructor and the direct() escape hatch exactly as documented.
test "readme_quickstart_surface" {
    // \`sdk.test_sdk(...)\` — the documented mock constructor.
    const client = sdk.test_sdk(vnull(), vnull());
    try std.testing.expect(std.mem.eql(u8, client.mode, "test"));

    // \`client.direct(...)\` — the documented escape hatch. It always returns a
    // result map carrying an \`ok\` flag (never an error union).
    const result = client.direct(h.jo(&.{
        .{ "path", h.vstr(${lit(dx.path)}) },
        .{ "method", h.vstr("${dx.method}") },
        .{ "params", h.jo(&.{.{ ${lit(dx.param)}, h.vstr("example") }}) },
    }));
    try std.testing.expect(result == .object);
    try std.testing.expect(h.get_bool(result, "ok") != null);

    // \`client.prepare(...)\` — build a request without sending it.
    const fetchdef = client.prepare(h.jo(&.{
        .{ "path", h.vstr(${lit(dx.path)}) },
        .{ "method", h.vstr("${dx.method}") },
        .{ "params", h.jo(&.{.{ ${lit(dx.param)}, h.vstr("example") }}) },
    })) catch h.vnull();
    _ = fetchdef;
}
`)
})


export {
  ReadmeExamplesTest
}
