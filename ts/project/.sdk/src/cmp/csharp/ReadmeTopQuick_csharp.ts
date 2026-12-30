
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { csVarName, csListMatch, csStringLiteral, quickClient, quickOptions } from './utility_csharp'

import { LANG, csharpAccessor } from './Language_csharp'


// A type-correct C# literal for a param: numeric/boolean/array/object params
// render a typed literal; strings render the quoted placeholder. The SDK's
// loose object model means all values live in Dictionary<string, object?>.
function csLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'null'
  if ('INTEGER' === k) return '1L'
  if ('NUMBER' === k) return '1.0'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return 'new List<object?>()'
  if ('OBJECT' === k) return 'new Dictionary<string, object?>()'
  return csStringLiteral(placeholder)
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, quickOptions(model, target, showKey, showSecret))

  const shown = null != exampleEntity && null != entityPrimaryOp(exampleEntity)

  Content(`\`\`\`csharp
using ${model.const.Name}Sdk;
${shown ? 'using Voxgig.Struct;\n' : ''}
var client = ${ctor};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    // Sanitise the local variable name — an entity whose camelCased name is a
    // C# keyword gets a trailing underscore (csVarName) so the snippet compiles.
    const eVar = csVarName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (a list of entities, one per record, as object?; raises on error)
var ${eVar}List = (List<object?>)client.${csharpAccessor(eName)}().List(${csListMatch(exampleEntity)})!;
foreach (var ${eVar}Item in ${eVar}List)
{
    Console.WriteLine(StructUtils.Jsonify(((IEntity)${eVar}Item!).Data()));
}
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
        ? `new Dictionary<string, object?> {${loadItems.map((it: any) =>
          ` [${csStringLiteral(it.name)}] = ${csLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(',')} }`
        : 'null'
      Content(`
// Load a specific ${eName.toLowerCase()} (returns the entity, raises on error)
var ${eVar} = (IEntity)client.${csharpAccessor(eName)}().Load(${loadArg})!;
Console.WriteLine(StructUtils.Jsonify(${eVar}.Data()));
`)
    }

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const { v, factory, arg } = exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF })
      Content(`// ${entityOpPhrase(primary, eName.toLowerCase())} (returns the entity, raises on error)
var ${v} = (IEntity)${factory}.${primary.charAt(0).toUpperCase() + primary.slice(1)}(${arg})!;
Console.WriteLine(StructUtils.Jsonify(${v}.Data()));
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
