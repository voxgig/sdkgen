const { RAW_BODY } = require('../MediaUtility')
const { cancel, maxBuffer, readBounded, readText } = require('../ResultBodyUtility')
const { answeredFile } = require('../TransferUtility')

/** @typedef {InstanceType<typeof import('../../types').Context>} Context */


// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
/**
 * @param {Context} ctx
 * @returns {Promise<void>}
 */
async function readRaw(ctx) {
  const response = ctx.response
  const result = ctx.result
  const transfer = ctx.ctrl?.transfer

  if (true === ctx.point?.response?.binary) {
    result.body = undefined
    if ('function' === typeof transfer?.receive) {
      await transfer.receive(ctx, response)
    }
    else if ('read' === transfer?.direction) {
      // A file is a 200's body; any other answer is its status's error.
      if (200 !== response?.status) {
        await cancel(response?.body)
        throw ctx.error('request_status', 'request: ' + response?.status + ': ' +
          (response?.statusText ?? ''))
      }
      try {
        answeredFile(ctx, response?.headers, true)
      }
      catch (err) {
        await cancel(response?.body)
        throw err
      }
      transfer.bytes = await readBounded(ctx, response, maxBuffer(ctx), 'binary_too_large', true)
    }
    else {
      await cancel(response?.body)
    }
    return
  }

  const text = await readText(ctx, response)
  result.body = { [RAW_BODY]: text }
  result.text = text
}


module.exports = {
  readRaw,
}
