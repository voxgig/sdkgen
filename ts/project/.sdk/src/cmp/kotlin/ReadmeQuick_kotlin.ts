
import { cmp, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { kotlinVarName, kotlinPackage, kotlinListMatch, kotlinString } from './utility_kotlin'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const SDK = model.const.Name + 'SDK'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain
  // (relations.ancestors), an active load op, and a required non-id load
  // param to demonstrate (the parent key, e.g. page_id).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    e.relations && e.relations.ancestors && 0 < e.relations.ancestors.length &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  // A type-correct Kotlin literal for a param — the loose object model means
  // all values live in a MutableMap<String, Any?>.
  const kotlinLit = (type: any, placeholder: string = 'example'): string => {
    const k = canonScalarKey(type)
    if ('NULL' === k) return 'null'
    if ('INTEGER' === k) return '1L'
    if ('NUMBER' === k) return '1.0'
    if ('BOOLEAN' === k) return 'true'
    if ('ARRAY' === k) return 'listOf<Any?>()'
    if ('OBJECT' === k) return 'mapOf<String, Any?>()'
    return kotlinString(placeholder)
  }

  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`"apikey" to System.getenv("${envName(model)}_APIKEY"),`] : []),
    ...(showSecret ? [`"secret" to System.getenv("${envName(model)}_SECRET"),`] : []),
    ...(0 === svars.length ? [] : [`"server" to mutableMapOf<String, Any?>(` +
      svars.map((v: any) => `"${v.name}" to "<${v.name}>"`).join(', ') + `),`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${SDK}()`
    : `${SDK}(mutableMapOf<String, Any?>(${ctorFields.map((f: string) => '\n    ' + f).join('')}\n))`

  Content(`### ${++step}. Create a client

\`\`\`kotlin
import ${kotlinPackage(model)}.core.${SDK}
import ${kotlinPackage(model)}.core.SdkEntity

val client = ${ctor}
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    // Sanitise the local variable name — a camelCased Kotlin keyword gets a
    // trailing underscore (kotlinVarName) so the snippet compiles.
    const eVar = kotlinVarName(exampleEntity.name)
    const accessor = kotlinVarName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: `idF` is the entity's id-like MATCH field name, or
    // null when it has none.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list(null, null)\` returns a list of entities, one per record (as \`Any?\`),
and raises on error; an entity's \`data()\` reads its record.

\`\`\`kotlin
try {
    val ${eVar}List = client.${accessor}(null).list(${kotlinListMatch(exampleEntity)}, null) as List<*>
    for (${eVar}Item in ${eVar}List) {
        println((${eVar}Item as SdkEntity).data())
    }
}
catch (err: RuntimeException) {
    println("list failed: " + err.message)
}
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = kotlinVarName(nestedEntity.name)
      const neAccessor = kotlinVarName(nestedEntity.name)

      // Model-driven match: every REQUIRED load-match key. Parent keys (e.g.
      // page_id) first, the entity's own id last.
      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `${kotlinString(it.name)} to ${kotlinLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)}`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\` returns the ENTITY — call data() for the record — and raises on error.

\`\`\`kotlin
try {
    val ${neVar} = client.${neAccessor}(null).load(mutableMapOf<String, Any?>(${neMatch.join(', ')}), null) as SdkEntity
    println(${neVar}.data())
}
catch (err: RuntimeException) {
    println("load failed: " + err.message)
}
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params).
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `mutableMapOf<String, Any?>(${loadRequired.map((it: any) =>
          `${kotlinString(it.name)} to ${kotlinLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')})`
        : 'null'

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\` returns the ENTITY — call data() for the record — and raises on error.

\`\`\`kotlin
try {
    val ${eVar} = client.${accessor}(null).load(${loadArg}, null) as SdkEntity
    println(${eVar}.data())
}
catch (err: RuntimeException) {
    println("load failed: " + err.message)
}
\`\`\`

`)
    }

    // Model-driven example fields: derive the create/update body from the op
    // shape (opRequestShape) so the docs reference REAL writable fields.
    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `${kotlinString(it.name)} to ${kotlinLit(it.type, 'example_' + it.name)}`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`kotlin
`)
      if (opnames.includes('create')) {
        Content(`// Create — returns the ENTITY (call data() for the record)
val created = client.${accessor}(null).create(mutableMapOf<String, Any?>(${examplePairs('create').join(', ')}), null)

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`${kotlinString(idF)} to ${kotlinLit(idParamType('update'), 'example_id')}`] : [])
          .concat(examplePairs('update'))
        Content(`// Update${sendsId(exampleEntity, 'update', idF) ? ' — supply the id in the match/data' : ''}
client.${accessor}(null).update(mutableMapOf<String, Any?>(${updatePairs.join(', ')}), null)

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`${kotlinString(idF)} to ${kotlinLit(idParamType('patch'), 'example_id')}`] : [])
          .concat(examplePairs('patch'))
        Content(`// Patch — sends only the fields given
client.${accessor}(null).patch(mutableMapOf<String, Any?>(${patchPairs.join(', ')}), null)

`)
      }
      if (opnames.includes('remove')) {
        // Every REQUIRED remove-match key: the id plus parent keys like page_id.
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `${kotlinString(it.name)} to ${kotlinLit(idParamType('remove'), 'example_id')}`
            : `${kotlinString(it.name)} to ${kotlinLit(it.type, 'example_' + it.name)}`)
        Content(`// Remove
client.${accessor}(null).remove(${removePairs.length ? `mutableMapOf<String, Any?>(${removePairs.join(', ')})` : 'null'}, null)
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
