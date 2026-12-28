

const { BaseFeature } = require('../base/BaseFeature')


// Request/response capture for debugging: a bounded ring buffer (`max`) of
// per-operation traces on `client._debug.entries`, headers named in `redact`
// masked. With `trace` on, each entry also holds the context, the spec and
// the fetch definition, by step. `onEntry` receives each finished entry.
class DebugFeature extends BaseFeature {
  version = '0.0.1'
  name = 'debug'
  active = true

  _client
  _options = {}
  _entries = new WeakMap()


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active
    this._entries = new WeakMap()

    const client = this._client
    if (null == client._debug) {
      client._debug = { entries: [] }
    }
  }


  // A trace opens the entry with the call, so a call that stops before its
  // request is recorded too.
  PrePoint(ctx) {
    if (true === this._options.trace) {
      this._open(ctx).trace.context = this._context(ctx)
    }
  }


  PreRequest(ctx) {
    const spec = ctx.spec || {}
    const entry = this._open(ctx)
    entry.method = spec.method
    entry.url = spec.url || spec.path
    entry.headers = this._redact(ctx, spec.headers)

    // Copied now: a later hook adds to the live spec.
    if (null != entry.trace) {
      entry.trace.spec = {
        method: spec.method,
        url: spec.url,
        path: spec.path,
        params: { ...spec.params },
        query: { ...spec.query },
        headers: entry.headers,
        body: spec.body,
      }
    }
  }


  PreResponse(ctx) {
    const entry = this._entries.get(ctx)
    if (null == entry) {
      return
    }
    const response = ctx.response
    if (null != response) {
      entry.status = response.status
      entry.url = entry.url || (ctx.spec && ctx.spec.url)
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; trace.spec.body holds the payload.
    const fetchdef = ctx.out.fetchdef
    if (null != entry.trace && null != fetchdef) {
      entry.trace.fetchdef = {
        url: fetchdef.url,
        method: fetchdef.method,
        headers: this._redact(ctx, fetchdef.headers),
      }
      const size = this._size(fetchdef.body)
      if (null != size) {
        entry.trace.fetchdef.bodySize = size
      }
    }
  }


  PreDone(ctx) {
    this._finish(ctx, true)
  }


  PreUnexpected(ctx) {
    const entry = this._entries.get(ctx)
    if (null != entry && ctx.ctrl) {
      entry.error = ctx.ctrl.err && ctx.ctrl.err.message
    }
    this._finish(ctx, false)
  }


  _open(ctx) {
    let entry = this._entries.get(ctx)
    if (null == entry) {
      entry = {
        op: ((ctx.op && ctx.op.entity) || '_') + '.' + ((ctx.op && ctx.op.name) || '_'),
        correlationId: ctx.id,
        method: undefined,
        url: undefined,
        headers: undefined,
        start: this._now(),
        status: undefined,
        ok: undefined,
        durationMs: undefined,
        error: undefined,
      }
      if (true === this._options.trace) {
        entry.trace = {}
      }
      this._entries.set(ctx, entry)
    }
    return entry
  }


  // Names, never values: bounded whatever the call carries.
  _context(ctx) {
    const keys = (val) => null == val || 'object' !== typeof val ? [] : Object.keys(val).sort()
    return {
      op: ctx.op && ctx.op.name,
      entity: ctx.op && ctx.op.entity,
      match: keys(ctx.match),
      data: keys(ctx.data),
      reqmatch: keys(ctx.reqmatch),
      reqdata: keys(ctx.reqdata),
    }
  }


  _finish(ctx, ok) {
    let entry = this._entries.get(ctx)
    if (null == entry) {
      return
    }
    this._entries.delete(ctx)
    entry.ok = ok && (null == ctx.result || false !== ctx.result.ok)
    entry.durationMs = Math.max(0, this._now() - entry.start)
    if (null == entry.status && null != ctx.result) {
      entry.status = ctx.result.status
    }

    // The whole entry leaves through the buffer and the callback: the url
    // and the error message can carry a query credential the header mask
    // above never saw.
    entry = ctx.utility.clean(ctx, entry)

    const client = this._client
    const buf = client._debug.entries
    buf.push(entry)
    const max = null == this._options.max ? 100 : this._options.max
    while (0 < buf.length && max < buf.length) {
      buf.shift()
    }

    const onEntry = this._options.onEntry
    if ('function' === typeof onEntry) {
      try { onEntry(entry) } catch (_e) { }
    }
  }


  // The core clean rules apply (clean.keys, every registered value); the
  // feature's own `redact` list ADDS header names on top of them.
  _redact(ctx, headers) {
    if (null == headers) {
      return {}
    }
    const patterns = (this._options.redact || []).map((n) => String(n).toLowerCase())
    const out = {}
    for (const k of Object.keys(headers)) {
      out[k] = patterns.indexOf(k.toLowerCase()) >= 0 ? '[redacted]' : headers[k]
    }
    return ctx.utility.clean(ctx, out)
  }


  // Characters of a string, bytes of a byte value; none for any other body.
  _size(body) {
    if ('string' === typeof body) {
      return body.length
    }
    if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) {
      return body.byteLength
    }
    if ('undefined' !== typeof Blob && body instanceof Blob) {
      return body.size
    }
    return undefined
  }


  _now() {
    const now = this._options.now
    if ('function' === typeof now) {
      return now()
    }
    return Date.now()
  }
}


module.exports = {
  DebugFeature
}
