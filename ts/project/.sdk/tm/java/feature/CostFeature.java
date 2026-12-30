package JAVAPACKAGE.feature;

import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Consumer;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.OpKey;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.struct.Struct;

// Cost tracking and spend budget. Uses BOTH seams, which is the point of
// the feature: money is spent per HTTP ATTEMPT (a retried call is charged
// again, because the upstream API charges it again), but it is owed by an
// OPERATION. So the transport wrap prices each attempt, and preDone
// attributes the running total to `<entity>.<op>` and to the caller (the
// per-call ctrl actor, the same actor the audit feature records).
//
// The price of an attempt comes from the first source that answers: a
// response header (`header` x `perUnit`), the rate table (`rates`, keyed
// as rbac's rules are), then the flat `unit`. A body figure
// (`path` x `perUnit`, e.g. "usage.total_tokens") is read at preDone
// instead, from the already-parsed result, and describes the whole call, so
// it REPLACES the per-attempt estimate rather than adding to it.
//
// `budget` caps total spend. With `onBudget: "deny"` a further operation is
// refused at prePoint (via ctx.out["point"], which makePoint surfaces),
// before an endpoint is resolved and before anything reaches the network.
//
// ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
// cache is charged for money that was never spent. The default (map) order
// puts cache innermost and cost outside it, so activate them in list form
// with cost first.
public class CostFeature extends BaseFeature {

  private SdkClient client;
  private Map<String, Object> options;

  // Aggregates (mirrors the ts client._cost record), changed under the lock.
  private final Object lock = new Object();
  private int seq = 0;
  public String currency = "USD";
  public CostTotal total = new CostTotal();
  public Map<String, CostBucket> ops = new LinkedHashMap<>();
  public Map<String, CostBucket> actors = new LinkedHashMap<>();
  public CostBudget budget = new CostBudget();
  public Map<String, Object> last = null;

  public static class CostTotal {
    public int calls = 0;
    public int attempts = 0;
    public double amount = 0.0;
    public double reported = 0.0;
    public double estimated = 0.0;
  }

  public static class CostBucket {
    public int calls = 0;
    public double amount = 0.0;
  }

  public static class CostBudget {
    public double limit = 0.0;
    public double spent = 0.0;
    public double remaining = 0.0;
    public boolean exceeded = false;
  }

  // Per-operation accumulator, carried on ctx.out between the transport wrap
  // and preDone.
  private static class CostPending {
    int attempts = 0;
    double amount = 0.0;
    double reported = 0.0;
    double estimated = 0.0;
    String source = "none";
    // Attempts sent and not yet charged, whether the operation has ended and
    // whether its call is counted. The record changes under the lock alone:
    // an attempt that `timeout` sent has a thread of its own.
    int open = 0;
    boolean closed = false;
    boolean called = false;
  }

  // What a spend is filed under; `action` is null for a call that names none.
  private static class CostCall {
    final String key;
    final String entity;
    final String op;
    final String action;

    CostCall(String key, String entity, String op, String action) {
      this.key = key;
      this.entity = entity;
      this.op = op;
      this.action = action;
    }
  }

  private static final CostCall DIRECT = new CostCall("_.direct", "_", "direct", null);

  private static final String COST_PENDING_KEY = "cost_pending";

  public CostFeature() {
    super("cost", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.options = options;
    this.active = FeatureOptions.foptBool(options, "active", false);
    this.seq = 0;

    double limit = FeatureOptions.foptNum(options, "budget", 0.0);

    this.currency = FeatureOptions.foptStr(options, "currency", "USD");
    this.total = new CostTotal();
    this.ops = new LinkedHashMap<>();
    this.actors = new LinkedHashMap<>();
    this.budget = new CostBudget();
    this.budget.limit = limit;
    this.budget.remaining = limit;
    this.last = null;

    if (!this.active) {
      return;
    }

    final Utility.FetcherFn inner = ctx.utility.fetcher;

    ctx.utility.fetcher = (ctx2, url, fetchdef) -> null != Origin.bareOf(ctx2, url, fetchdef)
        ? inner.fetch(ctx2, url, fetchdef) : charge(ctx2, url, fetchdef, inner);
  }

  // The budget gate. Runs before endpoint resolution, so a refused call
  // costs nothing at all.
  @Override
  public void prePoint(Context ctx) {
    if (!this.active) {
      return;
    }

    // Mark the context as running through the pipeline, so charge knows a
    // preDone is coming and does not commit the spend itself.
    if (pendingOf(ctx) == null) {
      ctx.out.put(COST_PENDING_KEY, new CostPending());
    }

    double limit = this.budget.limit;
    if (limit <= 0.0) {
      return;
    }
    double spent;
    synchronized (this.lock) {
      spent = this.total.amount;
      if (spent >= limit) {
        this.budget.exceeded = true;
      }
    }
    if (spent < limit) {
      return;
    }

    if (!"deny".equals(FeatureOptions.foptStr(this.options, "onBudget", "warn"))) {
      return;
    }

    RuntimeException err = ctx.makeError("cost_budget",
        "Cost budget of " + numstr(limit) + " " + this.currency + " is spent ("
            + numstr(spent) + " " + this.currency + " used)");

    // Short-circuit endpoint resolution; makePoint surfaces this error
    // before any network activity.
    ctx.out.put("point", err);
  }

  private static CostPending pendingOf(Context ctx) {
    Object raw = ctx.out.get(COST_PENDING_KEY);
    return raw instanceof CostPending ? (CostPending) raw : null;
  }

  private Object charge(Context ctx, String url, Map<String, Object> fetchdef,
      Utility.FetcherFn inner) {

    // prePoint's record. direct() and graphql() reach the transport without
    // dispatching any pipeline hook, so none will file theirs, and an
    // operation that has ended is filed already: such an attempt is committed
    // below, or it would never be counted.
    CostPending op = pendingOf(ctx);
    CostPending pending;
    synchronized (this.lock) {
      pending = op == null || op.closed ? new CostPending() : op;
      pending.open++;
    }

    // A throwing transport still costs an attempt. Without this, a run of
    // connection-level failures under `retry` (which catches and tries
    // again) would be charged nothing at all, and an onBudget "deny" ceiling
    // could never stop it.
    Object res = null;
    RuntimeException threw = null;
    try {
      res = inner.fetch(ctx, url, fetchdef);
    } catch (RuntimeException ex) {
      threw = ex;
    }

    // An attempt still open when its operation ended was charged then.
    synchronized (this.lock) {
      if (!pending.closed) {
        pending.open--;
        tally(ctx, pending, res, url);
      }
    }

    if (pending != op) {
      commit(ctx, pending, op == null ? DIRECT : call(ctx), op);
    }

    if (threw != null) {
      throw threw;
    }

    return res;
  }

  // Adds one attempt, priced by its answer where one was read; runs under the
  // lock.
  private void tally(Context ctx, CostPending pending, Object res, String url) {
    double[] priced = new double[1];
    String source = price(ctx, res, url, priced);

    pending.attempts++;

    // Accumulated here, committed once at preDone. Adding each attempt to
    // the running total and then subtracting it again when a body figure
    // supersedes it loses precision to catastrophic cancellation.
    //
    // Reported and estimated are kept apart per ATTEMPT: a 503 priced from
    // the rate table followed by a 200 carrying the cost header is part
    // estimate, part reported, and collapsing both into the final attempt's
    // category would corrupt the split.
    pending.amount += priced[0];
    if ("header".equals(source) || "body".equals(source)) {
      pending.reported += priced[0];
    } else {
      pending.estimated += priced[0];
    }
    pending.source = source;

    this.total.attempts++;
  }

  // Attribute the operation's spend once the call is finished.
  @Override
  public void preDone(Context ctx) {
    finish(ctx, true);
  }

  // A failed operation still spent the money. When the pipeline errors,
  // preDone never runs, so without this the attempts are counted and the
  // spend is not, and a budget could never see the cost of a failed call.
  // Whichever hook fires first closes the pending entry, so it commits
  // exactly once.
  @Override
  public void preUnexpected(Context ctx) {
    finish(ctx, false);
  }

  private void finish(Context ctx, boolean done) {
    if (!this.active) {
      return;
    }
    CostPending pending = pendingOf(ctx);
    if (pending == null) {
      return;
    }

    synchronized (this.lock) {
      if (pending.closed) {
        return;
      }
      pending.closed = true;

      // An attempt the deadline gave up on was sent all the same: charged
      // here, as one that got no answer. It names the source only where no
      // other did.
      String source = pending.source;
      for (; 0 < pending.open; pending.open--) {
        tally(ctx, pending, null, null);
      }
      if (!"none".equals(source)) {
        pending.source = source;
      }
    }

    // A FAILED operation that made no attempt never reached the network:
    // prePoint creates the pending entry to mark the context as piped, and
    // then the budget gate refuses the call (rbac, or an unresolvable
    // endpoint, short-circuits just as early). Committing it would count a
    // call that never happened and file a zero-amount record as `last`.
    //
    // A SUCCEEDED operation that made no attempt is the opposite case: it was
    // served from the cache. That is a real call, and the fact that it cost
    // nothing is the whole point of ordering cost inside the cache.
    if (!done && 0 == pending.attempts) {
      return;
    }

    commit(ctx, pending, call(ctx), null);
  }

  // What the operation's spend is filed under.
  private static CostCall call(Context ctx) {
    String entity = (ctx.op != null && ctx.op.entity != null && !"".equals(ctx.op.entity))
        ? ctx.op.entity : "_";
    String opname = (ctx.op != null && ctx.op.name != null && !"".equals(ctx.op.name))
        ? ctx.op.name : "_";
    return new CostCall(OpKey.opFileKey(ctx), entity, opname, OpKey.opAction(ctx));
  }

  // Commit one operation's spend: totals, budget, per-op and per-actor
  // attribution, and the record. Shared by finish and by the attempts charge
  // commits, which have no preDone to reach. `ended` is the operation's own
  // record, for an attempt sent after its end: it adds its spend, and a call
  // only where the operation counted none.
  @SuppressWarnings("unchecked")
  private void commit(Context ctx, CostPending pending, CostCall call, CostPending ended) {
    double amount = pending.amount;
    double reported = pending.reported;
    double estimated = pending.estimated;
    String source = pending.source;

    // A body figure prices the whole call, so it replaces the per-attempt
    // estimate rather than adding to it, and being server-stated the whole
    // amount counts as reported.
    Double body = ended == null ? bodyAmount(ctx) : null;
    if (body != null) {
      amount = body;
      reported = body;
      estimated = 0.0;
      source = "body";
    }

    String actor = "anonymous";
    String optActor = FeatureOptions.foptStr(this.options, "actor", "");
    if (!"".equals(optActor)) {
      actor = optActor;
    }
    if (ctx.ctrl != null && ctx.ctrl.actor != null && !"".equals(ctx.ctrl.actor)) {
      actor = ctx.ctrl.actor;
    }

    Map<String, Object> record = new LinkedHashMap<>();
    record.put("entity", call.entity);
    record.put("op", call.op);
    record.put("actor", actor);
    record.put("amount", amount);
    record.put("currency", this.currency);
    record.put("source", source);
    record.put("attempts", pending.attempts);
    if (call.action != null) {
      record.put("action", call.action);
    }

    // The spend, its sequence number and the last record change together.
    CostPending filed = ended == null ? pending : ended;
    synchronized (this.lock) {
      int calls = filed.called ? 0 : 1;
      filed.called = true;
      spend(amount, reported, estimated);
      this.total.calls += calls;
      bump(this.ops, call.key, amount, calls);
      bump(this.actors, actor, amount, calls);
      this.seq++;
      Map<String, Object> numbered = new LinkedHashMap<>();
      numbered.put("seq", this.seq);
      numbered.putAll(record);
      record = numbered;
      if (ctx.utility != null && ctx.utility.clean != null) {
        Map<String, Object> cleaned = Helpers.toMapAny(ctx.utility.clean.apply(ctx, record));
        record = cleaned == null ? record : cleaned;
      }
      this.last = record;
    }

    if (this.options.get("sink") instanceof Consumer) {
      // A failing sink never changes the operation's outcome.
      try {
        ((Consumer<Map<String, Object>>) this.options.get("sink")).accept(record);
      } catch (RuntimeException e) {
      }
    }
  }

  // Price one attempt: a header figure the API reported, else the rate table,
  // else the flat unit. A redirect can leave the answer with another origin;
  // one with no origin, which a transport given relative URLs reports, is the
  // API's. The amount is returned through `out[0]`, the source by return value.
  private String price(Context ctx, Object res, String url, double[] out) {
    String header = FeatureOptions.foptStr(this.options, "header", "");
    Object landed = res instanceof Map ? ((Map<String, Object>) res).get("url") : null;
    String answered = landed instanceof String && !"".equals(landed) ? (String) landed : url;
    boolean foreign = null != answered && !"".equals(Origin.originOf(answered))
        && !Origin.apiOrigin(ctx, answered);
    if (!"".equals(header) && !foreign) {
      String raw = FeatureOptions.fresHeader(res, header);
      Double n = num(raw);
      if (n != null) {
        out[0] = n * perUnit();
        return "header";
      }
    }

    Double rate = rate(ctx);
    if (rate != null) {
      out[0] = rate;
      return "table";
    }

    double unit = FeatureOptions.foptNum(this.options, "unit", 0.0);
    if (0.0 != unit) {
      out[0] = unit;
      return "unit";
    }

    out[0] = 0.0;
    return "none";
  }

  // The rate table is keyed as rbac's rules are.
  private Double rate(Context ctx) {
    Map<String, Object> rates = FeatureOptions.foptMap(this.options, "rates");
    if (rates == null || rates.isEmpty()) {
      return null;
    }

    for (String key : OpKey.opKeys(ctx)) {
      Object val = rates.get(key);
      if (val instanceof Number) {
        return ((Number) val).doubleValue();
      }
    }
    return null;
  }

  // A usage figure from the parsed result body, priced by perUnit. Read
  // here, not at the transport seam, because the body is one-shot.
  private Double bodyAmount(Context ctx) {
    String path = FeatureOptions.foptStr(this.options, "path", "");
    if ("".equals(path) || ctx.result == null || ctx.result.body == null) {
      return null;
    }
    List<Object> segs = Arrays.asList((Object[]) path.split("\\."));
    Object val = Struct.getpath(ctx.result.body, segs);
    Double n = (val instanceof Number) ? ((Number) val).doubleValue() : num(val);
    if (n == null) {
      return null;
    }
    return n * perUnit();
  }

  // spend and bump run under the lock.
  private void spend(double amount, double reported, double estimated) {
    this.total.amount += amount;
    this.total.reported += reported;
    this.total.estimated += estimated;

    double limit = this.budget.limit;
    this.budget.spent = this.total.amount;
    if (limit > 0.0) {
      this.budget.remaining = Math.max(0.0, limit - this.total.amount);
      if (this.total.amount >= limit) {
        this.budget.exceeded = true;
      }
    } else {
      this.budget.remaining = 0.0;
    }
  }

  private void bump(Map<String, CostBucket> bucket, String key, double amount, int calls) {
    CostBucket entry = bucket.get(key);
    if (entry == null) {
      entry = new CostBucket();
      bucket.put(key, entry);
    }
    entry.calls += calls;
    entry.amount += amount;
  }

  private Double num(Object val) {
    if (val instanceof Number) {
      return ((Number) val).doubleValue();
    }
    if (val instanceof String) {
      try {
        return Double.parseDouble(((String) val).trim());
      } catch (NumberFormatException e) {
        return null;
      }
    }
    return null;
  }

  private double perUnit() {
    return FeatureOptions.foptNum(this.options, "perUnit", 0.0);
  }

  // Render a money amount without an exponent or trailing zeros.
  private String numstr(double n) {
    String s = String.format(Locale.ROOT, "%.10f", n);
    s = s.replaceAll("0+$", "").replaceAll("\\.$", "");
    return "".equals(s) ? "0" : s;
  }
}
