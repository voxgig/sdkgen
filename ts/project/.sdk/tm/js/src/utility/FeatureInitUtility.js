/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {import('../types').Feature} Feature */

/**
 * @param {Context} ctx
 * @param {Feature} f
 * @returns {void}
 */
function featureInit(ctx, f) {
  const fopts = ctx.options.feature[f.name] || {}
  if (true === fopts.active) {
    f.init(ctx, fopts)
  }
}

module.exports = {
  featureInit
}
