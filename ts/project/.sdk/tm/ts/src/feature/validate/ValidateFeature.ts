import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { ENTITYSPEC } from '../../Schema'

import { handleArg, paramValue } from '../../utility/ParamUtility'
import { bodyForm, queryForm, sentForm } from '../../utility/PlainUtility'
import { canonicalRequest } from '../../utility/TransformRequestUtility'

import { BaseFeature } from '../base/BaseFeature'
import { isBytes, isSource } from '../../utility/BinaryUtility'
import { RAW_BODY, isStream } from '../../utility/MediaUtility'


class ValidateFeature extends BaseFeature {
  version = '0.0.1'
  name = 'validate'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}
  _spec: Record<string, any> = {}

  _request = true
  _response = false
  _mode = 'throw'


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active

    this._request = false !== this._options.request
    this._response = true === this._options.response

    // FAIL CLOSED. Only the exact string 'report' selects report mode, so a
    // typo (`mode: 'thow'`) still rejects rather than silently turning
    // enforcement off — the failure nobody would notice. The option spec
    // rejects the typo outright; this is what happens if it ever does not.
    this._mode = 'report' === this._options.mode ? 'report' : 'throw'

    this._spec = true === this._options.strict ? close(ENTITYSPEC) : ENTITYSPEC
  }


  PreSpec(this: any, ctx: any) {
    // A link that the entity's record holds is used with no request of its own.
    if (!this.active || !this._request || ctx.transfer?.held) {
      return
    }

    const opname = (ctx.op && ctx.op.name) || ''
    const opspec = this._opSpec(ctx, opname)

    if (null == opspec) {
      return
    }

    const payload = this._payload(ctx, opname, opspec)
    const { spec: checked, errs: contenterrs } = liftedContent(ctx, opspec, payload)
    const errs = this._check(ctx, payload, checked, 'request', contenterrs)
    if (0 === errs.length || 'report' === this._mode) {
      return
    }

    const err = ctx.error('validate_failed',
      'Invalid ' + opname + ' request for entity "' + entname(ctx) + '": ' +
      errs.join('; '))
    ctx.out.spec = err
    return err
  }


  PreDone(this: any, ctx: any) {
    if (!this.active || !this._response) {
      return
    }

    const spec = this._entitySpec(ctx)
    if (null == spec || null == spec.data) {
      return
    }

    const resdata = ctx.result && ctx.result.resdata
    if (null == resdata) {
      return
    }

    // A list op returns many records and a load returns one; both are checked
    // against the same record spec, because they are the same entity.
    const records = Array.isArray(resdata) ? resdata : [resdata]
    const errs: string[] = []
    for (const record of records) {
      if (null == record) {
        continue
      }

      for (const e of this._check(ctx, unwrap(record), spec.data, 'response')) {
        errs.push(e)
      }
    }

    if (0 === errs.length || 'report' === this._mode) {
      return
    }

    const err = ctx.error('validate_failed',
      'Invalid response for entity "' + entname(ctx) + '": ' + errs.join('; '))

    ctx.result.ok = false
    ctx.result.err = err

    ctx.result.resdata = undefined

    return err
  }


  _payload(this: any, ctx: any, opname: string, opspec: any): Record<string, any> {
    const body = 'create' === opname || 'update' === opname || 'patch' === opname

    const base = body ? ctx.data : ctx.match
    const req = body ? ctx.reqdata : ctx.reqmatch

    const out: Record<string, any> = { ...(base || {}), ...(req || {}) }
    if (null != ctx.ctrl?.transfer) {
      handlePayload(ctx, opspec, out)
    }

    // `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the record.
    // makePoint reads it off this same argument and the request transformer
    // drops it before the body is built, so a spec built from the API's own
    // fields will never name it — and under `strict` every custom-action
    // call would be rejected for the one key that made it reachable.
    delete out.$action
    // Nor is `$body`, the raw request body.
    delete out.$body

    if (body) {
      return canonicalRequest(ctx.point, bodyForm(out))
    }

    // An object with a text of its own is that text, but in a query what it holds.
    const sent = queryForm(out, ctx.point)
    const args = ctx.point?.args || {}
    for (const { name } of ['params', 'header', 'cookie'].flatMap((kind) => args[kind] || [])) {
      if (undefined !== out[name]) {
        sent[name] = sentForm(out[name])
      }
    }
    return sent
  }


  // An operation's spec, and for a call that selects an action what that
  // action's own route takes laid over it.
  _opSpec(this: any, ctx: any, opname: string): any {
    const spec = this._entitySpec(ctx)
    const plain = spec?.op?.[opname]
    const own = spec?.action?.[opname]?.[ctx.point?.select?.$action]
    return null == plain || null == own ? plain : { ...plain, ...own }
  }


  _entitySpec(this: any, ctx: any): any {
    const name = entname(ctx)
    return Object.prototype.hasOwnProperty.call(this._spec, name) ? this._spec[name] : undefined
  }


  _check(this: any, ctx: any, data: any, spec: any, direction: string,
    prior: string[] = []): string[] {
    const struct = ctx.utility.struct
    const found: string[] = []

    try {
      struct.validate(data, spec, { errs: found })
    }
    catch (e: any) {
      // A spec this port cannot run at all (rather than a payload that fails
      // it) must not take the operation down with it: report it like any
      // other failure and let `mode` decide.
      found.push(e && e.message ? e.message : String(e))
    }

    const errs = [...prior, ...found]
    if (0 < errs.length && 'function' === typeof this._options.onInvalid) {
      try {
        this._options.onInvalid(ctx.utility.clean(ctx, {
          entity: entname(ctx),
          op: (ctx.op && ctx.op.name) || '',
          direction,
          errs,
          data,
        }))
      }
      catch (_e) { }
    }

    return errs
  }
}


// A call through a handle takes its arguments from the entity's match, which
// may hold one under the name it is sent by. One the spec does not name is
// the slot's own: it is left out, for strict to find no unknown key.
function handlePayload(ctx: any, spec: any, out: Record<string, any>): void {
  const point = ctx.point
  for (const kind of ['query', 'header', 'cookie']) {
    for (const arg of point?.args?.[kind] || []) {
      const val = handleArg(ctx, point, kind, arg)
      if (null != val) {
        delete out[arg.orig]
        delete out[arg.name]
        if (Object.prototype.hasOwnProperty.call(spec, arg.name)) {
          out[arg.name] = val
        }
      }
    }
  }
  for (const { name } of point?.args?.params || []) {
    const val = paramValue(ctx, point, name)
    if (null != val) {
      out[name] = val
    }
  }
}


// A binary field's value was lifted out of the data before this hook: it is
// checked as file content and described in the payload, never typed as text.
function liftedContent(ctx: any, opspec: any, payload: Record<string, any>):
  { spec: any, errs: string[] } {
  const sources = ctx.sources || {}
  const names = Object.keys(sources).filter((name) => RAW_BODY !== name)
  if (0 === names.length) {
    return { spec: opspec, errs: [] }
  }
  const spec = { ...opspec }
  const errs: string[] = []
  for (const name of names) {
    const desc = describeContent(sources[name])
    if (undefined === desc) {
      errs.push('Expected field ' + name + ' to be file content (a binary source, bytes or ' +
        'a string), but found ' + (Array.isArray(sources[name]) ? 'a list holding other values' :
          typeof sources[name]) + '.')
    }
    spec[name] = ANY
    payload[name] = desc
  }
  return { spec, errs }
}


function describeContent(value: any): any {
  if (Array.isArray(value)) {
    const items = value.filter((item: any) => null != item).map(describeContent)
    return items.includes(undefined) ? undefined : items
  }
  if (isSource(value)) {
    return 'function' === typeof value.toJSON ? value.toJSON() :
      { binary$: 'bytes', size: value.size, ...(value.type ? { type: value.type } : {}) }
  }
  if (isBytes(value)) {
    return { binary$: 'bytes', size: value.byteLength }
  }
  if ('string' === typeof value) {
    return { binary$: 'bytes', size: new TextEncoder().encode(value).byteLength }
  }
  if (isStream(value)) {
    return { binary$: 'stream' }
  }
  return undefined
}


function unwrap(record: any): any {
  if (null != record && 'function' === typeof record.data) {
    const data = record.data()
    if (null != data) {
      return data
    }
  }
  return record
}


function entname(ctx: any): string {
  return (ctx.entity && ctx.entity.name) || (ctx.op && ctx.op.entity) || ''
}


function close(node: any): any {
  if (Array.isArray(node)) {
    return node.map((n: any) => close(n))
  }

  if (null == node || 'object' !== typeof node) {
    return node
  }

  const out: Record<string, any> = {}
  for (const key of Object.keys(node)) {
    if (OPEN === key) {
      continue
    }
    out[key] = close(node[key])
  }

  return out
}


// Built rather than written, so the backticks cannot be lost in an edit.
const OPEN = String.fromCharCode(96) + '$OPEN' + String.fromCharCode(96)
const ANY = String.fromCharCode(96) + '$ANY' + String.fromCharCode(96)


export {
  ValidateFeature
}
