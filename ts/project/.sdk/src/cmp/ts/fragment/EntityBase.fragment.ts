
import { inspect } from 'node:util'

import {
  ProjectNameSDK,
} from './ProjectNameSDK'

import {
  Utility
} from './utility/Utility'

import { BinarySourceBase, binary, isSource, sourceIn } from './utility/BinaryUtility'
import { RAW_BODY, isRawValue, isStream } from './utility/MediaUtility'
import { sentForm } from './utility/PlainUtility'

import type {
  Context,
} from './types'


function isFile(val: any): boolean {
  return isSource(val) || isRawValue(val)
}


function holdsFile(struct: any, val: any): boolean {
  return isFile(val) || (struct.isnode(val) &&
    Object.values(val).some((item) => holdsFile(struct, item)))
}


// A copy of a match, but for its files, each of which is what `file` gives.
function matchCopy(struct: any, val: any, file: (file: any) => any): any {
  if (isFile(val)) {
    return file(val)
  }
  if (!holdsFile(struct, val)) {
    return struct.clone(val)
  }
  return struct.islist(val) ? val.map((item: any) => matchCopy(struct, item, file)) :
    Object.fromEntries(Object.entries(val).map(([name, item]) =>
      [name, matchCopy(struct, item, file)]))
}


// The entity holds a file as it came, for a call to send.
function asGiven(file: any): any {
  return file
}


// A reader gets what a file is, never its content.
function described(file: any): any {
  return file instanceof BinarySourceBase ? file.toJSON() :
    isStream(file) ? { binary$: 'stream' } : binary.bytes(file).toJSON()
}


class ProjectNameEntityBase<D = any, M = Partial<D>> {
  name = ''
  name_ = ''
  Name = ''

  _client: ProjectNameSDK
  _utility: Utility
  _entopts: any
  // `_data` holds accreted partial state (it starts `{}` and fills in as ops
  // resolve), so it is `Partial<D>` — the full `D` is only asserted at the
  // `data()` return boundary. `M` also takes each route's path parameters.
  _data: Partial<D>
  _match: M
  _entctx: Context

  _deleted: boolean


  // `active` is the one entity option; any other member of the accessor's
  // argument starts the match, so `client.Moon({ planet_id })` names the parent.
  constructor(client: ProjectNameSDK, entarg: any) {
    const entopts: any = {}
    const match: any = {}
    for (const [key, val] of Object.entries(entarg || {})) {
      if ('active' === key) {
        entopts[key] = val
      }
      else {
        match[key] = val
      }
    }
    entopts.active = false !== entopts.active

    this._client = client
    this._entopts = entopts
    // The client's own utility, as every context of the client holds it.
    this._utility = client._rootctx.utility
    this._data = {}
    this._match = matchCopy(this._utility.struct, sentForm(match), asGiven)
    this._deleted = false

    const makeContext = this._utility.makeContext

    this._entctx = makeContext({
      entity: this,
      entopts,
    }, client._rootctx)

    const featureHook = this._utility.featureHook
    featureHook(this._entctx, 'PostConstructEntity')
  }

  // True once a remove has marked this instance deleted. A remove resolves
  // to the entity like every other operation, so this is how a caller tells
  // a removed record from a live one.
  markDeleted(this: any): void {
    this._deleted = true
  }


  deleted(this: any): boolean {
    return true === this._deleted
  }


  entopts() {
    return this._utility.struct.merge([{}, this._entopts])
  }

  client() {
    return this._client
  }


  data(this: any, data?: Partial<D>): D {
    this._absorb(data)
    return this._utility.struct.clone(this._data)
  }


  // data() without the copy it hands back, for a listed record: makeResult
  // keeps the entity, not the copy.
  _absorb(this: any, data?: Partial<D>): void {
    const struct = this._utility.struct
    const featureHook = this._utility.featureHook

    if (null != data) {
      // A record never holds bytes or a source: they move with an operation.
      const stray = sourceIn(data)
      if (null != stray) {
        throw this._entctx.error('binary_source_refused', 'A binary source was passed to ' +
          'data() in "' + stray + '": a record never holds one. Send it with the operation ' +
          'that declares the field, or with entity.binary(slot).put().')
      }
      this._data = struct.clone(data)
      featureHook(this._entctx, 'SetData')
    }

    featureHook(this._entctx, 'GetData')
  }


  match(this: any, match?: M): M {
    const struct = this._utility.struct
    const featureHook = this._utility.featureHook

    if (null != match) {
      this._match = matchCopy(struct, sentForm(match, match), asGiven)
      featureHook(this._entctx, 'SetMatch')
    }

    featureHook(this._entctx, 'GetMatch')
    const out = matchCopy(struct, this._match, described)
    // Text shows its content, and this is a body to send.
    if ('string' === typeof out?.[RAW_BODY]) {
      out[RAW_BODY] = described(out[RAW_BODY])
    }

    return out
  }


  async *stream(this: any, action: string, args?: any, callopts?: any): AsyncGenerator<any> {
    const utility = this._utility
    const {
      makeContext, done, featureHook,
      // The registry name is `makeError`; `error` is the local alias.
      makeError: error,
    } = utility

    callopts = callopts || {}
    const ctrl: any = { ...(callopts.ctrl || {}), stream: callopts }
    if (null != callopts.signal) {
      ctrl.signal = callopts.signal
    }
    const signal = ctrl.signal

    const ctx: Context = makeContext({
      opname: action,
      ctrl,
      match: this._match,
      data: this._data,
      ...(args || {}),
    }, this._entctx)

    let predone = false

    try {
      const failed = await this._streamSteps(ctx)
      if (null == failed) {
        predone = true
        const fres = featureHook(ctx, 'PreDone')
        if (fres instanceof Promise) { await fres }
      }
      const result: any = ctx.result

      // Inbound: prefer the streaming feature's incremental iterator; else
      // fall back to the materialised items so `stream` always yields.
      if (null == failed && result && 'function' === typeof result.stream) {
        // done() does not run on this path, so its record is cleaned here.
        utility.cleanExplain(ctx)
        for await (const item of result.stream()) {
          if (signal && signal.aborted) { return }
          yield item
        }
      }
      else {
        // A failed step leaves through makeError, as an operation's does.
        const data = null == failed ? done(ctx) : error(ctx, failed)
        const items = Array.isArray(data) ? data : (null == data ? [] : [data])
        for (const item of items) {
          if (signal && signal.aborted) { return }
          yield item
        }
      }
    }
    catch (err: any) {
      // What a hook throws here must not escape the cleaning below.
      try {
        if (!ctx.unexpectedFired) {
          const fres = featureHook(ctx, 'PreUnexpected')
          if (fres instanceof Promise) { await fres }
        }
      }
      catch (hookerr: any) {
        err = hookerr
      }

      // An abort ends the stream quietly, whenever it lands.
      const e = this._unexpected(ctx, err)
      if (e && true !== signal?.aborted) { throw e }
    }
    finally {
      if (!predone) {
        await this._lateDone(ctx)
      }
    }
  }


  // The steps before PreDone, with their hooks; the first that fails
  // hands back its error.
  async _streamSteps(this: any, ctx: Context): Promise<Error | undefined> {
    const {
      featureHook, makePoint, makeSpec, makeRequest, makeResponse, makeResult,
    } = this._utility

    let fres: any

    fres = featureHook(ctx, 'PrePoint'); if (fres instanceof Promise) { await fres }
    ctx.out.point = makePoint(ctx); if (ctx.out.point instanceof Error) { return ctx.out.point }

    fres = featureHook(ctx, 'PreSpec'); if (fres instanceof Promise) { await fres }
    ctx.out.spec = makeSpec(ctx); if (ctx.out.spec instanceof Error) { return ctx.out.spec }

    fres = featureHook(ctx, 'PreRequest'); if (fres instanceof Promise) { await fres }
    ctx.out.request = await makeRequest(ctx); if (ctx.out.request instanceof Error) { return ctx.out.request }

    fres = featureHook(ctx, 'PreResponse'); if (fres instanceof Promise) { await fres }
    ctx.out.response = await makeResponse(ctx); if (ctx.out.response instanceof Error) { return ctx.out.response }

    fres = featureHook(ctx, 'PreResult'); if (fres instanceof Promise) { await fres }
    ctx.out.result = await makeResult(ctx); if (ctx.out.result instanceof Error) { return ctx.out.result }
  }


  // PreDone on an exit that left before it. What the hook throws leaves
  // cleaned, in place of the error already on its way out.
  async _lateDone(this: any, ctx: Context) {
    try {
      const fres = this._utility.featureHook(ctx, 'PreDone')
      if (fres instanceof Promise) { await fres }
    }
    catch (err: any) {
      const e = this._unexpected(ctx, err)
      if (e) { throw e }
    }
  }


  toJSON() {
    const struct = this._utility.struct
    return struct.merge([{}, struct.getdef(this._data, {}), { 'voxgig$entity': this.Name }])
  }


  toString() {
    return this.Name + ' ' + this._utility.struct.jsonify(this._data)
  }


  [inspect.custom]() {
    return this.toString()
  }


  _unexpected(this: any, ctx: Context, err: any) {
    const clean = this._utility.clean
    const struct = this._utility.struct

    const clone = struct.clone
    const merge = struct.merge

    const ctrl = ctx.ctrl

    ctrl.err = err

    if (ctrl.explain) {
      this._utility.cleanExplain(ctx)

      if (null != ctx.result && null != ctx.result.err) {
        ctrl.explain.err = clean(ctx, merge([
          clone({ err: ctx.result.err }).err,
          {
            message: ctx.result.err.message,
            stack: ctx.result.err.stack,
          }]))
      }

      const cleanerr = clean(ctx, merge([
        clone({ err }).err,
        {
          message: err.message,
          stack: err.stack,
        }]))

      if (null == ctrl.explain.err) {
        ctrl.explain.err = cleanerr
      }
      else if (ctrl.explain.err.message != cleanerr.message) {
        ctrl.explain.unexpected = cleanerr
      }
    }

    if (false === ctrl.throw) {
      return undefined
    }

    // An error a hook threw never passed through makeError.
    return clean(ctx, err)
  }

}


export {
  ProjectNameEntityBase
}
