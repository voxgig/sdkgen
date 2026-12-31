package feature

import (
	"context"
	"fmt"
	"maps"
	"reflect"
	"sync"
	"time"

	"GOMODULE/core"
	"GOMODULE/utility"
)

// Per-request timeout. Wraps the active transport and races each attempt, its
// answer's body included, against a deadline; if the deadline wins, the
// request resolves to a `timeout` error instead of hanging. The inner
// transport finishes in its own goroutine, on its own copy of the call, and
// its answer is let go, as the ts feature lets go of the losing racer's.
type TimeoutFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._timeout record).
	mu    sync.Mutex
	Count int
	Ms    int
}

func NewTimeoutFeature() *TimeoutFeature {
	return &TimeoutFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "timeout",
			Active:  true,
		},
	}
}

func (f *TimeoutFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	if !f.Active {
		return
	}

	inner := ctx.Utility.Fetcher

	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		return f.withTimeout(ctx2, url, fetchdef, inner)
	}
}

func (f *TimeoutFeature) withTimeout(ctx *core.Context, url string, fetchdef map[string]any,
	inner core.FetcherFunc) (any, error) {

	ms := foptInt(f.options, "ms", 30000)
	if ms <= 0 || isTransfer(ctx, fetchdef) {
		// A file transfer is timed by the core fetcher's connect and idle limits.
		return inner(ctx, url, fetchdef)
	}

	// The deadline runs from here, not from the wait. Deadline and response land
	// in one channel, first in first out: a response that arrived in time is
	// taken however late the caller is scheduled, a late one is a timeout.
	type landed struct {
		res      any
		err      error
		at       int64
		over     error
		deadline bool
	}
	now := foptNow(f.options)
	start := now()
	out := make(chan landed, 2)
	remaining := int64(ms) - (now() - start)
	if remaining < 0 {
		remaining = 0
	}
	timer := time.AfterFunc(time.Duration(remaining)*time.Millisecond, func() {
		out <- landed{deadline: true}
	})
	defer timer.Stop()
	// The request carries a context ending at the deadline or at the caller's
	// own cancel, so a live request is cancelled rather than left running.
	caller := fsignal(fetchdef)
	parent := caller
	if parent == nil {
		parent = context.Background()
	}
	bounded, cancel := context.WithTimeout(parent, time.Duration(ms)*time.Millisecond)
	defer cancel()
	own, sent, keep := apart(ctx, fetchdef)
	sent["signal"] = bounded
	// An answer no one waits for any more is let go, now or when it lands.
	var mu sync.Mutex
	gone := false
	go func() {
		res, err := inner(own, url, sent)
		if nil == err {
			res = utility.ReadAhead(own, res, bounded)
		}
		at, over := now(), bounded.Err()
		mu.Lock()
		defer mu.Unlock()
		if gone {
			utility.CancelBody(res)
			return
		}
		out <- landed{res: res, err: err, at: at, over: over}
	}()
	abandon := func() {
		mu.Lock()
		defer mu.Unlock()
		gone = true
		for {
			select {
			case late := <-out:
				utility.CancelBody(late.res)
			default:
				return
			}
		}
	}

	var got landed
	select {
	case got = <-out:
	case <-parent.Done():
		abandon()
		return nil, parent.Err()
	}
	if got.deadline {
		select {
		case got = <-out:
		default:
		}
	}
	expired := got.over != nil && parent.Err() == nil
	if got.deadline || expired || int64(ms) < got.at-start {
		abandon()
		utility.CancelBody(got.res)
		return nil, f.timeout(ctx, ms)
	}
	if got.err == nil && got.over != nil {
		utility.CancelBody(got.res)
		return nil, parent.Err()
	}
	keep()
	return got.res, got.err
}

// apart gives an attempt its own copy of what a transport writes on a call:
// past the deadline it goes on writing while the caller reads the call. keep
// hands those writes back, once the caller has taken the attempt's answer.
func apart(ctx *core.Context, fetchdef map[string]any) (*core.Context, map[string]any, func()) {
	var kept []func()
	mine := func(live map[string]any) map[string]any {
		copied := maps.Clone(live)
		kept = append(kept, func() {
			clear(live)
			maps.Copy(live, copied)
		})
		return copied
	}

	own, sent := *ctx, map[string]any{}
	maps.Copy(sent, fetchdef)
	own.Out, own.Links = mine(ctx.Out), utility.CallLinks(ctx)
	if ctx.Ctrl != nil {
		ctrl := *ctx.Ctrl
		ctrl.Explain = mine(ctrl.Explain)
		own.Ctrl = &ctrl
	}
	headers, _ := fetchdef["headers"].(map[string]any)
	copied := mine(headers)
	if headers != nil {
		sent["headers"] = copied
	}
	if ctx.Spec != nil {
		spec := *ctx.Spec
		if reflect.ValueOf(spec.Headers).Pointer() == reflect.ValueOf(headers).Pointer() {
			spec.Headers = copied
		}
		own.Spec = &spec
	}

	return &own, sent, func() {
		for _, hand := range kept {
			hand()
		}
	}
}

func (f *TimeoutFeature) timeout(ctx *core.Context, ms int) error {
	f.track(ms)
	return ctx.MakeError("timeout", fmt.Sprintf("Request exceeded timeout of %dms", ms))
}

func (f *TimeoutFeature) track(ms int) {
	f.mu.Lock()
	f.Count++
	f.Ms = ms
	f.mu.Unlock()
}

func isTransfer(ctx *core.Context, fetchdef map[string]any) bool {
	if transfer, ok := fetchdef["transfer"].(*core.Transfer); ok && nil != transfer {
		return true
	}
	return nil != ctx && nil != ctx.Transfer
}
