import { Context } from '../../types'
import { OPTSPEC } from '../../Schema'
import { OPTION, option } from '../OptionUtility'

import { isBytes, toBytes } from '../BinaryUtility'
import { RAW_BODY, headerInteger, headerValue, isStream } from '../MediaUtility'
import { answeredFile, bodyFailure, lengthFailure, numericOption } from '../TransferUtility'
import { getpath } from '../StructUtility'


function maxBuffer(ctx: Context): number {
  return numericOption(option(ctx, OPTION['limit.buffer']),
    numericOption(getpath(OPTSPEC, OPTION['limit.buffer'].path), 16777216))
}


async function cancel(body: any): Promise<void> {
  try {
    await body?.cancel?.()
  }
  catch (_e) { }
}


function tooLarge(ctx: Context, code: string, max: number, declared?: number): Error {
  return ctx.error(code, 'response: body ' + (null == declared ? 'is longer than' :
    'of ' + declared + ' bytes exceeds') + ' ' + OPTION['limit.buffer'].path + ' (' + max + ' bytes)')
}


// The whole body, refused past the bound: by its declared length before a
// byte is read, else by the count as it arrives. A file is held to its
// declared length as well, and a failed read of it is the SDK's.
async function readBounded(ctx: Context, response: any, max: number, code: string,
  file = false): Promise<Uint8Array> {
  const body = response?.body
  const stated = headerInteger(response?.headers, 'content-length')
  const declared = null === stated ? Infinity : stated

  if (null != declared && max < declared) {
    await cancel(body)
    throw tooLarge(ctx, code, max, null === stated ? undefined : declared)
  }

  const chunks: Uint8Array[] = []
  let count = 0
  let refused: any = undefined
  const take = async (chunk: any) => {
    const bytes = 'string' === typeof chunk || isBytes(chunk) ? toBytes(chunk) :
      toBytes(String(chunk))
    count += bytes.byteLength
    if (max < count) {
      throw (refused = tooLarge(ctx, code, max))
    }
    const over = file ? lengthFailure(ctx, count, stated ?? undefined, false) : undefined
    if (null != over) {
      throw (refused = over)
    }
    chunks.push(bytes)
  }

  try {
    await readAll(ctx, body, response, take, max, code)
  }
  catch (err) {
    throw file && err !== refused ? bodyFailure(ctx, err, count, stated ?? undefined) : err
  }
  const short = file ? lengthFailure(ctx, count, stated ?? undefined, true) : undefined
  if (null != short) {
    throw short
  }

  const out = new Uint8Array(count)
  let at = 0
  for (const chunk of chunks) {
    out.set(chunk, at)
    at += chunk.byteLength
  }
  return out
}


async function readAll(ctx: Context, body: any, response: any, take: (chunk: any) => Promise<void>,
  max: number, code: string): Promise<void> {
  if ('undefined' !== typeof ReadableStream && body instanceof ReadableStream) {
    const reader = body.getReader()
    try {
      for (; ;) {
        const { done, value } = await reader.read()
        if (done) {
          break
        }
        await take(value)
      }
    }
    catch (err) {
      await reader.cancel().catch(() => undefined)
      throw err
    }
  }
  else if (isStream(body)) {
    for await (const chunk of body) {
      await take(chunk)
    }
  }
  else if ('undefined' !== typeof Blob && body instanceof Blob) {
    if (max < body.size) {
      throw tooLarge(ctx, code, max, body.size)
    }
    await take(new Uint8Array(await body.arrayBuffer()))
  }
  else if (null != body) {
    await take(body)
  }
  else if ('function' === typeof response?.text) {
    const text = await response.text()
    if (null != text) {
      await take(text)
    }
  }
}


// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
async function readRaw(ctx: Context): Promise<void> {
  const response: any = ctx.response
  const result: any = ctx.result
  const transfer = ctx.ctrl?.transfer
  const max = maxBuffer(ctx)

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
      transfer.bytes = await readBounded(ctx, response, max, 'binary_too_large', true)
    }
    else {
      await cancel(response?.body)
    }
    return
  }

  const bytes = await readBounded(ctx, response, max, 'response_too_large')
  const text = new TextDecoder().decode(bytes)
  result.body = { [RAW_BODY]: text }
  result.text = text
}


export {
  maxBuffer,
  readBounded,
  readRaw,
}
