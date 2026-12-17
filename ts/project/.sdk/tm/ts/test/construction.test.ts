// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import { test } from 'node:test'
import { ok, strictEqual, throws } from 'node:assert'

import { ProjectNameSDK, config } from '..'
import { atHome, atPath, credential, pathOf, place } from './utility/index'


// A base of its own, so the client takes the first scheme, not a server's.
const BASE = 'https://keyless.example.test'

// The config's options where the generator sets them.
const CONFIGURED: any = atHome((config as any).options) ?? {}

// Whether the config itself sets a credential the first scheme reads.
const KEYED = Object.keys(credential('')).some((id) => {
  const val = id.split('.').reduce((node: any, key: string) => node?.[key], CONFIGURED)
  return 'string' === typeof val && '' !== val
})

// Options holding a value at each of these paths.
function holding(paths: string[], value: string): any {
  const opts: any = {}
  for (const path of paths) { place(opts, path, value) }
  return opts
}


test('construction: keyless', async (t) => {
  const cfg: any = config
  const scheme = (cfg.schemes ?? [])[0]
  const required: string[] = scheme?.credential ?? cfg.credential ?? []
  const auth = scheme?.auth ?? CONFIGURED.auth ?? {}
  if ('hmac' === scheme?.kind) {
    return t.skip('keyless: skipped, the first scheme signs, which the hmac feature does')
  }
  if (KEYED) {
    return t.skip("keyless: skipped, this SDK's config sets a credential")
  }

  const sent: { url: string, headers: Record<string, string> }[] = []
  const fetch = async (url: any, init: any) => {
    const headers: Record<string, string> = {}
    for (const [name, value] of Object.entries(init?.headers ?? {})) {
      headers[name.toLowerCase()] = String(value)
    }
    sent.push({ url: String(url), headers })
    return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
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
  const name = String(auth.name ?? '').toLowerCase()
  const where = auth.in ?? 'header'
  for (const header of ['authorization', 'cookie', 'header' === where ? name : '']) {
    strictEqual(sent[0].headers[header], undefined, header + ' was sent: ' + seen)
  }
  ok(!Object.values(sent[0].headers).some((v) => /^(basic|bearer)\b/i.test(v)),
    'a credential header was sent: ' + seen)
  if ('query' === where && '' !== name) {
    ok(!new URL(sent[0].url).searchParams.has(auth.name), 'the credential parameter was sent: ' + seen)
  }
  console.log('keyless: sent 1 request, no credential')
})


// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
test('construction: keyless 401', async (t) => {
  const cfg: any = config
  const scheme = (cfg.schemes ?? [])[0]
  const required: string[] = scheme?.credential ?? cfg.credential ?? []
  const needs: string[] = scheme?.needs ?? cfg.needs ?? []
  if ('hmac' === scheme?.kind) {
    return t.skip('keyless: skipped, the first scheme signs, which the hmac feature does')
  }
  if (KEYED) {
    return t.skip("keyless: skipped, this SDK's config sets a credential")
  }

  // What the transport was given last, by lower-cased name.
  let given: Record<string, string> = {}
  const fetch = async (_url: any, init: any) => {
    given = {}
    for (const [name, value] of Object.entries(init?.headers ?? {})) {
      given[name.toLowerCase()] = String(value)
    }
    return new Response('{}',
      { status: 401, statusText: 'Unauthorized', headers: { 'content-type': 'application/json' } })
  }
  const point = { parts: [], args: { params: [] }, params: [], alias: {}, transform: {} }

  const answer = async (options: any): Promise<string> => {
    const client: any = new ProjectNameSDK(atPath({ base: BASE, system: { fetch }, ...options }))
    const utility = client.utility()
    const ctx = utility.makeContext({ opname: 'list', point }, client._rootctx)
    for (const step of [utility.makeSpec, utility.makeRequest, utility.makeResponse]) {
      const out = await step(ctx)
      if (out instanceof Error) throw out
    }
    strictEqual(ctx.result?.err?.code, 'request_status', String(ctx.result?.err?.message))
    strictEqual(ctx.result?.status, 401)
    return String(ctx.result.err.message)
  }

  const bare = 'request: 401: Unauthorized'
  const named = needs.join(' and ')
  const unset = (names: string[]) =>
    ': the ' + names.join(' and ') + (1 < names.length ? ' options are' : ' option is') + ' not set'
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
    strictEqual(await answer({ auth: { active: false } }), bare + ': auth is switched off for this client')
    console.log('keyless: 401 with auth off says so')
  }
  const keyed = await answer(0 < needs.length ? holding(needs, 'k1') : credential('k1'))
  strictEqual(keyed, bare)
  console.log('keyless: 401 with a credential reads ' + keyed)
  if (0 < required.length) {
    return
  }

  // The caller's own header under the scheme's name, its first letter upper
  // case: where it went out, the refusal names no option.
  const auth = scheme?.auth ?? CONFIGURED.auth ?? {}
  // The config omits the name where it is the default.
  const lower = String(auth.name ?? (0 < needs.length ? 'authorization' : '')).toLowerCase()
  if ('header' !== (auth.in ?? 'header') || '' === lower) {
    console.log("keyless: 401 with the caller's own header: none, the scheme places no header")
    return
  }
  const own = lower.charAt(0).toUpperCase() + lower.slice(1)
  let sent = 0
  let read = 0
  let removed = 0
  for (const off of [{}, { auth: { active: false } }]) {
    const said = await answer({ headers: { [own]: 'OWN01' }, ...off })
    if ('OWN01' === given[lower]) {
      sent++
      strictEqual(said, bare, own + ' went out, yet the refusal reads: ' + said)
      read++
    }
    else {
      removed++
      ok(0 === needs.length || said.startsWith(bare + ': '), said)
    }
  }
  console.log("keyless: 401 with the caller's own header: sent " + sent + ', bare ' + read +
    (0 < removed ? ', removed ' + removed : ''))
})
