
import { cmp, Content, canonScalarKey, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, cdTarget, directRoute, entityListVar, fact, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { zigOptions, zigVarName } from './utility_zig'

import { LANG, zigAccessor } from './Language_zig'

const lit = (text: any): string => stringLiteral(LANG, String(text))



// A type-correct zig expression constructing a voxgig struct Value.
function zigLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'h.vnull()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'h.vnum(1)'
  if ('BOOLEAN' === k) return 'h.vbool(true)'
  if ('ARRAY' === k) return 'h.olist()'
  if ('OBJECT' === k) return 'h.omap()'
  return 'h.vstr("example")'
}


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
    zigOptions(optionPairs(model, [...credential, ['base', 'h.vstr("http://localhost:8080")']]), '') + ')'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  const eVar = exampleEntity ? zigVarName(exampleEntity.name) : 'entity'
  const method = exampleEntity ? zigAccessor(exampleEntity.name) : 'entity'
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'h.vnull()'
  if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? `h.jo(&.{${items.map((it: any) => `.{ ${JSON.stringify(it.name)}, ${it.name === idF ? 'h.vstr("test01")' : zigLit(it.type)} }`).join(', ')}})`
      : 'h.vnull()'
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = requiredItems(exampleEntity, 'list')
    testArg = `h.jo(&.{${chosen.map((it: any) => `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type)} }`).join(', ')}})`
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = 0 < chosen.length
      ? `h.jo(&.{${chosen.map((it: any) => `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type)} }`).join(', ')}})`
      : 'h.omap()'
  }

  // The op-driven test-mode line. A direct()-only SDK shows a direct() call.
  const testModeExample = 'list' === primaryOp
    ? `// list's .ok is one entity per mock record, .err the error.
switch (client.${method}(h.vnull()).list(${testArg}, h.vnull())) {
    .ok => |${entityListVar(eVar, LANG)}| {
        for (${entityListVar(eVar, LANG)}) |${eVar}| {
            std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))});
        }
    },
    .err => |e| std.debug.print("list failed: {s}\\n", .{e.msg}),
}`
    : primaryOp
    ? `// Entity ops return a result union — .ok carries the entity, .err the error.
switch (client.${method}(h.vnull()).${primaryOp}(${testArg}, h.vnull())) {
    .ok => |${eVar}| std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))}), // the mock record
    .err => |e| std.debug.print("${primaryOp} failed: {s}\\n", .{e.msg}),
}`
    : `const result = client.direct(h.jo(&.{
    .{ "path", h.vstr("/api/resource") },
    .{ "method", h.vstr("GET") },
}));
std.debug.print("{s}\\n", .{h.stringify(result)});`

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
    // A non-2xx response carries status + data (the error body); a
    // transport-level failure carries err instead. Only one is present.
    std.debug.print("{s}\\n", .{h.get_str(result, "err") orelse ""});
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

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`zig
const client = sdk.test_sdk(h.vnull(), h.vnull());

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
