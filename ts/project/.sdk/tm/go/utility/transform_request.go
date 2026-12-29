package utility

import (
	"regexp"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func transformRequestUtil(ctx *core.Context) any {
	spec := ctx.Spec
	point := ctx.Point

	if spec != nil {
		spec.Step = "reqform"
	}

	// A hook may have set it.
	ctx.Reqdata = core.NameMap(ctx.Reqdata)
	data := omitKeys(ctx.Reqdata, routedArgNames(ctx))

	transform := core.ToMapAny(vs.GetProp(point, "transform"))
	if transform == nil {
		return stripAction(data)
	}

	reqform := vs.GetProp(transform, "req")
	if reqform == nil {
		return stripAction(data)
	}

	if path, is := formPath(reqform); is {
		// A copy, since a step or a hook may write into the body.
		return stripAction(vs.Clone(vs.GetPath(map[string]any{"reqdata": data}, path)))
	}

	fields := bodyFields(reqform)

	reqdata, terr := vs.Transform(map[string]any{
		"reqdata": canonicalData(data, fields),
	}, reqform)

	if terr != nil {
		if ctx.Ctrl != nil && ctx.Ctrl.Throw != nil && !*ctx.Ctrl.Throw {
			out, _ := makeErrorUtil(ctx, terr)
			return out
		}
		return terr
	}

	return stripAction(passThrough(ctx, data, reqdata, fields))
}

var fieldRef = regexp.MustCompile("^`reqdata\\.([A-Za-z_][A-Za-z0-9_]*)`$")

// The [original, canonical] name pairs of a request transform that maps each
// top-level body field to one request data field; nil for any other shape.
func bodyFields(reqform any) [][2]string {
	form, ok := reqform.(map[string]any)
	if !ok || 0 == len(form) {
		return nil
	}
	fields := [][2]string{}
	for key, val := range form {
		ref, _ := val.(string)
		m := fieldRef.FindStringSubmatch(ref)
		if m == nil {
			return nil
		}
		fields = append(fields, [2]string{key, m[1]})
	}
	return fields
}

// The request data with each field given only under its original name copied
// to its canonical name, which the transform reads.
func canonicalData(data any, fields [][2]string) any {
	src, ok := data.(map[string]any)
	if !ok || fields == nil {
		return data
	}
	var out map[string]any
	for _, f := range fields {
		if f[0] != f[1] && src[f[1]] == nil && src[f[0]] != nil {
			if out == nil {
				out = make(map[string]any, len(src)+len(fields))
				for k, v := range src {
					out[k] = v
				}
			}
			out[f[1]] = src[f[0]]
		}
	}
	if out == nil {
		return data
	}
	return out
}

// CanonicalRequest reads the request data the way the transform reads it, as
// a copy holding each field of a flat transform under its canonical name only.
func CanonicalRequest(point any, data map[string]any) map[string]any {
	fields := bodyFields(vs.GetPath(point, []any{"transform", "req"}))
	if fields == nil || data == nil {
		return data
	}
	src, _ := canonicalData(data, fields).(map[string]any)
	out := make(map[string]any, len(src))
	for k, v := range src {
		out[k] = v
	}
	canons := map[string]bool{}
	for _, f := range fields {
		canons[f[1]] = true
	}
	for _, f := range fields {
		if !canons[f[0]] {
			delete(out, f[0])
		}
	}
	return out
}

// A field the point neither sends nor routes keeps the name the caller gave.
func passThrough(ctx *core.Context, data any, body any, fields [][2]string) any {
	src, sok := data.(map[string]any)
	out, bok := body.(map[string]any)
	kind, _ := vs.GetPath(ctx.Point, []any{"body", "kind"}).(string)
	if fields == nil || !sok || !bok || "form" == kind || "multipart" == kind {
		return body
	}
	known := pointNames(ctx.Point)
	for _, f := range fields {
		known[f[0]] = true
		known[f[1]] = true
	}
	for k, v := range src {
		if _, has := out[k]; !has && !known[k] && !strings.HasPrefix(k, "$") {
			out[k] = v
		}
	}
	return out
}

// Every name, in either spelling, of a point's arguments and its id alias.
func pointNames(point any) map[string]bool {
	names := map[string]bool{}
	for _, kind := range []string{"params", "header", "cookie", "query"} {
		al, _ := vs.GetPath(point, []any{"args", kind}).([]any)
		for _, ad := range al {
			for _, key := range []string{"name", "orig"} {
				if n, ok := vs.GetProp(ad, key).(string); ok {
					names[n] = true
				}
			}
		}
	}
	if alias, ok := vs.GetProp(point, "alias").(map[string]any); ok {
		for k, v := range alias {
			names[k] = true
			if n, ok := v.(string); ok {
				names[n] = true
			}
		}
	}
	return names
}

// `$action` selects the point (see makePointUtil); it is never an API field,
// so the body is a copy without it. The caller's map is left untouched.
func stripAction(reqdata any) any {
	return omitKeys(reqdata, []string{"$action"})
}

// A header, cookie or query argument travels where prepareHeadersUtil or
// prepareQueryUtil sends it, and a `path` one in the URL, so the body is built
// from the request data without it, unless the point marks it as a field the
// body keeps.
func routedArgNames(ctx *core.Context) []string {
	names := []string{}
	for _, kind := range []string{"header", "cookie", "query", "path"} {
		for _, arg := range callArgs(ctx, kind) {
			if !fieldArg(ctx, arg.name) {
				names = append(names, arg.name)
			}
		}
	}
	return names
}

func fieldArg(ctx *core.Context, name string) bool {
	for _, kind := range []string{"header", "cookie", "query"} {
		al, _ := vs.GetPath(ctx.Point, []any{"args", kind}).([]any)
		for _, ad := range al {
			if n, _ := vs.GetProp(ad, "name").(string); n == name && true == vs.GetProp(ad, "field") {
				return true
			}
		}
	}
	return false
}

func omitKeys(reqdata any, names []string) any {
	src, ok := reqdata.(map[string]any)
	if !ok {
		return reqdata
	}
	skip := map[string]bool{}
	for _, name := range names {
		if _, has := src[name]; has {
			skip[name] = true
		}
	}
	if 0 == len(skip) {
		return reqdata
	}
	body := make(map[string]any, len(src))
	for k, v := range src {
		if !skip[k] {
			body[k] = v
		}
	}
	return body
}
