package utility

import (
	"maps"
	"regexp"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

var placeholderRe = regexp.MustCompile(`\{[^{}/]+\}`)

func makeUrlUtil(ctx *core.Context) (string, error) {
	spec := ctx.Spec
	result := ctx.Result

	if spec == nil {
		return "", ctx.MakeError("url_no_spec",
			"Expected context spec property to be defined.")
	}
	if result == nil {
		return "", ctx.MakeError("url_no_result",
			"Expected context result property to be defined.")
	}

	// join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
	route, _, _ := PartUrl(spec.Path)
	tail := spec.Path[len(route):]
	url := vs.Join([]any{spec.Base, spec.Prefix, route, spec.Suffix}, "/", true)
	if spec.Followed {
		path := strings.TrimPrefix(route, "/")
		if spec.Base == "" {
			path = strings.TrimLeft(path, "/")
		}
		url = spec.Base + "/" + path
	}
	handled := ThroughHandle(ctx)
	resmatch := map[string]any{}
	if handled {
		maps.Copy(resmatch, ctx.Match)
	}

	// A route ending in a slash keeps it, as defined or as passed to direct(), for
	// Django, and a host with no path takes /, or luasocket reads a query as the host.
	// A followed link keeps its own ending, whatever the route's.
	orig, _ := vs.GetProp(ctx.Point, "orig").(string)
	orig, _, _ = PartUrl(orig)
	if (!spec.Followed && strings.HasSuffix(orig, "/") || strings.HasSuffix(route, "/")) &&
		spec.Suffix == "" && !strings.HasSuffix(url, "/") {
		url += "/"
	}
	if authority := strings.Index(url, "://"); 0 < authority && !strings.ContainsAny(url[authority+3:], "/?#") {
		url += "/"
	}

	params := spec.Params
	for _, item := range vs.Items(params) {
		key, _ := item[0].(string)
		val := item[1]
		sent := []string{}
		for _, part := range core.SimpleItems(val) {
			sent = append(sent, vs.EscUrl(core.WireText(part)))
		}
		if 0 < len(sent) {
			// A whole . or .. in the route is a dot segment, which moves the request to another one.
			text := strings.Join(sent, ",")
			if strings.Contains(url, "{"+key+"}") && (text == "." || text == "..") {
				return "", ctx.MakeError("url_param_invalid",
					"URL path parameter "+key+" cannot be \""+text+"\".")
			}
			url = strings.ReplaceAll(url, "{"+key+"}", text)
			tail = strings.ReplaceAll(tail, "{"+key+"}", text)
			resmatch[key] = core.SentForm(val)
		}
	}

	// A placeholder left in the route would send the request to the wrong route.
	// The base's own placeholders are server variables, resolved with the options.
	filled := strings.TrimPrefix(url, strings.TrimRight(spec.Base, "/")) + tail
	if unfilled := placeholderRe.FindAllString(filled, -1); 0 < len(unfilled) {
		return "", ctx.MakeError("url_param_missing",
			"URL path has no value for "+strings.Join(unfilled, ", ")+".")
	}

	// Append query string from spec.Query.
	_, own, fragment := PartUrl(tail)
	url += own
	qsep := "&"
	if own == "" {
		qsep = "?"
	} else if strings.HasSuffix(own, "?") || strings.HasSuffix(own, "&") {
		qsep = ""
	}
	for _, item := range vs.Items(spec.Query) {
		key, _ := item[0].(string)
		val := item[1]
		if val != nil {
			for _, pair := range queryPairs(ctx, key, val) {
				url += qsep + pair
				qsep = "&"
			}
			if !handled && !authQueryHas(spec, key) {
				resmatch[key] = val
			}
		}
	}

	// A read that sends the match leaves it as it was.
	if !SendsMatch(ctx) {
		result.Resmatch = resmatch
	}

	return url + fragment, nil
}

// PartUrl is a URL's or a path's route, its query with the ?, and its fragment with the #.
func PartUrl(url string) (string, string, string) {
	bare, _, _ := strings.Cut(url, "#")
	route, _, _ := strings.Cut(bare, "?")
	return route, bare[len(route):], url[len(bare):]
}

// Sent with the request, never recorded as the entity's match.
func authQueryHas(spec *core.Spec, key string) bool {
	for _, name := range spec.AuthQuery {
		if name == key {
			return true
		}
	}
	return false
}

var queryDelimiter = map[string]string{
	"spaceDelimited": "%20", "pipeDelimited": "%7C", "tabDelimited": "%09",
}

func escQuery(val any) string {
	if nil == val {
		return ""
	}
	return vs.EscUrl(core.WireText(val))
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
func queryPairs(ctx *core.Context, key string, val any) []string {
	isList, isMap := vs.IsList(val) && !core.IsBytes(val), vs.IsMap(val)
	if !isList && !isMap {
		return []string{escQuery(key) + "=" + escQuery(val)}
	}
	// A name that a followed link repeats goes out as the link has it.
	point := ctx.Point
	if ctx.Spec.Followed {
		point = nil
	}
	arg := core.QueryArg(point, key)
	style, ok := vs.GetProp(arg, "style").(string)
	if !ok {
		style = "form"
	}
	explode, ok := vs.GetProp(arg, "explode").(bool)
	if !ok {
		explode = "form" == style
	}
	pairs := []string{}
	parts := []string{}
	if "deepObject" == style {
		held := []core.DeepPair{{Name: key, Value: val}}
		if isMap {
			held = deepHeld(key, val)
		}
		for _, item := range held {
			for _, pair := range core.DeepPairs(item.Name, item.Value) {
				pairs = append(pairs, escQuery(pair.Name)+"="+escQuery(pair.Value))
			}
		}
		return pairs
	}
	for _, item := range vs.Items(val) {
		k, _ := item[0].(string)
		v := item[1]
		switch {
		case explode && isList:
			pairs = append(pairs, escQuery(key)+"="+escQuery(v))
		case explode:
			pairs = append(pairs, escQuery(k)+"="+escQuery(v))
		case isList:
			parts = append(parts, escQuery(v))
		default:
			parts = append(parts, escQuery(k), escQuery(v))
		}
	}
	if 0 < len(parts) {
		delim, ok := queryDelimiter[style]
		if !ok {
			delim = ","
		}
		pairs = append(pairs, escQuery(key)+"="+strings.Join(parts, delim))
	}
	return pairs
}

// What each name of a deepObject's map holds: a list of plain values is one text,
// with commas, and a nil an empty one.
func deepHeld(key string, val any) []core.DeepPair {
	held := []core.DeepPair{}
	for _, item := range vs.Items(val) {
		name, _ := item[0].(string)
		v := item[1]
		if core.IsFlat(v) {
			texts := []string{}
			for _, one := range core.SimpleItems(v) {
				texts = append(texts, core.WireText(one))
			}
			if 0 == len(texts) {
				continue
			}
			v = strings.Join(texts, ",")
		} else if nil == v {
			v = ""
		}
		held = append(held, core.DeepPair{Name: key + "[" + name + "]", Value: v})
	}
	return held
}
