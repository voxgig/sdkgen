import { each } from 'jostraca'
import { KIT, getModelPath } from '@voxgig/apidef'

import { hasParamAncestors } from './ancestors'
import { entityIdField, entityOps, entityPrimaryOp, opRequestShape } from './opShape'


const CREDENTIALS = ['required', 'optional', 'none', 'unspecified']

// A point without apidef's `cr` predates it, and reads as `unspecified`.
function pointCredential(pt: any): string {
  return CREDENTIALS.includes(pt?.cr) ? pt.cr : 'unspecified'
}


type QuickCall = { entity: string, op: string, credential: string, recorded: boolean }

type QuickCounts = {
  required: number, optional: number, none: number, unspecified: number, unrecorded: number
}

// Strongest first: a call needs what its most demanding point needs.
const STRENGTH = ['required', 'unspecified', 'unrecorded', 'optional', 'none']


function opCall(entity: string, op: any, opname: string): QuickCall {
  const said = each(op?.points ?? {}).filter((pt: any) => null != pt && false !== pt.a)
    .map((pt: any) => CREDENTIALS.includes(pt.cr) ? pt.cr : 'unrecorded')
  const strongest = STRENGTH.find((c) => said.includes(c)) ?? 'unrecorded'
  return {
    entity, op: opname,
    credential: 'unrecorded' === strongest ? 'unspecified' : strongest,
    recorded: 'unrecorded' !== strongest,
  }
}


type QuickScope = 'top' | 'readme' | 'surface' | 'data'

type NamedEntity = { key: string, name: string, e: any }


function namedEntities(model: any): NamedEntity[] {
  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}
  return Object.entries(entity)
    .filter(([, e]: [string, any]) => null != e && false !== e.active)
    .map(([key, e]: [string, any]) => ({ key, name: String(e.name ?? key), e }))
}


// An entity whose load names its parent as well as its own id.
function loadsNested(e: any): boolean {
  return hasParamAncestors(e) && entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) => !it.optional && it.name !== entityIdField(e))
}


// The entity the root README's examples call: the first with a list, else the
// first whose load needs no parent, else any load, a create, any operation.
function topEntity(named: NamedEntity[]): NamedEntity | undefined {
  const has = (op: string) => ({ e }: NamedEntity) => entityOps(e).includes(op)
  return named.find(has('list')) ??
    named.find(({ e }) => entityOps(e).includes('load') && !loadsNested(e)) ??
    named.find(has('load')) ??
    named.find(has('create')) ??
    named.find(({ e }) => null != entityPrimaryOp(e)) ??
    named[0]
}


function quickEntity(model: any): string {
  return topEntity(namedEntities(model))?.key ?? ''
}


// The calls each scope's quick starts make, across every target, which make a
// subset: `top` the root README's, `readme` a target README's tutorial,
// `surface` every call, since a consumer sets its credential once, and `data`
// the first table a data consumer's notebook and README load, found as it finds
// it, or, with no table, every call, since its credentials step serves them all.
function quickCalls(model: any): Record<QuickScope, QuickCall[]> {
  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}
  const named = namedEntities(model)

  const top = topEntity(named)
  const nested = named.find(({ e }) => loadsNested(e))

  const table = each(entity).find((e: any) =>
    null != e && null != e.name && false !== e.active && entityOps(e).includes('list'))

  const call = (at: { name: string, e: any }, opname: string) => opCall(at.name, at.e.op[opname], opname)
  const calls = (at: NamedEntity | undefined, shown: string[]) =>
    null == at ? [] : entityOps(at.e).filter((op) => shown.includes(op)).map((op) => call(at, op))
  const withNested = (calls: QuickCall[]) => null == nested ||
    calls.some((c) => c.entity === nested.name && 'load' === c.op) ? calls : [...calls, call(nested, 'load')]

  const surface = named.flatMap((at) => entityOps(at.e).map((op) => call(at, op)))

  return {
    top: withNested(calls(top, ['list', 'load', String(entityPrimaryOp(top?.e))])),
    readme: withNested(calls(named[0], entityOps(named[0]?.e))),
    surface,
    data: null == table ? surface : [call({ name: String(table.name), e: table }, 'list')],
  }
}


function quickCounts(calls: QuickCall[]): QuickCounts {
  const counts: QuickCounts = { required: 0, optional: 0, none: 0, unspecified: 0, unrecorded: 0 }
  for (const c of calls) {
    counts[c.recorded ? c.credential as keyof QuickCounts : 'unrecorded']++
  }
  return counts
}


export type {
  QuickCall,
  QuickScope,
}

export {
  pointCredential,
  quickCalls,
  quickCounts,
  quickEntity,
}
