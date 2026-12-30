import type { Context } from '../../../../types'

import { Response } from '../../../../Response'
import { Result } from '../../../../Result'
import { setMessage } from '../../../../utility/CleanUtility'
import { bareRequest } from '../../../../utility/FetcherUtility'
import { abortError } from '../../../../utility/MakeRequestUtility'
import { headerValue } from '../../../../utility/MediaUtility'
import {
  DERIVED, OPTION, allows, featureOption, isMap, option,
} from '../../../../utility/OptionUtility'
import { apiOrigin } from '../../../../utility/OriginUtility'
import { nameMap } from '../../../../utility/PlainUtility'
import { dropHeaders } from '../../../../utility/PrepareHeadersUtility'
import { randomHex } from '../../../../utility/RandomUtility'
import { answerDetail } from '../../../../utility/ResultBodyUtility'
import {
  cancelBody, linkRefusal, numericOption, registerCapability, registerLocation, registerStated,
} from '../../../../utility/TransferUtility'


const ATTEMPTS = 5

// A link this near its end is asked for again before it is used.
const MARGIN = 60000

// A number this large is a time, in milliseconds or seconds: a smaller one is
// how long the link lasts.
const EPOCH_MS = 1e12
const EPOCH_S = 1e9

// Another link would be answered the same: too large, a wrong range, too often.
const STANDING = [413, 416, 429]

const GONE = [401, 403, 410]

const HEX: Record<number, string> = { 64: 'sha-256', 128: 'sha-512' }
const BASE64: Record<number, string> = { 43: 'sha-256', 86: 'sha-512' }


// What the model says of a link: where in an answer each of its parts stands.
type LinkFact = {
  url: string
  slot: string
  dir: string
  expires?: string
  method?: string
  headers?: string | Record<string, string>
  digest?: string
  media?: string
  origins?: string[]
  session?: any
  send?: { method?: string, headers?: Record<string, string>, file?: string }
}

type Link = {
  url: URL
  // The request that answered it, where there was one.
  from?: URL
  fact: LinkFact
  method: string
  headers: Record<string, string>
  digest?: { algorithm: string, value: string }
  ends?: { at: number, lasting: boolean }
  used: boolean
}

type LinkOptions = {
  method?: string
  headers?: Record<string, any>
  type?: string
  digest?: string
  expires?: any
}


// The value a part's path names, in an answer's record or among its headers.
function valueAt(path: any, record: any, headers: any): any {
  if ('string' !== typeof path || '' === path) {
    return undefined
  }
  return path.startsWith('header:') ?
    headerValue(headers, path.slice(7).toLowerCase()) || undefined :
    path.split('.').reduce((at: any, name: string) => at?.[name], record)
}


function headerTexts(given: any): Record<string, string> {
  const out: Record<string, string> = {}
  for (const [name, value] of Object.entries(nameMap(given) || {})) {
    if (null != value) {
      out[name.toLowerCase()] = String(value)
    }
  }
  return out
}


// When a link ends: at a time, one without an offset taken as UTC, or after
// a number of seconds from now. Undefined where the text is neither.
function endOf(stated: any): { at: number, lasting: boolean } | undefined {
  const text = String(stated ?? '').trim()
  if (/^\d+(\.\d+)?$/.test(text)) {
    const count = Number(text)
    return EPOCH_S <= count ? { at: EPOCH_MS <= count ? count : 1000 * count, lasting: false } :
      { at: Date.now() + 1000 * count, lasting: true }
  }
  const local = /^(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d(?::\d\d(?:\.\d+)?)?)$/.exec(text)
  const at = Date.parse(null == local ? text : local[1] + 'T' + local[2] + 'Z')
  return Number.isNaN(at) ? undefined : { at, lasting: false }
}


// A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
// Anything else counts as none.
function digestOf(stated: any): { algorithm: string, value: string } | undefined {
  const text = 'string' === typeof stated ? stated.trim() : ''
  const field = /^sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):$/i.exec(text)
  if (null == field && /^[0-9a-f]+$/i.test(text) && null != HEX[text.length]) {
    const bytes = text.match(/../g)!.map((pair) => parseInt(pair, 16))
    return { algorithm: HEX[text.length], value: btoa(String.fromCharCode(...bytes)) }
  }
  const bare = (null == field ? text : field[1]).replace(/=+$/, '')
  const algorithm = /^[A-Za-z0-9+/]+$/.test(bare) ? BASE64[bare.length] : undefined
  if (null == algorithm || (null != field && !text.toLowerCase().startsWith(algorithm))) {
    return undefined
  }
  return { algorithm, value: bare + '='.repeat((4 - bare.length % 4) % 4) }
}


// One call by a link: the operation that hands the link out, and within its
// run the leg, the request at the link's URL.
class LinkCall {
  #feature: any
  #call: any
  #transfer: Record<string, any>
  #peek: boolean
  #link?: Link
  // Whether the link is one the entity's record held before the call.
  #held = false
  #links = 0
  #legs = 0

  constructor(feature: any, call: any, transfer: Record<string, any>, peek: boolean) {
    this.#feature = feature
    this.#call = call
    this.#transfer = transfer
    this.#peek = peek
  }


  // The run of the link's own operation, which the leg is a part of.
  async operate(opts?: any, ctrl?: any): Promise<void> {
    const { entity, op, select, filed } = this.#call
    const args = opts?.args
    if (null != args && !isMap(args)) {
      throw entity._entctx.error('request_args_invalid', 'The args option is a plain object: ' +
        'the fields that the operation which answers the link takes.')
    }
    const transfer = this.#transfer
    transfer.via = 'link'
    transfer.filed = filed
    transfer.held = !this.#asks()
    transfer.linking = (point: any) => 0 < this.#facts(point).length
    transfer.before = (ctx: Context) => this.#before(ctx)
    transfer.answered = (ctx: Context) => this.#answered(ctx)
    transfer.again = (ctx: Context, headers: any) => this.#fetch(ctx, this.#asking(headers))
    await entity[op]({ ...args, ...select }, { ...(ctrl || {}), transfer })
  }


  // A link the caller gave: no operation, so no hooks, and held by the
  // client's allow options as direct() is.
  async alone(ctrl?: any): Promise<void> {
    const transfer = this.#transfer
    const link: BinaryLink = this.#call.entity
    const root = link._entctx.client._rootctx
    if (!allows(option(root, DERIVED.allowop), 'direct')) {
      throw new Error('ProjectNameSDK: direct: operation not allowed by' +
        ' SDK option ' + OPTION['allow.op'].path + ' value: "' +
        option(root, OPTION['allow.op']) + '"')
    }
    const ctx: any = root.utility.makeContext({
      opname: 'direct', ctrl: { ...(ctrl || {}), transfer },
    }, root)
    ctx.result = new Result({})
    transfer.via = 'link'
    transfer.owner = link
    transfer.again = (at: Context, headers: any) => this.#fetch(at, this.#asking(headers))
    try {
      this.#take(link._link(ctx))
      await this.#move(ctx)
      ctx.result.ok = true
    }
    catch (thrown: any) {
      const err = abortError(ctx, thrown)
      const prefix = 'ProjectNameSDK: direct: '
      if (!String(err?.message).startsWith(prefix)) {
        setMessage(err, prefix + err?.message)
      }
      err.status = ctx.result.status
      ctx.ctrl.err = ctx.utility.clean(ctx, err)
      if (false !== ctx.ctrl.throw) {
        throw ctx.ctrl.err
      }
    }
  }


  #plain(): boolean {
    return null == this.#call.select.$action
  }


  // Whether asking again changes nothing at the API: an action hands out
  // links, and a plain load reads.
  #asks(): boolean {
    return !this.#plain() || 'load' === this.#call.op
  }


  // Another link and its leg stay within the attempts a transfer has.
  #renewable(): boolean {
    return this.#asks() &&
      Math.max(this.#links, this.#legs) < numericOption(this.#feature._options.attempts, ATTEMPTS, 1)
  }


  // Before the operation's request: the entity's record may hold the link.
  // Then nothing is asked, and the answer the steps after it read is empty.
  #before(ctx: any): void {
    if (!this.#plain() || null != ctx.out.request) {
      return
    }
    const transfer = this.#transfer
    const asks = this.#asks()
    if (null != transfer.ifMatch || null != transfer.ifNoneMatch) {
      if (!asks) {
        ctx.out.request = ctx.error('binary_link_refused', 'ifMatch and ifNoneMatch go with the ' +
          'request for a link, and this link is one the entity holds already.')
      }
      return
    }
    try {
      const link = this.#read(ctx, ctx.entity._data, undefined, String(ctx.spec.base))
      if (asks && (null == link || !fresh(link, ctx.entity._data))) {
        return
      }
      if (null == link) {
        throw this.#missing(ctx)
      }
      this.#take(link)
      this.#held = true
      ctx.result = new Result({})
      ctx.response = new Response({ status: 200 })
      ctx.out.request = ctx.response
    }
    catch (err) {
      ctx.out.request = err
    }
  }


  async #answered(ctx: any): Promise<void> {
    let kept = false
    try {
      if (!this.#held) {
        this.#take(this.#given(ctx))
      }
      if (this.#peek) {
        this.#transfer.stated = shown(this.#link!)
      }
      else {
        await this.#move(ctx)
        // The answer to a plain load is the entity's record.
        kept = !this.#held && this.#plain() && 'load' === ctx.op.name
      }
    }
    finally {
      if (!kept) {
        const { result } = ctx
        result.body = result.text = result.resdata = result.resmatch = undefined
        ctx.out.result = result
      }
    }
  }


  async #move(ctx: any): Promise<void> {
    const transfer = this.#transfer
    try {
      const response = await this.#fetch(ctx, this.#asking())
      // The reader counts the body it reads as an attempt.
      transfer.attempt = this.#legs - 1
      await transfer.receive(ctx, response)
    }
    finally {
      transfer.leg = false
    }
  }


  // What the leg asks of the file, a resume's own part and validator over the call's.
  #asking(over: any = {}): Record<string, string> {
    return { ...this.#feature._fileHeaders(this.#transfer), ...over }
  }


  // The link in the answer the operation has just had.
  #given(ctx: any): Link {
    const { result, utility } = ctx
    if (300 <= result.status) {
      throw ctx.error('request_status', 'request: ' + result.status + ': ' + result.statusText)
    }
    result.ok = true
    utility.transformResponse(ctx)
    result.ok = false
    const record = Array.isArray(result.resdata) ? result.resdata[0] : result.resdata
    const link = this.#read(ctx, record, result.headers, ctx.out.answerUrl ?? ctx.spec.url)
    if (null == link) {
      throw this.#missing(ctx)
    }
    return link
  }


  // The links a point states for this slot, in this direction.
  #facts(point: any): LinkFact[] {
    const { slot, direction } = this.#call
    return (point?.links || []).filter((fact: LinkFact) =>
      slot === fact.slot && direction === fact.dir && null == fact.session)
  }


  // The first of them that the record holds.
  #read(ctx: any, record: any, headers: any, from: string): Link | undefined {
    for (const fact of this.#facts(ctx.point)) {
      const url = valueAt(fact.url, record, headers)
      if (null == url || '' === url) {
        continue
      }
      const stated = (path: any) => valueAt(path, record, headers)
      const base = parsed(from)
      return {
        url: urlOf(ctx, url, base),
        from: base,
        fact,
        method: String(stated(fact.method) || fact.send?.method || 'GET').toUpperCase(),
        headers: {
          ...headerTexts(fact.send?.headers),
          ...headerTexts('string' === typeof fact.headers ? stated(fact.headers) :
            Object.fromEntries(Object.entries(fact.headers || {})
              .map(([name, path]) => [name, stated(path)]))),
        },
        digest: digestOf(stated(fact.digest)),
        ends: endOf(stated(fact.expires)),
        used: false,
      }
    }
    return undefined
  }


  #missing(ctx: any): Error {
    const { entity, slot, direction, op, select } = this.#call
    const places = this.#facts(ctx.point).map((fact) => fact.url)
    return ctx.error('binary_link_missing', 'The binary slot "' + slot + '" of entity "' +
      entity.name + '" is ' + ('read' === direction ? 'read' : 'written') + ' by a link, and ' +
      (this.#asks() ? 'the answer to ' : 'the record that the entity has from ') + op +
      (null == select.$action ? '' : ' (' + select.$action + ')') + ' holds none at ' +
      (places.join(' or ') || 'the place the model names') + '.')
  }


  #take(link: Link): void {
    this.#links += 1
    this.#link = link
    this.#transfer.media = link.fact.media || '*/*'
    this.#transfer.digest = link.digest
  }


  // Asks the link's operation again, for a link under a key of its own.
  async #renew(ctx: any): Promise<void> {
    const { utility, result } = ctx
    this.#transfer.leg = false
    this.#transfer.link = undefined
    rekey(ctx)
    ctx.out.request = undefined
    ctx.out.request = await utility.makeRequest(ctx)
    // The step that waits on this one holds the call's result.
    ctx.result = Object.assign(result, ctx.result)
    if (ctx.out.request instanceof Error) {
      throw ctx.out.request
    }
    utility.resultBasic(ctx)
    utility.resultHeaders(ctx)
    await utility.resultBody(ctx)
    utility.graphqlErrors(ctx)
    if (null != result.err) {
      throw result.err
    }
    this.#held = false
    this.#take(this.#given(ctx))
  }


  // The answer that carries the file, by a new link where the one in hand is
  // about to end or the far end refuses it: once each.
  async #fetch(ctx: any, headers: Record<string, string>): Promise<any> {
    if (due(this.#link!) && this.#renewable()) {
      await this.#renew(ctx)
    }
    for (let renewed = false; ; renewed = true) {
      const response = await this.#leg(ctx, headers)
      const status = Number(response.status)
      if (200 === status || 206 === status) {
        return response
      }
      if (!renewed && 400 <= status && status < 500 && !STANDING.includes(status) &&
        this.#renewable()) {
        await cancelBody(response)
        await this.#renew(ctx)
        continue
      }
      const detail = ' (' + await answerDetail(ctx, response) + ').'
      throw GONE.includes(status) ?
        ctx.error('binary_link_expired', 'The link to the file is no longer accepted' + detail) :
        ctx.error('binary_link_failed', 'The file could not be read by its link' + detail)
    }
  }


  async #leg(ctx: any, headers: Record<string, string>): Promise<any> {
    const link = this.#link!
    const transfer = this.#transfer
    const { url, fact, from } = link
    registerCapability(ctx, url)
    registerStated(ctx, link.headers)

    const why = linkRefusal(ctx, from, url) ??
      ('GET' === link.method ? undefined : 'it is for a ' + link.method + ', and a file is read with GET')
    if (null != why) {
      throw ctx.error('binary_link_refused', 'The file transfer does not use its link: ' + why + '.')
    }
    if (!allows(option(ctx, DERIVED.allowmethod), 'GET')) {
      throw ctx.error('spec_method_allow', 'Method "GET" not allowed by SDK option ' +
        OPTION['allow.method'].path + ' value: "' + option(ctx, OPTION['allow.method']) + '"')
    }

    const signal = ctx.ctrl?.signal
    if (true === signal?.aborted) {
      throw signal.reason
    }

    link.used = true
    this.#legs += 1
    transfer.attempt = this.#legs
    transfer.link = fact
    transfer.leg = true
    ctx.result.status = -1

    const sent = { ...link.headers, ...headers }
    const response = apiOrigin(ctx, url.href, fact) ? await this.#own(ctx, url, sent) :
      await bareRequest(ctx, url.href,
        { method: 'GET', headers: sent, signal, transfer })
    if (null == response) {
      throw ctx.error('request_no_response', 'response: undefined')
    }
    if (response instanceof Error) {
      throw response
    }
    registerLocation(ctx, url.href, response)
    const { status, statusText } = response
    Object.assign(ctx.result, { status, statusText })
    // Without its body, which is the file's.
    ctx.response = new Response({ status, statusText, headers: response.headers })
    return response
  }


  // A leg at one of the API's origins, with what direct() sends there.
  async #own(ctx: any, url: URL, headers: Record<string, string>): Promise<any> {
    const { client, utility } = ctx
    const path = url.pathname + url.search.replace(/[{}]/g, encodeURIComponent)
    const own = utility.makeContext({
      opname: 'direct', ctrl: { headers: ctx.ctrl?.headers, signal: ctx.ctrl?.signal },
    }, client._rootctx)
    own.out.direct = { path }
    const sent = utility.prepareHeaders(own)
    dropHeaders(sent, [keyHeader(ctx).toLowerCase()])
    if ('' === headerValue(sent, 'accept')) {
      sent.accept = this.#transfer.media
    }
    own.spec = {
      base: url.origin, path, followed: true, method: 'GET', params: {}, query: {}, headers: sent,
      step: 'start',
    }
    await client._secrets?.PreSpec(own)
    const spec = utility.prepareAuth(own)
    if (spec instanceof Error) {
      throw spec
    }
    const def = utility.makeFetchDef(own)
    if (def instanceof Error) {
      throw def
    }
    dropHeaders(def.headers, Object.keys(headers))
    Object.assign(def.headers, headers)
    return utility.fetcher(ctx, def.url, { ...def, transfer: this.#transfer })
  }
}


function parsed(url: string): URL | undefined {
  try {
    return new URL(url)
  }
  catch (_e) {
    return undefined
  }
}


function urlOf(ctx: any, given: any, base?: URL): URL {
  try {
    return new URL(String(given), base)
  }
  catch (_e) {
    throw ctx.error('binary_link_refused', 'The file transfer does not use its link: it is not a URL.')
  }
}


// Whether a link the entity's record held can still be used: it states no end,
// or a time that is not near. A lifetime counts from an answer long past.
function fresh(link: Link, record: any): boolean {
  return null == valueAt(link.fact.expires, record, undefined) ||
    (null != link.ends && !link.ends.lasting && !due(link))
}


// A link just given with its lifetime has all of it left.
function due(link: Link): boolean {
  return null != link.ends && link.ends.at - Date.now() < MARGIN && (link.used || !link.ends.lasting)
}


function shown(link: Link): Record<string, any> {
  return {
    url: link.url.href, method: link.method, headers: { ...link.headers },
    ...(null == link.ends ? {} : { expires: new Date(link.ends.at).toISOString() }),
  }
}


function keyHeader(ctx: any): string {
  return String(featureOption(ctx, 'idempotency', 'header') || 'Idempotency-Key')
}


// A server that honours the first request's key would answer it again, with
// the link that has just been refused.
function rekey(ctx: any): void {
  const name = keyHeader(ctx).toLowerCase()
  const sent = Object.keys(ctx.spec.headers || {}).find((key) => name === key.toLowerCase())
  if (null == sent) {
    return
  }
  ctx.spec.headers = { ...ctx.spec.headers }
  dropHeaders(ctx.spec.headers, [name])
  ctx.client._features.find((feature: any) => 'idempotency' === feature.name)?.PreRequest(ctx)
  if ('' === headerValue(ctx.spec.headers, name)) {
    ctx.spec.headers[sent] = randomHex(12)
  }
}


// A file at a URL the caller holds, with a slot handle's methods. There is no
// operation to ask for another link, so its first refusal fails.
class BinaryLink {
  #ctx: any
  #url: URL
  #opts: LinkOptions

  constructor(ctx: Context, url: any, opts: LinkOptions = {}) {
    this.#ctx = (ctx as any).utility.makeContext({ opname: 'direct' }, ctx)
    this.#url = urlOf(this.#ctx, url, parsed(String(option(ctx, OPTION.base) ?? '')))
    this.#opts = { ...opts }
    registerCapability(this.#ctx, this.#url)
  }

  async bytes(opts?: any, ctrl?: any): Promise<Uint8Array> {
    return this.#feature().bytes(this.#call('read'), opts, ctrl)
  }

  async stream(opts?: any, ctrl?: any): Promise<any> {
    return this.#feature().stream(this.#call('read'), opts, ctrl)
  }

  async open(opts?: any, ctrl?: any): Promise<any> {
    return this.stream(opts, ctrl)
  }

  async pipe(sink: any, opts?: any, ctrl?: any): Promise<this> {
    return this.#feature().pipe(this.#call('read'), sink, opts, ctrl)
  }

  async save(path: string, opts?: any, ctrl?: any): Promise<this> {
    return this.#feature().save(this.#call('read'), path, opts, ctrl)
  }

  async saveInto(dir: string, opts?: any, ctrl?: any): Promise<this> {
    return this.#feature().saveInto(this.#call('read'), dir, opts, ctrl)
  }

  info(): Record<string, any> | undefined {
    return this.#feature().info(this, '')
  }

  token(): Record<string, any> | undefined {
    return this.#feature().token(this, '')
  }

  get name(): string {
    return 'link'
  }

  match(): Record<string, any> {
    return {}
  }

  get _entctx(): any {
    return this.#ctx
  }

  get _url(): string {
    return this.#url.href
  }

  // The link as a call uses it, one past the end its caller stated refused.
  _link(ctx: any): Link {
    const { type, headers, digest, expires } = this.#opts
    const ends = endOf(expires)
    if (null != ends && ends.at <= Date.now()) {
      throw ctx.error('binary_link_expired', 'The link to the file ended at ' +
        new Date(ends.at).toISOString() + '.')
    }
    return {
      url: this.#url,
      from: parsed(String(option(ctx, OPTION.base) ?? '')),
      fact: { url: '', slot: '', dir: 'read', media: type },
      method: 'GET',
      headers: headerTexts(headers),
      digest: digestOf(digest),
      used: false,
    }
  }

  // Never the URL, which is a secret.
  toJSON() {
    return { binary$: 'link' }
  }

  #feature(): any {
    return this.#ctx.client._binary
  }

  #call(direction: string): any {
    return { entity: this, slot: '', op: 'direct', select: {}, direction, filed: {} }
  }
}


const binaryIndirect = {
  name: 'indirect',
  source: (ctx: Context, url: any, opts?: LinkOptions) => new BinaryLink(ctx, url, opts),
  // `peek` reads the link and moves nothing.
  run: (feature: any, call: any, opts: any, ctrl: any, transfer: Record<string, any>, peek = false) => {
    const by = new LinkCall(feature, call, transfer, peek)
    return call.entity instanceof BinaryLink ? by.alone(ctrl) : by.operate(opts, ctrl)
  },
}


export {
  BinaryLink,
  binaryIndirect,
}
