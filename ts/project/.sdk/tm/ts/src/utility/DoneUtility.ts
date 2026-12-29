
import { Context } from '../types'


import { clean } from './CleanUtility'
import { copyValue } from './ResultBodyUtility'


function done(ctx: Context) {
  const error = ctx.utility.makeError

  cleanExplain(ctx)

  if (ctx.result && ctx.result.ok) {
    return ctx.result.resdata
  }

  return error(ctx)
}


// In place: the caller may hold the record, and a stream copies only its ctrl.
function cleanExplain(ctx: Context): void {
  const explain = ctx.ctrl.explain
  if (null == explain || 'object' !== typeof explain) {
    return
  }
  const cleaned = clean(ctx, explain)
  if (cleaned !== explain) {
    if (null != explain.fetchdef && null != cleaned.fetchdef) {
      cleaned.fetchdef = sentFetchdef(cleaned.fetchdef, explain.fetchdef)
    }
    for (const k of Object.keys(explain)) delete explain[k]
    Object.assign(explain, cleaned)
  }
  // With clean off, explain.result is the live result: makeError reads its
  // error, and the entity holds its data.
  if (null != explain.result) {
    const result = ctx.utility.struct.delprop({ ...explain.result }, 'err')
    if (cleaned === explain) {
      for (const key of Object.keys(result)) result[key] = copyValue(result[key])
    }
    explain.result = result
  }
}


// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
function sentFetchdef(cleaned: Record<string, any>, live: Record<string, any>): Record<string, any> {
  const fetchdef: Record<string, any> = {}
  for (const key of ['url', 'method', 'headers']) {
    if (undefined !== cleaned[key]) {
      fetchdef[key] = cleaned[key]
    }
  }
  const size = bodySize(live.body) ?? live.bodySize
  if (null != size) {
    fetchdef.bodySize = size
  }
  return fetchdef
}


// Characters of a string, bytes of a byte value; none for any other body.
function bodySize(body: any): number | undefined {
  if ('string' === typeof body) {
    return body.length
  }
  if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) {
    return body.byteLength
  }
  if ('undefined' !== typeof Blob && body instanceof Blob) {
    return body.size
  }
  return undefined
}


export {
  cleanExplain,
  done
}
