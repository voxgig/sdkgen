
const { clean } = require('./CleanUtility')
const { copyValue } = require('./ResultBodyUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */

/**
 * @param {Context} ctx
 * @returns {any}
 */
function done(ctx) {
  const error = ctx.utility.makeError

  cleanExplain(ctx)

  if (ctx.result && ctx.result.ok) {
    return ctx.result.resdata
  }

  return error(ctx)
}

// In place: the caller may hold the record, and a stream copies only its ctrl.
/**
 * @param {Context} ctx
 * @returns {void}
 */
function cleanExplain(ctx) {
  const explain = ctx.ctrl.explain
  if (null == explain || 'object' !== typeof explain) {
    return
  }
  const cleaned = clean(ctx, explain)
  if (cleaned !== explain) {
    if (null != explain.fetchdef && null != cleaned.fetchdef) {
      cleaned.fetchdef = sentFetchdef(cleaned.fetchdef, explain.fetchdef)
    }
    for (const k of Object.keys(explain)) delete explain[k]
    Object.assign(explain, cleaned)
  }
  // With clean off, explain.result is the live result: makeError reads its
  // error, and the entity holds its data.
  if (null != explain.result) {
    const result = ctx.utility.struct.delprop({ ...explain.result }, 'err')
    if (cleaned === explain) {
      for (const key of Object.keys(result)) result[key] = copyValue(result[key])
    }
    explain.result = result
  }
}

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
/**
 * @param {Record<string, any>} cleaned
 * @param {Record<string, any>} live
 * @returns {Record<string, any>}
 */
function sentFetchdef(cleaned, live) {
  /** @type {Record<string, any>} */
  const fetchdef = {}
  for (const key of ['url', 'method', 'headers']) {
    if (undefined !== cleaned[key]) {
      fetchdef[key] = cleaned[key]
    }
  }
  const size = bodySize(live.body) ?? live.bodySize
  if (null != size) {
    fetchdef.bodySize = size
  }
  return fetchdef
}

// Characters of a string, bytes of a byte value; none for any other body.
/**
 * @param {any} body
 * @returns {number | undefined}
 */
function bodySize(body) {
  if ('string' === typeof body) {
    return body.length
  }
  if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) {
    return body.byteLength
  }
  if ('undefined' !== typeof Blob && body instanceof Blob) {
    return body.size
  }
  return undefined
}

module.exports = {
  cleanExplain,
  done
}
