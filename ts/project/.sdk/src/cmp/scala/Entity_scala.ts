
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

import { scalaPackage } from './utility_scala'
import { EntityOperation } from './EntityOperation_scala'


const lit = (v: any) => null == v ? 'null' : JSON.stringify(String(v))


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const scalapackage = scalaPackage(model)

  // Collision-free entity CLASS name.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/scala/fragment/')

  const slotOptions = linkedSlotOptions(model, target)

  const binary = binarySlotSource(scalapackage, cls, entitySlots(entity, slotOptions))

  const session = sessionSource(scalapackage, cls, entity.name, entitySession(entity, slotOptions),
    (op: any) => entityClassName({ name: op.entity, Name: op.accessor }, entityColl))

  // Entity classes go to the entity/ folder.
  Folder({ name: 'entity' }, () => {

    File({ name: cls + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      // For each CRUD op: if the spec defines it, splice in the real
      // implementation. Otherwise emit a stub that satisfies the SdkEntity
      // contract (so the package compiles) but errors at runtime.
      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['// #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                Content({ indent }, `  override def ${opname}(req: java.util.Map[String, Object], ctrl: java.util.Map[String, Object]): Object =
    throw Helpers.unsupportedOp("${opname}", this.name)
`)
              } :
              ({ indent }: any) => {
                EntityOperation({ ff, opname, indent, entity, entrep, scalapackage, cls })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.scala',
        replace: {
          ...entrep,
          SCALAPACKAGE: scalapackage,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          // Class tokens are decoupled from the EntityName data-type token.
          EntyClass: cls,

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `utility.featureHook(ctx, "${name}")`),

          '// #BinarySlot': ({ indent }: any) => null == binary ? undefined :
            Content({ indent }, binary.method),

          '// #BinaryTable': ({ indent }: any) => null == binary ? undefined :
            Content({ indent }, binary.table),

          '// #SessionDriver': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, session),

          ', client0, entopts0) {': ', client0, entopts0)' +
            (null == session ? '' : ' with ' + scalapackage + '.core.BinarySessionEntity') + ' {',

          ...opfrags,
        }
      })

    })
  })
})


// A slot name as a constant identifier: its alphanumeric runs, capitalised.
function slotConst(name: string, taken: string[]): string {
  const base = name.split(/[^A-Za-z0-9]+/).filter((p) => '' !== p)
    .map((p) => p.charAt(0).toUpperCase() + p.slice(1)).join('')
  const ident = /^[0-9]/.test(base) ? 'Slot' + base : '' === base ? 'Slot' : base
  let out = ident
  for (let i = 2; taken.includes(out); i++) out = ident + i
  taken.push(out)
  return out
}


// The operations that hand out links to a slot's bytes, by direction.
function slotLinks(link: any, pkg: string): string {
  return 'java.util.Map.of(' + Object.keys(link).sort().map((way) => lit(way) + ', ' +
    pkg + '.utility.BinaryLinkDef(' + [lit(link[way].op), lit(link[way].action),
      null == link[way].session ? 'null' :
        'java.util.List.of(' + link[way].session.map(lit).join(', ') + ')'].join(', ') + ')')
    .join(',\n      ') + ')'
}


// The entity's binary slots, by name; "" is its own bytes, reached with no name.
function binarySlotSource(pkg: string, cls: string, slots: any[]):
  { method: string, table: string } | undefined {
  if (0 === slots.length) return undefined

  const rows = slots.map((slot: any) => `    m.put(${lit(slot.name)}, ${pkg}.utility.BinarySlotDef(` +
    `${lit(slot.action)}, ${lit(slot.read)}, ${lit(slot.write)}` +
    (null == (slot.max ?? slot.link) ? '' : `, ${null == slot.max ? -1 : slot.max}L` +
      (null == slot.link ? '' : ', ' + slotLinks(slot.link, pkg))) + '))').join('\n')

  const taken: string[] = []
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const consts = named.map((name: string) =>
    `    val ${slotConst(name, taken)}: String = ${lit(name)}`).join('\n')

  const param = 0 === named.length ? '' :
    named.length < slots.length ? 'slot: String = ""' : 'slot: String'

  const handle = `${pkg}.utility.BinaryHandle[${cls}]`

  return {
    method: `  // An entity's bytes never enter its data: they are reached by slot.
  def binary(${param}): ${handle} =
    new ${handle}(this, this.entctx, ${cls}.BinarySlots, ${'' === param ? '""' : 'slot'})
`,
    table: `object ${cls} {
${0 === named.length ? '' : `
  object Slot {
${consts}
  }
`}
  val BinarySlots: java.util.Map[String, ${pkg}.utility.BinarySlotDef] = {
    val m = new java.util.LinkedHashMap[String, ${pkg}.utility.BinarySlotDef]()
${rows}
    java.util.Collections.unmodifiableMap(m)
  }
}
`,
  }
}


// An upload session's send(), token() and resume(), through the feature.
function sessionSource(pkg: string, cls: string, name: string, session: any,
  classOf: (op: any) => string): string | undefined {
  if (null == session) return undefined
  const parts = 'parts' === session.dialect
  const def = Object.entries(parts ? { dialect: session.dialect } : session)
    .map(([k, v]: [string, any]) => lit(k) + ', ' + lit(v)).join(', ')
  // The class of the record that completes an upload in parts, which send() answers.
  const sentCls = null == session.complete?.entity ? cls : classOf(session.complete)
  // The other entities whose operations the upload runs.
  const others = Object.fromEntries((!parts ? [] : [session.part, session.complete, session.held])
    .filter((op: any) => null != op?.entity).map((op: any) => [op.entity, classOf(op)]))
  return `${parts ?
`  // An upload in parts: send() moves a whole source in numbered parts, each by an
  // operation of the API, and then completes the upload.` :
`  // An upload session: send() moves a whole source through the entity's own
  // operations, from the offset the server holds.`}
  def send(source: Object, opts: java.util.Map[String, Object] = null,
      ctrl: java.util.Map[String, Object] = null): ${sentCls} =
    binarySession().send(source, opts, ctrl).asInstanceOf[${sentCls}]

  // What resumes this session in another process: plain data, and a capability.
  def token(): java.util.Map[String, Object] = binarySession().token()

  def resume(token: Object): ${cls} = binarySession().resume(token).asInstanceOf[${cls}]

  private def binarySession(): ${pkg}.core.BinarySessionDriver = {
    val feature = this.client.binaryFeature
    if (feature == null) {
      throw this.entctx.makeError("binary_feature_inactive", ${lit('Entity "' + name +
    '" is an upload session: send(), token() and resume() need the binary feature.')})
    }
    feature.session(this, this.entctx, java.util.Map.of(${def}))
  }
${0 === Object.keys(others).length ? '' : `
  // A new instance of an entity whose operation the upload runs.
  override def sessionEntity(name: String): ${pkg}.core.SdkEntity = name match {
${Object.keys(others).sort().map((other) => '    case ' + lit(other) + ' => new ' + others[other] +
    '(this.client, null)\n').join('')}    case _ => null
  }
`}`
}


export {
  Entity
}
