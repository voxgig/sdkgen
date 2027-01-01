
import * as Path from 'node:path'

import {
  cmp, each, camelify, names,
  File, Content, Folder, Fragment, Line, FeatureHook, Slot,
  entityClassName, entityCollection, entitySlots, entitySession, linkedSlotOptions,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_js'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, disambiguated when it would clash with another entity's
  // data-type name. The class file name and the Main require path both use this.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/js/fragment/')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slotOptions = linkedSlotOptions(model, target)
  const slots = entitySlots(entity, slotOptions)
  const session = entitySession(entity, slotOptions)
  const parts = 'parts' === session?.dialect
  // The class of the record that completes an upload in parts, which send() resolves to.
  const answers = null != session && 'complete' in session ? session.complete : undefined
  const sentCls = null == answers?.entity ? cls :
    entityClassName({ name: answers.entity, Name: answers.accessor }, entityColl)
  const slotDefs = Object.fromEntries(slots.map(({ name, ...def }: any) => [name, def]))
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const slotDoc = 0 === named.length ? '' :
    '@param {' + named.map((name: string) => JSON.stringify(name)).join(' | ') + '} ' +
    (named.length < slots.length ? '[slot]' : 'slot')

  Folder({ name: 'src/entity' }, () => {

    File({ name: cls + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['#' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ? '' : ({ indent }: any) => {
              EntityOperation({ ff, opname, indent, entity, entrep })
            }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.js',
        replace: {
          ...entrep,
          entityname: entity.name,
          SdkName: model.const.Name,
          EntityName: entity.Name,

          // Class token decoupled from the EntityName data-type token in
          // Entity.fragment.js so the class can be renamed independently.
          EntyClass: cls,

          '#BinaryImport': ({ indent }: any) => 0 === slots.length ? undefined :
            Content({ indent }, `const { BinaryHandle } = require('../utility/codec/HandleCodec')

const BINARY_SLOTS = ${JSON.stringify(slotDefs, null, 2)}
`),

          '#BinarySlot': ({ indent }: any) => 0 === slots.length ? undefined :
            Content({ indent }, `/**
 * An entity's bytes never enter its data: they are reached by slot.${'' === slotDoc ? '' : '\n * ' + slotDoc}
 * @returns {BinaryHandle}
 */
binary(${'' === slotDoc ? '' : 'slot'}) {
  return new BinaryHandle(this, BINARY_SLOTS${'' === slotDoc ? '' : ', slot'})
}
`),

          '#SessionDriver': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `/**
${parts ?
` * An upload in parts: send() moves a whole source in numbered parts, each by an
 * operation of the API, and then completes the upload.` :
` * An upload session: send() moves a whole source through the entity's own
 * operations, from the offset the server holds.`}
 * @returns {Promise<${cls === sentCls ? cls : `import('./${sentCls}').${sentCls}`}>}
 */
send(source, opts, ctrl) {
  return this._binarySession().send(source, opts, ctrl)
}

/**
 * What resumes this session in another process: plain data, and a capability.
 */
token() {
  return this._binarySession().token()
}

resume(token) {
  return this._binarySession().resume(token)
}

_binarySession() {
  const feature = this._client && this._client._binary
  if (null == feature) {
    throw this._entctx.error('binary_feature_inactive', 'Entity "${entity.name}" is an upload ' +
      'session: send(), token() and resume() need the binary feature.')
  }
  return feature.session(this, ${JSON.stringify(parts ? { dialect: session?.dialect } : session)})
}
`),

          '#Feature-Hook': ({ name, indent }: any) =>
            Content({ indent }, `
fres = featureHook(ctx, '${name}')
if (fres instanceof Promise) { await fres }
`.trim()),

          ...opfrags,
        }
      })

    })
  })
})



export {
  Entity
}
