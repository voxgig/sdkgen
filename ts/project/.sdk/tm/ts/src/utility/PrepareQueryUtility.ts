
import { Context } from '../types'

import { callArgs, paramDefault } from './ParamUtility'


function prepareQuery(ctx: Context): Record<string, any> {
  const utility = ctx.utility
  const struct = utility.struct
  const items = struct.items

  const point = ctx.point
  let params = point.params
  let reqmatch = ctx.reqmatch

  params = params || []
  reqmatch = reqmatch || {}

  // A path parameter travels in the path. The generated config lists them as
  // args.params, which prepareParams reads; params is the older list of names.
  const inpath: string[] = params.concat(
    (point.args?.params || []).map((p: any) => p?.name))

  // A query parameter travels under the name the definition gives it, its
  // orig, which the model may have renamed for the caller.
  const wire: Record<string, string> = Object.create(null)
  const declared: string[] = []
  for (const q of (point.args?.query || [])) {
    if ('string' === typeof q?.name) {
      declared.push(q.name)
      if ('string' === typeof q?.orig && '' !== q.orig) {
        wire[q.name] = q.orig
      }
    }
  }

  // A header or cookie argument travels in the headers, and a field the point's
  // body declares in the body, unless a query parameter shares its name.
  const elsewhere: string[] = (point.args?.header || []).concat(point.args?.cookie || [])
    .map((a: any) => a?.name)
    .concat(Array.isArray(point.fields) ? point.fields : [])
    .filter((name: string) => !declared.includes(name))

  const out: Record<string, any> = {}
  for (let [key, val] of items(reqmatch)) {
    if (null != val && '$action' !== key && !inpath.includes(key) && !elsewhere.includes(key)) {
      out[wire[key] ?? key] = val
    }
  }

  // A create or update passes its query arguments in its data, and the
  // client's params option gives one the call does not.
  for (const arg of callArgs(ctx, 'query')) {
    if (inpath.includes(arg.name)) {
      continue
    }
    let val = arg.val
    if (null == val && null == struct.getprop(out, arg.wire)) {
      val = paramDefault(ctx, arg.name, arg.wire)
    }
    if (null != val) {
      out[arg.wire] = val
    }
  }

  return out
}


export {
  prepareQuery
}
