
const { callArgs } = require('./ParamUtility')
const { plainRecord } = require('./PlainUtility')
const { formPath } = require('./TransformResponseUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Point>} Point */

/**
 * @param {Context} ctx
 * @returns {any}
 */
function transformRequest(ctx) {
  const spec = ctx.spec
  const utility = ctx.utility
  const point = ctx.point
  const { clone, getpath, isfunc, transform } = utility.struct

  if (spec) {
    spec.step = 'reqform'
  }

  try {
    const reqform = point.transform.req
    if (isfunc(reqform)) {
      return stripAction(reqform(ctx))
    }

    // A hook may have set it.
    ctx.reqdata = plainRecord(ctx.reqdata)
    const data = omit(ctx.reqdata, routedArgNames(ctx))
    const fields = bodyFields(reqform)
    if (null == fields) {
      const path = formPath(reqform)
      // A copy, since a step or a hook may write into the body.
      return stripAction(null == path ? transform({ reqdata: data }, reqform) :
        clone(getpath({ reqdata: data }, path)))
    }

    const body = transform({ reqdata: canonical(data, fields) }, reqform)
    return stripAction(passThrough(ctx, data, body, fields))
  }
  catch (err) {
    return utility.makeError(ctx, err)
  }
}


// `$action` selects WHICH POINT of the op to use (see MakePointUtility). It
// is the SDK's own discriminator, never an API field, so it must not survive
// into the wire body. The GraphQL path already strips it where it builds its
// input object; this is the same rule on the REST path, which had no such
// step and sent it verbatim -- `{"$action":"merge", ...}` to GitHub's merge
// endpoint. Harmless there, because GitHub ignores unknown keys; not
// harmless against an API that validates its request bodies strictly.
//
// Only a top-level key of a plain object: a body may legitimately be an
// array or a scalar, and neither can carry a selector.
//
// `__proto__` is assigned through Object.defineProperty, never `body[key] =`.
// It is a legal JSON key and can be a real API field, but plain assignment
// invokes the inherited setter: the key would vanish from the serialised
// request and silently become the body's prototype instead. Same treatment
// as StructUtility's condenseSet, for the same reason.

const FIELD_REF = /^`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`$/


// The [original, canonical] name pairs of a request transform that maps each
// top-level body field to one request data field; null for any other shape.
/**
 * @param {any} reqform
 * @returns {[string, string][] | null}
 */
function bodyFields(reqform) {
  if (!isPlainMap(reqform) || 0 === Object.keys(reqform).length) {
    return null
  }

  /** @type {[string, string][]} */
  const fields = []
  for (const key of Object.keys(reqform)) {
    const ref = 'string' === typeof reqform[key] ? FIELD_REF.exec(reqform[key]) : null
    if (null == ref) {
      return null
    }
    fields.push([key, ref[1]])
  }

  return fields
}


// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
/**
 * @param {any} data
 * @param {[string, string][]} fields
 * @returns {any}
 */
function canonical(data, fields) {
  if (!isPlainMap(data)) {
    return data
  }

  let out = data
  for (const [orig, canon] of fields) {
    if (orig !== canon && null == own(data, canon) && null != own(data, orig)) {
      out = out === data ? copy(data) : out
      put(out, canon, data[orig])
    }
  }

  return out
}


// The request data read the way the transform reads it, as a copy holding each
// field of a flat transform under its canonical name only.
/**
 * @param {Point | undefined} point
 * @param {any} data
 * @returns {any}
 */
function canonicalRequest(point, data) {
  const fields = bodyFields(point?.transform?.req)
  if (null == fields || !isPlainMap(data)) {
    return data
  }

  const out = copy(canonical(data, fields))
  const canons = new Set(fields.map(([, canon]) => canon))
  for (const [orig] of fields) {
    if (!canons.has(orig)) {
      delete out[orig]
    }
  }

  return out
}


// A field the point neither sends nor routes keeps the name the caller gave.
/**
 * @param {Context} ctx
 * @param {any} data
 * @param {any} body
 * @param {[string, string][]} fields
 * @returns {any}
 */
function passThrough(ctx, data, body, fields) {
  const kind = ctx.point?.body?.kind
  if (!isPlainMap(data) || !isPlainMap(body) || 'form' === kind || 'multipart' === kind) {
    return body
  }

  const known = new Set(fields.flat().concat(pointNames(ctx.point)))
  for (const key of Object.keys(data)) {
    if (!key.startsWith('$') && !known.has(key) && !Object.prototype.hasOwnProperty.call(body, key)) {
      put(body, key, data[key])
    }
  }

  return body
}


// Every name, in either spelling, of a point's arguments and its id alias.
/**
 * @param {Point | undefined} point
 * @returns {string[]}
 */
function pointNames(point) {
  const names = []
  for (const kind of ['params', 'header', 'cookie', 'query']) {
    for (const arg of point?.args?.[kind] || []) {
      names.push(arg?.name, arg?.orig)
    }
  }
  for (const [key, val] of Object.entries(point?.alias || {})) {
    names.push(key, val)
  }
  return names.filter((name) => 'string' === typeof name)
}


/**
 * @param {any} val
 * @returns {boolean}
 */
function isPlainMap(val) {
  return null != val && 'object' === typeof val && !Array.isArray(val)
}


/**
 * @param {any} map
 * @param {string} key
 * @returns {any}
 */
function own(map, key) {
  return Object.prototype.hasOwnProperty.call(map, key) ? map[key] : undefined
}


/**
 * @param {any} map
 * @returns {Record<string, any>}
 */
function copy(map) {
  const out = {}
  for (const key of Object.keys(map)) {
    put(out, key, map[key])
  }
  return out
}


// `__proto__` is a legal field name; plain assignment would set the prototype.
/**
 * @param {Record<string, any>} map
 * @param {string} key
 * @param {any} val
 * @returns {void}
 */
function put(map, key, val) {
  Object.defineProperty(map, key, { value: val, enumerable: true, writable: true, configurable: true })
}


/**
 * @param {any} reqdata
 * @returns {any}
 */
function stripAction(reqdata) {
  return omit(reqdata, ['$action'])
}


// A header, cookie or query argument travels where prepareHeaders or
// prepareQuery sends it, and a `path` one in the URL, so the body is built
// from the request data without it, unless the point marks it as a field the
// body keeps.
/**
 * @param {Context} ctx
 * @returns {string[]}
 */
function routedArgNames(ctx) {
  return ['header', 'cookie', 'query', 'path'].flatMap((kind) => callArgs(ctx, kind))
    .map((arg) => arg.name)
    .filter((name) => !fieldArg(ctx, name))
}


/**
 * @param {Context} ctx
 * @param {string} name
 * @returns {boolean}
 */
function fieldArg(ctx, name) {
  return ['header', 'cookie', 'query'].some((kind) =>
    (ctx.point?.args?.[kind] || []).some((/** @type {any} */ arg) => name === arg?.name && true === arg?.field))
}


/**
 * @param {any} reqdata
 * @param {string[]} names
 * @returns {any}
 */
function omit(reqdata, names) {
  if (null == reqdata || 'object' !== typeof reqdata || Array.isArray(reqdata)) {
    return reqdata
  }

  if (!names.some((name) => Object.prototype.hasOwnProperty.call(reqdata, name))) {
    return reqdata
  }

  const body = {}
  for (const key of Object.keys(reqdata)) {
    if (names.includes(key)) {
      continue
    }
    put(body, key, reqdata[key])
  }

  return body
}

module.exports = {
  transformRequest,
  canonicalRequest,
}
