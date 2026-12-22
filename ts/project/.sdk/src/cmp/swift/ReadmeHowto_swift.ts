
import { cmp, Content, canonScalarKey, credentialIds, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, cdTarget, directRoute, fact, stringLiteral, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftVarName, swiftString, swiftOptionsAfterBlocks } from './utility_swift'

import { LANG } from './Language_swift'

const lit = (text: any): string => stringLiteral(LANG, String(text))



// A type-correct Swift `Value` literal for a field's canonical type.
function swiftLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return '.null'
  if ('INTEGER' === k) return '.int(1)'
  if ('NUMBER' === k) return '.double(1.0)'
  if ('BOOLEAN' === k) return '.bool(true)'
  if ('ARRAY' === k) return '.list([])'
  if ('OBJECT' === k) return '.map(VMap())'
  return '.string("example")'
}


const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  // A required credential, read as the quick start reads it.
  const ENVVAR = fact(model.main[KIT], 'env')
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const fetchOptions = swiftOptionsAfterBlocks(optionPairs(model, [
    ...credentialIds(model).slice(0, 2).map((id, at) => [id, [ENVVAR.apikey, ENVVAR.secret][at]])
      .filter(([id]) => required.includes(optionPath(model, id) as string))
      .map(([id, env]) => [id, '.string(ProcessInfo.processInfo.environment["' + env + '"] ?? "")'] as [string, any]),
    ['base', '.string("http://localhost:8080")'],
    ['system.fetch', '.nat(fetch)'],
  ]), 'options', ['options', 'client', 'fetch'])

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? exampleEntity.Name : 'Entity'
  const eVar = exampleEntity ? swiftVarName(exampleEntity.name) : 'entity'
  // Model-driven id key: null when the entity has no id-like field, so a
  // match op takes an empty match.
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'nil'
  if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? `VMap([${items.map((it: any) =>
        `(${swiftString(it.name)}, ${it.name === idF ? '.string("test01")' : swiftLit(it.type)})`).join(', ')}])`
      : 'nil'
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = requiredItems(exampleEntity, 'list')
    testArg = `VMap([${chosen.map((it: any) =>
      `(${swiftString(it.name)}, ${swiftLit(it.type)})`).join(', ')}])`
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = `VMap([${chosen.map((it: any) =>
      `(${swiftString(it.name)}, ${swiftLit(it.type)})`).join(', ')}])`
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `// list returns a Value list of entities, one per mock record; it throws on error.
let ${eVar}List = try client.${eName}().list(${testArg}, nil)
for ${eVar}Item in ${eVar}List.asList?.items ?? [] {
    if let ${eVar}Entity = ${eVar}Item.asNative as? Entity {
        print(${eVar}Entity.data())
    }
}`
    : primaryOp
    ? `// Entity ops return the entity, wrapped in a Value; they throw on error.
let ${eVar} = try client.${eName}().${primaryOp}(${testArg}, nil)
// data() reads the entity's mock record
if let ${eVar}Entity = ${eVar}.asNative as? Entity {
    print(${eVar}Entity.data())
}`
    : `let result = client.direct(VMap([
    ("path", .string("/api/resource")),
    ("method", .string("GET")),
]))
print(result)`

  Content(`### Make a direct HTTP request

For endpoints not covered by entity methods:

\`\`\`swift
let result = client.direct(VMap([
    ("path", .string(${lit(dx.path)})),
    ("method", .string("${dx.method}")),
    ("params", .map([(${lit(dx.param)}, .string("example"))])),
]))

if result.entries["ok"] == .bool(true) {
    print(result.entries["status"] ?? .noval)  // 200
    print(result.entries["data"] ?? .noval)     // response body
}
else {
    // A non-2xx response carries status + data (the error body); a
    // transport-level failure carries err instead. Only one is present, so
    // an absent key simply reads as .noval.
    print(result.entries["status"] ?? .noval, result.entries["err"] ?? .noval)
}
\`\`\`

### Prepare a request without sending it

\`\`\`swift
// prepare() returns the fetch definition and throws on error.
let fetchdef = try client.prepare(VMap([
    ("path", .string(${lit(dx.path)})),
    ("method", .string("${dx.method}")),
    ("params", .map([(${lit(dx.param)}, .string("example"))])),
]))

print(fetchdef.entries["url"] ?? .noval)
print(fetchdef.entries["method"] ?? .noval)
print(fetchdef.entries["headers"] ?? .noval)
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`swift
let client = try ${SDK}.testSDK(nil, nil)

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own \`SystemFetch\` closure:

\`\`\`swift
let fetch: SystemFetch = { url, _ in
    let m = VMap()
    m.entries["status"] = .int(200)
    m.entries["statusText"] = .string("OK")
    m.entries["headers"] = .map(VMap())
    m.entries["json"] = .nat({ () -> Value in .map(VMap([("id", .string("mock01"))])) } as NativeCall0)
    return .map(m)
}

${fetchOptions.join('\n')}
let client = try ${SDK}(options)
\`\`\`

### Run the test suite

The generated suite runs offline, against the mock transport. This SDK
has no live tests.

\`\`\`bash
${cdTarget(target)}make test
\`\`\`

`)

})


export {
  ReadmeHowto
}
