import { after } from 'node:test'

import { createServer } from 'node:http'
import { createHash } from 'node:crypto'
import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { BaseFeature, ProjectNameSDK } from '../../..'
import { atHome, atPath, credential, extendedClient, place as setAt } from '../../utility/index'


// What the suites of the binary feature share.

type Slot = { entity: string, accessor: string, slot: string, op: string, point: any }

// How a slot's link is come by: an action hands one out at each call, a load
// answers the record that states one, and what a create or an update answered
// is the only record that will.
type Kind = 'action' | 'load' | 'record'

// `complete` is the operation that ends a write, as the model states it.
type LinkSlot = Slot & { way: string, kind: Kind, complete?: any }

type Arrived = { method: string, url: string, headers: Record<string, any>, body: Buffer }

// An answer: `cut` ends its body early, `stall` leaves it open, `wait` is how
// long it takes to come, and one that is `lost` never does.
type Said = {
  status?: number, headers?: Record<string, any>, body?: any, cut?: number, stall?: number,
  wait?: number, lost?: boolean
}

type Link = {
  url?: any, until?: any, method?: any, headers?: Record<string, any>, digest?: any,
  fields?: Record<string, any>, part?: any
}


const PROBE: any = new (ProjectNameSDK as any)(atPath({ base: 'http://127.0.0.1:1', auth: { active: false } }))
const CONFIG: any = PROBE._rootctx.config
// The plugins this SDK was generated with, as the active feature holds them.
const PLUGINS: string[] = Object.keys(new (ProjectNameSDK as any)(atPath({
  base: 'http://127.0.0.1:1', auth: { active: false }, feature: { binary: { active: true } },
}))._binary._plugins).sort()
const has = (plugin: string) => PLUGINS.includes(plugin)
const featured = (name: string) => {
  try { return null != CONFIG.makeFeature?.(name) } catch (_e) { return false }
}


function accessors(client: any): Record<string, string> {
  const out: Record<string, string> = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) continue
    let inst: any
    try { inst = client[m]() } catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != CONFIG.entity[inst.name]) {
      out[inst.name] = m
    }
  }
  return out
}


// What a call on a point needs: a value for each path parameter and each
// field its selector requires (the match), and those with its action (the data).
function needs(point: any): { match: Record<string, string>, data: Record<string, any> } {
  const match: Record<string, string> = {}
  for (const part of point.parts || []) {
    const m = /^\{(.+)\}$/.exec(String(part))
    if (null != m) match[m[1]] = 'p1'
  }
  for (const p of point.args?.params || []) {
    if ('string' === typeof p?.name) match[p.name] = 'p1'
  }
  for (const name of point.select?.exist || []) {
    match[name] = 'p1'
  }
  const action = point.select?.$action
  return { match, data: { ...match, ...(null == action ? {} : { $action: action }) } }
}


// Headers that state a transfer's length, range or condition.
const TRANSFER_HEADERS = ['accept-encoding', 'content-length', 'if-match', 'if-none-match',
  'if-range', 'range']


// Headers that the client, a transfer, or a feature that is on, sends by itself.
const SET_HEADERS = [...TRANSFER_HEADERS, 'accept', 'content-digest', 'content-type', 'cookie',
  'idempotency-key', 'repr-digest', 'traceparent', 'user-agent', 'x-client-id', 'x-request-id',
  'x-span-id', 'x-trace-id', ...Object.keys(CONFIG.options?.headers || {}).map((name) => name.toLowerCase())]


// A block that needs what this SDK lacks is left out, and says so once,
// with its counted line at zero.
function lacking(block: string, why: string | false): string | false {
  if (false !== why) {
    const at = 'binary: ' + ('' === block ? '' : block + ' ')
    console.log(at + 'skipped, ' + why)
    console.log(at + 'ran 0 case(s), 0 failed')
  }
  return why
}


// The listener finds a file by its route, to which a project may add a prefix.
function client(base: string, opts: Record<string, any> = {}, sdkopts: Record<string, any> = {},
  feature: Record<string, any> = {}): any {
  return extendedClient({
    base, auth: { active: false }, path: { prefix: '', suffix: '' }, ...sdkopts,
    feature: { ...sdkopts.feature, binary: { active: true, ...opts }, ...feature },
  })
}


// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
function held(slot: Slot): Record<string, any> {
  const { match } = needs(slot.point)
  const sent = 1 === CONFIG.entity[slot.entity].op[slot.op].points.length ? SET_HEADERS : TRANSFER_HEADERS
  for (const arg of slot.point.args?.header || []) {
    if (sent.includes(String(arg.orig || arg.name).toLowerCase())) delete match[arg.name]
  }
  return match
}


function handle(sdk: any, slot: Slot): any {
  const ent = sdk[slot.accessor]()
  ent.data(held(slot))
  ent.match(held(slot))
  return { ent, h: '' === slot.slot ? ent.binary() : ent.binary(slot.slot) }
}


async function refused(what: Promise<any>): Promise<any> {
  try {
    await what
  }
  catch (err: any) {
    return err
  }
  throw new Error('expected a refusal')
}


function sha(alg: string, body: Buffer): string {
  return alg + '=:' + createHash(alg.replace('-', '')).update(body).digest('base64') + ':'
}


const TMPDIRS: string[] = []

function tmpdir(): string {
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'binary-test-'))
  TMPDIRS.push(dir)
  return dir
}


// Best effort: a directory the platform still holds open is left.
after(() => {
  for (const dir of TMPDIRS.splice(0)) {
    try { Fs.rmSync(dir, { recursive: true, force: true }) } catch (_e) { }
  }
})


function partials(dir: string): string[] {
  return Fs.readdirSync(dir).filter((f) => f.endsWith('.part'))
}


// The slots, as the generator makes them: each link a point states, by its slot
// and direction, an action's first, then a plain load's, then a plain create's.
// One that opens an upload session of `sessions` comes after any to the file.
function linkSlots(sessions: string[] = []): LinkSlot[] {
  const acc = accessors(PROBE)
  const out: LinkSlot[] = []
  for (const entity of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[entity]
    const ops = CONFIG.entity[entity].op || {}
    if (null == accessor) continue
    const found: (LinkSlot & { rank: number })[] = []
    for (const op of ['load', 'list', 'create', 'update', 'patch', 'remove']) {
      for (const point of ops[op]?.points || []) {
        const plain = null == point.select?.$action
        const kind: Kind = !plain ? 'action' : 'load' === op ? 'load' : 'record'
        const rank = !plain ? 0 : 'load' === op ? 1 : 'create' === op ? 2 : 3
        for (const { slot, dir: way, session, complete } of point.links || []) {
          if (null == session || ('write' === way && sessions.includes(session))) {
            found.push({ entity, accessor, slot, op, point, way, kind, complete, rank: rank + (null == session ? 0 : 4) })
          }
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


// The first of these slots that takes a file of any size at its own endpoint, by no link.
function takesAny(slots: Slot[]): Slot | undefined {
  const linked = has('indirect') ? linkSlots(['graph', 'google', 'ietf', 'tus']) : []
  return slots.find(({ entity, slot }) => !linked.some((one) =>
    'write' === one.way && entity === one.entity && slot === one.slot))
}


// The operations that move the slot's bytes themselves, each with the type it declares.
function directWays(entity: string, slot: string, way: string): { op: string, media?: string }[] {
  const side = 'read' === way ? 'response' : 'body'
  return ('read' === way ? ['load'] : ['create', 'update', 'patch']).flatMap((op) =>
    (CONFIG.entity[entity].op?.[op]?.points || []).filter((point: any) => 'raw' === point[side]?.kind &&
      true === point[side].binary && slot === (point.select?.$action ?? '')).slice(0, 1)
      .map((point: any) => ({ op, media: point[side].media })))
}

const directOps = (entity: string, slot: string, way: string) => directWays(entity, slot, way).map(({ op }) => op)
const directly = (entity: string, slot: string, way: string) => 0 < directOps(entity, slot, way).length

const label = (slot: LinkSlot) => slot.entity + '.' + slot.op + ('' === slot.slot ? '' : ':' + slot.slot)


// The handle of an entity that has what the slot's link comes from: what the
// operation needs, or the record that a call of it answered.
async function holding(sdk: any, slot: LinkSlot, more: any = {}): Promise<{ ent: any, h: any }> {
  if ('record' !== slot.kind) {
    return handle(sdk, slot)
  }
  const { data } = needs(slot.point)
  const answered = await sdk[slot.accessor]()[slot.op]({ ...data, ...more })
  const ent = Array.isArray(answered) ? answered[0] : answered
  return { ent, h: '' === slot.slot ? ent.binary() : ent.binary(slot.slot) }
}


// Runs with the slot's links stated as `facts`, in place of the model's.
async function stating(slot: LinkSlot, facts: any[], run: () => Promise<void>): Promise<void> {
  const entity = CONFIG.entity[slot.entity]
  const kept = { point: slot.point.links, entity: entity.links }
  slot.point.links = facts
  entity.links = [...(entity.links || []), ...facts.map((fact) => fact.url)]
  try {
    await run()
  }
  finally {
    slot.point.links = kept.point
    entity.links = kept.entity
  }
}


function place(into: any, path: string, value: any): void {
  const names = path.split('.')
  const last = names.pop() as string
  names.reduce((at: any, name) => at[name] = at[name] ?? {}, into)[last] = value
}


// What an answer that hands out a link holds: each part where the slot's
// link says it stands, in the record that the response transform takes.
function handed({ point, op, kind }: LinkSlot, link: Link): Said {
  const fact = point.links[0]
  // What an entity comes from need not say every argument its operation took.
  const record: any = { ...('record' === kind ? {} : needs(point).match), id: 'p1' }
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
  const answer = 'list' === op ? [record] : record
  const body: any = null == at ? answer : {}
  if (null != at) place(body, at, answer)
  return { headers, body: JSON.stringify(body) }
}


function say(res: any, said: Said): void {
  if (true === said.lost) {
    return res.destroy()
  }
  const body = null == said.body ? Buffer.alloc(0) :
    Buffer.isBuffer(said.body) ? said.body : Buffer.from(String(said.body))
  const given = said.cut ?? said.stall
  const length = null != said.headers?.['transfer-encoding'] ? {} : { 'content-length': body.byteLength }
  res.writeHead(said.status ?? 200, { ...length, ...said.headers })
  if (null == given) {
    return res.end(body)
  }
  res.write(body.subarray(0, given), () => null == said.stall && setImmediate(() => res.destroy()))
}


// A server that says what `answer` does. A request that `within` gives a number
// of bytes loses its connection once so many of its body have come.
function listen(host: string, answer: (req: Arrived) => Said,
  within: (req: Arrived) => number | undefined = () => undefined): Promise<any> {
  return new Promise((resolve) => {
    const server = createServer((req, res) => {
      const chunks: Buffer[] = []
      const arrived = (): Arrived => ({ method: String(req.method), url: String(req.url),
        headers: req.headers, body: Buffer.concat(chunks) })
      const most = within(arrived())
      let came = 0
      req.on('data', (c: Buffer) => {
        chunks.push(c)
        came += c.byteLength
        if (null != most && most <= came && !req.destroyed) {
          req.destroy()
          answer({ ...arrived(), body: arrived().body.subarray(0, most) })
        }
      })
      req.on('end', () => {
        if (req.destroyed && null != most && most <= came) return
        const said = answer(arrived())
        null == said.wait ? say(res, said) : setTimeout(() => say(res, said), said.wait)
      })
    })
    server.listen(0, host, () => resolve(server))
  })
}


// Each link's own signature, a secret by its length.
const signature = (n: number) => 'Zq8tLmW2xYb4Rk0c' + n
const CANARY = 'canary-t7Yh3Kq9'

// The headers of a request that a bare one does not have, which a transport
// sends by itself.
const BARE = ['accept', 'accept-encoding', 'accept-language', 'connection', 'host', 'sec-fetch-mode',
  'user-agent']
const strange = (req: Arrived, but: string[] = []) =>
  Object.keys(req.headers).filter((name) => ![...BARE, ...but].includes(name))

const quoted = (err: any) => [String(err.message), String(err.stack), JSON.stringify(err)].join('\n')

const inFuture = (ms: number) => new Date(Date.now() + ms).toISOString()


// The credential the client's scheme sends, as the scheme places it.
const AUTH = null != atHome(CONFIG.options)?.auth
const SECRETS = ['cred-t5Rw8Zp1', 'cred-u6Sx9Aq2', 'cred-access-m3Nj7', CANARY]

function credentialed(extra: any = {}): any {
  const opts: any = AUTH ? credential(SECRETS[0], SECRETS[1]) : {}
  if (AUTH) setAt(opts, 'auth.active', true)
  return { ...opts, headers: { 'x-canary': CANARY, cookie: 'sid=' + CANARY }, ...extra }
}

const basic = Buffer.from(SECRETS[0] + ':' + SECRETS[1]).toString('base64')
const carries = (req: Arrived) => [...SECRETS, basic]
  .filter((secret) => (req.url + JSON.stringify(req.headers) + req.body).includes(secret))

const turnedOn = (over: Record<string, any> = {}, names: string[] = Object.keys(over)) =>
  Object.fromEntries(names.filter(featured).map((name) => [name, { active: true, ...over[name] }]))

// A project may start retry for every client, which would take a refusal that a case scripts.
const unretried = () => featured('retry') ? { retry: { active: false } } : {}

// What a feature keeps, and what a link call is filed under.
const kept = (sdk: any) => JSON.stringify(['_audit', '_cache', '_clienttrack', '_cost', '_debug',
  '_idempotency', '_metrics', '_proxy', '_rbac', '_retry', '_telemetry'].map((name) => sdk[name]))


// A feature that notes each step of the pipeline, with its context.
const probing = (note: (step: string, ctx: any) => void): any => Object.assign(new BaseFeature(), {
  name: 'probe', active: true,
  ...Object.fromEntries(['PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult', 'PreDone',
    'PreUnexpected'].map((step) => [step, (ctx: any) => { note(step, ctx) }])),
})

// The client, its transport wrapped to add a header to every request.
const adding = (sdk: any): any => {
  const inner = sdk._utility.fetcher
  sdk._utility.fetcher = (ctx: any, url: string, def: any) =>
    inner(ctx, url, { ...def, headers: { ...def.headers, 'x-added': CANARY } })
  return sdk
}


// Counts the cases of a block, each begun by `reset`, and says at its end how
// many ran.
function counting(block: string, reset: () => void): (run: () => Promise<void>) => Promise<void> {
  let ran = 0
  let failed = 0
  after(() => console.log('binary: ' + block + ' ran ' + ran + ' case(s), ' + failed + ' failed'))
  return async (run) => {
    ran++
    reset()
    try {
      await run()
    }
    catch (err) {
      failed++
      throw err
    }
  }
}


// A transport that keeps each fetch definition it is handed, then sends it.
function recording(): { defs: any[], fetch: any } {
  const defs: any[] = []
  return { defs, fetch: async (url: string, def: any) => { defs.push(def); return fetch(url, def) } }
}


export {
  accessors,
  adding,
  AUTH,
  BARE,
  basic,
  CANARY,
  carries,
  client,
  CONFIG,
  counting,
  credentialed,
  directly,
  directOps,
  directWays,
  featured,
  handed,
  handle,
  has,
  held,
  holding,
  inFuture,
  kept,
  label,
  lacking,
  linkSlots,
  listen,
  needs,
  partials,
  place,
  PLUGINS,
  PROBE,
  probing,
  quoted,
  recording,
  refused,
  SECRETS,
  SET_HEADERS,
  sha,
  signature,
  stating,
  strange,
  takesAny,
  tmpdir,
  TRANSFER_HEADERS,
  turnedOn,
  unretried,
}

export type {
  Arrived,
  Kind,
  Link,
  LinkSlot,
  Said,
  Slot,
}
