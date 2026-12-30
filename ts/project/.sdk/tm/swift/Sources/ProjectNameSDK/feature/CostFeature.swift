// Cost tracking and spend budget. Uses BOTH seams, which is the point of
// the feature: money is spent per HTTP ATTEMPT (a retried call is charged
// again, because the upstream API charges it again), but it is owed by an
// OPERATION. So the transport wrap prices each attempt, and preDone
// attributes the running total to the operation's key and to the caller
// (`ctrl.actor`, the same actor the audit feature records).
//
// The price of an attempt comes from the first source that answers: a
// response header (`header` x `perUnit`), the rate table (`rates`, keyed as
// rbac's rules are), then the flat `unit`. A body figure
// (`path` x `perUnit`, e.g. "usage.total_tokens") is read at preDone
// instead, from the already-parsed result. A body figure describes the
// whole call, so it REPLACES the per-attempt estimate rather than adding
// to it.
//
// `budget` caps total spend. With `onBudget` = "deny" a further operation
// is refused at prePoint, before an endpoint is resolved and before
// anything reaches the network.
//
// ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
// cache is charged for money that was never spent.

import Foundation

public final class CostBucket {
  public var calls = 0
  public var amount: Double = 0
  public init() {}
}

public final class CostTotal {
  public var calls = 0
  public var attempts = 0
  public var amount: Double = 0
  public var reported: Double = 0
  public var estimated: Double = 0
  public init() {}
}

public final class CostBudget {
  public var limit: Double = 0
  public var spent: Double = 0
  public var remaining: Double = 0
  public var exceeded = false
  public init() {}
}

public final class CostRecord {
  public var seq = 0
  public var entity = ""
  public var op = ""
  public var actor = ""
  public var amount: Double = 0
  public var currency = ""
  public var source = ""
  public var attempts = 0
  // Nil for a call that names no action: a typed record has no absent field.
  public var action: String?
  public init() {}
}

// Per-operation accumulator. Held in ctx.out for the life of one call, the
// same place metrics keeps its start marker.
public final class CostPending {
  public var attempts = 0
  public var amount: Double = 0
  public var reported: Double = 0
  public var estimated: Double = 0
  public var source = "none"

  // Attempts sent and not yet charged, whether the operation has ended and
  // whether its call is counted. The record changes under the lock alone: an
  // attempt that `timeout` sent has a thread of its own.
  public var open = 0
  public var closed = false
  public var called = false
  public init() {}
}

public final class CostFeature: BaseFeature {
  // What a spend is filed under; `action` is nil for a call that names none.
  private struct CostCall {
    let key: String
    let entity: String
    let op: String
    let action: String?

    static let direct = CostCall(key: "_.direct", entity: "_", op: "direct", action: nil)
  }

  private weak var client: ProjectNameSDK?
  private var options: VMap?

  // Aggregates (mirrors the ts client._cost record), changed under the lock.
  private let lock = NSLock()
  private var seq = 0
  public var currency = "USD"
  public var total = CostTotal()
  public var ops: [String: CostBucket] = [:]
  public var actors: [String: CostBucket] = [:]
  public var budget = CostBudget()
  public var last: CostRecord?

  private static let pendingKey = "cost_pending"

  public override init() {
    super.init()
    version = "0.0.1"
    name = "cost"
    active = true
  }

  public override func initFeature(_ ctx: Context, _ options: VMap) {
    client = ctx.client
    self.options = options
    active = foptBool(options, "active", false)
    seq = 0

    currency = foptStr(options, "currency", "USD")
    total = CostTotal()
    ops = [:]
    actors = [:]
    budget = CostBudget()
    budget.limit = limitValue()
    budget.remaining = budget.limit
    last = nil

    if !active {
      return
    }

    let inner = ctx.utility!.fetcher!

    ctx.utility!.fetcher = { ctx2, url, fetchdef in
      try nil != bareOf(ctx2, url, fetchdef) ? inner(ctx2, url, fetchdef)
        : self.charge(ctx2, url, fetchdef, inner)
    }
  }

  // Budget gate. Runs before endpoint resolution, so a refused call costs
  // nothing at all.
  public override func prePoint(_ ctx: Context) {
    if !active {
      return
    }

    // Mark the context as running through the pipeline, so charge knows a
    // preDone is coming and does not commit the spend itself.
    if pendingOf(ctx) == nil {
      ctx.out[CostFeature.pendingKey] = CostPending()
    }

    let lim = limitValue()
    if lim <= 0 {
      return
    }
    lock.lock()
    let spent = total.amount
    if spent >= lim {
      budget.exceeded = true
    }
    lock.unlock()
    if spent < lim {
      return
    }

    if foptStr(options, "onBudget", "warn") != "deny" {
      return
    }

    let err = ctx.makeError("cost_budget",
      "Cost budget of \(lim) \(currency) is spent (\(spent) \(currency) used)")

    // Short-circuit endpoint resolution; makePoint surfaces this error
    // before any network activity.
    ctx.out["point"] = err
  }

  private func charge(_ ctx: Context, _ url: String, _ fetchdef: VMap,
                      _ inner: FetcherFunc) throws -> Value {
    var res: Value = .noval
    var err: Error? = nil

    // prePoint's record. direct() and graphql() reach the transport without
    // dispatching any pipeline hook, so none will file theirs, and an
    // operation that has ended is filed already: such an attempt is committed
    // below, or it would never be counted and could run past an onBudget =
    // "deny" ceiling indefinitely.
    let op = pendingOf(ctx)
    lock.lock()
    let pending: CostPending
    if let op = op, !op.closed {
      pending = op
    } else {
      pending = CostPending()
    }
    pending.open += 1
    lock.unlock()

    // A throwing transport still costs an attempt. Without this, a run of
    // connection-level failures under `retry` (which catches the throw and
    // tries again) would be charged nothing at all, and an onBudget =
    // "deny" ceiling could never stop it.
    do {
      res = try inner(ctx, url, fetchdef)
    } catch {
      err = error
    }

    // An attempt still open when its operation ended was charged then.
    lock.lock()
    if !pending.closed {
      pending.open -= 1
      tally(ctx, pending, res, url)
    }
    lock.unlock()

    if pending !== op {
      commit(ctx, pending, op == nil ? .direct : callOf(ctx), op)
    }

    if let err = err {
      throw err
    }

    return res
  }

  // Adds one attempt, priced by its answer where one was read; runs under
  // the lock.
  private func tally(_ ctx: Context, _ pending: CostPending, _ res: Value, _ url: String?) {
    let (amount, source) = price(ctx, res, url)

    pending.attempts += 1

    // Accumulated here, committed once at preDone. Adding each attempt to
    // the running total and then subtracting it again when a body figure
    // supersedes it loses precision to catastrophic cancellation
    // (5 + (0.01 - 5) is not 0.01 in binary floating point).
    //
    // Reported and estimated are kept apart per ATTEMPT, not per operation:
    // a 503 priced from the rate table followed by a 200 carrying the cost
    // header is part estimate, part reported, and collapsing both into the
    // final attempt's category would corrupt the split.
    pending.amount += amount
    if source == "header" || source == "body" {
      pending.reported += amount
    } else {
      pending.estimated += amount
    }
    pending.source = source

    total.attempts += 1
  }

  private func pendingOf(_ ctx: Context) -> CostPending? {
    return ctx.out[CostFeature.pendingKey] as? CostPending
  }

  // Attribute the operation's spend once the call is finished.
  public override func preDone(_ ctx: Context) {
    finish(ctx, true)
  }

  // A failed operation still spent the money. When the pipeline errors,
  // preDone never runs, so without this the attempts are counted and the
  // spend is not, and a budget could never see the cost of a failed call.
  // Whichever hook fires first closes the pending entry, so it commits
  // exactly once.
  public override func preUnexpected(_ ctx: Context) {
    finish(ctx, false)
  }

  private func finish(_ ctx: Context, _ done: Bool) {
    if !active {
      return
    }
    guard let pending = pendingOf(ctx) else {
      return
    }

    lock.lock()
    let ended = pending.closed
    pending.closed = true
    // An attempt the deadline gave up on was sent all the same: charged here,
    // as one that got no answer. It names the source only where no other did.
    let source = pending.source
    while 0 < pending.open {
      pending.open -= 1
      tally(ctx, pending, .noval, nil)
    }
    if "none" != source {
      pending.source = source
    }
    lock.unlock()
    if ended {
      return
    }

    // A FAILED operation that made no attempt never reached the network:
    // prePoint creates the pending entry to mark the context as piped, and
    // then the budget gate refuses the call (rbac, or an unresolvable
    // endpoint, short-circuits just as early). Committing it would count a
    // call that never happened and file a zero-amount record as `last`.
    //
    // A SUCCEEDED operation that made no attempt is the opposite case: it
    // was served from the cache. That is a real call, and the fact that it
    // cost nothing is the whole point of ordering cost inside the cache.
    if !done && pending.attempts == 0 {
      return
    }

    commit(ctx, pending, callOf(ctx), nil)
  }

  // What the operation's spend is filed under.
  private func callOf(_ ctx: Context) -> CostCall {
    var entity = ctx.op?.entity ?? "_"
    var opname = ctx.op?.name ?? "_"
    if entity == "" {
      entity = "_"
    }
    if opname == "" {
      opname = "_"
    }

    return CostCall(key: opFileKey(ctx), entity: entity, op: opname, action: opAction(ctx))
  }

  // Commit one operation's spend: totals, budget, per-op and per-actor
  // attribution, and the record. Shared by finish and by the attempts charge
  // commits, which have no preDone to reach. `ended` is the operation's own
  // record, for an attempt sent after its end: it adds its spend, and a call
  // only where the operation counted none.
  private func commit(_ ctx: Context, _ pending: CostPending, _ call: CostCall,
                      _ ended: CostPending?) {
    var amount = pending.amount
    var reported = pending.reported
    var estimated = pending.estimated
    var source = pending.source

    // A body figure prices the whole call, so it replaces the per-attempt
    // estimate rather than adding to it - and, being server-stated, the
    // whole amount counts as reported.
    if ended == nil, let body = bodyAmount(ctx) {
      amount = body
      reported = body
      estimated = 0
      source = "body"
    }

    var actor = "anonymous"
    let optActor = foptStr(options, "actor", "")
    if optActor != "" {
      actor = optActor
    }
    if ctx.ctrl.actor != "" {
      actor = ctx.ctrl.actor
    }

    // A typed record, so its strings are cleaned one by one rather than the
    // record as a whole.
    let record = CostRecord()
    record.entity = fcleanStr(ctx, call.entity)
    record.op = fcleanStr(ctx, call.op)
    record.actor = fcleanStr(ctx, actor)
    record.amount = amount
    record.currency = fcleanStr(ctx, currency)
    record.source = fcleanStr(ctx, source)
    record.attempts = pending.attempts
    record.action = call.action.map { fcleanStr(ctx, $0) }

    // The spend, its sequence number and the last record change together.
    let filed = ended ?? pending
    lock.lock()
    let calls = filed.called ? 0 : 1
    filed.called = true
    spend(amount, reported, estimated)
    total.calls += calls
    bump(&ops, call.key, amount, calls)
    bump(&actors, actor, amount, calls)
    seq += 1
    record.seq = seq
    last = record
    lock.unlock()

    // A sink must never break the call it is reporting on, so it is a
    // non-throwing closure rather than a `throws` one.
    if let sink = fopt(options, "sink").asNative as? (CostRecord) -> Void {
      sink(record)
    }
  }

  // Price one attempt: a header figure the API reported, else the rate table,
  // else the flat unit. A redirect can leave the answer with another origin;
  // one with no origin, which a transport given relative URLs reports, is the
  // API's.
  private func price(_ ctx: Context, _ res: Value, _ url: String?) -> (Double, String) {
    let header = foptStr(options, "header", "")
    let landed = gp(res, "url").asString ?? ""
    let answered = landed.isEmpty ? url : landed
    let foreign = nil != answered && !originOf(answered!).isEmpty && !apiOrigin(ctx, answered)
    if header != "", !foreign, let v = headerNum(res, header) {
      return (v * perUnit(), "header")
    }

    if let rate = rateFor(ctx) {
      return (rate, "table")
    }

    let unit = foptNum(options, "unit", 0)
    if unit != 0 {
      return (unit, "unit")
    }

    return (0, "none")
  }

  // The rate table is keyed as rbac's rules are.
  private func rateFor(_ ctx: Context) -> Double? {
    guard let rates = foptMap(options, "rates") else {
      return nil
    }

    for key in opKeys(ctx) {
      if let n = gp(rates, key).asDouble {
        return n
      }
    }
    return nil
  }

  // A usage figure from the parsed result body, priced by perUnit. Read
  // here, not at the transport seam, because the body is consumed once.
  private func bodyAmount(_ ctx: Context) -> Double? {
    let path = foptStr(options, "path", "")
    if path == "" {
      return nil
    }
    guard let result = ctx.result, result.body.asMap != nil else {
      return nil
    }
    let v = getpath(result.body, jtpv(path.split(separator: ".").map(String.init)))
    guard let n = v.asDouble else {
      return nil
    }
    return n * perUnit()
  }

  // spend and bump run under the lock.
  private func spend(_ amount: Double, _ reported: Double, _ estimated: Double) {
    total.amount += amount
    total.reported += reported
    total.estimated += estimated

    budget.spent = total.amount
    if budget.limit > 0 {
      budget.remaining = max(0, budget.limit - total.amount)
      if total.amount >= budget.limit {
        budget.exceeded = true
      }
    } else {
      budget.remaining = 0
    }
  }

  private func bump(_ bucket: inout [String: CostBucket], _ key: String, _ amount: Double,
                    _ calls: Int) {
    let b: CostBucket
    if let existing = bucket[key] {
      b = existing
    } else {
      b = CostBucket()
      bucket[key] = b
    }
    b.calls += calls
    b.amount += amount
  }

  // HTTP header names are case-insensitive and a custom transport keeps
  // conventional casing ("X-Request-Cost"), so fresHeader scans rather than
  // indexes.
  private func headerNum(_ res: Value, _ name: String) -> Double? {
    let (v, has) = fresHeader(res, name)
    if !has {
      return nil
    }
    return Double(v.trimmingCharacters(in: .whitespaces))
  }

  private func perUnit() -> Double {
    foptNum(options, "perUnit", 0)
  }

  private func limitValue() -> Double {
    foptNum(options, "budget", 0)
  }
}
