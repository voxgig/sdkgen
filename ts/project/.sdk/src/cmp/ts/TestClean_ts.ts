import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'clean.test.ts' }, () => Content(render(auth, cleanSkips(model))))
})


function render(auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  return `import { test, describe } from 'node:test'
import { ok, equal, deepStrictEqual } from 'node:assert'
import { inspect } from 'node:util'

import { SDK, BaseFeature } from '..'
import { hasFeature } from './feature/harness'
import {
  atHome, atPath, credential, extendedClient, keyed, pathOf, place, setIds, setOf, settingPath,
  walk,
  UNKEYED,
} from './utility/index'
import { OPTION } from '../dist/Schema'


// Generated: the credential's wire placement is fixed when the SDK is built.
const AUTH = ${JSON.stringify(auth)}

// Why no body of bytes is swept, '' where a write sends one, and why no answer is.
const NO_BODY: string = ${JSON.stringify(skips.body)}
const NO_ANSWER = ${JSON.stringify(skips.answer)}

// The operations that answer a plain call with text or bytes.
const RAW_ANSWERS: string[] = ${JSON.stringify(skips.raw)}

const CANARY = {
  credential: 'CANARY-APIKEY-k9x2m7q4p1',
  secret: 'CANARY-SECRET-w3e8r5t2y6',
  header: 'CANARY-HEADER-z1x4c7v0b3',
  value: 'CANARY-VALUE-n5m8b2v9c4',
  config: 'CANARY-CONFIG-h6j3k8l2m5',
}

const MASK = '[redacted]'

// Every form a canary can travel in.
const FORMS: string[] = []
for (const v of Object.values(CANARY)) {
  FORMS.push(v, Buffer.from(v).toString('base64'), encodeURIComponent(v))
}
FORMS.push(Buffer.from(CANARY.credential + ':' + CANARY.secret).toString('base64'))

// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
const FILLED = Object.keys(OPTION).filter((id) =>
  undefined !== walk(credential(CANARY.credential, CANARY.secret), settingPath(id)))
const RECORDS: [string, string][] = Object.keys(OPTION)
  .filter((id) => (OPTION as any)[id].active && (OPTION as any)[id].secret &&
    !FILLED.includes(id))
  .map((id, i) => [id, 'CANARY-RECORD' + i + '-' + id.replace(/[^A-Za-z0-9]/g, '') + '-q7w3e1'])
for (const [, v] of RECORDS) {
  FORMS.push(v, Buffer.from(v).toString('base64'), encodeURIComponent(v))
}

// The marker a body of bytes carries, short enough that inspect prints all of it.
const CONTENT = 'CANARY-CONTENT-b7n3v9x1c5'
const CONTENT_BYTES = [...Buffer.from(CONTENT)]

// The marker a response of bytes carries, as a transport that read the
// body into text hands it on.
const RESPONSE = 'CANARY-RESPONSE-k2m8q4w6z0'

// A secret that the SDK is never told of, which only its field's name gives away.
const FIELD = 'CANARY-FIELD-h4g7j2k9l1'

// Every value this SDK accepts as a raw body.
const CARRIERS: Record<string, () => any> = {
  Uint8Array: () => new Uint8Array(CONTENT_BYTES),
  Buffer: () => Buffer.from(CONTENT_BYTES),
  ArrayBuffer: () => new Uint8Array(CONTENT_BYTES).buffer,
  Blob: () => new Blob([new Uint8Array(CONTENT_BYTES)]),
  stream: () => new Blob([new Uint8Array(CONTENT_BYTES)]).stream(),
  string: () => CONTENT,
}


type Sink = { name: string, text: string }


// Header maps keep the caller's spelling; the assertion should not care.
function header(map: any, name: string): any {
  for (const k of Object.keys(map || {})) {
    if (k.toLowerCase() === name.toLowerCase()) return map[k]
  }
  return undefined
}


function leaks(text: string): string[] {
  return FORMS.filter((f) => text.includes(f))
}


// The forms bytes travel in once copied: text, a list of byte values (also
// keyed by index, as a typed array copies), hex, base64.
function contentLeaks(text: string, marker = CONTENT): string[] {
  const flat = text.replace(/\\s+/g, '')
  const values = flat.replace(/["']\\d+["']:/g, '')
  const found: string[] = []
  if (text.includes(marker)) found.push('text')
  if (values.includes([...Buffer.from(marker)].join(','))) found.push('byte values')
  if (flat.includes(Buffer.from(marker).toString('hex'))) found.push('hex')
  if (flat.includes(Buffer.from(marker).toString('base64'))) found.push('base64')
  return found
}


function forms(name: string, val: any): Sink[] {
  const out: Sink[] = []
  const push = (kind: string, fn: () => string) => {
    try { out.push({ name: name + ':' + kind, text: fn() }) } catch (_e) { }
  }
  push('json', () => JSON.stringify(val))
  push('string', () => String(val))
  push('inspect', () => inspect(val, { depth: 8 }))
  if (val instanceof Error) {
    push('message', () => String(val.message))
    push('stack', () => String(val.stack))
    push('props', () => inspect({ ...val }, { depth: 8 }))
  }
  return out
}


// Captures the serialised context from inside the pipeline: what a hook
// author would hand to a logger.
class CaptureFeature extends BaseFeature {
  name = 'capture'
  version = '0.0.1'
  active = true
  _sinks: Sink[]
  constructor(sinks: Sink[]) { super(); this._sinks = sinks }
  init() { }
  PreRequest(this: any, ctx: any) { this._sinks.push(...forms('ctx@PreRequest', ctx)) }
  PreResponse(this: any, ctx: any) { this._sinks.push(...forms('ctx@PreResponse', ctx)) }
  // The SDK's own error as a hook reads it, which an observability feature logs.
  PreUnexpected(this: any, ctx: any) {
    this._sinks.push(...forms('ctx@PreUnexpected', ctx))
    if (ctx.ctrl?.err instanceof Error) this._sinks.push(...forms('ctrl.err@PreUnexpected', ctx.ctrl.err))
  }
}


type Scenario = { name: string, respond: (url: string, fetchdef: any, ctx?: any) => any }

function response(status: number, data: any, headers?: Record<string, string>): any {
  const h: Record<string, string> = { 'content-type': 'application/json', ...(headers || {}) }
  return {
    status,
    statusText: status < 400 ? 'OK' : 'ERR',
    json: async () => data,
    text: async () => JSON.stringify(data),
    headers: {
      get(key: string) { return h[String(key).toLowerCase()] },
      forEach(cb: any) { Object.keys(h).forEach((k) => cb(h[k], k, this)) },
    },
  }
}

// A response under the type it declares, read into text, which result.text
// keeps. Bytes unless the caller says what it holds.
function textResponse(status: number, type: string, text = RESPONSE): any {
  const h: Record<string, string> = { 'content-type': type }
  return {
    status,
    statusText: status < 400 ? 'OK' : 'ERR',
    // As fetch's: the body is a stream, and only the text holds the bytes.
    body: new Blob([text]).stream(),
    text: async () => text,
    headers: {
      get(key: string) { return h[String(key).toLowerCase()] },
      forEach(cb: any) { Object.keys(h).forEach((k) => cb(h[k], k, this)) },
    },
  }
}

const SCENARIOS: Scenario[] = [
  { name: 'ok', respond: () => response(200, { id: 'i1', name: 'n1' },
    { 'x-session-token': 'RESP-TOKEN-a1b2c3d4e5' }) },
  { name: 'notfound', respond: () => response(404, { error: 'no such record' }) },
  { name: 'server', respond: () => response(500, { error: 'boom' }) },
  // The URL of a client whose key goes in the query.
  { name: 'transport', respond: (url: string) => {
    throw new Error('socket hang up (URL was: "' + url + '?key=' + CANARY.credential + '")')
  } },
  { name: 'notjson', respond: () => ({
    status: 200, statusText: 'OK',
    json: async () => { throw new Error('Unexpected token < in JSON') },
    text: async () => '<html>',
    headers: { get() { return undefined }, forEach() { } },
  }) },
  // The SDK's own error, its code quoting a registered value.
  { name: 'coded', respond: (_url: string, _fetchdef: any, ctx: any) => {
    throw ctx.error('denied_' + CANARY.credential, 'coded failure')
  } },
  // fetch rejects a timed-out or aborted request with a DOMException, whose
  // message is a getter with no setter.
  { name: 'timeout', respond: (url: string) => {
    throw new DOMException('timed out sending ' + CANARY.credential + ' (URL was: "' + url + '")', 'TimeoutError')
  } },
]


// Offline, as every generated suite is: test mode resolves a required server
// variable to test-<name>, and with the test feature off the scenario's own
// transport answers.
function offline(opts: any): any {
  const off = hasFeature('test') ? { feature: { ...opts.feature, test: { active: false, ...opts.feature?.test } } } : {}
  return { ...opts, ...off, test: { active: true } }
}


// A client the sweep cannot build leaves nothing swept: a harness error, not a leak.
function construct(opts: any): any {
  try {
    return extendedClient(offline(opts))
  }
  catch (err: any) {
    throw new Error('clean harness: the client could not be constructed, so nothing was swept: ' +
      (err?.message ?? String(err)))
  }
}


// The options the client's set binds, its credential's first.
const KEYS: string[] = setIds(setOf())

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
const VALUES: string[] = [CANARY.value, ...(KEYS.length ? [] : [CANARY.credential])]

// A signing scheme places no credential in the request: its signature is
// written on the transport's own copy, which no diagnostic reads.
const SIGNS = (() => {
  const sdk = construct(credential(CANARY.credential, CANARY.secret))
  const name = atHome(sdk.options()).auth?.scheme
  const set = (sdk._rootctx.config.sets || []).find((s: any) => name === s.name)
  return null != set && set.scheme.every((s: any) => 'hmac' === s.kind)
})()


// Every diagnostic feature this SDK ships, on, each with a capturing sink.
function diagnostics(sinks: Sink[]): any {
  const capture = (name: string) => (rec: any) => { sinks.push(...forms(name, rec)) }
  const feature: any = {}
  if (hasFeature('log')) {
    const logger: any = {}
    for (const level of ['trace', 'debug', 'info', 'warn', 'error', 'fatal']) {
      logger[level] = capture('log.' + level)
    }
    feature.log = { active: true, logger }
  }
  if (hasFeature('debug')) feature.debug = { active: true, trace: true, sink: capture('debug') }
  if (hasFeature('audit')) feature.audit = { active: true, sink: capture('audit') }
  if (hasFeature('telemetry')) feature.telemetry = { active: true, exporter: capture('telemetry') }
  if (hasFeature('cost')) feature.cost = { active: true, sink: capture('cost') }
  if (hasFeature('metrics')) feature.metrics = { active: true }
  if (hasFeature('clienttrack')) feature.clienttrack = { active: true }
  if (hasFeature('retry')) feature.retry = { active: true, count: 1, delay: { min: 0 } }
  return feature
}


function makeSdk(scenario: Scenario, sinks: Sink[], cleanopts?: any, extra?: any[], auth?: any): any {
  const feature: any = diagnostics(sinks)
  const opts: any = {
    ...credential(CANARY.credential, CANARY.secret),
    headers: { 'X-Custom-Token': CANARY.header },
    feature,
    extend: [new CaptureFeature(sinks), ...(extra || [])],
    utility: {
      fetcher: async (ctx: any, url: string, fetchdef: any) => scenario.respond(url, fetchdef, ctx),
    },
  }
  for (const [id, value] of RECORDS) place(opts, settingPath(id), value)
  // null builds the client with no clean block at all, as most callers do.
  if (null !== cleanopts) opts.clean = { values: VALUES, ...(cleanopts || {}) }
  if (null != auth) opts.auth = auth
  return construct(opts)
}


type Target = { accessor: string, op: string, match: any, slot?: boolean }

// The first operation that completes against a plain 200: with no
// arguments, else with every path parameter its points declare filled in.
// With data asked for, the first whose answer the SDK reads.
async function usableOp(data = false): Promise<Target | null> {
  const plain = construct({
    ...credential(CANARY.credential),
    utility: { fetcher: async () => response(200, { id: 'i1' }) },
  })
  const entities: Record<string, any> = plain._rootctx.config.entity || {}
  const rank = (op: string) => (({ list: 0, load: 1 } as any)[op] ?? 2)
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(plain)).sort()) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof plain[m]) { continue }
    let inst: any
    try { inst = plain[m]() } catch (_e) { continue }
    if (null == inst || 'string' !== typeof inst.name || null == entities[inst.name]) { continue }
    const opdefs = entities[inst.name].op || {}
    for (const op of Object.keys(opdefs).filter((name) => !data || !RAW_ANSWERS.includes(inst.name + '.' + name))
      .sort((a, b) => rank(a) - rank(b))) {
      const filled: any = {}
      for (const point of opdefs[op].points || []) {
        for (const p of point?.args?.params || []) {
          if ('string' === typeof p?.name) filled[p.name] = 'p1'
        }
      }
      for (const match of [{}, filled]) {
        try {
          await plain[m]()[op]({ ...match }, {})
          return { accessor: m, op, match }
        }
        catch (_e) { continue }
      }
    }
  }
  return null
}


function answersBytes(point: any): boolean {
  return 'raw' === point?.response?.kind && true === point.response.binary
}


// The first operation with a point that is wanted, with all that a call on
// that point needs filled in. One that answers bytes is called through its slot.
function pointOp(wanted: (point: any, op: string) => boolean): (Target & { point: any }) | null {
  const plain = construct(credential(CANARY.credential))
  const entities: Record<string, any> = plain._rootctx.config.entity || {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(plain)).sort()) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof plain[m]) { continue }
    let inst: any
    try { inst = plain[m]() } catch (_e) { continue }
    if (null == inst || 'string' !== typeof inst.name || null == entities[inst.name]) { continue }
    const opdefs = entities[inst.name].op || {}
    for (const op of Object.keys(opdefs).sort()) {
      for (const point of opdefs[op].points || []) {
        if (!wanted(point, op)) { continue }
        const match = pointMatch(point)
        const action = point?.select?.$action
        if (null != action) match.$action = action
        return { accessor: m, op, match, point, slot: 'load' !== op && answersBytes(point) }
      }
    }
  }
  return null
}

// A write that sends a raw body the model marks binary.
const binaryOp = () => pointOp((point, op) => ['create', 'patch', 'update'].includes(op) &&
  'raw' === point?.body?.kind && true === point.body.binary)

// One whose answer hands out a link to a file.
const linkOp = () => pointOp((point) => Array.isArray(point?.links))


// Skips a sweep of a body of bytes, where no write sends one.
function skipBody(t: any): void {
  ok('' !== NO_BODY, 'a write of this SDK sends a binary body, and no accessor reaches it')
  t.skip(NO_BODY)
}


// A feature that throws from inside the pipeline, quoting the request it
// saw: an error makeError never handled.
class ThrowFeature extends BaseFeature {
  name = 'throwhook'
  version = '0.0.1'
  active = true
  _unexpected: boolean
  constructor(unexpected = false) { super(); this._unexpected = unexpected }
  init() { }
  PreResponse(this: any, ctx: any) {
    throw new Error('hook saw ' + JSON.stringify(ctx.spec))
  }
  // Fired from the operation's catch block, before its cleaning.
  PreUnexpected(this: any, ctx: any) {
    if (this._unexpected) throw new Error('hook saw ' + JSON.stringify(ctx.spec))
  }
}


// A stream that fails while the caller iterates it, quoting a credential.
class StreamThrowFeature extends BaseFeature {
  name = 'streamthrow'
  version = '0.0.1'
  active = true
  init() { }
  PreDone(this: any, ctx: any) {
    ctx.result.stream = async function* () { throw new Error('stream saw ' + CANARY.credential) }
  }
}


// A stream that succeeds, so the pipeline's terminal step never runs.
class StreamOkFeature extends BaseFeature {
  name = 'streamok'
  version = '0.0.1'
  active = true
  init() { }
  PreDone(this: any, ctx: any) {
    const items = [].concat(ctx.result.resdata ?? [])
    ctx.result.stream = async function* () { yield* items }
  }
}


async function drive(sdk: any, target: Target, ctrl: any, sinks: Sink[], data?: any) {
  // A caller may keep the record it passed rather than read ctrl.explain.
  const held = ctrl.explain
  const entity = sdk[target.accessor]()
  let out: any = undefined
  let err: any = undefined
  try {
    if (target.slot) {
      const { $action, ...match } = target.match
      entity.match({ ...match, ...(data || {}) })
      out = await entity.binary($action).bytes(undefined, ctrl)
    }
    else {
      out = await entity[target.op]({ ...target.match, ...(data || {}) }, ctrl)
    }
  }
  catch (e: any) {
    err = e
  }
  if (undefined !== err) sinks.push(...forms('error', err))
  if (undefined !== out) sinks.push(...forms('result', out))
  // Raw, as a caller copying the match into another query reads it.
  sinks.push(...forms('match', entity.match()))
  if (null != ctrl.explain) sinks.push(...forms('explain', ctrl.explain))
  if (null != held && held !== ctrl.explain) sinks.push(...forms('explain:held', held))
  return err
}


// A capability URL: another origin's presigned address, with a marker in its
// path and in a query value.
const CAP_HOST = 'files.example.net'
const CAP_PATH = 'CANARY-CAPPATH-r6t1y8u3i5'
const CAP_SIG = 'CANARY-CAPSIG-o2p7a4s9d3'
// What a signed URL states beside its signature, which no mask may hide.
const PLAIN = ['host', '3600', 'application/x-canary-plain', 'attachment; filename=plain.bin']
const CAPABILITY = 'https://' + CAP_HOST + '/' + CAP_PATH + '/object.bin?sig=' + CAP_SIG +
  PLAIN.map((word, i) => '&x' + i + '=' + encodeURIComponent(word)).join('')

const CAP_FORMS: string[] = []
for (const v of [CAP_PATH, CAP_SIG]) {
  CAP_FORMS.push(v, Buffer.from(v).toString('base64'), encodeURIComponent(v))
}

function capabilityLeaks(text: string): string[] {
  return CAP_FORMS.filter((f) => text.includes(f))
}


type Slot = { accessor: string, slot: string, way: 'read' | 'write', match: any, media: string, hop: number }

// What a call on a point needs: a value for each path parameter and each
// field its selector requires.
function pointMatch(point: any): any {
  const match: any = {}
  for (const p of point?.args?.params || []) {
    if ('string' === typeof p?.name) match[p.name] = 'p1'
  }
  for (const name of point?.select?.exist || []) {
    match[name] = 'p1'
  }
  return match
}


// Every transfer this SDK can make, by its slots as the generator makes them:
// a raw binary load is a read slot, by its action or '', and where no load
// answers it, the first other operation that does; a raw binary write
// is one by its action, and an unnamed one only beside an unnamed read, and the
// handle sends by the first. Any other raw binary write is an operation's own
// body, or an upload session's append.
function binarySlots(): Slot[] {
  const plain = construct(credential(CANARY.credential))
  const entities: Record<string, any> = plain._rootctx.config.entity || {}
  const out: Slot[] = []
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(plain)).sort()) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof plain[m]) { continue }
    let inst: any
    try { inst = plain[m]() } catch (_e) { continue }
    if (null == inst || 'string' !== typeof inst.name || null == entities[inst.name]) { continue }
    const opdefs = entities[inst.name].op || {}
    const taken = (name: string, way: string) =>
      out.some((slot) => m === slot.accessor && name === slot.slot && way === slot.way)
    for (const op of ['load', 'create', 'update', 'patch', 'remove']) {
      for (const point of (opdefs[op]?.points || []).filter(answersBytes)) {
        const name = point?.select?.$action ?? ''
        if ('load' !== op && taken(name, 'read')) { continue }
        out.push({ accessor: m, slot: name, way: 'read', match: pointMatch(point),
          media: point.response.media, hop: 'load' === op ? 302 : 303 })
      }
    }
    for (const op of ['update', 'patch', 'create']) {
      for (const point of opdefs[op]?.points || []) {
        const name = point?.select?.$action ?? ''
        if ('raw' !== point?.body?.kind || true !== point.body.binary || taken(name, 'write') ||
          ('' === name && !taken('', 'read'))) { continue }
        out.push({ accessor: m, slot: name, way: 'write', match: pointMatch(point),
          media: point.body.media, hop: 307 })
      }
    }
  }
  return out
}


// What the other origin answers once the redirect is followed.
type Far = { name: string, answer: (url: string, slot: Slot) => any }

// A response the platform's fetch would hand back from that origin.
function farResponse(status: number, body: any, type: string, url: string): any {
  const res = new Response(body, { status, headers: { 'content-type': type, 'content-location': url } })
  Object.defineProperty(res, 'url', { value: url })
  return res
}

const FAR: Far[] = [
  { name: 'ok', answer: (url, slot) => 'read' === slot.way ?
    farResponse(200, new Uint8Array(CONTENT_BYTES), slot.media, url) :
    farResponse(200, JSON.stringify({ id: 'p1' }), 'application/json', url) },
  { name: 'denied', answer: (url) =>
    farResponse(403, JSON.stringify({ error: 'signature expired', url }), 'application/json', url) },
  { name: 'transport', answer: (url) => {
    throw new TypeError('fetch failed (URL was: "' + url + '")')
  } },
]


// The platform's fetch, scripted: the API redirects every transfer to the
// capability URL, and that origin answers as far does. The redirect is
// followed only through the platform's own fetch, so it stands in for it.
async function withFetch(far: Far, slot: Slot, hops: string[], fn: () => Promise<any>): Promise<any> {
  const platform = globalThis.fetch
  globalThis.fetch = (async (url: any) => {
    const href = String(url)
    hops.push(href)
    if (!href.startsWith('https://' + CAP_HOST + '/')) {
      return new Response(null, { status: slot.hop, headers: { location: CAPABILITY } })
    }
    return far.answer(href, slot)
  }) as any
  try {
    return await fn()
  }
  finally {
    globalThis.fetch = platform
  }
}


// Whether a text the client registered is one that the capability URL holds.
function ofCapability(text: string): boolean {
  return [CAPABILITY, ...PLAIN].some((held) => held.includes(text))
}


// Asks each call, once it has its answer, whether it hides the plain words.
class PlainFeature extends BaseFeature {
  name = 'plain'
  version = '0.0.1'
  active = true
  _seen: string[]
  constructor(seen: string[]) { super(); this._seen = seen }
  init() { }
  PreResponse(this: any, ctx: any) { this._seen.push(ctx.utility.clean(ctx, PLAIN.join(' '))) }
}


// A live client, as a transfer's redirect is followed only live; the other
// origin is one a write may follow to when listed.
function capabilitySdk(sinks: Sink[], listed: boolean, cleanopts?: any, seen: string[] = []): any {
  const feature: any = diagnostics(sinks)
  feature.binary = { active: false, hosts: listed ? [CAP_HOST] : [] }
  // Live, a signing scheme is refused without its feature.
  if (SIGNS) feature.hmac = { active: true }
  const opts: any = {
    base: 'https://api.example.test',
    ...credential(CANARY.credential, CANARY.secret),
    feature,
    extend: [new CaptureFeature(sinks), new PlainFeature(seen)],
    clean: { values: VALUES, ...(cleanopts || {}) },
  }
  return extendedClient(opts)
}


async function transfer(sdk: any, slot: Slot, ctrl: any, sinks: Sink[]) {
  const held = ctrl.explain
  const entity = sdk[slot.accessor]()
  entity.data({ ...slot.match })
  entity.match({ ...slot.match })
  const handle = entity.binary('' === slot.slot ? undefined : slot.slot)
  let out: any = undefined
  let err: any = undefined
  try {
    out = 'read' === slot.way ? await handle.bytes(undefined, ctrl) :
      await handle.put(new Uint8Array(CONTENT_BYTES), undefined, ctrl)
  }
  catch (e: any) {
    err = e
  }
  if (undefined !== err) sinks.push(...forms('error', err))
  if (undefined !== out) sinks.push(...forms('result', out))
  sinks.push(...forms('match', entity.match()))
  if (null != ctrl.explain) sinks.push(...forms('explain', ctrl.explain))
  if (null != held && held !== ctrl.explain) sinks.push(...forms('explain:held', held))
  sinks.push(...forms('sdk', sdk))
  sinks.push({ name: 'sdk:spread', text: inspect({ ...sdk }, { depth: 6 }) })
  return err
}


describe('clean', () => {
  test('no credential leaves the SDK in any form', async (t) => {
    const target = await usableOp()
    if (null == target) {
      return t.skip('no operation of this SDK completes against a plain 200; nothing to sweep')
    }

    const sinks: Sink[] = []
    const errors: Record<string, any> = {}
    const explains: Record<string, any> = {}

    for (const scenario of SCENARIOS) {
      for (const variant of [
        { name: 'throw', ctrl: () => ({}) },
        { name: 'explain', ctrl: () => ({ explain: {} }) },
        { name: 'nothrow', ctrl: () => ({ throw: false, explain: {} }) },
      ]) {
        const sdk = makeSdk(scenario, sinks)
        const ctrl: any = variant.ctrl()
        const err = await drive(sdk, target, ctrl, sinks)
        const key = scenario.name + '/' + variant.name
        if (null != err) errors[key] = err
        if (null != ctrl.explain) explains[key] = ctrl.explain
        sinks.push(...forms('sdk', sdk))
        sinks.push({ name: 'sdk:spread', text: inspect({ ...sdk }, { depth: 6 }) })
      }
    }

    // A name given at run time replaces the declared one: the match leaves
    // out whichever name prepareAuth placed. A set of several schemes
    // takes no name.
    if ((setOf()?.scheme?.length ?? 0) < 2) {
      await drive(makeSdk(SCENARIOS[0], sinks, undefined, undefined, { name: 'zzcred' }),
        target, {}, sinks)
    }

    // A credential mistyped as an object is rejected by validation, whose
    // message quotes the value it rejected; with and without a clean block.
    for (const cleanblock of KEYS.length ? [{ clean: { values: [CANARY.value] } }, {}] : []) {
      let rejected: any = undefined
      try {
        new (SDK as any)(atPath(offline({ ...credential({ value: CANARY.credential }), ...cleanblock })))
      }
      catch (e: any) {
        rejected = e
      }
      ok(null != rejected, 'a credential mistyped as an object should be rejected')
      sinks.push(...forms('rejected', rejected))
    }

    // An error a feature hook throws, quoting the request, skips makeError.
    for (const unexpected of [false, true]) {
      const hooked = makeSdk(SCENARIOS[0], sinks, undefined, [new ThrowFeature(unexpected)])
      const hookerr = await drive(hooked, target, { explain: {} }, sinks)
      ok(null != hookerr, 'the throwing hook should fail the operation')
    }

    // Iterating a stream runs inside the same catch path as the operation,
    // and the explain record the caller passed is cleaned however it ends.
    for (const [name, extra] of [['stream', [new StreamThrowFeature()]],
      ['stream-ok', [new StreamOkFeature()]], ['stream-plain', []]] as [string, any[]][]) {
      const streamed = makeSdk(SCENARIOS[0], sinks, undefined, extra)
      const explain = {}
      let streamerr: any = undefined
      try {
        for await (const _item of streamed[target.accessor]().stream(
          target.op, { reqmatch: { ...target.match } }, { ctrl: { explain } })) { }
      }
      catch (e: any) { streamerr = e }
      ok(('stream' === name) === (null != streamerr), name + ': only the failing stream throws')
      if (null != streamerr) sinks.push(...forms(name, streamerr))
      ok(0 < Object.keys(explain).length, name + ': the explain record was not filled')
      sinks.push(...forms(name + ':explain', explain))
    }

    // Most callers pass no clean block; the defaults alone must mask, where
    // the client holds the credential the scenario quotes.
    for (const scenario of [SCENARIOS[1], ...(KEYS.length ? [SCENARIOS[3]] : [])]) {
      const bare = makeSdk(scenario, sinks, null)
      await drive(bare, target, { explain: {} }, sinks)
      sinks.push(...forms('bare', bare))
    }

    // The generated config's own clean block is read beside the caller's,
    // and is not changed by it. In test mode, where a required option is not
    // asked for.
    const util: any = makeSdk(SCENARIOS[0], sinks).utility()
    const cfgclean = { keys: ['zzsens'], values: [CANARY.config] }
    const built: any = { utility: util, config: { options: atPath({ clean: cfgclean }) },
      options: atPath({ clean: { values: [CANARY.value] }, test: { active: true } }) }
    built.options = util.makeOptions(built)
    const seeded = util.clean(built, 'config ' + CANARY.config + ' caller ' + CANARY.value)
    sinks.push({ name: 'config-clean', text: seeded })

    // A feature's name is not a field name: only the sensitive names inside
    // its settings register. Seeded records keyed by entity name and id are
    // not read at all, and nor are rbac's rules, keyed by entity and operation names.
    const featured: any = construct({ ...credential(CANARY.credential), feature: {
      zzsecrets: { active: false, kind: 'PLAINSETTING-q8w2e4r6' },
      zzfeat: { active: false, apitoken: 'FEATTOKEN-z9y8x7w6' },
      rbac: { active: false, rules: { 'zztoken.load': 'PLAINRULE-k7j5h3g1' } },
      test: { active: false, entity: { zztoken: { ZZTOKEN01: { note: 'PLAINRECORD-t5r3e1w9' } } } },
    } })
    const fctx = featured._rootctx

    // The raw path returns its failure rather than throwing it, a
    // DOMException's included.
    const timedout = await makeSdk(SCENARIOS[SCENARIOS.length - 1], sinks).direct({ path: 'raw' })
    ok(false === timedout.ok && 'TimeoutError' === timedout.err?.name,
      'a timed-out transport should fail direct() with its own error')
    sinks.push(...forms('direct:timeout', timedout.err))
    const raw = await makeSdk(SCENARIOS[3], sinks).direct({ path: 'raw' })
    ok(false === raw.ok && null != raw.err, 'a transport failure should fail direct()')
    sinks.push(...forms('direct', raw.err))

    // The clean registry holds every credential in plain form, and is no option.
    const held = atHome(construct(credential(CANARY.credential)).options())
    const optsjson = JSON.stringify(held)
    if (0 < KEYS.length) equal(walk(held, KEYS[0]), CANARY.credential)
    deepStrictEqual(leaks(optsjson.replace(JSON.stringify(CANARY.credential), '')), [],
      'options() carries a credential beyond the option the caller set: ' + optsjson)

    const leaked = sinks
      .map((s) => ({ name: s.name, found: leaks(s.text) }))
      .filter((s) => 0 < s.found.length)

    console.log('clean: swept ' + sinks.length + ' surface(s), ' + leaked.length + ' leak(s)')
    console.log('clean: ' + RECORDS.length + ' other credential record(s) carried a canary' +
      (0 === RECORDS.length ? '' : ': ' + RECORDS.map(([id]) => pathOf(id)).join(', ')))

    equal(leaked.length, 0, 'credential leaked through: ' +
      leaked.map((l) => l.name + ' [' + l.found.join(', ') + ']').join('; '))

    // A DOMException is masked in place, and stays the error it was.
    equal(errors['timeout/throw']?.name, 'TimeoutError', 'a timed-out operation should throw its own error')

    // The positive half: the slot the credential travelled in is masked,
    // and an unregistered token in a response header is masked by name.
    const notfound = errors['notfound/throw']
    ok(null != notfound, 'the 404 scenario must throw')
    equal(notfound.status, 404)
    if (!AUTH.suppressed && !SIGNS) {
      const spec = notfound.spec || {}
      if ('query' === AUTH.where) {
        equal(header(spec.query, AUTH.name), MASK)
      }
      else if ('cookie' === AUTH.where) {
        ok(String(header(spec.headers, 'cookie')).includes(MASK), 'cookie: ' + header(spec.headers, 'cookie'))
      }
      else {
        ok(String(header(spec.headers, AUTH.name)).endsWith(MASK),
          AUTH.name + ': ' + header(spec.headers, AUTH.name))
      }
    }
    equal(header(notfound.spec.headers, 'x-custom-token'), MASK)

    equal(seeded, 'config ' + MASK + ' caller ' + MASK)
    deepStrictEqual(util.clean(built, { my_zzsens: 'x', other: 'y' }), { my_zzsens: MASK, other: 'y' })
    deepStrictEqual(cfgclean, { keys: ['zzsens'], values: [CANARY.config] })

    equal(featured.utility().clean(fctx, 'kind PLAINSETTING-q8w2e4r6'), 'kind PLAINSETTING-q8w2e4r6')
    equal(featured.utility().clean(fctx, 'token FEATTOKEN-z9y8x7w6'), 'token ' + MASK)
    equal(featured.utility().clean(fctx, 'record PLAINRECORD-t5r3e1w9'), 'record PLAINRECORD-t5r3e1w9')
    equal(featured.utility().clean(fctx, 'rule PLAINRULE-k7j5h3g1'), 'rule PLAINRULE-k7j5h3g1')

    const coded = errors['coded/throw']
    ok(null != coded, 'the coded scenario must throw')
    equal(coded.code, 'denied_' + MASK)

    if (hasFeature('retry')) {
      const retried = makeSdk(SCENARIOS[3], [])
      await drive(retried, target, {}, [])
      const kept = retried._retry.retries[0].error
      ok(kept.includes('?key=' + MASK), 'the retry record reads: ' + kept)
    }

    const explained = explains['ok/explain'] || {}
    ok(null != explained.result, 'the explain record should carry the result')
    equal(header(explained.result.headers, 'x-session-token'), MASK)
  })


  test('the sweep can see a leak: clean switched off shows the credential', async (t) => {
    const target = await usableOp()
    if (null == target) {
      return t.skip('no operation of this SDK completes against a plain 200; nothing to sweep')
    }

    const sinks: Sink[] = []
    const sdk = makeSdk(SCENARIOS[1], sinks, { active: false })
    const err = await drive(sdk, target, {}, sinks)
    ok(null != err)

    // Explaining a failure must not cost it its error.
    const explained = await drive(makeSdk(SCENARIOS[1], [], { active: false }), target, { explain: {} }, [])
    equal(explained?.message, err.message, 'with clean off, explain lost the error')

    const leaked = sinks.filter((s) => 0 < leaks(s.text).length)
    ok(0 < leaked.length, 'with clean off, nothing showed the canary: the sweep is blind')

    if (!AUTH.suppressed && !SIGNS) {
      const text = JSON.stringify(err.spec)
      // Of two schemes that share a name, only the later one's value goes out.
      const given = [CANARY.credential, CANARY.secret, ...RECORDS.map(([, v]) => v),
        Buffer.from(CANARY.credential + ':' + CANARY.secret).toString('base64')]
      ok(given.some((v) => text.includes(v)),
        'the raw spec should carry the credential when clean is off')
    }
  })


  test('no body of bytes leaves the SDK in any form', async (t) => {
    const target = binaryOp()
    if (null == target) {
      return skipBody(t)
    }

    // A signer that hashes the body cannot read a stream, so the stream goes
    // out on the scheme keyed pins, and is left out where the API declares none.
    const pinned = keyed({})
    const carriers = Object.keys(CARRIERS).filter((c) => 'stream' !== c || undefined !== pinned)
    if (undefined === pinned) {
      console.log('clean: content stream skipped: ' + UNKEYED)
    }

    const sinks: Sink[] = []
    const sent: Record<string, any> = {}
    const errors: Record<string, any> = {}
    const explains: Record<string, any> = {}

    for (const carrier of carriers) {
      for (const scenario of SCENARIOS.slice(0, 4)) {
        for (const variant of [
          { name: 'throw', ctrl: () => ({}) },
          { name: 'explain', ctrl: () => ({ explain: {} }) },
          { name: 'nothrow', ctrl: () => ({ throw: false, explain: {} }) },
        ]) {
          const key = carrier + '/' + scenario.name + '/' + variant.name
          // The transport is where the bytes are meant to arrive, whole.
          const seen: Scenario = { name: scenario.name, respond: (url, fetchdef, ctx) => {
            sent[key] = fetchdef.body
            return scenario.respond(url, fetchdef, ctx)
          } }
          const sdk = makeSdk(seen, sinks, undefined, undefined,
            'stream' === carrier ? pinned.auth : undefined)
          const ctrl: any = variant.ctrl()
          const err = await drive(sdk, target, ctrl, sinks, { $body: CARRIERS[carrier]() })
          if (null != err) errors[key] = err
          if (null != ctrl.explain) explains[key] = ctrl.explain
          sinks.push(...forms('sdk', sdk))
        }
      }
    }

    const leaked = sinks
      .map((s) => ({ name: s.name, found: contentLeaks(s.text) }))
      .filter((s) => 0 < s.found.length)

    console.log('clean: content swept ' + sinks.length + ' surface(s), ' + leaked.length + ' leak(s)')

    equal(leaked.length, 0, 'a body of bytes leaked through: ' +
      leaked.map((l) => l.name + ' [' + l.found.join(', ') + ']').join('; '))

    // The request itself is untouched: what the transport was handed is the body.
    for (const carrier of carriers) {
      const body = sent[carrier + '/notfound/throw']
      ok(null != body, carrier + ': the transport was not handed a body')
      const text = 'string' === typeof body ? body : Buffer.from(
        body instanceof Blob ? await body.arrayBuffer() :
          ArrayBuffer.isView(body) ? body.buffer.slice(body.byteOffset, body.byteOffset + body.byteLength) :
            body).toString()
      equal(text, CONTENT, carrier + ': the transport was handed something else')
    }

    // The positive half: where the body was, what describes it now is.
    const type = target.point.body.media
    const desc = { binary$: 'bytes', size: CONTENT_BYTES.length, type }
    for (const carrier of ['Uint8Array', 'Buffer', 'ArrayBuffer', 'Blob', 'string']) {
      const failed = errors[carrier + '/notfound/throw']
      ok(null != failed, carrier + ': the 404 scenario must throw')
      deepStrictEqual(failed.spec.body, desc, carrier + ': the thrown spec')
      deepStrictEqual(explains[carrier + '/ok/explain']?.spec?.body, desc, carrier + ': the explain record')
    }
    if (carriers.includes('stream')) {
      deepStrictEqual(errors['stream/notfound/throw']?.spec?.body, { binary$: 'stream', type })
    }
  })


  test('the sweep can see a body: clean switched off shows the bytes', async (t) => {
    const target = binaryOp()
    if (null == target) {
      return skipBody(t)
    }

    for (const [carrier, make] of Object.entries(CARRIERS)) {
      if ('Blob' === carrier || 'stream' === carrier) { continue }
      const sinks: Sink[] = []
      const sdk = makeSdk(SCENARIOS[1], sinks, { active: false })
      const err = await drive(sdk, target, {}, sinks, { $body: make() })
      ok(null != err, carrier + ': the 404 scenario must throw')
      const leaked = sinks.filter((s) => 0 < contentLeaks(s.text).length)
      ok(0 < leaked.length, carrier + ': with clean off, nothing showed the bytes: the sweep is blind')
    }
  })


  test('no response of bytes leaves the SDK in any form', async (t) => {
    const target = await usableOp(true)
    if (null == target) {
      return t.skip(NO_ANSWER)
    }

    const sinks: Sink[] = []
    const errors: Record<string, any> = {}

    for (const status of [200, 404, 500]) {
      for (const variant of [
        { name: 'throw', ctrl: () => ({}) },
        { name: 'explain', ctrl: () => ({ explain: {} }) },
        { name: 'nothrow', ctrl: () => ({ throw: false, explain: {} }) },
      ]) {
        const scenario = { name: 'bytes', respond: () => textResponse(status, 'audio/wav') }
        const sdk = makeSdk(scenario, sinks)
        const err = await drive(sdk, target, variant.ctrl(), sinks)
        if (null != err) errors[status + '/' + variant.name] = err
        sinks.push(...forms('sdk', sdk))
      }
    }

    const leaked = sinks
      .map((s) => ({ name: s.name, found: contentLeaks(s.text, RESPONSE) }))
      .filter((s) => 0 < s.found.length)

    console.log('clean: response swept ' + sinks.length + ' surface(s), ' + leaked.length + ' leak(s)')

    equal(leaked.length, 0, 'a response of bytes leaked through: ' +
      leaked.map((l) => l.name + ' [' + l.found.join(', ') + ']').join('; '))

    // The failure still names what it could not read.
    const failed = errors['200/throw']
    ok(null != failed, 'a response of bytes must fail the operation')
    equal(failed.code, 'response_content_type')
    ok(String(failed.message).includes('audio/wav'), 'the error does not name the type: ' + failed.message)
  })


  test('the sweep can see a response: clean switched off shows the bytes', async (t) => {
    const target = await usableOp(true)
    if (null == target) {
      return t.skip(NO_ANSWER)
    }

    const sinks: Sink[] = []
    const scenario = { name: 'bytes', respond: () => textResponse(200, 'audio/wav') }
    const err = await drive(makeSdk(scenario, sinks, { active: false }), target, {}, sinks)
    ok(null != err, 'a response of bytes must fail the operation')
    const leaked = sinks.filter((s) => 0 < contentLeaks(s.text, RESPONSE).length)
    ok(0 < leaked.length, 'with clean off, nothing showed the response: the sweep is blind')
  })

  // Each text states the canary in a field that a cleaned structure masks by name.
  const ANSWERS: Record<string, [string, string]> = {
    json: ['application/json', '{ "id":"i1", "access_token" : "' + FIELD + '", "size": 12345678901234567890 }'],
    nested: ['application/json', JSON.stringify({ id: 'i1', note: JSON.stringify({ password: FIELD }) })],
    events: ['text/event-stream', 'data: {"token":"' + FIELD + '"}\\n\\ndata: {"id":"i1"}\\n'],
    lines: ['application/json', '{"id":"i1"}\\n{"apikey":"' + FIELD + '"}\\n'],
    cut: ['application/json', '{"id":"i1","access_token":"' + FIELD],
  }

  test('no field of an answer leaves the SDK in its text', async (t) => {
    const target = await usableOp(true)
    if (null == target) {
      return t.skip(NO_ANSWER)
    }

    const sinks: Sink[] = []
    const texts: Record<string, string> = {}

    for (const [name, [type, text]] of Object.entries(ANSWERS)) {
      for (const status of [200, 404]) {
        for (const ctrl of [{}, { explain: {} }, { throw: false, explain: {} }] as any[]) {
          await drive(makeSdk({ name, respond: () => textResponse(status, type, text) }, sinks), target, ctrl, sinks)
          if (null != ctrl.explain?.result) texts[name + '/' + status] = ctrl.explain.result.text
        }
      }
    }

    // The entity that a call resolves to is the caller's data, not a diagnostic.
    const left = sinks.filter((s) => !s.name.startsWith('result:'))
    const leaked = left
      .map((s) => ({ name: s.name, found: contentLeaks(s.text, FIELD) }))
      .filter((s) => 0 < s.found.length)

    console.log('clean: answer swept ' + left.length + ' surface(s), ' + leaked.length + ' leak(s)')

    equal(leaked.length, 0, 'a field of an answer leaked through: ' +
      leaked.map((l) => l.name + ' [' + l.found.join(', ') + ']').join('; '))

    // The rest of the text is kept as the server wrote it.
    for (const status of [200, 404]) {
      equal(texts['json/' + status], ANSWERS.json[1].replace(FIELD, MASK))
    }
  })


  test('the sweep can see a field: clean switched off shows it', async (t) => {
    const target = await usableOp(true)
    if (null == target) {
      return t.skip(NO_ANSWER)
    }

    for (const [name, [type, text]] of Object.entries(ANSWERS)) {
      const sinks: Sink[] = []
      const scenario = { name, respond: () => textResponse(404, type, text) }
      await drive(makeSdk(scenario, sinks, { active: false }), target, { explain: {} }, sinks)
      ok(sinks.some((s) => 0 < contentLeaks(s.text, FIELD).length),
        name + ': with clean off, nothing showed the field: the sweep is blind')
    }
  })


  // An answer that holds the link wherever the point says one stands, in the
  // record its response transform takes.
  const handed = (target: Target & { point: any }, status: number): any => {
    const record: any = { id: 'i1' }
    const headers: Record<string, string> = {}
    for (const { url } of target.point.links) {
      if (url.startsWith('header:')) headers[url.slice(7).toLowerCase()] = CAPABILITY
      else place(record, url, CAPABILITY)
    }
    const answer = 'list' === target.op ? [record] : record
    const at = /^\`body\\.(.+)\`$/.exec(target.point.transform?.res)?.[1]
    const body: any = null == at ? answer : {}
    if (null != at) place(body, at, answer)
    return response(status, body, headers)
  }

  test('no link to a file leaves the SDK in any form', async (t) => {
    const target = linkOp()
    if (null == target) {
      console.log('clean: link skipped, no answer of this SDK hands out a link to a file')
      console.log('clean: link swept 0 surface(s), 0 leak(s)')
      return t.skip('no answer of this SDK hands out a link to a file; nothing to sweep')
    }

    const sinks: Sink[] = []
    let kept = 0

    for (const status of [200, 404]) {
      for (const ctrl of [{}, { explain: {} }, { throw: false, explain: {} }] as any[]) {
        const sdk = makeSdk({ name: 'link', respond: () => handed(target, status) }, sinks)
        await drive(sdk, target, ctrl, sinks)
        sinks.push(...forms('sdk', sdk))
        kept += sdk._rootctx.cleancfg.values.filter(ofCapability).length
      }
    }

    // The entity that a call resolves to is the caller's data, not a diagnostic.
    const left = sinks.filter((s) => !s.name.startsWith('result:'))
    const leaked = left
      .map((s) => ({ name: s.name, found: capabilityLeaks(s.text) }))
      .filter((s) => 0 < s.found.length)

    console.log('clean: link swept ' + left.length + ' surface(s), ' + leaked.length + ' leak(s)')

    equal(leaked.length, 0, 'a link to a file leaked through: ' +
      leaked.map((l) => l.name + ' [' + l.found.join(', ') + ']').join('; '))
    equal(kept, 0, 'a client kept what a link holds after its call')
  })


  test('the sweep can see a link: clean switched off shows it', async (t) => {
    const target = linkOp()
    if (null == target) {
      return t.skip('no answer of this SDK hands out a link to a file; nothing to sweep')
    }

    const sinks: Sink[] = []
    const sdk = makeSdk({ name: 'link', respond: () => handed(target, 200) }, sinks, { active: false })
    await drive(sdk, target, { explain: {} }, sinks)
    ok(sinks.some((s) => !s.name.startsWith('result:') && 0 < capabilityLeaks(s.text).length),
      'with clean off, nothing showed the link: the sweep is blind')
  })


  test('no capability URL leaves the SDK in any form', async (t) => {
    const slots = binarySlots()
    if (0 === slots.length) {
      console.log('clean: capability skipped, this SDK declares no binary slot')
      console.log('clean: capability swept 0 surface(s), 0 leak(s)')
      return t.skip('no slot of this SDK moves bytes; nothing to sweep')
    }

    const sinks: Sink[] = []
    const hops: string[] = []
    const errors: Record<string, any> = {}
    const seen: string[] = []
    let kept = 0

    for (const slot of slots) {
      // A write follows to another origin only where its host is listed.
      for (const listed of 'write' === slot.way ? [true, false] : [false]) {
        for (const far of FAR) {
          for (const variant of [
            { name: 'throw', ctrl: () => ({}) },
            { name: 'explain', ctrl: () => ({ explain: {} }) },
            { name: 'nothrow', ctrl: () => ({ throw: false, explain: {} }) },
          ]) {
            const key = slot.accessor + '/' + slot.way + '/' + slot.slot + '/' +
              (listed ? 'listed' : 'unlisted') + '/' +
              far.name + '/' + variant.name
            const err = await withFetch(far, slot, hops, async () => {
              const sdk = capabilitySdk(sinks, listed, undefined, seen)
              const failed = await transfer(sdk, slot, variant.ctrl(), sinks)
              kept += sdk._rootctx.cleancfg.values.filter(ofCapability).length
              return failed
            })
            if (null != err) errors[key] = err
          }
        }
      }
    }

    const leaked = sinks
      .map((s) => ({ name: s.name, found: capabilityLeaks(s.text) }))
      .filter((s) => 0 < s.found.length)

    console.log('clean: capability swept ' + sinks.length + ' surface(s), ' + leaked.length + ' leak(s)')

    equal(leaked.length, 0, 'a capability URL leaked through: ' +
      leaked.map((l) => l.name + ' [' + l.found.join(', ') + ']').join('; '))

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    const hid = seen.filter((text) => PLAIN.join(' ') !== text).length
    console.log('clean: capability left ' + kept + ' value(s) with the client, hid plain words in ' +
      hid + ' call(s)')
    equal(kept, 0, 'a client kept what a capability URL holds after its call')
    ok(0 < seen.length, 'no call was asked what it hides')
    equal(hid, 0, 'a call hides plain words: ' + seen.find((text) => PLAIN.join(' ') !== text))

    // The positive half: the redirect was followed, and what was refused says so.
    ok(hops.some((h) => h === CAPABILITY), 'no transfer reached the other origin: the sweep followed nothing')
    for (const slot of slots.filter((s) => 'write' === s.way)) {
      const refused = errors[slot.accessor + '/write/' + slot.slot + '/unlisted/ok/throw']
      equal(refused?.code, 'binary_redirect_refused', 'an unlisted write must refuse the redirect')
    }
  })


  test('the sweep can see a capability URL: clean switched off shows it', async (t) => {
    const slots = binarySlots()
    if (0 === slots.length) {
      return t.skip('no slot of this SDK moves bytes; nothing to sweep')
    }

    const sinks: Sink[] = []
    const slot = slots[0]
    const far = FAR.find((f) => 'transport' === f.name)!
    const err = await withFetch(far, slot, [], () =>
      transfer(capabilitySdk(sinks, true, { active: false }), slot, { explain: {} }, sinks))
    ok(null != err, 'a transport failure at the other origin must fail the transfer')
    const leaked = sinks.filter((s) => 0 < capabilityLeaks(s.text).length)
    ok(0 < leaked.length, 'with clean off, nothing showed the capability URL: the sweep is blind')
  })
})
`
}


export {
  TestClean
}
