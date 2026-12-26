
import { Context, Result, Spec } from '../types'

import { BodyPlan } from './BinaryUtility'
import { isJsonRequest, isRawValue, isStream, defineHeader } from './MediaUtility'
import { dropHeaders, ownNames, placed } from './PrepareHeadersUtility'


function makeFetchDef(ctx: Context): Record<string, any> | Error {
  const spec = ctx.spec
  const utility = ctx.utility
  const makeUrl = utility.makeUrl
  const struct = utility.struct
  const jsonify = struct.jsonify

  if (null == spec) {
    return ctx.error('fetchdef_no_spec', 'Expected context spec property to be defined.')
  }

  if (null == ctx.result) {
    ctx.result = new Result({})
  }

  spec.step = 'prepare'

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

  if (null != ctx.transfer) {
    fetchdef.transfer = ctx.transfer
  }

  // The core read, without the binary feature, asks for the bytes as stored.
  if ('read' === ctx.transfer?.direction && 'function' !== typeof ctx.transfer.receive) {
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
    // A JSON point's body is JSON whatever its value; a scalar elsewhere goes as given.
    fetchdef.body = isRawValue(body) || ('object' !== typeof body && !isJsonRequest(ctx.point)) ?
      body : jsonify(body, { indent: 0 })

    // Node's fetch refuses a stream body without it.
    if (isStream(body)) {
      fetchdef.duplex = 'half'
    }
  }

  return fetchdef
}


// A server may refuse a content type without a body. A GET, where none does,
// keeps the client's, and a call that passes a type itself keeps its own.
function dropUnusedType(ctx: Context, spec: Spec): void {
  const bare = null == spec.body &&
    ('DELETE' === spec.method || 'none' === ctx.point?.body?.kind)
  if (bare && !ownNames(ctx).includes(placed('header', 'content-type'))) {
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
  makeFetchDef
}
