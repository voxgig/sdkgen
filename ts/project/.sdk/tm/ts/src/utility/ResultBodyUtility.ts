
import { Context, Response, Result } from '../types'
import { OPTSPEC } from '../Schema'

import type { BodyPlan } from './BinaryUtility'
import { isBytes, toBytes } from './BinaryUtility'
import {
  RAW_BODY, headerInteger, headerValue, isBinaryResponse, isEventStream, isStream, jsonText,
} from './MediaUtility'
import { OPTION, option } from './OptionUtility'
import { getpath } from './StructUtility'
import { bodyFailure, cancelBody, lengthFailure, numericOption, replayed } from './TransferUtility'


const PREVIEW_LENGTH = 160

// What an error answer to a file point is read to; the rest is cancelled.
const ERROR_BODY_MAX = 65536


type Unreadable = {
  status: number
  headers: any
  text?: any
  sent?: any
  failed?: any
}


async function resultBody(ctx: Context): Promise<Result | undefined> {
  const response = ctx.response
  const result = ctx.result

  if (result) {
    const raw = ctx.utility.codec?.raw
    const { reader, takes } = answerReader(ctx, result.status, response?.headers)
    if (null != response && ('text' === reader || 'file' === reader) && 'function' === typeof raw &&
      null == result.err && null == response.err) {
      await raw(ctx)
      return result
    }
    else if (null != response && 'failed' === reader) {
      const text = await boundedText(response, takes)
      try {
        result.body = '' === text.trim() ? undefined : JSON.parse(text)
      }
      catch (_e) { }
    }
    else if (response && response.json && hasBody(response)) {
      try {
        const events = 'events' === reader ? await eventText(ctx, response) : undefined
        result.body = null == events ? await response.json() : eventBody(events)
        result.text = events ?? await bodyText(response)
      }
      catch (err: any) {
        if (true === ctx.ctrl?.signal?.aborted && 'SyntaxError' !== err?.name) {
          throw err
        }
        if ('SyntaxError' === err?.name) {
          result.text = await bodyText(response)
        }
        result.err = bodyError(ctx, {
          status: result.status, headers: result.headers, sent: ctx.spec?.headers, failed: result.err,
        }, err)
      }
    }
    else if (null != response && null != result.err) {
      await cancelBody(response)
    }
    if (null != response && noBody(result.status, response.headers)) {
      result.text = ''
    }
  }

  return result
}


// Which reader takes an answer's body, and the most bytes it takes: none of
// a text whose stated length is past the bound, and of a longer one the byte
// that refuses it. A raw request reads every answer whole.
function answerReader(ctx: Context, status: number, headers: any): { reader: string, takes: number } {
  const { kind, binary } = ctx.point?.response ?? {}
  const failed = 400 <= status
  if (true === binary && (failed || 'raw' === kind)) {
    return failed ? { reader: 'failed', takes: ERROR_BODY_MAX } : { reader: 'file', takes: 0 }
  }
  const reader = 'raw' === kind && !failed ? 'text' :
    null == ctx.out?.direct && eventAnswer(ctx, status, headers) ? 'events' : 'json'
  const max = 'json' === reader ? Infinity : maxBuffer(ctx)
  return { reader, takes: max < (statedLength(headers) ?? 0) ? 0 : max + 1 }
}


// An answer whose body is read now, as far as its reader takes it, and given
// again to whoever reads it next, the failure of the first read included. A
// platform's answer stays one. Once `lapse` settles, the body is let go.
async function readAhead(ctx: Context, res: any, lapse: Promise<any>): Promise<any> {
  if (null == res || res instanceof Error || null === res.body || noBody(res.status, res.headers)) {
    return res
  }
  const { reader, takes } = answerReader(ctx, res.status ?? -1, res.headers)
  if ('file' === reader) {
    return res
  }
  const { status, statusText, headers, url, body } = res
  const platform = (globalThis as any).Response
  const own = 'function' === typeof platform && res instanceof platform && isStream(body) &&
    platform.prototype.text === res.text
  const source = 'failed' === reader ? res.stream ?? body : body
  const asked = 'failed' === reader && 'function' === typeof res.text && !isStream(source) && !isWhole(source)

  if (null != source && !asked && (own || 'text' === reader || 'failed' === reader)) {
    if (0 === takes || !isStream(source) || source.locked || res.bodyUsed) {
      return res
    }
    const again = await replayed(source, takes, lapse)
    return own ? answerOver(platform, res, again) :
      { ...res, status, statusText, headers, url, body: again, ...(null == res.stream ? {} : { stream: again }) }
  }

  const name = 'function' === typeof res.text ? 'text' : 'json'
  if ('function' !== typeof res[name]) {
    return res
  }
  const read = Promise.resolve().then(() => res[name]())
  await Promise.race([read.catch(() => undefined), lapse.then(() => cancelBody(res))])
  return {
    ...res, status, statusText, headers, url, body,
    json: async () => JSON.parse(jsonText(await read)),
    [name]: Object.assign(() => read, { parsed: res[name].parsed }),
  }
}


// A platform's answer over another body. What its constructor does not take or
// refuses, such as a status past 599, is set as it was.
function answerOver(platform: any, res: any, body: any): any {
  const { status, statusText, headers } = res
  const again = new platform(body, { status: status < 600 ? status : 200, statusText, headers })
  for (const name of ['url', 'status', 'ok', 'redirected', 'type']) {
    Object.defineProperty(again, name, { value: res[name] })
  }
  return again
}


// A platform's answer that lets its request's sources go once it is read, dropped
// or failed: until then the transport may still send them. Any other answer lets
// them go at once. A source that failed meanwhile says why the answer ended.
function onceRead(res: any, plan: BodyPlan): any {
  const done = () => { plan.release().catch(() => undefined) }
  const platform = globalThis.Response
  if ('function' !== typeof platform || !(res instanceof platform) || null == res.body ||
    res.body.locked) {
    done()
    return res
  }
  const reader = res.body.getReader()
  return answerOver(platform, res, new ReadableStream({
    async pull(controller) {
      try {
        const { done: ended, value } = await reader.read()
        if (ended) {
          done()
          controller.close()
        }
        else {
          controller.enqueue(value)
        }
      }
      catch (err) {
        done()
        throw plan.failure ?? err
      }
    },
    cancel(reason) {
      done()
      return reader.cancel(reason)
    },
  }, { highWaterMark: 0 }))
}


// An event stream where the model gives JSON. A list keeps its error: a
// stream is no list of records.
function eventAnswer(ctx: Context, status: any, headers: any): boolean {
  return null == ctx.result?.err && 'list' !== ctx.op?.name &&
    'raw' !== ctx.point?.response?.kind && isEventStream(status, headers)
}


// Undefined where the transport offers JSON alone. An event stream need not
// end, so one the platform holds unread stops at the bound; a transport's own
// text() may differ from its body, and is asked.
async function eventText(ctx: Context, response: Response): Promise<string | undefined> {
  const platform = (globalThis as any).Response?.prototype.text
  return response.text?.(async (res: any) => readText(ctx,
    platform === res.text && !res.bodyUsed ? res : { body: await res.text() }))
}


// A server may send JSON under this type: that is read as JSON.
function eventBody(text: string): any {
  try {
    return JSON.parse(text) ?? { [RAW_BODY]: text }
  }
  catch (_e) {
    return { [RAW_BODY]: text }
  }
}


// Whether the record is an event stream's text, which no response transform reads.
function eventRecord(ctx: Context): boolean {
  return eventAnswer(ctx, ctx.result?.status, ctx.response?.headers) &&
    'string' === typeof ctx.result?.body?.[RAW_BODY]
}


// The whole body as text, within the bound.
async function readText(ctx: Context, response: any): Promise<string> {
  try {
    const bytes = await readBounded(ctx, response, maxBuffer(ctx), 'response_too_large')
    return new TextDecoder().decode(bytes)
  }
  catch (err: any) {
    throw null != err?.sdk ? err : bodyReadError(ctx, response, err)
  }
}


function maxBuffer(ctx: Context): number {
  return numericOption(option(ctx, OPTION['limit.buffer']),
    numericOption(getpath(OPTSPEC, OPTION['limit.buffer'].path), 16777216))
}


// Past every bound where the header is a number too large to read.
function statedLength(headers: any): number | undefined {
  const stated = headerInteger(headers, 'content-length')
  return null === stated ? Infinity : stated
}


async function cancel(body: any): Promise<void> {
  try {
    await body?.cancel?.()
  }
  catch (_e) { }
}


function tooLarge(ctx: Context, code: string, max: number, declared?: number): Error {
  return ctx.error(code, 'response: body ' + (null == declared ? 'is longer than' :
    'of ' + declared + ' bytes exceeds') + ' ' + OPTION['limit.buffer'].path + ' (' + max + ' bytes)')
}


// The whole body, refused past the bound: by its declared length before a
// byte is read, else by the count as it arrives. A file is held to its
// declared length as well, and a failed read of it is the SDK's.
async function readBounded(ctx: Context, response: any, max: number, code: string,
  file = false): Promise<Uint8Array> {
  const body = response?.body
  const stated = statedLength(response?.headers)

  if (null != stated && max < stated) {
    await cancel(body)
    throw tooLarge(ctx, code, max, Infinity === stated ? undefined : stated)
  }

  const chunks: Uint8Array[] = []
  let count = 0
  let refused: any = undefined
  const take = async (chunk: any) => {
    const bytes = 'string' === typeof chunk || isBytes(chunk) ? toBytes(chunk) :
      toBytes(String(chunk))
    count += bytes.byteLength
    if (max < count) {
      throw (refused = tooLarge(ctx, code, max))
    }
    const over = file ? lengthFailure(ctx, count, stated, false) : undefined
    if (null != over) {
      throw (refused = over)
    }
    chunks.push(bytes)
  }

  try {
    await readAll(ctx, body, response, take, max, code)
  }
  catch (err) {
    throw file && err !== refused ? bodyFailure(ctx, err, count, stated) : err
  }
  const short = file ? lengthFailure(ctx, count, stated, true) : undefined
  if (null != short) {
    throw short
  }

  const out = new Uint8Array(count)
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return out
}


async function readAll(ctx: Context, body: any, response: any, take: (chunk: any) => Promise<void>,
  max: number, code: string): Promise<void> {
  if ('undefined' !== typeof ReadableStream && body instanceof ReadableStream) {
    const reader = body.getReader()
    try {
      for (; ;) {
        const { done, value } = await reader.read()
        if (done) {
          break
        }
        await take(value)
      }
    }
    catch (err) {
      await reader.cancel().catch(() => undefined)
      throw err
    }
  }
  else if (isStream(body)) {
    for await (const chunk of body) {
      await take(chunk)
    }
  }
  else if ('undefined' !== typeof Blob && body instanceof Blob) {
    if (max < body.size) {
      throw tooLarge(ctx, code, max, body.size)
    }
    await take(new Uint8Array(await body.arrayBuffer()))
  }
  else if (null != body) {
    await take(body)
  }
  else if ('function' === typeof response?.text) {
    const text = await response.text()
    if (null != text) {
      await take(text)
    }
  }
}


// Whether a body is there already, with nothing of it still to come.
function isWhole(body: any): boolean {
  return 'string' === typeof body || ArrayBuffer.isView(body)
}


// A body's first `max` bytes as text; the rest is never read.
async function boundedText(response: any, max: number): Promise<string> {
  const source = (response as any).stream ?? response.body
  const chunks: Uint8Array[] = []
  let count = 0
  const iterator = null != source && 'function' === typeof source.getReader ?
    source.getReader() : null != source?.[Symbol.asyncIterator] ? source[Symbol.asyncIterator]() :
      undefined
  try {
    if (null == iterator) {
      const whole = null != source && !isWhole(source) && 'function' === typeof response.text ?
        await response.text() : source
      const bytes = 'string' === typeof whole ? new TextEncoder().encode(whole) :
        ArrayBuffer.isView(whole) ? new Uint8Array(whole.buffer, whole.byteOffset, whole.byteLength) :
          new Uint8Array(0)
      chunks.push(bytes.subarray(0, max))
    }
    else {
      while (count < max) {
        const next = 'function' === typeof iterator.read ? await iterator.read() : await iterator.next()
        if (next.done) {
          break
        }
        const chunk = 'string' === typeof next.value ? new TextEncoder().encode(next.value) :
          next.value as Uint8Array
        chunks.push(chunk.subarray(0, max - count))
        count += chunk.byteLength
      }
    }
  }
  catch (_e) { }
  finally {
    await (iterator?.cancel?.() ?? iterator?.return?.())?.catch?.(() => undefined)
  }
  const out = new Uint8Array(chunks.reduce((n, c) => n + c.byteLength, 0))
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return new TextDecoder().decode(out)
}


// A response that has no body: a 204, a 304, or a zero content-length.
function noBody(status: any, headers: any): boolean {
  return 204 === status || 304 === status || '0' === headerValue(headers, 'content-length')
}


// A null body is no content; an answer that names no body is read by its json.
function hasBody(response: any): boolean {
  return undefined === response.body ?
    !noBody(response.status, response.headers) : null !== response.body
}


// The text the body was parsed from, which the response read once.
async function bodyText(response: Response): Promise<string | undefined> {
  if ('function' !== typeof response.text) {
    return undefined
  }
  try {
    const text = await response.text()
    return 'string' === typeof text ? text : undefined
  }
  catch (_e) {
    return undefined
  }
}


// A body that stopped before its end (a dropped connection, a deadline),
// named by the failure's kind alone: its message can carry a value.
function bodyReadError(ctx: Context, res: Unreadable, err: any): Error {
  const kind = [err?.name, err?.code ?? err?.cause?.code]
    .filter((part: any) => 'string' === typeof part && '' !== part).join(' ')
  const type = headerValue(res.headers, 'content-type')
  const failed = ctx.error('response_body_read', 'response: body could not be read' +
    ('' === kind ? '' : ' (' + kind + ')') + ' (HTTP ' + res.status + ', content-type ' +
    (type || 'none') + ')')
  Object.defineProperty(failed, 'cause', { value: err, writable: true, configurable: true })
  return failed
}


// A body that is not JSON. An HTTP failure keeps its own error, with the
// response described; otherwise the code tells a wrong content type from
// malformed JSON.
function unreadableBody(ctx: Context, res: Unreadable): Error {
  const type = headerValue(res.headers, 'content-type')
  // Only text is quoted: bytes are a file's, by the model or by their type.
  const quoted = null != res.text && !isBinaryResponse(ctx.point, type)
  const detail = 'HTTP ' + res.status + ', content-type ' + (type || 'none') +
    ', user-agent ' + (ctx.utility.clean(ctx, headerValue(res.sent, 'user-agent')) || 'transport default') +
    (quoted ? ', body: ' + preview(ctx, res.text) : '')

  if (null != res.failed) {
    res.failed.message += ' (' + detail + ')'
    return res.failed
  }

  return '' === type || /json/i.test(type)
    ? ctx.error('response_json_invalid', 'response: body is not valid JSON (' + detail + ')')
    : ctx.error('response_content_type', 'response: expected JSON, got ' + type +
      ' (' + detail + ')')
}


// What an answer that carries no file says of it: the start of a text body,
// and none of any other.
async function answerDetail(ctx: Context, response: any): Promise<string> {
  const type = headerValue(response.headers, 'content-type')
  const quoted = !isBinaryResponse(undefined, type)
  const text = quoted ? await boundedText(response, ERROR_BODY_MAX) : ''
  if (!quoted) {
    await cancelBody(response)
  }
  return 'HTTP ' + response.status + ', content-type ' + (type || 'none') +
    ('' === text.trim() ? '' : ', body: ' + preview(ctx, text))
}


// What reading a body raised, as a call reports it.
function bodyError(ctx: Context, res: Unreadable, err: any): Error {
  if ('SyntaxError' === err?.name) {
    return unreadableBody(ctx, { ...res, text: res.text ?? err.text })
  }
  return res.failed ?? (null != err?.sdk ? err : bodyReadError(ctx, res, err))
}


// Cleaned whole: a secret the bound would split could leave its prefix.
function preview(ctx: Context, text: unknown): string {
  const flat = ctx.utility.clean(ctx, String(text).replace(/\s+/g, ' ').trim())
  return PREVIEW_LENGTH < flat.length ? flat.slice(0, PREVIEW_LENGTH) + '...' : flat
}


// Plain objects and lists are copied; any other value is handed on as it came.
function copyValue(val: any): any {
  if (Array.isArray(val)) {
    return val.map((sub: any) => copyValue(sub))
  }
  const proto = null == val || 'object' !== typeof val ? undefined : Object.getPrototypeOf(val)
  return null === proto || 'Object' === proto?.constructor?.name ?
    Object.fromEntries(Object.entries(val).map(([key, sub]) => [key, copyValue(sub)])) : val
}


export {
  answerDetail,
  bodyError,
  cancel,
  copyValue,
  eventRecord,
  hasBody,
  maxBuffer,
  noBody,
  onceRead,
  readAhead,
  readBounded,
  readText,
  resultBody,
}
