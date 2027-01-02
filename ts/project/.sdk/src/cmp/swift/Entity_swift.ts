
import * as Path from 'node:path'

import { swiftTargetDir, swiftTestDir, swiftVarName, swiftString } from './utility_swift'

import {
  cmp, camelify, names,
  Content, File, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_swift'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName).
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/swift/fragment/')

  const slotOptions = linkedSlotOptions(model, target)
  const binarySlot = binarySlotSource(cls, entitySlots(entity, slotOptions))
  const session = sessionSource(model.const.Name, cls, entity.name, entitySession(entity, slotOptions),
    entityColl)

  // Entity files join the copied runtime under Sources/ProjectNameSDK/entity.
  Folder({ name: 'Sources' }, () => {
    Folder({ name: swiftTargetDir(model) }, () => {
      Folder({ name: 'entity' }, () => {

        File({ name: cls + '.' + target.ext }, () => {

          const opnames = Object.keys(entity.op || {})

          // For each CRUD op: if the spec defines it, splice in the real
          // implementation (an override). Otherwise leave the base-class
          // method, which throws unsupportedOp at runtime.
          const opfrags =
            (['load', 'list', 'create', 'update', 'patch', 'remove']
              .reduce((a: any, opname: string) =>
              (a['#' + camelify(opname) + 'Op'] =
                !opnames.includes(opname) ?
                  ({ indent }: any) => {
                    Content({ indent },
                      `// (${opname} not defined by this API - base class throws unsupportedOp)
`)
                  } :
                  ({ indent }: any) => {
                    EntityOperation({ ff, opname, indent, entity, entrep, cls })
                  }, a), {}))

          Fragment({
            from: ff + 'Entity.fragment.swift',
            replace: {
              ...entrep,
              ProjectName: model.const.Name,
              EntityName: entity.Name,
              entityname: entity.name,

              // Class/constructor tokens are decoupled from the EntityName
              // data-type token so the class can be renamed independently.
              EntyClass: cls,

              '#BinarySlot': ({ indent }: any) => null == binarySlot ? undefined :
                Content({ indent }, binarySlot),

              '#SessionDriver': ({ indent }: any) => null == session ? undefined :
                Content({ indent }, session),

              ...opfrags,
            }
          })

        })
      })
    })
  })
})



// The entity's binary slots, by name; "" is its own bytes, reached with no
// name. Built line by line: the swift type guard reads declarations that open
// a line, and these nest in the entity class.
function binarySlotSource(cls: string, slots: any[]): string | undefined {
  if (0 === slots.length) return undefined

  const lit = (v: any) => null == v ? 'nil' : swiftString(String(v))
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)

  const taken: string[] = []
  const constName = (name: string) => {
    let out = swiftVarName(name)
    for (let i = 2; taken.includes(out); i++) out = swiftVarName(name) + i
    taken.push(out)
    return out
  }

  const param = 0 === named.length ? '' :
    named.length < slots.length ? '_ slot: String? = nil' : '_ slot: String'

  const link = (link: any) => '[' + Object.keys(link).sort().map((way) => `${lit(way)}: .init(` +
    `op: ${lit(link[way].op)}, action: ${lit(link[way].action)}` +
    (null == link[way].session ? '' : `, session: [${link[way].session.map(lit).join(', ')}]`) + ')').join(', ') + ']'

  const lines: string[] = [
    ...(0 === named.length ? [] : [
      'public enum BinarySlot {',
      ...named.map((name: string) => `  public static let ${constName(name)} = ${lit(name)}`),
      '}',
      '',
    ]),
    `private static let binarySlots: [String: BinaryHandle<${cls}>.Slot] = [`,
    ...slots.map((slot: any) => `  ${lit(slot.name)}: .init(action: ${lit(slot.action)}, ` +
      `read: ${lit(slot.read)}, write: ${lit(slot.write)}` + (null == slot.max ? '' : `, max: ${slot.max}`) +
      (null == slot.link ? '' : `,\n    link: ${link(slot.link)}`) + '),'),
    ']',
    '',
    '// An entity\'s bytes never enter its data: they are reached by slot.',
    `public func binary(${param}) -> BinaryHandle<${cls}> {`,
    `  return BinaryHandle<${cls}>(self, entctx, ${cls}.binarySlots${'' === param ? '' : ', slot'})`,
    '}',
  ]
  return lines.join('\n') + '\n'
}


// An upload session's send(), token() and resume(), through the binary
// feature; the overridden binarySession is the marker the feature and the
// suites read.
function sessionSource(Name: string, cls: string, name: string, session: any, entityColl: any): string | undefined {
  if (null == session) return undefined
  const lit = (v: string) => swiftString(v)
  const classOf = (op: any) => entityClassName({ name: op.entity, Name: op.accessor }, entityColl)
  // The class of the record that completes an upload in parts, which send() answers.
  const sentCls = null == session.complete?.entity ? cls : classOf(session.complete)
  // The other entities whose operations the upload runs.
  const others = Object.fromEntries([session.part, session.complete, session.held]
    .filter((op) => null != op?.entity).map((op: any) => [op.entity, classOf(op)]))
  const lines: string[] = [
    'public override var binarySession: VMap? {',
    ...('parts' === session.dialect ? [`  return vm(("dialect", .string(${lit(session.dialect)})))`] : [
      `  return vm(("dialect", .string(${lit(session.dialect)})), ("append", .string(${lit(session.append)})),`,
      `    ("offset", .string(${lit(session.offset)})))`,
    ]),
    '}',
    '',
    ...('parts' === session.dialect ? [
      '// An upload in parts: send() moves a whole source in numbered parts, each by an',
      '// operation of the API, and then completes the upload.',
    ] : [
      '// An upload session: send() moves a whole source through the entity\'s own',
      '// operations, from the offset the server holds.',
    ]),
    '@discardableResult',
    `public func send(_ source: Any, _ opts: VMap? = nil, _ ctrl: VMap? = nil) throws -> ${sentCls} {`,
    `  return try sessionFeature().sessionSend(self, source, opts, ctrl) as! ${sentCls}`,
    '}',
    '',
    '// What resumes this session in another process: plain data, and a capability.',
    'public func token() throws -> VMap {',
    '  return try sessionFeature().sessionToken(self)',
    '}',
    '',
    `public func resume(_ token: VMap) throws -> ${cls} {`,
    `  return try sessionFeature().sessionResume(self, token) as! ${cls}`,
    '}',
    ...(0 === Object.keys(others).length ? [] : [
      '',
      `override func sessionEntity(_ name: String) -> ${Name}EntityBase? {`,
      '  switch name {',
      ...Object.keys(others).sort().map((other) => `  case ${lit(other)}: return ${others[other]}(client)`),
      '  default: return nil',
      '  }',
      '}',
    ]),
    '',
    'private func sessionFeature() throws -> BinaryTransfers {',
    '  guard let feature = client.binaryTransfers else {',
    `    throw entctx.makeError("binary_feature_inactive", ${lit('Entity "' + name + '" is an upload ' +
      'session: send(), token() and resume() need the binary feature.')})`,
    '  }',
    '  return feature',
    '}',
  ]
  return lines.join('\n') + '\n'
}


export {
  Entity
}
