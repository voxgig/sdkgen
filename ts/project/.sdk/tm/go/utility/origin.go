package utility

import (
	"net/url"
	"regexp"
	"slices"
	"sort"
	"strings"

	"GOMODULE/core"
)

var defaultPort = map[string]string{"http": "80", "https": "443"}

// Scheme, host and port; a URL that names no port is on its scheme's own.
func originOf(u *url.URL) string {
	scheme := strings.ToLower(u.Scheme)
	port := u.Port()
	if "" == port {
		port = defaultPort[scheme]
	}
	return scheme + "://" + strings.ToLower(u.Hostname()) + ":" + port
}

func originText(text string) string {
	parsed, err := url.Parse(text)
	if nil != err {
		return ""
	}
	return originOf(parsed)
}

// An absolute http or https URL's origin; "" for any other text.
func urlOrigin(text string) string {
	parsed, err := url.Parse(text)
	if nil != err || "" == parsed.Hostname() {
		return ""
	}
	if scheme := strings.ToLower(parsed.Scheme); "http" != scheme && "https" != scheme {
		return ""
	}
	return originOf(parsed)
}

// OriginOf is a URL's origin as a base: its scheme and host, with the port
// where it is not the scheme's own; "" where the text names none.
func OriginOf(text string) string {
	if "" == urlOrigin(text) {
		return ""
	}
	parsed, _ := url.Parse(text)
	scheme := strings.ToLower(parsed.Scheme)
	host := strings.ToLower(parsed.Hostname())
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if port := parsed.Port(); "" != port && defaultPort[scheme] != port {
		host += ":" + port
	}
	return scheme + "://" + host
}

// The origins a link declares for itself; the model's bn.link.origins.
func LinkOrigins(link map[string]any) []any {
	switch origins := link["origins"].(type) {
	case []any:
		return origins
	case []string:
		out := make([]any, len(origins))
		for i, origin := range origins {
			out[i] = origin
		}
		return out
	}
	return []any{}
}

var serverVariable = regexp.MustCompile(`\{([^{}]+)\}`)

// A variable that opens the URL stands for its origin, as apidef reads it.
var originVariable = regexp.MustCompile(`^\{[^{}]+\}($|[/?#])`)

var schemeAuthority = regexp.MustCompile(`(?i)^([a-z][a-z0-9+.-]*:)?//`)

var schemeLead = regexp.MustCompile(`(?i)^[a-z][a-z0-9+.-]*:`)

func ownText(m any, name string) string {
	text, _ := core.ToMapAny(m)[name].(string)
	return text
}

// ServerUrl is a point's server as the client reaches it: each variable at
// the caller's value by its name, else its default, else, in test mode, a
// stand-in. The names of variables with none come back as missing.
func ServerUrl(ctx *core.Context, server any) (string, []string) {
	given := core.ToMapAny(core.Option(ctx, core.DERIVED.Server))["variable"]
	testmode := true == core.Option(ctx, core.DERIVED.TestMode)
	declared := ownText(server, "template")
	if "" == declared {
		declared = ownText(server, "url")
	}
	variables := core.ToMapAny(server)["variables"]
	missing := []string{}
	filled := serverVariable.ReplaceAllStringFunc(declared, func(whole string) string {
		name := whole[1 : len(whole)-1]
		value := ownText(given, name)
		if "" == value {
			value = ownText(variables, name)
		}
		if "" != value {
			return value
		}
		if testmode {
			return "test-" + name
		}
		missing = append(missing, name)
		return whole
	})
	if 0 < len(missing) {
		return filled, missing
	}
	if originVariable.MatchString(declared) && !schemeAuthority.MatchString(filled) &&
		!strings.HasPrefix(filled, "/") {
		filled = "https://" + filled
	}
	base, _ := core.Option(ctx, core.OPTION["base"]).(string)
	if "" != filled && !schemeLead.MatchString(filled) && "" != base {
		from, ferr := url.Parse(base)
		ref, rerr := url.Parse(filled)
		if nil == ferr && nil == rerr {
			filled = from.ResolveReference(ref).String()
		}
	}
	return filled, missing
}

// ApiOrigin says whether a URL is on one of the API's origins: the client's
// base, a server the point declares, an origin the link declares, and,
// without a base, a direct() call's URL. A server with a variable left
// names none.
func ApiOrigin(ctx *core.Context, fullurl string, link map[string]any) bool {
	origin := urlOrigin(fullurl)
	if "" == origin {
		return false
	}
	base := core.Option(ctx, core.OPTION["base"])
	declared := []any{base}
	if nil != ctx {
		servers, _ := ctx.Point["servers"].([]any)
		for _, server := range servers {
			if filled, missing := ServerUrl(ctx, server); 0 == len(missing) {
				declared = append(declared, filled)
			}
		}
	}
	declared = append(declared, LinkOrigins(link)...)
	if text, _ := base.(string); "" == text && nil != ctx {
		declared = append(declared, core.ToMapAny(ctx.Out["direct"])["path"])
	}
	for _, one := range declared {
		text, ok := one.(string)
		if ok && !strings.ContainsAny(text, "{}") && origin == urlOrigin(text) {
			return true
		}
	}
	return false
}

// BareRecord is a bare request as it was built: its URL, method and
// headers, out of a wrapper's reach.
type BareRecord struct {
	url     string
	method  string
	headers map[string]string
}

// MarkBare records a request to another origin on its `bare` key, and
// BareRequest records the same on its call, so a wrapper that rebuilds the
// definition does not lose it. No wrapper signs it or adds to it, and it is
// refused unless its URL, method and headers still read as built.
func MarkBare(fullurl string, fetchdef map[string]any) map[string]any {
	headers, ok := headerRecord(fetchdef["headers"])
	if !ok {
		headers = map[string]string{}
	}
	fetchdef["bare"] = &BareRecord{url: fullurl, method: methodOf(fetchdef), headers: headers}
	return fetchdef
}

func IsBare(fetchdef map[string]any) bool {
	record, _ := fetchdef["bare"].(*BareRecord)
	return nil != record
}

// LinkOf is the link whose URL a request goes to: its definition's, else its
// call's.
func LinkOf(ctx *core.Context, fetchdef map[string]any) map[string]any {
	if transfer := core.RequestTransfer(ctx, fetchdef); nil != transfer {
		return transfer.Link
	}
	return nil
}

// TrustHolds reports whether the client's own tls trust judges a URL: at the
// API's origins, and where a request that is not bare began, as its
// credentials went there.
func TrustHolds(ctx *core.Context, fullurl string, first string, fetchdef map[string]any) bool {
	return (!IsBare(fetchdef) && originText(first) == originText(fullurl)) ||
		ApiOrigin(ctx, fullurl, LinkOf(ctx, fetchdef))
}

// BareOf is the record of a bare request: its definition's, else its call's
// latest for the URL, an ended one too: an attempt given up on can still come.
// One to neither such a URL nor one of the API's origins is bare with its URL
// changed.
func BareOf(ctx *core.Context, fullurl string, fetchdef map[string]any) *BareRecord {
	if record, _ := fetchdef["bare"].(*BareRecord); nil != record {
		return record
	}
	if nil == ctx {
		return nil
	}
	live, _ := ctx.Out["bare"].([]*BareRecord)
	ended, _ := ctx.Out["bared"].([]*BareRecord)
	calls := append(slices.Clone(ended), live...)
	for i := len(calls) - 1; 0 <= i; i-- {
		if fullurl == calls[i].url {
			return calls[i]
		}
	}
	if 0 == len(calls) || ApiOrigin(ctx, fullurl, LinkOf(ctx, fetchdef)) ||
		(0 == len(live) && !isURL(fullurl)) {
		return nil
	}
	return calls[len(calls)-1]
}

func isURL(text string) bool {
	parsed, err := url.Parse(text)
	return nil == err && "" != parsed.Scheme
}

func methodOf(fetchdef map[string]any) string {
	method, _ := fetchdef["method"].(string)
	if "" == method {
		method = "GET"
	}
	return strings.ToUpper(method)
}

// The transport reads a map of strings and sets each name once, so a name
// spelled twice is read joined, in the order of the spellings.
func headerRecord(headers any) (map[string]string, bool) {
	out := map[string]string{}
	if nil == headers {
		return out, true
	}
	given, ok := headers.(map[string]any)
	if !ok {
		return nil, false
	}
	names := make([]string, 0, len(given))
	for name := range given {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		value, ok := given[name].(string)
		if !ok {
			return nil, false
		}
		key := strings.ToLower(name)
		if prior, has := out[key]; has {
			value = prior + ", " + value
		}
		out[key] = value
	}
	return out, true
}

func bareRefusal(ctx *core.Context, fullurl string, fetchdef map[string]any, built *BareRecord) error {
	changed := ""
	if fullurl != built.url {
		changed = "URL"
	} else if methodOf(fetchdef) != built.method {
		changed = "method"
	}
	if "" != changed {
		return ctx.MakeError("binary_link_refused",
			"a request to another origin had its "+changed+" changed after it was built")
	}
	now, ok := headerRecord(fetchdef["headers"])
	if !ok {
		return ctx.MakeError("binary_link_refused",
			"a request to another origin carries headers that cannot be read")
	}
	names := []string{}
	for name, value := range built.headers {
		if found, has := now[name]; !has || found != value {
			names = append(names, name)
		}
	}
	for name := range now {
		if _, has := built.headers[name]; !has {
			names = append(names, name)
		}
	}
	if 0 == len(names) {
		return nil
	}
	sort.Strings(names)
	return ctx.MakeError("binary_link_refused",
		"a request to another origin had its headers changed after it was built: "+
			strings.Join(names, ", "))
}

// A bare request as sent, with its own headers and none of the platform's
// credentials, else refused; any other request as it is.
func bareChecked(ctx *core.Context, fullurl string, fetchdef map[string]any) (map[string]any, error) {
	bare := BareOf(ctx, fullurl, fetchdef)
	if nil == bare {
		return fetchdef, nil
	}
	if refused := bareRefusal(ctx, fullurl, fetchdef, bare); nil != refused {
		return nil, refused
	}
	sent := make(map[string]any, len(fetchdef)+2)
	for k, v := range fetchdef {
		sent[k] = v
	}
	headers := make(map[string]any, len(bare.headers))
	for name, value := range bare.headers {
		headers[name] = value
	}
	sent["headers"] = headers
	sent["credentials"] = "omit"
	sent["bare"] = bare
	return sent, nil
}

// The check in front of the transport the client installed: its own, the
// test feature's mock or a caller's fetcher.
func bareGuard(inner core.FetcherFunc) core.FetcherFunc {
	return func(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
		checked, err := bareChecked(ctx, fullurl, fetchdef)
		if nil != err {
			return nil, err
		}
		return inner(ctx, fullurl, checked)
	}
}
