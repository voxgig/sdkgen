import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target, gomodule } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'clean_test.' + target.ext }, () =>
    Content(render(gomodule, model.const.Name, auth, cleanSkips(model))))
})


function render(gomodule: string, Name: string, auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  return `package sdktest

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"reflect"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"testing"
	"unicode"

	sdk "${gomodule}"
	"${gomodule}/core"
)

// Generated: the credential's wire placement is fixed when the SDK is built.
var cleanAuth = struct {
	suppressed bool
	where      string
	name       string
	basic      bool
}{${auth.suppressed}, ${JSON.stringify(auth.where)}, ${JSON.stringify(auth.name)}, ${auth.basic}}

var cleanCanary = map[string]string{
	"credential": "CANARY-APIKEY-k9x2m7q4p1",
	"secret":     "CANARY-SECRET-w3e8r5t2y6",
	"header":     "CANARY-HEADER-z1x4c7v0b3",
	"value":      "CANARY-VALUE-n5m8b2v9c4",
	"config":     "CANARY-CONFIG-h6j3k8l2m5",
}

const cleanMask = "[redacted]"

// Every form a canary can travel in.
var cleanForms = func() []string {
	out := []string{}
	for _, k := range []string{"credential", "secret", "header", "value", "config"} {
		v := cleanCanary[k]
		out = append(out, v, base64.StdEncoding.EncodeToString([]byte(v)), url.QueryEscape(v))
	}
	for _, record := range cleanRecords {
		v := record[1]
		out = append(out, v, base64.StdEncoding.EncodeToString([]byte(v)), url.QueryEscape(v))
	}
	return append(out, base64.StdEncoding.EncodeToString(
		[]byte(cleanCanary["credential"]+":"+cleanCanary["secret"])))
}()

// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
var cleanRecords = func() [][2]string {
	filled := credential(cleanCanary["credential"], cleanCanary["secret"])
	ids := []string{}
	for id, entry := range core.OPTION {
		if entry.Active && entry.Secret && nil == walk(filled, settingPath(id)) {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	out := [][2]string{}
	for i, id := range ids {
		word := strings.Map(func(r rune) rune {
			if r < 128 && (unicode.IsLetter(r) || unicode.IsDigit(r)) {
				return r
			}
			return -1
		}, id)
		out = append(out, [2]string{id, "CANARY-RECORD" + strconv.Itoa(i) + "-" + word + "-q7w3e1"})
	}
	return out
}()

// The marker a body of bytes carries.
const cleanContent = "CANARY-CONTENT-b7n3v9x1c5"

// The marker a response of bytes carries, as the default transport hands
// the body on: read into text.
const cleanResponseMark = "CANARY-RESPONSE-k2m8q4w6z0"

// A secret that the SDK is never told of, which only its field's name gives away.
const cleanField = "CANARY-FIELD-h4g7j2k9l1"

// A reader whose state is exported: what a walk into it would copy.
type cleanOpenReader struct {
	Data []byte
	At   int
}

func (r *cleanOpenReader) Read(p []byte) (int, error) {
	if len(r.Data) <= r.At {
		return 0, io.EOF
	}
	n := copy(p, r.Data[r.At:])
	r.At += n
	return n, nil
}

// A caller's own record: encoding/json would write its bytes as base64.
type cleanHolder struct {
	Label  string    \`json:"label"\`
	Image  []byte    \`json:"image,omitempty"\`
	Source io.Reader \`json:"source"\`
}

// Every value this SDK accepts as a raw body.
var cleanCarriers = []struct {
	name   string
	reader bool
	make   func() any
}{
	{"[]byte", false, func() any { return []byte(cleanContent) }},
	{"string", false, func() any { return cleanContent }},
	{"io.Reader", true, func() any { return strings.NewReader(cleanContent) }},
	{"io.Reader:open", true, func() any { return &cleanOpenReader{Data: []byte(cleanContent)} }},
}

// The forms bytes travel in once copied: the text, a list of byte values as
// encoding/json and the fmt verbs print one, hex, base64.
func cleanBytesForms(marker string) [][2]string {
	decimal, hexed := []string{}, []string{}
	for _, b := range []byte(marker) {
		decimal = append(decimal, strconv.Itoa(int(b)))
		hexed = append(hexed, fmt.Sprintf("%#x", b))
	}
	return [][2]string{
		{"text", marker},
		{"byte values", strings.Join(decimal, ",")},
		{"byte values in hex", strings.Join(hexed, ",")},
		{"hex", hex.EncodeToString([]byte(marker))},
		{"base64", base64.StdEncoding.EncodeToString([]byte(marker))},
	}
}

var cleanContentForms = cleanBytesForms(cleanContent)

var cleanResponseForms = cleanBytesForms(cleanResponseMark)

var cleanFieldForms = cleanBytesForms(cleanField)

type cleanSink struct {
	name string
	text string
}

// Header maps keep the caller's spelling; the assertion should not care.
func cleanHeader(m any, name string) any {
	hm, _ := m.(map[string]any)
	for k, v := range hm {
		if strings.EqualFold(k, name) {
			return v
		}
	}
	return nil
}

func cleanLeaks(text string) []string {
	found := []string{}
	for _, f := range cleanForms {
		if strings.Contains(text, f) {
			found = append(found, f)
		}
	}
	return found
}

// A printed list separates its values with a comma, a space or both.
func cleanContentLeaks(text string, forms [][2]string) []string {
	flat := strings.Join(strings.FieldsFunc(text, func(r rune) bool {
		return ',' == r || unicode.IsSpace(r)
	}), ",")
	found := []string{}
	for _, form := range forms {
		if strings.Contains(flat, form[1]) {
			found = append(found, form[0])
		}
	}
	return found
}

// The default prints and the JSON form of a value: what a log line, a panic
// message or a structured logger would carry.
// Every string a value holds, unexported fields included, as a debugger shows them.
func cleanDump(v reflect.Value, depth int) string {
	if !v.IsValid() || 12 < depth {
		return ""
	}
	parts := []string{}
	switch v.Kind() {
	case reflect.String:
		return v.String()
	case reflect.Ptr, reflect.Interface:
		return cleanDump(v.Elem(), depth+1)
	case reflect.Map:
		for _, k := range v.MapKeys() {
			parts = append(parts, cleanDump(k, depth+1)+"="+cleanDump(v.MapIndex(k), depth+1))
		}
	case reflect.Slice, reflect.Array:
		for i := 0; i < v.Len(); i++ {
			parts = append(parts, cleanDump(v.Index(i), depth+1))
		}
	case reflect.Struct:
		for i := 0; i < v.NumField(); i++ {
			parts = append(parts, cleanDump(v.Field(i), depth+1))
		}
	}
	return "{" + strings.Join(parts, " ") + "}"
}

func cleanSurfaces(name string, val any) []cleanSink {
	out := []cleanSink{}
	if raw, err := json.Marshal(val); err == nil {
		out = append(out, cleanSink{name + ":json", string(raw)})
	}
	out = append(out,
		cleanSink{name + ":v", fmt.Sprintf("%v", val)},
		cleanSink{name + ":+v", fmt.Sprintf("%+v", val)},
		cleanSink{name + ":#v", fmt.Sprintf("%#v", val)},
	)
	if err, ok := val.(error); ok {
		out = append(out, cleanSink{name + ":message", err.Error()})
	}
	return out
}

// Captures the serialised context from inside the pipeline: what a hook
// author would hand to a logger.
type cleanCapture struct {
	sdk.BaseFeature
	sinks *[]cleanSink
}

func newCleanCapture(sinks *[]cleanSink) *cleanCapture {
	return &cleanCapture{
		BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "capture", Active: true},
		sinks:       sinks,
	}
}

func (f *cleanCapture) take(name string, ctx *sdk.Context) {
	*f.sinks = append(*f.sinks, cleanSurfaces(name, ctx)...)
}

func (f *cleanCapture) PreRequest(ctx *sdk.Context)  { f.take("ctx@PreRequest", ctx) }
func (f *cleanCapture) PreResponse(ctx *sdk.Context) { f.take("ctx@PreResponse", ctx) }

// The SDK's own error as a hook reads it, which an observability feature logs.
func (f *cleanCapture) PreUnexpected(ctx *sdk.Context) {
	f.take("ctx@PreUnexpected", ctx)
	if ctx.Ctrl == nil {
		return
	}
	if sdkerr, ok := ctx.Ctrl.Err.(*sdk.${Name}Error); ok {
		*f.sinks = append(*f.sinks, cleanSurfaces("ctrl.err@PreUnexpected", sdkerr)...)
	}
}

// Captures the request data as a hook would log it, cleaned: where a reader
// stays once the spec holds the bytes read from it.
type cleanDataCapture struct {
	sdk.BaseFeature
	sinks *[]cleanSink
	seen  map[string]any
}

func newCleanDataCapture(sinks *[]cleanSink) *cleanDataCapture {
	return &cleanDataCapture{
		BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "datacapture", Active: true},
		sinks:       sinks,
		seen:        map[string]any{},
	}
}

func (f *cleanDataCapture) take(name string, ctx *sdk.Context) {
	cleaned := ctx.Utility.Clean(ctx, ctx.Reqdata)
	f.seen[name] = cleaned
	*f.sinks = append(*f.sinks, cleanSurfaces("reqdata@"+name, cleaned)...)
}

func (f *cleanDataCapture) PreSpec(ctx *sdk.Context)     { f.take("PreSpec", ctx) }
func (f *cleanDataCapture) PreRequest(ctx *sdk.Context)  { f.take("PreRequest", ctx) }
func (f *cleanDataCapture) PreResponse(ctx *sdk.Context) { f.take("PreResponse", ctx) }

// A slog handler that keeps every record, attributes included.
type cleanLogHandler struct {
	name  string
	sinks *[]cleanSink
	attrs []slog.Attr
}

func (h *cleanLogHandler) Enabled(context.Context, slog.Level) bool { return true }

func (h *cleanLogHandler) Handle(_ context.Context, r slog.Record) error {
	rec := map[string]any{"msg": r.Message}
	for _, a := range h.attrs {
		rec[a.Key] = a.Value.Any()
	}
	r.Attrs(func(a slog.Attr) bool {
		rec[a.Key] = a.Value.Any()
		return true
	})
	*h.sinks = append(*h.sinks,
		cleanSurfaces(h.name+"."+strings.ToLower(r.Level.String()), rec)...)
	return nil
}

func (h *cleanLogHandler) WithAttrs(attrs []slog.Attr) slog.Handler {
	return &cleanLogHandler{
		name:  h.name,
		sinks: h.sinks,
		attrs: append(append([]slog.Attr{}, h.attrs...), attrs...),
	}
}

func (h *cleanLogHandler) WithGroup(string) slog.Handler { return h }

type cleanScenario struct {
	name    string
	respond func(url string, fetchdef map[string]any) (any, error)
}

func cleanResponse(status int, data any, headers map[string]any) map[string]any {
	h := map[string]any{"content-type": "application/json"}
	for k, v := range headers {
		h[k] = v
	}
	statusText := "OK"
	if status >= 400 {
		statusText = "ERR"
	}
	raw, _ := json.Marshal(data)
	return map[string]any{
		"status":     status,
		"statusText": statusText,
		"headers":    h,
		"json":       (func() any)(func() any { return data }),
		"body":       string(raw),
	}
}

// A response under the type it declares, as the default transport hands one
// on: read into text, and marked where it did not read as JSON.
func cleanTextScenario(name string, status int, ctype string, text string) cleanScenario {
	statusText := "OK"
	if status >= 400 {
		statusText = "ERR"
	}
	return cleanScenario{name, func(string, map[string]any) (any, error) {
		var data any
		unreadable := nil != json.Unmarshal([]byte(text), &data)
		return map[string]any{
			"status":     status,
			"statusText": statusText,
			"headers":    map[string]any{"content-type": ctype},
			"json":       (func() any)(func() any { return data }),
			"body":       text,
			"unreadable": unreadable,
		}, nil
	}}
}

func cleanBytesScenario(status int, ctype string) cleanScenario {
	return cleanTextScenario("bytes", status, ctype, cleanResponseMark)
}

var cleanScenarios = []cleanScenario{
	{"ok", func(string, map[string]any) (any, error) {
		return cleanResponse(200, map[string]any{"id": "i1", "name": "n1"},
			map[string]any{"x-session-token": "RESP-TOKEN-a1b2c3d4e5"}), nil
	}},
	{"notfound", func(string, map[string]any) (any, error) {
		return cleanResponse(404, map[string]any{"error": "no such record"}, nil), nil
	}},
	{"server", func(string, map[string]any) (any, error) {
		return cleanResponse(500, map[string]any{"error": "boom"}, nil), nil
	}},
	{"transport", func(url string, _ map[string]any) (any, error) {
		return nil, fmt.Errorf("socket hang up (URL was: %q)", url)
	}},
	// The SDK's own error, its code quoting a registered value.
	{"coded", func(string, map[string]any) (any, error) {
		return nil, core.New${Name}Error("denied_"+cleanCanary["credential"], "coded failure", nil)
	}},
	{"notjson", func(string, map[string]any) (any, error) {
		return map[string]any{
			"status":     200,
			"statusText": "OK",
			"headers":    map[string]any{},
			"json":       (func() any)(func() any { return nil }),
			"body":       "<html>",
		}, nil
	}},
}

// Offline, as every generated suite is: test mode resolves a required server
// variable to test-<name>, and with the test feature off the scenario's own
// transport answers.
func cleanOffline(opts map[string]any) map[string]any {
	if fhHasFeature("test") {
		feature := map[string]any{}
		for k, v := range core.ToMapAny(opts["feature"]) {
			feature[k] = v
		}
		test := map[string]any{"active": false}
		for k, v := range core.ToMapAny(feature["test"]) {
			test[k] = v
		}
		feature["test"] = test
		opts["feature"] = feature
	}
	opts["test"] = map[string]any{"active": true}
	return opts
}

// A client the sweep cannot build leaves nothing swept: a harness error, not
// a leak, which cleanHarness reports instead of letting the panic end the run.
type cleanHarnessError struct{ cause any }

func cleanNew(opts map[string]any) *sdk.${Name}SDK {
	defer func() {
		if r := recover(); r != nil {
			panic(cleanHarnessError{r})
		}
	}()
	client, err := extendedClient(cleanOffline(opts))
	if err != nil {
		panic(err)
	}
	return client
}

func cleanHarness(t *testing.T) {
	if r := recover(); r != nil {
		if h, ok := r.(cleanHarnessError); ok {
			t.Fatalf("clean harness: the client could not be constructed, so nothing was swept: %v",
				h.cause)
		}
		panic(r)
	}
}

// The options the client's set binds, its credential's first.
var cleanKeys = setIds(setOf(nil))

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
var cleanValues = func() []any {
	if 0 < len(cleanKeys) {
		return []any{cleanCanary["value"]}
	}
	return []any{cleanCanary["value"], cleanCanary["credential"]}
}()

// A signing scheme places no credential in the request: its signature is
// written on the transport's own copy, which no diagnostic reads.
var cleanSigns = func() bool {
	client := cleanNew(credential(cleanCanary["credential"], cleanCanary["secret"]))
	name, _ := core.ToMapAny(atHome(client.Options())["auth"])["scheme"].(string)
	sets, _ := client.GetRootCtx().Config["sets"].([]any)
	for _, s := range sets {
		set := core.ToMapAny(s)
		if name != set["name"] {
			continue
		}
		for _, scheme := range core.SetSchemes(set) {
			if "hmac" != scheme["kind"] {
				return false
			}
		}
		return true
	}
	return false
}()

func cleanMakeSdk(scenario cleanScenario, sinks *[]cleanSink, cleanopts map[string]any,
	extra ...any) *sdk.${Name}SDK {
	return cleanNew(cleanOptions(scenario, sinks, cleanopts, extra...))
}

func cleanOptions(scenario cleanScenario, sinks *[]cleanSink, cleanopts map[string]any,
	extra ...any) map[string]any {
	capture := func(name string) func(map[string]any) {
		return func(rec map[string]any) {
			*sinks = append(*sinks, cleanSurfaces(name, rec)...)
		}
	}

	feature := map[string]any{}
	if fhHasFeature("log") {
		feature["log"] = map[string]any{
			"active": true,
			"logger": slog.New(&cleanLogHandler{name: "log", sinks: sinks}),
		}
	}
	if fhHasFeature("debug") {
		feature["debug"] = map[string]any{"active": true, "trace": true, "sink": capture("debug")}
	}
	if fhHasFeature("audit") {
		feature["audit"] = map[string]any{"active": true, "sink": capture("audit")}
	}
	if fhHasFeature("telemetry") {
		feature["telemetry"] = map[string]any{"active": true, "exporter": capture("telemetry")}
	}
	if fhHasFeature("cost") {
		feature["cost"] = map[string]any{"active": true, "sink": capture("cost")}
	}
	if fhHasFeature("metrics") {
		feature["metrics"] = map[string]any{"active": true}
	}
	if fhHasFeature("clienttrack") {
		feature["clienttrack"] = map[string]any{"active": true}
	}

	clean := map[string]any{"values": cleanValues}
	for k, v := range cleanopts {
		clean[k] = v
	}

	opts := credential(cleanCanary["credential"], cleanCanary["secret"])
	for _, record := range cleanRecords {
		place(opts, settingPath(record[0]), record[1])
	}
	opts["headers"] = map[string]any{"X-Custom-Token": cleanCanary["header"]}
	opts["clean"] = clean
	opts["feature"] = feature
	opts["extend"] = append([]any{newCleanCapture(sinks)}, extra...)
	opts["utility"] = map[string]any{
		"fetcher": sdk.FetcherFunc(func(_ *sdk.Context, url string, fetchdef map[string]any) (any, error) {
			return scenario.respond(url, fetchdef)
		}),
	}
	return opts
}

// One operation this SDK can perform: the client method returning the
// entity, the op method on it, and the match it completes with.
type cleanOp struct {
	accessor string
	method   string
	match    map[string]any
}

func cleanEntity(client *sdk.${Name}SDK, accessor string) reflect.Value {
	return reflect.ValueOf(client).MethodByName(accessor).
		Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
}

func cleanInvoke(entity reflect.Value, op cleanOp, ctrl map[string]any) (any, error) {
	match := map[string]any{}
	for k, v := range op.match {
		match[k] = v
	}
	rets := entity.MethodByName(op.method).Call([]reflect.Value{
		reflect.ValueOf(match),
		reflect.ValueOf(ctrl),
	})
	var err error
	if e, ok := rets[1].Interface().(error); ok {
		err = e
	}
	return rets[0].Interface(), err
}

// Every path parameter an op's points declare, filled in.
func cleanFilled(client *sdk.${Name}SDK, entity string, method string) map[string]any {
	filled := map[string]any{}
	opdef := core.ToMapAny(core.ToMapAny(core.ToMapAny(core.ToMapAny(
		client.GetRootCtx().Config["entity"])[entity])["op"])[strings.ToLower(method)])
	points, _ := opdef["points"].([]any)
	for _, point := range points {
		params, _ := core.ToMapAny(core.ToMapAny(point)["args"])["params"].([]any)
		for _, p := range params {
			if name, ok := core.ToMapAny(p)["name"].(string); ok {
				filled[name] = "p1"
			}
		}
	}
	return filled
}

// An entity accessor is a client method taking one options map and
// returning something that answers GetName().
func cleanAccessors(probe *sdk.${Name}SDK) []string {
	ct := reflect.TypeOf(probe)
	mapType := reflect.TypeOf(map[string]any{})

	accessors := []string{}
	for i := 0; i < ct.NumMethod(); i++ {
		m := ct.Method(i)
		if m.Type.NumIn() != 2 || m.Type.NumOut() != 1 || m.Type.In(1) != mapType {
			continue
		}
		ent := cleanEntity(probe, m.Name)
		if !ent.IsValid() || (ent.Kind() == reflect.Ptr && ent.IsNil()) {
			continue
		}
		gn := ent.MethodByName("GetName")
		if !gn.IsValid() || gn.Type().NumIn() != 0 || gn.Type().NumOut() != 1 ||
			gn.Type().Out(0).Kind() != reflect.String {
			continue
		}
		accessors = append(accessors, m.Name)
	}
	sort.Strings(accessors)
	return accessors
}

// The first operation that completes against a plain 200: with no
// arguments, else with every path parameter its points declare filled in.
// With data asked for, the first whose answer the SDK reads.
func cleanUsableOp(data bool) (cleanOp, bool) {
	plain := func() *sdk.${Name}SDK {
		opts := credential(cleanCanary["credential"])
		opts["utility"] = map[string]any{
			"fetcher": sdk.FetcherFunc(func(*sdk.Context, string, map[string]any) (any, error) {
				return cleanResponse(200, map[string]any{"id": "i1"}, nil), nil
			}),
		}
		return cleanNew(opts)
	}

	probe := plain()

	for _, accessor := range cleanAccessors(probe) {
		for _, method := range []string{"List", "Load", "Create", "Update", "Patch", "Remove"} {
			om := cleanEntity(probe, accessor).MethodByName(method)
			if !om.IsValid() || om.Type().NumIn() != 2 || om.Type().NumOut() != 2 {
				continue
			}
			name := cleanEntity(probe, accessor).MethodByName("GetName").
				Call(nil)[0].String()
			if data && cleanRawAnswers[name+"."+strings.ToLower(method)] {
				continue
			}
			for _, match := range []map[string]any{{}, cleanFilled(probe, name, method)} {
				op := cleanOp{accessor: accessor, method: method, match: match}
				if _, err := cleanInvoke(cleanEntity(plain(), accessor), op, map[string]any{}); err == nil {
					return op, true
				}
			}
		}
	}
	return cleanOp{}, false
}

// The first operation with a point that is wanted, with all that a call on
// that point needs filled in and its action named; and that point.
func cleanPointOp(wanted func(point map[string]any, opname string) bool) (cleanOp, map[string]any, bool) {
	probe := cleanNew(credential(cleanCanary["credential"]))
	entities := core.ToMapAny(probe.GetRootCtx().Config["entity"])

	for _, accessor := range cleanAccessors(probe) {
		entity := cleanEntity(probe, accessor)
		name := entity.MethodByName("GetName").Call(nil)[0].String()
		opdefs := core.ToMapAny(core.ToMapAny(entities[name])["op"])
		opnames := []string{}
		for opname := range opdefs {
			opnames = append(opnames, opname)
		}
		sort.Strings(opnames)

		for _, opname := range opnames {
			if "" == opname {
				continue
			}
			method := strings.ToUpper(opname[:1]) + opname[1:]
			if !entity.MethodByName(method).IsValid() {
				continue
			}
			points, _ := core.ToMapAny(opdefs[opname])["points"].([]any)
			for _, p := range points {
				point := core.ToMapAny(p)
				if !wanted(point, opname) {
					continue
				}
				match := cleanCallArgs(point)
				if action := core.ToMapAny(point["select"])["$action"]; action != nil {
					match["$action"] = action
				}
				return cleanOp{accessor: accessor, method: method, match: match}, point, true
			}
		}
	}
	return cleanOp{}, nil, false
}

// A write that sends a raw body the model marks binary; and the media type the
// point declares.
func cleanBinaryOp() (cleanOp, string, bool) {
	writes := map[string]bool{"create": true, "patch": true, "update": true}
	op, point, found := cleanPointOp(func(point map[string]any, opname string) bool {
		body := core.ToMapAny(point["body"])
		return writes[opname] && "raw" == body["kind"] && true == body["binary"]
	})
	media, _ := core.ToMapAny(point["body"])["media"].(string)
	return op, media, found
}

// One whose answer hands out a link to a file.
func cleanLinkOp() (cleanOp, map[string]any, bool) {
	return cleanPointOp(func(point map[string]any, _ string) bool {
		_, hands := point["links"].([]any)
		return hands
	})
}

func cleanWithBody(op cleanOp, body any) cleanOp {
	match := map[string]any{"$body": body}
	for k, v := range op.match {
		match[k] = v
	}
	return cleanOp{accessor: op.accessor, method: op.method, match: match}
}

func cleanDrive(client *sdk.${Name}SDK, op cleanOp, ctrl map[string]any, sinks *[]cleanSink) error {
	// A caller may keep the record it passed rather than read ctrl["explain"].
	held, _ := ctrl["explain"].(map[string]any)
	entity := cleanEntity(client, op.accessor)
	out, err := cleanInvoke(entity, op, ctrl)
	if err != nil {
		*sinks = append(*sinks, cleanSurfaces("error", err)...)
	}
	if out != nil {
		*sinks = append(*sinks, cleanSurfaces("result", out)...)
	}
	// Raw, as a caller copying the match into another query reads it.
	*sinks = append(*sinks, cleanSurfaces("match",
		entity.MethodByName("Match").Call(nil)[0].Interface())...)
	explain, ok := ctrl["explain"].(map[string]any)
	if ok {
		*sinks = append(*sinks, cleanSurfaces("explain", explain)...)
		// By itself too: a print of the record shows a pointer in it as an address.
		*sinks = append(*sinks, cleanSurfaces("explain.result", explain["result"])...)
	}
	if held != nil && reflect.ValueOf(held).Pointer() != reflect.ValueOf(explain).Pointer() {
		*sinks = append(*sinks, cleanSurfaces("explain:held", held)...)
	}
	return err
}

// A feature that fails from inside the pipeline, quoting the request it
// saw: a panic MakeError never handled. Its PreUnexpected variant panics
// inside MakeError, after the cleaning there.
type cleanThrow struct {
	sdk.BaseFeature
	response   bool
	unexpected bool
}

func newCleanThrow(response bool, unexpected bool) *cleanThrow {
	return &cleanThrow{
		BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "throwhook", Active: true},
		response:    response,
		unexpected:  unexpected,
	}
}

func (f *cleanThrow) PreResponse(ctx *sdk.Context) {
	if f.response {
		raw, _ := json.Marshal(ctx.Spec)
		panic(fmt.Errorf("hook saw %s", raw))
	}
}

func (f *cleanThrow) PreUnexpected(ctx *sdk.Context) {
	if f.unexpected {
		raw, _ := json.Marshal(ctx.Spec)
		panic(fmt.Errorf("hook saw %s", raw))
	}
}

// A stream that succeeds, so Stream never reaches Done.
type cleanStreamOk struct {
	sdk.BaseFeature
}

func (f *cleanStreamOk) PreDone(ctx *sdk.Context) {
	var items []any
	switch d := ctx.Result.Resdata.(type) {
	case []any:
		items = d
	case nil:
	default:
		items = []any{d}
	}
	ctx.Result.Stream = func() <-chan any {
		ch := make(chan any, len(items))
		for _, item := range items {
			ch <- item
		}
		close(ch)
		return ch
	}
}

// A stream function that panics when Stream calls it, quoting a credential.
type cleanStreamPanic struct {
	sdk.BaseFeature
}

func (f *cleanStreamPanic) PreDone(ctx *sdk.Context) {
	ctx.Result.Stream = func() <-chan any {
		panic("stream saw " + cleanCanary["credential"])
	}
}

// A panic that escapes is a surface too: what a crash would print.
func cleanCatch(name string, sinks *[]cleanSink, fn func() error) (err error) {
	defer func() {
		if r := recover(); r != nil {
			if _, harness := r.(cleanHarnessError); harness {
				panic(r)
			}
			*sinks = append(*sinks, cleanSurfaces(name+":panic", r)...)
			err = fmt.Errorf("panic: %v", r)
		}
	}()
	return fn()
}

const cleanNoOp = "no operation of this SDK completes against a plain 200; nothing to sweep"

// Generated: why no body of bytes is swept, "" where a write sends one, and why
// no answer is.
const cleanNoBody = ${JSON.stringify(skips.body)}
const cleanNoAnswer = ${JSON.stringify(skips.answer)}

// Generated: the operations that answer a plain call with text or bytes.
var cleanRawAnswers = map[string]bool{${skips.raw.map((name) => JSON.stringify(name) + ': true').join(', ')}}

// Skips a sweep of a body of bytes, where no write sends one.
func cleanSkipBody(t *testing.T) {
	if "" == cleanNoBody {
		t.Fatal("a write of this SDK sends a binary body, and no accessor reaches it")
	}
	t.Skip(cleanNoBody)
}

const cleanNoLink = "no answer of this SDK hands out a link to a file; nothing to sweep"

var cleanVariants = []struct {
	name string
	ctrl func() map[string]any
}{
	{"throw", func() map[string]any { return map[string]any{} }},
	{"explain", func() map[string]any { return map[string]any{"explain": map[string]any{}} }},
	{"nothrow", func() map[string]any {
		return map[string]any{"throw": false, "explain": map[string]any{}}
	}},
}

func TestCleanSweep(t *testing.T) {
	defer cleanHarness(t)
	op, found := cleanUsableOp(false)
	if !found {
		t.Skip(cleanNoOp)
	}

	sinks := []cleanSink{}
	errs := map[string]error{}
	explains := map[string]map[string]any{}

	for _, scenario := range cleanScenarios {
		for _, variant := range cleanVariants {
			client := cleanMakeSdk(scenario, &sinks, nil)
			ctrl := variant.ctrl()
			err := cleanDrive(client, op, ctrl, &sinks)
			key := scenario.name + "/" + variant.name
			if err != nil {
				errs[key] = err
			}
			if explain, ok := ctrl["explain"].(map[string]any); ok {
				explains[key] = explain
			}
			sinks = append(sinks, cleanSurfaces("sdk", client)...)
			sinks = append(sinks, cleanSink{"sdk:value", fmt.Sprintf("%+v", *client)})
		}
	}

	// A name given at run time replaces the declared one: the match leaves
	// out whichever name PrepareAuth placed. A set of several schemes
	// takes no name.
	if len(core.SetSchemes(setOf(nil))) < 2 {
		renamed := cleanOptions(cleanScenarios[0], &sinks, nil)
		renamed["auth"] = map[string]any{"name": "zzcred"}
		cleanDrive(cleanNew(renamed), op, map[string]any{}, &sinks)
	}

	// A credential mistyped as a map is rejected by validation, whose message
	// quotes the value it rejected; with and without a clean block.
	if 0 < len(cleanKeys) {
		for _, cleanblock := range []map[string]any{
			{"clean": map[string]any{"values": []any{cleanCanary["value"]}}}, {},
		} {
			opts := credential(map[string]any{"value": cleanCanary["credential"]})
			for k, v := range cleanblock {
				opts[k] = v
			}
			_, rejected := sdk.New${Name}SDK(atPath(cleanOffline(opts)))
			if nil == rejected {
				t.Errorf("a credential mistyped as a map should be rejected")
			}
			sinks = append(sinks, cleanSurfaces("rejected", rejected)...)
		}
	}

	// MakeError is the one place PreUnexpected fires, so the variant that
	// panics there alone is driven through a 404 as well.
	for _, hooked := range []struct {
		scenario cleanScenario
		hook     *cleanThrow
	}{
		{cleanScenarios[0], newCleanThrow(true, false)},
		{cleanScenarios[0], newCleanThrow(true, true)},
		{cleanScenarios[1], newCleanThrow(false, true)},
	} {
		hookerr := cleanCatch("hook", &sinks, func() error {
			return cleanDrive(cleanMakeSdk(hooked.scenario, &sinks, nil, hooked.hook), op,
				map[string]any{"explain": map[string]any{}}, &sinks)
		})
		if hookerr == nil {
			t.Errorf("the throwing hook should fail the operation")
		}
	}

	// A panic inside a stream must end it through MakeError, its cleaned
	// error the last value sent, and not crash the process. However it ends,
	// the explain record the caller passed is left clean.
	for _, streamed := range []struct {
		name  string
		saw   string
		extra []any
	}{
		{"stream-hook", "hook saw", []any{newCleanThrow(true, false)}},
		{"stream", "stream saw", []any{&cleanStreamPanic{
			BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "streampanic", Active: true}}}},
		{"stream-ok", "", []any{&cleanStreamOk{
			BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "streamok", Active: true}}}},
		{"stream-plain", "", nil},
	} {
		client := cleanMakeSdk(cleanScenarios[0], &sinks, nil, streamed.extra...)
		reqmatch := map[string]any{}
		for k, v := range op.match {
			reqmatch[k] = v
		}
		explain := map[string]any{}
		items := cleanEntity(client, op.accessor).MethodByName("Stream").Call([]reflect.Value{
			reflect.ValueOf(strings.ToLower(op.method)),
			reflect.ValueOf(map[string]any{"reqmatch": reqmatch}),
			reflect.ValueOf(map[string]any{"ctrl": map[string]any{"explain": explain}}),
		})[0].Interface().(<-chan core.StreamItem)
		var streamerr error
		for item := range items {
			if item.Err != nil {
				streamerr = item.Err
				sinks = append(sinks, cleanSurfaces(streamed.name, item.Err)...)
			}
		}
		sinks = append(sinks, cleanSurfaces(streamed.name+":explain", explain)...)
		if 0 == len(explain) {
			t.Errorf("%s: the explain record was not filled", streamed.name)
		}
		msg, _ := core.ToMapAny(explain["err"])["message"].(string)
		if ("" == streamed.saw) != (nil == explain["err"]) || !strings.Contains(msg, streamed.saw) {
			t.Errorf("%s: only a failing stream ends as the SDK error, got %v", streamed.name, explain)
		}
		if ("" == streamed.saw) != (nil == streamerr) {
			t.Errorf("%s: only a failing stream sends an error, got %v", streamed.name, streamerr)
		}
	}

	// A registered value used as a property name is masked; names that mask
	// alike are kept apart.
	probe := cleanMakeSdk(cleanScenarios[0], &sinks, nil)
	named, _ := probe.GetUtility().Clean(probe.GetRootCtx(), map[string]any{
		cleanCanary["value"]: 1, cleanCanary["header"]: 2, "plain": 3,
	}).(map[string]any)
	sinks = append(sinks, cleanSurfaces("named", named)...)
	if want := map[string]any{cleanMask: 2, cleanMask + "#1": 1, "plain": 3}; !reflect.DeepEqual(named, want) {
		t.Errorf("property names: expected %v, got %v", want, named)
	}

	// The generated config's own clean block is read beside the caller's,
	// and is not changed by it. In test mode, where a required option is not
	// asked for.
	cfgclean := map[string]any{"keys": []any{"zzsens"}, "values": []any{cleanCanary["config"]}}
	util := probe.GetUtility()
	cfgctx := &core.Context{
		Utility: util,
		Config:  map[string]any{"options": atPath(map[string]any{"clean": cfgclean})},
		Options: atPath(map[string]any{"clean": map[string]any{"values": []any{cleanCanary["value"]}},
			"test": map[string]any{"active": true}}),
	}
	cfgopts, err := util.MakeOptions(cfgctx)
	if err != nil {
		t.Fatal(err)
	}
	cfgctx.Options = cfgopts
	seeded, _ := util.Clean(cfgctx, "config "+cleanCanary["config"]+" caller "+cleanCanary["value"]).(string)
	sinks = append(sinks, cleanSink{"config-clean", seeded})
	if want := "config " + cleanMask + " caller " + cleanMask; seeded != want {
		t.Errorf("config clean values: expected %q, got %q", want, seeded)
	}
	bykey, _ := util.Clean(cfgctx, map[string]any{"my_zzsens": "x", "other": "y"}).(map[string]any)
	if want := map[string]any{"my_zzsens": cleanMask, "other": "y"}; !reflect.DeepEqual(bykey, want) {
		t.Errorf("config clean keys: expected %v, got %v", want, bykey)
	}
	if !reflect.DeepEqual(cfgclean, map[string]any{"keys": []any{"zzsens"}, "values": []any{cleanCanary["config"]}}) {
		t.Errorf("the config's own clean block was changed: %v", cfgclean)
	}

	// A clean setting registers nothing as a secret, wherever the model places it.
	setctx := &core.Context{
		Utility: util,
		Config:  map[string]any{"options": map[string]any{}},
		Options: atPath(map[string]any{"clean": map[string]any{"keys": []any{"key", "pass"}}}),
	}
	setopts, err := util.MakeOptions(setctx)
	if err != nil {
		t.Fatal(err)
	}
	setctx.Options = setopts
	if kept, _ := util.Clean(setctx, "a key,pass b").(string); kept != "a key,pass b" {
		t.Errorf("a clean setting was taken for a secret: %q", kept)
	}
	if bykeys, _ := util.Clean(setctx, map[string]any{"pass": "v"}).(map[string]any); !reflect.DeepEqual(bykeys, map[string]any{"pass": cleanMask}) {
		t.Errorf("the clean keys a caller set: expected pass masked, got %v", bykeys)
	}

	// With no clean option at all, the schema defaults still apply.
	bareopts := credential(cleanCanary["credential"], cleanCanary["secret"])
	bareopts["headers"] = map[string]any{"X-Custom-Token": cleanCanary["header"]}
	bareopts["utility"] = map[string]any{
		"fetcher": sdk.FetcherFunc(func(_ *sdk.Context, url string, fetchdef map[string]any) (any, error) {
			return cleanScenarios[1].respond(url, fetchdef)
		}),
	}
	bare := cleanNew(bareopts)
	if nil == cleanDrive(bare, op, map[string]any{"explain": map[string]any{}}, &sinks) {
		t.Errorf("the 404 scenario should fail without a clean option too")
	}

	// A feature's name is not a field name: only the sensitive names inside
	// its settings register. Seeded records keyed by entity name and id are
	// not read at all, and nor are rbac's rules, keyed by entity and operation names.
	featuredopts := credential(cleanCanary["credential"])
	featuredopts["feature"] = map[string]any{
		"zzsecrets": map[string]any{"active": false, "kind": "PLAINSETTING-q8w2e4r6"},
		"zzfeat":    map[string]any{"active": false, "apitoken": "FEATTOKEN-z9y8x7w6"},
		"rbac":      map[string]any{"active": false, "rules": map[string]any{"zztoken.load": "PLAINRULE-k7j5h3g1"}},
		"test": map[string]any{"active": false, "entity": map[string]any{
			"zztoken": map[string]any{"ZZTOKEN01": map[string]any{"note": "PLAINRECORD-t5r3e1w9"}},
		}},
	}
	featured := cleanNew(featuredopts)
	fclean := featured.GetUtility().Clean
	if got, _ := fclean(featured.GetRootCtx(), "kind PLAINSETTING-q8w2e4r6").(string); got != "kind PLAINSETTING-q8w2e4r6" {
		t.Errorf("a setting of a feature named like a secret was registered: %q", got)
	}
	if got, _ := fclean(featured.GetRootCtx(), "token FEATTOKEN-z9y8x7w6").(string); got != "token "+cleanMask {
		t.Errorf("a sensitive setting inside a feature was not registered: %q", got)
	}
	if got, _ := fclean(featured.GetRootCtx(), "record PLAINRECORD-t5r3e1w9").(string); got != "record PLAINRECORD-t5r3e1w9" {
		t.Errorf("a seeded record was registered: %q", got)
	}
	if got, _ := fclean(featured.GetRootCtx(), "rule PLAINRULE-k7j5h3g1").(string); got != "rule PLAINRULE-k7j5h3g1" {
		t.Errorf("an rbac rule keyed by entity and operation was registered: %q", got)
	}

	// The clean registry holds every credential in plain form, and is no option.
	held := atHome(cleanNew(credential(cleanCanary["credential"])).Options())
	helddump := cleanDump(reflect.ValueOf(held), 0)
	if 0 < len(cleanKeys) && walk(held, cleanKeys[0]) != cleanCanary["credential"] {
		t.Errorf("Options() does not hold the credential the caller set: %s", helddump)
	}
	if 0 < len(cleanLeaks(strings.Replace(helddump, cleanCanary["credential"], "", 1))) {
		t.Errorf("Options() carries a credential beyond the option the caller set: %s", helddump)
	}

	leaked := []string{}
	for _, s := range sinks {
		if found := cleanLeaks(s.text); 0 < len(found) {
			leaked = append(leaked, s.name+" ["+strings.Join(found, ", ")+"]")
		}
	}

	fmt.Printf("clean: swept %d surface(s), %d leak(s)\\n", len(sinks), len(leaked))
	paths := []string{}
	for _, record := range cleanRecords {
		paths = append(paths, pathOf(record[0]))
	}
	records := fmt.Sprintf("clean: %d other credential record(s) carried a canary", len(paths))
	if 0 < len(paths) {
		records += ": " + strings.Join(paths, ", ")
	}
	fmt.Println(records)

	if 0 < len(leaked) {
		t.Fatalf("credential leaked through: %s", strings.Join(leaked, "; "))
	}

	// The positive half: the slot the credential travelled in is masked,
	// and an unregistered token in a response header is masked by name.
	notfound, _ := errs["notfound/throw"].(*sdk.${Name}Error)
	if notfound == nil {
		t.Fatalf("the 404 scenario must return the SDK error, got %v", errs["notfound/throw"])
	}
	result, _ := notfound.Result.(map[string]any)
	if core.ToInt(result["status"]) != 404 {
		t.Fatalf("expected status 404 on the error, got %v", result["status"])
	}
	spec, _ := notfound.Spec.(map[string]any)
	if !cleanAuth.suppressed && !cleanSigns {
		switch cleanAuth.where {
		case "query":
			if got := cleanHeader(spec["query"], cleanAuth.name); got != cleanMask {
				t.Errorf("%s: expected the mask, got %v", cleanAuth.name, got)
			}
		case "cookie":
			got := fmt.Sprintf("%v", cleanHeader(spec["headers"], "cookie"))
			if !strings.Contains(got, cleanMask) {
				t.Errorf("cookie: expected the mask, got %v", got)
			}
		default:
			got := fmt.Sprintf("%v", cleanHeader(spec["headers"], cleanAuth.name))
			if !strings.HasSuffix(got, cleanMask) {
				t.Errorf("%s: expected the mask, got %v", cleanAuth.name, got)
			}
		}
	}
	if got := cleanHeader(spec["headers"], "x-custom-token"); got != cleanMask {
		t.Errorf("x-custom-token: expected the mask, got %v", got)
	}

	coded, _ := errs["coded/throw"].(*sdk.${Name}Error)
	if coded == nil || coded.Code != "denied_"+cleanMask {
		t.Errorf("the coded error keeps its code, masked: got %#v", errs["coded/throw"])
	}

	explained := explains["ok/explain"]
	explainedResult, _ := explained["result"].(map[string]any)
	if explainedResult == nil {
		t.Fatalf("the explain record should carry the result, got %v", explained)
	}
	if got := cleanHeader(explainedResult["headers"], "x-session-token"); got != cleanMask {
		t.Errorf("x-session-token: expected the mask, got %v", got)
	}
}

func TestCleanSensitivity(t *testing.T) {
	defer cleanHarness(t)
	op, found := cleanUsableOp(false)
	if !found {
		t.Skip(cleanNoOp)
	}

	sinks := []cleanSink{}
	client := cleanMakeSdk(cleanScenarios[1], &sinks, map[string]any{"active": false})
	err := cleanDrive(client, op, map[string]any{}, &sinks)
	if err == nil {
		t.Fatal("the 404 scenario must fail")
	}

	// Explaining a failure must not cost it its error, nor the record.
	discard := []cleanSink{}
	ectrl := map[string]any{"explain": map[string]any{}}
	explained := cleanDrive(cleanMakeSdk(cleanScenarios[1], &discard, map[string]any{"active": false}),
		op, ectrl, &discard)
	if explained == nil || explained.Error() != err.Error() {
		t.Errorf("with clean off, explain lost the error: %v", explained)
	}
	if nil == ectrl["explain"].(map[string]any)["err"] {
		t.Errorf("with clean off, the explain record was emptied: %v", ectrl["explain"])
	}

	leaked := 0
	for _, s := range sinks {
		if 0 < len(cleanLeaks(s.text)) {
			leaked++
		}
	}
	if leaked == 0 {
		t.Fatal("with clean off, nothing showed the canary: the sweep is blind")
	}

	if !cleanAuth.suppressed && !cleanSigns {
		sdkerr, _ := err.(*sdk.${Name}Error)
		if sdkerr == nil {
			t.Fatalf("expected the SDK error, got %v", err)
		}
		raw, _ := json.Marshal(sdkerr.Spec)
		text := string(raw)
		// Of two schemes that share a name, only the later one's value goes out.
		given := []string{cleanCanary["credential"], cleanCanary["secret"],
			base64.StdEncoding.EncodeToString([]byte(cleanCanary["credential"] + ":" + cleanCanary["secret"]))}
		for _, record := range cleanRecords {
			given = append(given, record[1])
		}
		carries := false
		for _, value := range given {
			carries = carries || strings.Contains(text, value)
		}
		if !carries {
			t.Errorf("the raw spec should carry the credential when clean is off, got %s", text)
		}
	}
}

func TestCleanContentSweep(t *testing.T) {
	defer cleanHarness(t)
	op, media, found := cleanBinaryOp()
	if !found {
		cleanSkipBody(t)
	}

	sinks := []cleanSink{}
	sent := map[string]any{}
	errs := map[string]error{}
	explains := map[string]map[string]any{}
	reqdata := map[string]any{}

	for _, carrier := range cleanCarriers {
		for _, scenario := range cleanScenarios[:4] {
			for _, variant := range cleanVariants {
				key := carrier.name + "/" + scenario.name + "/" + variant.name
				respond := scenario.respond
				// The transport is where the bytes are meant to arrive, whole.
				seen := cleanScenario{scenario.name, func(url string, fetchdef map[string]any) (any, error) {
					sent[key] = fetchdef["body"]
					return respond(url, fetchdef)
				}}
				capture := newCleanDataCapture(&sinks)
				client := cleanMakeSdk(seen, &sinks, nil, capture)
				ctrl := variant.ctrl()
				err := cleanDrive(client, cleanWithBody(op, carrier.make()), ctrl, &sinks)
				if err != nil {
					errs[key] = err
				}
				if explain, ok := ctrl["explain"].(map[string]any); ok {
					explains[key] = explain
				}
				reqdata[key] = capture.seen["PreRequest"]
				sinks = append(sinks, cleanSurfaces("sdk", client)...)
			}
		}
	}

	// Beside the operation: a sensitive name still masks, a caller's own
	// record is not left to encoding/json, and a reader stays unread.
	probe := cleanNew(credential(cleanCanary["credential"]))
	sending := func(body map[string]any) *core.Context {
		return &core.Context{
			Options: probe.GetRootCtx().Options,
			Point:   map[string]any{"body": body},
			Reqdata: map[string]any{"$body": cleanContent},
		}
	}
	binary := map[string]any{"kind": "raw", "binary": true, "media": media}
	unread := strings.NewReader(cleanContent)
	ruled := probe.GetUtility().Clean(sending(binary), map[string]any{
		"note":     cleanContent,
		"apitoken": []byte(cleanContent),
		"held":     &cleanHolder{Label: "l1", Image: []byte(cleanContent), Source: unread},
	})
	sinks = append(sinks, cleanSurfaces("rules", ruled)...)

	leaked := []string{}
	for _, s := range sinks {
		if found := cleanContentLeaks(s.text, cleanContentForms); 0 < len(found) {
			leaked = append(leaked, s.name+" ["+strings.Join(found, ", ")+"]")
		}
	}

	fmt.Printf("clean: content swept %d surface(s), %d leak(s)\\n", len(sinks), len(leaked))

	if 0 < len(leaked) {
		t.Fatalf("a body of bytes leaked through: %s", strings.Join(leaked, "; "))
	}

	// The request itself is untouched: what the transport was handed is the body.
	for _, carrier := range cleanCarriers {
		var text string
		switch body := sent[carrier.name+"/notfound/throw"].(type) {
		case string:
			text = body
		case []byte:
			text = string(body)
		case io.Reader:
			raw, _ := io.ReadAll(body)
			text = string(raw)
		}
		if text != cleanContent {
			t.Errorf("%s: the transport was handed %q", carrier.name, text)
		}
	}

	// The positive half: where the body was, what describes it now is. A
	// reader is read before the first attempt, so the spec holds its bytes;
	// the body is lifted out of the request data before any hook sees it.
	bytesDesc := map[string]any{"binary$": "bytes", "size": len(cleanContent)}
	if "" != media {
		bytesDesc["type"] = media
	}
	for _, carrier := range cleanCarriers {
		failed, _ := errs[carrier.name+"/notfound/throw"].(*sdk.${Name}Error)
		if failed == nil {
			t.Fatalf("%s: the 404 scenario must return the SDK error, got %v",
				carrier.name, errs[carrier.name+"/notfound/throw"])
		}
		spec, _ := failed.Spec.(map[string]any)
		if !reflect.DeepEqual(spec["body"], bytesDesc) {
			t.Errorf("%s: the returned spec: expected %v, got %v", carrier.name, bytesDesc, spec["body"])
		}
		explained, _ := explains[carrier.name+"/ok/explain"]["spec"].(map[string]any)
		if !reflect.DeepEqual(explained["body"], bytesDesc) {
			t.Errorf("%s: the explain record: expected %v, got %v", carrier.name, bytesDesc, explained["body"])
		}
		logged := core.ToMapAny(reqdata[carrier.name+"/notfound/throw"])
		if nil == logged {
			t.Errorf("%s: the request data was not captured", carrier.name)
		} else if body, held := logged["$body"]; held {
			t.Errorf("%s: the request data still holds the body: %v", carrier.name, body)
		}
	}

	if want := map[string]any{
		"note":     bytesDesc,
		"apitoken": cleanMask,
		"held": map[string]any{
			"label":  "l1",
			"image":  map[string]any{"binary$": "bytes", "size": len(cleanContent)},
			"source": map[string]any{"binary$": "stream"},
		},
	}; !reflect.DeepEqual(ruled, want) {
		t.Errorf("beside the operation: expected %v, got %v", want, ruled)
	}
	if len(cleanContent) != unread.Len() {
		t.Errorf("a reader was read to be described: %d byte(s) left in it", unread.Len())
	}

	// A raw body the model does not mark binary is text, and stays data; so
	// does a string cleaned on its own.
	texted := probe.GetUtility().Clean(
		sending(map[string]any{"kind": "raw", "media": "text/plain"}),
		map[string]any{"note": cleanContent})
	if want := map[string]any{"note": cleanContent}; !reflect.DeepEqual(texted, want) {
		t.Errorf("a text body: expected %v, got %v", want, texted)
	}
	if alone := probe.GetUtility().Clean(sending(binary), cleanContent); alone != cleanContent {
		t.Errorf("a string cleaned on its own: expected it back, got %v", alone)
	}
}

func TestCleanContentSensitivity(t *testing.T) {
	defer cleanHarness(t)
	op, _, found := cleanBinaryOp()
	if !found {
		cleanSkipBody(t)
	}

	for _, carrier := range cleanCarriers {
		sinks := []cleanSink{}
		client := cleanMakeSdk(cleanScenarios[1], &sinks, map[string]any{"active": false})
		if nil == cleanDrive(client, cleanWithBody(op, carrier.make()), map[string]any{}, &sinks) {
			t.Fatalf("%s: the 404 scenario must fail", carrier.name)
		}
		leaked := 0
		for _, s := range sinks {
			if 0 < len(cleanContentLeaks(s.text, cleanContentForms)) {
				leaked++
			}
		}
		if leaked == 0 {
			t.Errorf("%s: with clean off, nothing showed the bytes: the sweep is blind", carrier.name)
		}
	}
}

func TestCleanResponseSweep(t *testing.T) {
	defer cleanHarness(t)
	op, found := cleanUsableOp(true)
	if !found {
		t.Skip(cleanNoAnswer)
	}

	sinks := []cleanSink{}
	errs := map[string]error{}

	for _, status := range []int{200, 404, 500} {
		for _, variant := range cleanVariants {
			client := cleanMakeSdk(cleanBytesScenario(status, "audio/wav"), &sinks, nil)
			if err := cleanDrive(client, op, variant.ctrl(), &sinks); err != nil {
				errs[strconv.Itoa(status)+"/"+variant.name] = err
			}
			sinks = append(sinks, cleanSurfaces("sdk", client)...)
		}
	}

	leaked := []string{}
	for _, s := range sinks {
		if found := cleanContentLeaks(s.text, cleanResponseForms); 0 < len(found) {
			leaked = append(leaked, s.name+" ["+strings.Join(found, ", ")+"]")
		}
	}

	fmt.Printf("clean: response swept %d surface(s), %d leak(s)\\n", len(sinks), len(leaked))

	if 0 < len(leaked) {
		t.Fatalf("a response of bytes leaked through: %s", strings.Join(leaked, "; "))
	}

	// The failure still names what it could not read.
	failed, _ := errs["200/throw"].(*sdk.${Name}Error)
	if failed == nil {
		t.Fatalf("a response of bytes must fail the operation, got %v", errs["200/throw"])
	}
	if "response_content_type" != failed.Code {
		t.Errorf("expected the code response_content_type, got %q", failed.Code)
	}
	if !strings.Contains(failed.Error(), "audio/wav") {
		t.Errorf("the error does not name the type: %s", failed.Error())
	}
}

func TestCleanResponseSensitivity(t *testing.T) {
	defer cleanHarness(t)
	op, found := cleanUsableOp(true)
	if !found {
		t.Skip(cleanNoAnswer)
	}

	// Clean off leaves a context encoding/json refuses (a func field), so the
	// sight is proved by a response of text, which clean leaves as it is.
	sinks := []cleanSink{}
	client := cleanMakeSdk(cleanBytesScenario(200, "text/plain"), &sinks, nil)
	if nil == cleanDrive(client, op, map[string]any{}, &sinks) {
		t.Fatal("a response that is not JSON must fail the operation")
	}
	leaked := 0
	for _, s := range sinks {
		if 0 < len(cleanContentLeaks(s.text, cleanResponseForms)) {
			leaked++
		}
	}
	if leaked == 0 {
		t.Error("a response of text showed nowhere: the sweep is blind")
	}
}

// Each text states the canary in a field that a cleaned structure masks by name.
var cleanAnswers = []struct{ name, ctype, text string }{
	{"json", "application/json",
		\`{ "id":"i1", "access_token" : "\` + cleanField + \`", "size": 12345678901234567890 }\`},
	{"nested", "application/json", \`{"id":"i1","note":"{\\"password\\":\\"\` + cleanField + \`\\"}"}\`},
	{"events", "text/event-stream", "data: {\\"token\\":\\"" + cleanField + "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"},
	{"lines", "application/json", "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" + cleanField + "\\"}\\n"},
	{"cut", "application/json", \`{"id":"i1","access_token":"\` + cleanField},
}

// The entity that a call resolves to is the caller's data, not a diagnostic.
func cleanDiagnostics(sinks []cleanSink) []cleanSink {
	left := []cleanSink{}
	for _, s := range sinks {
		if !strings.HasPrefix(s.name, "result:") {
			left = append(left, s)
		}
	}
	return left
}

func TestCleanAnswerSweep(t *testing.T) {
	defer cleanHarness(t)
	op, found := cleanUsableOp(true)
	if !found {
		t.Skip(cleanNoAnswer)
	}

	sinks := []cleanSink{}
	texts := map[string]any{}

	for _, answer := range cleanAnswers {
		for _, status := range []int{200, 404} {
			for _, variant := range cleanVariants {
				scenario := cleanTextScenario(answer.name, status, answer.ctype, answer.text)
				ctrl := variant.ctrl()
				cleanDrive(cleanMakeSdk(scenario, &sinks, nil), op, ctrl, &sinks)
				if result := core.ToMapAny(core.ToMapAny(ctrl["explain"])["result"]); nil != result {
					texts[answer.name+"/"+strconv.Itoa(status)] = result["text"]
				}
			}
		}
	}

	left := cleanDiagnostics(sinks)
	leaked := []string{}
	for _, s := range left {
		if found := cleanContentLeaks(s.text, cleanFieldForms); 0 < len(found) {
			leaked = append(leaked, s.name+" ["+strings.Join(found, ", ")+"]")
		}
	}

	fmt.Printf("clean: answer swept %d surface(s), %d leak(s)\\n", len(left), len(leaked))

	if 0 < len(leaked) {
		t.Fatalf("a field of an answer leaked through: %s", strings.Join(leaked, "; "))
	}

	// The rest of the text is kept as the server wrote it.
	for _, status := range []string{"200", "404"} {
		want := strings.Replace(cleanAnswers[0].text, cleanField, cleanMask, 1)
		if got := texts["json/"+status]; want != got {
			t.Errorf("%s: the text kept: expected %s, got %v", status, want, got)
		}
	}
}

func TestCleanAnswerSensitivity(t *testing.T) {
	defer cleanHarness(t)
	op, found := cleanUsableOp(true)
	if !found {
		t.Skip(cleanNoAnswer)
	}

	for _, answer := range cleanAnswers {
		sinks := []cleanSink{}
		scenario := cleanTextScenario(answer.name, 404, answer.ctype, answer.text)
		client := cleanMakeSdk(scenario, &sinks, map[string]any{"active": false})
		cleanDrive(client, op, map[string]any{"explain": map[string]any{}}, &sinks)
		leaked := 0
		for _, s := range sinks {
			if 0 < len(cleanContentLeaks(s.text, cleanFieldForms)) {
				leaked++
			}
		}
		if leaked == 0 {
			t.Errorf("%s: with clean off, nothing showed the field: the sweep is blind", answer.name)
		}
	}
}

// A capability URL: another origin's presigned address, with a marker in its
// path and in a query value.
const cleanCapHost = "files.example.net"
const cleanCapPath = "CANARY-CAPPATH-r6t1y8u3i5"
const cleanCapSig = "CANARY-CAPSIG-o2p7a4s9d3"

// What a signed URL states beside its signature, which no mask may hide.
var cleanPlain = []string{"host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin"}

var cleanCapability = func() string {
	href := "https://" + cleanCapHost + "/" + cleanCapPath + "/object.bin?sig=" + cleanCapSig
	for i, word := range cleanPlain {
		href += "&x" + strconv.Itoa(i) + "=" + strings.ReplaceAll(url.QueryEscape(word), "+", "%20")
	}
	return href
}()

const cleanNoSlot = "no slot of this SDK moves bytes; nothing to sweep"

var cleanCapForms = func() []string {
	out := []string{}
	for _, v := range []string{cleanCapPath, cleanCapSig} {
		out = append(out, v, base64.StdEncoding.EncodeToString([]byte(v)), url.QueryEscape(v))
	}
	return out
}()

func cleanCapLeaks(text string) []string {
	found := []string{}
	for _, f := range cleanCapForms {
		if strings.Contains(text, f) {
			found = append(found, f)
		}
	}
	return found
}

// How many of the texts a client masks are ones that the capability URL holds.
func cleanKept(client *sdk.${Name}SDK) int {
	kept := 0
	values := reflect.ValueOf(client.GetRootCtx().CleanCfg).Elem().FieldByName("values")
	for i := 0; i < values.Len(); i++ {
		for _, held := range append([]string{cleanCapability}, cleanPlain...) {
			if strings.Contains(held, values.Index(i).String()) {
				kept++
				break
			}
		}
	}
	return kept
}

// A response transform that takes a part of the body.
var cleanBodyPart = regexp.MustCompile("^\`body\\\\.(.+)\`$")

// An answer that holds the link wherever the point says one stands, in the
// record its response transform takes.
func cleanLinkScenario(op cleanOp, point map[string]any, status int) cleanScenario {
	return cleanScenario{"link", func(string, map[string]any) (any, error) {
		record, headers := map[string]any{"id": "i1"}, map[string]any{}
		for _, link := range point["links"].([]any) {
			at, _ := core.ToMapAny(link)["url"].(string)
			if name, header := strings.CutPrefix(at, "header:"); header {
				// Another URL than the record's, which its mask would hide.
				headers[strings.ToLower(name)] = strings.Replace(cleanCapability, cleanCapHost, "other.example.net", 1)
			} else {
				place(record, at, cleanCapability)
			}
		}
		var body any = record
		if "List" == op.method {
			body = []any{record}
		}
		res, _ := core.ToMapAny(point["transform"])["res"].(string)
		if part := cleanBodyPart.FindStringSubmatch(res); nil != part {
			whole := map[string]any{}
			place(whole, part[1], body)
			body = whole
		}
		return cleanResponse(status, body, headers), nil
	}}
}

func TestCleanLinkSweep(t *testing.T) {
	defer cleanHarness(t)
	op, point, found := cleanLinkOp()
	if !found {
		fmt.Println("clean: link skipped, no answer of this SDK hands out a link to a file")
		fmt.Println("clean: link swept 0 surface(s), 0 leak(s)")
		t.Skip(cleanNoLink)
	}

	sinks := []cleanSink{}
	kept := 0

	for _, status := range []int{200, 404} {
		for _, variant := range cleanVariants {
			client := cleanMakeSdk(cleanLinkScenario(op, point, status), &sinks, nil)
			cleanDrive(client, op, variant.ctrl(), &sinks)
			sinks = append(sinks, cleanSurfaces("sdk", client)...)
			kept += cleanKept(client)
		}
	}

	left := cleanDiagnostics(sinks)
	leaked := []string{}
	for _, s := range left {
		if found := cleanCapLeaks(s.text); 0 < len(found) {
			leaked = append(leaked, s.name+" ["+strings.Join(found, ", ")+"]")
		}
	}

	fmt.Printf("clean: link swept %d surface(s), %d leak(s)\\n", len(left), len(leaked))

	if 0 < len(leaked) {
		t.Fatalf("a link to a file leaked through: %s", strings.Join(leaked, "; "))
	}
	if 0 != kept {
		t.Errorf("a client kept %d value(s) of what a link holds after its call", kept)
	}
}

func TestCleanLinkSensitivity(t *testing.T) {
	defer cleanHarness(t)
	op, point, found := cleanLinkOp()
	if !found {
		t.Skip(cleanNoLink)
	}

	sinks := []cleanSink{}
	client := cleanMakeSdk(cleanLinkScenario(op, point, 200), &sinks, map[string]any{"active": false})
	cleanDrive(client, op, map[string]any{"explain": map[string]any{}}, &sinks)
	leaked := 0
	for _, s := range cleanDiagnostics(sinks) {
		if 0 < len(cleanCapLeaks(s.text)) {
			leaked++
		}
	}
	if leaked == 0 {
		t.Error("with clean off, nothing showed the link: the sweep is blind")
	}
}

// Every transfer this SDK can make: a slot's read and a slot's write, a slot
// as the generator defines it. An unnamed upload beside no unnamed load is no
// slot: it is a session's append, or a plain operation's body.
type cleanSlot struct {
	accessor string
	slot     string
	way      string
	match    map[string]any
	media    string
}

func cleanSlots() []cleanSlot {
	probe := cleanNew(credential(cleanCanary["credential"]))
	entities := core.ToMapAny(probe.GetRootCtx().Config["entity"])
	out := []cleanSlot{}
	for _, accessor := range cleanAccessors(probe) {
		entity := reflect.ValueOf(cleanEntity(probe, accessor).Interface())
		if !entity.MethodByName("Binary").IsValid() {
			continue
		}
		name := entity.MethodByName("GetName").Call(nil)[0].String()
		opdefs := core.ToMapAny(core.ToMapAny(entities[name])["op"])
		pointsOf := func(opname string) []map[string]any {
			points, _ := core.ToMapAny(opdefs[opname])["points"].([]any)
			out := []map[string]any{}
			for _, p := range points {
				if point := core.ToMapAny(p); nil != point && false != point["active"] {
					out = append(out, point)
				}
			}
			return out
		}
		rawBinary := func(side any) bool {
			m := core.ToMapAny(side)
			return "raw" == m["kind"] && true == m["binary"]
		}
		read, written := map[string]bool{}, map[string]bool{}
		for _, opname := range []string{"load", "update", "patch", "create"} {
			for _, point := range pointsOf(opname) {
				slot, _ := core.ToMapAny(point["select"])["$action"].(string)
				way, media := "", core.ToMapAny(point["body"])["media"]
				if "load" == opname && rawBinary(point["response"]) && !read[slot] {
					read[slot] = true
					way, media = "read", core.ToMapAny(point["response"])["media"]
				} else if "load" != opname && rawBinary(point["body"]) && !written[slot] && ("" != slot || read[""]) {
					written[slot] = true
					way = "write"
				}
				if "" == way {
					continue
				}
				mtype, _ := media.(string)
				out = append(out, cleanSlot{accessor: accessor, slot: slot, way: way, match: cleanCallArgs(point), media: mtype})
			}
		}
	}
	return out
}

// What a call on the point needs: its path parameters, and the fields its
// selector requires.
func cleanCallArgs(point map[string]any) map[string]any {
	match := map[string]any{}
	params, _ := core.ToMapAny(point["args"])["params"].([]any)
	for _, param := range params {
		if pname, ok := core.ToMapAny(param)["name"].(string); ok {
			match[pname] = "p1"
		}
	}
	exist, _ := core.ToMapAny(point["select"])["exist"].([]any)
	for _, key := range exist {
		if name, ok := key.(string); ok {
			match[name] = "p1"
		}
	}
	return match
}

type cleanHandle interface {
	Bytes(context.Context, map[string]any, map[string]any) ([]byte, error)
	Put(context.Context, any, map[string]any, map[string]any) (sdk.${Name}EntityBase, error)
}

// The entity's handle for a slot, through whichever form its Binary takes.
func cleanBinary(entity reflect.Value, slot string) cleanHandle {
	m := entity.MethodByName("Binary")
	var args []reflect.Value
	if 0 < m.Type().NumIn() && ("" != slot || !m.Type().IsVariadic()) {
		args = []reflect.Value{reflect.ValueOf(slot)}
	}
	return m.Call(args)[0].Interface().(cleanHandle)
}

// What the other origin answers once the redirect is followed.
type cleanFar struct {
	name   string
	answer func(req *http.Request, slot cleanSlot) (*http.Response, error)
}

// A response as net/http hands one back from that origin: the body a stream.
func cleanFarResponse(req *http.Request, status int, body []byte, ctype string) *http.Response {
	return &http.Response{
		Status:     strconv.Itoa(status) + " " + http.StatusText(status),
		StatusCode: status,
		Proto:      "HTTP/1.1",
		ProtoMajor: 1,
		ProtoMinor: 1,
		Header: http.Header{"Content-Type": {ctype},
			"Content-Location": {req.URL.String()}},
		Body:          io.NopCloser(bytes.NewReader(body)),
		ContentLength: int64(len(body)),
		Request:       req,
	}
}

var cleanFars = []cleanFar{
	{"ok", func(req *http.Request, slot cleanSlot) (*http.Response, error) {
		if "read" == slot.way {
			return cleanFarResponse(req, 200, []byte(cleanContent), slot.media), nil
		}
		return cleanFarResponse(req, 200, []byte(\`{"id":"p1"}\`), "application/json"), nil
	}},
	{"denied", func(req *http.Request, _ cleanSlot) (*http.Response, error) {
		// As the reference writes it: an ampersand is not escaped.
		var body bytes.Buffer
		enc := json.NewEncoder(&body)
		enc.SetEscapeHTML(false)
		enc.Encode(map[string]any{"error": "signature expired", "url": req.URL.String()})
		return cleanFarResponse(req, 403, bytes.TrimSpace(body.Bytes()), "application/json"), nil
	}},
	{"transport", func(req *http.Request, _ cleanSlot) (*http.Response, error) {
		return nil, fmt.Errorf("connection reset (URL was: %q)", req.URL.String())
	}},
}

// The transport beneath net/http's client, scripted: the API redirects every
// transfer to the capability URL, and that origin answers as far does.
type cleanCapTransport struct {
	far  cleanFar
	slot cleanSlot
	hops *[]string
}

func (rt *cleanCapTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	href := req.URL.String()
	*rt.hops = append(*rt.hops, href)
	if nil != req.Body {
		io.Copy(io.Discard, req.Body)
		req.Body.Close()
	}
	if !strings.HasPrefix(href, "https://"+cleanCapHost+"/") {
		status := 307
		if "GET" == req.Method {
			status = 302
		}
		res := cleanFarResponse(req, status, nil, "text/plain")
		res.Header = http.Header{"Location": {cleanCapability}}
		return res, nil
	}
	return rt.far.answer(req, rt.slot)
}

// The SDK's own transport sends through http.DefaultTransport, which stands
// in for the network for one transfer.
func cleanWithTransport(rt http.RoundTripper, fn func() error) error {
	platform := http.DefaultTransport
	http.DefaultTransport = rt
	defer func() { http.DefaultTransport = platform }()
	return fn()
}

// Asks each call, once it has its answer, whether it hides the plain words.
type cleanPlainWords struct {
	sdk.BaseFeature
	seen *[]string
}

func newCleanPlainWords(seen *[]string) *cleanPlainWords {
	return &cleanPlainWords{
		BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "plain", Active: true},
		seen:        seen,
	}
}

func (f *cleanPlainWords) PreResponse(ctx *sdk.Context) {
	text, _ := ctx.Utility.Clean(ctx, strings.Join(cleanPlain, " ")).(string)
	*f.seen = append(*f.seen, text)
}

// A live client, as a transfer's redirect is followed only live; the other
// origin is one a write may follow to when listed.
func cleanCapabilitySdk(sinks *[]cleanSink, listed bool, cleanopts map[string]any,
	extra ...any) *sdk.${Name}SDK {
	opts := cleanOptions(cleanScenarios[0], sinks, cleanopts, extra...)
	delete(opts, "utility")
	opts["base"] = "https://api.example.test"
	hosts := []any{}
	if listed {
		hosts = append(hosts, cleanCapHost)
	}
	opts["feature"].(map[string]any)["binary"] = map[string]any{"active": false, "hosts": hosts}
	// Live, a signing scheme is refused without its feature.
	if cleanSigns {
		opts["feature"].(map[string]any)["hmac"] = map[string]any{"active": true}
	}
	defer func() {
		if r := recover(); r != nil {
			panic(cleanHarnessError{r})
		}
	}()
	client, err := extendedClient(opts)
	if err != nil {
		panic(err)
	}
	return client
}

func cleanTransfer(client *sdk.${Name}SDK, slot cleanSlot, ctrl map[string]any, sinks *[]cleanSink) error {
	held, _ := ctrl["explain"].(map[string]any)
	entity := reflect.ValueOf(cleanEntity(client, slot.accessor).Interface())
	for _, set := range []string{"Data", "Match"} {
		given := map[string]any{}
		for k, v := range slot.match {
			given[k] = v
		}
		entity.MethodByName(set).Call([]reflect.Value{reflect.ValueOf(given)})
	}
	handle := cleanBinary(entity, slot.slot)
	var out any
	var err error
	if "read" == slot.way {
		var got []byte
		got, err = handle.Bytes(context.Background(), nil, ctrl)
		if nil != got {
			out = got
		}
	} else {
		var got sdk.${Name}EntityBase
		got, err = handle.Put(context.Background(), []byte(cleanContent), nil, ctrl)
		if nil != got {
			out = got
		}
	}
	if err != nil {
		*sinks = append(*sinks, cleanSurfaces("error", err)...)
	}
	if out != nil {
		*sinks = append(*sinks, cleanSurfaces("result", out)...)
	}
	*sinks = append(*sinks, cleanSurfaces("match",
		entity.MethodByName("Match").Call(nil)[0].Interface())...)
	*sinks = append(*sinks, cleanSurfaces("ctrl", ctrl)...)
	explain, ok := ctrl["explain"].(map[string]any)
	if ok {
		*sinks = append(*sinks, cleanSurfaces("explain", explain)...)
	}
	if held != nil && reflect.ValueOf(held).Pointer() != reflect.ValueOf(explain).Pointer() {
		*sinks = append(*sinks, cleanSurfaces("explain:held", held)...)
	}
	*sinks = append(*sinks, cleanSurfaces("sdk", client)...)
	return err
}

func TestCleanCapabilitySweep(t *testing.T) {
	defer cleanHarness(t)
	slots := cleanSlots()
	if 0 == len(slots) {
		fmt.Println("clean: capability skipped, this SDK declares no binary slot")
		fmt.Println("clean: capability swept 0 surface(s), 0 leak(s)")
		t.Skip(cleanNoSlot)
	}

	sinks := []cleanSink{}
	hops := []string{}
	errs := map[string]error{}
	seen := []string{}
	kept := 0

	for _, slot := range slots {
		// A write follows to another origin only where its host is listed.
		listings := []bool{false}
		if "write" == slot.way {
			listings = []bool{true, false}
		}
		for _, listed := range listings {
			for _, far := range cleanFars {
				for _, variant := range cleanVariants {
					listing := "unlisted"
					if listed {
						listing = "listed"
					}
					key := slot.way + "/" + slot.slot + "/" + listing + "/" + far.name + "/" + variant.name
					rt := &cleanCapTransport{far: far, slot: slot, hops: &hops}
					err := cleanWithTransport(rt, func() error {
						client := cleanCapabilitySdk(&sinks, listed, nil, newCleanPlainWords(&seen))
						failed := cleanTransfer(client, slot, variant.ctrl(), &sinks)
						kept += cleanKept(client)
						return failed
					})
					if err != nil {
						errs[key] = err
					}
				}
			}
		}
	}

	leaked := []string{}
	for _, s := range sinks {
		if found := cleanCapLeaks(s.text); 0 < len(found) {
			leaked = append(leaked, s.name+" ["+strings.Join(found, ", ")+"]")
		}
	}

	fmt.Printf("clean: capability swept %d surface(s), %d leak(s)\\n", len(sinks), len(leaked))

	if 0 < len(leaked) {
		t.Fatalf("a capability URL leaked through: %s", strings.Join(leaked, "; "))
	}

	// The URL is a secret of its call: the client keeps none of it, and the
	// plain words beside its signature stay readable.
	hid := []string{}
	for _, text := range seen {
		if strings.Join(cleanPlain, " ") != text {
			hid = append(hid, text)
		}
	}
	fmt.Printf("clean: capability left %d value(s) with the client, hid plain words in %d call(s)\\n",
		kept, len(hid))
	if 0 != kept {
		t.Errorf("a client kept %d value(s) of what a capability URL holds after its call", kept)
	}
	if 0 == len(seen) {
		t.Error("no call was asked what it hides")
	}
	if 0 != len(hid) {
		t.Errorf("a call hides plain words: %s", hid[0])
	}

	// The positive half: the redirect was followed, and what was refused says so.
	reached := false
	for _, h := range hops {
		reached = reached || cleanCapability == h
	}
	if !reached {
		t.Error("no transfer reached the other origin: the sweep followed nothing")
	}
	for _, slot := range slots {
		if "write" != slot.way {
			continue
		}
		refused, _ := errs["write/"+slot.slot+"/unlisted/ok/throw"].(*sdk.${Name}Error)
		if nil == refused || "binary_redirect_refused" != refused.Code {
			t.Errorf("an unlisted write must refuse the redirect, got %v",
				errs["write/"+slot.slot+"/unlisted/ok/throw"])
		}
	}
}

func TestCleanCapabilitySensitivity(t *testing.T) {
	defer cleanHarness(t)
	slots := cleanSlots()
	if 0 == len(slots) {
		t.Skip(cleanNoSlot)
	}

	sinks := []cleanSink{}
	slot := slots[0]
	rt := &cleanCapTransport{far: cleanFars[2], slot: slot, hops: &[]string{}}
	err := cleanWithTransport(rt, func() error {
		return cleanTransfer(cleanCapabilitySdk(&sinks, true, map[string]any{"active": false}), slot,
			map[string]any{"explain": map[string]any{}}, &sinks)
	})
	if nil == err {
		t.Fatal("a transport failure at the other origin must fail the transfer")
	}
	leaked := 0
	for _, s := range sinks {
		if 0 < len(cleanCapLeaks(s.text)) {
			leaked++
		}
	}
	if leaked == 0 {
		t.Error("with clean off, nothing showed the capability URL: the sweep is blind")
	}
}
`
}


export {
  TestClean
}
