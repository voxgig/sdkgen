

const { BinarySourceBase, isBlob, isBytes, toBytes } = require('../../utility/BinaryUtility')
const { RAW_BODY, headerValue } = require('../../utility/MediaUtility')
const { numericOption, transferHosts } = require('../../utility/TransferUtility')


const PLUGIN = { tus: 'session-tus', ietf: 'session-rufh' }

const CHUNK = 8388608

const ATTEMPTS = 5

const PROGRESS_INTERVAL = 100

const TOKEN = 'session'


function whole(n, min = 0) {
  return Number.isSafeInteger(n) && min <= n
}


// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice
// in turn, and is spent the moment a slice it fed fails.
class SourceCursor {
  #source
  #reader
  #pending
  #at = 0
  failed = false

  constructor(source) {
    this.#source = source
  }

  get replayable() {
    return true === this.#source.replayable
  }

  slice(ctx, start, length) {
    return new SliceSource(this, ctx, start, length, this.#source.type)
  }

  async *read(ctx, start, length) {
    let left = length
    if (this.replayable) {
      for await (const chunk of this.#source.openAt(ctx, start)) {
        if (left <= 0) break
        const part = chunk.byteLength > left ? chunk.subarray(0, left) : chunk
        left -= part.byteLength
        yield part
      }
    }
    else {
      if (null == this.#reader) {
        this.#reader = this.#source.openAt(ctx, start)[Symbol.asyncIterator]()
        this.#at = start
      }
      if (this.failed || start !== this.#at) {
        throw spent(ctx)
      }
      while (0 < left) {
        let chunk = this.#pending
        this.#pending = undefined
        if (null == chunk) {
          const next = await this.#reader.next()
          if (next.done) break
          chunk = toBytes(next.value)
        }
        if (chunk.byteLength > left) {
          this.#pending = chunk.subarray(left)
          chunk = chunk.subarray(0, left)
        }
        left -= chunk.byteLength
        this.#at += chunk.byteLength
        yield chunk
      }
    }
    if (0 < left) {
      throw ctx.error('binary_source_refused', 'The source ended ' + left +
        ' bytes before the size the session was given.')
    }
  }
}


// One append's share of a source.
class SliceSource extends BinarySourceBase {
  kind = 'bytes'
  #cursor
  #start
  #length

  constructor(cursor, _ctx, start, length, type) {
    super({ type })
    this.#cursor = cursor
    this.#start = start
    this.#length = length
  }

  get size() {
    return this.#length
  }

  get replayable() {
    return this.#cursor.replayable
  }

  open(ctx) {
    return this.#cursor.read(ctx, this.#start, this.#length)
  }
}


function gone(ctx, status) {
  return Object.assign(ctx.error('binary_session_expired', 'The upload session is gone (HTTP ' +
    status + '): it expired or was abandoned; open a new one.'), { status })
}


function unfit(ctx) {
  return Object.assign(ctx.error('binary_session_conflict', 'The session answered an offset ' +
    'or a length that does not fit a safe integer.'), { status: 409 })
}


function spent(ctx) {
  return ctx.error('binary_source_spent', 'A stream source is read once: an append that ' +
    'failed after its bytes left cannot be sent again. Send a source that can be read again ' +
    '(bytes or a file) to resume.')
}


// Bytes, a Blob or a string as a source that reads from an offset.
function asSource(entity, source) {
  if (source instanceof BinarySourceBase) {
    return source
  }
  if (isBlob(source) || isBytes(source) || 'string' === typeof source) {
    return entity._client.binary.bytes(source)
  }
  return undefined
}


function headerMap(headers) {
  const out = {}
  if ('function' === typeof headers?.forEach) {
    headers.forEach((value, key) => { out[String(key).toLowerCase()] = String(value) })
  }
  else {
    for (const key of Object.keys(headers || {})) {
      out[key.toLowerCase()] = String(headers[key])
    }
  }
  return out
}


// An upload session's driver: send() is a loop over the entity's own
// operations, reading the offset and appending from it in chunks, each one
// run of the pipeline; the dialect's plugin says what goes on the wire.
class BinarySessions {
  #feature
  #state = new WeakMap()

  constructor(feature) {
    this.#feature = feature
  }

  state(entity) {
    let state = this.#state.get(entity)
    if (null == state) {
      state = {}
      this.#state.set(entity, state)
    }
    return state
  }

  driver(entity, def) {
    return {
      send: (source, opts, ctrl) => this.send(entity, def, source, opts, ctrl),
      token: () => this.token(entity, def),
      resume: (token) => this.resume(entity, def, token),
    }
  }

  // A create of a session entity says where the session is.
  done(ctx) {
    if ('create' !== ctx.op?.name || 'function' !== typeof ctx.entity?._binarySession ||
      null == ctx.result || false === ctx.result.ok) {
      return
    }
    const state = this.state(ctx.entity)
    const url = ctx.spec?.url
    const location = headerValue(ctx.result.headers, 'location')
    try {
      state.origin = new URL(url).origin
      if ('' !== location) {
        state.location = new URL(location, url).href
      }
    }
    catch (_e) { }
  }

  token(entity, def) {
    const state = this.state(entity)
    const record = entity.data() || {}
    const token = {
      binary$: TOKEN,
      entity: entity.name,
      dialect: def.dialect,
      match: { ...(null == record.id ? {} : { id: record.id }), ...(entity.match() || {}) },
      offset: whole(state.offset) ? state.offset : 0,
      size: whole(state.size) ? state.size : whole(record.size) ? record.size : undefined,
    }
    if (null == token.size) delete token.size
    if (null != state.location) token.url = state.location
    this.#capability(entity._entctx, token)
    return token
  }

  resume(entity, def, token) {
    const ctx = entity._entctx
    const invalid = (why) => ctx.error('binary_resume_invalid', 'The resume token ' +
      why + '.')
    if (null == token || 'object' !== typeof token || TOKEN !== token.binary$) {
      throw invalid('is not an upload session\'s')
    }
    if (entity.name !== token.entity || def.dialect !== token.dialect) {
      throw invalid('is for another entity or dialect')
    }
    const match = token.match
    if (null == match || 'object' !== typeof match || Array.isArray(match) ||
      Object.values(match).some((v) => null != v && 'object' === typeof v)) {
      throw invalid('names no record')
    }
    if (!whole(token.offset) || (null != token.size && !whole(token.size))) {
      throw invalid('holds no whole offset and size')
    }
    let url
    if (null != token.url) {
      try { url = new URL(token.url) } catch (_e) { }
      if (null == url || ('http:' !== url.protocol && 'https:' !== url.protocol)) {
        throw invalid('holds a session URL that is not http or https')
      }
    }
    this.#capability(ctx, token)

    const next = entity.make()
    next.match({ ...match })
    next.data({ ...match })
    const state = this.state(next)
    state.offset = token.offset
    state.size = token.size
    state.location = url?.href
    return next
  }

  async send(entity, def, source, opts, ctrl) {
    const ctx = entity._entctx
    const feature = this.#feature
    const name = PLUGIN[def.dialect]
    const dialect = feature._plugins[name]
    if (null == dialect) {
      throw ctx.error('binary_feature_inactive', 'send() needs the binary feature\'s ' + name +
        ' plugin, which this SDK does not have active.')
    }
    if (false === feature._options.write) {
      throw feature._denied(ctx, 'write')
    }

    const state = this.state(entity)
    this.#origins(ctx, state)

    const src = asSource(entity, source)
    if (null == src || 'function' !== typeof src.openAt) {
      throw ctx.error('binary_source_refused', 'send() takes bytes, a Blob, a string or a ' +
        'source built by client.binary.')
    }
    const cursor = new SourceCursor(src)

    const options = feature._options.session || {}
    const attempts = numericOption(options.attempts, ATTEMPTS, 1)
    let chunk = numericOption(opts?.chunk, numericOption(options.chunk, CHUNK, 1), 1)

    const progress = ctrl?.progress
    let last = 0
    let attempt = 1
    const report = (offset, size, final = false) => {
      const now = Date.now()
      if ('function' === typeof progress && (final || PROGRESS_INTERVAL <= now - last)) {
        last = now
        progress({ slot: '', direction: 'write', count: offset, total: size, attempt,
          restarted: 1 < attempt })
      }
    }

    let read = await this.#offset(entity, def, dialect, ctrl)
    if (null != read.limit) chunk = Math.min(chunk, read.limit)
    const size = [opts?.size, src.size, state.size, read.size].find((n) => whole(n))
    if (null == size) {
      throw ctx.error('binary_source_refused', 'send() needs the size of what it sends: give ' +
        'a source that knows it, or the size option.')
    }
    state.size = size
    let offset = read.offset
    let failures = 0

    while (offset < size) {
      const length = Math.min(chunk, size - offset)
      const end = offset + length
      try {
        const answer = await this.#append(entity, def, dialect, cursor, offset, length, size, ctrl)
        const moved = dialect.offsetOf(answer)
        if (null === moved) {
          throw unfit(ctx)
        }
        if (null != moved && (moved <= offset || moved > end)) {
          throw Object.assign(ctx.error('binary_session_conflict', 'The session answered ' +
            'an offset outside the bytes just sent.'), { status: 409, sessionOffset: moved })
        }
        offset = moved ?? end
        state.offset = offset
        failures = 0
        report(offset, size)
      }
      catch (err) {
        if ('request_aborted' === err?.code || true === ctrl?.signal?.aborted) throw err
        const status = Number(err?.status)
        if (404 === status || 410 === status) {
          throw gone(ctx, status)
        }
        if (!cursor.replayable) {
          cursor.failed = true
          if ('binary_source_spent' === err?.code) throw err
          throw spent(ctx)
        }
        failures++
        attempt++
        if (attempts <= failures) throw err
        const told = 409 === status ? (err.sessionOffset ??
          dialect.offsetOf(headerMap(err?.result?.headers))) : undefined
        offset = whole(told) ? told : (await this.#offset(entity, def, dialect, ctrl)).offset
        state.offset = offset
      }
    }

    report(offset, size, true)
    return entity
  }

  // A session URL on another origin is a capability, followed by no append
  // unless its host is one the hosts option names.
  #origins(ctx, state) {
    if (null == state.location || null == state.origin) return
    const url = new URL(state.location)
    if (url.origin === state.origin) return
    const hosts = transferHosts(ctx)
    if (!hosts.includes(url.hostname.toLowerCase()) && !hosts.includes(url.host.toLowerCase())) {
      throw ctx.error('binary_redirect_refused', 'The upload session is on another origin, ' +
        'which no append reaches unless the binary feature\'s hosts option names it.')
    }
  }

  #capability(ctx, token) {
    const add = ctx?.utility?.cleanAdd
    if ('function' !== typeof add) return
    if (null != token.url) add(ctx, token.url)
    for (const value of Object.values(token.match || {})) {
      if ('string' === typeof value) add(ctx, value)
    }
  }

  #transfer(dialect, phase, headers) {
    const transfer = this.#feature._transfer({ slot: '', direction: 'write' }, {}, undefined)
    transfer.session = { dialect: dialect.dialect, phase, headers }
    return transfer
  }

  async #offset(entity, def, dialect, ctrl)
 {
    const transfer = this.#transfer(dialect, 'offset', dialect.offsetHeaders())
    try {
      await entity[def.offset]({}, { ...(ctrl || {}), progress: undefined, transfer })
    }
    catch (err) {
      const status = Number(err?.status)
      throw 404 === status || 410 === status ? gone(entity._entctx, status) : err
    }
    const answer = transfer.session.answer || {}
    const record = entity.data() || {}
    const told = dialect.offsetOf(answer)
    const stated = dialect.sizeOf?.(answer)
    if (null === told || null === stated) {
      throw unfit(entity._entctx)
    }
    const offset = told ?? (whole(record.offset) ? record.offset : 0)
    const size = stated ?? (whole(record.size) ? record.size : undefined)
    return { offset, size, limit: dialect.limitOf?.(answer) }
  }

  async #append(entity, def, dialect, cursor,
    offset, length, size, ctrl) {
    const ctx = entity._entctx
    const body = cursor.slice(ctx, offset, length)
    const transfer = this.#transfer(dialect, 'append',
      dialect.appendHeaders(offset, length, offset + length === size))
    transfer.total = length
    await entity[def.append]({ [RAW_BODY]: body }, { ...(ctrl || {}), progress: undefined, transfer })
    return transfer.session.answer || {}
  }
}


// The record a session transfer's answer leaves for the driver.
function sessionAnswer(transfer, headers) {
  if (null != transfer?.session) {
    transfer.session.answer = headerMap(headers)
  }
}


module.exports = {
  BinarySessions,
  sessionAnswer,
}