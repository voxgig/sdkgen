import {
  cmp, each, File, Content,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftString } from './utility_swift'
import { swiftAccessor } from './Language_swift'


// The codec and binary suites are templates, and swift cannot find an
// accessor or a method by name at run time, so the entities they drive and
// their binary handles are generated beside them. A type of its own, and
// always emitted: either suite ships without the other, and the binary
// suite ships wherever the model does not switch the feature off.
const CodecEntities = cmp(function CodecEntities(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const Name = model.const.Name
  const entityColl = entityCollection(model)
  const entities = each(getModelPath(model, `main.${KIT}.entity`))
  const slotOptions = linkedSlotOptions(model, target)

  const accessors = entities.map((e: any) =>
    `    ${swiftString(e.name)}: { $0.${swiftAccessor(e.Name)}() },`)

  const handles = entities.filter((e: any) => 0 < entitySlots(e, slotOptions).length).map((e: any) => {
    const slots = entitySlots(e, slotOptions)
    const named = slots.filter((s: any) => '' !== s.name).length
    const call = 0 === named ? 'binary()' :
      named < slots.length ? 'binary(slot)' : 'binary(slot ?? "")'
    return [
      `    if let ent = entity as? ${entityClassName(e, entityColl)} {`,
      `      return held(ent.${call})`,
      '    }',
    ].join('\n')
  })

  // Of a model without a slot, no file holds the handle.
  const made = 0 < handles.length ? `
  // A handle of a slot by the links that a case states for it.
  static func linked(_ entity: ${Name}EntityBase, _ ctx: Context, _ slot: String, _ links: [String: Link],
    read: String? = nil, write: String? = nil, max: Int64? = nil) -> AnyHandle?
  {
    typealias Handle = BinaryHandle<${Name}EntityBase>
    let def = Handle.Slot(action: slot, read: read, write: write, max: max,
      link: links.mapValues { Handle.Link(op: $0.op, action: $0.action, session: $0.session) })
    return held(Handle(entity, ctx, [slot: def], slot))
  }

  private static func held<E: ${Name}EntityBase>(_ handle: BinaryHandle<E>) -> AnyHandle {
    return AnyHandle(
      bytes: { try handle.bytes($0, $1) },
      put: { try handle.put($0, $1, $2) as ${Name}EntityBase },
      stream: { try handle.stream($0, $1) },
      pipe: { try handle.pipe($0, $1, $2) as ${Name}EntityBase },
      save: { try handle.save($0, $1, $2) as ${Name}EntityBase },
      saveInto: { try handle.saveInto($0, $1, $2) as ${Name}EntityBase },
      link: { try handle.link($0, $1, $2) },
      info: { try handle.info() },
      token: { try handle.token() })
  }
` : `
  static func linked(_ entity: ${Name}EntityBase, _ ctx: Context, _ slot: String, _ links: [String: Link],
    read: String? = nil, write: String? = nil, max: Int64? = nil) -> AnyHandle?
  {
    return nil
  }
`

  const sessions = entities.filter((e: any) => null != entitySession(e, slotOptions)).map((e: any) => [
    `    if let ent = entity as? ${entityClassName(e, entityColl)} {`,
    '      return AnySession(',
    '        send: { try ent.send($0, $1, $2) as ' + Name + 'EntityBase },',
    '        token: { try ent.token() },',
    '        resume: { try ent.resume($0) as ' + Name + 'EntityBase })',
    '    }',
  ].join('\n'))

  File({ name: 'CodecEntities.' + target.ext }, () => {
    Content(`// The entities the codec and binary suites drive, and their binary handles; generated per model.

import Foundation

@testable import ${Name}Sdk

enum CodecEntities {
  // An entity's binary handle, whatever the entity's class.
  struct AnyHandle {
    let bytes: (VMap?, VMap?) throws -> Data
    let put: (Any, VMap?, VMap?) throws -> ${Name}EntityBase
    let stream: (VMap?, VMap?) throws -> BinaryReadStream
    let pipe: (Any, VMap?, VMap?) throws -> ${Name}EntityBase
    let save: (String, VMap?, VMap?) throws -> ${Name}EntityBase
    let saveInto: (String, VMap?, VMap?) throws -> ${Name}EntityBase
    let link: (String, VMap?, VMap?) throws -> VMap
    let info: () throws -> VMap?
    let token: () throws -> VMap?
  }

  // An upload session entity's send(), token() and resume().
  struct AnySession {
    let send: (Any, VMap?, VMap?) throws -> ${Name}EntityBase
    let token: () throws -> VMap
    let resume: (VMap) throws -> ${Name}EntityBase
  }

  typealias Link = (op: String, action: String, session: [String]?)

  static let entities: [String: (${Name}SDK) -> ${Name}EntityBase] = ${0 === accessors.length ? '[:]' :
    '[\n' + accessors.join('\n') + '\n  ]'}

  static func handle(_ entity: ${Name}EntityBase, _ slot: String?) -> AnyHandle? {
${handles.join('\n')}${0 < handles.length ? '\n' : ''}    return nil
  }

${made.slice(1)}
  static func session(_ entity: ${Name}EntityBase) -> AnySession? {
${sessions.join('\n')}${0 < sessions.length ? '\n' : ''}    return nil
  }
}
`)
  })
})


export {
  CodecEntities
}
