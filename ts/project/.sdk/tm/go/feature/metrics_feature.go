package feature

import (
	"GOMODULE/core"
	"GOMODULE/utility"
)

type MetricsFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Aggregates (mirrors the ts client._metrics record).
	Total *MetricsBucket
	Ops   map[string]*MetricsBucket
}

type MetricsBucket struct {
	Count   int
	Ok      int
	Err     int
	TotalMs int64
	MaxMs   int64
	// Bytes moved by file transfers, present once a transfer is recorded.
	Bytes *MetricsBytes `json:"Bytes,omitempty"`
}

type MetricsBytes struct {
	Read    int64
	Written int64
}

const metricsStartKey = "metrics_start"

func NewMetricsFeature() *MetricsFeature {
	return &MetricsFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "metrics",
			Active:  true,
		},
	}
}

func (f *MetricsFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	f.Total = &MetricsBucket{}
	f.Ops = map[string]*MetricsBucket{}
}

func (f *MetricsFeature) PrePoint(ctx *core.Context) {
	if !f.Active {
		return
	}
	ctx.Out[metricsStartKey] = foptNow(f.options)()
}

func (f *MetricsFeature) PreDone(ctx *core.Context) {
	// Classify by the actual result: a 4xx/5xx that flows through still
	// reaches PreDone before the pipeline errors.
	f.record(ctx, ctx.Result != nil && ctx.Result.Ok && ctx.Result.Err == nil)
}

func (f *MetricsFeature) PreUnexpected(ctx *core.Context) {
	f.record(ctx, false)
}

func (f *MetricsFeature) record(ctx *core.Context, ok bool) {
	// Record once per operation: the missing start marker makes a second
	// call (PreDone followed by PreUnexpected on failure) a no-op.
	start, has := ctx.Out[metricsStartKey].(int64)
	if !has {
		return
	}
	delete(ctx.Out, metricsStartKey)

	dur := foptNow(f.options)() - start
	if dur < 0 {
		dur = 0
	}

	key := utility.OpFileKey(ctx)

	op := f.Ops[key]
	if op == nil {
		op = &MetricsBucket{}
		f.Ops[key] = op
	}

	f.bump(f.Total, ok, dur)
	f.bump(op, ok, dur)

	if moved := transferMoved(ctx); nil != moved && !moved.streamed {
		for _, bucket := range []*MetricsBucket{f.Total, op} {
			if nil == bucket.Bytes {
				bucket.Bytes = &MetricsBytes{}
			}
			if "read" == moved.direction {
				bucket.Bytes.Read += moved.bytes
			} else {
				bucket.Bytes.Written += moved.bytes
			}
		}
	}

	if f.options["sink"] != nil {
		fsink(f.options["sink"], f.counters(ctx))
	}
}

// Each bucket is cleaned on its own, so a sensitive word in an operation name
// cannot mask the counters filed under it.
func (f *MetricsFeature) counters(ctx *core.Context) map[string]any {
	ops := map[string]any{}
	for name, b := range f.Ops {
		ops[name] = fclean(ctx, b.record())
	}
	return map[string]any{"total": fclean(ctx, f.Total.record()), "ops": ops}
}

func (b *MetricsBucket) record() map[string]any {
	out := map[string]any{
		"count": b.Count, "ok": b.Ok, "err": b.Err, "totalMs": b.TotalMs, "maxMs": b.MaxMs,
	}
	if nil != b.Bytes {
		out["bytes"] = map[string]any{"read": b.Bytes.Read, "written": b.Bytes.Written}
	}
	return out
}

func (f *MetricsFeature) bump(bucket *MetricsBucket, ok bool, dur int64) {
	bucket.Count++
	if ok {
		bucket.Ok++
	} else {
		bucket.Err++
	}
	bucket.TotalMs += dur
	if dur > bucket.MaxMs {
		bucket.MaxMs = dur
	}
}
