const { headerValue, isStream, readStreamWithin } = require('./MediaUtility')
const { featureOption, featureOptions } = require('./OptionUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {{ first: number, last: number, total?: number }} ContentRange */


// A file transfer is bounded by connect and idle time, never by a deadline on
// the whole exchange.
const TRANSFER_CONNECT = 10000
const TRANSFER_IDLE = 30000

const LOOPBACK = ['127.0.0.1', '[::1]', 'localhost']

// The shortest text in a URL's query that is taken for a secret by its length.
const SECRET_LENGTH = 16
const STATED_LENGTH = 8
const NUMBER = /^\d+(\.\d+)?$/

const MEDIA_TYPE = /^(application|audio|font|image|message|model|multipart|text|video)\//

const IDEMPOTENT = ['GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE', 'TRACE']

const NULL_BODY_STATUS = [101, 103, 204, 205, 304]

/** @type {WeakMap<object, (clock: { moved?: () => void }) => void>} */
const TIMED = new WeakMap()


// The transfer record a request carries: the fetch definition's mark, else
// the call's own. A call by a link also sends the request that asks for the
// link, which carries none: its record is the leg's, while one is on its way.
/**
 * @param {Context | undefined} ctx
 * @param {Record<string, any>} [fetchdef]
 * @returns {Record<string, any> | undefined}
 */
function transferOf(ctx, fetchdef) {
  const own = callTransfer(ctx)
  return fetchdef?.transfer ?? ('link' === own?.via && true !== own.leg ? undefined : own)
}


/**
 * @param {Context | undefined} ctx
 * @returns {Record<string, any> | undefined}
 */
function callTransfer(ctx) {
  return ctx?.transfer ?? ctx?.ctrl?.transfer
}


/**
 * @param {any} ctx
 * @returns {Record<string, any>}
 */
function binaryOptions(ctx) {
  return featureOptions(ctx ?? {}, 'binary')
}


// A numeric option: a whole number within a safe integer, at least `min`;
// anything else, a string included, takes the default and never "no limit".
/**
 * @param {any} value
 * @param {number} fallback
 * @param {number} [min]
 * @returns {number}
 */
function numericOption(value, fallback, min = 0) {
  return 'number' === typeof value && Number.isSafeInteger(value) && min <= value ? value : fallback
}


// `bytes <first>-<last>/<total or *>`, digits only and within a safe integer,
// first <= last < total; undefined for anything else.
/**
 * @param {any} header
 * @returns {ContentRange | undefined}
 */
function contentRange(header) {
  const m = /^bytes (\d+)-(\d+)\/(\d+|\*)$/.exec(String(header ?? '').trim())
  if (null == m) {
    return undefined
  }
  const [first, last] = [Number(m[1]), Number(m[2])]
  const total = '*' === m[3] ? undefined : Number(m[3])
  if (!Number.isSafeInteger(first) || !Number.isSafeInteger(last) || last < first ||
    (null != total && (!Number.isSafeInteger(total) || total <= last))) {
    return undefined
  }
  return null == total ? { first, last } : { first, last, total }
}


// A 206's range is the one asked for: `{ start, length }` from its start to
// its end, or the file's end; `{ last }` the file's last bytes, all of them.
/**
 * @param {{ start: number, length: number, last?: undefined } | { last: number } | undefined} asked
 * @param {ContentRange | undefined} answered
 * @returns {boolean}
 */
function rangeAnswered(asked, answered) {
  if (null == asked || null == answered) {
    return false
  }
  if (null != asked.last) {
    return null != answered.total && answered.last === answered.total - 1 &&
      answered.first === Math.max(0, answered.total - asked.last)
  }
  const end = asked.start + asked.length - 1
  return answered.first === asked.start &&
    answered.last === (null == answered.total ? end : Math.min(end, answered.total - 1))
}


// A failure while a body was read, as the SDK's own: one it already coded
// stands; anything else is a truncated transfer, the cause kept unseen.
/**
 * @param {Context} ctx
 * @param {any} err
 * @param {number} count
 * @param {number} [total]
 * @returns {Error}
 */
function bodyFailure(ctx, err, count, total) {
  const code = String(err?.code ?? '')
  if (null != err?.sdk && (code.startsWith('binary_') || 'timeout' === code ||
    'request_aborted' === code)) {
    return err
  }
  const failed = ctx.error('binary_truncated', 'The transfer stopped after ' + count +
    (null == total ? '' : ' of ' + total) + ' bytes.')
  Object.defineProperty(failed, 'cause', { value: err, writable: true, configurable: true })
  return failed
}


/**
 * @param {any} type
 * @returns {string}
 */
function essence(type) {
  return String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
}


// The codings an answer lists, '' where it lists none but identity.
/**
 * @param {any} headers
 * @returns {string}
 */
function contentCoding(headers) {
  return headerValue(headers, 'content-encoding').split(',').map((c) => c.trim().toLowerCase())
    .filter((c) => '' !== c && 'identity' !== c).join(', ')
}


// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
/**
 * @param {Record<string, any> | undefined} point
 * @param {string} answered
 * @returns {boolean}
 */
function declaredType(point, answered) {
  const res = point?.response
  const declared = [res?.media, ...(Array.isArray(res?.alternatives) ?
    res.alternatives.map((/** @type {any} */ alt) => alt?.media) : [])].map(essence).filter((m) => '' !== m)
  return '' !== answered && declared.some((media) => media === answered || '*/*' === media ||
    (media.endsWith('/*') && answered.startsWith(media.slice(0, -1))))
}


// What a file answer must be before a byte of it is taken: uncoded where
// `identity` holds, and of a type the operation, or its link, declares. A link
// that takes any type takes a file whose server states none. Its essence.
/**
 * @param {Context} ctx
 * @param {any} headers
 * @param {boolean} identity
 * @param {string} [linked]
 * @returns {string}
 */
function answeredFile(ctx, headers, identity, linked) {
  const coding = contentCoding(headers)
  if ('' !== coding && identity) {
    throw ctx.error('binary_type_unexpected', 'The server answered a file compressed (' +
      'content-encoding ' + coding + '), which a file transfer never decodes.')
  }
  const type = essence(headerValue(headers, 'content-type'))
  const point = null == linked ? ctx.point : { response: { media: linked } }
  if ('*/*' !== linked && !declaredType(point, type)) {
    throw ctx.error('binary_type_unexpected', 'The server answered ' +
      ('' === type ? 'no media type' : type) + ' where the ' +
      (null == linked ? 'operation' : 'link') + ' declares ' +
      essence(point?.response?.media) + '.')
  }
  return type
}


// A body's count against its declared length: past it as it arrives, short
// of it at the end.
/**
 * @param {Context} ctx
 * @param {number} count
 * @param {number | undefined} length
 * @param {boolean} ended
 * @returns {Error | undefined}
 */
function lengthFailure(ctx, count, length, ended) {
  if (null == length) {
    return undefined
  }
  if (length < count) {
    return ctx.error('binary_truncated', 'The server sent more than the ' + length +
      ' bytes it declared.')
  }
  if (ended && count !== length) {
    return ctx.error('binary_truncated', 'The server sent ' + count + ' of the ' + length +
      ' bytes it declared.')
  }
  return undefined
}


// Zero switches a limit off.
/**
 * @param {Context | undefined} ctx
 * @returns {{ connect: number, idle: number }}
 */
function transferLimits(ctx) {
  const opts = binaryOptions(ctx)
  return {
    connect: numericOption(opts.connect, TRANSFER_CONNECT),
    idle: numericOption(opts.idle, TRANSFER_IDLE),
  }
}


/**
 * @param {Context | undefined} ctx
 * @returns {string[]}
 */
function transferHosts(ctx) {
  const hosts = binaryOptions(ctx).hosts
  return Array.isArray(hosts) ?
    hosts.filter((host) => 'string' === typeof host && '' !== host)
      .map((host) => host.trim().toLowerCase()) : []
}


/**
 * @param {Record<string, any> | undefined} transfer
 * @param {Record<string, any>} [fetchdef]
 * @returns {boolean}
 */
function isUpload(transfer, fetchdef) {
  return 'write' === transfer?.direction || null != fetchdef?.body
}


// The bytes a transfer moved, for a record of it; never the bytes themselves.
// A stream handed to the caller is read after the record: it has no count.
/**
 * @param {Context} ctx
 * @returns {Record<string, any> | undefined}
 */
function transferMoved(ctx) {
  const transfer = callTransfer(ctx)
  if (null == transfer || 'object' !== typeof transfer) {
    return undefined
  }
  const moved = { slot: String(transfer.slot ?? ''), direction: String(transfer.direction ?? ''),
    ...('link' === transfer.via ? { via: 'link' } : {}) }
  if (true === transfer.streamed) {
    return { ...moved, streamed: true }
  }
  let bytes = transfer.count
  if ('number' !== typeof bytes) {
    const body = 'read' === transfer.direction ? transfer.bytes : ctx.spec?.body
    bytes = 'string' === typeof body ? new TextEncoder().encode(body).byteLength :
      body instanceof ArrayBuffer || ArrayBuffer.isView(body) ? body.byteLength :
        'undefined' !== typeof Blob && body instanceof Blob ? body.size : 0
  }
  return { ...moved, bytes }
}


// What a capability URL holds that is a secret: the whole of it, its query, and
// each value there that may be one.
/**
 * @param {Context} ctx
 * @param {URL} url
 * @returns {string[]}
 */
function capabilityForms(ctx, url) {
  const forms = [url.href, url.host + url.pathname + url.search]
  if ('' !== url.search) {
    forms.push(url.search.slice(1))
    url.searchParams.forEach((/** @type {string} */ value, /** @type {string} */ name) => {
      if (secretValue(ctx, name, value)) forms.push(value)
    })
  }
  return forms
}


// A capability URL on another origin is a secret of this call from the moment
// it is seen.
/**
 * @param {Context} ctx
 * @param {URL} url
 * @returns {void}
 */
function registerCapability(ctx, url) {
  const add = ctx?.utility?.cleanAddCall
  if ('function' !== typeof add) {
    return
  }
  for (const form of capabilityForms(ctx, url)) add(ctx, form)
}


// What a link states as a header or a form field is a secret of its call too,
// but for a media type, a short word, or a number whose name does not say so.
/**
 * @param {Context} ctx
 * @param {Record<string, any>} [stated]
 * @returns {void}
 */
function registerStated(ctx, stated = {}) {
  const add = ctx?.utility?.cleanAddCall
  for (const [name, given] of 'function' === typeof add ? Object.entries(stated) : []) {
    const value = String(given)
    const held = value.split(/\s+/).filter((part) =>
      secretValue(ctx, name, part, NUMBER.test(part) ? Infinity : STATED_LENGTH))
    if (0 < held.length) {
      [value, ...held].forEach((form) => add(ctx, form))
    }
  }
}


// By its name, or as text too long for a word. A signed URL states plain values
// too, such as `host` and `3600`, which a mask would hide wherever they occur.
/**
 * @param {Context} ctx
 * @param {string} name
 * @param {string} value
 * @param {number} [length]
 * @returns {boolean}
 */
function secretValue(ctx, name, value, length = SECRET_LENGTH) {
  return true === ctx.utility.cleanSecret?.(ctx, name, '') ||
    (length <= value.length && !/\s/.test(value) && !MEDIA_TYPE.test(value))
}


// A Location an answer gives on another origin than the request's names a
// resource there, such as an upload session: a capability from the moment
// the answer arrives.
/**
 * @param {Context} ctx
 * @param {any} requested
 * @param {any} response
 * @returns {void}
 */
function registerLocation(ctx, requested, response) {
  const headers = response?.headers
  const location = 'function' === typeof headers?.get ? headers.get('location') :
    headers?.location ?? headers?.Location
  if ('string' !== typeof location || '' === location) {
    return
  }
  try {
    const from = new URL(String(requested))
    const to = new URL(location, from)
    if (to.origin !== from.origin) {
      registerCapability(ctx, to)
    }
  }
  catch (_e) { }
}


/**
 * @param {URL} url
 * @returns {boolean}
 */
function loopback(url) {
  return LOOPBACK.includes(url.hostname.toLowerCase())
}


/**
 * @param {Context} ctx
 * @param {URL} url
 * @returns {boolean}
 */
function hostListed(ctx, url) {
  const hosts = transferHosts(ctx)
  return hosts.includes(url.hostname.toLowerCase()) || hosts.includes(url.host.toLowerCase())
}


// Why a file transfer may not go from one URL to another by its scheme.
/**
 * @param {URL | undefined} from
 * @param {URL} to
 * @returns {string | undefined}
 */
function schemeRefusal(from, to) {
  if ('http:' !== to.protocol && 'https:' !== to.protocol) {
    return 'it leaves http and https'
  }
  return 'https:' === from?.protocol && 'http:' === to.protocol ? 'it leaves https for http' : undefined
}


// Why a file transfer may not reach a URL on another origin.
/**
 * @param {Context} ctx
 * @param {URL | undefined} from
 * @param {URL} to
 * @returns {string | undefined}
 */
function hostRefusal(ctx, from, to) {
  const listed = hostListed(ctx, to)
  if (0 < transferHosts(ctx).length && !listed) {
    return 'its host is not one the binary feature\'s hosts option names'
  }
  if ('http:' === to.protocol && !listed && !(null != from && loopback(from) && loopback(to))) {
    return 'another origin is reached only over https'
  }
  return undefined
}


// Why a file transfer may not take a redirect hop, or undefined.
/**
 * @param {Context} ctx
 * @param {Record<string, any> | undefined} transfer
 * @param {Record<string, any>} fetchdef
 * @param {URL} from
 * @param {URL} to
 * @returns {string | undefined}
 */
function hopRefusal(ctx, transfer, fetchdef, from, to) {
  const scheme = schemeRefusal(from, to)
  if (null != scheme || from.origin === to.origin) {
    return scheme
  }
  return isUpload(transfer, fetchdef) && !hostListed(ctx, to) ?
    'an upload never follows a redirect to another origin' : hostRefusal(ctx, from, to)
}


// Why a file transfer may not go to the URL a link states, or undefined.
// `from` is the request that answered the link, where its URL can be read. An
// upload may go to another origin: the API's own answer names it.
/**
 * @param {Context} ctx
 * @param {URL | undefined} from
 * @param {URL} to
 * @returns {string | undefined}
 */
function linkRefusal(ctx, from, to) {
  return schemeRefusal(from, to) ??
    ('' !== to.username || '' !== to.password ? 'it holds a user name or a password' : undefined) ??
    (from?.origin === to.origin ? undefined : hostRefusal(ctx, from, to))
}


// Whether a token's match is the call's. The token that an error carries is a
// cleaned copy, its match too.
/**
 * @param {Context} ctx
 * @param {any} held
 * @param {any} match
 * @returns {boolean}
 */
function sameMatch(ctx, held, match) {
  const sorted = (/** @type {any} */ value) => JSON.stringify(value || {}, (_key, part) =>
    null != part && 'object' === typeof part && !Array.isArray(part) ?
      Object.fromEntries(Object.entries(part).sort(([a], [b]) => a < b ? -1 : 1)) : part)
  return [match, ctx.utility.clean(ctx, match || {})].map(sorted).includes(sorted(held))
}


/**
 * @param {Context} ctx
 * @param {number} status
 * @param {string} why
 * @returns {Error}
 */
function redirectRefused(ctx, status, why) {
  return ctx.error('binary_redirect_refused', 'The file transfer was answered by a redirect (' +
    status + ') that it does not follow: ' + why + '.')
}


// A method whose request may be sent again with the same effect, or one the
// idempotency feature keyed.
/**
 * @param {any} ctx
 * @param {Record<string, any>} [fetchdef]
 * @returns {boolean}
 */
function idempotent(ctx, fetchdef) {
  const method = String(fetchdef?.method || 'GET').toUpperCase()
  if (IDEMPOTENT.includes(method)) {
    return true
  }
  const name = String(featureOption(ctx ?? {}, 'idempotency', 'header') || 'idempotency-key').toLowerCase()
  return Object.keys(fetchdef?.headers || {}).some((key) => name === key.toLowerCase())
}


// The body for another attempt: a stream only from its reopen, never a stream
// read twice and never one buffered to make it re-sendable.
/**
 * @param {Record<string, any>} fetchdef
 * @returns {{ body?: any, spent: boolean }}
 */
function resendBody(fetchdef) {
  if (!isStream(fetchdef?.body)) {
    return { body: fetchdef?.body, spent: false }
  }
  if ('function' === typeof fetchdef.reopen) {
    return { body: fetchdef.reopen(), spent: false }
  }
  return { spent: true }
}


// A request that failed and cannot go again, with its failure as the cause.
/**
 * @param {Context} ctx
 * @param {any} res
 * @param {string} again
 * @returns {Error}
 */
function bodySpent(ctx, res, again) {
  const failed = res instanceof Error ? res.message : 'status ' + res?.status
  const err = ctx.error('binary_source_spent', 'The request failed (' + failed + ') and is not ' +
    again + ': its body is a stream, which cannot be sent again.')
  Object.defineProperty(err, 'cause', { value: res, writable: true, configurable: true })
  return err
}


// A request that states no bytes is whole with its headers, so what its body
// gives is read before they go. The stream left in its place is as empty.
/**
 * @param {Record<string, any>} fetchdef
 * @returns {Promise<void>}
 */
async function checkEmpty(fetchdef) {
  if (isStream(fetchdef?.body) && '0' === headerValue(fetchdef.headers, 'content-length')) {
    await readStreamWithin(fetchdef.body, 0, fetchdef.signal)
    fetchdef.body = new ReadableStream({ start: (controller) => controller.close() })
  }
}


/**
 * @param {Context} ctx
 * @param {'connect' | 'idle'} kind
 * @param {number} ms
 * @returns {Error}
 */
function timeoutError(ctx, kind, ms) {
  /** @type {any} */
  const err = ctx.error('timeout', 'File transfer ' + ('connect' === kind ?
    'did not start within its connect timeout' : 'moved no byte within its idle timeout') +
    ' of ' + ms + 'ms')
  err.timeout = { kind, ms }
  return err
}


// A body no read has started: a stream cancelled, an iterator returned.
/**
 * @param {any} source
 * @param {any} [reason]
 * @returns {any}
 */
function letGo(source, reason) {
  return 'function' === typeof source?.cancel ? source.cancel(reason) : source?.return?.()
}


// An answer the SDK does not hand on, its body unread. The cancel is not
// waited on: a teed body's settles only once its twin is cancelled or read.
/**
 * @param {any} res
 * @returns {Promise<void>}
 */
async function cancelBody(res) {
  try {
    Promise.resolve(letGo(res?.stream ?? res?.body)).catch(() => undefined)
  }
  catch (_e) { }
}


// Each chunk that passes is a byte moved; a lapse fails the read waiting on it.
// `waiting` brackets each read, where only a pending read is timed. Without it,
// nothing is read ahead: a request's body waits for its connection.
/**
 * @param {any} source
 * @param {() => void} moved
 * @param {Promise<any>} lapse
 * @param {() => Error | undefined} stopped
 * @param {() => void} [done]
 * @param {(pending: boolean) => void} [waiting]
 * @returns {ReadableStream<Uint8Array>}
 */
function ticking(source, moved, lapse, stopped, done, waiting) {
  /** @type {any} */
  let reader
  /** @type {any} */
  let iterator
  // A race per read would keep each chunk on the lapse until the transfer ends.
  /** @type {(err: any) => void} */
  let fail = () => undefined
  lapse.catch((err) => fail(err))
  const next = () => new Promise((resolve, reject) => {
    fail = reject
    const read = 'function' === typeof source.getReader ?
      (reader = reader ?? source.getReader()).read() :
      (iterator = iterator ?? source[Symbol.asyncIterator]()).next()
    Promise.resolve(read).then(resolve, reject)
  })
  return new ReadableStream({
    async pull(controller) {
      try {
        const stop = stopped()
        if (null != stop) {
          throw stop
        }
        waiting?.(true)
        const { done: ended, value } = await next()
        waiting?.(false)
        if (ended) {
          done?.()
          controller.close()
          return
        }
        if (null == waiting) {
          moved()
        }
        controller.enqueue('string' === typeof value ? new TextEncoder().encode(value) : value)
      }
      catch (err) {
        done?.()
        controller.error(err)
        await (reader ? reader.cancel(err) : iterator?.return?.())?.catch?.(() => undefined)
      }
    },
    async cancel(reason) {
      done?.()
      await (reader ? reader.cancel(reason) : null != iterator ? iterator.return?.() :
        letGo(source, reason))?.catch?.(() => undefined)
    },
  }, { highWaterMark: null == waiting ? 0 : 1 })
}


// A body read now, up to `max` bytes, as a stream that gives those chunks
// again, then the end or the failure that came, or what is still unread. The
// source is let go once, when `lapse` settles or the stream is cancelled, and
// not at all where it has ended.
/**
 * @param {any} source
 * @param {number} max
 * @param {Promise<any>} lapse
 * @returns {Promise<ReadableStream<Uint8Array>>}
 */
async function replayed(source, max, lapse) {
  const reader = 'function' === typeof source.getReader ? source.getReader() :
    source[Symbol.asyncIterator]()
  let ended = false
  const read = async () => {
    try {
      const step = await ('function' === typeof reader.read ? reader.read() : reader.next())
      ended = ended || step.done
      return step
    }
    catch (err) {
      ended = true
      return { done: true, failed: { err } }
    }
  }
  /** @param {any} [reason] */
  const stop = async (reason) => {
    if (ended) {
      return
    }
    ended = true
    try {
      await letGo(reader, reason)
    }
    catch (_e) { }
  }
  lapse.then(stop)

  /** @type {any[]} */
  const steps = []
  for (let count = 0; !ended && count < max;) {
    const step = await read()
    steps.push(step)
    count += step.value?.byteLength ?? step.value?.length ?? 0
  }

  return new ReadableStream({
    async pull(controller) {
      const { done, value, failed } = steps.shift() ?? await read()
      if (null != failed) {
        throw failed.err
      }
      done ? controller.close() : controller.enqueue(value)
    },
    cancel: stop,
  }, { highWaterMark: 0 })
}


const PIECE = 65536
const MAX_TIMER = 2147483647


/**
 * @param {any} transfer
 * @param {any} body
 * @returns {number}
 */
function unseenPieces(transfer, body) {
  return null == body || isStream(body) ? 0 :
    Math.ceil(Number(transfer?.total ?? body.size ?? body.byteLength ?? body.length ?? 0) / PIECE)
}


// Runs one exchange of a file transfer under its connect and idle limits:
// connect until the first byte moves either way, then idle between bytes
// sent and while a read of the response body waits on the network, never
// while the reader has not asked for more. Without a `clock` nothing tells
// how far a body held in memory gets, so the time its bytes may take counts.
/**
 * @param {Context} ctx
 * @param {Record<string, any>} fetchdef
 * @param {(def: Record<string, any>) => Promise<any>} send
 * @param {{ moved?: () => void }} [clock]
 * @returns {Promise<any>}
 */
async function timedTransfer(ctx, fetchdef, send, clock) {
  const { connect, idle } = transferLimits(ctx)
  const running = TIMED.get(fetchdef)
  if (null != running || (0 >= connect && 0 >= idle) ||
    'function' !== typeof globalThis.AbortController) {
    null != clock && running?.(clock)
    return send(fetchdef)
  }

  const controller = new AbortController()
  const caller = fetchdef.signal
  const follow = () => controller.abort(caller.reason)
  if (null != caller) {
    caller.aborted ? follow() : caller.addEventListener('abort', follow, { once: true })
  }

  /** @type {any} */
  let timer
  /** @type {Error | undefined} */
  let expired
  /** @type {(err: Error) => void} */
  let fail = () => undefined
  const lapse = new Promise((_resolve, reject) => { fail = reject })
  lapse.catch(() => undefined)

  const arm = (/** @type {'connect' | 'idle'} */ kind, times = 1, more = 0) => {
    clearTimeout(timer)
    const ms = 'connect' === kind ? connect : idle
    if (null == expired && 0 < ms) {
      timer = setTimeout(() => {
        const lapsed = timeoutError(ctx, kind, ms)
        expired = lapsed
        controller.abort(lapsed)
        fail(lapsed)
      }, Math.min(ms * times + more, MAX_TIMER))
      timer?.unref?.()
    }
  }
  let answered = false
  const moved = () => answered ? undefined : arm('idle')
  const stopped = () => expired
  const settle = () => {
    clearTimeout(timer)
    caller?.removeEventListener?.('abort', follow)
  }

  /** @type {Record<string, any>} */
  const def = { ...fetchdef, signal: controller.signal }
  if (isStream(def.body)) {
    def.body = ticking(def.body, moved, lapse, stopped)
  }
  if ('function' === typeof fetchdef.reopen) {
    def.reopen = () => ticking(fetchdef.reopen(), moved, lapse, stopped)
  }
  // The transport may sit below another clock's start: it tells that one then.
  const hear = (/** @type {{ moved?: () => void }} */ teller) => {
    teller.moved = moved
    arm('connect')
  }
  TIMED.set(def, hear)

  const unseen = unseenPieces(transferOf(ctx, fetchdef), def.body)
  null != clock ? hear(clock) : 0 < unseen ? arm('idle', unseen, connect) : arm('connect')
  /** @type {any} */
  let sent
  let res
  try {
    sent = send(def)
    res = await Promise.race([sent, lapse])
  }
  catch (err) {
    settle()
    if (null != expired) {
      // The answer may yet come; it is let go when it does.
      Promise.resolve(sent).then(cancelBody, () => undefined)
      return expired
    }
    throw err
  }

  if (null != expired) {
    settle()
    await cancelBody(res)
    return expired
  }
  if (null == res || res instanceof Error) {
    settle()
    return res
  }
  answered = true
  clearTimeout(timer)

  const raw = res.stream ?? res.body
  if (!isStream(raw) || NULL_BODY_STATUS.includes(res.status)) {
    settle()
    return res
  }

  const body = ticking(raw, moved, lapse, stopped, settle,
    (/** @type {boolean} */ pending) => pending ? arm('idle') : clearTimeout(timer))
  if ('undefined' !== typeof Response && res instanceof Response) {
    return new Response(body, { status: res.status, statusText: res.statusText, headers: res.headers })
  }
  return { ...res, body, ...(null == res.stream ? {} : { stream: body }) }
}


// Faults inside an answer's body, for a simulated network: the body fails
// after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
// applies to the next `times` answers (default 1) to a file transfer that
// have a 2xx status and a body of bytes or a stream; any other answer passes
// untouched and leaves the count as it was.
/**
 * @param {Record<string, any> | undefined} spec
 * @param {(ms: number) => Promise<void>} sleep
 * @returns {(ctx: Context, res: any, fetchdef: Record<string, any>) => any}
 */
function bodyFaults(spec, sleep) {
  const left = new Map()
  for (const kind of ['cut', 'stall', 'corrupt']) {
    const fault = spec?.[kind]
    left.set(kind, null == fault ? 0 : numericOption(fault.times, 1))
  }

  return (/** @type {Context} */ ctx, /** @type {any} */ res, /** @type {Record<string, any>} */ fetchdef) => {
    const raw = res?.stream ?? res?.body
    const bodied = isStream(raw) || raw instanceof ArrayBuffer || ArrayBuffer.isView(raw)
    if (null == spec || null == transferOf(ctx, fetchdef) || res instanceof Error || !bodied ||
      !(200 <= res.status && res.status < 300)) {
      return res
    }
    /** @type {Record<string, any>} */
    const apply = {}
    for (const [kind, n] of left) {
      if (0 < n) {
        left.set(kind, n - 1)
        apply[kind] = spec?.[kind]
      }
    }
    if (0 === Object.keys(apply).length) {
      return res
    }
    const body = faultyBody(ctx, raw, apply, sleep)
    if ('undefined' !== typeof Response && res instanceof Response) {
      return new Response(body, { status: res.status, statusText: res.statusText, headers: res.headers })
    }
    return { ...res, body, ...(null == res.stream ? {} : { stream: body }) }
  }
}


/**
 * @param {Context} ctx
 * @param {any} raw
 * @param {Record<string, any>} apply
 * @param {(ms: number) => Promise<void>} sleep
 * @returns {ReadableStream<Uint8Array>}
 */
function faultyBody(ctx, raw, apply, sleep) {
  const cut = null == apply.cut ? undefined : numericOption(apply.cut.after, 0)
  const stall = null == apply.stall ? undefined : numericOption(apply.stall.after, 0)
  const corrupt = null == apply.corrupt ? undefined : numericOption(apply.corrupt.at, 0)
  const marks = [cut, stall].filter((n) => null != n) 
  let stalled = false
  let opened = false

  async function* chunks() {
    opened = true
    if (!isStream(raw)) {
      yield raw instanceof Uint8Array ? raw : new Uint8Array(raw.buffer ?? raw, raw.byteOffset ?? 0,
        raw.byteLength)
      return
    }
    const reader = 'function' === typeof raw.getReader ? raw.getReader() : undefined
    const iterator = null == reader ? raw[Symbol.asyncIterator]() : undefined
    try {
      for (; ;) {
        const next = null != reader ? await reader.read() : await iterator.next()
        if (next.done) {
          return
        }
        yield 'string' === typeof next.value ? new TextEncoder().encode(next.value) : next.value
      }
    }
    finally {
      await (null != reader ? reader.cancel() : iterator.return?.())?.catch?.(() => undefined)
    }
  }

  // Each chunk split at the marks, so a cut or a stall falls on its byte.
  async function* faulted() {
    let at = 0
    for await (const whole of chunks()) {
      let chunk = whole
      while (0 < chunk.byteLength) {
        const mark = marks.filter((m) => at < m && m < at + chunk.byteLength).sort((a, b) => a - b)[0]
        let piece = null == mark ? chunk : chunk.subarray(0, mark - at)
        chunk = null == mark ? new Uint8Array(0) : chunk.subarray(mark - at)
        if (null != corrupt && at <= corrupt && corrupt < at + piece.byteLength) {
          piece = piece.slice()
          piece[corrupt - at] ^= 0xff
        }
        if (null != cut && cut <= at) {
          throw ctx.error('netsim_cut', 'Simulated connection cut after ' + cut + ' bytes')
        }
        if (null != stall && !stalled && stall <= at) {
          stalled = true
          await sleep(numericOption(apply.stall.ms, 0))
        }
        at += piece.byteLength
        yield piece
      }
    }
    if (null != cut && cut <= at) {
      throw ctx.error('netsim_cut', 'Simulated connection cut after ' + cut + ' bytes')
    }
  }

  const source = faulted()
  return new ReadableStream({
    async pull(controller) {
      try {
        const next = await source.next()
        if (next.done) {
          controller.close()
        }
        else {
          controller.enqueue(next.value)
        }
      }
      catch (err) {
        controller.error(err)
      }
    },
    async cancel() {
      await source.return(undefined)
      if (!opened && isStream(raw)) {
        await letGo(raw)?.catch?.(() => undefined)
      }
    },
  })
}


module.exports = {
  PIECE,
  TRANSFER_CONNECT,
  answeredFile,
  bodyFailure,
  bodySpent,
  cancelBody,
  checkEmpty,
  contentCoding,
  declaredType,
  essence,
  lengthFailure,
  contentRange,
  numericOption,
  rangeAnswered,
  bodyFaults,
  TRANSFER_IDLE,
  hopRefusal,
  idempotent,
  isUpload,
  linkRefusal,
  redirectRefused,
  capabilityForms,
  registerCapability,
  registerLocation,
  registerStated,
  replayed,
  resendBody,
  sameMatch,
  timedTransfer,
  transferHosts,
  transferLimits,
  transferMoved,
  transferOf,
}
