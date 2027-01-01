const { test, describe } = require('node:test')
const { deepStrictEqual, ok } = require('node:assert')
const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { setTimeout: sleep } = require('node:timers/promises')
const { OPTION } = require('../../../src/Schema')
const { SDK, TEST_JSON_FILE, filled, finishes, place, translated, turnedOn } = require('../../utility/index')
const {
  basic, CANARY, CONFIG, credentialed, featured, has, kept, quoted, SECRETS, signature,
} = require('./BinarySupport')


// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.

// A kind of case gives `begin`, for the entity that a new client's calls are made on, and
// `mocked`, for what a mock holds in test mode. Its `call` makes that of a step, with `token`
// and `outcome` for what this leaves. Its `check` holds a request against the one expected,
// and says whether it leaves the API's origin, and `reply` answers it.

// A world is a case as it runs. `own` is what of the client's own the API was sent first,
// `wire` what a step has yet to send, and `at` the number of the step and of its request.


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

const TIME_AS = {
  iso: (at) => new Date(at).toISOString(),
  seconds: (at) => at / 1000,
  millis: (at) => at,
  local: (at) => new Date(at).toISOString().slice(0, 19),
  offset: (at) => new Date(at + 7200000).toISOString().slice(0, 19) + '+02:00',
  http: (at) => new Date(at).toUTCString(),
}


// A case with each word replaced, as `#SIG1` by the signature of the first link, and
// `{ in: 60 }` by a time so many seconds from `now`.
function filledIn(node, now, wordOf) {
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
function bytesOf({ kase }, body) {
  if (null == body || 'string' === typeof body) return Buffer.from(body ?? '')
  if (undefined !== body.json) return Buffer.from(' '.repeat(body.pad ?? 0) + JSON.stringify(body.json))
  const from = body.from ?? 0
  const end = null == body.size ? kase.file.size : from + body.size
  return Buffer.concat(Array(Math.ceil(end / BLOCK.length)).fill(BLOCK)).subarray(from, end)
}


// How a value differs from what a case says of it, if anything: a map names only
// what the case is about, null is nothing, and `#ANY` is anything else.
function differs(got, want, at) {
  if (undefined === want) return []
  if (null != want && 'object' === typeof want) {
    return Object.keys(want).flatMap((name) => differs(got?.[name], want[name], at + '.' + name))
  }
  return ('#ANY' === want ? null != got : (got ?? null) === want) ? [] :
    [at + ' is ' + JSON.stringify(got ?? null) + ', not ' + JSON.stringify(want)]
}


// A map with what a case states in place of its members, deep within it, where null
// takes one out.
function changed(held, given) {
  if (null == given || 'object' !== typeof given || Array.isArray(given)) return given
  const own = { ...('object' === typeof held ? held : {}) }
  for (const [name, value] of Object.entries(given)) {
    own[name] = changed(own[name], value)
    if (null == own[name]) delete own[name]
  }
  return own
}


// The words that a text does not have in their order, and those it is to lack.
function misses(text, { has: words = [], lacks = [] }, at) {
  let from = 0
  const lost = words.filter((word) => {
    const found = text.indexOf(word, from)
    from = Math.max(from, found + word.length)
    return found < 0
  })
  return [...lost.map((word) => at + ' lacks ' + word),
    ...lacks.filter((word) => text.includes(word)).map((word) => at + ' has ' + word)]
}


function note({ found, at }, kind, what) {
  found.push(kind + ': step ' + at[0] + ' request ' + at[1] + ': ' + what)
}


// The answer of an endpoint that has this for its record, where the model takes it from.
function recorded(point, record, headers = {}) {
  const under = /^`(body.*)`$/.exec(point.transform?.res)?.[1] ?? 'body'
  const json = {}
  place(json, under, record)
  return { headers: { 'content-type': 'application/json', ...headers }, body: { json: json.body } }
}


// Holds what a request carries against the case. A bare one has nothing of the client's,
// and no header that neither the case names nor a transport adds.
function checkCarried(world, want, got, bare) {
  const wrong = (what) => note(world, 'wire', what)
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
function sure(world, run) {
  try { return run() }
  catch (err) {
    note(world, 'wire', 'the runner failed: ' + err.message)
    throw err
  }
}


// The transport of a case: holds each request against the next one expected, and answers it.
async function answer(world, url, def) {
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
  sure(world, () => checkCarried(world, req, got, world.kind.check(world, req, got)))
  // A late answer comes to no call that has been given up on.
  if (null != res.delay) await sleep(res.delay, null, { signal: def.signal }).catch(() => { throw def.signal.reason })
  if (true === res.lost) throw new Error('the connection was lost')
  const said = sure(world, () => world.kind.reply(world, { req, res }, got))
  const body = bytesOf(world, said.body)
  return new Response(0 === body.length ? null : body, { status: said.status ?? 200, headers: said.headers })
}


function openClient(world, how) {
  const { kase, kind, lines, open } = world
  const line = (...said) => { lines.push(JSON.stringify(said)) }
  const logger = { trace: line, debug: line, info: line, warn: line, error: line, fatal: line }
  const feature = (how.feature ?? kase.feature ?? [])
    .map((one) => 'test' === one.name ? kind.mocked(world, one) : one)
  if (featured('log')) feature.push({ name: 'log', active: true, logger })
  // What the project starts for every client would add to the requests of a case.
  const started = Object.keys(CONFIG.feature || {})
    .filter((name) => turnedOn({}, name) && !feature.some((one) => name === one.name))
  const headers = { 'x-canary': CANARY, cookie: 'sid=' + COOKIE }
  world.client = new SDK(filled(translated({
    base: kase.origin.api, path: { prefix: '', suffix: '' },
    system: { fetch: (url, def) => answer(world, url, def) },
    ...(true === open ? { headers } : credentialed({ headers })),
    ...(how.options ?? kase.options),
    feature: [...feature, ...started.map((name) => ({ name, active: false }))],
  })))
  kind.begin(world)
}


async function runStep(world, step) {
  const { kase, kind } = world
  world.at = [world.at[0] + 1, 0]
  world.wire = [...(step.wire ?? [])]
  if (null == world.client || null != step.client) {
    openClient(world, step.client ?? {})
  }
  const ctrl = { explain: {}, ...step.ctrl }
  const began = Date.now()
  let got
  try { got = await finishes(kind.call(world, step, ctrl)) }
  catch (err) { ctrl.err = err }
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
async function runSteps(world) {
  const { kase, found } = world
  for (const step of kase.steps) await runStep(world, step)
  const other = found.filter((what) => !what.startsWith(kase.control + ': '))
  return null == kase.control || other.length < found.length ? other :
    ['the check that it is a control of found nothing']
}


// The first plugin, feature or option of a case that this SDK does not have.
function lacksOf({ plugin = [], feature = [], options = {}, steps }, plugins) {
  const clients = [{ feature, options }, ...steps.map((step) => step.client ?? {})]
  const features = clients.flatMap((one) => one.feature ?? []).map((one) => one.name)
  const ids = clients.flatMap((one) => Object.keys(one.options ?? {}))
  return [...plugins, ...plugin].find((name) => !has(name)) ?? features.find((name) => !featured(name)) ??
    ids.find((id) => null != OPTION[id]?.retired)
}


// Runs each case of these sections that this SDK can drive, and says how many that were.
function runSections(suite, names, missing,
  runCase) {
  describe(suite, () => {
    for (const name of names) {
      test(name, async (t) => {
        const section = 'feature.binary.' + name
        if (null == CASES[name]) {
          return t.skip(section + ': no such section in this project\'s corpus')
        }
        const cases = CASES[name].set
        ok(0 < cases?.length, 'corpus section ' + section + ' holds ZERO cases')

        const failed = []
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
}


module.exports = {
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
