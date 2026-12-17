package utility

import (
	"net/url"
	"sort"
	"strings"

	"GOMODULE/core"
)

// Scheme, host and port; a URL that names no port is on its scheme's own.
func originOf(u *url.URL) string {
	scheme := strings.ToLower(u.Scheme)
	port := u.Port()
	if "" == port {
		port = map[string]string{"http": "80", "https": "443"}[scheme]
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

// The API's origins: the client's base, a server the context's point
// declares, and an origin the link declares, compared by exact origin. A URL
// that does not parse, and a server still naming a variable, name none.
func ApiOrigin(ctx *core.Context, fullurl string, link map[string]any) bool {
	origin := urlOrigin(fullurl)
	if "" == origin {
		return false
	}
	declared := []any{core.Option(ctx, core.OPTION["base"])}
	if nil != ctx {
		servers, _ := ctx.Point["servers"].([]any)
		for _, server := range servers {
			declared = append(declared, core.ToMapAny(server)["url"])
		}
	}
	for _, one := range append(declared, LinkOrigins(link)...) {
		text, ok := one.(string)
		if ok && !strings.ContainsAny(text, "{}") && origin == urlOrigin(text) {
			return true
		}
	}
	return false
}

// What a bare request's `bare` key holds, out of a wrapper's reach.
type bareRecord struct {
	headers map[string]string
}

// A bare request is a fetch definition whose `bare` key holds its headers as
// the transport reads them. No wrapper adds to it, signs it or answers its
// refusal with a credential; the base transport refuses it unless its
// headers still read the same, and sends that record.
func MarkBare(fetchdef map[string]any) map[string]any {
	record, ok := headerRecord(fetchdef["headers"])
	if !ok {
		record = map[string]string{}
	}
	fetchdef["bare"] = &bareRecord{headers: record}
	return fetchdef
}

func IsBare(fetchdef map[string]any) bool {
	record, _ := fetchdef["bare"].(*bareRecord)
	return nil != record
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

func bareRefusal(ctx *core.Context, fetchdef map[string]any) error {
	built := fetchdef["bare"].(*bareRecord).headers
	now, ok := headerRecord(fetchdef["headers"])
	if !ok {
		return ctx.MakeError("binary_link_refused",
			"a request to another origin carries headers that cannot be read")
	}
	names := []string{}
	for name, value := range built {
		if found, has := now[name]; !has || found != value {
			names = append(names, name)
		}
	}
	for name := range now {
		if _, has := built[name]; !has {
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
