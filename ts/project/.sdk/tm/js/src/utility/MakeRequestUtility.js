
const { Response } = require('../Response')
const { Result } = require('../Result')
const { BodyPlan } = require('./BinaryUtility')
const { isStream, readStreamWithin } = require('./MediaUtility')
const { numericOption, registerLocation } = require('./TransferUtility')
const { OPTION, option } = require('./OptionUtility')

/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Response>} Response */

/**
 * @param {Context} ctx
 * @returns {Promise<Response | Error>}
 */
async function makeRequest(ctx) {
  // PreRequest feature hook has already provided a result.
  if (ctx.out.request) {
    return ctx.out.request
  }

  const spec = ctx.spec
  const utility = ctx.utility
  const fetcher = utility.fetcher
  const makeFetchDef = utility.makeFetchDef

  let response = new Response({})

  let result = new Result({})

  ctx.result = result

  if (null == spec) {
    return ctx.error('request_no_spec', 'Expected context spec property to be defined.')
  }

  try {
    const fetchdef = makeFetchDef(ctx)
    if (fetchdef instanceof Error) {
      throw fetchdef
    }

    if (true === fetchdef.signal?.aborted) {
      throw fetchdef.signal.reason
    }

    // A source's stream is never buffered.
    if (spec.body instanceof BodyPlan) {
      await spec.body.checkEmpty(fetchdef)
    }
    else if (isStream(fetchdef.body)) {
      fetchdef.body = await streamBytes(ctx, fetchdef.body, fetchdef.signal)
      delete fetchdef.duplex
    }

    // Not the transfer record, which later holds an in-memory read's bytes.
    if (ctx.ctrl.explain) {
      const { transfer: _transfer, reopen: _reopen, ...shown } = fetchdef
      ctx.ctrl.explain.fetchdef = shown
    }

    // What the transport is handed, for the hooks after this step.
    ctx.out.fetchdef = fetchdef

    spec.step = 'prerequest'

    const ask = () => fetcher(ctx, fetchdef.url, fetchdef)
    const ready = ctx.ctrl?.transfer?.ready
    const fetched = await ('function' === typeof ready ? ready(ctx, fetchdef.method, ask) : ask())

    if (null == fetched) {
      response = new Response({ err: ctx.error('request_no_response', 'response: undefined') })
    }
    else if (fetched instanceof Error) {
      response = new Response({ err: abortError(ctx, fetched) })
    }
    else {
      ctx.out.answerUrl = fetched.url || fetchdef.url
      registerLocation(ctx, fetchdef.url, fetched)
      response = new Response(fetched)
    }
  }
  catch (err) {
    response.err = abortError(ctx, err)
  }

  // A source that failed while the transport read it says why; the
  // transport's own report names only itself.
  const failure = spec.body instanceof BodyPlan ? spec.body.failure : undefined
  if (null != failure && null != response.err && true !== ctx.ctrl?.signal?.aborted) {
    response.err = failure
  }

  // A request answered before its body was read whole lets its sources go.
  if (spec.body instanceof BodyPlan) {
    spec.body.release().catch(() => undefined)
  }

  spec.step = 'postrequest'

  ctx.response = response

  return response
}

// A caller's bare stream can be read once; read into memory, within maxBuffer,
// so that a retry sends the same bytes.
/**
 * @param {Context} ctx
 * @param {any} stream
 * @param {any} [signal]
 * @returns {Promise<Uint8Array>}
 */
async function streamBytes(ctx, stream, signal) {
  const max = maxBuffer(ctx)
  const bytes = await readStreamWithin(stream, max, signal)
  if (null == bytes) {
    throw ctx.error('binary_too_large', 'A stream given as the body is read into memory ' +
      'before it is sent, and this one is longer than ' + OPTION['limit.buffer'].path +
      ' (' + max + ' bytes): send it as client.binary.stream(...), which the binary ' +
      'feature streams.')
  }
  return bytes
}


/**
 * @param {Context} ctx
 * @returns {number}
 */
function maxBuffer(ctx) {
  return numericOption(option(ctx, OPTION['limit.buffer']), 16777216)
}


// A request that failed once its signal aborted failed because of the abort.
/**
 * @param {Context} ctx
 * @param {any} err
 * @param {any} [signal]
 * @returns {any}
 */
function abortError(ctx, err, signal = ctx.ctrl?.signal) {
  if (true !== signal?.aborted) {
    return err
  }
  const abort = ctx.error('request_aborted', 'request aborted')
  // Not enumerable, as a native cause is: the reason is the caller's own value.
  Object.defineProperty(abort, 'cause', { value: signal.reason, writable: true, configurable: true })
  return abort
}

module.exports = {
  abortError,
  makeRequest,
  streamBytes,
}
