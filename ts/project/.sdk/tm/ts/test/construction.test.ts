// A client at construction: makeOptions over a config that declares a
// credential, its servers and its features, and over the option keys this
// SDK's own table moves, retypes, retires or does not use.

import { test } from 'node:test'
import { deepStrictEqual, ok, strictEqual, throws } from 'node:assert'

import { ProjectNameSDK, config } from '..'
import { OPTION, OPTSPEC } from '../dist/Schema'
import { asGiven, atHome, atPath, credential, filled, pathOf, place, setIds, slotIds, walk } from './utility/index'


// A base of its own, so the client takes the first scheme, not a server's.
const BASE = 'https://keyless.example.test'

const OFF = { active: false }

const ENTRIES = Object.values(OPTION).sort((a, b) => a.slot - b.slot)

// The text a masked value reads as: the table's default, else the spec's.
const MASK = OPTION['clean.mask'].default ?? walk(OPTSPEC, OPTION['clean.mask'].path)

// The options the first scheme of this SDK reads its credential from.
const BOUND: string[] = slotIds(((config as any).schemes ?? [])[0]).slice(0, 2)

// The sets of schemes a client chooses between, and the first.
const SETS: any[] = (config as any).sets ?? []
const FIRST = SETS[0]

// What the first set is refused without, the options that set it, and the
// schemes of it that place a credential, by path.
const FIRST_REQUIRED: string[] = null != FIRST ? FIRST.credential.map(idPath) :
  (config as any).schemes?.[0]?.credential ?? (config as any).credential ?? []
const FIRST_NEEDS: string[] = null != FIRST ? FIRST.option.map(idPath) :
  (config as any).schemes?.[0]?.needs ?? (config as any).needs ?? []
const FIRST_SIGNS = (FIRST?.scheme ?? (config as any).schemes?.slice(0, 1) ?? [])
  .some((s: any) => 'hmac' === s.kind)

// The first of the servers the tests declare, by the name this SDK's own has
// where it requires one.
const NAMED = OPTION['server.name'].example ?? 'production'

const CONFIG = {
  main: { name: 'Probe' },
  feature: { secrets: {}, test: {} },
  options: atPath({
    base: 'https://{region}.api.example.test',
    server: { variable: { region: 'eu' } },
  }),
  servers: [
    { name: NAMED, url: 'https://{region}.api.example.test', variables: { region: 'eu' } },
    { name: 'sandbox', url: 'https://sandbox.example.test' },
  ],
  credential: BOUND.map((id) => OPTION[id].path),
}

// The same with station generated beside secrets.
const STATIONED = { ...CONFIG, feature: { ...CONFIG.feature, station: {} } }

// The config's options where the generator sets them.
const CONFIGURED: any = atHome((config as any).options) ?? {}

// Whether the config itself sets a credential the first scheme reads.
const KEYED = Object.keys(credential('')).some((id) => {
  const val = id.split('.').reduce((node: any, key: string) => node?.[key], CONFIGURED)
  return 'string' === typeof val && '' !== val
})

function idPath(id: string): string {
  return OPTION[id]?.path ?? id
}

// The active feature that resolves the credential, in these options.
function resolver(options: any): string | undefined {
  return ['secrets', 'station'].find((name) => true === walk(options, pathOf('feature.' + name + '.active')))
}

// Why a config that starts such a feature leaves the keyless tests nothing to prove.
function resolved(): string | undefined {
  const name = resolver((new ProjectNameSDK(atPath({ base: BASE, auth: OFF })) as any).options())
  return null == name ? undefined : 'keyless: skipped, the ' + name + ' feature resolves the credential'
}

// Options holding a value at each of these paths.
function holding(paths: string[], value: string): any {
  const opts: any = {}
  for (const path of paths) { place(opts, path, value) }
  return opts
}

function placed(path: string, value: any): any {
  const opts: any = {}
  place(opts, path, value)
  return opts
}

// The options makeOptions makes of these under a config, each at its path.
function made(options: any, config: any = CONFIG): any {
  const client: any = ProjectNameSDK.test()
  const utility = client._utility
  return utility.makeOptions(utility.makeContext({ client, utility, options, config }))
}

// The same, given and answered where the generator sets each option. A base or
// a scheme filled in here would replace the config's.
function construct(options: any): any {
  return atHome(made(filled(asGiven(options), pathOf('base'), pathOf('auth.scheme'))))
}

function refused(options: any, code: string, ...words: string[]): void {
  throws(() => construct(options), (err: any) => {
    strictEqual(err.code, code, err.message)
    strictEqual(err.isProjectNameError, true, err.message)
    for (const word of words) {
      ok(err.message.includes(word), word + ': ' + err.message)
    }
    return true
  })
}

// Each request header, by lower-cased name, a name spelled twice joined.
function lowered(headers: any): Record<string, string> {
  const out: Record<string, string> = {}
  for (const [key, value] of Object.entries(headers ?? {})) {
    const name = key.toLowerCase()
    out[name] = (null == out[name] ? '' : out[name] + ', ') + String(value)
  }
  return out
}

// A header name in lower case, and with its first letter upper case.
function spellings(name: string): string[] {
  const lower = name.toLowerCase()
  return [lower, lower.charAt(0).toUpperCase() + lower.slice(1)]
}

function whereOf(scheme: any): string {
  return scheme?.auth?.in ?? 'header'
}

// The config omits the name where it is the default.
function nameOf(scheme: any): string {
  return String(scheme?.auth?.name ?? 'Authorization')
}

function schemeAt(where: string, name: string): any {
  return { auth: { in: where, name } }
}

// The options that set a value under a scheme's name for every call: a header
// or a cookie, in each spelling of the header, or a parameter's default.
function ways(scheme: any, value: string): any[] {
  const [where, name] = [whereOf(scheme), nameOf(scheme)]
  return 'query' === where ? [{ params: { [name]: value } }] :
    spellings('cookie' === where ? 'cookie' : name).map((header) =>
      ({ headers: { [header]: 'cookie' === where ? 'theme=dark; ' + name + '=' + value : value } }))
}

function answered(status: number, statusText = 'OK'): Response {
  return new Response('{}', { status, statusText, headers: { 'content-type': 'application/json' } })
}


test('construction: refuses a client with no credential', (t) => {
  if (0 === BOUND.length) {
    return t.skip('this SDK declares no scheme, so no credential is required')
  }
  const paths = CONFIG.credential
  refused({}, 'auth_required', 'set the ' + paths.join(' and ') + ' option',
    'set ' + pathOf('auth.active') + ' to false')
  if (1 < paths.length) {
    const last = 'the ' + paths[paths.length - 1] + ' option'
    const some = holding(paths.slice(0, -1), 'k1')
    refused(some, 'auth_required', last)
    place(some, paths[paths.length - 1], '')
    refused(some, 'auth_required', last)
  }
  refused({ feature: { secrets: { active: false } } }, 'auth_required')
  refused({ feature: { station: { active: false } } }, 'auth_required')
})


test('construction: exemptions', (t) => {
  if (0 === BOUND.length) {
    return t.skip('this SDK declares no scheme, so no credential is required')
  }
  for (const options of [
    credential('k1', 's1'),
    { auth: OFF },
    { test: { active: true } },
    { feature: { test: { active: true } } },
    { feature: { secrets: { active: true } } },
  ]) {
    construct(options)
  }
})


// Station places the credential at the transport, as secrets does: generated,
// or carried by an extend instance, which is how station adopts a client.
test('construction: an active station exempts it', (t) => {
  if (0 === BOUND.length) {
    return t.skip('this SDK declares no scheme, so no credential is required')
  }
  const on = { active: true }
  atHome(made(atPath({ feature: { station: on } }), STATIONED))
  throws(() => made(atPath({ feature: { station: OFF } }), STATIONED),
    (err: any) => 'auth_required' === err.code)
  refused({ feature: { station: on } }, 'feature_unknown', "no feature is named 'station'")
  if (null == OPTION.extend.retired) {
    construct({ feature: { station: on }, extend: [{ name: 'station' }] })
  }
  strictEqual(resolver(atPath({ feature: { station: on } })), 'station')
  strictEqual(resolver(atPath({ feature: { station: OFF } })), undefined)
})


test('construction: names a server', () => {
  const named: [any, string][] = [
    [{ server: { name: 'sandbox' } }, 'https://sandbox.example.test'],
    [{ server: { name: NAMED } }, 'https://eu.api.example.test'],
    [{ server: { name: 'sandbox' }, base: 'http://localhost:9000' }, 'http://localhost:9000'],
    [{}, 'https://eu.api.example.test'],
    [{ server: { variable: { region: 'us' } } }, 'https://us.api.example.test'],
  ]
  for (const [options, base] of named) {
    strictEqual(construct({ ...options, auth: OFF }).base, base, JSON.stringify(options))
  }
  refused({ auth: OFF, server: { name: 'prod' } }, 'server_unknown', "'prod'", NAMED + ', sandbox')
  refused({ auth: OFF, server: { name: 'prod' }, test: { active: true } }, 'server_unknown')
})


test('construction: refuses an unfillable server variable', () => {
  refused({ auth: OFF, server: { variable: { region: '' } } }, 'server_var_required',
    "the server variable 'region' is required", 'https://{region}.api.example.test')
  strictEqual(construct({ server: { variable: { region: '' } }, test: { active: true } }).base,
    'https://test-region.api.example.test')
})


test('construction: refuses an invalid option', () => {
  refused({ auth: OFF, base: { zz: 'ZZVALUE1' } }, 'options_invalid',
    pathOf('base').split('.').pop()!, 'ZZVALUE1')
  // The value is a credential where the SDK takes one, else a value to clean.
  const keys = credential('ZZSECRET1', 's1')
  const given = 0 < Object.keys(keys).length ? keys : { clean: { values: ['ZZSECRET1'] } }
  throws(() => construct({ ...given, base: { zz: 'ZZSECRET1' } }), (err: any) => {
    strictEqual(err.code, 'options_invalid', err.message)
    ok(!(err.message + JSON.stringify(err)).includes('ZZSECRET1'), err.message)
    return true
  })
})


test('construction: refuses a feature the SDK does not generate', () => {
  const on = { active: true }
  refused({ auth: OFF, feature: { nosuch: on } }, 'feature_unknown',
    "no feature is named 'nosuch'", 'the SDK generates secrets, test')
  refused({ auth: OFF, feature: [{ ...on, name: 'nosuch' }] }, 'feature_unknown', "'nosuch'")
  refused({ feature: { nosuch: on, secrets: on } }, 'feature_unknown', "'nosuch'")
  refused({ auth: OFF, clean: { values: ['nosuch'] }, feature: { nosuch: on } },
    'feature_unknown', "no feature is named '" + MASK + "'")
  construct({ auth: OFF, feature: { nosuch: { active: false } } })
  construct({ auth: OFF, feature: { nosuch: {} } })
  const carried = { auth: OFF, feature: { nosuch: on }, extend: [{ name: 'nosuch' }] }
  if (null == OPTION.extend.retired) {
    construct(carried)
  }
  else {
    refused(carried, 'option_retired', 'the ' + OPTION.extend.path + ' option is retired')
  }
})


// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
test('construction: keyless', async (t) => {
  const required = FIRST_REQUIRED
  const placing: any[] = (FIRST?.scheme ?? [{ auth: CONFIGURED.auth ?? {} }])
    .filter((s: any) => 'hmac' !== s.kind)
  if (FIRST_SIGNS) {
    return t.skip('keyless: skipped, the first scheme signs, which the hmac feature does')
  }
  const why = resolved()
  if (null != why) {
    return t.skip(why)
  }
  if (KEYED) {
    return t.skip("keyless: skipped, this SDK's config sets a credential")
  }

  const sent: { url: string, headers: Record<string, string> }[] = []
  const fetch = async (url: any, init: any) => {
    sent.push({ url: String(url), headers: lowered(init?.headers) })
    return answered(200)
  }
  const options = { base: BASE, system: { fetch } }

  if (0 < required.length) {
    throws(() => new ProjectNameSDK(atPath(options)), (err: any) => {
      strictEqual(err.code, 'auth_required', err.message)
      for (const name of required) {
        ok(err.message.includes(name), name + ': ' + err.message)
      }
      ok(err.message.includes('set ' + pathOf('auth.active') + ' to false'), err.message)
      return true
    })
    strictEqual(sent.length, 0)
    console.log('keyless: refused without ' + required.join(', '))
    return
  }

  const res: any = await new ProjectNameSDK(atPath(options)).direct({ path: '/keyless', method: 'GET' })
  ok(res.ok, 'the request failed: ' + res.err?.message)
  strictEqual(sent.length, 1, 'one request')

  const seen = JSON.stringify(sent[0])
  for (const scheme of placing) {
    const auth = scheme.auth ?? {}
    const name = String(auth.name ?? '').toLowerCase()
    const where = auth.in ?? 'header'
    for (const header of ['authorization', 'cookie', 'header' === where ? name : '']) {
      strictEqual(sent[0].headers[header], undefined, header + ' was sent: ' + seen)
    }
    if ('query' === where && '' !== name) {
      ok(!new URL(sent[0].url).searchParams.has(auth.name), 'the credential parameter was sent: ' + seen)
    }
  }
  ok(!Object.values(sent[0].headers).some((v) => /^(basic|bearer)\b/i.test(v)),
    'a credential header was sent: ' + seen)
  console.log('keyless: sent 1 request, no credential')
})


// What an unauthorized answer says where the first set lacks these options, and
// the feature that would place a credential for one of its schemes.
function unset(names: string[]): string {
  const last = names.length - 1
  const listed = 1 < last ? names.slice(0, last).join(', ') + ' and ' + names[last] : names.join(' and ')
  const lacking = (FIRST?.scheme ?? [])
    .filter((x: any) => slotIds(x).some((id) => names.includes(idPath(id))))
  const feature = lacking.map((x: any) => x.feature).find((name: any) => null != name)
  return ': the ' + listed + (1 < names.length ? ' options are' : ' option is') + ' not set' +
    (null == feature ? '' : (1 < names.length ? ', and' : ' and') + ' the ' + feature + ' feature is not active')
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
test('construction: keyless 401', async (t) => {
  const required = FIRST_REQUIRED
  const needs = FIRST_NEEDS
  if (FIRST_SIGNS) {
    return t.skip('keyless: skipped, the first scheme signs, which the hmac feature does')
  }
  const why = resolved()
  if (null != why) {
    return t.skip(why)
  }
  if (KEYED) {
    return t.skip("keyless: skipped, this SDK's config sets a credential")
  }

  const answer = async (options: any): Promise<string> => (await answer401(options)).said

  const bare = 'request: 401: Unauthorized'
  const named = needs.join(' and ')
  if (0 === required.length) {
    strictEqual(await answer({}), 0 === needs.length ? bare : bare + unset(needs))
    console.log('keyless: 401 names ' + (0 === needs.length ? 'no option' : named))
    if (1 < needs.length) {
      const set = needs.slice(1)
      strictEqual(await answer(holding(set, 'k1')), bare + unset(needs.slice(0, 1)))
      console.log('keyless: 401 with ' + set.join(' and ') + ' set names ' + needs[0])
    }
  }
  if (0 < needs.length) {
    strictEqual(await answer({ auth: OFF }), bare + ': auth is switched off for this client')
    console.log('keyless: 401 with auth off says so')
  }
  const keys = 0 < needs.length ? holding(needs, 'k1') : credential('k1')
  const keyed = await answer(keys)
  strictEqual(keyed, bare)
  console.log('keyless: 401 with a credential reads ' + keyed)
  // Station places the credential after the auth step, which leaves no mark.
  if (null == OPTION.extend.retired && !(config as any).hasFeature('station')) {
    strictEqual(await answer({ feature: { station: { active: true } },
      extend: [{ name: 'station', version: '0.0.0', active: true, init() { } }] }), bare)
    console.log('keyless: 401 with station active reads bare')
  }
  if (0 < required.length) {
    return
  }

  // What the caller sets under the scheme's name goes out where the client
  // places no credential and gives way to the one it places, once either way,
  // and the refusal names no option. A set of several schemes has no one name.
  const scheme = null == FIRST ? { auth: CONFIGURED.auth } : FIRST.scheme[0]
  if ((null != FIRST && 1 < FIRST.scheme.length) || (null == scheme.auth?.name && 0 === needs.length)) {
    console.log("keyless: 401 with the caller's own credential: none, the first set has no one name")
    return
  }
  let sent = 0
  let replaced = 0
  let read = 0
  for (const way of ways(scheme, 'OWN01')) {
    for (const options of [{}, { auth: OFF }, keys]) {
      const which = JSON.stringify({ ...way, ...options })
      const { said, wire } = await answer401({ ...way, ...options }, scheme)
      const value = String(carried(wire, scheme))
      if (keys === options) {
        ok(!/OWN01|, |undefined/.test(value), which + ': ' + value)
        replaced++
      }
      else {
        strictEqual(value, 'OWN01', which)
        sent++
      }
      strictEqual(said, bare, which + ': ' + said)
      read++
    }
  }
  console.log("keyless: 401 with the caller's own " + whereOf(scheme) + ': sent ' + sent +
    ', replaced ' + replaced + ', bare ' + read)
})


// options() copies the map the client reads: a write into the copy, at any
// depth, or a replaced entry, changes no request, sent directly or by an
// operation's steps, and no later copy holds it.
test('construction: a write into the options changes no request', async () => {
  const sent: string[] = []
  const fetch = async (url: any, init: any) => {
    const probe = Object.keys(lowered(init?.headers)).filter((name) => name.startsWith('x-probe-'))
    sent.push(new URL(String(url)).host + ' ' + probe.sort().join(','))
    return answered(200)
  }
  // A project may start cache for every client, which would answer the repeats.
  const client: any = new ProjectNameSDK(atPath({ base: BASE, auth: OFF,
    headers: { 'x-probe-a': '1' }, system: { fetch }, feature: { cache: OFF } }))
  const point = { parts: [], args: { params: [] }, params: [], alias: {}, transform: {} }

  const call = async () => {
    const res: any = await client.direct({ path: '/probe', method: 'GET' })
    ok(res.ok, 'the request failed: ' + res.err?.message)
    const utility = client.utility()
    const ctx = utility.makeContext({ opname: 'list', point }, client._rootctx)
    for (const step of [utility.makeSpec, utility.makeRequest, utility.makeResponse]) {
      const out = await step(ctx)
      if (out instanceof Error) throw out
    }
    ok(null == ctx.result?.err, String(ctx.result?.err?.message))
  }

  const written = 'https://written.example.test'
  await call()
  const copy = client.options()
  walk(copy, pathOf('headers'))['x-probe-b'] = '2'
  place(copy, pathOf('base'), written)
  await call()
  place(copy, pathOf('headers'), { 'x-probe-c': '3' }, true)
  await call()
  deepStrictEqual(sent, Array(6).fill(new URL(BASE).host + ' x-probe-a'))
  const read = client.options()
  strictEqual(walk(read, pathOf('base')), BASE)
  deepStrictEqual(Object.keys(walk(read, pathOf('headers')) ?? {})
    .filter((name) => name.startsWith('x-probe-')), ['x-probe-a'])
})


type Case = { options: any, code: string, at: string, text: string }

// What makeOptions refuses these with: its code and message.
function refusal(options: any, config: any = CONFIG): [string, string] {
  try {
    made(options, config)
  }
  catch (err: any) {
    return [err.code, err.message]
  }
  return ['', 'nothing was refused: ' + JSON.stringify(options)]
}

// Each refused alone, auth off beside it where that is another key.
function check(cases: Case[]): void {
  const off = pathOf('auth.active')
  const failed: string[] = []
  for (const c of cases) {
    const options = { ...c.options }
    if (off.split('.')[0] !== c.at.split('.')[0]) place(options, off, false)
    const [code, message] = refusal(options)
    const words = ': the ' + c.at + ' option ' + c.text
    if (c.code !== code || !message.endsWith(words)) {
      failed.push(JSON.stringify(c.options) + ': wanted ' + c.code + ' ending ' + JSON.stringify(words) +
        ', got ' + code + ': ' + message)
    }
  }
  deepStrictEqual(failed, [])
}

// Each former path an active option lists, naming each option set there now.
function movedCases(): Case[] {
  const taken: Record<string, string[]> = {}
  for (const entry of ENTRIES.filter((e) => e.active)) {
    for (const was of entry.was) { (taken[was] = taken[was] ?? []).push(entry.path) }
  }
  return Object.keys(taken).sort().map((at) => ({ options: placed(at, 'sample'), code: 'option_moved', at,
    text: 'has moved: set ' + taken[at].sort().join(' or ') + ' instead' }))
}

// A value as an option's record writes it: null, an integer, or a quoted string.
function literal(text: string): any {
  return 'null' === text ? null : /^-?\d+$/.test(text) ? Number(text) :
    /^['"]/.test(text) ? text.slice(1, -1) : text
}

const SAMPLES: Record<string, any> = { string: 'prod', map: { region: 'eu' }, number: 1, null: null }

// A value in the form an option had, at the path it had it.
function earlierCases(): Case[] {
  return ENTRIES.filter((e) => e.active && null != e.earlier).map((e) => {
    const { at, code, from, text } = e.earlier!
    const value = 'option_retyped' === code ? literal(text.split(' in place of ').pop()!) : SAMPLES[from]
    return { options: placed(at, value), code, at, text }
  })
}

function retiredCases(): Case[] {
  return ENTRIES.filter((e) => null != e.retired).map((e) => ({ options: placed(e.path, true),
    code: 'option_retired', at: e.path, text: 'is retired: ' + e.retired }))
}

// A credential no scheme reads, at its path or at a former path only such
// options list, the first of them in the table giving the reason.
function unusedCases(): Case[] {
  const listed = new Set(ENTRIES.filter((e) => e.active).flatMap((e) => e.was))
  const cases: Record<string, Case> = {}
  for (const entry of ENTRIES.filter((e) => null != e.unused)) {
    for (const at of [entry.path, ...entry.was].filter((p) => !listed.has(p) && null == cases[p])) {
      cases[at] = { options: placed(at, 'sample'), code: 'option_unused', at,
        text: 'is not used: ' + entry.unused }
    }
  }
  return Object.values(cases)
}


test('construction: refuses an option at a key it has left', () => {
  const cases = [...movedCases(), ...earlierCases().filter((c) => 'option_moved' === c.code)]
  ok(0 < cases.length, "this SDK's table moves no option")
  check(cases)
  const twice = cases.filter((c) => c.text.includes(' or '))
  console.log('moved: refused ' + cases.length + ' key(s), ' + twice.length + ' naming more than one option')
})


test('construction: refuses a value of the type an option had', () => {
  const cases = earlierCases().filter((c) => 'option_retyped' === c.code)
  ok(0 < cases.length, "this SDK's table retypes no option")
  const values = cases.map((c) => walk(c.options, c.at))
  ok(values.some((v) => 'string' === typeof v) && values.includes(null), JSON.stringify(values))
  check(cases)
  console.log('retyped: refused ' + cases.length + ' value(s)')
})


test('construction: refuses a retired option', () => {
  const cases = retiredCases()
  ok(0 < cases.length, "this SDK's table retires no option")
  check(cases)
  console.log('retired: refused ' + cases.length + ' option(s)')
})


// A client outside test mode has to set a required option, and one of a
// feature's only where it turns the feature on, however it does.
test('construction: a required option', (t) => {
  const required = ENTRIES.filter((e) => e.required)
  if (0 === required.length) {
    return t.skip('this SDK requires no option')
  }
  const at = (name: string) => pathOf('feature.' + name + '.active')
  const given = (on: string[], testmode = false) => {
    const opts = asGiven({ base: BASE, auth: OFF })
    const paths = [...on.map(at), ...(testmode ? [OPTION['test.active'].path] : [])]
    paths.forEach((path) => place(opts, path, true))
    return opts
  }
  // The config as a model that turns the feature on leaves it.
  const switched = (name: string) => {
    const cfg = JSON.parse(JSON.stringify(config))
    const inside = pathOf('feature') + '.' + name + '.'
    const path = at(name)
    place(cfg, path.startsWith(inside) ? 'feature.' + name + '.options.' + path.slice(inside.length) :
      'options.' + path, true)
    return cfg
  }

  // A test client is refused for none, and shows which start with no value.
  const names = [...new Set(required.flatMap((e) => e.feature ?? []))].filter((name) => 'test' !== name)
  const held = made(given(names, true), config)
  const unset = required.filter((e) => [undefined, null, ''].includes(walk(held, e.path)))
  const own = names.filter((name) => true === walk(made(given([], true), config), at(name)))

  let refused = 0
  let created = 0
  const judge = (options: any, on: string[], cfg: any = config) => {
    const want = unset.find((e) => null == e.feature || on.includes(e.feature))
    const [code, message] = refusal(options, cfg)
    if (null == want) {
      strictEqual(code, '', message)
      created++
      return
    }
    strictEqual(code, 'option_required', message)
    ok(message.endsWith(': the ' + want.path + ' option is required'), message)
    refused++
  }

  judge(given([]), own)
  for (const name of names) {
    const others = own.filter((n) => n !== name)
    const off = given([])
    place(off, at(name), false)
    judge(given([name]), [...others, name])
    judge(given([]), [...others, name], switched(name))
    judge(off, others)
    judge(off, others, switched(name))
    if (at(name) === pathOf('feature') + '.' + name + '.active') {
      const listed = given([])
      place(listed, pathOf('feature'), [{ name, active: true }], true)
      judge(listed, [...others, name])
    }
  }
  console.log('required: refused ' + refused + ' client(s), created ' + created + ' with its feature off')
})


test('construction: refuses a credential no scheme reads', (t) => {
  const cases = unusedCases()
  // A path an active option lists is refused as moved, though an unused option sits at it.
  const moved = new Map(movedCases().map((c) => [c.at, c]))
  const taken = ENTRIES.filter((e) => null != e.unused && moved.has(e.path)).map((e) => moved.get(e.path)!)
  if (0 === cases.length && 0 === taken.length) {
    return t.skip('this SDK reads every credential its table holds')
  }
  check([...cases, ...taken])
  console.log('unused: refused ' + cases.length + ' key(s), ' + taken.length + ' an active option took over')
})


// Given several keys it refuses, the constructor names the deepest, and of
// keys as deep, the first in the option table, whatever order they are given in.
test('construction: refuses the deepest key first', () => {
  const first: Record<string, number> = {}
  for (const entry of ENTRIES) {
    for (const at of [...(entry.active ? entry.was : []), ...(null != entry.retired ? [entry.path] : [])]) {
      first[at] = first[at] ?? entry.slot
    }
  }
  const cases = [...movedCases(), ...retiredCases()].sort((a, b) => first[a.at] - first[b.at])
  const depth = (c: Case) => c.at.split('.').length
  const apart = (a: Case, b: Case) => a.at.split('.')[0] !== b.at.split('.')[0]
  const pair = (deeper: boolean): [Case, Case] => {
    for (const a of cases) {
      const b = cases.find((c) => first[c.at] > first[a.at] && apart(a, c) &&
        (deeper ? depth(c) > depth(a) : depth(c) === depth(a)))
      if (null != b) return [a, b]
    }
    throw new Error('no two keys to compare: ' + cases.map((c) => c.at).join(', '))
  }

  const names = (want: Case, options: any) => {
    const [code, message] = refusal(options)
    strictEqual(code, want.code, message)
    ok(message.endsWith(': the ' + want.at + ' option ' + want.text), message)
  }

  // A shallow key early in the table and a deeper one after it: the first in
  // the table alone would name the shallow one.
  const [shallow, deep] = pair(true)
  const [early, late] = pair(false)
  for (const [want, other] of [[deep, shallow], [early, late]]) {
    names(want, { ...want.options, ...other.options })
    names(want, { ...other.options, ...want.options })
  }
  console.log('deepest: ' + deep.at + ' over ' + shallow.at + ', ' + early.at + ' over ' + late.at)
})


test('construction: test.active puts the client in test mode', () => {
  const testmode = placed(OPTION['test.active'].path, true)
  const out = made(testmode)
  strictEqual(walk(out, OPTION['test.active'].path), true)
  strictEqual(walk(out, pathOf('feature.test.active')), true, JSON.stringify(walk(out, OPTION.feature.path)))
  const client = new ProjectNameSDK(testmode)
  strictEqual(walk(client.options(), pathOf('feature.test.active')), true)
})


// A caller's list replaces the default whole, never merged with it by index,
// whether the option's own default or a config's list sits beneath it.
test('construction: a list replaces its default whole', () => {
  const lists = ENTRIES.filter((e) => e.active && Array.isArray(e.default) && 1 < e.default.length)
  ok(0 < lists.length, "this SDK's table has no list of two or more defaults")
  const listed = JSON.parse(JSON.stringify(CONFIG.options))
  for (const entry of lists) place(listed, entry.path, [...entry.default].reverse())
  for (const entry of lists) {
    for (const cfg of [CONFIG, { ...CONFIG, options: listed }]) {
      const beneath = walk(cfg.options, entry.path) ?? entry.default
      const given = placed(pathOf('auth.active'), false)
      place(given, entry.path, [entry.default[0]])
      deepStrictEqual(walk(made(given, cfg), entry.path), [entry.default[0]], entry.path)
      deepStrictEqual(walk(made(placed(pathOf('auth.active'), false), cfg), entry.path), beneath, entry.path)
    }
  }
  console.log('lists: ' + lists.map((e) => e.path).join(', ') + ' replaced whole')
})


// A feature that starts has the settings the model gives it, whether its switch
// alone is given or the model starts it, and wherever this SDK sets the switch.
test('construction: a feature that starts has the model\'s settings', () => {
  const features = (config as any).feature ?? {}
  const names = Object.keys(features)
  let held = 0
  for (const on of [undefined, ...names]) {
    const given = asGiven({ base: BASE, auth: OFF })
    if (null != on) { place(given, pathOf('feature.' + on + '.active'), true) }
    const options = filled(given)
    const out = made(options, config)
    for (const name of names.filter((n) => true === walk(out, pathOf('feature.' + n + '.active')))) {
      for (const [key, value] of Object.entries(features[name].options ?? {})) {
        const path = pathOf('feature') + '.' + name + '.' + key
        if ('active' !== key && undefined === walk(options, path)) {
          deepStrictEqual(walk(out, path), value, path)
          held++
        }
      }
    }
  }
  console.log('features: a client held ' + held + ' setting(s) of the model')
})


// Each map an option with a default sits in: an empty one is filled, and a
// value of another kind is refused, never replaced by the defaults. So is one
// in place of the feature map that test mode switches the mock on in.
test('construction: refuses a value given where an option takes a map', () => {
  const typed = ENTRIES.filter((e) => e.active && undefined !== e.default)
  const maps = [...new Set(typed.flatMap((e) => e.path.split('.').slice(0, -1)
    .map((_key, i, keys) => keys.slice(0, i + 1).join('.'))))].sort()
  ok(0 < maps.length, "this SDK's table has no option with a default inside a map")

  for (const path of maps) {
    const given = placed(path, {})
    place(given, pathOf('auth.active'), false)
    const out = made(given)
    for (const entry of typed.filter((e) => e.path.startsWith(path + '.'))) {
      deepStrictEqual(walk(out, entry.path), entry.default, entry.path)
    }
  }

  const testmode = (opts: any) => {
    place(opts, OPTION['test.active'].path, true)
    return opts
  }
  const cases = [
    ...maps.flatMap((path) => [123, 'x'].map((value) => placed(path, value))),
    ...[OPTION.feature.path, pathOf('feature.test')].map((path) => testmode(placed(path, 5))),
  ]
  for (const opts of cases) {
    throws(() => made(opts), (err: any) => {
      strictEqual(err.code, 'options_invalid', JSON.stringify(opts) + ': ' + err.message)
      return true
    })
  }
  console.log('construction: refused ' + cases.length + ' value(s) given where a map is expected')
})


// A caller's `__proto__` key is a key of its map, whether a default lies
// beneath it or not, and writes onto no prototype.
test('construction: a __proto__ key writes onto no prototype', () => {
  const owned = () => JSON.parse('{"__proto__":{"polluted":"yes"}}')
  const config = { ...CONFIG, options: JSON.parse(JSON.stringify(CONFIG.options)) }
  place(config.options, pathOf('headers'), { 'x-probe': 'on' })
  const given: any = owned()
  place(given, pathOf('headers'), owned())
  place(given, pathOf('auth.active'), false)
  let code: any
  try {
    made(given, config)
  } catch (err: any) {
    code = err.code
  }
  const polluted = Object.prototype.hasOwnProperty.call(Object.prototype, 'polluted')
  delete (Object.prototype as any).polluted
  strictEqual(polluted, false, 'a __proto__ key wrote onto Object.prototype')
  ok(null == code || 'options_invalid' === code, 'refused as ' + code)
})

// What one request of a client of these options carried.
async function sentWith(options: any): Promise<string> {
  const seen: any[] = []
  const fetch = async (url: any, init: any) => {
    seen.push({ url: String(url), headers: lowered(init?.headers) })
    return answered(200)
  }
  const client = new ProjectNameSDK(atPath({ ...options, base: BASE, system: { fetch } }))
  const res: any = await client.direct({ path: '/probe', method: 'GET' })
  ok(res.ok, 'the request failed: ' + res.err?.message)
  return JSON.stringify(seen[0])
}

// Each scheme a set sends alone, placing a credential, reads it from the
// options its kind binds, wherever this SDK sets them; auth off sends none.
test('construction: a credential goes through its scheme', async (t) => {
  const placing = SETS.filter((s) => 1 === s.scheme.length).map((s) => s.scheme[0])
    .filter((s) => ['apikey', 'bearer', 'basic'].includes(s.kind))
  if (0 === placing.length) {
    return t.skip('this SDK declares no scheme placing a credential that a set sends alone')
  }
  for (const scheme of placing) {
    const keys = credential('ZZKEY01', 'ZZPASS01', scheme)
    ok(0 < Object.keys(keys).length, JSON.stringify(scheme))
    const wire = await sentWith('' === (scheme.name ?? '') ? keys : { ...keys, auth: { scheme: scheme.name } })
    const pair = Buffer.from('ZZKEY01:ZZPASS01').toString('base64')
    ok(wire.includes('basic' === scheme.kind ? pair : 'ZZKEY01'), wire)
    const off = await sentWith({ ...keys, auth: OFF })
    ok(!off.includes('ZZKEY01') && !off.includes('ZZPASS01'), off)
    console.log('credential: ' + scheme.kind + ' through ' + slotIds(scheme).join(', ') + ', none with auth off')
  }
})


// The options a client of this SDK's own config makes, where the generator
// sets each. A base of its own leaves the set to the caller and the values.
function chose(options: any): any {
  return atHome(made(atPath({ base: BASE, ...options }), config))
}

function refusedBy(options: any, code: string, ...words: string[]): void {
  throws(() => chose(options), (err: any) => {
    strictEqual(err.code, code, err.message)
    for (const word of words) {
      ok(err.message.includes(word), word + ': ' + err.message)
    }
    return true
  })
}

// A value for each option a set's schemes read, and the signer on where the
// set signs and this SDK carries it.
function keysOf(set: any): any {
  const keys = holding(setIds(set).map(idPath), 'v1')
  if (set.scheme.some((s: any) => 'hmac' === s.kind) && null != (config as any).feature?.hmac) {
    place(keys, pathOf('feature.hmac.active'), true)
  }
  return keys
}

// The options with the secrets and station features off, where this SDK carries
// them: a model that switches one on exempts every client from the refusal.
function quietly(options: any): any {
  for (const name of ['secrets', 'station']) {
    if (null != (config as any).feature?.[name]) place(options, pathOf('feature.' + name + '.active'), false)
  }
  return options
}

// Whether a client of a set can be built outside test mode.
function buildable(set: any): boolean {
  return !set.scheme.some((s: any) => 'hmac' === s.kind) || null != (config as any).feature?.hmac ||
    0 === set.credential.length
}

type Sent = { client: any, wire: any, said: string }

// A request the server refuses as unauthorized, for a client of these options:
// what it sent, and the message. Its operation declares the scheme's name as an
// argument, which the match gives or not.
async function answer401(options: any, scheme?: any, match: any = {}, held?: any): Promise<Sent> {
  let wire: any
  const fetch = async (url: any, init: any) => {
    wire = { url: String(url), headers: lowered(init?.headers) }
    return answered(401, 'Unauthorized')
  }
  const client: any = new ProjectNameSDK(atPath({ base: BASE, system: { fetch }, ...options }))
  const utility = client.utility()
  const args: any = { params: [] }
  if (null != scheme) {
    args[whereOf(scheme)] = [{ name: nameOf(scheme), orig: nameOf(scheme), kind: whereOf(scheme) }]
  }
  const point = { parts: [], args, params: [], alias: {}, transform: {} }
  const through = null == held ? {} : { match: held, ctrl: { transfer: { slot: '', direction: 'write' } } }
  const ctx = utility.makeContext({ opname: 'list', point, reqmatch: match, ...through }, client._rootctx)
  for (const step of [utility.makeSpec, utility.makeRequest, utility.makeResponse]) {
    const out = await step(ctx)
    if (out instanceof Error) throw out
  }
  strictEqual(ctx.result?.err?.code, 'request_status', String(ctx.result?.err?.message))
  strictEqual(ctx.result?.status, 401)
  return { client, wire, said: String(ctx.result.err.message) }
}


// A set is named by its schemes' declared names joined by +, in any order; a
// set of one scheme by that name, or by a kind no other scheme has. A name no
// set sends alone, an unknown name and a shared kind are refused, listing the sets.
test('construction: auth.scheme names a set', (t) => {
  const named = SETS.filter((s) => '' !== s.name && buildable(s))
  if (0 === named.length) {
    return t.skip('this SDK declares no named set')
  }
  const schemes = [...new Map(SETS.flatMap((s) => s.scheme).map((s: any) => [s.name, s])).values()]
  const kinds = schemes.map((s: any) => s.kind)
  let bykind = 0
  for (const set of named) {
    const names = set.scheme.map((s: any) => s.name)
    for (const name of [set.name, [...names].reverse().join('+')]) {
      strictEqual(chose({ ...keysOf(set), auth: { scheme: name } }).auth?.scheme, set.name, name)
    }
    const kind = set.scheme[0].kind
    if (1 === names.length && 1 === kinds.filter((k) => kind === k).length &&
      !schemes.some((s: any) => kind === s.name)) {
      strictEqual(chose({ ...keysOf(set), auth: { scheme: kind } }).auth?.scheme, set.name, kind)
      bykind++
    }
  }
  refusedBy({ auth: { scheme: 'zznoset' } }, 'scheme_unknown', "'zznoset'",
    SETS.map((s) => s.name).join(', '))
  const alone = new Set(SETS.filter((s) => 1 === s.scheme.length).map((s) => s.scheme[0].name))
  const inner = schemes.find((s: any) => !alone.has(s.name))
  if (null != inner) {
    refusedBy({ auth: { scheme: inner.name } }, 'scheme_unknown', "'" + inner.name + "'",
      SETS.find((s) => s.scheme.some((x: any) => inner.name === x.name)).name)
  }
  const shared = kinds.find((k) => 1 < kinds.filter((x) => k === x).length &&
    !schemes.some((s: any) => k === s.name))
  if (null != shared) {
    refusedBy({ auth: { scheme: shared } }, 'scheme_ambiguous', "'" + shared + "'")
  }
  console.log('sets: named ' + named.length + ' set(s), ' + bykind + ' by kind, refused ' +
    (1 + (null == inner ? 0 : 1) + (null == shared ? 0 : 1)) + ' name(s)')
})


// With none named, the server in use names the set; else the first set whose
// every option has a value; else the first, sent with what it has.
test('construction: with no set named, the first whose every option has a value', (t) => {
  const usable = SETS.filter(buildable)
  if (SETS.length < 2 || usable.length < 2) {
    return t.skip('this SDK declares one set')
  }
  let met = 0
  for (const set of usable) {
    const given = setIds(set)
    const expected = SETS.find((s) => setIds(s).every((id) => given.includes(id)))
    strictEqual(chose(keysOf(set)).auth?.scheme, expected.name, set.name)
    if (expected === set) met++
  }
  strictEqual(chose({ test: { active: true } }).auth?.scheme, FIRST.name)
  let byserver = 0
  for (const server of ((config as any).servers ?? []).filter((s: any) => null != s.set)) {
    const set = SETS.find((s) => server.set === s.name)
    if (null == set || !buildable(set)) continue
    strictEqual(chose({ ...keysOf(set), server: { name: server.name } }).auth?.scheme, set.name)
    byserver++
  }
  console.log('sets: chose ' + met + ' of ' + usable.length + ' set(s) by their values, ' +
    byserver + ' by the server')
})


// Where the project requires its credential, a client no set of which it can
// send is refused, naming every set that needs one, sets by or and options by
// and; a set the caller names is refused without its own options, by path.
test('construction: refuses a client that can send no set, naming each', (t) => {
  const required = SETS.filter((s) => 0 < s.credential.length)
  if (0 === required.length || 0 === FIRST.credential.length) {
    return t.skip("this SDK's project requires no credential of its first set")
  }
  const words = 1 < required.length ?
    'set ' + required.map((s) => s.credential.map((id: string) => '`' + idPath(id) + '`').join(' and '))
      .join(', or ') :
    'set the ' + FIRST.credential.map(idPath).join(' and ') + ' option'
  refusedBy(quietly({}), 'auth_required', words, 'set ' + pathOf('auth.active') + ' to false')
  let named = 0
  for (const set of required.filter((s) => '' !== s.name && buildable(s))) {
    refusedBy({ ...quietly({}), auth: { scheme: set.name } }, 'auth_required',
      'set the ' + set.credential.map(idPath).join(' and ') + ' option')
    chose({ ...quietly(keysOf(set)), auth: { scheme: set.name } })
    named++
  }
  console.log('sets: refused naming ' + required.length + ' set(s), and ' + named + ' named set(s) ' +
    'without their own options')
})


// auth.name and auth.prefix place the credential of a set of one scheme; a
// set of several places each where the API declares it, and refuses either.
test('construction: a set of several schemes takes no auth.name or auth.prefix', (t) => {
  const several = SETS.filter((s) => 1 < s.scheme.length && buildable(s))
  if (0 === several.length) {
    return t.skip('every set of this SDK holds one scheme')
  }
  for (const set of several) {
    for (const key of ['name', 'prefix']) {
      refusedBy({ ...keysOf(set), auth: { scheme: set.name, [key]: 'zz' } }, 'set_placement',
        "'" + set.name + "'", pathOf('auth.' + key))
    }
  }
  console.log('sets: refused auth.name and auth.prefix for ' + several.length + ' set(s) of several schemes')
})


// What one request carries under a scheme, where that scheme places it.
function carried(wire: any, scheme: any): string | undefined {
  const where = whereOf(scheme)
  const name = nameOf(scheme)
  const found: string[] = []
  if ('query' === where) {
    const url = String(wire?.url ?? '')
    const at = url.indexOf('?')
    for (const pair of at < 0 ? [] : url.slice(at + 1).split('&')) {
      const [key, ...val] = pair.split('=')
      if (name === decodeURIComponent(key)) found.push(decodeURIComponent(val.join('=')))
    }
  }
  else if ('cookie' === where) {
    for (const piece of String(wire?.headers?.cookie ?? '').split(';')) {
      const [key, ...val] = piece.trim().split('=')
      if (name === key) found.push(val.join('='))
    }
  }
  else if (undefined !== wire?.headers?.[name.toLowerCase()]) {
    found.push(wire.headers[name.toLowerCase()])
  }
  return 0 === found.length ? undefined : found.join(', ')
}

function formed(scheme: any, value: string): string {
  const prefix = 'header' === (scheme.auth?.in ?? 'header') && 'string' === typeof scheme.auth?.prefix ?
    scheme.auth.prefix : ''
  return '' === prefix ? value : prefix + ' ' + value
}

// Whether both schemes send under one name in one place.
function alike(one: any, two: any): boolean {
  const fold = (scheme: any) => 'header' === whereOf(scheme) ? nameOf(scheme).toLowerCase() : nameOf(scheme)
  return whereOf(one) === whereOf(two) && fold(one) === fold(two)
}

// The schemes of a set whose credential goes out: of those alike, the last.
function sending(set: any): any[] {
  return set.scheme.filter((x: any, i: number) =>
    !set.scheme.slice(1 + i).some((y: any) => alike(x, y)))
}

// The schemes of a set that no other scheme of it is alike to.
function unshared(set: any): any[] {
  return set.scheme.filter((x: any) => !set.scheme.some((y: any) => x !== y && alike(x, y)))
}

// With no feature placing it, each scheme of a set of several sends its own
// options where the API declares it, whether the set is named or chosen by
// its values. Of schemes that share a place the last one's credential is there.
test('construction: a set of several schemes places each credential where its scheme declares it', async (t) => {
  const several = SETS.filter((s) => 1 < s.scheme.length &&
    s.scheme.every((x: any) => ['apikey', 'bearer', 'basic'].includes(x.kind)))
  if (0 === several.length) {
    return t.skip('this SDK declares no set of several schemes that each place a credential')
  }
  let count = 0
  for (const set of several) {
    const own = set.scheme.map((_: any, i: number) => ['ZZSET' + i + 'A', 'ZZSET' + i + 'B'])
    const keys = Object.assign({}, ...set.scheme.map((scheme: any, i: number) =>
      credential(own[i][0], 'basic' === scheme.kind ? own[i][1] : undefined, scheme)))
    const ways = [{ ...keys, auth: { scheme: set.name } }]
    if (set.name === chose(keys).auth?.scheme) ways.push(keys)
    for (const options of ways) {
      const wire = JSON.parse(await sentWith(quietly(options)))
      for (const scheme of sending(set)) {
        const [value, second] = own[set.scheme.indexOf(scheme)]
        strictEqual(carried(wire, scheme), formed(scheme, 'basic' === scheme.kind ?
          Buffer.from(value + ':' + second).toString('base64') : value),
          set.name + ': ' + scheme.name + ': ' + JSON.stringify(wire))
        count++
      }
    }
  }
  console.log('sets: placed ' + count + ' credential(s) of ' + several.length +
    ' set(s) of several schemes, each where its scheme declares it')
})


// What one direct call of a client of these options sent.
async function directly(options: any, args: any = {}): Promise<{ client: any, wire: any }> {
  const seen: any[] = []
  const fetch = async (url: any, init: any) => {
    seen.push({ url: String(url), headers: lowered(init?.headers) })
    return answered(200)
  }
  const client = new ProjectNameSDK(atPath({ ...options, base: BASE, system: { fetch } }))
  const res: any = await client.direct({ path: '/probe', method: 'GET', ...args })
  ok(res.ok, 'the request failed: ' + res.err?.message)
  strictEqual(seen.length, 1, 'one request')
  return { client, wire: seen[0] }
}

// The schemes of a set that place a credential, where a signer signs.
function placers(set: any): any[] {
  return (set?.scheme ?? []).filter((scheme: any) => 'hmac' !== scheme.kind)
}

// A value that went out as a credential is one the cleaned copies mask.
function registered(client: any, value: string): boolean {
  return !JSON.stringify(client.utility().clean(client._rootctx, { probe: value })).includes(value)
}


// auth.name moves the credential of a set of one scheme. What the caller sets
// under either name goes out where the client places none, and is a value to
// clean; both names give way to a credential the client places.
test('construction: what a caller sets under a renamed credential', async (t) => {
  const [declared] = 1 === FIRST?.scheme.length ? placers(FIRST) : []
  if (null == declared || KEYED) {
    return t.skip('the first set of this SDK places no one credential a client could rename')
  }
  const why = resolved()
  if (null != why) {
    return t.skip(why)
  }
  const renamed = 'X-App-Id'
  const auth = { name: renamed }
  const without = [{ auth: { ...auth, active: false } }, ...(0 === FIRST_REQUIRED.length ? [{ auth }] : [])]
  const where = whereOf(declared)
  const keys = 0 < FIRST_NEEDS.length ? holding(FIRST_NEEDS, 'KEYED01') : credential('KEYED01')
  let sent = 0
  let replaced = 0
  for (const scheme of [declared, schemeAt(where, renamed)]) {
    for (const way of ways(scheme, 'RENAMED01')) {
      for (const options of without) {
        const { client, wire } = await answer401({ ...way, ...options }, scheme)
        strictEqual(carried(wire, scheme), 'RENAMED01', JSON.stringify(wire))
        ok(registered(client, 'RENAMED01'), JSON.stringify(way) + ' went out unregistered')
        sent++
      }
      const { wire } = await answer401({ ...way, auth, ...keys }, scheme)
      ok(!JSON.stringify(wire).includes('RENAMED01'), 'went out beside the credential: ' + JSON.stringify(wire))
      ok(/^[^,]+$/.test(carried(wire, schemeAt(where, renamed)) ?? ''), JSON.stringify(wire))
      replaced++
    }
  }
  console.log('renamed: the caller\'s ' + where + ' went out ' + sent + ' time(s) and gave way ' + replaced +
    ' time(s)')
})


// A client's header replaces the default of the same name, so one goes out.
test('construction: a client\'s header replaces a default whatever its case', async (t) => {
  const names = Object.keys(walk(CONFIGURED, 'headers') ?? {})
  if (0 === names.length) {
    return t.skip('this SDK sends no header by default')
  }
  for (const own of names.flatMap(spellings)) {
    const { wire } = await directly({ auth: OFF, headers: { [own]: 'CLIENT01' } })
    strictEqual(wire.headers[own.toLowerCase()], 'CLIENT01', JSON.stringify(wire))
  }
})


// What a call passes under a name, itself or as its operation's argument, goes
// out in place of the client's and of the credential, and the call is not
// changed. A query argument gives way to the credential, and is then no secret.
test('construction: what a call passes replaces the client\'s, whatever a header\'s case', async () => {
  const [declared] = placers(FIRST)
  const keys = 0 < FIRST_NEEDS.length ? holding(FIRST_NEEDS, 'KEYED01') : credential('KEYED01')
  const cases: [any, any][] = [[schemeAt('header', 'x-probe-a'), { auth: OFF }]]
  if (null != declared) {
    cases.push([declared, { auth: OFF }])
  }
  if (null != declared && 1 === FIRST?.scheme.length) {
    cases.push([declared, keys])
  }
  let sent = 0
  for (const [scheme, options] of cases) {
    const name = nameOf(scheme)
    const calls = 'query' === whereOf(scheme) ?
      [{ query: { [name]: 'CALL01' } }, { path: '/probe?' + name + '=CALL01' }] :
      ways(scheme, 'CALL01').reverse()
    const clients = ways(scheme, 'CLIENT01')
    for (const [i, call] of calls.entries()) {
      const given = { ...options, ...clients[i % clients.length] }
      const passed = JSON.stringify(call)
      const { client, wire } = await directly(given, call)
      strictEqual(carried(wire, scheme), 'CALL01', passed + ': ' + JSON.stringify(wire))
      strictEqual(JSON.stringify(call), passed, 'the call was changed')
      ok(declared !== scheme || registered(client, 'CALL01'), passed + ' went out unregistered')
      const argued = await answer401(given, scheme, { [name]: 'CALL01' })
      const yields = 'query' === whereOf(scheme) && keys === options
      strictEqual(carried(argued.wire, scheme), yields ? 'KEYED01' : 'CALL01', JSON.stringify(argued.wire))
      ok(!yields || !registered(argued.client, 'CALL01'), 'what gave way was registered')
      // Through a binary handle, what the entity's match holds is the call's own.
      const filed = await answer401(given, scheme, {}, { [name]: 'HELD01' })
      strictEqual(carried(filed.wire, scheme), yields ? 'KEYED01' : 'HELD01', JSON.stringify(filed.wire))
      sent += yields ? 1 : 2
    }
  }
  console.log('call: what a call passed went out ' + sent + ' time(s)')
})


// In a set of several, what the caller sets stands in for the one scheme it
// names and goes out beside the credentials of the others. Under the first set's
// name it gives way to another set, and goes out where that one sends nothing.
test('construction: what a caller sets beside a set', async (t) => {
  const raw = (set: any) => 0 === set.credential.length &&
    set.scheme.every((x: any) => ['apikey', 'bearer', 'basic'].includes(x.kind))
  const several = SETS.filter((s) => 1 < s.scheme.length && raw(s) && 0 < unshared(s).length)
  const first = placers(FIRST)
  const others = SETS.slice(1).filter((s) => raw(s) && 0 < first.length &&
    !s.scheme.some((x: any) => first.some((y) => alike(x, y))))
  if (0 === several.length && 0 === others.length) {
    return t.skip('no set of this SDK leaves a name for the caller to set')
  }
  const why = resolved()
  if (null != why) {
    return t.skip(why)
  }
  const send = (set: any, way: any, keys: any, scheme: any) =>
    answer401({ ...keys, auth: { scheme: set.name }, ...way }, scheme)

  let beside = 0
  for (const set of several) {
    for (const scheme of unshared(set)) {
      const rest = set.scheme.filter((x: any) => scheme !== x)
      const keys = Object.assign({}, ...rest.map((x: any) => credential('SETKEY01', undefined, x)))
      for (const way of ways(scheme, 'CALLER01')) {
        const { wire, said } = await send(set, way, keys, scheme)
        strictEqual(carried(wire, scheme), 'CALLER01', set.name + ': ' + JSON.stringify(wire))
        for (const other of rest) {
          ok(/^[^,]+$/.test(carried(wire, other) ?? ''), set.name + ': ' + JSON.stringify(wire))
        }
        strictEqual(said, 'request: 401: Unauthorized', set.name + ': ' + scheme.name)
        beside++
      }
    }
  }
  let dropped = 0
  let kept = 0
  for (const set of others) {
    for (const scheme of first) {
      for (const way of ways(scheme, 'CALLER01')) {
        const { wire } = await send(set, way, keysOf(set), scheme)
        strictEqual(carried(wire, scheme), undefined, set.name + ': ' + JSON.stringify(wire))
        dropped++
        const alone = await send(set, way, {}, scheme)
        strictEqual(carried(alone.wire, scheme), 'CALLER01', set.name + ': ' + JSON.stringify(alone.wire))
        kept++
      }
    }
  }
  console.log('sets: the caller\'s credential went out beside ' + beside + ' credential(s), gave way to ' +
    dropped + ' other set(s), and went out for ' + kept + ' that sent none')
})


// A set whose scheme needs a feature that is off, the signer or the secrets
// feature that refreshes a token the caller does not hold, constructs where the
// project does not require its credential, and an unauthorized answer names it.
// What the caller sets under the scheme's name goes out in its place.
test('construction: a 401 names the feature a set needs that is off', async (t) => {
  const needing = SETS.filter((s) => s.scheme.some((x: any) => null != x.feature) && '' !== s.name)
  if (0 === needing.length) {
    return t.skip('no set of this SDK needs a feature')
  }
  let named = 0
  let refused = 0
  let stood = 0
  for (const set of needing) {
    const signs = set.scheme.some((x: any) => 'hmac' === x.kind)
    const keys = signs ? holding(setIds(set).map(idPath), 'v1') : {}
    const off: any = {}
    for (const scheme of set.scheme.filter((x: any) => null != (config as any).feature?.[x.feature])) {
      place(off, pathOf('feature.' + scheme.feature + '.active'), false)
    }
    const options = { ...keys, ...off, auth: { scheme: set.name } }
    if (0 < set.credential.length) {
      refusedBy(options, signs ? 'hmac_inactive' : 'auth_required')
      refused++
      continue
    }
    const { said } = await answer401(options)
    for (const scheme of set.scheme.filter((x: any) => null != x.feature)) {
      ok(said.includes('the ' + scheme.feature + ' feature is not active'), said)
    }
    named++
    const signed = set.scheme[0].hmac?.header
    const scheme = signs ? schemeAt('header', signed) : set.scheme[0]
    for (const way of 1 < set.scheme.length || (signs && null == signed) ? [] : ways(scheme, 'CALLER01')) {
      const stand = await answer401({ ...options, ...way }, scheme)
      strictEqual(stand.said, 'request: 401: Unauthorized', JSON.stringify(way))
      strictEqual(carried(stand.wire, scheme), 'CALLER01', JSON.stringify(stand.wire))
      stood++
    }
  }
  console.log('features: ' + named + ' set(s) constructed with a feature off and a 401 named it, ' +
    refused + " refused, the caller's credential sent for one on " + stood + ' request(s)')
})
