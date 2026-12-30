
import {
  cmp, Content, isAuthActive, credentialIds, pickExampleEntity, envLocalAt, cdTarget, fact,
  directRoute, stringLiteral, clientPairs, optionPath, ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { csVarName, csOptionMap, testExample } from './utility_csharp'

import { LANG, csharpAccessor } from './Language_csharp'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // A required credential, read as the quick start reads it.
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const fetchOptions = clientPairs(model, target, LANG, [
    ...credentialIds(model).slice(0, 2).map((id, at) => [id, [ENVVAR.apikey, ENVVAR.secret][at]])
      .filter(([id]) => required.includes(optionPath(model, id) as string))
      .map(([id, env]) => [id, `Environment.GetEnvironmentVariable("${env}")`] as [string, any]),
    ['base', '"http://localhost:8080"'],
    ['system.fetch', 'mockFetch'],
  ])

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  const eVar = exampleEntity ? csVarName(exampleEntity.name) : 'entity'
  const opMethod = primaryOp ? primaryOp.charAt(0).toUpperCase() + primaryOp.slice(1) : ''
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `// List returns a list of entities, one per mock record; it raises on error.
var ${eVar}List = (List<object?>)client.${csharpAccessor(eName)}().List(${test.arg})!;
foreach (var ${eVar}Item in ${eVar}List)
{
    Console.WriteLine(StructUtils.Jsonify(((IEntity)${eVar}Item!).Data()));
}`
    : primaryOp
    ? `// Entity ops return the entity; they raise on error.
var ${eVar} = (IEntity)client.${csharpAccessor(eName)}().${opMethod}(${test.arg})!;
// Data() reads the entity's mock record
Console.WriteLine(StructUtils.Jsonify(${eVar}.Data()));`
    : `var result = client.Direct(new Dictionary<string, object?>
{
    ["path"] = "/api/resource",
    ["method"] = "GET",
});
Console.WriteLine(result);`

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

\`\`\`csharp
var result = client.Direct(new Dictionary<string, object?>
{
    ["path"] = ${lit(dx.path)},
    ["method"] = "${dx.method}",
    ["params"] = new Dictionary<string, object?> { [${lit(dx.param)}] = "example" },
});

if (Equals(result["ok"], true))
{
    Console.WriteLine(result["status"]);  // 200
    Console.WriteLine(result["data"]);    // response body
}
else
{
    // A non-2xx response carries status + data (the error body); a
    // transport-level failure carries err instead. Only one is present, so
    // read both with TryGetValue rather than indexing a key that may be absent.
    result.TryGetValue("status", out var status);
    result.TryGetValue("err", out var err);
    Console.WriteLine($"{status} {err}");
}
\`\`\`

### Prepare a request without sending it

\`\`\`csharp
// Prepare() returns the fetch definition and raises on error.
var fetchdef = client.Prepare(new Dictionary<string, object?>
{
    ["path"] = ${lit(dx.path)},
    ["method"] = "${dx.method}",
    ["params"] = new Dictionary<string, object?> { [${lit(dx.param)}] = "example" },
});

Console.WriteLine(fetchdef["url"]);
Console.WriteLine(fetchdef["method"]);
Console.WriteLine(fetchdef["headers"]);
\`\`\`

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`csharp
var client = ${test.client};

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own delegate:

\`\`\`csharp
Func<string, Dictionary<string, object?>, Dictionary<string, object?>> mockFetch =
    (url, init) => new Dictionary<string, object?>
    {
        ["status"] = 200,
        ["statusText"] = "OK",
        ["headers"] = new Dictionary<string, object?>(),
        ["json"] = (Func<object?>)(() => new Dictionary<string, object?> { ["id"] = "mock01" }),
    };

var client = new ${model.const.Name}SDK(${csOptionMap(fetchOptions)});
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}dotnet test
\`\`\`

`)

})


export {
  ReadmeHowto
}
