

const { BaseFeature } = require('../base/BaseFeature')


// W3C trace context: lowercase hex from the platform's random source, never all zeros.
function randomHex(bytes) {
  const buf = new Uint8Array(bytes)
  do {
    globalThis.crypto.getRandomValues(buf)
  } while (buf.every((b) => 0 === b))
  return Array.from(buf, (b) => b.toString(16).padStart(2, '0')).join('')
}


// Distributed-tracing telemetry. Opens a span per operation (PrePoint),
// propagates trace context to the server as W3C `traceparent` plus
// `X-Trace-Id` / `X-Span-Id` headers (PreRequest), and closes the span on
// completion (PreDone) or failure (PreUnexpected). Finished spans are kept
// on `client._telemetry.spans`; an `exporter` callback, when provided, is
// invoked with each finished span. Trace/span id generation and the clock
// are injectable for deterministic tests.
class TelemetryFeature extends BaseFeature {
  version = '0.0.1'
  name = 'telemetry'
  active = true

  _client
  _options = {}
  _spans = new WeakMap()


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active
    this._spans = new WeakMap()

    const client = this._client
    if (null == client._telemetry) {
      client._telemetry = { spans: [], active: 0 }
    }
  }


  PrePoint(ctx) {
    const span = {
      traceId: this._id('trace'),
      spanId: this._id('span'),
      correlationId: ctx.id,
      name: ((ctx.op && ctx.op.entity) || '_') + '.' + ((ctx.op && ctx.op.name) || '_'),
      start: this._now(),
      end: undefined,
      durationMs: undefined,
      ok: undefined,
    }
    this._spans.set(ctx, span)
    const client = this._client
    client._telemetry.active++
  }


  PreRequest(ctx) {
    const span = this._spans.get(ctx)
    const spec = ctx.spec
    if (null == span || null == spec) {
      return
    }
    if (null == spec.headers) {
      spec.headers = {}
    }
    const h = this._options.headers || {}
    const names = [h.trace || 'X-Trace-Id', h.span || 'X-Span-Id', h.parent || 'traceparent']
    spec.headers[names[0]] = span.traceId
    spec.headers[names[1]] = span.spanId
    spec.headers[names[2]] = '00-' + span.traceId + '-' + span.spanId + '-01'
    ctx.out.percall = [...(ctx.out.percall || []), ...names]
  }


  PreDone(ctx) {
    this._close(ctx, !!(ctx.result && false !== ctx.result.ok && null == ctx.result.err))
  }


  PreUnexpected(ctx) {
    this._close(ctx, false)
  }


  _close(ctx, ok) {
    // Close once per operation; a PreDone followed by a pipeline throw
    // (non-2xx) fires PreUnexpected too, which then finds no open span.
    const span = this._spans.get(ctx)
    if (null == span) {
      return
    }
    this._spans.delete(ctx)
    span.end = this._now()
    span.durationMs = Math.max(0, span.end - span.start)
    span.ok = ok

    const out = ctx.utility.clean(ctx, span)

    const client = this._client
    client._telemetry.active--
    const spans = client._telemetry.spans
    spans.push(out)
    const max = null == this._options.max ? 1000 : this._options.max
    while (0 < spans.length && max < spans.length) {
      spans.shift()
    }

    const exporter = this._options.exporter
    if ('function' === typeof exporter) {
      try { exporter(out) } catch (_e) { }
    }
  }


  _id(kind) {
    const idgen = this._options.idgen
    if ('function' === typeof idgen) {
      return idgen(kind)
    }
    return randomHex('trace' === kind ? 16 : 8)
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
  TelemetryFeature
}
