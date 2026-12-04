
const { isStream } = require('./MediaUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Response>} Response */


// Outside a browser a request without an agent carries the project's
// (main.kit.http.useragent): browser-shaped unless the model says otherwise,
// as several CDNs refuse a library's own.
const DEFAULT_USER_AGENT = 'PROJECTUSERAGENT'


/**
 * @param {Record<string, any>} fetchdef
 * @returns {any}
 */
function defaultUserAgent(fetchdef) {
  if (null == globalThis.process?.versions?.node) {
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
/**
 * @param {Context} ctx
 * @param {string} fullurl
 * @param {Record<string, any>} fetchdef
 * @returns {any}
 */
function getOnlyRefusal(ctx, fullurl, fetchdef) {
  const method = String(fetchdef.method || 'GET').toUpperCase()
  if ('TRUE' !== globalThis.process?.env?.[GETONLY_ENV] || 'GET' === method) {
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


/**
 * @param {string} url
 * @returns {string}
 */
function originOf(url) {
  try {
    return new URL(url).origin
  }
  catch (_e) {
    return ''
  }
}


// What another origin is not sent: a secret, by its name or by its value.
/**
 * @param {Context} ctx
 * @param {string} name
 * @param {any} value
 * @returns {boolean}
 */
function isCredential(ctx, name, value) {
  return CREDENTIAL_HEADERS.includes(name.toLowerCase()) ||
    true === ctx.utility.cleanSecret?.(ctx, name, value)
}


// The platform sends a custom header, and a 307's body, wherever a redirect
// points. Followed here instead: each hop passes the GET-only guard; past
// REDIRECT_MAX hops, or where a body would change origin, the 3xx answers.
/**
 * @param {Context} ctx
 * @param {any} fetch
 * @param {string} fullurl
 * @param {Record<string, any>} fetchdef
 * @returns {Promise<any>}
 */
async function followRedirects(ctx, fetch, fullurl, fetchdef) {
  let url = fullurl
  /** @type {Record<string, any>} */
  let def = { ...fetchdef, redirect: 'manual' }

  for (let hops = 0; ; hops++) {
    const res = await fetch(url, def)
    const location = res?.headers?.get?.('location')
    if (null == location || !REDIRECT_STATUS.includes(res.status) || REDIRECT_MAX <= hops) {
      return res
    }

    let next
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
    const body = toget ? undefined : def.body

    if (null != body && (cross || isStream(body))) {
      return res
    }

    /** @type {Record<string, any>} */
    const headers = {}
    for (const name of Object.keys(def.headers || {})) {
      const dropped = (toget && /^content-/i.test(name)) ||
        (cross && isCredential(ctx, name, def.headers[name]))
      if (!dropped) {
        headers[name] = def.headers[name]
      }
    }

    /** @type {Record<string, any>} */
    const nextdef = { ...def, method: toget ? 'GET' : method, headers }
    if (null == body) {
      delete nextdef.body
      delete nextdef.duplex
    }

    const refused = getOnlyRefusal(ctx, next, nextdef)
    if (refused) {
      return refused
    }

    // A signature covers one request, so a same-origin hop is signed afresh;
    // a cross-origin hop has already lost the signature with the credentials.
    const signer = ctx.client?._signer
    const signed = cross || null == signer ? nextdef : await signer(ctx, next, nextdef)
    if (signed instanceof Error) {
      return signed
    }

    try {
      await res.body?.cancel?.()
    }
    catch (_e) { }

    url = next
    def = signed
  }
}


// The `tls` option: a SHA-256 pin, bare or colon-paired, and a PEM trusted
// as the authority. Empty is unset; a pin that is not one is an error.
/**
 * @param {Record<string, any>} options
 * @returns {{ pin: string, ca: string } | string | undefined}
 */
function tlsTrust(options) {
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
/**
 * @param {{ pin: string, ca: string }} trust
 * @returns {any}
 */
function tlsFetch(trust) {
  const builtin = globalThis.process.getBuiltinModule
  const tls = builtin('node:tls')
  const https = builtin('node:https')
  const net = builtin('node:net')
  const zlib = builtin('node:zlib')
  const { Readable } = builtin('node:stream')

  /**
   * @param {any} socket
   * @param {string} host
   * @returns {Error | undefined}
   */
  function verified(socket, host) {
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

  /**
   * @param {URL} url
   * @param {any} signal
   * @returns {Promise<any>}
   */
  function connect(url, signal) {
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

  /**
   * @param {Record<string, any>} def
   * @returns {Promise<{ data?: any, type?: string }>}
   */
  async function body(def) {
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

  return async function (/** @type {string} */ fullurl, /** @type {Record<string, any>} */ def) {
    const url = new URL(fullurl)
    if ('https:' !== url.protocol) {
      return globalThis.fetch(fullurl, def)
    }
    if (null != def.dispatcher) {
      throw new Error('tls cannot be honoured over a proxy dispatcher')
    }
    def.signal?.throwIfAborted?.()

    const { data, type } = await body(def)
    const headers = { ...(def.headers || {}) }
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
      }, (/** @type {any} */ res) => {
        const encoding = String(res.headers['content-encoding'] || '').toLowerCase().trim()
        const decoder = 'gzip' === encoding || 'x-gzip' === encoding ? zlib.createGunzip() :
          'deflate' === encoding ? zlib.createInflate() : 'br' === encoding ? zlib.createBrotliDecompress() : null
        const stream = null == decoder ? res : res.pipe(decoder)
        const empty = [101, 204, 205, 304].includes(res.statusCode) || 'HEAD' === req.method
        const out = new Headers()
        for (let i = 0; i < res.rawHeaders.length; i += 2) {
          out.append(res.rawHeaders[i], res.rawHeaders[i + 1])
        }
        const response = new globalThis.Response(empty ? null : /** @type {any} */ (Readable.toWeb(stream)),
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
/**
 * @param {Context} ctx
 * @param {string} fullurl
 * @param {Record<string, any>} fetchdef
 * @returns {Promise<Response | Error>}
 */
async function fetcher(ctx, fullurl, fetchdef) {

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
  const node = null != globalThis.process?.versions?.node
  if (null != trust && !node) {
    return ctx.error('fetch_tls', 'tls needs node:tls, and this platform\'s fetch takes no trust setting')
  }
  const fetch = null == trust ? options.system.fetch : tlsFetch(trust)

  defaultUserAgent(fetchdef)

  // Only where a manual redirect can be read: a browser hides its Location.
  const readable = node
  const follows = own &&
    (null == fetchdef.redirect || 'follow' === fetchdef.redirect)

  // Elsewhere a request with a body refuses a redirect: nothing could be dropped.
  const refuses = follows && !readable && null != fetchdef.body

  const response = follows && readable ? await followRedirects(ctx, fetch, fullurl, fetchdef) :
    await fetch(fullurl, refuses ? { ...fetchdef, redirect: 'error' } : fetchdef)

  return response
}

module.exports = {
  fetcher,
  getOnlyRefusal,
  DEFAULT_USER_AGENT,
}
