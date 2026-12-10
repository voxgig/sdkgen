
import { Context } from '../types'

import type { StructUtility } from './StructUtility'

import { callArgs } from './ParamUtility'
import { mediaHeaders } from './MediaUtility'
import { OPTION, option } from './OptionUtility'
import { cleanAddSensitive } from './CleanUtility'


function prepareHeaders(ctx: Context): Record<string, any> {
  const struct = ctx.utility.struct
  const clone = struct.clone
  const stringify = struct.stringify

  // A call's own headers replace the client's of the same name, whatever its case.
  const own = clone(option(ctx, OPTION.headers) || {})
  const call = ctx.ctrl?.headers
  if (null != call && 'object' === typeof call) {
    cleanAddSensitive(ctx, { headers: call })
    for (const name of Object.keys(call)) {
      const lower = name.toLowerCase()
      for (const key of Object.keys(own)) {
        if (lower === key.toLowerCase()) delete own[key]
      }
      if (null != call[name]) {
        own[name] = call[name]
      }
    }
  }

  let out = mediaHeaders(ctx.point, own)

  // A header argument replaces a default of the same name, whatever its case.
  for (const arg of callArgs(ctx, 'header')) {
    if (null != arg.val) {
      const wire = arg.wire.toLowerCase()
      for (const key of Object.keys(out)) {
        if (wire === key.toLowerCase()) delete out[key]
      }
      out[wire] = stringify(arg.val)
    }
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  const sent = callArgs(ctx, 'cookie').filter((arg) => null != arg.val)
  if (0 < sent.length) {
    const names = sent.flatMap((arg) => struct.ismap(arg.val) ?
      struct.keysof(arg.val).map((key: string) => struct.escurl(key)) : [arg.wire])
    const kept: string[] = []
    for (const key of Object.keys(out)) {
      if ('cookie' !== key.toLowerCase()) continue
      if ('string' === typeof out[key]) kept.push(...cookieKeep(out[key], names))
      delete out[key]
    }
    for (const arg of sent) {
      const pair = cookiePair(struct, arg.wire, arg.val)
      if ('' !== pair) kept.push(pair)
    }
    if (0 < kept.length) out['cookie'] = kept.join('; ')
  }

  return out
}


// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
function cookiePair(struct: StructUtility, wire: string, val: any): string {
  const esc = (v: any) => struct.escurl(struct.stringify(v))
  const pairs: string[] = struct.islist(val) ? val.map((item: any) => wire + '=' + esc(item)) :
    struct.ismap(val) ? struct.keysof(val).map((key: string) => struct.escurl(key) + '=' + esc(val[key])) :
      [wire + '=' + esc(val)]
  return pairs.join('; ')
}


// The caller's cookie pieces with the named cookies removed: a cookie is one
// `;`-delimited piece, whatever its value holds.
function cookieKeep(header: string, names: string[]): string[] {
  const kept: string[] = []
  for (const piece of header.split(';')) {
    const cookie = piece.trim()
    if ('' !== cookie && !names.includes(cookie.split('=')[0].trim())) kept.push(cookie)
  }
  return kept
}


export {
  prepareHeaders,
  cookieKeep
}
