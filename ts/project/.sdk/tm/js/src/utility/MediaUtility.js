/** @typedef {InstanceType<typeof import('../types').Point>} Point */

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.


// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
const RAW_BODY = '$body'


/**
 * @param {unknown} type
 * @returns {boolean}
 */
function isJsonMedia(type) {
  const media = String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
  return 'application/json' === media || 'text/json' === media || media.endsWith('+json')
}


// A type whose body is text: none declared, text/*, or a structured text
// format. A body of any other type is bytes, which no message quotes.
/**
 * @param {unknown} type
 * @returns {boolean}
 */
function isTextMedia(type) {
  const media = String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
  return '' === media || media.startsWith('text/') ||
    /json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/.test(media)
}


// A response whose body is bytes: by the model, or by the type it declares.
/**
 * @param {Point | undefined} point
 * @param {unknown} type
 * @returns {boolean}
 */
function isBinaryResponse(point, type) {
  return true === point?.response?.binary || !isTextMedia(type)
}


// A header's value, from a map in any spelling or from a Headers object.
/**
 * @param {any} headers
 * @param {string} name
 * @returns {string}
 */
function headerValue(headers, name) {
  if ('function' === typeof headers?.get) {
    return String(headers.get(name) ?? '')
  }
  for (const key of Object.keys(headers || {})) {
    if (name === key.toLowerCase()) {
      return String(headers[key])
    }
  }
  return ''
}


// Every response type a point declares, in model order.
/**
 * @param {Point | undefined} point
 * @returns {string[]}
 */
function declaredMedia(point) {
  const res = point && point.response
  const alts = res && Array.isArray(res.alternatives) ? res.alternatives : []
  return [res && res.media, ...alts.map((/** @type {any} */ alt) => alt && alt.media)]
    .filter((media) => 'string' === typeof media && '' !== media)
}


// The declared type a call names with ctrl.accept, in its declared spelling.
/**
 * @param {Point | undefined} point
 * @param {unknown} accept
 * @returns {string | undefined}
 */
function chosenMedia(point, accept) {
  const want = String(accept).trim().toLowerCase()
  return declaredMedia(point).find((media) => want === media.toLowerCase())
}


// The declared JSON type alone, else every declared type in the model's
// order; nothing when no success response declares a body.
/**
 * @param {Point | undefined} point
 * @returns {string | undefined}
 */
function acceptOf(point) {
  const res = null == point ? undefined : point.response
  if (null == res || 'string' !== typeof res.media || '' === res.media) {
    return undefined
  }
  if ('json' === res.kind) {
    return res.media
  }
  const alts = Array.isArray(res.alternatives) ? res.alternatives : []
  return [res.media, ...alts.map((/** @type {any} */ alt) => null == alt ? undefined : alt.media)]
    .filter((media) => 'string' === typeof media && '' !== media)
    .join(', ')
}


/**
 * @param {Point | undefined} point
 * @returns {boolean}
 */
function isRawRequest(point) {
  return null != point && null != point.body && 'raw' === point.body.kind
}


/**
 * @param {Point | undefined} point
 * @returns {boolean}
 */
function isJsonRequest(point) {
  return null != point && null != point.body && 'json' === point.body.kind
}


/**
 * @param {Record<string, any>} headers
 * @param {string} name
 * @returns {boolean}
 */
function hasHeader(headers, name) {
  return Object.keys(headers).some((key) => name === key.toLowerCase())
}


// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
/**
 * @param {Point | undefined} point
 * @param {Record<string, any>} headers
 * @returns {Record<string, any>}
 */
function mediaHeaders(point, headers) {
  const accept = acceptOf(point)
  if (null != accept && !hasHeader(headers, 'accept')) {
    headers.accept = accept
  }

  const body = null == point ? undefined : point.body
  if (null != body && ('raw' === body.kind || 'json' === body.kind) &&
    'string' === typeof body.media && '' !== body.media) {
    for (const key of Object.keys(headers)) {
      if ('content-type' === key.toLowerCase() && isJsonMedia(headers[key])) {
        delete headers[key]
      }
    }
    if (!hasHeader(headers, 'content-type')) {
      headers['content-type'] = body.media
    }
  }

  return headers
}


/**
 * @param {any} reqdata
 * @returns {any}
 */
function rawBody(reqdata) {
  return null != reqdata && 'object' === typeof reqdata ? reqdata[RAW_BODY] : undefined
}


/**
 * @param {any} value
 * @returns {boolean}
 */
function isStream(value) {
  return null != value && 'object' === typeof value &&
    (('undefined' !== typeof ReadableStream && value instanceof ReadableStream) ||
      'function' === typeof value[Symbol.asyncIterator])
}


// A stream can be read once. makeRequest reads it before the first attempt,
// so that a retry sends the same bytes again.
/**
 * @param {any} stream
 * @returns {Promise<Uint8Array>}
 */
async function readStream(stream) {
  const chunks = []
  if ('undefined' !== typeof ReadableStream && stream instanceof ReadableStream) {
    const reader = stream.getReader()
    for (; ;) {
      const { done, value } = await reader.read()
      if (done) {
        break
      }
      chunks.push(chunkBytes(value))
    }
  }
  else {
    for await (const chunk of stream) {
      chunks.push(chunkBytes(chunk))
    }
  }

  const out = new Uint8Array(chunks.reduce((n, c) => n + c.byteLength, 0))
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return out
}


/**
 * @param {any} chunk
 * @returns {Uint8Array}
 */
function chunkBytes(chunk) {
  if ('string' === typeof chunk) {
    return new TextEncoder().encode(chunk)
  }
  if (chunk instanceof ArrayBuffer) {
    return new Uint8Array(chunk)
  }
  return new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength)
}


// Bytes, a Blob or a stream: fetch sends these as they are.
/**
 * @param {any} value
 * @returns {boolean}
 */
function isRawValue(value) {
  return value instanceof ArrayBuffer || ArrayBuffer.isView(value) ||
    ('undefined' !== typeof Blob && value instanceof Blob) || isStream(value)
}


module.exports = {
  RAW_BODY,
  acceptOf,
  chosenMedia,
  declaredMedia,
  headerValue,
  isBinaryResponse,
  isJsonMedia,
  isJsonRequest,
  isRawRequest,
  isRawValue,
  isStream,
  isTextMedia,
  mediaHeaders,
  rawBody,
  readStream,
}
