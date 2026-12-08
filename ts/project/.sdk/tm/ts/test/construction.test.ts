// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import { test } from 'node:test'
import { ok, strictEqual, throws } from 'node:assert'

import { ProjectNameSDK, config } from '..'


// A base of its own, so the client takes the first scheme, not a server's.
const BASE = 'https://keyless.example.test'


test('construction: keyless', async (t) => {
  const cfg: any = config
  const scheme = (cfg.schemes ?? [])[0]
  const credential: string[] = scheme?.credential ?? cfg.credential ?? []
  const auth = scheme?.auth ?? cfg.options?.auth ?? {}
  if ('hmac' === scheme?.kind) {
    return t.skip('keyless: skipped, the first scheme signs, which the hmac feature does')
  }
  if (['apikey', 'secret'].some((name) => 'string' === typeof cfg.options?.[name] && '' !== cfg.options[name])) {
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

  if (0 < credential.length) {
    throws(() => new ProjectNameSDK(options), (err: any) => {
      strictEqual(err.code, 'auth_required', err.message)
      for (const name of credential) {
        ok(err.message.includes(name), name + ': ' + err.message)
      }
      ok(err.message.includes('auth: null'), err.message)
      return true
    })
    strictEqual(sent.length, 0)
    console.log('keyless: refused without ' + credential.join(', '))
    return
  }

  const res: any = await new ProjectNameSDK(options).direct({ path: '/keyless', method: 'GET' })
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
