
const { BaseFeature } = require('../base/BaseFeature')
const { fetcher, getOnlyRefusal } = require('../../utility/FetcherUtility')
const { partUrl } = require('../../utility/PlainUtility')
const { bodySpent, cancelBody, resendBody, transferOf } = require('../../utility/TransferUtility')
const {
  OPTION, configOption, declaredSet, featurePath, heldOption, option, slotId,
} = require('../../utility/OptionUtility')
const { bareOf } = require('../../utility/OriginUtility')
const {
  dropHeaders, ownNames, schemeNames, sentCookies, setCookies,
} = require('../../utility/PrepareHeadersUtility')
const { escurl } = require('../../utility/StructUtility')
const { Sekreto } = require('./sekreto')


// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it.
//
// The credential option the client's scheme reads is an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider — one named `options`, holding each value under its record's name —
// so an explicit value always wins, by sekreto's own first-hit rule rather
// than by special-case logic.
// When the option is unset, the remaining providers (env, dotenv, a vault)
// are asked in order, and moving a credential from code to a vault becomes
// a configuration change.
//
// SOME APIs will not take a long-lived credential at all. What the chain
// resolves is then a REFRESH token, which refreshes a short-lived ACCESS token
// from a token endpoint; the access token is what every request carries,
// and it expires. `exchange.active` turns that round trip on: the resolved
// secret is POSTed to `exchange.url`, else to `exchange.path` (relative to
// options.base), the
// access token from the response is held by this feature, and a response
// in `exchange.statuses` (401) refreshes it and retries once. A token past
// the `expires_in` its refresh stated is renewed before it is sent.
//
// The refusal is why this feature wraps the transport. A spent token is
// only ever discovered from a RESPONSE, and the transport is the one place
// a response can be seen before the operation pipeline turns it into a
// result. With the exchange off, nothing is wrapped.
//
// Resolution is ASYNC (providers may do IO), but the auth header is built
// by the synchronous prepareAuth inside makeSpec. The bridge is the
// feature hook pipeline: every entity op awaits featureHook('PreSpec')
// before calling makeSpec, so the PreSpec hook below resolves the secret
// once and holds it, and prepareAuth reads it through credential().
// ProjectNameSDK.prepare() bypasses feature hooks entirely, so it awaits
// client._secrets.PreSpec(ctx) itself — which is what defends the raw
// direct()/graphql() paths, since both reach the wire through prepare().
//
// The credential is never written into the options, so client.options()
// returns what the caller set. Every value this feature resolves or refreshes is
// still registered with clean, which masks it in whatever the SDK emits.
const REDIRECT_MAX = 5

const GRANT_CLIENT = 'client_credentials'

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
const CLIENT_ID = 'client.id'
const CLIENT_SECRET = 'client.secret'


// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the refresh. A response without expires_in sets no expiry.
function expiry(expires) {
  const seconds = Number(expires)
  return 0 < seconds ? Date.now() + Math.max(seconds - 60, 1) * 1000 : undefined
}


// The form codec ships only with a model whose points send a form body, and
// the grant is chosen at run time, so its serialisation is repeated here.
function formPart(value) {
  let out = ''
  for (const byte of new TextEncoder().encode(value)) {
    const ch = String.fromCharCode(byte)
    out += /[A-Za-z0-9*\-._]/.test(ch) ? ch : 0x20 === byte ? '+' :
      '%' + byte.toString(16).toUpperCase().padStart(2, '0')
  }
  return out
}


// The next URL of a redirect that keeps its method, when that URL is on the
// exchange's own origin. Any other redirect would drop the body or leave it.
function moved(url, at, res) {
  const status = null == res ? 0 : res.status
  if (307 !== status && 308 !== status) {
    return undefined
  }

  const headers = res.headers
  const location = null == headers ? undefined :
    'function' === typeof headers.get ? headers.get('location') : headers.location

  if ('string' !== typeof location || '' === location) {
    return undefined
  }

  try {
    const next = new URL(location, at)
    return next.origin === new URL(url).origin ? next.href : undefined
  }
  catch (_err) {
    return undefined
  }
}


// The refresh token an answer gives in place of the one sent, by the name that
// one had, else `refresh_token`. An exchange can also send a key or a password,
// which it is asked with again whatever the answer holds.
function reissued(x, body) {
  return !/refresh/i.test(x.request) ? undefined : [x.request, 'refresh_token']
    .filter((name) => x.response !== name)
    .map((name) => body[name])
    .find((value) => 'string' === typeof value && '' !== value)
}


// The URL with the credential's pair in its query, as makeUrl writes one,
// holding the token in place of the one the API refused.
function requery(url, name, token) {
  const key = escurl(name)
  const [base, query, fragment] = partUrl(url)
  const pairs = query.length < 2 ? [] : query.slice(1).split('&')
  const first = pairs.findIndex((pair) => key === pair.split('=')[0])
  const kept = pairs.filter((pair) => key !== pair.split('=')[0])
  kept.splice(first < 0 ? kept.length : first, 0, key + '=' + escurl(token))
  return base + '?' + kept.join('&') + fragment
}


class SecretsFeature extends BaseFeature {
  version = '0.1.0'
  name = 'secrets'

  _client
  _declared = false
  /** @type {any} */
  _target
  _lone = true
  _basic = false
  _where = 'header'
  _credname = 'Authorization'
  _prefix = ''
  _sekreto
  /** @type {string | undefined} */
  _tokenid
  /** @type {Map<string, string>} */
  _names = new Map()
  /** @type {Set<string>} */
  _sends = new Set()
  /** @type {Record<string, string | undefined>} */
  _held = {}
  _secretname = ''
  _refreshname = ''
  _clientnames = [CLIENT_ID, CLIENT_SECRET]
  _resolving
  _cache = true

  // Exchange state. `_exchange` is the resolved config (null when off),
  // `_refresh` the credential the chain gave us, and `_refreshing` the single
  // in-flight token refresh concurrent callers share.
  _exchange = null
  _stored
  _refresh
  _clientid
  _clientsecret
  _refreshing

  // The credential prepareAuth places: what the chain resolved or, when
  // exchanging, the access token refreshed.
  _cred

  // The access token that the last refresh replaced.
  _replaced

  // When a token refreshed with an expires_in is renewed.
  _renewat


  // Sync by contract (the constructor cannot await): build the chain only,
  // never look anything up here.
  init(ctx, fopts) {
    const client = ctx.client

    // DEFERRED REQUIRE, and it must stay deferred.
    //
    // Config.js requires this module at its top (the generated
    // #ImportFeatures block) and only assigns `module.exports` at the END
    // of its body, so a top-level `require('../../Config')` here binds to
    // a half-built module and FEATURE_PLUGINS reads as undefined. Keeping
    // a module handle does not help either — Config REPLACES
    // module.exports rather than adding to it, so the handle is the stale
    // empty object. By the time a feature initialises, Config has
    // finished, so reading the property here gets the real map.
    //
    // The failure this avoids is silent: an SDK whose provider vocabulary
    // is EMPTY, every builtin-only test green, and every plugin kind
    // refused at runtime as an unknown provider kind. Upstream sekreto
    // documents the same hazard for its own pair in
    // sekreto/provider/support.js.
    const plugins = require('../../Config').FEATURE_PLUGINS || {}

    this._client = client

    // What PrepareAuth places: the config declares auth only where it places
    // a credential, and the client's set gives each scheme's kind and
    // placement, with auth on or off. A refreshed token goes to the scheme that
    // refreshes its token, else to the set's first that sends a credential.
    const set = declaredSet(ctx)
    /** @type {any[]} */
    const schemes = Array.isArray(set?.scheme) ? set.scheme : []
    const target = schemes.find((s) => this.name === s.feature) ??
      schemes.find((s) => 'hmac' !== s.kind)
    this._target = target
    this._lone = 1 === schemes.length
    this._declared = null != configOption(ctx, OPTION.auth)
    this._basic = 'basic' === target?.kind
    const where = target?.auth?.in
    this._where = 'query' === where || 'cookie' === where ? where : 'header'
    const credname = target?.auth?.name
    this._credname = 'string' === typeof credname && '' !== credname ? credname : 'Authorization'
    this._prefix = 'string' === typeof target?.auth?.prefix ? target.auth.prefix : ''
    this._tokenid = slotId(target)

    // The provider chain is asked for each credential by its option's id, or
    // for the one of a set of one scheme by the name the caller gives.
    const named = 'string' === typeof fopts.name && '' !== fopts.name ? fopts.name : undefined
    const nameOf = (/** @type {any} */ scheme, /** @type {string} */ id) =>
      this._lone && null != named && id === slotId(scheme) ? named : id
    this._secretname = null == target || null == this._tokenid ? named ?? '' :
      nameOf(target, this._tokenid)
    // A refresh token is asked for by its record's id, else the credential's name.
    const refreshid = this.name === target?.feature ? target?.slot?.refresh : undefined
    this._refreshname = 'string' !== typeof refreshid ? this._secretname :
      this._lone && null != named ? named : refreshid

    // Exchange config, normalised once. Null when off, so every later
    // decision is a null check rather than a repeated `true === ...active`.
    // A set with no scheme to place a refreshed token refreshes none.
    const xopts = fopts.exchange
    this._exchange = (null != target && null != xopts && true === xopts.active) ? {
      grant: GRANT_CLIENT === xopts.grant ? GRANT_CLIENT : 'refresh_token',
      path: 'string' === typeof xopts.path ? xopts.path : 'auth/token',
      url: 'string' === typeof xopts.url ? xopts.url : '',
      method: 'string' === typeof xopts.method ? xopts.method : 'POST',
      request: 'string' === typeof xopts.request ? xopts.request : 'refresh_token',
      response: 'string' === typeof xopts.response ? xopts.response : 'access_token',
      scope: 'string' === typeof xopts.scope ? xopts.scope : '',
      statuses: Array.isArray(xopts.statuses) ? xopts.statuses : [401],
      retries: 'number' === typeof xopts.retries ? xopts.retries : 1,
      redirect: 'same-origin' === xopts.redirect ? 'same-origin' : 'refuse',
    } : null

    const providers = []

    // The explicit credential, when set, is the first store in the chain.
    //
    // WHICH option that is depends on the exchange. Without one, the secret
    // being resolved IS the credential the transport sends, so the
    // credential option is it. With one, the secret is a REFRESH token and
    // the credential option means the opposite thing — an access token the
    // caller already holds — so the explicit seat belongs to `refresh`, and
    // the credential option is left to serve as the starting access token
    // (see resolve below). The client-credentials grant seats its client id
    // and secret there instead.
    const given = Object.create(null)
    const give = (name, value) => {
      if ('string' === typeof value && '' !== value) {
        this._register(value)
        if ('' !== name) {
          given[name] = value
        }
      }
    }
    const value = (/** @type {string | undefined} */ id) =>
      null == id ? undefined : option(ctx, OPTION[id])

    // A scheme that refreshes its token is asked for that token alone, and with
    // the exchange on, the chain holds what refreshes it instead.
    for (const scheme of schemes) {
      if (null != this._exchange && scheme === target) {
        continue
      }
      const ids = this.name === scheme.feature ? [slotId(scheme)] : Object.values(scheme.slot ?? {})
      for (const id of ids) {
        if ('string' === typeof id && !this._names.has(id)) {
          this._names.set(id, nameOf(scheme, id))
          give(nameOf(scheme, id), value(id))
          if (id === slotId(scheme)) {
            this._sends.add(id)
          }
        }
      }
    }

    // The exchange reads the records of the scheme it refreshes for, where the
    // set has one, else the feature's own options.
    const slot = this.name === target?.feature ? target.slot ?? {} : {}
    if (null != this._exchange && GRANT_CLIENT === this._exchange.grant) {
      this._clientnames = [slot.id ?? CLIENT_ID, slot.secret ?? CLIENT_SECRET]
      give(this._clientnames[0], null != slot.id ? value(slot.id) : xopts.clientid)
      give(this._clientnames[1], null != slot.secret ? value(slot.secret) : xopts.clientsecret)
      if (null != slot.scope) {
        this._exchange.scope = String(value(slot.scope) ?? '')
      }
    }
    else if (null != this._exchange) {
      give(this._refreshname, null != slot.refresh ? value(slot.refresh) : xopts.refresh)
    }

    if (0 < Object.keys(given).length) {
      providers.push({ lookup: (name) => given[name], describe: () => 'options' })
    }

    for (const p of (fopts.providers || [])) {
      providers.push(p)
    }

    this._cache = false !== fopts.cache

    this._sekreto = new Sekreto({
      providers,
      plugins: plugins[this.name] || [],
      cache: this._cache,
      // A vault provider's own requests meet the GET-only guard too.
      refuse: (method, url) => getOnlyRefusal(this._client._rootctx, url, { method }),
    })

    // Seam for ProjectNameSDK.prepare() (no feature hooks on that path)
    // and for the public secrets() accessor. It holds what the chain
    // resolved, so a spread or a logger walking the client's own properties
    // must not reach it.
    Object.defineProperty(client, '_secrets', {
      value: this, enumerable: false, writable: true, configurable: true
    })

    // Wrap the transport ONLY when there is an exchange to defend. A spent
    // access token is discovered from the response, and this is the one
    // place a response can be seen and the request tried again.
    if (null != this._exchange) {
      const self = this
      const utility = ctx.utility
      const inner = utility.fetcher

      utility.fetcher = async function (ctx2, url, fetchdef) {
        return self._withRefresh(ctx2, url, fetchdef, inner)
      }
    }
  }


  // The LIVE Sekreto instance, for the SDK's secrets() accessor and for
  // callers who want arbitrary secrets or redaction:
  //
  //   await sdk.secrets().get('db.password')
  //   sdk.secrets().redact(logline)
  //
  // Public, so the accessor does not have to reach into a private field.
  // Never a clone: sekreto holds provider state (caches, vault leases)
  // that has to stay live to be worth anything.
  sekreto() {
    return this._sekreto
  }


  // What the chain resolved for a record, or the token the exchange holds
  // (undefined when none): the state prepareAuth places. Tests and callers
  // read it here, as the options never carry it.
  /**
   * @param {string} [id]
   * @returns {string | undefined}
   */
  credential(id) {
    return null == id || id === this._tokenid ? this._cred : this._held[id]
  }


  // PrepareAuth's decision: auth the config declares, not switched off by the caller.
  _authon() {
    return this._declared && false !== option(this._client._rootctx, OPTION['auth.active'])
  }


  // Every value this feature resolves or refreshes is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  _register(value) {
    const ctx = this._client._rootctx
    if (null != ctx && null != ctx.utility && 'function' === typeof ctx.utility.cleanAdd) {
      ctx.utility.cleanAdd(ctx, value)
    }
  }


  // A call that passes the client's one credential itself needs none resolved.
  PreSpec(ctx) {
    return this._lone && this._owns(ctx) ? undefined : this.resolve()
  }


  _owns(ctx, fetchdef) {
    const target = null == this._target ? [] : [this._target]
    const own = transferOf(ctx, fetchdef)?.names ?? ownNames(ctx)
    return schemeNames(this._client._rootctx, target, this._lone).some((name) => own.includes(name))
  }


  // Resolve the credential before the first request. Concurrent ops share the
  // one IN-FLIGHT promise; a settled one is not reused unless caching is
  // on. A provider ERROR (unreachable vault, bad creds) rejects and fails
  // the op — sekreto's miss-vs-error rule: never fall through to an
  // unauthenticated request because a store was broken.
  //
  // The promise is cleared on REJECTION, after success when caching is off,
  // and after a MISS however caching is set. Holding a settled promise
  // forever would mean a transient vault outage poisoned the client
  // permanently — every later operation failing with the original error long
  // after the vault recovered — and it would make the documented
  // `cache: false` a lie, since the chain would never be asked a second time.
  //
  // The MISS rule is sekreto's, not this feature's: `A miss is never cached:
  // the next read asks again`, in sekreto's own source. Retaining a settled
  // miss here would override that from the layer above, and a secret
  // provisioned after startup — a mounted file, a policy granted a minute
  // late — would never be picked up for the life of the client. `cache` is
  // about caching a HIT; it was never a promise to keep saying no.
  resolve() {
    if (null == this._resolving) {
      const inflight = this._resolveonce()
        .then(
          (hit) => {
            if (!this._cache || !hit) {
              this._resolving = undefined
            }
          },
          (err) => {
            this._resolving = undefined
            throw err
          })

      this._resolving = inflight
    }

    return this._expired() ? this._resolving.then(() => this._renew()) : this._resolving
  }


  // Resolve once, reporting whether a credential came out of it: resolve()
  // keeps a hit and must not retain a miss.
  async _resolveonce() {
    if (null == this._sekreto || !this._authon()) {
      return false
    }

    // Each record is asked of the chain by its id. An UNCACHED miss after an
    // earlier hit is a revocation: the chain now says no provider has the
    // secret, so the value it gave before must not keep going out on the
    // wire. (An explicit credential option is never lost here: it seats
    // FIRST in the chain, so the chain hits while one is set.) A credential
    // each scheme sends decides the hit.
    let hit = true
    for (const [id, name] of this._names) {
      this._held[id] = await this._secret(name)
      if (this._sends.has(id) && undefined === this._held[id]) {
        hit = false
      }
    }

    // The client-credentials grant asks the chain for the client's pair, not for `name`.
    if (null != this._exchange && GRANT_CLIENT === this._exchange.grant) {
      const id = await this._secret(this._clientnames[0])
      const secret = await this._secret(this._clientnames[1])
      this._clientid = id
      this._clientsecret = secret
      return (await this._hold()) && hit
    }

    if (null == this._exchange) {
      this._cred = null == this._tokenid ? undefined : this._held[this._tokenid]
      return hit
    }

    let found = await this._sekreto.try(this._refreshname)
    if (undefined === found && '' !== this._secretname && this._secretname !== this._refreshname) {
      found = await this._sekreto.try(this._secretname)
    }
    this._register(found)

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later refresh. A miss is not fatal here — the credential the
    // caller set may already be a usable access token, and the API is
    // what gets to say whether it does. A chain that answers as before leaves
    // the token an exchange gave in place of this one.
    const stored = undefined === found ? undefined : String(found)
    if (stored !== this._stored) {
      this._stored = stored
      this._refresh = stored
    }

    return (await this._hold()) && hit
  }


  async _secret(name) {
    const found = await this._sekreto.try(name)
    this._register(found)
    return undefined === found ? undefined : String(found)
  }


  async _hold() {
    if (null != this._cred && '' !== this._cred) {
      return true
    }

    // A starting access token was supplied. Spend it: if it is stale the
    // API answers 401 and the transport wrapper refreshes it, which is the
    // same path expiry takes anyway. It is read from the options, and held
    // here, so a token refreshed later never lands in them.
    const rootctx = this._client._rootctx
    const given = null == this._tokenid ? undefined : option(rootctx, OPTION[this._tokenid])
    if ('string' === typeof given && '' !== given) {
      this._cred = given
    }
    else {
      await this._refreshnow()
    }

    return true
  }


  _expired() {
    return null != this._renewat && Date.now() >= this._renewat
  }


  // A failed renewal leaves the token held for the API to judge, as a failed
  // refresh on a refusal does.
  async _renew() {
    if (!this._expired()) {
      return
    }

    try {
      await this._refreshnow()
    }
    catch (_err) { }
  }


  // Refresh an access token, by the refresh token or the client-credentials grant.
  //
  // Concurrent callers share the ONE in-flight refresh: a client running
  // four operations at once must not open four token requests, and three of
  // the four tokens would be wasted. The promise is cleared once settled,
  // so the next expiry refreshes it again rather than replaying this result.
  _refreshnow() {
    // TEST MODE REFRESHES NOTHING.
    //
    // The test feature replaces the transport so that no request leaves the
    // process; an exchange here would be the one HTTP call it could not
    // stop, and it would need a live token endpoint for a suite whose whole
    // point is not needing one. So test mode gets a deterministic,
    // obviously-fake token instead — the same answer makeOptions gives a
    // required server variable, for the same reason.
    if ('live' !== this._client._mode) {
      this._cred = 'test-' + this._exchange.response
      return Promise.resolve(this._cred)
    }

    if (null != this._refreshing) {
      return this._refreshing
    }

    const refreshing = this._refreshonce()
      .then(
        (token) => {
          this._refreshing = undefined
          return token
        },
        (err) => {
          this._refreshing = undefined
          throw err
        })

    this._refreshing = refreshing

    return refreshing
  }


  async _refreshonce() {
    const x = this._exchange
    const client = GRANT_CLIENT === x.grant
    const refresh = this._refresh

    // Each named by the option the caller sets it with.
    const slot = this.name === this._target?.feature ? this._target.slot ?? {} : {}
    const path = (/** @type {string | undefined} */ id, /** @type {string} */ key) =>
      null != id && null != OPTION[id] ? OPTION[id].path : featurePath('secrets', key)
    if (client) {
      const held = [
        [this._clientid, this._clientnames[0], path(slot.id, 'exchange.clientid')],
        [this._clientsecret, this._clientnames[1], path(slot.secret, 'exchange.clientsecret')],
      ]
      for (const [value, name, at] of held) {
        if (null == value || '' === value) {
          throw new Error(
            "secrets: no client credentials: the provider chain has no '" +
            name + "', and " + at + ' is unset')
        }
      }
    }
    else if (null == refresh || '' === refresh) {
      throw new Error(
        "secrets: no refresh token: the provider chain has no '" + this._refreshname +
        ('' !== this._secretname && this._secretname !== this._refreshname ?
          "' or '" + this._secretname : '') +
        "', and " + path(slot.refresh, 'exchange.refresh') + ' is unset')
    }

    const rootctx = this._client._rootctx

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    const base = String(option(rootctx, OPTION.base) || '').replace(/\/+$/, '')
    const url = '' !== x.url ? x.url : base + '/' + String(x.path).replace(/^\/+/, '')

    const fetch = option(rootctx, OPTION['system.fetch'])

    if ('function' !== typeof fetch) {
      throw new Error('secrets: no fetch implementation for the token exchange')
    }

    const fetchdef = {
      method: x.method,
      headers: client ? {
        'content-type': 'application/x-www-form-urlencoded',
        authorization: 'Basic ' + this._clientpair(),
      } : { 'content-type': 'application/json' },
      body: client ? this._grantbody() : JSON.stringify({ [x.request]: refresh }),
      // Never followed by the client: a redirect would carry the refresh token on.
      redirect: 'manual',
      // Its own bound: the timeout feature's wrapper is above it.
      signal: AbortSignal.timeout(30000),
    }

    // The SDK's own transport, beneath every feature's wrapper: the wrapped
    // one would recurse on the first 401 and reach the test mock. It applies
    // the GET-only guard, and its refusal is the operation's error.
    const send = async (at) => {
      const sent = await fetcher(this._client._rootctx, at, fetchdef)
      if (sent instanceof Error) {
        throw sent
      }
      return sent
    }

    let res = await send(url)

    // By option alone, and only while the exchange stays on its own origin.
    let at = url
    for (let hops = 0; 'same-origin' === x.redirect && hops < REDIRECT_MAX; hops++) {
      const next = moved(url, at, res)
      if (null == next) {
        break
      }
      at = next
      await cancelBody(res)
      res = await send(at)
    }

    const status = null == res ? 0 : res.status

    if (200 > status || 300 <= status) {
      await cancelBody(res)
      throw new Error(
        'secrets: token exchange failed: ' + status + ' from ' + url)
    }

    const read = 'function' === typeof res.json
    const body = read ? await res.json() : res.body
    const token = null == body ? undefined : body[x.response]

    if (!read) {
      await cancelBody(res)
    }

    if ('string' !== typeof token || '' === token) {
      throw new Error(
        "secrets: token exchange returned no '" + x.response + "' field from " + url)
    }

    this._register(token)

    // The endpoint may refuse the token sent from now on, or revoke both.
    const next = client ? undefined : reissued(x, body)
    if (undefined !== next) {
      this._register(next)
      if (refresh === this._refresh) {
        this._refresh = next
      }
    }

    this._replaced = this._cred
    this._cred = token
    this._renewat = expiry(body.expires_in)

    return token
  }


  // RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  _clientpair() {
    const pair = Buffer.from(formPart(this._clientid) + ':' + formPart(this._clientsecret))
      .toString('base64')
    this._register(pair)
    return pair
  }


  _grantbody() {
    const scope = this._exchange.scope
    return 'grant_type=' + GRANT_CLIENT + ('' === scope ? '' : '&scope=' + formPart(scope))
  }


  // Refresh the token and try the request again when the API says the current one
  // is spent. Wraps the transport; installed only when exchanging.
  //
  // The retry rewrites the credential header IN PLACE on the fetchdef,
  // because the header was built by the synchronous prepareAuth before this
  // request left, and it carries the token that just failed. Rebuilt the
  // way prepareAuth builds it, from the same options.auth name and prefix,
  // so the two cannot drift.
  async _withRefresh(ctx, url, fetchdef, inner) {
    const x = this._exchange
    const max = null == x ? 0 : x.retries

    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (null != bareOf(ctx, url, fetchdef) || !this._authon() || this._owns(ctx, fetchdef)) {
      return inner(ctx, url, fetchdef)
    }

    let attempt = 0

    for (; ;) {
      // The credential THIS attempt carries, which another request's refresh
      // may have replaced since the auth step: it is what tells a stale
      // refusal apart from a fresh one.
      const used = this._carries(url, fetchdef, this._replaced) ? this._replaced : this._cred

      const res = await inner(ctx, url, fetchdef)

      if (attempt >= max || !this._spent(res)) {
        return res
      }

      // Another request may have refreshed a token while this one was in
      // flight. Concurrent 401s share the in-flight refresh, but
      // STAGGERED ones do not: the first finishes and clears it, and the
      // second would then refresh again — a second exchange for a token that
      // is already current, and on a provider that invalidates the
      // previous credential on issuance, one that breaks the first
      // request's own retry. So use what is current before refreshing.
      const current = this._cred
      let token

      if ('string' === typeof current && '' !== current && current !== used) {
        token = current
      }
      else {
        try {
          token = await this._refreshnow()
        }
        catch (err) {
          // The API's own refusal is the more useful answer: the exchange
          // error is a symptom.
          return res
        }
      }

      await cancelBody(res)
      // The token is renewed for the calls after this one even where its stream is spent.
      const { body, spent } = resendBody(fetchdef)
      if (spent) {
        return bodySpent(ctx, res, 'repeated with the new token')
      }
      if (null != body) {
        fetchdef = { ...fetchdef, body }
      }
      url = this._reauth(url, fetchdef, token)

      attempt++
    }
  }


  _spent(res) {
    if (null == res || res instanceof Error) {
      return false
    }
    const statuses = this._exchange.statuses
    return statuses.indexOf(res.status) >= 0
  }


  _placename() {
    const given = this._lone ? option(this._client._rootctx, OPTION['auth.name']) : undefined
    return 'string' === typeof given && '' !== given ? given : this._credname
  }


  // What the request carries where _reauth writes the credential.
  _carried(url, fetchdef) {
    const name = this._placename()
    const headers = null == fetchdef ? undefined : fetchdef.headers

    if ('query' === this._where) {
      return partUrl(url)[1].slice(1).split('&')
        .find((pair) => escurl(name) === pair.split('=')[0])
    }

    if ('cookie' === this._where) {
      return sentCookies(headers, []).find((pair) => name === pair.split('=')[0].trim())
    }

    return null == headers ? undefined : headers[name.toLowerCase()]
  }


  // Whether it carries this token as _reauth writes one. A project's hook can
  // write the credential its own way, which no token matches.
  _carries(url, fetchdef, token) {
    if (null == token || '' === token) {
      return false
    }
    const copy = { headers: { ...(null == fetchdef ? undefined : fetchdef.headers) } }
    const as = this._carried(this._reauth(url, copy, token), copy)
    return undefined !== as && as === this._carried(url, fetchdef)
  }


  // Where prepareAuth placed the credential the API refused: a header, the
  // query of the URL sent again, or the cookie.
  _reauth(url, fetchdef, token) {
    const rootctx = this._client._rootctx
    const name = this._placename()

    if ('query' === this._where) {
      return requery(url, name, token)
    }

    const headers = null == fetchdef ? undefined : fetchdef.headers
    if (null == headers) {
      return url
    }

    if ('cookie' === this._where) {
      setCookies(headers, [...sentCookies(headers, [name]), name + '=' + token])
      return url
    }

    const value = this._basic ? this._pair(token) : token
    const prefix = this._lone ? option(rootctx, OPTION['auth.prefix']) : this._prefix
    dropHeaders(headers, [name.toLowerCase()])
    headers[name.toLowerCase()] = prefix ? prefix + ' ' + value : value
    return url
  }


  // Under Basic the token is the user half: prepareAuth's pair.
  _pair(token) {
    const rootctx = this._client._rootctx
    const pass = heldOption(rootctx, this._target?.slot?.pass)
    const pair = Buffer.from(token + ':' + (null == pass ? '' : pass)).toString('base64')
    this._register(pair)
    return pair
  }
}


module.exports = {
  SecretsFeature
}
