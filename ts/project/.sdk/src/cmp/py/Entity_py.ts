
import * as Path from 'node:path'

import {
  cmp, each, camelify, names,
  File, Content, Folder, Fragment, Line, FeatureHook, Slot,
  entityClassName, entityCollection, opTypeName, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_py'

import { pyMatchTypeName, pyTypeName } from './Language_py'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const matchType = pyMatchTypeName(entity, entityColl)
  const dataType = pyTypeName(entity, entityColl)
  const typeNames = [dataType]
  const opnamesAll = Object.keys(entity.op || {})
  ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
    if (opnamesAll.includes(opname)) {
      typeNames.push(opTypeName(entity.Name, opname))
    }
  })
  const typesModule = model.const.Name.toLowerCase() + '_sdk.' +
    model.const.Name.toLowerCase() + '_types'
  typeNames.push(matchType)

  const slotOptions = linkedSlotOptions(model, target)
  const session = entitySession(entity, slotOptions)
  const parts = 'parts' === session?.dialect
  // The class of the record that completes an upload in parts, which send() answers. Its
  // module imports this one where the two name each other, so only a type checker reads it.
  const answers = null != session && 'complete' in session ? session.complete : undefined
  const sentCls = null == answers?.entity ? cls :
    entityClassName({ name: answers.entity, Name: answers.accessor }, entityColl)
  const other = cls !== sentCls
  const typeImport =
    'from typing import ' + (other ? 'TYPE_CHECKING, ' : '') + 'Optional\n\n' +
    'from ' + typesModule + ' import (\n    ' +
    typeNames.join(',\n    ') + ',\n)' +
    (!other ? '' : '\n\nif TYPE_CHECKING:\n    from ' + model.const.Name.toLowerCase() + '_sdk.entity.' +
      answers?.entity + '_entity import ' + sentCls)

  const ff = Path.normalize(__dirname + '/../../../src/cmp/py/fragment/')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slots = entitySlots(entity, slotOptions)
  const slotDefs = Object.fromEntries(slots.map(({ name, ...def }: any) => [name, def]))
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const slotType = 'Literal[' + named.map((name: string) => JSON.stringify(name)).join(', ') + ']'
  const slotParam = 0 === named.length ? '' : named.length < slots.length ?
    ', slot: Optional[' + slotType + '] = None' : ', slot: ' + slotType
  const slotArg = 0 === named.length ? '' : ', slot'
  const handleModule = model.const.Name.toLowerCase() + '_sdk.utility.codec.handle_codec'

  Folder({ name: model.const.Name.toLowerCase() + '_sdk' }, () => {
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
        from: ff + 'Entity.fragment.py',
        replace: {
          ...entrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,
          EntyDataType: dataType,
          EntyMatchType: matchType,

          '# #TypeImports': typeImport,

          '# #BinaryImport': 0 === slots.length ? '' :
            (0 === named.length ? '' : 'from typing import Literal\n\n') +
            'from ' + handleModule +
            ' import BinaryHandle\n\nBINARY_SLOTS = ' + JSON.stringify(slotDefs, null, 4) + '\n',

          '# #BinarySlot': 0 === slots.length ? '' :
            `    # An entity's bytes never enter its data: they are reached by slot.
    def binary(self${slotParam}) -> BinaryHandle:
        return BinaryHandle(self, BINARY_SLOTS${slotArg})
`,

          '# #SessionDriver': null == session ? '' :
            `    ${parts ?
`# An upload in parts: send() moves a whole source in numbered parts, each by an
    # operation of the API, and then completes the upload.` :
`# An upload session: send() moves a whole source through the entity's own
    # operations, from the offset the server holds.`}
    BINARY_SESSION = ${JSON.stringify(parts ? { dialect: session?.dialect } : session)}

    def send(self, source, opts=None, ctrl=None) -> ${sentCls}:
        return self._binary_session()["send"](source, opts, ctrl)

    # What resumes this session in another process: plain data, and a capability.
    def token(self) -> dict:
        return self._binary_session()["token"]()

    def resume(self, token) -> ${cls}:
        return self._binary_session()["resume"](token)

    def _binary_session(self):
        feature = getattr(self._client, "_binary", None)
        if feature is None:
            raise self._entctx.make_error(
                "binary_feature_inactive", 'Entity "${entity.name}" is an upload session: send(), '
                "token() and resume() need the binary feature.")
        return feature.session(self, self.BINARY_SESSION)
`,

          // Feature-hook markers. jostraca's built-in `#Name-Tag` pattern is
          // hardcoded to `//` comments, so the Python fragment's
          // `# #<Name>-Hook` marker lines never matched it and the pipeline
          // hooks (PrePoint, PreRequest, ...) were silently dropped from the
          // generated op runner. Match the `#`-comment form explicitly.
          '/(?<indent>[ \\t]*)#[ \\t]*#(?<name>[A-Za-z0-9]+)-Hook[ \\t]*\\n?/':
            ({ name, indent }: any) =>
              `${indent}utility.feature_hook(ctx, "${name}")\n`,

          ...opfrags,
        }
      })

    })
  })
  })
})



export {
  Entity
}
