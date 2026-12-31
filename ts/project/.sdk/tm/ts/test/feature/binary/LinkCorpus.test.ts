import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import { readFileSync } from 'node:fs'
import { join } from 'node:path'

import { OPTION } from '../../../dist/Schema'
import {
  SDK, TEST_JSON_FILE, filled, finishes, place, translated, turnedOn,
} from '../../utility/index'
import {
  basic, CANARY, CONFIG, credentialed, directOps, featured, has, held, kept, linkSlots, needs, quoted,
  SECRETS, signature, stating,
} from './BinarySupport'
import type { LinkSlot } from './BinarySupport'


// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link. Each is a conversation: calls on a
// slot's handle, and for each the requests that it sends, with their answers.

type Got = { url: string, method: string, headers: Record<string, string>, body: Buffer }

// A case as it runs, on a slot of this SDK: what its steps have left so far, the
// requests that the step at hand has yet to send, and all that is wrong.
type World = {
  kase: any, ref: LinkSlot,
  client?: any, ent?: any, handle?: any, token?: any,
  // How many links the API has handed out, and the URL of the last.
  links: number, url: string,
  wire: any[],
  // Which step it is, and which request of the step.
  at: [number, number],
  lines: string[], found: string[],
}


const SECTIONS = (() => {
  try {
    const corpus = JSON.parse(readFileSync(join(__dirname, '..', '..', TEST_JSON_FILE), 'utf8'))
    return corpus.feature?.binary ?? {}
  }
  catch (_e) { return {} }
})()

// The plugin that speaks each kind of upload session.
const SPEAKS: Record<string, string> = {
  graph: 'session-graph', google: 'session-google', ietf: 'session-rufh', tus: 'session-tus',
}

const SLOTS = linkSlots(Object.keys(SPEAKS))

const ORIGIN = {
  api: 'https://api.example.test', far: 'https://files.example.test', other: 'https://other.example.test',
}

// The headers that a transport adds by itself.
const ADDED = ['accept', 'accept-encoding', 'connection', 'content-length', 'host', 'user-agent']

// The client's own secrets, and what the signature of every link begins with.
const COOKIE = 'sid-w5Nc8Jd2'
const OWN = [SECRETS[0], SECRETS[1], basic, COOKIE]
const STEM = signature(0).slice(0, -1)

// The bytes of a case's file, over and over.
const BLOCK = Buffer.from(Array.from({ length: 65536 }, (_v, i) => (i * 7 + (i >> 8)) & 255))

// The forms in which a link states its end.
const TIME: Record<string, (at: number) => any> = {
  iso: (at) => new Date(at).toISOString(),
  seconds: (at) => at / 1000,
  millis: (at) => at,
  local: (at) => new Date(at).toISOString().slice(0, 19),
  offset: (at) => new Date(at + 7200000).toISOString().slice(0, 19) + '+02:00',
  http: (at) => new Date(at).toUTCString(),
}


// `#FAR` stands for an origin, `#SIG1` for the signature of the first link, and
// `{ in: 60 }` for a time so many seconds from `now`.
function filledIn(node: any, now: number, origin: any): any {
  if ('string' === typeof node) {
    return node.replace(/#(API|FAR|OTHER)/g, (_m, name) => origin[name.toLowerCase()])
      .replace(/#SIG(\d)/g, (_m, n) => signature(Number(n)))
  }
  if (null == node || 'object' !== typeof node) {
    return node
  }
  if (Array.isArray(node)) {
    return node.map((one) => filledIn(one, now, origin))
  }
  return null != node.in ? TIME[node.as ?? 'iso'](now + 1000 * node.in) :
    Object.fromEntries(Object.entries(node).map(([name, value]) => [name, filledIn(value, now, origin)]))
}


// Bytes as a case writes them: a text, JSON, or a part of its file, `from` where
// and how many, else to the file's end.
function bytesOf({ kase }: World, body: any): Buffer {
  if (null == body || 'string' === typeof body) {
    return Buffer.from(body ?? '')
  }
  if (undefined !== body.json) {
    return Buffer.from(JSON.stringify(body.json))
  }
  const from = body.from ?? 0
  const end = null == body.size ? kase.file.size : from + body.size
  return Buffer.concat(Array(Math.ceil(end / BLOCK.length)).fill(BLOCK)).subarray(from, end)
}


// How a value differs from what a case says of it, if anything: a map names only
// what the case is about, null is nothing, and `#ANY` is anything else.
function differs(got: any, want: any, at: string): string[] {
  if (undefined === want) {
    return []
  }
  if (null != want && 'object' === typeof want) {
    return Object.keys(want).flatMap((name) => differs(got?.[name], want[name], at + '.' + name))
  }
  return ('#ANY' === want ? null != got : (got ?? null) === want) ? [] :
    [at + ' is ' + JSON.stringify(got ?? null) + ', not ' + JSON.stringify(want)]
}


// The words that a text does not have in their order, and those it is to lack.
function misses(text: string, { has: words = [], lacks = [] }: any, at: string): string[] {
  let from = 0
  const lost = words.filter((word: string) => {
    const found = text.indexOf(word, from)
    from = Math.max(from, found + word.length)
    return found < 0
  })
  return [...lost.map((word: string) => at + ' lacks ' + word),
    ...lacks.filter((word: string) => text.includes(word)).map((word: string) => at + ' has ' + word)]
}


function note({ found, at }: World, kind: string, what: string): void {
  found.push(kind + ': step ' + at[0] + ' request ' + at[1] + ': ' + what)
}


// The point that a request to the API calls: that of the operation which hands
// the link out, which completes a write, or which moves the slot's bytes itself.
function pointOf({ ref }: World, op = 'link'): any {
  const { entity, slot, way, point, complete } = ref
  if ('link' === op) {
    return point
  }
  const [name, action] = 'complete' === op ? [complete.op, complete.action] :
    [directOps(entity, slot, way)[0], slot]
  return CONFIG.entity[entity].op[name].points
    .find((one: any) => (action ?? '') === (one.select?.$action ?? ''))
}


// What the API answers with a record: the case's own, and in it each part of a
// link where the model says that it stands, as the operation's answer holds it.
function recordOf(world: World, point: any, { link, record: given, status }: any): any {
  const { kase, ref } = world
  const record: any = { ...('record' === ref.kind ? {} : needs(point).match), id: 'p1', ...given }
  const headers: any = { 'content-type': 'application/json' }
  if (null != link) {
    world.links += 1
    const parts = { url: kase.origin.far + '/files/take?sig=' + signature(world.links), ...link }
    world.url = parts.url
    const put = (path: any, value: any) => {
      if ('string' !== typeof path || null == value) return
      path.startsWith('header:') ? headers[path.slice(7)] = value : place(record, path, value)
    }
    const [{ complete, ...fact }] = ref.point.links
    Object.keys(parts).forEach((name) => put(fact[name], parts[name]))
    Object.values(complete?.fields ?? {}).forEach((path) => put(path, link.part))
  }
  const under = /^`(body.*)`$/.exec(point.transform?.res)?.[1] ?? 'body'
  const json: any = {}
  place(json, under, 'list' === ref.op && point === ref.point ? [record] : record)
  return { status, headers, body: { json: json.body } }
}


// Holds a request against the one that the case expects. One to an origin that is
// not the API's carries nothing of the client's, and no header that neither the
// case names nor a transport adds.
function checkRequest(world: World, want: any, got: Got): void {
  const wrong = (what: string) => note(world, 'wire', what)
  if ('api' === want.to && null == want.url) {
    const { method, parts } = pointOf(world, want.op)
    const path = got.url.split('?')[0].slice(world.kase.origin.api.length + 1).split('/')
    if (!got.url.startsWith(world.kase.origin.api + '/') || path.length !== parts.length ||
      parts.some((part: string, i: number) => !part.startsWith('{') && part !== path[i])) {
      wrong('it goes to ' + got.url + ', not to ' + parts.join('/'))
    }
    differs(got.method, want.method ?? method, 'its method').forEach(wrong)
  }
  else {
    differs(got, { url: want.url ?? world.url, method: want.method }, 'it').forEach(wrong)
  }
  differs(got.headers, want.headers, 'its header').forEach(wrong)

  const bare = want.bare ?? 'api' !== want.to
  const body = want.body ?? (bare ? '' : '#ANY')
  if ('#ANY' !== body && !got.body.equals(bytesOf(world, body))) {
    wrong('its body of ' + got.body.length + ' byte(s) is not ' + JSON.stringify(body))
  }
  const all = [got.url, JSON.stringify(got.headers), got.body.toString('latin1')].join('\n')
  misses(all, want, 'it').forEach(wrong)
  if (!bare) {
    return differs(got.headers, { 'x-canary': CANARY }, 'its header').forEach(wrong)
  }
  const named = [...ADDED, ...Object.keys(want.headers ?? {})]
  Object.keys(got.headers).filter((name) => !named.includes(name))
    .forEach((name) => note(world, 'bare', 'it has a header that no one stated: ' + name))
  misses(all, { lacks: [...OWN, CANARY] }, 'it').forEach((what) => note(world, 'bare', what))
}


// The transport of a case, below everything that the SDK does itself: it holds
// each request against the next that the case expects, and answers as that says.
async function answer(world: World, url: any, def: any): Promise<any> {
  world.at[1] += 1
  const { req, res = {} } = world.wire.shift() ?? {}
  const got: Got = {
    url: String(url), method: String(def.method || 'GET').toUpperCase(),
    headers: Object.fromEntries(Object.entries(def.headers || {})
      .map(([name, value]) => [name.toLowerCase(), String(value)])),
    body: Buffer.from(await new Response(def.body).arrayBuffer()),
  }
  if ('bare' === world.kase.control) got.headers['x-added'] = CANARY
  if (null == req) {
    note(world, 'wire', 'it is one more than the case has: ' + got.method + ' ' + got.url)
    throw new Error('the case answers no such request')
  }
  checkRequest(world, req, got)
  if (true === res.lost) {
    throw new Error('the connection was lost')
  }
  const said = null == res.link && null == res.record ? res : recordOf(world, pointOf(world, req.op), res)
  const body: any = bytesOf(world, said.body)
  return new Response(0 === body.length ? null : body, { status: said.status ?? 200, headers: said.headers })
}


// A client of the case's options over that transport, with a credential, a header
// and a cookie of its own that no other origin may see, and an entity to call.
function openClient(world: World, how: any): void {
  const { kase, ref, lines, token } = world
  const line = (...said: any[]) => { lines.push(JSON.stringify(said)) }
  const logger = { trace: line, debug: line, info: line, warn: line, error: line, fatal: line }
  const feature = [...(how.feature ?? kase.feature ?? []),
    ...(featured('log') ? [{ name: 'log', active: true, logger }] : [])]
  // What the project starts for every client would add to the requests of a case.
  const started = Object.keys(CONFIG.feature || {})
    .filter((name) => turnedOn({}, name) && !feature.some((one) => name === one.name))
  world.client = new (SDK as any)(filled(translated({
    base: kase.origin.api, path: { prefix: '', suffix: '' },
    system: { fetch: (url: any, def: any) => answer(world, url, def) },
    ...credentialed({ headers: { 'x-canary': CANARY, cookie: 'sid=' + COOKIE } }),
    ...(how.options ?? kase.options),
    feature: [...feature, ...started.map((name) => ({ name, active: false }))],
  })))
  world.handle = undefined
  if (null == ref) {
    return
  }
  // The entity is one that names its record: that of a token, where there is one.
  world.ent = world.client[ref.accessor]()
  if (null != token) {
    world.ent.match(token.match)
  }
  else if ('record' !== ref.kind) {
    world.ent.data(held(ref))
    world.ent.match(held(ref))
  }
}


// The handle that a step calls: a link of the caller's own, or the slot by its
// link alone, but where the case is about one that an operation writes as well.
function handleOf(world: World, step: any): any {
  const { kase, ref, client, ent } = world
  if (null != step.own) {
    const { url, ...opts } = step.own
    world.url = url
    return client.binary.link(url, opts)
  }
  const { entity, slot, op, point, way } = ref
  const { session, direct } = kase.slot
  const link = { op, action: point.select?.$action ?? '', ...(null == session ? {} : { session: [session] }) }
  const def = { action: slot, link: { [way]: link },
    ...(null == direct ? {} : { [way]: directOps(entity, slot, way)[0], max: direct }) }
  const made = '' === slot ? ent.binary() : ent.binary(slot)
  return new made.constructor(ent, { [slot]: def }, slot)
}


// The last token with the parts that a step states, where null takes one out.
function tokenOf({ token }: World, given: any): any {
  return null == given || 'object' !== typeof given || Array.isArray(given) ? given :
    Object.fromEntries(Object.entries({ ...token, ...given }).filter(([, value]) => null != value))
}


async function called(world: World, step: any, ctrl: any): Promise<any> {
  const { client, ref } = world
  const { source, opts } = step
  if ('abort' === step.do) {
    return client.binary.abort(tokenOf(world, step.token), ctrl)
  }
  if ('call' === step.do) {
    const answered = await world.ent[ref.op](needs(ref.point).data, ctrl)
    world.ent = Array.isArray(answered) ? answered[0] : answered
    return
  }
  const handle = world.handle = handleOf(world, step)
  if ('put' !== step.do) {
    return 'link' === step.do ? handle.link(ref.way, opts, ctrl) : handle.bytes(opts, ctrl)
  }
  const bytes = bytesOf(world, source ?? {})
  return handle.put(null == source?.type ? bytes : client.binary.bytes(bytes, { type: source.type }),
    undefined === step.token ? opts : { ...opts, resume: tokenOf(world, step.token) }, ctrl)
}


async function runStep(world: World, step: any): Promise<void> {
  world.at = [world.at[0] + 1, 0]
  world.wire = [...(step.wire ?? [])]
  if (null == world.client || null != step.client) {
    openClient(world, step.client ?? {})
  }
  const ctrl: any = { explain: {}, ...step.ctrl }
  const { got, thrown } = await finishes(called(world, step, ctrl)).then(
    (got: any) => ({ got, thrown: undefined }), (thrown: any) => ({ got: undefined, thrown }))
  const err = thrown ?? ctrl.err
  if (0 < world.wire.length) {
    note(world, 'wire', world.wire.length + ' more were to follow')
  }
  const token = world.handle?.token()
  world.token = token ?? world.token
  checkOut(world, step.out ?? {}, got, err, token)

  // A token's own URL is all that shows a link.
  const shown = { error: null == err ? '' : quoted(err), explain: JSON.stringify(ctrl.explain),
    log: world.lines.join('\n'), token: JSON.stringify({ ...token, url: '' }), feature: kept(world.client) }
  for (const [name, text] of Object.entries(shown)) {
    misses(text, { lacks: [...OWN, STEM] }, 'its ' + name).forEach((what) => note(world, 'secret', what))
  }
}


function checkOut(world: World, out: any, got: any, err: any, token: any): void {
  const { code, status } = out.err ?? {}
  const wrong = [
    ...(null != out.err && null == err ? ['the call was to fail'] : []),
    ...(null == out.err && null != err ? ['the call failed: ' + err.code + ' ' + err.message] : []),
    ...differs(err, { code, status }, 'the error'),
    ...misses(String(err?.message), out.err ?? {}, 'the message ' + err?.message),
    ...differs(got, out.link, 'the link'),
    ...differs(token, out.token, 'the token'),
    ...differs(world.handle?.info(), out.info, 'info'),
    ...differs(world.ent?.data(), out.record, 'the record'),
  ]
  if (undefined !== out.bytes && !bytesOf(world, out.bytes).equals(Buffer.from(got ?? ''))) {
    wrong.push('the ' + got?.length + ' byte(s) read are not ' + JSON.stringify(out.bytes))
  }
  wrong.forEach((what) => note(world, 'out', what))
}


// The slot that a case runs on: the first of its kind, by default of one whose
// link can be asked for again, and which no operation moves the bytes of.
function slotOf(want: any): LinkSlot | undefined {
  return SLOTS.find(({ entity, slot, way, kind, point, complete }) => want.way === way &&
    (null == want.kind ? 'record' !== kind : want.kind === kind) &&
    (null == want.method || want.method === point.method) &&
    (null != want.direct) === (0 < directOps(entity, slot, way).length) &&
    (true !== want.complete || null != complete))
}


// What a case needs and this SDK does not have.
function missing({ slot, plugin = [], feature = [], options = {}, steps }: any): string | undefined {
  const clients = [{ feature, options }, ...steps.map((step: any) => step.client ?? {})]
  const plugins = ['indirect', ...plugin, ...(null == slot?.session ? [] : [SPEAKS[slot.session]])]
  const features = clients.flatMap((one: any) => (one.feature ?? []).map((it: any) => it.name))
  const ids = clients.flatMap((one: any) => Object.keys(one.options ?? {}))
  return plugins.find((name) => !has(name)) ?? features.find((name) => !featured(name)) ??
    ids.find((id) => null != OPTION[id]?.retired) ??
    (null == slot || null != slotOf(slot) ? undefined : 'a slot like ' + JSON.stringify(slot))
}


async function runCase(raw: any): Promise<string[]> {
  const origin = { ...ORIGIN, ...raw.origin }
  const kase = { ...filledIn(raw, 1000 * Math.ceil(Date.now() / 1000), origin), origin }
  const ref = slotOf(kase.slot ?? {}) as LinkSlot
  const world: World = { kase, ref, links: 0, url: '', wire: [], at: [0, 0], lines: [], found: [] }
  const facts = [kase.fact ?? {}].flat().map((fact: any) => ({
    url: 'link.href', slot: ref?.slot, dir: ref?.way, session: kase.slot?.session,
    complete: true === kase.slot?.complete ? ref.complete : undefined, ...fact,
  }))
  const run = async () => {
    for (const step of kase.steps) await runStep(world, step)
  }
  await (null == ref ? run() : stating(ref, facts, run))

  // A case that a check must find something in, and no other check anything.
  const other = world.found.filter((what) => !what.startsWith(kase.control + ': '))
  return null == kase.control || other.length < world.found.length ? other :
    ['the check that it is a control of found nothing']
}


describe('LinkCorpus', () => {
  for (const name of ['link', 'session']) {
    test(name, async (t) => {
      const section = 'feature.binary.' + name
      if (null == SECTIONS[name]) {
        t.diagnostic(section + ': no such section in this project\'s corpus')
        return t.skip('this project\'s test.json has no ' + section + ' section')
      }
      const cases: any[] = SECTIONS[name].set
      ok(0 < cases?.length, 'corpus section ' + section + ' holds ZERO cases')

      const failed: string[] = []
      let ran = 0
      for (const kase of cases) {
        const lacking = missing(kase)
        if (null != lacking) {
          t.diagnostic('skip "' + kase.name + '": needs ' + lacking + ', which this SDK does not have')
          continue
        }
        ran++
        const found = await runCase(kase).catch((err) => ['threw: ' + String(err?.stack ?? err)])
        failed.push(...found.map((what) => kase.name + ': ' + what))
      }
      if (0 === ran) {
        t.diagnostic(section + ': inert (this SDK can drive none of its cases)')
        return t.skip('this SDK can drive no ' + section + ' case')
      }
      t.diagnostic(section + ': ran ' + ran + ' of ' + cases.length + ' case(s)')
      deepStrictEqual(failed, [], section + ': ' + failed.length + ' finding(s)')
    })
  }
})
