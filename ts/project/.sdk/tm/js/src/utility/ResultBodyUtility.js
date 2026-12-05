
const { headerValue, isBinaryResponse } = require('./MediaUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Response>} Response */
/** @typedef {InstanceType<typeof import('../types').Result>} Result */
/** @typedef {{ status: number, headers: any, text?: any, sent?: any, failed?: any }} Unreadable */


const PREVIEW_LENGTH = 160


/**
 * @param {Context} ctx
 * @returns {Promise<Result | undefined>}
 */
async function resultBody(ctx) {
  const response = ctx.response
  const result = ctx.result

  if (result) {
    const raw = ctx.utility.codec?.raw
    if (null != response && 'raw' === ctx.point?.response?.kind && 'function' === typeof raw &&
      null == result.err && null == response.err && result.status < 400) {
      await raw(ctx)
      return result
    }
    if (response && response.json && null != response.body) {
      try {
        const json = await response.json()
        result.body = json
        result.text = await bodyText(response)
      }
      catch (/** @type {any} */ err) {
        if ('SyntaxError' !== err?.name) {
          if (true === ctx.ctrl?.signal?.aborted) {
            throw err
          }
          result.err = result.err ?? bodyReadError(ctx, result, err)
          return result
        }
        result.text = await bodyText(response)
        result.err = unreadableBody(ctx, {
          status: result.status, headers: result.headers, text: err.text,
          sent: ctx.spec?.headers, failed: result.err,
        })
      }
    }
    if (null != response && noBody(result.status, response.headers)) {
      result.text = ''
    }
  }

  return result
}


// A response that has no body: a 204, a 304, or a zero content-length.
/**
 * @param {number} status
 * @param {any} headers
 * @returns {boolean}
 */
function noBody(status, headers) {
  return 204 === status || 304 === status || '0' === headerValue(headers, 'content-length')
}


// The text the body was parsed from, which the response read once.
/**
 * @param {Response} response
 * @returns {Promise<string | undefined>}
 */
async function bodyText(response) {
  if ('function' !== typeof response.text) {
    return undefined
  }
  try {
    const text = await response.text()
    return 'string' === typeof text ? text : undefined
  }
  catch (_e) {
    return undefined
  }
}


// A body that stopped before its end (a dropped connection, a deadline),
// named by the failure's kind alone: its message can carry a value.
/**
 * @param {Context} ctx
 * @param {Result} result
 * @param {any} err
 * @returns {Error}
 */
function bodyReadError(ctx, result, err) {
  const kind = [err?.name, err?.code ?? err?.cause?.code]
    .filter((part) => 'string' === typeof part && '' !== part).join(' ')
  const type = headerValue(result.headers, 'content-type')
  const failed = ctx.error('response_body_read', 'response: body could not be read' +
    ('' === kind ? '' : ' (' + kind + ')') + ' (HTTP ' + result.status + ', content-type ' +
    (type || 'none') + ')')
  Object.defineProperty(failed, 'cause', { value: err, writable: true, configurable: true })
  return failed
}


// A body that is not JSON. An HTTP failure keeps its own error, with the
// response described; otherwise the code tells a wrong content type from
// malformed JSON.
/**
 * @param {Context} ctx
 * @param {Unreadable} res
 * @returns {Error}
 */
function unreadableBody(ctx, res) {
  const type = headerValue(res.headers, 'content-type')
  // Only text is quoted: bytes are a file's, by the model or by their type.
  const quoted = null != res.text && !isBinaryResponse(ctx.point, type)
  const detail = 'HTTP ' + res.status + ', content-type ' + (type || 'none') +
    ', user-agent ' + (ctx.utility.clean(ctx, headerValue(res.sent, 'user-agent')) || 'transport default') +
    (quoted ? ', body: ' + preview(ctx, res.text) : '')

  if (null != res.failed) {
    res.failed.message += ' (' + detail + ')'
    return res.failed
  }

  return '' === type || /json/i.test(type)
    ? ctx.error('response_json_invalid', 'response: body is not valid JSON (' + detail + ')')
    : ctx.error('response_content_type', 'response: expected JSON, got ' + type +
      ' (' + detail + ')')
}


// Cleaned whole: a secret the bound would split could leave its prefix.
/**
 * @param {Context} ctx
 * @param {unknown} text
 * @returns {string}
 */
function preview(ctx, text) {
  const flat = ctx.utility.clean(ctx, String(text).replace(/\s+/g, ' ').trim())
  return PREVIEW_LENGTH < flat.length ? flat.slice(0, PREVIEW_LENGTH) + '...' : flat
}


module.exports = {
  noBody,
  resultBody,
  unreadableBody,
}
