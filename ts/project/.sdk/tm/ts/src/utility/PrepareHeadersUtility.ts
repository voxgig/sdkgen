
import { Context } from '../types'

import type { StructUtility } from './StructUtility'

import { callArgs } from './ParamUtility'
import type { CallArg } from './ParamUtility'
import { mediaHeaders } from './MediaUtility'
import { OPTION, declaredSet, option } from './OptionUtility'
import { cleanAddSensitive } from './CleanUtility'
import { hasText, headerMap, headerText, nameMap, partUrl, wireText } from './PlainUtility'


function prepareHeaders(ctx: Context): Record<string, any> {
  const struct = ctx.utility.struct
  const clone = struct.clone

  // A call's own headers replace the client's of the same name, whatever its case.
  const own = clone(option(ctx, OPTION.headers) || {})
  const call = headerMap(ctx.ctrl?.headers)
  if (null != call) {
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
  for (const arg of carriedArgs(ctx, 'header')) {
    const wire = arg.wire.toLowerCase()
    dropHeaders(out, [wire])
    out[wire] = headerText(wire, arg.val)
  }

  // A cookie argument travels in the cookie header, form serialized and
  // percent-encoded, replacing a same-named cookie the caller's headers send.
  const sent = carriedArgs(ctx, 'cookie')
  if (0 < sent.length) {
    const names = sent.flatMap((arg) => struct.ismap(arg.val) && !hasText(arg.val) ?
      struct.keysof(arg.val).map((key: string) => struct.escurl(key)) : [arg.wire])
    const pairs = sent.map((arg) => cookiePair(struct, arg.wire, arg.val)).filter((pair) => '' !== pair)
    setCookies(out, [...sentCookies(out, names), ...pairs])
  }

  // One cookie header goes out, however often the caller spells its name.
  if (1 < Object.keys(out).filter((key) => 'cookie' === key.toLowerCase()).length) {
    setCookies(out, sentCookies(out, []))
  }

  return out
}


// An argument that the entity's match holds gives way to the call's own headers.
function carriedArgs(ctx: Context, kind: string): CallArg[] {
  const headers = headerMap(ctx.ctrl?.headers)
  const own = [...Object.keys(headers ?? {}).map((name) => placed('header', name)),
    ...cookieNames(sentCookies(headers, []))]
  return callArgs(ctx, kind).filter((arg) =>
    null != arg.val && !(arg.held && own.includes(placed(kind, arg.wire))))
}


// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
function cookiePair(struct: StructUtility, wire: string, val: any): string {
  const esc = (v: any) => struct.escurl(wireText(v))
  const own = hasText(val)
  const pairs: string[] = !own && struct.islist(val) ? val.map((item: any) => wire + '=' + esc(item)) :
    !own && struct.ismap(val) ? struct.keysof(val).map((key: string) => struct.escurl(key) + '=' + esc(val[key])) :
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


// The cookies these headers send, however the header is spelled, less the named ones.
function sentCookies(headers: any, names: string[]): string[] {
  return Object.keys(headers ?? {})
    .filter((key) => 'cookie' === key.toLowerCase() && 'string' === typeof headers[key])
    .flatMap((key) => cookieKeep(headers[key], names))
}


function setCookies(headers: any, cookies: string[]): void {
  dropHeaders(headers, ['cookie'])
  if (0 < cookies.length) {
    headers.cookie = cookies.join('; ')
  }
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
  const headers = { ...nameMap(ctrl.headers) }
  dropHeaders(headers, Object.keys(fetchargs.headers).map((name) => name.toLowerCase()))
  return { ...ctrl, headers: { ...headers, ...fetchargs.headers } }
}


// A name after the place it is sent in. A header's has no case; a cookie's
// and a query parameter's have one.
function placed(where: string, name: string): string {
  return where + ':' + ('header' === where ? name.toLowerCase() : name)
}


function parted(pair: string): [string, string] {
  const at = pair.indexOf('=')
  return at < 0 ? [pair.trim(), ''] : [pair.slice(0, at).trim(), pair.slice(at + 1).trim()]
}


function unescaped(text: string): string {
  try {
    return decodeURIComponent(text)
  }
  catch (_err) {
    return text
  }
}


function pathQuery(path: any): [string, string][] {
  const query = 'string' === typeof path ? partUrl(path)[1].slice(1) : ''
  return query.split('&').filter((pair) => '' !== pair).map(parted)
    .map(([name, value]) => [unescaped(name), value])
}


function cookieNames(cookies: string[]): string[] {
  return cookies.map((cookie) => placed('cookie', parted(cookie)[0]))
}


function namesIn(headers: any, query: any, path: any): string[] {
  const set = (bag: any) => Object.keys(bag ?? {}).filter((key) => null != bag[key])
  return [
    ...set(headers).map((name) => placed('header', name)),
    ...cookieNames(sentCookies(headers, [])),
    ...[...set(query), ...pathQuery(path).map(([name]) => name)].map((name) => placed('query', name)),
  ]
}


// The names a call passes itself: in its headers, its declared header and
// cookie arguments, the query of a direct call or of the path, and the headers
// that its link states. A query argument gives way to the client's credential:
// the types name it, so a call may pass a placeholder there.
function ownNames(ctx: Context): string[] {
  const point: any = ctx.point
  const struct = ctx.utility?.struct
  const given = (kind: string) => null == point ? [] : carriedArgs(ctx, kind)
  const cookies = given('cookie').map((arg) => cookiePair(struct, arg.wire, arg.val))
  const direct = ctx.out?.direct
  return [
    ...given('header').map((arg) => placed('header', arg.wire)),
    ...cookieNames(cookieKeep(cookies.join(';'), [])),
    ...namesIn(headerMap(ctx.ctrl?.headers), direct?.query, direct?.path ?? point?.orig),
    ...namesIn(direct?.headers, undefined, undefined),
  ]
}


function sentNames(ctx: Context): string[] {
  const spec: any = ctx.spec
  return namesIn(spec?.headers, spec?.query, spec?.path)
}


function schemeNames(ctx: Context, schemes: any[], lone: boolean): string[] {
  const asked = lone ? option(ctx, OPTION['auth.name']) : undefined
  return schemes.flatMap((scheme) => {
    const signs = 'hmac' === scheme?.kind
    const where = signs ? 'header' : scheme?.auth?.in ?? 'header'
    return (signs ? [scheme.hmac?.header] : [scheme?.auth?.name, asked])
      .filter((name) => 'string' === typeof name && '' !== name)
      .map((name) => placed(where, name))
  })
}


// The names these sets and the client's own send a credential under.
function credentialNames(ctx: Context, sets?: any[]): string[] {
  const set: any[] = declaredSet(ctx)?.scheme ?? []
  return [
    ...schemeNames(ctx, (sets ?? []).flatMap((one: any) => one?.scheme ?? []), false),
    ...schemeNames(ctx, set, 1 === set.length),
  ]
}


// Beside a credential of the client's, what the caller set under a scheme's
// name stays only where the call passes it or its scheme lacks a credential.
// Takes the rest out of the headers, and returns the query parameters that go.
function dropCaller(ctx: Context, headers: any, own: string[], lacking: any[]): string[] {
  const kept = [...own, ...schemeNames(ctx, lacking, 1 === declaredSet(ctx)?.scheme?.length)]
  const names = credentialNames(ctx, ctx.config?.sets?.slice(0, 1))
    .filter((name) => !kept.includes(name))
  const sentIn = (where: string) =>
    names.filter((name) => name.startsWith(where + ':')).map((name) => name.slice(where.length + 1))
  dropHeaders(headers, sentIn('header'))
  const cookies = sentCookies(headers, sentIn('cookie'))
  if (cookies.length < sentCookies(headers, []).length) {
    setCookies(headers, cookies)
  }
  return sentIn('query')
}


// A value the caller sends under a scheme's name is a credential: a redirect
// to another origin and a cleaned copy drop only what the registry knows.
function registerCaller(ctx: Context): void {
  const { headers, query, path, params } = (ctx.spec ?? {}) as any
  const names = credentialNames(ctx, ctx.config?.sets)
  const add = (where: string, name: string, ...values: any[]) => {
    for (const value of names.includes(placed(where, name)) ? values : []) {
      if (null != value) {
        ctx.utility.cleanAdd(ctx, wireText(value))
      }
    }
  }
  for (const key of Object.keys(headers ?? {})) {
    add('header', key, headers[key])
  }
  for (const [name, value] of sentCookies(headers, []).map(parted)) {
    add('cookie', name, value, unescaped(value))
  }
  for (const key of Object.keys(query ?? {})) {
    add('query', key, query[key])
  }
  for (const [name, value] of pathQuery(path)) {
    const param = /^\{(.*)\}$/.exec(value)
    add('query', name, ...(null == param ? [value, unescaped(value)] : [params?.[param[1]]]))
  }
}


export {
  prepareHeaders,
  carriedArgs,
  credentialNames,
  directCtrl,
  dropCaller,
  dropHeaders,
  ownNames,
  placed,
  registerCaller,
  schemeNames,
  sentCookies,
  sentNames,
  setCookies,
}
