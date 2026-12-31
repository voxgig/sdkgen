
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { opFileKey } from '../../utility/OpKeyUtility'
import { transferMoved } from '../../utility/TransferUtility'


class MetricsFeature extends BaseFeature {
  version = '0.0.1'
  name = 'metrics'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}
  _starts: WeakMap<object, number> = new WeakMap()


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active
    this._starts = new WeakMap()

    const client: any = this._client
    if (null == client._metrics) {
      client._metrics = {
        total: { count: 0, ok: 0, err: 0, totalMs: 0, maxMs: 0 },
        ops: Object.create(null),
      }
    }
  }


  PrePoint(this: any, ctx: any) {
    this._starts.set(ctx, this._now())
  }


  PreDone(this: any, ctx: any) {
    // Classify by the actual result: a 4xx/5xx that flows through still
    // reaches PreDone before the pipeline throws.
    this._record(ctx, !!(ctx.result && false !== ctx.result.ok && null == ctx.result.err))
  }


  PreUnexpected(this: any, ctx: any) {
    this._record(ctx, false)
  }


  _record(this: any, ctx: any, ok: boolean) {
    // Record once per operation. When a non-2xx result reaches PreDone the
    // pipeline then throws, firing PreUnexpected too; the missing start
    // marker makes the second call a no-op.
    if (!this._starts.has(ctx)) {
      return
    }
    const start = this._starts.get(ctx)
    const dur = null == start ? 0 : Math.max(0, this._now() - start)
    this._starts.delete(ctx)

    const client: any = this._client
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
  _counters(this: any, ctx: any, m: any): any {
    const clean = ctx.utility.clean
    const ops: any = Object.create(null)
    for (const name of Object.keys(m.ops)) {
      ops[name] = clean(ctx, m.ops[name])
    }
    return { total: clean(ctx, m.total), ops }
  }


  _bump(this: any, bucket: any, ok: boolean, dur: number) {
    bucket.count++
    bucket[ok ? 'ok' : 'err']++
    bucket.totalMs += dur
    if (dur > bucket.maxMs) {
      bucket.maxMs = dur
    }
  }


  _now(this: any): number {
    const now = this._options.now
    if ('function' === typeof now) {
      return now()
    }
    return Date.now()
  }
}


export {
  MetricsFeature
}
