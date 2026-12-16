
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { cIdent, cVarName, cListMatch, cString } from './utility_c'

import { LANG } from './Language_c'


// A type-correct C expression constructing a voxgig struct Value for a param.
// Strings render the quoted placeholder; numeric/boolean/array/object render a
// typed builder call.
function cLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'v_null()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'v_num(1)'
  if ('BOOLEAN' === k) return 'v_bool(true)'
  if ('ARRAY' === k) return 'v_list()'
  if ('OBJECT' === k) return 'v_map()'
  return `v_str(${cString(placeholder)})`
}


function cmapExpr(pairs: string[]): string {
  return pairs.length ? `cmap(${pairs.length}, ${pairs.join(', ')})` : 'NULL'
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const ident = cIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`"apikey", v_str(getenv("${envName(model)}_APIKEY"))`] : []),
    ...(showSecret ? [`"secret", v_str(getenv("${envName(model)}_SECRET"))`] : []),
    ...(0 === svars.length ? [] : [`"server", cmap(${svars.length}, ` +
      svars.map((v: any) => `"${v.name}", v_str("<${v.name}>")`).join(', ') + `)`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${ident}_sdk_new(NULL, &err)`
    : `${ident}_sdk_new(cmap(${ctorFields.length},${ctorFields.map((f: string) => '\n    ' + f).join(',')}), &err)`

  Content(`\`\`\`c
#include <stdio.h>
#include <stdlib.h>
#include "core/api.h"

PNError* err = NULL;
${model.const.Name}SDK* client = ${ctor};
if (NULL == client) {
    fprintf(stderr, "%s\\n", err->msg);
    exit(1);
}

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const evar = cVarName(exampleEntity.name)
    const acc = `${ident}_${evar}`
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes no match argument.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`Entity* ${evar} = ${acc}(client, NULL);

// List all ${entityItemsPhrase(eName)} (one entity per record, sets *err on failure)
Entity** ${entityListVar(evar, LANG)} = ${evar}->vt->list(${evar}, ${cListMatch(exampleEntity)}, NULL, &err);
for (size_t i = 0; ${entityListVar(evar, LANG)} && ${entityListVar(evar, LANG)}[i]; i++) {
    printf("%s\\n", voxgig_to_json(${entityListVar(evar, LANG)}[i]->vt->data(${entityListVar(evar, LANG)}[i], NULL)));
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
      const loadArg = cmapExpr(loadItems.map((it: any) =>
        `${cString(it.name)}, ${cLit(it.type,
          it.name === idF ? 'example_id' : 'example_' + it.name)}`))
      const acquire = opnames.includes('list')
        ? ''
        : `Entity* ${evar} = ${acc}(client, NULL);\n`
      Content(`
${acquire}// Load a specific ${eName.toLowerCase()} (returns the entity, sets *err on failure)
Entity* loaded = ${evar}->vt->load(${evar}, ${loadArg}, NULL, &err);
if (loaded) {
    printf("%s\\n", voxgig_to_json(loaded->vt->data(loaded, NULL)));
}
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
