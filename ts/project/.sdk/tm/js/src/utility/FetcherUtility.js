
const { headerValue, isStream, defineHeader } = require('./MediaUtility')
const {
  PIECE, cancelBody, checkEmpty, hopRefusal, redirectRefused, registerCapability, resendBody,
  timedTransfer, transferOf,
} = require('./TransferUtility')
const { toBytes } = require('./BinaryUtility')
const { OPTION, featureOption, option } = require('./OptionUtility')
const { apiOrigin, bareChecked, isBare, linkOf, markBare, originOf, trustHolds } = require('./OriginUtility')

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


// The platform's fetch as this module found it; one installed over it later,
// a test's mock among them, is a fetch of its own and keeps its requests.
const PLATFORM_FETCH = globalThis.fetch


const REDIRECT_STATUS = [301, 302, 303, 307, 308]
const REDIRECT_MAX = 5
const FILE_REDIRECT = [301, 302, 307, 308]
const CREDENTIAL_HEADERS = ['authorization', 'cookie', 'proxy-authorization']


// A transfer, or a request whose body was built from a binary source.
/**
 * @param {Context} ctx
 * @param {Record<string, any>} fetchdef
 * @returns {boolean}
 */
function governed(ctx, fetchdef) {
  return null != transferOf(ctx, fetchdef) || carriesFile(ctx)
}


/**
 * @param {Context} ctx
 * @returns {boolean}
 */
function carriesFile(ctx) {
  return 0 < Object.keys(ctx.sources || {}).length
}


// Whether a request's body is a file, its operation's or one written by a link.
/**
 * @param {Context} ctx
 * @param {Record<string, any>} fetchdef
 * @returns {boolean}
 */
function sendsFile(ctx, fetchdef) {
  return carriesFile(ctx) ||
    (null != fetchdef.body && 'write' === transferOf(ctx, fetchdef)?.direction)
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
  let left = false
  const link = linkOf(ctx, fetchdef)

  for (let hops = 0; ; hops++) {
    const res = await fetch(url, def)

    // A fetch that followed a redirect itself took the hop out of the rule.
    if (governed(ctx, def) && (true === res?.redirected ||
      ('string' === typeof res?.url && '' !== res.url && originOf(res.url) !== originOf(url)))) {
      await cancelBody(res)
      return redirectRefused(ctx, res.status, 'the transport followed a redirect itself')
    }

    // A request that carries a file never resolves on a redirect it leaves.
    const filed = null == transferOf(ctx, def) && carriesFile(ctx) && FILE_REDIRECT.includes(res?.status)
    const unfollowed = async (/** @type {string} */ why) => {
      await cancelBody(res)
      return redirectRefused(ctx, res.status, why)
    }

    const location = headerValue(res?.headers, 'location') || undefined
    if (null == location || !REDIRECT_STATUS.includes(res.status) || REDIRECT_MAX <= hops) {
      return !filed ? res : unfollowed(null == location ? 'it names no location' :
        'it is past the redirect limit')
    }

    let next
    try {
      next = new URL(location, url).href
    }
    catch (_e) {
      return !filed ? res : unfollowed('its location is not a URL')
    }

    // As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
    const method = String(def.method || 'GET').toUpperCase()
    const toget = 303 === res.status ? 'HEAD' !== method && 'GET' !== method :
      'POST' === method && 307 !== res.status && 308 !== res.status
    const cross = originOf(next) !== originOf(url)
    // A credential crosses origins only between two of the API's own.
    const leaves = cross && !(apiOrigin(ctx, url, link) && apiOrigin(ctx, next, link))
    let body = toget ? undefined : def.body

    if (toget && 303 !== res.status && sendsFile(ctx, def)) {
      await cancelBody(res)
      return redirectRefused(ctx, res.status, 'it would send the request again without its file')
    }

    // A file transfer, or a body that carries a file, decides each hop for itself.
    const transfer = transferOf(ctx, def) ??
      (null != body && carriesFile(ctx) ? { direction: 'write' } : undefined)
    if (null != transfer) {
      const to = new URL(next)
      if (cross) {
        registerCapability(ctx, to)
      }
      const resent = null == body ? { body, spent: false } : resendBody(def)
      const why = hopRefusal(ctx, transfer, def, new URL(url), to) ??
        (resent.spent ? 'its body, a stream, cannot be sent again' : undefined)
      if (null != why) {
        return unfollowed(why)
      }
      body = resent.body
    }
    else if (null != body && (cross || isStream(body))) {
      return res
    }

    /** @type {Record<string, any>} */
    const headers = {}
    for (const name of Object.keys(def.headers || {})) {
      const dropped = (toget && /^content-/i.test(name)) ||
        (leaves && isCredential(ctx, name, def.headers[name]))
      if (!dropped) {
        defineHeader(headers, name, def.headers[name])
      }
    }

    /** @type {Record<string, any>} */
    const nextdef = { ...def, method: toget ? 'GET' : method, headers }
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

    // A signature covers one request, so a hop is signed afresh while the
    // chain stays on the API's origins; once it has left them, no hop is
    // signed, and a bare request never is.
    left = left || leaves
    const signer = isBare(def) ? undefined : ctx.client?._signer
    const signed = left || null == signer ? nextdef : await signer(ctx, next, nextdef)
    await cancelBody(res)
    if (signed instanceof Error) {
      return signed
    }

    url = next
    def = signed
  }
}


// The `tls` option: a SHA-256 pin, bare or colon-paired, and a PEM trusted
// as the authority. Empty is unset; a pin that is not one is an error.
/**
 * @param {any} fingerprintopt
 * @param {any} caopt
 * @returns {{ pin: string, ca: string } | string | undefined}
 */
function tlsTrust(fingerprintopt, caopt) {
  const fingerprint = 'string' === typeof fingerprintopt ? fingerprintopt.trim() : ''
  const ca = 'string' === typeof caopt ? caopt.trim() : ''
  if ('' === fingerprint && '' === ca) {
    return
  }
  const pin = fingerprint.replace(/^sha256:/i, '').replace(/:/g, '').toLowerCase()
  if ('' !== fingerprint && !/^[0-9a-f]{64}$/.test(pin)) {
    return OPTION['tls.fingerprint'].path + ' is not a SHA-256 fingerprint of 64 hex digits'
  }
  return { pin: '' === fingerprint ? '' : pin, ca }
}


// The SDK's own transport on node:http and node:https. An https request that
// `tls` holds for goes over a socket verified here first: the pinned
// certificate stands in for the trust store, its name and dates are still
// checked, and nothing is written before it passes. Any other request without
// `plain`, or one through a proxy dispatcher, goes to the platform's fetch.
/**
 * @param {Context} ctx
 * @param {string} first
 * @param {{ pin: string, ca: string } | undefined} trust
 * @param {boolean} [plain]
 * @param {{ moved?: () => void }} [clock]
 * @returns {any}
 */
function nodeFetch(ctx, first, trust, plain = false, clock = {}) {
  const builtin = globalThis.process.getBuiltinModule
  const tls = builtin('node:tls')
  const http = builtin('node:http')
  const https = builtin('node:https')
  const net = builtin('node:net')
  const zlib = builtin('node:zlib')
  const { Readable, pipeline } = builtin('node:stream')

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
    if (null == trust) {
      return
    }
    if ('' !== trust.pin && trust.pin !== cert.fingerprint256.replace(/:/g, '').toLowerCase()) {
      return new Error('the server\'s certificate is not the one ' +
        OPTION['tls.fingerprint'].path + ' names')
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
        ca: '' === trust?.ca ? undefined : trust?.ca,
        // Under a pin alone the chain is judged by verified(), before any write.
        rejectUnauthorized: '' !== trust?.ca,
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
   * @param {Uint8Array} bytes
   * @returns {Generator<Uint8Array>}
   */
  function* pieces(bytes) {
    for (let at = 0; at < bytes.byteLength; at += PIECE) {
      yield bytes.subarray(at, at + PIECE)
    }
  }

  // A stream, a Blob or a framed body is sent as it is read, never gathered, and
  // what a file transfer holds in memory goes in pieces, as its clock has to see.
  /**
   * @param {Record<string, any>} def
   * @returns {{ data?: any, type?: string, size?: number }}
   */
  function body(def) {
    const raw = def.body
    if (null == raw || 'string' === typeof raw || ArrayBuffer.isView(raw) || raw instanceof ArrayBuffer) {
      const bytes = null == raw ? undefined : toBytes(raw)
      return null == clock.moved || !bytes?.byteLength ? { data: 'string' === typeof raw ? raw : bytes } :
        { data: Readable.from(pieces(bytes)), size: bytes.byteLength }
    }
    if ('function' === typeof raw.getReader) {
      return { data: Readable.fromWeb(raw) }
    }
    if ('function' === typeof raw[Symbol.asyncIterator]) {
      return { data: Readable.from(raw) }
    }
    if ('undefined' !== typeof Blob && raw instanceof Blob) {
      return { data: Readable.fromWeb(/** @type {any} */ (raw.stream())), type: raw.type || undefined,
        size: raw.size }
    }
    const framed = new globalThis.Response(raw)
    return { data: null == framed.body ? undefined : Readable.fromWeb(/** @type {any} */ (framed.body)),
      type: framed.headers.get('content-type') || undefined }
  }

  // The codings an answer lists, undone last first, as the platform's fetch does.
  /**
   * @param {any} res
   * @returns {any}
   */
  function decoded(res) {
    const codings = String(res.headers['content-encoding'] || '').toLowerCase().split(',')
      .map((c) => c.trim()).filter((c) => '' !== c && 'identity' !== c).reverse()
    let stream = res
    for (const coding of codings) {
      const decoder = 'gzip' === coding || 'x-gzip' === coding ? zlib.createGunzip() :
        'deflate' === coding ? zlib.createInflate() : 'br' === coding ? zlib.createBrotliDecompress() : null
      if (null == decoder) {
        return res
      }
      stream = pipeline(stream, decoder, () => undefined)
    }
    return stream
  }

  return async function (/** @type {string} */ fullurl, /** @type {Record<string, any>} */ def) {
    const url = new URL(fullurl)
    const secure = 'https:' === url.protocol
    const held = null != trust && secure && trustHolds(ctx, fullurl, first, def)
    if (null != def.dispatcher) {
      if (held) {
        throw ctx.error('fetch_tls', 'tls cannot be honoured over a proxy dispatcher')
      }
      return globalThis.fetch(fullurl, def)
    }
    if (!held && !(plain && /^https?:$/.test(url.protocol))) {
      return globalThis.fetch(fullurl, def)
    }
    def.signal?.throwIfAborted?.()

    const { data, type, size } = body(def)
    /** @type {Record<string, any>} */
    const headers = { ...(def.headers || {}) }
    const has = (/** @type {string} */ name) => Object.keys(headers).some((n) => name === n.toLowerCase())
    if (null != type && !has('content-type')) {
      headers['content-type'] = type
    }
    if (null != size && !has('content-length')) {
      headers['content-length'] = String(size)
    }
    const socket = held ? await connect(url, def.signal) : undefined
    const method = String(def.method || 'GET').toUpperCase()

    return new Promise((resolve, reject) => {
      const req = (secure ? https : http).request(url, {
        method,
        headers,
        // No pooled socket: a verified one is used once, and any other is not kept.
        ...(null == socket ? { agent: false } : { createConnection: () => socket }),
        signal: def.signal,
      }, (/** @type {any} */ res) => {
        const status = res.statusCode
        const empty = [101, 204, 205, 304].includes(status) || 'HEAD' === method
        const out = new Headers()
        for (let i = 0; i < res.rawHeaders.length; i += 2) {
          out.append(res.rawHeaders[i], res.rawHeaders[i + 1])
        }
        if (empty) {
          res.resume()
        }
        const response = new globalThis.Response(empty ? null : /** @type {any} */ (Readable.toWeb(decoded(res))),
          { status, statusText: res.statusMessage, headers: out })
        Object.defineProperty(response, 'url', { value: fullurl })
        resolve(response)
      })
      const streams = 'function' === typeof data?.pipe
      req.on('error', (/** @type {any} */ err) => {
        streams && data.destroy()
        reject(err)
      })
      if (!streams) {
        req.end(data)
        return
      }

      const start = () => {
        if (!isStream(def.body)) {
          clock.moved?.()
        }
        pipeline(data, req, (/** @type {any} */ err) => {
          if (null != err) {
            reject(err)
          }
        })
      }
      // Nothing of a body is read before there is a connection to take it.
      req.once('socket', (/** @type {any} */ sock) => sock.connecting ?
        sock.once(secure ? 'secureConnect' : 'connect', start) : start())
      req.on('drain', () => clock.moved?.())
    })
  }
}


// Node's fetch sends a copy of a request, made by the body's `tee()`, which
// keeps each chunk sent for the original that nothing reads. This `tee()`
// keeps none: the first of its branches to be read has the stream.
/**
 * @param {any} body
 * @returns {void}
 */
function uncopied(body) {
  if ('function' !== typeof body?.tee) {
    return
  }
  /** @type {any} */
  let reader
  const branch = () => {
    let own = false
    return new ReadableStream({
      async pull(controller) {
        if (!own && null != reader) {
          throw new TypeError('a body that is sent as it is read has one reader')
        }
        own = true
        reader = reader ?? body.getReader()
        const { done, value } = await reader.read()
        done ? controller.close() : controller.enqueue(value)
      },
      cancel: (reason) => own ? reader.cancel(reason) : undefined,
    }, { highWaterMark: 0 })
  }
  body.tee = () => [branch(), branch()]
}


// Make HTTP call using library. Replace this utility for mocking etc.
/**
 * @param {Context} ctx
 * @param {string} fullurl
 * @param {Record<string, any>} fetchdef
 * @returns {Promise<Response | Error>}
 */
async function fetcher(ctx, fullurl, fetchdef) {

  const checked = bareChecked(ctx, fullurl, fetchdef)
  if (checked instanceof Error) {
    return checked
  }
  fetchdef = checked
  const bare = isBare(fetchdef)

  if ('live' !== ctx.client._mode) {
    return ctx.error('fetch_mode_block', 'Request blocked by mode: "' + ctx.client._mode +
      '" (URL was: "' + fullurl + '")')
  }

  if (true === featureOption(ctx, 'test', 'active')) {
    return ctx.error('fetch_test_block', 'Request blocked as test feature is active' +
      ' (URL was: "' + fullurl + '")')
  }

  const sysfetch = option(ctx, OPTION['system.fetch'])
  const own = sysfetch === globalThis.fetch

  // The platform's fetch is the SDK's own transport; a supplied one is the
  // caller's, and a mock sends nothing.
  const refused = own ? getOnlyRefusal(ctx, fullurl, fetchdef) : undefined
  if (refused) {
    return refused
  }

  // A supplied fetch makes its own trust decision.
  const trust = own ? tlsTrust(option(ctx, OPTION['tls.fingerprint']), option(ctx, OPTION['tls.ca'])) :
    undefined
  if ('string' === typeof trust) {
    return ctx.error('fetch_tls', trust)
  }
  const node = null != globalThis.process?.versions?.node
  if (null != trust && !node && trustHolds(ctx, fullurl, fullurl, fetchdef)) {
    return ctx.error('fetch_tls', 'tls needs node:tls, and this platform\'s fetch takes no trust setting')
  }

  // Node's fetch can throw from a socket handler, past every caller, when a
  // body is cut while its reader is behind; a transfer goes by node:http.
  const transfer = null != transferOf(ctx, fetchdef) && PLATFORM_FETCH === sysfetch
  /** @type {{ moved?: () => void } | undefined} */
  const clock = own && node && transfer && null == fetchdef.dispatcher ? {} : undefined
  const sender = own && node && (null != trust || transfer) ?
    nodeFetch(ctx, fullurl, trust, transfer, clock) : sysfetch

  if (!bare) {
    defaultUserAgent(fetchdef)
  }

  // Only where a manual redirect can be read: a browser hides its Location.
  // A transfer, or a request carrying a file, is held to the hop rule
  // whatever fetch sends it; a supplied fetch is asked not to follow.
  const readable = !own || node
  const follows = (own || governed(ctx, fetchdef)) &&
    (null == fetchdef.redirect || 'follow' === fetchdef.redirect)

  // Elsewhere a request with a body refuses a redirect: nothing could be dropped.
  const refuses = follows && !readable && null != fetchdef.body

  // Every attempt and every hop: a file can have grown since the last one.
  const fetch = async (/** @type {string} */ url, /** @type {Record<string, any>} */ def) => {
    await checkEmpty(def)
    if (node && PLATFORM_FETCH === sysfetch) {
      uncopied(def.body)
    }
    return sender(url, def)
  }
  const send = (/** @type {Record<string, any>} */ def) => follows && readable ?
    followRedirects(ctx, fetch, fullurl, def) :
    fetch(fullurl, refuses ? { ...def, redirect: 'error' } : def)

  return null == transferOf(ctx, fetchdef) ? send(fetchdef) : timedTransfer(ctx, fetchdef, send, clock)
}


// The one way to send a request to another origin: bare, with the headers
// given and nothing of the client's. A credential among them is the link's
// own, sent as stated and masked for its call.
/**
 * @param {Context} ctx
 * @param {string} url
 * @param {{ method?: string, headers?: Record<string, any>, body?: any, signal?: any, transfer?: any, reopen?: any }} [spec]
 * @returns {Promise<Response | Error>}
 */
async function bareRequest(ctx, url, spec = {}) {
  /** @type {Record<string, string>} */
  const headers = {}
  const given = spec.headers || {}
  for (const name of Object.keys(given)) {
    const value = String(given[name])
    headers[name.toLowerCase()] = value
    if (isCredential(ctx, name, value)) {
      stated(ctx, value)
    }
  }
  /** @type {Record<string, any>} */
  const fetchdef = {
    method: String(spec.method || 'GET').toUpperCase(),
    headers,
    credentials: 'omit',
  }
  for (const key of /** @type {const} */ (['body', 'signal', 'transfer', 'reopen'])) {
    if (null != spec[key]) {
      fetchdef[key] = spec[key]
    }
  }
  // Node's fetch refuses a stream body without it.
  if (isStream(fetchdef.body)) {
    fetchdef.duplex = 'half'
  }
  const record = markBare(url, fetchdef).bare
  /** @type {any} */
  const out = ctx.out
  /** @type {any[]} */
  const calls = out.bare = Array.isArray(out.bare) ? out.bare : []
  calls.push(record)
  // What bareOf asks once this has returned: the last request to each URL.
  /** @type {any[]} */
  const sent = Array.isArray(out.bared) ? out.bared : []
  out.bared = [...sent.filter((it) => url !== it.url), record]
  try {
    return await ctx.utility.fetcher(ctx, url, fetchdef)
  }
  finally {
    const at = calls.indexOf(record)
    if (0 <= at) {
      calls.splice(at, 1)
    }
  }
}


// The whole value, and the token after a scheme word.
/**
 * @param {Context} ctx
 * @param {string} value
 * @returns {void}
 */
function stated(ctx, value) {
  /** @type {any} */
  const add = ctx.utility.cleanAddCall
  if ('function' !== typeof add) {
    return
  }
  add(ctx, value)
  const token = /^[A-Za-z][\w.+-]*\s+(\S+)$/.exec(value.trim())?.[1]
  if (null != token) {
    add(ctx, token)
  }
}


module.exports = {
  bareRequest,
  fetcher,
  getOnlyRefusal,
  DEFAULT_USER_AGENT,
}
