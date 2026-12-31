
const { Response } = require('../../../../Response')
const { Result } = require('../../../../Result')
const {
  BinarySource, BinarySourceBase, BodyPlan, asSource,
} = require('../../../../utility/BinaryUtility')
const { planBody } = require('../../../../utility/MakeFetchDefUtility')
const { streamBytes } = require('../../../../utility/MakeRequestUtility')
const { headerValue, isStream } = require('../../../../utility/MediaUtility')
const { OPTION, isMap, option } = require('../../../../utility/OptionUtility')
const { nameMap } = require('../../../../utility/PlainUtility')
const { dropHeaders } = require('../../../../utility/PrepareHeadersUtility')
const { randomHex } = require('../../../../utility/RandomUtility')
const { cancelBody, numericOption, registerCapability } = require('../../../../utility/TransferUtility')
const { sessionPlugin, whole } = require('../../BinarySession')
const {
  admit, answered, ask, directAllowed, endOf, failed, headerTexts, hookless, keyHeader, noted,
  parsed,
} = require('./LinkRequest')
const { LinkWay, abandon, resumed, sessionDialect, tokenLink } = require('./LinkSession')


const ATTEMPTS = 5

// This near its end, a link that has been used, or that a record held, is
// asked for again.
const MARGIN = 60000

// Another link would be answered the same: too large, a wrong range, too often.
const STANDING = [413, 416, 429]

const GONE = [401, 403, 410]

// The methods that move a file, by its direction.
const METHODS = { read: ['GET'], write: ['PUT', 'POST', 'PATCH'] }

const FORM_FILE = 'file'

// Begins the path of a part that stands in a header of the answer.
const HEADER = 'header:'

// A URL, or a path from the root of its server: any other text is relative to
// the path of the answer that it stands in.
const ROOTED = /^\s*(?:[a-z][a-z0-9+.-]*:)?[/\\]/i

const OCTET_MEDIA = 'application/octet-stream'

const HEX = { 64: 'sha-256', 128: 'sha-512' }
const BASE64 = { 43: 'sha-256', 86: 'sha-512' }


// The value a part's path names, in an answer's record or among its headers.
function valueAt(path, record, headers) {
  if ('string' !== typeof path || '' === path) {
    return undefined
  }
  return path.startsWith(HEADER) ?
    headerValue(headers, path.slice(HEADER.length).toLowerCase()) || undefined :
    path.split('.').reduce((at, name) => at?.[name], record)
}


// Undefined where the link states no field, and names none for the file.
function formOf(stated, named) {
  const file = named || FORM_FILE
  const fields = Object.fromEntries(Object.entries(nameMap(stated) || {})
    .filter(([name, value]) => null != value && file !== name))
  return null == named && 0 === Object.keys(fields).length ? undefined : { fields, file }
}


// A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
// Anything else counts as none.
function digestOf(stated) {
  const text = 'string' === typeof stated ? stated.trim() : ''
  const field = /^sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):$/i.exec(text)
  if (null == field && /^[0-9a-f]+$/i.test(text) && null != HEX[text.length]) {
    const bytes = text.match(/../g).map((pair) => parseInt(pair, 16))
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
// run the leg, the request at the link's URL, or the requests of the upload
// session that it opens.
class LinkCall {
  #feature
  #call
  #transfer
  #peek
  #link
  // Whether the link is one the entity's record held before the call.
  #held = false
  #links = 0
  #legs = 0
  // What a write was given for an upload session: its options, and the token of
  // one that it takes up again.
  #opts
  #token

  constructor(feature, call, transfer, peek = false) {
    this.#feature = feature
    this.#call = call
    this.#transfer = transfer
    this.#peek = peek
  }


  async run(opts, ctrl) {
    await (this.#call.entity instanceof BinaryLink ? this.#alone(ctrl) : this.#operate(opts, ctrl))
  }


  async write(source, opts, ctrl) {
    const transfer = this.#transfer
    transfer.source = await this.#sourceOf(source, opts?.digest, ctrl?.signal)
    transfer.total = transfer.source?.size
    this.#opts = opts
    try {
      this.#sessions()
      await this.run(opts, ctrl)
    }
    finally {
      // A stream that no request came to read is let go all the same.
      await transfer.source?.release?.()
    }
  }


  // What a write was handed, checked before a link to it is asked for. Undefined
  // where the call is given up on as its stream is read: its run then says so.
  async #sourceOf(given, digest, signal) {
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


  // What the upload sessions that this call may open ask of it, checked before
  // any request: a file that none of its links takes is refused at once.
  #sessions() {
    const { entity, slot, op, select } = this.#call
    const points = entity instanceof BinaryLink ? [{ links: [entity._fact('write')] }] :
      (entity._entctx.config?.entity?.[entity.name]?.op?.[op]?.points || []).filter((point) =>
        (select.$action ?? '') === (point.select?.$action ?? ''))
    const stated = () => points.flatMap((point) => this.#facts(point))
    if (null != this.#opts?.resume) {
      const dialects = stated().map((fact) => fact.session).filter((it) => null != it)
      this.#token = resumed(entity._entctx, this.#opts.resume, { entity, slot, dialects })
    }
    let refusal
    for (const fact of stated()) {
      try {
        if (null != fact.session) {
          this.#dialect(fact)
        }
        return
      }
      catch (err) {
        refusal = refusal ?? err
      }
    }
    if (null != refusal) {
      throw refusal
    }
  }


  #dialect(fact) {
    return sessionDialect(this.#feature, this.#call, fact, this.#transfer.source, this.#size())
  }


  #size() {
    return [this.#opts?.size, this.#transfer.source?.size, this.#token?.size].find((n) => whole(n))
  }


  // The run of the link's own operation, which the leg is a part of.
  async #operate(opts, ctrl) {
    const { entity, op, select, filed } = this.#call
    const args = opts?.args
    if (null != args && !isMap(args)) {
      throw entity._entctx.error('request_args_invalid', 'The args option is a plain object: ' +
        'the fields that the operation which answers the link takes.')
    }
    const transfer = this.#transfer
    transfer.via = 'link'
    transfer.filed = filed
    transfer.held = null != this.#token || !this.#asks()
    transfer.linking = (point) => 0 < this.#facts(point).length
    transfer.before = (ctx) => this.#before(ctx)
    transfer.answered = (ctx) => this.#answered(ctx)
    transfer.again = (ctx, headers) => this.#fetch(ctx, this.#asking(headers))
    const passed = { ...(ctrl || {}), transfer }
    await entity[op]({ ...args, ...select }, passed)
    if (this.#writes() && !this.#peek && null == passed.err && await this.#complete(ctrl)) {
      this.#ended()
    }
  }


  // A session that has done all it was opened for leaves no token.
  #ended() {
    if (null != this.#link?.fact.session) {
      this.#feature._dropSession(this.#link.url.href)
    }
  }


  // The operation that tells the API its bytes have arrived, as any other call
  // of it: false where that fails without a throw. The entity takes the answer
  // only where that is its own record.
  async #complete(ctrl) {
    const { entity } = this.#call
    const link = this.#link
    if (null == link?.fact.complete) {
      return true
    }
    const { op } = link.fact.complete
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
    await told[op](endArgs(link), passed)

    const field = ctx.config?.entity?.[entity.name]?.id?.field
    const id = entity._data?.[field] ?? entity._match?.[field]
    if (null == passed.err && null != id && String(id) === String(told._data?.[field])) {
      entity._data = told._data
      entity._match = told._match
    }
    return null == passed.err
  }


  // A link the caller gave: no operation, so no hooks, and held by the
  // client's allow options as direct() is.
  async #alone(ctrl) {
    const transfer = this.#transfer
    const link = this.#call.entity
    const root = link._entctx.client._rootctx
    directAllowed(root)
    transfer.owner = link
    transfer.again = (at, headers) => this.#fetch(at, this.#asking(headers))
    await hookless(root, ctrl, transfer, async (ctx) => {
      if (null != transfer.ifMatch || null != transfer.ifNoneMatch) {
        throw ctx.error('binary_link_refused', 'ifMatch and ifNoneMatch go with the request ' +
          'for a link, and none is asked for here.')
      }
      this.#take(link._link(ctx, this.#call.direction, null != this.#token))
      await this.#move(ctx)
      this.#ended()
    })
  }


  #writes() {
    return 'write' === this.#call.direction
  }


  #plain() {
    return null == this.#call.select.$action
  }


  // Whether asking again changes nothing at the API: an action hands out
  // links, and a plain load reads.
  #asks() {
    return !this.#plain() || 'load' === this.#call.op
  }


  // Another link and its leg stay within the attempts a transfer has.
  #renewable() {
    return this.#asks() &&
      Math.max(this.#links, this.#legs) < numericOption(this.#feature._options.attempts, ATTEMPTS, 1)
  }


  // The URL of the operation's own request, which a link in its answer may be
  // relative to.
  #askedAt(ctx) {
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


  // Before the operation's request: the entity's record may hold the link, and
  // a token does. Then nothing is asked, and the answer the steps after it read
  // is empty.
  #before(ctx) {
    const token = this.#token
    if ((null == token && !this.#plain()) || null != ctx.out.request) {
      return
    }
    const transfer = this.#transfer
    const asks = null == token && this.#asks()
    if (null != transfer.ifMatch || null != transfer.ifNoneMatch) {
      if (!asks) {
        ctx.out.request = ctx.error('binary_link_refused', 'ifMatch and ifNoneMatch go with the ' +
          'request for a link, and this link is one the entity holds already.')
      }
      return
    }
    try {
      const base = String(ctx.spec.base)
      const read = (from) => null != token ?
        { ...tokenLink(token, this.#facts(ctx.point)[0], parsed(base)), used: false } :
        this.#read(ctx, ctx.entity._data, undefined, from)
      const link = read(base)
      // Which answer a record came from is not known: a list's has another URL.
      if (asks && (null == link || link.relative || !fresh(link, ctx.entity._data))) {
        return
      }
      if (null == link) {
        throw this.#missing(ctx)
      }
      this.#take(link.relative ? read(this.#askedAt(ctx)) : link)
      this.#held = true
      ctx.result = new Result({})
      ctx.response = new Response({ status: 200 })
      ctx.out.request = ctx.response
    }
    catch (err) {
      ctx.out.request = err
    }
  }


  async #answered(ctx) {
    let kept = false
    try {
      if (!this.#held) {
        this.#take(this.#given(ctx))
      }
      if (this.#peek) {
        this.#transfer.stated = shown(this.#link)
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


  async #move(ctx) {
    const transfer = this.#transfer
    try {
      if (null != this.#link.fact.session) {
        return await this.#session(ctx)
      }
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


  // The file goes to an upload session in appends. All of them are this one
  // transfer, and one that fails for good leaves the slot its token.
  async #session(ctx) {
    const feature = this.#feature
    const transfer = this.#transfer
    const token = this.#token
    const link = this.#link
    const way = new LinkWay(feature, ctx, this.#call, link, this.#dialect(link.fact), this.#size(), token)
    const state = null == token ? {} :
      { size: token.size, offset: token.offset, sha256: token.sha256, resumed: true }
    transfer.link = link.fact
    transfer.leg = true
    try {
      await feature._sessions.drive(way, state, transfer.source, transfer, this.#opts, ctx.ctrl)
    }
    catch (err) {
      ctx.result.status = err?.status ?? -1
      if (null != state.refused || 'binary_session_expired' === err?.code) {
        this.#ended()
      }
      throw err
    }
    feature._stored(transfer, way.last)
    if (undefined !== way.answer) {
      transfer.info.answer = way.answer
    }
  }


  // What a read's leg asks of the file, a resume's own part and validator over
  // the call's.
  #asking(over = {}) {
    return this.#writes() ? {} : { ...this.#feature._fileHeaders(this.#transfer), ...over }
  }


  // The link in the answer the operation has just had.
  #given(ctx) {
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


  // The links a point states for this slot, in this direction: to the file,
  // then to an upload session that the SDK knows. A token goes by one of its own
  // kind alone.
  #facts(point) {
    const { slot, direction } = this.#call
    const facts = (point?.links || []).filter((fact) =>
      slot === fact.slot && direction === fact.dir)
    const session = facts.filter((fact) =>
      this.#writes() && null != sessionPlugin(fact.session))
    return null != this.#token ?
      session.filter((fact) => this.#token.dialect === fact.session) :
      [...facts.filter((fact) => null == fact.session), ...session]
  }


  // The first of them that the record holds.
  #read(ctx, record, headers, from) {
    for (const fact of this.#facts(ctx.point)) {
      const url = valueAt(fact.url, record, headers)
      if (null == url || '' === url) {
        continue
      }
      const stated = (path) => valueAt(path, record, headers)
      const each = (paths) => Object.fromEntries(Object.entries(paths || {})
        .map(([name, path]) => [name, stated(path)]).filter(([, value]) => null != value))
      const base = parsed(from)
      const form = this.#writes() && null == fact.session ?
        formOf(stated(fact.fields), fact.send?.file) : undefined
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


  #missing(ctx) {
    const { entity, slot, direction, op, select } = this.#call
    const places = this.#facts(ctx.point).map((fact) => fact.url)
    return ctx.error('binary_link_missing', 'The binary slot "' + slot + '" of entity "' +
      entity.name + '" is ' + ('read' === direction ? 'read' : 'written') + ' by a link, and ' +
      (this.#asks() ? 'the answer to ' : 'the record that the entity has from ') + op +
      (null == select.$action ? '' : ' (' + select.$action + ')') + ' holds none at ' +
      (places.join(' or ') || 'the place the model names') + '.')
  }


  #take(link) {
    this.#links += 1
    this.#link = link
    this.#transfer.media = link.fact.media || '*/*'
    this.#transfer.digest = link.digest
  }


  // Asks the link's operation again, for a link under a key of its own.
  async #renew(ctx) {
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
  async #fetch(ctx, headers) {
    const writes = this.#writes()
    if (this.#link.used && due(this.#link) && this.#renewable()) {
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
      throw GONE.includes(status) ?
        await failed(ctx, response, 'The link to the file is no longer accepted',
          'binary_link_expired') :
        await failed(ctx, response, 'The file could not be ' + (writes ? 'written' : 'read') +
          ' by its link')
    }
  }


  async #leg(ctx, headers) {
    const link = this.#link
    const transfer = this.#transfer
    const method = String(link.method)
    const writes = this.#writes()
    const moving = METHODS[this.#call.direction]
    admit(ctx, link, method, moving.includes(method) ? undefined :
      'it is for a ' + method + ', and a file is ' + (writes ? 'written' : 'read') + ' with ' +
      moving.join(' or '))

    link.used = true
    this.#legs += 1
    transfer.link = link.fact
    transfer.leg = true
    ctx.result.status = -1

    let plan
    let response
    try {
      const sent = { method, signal: ctx.ctrl?.signal, transfer,
        headers: { ...link.headers, ...headers } }
      if (writes) {
        plan = this.#load(ctx, link, sent)
      }
      else {
        transfer.attempt = this.#legs
      }
      response = answered(ctx,
        await this.#feature._ready(ctx, transfer, method, () => ask(ctx, link, sent)))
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
    noted(ctx, link, response)
    return response
  }


  // Puts the file into a write's request, as it is or in the link's form.
  // A source read as it is sent goes by a plan, any other from memory.
  #load(ctx, link, sent) {
    const transfer = this.#transfer
    const source = transfer.source
    const { form } = link
    const { headers } = sent
    const media = this.#media(ctx, link.fact)
    let body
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
  #media(ctx, fact) {
    const { entity, slot, filed } = this.#call
    const direct = (ctx.config?.entity?.[entity.name]?.op?.[filed.op]?.points || [])
      .find((point) => 'raw' === point.body?.kind && slot === (point.select?.$action ?? ''))
    return [direct?.body.media, fact.media]
      .find((media) => 'string' === typeof media && '' !== media && !media.includes('*'))
  }
}


// The form that a link takes its file in, by the encoder that the SDK's own
// multipart bodies have.
function encodeForm(ctx, form, source, media) {
  const encode = ctx.utility.codec?.multipart
  if ('function' !== typeof encode) {
    throw ctx.error('body_codec_missing', 'This SDK was generated without a multipart encoder.')
  }
  const fields = [...Object.keys(form.fields).map((name) => ({ name })),
    { name: form.file, binary: true, media }]
  const encoded = encode({
    utility: ctx.utility, point: { body: { kind: 'multipart', fields } },
    error: (code, msg) => ctx.error(code, msg),
  }, form.fields, { [form.file]: source })
  if (encoded instanceof Error) {
    throw encoded
  }
  return encoded
}


function urlOf(ctx, given, base) {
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
function fresh(link, record) {
  const { fact: { expires }, ends } = link
  return null != ends ? !ends.lasting && !due(link) :
    !String(expires).startsWith(HEADER) && null == valueAt(expires, record, undefined)
}


function due(link) {
  return null != link.ends && link.ends.at - Date.now() < MARGIN
}


function shown(link) {
  const { session } = link.fact
  return {
    url: link.url.href, ...(null == session ? { method: link.method } : { session }),
    headers: { ...link.headers },
    ...(null == link.form ? {} : { fields: { ...link.form.fields }, file: link.form.file }),
    ...(null == link.ends ? {} : { expires: new Date(link.ends.at).toISOString() }),
    ...('write' !== link.fact.dir || null == link.fact.complete ? {} : { complete: endArgs(link) }),
  }
}


// What the operation that ends a write takes beside the arguments of the match.
function endArgs({ fact, completes }) {
  const action = fact.complete?.action
  return { ...(null == action ? {} : { $action: action }), ...completes }
}


// A server that honours the first request's key would answer it again, with
// the link that has just been refused.
function rekey(ctx) {
  const name = keyHeader(ctx).toLowerCase()
  const sent = Object.keys(ctx.spec.headers || {}).find((key) => name === key.toLowerCase())
  if (null == sent) {
    return
  }
  ctx.spec.headers = { ...ctx.spec.headers }
  dropHeaders(ctx.spec.headers, [name])
  ctx.client._features.find((feature) => 'idempotency' === feature.name)?.PreRequest(ctx)
  if ('' === headerValue(ctx.spec.headers, name)) {
    ctx.spec.headers[sent] = randomHex(12)
  }
}


// A file at a URL the caller holds, with a slot handle's methods. There is no
// operation to ask for another link, so its first refusal fails.
class BinaryLink {
  #ctx
  #url
  #opts
  #ends

  constructor(ctx, url, opts = {}) {
    this.#ctx = ctx.utility.makeContext({ opname: 'direct' }, ctx)
    this.#url = urlOf(this.#ctx, url, parsed(String(option(ctx, OPTION.base) ?? '')))
    this.#opts = { ...opts }
    if (null != this.#opts.session && null == sessionPlugin(this.#opts.session)) {
      throw this.#ctx.error('binary_link_refused', 'The session option of client.binary.link() ' +
        'names no upload session that this SDK knows.')
    }
    // A number of seconds counts from here, not from each call.
    this.#ends = endOf(this.#opts.expires)?.at
    registerCapability(this.#ctx, this.#url)
  }

  async bytes(opts, ctrl) {
    return this.#feature().bytes(this.#call('read'), opts, ctrl)
  }

  async put(source, opts, ctrl) {
    return this.#feature().put(this.#call('write'), source, opts, ctrl)
  }

  async stream(opts, ctrl) {
    return this.#feature().stream(this.#call('read'), opts, ctrl)
  }

  async open(opts, ctrl) {
    return this.stream(opts, ctrl)
  }

  async pipe(sink, opts, ctrl) {
    return this.#feature().pipe(this.#call('read'), sink, opts, ctrl)
  }

  async save(path, opts, ctrl) {
    return this.#feature().save(this.#call('read'), path, opts, ctrl)
  }

  async saveInto(dir, opts, ctrl) {
    return this.#feature().saveInto(this.#call('read'), dir, opts, ctrl)
  }

  info() {
    return this.#feature().info(this, '')
  }

  token() {
    return this.#feature().token(this, '')
  }

  get name() {
    return 'link'
  }

  match() {
    return {}
  }

  get _entctx() {
    return this.#ctx
  }

  get _url() {
    return this.#url.href
  }

  _fact(dir) {
    const { type, session } = this.#opts
    return { url: '', slot: '', dir, media: type, ...(null == session ? {} : { session }) }
  }

  // The link as a call uses it, one past the end its caller stated refused: an
  // upload that is taken up again goes by the end in its token. The method
  // given is that of a write.
  _link(ctx, dir, resumes) {
    const { method, headers, digest, session } = this.#opts
    if (null != session && 'read' === dir) {
      throw ctx.error('binary_link_refused', 'The file transfer does not use its link: it opens ' +
        'an upload session, which is written and never read.')
    }
    if (!resumes && null != this.#ends && this.#ends <= Date.now()) {
      throw ctx.error('binary_link_expired', 'The link to the file ended at ' +
        new Date(this.#ends).toISOString() + '.')
    }
    return {
      url: this.#url,
      from: parsed(String(option(ctx, OPTION.base) ?? '')),
      fact: this._fact(dir),
      method: 'read' === dir ? 'GET' : String(method || 'PUT').toUpperCase(),
      headers: headerTexts(headers),
      digest: digestOf(digest),
      ends: null == session || null == this.#ends ? undefined : { at: this.#ends },
      used: false,
    }
  }

  // Never the URL, which is a secret.
  toJSON() {
    return { binary$: 'link' }
  }

  #feature() {
    return this.#ctx.client._binary
  }

  #call(direction) {
    return { entity: this, slot: '', op: 'direct', select: {}, direction, filed: {} }
  }
}


const binaryIndirect = {
  name: 'indirect',
  source: (ctx, url, opts) => new BinaryLink(ctx, url, opts),
  read: (feature, call, opts, ctrl, transfer) =>
    new LinkCall(feature, call, transfer).run(opts, ctrl),
  write: (feature, call, source, opts, ctrl, transfer) =>
    new LinkCall(feature, call, transfer).write(source, opts, ctrl),
  // The link as data; no byte moves.
  show: (feature, call, opts, ctrl, transfer) =>
    new LinkCall(feature, call, transfer, true).run(opts, ctrl),
  abort: abandon,
}


module.exports = {
  BinaryLink,
  binaryIndirect,
}
