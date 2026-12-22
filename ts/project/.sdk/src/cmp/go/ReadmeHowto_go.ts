
import { cmp, Content, isAuthActive, canonScalarKey, entityIdField, pickExampleEntity, requiredItems, litPair, matchExampleItems, requestExampleItems, envLocalAt, cdTarget, fact, directRoute, entityListVar, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { goObject, goVarName } from './utility_go'

import { LANG, goModule } from './Language_go'

const lit = (text: any): string => stringLiteral(LANG, String(text))



function goLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '[]any{}'
  if ('OBJECT' === k) return 'map[string]any{}'
  return '"example"'
}

function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // The options a required credential needs, read as the quick start reads them.
  const records = fact(model.main[KIT], 'option')
  const credential = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const fetchPairs = optionPairs(model, [
    ...[[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
      .filter(([id]) => null != id && credential.includes(records[id]?.path))
      .map(([id, env]) => [id, `os.Getenv("${env}")`] as [string, any]),
    ['base', '"http://localhost:8080"'],
    ['system.fetch', '(func(string, map[string]any) (map[string]any, error))(mockFetch)'],
  ])

  const gomodule = goModule(model, target.name)

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `Load` on an op-less entity like Cloudsmith's `Abort`. primaryOp is null
  // only when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  // camelCase Go identifier (never snake_case or flattened lowercase,
  // never a Go keyword).
  const eLower = exampleEntity ? goVarName(exampleEntity.name) : 'entity'
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'nil'
  if (exampleEntity && (isMatchOp || ('list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length))) {
    const items = (isMatchOp ? matchExampleItems(exampleEntity, primaryOp, idF) : requiredItems(exampleEntity, 'list'))
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? `map[string]any{${items.map((it: any) => litPair(LANG, it.name, isMatchOp && it.name === idF ? '"test01"' : goLit(it.type))).join(', ')}}`
      : 'nil'
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = `map[string]any{${chosen.map((it: any) => litPair(LANG, it.name, goLit(it.type))).join(', ')}}`
  }

  // The op-driven test-mode block, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a Direct() call instead — never
  // a fabricated method (`cap(primaryOp)` would also fail on a null op).
  const testModeExample = 'list' === primaryOp
    ? `${entityListVar(eLower, LANG)}, err := client.${eName}(nil).List(
    ${testArg}, nil,
)
if err != nil {
    panic(err)
}
// A []any of entities, one per mock record.
for _, item := range ${entityListVar(eLower, LANG)}.([]any) {
    fmt.Println(item.(sdk.Entity).Data())
}`
    : primaryOp
    ? `${eLower}, err := client.${eName}(nil).${cap(primaryOp)}(
    ${testArg}, nil,
)
if err != nil {
    panic(err)
}
fmt.Println(${eLower}.(sdk.Entity).Data()) // the entity's mock record`
    : `result, err := client.Direct(map[string]any{"path": "/api/resource", "method": "GET"})
if err != nil {
    panic(err)
}
fmt.Println(result)`

  const apikeyEnvLine = isAuthActive(model)
    ? `\n${ENVVAR.apikey}=<your-key>${fact(model.main[KIT], 'auth').secret ? `\n${ENVVAR.secret}=<your-secret>` : ''}`
    : ''
  const serverEnvLine = fact(model.main[KIT], 'server').filter((v: any) => v.required)
    .map((v: any) => `\n${ENVVAR.server[v.name]}=<${v.name}>`).join('')
  const defaulted = fact(model.main[KIT], 'server').filter((v: any) => !v.required)
  const liveEnvNote = (0 === defaulted.length ? '' :
    defaulted.map((v: any) => '`' + ENVVAR.server[v.name] + '`').join(', ') +
    (1 === defaulted.length ? ', when set, replaces its server variable\'s default.\n'
      : ', when set, replace their server variables\' defaults.\n')) +
    'Each entity\'s tests also read `' + ENVVAR.prefix + '_TEST_<ENTITY>_ENTID`, with the\n' +
    'entity\'s name in capitals: a JSON object of the ids of existing records, for\n' +
    'the tests that do not create their own.\n\n'

  Content(`### Make a direct HTTP request

For endpoints not covered by entity methods:

\`\`\`go
result, err := client.Direct(map[string]any{
    "path":   ${lit(dx.path)},
    "method": "${dx.method}",
    "params": map[string]any{${lit(dx.param)}: "example"},
})
if err != nil {
    panic(err)
}

if result["ok"] == true {
    fmt.Println(result["status"]) // 200
    fmt.Println(result["data"])   // response body
}
\`\`\`

### Prepare a request without sending it

\`\`\`go
fetchdef, err := client.Prepare(map[string]any{
    "path":   ${lit(dx.path)},
    "method": "${dx.method}",
    "params": map[string]any{${lit(dx.param)}: "example"},
})
if err != nil {
    panic(err)
}

fmt.Println(fetchdef["url"])
fmt.Println(fetchdef["method"])
fmt.Println(fetchdef["headers"])
\`\`\`

### Use test mode

Create a mock client for unit testing \u2014 no server required:

\`\`\`go
client := sdk.Test()

${testModeExample}
\`\`\`

${null == optionPath(model, 'system.fetch') ? '' : `### Use a custom fetch function

Replace the HTTP transport with your own function:

\`\`\`go
mockFetch := func(url string, init map[string]any) (map[string]any, error) {
    return map[string]any{
        "status":     200,
        "statusText": "OK",
        "headers":    map[string]any{},
        "json": (func() any)(func() any {
            return map[string]any{"id": "mock01"}
        }),
    }, nil
}

client, err := sdk.New${model.const.Name}SDK(${goObject(fetchPairs, '')})
if err != nil {
    panic(err)
}
\`\`\`

`}### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}go test -count=1 ./test/...
\`\`\`

Go caches test results and does not track \`.env.local\`, so \`-count=1\` makes
it run the tests again rather than report the last run.

`)

})


export {
  ReadmeHowto
}
