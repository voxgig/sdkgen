
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { cIdent, cListMatch, cString, quickClient } from './utility_c'

import { LANG, cEntityName } from './Language_c'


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

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, ident, showKey, showSecret)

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
    const evar = cEntityName(exampleEntity.name)
    const acc = `${ident}_${evar}`
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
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

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const { v, factory, arg } = exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF })
      Content(`Entity* ${v} = ${factory};

// ${entityOpPhrase(primary, eName.toLowerCase())} (sets *err on failure)
${v}->vt->${primary}(${v}, ${arg}, NULL, &err);
if (NULL == err) {
    printf("%s\\n", voxgig_to_json(${v}->vt->data(${v}, NULL)));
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
