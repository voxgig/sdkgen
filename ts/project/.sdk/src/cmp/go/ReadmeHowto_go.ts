
import {
  cmp, Content, isAuthActive, pickExampleEntity, envLocalAt, cdTarget, fact, directRoute,
  stringLiteral, credentialIds, clientPairs, optionPath, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { goObject, testCall, testExample } from './utility_go'

import { LANG } from './Language_go'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // The options a required credential needs, read as the quick start reads them.
  const records = fact(model.main[KIT], 'option')
  const credential = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const fetchPairs = clientPairs(model, target, LANG, [
    ...[[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
      .filter(([id]) => null != id && credential.includes(records[id]?.path))
      .map(([id, env]) => [id, `os.Getenv("${env}")`] as [string, any]),
    ['base', '"http://localhost:8080"'],
    ['system.fetch', '(func(string, map[string]any) (map[string]any, error))(mockFetch)'],
  ])

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `Load` on an op-less entity like Cloudsmith's `Abort`. primaryOp is null
  // only when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const test = testExample(model, exampleEntity, primaryOp)

  // A direct()-only SDK (no ops anywhere) shows a Direct() call instead — never
  // a fabricated method.
  const testModeExample = exampleEntity && primaryOp
    ? testCall(exampleEntity, primaryOp, test.arg)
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

  if (graphqlApi(model)) {
    ReadmeHowtoGraphql({ target })
  }
  else {
    Content(`### Make a direct HTTP request

For endpoints not covered by entity methods:

\`\`\`go
// A failure is in the result: the error Direct returns is always nil.
result, _ := client.Direct(map[string]any{
    "path":   ${lit(dx.path)},
    "method": "${dx.method}",
    "params": map[string]any{${lit(dx.param)}: "example"},
})

if result["ok"] == true {
    fmt.Println(result["status"]) // 200
    fmt.Println(result["data"])   // response body
} else {
    fmt.Println("request failed:", result["status"], result["err"])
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

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`go
client := ${test.client}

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
