
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { headerValue, isJsonMedia, jsonText } from '../../utility/MediaUtility'
import { bareOf } from '../../utility/OriginUtility'
import { headerText } from '../../utility/PlainUtility'
import { copyValue, hasBody } from '../../utility/ResultBodyUtility'
import { jsonify } from '../../utility/StructUtility'
import { cancelBody } from '../../utility/TransferUtility'


class CacheFeature extends BaseFeature {
  version = '0.0.1'
  name = 'cache'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}
  _store: Map<string, any> = new Map()
  _size = 0
  _key?: Promise<any>


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active

    if (!this.active) {
      return
    }

    this._store = new Map()
    this._size = 0
    this._key = cacheKey()

    const self = this
    const utility = ctx.utility
    const inner = utility.fetcher

    // A request to another origin is not the API's to keep.
    utility.fetcher = async function (ctx2: any, url: string, fetchdef: any) {
      return null != bareOf(ctx2, url, fetchdef) ? inner(ctx2, url, fetchdef) :
        self._through(ctx2, url, fetchdef, inner)
    }
  }


  async _through(this: any, ctx: any, url: string, fetchdef: any, inner: any): Promise<any> {
    const method = ((fetchdef && fetchdef.method) || 'GET').toUpperCase()
    const methods = this._options.methods || ['GET']

    if (methods.indexOf(method) < 0) {
      if (SAFE_METHODS.indexOf(method) >= 0) {
        return inner(ctx, url, fetchdef)
      }
      try {
        return await inner(ctx, url, fetchdef)
      }
      finally {
        this._invalidate(url)
      }
    }

    // A link to a file is good for a while, and may be good once: a stored one
    // would answer the call that asks for a fresh one.
    if (null != ctx?.point?.links) {
      this._track('bypass')
      return inner(ctx, url, fetchdef)
    }

    const key = method + ' ' + url + ' ' + await this._digest(ctx, fetchdef && fetchdef.headers)
    const now = this._now()
    const hit = this._store.get(key)

    if (null != hit && hit.expiry > now) {
      this._track('hit')
      return this._replay(hit.snapshot)
    }
    this._drop(key)

    const res = await inner(ctx, url, fetchdef)

    // A body that declares another type than JSON passes by, unread.
    if (this._cacheable(res) && !this._json(res)) {
      this._track('bypass')
      return res
    }

    if (this._cacheable(res)) {
      const { snapshot, data } = await this._snapshot(res)

      // A body that is not JSON is not stored, and the replay hands its text
      // on: the operation reports it as it would without the cache.
      if (snapshot.failed) {
        this._track('bypass')
        return this._replay(snapshot)
      }

      const ttl = cacheLifetime(snapshot.headers,
        null == this._options.ttl ? 5000 : this._options.ttl)
      const size = (snapshot.reads ? snapshot.text : jsonify(snapshot.data, { indent: 0 })).length
      if (ttl <= 0 || this._sizeMax() < size) {
        this._track('bypass')
        return this._replay(snapshot, data)
      }

      this._put(key, { expiry: now + ttl, scope: urlScope(url), size, snapshot })
      this._track('miss')
      return this._replay(snapshot, data)
    }

    this._track('bypass')
    return res
  }


  // A header that a feature writes anew for each call is no part of the request.
  async _digest(this: any, ctx: any, headers: any): Promise<string> {
    const subtle = globalThis.crypto.subtle
    const mac = await subtle.sign('HMAC', await this._key,
      new TextEncoder().encode(headerLines(headers, ctx?.out?.percall || [])))
    return Array.from(new Uint8Array(mac), (b: number) => b.toString(16).padStart(2, '0')).join('')
  }


  _invalidate(this: any, url: string) {
    const path = urlScope(url)
    const collection = urlParent(path)
    for (const [key, entry] of this._store) {
      if (scopeUnder(entry.scope, path) || entry.scope === collection) {
        this._drop(key)
      }
    }
  }


  // An answer that says when to ask again is none for the request that does.
  _cacheable(this: any, res: any): boolean {
    if (null == res || res instanceof Error) {
      return false
    }
    const status = res.status
    return 'number' === typeof status && status >= 200 && status < 300 &&
      (202 !== status || '' === headerValue(res.headers, 'retry-after'))
  }


  _json(this: any, res: any): boolean {
    const type = headerValue(res.headers, 'content-type')
    return '' === type || isJsonMedia(type)
  }


  // An entry keeps one form of the body: its text where the transport offers
  // it, else a copy of the values it handed over. The body beside it is this
  // answer's own.
  async _snapshot(this: any, res: any): Promise<any> {
    const reads = 'function' === typeof res.text
    let data: any = undefined
    let text: any = undefined
    let unread: any = undefined
    let failed = false
    if (reads) {
      try {
        text = await res.text()
        data = parseBody(text)
      }
      catch (err: any) {
        // Unread, or not JSON: the replay's text() hands the same failure on.
        failed = true
        unread = null == text ? err : undefined
      }
    }
    else if ('function' === typeof res.json && hasBody(res)) {
      try {
        data = await res.json()
      }
      catch (err: any) {
        failed = true
        unread = err
      }
    }
    else {
      await cancelBody(res)
    }
    const headers: any = {}
    if (res.headers && 'function' === typeof res.headers.forEach) {
      res.headers.forEach((v: any, k: any) => headers[k] = v)
    }
    const snapshot = {
      status: res.status, statusText: res.statusText, headers, reads, text, unread, failed,
      url: res.url, body: null === res.body ? null : 'not-used',
      data: reads ? undefined : copyValue(data),
    }
    return { snapshot, data: reads ? data : copyValue(data) }
  }


  // A body of one answer's own.
  _body(this: any, snapshot: any): any {
    return snapshot.failed ? undefined :
      snapshot.reads ? parseBody(snapshot.text) : copyValue(snapshot.data)
  }


  // Each json of one answer gives the same body: the one parsed already, or
  // one made of the entry when first asked for. An operation reads the text,
  // and takes the body parsed already unless a json gave it away.
  _replay(this: any, snapshot: any, data?: any): any {
    const headers = snapshot.headers || {}
    let given = false
    const read = () => {
      if (null != snapshot.unread) {
        throw snapshot.unread
      }
      return snapshot
    }
    const parsed = () => {
      const body = given ? undefined : data
      data = given ? data : undefined
      return body
    }
    return {
      status: snapshot.status,
      statusText: snapshot.statusText,
      // Where the answer came from, which the cost feature checks before it reads a price.
      ...('string' === typeof snapshot.url ? { url: snapshot.url } : {}),
      body: snapshot.body,
      json: async () => {
        given = true
        return data ??= this._body(read())
      },
      ...(!snapshot.reads ? {} : { text: Object.assign(async () => read().text, { parsed }) }),
      headers: {
        get(key: string) { return headers[String(key).toLowerCase()] },
        forEach(callback: any) {
          Object.keys(headers).forEach((k) => callback(headers[k], k, this))
        },
      },
    }
  }


  _put(this: any, key: string, entry: any) {
    this._drop(key)
    const max = null == this._options.max ? 256 : this._options.max
    while (0 < this._store.size &&
      (max <= this._store.size || this._sizeMax() < this._size + entry.size)) {
      this._drop(this._store.keys().next().value)
    }
    this._store.set(key, entry)
    this._size += entry.size
  }


  _drop(this: any, key: string) {
    const entry = this._store.get(key)
    if (null != entry) {
      this._store.delete(key)
      this._size -= entry.size
    }
  }


  // No text where the store may hold no entry.
  _sizeMax(this: any): number {
    return (this._options.max ?? 256) < 1 ? -1 : this._options.size?.max ?? 33554432
  }


  _now(this: any): number {
    const now = this._options.now
    if ('function' === typeof now) {
      return now()
    }
    return Date.now()
  }


  _track(this: any, kind: string) {
    const client: any = this._client
    if (null == client._cache) {
      client._cache = { hit: 0, miss: 0, bypass: 0 }
    }
    client._cache[kind]++
  }
}


const SAFE_METHODS = ['GET', 'HEAD']

const UNSTORED = ['no-store', 'private', 'no-cache']


// A fresh random secret per client: the key holds a digest of the headers,
// never a header value.
function cacheKey(): Promise<any> {
  const crypto = globalThis.crypto
  return crypto.subtle.importKey('raw', crypto.getRandomValues(new Uint8Array(32)),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'])
}


function headerLines(headers: any, percall: string[]): string {
  const pairs: string[][] = []
  for (const name of Object.keys(headers || {})) {
    if (null != headers[name] && !percall.includes(name)) {
      pairs.push([name.toLowerCase(), headerText(name, headers[name])])
    }
  }
  pairs.sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0)
  return pairs.map((p) => p[0] + ':' + p[1] + '\n').join('')
}


// The configured ttl, capped by the response's Cache-Control; zero when the
// response may not be stored.
function cacheLifetime(headers: Record<string, any>, ttl: number): number {
  let control = ''
  for (const name of Object.keys(headers || {})) {
    if ('cache-control' === name.toLowerCase()) {
      control = String(headers[name])
    }
  }
  let life = ttl
  for (const part of control.toLowerCase().split(',')) {
    const directive = part.trim()
    if (UNSTORED.indexOf(directive) >= 0) {
      return 0
    }
    const age = directive.match(/^max-age\s*=\s*"?(\d+)"?$/)
    if (null != age) {
      life = Math.min(life, Number(age[1]) * 1000)
    }
  }
  return life
}


function parseBody(text: string): any {
  return '' === text.trim() ? undefined : JSON.parse(jsonText(text))
}


function urlScope(url: string): string {
  let scope = String(url).split(/[?#]/)[0]
  while (scope.endsWith('/')) {
    scope = scope.slice(0, -1)
  }
  return scope
}


function urlParent(scope: string): string {
  const scheme = scope.indexOf('://')
  const root = scheme < 0 ? 0 : scope.indexOf('/', scheme + 3)
  if (root < 0) {
    return scope
  }
  const cut = scope.lastIndexOf('/')
  return scope.slice(0, cut < root ? root : cut)
}


function scopeUnder(scope: string, prefix: string): boolean {
  return scope === prefix || scope.startsWith(prefix + '/')
}


export {
  CacheFeature
}
