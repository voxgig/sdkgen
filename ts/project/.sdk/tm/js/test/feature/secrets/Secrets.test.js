// Behavioural tests for the secrets feature (vendored @voxgig/sekreto).
//
// The contract under test: the credential OPTION keeps its exact meaning
// and always wins, because SecretsFeature places it FIRST in the provider
// chain (a provider named `options`) — explicit-beats-lookup falls
// out of sekreto's first-hit rule rather than from special-case logic.
// With the feature inactive nothing changes at all. With it active and the
// option unset, the chain (env, dotenv, a custom provider, a vault)
// supplies the credential instead.
//
// This file lives in the `feature/` container on purpose: `target add`
// trims it, along with the feature source and the vendored library, for a
// project whose model does not select `secrets`.

const { test, describe, beforeEach, after } = require('node:test')
const assert = require('node:assert')
const Http = require('node:http')

const {
  SDK, atHome, atPath, calls, credential, keyed, pathOf, place, schemeOf, setIds, setOf, slotIds,
  UNCALLED, UNKEYED,
} = require('../../utility/index')

const { config } = require('../../..')
const { OPTION } = require('../../../src/Schema')


const ENVPREFIX = 'PROJECTENV_TEST_SECRETS_'


// Read from the config, never from a probe: an SDK whose config declares no
// auth places no credential, and these tests assert on the one it places.
const NOAUTH = null == atHome(config.options)?.auth ?
  "this SDK's config declares no auth, so it places no credential" : false


// Where the API's scheme signs, each client is pinned to one placing a key.
const KEYLESS = undefined === keyed({}) ? UNKEYED : false

function keyedSdk(sdkopts) {
  return new SDK(keyed(atPath(sdkopts)))
}

function keyedTest(sdkopts) {
  return SDK.test({}, keyed(atPath(sdkopts)))
}


// The scheme these clients use, the option it reads its credential from, and
// the variable an env provider finds it in.
const SCHEME = KEYLESS ? undefined : schemeOf(keyed({}))
const CREDID = slotIds(SCHEME)[0] ?? 'apikey'
const CREDVAR = CREDID.split('.').join('_').toUpperCase()
const CREDENV = ENVPREFIX + CREDVAR

// The credential at its option, for the scheme these clients use.
function cred(value, second) {
  return credential(value, second, SCHEME)
}

function credOption(sdk) {
  return pathOf(CREDID).split('.').reduce((at, key) => at?.[key], sdk.options())
}


// Where the credential travels, as the scheme places it, and under the
// DEFAULT client's auth.name, a header's lower-cased. Read from a default
// client because a test's auth switched off leaves no name to read.
const CREDIN = SCHEME?.auth?.in || 'header'

const CREDNAME = (() => {
  const auth = atHome(keyedTest({}).options()).auth
  const name = null == auth ? null : auth.name
  return 'string' !== typeof name || '' === name ? 'authorization' :
    'header' === CREDIN ? name.toLowerCase() : name
})()


// The credential a request carries where the scheme places it. A request
// carrying it more than once reads as every copy, joined, so one still
// holding the refused credential fails.
function placed(url, headers) {
  const found = []
  if ('query' === CREDIN) {
    const at = 'string' === typeof url ? url.indexOf('?') : -1
    for (const pair of at < 0 ? [] : url.slice(at + 1).split('&')) {
      const [key, ...val] = pair.split('=')
      if (CREDNAME === decodeURIComponent(key)) found.push(decodeURIComponent(val.join('=')))
    }
  }
  else if ('cookie' === CREDIN) {
    for (const piece of String(headers?.cookie ?? '').split(';')) {
      const [key, ...val] = piece.trim().split('=')
      if (CREDNAME === key) found.push(val.join('='))
    }
  }
  else if (undefined !== headers?.[CREDNAME]) {
    found.push(headers[CREDNAME])
  }
  return 0 === found.length ? undefined : found.join(', ')
}


function credentialOf(fetchdef) {
  return placed(fetchdef?.url, fetchdef?.headers)
}


// prepare() returns the fetchdef the transport would receive — the closest
// observable point to the wire for header assertions — and it awaits
// secrets resolution itself, because it bypasses the feature hook pipeline.
async function prepared(sdkopts) {
  const sdk = keyedTest(sdkopts)
  const fetchdef = await sdk.prepare({ path: '/' })
  assert.ok(!(fetchdef instanceof Error), String(fetchdef))
  return { sdk, fetchdef }
}


// Options with the feature off, whatever the project's model says.
function inactive(sdkopts) {
  return { ...sdkopts, feature: { secrets: { active: false } } }
}


// The form prepareAuth writes, from the DEFAULT client's auth: under Basic the
// token is the key half of the encoded pair, and a prefix is space-joined.
// The query and the cookie take the key as it is.
const CREDFORM = (() => {
  const auth = 'header' === CREDIN ? atHome(keyedTest({}).options()).auth || {} : {}
  return { prefix: 'string' === typeof auth.prefix ? auth.prefix : '', basic: 'basic' === SCHEME?.kind }
})()


function credentialFor(token, secret) {
  const value = CREDFORM.basic ?
    Buffer.from(token + ':' + (secret || '')).toString('base64') : token
  return '' === CREDFORM.prefix ? value : CREDFORM.prefix + ' ' + value
}


function credentialIs(header, token, secret) {
  assert.equal(header, credentialFor(token, secret),
    'expected the ' + CREDIN + ' ' + CREDNAME + ' to carry ' + token)
}


// A stub standing in for both endpoints the flow touches: the token
// endpoint, and everything else.
//
// `apiStatus` is a SCRIPT — one status per API call, the last repeating —
// so a case can say "401 then 200" without counting calls itself.
function stubfetch(opts) {
  const o = opts || {}
  const tokens = o.tokens || ['ACCESS01', 'ACCESS02', 'ACCESS03']
  const apiStatus = o.apiStatus || [200]

  const calls = []
  let issued = 0
  let apicall = -1

  const fetch = async (url, init) => {
    // The headers as sent: a retry rewrites the request's own map.
    calls.push({ url, init, auth: placed(url, init.headers), headers: { ...init.headers } })

    if (url.endsWith('/' + (o.path || 'auth/token'))) {
      if (true === o.tokenfails) {
        return { status: 401, json: async () => ({ error: 'nope' }), headers: {} }
      }
      if (null != o.tokenok && o.tokenok <= issued) {
        return { status: 500, json: async () => ({}), headers: {} }
      }
      const body = {}
      body[o.response || 'access_token'] = tokens[Math.min(issued, tokens.length - 1)]
      if (null != o.expires) {
        body.expires_in = o.expires
      }
      issued++
      return { status: 200, json: async () => body, headers: {} }
    }

    apicall++
    const status = apiStatus[Math.min(apicall, apiStatus.length - 1)]
    return { status, json: async () => ({ ok: status < 400 }), headers: {} }
  }

  return {
    fetch,
    calls,
    // Only the calls that went to the API, in order.
    api: () => calls.filter((c) => !c.url.endsWith('/' + (o.path || 'auth/token'))),
    token: () => calls.filter((c) => c.url.endsWith('/' + (o.path || 'auth/token'))),
  }
}


// Same rule as credentialIs, reading the credential off a recorded call.
function authIs(call, token, secret) {
  credentialIs(null == call ? undefined : call.auth, token, secret)
}


// An env chain, the shape most of these tests use.
function envchain(extra) {
  return {
    feature: {
      secrets: Object.assign({
        active: true,
        providers: [{ kind: 'env', prefix: ENVPREFIX }],
      }, extra || {}),
    },
  }
}


describe('secrets', { skip: NOAUTH || KEYLESS }, () => {

  beforeEach(() => {
    delete process.env[CREDENV]
  })


  test('inactive: the credential option behaves exactly as before', async () => {
    const { sdk, fetchdef } = await prepared(inactive(cred('OPTKEY01')))
    credentialIs(credentialOf(fetchdef), 'OPTKEY01')

    // No feature, no instance: the accessor is the only way in.
    assert.equal(sdk.secrets(), undefined)
  })


  test('inactive: no credential option means no credential header', async () => {
    const { fetchdef } = await prepared(inactive())
    assert.equal(credentialOf(fetchdef), undefined)
  })


  test('active: the credential option still wins over the chain', async () => {
    process.env[CREDENV] = 'ENVKEY01'
    const { sdk, fetchdef } = await prepared(
      Object.assign(cred('OPTKEY01'), envchain()))

    credentialIs(credentialOf(fetchdef), 'OPTKEY01')

    // The explicit option is a real store, not a special case: a directed
    // read names it like any other.
    assert.equal(await sdk.secrets().getfrom('options', CREDID), 'OPTKEY01')
  })


  test('active: an OMITTED credential defers to the chain', async () => {
    process.env[CREDENV] = 'ENVKEY01'
    const { fetchdef } = await prepared(envchain())
    credentialIs(credentialOf(fetchdef), 'ENVKEY01')
  })


  test('active: a resolved key is placed as prepareAuth places it, the secret kept', async () => {
    process.env[CREDENV] = 'ENVKEY03'
    const { fetchdef } = await prepared(Object.assign(cred(undefined, 'PASS01'), envchain()))
    credentialIs(credentialOf(fetchdef), 'ENVKEY03', 'PASS01')
  })


  test('active: an explicitly EMPTY credential also defers to the chain', async () => {
    process.env[CREDENV] = 'ENVKEY01'
    const { fetchdef } = await prepared(
      Object.assign(cred(''), envchain()))
    credentialIs(credentialOf(fetchdef), 'ENVKEY01')
  })


  test('active: auth switched off suppresses the credential, chain or no chain',
    async () => {
      process.env[CREDENV] = 'ENVKEY01'
      const { sdk, fetchdef } = await prepared(
        Object.assign({ auth: { active: false } }, envchain()))

      // Nothing on the wire, even though the chain would have resolved.
      assert.equal(credentialOf(fetchdef), undefined)

      // The switch survives option validation.
      assert.equal(atHome(sdk.options()).auth.active, false)
    })


  test('active: auth switched off suppresses an EXPLICIT credential too', async () => {
    const { fetchdef } = await prepared(
      Object.assign({ ...cred('OPTKEY01'), auth: { active: false } }, envchain()))
    assert.equal(credentialOf(fetchdef), undefined)
  })


  test('active: custom provider objects are accepted verbatim', async () => {
    const asked = []
    const { fetchdef } = await prepared({
      feature: {
        secrets: {
          active: true,
          providers: [{
            lookup(name) { asked.push(name); return CREDID === name ? 'CUSTOM01' : undefined },
            describe() { return 'custom:test' },
          }],
        },
      },
    })
    credentialIs(credentialOf(fetchdef), 'CUSTOM01')
    assert.deepEqual(asked, slotIds(SCHEME))
  })


  test('active: a miss everywhere leaves the header off', async () => {
    const { sdk, fetchdef } = await prepared(envchain())
    assert.equal(credentialOf(fetchdef), undefined)
    assert.ok([undefined, ''].includes(credOption(sdk)), String(credOption(sdk)))
  })


  // sekreto's miss-vs-error invariant: a MISS falls through to the next
  // provider, an ERROR does not. A broken vault must never degrade into an
  // unauthenticated request.
  //
  // On the DIRECT path the error is RETURNED, not thrown: _rawRequest
  // awaits prepare() outside its try, and direct()/graphql() are documented
  // to return a value or an Error and never reject.
  test('active: a provider ERROR is returned by prepare, not thrown',
    async () => {
      const sdk = keyedTest({
        feature: {
          secrets: {
            active: true,
            providers: [{
              lookup(_name) { throw new Error('vault unreachable') },
              describe() { return 'broken:test' },
            }],
          },
        },
      })

      const out = await sdk.prepare({ path: '/' })

      assert.ok(out instanceof Error, 'expected an Error value, got ' + String(out))
      assert.match(String(out.message), /vault unreachable/)
    })


  // THE RAW PATHS, which run NO feature hooks at all. If resolution lived
  // only in the PreSpec hook these would send an unauthenticated request
  // and never notice; they are covered because prepare() resolves.
  //
  // A LIVE client, deliberately NOT SDK.test. Test mode REPLACES
  // `ctx.utility.fetcher` with its own in-memory mock (TestFeature does it
  // at init), so a counter hung off `system.fetch` is never reached: under
  // SDK.test both "no request was sent" AND "the call failed" hold for a
  // healthy SDK carrying no secrets feature at all, and the pair asserts
  // nothing. An assertion that cannot fail pins no rule.
  //
  // So each case proves its own counter FIRST, with the same construction
  // and a WORKING provider: one request must reach `system.fetch` carrying
  // the resolved credential. Only then does a zero from the broken
  // provider mean REFUSED rather than UNWIRED. And the failure is matched
  // on the provider's own message, so an unrelated failure (a missing
  // route, a blocked op) cannot stand in for fail-closed.
  const RAWBASE = 'http://raw.test/api'


  // A transport that records every call it is handed, so "sent" is a fact
  // about the wire rather than about the mock.
  function countingFetch() {
    const stub = { sent: 0, calls: [] }
    stub.fetch = async (url, init) => {
      stub.sent++
      stub.calls.push({
        url,
        init,
        auth: placed(url, (init || {}).headers),
      })
      return { status: 200, json: async () => ({ ok: true }), headers: {} }
    }
    return stub
  }


  // `allow.op` is named explicitly: a project that narrows the default set
  // would otherwise turn these into a false RED (the control leg refused
  // before it reached the transport), and the rule under test lives in
  // prepare(), downstream of the allow gate either way.
  function rawSdk(stub, provider) {
    return keyedSdk({
      base: RAWBASE,
      allow: { op: ['direct', 'graphql'] },
      system: { fetch: stub.fetch },
      feature: { secrets: { active: true, providers: [provider] } },
    })
  }


  const BROKENPROVIDER = {
    lookup(_name) { throw new Error('vault unreachable') },
    describe() { return 'broken:test' },
  }

  const WORKINGPROVIDER = {
    lookup(name) { return CREDID === name ? 'RAWKEY01' : undefined },
    describe() { return 'working:test' },
  }


  // What went out, for a failure message that names the leak rather than
  // just its count.
  function wire(stub) {
    return stub.calls.map((c) => c.url + ' auth=' + JSON.stringify(c.auth)).join(', ')
  }


  test('active: a provider ERROR fails direct() rather than sending', async () => {
    // THE RULE, asserted first so a regression reports the leak itself.
    const stub = countingFetch()
    const res = await rawSdk(stub, BROKENPROVIDER).direct({ path: '/thing' })

    assert.equal(stub.sent, 0,
      'a request must not go out unauthenticated because a provider broke,' +
      ' but one reached the transport: ' + wire(stub))
    assert.ok(res && false === res.ok && res.err instanceof Error,
      'expected the provider Error as err, got: ' + JSON.stringify(res))
    assert.match(String(res.err.message), /vault unreachable/)

    // CONTROL, which makes that zero mean REFUSED rather than UNWIRED: the
    // same construction with a WORKING provider must reach the same
    // transport, once, carrying the credential.
    const control = countingFetch()
    const ok = await rawSdk(control, WORKINGPROVIDER).direct({ path: '/thing' })

    assert.ok(ok && true === ok.ok,
      'the control request failed: ' + JSON.stringify(ok))
    assert.equal(control.sent, 1,
      'the control request never reached system.fetch, so this test cannot' +
      ' observe a request going out at all')
    credentialIs(control.calls[0].auth, 'RAWKEY01')
  })


  test('active: a provider ERROR fails graphql() rather than sending', async () => {
    const stub = countingFetch()
    const res = await rawSdk(stub, BROKENPROVIDER).graphql('{ thing }', {})

    assert.equal(stub.sent, 0,
      'a graphql request must not go out unauthenticated,' +
      ' but one reached the transport: ' + wire(stub))
    assert.ok(res && false === res.ok && res.err instanceof Error,
      'expected the provider Error as err, got: ' + JSON.stringify(res))
    assert.match(String(res.err.message), /vault unreachable/)

    const control = countingFetch()
    const ok = await rawSdk(control, WORKINGPROVIDER).graphql('{ thing }', {})

    assert.ok(ok && true === ok.ok,
      'the control request failed: ' + JSON.stringify(ok))
    assert.equal(control.sent, 1,
      'the control request never reached system.fetch, so this test cannot' +
      ' observe a request going out at all')
    credentialIs(control.calls[0].auth, 'RAWKEY01')
  })


  // A settled promise must not be held forever. Holding a REJECTED one
  // meant a transient vault outage poisoned the client permanently: every
  // later operation kept failing with the original error long after the
  // vault recovered.
  test('active: a provider recovers after a transient failure', async () => {
    let calls = 0
    const sdk = keyedTest({
      feature: {
        secrets: {
          active: true,
          providers: [{
            lookup(name) {
              calls++
              if (1 === calls) throw new Error('vault unreachable')
              return CREDID === name ? 'RECOVERED01' : undefined
            },
            describe() { return 'flaky:test' },
          }],
        },
      },
    })

    const first = await sdk.prepare({ path: '/' })
    assert.ok(first instanceof Error, 'first attempt should surface the outage')

    const second = await sdk.prepare({ path: '/' })
    assert.ok(!(second instanceof Error), 'second attempt should recover, got ' + String(second))
    credentialIs(credentialOf(second), 'RECOVERED01')
  })


  // `cache: false` is documented as "every resolve() asks the chain again".
  // Caching the settled promise made that a lie.
  test('active: cache false asks the chain on every resolve', async () => {
    let calls = 0
    const sdk = keyedTest({
      feature: {
        secrets: {
          active: true,
          cache: false,
          providers: [{
            lookup(name) { return CREDID === name ? 'KEY' + (++calls) : undefined },
            describe() { return 'counting:test' },
          }],
        },
      },
    })

    await sdk.prepare({ path: '/' })
    await sdk.prepare({ path: '/' })

    assert.ok(1 < calls, 'the chain was asked once and cached, despite cache: false')
  })


  // A MISS IS NOT A CACHEABLE ANSWER — sekreto's own rule, which this
  // feature used to override from the layer above.
  //
  // Default caching here, deliberately: `cache: true` is about holding a
  // HIT, and holding the settled promise after a miss meant the chain was
  // never asked again for the life of the client. A secret provisioned
  // after startup (a mounted file, a vault policy granted a minute late)
  // was invisible forever, and the only workaround was giving up hit
  // caching entirely.
  test('active: a MISS is re-asked, so a late secret is picked up',
    async () => {
      let calls = 0
      const sdk = keyedTest({
        feature: {
          secrets: {
            active: true,
            providers: [{
              lookup(name) {
                if (CREDID !== name) return undefined
                calls++
                // Absent on the first ask, present on the second.
                return 1 < calls ? 'LATEKEY' : undefined
              },
              describe() { return 'late:test' },
            }],
          },
        },
      })

      const first = await sdk.prepare({ path: '/' })
      assert.equal(credentialOf(first), undefined,
        'the first resolve missed, so no credential should go out')

      const second = await sdk.prepare({ path: '/' })
      credentialIs(credentialOf(second), 'LATEKEY')

      assert.ok(1 < calls,
        'the chain was asked once and the MISS cached: a secret that ' +
        'appears later can never be picked up')
    })


  // The other half of the same rule: a HIT is still cached by default, so
  // the fix above must not turn every request into a chain walk.
  test('active: a HIT is still cached by default', async () => {
    let calls = 0
    const sdk = keyedTest({
      feature: {
        secrets: {
          active: true,
          providers: [{
            lookup(name) { return CREDID === name ? 'KEY' + (++calls) : undefined },
            describe() { return 'counting:test' },
          }],
        },
      },
    })

    await sdk.prepare({ path: '/' })
    await sdk.prepare({ path: '/' })

    assert.equal(calls, 1,
      'a hit must be cached under the default cache: true')
  })


  test('active: secret name is configurable', async () => {
    process.env[ENVPREFIX + 'API_TOKEN'] = 'TOKKEY01'
    try {
      const { fetchdef } = await prepared(envchain({ name: 'api.token' }))
      credentialIs(credentialOf(fetchdef), 'TOKKEY01')
    }
    finally {
      delete process.env[ENVPREFIX + 'API_TOKEN']
    }
  })


  test('active: sekreto is live for arbitrary secrets and redaction', async () => {
    const { sdk } = await prepared({
      feature: {
        secrets: {
          active: true,
          providers: [{ kind: 'memory', values: { DB_PASSWORD: 'dbpass01' } }],
        },
      },
    })

    const secrets = sdk.secrets()
    assert.equal(await secrets.get('db.password'), 'dbpass01')
    assert.equal(
      secrets.redact('the password is dbpass01, keep it safe'),
      'the password is [redacted], keep it safe')
  })


  // THE PROVIDER VOCABULARY IS NON-EMPTY.
  //
  // js-specific, and the one failure no other port can have. Config.js
  // requires SecretsFeature.js at its top and assigns module.exports at
  // the END of its body, so a top-level `require('../../Config')` in the
  // feature reads FEATURE_PLUGINS as undefined — and so does a kept module
  // handle, because Config REPLACES module.exports rather than adding to
  // it. The SDK would then carry every plugin module its model selected
  // and refuse every one of their kinds at runtime, while every test that
  // only uses built-in kinds stayed green.
  //
  // Conditional on the module being present, because this file ships to
  // projects that select the feature without the `vault` plugin group.
  test('active: a selected plugin kind is in the SDK vocabulary', async () => {
    let present = true
    try {
      require('../../../src/feature/secrets/sekreto/plugins/hashicorp')
    }
    catch (_err) {
      present = false
    }

    if (!present) {
      // No vault group in this project's model: nothing to assert.
      return
    }

    // Construction is where an unknown kind is refused, so the Sekreto
    // being built at all IS the regression check. The memory store comes
    // FIRST and holds every record the set asks for, so sekreto's first-hit
    // rule answers from it and the vault is never contacted — the kind has
    // to be declarable, not reachable.
    const ids = [CREDID, ...slotIds(SCHEME).slice(1)]
    const held = Object.fromEntries(ids
      .map((id, i) => [id.split('.').join('_').toUpperCase(), 'VOCAB0' + (i + 1)]))
    const sdk = keyedTest({
      feature: {
        secrets: {
          active: true,
          providers: [
            { kind: 'memory', values: held },
            { kind: 'hashicorp', addr: 'https://vault.test', token: 'x' },
          ],
        },
      },
    })

    const fetchdef = await sdk.prepare({ path: '/' })
    assert.ok(!(fetchdef instanceof Error), String(fetchdef))
    credentialIs(credentialOf(fetchdef), 'VOCAB01', 1 < ids.length ? 'VOCAB02' : undefined)
  })


  // The bridge that makes the whole design work: resolution is async, the
  // auth header is built synchronously, and entity ops await
  // featureHook('PreSpec') before makeSpec — so that is where the lookup
  // happens and still lands in time.
  //
  // The calls are discovered from the SDK's own config rather than named,
  // because this file is a TEMPLATE: it ships to every project, and no
  // project's entity names are known here.
  test('active: entity ops resolve via the PreSpec hook', { skip: UNCALLED }, async () => {
    process.env[CREDENV] = 'ENVKEY02'

    const sdk = keyedTest(envchain())

    // Before any op, nothing has been resolved.
    assert.ok([undefined, ''].includes(credOption(sdk)), String(credOption(sdk)))

    // An op may fail (no seeded data, no live API) — irrelevant here. What
    // matters is that the awaited PreSpec hook ran and the feature held the
    // credential before the spec was built, which a refused call never reaches.
    for (const call of calls(sdk)) {
      try {
        await call.run()
      }
      catch (_err) { }
      if (null != sdk._secrets.credential()) {
        break
      }
    }

    assert.equal(sdk._secrets.credential(), 'ENVKEY02',
      'the entity op did not resolve the secret through PreSpec')
    assert.ok([undefined, ''].includes(credOption(sdk)), 'the resolved secret was written into the options')
  })

})


// ACCESS-TOKEN EXCHANGE.
//
// The shape these tests pin: what the chain resolves is a REFRESH token,
// which is POSTed to a token endpoint for a short-lived ACCESS token; the
// access token is what the credential header carries; and when the API
// answers 401 the client refreshes it and tries the same request again,
// once.
//
// A LIVE client throughout, with `system.fetch` stubbed. Test mode is
// deliberately excluded here — it refreshes nothing (see SecretsFeature._refreshnow),
// which is the subject of its own test at the end.
describe('secrets exchange', { skip: NOAUTH || KEYLESS }, () => {

  const BASE = 'http://exchange.test/api'
  const REFRESH = 'REFRESH01'


  beforeEach(() => {
    delete process.env[ENVPREFIX + 'REFRESH_TOKEN']
  })


  function exchangeSdk(stub, extra, sdkopts) {
    return keyedSdk({
      ...(sdkopts || {}),
      base: BASE,
      system: { fetch: stub.fetch },
      feature: {
        secrets: Object.assign({
          active: true,
          name: 'refresh_token',
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          exchange: { active: true },
        }, extra || {}),
      },
    })
  }


  test('the refresh token refreshes an access token, and the request carries it', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch()
    const sdk = exchangeSdk(stub)

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.token().length, 1, 'expected exactly one token refresh')
    assert.deepEqual(
      JSON.parse(stub.token()[0].init.body), { refresh_token: REFRESH },
      'the refresh token is sent in the request field')
    assert.equal(stub.token()[0].init.redirect, 'manual',
      'a supplied fetch is asked not to follow the exchange')

    assert.equal(stub.api().length, 1)
    authIs(stub.api()[0], 'ACCESS01')
  })


  test('an explicit refresh option wins over the chain', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = 'FROMCHAIN'

    const stub = stubfetch()
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    const sdk = exchangeSdk(stub, { exchange: { active: true, url: BASE + '/auth/token' } },
      { refresh: 'EXPLICIT01' })

    await sdk.direct({ path: '/thing' })

    assert.deepEqual(
      JSON.parse(stub.token()[0].init.body), { refresh_token: 'EXPLICIT01' })
  })


  test('one refresh serves many requests', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch()
    const sdk = exchangeSdk(stub)

    await sdk.direct({ path: '/one' })
    await sdk.direct({ path: '/two' })
    await sdk.direct({ path: '/three' })

    assert.equal(stub.token().length, 1,
      'a token still working must not be refreshed')
    assert.equal(stub.api().length, 3)
  })


  test('a token past its expires_in is renewed before it is sent, and one in its life is not',
    async () => {
      process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

      const lasting = stubfetch({ expires: 3600 })
      const held = exchangeSdk(lasting)
      await held.direct({ path: '/one' })
      await held.direct({ path: '/two' })
      assert.equal(lasting.token().length, 1, 'a token still in its life was refreshed')

      const stub = stubfetch({ expires: 1 })
      const sdk = exchangeSdk(stub)

      await sdk.direct({ path: '/one' })
      const before = stub.token().length

      await new Promise((resolve) => setTimeout(resolve, 1100))
      await sdk.direct({ path: '/two' })

      const renewed = stub.token().length - before
      assert.ok(0 < renewed, 'an expired token went out instead of a new one')
      for (const call of stub.token()) {
        assert.deepEqual(JSON.parse(call.init.body), { refresh_token: REFRESH })
      }
      assert.equal(stub.api().length, 2, 'the renewal waited for a refusal')
      authIs(stub.api()[1], 'ACCESS0' + stub.token().length)

      console.log('secrets: refresh grant renewed ' + renewed + ' token(s) on expiry')
    })


  test('concurrent first requests share ONE refresh', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch()
    const sdk = exchangeSdk(stub)

    await Promise.all([
      sdk.direct({ path: '/a' }),
      sdk.direct({ path: '/b' }),
      sdk.direct({ path: '/c' }),
    ])

    assert.equal(stub.token().length, 1,
      'four operations at once must not open four token requests')
  })


  test('a 401 refreshes the token and retries the SAME request', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // First API call is refused, the retry succeeds.
    const stub = stubfetch({ apiStatus: [401, 200] })
    const sdk = exchangeSdk(stub)

    const res = await sdk.direct({ path: '/thing' })

    assert.equal(stub.token().length, 2, 'expected a second token refresh')
    assert.equal(stub.api().length, 2, 'expected the request to be retried')

    authIs(stub.api()[0], 'ACCESS01')
    // The retry must carry the NEW token, not the spent one.
    authIs(stub.api()[1], 'ACCESS02')

    assert.equal(res.ok, true, 'the caller sees the successful retry')
  })


  test('a token refreshed on a refusal is placed as prepareAuth places it, the secret kept',
    async () => {
      process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

      const stub = stubfetch({ apiStatus: [401, 200] })
      const sdk = exchangeSdk(stub, {}, cred(undefined, 'PASS01'))

      await sdk.direct({ path: '/thing' })

      assert.equal(stub.api().length, 2, 'expected the request to be retried')
      authIs(stub.api()[0], 'ACCESS01', 'PASS01')
      authIs(stub.api()[1], 'ACCESS02', 'PASS01')
    })


  // Whichever scheme the client chose, the re-placed token is what
  // prepareAuth places with it as the credential.
  test('a token refreshed on a refusal is re-placed as prepareAuth places it for the same options', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const where = (s) => s?.auth?.in || 'header'
    const schemes = config.schemes || []
    const auths = [{}, ...schemes.filter((s) => '' !== s.name && SCHEME !== s &&
      ['apikey', 'bearer', 'basic'].includes(s.kind) && where(s) === where(schemes[0]))
      .map((s) => ({ scheme: s.name }))]
    for (const auth of auths) {
      const chosen = schemes.find((s) => auth.scheme === s.name) ?? SCHEME
      const sdkopts = { ...credential(undefined, 'PASS01', chosen), auth }
      const stub = stubfetch({ apiStatus: [401, 200] })
      await exchangeSdk(stub, {}, sdkopts).direct({ path: '/thing' })

      const { fetchdef } = await prepared({ ...sdkopts, ...credential('ACCESS02', 'PASS01', chosen) })
      assert.equal(stub.api()[1]?.auth, credentialOf(fetchdef),
        'auth ' + JSON.stringify(auth) + ': the re-placed token differs from prepareAuth\'s')
    }
    console.log('secrets: re-placed ' + auths.length + ' refreshed token(s) in the ' + CREDIN +
      ' as prepareAuth places one')
  })


  // A body that is read once goes out again only from a fresh copy; the calls
  // after it carry the renewed token either way.
  test('a refused stream goes out again from a fresh copy, or not at all', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH
    const stream = () => new Blob(['FILE']).stream()

    const sent = async (given) => {
      const stub = stubfetch({ apiStatus: [401, 200] })
      const bodies = []
      const sdk = exchangeSdk({ fetch: async (url, init) => {
        if (!url.endsWith('/auth/token')) {
          bodies.push('body' in init ? await new Response(init.body).text() : undefined)
        }
        return stub.fetch(url, init)
      } })
      const fetchdef = await sdk.prepare({ path: '/thing' })
      const ctx = sdk._utility.makeContext({ opname: 'direct' }, sdk._rootctx)
      const res = await sdk._utility.fetcher(ctx, fetchdef.url, { ...fetchdef, method: 'PUT', ...given })
      return { sdk, stub, bodies, res }
    }

    const whole = await sent({ body: stream(), reopen: stream })
    assert.deepEqual([whole.res.status, whole.bodies, whole.stub.token().length], [200, ['FILE', 'FILE'], 2])
    authIs(whole.stub.api()[1], 'ACCESS02')

    const once = await sent({ body: stream() })
    assert.deepEqual([once.res.code, once.bodies, once.stub.token().length], ['binary_source_spent', ['FILE'], 2])
    assert.ok(once.res.message.includes('(status 401)'), once.res.message)
    await once.sdk.direct({ path: '/thing' })
    assert.equal(once.stub.token().length, 2)
    authIs(once.stub.api()[1], 'ACCESS02')

    const none = await sent({})
    assert.deepEqual([none.res.status, none.bodies], [200, [undefined, undefined]])
  })


  test('the retry happens once, not in a loop', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // Every API call is refused: a second 401 on a token refreshed moments ago
    // is a real failure, and spinning on it would hang instead of failing.
    const stub = stubfetch({ apiStatus: [401] })
    const sdk = exchangeSdk(stub)

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.api().length, 2, 'exactly one retry')
    assert.equal(stub.token().length, 2)
  })


  test('a status outside exchange.statuses is not an expiry', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch({ apiStatus: [403] })
    const sdk = exchangeSdk(stub)

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.api().length, 1, '403 is not in the default statuses')
    assert.equal(stub.token().length, 1)
  })


  test('exchange.statuses is configurable', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch({ apiStatus: [403, 200] })
    const sdk = exchangeSdk(stub,
      { exchange: { active: true, statuses: [403] } })

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.api().length, 2, '403 was declared an expiry')
  })


  test('the request and response field names are configurable', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch({ response: 'token', path: 'oauth/grant' })
    const sdk = exchangeSdk(stub, {
      exchange: {
        active: true,
        path: 'oauth/grant',
        request: 'grant',
        response: 'token',
      },
    })

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.token().length, 1)
    assert.ok(stub.token()[0].url.endsWith('/oauth/grant'),
      'the token endpoint is relative to base: ' + stub.token()[0].url)
    assert.deepEqual(JSON.parse(stub.token()[0].init.body), { grant: REFRESH })
    authIs(stub.api()[0], 'ACCESS01')
  })


  test('exchange.url is the token endpoint and path is not read, and construction refuses a url that is not absolute http(s)',
    async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const url = 'https://auth.example.com/auth/token'
    const stub = stubfetch()
    const sdk = exchangeSdk(stub, { exchange: { active: true, url, path: 'not/here' } })

    await sdk.direct({ path: '/thing' })

    assert.deepEqual(stub.token().map((c) => c.url), [url])
    assert.equal(stub.api().length, 1)
    assert.ok(stub.api()[0].url.startsWith(BASE + '/'), 'the API left the base: ' + stub.api()[0].url)
    authIs(stub.api()[0], 'ACCESS01')

    let refused = 0
    for (const bad of ['auth/token', '/auth/token', 'ftp://auth.example.com/token', 'https://',
      'auth.example.com/token', 'http://?x']) {
      let message = ''
      try {
        exchangeSdk(stubfetch(), { exchange: { active: true, url: bad } })
      }
      catch (err) {
        message = String(err.message)
      }
      assert.ok(message.includes('feature.secrets') && message.includes('url:' + bad),
        'exchange.url ' + JSON.stringify(bad) + ' was not refused at construction: ' + message)
      refused++
    }

    console.log('secrets: exchange.url refreshed ' + stub.token().length +
      ' token(s) at its endpoint, and construction refused ' + refused + ' url(s)')
  })


  test('an explicit credential is used before anything is refreshed', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // A caller who already holds an access token should use it; expiry is
    // what moves them onto the exchange, and the API is what says so.
    const stub = stubfetch({ apiStatus: [200] })
    const sdk = keyedSdk({
      base: BASE,
      ...cred('HELDTOKEN01'),
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          name: 'refresh_token',
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          exchange: { active: true },
        },
      },
    })

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.token().length, 0, 'nothing needed refreshing')
    authIs(stub.api()[0], 'HELDTOKEN01')
  })


  test('a held credential that has expired falls through to the exchange', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch({ apiStatus: [401, 200] })
    const sdk = keyedSdk({
      base: BASE,
      ...cred('STALETOKEN01'),
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          name: 'refresh_token',
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          exchange: { active: true },
        },
      },
    })

    await sdk.direct({ path: '/thing' })

    authIs(stub.api()[0], 'STALETOKEN01')
    authIs(stub.api()[1], 'ACCESS01')
  })


  test('no refresh token anywhere is an error, not an unauthenticated call', async () => {
    const stub = stubfetch()
    const sdk = exchangeSdk(stub)

    const res = await sdk.direct({ path: '/thing' })

    assert.ok(res && false === res.ok && null != res.err,
      'expected a failure, got: ' + JSON.stringify(res))
    assert.equal(stub.api().length, 0,
      'a request must not go out unauthenticated because the chain was empty')
  })


  test('a failing token endpoint surfaces the API refusal, not a spin', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // The first refresh succeeds; the second (after the 401) does not.
    const stub = stubfetch({ apiStatus: [401] })
    const failing = {
      ...stub,
      fetch: async (url, init) => {
        const res = await stub.fetch(url, init)
        return url.endsWith('/auth/token') && 1 < stub.token().length
          ? { status: 500, json: async () => ({}), headers: {} }
          : res
      },
    }

    const sdk = exchangeSdk(failing)
    const res = await sdk.direct({ path: '/thing' })

    assert.ok(null != res, 'the caller got an answer rather than a hang')
    assert.equal(stub.api().length, 1, 'no retry after a failed refresh')
  })


  test('an answer the exchange or its retry does not hand on is let go once', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // Each answer, as the status and path it answered and the times its body was let go.
    const counting = (fetch) => {
      const seen = []
      return {
        released: () => seen.map((s) => s.what + ': ' + s.body.released),
        fetch: async (url, init) => {
          const res = await fetch(url, init)
          res.body = { released: 0, cancel() { this.released++; return Promise.resolve() } }
          seen.push({ what: res.status + ' ' + url.slice(BASE.length).split('?')[0], body: res.body })
          return res
        },
      }
    }

    // The project may give every client a prefix, which the paths below leave out.
    const unprefixed = { path: { prefix: '' } }
    const shapes = {}

    const retried = counting(stubfetch({ apiStatus: [401, 200] }).fetch)
    await exchangeSdk(retried, {}, unprefixed).direct({ path: '/thing' })
    shapes.retried = retried.released()

    const refused = counting(stubfetch({ apiStatus: [401], tokenok: 1 }).fetch)
    await exchangeSdk(refused, {}, unprefixed).direct({ path: '/thing' })
    shapes.refused = refused.released()

    const stub = stubfetch()
    const moved = counting(async (url, init) => url.endsWith('/auth/token') ?
      { status: 307, json: async () => ({}), headers: { location: '/api/moved/token' } } :
      stub.fetch(url.replace('/moved/token', '/auth/token'), init))
    await exchangeSdk(moved, { exchange: { active: true, redirect: 'same-origin' } }, unprefixed)
      .direct({ path: '/thing' })
    shapes.moved = moved.released()

    assert.deepEqual(shapes, {
      retried: ['200 /auth/token: 0', '401 /thing: 1', '200 /auth/token: 0', '200 /thing: 0'],
      refused: ['200 /auth/token: 0', '401 /thing: 0', '500 /auth/token: 1'],
      moved: ['307 /auth/token: 1', '200 /moved/token: 0', '200 /thing: 0'],
    })
  })


  test('an exchange answer json() does not read is let go once, its token taken or not', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // The exchange answers 2xx with this body, beside json() only where `json` is set.
    const answering = (extra, json) => {
      const stub = stubfetch()
      const body = { released: 0, ...extra }
      body.cancel = () => { body.released++; return Promise.resolve() }
      return {
        stub,
        body,
        fetch: async (url, init) => {
          const res = await stub.fetch(url, init)
          return !url.endsWith('/auth/token') ? res :
            json ? { ...res, body } : { status: res.status, body, headers: {} }
        },
      }
    }

    const shapes = {
      'a reader': answering({}),
      'data': answering({ access_token: 'ACCESS01' }),
      'read by its json': answering({}, true),
    }
    for (const shape of Object.values(shapes)) {
      await exchangeSdk(shape).direct({ path: '/thing' })
    }

    authIs(shapes.data.stub.api()[0], 'ACCESS01')
    assert.deepEqual(
      Object.fromEntries(Object.entries(shapes).map(([k, v]) => [k, v.body.released])),
      { 'a reader': 1, 'data': 1, 'read by its json': 0 })
  })


  // A teed body's cancel settles only once its twin is cancelled or read to the end.
  test('an answer whose clone is kept unread holds up neither the retry nor the refusal', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const teed = (stub, status) => {
      const kept = []
      return {
        kept,
        fetch: async (url, init) => {
          const res = await stub.fetch(url, init)
          if (status !== res.status) {
            return res
          }
          const real = new Response('{}', { status, headers: { 'content-type': 'application/json' } })
          kept.push(real.clone())
          return real
        },
      }
    }
    const settled = async (call) => {
      let timer
      const late = new Promise((resolve) => { timer = setTimeout(() => resolve('late'), 2000) })
      try {
        return await Promise.race([call, late])
      }
      finally {
        clearTimeout(timer)
      }
    }

    const retried = teed(stubfetch({ apiStatus: [401, 200] }), 401)
    const refused = teed(stubfetch({ apiStatus: [401], tokenok: 1 }), 500)
    const shapes = {
      retried: await settled(exchangeSdk(retried).direct({ path: '/thing' })),
      refused: await settled(exchangeSdk(refused).direct({ path: '/thing' })),
    }
    for (const res of [...retried.kept, ...refused.kept]) {
      await res.body.cancel()
    }

    assert.deepEqual(
      Object.entries(shapes).map(([k, v]) => k + ': ' + ('late' === v ? 'late' : v.status)),
      ['retried: 200', 'refused: 401'])
  })


  test('auth switched off suppresses the credential, refusal or not', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // A refusal of a deliberately unauthenticated request is not an
    // expired token: refreshing it and retrying would transmit exactly the
    // credential the caller suppressed.
    const stub = stubfetch({ apiStatus: [401] })
    const sdk = keyedSdk({
      base: BASE,
      auth: { active: false },
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          name: 'refresh_token',
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          exchange: { active: true },
        },
      },
    })

    await sdk.direct({ path: '/thing' })

    assert.equal(stub.api().length, 1, 'a suppressed request must not be retried')
    assert.equal(stub.api()[0].auth, undefined,
      'no credential may be sent when auth is suppressed')

    // AND NO REFRESH. This is the half the API-call assertions cannot see:
    // resolve() runs before _withRefresh's suppression check, so the
    // refresh token used to go to the token endpoint in a request body
    // even here. Stopping the retry does not unsend it.
    assert.equal(stub.token().length, 0,
      'auth off suppressed the credential but the refresh token was ' +
      'still POSTed to the exchange endpoint')
  })


  test('a token another request already refreshed is used, not refreshed again', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // STAGGERED 401s: the case the shared in-flight refresh does NOT
    // cover. Two requests go out on the same token; the first is refused,
    // refreshes it and clears the shared promise; only then is the
    // second refused. Refreshing again there is a wasted exchange, and on a
    // provider that invalidates the previous credential on issuance it
    // breaks the first request's own retry.
    //
    // Driven through the transport wrapper directly, because the race is
    // in WHEN the refusal arrives relative to another request's refresh,
    // and that is not something two ordinary calls can be made to stage.
    const stub = stubfetch()
    const sdk = exchangeSdk(stub)

    await sdk.direct({ path: '/warmup' })
    const refreshed = stub.token().length

    const feature = sdk._secrets
    const { fetchdef } = await prepared(cred('STALE01'))

    feature._cred = 'STALE01'

    let calls = 0
    let last
    const inner = async (_ctx, url, def) => {
      calls++
      last = placed(url, def.headers)
      if (1 === calls) {
        // While this request was in flight, another one refreshed.
        feature._cred = 'ACCESS09'
        return { status: 401, json: async () => ({}), headers: {} }
      }
      return { status: 200, json: async () => ({ ok: true }), headers: {} }
    }

    const res = await feature._withRefresh({}, fetchdef.url, fetchdef, inner)

    assert.equal(res.status, 200)
    assert.equal(calls, 2, 'the request was retried once')
    assert.equal(stub.token().length, refreshed,
      'the retry must reuse the token another request already refreshed')
    authIs({ auth: last }, 'ACCESS09')
  })


  // The feature HOLDS what it refreshes: client.options() returns what the
  // caller set, and the clean registry, not the options, masks every token.
  // A client holding a token the API refuses, and what the API answers.
  function staleSdk(stub, answer) {
    const fetch = async (url, init) => {
      const res = await stub.fetch(url, init)
      const stale = credentialFor('STALE01') === placed(url, init.headers)
      await answer?.(url)
      return stale ? { status: 401, json: async () => ({}), headers: {} } : res
    }
    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
    return exchangeSdk({ ...stub, fetch }, { exchange: { active: true, url: BASE + '/auth/token' } },
      cred('STALE01'))
  }


  // Another request's refresh ends after this request's auth step placed the
  // token and before it is sent: the API refuses the token it carried.
  test('a refusal is about the token the request carried, not one refreshed after the auth step',
    async () => {
      process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

      const stub = stubfetch()
      const sdk = staleSdk(stub)

      const send = sdk._utility.fetcher
      sdk._utility.fetcher = async (ctx, url, fetchdef) => {
        if (url.includes('/held')) {
          await sdk.direct({ path: '/other' })
        }
        return send(ctx, url, fetchdef)
      }

      const res = await sdk.direct({ path: '/held' })

      assert.equal(res.ok, true, 'the held request failed: ' + JSON.stringify(res))
      const held = stub.api().filter((call) => call.url.includes('/held'))
      assert.equal(held.length, 2, 'the held request was not retried once')
      authIs(held[0], 'STALE01')
      authIs(held[1], 'ACCESS01')
      assert.equal(stub.token().length, 1,
        'the refusal of the token the held request carried refreshed another')

      console.log('secrets: a request refused on the token it carried took the one refreshed since: ' +
        stub.token().length + ' exchange(s)')
    })


  // While one refused request refreshes the token, another is refused at each
  // step around the end of that refresh.
  test('a refusal that arrives as a refresh ends takes its token', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const steps = 24
    for (let step = 0; step < steps; step++) {
      const stub = stubfetch()
      let ended = () => { }
      const ending = new Promise((resolve) => { ended = resolve })
      const sdk = staleSdk(stub, async (url) => {
        if (url.endsWith('/auth/token')) {
          ended()
        }
        else if (url.includes('/late') && 0 === stub.token().length) {
          await ending
          for (let i = 0; i < step; i++) {
            await undefined
          }
        }
      })

      const all = await Promise.all([sdk.direct({ path: '/late' }), sdk.direct({ path: '/first' })])

      assert.ok(all.every((res) => true === res.ok), 'step ' + step + ': ' + JSON.stringify(all))
      assert.equal(stub.token().length, 1,
        'a refusal ' + step + ' step(s) after the answer refreshed another token')
    }

    console.log('secrets: a refusal at ' + steps + ' step(s) around the end of a refresh took its token')
  })


  // A project's hook can write the credential its own way, here before the
  // feature sees the request. The API takes the newest token alone.
  test('a refusal of a credential a hook rewrote refreshes the token', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch()
    let newest = 'ACCESS01'
    const fetch = async (url, init) => {
      const res = await stub.fetch(url, init)
      const sent = placed(url, init.headers)
      return url.endsWith('/auth/token') || credentialFor(newest) === sent?.replace('hook.', '') ?
        res : { status: 401, json: async () => ({}), headers: {} }
    }
    const sdk = exchangeSdk({ ...stub, fetch },
      { exchange: { active: true, url: BASE + '/auth/token' } }, cred('STALE01'))

    const send = sdk._utility.fetcher
    sdk._utility.fetcher = (ctx, url, fetchdef) => {
      const held = placed(url, fetchdef.headers)
      const form = (text) => text.replace(held, 'hook.' + held)
      const headers = Object.fromEntries(Object.entries(fetchdef.headers)
        .map(([name, value]) => [name, form(value)]))
      return send(ctx, form(url), { ...fetchdef, headers })
    }

    for (newest of ['ACCESS01', 'ACCESS02']) {
      const res = await sdk.direct({ path: '/planet' })
      assert.equal(res.ok, true, 'refused although a refresh would do: ' + JSON.stringify(res))
    }

    assert.equal(stub.api().filter((call) => call.auth?.startsWith('hook.')).length, 2,
      'no request carried the form the hook wrote')
    assert.equal(stub.token().length, 2, 'a refusal refreshed no token, or more than one')
  })


  // An endpoint that takes each refresh token once, and answers with the next.
  function rotating() {
    const stub = stubfetch({ apiStatus: [401, 200, 401, 200, 401, 200] })
    const sent = []
    const out = {
      ...stub, sent, takes: REFRESH,
      fetch: async (url, init) => {
        const res = await stub.fetch(url, init)
        if (!url.endsWith('/auth/token')) {
          return res
        }
        const token = JSON.parse(init.body).refresh_token
        sent.push(token)
        if (out.takes !== token) {
          return { status: 401, json: async () => ({}), headers: {} }
        }
        out.takes = 'ROTATED0' + sent.length
        const body = { ...(await res.json()), refresh_token: out.takes }
        return { ...res, json: async () => body }
      },
    }
    return out
  }


  test('a new refresh token an answer gives is the one sent next, until the store changes its own',
    async () => {
      const seen = { held: 0, uncached: 0, changed: 0, kept: 0 }

      for (const cache of [true, false]) {
        process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH
        const stub = rotating()
        const sdk = exchangeSdk(stub, { cache })

        for (const path of ['/one', '/two']) {
          const res = await sdk.direct({ path })
          assert.equal(res.ok, true, path + ', cache ' + cache + ': sent ' + stub.sent)
        }
        assert.deepEqual(stub.sent, [REFRESH, 'ROTATED01', 'ROTATED02'], 'cache ' + cache)
        seen[cache ? 'held' : 'uncached'] += 2

        const said = sdk._utility.clean(sdk._rootctx, 'sent ROTATED01, then ROTATED02')
        assert.ok(!/ROTATED0/.test(said), 'the clean registry lacks a new refresh token: ' + said)

        if (!cache) {
          process.env[ENVPREFIX + 'REFRESH_TOKEN'] = stub.takes = 'REFRESH02'
          const res = await sdk.direct({ path: '/three' })
          assert.equal(res.ok, true, 'a changed store: sent ' + stub.sent)
          assert.equal(stub.sent[3], 'REFRESH02')
          seen.changed++
        }
      }

      // What each kind of request sends next, by what the answer holds.
      const kinds = [
        ['refresh', { refresh: 'NEXT01' }, 'NEXT01'],
        ['refreshToken', { refreshToken: 'NEXT01', refresh_token: 'OTHER01' }, 'NEXT01'],
        ['refreshToken', { refresh_token: 'NEXT01' }, 'NEXT01'],
        ['refresh_token', { refresh_token: '' }, REFRESH],
        ['api_key', { api_key: 'OTHER01', refresh_token: 'OTHER01' }, REFRESH],
      ]
      process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH
      for (const [request, answer, next] of kinds) {
        const stub = stubfetch({ apiStatus: [401, 200] })
        const fetch = async (url, init) => {
          const res = await stub.fetch(url, init)
          const body = { ...(await res.json()), ...answer }
          return { ...res, json: async () => body }
        }
        await exchangeSdk({ ...stub, fetch }, { exchange: { active: true, request } })
          .direct({ path: '/thing' })
        assert.deepEqual(stub.token().map((call) => JSON.parse(call.init.body)),
          [{ [request]: REFRESH }, { [request]: next }], request + ' answered ' + JSON.stringify(answer))
        seen.kept += REFRESH === next ? 1 : 0
      }

      console.log('secrets: rotated refresh tokens: sent next ' + seen.held + ' of 2, with cache off ' +
        seen.uncached + ' of 2, a changed store\'s ' + seen.changed + ' of 1, another kind\'s kept ' +
        seen.kept + ' of 2')
    })


  test('a refreshed token is held by the feature, never written into the options', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    // Refused once, so the client refreshes twice.
    const stub = stubfetch({ apiStatus: [401, 200] })
    const sdk = exchangeSdk(stub)

    await sdk.direct({ path: '/thing' })

    authIs(stub.api()[1], 'ACCESS02')
    assert.equal(sdk._secrets.credential(), 'ACCESS02')

    const held = JSON.stringify(sdk.options())
    for (const secret of [REFRESH, 'ACCESS01', 'ACCESS02']) {
      assert.ok(!held.includes(secret), 'options() carries ' + secret + ': ' + held)
    }

    const said = sdk._utility.clean(sdk._rootctx, 'refreshed ACCESS01, then ACCESS02')
    assert.ok(!/ACCESS0[12]/.test(said), 'the clean registry lost a refreshed token: ' + said)
  })


  test('exchange off leaves the feature exactly as it was', async () => {
    process.env[CREDENV] = 'PLAINKEY01'

    const { fetchdef } = await prepared(envchain())

    credentialIs(credentialOf(fetchdef), 'PLAINKEY01')
    delete process.env[CREDENV]
  })


  test('test mode refreshes nothing and needs no token endpoint', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = REFRESH

    const stub = stubfetch()
    const sdk = keyedTest({
      base: BASE,
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          name: 'refresh_token',
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          exchange: { active: true },
        },
      },
    })

    const fetchdef = await sdk.prepare({ path: '/' })

    assert.equal(stub.calls.length, 0, 'test mode must not do IO')
    // A deterministic placeholder, so offline suites need no configuration.
    credentialIs(credentialOf(fetchdef), 'test-access_token')
  })


  // Real listeners and the platform fetch: a stub follows nothing. The
  // origin answers the exchange as `answer` says and records what else it gets.
  async function withOrigins(run) {
    const o = { elsewhere: [], followed: [], exchanged: 0, answer: [307, ''] }

    const other = Http.createServer((req, res) => {
      let body = ''
      req.on('data', (chunk) => body += chunk)
      req.on('end', () => {
        o.elsewhere.push({ method: req.method, url: req.url, body })
        res.writeHead(200, { 'content-type': 'application/json', connection: 'close' })
        res.end('{"access_token":"ELSEWHERE01"}')
      })
    })
    const origin = Http.createServer((req, res) => {
      let body = ''
      req.on('data', (chunk) => body += chunk)
      req.on('end', () => {
        if ('/api/auth/token' === req.url) {
          o.exchanged++
          res.writeHead(o.answer[0], { location: o.answer[1], connection: 'close' })
          res.end()
          return
        }
        o.followed.push((req.method + ' ' + req.url + ' ' + body).trim())
        res.writeHead(200, { 'content-type': 'application/json', connection: 'close' })
        res.end('{"access_token":"MOVED01"}')
      })
    })

    const listen = (server) => new Promise((resolve) =>
      server.listen(0, '127.0.0.1', () => resolve(server.address().port)))
    o.origin = 'http://127.0.0.1:' + (await listen(origin))
    o.base = o.origin + '/api'
    o.away = 'http://127.0.0.1:' + (await listen(other)) + '/api/auth/token'

    try {
      await run(o)
    }
    finally {
      origin.close()
      other.close()
    }
  }


  function redirectSdk(o, exchange) {
    return keyedSdk({
      base: o.base,
      refresh: REFRESH,
      feature: {
        secrets: {
          active: true,
          name: 'refresh_token',
          // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
          exchange: Object.assign({ active: true, url: o.base + '/auth/token' }, exchange || {}),
        },
      },
    })
  }


  test('a redirect answering the exchange is a failure, and nothing follows it', async () => {
    await withOrigins(async (o) => {
      const answers =
        [[307, o.away], [308, o.away], [302, o.away], [307, '/api/moved/token']]

      const allowed = []
      let refused = 0

      for (const answer of answers) {
        o.answer = answer

        const res = await redirectSdk(o).direct({ path: '/thing' })
        const message = String(null == res || null == res.err ? res : res.err.message)

        if (message.includes(
          'token exchange failed: ' + answer[0] + ' from ' + o.base + '/auth/token')) {
          refused++
        }
        else {
          allowed.push(answer[0] + ' to ' + answer[1] + ': ' + message)
        }
      }

      console.log('secrets: exchange refused ' + refused + ' redirect(s), ' +
        (o.elsewhere.length + o.followed.length) + ' followed')

      assert.deepEqual(o.elsewhere, [], 'the exchange reached another origin')
      assert.deepEqual(o.followed, [], 'a request followed a refused exchange')
      assert.deepEqual(allowed, [], 'a redirect was not a failed exchange')
      assert.equal(refused, answers.length)
    })
  })


  test('with the option, a redirect on the exchange\'s own origin is followed, and no other', async () => {
    await withOrigins(async (o) => {
      const sent = ' {"refresh_token":"' + REFRESH + '"}'
      // Each case: the status, the Location, and the path the exchange is
      // asked again at, or null where the redirect is refused.
      const cases = [
        [307, '/api/moved/token', '/api/moved/token'],
        [308, o.origin + '/api/moved/token', '/api/moved/token'],
        // A Location of a query alone keeps the path that answered.
        [307, '?step=2', '/api/auth/token?step=2'],
        [307, o.away, null],
        [302, '/api/moved/token', null],
        [307, '/api/auth/token', null],
      ]

      const wrong = []
      let followed = 0
      let refused = 0
      let looped = 0

      for (const [status, location, path] of cases) {
        o.answer = [status, location]
        o.followed.length = 0
        o.exchanged = 0

        const res = await redirectSdk(o, { redirect: 'same-origin' }).direct({ path: '/thing' })
        const message = String(null == res || null == res.err ? res : res.err.message)
        const seen = status + ' to ' + location + ': ' + message + ' ' + JSON.stringify(o.followed)

        if (null != path) {
          if (true === res.ok && 'POST ' + path + sent === o.followed[0] &&
            2 === o.followed.length) followed++
          else wrong.push(seen)
        }
        else if (0 === o.followed.length && message.includes(
          'token exchange failed: ' + status + ' from ' + o.base + '/auth/token')) {
          refused++
        }
        else {
          wrong.push(seen)
        }

        if ('/api/auth/token' === location) looped = o.exchanged
      }

      console.log('secrets: exchange opt-in followed ' + followed +
        ' redirect(s) on its own origin, refused ' + refused + ', ' +
        o.elsewhere.length + ' elsewhere')

      assert.deepEqual(o.elsewhere, [], 'the exchange reached another origin')
      assert.deepEqual(wrong, [])
      assert.equal(followed, 3)
      assert.equal(refused, 3)
      // A redirect to itself stops at the hop limit.
      assert.equal(looped, 6)
    })
  })


  test('with exchange.url, the own origin is that url\'s, not the base\'s', async () => {
    await withOrigins(async (o) => {
      const url = o.base + '/auth/token'
      const sdk = () => keyedSdk({
        base: o.away.replace(/\/auth\/token$/, ''),
        path: { prefix: '' },
        refresh: REFRESH,
        feature: {
          secrets: {
            active: true,
            name: 'refresh_token',
            exchange: { active: true, url, redirect: 'same-origin' },
          },
        },
      })

      o.answer = [307, '/api/moved/token']
      const res = await sdk().direct({ path: '/thing' })
      assert.equal(true, res.ok, String(res.err?.message))
      assert.deepEqual(o.followed, ['POST /api/moved/token {"refresh_token":"' + REFRESH + '"}'])
      assert.deepEqual(o.elsewhere.map((r) => r.url.split('?')[0]), ['/api/thing'])

      o.followed.length = 0
      o.elsewhere.length = 0
      o.answer = [307, o.away]
      const away = await sdk().direct({ path: '/thing' })
      const message = String(null == away || null == away.err ? away : away.err.message)
      assert.ok(message.includes('token exchange failed: 307 from ' + url), message)
      assert.deepEqual(o.followed, [])
      assert.deepEqual(o.elsewhere, [], 'the base\'s origin is not the exchange\'s')
    })
  })

})


describe('secrets client credentials', { skip: NOAUTH || KEYLESS }, () => {

  const BASE = 'http://grant.test/api'
  const CLIENTID = 'CLIENT01'
  // Each half is form-encoded before the pair is joined: the colon, the slash
  // and the space below must not reach the Basic value as they are.
  const CLIENTSECRET = 'S3CR:ET/01 x'
  const PAIR = Buffer.from('CLIENT01:S3CR%3AET%2F01+x').toString('base64')
  const GRANT = 'grant_type=client_credentials'

  // What the cases saw, for the line the lanes read.
  const seen = { refreshed: 0, refusal: 0, expiry: 0, getonly: 0, leaks: 0 }


  beforeEach(() => {
    process.env[ENVPREFIX + 'CLIENT_ID'] = CLIENTID
    process.env[ENVPREFIX + 'CLIENT_SECRET'] = CLIENTSECRET
  })


  after(() => {
    delete process.env[ENVPREFIX + 'CLIENT_ID']
    delete process.env[ENVPREFIX + 'CLIENT_SECRET']
    console.log('secrets: client credentials grant refreshed ' + seen.refreshed + ' token(s), renewed ' +
      seen.refusal + ' on a refusal and ' + seen.expiry + ' on expiry, refused ' + seen.getonly +
      ' under GET-only, ' + seen.leaks + ' leak(s)')
  })


  function grantSdk(stub, exchange, sdkopts) {
    return keyedSdk({
      ...(sdkopts || {}),
      base: BASE,
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          exchange: { active: true, grant: 'client_credentials', ...(exchange || {}) },
        },
      },
    })
  }


  // Every refresh was the grant: this form body, and the client's own Basic credentials.
  function granted(stub, body, pair) {
    for (const call of stub.token()) {
      assert.equal(call.init.method, 'POST')
      assert.equal(call.init.headers['content-type'], 'application/x-www-form-urlencoded')
      assert.equal(call.init.headers.authorization, 'Basic ' + (pair || PAIR))
      assert.equal(call.init.body, body)
      assert.equal(call.init.redirect, 'manual')
    }
    seen.refreshed += stub.token().length
  }


  test('the grant posts a form body with Basic client authentication, and the request carries the token',
    async () => {
      const stub = stubfetch()
      await grantSdk(stub, {}, { client: { scope: 'payments:read accounts' } }).direct({ path: '/thing' })

      assert.equal(stub.token().length, 1)
      granted(stub, GRANT + '&scope=payments%3Aread+accounts')
      assert.equal(stub.api().length, 1)
      authIs(stub.api()[0], 'ACCESS01')
    })


  test('without a scope the body is the grant alone, and a token with a life serves the next request',
    async () => {
      const stub = stubfetch({ expires: 3600 })
      const sdk = grantSdk(stub)

      await sdk.direct({ path: '/one' })
      await sdk.direct({ path: '/two' })

      assert.equal(stub.token().length, 1)
      granted(stub, GRANT)
      authIs(stub.api()[1], 'ACCESS01')
    })


  test('an explicit client id and secret win over the chain', async () => {
    const explicit = { client: { id: 'EXPLICITID01', secret: 'EXPLICITSECRET01' } }
    // The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
    const exchange = (setOf(atPath({ ...explicit, base: BASE }))?.scheme ?? [])
      .find((s) => null != s.exchange)?.exchange
    const stub = stubfetch(null == exchange?.url ? {} :
      { path: new URL(exchange.url).pathname.replace(/^\/+/, '') })
    const sdk = grantSdk(stub, {}, explicit)

    const res = await sdk.direct({ path: '/thing' })

    assert.equal(res.ok, true, JSON.stringify(res.err?.message ?? res))
    assert.equal(stub.token().length, 1, 'expected one refresh')
    if (null != exchange?.url) assert.equal(stub.token()[0].url, exchange.url)
    const scope = null == exchange?.scope ? '' :
      '&' + new URLSearchParams({ scope: exchange.scope }).toString()
    granted(stub, GRANT + scope, Buffer.from('EXPLICITID01:EXPLICITSECRET01').toString('base64'))
    assert.equal(await sdk.secrets().getfrom('options', 'client.id'), 'EXPLICITID01')
  })


  test('a 401 refreshes the token with the grant and retries the request', async () => {
    const stub = stubfetch({ apiStatus: [401, 200] })

    const res = await grantSdk(stub).direct({ path: '/thing' })

    assert.equal(stub.token().length, 2, 'expected a second refresh')
    granted(stub, GRANT)
    assert.equal(stub.api().length, 2, 'expected the request to be retried')
    authIs(stub.api()[1], 'ACCESS02')
    assert.equal(res.ok, true)
    seen.refusal++
  })


  // With caching off a store can answer with a new pair, one half at a time.
  test('a refresh between the two halves of a changed pair sends the pair it held', async () => {
    const stub = stubfetch({ apiStatus: [200, 401, 200] })
    const wait = {}
    const pair = { 'client.id': 'ID01', 'client.secret': 'SECRET01' }
    const sdk = keyedSdk({
      base: BASE,
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          cache: false,
          providers: [{
            lookup: async (name) => { await wait[name]; return pair[name] },
            describe: () => 'changing:test',
          }],
          exchange: { active: true, grant: 'client_credentials' },
        },
      },
    })
    await sdk.direct({ path: '/one' })

    let answer = () => { }
    wait['client.secret'] = new Promise((resolve) => { answer = resolve })
    pair['client.id'] = 'ID02'
    pair['client.secret'] = 'SECRET02'
    const resolving = sdk._secrets.resolve()
    await new Promise((resolve) => setTimeout(resolve, 5))
    await sdk._secrets._refreshnow()
    answer()
    await resolving
    await sdk._secrets._refreshnow()

    assert.deepEqual(stub.token().map((call) =>
      Buffer.from(call.init.headers.authorization.slice(6), 'base64').toString()),
      ['ID01:SECRET01', 'ID01:SECRET01', 'ID02:SECRET02'])
  })


  test('a token past its expires_in is renewed before it is sent', async () => {
    const stub = stubfetch({ expires: 1 })
    const sdk = grantSdk(stub)

    await sdk.direct({ path: '/one' })
    const before = stub.token().length

    await new Promise((resolve) => setTimeout(resolve, 1100))
    await sdk.direct({ path: '/two' })

    assert.ok(stub.token().length > before, 'an expired token went out instead of a new one')
    granted(stub, GRANT)
    assert.equal(stub.api().length, 2, 'the renewal waited for a refusal')
    authIs(stub.api()[1], 'ACCESS0' + stub.token().length)
    seen.expiry++
  })


  test('no client credentials anywhere is an error, not an unauthenticated call', async () => {
    delete process.env[ENVPREFIX + 'CLIENT_SECRET']

    const stub = stubfetch()
    const res = await grantSdk(stub).direct({ path: '/thing' })

    assert.ok(res && false === res.ok && null != res.err, 'expected a failure, got: ' + JSON.stringify(res))
    assert.match(String(res.err.message),
      /no client credentials: the provider chain has no 'client\.secret'/)
    assert.equal(stub.calls.length, 0, 'a request went out without the client credentials')
  })


  test('a GET-only run refuses the refresh before anything is sent', async () => {
    const kept = process.env.VOXGIG_GETONLY_GUARD
    process.env.VOXGIG_GETONLY_GUARD = 'TRUE'

    try {
      // The platform fetch: a supplied one is the caller's, and is not guarded.
      // Nothing listens on port 9, so a refresh the guard let through fails there.
      const sdk = keyedSdk({
        base: 'http://127.0.0.1:9/api',
        feature: {
          secrets: {
            active: true,
            providers: [{ kind: 'env', prefix: ENVPREFIX }],
            exchange: { active: true, grant: 'client_credentials' },
          },
        },
      })

      const res = await sdk.direct({ path: '/thing' })

      assert.ok(false === res.ok && null != res.err, 'expected a refusal, got: ' + JSON.stringify(res))
      assert.equal(res.err.code, 'fetch_getonly_block')
      assert.match(String(res.err.message), /blocked POST \/api\/auth\/token/)
      seen.getonly++
    }
    finally {
      if (undefined === kept) {
        delete process.env.VOXGIG_GETONLY_GUARD
      }
      else {
        process.env.VOXGIG_GETONLY_GUARD = kept
      }
    }
  })


  test('the client credentials stay in the feature: options() and an error hold none of them',
    async () => {
      // Refreshed, refused, and the second refresh fails: the refusal is the answer.
      const refused = stubfetch({ apiStatus: [401], tokenok: 1 })
      const sdk = grantSdk(refused)
      const failed = await sdk.direct({ path: '/thing' })

      assert.equal(refused.token().length, 2)
      assert.equal(failed.ok, false)

      // The first refresh fails: that error is the answer.
      const broken = await grantSdk(stubfetch({ tokenok: 0 })).direct({ path: '/thing' })
      assert.ok(false === broken.ok && null != broken.err)
      assert.match(String(broken.err.message), /token exchange failed: 500/)

      const surfaces = [
        JSON.stringify(sdk.options()),
        JSON.stringify(failed),
        JSON.stringify(broken),
        String(broken.err.message),
        String(broken.err.stack),
        sdk._utility.clean(sdk._rootctx, 'id ' + CLIENTID + ', secret ' + CLIENTSECRET +
          ', basic ' + PAIR),
      ]

      const held = [CLIENTID, CLIENTSECRET, PAIR]
      const leaked = surfaces.filter((s) => held.some((v) => s.includes(v)))
      seen.leaks += leaked.length

      assert.deepEqual(leaked, [], 'a client credential was carried out')
    })

})


// Off by the config where it declares no auth, else by the auth.active option:
// either way the feature places no credential, refreshes no token and retries nothing.
const AUTHOFF =
  NOAUTH ? { by: 'config', opts: {} } : { by: 'option', opts: { auth: { active: false } } }


describe('secrets with auth off', () => {

  const BASE = 'http://authoff.test/api'
  const SECRETS = ['OFFKEY01', 'OFFKEY02', 'OFFREFRESH01', 'ACCESS01']
  const sent = []
  let refreshed = 0
  let unnamed = 0


  beforeEach(() => {
    delete process.env[CREDENV]
    delete process.env[ENVPREFIX + 'REFRESH_TOKEN']
  })


  after(() => {
    console.log('secrets: auth off by ' + AUTHOFF.by + ': ' + sent.length + ' request(s), ' +
      sent.filter(carries).length + ' credential(s), ' + refreshed + ' token(s)')
    console.log('secrets: auth off with an unnamed exchange: ' + unnamed + ' client(s) built')
  })


  // The credential prepareAuth places, or a header or URL holding one of the secrets.
  function carries(call) {
    const headers = call.init.headers || {}
    return undefined !== placed(call.url, headers) || [call.url, ...Object.values(headers)]
      .some((v) => SECRETS.some((secret) => String(v).includes(secret)))
  }


  async function offsdk(stub, sdkopts, fopts) {
    const sdk = new SDK(atPath({
      ...sdkopts,
      ...AUTHOFF.opts,
      base: BASE,
      system: { fetch: stub.fetch },
      feature: {
        secrets: {
          active: true,
          providers: [{ kind: 'env', prefix: ENVPREFIX }],
          ...fopts,
        },
      },
    }))
    await sdk.direct({ path: '/thing' })
    sent.push(...stub.api())
    refreshed += stub.token().length
    return sdk
  }


  test('a key the chain resolves is not placed', async () => {
    process.env[CREDENV] = 'OFFKEY01'

    const stub = stubfetch()
    const sdk = await offsdk(stub, {}, {})

    assert.equal(stub.api().length, 1)
    assert.ok(!carries(stub.api()[0]), 'a credential was sent with auth off')
    assert.equal(sdk._secrets.credential(), undefined,
      'the resolved key was placed where prepareAuth reads it')
  })


  test('an explicit credential is not placed', async () => {
    const stub = stubfetch()
    await offsdk(stub, credential('OFFKEY02'), {})

    assert.equal(stub.api().length, 1)
    assert.ok(!carries(stub.api()[0]), 'a credential was sent with auth off')
  })


  test('a refusal refreshes no token and is not retried', async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = 'OFFREFRESH01'

    const stub = stubfetch({ apiStatus: [401] })
    await offsdk(stub, {}, { name: 'refresh_token', exchange: { active: true } })

    assert.equal(stub.token().length, 0, 'a token was refreshed with auth off')
    assert.equal(stub.api().length, 1, 'a refusal was retried with auth off')
    assert.ok(!carries(stub.api()[0]), 'a credential was sent with auth off')
  })


  // The secret is named as with auth on, by the scheme's credential option, or
  // not at all where the API declares no scheme: either way the client is built.
  test('an unnamed exchange builds a client that sends no credential', async () => {
    for (const [sdkopts, exchange] of [
      [{ refresh: 'OFFREFRESH01' }, { active: true }],
      [{ client: { id: 'OFFKEY01', secret: 'OFFKEY02' } },
        { active: true, grant: 'client_credentials' }],
    ]) {
      const stub = stubfetch({ apiStatus: [401] })
      await offsdk(stub, sdkopts, { exchange })
      unnamed++

      assert.equal(stub.token().length, 0, 'a token was refreshed with auth off')
      assert.equal(stub.api().length, 1, 'a refusal was retried with auth off')
      assert.ok(!carries(stub.api()[0]), 'a credential was sent with auth off')
    }
  })

})


// With the feature active the auth step leaves no mark, since the credential
// is placed later, at the transport: a refusal reads as the server sent it.
describe('secrets refusal reads bare', { skip: NOAUTH || KEYLESS }, () => {

  const BARE = /request: 401: [^:]*$/
  const seen = { resolved: 0, refreshed: 0, none: 0 }


  beforeEach(() => {
    delete process.env[CREDENV]
    delete process.env[ENVPREFIX + 'REFRESH_TOKEN']
  })


  after(() => {
    console.log('secrets: 401 bare with a resolved credential: ' + seen.resolved +
      ', after a refresh: ' + seen.refreshed + ', with none: ' + seen.none)
  })


  // The message of the first entity operation that reaches the API and fails.
  async function refused(stub, fopts) {
    const sdk = keyedSdk({
      base: 'http://bare.test/api',
      system: { fetch: stub.fetch },
      feature: { secrets: { active: true, providers: [{ kind: 'env', prefix: ENVPREFIX }], ...fopts } },
    })
    for (const call of calls(sdk)) {
      const before = stub.api().length
      try {
        await call.run()
      }
      catch (err) {
        if (before < stub.api().length) {
          assert.match(err.message, BARE)
          return err.message
        }
      }
    }
    assert.fail('no entity operation reached the API and failed')
  }


  test('a credential the chain resolved', { skip: UNCALLED }, async () => {
    process.env[CREDENV] = 'BAREKEY01'
    const stub = stubfetch({ apiStatus: [401] })
    await refused(stub, {})
    authIs(stub.api()[0], 'BAREKEY01')
    seen.resolved++
  })


  test('a token the exchange refreshed', { skip: UNCALLED }, async () => {
    process.env[ENVPREFIX + 'REFRESH_TOKEN'] = 'BAREREFRESH01'
    const stub = stubfetch({ apiStatus: [401, 401] })
    await refused(stub, { name: 'refresh_token', exchange: { active: true } })
    assert.equal(stub.token().length, 2, 'expected the first refresh and one on the refusal')
    assert.equal(stub.api().length, 2, 'expected the request to be retried once')
    authIs(stub.api()[1], 'ACCESS02')
    seen.refreshed++
  })


  test('a chain that resolves nothing', { skip: UNCALLED }, async () => {
    const stub = stubfetch({ apiStatus: [401] })
    await refused(stub, {})
    assert.equal(stub.api()[0].auth, undefined, 'nothing resolved, yet a credential went out')
    seen.none++
  })

})



// The values a request carries under a header name, however it is spelled.
function valuesOf(headers, name) {
  return Object.keys(headers ?? {}).filter((key) => name.toLowerCase() === key.toLowerCase())
    .map((key) => String(headers[key]))
}

// A header name in lower case, and with its first letter upper case.
function spellings(name) {
  const lower = name.toLowerCase()
  return [lower, lower.charAt(0).toUpperCase() + lower.slice(1)]
}


// The options that set a value under a scheme's name for every call: a header
// or a cookie, in each spelling of the header, or a parameter's default.
function ways(scheme, value) {
  const { in: where = 'header', name = 'Authorization' } = scheme.auth ?? {}
  return 'query' === where ? [{ params: { [name]: value } }] :
    spellings('cookie' === where ? 'cookie' : name).map((header) =>
      ({ headers: { [header]: 'cookie' === where ? 'theme=dark; ' + name + '=' + value : value } }))
}

// A value that went out as a credential is one the cleaned copies mask.
function registered(sdk, value) {
  return !JSON.stringify(sdk.utility().clean(sdk._rootctx, { probe: value })).includes(value)
}

// An operation that declares the scheme's name as an argument, which its match
// gives or not, through the steps it takes to its response.
async function operate(sdk, scheme, match) {
  const { in: where = 'header', name = 'Authorization' } = scheme.auth ?? {}
  const utility = sdk.utility()
  const args = { params: [], [where]: [{ name, orig: name, kind: where }] }
  const point = { parts: ['thing'], args, params: [], alias: {}, transform: {} }
  const ctx = utility.makeContext({ opname: 'load', point, reqmatch: match }, sdk._rootctx)
  await utility.featureHook(ctx, 'PreSpec')
  for (const step of [utility.makeSpec, utility.makeRequest]) {
    const out = await step(ctx)
    if (out instanceof Error) throw out
  }
}


describe('secrets beside a credential the caller set', { skip: NOAUTH || KEYLESS }, () => {

  const BASE = 'http://own.test/api'
  const OWNED = { auth: { in: CREDIN, name: CREDNAME } }
  const seen = { own: 0, kept: 0, sent: 0, replaced: 0 }


  beforeEach(() => {
    delete process.env[CREDENV]
    delete process.env[ENVPREFIX + 'REFRESH_TOKEN']
  })


  after(() => {
    console.log('secrets: the call\'s own ' + CREDIN + ' kept on ' + seen.kept + ' of ' + seen.own + ' request(s)')
    console.log('secrets: the client\'s ' + CREDIN + ' sent on ' + seen.sent + ' request(s), replaced on ' +
      seen.replaced)
  })


  // The key as the client's option with the feature off, or the feature on with
  // a chain that resolves nothing, the key, or a refresh token that gets one.
  function chained(state) {
    if ('key' === state) process.env[CREDENV] = 'HELDKEY01'
    if ('token' === state) process.env[ENVPREFIX + 'REFRESH_TOKEN'] = 'REFRESH01'
    return 'option' === state ? cred('HELDKEY01', 'PASS01') :
      envchain('token' === state ? { name: 'refresh_token', exchange: { active: true } } : {})
  }


  function ownSdk(stub, sdkopts) {
    return keyedSdk({ ...sdkopts, base: BASE, system: { fetch: stub.fetch } })
  }


  test('what a call passes itself goes out as passed, and its refusal refreshes nothing', async () => {
    for (const state of ['option', 'empty', 'key', 'token']) {
      for (const way of ways(OWNED, 'OWN01')) {
        const stub = stubfetch({ apiStatus: [401] })
        const sdk = ownSdk(stub, chained(state))
        const calls = 'query' === CREDIN ?
          [{ query: { [CREDNAME]: 'OWN01' } }, { path: '/thing?' + CREDNAME + '=OWN01' }] : [{ ctrl: way }, way]
        for (const call of calls) {
          await sdk.direct({ path: '/thing', ...call })
        }
        // A query argument is not the call's own.
        if ('query' !== CREDIN) {
          await operate(sdk, OWNED, { [CREDNAME]: 'OWN01' })
        }

        assert.equal(stub.token().length, 0, state + ': a token was refreshed')
        assert.equal(stub.api().length, 'query' === CREDIN ? 2 : 3, state + ': a refusal was retried')
        seen.own += stub.api().length
        for (const call of stub.api()) {
          assert.equal(carried(call, OWNED), 'OWN01', state + ': ' + JSON.stringify(way))
          seen.kept++
        }
      }
    }
  })


  test('what the client sets gives way to a credential the client holds, and to nothing else', async () => {
    const given = ways(OWNED, 'OWN01').map((way) => [way, {}])
    // A query argument does as the client's own parameter.
    if ('query' === CREDIN) {
      given.push([{}, { [CREDNAME]: 'OWN01' }])
    }
    for (const auth of [{}, { auth: { active: false } }]) {
      for (const state of ['option', 'empty', 'key', 'token']) {
        for (const [way, match] of given) {
          const stub = stubfetch({ apiStatus: [401] })
          const sdk = ownSdk(stub, { ...auth, ...way, ...chained(state) })
          await operate(sdk, OWNED, match)

          const held = !('auth' in auth) && 'empty' !== state
          const refused = held && 'token' === state
          const which = JSON.stringify([auth, state, way, match])
          assert.equal(stub.token().length, refused ? 2 : 0, which)
          assert.equal(stub.api().length, refused ? 2 : 1, which)
          stub.api().forEach((call, i) => {
            const value = carried(call, OWNED)
            if (held) {
              credentialIs(value, refused ? 'ACCESS0' + (1 + i) : 'HELDKEY01', 'option' === state ? 'PASS01' : '')
              seen.replaced++
            }
            else {
              assert.equal(value, 'OWN01', which)
              seen.sent++
            }
          })
          if (CREDNAME in match) {
            assert.equal(registered(sdk, 'OWN01'), !held, which)
          }
        }
      }
    }
  })

})


// The sets of schemes this SDK chooses between.
const SETS = config.sets ?? []

// What a request carries under one scheme of a set, where that scheme places it.
function carried(fetchdef, scheme) {
  const where = scheme.auth?.in ?? 'header'
  const name = String(scheme.auth?.name ?? 'Authorization')
  const found = []
  if ('query' === where) {
    const url = String(fetchdef?.url ?? '')
    const at = url.indexOf('?')
    for (const pair of at < 0 ? [] : url.slice(at + 1).split('&')) {
      const [key, ...val] = pair.split('=')
      if (name === decodeURIComponent(key)) found.push(decodeURIComponent(val.join('=')))
    }
  }
  else if ('cookie' === where) {
    for (const piece of valuesOf(fetchdef?.headers, 'cookie').join(', ').split(';')) {
      const [key, ...val] = piece.trim().split('=')
      if (name === key) found.push(val.join('='))
    }
  }
  else {
    found.push(...valuesOf(fetchdef?.headers, name))
  }
  return 0 === found.length ? undefined : found.join(', ')
}

function formed(scheme, value) {
  const prefix = 'header' === (scheme.auth?.in ?? 'header') && 'string' === typeof scheme.auth?.prefix ?
    scheme.auth.prefix : ''
  return '' === prefix ? value : prefix + ' ' + value
}

function envOf(id) {
  return ENVPREFIX + id.split('.').join('_').toUpperCase()
}

function holding(entries) {
  const opts = {}
  for (const [id, value] of entries) place(opts, OPTION[id].path, value)
  return opts
}

// The kinds of scheme that send a key as given, and those that refresh a token.
const RAWKINDS = ['apikey', 'bearer']
const REFRESHING = ['client', 'refresh']

// The path the stub answers a refresh on: the exchange's declared URL, else the default.
function tokenPath(exchange) {
  return null == exchange?.url ? 'auth/token' : new URL(exchange.url).pathname.replace(/^\/+/, '')
}


describe('secrets sets', { skip: NOAUTH || KEYLESS }, () => {

  const seen = {
    records: 0, several: 0, basic: 0, signing: 0, first: 0, refresh: 0, credname: 0,
    given: 0, scope: 0, again: 0, beside: 0, gave: 0, alone: 0,
  }

  after(() => {
    console.log('secrets: sets asked the chain for ' + seen.records + ' record(s) of ' + seen.several +
      ' set(s) of several schemes, ' + seen.basic + ' Basic set(s) and ' + seen.signing +
      ' signing set(s), and spent the caller\'s token first in ' + seen.first + ' client set(s)')
    console.log('secrets: refresh sets asked the chain for the refresh token by its own id in ' +
      seen.refresh + ' set(s), and by the credential\'s name where that held none in ' + seen.credname)
    console.log('secrets: ' + seen.given + ' value(s) given in code reached their own scheme, ' +
      seen.scope + ' token request(s) carried their scheme\'s scope, and ' + seen.again +
      ' set(s) resolved in part were asked again')
    console.log('secrets: the caller\'s credential went out beside ' + seen.beside + ' set(s) resolved in part, gave way to ' +
      seen.gave + ' other set(s), and went out for ' + seen.alone + ' that resolved none')
  })


  test('each record of a set of several schemes is asked of the chain by its own id', async (t) => {
    // Records that meet as environment names are one variable there.
    const set = SETS.find((s) => 1 < s.scheme.length &&
      s.scheme.every((x) => RAWKINDS.includes(x.kind)) &&
      new Set(setIds(s).map(envOf)).size === setIds(s).length)
    if (null == set) {
      return t.skip('no set of this SDK sends several schemes that each place a key')
    }
    const ids = setIds(set)
    ids.forEach((id, i) => { process.env[envOf(id)] = 'CHAINED0' + i })
    try {
      const sdk = SDK.test({}, atPath({ auth: { scheme: set.name }, ...envchain() }))
      const fetchdef = await sdk.prepare({ path: '/' })
      assert.ok(!(fetchdef instanceof Error), String(fetchdef))
      for (const scheme of set.scheme) {
        const id = slotIds(scheme)[0]
        assert.equal(carried(fetchdef, scheme), formed(scheme, 'CHAINED0' + ids.indexOf(id)), scheme.name)
      }
      seen.records += ids.length
      seen.several++
    }
    finally {
      ids.forEach((id) => { delete process.env[envOf(id)] })
    }
  })


  test('feature.secrets.name is refused where the chosen set asks for several records', (t) => {
    const set = SETS.find((s) => 1 < s.scheme.length)
    if (null == set) {
      return t.skip('every set of this SDK holds one scheme')
    }
    assert.throws(() => SDK.test({}, atPath({ auth: { scheme: set.name }, ...envchain({ name: 'zzname' }) })),
      (err) => {
        assert.equal(err.code, 'secrets_name', err.message)
        assert.ok(err.message.includes("'" + set.name + "'"), err.message)
        return true
      })
  })


  test('a Basic set asks the chain for its user and its password by their ids', async (t) => {
    const set = SETS.find((s) => 1 === s.scheme.length && 'basic' === s.scheme[0].kind)
    if (null == set) {
      return t.skip('no set of this SDK sends HTTP Basic alone')
    }
    const scheme = set.scheme[0]
    const [user, pass] = slotIds(scheme)
    process.env[envOf(user)] = 'CHAINUSER01'
    process.env[envOf(pass)] = 'CHAINPASS01'
    try {
      const sdk = SDK.test({}, atPath({ auth: { scheme: set.name }, ...envchain() }))
      const fetchdef = await sdk.prepare({ path: '/' })
      assert.ok(!(fetchdef instanceof Error), String(fetchdef))
      assert.equal(carried(fetchdef, scheme),
        formed(scheme, Buffer.from('CHAINUSER01:CHAINPASS01').toString('base64')))
      seen.records += 2
      seen.basic++
    }
    finally {
      delete process.env[envOf(user)]
      delete process.env[envOf(pass)]
    }
  })


  test('the signer asks the chain for its key by each record\'s id', async (t) => {
    const set = SETS.find((s) => 1 === s.scheme.length && 'hmac' === s.scheme[0].kind)
    if (null == set || null == config.feature?.hmac) {
      return t.skip('no set of this SDK signs alone with the hmac feature generated')
    }
    const scheme = set.scheme[0]
    const [id, secret] = slotIds(scheme)
    const header = String(scheme.hmac?.header ?? 'authorization').toLowerCase()
    let signed = 0
    let beside = 0
    const signedBy = async (opts) => {
      const sent = []
      const fetch = async (_url, init) => {
        sent.push(init.headers)
        return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
      }
      const feature = { ...(opts.feature ?? {}), hmac: { active: true } }
      if (null != config.feature?.test) feature.test = { active: false }
      const sdk = new SDK(atPath({
        ...opts,
        test: { active: true },
        base: 'http://sign.test', path: { prefix: '', suffix: '' },
        auth: { scheme: set.name },
        system: { fetch, now: 1664932648, nonce: 'n0' },
        feature,
      }))
      await sdk.direct({ method: 'GET', path: '/thing' })
      signed += sent.length
      beside += sent.flatMap((headers) => Object.keys(headers)
        .filter((name) => header !== name.toLowerCase() && ('authorization' === name.toLowerCase() ||
          ['SIGNID01', 'SIGNSECRET01', 'ACCESS'].some((held) => String(headers[name]).includes(held))))).length
      return sent[0]?.[header]
    }

    const given = await signedBy(holding([[id, 'SIGNID01'], [secret, 'SIGNSECRET01']]))
    process.env[envOf(id)] = 'SIGNID01'
    process.env[envOf(secret)] = 'SIGNSECRET01'
    try {
      const chained = await signedBy(envchain())
      // With the exchange on, the set has no scheme to place a refreshed token:
      // it refreshes none, and its request goes out signed as before.
      const exchanged = await signedBy({
        ...holding([[id, 'SIGNID01'], [secret, 'SIGNSECRET01']]),
        refresh: 'REFRESH01',
        feature: { secrets: { active: true, exchange: { active: true } } },
      })
      assert.ok('string' === typeof given && '' !== given, 'the signer signed nothing with its key given')
      assert.equal(chained, given)
      assert.equal(exchanged, given, 'with the exchange on, the signing set did not sign as without it')
      assert.equal(signed, 3, 'expected one request of each client')
      assert.equal(beside, 0, 'a header beside the signature carried a credential')
      console.log('secrets: signed ' + signed + ' request(s) in ' + header + ', ' + beside +
        ' credential header(s) beside it')
      seen.records += 2
      seen.signing++
    }
    finally {
      delete process.env[envOf(id)]
      delete process.env[envOf(secret)]
    }
  })


  // As the auth step has it for the options' own credentials: what the caller
  // sets stands in for the scheme it names, and under the first set's name
  // gives way to another set the chain resolves.
  test('what the caller sets goes out beside a set the chain resolves in part, and not beside another', async (t) => {
    const raw = (set) => set.scheme.every((x) => RAWKINDS.includes(x.kind)) &&
      new Set(setIds(set).map(envOf)).size === setIds(set).length
    // Where a scheme sends, and under what name, whatever a header's case.
    const named = (scheme) => {
      const { in: where = 'header', name = 'Authorization' } = scheme.auth ?? {}
      return where + ' ' + ('header' === where ? name.toLowerCase() : name)
    }
    const several = SETS.filter((s) => 1 < s.scheme.length && raw(s))
    const first = (SETS[0]?.scheme ?? []).filter((x) => 'hmac' !== x.kind)
    const others = SETS.slice(1).filter((s) => raw(s) && 0 < first.length &&
      !s.scheme.some((x) => first.map(named).includes(named(x))))
    if (0 === several.length && 0 === others.length) {
      return t.skip('no set of this SDK leaves a name for the caller to set')
    }
    const send = async (set, scheme, way, ids) => {
      ids.forEach((id) => { process.env[envOf(id)] = 'CHAINED01' })
      try {
        const stub = stubfetch()
        const sdk = new SDK(atPath({
          base: 'http://set.test/api',
          system: { fetch: stub.fetch },
          auth: { scheme: set.name },
          ...way,
          ...envchain(),
        }))
        await operate(sdk, scheme, {})
        assert.equal(stub.api().length, 1, set.name)
        return stub.api()[0]
      }
      finally {
        ids.forEach((id) => { delete process.env[envOf(id)] })
      }
    }

    for (const set of several) {
      for (const scheme of set.scheme) {
        const rest = set.scheme.filter((x) => scheme !== x)
        for (const way of ways(scheme, 'CALLER01')) {
          const call = await send(set, scheme, way, rest.flatMap(slotIds))
          assert.equal(carried(call, scheme), 'CALLER01', set.name + ': ' + JSON.stringify(call))
          for (const other of rest) {
            assert.equal(carried(call, other), formed(other, 'CHAINED01'), set.name + ': ' + other.name)
          }
          seen.beside++
        }
      }
    }
    for (const set of others) {
      for (const scheme of first) {
        for (const way of ways(scheme, 'CALLER01')) {
          const which = set.name + ': ' + JSON.stringify(way)
          assert.equal(carried(await send(set, scheme, way, setIds(set)), scheme), undefined, which)
          seen.gave++
          assert.equal(carried(await send(set, scheme, way, []), scheme), 'CALLER01', which)
          seen.alone++
        }
      }
    }
  })


  test('a client scheme spends the caller\'s token first, then refreshes with its declared exchange', async (t) => {
    const set = SETS.find((s) => 1 === s.scheme.length && 'client' === s.scheme[0].kind &&
      null != s.scheme[0].exchange)
    if (null == set) {
      return t.skip('no set of this SDK sends a client credentials scheme with a declared exchange')
    }
    const scheme = set.scheme[0]
    const exchange = scheme.exchange
    const path = null == exchange.url ? 'auth/token' : new URL(exchange.url).pathname.replace(/^\/+/, '')
    const stub = stubfetch({ apiStatus: [401, 200], path })
    const sdk = new SDK(atPath({
      base: 'http://grant.test/api',
      system: { fetch: stub.fetch },
      auth: { scheme: set.name },
      ...holding([[scheme.slot.token, 'CALLER01'], [scheme.slot.id, 'CLIENT01'], [scheme.slot.secret, 'SECRET01']]),
      feature: { secrets: { active: true, providers: [], exchange: { active: true } } },
    }))

    const res = await sdk.direct({ path: '/thing' })

    assert.equal(res.ok, true, JSON.stringify(res.err?.message ?? res))
    const api = stub.api()
    assert.equal(api.length, 2, 'expected the refused request and its retry')
    assert.equal(carried(api[0], scheme), formed(scheme, 'CALLER01'))
    assert.equal(carried(api[1], scheme), formed(scheme, 'ACCESS01'))
    const refreshed = stub.token()
    assert.equal(refreshed.length, 1, 'expected one refresh, on the refusal')
    if (null != exchange.url) assert.equal(refreshed[0].url, exchange.url)
    assert.ok(String(refreshed[0].init.body).startsWith('grant_type=client_credentials'), refreshed[0].init.body)
    assert.equal(refreshed[0].init.headers.authorization,
      'Basic ' + Buffer.from('CLIENT01:SECRET01').toString('base64'))
    seen.first++
  })


  test('a refresh scheme asks the chain for its refresh token by that record\'s id', async (t) => {
    const set = SETS.find((s) => 1 === s.scheme.length && 'refresh' === s.scheme[0].kind &&
      null != s.scheme[0].exchange && 'string' === typeof s.scheme[0].slot?.refresh)
    if (null == set) {
      return t.skip('no set of this SDK sends a refresh scheme with a declared exchange')
    }
    const scheme = set.scheme[0]
    const exchange = scheme.exchange
    const path = null == exchange.url ? 'auth/token' : new URL(exchange.url).pathname.replace(/^\/+/, '')
    const stub = stubfetch({ apiStatus: [401, 200], path })
    const tokenname = envOf(scheme.slot.token)
    process.env[envOf(scheme.slot.refresh)] = 'CHAINREFRESH01'
    process.env[tokenname] = 'WRONGREFRESH01'
    try {
      const chain = envchain({ exchange: { active: true } })
      const sdk = new SDK(atPath({
        base: 'http://grant.test/api',
        system: { fetch: stub.fetch },
        auth: { scheme: set.name },
        ...holding([[scheme.slot.token, 'CALLER01']]),
        ...chain,
      }))

      const res = await sdk.direct({ path: '/thing' })

      assert.equal(res.ok, true, JSON.stringify(res.err?.message ?? res))
      const api = stub.api()
      assert.equal(api.length, 2, 'expected the refused request and its retry')
      assert.equal(carried(api[0], scheme), formed(scheme, 'CALLER01'))
      assert.equal(carried(api[1], scheme), formed(scheme, 'ACCESS01'))
      const refreshed = stub.token()
      assert.equal(refreshed.length, 1, 'expected one refresh, on the refusal')
      const field = 'string' === typeof exchange.request ? exchange.request : 'refresh_token'
      assert.equal(JSON.parse(String(refreshed[0].init.body))[field], 'CHAINREFRESH01', refreshed[0].init.body)
      seen.refresh++

      // Where the chain holds it under the credential's name alone, as 5.1.0
      // asked for it, the exchange still finds it.
      delete process.env[envOf(scheme.slot.refresh)]
      process.env[tokenname] = 'OLDREFRESH01'
      const stub2 = stubfetch({ apiStatus: [401, 200], path })
      const sdk2 = new SDK(atPath({
        base: 'http://grant.test/api',
        system: { fetch: stub2.fetch },
        auth: { scheme: set.name },
        ...holding([[scheme.slot.token, 'CALLER01']]),
        ...envchain({ exchange: { active: true } }),
      }))
      const res2 = await sdk2.direct({ path: '/thing' })
      assert.equal(res2.ok, true, JSON.stringify(res2.err?.message ?? res2))
      const refreshed2 = stub2.token()
      assert.equal(refreshed2.length, 1, 'expected one refresh, on the refusal')
      assert.equal(JSON.parse(String(refreshed2[0].init.body))[field], 'OLDREFRESH01', refreshed2[0].init.body)
      seen.credname++
    }
    finally {
      delete process.env[envOf(scheme.slot.refresh)]
      delete process.env[tokenname]
    }
  })


  test('each value given in code reaches its own scheme where two records meet as environment names',
    async (t) => {
      const set = SETS.find((s) => 1 < s.scheme.length &&
        s.scheme.every((x) => RAWKINDS.includes(x.kind)) &&
        new Set(setIds(s).map(envOf)).size < setIds(s).length)
      if (null == set) {
        return t.skip('no set of this SDK sends two keys whose records meet as environment names')
      }
      const ids = setIds(set)
      const sdk = SDK.test({}, atPath({
        auth: { scheme: set.name },
        ...holding(ids.map((id, i) => [id, 'GIVEN0' + i])),
        feature: { secrets: { active: true, providers: [] } },
      }))
      const fetchdef = await sdk.prepare({ path: '/' })
      assert.ok(!(fetchdef instanceof Error), String(fetchdef))
      for (const scheme of set.scheme) {
        assert.equal(carried(fetchdef, scheme), formed(scheme, 'GIVEN0' + ids.indexOf(slotIds(scheme)[0])),
          scheme.name)
      }
      seen.given += ids.length
    })


  test('each client scheme asks for its token with the scope its own exchange declares', async (t) => {
    const sets = SETS.filter((s) => 1 === s.scheme.length && 'client' === s.scheme[0].kind &&
      'string' === typeof s.scheme[0].exchange?.scope && '' !== s.scheme[0].exchange.scope)
    if (0 === sets.length) {
      return t.skip('no set of this SDK sends a client scheme whose exchange declares a scope')
    }
    for (const set of sets) {
      const scheme = set.scheme[0]
      const stub = stubfetch({ path: tokenPath(scheme.exchange) })
      const sdk = new SDK(atPath({
        base: 'http://grant.test/api',
        system: { fetch: stub.fetch },
        auth: { scheme: set.name },
        ...holding([[scheme.slot.id, 'CLIENT01'], [scheme.slot.secret, 'SECRET01']]),
        feature: { secrets: { active: true, providers: [], exchange: { active: true } } },
      }))

      const res = await sdk.direct({ path: '/thing' })

      assert.equal(res.ok, true, set.name + ': ' + JSON.stringify(res.err?.message ?? res))
      const refreshed = stub.token()
      assert.equal(refreshed.length, 1, set.name + ': expected one refresh')
      assert.equal(new URLSearchParams(String(refreshed[0].init.body)).get('scope'), scheme.exchange.scope,
        set.name + ': ' + refreshed[0].init.body)
      seen.scope++
    }
  })


  test('a set the chain resolves in part is asked again on the next request', async (t) => {
    const sets = SETS.filter((s) => 2 === s.scheme.length &&
      s.scheme.some((x) => REFRESHING.includes(x.kind) && null != x.exchange) &&
      s.scheme.some((x) => RAWKINDS.includes(x.kind)))
    if (0 === sets.length) {
      return t.skip('no set of this SDK sends a key beside a scheme that refreshes its token')
    }
    for (const set of sets) {
      const refresher = set.scheme.find((x) => REFRESHING.includes(x.kind))
      const key = set.scheme.find((x) => RAWKINDS.includes(x.kind))
      const keyenv = envOf(slotIds(key)[0])
      const given = 'client' === refresher.kind ?
        [[refresher.slot.id, 'CLIENT01'], [refresher.slot.secret, 'SECRET01']] : [[refresher.slot.refresh, 'REFRESH01']]
      const stub = stubfetch({ path: tokenPath(refresher.exchange) })
      delete process.env[keyenv]
      try {
        const sdk = new SDK(atPath({
          base: 'http://grant.test/api',
          system: { fetch: stub.fetch },
          auth: { scheme: set.name },
          ...holding(given),
          ...envchain({ exchange: { active: true } }),
        }))

        const first = await sdk.direct({ path: '/one' })
        process.env[keyenv] = 'LATEKEY01'
        const second = await sdk.direct({ path: '/two' })

        assert.equal(first.ok, true, set.name + ': ' + JSON.stringify(first.err?.message ?? first))
        assert.equal(second.ok, true, set.name + ': ' + JSON.stringify(second.err?.message ?? second))
        const api = stub.api()
        assert.equal(api.length, 2, set.name + ': expected two requests')
        assert.equal(carried(api[0], key), undefined, set.name)
        assert.equal(carried(api[1], key), formed(key, 'LATEKEY01'), set.name + ': the second request')
        assert.equal(carried(api[1], refresher), formed(refresher, 'ACCESS01'), set.name)
        seen.again++
      }
      finally {
        delete process.env[keyenv]
      }
    }
  })

})
