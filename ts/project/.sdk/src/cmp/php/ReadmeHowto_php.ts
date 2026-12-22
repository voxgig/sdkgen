
import { cmp, Content, isAuthActive, canonScalarKey, entityIdField, pickExampleEntity, seededList, litPair, matchExampleItems, requestExampleItems, envLocalAt, cdTarget, fact, directRoute, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import { KIT, getModelPath, nom } from '@voxgig/apidef'

import { phpOptionArray } from './utility_php'
import { LANG, phpEntityAccessor } from './Language_php'

const lit = (text: any): string => stringLiteral(LANG, String(text))



function phpLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k || 'OBJECT' === k) return '[]'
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
    .map(([id, env]) => [id, `getenv("${env}")`])
  const fetchClient = `new ${model.const.Name}SDK(${phpOptionArray(optionPairs(model, [...credential,
    ['base', '"http://localhost:8080"'], ['system.fetch', '$mock_fetch']]), '')})`

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`. primaryOp is null
  // only when NO entity exposes any op (a direct()-only SDK).
  // Prefer records that the offline store can seed and look up by ID.
  // An ID-less singleton has no key for the mock transport to resolve.
  const seedable = Object.fromEntries(Object.entries(entity).filter(
    ([, value]: any) => entityIdField(value) && Object.keys(value.op || {}).length))
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(
    Object.keys(seedable).length ? seedable : entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  // Model-driven id key (null when the entity has none); the seed is keyed by model name.
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  const listed = exampleEntity && 'list' === primaryOp
    ? seededList(LANG, exampleEntity, idF, 'test01') : null
  const seedSentence = idF
    ? '. Seed fixture\ndata via the `entity` option so offline calls resolve without a live server'
    : ''
  const record = idF ? (listed ? listed.record : [litPair(LANG, idF, '"test01"')]).join(', ') : ''
  const testCtor = idF
    ? `${model.const.Name}SDK::test([\n    "entity" => ["${exampleEntity.name}" => ["test01" => [${record}]]],\n])`
    : `${model.const.Name}SDK::test()`
  let testCallArg = ''
  if (listed) {
    testCallArg = 0 < listed.call.length ? `[${listed.call.join(', ')}]` : ''
  } else if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testCallArg = 0 < items.length
      ? `[${items.map((it: any) => litPair(LANG, it.name, it.name === idF ? '"test01"' : phpLit(it.type))).join(', ')}]`
      : ''
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testCallArg = `[${chosen.map((it: any) => litPair(LANG, it.name, phpLit(it.type))).join(', ')}]`
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = primaryOp
    ? `// ${primaryOp === 'list' ? 'list() returns entity instances' : 'Entity ops return the ENTITY'} (throws on error);
// call data_get() for the mock record.
$${eName.toLowerCase()} = $client->${phpEntityAccessor(eName)}()->${primaryOp}(${testCallArg});
print_r(${primaryOp === 'list' ? `array_map(fn($item) => $item->data_get(), $${eName.toLowerCase()})` : `$${eName.toLowerCase()}->data_get()`});`
    : `$result = $client->direct(["path" => "/api/resource", "method" => "GET"]);
print_r($result);`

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

\`\`\`php
// direct() is the raw-HTTP escape hatch: it returns a result array
// (it does not throw). Branch on $result["ok"].
$result = $client->direct([
    "path" => ${lit(dx.path)},
    "method" => "${dx.method}",
    "params" => [${lit(dx.param)} => "example"],
]);

if ($result["ok"]) {
    echo $result["status"];  // 200
    print_r($result["data"]);  // response body
} else {
    // On an HTTP error status there is no err (only a transport failure sets
    // it), so fall back to the status code.
    $err = $result["err"] ?? null;
    echo "Error: " . ($err ? $err->getMessage() : "HTTP " . $result["status"]);
}
\`\`\`

### Prepare a request without sending it

\`\`\`php
// prepare() throws on error and returns the fetch definition.
$fetchdef = $client->prepare([
    "path" => ${lit(dx.path)},
    "method" => "${dx.method}",
    "params" => [${lit(dx.param)} => "example"],
]);

echo $fetchdef["url"];
echo $fetchdef["method"];
print_r($fetchdef["headers"]);
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required${seedSentence}:

\`\`\`php
$client = ${testCtor};

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own function:

\`\`\`php
$mock_fetch = function ($url, $init) {
    return [
        [
            "status" => 200,
            "statusText" => "OK",
            "headers" => [],
            "json" => function () { return ["id" => "mock01"]; },
        ],
        null,
    ];
};

$client = ${fetchClient};
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}./vendor/bin/phpunit test/
\`\`\`

`)

})


export {
  ReadmeHowto
}
