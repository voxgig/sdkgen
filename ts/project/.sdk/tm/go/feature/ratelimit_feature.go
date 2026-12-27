package feature

import (
	"context"
	"math"
	"sync"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type RatelimitFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	mu      sync.Mutex
	tokens  float64
	last    int64

	// Activity tracking (mirrors the ts client._ratelimit record).
	Throttled int
	WaitMs    int
}

func NewRatelimitFeature() *RatelimitFeature {
	return &RatelimitFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "ratelimit",
			Active:  true,
		},
	}
}

func (f *RatelimitFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	if !f.Active {
		return
	}

	rate := foptNum(f.options, "rate", 5)
	burst := foptNum(f.options, "burst", rate)
	f.tokens = burst
	f.last = foptNow(f.options)()

	inner := ctx.Utility.Fetcher

	// A request to another origin is not the API's to pace.
	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		if nil == utility.BareOf(ctx2, url, fetchdef) {
			if err := f.acquire(fsignal(fetchdef)); err != nil {
				return nil, err
			}
		}
		return inner(ctx2, url, fetchdef)
	}
}

func (f *RatelimitFeature) acquire(signal context.Context) error {
	return fwait(f.options, signal, f.reserve())
}

// reserve refills the bucket and takes this call's token under the lock,
// before any wait: a negative count is the calls already queued, so
// overlapping calls pace in turn.
func (f *RatelimitFeature) reserve() int {
	rate := foptNum(f.options, "rate", 5)
	burst := foptNum(f.options, "burst", rate)

	f.mu.Lock()
	defer f.mu.Unlock()

	now := foptNow(f.options)()
	elapsed := now - f.last
	f.last = now
	f.tokens = math.Min(burst, f.tokens+(float64(elapsed)/1000)*rate) - 1

	if f.tokens >= 0 {
		return 0
	}

	waitMs := int(math.Ceil((-f.tokens / rate) * 1000))
	f.Throttled++
	f.WaitMs += waitMs
	return waitMs
}
