
import { cmp, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { swiftVarName, swiftListMatch, swiftString } from './utility_swift'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const SDK = model.const.Name + 'SDK'
  const MODULE = model.const.Name + 'Sdk'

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

  // A type-correct Swift `Value` literal for a param — the loose object model
  // means all values live in a `VMap` of `Value`.
  const swiftLit = (type: any, placeholder: string = 'example'): string => {
    const k = canonScalarKey(type)
    if ('NULL' === k) return '.null'
    if ('INTEGER' === k) return '.int(1)'
    if ('NUMBER' === k) return '.double(1.0)'
    if ('BOOLEAN' === k) return '.bool(true)'
    if ('ARRAY' === k) return '.list([])'
    if ('OBJECT' === k) return '.map(VMap())'
    return `.string(${swiftString(placeholder)})`
  }

  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorLines = [
    ...(showKey ? [`options.entries["apikey"] = .string(\n    ProcessInfo.processInfo.environment["${envName(model)}_APIKEY"] ?? "")`] : []),
    ...(showSecret ? [`options.entries["secret"] = .string(\n    ProcessInfo.processInfo.environment["${envName(model)}_SECRET"] ?? "")`] : []),
    ...(0 === svars.length ? [] : ['let server = VMap()',
      ...svars.map((v: any) => `server.entries["${v.name}"] = .string("<${v.name}>")`),
      'options.entries["server"] = .map(server)']),
  ]
  const ctor = 0 === ctorLines.length
    ? `let client = ${SDK}()`
    : ['let options = VMap()', ...ctorLines, `let client = ${SDK}(options)`].join('\n')

  Content(`### ${++step}. Create a client

\`\`\`swift
import ${MODULE}
${showKey ? 'import Foundation\n' : ''}
${ctor}
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    const eVar = swiftVarName(exampleEntity.name)
    const accessor = exampleEntity.Name
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: `idF` is the entity's id-like MATCH field name, or
    // null when it has none.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list(nil, nil)\` returns a \`Value\` list of entities, one per record, and
throws on error; \`asNative as? Entity\` unwraps an item, and its \`data()\`
reads the record.

\`\`\`swift
do {
    let ${eVar}List = try client.${accessor}().list(${swiftListMatch(exampleEntity)}, nil)
    for ${eVar}Item in ${eVar}List.asList?.items ?? [] {
        if let ${eVar}Entity = ${eVar}Item.asNative as? Entity {
            print(${eVar}Entity.data())
        }
    }
}
catch {
    print("list failed: \\(error)")
}
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = swiftVarName(nestedEntity.name)
      const neAccessor = nestedEntity.Name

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
        `(${swiftString(it.name)}, ${swiftLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)})`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\` returns the ENTITY — call data() for the record — and throws on error.

\`\`\`swift
do {
    let ${neVar} = try client.${neAccessor}().load(VMap([${neMatch.join(', ')}]), nil)
    if let ${neVar}Entity = ${neVar}.asNative as? Entity {
        print(${neVar}Entity.data())
    }
}
catch {
    print("load failed: \\(error)")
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
        ? `VMap([${loadRequired.map((it: any) =>
          `(${swiftString(it.name)}, ${swiftLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)})`).join(', ')}])`
        : 'nil'

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\` returns the ENTITY — call data() for the record — and throws on error.

\`\`\`swift
do {
    let ${eVar} = try client.${accessor}().load(${loadArg}, nil)
    if let ${eVar}Entity = ${eVar}.asNative as? Entity {
        print(${eVar}Entity.data())
    }
}
catch {
    print("load failed: \\(error)")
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
      return chosen.map((it: any) => `(${swiftString(it.name)}, ${swiftLit(it.type, 'example_' + it.name)})`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`swift
`)
      if (opnames.includes('create')) {
        Content(`// Create — returns the ENTITY (call data() for the record)
let created = try client.${accessor}().create(VMap([${examplePairs('create').join(', ')}]), nil)

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`(${swiftString(idF)}, ${swiftLit(idParamType('update'), 'example_id')})`] : [])
          .concat(examplePairs('update'))
        Content(`// Update${sendsId(exampleEntity, 'update', idF) ? ' — supply the id in the match/data' : ''}
_ = try client.${accessor}().update(VMap([${updatePairs.join(', ')}]), nil)

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`(${swiftString(idF)}, ${swiftLit(idParamType('patch'), 'example_id')})`] : [])
          .concat(examplePairs('patch'))
        Content(`// Patch — sends only the fields given
_ = try client.${accessor}().patch(VMap([${patchPairs.join(', ')}]), nil)

`)
      }
      if (opnames.includes('remove')) {
        // Every REQUIRED remove-match key: the id plus parent keys like page_id.
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `(${swiftString(it.name)}, ${swiftLit(idParamType('remove'), 'example_id')})`
            : `(${swiftString(it.name)}, ${swiftLit(it.type, 'example_' + it.name)})`)
        Content(`// Remove
_ = try client.${accessor}().remove(${removePairs.length ? `VMap([${removePairs.join(', ')}])` : 'nil'}, nil)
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
