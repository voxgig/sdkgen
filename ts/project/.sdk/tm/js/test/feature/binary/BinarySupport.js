const { after } = require('node:test')
const { createHash } = require('node:crypto')
const Fs = require('node:fs')
const Os = require('node:os')
const Path = require('node:path')
const { ProjectNameSDK } = require('../../..')
const { atPath } = require('../../utility/index')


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
  for (const [, name] of (point.parts || []).join('/').matchAll(/\{([^{}\/]+)\}/g)) match[name] = 'p1'
  for (const p of point.args?.params || []) {
    if ('string' === typeof p?.name) match[p.name] = 'p1'
  }
  for (const name of point.select?.exist || []) {
    match[name] = 'p1'
  }
  const action = point.select?.$action
  return { match, data: { ...match, ...(null == action ? {} : { $action: action }) } }
}


// Headers that state a transfer's length, coding, range or condition.
const TRANSFER_HEADERS = ['accept-encoding', 'content-length', 'if-match', 'if-none-match',
  'if-range', 'range', 'transfer-encoding']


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
  return new ProjectNameSDK(atPath({
    base, auth: { active: false }, path: { prefix: '', suffix: '' }, ...sdkopts,
    feature: { ...sdkopts.feature, binary: { active: true, ...opts }, ...feature },
  }))
}


// The path that a request to the point asks for.
function urlOf(point) {
  return '/' + (point.parts || []).join('/').replace(/\{[^{}\/]+\}/g, 'p1').split(/[?#]/)[0]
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


// A transport that keeps each fetch definition it is handed, then sends it.
function recording() {
  const defs = []
  return { defs, fetch: async (url, def) => { defs.push(def); return fetch(url, def) } }
}


module.exports = {
  accessors,
  client,
  CONFIG,
  featured,
  handle,
  has,
  held,
  lacking,
  needs,
  partials,
  PLUGINS,
  PROBE,
  recording,
  refused,
  SET_HEADERS,
  sha,
  tmpdir,
  TRANSFER_HEADERS,
  urlOf,
}
