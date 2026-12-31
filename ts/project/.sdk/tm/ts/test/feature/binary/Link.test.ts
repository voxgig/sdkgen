import { test, describe, before, after, mock } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { createServer, request } from 'node:http'
import type { AddressInfo } from 'node:net'
import { createHash } from 'node:crypto'
import Fs from 'node:fs'
import Path from 'node:path'

import { BaseFeature, ProjectNameSDK } from '../../..'
import { atHome, atPath, credential, finishes, keyed, place as setAt } from '../../utility/index'
import {
  accessors, client, CONFIG, featured, handle, has, lacking, needs, partials, PROBE, refused, tmpdir,
} from './BinarySupport'
import type { Slot } from './BinarySupport'


// Every slot that a link moves, against a listener for the API, whose answers
// state the links, and one for another origin, which holds the files and records
// every request. The slots come from the client's own config, so no case names an entity.

// How a slot's link is come by: an action hands one out at each call, a load
// answers the record that states one, and what a create or an update answered
// is the only record that will.
type Kind = 'action' | 'load' | 'record'

// `complete` is the operation that ends a write, as the model states it.
type LinkSlot = Slot & { way: string, kind: Kind, complete?: any }

type Arrived = { method: string, url: string, headers: Record<string, any>, body: Buffer }

// An answer: `cut` ends its body early, `stall` leaves it open, and `wait` is
// how long it takes to come.
type Said = {
  status?: number, headers?: Record<string, any>, body?: any, cut?: number, stall?: number, wait?: number
}

type Link = {
  url?: any, until?: any, method?: any, headers?: Record<string, any>, digest?: any,
  fields?: Record<string, any>, part?: any
}

type Plan = {
  // The parts of the nth link handed out, over those of a link that works.
  link?: (n: number) => Link
  // What each listener says to its nth request, instead of its usual answer.
  api?: (req: Arrived, n: number) => Said | undefined
  far?: (req: Arrived, n: number) => Said | undefined
}


const OPS = ['load', 'list', 'create', 'update', 'patch', 'remove']

const SIZE = 70000
const ETAG = '"v1"'
const FILE = Buffer.from(Array.from({ length: SIZE }, (_v, i) => (i * 7) & 255))
const SHA256 = createHash('sha256').update(FILE).digest()
const SHA512 = createHash('sha512').update(FILE).digest()

// Each link's own signature, a secret by its length.
const signature = (n: number) => 'Zq8tLmW2xYb4Rk0c' + n
const CANARY = 'canary-t7Yh3Kq9'

// What a transport sends by itself, with what a file is asked for by.
const BARE = ['accept', 'accept-encoding', 'accept-language', 'connection', 'host', 'sec-fetch-mode',
  'user-agent']

// Where the suite's own links stand, so that a case can state every part.
const STATED = { url: 'link.href', expires: 'link.until', method: 'link.method', headers: 'link.headers',
  digest: 'link.sha256' }


// The slots, as the generator makes them: each link a point states, by its slot
// and direction, an action's first, then a plain load's, then a plain create's.
function linkSlots(): LinkSlot[] {
  const acc = accessors(PROBE)
  const out: LinkSlot[] = []
  for (const entity of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[entity]
    const ops = CONFIG.entity[entity].op || {}
    if (null == accessor) continue
    const found: (LinkSlot & { rank: number })[] = []
    for (const op of OPS) {
      for (const point of ops[op]?.points || []) {
        const plain = null == point.select?.$action
        const kind: Kind = !plain ? 'action' : 'load' === op ? 'load' : 'record'
        const rank = !plain ? 0 : 'load' === op ? 1 : 'create' === op ? 2 : 3
        for (const { slot, dir: way, session, complete } of point.links || []) {
          if (null == session) found.push({ entity, accessor, slot, op, point, way, kind, complete, rank })
        }
      }
    }
    for (const { rank, ...one } of found.sort((a, b) => a.rank - b.rank)) {
      if (!out.some((o) => o.entity === entity && o.slot === one.slot && o.way === one.way)) {
        out.push(one)
      }
    }
  }
  return out
}


// The operations that move the slot's bytes themselves.
function directOps(entity: string, slot: string, way: string): string[] {
  return ('read' === way ? ['load'] : ['create', 'update', 'patch']).filter((op) =>
    (CONFIG.entity[entity].op?.[op]?.points || []).some((point: any) => {
      const moved = 'read' === way ? point.response : point.body
      return 'raw' === moved?.kind && true === moved.binary && slot === (point.select?.$action ?? '')
    }))
}

const directly = (entity: string, slot: string, way: string) => 0 < directOps(entity, slot, way).length


// The parts of a form that a request carries, in their order.
function formParts(req: Arrived): { name: string, type?: string, body: Buffer }[] {
  const boundary = /boundary=(.+)$/.exec(String(req.headers['content-type']))?.[1]
  return req.body.toString('latin1').split('--' + boundary).slice(1, -1).map((part) => {
    const at = part.indexOf('\r\n\r\n')
    const head = part.slice(0, at)
    return { name: String(/name="([^"]*)"/.exec(head)?.[1]), type: /content-type: (.*)/i.exec(head)?.[1],
      body: Buffer.from(part.slice(at + 4, -2), 'latin1') }
  })
}


// A feature that notes each step of the pipeline.
const probing = (note: (step: string) => void): any => Object.assign(new BaseFeature(), {
  name: 'probe', active: true,
  ...Object.fromEntries(['PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult', 'PreDone',
    'PreUnexpected'].map((step) => [step, () => { note(step) }])),
})

// A feature that adds a header to every request, below the rule of a bare one.
const adding = (): any => Object.assign(new BaseFeature(), { name: 'adding', active: true, init(ctx: any) {
  const inner = ctx.utility.fetcher
  ctx.utility.fetcher = (c: any, url: string, def: any) =>
    inner(c, url, { ...def, headers: { ...def.headers, 'x-added': CANARY } })
} })


// A request sent on by a proxy that is reached over plain http.
function proxied(proxy: string, url: string, def: any): Promise<any> {
  return new Promise((resolve, reject) => {
    const { hostname, port } = new URL(proxy)
    const req = request({ hostname, port, path: url, method: def.method, signal: def.signal,
      headers: { host: new URL(url).host, ...def.headers } }, (res) => {
      const chunks: Buffer[] = []
      res.on('data', (c: Buffer) => chunks.push(c))
      res.on('end', () => resolve(new Response(Buffer.concat(chunks),
        { status: res.statusCode, headers: res.headers as any })))
    })
    req.on('error', reject)
    req.end(def.body)
  })
}


function place(into: any, path: string, value: any): void {
  const names = path.split('.')
  const last = names.pop() as string
  names.reduce((at: any, name) => at[name] = at[name] ?? {}, into)[last] = value
}


const label = (slot: LinkSlot) => slot.entity + '.' + slot.op + ('' === slot.slot ? '' : ':' + slot.slot)

const SLOTS = linkSlots()
const READS = SLOTS.filter(({ entity, slot, way }) => 'read' === way && !directly(entity, slot, way))
const WRITES = SLOTS.filter(({ entity, slot, way }) => 'write' === way && !directly(entity, slot, way))
// A link's form takes the encoder that only an SDK with such a body has.
const FORMS = 'function' === typeof PROBE._rootctx.utility.codec?.multipart
const OFF: string | false = has('indirect') ? false : 'this SDK does not have the indirect plugin active'


let api: any
let elsewhere: any
let base = ''
let far = ''
let plan: Plan = {}
let current: LinkSlot = SLOTS[0]
// The links handed out, and what arrived: for a link, for a file at the
// API's own origin, and at the other origin.
let links = 0
const asked: Arrived[] = []
const own: Arrived[] = []
const gets: Arrived[] = []

const say = (res: any, said: Said) => {
  const body = null == said.body ? Buffer.alloc(0) :
    Buffer.isBuffer(said.body) ? said.body : Buffer.from(String(said.body))
  const given = said.cut ?? said.stall
  res.writeHead(said.status ?? 200, { 'content-length': body.byteLength, ...said.headers })
  if (null == given) {
    return res.end(body)
  }
  res.write(body.subarray(0, given), () => null == said.stall && setImmediate(() => res.destroy()))
}

// The type the slot's link declares, made one: `image/*` is an image.
const media = () => String(current?.point.links[0].media ?? 'application/octet-stream')
  .replace('*/*', 'application/octet-stream').replace('/*', '/x-test')

const file = (req: Arrived, over: Record<string, any> = {}): Said => {
  const headers = { 'content-type': media(), etag: ETAG,
    'content-disposition': 'attachment; filename="take.bin"', ...over }
  const m = /^bytes=(\d*)-(\d*)$/.exec(String(req.headers.range || ''))
  if (null == m) return { headers, body: FILE }
  const start = '' === m[1] ? SIZE - Number(m[2]) : Number(m[1])
  const end = '' === m[1] || '' === m[2] ? SIZE - 1 : Math.min(Number(m[2]), SIZE - 1)
  return { status: 206, body: FILE.subarray(start, end + 1),
    headers: { ...headers, 'content-range': 'bytes ' + start + '-' + end + '/' + SIZE } }
}

// What a file is answered by, or what stored one.
const moved = (req: Arrived): Said => 'GET' === req.method ? file(req) : { headers: { etag: ETAG } }

// What an answer that hands out a link holds: each part where the point's
// link says it stands, in the record that the response transform takes.
const handed = (point: any, link: Link): Said => {
  const fact = point.links[0]
  // What an entity comes from need not say every argument its operation took.
  const record: any = { ...('record' === current.kind ? {} : needs(point).match), id: 'p1' }
  const headers: Record<string, any> = { 'content-type': 'application/json' }
  const put = (path: any, value: any) => {
    if ('string' !== typeof path || undefined === value) return
    path.startsWith('header:') ? headers[path.slice(7)] = value : place(record, path, value)
  }
  put(fact.url, link.url)
  put(fact.expires, link.until)
  put(fact.method, link.method)
  put(fact.digest, link.digest)
  put(fact.fields, link.fields)
  put(fact.headers, link.headers)
  Object.values(fact.complete?.fields || {}).forEach((path) => put(path, link.part ?? 'part'))
  if (null != fact.headers && 'object' === typeof fact.headers) {
    Object.values(fact.headers).forEach((path, i) => put(path, 'h' + i))
  }
  const at = /^`body\.(.+)`$/.exec(point.transform?.res)?.[1]
  const answer = 'list' === current.op ? [record] : record
  const body: any = null == at ? answer : {}
  if (null != at) place(body, at, answer)
  return { headers, body: JSON.stringify(body) }
}

const link = (n: number): Link => ({ url: far + '/files/take?sig=' + signature(n), ...plan.link?.(n) })

const listen = (host: string, answer: (req: Arrived) => Said) => new Promise<any>((resolve) => {
  const server = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c: Buffer) => chunks.push(c))
    req.on('end', () => {
      const said = answer({ method: String(req.method), url: String(req.url), headers: req.headers,
        body: Buffer.concat(chunks) })
      null == said.wait ? say(res, said) : setTimeout(() => say(res, said), said.wait)
    })
  })
  server.listen(0, host, () => resolve(server))
})

before(async () => {
  api = await listen('127.0.0.1', (req) => {
    if (req.url.startsWith('/files/')) {
      own.push(req)
      return moved(req)
    }
    asked.push(req)
    return plan.api?.(req, asked.length) ?? (null != current ? handed(current.point, link(++links)) :
      { headers: { 'content-type': 'application/json' }, body: '{}' })
  })
  elsewhere = await listen('localhost', (req) => {
    gets.push(req)
    return plan.far?.(req, gets.length) ?? moved(req)
  })
  base = 'http://127.0.0.1:' + (api.address() as AddressInfo).port
  far = 'http://localhost:' + (elsewhere.address() as AddressInfo).port
})

after(async () => {
  for (const server of [api, elsewhere]) {
    server.closeAllConnections?.()
    await new Promise((resolve) => server.close(resolve))
  }
})


// The handle of an entity that has what the slot's link comes from: what the
// operation needs, or the record that a call of it answered.
const holding = async (sdk: any, slot: LinkSlot = current, more: any = {}) => {
  if ('record' !== slot.kind) {
    return handle(sdk, slot)
  }
  const { data } = needs(slot.point)
  const answered = await sdk[slot.accessor]()[slot.op]({ ...data, ...more })
  const ent = Array.isArray(answered) ? answered[0] : answered
  asked.length = 0
  return { ent, h: '' === slot.slot ? ent.binary() : ent.binary(slot.slot) }
}

const saved = async (h: any, opts?: any, ctrl?: any): Promise<{ dir: string, path: string }> => {
  const dir = tmpdir()
  const path = Path.join(dir, 'out.bin')
  await h.save(path, opts, ctrl)
  return { dir, path }
}

const sigs = () => gets.map((req) => /sig=\w*?(\d+)$/.exec(req.url)?.[1]).join(',')

// The headers of a request that a bare one does not have.
const strange = (req: Arrived, but: string[] = []) =>
  Object.keys(req.headers).filter((name) => ![...BARE, ...but].includes(name))

const quoted = (err: any) => [String(err.message), String(err.stack), JSON.stringify(err)].join('\n')

const inFuture = (ms: number) => new Date(Date.now() + ms).toISOString()

// A time in nanoseconds, which no Date holds.
const BEYOND = 1767139200000000000

const asks = () => 'record' === current.kind ? 0 : 1

const UNREADY: Said = { status: 202, headers: { 'retry-after': '0' } }


// The credential the client's scheme sends, as the scheme places it.
const AUTH = null != atHome(CONFIG.options)?.auth
const SECRETS = ['cred-t5Rw8Zp1', 'cred-u6Sx9Aq2', 'cred-bought-m3Nj7', CANARY]
const held = (extra: any = {}) => {
  const opts: any = AUTH ? credential(SECRETS[0], SECRETS[1]) : {}
  if (AUTH) setAt(opts, 'auth.active', true)
  return { ...opts, headers: { 'x-canary': CANARY, cookie: 'sid=' + CANARY }, ...extra }
}
const basic = Buffer.from(SECRETS[0] + ':' + SECRETS[1]).toString('base64')
const carries = (req: Arrived) => [...SECRETS, basic]
  .filter((secret) => (req.url + JSON.stringify(req.headers) + req.body).includes(secret))
const turnedOn = (over: Record<string, any> = {}, names: string[] = Object.keys(over)) =>
  Object.fromEntries(names.filter(featured).map((name) => [name, { active: true, ...over[name] }]))

// What a feature keeps, and what a link call is filed under.
const kept = (sdk: any) => JSON.stringify(['_audit', '_cache', '_clienttrack', '_cost', '_debug',
  '_idempotency', '_metrics', '_proxy', '_rbac', '_retry', '_telemetry'].map((name) => sdk[name]))


// Counts the cases of a block, and says at its end how many ran.
function counting(block: string): (run: () => Promise<void>) => Promise<void> {
  let ran = 0
  let failed = 0
  after(() => console.log('binary: ' + block + ' ran ' + ran + ' case(s), ' + failed + ' failed'))
  return async (run) => {
    ran++
    links = asked.length = own.length = gets.length = 0
    plan = {}
    try {
      await run()
    }
    catch (err) {
      failed++
      throw err
    }
  }
}


describe('binary: indirect', {
  skip: lacking('indirect', 0 < SLOTS.length ? OFF : 'this SDK declares no slot that a link moves'),
}, () => {
  const counted = counting('indirect')

  type Case = { name: string, facts?: any, kinds: Kind[], form?: boolean, run: () => Promise<void> }

  const CASES: Case[] = []
  const ALL: Kind[] = ['action', 'load', 'record']
  const add = (name: string, run: () => Promise<void>, over: Partial<Case> = {}) =>
    CASES.push({ name, run, kinds: ALL, ...over })
  const ASKING: Kind[] = ['action', 'load']


  add('each way of reading downloads the file, and nothing of the API goes with it', async () => {
    const sdk = client(base, {}, { headers: { 'x-canary': CANARY, cookie: 'sid=' + CANARY } })
    const { ent, h } = await holding(sdk)
    const held = JSON.stringify(ent.data())
    ok(FILE.equals(Buffer.from(await h.bytes())))
    deepStrictEqual([asked.length, gets.length], [asks(), 1])
    strictEqual(h.info().size, SIZE)
    strictEqual(h.info().name, 'take.bin')
    'load' === current.kind ? ok(held !== JSON.stringify(ent.data()), 'the record is the answer') :
      strictEqual(JSON.stringify(ent.data()), held, 'the record is untouched')
    if (has('fs')) {
      const { dir, path } = await saved(h)
      ok(FILE.equals(Fs.readFileSync(path)))
      strictEqual(await h.saveInto(dir), ent)
      ok(FILE.equals(Fs.readFileSync(Path.join(dir, 'take.bin'))))
    }
    if (has('stream')) {
      for (const read of ['stream', 'open']) {
        const chunks: Buffer[] = []
        for await (const chunk of await h[read]()) chunks.push(Buffer.from(chunk))
        ok(FILE.equals(Buffer.concat(chunks)), read)
      }
      const piped: Buffer[] = []
      strictEqual(await h.pipe((chunk: Uint8Array) => { piped.push(Buffer.from(chunk)) }), ent)
      ok(FILE.equals(Buffer.concat(piped)))
    }
    for (const req of gets) {
      deepStrictEqual(strange(req), [])
      ok(!JSON.stringify(req).includes(CANARY), JSON.stringify(req))
      strictEqual(req.headers['accept-encoding'], 'identity')
    }
  })

  add('a range and its question go to the file, a condition to the API', async () => {
    const { h } = await holding(client(base))
    const opts = { range: { start: 10, length: 5 }, ifMatch: '"r1"' }
    if ('record' === current.kind) {
      const err = await refused(h.bytes(opts))
      strictEqual(err.code, 'binary_link_refused', err.message)
      strictEqual(asked.length + gets.length, 0)
      return
    }
    ok(FILE.subarray(10, 15).equals(Buffer.from(await h.bytes(opts))))
    deepStrictEqual(h.info().range, { start: 10, end: 14, total: SIZE })
    strictEqual(gets[0].headers.range, 'bytes=10-14')
    deepStrictEqual(strange(gets[0], ['range']), [])
    strictEqual(asked[0].headers['if-match'], '"r1"')
    strictEqual(asked[0].headers.range, undefined)
    ok('identity' !== asked[0].headers['accept-encoding'])
  })

  add('the record\'s link serves while it is fresh', async () => {
    const until: Record<string, any> = { none: undefined, later: inFuture(3600000),
      epoch: Math.round(Date.now() / 1000) + 3600, near: inFuture(30000), lasting: 3600, beyond: BEYOND }
    for (const [name, value] of Object.entries(until)) {
      plan = { link: () => ({ until: value }) }
      const { ent, h } = handle(client(base), current)
      await ent.load(ent.match())
      asked.length = 0
      ok(FILE.equals(Buffer.from(await h.bytes())), name)
      const again = ['near', 'lasting', 'beyond'].includes(name)
      ok(again === 0 < asked.length, name + ': asked ' + asked.length)
    }
    // The end that an answer's header stated went with that answer.
    current.point.links[0].expires = 'header:x-until'
    plan = { link: () => ({ until: inFuture(3600000) }) }
    const { ent, h } = handle(client(base), current)
    await ent.load(ent.match())
    asked.length = 0
    ok(FILE.equals(Buffer.from(await h.bytes())))
    strictEqual(asked.length, 1)
  }, { kinds: ['load'] })

  add('a load that answers a new link gives the entity its record', async () => {
    const { ent, h } = handle(client(base), current)
    await h.bytes()
    ok(String(ent.data().link.href).endsWith(signature(1)))
    await h.bytes()
    strictEqual(asked.length, 1)
    plan = { far: (_req, n) => 3 === n ? { status: 403 } : undefined }
    await h.bytes()
    strictEqual(asked.length, 2)
    ok(String(ent.data().link.href).endsWith(signature(2)))
  }, { kinds: ['load'] })

  add('a file that is not ready at its link is asked for there again', async () => {
    plan = { far: (_req, n) => n <= 2 ? UNREADY : undefined }
    const { h } = await holding(client(base))
    ok(FILE.equals(Buffer.from(await h.bytes())))
    deepStrictEqual([asked.length, gets.length], [asks(), 3])
    strictEqual(new Set(gets.map((req) => req.url)).size, 1)
    strictEqual(h.info().status, 200)
  })

  add('a link that is not ready is asked for again, by a GET alone', async () => {
    for (const call of ['bytes', 'link']) {
      asked.length = gets.length = 0
      plan = { api: (_req, n) => 1 === n ? UNREADY : undefined }
      const { h } = await holding(client(base))
      const got = 'link' === call ? h.link('read') : h.bytes()
      if ('GET' !== current.point.method) {
        const err = await refused(got)
        deepStrictEqual([err.code, asked.length], ['binary_link_missing', 1], err.message)
        continue
      }
      const answered = await got
      ok('link' === call ? answered.url.startsWith(far) : FILE.equals(Buffer.from(answered)))
      deepStrictEqual([asked.length, gets.length], [2, 'link' === call ? 0 : 1])
    }
  }, { kinds: ASKING })

  add('the waits of one call are fewer than attempts, wherever they are', async () => {
    const got = 'GET' === current.point.method && 'record' !== current.kind
    plan = { api: (_req, n) => got && 1 === n ? UNREADY : undefined, far: () => UNREADY }
    const { h } = await holding(client(base, { attempts: 3 }))
    const err = await refused(h.bytes())
    deepStrictEqual([err.code, err.status], ['binary_link_failed', 202], err.message)
    deepStrictEqual([asked.length, gets.length], [got ? 2 : asks(), got ? 2 : 3])
  })

  add('an action is asked at each call', async () => {
    const { h } = await holding(client(base))
    await h.bytes()
    await h.bytes()
    strictEqual(asked.length, 2)
    strictEqual(sigs(), '1,2')
  }, { kinds: ['action'] })

  add('a link just given is used, whatever end it states', async () => {
    for (const until of [inFuture(30000), inFuture(-30000), 1, BEYOND]) {
      asked.length = gets.length = 0
      plan = { link: () => ({ until }) }
      const { h } = await holding(client(base))
      ok(FILE.equals(Buffer.from(await h.bytes())))
      deepStrictEqual([asked.length, gets.length], [asks(), 1], String(until))
    }
  })

  add('a link refused once is asked for again, and the file is read by the next', async () => {
    plan = { far: (_req, n) => 1 === n ? { status: 403, body: 'expired' } : undefined }
    const seen: any[] = []
    const { h } = await holding(client(base))
    ok(FILE.equals(Buffer.from(await h.bytes(undefined, { progress: (p: any) => seen.push(p) }))))
    deepStrictEqual([asked.length, sigs()], [2, '1,2'])
    strictEqual(seen[seen.length - 1].attempt, 2)
    strictEqual(seen[seen.length - 1].count, SIZE)
  }, { kinds: ASKING })

  add('a second refusal fails with the far end\'s status', async () => {
    for (const status of [401, 403, 410, 400, 404, 409]) {
      asked.length = gets.length = 0
      plan = { far: () => ({ status, headers: { 'content-type': 'application/json' },
        body: '{"id":"stranger","reason":"not today"}' }) }
      const { ent, h } = await holding(client(base))
      const err = await refused(h.bytes())
      strictEqual(err.code, [401, 403, 410].includes(status) ? 'binary_link_expired' : 'binary_link_failed')
      strictEqual(err.status, status)
      ok(err.message.includes('not today'), err.message)
      ok(!JSON.stringify(ent.data()).includes('stranger'))
      deepStrictEqual([asked.length, gets.length], 'record' === current.kind ? [0, 1] : [2, 2])
    }
  })

  add('an answer that another link would not change is final', async () => {
    for (const status of [413, 416, 429, 500]) {
      asked.length = gets.length = 0
      plan = { far: () => ({ status }) }
      const { h } = await holding(client(base, {}, {}, featured('retry') ? { retry: { active: false } } : {}))
      const err = await refused(h.bytes())
      deepStrictEqual([err.code, err.status], ['binary_link_failed', status])
      deepStrictEqual([asked.length, gets.length], [asks(), 1])
    }
  })

  add('every link counts against attempts', async () => {
    plan = { far: () => ({ status: 403 }) }
    const { h } = await holding(client(base, { attempts: 1 }))
    strictEqual((await refused(h.bytes())).code, 'binary_link_expired')
    deepStrictEqual([asked.length, gets.length], [asks(), 1])
  })

  add('an answer with no link in it fails, and says where one was looked for', async () => {
    plan = { link: () => ({ url: undefined }) }
    const { h } = await holding(client(base))
    const err = await refused(h.bytes())
    strictEqual(err.code, 'binary_link_missing')
    ok(err.message.includes('link.href'), err.message)
    deepStrictEqual([asked.length, gets.length], [asks(), 0])
  })

  add('a link that a file does not go by is refused before a request there', async () => {
    const at = far.slice('http://'.length)
    for (const [why, over, opts] of [
      ['leaves http', { url: 'ftp://' + at + '/take' }],
      ['holds a user name', { url: 'http://user:pw@' + at + '/take' }],
      ['is no URL', { url: 'http://' }],
      ['is for another method', { method: 'PUT' }],
      ['is at a host that hosts does not name', {}, { hosts: ['files.example.test'] }],
      ['is past http', { url: far.replace('localhost', '0.0.0.0') + '/take' }],
    ] as [string, Link, any][]) {
      asked.length = 0
      plan = { link: () => over }
      const { h } = await holding(client(base, opts))
      const err = await refused(h.bytes())
      strictEqual(err.code, 'binary_link_refused', why + ': ' + err.message)
      deepStrictEqual([asked.length, gets.length], [asks(), 0], why)
    }
    plan = {}
    const { h } = await holding(client(base, { hosts: ['localhost'] }))
    ok(FILE.equals(Buffer.from(await h.bytes())))
  })

  add('a digest the link states verifies the file, and is one that is required', async () => {
    const required = { digest: { required: true } }
    const hex = SHA256.toString('hex')
    for (const digest of [hex, hex.toUpperCase(), SHA512.toString('hex'), SHA256.toString('base64'),
      SHA512.toString('base64'), 'sha-256=:' + SHA256.toString('base64') + ':']) {
      plan = { link: () => ({ digest }) }
      const { h } = await holding(client(base, has('digest') ? required : {}))
      ok(FILE.equals(Buffer.from(await h.bytes())))
      strictEqual(h.info().digest?.verified, has('digest'), digest)
    }
    for (const digest of ['nonsense', hex.slice(2), undefined]) {
      plan = { link: () => ({ digest }) }
      strictEqual((await refused((await holding(client(base, required))).h.bytes())).code,
        'binary_digest_required', String(digest))
    }
    if (has('digest')) {
      plan = { link: () => ({ digest: SHA256.toString('hex').replace(/^./, (c) => '0' === c ? '1' : '0') }) }
      strictEqual((await refused((await holding(client(base))).h.bytes())).code, 'binary_digest_mismatch')
    }
    // It is one of the whole file.
    plan = { link: () => ({ digest: hex }) }
    const { h } = await holding(client(base))
    ok(FILE.subarray(10, 15).equals(Buffer.from(await h.bytes({ range: { start: 10, length: 5 } }))))
    strictEqual(h.info().digest, undefined)
  })

  add('the type that the link declares is held, and any or none goes where it declares none', async () => {
    const typed = async (type: string) => {
      plan = { far: (req) => file(req, { 'content-type': type }) }
      return (await holding(client(base))).h
    }
    for (const type of ['text/html', '']) {
      strictEqual((await refused((await typed(type)).bytes())).code, 'binary_type_unexpected', type)
    }
    delete current.point.links[0].media
    for (const type of ['text/html', '']) {
      const h = await typed(type)
      ok(FILE.equals(Buffer.from(await h.bytes())), type)
      strictEqual(h.info().type, type)
    }
  })

  add('a file cut short, shorter than its length, or stalled, is a failed transfer', async () => {
    for (const over of [{ cut: 1000 }, { cut: SIZE, length: SIZE + 100 }]) {
      plan = { far: (req) => ({ ...file(req, { 'content-length': over.length ?? SIZE }), cut: over.cut }) }
      strictEqual((await refused((await holding(client(base))).h.bytes())).code, 'binary_truncated')
    }
    plan = { far: (req) => ({ ...file(req), stall: 1000 }) }
    const err = await refused((await holding(client(base, { idle: 100 }))).h.bytes())
    deepStrictEqual([err.code, err.timeout?.kind], ['timeout', 'idle'])
  })

  if (has('fs') && has('resume')) {
    add('a save that breaks goes on by the same link, from the bytes it has', async () => {
      plan = { far: (req, n) => 1 === n ? { ...file(req), cut: 1000 } : undefined }
      const seen: any[] = []
      const { h } = await holding(client(base))
      const { path } = await saved(h, undefined, { progress: (p: any) => seen.push(p) })
      ok(FILE.equals(Fs.readFileSync(path)))
      deepStrictEqual([asked.length, sigs()], [asks(), '1,1'])
      strictEqual(gets[1].headers.range, 'bytes=1000-' + (SIZE - 1))
      strictEqual(gets[1].headers['if-range'], ETAG)
      strictEqual(gets[1].headers['accept-encoding'], 'identity')
      deepStrictEqual(strange(gets[1], ['range', 'if-range']), [])
      strictEqual(seen[seen.length - 1].attempt, 2)
    })

    add('a save that breaks past the end of its link goes on by another', async () => {
      // A lifetime counts from the answer: the first is over once it is used.
      for (const until of [1, inFuture(30000)]) {
        asked.length = gets.length = links = 0
        plan = { link: () => ({ until }), far: (req, n) => 1 === n ? { ...file(req), cut: 1000 } : undefined }
        const { path } = await saved((await holding(client(base))).h)
        ok(FILE.equals(Fs.readFileSync(path)))
        deepStrictEqual([asked.length, sigs()], [2, '1,2'], String(until))
        strictEqual(gets[1].headers.range, 'bytes=1000-' + (SIZE - 1))
      }
      // Refused only when it is used again.
      asked.length = gets.length = links = 0
      plan = { far: (req, n) => 1 === n ? { ...file(req), cut: 1000 } : 2 === n ? { status: 403 } : undefined }
      const seen: any[] = []
      const again = await saved((await holding(client(base))).h, undefined, { progress: (p: any) => seen.push(p) })
      ok(FILE.equals(Fs.readFileSync(again.path)))
      deepStrictEqual([asked.length, sigs(), seen[seen.length - 1].attempt], [2, '1,1,2', 3])
    }, { kinds: ASKING })

    add('a save that breaks, and whose link is then refused, asks no further', async () => {
      plan = { far: (req, n) => 1 === n ? { ...file(req), cut: 1000 } : { status: 403 } }
      const { h } = await holding(client(base))
      const dir = tmpdir()
      const err = await refused(h.save(Path.join(dir, 'out.bin'), { keepPartial: true }))
      deepStrictEqual([err.code, err.status], ['binary_link_expired', 403])
      deepStrictEqual([asked.length, gets.length], 'record' === current.kind ? [0, 2] : [2, 3])
      deepStrictEqual([partials(dir).length, err.resume?.offset], [1, 1000])
    })

    add('a kept partial\'s token holds no link, and resumes in another client by a new one', async () => {
      plan = { far: (req) => ({ ...file(req), cut: 1000 }) }
      const first = await holding(client(base, { attempts: 1 }))
      const dir = tmpdir()
      const path = Path.join(dir, 'out.bin')
      const err = await refused(first.h.save(path, { keepPartial: true }))
      strictEqual(partials(dir).length, 1)
      const token = first.h.token()
      deepStrictEqual(token, err.resume)
      ok(!/sig|http/.test(JSON.stringify(token)), JSON.stringify(token))
      plan = {}
      asked.length = gets.length = 0
      const { h } = await holding(client(base))
      await h.save(path, { resume: JSON.parse(JSON.stringify(token)) })
      ok(FILE.equals(Fs.readFileSync(path)))
      strictEqual(asked.length, asks())
      strictEqual(gets[0].headers.range, 'bytes=1000-' + (SIZE - 1))
      strictEqual(gets[0].headers['if-range'], ETAG)
      deepStrictEqual(strange(gets[0], ['range', 'if-range']), [])
    })
  }

  add('link() gives the link as data, and moves nothing', async () => {
    const until = inFuture(3600000)
    plan = { link: () => ({ until, headers: { 'X-Ref': 'r1' } }) }
    const { ent, h } = await holding(client(base))
    const held = JSON.stringify(ent.data())
    deepStrictEqual(await h.link('read'), { url: far + '/files/take?sig=' + signature(1), method: 'GET',
      headers: { 'x-ref': 'r1' }, expires: until })
    strictEqual(JSON.stringify(ent.data()), held)
    deepStrictEqual([asked.length, gets.length], [asks(), 0])
    // No end, and one that no Date holds.
    for (const none of [undefined, BEYOND]) {
      plan = { link: () => ({ until: none }) }
      deepStrictEqual(Object.keys(await (await holding(client(base))).h.link('read')),
        ['url', 'method', 'headers'])
    }
  })

  add('read: false refuses the link and the file before any request', async () => {
    const { h } = await holding(client(base, { read: false }))
    strictEqual((await refused(h.link('read'))).code, 'binary_denied')
    strictEqual((await refused(h.bytes())).code, 'binary_denied')
    strictEqual(asked.length + gets.length, 0)
  })

  add('args go to the operation that hands the link out', async () => {
    const { h } = await holding(client(base))
    const opts = { args: { quality: 'high' } }
    for (const call of [() => h.bytes(opts), () => h.link('read', opts)]) {
      asked.length = 0
      await call()
      ok('record' === current.kind || (asked[0].url + asked[0].body).includes('high'),
        asked[0]?.url + ' ' + asked[0]?.body)
    }
    ok(gets.every((req) => !(req.url + req.body).includes('high')))
    asked.length = 0
    for (const args of ['quality', [1], new Map()]) {
      strictEqual((await refused(h.bytes({ args }))).code, 'request_args_invalid')
    }
    strictEqual(asked.length, 0)
  }, { kinds: ['action', 'record'] })

  add('of an operation\'s endpoints, the one that states the link is asked', async () => {
    const { points } = CONFIG.entity[current.entity].op[current.op]
    points.unshift({ ...current.point, links: undefined })
    try {
      ok(FILE.equals(Buffer.from(await (await holding(client(base))).h.bytes())))
    }
    finally {
      points.shift()
    }
  })

  add('a link that the record holds needs no route', async () => {
    const { points } = CONFIG.entity[current.entity].op[current.op]
    const { parts } = current.point
    const { h } = await holding(client(base))
    current.point.parts = [...parts, '{unknown}']
    points.unshift({ ...current.point })
    try {
      ok(FILE.equals(Buffer.from(await h.bytes())))
    }
    finally {
      points.shift()
      current.point.parts = parts
    }
  }, { kinds: ['record'] })

  add('a call is one run of the pipeline, done after the file', async () => {
    const seen: string[] = []
    const note = (step: string) => (_ctx: any) => { seen.push(step + ':' + gets.length) }
    const probe: any = new BaseFeature()
    Object.assign(probe, { name: 'probe', active: true },
      Object.fromEntries(['PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult', 'PreDone',
        'PreUnexpected'].map((step) => [step, note(step)])))
    const { h } = await holding(client(base, {}, { extend: [probe] }))
    const steps = ['PrePoint:0', 'PreSpec:0', 'PreRequest:0', 'PreResponse:0', 'PreResult:1', 'PreDone:1']
    seen.length = 0
    await h.bytes()
    deepStrictEqual(seen, steps)
    plan = { far: () => ({ status: 403 }) }
    seen.length = gets.length = 0
    await refused(h.bytes())
    strictEqual(seen.filter((step) => step.startsWith('PreDone')).length, 1, seen.join(' '))
  })

  add('a link at an origin that the model declares is asked as the API is', async () => {
    const sdk = () => client(base, {}, { headers: { 'x-canary': CANARY } })
    current.point.links[0].origins = [far]
    const headers = { 'Idempotency-Key': 'mine', 'x-call': 'c1' }
    ok(FILE.equals(Buffer.from(await (await holding(sdk())).h.bytes(undefined, { headers }))))
    strictEqual(gets[0].headers['x-canary'], CANARY)
    strictEqual(gets[0].headers['x-call'], 'c1')
    strictEqual(gets[0].headers['idempotency-key'], undefined)
    strictEqual(gets[0].headers['accept-encoding'], 'identity')
    current.point.links[0].origins = ['https://files.example.test']
    await (await holding(sdk())).h.bytes()
    ok(!JSON.stringify(gets[1]).includes(CANARY))
  })

  add('a link relative to its answer is at the API, and asked so', async () => {
    plan = { link: (n) => ({ url: '/files/take?sig=' + signature(n) }) }
    const { h } = await holding(client(base, {}, { headers: { 'x-canary': CANARY } }))
    ok(FILE.equals(Buffer.from(await h.bytes({ range: { start: 0, length: SIZE } }))))
    deepStrictEqual([gets.length, own.length], [0, 1])
    strictEqual(own[0].headers['x-canary'], CANARY)
    strictEqual(own[0].headers.range, 'bytes=0-' + (SIZE - 1))
  })

  add('a link relative to the path of its answer is read there, each time', async () => {
    let answered = ''
    const taken: string[][] = []
    plan = { link: () => ({ url: 'take.bin' }), api: (req) => {
      const { pathname } = new URL(req.url, base)
      if (!pathname.endsWith('/take.bin')) {
        answered = pathname
        return undefined
      }
      taken.push([pathname, new URL('take.bin', base + answered).pathname])
      return file(req)
    } }
    const { ent, h } = await holding(client(base))
    const routed = current.point.parts.some((part: any) => String(part).startsWith('{'))
    if ('record' === current.kind && routed) {
      // What the operation answered says nothing of the route it was asked at.
      const err = await refused(h.bytes())
      strictEqual(err.code, 'binary_link_refused', err.message)
      strictEqual(asked.length, 0)
      ent.data({ ...ent.data(), ...needs(current.point).match })
    }
    if ('load' === current.kind) await ent.load(ent.match())
    ok(FILE.equals(Buffer.from(await h.bytes())))
    ok(FILE.equals(Buffer.from(await h.bytes())))
    strictEqual(taken.length, 2)
    taken.forEach(([at, expected]) => strictEqual(at, expected))
    // A record may come from a list, which has another URL: each read asks for its own link.
    strictEqual(asked.length - taken.length, { action: 2, load: 3, record: 0 }[current.kind])
  })

  add('a redirect back to the API from another origin gains nothing', async () => {
    plan = { far: (_req, n) => 1 === n ? { status: 302, headers: { location: base + '/files/back' } } : undefined }
    const { h } = await holding(client(base, {}, { headers: { 'x-canary': CANARY } }))
    ok(FILE.equals(Buffer.from(await h.bytes())))
    strictEqual(own.length, 1)
    deepStrictEqual(strange(own[0], ['referer']), [])
    ok(!JSON.stringify(own[0]).includes(CANARY))
    plan = { far: () => ({ status: 302, headers: { location: far.replace('localhost', '0.0.0.0') } }) }
    strictEqual((await refused((await holding(client(base))).h.bytes())).code, 'binary_redirect_refused')
  })

  add('a wrapper that adds a header to every request makes each leg fail', async () => {
    const adding: any = new BaseFeature()
    Object.assign(adding, { name: 'adding', active: true, init(ctx: any) {
      const inner = ctx.utility.fetcher
      ctx.utility.fetcher = (c: any, url: string, def: any) =>
        inner(c, url, { ...def, headers: { ...def.headers, 'x-added': CANARY } })
    } })
    const { h } = await holding(client(base, {}, { extend: [adding] }, { adding: { active: true } }))
    strictEqual((await refused(h.bytes())).code, 'binary_link_refused')
    strictEqual(gets.length, 0)
  })

  add('allow.method holds the request at the link', async () => {
    const method = String(current.point.method)
    if ('GET' === method) return
    const { h } = await holding(client(base, {}, { allow: { method: [method] } }))
    const err = await refused(h.bytes())
    strictEqual(err.code, 'spec_method_allow', err.message)
    strictEqual(gets.length, 0)
  })

  add('no failure shows the link, or what it states as a header', async () => {
    const ref = 'part-Kd83nQz1'
    plan = { link: () => ({ headers: { 'x-ref': ref } }), far: (req) => ({ status: 500,
      headers: { 'content-type': 'text/plain' }, body: 'no such object: ' + req.url + ' ' + req.headers['x-ref'] }) }
    const { h } = await holding(client(base, {}, {}, featured('retry') ? { retry: { active: false } } : {}))
    const ctrl: any = { explain: {} }
    const err = await refused(h.bytes(undefined, ctrl))
    ok(err.message.includes('no such object'), err.message)
    strictEqual(gets[0].headers['x-ref'], ref)
    for (const text of [quoted(err), JSON.stringify(ctrl.explain)]) {
      ok(!text.includes(signature(1)), text)
      ok(!text.includes('/files/take?sig'), text)
      ok(!text.includes(ref), text)
    }
  })

  add('a number that a link states is hidden only under a name that says it is a secret', async () => {
    const numbers = ['10485760', '1767139200.25', '4815162342']
    const [size, time, token] = numbers
    plan = { link: () => ({ headers: { 'x-size': size, 'x-time': time, 'x-token': token } }),
      far: () => ({ status: 500, headers: { 'content-type': 'text/plain' }, body: 'over ' + numbers.join(' ') }) }
    const { h } = await holding(client(base, {}, {}, unretried()))
    const { message } = await refused(h.bytes())
    deepStrictEqual(numbers.map((number) => message.includes(number)), [true, true, false], message)
  })

  add('a request that no answer comes to has no status of the link\'s', async () => {
    plan = { link: () => ({ url: 'http://localhost:1/files/take' }) }
    const err = await refused((await holding(client(base))).h.bytes())
    deepStrictEqual([err.status, gets.length], [-1, 0], err.message)
  })

  add('a call given up on after its answer sends no request for the file', async () => {
    const sent: string[] = []
    const stop = new AbortController()
    const stopping: any = Object.assign(new BaseFeature(), { name: 'stopping', active: true,
      PreResponse: () => stop.abort(new Error('changed my mind')) })
    const { h } = await holding(client(base, {}, { extend: [stopping], system: {
      fetch: (url: string, { signal, ...def }: any) => { sent.push(url); return fetch(url, def) },
    } }))
    sent.length = 0
    strictEqual((await refused(h.bytes(undefined, { signal: stop.signal }))).code, 'request_aborted')
    ok(sent.every((url) => !url.startsWith(far)), sent.join(' '))
  })

  add('a link that opens an upload session is not the slot\'s', async () => {
    const [fact] = current.point.links
    current.point.links = [{ ...fact, url: 'link.part', session: { dialect: 'offset' } }, fact]
    const { h } = await holding(client(base))
    plan = { api: () => {
      const said = handed({ ...current.point, links: [fact] }, link(++links))
      return { ...said, body: said.body.replace('"link":{', '"link":{"part":"' + far + '/part",') }
    } }
    ok(FILE.equals(Buffer.from(await h.bytes())))
    deepStrictEqual(gets.map((req) => req.url), ['/files/take?sig=' + signature(1)])
  }, { kinds: ASKING })



  const filed = () => current.entity + '.load' + ('' === current.slot ? '' : ':' + current.slot)
  const linking = () => {
    const action = current.point.select?.$action
    return current.entity + '.' + current.op + (null == action ? '' : ':' + action)
  }

  add('nothing that the client or its features add to a request reaches a bare leg', async () => {
    const feature = turnedOn({}, ['audit', 'cache', 'clienttrack', 'cost', 'debug', 'hmac', 'idempotency',
      'metrics', 'ratelimit', 'retry', 'secrets', 'telemetry', 'timeout'])
    const sdk = client(base, {}, held(), feature)
    const { h } = await holding(sdk)
    ok(FILE.equals(Buffer.from(await h.bytes())))
    strictEqual(gets.length, 1)
    deepStrictEqual([strange(gets[0]), carries(gets[0])], [[], []])
    ok('record' === current.kind || carries(asked[0]).includes(CANARY))
    ok(!kept(sdk).includes(signature(1)), kept(sdk))
    // An origin the model declares is the API's: the same call is sent what the API is.
    current.point.links[0].origins = [far]
    ok(FILE.equals(Buffer.from(await (await holding(client(base, {}, held(), feature))).h.bytes())))
    if ('record' !== current.kind) {
      const api = asked[asked.length - 1]
      deepStrictEqual(carries(gets[1]), carries(api))
      const name = CONFIG.schemes?.[0]?.hmac?.header
      strictEqual(null == gets[1].headers[name], null == api.headers[name])
    }
  })


  if (featured('secrets') && AUTH && undefined !== keyed({})) {
    add('a refusal at another origin buys no token', async () => {
      const token = { headers: { 'content-type': 'application/json' },
        body: '{"access_token":"' + SECRETS[2] + '"}' }
      plan = { api: (req) => '/token' === req.url ? token : undefined, far: () => ({ status: 403 }) }
      const { h } = await holding(client(base, {}, keyed(held({ refresh: 'cred-w8Vz4Cs6' })), turnedOn({ secrets: {
        exchange: { active: true, url: base + '/token', statuses: [401, 403] },
      } })))
      const bought = () => asked.filter((req) => '/token' === req.url).length
      strictEqual((await refused(h.bytes())).code, 'binary_link_expired')
      deepStrictEqual([bought(), asked.length], 'record' === current.kind ? [0, 0] : [0, 2])
      if ('record' !== current.kind) {
        // The API's own refusal buys one, which goes to the API alone.
        plan = { api: (req, n) => '/token' === req.url ? token : 3 === n ? { status: 403 } : undefined }
        await h.bytes()
        deepStrictEqual([bought(), asked.length], [1, 5])
      }
      gets.forEach((req) => deepStrictEqual([strange(req), carries(req)], [[], []]))
    })

    add('a link\'s own credential is sent as it states it, and its refusal buys no token', async () => {
      const token = { headers: { 'content-type': 'application/json' },
        body: '{"access_token":"' + SECRETS[2] + '"}' }
      const sdk = client(base, {}, keyed(held({ refresh: 'cred-w8Vz4Cs6' })), turnedOn({ secrets: {
        exchange: { active: true, url: base + '/token', statuses: [401, 403] },
      } }))
      // Where the client's own credential goes, a link's may as well.
      plan = { api: () => ({ headers: { 'content-type': 'application/json' }, body: '{}' }) }
      await sdk.direct({ path: '/take' })
      const [sent] = asked
      const theirs = (text: string) =>
        [basic, SECRETS[0], SECRETS[1]].reduce((at, secret) => at.replaceAll(secret, 'cred-x9Kd2Lm5'), text)
      const headers = Object.fromEntries(Object.entries(sent.headers)
        .map(([name, value]) => [name, String(value), theirs(String(value))])
        .filter(([, value, stated]) => value !== stated).map(([name, , stated]) => [name, stated]))
      ok(theirs(sent.url) !== sent.url || 0 < Object.keys(headers).length)
      const taken = () => asked.filter((req) => req.url.startsWith('/take'))
      plan = { link: () => ({ url: base + theirs(sent.url), headers }), api: (req) => '/token' === req.url ? token :
        req.url.startsWith('/take') ? { status: 401 } : undefined }
      const { h } = await holding(sdk)
      asked.length = 0
      strictEqual((await refused(h.bytes())).code, 'binary_link_expired')
      deepStrictEqual([asked.filter((req) => '/token' === req.url).length, taken().length],
        [0, 'record' === current.kind ? 1 : 2])
      for (const req of taken()) {
        strictEqual(req.url, theirs(sent.url))
        Object.keys(headers).forEach((name) => strictEqual(req.headers[name], headers[name]))
        deepStrictEqual(carries(req).filter((secret) => CANARY !== secret), [])
      }
    })
  }

  if (featured('retry')) {
    const quick = { delay: { min: 1, max: 2 } }

    add('a file\'s request is tried again as any is, and a refused link never', async () => {
      plan = { far: (_req, n) => 1 === n ? { status: 503 } : undefined }
      const { h } = await holding(client(base, {}, {}, turnedOn({ retry: quick })))
      ok(FILE.equals(Buffer.from(await h.bytes())))
      deepStrictEqual([asked.length, gets.length], [asks(), 2])
      const adding: any = Object.assign(new BaseFeature(), { name: 'adding', active: true, init(ctx: any) {
        const inner = ctx.utility.fetcher
        ctx.utility.fetcher = (c: any, url: string, def: any) =>
          inner(c, url, { ...def, headers: { ...def.headers, 'x-added': CANARY } })
      } })
      const sdk = client(base, {}, { extend: [adding] }, { ...turnedOn({ retry: quick }), adding: { active: true } })
      strictEqual((await refused((await holding(sdk)).h.bytes())).code, 'binary_link_refused')
      strictEqual(sdk._retry?.attempts ?? 0, 0)
    })
  }

  if (featured('timeout')) {
    add('the deadline holds the request for a link, and not the file', async () => {
      const opts = turnedOn({ timeout: { ms: 150 } })
      plan = { far: (req) => ({ ...file(req), wait: 400 }) }
      ok(FILE.equals(Buffer.from(await (await holding(client(base, {}, {}, opts))).h.bytes())))
      if ('record' !== current.kind) {
        plan = { api: () => ({ ...handed(current.point, link(1)), wait: 400 }) }
        const err = await refused((await holding(client(base, {}, {}, opts))).h.bytes())
        deepStrictEqual([err.code, gets.length], ['timeout', 1])
      }
    })
  }

  if (featured('metrics') && featured('audit')) {
    add('a call is counted once, as the slot\'s own operation, by a link', async () => {
      const sdk = client(base, {}, {}, turnedOn({ metrics: {}, audit: {} }))
      const { h } = await holding(sdk)
      const before = { ops: Object.keys(sdk._metrics.ops), records: sdk._audit.records.length }
      await h.bytes()
      deepStrictEqual(Object.keys(sdk._metrics.ops).filter((key) => !before.ops.includes(key)), [filed()])
      const { count, ok: right, bytes, via } = sdk._metrics.ops[filed()]
      deepStrictEqual({ count, right, bytes, via },
        { count: 1, right: 1, bytes: { read: SIZE, written: 0 }, via: { link: 1 } })
      strictEqual(sdk._audit.records.length, before.records + 1)
      const { entity, op, action, slot, via: by, bytes: moved, outcome, status } = sdk._audit.records.at(-1)
      deepStrictEqual({ entity, op, action, slot, by, moved, outcome, status }, { entity: current.entity,
        op: 'load', action: current.slot || undefined, slot: current.slot, by: 'link', moved: SIZE,
        outcome: 'ok', status: 200 })
      plan = { far: () => ({ status: 410 }) }
      await refused(h.bytes())
      strictEqual(sdk._metrics.ops[filed()].err, 1)
      deepStrictEqual([sdk._audit.records.length, sdk._audit.records.at(-1).outcome, sdk._audit.records.at(-1).status],
        [before.records + 2, 'error', 410])
    })
  }

  if (featured('cost')) {
    add('a call is priced by what it asks of the API, and the file is not', async () => {
      const sdk = client(base, {}, {}, turnedOn({ cost: { unit: 1 } }))
      const { h } = await holding(sdk)
      const before = { ...sdk._cost.total }
      await h.bytes()
      deepStrictEqual([sdk._cost.total.attempts - before.attempts, sdk._cost.total.amount - before.amount],
        [asks(), asks()])
      deepStrictEqual(sdk._cost.ops[filed()], { calls: 1, amount: asks() })
      if ('load' === current.kind) {
        await h.bytes()
        strictEqual(sdk._cost.total.attempts - before.attempts, 1, 'a link in hand asks nothing')
      }
    })
  }

  if (featured('cost')) {
    add('a price that the file\'s answer states counts where the model makes its origin the API\'s', async () => {
      const opts = turnedOn({ cost: { unit: 1, header: 'x-price', price: 1 } })
      plan = { far: (req) => file(req, { 'x-price': '3' }) }
      for (const [origins, amount] of [[[far], 3], [undefined, 0]] as [any, number][]) {
        current.point.links[0].origins = origins
        const sdk = client(base, {}, {}, opts)
        const { h } = await holding(sdk)
        const before = sdk._cost.total.amount
        await h.bytes()
        strictEqual(sdk._cost.total.amount - before, asks() + amount)
      }
    })
  }

  if (featured('rbac')) {
    add('the rules of the slot\'s own operation hold the call, and those of the link\'s', async () => {
      const both = { [filed()]: 'file.read', [linking()]: 'link.read' }
      for (const [rules, permissions, missing] of [
        [both, ['file.read', 'link.read'], undefined],
        [both, ['link.read'], 'file.read'],
        [both, ['file.read'], 'link.read'],
        [{ [filed()]: 'file.read' }, ['file.read'], undefined],
        [{ [filed()]: 'file.read' }, [], 'file.read'],
        [{ [linking()]: 'link.read' }, ['link.read'], undefined],
        [{ [linking()]: 'link.read' }, [], 'link.read'],
      ] as [any, string[], string | undefined][]) {
        // What a record comes from is the operation itself, which its own rule holds.
        if ('record' === current.kind && 'link.read' === missing) continue
        const { h } = await holding(client(base, {}, {}, turnedOn({ rbac: { rules, permissions, deny: false } })))
        asked.length = gets.length = 0
        if (null == missing) {
          ok(FILE.equals(Buffer.from(await h.bytes())))
          continue
        }
        const err = await refused(h.bytes())
        strictEqual(err.code, 'rbac_denied')
        ok(err.message.includes('"' + missing + '"'), err.message)
        strictEqual(asked.length + gets.length, 0)
      }
      // A plain call of the operation is held by its own rule alone.
      const sdk = client(base, {}, {}, turnedOn({ rbac: { rules: both, permissions: ['link.read'], deny: false } }))
      await sdk[current.accessor]()[current.op](needs(current.point).data)
      deepStrictEqual([sdk._rbac.allowed, sdk._rbac.denied, sdk._rbac.last.required], [1, 0, 'link.read'])
    })

    add('under deny, the slot\'s own operation and the link\'s each need a rule', () =>
      policed([filed(), linking()], ruled, 'rbac_denied', (h) => h.bytes()))
  }

  add('allow.op names the slot\'s own operation and the link\'s, or refuses', () =>
    policed([filed(), linking()], allowing, 'point_op_allow', (h) => h.bytes()))

  // The API answers a key it has seen as it did before.
  add('a link asked for again goes under a key of its own', async () => {
    const answers: Record<string, Said> = {}
    const honours = (req: Arrived) => {
      const key = String(req.headers['idempotency-key'])
      return answers[key] = answers[key] ?? handed(current.point, link(++links))
    }
    const { h } = await holding(client(base, {}, {}, turnedOn({ idempotency: {} })))
    const keyedByFeature = featured('idempotency') && 'GET' !== current.point.method
    for (const ctrl of [undefined, { headers: { 'Idempotency-Key': 'mine' } }]) {
      const first = links + 1
      plan = { api: honours, far: (req) => req.url.endsWith(signature(first)) ? { status: 403 } : undefined }
      asked.length = gets.length = 0
      if (null == ctrl && !keyedByFeature) continue
      ok(FILE.equals(Buffer.from(await h.bytes(undefined, ctrl))))
      const keys = asked.map((req) => req.headers['idempotency-key'])
      strictEqual(new Set(keys).size, 2, String(keys))
      ok(keys.every((key) => 'string' === typeof key))
      gets.forEach((req) => deepStrictEqual(strange(req), []))
    }
  }, { kinds: ['action'] })

  if (featured('validate')) {
    add('a call that passes args is checked as its operation is', async () => {
      const { h } = await holding(client(base, {}, {}, turnedOn({ validate: { response: true } })))
      ok(FILE.equals(Buffer.from(await h.bytes())))
      strictEqual(asked.length, asks())
      const text = (CONFIG.entity[current.entity].fields || []).find((field: any) =>
        '`$STRING`' === field.type && !(field.name in needs(current.point).match))?.name
      if ('action' === current.kind && 'GET' !== current.point.method && null != text) {
        await h.bytes({ args: { [text]: 'high' } })
        ok(String(asked[1].body).includes('high'))
        strictEqual((await refused(h.bytes({ args: { [text]: 7 } }))).code, 'validate_failed')
        strictEqual(asked.length, 2)
      }
    })
  }

  if (featured('proxy')) {
    add('a proxy is sent its own header with a leg, and nothing else', async () => {
      const seen: Arrived[] = []
      const hop = await listen('127.0.0.1', (req) => {
        seen.push(req)
        return req.url.startsWith(far) ? file(req) : handed(current.point, link(++links))
      })
      try {
        const at = 'http://puser:pw-e2Hc7Dv5@127.0.0.1:' + (hop.address() as AddressInfo).port
        // A transport that reads the definition's proxy, as one over http sends it.
        const through = async (url: string, { proxy, ...def }: any) => {
          if (null == proxy) return fetch(url, def)
          const { origin, username, password } = new URL(proxy)
          return proxied(origin, url, { ...def, headers: { ...def.headers, 'proxy-authorization':
            'Basic ' + Buffer.from(username + ':' + password).toString('base64') } })
        }
        const { h } = await holding(client(base, {}, held({ system: { fetch: through } }),
          turnedOn({ proxy: { url: at } })))
        seen.length = 0
        ok(FILE.equals(Buffer.from(await h.bytes())))
        const leg = seen[seen.length - 1]
        ok(leg.url.startsWith(far))
        ok(null != leg.headers['proxy-authorization'])
        deepStrictEqual([strange(leg, ['proxy-authorization']), carries(leg), gets.length], [[], [], 0])
      }
      finally {
        hop.closeAllConnections?.()
        await new Promise((resolve) => hop.close(resolve))
      }
    })
  }

  add('nothing that a call records or logs shows the link', async () => {
    const lines: any[] = []
    const line = (rec: any) => { lines.push(rec) }
    const logger = Object.fromEntries(['trace', 'debug', 'info', 'warn', 'error', 'fatal']
      .map((name) => [name, line]))
    const sdk = client(base, {}, held(), turnedOn({ log: { logger }, debug: {}, telemetry: {}, audit: {} }))
    const { h } = await holding(sdk)
    await h.bytes()
    plan = { far: () => ({ status: 410 }) }
    await refused(h.bytes())
    const text = JSON.stringify(lines) + kept(sdk)
    ok(!featured('log') || 0 < lines.length)
    for (let n = 1; n <= links; n++) {
      ok(!text.includes(signature(n)), text)
    }
  })


  // Test mode: no listener. The mock hands the links out, and answers the file.
  const offline = (net?: any, record: any = {}) => (ProjectNameSDK as any).test({
    ...(null == net ? {} : { net }),
    entity: { [current.entity]: { p1: { ...needs(current.point).match, ...record } } },
    binary: { [current.entity]: { p1: { [current.slot || '$body']: {
      data: new Uint8Array(FILE), type: media() } } } },
  }, atPath({ feature: { binary: { active: true } } }))
  const seeded = { id: 'p1' }

  add('in test mode the seeded slot is read by a link to no real host', async () => {
    const sdk = offline()
    const { h } = await holding(sdk, current, seeded)
    ok(FILE.equals(Buffer.from(await h.bytes())))
    strictEqual(h.info().size, SIZE)
    ok(FILE.subarray(-9).equals(Buffer.from(await h.bytes({ range: { last: 9 } }))))
    const { url, method, expires } = await h.link('read')
    ok(/^https:\/\/[^/]+\.invalid\//.test(url), url)
    ok('GET' === method && Date.now() < Date.parse(expires), method + ' ' + expires)
    ok(FILE.equals(Buffer.from(await sdk.binary.link(url).bytes())))
    // Signed for the one slot, until the one time.
    for (const other of [url.replace('/p1/', '/p2/'), url.replace('expires=', 'expires=9')]) {
      const err = await refused(sdk.binary.link(other).bytes())
      deepStrictEqual([err.code, err.status], ['binary_link_expired', 403])
    }
    strictEqual(asked.length + gets.length, 0)
  })

  add('in test mode a link ends as a real one does', async () => {
    const sdk = offline()
    const { h } = await holding(sdk, current, seeded)
    const { url } = await h.link('read')
    mock.timers.enable({ apis: ['Date'], now: Date.now() + 86400000 })
    try {
      const err = await refused(sdk.binary.link(url).bytes())
      deepStrictEqual([err.code, err.status], ['binary_link_expired', 403])
      if ('record' === current.kind) {
        strictEqual((await refused(h.bytes())).code, 'binary_link_expired')
      }
      else {
        ok(FILE.equals(Buffer.from(await h.bytes())), 'another is asked for')
      }
    }
    finally {
      mock.timers.reset()
    }
  })

  add('in test mode a plain call answers the link as data, its end as the model names it', async () => {
    const [fact] = current.point.links
    for (const [expires, kind] of [['link.until', 'string'], ['link.expires_in', 'number']]) {
      current.point.links = [{ ...fact, expires }]
      const ent = await offline()[current.accessor]()[current.op]({ ...needs(current.point).data, ...seeded })
      const { href: url, until, expires_in: lasting } = (Array.isArray(ent) ? ent[0] : ent).data().link
      ok(/^https:\/\/[^/]+\.invalid\//.test(url), url)
      strictEqual(typeof ('string' === kind ? until : lasting), kind)
      ok('string' === kind || (0 < lasting && lasting <= 86400), String(lasting))
    }
    // A slot that holds nothing has no link in a record that is not an answer to an action.
    const sdk = (ProjectNameSDK as any).test({
      entity: { [current.entity]: { p1: needs(current.point).match } } }, atPath({}))
    const ent = await sdk[current.accessor]()[current.op]({ ...needs(current.point).data, ...seeded })
    strictEqual(null == (Array.isArray(ent) ? ent[0] : ent).data().link, 'action' !== current.kind)
  })

  add('in test mode a record keeps the URL it states, where the slot is read', async () => {
    const url = 'https://files.example.test/take.bin'
    const { h } = await holding(offline(undefined, { link: { href: url } }))
    strictEqual((await h.link('read')).url, url)
    ok(FILE.equals(Buffer.from(await h.bytes())))
  }, { kinds: ['load'] })

  if (has('fs') && has('resume')) {
    add('in test mode a file cut short goes on by its link', async () => {
      const { h } = await holding(offline({ body: { cut: { after: 1000 } } }), current, seeded)
      ok(FILE.equals(Fs.readFileSync((await saved(h)).path)))
    })
  }

  for (const slot of READS) {
    test(label(slot) + ': bytes() goes by the link that the model states', async () => {
      await driven(slot, undefined, async () => {
        plan = { link: () => ({ until: inFuture(3600000), method: 'GET', headers: { 'x-ref': 'r1' },
          digest: SHA256.toString('hex') }) }
        const { h } = await holding(client(base, {}, { headers: { 'x-canary': CANARY } }))
        ok(FILE.equals(Buffer.from(await h.bytes())))
        deepStrictEqual([asked.length, gets.length], [asks(), 1])
        const { headers = {} } = slot.point.links[0]
        deepStrictEqual(strange(gets[0], 'string' === typeof headers ? ['x-ref'] : Object.keys(headers)), [])
      })
    })
  }

  drive(READS, CASES)


  // What the request that carries a file states of it.
  const SENT = ['content-length', 'content-type', 'transfer-encoding']
  const KEEPS: Case[] = []
  const put = (name: string, run: () => Promise<void>, over: Partial<Case> = {}) =>
    KEEPS.push({ name, run, kinds: ALL, ...over })
  const flowing = () => new Blob([new Uint8Array(FILE)]).stream()
  const onDisk = (name = 'take.wav') => {
    const path = Path.join(tmpdir(), name)
    Fs.writeFileSync(path, FILE)
    return path
  }
  const cleared = () => { links = asked.length = own.length = gets.length = 0 }
  const last = (reqs: Arrived[]) => reqs[reqs.length - 1]
  const unretried = () => featured('retry') ? { retry: { active: false } } : {}


  put('each thing that holds a file is sent as it is, and nothing of the API goes with it', async () => {
    const sdk = client(base, {}, { headers: { 'x-canary': CANARY, cookie: 'sid=' + CANARY } })
    const { ent, h } = await holding(sdk)
    const held = JSON.stringify(ent.data())
    const typed = { type: 'audio/x-take' }
    const given: { source: any, type?: string, unsized?: boolean }[] = [
      { source: new Uint8Array(FILE) },
      { source: new Blob([new Uint8Array(FILE)], typed), ...typed },
      { source: sdk.binary.bytes(FILE, typed), ...typed },
      { source: flowing() },
      ...(has('fs') ? [{ source: sdk.binary.path(onDisk()) }] : []),
      ...(has('stream') ? [{ source: sdk.binary.stream(flowing(), { size: SIZE }) },
        { source: sdk.binary.stream(flowing()), unsized: true }] : []),
    ]
    for (const { source, type = 'audio/wav', unsized } of given) {
      strictEqual(await h.put(source), ent)
      const req = last(gets)
      deepStrictEqual([req.method, req.headers['content-type'], req.headers['content-length']],
        ['PUT', type, unsized ? undefined : String(SIZE)])
      ok(FILE.equals(req.body))
      deepStrictEqual(h.info(), { status: 200, size: SIZE, etag: ETAG })
    }
    for (const text of ['héllo', '']) {
      await h.put(text)
      deepStrictEqual([last(gets).body.toString(), last(gets).headers['content-length']],
        [text, String(Buffer.byteLength(text))])
    }
    const calls = given.length + 2
    deepStrictEqual([asked.length, gets.length],
      [{ action: calls, load: 1, record: 0 }[current.kind], calls])
    'load' === current.kind ? ok(held !== JSON.stringify(ent.data()), 'the record is the answer') :
      strictEqual(JSON.stringify(ent.data()), held, 'the record is untouched')
    gets.forEach((req) => deepStrictEqual([strange(req, SENT), carries(req),
      'identity' === req.headers['accept-encoding']], [[], [], false]))
  })

  put('what is no file, or was sent before, is refused before a link is asked for', async () => {
    const sdk = client(base, {}, { limit: { buffer: 1000 } })
    const { h } = await holding(sdk)
    for (const source of [undefined, null, 7, {}, new Map()]) {
      strictEqual((await refused(h.put(source))).code, 'binary_source_refused')
    }
    strictEqual((await refused(h.put(flowing()))).code, 'binary_too_large')
    strictEqual((await refused(h.put(FILE, { digest: 'sha-256' }))).code, 'binary_link_refused')
    if (has('stream')) {
      const once = sdk.binary.stream(flowing())
      for await (const _chunk of once.open(sdk._rootctx)) { }
      strictEqual((await refused(h.put(once))).code, 'binary_source_spent')
    }
    strictEqual(asked.length + gets.length, 0)
  })

  put('a condition goes to the API', async () => {
    const { h } = await holding(client(base))
    const opts = { ifMatch: '"r1"' }
    if ('record' === current.kind) {
      strictEqual((await refused(h.put(FILE, opts))).code, 'binary_link_refused')
      strictEqual(asked.length + gets.length, 0)
      return
    }
    await h.put(FILE, opts)
    strictEqual(asked[0].headers['if-match'], '"r1"')
    deepStrictEqual(strange(gets[0], SENT), [])
  })

  put('the file\'s type is the link\'s to state, then the model\'s, the source\'s, and the slot\'s', async () => {
    const [fact] = current.point.links
    const typed = new Blob([new Uint8Array(FILE)], { type: 'audio/x-take' })
    const fixed = { headers: { 'Content-Type': 'audio/fixed', 'x-kind': 'take' } }
    for (const [stated, send, media, source, type] of [
      [{ 'Content-Type': 'audio/stated' }, fixed, 'audio/wav', typed, 'audio/stated'],
      [undefined, fixed, 'audio/wav', typed, 'audio/fixed'],
      [undefined, undefined, 'audio/wav', typed, 'audio/x-take'],
      [undefined, undefined, 'audio/wav', FILE, 'audio/wav'],
      [undefined, undefined, 'audio/*', FILE, 'application/octet-stream'],
      [undefined, undefined, undefined, FILE, 'application/octet-stream'],
    ] as [any, any, any, any, string][]) {
      Object.assign(fact, { send, media })
      plan = { link: () => ({ headers: stated }) }
      await (await holding(client(base))).h.put(source)
      const { headers } = last(gets)
      deepStrictEqual([headers['content-type'], headers['x-kind']], [type, send?.headers['x-kind']])
    }
  })

  put('the length sent is the file\'s own, whatever the link states', async () => {
    for (const length of [SIZE, 9]) {
      plan = { link: () => ({ headers: { 'Content-Length': String(length) } }) }
      await (await holding(client(base))).h.put(FILE)
      deepStrictEqual([last(gets).headers['content-length'], FILE.equals(last(gets).body)], [String(SIZE), true])
    }
  })

  put('the method is the link\'s to state, then the model\'s, and is one that writes', async () => {
    const [fact] = current.point.links
    for (const [method, send, expected] of [
      [undefined, undefined, 'PUT'], ['post', { method: 'PATCH' }, 'POST'], [undefined, { method: 'PATCH' }, 'PATCH'],
    ] as [any, any, string][]) {
      Object.assign(fact, { send })
      plan = { link: () => ({ method }) }
      await (await holding(client(base))).h.put(FILE)
      strictEqual(last(gets).method, expected)
      ok(FILE.equals(last(gets).body))
    }
    gets.length = 0
    for (const method of ['GET', 'DELETE', 'CONNECT']) {
      plan = { link: () => ({ method }) }
      const err = await refused((await holding(client(base))).h.put(FILE))
      strictEqual(err.code, 'binary_link_refused', err.message)
    }
    strictEqual(gets.length, 0)
  })

  put('a link that states form fields takes the file after them, in a form', async () => {
    const [fact] = current.point.links
    const sdk = client(base)
    const sources: [any, string, boolean?][] = [
      [FILE, 'audio/wav'],
      [new Blob([new Uint8Array(FILE)], { type: 'audio/x-take' }), 'audio/x-take'],
      ...(has('fs') ? [[sdk.binary.path(onDisk()), 'audio/wav']] : []) as any,
      ...(has('stream') ? [[sdk.binary.stream(flowing()), 'audio/wav', true]] : []) as any,
    ]
    for (const [send, name] of [[undefined, 'file'], [{ file: 'content' }, 'content']] as [any, string][]) {
      Object.assign(fact, { send })
      for (const [source, type, unsized] of sources) {
        if (source.spent) continue
        plan = { link: () => ({ fields: { key: 'take/1', [name]: 'left out', policy: 'cG9saWN5', size: 7 },
          headers: { 'Content-Type': 'text/plain' } }) }
        const seen: any[] = []
        const { h } = await holding(sdk)
        await h.put(source, undefined, { progress: (p: any) => seen.push(p) })
        const req = last(gets)
        deepStrictEqual([req.method, strange(req, SENT)], ['POST', []])
        strictEqual(req.headers['content-length'], unsized ? undefined : String(req.body.byteLength))
        const parts = formParts(req)
        deepStrictEqual(parts.map((part) => part.name), ['key', 'policy', 'size', name])
        deepStrictEqual(parts.slice(0, 3).map(({ body }) => body.toString()), ['take/1', 'cG9saWN5', '7'])
        ok(FILE.equals(parts[3].body))
        strictEqual(parts[3].type, type)
        // The bytes of the file, not of the form around it.
        strictEqual(h.info().size, SIZE)
        strictEqual(seen[seen.length - 1].count, SIZE)
      }
    }
    // A form of the file alone.
    plan = {}
    await (await holding(sdk)).h.put(FILE)
    deepStrictEqual([last(gets).method, formParts(last(gets)).map((part) => part.name)], ['POST', ['content']])
    // No field, and no name for the file: no form.
    Object.assign(fact, { send: undefined })
    plan = { link: () => ({ fields: {} }) }
    await (await holding(sdk)).h.put(FILE)
    deepStrictEqual([last(gets).method, FILE.equals(last(gets).body)], ['PUT', true])
  }, { form: true })

  put('a link just given takes the file, whatever end it states', async () => {
    for (const until of [inFuture(30000), inFuture(-30000), 1]) {
      cleared()
      plan = { link: () => ({ until }) }
      await (await holding(client(base))).h.put(FILE)
      ok(FILE.equals(gets[0].body))
      deepStrictEqual([asked.length, gets.length], [asks(), 1], String(until))
    }
  })

  put('a record\'s link that is not known to be fresh is asked for again before a stream is read', async () => {
    for (const [expires, first] of [['link.until', 30000], ['header:x-until', 3600000]] as [string, number][]) {
      cleared()
      current.point.links[0].expires = expires
      plan = { link: (n) => ({ until: inFuture(1 === n ? first : 3600000) }) }
      const sdk = client(base)
      const { ent, h } = handle(sdk, current)
      await ent.load(ent.match())
      await h.put(has('stream') ? sdk.binary.stream(flowing()) : FILE)
      ok(FILE.equals(gets[0].body))
      deepStrictEqual([asked.length, sigs()], [2, '2'], expires)
    }
  }, { kinds: ['load'] })

  put('a link refused once is asked for again, and the file sent by the next', async () => {
    const sdk = client(base)
    for (const source of [FILE, ...(has('fs') ? [sdk.binary.path(onDisk())] : [])]) {
      cleared()
      plan = { far: (_req, n) => 1 === n ? { status: 403, body: 'expired' } : undefined }
      const seen: any[] = []
      const { h } = await holding(sdk)
      await h.put(source, undefined, { progress: (p: any) => seen.push(p) })
      deepStrictEqual([asked.length, sigs()], [2, '1,2'])
      gets.forEach((req) => ok(FILE.equals(req.body)))
      const { count, total, attempt, direction } = seen[seen.length - 1]
      deepStrictEqual({ count, total, attempt, direction },
        { count: SIZE, total: SIZE, attempt: 2, direction: 'write' })
      strictEqual(h.info().size, SIZE)
    }
  }, { kinds: ASKING })

  if (has('stream')) {
    put('a stream that a refused link has read is not sent again', async () => {
      plan = { far: () => ({ status: 403 }) }
      const sdk = client(base)
      const { h } = await holding(sdk)
      const err = await refused(h.put(sdk.binary.stream(flowing())))
      deepStrictEqual([err.code, err.status], ['binary_link_expired', 403])
      deepStrictEqual([asked.length, gets.length], [asks(), 1])
    })

    put('a stream that no request came to read is let go', async () => {
      let stopped = 0
      const open = () => new ReadableStream({ pull: () => undefined, cancel: () => { stopped++ } })
      const sdk = client(base, {}, {}, unretried())
      plan = { link: () => ({ method: 'GET' }) }
      const { h } = await holding(sdk)
      await refused(h.put(sdk.binary.stream(open())))
      plan = { api: () => ({ status: 500 }) }
      if ('record' !== current.kind) await refused(h.put(sdk.binary.stream(open())))
      deepStrictEqual([stopped, gets.length], ['record' === current.kind ? 1 : 2, 0])
    })

    put('a source that fails as it is sent fails the call with its own error', async () => {
      // A transport may say only that it failed.
      const vague = (url: any, def: any) => fetch(url, def).catch(() => { throw new TypeError('fetch failed') })
      for (const system of [{}, { fetch: vague }]) {
        const sdk = client(base, {}, { system }, unretried())
        const { h } = await holding(sdk)
        const failing = new ReadableStream({ start: (c) => { c.enqueue(new Uint8Array(9)) },
          pull: (c) => { c.error(new Error('the tape broke')) } })
        const broken = await refused(h.put(sdk.binary.stream(failing)))
        deepStrictEqual([broken.code, broken.cause?.message], ['binary_source_refused', 'the tape broke'])
        const short = await refused(h.put(sdk.binary.stream(flowing(), { size: SIZE + 9 })))
        deepStrictEqual([short.code, short.status], ['binary_source_refused', -1], short.message)
      }
    })
  }

  if (has('fs')) {
    put('a file that a request left half read is closed', async () => {
      const system = { fetch: async (url: any, def: any) => {
        if (!String(url).startsWith(far)) return fetch(url, def)
        await def.body.getReader().read()
        return new Response('')
      } }
      const sdk = client(base, {}, { system })
      const { h } = await holding(sdk)
      const path = onDisk()
      Fs.writeFileSync(path, Buffer.alloc(1 << 20))
      const source = sdk.binary.path(path)
      const open = source.open.bind(source)
      let closed = 0
      source.open = (ctx: any) => {
        const chunks = open(ctx)[Symbol.asyncIterator]()
        const end = chunks.return.bind(chunks)
        chunks.return = (value: any) => { closed++; return end(value) }
        return chunks
      }
      await h.put(source)
      strictEqual(closed, 1)
    })
  }

  put('a second refusal fails with the far end\'s status', async () => {
    for (const status of [401, 403, 410, 400, 404, 409]) {
      cleared()
      plan = { far: () => ({ status, headers: { 'content-type': 'application/json' },
        body: '{"id":"stranger","reason":"not today"}' }) }
      const { ent, h } = await holding(client(base))
      const err = await refused(h.put(FILE))
      strictEqual(err.code, [401, 403, 410].includes(status) ? 'binary_link_expired' : 'binary_link_failed')
      strictEqual(err.status, status)
      ok(err.message.includes('not today'), err.message)
      ok(!JSON.stringify(ent.data()).includes('stranger'))
      deepStrictEqual([asked.length, gets.length], 'record' === current.kind ? [0, 1] : [2, 2])
    }
  })

  put('an answer that another link would not change is final, as is the last of the attempts', async () => {
    for (const [status, opts] of [[413, {}], [416, {}], [429, {}], [500, {}], [302, {}], [403, { attempts: 1 }]] as
      [number, any][]) {
      cleared()
      plan = { far: () => ({ status }) }
      const { h } = await holding(client(base, opts, {}, unretried()))
      const err = await refused(h.put(FILE))
      deepStrictEqual([err.code, err.status],
        [403 === status ? 'binary_link_expired' : 'binary_link_failed', status])
      ok(403 === status || err.message.includes('written'), err.message)
      deepStrictEqual([asked.length, gets.length], [asks(), 1])
    }
  })

  put('a far end that does not answer is given up on', async () => {
    plan = { far: () => ({ wait: 1000 }) }
    const sdk = client(base, { connect: 200, idle: 200 }, {}, unretried())
    const { h } = await holding(sdk)
    const given = [FILE, ...(has('fs') ? [sdk.binary.path(onDisk())] : [])]
    for (const source of given) {
      const err = await refused(h.put(source))
      deepStrictEqual([err.code, err.status], ['timeout', -1])
    }
    strictEqual(asked.length, asks() * given.length)
  })

  put('any answer that says the file is there is one', async () => {
    for (const status of [200, 201, 202, 204]) {
      plan = { far: () => ({ status, headers: { etag: ETAG } }) }
      const { h } = await holding(client(base))
      await h.put(FILE)
      deepStrictEqual(h.info(), { status, size: SIZE, etag: ETAG })
    }
  })

  put('an answer with no link in it fails, and says where one was looked for', async () => {
    plan = { link: () => ({ url: undefined }) }
    const { h } = await holding(client(base))
    const err = await refused(h.put(FILE))
    strictEqual(err.code, 'binary_link_missing')
    ok(err.message.includes('link.href') && err.message.includes('written'), err.message)
    deepStrictEqual([asked.length, gets.length], [asks(), 0])
  })

  put('a link that a file does not go by is refused before a request there', async () => {
    const at = far.slice('http://'.length)
    for (const [why, over, opts] of [
      ['leaves http', { url: 'ftp://' + at + '/take' }],
      ['holds a user name', { url: 'http://user:pw@' + at + '/take' }],
      ['is at a host that hosts does not name', {}, { hosts: ['files.example.test'] }],
      ['is past http', { url: far.replace('localhost', '0.0.0.0') + '/take' }],
    ] as [string, Link, any][]) {
      cleared()
      plan = { link: () => over }
      const { h } = await holding(client(base, opts))
      const err = await refused(h.put(FILE))
      strictEqual(err.code, 'binary_link_refused', why + ': ' + err.message)
      deepStrictEqual([asked.length, gets.length], [asks(), 0], why)
    }
    plan = {}
    await (await holding(client(base, { hosts: ['localhost'] }))).h.put(FILE)
    ok(FILE.equals(gets[0].body))
  })

  put('a redirect is followed with the file, at the link\'s own origin', async () => {
    const turned = (status: number, location: string): Plan =>
      ({ far: (_req, n) => 1 === n ? { status, headers: { location } } : undefined })
    plan = turned(307, '/files/next')
    await (await holding(client(base))).h.put(FILE)
    deepStrictEqual(gets.map((req) => [req.method, FILE.equals(req.body)]), [['PUT', true], ['PUT', true]])
    // Without its file, or to another origin that no option lists, it is not.
    const [fact] = current.point.links
    for (const [status, location, method] of [[302, '/files/next', 'POST'], [301, '/files/next', 'POST'],
      [307, base + '/files/back', 'PUT']] as [number, string, string][]) {
      cleared()
      Object.assign(fact, { send: { method } })
      plan = turned(status, location)
      const err = await refused((await holding(client(base))).h.put(FILE))
      deepStrictEqual([err.code, gets.length, own.length], ['binary_redirect_refused', 1, 0], err.message)
    }
    cleared()
    const sdk = client(base, { hosts: ['localhost', '127.0.0.1'] }, { headers: { 'x-canary': CANARY } })
    await (await holding(sdk)).h.put(FILE)
    ok(FILE.equals(own[0].body))
    deepStrictEqual([strange(own[0], [...SENT, 'referer']), carries(own[0])], [[], []])
  })

  put('link() gives the link as data, and moves nothing', async () => {
    const until = inFuture(3600000)
    plan = { link: () => ({ until, headers: { 'X-Ref': 'r1' } }) }
    const { ent, h } = await holding(client(base))
    const held = JSON.stringify(ent.data())
    deepStrictEqual(await h.link('write'), { url: far + '/files/take?sig=' + signature(1), method: 'PUT',
      headers: { 'x-ref': 'r1' }, expires: until })
    strictEqual(JSON.stringify(ent.data()), held)
    deepStrictEqual([asked.length, gets.length], [asks(), 0])
  })

  put('link() gives the form that takes the file', async () => {
    plan = { link: () => ({ fields: { key: 'take/1' } }) }
    const { method, fields, file: name } = await (await holding(client(base))).h.link('write')
    deepStrictEqual({ method, fields, name }, { method: 'POST', fields: { key: 'take/1' }, name: 'file' })
  }, { form: true })

  put('write: false refuses the link and the file before any request', async () => {
    const { h } = await holding(client(base, { write: false }))
    strictEqual((await refused(h.link('write'))).code, 'binary_denied')
    strictEqual((await refused(h.put(FILE))).code, 'binary_denied')
    strictEqual(asked.length + gets.length, 0)
  })

  put('args go to the operation that hands the link out', async () => {
    const { h } = await holding(client(base))
    const opts = { args: { quality: 'high' } }
    for (const call of [() => h.put(FILE, opts), () => h.link('write', opts)]) {
      asked.length = 0
      await call()
      ok('record' === current.kind || (asked[0].url + asked[0].body).includes('high'),
        asked[0]?.url + ' ' + asked[0]?.body)
    }
    ok(gets.every((req) => !req.url.includes('high') && FILE.equals(req.body)))
    asked.length = 0
    strictEqual((await refused(h.put(FILE, { args: 'quality' }))).code, 'request_args_invalid')
    strictEqual(asked.length, 0)
  }, { kinds: ['action', 'record'] })

  put('a call is one run of the pipeline, done after the file', async () => {
    const seen: string[] = []
    const { h } = await holding(client(base, {}, { extend: [probing((step) => seen.push(step + ':' + gets.length))] }))
    seen.length = 0
    await h.put(FILE)
    deepStrictEqual(seen, ['PrePoint:0', 'PreSpec:0', 'PreRequest:0', 'PreResponse:0', 'PreResult:1', 'PreDone:1'])
  })

  put('a link at one of the API\'s origins is asked as the API is', async () => {
    const [fact] = current.point.links
    const sdk = () => client(base, {}, { headers: { 'x-canary': CANARY } })
    const headers = { 'Idempotency-Key': 'mine', 'x-call': 'c1' }
    const carried = (req: Arrived) => [req.headers['x-canary'], req.headers['x-call'],
      req.headers['idempotency-key'], req.headers['content-length'], FILE.equals(req.body)]
    fact.origins = [far]
    await (await holding(sdk())).h.put(FILE, undefined, { headers })
    deepStrictEqual(carried(gets[0]), [CANARY, 'c1', undefined, String(SIZE), true])
    if (has('fs')) {
      await (await holding(sdk())).h.put(sdk().binary.path(onDisk()), undefined, { headers })
      deepStrictEqual(carried(gets[1]), [CANARY, 'c1', undefined, String(SIZE), true])
    }
    fact.origins = undefined
    gets.length = 0
    plan = { link: (n) => ({ url: '/files/take?sig=' + signature(n) }) }
    await (await holding(sdk())).h.put(FILE, undefined, { headers })
    deepStrictEqual([carried(own[0]), own[0].method, gets.length],
      [[CANARY, 'c1', undefined, String(SIZE), true], 'PUT', 0])
  })

  put('a wrapper that adds a header to every request makes each file\'s request fail', async () => {
    const { h } = await holding(client(base, {}, { extend: [adding()] }, { adding: { active: true } }))
    strictEqual((await refused(h.put(FILE))).code, 'binary_link_refused')
    strictEqual(gets.length, 0)
  })

  put('allow.method holds the request at the link', async () => {
    const method = String(current.point.method)
    const { h } = await holding(client(base, {}, { allow: { method: [method] } }))
    const err = await refused(h.put(FILE))
    strictEqual(err.code, 'spec_method_allow', err.message)
    ok(err.message.includes('"PUT"'), err.message)
    strictEqual(gets.length, 0)
  })

  // A file as its text, and as bytes come out in JSON.
  const CONTENT = 'content-Vb5Nq2Xc8Zt'
  const content = [CONTENT, '"0":99,"1":111', '[99,111']

  put('no failure shows the link, what it states as a header or a field, or the file', async () => {
    const ref = 'part-Kd83nQz1'
    const policy = 'cG9saWN5LVg3a1Fh'
    plan = { link: () => ({ headers: { 'x-ref': ref }, fields: { policy } }), far: (req) => ({ status: 500,
      headers: { 'content-type': 'text/plain' },
      body: 'no such object: ' + req.url + ' ' + req.headers['x-ref'] + (FORMS ? formParts(req)[0].body : '') }) }
    const { h } = await holding(client(base, {}, {}, unretried()))
    const ctrl: any = { explain: {} }
    const err = await refused(h.put(CONTENT, undefined, ctrl))
    ok(err.message.includes('no such object'), err.message)
    for (const text of [quoted(err), JSON.stringify(ctrl.explain)]) {
      for (const secret of [signature(1), '/files/take?sig', ref, policy, ...content]) {
        ok(!text.includes(secret), text)
      }
    }
  })

  put('a number in a link\'s form is hidden only under a name that says it is a secret', async () => {
    const [size, token] = ['10485760', '4815162342']
    plan = { link: () => ({ fields: { size, token } }), far: () => ({ status: 500,
      headers: { 'content-type': 'text/plain' }, body: 'over ' + size + ' ' + token }) }
    const { h } = await holding(client(base, {}, {}, unretried()))
    const { message } = await refused(h.put(FILE))
    deepStrictEqual([message.includes(size), message.includes(token)], [true, false], message)
  }, { form: true })

  put('a call given up on sends no more of the file', async () => {
    const stop = new AbortController()
    plan = { far: () => { stop.abort(new Error('changed my mind')); return { wait: 200 } } }
    const err = await refused((await holding(client(base))).h.put(FILE, undefined, { signal: stop.signal }))
    deepStrictEqual([err.code, gets.length], ['request_aborted', 1])
    if (!has('stream')) return
    // A source that ends with the call does not say why it failed.
    const end = new AbortController()
    const tape = new ReadableStream({ pull: (c) => { end.abort(); c.error(new Error('the tape broke')) } },
      { highWaterMark: 0 })
    const sdk = client(base)
    const { h } = await holding(sdk)
    strictEqual((await refused(h.put(sdk.binary.stream(tape), undefined, { signal: end.signal }))).code,
      'request_aborted')
  })

  put('a stream given as it is ends with the call, however long it stalls', async () => {
    const seen = { pulls: 0, cancelled: 0 }
    const stop = new AbortController()
    const stalls = () => new ReadableStream({
      pull: () => {
        seen.pulls += 1
        setImmediate(() => stop.abort(new Error('enough')))
        return new Promise(() => undefined)
      },
      cancel: () => { seen.cancelled += 1 },
    }, { highWaterMark: 0 })
    const { h } = await holding(client(base))
    // The second is given up on before a byte of it is read.
    for (const pulls of [1, 1]) {
      const err = await refused(finishes(h.put(stalls(), undefined, { signal: stop.signal })))
      deepStrictEqual([err.code, err.cause?.message], ['request_aborted', 'enough'])
      deepStrictEqual(seen, { pulls, cancelled: 1 })
    }
    strictEqual(asked.length + gets.length, 0)
  })


  // The operation that a write is filed under, and the key it has there.
  const writing = () => ['create', 'update', 'patch'].includes(current.op) ? current.op : 'update'
  const keyOf = (op: string, action: any) => current.entity + '.' + op + (action ? ':' + action : '')

  put('nothing that the client or its features add to a request reaches a file\'s', async () => {
    const feature = turnedOn({}, ['audit', 'cache', 'clienttrack', 'cost', 'debug', 'hmac', 'idempotency',
      'metrics', 'ratelimit', 'retry', 'secrets', 'telemetry', 'timeout'])
    const sdk = client(base, {}, held(), feature)
    const { h } = await holding(sdk)
    await h.put(FILE)
    if (has('fs')) await h.put(sdk.binary.path(onDisk()))
    gets.forEach((req) => deepStrictEqual([strange(req, SENT), carries(req), FILE.equals(req.body)], [[], [], true]))
    ok(!kept(sdk).includes(signature(1)), kept(sdk))
    // An origin the model declares is the API's: the same call is sent what the API is.
    cleared()
    current.point.links[0].origins = [far]
    await (await holding(client(base, {}, held(), feature))).h.put(FILE)
    ok(FILE.equals(gets[0].body))
    ok(carries(gets[0]).includes(CANARY))
    const name = CONFIG.schemes?.[0]?.hmac?.header
    if ('record' !== current.kind) {
      deepStrictEqual(carries(gets[0]), carries(asked[0]))
      strictEqual(null == gets[0].headers[name], null == asked[0].headers[name])
    }
  })

  if (featured('secrets') && AUTH && undefined !== keyed({})) {
    put('a refusal at another origin buys no token', async () => {
      plan = { far: () => ({ status: 403 }) }
      const { h } = await holding(client(base, {}, keyed(held({ refresh: 'cred-w8Vz4Cs6' })), turnedOn({ secrets: {
        exchange: { active: true, url: base + '/token', statuses: [401, 403] },
      } })))
      strictEqual((await refused(h.put(FILE))).code, 'binary_link_expired')
      deepStrictEqual([asked.filter((req) => '/token' === req.url).length, gets.length],
        [0, 'record' === current.kind ? 1 : 2])
      gets.forEach((req) => deepStrictEqual([strange(req, SENT), carries(req)], [[], []]))
    })
  }

  if (featured('retry')) {
    put('a file\'s request is tried again where that stores it once', async () => {
      const [fact] = current.point.links
      const feature = turnedOn({ retry: { delay: { min: 1, max: 2 } } })
      plan = { far: (_req, n) => 1 === n ? { status: 503 } : undefined }
      const sdk = client(base, {}, {}, feature)
      for (const source of [FILE, ...(has('fs') ? [sdk.binary.path(onDisk())] : [])]) {
        cleared()
        const seen: any[] = []
        await (await holding(sdk)).h.put(source, undefined, { progress: (p: any) => seen.push(p) })
        deepStrictEqual([asked.length, gets.length, FILE.equals(gets[1].body)], [asks(), 2, true])
        strictEqual(seen[seen.length - 1].count, SIZE)
      }
      // A form or a part of a file may be stored twice, and a stream is read once.
      const once = has('stream') ? [['PUT', () => sdk.binary.stream(flowing(), { size: SIZE })]] : []
      for (const [method, source] of [['POST', () => FILE], ['PATCH', () => FILE], ...once] as [string, any][]) {
        cleared()
        Object.assign(fact, { send: { method } })
        const err = await refused((await holding(client(base, {}, {}, feature))).h.put(source()))
        strictEqual(gets.length, 1, method + ': ' + err.message)
      }
    })
  }

  if (featured('timeout')) {
    put('the deadline does not hold the file', async () => {
      plan = { far: () => ({ wait: 400 }) }
      await (await holding(client(base, {}, {}, turnedOn({ timeout: { ms: 150 } })))).h.put(FILE)
      ok(FILE.equals(gets[0].body))
    })
  }

  if (featured('metrics') && featured('audit')) {
    put('a call is counted once, as the slot\'s own operation, by a link', async () => {
      const filed = keyOf(writing(), current.slot)
      const sdk = client(base, {}, {}, turnedOn({ metrics: {}, audit: {} }))
      const { h } = await holding(sdk)
      const before = { ops: Object.keys(sdk._metrics.ops), records: sdk._audit.records.length }
      await h.put(FILE)
      deepStrictEqual(Object.keys(sdk._metrics.ops).filter((key) => !before.ops.includes(key)), [filed])
      const { count, ok: right, bytes, via } = sdk._metrics.ops[filed]
      deepStrictEqual({ count, right, bytes, via },
        { count: 1, right: 1, bytes: { read: 0, written: SIZE }, via: { link: 1 } })
      strictEqual(sdk._audit.records.length, before.records + 1)
      const { entity, op, action, slot, via: by, bytes: moved, outcome, status } = sdk._audit.records.at(-1)
      deepStrictEqual({ entity, op, action, slot, by, moved, outcome, status }, { entity: current.entity,
        op: writing(), action: current.slot || undefined, slot: current.slot, by: 'link', moved: SIZE,
        outcome: 'ok', status: 200 })
    })
  }

  if (featured('cost')) {
    put('a call is priced by what it asks of the API, and the file is not', async () => {
      const sdk = client(base, {}, {}, turnedOn({ cost: { unit: 1 } }))
      const { h } = await holding(sdk)
      const before = sdk._cost.total.amount
      await h.put(FILE)
      strictEqual(sdk._cost.total.amount - before, asks())
    })
  }

  if (featured('rbac')) {
    put('the rules of the slot\'s own operation hold the call, and those of the link\'s', async () => {
      const [slotted, linked] = [keyOf(writing(), current.slot), keyOf(current.op, current.point.select?.$action)]
      const rules = { [slotted]: 'file.write', [linked]: 'link.write' }
      for (const [permissions, missing] of [
        [['file.write', 'link.write'], undefined], [['link.write'], 'file.write'], [['file.write'], 'link.write'],
      ] as [string[], string | undefined][]) {
        // What a record comes from is the operation itself, which its own rule holds.
        if ('record' === current.kind && 'link.write' === missing) continue
        const { h } = await holding(client(base, {}, {}, turnedOn({ rbac: { rules, permissions, deny: false } })))
        cleared()
        if (null == missing) {
          await h.put(FILE)
          strictEqual(gets.length, 1)
          continue
        }
        const err = await refused(h.put(FILE))
        strictEqual(err.code, 'rbac_denied')
        ok(err.message.includes('"' + missing + '"'), err.message)
        strictEqual(asked.length + gets.length, 0)
      }
    })

    put('under deny, the slot\'s own operation and the link\'s each need a rule', () =>
      policed([keyOf(writing(), current.slot), linking()], ruled, 'rbac_denied', (h) => h.put(FILE)))
  }

  put('allow.op names the slot\'s own operation and the link\'s, or refuses', () =>
    policed([keyOf(writing(), current.slot), linking()], allowing, 'point_op_allow', (h) => h.put(FILE)))

  if (featured('validate')) {
    put('a call that passes args is checked as its operation is', async () => {
      const { h } = await holding(client(base, {}, {}, turnedOn({ validate: { response: true } })))
      // What any endpoint of the operation requires is asked of each call.
      const names = CONFIG.entity[current.entity].op[current.op].points
        .flatMap((point: any) => Object.keys(needs(point).match))
      const args = Object.fromEntries(names.map((name: string) => [name, 'p1']))
      await h.put(FILE, { args })
      strictEqual(asked.length, asks())
      ok(FILE.equals(gets[0].body))
      const text = (CONFIG.entity[current.entity].fields || []).find((field: any) =>
        '`$STRING`' === field.type && !names.includes(field.name))?.name
      if ('action' === current.kind && 'GET' !== current.point.method && null != text) {
        strictEqual((await refused(h.put(FILE, { args: { ...args, [text]: 7 } }))).code, 'validate_failed')
        deepStrictEqual([asked.length, gets.length], [1, 1])
      }
    })
  }

  if (featured('proxy')) {
    put('a proxy is sent its own header with a file, and nothing else', async () => {
      const seen: Arrived[] = []
      const hop = await listen('127.0.0.1', (req) => {
        seen.push(req)
        return req.url.startsWith(far) ? moved(req) : handed(current.point, link(++links))
      })
      try {
        const at = 'http://puser:pw-e2Hc7Dv5@127.0.0.1:' + (hop.address() as AddressInfo).port
        const through = async (url: string, { proxy, ...def }: any) => {
          if (null == proxy) return fetch(url, def)
          const { origin, username, password } = new URL(proxy)
          return proxied(origin, url, { ...def, headers: { ...def.headers, 'proxy-authorization':
            'Basic ' + Buffer.from(username + ':' + password).toString('base64') } })
        }
        const { h } = await holding(client(base, {}, held({ system: { fetch: through } }),
          turnedOn({ proxy: { url: at } })))
        seen.length = 0
        await h.put(FILE)
        const leg = last(seen)
        ok(leg.url.startsWith(far) && FILE.equals(leg.body))
        ok(null != leg.headers['proxy-authorization'])
        deepStrictEqual([strange(leg, [...SENT, 'proxy-authorization']), carries(leg), gets.length], [[], [], 0])
      }
      finally {
        hop.closeAllConnections?.()
        await new Promise((resolve) => hop.close(resolve))
      }
    })
  }

  put('nothing that a call records or logs shows the link', async () => {
    const lines: any[] = []
    const line = (rec: any) => { lines.push(rec) }
    const logger = Object.fromEntries(['trace', 'debug', 'info', 'warn', 'error', 'fatal']
      .map((name) => [name, line]))
    const sdk = client(base, {}, held(), turnedOn({ log: { logger }, debug: {}, telemetry: {}, audit: {} }))
    const policy = 'cG9saWN5LVg3a1Fh'
    plan = { link: () => ({ fields: { policy } }) }
    const { h } = await holding(sdk)
    await h.put(CONTENT)
    plan = { ...plan, far: () => ({ status: 410 }) }
    await refused(h.put(CONTENT))
    const text = JSON.stringify(lines) + kept(sdk)
    ok(!featured('log') || 0 < lines.length)
    // What a record states beside its URL is its data.
    ok('action' !== current.kind || !text.includes(policy), text)
    ok(!content.some((part) => text.includes(part)), text)
    for (let n = 1; n <= links; n++) {
      ok(!text.includes(signature(n)), text)
    }
  })


  // The operation that ends a write: each case states one that the model does,
  // with an argument from the link's answer.
  const ENDS: Case[] = []
  const end = (name: string, run: () => Promise<void>, over: Partial<Case> = {}) =>
    ENDS.push({ name, run, kinds: ALL, ...over })
  // A completion is the request that carries what the link stated for it.
  const ending = (req: Arrived) => (req.url + req.body).includes('part-')
  const ended = (record: any, over: Said = {}): Plan => ({
    link: (n) => ({ part: 'part-' + n }),
    api: (req) => !ending(req) ? undefined : { headers: { 'content-type': 'application/json' },
      body: JSON.stringify(record), ...over },
  })
  const endings = () => asked.filter(ending)

  end('the operation that ends a write is called once the file is there', async () => {
    const at: number[] = []
    const plain = ended({ id: 'p1', title: 'finished' })
    plan = { ...plain, api: (req, n) => { if (ending(req)) at.push(gets.length); return plain.api!(req, n) } }
    const { ent, h } = await holding(client(base))
    strictEqual(await h.put(FILE), ent)
    deepStrictEqual([endings().length, at, asked.length], [1, [1], asks() + 1])
    const { op, action, fields } = current.complete
    const point = CONFIG.entity[current.entity].op[op].points
      .find((one: any) => (action ?? null) === (one.select?.$action ?? null))
    const path = '/' + point.parts.map((part: string) => /^\{/.test(part) ? 'p1' : part).join('/')
    deepStrictEqual([endings()[0].method, endings()[0].url.split('?')[0]], [point.method, path])
    for (const name of Object.keys(fields)) {
      ok((endings()[0].url + endings()[0].body).includes(name), name)
    }
    ok(!String(endings()[0].body).includes('$action'))
    // Its answer is the entity's own record.
    strictEqual(ent.data().title, 'finished')
    strictEqual(h.info().size, SIZE)
  })

  end('an answer that is not the entity\'s own record leaves it as it is', async () => {
    for (const [record, over] of [[{ id: 'p2', title: 'other' }], [{ title: 'none' }], [{ id: null, title: 'null' }],
      [{}, { status: 204, body: '' }]] as [any, Said?][]) {
      plan = ended(record, over)
      const { ent, h } = await holding(client(base))
      if ('load' === current.kind) await ent.load(ent.match())
      const held = JSON.stringify([ent.data(), ent.match()])
      await h.put(FILE)
      strictEqual(JSON.stringify([ent.data(), ent.match()]), held)
    }
    strictEqual(endings().length, 4)
  })

  end('it takes what the last link stated', async () => {
    plan = { ...ended({ id: 'p1' }), far: (_req, n) => 1 === n ? { status: 403 } : undefined }
    await (await holding(client(base))).h.put(FILE)
    deepStrictEqual([sigs(), endings().length, String(endings()[0].body + endings()[0].url).includes('part-2')],
      ['1,2', 1, true])
  }, { kinds: ASKING })

  end('nothing ends a write that did not happen', async () => {
    plan = { ...ended({ id: 'p1' }), far: () => ({ status: 410 }) }
    const { ent, h } = await holding(client(base))
    await refused(h.put(FILE))
    strictEqual(await h.put(FILE, undefined, { throw: false }), ent)
    plan = ended({ id: 'p1' })
    await h.link('write')
    strictEqual(endings().length, 0)
  })

  end('an end that fails, fails the call with its own error', async () => {
    plan = ended({ reason: 'no such part' }, { status: 409 })
    const { ent, h } = await holding(client(base, {}, {}, unretried()))
    const held = 'load' === current.kind ? undefined : JSON.stringify(ent.data())
    const err = await refused(h.put(FILE))
    deepStrictEqual([err.code, err.status, gets.length], ['request_status', 409, 1])
    ok(err.message.includes(': ' + current.complete.op + ': '), err.message)
    ok(null == held || held === JSON.stringify(ent.data()))
  })

  end('it is a call of its own, with a key of its own', async () => {
    plan = ended({ id: 'p1' })
    const steps: string[] = []
    const { h } = await holding(client(base, {}, { extend: [probing((step) => steps.push(step + ':' + gets.length))] },
      turnedOn({ idempotency: {} })))
    steps.length = 0
    const seen: any[] = []
    await h.put(FILE, undefined, { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' },
      progress: (p: any) => seen.push(p) })
    strictEqual(steps.filter((step) => step.startsWith('PreDone')).join(), 'PreDone:1,PreDone:1')
    ok(steps.indexOf('PrePoint:1') > steps.indexOf('PreDone:1'))
    const [req] = endings()
    ok('mine' !== req.headers['idempotency-key'])
    strictEqual(req.headers['x-call'], 'c1')
    strictEqual(gets[0].headers['idempotency-key'], undefined)
    if (featured('idempotency')) ok(null != req.headers['idempotency-key'])
    if ('record' !== current.kind) strictEqual(asked[0].headers['idempotency-key'], 'mine')
    strictEqual(seen[seen.length - 1].count, SIZE)
  })

  if (featured('metrics') && featured('rbac')) {
    end('a record and a rule are its operation\'s own', async () => {
      const { op, action } = current.complete
      const key = keyOf(op, action)
      plan = ended({ id: 'p1' })
      const permissions = ['file.end']
      const opts = (allowed: string[]) => turnedOn({ metrics: {},
        rbac: { rules: { [key]: 'file.end' }, permissions: allowed, deny: false } })
      const sdk = client(base, {}, {}, opts(permissions))
      await (await holding(sdk)).h.put(FILE)
      deepStrictEqual([sdk._metrics.ops[key].count, sdk._metrics.ops[key].via], [1, undefined])
      cleared()
      const err = await refused((await holding(client(base, {}, {}, opts([])))).h.put(FILE))
      deepStrictEqual([err.code, gets.length, endings().length], ['rbac_denied', 1, 0])
    })
  }


  end('in test mode the answer that holds the link holds what the end takes', async () => {
    const ent = await offline()[current.accessor]()[current.op]({ ...needs(current.point).data, ...seeded })
    const { part } = (Array.isArray(ent) ? ent[0] : ent).data().link
    const none = 0 === Object.keys(current.complete.fields || {}).length
    strictEqual(typeof part, none ? 'undefined' : 'string')
  })


  // Test mode: the mock keeps what is put at a link.
  const stored = (sdk: any) => sdk._features.find((one: any) => 'test' === one.name)
    .slots()[current.entity]?.p1?.[current.slot]

  put('in test mode a link to write by is signed for that, and ends as a real one does', async () => {
    const sdk = offline()
    const { h } = await holding(sdk, current, seeded)
    const { url, expires } = await h.link('write')
    ok(/^https:\/\/[^/]+\.invalid\//.test(url) && Date.now() < Date.parse(expires), url + ' ' + expires)
    const by = sdk.binary.link(url)
    strictEqual(await by.put('another take'), by)
    deepStrictEqual([stored(sdk).size, stored(sdk).etag], [12, by.info().etag])
    const stale = async (moving: Promise<any>) => {
      const err = await refused(moving)
      deepStrictEqual([err.code, err.status], ['binary_link_expired', 403])
    }
    await stale(by.bytes())
    await stale(sdk.binary.link(url.replace('/p1/', '/p2/')).put('x'))
    mock.timers.enable({ apis: ['Date'], now: Date.now() + 86400000 })
    try {
      await stale(by.put('x'))
      if ('record' === current.kind) await stale(h.put('x'))
      else await h.put('a third take')
    }
    finally {
      mock.timers.reset()
    }
    strictEqual(asked.length + gets.length, 0)
  })

  put('in test mode a file in a form is kept without the form', async () => {
    const sdk = offline()
    const { h } = await holding(sdk, current, seeded)
    const { method, fields } = await h.link('write')
    deepStrictEqual([method, Object.keys(fields)], ['POST', ['key']])
    await h.put(new Blob(['another take'], { type: 'audio/x-take' }))
    deepStrictEqual([stored(sdk).size, stored(sdk).type], [12, 'audio/x-take'])
    // One that holds no file of that name stores none.
    strictEqual((await refused(sdk.binary.link((await h.link('write')).url,
      { headers: { 'content-type': 'multipart/form-data; boundary=x' } }).put('--x--'))).status, 400)
  }, { form: true })


  // The slots that a link writes, with the facts that the model states of it.
  for (const slot of SLOTS.filter((one) => 'write' === one.way)) {
    const direct = directOps(slot.entity, slot.slot, 'write')
    const action = slot.point.select?.$action ?? ''
    // The slot's handle, where its own operation takes no more than so many bytes.
    const within = ({ ent, h }: any, max: number) => 0 === direct.length ? h :
      new h.constructor(ent, { [slot.slot]: { action: slot.slot, write: direct[0], max,
        link: { write: { op: slot.op, action } } } }, slot.slot)

    test(label(slot) + ': put() goes by the link that the model states', async () => {
      await driven(slot, undefined, async () => {
        plan = { link: () => ({ until: inFuture(3600000), method: 'PUT', headers: { 'x-ref': 'r1' },
          fields: { key: 'take/1' } }) }
        const [{ headers = {}, send, fields, method, complete }] = slot.point.links
        await within(await holding(client(base, {}, { headers: { 'x-canary': CANARY } })), 0).put(FILE)
        const form = null != fields || null != send?.file
        const [req] = gets
        strictEqual(req.method, null != method ? 'PUT' : send?.method ?? (form ? 'POST' : 'PUT'))
        ok(FILE.equals(form ? formParts(req).at(-1)!.body : req.body))
        const named = 'string' === typeof headers ? ['x-ref'] : Object.keys(headers)
        deepStrictEqual(strange(req, [...SENT, ...named, ...Object.keys(send?.headers ?? {})]), [])
        deepStrictEqual([asked.length, gets.length], [asks() + (null == complete ? 0 : 1), 1])
      })
    })

    test(label(slot) + ': in test mode a file put by the link is the one that is read', () => counted(async () => {
      const read = SLOTS.find((one) => slot.entity === one.entity && slot.slot === one.slot && 'read' === one.way)
      current = read ?? slot
      const type = media()
      current = slot
      const sdk = offline()
      const both = await holding(sdk, slot, seeded)
      strictEqual(await within(both, 0).put(sdk.binary.bytes('another take', { type })), both.ent)
      deepStrictEqual([stored(sdk).size, stored(sdk).type], [12, type])
      if (null != read || directly(slot.entity, slot.slot, 'read')) {
        strictEqual(Buffer.from(await both.h.bytes()).toString(), 'another take')
      }
    }))

    if (0 === direct.length) continue
    test(label(slot) + ': what its own operation takes goes to it, and a larger file by the link', async () => {
      await driven(slot, undefined, async () => {
        const sdk = client(base)
        const goes = async (max: number, source: any) => {
          cleared()
          await within(handle(sdk, slot), max).put(source)
          return 0 === gets.length ? 'direct' : 'link'
        }
        deepStrictEqual([await goes(SIZE, FILE), asked.length, FILE.equals(asked[0].body)], ['direct', 1, true])
        strictEqual(await goes(SIZE - 1, FILE), 'link')
        deepStrictEqual([await goes(6, '€€'), await goes(5, '€€')], ['direct', 'link'])
        if (has('fs')) strictEqual(await goes(SIZE - 1, sdk.binary.path(onDisk())), 'link')
        if (has('stream')) strictEqual(await goes(1, sdk.binary.stream(flowing())), 'direct')
        // A file that states no type has its own operation's, by the link too.
        const { media: declared } = CONFIG.entity[slot.entity].op[direct[0]].points.find((point: any) =>
          'raw' === point.body?.kind && slot.slot === (point.select?.$action ?? '')).body
        slot.point.links = [{ url: slot.point.links[0].url, slot: slot.slot, dir: 'write', media: 'audio/other' }]
        await goes(0, FILE)
        strictEqual(gets[0].headers['content-type'], /^[^*]+$/.test(declared ?? '') ? declared : 'audio/other')
        // Where the feature is off there is no other way.
        const off = client(base, { active: false })
        cleared()
        await within(handle(off, slot), 0).put(FILE)
        deepStrictEqual([asked.length, FILE.equals(asked[0].body), gets.length], [1, true, 0])
        strictEqual((await refused(handle(off, slot).h.link('write'))).code, 'binary_feature_inactive')
      })
    })
  }

  drive(WRITES, KEEPS)
  drive(WRITES.filter(({ complete }) => null != complete), ENDS, true)


  for (const { entity, slot, op, ...one } of SLOTS) {
    const named = SLOTS.filter((other) => entity === other.entity && slot === other.slot)
    if (op !== named[0].op) continue
    for (const way of ['read', 'write']) {
      if (named.some((other) => way === other.way)) continue
      test(entity + ('' === slot ? '' : '.' + slot) + ': no link is to ' + way + ' it, which is refused before a request',
        () => counted(async () => {
          const { h } = handle(client(base), { entity, slot, op, ...one })
          const moves = 'read' === way ? () => h.bytes() : () => h.put(Buffer.from('x'))
          for (const call of [...(directly(entity, slot, way) ? [] : [moves]), () => h.link(way)]) {
            strictEqual((await refused(call())).code, 'binary_slot_direction')
          }
          strictEqual(asked.length + gets.length, 0)
        }))
    }
  }


  // Clients that name some operations, and refuse any other.
  function ruled(keys: string[]): any {
    return client(base, {}, {}, turnedOn({ rbac: { deny: true, permissions: ['any'],
      rules: Object.fromEntries(keys.map((key) => [key, 'any'])) } }))
  }

  function allowing(keys: string[]): any {
    return client(base, {}, { allow: { op: keys } })
  }

  // A call by a link is let through where both of its operations are named:
  // `asset.load` names `asset.load:preview` too.
  async function policed(both: string[], sdk: (keys: string[]) => any, code: string,
    move: (h: any) => Promise<any>): Promise<void> {
    let refusals = 0
    for (const keys of [[both[0]], [both[1]], both]) {
      // What a record comes from is the link's operation itself.
      if ('record' === current.kind && !keys.includes(both[1])) continue
      const { h } = await holding(sdk(keys))
      asked.length = gets.length = 0
      if (both.every((one) => keys.some((key) => [one, one.split(':')[0]].includes(key)))) {
        await move(h)
        strictEqual(gets.length, 1)
        continue
      }
      strictEqual((await refused(move(h))).code, code)
      strictEqual(asked.length + gets.length, 0)
      refusals++
    }
    ok(0 < refusals || 'record' === current.kind)
  }


  // The model's own facts are each slot's to prove, and a case is the first
  // slot's of a kind whose operation reads, or writes. With `ends`, a write is
  // ended by the operation that the model names.
  function drive(slots: LinkSlot[], cases: Case[], ends = false): void {
    const driving = new Set<string>()
    for (const slot of slots) {
      const kind = slot.kind + ' ' + ('GET' === slot.point.method)
      if (driving.has(kind)) continue
      driving.add(kind)
      const written = 'write' === slot.way && FORMS ? { fields: 'link.fields' } : {}
      const complete = !ends ? undefined : { ...slot.complete, fields: Object.fromEntries(
        Object.keys(slot.complete.fields || {}).map((name) => [name, 'link.part'])) }
      for (const kase of cases) {
        if (!kase.kinds.includes(slot.kind) || (kase.form && !FORMS)) continue
        test(label(slot) + ('write' === slot.way ? ' write' : '') + ': ' + kase.name, async () => {
          await driven(slot, { ...STATED, ...written, ...(ends ? { complete } : {}), slot: slot.slot,
            dir: slot.way, media: 'audio/wav' }, kase.run)
        })
      }
    }
  }


  // Runs a case with the slot's link stated where the case can state each part.
  async function driven(slot: LinkSlot, facts: any, run: () => Promise<void>): Promise<void> {
    const entity = CONFIG.entity[slot.entity]
    const kept = { point: slot.point.links, entity: entity.links }
    current = slot
    if (null != facts) {
      slot.point.links = [facts]
      entity.links = [...(entity.links || []), facts.url]
    }
    else {
      slot.point.links = slot.point.links.filter((one: any) => slot.slot === one.slot && slot.way === one.dir)
    }
    try {
      await counted(run)
    }
    finally {
      slot.point.links = kept.point
      entity.links = kept.entity
    }
  }
})


// A link the caller holds: no operation is behind it.
describe('binary: link', { skip: lacking('link', OFF) }, () => {
  const counted = counting('link')
  const linked = (name: string, run: (url: string) => Promise<void>) =>
    test(name, () => counted(() => run(far + '/files/take?sig=' + signature(1))))

  linked('each way of reading downloads the file, and answers the link', async (url) => {
    const sdk = client(base, {}, held())
    const by = sdk.binary.link(url, { headers: { 'X-Ref': 'r1' } })
    deepStrictEqual([JSON.stringify(by), by.info(), by.token()], ['{"binary$":"link"}', undefined, undefined])
    ok(FILE.equals(Buffer.from(await by.bytes())))
    deepStrictEqual([by.info().size, by.info().name], [SIZE, 'take.bin'])
    ok(FILE.subarray(-9).equals(Buffer.from(await by.bytes({ range: { last: 9 } }))))
    if (has('fs')) {
      const dir = tmpdir()
      strictEqual(await by.save(Path.join(dir, 'out.bin')), by)
      strictEqual(await by.saveInto(dir), by)
      for (const name of ['out.bin', 'take.bin']) ok(FILE.equals(Fs.readFileSync(Path.join(dir, name))))
    }
    if (has('stream')) {
      const piped: Buffer[] = []
      strictEqual(await by.pipe((chunk: Uint8Array) => { piped.push(Buffer.from(chunk)) }), by)
      ok(FILE.equals(Buffer.concat(piped)))
      const chunks: Buffer[] = []
      for await (const chunk of await by.stream()) chunks.push(Buffer.from(chunk))
      ok(FILE.equals(Buffer.concat(chunks)))
    }
    strictEqual(asked.length, 0)
    gets.forEach((req) => deepStrictEqual([strange(req, ['x-ref', 'range']), carries(req)], [[], []]))
  })

  linked('what it states of the file is held', async (url) => {
    const sdk = client(base)
    const code = async (opts: any) => (await refused(sdk.binary.link(url, opts).bytes())).code
    strictEqual(await code({ type: 'text/plain' }), 'binary_type_unexpected')
    ok(FILE.equals(Buffer.from(await sdk.binary.link(url, { type: media() }).bytes())))
    strictEqual(await code({ expires: new Date(Date.now() - 1000) }), 'binary_link_expired')
    ok(FILE.equals(Buffer.from(await sdk.binary.link(url, { expires: inFuture(1000) }).bytes())))
    const brief = sdk.binary.link(url, { expires: 0.05 })
    await new Promise((done) => setTimeout(done, 80))
    strictEqual((await refused(brief.bytes())).code, 'binary_link_expired')
    if (has('digest')) {
      strictEqual(await code({ digest: '0'.repeat(64) }), 'binary_digest_mismatch')
      const by = sdk.binary.link(url, { digest: SHA256.toString('hex') })
      await by.bytes()
      strictEqual(by.info().digest.verified, true)
    }
  })

  linked('its first refusal is final, and shows none of it', async (url) => {
    for (const status of [401, 403, 410, 404, 500]) {
      gets.length = 0
      plan = { far: (req) => ({ status, headers: { 'content-type': 'text/plain' }, body: 'gone: ' + req.url }) }
      const err = await refused(client(base, {}, {}, featured('retry') ? { retry: { active: false } } : {})
        .binary.link(url).bytes())
      deepStrictEqual([err.code, err.status, gets.length],
        [[401, 403, 410].includes(status) ? 'binary_link_expired' : 'binary_link_failed', status, 1])
      ok(err.message.includes(': direct: ') && err.message.includes('gone: '), err.message)
      ok(!quoted(err).includes(signature(1)), quoted(err))
    }
  })

  linked('the client\'s rules hold it as they hold direct()', async (url) => {
    const words = async (opts: any, sdkopts: any) => {
      const sdk = client(base, opts, sdkopts)
      const raw = await sdk.direct({ path: '/thing' })
      const err = await refused(sdk.binary.link(url).bytes())
      return [err.code, err.message, raw.err?.code, raw.err?.message]
    }
    const [none, op, , rawop] = await words({}, { allow: { op: ['load'] } })
    deepStrictEqual([none, op], [undefined, rawop])
    const [method, , rawmethod] = await words({}, { allow: { method: ['PUT'] } })
    deepStrictEqual([method, rawmethod], ['spec_method_allow', 'spec_method_allow'])
    strictEqual((await words({ read: false }, {}))[0], 'binary_denied')
    strictEqual(gets.length, 0)
  })

  linked('at the API\'s origin it is asked as the API is, and elsewhere held to the hop rule', async (url) => {
    const sdk = client(base, {}, held())
    ok(FILE.equals(Buffer.from(await sdk.binary.link(base + '/files/take').bytes())))
    ok(carries(own[0]).includes(CANARY))
    for (const [why, bad, opts] of [
      ['leaves http', url.replace('http:', 'ftp:')], ['holds a user name', url.replace('//', '//u:p@')],
      ['is at a host that hosts does not name', url, { hosts: ['files.example.test'] }],
    ] as [string, string, any][]) {
      strictEqual((await refused(client(base, opts).binary.link(bad).bytes())).code, 'binary_link_refused', why)
    }
    strictEqual(gets.length, 0)
  })

  if (featured('secrets') && AUTH) {
    linked('at the API\'s origin it carries what direct() sends, a provider\'s credential among it', async () => {
      // A signature is of its one request.
      const signed = CONFIG.schemes?.[0]?.hmac?.header
      const given = (req: Arrived) => [req.url, Object.entries(req.headers).filter(([name]) => !BARE.includes(name))
        .map(([name, value]) => signed === name ? [name] : [name, value])]
      const asking = () => client(base, {}, { auth: { active: true } }, turnedOn({ secrets: {
        providers: [{ lookup: () => SECRETS[0], describe: () => 'the case' }],
      } }))
      await asking().direct({ path: '/files/take' })
      await asking().binary.link(base + '/files/take').bytes()
      deepStrictEqual(given(own[1]), given(own[0]))
      strictEqual(own.length, 2)
    })
  }

  linked('put() sends a file as the link says, and answers the link', async (url) => {
    const sdk = client(base, {}, held())
    const typed = new Blob([new Uint8Array(FILE)], { type: 'audio/x-take' })
    const by = sdk.binary.link(url, { method: 'post', type: 'audio/wav', headers: { 'X-Ref': 'r1' } })
    strictEqual(await by.put(FILE), by)
    deepStrictEqual(by.info(), { status: 200, size: SIZE, etag: ETAG })
    await sdk.binary.link(url).put(typed)
    await sdk.binary.link(url).put(FILE)
    deepStrictEqual(gets.map((req) => [req.method, req.headers['content-type'], FILE.equals(req.body)]),
      [['POST', 'audio/wav', true], ['PUT', 'audio/x-take', true], ['PUT', 'application/octet-stream', true]])
    strictEqual(asked.length, 0)
    gets.forEach((req) => deepStrictEqual([strange(req, ['x-ref', 'content-length', 'content-type']), carries(req)],
      [[], []]))
    // It is read with a GET, whatever its file is written with.
    ok(FILE.equals(Buffer.from(await sdk.binary.link(url, { method: 'PUT' }).bytes())))
  })

  linked('a file it does not take is refused as a slot\'s is', async (url) => {
    const code = async (opts: any, put: any = undefined, options: any = {}, sdkopts: any = {}) =>
      (await refused(client(base, options, sdkopts).binary.link(url, opts).put(FILE, put))).code
    strictEqual(await code({ method: 'GET' }), 'binary_link_refused')
    strictEqual(await code({}, { digest: 'sha-256' }), 'binary_link_refused')
    strictEqual(await code({}, { ifMatch: '"r1"' }), 'binary_link_refused')
    strictEqual((await refused(client(base).binary.link(url).bytes({ ifNoneMatch: '"r1"' }))).code, 'binary_link_refused')
    strictEqual(await code({}, undefined, { hosts: ['files.example.test'] }), 'binary_link_refused')
    strictEqual(await code({}, undefined, { write: false }), 'binary_denied')
    strictEqual(await code({}, undefined, {}, { allow: { method: ['GET'] } }), 'spec_method_allow')
    ok((await refused(client(base, {}, { allow: { op: ['update'] } }).binary.link(url).put(FILE)))
      .message.includes('direct: operation not allowed'))
    strictEqual(gets.length, 0)
    plan = { far: (req) => ({ status: 403, headers: { 'content-type': 'text/plain' }, body: 'gone: ' + req.url }) }
    const err = await refused(client(base).binary.link(url).put(FILE))
    deepStrictEqual([err.code, err.status, gets.length], ['binary_link_expired', 403, 1])
    ok(!quoted(err).includes(signature(1)), quoted(err))
  })

  linked('at the API\'s origin a file goes to it as a request of the API\'s does', async () => {
    await client(base, {}, held()).binary.link(base + '/files/take').put(FILE)
    ok(carries(own[0]).includes(CANARY) && FILE.equals(own[0].body))
  })

  linked('in test mode what is put at a URL is read there, and is in no slot', async () => {
    const sdk = (ProjectNameSDK as any).test({}, atPath({ feature: { binary: { active: true } } }))
    const url = 'https://files.example.test/take?sig=' + signature(1)
    strictEqual((await refused(sdk.binary.link(url).bytes())).status, 404)
    await sdk.binary.link(url).put(FILE)
    ok(FILE.equals(Buffer.from(await sdk.binary.link(url).bytes())))
    deepStrictEqual(sdk._features.find((one: any) => 'test' === one.name).slots(), {})
    strictEqual(gets.length, 0)
  })

  if (has('fs') && has('resume')) {
    linked('a kept partial\'s token names it, and goes on by one signed anew', async (url) => {
      plan = { far: (req) => ({ ...file(req), cut: 1000 }) }
      const { binary, _rootctx: root } = client(base, { attempts: 1 })
      const by = binary.link(url)
      const path = Path.join(tmpdir(), 'out.bin')
      const err = await refused(by.save(path, { keepPartial: true }))
      const token = JSON.parse(JSON.stringify(by.token()))
      strictEqual(token.url, url)
      ok(!quoted(err).includes(signature(1)), quoted(err))
      // A token is kept for later, so its URL is a secret from then on.
      ok(!String(root.utility.clean(root, url)).includes(signature(1)))
      plan = {}
      gets.length = 0
      const sdk = client(base)
      strictEqual((await refused(sdk.binary.link(url.replace('take', 'other')).save(path, { resume: token }))).code,
        'binary_resume_invalid')
      await sdk.binary.link(url.replace(signature(1), signature(2))).save(path, { resume: token })
      ok(FILE.equals(Fs.readFileSync(path)))
      deepStrictEqual([gets.length, gets[0].headers.range], [1, 'bytes=1000-' + (SIZE - 1)])
    })
  }
})


// The methods of a slot that a link moves, in an SDK that cannot use one.
describe('binary: indirect off', () => {
  const record = JSON.stringify({ id: 'p1', url: 'http://localhost:1/files/take' })
  const answering = async () => new Response(record, { headers: { 'content-type': 'application/json' } })

  for (const slot of SLOTS) {
    // Without the feature, and with it where this SDK is without the plugin.
    for (const opts of [{ active: false }, ...(has('indirect') ? [] : [{}])]) {
      test(label(slot) + ' ' + slot.way + ('active' in opts ? ' without the feature' : ' without the plugin') +
        ': each method names what it needs, and the operation is one as any other', async () => {
        const sdk = client('http://127.0.0.1:1', opts, { system: { fetch: answering } })
        const { h } = handle(sdk, slot)
        const moves = 'write' === slot.way ? [() => h.put(Buffer.from('x'))] :
          [() => h.bytes(), () => h.stream(), () => h.open(), () => h.pipe(() => undefined),
            () => h.save('unused'), () => h.saveInto('unused')]
        for (const call of [...(directly(slot.entity, slot.slot, slot.way) ? [] : moves), () => h.link(slot.way)]) {
          const err = await refused(call())
          strictEqual(err.code, 'binary_feature_inactive', err.message)
          ok(err.message.includes('indirect plugin'), err.message)
        }
        const ent = await sdk[slot.accessor]()[slot.op](needs(slot.point).data)
        ok(JSON.stringify(ent).includes('/files/take') || 'list' === slot.op)
      })
    }
  }

  test('client.binary.link() names what it needs', async () => {
    for (const opts of [{ active: false }, ...(has('indirect') ? [] : [{}])]) {
      const err = await refused((async () => client('http://127.0.0.1:1', opts).binary.link('http://localhost:1/x'))())
      strictEqual(err.code, 'binary_feature_inactive')
      ok(err.message.includes('indirect plugin'), err.message)
    }
  })
})
