
import { cmp, Content, isAuthActive, canonScalarKey, entityIdField, pickExampleEntity, exampleVarName, seededList, litPair, matchExampleItems, requestExampleItems, envLocalAt, cdTarget, fact, directRoute, entityListVar, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { rbObject } from './utility_rb'
import { LANG } from './Language_rb'

const lit = (text: any): string => stringLiteral(LANG, String(text))


function rbLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return '"example"'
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
    .map(([id, env]) => [id, `ENV["${env}"]`])
  const fetchClient = `${model.const.Name}SDK.new(${rbObject(optionPairs(model, [...credential,
    ['base', '"http://localhost:8080"'], ['system.fetch', 'mock_fetch']]), '')})`

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  // Sanitise the local variable name — an entity whose lowercased name is a
  // Ruby keyword (e.g. `self`) would otherwise emit uncompilable code. The
  // fixture key is the model name, which the mock looks the entity up by.
  const eVar = exampleVarName(eName.toLowerCase(), LANG)
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  const listed = exampleEntity && 'list' === primaryOp
    ? seededList(LANG, exampleEntity, idF, 'test01') : null
  const seedSentence = idF
    ? '. Seed fixture\ndata via the `entity` option so offline calls resolve without a live server'
    : ''
  const record = idF ? (listed ? listed.record : [litPair(LANG, idF, '"test01"')]).join(', ') : ''
  const testCtor = idF
    ? `${model.const.Name}SDK.test({\n  "entity" => { "${exampleEntity.name}" => { "test01" => { ${record} } } },\n})`
    : `${model.const.Name}SDK.test`
  let testCallArg = ''
  if (listed) {
    testCallArg = 0 < listed.call.length ? `{ ${listed.call.join(', ')} }` : ''
  } else if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testCallArg = 0 < items.length
      ? `{ ${items.map((it: any) => litPair(LANG, it.name, it.name === idF ? '"test01"' : rbLit(it.type))).join(', ')} }`
      : ''
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testCallArg = 0 === chosen.length ? '{}' :
      `{ ${chosen.map((it: any) => litPair(LANG, it.name, rbLit(it.type))).join(', ')} }`
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `# list returns an Array of ${eName} entities, one per mock record (raises on
# error); data_get reads each record.
${entityListVar(eVar, LANG)} = client.${eName}.list(${testCallArg})
${entityListVar(eVar, LANG)}.each { |item| puts item.data_get }`
    : primaryOp
    ? `# Entity ops return the ENTITY (raises on error);
# data_get reads its mock record.
${eVar} = client.${eName}.${primaryOp}(${testCallArg})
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

### Use test mode

Create a mock client for unit testing — no server required${seedSentence}:

\`\`\`ruby
client = ${testCtor}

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
