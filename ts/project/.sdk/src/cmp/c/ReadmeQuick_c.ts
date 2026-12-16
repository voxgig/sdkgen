
import { cmp, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityDataIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList, entityListVar, hasParamAncestors } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { cIdent, cVarName, cListMatch, cString } from './utility_c'

import { LANG } from './Language_c'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const ident = cIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain
  // (relations.ancestors), an active load op, and a required non-id load
  // param to demonstrate (the parent key, e.g. page_id).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    hasParamAncestors(e) &&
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
    ...(showKey ? [`"apikey", v_str(getenv("${envName(model)}_APIKEY"))`] : []),
    ...(showSecret ? [`"secret", v_str(getenv("${envName(model)}_SECRET"))`] : []),
    ...(0 === svars.length ? [] : [`"server", cmap(${svars.length}, ` +
      svars.map((v: any) => `"${v.name}", v_str("<${v.name}>")`).join(', ') + `)`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${ident}_sdk_new(NULL, &err)`
    : `${ident}_sdk_new(cmap(${ctorFields.length},${ctorFields.map((f: string) => '\n    ' + f).join(',')}), &err)`

  // A type-correct C expression constructing a voxgig struct Value.
  const cLit = (type: any, placeholder: string = 'example'): string => {
    const k = canonScalarKey(type)
    if ('NULL' === k) return 'v_null()'
    if ('INTEGER' === k || 'NUMBER' === k) return 'v_num(1)'
    if ('BOOLEAN' === k) return 'v_bool(true)'
    if ('ARRAY' === k) return 'v_list()'
    if ('OBJECT' === k) return 'v_map()'
    return `v_str(${cString(placeholder)})`
  }

  // cmap(...) for a set of pairs, or NULL when empty.
  const cmapExpr = (pairs: string[]): string =>
    pairs.length ? `cmap(${pairs.length}, ${pairs.join(', ')})` : 'NULL'

  Content(`### ${++step}. Create a client

\`\`\`c
#include <stdio.h>
#include <stdlib.h>
#include "core/api.h"

PNError* err = NULL;
${model.const.Name}SDK* client = ${ctor};
if (NULL == client) {
    fprintf(stderr, "%s\\n", err->msg);
    exit(1);
}
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    const evar = cVarName(exampleEntity.name)
    const acc = `${ident}_${evar}`
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: `idF` is the entity's id-like MATCH field name, or
    // null. `dataIdF` is the id on the RETURNED record's data type.
    const idF = entityIdField(exampleEntity)
    const dataIdF = entityDataIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list()\` returns a \`NULL\`-terminated array of entities, one per record,
and sets \`*err\` on failure — check \`err\` after the call. \`vt->data\`
reads an entity's record.

\`\`\`c
Entity* ${evar} = ${acc}(client, NULL);
Entity** ${entityListVar(evar, LANG)} = ${evar}->vt->list(${evar}, ${cListMatch(exampleEntity)}, NULL, &err);
if (err) {
    fprintf(stderr, "list failed: %s\\n", err->msg);
} else {
    for (size_t i = 0; ${entityListVar(evar, LANG)}[i]; i++) {
        printf("%s\\n", voxgig_to_json(${entityListVar(evar, LANG)}[i]->vt->data(${entityListVar(evar, LANG)}[i], NULL)));
    }
}
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = cVarName(nestedEntity.name)
      const neAcc = `${ident}_${neVar}`

      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = cmapExpr(neRequired.map((it: any) =>
        `${cString(it.name)}, ${cLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)}`))

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\` returns the entity and sets \`*err\` on failure; \`vt->data\` reads
its record.

\`\`\`c
Entity* ${neVar} = ${neAcc}(client, NULL);
Entity* loaded = ${neVar}->vt->load(${neVar}, ${neMatch}, NULL, &err);
if (err) {
    fprintf(stderr, "load failed: %s\\n", err->msg);
} else {
    printf("%s\\n", voxgig_to_json(loaded->vt->data(loaded, NULL)));
}
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = cmapExpr(loadRequired.map((it: any) =>
        `${cString(it.name)}, ${cLit(it.type,
          it.name === idF ? 'example_id' : 'example_' + it.name)}`))
      const acquire = opnames.includes('list')
        ? ''
        : `Entity* ${evar} = ${acc}(client, NULL);\n`

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\` returns the entity and sets \`*err\` on failure; \`vt->data\` reads
its record.

\`\`\`c
${acquire}Entity* loaded = ${evar}->vt->load(${evar}, ${loadArg}, NULL, &err);
if (err) {
    fprintf(stderr, "load failed: %s\\n", err->msg);
} else {
    printf("%s\\n", voxgig_to_json(loaded->vt->data(loaded, NULL)));
}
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
      return chosen.map((it: any) => `${cString(it.name)}, ${cLit(it.type, 'example_' + it.name)}`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    // The id VALUE for an update/remove match: `created_id`, read off the
    // created entity's record, when its data type carries the id AND a create
    // ran; otherwise a type-correct literal.
    const readsId = null != dataIdF && opnames.includes('create')
    const idValueFor = (opname: string): string => readsId
      ? 'created_id'
      : cLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      const acquire = (opnames.includes('list') || opnames.includes('load'))
        ? ''
        : `Entity* ${evar} = ${acc}(client, NULL);\n`
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`c
${acquire}`)
      if (opnames.includes('create')) {
        const idLine = readsId && ['update', 'patch', 'remove'].some((op: string) =>
          opnames.includes(op) && sendsId(exampleEntity, op, idF))
          ? `voxgig_value* created_id = created
    ? getp(created->vt->data(created, NULL), ${cString(dataIdF)}) : v_undef();
`
          : ''
        Content(`// Create — returns the created entity, or NULL with *err set
Entity* created = ${evar}->vt->create(${evar}, ${cmapExpr(examplePairs('create'))}, NULL, &err);
${idLine}
`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`${cString(idF)}, ${idValueFor('update')}`] : []).concat(examplePairs('update'))
        Content(`// Update
${evar}->vt->update(${evar}, ${cmapExpr(updatePairs)}, NULL, &err);

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`${cString(idF)}, ${idValueFor('patch')}`] : []).concat(examplePairs('patch'))
        Content(`// Patch — sends only the fields given
${evar}->vt->patch(${evar}, ${cmapExpr(patchPairs)}, NULL, &err);

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `${cString(it.name)}, ${idValueFor('remove')}`
            : `${cString(it.name)}, ${cLit(it.type, 'example_' + it.name)}`)
        Content(`// Remove
${evar}->vt->remove(${evar}, ${cmapExpr(removePairs)}, NULL, &err);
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
