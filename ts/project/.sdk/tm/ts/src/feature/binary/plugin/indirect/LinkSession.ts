import type { SessionRead, SessionSaid, SessionState, SourceCursor } from '../../BinarySession'

import { BodyPlan } from '../../../../utility/BinaryUtility'
import { planBody } from '../../../../utility/MakeFetchDefUtility'
import { headerValue, isJsonMedia, jsonText } from '../../../../utility/MediaUtility'
import { opKeys } from '../../../../utility/OpKeyUtility'
import { DERIVED, OPTION, allows, isMap, option } from '../../../../utility/OptionUtility'
import { boundedText } from '../../../../utility/ResultBodyUtility'
import { cancelBody, capabilityForms, sameMatch } from '../../../../utility/TransferUtility'
import {
  DIGEST, PARTS, REFUSAL, TOKEN, conflict, headerMap, sessionPlugin, unfit, whole,
} from '../../BinarySession'
import {
  LinkAt, LinkFact, admit, answered, ask, directAllowed, endOf, failed, headerTexts, hookless,
  noted, parsed,
} from './LinkRequest'


const OCTET_MEDIA = 'application/octet-stream'

// The most that is read of the JSON in a far end's answer.
const ANSWER_MAX = 65536

// What a session that is no more answers a request to end it. A 499 is the
// answer of one that has just been cancelled.
const ENDED = [404, 410, 499]


// A link that opens an upload session, as one call uses it.
type SessionLink = LinkAt & { completes?: Record<string, any>, ends?: { at: number } }

// A session that a slot can take up again. Its URL is a capability, so the
// whole of it is a secret.
type SessionToken = {
  binary$: string
  entity: string
  slot: string
  dialect: string
  match: Record<string, any>
  url: string
  size: number
  offset: number
  sha256?: string
  expires?: string
  completes?: Record<string, any>
}


function invalid(ctx: any, why: string): Error {
  return ctx.error('binary_resume_invalid', 'The resume token does not fit this upload: ' +
    why + '.')
}


// How the upload session that an entity is ends, by the operation that its API has for it.
function ending(ctx: any, token: any): string {
  const { dialect, abort } = ctx.config.entity?.[token?.entity]?.session ?? {}
  return PARTS !== dialect ? 'call its remove() to end it' :
    null == abort ? 'its API has no operation that gives it up' :
      'call its ' + abort.op + '(' + (null == abort.action ? '' : '{ $action: \'' + abort.action + '\' }') +
        ') to give it up'
}


// A slot's own session token; `rather` is what to do with an entity's.
function slotToken(ctx: any, token: any, rather: string): SessionToken {
  if (!isMap(token) || TOKEN !== token.binary$) {
    throw invalid(ctx, 'it is not an upload session\'s')
  }
  if ('string' !== typeof token.slot) {
    throw invalid(ctx, 'it is of an entity that is itself a session: ' + rather)
  }
  return token
}


function tokenUrl(ctx: any, token: SessionToken): URL {
  const url = 'string' === typeof token.url ? parsed(token.url) : undefined
  if (null == url || !['http:', 'https:'].includes(url.protocol)) {
    throw invalid(ctx, 'its URL is not one of http or https')
  }
  if ('' !== url.username || '' !== url.password) {
    throw invalid(ctx, 'its URL holds a user name or a password')
  }
  return url
}


// A token the caller kept, checked against the call that would use it.
function resumed(ctx: any, given: any,
  call: { entity: any, slot: string, dialects: any[] }): SessionToken {
  const token = slotToken(ctx, given, 'give it to that entity\'s resume()')
  const { entity } = call
  if (entity.name !== token.entity || call.slot !== token.slot) {
    throw invalid(ctx, 'it is for another entity or slot')
  }
  if (!call.dialects.includes(token.dialect)) {
    throw invalid(ctx, 0 === call.dialects.length ? 'what it is given to is not written in an ' +
      'upload session' : 'it is for another kind of upload session')
  }
  if (!sameMatch(ctx, token.match, entity.match())) {
    throw invalid(ctx, 'it is for another record')
  }
  if (!whole(token.offset) || !whole(token.size) || token.size < token.offset) {
    throw invalid(ctx, 'it holds no whole offset within a whole size')
  }
  if (null != token.sha256 && !('string' === typeof token.sha256 && DIGEST.test(token.sha256))) {
    throw invalid(ctx, 'it holds a digest that is no SHA-256')
  }
  const url = tokenUrl(ctx, token)
  if (null != entity._url && entity._url !== url.href) {
    throw invalid(ctx, 'it is of a session at another link')
  }
  const end = endOf(token.expires)
  if (null != end && end.at <= Date.now()) {
    ctx.client._binary._dropSession(url.href)
    throw ctx.error('binary_session_expired', 'The upload session ended at ' +
      new Date(end.at).toISOString() + ': open a new one.')
  }
  return { ...token, url: url.href }
}


// The link that a token stands for, with the headers that the model states:
// what an answer stated is no part of a token.
function tokenLink(token: SessionToken, fact: LinkFact, from: URL | undefined): SessionLink {
  return {
    url: new URL(token.url), from, fact, headers: headerTexts(fact.send?.headers),
    completes: isMap(token.completes) ? { ...token.completes } : undefined,
  }
}


// What an upload session's dialect puts on the wire at a URL, by its plugin.
// It is asked for before any request, so that a file which it cannot take opens
// no session. The source is undefined where the call was given up on.
function sessionDialect(feature: any, call: any, fact: LinkFact, source: any, size?: number): any {
  const ctx = call.entity._entctx
  const { name, link } = feature._plugin(call, sessionPlugin(fact.session), 'This upload session')
  const barred = link.barred?.()
  if (null != barred) {
    throw ctx.error('binary_feature_inactive', 'The binary feature\'s ' + name + ' plugin ' +
      barred + '.')
  }
  if (null == source) {
    return link
  }
  const why = 'function' !== typeof source.openAt ?
    'put() sends bytes, a Blob, a string or a source built by client.binary to an upload session.' :
    null == size && true === link.sized ? 'put() needs the size of what it sends to this upload ' +
      'session: give a source that knows it, or the size option.' :
      0 === size && false === link.empty ? 'This upload session takes no empty file.' : undefined
  if (null != why) {
    throw ctx.error('binary_source_refused', why)
  }
  return link
}


// One request at a session's URL, with a transfer record of its own: the call's
// is the whole upload's, and `retry` reads here which request is an append.
async function request(ctx: any, link: LinkAt, asked: { method: string, headers: any },
  source?: any, size?: number): Promise<any> {
  admit(ctx, link, asked.method)
  const append = null != source
  const transfer: Record<string, any> = {
    slot: ctx.transfer?.slot ?? '', direction: 'write', via: 'link', link: link.fact, leg: true,
    append, size, count: 0, attempt: 0,
  }
  const given: Record<string, any> = {
    method: asked.method,
    signal: ctx.ctrl?.signal,
    transfer,
    headers: { ...(append ? { 'content-type': OCTET_MEDIA } : {}), ...link.headers },
  }
  delete given.headers['content-length']
  Object.assign(given.headers, asked.headers)

  let plan: BodyPlan | undefined
  let response: any
  try {
    if (append) {
      plan = new BodyPlan([source], given.headers['content-type'])
      planBody({ transfer, error: (code: string, msg: string) => ctx.error(code, msg) } as any,
        plan, given)
    }
    response = answered(ctx, await ask(ctx, link, given))
  }
  catch (err) {
    throw plan?.failure ?? err
  }
  finally {
    plan?.release().catch(() => undefined)
  }
  noted(ctx, link, response)
  if ('opaqueredirect' === response.type) {
    ctx.result.status = -1
    throw ctx.error('binary_link_failed', 'The upload session was answered by a redirect, which ' +
      'the fetch of this platform hides: what it says of the upload cannot be read.')
  }
  return response
}


// The JSON of an answer as data, or undefined where it holds none, or more than
// is read of one.
async function jsonOf(response: any): Promise<any> {
  const type = headerValue(response.headers, 'content-type')
  if ('' !== type && !isJsonMedia(type)) {
    return undefined
  }
  const text = await boundedText(response, ANSWER_MAX)
  try {
    return JSON.parse(jsonText(text))
  }
  catch (_e) {
    return undefined
  }
}


// A session reached at the URL that an answer hands out. The dialect's plugin
// says what each request is and reads what it is answered.
class LinkWay {
  readonly call = 'put()'
  readonly ctx: any
  readonly signals: boolean
  readonly grain?: number
  readonly most?: number
  readonly empty?: boolean
  // The answer by which the upload is complete, and the JSON that it held.
  last: any
  answer: any
  #feature: any
  #of: any
  #link: SessionLink
  #dialect: any
  #match: Record<string, any>
  #size?: number
  // Whether this call opened the session, and has not asked it a thing yet.
  #opened: boolean
  #ends?: number
  #registered = false

  constructor(feature: any, ctx: any, call: any, link: SessionLink, dialect: any,
    size: number | undefined, token?: SessionToken) {
    this.#feature = feature
    this.ctx = ctx
    this.#of = call
    this.#link = link
    this.#dialect = dialect
    this.#match = token?.match ?? call.entity.match()
    this.#size = size
    this.#opened = null == token
    this.#ends = (null == token ? link.ends : endOf(token.expires))?.at
    this.signals = dialect.signals
    this.grain = dialect.grain
    this.most = dialect.most
    this.empty = dialect.empty
  }

  async offset(): Promise<SessionRead> {
    const { told, err } = await this.#ask('offset', this.#dialect.offset(this.#size))
    if (null != err) {
      throw err
    }
    const { offset, size, limit, complete } = told
    if (null == offset || null === size) {
      throw unfit(this.ctx)
    }
    if (this.#opened && 0 < offset) {
      this.#begun(offset, size ?? this.#size, complete)
    }
    this.#opened = false
    this.#size = this.#size ?? size
    return { offset, size, limit, complete }
  }

  // A session that the API hands out with bytes in it. Nothing shows whose they
  // are, so this file follows them only where the caller resumes it.
  #begun(offset: number, size?: number, complete?: boolean): void {
    if (true === complete || (null != size && size <= offset)) {
      throw conflict(this.ctx, 'held a whole file before this call sent any of its own: ask the ' +
        'API for another session')
    }
    // No token goes without a size, and neither does the upload.
    if (null != size) {
      this.keep({ size, offset }, true)
      throw conflict(this.ctx, 'held ' + offset + ' bytes before this call sent any: give ' +
        'token() as the resume option to go on from there, or end it with client.binary.abort() ' +
        'and ask the API for another')
    }
  }

  async append(cursor: SourceCursor, offset: number, length: number, final: boolean):
    Promise<SessionSaid> {
    const { told, err, after } = await this.#ask('append',
      this.#dialect.append(offset, length, this.#size, final),
      cursor.slice(this.ctx, offset, length))
    // An answer that does not say how far it got is as good as lost.
    return null == err && null === told.offset ? { err: unfit(this.ctx) } :
      { offset: told.offset, complete: told.complete, err, after }
  }

  // The slot's token from now on. It outlives the call, so its URL is masked
  // for as long as the client lives.
  keep({ size, offset, sha256 }: SessionState, begun = false): void {
    const { ctx } = this
    const { url, fact, completes } = this.#link
    if (!this.#registered) {
      this.#registered = true
      for (const form of capabilityForms(ctx, url)) ctx.utility.cleanAdd?.(ctx, form)
    }
    const { entity, slot } = this.#of
    this.#feature._keepSession(entity, slot, {
      binary$: TOKEN, entity: entity.name, slot, dialect: fact.session, match: this.#match,
      url: url.href, size, offset,
      ...(null == sha256 ? {} : { sha256 }),
      ...(null == this.#ends ? {} : { expires: new Date(this.#ends).toISOString() }),
      ...(0 === Object.keys(completes || {}).length ? {} : { completes }),
    }, begun)
  }

  // What an answer says of the session, with its refusal as `err`. A refusal of
  // the SDK's own ends the upload.
  async #ask(phase: string, asked: { method: string, headers: any }, source?: any):
    Promise<{ told: any, err?: any, after?: string }> {
    const { ctx } = this
    const dialect = this.#dialect
    let response: any
    try {
      response = await request(ctx, this.#link, asked, source, this.#size)
    }
    catch (err: any) {
      if (REFUSAL.test(String(err?.code))) {
        throw err
      }
      return { told: {}, err }
    }

    const { status } = response
    const headers = headerMap(response.headers)
    const taken = (200 <= status && status < 300) || true === dialect.partial?.includes(status)
    const record = taken && dialect.bodied ? await jsonOf(response) : undefined
    const told = dialect.told({ phase, status, headers, record, size: this.#size })
    if (!taken) {
      const err = await failed(ctx, response, 'The file could not be written in its upload session')
      return { told, err, after: headers['retry-after'] }
    }
    if (told.complete ?? (null != told.offset && told.offset === this.#size)) {
      this.last = response
      this.answer = dialect.bodied ? record : await jsonOf(response)
    }
    await cancelBody(response)
    this.#ends = endOf(told.expires)?.at ?? this.#ends
    return { told }
  }
}


// The link that a token's session was handed out by, and the point that states
// it. A session has no operation of its own to end it: one that hands it out
// says whether it may be.
function handedBy(ctx: any, token: SessionToken): { fact: LinkFact, point?: any } {
  const ways = Object.entries(ctx.config?.entity?.[token.entity]?.op || {})
    .flatMap(([op, def]: any) => (def.points || []).flatMap((point: any) =>
      (point.links || [])
        .filter((fact: LinkFact) => 'write' === fact.dir && token.slot === fact.slot &&
          token.dialect === fact.session)
        .map((fact: LinkFact) => ({ op, action: point.select?.$action || undefined, fact, point }))))
  if (0 === ways.length) {
    if ('link' !== token.entity || '' !== token.slot || null == sessionPlugin(token.dialect)) {
      throw invalid(ctx, 'it is of no slot that this SDK writes in an upload session')
    }
    directAllowed(ctx)
    return { fact: { url: '', slot: '', dir: 'write', session: token.dialect } }
  }
  const held = ways.find(({ op, action }) =>
    opKeys({ op: { entity: token.entity } } as any, { op, action })
      .some((key) => allows(option(ctx, DERIVED.allowop), key)))
  if (null == held) {
    const { op, action } = ways[0]
    throw ctx.error('point_op_allow', 'Operation "' + op + (null == action ? '' : ':' + action) +
      '" not allowed by SDK option ' + OPTION['allow.op'].path + ' value: "' +
      option(ctx, OPTION['allow.op']) + '"')
  }
  return held
}


// Ends an upload session at its URL, by a request of no operation.
async function abandon(root: any, given: any, ctrl?: any): Promise<void> {
  const feature = root.client._binary
  await hookless(root, ctrl, { slot: '', direction: 'write', count: 0 }, async (ctx: any) => {
    if (false === feature._options.write) {
      throw feature._denied(ctx, 'write')
    }
    const token = slotToken(ctx, given, ending(ctx, given))
    const { fact, point } = handedBy(ctx, token)
    ctx.point = point
    const link = tokenLink({ ...token, url: tokenUrl(ctx, token).href }, fact,
      parsed(String(option(ctx, OPTION.base) ?? '')))
    const dialect = sessionDialect(feature, { entity: { _entctx: ctx } }, fact, undefined)
    const response = await request(ctx, link, dialect.abandon())
    const { status } = response
    if (!(200 <= status && status < 300) && !ENDED.includes(status)) {
      throw await failed(ctx, response, 'The upload session could not be ended')
    }
    await cancelBody(response)
    feature._dropSession(link.url.href)
  })
}


export type { SessionToken }

export {
  LinkWay,
  abandon,
  resumed,
  sessionDialect,
  tokenLink,
}
