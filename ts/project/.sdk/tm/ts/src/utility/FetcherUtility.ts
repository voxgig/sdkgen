
import { Context, Response } from '../types'

import { headerValue, isStream } from './MediaUtility'
import {
  hopRefusal, redirectRefused, registerCapability, resendBody, timedTransfer, transferOf,
} from './TransferUtility'


// Outside a browser a request without an agent carries the project's
// (main.kit.http.useragent): browser-shaped unless the model says otherwise,
// as several CDNs refuse a library's own.
const DEFAULT_USER_AGENT = 'PROJECTUSERAGENT'


function defaultUserAgent(fetchdef: Record<string, any>) {
  if (null == (globalThis as any).process?.versions?.node) {
    return
  }
  const headers = fetchdef.headers = fetchdef.headers || {}
  for (const name of Object.keys(headers)) {
    if ('user-agent' === name.toLowerCase()) {
      return
    }
  }
  headers['user-agent'] = DEFAULT_USER_AGENT
}


const GETONLY_ENV = 'VOXGIG_GETONLY_GUARD'


// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
function getOnlyRefusal(ctx: Context, fullurl: string, fetchdef: Record<string, any>) {
  const method = String(fetchdef.method || 'GET').toUpperCase()
  if ('TRUE' !== (globalThis as any).process?.env?.[GETONLY_ENV] || 'GET' === method) {
    return
  }
  const scheme = fullurl.indexOf('://')
  const rest = scheme < 0 ? fullurl : fullurl.slice(scheme + 3).replace(/^[^/?#]*/, '')
  const path = rest.split(/[?#]/)[0] || '/'
  return ctx.error('fetch_getonly_block', '[GET-ONLY GUARD] blocked ' + method + ' ' + path)
}


const REDIRECT_STATUS = [301, 302, 303, 307, 308]
const REDIRECT_MAX = 5
const CREDENTIAL_HEADERS = ['authorization', 'cookie', 'proxy-authorization']


// A transfer, or a request whose body was built from a binary source.
function governed(ctx: Context, fetchdef: any): boolean {
  return null != transferOf(ctx, fetchdef) || carriesFile(ctx)
}


function carriesFile(ctx: Context): boolean {
  return 0 < Object.keys((ctx as any).sources || {}).length
}


async function cancelBody(res: any): Promise<void> {
  try {
    await (res?.stream ?? res?.body)?.cancel?.()
  }
  catch (_e) { }
}


function originOf(url: string): string {
  try {
    return new URL(url).origin
  }
  catch (_e) {
    return ''
  }
}


// What another origin is not sent: a secret, by its name or by its value.
function isCredential(ctx: Context, name: string, value: any): boolean {
  return CREDENTIAL_HEADERS.includes(name.toLowerCase()) ||
    true === (ctx.utility as any).cleanSecret?.(ctx, name, value)
}


// The platform sends a custom header, and a 307's body, wherever a redirect
// points. Followed here instead: each hop passes the GET-only guard; past
// REDIRECT_MAX hops, or where a body would change origin, the 3xx answers.
async function followRedirects(
  ctx: Context, fetch: any, fullurl: string, fetchdef: Record<string, any>
): Promise<any> {
  let url = fullurl
  let def: Record<string, any> = { ...fetchdef, redirect: 'manual' }

  for (let hops = 0; ; hops++) {
    const res = await fetch(url, def)

    // A fetch that followed a redirect itself took the hop out of the rule.
    if (governed(ctx, def) && (true === res?.redirected ||
      ('string' === typeof res?.url && '' !== res.url && originOf(res.url) !== originOf(url)))) {
      await cancelBody(res)
      return redirectRefused(ctx, res.status, 'the transport followed a redirect itself')
    }

    const location = headerValue(res?.headers, 'location') || undefined
    if (null == location || !REDIRECT_STATUS.includes(res.status) || REDIRECT_MAX <= hops) {
      return res
    }

    let next: string
    try {
      next = new URL(location, url).href
    }
    catch (_e) {
      return res
    }

    // As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
    const method = String(def.method || 'GET').toUpperCase()
    const toget = 303 === res.status ? 'HEAD' !== method && 'GET' !== method :
      'POST' === method && 307 !== res.status && 308 !== res.status
    const cross = originOf(next) !== originOf(url)
    let body = toget ? undefined : def.body

    if (toget && 303 !== res.status && carriesFile(ctx)) {
      await cancelBody(res)
      return redirectRefused(ctx, res.status, 'it would send the request again without its file')
    }

    // A file transfer decides each hop for itself.
    const transfer = transferOf(ctx, def)
    if (null != transfer) {
      const to = new URL(next)
      if (cross) {
        registerCapability(ctx, to)
      }
      const resent = null == body ? { body, spent: false } : resendBody(def)
      const why = hopRefusal(ctx, transfer, def, new URL(url), to) ??
        (resent.spent ? 'its body, a stream, cannot be sent again' : undefined)
      if (null != why) {
        await cancelBody(res)
        return redirectRefused(ctx, res.status, why)
      }
      body = resent.body
    }
    else if (null != body && (cross || isStream(body))) {
      return res
    }

    const headers: Record<string, any> = {}
    for (const name of Object.keys(def.headers || {})) {
      const dropped = (toget && /^content-/i.test(name)) ||
        (cross && isCredential(ctx, name, def.headers[name]))
      if (!dropped) {
        headers[name] = def.headers[name]
      }
    }

    const nextdef: Record<string, any> = { ...def, method: toget ? 'GET' : method, headers }
    if (null == body) {
      delete nextdef.body
      delete nextdef.duplex
    }
    else {
      nextdef.body = body
    }

    const refused = getOnlyRefusal(ctx, next, nextdef)
    if (refused) {
      return refused
    }

    try {
      await res.body?.cancel?.()
    }
    catch (_e) { }

    url = next
    def = nextdef
  }
}


// Make HTTP call using library. Replace this utility for mocking etc.
async function fetcher(
  ctx: Context,
  fullurl: string,
  fetchdef: Record<string, any>
): Promise<Response | Error> {

  if ('live' !== ctx.client._mode) {
    return ctx.error('fetch_mode_block', 'Request blocked by mode: "' + ctx.client._mode +
      '" (URL was: "' + fullurl + '")')
  }

  const options = ctx.client.options()

  const getpath = ctx.utility.struct.getpath

  if (true === getpath(options, 'feature.test.active')) {
    return ctx.error('fetch_test_block', 'Request blocked as test feature is active' +
      ' (URL was: "' + fullurl + '")')
  }

  const fetch = options.system.fetch

  // The platform's fetch is the SDK's own transport; a supplied one is the
  // caller's, and a mock sends nothing.
  const refused = fetch === globalThis.fetch ? getOnlyRefusal(ctx, fullurl, fetchdef) : undefined
  if (refused) {
    return refused
  }

  defaultUserAgent(fetchdef)

  // Only where a manual redirect can be read: a browser hides its Location.
  // A transfer, or a request carrying a file, is held to the hop rule
  // whatever fetch sends it; a supplied fetch is asked not to follow.
  const supplied = fetch !== globalThis.fetch
  const readable = supplied || null != (globalThis as any).process?.versions?.node
  const follows = (!supplied || governed(ctx, fetchdef)) &&
    (null == fetchdef.redirect || 'follow' === fetchdef.redirect)

  // Elsewhere a request with a body refuses a redirect: nothing could be dropped.
  const refuses = follows && !readable && null != fetchdef.body

  const send = (def: Record<string, any>) => follows && readable ?
    followRedirects(ctx, fetch, fullurl, def) :
    fetch(fullurl, refuses ? { ...def, redirect: 'error' } : def)

  return null == transferOf(ctx, fetchdef) ? send(fetchdef) : timedTransfer(ctx, fetchdef, send)
}


export {
  fetcher,
  DEFAULT_USER_AGENT,
}
