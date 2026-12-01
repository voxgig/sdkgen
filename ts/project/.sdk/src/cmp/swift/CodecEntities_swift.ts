import {
  cmp, each, File, Content,
  codecsUsed, entityClassName, entityCollection, entitySlots, targetFeatures,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { swiftString } from './utility_swift'


// The codec and binary suites are templates, and swift cannot find an
// accessor or a method by name at run time, so the entities they drive and
// their binary handles are generated beside them. A type of its own, since
// either suite ships without the other. Emitted when either one does.
const CodecEntities = cmp(function CodecEntities(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const used = codecsUsed(model)
  const binary = null != targetFeatures(model, target).binary
  if (!binary && !Object.values(used).some((u: any) => true === u)) return

  const Name = model.const.Name
  const entityColl = entityCollection(model)
  const entities = each(getModelPath(model, `main.${KIT}.entity`))

  const accessors = entities.map((e: any) =>
    `    ${swiftString(e.name)}: { $0.${e.Name}() },`)

  const handles = entities.filter((e: any) => 0 < entitySlots(e).length).map((e: any) => {
    const slots = entitySlots(e)
    const named = slots.filter((s: any) => '' !== s.name).length
    const call = 0 === named ? 'binary()' :
      named < slots.length ? 'binary(slot)' : 'binary(slot ?? "")'
    return [
      `    if let ent = entity as? ${entityClassName(e, entityColl)} {`,
      `      let handle = ent.${call}`,
      '      return AnyHandle(',
      '        bytes: { try handle.bytes($0, $1) },',
      '        put: { try handle.put($0, $1, $2) as ' + Name + 'EntityBase },',
      '        stream: { try handle.stream($0, $1) },',
      '        pipe: { try handle.pipe($0, $1, $2) as ' + Name + 'EntityBase },',
      '        save: { try handle.save($0, $1, $2) as ' + Name + 'EntityBase },',
      '        saveInto: { try handle.saveInto($0, $1, $2) as ' + Name + 'EntityBase },',
      '        info: { handle.info() })',
      '    }',
    ].join('\n')
  })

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
    let info: () -> VMap?
  }

  static let entities: [String: (${Name}SDK) -> ${Name}EntityBase] = ${0 === accessors.length ? '[:]' :
    '[\n' + accessors.join('\n') + '\n  ]'}

  static func handle(_ entity: ${Name}EntityBase, _ slot: String?) -> AnyHandle? {
${handles.join('\n')}${0 < handles.length ? '\n' : ''}    return nil
  }
}
`)
  })
})


export {
  CodecEntities
}
