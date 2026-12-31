
import type { Context, FeatureOptions } from '../../types'
import type { ProjectNameSDK } from '../../ProjectNameSDK'

import { BaseFeature } from '../base/BaseFeature'
import { opAction, opFileKey, opKeys } from '../../utility/OpKeyUtility'
import { apiOrigin, bareOf, originOf } from '../../utility/OriginUtility'


class CostFeature extends BaseFeature {
  version = '0.0.1'
  name = 'cost'
  active = true

  _client?: ProjectNameSDK
  _options: any = {}
  _pending: WeakMap<object, any> = new WeakMap()
  _seq = 0


  init(ctx: Context, options: FeatureOptions): void | Promise<any> {
    this._client = ctx.client
    this._options = options || {}
    this.active = (options as any).active
    this._pending = new WeakMap()
    this._seq = 0

    const limit = this._limit()
    const client: any = this._client
    if (null == client._cost) {
      client._cost = {
        currency: this._options.currency || 'USD',
        total: { calls: 0, attempts: 0, amount: 0, reported: 0, estimated: 0 },
        // Keyed by a caller's string, so no prototype to collide with.
        ops: Object.create(null),
        actors: Object.create(null),
        budget: { limit, spent: 0, remaining: limit, exceeded: false },
        last: undefined,
      }
    }

    if (!this.active) {
      return
    }

    const self = this
    const utility = ctx.utility
    const inner = utility.fetcher

    utility.fetcher = async function (ctx2: any, url: string, fetchdef: any) {
      return null != bareOf(ctx2, url, fetchdef) ? inner(ctx2, url, fetchdef) :
        self._charge(ctx2, url, fetchdef, inner)
    }
  }


  // Budget gate. Runs before endpoint resolution, so a refused call costs
  // nothing at all.
  PrePoint(this: any, ctx: any) {
    if (!this.active) {
      return
    }

    if (null == this._pending.get(ctx)) {
      this._pending.set(ctx, this._newPending())
    }

    const limit = this._limit()
    if (0 >= limit) {
      return
    }

    const client: any = this._client
    const cost = client._cost
    if (cost.total.amount < limit) {
      return
    }

    cost.budget.exceeded = true

    if ('deny' !== this._options.onBudget) {
      return
    }

    const err = ctx.error('cost_budget',
      'Cost budget of ' + limit + ' ' + cost.currency + ' is spent (' +
      cost.total.amount + ' ' + cost.currency + ' used)')
    // Short-circuit endpoint resolution; the pipeline surfaces this error.
    ctx.out.point = err
    return err
  }


  async _charge(this: any, ctx: any, url: string, fetchdef: any, inner: any): Promise<any> {
    let res: any
    let threw = false

    // PrePoint's record. direct() and graphql() dispatch no hook to file it,
    // and an operation that has ended is filed already.
    const op = this._pending.get(ctx)
    const pending = null == op || op.closed ? this._newPending() : op
    pending.open++

    // A rejecting transport still costs an attempt. Without this, a run of
    // connection-level failures under `retry` (which catches the throw and
    // tries again) would be charged nothing at all, and an onBudget: 'deny'
    // ceiling could never stop it.
    try {
      res = await inner(ctx, url, fetchdef)
    }
    catch (err: any) {
      threw = true
      res = err
    }

    // An attempt still open when its operation ended was charged then.
    if (!pending.closed) {
      pending.open--
      this._tally(ctx, pending, res, url)
    }
    if (pending !== op) {
      this._commit(ctx, pending, null == op ?
        { key: '_.direct', entity: '_', op: 'direct' } : this._call(ctx), op)
    }

    if (threw) {
      throw res
    }

    return res
  }


  _newPending(this: any): any {
    return { attempts: 0, amount: 0, reported: 0, estimated: 0, source: 'none', open: 0, closed: false, called: false }
  }


  // Adds one attempt, priced by its answer where one was read.
  _tally(this: any, ctx: any, pending: any, res: any, url?: string) {
    const priced = this._price(ctx, res, url)
    const client: any = this._client

    pending.attempts++
    pending.amount += priced.amount
    pending[('header' === priced.source || 'body' === priced.source) ?
      'reported' : 'estimated'] += priced.amount
    pending.source = priced.source

    client._cost.total.attempts++
  }


  // Attribute the operation's spend once the call is finished.
  PreDone(this: any, ctx: any) {
    this._finish(ctx, true)
  }


  // A failed operation still spent the money, and PreDone never runs when the
  // pipeline throws. Committing is once-per-operation either way: whichever
  // hook fires first closes the pending entry.
  PreUnexpected(this: any, ctx: any) {
    this._finish(ctx, false)
  }


  _finish(this: any, ctx: any, done: boolean) {
    if (!this.active) {
      return
    }
    const pending = this._pending.get(ctx)
    if (null == pending || pending.closed) {
      return
    }
    pending.closed = true

    // An attempt the deadline gave up on was sent all the same: charged here,
    // as one that got no answer. It names the source only where no other did.
    const { source } = pending
    for (; 0 < pending.open; pending.open--) {
      this._tally(ctx, pending, undefined)
    }
    if ('none' !== source) {
      pending.source = source
    }

    if (!done && 0 === pending.attempts) {
      return
    }

    this._commit(ctx, pending, this._call(ctx))
  }


  // What the operation's spend is filed under.
  _call(this: any, ctx: any): any {
    return {
      key: opFileKey(ctx),
      entity: (ctx.op && ctx.op.entity) || '_',
      op: (ctx.op && ctx.op.name) || '_',
      action: opAction(ctx),
    }
  }


  // `call` names what the spend is filed under: its key, entity, op and action.
  // `ended` is the operation's own record, for an attempt sent after its end.
  _commit(this: any, ctx: any, pending: any, call: any, ended?: any) {
    const client: any = this._client
    const cost = client._cost

    let amount = pending.amount
    let reported = pending.reported
    let estimated = pending.estimated
    let source = pending.source

    // A body figure prices the whole call, so it replaces the per-attempt
    // estimate rather than adding to it — and, being server-stated, the
    // whole amount counts as reported.
    const body = null == ended ? this._body(ctx) : null
    if (null != body) {
      amount = body
      reported = body
      estimated = 0
      source = 'body'
    }

    this._spend(cost, amount, reported, estimated)
    const actor = (ctx.ctrl && ctx.ctrl.actor) || this._options.actor || 'anonymous'

    const filed = ended || pending
    const calls = filed.called ? 0 : 1
    filed.called = true
    cost.total.calls += calls
    this._bump(cost.ops, call.key, amount, calls)
    this._bump(cost.actors, actor, amount, calls)

    this._seq++
    const entry: any = {
      seq: this._seq,
      entity: call.entity,
      op: call.op,
      actor,
      amount,
      currency: cost.currency,
      source,
      attempts: pending.attempts,
    }
    if (null != call.action) {
      entry.action = call.action
    }
    const record = ctx.utility.clean(ctx, entry)
    cost.last = record

    const sink = this._options.sink
    if ('function' === typeof sink) {
      try { sink(record) } catch (_e) { }
    }
  }


  // Price one attempt: a header figure the API reported, else the rate table,
  // else the flat unit. A redirect can leave the answer with another origin;
  // one with no origin, which a transport given relative URLs reports, is the API's.
  _price(this: any, ctx: any, res: any, url?: string): any {
    const header = this._options.header
    const answered = 'string' === typeof res?.url && '' !== res.url ? res.url : url
    const foreign = null != answered && '' !== originOf(answered) && !apiOrigin(ctx, answered)
    if ('string' === typeof header && '' !== header && !foreign) {
      const v = this._header(res, header)
      if (null != v) {
        return { amount: v * this._perUnit(), source: 'header' }
      }
    }

    const rate = this._rate(ctx)
    if (null != rate) {
      return { amount: rate, source: 'table' }
    }

    const unit = this._options.unit
    if ('number' === typeof unit && 0 !== unit) {
      return { amount: unit, source: 'unit' }
    }

    return { amount: 0, source: 'none' }
  }


  // The rate table is keyed as rbac's rules are.
  _rate(this: any, ctx: any): number | null {
    const rates = this._options.rates || {}
    for (const key of opKeys(ctx)) {
      if ('number' === typeof rates[key]) {
        return rates[key]
      }
    }
    return null
  }


  // A usage figure from the parsed result body, priced by perUnit. Read
  // here, not at the transport seam, because the body is one-shot.
  _body(this: any, ctx: any): number | null {
    const path = this._options.path
    if ('string' !== typeof path || '' === path) {
      return null
    }
    const result = ctx.result
    if (null == result || null == result.body || 'object' !== typeof result.body) {
      return null
    }
    const v = ctx.utility.struct.getpath(result.body, path)
    const n = Number(v)
    if (null == v || isNaN(n)) {
      return null
    }
    return n * this._perUnit()
  }


  _spend(this: any, cost: any, amount: number, reported: number, estimated: number) {
    cost.total.amount += amount
    cost.total.reported += reported
    cost.total.estimated += estimated

    const limit = cost.budget.limit
    cost.budget.spent = cost.total.amount
    cost.budget.remaining = 0 < limit ? Math.max(0, limit - cost.total.amount) : 0
    if (0 < limit && cost.total.amount >= limit) {
      cost.budget.exceeded = true
    }
  }


  _bump(this: any, bucket: any, key: string, amount: number, calls: number) {
    let b = bucket[key]
    if (null == b) {
      b = bucket[key] = { calls: 0, amount: 0 }
    }
    b.calls += calls
    b.amount += amount
  }


  _header(this: any, res: any, name: string): number | null {
    if (null == res || null == res.headers) {
      return null
    }
    let v: any
    if ('function' === typeof res.headers.get) {
      v = res.headers.get(name.toLowerCase())
    }
    else {
      // A plain header map from a custom system.fetch keeps conventional
      // casing ('X-Request-Cost'), and HTTP header names are
      // case-insensitive, so scan rather than index. The go, perl and php
      // ports already do this.
      const lower = name.toLowerCase()
      for (const k of Object.keys(res.headers)) {
        if (k.toLowerCase() === lower) {
          v = res.headers[k]
          break
        }
      }
    }
    if (null == v) {
      return null
    }
    const n = Number(v)
    return isNaN(n) ? null : n
  }


  _perUnit(this: any): number {
    const p = this._options.perUnit
    return 'number' === typeof p ? p : 0
  }


  _limit(this: any): number {
    const b = this._options.budget
    return 'number' === typeof b ? b : 0
  }
}


export {
  CostFeature
}
