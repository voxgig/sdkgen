
import { cmp, each, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityDataIdField, entityOps, safeVarName, exampleVarName, listMatchArg, matchExampleItems, requiredItems, litString, requestExampleItems, sendsId, fact, seriesList, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    e.relations && e.relations.ancestors && 0 < e.relations.ancestors.length &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret

  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const pyServerField = 0 === svars.length ? '' :
    `\n    "server": {` +
    svars.map((v: any) => `\n        "${v.name}": "<${v.name}>",`).join('') +
    `\n    },`

  const apikeyImport = showKey ? `import os\n` : ''
  const ctor = showKey
    ? `${model.const.Name}SDK({\n    "apikey": os.environ.get("${envName(model)}_APIKEY"),${showSecret ? `\n    "secret": os.environ.get("${envName(model)}_SECRET"),` : ''}${pyServerField}\n})`
    : ('' === pyServerField
      ? `${model.const.Name}SDK()`
      : `${model.const.Name}SDK({${pyServerField}\n})`)

  Content(`### ${++step}. Create a client

\`\`\`python
${apikeyImport}from ${model.const.Name.toLowerCase()}_sdk import ${model.const.Name}SDK

client = ${ctor}
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    // Sanitise the local variable name — an entity whose lowercased name is a
    // Python keyword (e.g. `class`) would otherwise emit uncompilable code.
    const eVar = exampleVarName(eName.toLowerCase(), 'py')
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: `idF` is the entity's id-like MATCH field name, or
    // null when it has none (a response-wrapped spec). `dataIdF` is the id on
    // the RETURNED record's data type — an entity can key its match on an id it
    // does not carry as data, so indexing `created["id"]` when the data type has
    // none is wrong (and would KeyError at runtime).
    const idF = entityIdField(exampleEntity)
    const dataIdF = entityDataIdField(exampleEntity)

    // A type-correct, executable Python literal for a param: numeric/boolean/
    // array/object params render a typed literal; strings render the quoted
    // placeholder (the doc test EXECUTES these blocks, so a comment
    // placeholder would not parse).
    const pyLit = (type: any, placeholder: string = 'example'): string => {
      const k = canonScalarKey(type)
      if ('NULL' === k) return 'None'
      if ('INTEGER' === k || 'NUMBER' === k) return '1'
      if ('BOOLEAN' === k) return 'True'
      if ('ARRAY' === k) return '[]'
      if ('OBJECT' === k) return '{}'
      return litString('py', placeholder)
    }

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list()\` returns a \`list\` of entities, one per record, and raises on
error; an entity's \`data_get()\` reads its record (a \`dict\`).

\`\`\`python
try:
    ${entityListVar(eVar, 'py')} = client.${eName}().list(${listMatchArg('py', exampleEntity)})
    for ${eVar} in ${entityListVar(eVar, 'py')}:
        print(${eVar}.data_get())
except Exception as err:
    print(f"list failed: {err}")
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = exampleVarName(neName.toLowerCase(), 'py')

      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `${litString('py', it.name)}: ${pyLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)}`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\` returns the ENTITY — call data_get() for the record — and raises on error.

\`\`\`python
try:
    ${neVar} = client.${neName}().load({${neMatch.join(', ')}})
    print(${neVar}.data_get())
except Exception as err:
    print(f"load failed: {err}")
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `{${loadRequired.map((it: any) =>
          `${litString('py', it.name)}: ${pyLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')}}`
        : ''

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\` returns the ENTITY — call data_get() for the record — and raises on error.

\`\`\`python
try:
    ${eVar} = client.${eName}().load(${loadArg})
    print(${eVar}.data_get())
except Exception as err:
    print(f"load failed: {err}")
\`\`\`

`)
    }

    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `${litString('py', it.name)}: ${pyLit(it.type, 'example_' + it.name)}`)
    }

    // The id VALUE for an update/remove match: taken off the returned `created`
    // record only when its data type carries the id AND a create ran; otherwise
    // a type-correct literal.
    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    const idValueFor = (opname: string): string => (null != dataIdF && opnames.includes('create'))
      ? `created.data_get()[${litString('py', dataIdF)}]`
      : pyLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`python
`)
      if (opnames.includes('create')) {
        Content(`# Create — returns the ENTITY (call data_get() for the record)
created = client.${eName}().create({${examplePairs('create').join(', ')}})

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`${litString('py', idF)}: ${idValueFor('update')}`] : []).concat(examplePairs('update'))
        const fromCreated = null != dataIdF && opnames.includes('create')
        Content(`# Update${fromCreated ? " — the created entity's record holds its id" : ''}
client.${eName}().update({${updatePairs.join(', ')}})

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`${litString('py', idF)}: ${idValueFor('patch')}`] : []).concat(examplePairs('patch'))
        Content(`# Patch — sends only the fields given
client.${eName}().patch({${patchPairs.join(', ')}})

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `${litString('py', it.name)}: ${idValueFor('remove')}`
            : `${litString('py', it.name)}: ${pyLit(it.type, 'example_' + it.name)}`)
        Content(`# Remove
client.${eName}().remove(${removePairs.length ? `{${removePairs.join(', ')}}` : ''})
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
