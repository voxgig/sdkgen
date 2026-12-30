package SCALAPACKAGE.feature

import java.util.{LinkedHashMap, Map => JMap}
import SCALAPACKAGE.core.{Context, FetcherFn, Helpers, SdkClient}
import SCALAPACKAGE.utility.Origin
import SCALAPACKAGE.utility.struct.Struct

// Public per-key aggregate. Tests read `f.ops.get(key).calls`, `.amount`.
class CostBucket {
  var calls: Int = 0
  var amount: Double = 0.0
}

class CostTotal {
  var calls: Int = 0
  var attempts: Int = 0
  var amount: Double = 0.0
  var reported: Double = 0.0
  var estimated: Double = 0.0
}

class CostBudget {
  var limit: Double = 0.0
  var spent: Double = 0.0
  var remaining: Double = 0.0
  var exceeded: Boolean = false
}

class CostRecord {
  var seq: Int = 0
  var entity: String = ""
  var op: String = ""
  var actor: String = ""
  var amount: Double = 0.0
  var currency: String = ""
  var source: String = ""
  var attempts: Int = 0
  // A typed record cannot omit a field: a call that names no action holds null.
  var action: String = null
}

// Per-operation accumulator. Held in ctx.out for the life of one call, the
// same place metrics keeps its start marker.
class CostPending {
  var attempts: Int = 0
  var amount: Double = 0.0
  var reported: Double = 0.0
  var estimated: Double = 0.0
  var source: String = "none"

  // Attempts sent and not yet charged, whether the operation has ended and
  // whether its call is counted. The record changes under the lock alone: an
  // attempt that `timeout` sent has a thread of its own.
  var open: Int = 0
  var closed: Boolean = false
  var called: Boolean = false
}

// What a spend is filed under; `action` is null for a call that names none.
private class CostCall(val key: String, val entity: String, val op: String, val action: String)

// Cost tracking and spend budget. Uses BOTH seams, which is the point of the
// feature: money is spent per HTTP ATTEMPT (a retried call is charged again,
// because the upstream API charges it again), but it is owed by an
// OPERATION. So the transport wrap prices each attempt, and preDone
// attributes the running total to `<entity>.<op>` and to the caller
// (`ctrl.actor`, the same actor the audit feature records).
//
// The price of an attempt comes from the first source that answers: a
// response header (`header` x `perUnit`), the rate table (`rates`, keyed
// as rbac's rules are), then the flat `unit`. A body figure
// (`path` x `perUnit`, e.g. "usage.total_tokens") is read at preDone
// instead, from the already-parsed result. A body figure describes the whole
// call, so it REPLACES the per-attempt estimate rather than adding to it.
//
// `budget` caps total spend. With `onBudget` = "deny" a further operation is
// refused at prePoint, before an endpoint is resolved and before anything
// reaches the network.
//
// ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
// cache is charged for money that was never spent.
class CostFeature extends BaseFeature("cost", "0.0.1", true) {

  private var client: SdkClient = null
  private var options: JMap[String, Object] = null

  // Aggregates (mirrors the ts client._cost record), changed under the lock.
  private val lock = new Object()
  private var seq: Int = 0
  var currency: String = "USD"
  var total: CostTotal = new CostTotal()
  var ops: JMap[String, CostBucket] = new LinkedHashMap[String, CostBucket]()
  var actors: JMap[String, CostBucket] = new LinkedHashMap[String, CostBucket]()
  var budget: CostBudget = new CostBudget()
  var last: CostRecord = null

  private val COST_PENDING_KEY = "cost_pending"
  private val DIRECT = new CostCall("_.direct", "_", "direct", null)

  override def init(ctx: Context, options: JMap[String, Object]): Unit = {
    this.client = ctx.client
    this.options = options
    this.active = FeatureOptions.foptBool(options, "active", false)
    this.seq = 0

    this.currency = FeatureOptions.foptStr(options, "currency", "USD")
    this.total = new CostTotal()
    this.ops = new LinkedHashMap[String, CostBucket]()
    this.actors = new LinkedHashMap[String, CostBucket]()
    this.budget = new CostBudget()
    this.budget.limit = limit()
    this.budget.remaining = this.budget.limit
    this.last = null

    if (!this.active) return

    val inner: FetcherFn = ctx.utility.fetcher
    ctx.utility.fetcher = (ctx2, url, fetchdef) =>
      if (Origin.bareOf(ctx2, url, fetchdef) != null) inner(ctx2, url, fetchdef) else charge(ctx2, url, fetchdef, inner)
  }

  // Budget gate. Runs before endpoint resolution, so a refused call costs
  // nothing at all.
  override def prePoint(ctx: Context): Unit = {
    if (!this.active) return

    // Mark the context as running through the pipeline, so charge knows a
    // preDone is coming and does not commit the spend itself.
    if (pendingOf(ctx) == null) ctx.out.put(COST_PENDING_KEY, new CostPending())

    val lim = limit()
    if (lim <= 0) return
    val spent = lock.synchronized {
      if (this.total.amount >= lim) this.budget.exceeded = true
      this.total.amount
    }
    if (spent < lim) return

    if (!"deny".equals(FeatureOptions.foptStr(this.options, "onBudget", "warn"))) return

    val err = ctx.makeError("cost_budget",
      "Cost budget of " + lim + " " + this.currency + " is spent (" +
        spent + " " + this.currency + " used)")

    // Short-circuit endpoint resolution; makePoint surfaces this error
    // before any network activity.
    ctx.out.put("point", err)
  }

  private def charge(ctx: Context, url: String, fetchdef: JMap[String, Object],
                     inner: FetcherFn): Object = {
    var res: Object = null
    var err: RuntimeException = null

    // prePoint's record. direct() and graphql() reach the transport without
    // dispatching any pipeline hook, so none will file theirs, and an
    // operation that has ended is filed already: such an attempt is committed
    // below, or it would never be counted and could run past an onBudget =
    // "deny" ceiling indefinitely.
    val op = pendingOf(ctx)
    val pending = lock.synchronized {
      val record = if (op == null || op.closed) new CostPending() else op
      record.open += 1
      record
    }

    // A throwing transport still costs an attempt. Without this, a run of
    // connection-level failures under `retry` (which catches the throw and
    // tries again) would be charged nothing at all, and an onBudget = "deny"
    // ceiling could never stop it.
    try res = inner(ctx, url, fetchdef)
    catch { case e: RuntimeException => err = e }

    // An attempt still open when its operation ended was charged then.
    lock.synchronized {
      if (!pending.closed) {
        pending.open -= 1
        tally(ctx, pending, res, url)
      }
    }

    if (pending ne op) commit(ctx, pending, if (op == null) DIRECT else call(ctx), op)

    if (err != null) throw err
    res
  }

  // Adds one attempt, priced by its answer where one was read; runs under the
  // lock.
  private def tally(ctx: Context, pending: CostPending, res: Object, url: String): Unit = {
    val priced = price(ctx, res, url)
    val amount = priced._1
    val source = priced._2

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
    if ("header".equals(source) || "body".equals(source)) pending.reported += amount
    else pending.estimated += amount
    pending.source = source

    this.total.attempts += 1
  }

  private def pendingOf(ctx: Context): CostPending = ctx.out.get(COST_PENDING_KEY) match {
    case p: CostPending => p
    case _ => null
  }

  // Attribute the operation's spend once the call is finished.
  override def preDone(ctx: Context): Unit = finish(ctx, true)

  // A failed operation still spent the money. When the pipeline errors,
  // preDone never runs, so without this the attempts are counted and the
  // spend is not, and a budget could never see the cost of a failed call.
  // Whichever hook fires first closes the pending entry, so it commits
  // exactly once.
  override def preUnexpected(ctx: Context): Unit = finish(ctx, false)

  private def finish(ctx: Context, done: Boolean): Unit = {
    if (!this.active) return

    val pending = pendingOf(ctx)
    if (pending == null) return

    val ended = lock.synchronized {
      val before = pending.closed
      pending.closed = true

      // An attempt the deadline gave up on was sent all the same: charged
      // here, as one that got no answer. It names the source only where no
      // other did.
      val source = pending.source
      while (0 < pending.open) {
        pending.open -= 1
        tally(ctx, pending, null, null)
      }
      if ("none" != source) pending.source = source
      before
    }
    if (ended) return

    // A FAILED operation that made no attempt never reached the network:
    // prePoint creates the pending entry to mark the context as piped, and
    // then the budget gate refuses the call (rbac, or an unresolvable
    // endpoint, short-circuits just as early). Committing it would count a
    // call that never happened and file a zero-amount record as `last`.
    //
    // A SUCCEEDED operation that made no attempt is the opposite case: it
    // was served from the cache. That is a real call, and the fact that it
    // cost nothing is the whole point of ordering cost inside the cache.
    if (!done && pending.attempts == 0) return

    commit(ctx, pending, call(ctx), null)
  }

  // What the operation's spend is filed under.
  private def call(ctx: Context): CostCall = {
    var entity = "_"
    var opname = "_"
    if (ctx.op != null) {
      if (ctx.op.entity != null && !"".equals(ctx.op.entity)) entity = ctx.op.entity
      if (ctx.op.name != null && !"".equals(ctx.op.name)) opname = ctx.op.name
    }
    new CostCall(Helpers.opFileKey(ctx), entity, opname, Helpers.opAction(ctx))
  }

  // Commit one operation's spend: totals, budget, per-op and per-actor
  // attribution, and the record. Shared by finish and by the attempts charge
  // commits, which have no preDone to reach. `ended` is the operation's own
  // record, for an attempt sent after its end: it adds its spend, and a call
  // only where the operation counted none.
  private def commit(ctx: Context, pending: CostPending, call: CostCall, ended: CostPending): Unit = {
    var amount = pending.amount
    var reported = pending.reported
    var estimated = pending.estimated
    var source = pending.source

    // A body figure prices the whole call, so it replaces the per-attempt
    // estimate rather than adding to it - and, being server-stated, the
    // whole amount counts as reported.
    val body = if (ended == null) bodyAmount(ctx) else null
    if (body != null) {
      amount = body.doubleValue()
      reported = amount
      estimated = 0.0
      source = "body"
    }

    var actor = "anonymous"
    val optActor = FeatureOptions.foptStr(this.options, "actor", "")
    if (!"".equals(optActor)) actor = optActor
    if (ctx.ctrl != null && ctx.ctrl.actor != null && !"".equals(ctx.ctrl.actor)) {
      actor = ctx.ctrl.actor
    }

    // The record leaves through `last` and the sink, so its text is cleaned.
    def cs(s: String): String =
      if (ctx.utility == null || ctx.utility.clean == null) s
      else String.valueOf(ctx.utility.clean(ctx, s))

    val record = new CostRecord()
    record.entity = cs(call.entity)
    record.op = cs(call.op)
    record.actor = cs(actor)
    record.amount = amount
    record.currency = cs(this.currency)
    record.source = cs(source)
    record.attempts = pending.attempts
    if (call.action != null) record.action = cs(call.action)

    // The spend, its sequence number and the last record change together.
    val filed = if (ended == null) pending else ended
    lock.synchronized {
      val calls = if (filed.called) 0 else 1
      filed.called = true
      spend(amount, reported, estimated)
      this.total.calls += calls
      bump(this.ops, call.key, amount, calls)
      bump(this.actors, actor, amount, calls)
      this.seq += 1
      record.seq = this.seq
      this.last = record
    }

    this.options match {
      case null =>
      case o => o.get("sink") match {
        case c: java.util.function.Consumer[_] =>
          // A sink must never break the call it is reporting on.
          try c.asInstanceOf[java.util.function.Consumer[CostRecord]].accept(record)
          catch { case _: RuntimeException => }
        case _ =>
      }
    }
  }

  // Price one attempt: a header figure the API reported, else the rate table,
  // else the flat unit. A redirect can leave the answer with another origin;
  // one with no origin, which a transport given relative URLs reports, is the
  // API's.
  private def price(ctx: Context, res: Object, url: String): (Double, String) = {
    val header = FeatureOptions.foptStr(this.options, "header", "")
    val answered = res match {
      case m: JMap[_, _] => m.get("url") match {
        case landed: String if landed.nonEmpty => landed
        case _ => url
      }
      case _ => url
    }
    val foreign = answered != null && Origin.originOf(answered).nonEmpty && !Origin.apiOrigin(ctx, answered)
    if (!"".equals(header) && !foreign) {
      val v = headerNum(res, header)
      if (v != null) return (v.doubleValue() * perUnit(), "header")
    }

    val rate = rateFor(ctx)
    if (rate != null) return (rate.doubleValue(), "table")

    val unit = FeatureOptions.foptNum(this.options, "unit", 0)
    if (unit != 0) return (unit, "unit")

    (0.0, "none")
  }

  // The rate table is keyed as rbac's rules are.
  private def rateFor(ctx: Context): java.lang.Double = {
    val rates = FeatureOptions.foptMap(this.options, "rates")
    if (rates == null) return null

    val it = Helpers.opKeys(ctx).iterator()
    while (it.hasNext) {
      rates.get(it.next()) match {
        case n: java.lang.Number => return java.lang.Double.valueOf(n.doubleValue())
        case _ =>
      }
    }
    null
  }

  // A usage figure from the parsed result body, priced by perUnit. Read
  // here, not at the transport seam, because the body is consumed once.
  private def bodyAmount(ctx: Context): java.lang.Double = {
    val path = FeatureOptions.foptStr(this.options, "path", "")
    if ("".equals(path)) return null
    if (ctx.result == null) return null
    ctx.result.body match {
      case m: JMap[_, _] =>
        Struct.getpath(m, path) match {
          case n: java.lang.Number => java.lang.Double.valueOf(n.doubleValue() * perUnit())
          case _ => null
        }
      case _ => null
    }
  }

  // spend and bump run under the lock.
  private def spend(amount: Double, reported: Double, estimated: Double): Unit = {
    this.total.amount += amount
    this.total.reported += reported
    this.total.estimated += estimated

    this.budget.spent = this.total.amount
    if (this.budget.limit > 0) {
      this.budget.remaining = Math.max(0.0, this.budget.limit - this.total.amount)
      if (this.total.amount >= this.budget.limit) this.budget.exceeded = true
    } else {
      this.budget.remaining = 0.0
    }
  }

  private def bump(bucket: JMap[String, CostBucket], key: String, amount: Double, calls: Int): Unit = {
    var b = bucket.get(key)
    if (b == null) {
      b = new CostBucket()
      bucket.put(key, b)
    }
    b.calls += calls
    b.amount += amount
  }

  // HTTP header names are case-insensitive and a custom transport keeps
  // conventional casing ("X-Request-Cost"), so fresHeader scans rather than
  // indexes.
  private def headerNum(res: Object, name: String): java.lang.Double = {
    val v = FeatureOptions.fresHeader(res, name)
    if ("".equals(v)) return null
    try java.lang.Double.valueOf(java.lang.Double.parseDouble(v.trim))
    catch { case _: RuntimeException => null }
  }

  private def perUnit(): Double = FeatureOptions.foptNum(this.options, "perUnit", 0)

  private def limit(): Double = FeatureOptions.foptNum(this.options, "budget", 0)
}
