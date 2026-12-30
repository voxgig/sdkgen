const { eventRecord } = require('./ResultBodyUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */

const FORM_PATH = /^`([^`$.]+(?:\.[^`$.]+)*)`$/


// The path of a transform that is one plain path: it reads a value and shapes
// none, so its reader takes the value as it stands.
/**
 * @param {any} form
 * @returns {string | null}
 */
function formPath(form) {
  const ref = 'string' === typeof form ? FORM_PATH.exec(form) : null
  return null == ref ? null : ref[1]
}


/**
 * @param {Context} ctx
 * @returns {any}
 */
function transformResponse(ctx) {
  const spec = ctx.spec
  const result = ctx.result
  const utility = ctx.utility
  const point = ctx.point
  const isfunc = utility.struct.isfunc
  const getpath = utility.struct.getpath
  const transform = utility.struct.transform

  if (spec) {
    spec.step = 'resform'
  }

  if (null == result || !result.ok) {
    return undefined
  }

  try {
    const resform = point.transform.res
    const path = formPath(resform)
    const resdata = eventRecord(ctx) ? result.body :
      isfunc(resform) ? resform(ctx) :
        null == path ? transform(ctx.result, resform) : getpath(ctx.result, path)
    result.resdata = resdata
    return resdata
  }
  catch (err) {
    return utility.makeError(ctx, err)
  }
}

module.exports = {
  formPath,
  transformResponse
}
