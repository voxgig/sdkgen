import { each } from 'jostraca'
import { KIT, getModelPath } from '@voxgig/apidef'

import { hasParamAncestors } from './ancestors'
import { entityIdField, entityOps, entityPrimaryOp, exampleRequestShape } from './opShape'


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

// The calls each scope's quick starts make, across every target, which make a
// subset: `top` the root README's, `readme` a target README's tutorial,
// `surface` every call, since a consumer sets its credential once, and `data`
// the first table py-data's notebook and README load, found as py-data finds
// it, or, with no table, every call, since its credentials step serves them all.
function quickCalls(model: any): Record<QuickScope, QuickCall[]> {
  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}
  const active = Object.entries(entity).filter(([, e]: [string, any]) => null != e && false !== e.active)
  const named = active.map(([key, e]: [string, any]) => ({ name: String(e.name ?? key), e }))

  const first = named[0]
  const nested = named.find(({ e }) =>
    hasParamAncestors(e) && entityOps(e).includes('load') &&
    exampleRequestShape(e, 'load').items.some((it: any) => !it.optional && it.name !== entityIdField(e)))

  const table = each(entity).find((e: any) =>
    null != e && null != e.name && false !== e.active && entityOps(e).includes('list'))

  const ops = null == first ? [] : entityOps(first.e)
  const primary = null == first ? null : entityPrimaryOp(first.e)
  const call = (at: { name: string, e: any }, opname: string) => opCall(at.name, at.e.op[opname], opname)
  const withNested = (calls: QuickCall[]) => null == nested ||
    calls.some((c) => c.entity === nested.name && 'load' === c.op) ? calls : [...calls, call(nested, 'load')]

  const surface = named.flatMap((at) => entityOps(at.e).map((op) => call(at, op)))

  return {
    top: withNested(ops.filter((op) => 'list' === op || 'load' === op || primary === op)
      .map((op) => call(first!, op))),
    readme: withNested(ops.map((op) => call(first!, op))),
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
}
