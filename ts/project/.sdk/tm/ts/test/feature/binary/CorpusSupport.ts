import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

import { OPTION } from '../../../dist/Schema'
import { SDK, TEST_JSON_FILE, filled, finishes, place, translated, turnedOn } from '../../utility/index'
import {
  basic, CANARY, CONFIG, credentialed, featured, has, kept, quoted, SECRETS, signature,
} from './BinarySupport'


// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.

type Got = { url: string, method: string, headers: Record<string, string>, body: Buffer }

type Answer = { status?: number, headers?: Record<string, string>, body?: any }

// What one kind of case says for itself.
type Kind = {
  // The entity that a new client's calls are made on, and what a mock holds in test mode.
  begin: (world: any) => void
  mocked: (world: any, options: any) => any
  // Makes a step's call. The token that this leaves, and how its outcome differs.
  call: (world: any, step: any, ctrl: any) => Promise<any>
  token: (world: any) => any
  outcome: (world: any, out: any, got: any, token: any) => string[]
  // Holds a request against the one expected, and says whether it leaves the API's origin.
  check: (world: any, want: any, got: Got) => boolean
  reply: (world: any, one: any, got: Got) => Answer
}

type World = {
  kase: any, kind: Kind,
  client?: any, ent?: any, token?: any,
  // What of the client's own the API was sent first, as it is then to be each time.
  own?: string,
  // A client of this case holds no credential.
  open?: boolean,
  // What a step has yet to send, and the number of the step and of its request.
  wire: any[], at: [number, number],
  lines: string[], found: string[],
}


const CASES = JSON.parse(readFileSync(join(__dirname, '..', '..', TEST_JSON_FILE), 'utf8')).feature?.binary ?? {}

const ORIGIN = {
  api: 'https://api.example.test', far: 'https://files.example.test', other: 'https://other.example.test',
}

const TRANSPORT_HEADERS = ['accept', 'accept-encoding', 'connection', 'content-length', 'host', 'user-agent']

// The client's own secrets, and what the signature of every link begins with.
const COOKIE = 'sid-w5Nc8Jd2'
const OWN = [SECRETS[0], SECRETS[1], basic, COOKIE]
const STEM = signature(0).slice(0, -1)

const BLOCK = Buffer.from(Array.from({ length: 65536 }, (_v, i) => (i * 7 + (i >> 8)) & 255))

const TIME_AS: Record<string, (at: number) => any> = {
  iso: (at) => new Date(at).toISOString(),
  seconds: (at) => at / 1000,
  millis: (at) => at,
  local: (at) => new Date(at).toISOString().slice(0, 19),
  offset: (at) => new Date(at + 7200000).toISOString().slice(0, 19) + '+02:00',
  http: (at) => new Date(at).toUTCString(),
}


// A case with each word replaced, as `#SIG1` by the signature of the first link, and
// `{ in: 60 }` by a time so many seconds from `now`.
function filledIn(node: any, now: number, wordOf: (word: string, n: number) => string | undefined): any {
  if ('string' === typeof node) {
    return node.replace(/#([A-Z]+)(\d?)/g, (text, word, n) =>
      'SIG' === word ? signature(Number(n)) : wordOf(word, Number(n)) ?? text)
  }
  if (null == node || 'object' !== typeof node) return node
  if (Array.isArray(node)) return node.map((one) => filledIn(one, now, wordOf))
  return null != node.in ? TIME_AS[node.as ?? 'iso'](now + 1000 * node.in) : Object.fromEntries(
    Object.entries(node).map(([name, value]) => [filledIn(name, now, wordOf), filledIn(value, now, wordOf)]))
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


// A map with what a case states in place of its members, deep within it, where null
// takes one out.
function changed(held: any, given: any): any {
  if (null == given || 'object' !== typeof given || Array.isArray(given)) return given
  const own: any = { ...('object' === typeof held ? held : {}) }
  for (const [name, value] of Object.entries(given)) {
    own[name] = changed(own[name], value)
    if (null == own[name]) delete own[name]
  }
  return own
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


// The answer of an endpoint that has this for its record, where the model takes it from.
function recorded(point: any, record: any, headers: any = {}): Answer {
  const under = /^`(body.*)`$/.exec(point.transform?.res)?.[1] ?? 'body'
  const json: any = {}
  place(json, under, record)
  return { headers: { 'content-type': 'application/json', ...headers }, body: { json: json.body } }
}


// Holds what a request carries against the case. A bare one has nothing of the client's,
// and no header that neither the case names nor a transport adds.
function checkCarried(world: World, want: any, got: Got, bare: boolean): void {
  const wrong = (what: string) => note(world, 'wire', what)
  differs(got.headers, want.headers, 'its header').forEach(wrong)
  const length = String(got.body.length)
  differs(got.headers['content-length'] ?? length, length, 'its length').forEach(wrong)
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


// A fault of the runner's own, which an SDK would take for a lost request.
function sure<T>(world: World, run: () => T): T {
  try { return run() }
  catch (err: any) {
    note(world, 'wire', 'the runner failed: ' + err.message)
    throw err
  }
}


// The transport of a case: holds each request against the next one expected, and answers it.
async function answer(world: World, url: any, def: any): Promise<Response> {
  world.at[1] += 1
  const { req, res = {} } = world.wire.shift() ?? {}
  const headers: Record<string, string> = Object.fromEntries(Object.entries(def.headers || {})
    .map(([name, value]) => [name.toLowerCase(), String(value)]))
  const got = { url: String(url), method: String(def.method || 'GET').toUpperCase(), headers,
    body: Buffer.from(await new Response(def.body).arrayBuffer()) }
  if ('bare' === world.kase.control) headers['x-added'] = CANARY
  if (null == req) {
    note(world, 'wire', 'it is one more than the case has: ' + got.method + ' ' + got.url)
    throw new Error('the case answers no such request')
  }
  sure(world, () => checkCarried(world, req, got, world.kind.check(world, req, got)))
  // A late answer comes to no call that has been given up on.
  if (null != res.delay) await sleep(res.delay, null, { signal: def.signal }).catch(() => { throw def.signal.reason })
  if (true === res.lost) throw new Error('the connection was lost')
  const said = sure(world, () => world.kind.reply(world, { req, res }, got))
  const body: any = bytesOf(world, said.body)
  return new Response(0 === body.length ? null : body, { status: said.status ?? 200, headers: said.headers })
}


function openClient(world: World, how: any): void {
  const { kase, kind, lines, open } = world
  const line = (...said: any[]) => { lines.push(JSON.stringify(said)) }
  const logger = { trace: line, debug: line, info: line, warn: line, error: line, fatal: line }
  const feature = (how.feature ?? kase.feature ?? [])
    .map((one: any) => 'test' === one.name ? kind.mocked(world, one) : one)
  if (featured('log')) feature.push({ name: 'log', active: true, logger })
  // What the project starts for every client would add to the requests of a case.
  const started = Object.keys(CONFIG.feature || {})
    .filter((name) => turnedOn({}, name) && !feature.some((one: any) => name === one.name))
  const headers = { 'x-canary': CANARY, cookie: 'sid=' + COOKIE }
  world.client = new (SDK as any)(filled(translated({
    base: kase.origin.api, path: { prefix: '', suffix: '' },
    system: { fetch: (url: any, def: any) => answer(world, url, def) },
    ...(true === open ? { headers } : credentialed({ headers })),
    ...(how.options ?? kase.options),
    feature: [...feature, ...started.map((name) => ({ name, active: false }))],
  })))
  kind.begin(world)
}


async function runStep(world: World, step: any): Promise<void> {
  const { kase, kind } = world
  world.at = [world.at[0] + 1, 0]
  world.wire = [...(step.wire ?? [])]
  if (null == world.client || null != step.client) {
    openClient(world, step.client ?? {})
  }
  const ctrl: any = { explain: {}, ...step.ctrl }
  const began = Date.now()
  let got: any
  try { got = await finishes(kind.call(world, step, ctrl)) }
  catch (err: any) { ctrl.err = err }
  const took = Date.now() - began
  const { err, explain } = ctrl
  const out = step.out ?? {}
  const { code, status } = out.err ?? {}
  const token = kind.token(world)
  world.token = token ?? world.token
  if (0 < world.wire.length) note(world, 'wire', world.wire.length + ' more were to follow');
  [
    ...(took < (out.took ?? 0) ? ['it took no more than ' + took + ' ms'] : []),
    ...(null != out.err && null == err ? ['the call was to fail'] : []),
    ...(null == out.err && null != err ? ['the call failed: ' + err.code + ' ' + err.message] : []),
    ...differs(err, { code, status }, 'the error'),
    ...misses(String(err?.message), out.err ?? {}, 'the message ' + err?.message),
    ...Object.keys(out.kept ?? {}).flatMap((name) => differs(world.client['_' + name], out.kept[name], name)),
    ...kind.outcome(world, out, got, token),
  ].forEach((what) => note(world, 'out', what))

  // A token's own URL is all that shows a link.
  const lacks = [...OWN, STEM, ...(kase.secret ?? [])]
  const shown = { error: null == err ? '' : quoted(err), explain: JSON.stringify(explain),
    log: world.lines.join('\n'), token: JSON.stringify({ ...token, url: '' }), feature: kept(world.client) }
  for (const [name, text] of Object.entries(shown)) {
    misses(text, { lacks }, 'its ' + name).forEach((what) => note(world, 'secret', what))
  }
}


// Runs the steps of a case. What is wrong with it: a control must have a finding of
// its own, and no other case has any.
async function runSteps(world: World): Promise<string[]> {
  const { kase, found } = world
  for (const step of kase.steps) await runStep(world, step)
  const other = found.filter((what) => !what.startsWith(kase.control + ': '))
  return null == kase.control || other.length < found.length ? other :
    ['the check that it is a control of found nothing']
}


// The first plugin, feature or option of a case that this SDK does not have.
function lacksOf({ plugin = [], feature = [], options = {}, steps }: any, plugins: string[]): string | undefined {
  const clients = [{ feature, options }, ...steps.map((step: any) => step.client ?? {})]
  const features = clients.flatMap((one: any) => one.feature ?? []).map((one: any) => one.name)
  const ids = clients.flatMap((one: any) => Object.keys(one.options ?? {}))
  return [...plugins, ...plugin].find((name) => !has(name)) ?? features.find((name) => !featured(name)) ??
    ids.find((id) => null != OPTION[id]?.retired)
}


// Runs each case of these sections that this SDK can drive, and says how many that were.
function runSections(suite: string, names: string[], missing: (kase: any) => string | undefined,
  runCase: (kase: any) => Promise<string[]>): void {
  describe(suite, () => {
    for (const name of names) {
      test(name, async (t: any) => {
        const section = 'feature.binary.' + name
        if (null == CASES[name]) {
          return t.skip(section + ': no such section in this project\'s corpus')
        }
        const cases = CASES[name].set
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
          const found = await runCase(kase).catch((err: any) => ['threw: ' + String(err?.stack ?? err)])
          failed.push(...found.map((what) => kase.name + ': ' + what))
        }
        t.diagnostic(section + ': ran ' + ran + ' of ' + cases.length + ' case(s)')
        deepStrictEqual(failed, [], section + ': ' + failed.length + ' finding(s)')
        return 0 < ran ? undefined : t.skip(section + ': inert (this SDK can drive none of its cases)')
      })
    }
  })
}


export {
  bytesOf,
  changed,
  differs,
  filledIn,
  lacksOf,
  misses,
  note,
  ORIGIN,
  recorded,
  runSections,
  runSteps,
}

export type {
  Got,
  Kind,
  World,
}
