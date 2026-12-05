
const { Context } = require('../Context')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */

/**
 * @param {Record<string, any>} ctxmap
 * @param {Context} [basectx]
 * @returns {Context}
 */
function makeContext(ctxmap, basectx) {
  const ctx = new Context(ctxmap, basectx)
  return ctx
}

module.exports = {
  makeContext,
}
