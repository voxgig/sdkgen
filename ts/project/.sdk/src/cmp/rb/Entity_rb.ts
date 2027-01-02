
import * as Path from 'node:path'

import {
  cmp, each, camelify, names,
  File, Content, Folder, Fragment, Line, FeatureHook, Slot,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_rb'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, disambiguated when it would clash with another entity's
  // data-type name. The snake-cased source-file name is unaffected.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slotOptions = linkedSlotOptions(model, target)
  const slots = entitySlots(entity, slotOptions)
  const session = entitySession(entity, slotOptions)
  // The class of the record that completes an upload in parts, which send() answers.
  const answers = null != session && 'complete' in session ? session.complete : undefined
  const sentCls = null == answers?.entity ? cls :
    entityClassName({ name: answers.entity, Name: answers.accessor }, entityColl)
  const slotDefs = Object.fromEntries(slots.map(({ name, ...def }: any) => [name, def]))
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const param = 0 === named.length ? '' : named.length < slots.length ? '(slot = nil)' : '(slot)'
  const slotDoc = 0 === named.length ? '' :
    '    # @param slot [String] one of ' + named.map((name: string) => JSON.stringify(name)).join(', ') +
    (named.length < slots.length ? ', or nil for its own bytes' : '') + '\n'

  const ff = Path.normalize(__dirname + '/../../../src/cmp/rb/fragment/')

  Folder({ name: 'entity' }, () => {

    File({ name: entity.name + '_entity.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['# #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ? '' : ({ indent }: any) => {
              EntityOperation({ ff, opname, indent, entity, entrep })
            }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.rb',
        replace: {
          ...entrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,

          // Feature-hook markers. jostraca's built-in `#Name-Tag` pattern is
          // hardcoded to `//` comments, so the Ruby fragment's
          // `# #<Name>-Hook` marker lines never matched it and the pipeline
          // hooks (PrePoint, PreRequest, ...) were silently dropped from the
          // generated op runner. Match the `#`-comment form explicitly.
          '/(?<indent>[ \\t]*)#[ \\t]*#(?<name>[A-Za-z0-9]+)-Hook[ \\t]*\\n?/':
            ({ name, indent }: any) =>
              `${indent}utility.feature_hook.call(ctx, "${name}")\n`,

          '# #BinaryRequire': 0 === slots.length ? '' :
            `require_relative '../utility/codec/handle_codec'`,

          '# #BinarySlot': 0 === slots.length ? '' : `BINARY_SLOTS = ${rbHash(slotDefs, '    ')}.freeze

    # An entity's bytes never enter its data: they are reached by slot.
${slotDoc}    # @return [${model.const.Name}BinaryHandle]
    def binary${param}
      ${model.const.Name}BinaryHandle.new(self, BINARY_SLOTS${'' === param ? '' : ', slot'})
    end`,

          '# #SessionDriver': null == session ? '' :
            sessionDriver(entity, session, cls, sentCls),

          ...opfrags,
        }
      })

    })
  })
})



function sessionDriver(entity: any, session: any, cls: string, sentCls: string): string {
  const parts = 'parts' === session.dialect
  return `BINARY_SESSION = ${rbHash(parts ? { dialect: session.dialect } : session, '    ')}.freeze

    ${parts ?
`# An upload in parts: send() moves a whole source in numbered parts, each by an
    # operation of the API, and then completes the upload. It takes the name of` :
`# An upload session: send() moves a whole source through the entity's own
    # operations, from the offset the server holds. It takes the name of`}
    # Object#send, which a Symbol still reaches, as do public_send and __send__.
    # @return [${sentCls}]
    def send(source, *rest, &block)
      return super if source.is_a?(Symbol)
      opts, ctrl = rest
      _binary_session["send"].call(source, opts, ctrl)
    end

    # What resumes this session in another process: plain data, and a capability.
    # @return [Hash]
    def token
      _binary_session["token"].call
    end

    # @return [${cls}] a new instance, ready to send
    def resume(token)
      _binary_session["resume"].call(token)
    end

    private def _binary_session
      feature = @_client._binary
      if feature.nil?
        raise @_entctx.make_error("binary_feature_inactive", ${JSON.stringify('Entity "' + entity.name +
          '" is an upload session: send(), token() and resume() need the binary feature.')})
      end
      feature.session(self, BINARY_SESSION)
    end`
}


function rbHash(value: any, indent: string): string {
  if ('object' !== typeof value || null == value) {
    return JSON.stringify(value)
  }
  if (Array.isArray(value)) {
    return '[' + value.map((item) => rbHash(item, indent)).join(', ') + ']'
  }
  const keys = Object.keys(value)
  if (0 === keys.length) {
    return '{}'
  }
  return '{\n' + keys.map((key) => indent + '  ' + JSON.stringify(key) + ' => ' +
    rbHash(value[key], indent + '  ') + ',').join('\n') + '\n' + indent + '}'
}


export {
  Entity
}
