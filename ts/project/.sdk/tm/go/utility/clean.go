package utility

import (
	"bytes"
	"encoding"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"reflect"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"unicode/utf16"
	"unicode/utf8"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// Everything that leaves the pipeline passes through clean: the error, the
// explain record, the serialised context, and whatever a feature emits. A
// registered secret VALUE (and its encoded forms) is replaced wherever it
// appears in a string; a value under a sensitive KEY name is masked whatever
// it holds. Inside the pipeline data stays raw for the hooks that add to it.

const cleanMaxDepth = 32
const cleanCircular = "[circular]"

// The key of what stands in for a body of bytes; its value is the kind.
const cleanBinaryKey = "binary$"

// The letters that escape a character in a JSON string, and what each says.
const cleanEscapes = `"\/bfnrt`
const cleanControls = "\"\\/\b\f\n\r\t"

// An escape that can hide what a JSON string says from a search of the text.
var cleanEscaped = regexp.MustCompile(`\\["/u\\]`)

// An escape that the end of a text cuts short.
var cleanCut = regexp.MustCompile(`(?i)\\(u[0-9a-f]{0,3})?$`)

// Where a URL begins, its scheme in any case: as it stands, percent-encoded
// or in base64.
var cleanURLStart = regexp.MustCompile(
	`^(?i:https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl))`)

const cleanLongestStart = len("https%3A%2F%2F")

// The search of a text for held links stays linear while no link holds
// more URLs than this.
const cleanMostURLs = 8

// How many JSON strings deep a text is searched: each doubles the backslashes
// of what it holds.
const cleanMaxNest = 8

// The derived clean block makeOptions builds, shared by every context of a
// client. Unlike the ts reference it is appended to from any goroutine
// (prepareAuth registers per request), so the registry is locked.
type cleanConfig struct {
	active bool
	keys   []string
	mask   string
	hint   int
	min    int

	mu     sync.RWMutex
	values []string
}

// The links that a call holds, in every form each travels in: the URLs
// sorted, each with the place of the longest other that it begins with, and
// the ones that name no host, which are told by standing alone.
type cleanLinks struct {
	urls  []string
	inner []int
	alone map[string]bool
}

// A map or a list, told from another by where it stands.
type cleanNode struct {
	at   uintptr
	size int
}

// What stands in a text from one place to another, and what to write there.
type cleanSpan struct {
	from  int
	to    int
	clear string
}

// What a snapshot has no data form for (a function, a channel).
type cleanDrop struct{}

// A plain error whose message was cleaned; the cause stays reachable by
// Unwrap, the way ctx does on the SDK error, and never by a printer.
type cleanedError struct {
	msg   string
	cause error
}

func (e *cleanedError) Error() string { return e.msg }
func (e *cleanedError) Unwrap() error { return e.cause }

var cleanSeparators = strings.NewReplacer("-", "", "_", "")

func cleanNormKey(key string) string {
	return cleanSeparators.Replace(strings.ToLower(key))
}

// The strings a list setting holds; anything else holds none.
func cleanValues(raw any) []string {
	out := []string{}
	switch v := raw.(type) {
	case []string:
		return append(out, v...)
	case []any:
		for _, item := range v {
			if s, ok := item.(string); ok {
				out = append(out, s)
			}
		}
	}
	return out
}

func cleanKeys(raw any) []string {
	out := []string{}
	for _, k := range cleanValues(raw) {
		if nk := cleanNormKey(k); nk != "" {
			out = append(out, nk)
		}
	}
	return out
}

// A count is a whole number, not below zero; anything else is the default.
func cleanCount(val any, dflt int) int {
	var n float64
	switch v := val.(type) {
	case json.Number:
		f, err := v.Float64()
		if err != nil {
			return dflt
		}
		n = f
	default:
		rv := reflect.ValueOf(val)
		switch rv.Kind() {
		case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
			n = float64(rv.Int())
		case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
			n = float64(rv.Uint())
		case reflect.Float32, reflect.Float64:
			n = rv.Float()
		default:
			return dflt
		}
	}
	if math.IsNaN(n) || math.IsInf(n, 0) || n != math.Trunc(n) || n < 0 {
		return dflt
	}
	return int(n)
}

var cleanSettings = []string{"active", "keys", "values", "mask", "hint", "min"}

// Each clean setting's default: the table's where the spec holds a type, else the spec's.
func cleanDefaults() map[string]any {
	out := map[string]any{}
	for _, key := range cleanSettings {
		if entry := core.OPTION["clean."+key]; nil != entry && nil != entry.Default {
			out[key] = vs.Clone(entry.Default)
		} else {
			out[key] = core.OptionWalk(core.OPTSPEC, core.OptionPath("clean."+key))
		}
	}
	return out
}

func makeCleanConfig(cleanopts map[string]any) *cleanConfig {
	cfg := &cleanConfig{
		active: true,
		keys:   cleanKeys(cleanopts["keys"]),
		values: []string{},
		mask:   "[redacted]",
		hint:   cleanCount(cleanopts["hint"], 0),
		min:    cleanCount(cleanopts["min"], 4),
	}
	if active, ok := cleanopts["active"].(bool); ok && !active {
		cfg.active = false
	}
	if mask, ok := cleanopts["mask"].(string); ok {
		cfg.mask = mask
	}
	if cfg.min < 1 {
		cfg.min = 1
	}
	return cfg
}

// The registry makeOptions builds; a context without one (makeError is
// reached with a bare one) still masks by the defaults.
func cleanConfigOf(ctx *core.Context) *cleanConfig {
	if ctx != nil {
		if cfg, ok := ctx.CleanCfg.(*cleanConfig); ok {
			return cfg
		}
	}
	return makeCleanConfig(cleanDefaults())
}

// encodeURIComponent, byte for byte: the query form of a credential.
func cleanPercent(s string) string {
	const keep = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if strings.IndexByte(keep, c) >= 0 {
			b.WriteByte(c)
		} else {
			b.WriteString(fmt.Sprintf("%%%02X", c))
		}
	}
	return b.String()
}

func cleanJSONEscape(s string) string {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(s); err != nil {
		return ""
	}
	out := strings.TrimSpace(buf.String())
	if len(out) < 2 {
		return ""
	}
	return out[1 : len(out)-1]
}

// The encoded forms a value travels in: Basic and Bearer both carry base64,
// a query credential is percent-encoded, and a JSON dump escapes it.
func cleanForms(value string) []string {
	out := []string{value}
	add := func(s string) {
		if s != "" && !cleanHas(out, s) {
			out = append(out, s)
		}
	}
	add(base64.StdEncoding.EncodeToString([]byte(value)))
	add(cleanPercent(value))
	add(cleanJSONEscape(value))
	return out
}

func cleanHas(list []string, s string) bool {
	for _, item := range list {
		if item == s {
			return true
		}
	}
	return false
}

// Longest first, so a prefix of one value cannot break another.
func longestFirst(values []string) []string {
	sort.SliceStable(values, func(i, j int) bool { return len(values[i]) > len(values[j]) })
	return values
}

// Register a secret value. Idempotent; shorter than `min` is not a secret
// the SDK can mask without blanking ordinary text.
func cleanRegister(values []string, min int, value string) []string {
	if len(value) < min {
		return values
	}
	held := len(values)
	for _, form := range cleanForms(value) {
		if len(form) >= min && !cleanHas(values, form) {
			values = append(values, form)
		}
	}
	if held < len(values) {
		longestFirst(values)
	}
	return values
}

func (cfg *cleanConfig) add(value string) {
	cfg.mu.Lock()
	defer cfg.mu.Unlock()
	cfg.values = cleanRegister(cfg.values, cfg.min, value)
}

func cleanAddUtil(ctx *core.Context, val any) {
	if s, ok := val.(string); ok {
		cleanConfigOf(ctx).add(s)
	}
}

// For a value that is a secret of this call alone, which ends with it: a
// client that kept each would hold and search more with every download. The
// list is made anew, since an attempt under a timeout has a copy of Out.
func cleanAddCallUtil(ctx *core.Context, val any) {
	if nil == ctx || nil == ctx.Out {
		cleanAddUtil(ctx, val)
		return
	}
	if s, ok := val.(string); ok {
		own, _ := ctx.Out["clean"].([]string)
		ctx.Out["clean"] = cleanRegister(append([]string(nil), own...), cleanConfigOf(ctx).min, s)
	}
}

// A number registers as its text on the wire, the form a message quotes it in.
func cleanScalarText(val any) (string, bool) {
	switch v := val.(type) {
	case string:
		return v, true
	case json.Number:
		return v.String(), true
	case bool:
		return "", false
	}
	rv := reflect.ValueOf(val)
	switch rv.Kind() {
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return strconv.FormatInt(rv.Int(), 10), true
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		return strconv.FormatUint(rv.Uint(), 10), true
	case reflect.Float32, reflect.Float64:
		return core.WireText(val), true
	}
	return "", false
}

// Every scalar under a sensitive name, at any depth and of any shape: a
// credential mistyped as a map or a number is still a credential, and the
// validation that rejects it can quote it.
func (cfg *cleanConfig) addSensitive(val any, under bool, depth int, seen []uintptr) {
	if val == nil || cleanMaxDepth <= depth {
		return
	}
	if s, ok := cleanScalarText(val); ok {
		if under {
			cfg.add(s)
		}
		return
	}
	rv := reflect.ValueOf(val)
	switch rv.Kind() {
	case reflect.Map, reflect.Slice:
		if rv.IsNil() {
			return
		}
		id := rv.Pointer()
		for _, s := range seen {
			if s == id {
				return
			}
		}
		seen = append(seen, id)
	case reflect.Array:
	default:
		return
	}
	if rv.Kind() == reflect.Map {
		iter := rv.MapRange()
		for iter.Next() {
			k := fmt.Sprint(iter.Key().Interface())
			cfg.addSensitive(iter.Value().Interface(), under || cfg.sensitive(k), depth+1, seen)
		}
		return
	}
	for i := 0; i < rv.Len(); i++ {
		cfg.addSensitive(rv.Index(i).Interface(), under, depth+1, seen)
	}
}

func cleanAddSensitive(ctx *core.Context, val any) {
	cleanConfigOf(ctx).addSensitive(val, false, 0, nil)
}

// A live body of this call that is bytes, and its type. A response read as
// text does not say how many bytes it was, so it is not sized.
type cleanBinary struct {
	live  []any
	media string
	sized bool
}

// The request body of a point the model marks binary, and a response body
// that is bytes. A string shorter than the registry accepts is not told from
// ordinary text.
func cleanBinaryOf(ctx *core.Context, cfg *cleanConfig) []cleanBinary {
	bins := []cleanBinary{}
	if ctx == nil {
		return bins
	}
	add := func(media string, sized bool, bodies ...any) {
		bin := cleanBinary{media: media, sized: sized}
		for _, body := range bodies {
			text, isText := body.(string)
			if body != nil && (!isText || cfg.min <= len(text)) {
				bin.live = append(bin.live, body)
			}
		}
		if 0 < len(bin.live) {
			bins = append(bins, bin)
		}
	}
	if isRawRequest(ctx.Point) && true == vs.GetPath(ctx.Point, []any{"body", "binary"}) {
		var sent any
		if ctx.Spec != nil {
			sent = ctx.Spec.Body
		}
		media, _ := vs.GetPath(ctx.Point, []any{"body", "media"}).(string)
		raw, lifted := ctx.Sources[rawBodyKey]
		if !lifted {
			raw = ctx.Reqdata[rawBodyKey]
		}
		var data any
		if src, ok := core.AsSource(raw); ok {
			data = src.Data
		}
		add(media, true, sent, raw, data)
	}
	// An encoded multipart body, and a form body that carries a file.
	if kind := vs.GetPath(ctx.Point, []any{"body", "kind"}); "multipart" == kind ||
		("form" == kind && 0 < len(binaryNames(ctx.Point))) {
		var sent any
		var headers any
		if ctx.Spec != nil {
			sent, headers = ctx.Spec.Body, ctx.Spec.Headers
		}
		add(core.HeaderValue(headers, "content-type"), true, sent)
	}
	if response := ctx.Response; response != nil {
		ctype := core.HeaderValue(response.Headers, "content-type")
		if untakenLink(ctx) || core.IsBinaryResponse(ctx.Point, ctype) {
			var text any
			if ctx.Result != nil && "" != ctx.Result.Text {
				text = ctx.Result.Text
			}
			add(ctype, false, response.Body, text)
		}
	}
	return bins
}

// What a link states for itself is a secret of its call once the link is taken, so
// the text of the answer that holds the link is not shown before.
func untakenLink(ctx *core.Context) bool {
	return nil != ctx.Ctrl && nil != ctx.Ctrl.Transfer && nil != ctx.Ctrl.Transfer.Answered &&
		nil != ctx.Result && nil == ctx.Result.Body
}

// The live body is the same object, or for a string an equal one. A slice
// has no ==, so it is the same when it shares its start and its length.
func (bin cleanBinary) is(val any) bool {
	text, isText := val.(string)
	for _, live := range bin.live {
		if isText {
			if body, ok := live.(string); ok && body == text {
				return true
			}
			continue
		}
		lv, rv := reflect.ValueOf(live), reflect.ValueOf(val)
		if lv.Type() != rv.Type() {
			continue
		}
		switch rv.Kind() {
		case reflect.Slice:
			if lv.Pointer() == rv.Pointer() && lv.Len() == rv.Len() {
				return true
			}
		case reflect.Chan, reflect.Func, reflect.Map, reflect.Ptr, reflect.UnsafePointer:
			if lv.Pointer() == rv.Pointer() {
				return true
			}
		}
	}
	return false
}

// One pass over one value: the client's registry as it stood when the pass
// began and what this call alone masks beside it, the ancestors of the node in
// hand, for cutting cycles, the bodies of bytes the operation in hand sends
// and receives, and how many values the pass has described so far.
type cleaner struct {
	cfg       *cleanConfig
	values    []string
	links     *cleanLinks
	seen      []uintptr
	bins      []cleanBinary
	described int
}

func newCleaner(ctx *core.Context, cfg *cleanConfig) *cleaner {
	cfg.mu.RLock()
	values := append([]string(nil), cfg.values...)
	cfg.mu.RUnlock()
	if nil != ctx {
		if own, _ := ctx.Out["clean"].([]string); 0 < len(own) {
			values = longestFirst(append(values, own...))
		}
	}
	return &cleaner{cfg: cfg, values: values, links: callLinks(ctx, cfg.min)}
}

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
func callLinks(ctx *core.Context, min int) *cleanLinks {
	if nil == ctx || nil == ctx.Entity {
		return nil
	}
	if links, held := ctx.Links.(*cleanLinks); held {
		return links
	}
	entity := core.ToMapAny(core.ToMapAny(ctx.Config["entity"])[ctx.Entity.GetName()])
	paths, _ := entity["links"].([]any)
	if nil == paths {
		return nil
	}

	met, held, alone := map[string]bool{}, map[string]bool{}, map[string]bool{}
	add := func(val any) {
		link, _ := val.(string)
		if met[link] || len(link) < min || !strings.ContainsAny(link, "/?") {
			return
		}
		met[link] = true
		for _, form := range cleanForms(link) {
			if startsURL(form) && len(urlStarts(form)) <= cleanMostURLs {
				held[form] = true
			} else {
				alone[form] = true
			}
		}
	}

	fields := [][]string{}
	for _, item := range paths {
		path := fmt.Sprint(item)
		if name, header := strings.CutPrefix(path, "header:"); !header {
			fields = append(fields, strings.Split(path, "."))
		} else if nil != ctx.Response {
			add(core.HeaderValue(ctx.Response.Headers, name))
		}
	}

	// Records can hold each other, so each is walked once.
	walked := map[cleanNode]bool{}
	var walk func(node any)
	walk = func(node any) {
		if ref, ok := node.(*vs.ListRef[any]); ok && nil != ref {
			node = ref.List
		}
		rv := reflect.ValueOf(node)
		if reflect.Map != rv.Kind() && reflect.Slice != rv.Kind() {
			return
		}
		at := cleanNode{rv.Pointer(), rv.Len()}
		if walked[at] {
			return
		}
		walked[at] = true
		if reflect.Slice == rv.Kind() {
			switch rv.Type().Elem().Kind() {
			case reflect.Interface, reflect.Map, reflect.Slice:
				for i := 0; i < rv.Len(); i++ {
					walk(rv.Index(i).Interface())
				}
			}
			return
		}
		record := cleanByName(node)
		for _, path := range fields {
			var val any = record
			for _, name := range path {
				val = cleanByName(val)[name]
			}
			add(val)
		}
		for _, sub := range record {
			walk(sub)
		}
	}

	// An answer already read has its text on the response before a result is made.
	text, body := "", any(nil)
	if response := ctx.Response; nil != response &&
		!core.IsBinaryResponse(ctx.Point, core.HeaderValue(response.Headers, "content-type")) {
		text, _ = response.Body.(string)
	}
	walk(cleanHeld(ctx.Entity, ctx.Data))
	walk(ctx.Reqdata)
	if result := ctx.Result; nil != result {
		body = result.Body
		if "" != result.Text {
			text = result.Text
		}
		walk(body)
		records, many := result.Resdata.([]any)
		if !many {
			records = []any{result.Resdata}
		}
		for _, record := range records {
			walk(cleanHeld(record, record))
		}
	}
	// An event stream, or an answer that did not parse, has its fields there alone.
	if nil == body || nil != core.ToMapAny(body)[rawBodyKey] {
		names := map[string]bool{}
		for _, path := range fields {
			names[path[len(path)-1]] = true
		}
		for _, link := range fieldTexts(text, names) {
			add(link)
		}
	}

	if 0 == len(held)+len(alone) {
		return nil
	}
	return sortLinks(held, alone)
}

// CallLinks is what callLinks gives, for the Links of a copy of the call: work
// that can outlive the call must not walk records its caller may change.
func CallLinks(ctx *core.Context) any {
	return callLinks(ctx, cleanConfigOf(ctx).min)
}

// The record an entity holds. Data() would copy it, and fire a hook that can
// clean in its turn.
func cleanHeld(val any, fallback any) any {
	if entity, ok := val.(interface{ HeldData() any }); ok {
		return entity.HeldData()
	}
	return fallback
}

// A map of any type by its names; nil for what is no map.
func cleanByName(val any) map[string]any {
	if named, ok := val.(map[string]any); ok {
		return named
	}
	rv := reflect.ValueOf(val)
	if reflect.Map != rv.Kind() {
		return nil
	}
	named := make(map[string]any, rv.Len())
	for iter := rv.MapRange(); iter.Next(); {
		named[fmt.Sprint(iter.Key().Interface())] = iter.Value().Interface()
	}
	return named
}

// In order, what one URL begins with stands before it, so the nearest before
// it that it begins with is the longest.
func sortLinks(held map[string]bool, alone map[string]bool) *cleanLinks {
	links := &cleanLinks{urls: make([]string, 0, len(held)), alone: alone}
	for url := range held {
		links.urls = append(links.urls, url)
	}
	sort.Strings(links.urls)
	for i, url := range links.urls {
		at := i - 1
		for 0 <= at && !strings.HasPrefix(url, links.urls[at]) {
			at = links.inner[at]
		}
		links.inner = append(links.inner, at)
	}
	return links
}

// The longest URL held that a text begins with, or "". Where the last in order
// that is not after the text is no such URL, each that is one begins it too.
func (links *cleanLinks) linkAt(text string) string {
	at := sort.Search(len(links.urls), func(i int) bool { return text < links.urls[i] }) - 1
	if at < 0 {
		return ""
	}
	last, same := links.urls[at], 0
	for same < len(last) && same < len(text) && last[same] == text[same] {
		same++
	}
	for 0 <= at && same < len(links.urls[at]) {
		at = links.inner[at]
	}
	if at < 0 {
		return ""
	}
	return links.urls[at]
}

func (c *cleaner) maskValue(value string) string {
	if 0 < c.cfg.hint {
		runes := []rune(value)
		if len(runes) > 2*c.cfg.hint {
			return c.cfg.mask + string(runes[len(runes)-c.cfg.hint:])
		}
	}
	return c.cfg.mask
}

func (c *cleaner) cleanString(text string) string {
	return c.cleanNested(text, 0)
}

func (c *cleaner) cleanNested(text string, nest int) string {
	if nil != c.links && c.links.alone[text] {
		return c.maskValue(text)
	}
	spans := c.fieldSpans(text, nest)
	if nil != c.links {
		spans = append(spans, c.linkSpans(text)...)
	}
	out := c.maskSpans(text, spans)
	for _, value := range c.values {
		if strings.Contains(out, value) {
			out = strings.ReplaceAll(out, value, c.maskValue(value))
		}
	}
	return out
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
func (c *cleaner) maskSpans(text string, spans []cleanSpan) string {
	if 0 == len(spans) {
		return text
	}

	for _, value := range c.values {
		for from := strings.Index(text, value); -1 < from; {
			to := from + len(value)
			spans = append(spans, cleanSpan{from, to, c.maskValue(value)})
			if from = strings.Index(text[to:], value); -1 < from {
				from += to
			}
		}
	}

	sort.SliceStable(spans, func(i, j int) bool {
		if spans[i].from == spans[j].from {
			return spans[j].to < spans[i].to
		}
		return spans[i].from < spans[j].from
	})
	var out strings.Builder
	last := cleanSpan{}
	for _, span := range spans {
		if last.to <= span.from {
			out.WriteString(last.clear)
			out.WriteString(text[last.to:span.from])
			last = span
		} else if last.to < span.to {
			last = cleanSpan{last.from, span.to, c.cfg.mask}
		}
	}
	return out.String() + last.clear + text[last.to:]
}

// The letters a URL can begin with are compared here, since regexp takes far
// longer to search a text for a pattern in any case.
func urlStarts(text string) []int {
	starts := []int{}
	for at := 0; at+1 < len(text); at++ {
		switch string([]byte{text[at] | ' ', text[at+1] | ' '}) {
		case "ht", "ah", "af", "sh", "sf":
			if startsURL(text[at:]) {
				starts = append(starts, at)
			}
		}
	}
	return starts
}

func (c *cleaner) linkSpans(text string) []cleanSpan {
	spans := []cleanSpan{}
	for _, at := range urlStarts(text) {
		if link := c.links.linkAt(text[at:]); "" != link {
			spans = append(spans, cleanSpan{at, at + len(link), c.maskValue(link)})
		}
	}
	return spans
}

func startsURL(text string) bool {
	return cleanURLStart.MatchString(text[:min(len(text), cleanLongestStart)])
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
func (c *cleaner) fieldSpans(text string, nest int) []cleanSpan {
	spans := []cleanSpan{}
	named := map[string]bool{}
	masked := [2]int{}
	reading, next := 0, 0
	for at := nextQuote(text, 0); -1 < at; at = nextQuote(text, max(at+1, next-1)) {
		next = stringEnd(text, at)
		token := text[at:next]
		if from := fieldValue(text, next); masked[reading] <= from {
			secret, known := named[token]
			if !known {
				name, whole := unquote(token)
				secret = whole && c.sensitiveKey(name)
				named[token] = secret
			}
			if secret {
				to := valueEnd(text, from)
				masked[reading] = to
				if value := text[from:to]; "" != value && "null" != value {
					clear := c.cfg.mask
					if held, whole := unquote(value); whole {
						clear = c.maskValue(held)
					}
					spans = append(spans, cleanSpan{from, to, quote(clear)})
				}
			}
		}
		if cleanEscaped.MatchString(token) {
			if held, whole := unquoteCut(token); whole {
				clear := c.cfg.mask
				if nest < cleanMaxNest {
					clear = c.cleanNested(held, nest+1)
				}
				if held != clear {
					spans = append(spans, cleanSpan{at, next, quote(clear)})
				}
			}
		}
		if nil != c.links {
			if link := between(token); c.links.alone[link] {
				spans = append(spans, cleanSpan{at + 1, at + 1 + len(link), c.maskValue(link)})
			}
		}
		reading = 1 - reading
	}
	return spans
}

func nextQuote(text string, from int) int {
	if from < len(text) {
		if at := strings.IndexByte(text[from:], '"'); -1 < at {
			return from + at
		}
	}
	return -1
}

// Where the value of a JSON field begins, for a name that ends at `end`; -1
// where no value follows it.
func fieldValue(text string, end int) int {
	if colon := pastSpace(text, end); colon < len(text) && ':' == text[colon] {
		return pastSpace(text, colon+1)
	}
	return -1
}

// What a text states, as JSON does, for each field of these names, however it
// spells them.
func fieldTexts(text string, names map[string]bool) []string {
	out := []string{}
	next := 0
	for at := nextQuote(text, 0); -1 < at; at = nextQuote(text, max(at+1, next-1)) {
		next = stringEnd(text, at)
		from := fieldValue(text, next)
		if from < 0 || len(text) <= from || '"' != text[from] {
			continue
		}
		if name, whole := unquote(text[at:next]); whole && names[name] {
			if held, whole := unquoteCut(text[from:stringEnd(text, from)]); whole {
				out = append(out, held)
			}
		}
	}
	return out
}

func pastSpace(text string, at int) int {
	for at < len(text) && text[at] <= ' ' {
		at++
	}
	return at
}

// Past the JSON string that begins at `at`.
func stringEnd(text string, at int) int {
	for i := at + 1; i < len(text); i++ {
		if '\\' == text[i] {
			i++
		} else if '"' == text[i] {
			return i + 1
		}
	}
	return len(text)
}

// Past the JSON value that begins at `at`, a list or a map whole.
func valueEnd(text string, at int) int {
	depth := 0
	for i := at; i < len(text); i++ {
		switch c := text[i]; {
		case '"' == c:
			i = stringEnd(text, i) - 1
			if 0 == depth {
				return i + 1
			}
		case '{' == c || '[' == c:
			depth++
		case '}' == c || ']' == c:
			if 0 == depth {
				return i
			}
			if depth--; 0 == depth {
				return i + 1
			}
		case 0 == depth && (',' == c || c <= ' '):
			return i
		}
	}
	return len(text)
}

// What a JSON string says; false where the text is no whole one. By hand, as
// encoding/json reads half of a surrogate pair as U+FFFD: here it stays, as
// the bytes UTF-8 would give it, so that quote can write it back.
func unquote(token string) (string, bool) {
	if len(token) < 2 || '"' != token[0] || '"' != token[len(token)-1] {
		return "", false
	}
	body := token[1 : len(token)-1]
	if strings.IndexByte(body, '\\') < 0 {
		return body, true
	}
	out := make([]byte, 0, len(body))
	for i := 0; i < len(body); i++ {
		if body[i] < ' ' || '"' == body[i] {
			return "", false
		}
		if '\\' != body[i] {
			out = append(out, body[i])
			continue
		}
		if i++; len(body) <= i {
			return "", false
		}
		if at := strings.IndexByte(cleanEscapes, body[i]); -1 < at {
			out = append(out, cleanControls[at])
			continue
		}
		code, coded := escapedCode(body[i:])
		if !coded {
			return "", false
		}
		i += 4
		if rest := body[i+1:]; strings.HasPrefix(rest, `\`) {
			low, coded := escapedCode(rest[1:])
			if pair := utf16.DecodeRune(code, low); coded && utf8.RuneError != pair {
				code = pair
				i += 6
			}
		}
		if utf16.IsSurrogate(code) {
			out = append(out, 0xED, 0x80|byte(code>>6)&0x3F, 0x80|byte(code)&0x3F)
		} else {
			out = utf8.AppendRune(out, code)
		}
	}
	return string(out), true
}

// The code that `u` and its digits stand for, where a text begins with them.
func escapedCode(text string) (rune, bool) {
	if len(text) < 5 || 'u' != text[0] {
		return 0, false
	}
	code, err := strconv.ParseUint(text[1:5], 16, 32)
	return rune(code), nil == err
}

// A JSON string as JSON.stringify writes it: encoding/json escapes more.
func quote(text string) string {
	out := []byte{'"'}
	for i := 0; i < len(text); i++ {
		c := text[i]
		if at := strings.IndexByte(cleanControls, c); -1 < at && '/' != c {
			out = append(out, '\\', cleanEscapes[at])
		} else if c < ' ' {
			out = fmt.Appendf(out, `\u%04x`, c)
		} else if 0xED == c && i+2 < len(text) && 0xA0 == text[i+1]&0xE0 {
			out = fmt.Appendf(out, `\u%04x`, 0xD000|int(text[i+1]&0x3F)<<6|int(text[i+2]&0x3F))
			i += 2
		} else {
			out = append(out, c)
		}
	}
	return string(append(out, '"'))
}

// What stands between a string's quotes, the last of which a cut text lacks.
func between(token string) string {
	if 1 < len(token) {
		return strings.TrimSuffix(token[1:], `"`)
	}
	return ""
}

// As unquote, for a string that may run past the end of its text.
func unquoteCut(token string) (string, bool) {
	for _, whole := range []string{token, token + `"`, cleanCut.ReplaceAllString(token, "") + `"`} {
		if held, ok := unquote(whole); ok {
			return held, true
		}
	}
	return "", false
}

func (cfg *cleanConfig) sensitive(key string) bool {
	nk := cleanNormKey(key)
	for _, k := range cfg.keys {
		if strings.Contains(nk, k) {
			return true
		}
	}
	return false
}

// AddKey masks every value under a name like key, as clean.keys does: the
// hmac feature names its signature header this way.
func (cfg *cleanConfig) AddKey(key string) {
	cfg.keys = append(cfg.keys, cleanNormKey(key))
}

func (c *cleaner) sensitiveKey(key string) bool {
	return c.cfg.sensitive(key)
}

// Bytes are described, never copied (ADR-006): the kind, and the size and
// media type where they are known. A string is bytes only as a live body of
// the call; a reader is not read, since it reads once.
func (c *cleaner) describe(val any) map[string]any {
	var bin *cleanBinary
	for i := range c.bins {
		if c.bins[i].is(val) {
			bin = &c.bins[i]
			break
		}
	}
	var desc map[string]any

	if text, ok := val.(string); ok {
		if bin != nil {
			desc = map[string]any{cleanBinaryKey: "bytes"}
			if bin.sized {
				desc["size"] = len(text)
			}
		}
	} else {
		rv := reflect.ValueOf(val)
		switch rv.Kind() {
		case reflect.Chan, reflect.Func, reflect.Map, reflect.Ptr, reflect.Slice:
			if rv.IsNil() {
				return nil
			}
		}
		switch val.(type) {
		case io.Reader:
			desc = map[string]any{cleanBinaryKey: "stream"}
		case json.Marshaler, encoding.TextMarshaler:
			// A type that states its own form is data, and left to it.
		default:
			if reflect.Slice == rv.Kind() && reflect.Uint8 == rv.Type().Elem().Kind() {
				desc = map[string]any{cleanBinaryKey: "bytes", "size": rv.Len()}
			}
		}
	}

	if desc == nil {
		return nil
	}
	if bin != nil && "" != bin.media {
		desc["type"] = bin.media
	}
	c.described++
	return desc
}

// A plain-data copy of what is about to leave: the SDK's own types become
// their records, a json.Marshaler is honoured (the go spelling of toJSON),
// functions and channels are dropped, cycles are cut, and no live object is
// shared with the copy - masking the copy must never mask the pipeline's own
// spec.
func (c *cleaner) snapshot(val any, key string, haskey bool, depth int) any {
	if val == nil {
		return nil
	}

	sensitive := haskey && c.sensitiveKey(key)

	switch v := val.(type) {
	case string:
		if sensitive {
			return c.maskValue(v)
		}
		if desc := c.describe(v); desc != nil {
			return desc
		}
		return c.cleanString(v)
	case bool, int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64,
		float32, float64, json.Number:
		if sensitive {
			return c.cfg.mask
		}
		return v
	}

	if sensitive {
		return c.cfg.mask
	}

	if cleanMaxDepth <= depth {
		return cleanCircular
	}

	if desc := c.describe(val); desc != nil {
		return desc
	}

	rv := reflect.ValueOf(val)
	switch rv.Kind() {
	case reflect.Map, reflect.Ptr, reflect.Slice:
		if rv.IsNil() {
			return nil
		}
		id := rv.Pointer()
		for _, seen := range c.seen {
			if seen == id {
				return cleanCircular
			}
		}
		c.seen = append(c.seen, id)
		defer func() { c.seen = c.seen[:len(c.seen)-1] }()
	case reflect.Func, reflect.Chan, reflect.UnsafePointer:
		return cleanDrop{}
	}

	switch v := val.(type) {
	case map[string]any:
		return c.plain(v, depth)
	case []any:
		return c.list(v, depth)
	case *vs.ListRef[any]:
		return c.list(v.List, depth)
	case *core.Context:
		return c.plain(v.Record(), depth)
	case *core.ProjectNameError:
		return c.plain(v.Record(), depth)
	case error:
		return map[string]any{"message": c.cleanString(v.Error())}
	case *core.Spec:
		return c.plain(cleanSpecRecord(v), depth)
	case *core.Result:
		return c.plain(cleanResultRecord(v), depth)
	case *core.Response:
		return c.plain(map[string]any{
			"status": v.Status, "statusText": v.StatusText, "headers": v.Headers,
			"body": v.Body, "err": v.Err,
		}, depth)
	case *core.Operation:
		return c.plain(map[string]any{
			"entity": v.Entity, "name": v.Name, "input": v.Input,
			"points": v.Points, "alias": v.Alias,
		}, depth)
	case *core.Control:
		return c.plain(map[string]any{
			"throw": v.Throw, "err": v.Err, "explain": v.Explain,
			"actor": v.Actor, "paging": v.Paging, "transfer": v.Transfer,
		}, depth)
	case core.Entity:
		// Data() fires the GetData hook, and a hook that logs would come
		// straight back here; the name is all an entity says of itself.
		return map[string]any{"name": v.GetName()}
	case json.Marshaler:
		return c.roundtrip(val, key, haskey, depth)
	}

	switch rv.Kind() {
	case reflect.Ptr:
		return c.snapshot(rv.Elem().Interface(), key, haskey, depth+1)
	case reflect.Map:
		return c.plain(cleanByName(val), depth)
	case reflect.Slice, reflect.Array:
		out := make([]any, 0, rv.Len())
		for i := 0; i < rv.Len(); i++ {
			out = append(out, c.item(rv.Index(i).Interface(), depth))
		}
		return out
	case reflect.Struct:
		// encoding/json writes bytes as base64, so a struct found to hold
		// bytes or a stream leaves by its exported fields instead.
		described := c.described
		if fields := c.plain(cleanFields(rv), depth); described != c.described {
			return fields
		}
		return c.roundtrip(val, key, haskey, depth)
	}

	return val
}

// The exported fields of a struct under the names encoding/json gives them.
// An embedded struct's fields are its parent's, whose own win a clash.
func cleanFields(rv reflect.Value) map[string]any {
	out := map[string]any{}
	rt := rv.Type()
	for i := 0; i < rt.NumField(); i++ {
		field, fv := rt.Field(i), rv.Field(i)
		name, opts, listed := strings.Cut(field.Tag.Get("json"), ",")
		if field.Anonymous && "" == name {
			for reflect.Ptr == fv.Kind() && !fv.IsNil() {
				fv = fv.Elem()
			}
			if reflect.Struct == fv.Kind() {
				for k, v := range cleanFields(fv) {
					if _, own := out[k]; !own {
						out[k] = v
					}
				}
				continue
			}
		}
		if !field.IsExported() || ("-" == name && !listed) {
			continue
		}
		if "" == name {
			name = field.Name
		}
		if strings.Contains(","+opts+",", ",omitempty,") && cleanEmpty(fv) {
			continue
		}
		out[name] = fv.Interface()
	}
	return out
}

// What encoding/json's omitempty leaves out.
func cleanEmpty(rv reflect.Value) bool {
	switch rv.Kind() {
	case reflect.Array, reflect.Map, reflect.Slice, reflect.String:
		return 0 == rv.Len()
	case reflect.Struct:
		return false
	}
	return rv.IsZero()
}

// A struct leaves as encoding/json would write it, then reads back as plain
// data for the walk; one that cannot be encoded leaves as its printed form,
// value-redacted.
func (c *cleaner) roundtrip(val any, key string, haskey bool, depth int) any {
	raw, err := json.Marshal(val)
	if err != nil {
		return c.cleanString(fmt.Sprintf("%v", val))
	}
	var plain any
	if err := json.Unmarshal(raw, &plain); err != nil {
		return c.cleanString(string(raw))
	}
	return c.snapshot(plain, key, haskey, depth+1)
}

// Keys in sorted order, so the counter a masked name takes does not depend
// on map iteration.
func (c *cleaner) plain(m map[string]any, depth int) map[string]any {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	out := make(map[string]any, len(m))
	for _, k := range keys {
		if s := c.snapshot(m[k], k, true, depth+1); (cleanDrop{}) != s {
			out[c.cleanName(out, k)] = s
		}
	}
	return out
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
func (c *cleaner) cleanName(out map[string]any, key string) string {
	name := c.cleanString(key)
	if _, taken := out[name]; name == key || !taken {
		return name
	}
	i := 1
	for {
		cand := name + "#" + strconv.Itoa(i)
		if _, taken := out[cand]; !taken {
			return cand
		}
		i++
	}
}

func (c *cleaner) list(l []any, depth int) []any {
	out := make([]any, 0, len(l))
	for _, v := range l {
		out = append(out, c.item(v, depth))
	}
	return out
}

func (c *cleaner) item(v any, depth int) any {
	s := c.snapshot(v, "", false, depth+1)
	if (cleanDrop{}) == s {
		return nil
	}
	return s
}

func cleanSpecRecord(s *core.Spec) map[string]any {
	return map[string]any{
		"parts": s.Parts, "headers": s.Headers, "alias": s.Alias,
		"base": s.Base, "prefix": s.Prefix, "suffix": s.Suffix,
		"params": s.Params, "query": s.Query, "step": s.Step,
		"method": s.Method, "body": s.Body, "url": s.Url, "path": s.Path,
	}
}

func cleanResultRecord(r *core.Result) map[string]any {
	return map[string]any{
		"ok": r.Ok, "status": r.Status, "statusText": r.StatusText,
		"headers": r.Headers, "body": r.Body, "text": r.Text, "err": r.Err,
		"resdata": r.Resdata, "resmatch": r.Resmatch,
		"paging": r.Paging, "streaming": r.Streaming,
	}
}

// Clean a value on its way out. A string is redacted; the SDK error is
// redacted IN PLACE (it is about to be returned, and its identity matters to
// the caller); anything else comes back as a masked plain-data copy.
func cleanUtil(ctx *core.Context, val any) any {
	cfg := cleanConfigOf(ctx)

	if !cfg.active {
		return val
	}

	c := newCleaner(ctx, cfg)

	if text, ok := val.(string); ok {
		return c.cleanString(text)
	}

	c.bins = cleanBinaryOf(ctx, cfg)

	switch v := val.(type) {
	case *core.ProjectNameError:
		if v == nil {
			return v
		}
		v.Msg = c.cleanString(v.Msg)
		v.Code = c.cleanString(v.Code)
		v.Result = c.item(v.Result, 0)
		v.Spec = c.item(v.Spec, 0)
		if nil != v.Resume {
			v.Resume, _ = c.item(v.Resume, 0).(map[string]any)
		}
		return v
	case error:
		return &cleanedError{msg: c.cleanString(v.Error()), cause: v}
	}

	return c.item(val, -1)
}

// Whether a named value is a secret: by its name, or since clean would mask
// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
func cleanSecretUtil(ctx *core.Context, key string, val any) bool {
	cfg := cleanConfigOf(ctx)
	if cfg.sensitive(key) {
		return true
	}
	text, ok := val.(string)
	return ok && text != newCleaner(ctx, cfg).cleanString(text)
}
