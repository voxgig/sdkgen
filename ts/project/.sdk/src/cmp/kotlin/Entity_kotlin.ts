
import * as Path from 'node:path'

import {
  cmp, camelify, names,
  File, Content, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { kotlinPackage } from './utility_kotlin'
import { EntityOperation } from './EntityOperation_kotlin'


const str = (v: any) => null == v ? 'null' : JSON.stringify(v).replace(/\$/g, '\\$')


// The operations that hand out links to a slot's bytes, by direction.
function slotLinks(link: any, handle: string): string {
  const defs = Object.keys(link).sort().map((way) => '        ' + str(way) + ' to ' + handle + '.LinkDef(' +
    [str(link[way].op), str(link[way].action), null == link[way].session ? 'null' :
      'listOf(' + link[way].session.map(str).join(', ') + ')'].join(', ') + ')')
  return 'mapOf(\n' + defs.join(',\n') + ')'
}


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const kotlinpackage = kotlinPackage(model)

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, but disambiguated (e.g. `<Name>EntityClient`) when it
  // would clash with another entity's data-type name.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/kotlin/fragment/')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slotOptions = linkedSlotOptions(model, target)
  const slots = entitySlots(entity, slotOptions)
  const handle = kotlinpackage + '.utility.codec.HandleCodec'
  const named = slots.filter((slot: any) => '' !== slot.name)
  const binarySlot = 0 === slots.length ? '' : `  // An entity's bytes never enter its data: they are reached by slot.
  companion object {
${named.map((slot: any) => '    const val BINARY_' +
    slot.name.replace(/[^A-Za-z0-9]+/g, '_').toUpperCase() + ' = ' + str(slot.name) + '\n').join('')}
    private val BINARY_SLOTS: Map<String, ${handle}.SlotDef> = mapOf(
${slots.map((slot: any) => '      ' + str(slot.name) + ' to ' + handle + '.SlotDef(' +
    [slot.action, slot.read, slot.write].map(str).join(', ') + (null == (slot.max ?? slot.link) ? '' :
      ', ' + (null == slot.max ? 'null' : slot.max + 'L') +
      (null == slot.link ? '' : ', ' + slotLinks(slot.link, handle))) + ')').join(',\n')},
    )
  }
${named.length < slots.length ? `
  fun binary(): ${handle}.BinaryHandle =
    ${handle}.BinaryHandle(this, this.entctx, BINARY_SLOTS, "")
` : ''}${0 < named.length ? `
  fun binary(slot: String): ${handle}.BinaryHandle =
    ${handle}.BinaryHandle(this, this.entctx, BINARY_SLOTS, slot)
` : ''}`

  // An upload session's send(), token() and resume(), through the feature.
  const session = entitySession(entity, slotOptions)
  const parts = 'parts' === session?.dialect
  const classOf = (op: any) => entityClassName({ name: op.entity, Name: op.accessor }, entityColl)
  // The class of the record that completes an upload in parts, which send() answers.
  const answers = null != session && 'complete' in session ? session.complete : undefined
  const sentCls = null == answers?.entity ? cls : classOf(answers)
  // The other entities whose operations the upload runs.
  const others = Object.fromEntries((null == session || !('part' in session) ? [] :
    [session.part, session.complete, session.held]).filter((op) => null != op?.entity)
    .map((op: any) => [op.entity, classOf(op)]))
  const delegate = kotlinpackage + '.core.BinaryDelegate'
  const sessionDriver = null == session ? '' : `  private val binarySessionDef: Map<String, Any?> = mapOf(
${Object.entries(parts ? { dialect: session.dialect } : session)
    .map(([k, v]: [string, any]) => '    ' + str(k) + ' to ' + str(v)).join(',\n')},
  )

${parts ?
`  // An upload in parts: send() moves a whole source in numbered parts, each by an
  // operation of the API, and then completes the upload.` :
`  // An upload session: send() moves a whole source through the entity's own
  // operations, from the offset the server holds.`}
  override fun send(source: Any?, opts: Map<String, Any?>?, ctrl: Map<String, Any?>?): ${sentCls} =
    binarySession().sessionSend(this, this.entctx, this.binarySessionDef, source, opts, ctrl) as ${sentCls}

  // What resumes this session in another process: plain data, and a capability.
  override fun token(): Map<String, Any?> =
    binarySession().sessionToken(this, this.entctx, this.binarySessionDef)

  override fun resume(token: Any?): ${cls} =
    binarySession().sessionResume(this, this.entctx, this.binarySessionDef, token) as ${cls}

  private fun binarySession(): ${delegate} = this.client.binaryFeature
    ?: throw this.entctx.makeError("binary_feature_inactive", "Entity \\"${entity.name}\\" is an " +
      "upload session: send(), token() and resume() need the binary feature.")
${0 === Object.keys(others).length ? '' : `
  // A new instance of an entity whose operation the upload runs.
  override fun sessionEntity(name: String): ${kotlinpackage}.core.SdkEntity? = when (name) {
${Object.keys(others).sort().map((name) => '    ' + str(name) + ' -> ' + others[name] +
    '(this.client, null)\n').join('')}    else -> null
  }
`}`

  // Entity classes go to the entity/ folder.
  Folder({ name: 'entity' }, () => {

    File({ name: cls + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['// #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                Content({ indent }, `  override fun ${opname}(req: MutableMap<String, Any?>?, ctrl: MutableMap<String, Any?>?): Any? {
    throw Helpers.unsupportedOp("${opname}", this.name)
  }
`)
              } :
              ({ indent }: any) => {
                EntityOperation({ ff, opname, indent, entity, entrep, kotlinpackage, cls })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.kt',
        replace: {
          ...entrep,
          KOTLINPACKAGE: kotlinpackage,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          // Class tokens are decoupled from the EntityName data-type token so
          // the class can be renamed independently.
          EntyClass: cls,

          SessionImplements: null == session ? '' : ', ' + delegate + '.SessionEntity',

          '// #SessionDriver': ({ indent }: any) =>
            '' === sessionDriver ? undefined : Content({ indent }, sessionDriver),

          '// #BinarySlot': ({ indent }: any) =>
            '' === binarySlot ? undefined : Content({ indent }, binarySlot),

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `utility.featureHook(ctx, "${name}")`),

          ...opfrags,
        }
      })

    })
  })
})



export {
  Entity
}
