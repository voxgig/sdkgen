// ProjectName SDK — cost feature (mirrors ts src/feature/cost/CostFeature.ts).
// Cost tracking and spend budget. Uses BOTH seams, which is the point of the
// feature: money is spent per HTTP ATTEMPT (a retried call is charged again,
// because the upstream API charges it again), but it is owed by an OPERATION.
// So the transport wrap prices each attempt, and preDone attributes the
// running total to the call's first op key and to the caller (the per-call ctrl
// actor, the same actor the audit feature records).
//
// The price of an attempt comes from the first source that answers: a
// response header (`header` x `perUnit`), the rate table (`rates`, keyed as
// rbac's rules are), then the flat `unit`. A body figure
// (`path` x `perUnit`, e.g. "usage.total_tokens") is read at preDone instead,
// from the already-parsed result, and describes the whole call, so it
// REPLACES the per-attempt estimate rather than adding to it.
//
// `budget` caps total spend. With `onBudget: "deny"` a further operation is
// refused at prePoint, before an endpoint is resolved and before anything
// reaches the network.
//
// ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
// cache is charged for money that was never spent. The default (map) order
// puts cache innermost and cost outside it, so activate them in list form
// with cost first.

#ifndef SDK_FEATURE_COST_HPP
#define SDK_FEATURE_COST_HPP

#include <exception>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "../utility/op_key.hpp"
#include "../utility/origin.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class CostFeature : public BaseFeature {
public:
  struct CostBucket {
    int calls = 0;
    double amount = 0.0;
  };

  struct CostTotal {
    int calls = 0;
    int attempts = 0;
    double amount = 0.0;
    double reported = 0.0;
    double estimated = 0.0;
  };

  struct CostBudget {
    double limit = 0.0;
    double spent = 0.0;
    double remaining = 0.0;
    bool exceeded = false;
  };

  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Aggregates (mirrors the ts client._cost record), changed under the lock.
  std::string currency = "USD";
  CostTotal total;
  std::map<std::string, CostBucket> ops;
  std::map<std::string, CostBucket> actors;
  CostBudget budget;
  Value last = Value::undef();

  CostFeature() : BaseFeature("cost", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);

    double limit = fopt::foptNum(options, "budget", 0.0);

    currency = fopt::foptStr(options, "currency", "USD");
    total = CostTotal();
    ops.clear();
    actors.clear();
    budget = CostBudget();
    budget.limit = limit;
    budget.remaining = limit;
    last = Value::undef();
    seq = 0;

    if (!active) return;

    auto inner = ctx->utility->fetcher;
    ctx->utility->fetcher = [this, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      // A request to another origin is not the API's to charge.
      if (util::bareOf(ctx2, url, fetchdef)) return inner(ctx2, url, fetchdef);
      return charge(ctx2, url, fetchdef, inner);
    };
  }

  // The budget gate. Runs before endpoint resolution, so a refused call costs
  // nothing at all.
  void prePoint(CtxPtr ctx) override {
    if (!active) return;

    if (!pendingOf(ctx)) ctx->out.held["cost"] = std::make_shared<Pending>();

    double spent = 0.0;
    {
      std::lock_guard<std::mutex> hold(lock);
      spent = total.amount;
      if (budget.limit <= 0.0 || spent < budget.limit) return;

      budget.exceeded = true;
    }

    if (fopt::foptStr(options, "onBudget", "warn") != "deny") return;

    auto err = ctx->makeError("cost_budget",
                              "Cost budget of " + numstr(budget.limit) + " " + currency +
                                  " is spent (" + numstr(spent) + " " + currency +
                                  " used)");
    // Short-circuit endpoint resolution; makePoint surfaces this error.
    ctx->out.pointError = err;
  }

  // Attribute the operation's spend once the call is finished.
  void preDone(CtxPtr ctx) override {
    finish(ctx, true);
  }

  // A failed operation still spent the money. When the pipeline throws,
  // preDone never runs, so without this the attempts are counted and the spend
  // is not, and a budget could never see the cost of a failed call. Whichever
  // hook fires first closes the pending entry, so it commits exactly once.
  void preUnexpected(CtxPtr ctx) override {
    finish(ctx, false);
  }

private:
  // Per-operation accumulator, held on the call (ctx->out.held).
  struct Pending {
    int attempts = 0;
    double amount = 0.0;
    double reported = 0.0;
    double estimated = 0.0;
    std::string source = "none";
    // Attempts sent and not yet charged, whether the operation has ended and
    // whether its call is counted. The record changes under the lock alone:
    // an attempt that `timeout` sent has a thread of its own.
    int open = 0;
    bool closed = false;
    bool called = false;
  };

  using PendingPtr = std::shared_ptr<Pending>;

  std::mutex lock;
  int seq = 0;

  static PendingPtr pendingOf(const CtxPtr& ctx) {
    auto at = ctx->out.held.find("cost");
    return ctx->out.held.end() == at ? nullptr : std::static_pointer_cast<Pending>(at->second);
  }

  // What a spend is filed under. An empty action names none.
  struct Call {
    std::string key = "_._";
    std::string entity = "_";
    std::string op = "_";
    std::string action;
  };

  void finish(CtxPtr ctx, bool done) {
    if (!active) return;

    PendingPtr p = pendingOf(ctx);
    if (!p) return;

    {
      std::lock_guard<std::mutex> hold(lock);
      if (p->closed) return;
      p->closed = true;
      // An attempt the deadline gave up on was sent all the same: charged
      // here, as one that got no answer. It names the source only where no
      // other did.
      const std::string source = p->source;
      for (; 0 < p->open; p->open--) tally(ctx, *p, Value::undef(), "");
      if ("none" != source) p->source = source;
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
    if (!done && 0 == p->attempts) return;

    commit(ctx, p, callOf(ctx), nullptr);
  }

  // What the operation's spend is filed under.
  static Call callOf(const CtxPtr& ctx) {
    Call call;
    call.key = util::opFileKey(ctx);
    if (ctx->op) {
      if (!ctx->op->entity.empty()) call.entity = ctx->op->entity;
      if (!ctx->op->name.empty()) call.op = ctx->op->name;
    }
    call.action = util::opAction(ctx);
    return call;
  }

  // Commit one operation's spend: totals, budget, per-op and per-actor
  // attribution, and the record. Shared by finish and by the attempts charge
  // commits, which have no preDone to reach. `ended` is the operation's own
  // record, for an attempt sent after its end: it adds its spend, and a call
  // only where the operation counted none.
  void commit(CtxPtr ctx, const PendingPtr& p, const Call& call, const PendingPtr& ended) {
    double amount = p->amount;
    double reported = p->reported;
    double estimated = p->estimated;
    std::string source = p->source;

    // A body figure prices the whole call, so it replaces the per-attempt
    // estimate rather than adding to it, and being server-stated the whole
    // amount counts as reported.
    double body = 0.0;
    if (!ended && bodyAmount(ctx, body)) {
      amount = body;
      reported = body;
      estimated = 0.0;
      source = "body";
    }

    std::string actor = "anonymous";
    std::string optActor = fopt::foptStr(options, "actor", "");
    if (!optActor.empty()) actor = optActor;
    if (ctx->ctrl && !ctx->ctrl->actor.empty()) actor = ctx->ctrl->actor;

    Value record = vmap();
    map_put(record, "seq", Value(0));
    map_put(record, "entity", Value(call.entity));
    map_put(record, "op", Value(call.op));
    map_put(record, "actor", Value(actor));
    map_put(record, "amount", Value(amount));
    map_put(record, "currency", Value(currency));
    map_put(record, "source", Value(source));
    map_put(record, "attempts", Value(p->attempts));
    if (!call.action.empty()) map_put(record, "action", Value(call.action));

    // The spend, its sequence number and the last record change together.
    {
      std::lock_guard<std::mutex> hold(lock);
      Pending& filed = ended ? *ended : *p;
      const int calls = filed.called ? 0 : 1;
      filed.called = true;
      spend(amount, reported, estimated);
      total.calls += calls;
      bump(ops, call.key, amount, calls);
      bump(actors, actor, amount, calls);
      seq++;
      map_put(record, "seq", Value(seq));
      record = ctx->utility->clean(ctx, record);
      last = record;
    }

    Value sink = getp(options, "sink");
    if (sink.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      // A failing sink never changes the operation's outcome.
      try {
        sink.as_injector()(inj, vlist({record}), std::string(""), Value::undef());
      }
      catch (...) {
      }
    }
  }

  Value charge(CtxPtr ctx, const std::string& url, const Value& fetchdef,
               const std::function<Value(CtxPtr, const std::string&, const Value&)>& inner) {
    // prePoint's record. direct() and graphql() reach the transport without
    // dispatching any pipeline hook, so none will file theirs, and an
    // operation that has ended is filed already: such an attempt is committed
    // below, or it would never be counted.
    PendingPtr op = pendingOf(ctx);
    PendingPtr p;
    {
      std::lock_guard<std::mutex> hold(lock);
      p = !op || op->closed ? std::make_shared<Pending>() : op;
      p->open++;
    }

    // A throwing transport still costs an attempt. Without this, a run of
    // connection-level failures under `retry` (which catches and tries again)
    // would be charged nothing at all, and an onBudget "deny" ceiling could
    // never stop it.
    Value res = Value::undef();
    bool threw = false;
    std::exception_ptr caught;
    try {
      res = inner(ctx, url, fetchdef);
    } catch (...) {
      threw = true;
      caught = std::current_exception();
    }

    // An attempt still open when its operation ended was charged then.
    {
      std::lock_guard<std::mutex> hold(lock);
      if (!p->closed) {
        p->open--;
        tally(ctx, *p, res, url);
      }
    }

    if (p != op) {
      commit(ctx, p, op ? callOf(ctx) : Call{"_.direct", "_", "direct", ""}, op);
    }

    if (threw) {
      std::rethrow_exception(caught);
    }

    return res;
  }

  // Adds one attempt, priced by its answer where one was read; runs under the
  // lock.
  void tally(const CtxPtr& ctx, Pending& p, const Value& res, const std::string& url) {
    std::string source = "none";
    double amount = price(ctx, res, url, source);

    // Accumulated here, committed once at preDone. Adding each attempt to the
    // running total and then subtracting it again when a body figure
    // supersedes it loses precision to catastrophic cancellation.
    //
    // Reported and estimated are kept apart per ATTEMPT: a 503 priced from the
    // rate table followed by a 200 carrying the cost header is part estimate,
    // part reported, and collapsing both into the final attempt's category
    // would corrupt the split.
    p.attempts++;
    p.amount += amount;
    if ("header" == source || "body" == source) p.reported += amount;
    else p.estimated += amount;
    p.source = source;

    total.attempts++;
  }

  // Price one attempt: a header figure the API reported, else the rate table,
  // else the flat unit. A redirect can leave the answer with another origin; one
  // with no origin, which a transport given relative URLs reports, is the API's.
  double price(CtxPtr ctx, const Value& res, const std::string& url, std::string& source) {
    const std::string answered = as_str(getp(res, "url"));
    const std::string& at = answered.empty() ? url : answered;
    const bool foreign = !util::originOf(at).empty() && !util::apiOrigin(ctx, at);
    std::string header = fopt::foptStr(options, "header", "");
    if (!header.empty() && !foreign) {
      std::string raw = fopt::fresHeader(res, header);
      double n = 0.0;
      if (readNumber(raw, n)) {
        source = "header";
        return n * perUnit();
      }
    }

    double rate = 0.0;
    if (rateFor(ctx, rate)) {
      source = "table";
      return rate;
    }

    double unit = fopt::foptNum(options, "unit", 0.0);
    if (unit != 0.0) {
      source = "unit";
      return unit;
    }

    source = "none";
    return 0.0;
  }

  // The rate table is keyed as rbac's rules are.
  bool rateFor(CtxPtr ctx, double& out) {
    Value rates = fopt::foptMap(options, "rates");
    if (is_nullish(rates)) return false;

    for (const std::string& key : util::opKeys(ctx)) {
      Value v = getp(rates, key);
      if (v.is_number()) {
        out = v.as_double();
        return true;
      }
    }
    return false;
  }

  // A usage figure from the parsed result body, priced by perUnit. Read here,
  // not at the transport seam, because the body is one-shot.
  bool bodyAmount(CtxPtr ctx, double& out) {
    std::string path = fopt::foptStr(options, "path", "");
    if (path.empty() || !ctx->result) return false;

    Value body = ctx->result->body;
    if (is_nullish(body)) return false;

    Value v = Struct::getpath(body, splitDots(path));
    if (v.is_number()) {
      out = v.as_double() * perUnit();
      return true;
    }
    if (v.is_string()) {
      double n = 0.0;
      if (!readNumber(v.as_string(), n)) return false;
      out = n * perUnit();
      return true;
    }
    return false;
  }

  // spend and bump run under the lock.
  void spend(double amount, double reported, double estimated) {
    total.amount += amount;
    total.reported += reported;
    total.estimated += estimated;

    budget.spent = total.amount;
    if (budget.limit > 0.0) {
      budget.remaining = budget.limit - total.amount;
      if (budget.remaining < 0.0) budget.remaining = 0.0;
      if (total.amount >= budget.limit) budget.exceeded = true;
    } else {
      budget.remaining = 0.0;
    }
  }

  void bump(std::map<std::string, CostBucket>& bucket, const std::string& key,
            double amount, int calls) {
    CostBucket& b = bucket[key];
    b.calls += calls;
    b.amount += amount;
  }

  double perUnit() { return fopt::foptNum(options, "perUnit", 0.0); }

  static std::string numstr(double n) { return Struct::stringify(Value(n)); }

  // The body figure is a dot path; Struct::getpath takes segments. (paging
  // carries its own copy for the same reason: feature source is trimmed per
  // project, so a shared helper would vanish with whichever feature owns it.)
  static std::vector<std::string> splitDots(const std::string& path) {
    std::vector<std::string> out;
    std::string cur;
    for (char c : path) {
      if (c == '.') {
        if (!cur.empty()) out.push_back(cur);
        cur.clear();
      } else {
        cur.push_back(c);
      }
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
  }
};

} // namespace sdk

#endif // SDK_FEATURE_COST_HPP
