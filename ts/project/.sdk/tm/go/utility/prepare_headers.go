package utility

import (
	"reflect"
	"slices"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func prepareHeadersUtil(ctx *core.Context) map[string]any {
	// A call's own headers replace the client's of the same name, whatever its case.
	out, _ := vs.Clone(core.Option(ctx, core.OPTION["headers"])).(map[string]any)
	if nil == out {
		out = map[string]any{}
	}
	if nil != ctx.Ctrl && nil != ctx.Ctrl.Headers {
		call := ctx.Ctrl.Headers
		cleanAddSensitive(ctx, map[string]any{"headers": call})
		for _, name := range vs.KeysOf(call) {
			core.DropHeaders(out, strings.ToLower(name))
			if nil != call[name] {
				out[name] = call[name]
			}
		}
	}
	out = mediaHeaders(ctx.Point, out)

	// A header argument replaces a default of the same name, whatever its case.
	for _, arg := range callArgs(ctx, "header") {
		if arg.val != nil {
			wire := strings.ToLower(arg.wire)
			core.DropHeaders(out, wire)
			out[wire] = vs.Stringify(arg.val)
		}
	}

	// A cookie argument travels in the cookie header, form serialized and
	// percent-encoded, replacing a cookie of the same name among those the
	// caller's headers already send.
	sent := []callArg{}
	for _, arg := range callArgs(ctx, "cookie") {
		if arg.val != nil {
			sent = append(sent, arg)
		}
	}
	if 0 < len(sent) {
		names := map[string]bool{}
		for _, arg := range sent {
			for _, name := range cookieNames(arg) {
				names[name] = true
			}
		}
		kept := []string{}
		for key, val := range out {
			if strings.ToLower(key) != "cookie" {
				continue
			}
			if given, ok := val.(string); ok {
				kept = append(kept, cookieKeep(given, names)...)
			}
			delete(out, key)
		}
		for _, arg := range sent {
			if pair := cookiePair(arg.wire, arg.val); "" != pair {
				kept = append(kept, pair)
			}
		}
		if 0 < len(kept) {
			out["cookie"] = strings.Join(kept, "; ")
		}
	}

	return out
}

// The cookie names an argument sends: a map's own keys as the pair sends
// them, percent-encoded, else its wire name.
func cookieNames(arg callArg) []string {
	if m, ok := cookieMap(arg.val); ok {
		names := []string{}
		for _, key := range vs.KeysOf(m) {
			names = append(names, vs.EscUrl(key))
		}
		return names
	}
	return []string{arg.wire}
}

// A map argument as the port reads one, a typed map with string keys included:
// IsList takes any slice, while IsMap takes map[string]any alone.
func cookieMap(val any) (map[string]any, bool) {
	if vs.IsMap(val) {
		return val.(map[string]any), true
	}
	rv := reflect.ValueOf(val)
	if !rv.IsValid() || rv.Kind() != reflect.Map || rv.Type().Key().Kind() != reflect.String {
		return nil, false
	}
	out := map[string]any{}
	for _, key := range rv.MapKeys() {
		out[key.String()] = rv.MapIndex(key).Interface()
	}
	return out, true
}

// The form style of a cookie parameter: a list repeats the name, a map sends
// its own keys, and every value is percent-encoded.
func cookiePair(wire string, val any) string {
	esc := func(v any) string { return vs.EscUrl(vs.Stringify(v)) }
	pairs := []string{}
	m, ismap := cookieMap(val)
	switch {
	case vs.IsList(val):
		for _, item := range vs.Items(val) {
			pairs = append(pairs, wire+"="+esc(item[1]))
		}
	case ismap:
		for _, key := range vs.KeysOf(m) {
			pairs = append(pairs, vs.EscUrl(key)+"="+esc(vs.GetProp(m, key)))
		}
	default:
		pairs = append(pairs, wire+"="+esc(val))
	}
	return strings.Join(pairs, "; ")
}

// The caller's cookie pieces with the named cookies removed: a cookie is one
// ;-delimited piece, whatever its value holds.
func cookieKeep(header string, names map[string]bool) []string {
	kept := []string{}
	for _, piece := range strings.Split(header, ";") {
		cookie := strings.TrimSpace(piece)
		if "" != cookie && !names[strings.TrimSpace(strings.SplitN(cookie, "=", 2)[0])] {
			kept = append(kept, cookie)
		}
	}
	return kept
}

// OwnHeaders lists the lower-case names of the headers a call passes itself.
func OwnHeaders(ctx *core.Context) []string {
	own := []string{}
	for _, arg := range callArgs(ctx, "header") {
		if nil != arg.val {
			own = append(own, strings.ToLower(arg.wire))
		}
	}
	if nil != ctx.Ctrl {
		for name, val := range ctx.Ctrl.Headers {
			if nil != val {
				own = append(own, strings.ToLower(name))
			}
		}
	}
	return own
}

// SchemeHeaders lists the lower-case names of the headers the schemes send a
// credential in.
func SchemeHeaders(ctx *core.Context, schemes []map[string]any, lone bool) []string {
	names := []string{}
	add := func(name any) {
		if text, _ := name.(string); "" != text {
			names = append(names, strings.ToLower(text))
		}
	}
	for _, scheme := range schemes {
		if "hmac" == scheme["kind"] {
			add(core.ToMapAny(scheme["hmac"])["header"])
			continue
		}
		auth := core.ToMapAny(scheme["auth"])
		if where, _ := auth["in"].(string); "" == where || "header" == where {
			add(auth["name"])
			if lone {
				add(core.Option(ctx, core.OPTION["auth.name"]))
			}
		}
	}
	return names
}

// DropCallerHeaders removes, beside a credential of the client's, the caller's
// headers under a scheme's name, except one the call passes and one whose
// scheme lacks a credential.
func DropCallerHeaders(ctx *core.Context, headers map[string]any, own []string,
	lacking []map[string]any) {
	schemes := core.SetSchemes(core.DeclaredSet(ctx))
	lone := 1 == len(schemes)
	kept := append(SchemeHeaders(ctx, lacking, lone), own...)
	names := SchemeHeaders(ctx, schemes, lone)
	if sets, _ := ctx.Config["sets"].([]any); 0 < len(sets) {
		first := core.SetSchemes(core.ToMapAny(sets[0]))
		names = append(names, SchemeHeaders(ctx, first, false)...)
	}
	core.DropHeaders(headers, slices.DeleteFunc(names, func(name string) bool {
		return slices.Contains(kept, name)
	})...)
}

// A redirect to another origin drops only the headers the registry knows.
func registerHeaders(ctx *core.Context) {
	schemes := core.SetSchemes(core.DeclaredSet(ctx))
	names := SchemeHeaders(ctx, schemes, 1 == len(schemes))
	sets, _ := ctx.Config["sets"].([]any)
	for _, set := range sets {
		names = append(names, SchemeHeaders(ctx, core.SetSchemes(core.ToMapAny(set)), false)...)
	}
	for key, val := range ctx.Spec.Headers {
		if nil != val && slices.Contains(names, strings.ToLower(key)) {
			ctx.Utility.CleanAdd(ctx, vs.Stringify(val))
		}
	}
}
