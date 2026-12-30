
import {
  cmp, Content, isAuthActive, pickExampleEntity, envLocalAt, cdTarget, fact, directRoute,
  stringLiteral, optionPath, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cppVarName, testExample } from './utility_cpp'

import { LANG, cppAccessor } from './Language_cpp'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)
  const ENVVAR = fact(model.main[KIT], 'env')

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity. primaryOp is null only when NO entity
  // exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const acc = exampleEntity ? cppAccessor(exampleEntity.name) : 'entity'
  const eVar = exampleEntity ? cppVarName(exampleEntity.name) : 'entity'
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `// list returns one entity per mock record, and throws on error.
for (const auto& ${eVar} : client->${acc}()->list(${test.arg}, Value::undef())) {
  std::cout << Struct::jsonify(${eVar}->data()) << std::endl;
}`
    : primaryOp
    ? `// Entity ops return the entity and throw on error.
SdkEntityPtr ${eVar} = client->${acc}()->${primaryOp}(${test.arg}, Value::undef());
// ${eVar}->data() is the mock response record
std::cout << Struct::jsonify(${eVar}->data()) << std::endl;`
    : `Value result = client->direct(vmap({
    {"path", Value("/api/resource")},
    {"method", Value("GET")},
}));
std::cout << Struct::jsonify(result) << std::endl;`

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

\`\`\`cpp
Value result = client->direct(vmap({
    {"path", Value(${lit(dx.path)})},
    {"method", Value("${dx.method}")},
    {"params", vmap({{${lit(dx.param)}, Value("example")}})},
}));

if (getp(result, "ok") == Value(true)) {
  std::cout << Helpers::toInt(getp(result, "status")) << std::endl;  // 200
  std::cout << Struct::jsonify(getp(result, "data")) << std::endl;   // response body
} else {
  // A non-2xx response carries its status and its data, the error body. A
  // request that got no answer carries err.
  std::cerr << Helpers::toInt(getp(result, "status")) << " "
            << Struct::jsonify(getp(result, "err")) << std::endl;
}
\`\`\`

\`direct()\` is the escape hatch: it never throws — branch on
\`getp(result, "ok")\`.

### Prepare a request without sending it

\`\`\`cpp
// prepare() returns the fetch definition and throws on error.
Value fetchdef = client->prepare(vmap({
    {"path", Value(${lit(dx.path)})},
    {"method", Value("${dx.method}")},
    {"params", vmap({{${lit(dx.param)}, Value("example")}})},
}));

std::cout << Struct::stringify(getp(fetchdef, "url")) << std::endl;
std::cout << Struct::stringify(getp(fetchdef, "method")) << std::endl;
std::cout << Struct::jsonify(getp(fetchdef, "headers")) << std::endl;
\`\`\`

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`cpp
auto client = ${test.client};

${testModeExample}
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}The SDK has no HTTP transport of its own: a client sends nothing until it
is given a \`${optionPath(model, 'system.fetch') ?? 'system.fetch'}\`. The entity tests build their live client from
these variables without one, so a live run fails at its first request with
\`fetch_no_transport\`.

Then build and run the test suite:

\`\`\`bash
${cdTarget(target)}make test
\`\`\`

`)

})


export {
  ReadmeHowto
}
