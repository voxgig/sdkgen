
import * as Path from 'node:path'

import {
  cmp, camelify,
  File, Folder, Fragment,
  entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_clojure'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const entrep = {
    ...stdrep,
  }

  const ff = Path.normalize(__dirname + '/../../../src/cmp/clojure/fragment/')

  Folder({ name: 'src' }, () => {
    Folder({ name: 'sdk' }, () => {
      Folder({ name: 'entity' }, () => {

        File({ name: entity.name + '.' + target.ext }, () => {

          const opnames = Object.keys(entity.op || {})

          // For each CRUD op: splice the real implementation when the spec
          // defines it; otherwise leave the slot empty (the fn is simply not
          // defined — callers of an unsupported op get an undefined-var error,
          // matching the dynamic-language donors).
          const opfrags =
            (['load', 'list', 'create', 'update', 'patch', 'remove']
              .reduce((a: any, opname: string) =>
              (a['; #' + camelify(opname) + 'Op'] =
                !opnames.includes(opname) ? '' : ({ indent }: any) => {
                  EntityOperation({ ff, opname, indent, entity, entrep })
                }, a), {}))

          Fragment({
            from: ff + 'Entity.fragment.clj',
            replace: {
              ...entrep,
              ProjectName: model.const.Name,
              EntityName: entity.Name,
              entityname: entity.name,

              // Feature-hook markers. jostraca's built-in `#Name-Tag` pattern
              // is hardcoded to `//` comments, so Clojure's `; #<Name>-Hook`
              // marker lines never match it and the pipeline hooks would be
              // silently dropped. Match the `;`-comment form explicitly.
              '/(?<indent>[ \\t]*);+[ \\t]*#(?<name>[A-Za-z0-9]+)-Hook[ \\t]*\\n?/':
                ({ name, indent }: any) =>
                  `${indent}(core/feature-hook ctx "${name}")\n`,

              ...opfrags,

              '; #BinarySlot': binarySlot(entitySlots(entity, linkedSlotOptions(model, target))),

              '; #SessionDef': sessionDef(entity),
              '; #SessionMark': null == entitySession(entity) ? '' : ':_session SESSION',
              '; #SessionDriver': sessionDriver(entity),
            }
          })

        })
      })
    })
  })
})


function binarySlot(slots: any[]): string {
  if (0 === slots.length) {
    return ''
  }

  const table = slots.map((slot: any) => JSON.stringify(slot.name) + ' {' +
    [['action', slot.action], ['read', slot.read], ['write', slot.write]]
      .filter(([, v]) => null != v)
      .map(([k, v]) => JSON.stringify(k) + ' ' + JSON.stringify(v)).join(' ') + '}')
  const ops = [...new Set(slots.flatMap((slot: any) => [slot.read, slot.write]).filter(Boolean))]
    .sort().map((op: any) => JSON.stringify(op) + ' ' + op)
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const arities = 0 === named.length ? ['([ent] (handle/handle ent BINARY-SLOTS BINARY-OPS))'] :
    [...(named.length < slots.length ? ['([ent] (handle/handle ent BINARY-SLOTS BINARY-OPS))'] : []),
      '([ent slot] (handle/handle ent BINARY-SLOTS BINARY-OPS slot))']

  return `(require '[sdk.codec.handle :as handle])

(def BINARY-SLOTS
  {${table.join('\n   ')}})

(def ^:private BINARY-OPS {${ops.join(' ')}})

(defn binary
  "An entity's bytes never enter its data: they are reached by slot${0 === named.length ? '' :
    ', one of ' + named.map((name: string) => JSON.stringify(name).replace(/"/g, '\\"')).join(', ')}."
  ${arities.join('\n  ')})
`
}


// An upload session's definition, which also marks the entity as one.
function sessionDef(entity: any): string {
  const session = entitySession(entity)
  if (null == session) {
    return ''
  }
  const pairs = Object.entries(session)
    .map(([k, v]) => JSON.stringify(k) + ' ' + JSON.stringify(v)).join(' ')
  return `(def SESSION {${pairs}})`
}


function sessionDriver(entity: any): string {
  const session = entitySession(entity)
  if (null == session) {
    return ''
  }
  const ops = [...new Set([session.append, session.offset])].filter((op) => null != entity.op?.[op]).sort()
    .map((op: string) => JSON.stringify(op) + ' ' + op).join(' ')
  const msg = ('Entity "' + entity.name + '" is an upload session: send(), token() and resume() need ' +
    'the binary feature.').replace(/["\\]/g, '\\$&')

  return `(defn- binary-session [ent]
  (if-let [f (some-> (:_client ent) (core/client-track :_binary))]
    ((get @f "session") ent SESSION {${ops}})
    (core/sdk-throw (core/ctx-error (:_entctx ent) "binary_feature_inactive"
                                    "${msg}"))))

(defn send
  "An upload session: moves a whole source through the entity's own
  operations, from the offset the server holds; resolves to the entity."
  ([ent source] (send ent source nil nil))
  ([ent source opts] (send ent source opts nil))
  ([ent source opts ctrl] ((:send (binary-session ent)) source opts ctrl)))

(defn token
  "What resumes this session in another process: plain data, and a capability."
  [ent]
  ((:token (binary-session ent))))

(defn resume
  "A new instance of this entity, ready to send from where the token says."
  [ent token]
  ((:resume (binary-session ent)) token))
`
}


export {
  Entity
}
