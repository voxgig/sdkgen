import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

import { OPTION } from '../../../dist/Schema'
import {
  SDK, TEST_JSON_FILE, filled, finishes, place, translated, turnedOn,
} from '../../utility/index'
import {
  basic, CANARY, CONFIG, credentialed, directOps, featured, has, held, kept, linkSlots, needs, PROBE, quoted,
  SECRETS, signature, stating,
} from './BinarySupport'
import type { LinkSlot } from './BinarySupport'


// The shared cases of a file that goes by a link which an answer hands out, and of
// one sent in an upload session at such a link. Each is a conversation: calls on a
// slot's handle, and for each the requests that it sends, with their answers.

// A case as it runs, on a slot of this SDK, with what the model is to say of its links.
type World = {
  kase: any, ref: LinkSlot, facts: any[],
  client?: any, ent?: any, handle?: any, token?: any,
  // How many links the API gave, the URL of the last, and the client's secrets that it is sent.
  links: number, url: string, own?: string,
  // What a step has yet to send, and the number of the step and of its request.
  wire: any[], at: [number, number],
  lines: string[], found: string[],
}


const CASES = JSON.parse(readFileSync(join(__dirname, '..', '..', TEST_JSON_FILE), 'utf8')).feature?.binary ?? {}

const SESSION_PLUGIN: Record<string, string> = {
  graph: 'session-graph', google: 'session-google', ietf: 'session-rufh', tus: 'session-tus',
}

const SLOTS = linkSlots(Object.keys(SESSION_PLUGIN))

const ORIGIN = {
  api: 'https://api.example.test', far: 'https://files.example.test', other: 'https://other.example.test',
}

const TRANSPORT_HEADERS = ['accept', 'accept-encoding', 'connection', 'content-length', 'host', 'user-agent']

// The client's own secrets, and what the signature of every link begins with.
const COOKIE = 'sid-w5Nc8Jd2'
const OWN = [SECRETS[0], SECRETS[1], basic, COOKIE]
const STEM = signature(0).slice(0, -1)

// The bytes of a case's file, over and over.
const BLOCK = Buffer.from(Array.from({ length: 65536 }, (_v, i) => (i * 7 + (i >> 8)) & 255))

const TIME_AS: Record<string, (at: number) => any> = {
  iso: (at) => new Date(at).toISOString(),
  seconds: (at) => at / 1000,
  millis: (at) => at,
  local: (at) => new Date(at).toISOString().slice(0, 19),
  offset: (at) => new Date(at + 7200000).toISOString().slice(0, 19) + '+02:00',
  http: (at) => new Date(at).toUTCString(),
}


// What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
// `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
// hands its link out, and `#ENDOP` for that of the one that completes a write.
function wordsOf(ref: LinkSlot, origin: Record<string, string>): Record<string, string> {
  const words: Record<string, string> = {}
  for (const [name, url] of Object.entries(origin)) {
    words[name.toUpperCase()] = url
    words[name.toUpperCase() + 'HOST'] = new URL(url).hostname
  }
  const key = (op: string, action?: string) => ref.entity + '.' + op + (action ? ':' + action : '')
  const writes = ['create', 'update', 'patch'].includes(ref.op) ? ref.op : 'update'
  words.SLOTOP = key('read' === ref.way ? 'load' : writes, ref.slot)
  words.LINKOP = key(ref.op, ref.point.select?.$action)
  words.ENDOP = key(ref.complete?.op, ref.complete?.action)
  return words
}


// A case with each word replaced, as `#SIG1` by the signature of the first link, and
// `{ in: 60 }` by a time so many seconds from `now`.
function filledIn(node: any, now: number, words: Record<string, string>): any {
  if ('string' === typeof node) {
    return node.replace(/#([A-Z]+)(\d?)/g, (text, word, n) =>
      'SIG' === word ? signature(Number(n)) : words[word] ?? text)
  }
  if (null == node || 'object' !== typeof node) return node
  if (Array.isArray(node)) return node.map((one) => filledIn(one, now, words))
  return null != node.in ? TIME_AS[node.as ?? 'iso'](now + 1000 * node.in) : Object.fromEntries(
    Object.entries(node).map(([name, value]) => [filledIn(name, now, words), filledIn(value, now, words)]))
}


// Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
// `from` where and how many, else to the file's end.
function bytesOf({ kase }: World, body: any): Buffer {
  if (null == body || 'string' === typeof body) return Buffer.from(body ?? '')
  if (undefined !== body.json) return Buffer.from(' '.repeat(body.pad ?? 0) + JSON.stringify(body.json))
  const from = body.from ?? 0
  const end = null == body.size ? kase.file.size : from + body.size
  return Buffer.concat(Array(Math.ceil(end / BLOCK.length)).fill(BLOCK)).subarray(from, end)
}


// How a value differs from what a case says of it, if anything: a map names only
// what the case is about, null is nothing, and `#ANY` is anything else.
function differs(got: any, want: any, at: string): string[] {
  if (undefined === want) return []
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


// The point that a request calls: of the link, of a completion, or of the slot's own operation.
function pointOf({ entity, slot, way, point, complete }: LinkSlot, which = 'link'): any {
  const { op, action } = 'complete' === which ? complete : { op: directOps(entity, slot, way)[0], action: slot }
  return 'link' === which ? point : CONFIG.entity[entity].op[op].points
    .find((one: any) => (action ?? '') === (one.select?.$action ?? ''))
}


// What the API answers with a record: the case's own, and in it each part of a
// link where the model says that it stands, as the operation's answer holds it.
function recordOf(world: World, point: any, { link, record: given, status }: any, from: string): any {
  const { kase, ref } = world
  const record: any = { ...needs(point).match, id: 'p1', ...given }
  const headers: any = { 'content-type': 'application/json' }
  if (null != link) {
    world.links += 1
    const parts = { url: kase.origin.far + '/files/take?sig=' + signature(world.links), ...link }
    world.url = URL.canParse(parts.url, from) ? new URL(parts.url, from).href : ''
    const put = (path: any, value: any) => {
      if ('string' !== typeof path || null == value) return
      path.startsWith('header:') ? headers[path.slice(7)] = value : place(record, path, value)
    }
    const { complete, ...fact } = world.facts[0]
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
function checkRequest(world: World, want: any, got: any): void {
  const wrong = (what: string) => note(world, 'wire', what)
  const { api } = world.kase.origin
  if ('api' === want.to && null == want.url && 'file' !== want.op) {
    const { method, parts } = pointOf(world.ref, want.op)
    const path = got.url.split('?')[0].slice(api.length + 1).split('/')
    if (!got.url.startsWith(api + '/') || path.length !== parts.length ||
      parts.some((part: string, i: number) => !part.startsWith('{') && part !== path[i])) {
      wrong('it goes to ' + got.url + ', not to ' + parts.join('/'))
    }
    differs(got.method, want.method ?? method, 'its method').forEach(wrong)
  }
  else {
    differs(got, { url: want.url ?? world.url, method: want.method }, 'it').forEach(wrong)
  }
  differs(got.headers, want.headers, 'its header').forEach(wrong)

  const length = String(got.body.length)
  differs(got.headers['content-length'] ?? length, length, 'its length').forEach(wrong)
  const bare = want.bare ?? 'api' !== want.to
  const body = want.body ?? (bare ? '' : '#ANY')
  if ('#ANY' !== body && !got.body.equals(bytesOf(world, body))) {
    wrong('its body of ' + got.body.length + ' byte(s) is not ' + JSON.stringify(body))
  }
  const all = [got.url, JSON.stringify(got.headers), got.body.toString('latin1')].join('\n')
  misses(all, want, 'it').forEach(wrong)
  if (!bare) {
    const own = [CANARY, ...OWN].filter((secret) => all.includes(secret)).join()
    world.own = world.own ?? own
    differs(got.headers, { 'x-canary': CANARY }, 'its header').forEach(wrong)
    return differs(own, world.own, 'what it has of the client').forEach(wrong)
  }
  const named = [...TRANSPORT_HEADERS, ...Object.keys(want.headers ?? {})]
  Object.keys(got.headers).filter((name) => !named.includes(name))
    .forEach((name) => note(world, 'bare', 'it has a header that no one stated: ' + name))
  misses(all, { lacks: [...OWN, CANARY] }, 'it').forEach((what) => note(world, 'bare', what))
}


// The transport of a case, below everything that the SDK does itself: it holds
// each request against the next that the case expects, and answers as that says.
async function answer(world: World, url: any, def: any): Promise<any> {
  world.at[1] += 1
  const { req, res = {} } = world.wire.shift() ?? {}
  const headers = Object.fromEntries(Object.entries(def.headers || {})
    .map(([name, value]) => [name.toLowerCase(), String(value)]))
  const got = { url: String(url), method: String(def.method || 'GET').toUpperCase(), headers,
    body: Buffer.from(await new Response(def.body).arrayBuffer()) }
  if ('bare' === world.kase.control) headers['x-added'] = CANARY
  if (null == req) {
    note(world, 'wire', 'it is one more than the case has: ' + got.method + ' ' + got.url)
    throw new Error('the case answers no such request')
  }
  checkRequest(world, req, got)
  // A late answer comes to no call that has been given up on.
  if (null != res.delay) await sleep(res.delay, null, { signal: def.signal }).catch(() => { throw def.signal.reason })
  if (true === res.lost) throw new Error('the connection was lost')
  const said = null == res.link && null == res.record ? res :
    recordOf(world, pointOf(world.ref, req.op), res, got.url)
  const body: any = bytesOf(world, said.body)
  return new Response(0 === body.length ? null : body, { status: said.status ?? 200, headers: said.headers })
}


// A client of the case's options over that transport, with a credential, a header
// and a cookie of its own that no other origin may see, and an entity to call.
function openClient(world: World, how: any): void {
  const { kase, ref, lines, token } = world
  const line = (...said: any[]) => { lines.push(JSON.stringify(said)) }
  const logger = { trace: line, debug: line, info: line, warn: line, error: line, fatal: line }
  // In test mode a mock holds a record of the slot's entity, and a file in the slot.
  const at = (one: any) => ({ [ref.entity]: { p1: one } })
  const mocked = ({ file, record, ...one }: any) => ({ ...one, entity: at({ ...needs(ref.point).match, ...record }),
    binary: null == file ? {} : at({ [ref.slot || '$body']: { type: file.type, data: bytesOf(world, file.body) } }) })
  const feature = (how.feature ?? kase.feature ?? []).map((one: any) => 'test' === one.name ? mocked(one) : one)
  if (featured('log')) feature.push({ name: 'log', active: true, logger })
  // What the project starts for every client would add to the requests of a case.
  const started = Object.keys(CONFIG.feature || {})
    .filter((name) => turnedOn({}, name) && !feature.some((one: any) => name === one.name))
  world.client = new (SDK as any)(filled(translated({
    base: kase.origin.api, path: { prefix: '', suffix: '' },
    system: { fetch: (url: any, def: any) => answer(world, url, def) },
    ...credentialed({ headers: { 'x-canary': CANARY, cookie: 'sid=' + COOKIE } }),
    ...(how.options ?? kase.options),
    feature: [...feature, ...started.map((name) => ({ name, active: false }))],
  })))
  world.handle = undefined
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


// The handle that a step calls: a link of the caller's own, by default the last, or the
// slot by its link alone, but where the case is about one that an operation writes as well.
function handleOf(world: World, step: any): any {
  const { kase, ref, facts, client, ent } = world
  if (null != step.own) {
    const { url = world.url, ...opts } = step.own
    world.url = url
    return client.binary.link(url, opts)
  }
  const { entity, slot, op, point, way } = ref
  const { session, direct } = kase.slot
  const link = { op, action: point.select?.$action ?? '', ...(null == session ? {} : { session: [session] }) }
  const def = { action: slot, link: Object.fromEntries(facts.map(({ dir }) => [dir, link])),
    ...(null == direct ? {} : { [way]: directOps(entity, slot, way)[0], max: direct }) }
  const made = '' === slot ? ent.binary() : ent.binary(slot)
  return new made.constructor(ent, { [slot]: def }, slot)
}


// The last token, or else the last link's URL, with what a step states: null takes one out.
function tokenOf({ token, url }: World, given: any): any {
  return null == given || 'object' !== typeof given || Array.isArray(given) ? given :
    Object.fromEntries(Object.entries({ url, ...token, ...given }).filter(([, value]) => null != value))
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
  const given = 'string' === typeof source ? source : bytesOf(world, source ?? {})
  return handle.put(null == source?.type ? given : client.binary.bytes(given, { type: source.type }),
    undefined === step.token ? opts : { ...opts, resume: tokenOf(world, step.token) }, ctrl)
}


async function runStep(world: World, step: any): Promise<void> {
  world.at = [world.at[0] + 1, 0]
  world.wire = [...(step.wire ?? [])]
  if (null == world.client || null != step.client) {
    openClient(world, step.client ?? {})
  }
  const ctrl: any = { explain: {}, ...step.ctrl }
  const began = Date.now()
  let got: any
  try { got = await finishes(called(world, step, ctrl)) }
  catch (err) { ctrl.err = err }
  const took = Date.now() - began
  const { err, explain } = ctrl
  if (0 < world.wire.length) note(world, 'wire', world.wire.length + ' more were to follow')
  if (took < (step.out?.took ?? 0)) note(world, 'out', 'it took no more than ' + took + ' ms')
  world.url = 'link' === step.do && null != got ? got.url : world.url
  const token = world.handle?.token()
  world.token = token ?? world.token
  checkOut(world, step.out ?? {}, got, err, token)

  // A token's own URL is all that shows a link.
  const lacks = [...OWN, STEM, ...(world.kase.secret ?? [])]
  const shown = { error: null == err ? '' : quoted(err), explain: JSON.stringify(explain),
    log: world.lines.join('\n'), token: JSON.stringify({ ...token, url: '' }), feature: kept(world.client) }
  for (const [name, text] of Object.entries(shown)) {
    misses(text, { lacks }, 'its ' + name).forEach((what) => note(world, 'secret', what))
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
    ...differs(world.ent.data(), out.record, 'the record'),
    ...Object.keys(out.kept ?? {}).flatMap((name) => differs(world.client['_' + name], out.kept[name], name)),
  ]
  if (undefined !== out.bytes && !bytesOf(world, out.bytes).equals(Buffer.from(got ?? ''))) {
    wrong.push('the ' + got?.length + ' byte(s) read are not ' + JSON.stringify(out.bytes))
  }
  wrong.forEach((what) => note(world, 'out', what))
}


// The slot that a case runs on: the first of its kind, by default of one whose link can
// be asked for again, which no operation moves the bytes of. `apart` says whether its
// own operation has another key than the one that hands out its link.
function slotOf(want: any): LinkSlot | undefined {
  // A link's form takes the encoder that only an SDK with such a body has.
  const forms = 'function' === typeof PROBE._rootctx.utility.codec?.multipart
  return SLOTS.find((ref) => want.way === ref.way &&
    (null == want.kind ? 'record' !== ref.kind : want.kind === ref.kind) &&
    (null == want.method || want.method === ref.point.method) &&
    (null != want.direct) === (0 < directOps(ref.entity, ref.slot, ref.way).length) &&
    (true !== want.complete || null != ref.complete) && (true !== want.form || forms) &&
    (null == want.apart || want.apart === (wordsOf(ref, {}).SLOTOP !== wordsOf(ref, {}).LINKOP)))
}


function missing({ slot, plugin = [], feature = [], options = {}, steps }: any): string | undefined {
  const clients = [{ feature, options }, ...steps.map((step: any) => step.client ?? {})]
  const plugins = ['indirect', SESSION_PLUGIN[slot.session] ?? 'indirect', ...plugin]
  const features = clients.flatMap((one: any) => one.feature ?? []).map((one: any) => one.name)
  const ids = clients.flatMap((one: any) => Object.keys(one.options ?? {}))
  return plugins.find((name) => !has(name)) ?? features.find((name) => !featured(name)) ??
    ids.find((id) => null != OPTION[id]?.retired) ??
    (null == slotOf(slot) ? 'a slot like ' + JSON.stringify(slot) : undefined)
}


async function runCase(raw: any): Promise<string[]> {
  const origin = { ...ORIGIN, ...raw.origin }
  const ref = slotOf(raw.slot) as LinkSlot
  const now = 1000 * Math.ceil(Date.now() / 1000)
  const kase = { ...filledIn(raw, now, wordsOf(ref, origin)), origin }
  const facts = [kase.fact ?? {}].flat().map((fact: any) => ({
    url: 'link.href', slot: ref.slot, dir: ref.way, session: kase.slot.session,
    complete: true === kase.slot.complete ? ref.complete : undefined, ...fact,
  }))
  const world: World = { kase, ref, facts, links: 0, url: '', wire: [], at: [0, 0], lines: [], found: [] }
  await stating(ref, facts, async () => {
    for (const step of kase.steps) await runStep(world, step)
  })

  // A case that a check must find something in, and no other check anything.
  const other = world.found.filter((what) => !what.startsWith(kase.control + ': '))
  return null == kase.control || other.length < world.found.length ? other :
    ['the check that it is a control of found nothing']
}


describe('LinkCorpus', () => {
  for (const name of ['link', 'session']) {
    test(name, async (t) => {
      const section = 'feature.binary.' + name
      if (null == CASES[name]) {
        return t.skip(section + ': no such section in this project\'s corpus')
      }
      const cases: any[] = CASES[name].set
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
      t.diagnostic(section + ': ran ' + ran + ' of ' + cases.length + ' case(s)')
      deepStrictEqual(failed, [], section + ': ' + failed.length + ' finding(s)')
      return 0 < ran ? undefined : t.skip(section + ': inert (this SDK can drive none of its cases)')
    })
  }
})
