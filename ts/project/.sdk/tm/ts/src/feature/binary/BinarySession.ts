import type { Context } from '../../types'

import { BinarySourceBase, asSource, toBytes } from '../../utility/BinaryUtility'
import { RAW_BODY, headerValue, retryAfterMs } from '../../utility/MediaUtility'
import { capabilityForms, numericOption, transferHosts } from '../../utility/TransferUtility'
import { apiOrigin, serverUrl } from '../../utility/OriginUtility'


const PLUGIN: Map<string, string> = new Map([
  ['tus', 'session-tus'], ['ietf', 'session-rufh'],
  ['graph', 'session-graph'], ['google', 'session-google'],
])

const CHUNK = 8388608

const ATTEMPTS = 5

const TOKEN = 'session'

// The least a server may hold an append to while more than that is left.
const APPEND_FLOOR = 1024

const DIGEST = /^[A-Za-z0-9+/]{43}=$/

// The refusals that say how long to wait before another request.
const WAITED = [429, 503]


type SessionDef = { dialect: string, append: string, offset: string }

// What the SDK knows of one session, kept for as long as its entity instance
// lives: where the create said it is, and how far it has gone.
type SessionState = {
  location?: string
  origin?: string
  size?: number
  offset?: number
  sha256?: string
  resumed?: boolean
  refused?: number
}

type SessionRead = { offset: number, size?: number, limit?: number, complete?: boolean }

// What an append's answer says of the session: its refusal as `err`, and as
// `after` the time that the refusal asks to wait.
type SessionSaid = { offset?: number | null, complete?: boolean, err?: any, after?: string }

// How the loop reaches a session.
type SessionWay = {
  ctx: any
  // The call that the loop runs for, as its messages name it.
  call: string
  // Whether the dialect says when an upload is complete.
  signals: boolean
  // Each append but the last is a multiple of `grain`, and none is over `most`.
  grain?: number
  most?: number
  // False where the dialect has no empty append.
  empty?: boolean
  offset: () => Promise<SessionRead>
  append: (cursor: SourceCursor, offset: number, length: number, final: boolean) =>
    Promise<SessionSaid>
  // Told of each offset that the loop goes on from.
  keep?: (state: SessionState) => void
}


// The plugin that speaks a dialect, undefined for one that this SDK does not know.
function sessionPlugin(dialect: any): string | undefined {
  return PLUGIN.get(dialect)
}


function whole(n: any, min = 0): n is number {
  return Number.isSafeInteger(n) && min <= n
}


// SHA-256 where the runtime has it; without it a session keeps no digest.
function sha256(): any {
  try {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    return require('node:crypto').createHash('sha256')
  }
  catch (_e) {
    return undefined
  }
}


// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
class Prefix {
  #base: any
  #run: any
  at = 0
  #runAt = 0

  constructor(hash: any) {
    this.#base = hash
    this.#run = hash.copy()
  }

  feed(at: number, chunk: Uint8Array): void {
    if (at <= this.#runAt && this.#runAt < at + chunk.byteLength) {
      this.#run.update(chunk.subarray(this.#runAt - at))
      this.#runAt = at + chunk.byteLength
    }
  }

  // The digest moves to a stated offset; false when the bytes up to it
  // cannot be read again.
  async settle(ctx: Context, cursor: SourceCursor, offset: number): Promise<boolean> {
    if (offset !== this.#runAt) {
      if (!cursor.replayable) return false
      const from = offset < this.at ? 0 : this.at
      this.#run = 0 === from ? sha256() : this.#base.copy()
      this.#runAt = from
      for await (const chunk of cursor.source.openAt(ctx, from)) {
        const part = chunk.subarray(0, Math.max(0, offset - this.#runAt))
        this.#run.update(part)
        this.#runAt += part.byteLength
        if (offset <= this.#runAt) break
      }
      if (offset !== this.#runAt) return false
    }
    this.#base = this.#run.copy()
    this.at = offset
    return true
  }

  digest(): string {
    return this.#base.copy().digest('base64')
  }
}


// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice
// in turn, and is spent the moment a slice it fed fails.
class SourceCursor {
  source: any
  prefix?: Prefix
  #reader?: AsyncIterator<Uint8Array>
  #pending?: Uint8Array
  #at = 0
  failed = false

  constructor(source: any) {
    this.source = source
  }

  get replayable(): boolean {
    return true === this.source.replayable
  }

  slice(ctx: Context, start: number, length: number): BinarySourceBase {
    return new SliceSource(this, ctx, start, length, this.source.type)
  }

  async *read(ctx: Context, start: number, length: number): AsyncGenerator<Uint8Array> {
    let left = length
    if (this.replayable) {
      for await (const chunk of this.source.openAt(ctx, start)) {
        if (left <= 0) break
        const part = chunk.byteLength > left ? chunk.subarray(0, left) : chunk
        this.prefix?.feed(start + length - left, part)
        left -= part.byteLength
        yield part
      }
    }
    else {
      if (null == this.#reader) {
        this.#reader = this.source.openAt(ctx, start)[Symbol.asyncIterator]()
        this.#at = start
      }
      if (this.failed || start !== this.#at) {
        throw spent(ctx)
      }
      while (0 < left) {
        let chunk = this.#pending
        this.#pending = undefined
        if (null == chunk) {
          const next = await this.#reader!.next()
          if (next.done) break
          chunk = toBytes(next.value)
        }
        if (chunk.byteLength > left) {
          this.#pending = chunk.subarray(left)
          chunk = chunk.subarray(0, left)
        }
        left -= chunk.byteLength
        this.prefix?.feed(this.#at, chunk)
        this.#at += chunk.byteLength
        yield chunk
      }
    }
    if (0 < left) {
      throw ctx.error('binary_source_refused', 'The source ended ' + left +
        ' bytes before the size the session was given.')
    }
  }

  // The caller's source is let go: a stream returned or cancelled.
  async release(): Promise<void> {
    const reader = this.#reader
    this.#reader = undefined
    this.failed = true
    try {
      await reader?.return?.(undefined)
    }
    catch (_e) { }
    try {
      await this.source.release?.()
    }
    catch (_e) { }
  }
}


// One append's share of a source.
class SliceSource extends BinarySourceBase {
  readonly kind = 'bytes'
  #cursor: SourceCursor
  #start: number
  #length: number

  constructor(cursor: SourceCursor, _ctx: Context, start: number, length: number, type?: string) {
    super({ type })
    this.#cursor = cursor
    this.#start = start
    this.#length = length
  }

  get size(): number {
    return this.#length
  }

  get replayable(): boolean {
    return this.#cursor.replayable
  }

  open(ctx: Context): AsyncIterable<Uint8Array> {
    return this.#cursor.read(ctx, this.#start, this.#length)
  }
}


// `sent` says that the file's last bytes went to the session before.
function gone(ctx: any, status: number, sent: boolean): Error {
  return Object.assign(ctx.error('binary_session_expired', 'The upload session is gone (HTTP ' +
    status + '): it expired or was abandoned; open a new one.' + (!sent ? '' : ' The last bytes ' +
    'of the file had been sent to it, so the file may have arrived.')), { status })
}


function unfit(ctx: any): Error {
  return Object.assign(ctx.error('binary_session_conflict', 'The session answered no offset ' +
    'that can be read, or an offset or a length that does not fit a safe integer.'),
    { status: 409 })
}


function conflict(ctx: any, why: string): Error {
  return Object.assign(ctx.error('binary_session_conflict', 'The session ' + why + '.'),
    { status: 409 })
}


function spent(ctx: any): Error {
  return ctx.error('binary_source_spent', 'A stream source is read once: an append that ' +
    'failed after its bytes left cannot be sent again. Send a source that can be read again ' +
    '(bytes or a file) to resume.')
}


// The URL is on an origin the entity's operations go to: the client's base, or
// a server that one of them declares.
function ownOrigin(ctx: any, entity: string, url: URL): boolean {
  const ops: any[] = Object.values(ctx.config?.entity?.[entity]?.op || {})
  const servers = ops.flatMap((op) => op.points || []).flatMap((point) => point.servers || [])
  return apiOrigin(ctx, url.href, { origins: servers.map((server) => serverUrl(ctx, server).url) })
}


// The API's own origin, or a host the hosts option names.
function reachable(ctx: any, own: boolean, url: URL): boolean {
  if (own) return true
  const hosts = transferHosts(ctx)
  return hosts.includes(url.hostname.toLowerCase()) || hosts.includes(url.host.toLowerCase())
}


function headerMap(headers: any): Record<string, string> {
  const out: Record<string, string> = Object.create(null)
  if ('function' === typeof headers?.forEach) {
    headers.forEach((value: any, key: any) => { out[String(key).toLowerCase()] = String(value) })
  }
  else {
    for (const key of Object.keys(headers || {})) {
      out[key.toLowerCase()] = String(headers[key])
    }
  }
  return out
}


// A session reached by its entity's own operations, each request one run of the
// pipeline; the dialect's plugin says what goes on the wire.
class EntityWay implements SessionWay {
  readonly call = 'send()'
  readonly signals: boolean
  #feature: any
  #entity: any
  #def: SessionDef
  #dialect: any
  #ctrl: any

  constructor(feature: any, entity: any, def: SessionDef, dialect: any, ctrl?: any) {
    this.#feature = feature
    this.#entity = entity
    this.#def = def
    this.#dialect = dialect
    this.#ctrl = ctrl
    this.signals = 'function' === typeof dialect.completeOf
  }

  get ctx(): any {
    return this.#entity._entctx
  }

  async offset(): Promise<SessionRead> {
    const entity = this.#entity
    const dialect = this.#dialect
    const transfer = this.#transfer('offset', dialect.offsetHeaders())
    await entity[this.#def.offset]({}, this.#passed(transfer))
    const answer = transfer.session.answer || {}
    const record = entity.data() || {}
    const told = dialect.offsetOf(answer)
    const stated = dialect.sizeOf?.(answer)
    if (null === told || null === stated) {
      throw unfit(entity._entctx)
    }
    const offset = told ?? (whole(record.offset) ? record.offset : 0)
    const size = stated ?? (whole(record.size) ? record.size : undefined)
    return { offset, size, limit: dialect.limitOf?.(answer), complete: dialect.completeOf?.(answer) }
  }

  async append(cursor: SourceCursor, offset: number, length: number, final: boolean):
    Promise<SessionSaid> {
    const dialect = this.#dialect
    const transfer = this.#transfer('append', dialect.appendHeaders(offset, length, final))
    transfer.total = length
    let err: any
    try {
      await this.#entity[this.#def.append](
        { [RAW_BODY]: cursor.slice(this.ctx, offset, length) }, this.#passed(transfer))
    }
    catch (thrown) {
      err = thrown
    }
    const answer = transfer.session.answer || {}
    return {
      offset: dialect.offsetOf(answer), complete: dialect.completeOf?.(answer), err,
      after: answer['retry-after'],
    }
  }

  #passed(transfer: Record<string, any>): Record<string, any> {
    return { ...(this.#ctrl || {}), progress: undefined, transfer }
  }

  #transfer(phase: string, headers: Record<string, string>): Record<string, any> {
    const transfer = this.#feature._transfer({ slot: '', direction: 'write' }, {}, undefined)
    transfer.session = { dialect: this.#dialect.dialect, phase, headers }
    return transfer
  }
}


// An upload session's driver: send() is a loop that reads the offset and
// appends from it in chunks, whichever way the session is reached.
class BinarySessions {
  #feature: any
  #state: WeakMap<object, SessionState> = new WeakMap()

  constructor(feature: any) {
    this.#feature = feature
  }

  state(entity: object): SessionState {
    let state = this.#state.get(entity)
    if (null == state) {
      state = {}
      this.#state.set(entity, state)
    }
    return state
  }

  driver(entity: any, def: SessionDef) {
    return {
      send: (source: any, opts?: any, ctrl?: any) => this.send(entity, def, source, opts, ctrl),
      token: () => this.token(entity, def),
      resume: (token: any) => this.resume(entity, def, token),
    }
  }

  // A create of a session entity says where the session is.
  done(ctx: any): void {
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
        const at = new URL(location, url)
        state.location = at.href
        // The session keeps this URL, so its mask outlives the call that met it.
        if (at.origin !== state.origin) this.#capability(ctx, { url: at.href })
      }
    }
    catch (_e) { }
  }

  token(entity: any, def: SessionDef): Record<string, any> {
    const state = this.state(entity)
    const record = entity.data() || {}
    // resume() takes no list and no map in a token's match.
    const match = Object.entries({
      ...(null == record.id ? {} : { id: record.id }), ...(entity.match() || {}),
    }).filter(([, val]) => null == val || 'object' !== typeof val)
    const token: Record<string, any> = {
      binary$: TOKEN,
      entity: entity.name,
      dialect: def.dialect,
      match: Object.fromEntries(match),
      offset: whole(state.offset) ? state.offset : 0,
      size: whole(state.size) ? state.size : whole(record.size) ? record.size : undefined,
    }
    if (null == token.size) delete token.size
    if (null != state.location) token.url = state.location
    if (null != state.sha256 && whole(state.offset)) token.sha256 = state.sha256
    if (null != state.refused) token.refused = state.refused
    this.#capability(entity._entctx, token)
    return token
  }

  resume(entity: any, def: SessionDef, token: any): any {
    const ctx = entity._entctx
    const invalid = (why: string) => ctx.error('binary_resume_invalid', 'The resume token ' +
      why + '.')
    if (null == token || 'object' !== typeof token || TOKEN !== token.binary$) {
      throw invalid('is not an upload session\'s')
    }
    if (undefined !== token.slot) {
      throw invalid('is a binary slot\'s: give it to the slot\'s put() as its resume option')
    }
    if (entity.name !== token.entity || def.dialect !== token.dialect) {
      throw invalid('is for another entity or dialect')
    }
    const match = token.match
    if (null == match || 'object' !== typeof match || Array.isArray(match) ||
      Object.values(match).some((v: any) => null != v && 'object' === typeof v)) {
      throw invalid('names no record')
    }
    if (!whole(token.offset) || (null != token.size && !whole(token.size))) {
      throw invalid('holds no whole offset and size')
    }
    if (null != token.size && token.size < token.offset) {
      throw invalid('holds an offset past its size')
    }
    if (null != token.sha256 && !('string' === typeof token.sha256 && DIGEST.test(token.sha256))) {
      throw invalid('holds a digest that is not a SHA-256 value')
    }
    if (null != token.refused) {
      throw invalid('is of an upload that was refused: open a new one')
    }
    let url: URL | undefined
    if (null != token.url) {
      try { url = new URL(token.url) } catch (_e) { }
      if (null == url || ('http:' !== url.protocol && 'https:' !== url.protocol)) {
        throw invalid('holds a session URL that is not http or https')
      }
      if ('' !== url.username || '' !== url.password) {
        throw invalid('holds a session URL with credentials in it')
      }
      if (!reachable(ctx, ownOrigin(ctx, entity.name, url), url)) {
        throw invalid('holds a session URL on an origin this client does not reach')
      }
    }
    this.#capability(ctx, token)

    const next = entity.make()
    next.match({ ...match })
    next.data({ ...match })
    const state = this.state(next)
    state.offset = token.offset
    state.size = token.size
    state.sha256 = token.sha256
    state.location = url?.href
    state.origin = url?.origin
    state.resumed = true
    return next
  }

  async send(entity: any, def: SessionDef, source: any, opts?: any, ctrl?: any): Promise<any> {
    const ctx = entity._entctx
    const feature = this.#feature
    const name = PLUGIN.get(def.dialect)
    const dialect = null == name ? undefined : feature._plugins[name]
    if (null == dialect) {
      throw ctx.error('binary_feature_inactive', 'send() needs the binary feature\'s ' +
        (name ?? 'session') + ' plugin, which this SDK does not have active.')
    }
    if (false === feature._options.write) {
      throw feature._denied(ctx, 'write')
    }

    const state = this.state(entity)
    this.#origins(ctx, state)

    const src: any = asSource(source)
    if (null == src || 'function' !== typeof src.openAt) {
      throw ctx.error('binary_source_refused', 'send() takes bytes, a Blob, a string or a ' +
        'source built by client.binary.')
    }
    const transfer = feature._transfer({ slot: '', direction: 'write' }, {}, ctrl)
    await this.drive(new EntityWay(feature, entity, def, dialect, ctrl), state, src, transfer,
      opts, ctrl)
    transfer.tick(true)
    return entity
  }

  // Sends a source to a session, however it is reached, and lets the source go.
  async drive(way: SessionWay, state: SessionState, source: any, transfer: Record<string, any>,
    opts?: any, ctrl?: any): Promise<void> {
    const cursor = new SourceCursor(source)
    try {
      await this.#send(way, state, cursor, transfer, opts, ctrl)
    }
    finally {
      await cursor.release()
    }
  }

  // The transfer is the whole upload's: what it has moved is what was acknowledged.
  async #send(way: SessionWay, state: SessionState, cursor: SourceCursor,
    transfer: Record<string, any>, opts?: any, ctrl?: any): Promise<void> {
    const { ctx, signals } = way
    if (null != state.refused) {
      throw conflict(ctx, 'ended with HTTP ' + state.refused + ' and takes no more bytes: ' +
        'open a new one')
    }
    const options = this.#feature._options.session || {}
    const attempts = numericOption(options.attempts, ATTEMPTS, 1)
    let chunk = numericOption(opts?.chunk, numericOption(options.chunk, CHUNK, 1), 1)

    // Whether the session may hold the file's last bytes: they were sent to it.
    let tail = whole(state.size, 1) && state.size === state.offset
    const read = async (): Promise<SessionRead> => {
      try {
        return await way.offset()
      }
      catch (err: any) {
        const status = Number(err?.status)
        throw 404 === status || 410 === status ? gone(ctx, status, tail) : err
      }
    }

    const first = await read()
    const known = [opts?.size, cursor.source.size, state.size, first.size].filter((n) => whole(n))
    if (0 === known.length) {
      throw ctx.error('binary_source_refused', way.call + ' needs the size of what it sends: ' +
        'give a source that knows it, or the size option.')
    }
    const size: number = known[0]
    if (known.some((n) => n !== size)) {
      throw true === state.resumed ?
        ctx.error('binary_resume_invalid', 'The source is not the file the session holds: ' +
          'their sizes differ.') :
        ctx.error('binary_source_refused', 'The source\'s size, the size option and the ' +
          'session\'s size do not agree.')
    }
    if (size < first.offset) {
      throw conflict(ctx, 'answered an offset past the size of the upload')
    }
    if (null != first.limit) {
      if (first.limit < APPEND_FLOOR && first.limit < size - first.offset) {
        throw conflict(ctx, 'limits an append to ' + first.limit + ' bytes, below the least ' +
          'this SDK sends (' + APPEND_FLOOR + ')')
      }
      chunk = Math.min(chunk, first.limit)
    }
    const grain = way.grain ?? 1
    chunk = Math.min(chunk, way.most ?? chunk)
    chunk = Math.max(grain, chunk - chunk % grain)
    state.size = size

    await this.#verify(ctx, state, cursor, first.offset)
    way.keep?.(state)

    let offset = first.offset
    let acked = offset
    let sent = offset
    let attempt = 1
    let failures = 0
    let rewinds = 0
    let complete = false
    let refusal: any
    const counted = () => Object.assign(transfer, { count: offset, total: size, attempt })

    // An offset the server states: whole, within what was sent and the
    // size; one behind what it acknowledged is a rewind, which no later
    // success forgives.
    const stated = (told: number | null | undefined): number => {
      if (null === told) throw unfit(ctx)
      if (!whole(told) || size < told || Math.max(sent, acked) < told) {
        throw conflict(ctx, 'answered an offset past the bytes sent or the size of the upload')
      }
      if (told < acked) {
        rewinds++
        if (attempts <= rewinds) {
          throw conflict(ctx, 'moved its offset back behind bytes it had acknowledged, more ' +
            'often than the attempts option allows')
        }
      }
      acked = Math.max(acked, told)
      return told
    }
    // The server's word completes an upload at its last byte, and refuses one before it.
    const judge = (said?: boolean) => {
      if (true === said && offset < size) {
        throw conflict(ctx, 'marked the upload complete before its last byte')
      }
      complete = offset === size && (!signals || true === said)
    }
    const settle = async (at: number) => {
      offset = at
      state.offset = at
      state.sha256 = await cursor.prefix?.settle(ctx, cursor, at) ? cursor.prefix!.digest() : undefined
      if (null == state.sha256) cursor.prefix = undefined
      way.keep?.(state)
    }
    const reread = async () => {
      const again = await read()
      await settle(stated(again.offset))
      judge(again.complete)
      tail = offset === size
    }
    judge(first.complete)

    while (!complete) {
      const length = Math.min(chunk, size - offset)
      if (0 === length && false === way.empty) {
        throw refusal ?? conflict(ctx, 'holds the whole file and has not completed it')
      }
      const end = offset + length
      const final = end === size
      const before = tail
      tail = tail || final
      sent = Math.max(sent, end)
      const said = await way.append(cursor, offset, length, final)
      const { err, complete: confirms } = said
      if (null != err) {
        if ('request_aborted' === err?.code || true === ctrl?.signal?.aborted) throw err
        const status = Number(err?.status)
        // The upload is whole, and what it was for refused it: no append changes that.
        if (400 <= status && true === confirms) {
          state.refused = status
          throw err
        }
        if (404 === status || 410 === status) {
          throw gone(ctx, status, before)
        }
        if (!cursor.replayable) {
          cursor.failed = true
          if ('binary_source_spent' === err?.code) throw err
          throw spent(ctx)
        }
        failures++
        attempt++
        if (attempts <= failures) throw err
        refusal = 400 <= status ? err : undefined
        await this.#wait(ctx, status, said.after, ctrl)
        await reread()
        continue
      }

      let moved = said.offset
      // An answer that says only whether the upload is complete took the whole append.
      if (undefined === moved && !final && undefined !== confirms) {
        moved = end
      }
      if (undefined === moved) {
        if (!(signals && final)) {
          throw conflict(ctx, 'answered an append without the offset it reached')
        }
        if (true !== confirms) {
          await reread()
          if (!complete) throw conflict(ctx, 'did not confirm the upload complete')
          break
        }
        moved = size
      }
      const was = offset
      await settle(stated(moved))
      if (true === confirms) judge(true)
      if (final && offset === size) {
        if (!signals || false !== confirms) {
          complete = true
        }
        else {
          await reread()
          if (!complete) throw conflict(ctx, 'did not confirm the upload complete')
        }
      }
      else if (offset <= was) {
        failures++
        attempt++
        if (attempts <= failures) {
          throw conflict(ctx, 'took no bytes of an append, more often than the attempts ' +
            'option allows')
        }
        continue
      }
      else {
        failures = 0
      }
      counted().tick()
    }
    counted()
  }

  // The time that a refusal names passes before the session is asked again, by a
  // request that fails at once where the call was given up on.
  async #wait(ctx: any, status: number, after: string | undefined, ctrl?: any): Promise<void> {
    const ms = WAITED.includes(status) ? retryAfterMs(String(after ?? ''), Date.now()) : null
    if (null == ms) return
    await this.#feature._pause(ctx, ms, ctrl?.signal).catch(() => undefined)
  }

  // A source that can be read from its start must begin with the bytes the
  // session already holds, as far as a digest of them was kept.
  async #verify(ctx: any, state: SessionState, cursor: SourceCursor, offset: number):
    Promise<void> {
    const hash = sha256()
    if (null == hash) return
    cursor.prefix = new Prefix(hash)
    if (null != state.sha256 && whole(state.offset) && cursor.replayable) {
      if (!await cursor.prefix.settle(ctx, cursor, state.offset!) ||
        state.sha256 !== cursor.prefix.digest()) {
        throw ctx.error('binary_resume_invalid', 'The source is not the file the session ' +
          'holds: its first ' + state.offset + ' bytes differ.')
      }
    }
    state.offset = offset
    state.sha256 = await cursor.prefix.settle(ctx, cursor, offset) ? cursor.prefix.digest() :
      undefined
    if (null == state.sha256) cursor.prefix = undefined
  }

  // A session URL is a capability and no request follows it. One on another
  // origin refuses the session unless the hosts option names its host.
  #origins(ctx: any, state: SessionState): void {
    if (null == state.location) return
    const url = new URL(state.location)
    if (!reachable(ctx, url.origin === state.origin, url)) {
      throw ctx.error('binary_redirect_refused', 'The upload session is on another origin, ' +
        'which no append reaches unless the binary feature\'s hosts option names it.')
    }
  }

  #capability(ctx: any, token: Record<string, any>): void {
    const add = ctx?.utility?.cleanAdd
    if ('function' !== typeof add) return
    if (null != token.url) {
      for (const form of capabilityForms(ctx, new URL(token.url))) add(ctx, form)
    }
    for (const value of Object.values(token.match || {})) {
      if ('string' === typeof value) add(ctx, value)
    }
  }
}


// The record a session transfer's answer leaves for the driver.
function sessionAnswer(transfer: any, headers: any): void {
  if (null != transfer?.session) {
    transfer.session.answer = headerMap(headers)
  }
}


export type { SessionRead, SessionSaid, SessionState, SessionWay, SourceCursor }

export {
  BinarySessions,
  DIGEST,
  TOKEN,
  conflict,
  headerMap,
  sessionAnswer,
  sessionPlugin,
  unfit,
  whole,
}
