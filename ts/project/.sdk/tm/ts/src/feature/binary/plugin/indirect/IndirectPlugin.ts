import type { Context } from '../../../../types'

import { Response } from '../../../../Response'
import { Result } from '../../../../Result'
import {
  BinarySource, BinarySourceBase, BodyPlan, asSource,
} from '../../../../utility/BinaryUtility'
import { setMessage } from '../../../../utility/CleanUtility'
import { bareRequest } from '../../../../utility/FetcherUtility'
import { planBody } from '../../../../utility/MakeFetchDefUtility'
import { abortError, streamBytes } from '../../../../utility/MakeRequestUtility'
import { headerValue, isStream } from '../../../../utility/MediaUtility'
import {
  DERIVED, OPTION, allows, featureOption, isMap, option,
} from '../../../../utility/OptionUtility'
import { apiOrigin } from '../../../../utility/OriginUtility'
import { nameMap } from '../../../../utility/PlainUtility'
import { dropHeaders, ownNames } from '../../../../utility/PrepareHeadersUtility'
import { randomHex } from '../../../../utility/RandomUtility'
import { answerDetail } from '../../../../utility/ResultBodyUtility'
import {
  cancelBody, linkRefusal, numericOption, registerCapability, registerLocation, registerStated,
} from '../../../../utility/TransferUtility'


const ATTEMPTS = 5

// This near its end, a link that has been used, or that a record held, is
// asked for again.
const MARGIN = 60000

// A number this large is a time, in milliseconds or seconds: a smaller one is
// how long the link lasts.
const EPOCH_MS = 1e12
const EPOCH_S = 1e9

// Another link would be answered the same: too large, a wrong range, too often.
const STANDING = [413, 416, 429]

const GONE = [401, 403, 410]

// The methods that move a file, by its direction.
const METHODS: Record<string, string[]> = { read: ['GET'], write: ['PUT', 'POST', 'PATCH'] }

const FORM_FILE = 'file'

// Begins the path of a part that stands in a header of the answer.
const HEADER = 'header:'

// A URL, or a path from the root of its server: any other text is relative to
// the path of the answer that it stands in.
const ROOTED = /^\s*(?:[a-z][a-z0-9+.-]*:)?[/\\]/i

const OCTET_MEDIA = 'application/octet-stream'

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
  fields?: string
  digest?: string
  media?: string
  origins?: string[]
  session?: any
  send?: { method?: string, headers?: Record<string, string>, file?: string }
  complete?: { op: string, action?: string, fields?: Record<string, string> }
}

// The form that a link takes its file in: the fields it states, then the file.
type LinkForm = { fields: Record<string, any>, file: string }

type Link = {
  url: URL
  // The request that answered it, where there was one.
  from?: URL
  relative?: boolean
  fact: LinkFact
  method: string
  headers: Record<string, string>
  form?: LinkForm
  // What the operation that ends a write takes from the link's answer.
  completes?: Record<string, any>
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
  return path.startsWith(HEADER) ?
    headerValue(headers, path.slice(HEADER.length).toLowerCase()) || undefined :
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


// Undefined where the link states no field, and names none for the file.
function formOf(stated: any, named?: string): LinkForm | undefined {
  const file = named || FORM_FILE
  const fields = Object.fromEntries(Object.entries(nameMap(stated) || {})
    .filter(([name, value]) => null != value && file !== name))
  return null == named && 0 === Object.keys(fields).length ? undefined : { fields, file }
}


// When a link ends: at a time, one without an offset taken as UTC, or after
// a number of seconds from now. Undefined where the text is neither, or is a
// time that no Date holds.
function endOf(stated: any): { at: number, lasting: boolean } | undefined {
  const text = String(stated ?? '').trim()
  const count = /^\d+(\.\d+)?$/.test(text) ? Number(text) : undefined
  if (null != count && count < EPOCH_S) {
    return { at: Date.now() + 1000 * count, lasting: true }
  }
  const local = /^(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d(?::\d\d(?:\.\d+)?)?)$/.exec(text)
  const at = new Date(null != count ? (EPOCH_MS <= count ? count : 1000 * count) :
    null == local ? text : local[1] + 'T' + local[2] + 'Z').getTime()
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

  constructor(feature: any, call: any, transfer: Record<string, any>, peek = false) {
    this.#feature = feature
    this.#call = call
    this.#transfer = transfer
    this.#peek = peek
  }


  async run(opts?: any, ctrl?: any): Promise<void> {
    await (this.#call.entity instanceof BinaryLink ? this.#alone(ctrl) : this.#operate(opts, ctrl))
  }


  async write(source: any, opts?: any, ctrl?: any): Promise<void> {
    const transfer = this.#transfer
    transfer.source = await this.#sourceOf(source, opts?.digest, ctrl?.signal)
    transfer.total = transfer.source?.size
    try {
      await this.run(opts, ctrl)
    }
    finally {
      // A stream that no request came to read is let go all the same.
      await transfer.source?.release?.()
    }
  }


  // What a write was handed, checked before a link to it is asked for. Undefined
  // where the call is given up on as its stream is read: its run then says so.
  async #sourceOf(given: any, digest: any, signal: any): Promise<BinarySourceBase | undefined> {
    const ctx = this.#call.entity._entctx
    if (null != digest) {
      throw ctx.error('binary_link_refused', 'The digest option sends a header, and a file sent ' +
        'to a link goes with none but those that the link states.')
    }
    let held = given
    try {
      held = isStream(given) ? await streamBytes(ctx, given, signal) : given
    }
    catch (err) {
      if (true === signal?.aborted) {
        return undefined
      }
      throw err
    }
    const source = asSource(held)
    if (null == source) {
      throw ctx.error('binary_source_refused', 'put() takes bytes, a Blob, a string, a stream or ' +
        'a source built by client.binary.')
    }
    if (source.spent) {
      throw ctx.error('binary_source_spent', 'A stream source is read once, and this one ' +
        'has been: build a new one to send it again.')
    }
    return source
  }


  // The run of the link's own operation, which the leg is a part of.
  async #operate(opts?: any, ctrl?: any): Promise<void> {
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
    const passed: any = { ...(ctrl || {}), transfer }
    await entity[op]({ ...args, ...select }, passed)
    if (this.#writes() && !this.#peek && null == passed.err) {
      await this.#complete(ctrl)
    }
  }


  // The operation that tells the API its bytes have arrived, as any other call
  // of it. The entity takes the answer only where that is its own record.
  async #complete(ctrl: any): Promise<void> {
    const { entity } = this.#call
    const link = this.#link
    if (null == link?.fact.complete) {
      return
    }
    const { op, action } = link.fact.complete
    const ctx = entity._entctx
    const { clone } = entity._utility.struct
    const told = entity.make()
    told._data = clone(entity._data)
    told._match = clone(entity._match)

    const { accept: _accept, explain: _explain, progress: _progress, ...passed } = ctrl || {}
    if (null != passed.headers) {
      passed.headers = { ...nameMap(passed.headers) }
      dropHeaders(passed.headers, [keyHeader(ctx).toLowerCase()])
    }
    await told[op]({ ...(null == action ? {} : { $action: action }), ...link.completes }, passed)

    const field = ctx.config?.entity?.[entity.name]?.id?.field
    const id = entity._data?.[field] ?? entity._match?.[field]
    if (null == passed.err && null != id && String(id) === String(told._data?.[field])) {
      entity._data = told._data
      entity._match = told._match
    }
  }


  // A link the caller gave: no operation, so no hooks, and held by the
  // client's allow options as direct() is.
  async #alone(ctrl?: any): Promise<void> {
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
      if (null != transfer.ifMatch || null != transfer.ifNoneMatch) {
        throw ctx.error('binary_link_refused', 'ifMatch and ifNoneMatch go with the request ' +
          'for a link, and none is asked for here.')
      }
      this.#take(link._link(ctx, this.#call.direction))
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


  #writes(): boolean {
    return 'write' === this.#call.direction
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


  // The URL of the operation's own request, which a link in its answer may be
  // relative to.
  #askedAt(ctx: any): string {
    const { result } = ctx
    ctx.result = new Result({})
    const url = ctx.utility.makeUrl(ctx)
    ctx.result = result
    if (url instanceof Error) {
      throw ctx.error('binary_link_refused', 'The file transfer does not use its link: it is ' +
        'relative to the URL of an answer, and the entity does not hold what that URL is made of.')
    }
    return url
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
      const read = (from: string) => this.#read(ctx, ctx.entity._data, undefined, from)
      const link = read(String(ctx.spec.base))
      // Which answer a record came from is not known: a list's has another URL.
      if (asks && (null == link || link.relative || !fresh(link, ctx.entity._data))) {
        return
      }
      if (null == link) {
        throw this.#missing(ctx)
      }
      this.#take(link.relative ? read(this.#askedAt(ctx))! : link)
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
      if (this.#writes()) {
        await cancelBody(response)
        this.#feature._stored(transfer, response)
        return
      }
      // The reader counts the body it reads as an attempt.
      transfer.attempt = this.#legs - 1
      await transfer.receive(ctx, response)
    }
    finally {
      transfer.leg = false
    }
  }


  // What a read's leg asks of the file, a resume's own part and validator over
  // the call's.
  #asking(over: any = {}): Record<string, string> {
    return this.#writes() ? {} : { ...this.#feature._fileHeaders(this.#transfer), ...over }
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
      const each = (paths: any) => Object.fromEntries(Object.entries(paths || {})
        .map(([name, path]) => [name, stated(path)]).filter(([, value]) => null != value))
      const base = parsed(from)
      const form = this.#writes() ? formOf(stated(fact.fields), fact.send?.file) : undefined
      return {
        url: urlOf(ctx, url, base),
        from: base,
        relative: !ROOTED.test(String(url)),
        fact,
        method: String(stated(fact.method) || fact.send?.method ||
          (!this.#writes() ? 'GET' : null == form ? 'PUT' : 'POST')).toUpperCase(),
        headers: {
          ...headerTexts(fact.send?.headers),
          ...headerTexts('string' === typeof fact.headers ? stated(fact.headers) : each(fact.headers)),
        },
        form,
        completes: each(fact.complete?.fields),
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


  // The answer that carries the file, or takes it, by a new link where one used
  // before is about to end or the far end refuses the one in hand: once each.
  async #fetch(ctx: any, headers: Record<string, string>): Promise<any> {
    const writes = this.#writes()
    if (this.#link!.used && due(this.#link!) && this.#renewable()) {
      await this.#renew(ctx)
    }
    for (let renewed = false; ; renewed = true) {
      const response = await this.#leg(ctx, headers)
      const status = Number(response.status)
      if (200 === status || 206 === status || (writes && 200 <= status && status < 300)) {
        return response
      }
      if (!renewed && 400 <= status && status < 500 && !STANDING.includes(status) &&
        this.#renewable() && (!writes || this.#transfer.source.replayable)) {
        await cancelBody(response)
        await this.#renew(ctx)
        continue
      }
      const detail = ' (' + await answerDetail(ctx, response) + ').'
      throw GONE.includes(status) ?
        ctx.error('binary_link_expired', 'The link to the file is no longer accepted' + detail) :
        ctx.error('binary_link_failed', 'The file could not be ' + (writes ? 'written' : 'read') +
          ' by its link' + detail)
    }
  }


  async #leg(ctx: any, headers: Record<string, string>): Promise<any> {
    const link = this.#link!
    const transfer = this.#transfer
    const { url, fact, from, method } = link
    const writes = this.#writes()
    registerCapability(ctx, url)
    registerStated(ctx, link.headers)
    registerStated(ctx, link.form?.fields)

    const moving = METHODS[this.#call.direction]
    const why = linkRefusal(ctx, from, url) ?? (moving.includes(method) ? undefined :
      'it is for a ' + method + ', and a file is ' + (writes ? 'written' : 'read') + ' with ' +
      moving.join(' or '))
    if (null != why) {
      throw ctx.error('binary_link_refused', 'The file transfer does not use its link: ' + why + '.')
    }
    if (!allows(option(ctx, DERIVED.allowmethod), method)) {
      throw ctx.error('spec_method_allow', 'Method "' + method + '" not allowed by SDK option ' +
        OPTION['allow.method'].path + ' value: "' + option(ctx, OPTION['allow.method']) + '"')
    }

    const signal = ctx.ctrl?.signal
    if (true === signal?.aborted) {
      throw signal.reason
    }

    link.used = true
    this.#legs += 1
    transfer.link = fact
    transfer.leg = true
    ctx.result.status = -1

    let plan: BodyPlan | undefined
    let response: any
    try {
      const sent = { method, signal, transfer, headers: { ...link.headers, ...headers } }
      if (writes) {
        plan = this.#load(ctx, link, sent)
      }
      else {
        transfer.attempt = this.#legs
      }
      response = await this.#feature._ready(ctx, transfer, method, () =>
        apiOrigin(ctx, url.href, fact) ? this.#own(ctx, url, sent) :
          bareRequest(ctx, url.href, sent))
      if (null == response) {
        throw ctx.error('request_no_response', 'response: undefined')
      }
      if (response instanceof Error) {
        throw response
      }
    }
    catch (err) {
      // A source that failed as it was read says why; the transport names itself.
      throw plan?.failure ?? err
    }
    finally {
      plan?.release().catch(() => undefined)
    }
    if (writes && null == plan) {
      transfer.count = transfer.total
    }
    registerLocation(ctx, url.href, response)
    const { status, statusText } = response
    Object.assign(ctx.result, { status, statusText })
    // Without its body, which is the file's.
    ctx.response = new Response({ status, statusText, headers: response.headers })
    return response
  }


  // Puts the file into a write's request, as it is or in the link's form.
  // A source read as it is sent goes by a plan, any other from memory.
  #load(ctx: any, link: Link, sent: any): BodyPlan | undefined {
    const transfer = this.#transfer
    const source = transfer.source
    const { form } = link
    const { headers } = sent
    const media = this.#media(ctx, link.fact)
    let body: any
    if (null == form) {
      headers['content-type'] = headers['content-type'] || source.type || media || OCTET_MEDIA
      body = source instanceof BinarySource ? source.data :
        new BodyPlan([source], headers['content-type'])
    }
    else {
      const encoded = encodeForm(ctx, form, source, media)
      headers['content-type'] = encoded.type
      body = encoded.body
    }
    delete headers['content-length']
    if (body instanceof BodyPlan) {
      planBody(ctx, body, sent)
      return body
    }
    transfer.attempt += 1
    transfer.count = 0
    sent.body = body
    return undefined
  }


  // The type the model declares for the slot, where it is one and no pattern:
  // that of the operation that writes it directly, else the link's.
  #media(ctx: any, fact: LinkFact): string | undefined {
    const { entity, slot, filed } = this.#call
    const direct = (ctx.config?.entity?.[entity.name]?.op?.[filed.op]?.points || [])
      .find((point: any) => 'raw' === point.body?.kind && slot === (point.select?.$action ?? ''))
    return [direct?.body.media, fact.media]
      .find((media) => 'string' === typeof media && '' !== media && !media.includes('*'))
  }


  // A leg at one of the API's origins, with what direct() sends there.
  async #own(ctx: any, url: URL, given: Record<string, any>): Promise<any> {
    const { client, utility } = ctx
    const path = url.pathname + url.search.replace(/[{}]/g, encodeURIComponent)
    const own = utility.makeContext({
      opname: 'direct', ctrl: { headers: ctx.ctrl?.headers, signal: ctx.ctrl?.signal },
    }, client._rootctx)
    own.out.direct = { path, headers: given.headers }
    const sent = utility.prepareHeaders(own)
    dropHeaders(sent, [keyHeader(ctx).toLowerCase()])
    if (!this.#writes() && '' === headerValue(sent, 'accept')) {
      sent.accept = this.#transfer.media
    }
    own.spec = {
      base: url.origin, path, followed: true, method: given.method, params: {}, query: {},
      headers: sent, step: 'start',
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
    dropHeaders(def.headers, Object.keys(given.headers))
    this.#transfer.names = ownNames(own)
    return utility.fetcher(ctx, def.url,
      { ...def, ...given, headers: { ...def.headers, ...given.headers } })
  }
}


// The form that a link takes its file in, by the encoder that the SDK's own
// multipart bodies have.
function encodeForm(ctx: any, form: LinkForm, source: BinarySourceBase, media?: string): any {
  const encode = ctx.utility.codec?.multipart
  if ('function' !== typeof encode) {
    throw ctx.error('body_codec_missing', 'This SDK was generated without a multipart encoder.')
  }
  const fields = [...Object.keys(form.fields).map((name) => ({ name })),
    { name: form.file, binary: true, media }]
  const encoded = encode({
    utility: ctx.utility, point: { body: { kind: 'multipart', fields } },
    error: (code: string, msg: string) => ctx.error(code, msg),
  }, form.fields, { [form.file]: source })
  if (encoded instanceof Error) {
    throw encoded
  }
  return encoded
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
// or a time that is not near. A lifetime counts from an answer long past, and an
// end in a header went with that answer.
function fresh(link: Link, record: any): boolean {
  const { fact: { expires }, ends } = link
  return null != ends ? !ends.lasting && !due(link) :
    !String(expires).startsWith(HEADER) && null == valueAt(expires, record, undefined)
}


function due(link: Link): boolean {
  return null != link.ends && link.ends.at - Date.now() < MARGIN
}


function shown(link: Link): Record<string, any> {
  return {
    url: link.url.href, method: link.method, headers: { ...link.headers },
    ...(null == link.form ? {} : { fields: { ...link.form.fields }, file: link.form.file }),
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
  #ends: number | undefined

  constructor(ctx: Context, url: any, opts: LinkOptions = {}) {
    this.#ctx = (ctx as any).utility.makeContext({ opname: 'direct' }, ctx)
    this.#url = urlOf(this.#ctx, url, parsed(String(option(ctx, OPTION.base) ?? '')))
    this.#opts = { ...opts }
    // A number of seconds counts from here, not from each call.
    this.#ends = endOf(this.#opts.expires)?.at
    registerCapability(this.#ctx, this.#url)
  }

  async bytes(opts?: any, ctrl?: any): Promise<Uint8Array> {
    return this.#feature().bytes(this.#call('read'), opts, ctrl)
  }

  async put(source: any, opts?: any, ctrl?: any): Promise<this> {
    return this.#feature().put(this.#call('write'), source, opts, ctrl)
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
  // The method given is that of a write.
  _link(ctx: any, dir: string): Link {
    const { method, type, headers, digest } = this.#opts
    if (null != this.#ends && this.#ends <= Date.now()) {
      throw ctx.error('binary_link_expired', 'The link to the file ended at ' +
        new Date(this.#ends).toISOString() + '.')
    }
    return {
      url: this.#url,
      from: parsed(String(option(ctx, OPTION.base) ?? '')),
      fact: { url: '', slot: '', dir, media: type },
      method: 'read' === dir ? 'GET' : String(method || 'PUT').toUpperCase(),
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
  read: (feature: any, call: any, opts: any, ctrl: any, transfer: Record<string, any>) =>
    new LinkCall(feature, call, transfer).run(opts, ctrl),
  write: (feature: any, call: any, source: any, opts: any, ctrl: any, transfer: Record<string, any>) =>
    new LinkCall(feature, call, transfer).write(source, opts, ctrl),
  // The link as data; no byte moves.
  show: (feature: any, call: any, opts: any, ctrl: any, transfer: Record<string, any>) =>
    new LinkCall(feature, call, transfer, true).run(opts, ctrl),
}


export {
  BinaryLink,
  binaryIndirect,
}
