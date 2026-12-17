
import { cmp, Content, credentialIds, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, cdTarget, directRoute, fact, stringLiteral, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { scalaVarName, scalaLit, scalaOptionPuts } from './utility_scala'

import { LANG, javaMapItems, javaMapOf } from './Language_scala'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // A required credential, read as the quick start reads it. Map.of refuses
  // the null an unset variable reads as, so a block holding one is a map.
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const fetchOptions = optionPairs(model, [
    ...credentialIds(model).slice(0, 2).map((id, at) => [id, [ENVVAR.apikey, ENVVAR.secret][at]])
      .filter(([id]) => required.includes(optionPath(model, id) as string))
      .map(([id, env]) => [id, `System.getenv("${env}")`] as [string, any]),
    ['base', '"http://localhost:8080"'],
    ['system.fetch', 'mockFetch'],
  ])
  const fetchPuts = scalaOptionPuts(fetchOptions, 'options', ['options', 'client', 'mockFetch'],
    (block) => !JSON.stringify(block).includes('System.getenv('))

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eVar = exampleEntity ? scalaVarName(exampleEntity.name) : 'entity'
  const accessor = exampleEntity ? scalaVarName(exampleEntity.name) : 'entity'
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
        `${JSON.stringify(it.name)}, ${it.name === idF ? '"test01"' : scalaLit(it.type)}`), 'java.util.')
      : 'null'
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = javaMapItems(requiredItems(exampleEntity, 'list'))
    testArg = javaMapOf(chosen.map((it: any) =>
      `${JSON.stringify(it.name)}, ${scalaLit(it.type)}`), 'java.util.')
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = javaMapItems(requestExampleItems(exampleEntity, primaryOp))
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = javaMapOf(chosen.map((it: any) =>
      `${JSON.stringify(it.name)}, ${scalaLit(it.type)}`), 'java.util.')
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = 'list' === primaryOp
    ? `// list returns a list of entities, one per mock record; it raises on error.
val ${eVar}List = client.${accessor}(null).list(${testArg}, null).asInstanceOf[java.util.List[SdkEntity]]
${eVar}List.forEach(${eVar}Item => println(${eVar}Item.data()))`
    : primaryOp
    ? `// Entity ops return the entity; they raise on error.
val ${eVar} = client.${accessor}(null).${primaryOp}(${testArg}, null).asInstanceOf[SdkEntity]
// data() reads the entity's mock record
println(${eVar}.data())`
    : `val result = client.direct(java.util.Map.of(
    "path", "/api/resource",
    "method", "GET"))
println(result)`

  Content(`### Make a direct HTTP request

For endpoints not covered by entity methods:

\`\`\`scala
val result = client.direct(java.util.Map.of(
    "path", ${lit(dx.path)},
    "method", "${dx.method}",
    "params", java.util.Map.of(${lit(dx.param)}, "example")))

if (java.lang.Boolean.TRUE == result.get("ok")) {
    println(result.get("status"))  // 200
    println(result.get("data"))    // response body
}
else {
    // A non-2xx response carries status + data (the error body); a
    // transport-level failure carries err instead. Only one is present, so
    // read both — an absent key simply reads as null.
    println("status=" + result.get("status") + " err=" + result.get("err"))
}
\`\`\`

### Prepare a request without sending it

\`\`\`scala
// prepare() returns the fetch definition and raises on error.
val fetchdef = client.prepare(java.util.Map.of(
    "path", ${lit(dx.path)},
    "method", "${dx.method}",
    "params", java.util.Map.of(${lit(dx.param)}, "example")))

println(fetchdef.get("url"))
println(fetchdef.get("method"))
println(fetchdef.get("headers"))
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`scala
val client = ${SDK}.testSDK(null, null)

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own \`BiFunction\`:

\`\`\`scala
val mockFetch: java.util.function.BiFunction[String, java.util.Map[String, Object], Object] =
    (url, init) => {
        val res = new java.util.LinkedHashMap[String, Object]()
        res.put("status", java.lang.Integer.valueOf(200))
        res.put("statusText", "OK")
        res.put("headers", new java.util.LinkedHashMap[String, Object]())
        res.put("json", (() => java.util.Map.of("id", "mock01")): java.util.function.Supplier[Object])
        res
    }

val options = new java.util.LinkedHashMap[String, Object]()
${fetchPuts}val client = new ${SDK}(options)
\`\`\`

### Run the test suite

The generated suite runs offline, against the mock transport. This SDK
has no live tests.

\`\`\`bash
${cdTarget(target)}make test
\`\`\`

`)

})


export {
  ReadmeHowto
}
