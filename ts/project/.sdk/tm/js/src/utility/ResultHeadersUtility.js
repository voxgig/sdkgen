/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Result>} Result */

/**
 * @param {Context} ctx
 * @returns {Result | undefined}
 */
function resultHeaders(ctx) {
  const response = ctx.response
  const result = ctx.result

  if (result) {
    if (response && response.headers && response.headers.forEach) {
      /** @type {Record<string, string>} */
      const headers = {}
      response.headers.forEach((/** @type {string} */ v, /** @type {string} */ k) => headers[k] = v)
      result.headers = headers
    }
    else {
      result.headers = {}
    }
  }

  return result
}

module.exports = {
  resultHeaders
}
