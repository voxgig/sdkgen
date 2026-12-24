
import {
  cmp, camelify,
  Content, Fragment, OP_SUFFIX,
  entityClassName, entityCollection, opActions, opTypeName, opTypeShape,
} from '@voxgig/sdkgen'


import { jsonify } from '@voxgig/struct'

import { jsQuote, tsRequestTypes } from './Language_ts'

import { formatJSONSrc, formatJson } from './utility_ts'


const EntityOperation = cmp(function Operation(props: any) {
  const { model } = props.ctx$
  const { ff, opname, entity, entrep } = props

  let { indent } = props

  indent = indent.substring(2)
  if ('' == indent) {
    indent = undefined
  }

  const entop = entity.op[opname]

  const cls = entityClassName(entity, entityCollection(model))
  const typeName = opTypeName(entity.Name, opname)
  const argType = tsRequestTypes(entity, opname, entityCollection(model)).join(' | ')
  const arg = 'Match' === OP_SUFFIX[opname] ? 'reqmatch' : 'reqdata'
  const answer = `Promise<${cls}${'list' === opname ? '[]' : ''}>`
  const carried = opTypeShape(entity, opname).items
    .filter((it: any) => null != it.wire && !it.optional).map((it: any) => jsQuote(it.name)).join(' | ')
  // Omit drops every named member of a type with an index signature.
  const uncarried = 0 === opActions(entop).length ? `Omit<${typeName}, ${carried}>` :
    `{ [K in keyof ${typeName} as Exclude<K, ${carried}>]: ${typeName}[K] }`

  Fragment({
    from: ff + '/Entity' + camelify(opname) + 'Op.fragment.ts',
    eject: ['// EJECT-START', '// EJECT-END'],
    indent,
    replace: {
      ...entrep,
      SdkName: model.const.Name,
      EntityName: entity.Name,
      [opTypeName('EntityName', opname)]: '' === carried ? argType : 'any',
      entityname: entity.name,

      // The CLASS token. Operations resolve to the entity instance, so their
      // declared return type must name the class — `Promise<PlanetEntity>`,
      // not `Promise<Planet>` (the data interface). A signature that says
      // the data type while the call resolves to an entity is a lie the
      // compiler cannot catch; see AGENTS.md.
      EntyClass: cls,

      '#CallHeaders': ({ indent }: any) => '' === carried ? undefined :
        Content({ indent }, `// The headers of the call's own control argument may hold what it requires.
${opname}(this: any, ${arg}: ${uncarried} | undefined, ctrl: Control): ${answer}
${opname}(this: any, ${arg}?: ${argType}, ctrl?: Control): ${answer}
`),

      "['POINTS']": formatJson(entop.points, { margin: 6 }).trim(),
      '#Feature-Hook': ({ name, indent }: any) =>
        Content({ indent }, `
fres = featureHook(ctx, '${name}')
if (fres instanceof Promise) { await fres }
`)

    }
  })
})


export {
  EntityOperation
}
