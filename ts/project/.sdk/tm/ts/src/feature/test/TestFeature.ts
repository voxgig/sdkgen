
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { RAW_BODY, headerValue, isStream, readStream } from '../../utility/MediaUtility'
import { bodyFaults, transferOf } from '../../utility/TransferUtility'
import { paramValue } from '../../utility/ParamUtility'
import { bodyForm, sentForm, wireText } from '../../utility/PlainUtility'


const S_NOT_FOUND = 'Not found'

// Where the links that the mock hands out point, and how long one lasts.
const LINK_ORIGIN = 'https://files.test.invalid'
const LINK_LASTS = 3600000


// The `%04x%04x%04x%04x` every other target mints, so the id's shape does not
// depend on which language answered.
function mintId(): string {
  let out = ''
  for (let i = 0; i < 4; i++) {
    out += ((Math.random() * 0x10000) | 0).toString(16).padStart(4, '0')
  }
  return out
}


// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
function declaredIdField(config: any, getpath: any, entityName: string): string | null {
  const field = getpath(config, ['entity', entityName, 'id', 'field'])
  return 'string' === typeof field && '' !== field && 'id' !== field ? field : null
}


function ownIdField(config: any, getpath: any, entityName: string): string {
  return declaredIdField(config, getpath, entityName) ?? routeIdField(config, getpath, entityName)
}


// The keys besides `id` a record is found by: declared field, then route param.
function ownIdFields(config: any, getpath: any, entityName: string): string[] {
  const fields = [ownIdField(config, getpath, entityName), routeIdField(config, getpath, entityName)]
  return fields.filter((f, i) => 'id' !== f && i === fields.indexOf(f))
}


function routeIdField(config: any, getpath: any, entityName: string): string {
  let fallback = ''

  for (const opname of ['load', 'remove', 'update', 'patch']) {
    const points = getpath(config, ['entity', entityName, 'op', opname, 'points']) || []
    const canonical = points.filter((pt: any) =>
      null == (pt && pt.select && pt.select['$action']))
    const use = 0 < canonical.length ? canonical : points
    let best = use[0]
    for (const pt of use) {
      if (null == pt || null == pt.parts || null == best || null == best.parts) continue
      const ptterm = 0 < pt.parts.length && String(pt.parts[pt.parts.length - 1]).startsWith('{')
      const bestterm = 0 < best.parts.length && String(best.parts[best.parts.length - 1]).startsWith('{')
      if (ptterm !== bestterm ? ptterm : pt.parts.length < best.parts.length) best = pt
    }
    const parts: string[] = (best && best.parts) || []
    const lastPart = 0 < parts.length ? String(parts[parts.length - 1]) : ''
    if (lastPart.startsWith('{')) return lastPart.slice(1, -1)

    // No path param at all (or the route ends in a literal, e.g.
    // /orgs/{org}/private-registries/public-key): a single required QUERY
    // param can still be the record's own key (e.g. GET /result?trace_id=).
    // The config omits `reqd` where it is false, so only `true` is required.
    const query = (best && best.args && best.args.query) || []
    const reqdQuery = query.filter((q: any) => true === q.reqd)
    if (1 === reqdQuery.length) return String(reqdQuery[0].name)

    // The last path parameter of a literal-terminal route is remembered as
    // a LAST RESORT, but not returned yet — see below.
    if ('' === fallback) {
      for (let i = parts.length - 1; 0 <= i; i--) {
        const part = String(parts[i])
        if (part.startsWith('{')) {
          fallback = part.slice(1, -1)
          break
        }
      }
    }
  }

  if ('' !== fallback) {
    return fallback
  }

  return 'id'
}


// An id is compared as text: the call or the record may hold it as a number.
function idForms(val: any): any[] {
  const text = wireText(val)
  if (/^[0-9]+$/.test(text)) {
    return [{ '`$LIKE`': '^' + text + '$' }]
  }
  return 'number' === typeof val ? [val, text] : [sentForm(val)]
}


// The record the mock keeps: the request data without `$body`, which only the
// wire carries, and `$action`. What the path names is the text it has there.
function recordOf(ctx: Context): any {
  const out = { ...bodyForm(ctx.reqdata || {}) }
  for (const { name } of ctx.point?.args?.params || []) {
    if (null != out[name]) {
      out[name] = sentForm(ctx.reqdata[name])
    }
  }
  delete out.$body
  delete out.$action
  return out
}


// Merges what a call gives into a stored record. A list takes the stored one's
// place, where struct's merge joins the two item by item.
function takeOver(struct: any, held: any, given: any) {
  const clear = (had: any, sent: any) => {
    for (const [key, val] of struct.items(sent)) {
      const old = struct.getprop(had, key)
      if (struct.islist(val) && struct.islist(old)) {
        struct.setprop(had, key, [])
      }
      else if (struct.ismap(val) && struct.ismap(old)) {
        clear(old, val)
      }
    }
  }
  clear(held, given)
  return struct.merge([held, given])
}


function actionOf(point: any) {
  return point?.select?.$action
}


// The key a list response wraps each record under, where the response
// transform is `["`$EACH`", "body", { "`$MERGE`": "`.<key>`" }]`.
function itemEnvelopeKey(restf: any): string | null {
  if (!Array.isArray(restf) || 3 !== restf.length ||
    '`$EACH`' !== restf[0] || 'body' !== restf[1]) {
    return null
  }
  const merge = restf[2]?.['`$MERGE`']
  const m = 'string' === typeof merge ? merge.match(/^`\.([^.`$]+)`$/) : null
  return null == m ? null : m[1]
}


// A slot's bytes, kept beside the records and never inside one.
type StoredSlot = {
  data: Uint8Array
  type: string
  untyped?: boolean
  etag?: string
  digest?: string
}


// An upload session's bytes as they come in, until the slot has the file.
type HeldUpload = { chunks: Uint8Array[], held: number, complete?: boolean }


const SLOT_CHUNK = 65536


// What a point moves: bytes out of a slot, bytes into one, or a multipart
// body whose binary fields each fill a slot. A raw binary write is a slot's
// when named by its action, or unnamed beside the entity's unnamed read;
// any other is the operation's own body, and a record call like any other.
function slotKind(point: any, opname: string, loads: any[]): 'read' | 'write' | 'parts' | undefined {
  const writes = 'create' === opname || 'update' === opname || 'patch' === opname
  const rawBinary = (side: any) => 'raw' === side?.kind && true === side.binary
  if ('load' === opname && rawBinary(point?.response)) {
    return 'read'
  }
  if (writes && rawBinary(point?.body) && (null != point?.select?.$action ||
    loads.some((load: any) => null == load?.select?.$action && rawBinary(load?.response)))) {
    return 'write'
  }
  if (writes && 'multipart' === point?.body?.kind &&
    (point.body.fields || []).some((field: any) => true === field?.binary)) {
    return 'parts'
  }
  return undefined
}


function pathParams(point: any): string[] {
  return (point?.parts || [])
    .map((part: any) => /^\{([^{}\/]+)\}$/.exec(String(part))?.[1])
    .filter((name: any) => null != name)
}


// A Node Buffer as the client's copy of its options holds it: they are copied as JSON.
function isBufferJson(value: any): boolean {
  return 'Buffer' === value?.type && Array.isArray(value.data)
}


function seedBytes(value: any): Uint8Array {
  if ('string' === typeof value) {
    return new TextEncoder().encode(value)
  }
  if (Array.isArray(value)) {
    return Uint8Array.from(value)
  }
  if (isBufferJson(value)) {
    return Uint8Array.from(value.data)
  }
  if (value instanceof ArrayBuffer) {
    return new Uint8Array(value.slice(0))
  }
  if (ArrayBuffer.isView(value)) {
    return new Uint8Array(value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength))
  }
  return new Uint8Array(0)
}


// The whole request body as bytes, copied: the caller keeps its own buffer.
async function bodyBytes(body: any): Promise<Uint8Array> {
  if (null == body) {
    return new Uint8Array(0)
  }
  if ('undefined' !== typeof Blob && body instanceof Blob) {
    return new Uint8Array(await body.arrayBuffer())
  }
  if (isStream(body)) {
    return readStream(body)
  }
  return seedBytes('string' === typeof body || body instanceof ArrayBuffer ||
    ArrayBuffer.isView(body) ? body : String(body))
}


function latin1(bytes: Uint8Array): string {
  let out = ''
  for (let i = 0; i < bytes.length; i += 8192) {
    out += String.fromCharCode(...bytes.subarray(i, i + 8192))
  }
  return out
}


function base64(bytes: Uint8Array): string {
  return btoa(latin1(bytes))
}


// The parts of a multipart body: name, the declared content type, the bytes.
function multipartParts(bytes: Uint8Array, type: string):
  { name: string, type?: string, data: Uint8Array }[] | undefined {
  const boundary = /boundary=(?:"([^"]+)"|([^;\s]+))/i.exec(type)
  if (null == boundary) {
    return undefined
  }
  const delim = '--' + (boundary[1] ?? boundary[2])
  const text = latin1(bytes)
  const parts: { name: string, type?: string, data: Uint8Array }[] = []

  let at = text.indexOf(delim)
  while (0 <= at) {
    const start = at + delim.length
    if ('--' === text.slice(start, start + 2)) {
      return parts
    }
    const next = text.indexOf('\r\n' + delim, start)
    if (next < 0) {
      return undefined
    }
    const part = text.slice(start + 2, next)
    const split = part.indexOf('\r\n\r\n')
    if (split < 0) {
      return undefined
    }
    const head = part.slice(0, split)
    const name = /^content-disposition:[^\r\n]*;\s*name="([^"]*)"/im.exec(head)?.[1]
    if (null != name) {
      const ctype = /^content-type:\s*([^\r\n]*)$/im.exec(head)?.[1]
      const from = start + 2 + split + 4
      parts.push({ name, type: ctype, data: bytes.slice(from, next) })
    }
    at = next + 2
  }
  return undefined
}


function etagList(header: string): string[] {
  return header.split(',').map((tag) => tag.trim()).filter((tag) => '' !== tag)
}


function weakEq(a: string, b: string): boolean {
  return a.replace(/^W\//, '') === b.replace(/^W\//, '')
}


// The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
function precondition(stored: StoredSlot | undefined, headers: any, read: boolean):
  number | undefined {
  const ifMatch = headerValue(headers, 'if-match').trim()
  if ('' !== ifMatch) {
    if (null == stored ||
      ('*' !== ifMatch && !etagList(ifMatch).some((tag) => tag === stored.etag))) {
      return 412
    }
  }
  const ifNone = headerValue(headers, 'if-none-match').trim()
  if ('' !== ifNone && null != stored &&
    ('*' === ifNone || etagList(ifNone).some((tag) => weakEq(tag, stored.etag as string)))) {
    return read ? 304 : 412
  }
  return undefined
}


// One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`. Anything else is
// ignored, as a server may: the whole answers.
function rangeOf(header: string, size: number): { start: number, end: number } | 'none' | undefined {
  const m = /^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$/i.exec(header)
  if (null == m || ('' === m[1] && '' === m[2])) {
    return undefined
  }
  if ('' === m[1]) {
    const last = Number(m[2])
    return 0 === last || 0 === size ? 'none' : { start: Math.max(0, size - last), end: size - 1 }
  }
  const start = Number(m[1])
  const end = '' === m[2] ? size - 1 : Number(m[2])
  if (size <= start) {
    return 'none'
  }
  return end < start ? undefined : { start, end: Math.min(end, size - 1) }
}


function chunked(data: Uint8Array): ReadableStream<Uint8Array> {
  let at = 0
  return new ReadableStream({
    pull(controller) {
      if (data.length <= at) {
        controller.close()
        return
      }
      controller.enqueue(data.slice(at, at + SLOT_CHUNK))
      at += SLOT_CHUNK
    },
  })
}


function answerHeaders(headers: Record<string, string>) {
  return {
    get(name: string) {
      return headers[String(name).toLowerCase()] ?? null
    },
    forEach(callback: any) {
      Object.keys(headers).forEach((key) => callback(headers[key], key, this))
    },
  }
}


// An answer of bytes: a stream, as a transport that streams gives one.
function bytesAnswer(status: number, statusText: string, headers: Record<string, string>,
  data?: Uint8Array) {
  const stream = null == data ? undefined : chunked(data)
  return {
    status,
    statusText,
    headers: answerHeaders(headers),
    body: stream,
    stream,
    json: async () => undefined,
  }
}


function textAnswer(status: number, statusText: string, text: string) {
  return bytesAnswer(status, statusText, { 'content-type': 'text/plain' }, seedBytes(text))
}


function jsonAnswer(status: number, headers: Record<string, string>, json: any) {
  return {
    status,
    statusText: '',
    headers: answerHeaders({
      ...(undefined === json ? {} : { 'content-type': 'application/json' }), ...headers,
    }),
    body: undefined === json ? undefined : JSON.stringify(json),
    json: async () => json,
  }
}


function joined(chunks: Uint8Array[], size: number): Uint8Array {
  const out = new Uint8Array(size)
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.length
  }
  return out
}


// The key of the slot that a link of the mock's names.
function slotAt(url: URL): string {
  return JSON.stringify(url.pathname.slice(1).split('/').map(decodeURIComponent))
}


// When a link ends, as an answer states it there: how many seconds are left
// where the name says so, else a time, as a number where the field holds one.
function endStated(path: string, type: any, at: number): any {
  if (/(?:in|seconds|ttl)$/i.test(path)) {
    return Math.ceil((at - Date.now()) / 1000)
  }
  return /NUMBER|INTEGER/.test(String(type)) ? Math.floor(at / 1000) : new Date(at).toISOString()
}


function hexOf(bytes: Uint8Array): string {
  return Array.from(bytes).map((b) => b.toString(16).padStart(2, '0')).join('')
}


function describeSlot(stored: StoredSlot): { size: number, type: string, etag?: string } {
  return { size: stored.data.length, type: stored.type, etag: stored.etag }
}


async function digestOf(algo: string, data: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest(algo, data as Uint8Array<ArrayBuffer>))
}


// An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
// match what arrived.
async function digestHolds(header: string, data: Uint8Array): Promise<boolean> {
  for (const [label, algo] of [['sha-256', 'SHA-256'], ['sha-512', 'SHA-512']]) {
    const m = new RegExp('(?:^|,)\\s*' + label + '\\s*=\\s*:([^:]*):', 'i').exec(header)
    if (null != m) {
      return m[1] === base64(await digestOf(algo, data))
    }
  }
  return true
}


class TestFeature extends BaseFeature {
  version = '0.0.1'
  name = 'test'
  active = true

  _client?: ProjectNameSDK
  _options?: any
  _bytes: Map<string, StoredSlot> = new Map()
  // By URL. Null where the session was ended.
  _uploads: Map<string, HeldUpload | null> = new Map()
  _secret = mintId()


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options
    this._bytes = new Map()
    this._uploads = new Map()
    this._seedSlots(this._options.binary)

    const struct = ctx.utility.struct
    const walk = struct.walk
    const size = struct.size
    const setprop = struct.setprop

    const entity = this._options.entity = this._options.entity ?? {}

    this._client._mode = 'test'

    const getpath = struct.getpath

    // Ensure entity ids are correct.
    walk(entity, (k: any, v: any, _parent: any, path: any) => {
      if (2 === size(path)) {
        setprop(v, 'id', k)
        const name = String(path[0])
        const declared = declaredIdField(ctx.config, getpath, name)
        for (const idField of ownIdFields(ctx.config, getpath, name)) {
          // A seed that says what its route's parameter holds keeps it.
          if (declared === idField || null == struct.getprop(v, idField)) {
            setprop(v, idField, k)
          }
        }
      }
      return v
    })

    const self = this

    function testFetcher(ctx: any, fullurl: string, _fetchdef: any) {
      const struct = ctx.utility.struct

      const getprop = struct.getprop
      const clone = struct.clone
      const merge = struct.merge
      const getelem = struct.getelem
      const delprop = struct.delprop
      const getdef = struct.getdef

      function envelope(data: any) {
        const restf = getprop(getprop(ctx.point, 'transform', {}), 'res')
        const itemkey = itemEnvelopeKey(restf)
        if (null != itemkey && Array.isArray(data)) {
          return data.map((item: any) => ({ [itemkey]: item }))
        }
        if (null == data || 'string' !== typeof restf) {
          return data
        }
        const m = restf.match(/^`body\.(.+)`$/)
        if (null == m) {
          return data
        }
        let out: any = data
        const segs = m[1].split('.')
        for (let i = segs.length - 1; 0 <= i; i--) {
          out = { [segs[i]]: out }
        }
        return out
      }

      function respond(status: number, data?: any, res?: any) {
        const payload = envelope(data)
        const out = merge([
          {
            status,
            statusText: 'OK',
            json: async () => payload,
            body: 'not-used',
          },
          getdef(res, {})
        ])

        const headers: any = getprop(out, 'headers', {})

        // JS specific iterator.
        out.headers = {
          forEach(callback: any) {
            Object.keys(headers).forEach((key) => {
              callback(headers[key], key, this)
            })
          }
        }

        return out
      }


      if (String(fullurl).startsWith(LINK_ORIGIN) || true === transferOf(ctx, _fetchdef)?.leg) {
        return self._linkAnswer(ctx, String(fullurl), _fetchdef)
      }

      // What an operation answers, with the links that its point hands out.
      const answer = (data: any) => 0 === (ctx.point?.links || []).length ? respond(200, data) :
        self._linked(ctx, data).then((headers: any) => respond(200, data, { headers }))

      const op = ctx.op
      // A record created for an entity nothing seeded is kept for the next call.
      const entmap = getprop(entity, op.entity) ??
        getprop(setprop(entity, op.entity, {}), op.entity)

      const told = self._partsFar(ctx)?.answer(self, ctx, _fetchdef, respond)
      if (null != told) {
        return told
      }

      const slotkind = slotKind(ctx.point, op.name,
        struct.getpath(ctx.config, ['entity', op.entity, 'op', 'load', 'points']) || [])
      if ('read' === slotkind || 'write' === slotkind) {
        return self._slotAnswer(ctx, op, entmap, _fetchdef, slotkind, respond)
      }

      if ('load' === op.name) {
        const found = self.matching(ctx, op, entmap, ctx.reqmatch)
        const ent = getelem(found, 0)
        if (null == ent) {
          return respond(404, undefined, { statusText: S_NOT_FOUND })
        }
        else {
          delprop(ent, '$KEY')
          const out = clone(ent)
          return answer(out)
        }
      }
      else if ('list' === op.name) {
        const found = self.matching(ctx, op, entmap, ctx.reqmatch)
        if (null == found) {
          return respond(404, undefined, { statusText: S_NOT_FOUND })
        }
        else {
          found.map((ent: any) => delprop(ent, '$KEY'))
          const out = clone(found)
          return answer(out)
        }
      }
      else if ('update' === op.name || 'patch' === op.name) {
        const found = self.matching(ctx, op, entmap, recordOf(ctx))
        const ent = getelem(found, 0)
        if (null == ent) {
          // update miss: 404, never another record
          return respond(404, undefined, { statusText: S_NOT_FOUND })
        }
        else {
          takeOver(struct, ent, recordOf(ctx))
          delprop(ent, '$KEY')
          const out = clone(ent)
          return 'parts' === slotkind ?
            self._partsAnswer(ctx, op.entity, getprop(ent, 'id'), _fetchdef, () => answer(out)) :
            answer(out)
        }
      }
      else if ('remove' === op.name) {
        const found = self.matching(ctx, op, entmap, ctx.reqmatch)
        const ent = getelem(found, 0)
        // Remove only the first matched entity. If nothing matches,
        // succeed as a no-op rather than erroring. An action has an endpoint
        // of its own, which leaves the record.
        if (null != ent && null == actionOf(ctx.point)) {
          delprop(entmap, getprop(ent, 'id'))
        }
        return respond(200)
      }
      else if ('create' === op.name) {
        const args = self.buildArgs(ctx, op, recordOf(ctx))
        let id = sentForm(paramValue(ctx, ctx.point, 'id'))
        if (null == id) {
          id = mintId()
        }

        const held = null == actionOf(ctx.point) ? undefined : getprop(entmap, id)
        const ent = null == held ? clone(recordOf(ctx)) : takeOver(struct, held, recordOf(ctx))
        setprop(ent, 'id', id)

        // A record created during the run needs the same real-key seeding
        // the initial walk gives seed data (see ownIdField above) — without
        // it, only `id` is set, and a load by the entity's own key right
        // after create (recordKey !== 'id') finds nothing.
        for (const idField of ownIdFields(ctx.config, struct.getpath, getprop(op, 'entity'))) {
          if (null == getprop(ent, idField)) {
            setprop(ent, idField, id)
          }
        }

        self._partsFar(ctx)?.opened(self, ctx, ent)
        setprop(entmap, id, ent)
        delprop(ent, '$KEY')
        const out = clone(ent)
        return 'parts' === slotkind ?
          self._partsAnswer(ctx, op.entity, id, _fetchdef, () => answer(out)) :
          answer(out)
      }

      return respond(404, undefined, { statusText: 'Unknown operation' })
    }

    // Network simulation over the mock, when `SDK.test({ net })` asks for it.
    const net = this._options.net
    ctx.utility.fetcher = (null == net) ? testFetcher : this.makeNetsim(net, testFetcher)
  }


  // Wrap a transport with simulated network conditions: latency (fixed or
  // {min,max}), a budget of first-N failures (`failTimes` -> `failStatus`),
  // first-N connection errors (`errorTimes`), or a hard `offline` outage.
  // Counter-driven, so simulations are deterministic across a test.
  makeNetsim(this: any, net: any, inner: any) {
    const self = this
    self._netcalls = 0

    function pickLatency(): number {
      const l = net.latency
      if (null == l) { return 0 }
      if ('number' === typeof l) { return l < 0 ? 0 : l }
      const min = l.min | 0
      const max = null == l.max ? min : l.max | 0
      return max <= min ? min : min + ((max - min) >> 1)
    }

    function sleep(ms: number, signal?: any): Promise<void> {
      if (null == ms || 0 >= ms) { return Promise.resolve() }
      if ('function' === typeof net.sleep) { return self._untilAbort(Promise.resolve(net.sleep(ms)), signal) }
      let timer: any
      return self._untilAbort(new Promise((r) => { timer = setTimeout(r, ms) }), signal,
        () => clearTimeout(timer))
    }

    const faults = bodyFaults(net.body, (ms: number) => sleep(ms))

    return async function netsimFetcher(ctx: any, url: string, fetchdef: any) {
      self._netcalls++
      const call = self._netcalls

      if (true === net.offline) {
        await sleep(pickLatency(), fetchdef?.signal)
        return ctx.error('netsim_offline', 'Simulated network offline (URL was: "' + url + '")')
      }
      if (call <= (net.errorTimes | 0)) {
        await sleep(pickLatency(), fetchdef?.signal)
        return ctx.error('netsim_conn', 'Simulated connection error (call ' + call + ')')
      }
      if (call <= (net.failTimes | 0)) {
        await sleep(pickLatency(), fetchdef?.signal)
        const status = null == net.failStatus ? 503 : net.failStatus
        return {
          status,
          statusText: 'Simulated Failure',
          body: 'not-used',
          json: async () => undefined,
          headers: { forEach(_cb: any) { }, get(_k: string) { return undefined } },
        }
      }
      await sleep(pickLatency(), fetchdef?.signal)
      return faults(ctx, await inner(ctx, url, fetchdef), fetchdef)
    }
  }


  // Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
  // A file at a URL that a caller gave is in none.
  slots(): Record<string, any> {
    const out: Record<string, any> = {}
    for (const [key, stored] of [...this._bytes].filter(([held]) => held.startsWith('['))) {
      const [entity, id, slot] = JSON.parse(key)
      out[entity] = out[entity] || {}
      out[entity][id] = out[entity][id] || {}
      out[entity][id][slot] = describeSlot(stored)
    }
    return out
  }


  _slotKey(entity: string, id: any, slot: string): string {
    return JSON.stringify([String(entity), String(id), String(slot)])
  }


  // `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`, where
  // content is a string (its UTF-8), bytes, or a list of byte values. The
  // entity's unnamed slot is seeded as `$body`. A seed with no type is answered
  // as the type its operation declares. A seeded digest is answered as given,
  // so a test can serve one that does not match.
  _seedSlots(seeds: any) {
    if (null == seeds || 'object' !== typeof seeds) {
      return
    }
    for (const entity of Object.keys(seeds)) {
      for (const id of Object.keys(seeds[entity] || {})) {
        for (const slot of Object.keys(seeds[entity][id] || {})) {
          const seed = seeds[entity][id][slot]
          const plain = null != seed && 'object' === typeof seed && !Array.isArray(seed) &&
            !ArrayBuffer.isView(seed) && !(seed instanceof ArrayBuffer) && !isBufferJson(seed)
          this._bytes.set(this._slotKey(entity, id, RAW_BODY === slot ? '' : slot), {
            data: seedBytes(plain ? seed.data : seed),
            type: plain && 'string' === typeof seed.type ? seed.type : 'application/octet-stream',
            ...(plain && 'string' === typeof seed.type ? {} : { untyped: true }),
            ...(plain && 'string' === typeof seed.digest ? { digest: seed.digest } : {}),
          })
        }
      }
    }
  }


  async _tagged(stored: StoredSlot): Promise<StoredSlot> {
    if (null == stored.etag) {
      const sum = await digestOf('SHA-256', stored.data)
      stored.digest = stored.digest ?? 'sha-256=:' + base64(sum) + ':'
      stored.etag = '"' + hexOf(sum.subarray(0, 16)) + '"'
    }
    return stored
  }


  // The record a slot point names by its path parameters. A point with none
  // names the entity's one record: the first by key, where more are held.
  _slotRecord(ctx: any, op: any, entmap: any): any {
    const struct = ctx.utility.struct
    const names = pathParams(ctx.point)
    let ent: any
    if (0 === names.length) {
      const first = struct.keysof(entmap)[0]
      ent = null == first ? undefined : struct.getprop(entmap, first)
    }
    else {
      const args: Record<string, any> = {}
      for (const name of names) {
        args[name] = paramValue(ctx, ctx.point, name)
      }
      ent = struct.getelem(this.matching(ctx, op, entmap, args), 0)
    }
    if (null != ent) {
      struct.delprop(ent, '$KEY')
    }
    return ent
  }


  async _slotAnswer(ctx: any, op: any, entmap: any, fetchdef: any, way: 'read' | 'write',
    respond: (status: number, data?: any, res?: any) => any): Promise<any> {
    const struct = ctx.utility.struct
    const ent = this._slotRecord(ctx, op, entmap)
    if (null == ent) {
      return respond(404, undefined, { statusText: S_NOT_FOUND })
    }

    const slot = String(struct.getpath(ctx.point, ['select', '$action']) ?? '')
    const key = this._slotKey(op.entity, struct.getprop(ent, 'id'), slot)
    const headers = fetchdef?.headers || {}
    let stored = this._bytes.get(key)
    if (null != stored) {
      await this._tagged(stored)
    }

    if ('write' === way) {
      const data = await bodyBytes(fetchdef?.body)
      if (null != precondition(stored, headers, false)) {
        return respond(412, undefined, { statusText: 'Precondition Failed' })
      }
      if (!(await digestHolds(headerValue(headers, 'repr-digest'), data))) {
        return respond(400, undefined, { statusText: 'Digest Mismatch' })
      }
      stored = await this._tagged({
        data,
        type: headerValue(headers, 'content-type').trim() || 'application/octet-stream',
      })
      this._bytes.set(key, stored)
      this._explainSlot(ctx, stored)
      return respond(200, struct.clone(ent), { headers: { etag: stored.etag } })
    }

    if (null == stored) {
      return respond(404, undefined, { statusText: S_NOT_FOUND })
    }
    return this._readAnswer(ctx, stored, headers, ctx.point?.response?.media)
  }


  // A stored slot, whole or a range of it, as the request's conditions ask.
  _readAnswer(ctx: any, stored: StoredSlot, headers: any, media?: any): any {
    this._explainSlot(ctx, stored)

    const size = stored.data.length
    const type = true === stored.untyped && 'string' === typeof media ? media : stored.type
    const tags: Record<string, string> = {
      etag: stored.etag as string,
      'accept-ranges': 'bytes',
      'repr-digest': stored.digest as string,
    }

    const failed = precondition(stored, headers, true)
    if (412 === failed) {
      return bytesAnswer(412, 'Precondition Failed', {})
    }
    if (304 === failed) {
      return bytesAnswer(304, 'Not Modified', { etag: tags.etag })
    }

    const ifRange = headerValue(headers, 'if-range').trim()
    const range = '' === ifRange || ifRange === stored.etag ?
      rangeOf(headerValue(headers, 'range'), size) : undefined

    if ('none' === range) {
      return bytesAnswer(416, 'Range Not Satisfiable', { 'content-range': 'bytes */' + size })
    }
    if (null != range) {
      return bytesAnswer(206, 'Partial Content', {
        ...tags,
        'content-type': type,
        'content-length': String(range.end - range.start + 1),
        'content-range': 'bytes ' + range.start + '-' + range.end + '/' + size,
      }, stored.data.slice(range.start, range.end + 1))
    }
    return bytesAnswer(200, 'OK', {
      ...tags,
      'content-type': type,
      'content-length': String(size),
    }, stored.data)
  }


  // The far end of uploads in parts, where this SDK has their plugin.
  _partsFar(ctx: any): any {
    return ctx.client?._binary?._plugins['session-parts']?.far
  }


  // Puts a link into the record, or its headers, for each slot the point names,
  // and with one to write by what its form and its completion take. An action's
  // is always new. Any other record keeps the one it states, and has none for
  // a slot that holds nothing to read.
  async _linked(ctx: any, answer: any): Promise<Record<string, string>> {
    const { getpath, getprop, setpath } = ctx.utility.struct
    const headers: Record<string, string> = {}
    for (const record of [answer].flat()) {
      for (const { url, slot, dir, expires, session, fields, complete } of ctx.point.links) {
        const key = this._slotKey(ctx.op.entity, getprop(record, 'id'), slot)
        const opens = null != session
        if ((opens && ('write' !== dir || null == ctx.client._binary?._spoken(session))) ||
          (null == actionOf(ctx.point) &&
            (null != getpath(record, url) || ('read' === dir && !this._bytes.has(key))))) {
          continue
        }
        const at = Date.now() + LINK_LASTS
        const put = (path: string, value: any) => path.startsWith('header:') ?
          headers[path.slice(7).toLowerCase()] = String(value) : setpath(record, path, value)
        put(url, await this._minted(key, session ?? dir, at, opens ? mintId() : ''))
        if (null != expires) {
          const type = getpath(ctx.config, ['entity', ctx.op.entity, 'fields'])
            ?.find((field: any) => expires === field.name)?.type
          put(expires, endStated(expires, type, at))
        }
        if (null != fields) {
          put(fields, { key: mintId() })
        }
        for (const path of Object.values<string>(complete?.fields || {})) {
          if (null == getpath(record, path)) {
            put(path, mintId())
          }
        }
      }
    }
    return headers
  }


  // The link to a slot, for a direction or a kind of upload session, until a
  // time: signed, as storage signs one. Each session has a name of its own.
  async _minted(key: string, use: string, at: number, upload: string): Promise<string> {
    const path = '/' + JSON.parse(key).map(encodeURIComponent).join('/')
    const sum = await digestOf('SHA-256', seedBytes([this._secret, use, path, at, upload].join(' ')))
    return LINK_ORIGIN + path + '?' + ('' === upload ? '' : 'upload=' + upload + '&') +
      'expires=' + at + '&signature=' + hexOf(sum.subarray(0, 16))
  }


  // What storage beside the API answers at a link: a minted one for the slot
  // it was signed for, one that an answer held for the slot of its call, and
  // one that the caller gave for what was put there.
  async _linkAnswer(ctx: any, url: string, fetchdef: any): Promise<any> {
    const { link: fact, size } = transferOf(ctx, fetchdef) ?? {}
    if (null != fact?.session) {
      return this._sessionAnswer(ctx, url, fetchdef, fact.session, size)
    }
    const writes = 'GET' !== (fetchdef?.method ?? 'GET')
    let key = null == ctx.entity ? url :
      this._slotKey(ctx.op.entity, (ctx.result?.resdata ?? ctx.entity._data)?.id, fact?.slot)
    if (url.startsWith(LINK_ORIGIN)) {
      const at = new URL(url)
      const ends = Number(at.searchParams.get('expires'))
      key = slotAt(at)
      if (url !== await this._minted(key, writes ? 'write' : 'read', ends, '')) {
        return textAnswer(403, 'Forbidden', 'The signature does not match.')
      }
      if (ends <= Date.now()) {
        return textAnswer(403, 'Forbidden', 'The link has expired.')
      }
    }
    if (writes) {
      return this._linkTakes(ctx, key, fact?.send?.file, fetchdef)
    }
    const stored = this._bytes.get(key)
    return null == stored ? textAnswer(404, S_NOT_FOUND, 'The link names no file.') :
      this._readAnswer(ctx, await this._tagged(stored), fetchdef?.headers || {}, fact?.media)
  }


  // What the far end of an upload session answers, at a URL that the mock handed
  // out for one: the plugin of its dialect reads the request and words the answer.
  // The slot gets its file once the whole size is here.
  async _sessionAnswer(ctx: any, url: string, fetchdef: any, dialect: string, size?: number):
    Promise<any> {
    const { signals, far } = ctx.client._binary._spoken(dialect)
    const at = new URL(url)
    const ends = Number(at.searchParams.get('expires'))
    const named = at.searchParams.get('upload')
    const upload = this._uploads.has(url) ? this._uploads.get(url) : { chunks: [], held: 0 }
    if (null == upload || !named || !url.startsWith(LINK_ORIGIN) || ends <= Date.now() ||
      url !== await this._minted(slotAt(at), dialect, ends, named)) {
      return textAnswer(404, S_NOT_FOUND, 'The URL names no upload session.')
    }

    const key = slotAt(at)
    const { phase, offset } = far.asked(String(fetchdef.method), fetchdef.headers)
    this._uploads.set(url, 'abandon' === phase ? null : upload)
    if ('append' === phase && !upload.complete) {
      const data = await bodyBytes(fetchdef.body)
      if (offset !== upload.held) {
        return textAnswer(409, 'Conflict', 'The session holds ' + upload.held + ' bytes.')
      }
      upload.chunks.push(data)
      upload.held += data.length
    }
    if (!upload.complete && size === upload.held && ('append' === phase || !signals)) {
      upload.complete = true
      this._bytes.set(key, await this._tagged({
        data: joined(upload.chunks, size), type: 'application/octet-stream', untyped: true,
      }))
      upload.chunks = []
    }

    const [entity, id] = JSON.parse(key)
    const { status, headers, json } = far.answer({
      phase, offset: upload.held, size, complete: true === upload.complete,
      expires: new Date(ends).toISOString(),
      record: ctx.utility.struct.clone(this._options.entity[entity]?.[id]),
    })
    return jsonAnswer(status, headers || {}, json)
  }


  // The file that a write carries: its body, or that part of a form.
  async _fileSent(fetchdef: any, field?: string): Promise<{ data: Uint8Array, type?: string } | undefined> {
    const sent = headerValue(fetchdef.headers, 'content-type').trim()
    const body = await bodyBytes(fetchdef.body)
    return !/^multipart\/form-data/i.test(sent) ? { data: body, type: sent } :
      multipartParts(body, sent)?.find((part) => (field || 'file') === part.name)
  }


  // Keeps the file that a write at a link carries, or the part of one.
  async _linkTakes(ctx: any, key: string, field: string | undefined, fetchdef: any): Promise<any> {
    const file = await this._fileSent(fetchdef, field)
    if (null == file) {
      return textAnswer(400, 'Bad Request', 'The form holds no file.')
    }
    const stored = await this._tagged({
      data: file.data, type: file.type || 'application/octet-stream',
    })
    const headers = await this._partsFar(ctx)?.takes(this, ctx, stored)
    if (null == headers) {
      this._bytes.set(key, stored)
    }
    return bytesAnswer(200, 'OK', { etag: stored.etag as string, ...headers })
  }


  // A multipart write fills a slot per binary field, named for the field.
  async _partsAnswer(ctx: any, entity: string, id: any, fetchdef: any, answer: () => any):
    Promise<any> {
    const binary = (ctx.point?.body?.fields || [])
      .filter((field: any) => true === field?.binary).map((field: any) => field.name)
    const parts = multipartParts(await bodyBytes(fetchdef?.body),
      headerValue(fetchdef?.headers, 'content-type'))
    if (null == parts) {
      return {
        status: 400, statusText: 'Bad Request', body: 'not-used', json: async () => undefined,
        headers: answerHeaders({}),
      }
    }
    for (const part of parts) {
      if (binary.includes(part.name)) {
        this._bytes.set(this._slotKey(entity, id, part.name), await this._tagged({
          data: part.data,
          type: part.type || 'application/octet-stream',
        }))
      }
    }
    return answer()
  }


  _explainSlot(ctx: any, stored: StoredSlot) {
    if (ctx.ctrl?.explain) {
      ctx.ctrl.explain.test = { ...(ctx.ctrl.explain.test || {}), slot: describeSlot(stored) }
    }
  }


  // The stored records a call means. The route it took may ask for more than
  // the one buildArgs reads, or take it from the entity. Most seeds name no
  // parent, so that rules out only a record that holds another value.
  matching(ctx: any, op: any, entmap: any, args: any): any[] {
    const struct = ctx.utility.struct
    const getprop = struct.getprop
    const getpath = struct.getpath
    const point = ctx.point

    const found = struct.select(entmap, this.buildArgs(ctx, op, args))
    if (null == point || null != getpath(point, ['select', '$action'])) {
      return found
    }

    const needs: any[] = []
    for (const kind of ['params', 'query']) {
      for (const arg of getpath(point, ['args', kind]) || []) {
        const val = 'query' === kind ? getprop(args, arg.name) : paramValue(ctx, point, arg.name)
        if (true === arg.reqd && 'id' !== arg.name && null != val) {
          needs.push([arg.name, wireText(val)])
        }
      }
    }

    const idfrom = getpath(ctx.config, ['entity', op.entity, 'id', 'from'])
    return found.filter((ent: any) => needs.every(([name, val]) => {
      const held = [getprop(ent, name), getpath(ent, getprop(idfrom, name))]
        .filter((one) => null != one && !struct.isnode(one))
        .map((one) => wireText(one))
      return 0 === held.length || held.includes(val)
    }))
  }


  buildArgs(ctx: any, op: any, args: any): any {
    const struct = ctx.utility.struct

    const getprop = struct.getprop
    const keysof = struct.keysof
    const getpath = struct.getpath
    const getelem = struct.getelem
    const select = struct.select
    const transform = struct.transform
    const clone = struct.clone

    const opname = getprop(op, 'name')
    const every = getpath(ctx.config, [
      'entity', getprop(ctx.entity, 'name'), 'op', opname, 'points']) || []
    const plain = every.filter((pt: any) => null == actionOf(pt))
    const points = 0 < plain.length ? plain : every

    // Pick the entity's own endpoint, not a cross-reference from another
    // resource that also returns it — the same rule makePoint falls back to,
    // so the seed-data query is built from the endpoint the request will
    // actually be sent to: a terminal `{id}` marks a record route, and
    // failing that the shallower path wins.
    const isterm = (pt: any) => {
      const parts = pt.parts
      const last = 0 < parts.length ? parts[parts.length - 1] : ''
      return 'string' === typeof last && 0 === last.indexOf('{')
    }

    let point = getelem(points, 0)
    for (let i = 1; i < points.length; i++) {
      const cand = getelem(points, i)
      if (isterm(cand) !== isterm(point) ? isterm(cand) :
        cand.parts.length < point.parts.length) {
        point = cand
      }
    }

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    // select marks each child it reads, and the point is the shared config's.
    const reqdParams = transform(
      select(clone(getpath(point, ['args', 'params'])), { reqd: true }),
      ['`$EACH`', '', '`$KEY.name`']
    )
    const reqdQuery = transform(
      select(clone(getpath(point, ['args', 'query'])), { reqd: true }),
      ['`$EACH`', '', '`$KEY.name`']
    )
    const reqd = [...(reqdParams || []), ...(reqdQuery || [])]

    const qand: any[] = []
    const q = { '`$AND`': qand }

    const idfrom = getpath(ctx.config, [
      'entity', getprop(ctx.entity, 'name'), 'id', 'from']) || {}

    const nest = (path: string, value: any) => {
      const keys = String(path).split('.')
      let out: any = value
      for (let i = keys.length - 1; 0 <= i; i--) {
        out = { [keys[i]]: out }
      }
      return out
    }

    const match = ctx.match || {}
    const data = ctx.data || {}
    const names: any[] = [...keysof(args)]

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if (null == getprop(args, 'id')) {
      const parts = getpath(ctx.config, ['entity', getprop(ctx.entity, 'name'), 'id', 'parts']) ||
        ('list' === opname ? [] : ['id'])
      for (const part of parts) {
        const pname = String(part)
        if (!names.includes(pname) &&
          (null != getprop(match, pname) || null != getprop(data, pname))) {
          names.push(pname)
        }
      }
    }

    for (let k of names) {
      if ('id' === k || reqd.includes(k)) {
        const v = paramValue(ctx, ctx.point, k)
        const ka = getprop(op.alias, k)

        const kf = getprop(idfrom, k)

        let qor: any = []
        for (const form of idForms(v)) {
          qor.push({ [k]: form })
          if (null != ka) {
            qor.push({ [ka]: form })
          }

          // An ALTERNATIVE, never a replacement: the parameter name still
          // matches a record that happens to carry it flat, so a seed written
          // either way is found. `$OR` is what makes that safe.
          if (null != kf && k !== kf) {
            qor.push(nest(kf, form))
          }
        }

        qor = { '`$OR`': qor }

        qand.push(qor)
      }
    }

    if (ctx.ctrl.explain) {
      ctx.ctrl.explain.test = { query: q }
    }

    return q
  }
}


export {
  TestFeature,
  ownIdField,
  ownIdFields,
  mintId,
}



