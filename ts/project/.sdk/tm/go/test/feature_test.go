package sdktest

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
	feat "GOMODULE/feature"
	"GOMODULE/utility"
)

// fhWorkerClock is a clock standing at 0 until the transport has run and at
// later from then on, with a server that runs it: the caller reads the start,
// the worker reads the arrival. A failure makes the server fail with it.
func fhWorkerClock(later int64, failure error) (func() int64, sdk.FetcherFunc) {
	var fetched int32
	now := func() int64 {
		if 1 == atomic.LoadInt32(&fetched) {
			return later
		}
		return 0
	}
	server := func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
		atomic.StoreInt32(&fetched, 1)
		if failure != nil {
			return nil, failure
		}
		return fhResponse(200, map[string]any{"ok": true}, nil), nil
	}
	return now, server
}

// --- option coercion --------------------------------------------------------

type fhRetries int

func vsGetPath(node any, keys ...string) any {
	cur := node
	for _, k := range keys {
		m, ok := cur.(map[string]any)
		if !ok {
			return nil
		}
		cur = m[k]
	}
	return cur
}

// go read a closed type switch and silently used the DEFAULT for any other
// numeric type. `retry` makes the budget observable as a call count, so a
// dropped option shows as the default of 2 rather than the 4 asked for.
func TestFeatureOptionNumericTypes(t *testing.T) {
	fhSkipWithout(t, "retry")

	var jsonNum map[string]any
	dec := json.NewDecoder(strings.NewReader(`{"retries":4}`))
	dec.UseNumber()
	if err := dec.Decode(&jsonNum); err != nil {
		t.Fatalf("decode: %v", err)
	}

	cases := []struct {
		name string
		val  any
	}{
		{"int", 4},
		{"int8", int8(4)},
		{"int16", int16(4)},
		{"int32", int32(4)},
		{"int64", int64(4)},
		{"uint", uint(4)},
		{"uint8", uint8(4)},
		{"uint16", uint16(4)},
		{"uint32", uint32(4)},
		{"uint64", uint64(4)},
		{"float32", float32(4)},
		{"float64", float64(4)},
		{"json.Number", jsonNum["retries"]},
		{"defined int", fhRetries(4)},
	}

	const want = 5

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
				return fhResponse(500, nil, nil), nil
			}}
			h := fhMake(rec.fetch, fhF(feat.NewRetryFeature(), map[string]any{
				"retries": c.val, "minDelay": 0, "jitter": false,
			}))
			h.op(fhOpSpec{op: "load"})
			if len(rec.calls) != want {
				t.Fatalf("%s: retries was not honoured - %d call(s), want %d "+
					"(the default budget of 2 gives 3)", c.name, len(rec.calls), want)
			}
		})
	}

	t.Run("survives-the-real-makeoptions", func(t *testing.T) {
		// fhMake calls Init directly, so the cases above never meet the option
		// VALIDATOR. To reflect a json.Number is a string, and an option the
		// validator judges by a rule the readers do not is the same defect
		// one layer up.
		client := sdk.TestSDK(nil, nil)
		utility := client.GetUtility()
		ctx := utility.MakeContext(map[string]any{
			"client": client, "utility": utility,
		}, client.GetRootCtx())
		ctx.Options = atPath(map[string]any{
			"feature": map[string]any{
				"retry": map[string]any{"active": true, "count": jsonNum["retries"]},
			},
		})
		ctx.Config = map[string]any{"options": map[string]any{},
			"feature": map[string]any{"retry": map[string]any{}}}

		opts, err := utility.MakeOptions(ctx)
		if err != nil {
			t.Fatal(err)
		}
		got := vsGetPath(atHome(opts), "feature", "retry", "count")
		if n, ok := got.(int64); !ok || n != 4 {
			t.Fatalf("MakeOptions did not canonicalise the option: %v (%T), want int64(4)", got, got)
		}
	})

	t.Run("a-non-number-still-falls-back", func(t *testing.T) {
		// A string is not a Number in java either.
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(500, nil, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewRetryFeature(), map[string]any{
			"retries": "4", "minDelay": 0, "jitter": false,
		}))
		h.op(fhOpSpec{op: "load"})
		if len(rec.calls) != 3 {
			t.Fatalf("a string option was coerced: %d call(s), want 3 (the default budget)",
				len(rec.calls))
		}
	})
}

// What a feature that lists its records on the client keeps of them. The
// default keeps a thousand.
var fhMaxCases = []struct {
	max     any
	records int
	kept    int
}{{2, 3, 2}, {0, 3, 0}, {nil, 1001, 1000}}

// --- netsim -----------------------------------------------------------------

func TestFeatureNetsim(t *testing.T) {
	fhSkipWithout(t, "netsim")

	t.Run("fixed-latency-then-delegate", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"latency": 250, "sleep": clock.sleep}))
		res := h.op(fhOpSpec{op: "load", ctrl: map[string]any{"explain": map[string]any{}}})
		if !res.ok {
			t.Fatalf("expected ok, got err: %v", res.err)
		}
		if clock.t != 250 {
			t.Errorf("expected 250ms latency, got %d", clock.t)
		}
		if f.Calls != 1 {
			t.Errorf("expected 1 call, got %d", f.Calls)
		}
	})

	t.Run("ranged-latency-in-min-max", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"latency": map[string]any{"min": 100, "max": 300},
			"seed":    7,
			"sleep":   clock.sleep,
		}))
		h.op(fhOpSpec{op: "load"})
		if clock.t < 100 || clock.t >= 300 {
			t.Errorf("expected latency in [100,300), got %d", clock.t)
		}
	})

	t.Run("equal-min-max-latency-exact", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"latency": map[string]any{"min": 50, "max": 50},
			"sleep":   clock.sleep,
		}))
		h.op(fhOpSpec{op: "load"})
		if clock.t != 50 {
			t.Errorf("expected exactly 50ms, got %d", clock.t)
		}
	})

	t.Run("failTimes-returns-retryable-status", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"failTimes": 2, "failStatus": 503}))
		if res := h.op(fhOpSpec{op: "load"}); res.result.Status != 503 {
			t.Errorf("expected 503, got %d", res.result.Status)
		}
		if res := h.op(fhOpSpec{op: "load"}); res.result.Status != 503 {
			t.Errorf("expected 503, got %d", res.result.Status)
		}
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected third call to succeed, got err: %v", res.err)
		}
	})

	t.Run("failEvery-fails-every-nth", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"failEvery": 2}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("call 1 should succeed: %v", res.err)
		}
		if res := h.op(fhOpSpec{op: "load"}); res.ok {
			t.Error("call 2 should fail")
		}
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("call 3 should succeed: %v", res.err)
		}
	})

	t.Run("failRate-with-seed-deterministic", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"failRate": 1, "seed": 5}))
		if res := h.op(fhOpSpec{op: "load"}); res.ok {
			t.Error("expected deterministic failure")
		}
	})

	t.Run("errorTimes-connection-error", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"errorTimes": 1}))
		res := h.op(fhOpSpec{op: "load"})
		if fhErrCode(res.err) != "netsim_conn" {
			t.Errorf("expected netsim_conn, got %v", res.err)
		}
	})

	t.Run("offline-fails-every-call", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"offline": true}))
		res := h.op(fhOpSpec{op: "load"})
		if fhErrCode(res.err) != "netsim_offline" {
			t.Errorf("expected netsim_offline, got %v", res.err)
		}
	})

	t.Run("rateLimitTimes-429-retry-after", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"rateLimitTimes": 1, "retryAfter": 3}))
		res := h.op(fhOpSpec{op: "load"})
		if res.result.Status != 429 {
			t.Errorf("expected 429, got %d", res.result.Status)
		}
		if res.result.Headers["retry-after"] != "3" {
			t.Errorf("expected retry-after 3, got %v", res.result.Headers["retry-after"])
		}
	})

	t.Run("keeps-the-last-max-records", func(t *testing.T) {
		for _, c := range fhMaxCases {
			f := feat.NewNetsimFeature()
			h := fhMake(nil, fhF(f, map[string]any{"errorTimes": 1, "failTimes": 2, "max": c.max}))
			for i := 0; i < c.records; i++ {
				h.op(fhOpSpec{op: "load"})
			}
			if f.Calls != c.records || len(f.Applied) != c.kept {
				t.Fatalf("max %v: %d calls counted, %d records kept, want %d and %d",
					c.max, f.Calls, len(f.Applied), c.records, c.kept)
			}
			if c.kept > 0 && f.Applied[0]["failStatus"] != 503 {
				t.Errorf("max %v: the oldest record kept is %v, want the second call's", c.max, f.Applied[0])
			}
		}
	})

	t.Run("inactive-does-not-wrap", func(t *testing.T) {
		f := feat.NewNetsimFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false, "offline": true}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("inactive netsim must not simulate: %v", res.err)
		}
		if f.Calls != 0 {
			t.Errorf("expected 0 simulated calls, got %d", f.Calls)
		}
	})
}

// --- retry ------------------------------------------------------------------

func TestFeatureRetry(t *testing.T) {
	fhSkipWithout(t, "retry")

	t.Run("retries-transient-then-succeeds", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		clock := &fhClock{}
		rf := feat.NewRetryFeature()
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"failTimes": 2, "failStatus": 503}),
			fhF(rf, map[string]any{"retries": 3, "minDelay": 10, "jitter": false, "sleep": clock.sleep}),
		)
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Fatalf("expected success after retries: %v", res.err)
		}
		if rf.Attempts != 2 {
			t.Errorf("expected 2 retries, got %d", rf.Attempts)
		}
	})

	t.Run("gives-up-after-budget", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		clock := &fhClock{}
		rf := feat.NewRetryFeature()
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"failTimes": 9, "failStatus": 500}),
			fhF(rf, map[string]any{"retries": 2, "minDelay": 1, "jitter": false, "sleep": clock.sleep}),
		)
		res := h.op(fhOpSpec{op: "load"})
		if res.result.Status != 500 {
			t.Errorf("expected final 500, got %d", res.result.Status)
		}
	})

	t.Run("keeps-the-last-max-records", func(t *testing.T) {
		for _, c := range fhMaxCases {
			clock := &fhClock{}
			rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
				if n <= c.records {
					return fhResponse(503, nil, nil), nil
				}
				return fhResponse(200, map[string]any{"ok": true}, nil), nil
			}}
			f := feat.NewRetryFeature()
			h := fhMake(rec.fetch, fhF(f, map[string]any{"retries": c.records, "max": c.max,
				"minDelay": 1, "factor": 1, "jitter": false, "sleep": clock.sleep}))
			if res := h.op(fhOpSpec{op: "load"}); !res.ok {
				t.Fatalf("expected success after the retries: %v", res.err)
			}
			if f.Attempts != c.records || len(f.Retries) != c.kept {
				t.Fatalf("max %v: %d attempts counted, %d records kept, want %d and %d",
					c.max, f.Attempts, len(f.Retries), c.records, c.kept)
			}
			if c.kept > 0 && f.Retries[0]["attempt"] != 2 {
				t.Errorf("max %v: the oldest record kept is %v, want the second retry's", c.max, f.Retries[0])
			}
		}
	})

	t.Run("does-not-retry-non-retryable-status", func(t *testing.T) {
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(404, nil, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewRetryFeature(), map[string]any{"retries": 3, "minDelay": 0}))
		h.op(fhOpSpec{op: "load"})
		if len(rec.calls) != 1 {
			t.Errorf("expected 1 call, got %d", len(rec.calls))
		}
	})

	t.Run("retries-transport-error-then-returns-it", func(t *testing.T) {
		clock := &fhClock{}
		n := 0
		server := func(ctx *sdk.Context, _ string, _ map[string]any) (any, error) {
			n++
			return nil, ctx.MakeError("boom", "boom")
		}
		h := fhMake(server, fhF(feat.NewRetryFeature(),
			map[string]any{"retries": 2, "minDelay": 1, "jitter": false, "sleep": clock.sleep}))
		res := h.op(fhOpSpec{op: "load"})
		if res.ok {
			t.Error("expected failure")
		}
		if n != 3 {
			t.Errorf("expected 3 attempts, got %d", n)
		}
	})

	t.Run("a-refusal-of-the-sdks-own-is-not-repeated-a-failure-is", func(t *testing.T) {
		once, thrice := [3]int64{1, 0, 0}, [3]int64{3, 2, 3}
		for _, c := range []struct {
			code string
			want [3]int64
		}{
			{"fetch_getonly_block", once}, {"fetch_tls", once}, {"hmac_secret", once}, {"request_aborted", once},
			{"timeout", thrice}, {"netsim_conn", thrice}, {"", thrice},
		} {
			clock := &fhClock{}
			calls := int64(0)
			server := func(ctx *sdk.Context, _ string, _ map[string]any) (any, error) {
				calls++
				if "" == c.code {
					return nil, errors.New("no answer")
				}
				return nil, ctx.MakeError(c.code, "no answer")
			}
			rf := feat.NewRetryFeature()
			h := fhMake(server, fhF(rf,
				map[string]any{"retries": 2, "minDelay": 1, "jitter": false, "sleep": clock.sleep}))
			if res := h.op(fhOpSpec{op: "load"}); res.ok {
				t.Errorf("%q: expected failure", c.code)
			}
			if got := [3]int64{calls, int64(len(rf.Retries)), clock.t}; c.want != got {
				t.Errorf("%q: calls, records and ms waited are %v, want %v", c.code, got, c.want)
			}
		}
	})

	t.Run("a-fingerprint-that-is-none-is-refused-once", func(t *testing.T) {
		clock := &fhClock{}
		client, err := sdk.NewProjectNameSDK(atPath(map[string]any{
			"base": "https://127.0.0.1:1", "auth": map[string]any{"active": false},
			"tls":     map[string]any{"fingerprint": "none"},
			"feature": map[string]any{"retry": map[string]any{"active": true, "sleep": clock.sleep}}}))
		if nil != err {
			t.Fatal(err)
		}
		res, err := client.Direct(map[string]any{"path": "/w"})
		refused, _ := res["err"].(*sdk.ProjectNameError)
		if nil != err || nil == refused || "fetch_tls" != refused.Code || 0 != clock.t {
			t.Errorf("err %v, answered %v after %d ms", err, res["err"], clock.t)
		}
	})

	t.Run("retries-nil-transport-result", func(t *testing.T) {
		n := 0
		server := func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			n++
			if n < 2 {
				return nil, nil
			}
			return fhResponse(200, map[string]any{"ok": true}, nil), nil
		}
		h := fhMake(server, fhF(feat.NewRetryFeature(), map[string]any{"retries": 3, "minDelay": 0}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected success, got %v", res.err)
		}
		if n != 2 {
			t.Errorf("expected 2 attempts, got %d", n)
		}
	})

	t.Run("the-record-masks-a-secret-its-error-quotes", func(t *testing.T) {
		const secret = "sk-retry-secret-0123456789"
		server := func(_ *sdk.Context, url string, _ map[string]any) (any, error) {
			return nil, fmt.Errorf("no answer from %s?key=%s", url, secret)
		}
		rf := feat.NewRetryFeature()
		h := fhMake(server, fhF(rf, map[string]any{"retries": 1, "minDelay": 0}))
		h.utility.CleanAdd(h.rootctx, secret)
		h.op(fhOpSpec{op: "load"})
		if 1 != len(rf.Retries) || !strings.HasSuffix(fmt.Sprint(rf.Retries[0]["error"]), "?key=[redacted]") {
			t.Errorf("expected the secret masked in the record, got %v", rf.Retries)
		}
	})

	t.Run("honours-server-retry-after", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		clock := &fhClock{}
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"rateLimitTimes": 1, "retryAfter": 2}),
			fhF(feat.NewRetryFeature(), map[string]any{
				"retries": 2, "minDelay": 10, "maxDelay": 60000,
				"jitter": false, "sleep": clock.sleep,
			}),
		)
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Fatalf("expected success: %v", res.err)
		}
		if clock.t != 2000 {
			t.Errorf("expected 2000ms Retry-After wait, got %d", clock.t)
		}
	})

	t.Run("inactive-does-not-wrap", func(t *testing.T) {
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(503, nil, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewRetryFeature(), map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load"})
		if len(rec.calls) != 1 {
			t.Errorf("expected 1 call, got %d", len(rec.calls))
		}
	})

	t.Run("an-answer-retry-tries-again-after-is-let-go-once", func(t *testing.T) {
		clock := &fhClock{}
		bodies := []*fhLetGo{}
		server := func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			status := 200
			if len(bodies) < 2 {
				status = 503
			}
			bodies = append(bodies, &fhLetGo{})
			return fhHeld(status, bodies[len(bodies)-1]), nil
		}
		h := fhMake(server, fhF(feat.NewRetryFeature(),
			map[string]any{"retries": 3, "minDelay": 1, "jitter": false, "sleep": clock.sleep}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Fatalf("expected success after retries: %v", res.err)
		}
		released := []int{}
		for _, body := range bodies {
			released = append(released, body.count())
		}
		if !reflect.DeepEqual([]int{1, 1, 0}, released) {
			t.Errorf("the answers were let go %v time(s)", released)
		}
	})

	t.Run("an-answer-a-spent-stream-is-not-sent-again-for-is-let-go-once", func(t *testing.T) {
		body := &fhLetGo{}
		server := func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			return fhHeld(503, body), nil
		}
		h := fhMake(server, fhF(feat.NewRetryFeature(), map[string]any{"retries": 3, "minDelay": 0}))
		_, err := h.utility.Fetcher(h.rootctx, "http://api.test/widget",
			map[string]any{"method": "PUT", "body": bytes.NewReader([]byte{1})})
		if fhErrCode(err) != "binary_source_spent" {
			t.Fatalf("expected binary_source_spent, got %v", err)
		}
		if released := body.count(); 1 != released {
			t.Errorf("the answer was let go %d time(s)", released)
		}
	})
}

// --- timeout ----------------------------------------------------------------

func TestFeatureTimeout(t *testing.T) {
	fhSkipWithout(t, "timeout")

	t.Run("slow-request-times-out", func(t *testing.T) {
		server := func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			time.Sleep(60 * time.Millisecond)
			return fhResponse(200, map[string]any{"ok": true}, nil), nil
		}
		f := feat.NewTimeoutFeature()
		h := fhMake(server, fhF(f, map[string]any{"ms": 10}))
		res := h.op(fhOpSpec{op: "load"})
		if fhErrCode(res.err) != "timeout" {
			t.Errorf("expected timeout error, got %v", res.err)
		}
		if f.Count != 1 {
			t.Errorf("expected 1 timeout, got %d", f.Count)
		}
	})

	// The deadline runs from the request's start, not from the wait: a
	// response that arrives after it is a timeout even when the caller only
	// looks once it is complete. The clock stands at the start until the
	// transport has run, then 300 ms later, so the response is instant in
	// real time and late by the clock.
	t.Run("late-response-times-out-however-late-the-caller-looks", func(t *testing.T) {
		now, server := fhWorkerClock(300, nil)
		f := feat.NewTimeoutFeature()
		h := fhMake(server, fhF(f, map[string]any{"ms": 20, "now": now}))
		res := h.op(fhOpSpec{op: "load"})
		if fhErrCode(res.err) != "timeout" {
			t.Errorf("expected timeout error, got %v", res.err)
		}
		if f.Count != 1 {
			t.Errorf("expected 1 timeout, got %d", f.Count)
		}
	})

	// A transport failure after the deadline is a timeout too, not the failure.
	t.Run("late-failure-times-out", func(t *testing.T) {
		now, server := fhWorkerClock(300, errors.New("socket closed"))
		f := feat.NewTimeoutFeature()
		h := fhMake(server, fhF(f, map[string]any{"ms": 20, "now": now}))
		res := h.op(fhOpSpec{op: "load"})
		if fhErrCode(res.err) != "timeout" {
			t.Errorf("expected timeout error, got %v", res.err)
		}
		if f.Count != 1 {
			t.Errorf("expected 1 timeout, got %d", f.Count)
		}
	})

	// A deadline already spent when the request is armed times out at once,
	// not after another full period: the clock stands at the start, then
	// past the deadline for every later read, and the transport never answers
	// until the verdict is in.
	t.Run("a-spent-deadline-times-out-at-once", func(t *testing.T) {
		var reads int64
		now := func() int64 {
			if 1 == atomic.AddInt64(&reads, 1) {
				return 0
			}
			return 2001
		}
		release := make(chan struct{})
		server := func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
			<-release
			return fhResponse(200, map[string]any{"ok": true}, nil), nil
		}
		f := feat.NewTimeoutFeature()
		h := fhMake(server, fhF(f, map[string]any{"ms": 2000, "now": now}))
		began := time.Now()
		res := h.op(fhOpSpec{op: "load"})
		took := time.Since(began)
		close(release)
		if fhErrCode(res.err) != "timeout" {
			t.Errorf("expected timeout error, got %v", res.err)
		}
		if time.Second < took {
			t.Errorf("expected the spent deadline to time out at once, took %v", took)
		}
	})

	t.Run("a-deadline-ends-the-retry-beneath-it", func(t *testing.T) {
		fhSkipWithout(t, "retry")
		var asked int64
		server := func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
			atomic.AddInt64(&asked, 1)
			select {
			case <-fetchdef["signal"].(context.Context).Done():
			case <-time.After(5 * time.Second):
			}
			return nil, errors.New("the request was ended")
		}
		h := fhMake(server, fhF(feat.NewRetryFeature(), map[string]any{"minDelay": 1}),
			fhF(feat.NewTimeoutFeature(), map[string]any{"ms": 30}))
		if res := h.op(fhOpSpec{op: "load"}); fhErrCode(res.err) != "timeout" {
			t.Errorf("expected timeout error, got %v", res.err)
		}
		time.Sleep(100 * time.Millisecond)
		if n := atomic.LoadInt64(&asked); 1 != n {
			t.Errorf("expected 1 request, got %d", n)
		}
	})

	t.Run("fast-request-passes", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewTimeoutFeature(), map[string]any{"ms": 1000}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected success: %v", res.err)
		}
	})

	t.Run("ms-zero-disables", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewTimeoutFeature(), map[string]any{"ms": 0}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected success: %v", res.err)
		}
	})

	t.Run("inactive-does-not-wrap", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewTimeoutFeature(), map[string]any{"active": false}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected success: %v", res.err)
		}
	})

	// The attempt the deadline gave up on is priced with no answer to read.
	t.Run("cost-an-answered-attempt-names-the-source", func(t *testing.T) {
		fhSkipWithout(t, "cost", "retry")
		release := make(chan struct{})
		defer close(release)
		var sent int32
		server := func(_ *sdk.Context, _ string, _ map[string]any) (any, error) {
			if 1 == atomic.AddInt32(&sent, 1) {
				<-release
			}
			return fhResponse(200, map[string]any{"ok": true}, map[string]any{"x-cost": "2"}), nil
		}
		f := feat.NewCostFeature()
		h := fhMake(server,
			fhF(f, map[string]any{"header": "x-cost", "perUnit": 1, "unit": 5}),
			fhF(feat.NewTimeoutFeature(), map[string]any{"ms": 250}),
			fhF(feat.NewRetryFeature(), map[string]any{"retries": 1, "minDelay": 0, "jitter": false}),
		)
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Fatalf("expected the second attempt to answer: %v", res.err)
		}
		got := fmt.Sprint(f.Last["source"], " ", f.Last["amount"], " ", f.Last["attempts"])
		if "header 7 2" != got {
			t.Errorf("expected header 7 2, got %s", got)
		}
	})

	// An answer no one waits for any more is let go, now or when it lands:
	// one late by the clock, one after the deadline, one after the caller's
	// cancel, each from a transport that does not heed the cancel.
	t.Run("an-answer-that-comes-too-late-is-let-go-once", func(t *testing.T) {
		shapes := map[string]int{}
		for _, shape := range []string{"late by the clock", "after the deadline", "after the cancel"} {
			body := &fhLetGo{}
			caller, cancel := context.WithCancel(context.Background())
			returned := make(chan struct{})
			now, clocked := fhWorkerClock(300, nil)
			opts := map[string]any{"ms": 2000}
			server := func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
				switch shape {
				case "late by the clock":
					res, err := clocked(ctx, url, fetchdef)
					res.(map[string]any)["body"] = body
					return res, err
				case "after the cancel":
					cancel()
				}
				<-returned
				return fhHeld(200, body), nil
			}
			switch shape {
			case "late by the clock":
				opts = map[string]any{"ms": 20, "now": now}
			case "after the deadline":
				opts = map[string]any{"ms": 10}
			}
			h := fhMake(server, fhF(feat.NewTimeoutFeature(), opts))
			res := h.op(fhOpSpec{op: "load", fetchdef: map[string]any{"signal": caller}})
			close(returned)
			cancel()
			if "after the cancel" == shape {
				if !errors.Is(res.err, context.Canceled) {
					t.Fatalf("%s: expected the cancel, got %v", shape, res.err)
				}
			} else if fhErrCode(res.err) != "timeout" {
				t.Fatalf("%s: expected timeout error, got %v", shape, res.err)
			}
			for i := 0; i < 200 && 0 == body.count(); i++ {
				time.Sleep(5 * time.Millisecond)
			}
			shapes[shape] = body.count()
		}
		want := map[string]int{"late by the clock": 1, "after the deadline": 1, "after the cancel": 1}
		if !reflect.DeepEqual(want, shapes) {
			t.Errorf("the answers were let go %v time(s)", shapes)
		}
	})
}

// --- timeout: a slow body -------------------------------------------------------

// fhKind is an answer, what its point declares, and the body the pipeline gives.
type fhKind struct {
	status      int
	ctype, text string
	response    map[string]any
	body        any
}

func fhKinds() map[string]fhKind {
	fill := strings.Repeat("x", 20)
	return map[string]fhKind{
		"a JSON body": {200, "application/json", `{"id":"` + fill + `"}`,
			map[string]any{"kind": "json"}, map[string]any{"id": fill}},
		"a declared text": {200, "text/csv", fill,
			map[string]any{"kind": "raw", "media": "text/csv"}, map[string]any{"$body": fill}},
		"an event stream": {200, "text/event-stream", fill,
			map[string]any{"kind": "json"}, map[string]any{"$body": fill}},
		"a file point's error": {500, "application/json", `{"why":"` + fill + `"}`,
			map[string]any{"kind": "raw", "media": "image/png", "binary": true}, map[string]any{"why": fill}},
	}
}

// slow answers with the text in parts, one at once and one every ms, until its
// request is cancelled.
func (k fhKind) slow(parts int, ms int) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", k.ctype)
		w.WriteHeader(k.status)
		size := (len(k.text) + parts - 1) / parts
		for at := 0; at < len(k.text); at += size {
			if 0 < at {
				select {
				case <-time.After(time.Duration(ms) * time.Millisecond):
				case <-r.Context().Done():
					return
				}
			}
			io.WriteString(w, k.text[at:min(at+size, len(k.text))])
			w.(http.Flusher).Flush()
		}
	}
}

// read runs one request of the client through the pipeline's own steps, under
// a deadline of ms, for a server at base or a transport of the caller's.
func (k fhKind) read(t *testing.T, ms int, base string, fetch any, signal context.Context,
	more map[string]any) *sdk.Result {
	t.Helper()
	opts := map[string]any{"base": base, "feature": map[string]any{
		"timeout": map[string]any{"active": true, "ms": ms}, "retry": map[string]any{"active": false}}}
	for name, val := range more {
		opts[name] = val
	}
	if nil != fetch {
		opts["system"] = map[string]any{"fetch": fetch}
	}
	client := newClient(atPath(opts))
	utility := client.GetUtility()
	ctx := plCtx(client, utility, nil)
	ctx.Ctrl.Signal = signal
	ctx.Op = sdk.NewOperation(map[string]any{"name": "load"})
	ctx.Point = map[string]any{"response": k.response, "transform": map[string]any{"res": "`body`"}}
	ctx.Spec = sdk.NewSpec(map[string]any{
		"base": base, "path": "thing", "method": "GET", "headers": map[string]any{}, "step": "s",
	})
	if _, err := utility.MakeRequest(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := utility.MakeResponse(ctx); err != nil {
		t.Fatal(err)
	}
	return ctx.Result
}

// The headers of an answer come at once and its body later: the deadline and
// the caller's cancel hold until the body has been read.
func TestFeatureTimeoutBody(t *testing.T) {
	fhSkipWithout(t, "timeout")
	_, utility := plClient(t, nil)
	kinds := fhKinds()
	text := kinds["a declared text"]
	// Without an operation that answers a text, the stream is the only one read.
	if nil == utility.Codec.Raw {
		delete(kinds, "a declared text")
		text = kinds["an event stream"]
	}
	code := func(result *sdk.Result) string {
		if nil == result.Err {
			return ""
		}
		return fhErrCode(result.Err)
	}
	answered := func(k fhKind, more map[string]any) func(string, map[string]any) (map[string]any, error) {
		return func(string, map[string]any) (map[string]any, error) {
			res := map[string]any{"status": k.status, "statusText": "OK",
				"headers": map[string]any{"content-type": k.ctype}}
			for name, val := range more {
				res[name] = val
			}
			return res, nil
		}
	}

	for name, k := range kinds {
		t.Run(name+"-that-comes-before-the-deadline-is-read-as-ever", func(t *testing.T) {
			server := httptest.NewServer(k.slow(5, 5))
			defer server.Close()
			result := k.read(t, 20000, server.URL, nil, nil, nil)
			if (400 <= k.status) != (nil != result.Err) || !reflect.DeepEqual(k.body, result.Body) {
				t.Errorf("got %#v (%v)", result.Body, result.Err)
			}
		})

		t.Run(name+"-that-stalls-or-trickles-fails-at-the-deadline", func(t *testing.T) {
			for _, at := range [][2]int{{2, 3000}, {20, 20}} {
				server := httptest.NewServer(k.slow(at[0], at[1]))
				began := time.Now()
				result := k.read(t, 100, server.URL, nil, nil, nil)
				if took := time.Since(began); "timeout" != code(result) || 2*time.Second < took {
					t.Errorf("a part every %dms: got %v after %v", at[1], result.Err, took)
				}
				server.Close()
			}
		})

		t.Run(name+"-under-way-ends-at-the-callers-cancel", func(t *testing.T) {
			server := httptest.NewServer(k.slow(2, 3000))
			defer server.Close()
			caller, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
			defer cancel()
			began := time.Now()
			result := k.read(t, 20000, server.URL, nil, caller, nil)
			if took := time.Since(began); "request_aborted" != code(result) || 2*time.Second < took {
				t.Errorf("got %v after %v", result.Err, took)
			}
		})
	}

	// The deadline's context ends when the feature returns, so a body still to
	// be read then would be cut short.
	t.Run("a-large-text-is-read-whole", func(t *testing.T) {
		large := fhKind{200, text.ctype, strings.Repeat("0123456789abcde\n", 1<<16), text.response, nil}
		server := httptest.NewServer(large.slow(1, 0))
		defer server.Close()
		for n := 0; n < 20; n++ {
			if result := large.read(t, 20000, server.URL, nil, nil, nil); nil != result.Err || large.text != result.Text {
				t.Fatalf("load %d: read %d byte(s) (%v)", n, len(fmt.Sprint(result.Text)), result.Err)
			}
		}
	})

	t.Run("a-transport-whose-answer-reads-its-body-late-is-held-to-the-deadline", func(t *testing.T) {
		late := func() any {
			time.Sleep(time.Second)
			return nil
		}
		k := kinds["a JSON body"]
		if result := k.read(t, 20, "http://h", answered(k, map[string]any{"json": late, "body": "late"}), nil, nil); "timeout" != code(result) {
			t.Errorf("got %v", result.Err)
		}
	})

	t.Run("a-transport-whose-answer-panics-reaches-the-caller", func(t *testing.T) {
		k := kinds["a JSON body"]
		defer func() {
			if met := recover(); "broken" != met {
				t.Errorf("met %v", met)
			}
		}()
		k.read(t, 20000, "http://h", answered(k, map[string]any{"body": "x", "json": func() any { panic("broken") }}), nil, nil)
	})

	t.Run("an-answer-is-let-go-once-whether-the-deadline-gives-it-up-or-it-is-read", func(t *testing.T) {
		for name, k := range kinds {
			if "a JSON body" == name {
				continue
			}
			for _, late := range []bool{true, false} {
				body, ms, want := &fhSource{text: k.text, after: io.EOF}, 20000, ""
				if late {
					body, ms, want = &fhSource{text: k.text[:5], shut: make(chan struct{})}, 20, "timeout"
				} else if 400 <= k.status {
					want = "request_status"
				}
				result := k.read(t, ms, "http://h", answered(k, map[string]any{"body": body, "stream": body}), nil, nil)
				for i := 0; i < 200 && 0 == body.count(); i++ {
					time.Sleep(time.Millisecond)
				}
				time.Sleep(10 * time.Millisecond)
				if want != code(result) || 1 != body.count() {
					t.Errorf("%s, late %v: got %v, let go %d time(s)", name, late, result.Err, body.count())
				}
			}
		}
	})

	t.Run("a-body-that-breaks-off-keeps-its-error", func(t *testing.T) {
		cut := errors.New("cut")
		result := text.read(t, 20000, "http://h", answered(text, map[string]any{"body": &fhSource{text: "x", after: cut}}), nil, nil)
		if "response_body_read" != code(result) || !errors.Is(result.Err, cut) {
			t.Errorf("expected the cut, got %v", result.Err)
		}
	})

	// A long text stops at the bound, and a file is not the pipeline's to read.
	t.Run("a-body-is-read-no-further-than-the-pipeline-reads-it", func(t *testing.T) {
		file := fhKind{200, "image/png", "", kinds["a file point's error"].response, nil}
		bound := map[string]any{"limit": map[string]any{"buffer": 64}}
		for name, c := range map[string]struct {
			k      fhKind
			length string
			most   int
			code   string
		}{
			"a long text":         {text, "", 65, "response_too_large"},
			"a text that says so": {text, "1000", 0, "response_too_large"},
			"a file":              {file, "", 0, ""},
		} {
			if "a file" == name && nil == utility.Codec.Raw {
				continue
			}
			body := &fhSource{text: strings.Repeat("x", 1000), after: io.EOF}
			headers := map[string]any{"content-type": c.k.ctype}
			if "" != c.length {
				headers["content-length"] = c.length
			}
			result := c.k.read(t, 20000, "http://h",
				answered(c.k, map[string]any{"headers": headers, "body": body}), nil, bound)
			if c.code != code(result) || c.most < body.sent || 1 != body.count() {
				t.Errorf("%s: got %v, read %d byte(s), let go %d time(s)", name, result.Err, body.sent, body.count())
			}
		}
	})

	t.Run("retry-tries-an-attempt-again-whose-body-stalls", func(t *testing.T) {
		fhSkipWithout(t, "retry")
		var sent int32
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			parts := 1
			if 1 == atomic.AddInt32(&sent, 1) {
				parts = 2
			}
			text.slow(parts, 3000)(w, r)
		}))
		defer server.Close()
		result := text.read(t, 100, server.URL, nil, nil, map[string]any{"feature": []any{
			map[string]any{"name": "timeout", "active": true, "ms": 100},
			map[string]any{"name": "retry", "active": true, "count": 1, "delay": map[string]any{"min": 0}},
		}})
		if nil != result.Err || text.text != result.Text || 2 != atomic.LoadInt32(&sent) {
			t.Errorf("got %#v after %d request(s) (%v)", result.Text, atomic.LoadInt32(&sent), result.Err)
		}
	})
}

// --- ratelimit ----------------------------------------------------------------

func TestFeatureRatelimit(t *testing.T) {
	fhSkipWithout(t, "ratelimit")

	t.Run("throttles-once-burst-spent", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewRatelimitFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"rate": 1, "burst": 2, "now": clock.now, "sleep": clock.sleep,
		}))
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "load"})
		if f.Throttled != 1 {
			t.Errorf("expected 1 throttle, got %d", f.Throttled)
		}
		if clock.t <= 0 {
			t.Error("expected the clock to advance while throttled")
		}
	})

	t.Run("burst-defaults-to-rate-and-refills", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewRatelimitFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"rate": 2, "now": clock.now, "sleep": clock.sleep,
		}))
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "load"})
		clock.advance(1000) // refill
		h.op(fhOpSpec{op: "load"})
		if f.Throttled != 0 {
			t.Errorf("expected no throttling after refill, got %d", f.Throttled)
		}
	})

	t.Run("inactive-does-not-wrap", func(t *testing.T) {
		f := feat.NewRatelimitFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected success: %v", res.err)
		}
		if f.Throttled != 0 {
			t.Errorf("expected no throttling, got %d", f.Throttled)
		}
	})
}

// --- cache --------------------------------------------------------------------

// fhCacheEntries and fhCacheTotal read what a cache holds, which no exported
// member shows.
func fhCacheEntries(f *feat.CacheFeature) []reflect.Value {
	out := []reflect.Value{}
	entries := reflect.ValueOf(f).Elem().FieldByName("store").MapRange()
	for entries.Next() {
		out = append(out, entries.Value().Elem())
	}
	return out
}

func fhCacheTotal(f *feat.CacheFeature) int64 {
	return reflect.ValueOf(f).Elem().FieldByName("size").Int()
}

func TestFeatureCache(t *testing.T) {
	fhSkipWithout(t, "cache")

	t.Run("serves-repeated-read-from-cache", func(t *testing.T) {
		rec := &fhRecorder{}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{"ttl": 10000}))
		a := h.op(fhOpSpec{op: "load", path: "/w/1"})
		b := h.op(fhOpSpec{op: "load", path: "/w/1"})
		if len(rec.calls) != 1 {
			t.Errorf("expected 1 network call, got %d", len(rec.calls))
		}
		if !reflect.DeepEqual(a.data, b.data) {
			t.Errorf("expected identical cached data: %v != %v", a.data, b.data)
		}
		if f.Hit != 1 {
			t.Errorf("expected 1 hit, got %d", f.Hit)
		}
	})

	t.Run("does-not-cache-non-get", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), nil))
		h.op(fhOpSpec{op: "create", path: "/w"})
		h.op(fhOpSpec{op: "create", path: "/w"})
		if len(rec.calls) != 2 {
			t.Errorf("expected 2 calls, got %d", len(rec.calls))
		}
	})

	t.Run("an-empty-methods-list-caches-nothing", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(),
			map[string]any{"methods": []any{}}))
		h.op(fhOpSpec{op: "load", path: "/w"})
		h.op(fhOpSpec{op: "load", path: "/w"})
		if len(rec.calls) != 2 {
			t.Errorf("expected 2 calls, got %d", len(rec.calls))
		}
	})

	t.Run("does-not-cache-non-2xx", func(t *testing.T) {
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(500, nil, nil), nil
		}}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, nil))
		h.op(fhOpSpec{op: "load", path: "/w"})
		h.op(fhOpSpec{op: "load", path: "/w"})
		if len(rec.calls) != 2 {
			t.Errorf("expected 2 calls, got %d", len(rec.calls))
		}
		if f.Bypass != 2 {
			t.Errorf("expected 2 bypasses, got %d", f.Bypass)
		}
	})

	t.Run("does-not-cache-an-answer-that-says-to-ask-again", func(t *testing.T) {
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			headers := map[string]any{"Retry-After": "1"}
			if 2 == n {
				headers = nil
			}
			return fhResponse(202, map[string]any{"n": n}, headers), nil
		}}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, nil))
		seen := []any{}
		for i := 0; i < 3; i++ {
			data, _ := h.op(fhOpSpec{op: "load", path: "/w"}).data.(map[string]any)
			seen = append(seen, data["n"])
		}
		if !reflect.DeepEqual([]any{1, 2, 2}, seen) {
			t.Errorf("answered %v", seen)
		}
		if 1 != f.Hit || 1 != f.Miss || 1 != f.Bypass {
			t.Errorf("%d hit(s), %d miss(es), %d bypass(es)", f.Hit, f.Miss, f.Bypass)
		}
	})

	t.Run("a-body-that-declares-another-type-than-json-passes-by-unread", func(t *testing.T) {
		sent := []map[string]any{}
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			res := fhResponse(200, nil, map[string]any{"content-type": "audio/wav"})
			res["body"] = "RIFF"
			sent = append(sent, res)
			return res, nil
		}}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, nil))
		handed := []any{}
		cached := h.utility.Fetcher
		h.utility.Fetcher = func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
			res, err := cached(ctx, url, fetchdef)
			handed = append(handed, res)
			return res, err
		}
		h.op(fhOpSpec{op: "load", path: "/w/1/audio"})
		h.op(fhOpSpec{op: "load", path: "/w/1/audio"})
		if len(rec.calls) != 2 {
			t.Fatalf("the body was stored: expected 2 calls, got %d", len(rec.calls))
		}
		for i := range sent {
			if reflect.ValueOf(handed[i]).Pointer() != reflect.ValueOf(sent[i]).Pointer() {
				t.Errorf("read %d: the cache handed on a copy it had read", i)
			}
		}
		if f.Bypass != 2 {
			t.Errorf("expected 2 bypasses, got %d", f.Bypass)
		}
	})

	t.Run("the-answer-of-a-point-that-hands-out-a-link-to-a-file-is-asked-for-each-time", func(t *testing.T) {
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			return fhTexted(fmt.Sprintf(`{"url":"https://files.example.test/e1?sig=%d"}`, n)), nil
		}}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, nil))
		load := func(point map[string]any) any {
			got := h.op(fhOpSpec{op: "load", path: "/episode/e1/audio-link", point: point}).data
			data, _ := got.(map[string]any)
			return data["url"]
		}
		linked := map[string]any{"links": []any{map[string]any{"url": "url", "slot": "audio", "dir": "read"}}}
		if first, again := load(linked), load(linked); "https://files.example.test/e1?sig=1" != first ||
			"https://files.example.test/e1?sig=2" != again {
			t.Errorf("a stored link was handed out: %v, then %v", first, again)
		}
		if 0 != len(fhCacheEntries(f)) || 2 != f.Bypass {
			t.Errorf("%d entries, %d bypasses", len(fhCacheEntries(f)), f.Bypass)
		}

		// Another point's answer is stored as before.
		if first, again := load(map[string]any{}), load(map[string]any{}); first != again || 3 != len(rec.calls) {
			t.Errorf("not stored: %v, then %v in %d calls", first, again, len(rec.calls))
		}
	})

	t.Run("an-answer-the-replay-stands-in-for-its-body-unread-is-let-go-once", func(t *testing.T) {
		shapes := map[string]func(*fhLetGo) map[string]any{
			"no reader": func(body *fhLetGo) map[string]any {
				res := fhHeld(200, body)
				delete(res, "json")
				return res
			},
			"a null body": func(body *fhLetGo) map[string]any {
				res := fhHeld(200, body)
				res["stream"], res["body"] = body, nil
				return res
			},
			"read by its json": func(body *fhLetGo) map[string]any { return fhHeld(200, body) },
			"another type than json": func(body *fhLetGo) map[string]any {
				res := fhHeld(200, body)
				delete(res, "json")
				res["headers"] = map[string]any{"content-type": "audio/wav"}
				return res
			},
		}
		got := map[string]int{}
		for shape, answer := range shapes {
			body := &fhLetGo{}
			rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
				return answer(body), nil
			}}
			h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), nil))
			h.op(fhOpSpec{op: "load", path: "/w/1"})
			got[shape] = body.count()
		}
		want := map[string]int{"no reader": 1, "a null body": 1, "read by its json": 0, "another type than json": 0}
		if !reflect.DeepEqual(want, got) {
			t.Fatalf("the answers were let go %v time(s), not %v", got, want)
		}
	})

	t.Run("refetches-after-ttl", func(t *testing.T) {
		clock := &fhClock{}
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(),
			map[string]any{"ttl": 1000, "now": clock.now}))
		h.op(fhOpSpec{op: "load", path: "/w"})
		clock.advance(1500)
		h.op(fhOpSpec{op: "load", path: "/w"})
		if len(rec.calls) != 2 {
			t.Errorf("expected 2 calls after ttl expiry, got %d", len(rec.calls))
		}
	})

	t.Run("evicts-oldest-past-max", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(),
			map[string]any{"ttl": 10000, "max": 1}))
		h.op(fhOpSpec{op: "load", path: "/a"})
		h.op(fhOpSpec{op: "load", path: "/b"}) // evicts /a
		h.op(fhOpSpec{op: "load", path: "/a"}) // miss again
		if len(rec.calls) != 3 {
			t.Errorf("expected 3 calls, got %d", len(rec.calls))
		}
	})

	t.Run("each-answer-has-a-body-of-its-own", func(t *testing.T) {
		text := `{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null,"empty":[],"bare":{}}`
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) { return fhTexted(text), nil }}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{"ttl": 10000}))
		load := func() (map[string]any, any) {
			res := h.op(fhOpSpec{op: "load", path: "/w/1"})
			return res.data.(map[string]any), res.ctx.Response.Body
		}
		want := fhTexted(text)["json"].(func() any)()
		miss, _ := load()
		hit, body := load()
		for _, seen := range []map[string]any{miss, hit} {
			if !reflect.DeepEqual(want, any(seen)) {
				t.Fatalf("expected %v, got %v", want, seen)
			}
			seen["list"].([]any)[1].(map[string]any)["deep"] = "changed"
			seen["id"] = "changed"
			if later, _ := load(); !reflect.DeepEqual(want, any(later)) {
				t.Errorf("a change to one answer reached a later one: %v", later)
			}
		}
		if len(rec.calls) != 1 || body != text {
			t.Errorf("expected 1 call and the text itself, got %d and %v", len(rec.calls), body)
		}
		for _, entry := range fhCacheEntries(f) {
			if snapshot := entry.FieldByName("snapshot").Elem(); !snapshot.FieldByName("data").IsNil() {
				t.Error("the entry holds a parsed body beside the text")
			}
			if size := entry.FieldByName("size").Int(); size != int64(len(text)) {
				t.Errorf("the entry counts %d, want the %d bytes of its text", size, len(text))
			}
		}
	})

	t.Run("a-byte-order-mark-stays-in-the-text-alone", func(t *testing.T) {
		text := "\uFEFF{\"id\":\"w1\"}"
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			res := fhTexted(`{"id":"w1"}`)
			res["body"] = text
			return res, nil
		}}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{"ttl": 10000}))
		for _, which := range []string{"the miss", "a hit"} {
			res := h.op(fhOpSpec{op: "load", path: "/w/1"})
			if !reflect.DeepEqual(any(map[string]any{"id": "w1"}), res.data) || res.ctx.Response.Body != text {
				t.Errorf("%s: got %v from %q", which, res.data, res.ctx.Response.Body)
			}
		}
		if len(rec.calls) != 1 {
			t.Errorf("expected 1 call, got %d", len(rec.calls))
		}
		for _, entry := range fhCacheEntries(f) {
			if size := entry.FieldByName("size").Int(); size != int64(len(text)) {
				t.Errorf("the entry counts %d, want the %d bytes of its text", size, len(text))
			}
		}
	})

	t.Run("values-come-back-as-the-transport-gave-them", func(t *testing.T) {
		made := func() map[string]any {
			return map[string]any{"id": "w1", "moons": 3, "list": []any{int64(1), map[string]any{"deep": true}}}
		}
		// Read from its text, each number would be a float64.
		for _, text := range []string{"not-used", `{"id":"w1","moons":3,"list":[1,{"deep":true}]}`} {
			seed := made()
			rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
				res := fhResponse(200, seed, nil)
				res["body"] = text
				return res, nil
			}}
			h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}))
			load := func() map[string]any {
				return h.op(fhOpSpec{op: "load", path: "/w/1"}).data.(map[string]any)
			}
			for i := 0; i < 2; i++ {
				seen := load()
				if !reflect.DeepEqual(made(), seen) {
					t.Fatalf("answer %d: expected %v, got %v", i, made(), seen)
				}
				seen["list"].([]any)[1].(map[string]any)["deep"] = "changed"
				seen["id"] = "changed"
				if !reflect.DeepEqual(made(), seed) {
					t.Fatalf("answer %d: a change reached the transport's own value: %v", i, seed)
				}
			}
			seed["id"] = "theirs"
			if later := load(); !reflect.DeepEqual(made(), later) || len(rec.calls) != 1 {
				t.Errorf("expected the entry unchanged after 1 call, got %v after %d", later, len(rec.calls))
			}
		}
	})

	t.Run("keeps-what-a-wrapper-beneath-it-changed", func(t *testing.T) {
		for name, change := range map[string]func(res map[string]any){
			"in place": func(res map[string]any) {
				res["json"].(func() any)().(map[string]any)["name"] = "ours"
			},
			"its own json": func(res map[string]any) {
				res["json"] = func() any { return map[string]any{"id": "w1", "name": "ours"} }
			},
			"in place, once read": func(res map[string]any) {
				read := res["json"].(func() any)
				res["json"] = func() any {
					data := read()
					data.(map[string]any)["name"] = "ours"
					return data
				}
			},
		} {
			rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
				res := fhTexted(`{"id":"w1","name":"theirs"}`)
				change(res)
				return res, nil
			}}
			h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}))
			for i := 0; i < 2; i++ {
				data := h.op(fhOpSpec{op: "load", path: "/w/1"}).data
				if !reflect.DeepEqual(any(map[string]any{"id": "w1", "name": "ours"}), data) {
					t.Errorf("%s: answer %d is %v", name, i, data)
				}
			}
			if len(rec.calls) != 1 {
				t.Errorf("%s: expected 1 call, got %d", name, len(rec.calls))
			}
		}
	})

	t.Run("a-miss-takes-the-value-the-transport-read-and-reads-no-text", func(t *testing.T) {
		for beneath, features := range map[string][]fhFeature{
			"nothing": nil, "timeout": {fhF(feat.NewTimeoutFeature(), map[string]any{"ms": 1000})},
		} {
			// No JSON, so that a reading of it shows.
			text, value := "unread", map[string]any{"id": "w1"}
			f := feat.NewCacheFeature()
			h := fhMake(func(*sdk.Context, string, map[string]any) (any, error) {
				res := fhResponse(200, nil, nil)
				utility.SetText(res, text, value)
				return res, nil
			}, append(features, fhF(f, map[string]any{"ttl": 10000}))...)
			data := h.op(fhOpSpec{op: "load", path: "/w/1"}).data
			if reflect.ValueOf(data).Pointer() != reflect.ValueOf(value).Pointer() {
				t.Errorf("over %s: the miss gave a copy, %v", beneath, data)
			}
			for _, entry := range fhCacheEntries(f) {
				if size := entry.FieldByName("size").Int(); size != int64(len(text)) {
					t.Errorf("over %s: the entry counts %d, want its text's %d", beneath, size, len(text))
				}
			}
		}
	})

	t.Run("hands-on-unread-what-it-will-not-store", func(t *testing.T) {
		long, brief := strings.Repeat("x", 99), fhTexted(`"x"`)
		brief["headers"] = map[string]any{"cache-control": "no-store"}
		for _, c := range []struct {
			name  string
			res   map[string]any
			reads int
		}{
			{"a text over the bound", fhTexted(`"` + long + `"`), 0},
			{"no lifetime", brief, 0},
			// How long values are shows only once they are read.
			{"values over the bound", fhResponse(200, long, nil), 1},
		} {
			reads, want := 0, c.res["json"].(func() any)()
			c.res["json"] = func() any { reads++; return want }
			f := feat.NewCacheFeature()
			h := fhMake(func(*sdk.Context, string, map[string]any) (any, error) { return c.res, nil },
				fhF(f, map[string]any{"ttl": 10000, "size": map[string]any{"max": 100}}))
			res, _ := h.utility.Fetcher(h.rootctx, "http://api.test/w/1", map[string]any{"method": "GET"})
			if reads != c.reads {
				t.Errorf("%s: read %d times, want %d", c.name, reads, c.reads)
			}
			if got := res.(map[string]any)["json"].(func() any)(); got != want {
				t.Errorf("%s: answered %v", c.name, got)
			}
			if f.Bypass != 1 || len(fhCacheEntries(f)) != 0 {
				t.Errorf("%s: %d bypassed and %d stored", c.name, f.Bypass, len(fhCacheEntries(f)))
			}
		}
	})

	t.Run("a-max-of-zero-or-below-stores-nothing", func(t *testing.T) {
		for _, max := range []int{0, -1} {
			f := feat.NewCacheFeature()
			rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
				return fhTexted(fmt.Sprintf("\"%d\"", n)), nil
			}}
			h := fhMake(rec.fetch, fhF(f, map[string]any{"max": max}))
			for _, want := range []string{"1", "2"} {
				if res := h.op(fhOpSpec{op: "load"}); res.data != want {
					t.Fatalf("max %d: read %v, want %s", max, res.data, want)
				}
			}
			if f.Hit != 0 || f.Miss != 0 || f.Bypass != 2 || fhCacheTotal(f) != 0 {
				t.Errorf("max %d: %d hits, %d misses, %d passed by, %d of text", max, f.Hit, f.Miss, f.Bypass, fhCacheTotal(f))
			}
		}
	})

	t.Run("bounds-the-text-of-the-store", func(t *testing.T) {
		sizes := map[string]int{"/a": 40, "/b": 40, "/c": 40, "/large": 90, "/over": 101}
		f := feat.NewCacheFeature()
		calls := 0
		h := fhMake(func(_ *sdk.Context, url string, _ map[string]any) (any, error) {
			calls++
			return fhTexted("\"" + strings.Repeat("x", sizes[strings.TrimPrefix(url, "http://api.test")]-2) + "\""), nil
		}, fhF(f, map[string]any{"ttl": 10000, "size": map[string]any{"max": 100}}))
		for i, c := range []struct {
			path  string
			calls int
			total int64
		}{
			{"/a", 1, 40}, {"/b", 2, 80},
			// The oldest goes, and the two newest stay.
			{"/c", 3, 80}, {"/b", 3, 80}, {"/c", 3, 80},
			// Longer than the bound by itself: handed on whole, and nothing goes.
			{"/over", 4, 80}, {"/b", 4, 80},
			{"/large", 5, 90}, {"/large", 5, 90}, {"/b", 6, 40},
		} {
			res := h.op(fhOpSpec{op: "load", path: c.path})
			if data, _ := res.data.(string); len(data) != sizes[c.path]-2 {
				t.Fatalf("read %d, %s: %d characters", i, c.path, len(data))
			}
			if calls != c.calls || fhCacheTotal(f) != c.total {
				t.Fatalf("read %d, %s: %d calls and a total of %d, want %d and %d",
					i, c.path, calls, fhCacheTotal(f), c.calls, c.total)
			}
		}
		if f.Bypass != 1 {
			t.Errorf("expected 1 bypass, got %d", f.Bypass)
		}
	})

	t.Run("an-entry-gives-its-text-back", func(t *testing.T) {
		clock := &fhClock{}
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			if n == 9 {
				return fhResponse(500, nil, nil), nil
			}
			return fhTexted("\"" + strconv.Itoa(n) + "\""), nil
		}}
		f := feat.NewCacheFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{"ttl": 10000, "max": 2, "now": clock.now}))
		for i, c := range []struct {
			op, path string
			wait     int
			total    int64
		}{
			{"load", "/a", 0, 3},
			{"load", "/a", 20000, 3}, // replaces the expired one
			{"load", "/b", 0, 6},
			{"load", "/c", 0, 6}, // evicts /a
			{"update", "/b", 0, 3},
			{"update", "/c", 0, 0},
			{"load", "/d", 0, 3},
			{"load", "/e", 20000, 6},
			{"load", "/d", 0, 3}, // expired, and the read then failed
		} {
			clock.advance(c.wait)
			h.op(fhOpSpec{op: c.op, path: c.path})
			if total := fhCacheTotal(f); total != c.total {
				t.Fatalf("step %d, %s %s: a total of %d, want %d", i, c.op, c.path, total, c.total)
			}
		}
	})

	t.Run("keys-on-request-headers", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}))
		h.op(fhOpSpec{op: "load", path: "/w/1", headers: map[string]any{"x-tenant": "tenant-a"}})
		h.op(fhOpSpec{op: "load", path: "/w/1", headers: map[string]any{"X-Tenant": "tenant-b"}})
		if len(rec.calls) != 2 {
			t.Errorf("a second tenant was served the first tenant's entry: %d calls", len(rec.calls))
		}
		h.op(fhOpSpec{op: "load", path: "/w/1", headers: map[string]any{"x-tenant": "tenant-b"}})
		if len(rec.calls) != 2 {
			t.Errorf("the same headers did not share an entry: %d calls", len(rec.calls))
		}
		for _, list := range [][]any{{"a b"}, {"a", "b"}, {"a", "b"}} {
			h.op(fhOpSpec{op: "load", path: "/w/1", headers: map[string]any{"x-tenant": list}})
		}
		if len(rec.calls) != 4 {
			t.Errorf("expected an entry for each list, got %d calls", len(rec.calls))
		}
	})

	t.Run("a-header-written-anew-for-each-call-stays-out-of-the-key", func(t *testing.T) {
		// A feature, the names it gives its headers, and a header of the caller's.
		for _, c := range []struct {
			f       sdk.Feature
			headers map[string]any
			own     string
		}{
			{feat.NewClienttrackFeature(), map[string]any{}, "X-Client-Id"},
			{feat.NewClienttrackFeature(), map[string]any{"request": "X-Call"}, "X-Request-Id"},
			{feat.NewTelemetryFeature(), map[string]any{}, "X-Mine"},
			{feat.NewTelemetryFeature(), map[string]any{"trace": "X-A", "span": "X-B", "parent": "X-C"}, "traceparent"},
		} {
			rec := &fhRecorder{}
			h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}),
				fhF(c.f, map[string]any{"headers": c.headers}))
			sent := []int{}
			for _, mine := range []map[string]any{{}, {}, {c.own: "a"}, {c.own: "b"}, {c.own: "b"}} {
				h.op(fhOpSpec{op: "load", path: "/w/1", headers: mine})
				sent = append(sent, len(rec.calls))
			}
			if want := []int{1, 1, 2, 3, 3}; !reflect.DeepEqual(sent, want) {
				t.Errorf("%s beside %s: %v requests, want %v", c.f.GetName(), c.own, sent, want)
			}
		}
	})

	t.Run("idempotency-keys-keep-two-equal-writes-apart", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"methods": []any{"GET", "POST"}}),
			fhF(feat.NewIdempotencyFeature(), nil))
		h.op(fhOpSpec{op: "create", path: "/w"})
		h.op(fhOpSpec{op: "create", path: "/w"})
		if len(rec.calls) != 2 {
			t.Errorf("the second write was served from the cache: %d calls", len(rec.calls))
		}
	})

	t.Run("a-write-drops-its-collection", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}))
		paths := []string{"/w/1", "/w", "/w/1/part", "/other/1", "/w/2"}
		for _, p := range paths {
			h.op(fhOpSpec{op: "load", path: p})
		}
		h.op(fhOpSpec{op: "update", method: "PUT", path: "/w/1"})
		for _, p := range paths {
			h.op(fhOpSpec{op: "load", path: p})
		}
		if len(rec.calls) != 9 {
			t.Errorf("expected the collection refetched and /other cached: %d calls", len(rec.calls))
		}
	})

	t.Run("cache-control-prevents-storing", func(t *testing.T) {
		for _, control := range []string{"no-store", "private", "No-Cache", "max-age=60, private"} {
			rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
				return fhResponse(200, map[string]any{"ok": true}, map[string]any{"Cache-Control": control}), nil
			}}
			h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}))
			h.op(fhOpSpec{op: "load", path: "/w"})
			h.op(fhOpSpec{op: "load", path: "/w"})
			if len(rec.calls) != 2 {
				t.Errorf("%s was stored: %d calls", control, len(rec.calls))
			}
		}
	})

	t.Run("max-age-caps-the-ttl", func(t *testing.T) {
		clock := &fhClock{}
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(200, map[string]any{"ok": true}, map[string]any{"cache-control": "max-age=1"}), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(),
			map[string]any{"ttl": 10000, "now": clock.now}))
		h.op(fhOpSpec{op: "load", path: "/w"})
		clock.advance(500)
		h.op(fhOpSpec{op: "load", path: "/w"})
		clock.advance(600)
		h.op(fhOpSpec{op: "load", path: "/w"})
		if len(rec.calls) != 2 {
			t.Errorf("expected max-age=1 to expire the entry before the ttl: %d calls", len(rec.calls))
		}
	})

	t.Run("inactive-does-not-wrap", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewCacheFeature(), map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load", path: "/x"})
		h.op(fhOpSpec{op: "load", path: "/x"})
		if len(rec.calls) != 2 {
			t.Errorf("expected 2 calls, got %d", len(rec.calls))
		}
	})
}

// --- idempotency ----------------------------------------------------------------

func TestFeatureIdempotency(t *testing.T) {
	fhSkipWithout(t, "idempotency")

	t.Run("adds-key-to-mutating-ops", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(), nil))
		h.op(fhOpSpec{op: "create", path: "/w"})
		if rec.headers(0)["Idempotency-Key"] == nil {
			t.Error("expected Idempotency-Key header on create")
		}
	})

	t.Run("adds-key-by-http-method", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(), nil))
		h.op(fhOpSpec{op: "act", method: "PUT", path: "/w"})
		if rec.headers(0)["Idempotency-Key"] == nil {
			t.Error("expected Idempotency-Key header on PUT")
		}
	})

	t.Run("leaves-reads-untouched", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(), nil))
		h.op(fhOpSpec{op: "load", path: "/w/1"})
		if rec.headers(0)["Idempotency-Key"] != nil {
			t.Error("expected no Idempotency-Key header on load")
		}
	})

	t.Run("an-empty-methods-or-ops-list-names-none", func(t *testing.T) {
		for _, c := range []struct {
			options map[string]any
			keyed   bool
		}{
			{map[string]any{"methods": []any{}, "ops": []any{}}, false},
			{map[string]any{"methods": []any{}}, true},
			{map[string]any{"ops": []any{}}, true},
		} {
			rec := &fhRecorder{}
			h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(), c.options))
			h.op(fhOpSpec{op: "create", path: "/w"})
			if keyed := rec.headers(0)["Idempotency-Key"] != nil; keyed != c.keyed {
				t.Errorf("%v: expected keyed %v, got %v", c.options, c.keyed, keyed)
			}
		}
	})

	t.Run("preserves-caller-key-custom-header", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(),
			map[string]any{"header": "X-Idem"}))
		h.op(fhOpSpec{op: "create", path: "/w", headers: map[string]any{"X-Idem": "caller-1"}})
		if rec.headers(0)["X-Idem"] != "caller-1" {
			t.Errorf("expected caller key preserved, got %v", rec.headers(0)["X-Idem"])
		}
	})

	t.Run("injected-keygen", func(t *testing.T) {
		rec := &fhRecorder{}
		f := feat.NewIdempotencyFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{
			"keygen": (func() string)(func() string { return "K1" }),
		}))
		h.op(fhOpSpec{op: "create", path: "/w"})
		if rec.headers(0)["Idempotency-Key"] != "K1" {
			t.Errorf("expected injected key, got %v", rec.headers(0)["Idempotency-Key"])
		}
		if f.Last != "K1" || f.Issued != 1 {
			t.Errorf("expected tracking issued=1 last=K1, got %d %q", f.Issued, f.Last)
		}
	})

	t.Run("keys-and-client-ids-do-not-follow-a-seed", func(t *testing.T) {
		fhSkipWithout(t, "clienttrack")
		seen := map[string]bool{}
		for i := 0; i < 2; i++ {
			rand.Seed(42)
			rec := &fhRecorder{}
			h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(), nil),
				fhF(feat.NewClienttrackFeature(), nil))
			h.op(fhOpSpec{op: "create", path: "/w"})
			for name, form := range map[string]string{
				"Idempotency-Key": "^[0-9a-f]{24}$",
				"X-Client-Id":     "^s-[0-9a-f]{18}$",
				"X-Request-Id":    "^r-[0-9a-f]{18}$",
			} {
				id, _ := rec.headers(0)[name].(string)
				if !regexp.MustCompile(form).MatchString(id) || seen[id] {
					t.Errorf("%s: malformed or sent before: %q", name, id)
				}
				seen[id] = true
			}
		}
	})

	t.Run("inactive-is-noop", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewIdempotencyFeature(), map[string]any{"active": false}))
		h.op(fhOpSpec{op: "create", path: "/w"})
		if rec.headers(0)["Idempotency-Key"] != nil {
			t.Error("inactive idempotency must not add a key")
		}
	})
}

// --- rbac -----------------------------------------------------------------------

func TestFeatureRbac(t *testing.T) {
	fhSkipWithout(t, "rbac")

	t.Run("denies-before-any-call", func(t *testing.T) {
		rec := &fhRecorder{}
		f := feat.NewRbacFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{
			"rules":       map[string]any{"widget.remove": "admin"},
			"permissions": []any{},
		}))
		res := h.op(fhOpSpec{op: "remove", path: "/w/1"})
		if fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected rbac_denied, got %v", res.err)
		}
		if len(rec.calls) != 0 {
			t.Errorf("expected no network calls, got %d", len(rec.calls))
		}
		if f.Denied != 1 {
			t.Errorf("expected 1 denial, got %d", f.Denied)
		}
	})

	t.Run("allows-held-permission", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"rules":       map[string]any{"widget.remove": "admin"},
			"permissions": []any{"admin"},
		}))
		if res := h.op(fhOpSpec{op: "remove", path: "/w/1"}); !res.ok {
			t.Errorf("expected allow: %v", res.err)
		}
	})

	t.Run("op-rule-and-wildcard-grant", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"rules":       map[string]any{"load": "read"},
			"permissions": []any{"*"},
		}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected wildcard grant: %v", res.err)
		}
	})

	t.Run("default-allow-and-deny-true", func(t *testing.T) {
		allow := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"permissions": []any{},
		}))
		if res := allow.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("expected default allow: %v", res.err)
		}
		deny := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"deny":        true,
			"permissions": []any{},
		}))
		if res := deny.op(fhOpSpec{op: "load"}); fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected default deny, got %v", res.err)
		}
	})

	t.Run("inactive-is-noop", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"active": false,
			"deny":   true,
		}))
		if res := h.op(fhOpSpec{op: "load"}); !res.ok {
			t.Errorf("inactive rbac must not deny: %v", res.err)
		}
	})
}

// --- metrics --------------------------------------------------------------------

func TestFeatureMetrics(t *testing.T) {
	fhSkipWithout(t, "metrics")

	t.Run("counts-ok-and-err-per-op", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		f := feat.NewMetricsFeature()
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"failTimes": 1, "failStatus": 500}),
			fhF(f, nil),
		)
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "list"})
		if f.Total.Count != 3 || f.Total.Ok != 2 || f.Total.Err != 1 {
			t.Errorf("expected total 3/2/1, got %d/%d/%d",
				f.Total.Count, f.Total.Ok, f.Total.Err)
		}
		if f.Ops["widget.load"] == nil || f.Ops["widget.load"].Count != 2 {
			t.Errorf("expected widget.load count 2, got %+v", f.Ops["widget.load"])
		}
	})

	t.Run("sink-gets-counters-once-per-op", func(t *testing.T) {
		var seen []map[string]any
		f := feat.NewMetricsFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"sink": (func(map[string]any))(func(m map[string]any) { seen = append(seen, m) }),
		}))
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "list"})
		if len(seen) != 2 {
			t.Fatalf("expected 2 sink calls, got %d", len(seen))
		}
		total, _ := seen[1]["total"].(map[string]any)
		if fmt.Sprint(total["count"]) != "2" {
			t.Errorf("expected count 2 at the second call, got %v", total["count"])
		}
	})

	t.Run("injected-clock", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewMetricsFeature()
		h := fhMake(nil, fhF(f, map[string]any{"now": clock.now}))
		h.op(fhOpSpec{op: "load"})
		if f.Total.Count != 1 {
			t.Errorf("expected 1 recorded op, got %d", f.Total.Count)
		}
		if f.Total.TotalMs != 0 {
			t.Errorf("expected 0ms with frozen clock, got %d", f.Total.TotalMs)
		}
	})

	t.Run("inactive-records-nothing", func(t *testing.T) {
		f := feat.NewMetricsFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load"})
		if f.Total.Count != 0 {
			t.Errorf("expected no records, got %d", f.Total.Count)
		}
	})
}

// --- sensitive names ------------------------------------------------------------

// clean masks a value by the name of its field, and an operation or an actor is
// no field: a name holding a sensitive word reaches the sink in full.
func TestFeatureSensitiveNames(t *testing.T) {
	t.Run("metrics-the-sink-gets-the-counters-of-each-such-operation", func(t *testing.T) {
		fhSkipWithout(t, "metrics")
		var seen []map[string]any
		f := feat.NewMetricsFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"sink": (func(map[string]any))(func(m map[string]any) { seen = append(seen, m) }),
		}))
		h.op(fhOpSpec{entity: "api_key_scope", op: "list"})
		h.op(fhOpSpec{entity: "token", op: "load"})
		if len(seen) != 2 {
			t.Fatalf("expected 2 sink calls, got %d", len(seen))
		}
		ops, _ := seen[1]["ops"].(map[string]any)
		for _, name := range []string{"api_key_scope.list", "token.load"} {
			bucket, _ := ops[name].(map[string]any)
			if fmt.Sprint(bucket["count"]) != "1" {
				t.Errorf("expected %s count 1, got %v", name, seen[1])
			}
		}
	})

	t.Run("cost-the-sink-gets-each-such-actor-and-operation", func(t *testing.T) {
		fhSkipWithout(t, "cost")
		var sunk []map[string]any
		f := feat.NewCostFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"unit": 1,
			"sink": (func(map[string]any))(func(r map[string]any) { sunk = append(sunk, r) }),
		}))
		h.op(fhOpSpec{entity: "api_key_scope", op: "list", ctrl: map[string]any{"actor": "token-bot"}})
		if len(sunk) != 1 || sunk[0]["entity"] != "api_key_scope" || sunk[0]["actor"] != "token-bot" {
			t.Fatalf("expected the record of api_key_scope by token-bot, got %v", sunk)
		}
		if b := f.Ops["api_key_scope.list"]; b == nil || b.Calls != 1 || b.Amount != 1 {
			t.Errorf("expected api_key_scope.list 1/1, got %+v", b)
		}
		if b := f.Actors["token-bot"]; b == nil || b.Calls != 1 || b.Amount != 1 {
			t.Errorf("expected token-bot 1/1, got %+v", b)
		}
	})
}

// --- telemetry ------------------------------------------------------------------

func TestFeatureTelemetry(t *testing.T) {
	fhSkipWithout(t, "telemetry")

	t.Run("opens-spans-and-propagates-headers", func(t *testing.T) {
		rec := &fhRecorder{}
		var exported []map[string]any
		f := feat.NewTelemetryFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{
			"exporter": (func(map[string]any))(func(s map[string]any) {
				exported = append(exported, s)
			}),
		}))
		res := h.op(fhOpSpec{op: "load"})
		if !res.ok {
			t.Fatalf("expected success: %v", res.err)
		}
		if len(f.Spans) != 1 || len(exported) != 1 {
			t.Fatalf("expected 1 span + 1 export, got %d/%d", len(f.Spans), len(exported))
		}
		sent := rec.headers(0)
		if sent["X-Trace-Id"] != f.Spans[0]["traceId"] {
			t.Errorf("expected propagated trace id, got %v", sent["X-Trace-Id"])
		}
		traceparent, _ := sent["traceparent"].(string)
		if !regexp.MustCompile(`^00-.+-.+-01$`).MatchString(traceparent) {
			t.Errorf("expected W3C traceparent, got %q", traceparent)
		}
	})

	t.Run("records-failed-span", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		f := feat.NewTelemetryFeature()
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"failTimes": 1, "failStatus": 500}),
			fhF(f, nil),
		)
		h.op(fhOpSpec{op: "load"})
		if len(f.Spans) != 1 || f.Spans[0]["ok"] != false {
			t.Errorf("expected 1 failed span, got %+v", f.Spans)
		}
	})

	t.Run("injected-idgen-and-clock", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewTelemetryFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"idgen": (func(string) string)(func(kind string) string { return kind + "-X" }),
			"now":   clock.now,
		}))
		h.op(fhOpSpec{op: "load"})
		if f.Spans[0]["traceId"] != "trace-X" {
			t.Errorf("expected injected trace id, got %v", f.Spans[0]["traceId"])
		}
		if f.Spans[0]["durationMs"] != int64(0) {
			t.Errorf("expected 0ms span with frozen clock, got %v", f.Spans[0]["durationMs"])
		}
	})

	t.Run("default-ids-are-w3c", func(t *testing.T) {
		f := feat.NewTelemetryFeature()
		h := fhMake(nil, fhF(f, nil))
		h.op(fhOpSpec{op: "load"})
		trace, _ := f.Spans[0]["traceId"].(string)
		span, _ := f.Spans[0]["spanId"].(string)
		if !regexp.MustCompile(`^[0-9a-f]{32}$`).MatchString(trace) || strings.Trim(trace, "0") == "" {
			t.Errorf("trace id is not W3C: %q", trace)
		}
		if !regexp.MustCompile(`^[0-9a-f]{16}$`).MatchString(span) || strings.Trim(span, "0") == "" {
			t.Errorf("span id is not W3C: %q", span)
		}
	})

	t.Run("keeps-the-last-max-spans", func(t *testing.T) {
		for _, c := range fhMaxCases {
			exported := 0
			f := feat.NewTelemetryFeature()
			h := fhMake(nil, fhF(f, map[string]any{"max": c.max,
				"exporter": (func(map[string]any))(func(map[string]any) { exported++ })}))
			for i := 1; i <= c.records; i++ {
				h.op(fhOpSpec{op: "load", entity: "w" + strconv.Itoa(i)})
			}
			if exported != c.records || len(f.Spans) != c.kept || f.ActiveSpans != 0 {
				t.Fatalf("max %v: %d exported, %d spans kept, %d active, want %d, %d and 0",
					c.max, exported, len(f.Spans), f.ActiveSpans, c.records, c.kept)
			}
			if c.kept > 0 && f.Spans[0]["name"] != "w2.load" {
				t.Errorf("max %v: the oldest span kept is %v, want w2.load", c.max, f.Spans[0]["name"])
			}
		}
	})

	t.Run("inactive-records-nothing", func(t *testing.T) {
		f := feat.NewTelemetryFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load"})
		if len(f.Spans) != 0 {
			t.Errorf("expected no spans, got %d", len(f.Spans))
		}
	})
}

// --- debug ----------------------------------------------------------------------

func TestFeatureDebug(t *testing.T) {
	fhSkipWithout(t, "debug")

	t.Run("redacts-and-honours-onentry-max", func(t *testing.T) {
		var seen []map[string]any
		f := feat.NewDebugFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"max": 1,
			"onEntry": (func(map[string]any))(func(e map[string]any) {
				seen = append(seen, e)
			}),
		}))
		h.op(fhOpSpec{op: "load", headers: map[string]any{"authorization": "Bearer secret"}})
		h.op(fhOpSpec{op: "list"})
		if len(f.Entries) != 1 {
			t.Errorf("expected ring buffer capped at 1, got %d", len(f.Entries))
		}
		if len(seen) != 2 {
			t.Errorf("expected onEntry for both ops, got %d", len(seen))
		}
		headers, _ := seen[0]["headers"].(map[string]any)
		if headers["authorization"] != "[redacted]" {
			t.Errorf("expected redacted authorization, got %v", headers["authorization"])
		}
	})

	t.Run("a-max-of-zero-or-below-keeps-nothing", func(t *testing.T) {
		for _, max := range []int{0, -1} {
			seen := 0
			f := feat.NewDebugFeature()
			h := fhMake(nil, fhF(f, map[string]any{
				"max":     max,
				"onEntry": (func(map[string]any))(func(map[string]any) { seen++ }),
			}))
			h.op(fhOpSpec{op: "load"})
			h.op(fhOpSpec{op: "list"})
			if len(f.Entries) != 0 || seen != 2 {
				t.Errorf("max %d: %d entries kept and %d handed on, want 0 and 2", max, len(f.Entries), seen)
			}
		}
	})

	t.Run("captures-failures", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		f := feat.NewDebugFeature()
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"failTimes": 1, "failStatus": 500}),
			fhF(f, nil),
		)
		h.op(fhOpSpec{op: "load"})
		if len(f.Entries) != 1 || f.Entries[0]["ok"] != false {
			t.Errorf("expected 1 failed entry, got %+v", f.Entries)
		}
	})

	t.Run("injected-clock-and-custom-redact", func(t *testing.T) {
		clock := &fhClock{}
		f := feat.NewDebugFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"now":    clock.now,
			"redact": []any{"x-secret"},
		}))
		h.op(fhOpSpec{op: "load", headers: map[string]any{"x-secret": "hide", "x-ok": "show"}})
		headers, _ := f.Entries[0]["headers"].(map[string]any)
		if headers["x-secret"] != "[redacted]" {
			t.Errorf("expected x-secret redacted, got %v", headers["x-secret"])
		}
		if headers["x-ok"] != "show" {
			t.Errorf("expected x-ok kept, got %v", headers["x-ok"])
		}
	})

	t.Run("inactive-records-nothing", func(t *testing.T) {
		f := feat.NewDebugFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load"})
		if len(f.Entries) != 0 {
			t.Errorf("expected no entries, got %d", len(f.Entries))
		}
	})

	t.Run("trace-off-by-default-and-on-records-context-spec-fetchdef", func(t *testing.T) {
		off := feat.NewDebugFeature()
		fhMake(nil, fhF(off, nil)).op(fhOpSpec{op: "load"})
		if _, has := off.Entries[0]["trace"]; has {
			t.Errorf("expected no trace by default, got %v", off.Entries[0]["trace"])
		}

		f := feat.NewDebugFeature()
		h := fhMake(nil, fhF(f, map[string]any{"trace": true}))
		h.op(fhOpSpec{op: "create", reqdata: map[string]any{"name": "w1"},
			query: map[string]any{"q": "x"}, body: map[string]any{"name": "w1"},
			headers: map[string]any{"authorization": "Bearer secret", "x-plain": "kept"}})
		trace, _ := f.Entries[0]["trace"].(map[string]any)
		summary, _ := trace["context"].(map[string]any)
		spec, _ := trace["spec"].(map[string]any)
		fetchdef, _ := trace["fetchdef"].(map[string]any)
		if summary["op"] != "create" || !reflect.DeepEqual(summary["reqdata"], []any{"name"}) {
			t.Errorf("expected the context summary, got %v", summary)
		}
		query, _ := spec["query"].(map[string]any)
		specHeaders, _ := spec["headers"].(map[string]any)
		if spec["method"] != "POST" || query["q"] != "x" || specHeaders["authorization"] != "[redacted]" {
			t.Errorf("expected the spec, got %v", spec)
		}
		fdHeaders, _ := fetchdef["headers"].(map[string]any)
		url, _ := fetchdef["url"].(string)
		if fetchdef["method"] != "POST" || !strings.Contains(url, "q=x") || fdHeaders["x-plain"] != "kept" {
			t.Errorf("expected the fetch definition, got %v", fetchdef)
		}
	})

	t.Run("trace-keeps-the-body-size-never-a-sensitive-field", func(t *testing.T) {
		const field = "CANARY-PW-j4k8m2n6p0"
		var seen []map[string]any
		rec := &fhRecorder{}
		f := feat.NewDebugFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{
			"trace": true,
			"onEntry": (func(map[string]any))(func(e map[string]any) {
				seen = append(seen, e)
			}),
		}))
		data := map[string]any{"name": "w1", "password": field}
		h.op(fhOpSpec{op: "create", reqdata: data, body: data})
		sent, _ := rec.fetchdef(0)["body"].(string)
		if !strings.Contains(sent, field) {
			t.Fatalf("the transport was not handed the field: %v", rec.fetchdef(0)["body"])
		}
		for _, out := range []any{f.Entries, seen} {
			raw, err := json.Marshal(out)
			if err != nil || strings.Contains(string(raw), field) {
				t.Errorf("the field left the trace (%v): %s", err, raw)
			}
		}
		trace, _ := f.Entries[0]["trace"].(map[string]any)
		fetchdef, _ := trace["fetchdef"].(map[string]any)
		if fmt.Sprint(fetchdef["bodySize"]) != strconv.Itoa(len(sent)) {
			t.Errorf("expected bodySize %d, got %v", len(sent), fetchdef["bodySize"])
		}
		if _, has := fetchdef["body"]; has {
			t.Errorf("expected no body in the fetch definition, got %v", fetchdef)
		}
	})
}

// --- audit ----------------------------------------------------------------------

func TestFeatureAudit(t *testing.T) {
	fhSkipWithout(t, "audit")

	t.Run("a-max-of-zero-or-below-keeps-nothing", func(t *testing.T) {
		for _, max := range []int{0, -1} {
			sunk := 0
			f := feat.NewAuditFeature()
			h := fhMake(nil, fhF(f, map[string]any{
				"max":  max,
				"sink": (func(map[string]any))(func(map[string]any) { sunk++ }),
			}))
			h.op(fhOpSpec{op: "load"})
			h.op(fhOpSpec{op: "list"})
			if len(f.Records) != 0 || sunk != 2 {
				t.Errorf("max %d: %d records kept and %d handed on, want 0 and 2", max, len(f.Records), sunk)
			}
		}
	})

	t.Run("one-record-per-op-sink-actor", func(t *testing.T) {
		fhSkipWithout(t, "netsim")
		var sunk []map[string]any
		f := feat.NewAuditFeature()
		h := fhMake(nil,
			fhF(feat.NewNetsimFeature(), map[string]any{"failTimes": 1, "failStatus": 500}),
			fhF(f, map[string]any{
				"actor": "svc",
				"max":   5,
				"sink": (func(map[string]any))(func(r map[string]any) {
					sunk = append(sunk, r)
				}),
			}),
		)
		h.op(fhOpSpec{op: "remove", path: "/w/1"})
		h.op(fhOpSpec{op: "load", ctrl: map[string]any{"actor": "per-call"}})
		if len(f.Records) != 2 {
			t.Fatalf("expected 2 records, got %d", len(f.Records))
		}
		if f.Records[0]["outcome"] != "error" {
			t.Errorf("expected error outcome, got %v", f.Records[0]["outcome"])
		}
		if f.Records[0]["actor"] != "svc" {
			t.Errorf("expected svc actor, got %v", f.Records[0]["actor"])
		}
		if f.Records[1]["actor"] != "per-call" {
			t.Errorf("expected per-call actor, got %v", f.Records[1]["actor"])
		}
		if len(sunk) != 2 {
			t.Errorf("expected 2 sunk records, got %d", len(sunk))
		}
	})

	t.Run("default-actor-anonymous", func(t *testing.T) {
		f := feat.NewAuditFeature()
		h := fhMake(nil, fhF(f, nil))
		h.op(fhOpSpec{op: "load"})
		if f.Records[0]["actor"] != "anonymous" {
			t.Errorf("expected anonymous actor, got %v", f.Records[0]["actor"])
		}
	})

	t.Run("injected-clock", func(t *testing.T) {
		f := feat.NewAuditFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"now": (func() int64)(func() int64 { return 42 }),
		}))
		h.op(fhOpSpec{op: "load"})
		if f.Records[0]["ts"] != int64(42) {
			t.Errorf("expected ts 42, got %v", f.Records[0]["ts"])
		}
	})

	t.Run("inactive-records-nothing", func(t *testing.T) {
		f := feat.NewAuditFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load"})
		if len(f.Records) != 0 {
			t.Errorf("expected no records, got %d", len(f.Records))
		}
	})
}

// --- action keys ----------------------------------------------------------------
// A custom action is `$action` in the request argument, and its keys name it:
// `<entity>.<op>:<action>`, most specific first.

func TestFeatureActionKeys(t *testing.T) {
	audio := func() map[string]any { return map[string]any{"$action": "audio", "id": "e1"} }
	record := func() map[string]any { return map[string]any{"id": "e1"} }
	rules := func() map[string]any {
		return map[string]any{"episode.load": "read", "episode.load:audio": "audio"}
	}

	t.Run("rbac-the-record-is-granted-and-the-action-refused", func(t *testing.T) {
		fhSkipWithout(t, "rbac")
		rec := &fhRecorder{}
		f := feat.NewRbacFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{
			"rules": rules(), "permissions": []any{"read"}}))
		if res := h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: record()}); !res.ok {
			t.Errorf("expected the record granted: %v", res.err)
		}
		res := h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected rbac_denied, got %v", res.err)
		}
		if res.err == nil || !strings.Contains(res.err.Error(), `operation "load:audio"`) {
			t.Errorf("expected the message to name load:audio, got %v", res.err)
		}
		if len(rec.calls) != 1 {
			t.Errorf("expected 1 transport call, got %d", len(rec.calls))
		}
		if f.Last["action"] != "audio" {
			t.Errorf("expected last action audio, got %v", f.Last)
		}
	})

	t.Run("rbac-the-action-is-granted-and-the-record-refused", func(t *testing.T) {
		fhSkipWithout(t, "rbac")
		h := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"rules": rules(), "permissions": []any{"audio"}}))
		if res := h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: record()}); fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected rbac_denied, got %v", res.err)
		}
		if res := h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()}); !res.ok {
			t.Errorf("expected the action granted: %v", res.err)
		}
	})

	t.Run("rbac-with-no-action-rule-an-action-falls-back-to-its-operation", func(t *testing.T) {
		fhSkipWithout(t, "rbac")
		h := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"rules": map[string]any{"episode.load": "read"}, "permissions": []any{}}))
		if res := h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()}); fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected rbac_denied, got %v", res.err)
		}
	})

	t.Run("rbac-a-data-operation-reads-its-action-from-reqdata", func(t *testing.T) {
		fhSkipWithout(t, "rbac")
		h := fhMake(nil, fhF(feat.NewRbacFeature(), map[string]any{
			"rules": map[string]any{"episode.create:upload": "write"}, "permissions": []any{}}))
		upload := map[string]any{"$action": "upload"}
		if res := h.op(fhOpSpec{entity: "episode", op: "create", reqdata: upload}); fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected rbac_denied, got %v", res.err)
		}
		if res := h.op(fhOpSpec{entity: "episode", op: "create", reqmatch: upload}); !res.ok {
			t.Errorf("expected reqmatch ignored on a data operation: %v", res.err)
		}
	})

	t.Run("metrics-an-action-is-counted-apart-from-its-operation", func(t *testing.T) {
		fhSkipWithout(t, "metrics")
		f := feat.NewMetricsFeature()
		h := fhMake(nil, fhF(f, nil))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: record()})
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if f.Total.Count != 3 {
			t.Errorf("expected total 3, got %d", f.Total.Count)
		}
		if b := f.Ops["episode.load"]; b == nil || b.Count != 1 {
			t.Errorf("expected episode.load count 1, got %+v", b)
		}
		if b := f.Ops["episode.load:audio"]; b == nil || b.Count != 2 {
			t.Errorf("expected episode.load:audio count 2, got %+v", b)
		}
	})

	t.Run("audit-a-record-names-its-action-and-a-plain-one-has-none", func(t *testing.T) {
		fhSkipWithout(t, "audit")
		f := feat.NewAuditFeature()
		h := fhMake(nil, fhF(f, nil))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: record()})
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if len(f.Records) != 2 {
			t.Fatalf("expected 2 records, got %d", len(f.Records))
		}
		if _, has := f.Records[0]["action"]; has {
			t.Errorf("expected no action on a plain record, got %v", f.Records[0])
		}
		if f.Records[0]["op"] != "load" || f.Records[1]["op"] != "load" {
			t.Errorf("expected op load, got %v / %v", f.Records[0]["op"], f.Records[1]["op"])
		}
		if f.Records[1]["action"] != "audio" {
			t.Errorf("expected action audio, got %v", f.Records[1])
		}
	})

	t.Run("cost-an-action-is-priced-and-attributed-apart-from-its-operation", func(t *testing.T) {
		fhSkipWithout(t, "cost")
		var sunk []map[string]any
		f := feat.NewCostFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"rates": map[string]any{"episode.load": 1, "episode.load:audio": 5},
			"sink": (func(map[string]any))(func(r map[string]any) {
				sunk = append(sunk, r)
			}),
		}))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: record()})
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if f.Total.Amount != 6 {
			t.Errorf("expected total 6, got %v", f.Total.Amount)
		}
		if b := f.Ops["episode.load"]; b == nil || b.Calls != 1 || b.Amount != 1 {
			t.Errorf("expected episode.load 1/1, got %+v", b)
		}
		if b := f.Ops["episode.load:audio"]; b == nil || b.Calls != 1 || b.Amount != 5 {
			t.Errorf("expected episode.load:audio 1/5, got %+v", b)
		}
		if len(sunk) != 2 {
			t.Fatalf("expected 2 sunk records, got %d", len(sunk))
		}
		if _, has := sunk[0]["action"]; has {
			t.Errorf("expected no action on a plain record, got %v", sunk[0])
		}
		if sunk[1]["action"] != "audio" {
			t.Errorf("expected sunk action audio, got %v", sunk[1])
		}
		if f.Last["action"] != "audio" {
			t.Errorf("expected last action audio, got %v", f.Last)
		}
	})

	t.Run("cost-an-action-with-no-rate-of-its-own-takes-its-operation-rate", func(t *testing.T) {
		fhSkipWithout(t, "cost")
		f := feat.NewCostFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"rates": map[string]any{"episode.load": 2, "*": 9}}))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if b := f.Ops["episode.load:audio"]; b == nil || b.Calls != 1 || b.Amount != 2 {
			t.Errorf("expected episode.load:audio 1/2, got %+v", b)
		}
	})

	// An action holding a registered secret is matched raw and read cleaned.
	const secret = "sk-action-secret-0123456789"
	secretCall := func(h *fhHarness) fhOpResult {
		h.utility.CleanAdd(h.rootctx, secret)
		return h.op(fhOpSpec{entity: "episode", op: "load",
			reqmatch: map[string]any{"$action": secret, "id": "e1"}})
	}

	// A sensitive key named `action` masks a plain action where it is read.
	actionKey := map[string]any{"clean": map[string]any{"keys": []any{"action"}}}

	t.Run("rbac-an-action-under-a-sensitive-key-is-masked-in-the-record", func(t *testing.T) {
		fhSkipWithout(t, "rbac")
		f := feat.NewRbacFeature()
		h := fhMakeWith(actionKey, nil, fhF(f, map[string]any{
			"rules": map[string]any{"episode.load:audio": "held"}, "permissions": []any{}}))
		if res := h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()}); fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected the raw action rule to refuse, got %v", res.err)
		}
		if f.Last["action"] != "[redacted]" {
			t.Errorf("expected the masked action, got %v", f.Last)
		}
	})

	t.Run("metrics-an-action-under-a-sensitive-key-is-masked-in-the-bucket-name", func(t *testing.T) {
		fhSkipWithout(t, "metrics")
		f := feat.NewMetricsFeature()
		h := fhMakeWith(actionKey, nil, fhF(f, nil))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if b := f.Ops["episode.load:[redacted]"]; b == nil || b.Count != 1 || 1 != len(f.Ops) {
			t.Errorf("expected only episode.load:[redacted], got %v", f.Ops)
		}
	})

	t.Run("cost-an-action-under-a-sensitive-key-is-masked-in-the-bucket-name", func(t *testing.T) {
		fhSkipWithout(t, "cost")
		f := feat.NewCostFeature()
		h := fhMakeWith(actionKey, nil, fhF(f, map[string]any{
			"rates": map[string]any{"episode.load:audio": 5, "*": 1}}))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if b := f.Ops["episode.load:[redacted]"]; b == nil || b.Calls != 1 || b.Amount != 5 || 1 != len(f.Ops) {
			t.Errorf("expected only episode.load:[redacted] 1/5, got %v", f.Ops)
		}
	})

	// The sequence number is cleaned with the record it numbers.
	seqKey := map[string]any{"clean": map[string]any{"keys": []any{"seq"}}}

	t.Run("audit-a-sequence-number-under-a-sensitive-key-is-masked-in-the-record", func(t *testing.T) {
		fhSkipWithout(t, "audit")
		f := feat.NewAuditFeature()
		h := fhMakeWith(seqKey, nil, fhF(f, nil))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if 1 != len(f.Records) || f.Records[0]["seq"] != "[redacted]" {
			t.Errorf("expected one record with a masked seq, got %v", f.Records)
		}
	})

	t.Run("cost-a-sequence-number-under-a-sensitive-key-is-masked-in-the-record", func(t *testing.T) {
		fhSkipWithout(t, "cost")
		f := feat.NewCostFeature()
		h := fhMakeWith(seqKey, nil, fhF(f, map[string]any{"rates": map[string]any{"*": 1}}))
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio()})
		if nil == f.Last || f.Last["seq"] != "[redacted]" {
			t.Errorf("expected the last record with a masked seq, got %v", f.Last)
		}
	})

	t.Run("rbac-a-secret-action-is-cleaned-in-the-record", func(t *testing.T) {
		fhSkipWithout(t, "rbac")
		f := feat.NewRbacFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"rules": map[string]any{"episode.load:" + secret: "held"}, "permissions": []any{}}))
		if res := secretCall(h); fhErrCode(res.err) != "rbac_denied" {
			t.Errorf("expected the raw action rule to refuse, got %v", res.err)
		}
		action, _ := f.Last["action"].(string)
		if "" == action || strings.Contains(action, secret) {
			t.Errorf("expected a masked action, got %v", f.Last)
		}
	})

	t.Run("metrics-a-secret-action-is-cleaned-in-the-bucket-name", func(t *testing.T) {
		fhSkipWithout(t, "metrics")
		f := feat.NewMetricsFeature()
		h := fhMake(nil, fhF(f, nil))
		secretCall(h)
		if 1 != len(f.Ops) {
			t.Errorf("expected one bucket, got %v", f.Ops)
		}
		for key := range f.Ops {
			if strings.Contains(key, secret) || !strings.HasPrefix(key, "episode.load:") {
				t.Errorf("expected a cleaned bucket name, got %q", key)
			}
		}
	})

	t.Run("cost-a-secret-action-is-cleaned-in-the-bucket-name", func(t *testing.T) {
		fhSkipWithout(t, "cost")
		f := feat.NewCostFeature()
		h := fhMake(nil, fhF(f, map[string]any{
			"rates": map[string]any{"episode.load:" + secret: 7, "*": 1}}))
		secretCall(h)
		if f.Total.Amount != 7 {
			t.Errorf("expected the raw action rate 7, got %v", f.Total.Amount)
		}
		if 1 != len(f.Ops) {
			t.Errorf("expected one bucket, got %v", f.Ops)
		}
		for key := range f.Ops {
			if strings.Contains(key, secret) || !strings.HasPrefix(key, "episode.load:") {
				t.Errorf("expected a cleaned bucket name, got %q", key)
			}
		}
	})
}

// --- one call, one id -----------------------------------------------------------

func TestFeatureOneCallOneId(t *testing.T) {
	fhSkipWithout(t, "telemetry", "debug", "audit")

	t.Run("telemetry-debug-and-audit-carry-one-calls-context-id", func(t *testing.T) {
		ft := feat.NewTelemetryFeature()
		fd := feat.NewDebugFeature()
		fa := feat.NewAuditFeature()
		h := fhMake(nil, fhF(ft, nil), fhF(fd, nil), fhF(fa, nil))
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "list"})
		ids := func(recs []map[string]any) []any {
			out := []any{}
			for _, rec := range recs {
				out = append(out, rec["correlationId"])
			}
			return out
		}
		calls := ids(fa.Records)
		if len(calls) != 2 {
			t.Fatalf("expected 2 audit records, got %d", len(calls))
		}
		for _, id := range calls {
			if s, ok := id.(string); !ok || s == "" {
				t.Fatalf("expected non-empty string ids, got %v", calls)
			}
		}
		if calls[0] == calls[1] {
			t.Errorf("expected one id per call, got %v", calls)
		}
		if spans := ids(ft.Spans); !reflect.DeepEqual(spans, calls) {
			t.Errorf("expected span ids %v, got %v", calls, spans)
		}
		if entries := ids(fd.Entries); !reflect.DeepEqual(entries, calls) {
			t.Errorf("expected debug entry ids %v, got %v", calls, entries)
		}
	})
}

// --- clienttrack ----------------------------------------------------------------

func TestFeatureClienttrack(t *testing.T) {
	fhSkipWithout(t, "clienttrack")

	t.Run("stable-client-id-unique-request-ids-ua", func(t *testing.T) {
		rec := &fhRecorder{}
		f := feat.NewClienttrackFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{
			"clientName": "Acme", "clientVersion": "2.0.0",
		}))
		h.op(fhOpSpec{op: "load"})
		h.op(fhOpSpec{op: "load"})
		h0 := rec.headers(0)
		h1 := rec.headers(1)
		if h0["User-Agent"] != "Acme/2.0.0" {
			t.Errorf("expected Acme/2.0.0 UA, got %v", h0["User-Agent"])
		}
		if h0["X-Client-Id"] != h1["X-Client-Id"] {
			t.Errorf("expected stable client id: %v != %v", h0["X-Client-Id"], h1["X-Client-Id"])
		}
		if h0["X-Request-Id"] == h1["X-Request-Id"] {
			t.Errorf("expected fresh request ids, both %v", h0["X-Request-Id"])
		}
		if f.Requests != 2 {
			t.Errorf("expected 2 tracked requests, got %d", f.Requests)
		}
	})

	t.Run("does-not-clobber-caller-ua", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewClienttrackFeature(), nil))
		h.op(fhOpSpec{op: "load", headers: map[string]any{"User-Agent": "mine"}})
		if rec.headers(0)["User-Agent"] != "mine" {
			t.Errorf("expected caller UA preserved, got %v", rec.headers(0)["User-Agent"])
		}
	})

	t.Run("injected-idgen-fixed-session", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewClienttrackFeature(), map[string]any{
			"sessionId": "S1",
			"idgen":     (func(string) string)(func(kind string) string { return kind + "-1" }),
		}))
		h.op(fhOpSpec{op: "load"})
		if rec.headers(0)["X-Client-Id"] != "S1" {
			t.Errorf("expected fixed session, got %v", rec.headers(0)["X-Client-Id"])
		}
		if rec.headers(0)["X-Request-Id"] != "request-1" {
			t.Errorf("expected injected request id, got %v", rec.headers(0)["X-Request-Id"])
		}
	})

	t.Run("inactive-stamps-nothing", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewClienttrackFeature(), map[string]any{"active": false}))
		h.op(fhOpSpec{op: "load"})
		if rec.headers(0)["X-Client-Id"] != nil {
			t.Error("inactive clienttrack must not stamp headers")
		}
	})
}

// --- paging ---------------------------------------------------------------------

// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. One with "answers" gets them in
// turn, and its record is that of the last one.
const fhPagingCases = `[
  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": ""}},
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a more flag that wins over a cursor",
    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
  {"name": "a total", "page": {"total": "body.meta.count"},
    "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
  {"name": "a route that takes a cursor", "query": ["cursor"],
    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
  {"name": "a blank cursor",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a blank header",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    "urls": ["/w", "/w?page=2"],
    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
  {"name": "a cursor of 0", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a next page of 0",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "0"}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a next page of false",
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "more pages by their number", "query": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
      {"res": {"has_more": false}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "more pages by their number in the body", "fields": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "more pages and nothing to ask with",
    "answers": [{"res": {"has_more": true}}],
    "urls": ["/w"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    "answers": [{"res": {"next": "/w?page=1"}}],
    "urls": ["/w?limit=5&page=1"],
    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
  {"name": "the page number just asked for", "query": ["page"],
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
  {"name": "a cursor that comes back",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
  {"name": "a scroll until a page is empty", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
      {"res": [2], "headers": {"x-cursor": "s1"}},
      {"res": [], "headers": {"x-cursor": "s1"}}],
    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "an empty page with a new cursor", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": "c2"}},
      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
  {"name": "a cursor beside an empty next cursor",
    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link to another origin",
    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    "urls": ["/w"],
    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
      "hasMore": false, "unreachable": true}},
  {"name": "a URL for the next page",
    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a path for the next page",
    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number where a next is a link", "options": {"next": "url"},
    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a next that is a page number", "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link inside a next",
    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
      {"res": {"next": {"page": 4}}}],
    "urls": ["/w", "/w?after=2", "/w?after=3"],
    "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a next that is a flag", "query": ["page"],
    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    "answers": [{"res": {"meta": {"after": true}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    "body": {"about": "x"},
    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
      {"res": {"next_cursor": {}}}],
    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
  {"name": "a page count", "query": ["page"],
    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size of 0", "query": ["page"],
    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next link whose URL holds a comma", "query": ["page"],
    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next page given as an object", "query": ["page"],
    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a link that is not next", "query": ["page"],
    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside an empty header", "query": ["page"],
    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a next of null", "query": ["page"],
    "answers": [{"res": {"totalPages": 3, "next": null}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count on a route that takes no page",
    "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a cursor under the name the model records", "query": ["marker"],
    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
]`

// fhPagingPoint is a point as the generated config writes it.
func fhPagingPoint(c map[string]any) map[string]any {
	if names, ok := c["vars"].([]any); ok {
		vars := []any{}
		for _, name := range names {
			vars = append(vars, map[string]any{"name": name})
		}
		return map[string]any{"kind": "graphql", "method": "POST", "graphql": map[string]any{
			"vars": vars,
			"page": map[string]any{"connpath": "data.w", "cursor": "pageInfo.endCursor",
				"more": "pageInfo.hasNextPage"},
		}}
	}
	point := map[string]any{"kind": "http", "method": "GET", "args": map[string]any{}}
	transform := map[string]any{"res": "`body.items`"}
	point["transform"] = transform
	if page, ok := c["page"].(map[string]any); ok {
		parts := maps.Clone(page)
		for part, held := range page {
			if path, ok := held.(string); ok {
				parts[part] = "`" + path + "`"
			}
		}
		transform["page"] = parts
	}
	if names, ok := c["query"].([]any); ok {
		query := []any{}
		for _, name := range names {
			query = append(query, map[string]any{"name": name, "orig": name, "kind": "query"})
		}
		point["args"] = map[string]any{"query": query}
	}
	if fields, ok := c["fields"].([]any); ok {
		point["method"] = "POST"
		point["fields"] = fields
	}
	return point
}

func TestFeaturePaging(t *testing.T) {
	fhSkipWithout(t, "paging")

	numbered := fhPagingPoint(map[string]any{"query": []any{"page"}})

	var cases []map[string]any
	if err := json.Unmarshal([]byte(fhPagingCases), &cases); err != nil {
		t.Fatal(err)
	}
	for _, c := range cases {
		t.Run(c["name"].(string), func(t *testing.T) {
			answers, ok := c["answers"].([]any)
			if !ok {
				answers = []any{c}
			}
			rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
				answer := answers[min(n, len(answers))-1].(map[string]any)
				headers, _ := answer["headers"].(map[string]any)
				return fhResponse(200, answer["res"], headers), nil
			}}
			options, _ := c["options"].(map[string]any)
			h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), options))
			pg := map[string]any{}
			for n, url := range c["urls"].([]any) {
				point := fhPagingPoint(c)
				o := fhOpSpec{op: "list", method: point["method"].(string), path: "/w",
					point: point, ctrl: map[string]any{"paging": pg}}
				if body, ok := c["body"].(map[string]any); ok {
					o.body = maps.Clone(body)
				}
				h.op(o)
				if got := strings.TrimPrefix(rec.url(n), "http://api.test"); got != url {
					t.Errorf("request %d: got %s, want %s", n, got, url)
				}
				if bodies, ok := c["bodies"].([]any); ok {
					var sent any
					text, _ := rec.fetchdef(n)["body"].(string)
					if err := json.Unmarshal([]byte(text), &sent); err != nil || !reflect.DeepEqual(sent, bodies[n]) {
						t.Errorf("request %d: got body %s, want %v", n, text, bodies[n])
					}
				}
				if n < len(answers)-1 && pg["hasMore"] != true {
					t.Errorf("request %d: the walk ended", n)
				}
				if n == len(answers)-1 {
					for part, want := range c["paging"].(map[string]any) {
						if fmt.Sprint(pg[part]) != fmt.Sprint(want) {
							t.Errorf("%s: got %v, want %v", part, pg[part], want)
						}
					}
				}
			}
		})
	}

	t.Run("stamps-page-limit-and-reads-headers", func(t *testing.T) {
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(200, map[string]any{"items": []any{1, 2}}, map[string]any{
				"x-next-page":   "2",
				"x-total-count": "5",
				"link":          `</w?page=2>; rel="next"`,
			}), nil
		}}
		f := feat.NewPagingFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{"limit": 2}))
		res := h.op(fhOpSpec{op: "list", path: "/w", point: numbered})
		if !strings.Contains(rec.url(0), "page=1") {
			t.Errorf("expected page=1 stamped, got %s", rec.url(0))
		}
		if !strings.Contains(rec.url(0), "limit=2") {
			t.Errorf("expected limit=2 stamped, got %s", rec.url(0))
		}
		paging := res.result.Paging
		if paging["nextPage"] != 2 {
			t.Errorf("expected nextPage 2, got %v", paging["nextPage"])
		}
		if paging["totalCount"] != 5 {
			t.Errorf("expected totalCount 5, got %v", paging["totalCount"])
		}
		if paging["next"] != "/w?page=2" {
			t.Errorf("expected link next, got %v", paging["next"])
		}
	})

	t.Run("body-cursor-and-explicit-cursor", func(t *testing.T) {
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(200, map[string]any{"nextCursor": "abc", "hasMore": true}, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), nil))
		res := h.op(fhOpSpec{
			op:   "list",
			path: "/w",
			ctrl: map[string]any{"paging": map[string]any{"cursor": "xyz"}},
		})
		if !strings.Contains(rec.url(0), "cursor=xyz") {
			t.Errorf("expected cursor=xyz stamped, got %s", rec.url(0))
		}
		if res.result.Paging["cursor"] != "abc" {
			t.Errorf("expected body cursor, got %v", res.result.Paging["cursor"])
		}
		if res.result.Paging["hasMore"] != true {
			t.Errorf("expected hasMore, got %v", res.result.Paging["hasMore"])
		}
	})

	t.Run("snake-case-signals-and-ctrl-write-back", func(t *testing.T) {
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			if n == 1 {
				return fhResponse(200, map[string]any{"has_more": true, "next_cursor": "c2"}, nil), nil
			}
			return fhResponse(200, map[string]any{"has_more": false}, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), nil))
		pg := map[string]any{}
		ctrl := map[string]any{"paging": pg}
		res := h.op(fhOpSpec{op: "list", path: "/w", ctrl: ctrl})
		if res.result.Paging["hasMore"] != true {
			t.Errorf("expected has_more read, got %v", res.result.Paging["hasMore"])
		}
		if res.result.Paging["cursor"] != "c2" {
			t.Errorf("expected next_cursor read, got %v", res.result.Paging["cursor"])
		}
		if pg["cursor"] != "c2" || pg["hasMore"] != true {
			t.Errorf("expected record written back into ctrl, got %v", pg)
		}
		h.op(fhOpSpec{op: "list", path: "/w", ctrl: ctrl})
		if !strings.Contains(rec.url(1), "cursor=c2") {
			t.Errorf("expected written-back cursor sent, got %s", rec.url(1))
		}
		if pg["hasMore"] != false || pg["cursor"] != nil {
			t.Errorf("expected ctrl to carry the last record, got %v", pg)
		}
	})

	t.Run("continues-from-written-back-next-page", func(t *testing.T) {
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			body := map[string]any{}
			if n == 1 {
				body["next_page"] = 2
			}
			return fhResponse(200, body, map[string]any{"x-page": strconv.Itoa(n)}), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), nil))
		pg := map[string]any{}
		ctrl := map[string]any{"paging": pg}
		h.op(fhOpSpec{op: "list", path: "/w", ctrl: ctrl})
		if pg["page"] != 1 || pg["nextPage"] != 2 || pg["hasMore"] != true {
			t.Errorf("expected next_page read and written back, got %v", pg)
		}
		h.op(fhOpSpec{op: "list", path: "/w", ctrl: ctrl})
		if !strings.Contains(rec.url(1), "page=2") {
			t.Errorf("expected written-back next page sent, got %s", rec.url(1))
		}
		if pg["hasMore"] != false {
			t.Errorf("expected no more pages, got %v", pg)
		}
	})

	t.Run("an-empty-ops-list-pages-nothing", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(),
			map[string]any{"ops": []any{}}))
		h.op(fhOpSpec{op: "list", path: "/w", point: numbered})
		if strings.Contains(rec.url(0), "page=") {
			t.Errorf("expected no page, got %s", rec.url(0))
		}
	})

	t.Run("non-list-not-paged", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), nil))
		h.op(fhOpSpec{op: "load", path: "/w/1", point: numbered})
		if strings.Contains(rec.url(0), "page=") {
			t.Errorf("expected no page param, got %s", rec.url(0))
		}
	})

	t.Run("inactive-stamps-nothing", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), map[string]any{"active": false}))
		h.op(fhOpSpec{op: "list", path: "/w", point: numbered})
		if strings.Contains(rec.url(0), "page=") {
			t.Errorf("inactive paging must not stamp, got %s", rec.url(0))
		}
	})

	t.Run("a-link-to-a-server-the-operation-declares-is-followed-there", func(t *testing.T) {
		point := map[string]any{"servers": []any{map[string]any{"url": "https://files.api.test/v1"}}}
		link := `<https://files.api.test/v1/widget?after=b3>; rel="next"`
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			if 1 == n {
				return fhResponse(200, []any{1}, map[string]any{"link": link}), nil
			}
			return fhResponse(200, []any{2}, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), nil))
		pg := map[string]any{}
		ctrl := map[string]any{"paging": pg}
		h.op(fhOpSpec{op: "list", path: "/widget", ctrl: ctrl, point: point})
		if nil != pg["foreign"] || true != pg["hasMore"] {
			t.Fatalf("the declared server's link was not kept: %v", pg)
		}
		h.op(fhOpSpec{op: "list", path: "/widget", ctrl: ctrl, point: point})
		urls := []string{rec.url(0), rec.url(1)}
		if want := []string{"http://api.test/widget",
			"https://files.api.test/v1/widget?after=b3"}; !reflect.DeepEqual(want, urls) {
			t.Errorf("urls %v, want %v", urls, want)
		}
		if false != pg["hasMore"] {
			t.Errorf("hasMore %v", pg["hasMore"])
		}

		other := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(200, []any{1}, map[string]any{"link": link}), nil
		}}
		without := fhMake(other.fetch, fhF(feat.NewPagingFeature(), nil))
		alone := map[string]any{}
		without.op(fhOpSpec{op: "list", path: "/widget", ctrl: map[string]any{"paging": alone}})
		if "https://files.api.test/v1/widget?after=b3" != alone["foreign"] || false != alone["hasMore"] {
			t.Errorf("without the point: %v", alone)
		}
	})

	t.Run("a-path-in-a-link-from-a-declared-server-it-followed-stays-on-that-server", func(t *testing.T) {
		point := map[string]any{"servers": []any{map[string]any{"url": "https://files.api.test/v1"}}}
		links := []string{`<https://files.api.test/v1/widget?after=b3>; rel="next"`, `</v1/widget?after=c4>; rel="next"`}
		rec := &fhRecorder{reply: func(n int, _ map[string]any) (any, error) {
			if n <= len(links) {
				return fhResponse(200, []any{n}, map[string]any{"link": links[n-1]}), nil
			}
			return fhResponse(200, []any{n}, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewPagingFeature(), nil))
		pg := map[string]any{}
		ctrl := map[string]any{"paging": pg}
		h.op(fhOpSpec{op: "list", path: "/widget", ctrl: ctrl, point: point})
		h.op(fhOpSpec{op: "list", path: "/widget", ctrl: ctrl, point: point})
		if "https://files.api.test/v1/widget?after=c4" != pg["next"] {
			t.Errorf("next %v", pg["next"])
		}
		h.op(fhOpSpec{op: "list", path: "/widget", ctrl: ctrl, point: point})
		urls := []string{rec.url(0), rec.url(1), rec.url(2)}
		if want := []string{"http://api.test/widget", "https://files.api.test/v1/widget?after=b3",
			"https://files.api.test/v1/widget?after=c4"}; !reflect.DeepEqual(want, urls) {
			t.Errorf("urls %v, want %v", urls, want)
		}
		if false != pg["hasMore"] {
			t.Errorf("hasMore %v", pg["hasMore"])
		}
	})
}

// --- streaming ------------------------------------------------------------------

func TestFeatureStreaming(t *testing.T) {
	fhSkipWithout(t, "streaming")

	t.Run("streams-list-items", func(t *testing.T) {
		clock := &fhClock{}
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(200, []any{"a", "b", "c"}, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewStreamingFeature(),
			map[string]any{"chunkDelay": 5, "sleep": clock.sleep}))
		res := h.op(fhOpSpec{op: "list", path: "/w"})
		if !res.result.Streaming {
			t.Fatal("expected streaming result")
		}
		var seen []any
		for item := range res.result.Stream() {
			seen = append(seen, item)
		}
		if !reflect.DeepEqual(seen, []any{"a", "b", "c"}) {
			t.Errorf("expected streamed items, got %v", seen)
		}
		if clock.t != 15 {
			t.Errorf("expected 15ms paced delay, got %d", clock.t)
		}
	})

	t.Run("batches-with-chunksize", func(t *testing.T) {
		rec := &fhRecorder{reply: func(_ int, _ map[string]any) (any, error) {
			return fhResponse(200, []any{1, 2, 3, 4, 5}, nil), nil
		}}
		h := fhMake(rec.fetch, fhF(feat.NewStreamingFeature(), map[string]any{"chunkSize": 2}))
		res := h.op(fhOpSpec{op: "list", path: "/w"})
		var batches [][]any
		for b := range res.result.Stream() {
			batch, _ := b.([]any)
			batches = append(batches, batch)
		}
		want := [][]any{{1, 2}, {3, 4}, {5}}
		if !reflect.DeepEqual(batches, want) {
			t.Errorf("expected %v, got %v", want, batches)
		}
	})

	t.Run("an-empty-ops-list-streams-nothing", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewStreamingFeature(),
			map[string]any{"ops": []any{}}))
		res := h.op(fhOpSpec{op: "list", path: "/w"})
		if res.result.Streaming || res.result.Stream != nil {
			t.Error("expected no stream")
		}
	})

	t.Run("non-list-not-streamed", func(t *testing.T) {
		h := fhMake(nil, fhF(feat.NewStreamingFeature(), nil))
		res := h.op(fhOpSpec{op: "load"})
		if res.result.Streaming || res.result.Stream != nil {
			t.Error("expected no stream on a non-list op")
		}
	})

	t.Run("inactive-is-noop", func(t *testing.T) {
		f := feat.NewStreamingFeature()
		h := fhMake(nil, fhF(f, map[string]any{"active": false}))
		res := h.op(fhOpSpec{op: "list", path: "/w"})
		if res.result.Streaming {
			t.Error("inactive streaming must not attach")
		}
		if f.Opened != 0 {
			t.Errorf("expected no opened streams, got %d", f.Opened)
		}
	})
}

// --- proxy ----------------------------------------------------------------------

func TestFeatureProxy(t *testing.T) {
	fhSkipWithout(t, "proxy")

	t.Run("routes-through-proxy", func(t *testing.T) {
		rec := &fhRecorder{}
		f := feat.NewProxyFeature()
		h := fhMake(rec.fetch, fhF(f, map[string]any{"url": "http://proxy:8080"}))
		h.op(fhOpSpec{op: "load"})
		if rec.fetchdef(0)["proxy"] != "http://proxy:8080" {
			t.Errorf("expected proxy annotation, got %v", rec.fetchdef(0)["proxy"])
		}
		if f.Routed != 1 {
			t.Errorf("expected 1 routed call, got %d", f.Routed)
		}
	})

	t.Run("bypasses-noproxy-hosts", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewProxyFeature(), map[string]any{
			"url":     "http://proxy:8080",
			"noProxy": []any{"api.test"},
		}))
		h.op(fhOpSpec{op: "load"})
		if rec.fetchdef(0)["proxy"] != nil {
			t.Errorf("expected noProxy bypass, got %v", rec.fetchdef(0)["proxy"])
		}
	})

	t.Run("fromenv-reads-https-proxy", func(t *testing.T) {
		prev, had := os.LookupEnv("HTTPS_PROXY")
		os.Setenv("HTTPS_PROXY", "http://env-proxy:8080")
		defer func() {
			if had {
				os.Setenv("HTTPS_PROXY", prev)
			} else {
				os.Unsetenv("HTTPS_PROXY")
			}
		}()
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewProxyFeature(), map[string]any{"fromEnv": true}))
		h.op(fhOpSpec{op: "load"})
		if rec.fetchdef(0)["proxy"] != "http://env-proxy:8080" {
			t.Errorf("expected env proxy, got %v", rec.fetchdef(0)["proxy"])
		}
	})

	t.Run("fromenv-fills-an-empty-option", func(t *testing.T) {
		t.Setenv("HTTPS_PROXY", "http://env-proxy:8080")
		t.Setenv("NO_PROXY", "api.test")
		for _, c := range []struct {
			noProxy []any
			want    any
		}{{[]any{}, nil}, {[]any{"other.test"}, "http://env-proxy:8080"}} {
			rec := &fhRecorder{}
			h := fhMake(rec.fetch, fhF(feat.NewProxyFeature(), map[string]any{
				"fromEnv": true, "url": "", "noProxy": c.noProxy,
			}))
			h.op(fhOpSpec{op: "load"})
			if got := rec.fetchdef(0)["proxy"]; got != c.want {
				t.Errorf("noProxy %v: expected proxy %v, got %v", c.noProxy, c.want, got)
			}
		}
	})

	t.Run("an-empty-url-is-no-url", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewProxyFeature(), map[string]any{"url": "", "noProxy": []any{}}))
		h.op(fhOpSpec{op: "load"})
		if rec.fetchdef(0)["proxy"] != nil {
			t.Errorf("expected no proxy annotation, got %v", rec.fetchdef(0)["proxy"])
		}
	})

	t.Run("no-url-is-noop", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewProxyFeature(), nil))
		h.op(fhOpSpec{op: "load"})
		if rec.fetchdef(0)["proxy"] != nil {
			t.Errorf("expected no proxy annotation, got %v", rec.fetchdef(0)["proxy"])
		}
	})

	t.Run("inactive-does-not-wrap", func(t *testing.T) {
		rec := &fhRecorder{}
		h := fhMake(rec.fetch, fhF(feat.NewProxyFeature(), map[string]any{
			"active": false, "url": "http://proxy:8080",
		}))
		h.op(fhOpSpec{op: "load"})
		if rec.fetchdef(0)["proxy"] != nil {
			t.Errorf("inactive proxy must not route, got %v", rec.fetchdef(0)["proxy"])
		}
	})
}

// --- faults inside a body ------------------------------------------------------

// A body in chunks, as a transport that streams gives it.
type fhChunks struct{ parts [][]byte }

func (c *fhChunks) Read(p []byte) (int, error) {
	if 0 == len(c.parts) {
		return 0, io.EOF
	}
	n := copy(p, c.parts[0])
	c.parts[0] = c.parts[0][n:]
	if 0 == len(c.parts[0]) {
		c.parts = c.parts[1:]
	}
	return n, nil
}

func fhBodyAnswer(status int, body bool) map[string]any {
	out := map[string]any{"status": status, "statusText": "OK", "headers": map[string]any{}}
	if body {
		out["stream"] = &fhChunks{parts: [][]byte{[]byte("abcde"), []byte("fghij")}}
	}
	return out
}

func fhReadAnswer(res any) (string, error) {
	got := []byte{}
	stream, _ := res.(map[string]any)["stream"].(io.Reader)
	if nil == stream {
		stream, _ = res.(map[string]any)["body"].(io.Reader)
	}
	if nil == stream {
		return "", nil
	}
	buf := make([]byte, 3)
	for {
		n, err := stream.Read(buf)
		got = append(got, buf[:n]...)
		if io.EOF == err {
			return string(got), nil
		}
		if nil != err {
			return string(got), err
		}
	}
}

// The wrappers that carry the faults: netsim's, and the one function the
// test feature's net block wraps its transport with.
func fhFaultWrappers(opts map[string]any, inner sdk.FetcherFunc) map[string]sdk.FetcherFunc {
	ctx := &core.Context{Utility: &core.Utility{Fetcher: inner}}
	nf := feat.NewNetsimFeature()
	options := map[string]any{"active": true}
	for k, v := range opts {
		options[k] = v
	}
	nf.Init(ctx, options)
	body, _ := opts["body"].(map[string]any)
	faults := core.BodyFaults(body, func(ms int) error {
		if fn, ok := opts["sleep"].(func(int)); ok {
			fn(ms)
		}
		return nil
	})
	return map[string]sdk.FetcherFunc{
		"netsim": ctx.Utility.Fetcher,
		"test": func(c *sdk.Context, url string, fetchdef map[string]any) (any, error) {
			res, err := inner(c, url, fetchdef)
			return faults(c, res, fetchdef), err
		},
	}
}

func TestFeatureBodyFaults(t *testing.T) {
	moving := map[string]any{"transfer": &core.Transfer{Direction: "read"}}
	ok := func(c *sdk.Context, url string, fetchdef map[string]any) (any, error) {
		return fhBodyAnswer(200, true), nil
	}
	ectx := &core.Context{}
	for _, via := range []string{"netsim", "test"} {
		t.Run(via+": a cut ends the body with an error after N bytes, K times", func(t *testing.T) {
			f := fhFaultWrappers(map[string]any{"body": map[string]any{
				"cut": map[string]any{"after": 4, "times": 1}}}, ok)[via]
			first, _ := f(ectx, "u", moving)
			if 200 != first.(map[string]any)["status"] {
				t.Fatalf("status %v", first.(map[string]any)["status"])
			}
			got, err := fhReadAnswer(first)
			if "abcd" != got || "netsim_cut" != fhErrCode(err) {
				t.Fatalf("got %q, %v", got, err)
			}
			second, _ := f(ectx, "u", moving)
			if got, err := fhReadAnswer(second); "abcdefghij" != got || nil != err {
				t.Fatalf("second: %q, %v", got, err)
			}
		})
		t.Run(via+": corrupt flips the byte at an offset", func(t *testing.T) {
			f := fhFaultWrappers(map[string]any{"body": map[string]any{
				"corrupt": map[string]any{"at": 6, "times": 2}}}, ok)[via]
			flipped := "abcdef" + string([]byte{'g' ^ 0xff}) + "hij"
			for i := 0; i < 3; i++ {
				res, _ := f(ectx, "u", moving)
				got, err := fhReadAnswer(res)
				want := flipped
				if 2 == i {
					want = "abcdefghij"
				}
				if want != got || nil != err {
					t.Fatalf("answer %d: %q, %v", i, got, err)
				}
			}
		})
		t.Run(via+": a stall waits through the injected sleep", func(t *testing.T) {
			slept := []int{}
			f := fhFaultWrappers(map[string]any{
				"sleep": func(ms int) { slept = append(slept, ms) },
				"body":  map[string]any{"stall": map[string]any{"after": 3, "ms": 250}}}, ok)[via]
			res, _ := f(ectx, "u", moving)
			if got, err := fhReadAnswer(res); "abcdefghij" != got || nil != err {
				t.Fatalf("got %q, %v", got, err)
			}
			if !reflect.DeepEqual([]int{250}, slept) {
				t.Fatalf("slept %v", slept)
			}
		})
		t.Run(via+": a failed answer, one with no body, and a record request are untouched", func(t *testing.T) {
			for _, c := range []struct {
				status   int
				body     bool
				fetchdef map[string]any
				want     string
			}{{404, true, moving, "abcdefghij"}, {200, false, moving, ""}, {200, true, map[string]any{}, "abcdefghij"}} {
				st, bd := c.status, c.body
				f := fhFaultWrappers(map[string]any{"body": map[string]any{
					"cut": map[string]any{"after": 1}}}, func(*sdk.Context, string, map[string]any) (any, error) {
					return fhBodyAnswer(st, bd), nil
				})[via]
				res, _ := f(ectx, "u", c.fetchdef)
				if got, err := fhReadAnswer(res); c.want != got || nil != err {
					t.Fatalf("%d %v: %q, %v", c.status, c.body, got, err)
				}
				// The count is left as it was: the next transfer takes the fault.
				res, _ = f(ectx, "u", moving)
				if _, err := fhReadAnswer(res); c.body && 200 == c.status && "netsim_cut" != fhErrCode(err) {
					t.Fatalf("the fault was spent on an answer it does not touch: %v", err)
				}
			}
		})
		t.Run(via+": a negative times counts as one", func(t *testing.T) {
			f := fhFaultWrappers(map[string]any{"body": map[string]any{
				"cut": map[string]any{"after": 2, "times": -1}}}, ok)[via]
			res, _ := f(ectx, "u", moving)
			if got, err := fhReadAnswer(res); "ab" != got || "netsim_cut" != fhErrCode(err) {
				t.Fatalf("got %q, %v", got, err)
			}
		})
	}
}

// --- composition ----------------------------------------------------------------

func TestFeatureComposition(t *testing.T) {
	fhSkipWithout(t, "cache", "netsim")

	t.Run("cache-hit-skips-simulated-failure", func(t *testing.T) {
		nf := feat.NewNetsimFeature()
		h := fhMake(nil,
			fhF(nf, map[string]any{"failEvery": 2}),
			fhF(feat.NewCacheFeature(), map[string]any{"ttl": 10000}),
		)
		if res := h.op(fhOpSpec{op: "load", path: "/w"}); !res.ok {
			t.Fatalf("first load should succeed: %v", res.err)
		}
		if res := h.op(fhOpSpec{op: "load", path: "/w"}); !res.ok {
			t.Fatalf("second load should hit the cache: %v", res.err)
		}
		if nf.Calls != 1 {
			t.Errorf("expected 1 simulated call, got %d", nf.Calls)
		}
	})
}

// --- file transfers ---------------------------------------------------------

// A body read whole by the transport, as a server would.
func fhSent(fetchdef map[string]any) string {
	switch body := fetchdef["body"].(type) {
	case io.Reader:
		all, _ := io.ReadAll(body)
		return string(all)
	case []byte:
		return string(body)
	case string:
		return body
	}
	return ""
}

func fhStatuses(statuses ...int) (*fhRecorder, *[]string) {
	sent := []string{}
	return &fhRecorder{reply: func(n int, fetchdef map[string]any) (any, error) {
		sent = append(sent, fhSent(fetchdef))
		status := statuses[len(statuses)-1]
		if n <= len(statuses) {
			status = statuses[n-1]
		}
		return fhResponse(status, map[string]any{}, nil), nil
	}}, &sent
}

func TestFeatureRetryStream(t *testing.T) {
	fhSkipWithout(t, "retry")
	retry := func() fhFeature {
		return fhF(feat.NewRetryFeature(), map[string]any{"retries": 3, "minDelay": 0, "jitter": false,
			"sleep": func(int) {}})
	}
	reopener := func(count *int) func() io.Reader {
		return func() io.Reader {
			*count++
			return strings.NewReader("STREAM")
		}
	}

	t.Run("D1-a-stream-with-reopen-is-sent-again-from-a-fresh-body", func(t *testing.T) {
		rec, sent := fhStatuses(503, 503, 200)
		reopened := 0
		first := strings.NewReader("STREAM")
		h := fhMake(rec.fetch, retry())
		res := h.op(fhOpSpec{op: "update", method: "PUT", body: first,
			fetchdef: map[string]any{"reopen": reopener(&reopened)}})
		if !res.ok || 2 != reopened || 3 != len(rec.calls) {
			t.Fatalf("ok %v, reopened %d, calls %d: %v", res.ok, reopened, len(rec.calls), res.err)
		}
		if "STREAM,STREAM,STREAM" != strings.Join(*sent, ",") {
			t.Fatalf("bodies sent %v", *sent)
		}
		if rec.fetchdef(0)["body"] == rec.fetchdef(1)["body"] || rec.fetchdef(1)["body"] == rec.fetchdef(2)["body"] {
			t.Fatal("a stream was sent twice")
		}
	})

	t.Run("D2-a-stream-with-no-reopen-is-spent", func(t *testing.T) {
		rec, _ := fhStatuses(503)
		h := fhMake(rec.fetch, retry())
		res := h.op(fhOpSpec{op: "update", method: "PUT", body: strings.NewReader("STREAM")})
		if 1 != len(rec.calls) || "binary_source_spent" != fhErrCode(res.err) {
			t.Fatalf("calls %d: %v", len(rec.calls), res.err)
		}
		msg := res.err.Error()
		if !strings.Contains(msg, "status 503") || !strings.Contains(msg, "cannot be sent again") {
			t.Fatal(msg)
		}
		var status interface{ Status() int }
		if !errors.As(res.err.(*sdk.ProjectNameError).Cause, &status) || 503 != status.Status() {
			t.Fatalf("the cause is not the 503: %v", res.err.(*sdk.ProjectNameError).Cause)
		}
		if strings.Contains(fmt.Sprint(mustJSON(t, res.err)), "Cause") {
			t.Fatal("the cause is serialised with the error")
		}
	})

	t.Run("D3-a-stream-on-a-method-that-may-not-repeat-is-not-retried", func(t *testing.T) {
		rec, _ := fhStatuses(503)
		reopened := 0
		h := fhMake(rec.fetch, retry())
		res := h.op(fhOpSpec{op: "create", method: "POST", body: strings.NewReader("STREAM"),
			fetchdef: map[string]any{"reopen": reopener(&reopened)}})
		if 1 != len(rec.calls) || 0 != reopened || nil == res.result || 503 != res.result.Status {
			t.Fatalf("calls %d, reopened %d: %v", len(rec.calls), reopened, res.err)
		}
	})

	t.Run("D4-an-idempotency-key-makes-a-post-repeatable", func(t *testing.T) {
		rec, _ := fhStatuses(503, 200)
		reopened := 0
		h := fhMake(rec.fetch, retry())
		res := h.op(fhOpSpec{op: "create", method: "POST", body: strings.NewReader("STREAM"),
			headers:  map[string]any{"Idempotency-Key": "k1"},
			fetchdef: map[string]any{"reopen": reopener(&reopened)}})
		if !res.ok || 2 != len(rec.calls) {
			t.Fatalf("calls %d: %v", len(rec.calls), res.err)
		}
	})

	t.Run("D5-a-body-that-is-not-a-stream-keeps-its-retry", func(t *testing.T) {
		rec, _ := fhStatuses(503, 503, 200)
		h := fhMake(rec.fetch, retry())
		res := h.op(fhOpSpec{op: "create", method: "POST", body: []byte("BYTES")})
		if !res.ok || 3 != len(rec.calls) {
			t.Fatalf("calls %d: %v", len(rec.calls), res.err)
		}
	})

	t.Run("D6-a-download-failing-inside-its-body-is-not-requested-again", func(t *testing.T) {
		var body io.Reader
		rec := &fhRecorder{reply: func(int, map[string]any) (any, error) {
			body = io.MultiReader(strings.NewReader("half"), &fhBroken{})
			res := fhResponse(200, nil, nil)
			res["body"] = body
			return res, nil
		}}
		h := fhMake(rec.fetch, retry())
		res := h.op(fhOpSpec{op: "load", ctrl: map[string]any{
			"transfer": &core.Transfer{Slot: "audio", Direction: "read"}}})
		if !res.ok || 1 != len(rec.calls) {
			t.Fatalf("calls %d: %v", len(rec.calls), res.err)
		}
		if _, err := io.ReadAll(body); nil == err {
			t.Fatal("the body read whole")
		}
	})
}

type fhBroken struct{}

func (*fhBroken) Read([]byte) (int, error) { return 0, errors.New("the body broke") }

func mustJSON(t *testing.T, value any) string {
	out, err := json.Marshal(value)
	if nil != err {
		t.Fatal(err)
	}
	return string(out)
}

func TestFeatureTransferBytes(t *testing.T) {
	audio := map[string]any{"$action": "audio", "id": "e1"}
	ops := func(h *fhHarness) {
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio, ctrl: map[string]any{
			"transfer": &core.Transfer{Slot: "audio", Direction: "read", Count: 5}}})
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio, ctrl: map[string]any{
			"transfer": &core.Transfer{Slot: "audio", Direction: "read", Bytes: []byte("abc")}}})
		h.op(fhOpSpec{entity: "episode", op: "update", reqdata: audio, body: []byte("abcd"),
			ctrl: map[string]any{"transfer": &core.Transfer{Slot: "audio", Direction: "write"}}})
		h.op(fhOpSpec{entity: "episode", op: "list"})
	}

	t.Run("E1-metrics-counts-the-bytes-a-transfer-moved", func(t *testing.T) {
		fhSkipWithout(t, "metrics")
		f := feat.NewMetricsFeature()
		ops(fhMake(nil, fhF(f, nil)))
		if nil == f.Total.Bytes || 8 != f.Total.Bytes.Read || 4 != f.Total.Bytes.Written {
			t.Fatalf("total %+v", f.Total.Bytes)
		}
		if b := f.Ops["episode.load:audio"]; nil == b || nil == b.Bytes || 8 != b.Bytes.Read || 0 != b.Bytes.Written {
			t.Fatalf("episode.load:audio %+v", b)
		}
		if b := f.Ops["episode.list"]; nil == b || nil != b.Bytes {
			t.Fatalf("episode.list %+v", b)
		}
		if strings.Contains(mustJSON(t, f.Ops), "abc") {
			t.Fatal("the metrics hold the bytes")
		}
	})

	t.Run("E1-audit-records-the-slot-and-bytes-of-a-transfer", func(t *testing.T) {
		fhSkipWithout(t, "audit")
		f := feat.NewAuditFeature()
		ops(fhMake(nil, fhF(f, nil)))
		if 4 != len(f.Records) {
			t.Fatalf("records %v", f.Records)
		}
		for i, want := range [][]any{{"load", "audio", int64(5)}, {"load", "audio", int64(3)},
			{"update", "audio", int64(4)}} {
			got := []any{f.Records[i]["op"], f.Records[i]["slot"], f.Records[i]["bytes"]}
			if fmt.Sprint(want) != fmt.Sprint(got) {
				t.Fatalf("record %d: %v", i, got)
			}
		}
		_, slot := f.Records[3]["slot"]
		_, moved := f.Records[3]["bytes"]
		if "list" != f.Records[3]["op"] || slot || moved {
			t.Fatalf("a plain record %v", f.Records[3])
		}
		if strings.Contains(mustJSON(t, f.Records), "abc") {
			t.Fatal("the audit holds the bytes")
		}
	})

	streamed := func(h *fhHarness) {
		h.op(fhOpSpec{entity: "episode", op: "load", reqmatch: audio, ctrl: map[string]any{
			"transfer": &core.Transfer{Slot: "audio", Direction: "read", Streamed: true}}})
	}

	t.Run("A6-a-streamed-transfer-is-recorded-as-handed-over-with-no-byte-count", func(t *testing.T) {
		fhSkipWithout(t, "metrics", "audit")
		{
			f := feat.NewMetricsFeature()
			streamed(fhMake(nil, fhF(f, nil)))
			if nil != f.Total.Bytes {
				t.Fatalf("total %+v", f.Total.Bytes)
			}
		}
		{
			f := feat.NewAuditFeature()
			streamed(fhMake(nil, fhF(f, nil)))
			_, moved := f.Records[0]["bytes"]
			if 1 != len(f.Records) || true != f.Records[0]["streamed"] || moved || "audio" != f.Records[0]["slot"] {
				t.Fatalf("records %v", f.Records)
			}
		}
	})
}

func TestFeatureValidateContent(t *testing.T) {
	fhSkipWithout(t, "validate")
	saved := core.ENTITYSPEC
	core.ENTITYSPEC = map[string]any{"episode": map[string]any{"op": map[string]any{
		"create": map[string]any{"`$OPEN`": true, "title": "`$STRING`", "audio": "`$STRING`"}}}}
	defer func() { core.ENTITYSPEC = saved }()

	client := sdk.TestSDK(nil, nil)
	source := client.Binary.Bytes("SECRET-CONTENT", nil)
	create := func(options map[string]any, sources map[string]any) fhOpResult {
		f := feat.NewValidateFeature()
		h := fhMake(nil, fhF(f, options))
		return h.op(fhOpSpec{entity: "episode", op: "create", reqdata: map[string]any{"title": "t"},
			sources: sources})
	}

	t.Run("F1-a-lifted-source-is-file-content", func(t *testing.T) {
		for _, options := range []map[string]any{nil, {"strict": true}} {
			if res := create(options, map[string]any{"audio": source}); !res.ok {
				t.Fatalf("%v: %v", options, res.err)
			}
		}
	})

	t.Run("F2-a-list-of-content-is-file-content", func(t *testing.T) {
		if res := create(nil, map[string]any{"audio": []any{source, []byte{1, 2}, "text"}}); !res.ok {
			t.Fatal(res.err)
		}
	})

	t.Run("F3-anything-else-is-not", func(t *testing.T) {
		res := create(nil, map[string]any{"audio": 7})
		if "validate_failed" != fhErrCode(res.err) || !strings.Contains(res.err.Error(), "audio to be file content") {
			t.Fatal(res.err)
		}
	})

	t.Run("F4-a-required-binary-field-left-out-still-fails", func(t *testing.T) {
		res := create(nil, nil)
		if "validate_failed" != fhErrCode(res.err) || !strings.Contains(res.err.Error(), "audio") {
			t.Fatal(res.err)
		}
	})

	t.Run("F5-onInvalid-never-receives-the-content", func(t *testing.T) {
		seen := []map[string]any{}
		f := feat.NewValidateFeature()
		h := fhMake(nil, fhF(f, map[string]any{"onInvalid": func(report map[string]any) {
			seen = append(seen, report)
		}}))
		res := h.op(fhOpSpec{entity: "episode", op: "create", reqdata: map[string]any{"title": 5},
			sources: map[string]any{"audio": []byte("SECRET-CONTENT")}})
		if res.ok || 1 != len(seen) {
			t.Fatalf("reports %d: %v", len(seen), res.err)
		}
		data, _ := seen[0]["data"].(map[string]any)
		described, _ := data["audio"].(map[string]any)
		if nil == described || "bytes" != described["binary$"] || 14 != described["size"] {
			t.Fatalf("onInvalid received %v for the field, not its description", data["audio"])
		}
		if strings.Contains(mustJSON(t, seen), "SECRET") || bytes.Contains([]byte(fmt.Sprint(seen)), []byte("SECRET")) {
			t.Fatalf("onInvalid received the content: %v", seen)
		}
	})

	t.Run("F6-onInvalid-hears-of-a-wrong-file-once-and-masked", func(t *testing.T) {
		for _, mode := range []string{"throw", "report"} {
			for title, count := range map[any]int{"t": 1, 5: 2} {
				seen := []map[string]any{}
				f := feat.NewValidateFeature()
				h := fhMake(nil, fhF(f, map[string]any{"mode": mode, "onInvalid": func(report map[string]any) {
					seen = append(seen, report)
				}}))
				h.op(fhOpSpec{entity: "episode", op: "create",
					reqdata: map[string]any{"title": title, "password": "hunter22"},
					sources: map[string]any{"audio": 7}})
				if 1 != len(seen) {
					t.Fatalf("%s: %d reports", mode, len(seen))
				}
				errs, _ := seen[0]["errs"].([]string)
				if count != len(errs) || !strings.Contains(errs[0], "audio to be file content") {
					t.Fatalf("%s: errs %v", mode, seen[0]["errs"])
				}
				if data, _ := seen[0]["data"].(map[string]any); "[redacted]" != data["password"] {
					t.Fatalf("%s: password %v", mode, data["password"])
				}
			}
		}
	})
}

func TestFeatureValidateAction(t *testing.T) {
	fhSkipWithout(t, "validate")
	saved := core.ENTITYSPEC
	core.ENTITYSPEC = map[string]any{"episode": map[string]any{
		"op": map[string]any{"create": map[string]any{"`$OPEN`": true, "title": "`$STRING`"}},
		"action": map[string]any{"create": map[string]any{
			"publish": map[string]any{"title": "`$ANY`", "shelf": "`$STRING`"}}}}}
	defer func() { core.ENTITYSPEC = saved }()

	h := fhMake(nil, fhF(feat.NewValidateFeature(), nil))
	for _, c := range []struct{ action, given, lacks string }{
		{"publish", "shelf", ""}, {"publish", "title", "shelf"}, {"", "shelf", "title"}, {"copy", "title", ""}} {
		point := map[string]any{}
		if "" != c.action {
			point["select"] = map[string]any{"$action": c.action}
		}
		res := h.op(fhOpSpec{entity: "episode", op: "create", reqdata: map[string]any{c.given: "a"}, point: point})
		if ("" == c.lacks) != res.ok || (!res.ok && !strings.Contains(res.err.Error(), "field "+c.lacks)) {
			t.Fatalf("%v: %v", c, res.err)
		}
	}
}

func TestFeatureTimeoutTransfer(t *testing.T) {
	fhSkipWithout(t, "timeout")
	quit := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		flush := func() {
			if f, ok := w.(http.Flusher); ok {
				f.Flush()
			}
		}
		switch r.URL.Path {
		case "/silent":
		case "/late":
			time.Sleep(120 * time.Millisecond)
			w.Write([]byte("late"))
			return
		case "/stall-body":
			w.WriteHeader(200)
			w.Write([]byte("abc"))
			flush()
		case "/trickle":
			w.WriteHeader(200)
			for i := 0; i < 8; i++ {
				w.Write([]byte("x"))
				flush()
				time.Sleep(25 * time.Millisecond)
			}
			return
		}
		select {
		case <-r.Context().Done():
		case <-quit:
		}
	}))
	defer func() {
		close(quit)
		server.CloseClientConnections()
		server.Close()
	}()

	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": server.URL, "auth": map[string]any{"active": false}, "feature": map[string]any{
		"timeout": map[string]any{"active": true, "ms": 50},
		// An idle limit well above the trickle's pace, so a loaded machine
		// cannot read a slow tick as a stall.
		"binary": map[string]any{"idle": 400}}}))
	if err != nil {
		t.Fatal(err)
	}
	fetch := func(path string, transfer bool) (map[string]any, error) {
		ctx := client.GetUtility().MakeContext(map[string]any{"opname": "load", "ctrl": map[string]any{}},
			client.GetRootCtx())
		def := map[string]any{"method": "GET", "headers": map[string]any{}}
		if transfer {
			def["transfer"] = &core.Transfer{Slot: "file", Direction: "read"}
			ctx.Point = map[string]any{"response": map[string]any{"kind": "raw", "binary": true}}
		}
		res, err := ctx.Utility.Fetcher(ctx, server.URL+path, def)
		out, _ := res.(map[string]any)
		return out, err
	}
	readAll := func(res map[string]any) (string, error) {
		if body, ok := res["body"].(io.Reader); ok {
			all, err := io.ReadAll(body)
			return string(all), err
		}
		return fmt.Sprint(res["body"]), nil
	}

	t.Run("L7-a-transfer-is-timed-by-its-limits-not-the-deadline", func(t *testing.T) {
		res, err := fetch("/trickle", true)
		if nil != err {
			t.Fatal(err)
		}
		if got, err := readAll(res); nil != err || "xxxxxxxx" != got {
			t.Fatalf("%q %v", got, err)
		}
		res, err = fetch("/late", true)
		if nil != err {
			t.Fatalf("the feature's deadline timed a transfer: %v", err)
		}
		if got, err := readAll(res); nil != err || "late" != got {
			t.Fatalf("%q %v", got, err)
		}
		res, err = fetch("/stall-body", true)
		if nil == err {
			_, err = readAll(res)
		}
		perr, _ := err.(*sdk.ProjectNameError)
		if nil == perr || "timeout" != perr.Code || "idle" != perr.Timeout["kind"] {
			t.Fatalf("expected an idle timeout, got %v", err)
		}
	})

	t.Run("L7-a-record-request-keeps-the-deadline", func(t *testing.T) {
		_, err := fetch("/silent", false)
		perr, _ := err.(*sdk.ProjectNameError)
		if nil == perr || "timeout" != perr.Code || nil != perr.Timeout {
			t.Fatalf("expected the feature's own timeout, got %v", err)
		}
	})
}
