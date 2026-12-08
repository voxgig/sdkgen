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
// credential says so, and names the options that set one. No mark, no hint.
/**
 * @param {Context} ctx
 * @param {number} status
 * @returns {string}
 */
function credentialHint(ctx, status) {
  const mark = ctx.out?.credential
  /** @type {string[]} */
  const needs = Array.isArray(mark?.needs) ? mark.needs : []
  if ((401 !== status && 403 !== status) || false !== mark?.sent || 0 === needs.length) {
    return ''
  }
  return ': no credential was sent: ' + (true === mark.off ? 'auth is switched off for this client' :
    'set the ' + needs.join(' and ') + ' option' + (1 < needs.length ? 's' : '') + ' to send one')
}

module.exports = {
  resultBasic
}
