/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Result>} Result */

/**
 * @param {Context} ctx
 * @returns {Result | undefined}
 */
function resultBasic(ctx) {
  const utility = ctx.utility
  const struct = utility.struct
  const getprop = struct.getprop

  const response = ctx.response
  const result = ctx.result

  if (null != result && null != response) {
    result.status = getprop(response, 'status', -1)
    result.statusText = getprop(response, 'statusText', 'no-status')

    if (400 <= result.status) {
      const msg = 'request: ' + result.status + ': ' + result.statusText +
        credentialHint(ctx, result.status)
      if (result.err) {
        const prevmsg = null == result.err.message ? '' : result.err.message
        result.err.message = prevmsg + ': ' + msg
      }
      else {
        result.err = ctx.error('request_status', msg)
      }
    }
    else if (response.err) {
      result.err = response.err
    }
  }

  return result
}


// A 401 or 403 to a request the auth step marked as sent without a
// credential names the options the set takes that the client has not set,
// and the feature it needed that is off, or says auth is switched off. No
// mark, no hint.
/**
 * @param {Context} ctx
 * @param {number} status
 * @returns {string}
 */
function credentialHint(ctx, status) {
  const mark = ctx.out?.credential
  /** @type {string[]} */
  const needs = Array.isArray(mark?.needs) ? mark.needs : []
  /** @type {string[]} */
  const unset = Array.isArray(mark?.unset) ? mark.unset : []
  if ((401 !== status && 403 !== status) || false !== mark?.sent || 0 === needs.length) {
    return ''
  }
  if (true === mark.off) {
    return ': auth is switched off for this client'
  }
  const last = unset.length - 1
  const named = 1 < last ? unset.slice(0, last).join(', ') + ' and ' + unset[last] : unset.join(' and ')
  const missing = [
    ...(0 === unset.length ? [] :
      ['the ' + named + (1 < unset.length ? ' options are' : ' option is') + ' not set']),
    ...('string' === typeof mark.feature ? ['the ' + mark.feature + ' feature is not active'] : []),
  ]
  return 0 === missing.length ? '' : ': ' + missing.join(1 < unset.length ? ', and ' : ' and ')
}

module.exports = {
  resultBasic
}
