package utility

import (
	"reflect"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func doneUtil(ctx *core.Context) (any, error) {
	cleanExplain(ctx)

	if ctx.Result != nil && ctx.Result.Ok {
		return ctx.Result.Resdata, nil
	}

	return makeErrorUtil(ctx, nil)
}

// The explain map IS the caller's (`ctrl["explain"]`), so the cleaned copy
// is written back into it rather than swapped in. With clean off it is the
// same map, which the copy-back would empty.
func cleanExplain(ctx *core.Context) {
	explain := ctx.Ctrl.Explain
	if explain == nil {
		return
	}
	cleaned, ok := cleanUtil(ctx, explain).(map[string]any)
	if ok && reflect.ValueOf(cleaned).Pointer() != reflect.ValueOf(explain).Pointer() {
		live, isLive := explain["fetchdef"].(map[string]any)
		copied, isCopied := cleaned["fetchdef"].(map[string]any)
		if isLive && isCopied {
			cleaned["fetchdef"] = sentFetchdef(copied, live)
		}
		for k := range explain {
			delete(explain, k)
		}
		for k, v := range cleaned {
			explain[k] = v
		}
	}
	// With clean off, explain.result is the live *core.Result, whose data the
	// entity holds, so the record gets one with data of its own.
	if rm, ok := explain["result"].(map[string]any); ok {
		delete(rm, "err")
	} else if live, ok := explain["result"].(*core.Result); ok && nil != live {
		own := *live
		own.Body, own.Resdata = vs.Clone(live.Body), vs.Clone(live.Resdata)
		explain["result"] = &own
	}
}

// The body is serialised here, where clean cannot mask a field by its name,
// so only its size is kept; explain.spec.body holds the payload. A record
// cleaned before has no body left, and keeps the size it was given.
func sentFetchdef(cleaned map[string]any, live map[string]any) map[string]any {
	fetchdef := map[string]any{}
	for _, key := range []string{"url", "method", "headers"} {
		if val, has := cleaned[key]; has {
			fetchdef[key] = val
		}
	}
	switch body := live["body"].(type) {
	case string:
		fetchdef["bodySize"] = len(body)
	case []byte:
		fetchdef["bodySize"] = len(body)
	default:
		if size, has := live["bodySize"]; has {
			fetchdef["bodySize"] = size
		}
	}
	return fetchdef
}
