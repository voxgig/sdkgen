
import { Context } from '../types'

import type { StructUtility } from './StructUtility'

import { callArgs } from './ParamUtility'
import { mediaHeaders } from './MediaUtility'
import { OPTION, declaredSet, option } from './OptionUtility'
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
      dropHeaders(own, [name.toLowerCase()])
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
      dropHeaders(out, [wire])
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


function dropHeaders(headers: any, names: string[]): void {
  for (const key of Object.keys(headers ?? {})) {
    if (names.includes(key.toLowerCase())) delete headers[key]
  }
}


// The control of a direct call, with the headers it passes beside it over the control's own.
function directCtrl(fetchargs: any): any {
  const ctrl = fetchargs?.ctrl || {}
  if (null == fetchargs?.headers) {
    return ctrl
  }
  const headers = { ...ctrl.headers }
  dropHeaders(headers, Object.keys(fetchargs.headers).map((name) => name.toLowerCase()))
  return { ...ctrl, headers: { ...headers, ...fetchargs.headers } }
}


// The lower-case names of the headers a call passes itself.
function ownHeaders(ctx: Context): string[] {
  const args = null == ctx.point ? [] : callArgs(ctx, 'header')
  const call: Record<string, any> = ctx.ctrl?.headers ?? {}
  return [
    ...args.filter((arg) => null != arg.val).map((arg) => arg.wire),
    ...Object.keys(call).filter((key) => null != call[key]),
  ].map((name) => name.toLowerCase())
}


// The lower-case names of the headers the schemes send a credential in.
function schemeHeaders(ctx: Context, schemes: any[], lone: boolean): string[] {
  const asked = lone ? option(ctx, OPTION['auth.name']) : undefined
  return schemes
    .flatMap((scheme) => 'hmac' === scheme?.kind ? [scheme.hmac?.header] :
      'header' === (scheme?.auth?.in ?? 'header') ? [scheme?.auth?.name, asked] : [])
    .filter((name) => 'string' === typeof name && '' !== name)
    .map((name) => name.toLowerCase())
}


// Beside a credential of the client's, a caller's header under a scheme's name
// stays only where the call passes it or its scheme lacks a credential.
function dropCallerHeaders(ctx: Context, headers: any, own: string[], lacking: any[]): void {
  const set: any[] = declaredSet(ctx)?.scheme ?? []
  const kept = [...own, ...schemeHeaders(ctx, lacking, 1 === set.length)]
  const names = [
    ...schemeHeaders(ctx, ctx.config?.sets?.[0]?.scheme ?? [], false),
    ...schemeHeaders(ctx, set, 1 === set.length),
  ]
  dropHeaders(headers, names.filter((name) => !kept.includes(name)))
}


// A redirect to another origin drops only the headers the registry knows.
function registerHeaders(ctx: Context): void {
  const set: any[] = declaredSet(ctx)?.scheme ?? []
  const names = [
    ...schemeHeaders(ctx, (ctx.config?.sets ?? []).flatMap((one: any) => one?.scheme ?? []), false),
    ...schemeHeaders(ctx, set, 1 === set.length),
  ]
  const headers: any = ctx.spec?.headers ?? {}
  for (const key of Object.keys(headers)) {
    if (null != headers[key] && names.includes(key.toLowerCase())) {
      ctx.utility.cleanAdd(ctx, ctx.utility.struct.stringify(headers[key]))
    }
  }
}


export {
  prepareHeaders,
  cookieKeep,
  directCtrl,
  dropCallerHeaders,
  dropHeaders,
  ownHeaders,
  registerHeaders,
  schemeHeaders,
}
