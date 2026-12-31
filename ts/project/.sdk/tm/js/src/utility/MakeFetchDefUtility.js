
const { Result } = require('../Result')
const { BodyPlan } = require('./BinaryUtility')
const {
  headerValue, isForm, isJsonMedia, isJsonRequest, isRawValue, isStream, defineHeader,
} = require('./MediaUtility')
const { givenName } = require('./ParamUtility')
const {
  bodyForm, headerText, isOpaque, jsonBody, nameMap, plainRecord, queryArg, queryForm, textless,
} = require('./PlainUtility')
const { carriedArgs, dropHeaders, ownNames, placed } = require('./PrepareHeadersUtility')
const { transferOf } = require('./TransferUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Spec>} Spec */
/** @typedef {InstanceType<typeof import('./BinaryUtility').BodyPlan>} BodyPlanType */

/**
 * @param {Context} ctx
 * @returns {Record<string, any> | Error}
 */
function makeFetchDef(ctx) {
  const spec = ctx.spec
  const utility = ctx.utility
  const makeUrl = utility.makeUrl

  if (null == spec) {
    return ctx.error('fetchdef_no_spec', 'Expected context spec property to be defined.')
  }

  if (null == ctx.result) {
    ctx.result = new Result({})
  }

  spec.step = 'prepare'

  // A hook may have set these.
  spec.params = plainRecord(spec.params)
  spec.query = queryForm(spec.query, ctx.point)
  const headers = Object.entries(plainRecord(spec.headers) ?? {})

  const refused = refusedText(ctx, spec, headers)
  if (null != refused) {
    return refused
  }

  for (const [name, val] of headers) {
    if (null != val && 'object' === typeof spec.headers[name]) {
      spec.headers[name] = headerText(name, val)
    }
  }

  const url = makeUrl(ctx)
  if (url instanceof Error) {
    return url
  }

  spec.url = url
  dropUnusedType(ctx, spec)

  /** @type {Record<string, any>} */
  const fetchdef = {
    url,
    method: spec.method,
    headers: spec.headers,
  }

  if (null != ctx.ctrl?.signal) {
    fetchdef.signal = ctx.ctrl.signal
  }

  const transfer = transferOf(ctx)
  if (null != transfer) {
    fetchdef.transfer = transfer
  }

  // The core read, without the binary feature, asks for the bytes as stored.
  if ('read' === transfer?.direction && 'function' !== typeof transfer.receive) {
    const headers = {}
    for (const [name, value] of Object.entries(fetchdef.headers || {})) {
      if ('accept-encoding' !== name.toLowerCase()) {
        defineHeader(headers, name, value)
      }
    }
    headers['accept-encoding'] = 'identity'
    fetchdef.headers = headers
  }

  if (spec.body instanceof BodyPlan) {
    const spent = spec.body.parts.some((/** @type {any} */ part) => true === part?.spent)
    if (spent) {
      return ctx.error('binary_source_spent', 'A stream source is read once, and this one ' +
        'has been: build a new one to send it again.')
    }
    planBody(ctx, spec.body, fetchdef)
  }
  else if (null != spec.body) {
    const body = spec.body
    // A JSON point's body is JSON whatever its value; a scalar elsewhere goes as its text.
    const json = isJsonRequest(ctx.point)
    const type = headerValue(spec.headers, 'content-type')
    fetchdef.body = isRawValue(body) || isForm(body) ? body :
      ['object', 'function', 'symbol'].includes(typeof body) || json ?
        jsonBody(body, [], !json && '' !== type && !isJsonMedia(type)) :
        ['number', 'boolean', 'bigint'].includes(typeof body) ? String(body) : body
    if (fetchdef.body instanceof Error) {
      // The error holds a copy of the body, which one that holds itself would never end.
      spec.body = bodyForm(body)
      return ctx.error('request_body_encode', fetchdef.body.message)
    }

    // Node's fetch refuses a stream body without it.
    if (isStream(body)) {
      fetchdef.duplex = 'half'
    }
  }

  return fetchdef
}


// The refusal of a value that the URL or a header has no text for, by the name
// its call gives it. A GraphQL operation's parameters travel in its body.
/**
 * @param {Context} ctx
 * @param {Spec} spec
 * @param {[string, any][]} headers
 * @returns {Error | undefined}
 */
function refusedText(ctx, spec, headers) {
  const point = ctx.point
  const carried = (/** @type {string} */ kind) => carriedArgs(ctx, kind).map((arg) => [arg.name, arg.val])
  const given = /** @type {[string, any][]} */ ([
    // One given without its await would pass as an argument that holds nothing.
    ...[['match', ctx.reqmatch], ['data', ctx.reqdata], ['headers', ctx.ctrl?.headers]]
      .filter(([, val]) => isOpaque(val)),
    ...Object.entries('graphql' === point?.kind ? {} : spec.params ?? {})
      .map(([name, val]) => [givenName(ctx, name, point?.alias?.[name]), val]),
    ...Object.entries(spec.query ?? {})
      .map(([wire, val]) => [givenName(ctx, queryArg(point, wire)?.name ?? wire, wire), val]),
    ...carried('header'), ...carried('cookie'),
    ...Object.entries(nameMap(ctx.ctrl?.headers) ?? {}), ...headers,
  ])

  for (const [name, val] of given) {
    const found = textless(val, [name])
    if (null != found) {
      // The error holds a copy of the headers, which one that holds itself would never end.
      spec.headers = Object.fromEntries(headers)
      return ctx.error('request_param_encode', 'the value of "' + found.path.join('.') +
        '" has no text (' + found.kind + ')')
    }
  }
  return undefined
}


// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's. fetch states a form's own type. A call that
// passes a type itself keeps it.
/**
 * @param {Context} ctx
 * @param {Spec} spec
 * @returns {void}
 */
function dropUnusedType(ctx, spec) {
  const bare = null == spec.body && !['GET', 'HEAD'].includes(spec.method)
  if ((bare || isForm(spec.body)) && !ownNames(ctx).includes(placed('header', 'content-type'))) {
    dropHeaders(spec.headers, ['content-type'])
  }
}


// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
/**
 * @param {Context} ctx
 * @param {BodyPlanType} plan
 * @param {Record<string, any>} fetchdef
 * @returns {void}
 */
function planBody(ctx, plan, fetchdef) {
  fetchdef.body = plan.open(ctx)
  fetchdef.duplex = 'half'
  const size = plan.size
  const headers = {}
  for (const [name, value] of Object.entries(fetchdef.headers || {})) {
    if ('content-length' !== name.toLowerCase()) {
      defineHeader(headers, name, value)
    }
  }
  if (null != size) {
    headers['content-length'] = String(size)
  }
  fetchdef.headers = headers
  if (plan.replayable) {
    fetchdef.reopen = () => plan.open(ctx)
  }
}


module.exports = {
  makeFetchDef,
  planBody,
}
