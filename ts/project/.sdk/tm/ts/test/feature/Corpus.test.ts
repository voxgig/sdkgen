

import { test, describe, before } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { isDeepStrictEqual } from 'node:util'

import {
  SDK, TEST_JSON_FILE, define, filled, pathOf, place, translated as translateOptions, turnedOn,
  walk,
} from '../utility/index'
import { OPTION } from '../../dist/Schema'
import { config } from '../..'


const SECTIONS = (() => {
  try {
    return JSON.parse(readFileSync(join(__dirname, '..', TEST_JSON_FILE), 'utf8'))
  }
  catch (e) { return {} }
})()

const FEATURES = Object.keys(SECTIONS.feature || {}).sort()
const OPTION_SECTIONS = Object.keys(SECTIONS.option || {}).sort()


// One operation this SDK can actually perform.
type OpRef = {
  key: string        // '<entity>.<op>' — how features attribute it
  accessor: string   // the client method returning the entity
  entity: string
  op: string
}

const DIRECT: OpRef = { key: 'direct', accessor: '', entity: '', op: 'direct' }


// A scripted transport built from a case's `res` list. Responses are consumed
// in order and the last one repeats, so a case that does not care how many
// attempts happen need only declare one. Each URL it is sent is kept in `sent`,
// the time it was sent in `at`, and its method, headers and body in `got`; a
// `cut` response is one whose body stops before its end.
function scriptedFetcher(res: any[], sent: string[] = [], at: number[] = [], got: any[] = []) {
  let n = -1
  return async function (_ctx: any, url: string, fetchdef: any) {
    n++
    sent.push(url)
    at.push(Date.now())
    got.push({ method: fetchdef?.method, headers: fetchdef?.headers || {}, body: fetchdef?.body })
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

    const headers: Record<string, any> = spec.headers || {}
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
        get(key: string) {
          const lower = String(key).toLowerCase()
          for (const k of Object.keys(headers)) {
            if (k.toLowerCase() === lower) { return headers[k] }
          }
          return undefined
        },
        forEach(cb: any) { Object.keys(headers).forEach((k) => cb(headers[k], k, this)) },
      },
    }
  }
}



// A case names an option by its id, or a path it was set at, and may give it
// in a former form: each is placed where this SDK sets it, before tokens are
// read, so a token stays as the case wrote it.
function translated(kase: any): any {
  const options = translateOptions({ ...(kase.options || {}), feature: kase.feature })
  const keys = pathOf('feature').split('.')
  const holder = keys.slice(0, -1).reduce((node: any, key: string) => node?.[key], options)
  const feature = holder?.[keys[keys.length - 1]]
  if (null != holder) { delete holder[keys[keys.length - 1]] }
  return { ...kase, options, feature }
}


// A case's features, and off where the case does not name it: the mock
// transport, so test mode answers from the case's script, and each feature the
// project starts for every client.
function scripted(opts: any, feature: any): void {
  const listed = null == feature || Array.isArray(feature)
  const named = listed ? (feature || []).map((item: any) => item?.name) : Object.keys(feature)
  const off: any = {}
  for (const name of Object.keys((config as any).feature || {})) {
    if (named.includes(name) || !('test' === name ? listed : turnedOn({}, name))) { continue }
    const path = pathOf('feature.' + name + '.active')
    const own = pathOf('feature') + '.' + name + '.'
    if (path.startsWith(own)) { place(off, name + '.' + path.slice(own.length), false) }
    else { place(opts, path, false) }
  }
  place(opts, pathOf('feature'), 0 === Object.keys(off).length ? feature :
    !listed ? { ...feature, ...off } :
      [...(feature || []), ...Object.keys(off).map((name) => ({ name, ...off[name] }))], true)
}


// A case's `options` are client options beside its features: a credential,
// a seam, even `test` itself. A key a token became is a dotted path.
function makeClient(kase: any, sent: string[] = [], at: number[] = [], got: any[] = []): any {
  const opts: any = {}
  place(opts, pathOf('test.active'), true)
  const given: any = {}
  for (const key of Object.keys(kase.options || {})) { place(given, key, kase.options[key]) }
  extended(given)
  for (const key of Object.keys(given)) { define(opts, key, given[key]) }
  serverVariables(opts)
  scripted(opts, kase.feature)
  place(opts, pathOf('utility'),
    { fetcher: scriptedFetcher(kase.res || [{ status: 200, body: {} }], sent, at, got) }, true)
  // Outside test mode each required option is set, but the one a refusal names.
  const left = /the (\S+) option is required/.exec(kase.refused ?? '')?.[1]
  return new (SDK as any)(filled(opts, left))
}


// A live client is refused without a server variable its base URL names and
// the API leaves empty, so each one a case leaves out takes test mode's value.
function serverVariables(opts: any): void {
  const at = (node: any, path: string) =>
    path.split('.').reduce((here: any, key: string) => here?.[key], node)
  const unset = (val: any) => [undefined, null, ''].includes(val)
  const own = (config as any).options
  if (false !== at(opts, pathOf('test.active'))) { return }
  const base = at(opts, pathOf('base')) ?? at(own, pathOf('base'))
  for (const [, name] of ('string' === typeof base ? base : '').matchAll(/\{([A-Za-z0-9_]+)\}/g)) {
    const path = pathOf('server.variable') + '.' + name
    if (unset(at(opts, path)) && unset(at(own, path))) { place(opts, path, 'test-' + name) }
  }
}


// Every operation this SDK declares, in a stable order, reads first.
function candidates(client: any): OpRef[] {
  const entities: Record<string, any> = client._rootctx.config.entity || {}

  const accessor: Record<string, string> = {}
  for (const m of Object.getOwnPropertyNames(Object.getPrototypeOf(client))) {
    if (!/^[A-Z]/.test(m) || 'function' !== typeof client[m]) { continue }
    let inst: any
    try { inst = client[m]() }
    catch (e) { continue }
    if (null != inst && 'string' === typeof inst.name && null != entities[inst.name]) {
      accessor[inst.name] = m
    }
  }

  const out: OpRef[] = []
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    for (const op of Object.keys(entities[entity].op || {}).sort()) {
      out.push({ key: entity + '.' + op, accessor: accessor[entity], entity, op })
    }
  }

  const SAFE: Record<string, number> = { list: 0, load: 1 }
  return out.sort((a, b) =>
    (SAFE[a.op] ?? 2) - (SAFE[b.op] ?? 2) || a.key.localeCompare(b.key))
}


// The method and the path of the request an operation sends against a plain
// 200 with no feature active; undefined where the call does not complete.
async function requestSent(
  cand: OpRef, args: any = {},
): Promise<{ method: string, path: string } | undefined> {
  const sent: string[] = []
  const got: any[] = []
  try {
    await makeClient({}, sent, [], got)[cand.accessor]()[cand.op](args, {})
  }
  catch (e) { return undefined }
  return 0 === got.length ? undefined :
    { method: got[0].method, path: String(sent[0]).split(/[?#]/)[0].replace(/\/+$/, '') }
}


// Pick operations the corpus can drive, by DRIVING them. Declared ops are
// not all callable with no arguments (a required path parameter, a body), and
// a case that failed for that reason would look like a feature defect. So
// would one driving an op that a feature of the case does not act on.
async function usableOps(
  want: number, acts: Acts, fits: (cand: OpRef, path: string) => boolean = () => true,
): Promise<OpRef[]> {
  const picked: OpRef[] = []
  const probe = makeClient({})
  for (const cand of candidates(probe)) {
    if (!acts.ops.every((ops) => ops.includes(cand.op))) { continue }
    if (acts.numbered && !pagesByNumber(probe, cand)) { continue }
    if (acts.whole && !answersWhole(probe, cand)) { continue }
    const req = await requestSent(cand)
    if (null == req || !acts.methods.every((methods) => methods.includes(req.method))) { continue }
    if (!fits(cand, req.path)) { continue }
    picked.push(cand)
    if (want <= picked.length) { break }
  }
  return picked
}


type Acts = { ops: string[][], methods: string[][], numbered: boolean, whole: boolean }

// What some features act on: a list for each `ops` option, which names
// operations, and for each `methods` option, which names request methods. The
// cases of `paging` script a list that is asked for by page number, and those
// of `streaming` an answer that is the list alone.
function actsOn(client: any, features: string[]): Acts {
  const config = client._rootctx.config
  const named = (key: string): string[][] => features
    .map((name) => config.feature?.[name]?.options?.[key]).filter(Array.isArray)
  return {
    ops: named('ops'), methods: named('methods'),
    numbered: features.includes('paging') && config.hasFeature('paging'),
    whole: features.includes('streaming') && config.hasFeature('streaming'),
  }
}


// Whether every endpoint of an operation is asked for by page number and
// keeps the parts of a page where the cases of `paging` script them.
function pagesByNumber(client: any, ref: OpRef): boolean {
  return pointsOf(client, ref).every((pt: any) => {
    const form = pt?.transform?.page || {}
    const at = (part: string) => String(form[part] ?? '').replace(/`/g, '')
    const query = (pt?.args?.query || []).flatMap((arg: any) => [arg?.name, arg?.orig])
    const body = pt?.fields || []
    return 'graphql' !== pt?.kind && '' === at('cursor') &&
      ['', 'body.next'].includes(at('next')) && ['', 'body.has_more'].includes(at('more')) &&
      !body.includes('page') && !body.includes('cursor') &&
      (query.includes('page') || !query.includes('cursor'))
  })
}


// Whether every endpoint of an operation answers with its records alone, and
// not under a field of the body, as many APIs and all of GraphQL do.
function answersWhole(client: any, ref: OpRef): boolean {
  return pointsOf(client, ref).every((pt: any) =>
    ['', '`body`'].includes(pt?.transform?.res ?? ''))
}


const READ_OPS = ['list', 'load']
const WRITE_OPS = ['create', 'update', 'patch', 'remove']


type SentRef = OpRef & { path: string }
type Pair = { read: SentRef, write: SentRef, item?: OpRef }


// Whether a write to one path drops what a cache holds of another: the same
// path, one below it, or its parent.
function drops(write: string, path: string): boolean {
  return path === write || path.startsWith(write + '/') ||
    path === write.slice(0, Math.max(0, write.lastIndexOf('/')))
}


// A read and a write of one entity (#READ, #WRITE), a read being sent as a
// GET and a write as anything else; #ITEM is a write of the same entity
// driven with ITEM_ARGS. In a case with a cache, each write drops the read.
async function usablePair(cached: boolean): Promise<Pair | undefined> {
  const reads: SentRef[] = []
  for (const cand of candidates(makeClient({}))) {
    const reading = READ_OPS.includes(cand.op)
    const own = reads.filter((r) => r.entity === cand.entity)
    if (!reading && (0 === own.length || !WRITE_OPS.includes(cand.op))) { continue }
    const req = await requestSent(cand)
    if (null == req || reading !== ('GET' === req.method)) { continue }
    const op = { ...cand, path: req.path }
    if (reading) { reads.push(op); continue }
    const read = own.find((r) => !cached || drops(op.path, r.path))
    if (null != read) { return { read, write: op, item: await usableItem(read, cached) } }
  }
  return undefined
}


const ITEM_ARGS = { id: 'corpus-item' }

async function usableItem(read: SentRef, cached: boolean): Promise<OpRef | undefined> {
  for (const cand of candidates(makeClient({}))) {
    if (read.entity !== cand.entity || !['update', 'patch', 'remove'].includes(cand.op)) { continue }
    const req = await requestSent(cand, { ...ITEM_ARGS })
    if (null != req && 'GET' !== req.method && (!cached || drops(req.path, read.path))) { return cand }
  }
  return undefined
}


// #OTHER: an operation of another entity, one that every feature of the case
// acts on. In a case with a cache, the write of the pair drops nothing of it.
async function usableOther(pair: Pair, acts: Acts, cached: boolean): Promise<OpRef | undefined> {
  const [other] = await usableOps(1, acts, (cand, path) =>
    cand.entity !== pair.read.entity && !(cached && drops(pair.write.path, path)))
  return other
}


function pointsOf(client: any, ref: OpRef): any[] {
  return client._rootctx.config.entity?.[ref.entity]?.op?.[ref.op]?.points || []
}


// #ACTION and #ACTNAME: an operation with an action every endpoint carrying it
// needs a field for. An operation's only endpoint is taken without that check.
function usableAction(): { op: OpRef, name: string } | undefined {
  const probe = makeClient({})
  for (const cand of candidates(probe)) {
    const points = pointsOf(probe, cand)
    if (2 > points.length) { continue }
    const name = points.map((pt: any) => pt?.select?.$action).find((act: any) =>
      'string' === typeof act && '' !== act && points.every((pt: any) =>
        act !== pt?.select?.$action || 0 < (pt?.select?.exist?.length || 0)))
    if (null != name) { return { op: cand, name } }
  }
  return undefined
}


// #ALT and #ACCEPT: an operation whose one endpoint declares a response type
// beside its first, driven as usableOps drives an op.
async function usableAlt(): Promise<{ op: OpRef, accept: string } | undefined> {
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
function signingScheme(client: any, format: any): any {
  const config = client._rootctx.config
  const alone = Array.isArray(config.sets) ?
    config.sets.filter((s: any) => 1 === s.scheme.length).map((s: any) => s.scheme[0].name) : undefined
  return (config.schemes || []).find((s: any) => 'hmac' === s.kind &&
    (null == alone || alone.includes(s.name)) && (null == format || isDeepStrictEqual(s.hmac, format)))
}


// The other scheme tokens: the first declared scheme of the kind that a set
// sends alone, read from the sets, where a scheme that refreshes its token has its
// own kind.
const KIND_TOKENS: Record<string, string> = {
  '#APIKEY': 'apikey', '#BEARER': 'bearer', '#BASIC': 'basic', '#CLIENT': 'client', '#REFRESH': 'refresh',
}

const SCHEME_TOKENS = [...Object.keys(KIND_TOKENS), '#HMAC']

function schemeTokens(client: any, format: any): Record<string, string> {
  const alone = (client._rootctx.config.sets || [])
    .filter((s: any) => 1 === s.scheme?.length).map((s: any) => s.scheme[0])
  const tokens: Record<string, string> = {}
  for (const tok of Object.keys(KIND_TOKENS)) {
    const scheme = alone.find((s: any) => KIND_TOKENS[tok] === s.kind)
    if (null != scheme) { tokens[tok] = scheme.name }
  }
  const signing = signingScheme(client, format)
  if (null != signing) { tokens['#HMAC'] = signing.name }
  return tokens
}


// Every scheme a set sends, once.
function declaredSchemes(client: any): any[] {
  const all = (client._rootctx.config.sets || []).flatMap((s: any) => s.scheme || [])
  return all.filter((s: any, i: number) => i === all.findIndex((o: any) => o.name === s.name))
}


// A case's `credential` gives values by scheme token and slot, each set by the
// id of the option the slot binds; or names the first token whose scheme binds
// no option for a slot the case gives.
function credentialOptions(client: any, credential: any, tokens: Record<string, string>):
  { options: Record<string, any>, lacking?: string } {
  const options: Record<string, any> = {}
  for (const tok of Object.keys(credential || {})) {
    const scheme = declaredSchemes(client).find((s: any) => tokens[tok] === s.name)
    for (const slot of Object.keys(credential[tok] || {})) {
      const id = scheme?.slot?.[slot]
      if ('string' !== typeof id) { return { options, lacking: tok } }
      define(options, id, credential[tok][slot])
    }
  }
  return { options }
}


// A case with `required: true` runs only where a client made without its
// credential is refused: a set lists one, and no feature the model switches on
// supplies it later. With `required: false`, only where the sets list none.
function requiredLacking(client: any, kase: any): string | undefined {
  if ('boolean' !== typeof kase.required) { return undefined }
  const config = client._rootctx.config
  const sets: any[] = Array.isArray(config.sets) ? config.sets : []
  const listed = sets.some((s: any) => 0 < (s.credential || []).length)
  const supplied = ['secrets', 'station'].some((name) => turnedOn({}, name))
  if (kase.required) {
    return listed && !supplied ? undefined : 'a credential the project requires'
  }
  return 0 < sets.length && !listed ? undefined : 'a credential the project does not require'
}


function headerOf(headers: any, name: string): any {
  const key = Object.keys(headers || {}).find((k) => k.toLowerCase() === name.toLowerCase())
  return null == key ? undefined : headers[key]
}


// What a request carries where a scheme places its credential: a header,
// query parameter or cookie by name, or the header a signature goes in.
function carried(url: URL, headers: any, scheme: any): string | undefined {
  const signs = 'hmac' === scheme.kind
  const where = signs ? 'header' : scheme.auth?.in ?? 'header'
  const name = String(signs ? scheme.hmac?.header : scheme.auth?.name ?? 'Authorization')
  const found: string[] = 'query' === where ? url.searchParams.getAll(name) :
    'cookie' === where ? String(headerOf(headers, 'cookie') ?? '').split(';')
      .map((piece) => piece.trim()).filter((piece) => piece.startsWith(name + '='))
      .map((piece) => piece.slice(name.length + 1)) :
      null == headerOf(headers, name) ? [] : [String(headerOf(headers, name))]
  const held = found.filter((value) => '' !== value)
  return 0 === held.length ? undefined : held.join(', ')
}


function formed(scheme: any, value: string): string {
  const prefix = 'header' === (scheme.auth?.in ?? 'header') && 'string' === typeof scheme.auth?.prefix ?
    scheme.auth.prefix : ''
  return '' === prefix ? value : prefix + ' ' + value
}


// A body stated as a map is compared as the map the request's body encodes,
// by the content type it names.
function decoded(headers: any, body: any): any {
  const text = 'string' === typeof body ? body : ''
  if (/^application\/x-www-form-urlencoded\b/i.test(String(headerOf(headers, 'content-type') ?? ''))) {
    const map: Record<string, string> = {}
    new URLSearchParams(text).forEach((value, key) => { define(map, key, value) })
    return map
  }
  try {
    return JSON.parse(text)
  }
  catch (_e) {
    return body
  }
}


// A token endpoint scripted as the case's own `res` scripts the API. A
// feature asks it through system.fetch, beneath the transport.
function exchangeFetch(res: any[], sent: string[], got: any[]) {
  const answer = scriptedFetcher(res || [{ status: 200, body: {} }], sent, [], got)
  return (url: string, fetchdef: any) => answer(undefined, url, fetchdef)
}


// An `extend` entry a case names becomes a feature of that name whose stages
// do nothing, as an instance a caller extends the client with.
function extended(given: any) {
  const keys = pathOf('extend').split('.')
  const holder = keys.slice(0, -1).reduce((node: any, key: string) => node?.[key], given)
  const list = holder?.[keys[keys.length - 1]]
  if (Array.isArray(list)) {
    holder[keys[keys.length - 1]] = list.map((f: any) => null != f && 'string' === typeof f.name ?
      { version: '0.0.0', ...f, init() { } } : f)
  }
}


// Each option written #SINK or #FAILSINK becomes a function keeping what it
// is called with in `sunk`; #FAILSINK then throws.
function sinks(node: any, sunk: any[]): any {
  if ('#SINK' === node || '#FAILSINK' === node) {
    return (value: any) => {
      sunk.push(value)
      if ('#FAILSINK' === node) { throw new Error('corpus sink failure') }
    }
  }
  if (Array.isArray(node)) {
    return node.map((n) => sinks(n, sunk))
  }
  if (null != node && 'object' === typeof node) {
    const out: any = {}
    for (const k of Object.keys(node)) {
      Object.defineProperty(out, k, {
        value: sinks(node[k], sunk), enumerable: true, writable: true, configurable: true,
      })
    }
    return out
  }
  return node
}


// The cases of `paging` name the page and the cursor in their usual way and start
// at page 1. A model or a project can name them otherwise, so the options do.
function fromPageOne(features: any): any {
  return !Array.isArray(features) ? features :
    features.map((item: any) => 'paging' === item?.name ?
      { start: 1, param: { page: 'page', cursor: 'cursor' }, ...item } : item)
}


// A `refused` case builds no client: construction fails, naming the text.
function refusal(kase: any) {
  let client: any
  try {
    client = makeClient(
      { feature: sinks(kase.feature, []), options: kase.options, refused: kase.refused })
  }
  catch (err: any) {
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
async function runStep(client: any, ref: OpRef, step: any, ctrl: any) {
  if (null != step.wait) {
    await new Promise((resolve) => setTimeout(resolve, step.wait))
  }
  let timer: any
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
async function runCalls(client: any, ref: OpRef, step: any, ctrl: any): Promise<any[]> {
  const calls = Array.from({ length: null == step.together ? 1 : step.together },
    async () => {
      const started = Date.now()
      const err = await runStep(client, ref, step, ctrl).then(() => undefined, (e: any) => e)
      const took = Date.now() - started - (step.wait || 0)
      ok(null == step.within || took <= step.within,
        `${ref.key}: settled after ${took} ms, want within ${step.within} ms`)
      return err
    })
  return Promise.all(calls)
}


// Each request a case expects, in order: its path, its whole query, the
// headers it names, matched in any case and null where one must be absent,
// its body, and the credential each scheme it names places. A path is
// compared without its leading slash, which an SDK with no base omits.
function checkSent(sent: string[], got: any[], expect: any[], label: string, schemes: any[] = []) {
  deepStrictEqual(sent.length, expect.length, `${label}: requests sent: ${sent.join(' | ')}`)
  expect.forEach((want: any, i: number) => {
    const url = new URL(sent[i], 'http://corpus.invalid')
    if (null != want.path) {
      deepStrictEqual(url.pathname.replace(/^\/+/, ''), want.path.replace(/^\/+/, ''),
        `${label}: request ${i} path`)
    }
    if (null != want.query) {
      const query: Record<string, string> = {}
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
      deepStrictEqual('string' === typeof want.body ? got[i].body : decoded(got[i].headers, got[i].body),
        want.body, `${label}: request ${i} body`)
    }
    if (Object.prototype.hasOwnProperty.call(want, 'credential')) {
      // null: no declared scheme's place carries anything.
      const each: [string, any][] = null == want.credential ?
        schemes.map((s: any) => [s.name, null]) : Object.entries(want.credential)
      for (const [name, value] of each) {
        const scheme = schemes.find((s: any) => name === s.name)
        ok(null != scheme, `${label}: request ${i}: no declared scheme ${name}`)
        const has = carried(url, got[i].headers, scheme)
        if (true === value) {
          ok(null != has, `${label}: request ${i} carries no credential for ${name}`)
        }
        else {
          deepStrictEqual(has, null == value ? undefined : formed(scheme, String(value)),
            `${label}: request ${i} credential for ${name}`)
        }
      }
    }
  })
}


// Replace #OP1/#OP2 throughout a case, keys included.
function resolve(node: any, tokens: Record<string, string>): any {
  if ('string' === typeof node) {
    let s = node
    for (const t of Object.keys(tokens)) { s = s.split(t).join(tokens[t]) }
    return s
  }
  if (Array.isArray(node)) {
    return node.map((n) => resolve(n, tokens))
  }
  if (null != node && 'object' === typeof node) {
    const out: any = {}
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
function shared(): string {
  return [Object.prototype, Object]
    .map((o) => Object.getOwnPropertyNames(o).sort().join(',')).join(' | ')
}

const PRISTINE = shared()


// Which #OPn tokens a case uses. A case wanting more operations than this SDK
// has is skipped rather than failed.
function tokensUsed(kase: any): number {
  const m = JSON.stringify(kase).match(/#OP(\d+)/g) || []
  return m.reduce((max, t) => Math.max(max, Number(t.slice(3))), 0)
}


function featuresOf(kase: any): string[] {
  return Array.isArray(kase.feature) ? kase.feature.map((f: any) => f?.name) :
    Object.keys(kase.feature || {})
}


// The first feature a case composes that this SDK neither generates nor is
// extended with by the case. Such a case is skipped rather than failed, as a
// section naming one is.
function missingFeature(probe: any, kase: any): string | undefined {
  const extend = kase.options?.extend
  const carried = Array.isArray(extend) ? extend.map((f: any) => f?.name) : []
  return featuresOf(kase).find((n: any) => 'string' === typeof n &&
    !probe._rootctx.config.hasFeature(n) && !carried.includes(n))
}


// The first option a case sets that the model switched off: one retired, or a
// feature's own, which validation refuses. The case is skipped too. It may name
// the option by the key the feature's source reads.
function missingOption(kase: any): string | undefined {
  const given: string[] = []
  const visit = (node: any, prefix: string) => {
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
    const entry = (OPTION as any)[id]
    return (null != entry.retired || (null != entry.feature && !entry.active)) &&
      [id, entry.path, 'feature.' + entry.feature + '.' + entry.key].some((at) => given.includes(at))
  })
}


// Every case of a section was skipped, each for the reason printed: this SDK
// lacks what they need, which is no failure of it.
function inert(t: any, section: string) {
  t.diagnostic(`${section}: inert (this SDK can drive none of its cases)`)
  return t.skip(`this SDK can drive no ${section} case`)
}


// The slot the corpus drives: the first read slot, by entity then slot name,
// that its entity can also write, neither way needing an argument outside its
// path. `#SLOT1` names it, and `#MEDIA` is the media type its read declares.
type SlotRef = {
  accessor: string
  slot: string
  media: string
  params: Record<string, string>
}


function slotFor(client: any): SlotRef | undefined {
  const entities: Record<string, any> = client._rootctx.config.entity || {}
  const accessor: Record<string, string> = {}
  for (const op of candidates(client)) { accessor[op.entity] = op.accessor }
  const slotOf = (point: any) => null == point.select?.$action ? '' : String(point.select.$action)
  for (const entity of Object.keys(entities).sort()) {
    if (null == accessor[entity]) { continue }
    const ops = entities[entity].op || {}
    const points = (name: string) => (ops[name]?.points || []) as any[]
    const reads = points('load').filter((pt) => 'raw' === pt.response?.kind && true === pt.response.binary)
    const writes = ['update', 'patch', 'create'].flatMap(points)
      .filter((pt) => 'raw' === pt.body?.kind && true === pt.body.binary)
    for (const slot of [...new Set(reads.map(slotOf))].sort()) {
      const [read, write] = [reads, writes].map((pts) => pts.filter((pt) => slot === slotOf(pt)))
      const params = pathParams([...read, ...write])
      if (0 === write.length || null == params) { continue }
      return { accessor: accessor[entity], slot, media: String(read[0].response.media), params }
    }
  }
  return undefined
}


// A value for each parameter in the paths of some endpoints; undefined where
// one of them needs an argument besides, which no case gives.
function pathParams(points: any[]): Record<string, string> | undefined {
  const params: Record<string, string> = {}
  for (const point of points) {
    const names = [...(point.parts || []).join('/').matchAll(/\{([^{}\/]+)\}/g)].map((found) => found[1])
    if (!(point.select?.exist || []).every((name: any) => names.includes(name))) { return undefined }
    for (const name of names) { params[name] = 'p1' }
  }
  return params
}


// The text a case states as a string or as a repeat rule.
function caseText(body: any): string {
  return 'string' === typeof body ? body :
    null != body?.repeat ? String(body.repeat).repeat(Number(body.times) || 0) : ''
}


// A scripted transport for byte bodies: each answer's body is the case's
// text as bytes, and every request is kept as it was sent.
function bytesFetcher(res: any[], sent: any[]) {
  let n = -1
  return async function (_ctx: any, _url: string, fetchdef: any) {
    n++
    const headers: Record<string, string> = {}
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
        get: (key: string) => answer.get(String(key).toLowerCase()),
        forEach(cb: any) { answer.forEach((v, k) => cb(v, k, this)) },
      },
    }
  }
}


// A feature.binary case: one handle call on #SLOT1, and what it resolved to,
// what it refused with, what the handle records, and what was sent.
async function runBinaryCase(kase: any, ref: SlotRef) {
  const sent: any[] = []
  const opts: any = {}
  for (const key of Object.keys(kase.options || {})) { place(opts, key, kase.options[key]) }
  place(opts, pathOf('test.active'), true)
  scripted(opts, kase.feature)
  place(opts, pathOf('utility'),
    { fetcher: bytesFetcher(kase.res || [{ status: 200, body: '' }], sent) }, true)
  const client = new (SDK as any)(opts)
  const ent = client[ref.accessor]()
  ent.data(ref.params)
  ent.match(ref.params)
  const handle = '' === ref.slot ? ent.binary() : ent.binary(ref.slot)
  const call = kase.slot || {}

  let got: any = undefined
  let err: any = undefined
  try {
    got = 'put' === call.call ? await handle.put(call.source, call.opts, call.ctrl) :
      await handle.bytes(call.opts, call.ctrl)
  }
  catch (e: any) {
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
function subset(actual: any, expect: any, path: string) {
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
    expect.forEach((e: any, i: number) => subset(actual[i], e, `${path}[${i}]`))
    return
  }
  deepStrictEqual(actual, expect, path)
}


// The most requests the transport saw in any window of `ms`.
function busiest(sent: number[], ms: number): number {
  let most = 0
  for (let i = 0; i < sent.length; i++) {
    most = Math.max(most, sent.filter((t) => sent[i] <= t && t < sent[i] + ms).length)
  }
  return most
}


// One case: refused at construction, or its steps run against a client of
// its options, then what it expects of the requests, the sink and, for a
// feature section, the feature's own record.
async function runCase(kase: any, byKey: Record<string, OpRef>, feature?: string) {
  if (null != kase.refused) {
    refusal(kase)
    return
  }

  const sent: string[] = []
  const at: number[] = []
  const got: any[] = []
  const sunk: any[] = []
  const xsent: string[] = []
  const xgot: any[] = []
  const options = { ...(kase.options || {}) }
  if (null != kase.exchange) {
    place(options, pathOf('system.fetch'), exchangeFetch(kase.exchange.res, xsent, xgot))
  }
  const client = makeClient({ res: kase.res, feature: fromPageOne(sinks(kase.feature, sunk)), options },
    sent, at, got)
  const schemes = declaredSchemes(client)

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
    checkSent(sent, got, kase.sent, kase.name, schemes)
  }
  if (null != kase.exchange?.sent) {
    checkSent(xsent, xgot, kase.exchange.sent, `${kase.name}: exchange`, schemes)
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
// is set at now; #RETIRED: an option that is retired; #REQUIRED: a required one
// that a test client, which is refused for none, starts without. Each is one a
// case's options can hold: none is in the feature or utility map, which its
// client is given whole.
function optionTokens(): Record<string, string> {
  const whole = [pathOf('feature'), pathOf('utility')]
  const held = (path: string) => !whole.some((at) => path === at || path.startsWith(at + '.'))
  const entries = Object.keys(OPTION).sort().map((id) => (OPTION as any)[id])
  const sole = (path: string) => held(path) &&
    1 === entries.filter((e) => e.active && (e.was || []).includes(path)).length
  const tokens: Record<string, string> = {}
  const moved = entries.find((e) => e.active && held(e.path) && (e.was || []).some(sole))
  if (null != moved) {
    tokens['#WAS'] = moved.was.find(sole)
    tokens['#NOW'] = moved.path
  }
  const retired = entries.find((e) => undefined !== e.retired && held(e.path))
  if (null != retired) { tokens['#RETIRED'] = retired.path }
  const start = SDK.test().options()
  const required = entries.find((e) => e.active && e.required && null == e.feature &&
    held(e.path) && [undefined, null, ''].includes(walk(start, e.path)))
  if (null != required) { tokens['#REQUIRED'] = required.path }
  return tokens
}


describe('FeatureCorpus', () => {

  let corpus: any
  let ops: OpRef[] = []
  let byKey: Record<string, OpRef> = {}
  let pairs: Map<boolean, Pair | undefined>
  let action: { op: OpRef, name: string } | undefined
  let alt: { op: OpRef, accept: string } | undefined
  let found: Record<string, OpRef[]> = {}


  // What a case may drive as `#OP1` and `#OP2`: each of its features acts on them.
  async function actingOps(features: string[]): Promise<OpRef[]> {
    const acts = actsOn(makeClient({}), features)
    const key = JSON.stringify(acts)
    found[key] = found[key] ?? await usableOps(2, acts)
    for (const o of found[key]) { byKey[o.key] = o }
    return found[key]
  }


  async function actingPair(cached: boolean): Promise<Pair | undefined> {
    if (!pairs.has(cached)) { pairs.set(cached, await usablePair(cached)) }
    const pair = pairs.get(cached)
    for (const o of [pair?.read, pair?.write, pair?.item]) {
      if (null != o) { byKey[o.key] = o }
    }
    return pair
  }


  before(async () => {
    corpus = JSON.parse(readFileSync(join(__dirname, '..', TEST_JSON_FILE), 'utf8'))
    byKey = {}
    found = {}
    pairs = new Map()
    ops = await actingOps([])
    action = usableAction()
    alt = await usableAlt()
    for (const o of [action?.op, alt?.op]) {
      if (null != o) { byKey[o.key] = o }
    }
  })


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

      const probe: any = makeClient({})
      if (!probe._rootctx.config.hasFeature(name)) {
        t.diagnostic(`feature.${name}: inert (this SDK does not generate the feature)`)
        return t.skip(`this SDK was generated without the ${name} feature`)
      }

      const cases: any[] = section.basic?.set || []
      ok(0 < cases.length,
        `corpus section feature.${name} ran ZERO cases — a renamed section ` +
        `or an emptied fixture must fail loudly, not pass silently`)

      let ran = 0
      const failed: string[] = []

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
          catch (err: any) {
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

      const acts = actsOn(probe, [name])
      const actedOn = [...acts.ops, ...acts.methods].flat()
      const usable = await actingOps([name])
      if (0 < actedOn.length && 0 === usable.length) {
        t.diagnostic(`feature.${name}: inert (this SDK has no usable operation ` +
          `the feature acts on: ${actedOn.join(', ')}${acts.numbered ? ', by page number' : ''}${
            acts.whole ? ', answered with the records alone' : ''})`)
        return t.skip(`this SDK has no usable operation the ${name} feature acts on`)
      }

      for (const raw of cases) {
        const unmet = requiredLacking(probe, raw)
        if (null != unmet) {
          t.diagnostic(`skip "${raw.name}": needs ${unmet}, which this SDK does not have`)
          continue
        }
        const need = tokensUsed(raw)
        const features = [name, ...featuresOf(raw)]
        const acting = await actingOps(features)
        if (acting.length < need) {
          t.diagnostic(`skip "${raw.name}": needs ${need} operation(s) its features act on, ` +
            `this SDK offers ${acting.length}`)
          continue
        }

        const cached = features.includes('cache')
        const roles: string[] = JSON.stringify(raw).match(/#(READ|WRITE|ITEM|OTHER)\b/g) || []
        const pair = 0 === roles.length ? undefined : await actingPair(cached)
        if (0 < roles.length && null == pair) {
          t.diagnostic(`skip "${raw.name}": needs a read and a write of one entity` +
            `${cached ? ' that drops it from a cache' : ''}, this SDK offers none`)
          continue
        }
        const other = null != pair && roles.includes('#OTHER') ?
          await usableOther(pair, actsOn(probe, features), cached) : undefined
        if (null != other) { byKey[other.key] = other }
        const schemes = schemeTokens(probe, raw.format)
        const needed: [string, any][] = [['#ITEM', pair?.item], ['#OTHER', other],
          ['#ACTION', action?.op], ['#ACTNAME', action?.op], ['#ALT', alt?.op], ['#ACCEPT', alt?.op],
          ...SCHEME_TOKENS.map((tok): [string, any] => [tok, schemes[tok]])]
        const lacking = needed
          .find(([tok, have]) => null == have && new RegExp(tok + '\\b').test(JSON.stringify(raw)))
        if (null != lacking) {
          t.diagnostic(`skip "${raw.name}": needs ${lacking[0]}, which this SDK cannot drive`)
          continue
        }
        const credential = credentialOptions(probe, raw.credential, schemes)
        if (null != credential.lacking) {
          t.diagnostic(`skip "${raw.name}": needs ${credential.lacking}, which this SDK cannot drive`)
          continue
        }
        const given = { ...raw, options: { ...(raw.options || {}), ...credential.options } }

        const missing = missingFeature(probe, given)
        if (null != missing) {
          t.diagnostic(`skip "${raw.name}": needs the ${missing} feature, ` +
            'which this SDK does not generate')
          continue
        }
        const off = missingOption(given)
        if (null != off) {
          t.diagnostic(`skip "${raw.name}": needs the ${off} option, which this SDK does not have`)
          continue
        }

        const tokens: Record<string, string> = {}
        for (let i = 0; i < need; i++) { tokens['#OP' + (i + 1)] = acting[i].key }
        if (null != pair) {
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
        Object.assign(tokens, schemes)

        const kase = resolve(translated(given), tokens)
        ran++

        // Every failing case is reported, not only the first.
        try {
          await runCase(kase, byKey, name)
        }
        catch (err: any) {
          const msg = String(err?.message ?? err)
          failed.push(msg.startsWith(kase.name) ? msg : kase.name + ': ' + msg)
        }
      }

      // A section whose every case composes a feature this SDK does not
      // generate is inert, as one naming such a feature is.
      const absent = 0 === ran ? cases.map((c: any) => missingFeature(probe, c)) : []
      if (0 < absent.length && absent.every((f) => null != f)) {
        t.diagnostic(`feature.${name}: inert (every case needs a feature this SDK ` +
          `does not generate: ${[...new Set(absent)].sort().join(', ')})`)
        return t.skip(`every ${name} case needs a feature this SDK was generated without`)
      }
      if (0 === ran) { return inert(t, 'feature.' + name) }

      // Say how many ran: a partial run is legitimate, as an SDK with one
      // operation skips the cases that need two, and sdkgen's lanes read this
      // line, in the same wording, from every language's runner.
      t.diagnostic(`feature.${name}: ran ${ran} of ${cases.length} ` +
        `case(s) against ${usable.length} operation(s)`)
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
      const cases: any[] = corpus.option?.[name]?.basic?.set || []
      ok(0 < cases.length, `corpus section option.${name} ran ZERO cases`)

      const options = optionTokens()
      const probe = makeClient({})
      let ran = 0
      const lacking: string[] = []
      const failed: string[] = []
      for (const raw of cases) {
        const text = JSON.stringify(raw)
        const need = tokensUsed(raw)
        const unmet = requiredLacking(probe, raw)
        if (null != unmet) {
          t.diagnostic(`skip "${raw.name}": needs ${unmet}, which this SDK does not have`)
          continue
        }
        const absent = ['#WAS', '#NOW', '#RETIRED', '#REQUIRED']
          .find((tok) => null == options[tok] && new RegExp(tok + '\\b').test(text))
        if (null != absent) {
          t.diagnostic(`skip "${raw.name}": needs ${absent}, which this SDK does not have`)
          lacking.push(absent)
          continue
        }
        const schemes = schemeTokens(probe, raw.format)
        const unschemed = SCHEME_TOKENS
          .find((tok) => null == schemes[tok] && new RegExp(tok + '\\b').test(text))
        const credential = credentialOptions(probe, raw.credential, schemes)
        const undriven = unschemed ?? credential.lacking
        if (null != undriven) {
          t.diagnostic(`skip "${raw.name}": needs ${undriven}, which this SDK cannot drive`)
          continue
        }
        const given = { ...raw, options: { ...(raw.options || {}), ...credential.options } }
        const acting = await actingOps(featuresOf(raw))
        if (acting.length < need) {
          t.diagnostic(`skip "${raw.name}": needs ${need} operation(s) its features act on, ` +
            `this SDK offers ${acting.length}`)
          continue
        }
        const missing = missingFeature(probe, given)
        if (null != missing) {
          t.diagnostic(`skip "${raw.name}": needs the ${missing} feature, which this SDK does not generate`)
          continue
        }
        const off = missingOption(given)
        if (null != off) {
          t.diagnostic(`skip "${raw.name}": needs the ${off} option, which this SDK does not have`)
          continue
        }

        const tokens: Record<string, string> = { ...options, ...schemes }
        for (let i = 0; i < need; i++) { tokens['#OP' + (i + 1)] = acting[i].key }
        const kase = resolve(translated(given), tokens)
        ran++
        try {
          await runCase(kase, byKey)
        }
        catch (err: any) {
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
