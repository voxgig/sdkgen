
import { cmp, Content, envName, entityIdField, opRequestShape, entityCollection, exampleVarName, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { elixirLit, elixirListArgs, elixirString } from './utility_elixir'

import { LANG, elixirAccessor } from './Language_elixir'


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { ctx$: { model } } = props

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`"apikey" => System.get_env("${envName(model)}_APIKEY")`] : []),
    ...(showSecret ? [`"secret" => System.get_env("${envName(model)}_SECRET")`] : []),
    ...(0 === svars.length ? [] : [`"server" => %{` +
      svars.map((v: any) => `"${v.name}" => "<${v.name}>"`).join(', ') + `}`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${Name}.new()`
    : `${Name}.new(H.deep(%{${ctorFields.join(', ')}}))`

  Content(`\`\`\`elixir
alias ${Name}.Helpers, as: H

sdk = ${ctor}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = exampleVarName(exampleEntity.name, LANG)
    const eCall = elixirAccessor(exampleEntity, entityCollection(model))
    const opnames = entityOps(exampleEntity)
    const idF = entityIdField(exampleEntity)

    Content(`${eVar} = ${Name}.${eCall}(sdk)
`)

    if (opnames.includes('list')) {
      Content(`
# List all ${entityItemsPhrase(eName)} (a list of entities, one per record; raises on error)
${entityListVar(eVar, LANG)} = ${Name}.Entity.${eName}.list(${eVar}${elixirListArgs(exampleEntity, Name)})
for i <- 0..(Voxgig.Struct.size(${entityListVar(eVar, LANG)}) - 1)//1 do
  IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(Voxgig.Struct.getelem(${entityListVar(eVar, LANG)}, i))))
end
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      // No required match keys (a singleton endpoint like /current) means no
      // second argument at all — `load(ent, )` is a syntax error, and
      // reqmatch defaults to nil, so load/1 is the correct call.
      const loadArgs = 0 < loadItems.length
        ? `${eVar}, H.deep(%{${loadItems.map((it: any) =>
          `${elixirString(it.name)} => ${elixirLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')}})`
        : eVar
      Content(`
# Load a specific ${eName.toLowerCase()} (returns the entity, raises on error)
${eVar} = ${Name}.Entity.${eName}.load(${loadArgs})
IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(${eVar})))
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
