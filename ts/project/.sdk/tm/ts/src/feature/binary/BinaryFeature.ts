import type { Context, FeatureOptions } from '../../types'

import { BaseFeature } from '../base/BaseFeature'
import { FEATURE_PLUGINS } from '../../Config'
import {
  BinarySourceBase, cutUtf8, isBlob, isBytes, isSource, toBytes,
} from '../../utility/BinaryUtility'
import {
  RAW_BODY, headerInteger, headerValue, isStream, retryAfterMs,
} from '../../utility/MediaUtility'
import { OPTION, featurePath, option } from '../../utility/OptionUtility'
import {
  answeredFile, bodyFailure, cancelBody, contentCoding, contentRange, lengthFailure,
  numericOption, rangeAnswered, transferLimits,
} from '../../utility/TransferUtility'
import { BinarySessions, sessionAnswer, sessionPlugin } from './BinarySession'


const PROGRESS_INTERVAL = 100

const DIGESTS = ['sha-512', 'sha-256']

const DIGEST_VALUE = /^:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$/

const MAX_BUFFER = 16777216

const MAX_BYTES = 1073741824

const ATTEMPTS = 5

// A timer set for longer than this rings at once.
const MAX_TIMER = 2147483647


type Sink = {
  write: (chunk: Uint8Array) => any
  commit: () => any
  abort: () => any
}

type SinkMaker = (ctx: Context, transfer: Record<string, any>) => Sink | Promise<Sink>

// A token, in a holder that each slot which keeps the same upload session
// shares: what ends the session empties it.
type Kept = { token?: Record<string, any> }

// The token of a slot: `own` is what of it is this slot's, whoever filled the holder.
type SlotToken = { kept: Kept, own: Record<string, any> }

// What a body must add up to: its declared length, else a bound named by
// the option that sets it.
type Expect = {
  length?: number
  cap?: number
  capName?: string
  digest?: { algorithm: string, value: string }
  coded?: boolean
}


// Controls (C0, C1), line and paragraph separators, format characters (the
// bidirectional and zero-width ones among them), and the characters a file
// system reserves.
const UNSAFE_NAME = /[\u0000-\u001f\u007f-\u009f\u2028\u2029\p{Cf}:*?"<>|]/gu

// The name a server gives a file, made safe to join to a directory: its base
// name, without control or reserved characters, never a dotfile, `.` or `..`.
function safeName(name: any): string | undefined {
  if ('string' !== typeof name) {
    return undefined
  }
  let base = (name.split(/[\\/]/).pop() || '')
    .replace(UNSAFE_NAME, '')
    .replace(/^\.+/, '')
    .replace(/[. ]+$/, '')
  if ('' === base.replace(/[\s.]/gu, '')) {
    return undefined
  }
  if (/^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i.test(base)) {
    base = '_' + base
  }
  return cutUtf8(base, 255)
}


// The parameters after a Content-Disposition type, by lowercased name: each
// value a token or a quoted string, so a quoted value never holds a parameter.
// The first of a repeated name counts.
function dispositionParams(header: string): Map<string, string> {
  const params = new Map<string, string>()
  let at = header.indexOf(';')
  while (0 <= at) {
    const eq = header.indexOf('=', at + 1)
    const semi = header.indexOf(';', at + 1)
    if (eq < 0) {
      break
    }
    if (0 <= semi && semi < eq) {
      at = semi
      continue
    }
    const name = header.slice(at + 1, eq).trim().toLowerCase()
    let i = eq + 1
    while (' ' === header[i] || '\t' === header[i]) {
      i++
    }
    let value = ''
    if ('"' === header[i]) {
      for (i++; i < header.length && '"' !== header[i]; i++) {
        if ('\\' === header[i] && i + 1 < header.length) {
          i++
        }
        value += header[i]
      }
      at = header.indexOf(';', i)
    }
    else {
      at = header.indexOf(';', i)
      value = header.slice(i, at < 0 ? undefined : at).trim()
    }
    if (!params.has(name)) {
      params.set(name, value)
    }
  }
  return params
}


// RFC 6266: an extended `filename*` wins over a plain `filename`.
function dispositionName(header: string): string | undefined {
  const params = dispositionParams(header)
  const ext = /^utf-8'[^']*'(.*)$/i.exec(params.get('filename*') ?? '')
  if (null != ext) {
    try {
      return safeName(decodeURIComponent(ext[1]))
    }
    catch (_e) { }
  }
  return safeName(params.get('filename'))
}


// Digest fields: the strongest SHA-2 digest offered, if any.
// An offered SHA-2 value that is not `:<base64>:` fails closed: it is
// answered as invalid, never as no digest. The last of a repeated key counts.
function offeredDigest(header: string):
  { algorithm: string, value: string, invalid?: boolean } | undefined {
  const found = new Map<string, string>()
  for (const item of header.split(',')) {
    const m = /^\s*([a-z0-9-]+)\s*=\s*(.*?)\s*$/i.exec(item)
    if (null != m) {
      found.set(m[1].toLowerCase(), m[2])
    }
  }
  const offered = DIGESTS.filter((alg) => found.has(alg))
  const bad = offered.find((alg) => !DIGEST_VALUE.test(found.get(alg) as string))
  if (null != bad) {
    return { algorithm: bad, value: '', invalid: true }
  }
  const algorithm = offered[0]
  return null == algorithm ? undefined :
    { algorithm, value: (found.get(algorithm) as string).slice(1, -1) }
}


function rangeHeader(range: any): string {
  return null != range.last ? 'bytes=-' + range.last :
    'bytes=' + range.start + '-' + (range.start + range.length - 1)
}


function validRange(range: any): boolean {
  const whole = (n: any, min: number) => Number.isSafeInteger(n) && min <= n
  return null != range && 'object' === typeof range && (
    (whole(range.last, 1) && null == range.start && null == range.length) ||
    (whole(range.start, 0) && whole(range.length, 1) && null == range.last &&
      range.start <= Number.MAX_SAFE_INTEGER - range.length + 1))
}


// Every chunk of a response body, as bytes: from its reader where it has one.
async function* bodyChunks(response: any): AsyncGenerator<Uint8Array> {
  const stream = response?.stream ?? (isStream(response?.body) ? response.body : undefined)
  if ('undefined' !== typeof ReadableStream && stream instanceof ReadableStream) {
    const reader = stream.getReader()
    try {
      for (; ;) {
        const { done, value } = await reader.read()
        if (done) {
          return
        }
        yield toBytes(value)
      }
    }
    finally {
      await reader.cancel().catch(() => undefined)
    }
  }
  else if (null != stream) {
    for await (const chunk of stream) {
      yield toBytes(chunk)
    }
  }
  else if (isBlob(response?.body)) {
    yield new Uint8Array(await response.body.arrayBuffer())
  }
  else if (null != response?.body) {
    yield isBytes(response.body) ? toBytes(response.body) : toBytes(String(response.body))
  }
  else if ('function' === typeof response?.text) {
    const text = await response.text()
    if (null != text) {
      yield toBytes(text)
    }
  }
}


// A stream() completes its operation before it is read, so a failure while
// it is read takes the operation's prefix here, as any other call's does.
async function* reported(ctx: any, chunks: AsyncGenerator<Uint8Array>): AsyncGenerator<Uint8Array> {
  try {
    yield* chunks
  }
  catch (err: any) {
    const prefix = 'ProjectNameSDK: ' + (ctx.op?.name || 'unknown operation') + ': '
    if (null != err?.code && 'string' === typeof err.message && !err.message.startsWith(prefix)) {
      err.message = prefix + err.message
    }
    throw err
  }
}


// A resume's own transfer fields, out of reach of a caller's options.
const RESUMING = Symbol('resuming')

// What the resume plugin's loop needs of this module.
const RESUME_ENV = { bodyChunks, cancelBody, offeredDigest, headerValue }


// An upload whose body went from memory counts its bytes as sent once the
// answer arrives, before anything records the count.
function sent(transfer: Record<string, any>): void {
  if (0 === transfer.attempt) {
    transfer.attempt = 1
    transfer.count = transfer.total ?? 0
  }
}


function concat(chunks: Uint8Array[], size: number): Uint8Array {
  const out = new Uint8Array(size)
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return out
}


// Moves an entity's bytes through its binary handle: ranges, conditional
// requests, verified downloads into memory or a plugin's sink, uploads from
// any source, progress and cancellation. Each call is one run of the
// entity's own operation.
class BinaryFeature extends BaseFeature {
  version = '0.1.0'
  name = 'binary'
  active = true

  _options: any = {}
  _plugins: Record<string, any> = {}
  _mine: WeakSet<object> = new WeakSet()
  _info: WeakMap<object, Map<string, Record<string, any>>> = new WeakMap()
  _tokens: WeakMap<object, Map<string, SlotToken>> = new WeakMap()
  _open: Map<string, WeakRef<Kept>> = new Map()
  _sessions: BinarySessions = new BinarySessions(this)


  init(ctx: Context, options: FeatureOptions): void {
    this._options = options || {}
    this.active = true === (options as any).active
    this._plugins = {}
    for (const plugin of (FEATURE_PLUGINS as any)[this.name] || []) {
      this._plugins[plugin.name] = plugin
    }
    if (this.active) {
      Object.defineProperty(ctx.client, '_binary', {
        value: this, enumerable: false, writable: true, configurable: true,
      })
    }
  }


  // What an active plugin adds to the client's `binary`.
  source(kind: string): any {
    if ('abort' === kind) {
      return this._plugins.indirect?.abort
    }
    const plugin = 'stream' === kind ? this._plugins.stream :
      'path' === kind ? this._plugins.fs :
        'link' === kind ? this._plugins.indirect : undefined
    return plugin?.source
  }


  // How an upload session at a link is spoken, where this SDK has its dialect.
  _spoken(dialect: any): any {
    return this._plugins[sessionPlugin(dialect) ?? '']?.link
  }


  token(entity: object, slot: string): Record<string, any> | undefined {
    const { kept, own } = this._tokens.get(entity)?.get(slot) ?? {}
    return null == kept?.token ? undefined : JSON.parse(JSON.stringify({ ...kept.token, ...own }))
  }


  // The slot's last kept partial, a convenience: the call that kept it also
  // has it on its error.
  _keepToken(entity: object, slot: string, token: Record<string, any>,
    kept: Kept = {}, own: Record<string, any> = {}): void {
    kept.token = token
    const slots = this._tokens.get(entity) ?? new Map()
    slots.set(slot, { kept, own })
    this._tokens.set(entity, slots)
  }


  // An upload session's token, which its URL alone finds again. One that is
  // `begun`, so of bytes that this call has not sent, gives way to any that is
  // there, which may hold their digest. A holder that no slot has any more is let
  // go as the next session opens.
  _keepSession(entity: object, slot: string, token: Record<string, any>, begun = false): void {
    let kept = this._open.get(token.url)?.deref()
    if (null == kept) {
      for (const [url, held] of this._open) {
        if (null == held.deref()) {
          this._open.delete(url)
        }
      }
      kept = {}
      this._open.set(token.url, new WeakRef(kept))
    }
    const { entity: name, match, completes } = token
    this._keepToken(entity, slot, begun && null != kept.token ? kept.token : token, kept,
      { entity: name, slot, match, completes })
  }


  _dropSession(url: string): void {
    const kept = this._open.get(url)?.deref()
    if (null != kept) {
      kept.token = undefined
    }
    this._open.delete(url)
  }


  // A call forgets the slot's token only when it is that call's own partial.
  _dropToken(entity: object, slot: string, part: string): void {
    const slots = this._tokens.get(entity)
    if (null != slots && slots.get(slot)?.kept.token?.part === part) {
      slots.delete(slot)
    }
  }


  // An upload session entity's driver: send(), token() and resume().
  session(entity: any, def: any): any {
    return this._sessions.driver(entity, def)
  }


  info(entity: object, slot: string): Record<string, any> | undefined {
    const info = this._info.get(entity)?.get(slot)
    return null == info ? undefined : JSON.parse(JSON.stringify(info))
  }


  // A plain operation that moves bytes is held to the switches too; a
  // transfer of this feature's also gets its headers. By a link, those of the
  // file are the leg's, and this request is only the one that asks for it.
  PreRequest(this: any, ctx: any): void {
    const transfer = ctx.transfer
    const way = this._moves(ctx)
    if (null != way && false === this._options[way]) {
      ctx.out.request = this._denied(ctx, way)
      return
    }

    if (null == transfer || !this._mine.has(transfer) || null == ctx.spec) {
      return
    }

    const headers = ctx.spec.headers = ctx.spec.headers || {}
    const set = (name: string, value: any) => {
      for (const key of Object.keys(headers)) {
        if (name === key.toLowerCase()) {
          delete headers[key]
        }
      }
      headers[name] = String(value)
    }

    for (const [name, value] of Object.entries(transfer.session?.headers || {})) {
      set(name, value)
    }

    if ('link' === transfer.via) {
      transfer.before(ctx)
    }
    else if ('read' === transfer.direction) {
      for (const [name, value] of Object.entries(this._fileHeaders(transfer))) {
        set(name, value)
      }
    }
    else if (null != transfer.reprDigest) {
      set('repr-digest', transfer.reprDigest)
    }

    if (null != transfer.ifMatch) {
      set('if-match', transfer.ifMatch)
    }
    if (null != transfer.ifNoneMatch) {
      set('if-none-match', transfer.ifNoneMatch)
    }
  }


  // What a request for a file asks of it: a part, unchanged, uncoded.
  _fileHeaders(transfer: Record<string, any>): Record<string, string> {
    return {
      ...(null == transfer.range ? {} : { range: rangeHeader(transfer.range) }),
      ...(false === this._options.identity ? {} : { 'accept-encoding': 'identity' }),
      ...(null == transfer.ifRange ? {} : { 'if-range': transfer.ifRange }),
    }
  }


  PreDone(this: any, ctx: any): void {
    const transfer = ctx.transfer
    sessionAnswer(transfer, ctx.result?.headers)
    this._sessions.done(ctx)
    if (null == transfer || !this._mine.has(transfer) || 'write' !== transfer.direction ||
      'link' === transfer.via) {
      return
    }
    sent(transfer)
    this._stored(transfer, ctx.result)
  }


  // What an upload's answer says of the stored version.
  _stored(transfer: Record<string, any>, answer: any): void {
    const info: Record<string, any> = { status: answer?.status, size: transfer.count }
    const etag = headerValue(answer?.headers, 'etag')
    if ('' !== etag) {
      info.etag = etag
    }
    transfer.status = info.status
    transfer.info = info
  }


  async bytes(call: any, opts?: any, ctrl?: any): Promise<Uint8Array> {
    const transfer = await this._read(call, opts, ctrl, (_ctx: Context, into: any) => {
      const chunks: Uint8Array[] = []
      return {
        write: (chunk: Uint8Array) => { chunks.push(chunk) },
        commit: () => { into.bytes = concat(chunks, into.count) },
        abort: () => { chunks.length = 0 },
      }
    }, 'memory')
    return transfer.bytes ?? new Uint8Array(0)
  }


  // Where a slot's bytes move, as its link states it; none of them moves.
  async link(call: any, opts?: any, ctrl?: any): Promise<any> {
    this._allowed(call)
    const transfer = this._transfer(call, opts, ctrl)
    await this._plugins.indirect.show(this, call, opts, ctrl, transfer)
    return transfer.stated
  }


  async stream(call: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'stream', 'stream()')
    const transfer = await this._read(call, opts, ctrl, undefined, 'defer')
    this._record(call, transfer)
    return plugin.readable(transfer.chunks, transfer)
  }


  async pipe(call: any, sink: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'stream', 'pipe()')
    const target = plugin.sink(call.entity._entctx, sink)
    try {
      await this._read(call, opts, ctrl, () => target, 'sink')
    }
    finally {
      target.release?.()
    }
    return call.entity
  }


  async save(call: any, path: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'fs', 'save()')
    this._allowed(call)
    const resume = this._resumeFrom(call, opts)
    const file = await plugin.target(call.entity._entctx, path, opts)
    const kept = null == resume ? undefined :
      await plugin.resumePart(call.entity._entctx, file, resume.token)
    try {
      await this._read(call, resume?.opts ?? opts, ctrl,
        (ctx: Context) => plugin.sink(ctx, file, opts, kept), 'sink')
    }
    finally {
      await kept?.close().catch(() => undefined)
    }
    return call.entity
  }


  // A save asked to continue a kept partial: its token checked against this
  // call, and the request it makes, from the offset, only if unchanged.
  _resumeFrom(call: any, opts: any): { opts: any, token: any } | undefined {
    if (null == opts?.resume) {
      return undefined
    }
    const plugin = this._plugin(call, 'resume', 'save() with a resume token')
    const token = plugin.check(call.entity._entctx, opts.resume, {
      entity: call.entity.name, match: call.entity.match(), slot: call.slot, url: call.entity._url,
    })
    return {
      token,
      opts: {
        ...opts,
        range: { start: token.offset, length: token.size - token.offset },
        acceptWhole: true,
        [RESUMING]: { ifRange: token.etag, resumeFrom: token },
      },
    }
  }


  async saveInto(call: any, dir: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'fs', 'saveInto()')
    this._allowed(call)
    if (null != opts?.resume) {
      throw call.entity._entctx.error('binary_resume_invalid', 'saveInto() takes no resume ' +
        'token: resume with save() and the path the partial belongs to.')
    }
    const into = await plugin.directory(call.entity._entctx, dir)
    await this._read(call, opts, ctrl, async (ctx: Context, transfer: any) => {
      const given = transfer.info.name
      const name = given ?? safeName(opts?.name)
      if (null == name) {
        throw ctx.error('binary_path_refused', 'The server gave no usable file name, and ' +
          'saveInto() was given none in its name option.')
      }
      // overwrite is the caller's say over the caller's own name only.
      const own = null == given ? opts : { ...opts, overwrite: false }
      let file: string
      try {
        file = await plugin.target(ctx, plugin.inside(ctx, into, name), own)
      }
      catch (err: any) {
        throw null != given && 'binary_exists' === err?.code ?
          ctx.error('binary_exists', 'The server named the file "' + name + '", and a file of ' +
            'that name exists: a name the server gives never replaces a file.') : err
      }
      return plugin.sink(ctx, file, own)
    }, 'sink')
    return call.entity
  }


  async put(call: any, source: any, opts?: any, ctrl?: any): Promise<any> {
    this._allowed(call)
    const transfer = this._transfer(call, opts, ctrl)
    if (null != call.filed) {
      await this._plugins.indirect.write(this, call, source, opts, ctrl, transfer)
      this._finish(call, transfer)
      return call.entity
    }
    transfer.total = isSource(source) ? (source as any).size :
      isBytes(source) ? toBytes(source).byteLength : undefined

    if (null != opts?.digest) {
      transfer.reprDigest = await this._uploadDigest(call, source, opts.digest)
    }

    await call.entity[call.op]({ ...call.select, [RAW_BODY]: source },
      { ...(ctrl || {}), transfer })

    sent(transfer)
    this._finish(call, transfer)
    return call.entity
  }


  _moves(ctx: any): 'read' | 'write' | undefined {
    const point = ctx.point
    if ('raw' === point?.response?.kind && true === point.response.binary &&
      null != ctx.transfer) {
      return 'read'
    }
    const body = point?.body
    if (('raw' === body?.kind && true === body.binary) ||
      0 < Object.keys(ctx.sources || {}).length) {
      return 'write'
    }
    return undefined
  }


  _denied(ctx: any, way: string): Error {
    return ctx.error('binary_denied', 'This SDK\'s binary feature is set not to ' +
      ('read' === way ? 'download' : 'upload') + ' bytes (option ' + way + ': false).')
  }


  _allowed(call: any): void {
    if (false === this._options[call.direction]) {
      throw this._denied(call.entity._entctx, call.direction)
    }
  }


  _plugin(call: any, name: string, what: string): any {
    const plugin = this._plugins[name]
    if (null == plugin) {
      throw call.entity._entctx.error('binary_feature_inactive', what + ' needs the binary ' +
        'feature\'s ' + name + ' plugin, which this SDK does not have active.')
    }
    return plugin
  }


  _transfer(call: any, opts: any, ctrl: any): Record<string, any> {
    const transfer: Record<string, any> = {
      slot: call.slot,
      direction: call.direction,
      count: 0,
      attempt: 0,
    }
    for (const key of ['ifMatch', 'ifNoneMatch']) {
      if ('string' === typeof opts?.[key]) {
        transfer[key] = opts[key]
      }
    }
    if ('read' === call.direction) {
      transfer.ready = (ctx: Context, method: string, ask: () => Promise<any>) =>
        this._ready(ctx, transfer, method, ask)
    }
    let last = 0
    const progress = ctrl?.progress
    transfer.tick = (final?: boolean) => {
      const now = Date.now()
      if ('function' === typeof progress && (true === final || PROGRESS_INTERVAL <= now - last)) {
        last = now
        // A report to the caller never changes the transfer it reports on.
        try {
          const answer = progress({
            slot: transfer.slot, direction: transfer.direction, count: transfer.count,
            total: transfer.total, attempt: transfer.attempt,
            ...(null == transfer.part ? {} : { part: transfer.part }),
            restarted: null != transfer.restarted ? transfer.restarted : 1 < transfer.attempt,
          })
          if ('function' === typeof answer?.then) {
            answer.then(undefined, () => undefined)
          }
        }
        catch (_e) { }
      }
    }
    this._mine.add(transfer)
    return transfer
  }


  // The API answers for a file that is still to be made with status 202 and a time
  // to wait. A GET is then sent again, after `idle` at the latest, and in one call
  // fewer times than `attempts`.
  async _ready(ctx: any, transfer: Record<string, any>, method: any,
    ask: () => Promise<any>): Promise<any> {
    const attempts = numericOption(this._options.attempts, ATTEMPTS, 1)
    for (; ;) {
      const response = await ask()
      const wait = 202 !== response?.status || 'GET' !== String(method).toUpperCase() ? null :
        retryAfterMs(headerValue(response.headers, 'retry-after'), Date.now())
      const waits = 1 + (transfer.waits || 0)
      if (null == wait || attempts <= waits) {
        return response
      }
      transfer.waits = waits
      await cancelBody(response)
      await this._pause(ctx, wait, ctx.ctrl?.signal)
    }
  }


  // Waits as long as an answer asks, after `idle` at the latest.
  async _pause(ctx: any, wait: number, signal: any): Promise<void> {
    const { idle } = transferLimits(ctx)
    let timer: any
    await this._untilAbort(new Promise((resolve) => {
      timer = setTimeout(resolve, Math.min(wait, 0 < idle ? idle : MAX_TIMER, MAX_TIMER))
    }), signal, () => clearTimeout(timer))
  }


  async _read(call: any, opts: any, ctrl: any, sink: SinkMaker | undefined,
    mode: 'memory' | 'sink' | 'defer'): Promise<Record<string, any>> {
    this._allowed(call)
    if (null != opts?.range && !validRange(opts.range)) {
      throw call.entity._entctx.error('binary_range_invalid', 'A range is { start, length } ' +
        'or { last }, in whole bytes, with length and last at least 1.')
    }
    const transfer = this._transfer(call, opts, ctrl)
    if (null != opts?.range) {
      transfer.range = { ...opts.range }
    }
    Object.assign(transfer, opts?.[RESUMING])
    transfer.acceptWhole = true === opts?.acceptWhole
    transfer.keepPartial = true === opts?.keepPartial
    if ('defer' === mode) {
      transfer.streamed = true
    }
    transfer.receive = (ctx: Context, response: any) =>
      this._receive(ctx, response, transfer, sink, mode)

    if (null != call.filed) {
      await this._plugins.indirect.read(this, call, opts, ctrl, transfer)
    }
    else {
      await call.entity[call.op](call.select, { ...(ctrl || {}), transfer })
    }

    if ('defer' !== mode) {
      this._finish(call, transfer)
    }
    return transfer
  }


  _finish(call: any, transfer: Record<string, any>): void {
    this._record(call, transfer)
    transfer.tick(true)
  }


  // The slot's last completed transfer, a convenience as the token is.
  _record(call: any, transfer: Record<string, any>): void {
    if (null != transfer.info) {
      const slots = this._info.get(call.entity) ?? new Map()
      slots.set(call.slot, transfer.info)
      this._info.set(call.entity, slots)
    }
  }


  async _receive(ctx: Context, response: any, transfer: Record<string, any>,
    sink: SinkMaker | undefined, mode: string): Promise<void> {
    let expect: Expect
    try {
      expect = this._expect(ctx, response, transfer, mode)
    }
    catch (err) {
      await cancelBody(response)
      throw err
    }

    const chunks = this._verified(ctx, response, transfer, expect)
    if ('defer' === mode || null == sink) {
      transfer.chunks = reported(ctx, chunks)
      transfer.release = () => cancelBody(response)
      return
    }

    let out: Sink
    try {
      out = await sink(ctx, transfer)
    }
    catch (err) {
      await cancelBody(response)
      throw err
    }

    // A sink that can be kept is resumed through, where the plugin is.
    const resume = this._plugins.resume
    if (null != resume && 'function' === typeof (out as any).keep) {
      await chunks.return(undefined)
      return resume.receive(this, RESUME_ENV, ctx, response, transfer, expect, out)
    }
    try {
      for await (const chunk of chunks) {
        await out.write(chunk)
      }
      await out.commit()
    }
    catch (err) {
      await out.abort()
      await chunks.return(undefined)
      throw err
    }
  }


  // The checks an answer must pass before a byte of it is taken, and what
  // its body must then add up to.
  _expect(ctx: any, response: any, transfer: Record<string, any>, mode: string): Expect {
    const headers = response?.headers
    const status = Number(response?.status)
    const info: Record<string, any> = { status }
    transfer.status = status
    transfer.info = info

    // Only a 200, or a 206 to a range, carries the file; any other answer is
    // its status's error, before a sink exists.
    if (200 !== status && 206 !== status) {
      throw ctx.error('request_status', 'request: ' + status + ': ' + (response?.statusText ?? ''))
    }

    const type = answeredFile(ctx, headers, false !== this._options.identity, transfer.media)
    const encoded = '' !== contentCoding(headers)
    info.type = type

    const etag = headerValue(headers, 'etag')
    if ('' !== etag) {
      info.etag = etag
    }
    const name = dispositionName(headerValue(headers, 'content-disposition'))
    if (null != name) {
      info.name = name
    }

    const stated = encoded ? undefined : headerInteger(headers, 'content-length')
    if (null === stated) {
      throw ctx.error('binary_too_large', 'response: body declares a length that does not fit ' +
        'a safe integer')
    }
    const declared = stated
    let length = declared

    if (206 === status) {
      const answered = contentRange(headerValue(headers, 'content-range'))
      const range = transfer.range
      if (!rangeAnswered(range, answered)) {
        throw null != transfer.resumeFrom ? ctx.error('binary_resume_invalid', 'The resume ' +
          'token does not fit this download: the server answered a range other than the rest ' +
          'of the file.') : ctx.error('binary_truncated', null == range ?
          'The server answered part of a file where the whole was asked for.' :
          'The server answered a range other than the one asked for (' +
          rangeHeader(range).replace('bytes=', '') + ').')
      }
      const { first, last: lastbyte, total } = answered!
      length = lastbyte - first + 1
      info.range = { start: first, end: lastbyte, ...(null == total ? {} : { total }) }
      if (null != total) {
        info.size = total
      }
    }
    else if (null != transfer.range && !transfer.acceptWhole) {
      throw ctx.error('binary_range_ignored', 'The server answered the whole file where a ' +
        'range was asked for; pass acceptWhole: true to take it.')
    }
    else if (null != declared) {
      info.size = declared
    }

    transfer.total = length

    const memory = 'memory' === mode
    const max = numericOption(option(ctx, OPTION['limit.buffer']), MAX_BUFFER)
    if (memory && null != length && length > max) {
      throw ctx.error('binary_too_large', 'response: body of ' + length +
        ' bytes exceeds ' + OPTION['limit.buffer'].path + ' (' + max + ' bytes)')
    }

    // Of the whole file: what its link states, and a Repr-Digest.
    const whole = 200 === status
    const named = (whole ? transfer.digest : undefined) ??
      offeredDigest(headerValue(headers, 'content-digest')) ??
      (whole ? offeredDigest(headerValue(headers, 'repr-digest')) : undefined)
    // Both digest fields cover the coded bytes (RFC 9530), and a coded answer
    // reaches the SDK decoded: neither can be compared.
    const digest = encoded ? undefined : named
    if (true === digest?.invalid) {
      throw ctx.error('binary_digest_mismatch', 'The server\'s ' + digest.algorithm +
        ' digest is not a base64 value.')
    }
    // A resume's partial answer: the plugin asks for a digest of the whole file.
    const resuming = 206 === status && null != transfer.resumeFrom
    if (null == digest && true === this._options.requireDigest && !resuming) {
      throw ctx.error('binary_digest_required', encoded ? 'The server answered a coded file, ' +
        'whose digest cannot be verified, and this SDK requires one (option ' +
        featurePath('binary', 'requireDigest') + ').' :
        'The server offered no SHA-256 or SHA-512 digest, and this SDK requires one ' +
        '(option ' + featurePath('binary', 'requireDigest') + ').')
    }
    if (encoded && null != named && true !== named.invalid) {
      info.digest = { algorithm: named.algorithm, verified: false, reason: 'coded' }
    }
    if (null != digest) {
      if (null == this._plugins.digest && true === this._options.requireDigest) {
        throw ctx.error('binary_feature_inactive', 'A digest cannot be verified without the ' +
          'binary feature\'s digest plugin, which this SDK does not have active.')
      }
      info.digest = { algorithm: digest.algorithm, verified: false }
    }

    return {
      length,
      cap: memory ? max : null == length ? numericOption(this._options.maxBytes, MAX_BYTES) : undefined,
      capName: memory ? OPTION['limit.buffer'].path : featurePath('binary', 'maxBytes'),
      digest: null == this._plugins.digest ? undefined : digest,
      coded: encoded,
    }
  }


  // The body's chunks, counted and hashed as they pass; the last read fails
  // when the count or the digest is not what the answer declared.
  async *_verified(ctx: any, response: any, transfer: Record<string, any>,
    expect: Expect): AsyncGenerator<Uint8Array> {
    const hasher = null == expect.digest ? undefined :
      this._plugins.digest.hasher(expect.digest.algorithm)
    transfer.attempt += 1
    transfer.count = 0

    const body = bodyChunks(response)
    let ended = false
    try {
      for (; ;) {
        let next: IteratorResult<Uint8Array>
        try {
          next = await body.next()
        }
        catch (err) {
          ended = true
          throw bodyFailure(ctx, err, transfer.count, expect.length)
        }
        if (next.done) {
          ended = true
          break
        }
        const chunk = next.value
        transfer.count += chunk.byteLength
        const more = lengthFailure(ctx, transfer.count, expect.length, false)
        if (null != more) {
          throw more
        }
        if (null != expect.cap && expect.cap < transfer.count) {
          throw ctx.error('binary_too_large', 'response: body is longer than ' +
            expect.capName + ' (' + expect.cap + ' bytes)')
        }
        hasher?.update(chunk)
        transfer.tick()
        yield chunk
      }
    }
    finally {
      if (!ended) {
        await body.return(undefined).catch(() => undefined)
      }
    }

    const short = lengthFailure(ctx, transfer.count, expect.length, true)
    if (null != short) {
      throw short
    }

    if (null != hasher) {
      if (hasher.digest() !== expect.digest!.value) {
        throw ctx.error('binary_digest_mismatch', 'The file does not match its ' +
          expect.digest!.algorithm + ' digest.')
      }
      transfer.info.digest.verified = true
    }
  }


  async _uploadDigest(call: any, source: any, algorithm: any): Promise<string> {
    const plugin = this._plugin(call, 'digest', 'put() with a digest')
    const ctx = call.entity._entctx
    if (!DIGESTS.includes(algorithm)) {
      throw ctx.error('binary_source_refused', 'A digest is sha-256 or sha-512.')
    }
    const src = source instanceof BinarySourceBase ? source :
      isBlob(source) || isBytes(source) || 'string' === typeof source ?
        call.entity._client.binary.bytes(source) : undefined
    if (null == src || !src.replayable) {
      throw ctx.error('binary_source_refused', 'A digest is sent only for a source that can ' +
        'be read twice: bytes, a Blob or a file.')
    }
    const hasher = plugin.hasher(algorithm)
    for await (const chunk of src.open(ctx)) {
      hasher.update(chunk)
    }
    return algorithm + '=:' + hasher.digest() + ':'
  }
}


export {
  BinaryFeature,
  dispositionName,
  offeredDigest,
  safeName,
}
