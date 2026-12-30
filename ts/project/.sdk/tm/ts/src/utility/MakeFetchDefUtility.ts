
import { Context, Result, Spec } from '../types'

import { BodyPlan } from './BinaryUtility'
import { isForm, isJsonRequest, isRawValue, isStream, defineHeader } from './MediaUtility'
import { bodyForm, jsonBody, plainRecord, queryForm } from './PlainUtility'
import { dropHeaders, ownNames, placed } from './PrepareHeadersUtility'
import { transferOf } from './TransferUtility'


function makeFetchDef(ctx: Context): Record<string, any> | Error {
  const spec = ctx.spec
  const utility = ctx.utility
  const makeUrl = utility.makeUrl

  if (null == spec) {
    return ctx.error('fetchdef_no_spec', 'Expected context spec property to be defined.')
  }

  if (null == ctx.result) {
    ctx.result = new Result({})
  }

  spec.step = 'prepare'

  // A hook may have set these.
  spec.params = plainRecord(spec.params)
  spec.query = queryForm(spec.query)

  const url = makeUrl(ctx)
  if (url instanceof Error) {
    return url
  }

  spec.url = url
  dropUnusedType(ctx, spec)

  const fetchdef: Record<string, any> = {
    url,
    method: spec.method,
    headers: spec.headers,
  }

  if (null != ctx.ctrl?.signal) {
    fetchdef.signal = ctx.ctrl.signal
  }

  const transfer = transferOf(ctx)
  if (null != transfer) {
    fetchdef.transfer = transfer
  }

  // The core read, without the binary feature, asks for the bytes as stored.
  if ('read' === transfer?.direction && 'function' !== typeof transfer.receive) {
    const headers: Record<string, any> = {}
    for (const [name, value] of Object.entries(fetchdef.headers || {})) {
      if ('accept-encoding' !== name.toLowerCase()) {
        defineHeader(headers, name, value)
      }
    }
    headers['accept-encoding'] = 'identity'
    fetchdef.headers = headers
  }

  if (spec.body instanceof BodyPlan) {
    const spent = spec.body.parts.some((part: any) => true === part?.spent)
    if (spent) {
      return ctx.error('binary_source_spent', 'A stream source is read once, and this one ' +
        'has been: build a new one to send it again.')
    }
    planBody(ctx, spec.body, fetchdef)
  }
  else if (null != spec.body) {
    const body = spec.body
    // A JSON point's body is JSON whatever its value; a scalar elsewhere goes as its text.
    fetchdef.body = isRawValue(body) || isForm(body) ? body :
      'object' === typeof body || isJsonRequest(ctx.point) ? jsonBody(body) :
        ['number', 'boolean', 'bigint'].includes(typeof body) ? String(body) : body
    if (fetchdef.body instanceof Error) {
      // The error holds a copy of the body, which one that holds itself would never end.
      spec.body = bodyForm(body)
      return ctx.error('request_body_encode', fetchdef.body.message)
    }

    // Node's fetch refuses a stream body without it.
    if (isStream(body)) {
      fetchdef.duplex = 'half'
    }
  }

  return fetchdef
}


// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's. fetch states a form's own type. A call that
// passes a type itself keeps it.
function dropUnusedType(ctx: Context, spec: Spec): void {
  const bare = null == spec.body && !['GET', 'HEAD'].includes(spec.method)
  if ((bare || isForm(spec.body)) && !ownNames(ctx).includes(placed('header', 'content-type'))) {
    dropHeaders(spec.headers, ['content-type'])
  }
}


// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
function planBody(ctx: Context, plan: BodyPlan, fetchdef: any) {
  fetchdef.body = plan.open(ctx)
  fetchdef.duplex = 'half'
  const size = plan.size
  const headers: Record<string, any> = {}
  for (const [name, value] of Object.entries(fetchdef.headers || {})) {
    if ('content-length' !== name.toLowerCase()) {
      defineHeader(headers, name, value)
    }
  }
  if (null != size) {
    headers['content-length'] = String(size)
  }
  fetchdef.headers = headers
  if (plan.replayable) {
    fetchdef.reopen = () => plan.open(ctx)
  }
}


export {
  makeFetchDef,
  planBody,
}
