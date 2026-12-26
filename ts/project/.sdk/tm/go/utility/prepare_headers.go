package utility

import (
	"net/url"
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
	for _, arg := range carriedArgs(ctx, "header") {
		wire := strings.ToLower(arg.wire)
		core.DropHeaders(out, wire)
		out[wire] = vs.Stringify(arg.val)
	}

	// A cookie argument travels in the cookie header, form serialized and
	// percent-encoded, replacing a same-named cookie the caller's headers send.
	names, pairs := []string{}, []string{}
	for _, arg := range carriedArgs(ctx, "cookie") {
		names = append(names, argCookieNames(arg)...)
		if pair := cookiePair(arg.wire, arg.val); "" != pair {
			pairs = append(pairs, pair)
		}
	}
	if 0 < len(names) {
		SetCookies(out, append(SentCookies(out, names...), pairs...))
	}

	// One cookie header goes out, however often the caller spells its name.
	spelled := 0
	for key := range out {
		if "cookie" == strings.ToLower(key) {
			spelled++
		}
	}
	if 1 < spelled {
		SetCookies(out, SentCookies(out))
	}

	return out
}

// An argument that the entity's match holds gives way to the call's own headers.
func carriedArgs(ctx *core.Context, kind string) []callArg {
	own := []string{}
	if nil != ctx.Ctrl {
		own = cookieNames(SentCookies(ctx.Ctrl.Headers))
		for name := range ctx.Ctrl.Headers {
			own = append(own, placed("header", name))
		}
	}
	return slices.DeleteFunc(callArgs(ctx, kind), func(arg callArg) bool {
		return nil == arg.val || arg.held && slices.Contains(own, placed(kind, arg.wire))
	})
}

// The cookie names an argument sends: a map's own keys as the pair sends
// them, percent-encoded, else its wire name.
func argCookieNames(arg callArg) []string {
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
func cookieKeep(header string, names []string) []string {
	kept := []string{}
	for _, piece := range strings.Split(header, ";") {
		cookie := strings.TrimSpace(piece)
		if name, _ := parted(cookie); "" != cookie && !slices.Contains(names, name) {
			kept = append(kept, cookie)
		}
	}
	return kept
}

// SentCookies lists the cookies these headers send, however the header is
// spelled, less the named ones.
func SentCookies(headers map[string]any, names ...string) []string {
	cookies := []string{}
	for _, key := range vs.KeysOf(headers) {
		if text, ok := headers[key].(string); ok && "cookie" == strings.ToLower(key) {
			cookies = append(cookies, cookieKeep(text, names)...)
		}
	}
	return cookies
}

func SetCookies(headers map[string]any, cookies []string) {
	core.DropHeaders(headers, "cookie")
	if 0 < len(cookies) {
		headers["cookie"] = strings.Join(cookies, "; ")
	}
}

// A name after the place it is sent in. A header's has no case; a cookie's
// and a query parameter's have one.
func placed(where string, name string) string {
	if "header" == where {
		name = strings.ToLower(name)
	}
	return where + ":" + name
}

func parted(pair string) (string, string) {
	name, value, _ := strings.Cut(pair, "=")
	return strings.TrimSpace(name), strings.TrimSpace(value)
}

func unescaped(text string) string {
	if plain, err := url.PathUnescape(text); nil == err {
		return plain
	}
	return text
}

func pathQuery(path string) [][2]string {
	_, query, _ := PartUrl(path)
	pairs := [][2]string{}
	for _, pair := range strings.Split(strings.TrimPrefix(query, "?"), "&") {
		if "" != pair {
			name, value := parted(pair)
			pairs = append(pairs, [2]string{unescaped(name), value})
		}
	}
	return pairs
}

func cookieNames(cookies []string) []string {
	names := []string{}
	for _, cookie := range cookies {
		name, _ := parted(cookie)
		names = append(names, placed("cookie", name))
	}
	return names
}

func namesIn(headers map[string]any, query map[string]any, path string) []string {
	names := cookieNames(SentCookies(headers))
	for name, val := range headers {
		if nil != val {
			names = append(names, placed("header", name))
		}
	}
	for name, val := range query {
		if nil != val {
			names = append(names, placed("query", name))
		}
	}
	for _, pair := range pathQuery(path) {
		names = append(names, placed("query", pair[0]))
	}
	return names
}

// OwnNames lists the names a call passes itself: in its headers, in the header
// and cookie arguments its operation declares, and in the query of a direct
// call or of the path. A query argument gives way to the client's credential:
// the types name it, so a call may pass a placeholder there.
func OwnNames(ctx *core.Context) []string {
	own := []string{}
	for _, where := range []string{"header", "cookie"} {
		for _, arg := range carriedArgs(ctx, where) {
			if "cookie" == where {
				own = append(own, cookieNames(cookieKeep(cookiePair(arg.wire, arg.val), nil))...)
			} else {
				own = append(own, placed(where, arg.wire))
			}
		}
	}
	direct := core.ToMapAny(ctx.Out["direct"])
	path, is := direct["path"].(string)
	if !is {
		path, _ = vs.GetProp(ctx.Point, "orig").(string)
	}
	var headers map[string]any
	if nil != ctx.Ctrl {
		headers = ctx.Ctrl.Headers
	}
	return append(own, namesIn(headers, core.ToMapAny(direct["query"]), path)...)
}

func sentNames(ctx *core.Context) []string {
	return namesIn(ctx.Spec.Headers, ctx.Spec.Query, ctx.Spec.Path)
}

func SchemeNames(ctx *core.Context, schemes []map[string]any, lone bool) []string {
	names := []string{}
	add := func(where string, name any) {
		if text, _ := name.(string); "" != text {
			names = append(names, placed(where, text))
		}
	}
	for _, scheme := range schemes {
		if "hmac" == scheme["kind"] {
			add("header", core.ToMapAny(scheme["hmac"])["header"])
			continue
		}
		auth := core.ToMapAny(scheme["auth"])
		where, _ := auth["in"].(string)
		if "" == where {
			where = "header"
		}
		add(where, auth["name"])
		if lone {
			add(where, core.Option(ctx, core.OPTION["auth.name"]))
		}
	}
	return names
}

func configSets(ctx *core.Context) []any {
	sets, _ := ctx.Config["sets"].([]any)
	return sets
}

// The names these sets and the client's own send a credential under.
func credentialNames(ctx *core.Context, sets []any) []string {
	schemes := core.SetSchemes(core.DeclaredSet(ctx))
	names := SchemeNames(ctx, schemes, 1 == len(schemes))
	for _, set := range sets {
		names = append(names, SchemeNames(ctx, core.SetSchemes(core.ToMapAny(set)), false)...)
	}
	return names
}

// DropCaller leaves, beside a credential of the client's, what the caller set
// under a scheme's name only where the call passes it or its scheme lacks a
// credential. It takes the rest out of the headers, and returns the query
// parameters that go.
func DropCaller(ctx *core.Context, headers map[string]any, own []string,
	lacking []map[string]any) []string {
	kept := append(SchemeNames(ctx, lacking, 1 == len(core.SetSchemes(core.DeclaredSet(ctx)))), own...)
	sets := configSets(ctx)
	names := credentialNames(ctx, sets[:min(1, len(sets))])
	sentIn := func(where string) []string {
		out := []string{}
		for _, name := range names {
			if bare, ok := strings.CutPrefix(name, where+":"); ok && !slices.Contains(kept, name) {
				out = append(out, bare)
			}
		}
		return out
	}
	core.DropHeaders(headers, sentIn("header")...)
	cookies := SentCookies(headers, sentIn("cookie")...)
	if len(cookies) < len(SentCookies(headers)) {
		SetCookies(headers, cookies)
	}
	return sentIn("query")
}

func registerNamed(ctx *core.Context, names []string, where string, name string, values ...any) {
	for _, val := range values {
		if nil != val && slices.Contains(names, placed(where, name)) {
			ctx.Utility.CleanAdd(ctx, vs.Stringify(val))
		}
	}
}

// A value the caller sends under a scheme's name is a credential: a redirect
// to another origin and a cleaned copy drop only what the registry knows. A
// parameter the call does not pass itself may yet give way to what the secrets
// feature resolves, so that feature registers those it leaves.
func registerCaller(ctx *core.Context, own []string) {
	names := credentialNames(ctx, configSets(ctx))
	spec := ctx.Spec
	for key, val := range spec.Headers {
		registerNamed(ctx, names, "header", key, val)
	}
	for _, cookie := range SentCookies(spec.Headers) {
		name, value := parted(cookie)
		registerNamed(ctx, names, "cookie", name, value, unescaped(value))
	}
	resolves := true == core.FeatureOption(ctx, "secrets", "active")
	for key, val := range spec.Query {
		if !resolves || slices.Contains(own, placed("query", key)) {
			registerNamed(ctx, names, "query", key, val)
		}
	}
	RegisterQuery(ctx, spec.Path, spec.Params)
}

// RegisterQuery registers what the query of a URL or a path carries under a
// scheme's name.
func RegisterQuery(ctx *core.Context, url string, params map[string]any) {
	names := credentialNames(ctx, configSets(ctx))
	for _, pair := range pathQuery(url) {
		if strings.HasPrefix(pair[1], "{") && strings.HasSuffix(pair[1], "}") {
			registerNamed(ctx, names, "query", pair[0], params[strings.Trim(pair[1], "{}")])
		} else {
			registerNamed(ctx, names, "query", pair[0], pair[1], unescaped(pair[1]))
		}
	}
}
