/** @typedef {InstanceType<typeof import('../types').Point>} Point */

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.


// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
const RAW_BODY = '$body'

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

const IMF_FIXDATE =
  /^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), (\d{2}) ([A-Z][a-z]{2}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$/


// A body's text as the JSON parser takes it, without a byte-order mark at its start.
/**
 * @param {string} text
 * @returns {string}
 */
function jsonText(text) {
  return '\uFEFF' === text[0] ? text.slice(1) : text
}

/**
 * @param {any} res
 * @param {string} text
 * @returns {any}
 */
function parseText(res, text) {
  const already = res.text.parsed?.()
  return undefined === already ? JSON.parse(jsonText(text)) : already
}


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


// A server's event stream: text, and no record. A 204 or a 304 has no body.
/**
 * @param {any} status
 * @param {any} headers
 * @returns {boolean}
 */
function isEventStream(status, headers) {
  return status < 400 && 204 !== status && 304 !== status && 'text/event-stream' ===
    headerValue(headers, 'content-type').split(';')[0].trim().toLowerCase()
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


/**
 * @param {Record<string, any>} headers
 * @param {string} name
 * @param {any} value
 * @returns {void}
 */
function defineHeader(headers, name, value) {
  Object.defineProperty(headers, name, { value, enumerable: true, writable: true, configurable: true })
}


// A numeric header, digits only: its value, undefined when absent or not all
// digits, null when it does not fit a safe integer.
/**
 * @param {any} headers
 * @param {string} name
 * @returns {number | null | undefined}
 */
function headerInteger(headers, name) {
  const text = headerValue(headers, name).trim()
  if (!/^\d+$/.test(text)) {
    return undefined
  }
  const n = Number(text)
  return Number.isSafeInteger(n) ? n : null
}


// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else null.
/**
 * @param {string} value
 * @param {number} now
 * @returns {number | null}
 */
function retryAfterMs(value, now) {
  const s = value.replace(/^[ \t]+|[ \t]+$/g, '')
  if (/^[0-9]+$/.test(s)) {
    return Number(s) * 1000
  }
  const m = IMF_FIXDATE.exec(s)
  const month = null == m ? -1 : MONTHS.indexOf(m[2])
  if (null == m || month < 0 || +m[1] < 1 || 31 < +m[1] ||
    23 < +m[4] || 59 < +m[5] || 60 < +m[6]) {
    return null
  }
  const at = Date.UTC(+m[3], month, +m[1], +m[4], +m[5], +m[6])
  return Math.max(0, at - now)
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
  return /** @type {Promise<Uint8Array>} */ (readStreamWithin(stream, Infinity))
}


// As readStream, but undefined once past `max` bytes, read no further. Once the
// signal aborts it fails with that reason, however long the stream stalls.
/**
 * @param {any} stream
 * @param {number} max
 * @param {any} [signal]
 * @returns {Promise<Uint8Array | undefined>}
 */
async function readStreamWithin(stream, max, signal) {
  if (true === signal?.aborted) {
    throw signal.reason
  }
  const chunks = []
  let count = 0
  const reader = 'undefined' !== typeof ReadableStream && stream instanceof ReadableStream ?
    stream.getReader() : undefined
  const iterator = null == reader ? stream[Symbol.asyncIterator]() : undefined
  const stop = async () => null != reader ? reader.cancel() : iterator.return?.()

  /** @type {(reason: any) => void} */
  let fail = () => undefined
  const read = () => new Promise((resolve, reject) => {
    fail = reject
    Promise.resolve(null != reader ? reader.read() : iterator.next()).then(resolve, reject)
  })
  const abort = () => {
    // In this order: a cancelled reader answers its pending read as the end.
    fail(signal.reason)
    stop().catch(() => undefined)
  }
  signal?.addEventListener('abort', abort, { once: true })
  try {
    for (; ;) {
      const { done, value } = await read()
      if (done) {
        break
      }
      const chunk = chunkBytes(value)
      count += chunk.byteLength
      if (max < count) {
        await stop()
        return undefined
      }
      // A copy: a source may fill one buffer again for each piece.
      chunks.push(new Uint8Array(chunk))
    }
  }
  finally {
    signal?.removeEventListener('abort', abort)
  }

  const out = new Uint8Array(count)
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


// The platform's own forms, whose encoding and content type are fetch's to state.
/**
 * @param {any} value
 * @returns {boolean}
 */
function isForm(value) {
  return ('undefined' !== typeof FormData && value instanceof FormData) ||
    ('undefined' !== typeof URLSearchParams && value instanceof URLSearchParams)
}


module.exports = {
  RAW_BODY,
  acceptOf,
  headerInteger,
  chosenMedia,
  declaredMedia,
  headerValue,
  isBinaryResponse,
  isEventStream,
  isForm,
  isJsonMedia,
  isJsonRequest,
  isRawRequest,
  isRawValue,
  isStream,
  isTextMedia,
  jsonText,
  mediaHeaders,
  defineHeader,
  parseText,
  rawBody,
  readStream,
  readStreamWithin,
  retryAfterMs,
}
