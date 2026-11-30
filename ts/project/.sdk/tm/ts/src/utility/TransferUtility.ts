import { isStream } from './MediaUtility'


// A file transfer is bounded by connect and idle time, never by a deadline on
// the whole exchange.
const TRANSFER_CONNECT = 10000
const TRANSFER_IDLE = 30000

const LOOPBACK = ['127.0.0.1', '[::1]', 'localhost']

const IDEMPOTENT = ['GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE', 'TRACE']

const NULL_BODY_STATUS = [101, 103, 204, 205, 304]

const TIMED: WeakSet<object> = new WeakSet()


// The transfer record a request carries: the fetch definition's mark, else
// the call's own.
function transferOf(ctx: any, fetchdef?: any): any {
  return fetchdef?.transfer ?? ctx?.transfer ?? ctx?.ctrl?.transfer
}


function binaryOptions(ctx: any): Record<string, any> {
  const options = ctx?.options ?? ctx?.client?.options?.()
  return options?.feature?.binary ?? {}
}


// A numeric option: a whole number within a safe integer, at least `min`;
// anything else, a string included, takes the default and never "no limit".
function numericOption(value: any, fallback: number, min = 0): number {
  return 'number' === typeof value && Number.isSafeInteger(value) && min <= value ? value : fallback
}


// `bytes <first>-<last>/<total or *>`, digits only and within a safe integer,
// first <= last < total; undefined for anything else.
function contentRange(header: any): { first: number, last: number, total?: number } | undefined {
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
// its end, or the file's end; `{ last }` from a known total, ending there.
function rangeAnswered(asked: any, answered: { first: number, last: number, total?: number } |
  undefined): boolean {
  if (null == asked || null == answered) {
    return false
  }
  if (null != asked.last) {
    return null != answered.total && answered.last === answered.total - 1 &&
      answered.last - answered.first + 1 <= asked.last
  }
  const end = asked.start + asked.length - 1
  return answered.first === asked.start &&
    answered.last === (null == answered.total ? end : Math.min(end, answered.total - 1))
}


// A failure while a body was read, as the SDK's own: one it already coded
// stands; anything else is a truncated transfer, the cause kept unseen.
function bodyFailure(ctx: any, err: any, count: number, total?: number): any {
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


// Zero switches a limit off.
function transferLimits(ctx: any): { connect: number, idle: number } {
  const opts = binaryOptions(ctx)
  return {
    connect: numericOption(opts.connect, TRANSFER_CONNECT),
    idle: numericOption(opts.idle, TRANSFER_IDLE),
  }
}


function transferHosts(ctx: any): string[] {
  const hosts = binaryOptions(ctx).hosts
  return Array.isArray(hosts) ?
    hosts.filter((host: any) => 'string' === typeof host && '' !== host)
      .map((host: string) => host.trim().toLowerCase()) : []
}


function isUpload(transfer: any, fetchdef: any): boolean {
  return 'write' === transfer?.direction || null != fetchdef?.body
}


// The bytes a transfer moved, for a record of it; never the bytes themselves.
function transferMoved(ctx: any): { slot: string, direction: string, bytes: number } | undefined {
  const transfer = transferOf(ctx)
  if (null == transfer || 'object' !== typeof transfer) {
    return undefined
  }
  let bytes = transfer.count
  if ('number' !== typeof bytes) {
    const body = 'read' === transfer.direction ? transfer.bytes : ctx.spec?.body
    bytes = 'string' === typeof body ? new TextEncoder().encode(body).byteLength :
      body instanceof ArrayBuffer || ArrayBuffer.isView(body) ? body.byteLength :
        'undefined' !== typeof Blob && body instanceof Blob ? body.size : 0
  }
  return { slot: String(transfer.slot ?? ''), direction: String(transfer.direction ?? ''), bytes }
}


// A capability URL on another origin is a secret from the moment it is
// seen: the whole of it, and what its query carries.
function registerCapability(ctx: any, url: URL): void {
  const add = ctx?.utility?.cleanAdd
  if ('function' !== typeof add) {
    return
  }
  add(ctx, url.href)
  add(ctx, url.host + url.pathname + url.search)
  if ('' !== url.search) {
    add(ctx, url.search.slice(1))
    url.searchParams.forEach((value: string) => add(ctx, value))
  }
}


// A Location an answer gives on another origin than the request's names a
// resource there, such as an upload session: a capability from the moment
// the answer arrives.
function registerLocation(ctx: any, requested: any, response: any): void {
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


function loopback(url: URL): boolean {
  return LOOPBACK.includes(url.hostname.toLowerCase())
}


// Why a file transfer may not take a redirect hop, or undefined.
function hopRefusal(ctx: any, transfer: any, fetchdef: any, from: URL, to: URL):
  string | undefined {
  if ('http:' !== to.protocol && 'https:' !== to.protocol) {
    return 'it leaves http and https'
  }
  if ('https:' === from.protocol && 'http:' === to.protocol) {
    return 'it leaves https for http'
  }
  if (from.origin === to.origin) {
    return undefined
  }
  const hosts = transferHosts(ctx)
  const listed = hosts.includes(to.hostname.toLowerCase()) || hosts.includes(to.host.toLowerCase())
  if (isUpload(transfer, fetchdef) && !listed) {
    return 'an upload never follows a redirect to another origin'
  }
  if (0 < hosts.length && !listed) {
    return 'its host is not one the binary feature\'s hosts option names'
  }
  if ('http:' === to.protocol && !listed && !(loopback(from) && loopback(to))) {
    return 'another origin is reached only over https'
  }
  return undefined
}


function redirectRefused(ctx: any, status: number, why: string): Error {
  return ctx.error('binary_redirect_refused', 'The file transfer was answered by a redirect (' +
    status + ') that it does not follow: ' + why + '.')
}


// A method whose request may be sent again with the same effect, or one the
// idempotency feature keyed.
function idempotent(ctx: any, fetchdef: any): boolean {
  const method = String(fetchdef?.method || 'GET').toUpperCase()
  if (IDEMPOTENT.includes(method)) {
    return true
  }
  const name = String(ctx?.options?.feature?.idempotency?.header || 'idempotency-key').toLowerCase()
  return Object.keys(fetchdef?.headers || {}).some((key) => name === key.toLowerCase())
}


// The body for another attempt: a stream only from its reopen, never a stream
// read twice and never one buffered to make it re-sendable.
function resendBody(fetchdef: any): { body?: any, spent: boolean } {
  if (!isStream(fetchdef?.body)) {
    return { body: fetchdef?.body, spent: false }
  }
  if ('function' === typeof fetchdef.reopen) {
    return { body: fetchdef.reopen(), spent: false }
  }
  return { spent: true }
}


function timeoutError(ctx: any, kind: 'connect' | 'idle', ms: number): Error {
  const err: any = ctx.error('timeout', 'File transfer ' + ('connect' === kind ?
    'did not start within its connect timeout' : 'moved no byte within its idle timeout') +
    ' of ' + ms + 'ms')
  err.timeout = { kind, ms }
  return err
}


// Each chunk that passes is a byte moved; a lapse fails the read waiting on it.
function ticking(source: any, moved: () => void, lapse: Promise<never>, stopped: () => any,
  done?: () => void): ReadableStream<Uint8Array> {
  let reader: any
  let iterator: any
  return new ReadableStream({
    async pull(controller) {
      try {
        const stop = stopped()
        if (null != stop) {
          throw stop
        }
        const next = await Promise.race([
          'function' === typeof source.getReader ?
            (reader = reader ?? source.getReader()).read() :
            (iterator = iterator ?? source[Symbol.asyncIterator]()).next(),
          lapse,
        ])
        if (next.done) {
          done?.()
          controller.close()
          return
        }
        moved()
        controller.enqueue('string' === typeof next.value ?
          new TextEncoder().encode(next.value) : next.value)
      }
      catch (err) {
        done?.()
        controller.error(err)
        await (reader ? reader.cancel(err) : iterator?.return?.())?.catch?.(() => undefined)
      }
    },
    async cancel(reason) {
      done?.()
      await (reader ? reader.cancel(reason) : iterator?.return?.())?.catch?.(() => undefined)
    },
  })
}


// Runs one exchange of a file transfer under its connect and idle limits:
// connect until the first byte moves either way (request body sent or
// response headers read), then idle between bytes, the response body
// included. Each expiry aborts the exchange and fails it with `timeout`.
async function timedTransfer(
  ctx: any, fetchdef: any, send: (def: any) => Promise<any>
): Promise<any> {
  const { connect, idle } = transferLimits(ctx)
  if (TIMED.has(fetchdef) || (0 >= connect && 0 >= idle) ||
    'function' !== typeof (globalThis as any).AbortController) {
    return send(fetchdef)
  }

  const controller = new AbortController()
  const caller = fetchdef.signal
  const follow = () => controller.abort(caller.reason)
  if (null != caller) {
    caller.aborted ? follow() : caller.addEventListener('abort', follow, { once: true })
  }

  let timer: any
  let expired: Error | undefined
  let fail: (err: Error) => void = () => undefined
  const lapse = new Promise<never>((_resolve, reject) => { fail = reject })
  lapse.catch(() => undefined)

  const arm = (kind: 'connect' | 'idle') => {
    clearTimeout(timer)
    const ms = 'connect' === kind ? connect : idle
    if (null == expired && 0 < ms) {
      timer = setTimeout(() => {
        expired = timeoutError(ctx, kind, ms)
        controller.abort(expired)
        fail(expired)
      }, ms)
      timer?.unref?.()
    }
  }
  const moved = () => arm('idle')
  const stopped = () => expired
  const settle = () => {
    clearTimeout(timer)
    caller?.removeEventListener?.('abort', follow)
  }

  const def: any = { ...fetchdef, signal: controller.signal }
  if (isStream(def.body)) {
    def.body = ticking(def.body, moved, lapse, stopped)
  }
  if ('function' === typeof fetchdef.reopen) {
    def.reopen = () => ticking(fetchdef.reopen(), moved, lapse, stopped)
  }
  TIMED.add(def)

  arm('connect')
  let res: any
  try {
    res = await Promise.race([send(def), lapse])
  }
  catch (err) {
    settle()
    if (null != expired) {
      return expired
    }
    throw err
  }

  if (null != expired) {
    settle()
    return expired
  }
  if (null == res || res instanceof Error) {
    settle()
    return res
  }
  moved()

  const raw = res.stream ?? res.body
  if (!isStream(raw) || NULL_BODY_STATUS.includes(res.status)) {
    settle()
    return res
  }

  const body = ticking(raw, moved, lapse, stopped, settle)
  if ('undefined' !== typeof Response && res instanceof Response) {
    return new Response(body, { status: res.status, statusText: res.statusText, headers: res.headers })
  }
  return { ...res, body, ...(null == res.stream ? {} : { stream: body }) }
}


type BodyFaults = {
  cut?: { after?: number, times?: number }
  stall?: { after?: number, ms?: number, times?: number }
  corrupt?: { at?: number, times?: number }
}


// Faults inside an answer's body, for a simulated network: the body fails
// after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
// applies to the next `times` answers (default 1) that have a 2xx status and
// a body of bytes or a stream.
function bodyFaults(spec: BodyFaults | undefined, sleep: (ms: number) => any):
  (ctx: any, res: any) => any {
  const left: Record<string, number> = {}
  for (const kind of ['cut', 'stall', 'corrupt']) {
    const fault = (spec as any)?.[kind]
    left[kind] = null == fault ? 0 : null == fault.times ? 1 : Math.max(0, fault.times | 0)
  }

  return (ctx: any, res: any) => {
    const raw = res?.stream ?? res?.body
    const bodied = isStream(raw) || raw instanceof ArrayBuffer || ArrayBuffer.isView(raw)
    if (null == spec || res instanceof Error || !bodied || !(200 <= res.status && res.status < 300)) {
      return res
    }
    const apply: Record<string, any> = {}
    for (const kind of Object.keys(left)) {
      if (0 < left[kind]) {
        left[kind]--
        apply[kind] = (spec as any)[kind]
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


function faultyBody(ctx: any, raw: any, apply: Record<string, any>, sleep: (ms: number) => any):
  ReadableStream<Uint8Array> {
  const cut = null == apply.cut ? undefined : Math.max(0, apply.cut.after | 0)
  const stall = null == apply.stall ? undefined : Math.max(0, apply.stall.after | 0)
  const corrupt = null == apply.corrupt ? undefined : Math.max(0, apply.corrupt.at | 0)
  const marks = [cut, stall].filter((n) => null != n) as number[]
  let stalled = false

  async function* chunks(): AsyncGenerator<Uint8Array> {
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
  async function* faulted(): AsyncGenerator<Uint8Array> {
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
          await sleep(Math.max(0, apply.stall.ms | 0))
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
  return new ReadableStream<Uint8Array>({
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
    },
  })
}


export {
  TRANSFER_CONNECT,
  bodyFailure,
  contentRange,
  numericOption,
  rangeAnswered,
  bodyFaults,
  TRANSFER_IDLE,
  hopRefusal,
  idempotent,
  isUpload,
  redirectRefused,
  registerCapability,
  registerLocation,
  resendBody,
  timedTransfer,
  transferHosts,
  transferLimits,
  transferMoved,
  transferOf,
}
