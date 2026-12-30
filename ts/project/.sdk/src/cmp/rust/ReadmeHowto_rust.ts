
import {
  cmp, Content, isAuthActive, pickExampleEntity, envLocalAt, cdTarget, fact, directRoute,
  stringLiteral, clientPairs, optionPath, credentialIds, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { crateIdent, rustOptions, rustVarName, rustMethodName, testExample } from './utility_rust'

import { LANG } from './Language_rust'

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
    .map(([id, env]) => [id, `Value::str(std::env::var("${env}").unwrap_or_default())`])
  const baseClient = `${model.const.Name}SDK::new(` +
    rustOptions(clientPairs(model, target, LANG, [...credential, ['base', 'Value::str("http://localhost:8080")']]), '') + ')'

  const rustcrate = crateIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eVar = exampleEntity ? rustVarName(exampleEntity.name) : 'entity'
  const method = exampleEntity ? rustMethodName(exampleEntity.name) : 'entity'
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line. A direct()-only SDK shows a direct() call.
  const testModeExample = 'list' === primaryOp
    ? `// list returns one entity per mock record on Ok, and Err on failure.
for ${eVar} in client.${method}(Value::Noval).list(${test.arg}, Value::Noval).unwrap() {
    println!("{:?}", ${eVar}.data(None));
}`
    : primaryOp
    ? `// Entity ops return the entity on Ok and Err on failure.
let ${eVar} = client.${method}(Value::Noval).${primaryOp}(${test.arg}, Value::Noval).unwrap();
// ${eVar}.data(None) is the mock response record`
    : `let result = client.direct(jo(vec![
    ("path", Value::str("/api/resource")),
    ("method", Value::str("GET")),
])).unwrap();
println!("{:?}", result);`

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

\`\`\`rust
let result = client.direct(jo(vec![
    ("path", Value::str(${lit(dx.path)})),
    ("method", Value::str("${dx.method}")),
    ("params", jo(vec![(${lit(dx.param)}, Value::str("example"))])),
])).unwrap();

if getp(&result, "ok") == Value::Bool(true) {
    println!("{:?}", getp(&result, "status"));  // 200
    println!("{:?}", getp(&result, "data"));    // response body
} else {
    // A non-2xx response carries its status and its data, the error body. A
    // request that got no answer carries err.
    println!("{:?} {:?}", getp(&result, "status"), getp(&result, "err"));
}
\`\`\`

### Prepare a request without sending it

\`\`\`rust
// prepare() returns the fetch definition on Ok and Err on failure.
let fetchdef = client.prepare(jo(vec![
    ("path", Value::str(${lit(dx.path)})),
    ("method", Value::str("${dx.method}")),
    ("params", jo(vec![(${lit(dx.param)}, Value::str("example"))])),
])).unwrap();

println!("{:?}", getp(&fetchdef, "url"));
println!("{:?}", getp(&fetchdef, "method"));
println!("{:?}", getp(&fetchdef, "headers"));
\`\`\`

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`rust
use ${rustcrate}::{jo, test_sdk, ${model.const.Name}EntityBase, Entity, Value};

let client = ${test.client};

${testModeExample}
\`\`\`

### Point at a different server

Override the base URL to reach a local or staging server:

\`\`\`rust
let client = ${baseClient}
.expect("valid client options");
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}cargo test
\`\`\`

`)

})


export {
  ReadmeHowto
}
