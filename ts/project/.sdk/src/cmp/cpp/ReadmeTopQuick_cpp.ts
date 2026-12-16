
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { cppVarName, cppListMatch, cppEscape } from './utility_cpp'

import { LANG } from './Language_cpp'


// A type-correct C++ literal for a param.
function cppLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'Value(nullptr)'
  if ('INTEGER' === k || 'NUMBER' === k) return 'Value(1)'
  if ('BOOLEAN' === k) return 'Value(true)'
  if ('ARRAY' === k) return 'vlist()'
  if ('OBJECT' === k) return 'vmap()'
  return `Value("${cppEscape(placeholder)}")`
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const Name = model.const.Name
  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`{"apikey", Value(apikey ? apikey : "")},`] : []),
    ...(showSecret ? [`{"secret", Value(secret ? secret : "")},`] : []),
    ...(0 === svars.length ? [] : [`{"server", vmap({` +
      svars.map((v: any) => `{"${v.name}", Value("<${v.name}>")}`).join(', ') + `})},`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `auto client = ${Name}SDK::create();`
    : (showKey ? `const char* apikey = std::getenv("${envName(model)}_APIKEY");\n` : '') +
      (showSecret ? `const char* secret = std::getenv("${envName(model)}_SECRET");\n` : '') +
      `auto client = std::make_shared<${Name}SDK>(vmap({${ctorFields.map((f: string) => '\n    ' + f).join('')}\n}));`
  const ctorIncludes = showKey
    ? `#include <cstdlib>
#include "core/sdk.hpp"`
    : `#include "core/sdk.hpp"`

  Content(`\`\`\`cpp
${ctorIncludes}

using namespace sdk;

${ctor}

`)

  if (exampleEntity) {
    const acc = cppVarName(exampleEntity.name)
    const eVar = acc
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(nom(exampleEntity, 'Name'))} (one entity per record, throws on error)
std::vector<SdkEntityPtr> ${entityListVar(eVar, LANG)} = client->${acc}()->list(${cppListMatch(exampleEntity)}, Value::undef());
for (const auto& ${eVar} : ${entityListVar(eVar, LANG)}) {
  std::cout << Struct::jsonify(${eVar}->data()) << std::endl;
}
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params).
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `vmap({${loadItems.map((it: any) =>
          `{"${cppEscape(it.name)}", ${cppLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}}`).join(', ')}})`
        : 'Value::undef()'
      Content(`
// Load a specific ${acc} (returns the entity, throws on error)
SdkEntityPtr ${eVar} = client->${acc}()->load(${loadArg}, Value::undef());
std::cout << Struct::jsonify(${eVar}->data()) << std::endl;
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
