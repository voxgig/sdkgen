
import { cmp, Content, envName, opRequestShape, entityIdField, entityDataIdField, entityOps, elixirAccessor, entityCollection, exampleVarName, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { elixirLit, elixirListArgs, elixirString } from './utility_elixir'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { ctx$: { model } } = props
  let step = 0

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain, an active
  // load op, and a required non-id load param to demonstrate (the parent key).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    e.relations && e.relations.ancestors && 0 < e.relations.ancestors.length &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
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

  Content(`### ${++step}. Create a client

\`\`\`elixir
alias ${Name}.Helpers, as: H

sdk = ${ctor}
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    const eVar = exampleVarName(exampleEntity.name, 'elixir')
    const eCall = elixirAccessor(exampleEntity, entityCollection(model))
    const opnames = entityOps(exampleEntity)
    const idF = entityIdField(exampleEntity)
    const dataIdF = entityDataIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list/2\` returns a \`Voxgig.Struct\` list of entities, one per record, and
raises on error; \`Voxgig.Struct.getelem/2\` reads an item, and \`data_get/1\`
an entity's record.

\`\`\`elixir
try do
  ${eVar} = ${Name}.${eCall}(sdk)
  ${entityListVar(eVar, 'elixir')} = ${Name}.Entity.${eName}.list(${eVar}${elixirListArgs(exampleEntity, Name)})
  for i <- 0..(Voxgig.Struct.size(${entityListVar(eVar, 'elixir')}) - 1)//1 do
    IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(Voxgig.Struct.getelem(${entityListVar(eVar, 'elixir')}, i))))
  end
rescue
  err -> IO.puts("list failed: " <> inspect(err))
end
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = exampleVarName(nestedEntity.name, 'elixir')
      const neCall = elixirAccessor(nestedEntity, entityCollection(model))

      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `${elixirString(it.name)} => ${elixirLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)}`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load/2\` returns the entity and raises on error; \`data_get/1\` reads its
record.

\`\`\`elixir
try do
  ${neVar} = ${Name}.${neCall}(sdk)
  ${neVar} = ${Name}.Entity.${neName}.load(${neVar}, H.deep(%{${neMatch.join(', ')}}))
  IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${neName}.data_get(${neVar})))
rescue
  err -> IO.puts("load failed: " <> inspect(err))
end
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `H.deep(%{${loadRequired.map((it: any) =>
          `${elixirString(it.name)} => ${elixirLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')}})`
        : 'H.deep(%{})'

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load/2\` returns the entity and raises on error; \`data_get/1\` reads its
record.

\`\`\`elixir
try do
  ${eVar} = ${Name}.${eCall}(sdk)
  ${eVar} = ${Name}.Entity.${eName}.load(${eVar}, ${loadArg})
  IO.puts(Voxgig.Struct.jsonify(${Name}.Entity.${eName}.data_get(${eVar})))
rescue
  err -> IO.puts("load failed: " <> inspect(err))
end
\`\`\`

`)
    }

    // Model-driven example fields: derive the create/update body from the op
    // shape so the docs reference REAL writable fields.
    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `${elixirString(it.name)} => ${elixirLit(it.type, 'example_' + it.name)}`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    const idValueFor = (opname: string): string => (null != dataIdF && opnames.includes('create'))
      ? `Voxgig.Struct.getprop(${Name}.Entity.${eName}.data_get(created), ${elixirString(dataIdF)})`
      : elixirLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`elixir
${eVar} = ${Name}.${eCall}(sdk)

`)
      if (opnames.includes('create')) {
        Content(`# Create — returns the created entity
created = ${Name}.Entity.${eName}.create(${eVar}, H.deep(%{${examplePairs('create').join(', ')}}))

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`${elixirString(idF)} => ${idValueFor('update')}`] : []).concat(examplePairs('update'))
        Content(`# Update
${Name}.Entity.${eName}.update(${eVar}, H.deep(%{${updatePairs.join(', ')}}))

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`${elixirString(idF)} => ${idValueFor('patch')}`] : []).concat(examplePairs('patch'))
        Content(`# Patch — sends only the fields given
${Name}.Entity.${eName}.patch(${eVar}, H.deep(%{${patchPairs.join(', ')}}))

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `${elixirString(it.name)} => ${idValueFor('remove')}`
            : `${elixirString(it.name)} => ${elixirLit(it.type, 'example_' + it.name)}`)
        Content(`# Remove
${Name}.Entity.${eName}.remove(${eVar}${removePairs.length ? `, H.deep(%{${removePairs.join(', ')}})` : ''})
`)
      }
      Content(`\`\`\`

`)
    }
  }
})


export {
  ReadmeQuick
}
