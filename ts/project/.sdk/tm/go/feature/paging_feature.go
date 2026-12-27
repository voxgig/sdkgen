package feature

import (
	"net/url"
	"regexp"
	"strings"
	"sync"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type PagingFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._paging record).
	mu   sync.Mutex
	Last map[string]any
}

var pagingLinkNextRe = regexp.MustCompile(`(?i)<([^>]+)>\s*;\s*rel="?next"?`)

var pagingOriginRe = regexp.MustCompile(`(?i)^[a-z][a-z0-9+.-]*://[^/?#]*`)

// Under the `next` option's default, a URL or an absolute path is a link and
// anything else a cursor; `cursor` and `url` pin the reading.
func pagingIsLink(next any, mode string) bool {
	s, ok := next.(string)
	if !ok {
		return false
	}
	return mode == "url" ||
		(mode != "cursor" && (pagingOriginRe.MatchString(s) || strings.HasPrefix(s, "/")))
}

func pagingOrigin(text string) string {
	return strings.ToLower(pagingOriginRe.FindString(text))
}

func pagingForeign(ctx *core.Context, link string) bool {
	return pagingOrigin(link) != "" && !utility.ApiOrigin(ctx, link, nil)
}

var pagingSchemeRe = regexp.MustCompile(`(?i)^[a-z][a-z0-9+.-]*:`)

// RFC 3986 reference resolution against the URL of the request that
// returned the link. A link on the operation's own origin, which a followed
// request passes as own, comes back as its path and query, any other whole;
// an absolute link is left as the server wrote it.
func pagingResolve(link string, requrl string, own string) string {
	if requrl == "" || pagingSchemeRe.MatchString(link) {
		return link
	}
	from, err := url.Parse(requrl)
	if err != nil {
		return link
	}
	ref, err := url.Parse(link)
	if err != nil {
		return link
	}
	out := from.ResolveReference(ref)
	home := out.Scheme == from.Scheme && out.Host == from.Host
	if "" != from.Host && "" != own {
		home = utility.OriginOf(out.String()) == own
	}
	if home {
		out.Scheme, out.Host, out.User = "", "", nil
	}
	out.Fragment = ""
	return out.String()
}

// The request goes to the link's path and query, on its base's origin unless
// the link names another of the API's.
func pagingFollow(spec *core.Spec, next string) {
	rest := strings.TrimPrefix(next, pagingOriginRe.FindString(next))
	rest, _, _ = strings.Cut(rest, "#")
	path, rawquery, _ := strings.Cut(rest, "?")

	query := map[string]any{}
	for _, pair := range strings.Split(rawquery, "&") {
		if pair == "" {
			continue
		}
		key, val, _ := strings.Cut(pair, "=")
		query[pagingUnescape(key)] = pagingUnescape(val)
	}
	for _, key := range spec.AuthQuery {
		query[key] = spec.Query[key]
	}

	if other := utility.OriginOf(next); "" != other && other != utility.OriginOf(spec.Base) {
		spec.Base = other
	} else {
		spec.Base = pagingOriginRe.FindString(spec.Base)
	}
	spec.Prefix = ""
	spec.Path = path
	spec.Suffix = ""
	spec.Followed = true
	spec.Query = query
}

func pagingUnescape(text string) string {
	if out, err := url.QueryUnescape(text); err == nil {
		return out
	}
	return text
}

func NewPagingFeature() *PagingFeature {
	return &PagingFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "paging",
			Active:  true,
		},
	}
}

func (f *PagingFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)
}

func (f *PagingFeature) PreRequest(ctx *core.Context) {
	if !f.Active || !f.isList(ctx) {
		return
	}
	spec := ctx.Spec
	if spec == nil {
		return
	}
	if spec.Query == nil {
		spec.Query = map[string]any{}
	}

	pageParam := foptStr(f.options, "pageParam", "page")
	limitParam := foptStr(f.options, "limitParam", "limit")
	cursorParam := foptStr(f.options, "cursorParam", "cursor")

	// A per-call cursor/page from ctrl takes priority (auto-iteration).
	var paging map[string]any
	if ctx.Ctrl != nil {
		paging = ctx.Ctrl.Paging
	}

	// GraphQL paginates through operation VARIABLES, not the query string.
	// This hook runs after makeSpec, so spec.Body already holds the
	// { query, variables } envelope, and before makeFetchDef serialises it.
	if kind, _ := vs.GetProp(ctx.Point, "kind").(string); kind == "graphql" {
		f.graphqlPreRequest(ctx, paging)
		return
	}

	if cursor, has := paging["cursor"]; has && cursor != nil {
		spec.Query[cursorParam] = cursor
	} else if next, ok := paging["next"].(string); ok && !pagingForeign(ctx, next) {
		ctx.Out["paging"] = map[string]any{"origin": utility.OriginOf(spec.Base)}
		pagingFollow(spec, next)
	} else if spec.Query[pageParam] == nil {
		// A record written back by PreResult holds the page just fetched as
		// "page" and the one to fetch as "nextPage", so nextPage wins.
		if next, has := paging["nextPage"]; has && next != nil {
			spec.Query[pageParam] = next
		} else if page, has := paging["page"]; has && page != nil {
			spec.Query[pageParam] = page
		} else {
			spec.Query[pageParam] = foptInt(f.options, "startPage", 1)
		}
	}

	if f.options["limit"] != nil && spec.Query[limitParam] == nil {
		spec.Query[limitParam] = foptInt(f.options, "limit", 0)
	}
}

// Relay pagination: the cursor is the `after` variable (or whatever the
// model named it), and the page size is `first`.
func (f *PagingFeature) graphqlPreRequest(ctx *core.Context, paging map[string]any) {
	body, ok := ctx.Spec.Body.(map[string]any)
	if !ok {
		return
	}

	vars, ok := body["variables"].(map[string]any)
	if !ok {
		vars = map[string]any{}
		body["variables"] = vars
	}

	afterVar := foptStr(f.options, "afterVar", "after")
	firstVar := foptStr(f.options, "firstVar", "first")

	// Only bind variables the operation actually declares, or the server
	// rejects the document.
	declared := map[string]bool{}
	if varlist, ok := vs.GetPath(ctx.Point, []any{"graphql", "vars"}).([]any); ok {
		for _, v := range varlist {
			if name, ok := vs.GetProp(v, "name").(string); ok {
				declared[name] = true
			}
		}
	}

	if cursor, has := paging["cursor"]; has && cursor != nil && declared[afterVar] {
		vars[afterVar] = cursor
	}

	if f.options["limit"] != nil && vars[firstVar] == nil && declared[firstVar] {
		vars[firstVar] = foptInt(f.options, "limit", 0)
	}
}

func (f *PagingFeature) PreResult(ctx *core.Context) {
	if !f.Active || !f.isList(ctx) {
		return
	}
	result := ctx.Result
	if result == nil {
		return
	}

	headers := result.Headers
	body := result.Body

	paging := map[string]any{
		"hasMore": false,
	}
	f.headerNum(headers, "x-page", paging, "page")
	f.headerNum(headers, "x-total-count", paging, "totalCount")
	f.headerNum(headers, "x-next-page", paging, "nextPage")

	// Link: <...>; rel="next"
	if link, has := fheaderGet(headers, "link"); has {
		if ls, ok := link.(string); ok {
			if m := pagingLinkNextRe.FindStringSubmatch(ls); m != nil {
				paging["next"] = m[1]
			}
		}
	}

	// Set when the response states hasMore outright, rather than leaving it
	// to be inferred from the presence of a cursor.
	explicitMore := false

	// Relay connections carry the cursor in pageInfo, at the path the model
	// recorded for this op.
	page := vs.GetPath(ctx.Point, []any{"graphql", "page"})
	if pm, ok := page.(map[string]any); ok {
		if _, isMap := body.(map[string]any); isMap {
			// `connpath` locates the connection object inside the response
			// envelope (data.<field>); the cursor/more paths are relative
			// to it.
			conn := body
			if cp, ok := pm["connpath"].(string); ok && cp != "" {
				if sub := vs.GetPath(body, cp); sub != nil {
					conn = sub
				}
			}

			if cp, ok := pm["cursor"].(string); ok && cp != "" {
				if cursor := vs.GetPath(conn, cp); cursor != nil {
					paging["cursor"] = cursor
				}
			}
			if mp, ok := pm["more"].(string); ok && mp != "" {
				if more, ok := vs.GetPath(conn, mp).(bool); ok {
					paging["hasMore"] = more
					explicitMore = true
				}
			}
		}
	}

	// Body-level signals; snake_case forms are read first so camelCase wins.
	if bm, ok := body.(map[string]any); ok {
		if bm["next"] != nil {
			if !pagingIsLink(bm["next"], foptStr(f.options, "next", "auto")) {
				paging["cursor"] = bm["next"]
			} else if paging["next"] == nil {
				paging["next"] = bm["next"]
			}
		}
		if bm["next_cursor"] != nil {
			paging["cursor"] = bm["next_cursor"]
		}
		if bm["cursor"] != nil {
			paging["cursor"] = bm["cursor"]
		}
		if bm["nextCursor"] != nil {
			paging["cursor"] = bm["nextCursor"]
		}
		if paging["nextPage"] == nil {
			np := bm["nextPage"]
			if np == nil {
				np = bm["next_page"]
			}
			switch n := np.(type) {
			case float64:
				paging["nextPage"] = int(n)
			case int, string:
				paging["nextPage"] = n
			}
		}
		if hasMore, ok := bm["has_more"].(bool); ok {
			paging["hasMore"] = hasMore
			explicitMore = true
		}
		if hasMore, ok := bm["hasMore"].(bool); ok {
			paging["hasMore"] = hasMore
			explicitMore = true
		}
	}

	// A link to an origin that is not the API's is recorded, never followed,
	// and ends the walk.
	if link, ok := paging["next"].(string); ok && ctx.Spec != nil {
		own, _ := core.ToMapAny(ctx.Out["paging"])["origin"].(string)
		paging["next"] = pagingResolve(link, ctx.Spec.Url, own)
	}
	if link, ok := paging["next"].(string); ok && pagingForeign(ctx, link) {
		paging["foreign"] = link
		delete(paging, "next")
	}

	// Cursor presence only INFERS another page. When the server stated the
	// answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
	// that wins: a final page normally carries both an end cursor and
	// hasNextPage false, and inferring from the cursor there would send the
	// caller back for a page that does not exist, forever.
	if !explicitMore && paging["hasMore"] != true &&
		(paging["next"] != nil || paging["cursor"] != nil || paging["nextPage"] != nil) {
		paging["hasMore"] = true
	}

	if paging["foreign"] != nil && paging["cursor"] == nil && paging["nextPage"] == nil {
		paging["hasMore"] = false
	}

	result.Paging = paging
	f.mu.Lock()
	f.Last = paging
	f.mu.Unlock()

	if ctx.Ctrl != nil {
		// The Context shares the caller's paging map by reference, so refill
		// it in place; a fresh map on Ctrl would never reach the caller.
		if ctx.Ctrl.Paging != nil {
			for k := range ctx.Ctrl.Paging {
				delete(ctx.Ctrl.Paging, k)
			}
			for k, v := range paging {
				ctx.Ctrl.Paging[k] = v
			}
		} else {
			ctx.Ctrl.Paging = paging
		}
	}
}

func (f *PagingFeature) isList(ctx *core.Context) bool {
	opname := ""
	if ctx.Op != nil {
		opname = ctx.Op.Name
	}
	ops := foptStrList(f.options, "ops")
	if ops == nil {
		ops = []string{"list"}
	}
	for _, o := range ops {
		if o == opname {
			return true
		}
	}
	return false
}

func (f *PagingFeature) headerNum(headers map[string]any, name string,
	paging map[string]any, key string) {

	v, has := fheaderGet(headers, name)
	if !has {
		return
	}
	if s, ok := v.(string); ok {
		if n := fparseInt(s, -1); n >= 0 {
			paging[key] = n
		}
		return
	}
	switch n := v.(type) {
	case int:
		paging[key] = n
	case int64:
		paging[key] = int(n)
	case float64:
		paging[key] = int(n)
	}
}
