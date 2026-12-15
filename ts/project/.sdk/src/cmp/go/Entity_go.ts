
import * as Path from 'node:path'

import {
  cmp, each, camelify, names,
  File, Content, Folder, Fragment, Line, FeatureHook, Slot,
  entityClassName, entityConstructorName, entityCollection, entitySlots, entitySession, goModule,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_go'

import { goMatchTypeName } from './Language_go'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const gomodule = goModule(model, target.name)

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, but disambiguated (e.g. `<Name>EntityClient`) when it would
  // clash with another entity's data-type name. The DATA type stays `<Name>`.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)
  const ctor = entityConstructorName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/go/fragment/')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slots = entitySlots(entity)
  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const slotsVar = 'binarySlots' + cls
  const slotTable = slots.map((slot: any) =>
    `\t${JSON.stringify(slot.name)}: {Action: ${JSON.stringify(slot.action)}` +
    (null == slot.read ? '' : `, Read: ${JSON.stringify(slot.read)}`) +
    (null == slot.write ? '' : `, Write: ${JSON.stringify(slot.write)}`) + '},').join('\n')
  const slotConsts = named.map((name: string) =>
    `\t${cls}Binary${camelify(name)} = ${JSON.stringify(name)}`).join('\n')
  const slotParam = 0 === named.length ? '' : named.length < slots.length ? 'slot ...string' :
    'slot string'
  const slotArg = 0 === named.length ? '""' : named.length < slots.length ?
    'append(slot, "")[0]' : 'slot'

  // An upload session's fact, as the generator reads it; none when the
  // entity is not one.
  const session = entitySession(entity)
  const sessionVar = 'binarySession' + cls
  const sessionDef = null == session ? '' : '{' + Object.entries(session)
    .filter(([, v]: any) => null != v)
    .map(([k, v]: any) => `${JSON.stringify(k)}: ${JSON.stringify(v)}`).join(', ') + '}'

  Folder({ name: 'entity' }, () => {

    File({ name: entity.name + '_entity.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      // For each CRUD op: if the spec defines it, splice in the real
      // implementation. Otherwise emit a stub that satisfies the static
      // ProjectNameEntityBase interface (so the package compiles) but errors
      // at runtime if the caller invokes an unsupported op.
      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['// #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                const Method = camelify(opname)
                Content({ indent }, `func (e *${cls}) ${Method}(_ map[string]any, _ map[string]any) (any, error) {
	return core.UnsupportedOp("${opname}", e.name)
}
`)
              } :
              ({ indent }: any) => {
                EntityOperation({ ff, opname, indent, entity, entrep, gomodule, cls, ctor })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.go',
        replace: {
          ...entrep,
          'GOMODULE': gomodule,
          '"github.com/voxgig/struct"': `"${gomodule}/utility/struct"`,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,
          NewEntyClass: ctor,
          EntyMatchType: goMatchTypeName(entity, entityColl),

          '#BinaryImport': ({ indent }: any) => 0 === slots.length ? undefined :
            Content({ indent }, `"${gomodule}/utility/codec"
`),

          '#BinarySlot': ({ indent }: any) => 0 === slots.length ? undefined :
            Content({ indent }, `var ${slotsVar} = map[string]codec.BinarySlot{
${slotTable}
}
${0 === named.length ? '' : `
const (
${slotConsts}
)
`}
// Binary reaches the entity's bytes by slot: they never enter its data.
func (e *${cls}) Binary(${slotParam}) *codec.BinaryHandle {
	return codec.NewBinaryHandle(e, e.client, e.entctx, ${slotsVar}, ${slotArg})
}
`),

          '#SessionImport': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `"context"
`),

          '#SessionField': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `// What the binary feature knows of this upload session.
binarySession any
`),

          '#SessionDriver': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `var ${sessionVar} = map[string]any${sessionDef}

// Send moves a whole source through the entity's own operations, from the
// offset the server holds, and answers the entity once the server holds
// every byte. It takes what Binary().Put() takes.
func (e *${cls}) Send(gctx context.Context, source any, opts map[string]any,
	ctrl map[string]any) (*${cls}, error) {
	driver, err := e.binarySessions()
	if nil != err {
		return nil, err
	}
	if err := driver.SessionSend(gctx, e, e.entctx, ${sessionVar}, source, opts, ctrl); nil != err {
		return nil, err
	}
	return e, nil
}

// Token is what resumes this session in another process: plain data, and a
// capability.
func (e *${cls}) Token() (map[string]any, error) {
	driver, err := e.binarySessions()
	if nil != err {
		return nil, err
	}
	return driver.SessionToken(e, e.entctx, ${sessionVar})
}

// Resume answers a new instance of this entity, ready to Send, from a token.
func (e *${cls}) Resume(token any) (*${cls}, error) {
	driver, err := e.binarySessions()
	if nil != err {
		return nil, err
	}
	next, err := driver.SessionResume(e, e.entctx, ${sessionVar}, token)
	if nil != err {
		return nil, err
	}
	return next.(*${cls}), nil
}

func (e *${cls}) BinarySession() any {
	return e.binarySession
}

func (e *${cls}) SetBinarySession(state any) {
	e.binarySession = state
}

func (e *${cls}) binarySessions() (core.BinarySessions, error) {
	if nil != e.client {
		if driver, ok := e.client.BinarySeam().(core.BinarySessions); ok {
			return driver, nil
		}
	}
	return nil, e.entctx.MakeError("binary_feature_inactive", "Entity \\"${entity.name}\\" is an upload "+
		"session: send(), token() and resume() need the binary feature.")
}
`),

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `utility.FeatureHook(ctx, "${name}")`),

          ...opfrags,
        }
      })

    })
  })
})



export {
  Entity
}
