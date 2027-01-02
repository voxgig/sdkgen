import { test, describe, before, after, mock } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import type { AddressInfo } from 'node:net'
import Crypto from 'node:crypto'
import Fs from 'node:fs'
import Path from 'node:path'

import { ProjectNameSDK } from '../../..'
import { atPath, keyed } from '../../utility/index'
import {
  AUTH, CANARY, carries, client, CONFIG, counting, credentialed, directly, directOps, featured, handed, has, holding,
  inFuture, kept, label, lacking, linkSlots, listen, needs, probing, quoted, refused, SECRETS, signature, stating,
  strange, tmpdir, turnedOn, unretried,
} from './BinarySupport'
import type { Arrived, Link, LinkSlot, Said } from './BinarySupport'


// Every slot that is written in an upload session at a URL that an answer hands
// out, against a listener for the API and one for another origin. Each holds
// sessions, and answers for them as the dialect's vendor does.

// What a session holds of its file. One that is `done` has the whole of it.
type Held = { dialect: string, bytes: Buffer, done: boolean, gone: boolean, size?: number, limit?: number }

type Plan = {
  // The parts of the nth link handed out, over those of a link that works, and
  // the session that it opens.
  link?: (n: number) => Link
  opens?: Partial<Held>
  // What the API says to its nth request, and a session to the nth that a
  // listener has for any, instead of its usual answer.
  api?: (req: Arrived, n: number) => Said | undefined
  far?: (req: Arrived, n: number, held: Held) => Said | undefined
  // How much of the nth one's body comes before its connection is lost.
  cut?: (n: number) => number | undefined
}


const PLUGIN: Record<string, string> =
  { graph: 'session-graph', google: 'session-google', ietf: 'session-rufh', tus: 'session-tus' }
const DIALECTS = Object.keys(PLUGIN)
const KNOWN = DIALECTS.filter((one) => has(PLUGIN[one]))

const SIZE = 700000
const FILE = Buffer.from(Array.from({ length: SIZE }, (_v, i) => (i * 7 + (i >> 8)) & 255))
const THEIRS = Buffer.from(FILE.map((byte) => 255 - byte))
const ETAG = '"v1"'
// The far end's own record of the file, which is never the entity's.
const ITEM = { id: 'far-1', name: 'take.bin', title: 'held elsewhere' }

// A chunk that divides the file in each dialect.
const STEP = 327680
const GRAIN: Record<string, number> = { graph: 327680, google: 262144, ietf: 1, tus: 1 }

const STATED = { url: 'link.href', expires: 'link.until', headers: 'link.headers', dir: 'write' }

const SLOTS = linkSlots(DIALECTS).filter(({ point, slot, way }) => 'write' === way &&
  point.links.some((one: any) => slot === one.slot && way === one.dir && DIALECTS.includes(one.session)))
// The first slot of each kind, one that no operation writes itself before any other.
const DRIVEN = ['action', 'load', 'record'].flatMap((kind) => SLOTS.filter((slot) => kind === slot.kind)
  .sort((a, b) => Number(directly(a.entity, a.slot, 'write')) - Number(directly(b.entity, b.slot, 'write')))
  .slice(0, 1))
// The API's own signature, and whether it holds a hash of the body. An append is
// a stream, which such a signer refuses.
const SIGNER: any = CONFIG.schemes?.[0]?.hmac ?? {}
const HASHES = [SIGNER.sign, SIGNER.value].some((part) => String(part).includes('bodyhash'))

const OFF: string | false = 0 === SLOTS.length ? 'this SDK declares no slot that such a session writes' :
  !has('indirect') ? 'this SDK does not have the indirect plugin active' : false


let api: any
let elsewhere: any
let base = ''
let far = ''
let plan: Plan = {}
let current: LinkSlot = SLOTS[0]
let dialect = ''
// The links handed out, the sessions that they open, and what arrived: for a
// link, for a session at the API's own origin, and for one at the other.
let links = 0
const sessions: Map<string, Held> = new Map()
const asked: Arrived[] = []
const own: Arrived[] = []
const gets: Arrived[] = []


// What a session answers a request, of whose bytes it keeps at most `most`.
function speak(held: Held, req: Arrived, most = Infinity): Said {
  if (held.gone || ('graph' === held.dialect && held.done)) {
    return json(404, { error: { code: 'itemNotFound' } })
  }
  const lacks = MISSING[held.dialect](req)
  if (null != lacks) {
    return json(400, { error: lacks })
  }
  if ('DELETE' === req.method) {
    held.gone = true
    return { status: 'google' === held.dialect ? 499 : 204 }
  }
  return SPEAK[held.dialect](held, req, most)
}

const json = (status: number, body: any, headers: any = {}): Said =>
  ({ status, headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(body) })

const keep = (held: Held, body: Buffer, most: number) => {
  held.bytes = Buffer.concat([held.bytes, body.subarray(0, most)])
}

// The range that an append states, whole where all of its bytes came.
const ranged = (req: Arrived) => {
  const m = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(String(req.headers['content-range'])) ?? []
  const [start, end, size] = m.slice(1).map(Number)
  return { start, size, last: end + 1 === size, whole: end - start + 1 === req.body.byteLength }
}

// What each dialect needs of any request, which is refused without it.
const MISSING: Record<string, (req: Arrived) => string | undefined> = {
  graph: () => undefined,
  google: (req) => 'PUT' === req.method || '0' === req.headers['content-length'] ? undefined : 'no length',
  ietf: (req) => '11' === req.headers['upload-draft-interop-version'] ? undefined : 'no interop version',
  tus: (req) => '1.0.0' === req.headers['tus-resumable'] ? undefined : 'no version',
}

const SPEAK: Record<string, (held: Held, req: Arrived, most: number) => Said> = {
  graph: (held, req, most) => {
    const { start, size, last, whole } = ranged(req)
    if ('PUT' === req.method) {
      if (start !== held.bytes.byteLength) return json(416, { error: { code: 'invalidRange' } })
      if (!whole || (!last && 0 !== req.body.byteLength % GRAIN.graph)) return json(400, { error: 'a bad range' })
      keep(held, req.body, most)
      held.done = size === held.bytes.byteLength
    }
    return held.done ? json(201, ITEM) : json('GET' === req.method ? 200 : 202,
      { expirationDateTime: inFuture(7200000), nextExpectedRanges: held.bytes.byteLength === held.size ? [] :
        [held.bytes.byteLength + '-'] })
  },
  google: (held, req, most) => {
    const status = /^bytes \*\/(\d+)$/.exec(String(req.headers['content-range']))
    const { start, size, last, whole } = ranged(req)
    if (null == status) {
      if (start !== held.bytes.byteLength || (whole && !last && 0 !== req.body.byteLength % GRAIN.google)) {
        return json(400, { error: 'a bad range' })
      }
      keep(held, req.body, most)
    }
    const at = held.bytes.byteLength
    held.done = Number(status?.[1] ?? size) === at
    return held.done ? json(200, ITEM, { etag: ETAG }) :
      { status: 308, headers: 0 === at ? {} : { range: 'bytes=0-' + (at - 1) } }
  },
  ietf: (held, req, most) => {
    const last = '?1' === req.headers['upload-complete']
    if ('PATCH' === req.method) {
      if ('application/partial-upload' !== req.headers['content-type']) return { status: 415 }
      if (Number(req.headers['upload-offset']) !== held.bytes.byteLength) return { status: 409 }
      keep(held, req.body, most)
      held.done = last && Number(req.headers['content-length']) <= Math.min(most, req.body.byteLength)
    }
    const headers = { 'upload-offset': held.bytes.byteLength, 'upload-complete': held.done ? '?1' : '?0',
      ...(null == held.size ? {} : { 'upload-length': held.size }),
      ...(null == held.limit ? {} : { 'upload-limit': 'max-append-size=' + held.limit }) }
    return 'PATCH' === req.method && held.done ? json(200, ITEM, { ...headers, etag: ETAG }) : { status: 204, headers }
  },
  tus: (held, req, most) => {
    if ('PATCH' === req.method) {
      if ('application/offset+octet-stream' !== req.headers['content-type']) return { status: 415 }
      if (Number(req.headers['upload-offset']) !== held.bytes.byteLength) return { status: 409 }
      keep(held, req.body, most)
    }
    return { status: 'HEAD' === req.method ? 200 : 204, headers: { 'tus-resumable': '1.0.0',
      'upload-offset': held.bytes.byteLength, ...(null == held.size ? {} : { 'upload-length': held.size }) } }
  },
}


const link = (n: number): Link => {
  const path = '/sessions/take?sig=' + signature(n)
  sessions.set(path, { dialect, bytes: Buffer.alloc(0), done: false, gone: false, ...plan.opens })
  return { url: far + path, ...plan.link?.(n) }
}

const answer = (req: Arrived, into: Arrived[]): Said => {
  into.push(req)
  const held = sessions.get(req.url)
  return null == held ? { status: 404 } : plan.far?.(req, into.length, held) ?? speak(held, req)
}

before(async () => {
  api = await listen('127.0.0.1', (req) => {
    if (req.url.startsWith('/sessions/')) return answer(req, own)
    asked.push(req)
    return plan.api?.(req, asked.length) ?? (null == current ? json(200, {}) : handed(current, link(++links)))
  }, (req) => req.url.startsWith('/sessions/') ? plan.cut?.(own.length + 1) : undefined)
  elsewhere = await listen('localhost', (req) => answer(req, gets), () => plan.cut?.(gets.length + 1))
  base = 'http://127.0.0.1:' + (api.address() as AddressInfo).port
  far = 'http://localhost:' + (elsewhere.address() as AddressInfo).port
})

after(async () => {
  for (const server of [api, elsewhere]) {
    server.closeAllConnections?.()
    await new Promise((resolve) => server.close(resolve))
  }
})


// The slot's handle, by the link alone where an operation writes it as well.
const written = (ent: any, max = 0): any => {
  const { entity, slot, op, point } = current
  const h = '' === slot ? ent.binary() : ent.binary(slot)
  const [direct] = directOps(entity, slot, 'write')
  return new h.constructor(ent, { [slot]: { action: slot, ...(null == direct ? {} : { write: direct, max }),
    link: { write: { op, action: point.select?.$action ?? '', session: [dialect] } } } }, slot)
}

const opened = async (sdk: any, more: any = {}): Promise<{ ent: any, h: any }> => {
  const { ent } = await holding(sdk, current, more)
  if ('record' === current.kind) asked.length = 0
  return { ent, h: written(ent) }
}

// The slot's handle in another client, of the record that a token names.
const again = (sdk: any, token: any): any => {
  const ent = sdk[current.accessor]()
  ent.match({ ...token.match })
  return written(ent)
}

const cleared = () => { asked.length = own.length = gets.length = 0 }
const asks = () => 'record' === current.kind ? 0 : 1
const holds = (): Held => [...sessions.values()].at(-1)!
const chunked = (over: any = {}) => ({ session: { chunk: STEP, ...over } })
const onDisk = () => {
  const path = Path.join(tmpdir(), 'take.wav')
  Fs.writeFileSync(path, FILE)
  return path
}


// What a request says of the upload: its method, then the bytes that it is for.
const said = (req: Arrived): string => {
  const { 'content-range': range, 'upload-offset': offset, 'upload-complete': last } = req.headers
  return [req.method, range, null == offset ? undefined : offset + '+' + req.body.byteLength, last]
    .filter((part) => null != part).join(' ')
}
const reading = (size = SIZE) =>
  ({ graph: 'GET', google: 'PUT bytes */' + size, ietf: 'HEAD', tus: 'HEAD' } as any)[dialect]
const appending = (at: number, end: number, size = SIZE) => ['graph', 'google'].includes(dialect) ?
  'PUT bytes ' + at + '-' + (end - 1) + '/' + size :
  'PATCH ' + at + '+' + (end - at) + ('tus' === dialect ? '' : end === size ? ' ?1' : ' ?0')
const step = () => STEP - STEP % GRAIN[dialect]
const appends = (from = 0, chunk = step()): string[] =>
  from >= SIZE ? [] : [appending(from, Math.min(from + chunk, SIZE)), ...appends(from + chunk, chunk)]

// The headers of each kind of request, over those a transport sends by itself.
const RANGED = ['content-length', 'content-range', 'content-type']
const HEADERS: Record<string, { read: string[], append: string[], end: string[] }> = {
  graph: { read: [], append: RANGED, end: [] },
  google: { read: ['content-length', 'content-range'], append: RANGED, end: ['content-length'] },
  ietf: { read: ['upload-draft-interop-version'], end: ['upload-draft-interop-version'],
    append: ['content-length', 'content-type', 'upload-complete', 'upload-draft-interop-version', 'upload-offset'] },
  tus: { read: ['tus-resumable'], end: ['tus-resumable'],
    append: ['content-length', 'content-type', 'tus-resumable', 'upload-offset'] },
}
const bare = (req: Arrived, more: string[] = []) => {
  const { read, append, end } = HEADERS[dialect]
  const names = 'DELETE' === req.method ? end : 0 < req.body.byteLength ? append : read
  deepStrictEqual([strange(req).sort(), carries(req)], [[...names, ...more].sort(), []], said(req))
}

// What the slot records of a file that is there.
const stored = (size = SIZE): any => ({
  graph: { status: 201, size, answer: ITEM },
  google: { status: 200, size, etag: ETAG, answer: ITEM },
  ietf: { status: 200, size, etag: ETAG, answer: ITEM },
  tus: { status: 204, size },
} as any)[dialect]


describe('binary: linked sessions', { skip: lacking('linked sessions', OFF) }, () => {
  const counted = counting('linked sessions', () => {
    links = asked.length = own.length = gets.length = 0
    sessions.clear()
    plan = {}
  })

  // A case is the first driven slot's, or with `each` every one's.
  type Case = { name: string, run: () => Promise<void>, each?: boolean, of?: string[] }

  const CASES: Case[] = []
  const add = (name: string, run: () => Promise<void>, over: Partial<Case> = {}) =>
    CASES.push({ name, run, ...over })


  add('a file goes in appends, and nothing of the API goes with it', async () => {
    const { ent, h } = await opened(client(base, chunked(), credentialed()))
    const held = JSON.stringify([ent.data(), ent.match()])
    strictEqual(await h.put(FILE), ent)
    deepStrictEqual(gets.map(said), [reading(), ...appends()])
    ok(FILE.equals(holds().bytes))
    gets.forEach((req) => bare(req))
    deepStrictEqual([h.info(), h.token(), asked.length, own.length], [stored(), undefined, asks(), 0])
    // What a session answers is no record of the entity's.
    const now = JSON.stringify([ent.data(), ent.match()])
    ok(!now.includes(ITEM.id) && !now.includes(ITEM.title), now)
    strictEqual('load' === current.kind, held !== now)
  }, { each: true })

  add('a file that one append holds goes in one', async () => {
    const { h } = await opened(client(base))
    await h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), appending(0, SIZE)])
    ok(FILE.equals(holds().bytes))
  })

  add('each append but the last is a whole number of the dialect\'s own share', async () => {
    const grain = GRAIN[dialect]
    const some = 1 < grain ? [1, grain + 5, 2 * grain + 5] : [300001]
    for (const chunk of some) {
      cleared()
      const { h } = await opened(client(base, chunked({ chunk })))
      await h.put(FILE)
      const of = Math.max(grain, chunk - chunk % grain)
      deepStrictEqual(gets.map(said), [reading(), ...appends(0, of)])
      cleared()
      await (await opened(client(base))).h.put(FILE, { chunk })
      deepStrictEqual(gets.map(said), [reading(), ...appends(0, of)])
    }
  })

  add('no append is over the most that the dialect takes', async () => {
    const [size, most] = [62900000, 62586880]
    plan = { cut: (n) => 2 === n ? 65536 : undefined }
    const { h } = await opened(client(base, { session: { chunk: 2 * most, attempts: 1 } }))
    await refused(h.put(Buffer.alloc(size)))
    deepStrictEqual([gets[1].headers['content-range'], gets[1].headers['content-length']],
      ['bytes 0-' + (most - 1) + '/' + size, String(most)])
  }, { of: ['graph'] })

  add('no append is over what the session allows', async () => {
    plan = { opens: { limit: 250000 } }
    await (await opened(client(base))).h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), ...appends(0, 250000)])
  }, { of: ['ietf'] })

  add('an empty file', async () => {
    plan = { opens: { size: 'graph' === dialect ? undefined : 0 } }
    const { h } = await opened(client(base))
    if ('graph' === dialect) {
      const err = await refused(h.put(Buffer.alloc(0)))
      deepStrictEqual([err.code, asked.length, gets.length], ['binary_source_refused', 0, 0])
      return
    }
    await h.put(Buffer.alloc(0))
    deepStrictEqual(gets.map(said), 'ietf' === dialect ? [reading(0), 'PATCH 0+0 ?1'] : [reading(0)])
    deepStrictEqual(h.info(), { ...stored(0), status: 204 === stored().status ? 200 : stored().status })
    ok('tus' === dialect || holds().done)
  })


  add('each thing that holds a file is sent as it is', async () => {
    const sdk = client(base, chunked())
    const given: [any, any?][] = [[new Blob([new Uint8Array(FILE)])], [sdk.binary.bytes(FILE)]]
    if (has('fs')) given.push([sdk.binary.path(onDisk())])
    if (has('stream')) {
      const stream = () => new Blob([new Uint8Array(FILE)]).stream()
      given.push([sdk.binary.stream(stream(), { size: SIZE })], [sdk.binary.stream(stream()), { size: SIZE }])
      given.push([stream()])
    }
    for (const [source, opts] of given) {
      cleared()
      await (await opened(sdk)).h.put(source, opts)
      deepStrictEqual(gets.map(said), [reading(), ...appends()])
      ok(FILE.equals(holds().bytes))
    }
  })

  add('what no session takes is refused before a link is asked for', async () => {
    const sdk = client(base)
    const { h } = await opened(sdk)
    const code = async (moving: Promise<any>) => (await refused(moving)).code
    strictEqual(await code(h.put({ some: 'data' })), 'binary_source_refused')
    strictEqual(await code(h.put(FILE, { digest: 'sha-256' })), 'binary_link_refused')
    // A source of a plugin's own, that is read from its start alone.
    const own: any = sdk.binary.bytes(FILE)
    own.openAt = undefined
    strictEqual(await code(h.put(own)), 'binary_source_refused')
    if (has('stream') && 1 < GRAIN[dialect]) {
      const err = await refused(h.put(sdk.binary.stream(new Blob(['x']).stream())))
      deepStrictEqual([err.code, err.message.includes('size')], ['binary_source_refused', true])
    }
    deepStrictEqual([asked.length, gets.length], [0, 0])
  })


  if (has('stream')) {
    add('a size that neither the source nor the session says is asked for', async () => {
      for (const bytes of [Buffer.alloc(0), Buffer.from('ab')]) {
        cleared()
        plan = { opens: { bytes, size: undefined } }
        const sdk = client(base)
        const { h } = await opened(sdk)
        const err = await refused(h.put(sdk.binary.stream(new Blob(['x']).stream())))
        deepStrictEqual([err.code, err.message.includes('put() needs the size'), gets.map(said), h.token()],
          ['binary_source_refused', true, [reading()], undefined])
      }
    }, { of: ['ietf', 'tus'] })

    add('a stream that does not know its size goes by the one that the session states', async () => {
      plan = { opens: { size: SIZE } }
      const sdk = client(base, chunked())
      const { h } = await opened(sdk)
      await h.put(sdk.binary.stream(new Blob([new Uint8Array(FILE)]).stream()))
      deepStrictEqual([gets.map(said), h.info(), h.token()], [[reading(), ...appends()], stored(), undefined])
      ok(FILE.equals(holds().bytes))
    }, { of: ['ietf', 'tus'] })

    add('a source that breaks ends the upload, by what broke it', async () => {
      // A transport may name itself where a body fails.
      const talks = (url: string, def: any) => fetch(url, def).catch(() => { throw new Error('no answer') })
      for (const over of [{}, { system: { fetch: talks } }]) {
        cleared()
        const sdk = client(base, chunked(), over, unretried())
        const { h } = await opened(sdk)
        const part = new Blob([new Uint8Array(FILE.subarray(0, step() + 10))]).stream()
        const err = await refused(h.put(sdk.binary.stream(part, { size: SIZE })))
        deepStrictEqual([err.code, err.message.includes('bytes it declared'), h.token().offset],
          ['binary_source_refused', true, step()])
        deepStrictEqual(gets.map(said).filter((one) => reading() === one), [reading()])
      }
    })
  }

  add('an append that is answered before it is read whole lets its file go', async () => {
    let [given, open] = [0, 0]
    const talks = async (url: string, def: any): Promise<any> => {
      if (!(def.body instanceof ReadableStream)) return fetch(url, def)
      await def.body.getReader().read()
      return { status: 400, ok: false, headers: new Headers(), body: null }
    }
    const sdk = client(base, chunked({ attempts: 1 }), { system: { fetch: talks } }, unretried())
    const { h } = await opened(sdk)
    const source: any = sdk.binary.bytes(FILE)
    source.openAt = async function* (_ctx: any, at: number) {
      given++
      open++
      try {
        for (let i = at; i < SIZE; i += 65536) yield new Uint8Array(FILE.subarray(i, i + 65536))
      }
      finally {
        open--
      }
    }
    strictEqual((await refused(h.put(source))).status, 400)
    for (let i = 0; i < 100 && 0 < open; i++) await new Promise((resolve) => setImmediate(resolve))
    deepStrictEqual([given, open], [1, 0])
  })


  // A file whose second append is refused for good, and what that leaves.
  const once = (more: any = {}) => client(base, chunked({ attempts: 1 }), more, unretried())
  const stopped = async (sdk: any = once()): Promise<{ ent: any, h: any, err: any, token: any }> => {
    const { far: before } = plan
    plan.far = (_req, n) => 3 === n ? { status: 500 } : undefined
    const { ent, h } = await opened(sdk)
    cleared()
    const err = await refused(h.put(FILE))
    plan.far = before
    return { ent, h, err, token: h.token() }
  }

  add('one that fails leaves a token, and another client goes on by it', async () => {
    const until = inFuture(3600000)
    plan = { link: () => ({ until }) }
    const { ent, h, err, token } = await stopped()
    deepStrictEqual([err.code, err.status], ['binary_link_failed', 500])
    const { sha256, ...rest } = token
    deepStrictEqual(rest, { binary$: 'session', entity: current.entity, slot: current.slot, dialect,
      match: ent.match(), url: far + '/sessions/take?sig=' + signature(links), size: SIZE, offset: step(),
      expires: 'graph' === dialect ? token.expires : until })
    ok('graph' !== dialect || until < token.expires, token.expires)
    ok(/^[A-Za-z0-9+/]{43}=$/.test(sha256))
    const wire = JSON.parse(JSON.stringify(token))
    deepStrictEqual(wire, token)
    strictEqual(h.info(), undefined)

    cleared()
    const next = again(client(base, chunked(), credentialed()), wire)
    await next.put(FILE, { resume: wire })
    deepStrictEqual([gets.map(said), asked.length], [[reading(), ...appends(step())], 0])
    gets.forEach((req) => bare(req))
    ok(FILE.equals(holds().bytes))
    deepStrictEqual([next.info(), next.token()], [stored(), undefined])
    // It ended there, which the client that has the token still cannot know.
    strictEqual(h.token().offset, step())
  }, { each: true })

  add('without SHA-256, as in a browser, a token says how far the session got, and nothing of its bytes', async () => {
    // The digests are gone once the session has been asked how far it is, and its next append fails.
    const undigested = async (h: any, opts?: any): Promise<any> => {
      let gone: any
      cleared()
      plan = { far: (_req, n) => {
        if (1 === n) gone = mock.method(Crypto, 'createHash', () => { throw new Error('none here') })
        return 2 === n ? { status: 500 } : undefined
      } }
      const err = await refused(h.put(FILE, opts))
      gone?.mock.restore()
      plan = {}
      deepStrictEqual([err.status, gets.length], [500, 2])
      return h.token()
    }
    const first = await undigested((await opened(once())).h)
    deepStrictEqual([first.offset, 'sha256' in first], [0, false])
    cleared()
    await again(client(base, chunked()), first).put(FILE, { resume: first })
    deepStrictEqual(gets.map(said), [reading(), ...appends()])

    // The session holds more than the token's digest is of.
    const { token } = await stopped()
    holds().bytes = FILE.subarray(0, 2 * step())
    const later = await undigested(again(once(), token), { resume: token })
    deepStrictEqual([later.offset, 'sha256' in later], [2 * step(), false])
  })

  add('a resume needs nothing that the operation of its link is called with', async () => {
    if ('action' !== current.kind) return
    const { token } = await stopped()
    // Several endpoints of the action state the link, each where a call names a field.
    const { points } = CONFIG.entity[current.entity].op[current.op]
    const { point } = current
    const { select } = point
    const asking = (name: string) => ({ ...select, exist: [...(select.exist ?? []), name] })
    point.select = asking('quality')
    points.push({ ...point, select: asking('bitrate') })
    try {
      cleared()
      const err = await refused(again(client(base), token).put(FILE))
      deepStrictEqual([err.code, asked.length], ['point_no_match', 0])
      await again(client(base, chunked()), token).put(FILE, { resume: token })
      deepStrictEqual([gets.map(said), asked.length], [[reading(), ...appends(step())], 0])
    }
    finally {
      points.pop()
      point.select = select
    }
  })

  add('a session that another action of the operation hands out is not this call\'s', async () => {
    if ('action' !== current.kind) return
    const { token } = await stopped()
    const { points } = CONFIG.entity[current.entity].op[current.op]
    const { point, slot } = current
    const session = KNOWN.find((one) => one !== dialect)
    points.push({ ...point, select: { ...point.select, $action: 'other' }, links: [{ ...STATED, session, slot }] })
    try {
      cleared()
      const err = await refused(again(client(base), token).put(FILE, { resume: { ...token, dialect: session } }))
      deepStrictEqual([err.code, asked.length, gets.length], ['binary_resume_invalid', 0, 0])
    }
    finally {
      points.pop()
    }
  })

  add('the slot that a file failed in goes on by its own token', async () => {
    const { ent, h, token } = await stopped()
    cleared()
    strictEqual(await h.put(FILE, { resume: token }), ent)
    deepStrictEqual([gets.map(said), asked.length, h.token()], [[reading(), ...appends(step())], 0, undefined])
  })

  add('a stream that does not know its size goes on by the one in its token', async () => {
    if (!has('stream')) return
    const { token } = await stopped()
    cleared()
    const sdk = client(base, chunked())
    await again(sdk, token).put(sdk.binary.stream(new Blob([new Uint8Array(FILE)]).stream()), { resume: token })
    deepStrictEqual([gets.map(said), asked.length], [[reading(), ...appends(step())], 0])
    ok(FILE.equals(holds().bytes))
  })

  add('a token that is not this upload\'s is refused before a request', async () => {
    const { h, token } = await stopped()
    cleared()
    const sdk = client(base)
    const { url, ...unplaced } = token
    const with_ = (over: any) => ({ ...token, ...over })
    for (const [why, bad] of [
      ['text', 'token'], ['a list', [token]], ['nothing', {}], ['a download\'s', with_({ binary$: 'partial' })],
      ['an entity\'s own', with_({ slot: undefined })], ['another entity\'s', with_({ entity: 'other' })],
      ['another slot\'s', with_({ slot: 'other' })], ['another dialect\'s', with_({ dialect: 'other' })],
      ['another record\'s', with_({ match: { id: 'p2' } })], ['no record\'s', with_({ match: undefined })],
      ['a part offset', with_({ offset: 1.5 })], ['a negative offset', with_({ offset: -1 })],
      ['an offset past the size', with_({ offset: SIZE + 1 })], ['no size', with_({ size: undefined })],
      ['a digest', with_({ sha256: 'x' })], ['no URL', unplaced], ['text for a URL', with_({ url: 'take' })],
      ['a file\'s URL', with_({ url: 'file:///take' })],
      ['a user name', with_({ url: String(url).replace('//', '//u:p@') })],
    ] as [string, any][]) {
      const err = await refused(again(sdk, token).put(FILE, { resume: bad }))
      strictEqual(err.code, 'binary_resume_invalid', why + ': ' + err.message)
      ok(!quoted(err).includes(signature(1)), why)
    }
    const entity = await refused(again(sdk, token).put(FILE, { resume: with_({ slot: undefined }) }))
    ok(entity.message.includes('resume()'), entity.message)
    // One past its end leaves the slot that kept it as well.
    strictEqual(h.token().url, url)
    const err = await refused(h.put(FILE, { resume: with_({ expires: inFuture(-1000) }) }))
    deepStrictEqual([err.code, h.token(), asked.length, gets.length], ['binary_session_expired', undefined, 0, 0])
    // A slot that nothing writes says so, whatever it is given.
    const { ent } = await opened(sdk)
    const { slot } = current
    const unwritten = new h.constructor(ent, { [slot]: { action: slot, read: 'load' } }, slot)
    strictEqual((await refused(unwritten.put(FILE, { resume: token }))).code, 'binary_slot_direction')
    strictEqual(gets.length, 0)
  })

  add('a source that is not the file a session holds is refused before an append', async () => {
    const { token } = await stopped()
    const other = Buffer.from(FILE)
    other[9] ^= 1
    for (const source of [other, FILE.subarray(0, SIZE - 1)]) {
      cleared()
      const err = await refused(again(client(base), token).put(source, { resume: token }))
      strictEqual(err.code, 'binary_resume_invalid', err.message)
      deepStrictEqual(gets.map(said).filter((one) => reading() !== one && reading(SIZE - 1) !== one), [])
    }
    strictEqual(holds().bytes.byteLength, step())
  })


  add('an append that is refused is sent again from what the session holds', async () => {
    for (const status of 'graph' === dialect ? [400, 416, 500, 503] : [400, 409, 500, 503]) {
      cleared()
      plan = { far: (_req, n) => 3 === n ? { status } : undefined }
      const { h } = await opened(client(base, chunked(), {}, unretried()))
      await h.put(FILE)
      const [first, ...rest] = appends()
      deepStrictEqual(gets.map(said), [reading(), first, rest[0], reading(), ...rest], String(status))
      ok(FILE.equals(holds().bytes))
    }
  })

  add('bytes that the session took are not sent again, whatever came of their answer', async () => {
    // A lost answer, a refusal that came after them, and a connection cut half way.
    const [first, second, third] = appends()
    const took = (then: Said) => (req: Arrived, n: number, held: Held) =>
      3 === n ? (speak(held, req), then) : undefined
    for (const far of [took({ lost: true }), took({ status: 'graph' === dialect ? 416 : 502 })]) {
      cleared()
      plan = { far }
      await (await opened(client(base, chunked(), {}, unretried()))).h.put(FILE)
      deepStrictEqual(gets.map(said), [reading(), first, second, reading(), third])
      ok(FILE.equals(holds().bytes))
    }
    cleared()
    plan = { cut: (n) => 3 === n ? 262144 : undefined }
    await (await opened(client(base, chunked(), {}, unretried()))).h.put(FILE)
    ok(FILE.equals(holds().bytes))
    const [, , , after, next] = gets.map(said)
    // Graph takes a range whole or not at all.
    deepStrictEqual([after, next], [reading(), 'graph' === dialect ? second :
      appends(step() + 262144)[0]])
  })

  add('an answer that breaks off within its JSON is as good as lost, but for the last', async () => {
    const [first, second, third] = appends()
    const broken = 'graph' === dialect ? [3, 5] : [4]
    plan = { far: (req, n, held) => broken.includes(n) ? { ...speak(held, req), cut: 9 } : undefined }
    const { h } = await opened(client(base, chunked()))
    await h.put(FILE)
    deepStrictEqual(gets.map(said), 'graph' === dialect ? [reading(), first, second, reading(), third] :
      [reading(), ...appends()])
    ok(FILE.equals(holds().bytes))
    const { answer, ...rest } = stored()
    deepStrictEqual([h.info(), h.token(), answer], [rest, undefined, ITEM])
  }, { of: ['graph', 'google', 'ietf'] })

  add('an append whose answer states an offset that cannot be read is as good as lost', async () => {
    const huge = '9'.repeat(20)
    const garbled: Record<string, Said> = {
      graph: json(202, { nextExpectedRanges: ['x'] }), google: { status: 308, headers: { range: 'bytes=5-9' } },
      ietf: { status: 200, headers: { 'upload-offset': huge, 'upload-complete': '?1' } },
      tus: { status: 204, headers: { 'upload-offset': huge } },
    }
    const [first, second, third] = appends()
    // Graph's session is gone once it has the file, so that no offset is read there.
    for (const at of 'graph' === dialect ? [3] : [3, 4]) {
      cleared()
      plan = { far: (req, n, held) => at === n ? (speak(held, req), garbled[dialect]) : undefined }
      await (await opened(client(base, chunked()))).h.put(FILE)
      deepStrictEqual(gets.map(said),
        [reading(), first, second, ...(3 === at ? [reading(), third] : [third, reading()])])
      ok(FILE.equals(holds().bytes))
    }
  })

  add('an append of which the session kept a part goes on from there', async () => {
    const most = 'graph' === dialect ? 0 : 'google' === dialect ? 262144 / 4 : 1000
    plan = { far: (req, n, held) => 3 === n ? speak(held, req, most) : undefined }
    await (await opened(client(base, chunked()))).h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), ...appends().slice(0, 2), ...appends(step() + most)])
    ok(FILE.equals(holds().bytes))
  })

  add('a session that keeps nothing of its appends is given up on', async () => {
    plan = { far: (req, n, held) => 2 <= n ? speak(held, req, 0) : undefined }
    const { h } = await opened(client(base, chunked({ attempts: 3 })))
    const err = await refused(h.put(FILE))
    deepStrictEqual([err.code, gets.length, h.token().offset], ['binary_session_conflict', 4, 0])
  })

  add('a refusal that stands fails with its status once the attempts are spent', async () => {
    plan = { far: (req, n) => 2 <= n && 0 < req.body.byteLength ? json(507, { why: 'no room: ' + req.url }) : undefined }
    const { h } = await opened(client(base, chunked({ attempts: 3 }), {}, unretried()))
    const err = await refused(h.put(FILE))
    deepStrictEqual([err.code, err.status, gets.length], ['binary_link_failed', 507, 6])
    ok(err.message.includes('no room: '), err.message)
    ok(!quoted(err).includes(signature(1)), quoted(err))
    strictEqual(h.token().offset, 0)
    // It is there from the first read on, before an append was taken.
    cleared()
    const early = await opened(once())
    await refused(early.h.put(FILE))
    deepStrictEqual([gets.length, early.h.token()?.offset], [2, 0])
  })


  // The last append's answer: lost after its bytes were taken.
  const unanswered: Plan = { far: (req, n, held) => 4 === n ? (speak(held, req), { lost: true }) : undefined }

  add('a last answer that is lost', async () => {
    plan = unanswered
    const { h } = await opened(client(base, chunked(), {}, unretried()))
    if ('graph' === dialect) {
      const err = await refused(h.put(FILE))
      deepStrictEqual([err.code, err.status, err.message.includes('may have arrived'), h.token()],
        ['binary_session_expired', 404, true, undefined])
      return
    }
    await h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), ...appends(), reading()])
    const { status, size, answer } = h.info()
    deepStrictEqual([status, size, answer], ['ietf' === dialect ? 204 : 200, SIZE,
      'google' === dialect ? ITEM : undefined])
  })

  add('a session that is gone fails the call, and leaves no token', async () => {
    for (const status of 'graph' === dialect ? [404] : [404, 410]) {
      for (const n of [1, 3]) {
        cleared()
        plan = { far: (_req, at) => n === at ? { status } : undefined }
        const { h } = await opened(client(base, chunked()))
        const err = await refused(h.put(FILE))
        deepStrictEqual([err.code, err.status, gets.length, h.token()], ['binary_session_expired', status, n, undefined])
        strictEqual(asked.length, asks(), 'no other session is asked for')
        ok(!err.message.includes('may have arrived') && !err.message.includes(signature(1)), err.message)
      }
    }
    // Its last bytes may have been taken where they went before, unless it says that it lacks them.
    for (const [n, kept, may] of [[5, false, true], [6, false, false], ...('ietf' === dialect ? [[6, true, true]] : [])] as
      [number, boolean, boolean][]) {
      cleared()
      plan = { far: (req, at, held) => {
        if (4 === at && kept) keep(held, req.body, SIZE)
        return 4 === at ? { status: 500 } : n === at ? { status: 404 } : undefined
      } }
      const { h } = await opened(client(base, chunked(), {}, unretried()))
      const err = await refused(h.put(FILE))
      deepStrictEqual([err.code, gets.length, err.message.includes('may have arrived'), h.token()],
        ['binary_session_expired', n, may, undefined])
    }
  })

  add('a name that is taken at the last range is refused, and stays so on a resume', async () => {
    const taken = json(409, { error: { code: 'nameAlreadyExists' } })
    plan = { opens: { size: SIZE }, far: (req, n, held) => 4 === n ? (keep(held, req.body, SIZE), taken) : undefined }
    const { h } = await opened(client(base, chunked(), {}, unretried()))
    const err = await refused(h.put(FILE))
    deepStrictEqual([err.code, err.status, gets.length], ['binary_link_failed', 409, 5])
    ok(err.message.includes('nameAlreadyExists'), err.message)
    strictEqual(h.token().offset, SIZE)
    cleared()
    const stays = await refused(h.put(FILE, { resume: h.token() }))
    deepStrictEqual([stays.code, gets.map(said)], ['binary_session_conflict', [reading()]])
    ok(stays.message.includes('has not completed it'), stays.message)
  }, { of: ['graph'] })

  add('an upload marked complete before its last byte is refused', async () => {
    const early: Said = 'ietf' === dialect ?
      { status: 200, headers: { 'upload-offset': step(), 'upload-complete': '?1' } } : json(201, ITEM)
    plan = { far: (_req, n) => 2 === n ? early : undefined }
    const { h } = await opened(client(base, chunked()))
    const err = await refused(h.put(FILE))
    deepStrictEqual([err.code, gets.length], ['binary_session_conflict', 2])
    ok(err.message.includes('before its last byte'), err.message)
  }, { of: ['graph', 'google', 'ietf'] })

  add('a session that holds a whole file already is no session of this call\'s', async () => {
    // One that is not done yet holds another call's file all the same.
    for (const done of 'graph' === dialect ? [false] : [true, false]) {
      cleared()
      plan = { opens: { bytes: FILE, size: SIZE, done } }
      const { h } = await opened(client(base))
      const err = await refused(h.put(FILE))
      deepStrictEqual([err.code, gets.length, h.token()], ['binary_session_conflict', 1, undefined])
      ok(err.message.includes('before this call'), err.message)
    }
  })

  // A session that another call began, with a part of another file.
  const theirs = () => THEIRS.subarray(0, step())
  const begun = async (sdk: any = client(base, chunked()), more: Partial<Held> = {}):
    Promise<{ ent: any, h: any, err: any, token: any }> => {
    plan = { opens: { bytes: theirs(), size: SIZE, ...more } }
    const { ent, h } = await opened(sdk)
    const err = await refused(h.put(FILE))
    return { ent, h, err, token: h.token() }
  }

  add('a session handed out with a part of a file in it is refused, and leaves a token to go on by', async () => {
    const { ent, h, err, token } = await begun()
    deepStrictEqual([err.code, err.status, gets.map(said)], ['binary_session_conflict', 409, [reading()]])
    ok(['held ' + step() + ' bytes', 'token()', 'resume', 'client.binary.abort()'].every((part) => err.message.includes(part)),
      err.message)
    ok(theirs().equals(holds().bytes) && !quoted(err).includes(signature(links)))
    const { size, offset, url, match, sha256 } = token
    deepStrictEqual([size, offset, url, match, sha256],
      [SIZE, step(), far + '/sessions/take?sig=' + signature(links), ent.match(), undefined])

    // It is the caller's word that the bytes in it are the file's.
    cleared()
    strictEqual(await h.put(FILE, { resume: token }), ent)
    deepStrictEqual([gets.map(said), asked.length, h.token()], [[reading(), ...appends(step())], 0, undefined])
    ok(Buffer.concat([theirs(), FILE.subarray(step())]).equals(holds().bytes))
  }, { each: true })

  add('a session handed out with a part of a file in it is ended by its token', async () => {
    const sdk = client(base)
    const { h, token } = await begun(sdk)
    cleared()
    await sdk.binary.abort(token)
    deepStrictEqual([gets.map((req) => req.method), holds().gone, h.token()], [['DELETE'], true, undefined])
  })

  add('the size of a session that another call began is what the session says', async () => {
    const { h, token } = await begun(undefined, { size: SIZE + 5 })
    deepStrictEqual([token.size, token.offset], [SIZE + 5, step()])
    cleared()
    strictEqual((await refused(h.put(FILE, { resume: token }))).code, 'binary_resume_invalid')
    ok(theirs().equals(holds().bytes))
  }, { of: ['ietf', 'tus'] })

  add('a token from the call that sent a session\'s bytes stays, with the digest that another file fails', async () => {
    const sdk = once()
    plan = { link: () => ({ url: far + '/sessions/take?sig=' + signature(1) }) }
    const { h, token } = await stopped(sdk)
    const other = Buffer.from(FILE)
    other[9] ^= 1
    // The same slot, then that of another record which is handed the same session.
    const next = await opened(sdk)
    next.ent.match({ ...next.ent.match(), note: 'n1' })
    for (const [one, match] of [[h, token.match], [next.h, next.ent.match()]]) {
      cleared()
      const err = await refused(one.put(other))
      deepStrictEqual([err.code, gets.map(said)], ['binary_session_conflict', [reading()]])
      deepStrictEqual(one.token(), { ...token, match })
      strictEqual((await refused(one.put(other, { resume: one.token() }))).code, 'binary_resume_invalid')
    }
    deepStrictEqual(h.token(), token)
    await next.h.put(FILE, { resume: next.h.token() })
    ok(FILE.equals(sessions.get('/sessions/take?sig=' + signature(1))!.bytes))
    deepStrictEqual([h.token(), next.h.token()], [undefined, undefined])
  })

  add('the offset is the lowest start of the ranges that a session names, in whatever order', async () => {
    plan = { far: (req, _n, held) => {
      const { status = 200 } = speak(held, req)
      return held.done ? json(status, ITEM) :
        json(status, { nextExpectedRanges: [(SIZE - 1) + '-', held.bytes.byteLength + '-' + (SIZE - 2)] })
    } }
    const { h } = await opened(client(base, chunked()))
    await h.put(FILE)
    deepStrictEqual([gets.map(said), h.info()], [[reading(), ...appends()], stored()])
    ok(FILE.equals(holds().bytes))
  }, { of: ['graph'] })

  add('an offset that cannot be read, or that no upload of this size has, is refused', async () => {
    const odd: Record<string, Said[]> = {
      graph: [json(200, {}), json(200, { nextExpectedRanges: ['x'] }), { status: 200, body: 'fine' },
        json(200, { nextExpectedRanges: [(SIZE + 1) + '-'] })],
      google: [{ status: 308, headers: { range: 'bytes=5-9' } }, { status: 308, headers: { range: 'bytes=0-' + SIZE } }],
      ietf: [{ status: 204 }, { status: 204, headers: { 'upload-offset': SIZE + 1 } },
        { status: 204, headers: { 'upload-offset': 0, 'upload-length': '9'.repeat(20) } }],
      tus: [{ status: 200 }, { status: 200, headers: { 'upload-offset': SIZE + 1 } }],
    }
    for (const one of odd[dialect]) {
      cleared()
      plan = { far: () => one }
      const { h } = await opened(client(base))
      const err = await refused(h.put(FILE))
      deepStrictEqual([err.code, gets.length, h.token()], ['binary_session_conflict', 1, undefined], err.message)
    }
  })

  add('of a far end\'s JSON no more is read than an answer needs', async () => {
    const big = { ...ITEM, nextExpectedRanges: ['0-'], filler: 'x'.repeat(1 << 20) }
    // One that states its length, then one that does not.
    for (const stated of [{}, { 'transfer-encoding': 'chunked' }]) {
      if ('graph' === dialect) {
        cleared()
        plan = { far: (_req, n) => 1 === n ? json(200, big, stated) : undefined }
        strictEqual((await refused((await opened(client(base))).h.put(FILE))).code, 'binary_session_conflict')
      }
      cleared()
      plan = { far: (req, n, held) => {
        if (4 !== n) return undefined
        const { status, headers } = speak(held, req)
        return { status, headers: { ...headers, ...stated }, body: JSON.stringify(big) }
      } }
      const { h } = await opened(client(base, chunked()))
      await h.put(FILE)
      const { answer, ...rest } = stored()
      deepStrictEqual([h.info(), answer], [rest, ITEM])
    }
  }, { of: ['graph', 'google', 'ietf'] })

  add('what the last answer holds is data where it is JSON, by its type and by itself', async () => {
    const json_ = JSON.stringify(ITEM)
    for (const [type, body, answer] of [['text/plain', json_], ['application/json', 'fine'], [undefined, json_, ITEM]] as
      [string | undefined, string, any?][]) {
      cleared()
      plan = { far: (req, n, held) => {
        if (4 !== n) return undefined
        const { status, headers } = speak(held, req)
        const { 'content-type': _type, ...rest } = headers!
        return { status, headers: { ...rest, ...(null == type ? {} : { 'content-type': type }) }, body }
      } }
      const { h } = await opened(client(base, chunked()))
      await h.put(FILE)
      const { answer: _answer, ...rest } = stored()
      deepStrictEqual(h.info(), { ...rest, ...(null == answer ? {} : { answer }) }, String(type))
    }
  }, { of: ['graph', 'google', 'ietf'] })

  add('the body of an answer that says all in its headers is let go', async () => {
    let given = 0
    const left: Set<number> = new Set()
    const talks = async (url: string, def: any): Promise<any> => {
      const res = await fetch(url, def)
      if (!url.startsWith(far) || null != res.headers.get('content-type')) return res
      const one = ++given
      left.add(one)
      const body = new ReadableStream({ pull: (c) => c.enqueue(new Uint8Array(9000)), cancel: () => { left.delete(one) } })
      return { status: res.status, ok: res.ok, headers: res.headers, body }
    }
    const sdk = client(base, chunked(), { system: { fetch: talks } })
    const { h } = await opened(sdk)
    let token: any
    await h.put(FILE, undefined, { progress: () => { token = token ?? h.token() } })
    // The platform's fetch leaves out the length that google asks of a request to end it.
    if ('google' !== dialect) await sdk.binary.abort(token)
    for (let i = 0; i < 100 && 0 < left.size; i++) await new Promise((resolve) => setImmediate(resolve))
    // Not the last append where its answer holds a record, as it does but in tus.
    deepStrictEqual([gets.length, given, [...left]],
      'google' === dialect ? [4, 3, []] : [5, 'tus' === dialect ? 5 : 4, []])
  }, { of: ['google', 'ietf', 'tus'] })

  add('an upload that its target refused, whole as it is, is not sent again and leaves no token', async () => {
    plan = { far: (req, n, held) => 4 === n ? { ...speak(held, req), status: 422 } : undefined }
    const { h } = await opened(client(base, chunked()))
    const tokens: any[] = []
    const err = await refused(h.put(FILE, undefined, { progress: () => tokens.push(h.token()) }))
    deepStrictEqual([err.code, err.status, gets.map(said), h.token()],
      ['binary_link_failed', 422, [reading(), ...appends()], undefined])
    ok(tokens.some((token) => null != token) && holds().done)
  }, { of: ['ietf'] })


  add('an answer to a refusal asks for a time to pass, which does, but for no longer than a stall may', async () => {
    const waited = async (opts: any, status: number, headers: any): Promise<number> => {
      cleared()
      plan = { far: (_req, n) => 2 === n ? { status, headers } : undefined }
      const { h } = await opened(client(base, { ...chunked(), ...opts }, {}, unretried()))
      const from = Date.now()
      await h.put(FILE)
      deepStrictEqual(gets.map(said), [reading(), appends()[0], reading(), ...appends()])
      return Date.now() - from
    }
    for (const status of [429, 503]) {
      const brief = await waited({ idle: 300 }, status, { 'retry-after': '60' })
      ok(290 <= brief && brief < 20000, String(brief))
      const second = await waited({}, status, { 'retry-after': '1' })
      ok(990 <= second && second < 20000, String(second))
    }
    // No other refusal is waited for, nor one that names no time.
    ok(await waited({}, 503, {}) < 900)
    ok(await waited({}, 500, { 'retry-after': '60' }) < 20000)
  }, { of: ['tus', 'graph'] })

  add('a session that does not answer in time is given up on', async () => {
    // Its first answer is held by the one limit, and one to bytes by the other.
    for (const [at, limit, kept] of [[1, 'connect', undefined], [3, 'idle', step()]]) {
      cleared()
      plan = { far: (_req, n) => at === n ? { wait: 1000 } : undefined }
      const { h } = await opened(client(base, { ...chunked({ attempts: 1 }), connect: 200, idle: 200 }, {}, unretried()))
      const err = await refused(h.put(FILE))
      deepStrictEqual([err.code, err.status, gets.length, h.token()?.offset], ['timeout', -1, at, kept])
      ok(err.message.includes(limit + ' timeout'), err.message)
    }
  })

  add('a call given up on ends at once, and leaves its token', async () => {
    // While a request is under way, and while a refusal is waited for.
    for (const answered of [{ wait: 20000 }, { status: 503, headers: { 'retry-after': '20' } }] as Said[]) {
      cleared()
      const stop = new AbortController()
      plan = { far: (_req, n) => {
        if (3 !== n) return undefined
        setTimeout(() => stop.abort(new Error('changed my mind')), 30)
        return answered
      } }
      const { h } = await opened(client(base, chunked(), {}, unretried()))
      const from = Date.now()
      const err = await refused(h.put(FILE, undefined, { signal: stop.signal }))
      deepStrictEqual([err.code, err.cause?.message, gets.length], ['request_aborted', 'changed my mind', 3])
      ok(Date.now() - from < 15000)
      strictEqual(h.token().offset, step())
    }
    cleared()
    const { h } = await opened(client(base))
    strictEqual((await refused(h.put(FILE, undefined, { signal: AbortSignal.abort() }))).code, 'request_aborted')
    strictEqual(gets.length, 0)
  })

  add('a session that does not answer is asked again, and in the end given up on', async () => {
    plan = { far: (_req, n) => 2 === n ? { wait: 2000 } : undefined }
    const { h } = await opened(client(base, { ...chunked(), idle: 250 }, {}, unretried()))
    await h.put(FILE)
    ok(FILE.equals(holds().bytes))
    cleared()
    plan = { far: (_req, n) => 2 <= n ? { wait: 2000 } : undefined }
    const { h: mute } = await opened(client(base, { session: { attempts: 1 }, idle: 100 }, {}, unretried()))
    const err = await refused(mute.put(FILE))
    deepStrictEqual([err.code, err.status], ['timeout', -1])
  })

  add('an append that is taken with a time to wait is no file that is not ready', async () => {
    plan = { far: (req, _n, held) => {
      const { headers, ...rest } = speak(held, req)
      return { ...rest, headers: { ...headers, 'retry-after': '30' } }
    } }
    const from = Date.now()
    await (await opened(client(base, chunked()))).h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), ...appends()])
    ok(Date.now() - from < 20000)
  })

  add('a redirect is followed with an append at the session\'s own origin, and to no other', async () => {
    const path = '/sessions/moved?sig=' + signature(77)
    const moving = (location: string): Plan => ({ far: (req, _n, held) => {
      if (path === req.url || 0 === req.body.byteLength) return undefined
      sessions.set(path, held)
      return { status: 307, headers: { location } }
    } })
    plan = moving(path)
    await (await opened(client(base))).h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), appending(0, SIZE), appending(0, SIZE)])
    ok(FILE.equals(holds().bytes))
    cleared()
    plan = moving(base + path)
    const err = await refused((await opened(client(base, {}, {}, unretried()))).h.put(FILE))
    deepStrictEqual([err.code, own.length, gets.length], ['binary_redirect_refused', 0, 2])
    ok(!quoted(err).includes(signature(77)), quoted(err))
  })

  if (has('stream')) {
    add('a stream is read once, so that no append of it is sent again', async () => {
      plan = { far: (_req, n) => 3 === n ? { status: 500 } : undefined }
      let cancelled = 0
      const parts = Array.from({ length: 140 }, (_v, i) => FILE.subarray(i * 5000, (i + 1) * 5000))
      const tape = new ReadableStream({
        pull: (c) => { const part = parts.shift(); null == part ? c.close() : c.enqueue(new Uint8Array(part)) },
        cancel: () => { cancelled++ },
      }, { highWaterMark: 0 })
      const sdk = client(base, chunked(), {}, unretried())
      const { h } = await opened(sdk)
      const err = await refused(h.put(sdk.binary.stream(tape, { size: SIZE })))
      deepStrictEqual([err.code, gets.length, cancelled, h.token().offset], ['binary_source_spent', 3, 1, step()])
      // The rest of a file goes on from the token, as it can be read again.
      await h.put(FILE, { resume: h.token() })
      ok(FILE.equals(holds().bytes))
    })
  }

  add('its progress counts the whole file, and its token is there as it runs', async () => {
    const seen: any[] = []
    const { h } = await opened(client(base, chunked()))
    await h.put(FILE, undefined, { progress: (p: any) => {
      seen.push([p.count, p.total, h.token()?.offset])
      ok(!JSON.stringify(p).includes(signature(links)))
    } })
    // Calls that follow each other at once are told of together.
    deepStrictEqual([seen[0], seen.at(-1)], [[step(), SIZE, step()], [SIZE, SIZE, undefined]])
    seen.slice(0, -1).forEach(([count, , offset]) => strictEqual(count, offset))
  })


  // A completion is the request that carries what the link stated for it.
  const ending = (req: Arrived) => (req.url + req.body).includes('part-')
  const ended = (over: Said = {}): Plan => ({
    link: (n) => ({ part: 'part-' + n }),
    api: (req) => ending(req) ? { ...json(200, { id: 'p1', title: 'finished' }), ...over } : undefined,
  })
  const ends = async (run: () => Promise<void>) => {
    const { complete } = SLOTS.find((slot) => null != slot.complete && slot.entity === current.entity) || {}
    if (null == complete) return
    const fields = Object.fromEntries(Object.keys(complete.fields || {}).map((name) => [name, 'link.part']))
    if (0 === Object.keys(fields).length) return
    current.point.links[0].complete = { ...complete, fields }
    await run()
  }

  add('the operation that ends a write is called once the session has the whole file', () => ends(async () => {
    plan = ended()
    const { ent, h } = await opened(client(base, chunked()))
    strictEqual(await h.put(FILE), ent)
    deepStrictEqual([asked.filter(ending).length, asked.length, gets.length], [1, asks() + 1, 4])
    ok((asked.at(-1)!.url + asked.at(-1)!.body).includes('part-' + links))
    deepStrictEqual([ent.data().title, h.info(), h.token()], ['finished', stored(), undefined])
  }))

  add('a resumed upload ends as the token says, and none that failed does', () => ends(async () => {
    plan = ended()
    const { token } = await stopped()
    strictEqual(asked.filter(ending).length, 0)
    ok(JSON.stringify(token.completes).includes('part-' + links))
    cleared()
    await again(client(base, chunked()), token).put(FILE, { resume: token })
    deepStrictEqual([asked.length, asked.filter(ending).length], [1, 1])
    ok((asked[0].url + asked[0].body).includes('part-' + links))
  }))

  add('where that operation fails, its token is kept to call it again', () => ends(async () => {
    plan = ended(json(409, { reason: 'not yet' }))
    const { h } = await opened(client(base, chunked(), {}, unretried()))
    const err = await refused(h.put(FILE))
    deepStrictEqual([err.code, err.status], ['request_status', 409])
    strictEqual(h.token().offset, SIZE)
    // So it is where the failure is reported without a throw.
    const { h: quiet } = await opened(client(base, chunked(), {}, unretried()))
    await quiet.put(FILE, undefined, { throw: false })
    strictEqual(quiet.token()?.offset, SIZE)
    cleared()
    plan = ended()
    const resumed = h.put(FILE, { resume: h.token() })
    if ('graph' === dialect) {
      // Its URL is gone once it has the file.
      const gone = await refused(resumed)
      deepStrictEqual([gone.code, gone.message.includes('may have arrived')], ['binary_session_expired', true])
      return
    }
    await resumed
    deepStrictEqual([gets.map(said), asked.length, h.token()], [[reading()], 1, undefined])
  }))


  add('a session at one of the API\'s origins is asked as the API is', async () => {
    const feature = turnedOn({}, ['audit', 'cost', 'hmac', 'idempotency', 'metrics', 'telemetry'])
    const sdk = () => client(base, chunked(), credentialed(), feature)
    const ctrl = { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } }
    // An origin that the model declares, then the client's own.
    current.point.links[0].origins = [far]
    if (HASHES) {
      strictEqual((await refused((await opened(sdk())).h.put(FILE, undefined, ctrl))).code, 'hmac_body')
      deepStrictEqual(gets.map(said), [reading()])
      return
    }
    await (await opened(sdk())).h.put(FILE, undefined, ctrl)
    const declared = [...gets]
    current.point.links[0].origins = undefined
    cleared()
    plan = { link: (n) => ({ url: '/sessions/take?sig=' + signature(n) }) }
    await (await opened(sdk())).h.put(FILE, undefined, ctrl)
    deepStrictEqual([declared.map(said), own.map(said), gets.length],
      [[reading(), ...appends()], [reading(), ...appends()], 0])
    ok(FILE.equals(holds().bytes))
    for (const req of [...declared, ...own]) {
      ok(carries(req).includes(CANARY))
      deepStrictEqual([req.headers['x-call'], req.headers['idempotency-key']], ['c1', undefined])
      if ('record' === current.kind) continue
      deepStrictEqual(carries(req), carries(asked[0]))
      strictEqual(null == req.headers[SIGNER.header], null == asked[0].headers[SIGNER.header])
    }
  }, { each: true })

  add('nothing that the client or its features add to a request reaches a session elsewhere', async () => {
    const feature = turnedOn({ hmac: {}, idempotency: {}, retry: { delay: { min: 1, max: 2 } } },
      ['audit', 'cache', 'clienttrack', 'cost', 'debug', 'hmac', 'idempotency', 'metrics', 'ratelimit', 'retry',
        'secrets', 'telemetry', 'timeout'])
    const sdk = client(base, chunked(), credentialed(), feature)
    const { h } = await opened(sdk)
    let token: any
    await h.put(FILE, undefined, { progress: () => { token = token ?? h.token() } })
    await sdk.binary.abort(token)
    const [read, append, end] = [gets[0], gets[1], gets.at(-1)!]
    deepStrictEqual([said(read), said(append), end.method], [reading(), appends()[0], 'DELETE'])
    gets.forEach((req) => bare(req))
    ok(!kept(sdk).includes(signature(1)), kept(sdk))
  })

  if (featured('secrets') && AUTH && undefined !== keyed({})) {
    add('a refusal at a session elsewhere refreshes no token, and one refreshed for the API does not go there', async () => {
      const token = json(200, { access_token: SECRETS[2] })
      const refreshed = () => asked.filter((req) => '/token' === req.url).length
      const refresh = (statuses: number[]) => client(base, chunked({ attempts: 2 }),
        keyed(credentialed({ refresh: 'cred-w8Vz4Cs6' })), { ...turnedOn({ secrets: {
          exchange: { active: true, url: base + '/token', statuses } } }), ...unretried() })
      plan = { api: (req) => '/token' === req.url ? token : undefined, far: (_req, n) => 2 === n ? { status: 401 } : undefined }
      await (await opened(refresh([401]))).h.put(FILE)
      deepStrictEqual([refreshed(), gets.map(said)], [0, [reading(), appends()[0], reading(), ...appends()]])
      gets.forEach((req) => bare(req))
      if ('record' === current.kind) return
      // The API's own refusal refreshes the token before the link is had.
      cleared()
      plan = { api: (req, n) => '/token' === req.url ? token : 1 === n ? { status: 401 } : undefined }
      const sdk = refresh([401])
      const { h } = await opened(sdk)
      let kept: any
      await h.put(FILE, undefined, { progress: () => { kept = kept ?? h.token() } })
      await sdk.binary.abort(kept)
      deepStrictEqual([refreshed(), gets.length], [1, 5])
      gets.forEach((req) => bare(req))
    })
  }

  add('a link that the client may not reach is refused before a request there', async () => {
    const path = '/sessions/take?sig=' + signature(1)
    for (const [url, opts] of [
      ['ftp://localhost' + path], [far.replace('//', '//u:p@') + path], [far + path, { hosts: ['files.example.test'] }],
      ['http://files.example.test' + path], ['http://[']] as [string, any?][]) {
      plan = { link: () => ({ url }) }
      const err = await refused((await opened(client(base, opts))).h.put(FILE))
      strictEqual(err.code, 'binary_link_refused', url)
      ok(!quoted(err).includes(signature(1)), quoted(err))
    }
    strictEqual(gets.length, 0)
    // A token's is held to the same rules, as the one to end it is.
    plan = {}
    const { token } = await stopped()
    cleared()
    const sdk = client(base, { hosts: ['files.example.test'] })
    strictEqual((await refused(again(sdk, token).put(FILE, { resume: token }))).code, 'binary_link_refused')
    strictEqual((await refused(sdk.binary.abort(token))).code, 'binary_link_refused')
    strictEqual(gets.length, 0)
  })

  add('the headers that a link states go with every request there, and are in no token', async () => {
    const ref = 'part-Kd83nQz1vT6'
    plan = { link: () => ({ headers: { 'X-Ref': ref, 'Content-Length': '7' } }) }
    const constant = { headers: { 'x-kind': 'take' } }
    current.point.links[0].send = constant
    const { h, token } = await stopped(once(credentialed()))
    gets.forEach((req) => { bare(req, ['x-kind', 'x-ref']); strictEqual(req.headers['x-ref'], ref) })
    ok(!JSON.stringify(token).includes(ref) && !JSON.stringify(token).includes('x-ref'))
    // What the model states is known without the answer.
    cleared()
    await h.put(FILE, { resume: token })
    gets.forEach((req) => { bare(req, ['x-kind']); strictEqual(req.headers['x-kind'], 'take') })
    // A refusal that repeats what the link stated does not show it.
    plan.far = (req) => 0 === req.body.byteLength ? undefined : json(500, { why: 'no room for ' + ref })
    const err = await refused((await opened(once())).h.put(FILE))
    ok(err.message.includes('no room for ') && !quoted(err).includes(ref), quoted(err))
  })

  add('allow.method holds each request at the session', async () => {
    const mine = String(current.point.method)
    const moves = ['graph', 'google'].includes(dialect) ? 'PUT' : 'PATCH'
    const code = async (method: string[]) => {
      cleared()
      const moving = (await opened(client(base, chunked(), { allow: { method } }))).h.put(FILE)
      const err = await moving.then(() => undefined, (thrown: any) => thrown)
      ok(null == err || err.message.includes('"' + ('spec_method_allow' === err.code ? 'P' : '')) ||
        err.message.includes('"GET"') || err.message.includes('"HEAD"'), err?.message)
      return [err?.code, gets.length]
    }
    deepStrictEqual(await code([mine, 'GET', moves]), [undefined, 4])
    deepStrictEqual(await code([mine, 'GET'].filter((one) => moves !== one)),
      moves === mine ? [undefined, 4] : ['spec_method_allow', 'google' === dialect ? 0 : 1])
    if ('GET' !== mine) {
      deepStrictEqual(await code([mine, moves]), 'google' === dialect ? [undefined, 4] : ['spec_method_allow', 0])
      if ('HEAD' === reading()) deepStrictEqual(await code([mine, moves, 'HEAD']), [undefined, 4])
    }
  }, { each: true })

  add('write: false refuses the session, and what would end it, before any request', async () => {
    const { token } = await stopped()
    cleared()
    const sdk = client(base, { write: false })
    for (const call of [() => written(sdk[current.accessor]()).put(FILE), () => again(sdk, token).put(FILE, { resume: token }),
      () => sdk.binary.abort(token)]) {
      strictEqual((await refused(call())).code, 'binary_denied')
    }
    deepStrictEqual([asked.length, gets.length], [0, 0])
  })


  if (featured('retry')) {
    add('the retry feature repeats no append, and an offset read alone', async () => {
      const feature = turnedOn({ retry: { delay: { min: 1, max: 2 } } })
      const [first] = appends()
      for (const [n, wire] of [[1, [reading(), reading(), ...appends()]],
        [2, [reading(), first, reading(), ...appends()]]] as [number, string[]][]) {
        cleared()
        plan = { far: (_req, at) => n === at ? { status: 503 } : undefined }
        await (await opened(client(base, chunked(), {}, feature))).h.put(FILE)
        deepStrictEqual(gets.map(said), wire)
        ok(FILE.equals(holds().bytes))
      }
      // One that fails for good is sent as often as the attempts option says.
      cleared()
      plan = { far: (req) => 0 < req.body.byteLength ? { status: 503 } : undefined }
      await refused((await opened(client(base, chunked({ attempts: 2 }), {}, feature))).h.put(FILE))
      deepStrictEqual(gets.map(said), [reading(), first, reading(), first])
    })
  }

  if (featured('timeout')) {
    add('the deadline does not hold the session', async () => {
      plan = { far: (_req, n) => 2 === n ? { ...speak(holds(), _req), wait: 400 } : undefined }
      await (await opened(client(base, chunked(), {}, turnedOn({ timeout: { ms: 150 } })))).h.put(FILE)
      ok(FILE.equals(holds().bytes))
    })
  }


  // The operation that a write is filed under, and the key it has there.
  const writing = () => directOps(current.entity, current.slot, 'write')[0] ??
    (['create', 'update', 'patch'].includes(current.op) ? current.op : 'update')
  const keyOf = (op: string, action: any) => current.entity + '.' + op + (action ? ':' + action : '')
  const filed = () => keyOf(writing(), current.slot)
  const linking = () => keyOf(current.op, current.point.select?.$action)

  if (featured('metrics') && featured('audit')) {
    add('an upload is one call, of all its bytes, as is one that is taken up again', async () => {
      const recorded = async (sdk: any, move: () => Promise<any>) => {
        const before = { ops: Object.keys(sdk._metrics.ops), records: sdk._audit.records.length }
        await move()
        strictEqual(sdk._audit.records.length, before.records + 1)
        deepStrictEqual(Object.keys(sdk._metrics.ops).filter((key) => !before.ops.includes(key)), [filed()])
        const { count, ok: right, bytes, via } = sdk._metrics.ops[filed()]
        const { entity, op, action, slot, via: by, bytes: moved, outcome, status } = sdk._audit.records.at(-1)
        return [{ count, right, bytes, via }, { entity, op, action, slot, by, moved, outcome, status }]
      }
      const sdk = () => client(base, chunked(), {}, turnedOn({ metrics: {}, audit: {} }))
      const all = [{ count: 1, right: 1, bytes: { read: 0, written: SIZE }, via: { link: 1 } },
        { entity: current.entity, op: writing(), action: current.slot || undefined, slot: current.slot, by: 'link',
          moved: SIZE, outcome: 'ok', status: stored().status }]
      const first = sdk()
      const { h } = await opened(first)
      deepStrictEqual(await recorded(first, () => h.put(FILE)), all)
      const { token } = await stopped()
      const second = sdk()
      deepStrictEqual(await recorded(second, () => again(second, token).put(FILE, { resume: token })), all)
    }, { each: true })

    add('an upload that fails is one failed call', async () => {
      const sdk = client(base, chunked({ attempts: 1 }), {}, { ...unretried(), ...turnedOn({ metrics: {}, audit: {} }) })
      const { h } = await opened(sdk)
      const before = sdk._audit.records.length
      plan = { far: (_req, n) => 3 === n ? { status: 507 } : undefined }
      await refused(h.put(FILE))
      const { outcome, status } = sdk._audit.records.at(-1)
      deepStrictEqual([sdk._metrics.ops[filed()].err, sdk._audit.records.length - before, outcome, status],
        [1, 1, 'error', 507])
    })
  }

  add('an upload is one run of the pipeline, done after its last append', async () => {
    const seen: string[] = []
    const sdk = client(base, chunked(), { extend: [probing((name) => seen.push(name + ':' + gets.length))] })
    const { h } = await opened(sdk)
    seen.length = 0
    await h.put(FILE)
    deepStrictEqual(seen, ['PrePoint:0', 'PreSpec:0', 'PreRequest:0', 'PreResponse:0', 'PreResult:4', 'PreDone:4'])
    const { token } = await stopped()
    cleared()
    seen.length = 0
    await again(sdk, token).put(FILE, { resume: token })
    deepStrictEqual(seen, ['PrePoint:0', 'PreSpec:0', 'PreRequest:0', 'PreResponse:0', 'PreResult:3', 'PreDone:3'])
  }, { each: true })

  if (featured('cost')) {
    add('an upload is priced by what it asks of the API, and one taken up again asks nothing', async () => {
      const sdk = client(base, chunked(), {}, turnedOn({ cost: { unit: 1 } }))
      const { h } = await opened(sdk)
      const before = sdk._cost.total.amount
      await h.put(FILE)
      strictEqual(sdk._cost.total.amount - before, asks())
      const { token } = await stopped()
      const spent = sdk._cost.total.amount
      await again(sdk, token).put(FILE, { resume: token })
      strictEqual(sdk._cost.total.amount, spent)
    })
  }

  // Clients that name some operations, and refuse any other: a call by a link is
  // let through where both of its own are named.
  const policed = async (sdk: (keys: string[]) => any, code: string, resumes: boolean) => {
    const both = [filed(), linking()]
    for (const keys of [[both[0]], [both[1]], both]) {
      if ('record' === current.kind && !resumes && !keys.includes(both[1])) continue
      const { token } = resumes ? await stopped() : { token: undefined }
      const h = resumes ? again(sdk(keys), token) : (await opened(sdk(keys))).h
      cleared()
      const moving = h.put(FILE, resumes ? { resume: token } : undefined)
      if (both.every((one) => keys.some((key) => [one, one.split(':')[0]].includes(key)))) {
        await moving
        ok(FILE.equals(holds().bytes))
        continue
      }
      strictEqual((await refused(moving)).code, code)
      deepStrictEqual([asked.length, gets.length], [0, 0])
    }
  }
  const allowing = (op: string[]) => client(base, chunked(), { allow: { op } })
  const ruled = (keys: string[]) => client(base, chunked(), {}, turnedOn({ rbac: { deny: true, permissions: ['any'],
    rules: Object.fromEntries(keys.map((key) => [key, 'any'])) } }))

  for (const resumes of [false, true]) {
    const which = resumes ? 'an upload taken up again' : 'an upload'
    add(which + ' needs what the slot\'s own operation and the link\'s are allowed', () =>
      policed(allowing, 'point_op_allow', resumes), { each: true })
    if (featured('rbac')) {
      add(which + ' needs a rule of the slot\'s own operation, and of the link\'s', () =>
        policed(ruled, 'rbac_denied', resumes), { each: true })
    }
  }

  if (featured('idempotency')) {
    add('a key goes with the request for a link and with the completion, each its own', () => ends(async () => {
      plan = ended()
      const { h } = await opened(client(base, chunked(), {}, turnedOn({ idempotency: {} })))
      await h.put(FILE, undefined, { headers: { 'Idempotency-Key': 'mine', 'x-call': 'c1' } })
      const key = (req: Arrived) => req.headers['idempotency-key']
      deepStrictEqual(gets.map(key), [undefined, undefined, undefined, undefined])
      const end = asked.find(ending)!
      ok(null != key(end) && 'mine' !== key(end), String(key(end)))
      strictEqual(end.headers['x-call'], 'c1')
      if ('record' !== current.kind) strictEqual(key(asked[0]), 'mine')
    }))
  }

  if (featured('validate')) {
    add('an upload taken up again is checked for no field, since it asks nothing', async () => {
      const { token } = await stopped()
      cleared()
      const sdk = client(base, chunked(), {}, turnedOn({ validate: { response: true } }))
      await again(sdk, token).put(FILE, { resume: token })
      deepStrictEqual([asked.length, FILE.equals(holds().bytes)], [0, true])
    }, { each: true })
  }

  add('nothing that an upload records, logs or fails with shows its session', async () => {
    const lines: any[] = []
    const line = (rec: any) => { lines.push(rec) }
    const logger = Object.fromEntries(['trace', 'debug', 'info', 'warn', 'error', 'fatal'].map((name) => [name, line]))
    const sdk = client(base, chunked({ attempts: 1 }), credentialed(), { ...unretried(),
      ...turnedOn({ log: { logger }, debug: {}, telemetry: {}, audit: {} }) })
    const content = 'content-Vb5Nq2Xc8Zt'.repeat(40000)
    plan = { far: (req, n) => 3 === n ? json(500, { why: 'no session ' + req.url }) : undefined }
    const { h } = await opened(sdk)
    const ctrl: any = { explain: {} }
    const err = await refused(h.put(content, undefined, ctrl))
    ok(err.message.includes('no session'), err.message)
    const token = h.token()
    await refused(again(sdk, token).put(content, { resume: { ...token, offset: -1 } }))
    // The token outlives its call, and is a secret for as long.
    const later = JSON.stringify(sdk._utility.clean(sdk._rootctx, { seen: token.url, token }))
    for (const text of [quoted(err), JSON.stringify(ctrl.explain), JSON.stringify(lines) + kept(sdk), later]) {
      for (const secret of [signature(1), '/sessions/take?sig', 'content-Vb5Nq2Xc8Zt']) {
        ok(!text.includes(secret), text.slice(0, 2000))
      }
    }
    ok(!featured('log') || 0 < lines.length)
  })

  add('what an upload leaves on its call does not grow with its appends', async () => {
    const chunk = Math.max(GRAIN[dialect], 1000)
    const all = ['audit', 'cache', 'clienttrack', 'cost', 'debug', 'hmac', 'idempotency', 'metrics', 'ratelimit',
      'retry', 'telemetry', 'timeout']
    // Every list, map and set on the call, with how much it holds.
    const sizes = (at: any, name: string, seen: Set<any>): [string, number][] => {
      if (null == at || 'object' !== typeof at || seen.has(at)) return []
      seen.add(at)
      const size = Array.isArray(at) ? at.length : at instanceof Map || at instanceof Set ? at.size : Object.keys(at).length
      return [[name, size], ...Object.entries(at).flatMap(([key, value]) => sizes(value, name + '.' + key, seen))]
    }
    const left = async (count: number, feature: any) => {
      const seen: any[] = []
      const extend = [probing((name, ctx) => { if ('PreDone' === name) seen.push(ctx) })]
      const { h } = await opened(client(base, chunked({ chunk }), credentialed({ extend }), feature))
      cleared()
      seen.length = 0
      await h.put(Buffer.alloc(count * chunk, 7))
      strictEqual(gets.length, count + 1)
      return sizes(seen[0].out, 'out', new Set())
    }
    for (const origins of HASHES ? [undefined] : [undefined, [far]]) {
      current.point.links[0].origins = origins
      for (const feature of [{}, turnedOn({}, all)]) {
        deepStrictEqual(await left(12, feature), await left(3, feature))
      }
    }
  })


  add('abort() ends the session, whatever says that it is no more', async () => {
    for (const status of [undefined, 200, 204, 499, 404, 410]) {
      const { h, token } = await stopped()
      cleared()
      const { far: before } = plan
      plan.far = null == status ? undefined : () => ({ status })
      const sdk = client(base, {}, credentialed())
      strictEqual(await sdk.binary.abort(token), undefined)
      plan.far = before
      deepStrictEqual([gets.map((req) => req.method), asked.length], [['DELETE'], 0])
      bare(gets[0])
      strictEqual(holds().gone, null == status)
      // Another client's slot knows nothing of it.
      strictEqual(h.token().offset, step())
    }
    const sdk = once()
    const { h, token } = await stopped(sdk)
    await sdk.binary.abort(JSON.parse(JSON.stringify(token)))
    strictEqual(h.token(), undefined)
    strictEqual((await refused(h.put(FILE, { resume: token }))).code, 'binary_session_expired')
  })

  add('abort() that is refused fails with the status, and the token stays', async () => {
    const sdk = once()
    const { h, token } = await stopped(sdk)
    for (const status of [400, 403, 500, 503]) {
      cleared()
      plan = { far: (req) => json(status, { why: 'not now ' + req.url }) }
      const err = await refused(sdk.binary.abort(token))
      deepStrictEqual([err.code, err.status, gets.length], ['binary_link_failed', status, 1])
      ok(err.message.includes('not now') && !quoted(err).includes(signature(1)), quoted(err))
      deepStrictEqual(h.token(), token)
    }
    strictEqual(await sdk.binary.abort(token, { throw: false }), undefined)
  })

  add('abort() is held as the operation that handed the session out is', async () => {
    const { token } = await stopped()
    cleared()
    const code = async (opts: any, given: any = token, ctrl?: any) =>
      (await refused(client(base, {}, opts).binary.abort(given, ctrl))).code
    strictEqual(await code({ allow: { op: ['none'] } }), 'point_op_allow')
    strictEqual(await code({ allow: { method: ['GET', 'PUT', 'PATCH'] } }), 'spec_method_allow')
    strictEqual(await code({}, token, { signal: AbortSignal.abort() }), 'request_aborted')
    for (const bad of [null, 'text', {}, { ...token, binary$: 'partial' }, { ...token, slot: undefined },
      { ...token, slot: 'other' }, { ...token, dialect: 'other' }, { ...token, url: 'take' },
      { ...token, url: 'http://u:p@localhost/' }]) {
      strictEqual(await code({}, bad), 'binary_resume_invalid', JSON.stringify(bad))
    }
    const entity = await refused(client(base).binary.abort({ ...token, slot: undefined }))
    ok(entity.message.includes('remove()'), entity.message)
    deepStrictEqual([asked.length, gets.length], [0, 0])
    // The operation is named, and its method that of the session alone.
    await client(base, {}, { allow: { op: [linking()], method: ['DELETE'] } }).binary.abort(token)
    strictEqual(gets.length, 1)
  }, { each: true })


  add('link() answers the session\'s URL as data, and no method', async () => {
    plan = { link: () => ({ until: inFuture(3600000), headers: { 'x-ref': 'r1' }, fields: { key: 'k1' } }) }
    // No append is a form, whatever else the model says of the link.
    Object.assign(current.point.links[0], { fields: 'link.fields', send: { file: 'file' } })
    const { h } = await opened(client(base))
    const { url, session, headers, expires, ...rest } = await h.link('write')
    deepStrictEqual([url, session, headers, rest], [far + '/sessions/take?sig=' + signature(links), dialect, { 'x-ref': 'r1' }, {}])
    ok(Date.now() < Date.parse(expires))
    strictEqual(gets.length, 0)
  }, { each: true })

  add('of a link to the file and one to a session, the file goes by the first that the answer holds', async () => {
    const [fact] = current.point.links
    current.point.links = [fact, { ...STATED, url: 'link.single', slot: current.slot }]
    const plain = (req: Arrived, held: any) => ({ ...held, body: held.body.replace('"link":{',
      '"link":{"single":"' + far + '/files/single",') })
    plan = { api: (req) => plain(req, handed(current, link(++links))) }
    const { h } = await opened(client(base, {}, {}, unretried()))
    // The far end has no such file, whose refusal says where it went.
    strictEqual((await refused(h.put(FILE))).status, 404)
    ok(gets.every((req) => '/files/single' === req.url && 'PUT' === req.method))
    cleared()
    plan = {}
    await (await opened(client(base))).h.put(FILE)
    deepStrictEqual(gets.map(said), [reading(), appending(0, SIZE)])
    // A session is taken up again in the session, whatever the answer would hold.
    const { token } = await stopped()
    cleared()
    await again(client(base, chunked()), token).put(FILE, { resume: token })
    deepStrictEqual(gets.map(said), [reading(), ...appends(step())])
  }, { each: true })

  add('a condition or args go to the request for the link', async () => {
    const { h } = await opened(client(base))
    if ('record' === current.kind) return
    await h.put(FILE, { args: { quality: 'high' } })
    ok((asked[0].url + asked[0].body).includes('high'))
    ok(gets.every((req) => !(req.url + JSON.stringify(req.headers)).includes('high')))
    cleared()
    await h.put(FILE, { ifMatch: '"v3"' })
    strictEqual(asked[0].headers['if-match'], '"v3"')
    ok(gets.every((req) => undefined === req.headers['if-match']))
    // A session taken up again asks for no link.
    const { token } = await stopped()
    cleared()
    strictEqual((await refused(h.put(FILE, { resume: token, ifMatch: '"v3"' }))).code, 'binary_link_refused')
    deepStrictEqual([asked.length, gets.length], [0, 0])
  })


  add('without a plugin that it needs a file is refused by that name, before any request', async () => {
    const { token } = await stopped()
    for (const name of [PLUGIN[dialect], 'indirect']) {
      cleared()
      const sdk = client(base)
      const { h } = await opened(sdk)
      delete sdk._binary._plugins[name]
      const calls = [() => h.put(FILE), () => again(sdk, token).put(FILE, { resume: token }), () => sdk.binary.abort(token)]
      for (const call of 'indirect' === name ? [...calls, () => h.link('write')] : calls) {
        const err = await refused(call())
        deepStrictEqual([err.code, err.message.includes(name)], ['binary_feature_inactive', true], err.message)
      }
      deepStrictEqual([asked.length, gets.length], [0, 0])
      if ('indirect' !== name) strictEqual((await h.link('write')).session, dialect)
    }
  })

  add('in a browser, google\'s dialect is refused before any request, and no other', async () => {
    const scope: any = globalThis
    for (const name of ['document', 'importScripts']) {
      cleared()
      const { h } = await opened(client(base))
      scope[name] = {}
      try {
        const err = await h.put(FILE).then(() => undefined, (thrown: any) => thrown)
        deepStrictEqual([err?.code, err?.message.includes('server')],
          'google' === dialect ? ['binary_feature_inactive', true] : [undefined, undefined])
      }
      finally {
        delete scope[name]
      }
      strictEqual(0 === gets.length, 'google' === dialect)
    }
  })

  add('an answer that the platform hides is refused for what it is', async () => {
    const hides = async (url: string, def: any) => url.startsWith(far) ?
      { status: 0, type: 'opaqueredirect', ok: false, headers: new Headers(), body: null } : fetch(url, def)
    const { h } = await opened(client(base, {}, { system: { fetch: hides } }, unretried()))
    const err = await refused(h.put(FILE))
    strictEqual(err.code, 'binary_link_failed')
    ok(err.message.includes('redirect'), err.message)
  })

  add('a call that does not throw answers the entity', async () => {
    const { ent, h } = await opened(once())
    plan = { far: (_req, n) => 3 === n ? { status: 500 } : undefined }
    strictEqual(await h.put(FILE, undefined, { throw: false }), ent)
    deepStrictEqual([gets.length, h.token().offset, h.info()], [3, step(), undefined])
  })


  // A link that the caller holds, which no operation handed out.
  const mine = (sdk: any, opts: any = {}, n = 1): any => {
    const { url } = link(n)
    return sdk.binary.link(url, { session: dialect, ...opts })
  }

  add('a session at a link of the caller\'s own', async () => {
    const sdk = client(base, chunked({ attempts: 1 }), credentialed(), unretried())
    const by = mine(sdk, { headers: { 'X-Ref': 'r1' }, expires: inFuture(3600000) })
    strictEqual(await by.put(FILE), by)
    deepStrictEqual([gets.map(said), asked.length, by.token()], [[reading(), ...appends()], 0, undefined])
    deepStrictEqual(by.info(), stored())
    gets.forEach((req) => bare(req, ['x-ref']))
    ok(FILE.equals(holds().bytes))

    // Nothing shows the link where it fails before the session has said a thing.
    cleared()
    plan = { far: (req) => json(500, { why: 'broken: ' + req.url }) }
    const unread = await refused(mine(sdk, {}, 4).put(FILE))
    deepStrictEqual([unread.code, unread.status, gets.length], ['binary_link_failed', 500, 1])
    deepStrictEqual([unread.message.includes('broken: '), quoted(unread).includes(signature(4))],
      ['HEAD' !== reading(), false], quoted(unread))

    // One that fails goes on by its token, at that link alone.
    cleared()
    plan = { far: (_req, n) => 3 === n ? { status: 500 } : undefined }
    const until = inFuture(3600000)
    const next = mine(sdk, { expires: until }, 2)
    const err = await refused(next.put(FILE))
    deepStrictEqual([err.code, err.status], ['binary_link_failed', 500])
    ok(err.message.includes(': direct: ') && !quoted(err).includes(signature(2)), quoted(err))
    const token = next.token()
    deepStrictEqual([token.entity, token.slot, token.match, token.offset, until < token.expires, token.expires],
      ['link', '', {}, step(), 'graph' === dialect, 'graph' === dialect ? token.expires : until])
    plan = {}
    cleared()
    strictEqual((await refused(mine(sdk, {}, 3).put(FILE, { resume: token }))).code, 'binary_resume_invalid')
    strictEqual(gets.length, 0)
    // The end in the token counts, not the one that the link was given with.
    const held = client(base, chunked()).binary.link(token.url, { session: dialect, expires: inFuture(-1000) })
    await held.put(FILE, { resume: token })
    deepStrictEqual(gets.map(said), [reading(), ...appends(step())])
    strictEqual((await refused(held.put(FILE, { resume: { ...token, expires: inFuture(-1) } }))).code, 'binary_session_expired')
  })

  add('a session at a link of the caller\'s own that another call began is refused as well', async () => {
    plan = { opens: { bytes: theirs(), size: SIZE } }
    const by = mine(client(base, chunked()))
    const err = await refused(by.put(FILE))
    deepStrictEqual([err.code, gets.map(said)], ['binary_session_conflict', [reading()]])
    const token = by.token()
    deepStrictEqual([token.entity, token.size, token.offset, token.sha256], ['link', SIZE, step(), undefined])
    cleared()
    strictEqual(await by.put(FILE, { resume: token }), by)
    deepStrictEqual(gets.map(said), [reading(), ...appends(step())])
  })

  add('a session at a link of the caller\'s own is ended by its token', async () => {
    const sdk = client(base, chunked({ attempts: 1 }), {}, unretried())
    plan = { far: (_req, n) => 3 === n ? { status: 500 } : undefined }
    const by = mine(sdk)
    await refused(by.put(FILE))
    const token = by.token()
    const only = client(base, {}, { allow: { op: ['none'] } })
    ok((await refused(only.binary.abort(token))).message.includes('direct: operation not allowed'))
    await sdk.binary.abort(token)
    deepStrictEqual([gets.length, holds().gone, by.token()], [4, true, undefined])
  })

  add('what a link of the caller\'s own says of its session is held', async () => {
    const sdk = client(base)
    const code = async (moving: () => Promise<any>) => {
      try { return (await refused(moving())).code } catch (err: any) { return err.code }
    }
    for (const session of ['parts', '', 'constructor', {}, 1]) {
      strictEqual(await code(async () => mine(sdk, { session })), 'binary_link_refused', String(session))
    }
    strictEqual(await code(() => mine(sdk).bytes()), 'binary_link_refused')
    strictEqual(await code(() => mine(sdk, { expires: inFuture(-1000) }).put(FILE)), 'binary_link_expired')
    strictEqual(await code(() => mine(sdk).put(FILE, { ifMatch: ETAG })), 'binary_link_refused')
    const { url } = link(9)
    const plain = sdk.binary.link(url)
    strictEqual(await code(() => plain.put(FILE, { resume: { binary$: 'session' } })), 'binary_resume_invalid')
    strictEqual(gets.length, 0)
  })


  // Test mode: no listener. The mock hands the sessions out, and answers at them.
  const seeded = { id: 'p1' }
  const offline = (opts: any = {}) => (ProjectNameSDK as any).test({
    entity: { [current.entity]: { p1: needs(current.point).match } },
  }, atPath({ feature: { binary: { active: true, ...opts }, ...unretried() } }))
  const inSlot = (sdk: any) => {
    const { size, etag } = sdk._features.find((one: any) => 'test' === one.name)
      .slots()[current.entity]?.p1?.[current.slot] ?? {}
    return [size, etag]
  }
  const whole = (file: Uint8Array) =>
    [file.byteLength, '"' + Crypto.createHash('sha256').update(file).digest('hex').slice(0, 32) + '"']

  // The methods of the requests that go to a session, the nth of which is lost.
  const watched = (sdk: any, nth = 0): string[] => {
    const seen: string[] = []
    const inner = sdk._utility.fetcher
    sdk._utility.fetcher = async (ctx: any, url: string, def: any) => {
      if (null == def.transfer?.link?.session) return inner(ctx, url, def)
      return nth === seen.push(def.method) ? ctx.error('lost', 'The connection was lost') : inner(ctx, url, def)
    }
    return seen
  }

  add('in test mode a file goes in a session of the mock\'s, and the slot has it', async () => {
    const sdk = offline(chunked())
    const { ent, h } = await opened(sdk, seeded)
    const seen = watched(sdk)
    strictEqual(await h.put(FILE), ent)
    deepStrictEqual(inSlot(sdk), whole(FILE))
    deepStrictEqual(seen, [reading(), ...appends()].map((one) => one.split(' ')[0]))
    const { status, size, answer } = h.info()
    deepStrictEqual([status, size, answer?.id],
      [stored().status, SIZE, ['graph', 'google'].includes(dialect) ? 'p1' : undefined])
    deepStrictEqual([h.token(), asked.length + own.length + gets.length], [undefined, 0])
  }, { each: true })

  add('in test mode an upload that fails goes on by its token, at the mock that holds it', async () => {
    const sdk = offline(chunked({ attempts: 1 }))
    const { h } = await opened(sdk, seeded)
    watched(sdk, 3)
    strictEqual((await refused(h.put(FILE))).code, 'lost')
    const token = h.token()
    deepStrictEqual([token.offset, inSlot(sdk)], [step(), [undefined, undefined]])
    strictEqual((await refused(h.put(THEIRS, { resume: token }))).code, 'binary_resume_invalid')
    strictEqual((await refused(again(offline(), token).put(FILE, { resume: token }))).code, 'binary_session_expired')
    await h.put(FILE, { resume: token })
    deepStrictEqual([inSlot(sdk), h.token()], [whole(FILE), undefined])
  }, { each: true })

  add('in test mode abort() forgets what a session holds', async () => {
    const sdk = offline(chunked({ attempts: 1 }))
    const { h } = await opened(sdk, seeded)
    watched(sdk, 3)
    await refused(h.put(FILE))
    const token = h.token()
    await sdk.binary.abort(token)
    strictEqual(h.token(), undefined)
    strictEqual((await refused(h.put(FILE, { resume: token }))).code, 'binary_session_expired')
    await sdk.binary.abort(token)
    deepStrictEqual(inSlot(sdk), [undefined, undefined])
  })

  add('in test mode a session takes each byte once, where two calls send it one file', async () => {
    const sdk = offline(chunked())
    const { url } = await (await opened(sdk, seeded)).h.link('write')
    // Neither appends before each has read that the session holds nothing.
    let reads = 0
    let ready: any
    const each = new Promise((resolve) => { ready = resolve })
    const inner = sdk._utility.fetcher
    sdk._utility.fetcher = async (ctx: any, to: string, def: any) => {
      if (true === def.transfer?.append) await each
      const answer = await inner(ctx, to, def)
      if (false === def.transfer?.append && 2 === ++reads) ready()
      return answer
    }
    const put = () => sdk.binary.link(url, { session: dialect }).put(FILE)
    const both = await Promise.allSettled([put(), put()])
    ok(both.some(({ status }) => 'fulfilled' === status))
    deepStrictEqual(inSlot(sdk), whole(FILE))
  })

  add('in test mode an empty file', async () => {
    const sdk = offline()
    const { h } = await opened(sdk, seeded)
    const seen = watched(sdk)
    await h.put(new Uint8Array(0))
    deepStrictEqual(inSlot(sdk), whole(new Uint8Array(0)))
    strictEqual(seen.length, 'ietf' === dialect ? 2 : 1)
  }, { of: ['google', 'ietf', 'tus'] })

  add('in test mode a session is one of the mock\'s own, for its dialect and until its end', async () => {
    const sdk = offline()
    const { h } = await opened(sdk, seeded)
    const { url, session, expires } = await h.link('write')
    strictEqual(session, dialect)
    ok(/^https:\/\/[^/]+\.invalid\//.test(url) && Date.now() < Date.parse(expires), url + ' ' + expires)
    const put = (to: string, kind = dialect) => sdk.binary.link(to, { session: kind }).put(FILE)
    const gone = async (moving: Promise<any>) => {
      const { code, status } = await refused(moving)
      deepStrictEqual([code, status], ['binary_session_expired', 404])
    }
    for (const other of ['https://uploads.example.test/%zz', url.split('?')[0], url.replace('/p1/', '/p2/'),
      url.replace('expires=', 'expires=9'), url.replace('upload=', 'upload=9')]) {
      await gone(put(other))
    }
    for (const kind of KNOWN.filter((one) => one !== dialect)) {
      await gone(put(url, kind))
    }
    strictEqual((await refused(sdk.binary.link(url).put(FILE))).status, 403)
    deepStrictEqual(inSlot(sdk), [undefined, undefined])
    await put(url)
    deepStrictEqual(inSlot(sdk), whole(FILE))
    strictEqual((await refused(put(url))).code, 'graph' === dialect ? 'binary_session_expired' : 'binary_session_conflict')

    // Two that are handed out at one time are two.
    const later = (await opened(sdk, seeded)).h
    mock.timers.enable({ apis: ['Date'], now: Date.now() })
    try {
      const [next, other] = [await later.link('write'), await later.link('write')]
      strictEqual(next.url === other.url, 'record' === current.kind)
      mock.timers.setTime(Date.now() + 86400000)
      await gone(put(next.url))
    }
    finally {
      mock.timers.reset()
    }
  })

  add('in test mode an answer holds no link to a session that this SDK cannot write in', async () => {
    const answered = async (sdk: any) => {
      const ent = await sdk[current.accessor]()[current.op]({ ...needs(current.point).data, ...seeded })
      return (Array.isArray(ent) ? ent[0] : ent).data().link?.href
    }
    const sdk = offline()
    ok(/^https:/.test(await answered(sdk)))
    delete sdk._binary._plugins[PLUGIN[dialect]]
    strictEqual(await answered(sdk), undefined)
    strictEqual(await answered(offline({ active: false })), undefined)
    current.point.links[0].dir = 'read'
    strictEqual(await answered(offline()), undefined)
  })


  const driving = (slot: LinkSlot, one: string, name: string, run: () => Promise<void>) =>
    test(label(slot) + ' ' + one + ': ' + name, async () => {
      current = slot
      dialect = one
      await stating(slot, [{ ...STATED, session: one, slot: slot.slot }], () => counted(run))
    })

  for (const [i, slot] of DRIVEN.entries()) {
    for (const one of KNOWN) {
      for (const { name, run, each, of } of CASES) {
        if ((0 < i && true !== each) || false === of?.includes(one)) continue
        driving(slot, one, name, run)
      }
    }
  }


  // The slots of the SDK's own, with the links that its model states.
  for (const slot of SLOTS) {
    const [fact] = slot.point.links.filter((one: any) => slot.slot === one.slot && DIALECTS.includes(one.session))
    const stated = (name: string, run: () => Promise<void>) => test(label(slot) + ': ' + name, async () => {
      current = slot
      dialect = fact.session
      await stating(slot, [fact], () => counted(run))
    })
    const lacks = !has(PLUGIN[fact.session])

    stated(lacks ? 'a file is refused by the name of the plugin it needs' : 'a file goes as the model states its session',
      async () => {
        const until = inFuture(3600000)
        plan = { link: () => ({ until, headers: { 'x-ref': 'r1' } }) }
        const { ent } = await opened(client(base, chunked(), credentialed()))
        const h = '' === slot.slot ? ent.binary() : ent.binary(slot.slot)
        if (lacks) {
          const err = await refused(written(ent).put(FILE))
          deepStrictEqual([err.code, err.message.includes(PLUGIN[dialect]), asked.length + gets.length],
            ['binary_feature_inactive', true, 0])
          return
        }
        strictEqual((await h.link('write')).session, dialect)
        cleared()
        await written(ent).put(FILE)
        deepStrictEqual(gets.map(said), [reading(), ...appends()])
        const { headers = {}, send, complete } = fact
        const named = 'string' === typeof headers ? ['x-ref'] : Object.keys(headers)
        gets.forEach((req) => bare(req, [...named, ...Object.keys(send?.headers ?? {})]))
        strictEqual(asked.length, asks() + (null == complete ? 0 : 1))
        ok([...sessions.values()].some((held) => FILE.equals(held.bytes)))
      })

    if (!lacks) {
      stated('in test mode a file put in the session is the one that is read', async () => {
        const sdk = offline()
        const { ent } = await opened(sdk, seeded)
        strictEqual(await written(ent).put(FILE), ent)
        deepStrictEqual(inSlot(sdk), whole(FILE))
        if (directly(slot.entity, slot.slot, 'read') || linkSlots().some((one) =>
          'read' === one.way && 'record' !== one.kind && slot.entity === one.entity && slot.slot === one.slot)) {
          const h = '' === slot.slot ? ent.binary() : ent.binary(slot.slot)
          ok(FILE.equals(Buffer.from(await h.bytes())))
        }
      })
    }

    if (!directly(slot.entity, slot.slot, 'write')) continue
    stated('what its own operation takes goes to it, a larger file in a session, and a token always', async () => {
      const sdk = client(base, chunked(), {}, unretried())
      const goes = async (max: number, source: any, opts?: any) => {
        cleared()
        const { ent } = await opened(sdk)
        const err = await written(ent, max).put(source, opts).then(() => undefined, (thrown: any) => thrown)
        return err?.code ?? (0 === gets.length ? 'direct' : 'session')
      }
      const without = lacks ? 'binary_feature_inactive' : 'session'
      deepStrictEqual([await goes(SIZE, FILE), await goes(SIZE - 1, FILE)], ['direct', without])
      if (has('stream')) {
        // A size that is stated decides for a source that does not know it.
        const stream = () => sdk.binary.stream(new Blob([new Uint8Array(FILE)]).stream())
        deepStrictEqual([await goes(1, stream()), await goes(1, stream(), { size: SIZE })], ['direct', without])
      }
      if (lacks) return
      const { token } = await stopped()
      strictEqual(await goes(SIZE, FILE, { resume: token }), 'session')
      deepStrictEqual(gets.map(said), [reading(), ...appends(step())])
    })
  }

  for (const slot of linkSlots().filter((one) => 'write' === one.way &&
    !SLOTS.some((other) => one.entity === other.entity && one.slot === other.slot)).slice(0, 1)) {
    test(label(slot) + ': a slot that no session writes takes no token', () => counted(async () => {
      const { h } = await holding(client(base), slot)
      cleared()
      strictEqual((await refused(h.put(FILE, { resume: { binary$: 'session' } }))).code, 'binary_resume_invalid')
      deepStrictEqual([asked.length, gets.length], [0, 0])
    }))
  }

  for (const slot of linkSlots().filter((one) => 'read' === one.way).slice(0, 1)) {
    test(label(slot) + ': a link that opens a session is none to a file that is read', () => counted(async () => {
      const facts = CONFIG.entity[slot.entity].op[slot.op].points.flatMap((point: any) => point.links ?? [])
        .filter((one: any) => slot.slot === one.slot && 'read' === one.dir)
      facts.forEach((one: any) => { one.session = 'graph' })
      try {
        const { h } = await holding(client(base), slot)
        // Without a link to it no endpoint of the operation is one for this slot.
        const none = null == slot.point.select?.$action ? 'point_action_required' : 'point_action_invalid'
        deepStrictEqual([(await refused(h.bytes())).code, gets.length], [none, 0])
      }
      finally {
        facts.forEach((one: any) => { delete one.session })
      }
    }))
  }
})
