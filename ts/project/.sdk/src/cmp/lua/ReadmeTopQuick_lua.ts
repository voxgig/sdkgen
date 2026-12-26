
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, safeVarName, exampleVarName, listMatchArg, matchExampleItems, litString, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, primaryOpCall } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { LANG, luaKey } from './Language_lua'
import { quickClient } from './utility_lua'


// A type-correct, executable Lua literal for a param: numeric/boolean/table
// params render a typed literal; strings render the quoted placeholder (the
// doc test EXECUTES this block, so a comment placeholder would break it).
function luaLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k || 'OBJECT' === k) return '{}'
  return litString(LANG, placeholder)
}



const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret)

  const shown = null != exampleEntity && null != entityPrimaryOp(exampleEntity)

  Content(`\`\`\`lua
local sdk = require("${model.name}_sdk")
${shown ? 'local json = require("dkjson")\n' : ''}
local client = ${ctor}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    // Sanitise the local variable name — an entity whose lowercased name is a
    // Lua keyword (e.g. `end`) would otherwise emit uncompilable code.
    const eVar = exampleVarName(eName.toLowerCase(), LANG)
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`-- List all ${entityItemsPhrase(eName)} (an array of entities, one per record; err on failure)
local ${entityListVar(eVar, LANG)}, err = client:${eName}():list(${listMatchArg(LANG, exampleEntity)})
if err then error(err) end
for _, ${eVar} in ipairs(${entityListVar(eVar, LANG)}) do
  print(json.encode(${eVar}:data_get()))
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
      const loadArg = 0 < loadItems.length
        ? `{ ${loadItems.map((it: any) =>
          `${luaKey(it.name)} = ${luaLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')} }`
        : ''
      Content(`
-- Load a specific ${eName.toLowerCase()} (returns the entity; err on failure)
local ${eVar}, err = client:${eName}():load(${loadArg})
if err then error(err) end
print(json.encode(${eVar}:data_get()))
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const call = primaryOpCall(LANG, eName, eVar, primary, idF, exampleEntity)
      Content(`-- ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity; err on failure)
local ${call.resultVar}, err = ${call.expr}
if err then error(err) end
print(json.encode(${call.resultVar}:data_get()))
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
