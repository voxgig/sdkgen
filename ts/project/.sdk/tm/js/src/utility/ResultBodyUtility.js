
const { OPTSPEC } = require('../Schema')

const { isBytes, toBytes } = require('./BinaryUtility')
const {
  RAW_BODY, headerInteger, headerValue, isBinaryResponse, isEventStream, isStream,
} = require('./MediaUtility')
const { OPTION, option } = require('./OptionUtility')
const { getpath } = require('./StructUtility')
const { bodyFailure, cancelBody, lengthFailure, numericOption } = require('./TransferUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Response>} Response */
/** @typedef {InstanceType<typeof import('../types').Result>} Result */
/** @typedef {{ status: number, headers: any, text?: any, sent?: any, failed?: any }} Unreadable */


const PREVIEW_LENGTH = 160

// What an error answer to a file point is read to; the rest is cancelled.
const ERROR_BODY_MAX = 65536


/**
 * @param {Context} ctx
 * @returns {Promise<Result | undefined>}
 */
async function resultBody(ctx) {
  const response = ctx.response
  const result = ctx.result

  if (result) {
    const raw = ctx.utility.codec?.raw
    if (null != response && 'raw' === ctx.point?.response?.kind && 'function' === typeof raw &&
      null == result.err && null == response.err && result.status < 400) {
      await raw(ctx)
      return result
    }
    else if (null != response && true === ctx.point?.response?.binary && 400 <= result.status) {
      const text = await boundedText(response, ERROR_BODY_MAX)
      try {
        result.body = '' === text.trim() ? undefined : JSON.parse(text)
      }
      catch (_e) { }
    }
    else if (response && response.json && hasBody(response)) {
      try {
        const events = eventAnswer(ctx) ? await eventText(ctx, response) : undefined
        result.body = null == events ? await response.json() : eventBody(events)
        result.text = events ?? await bodyText(response)
      }
      catch (/** @type {any} */ err) {
        if ('SyntaxError' !== err?.name) {
          if (true === ctx.ctrl?.signal?.aborted) {
            throw err
          }
          result.err = result.err ??
            ('response_too_large' === err?.code ? err : bodyReadError(ctx, result, err))
          return result
        }
        result.text = await bodyText(response)
        result.err = unreadableBody(ctx, {
          status: result.status, headers: result.headers, text: err.text,
          sent: ctx.spec?.headers, failed: result.err,
        })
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


// An event stream where the model gives JSON. A list keeps its error: a
// stream is no list of records.
/**
 * @param {Context} ctx
 * @returns {boolean}
 */
function eventAnswer(ctx) {
  return null == ctx.result?.err && 'list' !== ctx.op?.name &&
    'raw' !== ctx.point?.response?.kind &&
    isEventStream(ctx.result?.status, ctx.response?.headers)
}


// Undefined where the transport offers JSON alone. An event stream need not
// end, so one the platform holds unread stops at the bound; a transport's own
// text() may differ from its body, and is asked.
/**
 * @param {Context} ctx
 * @param {Response} response
 * @returns {Promise<string | undefined>}
 */
async function eventText(ctx, response) {
  const platform = globalThis.Response?.prototype.text
  return response.text?.(async (/** @type {any} */ res) => readText(ctx,
    platform === res.text && !res.bodyUsed ? res : { body: await res.text() }))
}


// A server may send JSON under this type: that is read as JSON.
/**
 * @param {string} text
 * @returns {any}
 */
function eventBody(text) {
  try {
    return JSON.parse(text) ?? { [RAW_BODY]: text }
  }
  catch (_e) {
    return { [RAW_BODY]: text }
  }
}


// Whether the record is an event stream's text, which no response transform reads.
/**
 * @param {Context} ctx
 * @returns {boolean}
 */
function eventRecord(ctx) {
  return eventAnswer(ctx) && 'string' === typeof ctx.result?.body?.[RAW_BODY]
}


// The whole body as text, within the bound.
/**
 * @param {Context} ctx
 * @param {any} response
 * @returns {Promise<string>}
 */
async function readText(ctx, response) {
  const bytes = await readBounded(ctx, response, maxBuffer(ctx), 'response_too_large')
  return new TextDecoder().decode(bytes)
}


/**
 * @param {Context} ctx
 * @returns {number}
 */
function maxBuffer(ctx) {
  return numericOption(option(ctx, OPTION['limit.buffer']),
    numericOption(getpath(OPTSPEC, OPTION['limit.buffer'].path), 16777216))
}


/**
 * @param {any} body
 * @returns {Promise<void>}
 */
async function cancel(body) {
  try {
    await body?.cancel?.()
  }
  catch (_e) { }
}


/**
 * @param {Context} ctx
 * @param {string} code
 * @param {number} max
 * @param {number} [declared]
 * @returns {Error}
 */
function tooLarge(ctx, code, max, declared) {
  return ctx.error(code, 'response: body ' + (null == declared ? 'is longer than' :
    'of ' + declared + ' bytes exceeds') + ' ' + OPTION['limit.buffer'].path + ' (' + max + ' bytes)')
}


// The whole body, refused past the bound: by its declared length before a
// byte is read, else by the count as it arrives. A file is held to its
// declared length as well, and a failed read of it is the SDK's.
/**
 * @param {Context} ctx
 * @param {any} response
 * @param {number} max
 * @param {string} code
 * @param {boolean} [file]
 * @returns {Promise<Uint8Array>}
 */
async function readBounded(ctx, response, max, code, file = false) {
  const body = response?.body
  const stated = headerInteger(response?.headers, 'content-length')
  const declared = null === stated ? Infinity : stated

  if (null != declared && max < declared) {
    await cancel(body)
    throw tooLarge(ctx, code, max, null === stated ? undefined : declared)
  }

  /** @type {Uint8Array[]} */
  const chunks = []
  let count = 0
  /** @type {Error | undefined} */
  let refused = undefined
  /** @param {any} chunk */
  const take = async (chunk) => {
    const bytes = 'string' === typeof chunk || isBytes(chunk) ? toBytes(chunk) :
      toBytes(String(chunk))
    count += bytes.byteLength
    if (max < count) {
      throw (refused = tooLarge(ctx, code, max))
    }
    const over = file ? lengthFailure(ctx, count, stated ?? undefined, false) : undefined
    if (null != over) {
      throw (refused = over)
    }
    chunks.push(bytes)
  }

  try {
    await readAll(ctx, body, response, take, max, code)
  }
  catch (err) {
    throw file && err !== refused ? bodyFailure(ctx, err, count, stated ?? undefined) : err
  }
  const short = file ? lengthFailure(ctx, count, stated ?? undefined, true) : undefined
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


/**
 * @param {Context} ctx
 * @param {any} body
 * @param {any} response
 * @param {(chunk: any) => Promise<void>} take
 * @param {number} max
 * @param {string} code
 * @returns {Promise<void>}
 */
async function readAll(ctx, body, response, take, max, code) {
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


// A body's first `max` bytes as text; the rest is never read.
/**
 * @param {Response} response
 * @param {number} max
 * @returns {Promise<string>}
 */
async function boundedText(response, max) {
  const source = response.stream ?? response.body
  const chunks = []
  let count = 0
  const iterator = null != source && 'function' === typeof source.getReader ?
    source.getReader() : null != source?.[Symbol.asyncIterator] ? source[Symbol.asyncIterator]() :
      undefined
  try {
    if (null == iterator) {
      const whole = null != source && 'string' !== typeof source && !ArrayBuffer.isView(source) &&
        'function' === typeof response.text ? await response.text() : source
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
          next.value 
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
/**
 * @param {number} status
 * @param {any} headers
 * @returns {boolean}
 */
function noBody(status, headers) {
  return 204 === status || 304 === status || '0' === headerValue(headers, 'content-length')
}


// A null body is no content; an answer that names no body is read by its json.
/**
 * @param {any} response
 * @returns {boolean}
 */
function hasBody(response) {
  return undefined === response.body ?
    !noBody(response.status, response.headers) : null !== response.body
}


// The text the body was parsed from, which the response read once.
/**
 * @param {Response} response
 * @returns {Promise<string | undefined>}
 */
async function bodyText(response) {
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
/**
 * @param {Context} ctx
 * @param {Result} result
 * @param {any} err
 * @returns {Error}
 */
function bodyReadError(ctx, result, err) {
  const kind = [err?.name, err?.code ?? err?.cause?.code]
    .filter((part) => 'string' === typeof part && '' !== part).join(' ')
  const type = headerValue(result.headers, 'content-type')
  const failed = ctx.error('response_body_read', 'response: body could not be read' +
    ('' === kind ? '' : ' (' + kind + ')') + ' (HTTP ' + result.status + ', content-type ' +
    (type || 'none') + ')')
  Object.defineProperty(failed, 'cause', { value: err, writable: true, configurable: true })
  return failed
}


// A body that is not JSON. An HTTP failure keeps its own error, with the
// response described; otherwise the code tells a wrong content type from
// malformed JSON.
/**
 * @param {Context} ctx
 * @param {Unreadable} res
 * @returns {Error}
 */
function unreadableBody(ctx, res) {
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


// Cleaned whole: a secret the bound would split could leave its prefix.
/**
 * @param {Context} ctx
 * @param {unknown} text
 * @returns {string}
 */
function preview(ctx, text) {
  const flat = ctx.utility.clean(ctx, String(text).replace(/\s+/g, ' ').trim())
  return PREVIEW_LENGTH < flat.length ? flat.slice(0, PREVIEW_LENGTH) + '...' : flat
}


module.exports = {
  cancel,
  eventRecord,
  hasBody,
  maxBuffer,
  noBody,
  readBounded,
  readText,
  resultBody,
  unreadableBody,
}
