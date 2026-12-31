import { STATUS_CODES } from 'node:http'
import type { Socket } from 'node:net'
import { Readable, Transform } from 'node:stream'
import { gzipSync } from 'node:zlib'
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify'
import { BufferContent, collect, type Content } from './content/content.js'
import { GeneratedWav } from './content/wav.js'
import type { AppContext } from './context.js'
import { badRequest } from './errors.js'
import { newId } from './store/RecordStore.js'
import type { SecondOrigin } from './second.js'
import type { StorageIntercept } from './storage.js'
import { type DownloadEvent, planDownload } from './transfer.js'

export type Phase = 'request' | 'answer' | 'download' | 'store'

const ORIGINS = ['api', 'second'] as const
export type Origin = (typeof ORIGINS)[number]

interface ParamSpec {
  kind: 'int' | 'string'
  default?: number | string
  min?: number
  max?: number
  oneOf?: (number | string)[]
}

interface FaultSpec {
  phase: (method: string) => Phase
  params: Record<string, ParamSpec>
  // A body fault does nothing to a download that sends no body.
  body?: boolean
  // The one origin where the fault can fire.
  only?: Origin
}

const BYTES: ParamSpec = { kind: 'int', min: 0 }
const HOLD_MS: ParamSpec = { kind: 'int', default: 30_000, min: 0, max: 600_000 }
const fixed = (phase: Phase) => () => phase

export const BADNAMES: Record<string, string> = {
  traversal: '../../../etc/passwd',
  absolute: '/etc/passwd',
  windows: 'CON',
  control: 'line\nbreak\u0000nul\u0007.wav',
  backslash: '..\\..\\windows\\evil.wav',
}

const ERROR_PAGE = '<!doctype html><html><body><h1>Service error</h1></body></html>'

export const FAULTS: Record<string, FaultSpec> = {
  cut: { phase: fixed('download'), body: true, params: { after: { ...BYTES, default: 1024 } } },
  stall: {
    phase: fixed('download'),
    body: true,
    params: { after: { ...BYTES, default: 0 }, ms: HOLD_MS },
  },
  corrupt: { phase: fixed('download'), body: true, params: { at: BYTES } },
  norange: { phase: fixed('download'), params: {} },
  retag: { phase: fixed('download'), params: {} },
  shortlength: {
    phase: fixed('download'),
    body: true,
    params: { by: { kind: 'int', default: 1, min: -1_000_000, max: 1_000_000 } },
  },
  gzip: { phase: fixed('download'), body: true, params: {} },
  badname: {
    phase: fixed('download'),
    params: {
      variant: { kind: 'string', default: 'traversal', oneOf: Object.keys(BADNAMES) },
      name: { kind: 'string' },
    },
  },
  redirect: {
    phase: (method) => (['GET', 'HEAD'].includes(method) ? 'download' : 'request'),
    params: {
      status: { kind: 'int', default: 307, oneOf: [302, 307, 308] },
      to: { kind: 'string', default: 'same', oneOf: ['same', 'second', 'third'] },
    },
  },
  status: {
    phase: fixed('answer'),
    params: {
      status: { kind: 'int', default: 503, min: 400, max: 599 },
      retryAfter: { kind: 'int', min: 0 },
    },
  },
  notready: {
    phase: fixed('answer'),
    params: { retryAfter: { kind: 'int', default: 1, min: 0 } },
  },
  wrongtype: {
    phase: fixed('answer'),
    params: {
      type: { kind: 'string', default: 'text/html' },
      status: { kind: 'int', default: 200, min: 200, max: 599 },
      body: { kind: 'string', default: ERROR_PAGE },
    },
  },
  early: { phase: fixed('request'), params: { status: { kind: 'int', default: 413, min: 400, max: 599 } } },
  stallread: { phase: fixed('request'), params: { ms: HOLD_MS } },
  partlost: { phase: fixed('store'), only: 'second', params: {} },
}

export interface Match {
  method?: string
  path?: string
  origin?: Origin
}

export interface ArmedFault {
  id: string
  fault: string
  match: Match
  count: number
  params: Record<string, number | string>
}

export interface FiredFault {
  id: string
  fault: string
  method: string
  path: string
  origin?: Origin
}

function readParams(name: string, body: Record<string, unknown>) {
  const spec = FAULTS[name]
  const params: Record<string, number | string> = {}
  for (const key of Object.keys(body)) {
    if (!['fault', 'match', 'count'].includes(key) && !(key in spec.params)) {
      throw badRequest(`Fault ${name} takes no parameter ${key}`)
    }
  }
  for (const [key, p] of Object.entries(spec.params)) {
    const value = body[key] ?? p.default
    if (undefined === value) continue
    if ('int' === p.kind && !Number.isSafeInteger(value)) throw badRequest(`${key} must be an integer`)
    if ('string' === p.kind && 'string' !== typeof value) throw badRequest(`${key} must be a string`)
    const n = value as number
    if ((undefined !== p.min && n < p.min) || (undefined !== p.max && n > p.max)) {
      throw badRequest(`${key} is out of range`)
    }
    if (p.oneOf && !p.oneOf.includes(value as any)) {
      throw badRequest(`${key} must be one of ${p.oneOf.join(', ')}`)
    }
    params[key] = value as number | string
  }
  return params
}

function readMatch(value: unknown): Match {
  if (undefined === value) return {}
  if (null == value || 'object' !== typeof value) throw badRequest('match must be an object')
  const { method, path, origin, ...rest } = value as Record<string, unknown>
  if (0 < Object.keys(rest).length) throw badRequest('match takes only method, path, and origin')
  if (undefined !== method && 'string' !== typeof method) throw badRequest('match.method must be a string')
  if (undefined !== path && ('string' !== typeof path || !path.startsWith('/'))) {
    throw badRequest('match.path must start with /')
  }
  if (undefined !== origin && !ORIGINS.includes(origin as Origin)) {
    throw badRequest(`match.origin must be one of ${ORIGINS.join(', ')}`)
  }
  return {
    ...(undefined === method ? {} : { method: method.toUpperCase() }),
    ...(undefined === path ? {} : { path }),
    ...(undefined === origin ? {} : { origin: origin as Origin }),
  }
}

function matches(match: Match, origin: Origin, method: string, path: string): boolean {
  if ((match.origin ?? 'api') !== origin) return false
  if (match.method && match.method !== method) return false
  if (!match.path) return true
  return match.path.endsWith('*') ? path.startsWith(match.path.slice(0, -1)) : match.path === path
}

function rawHead(status: number, headers: Record<string, string>): string {
  const lines = Object.entries(headers)
    .filter(([name]) => 'connection' !== name)
    .map(([name, value]) => `${name}: ${value}`)
  return [`HTTP/1.1 ${status} ${STATUS_CODES[status] ?? ''}`, ...lines, 'connection: close', '', ''].join(
    '\r\n',
  )
}

async function take(stream: Readable, n: number): Promise<Buffer> {
  const chunks: Buffer[] = []
  let have = 0
  for await (const chunk of stream) {
    chunks.push(chunk as Buffer)
    have += (chunk as Buffer).length
    if (have >= n) break
  }
  stream.destroy()
  return Buffer.concat(chunks).subarray(0, n)
}

function flipAt(at: number): Transform {
  let seen = 0
  return new Transform({
    transform(chunk: Buffer, _enc, done) {
      if (at >= seen && at < seen + chunk.length) {
        chunk = Buffer.from(chunk)
        chunk[at - seen] ^= 0xff
      }
      seen += chunk.length
      done(null, chunk)
    },
  })
}

function altered(content: Content): Content {
  if (content instanceof GeneratedWav) return new GeneratedWav(content.seed + 7919, content.size)
  const bytes = Buffer.from((content as BufferContent).bytes)
  if (0 < bytes.length) bytes[bytes.length - 1] ^= 0xff
  else return new BufferContent(Buffer.from('retagged'), content.type)
  return new BufferContent(bytes, content.type)
}

function dispositionOf(name: string): string {
  const ascii = name.replace(/[\x00-\x1f\x7f]/g, '_').replace(/[\\"]/g, '\\$&').replace(/[^\x20-\x7e]/g, '_')
  return `attachment; filename="${ascii}"; filename*=UTF-8''${encodeURIComponent(name)}`
}

export class FaultStore {
  private armed: ArmedFault[] = []
  readonly fired: FiredFault[] = []
  private held = new Set<Socket>()

  constructor(
    private readonly ctx: AppContext,
    private readonly others: Record<string, SecondOrigin> = {},
  ) {}

  arm(body: unknown): ArmedFault {
    if (null == body || 'object' !== typeof body) throw badRequest('Expected a JSON object')
    const input = body as Record<string, unknown>
    const name = input.fault
    if ('string' !== typeof name || !(name in FAULTS)) {
      throw badRequest(`fault must be one of ${Object.keys(FAULTS).join(', ')}`)
    }
    const count = input.count ?? 1
    if (!Number.isSafeInteger(count) || (count as number) < 1) throw badRequest('count must be a positive integer')
    const params = readParams(name, input)
    if ('shortlength' === name && 0 === params.by) throw badRequest('by must not be zero')
    const match = readMatch(input.match)
    const { only } = FAULTS[name]
    if (only && only !== match.origin) throw badRequest(`Fault ${name} needs match.origin ${only}`)
    for (const origin of [match.origin ?? 'api', params.to ?? 'same'] as string[]) {
      if (!['api', 'same'].includes(origin) && !this.others[origin]) {
        throw badRequest(`No ${origin} origin is running`)
      }
    }
    const fault: ArmedFault = { id: newId(), fault: name, match, count: count as number, params }
    this.armed.push(fault)
    return fault
  }

  list() {
    return { armed: this.armed, fired: this.fired }
  }

  clear() {
    this.armed = []
    this.fired.length = 0
  }

  releaseHeld() {
    for (const socket of this.held) socket.destroy()
    this.held.clear()
  }

  private take(
    origin: Origin,
    phase: Phase,
    { method, url }: FastifyRequest,
    hasBody = true,
  ): ArmedFault | undefined {
    const path = url.split('?')[0]
    const at = this.armed.findIndex(
      (f) =>
        FAULTS[f.fault].phase(method) === phase &&
        (hasBody || !FAULTS[f.fault].body) &&
        matches(f.match, origin, method, path),
    )
    if (at < 0) return undefined
    const fault = this.armed[at]
    if (0 === --fault.count) this.armed.splice(at, 1)
    this.fired.push({
      id: fault.id,
      fault: fault.fault,
      method,
      path,
      ...('api' === origin ? {} : { origin }),
    })
    return fault
  }

  private hold(socket: Socket, ms: number) {
    this.held.add(socket)
    const timer = setTimeout(() => socket.destroy(), ms)
    socket.once('close', () => {
      clearTimeout(timer)
      this.held.delete(socket)
    })
  }

  // The storage's URLs hold at each other origin; a request to the API is
  // sent to a new file there.
  private location(from: Origin, request: FastifyRequest, to: string, content?: Content): string {
    const target = this.others[to]
    if (!target) return `${request.protocol}://${request.host}${request.url}`
    if ('api' !== from) return target.url(request.url)
    return target.url(`/files/${content ? target.put(content) : newId()}`)
  }

  intercept(origin: Origin = 'api'): StorageIntercept {
    return {
      request: async (request, reply) => {
        const fault = this.take(origin, 'request', request)
        if (!fault) return false
        const p = fault.params
        if ('early' === fault.fault) {
          reply
            .code(p.status as number)
            .header('connection', 'close')
            .send({ error: 'Fault', message: `Answered ${p.status} before the body was read` })
          return true
        }
        if ('stallread' === fault.fault) {
          reply.hijack()
          this.hold(request.raw.socket, p.ms as number)
          return true
        }
        reply
          .code(p.status as number)
          .header('location', this.location(origin, request, p.to as string))
          .header('connection', 'close')
          .send()
        return true
      },

      answer: async (request, reply) => {
        const fault = this.take(origin, 'answer', request)
        if (!fault) return false
        const p = fault.params
        if ('status' === fault.fault) {
          if (undefined !== p.retryAfter) reply.header('retry-after', String(p.retryAfter))
          reply.code(p.status as number).send({ error: 'Fault', message: `Injected status ${p.status}` })
          return true
        }
        if ('notready' === fault.fault) {
          reply.code(202).header('retry-after', String(p.retryAfter)).send({ state: 'pending' })
          return true
        }
        reply
          .code(p.status as number)
          .type(p.type as string)
          .send(p.body)
        return true
      },

      download: (event) => this.download(origin, event),

      forgets: (request) => undefined !== this.take(origin, 'store', request),
    }
  }

  private async download(origin: Origin, event: DownloadEvent): Promise<DownloadEvent | null> {
    const { request, reply } = event
    const fault = this.take(origin, 'download', request, event.download.body)
    if (!fault) return event
    const p = fault.params
    const replan = (headers = request.headers) =>
      planDownload(request.method, headers, event.slot, event.options)

    switch (fault.fault) {
      case 'norange': {
        const { range: _r, 'if-range': _i, ...rest } = request.headers
        return { ...event, download: replan(rest) }
      }
      case 'retag': {
        await this.ctx.slots.put(event.key, altered(event.slot.content))
        const slot = this.ctx.slots.get(event.key)!
        return {
          ...event,
          slot,
          download: planDownload(request.method, request.headers, slot, event.options),
        }
      }
      case 'badname': {
        const name = (p.name as string | undefined) ?? BADNAMES[p.variant as string]
        event.download.headers['content-disposition'] = dispositionOf(name)
        return event
      }
      case 'redirect': {
        const location = this.location(origin, request, p.to as string, event.slot.content)
        reply.code(p.status as number).header('location', location).send()
        return null
      }
      case 'corrupt': {
        const { start, end } = event.download
        const at = (p.at as number | undefined) ?? Math.floor((end - start) / 2)
        return { ...event, stream: event.slot.content.read(start, end).pipe(flipAt(at)) }
      }
      case 'gzip': {
        const { start, end } = event.download
        const gz = gzipSync(await collect(event.slot.content.read(start, end)))
        event.download.headers['content-encoding'] = 'gzip'
        event.download.headers['content-length'] = String(gz.length)
        return { ...event, stream: Readable.from([gz], { objectMode: false }) }
      }
    }

    const { status, headers, start, end } = event.download
    const socket = request.raw.socket
    const length = end - start
    reply.hijack()

    if ('cut' === fault.fault) {
      const sent = await take(event.slot.content.read(start, end), Math.min(p.after as number, length))
      socket.write(rawHead(status, headers))
      socket.write(sent, () => socket.destroy())
      return null
    }

    if ('stall' === fault.fault) {
      const sent = await take(event.slot.content.read(start, end), Math.min(p.after as number, length))
      socket.write(rawHead(status, headers))
      if (0 < sent.length) socket.write(sent)
      this.hold(socket, p.ms as number)
      return null
    }

    // shortlength: a positive `by` declares more than is sent, a negative one less.
    const body = await collect(event.slot.content.read(start, end))
    const declared = Math.max(0, length + (p.by as number))
    socket.write(rawHead(status, { ...headers, 'content-length': String(declared) }))
    socket.write(body, () => socket.end())
    return null
  }
}

export function registerFaultRoutes(fastify: FastifyInstance, store: FaultStore): void {
  fastify.post('/debug/fault', async (request, reply) => reply.code(201).send(store.arm(request.body)))
  fastify.get('/debug/fault', async () => store.list())
  fastify.delete('/debug/fault', async (_request: FastifyRequest, reply: FastifyReply) => {
    store.clear()
    return reply.code(204).send()
  })
  fastify.addHook('preClose', async () => store.releaseHeld())
}
