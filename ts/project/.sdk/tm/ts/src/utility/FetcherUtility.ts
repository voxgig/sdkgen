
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


// The `tls` option: a SHA-256 pin, bare or colon-paired, and a PEM trusted
// as the authority. Empty is unset; a pin that is not one is an error.
function tlsTrust(options: Record<string, any>): { pin: string, ca: string } | string | undefined {
  const fingerprint = 'string' === typeof options.tls?.fingerprint ? options.tls.fingerprint.trim() : ''
  const ca = 'string' === typeof options.tls?.ca ? options.tls.ca.trim() : ''
  if ('' === fingerprint && '' === ca) {
    return
  }
  const pin = fingerprint.replace(/^sha256:/i, '').replace(/:/g, '').toLowerCase()
  if ('' !== fingerprint && !/^[0-9a-f]{64}$/.test(pin)) {
    return 'tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits'
  }
  return { pin: '' === fingerprint ? '' : pin, ca }
}


// The platform's fetch takes no trust setting, so an https request under
// `tls` is sent by node:https over a socket verified here first: the pinned
// certificate stands in for the trust store, its name and dates are still
// checked, and the request is written only once the socket has passed.
function tlsFetch(trust: { pin: string, ca: string }) {
  const builtin = (globalThis as any).process.getBuiltinModule
  const tls = builtin('node:tls')
  const https = builtin('node:https')
  const net = builtin('node:net')
  const zlib = builtin('node:zlib')
  const { Readable } = builtin('node:stream')

  function verified(socket: any, host: string): Error | undefined {
    const cert = socket.getPeerCertificate()
    if (null == cert?.raw) {
      return new Error('the server presented no certificate')
    }
    if ('' !== trust.pin && trust.pin !== cert.fingerprint256.replace(/:/g, '').toLowerCase()) {
      return new Error('the server\'s certificate is not the one tls.fingerprint names')
    }
    if ('' !== trust.ca) {
      return
    }
    const now = Date.now()
    if (now < Date.parse(cert.valid_from) || Date.parse(cert.valid_to) < now) {
      return new Error('certificate verify failed: the pinned certificate is not valid now')
    }
    return tls.checkServerIdentity(host, cert)
  }

  function connect(url: URL, signal: any): Promise<any> {
    const host = url.hostname.replace(/^\[|\]$/g, '')
    return new Promise((resolve, reject) => {
      const socket = tls.connect({
        host,
        port: Number(url.port || 443),
        servername: net.isIP(host) ? undefined : host,
        ca: '' === trust.ca ? undefined : trust.ca,
        // Under a pin alone the chain is judged by verified(), before any write.
        rejectUnauthorized: '' !== trust.ca,
      })
      const abort = () => socket.destroy(signal.reason)
      signal?.addEventListener?.('abort', abort, { once: true })
      socket.once('error', reject)
      socket.once('secureConnect', () => {
        signal?.removeEventListener?.('abort', abort)
        const refused = verified(socket, host)
        if (refused) {
          socket.destroy()
          reject(refused)
        }
        else {
          socket.removeListener('error', reject)
          resolve(socket)
        }
      })
    })
  }

  async function body(def: Record<string, any>): Promise<{ data?: any, type?: string }> {
    const raw = def.body
    if (null == raw || 'string' === typeof raw || ArrayBuffer.isView(raw)) {
      return { data: raw }
    }
    if (raw instanceof ArrayBuffer) {
      return { data: new Uint8Array(raw) }
    }
    if ('function' === typeof raw.getReader) {
      return { data: Readable.fromWeb(raw) }
    }
    const framed = new globalThis.Response(raw)
    return { data: new Uint8Array(await framed.arrayBuffer()), type: framed.headers.get('content-type') || undefined }
  }

  return async function (fullurl: string, def: Record<string, any>): Promise<any> {
    const url = new URL(fullurl)
    if ('https:' !== url.protocol) {
      return globalThis.fetch(fullurl, def)
    }
    if (null != def.dispatcher) {
      throw new Error('tls cannot be honoured over a proxy dispatcher')
    }
    def.signal?.throwIfAborted?.()

    const { data, type } = await body(def)
    const headers: Record<string, any> = { ...(def.headers || {}) }
    if (null != type && !Object.keys(headers).some((n) => 'content-type' === n.toLowerCase())) {
      headers['content-type'] = type
    }
    const socket = await connect(url, def.signal)

    return new Promise((resolve, reject) => {
      const req = https.request(url, {
        method: String(def.method || 'GET').toUpperCase(),
        headers,
        // No agent, or one of its own would open (and verify) another socket.
        createConnection: () => socket,
        signal: def.signal,
      }, (res: any) => {
        const encoding = String(res.headers['content-encoding'] || '').toLowerCase().trim()
        const decoder = 'gzip' === encoding || 'x-gzip' === encoding ? zlib.createGunzip() :
          'deflate' === encoding ? zlib.createInflate() : 'br' === encoding ? zlib.createBrotliDecompress() : null
        const stream = null == decoder ? res : res.pipe(decoder)
        const empty = [101, 204, 205, 304].includes(res.statusCode) || 'HEAD' === req.method
        const out = new Headers()
        for (let i = 0; i < res.rawHeaders.length; i += 2) {
          out.append(res.rawHeaders[i], res.rawHeaders[i + 1])
        }
        const response = new globalThis.Response(empty ? null : Readable.toWeb(stream),
          { status: res.statusCode, statusText: res.statusMessage, headers: out })
        Object.defineProperty(response, 'url', { value: fullurl })
        resolve(response)
      })
      req.on('error', reject)
      if (null != data && 'function' === typeof data.pipe) {
        data.pipe(req)
      }
      else {
        req.end(data)
      }
    })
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

  const own = options.system.fetch === globalThis.fetch

  // The platform's fetch is the SDK's own transport; a supplied one is the
  // caller's, and a mock sends nothing.
  const refused = own ? getOnlyRefusal(ctx, fullurl, fetchdef) : undefined
  if (refused) {
    return refused
  }

  // A supplied fetch makes its own trust decision.
  const trust = own ? tlsTrust(options) : undefined
  if ('string' === typeof trust) {
    return ctx.error('fetch_tls', trust)
  }
  const node = null != (globalThis as any).process?.versions?.node
  if (null != trust && !node) {
    return ctx.error('fetch_tls', 'tls needs node:tls, and this platform\'s fetch takes no trust setting')
  }
  const fetch = null == trust ? options.system.fetch : tlsFetch(trust)

  defaultUserAgent(fetchdef)

  // Only where a manual redirect can be read: a browser hides its Location.
  // A transfer, or a request carrying a file, is held to the hop rule
  // whatever fetch sends it; a supplied fetch is asked not to follow.
  const readable = !own || node
  const follows = (own || governed(ctx, fetchdef)) &&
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
  getOnlyRefusal,
  DEFAULT_USER_AGENT,
}
