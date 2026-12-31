

const { BaseFeature } = require('../base/BaseFeature')
const { opFileKey } = require('../../utility/OpKeyUtility')
const { transferMoved } = require('../../utility/TransferUtility')


// Statistics capture. Records per-operation counters and latency for every
// call: totals plus a breakdown keyed by `<entity>.<op>`, or
// `<entity>.<op>:<action>` for a custom action. Timing starts at
// endpoint resolution (PrePoint) and stops when the call returns (PreDone)
// or throws (PreUnexpected). Aggregates live on `client._metrics`; a `sink`
// callback, when provided, is given a copy of them after each operation. The
// clock is injectable (`now`) for deterministic tests.
class MetricsFeature extends BaseFeature {
  version = '0.0.1'
  name = 'metrics'
  active = true

  _client
  _options = {}
  _starts = new WeakMap()


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active
    this._starts = new WeakMap()

    const client = this._client
    if (null == client._metrics) {
      client._metrics = {
        total: { count: 0, ok: 0, err: 0, totalMs: 0, maxMs: 0 },
        ops: Object.create(null),
      }
    }
  }


  PrePoint(ctx) {
    this._starts.set(ctx, this._now())
  }


  PreDone(ctx) {
    // Classify by the actual result: a 4xx/5xx that flows through still
    // reaches PreDone before the pipeline throws.
    this._record(ctx, !!(ctx.result && false !== ctx.result.ok && null == ctx.result.err))
  }


  PreUnexpected(ctx) {
    this._record(ctx, false)
  }


  _record(ctx, ok) {
    // Record once per operation. When a non-2xx result reaches PreDone the
    // pipeline then throws, firing PreUnexpected too; the missing start
    // marker makes the second call a no-op.
    if (!this._starts.has(ctx)) {
      return
    }
    const start = this._starts.get(ctx)
    const dur = null == start ? 0 : Math.max(0, this._now() - start)
    this._starts.delete(ctx)

    const client = this._client
    const m = client._metrics
    const key = opFileKey(ctx)

    let op = m.ops[key]
    if (null == op) {
      op = m.ops[key] = { count: 0, ok: 0, err: 0, totalMs: 0, maxMs: 0 }
    }

    this._bump(m.total, ok, dur)
    this._bump(op, ok, dur)

    // Bytes a file transfer moved, beside the counts; never the bytes.
    const moved = transferMoved(ctx)
    if ('number' === typeof moved?.bytes) {
      for (const bucket of [m.total, op]) {
        const way = 'read' === moved.direction ? 'read' : 'written'
        bucket.bytes = bucket.bytes || { read: 0, written: 0 }
        bucket.bytes[way] += moved.bytes
      }
    }
    if ('link' === moved?.via) {
      for (const bucket of [m.total, op]) {
        bucket.via = { link: (bucket.via?.link || 0) + 1 }
      }
    }

    const sink = this._options.sink
    if ('function' === typeof sink) {
      try { sink(this._counters(ctx, m)) } catch (_e) { }
    }
  }


  // An operation name is a name, not a field: each bucket is cleaned on its
  // own, so a sensitive word in the name cannot mask the counters under it.
  _counters(ctx, m) {
    const clean = ctx.utility.clean
    const ops = Object.create(null)
    for (const name of Object.keys(m.ops)) {
      ops[name] = clean(ctx, m.ops[name])
    }
    return { total: clean(ctx, m.total), ops }
  }


  _bump(bucket, ok, dur) {
    bucket.count++
    bucket[ok ? 'ok' : 'err']++
    bucket.totalMs += dur
    if (dur > bucket.maxMs) {
      bucket.maxMs = dur
    }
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
  MetricsFeature
}
