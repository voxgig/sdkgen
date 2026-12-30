
import {
  cmp, Content, isAuthActive, pickExampleEntity, envLocalAt, cdTarget, fact, directRoute,
  stringLiteral, credentialIds, clientPairs, optionPath, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import { KIT, getModelPath, nom } from '@voxgig/apidef'

import { phpOptionArray, testExample } from './utility_php'
import { LANG, phpEntityAccessor } from './Language_php'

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
    .map(([id, env]) => [id, `getenv("${env}")`])
  const fetchClient = `new ${model.const.Name}SDK(${phpOptionArray(clientPairs(model, target, LANG, [...credential,
    ['base', '"http://localhost:8080"'], ['system.fetch', '$mock_fetch']]), '')})`

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity like Cloudsmith's `Abort`. primaryOp is null
  // only when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = primaryOp
    ? `// ${primaryOp === 'list' ? 'list() returns entity instances' : 'Entity ops return the ENTITY'} (throws on error);
// call data_get() for the mock record.
$${eName.toLowerCase()} = $client->${phpEntityAccessor(eName)}()->${primaryOp}(${test.arg});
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

  if (graphqlApi(model)) {
    ReadmeHowtoGraphql({ target })
  }
  else {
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

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`php
$client = ${test.client};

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
