package feature

import (
	"context"
	"log/slog"
	"math"
	"os"

	"GOMODULE/core"
)

type LogFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	logger  *slog.Logger
}

func NewLogFeature() *LogFeature {
	return &LogFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "log",
			Active:  true,
		},
	}
}

func (f *LogFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options

	if active, ok := options["active"].(bool); ok {
		f.Active = active
	}

	if f.Active {
		if logger, ok := options["logger"].(*slog.Logger); ok && logger != nil {
			f.logger = logger
		} else {
			level, _ := options["level"].(string)
			f.logger = slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{
				Level: logLevel(level),
			})).With("name", "log")
		}
	}
}

func (f *LogFeature) PostConstruct(ctx *core.Context) {
	f.loghook("PostConstruct", ctx, "")
}

func (f *LogFeature) PostConstructEntity(ctx *core.Context) {
	f.loghook("PostConstructEntity", ctx, "")
}

func (f *LogFeature) SetData(ctx *core.Context) {
	f.loghook("SetData", ctx, "")
}

func (f *LogFeature) GetData(ctx *core.Context) {
	f.loghook("GetData", ctx, "")
}

func (f *LogFeature) SetMatch(ctx *core.Context) {
	f.loghook("SetMatch", ctx, "")
}

func (f *LogFeature) GetMatch(ctx *core.Context) {
	f.loghook("GetMatch", ctx, "")
}

func (f *LogFeature) PrePoint(ctx *core.Context) {
	f.loghook("PrePoint", ctx, "")
}

func (f *LogFeature) PreSpec(ctx *core.Context) {
	f.loghook("PreSpec", ctx, "")
}

func (f *LogFeature) PreRequest(ctx *core.Context) {
	f.loghook("PreRequest", ctx, "")
}

func (f *LogFeature) PreResponse(ctx *core.Context) {
	f.loghook("PreResponse", ctx, "")
}

func (f *LogFeature) PreResult(ctx *core.Context) {
	f.loghook("PreResult", ctx, "")
}

func (f *LogFeature) loghook(hook string, ctx *core.Context, level string) {
	if f.logger == nil {
		return
	}

	// The handler's own answer, which the logger asks again before it writes.
	lvl := logLevel(level)
	if !f.logger.Enabled(context.Background(), lvl) {
		return
	}

	// A log line leaves the pipeline, so it carries the cleaned record: the
	// spec after auth holds the credential, and a logger serialises whatever
	// it is handed.
	record := fclean(ctx, map[string]any{
		"hook": hook,
		"op":   ctx.Op,
		"spec": ctx.Spec,
		"ctx":  ctx.Record(),
	})

	attrs := []any{
		"hook", hook,
		"op", record["op"],
		"spec", record["spec"],
		"ctx", record["ctx"],
	}

	f.logger.Log(context.Background(), lvl, "hook", attrs...)
}

// slog names no trace or fatal level, so each sits a step outside those it
// names, and silent is above every line.
func logLevel(name string) slog.Level {
	switch name {
	case "trace":
		return slog.LevelDebug - 4
	case "debug":
		return slog.LevelDebug
	case "warn":
		return slog.LevelWarn
	case "error":
		return slog.LevelError
	case "fatal":
		return slog.LevelError + 4
	case "silent":
		return math.MaxInt
	}
	return slog.LevelInfo
}
