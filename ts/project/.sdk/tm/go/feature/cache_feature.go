package feature

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"reflect"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"

	"GOMODULE/core"
	"GOMODULE/utility"
	vs "GOMODULE/utility/struct"
)

type CacheFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	secret  []byte

	// The store, its order, the total of its entries' sizes and the activity
	// tracking (mirrors the ts client._cache record) change under mu.
	mu     sync.Mutex
	store  map[string]*cacheEntry
	order  []string
	size   int
	Hit    int
	Miss   int
	Bypass int
}

type cacheEntry struct {
	expiry   int64
	scope    string
	size     int
	snapshot *cacheSnapshot
}

// The body is kept in one form: the text, where reading it gives what the
// transport's answer gave, else a copy of those values.
type cacheSnapshot struct {
	status     int
	statusText string
	headers    map[string]any
	text       *string
	url        string
	empty      bool
	valued     bool
	data       any
}

func NewCacheFeature() *CacheFeature {
	return &CacheFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "cache",
			Active:  true,
		},
	}
}

func (f *CacheFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	if !f.Active {
		return
	}

	f.store = map[string]*cacheEntry{}
	f.order = []string{}
	f.size = 0
	f.secret = make([]byte, 32)
	if _, err := rand.Read(f.secret); err != nil {
		panic(err)
	}

	inner := ctx.Utility.Fetcher

	// A request to another origin is not the API's to keep.
	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		if nil != utility.BareOf(ctx2, url, fetchdef) {
			return inner(ctx2, url, fetchdef)
		}
		return f.through(ctx2, url, fetchdef, inner)
	}
}

func (f *CacheFeature) through(ctx *core.Context, url string, fetchdef map[string]any,
	inner core.FetcherFunc) (any, error) {

	method := "GET"
	if m, ok := fetchdef["method"].(string); ok && m != "" {
		method = strings.ToUpper(m)
	}

	methods := foptStrList(f.options, "methods")
	if methods == nil {
		methods = []string{"GET"}
	}
	cacheable := false
	for _, m := range methods {
		if strings.ToUpper(m) == method {
			cacheable = true
			break
		}
	}
	if !cacheable {
		res, err := inner(ctx, url, fetchdef)
		if method != "GET" && method != "HEAD" {
			f.invalidate(url)
		}
		return res, err
	}

	// A link to a file is good for a while, and may be good once: a stored one
	// would answer the call that asks for a fresh one.
	if ctx != nil && ctx.Point["links"] != nil {
		f.mu.Lock()
		f.Bypass++
		f.mu.Unlock()
		return inner(ctx, url, fetchdef)
	}

	key := method + " " + url + " " + f.digest(ctx, fetchdef["headers"])
	now := foptNow(f.options)()

	f.mu.Lock()
	hit, ok := f.store[key]
	if ok && hit.expiry > now {
		f.Hit++
		f.mu.Unlock()
		return f.replay(hit.snapshot, hit.snapshot.body()), nil
	}
	f.drop(key)
	f.mu.Unlock()

	res, err := inner(ctx, url, fetchdef)

	ttl := int64(0)
	if err == nil && f.storable(res) {
		headers, _ := res.(map[string]any)["headers"].(map[string]any)
		ttl = cacheLifetime(headers, int64(foptInt(f.options, "ttl", 5000)))
	}

	if ttl > 0 {
		snapshot, data := f.snapshot(res)
		size := snapshot.size()
		f.mu.Lock()
		if f.sizeMax() < size {
			f.Bypass++
		} else {
			f.put(key, &cacheEntry{expiry: now + ttl, scope: cacheScope(url), size: size, snapshot: snapshot})
			f.Miss++
		}
		f.mu.Unlock()
		return f.replay(snapshot, data), nil
	}

	f.mu.Lock()
	f.Bypass++
	f.mu.Unlock()
	return res, err
}

// A header that a feature writes anew for each call is no part of the request.
func (f *CacheFeature) digest(ctx *core.Context, headers any) string {
	percall, _ := ctx.Out["percall"].([]string)
	pairs := [][2]string{}
	if hm, ok := headers.(map[string]any); ok {
		for k, v := range hm {
			if v != nil && !slices.Contains(percall, k) {
				pairs = append(pairs, [2]string{strings.ToLower(k), core.HeaderText(k, v)})
			}
		}
	} else if hm, ok := headers.(map[string]string); ok {
		for k, v := range hm {
			if !slices.Contains(percall, k) {
				pairs = append(pairs, [2]string{strings.ToLower(k), v})
			}
		}
	}
	sort.Slice(pairs, func(i, j int) bool {
		if pairs[i][0] != pairs[j][0] {
			return pairs[i][0] < pairs[j][0]
		}
		return pairs[i][1] < pairs[j][1]
	})
	mac := hmac.New(sha256.New, f.secret)
	for _, p := range pairs {
		mac.Write([]byte(p[0] + ":" + p[1] + "\n"))
	}
	return hex.EncodeToString(mac.Sum(nil))
}

func (f *CacheFeature) invalidate(url string) {
	path := cacheScope(url)
	collection := cacheParent(path)
	f.mu.Lock()
	defer f.mu.Unlock()
	for key, entry := range f.store {
		if cacheUnder(entry.scope, path) || entry.scope == collection {
			f.drop(key)
		}
	}
}

// put and drop run under mu.
func (f *CacheFeature) put(key string, entry *cacheEntry) {
	f.drop(key)
	max := foptInt(f.options, "max", 256)
	for len(f.order) > 0 && (len(f.store) >= max || f.sizeMax() < f.size+entry.size) {
		f.drop(f.order[0])
	}
	f.store[key] = entry
	f.order = append(f.order, key)
	f.size += entry.size
}

func (f *CacheFeature) drop(key string) {
	entry, ok := f.store[key]
	if !ok {
		return
	}
	delete(f.store, key)
	f.size -= entry.size
	for i, k := range f.order {
		if k == key {
			f.order = append(f.order[:i], f.order[i+1:]...)
			break
		}
	}
}

// The configured ttl capped by the response's Cache-Control; zero when the
// response may not be stored.
func cacheLifetime(headers map[string]any, ttl int64) int64 {
	control := ""
	for k, v := range headers {
		if strings.ToLower(k) == "cache-control" {
			control = strings.ToLower(fmt.Sprint(v))
		}
	}
	life := ttl
	for _, part := range strings.Split(control, ",") {
		directive := strings.TrimSpace(part)
		switch directive {
		case "no-store", "private", "no-cache":
			return 0
		}
		if strings.HasPrefix(directive, "max-age") {
			value := strings.TrimSpace(strings.TrimPrefix(directive, "max-age"))
			if strings.HasPrefix(value, "=") {
				value = strings.Trim(strings.TrimSpace(value[1:]), "\"")
				if secs, err := strconv.ParseInt(value, 10, 64); err == nil && secs >= 0 && secs*1000 < life {
					life = secs * 1000
				}
			}
		}
	}
	return life
}

func cacheScope(url string) string {
	if i := strings.IndexAny(url, "?#"); i >= 0 {
		url = url[:i]
	}
	return strings.TrimRight(url, "/")
}

func cacheParent(scope string) string {
	root := 0
	if scheme := strings.Index(scope, "://"); scheme >= 0 {
		root = strings.Index(scope[scheme+3:], "/")
		if root < 0 {
			return scope
		}
		root += scheme + 3
	}
	cut := strings.LastIndex(scope, "/")
	if cut < root {
		cut = root
	}
	return scope[:cut]
}

func cacheUnder(scope string, prefix string) bool {
	return scope == prefix || strings.HasPrefix(scope, prefix+"/")
}

// A body the transport could not read as JSON passes through, for the operation to report.
// A body that declares another type than JSON, or is too long, passes by unread.
// An answer that says when to ask again is none for the request that does.
func (f *CacheFeature) storable(res any) bool {
	status, ok := fresStatus(res)
	rm, _ := res.(map[string]any)
	unreadable, _ := rm["unreadable"].(bool)
	text, _ := rm["body"].(string)
	return ok && status >= 200 && status < 300 && !unreadable &&
		(202 != status || "" == core.HeaderValue(rm["headers"], "retry-after")) &&
		len(text) <= f.sizeMax() && f.json(rm)
}

func (f *CacheFeature) json(rm map[string]any) bool {
	headers, _ := rm["headers"].(map[string]any)
	for key, val := range headers {
		if strings.EqualFold("content-type", key) {
			media, _ := val.(string)
			return "" == media || utility.IsJSONMedia(media)
		}
	}
	return true
}

// No text where the store may hold no entry.
func (f *CacheFeature) sizeMax() int {
	if foptInt(f.options, "max", 256) < 1 {
		return -1
	}
	return foptInt(foptMap(f.options, "size"), "max", 33554432)
}

// snapshot is what the store keeps of a response, and the body of this answer.
func (f *CacheFeature) snapshot(res any) (*cacheSnapshot, any) {
	rm, _ := res.(map[string]any)

	snap := &cacheSnapshot{headers: map[string]any{}, empty: !core.HasBody(rm)}

	if status, ok := fresStatus(res); ok {
		snap.status = status
	}
	if st, ok := rm["statusText"].(string); ok {
		snap.statusText = st
	}
	snap.url, _ = rm["url"].(string)
	if headers, ok := rm["headers"].(map[string]any); ok {
		for k, v := range headers {
			snap.headers[strings.ToLower(k)] = v
		}
	}

	var given any
	unread := utility.UnreadText(rm)
	if jf, ok := rm["json"].(func() any); ok && !snap.empty {
		given = jf()
	} else {
		utility.CancelBody(rm)
	}
	if text, ok := rm["body"].(string); ok {
		snap.text = &text
		if unread {
			return snap, given
		}
		if data := snap.body(); reflect.DeepEqual(data, given) {
			return snap, data
		}
	}
	snap.valued, snap.data = true, vs.Clone(given)

	return snap, snap.body()
}

// A body of one answer's own.
func (s *cacheSnapshot) body() any {
	if s.valued {
		return vs.Clone(s.data)
	}
	var data any
	_ = json.Unmarshal(utility.JSONBytes([]byte(*s.text)), &data)
	return data
}

func (s *cacheSnapshot) size() int {
	size := 0
	if s.text != nil {
		size = len(*s.text)
	}
	if s.valued {
		size += len(vs.Jsonify(s.data, map[string]any{"indent": 0}))
	}
	return size
}

// replay builds a fresh transport-shaped response so the body stays
// re-readable for every consumer. Its body is the text the transport read, or
// bytes when it read none, so a replay offers no text the original did not.
func (f *CacheFeature) replay(snap *cacheSnapshot, data any) map[string]any {
	headers := map[string]any{}
	for k, v := range snap.headers {
		headers[k] = v
	}
	var body any = []byte("not-used")
	if snap.text != nil {
		body = *snap.text
	} else if snap.empty {
		body = nil
	}
	out := map[string]any{
		"status":     snap.status,
		"statusText": snap.statusText,
		"body":       body,
		"json":       (func() any)(func() any { return data }),
		"headers":    headers,
	}
	if "" != snap.url {
		out["url"] = snap.url
	}
	return out
}
