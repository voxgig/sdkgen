
// Feature behaviour, driven by the SHARED corpus.
//
// This is the route PrimaryUtility.test.ts already takes for the utilities:
// language-neutral cases in .sdk/test/test.json, executed against the REAL
// generated SDK. Features here are ordinary classes in ordinary compiled
// source, unit-tested the ordinary way — no transpiled templates, and no
// miniature of the pipeline standing in for the pipeline (which is what
// harness.ts does, and why its assertions can only be as right as the
// miniature is). A feature is built through the generated config, wrapped
// into a client built by the generated constructor, and driven by a real
// entity operation. What is asserted is what ships.
//
// Everything in a case is data: features are activated by name, options are
// plain JSON, the transport is scripted by `res`, and the assertion is a
// subset of the client's own record. Turning `res` into a fetcher is the one
// piece each language writes for itself.
//
// The ts twin of this file is the reference; keep the two in step.

const { test, describe, before } = require('node:test')
const { ok, deepStrictEqual } = require('node:assert')

const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { isDeepStrictEqual } = require('node:util')

const {
  SDK, TEST_JSON_FILE, define, pathOf, place, translated: translateOptions,
} = require('../utility/index')
const { OPTION } = require('../../src/Schema')
const { config } = require('../..')


// Features with a corpus section — read from the corpus itself, so a
// project-authored section (a custom feature added under
// .sdk/test/feature/) runs without editing this file. Read eagerly: the
// node test runner collects the per-feature tests at describe time,
// before any `before` hook fires. An SDK generated without a listed
// feature still skips, not fails.
const SECTIONS = (() => {
  try {
    return JSON.parse(readFileSync(join(__dirname, '..', TEST_JSON_FILE), 'utf8'))
  }
  catch (e) { return {} }
})()

const FEATURES = Object.keys(SECTIONS.feature || {}).sort()
const OPTION_SECTIONS = Object.keys(SECTIONS.option || {}).sort()


// One operation this SDK can actually perform is described by
// { key, accessor, entity, op }: `key` is '<entity>.<op>', how features
// attribute spend, and `accessor` is the client method returning the entity.

const DIRECT = { key: 'direct', accessor: '', entity: '', op: 'direct' }


// A scripted transport built from a case's `res` list. Responses are consumed
// in order and the last one repeats, so a case that does not care how many
// attempts happen need only declare one. Each URL it is sent is kept in `sent`,
// the time it was sent in `at`, and its headers and body in `got`; a `cut`
// response is one whose body stops before its end.
function scriptedFetcher(res, sent = [], at = [], got = []) {
  let n = -1
  return async function (_ctx, url, fetchdef) {
    n++
    sent.push(url)
    at.push(Date.now())
    got.push({ headers: fetchdef?.headers || {}, body: fetchdef?.body })
    const spec = res[n < res.length ? n : res.length - 1] || {}

    // A delay ends early when the signal aborts, as the platform's fetch does.
    if (null != spec.delay) {
      await new Promise((resolve, reject) => {
        const timer = setTimeout(resolve, spec.delay)
        fetchdef?.signal?.addEventListener?.('abort', () => {
          clearTimeout(timer)
          reject(fetchdef.signal.reason)
        }, { once: true })
      })
    }

    if (true === spec.throw) {
      throw new Error('scripted transport failure')
    }

    const headers = spec.headers || {}
    const status = null == spec.status ? 200 : spec.status

    return {
      status,
      statusText: status < 400 ? 'OK' : 'ERR',
      body: 'not-used',
      json: async () => {
        if (true === spec.cut) { throw new TypeError('terminated') }
        return undefined === spec.body ? {} : spec.body
      },
      headers: {
        get(key) {
          const lower = String(key).toLowerCase()
          for (const k of Object.keys(headers)) {
            if (k.toLowerCase() === lower) { return headers[k] }
          }
          return undefined
        },
        forEach(cb) { Object.keys(headers).forEach((k) => cb(headers[k], k, this)) },
      },
    }
  }
}


// A case's `options` are client options beside its features: a credential,
// a seam, even `test` itself. A key a token became is a dotted path.
function makeClient(kase, sent = [], at = [], got = []) {
  const opts = {}
  place(opts, pathOf('test.active'), true)
  const given = {}
  for (const key of Object.keys(kase.options || {})) { place(given, key, kase.options[key]) }
  for (const key of Object.keys(given)) { define(opts, key, given[key]) }
  place(opts, pathOf('feature'), scripted(kase.feature), true)
  place(opts, pathOf('utility'),
    { fetcher: scriptedFetcher(kase.res || [{ status: 200, body: {} }], sent, at, got) }, true)
  return new SDK(opts)
}


// A case names an option by its id, or a path it was set at, and may give it
// in a former form: each is placed where this SDK sets it, before tokens are
// read, so a token stays as the case wrote it.
function translated(kase) {
  const options = translateOptions({ ...(kase.options || {}), feature: kase.feature })
  const keys = pathOf('feature').split('.')
  const holder = keys.slice(0, -1).reduce((node, key) => node?.[key], options)
  const feature = holder?.[keys[keys.length - 1]]
  if (null != holder) { delete holder[keys[keys.length - 1]] }
  return { ...kase, options, feature }
}


// A case's features, with the mock transport off where the case names no
// test feature itself, so test mode answers from the case's script.
function scripted(feature) {
  if (null == config.feature?.test || (null != feature && !Array.isArray(feature)) ||
    (feature || []).some((item) => 'test' === item?.name)) {
    return feature
  }
  return [...(feature || []), { name: 'test', active: false }]
}


// Every operation this SDK declares, in a stable order.
//
// The corpus cannot name an entity — it is shared by SDKs that have none in
// common — so the runner finds them here. The generated client exposes one
// capitalised, zero-argument accessor per entity, and the entity it returns
// carries the same `name` the config is keyed by; that pairing is what turns
// a config entry back into a callable method.
function candidates(client) {
  const entities = client._rootctx.config.entity || {}

  const accessor = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) { continue }
    let inst
    try { inst = client[m]() }
    catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != entities[inst.name]) {
      accessor[inst.name] = m
    }
  }

  const out = []
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    for (const op of Object.keys(entities[entity].op || {}).sort()) {
      out.push({ key: entity + '.' + op, accessor: accessor[entity], entity, op })
    }
  }
  // SAFE OPS FIRST — see the ts harness for the reasoning: the cache stores
  // only successful GETs, so an SDK whose first usable op is a `create`
  // (POST) can never satisfy "a hit served from cache costs nothing".
  const SAFE = { list: 0, load: 1 }
  return out.sort((a, b) =>
    ((SAFE[a.op] ?? 2) - (SAFE[b.op] ?? 2)) || a.key.localeCompare(b.key))
}


// Pick operations the corpus can drive, by DRIVING them: an op is usable when
// it completes against a plain 200 with no feature active. Declared ops are
// not all callable with no arguments (a required path parameter, a body), and
// a case that failed for that reason would look like a feature defect.
async function usableOps(want, acts) {
  const picked = []
  for (const cand of candidates(makeClient({}))) {
    if (null != acts && !acts.includes(cand.op)) { continue }
    const client = makeClient({})
    try {
      await client[cand.accessor]()[cand.op]({}, {})
    }
    catch (e) { continue }
    picked.push(cand)
    if (want <= picked.length) { break }
  }
  return picked
}


// The operations a feature acts on, where its `ops` option names them.
function actsOn(client, feature) {
  const acts = client._rootctx.config.feature?.[feature]?.options?.ops
  return Array.isArray(acts) ? acts : undefined
}


const READ_OPS = ['list', 'load']
const WRITE_OPS = ['create', 'update', 'patch', 'remove']


// A read and a write of one entity (#READ, #WRITE), each driven as usableOps
// drives an op; #ITEM is a write of the same entity driven with ITEM_ARGS.
async function usablePair() {
  const found = {}
  for (const cand of candidates(makeClient({}))) {
    const role = READ_OPS.includes(cand.op) ? 'read' : WRITE_OPS.includes(cand.op) ? 'write' : ''
    const seen = found[cand.entity] = found[cand.entity] || {}
    if ('' === role || null != seen[role]) { continue }
    try {
      await makeClient({})[cand.accessor]()[cand.op]({}, {})
    }
    catch (e) { continue }
    seen[role] = cand
    if (null != seen.read && null != seen.write) {
      return { read: seen.read, write: seen.write, item: await usableItem(cand.entity) }
    }
  }
  return undefined
}


const ITEM_ARGS = { id: 'corpus-item' }

async function usableItem(entity) {
  for (const cand of candidates(makeClient({}))) {
    if (entity !== cand.entity || !['update', 'patch', 'remove'].includes(cand.op)) { continue }
    try {
      await makeClient({})[cand.accessor]()[cand.op]({ ...ITEM_ARGS }, {})
      return cand
    }
    catch (e) { continue }
  }
  return undefined
}


function pointsOf(client, ref) {
  return client._rootctx.config.entity?.[ref.entity]?.op?.[ref.op]?.points || []
}


// #ACTION and #ACTNAME: an operation with an action every endpoint carrying
// it needs a field for, read from the config rather than driven.
function usableAction() {
  const probe = makeClient({})
  for (const cand of candidates(probe)) {
    const points = pointsOf(probe, cand)
    const name = points.map((pt) => pt?.select?.$action).find((act) =>
      'string' === typeof act && '' !== act && points.every((pt) =>
        act !== pt?.select?.$action || 0 < (pt?.select?.exist?.length || 0)))
    if (null != name) { return { op: cand, name } }
  }
  return undefined
}


// #ALT and #ACCEPT: an operation whose one endpoint declares a response type
// beside its first, driven as usableOps drives an op.
async function usableAlt() {
  const probe = makeClient({})
  for (const cand of candidates(probe)) {
    const points = pointsOf(probe, cand)
    const accept = points[0]?.response?.alternatives?.[0]?.media
    if (1 !== points.length || 'string' !== typeof accept || '' === accept) { continue }
    try {
      await makeClient({})[cand.accessor]()[cand.op]({}, {})
      return { op: cand, accept }
    }
    catch (e) { continue }
  }
  return undefined
}


// #HMAC: the name of a declared scheme that signs; where the case carries
// `format`, one that signs with exactly that compiled format.
function signingScheme(client, format) {
  const config = client._rootctx.config
  const alone = Array.isArray(config.sets) ?
    config.sets.filter((s) => 1 === s.scheme.length).map((s) => s.scheme[0].name) : undefined
  return (config.schemes || []).find((s) => 'hmac' === s.kind &&
    (null == alone || alone.includes(s.name)) && (null == format || isDeepStrictEqual(s.hmac, format)))
}


// Each option written #SINK or #FAILSINK becomes a function keeping what it
// is called with in `sunk`; #FAILSINK then throws.
function sinks(node, sunk) {
  if ('#SINK' === node || '#FAILSINK' === node) {
    return (value) => {
      sunk.push(value)
      if ('#FAILSINK' === node) { throw new Error('corpus sink failure') }
    }
  }
  if (Array.isArray(node)) {
    return node.map((n) => sinks(n, sunk))
  }
  if (null != node && 'object' === typeof node) {
    const out = {}
    for (const k of Object.keys(node)) {
      Object.defineProperty(out, k, {
        value: sinks(node[k], sunk), enumerable: true, writable: true, configurable: true,
      })
    }
    return out
  }
  return node
}


// A `refused` case builds no client: construction fails, naming the text.
function refusal(kase) {
  let client
  try {
    client = makeClient({ feature: sinks(kase.feature, []), options: kase.options })
  }
  catch (err) {
    const msg = String(err?.message ?? err)
    ok(msg.includes(kase.refused),
      `${kase.name}: refused with "${msg}", which does not name ${kase.refused}`)
    return
  }
  ok(null == client, `${kase.name}: the client was built, want it refused naming ${kase.refused}`)
}


// A step may wait before its call, may add request headers for its call, may
// cancel its call `cancel` ms after it starts, and may pass `args` as the
// operation's first argument. A `stream` step reads the
// operation through the entity's stream(), and `items` is how many it yields.
// A `direct` step is a raw request, which fails unless it answers 2xx.
async function runStep(client, ref, step, ctrl) {
  if (null != step.wait) {
    await new Promise((resolve) => setTimeout(resolve, step.wait))
  }
  let timer
  if (null != step.cancel) {
    const controller = new AbortController()
    ctrl = { ...ctrl, signal: controller.signal }
    timer = setTimeout(() => controller.abort(), step.cancel)
  }
  if (null != step.headers) {
    ctrl = { ...ctrl, headers: { ...(ctrl.headers || {}), ...step.headers } }
  }
  try {
    if (null != step.direct) {
      const res = await client.direct({ ...step.direct, ctrl })
      if (true !== res.ok) {
        throw res.err ?? new Error('direct: ' + res.status)
      }
    }
    else if (true === step.stream) {
      let items = 0
      for await (const _item of client[ref.accessor]().stream(ref.op, { ...(step.args || {}) }, { ctrl })) {
        items++
      }
      if (null != step.items) {
        deepStrictEqual(items, step.items, `${ref.key}: items streamed`)
      }
    }
    else {
      await client[ref.accessor]()[ref.op]({ ...(step.args || {}) }, ctrl)
    }
  }
  finally {
    clearTimeout(timer)
  }
}

// A step with `together: N` makes N overlapping calls; each call's error, or
// undefined, is returned. A call must settle `within` ms of its start.
async function runCalls(client, ref, step, ctrl) {
  const calls = Array.from({ length: null == step.together ? 1 : step.together },
    async () => {
      const started = Date.now()
      const err = await runStep(client, ref, step, ctrl).then(() => undefined, (e) => e)
      const took = Date.now() - started - (step.wait || 0)
      ok(null == step.within || took <= step.within,
        `${ref.key}: settled after ${took} ms, want within ${step.within} ms`)
      return err
    })
  return Promise.all(calls)
}


// Each request a case expects, in order: its path, its whole query, the
// headers it names, matched in any case and null where one must be absent,
// and its body as the text sent. A path is compared without its leading
// slash, which an SDK with no base omits.
function checkSent(sent, got, expect, label) {
  deepStrictEqual(sent.length, expect.length, `${label}: requests sent: ${sent.join(' | ')}`)
  expect.forEach((want, i) => {
    const url = new URL(sent[i], 'http://corpus.invalid')
    if (null != want.path) {
      deepStrictEqual(url.pathname.replace(/^\/+/, ''), want.path.replace(/^\/+/, ''),
        `${label}: request ${i} path`)
    }
    if (null != want.query) {
      const query = {}
      url.searchParams.forEach((v, k) => { query[k] = v })
      deepStrictEqual(query, want.query, `${label}: request ${i} query`)
    }
    for (const name of Object.keys(want.headers || {})) {
      const headers = got[i].headers
      const key = Object.keys(headers).find((k) => k.toLowerCase() === name.toLowerCase())
      deepStrictEqual(null == key ? null : headers[key], want.headers[name],
        `${label}: request ${i} header ${name}`)
    }
    if (null != want.body) {
      deepStrictEqual(got[i].body, want.body, `${label}: request ${i} body`)
    }
  })
}


// Replace #OP1/#OP2 throughout a case, keys included.
function resolve(node, tokens) {
  if ('string' === typeof node) {
    let s = node
    for (const t of Object.keys(tokens)) { s = s.split(t).join(tokens[t]) }
    return s
  }
  if (Array.isArray(node)) {
    return node.map((n) => resolve(n, tokens))
  }
  if (null != node && 'object' === typeof node) {
    const out = {}
    for (const k of Object.keys(node)) {
      Object.defineProperty(out, resolve(k, tokens), {
        value: resolve(node[k], tokens), enumerable: true, writable: true, configurable: true,
      })
    }
    return out
  }
  return node
}


// No case may write onto the shared prototypes, as a `__proto__` key can.
function shared() {
  return [Object.prototype, Object]
    .map((o) => Object.getOwnPropertyNames(o).sort().join(',')).join(' | ')
}

const PRISTINE = shared()


// Which #OPn tokens a case uses. A case wanting more operations than this SDK
// has is skipped rather than failed.
function tokensUsed(kase) {
  const m = JSON.stringify(kase).match(/#OP(\d+)/g) || []
  return m.reduce((max, t) => Math.max(max, Number(t.slice(3))), 0)
}


// The first feature a case composes that this SDK does not generate. Such a
// case is skipped rather than failed, as a section naming one is.
function missingFeature(probe, kase) {
  const named = Array.isArray(kase.feature) ? kase.feature.map((f) => f?.name) :
    Object.keys(kase.feature || {})
  return named.find((n) => 'string' === typeof n && !probe._rootctx.config.hasFeature(n))
}


// The first option a case sets that the model switched off: one retired, or a
// feature's own, which validation refuses. The case is skipped too. It may name
// the option by the key the feature's source reads.
function missingOption(kase) {
  const given = []
  const visit = (node, prefix) => {
    for (const key of Object.keys(node || {})) {
      given.push(prefix + key)
      if ('object' === typeof node[key]) { visit(node[key], prefix + key + '.') }
    }
  }
  visit(kase.options, '')
  for (const item of Array.isArray(kase.feature) ? kase.feature : []) {
    visit(item, 'feature.' + item?.name + '.')
  }
  if (!Array.isArray(kase.feature)) { visit(kase.feature, 'feature.') }
  return Object.keys(OPTION).sort().find((id) => {
    const entry = OPTION[id]
    return (null != entry.retired || (null != entry.feature && !entry.active)) &&
      [id, entry.path, 'feature.' + entry.feature + '.' + entry.key].some((at) => given.includes(at))
  })
}


// Every case of a section was skipped, each for the reason printed: this SDK
// lacks what they need, which is no failure of it.
function inert(t, section) {
  t.diagnostic(`${section}: inert (this SDK can drive none of its cases)`)
  return t.skip(`this SDK can drive no ${section} case`)
}


// A binary slot the corpus can drive: the first read slot, by entity then
// slot name, whose entity can also write one. `#SLOT1` names it, and `#MEDIA`
// is the media type its read declares.
function slotFor(client) {
  const entities = client._rootctx.config.entity || {}
  const accessor = {}
  for (const op of candidates(client)) { accessor[op.entity] = op.accessor }
  const slotOf = (point) => null == point.select?.$action ? '' : String(point.select.$action)
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    const ops = entities[entity].op || {}
    const points = (name) => (ops[name]?.points || [])
    const reads = points('load').filter((pt) => 'raw' === pt.response?.kind && true === pt.response.binary)
    const writes = ['update', 'patch', 'create'].flatMap(points)
      .filter((pt) => 'raw' === pt.body?.kind && true === pt.body.binary).map(slotOf)
    const read = reads.sort((a, b) => slotOf(a).localeCompare(slotOf(b)))
      .find((pt) => writes.includes(slotOf(pt)))
    if (null != read) {
      const params = {}
      for (const part of read.parts || []) {
        const m = /^\{(.+)\}$/.exec(String(part))
        if (null != m) { params[m[1]] = 'p1' }
      }
      return { accessor: accessor[entity], slot: slotOf(read), media: String(read.response.media), params }
    }
  }
  return undefined
}


// The text a case states as a string or as a repeat rule.
function caseText(body) {
  return 'string' === typeof body ? body :
    null != body?.repeat ? String(body.repeat).repeat(Number(body.times) || 0) : ''
}


// A scripted transport for byte bodies: each answer's body is the case's
// text as bytes, and every request is kept as it was sent.
function bytesFetcher(res, sent) {
  let n = -1
  return async function (_ctx, _url, fetchdef) {
    n++
    const headers = {}
    for (const k of Object.keys(fetchdef?.headers || {})) {
      headers[k.toLowerCase()] = String(fetchdef.headers[k])
    }
    const body = fetchdef?.body
    sent.push({ headers, body: null == body ? '' : 'string' === typeof body ? body :
      Buffer.from(body instanceof Uint8Array ? body : new Uint8Array(await new Response(body).arrayBuffer()))
        .toString('utf8') })
    const spec = res[n < res.length ? n : res.length - 1] || {}
    const answer = new Map(Object.entries(spec.headers || {})
      .map(([k, v]) => [k.toLowerCase(), String(v)]))
    const status = null == spec.status ? 200 : spec.status
    return {
      status,
      statusText: status < 400 ? 'OK' : 'ERR',
      body: new TextEncoder().encode(caseText(spec.body)),
      json: async () => JSON.parse(caseText(spec.body) || '{}'),
      headers: {
        get: (key) => answer.get(String(key).toLowerCase()),
        forEach(cb) { answer.forEach((v, k) => cb(v, k, this)) },
      },
    }
  }
}


// A feature.binary case: one handle call on #SLOT1, and what it resolved to,
// what it refused with, what the handle records, and what was sent.
async function runBinaryCase(kase, ref) {
  const sent = []
  const opts = {}
  for (const key of Object.keys(kase.options || {})) { place(opts, key, kase.options[key]) }
  place(opts, pathOf('test.active'), true)
  place(opts, pathOf('feature'), scripted(kase.feature), true)
  place(opts, pathOf('utility'),
    { fetcher: bytesFetcher(kase.res || [{ status: 200, body: '' }], sent) }, true)
  const client = new SDK(opts)
  const ent = client[ref.accessor]()
  ent.data(ref.params)
  ent.match(ref.params)
  const handle = '' === ref.slot ? ent.binary() : ent.binary(ref.slot)
  const call = kase.slot || {}

  let got = undefined
  let err = undefined
  try {
    got = 'put' === call.call ? await handle.put(call.source, call.opts, call.ctrl) :
      await handle.bytes(call.opts, call.ctrl)
  }
  catch (e) {
    err = e
  }

  const out = kase.out || {}
  if (null == out.err) {
    ok(undefined === err, `${kase.name}: failed unexpectedly: ${err?.code} ${err?.message}`)
  }
  else {
    ok(undefined !== err, `${kase.name}: was expected to fail, and did not`)
    const status = /^status:(\d+)$/.exec(out.err)
    if (null != status) {
      deepStrictEqual(err.status, Number(status[1]), `${kase.name}: wrong status`)
    }
    else {
      deepStrictEqual(err.code, out.err, `${kase.name}: wrong error code`)
    }
  }
  if (null != out.bytes) {
    deepStrictEqual(Buffer.from(got).toString('utf8'), caseText(out.bytes), `${kase.name}: bytes`)
  }
  if (null != out.info) {
    subset(handle.info(), out.info, `${kase.name}: info`)
  }
  if ('number' === typeof out.sent) {
    deepStrictEqual(sent.length, out.sent, `${kase.name}: requests sent`)
  }
  else if (null != out.sent) {
    ok(0 < sent.length, `${kase.name}: nothing was sent`)
    subset(sent[sent.length - 1], out.sent, `${kase.name}: sent`)
  }
}


// Assert that `actual` contains `expect`, recursively. Cases assert only the
// fields they are about, so a full deepStrictEqual would force every case to
// restate the whole record.
function subset(actual, expect, path) {
  if (null != expect && 'object' === typeof expect && !Array.isArray(expect)) {
    for (const k of Object.keys(expect)) {
      ok(null != actual, `${path}.${k}: nothing at ${path}`)
      subset(actual[k], expect[k], `${path}.${k}`)
    }
    return
  }
  if (Array.isArray(expect)) {
    ok(Array.isArray(actual) && actual.length === expect.length,
      `${path}: want ${expect.length} item(s), got ${JSON.stringify(actual)}`)
    expect.forEach((e, i) => subset(actual[i], e, `${path}[${i}]`))
    return
  }
  deepStrictEqual(actual, expect, path)
}


// The most requests the transport saw in any window of `ms`.
function busiest(sent, ms) {
  let most = 0
  for (let i = 0; i < sent.length; i++) {
    most = Math.max(most, sent.filter((t) => sent[i] <= t && t < sent[i] + ms).length)
  }
  return most
}


// One case: refused at construction, or its steps run against a client of
// its options, then what it expects of the requests, the sink and, for a
// feature section, the feature's own record.
async function runCase(kase, byKey, feature) {
  if (null != kase.refused) {
    refusal(kase)
    return
  }

  const sent = []
  const at = []
  const got = []
  const sunk = []
  const client = makeClient({ res: kase.res, feature: sinks(kase.feature, sunk),
    options: kase.options }, sent, at, got)

  // A case-level ctrl is one control object every step shares.
  for (const step of (kase.op || [])) {
    const ref = null == step.direct ? byKey[step.op] : DIRECT
    ok(null != ref, `${kase.name}: no operation ${step.op}`)
    for (const err of await runCalls(client, ref, step, step.ctrl || kase.ctrl || {})) {
      if (null == step.err) {
        ok(undefined === err,
          `${kase.name}: ${step.op} failed unexpectedly: ${err?.message}`)
        continue
      }
      ok(undefined !== err, `${kase.name}: ${step.op} was expected to fail, and did not`)
      if ('string' === typeof step.err) {
        deepStrictEqual(err.code, step.err, `${kase.name}: wrong error code`)
      }
    }
  }

  if (null != kase.pace) {
    const most = busiest(at, kase.pace.ms)
    ok(most <= kase.pace.max, `${kase.name}: ${most} requests within ${kase.pace.ms} ms, ` +
      `want at most ${kase.pace.max}`)
  }

  if (null != kase.sent) {
    checkSent(sent, got, kase.sent, kase.name)
  }
  if (null != kase.sink) {
    subset(sunk, kase.sink, `${kase.name}: sink`)
  }
  if (null != feature) {
    subset(client[`_${feature}`], kase.out, `${kase.name}: _${feature}`)
  }
  deepStrictEqual(shared(), PRISTINE,
    `${kase.name}: the case wrote onto Object or Object.prototype`)
}


// #WAS and #NOW: a former path of one option alone, and the path that option
// is set at now; #RETIRED: an option that is retired; #REQUIRED: one that is
// required. Each is one a case's options can hold: none is in the feature or
// utility map, which its client is given whole.
function optionTokens() {
  const whole = [pathOf('feature'), pathOf('utility')]
  const held = (path) => !whole.some((at) => path === at || path.startsWith(at + '.'))
  const entries = Object.keys(OPTION).sort().map((id) => OPTION[id])
  const sole = (path) => held(path) &&
    1 === entries.filter((e) => e.active && (e.was || []).includes(path)).length
  const tokens = {}
  const moved = entries.find((e) => e.active && held(e.path) && (e.was || []).some(sole))
  if (null != moved) {
    tokens['#WAS'] = moved.was.find(sole)
    tokens['#NOW'] = moved.path
  }
  const retired = entries.find((e) => undefined !== e.retired && held(e.path))
  if (null != retired) { tokens['#RETIRED'] = retired.path }
  const required = entries.find((e) => e.active && e.required && held(e.path))
  if (null != required) { tokens['#REQUIRED'] = required.path }
  return tokens
}


describe('FeatureCorpus', () => {

  let corpus
  let ops = []
  let byKey = {}
  let pair
  let action
  let alt


  before(async () => {
    corpus = JSON.parse(readFileSync(join(__dirname, '..', TEST_JSON_FILE), 'utf8'))
    ops = await usableOps(2)
    byKey = {}
    for (const o of ops) { byKey[o.key] = o }
    pair = await usablePair()
    action = usableAction()
    alt = await usableAlt()
    for (const o of [pair?.read, pair?.write, pair?.item, action?.op, alt?.op]) {
      if (null != o) { byKey[o.key] = o }
    }
  })


  // A corpus with no `feature` section is a SKIP, not a failure.
  //
  // Each project carries its OWN materialised copy of .sdk/test/test.json, so
  // a project scaffolded before the section existed legitimately has no cases
  // to run - and a hard assertion here turned that into a red suite in every
  // SDK on the fleet, for a corpus the project had simply not re-pulled yet.
  //
  // The strict check belongs where the corpus is CONTROLLED, not where it is
  // consumed: sdkgen's own end-to-end lane generates against a corpus it
  // supplies and requires the cases to actually run, so a section that goes
  // missing there still fails loudly.
  test('the corpus carries a feature section', (t) => {
    if (null == corpus.feature) {
      return t.skip(
        'this project\'s test.json has no `feature` section - re-scaffold the ' +
        'project with the current create-sdkgen to add it')
    }
  })


  // With every operation needing an argument there is nothing to drive:
  // skip and say so, as the clean test does, rather than fail.
  test('this SDK has an operation the corpus can drive', (t) => {
    if (0 === ops.length) {
      return t.skip('no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive')
    }
    ok(0 < ops.length)
  })


  for (const name of FEATURES) {

    test(name, async (t) => {
      const section = corpus.feature?.[name]
      if (null == section) {
        return t.skip(`no corpus section for ${name}`)
      }

      const probe = makeClient({})
      if (!probe._rootctx.config.hasFeature(name)) {
        // The one line every runner prints for a section that names a
        // feature this SDK does not generate, so an inert section is
        // visible in the output rather than inferred from a green tick.
        t.diagnostic(`feature.${name}: inert (this SDK does not generate the feature)`)
        return t.skip(`this SDK was generated without the ${name} feature`)
      }

      const cases = section.basic?.set || []
      ok(0 < cases.length,
        `corpus section feature.${name} ran ZERO cases — a renamed section ` +
        `or an emptied fixture must fail loudly, not pass silently`)

      let ran = 0
      const failed = []
      if ('binary' === name) {
        const ref = slotFor(probe)
        if (null == ref) {
          t.diagnostic('feature.binary: this SDK has no binary slot to drive')
          return t.skip('this SDK has no binary slot the corpus can drive')
        }
        for (const raw of cases) {
          const off = missingOption(raw)
          if (null != off) {
            t.diagnostic(`skip "${raw.name}": needs the ${off} option, which this SDK does not have`)
            continue
          }
          const kase = resolve(translated(raw), { '#SLOT1': ref.slot, '#MEDIA': ref.media })
          ran++
          try {
            await runBinaryCase(kase, ref)
          }
          catch (err) {
            const msg = String(err?.message ?? err)
            failed.push(msg.startsWith(kase.name) ? msg : kase.name + ': ' + msg)
          }
        }
        if (0 === ran) { return inert(t, 'feature.binary') }
        t.diagnostic(`feature.binary: ran ${ran} of ${cases.length} case(s) against slot ` +
          JSON.stringify(ref.slot))
        deepStrictEqual(failed, [], `feature.binary: ${failed.length} case(s) failed`)
        return
      }

      const acts = actsOn(probe, name)
      const acting = null == acts ? ops : await usableOps(2, acts)
      if (null != acts && 0 === acting.length) {
        t.diagnostic(`feature.${name}: inert (this SDK has no usable operation ` +
          `the feature acts on: ${acts.join(', ')})`)
        return t.skip(`this SDK has no usable operation the ${name} feature acts on`)
      }
      for (const o of acting) { byKey[o.key] = o }

      for (const raw of cases) {
        const need = tokensUsed(raw)
        if (acting.length < need) {
          t.diagnostic(`skip "${raw.name}": needs ${need} operations, this SDK offers ${acting.length}`)
          continue
        }

        const paired = /#(READ|WRITE|ITEM|OTHER)\b/.test(JSON.stringify(raw))
        if (paired && null == pair) {
          t.diagnostic(`skip "${raw.name}": needs a read and a write of one entity, this SDK offers none`)
          continue
        }
        const other = null == pair ? undefined :
          ops.find((o) => o.entity !== pair.read.entity)
        const signing = signingScheme(probe, raw.format)
        const lacking = [['#ITEM', pair?.item], ['#OTHER', other],
          ['#ACTION', action?.op], ['#ACTNAME', action?.op], ['#ALT', alt?.op], ['#ACCEPT', alt?.op],
          ['#HMAC', signing]]
          .find(([tok, have]) => null == have && new RegExp(tok + '\\b').test(JSON.stringify(raw)))
        if (null != lacking) {
          t.diagnostic(`skip "${raw.name}": needs ${lacking[0]}, which this SDK cannot drive`)
          continue
        }

        const missing = missingFeature(probe, raw)
        if (null != missing) {
          t.diagnostic(`skip "${raw.name}": needs the ${missing} feature, ` +
            'which this SDK does not generate')
          continue
        }
        const off = missingOption(raw)
        if (null != off) {
          t.diagnostic(`skip "${raw.name}": needs the ${off} option, which this SDK does not have`)
          continue
        }

        const tokens = {}
        for (let i = 0; i < need; i++) { tokens['#OP' + (i + 1)] = acting[i].key }
        if (paired && null != pair) {
          tokens['#READ'] = pair.read.key
          tokens['#WRITE'] = pair.write.key
          if (null != pair.item) { tokens['#ITEM'] = pair.item.key }
          if (null != other) { tokens['#OTHER'] = other.key }
        }
        if (null != action) {
          tokens['#ACTION'] = action.op.key
          tokens['#ACTNAME'] = action.name
        }
        if (null != alt) {
          tokens['#ALT'] = alt.op.key
          tokens['#ACCEPT'] = alt.accept
        }
        if (null != signing) {
          tokens['#HMAC'] = signing.name
        }

        const kase = resolve(translated(raw), tokens)
        ran++

        // Every failing case is reported, not only the first.
        try {
          await runCase(kase, byKey, name)
        }
        catch (err) {
          const msg = String(err?.message ?? err)
          failed.push(msg.startsWith(kase.name) ? msg : kase.name + ': ' + msg)
        }
      }

      // A section whose every case composes a feature this SDK does not
      // generate is inert, as one naming such a feature is.
      const absent = 0 === ran ? cases.map((c) => missingFeature(probe, c)) : []
      if (0 < absent.length && absent.every((f) => null != f)) {
        t.diagnostic(`feature.${name}: inert (every case needs a feature this SDK ` +
          `does not generate: ${[...new Set(absent)].sort().join(', ')})`)
        return t.skip(`every ${name} case needs a feature this SDK was generated without`)
      }
      if (0 === ran) { return inert(t, 'feature.' + name) }

      // Say how many ran. A partial run is legitimate (an SDK with one
      // operation skips the cases needing two) but it should be visible
      // rather than inferred from a green tick - and it is the one line
      // sdkgen's end-to-end lane reads, in the same wording, from every
      // language's runner.
      t.diagnostic(`feature.${name}: ran ${ran} of ${cases.length} ` +
        `case(s) against ${acting.length} operation(s)`)
      deepStrictEqual(failed, [], `feature.${name}: ${failed.length} case(s) failed`)
    })
  }


  test('the corpus carries an option section', (t) => {
    if (null == corpus.option) {
      return t.skip('this project\'s test.json has no `option` section - re-scaffold the ' +
        'project with the current create-sdkgen to add it')
    }
  })


  // A case needing an option this SDK does not have (#WAS, #RETIRED,
  // #REQUIRED) skips by name, and a section whose every case does is inert.
  for (const name of OPTION_SECTIONS) {

    test('option.' + name, async (t) => {
      const cases = corpus.option?.[name]?.basic?.set || []
      ok(0 < cases.length, `corpus section option.${name} ran ZERO cases`)

      const options = optionTokens()
      let ran = 0
      const lacking = []
      const failed = []
      for (const raw of cases) {
        const text = JSON.stringify(raw)
        const need = tokensUsed(raw)
        const absent = ['#WAS', '#NOW', '#RETIRED', '#REQUIRED']
          .find((tok) => null == options[tok] && new RegExp(tok + '\\b').test(text))
        if (null != absent) {
          t.diagnostic(`skip "${raw.name}": needs ${absent}, which this SDK does not have`)
          lacking.push(absent)
          continue
        }
        if (ops.length < need) {
          t.diagnostic(`skip "${raw.name}": needs ${need} operations, this SDK offers ${ops.length}`)
          continue
        }
        const missing = missingFeature(makeClient({}), raw)
        if (null != missing) {
          t.diagnostic(`skip "${raw.name}": needs the ${missing} feature, which this SDK does not generate`)
          continue
        }
        const off = missingOption(raw)
        if (null != off) {
          t.diagnostic(`skip "${raw.name}": needs the ${off} option, which this SDK does not have`)
          continue
        }

        const tokens = { ...options }
        for (let i = 0; i < need; i++) { tokens['#OP' + (i + 1)] = ops[i].key }
        const kase = resolve(translated(raw), tokens)
        ran++
        try {
          await runCase(kase, byKey)
        }
        catch (err) {
          const msg = String(err?.message ?? err)
          failed.push(msg.startsWith(kase.name) ? msg : kase.name + ': ' + msg)
        }
      }

      if (0 === ran && lacking.length === cases.length) {
        t.diagnostic(`option.${name}: inert (every case needs an option this SDK does not ` +
          `have: ${[...new Set(lacking)].sort().join(', ')})`)
        return t.skip(`every option.${name} case needs an option this SDK does not have`)
      }
      if (0 === ran) { return inert(t, 'option.' + name) }
      t.diagnostic(`option.${name}: ran ${ran} of ${cases.length} case(s)`)
      deepStrictEqual(failed, [], `option.${name}: ${failed.length} case(s) failed`)
    })
  }
})
