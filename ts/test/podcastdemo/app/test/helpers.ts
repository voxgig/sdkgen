import { createHash } from 'node:crypto'
import { type AddressInfo, connect } from 'node:net'
import { buildApp, type BuildOptions, type PodcastApp } from '../src/server.js'
import { DEFAULT_TOKEN } from '../src/config.js'

export const TOKEN = DEFAULT_TOKEN

type Init = Omit<RequestInit, 'body'> & { body?: BodyInit | Buffer | null }

export interface Running extends PodcastApp {
  base: string
  secondBase?: string
  thirdBase?: string
  call(path: string, init?: Init): Promise<Response>
  close(): Promise<void>
}

// Each suite listens on an ephemeral loopback port of its own.
export async function start(options: BuildOptions = {}): Promise<Running> {
  const app = await buildApp(options)
  await app.fastify.listen({ host: '127.0.0.1', port: 0 })
  const { port } = app.fastify.server.address() as AddressInfo
  const base = `http://127.0.0.1:${port}`
  const others = [app.second, app.third].filter((o) => undefined !== o)
  for (const other of others) await other.fastify.listen({ host: '127.0.0.1', port: 0 })
  return {
    ...app,
    base,
    secondBase: app.second?.url(''),
    thirdBase: app.third?.url(''),
    call(path, init = {}) {
      const headers = new Headers(init.headers)
      if (!headers.has('authorization')) headers.set('authorization', `Bearer ${TOKEN}`)
      const body = Buffer.isBuffer(init.body) ? new Uint8Array(init.body) : init.body
      return fetch(base + path, { ...init, body, headers })
    },
    async close() {
      await app.fastify.close()
      for (const other of others) await other.fastify.close()
    },
  }
}

export const sha256 = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest()

export const reprOf = (bytes: Uint8Array) => `sha-256=:${sha256(bytes).toString('base64')}:`

export async function bytesOf(res: Response): Promise<Buffer> {
  return Buffer.from(await res.arrayBuffer())
}

export function wavFile(size: number, fill = 7): Buffer {
  const bytes = Buffer.alloc(size, fill)
  bytes.write('RIFF', 0, 'ascii')
  return bytes
}

// A multipart body written by hand, so a part's headers can be awkward.
export function multipart(
  parts: { headers: string[]; body: Buffer | string }[],
  boundary = 'b0und4ry-' + Math.random().toString(16).slice(2),
) {
  const chunks: Buffer[] = []
  for (const part of parts) {
    chunks.push(Buffer.from(`--${boundary}\r\n${part.headers.join('\r\n')}\r\n\r\n`, 'utf-8'))
    chunks.push(Buffer.isBuffer(part.body) ? part.body : Buffer.from(part.body, 'utf-8'))
    chunks.push(Buffer.from('\r\n'))
  }
  chunks.push(Buffer.from(`--${boundary}--\r\n`))
  return {
    body: Buffer.concat(chunks),
    contentType: `multipart/form-data; boundary=${boundary}`,
  }
}

export interface RawResult {
  status: number
  headers: Record<string, string>
  body: Buffer
  closed: boolean
}

// One request over a bare socket, so a response that breaks HTTP can be seen
// as it was sent. Collects until the server closes or `waitMs` passes. A
// header given as undefined is left out.
export function rawRequest(
  base: string,
  request: {
    method: string
    path: string
    headers?: Record<string, string | undefined>
    body?: Buffer
  },
  waitMs = 2000,
): Promise<RawResult> {
  const url = new URL(base)
  return new Promise((resolve, reject) => {
    const socket = connect(Number(url.port), url.hostname)
    const chunks: Buffer[] = []
    let closed = false
    const finish = () => {
      clearTimeout(timer)
      const all = Buffer.concat(chunks)
      const split = all.indexOf('\r\n\r\n')
      const head = (split < 0 ? all : all.subarray(0, split)).toString('latin1').split('\r\n')
      const headers: Record<string, string> = {}
      for (const line of head.slice(1)) {
        const at = line.indexOf(':')
        if (0 < at) headers[line.slice(0, at).toLowerCase()] = line.slice(at + 1).trim()
      }
      resolve({
        status: Number(head[0]?.split(' ')[1] ?? 0),
        headers,
        body: split < 0 ? Buffer.alloc(0) : all.subarray(split + 4),
        closed,
      })
      socket.destroy()
    }
    const timer = setTimeout(finish, waitMs)
    socket.on('data', (c: Buffer) => chunks.push(c))
    socket.on('close', () => {
      closed = true
      finish()
    })
    socket.on('error', (err: any) => {
      if ('ECONNRESET' !== err.code && 'EPIPE' !== err.code) reject(err)
    })
    const headers = {
      host: url.host,
      authorization: `Bearer ${TOKEN}`,
      connection: 'close',
      ...request.headers,
    }
    const lines = [`${request.method} ${request.path} HTTP/1.1`]
    for (const [k, v] of Object.entries(headers)) if (undefined !== v) lines.push(`${k}: ${v}`)
    socket.write(lines.join('\r\n') + '\r\n\r\n')
    if (request.body) socket.write(request.body)
  })
}

export async function arm(app: Running, body: Record<string, unknown>): Promise<Response> {
  return fetch(`${app.base}/debug/fault`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  })
}
