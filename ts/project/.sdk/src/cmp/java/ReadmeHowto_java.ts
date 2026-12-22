
import { cmp, Content, isAuthActive, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, envLocalAt, cdTarget, fact, directRoute, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { javaVarName, javaLit, javaOptionPuts } from './utility_java'

import { LANG, javaMapItems, javaMapOf } from './Language_java'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // A required credential, read as the quick start reads it. Map.of refuses
  // the null an unset variable reads as, so a block holding one is a map.
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const fetchOptions = optionPairs(model, [
    ...[[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
      .filter(([id]) => null != id && required.includes(optionPath(model, id) as string))
      .map(([id, env]) => [id, `System.getenv("${env}")`] as [string, any]),
    ['base', '"http://localhost:8080"'],
    ['system.fetch', 'mockFetch'],
  ])
  const fetchPuts = javaOptionPuts(fetchOptions, 'options', ['options', 'client', 'mockFetch'],
    (block) => !JSON.stringify(block).includes('System.getenv('))

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eVar = exampleEntity ? javaVarName(exampleEntity.name) : 'entity'
  const accessor = exampleEntity ? javaVarName(exampleEntity.name) : 'entity'
  // Model-driven id key: null when the entity has no id-like field, so a
  // match op takes an empty match.
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'null'
  if (exampleEntity && isMatchOp) {
    const items = javaMapItems(matchExampleItems(exampleEntity, primaryOp, idF))
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? javaMapOf(items.map((it: any) =>
        `${JSON.stringify(it.name)}, ${it.name === idF ? '"test01"' : javaLit(it.type)}`))
      : 'null'
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = javaMapItems(requiredItems(exampleEntity, 'list'))
    testArg = javaMapOf(chosen.map((it: any) =>
      `${JSON.stringify(it.name)}, ${javaLit(it.type)}`))
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = javaMapItems(requestExampleItems(exampleEntity, primaryOp))
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = javaMapOf(chosen.map((it: any) =>
      `${JSON.stringify(it.name)}, ${javaLit(it.type)}`))
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `// list returns a list of entities, one per mock record; it raises on error.
List<?> ${eVar}List = (List<?>) client.${accessor}(null).list(${testArg}, null);
for (Object ${eVar}Item : ${eVar}List) {
    System.out.println(((SdkEntity) ${eVar}Item).data());
}`
    : primaryOp
    ? `// Entity ops return the entity; they raise on error.
SdkEntity ${eVar} = (SdkEntity) client.${accessor}(null).${primaryOp}(${testArg}, null);
// data() reads the entity's mock record
System.out.println(${eVar}.data());`
    : `Map<String, Object> result = client.direct(Map.of(
    "path", "/api/resource",
    "method", "GET"));
System.out.println(result);`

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

\`\`\`java
Map<String, Object> result = client.direct(Map.of(
    "path", ${lit(dx.path)},
    "method", "${dx.method}",
    "params", Map.of(${lit(dx.param)}, "example")));

if (Boolean.TRUE.equals(result.get("ok"))) {
    System.out.println(result.get("status"));  // 200
    System.out.println(result.get("data"));    // response body
}
else {
    // A non-2xx response carries status + data (the error body); a
    // transport-level failure carries err instead. Only one is present, so
    // read both — an absent key simply reads as null.
    System.out.println(result.get("status") + " " + result.get("err"));
}
\`\`\`

### Prepare a request without sending it

\`\`\`java
// prepare() returns the fetch definition and raises on error.
Map<String, Object> fetchdef = client.prepare(Map.of(
    "path", ${lit(dx.path)},
    "method", "${dx.method}",
    "params", Map.of(${lit(dx.param)}, "example")));

System.out.println(fetchdef.get("url"));
System.out.println(fetchdef.get("method"));
System.out.println(fetchdef.get("headers"));
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`java
${SDK} client = ${SDK}.testSDK(null, null);

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own \`BiFunction\`:

\`\`\`java
java.util.function.BiFunction<String, Map<String, Object>, Object> mockFetch =
    (url, init) -> {
        Map<String, Object> res = new java.util.LinkedHashMap<>();
        res.put("status", 200);
        res.put("statusText", "OK");
        res.put("headers", new java.util.LinkedHashMap<String, Object>());
        res.put("json", (java.util.function.Supplier<Object>) () ->
            Map.of("id", "mock01"));
        return res;
    };

Map<String, Object> options = new java.util.LinkedHashMap<>();
${fetchPuts}${SDK} client = new ${SDK}(options);
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}mvn test
\`\`\`

`)

})


export {
  ReadmeHowto
}
