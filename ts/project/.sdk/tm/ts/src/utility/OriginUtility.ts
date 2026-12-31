
import { Context } from '../types'

import { DERIVED, OPTION, option } from './OptionUtility'


function originOf(url: string): string {
  try {
    return new URL(url).origin
  }
  catch (_e) {
    return ''
  }
}


function linkOrigins(link?: any): string[] {
  return Array.isArray(link?.origins) ? link.origins : []
}


const SERVER_VARIABLE = /\{([^{}]+)\}/g
// A variable that opens the URL stands for its origin, as apidef reads it.
const ORIGIN_VARIABLE = /^\{[^{}]+\}($|[/?#])/


function text(value: any): string {
  return 'string' === typeof value ? value : ''
}


function own(map: any, name: string): string {
  return null != map && 'object' === typeof map && Object.prototype.hasOwnProperty.call(map, name) ?
    text(map[name]) : ''
}


// A point's server as the client reaches it: each variable at the caller's
// value by its name, else its default, else, in test mode, a stand-in.
function serverUrl(ctx: Context, server: any): { url: string, missing: string[] } {
  const given = option(ctx, DERIVED.server)?.variable
  const testmode = true === option(ctx, DERIVED.testmode)
  const missing: string[] = []
  const declared = text(server?.template) || text(server?.url)
  let url = declared.replace(SERVER_VARIABLE,
    (whole: string, name: string) => {
      const value = own(given, name) || own(server?.variables, name)
      if ('' !== value) return value
      if (testmode) return 'test-' + name
      missing.push(name)
      return whole
    })
  if (0 < missing.length) {
    return { url, missing }
  }
  if (ORIGIN_VARIABLE.test(declared) && !/^([a-z][a-z0-9+.-]*:)?\/\//i.test(url) && !url.startsWith('/')) {
    url = 'https://' + url
  }
  const base = text(option(ctx, OPTION.base))
  if ('' !== url && !/^[a-z][a-z0-9+.-]*:/i.test(url) && '' !== base) {
    try {
      url = new URL(url, base).href
    }
    catch (_e) { }
  }
  return { url, missing }
}


// The API's origins: the client's base, a server the point declares, an
// origin the link declares, and, without a base, a direct() call's URL. A
// server with a variable left names none.
function apiOrigin(ctx: Context, url: string, link?: any): boolean {
  const origin = 'string' === typeof url ? originOf(url) : ''
  if ('' === origin || 'null' === origin) {
    return false
  }
  const base = option(ctx, OPTION.base)
  const point: any = (ctx as any)?.point
  const servers = (Array.isArray(point?.servers) ? point.servers : [])
    .map((server: any) => serverUrl(ctx, server))
    .filter((server: any) => 0 === server.missing.length).map((server: any) => server.url)
  const direct = '' === text(base) ? (ctx as any)?.out?.direct?.path : undefined
  return [base, ...servers, ...linkOrigins(link), direct]
    .some((declared: any) => 'string' === typeof declared && !/[{}]/.test(declared) &&
      origin === originOf(declared))
}


type BareRecord = { url: string, method: string, headers: Record<string, string> }


// The link whose URL a transfer is at: its definition's, else its call's.
function linkOf(ctx: any, fetchdef?: any): any {
  return (fetchdef?.transfer ?? ctx?.transfer ?? ctx?.ctrl?.transfer)?.link
}


// A bare request's `bare` key holds its URL, method and headers as built,
// and bareRequest records the same on its call, so a wrapper that rebuilds
// the definition does not lose it. No wrapper signs it or adds to it, and it
// is refused unless all three still read as built.
function markBare(url: string, fetchdef: Record<string, any>): Record<string, any> {
  fetchdef.bare = Object.freeze({
    url,
    method: String(fetchdef.method || 'GET').toUpperCase(),
    headers: Object.freeze(headerRecord(fetchdef.headers) ?? Object.create(null)),
  })
  return fetchdef
}


function isBare(fetchdef: any): boolean {
  return null != fetchdef && null != fetchdef.bare && 'object' === typeof fetchdef.bare
}


// The client's own `tls` trust judges the API's origins, and where a request that is not bare began.
function trustHolds(ctx: Context, url: string, first: string, fetchdef: any): boolean {
  return (!isBare(fetchdef) && originOf(first) === originOf(url)) ||
    apiOrigin(ctx, url, linkOf(ctx, fetchdef))
}


// The record of a bare request: its definition's, else its call's latest for
// the URL, an ended one too: an attempt given up on can still come. One to
// neither such a URL nor one of the API's origins is bare with its URL changed.
function bareOf(ctx: Context, url: string, fetchdef: any): BareRecord | undefined {
  if (isBare(fetchdef)) {
    return fetchdef.bare
  }
  const { bare, bared } = (ctx as any)?.out ?? {}
  const live: BareRecord[] = Array.isArray(bare) ? bare : []
  const calls: BareRecord[] = [...(Array.isArray(bared) ? bared : []), ...live].reverse()
  const same = calls.find((record: BareRecord) => url === record.url)
  if (null != same || 0 === calls.length) {
    return same
  }
  const ours = apiOrigin(ctx, url, linkOf(ctx, fetchdef)) || (0 === live.length && '' === originOf(url))
  return ours ? undefined : calls[0]
}


function headerRecord(headers: any): Record<string, string> | undefined {
  let read: Headers
  try {
    read = new Headers(headers || undefined)
  }
  catch (_e) {
    return undefined
  }
  const out: Record<string, string> = Object.create(null)
  read.forEach((value: string, name: string) => {
    out[name] = name in out ? out[name] + ', ' + value : value
  })
  return out
}


function bareRefusal(ctx: Context, url: string, fetchdef: Record<string, any>,
  built: BareRecord): Error | undefined {
  const changed = url !== built.url ? 'URL' :
    String(fetchdef.method || 'GET').toUpperCase() !== built.method ? 'method' : undefined
  if (null != changed) {
    return ctx.error('binary_link_refused',
      'a request to another origin had its ' + changed + ' changed after it was built')
  }
  const now = headerRecord(fetchdef.headers)
  if (null == now) {
    return ctx.error('binary_link_refused',
      'a request to another origin carries headers that cannot be read')
  }
  const names = [...new Set([...Object.keys(built.headers), ...Object.keys(now)])]
    .filter((name) => built.headers[name] !== now[name]).sort()
  return 0 === names.length ? undefined : ctx.error('binary_link_refused',
    'a request to another origin had its headers changed after it was built: ' + names.join(', '))
}


// A bare request as sent, with its own headers and none of the platform's
// credentials, else refused; any other request as it is.
function bareChecked(ctx: Context, url: string, fetchdef: Record<string, any>):
  Record<string, any> | Error {
  const bare = bareOf(ctx, url, fetchdef)
  return null == bare ? fetchdef : bareRefusal(ctx, url, fetchdef, bare) ??
    { ...fetchdef, headers: { ...bare.headers }, credentials: 'omit', bare }
}


// The check in front of the transport the client installed: its own, the mock or a caller's fetcher.
function bareGuard(inner: (ctx: Context, url: string, fetchdef: any) => Promise<any>) {
  return async function (ctx: Context, url: string, fetchdef: any): Promise<any> {
    const checked = bareChecked(ctx, url, fetchdef)
    return checked instanceof Error ? checked : inner(ctx, url, checked)
  }
}


export type { BareRecord }

export {
  apiOrigin,
  bareChecked,
  bareGuard,
  bareOf,
  bareRefusal,
  isBare,
  linkOf,
  linkOrigins,
  markBare,
  originOf,
  serverUrl,
  trustHolds,
}
