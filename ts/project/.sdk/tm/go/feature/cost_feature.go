package feature

import (
	"strconv"
	"strings"
	"sync"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type CostFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Aggregates (mirrors the ts client._cost record), changed under mu.
	mu       sync.Mutex
	Currency string
	Total    *CostTotal
	Ops      map[string]*CostBucket
	Actors   map[string]*CostBucket
	Budget   *CostBudget
	Last     map[string]any

	seq int
}

type CostTotal struct {
	Calls     int
	Attempts  int
	Amount    float64
	Reported  float64
	Estimated float64
}

type CostBucket struct {
	Calls  int
	Amount float64
}

type CostBudget struct {
	Limit     float64
	Spent     float64
	Remaining float64
	Exceeded  bool
}

// Per-operation accumulator, carried on ctx.Out between the transport wrap
// and PreDone.
type costPending struct {
	attempts  int
	amount    float64
	reported  float64
	estimated float64
	source    string
	// Attempts sent and not yet charged, whether the operation has ended and
	// whether its call is counted. The record changes under mu alone, which an
	// attempt's own goroutine takes too.
	open   int
	closed bool
	called bool
}

const costPendingKey = "cost_pending"

// costCall names what a spend is filed under.
type costCall struct {
	key    string
	entity string
	op     string
	action string
}

func NewCostFeature() *CostFeature {
	return &CostFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "cost",
			Active:  true,
		},
	}
}

func (f *CostFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	limit := foptNum(options, "budget", 0)

	f.Currency = foptStr(options, "currency", "USD")
	f.Total = &CostTotal{}
	f.Ops = map[string]*CostBucket{}
	f.Actors = map[string]*CostBucket{}
	f.Budget = &CostBudget{Limit: limit, Remaining: limit}
	f.seq = 0

	if !f.Active {
		return
	}

	inner := ctx.Utility.Fetcher

	// A request to another origin is not the API's to charge.
	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		if nil != utility.BareOf(ctx2, url, fetchdef) {
			return inner(ctx2, url, fetchdef)
		}
		return f.charge(ctx2, url, fetchdef, inner)
	}
}

// PrePoint is the budget gate. It runs before endpoint resolution, so a
// refused call costs nothing at all.
func (f *CostFeature) PrePoint(ctx *core.Context) {
	if !f.Active {
		return
	}

	if _, ok := ctx.Out[costPendingKey].(*costPending); !ok {
		ctx.Out[costPendingKey] = &costPending{source: "none"}
	}

	limit := f.Budget.Limit
	if limit <= 0 {
		return
	}
	f.mu.Lock()
	spent := f.Total.Amount
	if spent >= limit {
		f.Budget.Exceeded = true
	}
	f.mu.Unlock()
	if spent < limit {
		return
	}

	if foptStr(f.options, "onBudget", "warn") != "deny" {
		return
	}

	err := ctx.MakeError("cost_budget",
		"Cost budget of "+fcostNumStr(limit)+" "+f.Currency+" is spent ("+
			fcostNumStr(spent)+" "+f.Currency+" used)")

	// Short-circuit endpoint resolution; MakePoint surfaces this error
	// before any network activity.
	ctx.Out["point"] = err
}

func (f *CostFeature) charge(ctx *core.Context, url string, fetchdef map[string]any,
	inner core.FetcherFunc) (any, error) {

	// PrePoint's record. Direct and Graphql dispatch no hook to file it, and
	// an operation that has ended is filed already.
	op, _ := ctx.Out[costPendingKey].(*costPending)

	f.mu.Lock()
	pending := op
	if op == nil || op.closed {
		pending = &costPending{source: "none"}
	}
	pending.open++
	f.mu.Unlock()

	res, err := inner(ctx, url, fetchdef)

	amount, source := f.price(ctx, res, url, utility.LinkOf(ctx, fetchdef))

	// An attempt still open when its operation ended was charged then.
	f.mu.Lock()
	if !pending.closed {
		pending.open--
		f.tally(pending, amount, source)
	}
	f.mu.Unlock()

	if pending != op {
		call := costCall{key: "_.direct", entity: "_", op: "direct"}
		if op != nil {
			call = f.call(ctx)
		}
		f.commit(ctx, pending, call, op)
	}

	return res, err
}

// tally adds one attempt, priced by its answer where one was read; mu is held.
func (f *CostFeature) tally(pending *costPending, amount float64, source string) {
	pending.attempts++
	pending.amount += amount
	if source == "header" || source == "body" {
		pending.reported += amount
	} else {
		pending.estimated += amount
	}
	pending.source = source
	f.Total.Attempts++
}

// PreDone attributes the operation's spend once the call is finished.
func (f *CostFeature) PreDone(ctx *core.Context) {
	f.finish(ctx, true)
}

// PreUnexpected commits a FAILED operation's spend. When the pipeline errors,
// PreDone never runs, so without this the attempts are counted and the spend
// is not, and a budget could never see the cost of a failed call. Whichever
// hook fires first closes the pending entry, so it commits exactly once.
func (f *CostFeature) PreUnexpected(ctx *core.Context) {
	f.finish(ctx, false)
}

func (f *CostFeature) finish(ctx *core.Context, done bool) {
	if !f.Active {
		return
	}
	pending, _ := ctx.Out[costPendingKey].(*costPending)
	if pending == nil {
		return
	}

	f.mu.Lock()
	ended := pending.closed
	pending.closed = true
	// An attempt the deadline gave up on was sent all the same: charged here,
	// as one that got no answer. It names the source only where no other did.
	answered := pending.source
	for ; pending.open > 0; pending.open-- {
		amount, source := f.price(ctx, nil, "", nil)
		f.tally(pending, amount, source)
	}
	if "none" != answered {
		pending.source = answered
	}
	f.mu.Unlock()

	if ended || (!done && pending.attempts == 0) {
		return
	}

	f.commit(ctx, pending, f.call(ctx), nil)
}

// call is what the operation's spend is filed under.
func (f *CostFeature) call(ctx *core.Context) costCall {
	filed := utility.OpFiled(ctx)
	call := costCall{key: utility.OpFileKey(ctx), entity: "_", op: filed.Op, action: filed.Action}
	if ctx.Op != nil {
		call.entity = ctx.Op.Entity
	}
	return call
}

// ended is the operation's own record, for an attempt sent after its end.
func (f *CostFeature) commit(ctx *core.Context, pending *costPending, call costCall,
	ended *costPending) {
	amount := pending.amount
	reported := pending.reported
	estimated := pending.estimated
	source := pending.source

	// A body figure prices the whole call, so it replaces the per-attempt
	// estimate rather than adding to it, and being server-stated the whole
	// amount counts as reported.
	if ended == nil {
		if body, has := f.body(ctx); has {
			amount = body
			reported = body
			estimated = 0
			source = "body"
		}
	}

	actor := "anonymous"
	if a := foptStr(f.options, "actor", ""); a != "" {
		actor = a
	}
	if ctx.Ctrl != nil && ctx.Ctrl.Actor != "" {
		actor = ctx.Ctrl.Actor
	}

	entry := map[string]any{
		"entity":   call.entity,
		"op":       call.op,
		"actor":    actor,
		"amount":   amount,
		"currency": f.Currency,
		"source":   source,
		"attempts": pending.attempts,
	}
	if "" != call.action {
		entry["action"] = call.action
	}

	filed := pending
	if ended != nil {
		filed = ended
	}

	// The spend, its sequence number and the last record change together.
	f.mu.Lock()
	calls := 1
	if filed.called {
		calls = 0
	}
	filed.called = true
	f.spend(amount, reported, estimated)
	f.Total.Calls += calls
	f.bump(f.Ops, call.key, amount, calls)
	f.bump(f.Actors, actor, amount, calls)
	f.seq++
	entry["seq"] = f.seq
	record := fclean(ctx, entry)
	f.Last = record
	f.mu.Unlock()

	fsink(f.options["sink"], record)
}

// price returns the cost of one attempt: a reported header figure, else the
// rate table, else the flat unit. A redirect can leave the answer with another
// origin; one with no origin, which a transport given relative URLs reports,
// is the API's.
func (f *CostFeature) price(ctx *core.Context, res any, url string,
	link map[string]any) (float64, string) {
	answered := url
	if rm, ok := res.(map[string]any); ok {
		if text, ok := rm["url"].(string); ok && "" != text {
			answered = text
		}
	}
	foreign := "" != utility.OriginOf(answered) && !utility.ApiOrigin(ctx, answered, link)
	if header := foptStr(f.options, "header", ""); header != "" && !foreign {
		if s, ok := fresHeader(res, header); ok {
			if n, err := strconv.ParseFloat(strings.TrimSpace(s), 64); err == nil {
				return n * f.perUnit(), "header"
			}
		}
	}

	if rate, ok := f.rate(ctx); ok {
		return rate, "table"
	}

	if unit := foptNum(f.options, "unit", 0); unit != 0 {
		return unit, "unit"
	}

	return 0, "none"
}

// rate is keyed as rbac's rules are.
func (f *CostFeature) rate(ctx *core.Context) (float64, bool) {
	rates := foptMap(f.options, "rates")
	if rates == nil {
		return 0, false
	}

	for _, key := range utility.OpKeys(ctx, utility.OpCalled(ctx)) {
		if v, has := rates[key]; has {
			switch n := v.(type) {
			case int:
				return float64(n), true
			case int64:
				return float64(n), true
			case float64:
				return n, true
			case float32:
				return float64(n), true
			}
		}
	}
	return 0, false
}

// body reads a usage figure from the parsed result body, priced by perUnit.
// Read here, not at the transport seam, because the body is one-shot.
func (f *CostFeature) body(ctx *core.Context) (float64, bool) {
	path := foptStr(f.options, "path", "")
	if path == "" || ctx.Result == nil || ctx.Result.Body == nil {
		return 0, false
	}

	switch n := vs.GetPath(ctx.Result.Body, path).(type) {
	case int:
		return float64(n) * f.perUnit(), true
	case int64:
		return float64(n) * f.perUnit(), true
	case float64:
		return n * f.perUnit(), true
	case float32:
		return float64(n) * f.perUnit(), true
	case string:
		if v, err := strconv.ParseFloat(strings.TrimSpace(n), 64); err == nil {
			return v * f.perUnit(), true
		}
	}
	return 0, false
}

// spend and bump run under mu.
func (f *CostFeature) spend(amount, reported, estimated float64) {
	f.Total.Amount += amount
	f.Total.Reported += reported
	f.Total.Estimated += estimated

	limit := f.Budget.Limit
	f.Budget.Spent = f.Total.Amount
	if limit > 0 {
		f.Budget.Remaining = limit - f.Total.Amount
		if f.Budget.Remaining < 0 {
			f.Budget.Remaining = 0
		}
		if f.Total.Amount >= limit {
			f.Budget.Exceeded = true
		}
	} else {
		f.Budget.Remaining = 0
	}
}

func (f *CostFeature) bump(bucket map[string]*CostBucket, key string, amount float64, calls int) {
	b := bucket[key]
	if b == nil {
		b = &CostBucket{}
		bucket[key] = b
	}
	b.Calls += calls
	b.Amount += amount
}

func (f *CostFeature) perUnit() float64 {
	return foptNum(f.options, "perUnit", 0)
}

// fcostNumStr renders a money amount without an exponent or trailing zeros.
func fcostNumStr(n float64) string {
	return strconv.FormatFloat(n, 'f', -1, 64)
}
