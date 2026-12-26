

const { BaseFeature } = require('../base/BaseFeature')
const { opAction, opFileKey, opKeys } = require('../../utility/OpKeyUtility')
const { apiOrigin, bareOf, originOf } = require('../../utility/OriginUtility')


// Cost tracking and spend budget. Uses BOTH seams, which is the point of
// the feature: money is spent per HTTP ATTEMPT (a retried call is charged
// again, because the upstream API charges it again), but it is owed by an
// OPERATION. So the transport wrap prices each attempt, and PreDone
// attributes the running total to `<entity>.<op>` (with `:<action>` for a
// custom action) and to the caller
// (`ctrl.actor`, the same actor the audit feature records).
//
// The price of an attempt comes from the first source that answers:
// a response header (`header` x `perUnit`), the rate table (`rates`, keyed
// '<entity>.<op>:<action>' / '<entity>.<op>' / '<op>' / '*'), then the flat
// `unit`. A body figure
// (`path` x `perUnit`, e.g. 'usage.total_tokens') is read at PreDone
// instead, from the already-parsed result: the response body is a one-shot
// stream, and consuming it at the transport seam would leave the pipeline
// with nothing. A body figure describes the whole call, so it REPLACES the
// per-attempt estimate rather than adding to it.
//
// `budget` caps total spend. With `onBudget: 'deny'` a further operation is
// refused at PrePoint, before an endpoint is resolved and before anything
// reaches the network.
//
// ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
// cache is charged for money that was never spent. The default (map) order
// puts cache innermost and cost outside it, so activate them in array form
// with cost first: [{ name: 'cost' }, { name: 'cache' }].
class CostFeature extends BaseFeature {
  version = '0.0.1'
  name = 'cost'
  active = true

  _client
  _options = {}
  _pending = new WeakMap()
  _seq = 0


  init(ctx, options) {
    this._client = ctx.client
    this._options = options || {}
    this.active = options.active
    this._pending = new WeakMap()
    this._seq = 0

    const limit = this._limit()
    const client = this._client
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

    utility.fetcher = async function (ctx2, url, fetchdef) {
      return null != bareOf(ctx2, url, fetchdef) ? inner(ctx2, url, fetchdef) :
        self._charge(ctx2, url, fetchdef, inner)
    }
  }


  // Budget gate. Runs before endpoint resolution, so a refused call costs
  // nothing at all.
  PrePoint(ctx) {
    if (!this.active) {
      return
    }

    // Mark the context as running through the pipeline, so _charge knows a
    // PreDone is coming and does not commit the spend itself.
    if (null == this._pending.get(ctx)) {
      this._pending.set(ctx, this._newPending())
    }

    const limit = this._limit()
    if (0 >= limit) {
      return
    }

    const client = this._client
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


  async _charge(ctx, url, fetchdef, inner) {
    let res
    let threw = false

    // PrePoint's record. direct() and graphql() call the transport through
    // _rawRequest, which dispatches no hook to file it, and an operation that
    // has ended is filed already: such an attempt is committed below, or it
    // would never be counted and could run past an onBudget: 'deny' ceiling.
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
    catch (err) {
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


  _newPending() {
    return { attempts: 0, amount: 0, reported: 0, estimated: 0, source: 'none', open: 0, closed: false, called: false }
  }


  // Adds one attempt, priced by its answer where one was read.
  _tally(ctx, pending, res, url) {
    const priced = this._price(ctx, res, url)

    pending.attempts++

    // Accumulated here, committed once at PreDone. Adding each attempt to
    // the running total and then subtracting it again when a body figure
    // supersedes it loses precision to catastrophic cancellation
    // (5 + (0.01 - 5) is not 0.01 in binary floating point).
    //
    // Reported and estimated are kept apart per ATTEMPT, not per operation:
    // a 503 priced from the rate table followed by a 200 carrying the cost
    // header is part estimate, part reported, and collapsing both into the
    // final attempt's category would corrupt the split.
    pending.amount += priced.amount
    pending[('header' === priced.source || 'body' === priced.source) ?
      'reported' : 'estimated'] += priced.amount
    pending.source = priced.source

    this._client._cost.total.attempts++
  }


  // Attribute the operation's spend once the call is finished.
  PreDone(ctx) {
    this._finish(ctx, true)
  }


  // A failed operation still spent the money, and PreDone never runs when the
  // pipeline throws. Committing is once-per-operation either way: whichever
  // hook fires first closes the pending entry.
  PreUnexpected(ctx) {
    this._finish(ctx, false)
  }


  _finish(ctx, done) {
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

    // A FAILED operation that made no attempt never reached the network:
    // PrePoint creates the pending entry to mark the context as piped, and
    // then the budget gate refuses the call (rbac, or an unresolvable
    // endpoint, short-circuits just as early). Committing it would count a
    // call that never happened and file a zero-amount record as `last`.
    //
    // A SUCCEEDED operation that made no attempt is the opposite case: it was
    // served from the cache. That is a real call, and the fact that it cost
    // nothing is the whole point of ordering cost inside the cache.
    if (!done && 0 === pending.attempts) {
      return
    }

    this._commit(ctx, pending, this._call(ctx))
  }


  // What the operation's spend is filed under.
  _call(ctx) {
    return {
      key: opFileKey(ctx),
      entity: (ctx.op && ctx.op.entity) || '_',
      op: (ctx.op && ctx.op.name) || '_',
      action: opAction(ctx),
    }
  }


  // Commit one operation's spend: totals, budget, per-op and per-actor
  // attribution, and the record. Shared by PreDone and by the attempts
  // _charge commits, which have no PreDone to reach.
  // `call` names what the spend is filed under: its key, entity, op and action.
  // `ended` is the operation's own record, for an attempt sent after its end:
  // it adds its spend, and a call only where the operation counted none.
  _commit(ctx, pending, call, ended) {
    const client = this._client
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
    const entry = {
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
  _price(ctx, res, url) {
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
  _rate(ctx) {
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
  _body(ctx) {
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


  _spend(cost, amount, reported, estimated) {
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


  _bump(bucket, key, amount, calls) {
    let b = bucket[key]
    if (null == b) {
      b = bucket[key] = { calls: 0, amount: 0 }
    }
    b.calls += calls
    b.amount += amount
  }


  _header(res, name) {
    if (null == res || null == res.headers) {
      return null
    }
    let v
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


  _perUnit() {
    const p = this._options.perUnit
    return 'number' === typeof p ? p : 0
  }


  _limit() {
    const b = this._options.budget
    return 'number' === typeof b ? b : 0
  }
}


module.exports = {
  CostFeature
}
