/** @typedef {InstanceType<typeof import('../types').Context>} Context */

/**
 * @param {Context} ctx
 * @returns {Record<string, any>}
 */
function prepareParams(ctx) {
  const utility = ctx.utility
  const findparam = utility.param

  const point = ctx.point

  let params = point.args.params

  params = params || []

  /** @type {Record<string, any>} */
  let out = {}
  for (let pd of params) {
    let val = findparam(ctx, pd)
    if (null != val) {
      out[pd.name] = val
    }
  }

  return out
}

module.exports = {
  prepareParams
}
