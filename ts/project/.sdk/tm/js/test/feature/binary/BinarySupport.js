const { after } = require('node:test')
const { createServer } = require('node:http')
const { createHash } = require('node:crypto')
const Fs = require('node:fs')
const Os = require('node:os')
const Path = require('node:path')
const { BaseFeature, ProjectNameSDK } = require('../../..')
const { atHome, atPath, credential, extendedClient, place: setAt } = require('../../utility/index')


// What the suites of the binary feature share.

const PROBE = new ProjectNameSDK(atPath({ base: 'http://127.0.0.1:1', auth: { active: false } }))
const CONFIG = PROBE._rootctx.config
// The plugins this SDK was generated with, as the active feature holds them.
const PLUGINS = Object.keys(new ProjectNameSDK(atPath({
  base: 'http://127.0.0.1:1', auth: { active: false }, feature: { binary: { active: true } },
}))._binary._plugins).sort()
const has = (plugin) => PLUGINS.includes(plugin)
const featured = (name) => {
  try { return null != CONFIG.makeFeature?.(name) } catch (_e) { return false }
}


function accessors(client) {
  const out = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) continue
    let inst
    try { inst = client[m]() } catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != CONFIG.entity[inst.name]) {
      out[inst.name] = m
    }
  }
  return out
}


// What a call on a point needs: a value for each path parameter and each
// field its selector requires (the match), and those with its action (the data).
function needs(point) {
  const match = {}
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
function lacking(block, why) {
  if (false !== why) {
    const at = 'binary: ' + ('' === block ? '' : block + ' ')
    console.log(at + 'skipped, ' + why)
    console.log(at + 'ran 0 case(s), 0 failed')
  }
  return why
}


// The listener finds a file by its route, to which a project may add a prefix.
function client(base, opts = {}, sdkopts = {}, feature = {}) {
  return extendedClient({
    base, auth: { active: false }, path: { prefix: '', suffix: '' }, ...sdkopts,
    feature: { ...sdkopts.feature, binary: { active: true, ...opts }, ...feature },
  })
}


// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
function held(slot) {
  const { match } = needs(slot.point)
  const sent = 1 === CONFIG.entity[slot.entity].op[slot.op].points.length ? SET_HEADERS : TRANSFER_HEADERS
  for (const arg of slot.point.args?.header || []) {
    if (sent.includes(String(arg.orig || arg.name).toLowerCase())) delete match[arg.name]
  }
  return match
}


function handle(sdk, slot) {
  const ent = sdk[slot.accessor]()
  ent.data(held(slot))
  ent.match(held(slot))
  return { ent, h: '' === slot.slot ? ent.binary() : ent.binary(slot.slot) }
}


async function refused(what) {
  try {
    await what
  }
  catch (err) {
    return err
  }
  throw new Error('expected a refusal')
}


function sha(alg, body) {
  return alg + '=:' + createHash(alg.replace('-', '')).update(body).digest('base64') + ':'
}


const TMPDIRS = []

function tmpdir() {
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


function partials(dir) {
  return Fs.readdirSync(dir).filter((f) => f.endsWith('.part'))
}


// The slots, as the generator makes them: each link a point states, by its slot
// and direction, an action's first, then a plain load's, then a plain create's.
// One that opens an upload session of `sessions` comes after any to the file.
function linkSlots(sessions = []) {
  const acc = accessors(PROBE)
  const out = []
  for (const entity of Object.keys(CONFIG.entity).sort()) {
    const accessor = acc[entity]
    const ops = CONFIG.entity[entity].op || {}
    if (null == accessor) continue
    const found = []
    for (const op of ['load', 'list', 'create', 'update', 'patch', 'remove']) {
      for (const point of ops[op]?.points || []) {
        const plain = null == point.select?.$action
        const kind = !plain ? 'action' : 'load' === op ? 'load' : 'record'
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
function takesAny(slots) {
  const linked = has('indirect') ? linkSlots(['graph', 'google', 'ietf', 'tus']) : []
  return slots.find(({ entity, slot }) => !linked.some((one) =>
    'write' === one.way && entity === one.entity && slot === one.slot))
}


// The operations that move the slot's bytes themselves, each with the type it declares.
function directWays(entity, slot, way) {
  const side = 'read' === way ? 'response' : 'body'
  return ('read' === way ? ['load'] : ['create', 'update', 'patch']).flatMap((op) =>
    (CONFIG.entity[entity].op?.[op]?.points || []).filter((point) => 'raw' === point[side]?.kind &&
      true === point[side].binary && slot === (point.select?.$action ?? '')).slice(0, 1)
      .map((point) => ({ op, media: point[side].media })))
}

const directOps = (entity, slot, way) => directWays(entity, slot, way).map(({ op }) => op)
const directly = (entity, slot, way) => 0 < directOps(entity, slot, way).length

const label = (slot) => slot.entity + '.' + slot.op + ('' === slot.slot ? '' : ':' + slot.slot)


// The handle of an entity that has what the slot's link comes from: what the
// operation needs, or the record that a call of it answered.
async function holding(sdk, slot, more = {}) {
  if ('record' !== slot.kind) {
    return handle(sdk, slot)
  }
  const { data } = needs(slot.point)
  const answered = await sdk[slot.accessor]()[slot.op]({ ...data, ...more })
  const ent = Array.isArray(answered) ? answered[0] : answered
  return { ent, h: '' === slot.slot ? ent.binary() : ent.binary(slot.slot) }
}


// Runs with the slot's links stated as `facts`, in place of the model's.
async function stating(slot, facts, run) {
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


function place(into, path, value) {
  const names = path.split('.')
  const last = names.pop()
  names.reduce((at, name) => at[name] = at[name] ?? {}, into)[last] = value
}


// What an answer that hands out a link holds: each part where the slot's
// link says it stands, in the record that the response transform takes.
function handed({ point, op, kind }, link) {
  const fact = point.links[0]
  // What an entity comes from need not say every argument its operation took.
  const record = { ...('record' === kind ? {} : needs(point).match), id: 'p1' }
  const headers = { 'content-type': 'application/json' }
  const put = (path, value) => {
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
  const body = null == at ? answer : {}
  if (null != at) place(body, at, answer)
  return { headers, body: JSON.stringify(body) }
}


function say(res, said) {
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
function listen(host, answer, within = () => undefined) {
  return new Promise((resolve) => {
    const server = createServer((req, res) => {
      const chunks = []
      const arrived = () => ({ method: String(req.method), url: String(req.url),
        headers: req.headers, body: Buffer.concat(chunks) })
      const most = within(arrived())
      let came = 0
      req.on('data', (c) => {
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
const signature = (n) => 'Zq8tLmW2xYb4Rk0c' + n
const CANARY = 'canary-t7Yh3Kq9'

// The headers of a request that a bare one does not have, which a transport
// sends by itself.
const BARE = ['accept', 'accept-encoding', 'accept-language', 'connection', 'host', 'sec-fetch-mode',
  'user-agent']
const strange = (req, but = []) =>
  Object.keys(req.headers).filter((name) => ![...BARE, ...but].includes(name))

const quoted = (err) => [String(err.message), String(err.stack), JSON.stringify(err)].join('\n')

const inFuture = (ms) => new Date(Date.now() + ms).toISOString()


// The credential the client's scheme sends, as the scheme places it.
const AUTH = null != atHome(CONFIG.options)?.auth
const SECRETS = ['cred-t5Rw8Zp1', 'cred-u6Sx9Aq2', 'cred-bought-m3Nj7', CANARY]

function credentialed(extra = {}) {
  const opts = AUTH ? credential(SECRETS[0], SECRETS[1]) : {}
  if (AUTH) setAt(opts, 'auth.active', true)
  return { ...opts, headers: { 'x-canary': CANARY, cookie: 'sid=' + CANARY }, ...extra }
}

const basic = Buffer.from(SECRETS[0] + ':' + SECRETS[1]).toString('base64')
const carries = (req) => [...SECRETS, basic]
  .filter((secret) => (req.url + JSON.stringify(req.headers) + req.body).includes(secret))

const turnedOn = (over = {}, names = Object.keys(over)) =>
  Object.fromEntries(names.filter(featured).map((name) => [name, { active: true, ...over[name] }]))

// A project may start retry for every client, which would take a refusal that a case scripts.
const unretried = () => featured('retry') ? { retry: { active: false } } : {}

// What a feature keeps, and what a link call is filed under.
const kept = (sdk) => JSON.stringify(['_audit', '_cache', '_clienttrack', '_cost', '_debug',
  '_idempotency', '_metrics', '_proxy', '_rbac', '_retry', '_telemetry'].map((name) => sdk[name]))


// A feature that notes each step of the pipeline, with its context.
const probing = (note) => Object.assign(new BaseFeature(), {
  name: 'probe', active: true,
  ...Object.fromEntries(['PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult', 'PreDone',
    'PreUnexpected'].map((step) => [step, (ctx) => { note(step, ctx) }])),
})

// The client, its transport wrapped to add a header to every request.
const adding = (sdk) => {
  const inner = sdk._utility.fetcher
  sdk._utility.fetcher = (ctx, url, def) =>
    inner(ctx, url, { ...def, headers: { ...def.headers, 'x-added': CANARY } })
  return sdk
}


// Counts the cases of a block, each begun by `reset`, and says at its end how
// many ran.
function counting(block, reset) {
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
function recording() {
  const defs = []
  return { defs, fetch: async (url, def) => { defs.push(def); return fetch(url, def) } }
}


module.exports = {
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
