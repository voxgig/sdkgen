import type { Context, FeatureOptions } from '../../types'

import { BaseFeature } from '../base/BaseFeature'
import { fetcher, getOnlyRefusal } from '../../utility/FetcherUtility'
import { partUrl } from '../../utility/PlainUtility'
import { bodySpent, cancelBody, resendBody, transferOf } from '../../utility/TransferUtility'
import {
  OPTION, configOption, declaredSet, featurePath, heldOption, option, slotId,
} from '../../utility/OptionUtility'
import { bareOf } from '../../utility/OriginUtility'
import {
  dropHeaders, ownNames, schemeNames, sentCookies, setCookies,
} from '../../utility/PrepareHeadersUtility'
import { escurl } from '../../utility/StructUtility'
import { Sekreto } from './sekreto'
// The plugin DEFINITIONS the model selected for this feature, emitted by
// Config generically from the catalogue's active `plugin.def` entries.
// Upstream sekreto's contract since the registry was retired: a kind not
// passed in `plugins` is unknown to that Sekreto, so the model's choice of
// plugin groups IS the SDK's provider vocabulary.
import { FEATURE_PLUGINS } from '../../Config'


const REDIRECT_MAX = 5

const GRANT_CLIENT = 'client_credentials'

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
const CLIENT_ID = 'client.id'
const CLIENT_SECRET = 'client.secret'


// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the refresh. A response without expires_in sets no expiry.
function expiry(expires: any): number | undefined {
  const seconds = Number(expires)
  return 0 < seconds ? Date.now() + Math.max(seconds - 60, 1) * 1000 : undefined
}


// The form codec ships only with a model whose points send a form body, and
// the grant is chosen at run time, so its serialisation is repeated here.
function formPart(value: string): string {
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
function moved(url: string, at: string, res: any): string | undefined {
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
function reissued(x: any, body: any): string | undefined {
  return !/refresh/i.test(x.request) ? undefined : [x.request, 'refresh_token']
    .filter((name) => x.response !== name)
    .map((name) => body[name])
    .find((value) => 'string' === typeof value && '' !== value)
}


// The URL with the credential's pair in its query, as makeUrl writes one,
// holding the token in place of the one the API refused.
function requery(url: string, name: string, token: string): string {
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

  _client: any
  _declared: boolean = false
  _target: any
  _lone: boolean = true
  _basic: boolean = false
  _where: string = 'header'
  _credname: string = 'Authorization'
  _prefix: string = ''
  _sekreto?: Sekreto
  _tokenid?: string
  _names: Map<string, string> = new Map()
  _sends: Set<string> = new Set()
  _held: Record<string, string | undefined> = {}
  _secretname: string = ''
  _refreshname: string = ''
  _clientnames: [string, string] = [CLIENT_ID, CLIENT_SECRET]
  _resolving?: Promise<void>
  _cache: boolean = true

  _exchange: any = null
  _stored?: string
  _refresh?: string
  _clientid?: string
  _clientsecret?: string
  _refreshing?: Promise<string>
  _cred?: string
  _replaced?: string
  _renewat?: number


  init(ctx: Context, fopts: FeatureOptions): void {
    const client = ctx.client

    this._client = client

    // What PrepareAuth places: the config declares auth only where it places
    // a credential, and the client's set gives each scheme's kind and
    // placement, with auth on or off. A refreshed token goes to the scheme that
    // refreshes its token, else to the set's first that sends a credential.
    const set = declaredSet(ctx)
    const schemes: any[] = Array.isArray(set?.scheme) ? set.scheme : []
    const target = schemes.find((s: any) => this.name === s.feature) ??
      schemes.find((s: any) => 'hmac' !== s.kind)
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
    const named = 'string' === typeof (fopts as any).name && '' !== (fopts as any).name ?
      (fopts as any).name : undefined
    const nameOf = (scheme: any, id: string) =>
      this._lone && null != named && id === slotId(scheme) ? named : id
    this._secretname = null == target || null == this._tokenid ? named ?? '' :
      nameOf(target, this._tokenid)
    // A refresh token is asked for by its record's id, else the credential's name.
    const refreshid = this.name === target?.feature ? target?.slot?.refresh : undefined
    this._refreshname = 'string' !== typeof refreshid ? this._secretname :
      this._lone && null != named ? named : refreshid

    const xopts = (fopts as any).exchange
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

    const providers: any[] = []

    const given: Record<string, string> = Object.create(null)
    const give = (name: string, value: any) => {
      if ('string' === typeof value && '' !== value) {
        this._register(value)
        if ('' !== name) {
          given[name] = value
        }
      }
    }
    const value = (id: string | undefined) => null == id ? undefined : option(ctx, OPTION[id])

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
      providers.push({ lookup: (name: string) => given[name], describe: () => 'options' })
    }

    for (const p of ((fopts as any).providers || [])) {
      providers.push(p)
    }

    this._cache = false !== (fopts as any).cache

    this._sekreto = new Sekreto({
      providers,
      plugins: FEATURE_PLUGINS[this.name] || [],
      cache: this._cache,
      // A vault provider's own requests meet the GET-only guard too.
      refuse: (method: string, url: string) =>
        getOnlyRefusal(this._client._rootctx, url, { method }),
    })

    // It holds what the chain resolved: a spread of the client leaves it out.
    Object.defineProperty(client, '_secrets', {
      value: this, enumerable: false, writable: true, configurable: true
    })

    if (null != this._exchange) {
      const self = this
      const utility = ctx.utility
      const inner = utility.fetcher

      utility.fetcher = async function (ctx2: any, url: string, fetchdef: any) {
        return self._withRefresh(ctx2, url, fetchdef, inner)
      }
    }
  }


  sekreto(): any {
    return this._sekreto
  }


  // What the chain resolved for a record, or the token the exchange holds:
  // prepareAuth places it, so the options keep only what the caller set.
  credential(id?: string): string | undefined {
    return null == id || id === this._tokenid ? this._cred : this._held[id]
  }


  // PrepareAuth's decision: auth the config declares, not switched off by the caller.
  _authon(): boolean {
    return this._declared && false !== option(this._client._rootctx, OPTION['auth.active'])
  }


  _register(value: any): void {
    const ctx = this._client._rootctx
    if (null != ctx && null != ctx.utility && 'function' === typeof ctx.utility.cleanAdd) {
      ctx.utility.cleanAdd(ctx, value)
    }
  }


  // A call that passes the client's one credential itself needs none resolved.
  PreSpec(ctx: Context) {
    return this._lone && this._owns(ctx) ? undefined : this.resolve()
  }


  _owns(ctx: Context, fetchdef?: any): boolean {
    const target = null == this._target ? [] : [this._target]
    const own = transferOf(ctx, fetchdef)?.names ?? ownNames(ctx)
    return schemeNames(this._client._rootctx, target, this._lone).some((name) => own.includes(name))
  }


  resolve(): Promise<void> {
    if (null == this._resolving) {
      const inflight = this._resolveonce()
        .then(
          (hit: boolean) => {
            if (!this._cache || !hit) {
              this._resolving = undefined
            }
          },
          (err: any) => {
            this._resolving = undefined
            throw err
          })

      this._resolving = inflight
    }

    const resolving = this._resolving as Promise<void>
    return this._expired() ? resolving.then(() => this._renew()) : resolving
  }


  // Resolve once, reporting whether a credential came out of it: resolve()
  // keeps a hit and must not retain a miss.
  private async _resolveonce(): Promise<boolean> {
    if (null == this._sekreto || !this._authon()) {
      return false
    }

    // A miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit.
    let hit = true
    for (const [id, name] of this._names) {
      this._held[id] = await this._secret(name)
      if (this._sends.has(id) && undefined === this._held[id]) {
        hit = false
      }
    }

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

    // Exchanging: the chain resolves the REFRESH token. A miss is not fatal:
    // the credential the caller set may be a usable access token. A chain that
    // answers as before leaves the token an exchange gave in place of it.
    const stored = undefined === found ? undefined : String(found)
    if (stored !== this._stored) {
      this._stored = stored
      this._refresh = stored
    }

    return (await this._hold()) && hit
  }


  private async _secret(name: string): Promise<string | undefined> {
    const found = await (this._sekreto as Sekreto).try(name)
    this._register(found)
    return undefined === found ? undefined : String(found)
  }


  private async _hold(): Promise<boolean> {
    if (null != this._cred && '' !== this._cred) {
      return true
    }

    const rootctx = this._client._rootctx
    const given = null == this._tokenid ? undefined : option(rootctx, OPTION[this._tokenid])

    // A starting access token is used before one is refreshed: if it is stale
    // the API answers 401 and the transport wrapper refreshes it.
    if ('string' === typeof given && '' !== given) {
      this._cred = given
    }
    else {
      await this._refreshnow()
    }

    return true
  }


  _expired(): boolean {
    return null != this._renewat && Date.now() >= this._renewat
  }


  // A failed renewal leaves the token held for the API to judge, as a failed
  // refresh on a refusal does.
  private async _renew(): Promise<void> {
    if (!this._expired()) {
      return
    }

    try {
      await this._refreshnow()
    }
    catch (_err) { }
  }


  private _refreshnow(): Promise<string> {
    if ('live' !== this._client._mode) {
      this._cred = 'test-' + this._exchange.response
      return Promise.resolve(this._cred)
    }

    if (null != this._refreshing) {
      return this._refreshing
    }

    const refreshing = this._refreshonce()
      .then(
        (token: string) => {
          this._refreshing = undefined
          return token
        },
        (err: any) => {
          this._refreshing = undefined
          throw err
        })

    this._refreshing = refreshing

    return refreshing
  }


  private async _refreshonce(): Promise<string> {
    const x = this._exchange
    const client = GRANT_CLIENT === x.grant
    const refresh = this._refresh

    // Each named by the option the caller sets it with.
    const slot = this.name === this._target?.feature ? this._target.slot ?? {} : {}
    const path = (id: string | undefined, key: string) =>
      null != id && null != OPTION[id] ? OPTION[id].path : featurePath('secrets', key)
    if (client) {
      const held: [string | undefined, string, string][] = [
        [this._clientid, this._clientnames[0], path(slot.id, 'exchange.clientid')],
        [this._clientsecret, this._clientnames[1], path(slot.secret, 'exchange.clientsecret')],
      ]
      for (const [value, name, at] of held) {
        if (null == value || '' === value) {
          throw new Error(
            "secrets: no client credentials: the provider chain has no '" +
            name + "', and " + at + " is unset")
        }
      }
    }
    else if (null == refresh || "" === refresh) {
      throw new Error(
        "secrets: no refresh token: the provider chain has no '" + this._refreshname +
        ('' !== this._secretname && this._secretname !== this._refreshname ?
          "' or '" + this._secretname : '') +
        "', and " + path(slot.refresh, 'exchange.refresh') + " is unset")
    }

    const rootctx = this._client._rootctx

    const base = String(option(rootctx, OPTION.base) || "").replace(/\/+$/, "")
    const url = '' !== x.url ? x.url : base + "/" + String(x.path).replace(/^\/+/, "")

    const fetch = option(rootctx, OPTION['system.fetch'])

    if ("function" !== typeof fetch) {
      throw new Error("secrets: no fetch implementation for the token exchange")
    }

    const fetchdef = {
      method: x.method,
      headers: client ? {
        "content-type": "application/x-www-form-urlencoded",
        authorization: "Basic " + this._clientpair(),
      } : { "content-type": "application/json" },
      body: client ? this._grantbody() : JSON.stringify({ [x.request]: refresh }),
      // Never followed by the client: a redirect would carry the refresh token on.
      redirect: 'manual',
      // Its own bound: the timeout feature's wrapper is above it.
      signal: AbortSignal.timeout(30000),
    }

    // The SDK transport beneath every wrapper; its GET-only refusal fails the op.
    const send = async (at: string) => {
      const sent: any = await fetcher(this._client._rootctx, at, fetchdef)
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
        "secrets: token exchange failed: " + status + " from " + url)
    }

    const read = "function" === typeof res.json
    const body = read ? await res.json() : res.body
    const token = null == body ? undefined : body[x.response]

    if (!read) {
      await cancelBody(res)
    }

    if ("string" !== typeof token || "" === token) {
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
  _clientpair(this: any): string {
    const pair = Buffer.from(formPart(this._clientid) + ':' + formPart(this._clientsecret))
      .toString("base64")
    this._register(pair)
    return pair
  }


  _grantbody(this: any): string {
    const scope = this._exchange.scope
    return 'grant_type=' + GRANT_CLIENT + ('' === scope ? '' : '&scope=' + formPart(scope))
  }


  async _withRefresh(
    this: any, ctx: any, url: string, fetchdef: any, inner: any
  ): Promise<any> {
    const x = this._exchange
    const max = null == x ? 0 : x.retries

    if (null != bareOf(ctx, url, fetchdef) || !this._authon() || this._owns(ctx, fetchdef)) {
      return inner(ctx, url, fetchdef)
    }

    let attempt = 0

    for (; ;) {
      // The token a refusal is about: another request's refresh may have
      // replaced the one this attempt carries since the auth step.
      const used = this._carries(url, fetchdef, this._replaced) ? this._replaced : this._cred

      const res = await inner(ctx, url, fetchdef)

      if (attempt >= max || !this._spent(res)) {
        return res
      }

      const current = this._cred
      let token: string

      if ('string' === typeof current && '' !== current && current !== used) {
        token = current
      }
      else {
        try {
          token = await this._refreshnow()
        }
        catch (err: any) {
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


  _spent(this: any, res: any): boolean {
    if (null == res || res instanceof Error) {
      return false
    }
    const statuses = this._exchange.statuses
    return statuses.indexOf(res.status) >= 0
  }


  _placename(this: any): string {
    const given = this._lone ? option(this._client._rootctx, OPTION['auth.name']) : undefined
    return "string" === typeof given && "" !== given ? given : this._credname
  }


  // What the request carries where _reauth writes the credential.
  _carried(this: any, url: string, fetchdef: any): string | undefined {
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
  _carries(this: any, url: string, fetchdef: any, token?: string): boolean {
    if (null == token || '' === token) {
      return false
    }
    const copy = { headers: { ...(null == fetchdef ? undefined : fetchdef.headers) } }
    const as = this._carried(this._reauth(url, copy, token), copy)
    return undefined !== as && as === this._carried(url, fetchdef)
  }


  // Where prepareAuth placed the credential the API refused: a header, the
  // query of the URL sent again, or the cookie.
  _reauth(this: any, url: string, fetchdef: any, token: string): string {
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
    headers[name.toLowerCase()] = prefix ? prefix + " " + value : value
    return url
  }


  // Under Basic the token is the user half: prepareAuth's pair.
  _pair(this: any, token: string): string {
    const rootctx = this._client._rootctx
    const pass = heldOption(rootctx, this._target?.slot?.pass)
    const pair = Buffer.from(token + ":" + (null == pass ? "" : pass)).toString("base64")
    this._register(pair)
    return pair
  }
}


export {
  SecretsFeature
}
