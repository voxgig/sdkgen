package feature

import (
	"net/url"
	"regexp"
	"slices"
	"strconv"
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

// What the next page can be asked for with, best first.
var pagingParts = []string{"cursor", "next", "nextPage"}

// The places of a next page in a body. A body with one of them, even an empty
// one, says there whether a page follows, and its counts are not read.
var pagingPlaces = []string{"next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page",
	"hasMore", "has_more"}

var pagingPages = []string{"totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page",
	"numPages", "num_pages", "pages"}

var pagingSizes = []string{"pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page",
	"limit"}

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

// A URL's path as it is written, and the pairs of its query decoded.
func pagingSplit(text string) (string, [][2]string) {
	rest := strings.TrimPrefix(text, pagingOriginRe.FindString(text))
	rest, _, _ = strings.Cut(rest, "#")
	path, rawquery, _ := strings.Cut(rest, "?")

	query := [][2]string{}
	for _, pair := range strings.Split(rawquery, "&") {
		if pair == "" {
			continue
		}
		key, val, _ := strings.Cut(pair, "=")
		query = append(query, [2]string{pagingUnescape(key), pagingUnescape(val)})
	}
	return path, query
}

// The request goes to the link's path and query, on the SDK's own origin. A
// name that the link repeats holds a list.
func pagingFollow(spec *core.Spec, next string) {
	path, pairs := pagingSplit(next)

	query := map[string]any{}
	for _, pair := range pairs {
		switch held := query[pair[0]].(type) {
		case nil:
			query[pair[0]] = pair[1]
		case []any:
			query[pair[0]] = append(held, pair[1])
		default:
			query[pair[0]] = []any{held, pair[1]}
		}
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

	next, linked := paging["next"].(string)
	linked = linked && !pagingForeign(ctx, next)
	part := ""
	for _, each := range f.order(ctx.Point) {
		if part == "" && paging[each] != nil && (each != "next" || linked) {
			part = each
		}
	}

	switch part {
	case "cursor":
		name := f.partName(ctx.Point, part)
		pagingPlace(ctx, name)[name] = paging["cursor"]
	case "next":
		ctx.Out["paging"] = map[string]any{"origin": utility.OriginOf(spec.Base)}
		pagingFollow(spec, next)
	default:
		// A record written back by PreResult holds the page just fetched as
		// "page" and the one to fetch as "nextPage", so nextPage wins.
		pageParam := f.partName(ctx.Point, "nextPage")
		if next, has := paging["nextPage"]; has && next != nil {
			pagingFill(ctx, pageParam, next)
		} else if page, has := paging["page"]; has && page != nil {
			pagingFill(ctx, pageParam, page)
		} else {
			pagingFill(ctx, pageParam, f.first(ctx.Point))
		}
	}

	if f.options["limit"] != nil {
		pagingFill(ctx, f.partName(ctx.Point, "limit"), foptInt(f.options, "limit", 0))
	}
}

// Where the model says a list on this point puts the parts of a page.
func pagingForm(point any) map[string]any {
	form, _ := vs.GetPath(point, []any{"transform", "page"}).(map[string]any)
	return form
}

// What the answer holds at a path the model writes between backticks. The last
// name can hold dots, as `@odata.nextLink` does.
func pagingAt(result *core.Result, path any) any {
	text, ok := path.(string)
	if !ok {
		return nil
	}
	var held any = map[string]any{"headers": result.Headers, "body": result.Body}
	rest := strings.ReplaceAll(text, "`", "")
	for vs.GetProp(held, rest) == nil {
		name, beneath, dotted := strings.Cut(rest, ".")
		if !dotted {
			return nil
		}
		held, rest = vs.GetProp(held, name), beneath
	}
	return vs.GetProp(held, rest)
}

// A last page often holds blank text where the others hold a cursor.
func pagingNone(val any) bool {
	text, ok := val.(string)
	return val == nil || (ok && strings.TrimSpace(text) == "")
}

// What stands for a next page. A scan that is over holds 0 there.
func pagingNext(val any) any {
	if slices.Contains([]any{0, int64(0), 0.0, "0"}, val) {
		return nil
	}
	return pagingMark(val)
}

var pagingWholeRe = regexp.MustCompile(`^[0-9]+$`)

// A whole number, or text of digits alone.
func pagingWhole(val any) (int, bool) {
	text := core.WireText(val)
	n, err := strconv.Atoi(text)
	return n, err == nil && pagingMark(val) != nil && pagingWholeRe.MatchString(text)
}

// The link a value holds. HAL writes one as an object.
func pagingLink(val any, mode string) any {
	if held, ok := val.(map[string]any); ok {
		for _, name := range []string{"href", "url", "uri"} {
			if text, ok := held[name].(string); ok && !pagingNone(text) {
				return text
			}
		}
		return nil
	}
	if next := pagingNext(val); pagingIsLink(next, mode) {
		return next
	}
	return nil
}

// A part that is none is not in the record.
func pagingSet(paging map[string]any, part string, val any) {
	if val == nil {
		delete(paging, part)
	} else {
		paging[part] = val
	}
}

// A link, a page number or a count is text or a number.
func pagingMark(val any) any {
	switch val.(type) {
	case string, int, int64, float64:
		if !pagingNone(val) {
			return val
		}
	}
	return nil
}

// Where a name travels: in the body where the route's body declares it, else
// in the query.
func pagingPlace(ctx *core.Context, name string) map[string]any {
	spec := ctx.Spec
	if !pagingInBody(ctx.Point, name) {
		return spec.Query
	}
	if spec.Body == nil {
		spec.Body = map[string]any{}
	}
	if body, ok := spec.Body.(map[string]any); ok {
		return body
	}
	return spec.Query
}

func pagingFill(ctx *core.Context, name string, val any) {
	place := pagingPlace(ctx, name)
	if val != nil && place[name] == nil {
		place[name] = val
	}
}

func pagingInBody(point any, name string) bool {
	fields, _ := vs.GetProp(point, "fields").([]any)
	return slices.Contains(fields, any(name))
}

func pagingDeclares(point any, name string) bool {
	query, _ := vs.GetPath(point, []any{"args", "query"}).([]any)
	vars, _ := vs.GetPath(point, []any{"graphql", "vars"}).([]any)
	named := func(arg any) bool {
		return vs.GetProp(arg, "name") == name || vs.GetProp(arg, "orig") == name
	}
	return pagingInBody(point, name) || slices.ContainsFunc(query, named) ||
		slices.ContainsFunc(vars, named)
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
	f.read(ctx, false)
}

// Only now are the records of a page unwrapped, and one without any ends a
// scroll.
func (f *PagingFeature) PreDone(ctx *core.Context) {
	if ctx.Result == nil || ctx.Result.Paging == nil {
		return
	}
	if list, ok := ctx.Result.Resdata.([]any); ok && len(list) == 0 {
		f.read(ctx, true)
	}
}

func (f *PagingFeature) read(ctx *core.Context, empty bool) {
	if !f.Active || !f.isList(ctx) {
		return
	}
	result := ctx.Result
	if result == nil {
		return
	}

	headers := result.Headers
	body := result.Body

	// The parts of a page the model finds in the answer. Each is read at its
	// path alone, and the others under their usual names in the body.
	form := pagingForm(ctx.Point)

	paging := map[string]any{
		"hasMore": false,
	}
	f.headerNum(headers, "x-page", paging, "page")
	pagingNum(pagingAt(result, form["total"]), paging, "totalCount")
	f.headerNum(headers, "x-total-count", paging, "totalCount")
	f.headerNum(headers, "x-next-page", paging, "nextPage")
	pagingSet(paging, "nextPage", pagingNext(paging["nextPage"]))

	// Link: <...>; rel="next"
	if link, has := fheaderGet(headers, "link"); has {
		if ls, ok := link.(string); ok {
			if m := pagingLinkNextRe.FindStringSubmatch(ls); m != nil && !pagingNone(m[1]) {
				paging["next"] = m[1]
			}
		}
	}

	// Whether another page follows, where the answer states it.
	var explicitMore any
	flag := func(val any) {
		if _, ok := val.(bool); ok {
			explicitMore = val
		}
	}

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
				pagingSet(paging, "cursor", pagingMark(vs.GetPath(conn, cp)))
			}
			if mp, ok := pm["more"].(string); ok && mp != "" {
				flag(vs.GetPath(conn, mp))
			}
		}
	}

	// A `next` is a link, the number of a page, a cursor, or whether one follows.
	mode := foptStr(f.options, "next", "auto")
	held := vs.GetProp(body, "next")
	if form["next"] != nil {
		held = pagingAt(result, form["next"])
	}
	next := f.cursor(ctx.Point, held)
	if href := pagingLink(held, mode); href != nil {
		if form["next"] != nil || paging["next"] == nil {
			paging["next"] = href
		}
	} else if n, ok := pagingWhole(next); ok && f.byNumber(ctx.Point) {
		if paging["nextPage"] == nil {
			paging["nextPage"] = n
		}
	} else if next != nil {
		paging["cursor"] = next
	}
	if form["cursor"] != nil {
		pagingSet(paging, "cursor", f.cursor(ctx.Point, pagingAt(result, form["cursor"])))
	}
	if form["more"] != nil {
		flag(pagingAt(result, form["more"]))
	} else {
		flag(held)
	}

	// Body-level signals; camelCase forms win over snake_case ones.
	if bm, ok := body.(map[string]any); ok {
		if form["cursor"] == nil {
			// Beside a next cursor, even an empty one, `cursor` names the page at hand.
			_, camel := bm["nextCursor"]
			_, snake := bm["next_cursor"]
			names := []string{"next_cursor", "nextCursor"}
			if !camel && !snake {
				names = []string{"cursor"}
			}
			for _, name := range names {
				if cursor := f.cursor(ctx.Point, bm[name]); cursor != nil {
					paging["cursor"] = cursor
				}
			}
		}
		page := pagingNext(bm["nextPage"])
		if page == nil {
			page = pagingNext(bm["next_page"])
		}
		if n, ok := page.(float64); ok {
			page = int(n)
		}
		_, whole := pagingWhole(page)
		href := pagingLink(bm["nextPage"], mode)
		if href == nil {
			href = pagingLink(bm["next_page"], mode)
		}
		if href != nil && !whole {
			if form["next"] == nil && paging["next"] == nil {
				paging["next"] = href
			}
		} else if paging["nextPage"] == nil {
			pagingSet(paging, "nextPage", page)
		}
		if form["more"] == nil {
			flag(bm["has_more"])
			flag(bm["hasMore"])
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

	// An unchanged cursor is no next one where no record came with it, or where
	// the link that was followed held it.
	if (empty || (ctx.Spec != nil && ctx.Spec.Followed)) && f.same(ctx, "cursor", paging["cursor"]) {
		delete(paging, "cursor")
	}

	// What the server states wins over what a cursor implies: a last page
	// normally carries both an end cursor and `hasNextPage: false`.
	given := paging["foreign"] != nil || slices.ContainsFunc(pagingParts, func(part string) bool {
		return paging[part] != nil
	})
	if explicitMore == true || (explicitMore == nil && (given || (!empty && f.counts(ctx, paging)))) {
		if !given {
			pagingSet(paging, "nextPage", f.pageAfter(ctx))
		}
		f.advance(ctx, paging)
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

// The walk goes on with the first part that asks for something new, else with
// the cursor of a scroll. A part that comes before it leaves the record.
func (f *PagingFeature) advance(ctx *core.Context, paging map[string]any) {
	order := f.order(ctx.Point)
	at := slices.IndexFunc(order, func(part string) bool {
		return paging[part] != nil && !f.same(ctx, part, paging[part])
	})
	if at < 0 && paging["cursor"] != nil && pagingDeclares(ctx.Point, f.partName(ctx.Point, "cursor")) {
		at = slices.Index(order, "cursor")
	}
	paging["hasMore"] = 0 <= at
	if at < 0 {
		paging["unreachable"] = true
		return
	}
	for _, part := range order[:at] {
		delete(paging, part)
	}
}

// Text or a number, and an object or a list too where the body carries it.
func (f *PagingFeature) cursor(point any, val any) any {
	if vs.IsNode(val) && !vs.IsEmpty(val) && pagingInBody(point, f.partName(point, "cursor")) {
		return val
	}
	return pagingNext(val)
}

// Whether a number in `next` is that of a page: the route takes one, and no
// cursor.
func (f *PagingFeature) byNumber(point any) bool {
	return foptStr(f.options, "next", "auto") != "cursor" &&
		pagingDeclares(point, f.partName(point, "nextPage")) &&
		!pagingDeclares(point, f.partName(point, "cursor"))
}

// The parts a route can be asked with, best first. A link holds its own
// request, and a server may ignore a name that its route does not declare.
func (f *PagingFeature) order(point any) []string {
	declared, loose := []string{}, []string{}
	for _, part := range pagingParts {
		if part == "next" || pagingDeclares(point, f.partName(point, part)) {
			declared = append(declared, part)
		} else {
			loose = append(loose, part)
		}
	}
	if vs.GetProp(point, "kind") == "graphql" {
		return slices.DeleteFunc(declared, func(part string) bool { return part != "cursor" })
	}
	return append(declared, loose...)
}

// What a route calls a part: an option's name for it, else the model's.
func (f *PagingFeature) partName(point any, part string) string {
	if part == "cursor" && vs.GetProp(point, "kind") == "graphql" {
		return foptStr(f.options, "afterVar", "after")
	}
	kind := part
	if part == "nextPage" {
		kind = "page"
	}
	param, _ := pagingForm(point)["param"].(map[string]any)
	return foptStr(f.options, kind+"Param", foptStr(param, kind, kind))
}

func (f *PagingFeature) start(point any) int {
	return foptInt(f.options, "startPage", foptInt(pagingForm(point), "start", 1))
}

// The number that asks for the first page, where the route declares one or an
// option does. Else none, as a server may refuse what it does not declare.
func (f *PagingFeature) first(point any) any {
	declares := func(part string) bool { return pagingDeclares(point, f.partName(point, part)) }
	cursor := pagingForm(point)["cursor"] != nil || declares("cursor")
	set := f.options["pageParam"] != nil || f.options["startPage"] != nil
	if declares("nextPage") || (set && !cursor) {
		return f.start(point)
	}
	return nil
}

// Whether a part holds what the request just answered was asked for with.
func (f *PagingFeature) same(ctx *core.Context, part string, val any) bool {
	if link, ok := val.(string); ok && part == "next" {
		return f.repeats(ctx, link)
	}
	asked := f.asked(ctx, part)
	return asked != nil && val != nil && core.WireText(asked) == core.WireText(val)
}

func (f *PagingFeature) asked(ctx *core.Context, part string) any {
	if ctx.Spec == nil {
		return nil
	}
	name := f.partName(ctx.Point, part)
	body, _ := ctx.Spec.Body.(map[string]any)
	if vs.GetProp(ctx.Point, "kind") == "graphql" {
		vars, _ := body["variables"].(map[string]any)
		return vars[name]
	}
	if body != nil && pagingInBody(ctx.Point, name) {
		return body[name]
	}
	return ctx.Spec.Query[name]
}

// The page after the one asked for, on a route that takes a page number.
func (f *PagingFeature) pageAfter(ctx *core.Context) any {
	if vs.GetProp(ctx.Point, "kind") == "graphql" ||
		!pagingDeclares(ctx.Point, f.partName(ctx.Point, "nextPage")) {
		return nil
	}
	asked := map[string]any{}
	pagingNum(f.asked(ctx, "nextPage"), asked, "page")
	if page, ok := asked["page"].(int); ok {
		return page + 1
	}
	return nil
}

// Whether the counts in an answer leave a page after this one: the number of
// pages, else a page's size and the total.
func (f *PagingFeature) counts(ctx *core.Context, paging map[string]any) bool {
	form := pagingForm(ctx.Point)
	held, _ := ctx.Result.Body.(map[string]any)
	after, ok := f.pageAfter(ctx).(int)
	if !ok || form["cursor"] != nil || form["next"] != nil || form["more"] != nil {
		return false
	}
	for _, name := range pagingPlaces {
		if _, has := held[name]; has {
			return false
		}
	}
	for _, name := range []string{"link", "x-next-page"} {
		if _, has := fheaderGet(ctx.Result.Headers, name); has {
			return false
		}
	}

	count := func(part string, names []string) int {
		vals := []any{pagingAt(ctx.Result, form[part])}
		if form[part] == nil {
			for _, name := range names {
				vals = append(vals, held[name])
			}
		}
		for _, val := range vals {
			if n, ok := pagingWhole(val); ok {
				return n
			}
		}
		return -1
	}
	asked := after - f.start(ctx.Point)
	if pages := count("pages", pagingPages); pages >= 0 {
		return asked < pages
	}
	size := count("size", pagingSizes)
	total, _ := paging["totalCount"].(int)
	return size > 0 && asked*size < total
}

// Whether following a link would send the request just answered once more,
// with the credential and the page size a followed link is given.
func (f *PagingFeature) repeats(ctx *core.Context, link string) bool {
	if ctx.Spec == nil || ctx.Spec.Url == "" {
		return false
	}
	limitParam := f.partName(ctx.Point, "limit")
	home, _ := core.ToMapAny(ctx.Out["paging"])["origin"].(string)
	if home == "" {
		home = utility.OriginOf(ctx.Spec.Url)
	}
	own := func(text string) []string {
		path, query := pagingSplit(text)
		if f.options["limit"] != nil && !slices.ContainsFunc(query, func(pair [2]string) bool {
			return pair[0] == limitParam
		}) {
			query = append(query, [2]string{limitParam, vs.Stringify(foptInt(f.options, "limit", 0))})
		}
		out := []string{}
		for _, pair := range query {
			if !slices.Contains(ctx.Spec.AuthQuery, pair[0]) {
				out = append(out, pair[0]+"="+pair[1])
			}
		}
		slices.Sort(out)
		origin := utility.OriginOf(text)
		if origin == "" {
			origin = home
		}
		return append(out, strings.TrimLeft(path, "/"), origin)
	}
	return slices.Equal(own(link), own(ctx.Spec.Url))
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

	if v, has := fheaderGet(headers, name); has {
		pagingNum(v, paging, key)
	}
}

func pagingNum(v any, paging map[string]any, key string) {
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
