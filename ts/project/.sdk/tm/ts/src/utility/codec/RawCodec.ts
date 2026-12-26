import { Context } from '../../types'

import { RAW_BODY } from '../MediaUtility'
import { cancel, maxBuffer, readBounded, readText } from '../ResultBodyUtility'
import { answeredFile } from '../TransferUtility'


// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
async function readRaw(ctx: Context): Promise<void> {
  const response: any = ctx.response
  const result: any = ctx.result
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


export {
  readRaw,
}
