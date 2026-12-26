const { BaseFeature } = require('../base/BaseFeature')
const { headerValue, isStream } = require('../../utility/MediaUtility')
const {
  DERIVED, OPTION, authSet, heldOption, option, slotId,
} = require('../../utility/OptionUtility')
const { bareOf } = require('../../utility/OriginUtility')


// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
class HmacFeature extends BaseFeature {
  version = '0.0.1'
  name = 'hmac'
  active = true

  _client
  _options = {}
  _format = undefined


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active

    if (!this.active) {
      return
    }

    const client = this._client
    if (null == client._hmac) {
      client._hmac = { signed: 0, refused: 0 }
    }

    this._format = signingFormat(ctx)
    if (null == this._format) {
      return
    }

    // The signature's header is masked by its name, as a credential header is.
    const cfg = ctx.cleancfg
    if (null != cfg && !ctx.utility.cleanSecret(ctx, this._format.header, '')) {
      cfg.keys.push(this._format.header.replace(/[-_]/g, ''))
    }

    const self = this
    const utility = ctx.utility
    const inner = utility.fetcher

    utility.fetcher = async function (ctx2, url, fetchdef) {
      const signed = await self._sign(ctx2, url, fetchdef)
      return signed instanceof Error ? signed : inner(ctx2, url, signed)
    }

    // The base transport asks it to sign each redirect hop it follows itself.
    client._signer = (ctx2, url, fetchdef) => self._sign(ctx2, url, fetchdef)
  }


  async _sign(ctx, url, fetchdef) {
    if (null != bareOf(ctx, url, fetchdef)) {
      return fetchdef
    }
    const format = this._format
    const testmode = true === option(ctx, DERIVED.testmode)
    const scheme = signingScheme(ctx)
    // Each read as the secrets feature resolved it, where it is on.
    const secret = heldOption(ctx, slotId(scheme, 'secret'))
    const id = heldOption(ctx, slotId(scheme, 'id'))
    if (!filled(id) || !filled(secret)) {
      return testmode ? fetchdef : this._refuse(ctx, 'hmac_credential',
        'the hmac scheme signs with the ' + slotPath(scheme, 'id') + ' and ' +
        slotPath(scheme, 'secret') + ' options, and ' +
        slotPath(scheme, filled(id) ? 'secret' : 'id') + ' is not set')
    }

    const key = keyBytes(secret, format.decode)
    if (null == key) {
      return this._refuse(ctx, 'hmac_secret',
        'the ' + slotPath(scheme, 'secret') + ' option is not ' + format.decode)
    }

    const hashed = format.sign.includes('bodyhash') || format.value.includes('bodyhash')
    const body = hashed ? await bodyBytes(ctx, fetchdef) : new Uint8Array(0)
    if ('string' === typeof body) {
      return this._refuse(ctx, 'hmac_body', 'the hmac scheme hashes the body it signs, and a ' +
        body + ' body cannot be hashed without buffering it')
    }

    if (format.sign.includes('contenttype') || format.value.includes('contenttype')) {
      fetchdef = withBodyType(fetchdef)
    }

    const seam = testmode ?
      { now: option(ctx, OPTION['system.now']), nonce: option(ctx, OPTION['system.nonce']) } : {}
    // Without a base, as in a test, the URL is a path alone.
    const at = new URL(url, 'file:///')
    const values = {
      method: String(fetchdef.method || 'GET').toUpperCase(),
      path: at.pathname + ('path+query' === format.path ? at.search : ''),
      query: at.search.replace(/^\?/, ''),
      host: at.host,
      contenttype: headerValue(fetchdef.headers, 'content-type'),
      nonce: 'string' === typeof seam.nonce ? seam.nonce :
        encode(globalThis.crypto.getRandomValues(new Uint8Array(format.nonce.bytes)), format.nonce.output),
      timestamp: stamp('number' === typeof seam.now ? seam.now * 1000 : Date.now(), format.time),
      bodyhash: hashed ? encode(await digest(format.body.digest, body), format.body.output) : '',
      id: String(id),
    }
    values.signature = encode(await hmac(format.digest, key, utf8(fill(format.sign, values))),
      format.output)

    this._track('signed')
    return {
      ...fetchdef,
      headers: withHeader(fetchdef.headers, format.header, fill(format.value, values)),
    }
  }


  _refuse(ctx, code, why) {
    this._track('refused')
    return ctx.error(code, why)
  }


  _track(outcome) {
    this._client._hmac[outcome]++
  }
}


// The scheme of the client's set that signs, and its format; none where the
// client authenticates some other way.
function signingScheme(ctx) {
  const set = authSet(ctx)
  return (Array.isArray(set?.scheme) ? set.scheme : []).find((/** @type {any} */ s) => 'hmac' === s.kind)
}


function signingFormat(ctx) {
  return signingScheme(ctx)?.hmac
}


// Where a caller sets the option a slot of the scheme reads.
/**
 * @param {any} scheme
 * @param {string} slot
 * @returns {string}
 */
function slotPath(scheme, slot) {
  const id = slotId(scheme, slot) ?? slot
  return OPTION[id]?.path ?? id
}


function filled(value) {
  return 'string' === typeof value && '' !== value
}


function utf8(text) {
  return new TextEncoder().encode(text)
}


// The bytes the transport sends, or the kind of a body it would have to buffer.
async function bodyBytes(ctx, fetchdef) {
  const body = fetchdef.body
  if (isStream(body) || isStream(ctx.spec?.body)) {
    return 'stream'
  }
  if ('multipart' === ctx.point?.body?.kind ||
    ('undefined' !== typeof FormData && body instanceof FormData) ||
    /^multipart\//i.test(headerValue(fetchdef.headers, 'content-type'))) {
    return 'multipart'
  }
  if (null == body) {
    return new Uint8Array(0)
  }
  if (body instanceof ArrayBuffer) {
    return new Uint8Array(body)
  }
  if (ArrayBuffer.isView(body)) {
    return new Uint8Array(body.buffer, body.byteOffset, body.byteLength)
  }
  if ('undefined' !== typeof Blob && body instanceof Blob) {
    return new Uint8Array(await body.arrayBuffer())
  }
  return utf8(String(body))
}


function keyBytes(secret, decode) {
  if ('hex' === decode) {
    return /^(?:[0-9a-fA-F]{2})+$/.test(secret) ?
      Uint8Array.from(secret.match(/../g), (h) => parseInt(h, 16)) : undefined
  }
  if ('base64' === decode) {
    try {
      return Uint8Array.from(atob(secret), (c) => c.charCodeAt(0))
    }
    catch (_e) {
      return undefined
    }
  }
  return utf8(secret)
}


function fill(parts, values) {
  return parts.map((part, i) => 0 === i % 2 ? part : values[part]).join('')
}


function encode(bytes, output) {
  if ('hex' === output) {
    return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
  }
  const b64 = btoa(Array.from(bytes, (b) => String.fromCharCode(b)).join(''))
  return 'base64url' === output ?
    b64.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') : b64
}


function stamp(ms, time) {
  return 'unixms' === time ? String(Math.floor(ms)) :
    'iso' === time ? new Date(ms).toISOString() : String(Math.floor(ms / 1000))
}


function algorithm(name) {
  return 'sha512' === name ? 'SHA-512' : 'SHA-256'
}


async function digest(name, data) {
  return new Uint8Array(await globalThis.crypto.subtle.digest(algorithm(name), data))
}


async function hmac(name, key, data) {
  const subtle = globalThis.crypto.subtle
  const k = await subtle.importKey('raw', key, { name: 'HMAC', hash: algorithm(name) }, false, ['sign'])
  return new Uint8Array(await subtle.sign('HMAC', k, data))
}


// The type the platform's fetch gives a body sent without one.
function withBodyType(fetchdef) {
  const body = fetchdef.body
  if (null == body || '' !== headerValue(fetchdef.headers, 'content-type')) {
    return fetchdef
  }
  const type = 'string' === typeof body ? 'text/plain;charset=UTF-8' :
    body instanceof URLSearchParams ? 'application/x-www-form-urlencoded;charset=UTF-8' :
      'undefined' !== typeof Blob && body instanceof Blob ? body.type : ''
  return '' === type ? fetchdef :
    { ...fetchdef, headers: withHeader(fetchdef.headers, 'content-type', type) }
}


// A copy, so the signature never lands in the spec a later attempt starts from.
function withHeader(headers, name, value) {
  const out = {}
  for (const key of Object.keys(headers || {})) {
    if (name !== key.toLowerCase()) {
      out[key] = headers[key]
    }
  }
  out[name] = value
  return out
}


module.exports = {
  HmacFeature,
  hmac,
}
