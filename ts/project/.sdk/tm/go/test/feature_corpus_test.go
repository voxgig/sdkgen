package sdktest


import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"reflect"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"testing"

	sdk "GOMODULE"
)

// Features with a corpus section are read from the corpus itself (see
// TestFeatureCorpus), so a project-authored section — a custom feature
// added under .sdk/test/feature/ — runs without editing this file. An
// SDK generated without a listed feature still skips, not fails.

var featureCorpusOps = []string{"Load", "List", "Create", "Update", "Patch", "Remove"}

// One operation this SDK can actually perform.
type fcOp struct {
	key      string // "<entity>.<op>", how features attribute it
	accessor string // the client method returning the entity
	method   string
}

// fcFetcher builds a scripted transport from a case's `res` list. Responses
// are consumed in order and the last one repeats, so a case that does not
// care how many attempts happen need only declare one.
func fcFetcher(res []any) sdk.FetcherFunc {
	n := -1
	return func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		n++
		var spec map[string]any
		if len(res) > 0 {
			i := n
			if i >= len(res) {
				i = len(res) - 1
			}
			spec, _ = res[i].(map[string]any)
		}
		if spec == nil {
			spec = map[string]any{}
		}

		if thrown, _ := spec["throw"].(bool); thrown {
			return nil, fmt.Errorf("scripted transport failure")
		}

		status := 200
		if s, ok := fcNum(spec["status"]); ok {
			status = int(s)
		}
		statusText := "OK"
		if status >= 400 {
			statusText = "ERR"
		}

		headers := map[string]any{}
		if h, ok := spec["headers"].(map[string]any); ok {
			for k, v := range h {
				headers[k] = v
			}
		}

		body := spec["body"]
		if body == nil {
			body = map[string]any{}
		}

		// The shape the real fetcher returns: the PARSED body comes back
		// through a `json` thunk, and `body` is the raw string. makeResult
		// reads the thunk, so a scripted response that only set `body` would
		// look like an empty result - which reads as a feature defect rather
		// than a mis-shaped script.
		raw, _ := json.Marshal(body)

		return map[string]any{
			"status":     status,
			"statusText": statusText,
			"headers":    headers,
			"json":       (func() any)(func() any { return body }),
			"body":       string(raw),
		}, nil
	}
}

func fcClient(kase map[string]any) *sdk.ProjectNameSDK {
	res, _ := kase["res"].([]any)
	opts := map[string]any{
		"test":    map[string]any{"active": true},
		"utility": map[string]any{"fetcher": fcFetcher(res)},
	}
	if f, ok := kase["feature"]; ok {
		opts["feature"] = f
	}
	return newClient(opts)
}

// fcCandidates lists the operations this SDK declares, in a stable order.
//
// The corpus cannot name an entity - it is shared by SDKs with none in common
// - so the runner finds them here. An entity accessor is a client method
// taking one options map and returning something that answers GetName().
func fcCandidates(client *sdk.ProjectNameSDK) []fcOp {
	out := []fcOp{}

	cv := reflect.ValueOf(client)
	ct := cv.Type()
	mapType := reflect.TypeOf(map[string]any{})

	names := []string{}
	byName := map[string]reflect.Value{}

	for i := 0; i < ct.NumMethod(); i++ {
		m := ct.Method(i)
		mt := m.Type
		// (receiver, entopts) -> entity
		if mt.NumIn() != 2 || mt.NumOut() != 1 || mt.In(1) != mapType {
			continue
		}
		ent := cv.Method(i).Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
		if !ent.IsValid() || (ent.Kind() == reflect.Ptr && ent.IsNil()) {
			continue
		}
		gn := ent.MethodByName("GetName")
		if !gn.IsValid() || gn.Type().NumIn() != 0 || gn.Type().NumOut() != 1 ||
			gn.Type().Out(0).Kind() != reflect.String {
			continue
		}
		entname := gn.Call(nil)[0].String()
		if entname == "" {
			continue
		}
		names = append(names, entname)
		byName[entname] = ent
		_ = m
	}

	// Sorted, so the choice of operation is stable across runs.
	for i := 0; i < len(names); i++ {
		for j := i + 1; j < len(names); j++ {
			if names[j] < names[i] {
				names[i], names[j] = names[j], names[i]
			}
		}
	}

	for _, entname := range names {
		ent := byName[entname]
		for _, opname := range featureCorpusOps {
			om := ent.MethodByName(opname)
			if !om.IsValid() || om.Type().NumIn() != 2 || om.Type().NumOut() != 2 {
				continue
			}
			out = append(out, fcOp{
				key:      entname + "." + strings.ToLower(opname),
				accessor: entname,
				method:   opname,
			})
		}
	}

	// SAFE OPS FIRST — see the ts harness for the reasoning: the cache stores
	// only successful GETs, so an SDK whose first usable op is a `create`
	// (POST) can never satisfy "a hit served from cache costs nothing".
	safe := map[string]int{"list": 0, "load": 1}
	rank := func(o fcOp) int {
		if r, ok := safe[strings.ToLower(o.method)]; ok {
			return r
		}
		return 2
	}
	sort.SliceStable(out, func(i, j int) bool {
		if rank(out[i]) != rank(out[j]) {
			return rank(out[i]) < rank(out[j])
		}
		return out[i].key < out[j].key
	})
	return out
}

// fcInvoke performs one operation on a client, by entity name and method.
func fcInvoke(client *sdk.ProjectNameSDK, op fcOp, arg map[string]any, ctrl map[string]any) error {
	cv := reflect.ValueOf(client)
	ct := cv.Type()
	mapType := reflect.TypeOf(map[string]any{})

	for i := 0; i < ct.NumMethod(); i++ {
		mt := ct.Method(i).Type
		if mt.NumIn() != 2 || mt.NumOut() != 1 || mt.In(1) != mapType {
			continue
		}
		ent := cv.Method(i).Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
		gn := ent.MethodByName("GetName")
		if !gn.IsValid() || gn.Type().NumIn() != 0 || gn.Type().NumOut() != 1 ||
			gn.Type().Out(0).Kind() != reflect.String {
			continue
		}
		if gn.Call(nil)[0].String() != op.accessor {
			continue
		}
		om := ent.MethodByName(op.method)
		if !om.IsValid() {
			return fmt.Errorf("no method %s on entity %s", op.method, op.accessor)
		}
		rets := om.Call([]reflect.Value{
			reflect.ValueOf(arg),
			reflect.ValueOf(ctrl),
		})
		if err, ok := rets[1].Interface().(error); ok && err != nil {
			return err
		}
		return nil
	}
	return fmt.Errorf("no entity accessor for %s", op.accessor)
}

// fcUsableOps picks operations by DRIVING them: an op is usable when it
// completes against a plain 200 with no feature active. Declared operations
// are not all callable with no arguments (a required path parameter, a body),
// and a case failing for that reason would read as a feature defect.
func fcUsableOps(want int) []fcOp {
	picked := []fcOp{}
	probe := fcClient(map[string]any{})
	for _, cand := range fcCandidates(probe) {
		client := fcClient(map[string]any{})
		if err := fcInvoke(client, cand, map[string]any{}, map[string]any{}); err != nil {
			continue
		}
		picked = append(picked, cand)
		if len(picked) >= want {
			break
		}
	}
	return picked
}

// fcResolve replaces #OPn throughout a case, keys included.
func fcResolve(node any, tokens map[string]string) any {
	switch v := node.(type) {
	case string:
		out := v
		for tok, val := range tokens {
			out = strings.ReplaceAll(out, tok, val)
		}
		return out
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = fcResolve(item, tokens)
		}
		return out
	case map[string]any:
		out := map[string]any{}
		for k, item := range v {
			key, _ := fcResolve(k, tokens).(string)
			out[key] = fcResolve(item, tokens)
		}
		return out
	}
	return node
}

// fcTokensUsed reports the highest #OPn a case mentions. A case wanting more
// operations than this SDK offers is skipped rather than failed.
func fcTokensUsed(kase map[string]any) int {
	raw, err := json.Marshal(kase)
	if err != nil {
		return 0
	}
	max := 0
	s := string(raw)
	for i := 0; i+4 < len(s); i++ {
		if s[i:i+3] != "#OP" {
			continue
		}
		n := 0
		j := i + 3
		for j < len(s) && s[j] >= '0' && s[j] <= '9' {
			n = n*10 + int(s[j]-'0')
			j++
		}
		if n > max {
			max = n
		}
	}
	return max
}

func fcNum(v any) (float64, bool) {
	switch n := v.(type) {
	case float64:
		return n, true
	case float32:
		return float64(n), true
	case int:
		return float64(n), true
	case int64:
		return float64(n), true
	case json.Number:
		f, err := n.Float64()
		return f, err == nil
	}
	return 0, false
}

type fcReporter interface {
	Helper()
	Errorf(format string, args ...any)
}

func fcSubset(t fcReporter, actual any, expect any, path string) {
	t.Helper()

	if em, ok := expect.(map[string]any); ok {
		for k, want := range em {
			got, found := fcMember(actual, k)
			if !found {
				t.Errorf("%s.%s: no such member", path, k)
				continue
			}
			fcSubset(t, got, want, path+"."+k)
		}
		return
	}

	if wn, ok := fcNum(expect); ok {
		gn, ok := fcNum(actual)
		if !ok {
			t.Errorf("%s: expected number %v, got %v", path, expect, actual)
			return
		}
		// Money is float arithmetic; compare with a tolerance far below any
		// amount a case states.
		if diff := gn - wn; diff > 1e-9 || diff < -1e-9 {
			t.Errorf("%s: got %v, want %v", path, gn, wn)
		}
		return
	}

	if fmt.Sprintf("%v", actual) != fmt.Sprintf("%v", expect) {
		t.Errorf("%s: got %v, want %v", path, actual, expect)
	}
}

// fcMember reads one member from a struct (by capitalised field name), a
// pointer to one, or a map (by key).
func fcMember(actual any, key string) (any, bool) {
	if actual == nil {
		return nil, false
	}
	v := reflect.ValueOf(actual)
	for v.Kind() == reflect.Ptr || v.Kind() == reflect.Interface {
		if v.IsNil() {
			return nil, false
		}
		v = v.Elem()
	}

	switch v.Kind() {
	case reflect.Map:
		mv := v.MapIndex(reflect.ValueOf(key))
		if !mv.IsValid() {
			return nil, false
		}
		return mv.Interface(), true
	case reflect.Struct:
		f := v.FieldByName(strings.ToUpper(key[:1]) + key[1:])
		if !f.IsValid() {
			return nil, false
		}
		return f.Interface(), true
	}
	return nil, false
}

// A binary slot the corpus can drive: the first read slot, by entity then
// slot name, whose entity can also write one. `#SLOT1` names it, and `#MEDIA`
// is the media type its read declares.
type fcSlotRef struct {
	entity string
	slot   string
	media  string
	params map[string]any
}

// The handle a slot's Binary method answers, as far as the corpus drives it.
type fcBinaryHandle interface {
	Bytes(gctx context.Context, opts map[string]any, ctrl map[string]any) ([]byte, error)
	Put(gctx context.Context, source any, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	Info() map[string]any
}

var fcParamRe = regexp.MustCompile(`^\{(.+)\}$`)

func fcPoints(ops map[string]any, name string) []map[string]any {
	op, _ := ops[name].(map[string]any)
	list, _ := op["points"].([]any)
	out := []map[string]any{}
	for _, pt := range list {
		if m, ok := pt.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func fcSlotOf(point map[string]any) string {
	sel, _ := point["select"].(map[string]any)
	if action, ok := sel["$action"]; ok && nil != action {
		return fmt.Sprint(action)
	}
	return ""
}

func fcRawBinary(part any) bool {
	m, _ := part.(map[string]any)
	binary, _ := m["binary"].(bool)
	return "raw" == m["kind"] && binary
}

func fcSlotFor(client *sdk.ProjectNameSDK) *fcSlotRef {
	config := sdk.SharedConfig()
	entities, _ := config["entity"].(map[string]any)
	have := map[string]bool{}
	for _, op := range fcCandidates(client) {
		have[op.accessor] = true
	}
	names := []string{}
	for name := range entities {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		if !have[name] {
			continue
		}
		entity, _ := entities[name].(map[string]any)
		ops, _ := entity["op"].(map[string]any)
		writes := map[string]bool{}
		for _, opname := range []string{"update", "patch", "create"} {
			for _, pt := range fcPoints(ops, opname) {
				if fcRawBinary(pt["body"]) {
					writes[fcSlotOf(pt)] = true
				}
			}
		}
		reads := []map[string]any{}
		for _, pt := range fcPoints(ops, "load") {
			if fcRawBinary(pt["response"]) {
				reads = append(reads, pt)
			}
		}
		sort.SliceStable(reads, func(i, j int) bool { return fcSlotOf(reads[i]) < fcSlotOf(reads[j]) })
		for _, read := range reads {
			if !writes[fcSlotOf(read)] {
				continue
			}
			params := map[string]any{}
			parts, _ := read["parts"].([]any)
			for _, part := range parts {
				if m := fcParamRe.FindStringSubmatch(fmt.Sprint(part)); nil != m {
					params[m[1]] = "p1"
				}
			}
			response, _ := read["response"].(map[string]any)
			return &fcSlotRef{entity: name, slot: fcSlotOf(read),
				media: fmt.Sprint(response["media"]), params: params}
		}
	}
	return nil
}

// The text a case states as a string or as a repeat rule.
func fcCaseText(body any) string {
	if text, ok := body.(string); ok {
		return text
	}
	if m, ok := body.(map[string]any); ok && nil != m["repeat"] {
		times, _ := fcNum(m["times"])
		return strings.Repeat(fmt.Sprint(m["repeat"]), int(times))
	}
	return ""
}

// A scripted transport for byte bodies, answering as the real fetcher does:
// a raw success body as a reader, anything else as text with a JSON thunk.
// Every request is kept as it was sent.
func fcBytesFetcher(res []any, sent *[]map[string]any) sdk.FetcherFunc {
	n := -1
	return func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		n++
		headers := map[string]any{}
		if h, ok := fetchdef["headers"].(map[string]any); ok {
			for k, v := range h {
				headers[strings.ToLower(k)] = fmt.Sprint(v)
			}
		}
		body := ""
		switch b := fetchdef["body"].(type) {
		case string:
			body = b
		case []byte:
			body = string(b)
		case io.Reader:
			whole, err := io.ReadAll(b)
			if err != nil {
				return nil, err
			}
			body = string(whole)
		case nil:
		default:
			body = fmt.Sprint(b)
		}
		*sent = append(*sent, map[string]any{"headers": headers, "body": body})

		spec := map[string]any{}
		if 0 < len(res) {
			i := n
			if i >= len(res) {
				i = len(res) - 1
			}
			spec, _ = res[i].(map[string]any)
		}
		status := 200
		if s, ok := fcNum(spec["status"]); ok {
			status = int(s)
		}
		statusText := "OK"
		if status >= 400 {
			statusText = "ERR"
		}
		answer := map[string]any{}
		if h, ok := spec["headers"].(map[string]any); ok {
			for k, v := range h {
				answer[strings.ToLower(k)] = fmt.Sprint(v)
			}
		}
		text := fcCaseText(spec["body"])
		if nil != ctx && status < 400 {
			if response, _ := ctx.Point["response"].(map[string]any); "raw" == response["kind"] {
				return map[string]any{
					"status":     status,
					"statusText": statusText,
					"headers":    answer,
					"body":       io.NopCloser(bytes.NewReader([]byte(text))),
				}, nil
			}
		}
		var parsed any
		unreadable := false
		if "" != strings.TrimSpace(text) {
			unreadable = nil != json.Unmarshal([]byte(text), &parsed)
		}
		return map[string]any{
			"status":     status,
			"statusText": statusText,
			"headers":    answer,
			"json":       (func() any)(func() any { return parsed }),
			"body":       text,
			"unreadable": unreadable,
		}, nil
	}
}

// fcEntity is the entity named, as its client accessor answers it.
func fcEntity(client *sdk.ProjectNameSDK, name string) reflect.Value {
	cv := reflect.ValueOf(client)
	mapType := reflect.TypeOf(map[string]any{})
	for i := 0; i < cv.Type().NumMethod(); i++ {
		mt := cv.Type().Method(i).Type
		if mt.NumIn() != 2 || mt.NumOut() != 1 || mt.In(1) != mapType {
			continue
		}
		ent := cv.Method(i).Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
		for reflect.Interface == ent.Kind() && !ent.IsNil() {
			ent = ent.Elem()
		}
		gn := ent.MethodByName("GetName")
		if gn.IsValid() && gn.Type().NumIn() == 0 && gn.Type().NumOut() == 1 &&
			gn.Type().Out(0).Kind() == reflect.String && name == gn.Call(nil)[0].String() {
			return ent
		}
	}
	return reflect.Value{}
}

// A feature.binary case: one handle call on #SLOT1, and what it resolved to,
// what it refused with, what the handle records, and what was sent. Every
// failure names the case.
func fcRunBinaryCase(kase map[string]any, ref *fcSlotRef) []string {
	label := fmt.Sprint(kase["name"])
	failed := []string{}
	fail := func(format string, args ...any) {
		failed = append(failed, label+": "+fmt.Sprintf(format, args...))
	}

	res, _ := kase["res"].([]any)
	if 0 == len(res) {
		res = []any{map[string]any{"status": 200, "body": ""}}
	}
	sent := []map[string]any{}
	opts := map[string]any{}
	if o, ok := kase["options"].(map[string]any); ok {
		for k, v := range o {
			opts[k] = v
		}
	}
	opts["test"] = map[string]any{"active": true}
	opts["feature"] = kase["feature"]
	opts["utility"] = map[string]any{"fetcher": fcBytesFetcher(res, &sent)}
	client, err := sdk.NewProjectNameSDK(opts)
	if nil != err {
		fail("client: %v", err)
		return failed
	}

	ent := fcEntity(client, ref.entity)
	if !ent.IsValid() {
		fail("no entity %s", ref.entity)
		return failed
	}
	for _, method := range []string{"Data", "Match"} {
		ent.MethodByName(method).Call([]reflect.Value{reflect.ValueOf(any(ref.params))})
	}
	bm := ent.MethodByName("Binary")
	if !bm.IsValid() || 1 < bm.Type().NumIn() || 1 != bm.Type().NumOut() {
		fail("entity %s has no Binary handle", ref.entity)
		return failed
	}
	args := []reflect.Value{}
	if 1 == bm.Type().NumIn() {
		args = append(args, reflect.ValueOf(ref.slot))
	}
	handle, ok := bm.Call(args)[0].Interface().(fcBinaryHandle)
	if !ok {
		fail("the Binary handle does not answer Bytes, Put and Info")
		return failed
	}

	call, _ := kase["slot"].(map[string]any)
	callOpts, _ := call["opts"].(map[string]any)
	callCtrl, _ := call["ctrl"].(map[string]any)
	var got []byte
	if "put" == call["call"] {
		_, err = handle.Put(context.Background(), fcCaseText(call["source"]), callOpts, callCtrl)
	} else {
		got, err = handle.Bytes(context.Background(), callOpts, callCtrl)
	}

	out, _ := kase["out"].(map[string]any)
	if want, has := out["err"]; !has || nil == want {
		if nil != err {
			fail("failed unexpectedly: %v", err)
		}
	} else if nil == err {
		fail("was expected to fail, and did not")
	} else {
		var sdkerr *sdk.ProjectNameError
		errors.As(err, &sdkerr)
		code := fmt.Sprint(want)
		if strings.HasPrefix(code, "status:") {
			status, _ := strconv.Atoi(strings.TrimPrefix(code, "status:"))
			if nil == sdkerr || status != sdkerr.Status {
				fail("wrong status: got %v, want %d", err, status)
			}
		} else if nil == sdkerr || code != sdkerr.Code {
			fail("wrong error code: got %v, want %q", err, code)
		}
	}

	sub := &fcFailures{}
	if want, has := out["bytes"]; has {
		if string(got) != fcCaseText(want) {
			fail("bytes: got %q, want %q", string(got), fcCaseText(want))
		}
	}
	if want, has := out["info"]; has {
		fcSubset(sub, handle.Info(), want, label+": info")
	}
	if want, has := out["sent"]; has {
		if count, isnum := fcNum(want); isnum {
			if int(count) != len(sent) {
				fail("requests sent: got %d, want %d", len(sent), int(count))
			}
		} else if 0 == len(sent) {
			fail("nothing was sent")
		} else {
			fcSubset(sub, sent[len(sent)-1], want, label+": sent")
		}
	}
	return append(failed, sub.msgs...)
}

// fcFailures collects what fcSubset reports, so a case's failures are
// listed under the case.
type fcFailures struct {
	msgs []string
}

func (f *fcFailures) Helper() {}

func (f *fcFailures) Errorf(format string, args ...any) {
	f.msgs = append(f.msgs, fmt.Sprintf(format, args...))
}

// fcRunBinary runs the feature.binary section against the first slot found.
func fcRunBinary(t *testing.T, cases []any) {
	ref := fcSlotFor(fcClient(map[string]any{}))
	if nil == ref {
		t.Logf("feature.binary: this SDK has no binary slot to drive")
		t.Skip("this SDK has no binary slot the corpus can drive")
	}
	tokens := map[string]string{"#SLOT1": ref.slot, "#MEDIA": ref.media}
	ran := 0
	failed := []string{}
	for _, raw := range cases {
		kase, _ := fcResolve(raw, tokens).(map[string]any)
		if nil == kase {
			continue
		}
		ran++
		failed = append(failed, fcRunBinaryCase(kase, ref)...)
	}
	t.Logf("feature.binary: ran %d of %d case(s) against slot %q", ran, len(cases), ref.slot)
	if 0 == ran {
		t.Fatalf("every feature.binary case was skipped")
	}
	for _, msg := range failed {
		t.Errorf("%s", msg)
	}
}

func fcRecord(client *sdk.ProjectNameSDK, name string) any {
	for _, f := range client.Features {
		if f.GetName() == name {
			return f
		}
	}
	return nil
}

// fcMissingFeature names the first feature a case composes that this SDK
// does not generate, probed as a section's own feature is. Such a case is
// skipped rather than failed.
func fcMissingFeature(kase map[string]any, have map[string]bool) string {
	var names []string
	switch f := kase["feature"].(type) {
	case []any:
		for _, one := range f {
			if m, ok := one.(map[string]any); ok {
				if n, ok := m["name"].(string); ok {
					names = append(names, n)
				}
			}
		}
	case map[string]any:
		for n := range f {
			names = append(names, n)
		}
		sort.Strings(names)
	}

	for _, name := range names {
		known, seen := have[name]
		if !seen {
			probe := fcClient(map[string]any{
				"feature": []any{map[string]any{"name": name, "active": true}},
			})
			known = fcRecord(probe, name) != nil
			have[name] = known
		}
		if !known {
			return name
		}
	}
	return ""
}

func TestFeatureCorpus(t *testing.T) {
	spec := loadTestSpec(t)

	featureSection := getSpec(spec, "feature")
	if featureSection == nil {
		t.Skip("this project's test.json has no `feature` section - recompile the corpus (create-sdkgen .sdk/test/feature/) to run these cases")
	}

	ops := fcUsableOps(2)
	have := map[string]bool{}

	// With every operation needing an argument there is nothing to drive:
	// skip and say so, as the clean test does, rather than fail.
	if len(ops) == 0 {
		t.Skip("no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive")
	}

	featureCorpusNames := make([]string, 0, len(featureSection))
	for name := range featureSection {
		featureCorpusNames = append(featureCorpusNames, name)
	}
	sort.Strings(featureCorpusNames)

	for _, name := range featureCorpusNames {
		name := name
		t.Run(name, func(t *testing.T) {
			section, _ := featureSection[name].(map[string]any)
			if section == nil {
				t.Skipf("no corpus section for %s", name)
			}

			basic, _ := section["basic"].(map[string]any)
			cases, _ := basic["set"].([]any)
			if len(cases) == 0 {
				t.Fatalf("corpus section feature.%s ran ZERO cases - a renamed "+
					"section or an emptied fixture must fail loudly", name)
			}

			// Only run what this SDK actually has, the same rule the rest of
			// the feature tests use. Probed by ACTIVATING it: the feature
			// defaults to inactive, so an idle client never constructs it and
			// its absence from Features says nothing about the SDK.
			probe := fcClient(map[string]any{
				"feature": []any{map[string]any{"name": name, "active": true}},
			})
			if fcRecord(probe, name) == nil {
				t.Logf("feature.%s: inert (this SDK does not generate the feature)", name)
				t.Skipf("this SDK was generated without the %s feature", name)
			}

			if "binary" == name {
				fcRunBinary(t, cases)
				return
			}

			ran := 0
			for _, raw := range cases {
				kase, _ := raw.(map[string]any)
				if kase == nil {
					continue
				}

				need := fcTokensUsed(kase)
				if need > len(ops) {
					t.Logf("skip %q: needs %d operations, this SDK offers %d",
						kase["name"], need, len(ops))
					continue
				}

				if missing := fcMissingFeature(kase, have); missing != "" {
					t.Logf("skip %q: needs the %s feature, which this SDK does not generate",
						kase["name"], missing)
					continue
				}

				tokens := map[string]string{}
				for i := 0; i < need; i++ {
					tokens[fmt.Sprintf("#OP%d", i+1)] = ops[i].key
				}
				resolved, _ := fcResolve(kase, tokens).(map[string]any)

				byKey := map[string]fcOp{}
				for _, o := range ops {
					byKey[o.key] = o
				}

				client := fcClient(resolved)
				label, _ := resolved["name"].(string)

				steps, _ := resolved["op"].([]any)
				for _, rawstep := range steps {
					step, _ := rawstep.(map[string]any)
					if step == nil {
						continue
					}
					opkey, _ := step["op"].(string)
					op, ok := byKey[opkey]
					if !ok {
						t.Errorf("%s: no operation %s", label, opkey)
						continue
					}
					ctrl := map[string]any{}
					if c, ok := step["ctrl"].(map[string]any); ok {
						ctrl = c
					}

					arg := map[string]any{}
					if action, ok := step["action"].(string); ok {
						arg["$action"] = action
					}

					err := fcInvoke(client, op, arg, ctrl)
					wanterr, haserr := step["err"]

					if !haserr {
						if err != nil {
							t.Errorf("%s: %s failed unexpectedly: %v", label, opkey, err)
						}
						continue
					}
					if err == nil {
						t.Errorf("%s: %s was expected to fail, and did not", label, opkey)
						continue
					}
					if code, ok := wanterr.(string); ok {
						// The CODE, not the message. The message is prefixed
						// and humanised by makeError, so matching its text
						// would pass on any error that happened to mention
						// the word.
						got := ""
						var sdkerr *sdk.ProjectNameError
						if errors.As(err, &sdkerr) {
							got = sdkerr.Code
						}
						if got != code {
							t.Errorf("%s: wrong error code: got %q (%v), want %q",
								label, got, err, code)
						}
					}
				}

				fcSubset(t, fcRecord(client, name), resolved["out"], label+": _"+name)
				ran++
			}

			if ran == 0 {
				t.Fatalf("every feature.%s case was skipped", name)
			}
			// Say how many ran. A partial run is legitimate (an SDK with one
			// operation skips the cases needing two) but it should be visible
			// rather than inferred from a green tick.
			t.Logf("feature.%s: ran %d of %d case(s) against %d operation(s)",
				name, ran, len(cases), len(ops))
		})
	}
}
