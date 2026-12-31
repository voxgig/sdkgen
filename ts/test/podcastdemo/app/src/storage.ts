import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto'
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify'
import { BufferContent } from './content/content.js'
import { etagOf } from './content/digest.js'
import type { AppContext } from './context.js'
import { mediaEssence, tooManyUploads } from './errors.js'
import type { SecondOrigin } from './second.js'
import { addIntercept, type Intercept, sendDownload } from './transfer.js'
import type { StorageSession } from './types.js'

export interface StorageIntercept extends Intercept {
  // Whether the storage forgets a file that it acknowledges.
  forgets?(request: FastifyRequest): boolean
}

type Session = Omit<StorageSession, 'expires' | 'offset' | 'chunks' | 'done'>

interface Append {
  start?: number
  end: number
  total?: number
  bytes: Buffer
}

// What each vendor asks of every range but the last, and of any.
const GRAPH = { grain: 327_680, most: 60 * 1024 * 1024 }
const GOOGLE = { grain: 262_144, most: Infinity }

const RANGE_RE = /^bytes (?:(\d{1,15})-(\d{1,15})|\*)\/(\d{1,15}|\*)$/

const isoOf = (time: number) => new Date(time).toISOString()

const textOf = (value: unknown) => ('string' === typeof value ? value : '')

const bytesOf = (request: FastifyRequest): Buffer =>
  Buffer.isBuffer(request.body) ? request.body : Buffer.alloc(0)

function same(a: string, b: string): boolean {
  const [x, y] = [Buffer.from(a), Buffer.from(b)]
  return x.length === y.length && timingSafeEqual(x, y)
}

// The messages are fixed, since no answer of this origin repeats a request.
const refuse = (reply: FastifyReply, status: number, message: string) =>
  reply.code(status).send({ error: 'StorageError', message })

// `start` is unset for `bytes */N`, which asks how much is held.
function appendOf(request: FastifyRequest): Append | undefined {
  const m = RANGE_RE.exec(textOf(request.headers['content-range']))
  const bytes = bytesOf(request)
  if (!m) return undefined
  const total = '*' === m[3] ? undefined : Number(m[3])
  if (undefined === m[1]) return 0 === bytes.length ? { end: 0, total, bytes } : undefined
  const [start, end] = [Number(m[1]), Number(m[2]) + 1]
  if (end - start !== bytes.length || end <= start || end > (total ?? end)) return undefined
  return { start, end, total, bytes }
}

// The files' storage, which the API's links lead to. A URL is the whole
// credential: it names a slot, and its query holds what was signed.
export class Storage {
  private readonly secret = randomBytes(32)

  constructor(
    private readonly ctx: AppContext,
    private readonly origin: SecondOrigin,
  ) {}

  private sign(...parts: string[]): string {
    return createHmac('sha256', this.secret).update(parts.join('\n')).digest('hex')
  }

  // A URL that takes one method. Where it states a type, a request must send it.
  link(method: 'GET' | 'PUT', key: string, type = ''): { url: string; expires_at: string } {
    const expires = Date.now() + this.ctx.config.limits.linkTtlMs
    const query = new URLSearchParams({
      expires: String(expires),
      ...('' === type ? {} : { type }),
      signature: this.sign(method, key, String(expires), type),
    })
    return { url: this.origin.url(`/object/${key}?${query}`), expires_at: isoOf(expires) }
  }

  open(session: Session): { url: string; expires_at: string } {
    const { sessions, sessionTtlMs } = this.ctx.config.limits
    if (this.ctx.sessions.count() >= sessions) throw tooManyUploads()
    const expires = Date.now() + sessionTtlMs
    const id = this.ctx.sessions.add({ ...session, expires, offset: 0, chunks: [], done: false })
    return {
      url: this.origin.url(`/session/${id}?signature=${this.sign('session', id)}`),
      expires_at: isoOf(expires),
    }
  }

  // The same URLs hold at each origin that these routes are registered at. A
  // URL that is refused reaches no fault.
  routes(intercept: StorageIntercept = {}) {
    return async (fastify: FastifyInstance) => {
      fastify.addHook('onRequest', async (request, reply) => {
        const refused = this.refusal(request)
        if (refused) return refuse(reply, ...refused)
      })
      addIntercept(fastify, intercept)

      const object = (request: FastifyRequest, reply: FastifyReply) =>
        this.object(request, reply, intercept)
      fastify.get('/object/*', object)
      fastify.put('/object/*', object)

      const session = (request: FastifyRequest, reply: FastifyReply) => this.session(request, reply)
      fastify.get('/session/:id', session)
      fastify.put('/session/:id', session)
      fastify.delete('/session/:id', session)
    }
  }

  private refusal(request: FastifyRequest): [status: number, message: string] | undefined {
    const { id, '*': key } = request.params as Record<string, string | undefined>
    const query = request.query as Record<string, unknown>
    const [expires, type] = [textOf(query.expires), textOf(query.type)]
    const signature =
      undefined === key ? this.sign('session', id!) : this.sign(request.method, key, expires, type)
    if (!same(textOf(query.signature), signature)) return [403, 'The signature does not match']
    if (undefined === key) return undefined
    if (Number(expires) <= Date.now()) return [403, 'The link has expired']
    // S3 answers a signed URL that comes with a second credential the same way.
    if (undefined !== request.headers.authorization) return [400, 'Only one credential is allowed']
    return undefined
  }

  private async object(request: FastifyRequest, reply: FastifyReply, intercept: StorageIntercept) {
    const { slots, incoming, multiparts } = this.ctx
    const key = (request.params as { '*': string })['*']

    if ('GET' === request.method) {
      const slot = slots.get(key)
      if (!slot) return refuse(reply, 404, 'No such file')
      const options = { ranges: true, conditional: true, digest: false }
      return sendDownload(request, reply, key, slot, options, intercept)
    }

    const type = textOf((request.query as Record<string, unknown>).type)
    const sent = mediaEssence(request.headers['content-type'])
    if ('' !== type && sent !== type) return refuse(reply, 403, 'The signed content-type was not sent')
    const [kind, id] = key.split('/')
    const uploads = 'multipart' === kind ? multiparts : incoming
    if (!uploads.get(id)) return refuse(reply, 404, 'No such upload')
    const content = new BufferContent(bytesOf(request), sent ?? 'application/octet-stream')
    const etag = intercept.forgets?.(request)
      ? etagOf(await content.sha256())
      : (await slots.put(key, content)).etag
    return reply.code(200).header('etag', etag).send()
  }

  private async session(request: FastifyRequest, reply: FastifyReply) {
    const { id } = request.params as { id: string }
    const session = this.ctx.sessions.get(id)
    if (!session) return refuse(reply, 404, 'No such upload session')
    return 'graph' === session.way
      ? this.graph(id, session, request, reply)
      : this.google(id, session, request, reply)
  }

  // Refuses an append that breaks the vendor's rules; the offset is the caller's to judge.
  private flaw(session: StorageSession, append: Append, rules: typeof GRAPH) {
    const { start = 0, end, total } = append
    if (undefined !== session.size && undefined !== total && total !== session.size) {
      return { status: 400, message: 'The total is not the one stated before' }
    }
    if (Math.max(end, total ?? 0) > this.ctx.config.limits.audio || end - start > rules.most) {
      return { status: 413, message: 'The file or the range is too large' }
    }
    if (0 !== (end - start) % rules.grain && end !== (total ?? session.size)) {
      return { status: 400, message: `A range but the last is a multiple of ${rules.grain} bytes` }
    }
    return undefined
  }

  // Takes the bytes from the session's offset on, and the file once it is whole.
  private async take(session: StorageSession, { start = 0, end, total, bytes }: Append) {
    session.size ??= total
    if (end > session.offset) {
      session.chunks.push(bytes.subarray(session.offset - start))
      session.offset = end
    }
    if (session.offset === session.size) {
      session.done = true
      const whole = Buffer.concat(session.chunks)
      session.chunks = []
      await this.ctx.slots.put(session.key, new BufferContent(whole, session.type))
    }
  }

  // Microsoft Graph: JSON answers, a session that ends with its last range, and
  // a credential refused.
  private async graph(id: string, session: StorageSession, request: FastifyRequest, reply: FastifyReply) {
    const { sessions, config } = this.ctx
    if (undefined !== request.headers.authorization) {
      return refuse(reply, 401, 'The URL takes no Authorization header')
    }
    if ('DELETE' === request.method) {
      sessions.delete(id)
      return reply.code(204).send()
    }
    const held = () => ({
      expirationDateTime: isoOf(session.expires),
      nextExpectedRanges: [`${session.offset}-`],
    })
    if ('GET' === request.method) return held()

    const append = appendOf(request)
    if (undefined === append?.start || undefined === append.total) {
      return refuse(reply, 400, 'Content-Range must say which bytes of how many these are')
    }
    const flaw = this.flaw(session, append, GRAPH)
    if (flaw) return refuse(reply, flaw.status, flaw.message)
    if (append.start !== session.offset) {
      return refuse(reply, 416, 'The range is not the one expected next')
    }
    await this.take(session, append)
    if (session.done) {
      sessions.delete(id)
      return reply.code(201).send(session.record())
    }
    session.expires = Date.now() + config.limits.sessionTtlMs
    return reply.code(202).send(held())
  }

  // Google: 308 with a Range header while bytes are missing, and an empty PUT
  // that asks for it.
  private async google(id: string, session: StorageSession, request: FastifyRequest, reply: FastifyReply) {
    if ('DELETE' === request.method) {
      this.ctx.sessions.delete(id)
      return reply.code(499).send()
    }
    if ('PUT' !== request.method) return refuse(reply, 404, 'No such route')

    if (!session.done) {
      const append = appendOf(request)
      if (!append) return refuse(reply, 400, 'Content-Range is missing or does not fit the body')
      const flaw = this.flaw(session, append, GOOGLE)
      if (flaw) return refuse(reply, flaw.status, flaw.message)
      if ((append.start ?? 0) > session.offset) {
        return refuse(reply, 400, 'The range starts past the bytes held')
      }
      if (undefined !== append.start || 0 === append.total) await this.take(session, append)
    }
    if (session.done) return reply.code(200).send(session.record())
    if (0 < session.offset) reply.header('range', `bytes=0-${session.offset - 1}`)
    return reply.code(308).send()
  }
}
