
const { inspect } = require('node:util')
const { BinarySourceBase, binary, isSource, sourceIn } = require('./utility/BinaryUtility')
const { RAW_BODY, isRawValue, isStream } = require('./utility/MediaUtility')
const { sentForm } = require('./utility/PlainUtility')


function isFile(val) {
  return isSource(val) || isRawValue(val)
}


function holdsFile(struct, val) {
  return isFile(val) || (struct.isnode(val) &&
    Object.values(val).some((item) => holdsFile(struct, item)))
}


// A copy of a match, but for its files, each of which is what `file` gives.
function matchCopy(struct, val, file) {
  if (isFile(val)) {
    return file(val)
  }
  if (!holdsFile(struct, val)) {
    return struct.clone(val)
  }
  return struct.islist(val) ? val.map((item) => matchCopy(struct, item, file)) :
    Object.fromEntries(Object.entries(val).map(([name, item]) =>
      [name, matchCopy(struct, item, file)]))
}


// The entity holds a file as it came, for a call to send.
function asGiven(file) {
  return file
}


// A reader gets what a file is, never its content.
function described(file) {
  return file instanceof BinarySourceBase ? file.toJSON() :
    isStream(file) ? { binary$: 'stream' } : binary.bytes(file).toJSON()
}


// TODO: needs Entity superclass
class ProjectNameEntityBase {
  name = ''
  name_ = ''
  Name = ''

  _client
  _utility
  _entopts
  _data
  _match
  _entctx


  // `active` is the one entity option; any other member of the accessor's
  // argument starts the match, so `client.Moon({ planet_id })` names the parent.
  constructor(client, entarg) {
    const entopts = {}
    const match = {}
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
    this._deleted = false
    this._match = matchCopy(this._utility.struct, sentForm(match), asGiven)

    const makeContext = this._utility.makeContext

    this._entctx = makeContext({
      entity: this,
      entopts,
    }, client._rootctx)

    const featureHook = this._utility.featureHook
    featureHook(this._entctx, 'PostConstructEntity')
  }


  // True once a remove has marked this instance deleted. A remove
  // resolves to the entity like every other operation, and the instance KEEPS
  // the data it held — a caller can still read what was deleted — but it is
  // no longer a live record.
  markDeleted() {
    this._deleted = true
  }


  deleted() {
    return true === this._deleted
  }


  entopts() {
    return this._utility.struct.merge([{}, this._entopts])
  }

  client() {
    return this._client
  }


  data(data) {
    this._absorb(data)
    return this._utility.struct.clone(this._data)
  }


  // data() without the copy it hands back, for a listed record: makeResult
  // keeps the entity, not the copy.
  _absorb(data) {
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


  match(match) {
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


  // Streaming operations. Runs `action` through the full pipeline and returns
  // an async iterator over result items, so the `streaming` feature's
  // incremental output, when that feature is active, is reachable from a
  // generated entity (a normal op call materialises the whole result).
  // `callopts` parameterises the call:
  //   - iterate the yielded items/chunks (from the streaming feature when
  //     active, else the materialised items);
  //   - `ctrl` (pipeline control) and `signal` (AbortSignal) are honoured:
  //     an abort cancels the request and ends the iteration.
  async *stream(action, args, callopts) {
    const utility = this._utility
    const {
      makeContext, done, featureHook,
      // The registry name is `makeError`; `error` is the local alias.
      makeError: error,
    } = utility

    callopts = callopts || {}
    const ctrl = { ...(callopts.ctrl || {}), stream: callopts }
    if (null != callopts.signal) {
      ctrl.signal = callopts.signal
    }
    const signal = ctrl.signal

    const ctx = makeContext({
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
      const result = ctx.result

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
    catch (err) {
      // What a hook throws here must not escape the cleaning below.
      try {
        if (!ctx.unexpectedFired) {
          const fres = featureHook(ctx, 'PreUnexpected')
          if (fres instanceof Promise) { await fres }
        }
      }
      catch (hookerr) {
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
  async _streamSteps(ctx) {
    const {
      featureHook, makePoint, makeSpec, makeRequest, makeResponse, makeResult,
    } = this._utility

    let fres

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
  async _lateDone(ctx) {
    try {
      const fres = this._utility.featureHook(ctx, 'PreDone')
      if (fres instanceof Promise) { await fres }
    }
    catch (err) {
      const e = this._unexpected(ctx, err)
      if (e) { throw e }
    }
  }


  toJSON() {
    const struct = this._utility.struct
  // The marker is NAMESPACED. It used to be `entity$` — a short, generic
  // name, and the `$`-suffix convention is not unique to sdkgen. Seneca uses
  // `entity$` on its own entities to hold the canon, so an SDK record fed
  // into `entize` silently overwrote it and produced entities claiming a
  // canon that does not exist: no error, just wrong entities.
    return struct.merge([{}, struct.getdef(this._data, {}), { 'voxgig$entity': this.Name }])
  }


  toString() {
    return this.Name + ' ' + this._utility.struct.jsonify(this._data)
  }


  [inspect.custom]() {
    return this.toString()
  }


  _unexpected(ctx, err) {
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


module.exports = {
  ProjectNameEntityBase
}
