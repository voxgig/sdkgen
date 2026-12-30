package utility

import (
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func prepareBodyUtil(ctx *core.Context) any {
	op := ctx.Op
	kind, _ := vs.GetPath(ctx.Point, []any{"body", "kind"}).(string)

	var body any
	if op.Input == "data" {
		if err := liftSources(ctx); err != nil {
			return err
		}
		if isRawRequest(ctx.Point) {
			raw := ctx.Sources[rawBodyKey]
			if src, ok := core.AsAnySource(raw); ok {
				if _, inMemory := core.AsSource(raw); !inMemory {
					return &core.BodyPlan{Parts: []any{src}, Type: src.SourceType()}
				}
			}
			return rawBody(ctx, ctx.Sources)
		}
		body = ctx.Utility.TransformRequest(ctx)
		if _, failed := body.(error); failed {
			return body
		}
		if "form" == kind || "multipart" == kind {
			return encodeBody(ctx, kind, body)
		}
	} else if fields, ok := vs.GetProp(ctx.Point, "fields").([]any); ok && 0 < len(fields) {
		body = matchBody(ctx, fields)
	}

	if "none" == kind {
		return undeclaredBody(body)
	}
	return body
}

// The definition declares no body, so one goes out only where the call gives
// more than the operation's arguments.
func undeclaredBody(body any) any {
	if vs.IsEmpty(body) {
		return nil
	}
	return body
}

// The encoded body, with its content type replacing any the headers carry:
// a multipart boundary is the encoder's alone to choose.
func encodeBody(ctx *core.Context, kind string, data any) any {
	encode := ctx.Utility.Codec.Form
	if "multipart" == kind {
		encode = ctx.Utility.Codec.Multipart
	}
	if nil == encode {
		return ctx.MakeError("body_codec_missing",
			"This SDK was generated without a "+kind+" encoder.")
	}

	fields, _ := core.BodyForm(data).(map[string]any)
	sources, _ := core.BodyForm(ctx.Sources).(map[string]any)
	if nil == sources {
		sources = map[string]any{}
	}
	refused := core.FormRefusal(fields, false)
	if nil == refused {
		refused = core.FormRefusal(sources, true)
	}
	if nil != refused {
		return ctx.MakeError("request_body_encode", refused.Error())
	}
	encoded, err := encode(ctx, fields, sources)
	if err != nil {
		return err
	}

	if ctx.Spec != nil {
		if nil == ctx.Spec.Headers {
			ctx.Spec.Headers = map[string]any{}
		}
		for key := range ctx.Spec.Headers {
			if "content-type" == strings.ToLower(key) {
				delete(ctx.Spec.Headers, key)
			}
		}
		ctx.Spec.Headers["content-type"] = encoded.Type
	}

	return encoded.Body
}

// A list, load or remove routed to a method with a body sends the match
// fields that body declares, never a path parameter, and never a header,
// cookie or query argument the body does not also declare as a field.
func matchBody(ctx *core.Context, fields []any) map[string]any {
	routed := []any{}
	if pl, ok := vs.GetProp(ctx.Point, "params").([]any); ok {
		routed = append(routed, pl...)
	}
	for _, kind := range []string{"params", "header", "cookie", "query"} {
		al, _ := vs.GetPath(ctx.Point, []any{"args", kind}).([]any)
		for _, ad := range al {
			if "params" == kind || true != vs.GetProp(ad, "field") {
				routed = append(routed, vs.GetProp(ad, "name"))
			}
		}
	}

	body := map[string]any{}
	for _, field := range fields {
		name, _ := field.(string)
		val := vs.GetProp(ctx.Reqmatch, name)
		if val != nil && "" != name && "$action" != name && !containsStr(routed, name) {
			body[name] = val
		}
	}
	return body
}
