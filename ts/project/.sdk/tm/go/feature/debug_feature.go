package feature

import (
	"sort"
	"strings"
	"sync"

	"GOMODULE/core"
)

type DebugFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._debug record).
	mu      sync.Mutex
	Entries []map[string]any
}

const debugEntryKey = "debug_entry"

func NewDebugFeature() *DebugFeature {
	return &DebugFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "debug",
			Active:  true,
		},
	}
}

func (f *DebugFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)
}

// A trace opens the entry with the call, so a call that stops before its
// request is recorded too.
func (f *DebugFeature) PrePoint(ctx *core.Context) {
	if !f.Active || !foptBool(f.options, "trace", false) {
		return
	}
	if trace, ok := f.open(ctx)["trace"].(map[string]any); ok {
		trace["context"] = debugContext(ctx)
	}
}

func (f *DebugFeature) PreRequest(ctx *core.Context) {
	if !f.Active {
		return
	}

	entry := f.open(ctx)
	if ctx.Spec != nil {
		entry["method"] = ctx.Spec.Method
		if ctx.Spec.Url != "" {
			entry["url"] = ctx.Spec.Url
		} else {
			entry["url"] = ctx.Spec.Path
		}
		headers := f.redact(ctx, ctx.Spec.Headers)
		entry["headers"] = headers

		// Copied now: a later hook adds to the live spec.
		if trace, ok := entry["trace"].(map[string]any); ok {
			spec := map[string]any{
				"method":  ctx.Spec.Method,
				"path":    ctx.Spec.Path,
				"params":  debugCopy(ctx.Spec.Params),
				"query":   debugCopy(ctx.Spec.Query),
				"headers": headers,
			}
			if ctx.Spec.Url != "" {
				spec["url"] = ctx.Spec.Url
			}
			if ctx.Spec.Body != nil {
				spec["body"] = ctx.Spec.Body
			}
			trace["spec"] = spec
		}
	}
}

func (f *DebugFeature) PreResponse(ctx *core.Context) {
	if !f.Active {
		return
	}

	entry, has := ctx.Out[debugEntryKey].(map[string]any)
	if !has {
		return
	}
	if ctx.Response != nil {
		entry["status"] = ctx.Response.Status
		if url, _ := entry["url"].(string); url == "" && ctx.Spec != nil {
			entry["url"] = ctx.Spec.Url
		}
	}

	trace, traced := entry["trace"].(map[string]any)
	fetchdef, fetched := ctx.Out["fetchdef"].(map[string]any)
	if traced && fetched {
		headers, _ := fetchdef["headers"].(map[string]any)
		fd := map[string]any{
			"url":     fetchdef["url"],
			"method":  fetchdef["method"],
			"headers": f.redact(ctx, headers),
		}
		// The body is serialised here, where clean cannot mask a field by its
		// name, so only its size is kept; trace.spec.body holds the payload.
		switch body := fetchdef["body"].(type) {
		case string:
			fd["bodySize"] = len(body)
		case []byte:
			fd["bodySize"] = len(body)
		}
		trace["fetchdef"] = fd
	}
}

func (f *DebugFeature) PreDone(ctx *core.Context) {
	f.finish(ctx, true)
}

func (f *DebugFeature) PreUnexpected(ctx *core.Context) {
	if entry, has := ctx.Out[debugEntryKey].(map[string]any); has {
		if ctx.Ctrl != nil && ctx.Ctrl.Err != nil {
			entry["error"] = ctx.Ctrl.Err.Error()
		}
	}
	f.finish(ctx, false)
}

func (f *DebugFeature) open(ctx *core.Context) map[string]any {
	if entry, has := ctx.Out[debugEntryKey].(map[string]any); has {
		return entry
	}

	entity := "_"
	opname := "_"
	if ctx.Op != nil {
		entity = ctx.Op.Entity
		opname = ctx.Op.Name
	}

	entry := map[string]any{
		"op":            entity + "." + opname,
		"correlationId": ctx.Id,
		"start":         foptNow(f.options)(),
	}
	if foptBool(f.options, "trace", false) {
		entry["trace"] = map[string]any{}
	}
	ctx.Out[debugEntryKey] = entry
	return entry
}

// Names, never values: bounded whatever the call carries.
func debugContext(ctx *core.Context) map[string]any {
	out := map[string]any{
		"match":    debugKeys(ctx.Match),
		"data":     debugKeys(ctx.Data),
		"reqmatch": debugKeys(ctx.Reqmatch),
		"reqdata":  debugKeys(ctx.Reqdata),
	}
	if ctx.Op != nil {
		out["op"] = ctx.Op.Name
		out["entity"] = ctx.Op.Entity
	}
	return out
}

func debugKeys(m map[string]any) []any {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	out := make([]any, len(keys))
	for i, k := range keys {
		out[i] = k
	}
	return out
}

func debugCopy(m map[string]any) map[string]any {
	out := make(map[string]any, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}

func (f *DebugFeature) finish(ctx *core.Context, ok bool) {
	// Finish once per operation: the marker in ctx.Out is consumed here.
	entry, has := ctx.Out[debugEntryKey].(map[string]any)
	if !has {
		return
	}
	delete(ctx.Out, debugEntryKey)

	entry["ok"] = ok && (ctx.Result == nil || ctx.Result.Ok)
	start, _ := entry["start"].(int64)
	dur := foptNow(f.options)() - start
	if dur < 0 {
		dur = 0
	}
	entry["durationMs"] = dur
	if entry["status"] == nil && ctx.Result != nil {
		entry["status"] = ctx.Result.Status
	}

	// The whole entry leaves through the buffer and the callback: the url
	// and the error message can carry a query credential the header mask
	// above never saw.
	entry = fclean(ctx, entry)

	f.mu.Lock()
	f.Entries = append(f.Entries, entry)
	max := foptInt(f.options, "max", 100)
	for 0 < len(f.Entries) && max < len(f.Entries) {
		f.Entries = f.Entries[1:]
	}
	f.mu.Unlock()

	fsink(f.options["onEntry"], entry)
}

// The core clean rules apply (clean.keys, every registered value); the
// feature's own `redact` list ADDS header names on top of them.
func (f *DebugFeature) redact(ctx *core.Context, headers map[string]any) map[string]any {
	out := map[string]any{}
	if headers == nil {
		return out
	}
	patterns := []string{}
	for _, p := range foptStrList(f.options, "redact") {
		patterns = append(patterns, strings.ToLower(p))
	}
	for k, v := range headers {
		masked := false
		for _, p := range patterns {
			if strings.ToLower(k) == p {
				masked = true
				break
			}
		}
		if masked {
			out[k] = "[redacted]"
		} else {
			out[k] = v
		}
	}
	return fclean(ctx, out)
}
