
// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.


import type { Point } from '../types'


// The data key of a raw request body; like `$action`, never an argument name.
const RAW_BODY = '$body'

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

const IMF_FIXDATE =
  /^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), (\d{2}) ([A-Z][a-z]{2}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$/


// A body's text as the JSON parser takes it, without a byte-order mark at its start.
function jsonText(text: string): string {
  return '\uFEFF' === text[0] ? text.slice(1) : text
}

function parseText(res: any, text: string): any {
  const already = res.text.parsed?.()
  return undefined === already ? JSON.parse(jsonText(text)) : already
}


function isJsonMedia(type: unknown): boolean {
  const media = String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
  return 'application/json' === media || 'text/json' === media || media.endsWith('+json')
}


// A type whose body is text: none declared, text/*, or a structured text
// format. A body of any other type is bytes, which no message quotes.
function isTextMedia(type: unknown): boolean {
  const media = String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
  return '' === media || media.startsWith('text/') ||
    /json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/.test(media)
}


// A response whose body is bytes: by the model, or by the type it declares.
function isBinaryResponse(point: Point | undefined, type: unknown): boolean {
  return true === point?.response?.binary || !isTextMedia(type)
}


// A server's event stream: text, and no record. A 204 or a 304 has no body.
function isEventStream(status: any, headers: any): boolean {
  return status < 400 && 204 !== status && 304 !== status && 'text/event-stream' ===
    headerValue(headers, 'content-type').split(';')[0].trim().toLowerCase()
}


// A header's value, from a map in any spelling or from a Headers object.
function headerValue(headers: any, name: string): string {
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


function defineHeader(headers: Record<string, any>, name: string, value: any): void {
  Object.defineProperty(headers, name, { value, enumerable: true, writable: true, configurable: true })
}


// A numeric header, digits only: its value, undefined when absent or not all
// digits, null when it does not fit a safe integer.
function headerInteger(headers: any, name: string): number | null | undefined {
  const text = headerValue(headers, name).trim()
  if (!/^\d+$/.test(text)) {
    return undefined
  }
  const n = Number(text)
  return Number.isSafeInteger(n) ? n : null
}


// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else null.
function retryAfterMs(value: string, now: number): number | null {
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
function declaredMedia(point: Point | undefined): string[] {
  const res = point?.response
  const alts = Array.isArray(res?.alternatives) ? res.alternatives : []
  return [res?.media, ...alts.map((alt: any) => alt?.media)]
    .filter((media: any) => 'string' === typeof media && '' !== media)
}


// The declared type a call names with ctrl.accept, in its declared spelling.
function chosenMedia(point: Point | undefined, accept: unknown): string | undefined {
  const want = String(accept).trim().toLowerCase()
  return declaredMedia(point).find((media: string) => want === media.toLowerCase())
}


// The declared JSON type alone, else every declared type in model order; nothing without a body.
function acceptOf(point: Point | undefined): string | undefined {
  const res = point?.response
  if (null == res || 'string' !== typeof res.media || '' === res.media) {
    return undefined
  }
  if ('json' === res.kind) {
    return res.media
  }
  const alts = Array.isArray(res.alternatives) ? res.alternatives : []
  return [res.media, ...alts.map((alt: any) => alt?.media)]
    .filter((media: any) => 'string' === typeof media && '' !== media)
    .join(', ')
}


function isRawRequest(point: Point | undefined): boolean {
  return 'raw' === point?.body?.kind
}


function isJsonRequest(point: Point | undefined): boolean {
  return 'json' === point?.body?.kind
}


function hasHeader(headers: Record<string, any>, name: string): boolean {
  return Object.keys(headers).some((key) => name === key.toLowerCase())
}


// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
function mediaHeaders(point: Point | undefined, headers: Record<string, any>): Record<string, any> {
  const accept = acceptOf(point)
  if (null != accept && !hasHeader(headers, 'accept')) {
    headers.accept = accept
  }

  const body = point?.body
  if (('raw' === body?.kind || 'json' === body?.kind) &&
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


function rawBody(reqdata: any): any {
  return null != reqdata && 'object' === typeof reqdata ? reqdata[RAW_BODY] : undefined
}


function isStream(value: any): boolean {
  return null != value && 'object' === typeof value &&
    (('undefined' !== typeof ReadableStream && value instanceof ReadableStream) ||
      'function' === typeof value[Symbol.asyncIterator])
}


// A stream can be read once. makeRequest reads it before the first attempt,
// so that a retry sends the same bytes again.
async function readStream(stream: any): Promise<Uint8Array> {
  return (await readStreamWithin(stream, Infinity)) as Uint8Array
}


// As readStream, but undefined once past `max` bytes, read no further. Once the
// signal aborts it fails with that reason, however long the stream stalls.
async function readStreamWithin(stream: any, max: number, signal?: any): Promise<Uint8Array | undefined> {
  if (true === signal?.aborted) {
    throw signal.reason
  }
  const chunks: Uint8Array[] = []
  let count = 0
  const reader = 'undefined' !== typeof ReadableStream && stream instanceof ReadableStream ?
    stream.getReader() : undefined
  const iterator = null == reader ? stream[Symbol.asyncIterator]() : undefined
  const stop = async () => null != reader ? reader.cancel() : iterator.return?.()

  let fail: (reason: any) => void = () => undefined
  const read = () => new Promise<any>((resolve, reject) => {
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


function chunkBytes(chunk: any): Uint8Array {
  if ('string' === typeof chunk) {
    return new TextEncoder().encode(chunk)
  }
  if (chunk instanceof ArrayBuffer) {
    return new Uint8Array(chunk)
  }
  return new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength)
}


// Bytes, a Blob or a stream: fetch sends these as they are.
function isRawValue(value: any): boolean {
  return value instanceof ArrayBuffer || ArrayBuffer.isView(value) ||
    ('undefined' !== typeof Blob && value instanceof Blob) || isStream(value)
}


// The platform's own forms, whose encoding and content type are fetch's to state.
function isForm(value: any): boolean {
  return ('undefined' !== typeof FormData && value instanceof FormData) ||
    ('undefined' !== typeof URLSearchParams && value instanceof URLSearchParams)
}


export {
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
