
import {
  cmp, Content, isAuthActive, pickExampleEntity, exampleVarName, envLocalAt, cdTarget, fact,
  directRoute, entityListVar, stringLiteral, credentialIds, clientPairs, optionPath,
  ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { rbObject, testExample } from './utility_rb'
import { LANG } from './Language_rb'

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
    .map(([id, env]) => [id, `ENV["${env}"]`])
  const fetchClient = `${model.const.Name}SDK.new(${rbObject(clientPairs(model, target, LANG, [...credential,
    ['base', '"http://localhost:8080"'], ['system.fetch', 'mock_fetch']]), '')})`

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  // Sanitise the local variable name — an entity whose lowercased name is a
  // Ruby keyword (e.g. `self`) would otherwise emit uncompilable code.
  const eVar = exampleVarName(eName.toLowerCase(), LANG)
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `# list returns an Array of ${eName} entities, one per mock record (raises on
# error); data_get reads each record.
${entityListVar(eVar, LANG)} = client.${eName}.list(${test.arg})
${entityListVar(eVar, LANG)}.each { |item| puts item.data_get }`
    : primaryOp
    ? `# Entity ops return the ENTITY (raises on error);
# data_get reads its mock record.
${eVar} = client.${eName}.${primaryOp}(${test.arg})
puts ${eVar}.data_get`
    : `result = client.direct({ "path" => "/api/resource", "method" => "GET" })
puts result`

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

\`\`\`ruby
result = client.direct({
  "path" => ${lit(dx.path)},
  "method" => "${dx.method}",
  "params" => { ${lit(dx.param)} => "example" },
})

if result["ok"]
  puts result["status"]  # 200
  puts result["data"]    # response body
else
  # On an HTTP error status there is no err (only a transport failure sets
  # it), so fall back to the status code.
  warn(result["err"] || "HTTP #{result["status"]}")
end
\`\`\`

### Prepare a request without sending it

\`\`\`ruby
begin
  fetchdef = client.prepare({
    "path" => ${lit(dx.path)},
    "method" => "${dx.method}",
    "params" => { ${lit(dx.param)} => "example" },
  })
  puts fetchdef["url"]
  puts fetchdef["method"]
  puts fetchdef["headers"]
rescue => err
  warn "prepare failed: #{err}"
end
\`\`\`

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`ruby
client = ${test.client}

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own function:

\`\`\`ruby
mock_fetch = ->(url, init) {
  return {
    "status" => 200,
    "statusText" => "OK",
    "headers" => {},
    "json" => ->() { { "id" => "mock01" } },
  }, nil
}

client = ${fetchClient}
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}ruby -Itest -e "Dir['test/*_test.rb'].each { |f| require_relative f }"
\`\`\`

`)

})


export {
  ReadmeHowto
}
