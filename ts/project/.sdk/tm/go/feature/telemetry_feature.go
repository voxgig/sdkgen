package feature

import (
	"crypto/rand"
	"encoding/hex"
	"sync"

	"GOMODULE/core"
)

type TelemetryFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._telemetry record).
	mu          sync.Mutex
	Spans       []map[string]any
	ActiveSpans int
}

const telemetrySpanKey = "telemetry_span"

func NewTelemetryFeature() *TelemetryFeature {
	return &TelemetryFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "telemetry",
			Active:  true,
		},
	}
}

func (f *TelemetryFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)
}

func (f *TelemetryFeature) PrePoint(ctx *core.Context) {
	if !f.Active {
		return
	}

	entity := "_"
	opname := "_"
	if ctx.Op != nil {
		entity = ctx.Op.Entity
		opname = ctx.Op.Name
	}

	span := map[string]any{
		"traceId":       f.id("trace"),
		"spanId":        f.id("span"),
		"correlationId": ctx.Id,
		"name":          entity + "." + opname,
		"start":         foptNow(f.options)(),
	}
	ctx.Out[telemetrySpanKey] = span
	f.mu.Lock()
	f.ActiveSpans++
	f.mu.Unlock()
}

func (f *TelemetryFeature) PreRequest(ctx *core.Context) {
	if !f.Active {
		return
	}

	span, has := ctx.Out[telemetrySpanKey].(map[string]any)
	spec := ctx.Spec
	if !has || spec == nil {
		return
	}
	if spec.Headers == nil {
		spec.Headers = map[string]any{}
	}

	h := foptMap(f.options, "headers")
	traceId, _ := span["traceId"].(string)
	spanId, _ := span["spanId"].(string)
	trace, parent := foptStr(h, "trace", "X-Trace-Id"), foptStr(h, "parent", "traceparent")
	own := foptStr(h, "span", "X-Span-Id")
	spec.Headers[trace] = traceId
	spec.Headers[own] = spanId
	spec.Headers[parent] = "00-" + traceId + "-" + spanId + "-01"
	fpercall(ctx, trace, own, parent)
}

func (f *TelemetryFeature) PreDone(ctx *core.Context) {
	f.close(ctx, ctx.Result != nil && ctx.Result.Ok && ctx.Result.Err == nil)
}

func (f *TelemetryFeature) PreUnexpected(ctx *core.Context) {
	f.close(ctx, false)
}

func (f *TelemetryFeature) close(ctx *core.Context, ok bool) {
	// Close once per operation; a PreDone followed by a pipeline failure
	// (non-2xx) fires PreUnexpected too, which then finds no open span.
	span, has := ctx.Out[telemetrySpanKey].(map[string]any)
	if !has {
		return
	}
	delete(ctx.Out, telemetrySpanKey)

	end := foptNow(f.options)()
	start, _ := span["start"].(int64)
	dur := end - start
	if dur < 0 {
		dur = 0
	}
	span["end"] = end
	span["durationMs"] = dur
	span["ok"] = ok

	out := fclean(ctx, span)

	f.mu.Lock()
	f.ActiveSpans--
	f.Spans = append(f.Spans, out)
	max := foptInt(f.options, "max", 1000)
	for 0 < len(f.Spans) && max < len(f.Spans) {
		f.Spans = f.Spans[1:]
	}
	f.mu.Unlock()

	fsink(f.options["exporter"], out)
}

func (f *TelemetryFeature) id(kind string) string {
	if idgen, ok := f.options["idgen"].(func(string) string); ok {
		return idgen(kind)
	}
	if kind == "trace" {
		return randomHex(16)
	}
	return randomHex(8)
}

// W3C trace context: lowercase hex from the platform's random source, never all zeros.
func randomHex(n int) string {
	buf := make([]byte, n)
	for {
		if _, err := rand.Read(buf); err != nil {
			panic(err)
		}
		for _, b := range buf {
			if b != 0 {
				return hex.EncodeToString(buf)
			}
		}
	}
}
