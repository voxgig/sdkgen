
import { cmp, Content, isAuthActive, canonScalarKey, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, envLocalAt, cdTarget, fact, directRoute, stringLiteral, optionPairs, optionPath, credentialIds } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { crateIdent, rustOptions, rustVarName, rustMethodName } from './utility_rust'

import { LANG } from './Language_rust'

const lit = (text: any): string => stringLiteral(LANG, String(text))



// A type-correct rust expression constructing a voxgig struct Value.
function rustLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value::Null'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value::Num(1.0)'
  if ('BOOLEAN' === k) return 'Value::Bool(true)'
  if ('ARRAY' === k) return 'Value::empty_list()'
  if ('OBJECT' === k) return 'Value::empty_map()'
  return 'Value::str("example")'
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
    .map(([id, env]) => [id, `Value::str(std::env::var("${env}").unwrap_or_default())`])
  const baseClient = `${model.const.Name}SDK::new(` +
    rustOptions(optionPairs(model, [...credential, ['base', 'Value::str("http://localhost:8080")']]), '') + ')'

  const rustcrate = crateIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  const eVar = exampleEntity ? rustVarName(exampleEntity.name) : 'entity'
  const method = exampleEntity ? rustMethodName(exampleEntity.name) : 'entity'
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'Value::Noval'
  if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? `jo(vec![${items.map((it: any) => `(${JSON.stringify(it.name)}, ${it.name === idF ? 'Value::str("test01")' : rustLit(it.type)})`).join(', ')}])`
      : 'Value::Noval'
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = requiredItems(exampleEntity, 'list')
    testArg = `jo(vec![${chosen.map((it: any) => `(${JSON.stringify(it.name)}, ${rustLit(it.type)})`).join(', ')}])`
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = 0 < chosen.length
      ? `jo(vec![${chosen.map((it: any) => `(${JSON.stringify(it.name)}, ${rustLit(it.type)})`).join(', ')}])`
      : 'Value::empty_map()'
  }

  // The op-driven test-mode line. A direct()-only SDK shows a direct() call.
  const testModeExample = 'list' === primaryOp
    ? `// list returns one entity per mock record on Ok, and Err on failure.
for ${eVar} in client.${method}(Value::Noval).list(${testArg}, Value::Noval).unwrap() {
    println!("{:?}", ${eVar}.data(None));
}`
    : primaryOp
    ? `// Entity ops return the entity on Ok and Err on failure.
let ${eVar} = client.${method}(Value::Noval).${primaryOp}(${testArg}, Value::Noval).unwrap();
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
    // A non-2xx response carries status + data (the error body); a
    // transport-level failure carries err instead. Only one is present.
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

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`rust
use ${rustcrate}::{jo, test_sdk, ${model.const.Name}EntityBase, Entity, Value};

let client = test_sdk(Value::Noval, Value::Noval);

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
