const { OPTION, option } = require('./OptionUtility')
const { plain } = require('./PlainUtility')

/** @typedef {{ name: string, wire: string, val: any, held: boolean }} CallArg */
/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {import('../types').ParamDef} ParamDef */
/** @typedef {InstanceType<typeof import('../types').Point>} Point */

/**
 * @param {Context} ctx
 * @param {ParamDef} paramdef
 * @returns {any}
 */
function param(ctx, paramdef) {
  const point = ctx.point
  const spec = ctx.spec

  const getprop = ctx.utility.struct.getprop
  const setprop = ctx.utility.struct.setprop

  const key = paramdef.name
  const akey = getprop(point.alias, key)

  if (null != spec && null != akey &&
    null == getprop(ctx.reqmatch, key) && null == getprop(ctx.match, key)) {
    setprop(spec.alias, akey, key)
  }

  return paramValue(ctx, point, key)
}


// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
/**
 * @param {Context} ctx
 * @param {Point | undefined} point
 * @param {string} key
 * @returns {any}
 */
function paramValue(ctx, point, key) {
  const getprop = ctx.utility.struct.getprop
  const akey = getprop(point && point.alias, key)

  let val = getprop(ctx.reqmatch, key)

  if (null == val) {
    val = getprop(ctx.match, key)
  }

  if (null == val && null != akey) {
    val = getprop(ctx.reqmatch, akey)
  }

  if (null == val) {
    val = getprop(ctx.reqdata, key)
  }

  if (null == val) {
    val = getprop(ctx.data, key)
  }

  if (null == val && null != akey) {
    val = getprop(ctx.reqdata, akey)

    if (null == val) {
      val = getprop(ctx.data, akey)
    }
  }

  if (null == val) {
    const pd = ((point && point.args && point.args.params) || []).find((/** @type {ParamDef} */ p) => p && key === p.name)
    if (null != pd) {
      val = paramDefault(ctx, key, pd.orig)
    }
  }

  return plain(val)
}


// The name a call gives an argument: the model's, unless only the other is given.
/**
 * @param {Context} ctx
 * @param {string} name
 * @param {string} [other]
 * @returns {string}
 */
function givenName(ctx, name, other) {
  const gives = (/** @type {string} */ key) =>
    [ctx.reqmatch, ctx.reqdata, ctx.match, ctx.data].some((bag) => null != bag?.[key])
  return null == other || gives(name) || !gives(other) ? name : other
}


// The client's params option for a parameter, under the model's name for it,
// else the API's.
/**
 * @param {Context} ctx
 * @param {string} name
 * @param {string} [orig]
 * @returns {any}
 */
function paramDefault(ctx, name, orig) {
  const getprop = ctx.utility.struct.getprop
  const params = option(ctx, OPTION.params)

  let val = getprop(params, name)

  if (null == val && 'string' === typeof orig && '' !== orig) {
    val = getprop(params, orig)
  }

  return val
}


const MODEL_NAMES = new WeakMap()


// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
/**
 * @param {Context} ctx
 * @returns {Map<string, string[]>}
 */
function modelNames(ctx) {
  const config = ctx.config
  const known = null == config ? undefined : MODEL_NAMES.get(config)
  if (null != known) {
    return known
  }

  const found = new Map()
  for (const entity of Object.values((config && config.entity) || {})) {
    for (const op of Object.values((entity && entity.op) || {})) {
      for (const point of Array.isArray(op && op.points) ? op.points : []) {
        const params = point && point.args && point.args.params
        for (const pd of Array.isArray(params) ? params : []) {
          if (null != pd && 'string' === typeof pd.name && '' !== pd.name &&
            'string' === typeof pd.orig && '' !== pd.orig) {
            found.set(pd.orig, (found.get(pd.orig) || new Set()).add(pd.name))
          }
        }
      }
    }
  }

  const names = new Map()
  for (const [orig, named] of found) {
    names.set(orig, [...named].sort())
  }
  if (null != config) {
    MODEL_NAMES.set(config, names)
  }
  return names
}


// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
/**
 * @param {Context} ctx
 * @param {string} name
 * @returns {any}
 */
function directDefault(ctx, name) {
  for (const model of modelNames(ctx).get(name) || []) {
    const val = paramDefault(ctx, model)
    if (null != val) {
      return val
    }
  }
  return paramDefault(ctx, name)
}


// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
/**
 * @param {Context} ctx
 * @param {string} path
 * @param {Record<string, any>} [params]
 * @returns {Record<string, any>}
 */
function directParams(ctx, path, params) {
  const struct = ctx.utility.struct
  const out = { ...(params || {}) }

  for (const [, name] of String(path || '').matchAll(/\{([^{}\/]+)\}/g)) {
    if (null == struct.getprop(out, name)) {
      const val = directDefault(ctx, name)
      if (null != val) {
        struct.setprop(out, name, val)
      }
    }
  }

  return out
}


// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. The entity's stored match gives one only to a call through a
// binary handle, which takes none of its own; no stored data gives one.
/**
 * @param {Context} ctx
 * @param {string} kind
 * @returns {CallArg[]}
 */
function callArgs(ctx, kind) {
  const getprop = ctx.utility.struct.getprop
  const out = []

  for (const arg of ctx.point?.args?.[kind] || []) {
    if (null == arg || 'string' !== typeof arg.name || '' === arg.name) continue
    const own = getprop(ctx.reqmatch, arg.name) ?? getprop(ctx.reqdata, arg.name)
    const val = plain(own ?? heldArg(ctx, ctx.point, arg))
    out.push({
      name: arg.name,
      wire: String(arg.orig || arg.name),
      val,
      held: null == own && null != val,
    })
  }

  return out
}


// Whether a handle's read sends the entity's match as its data: any but a load.
/**
 * @param {Context} ctx
 * @returns {boolean}
 */
function sendsMatch(ctx) {
  return 'read' === ctx.ctrl?.transfer?.direction && 'load' !== ctx.op?.name
}


// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
/**
 * @param {Context} ctx
 * @param {Point | undefined} point
 * @param {any} arg
 * @returns {any}
 */
function heldArg(ctx, point, arg) {
  if (null == ctx.ctrl?.transfer) {
    return undefined
  }

  const getprop = ctx.utility.struct.getprop
  const val = plain(getprop(ctx.match, arg.name))
  if (null != val || null == arg.orig) {
    return val
  }

  const other = ['params', 'query', 'header', 'cookie'].some((kind) =>
    (point?.args?.[kind] || []).some((/** @type {any} */ one) => arg.orig === one?.name))
  return other ? undefined : plain(getprop(ctx.match, arg.orig))
}


// That or, for a query argument, what the client's params option gives.
/**
 * @param {Context} ctx
 * @param {Point | undefined} point
 * @param {string} kind
 * @param {any} arg
 * @returns {any}
 */
function handleArg(ctx, point, kind, arg) {
  const held = heldArg(ctx, point, arg)
  return null == held && 'query' === kind && null != ctx.ctrl?.transfer ?
    paramDefault(ctx, arg.name, arg.orig) : held
}


module.exports = {
  param,
  paramValue,
  paramDefault,
  directParams,
  callArgs,
  givenName,
  handleArg,
  sendsMatch,
}
