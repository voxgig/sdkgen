const { BinarySource, BinarySourceBase, BodyPlan, deepNames, liftSources } = require('./BinaryUtility')
const { RAW_BODY, isRawRequest, isRawValue } = require('./MediaUtility')
const { bodyForm, formData } = require('./PlainUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */

/**
 * @param {Context} ctx
 * @returns {any}
 */
function prepareBody(ctx) {
  const op = ctx.op

  const utility = ctx.utility
  const error = utility.makeError
  const transformRequest = utility.transformRequest

  let body = undefined

  if ('data' === op.input) {
    const refused = liftSources(ctx)
    if (refused) {
      return error(ctx, refused)
    }

    if (isRawRequest(ctx.point)) {
      const raw = ctx.sources?.[RAW_BODY]
      return raw instanceof BinarySource ? raw.data :
        raw instanceof BinarySourceBase ? new BodyPlan([raw], raw.type) : raw
    }

    try {
      body = transformRequest(ctx)
    }
    catch (err) {
      return error(ctx, err)
    }

    const kind = ctx.point?.body?.kind
    if ('form' === kind || 'multipart' === kind) {
      return encodeBody(ctx, kind, bodyForm(body))
    }
  }

  else if (ctx.point && Array.isArray(ctx.point.fields) && 0 < ctx.point.fields.length) {
    body = matchBody(ctx)
  }

  return 'none' === ctx.point?.body?.kind ? undeclaredBody(ctx, body) : body
}


// The definition declares no body, so one goes out only where the call gives more
// than the operation's arguments.
/**
 * @param {Context} ctx
 * @param {any} body
 * @returns {any}
 */
function undeclaredBody(ctx, body) {
  return isRawValue(body) || !ctx.utility.struct.isempty(body) ? body : undefined
}


// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
/**
 * @param {Context} ctx
 * @param {string} kind
 * @param {any} data
 * @returns {any}
 */
function encodeBody(ctx, kind, data) {
  const encode = ctx.utility.codec?.[kind]
  if ('function' !== typeof encode) {
    return ctx.utility.makeError(ctx, ctx.error('body_codec_missing',
      'This SDK was generated without a ' + kind + ' encoder.'))
  }

  const deep = deepNames(ctx.point)
  const fields = formData(data, deep)
  const files = fields instanceof Error ? fields : formData(ctx.sources ?? {}, deep, true)
  if (files instanceof Error) {
    return ctx.utility.makeError(ctx, ctx.error('request_body_encode', files.message))
  }

  const encoded = encode(ctx, fields, files)
  if (encoded instanceof Error) {
    return ctx.utility.makeError(ctx, encoded)
  }

  const headers = ctx.spec?.headers
  if (null != headers) {
    for (const key of Object.keys(headers)) {
      if ('content-type' === key.toLowerCase()) {
        delete headers[key]
      }
    }
    headers['content-type'] = encoded.type
  }

  return encoded.body
}


// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
/**
 * @param {Context} ctx
 * @returns {Record<string, any>}
 */
function matchBody(ctx) {
  const point = ctx.point
  const args = point.args || {}
  const getprop = ctx.utility.struct.getprop

  const routed = (point.params || [])
    .concat((args.params || []).map((/** @type {any} */ arg) => arg && arg.name))
    .concat(['header', 'cookie', 'query'].flatMap((kind) => (args[kind] || [])
      .filter((/** @type {any} */ arg) => !arg || true !== arg.field).map((/** @type {any} */ arg) => arg && arg.name)))

  /** @type {Record<string, any>} */
  const body = {}
  for (const name of point.fields) {
    const val = getprop(ctx.reqmatch, name)
    if (null != val && '$action' !== name && !routed.includes(name)) {
      body[name] = val
    }
  }

  return body
}

module.exports = {
  prepareBody
}
