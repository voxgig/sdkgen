
import { Context } from '../types'

import { OPTION, option } from './OptionUtility'


function originOf(url: string): string {
  try {
    return new URL(url).origin
  }
  catch (_e) {
    return ''
  }
}


// The origins a link declares for itself; the model's bn.link.origins.
function linkOrigins(link?: any): string[] {
  return Array.isArray(link?.origins) ? link.origins : []
}


// The API's origins: the client's base, a server the context's point
// declares, and an origin the link declares, compared by exact origin. A URL
// that does not parse, and a server still naming a variable, name none.
function apiOrigin(ctx: Context, url: string, link?: any): boolean {
  const origin = 'string' === typeof url ? originOf(url) : ''
  if ('' === origin || 'null' === origin) {
    return false
  }
  const point: any = (ctx as any)?.point
  const servers: any[] = Array.isArray(point?.servers) ? point.servers : []
  return [option(ctx, OPTION.base), ...servers.map((server: any) => server?.url), ...linkOrigins(link)]
    .some((declared: any) => 'string' === typeof declared && !/[{}]/.test(declared) &&
      origin === originOf(declared))
}


// A bare request is a fetch definition whose `bare` key holds its headers as
// fetch reads them. No wrapper adds to it, signs it or answers its refusal
// with a credential; the base transport refuses it unless its headers still
// read the same, and sends that record.
function markBare(fetchdef: Record<string, any>): Record<string, any> {
  fetchdef.bare = Object.freeze(headerRecord(fetchdef.headers) ?? Object.create(null))
  return fetchdef
}


function isBare(fetchdef: any): boolean {
  return null != fetchdef && null != fetchdef.bare && 'object' === typeof fetchdef.bare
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


function bareRefusal(ctx: Context, fetchdef: Record<string, any>): Error | undefined {
  const built: Record<string, string> = fetchdef.bare
  const now = headerRecord(fetchdef.headers)
  if (null == now) {
    return ctx.error('binary_link_refused',
      'a request to another origin carries headers that cannot be read')
  }
  const names = [...new Set([...Object.keys(built), ...Object.keys(now)])]
    .filter((name) => built[name] !== now[name]).sort()
  return 0 === names.length ? undefined : ctx.error('binary_link_refused',
    'a request to another origin had its headers changed after it was built: ' + names.join(', '))
}


export {
  apiOrigin,
  bareRefusal,
  isBare,
  linkOrigins,
  markBare,
  originOf,
}
