
import { cmp, Content, entityIdField, pickExampleEntity, entityCollection, exampleVarName, requiredItems, matchExampleItems, requestExampleItems, cdTarget, directRoute, entityListVar, fact, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { elixirLit, elixirOptions, elixirString } from './utility_elixir'

import { LANG, elixirAccessor } from './Language_elixir'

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
    .map(([id, env]) => [id, `System.get_env("${env}")`])
  const fetchClient = `${model.const.Name}.new(H.deep(${elixirOptions(optionPairs(model, [...credential,
    ['base', '"http://localhost:8080"'], ['system.fetch', 'mock_fetch']]), '')}))`

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  const eVar = exampleEntity ? exampleVarName(exampleEntity.name, LANG) : 'entity'
  const eCall = exampleEntity ? elixirAccessor(exampleEntity, entityCollection(model)) : 'entity'
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = 'H.deep(%{})'
  if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = `H.deep(%{${items.map((it: any) =>
      `${elixirString(it.name)} => ${it.name === idF ? '"test01"' : elixirLit(it.type)}`).join(', ')}})`
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = requiredItems(exampleEntity, 'list')
    testArg = `H.deep(%{${chosen.map((it: any) => `${elixirString(it.name)} => ${elixirLit(it.type)}`).join(', ')}})`
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = `H.deep(%{${chosen.map((it: any) => `${elixirString(it.name)} => ${elixirLit(it.type)}`).join(', ')}})`
  }

  const testModeExample = primaryOp
    ? `# Entity ops return the entity${'list' === primaryOp ? ', and list one per record' : ''} (raise on error).
${eVar} = ${Name}.${eCall}(sdk)
${'list' === primaryOp
  ? `${entityListVar(eVar, LANG)} = ${Name}.Entity.${eName}.list(${eVar}, ${testArg})
for i <- 0..(Voxgig.Struct.size(${entityListVar(eVar, LANG)}) - 1)//1 do
  IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(Voxgig.Struct.getelem(${entityListVar(eVar, LANG)}, i))))
end`
  : `${eVar} = ${Name}.Entity.${eName}.${primaryOp}(${eVar}, ${testArg})
IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(${eVar})))`}`
    : `result = ${Name}.direct(sdk, H.deep(%{"path" => "/api/resource", "method" => "GET"}))
IO.inspect(result)`

  Content(`### Make a direct HTTP request

For endpoints not covered by entity operations. \`direct/2\` never raises —
it returns a result node you branch on with \`Voxgig.Struct.getprop/2\`:

\`\`\`elixir
alias Voxgig.Struct, as: S
alias ${Name}.Helpers, as: H

result = ${Name}.direct(sdk, H.deep(%{
  "path" => ${lit(dx.path)},
  "method" => "${dx.method}",
  "params" => %{${lit(dx.param)} => "example"}
}))

if S.getprop(result, "ok") do
  IO.inspect(S.getprop(result, "status"))  # 200
  IO.inspect(S.getprop(result, "data"))    # response body
else
  # A non-2xx response carries status + data (the error body); a
  # transport-level failure carries err instead.
  IO.inspect(S.getprop(result, "err"))
end
\`\`\`

### Prepare a request without sending it

\`\`\`elixir
alias ${Name}.Helpers, as: H

# prepare/2 returns the fetch definition and raises on error.
fetchdef = ${Name}.prepare(sdk, H.deep(%{
  "path" => ${lit(dx.path)},
  "method" => "${dx.method}",
  "params" => %{${lit(dx.param)} => "example"}
}))

IO.inspect(Voxgig.Struct.getprop(fetchdef, "url"))
IO.inspect(Voxgig.Struct.getprop(fetchdef, "method"))
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`elixir
alias ${Name}.Helpers, as: H

sdk = ${Name}.test()

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own function. It receives \`(url,
fetchdef)\` and returns a \`{response, error}\` tuple:

\`\`\`elixir
alias Voxgig.Struct, as: S
alias ${Name}.Helpers, as: H

mock_fetch = fn _url, _fetchdef ->
  response = H.deep(%{
    "status" => 200,
    "statusText" => "OK",
    "headers" => %{},
    "json" => fn -> %{"id" => "mock01"} end
  })
  {response, nil}
end

sdk = ${fetchClient}
\`\`\`

### Run the test suite

The generated suite runs offline, against the mock transport. This SDK
has no live tests.

\`\`\`bash
${cdTarget(target)}mix test
\`\`\`

`)

})


export {
  ReadmeHowto
}
