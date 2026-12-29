
import { Context, Point } from '../types'

import { callArgs } from './ParamUtility'
import { plainRecord } from './PlainUtility'
import { formPath } from './TransformResponseUtility'

function transformRequest(ctx: Context) {
  const spec = ctx.spec
  const utility = ctx.utility
  const point = ctx.point
  const { clone, getpath, isfunc, transform } = utility.struct

  if (spec) {
    spec.step = 'reqform'
  }

  try {
    const reqform = point.transform.req
    if (isfunc(reqform)) {
      return stripAction(reqform(ctx))
    }

    // A hook may have set it.
    ctx.reqdata = plainRecord(ctx.reqdata)
    const data = omit(ctx.reqdata, routedArgNames(ctx))
    const fields = bodyFields(reqform)
    if (null == fields) {
      const path = formPath(reqform)
      // A copy, since a step or a hook may write into the body.
      return stripAction(null == path ? transform({ reqdata: data }, reqform) :
        clone(getpath({ reqdata: data }, path)))
    }

    const body = transform({ reqdata: canonical(data, fields) }, reqform)
    return stripAction(passThrough(ctx, data, body, fields))
  }
  catch (err) {
    return utility.makeError(ctx, err)
  }
}




const FIELD_REF = /^`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`$/


// The [original, canonical] name pairs of a request transform that maps each
// top-level body field to one request data field; null for any other shape.
function bodyFields(reqform: any): [string, string][] | null {
  if (!isPlainMap(reqform) || 0 === Object.keys(reqform).length) {
    return null
  }

  const fields: [string, string][] = []
  for (const key of Object.keys(reqform)) {
    const ref = 'string' === typeof reqform[key] ? FIELD_REF.exec(reqform[key]) : null
    if (null == ref) {
      return null
    }
    fields.push([key, ref[1]])
  }

  return fields
}


// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
function canonical(data: any, fields: [string, string][]): any {
  if (!isPlainMap(data)) {
    return data
  }

  let out = data
  for (const [orig, canon] of fields) {
    if (orig !== canon && null == own(data, canon) && null != own(data, orig)) {
      out = out === data ? copy(data) : out
      put(out, canon, data[orig])
    }
  }

  return out
}


// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
function canonicalRequest(point: Point | undefined, data: any): any {
  const fields = bodyFields(point?.transform?.req)
  if (null == fields || !isPlainMap(data)) {
    return data
  }

  const out = copy(canonical(data, fields))
  const canons = new Set(fields.map(([, canon]) => canon))
  for (const [orig] of fields) {
    if (!canons.has(orig)) {
      delete out[orig]
    }
  }

  return out
}


// A field the point neither sends nor routes keeps the name the caller gave.
function passThrough(ctx: Context, data: any, body: any, fields: [string, string][]): any {
  const kind = ctx.point?.body?.kind
  if (!isPlainMap(data) || !isPlainMap(body) || 'form' === kind || 'multipart' === kind) {
    return body
  }

  const known = new Set(fields.flat().concat(pointNames(ctx.point)))
  for (const key of Object.keys(data)) {
    if (!key.startsWith('$') && !known.has(key) && !Object.prototype.hasOwnProperty.call(body, key)) {
      put(body, key, data[key])
    }
  }

  return body
}


// Every name, in either spelling, of a point's arguments and its id alias.
function pointNames(point: Point | undefined): string[] {
  const names: string[] = []
  for (const kind of ['params', 'header', 'cookie', 'query']) {
    for (const arg of point?.args?.[kind] || []) {
      names.push(arg?.name, arg?.orig)
    }
  }
  for (const [key, val] of Object.entries(point?.alias || {})) {
    names.push(key, val as string)
  }
  return names.filter((name) => 'string' === typeof name)
}


function isPlainMap(val: any): boolean {
  return null != val && 'object' === typeof val && !Array.isArray(val)
}


function own(map: any, key: string): any {
  return Object.prototype.hasOwnProperty.call(map, key) ? map[key] : undefined
}


function copy(map: any): Record<string, any> {
  const out: Record<string, any> = {}
  for (const key of Object.keys(map)) {
    put(out, key, map[key])
  }
  return out
}


// `__proto__` is a legal field name; plain assignment would set the prototype.
function put(map: Record<string, any>, key: string, val: any): void {
  Object.defineProperty(map, key, { value: val, enumerable: true, writable: true, configurable: true })
}


function stripAction(reqdata: any) {
  return omit(reqdata, ['$action'])
}


// A header, cookie or query argument travels where prepareHeaders or
// prepareQuery sends it, and a `path` one in the URL, so the body is built
// from the request data without it, unless the point marks it as a field the
// body keeps.
function routedArgNames(ctx: Context): string[] {
  return ['header', 'cookie', 'query', 'path'].flatMap((kind) => callArgs(ctx, kind))
    .map((arg) => arg.name)
    .filter((name) => !fieldArg(ctx, name))
}


function fieldArg(ctx: Context, name: string): boolean {
  return ['header', 'cookie', 'query'].some((kind) =>
    (ctx.point?.args?.[kind] || []).some((arg: any) => name === arg?.name && true === arg?.field))
}


function omit(reqdata: any, names: string[]) {
  if (null == reqdata || 'object' !== typeof reqdata || Array.isArray(reqdata)) {
    return reqdata
  }

  if (!names.some((name) => Object.prototype.hasOwnProperty.call(reqdata, name))) {
    return reqdata
  }

  const body: Record<string, any> = {}
  for (const key of Object.keys(reqdata)) {
    if (names.includes(key)) {
      continue
    }
    put(body, key, reqdata[key])
  }

  return body
}

export {
  transformRequest,
  canonicalRequest,
}
