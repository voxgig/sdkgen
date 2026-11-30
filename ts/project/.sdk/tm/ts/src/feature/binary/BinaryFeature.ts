import type { Context, FeatureOptions } from '../../types'

import { BaseFeature } from '../base/BaseFeature'
import { FEATURE_PLUGINS } from '../../Config'
import {
  BinarySourceBase, cutUtf8, isBlob, isBytes, isSource, toBytes,
} from '../../utility/BinaryUtility'
import { RAW_BODY, headerInteger, headerValue, isStream } from '../../utility/MediaUtility'
import {
  bodyFailure, contentRange, numericOption, rangeAnswered,
} from '../../utility/TransferUtility'
import { BinarySessions, sessionAnswer } from './BinarySession'


const PROGRESS_INTERVAL = 100

const DIGESTS = ['sha-512', 'sha-256']

const DIGEST_VALUE = /^:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):$/

const MAX_BUFFER = 16777216

const MAX_BYTES = 1073741824


type Sink = {
  write: (chunk: Uint8Array) => any
  commit: () => any
  abort: () => any
}

type SinkMaker = (ctx: Context, transfer: Record<string, any>) => Sink | Promise<Sink>

// What a body must add up to: its declared length, else a bound named by
// the option that sets it.
type Expect = {
  length?: number
  cap?: number
  capName?: string
  digest?: { algorithm: string, value: string }
}


// Controls (C0, C1), line and paragraph separators, bidirectional controls,
// and the characters a file system reserves.
const UNSAFE_NAME =
  /[\u0000-\u001f\u007f-\u009f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069:*?"<>|]/g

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


// RFC 6266: an extended `filename*` wins over a plain `filename`.
function dispositionName(header: string): string | undefined {
  const ext = /filename\*\s*=\s*utf-8'[^']*'([^;]*)/i.exec(header)
  if (null != ext) {
    try {
      return safeName(decodeURIComponent(ext[1].trim()))
    }
    catch (_e) { }
  }
  const plain = /filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))/i.exec(header)
  return null == plain ? undefined :
    safeName(null != plain[1] ? plain[1].replace(/\\(.)/g, '$1') : plain[2].trim())
}


// Digest fields: the strongest SHA-2 digest offered, if any.
// An offered SHA-2 value that is not `:<base64>:` fails closed: it is
// answered as invalid, never as no digest. The last of a repeated key counts.
function offeredDigest(header: string):
  { algorithm: string, value: string, invalid?: boolean } | undefined {
  const found: Record<string, string> = {}
  for (const item of header.split(',')) {
    const m = /^\s*([a-z0-9-]+)\s*=\s*(.*?)\s*$/i.exec(item)
    if (null != m) {
      found[m[1].toLowerCase()] = m[2]
    }
  }
  const offered = DIGESTS.filter((alg) => null != found[alg])
  const bad = offered.find((alg) => !DIGEST_VALUE.test(found[alg]))
  if (null != bad) {
    return { algorithm: bad, value: '', invalid: true }
  }
  const algorithm = offered[0]
  return null == algorithm ? undefined : { algorithm, value: found[algorithm].slice(1, -1) }
}


function essence(type: any): string {
  return String(null == type ? '' : type).split(';')[0].trim().toLowerCase()
}


// A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
function declaredType(point: any, answered: string): boolean {
  const res = point?.response
  const declared = [res?.media, ...(Array.isArray(res?.alternatives) ?
    res.alternatives.map((alt: any) => alt?.media) : [])].map(essence).filter((m) => '' !== m)
  return '' !== answered && declared.some((media) => media === answered || '*/*' === media ||
    (media.endsWith('/*') && answered.startsWith(media.slice(0, -1))))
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


async function cancelBody(response: any): Promise<void> {
  try {
    await (response?.stream ?? response?.body)?.cancel?.()
  }
  catch (_e) { }
}


// A resume's own transfer fields, out of reach of a caller's options.
const RESUMING = Symbol('resuming')

// What the resume plugin's loop needs of this module.
const RESUME_ENV = { bodyChunks, cancelBody, offeredDigest, headerValue }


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
  _info: WeakMap<object, Record<string, any>> = new WeakMap()
  _tokens: WeakMap<object, Record<string, any>> = new WeakMap()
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


  // A source constructor of an active plugin, for the client's `binary`.
  source(kind: string): any {
    const plugin = 'stream' === kind ? this._plugins.stream :
      'path' === kind ? this._plugins.fs : undefined
    return plugin?.source
  }


  token(entity: object, slot: string): Record<string, any> | undefined {
    const token = this._tokens.get(entity)?.[slot]
    return null == token ? undefined : JSON.parse(JSON.stringify(token))
  }


  _keepToken(entity: object, slot: string, token: Record<string, any> | undefined): void {
    const slots = this._tokens.get(entity) || {}
    slots[slot] = token
    this._tokens.set(entity, slots)
  }


  // An upload session entity's driver: send(), token() and resume().
  session(entity: any, def: any): any {
    return this._sessions.driver(entity, def)
  }


  info(entity: object, slot: string): Record<string, any> | undefined {
    const info = this._info.get(entity)?.[slot]
    return null == info ? undefined : JSON.parse(JSON.stringify(info))
  }


  // A plain operation that moves bytes is held to the switches too; a
  // transfer of this feature's also gets its headers.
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

    if ('read' === transfer.direction) {
      if (null != transfer.range) {
        set('range', rangeHeader(transfer.range))
      }
      if (false !== this._options.identity) {
        set('accept-encoding', 'identity')
      }
      if (null != transfer.ifRange) {
        set('if-range', transfer.ifRange)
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


  // What an upload's answer says of the stored version.
  PreDone(this: any, ctx: any): void {
    const transfer = ctx.transfer
    sessionAnswer(transfer, ctx.result?.headers)
    this._sessions.done(ctx)
    if (null == transfer || !this._mine.has(transfer) || 'write' !== transfer.direction) {
      return
    }
    const headers = ctx.result?.headers
    const info: Record<string, any> = { status: ctx.result?.status, size: transfer.count }
    const etag = headerValue(headers, 'etag')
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


  async stream(call: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'stream', 'stream()')
    const transfer = await this._read(call, opts, ctrl, undefined, 'defer')
    this._record(call, transfer)
    return plugin.readable(transfer.chunks, transfer)
  }


  async pipe(call: any, sink: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'stream', 'pipe()')
    const target = plugin.sink(call.entity._entctx, sink)
    await this._read(call, opts, ctrl, () => target, 'sink')
    return call.entity
  }


  async save(call: any, path: any, opts?: any, ctrl?: any): Promise<any> {
    const plugin = this._plugin(call, 'fs', 'save()')
    this._allowed(call)
    const resume = this._resumeFrom(call, opts)
    const file = await plugin.target(call.entity._entctx, path, opts)
    if (null != resume) {
      const kept = await plugin.resumePart(call.entity._entctx, file, resume.token.part)
      if (kept.size !== resume.token.offset) {
        throw call.entity._entctx.error('binary_resume_invalid', 'The resume token does not fit ' +
          'this download: its partial file holds ' + kept.size + ' bytes, not ' +
          resume.token.offset + '.')
      }
    }
    await this._read(call, resume?.opts ?? opts, ctrl,
      (ctx: Context) => plugin.sink(ctx, file, opts, resume?.token), 'sink')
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
      entity: call.entity.name, match: call.entity.match(), slot: call.slot,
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
      const name = transfer.info.name ?? safeName(opts?.name)
      if (null == name) {
        throw ctx.error('binary_path_refused', 'The server gave no usable file name, and ' +
          'saveInto() was given none in its name option.')
      }
      const file = await plugin.target(ctx, plugin.inside(ctx, into, name), opts)
      return plugin.sink(ctx, file, opts)
    }, 'sink')
    return call.entity
  }


  async put(call: any, source: any, opts?: any, ctrl?: any): Promise<any> {
    this._allowed(call)
    const transfer = this._transfer(call, opts, ctrl)
    transfer.total = isSource(source) ? (source as any).size :
      isBytes(source) ? toBytes(source).byteLength : undefined

    if (null != opts?.digest) {
      transfer.reprDigest = await this._uploadDigest(call, source, opts.digest)
    }

    await call.entity[call.op]({ ...call.select, [RAW_BODY]: source },
      { ...(ctrl || {}), transfer })

    if (0 === transfer.attempt) {
      transfer.attempt = 1
      transfer.count = transfer.total ?? 0
    }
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
    let last = 0
    const progress = ctrl?.progress
    transfer.tick = (final?: boolean) => {
      const now = Date.now()
      if ('function' === typeof progress && (true === final || PROGRESS_INTERVAL <= now - last)) {
        last = now
        progress({
          slot: transfer.slot, direction: transfer.direction, count: transfer.count,
          total: transfer.total, attempt: transfer.attempt,
          restarted: null != transfer.restarted ? transfer.restarted : 1 < transfer.attempt,
        })
      }
    }
    this._mine.add(transfer)
    return transfer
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
    transfer.receive = (ctx: Context, response: any) =>
      this._receive(ctx, response, transfer, sink, mode)

    await call.entity[call.op](call.select, { ...(ctrl || {}), transfer })

    if ('defer' !== mode) {
      this._finish(call, transfer)
    }
    return transfer
  }


  _finish(call: any, transfer: Record<string, any>): void {
    transfer.tick(true)
    this._record(call, transfer)
  }


  _record(call: any, transfer: Record<string, any>): void {
    if (null != transfer.info) {
      const slots = this._info.get(call.entity) || {}
      slots[call.slot] = transfer.info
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
      transfer.chunks = chunks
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

    const encoding = essence(headerValue(headers, 'content-encoding'))
    const encoded = '' !== encoding && 'identity' !== encoding
    if (encoded && false !== this._options.identity) {
      throw ctx.error('binary_type_unexpected', 'The server answered a file compressed (' +
        'content-encoding ' + encoding + '), which a file transfer never decodes.')
    }

    const type = essence(headerValue(headers, 'content-type'))
    if (!declaredType(ctx.point, type)) {
      throw ctx.error('binary_type_unexpected', 'The server answered ' +
        ('' === type ? 'no media type' : type) + ' where the operation declares ' +
        essence(ctx.point?.response?.media) + '.')
    }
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
        throw ctx.error('binary_truncated', null == range ?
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
    const max = numericOption(ctx.options?.maxBuffer, MAX_BUFFER)
    if (memory && null != length && length > max) {
      throw ctx.error('binary_too_large', 'response: body of ' + length +
        ' bytes exceeds maxBuffer (' + max + ' bytes)')
    }

    const offered = 206 === status ? undefined : headerValue(headers, 'repr-digest')
    const digest = offeredDigest(headerValue(headers, 'content-digest')) ??
      (null == offered ? undefined : offeredDigest(offered))
    if (true === digest?.invalid) {
      throw ctx.error('binary_digest_mismatch', 'The server\'s ' + digest.algorithm +
        ' digest is not a base64 value.')
    }
    if (null == digest && true === this._options.requireDigest) {
      throw ctx.error('binary_digest_required', 'The server offered no SHA-256 or SHA-512 ' +
        'digest, and this SDK requires one (option requireDigest).')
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
      capName: memory ? 'maxBuffer' : 'maxBytes',
      digest: null == this._plugins.digest ? undefined : digest,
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
        if (null != expect.length && expect.length < transfer.count) {
          throw ctx.error('binary_truncated', 'The server sent more than the ' +
            expect.length + ' bytes it declared.')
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

    if (null != expect.length && transfer.count !== expect.length) {
      throw ctx.error('binary_truncated', 'The server sent ' + transfer.count +
        ' of the ' + expect.length + ' bytes it declared.')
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
