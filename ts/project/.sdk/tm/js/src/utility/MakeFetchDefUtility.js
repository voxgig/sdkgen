
const { Result } = require('../Result')
const { BodyPlan } = require('./BinaryUtility')
const {
  isForm, isJsonRequest, isRawValue, isStream, defineHeader,
} = require('./MediaUtility')
const { bodyForm, jsonBody, plainRecord, queryForm } = require('./PlainUtility')
const { dropHeaders, ownNames, placed } = require('./PrepareHeadersUtility')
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
  spec.query = queryForm(spec.query)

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
    fetchdef.body = isRawValue(body) || isForm(body) ? body :
      'object' === typeof body || isJsonRequest(ctx.point) ? jsonBody(body) :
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
