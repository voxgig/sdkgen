import { snakify } from 'jostraca'
import { KIT, depluralize } from '@voxgig/apidef'

import { pointSelect } from './sentArg'


function pointIsGraphql(point: any): boolean {
  return 'graphql' === point?.k
}


// What the model was built from, as its active entities' points agree: '' when
// they do not, or there are none.
function definitionKind(model: any): string {
  const kinds = new Set<string>()
  for (const ent of Object.values(model?.main?.[KIT]?.entity || {}) as any[]) {
    if (false === ent?.active) {
      continue
    }
    for (const op of Object.values(ent?.op || {}) as any[]) {
      for (const point of Object.values(op?.points || {})) {
        kinds.add(pointIsGraphql(point) ? 'graphql' : 'openapi')
      }
    }
  }
  return 1 === kinds.size ? [...kinds][0] : ''
}


// A list's own field is the entity's plural (`teams`), any other op's the singular.
function ownField(point: any, entityName: string, opname: string): boolean {
  const field = point?.gq?.field
  if (!pointIsGraphql(point) || 'string' !== typeof field || '' === field) {
    return false
  }
  const snake = snakify(field)
  return 'list' === opname ?
    snake !== entityName && depluralize(snake) === entityName :
    snake === entityName
}


// The type of each variable that a field requires, and the argument it is filled from: ''
// where that is all of them, as the fields of an input object.
function graphqlNeeds(point: any): { from: string, type: string }[] {
  return (point?.gq?.vars || [])
    .filter((v: any) => String(v.gqltype).endsWith('!'))
    .map((v: any) => ({ from: v.from ?? '', type: String(v.gqltype).replace(/\W/g, '') }))
}


function pointExist(point: any): string[] {
  const exist = pointSelect(point)?.exist
  return Array.isArray(exist) ? exist.map(String) : []
}


// Ahead of every earlier point a call reaching it would select first; a
// point with a narrower selector keeps its place, and stays reachable.
function ownPointFirst(points: any[], entityName: string, opname: string): any[] {
  const own = points.findIndex((pt: any) => ownField(pt, entityName, opname))
  if (own < 1) {
    return points
  }

  const target = points[own]
  const exist = pointExist(target)
  const action = target?.q?.['$action']
  const at = points.findIndex((pt: any, i: number) => i < own &&
    action === pt?.q?.['$action'] &&
    pointExist(pt).every((key: string) => exist.includes(key)))

  if (at < 0) {
    return points
  }

  const out = points.slice()
  out.splice(own, 1)
  out.splice(at, 0, target)
  return out
}


// Where the model records no connection path, the response path to the
// nodes less its `body.` root and the nodes field: `data.issues`.
function pointGraphql(point: any): any {
  const gq = point?.gq
  const page = gq?.page
  if (null == page || 'object' !== typeof page ||
    (null != page.connpath && '' !== page.connpath)) {
    return gq
  }
  const res = String(point?.t?.res ?? '').replace(/^`(.*)`$/, '$1')
  const nodes = '.' + String(page.nodes ?? 'nodes')
  if (!res.startsWith('body.') || !res.endsWith(nodes) ||
    res.length <= 'body.'.length + nodes.length) {
    return gq
  }
  return { ...gq, page: { ...page, connpath: res.slice('body.'.length, -nodes.length) } }
}


function primaryPoint<P>(points: P[], entityName: string, opname: string): P | undefined {
  return points.find((pt: P) => ownField(pt, entityName, opname)) ?? points[0]
}


function graphqlDirectSkip(opname: string, entityName: string): string {
  return 'direct-' + opname + '-' + entityName +
    ': a GraphQL point, which this direct test does not cover'
}


export {
  definitionKind,
  pointIsGraphql,
  pointGraphql,
  ownPointFirst,
  primaryPoint,
  graphqlDirectSkip,
  graphqlNeeds,
}
