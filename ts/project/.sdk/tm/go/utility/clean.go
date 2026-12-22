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
	"sort"
	"strconv"
	"strings"
	"sync"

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

func cleanNormKey(key string) string {
	return strings.NewReplacer("-", "", "_", "").Replace(strings.ToLower(key))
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

// Register a secret value. Idempotent; shorter than `min` is not a secret
// the SDK can mask without blanking ordinary text.
func (cfg *cleanConfig) add(value string) {
	if len(value) < cfg.min {
		return
	}
	cfg.mu.Lock()
	defer cfg.mu.Unlock()
	changed := false
	for _, form := range cleanForms(value) {
		if len(form) >= cfg.min && !cleanHas(cfg.values, form) {
			cfg.values = append(cfg.values, form)
			changed = true
		}
	}
	if changed {
		sort.SliceStable(cfg.values, func(i, j int) bool {
			return len(cfg.values[i]) > len(cfg.values[j])
		})
	}
}

func cleanAddUtil(ctx *core.Context, val any) {
	if s, ok := val.(string); ok {
		cleanConfigOf(ctx).add(s)
	}
}

// A number registers as its decimal text, the form a message quotes it in.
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
		return strconv.FormatFloat(rv.Float(), 'f', -1, 64), true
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
		if core.IsBinaryResponse(ctx.Point, ctype) {
			var text any
			if ctx.Result != nil && "" != ctx.Result.Text {
				text = ctx.Result.Text
			}
			add(ctype, false, response.Body, text)
		}
	}
	return bins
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

// One pass over one value: the registry as it stood when the pass began,
// the ancestors of the node in hand, for cutting cycles, the bodies of bytes
// the operation in hand sends and receives, and how many values the pass
// has described so far.
type cleaner struct {
	cfg       *cleanConfig
	values    []string
	seen      []uintptr
	bins      []cleanBinary
	described int
}

func newCleaner(cfg *cleanConfig) *cleaner {
	cfg.mu.RLock()
	values := append([]string(nil), cfg.values...)
	cfg.mu.RUnlock()
	return &cleaner{cfg: cfg, values: values}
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
	out := text
	for _, value := range c.values {
		if strings.Contains(out, value) {
			out = strings.ReplaceAll(out, value, c.maskValue(value))
		}
	}
	return out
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
		byname := map[string]any{}
		iter := rv.MapRange()
		for iter.Next() {
			byname[fmt.Sprint(iter.Key().Interface())] = iter.Value().Interface()
		}
		return c.plain(byname, depth)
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

	c := newCleaner(cfg)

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

// Whether a named value is a secret: by its name, or by a registered value
// it holds. Answered with clean off too: a redirect asks, not a diagnostic.
func cleanSecretUtil(ctx *core.Context, key string, val any) bool {
	cfg := cleanConfigOf(ctx)
	if cfg.sensitive(key) {
		return true
	}
	text, ok := val.(string)
	if !ok {
		return false
	}
	cfg.mu.RLock()
	defer cfg.mu.RUnlock()
	for _, value := range cfg.values {
		if strings.Contains(text, value) {
			return true
		}
	}
	return false
}
