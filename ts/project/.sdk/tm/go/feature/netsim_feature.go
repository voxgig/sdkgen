package feature

import (
	"fmt"
	"sync"

	"GOMODULE/core"
)

type NetsimFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	faults  func(*core.Context, any, map[string]any) any

	// The generator's seed and the activity tracking (mirrors the ts
	// client._netsim record) change under mu.
	mu      sync.Mutex
	seed    int64
	Calls   int
	Applied []map[string]any
}

func NewNetsimFeature() *NetsimFeature {
	return &NetsimFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "netsim",
			Active:  true,
		},
	}
}

func (f *NetsimFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	f.seed = int64(foptInt(f.options, "seed", 0))
	if f.seed == 0 {
		f.seed = 1
	}
	body, _ := f.options["body"].(map[string]any)
	f.faults = core.BodyFaults(body, func(ms int) error { return fwait(f.options, nil, ms) })

	if !f.Active {
		return
	}

	inner := ctx.Utility.Fetcher

	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		return f.simulate(ctx2, url, fetchdef, inner)
	}
}

func (f *NetsimFeature) simulate(ctx *core.Context, url string, fetchdef map[string]any,
	inner core.FetcherFunc) (any, error) {

	opts := f.options
	f.mu.Lock()
	f.Calls++
	call := f.Calls
	f.mu.Unlock()

	// Record the simulated conditions for test/debug inspection.
	applied := map[string]any{}

	// Total outage: every call fails at the transport level.
	if foptBool(opts, "offline", false) {
		if err := f.sleep(f.pickLatency(), fetchdef); err != nil {
			return nil, err
		}
		applied["offline"] = true
		f.track(ctx, applied)
		return nil, ctx.MakeError("netsim_offline",
			"Simulated network offline (URL was: \""+url+"\")")
	}

	// Connection-level errors for the first N calls (e.g. ECONNRESET).
	if call <= foptInt(opts, "errorTimes", 0) {
		if err := f.sleep(f.pickLatency(), fetchdef); err != nil {
			return nil, err
		}
		applied["error"] = true
		f.track(ctx, applied)
		return nil, ctx.MakeError("netsim_conn",
			fmt.Sprintf("Simulated connection error (call %d)", call))
	}

	// Rate-limit responses (HTTP 429 + Retry-After) for the first N calls.
	if call <= foptInt(opts, "rateLimitTimes", 0) {
		if err := f.sleep(f.pickLatency(), fetchdef); err != nil {
			return nil, err
		}
		applied["rateLimited"] = true
		f.track(ctx, applied)
		return f.respond(429, nil, map[string]any{
			"statusText": "Too Many Requests",
			"headers": map[string]any{
				"retry-after": fmt.Sprintf("%d", foptInt(opts, "retryAfter", 0)),
			},
		}), nil
	}

	// Retryable failure status for the first N calls, or every Nth call,
	// or pseudo-randomly at `failRate`.
	failStatus := foptInt(opts, "failStatus", 503)
	failEvery := foptInt(opts, "failEvery", 0)
	failByCount := call <= foptInt(opts, "failTimes", 0)
	failByEvery := failEvery > 0 && call%failEvery == 0
	failRate := foptNum(opts, "failRate", 0)
	failByRate := failRate > 0 && f.rand() < failRate
	if failByCount || failByEvery || failByRate {
		if err := f.sleep(f.pickLatency(), fetchdef); err != nil {
			return nil, err
		}
		applied["failStatus"] = failStatus
		f.track(ctx, applied)
		return f.respond(failStatus, nil, map[string]any{
			"statusText": "Simulated Failure",
		}), nil
	}

	// Otherwise: apply latency then delegate to the real transport.
	latency := f.pickLatency()
	applied["latency"] = latency
	f.track(ctx, applied)
	if err := f.sleep(latency, fetchdef); err != nil {
		return nil, err
	}
	res, err := inner(ctx, url, fetchdef)
	if nil != err {
		return res, err
	}
	return f.faults(ctx, res, fetchdef), nil
}

// pickLatency yields ms: a fixed number, or a uniform sample from {min,max}.
func (f *NetsimFeature) pickLatency() int {
	l, has := f.options["latency"]
	if !has || l == nil {
		return 0
	}
	if lm, ok := l.(map[string]any); ok {
		min := foptInt(lm, "min", 0)
		max := foptInt(lm, "max", min)
		if max <= min {
			return min
		}
		return min + int(f.rand()*float64(max-min))
	}
	fixed := foptInt(f.options, "latency", 0)
	if fixed < 0 {
		return 0
	}
	return fixed
}

func (f *NetsimFeature) sleep(ms int, fetchdef map[string]any) error {
	return fwait(f.options, fsignal(fetchdef), ms)
}

// rand yields a deterministic 0..1 pseudo-random via a linear congruential
// generator.
func (f *NetsimFeature) rand() float64 {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.seed = (f.seed*1103515245 + 12345) & 0x7fffffff
	return float64(f.seed) / float64(0x7fffffff)
}

func (f *NetsimFeature) track(ctx *core.Context, applied map[string]any) {
	f.mu.Lock()
	f.Applied = append(f.Applied, applied)
	max := foptInt(f.options, "max", 1000)
	for 0 < len(f.Applied) && max < len(f.Applied) {
		f.Applied = f.Applied[1:]
	}
	calls, all := f.Calls, f.Applied
	f.mu.Unlock()
	if ctx.Ctrl != nil && ctx.Ctrl.Explain != nil {
		ctx.Ctrl.Explain["netsim"] = map[string]any{
			"calls":   calls,
			"applied": all,
		}
	}
}

// respond builds a transport-shaped response (matching the test feature's
// mock) that the result pipeline understands.
func (f *NetsimFeature) respond(status int, data any, extra map[string]any) map[string]any {
	out := map[string]any{
		"status":     status,
		"statusText": "OK",
		"json":       (func() any)(func() any { return data }),
		"body":       []byte("not-used"),
		"headers":    map[string]any{},
	}
	for k, v := range extra {
		out[k] = v
	}
	return out
}
