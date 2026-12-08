
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { csVarName, csListMatch, csStringLiteral } from './utility_csharp'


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

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`["apikey"] = Environment.GetEnvironmentVariable("${envName(model)}_APIKEY"),`] : []),
    ...(showSecret ? [`["secret"] = Environment.GetEnvironmentVariable("${envName(model)}_SECRET"),`] : []),
    ...(0 === svars.length ? [] : [`["server"] = new Dictionary<string, object?>\n    {` +
      svars.map((v: any) => `\n        ["${v.name}"] = "<${v.name}>",`).join('') + `\n    },`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `new ${model.const.Name}SDK()`
    : `new ${model.const.Name}SDK(new Dictionary<string, object?>\n{${ctorFields.map((f: string) => '\n    ' + f).join('')}\n})`

  const shown = null != exampleEntity &&
    ['list', 'load'].some((op: string) => entityOps(exampleEntity).includes(op))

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
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (a list of entities, one per record, as object?; raises on error)
var ${eVar}List = (List<object?>)client.${eName}().List(${csListMatch(exampleEntity)})!;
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
var ${eVar} = (IEntity)client.${eName}().Load(${loadArg})!;
Console.WriteLine(StructUtils.Jsonify(${eVar}.Data()));
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
