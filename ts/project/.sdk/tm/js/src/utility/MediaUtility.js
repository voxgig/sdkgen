
// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.


// The data key holding a raw request body. Like `$action`, it can never be a
// declared argument name.
const RAW_BODY = '$body'


function isJsonMedia(type) {
  const media = String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
  return 'application/json' === media || 'text/json' === media || media.endsWith('+json')
}


// A type whose body is text: none declared, text/*, or a structured text
// format. A body of any other type is bytes, which no message quotes.
function isTextMedia(type) {
  const media = String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
  return '' === media || media.startsWith('text/') ||
    /json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/.test(media)
}


// A response whose body is bytes: by the model, or by the type it declares.
function isBinaryResponse(point, type) {
  return true === point?.response?.binary || !isTextMedia(type)
}


// A header's value, from a map in any spelling or from a Headers object.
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


function defineHeader(headers, name, value) {
  Object.defineProperty(headers, name, { value, enumerable: true, writable: true, configurable: true })
}


// A numeric header, digits only: its value, undefined when absent or not all
// digits, null when it does not fit a safe integer.
function headerInteger(headers, name) {
  const text = headerValue(headers, name).trim()
  if (!/^\d+$/.test(text)) {
    return undefined
  }
  const n = Number(text)
  return Number.isSafeInteger(n) ? n : null
}


// Every response type a point declares, in model order.
function declaredMedia(point) {
  const res = point && point.response
  const alts = res && Array.isArray(res.alternatives) ? res.alternatives : []
  return [res && res.media, ...alts.map((alt) => alt && alt.media)]
    .filter((media) => 'string' === typeof media && '' !== media)
}


// The declared type a call names with ctrl.accept, in its declared spelling.
function chosenMedia(point, accept) {
  const want = String(accept).trim().toLowerCase()
  return declaredMedia(point).find((media) => want === media.toLowerCase())
}


// The declared JSON type alone, else every declared type in the model's
// order; nothing when no success response declares a body.
function acceptOf(point) {
  const res = null == point ? undefined : point.response
  if (null == res || 'string' !== typeof res.media || '' === res.media) {
    return undefined
  }
  if ('json' === res.kind) {
    return res.media
  }
  const alts = Array.isArray(res.alternatives) ? res.alternatives : []
  return [res.media, ...alts.map((alt) => null == alt ? undefined : alt.media)]
    .filter((media) => 'string' === typeof media && '' !== media)
    .join(', ')
}


function isRawRequest(point) {
  return null != point && null != point.body && 'raw' === point.body.kind
}


function isJsonRequest(point) {
  return null != point && null != point.body && 'json' === point.body.kind
}


function hasHeader(headers, name) {
  return Object.keys(headers).some((key) => name === key.toLowerCase())
}


// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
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


function rawBody(reqdata) {
  return null != reqdata && 'object' === typeof reqdata ? reqdata[RAW_BODY] : undefined
}


function isStream(value) {
  return null != value && 'object' === typeof value &&
    (('undefined' !== typeof ReadableStream && value instanceof ReadableStream) ||
      'function' === typeof value[Symbol.asyncIterator])
}


// A stream can be read once. makeRequest reads it before the first attempt,
// so that a retry sends the same bytes again.
async function readStream(stream) {
  return readStreamWithin(stream, Infinity)
}


// As readStream, but undefined once past `max` bytes, read no further.
async function readStreamWithin(stream, max) {
  const chunks = []
  let count = 0
  const reader = 'undefined' !== typeof ReadableStream && stream instanceof ReadableStream ?
    stream.getReader() : undefined
  const iterator = null == reader ? stream[Symbol.asyncIterator]() : undefined
  for (; ;) {
    const { done, value } = null != reader ? await reader.read() : await iterator.next()
    if (done) {
      break
    }
    const chunk = chunkBytes(value)
    count += chunk.byteLength
    if (max < count) {
      await (null != reader ? reader.cancel() : iterator.return?.())
      return undefined
    }
    chunks.push(chunk)
  }

  const out = new Uint8Array(count)
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return out
}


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
function isRawValue(value) {
  return value instanceof ArrayBuffer || ArrayBuffer.isView(value) ||
    ('undefined' !== typeof Blob && value instanceof Blob) || isStream(value)
}


module.exports = {
  RAW_BODY,
  acceptOf,
  headerInteger,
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
  defineHeader,
  rawBody,
  readStream,
  readStreamWithin,
}
