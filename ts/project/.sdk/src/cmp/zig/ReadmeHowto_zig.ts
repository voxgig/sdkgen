
import {
  cmp, Content, pickExampleEntity, cdTarget, directRoute, entityListVar, fact, stringLiteral,
  credentialIds, clientPairs, optionPath, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { zigOptions, zigVarName, testExample } from './utility_zig'

import { LANG, zigAccessor } from './Language_zig'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // The options a required credential needs, read as the quick start reads them.
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const credential: [string, any][] = [[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
    .filter(([id]) => null != id && required.includes(optionPath(model, id) as string))
    .map(([id, env]) => [id, `h.vstr(init.environ_map.get("${env}") orelse "")`])
  const baseClient = `sdk.${model.const.Name}SDK.new(` +
    zigOptions(clientPairs(model, target, LANG, [...credential, ['base', 'h.vstr("http://localhost:8080")']]), '') + ')'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eVar = exampleEntity ? zigVarName(exampleEntity.name) : 'entity'
  const method = exampleEntity ? zigAccessor(exampleEntity.name) : 'entity'
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line. A direct()-only SDK shows a direct() call.
  const testModeExample = 'list' === primaryOp
    ? `// list's .ok is one entity per mock record, .err the error.
switch (client.${method}(h.vnull()).list(${test.arg}, h.vnull())) {
    .ok => |${entityListVar(eVar, LANG)}| {
        for (${entityListVar(eVar, LANG)}) |${eVar}| {
            std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))});
        }
    },
    .err => |e| std.debug.print("list failed: {s}\\n", .{e.msg}),
}`
    : primaryOp
    ? `// Entity ops return a result union — .ok carries the entity, .err the error.
switch (client.${method}(h.vnull()).${primaryOp}(${test.arg}, h.vnull())) {
    .ok => |${eVar}| std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))}), // the mock record
    .err => |e| std.debug.print("${primaryOp} failed: {s}\\n", .{e.msg}),
}`
    : `const result = client.direct(h.jo(&.{
    .{ "path", h.vstr("/api/resource") },
    .{ "method", h.vstr("GET") },
}));
std.debug.print("{s}\\n", .{h.stringify(result)});`

  if (graphqlApi(model)) {
    ReadmeHowtoGraphql({ target })
  }
  else {
    Content(`### Make a direct HTTP request

For endpoints not covered by entity methods:

\`\`\`zig
const result = client.direct(h.jo(&.{
    .{ "path", h.vstr(${lit(dx.path)}) },
    .{ "method", h.vstr("${dx.method}") },
    .{ "params", h.jo(&.{.{ ${lit(dx.param)}, h.vstr("example") }}) },
}));

if (h.get_bool(result, "ok") orelse false) {
    std.debug.print("{d}\\n", .{h.to_int(h.getp(result, "status"))}); // 200
    std.debug.print("{s}\\n", .{h.stringify(h.getp(result, "data"))}); // response body
} else {
    // A non-2xx response carries its status and its data, the error body. A
    // request that got no answer carries err.
    std.debug.print("{d} {s}\\n", .{
        h.to_int(h.getp(result, "status")), h.get_str(result, "err") orelse "",
    });
}
\`\`\`

### Prepare a request without sending it

\`\`\`zig
// prepare() returns the fetch definition (an error union — use \`catch\`/\`try\`).
const fetchdef = client.prepare(h.jo(&.{
    .{ "path", h.vstr(${lit(dx.path)}) },
    .{ "method", h.vstr("${dx.method}") },
    .{ "params", h.jo(&.{.{ ${lit(dx.param)}, h.vstr("example") }}) },
})) catch unreachable;

std.debug.print("{s}\\n", .{h.get_str(fetchdef, "url") orelse ""});
std.debug.print("{s}\\n", .{h.get_str(fetchdef, "method") orelse ""});
std.debug.print("{s}\\n", .{h.stringify(h.getp(fetchdef, "headers"))});
\`\`\`

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`zig
const client = ${test.client};

${testModeExample}
\`\`\`

### Point at a different server

Override the base URL to reach a local or staging server:

\`\`\`zig
const client = switch (${baseClient}) {
    .ok => |c| c,
    .err => |e| std.debug.panic("{s}", .{e.msg}),
};
\`\`\`

### Run the test suite

The generated suite runs offline, against the mock transport. This SDK
has no live tests.

\`\`\`bash
${cdTarget(target)}zig build test
\`\`\`

`)

})


export {
  ReadmeHowto
}
