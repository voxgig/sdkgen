package sdktest

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"reflect"
	"regexp"
	"runtime/debug"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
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
	path     string // where its request went, for an operation of a pair
}

// fcFetcher builds a scripted transport from a case's `res` list. Responses
// are consumed in order and the last one repeats, so a case that does not
// care how many attempts happen need only declare one. Each URL it is sent is
// kept in sent, with the time it was sent and its method, headers and body; a
// `cut` response is one whose body stops before its end.
func fcFetcher(res []any, sent *fcSent) sdk.FetcherFunc {
	n := -1
	return func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		sent.mu.Lock()
		n++
		at := n
		sent.at = append(sent.at, time.Now().UnixMilli())
		sent.url = append(sent.url, fullurl)
		reqheaders, _ := fetchdef["headers"].(map[string]any)
		reqmethod, _ := fetchdef["method"].(string)
		sent.got = append(sent.got, fcGot{method: reqmethod, headers: reqheaders, body: fetchdef["body"]})
		sent.mu.Unlock()
		var spec map[string]any
		if len(res) > 0 {
			i := at
			if i >= len(res) {
				i = len(res) - 1
			}
			spec, _ = res[i].(map[string]any)
		}
		if spec == nil {
			spec = map[string]any{}
		}

		// A delay answers that many ms later, or fails once the request's
		// context is done, as the SDK's own transport does.
		if d, ok := fcNum(spec["delay"]); ok {
			signal, _ := fetchdef["signal"].(context.Context)
			if signal == nil {
				signal = context.Background()
			}
			select {
			case <-time.After(time.Duration(d) * time.Millisecond):
			case <-signal.Done():
				return nil, signal.Err()
			}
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

		if cut, _ := spec["cut"].(bool); cut {
			return map[string]any{
				"status":     status,
				"statusText": statusText,
				"headers":    headers,
				"json":       (func() any)(func() any { return nil }),
				"body":       string(raw[:len(raw)/2]),
				"unreadable": true,
			}, nil
		}

		return map[string]any{
			"status":     status,
			"statusText": statusText,
			"headers":    headers,
			"json":       (func() any)(func() any { return body }),
			"body":       string(raw),
		}, nil
	}
}

// fcSent records each request the transport saw, and when.
type fcSent struct {
	mu  sync.Mutex
	at  []int64
	url []string
	got []fcGot
}

type fcGot struct {
	method  string
	headers map[string]any
	body    any
}

// A `direct` step's stand-in for an operation.
var fcDirect = fcOp{key: "direct", method: "direct"}

// fcBusiest is the most requests seen in any window of ms.
func (sent *fcSent) fcBusiest(ms int64) int {
	most := 0
	for _, from := range sent.at {
		n := 0
		for _, t := range sent.at {
			if from <= t && t < from+ms {
				n++
			}
		}
		if n > most {
			most = n
		}
	}
	return most
}

func fcClient(kase map[string]any) *sdk.ProjectNameSDK {
	return fcClientSent(kase, &fcSent{})
}

func fcClientSent(kase map[string]any, sent *fcSent) *sdk.ProjectNameSDK {
	res, _ := kase["res"].([]any)
	return newClient(fcOptions(kase, fcFetcher(res, sent)))
}

// A case's `options` are client options beside its features: a credential,
// a seam, even `test` itself. A key a token became is a dotted path.
func fcOptions(kase map[string]any, fetcher any) map[string]any {
	opts := map[string]any{}
	place(opts, pathOf("test.active"), true)
	given := map[string]any{}
	options := core.ToMapAny(kase["options"])
	for _, key := range fcKeys(options) {
		place(given, key, options[key])
	}
	fcExtended(given)
	for k, v := range given {
		opts[k] = v
	}
	fcServerVariables(opts)
	fcScripted(opts, kase["feature"])
	place(opts, pathOf("utility"), map[string]any{"fetcher": fetcher}, true)
	// Outside test mode each required option is set, but the one a refusal names.
	left := ""
	refused, _ := kase["refused"].(string)
	if m := fcRequiredRe.FindStringSubmatch(refused); nil != m {
		left = m[1]
	}
	return filled(opts, left)
}

var fcRequiredRe = regexp.MustCompile(`the (\S+) option is required`)

var fcServerVarRe = regexp.MustCompile(`\{([A-Za-z0-9_]+)\}`)

// A live client is refused without a server variable its base URL names and
// the API leaves empty, so each one a case leaves out takes test mode's value.
func fcServerVariables(opts map[string]any) {
	if false != core.OptionWalk(opts, pathOf("test.active")) {
		return
	}
	own := core.ToMapAny(sdk.MakeConfig()["options"])
	base, given := core.OptionWalk(opts, pathOf("base")).(string)
	if !given {
		base, _ = core.OptionWalk(own, pathOf("base")).(string)
	}
	unset := func(val any) bool { return nil == val || "" == val }
	for _, m := range fcServerVarRe.FindAllStringSubmatch(base, -1) {
		path := pathOf("server.variable") + "." + m[1]
		if unset(core.OptionWalk(opts, path)) && unset(core.OptionWalk(own, path)) {
			place(opts, path, "test-"+m[1])
		}
	}
}

// A case's features, and off where the case does not name it: the mock
// transport, so test mode answers from the case's script, and each feature the
// project starts for every client.
func fcScripted(opts map[string]any, feature any) {
	carried, _ := sdk.MakeConfig()["feature"].(map[string]any)
	list, _ := feature.([]any)
	byName, mapped := feature.(map[string]any)
	named := map[string]bool{}
	for _, item := range list {
		entry, _ := item.(map[string]any)
		name, _ := entry["name"].(string)
		named[name] = true
	}
	outList := append([]any{}, list...)
	outMap := map[string]any{}
	for name, own := range byName {
		named[name] = true
		outMap[name] = own
	}
	off := map[string]any{}
	for _, name := range fcKeys(carried) {
		on := !mapped
		if "test" != name {
			on = turnedOn(map[string]any{}, name)
		}
		if !on || named[name] {
			continue
		}
		path := pathOf("feature." + name + ".active")
		own := pathOf("feature") + "." + name + "."
		if strings.HasPrefix(path, own) {
			place(off, name+"."+path[len(own):], false)
		} else {
			place(opts, path, false)
		}
	}
	for _, name := range fcKeys(off) {
		entry := map[string]any{"name": name}
		for key, val := range core.ToMapAny(off[name]) {
			entry[key] = val
		}
		outMap[name] = off[name]
		outList = append(outList, entry)
	}
	if mapped {
		feature = outMap
	} else if 0 < len(outList) {
		feature = outList
	}
	if nil != feature {
		place(opts, pathOf("feature"), feature, true)
	}
}

// An `extend` entry a case names becomes a feature of that name whose stages
// do nothing, as an instance a caller extends the client with.
func fcExtended(given map[string]any) {
	keys := strings.Split(pathOf("extend"), ".")
	holder := given
	for _, key := range keys[:len(keys)-1] {
		if holder, _ = holder[key].(map[string]any); nil == holder {
			return
		}
	}
	list, _ := holder[keys[len(keys)-1]].([]any)
	if nil == list {
		return
	}
	out := make([]any, len(list))
	for i, item := range list {
		out[i] = item
		if name, ok := core.ToMapAny(item)["name"].(string); ok {
			carrier := sdk.NewBaseFeature()
			carrier.Name = name
			out[i] = carrier
		}
	}
	holder[keys[len(keys)-1]] = out
}

func fcKeys(m map[string]any) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// A case names an option by its id, or a path it was set at, and may give it
// in a former form: each is placed where this SDK sets it, before tokens are
// read, so a token stays as the case wrote it.
func fcTranslated(kase map[string]any) map[string]any {
	given := map[string]any{}
	for k, v := range core.ToMapAny(kase["options"]) {
		given[k] = v
	}
	if f, has := kase["feature"]; has {
		given["feature"] = f
	}
	options := translated(given)
	keys := strings.Split(pathOf("feature"), ".")
	holder := options
	for _, key := range keys[:len(keys)-1] {
		if holder, _ = holder[key].(map[string]any); nil == holder {
			break
		}
	}
	out := map[string]any{}
	for k, v := range kase {
		out[k] = v
	}
	delete(out, "feature")
	if nil != holder {
		if feature, has := holder[keys[len(keys)-1]]; has {
			out["feature"] = feature
			delete(holder, keys[len(keys)-1])
		}
	}
	out["options"] = options
	return out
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
func fcInvoke(client *sdk.ProjectNameSDK, op fcOp, ctrl map[string]any) error {
	return fcInvokeArgs(client, op, map[string]any{}, ctrl)
}

func fcInvokeArgs(client *sdk.ProjectNameSDK, op fcOp, args map[string]any, ctrl map[string]any) error {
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
			reflect.ValueOf(args),
			reflect.ValueOf(ctrl),
		})
		if err, ok := rets[1].Interface().(error); ok && err != nil {
			return err
		}
		return nil
	}
	return fmt.Errorf("no entity accessor for %s", op.accessor)
}

// fcRequestSent is the method and the path of the request an operation sends
// against a plain 200 with no feature active; "" where the call does not
// complete.
func fcRequestSent(cand fcOp, args map[string]any) (string, string) {
	sent := &fcSent{}
	err := fcInvokeArgs(fcClientSent(map[string]any{}, sent), cand, args, map[string]any{})
	if err != nil || len(sent.got) == 0 {
		return "", ""
	}
	path := sent.url[0]
	if end := strings.IndexAny(path, "?#"); end >= 0 {
		path = path[:end]
	}
	return sent.got[0].method, strings.TrimRight(path, "/")
}

// fcUsableOps picks operations by DRIVING them. Declared operations are not
// all callable with no arguments (a required path parameter, a body), and a
// case failing for that reason would read as a feature defect. So would one
// driving an op that a feature of the case does not act on.
func fcUsableOps(want int, acts fcActs, fits func(cand fcOp, path string) bool) []fcOp {
	picked := []fcOp{}
	each := func(lists [][]string, val string) bool {
		return !slices.ContainsFunc(lists, func(list []string) bool { return !slices.Contains(list, val) })
	}
	probe := fcClient(map[string]any{})
	for _, cand := range fcCandidates(probe) {
		if !each(acts.ops, strings.ToLower(cand.method)) {
			continue
		}
		if acts.numbered && !fcPagesByNumber(probe, cand) {
			continue
		}
		if acts.whole && !fcAnswersWhole(probe, cand) {
			continue
		}
		method, path := fcRequestSent(cand, map[string]any{})
		if method == "" || !each(acts.methods, method) || (fits != nil && !fits(cand, path)) {
			continue
		}
		picked = append(picked, cand)
		if len(picked) >= want {
			break
		}
	}
	return picked
}

// fcActs is what some features act on: a list for each `ops` option, which
// names operations, and for each `methods` option, which names request methods.
// The cases of `paging` script a list that is asked for by page number, and
// those of `streaming` an answer that is the list alone.
type fcActs struct {
	ops, methods    [][]string
	numbered, whole bool
}

func fcActsOn(features []string) fcActs {
	named := func(key string) [][]string {
		out := [][]string{}
		for _, feature := range features {
			if vals, ok := fcAt(sdk.SharedConfig(), "feature", feature, "options", key).([]any); ok {
				list := []string{}
				for _, val := range vals {
					list = append(list, fmt.Sprint(val))
				}
				out = append(out, list)
			}
		}
		return out
	}
	return fcActs{ops: named("ops"), methods: named("methods"),
		numbered: slices.Contains(features, "paging") && fhHasFeature("paging"),
		whole:    slices.Contains(features, "streaming") && fhHasFeature("streaming")}
}

func fcAt(node any, path ...string) any {
	for _, key := range path {
		m, _ := node.(map[string]any)
		node = m[key]
	}
	return node
}

// fcPagesByNumber says whether every endpoint of an operation is asked for by
// page number and keeps the parts of a page where the cases of `paging` script
// them.
func fcPagesByNumber(client *sdk.ProjectNameSDK, op fcOp) bool {
	for _, point := range fcPoints(client, op) {
		at := func(part string) string {
			path, _ := fcAt(point, "transform", "page", part).(string)
			return strings.ReplaceAll(path, "`", "")
		}
		query, _ := fcAt(point, "args", "query").([]any)
		inQuery := func(name string) bool {
			return slices.ContainsFunc(query, func(arg any) bool {
				return fcAt(arg, "name") == name || fcAt(arg, "orig") == name
			})
		}
		body, _ := fcAt(point, "fields").([]any)
		if fcAt(point, "kind") == "graphql" || at("cursor") != "" ||
			!slices.Contains([]string{"", "body.next"}, at("next")) ||
			!slices.Contains([]string{"", "body.has_more"}, at("more")) ||
			slices.Contains(body, any("page")) || slices.Contains(body, any("cursor")) ||
			(inQuery("cursor") && !inQuery("page")) {
			return false
		}
	}
	return true
}

// fcAnswersWhole says whether every endpoint of an operation answers with its
// records alone, and not under a field of the body, as many APIs and all of
// GraphQL do.
func fcAnswersWhole(client *sdk.ProjectNameSDK, op fcOp) bool {
	for _, point := range fcPoints(client, op) {
		if res, _ := fcAt(point, "transform", "res").(string); res != "" && res != "`body`" {
			return false
		}
	}
	return true
}

// fcActingOps finds what a case may drive as `#OP1` and `#OP2`: each of its
// features acts on them.
func fcActingOps(found map[string][]fcOp, features ...string) []fcOp {
	acts := fcActsOn(features)
	key := fmt.Sprintf("%q %q %t %t", acts.ops, acts.methods, acts.numbered, acts.whole)
	if _, done := found[key]; !done {
		found[key] = fcUsableOps(2, acts, nil)
	}
	return found[key]
}

// fcDrops says whether a write to one path drops what a cache holds of
// another: the same path, one below it, or its parent.
func fcDrops(write, path string) bool {
	return path == write || strings.HasPrefix(path, write+"/") ||
		path == write[:max(0, strings.LastIndex(write, "/"))]
}

// fcPair is a read and a write of one entity (#READ, #WRITE), a read being
// sent as a GET and a write as anything else; item is a write of the same
// entity driven with fcItemArgs (#ITEM). In a case with a cache, each write
// drops the read.
type fcPair struct {
	read, write fcOp
	item        *fcOp
}

func fcUsablePair(cached bool) *fcPair {
	reads := []fcOp{}
	for _, cand := range fcCandidates(fcClient(map[string]any{})) {
		reading := cand.method == "List" || cand.method == "Load"
		own := func(r fcOp) bool { return r.accessor == cand.accessor }
		if !reading && !slices.ContainsFunc(reads, own) {
			continue
		}
		method, path := fcRequestSent(cand, map[string]any{})
		if method == "" || reading != (method == "GET") {
			continue
		}
		cand.path = path
		if reading {
			reads = append(reads, cand)
			continue
		}
		at := slices.IndexFunc(reads, func(r fcOp) bool {
			return own(r) && (!cached || fcDrops(path, r.path))
		})
		if at >= 0 {
			return &fcPair{read: reads[at], write: cand, item: fcUsableItem(reads[at], cached)}
		}
	}
	return nil
}

func fcUsableItem(read fcOp, cached bool) *fcOp {
	for _, cand := range fcCandidates(fcClient(map[string]any{})) {
		switch strings.ToLower(cand.method) {
		case "update", "patch", "remove":
		default:
			continue
		}
		if cand.accessor != read.accessor {
			continue
		}
		method, path := fcRequestSent(cand, fcItemArgs())
		if method != "" && method != "GET" && (!cached || fcDrops(path, read.path)) {
			return &cand
		}
	}
	return nil
}

func fcItemArgs() map[string]any {
	return map[string]any{"id": "corpus-item"}
}

// fcUsableOther finds #OTHER: an operation of another entity, one that every
// feature of the case acts on. In a case with a cache, the write of the pair
// drops nothing of it.
func fcUsableOther(pair *fcPair, acts fcActs, cached bool) *fcOp {
	found := fcUsableOps(1, acts, func(cand fcOp, path string) bool {
		return cand.accessor != pair.read.accessor && !(cached && fcDrops(pair.write.path, path))
	})
	if len(found) == 0 {
		return nil
	}
	return &found[0]
}

// fcPoints reads an operation's endpoints from the client's config.
func fcPoints(client *sdk.ProjectNameSDK, op fcOp) []any {
	entity, opname, _ := strings.Cut(op.key, ".")
	points, _ := fcAt(client.GetRootCtx().Config, "entity", entity, "op", opname, "points").([]any)
	return points
}

func fcAction(point any) (string, []any) {
	pm, _ := point.(map[string]any)
	sel, _ := pm["select"].(map[string]any)
	name, _ := sel["$action"].(string)
	exist, _ := sel["exist"].([]any)
	return name, exist
}

// fcUsableAction finds #ACTION and #ACTNAME: an operation with an action
// every endpoint carrying it needs a field for. An operation's only endpoint
// is taken without that check.
func fcUsableAction() (fcOp, string, bool) {
	probe := fcClient(map[string]any{})
	for _, cand := range fcCandidates(probe) {
		points := fcPoints(probe, cand)
		if len(points) < 2 {
			continue
		}
		for _, pt := range points {
			name, _ := fcAction(pt)
			every := name != ""
			for _, other := range points {
				if act, exist := fcAction(other); act == name && len(exist) == 0 {
					every = false
				}
			}
			if every {
				return cand, name, true
			}
		}
	}
	return fcOp{}, "", false
}

// fcUsableAlt finds #ALT and #ACCEPT: an operation whose one endpoint
// declares a response type beside its first, driven as fcUsableOps drives one.
func fcUsableAlt() (fcOp, string, bool) {
	probe := fcClient(map[string]any{})
	for _, cand := range fcCandidates(probe) {
		points := fcPoints(probe, cand)
		if len(points) != 1 {
			continue
		}
		pm, _ := points[0].(map[string]any)
		res, _ := pm["response"].(map[string]any)
		alts, _ := res["alternatives"].([]any)
		if len(alts) == 0 {
			continue
		}
		first, _ := alts[0].(map[string]any)
		accept, _ := first["media"].(string)
		if accept == "" {
			continue
		}
		if err := fcInvoke(fcClient(map[string]any{}), cand, map[string]any{}); err == nil {
			return cand, accept, true
		}
	}
	return fcOp{}, "", false
}

// fcSunk keeps what a case's #SINK and #FAILSINK functions are called with.
type fcSunk struct {
	mu  sync.Mutex
	got []any
}

// fcSinks turns each option written #SINK or #FAILSINK into a function that
// keeps what it is called with; #FAILSINK then panics.
func fcSinks(node any, sunk *fcSunk) any {
	switch v := node.(type) {
	case string:
		if v == "#SINK" || v == "#FAILSINK" {
			return func(value map[string]any) {
				sunk.mu.Lock()
				sunk.got = append(sunk.got, value)
				sunk.mu.Unlock()
				if v == "#FAILSINK" {
					panic("corpus sink failure")
				}
			}
		}
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = fcSinks(item, sunk)
		}
		return out
	case map[string]any:
		out := map[string]any{}
		for k, item := range v {
			out[k] = fcSinks(item, sunk)
		}
		return out
	}
	return node
}

// fcFromPageOne gives the cases of `paging` the usual names of the page and the
// cursor, and page 1 as the first. A model or a project can set others.
func fcFromPageOne(features any) any {
	list, _ := features.([]any)
	for _, item := range list {
		entry, _ := item.(map[string]any)
		if fcAt(entry, "name") != "paging" {
			continue
		}
		for key, val := range map[string]any{"start": 1, "param": map[string]any{"page": "page", "cursor": "cursor"}} {
			if _, set := entry[key]; !set {
				entry[key] = val
			}
		}
	}
	return features
}

// fcRefusal checks a `refused` case: construction fails, naming the text.
func fcRefusal(t *testing.T, kase map[string]any, label string) {
	t.Helper()
	want, _ := kase["refused"].(string)
	refusing := map[string]any{"options": kase["options"], "feature": fcSinks(kase["feature"], &fcSunk{}),
		"refused": kase["refused"]}
	_, err := sdk.NewProjectNameSDK(fcOptions(refusing, fcFetcher(nil, &fcSent{})))
	if err == nil {
		t.Errorf("%s: the client was built, want it refused naming %s", label, want)
	} else if !strings.Contains(err.Error(), want) {
		t.Errorf("%s: refused with %q, which does not name %s", label, err.Error(), want)
	}
}

// fcStreamArgs reads one operation through the entity's Stream, and reports
// how many items it yielded before it ended or failed.
func fcStreamArgs(client *sdk.ProjectNameSDK, op fcOp, args map[string]any, ctrl map[string]any) (int, error) {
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
		streamer, ok := ent.Interface().(interface {
			Stream(string, map[string]any, map[string]any) <-chan sdk.StreamItem
		})
		if !ok {
			return 0, fmt.Errorf("no Stream on entity %s", op.accessor)
		}
		items := 0
		for item := range streamer.Stream(strings.ToLower(op.method), args,
			map[string]any{"ctrl": ctrl}) {
			if item.Err != nil {
				return items, item.Err
			}
			items++
		}
		return items, nil
	}
	return 0, fmt.Errorf("no entity accessor for %s", op.accessor)
}

// fcShaped fails a field present in the wrong shape rather than skipping it,
// as the other runners do by comparing it.
func fcShaped[T any](t *testing.T, kase map[string]any, field string, label string) (T, bool) {
	t.Helper()
	var zero T
	raw, has := kase[field]
	if !has || nil == raw {
		return zero, false
	}
	val, ok := raw.(T)
	if !ok {
		t.Errorf("%s: %s has the wrong shape: %v", label, field, raw)
	}
	return val, ok
}

// fcCheckSent checks each request a case expects, in order: its path, its
// whole query, the headers it names, matched in any case and nil where one
// must be absent, its body, and the credential each scheme it names places.
// A path is compared without its leading slash, which an SDK with no base omits.
func fcCheckSent(t *testing.T, sent []string, got []fcGot, expect []any, label string,
	schemes []map[string]any) {
	t.Helper()
	if len(sent) != len(expect) {
		t.Errorf("%s: %d request(s) sent, want %d: %s", label, len(sent), len(expect),
			strings.Join(sent, " | "))
		return
	}
	for i, raw := range expect {
		want, _ := raw.(map[string]any)
		u, err := url.Parse(sent[i])
		if err != nil {
			t.Errorf("%s: request %d: %v", label, i, err)
			continue
		}
		if path, ok := want["path"].(string); ok &&
			strings.TrimLeft(u.Path, "/") != strings.TrimLeft(path, "/") {
			t.Errorf("%s: request %d path: got %q, want %q", label, i, u.Path, path)
		}
		if wq, ok := want["query"].(map[string]any); ok {
			got := map[string]any{}
			for k, v := range u.Query() {
				got[k] = v[len(v)-1]
			}
			if fmt.Sprintf("%v", got) != fmt.Sprintf("%v", wq) {
				t.Errorf("%s: request %d query: got %v, want %v", label, i, got, wq)
			}
		}
		if wh, ok := want["headers"].(map[string]any); ok {
			for name, wv := range wh {
				var gv any
				for k, v := range got[i].headers {
					if strings.EqualFold(k, name) {
						gv = v
					}
				}
				if fmt.Sprintf("%v", gv) != fmt.Sprintf("%v", wv) {
					t.Errorf("%s: request %d header %s: got %v, want %v", label, i, name, gv, wv)
				}
			}
		}
		if wb, ok := want["body"]; ok && wb != nil {
			if _, text := wb.(string); text {
				if fmt.Sprintf("%v", got[i].body) != fmt.Sprintf("%v", wb) {
					t.Errorf("%s: request %d body: got %v, want %v", label, i, got[i].body, wb)
				}
			} else if body := fcDecoded(got[i].headers, got[i].body); !reflect.DeepEqual(body, wb) {
				t.Errorf("%s: request %d body: got %v, want %v", label, i, body, wb)
			}
		}
		if wc, has := want["credential"]; has {
			// nil: no declared scheme's place carries anything.
			each := core.ToMapAny(wc)
			if nil == wc {
				each = map[string]any{}
				for _, scheme := range schemes {
					each[fmt.Sprint(scheme["name"])] = nil
				}
			}
			for _, name := range fcKeys(each) {
				var scheme map[string]any
				for _, s := range schemes {
					if name == s["name"] {
						scheme = s
					}
				}
				if nil == scheme {
					t.Errorf("%s: request %d: no declared scheme %s", label, i, name)
					continue
				}
				carried, has := fcCarried(u, got[i].headers, scheme)
				switch value := each[name]; value {
				case true:
					if !has {
						t.Errorf("%s: request %d carries no credential for %s", label, i, name)
					}
				case nil:
					if has {
						t.Errorf("%s: request %d credential for %s: got %q, want none", label, i, name, carried)
					}
				default:
					if formed := fcFormed(scheme, fmt.Sprint(value)); !has || formed != carried {
						t.Errorf("%s: request %d credential for %s: got %q, want %q", label, i, name, carried, formed)
					}
				}
			}
		}
	}
}

// What a request carries where a scheme places its credential: a header,
// query parameter or cookie by name, or the header a signature goes in.
func fcCarried(u *url.URL, headers map[string]any, scheme map[string]any) (string, bool) {
	auth := core.ToMapAny(scheme["auth"])
	where, _ := auth["in"].(string)
	name, _ := auth["name"].(string)
	if "" == name {
		name = "Authorization"
	}
	if "hmac" == scheme["kind"] {
		where = "header"
		name, _ = core.ToMapAny(scheme["hmac"])["header"].(string)
	}
	header := func(want string) (string, bool) {
		for k, v := range headers {
			if strings.EqualFold(k, want) {
				return fmt.Sprint(v), true
			}
		}
		return "", false
	}
	found := []string{}
	switch where {
	case "query":
		found = u.Query()[name]
	case "cookie":
		cookie, _ := header("cookie")
		for _, piece := range strings.Split(cookie, ";") {
			if value, ok := strings.CutPrefix(strings.TrimSpace(piece), name+"="); ok {
				found = append(found, value)
			}
		}
	default:
		if value, ok := header(name); ok {
			found = append(found, value)
		}
	}
	held := []string{}
	for _, value := range found {
		if "" != value {
			held = append(held, value)
		}
	}
	return strings.Join(held, ", "), 0 < len(held)
}

func fcFormed(scheme map[string]any, value string) string {
	auth := core.ToMapAny(scheme["auth"])
	where, _ := auth["in"].(string)
	prefix, _ := auth["prefix"].(string)
	if ("" != where && "header" != where) || "" == prefix {
		return value
	}
	return prefix + " " + value
}

// A body stated as a map is compared as the map the request's body encodes,
// by the content type it names.
func fcDecoded(headers map[string]any, body any) any {
	text, _ := body.(string)
	ctype := ""
	for k, v := range headers {
		if strings.EqualFold(k, "content-type") {
			ctype = fmt.Sprint(v)
		}
	}
	if strings.HasPrefix(strings.ToLower(ctype), "application/x-www-form-urlencoded") {
		out := map[string]any{}
		if values, err := url.ParseQuery(text); nil == err {
			for key, list := range values {
				out[key] = list[len(list)-1]
			}
		}
		return out
	}
	var out any
	if nil != json.Unmarshal([]byte(text), &out) {
		return body
	}
	return out
}

// fcStep runs one step: it may wait before its call, may add request headers
// for its call, may cancel its call `cancel` ms after it starts, and may pass
// `args` as the operation's first argument. A `stream` step reads the
// operation through Stream, and `items` is how many it yields. The call must
// settle `within` ms of its start.
func fcStep(client *sdk.ProjectNameSDK, op fcOp, step map[string]any, ctrl map[string]any) error {
	if wait, ok := fcNum(step["wait"]); ok {
		time.Sleep(time.Duration(wait) * time.Millisecond)
	}
	started := time.Now()
	if after, ok := fcNum(step["cancel"]); ok {
		signal, cancel := context.WithCancel(context.Background())
		timer := time.AfterFunc(time.Duration(after)*time.Millisecond, cancel)
		defer timer.Stop()
		defer cancel()
		withsignal := map[string]any{"signal": signal}
		for k, v := range ctrl {
			withsignal[k] = v
		}
		ctrl = withsignal
	}
	err := fcStepCall(client, op, step, ctrl)
	if within, ok := fcNum(step["within"]); ok {
		if took := time.Since(started).Milliseconds(); float64(took) > within {
			return fmt.Errorf("%s: settled after %d ms, want within %v ms (%v)", op.key, took, within, err)
		}
	}
	return err
}

func fcStepCall(client *sdk.ProjectNameSDK, op fcOp, step map[string]any, ctrl map[string]any) error {
	if extra, ok := step["headers"].(map[string]any); ok {
		headers := map[string]any{}
		for k, v := range core.ToMapAny(ctrl["headers"]) {
			headers[k] = v
		}
		for k, v := range extra {
			headers[k] = v
		}
		withheaders := map[string]any{"headers": headers}
		for k, v := range ctrl {
			if "headers" != k {
				withheaders[k] = v
			}
		}
		ctrl = withheaders
	}
	// A `direct` step is a raw request, which fails unless it answers 2xx.
	if direct, ok := step["direct"].(map[string]any); ok {
		fetchargs := map[string]any{"ctrl": ctrl}
		for k, v := range direct {
			fetchargs[k] = v
		}
		res, err := client.Direct(fetchargs)
		if err == nil && true != res["ok"] {
			err, _ = res["err"].(error)
			if err == nil {
				err = fmt.Errorf("direct: %v", res["status"])
			}
		}
		return err
	}
	args, _ := step["args"].(map[string]any)
	if args == nil {
		args = map[string]any{}
	}
	if stream, _ := step["stream"].(bool); stream {
		items, err := fcStreamArgs(client, op, args, ctrl)
		if want, ok := fcNum(step["items"]); ok && err == nil && float64(items) != want {
			return fmt.Errorf("%s: streamed %d item(s), want %v", op.key, items, want)
		}
		return err
	}
	return fcInvokeArgs(client, op, args, ctrl)
}

// fcCalls runs a step once, or with `together: N` as N overlapping calls,
// and returns each call's error.
func fcCalls(client *sdk.ProjectNameSDK, op fcOp, step map[string]any, ctrl map[string]any) []error {
	n := 1
	if together, ok := fcNum(step["together"]); ok {
		n = int(together)
	}
	errs := make([]error, n)
	var wg sync.WaitGroup
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			errs[i] = fcStep(client, op, step, ctrl)
		}(i)
	}
	wg.Wait()
	return errs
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

	if el, ok := expect.([]any); ok {
		av := reflect.ValueOf(actual)
		if actual == nil || (av.Kind() != reflect.Slice && av.Kind() != reflect.Array) || av.Len() != len(el) {
			t.Errorf("%s: want %d item(s), got %v", path, len(el), actual)
			return
		}
		for i, want := range el {
			fcSubset(t, av.Index(i).Interface(), want, fmt.Sprintf("%s[%d]", path, i))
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

// The slot the corpus drives: the first read slot, by entity then slot name,
// that its entity can also write, neither way needing an argument outside its
// path. `#SLOT1` names it, and `#MEDIA` is the media type its read declares.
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
	Info() (map[string]any, error)
}

var fcParamRe = regexp.MustCompile(`\{([^{}/]+)\}`)

func fcOpPoints(ops map[string]any, name string) []map[string]any {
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
		reads, writes := map[string][]map[string]any{}, map[string][]map[string]any{}
		for _, pt := range fcOpPoints(ops, "load") {
			if fcRawBinary(pt["response"]) {
				reads[fcSlotOf(pt)] = append(reads[fcSlotOf(pt)], pt)
			}
		}
		for _, opname := range []string{"update", "patch", "create"} {
			for _, pt := range fcOpPoints(ops, opname) {
				if fcRawBinary(pt["body"]) {
					writes[fcSlotOf(pt)] = append(writes[fcSlotOf(pt)], pt)
				}
			}
		}
		slots := []string{}
		for slot := range reads {
			slots = append(slots, slot)
		}
		sort.Strings(slots)
		for _, slot := range slots {
			read, write := reads[slot], writes[slot]
			params := fcPathParams(append(append([]map[string]any{}, read...), write...))
			if 0 == len(write) || nil == params {
				continue
			}
			response, _ := read[0]["response"].(map[string]any)
			return &fcSlotRef{entity: name, slot: slot,
				media: fmt.Sprint(response["media"]), params: params}
		}
	}
	return nil
}

// A value for each parameter in the paths of some endpoints; nil where one of
// them needs an argument besides, which no case gives.
func fcPathParams(points []map[string]any) map[string]any {
	params := map[string]any{}
	for _, point := range points {
		names := map[string]bool{}
		parts, _ := point["parts"].([]any)
		for _, part := range parts {
			for _, m := range fcParamRe.FindAllStringSubmatch(fmt.Sprint(part), -1) {
				names[m[1]] = true
				params[m[1]] = "p1"
			}
		}
		sel, _ := point["select"].(map[string]any)
		exist, _ := sel["exist"].([]any)
		for _, name := range exist {
			if !names[fmt.Sprint(name)] {
				return nil
			}
		}
	}
	return params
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
	options := core.ToMapAny(kase["options"])
	for _, key := range fcKeys(options) {
		place(opts, key, options[key])
	}
	place(opts, pathOf("test.active"), true)
	fcScripted(opts, kase["feature"])
	place(opts, pathOf("utility"), map[string]any{"fetcher": fcBytesFetcher(res, &sent)}, true)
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
		info, ierr := handle.Info()
		if nil != ierr {
			fail("info: %v", ierr)
		}
		fcSubset(sub, info, want, label+": info")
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
		given, _ := raw.(map[string]any)
		if nil == given {
			continue
		}
		if off := fcMissingOption(given); "" != off {
			t.Logf("skip %q: needs the %s option, which this SDK does not have", given["name"], off)
			continue
		}
		kase, _ := fcResolve(fcTranslated(given), tokens).(map[string]any)
		ran++
		failed = append(failed, fcRunBinaryCase(kase, ref)...)
	}
	if 0 == ran {
		fcInert(t, "feature.binary")
	}
	t.Logf("feature.binary: ran %d of %d case(s) against slot %q", ran, len(cases), ref.slot)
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

func fcFeaturesOf(kase map[string]any) []string {
	names := []string{}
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
	return names
}

// fcMissingFeature names the first feature a case composes that this SDK
// neither generates nor is extended with by the case. Such a case is skipped
// rather than failed.
func fcMissingFeature(kase map[string]any, have map[string]bool) string {
	carried := map[string]bool{}
	extend, _ := core.ToMapAny(kase["options"])["extend"].([]any)
	for _, item := range extend {
		if name, ok := core.ToMapAny(item)["name"].(string); ok {
			carried[name] = true
		}
	}

	for _, name := range fcFeaturesOf(kase) {
		known, seen := have[name]
		if !seen {
			known = fhHasFeature(name)
			have[name] = known
		}
		if !known && !carried[name] {
			return name
		}
	}
	return ""
}

// fcMissingOption is the first option a case sets that the model switched off:
// one retired, or a feature's own, which validation refuses. The case is
// skipped too. It may name the option by the key the feature's source reads.
func fcMissingOption(kase map[string]any) string {
	given := map[string]bool{}
	var visit func(node any, prefix string)
	visit = func(node any, prefix string) {
		m, _ := node.(map[string]any)
		for key, val := range m {
			given[prefix+key] = true
			visit(val, prefix+key+".")
		}
	}
	visit(kase["options"], "")
	visit(kase["feature"], "feature.")
	list, _ := kase["feature"].([]any)
	for _, item := range list {
		m, _ := item.(map[string]any)
		visit(item, fmt.Sprintf("feature.%v.", m["name"]))
	}
	first := ""
	for id, opt := range core.OPTION {
		off := nil != opt.Retired || ("" != opt.Feature && !opt.Active)
		set := given[id] || given[opt.Path] || given["feature."+opt.Feature+"."+opt.Key]
		if off && set && ("" == first || id < first) {
			first = id
		}
	}
	return first
}

// fcInert says that every case of a section was skipped, each for the reason
// logged: this SDK lacks what they need, which is no failure of it.
func fcInert(t *testing.T, section string) {
	t.Logf("%s: inert (this SDK can drive none of its cases)", section)
	t.Skipf("this SDK can drive no %s case", section)
}

// fcAbsent names, sorted, the features the cases compose that this SDK does
// not generate, when every case composes one; else nil.
func fcAbsent(cases []any, have map[string]bool) []string {
	seen := map[string]bool{}
	for _, raw := range cases {
		kase, _ := raw.(map[string]any)
		if kase == nil {
			return nil
		}
		missing := fcMissingFeature(kase, have)
		if missing == "" {
			return nil
		}
		seen[missing] = true
	}
	if len(seen) == 0 {
		return nil
	}
	names := make([]string, 0, len(seen))
	for n := range seen {
		names = append(names, n)
	}
	sort.Strings(names)
	return names
}

// fcLacking names the first token a case uses that this SDK cannot drive.
func fcLacking(encoded string, have map[string]bool) string {
	for _, tok := range append([]string{"#ITEM", "#OTHER", "#ACTION", "#ACTNAME", "#ALT", "#ACCEPT"},
		fcSchemeTokenNames...) {
		if !have[tok] && regexp.MustCompile(tok+`\b`).MatchString(encoded) {
			return tok
		}
	}
	return ""
}

// #HMAC: the name of a declared scheme that signs, and that a set sends
// alone; where the case carries `format`, one that signs with exactly that
// compiled format.
func fcSigningScheme(client *sdk.ProjectNameSDK, format any) string {
	config := client.GetRootCtx().Config
	schemes, _ := config["schemes"].([]any)
	sets, listed := config["sets"].([]any)
	alone := []any{}
	for _, set := range sets {
		if inset := core.SetSchemes(core.ToMapAny(set)); 1 == len(inset) {
			alone = append(alone, inset[0]["name"])
		}
	}
	want, _ := json.Marshal(format)
	for _, s := range schemes {
		sm := core.ToMapAny(s)
		have, _ := json.Marshal(sm["hmac"])
		if "hmac" == sm["kind"] && (!listed || slices.Contains(alone, sm["name"])) &&
			(nil == format || string(want) == string(have)) {
			name, _ := sm["name"].(string)
			return name
		}
	}
	return ""
}

// The other scheme tokens: the first declared scheme of the kind that a set
// sends alone, read from the sets, where a scheme that refreshes its token has its
// own kind.
var fcKindTokens = map[string]string{
	"#APIKEY": "apikey", "#BEARER": "bearer", "#BASIC": "basic", "#CLIENT": "client", "#REFRESH": "refresh",
}

var fcSchemeTokenNames = []string{"#APIKEY", "#BEARER", "#BASIC", "#CLIENT", "#REFRESH", "#HMAC"}

func fcSchemeTokens(client *sdk.ProjectNameSDK, format any) map[string]string {
	sets, _ := client.GetRootCtx().Config["sets"].([]any)
	alone := []map[string]any{}
	for _, set := range sets {
		if inset := core.SetSchemes(core.ToMapAny(set)); 1 == len(inset) {
			alone = append(alone, inset[0])
		}
	}
	tokens := map[string]string{}
	for tok, kind := range fcKindTokens {
		for _, scheme := range alone {
			if kind == scheme["kind"] {
				tokens[tok] = fmt.Sprint(scheme["name"])
				break
			}
		}
	}
	if signing := fcSigningScheme(client, format); "" != signing {
		tokens["#HMAC"] = signing
	}
	return tokens
}

// Every scheme a set sends, once.
func fcDeclaredSchemes(client *sdk.ProjectNameSDK) []map[string]any {
	sets, _ := client.GetRootCtx().Config["sets"].([]any)
	out := []map[string]any{}
	for _, set := range sets {
		for _, scheme := range core.SetSchemes(core.ToMapAny(set)) {
			if !slices.ContainsFunc(out, func(s map[string]any) bool { return scheme["name"] == s["name"] }) {
				out = append(out, scheme)
			}
		}
	}
	return out
}

// A case's `credential` gives values by scheme token and slot, each set by the
// id of the option the slot binds; or names the first token whose scheme binds
// no option for a slot the case gives.
func fcCredentialOptions(client *sdk.ProjectNameSDK, credential any,
	tokens map[string]string) (map[string]any, string) {
	options := map[string]any{}
	given := core.ToMapAny(credential)
	for _, tok := range fcKeys(given) {
		var scheme map[string]any
		for _, s := range fcDeclaredSchemes(client) {
			if name, has := tokens[tok]; has && name == s["name"] {
				scheme = s
			}
		}
		slots := core.ToMapAny(given[tok])
		for _, slot := range fcKeys(slots) {
			id, ok := core.ToMapAny(scheme["slot"])[slot].(string)
			if !ok {
				return options, tok
			}
			options[id] = slots[slot]
		}
	}
	return options, ""
}

// The case with its credential among its options.
func fcCredentialed(kase map[string]any, credential map[string]any) map[string]any {
	out := map[string]any{}
	for k, v := range kase {
		out[k] = v
	}
	options := map[string]any{}
	for k, v := range core.ToMapAny(kase["options"]) {
		options[k] = v
	}
	for k, v := range credential {
		options[k] = v
	}
	out["options"] = options
	return out
}

// A case with `required: true` runs only where a client made without its
// credential is refused: a set lists one, and no feature the model switches on
// supplies it later. With `required: false`, only where the sets list none.
func fcRequiredLacking(client *sdk.ProjectNameSDK, kase map[string]any) string {
	required, ok := kase["required"].(bool)
	if !ok {
		return ""
	}
	config := client.GetRootCtx().Config
	sets, _ := config["sets"].([]any)
	listed := false
	for _, set := range sets {
		credential, _ := core.ToMapAny(set)["credential"].([]any)
		listed = listed || 0 < len(credential)
	}
	supplied := false
	for _, name := range []string{"secrets", "station"} {
		supplied = supplied || turnedOn(map[string]any{}, name)
	}
	if required {
		if listed && !supplied {
			return ""
		}
		return "a credential the project requires"
	}
	if 0 < len(sets) && !listed {
		return ""
	}
	return "a credential the project does not require"
}

// A token endpoint scripted as the case's own `res` scripts the API. A
// feature asks it through system.fetch, beneath the transport.
func fcExchangeFetch(res []any, sent *fcSent) func(string, map[string]any) (map[string]any, error) {
	if 0 == len(res) {
		res = []any{map[string]any{"status": 200, "body": map[string]any{}}}
	}
	answer := fcFetcher(res, sent)
	return func(fullurl string, fetchdef map[string]any) (map[string]any, error) {
		out, err := answer(nil, fullurl, fetchdef)
		res, _ := out.(map[string]any)
		return res, err
	}
}

// fcRunCase runs one case: refused at construction, or its steps against a
// client of its options, then what it expects was sent, sunk and recorded.
func fcRunCase(t *testing.T, resolved map[string]any, byKey map[string]fcOp, feature string) {
	t.Helper()
	label, _ := resolved["name"].(string)
	defer fcRecover(t, label)
	if _, refused := resolved["refused"]; refused {
		fcRefusal(t, resolved, label)
		return
	}

	sent := &fcSent{}
	sunk := &fcSunk{}
	xsent := &fcSent{}
	resolved["feature"] = fcFromPageOne(fcSinks(resolved["feature"], sunk))
	exchange, _ := resolved["exchange"].(map[string]any)
	if nil != exchange {
		options := map[string]any{}
		for k, v := range core.ToMapAny(resolved["options"]) {
			options[k] = v
		}
		res, _ := exchange["res"].([]any)
		place(options, pathOf("system.fetch"), fcExchangeFetch(res, xsent))
		resolved["options"] = options
	}
	client := fcClientSent(resolved, sent)
	schemes := fcDeclaredSchemes(client)

	// A case-level ctrl is one control object every step shares.
	shared, _ := resolved["ctrl"].(map[string]any)

	steps, _ := resolved["op"].([]any)
	for _, rawstep := range steps {
		step, _ := rawstep.(map[string]any)
		if step == nil {
			continue
		}
		opkey, _ := step["op"].(string)
		op, ok := byKey[opkey]
		if _, direct := step["direct"]; direct {
			op, ok, opkey = fcDirect, true, fcDirect.key
		}
		if !ok {
			t.Errorf("%s: no operation %s", label, opkey)
			continue
		}
		ctrl := map[string]any{}
		if shared != nil {
			ctrl = shared
		}
		if c, ok := step["ctrl"].(map[string]any); ok {
			ctrl = c
		}

		wanterr, haserr := step["err"]

		for _, err := range fcCalls(client, op, step, ctrl) {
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
	}

	if pace, ok := fcShaped[map[string]any](t, resolved, "pace", label); ok {
		ms, _ := fcNum(pace["ms"])
		max, _ := fcNum(pace["max"])
		if most := sent.fcBusiest(int64(ms)); most > int(max) {
			t.Errorf("%s: %d requests within %v ms, want at most %v", label, most, ms, max)
		}
	}

	if expect, ok := fcShaped[[]any](t, resolved, "sent", label); ok {
		fcCheckSent(t, sent.url, sent.got, expect, label, schemes)
	}
	if xs, ok := exchange["sent"].([]any); ok {
		fcCheckSent(t, xsent.url, xsent.got, xs, label+": exchange", schemes)
	}
	if expect, ok := fcShaped[[]any](t, resolved, "sink", label); ok {
		fcSubset(t, sunk.got, expect, label+": sink")
	}
	if "" != feature {
		fcSubset(t, fcRecord(client, feature), resolved["out"], label+": _"+feature)
	}
}

// The feature and option sections run under one test, as in ts, so skipping
// TestFeatureCorpus skips both.
// newClient panics where construction refuses a client, and a panic stops
// the whole package: this fails only the case or section it reached.
func fcRecover(t *testing.T, what string) {
	if r := recover(); r != nil {
		t.Errorf("%s: panicked: %v\n%s", what, r, debug.Stack())
	}
}

func TestFeatureCorpus(t *testing.T) {
	spec := loadTestSpec(t)
	t.Run("feature", func(t *testing.T) { fcFeatureSections(t, spec) })
	t.Run("option", func(t *testing.T) { fcOptionSections(t, spec) })
}

func fcFeatureSections(t *testing.T, spec map[string]any) {
	defer fcRecover(t, "feature")
	featureSection := getSpec(spec, "feature")
	if featureSection == nil {
		t.Skip("this project's test.json has no `feature` section - re-scaffold the project with the current create-sdkgen to add it")
	}

	found := map[string][]fcOp{}
	ops := fcActingOps(found)
	have := map[string]bool{}
	pairs := map[bool]*fcPair{}

	actionOp, actionName, hasAction := fcUsableAction()
	altOp, altAccept, hasAlt := fcUsableAlt()

	// Not a skip: each section says for itself whether it can run.
	if len(ops) == 0 {
		t.Log("no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive")
	}

	featureCorpusNames := make([]string, 0, len(featureSection))
	for name := range featureSection {
		featureCorpusNames = append(featureCorpusNames, name)
	}
	sort.Strings(featureCorpusNames)

	for _, name := range featureCorpusNames {
		name := name
		t.Run(name, func(t *testing.T) {
			defer fcRecover(t, "feature."+name)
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
			// the feature tests use.
			if !fhHasFeature(name) {
				t.Logf("feature.%s: inert (this SDK does not generate the feature)", name)
				t.Skipf("this SDK was generated without the %s feature", name)
			}

			if "binary" == name {
				fcRunBinary(t, cases)
				return
			}

			acts, usable := fcActsOn([]string{name}), fcActingOps(found, name)
			actedOn := []string{}
			for _, list := range append(acts.ops, acts.methods...) {
				actedOn = append(actedOn, list...)
			}
			if len(actedOn) > 0 && len(usable) == 0 {
				how := ""
				if acts.numbered {
					how = ", by page number"
				}
				if acts.whole {
					how += ", answered with the records alone"
				}
				t.Logf("feature.%s: inert (this SDK has no usable operation the feature acts on: %s%s)",
					name, strings.Join(actedOn, ", "), how)
				t.Skipf("this SDK has no usable operation the %s feature acts on", name)
			}

			probe := fcClient(map[string]any{})
			ran := 0
			for _, raw := range cases {
				kase, _ := raw.(map[string]any)
				if kase == nil {
					continue
				}
				if unmet := fcRequiredLacking(probe, kase); "" != unmet {
					t.Logf("skip %q: needs %s, which this SDK does not have", kase["name"], unmet)
					continue
				}

				need := fcTokensUsed(kase)
				features := append([]string{name}, fcFeaturesOf(kase)...)
				acting := fcActingOps(found, features...)
				if need > len(acting) {
					t.Logf("skip %q: needs %d operation(s) its features act on, this SDK offers %d",
						kase["name"], need, len(acting))
					continue
				}

				encoded, _ := json.Marshal(kase)
				wantsPair := strings.Contains(string(encoded), "#READ") || strings.Contains(string(encoded), "#WRITE") ||
					strings.Contains(string(encoded), "#ITEM") || strings.Contains(string(encoded), "#OTHER")
				var pair *fcPair
				var other *fcOp
				if wantsPair {
					cached, dropping := slices.Contains(features, "cache"), ""
					if cached {
						dropping = " that drops it from a cache"
					}
					if _, done := pairs[cached]; !done {
						pairs[cached] = fcUsablePair(cached)
					}
					if pair = pairs[cached]; pair == nil {
						t.Logf("skip %q: needs a read and a write of one entity%s, this SDK offers none",
							kase["name"], dropping)
						continue
					}
					if strings.Contains(string(encoded), "#OTHER") {
						other = fcUsableOther(pair, fcActsOn(features), cached)
					}
				}

				schemes := fcSchemeTokens(probe, kase["format"])
				drivable := map[string]bool{
					"#ITEM": pair != nil && pair.item != nil, "#OTHER": other != nil,
					"#ACTION": hasAction, "#ACTNAME": hasAction, "#ALT": hasAlt, "#ACCEPT": hasAlt,
				}
				for _, tok := range fcSchemeTokenNames {
					_, drivable[tok] = schemes[tok]
				}
				lacking := fcLacking(string(encoded), drivable)
				if lacking != "" {
					t.Logf("skip %q: needs %s, which this SDK cannot drive", kase["name"], lacking)
					continue
				}
				credential, unbound := fcCredentialOptions(probe, kase["credential"], schemes)
				if "" != unbound {
					t.Logf("skip %q: needs %s, which this SDK cannot drive", kase["name"], unbound)
					continue
				}
				kase = fcCredentialed(kase, credential)

				if missing := fcMissingFeature(kase, have); missing != "" {
					t.Logf("skip %q: needs the %s feature, which this SDK does not generate",
						kase["name"], missing)
					continue
				}
				if off := fcMissingOption(kase); "" != off {
					t.Logf("skip %q: needs the %s option, which this SDK does not have",
						kase["name"], off)
					continue
				}

				tokens := map[string]string{}
				for i := 0; i < need; i++ {
					tokens[fmt.Sprintf("#OP%d", i+1)] = acting[i].key
				}
				if pair != nil {
					tokens["#READ"] = pair.read.key
					tokens["#WRITE"] = pair.write.key
					if pair.item != nil {
						tokens["#ITEM"] = pair.item.key
					}
					if other != nil {
						tokens["#OTHER"] = other.key
					}
				}
				if hasAction {
					tokens["#ACTION"] = actionOp.key
					tokens["#ACTNAME"] = actionName
				}
				if hasAlt {
					tokens["#ALT"] = altOp.key
					tokens["#ACCEPT"] = altAccept
				}
				for tok, name := range schemes {
					tokens[tok] = name
				}
				resolved, _ := fcResolve(fcTranslated(kase), tokens).(map[string]any)

				byKey := map[string]fcOp{}
				for _, o := range append(append([]fcOp{}, ops...), acting...) {
					byKey[o.key] = o
				}
				if pair != nil {
					for _, o := range []*fcOp{&pair.read, &pair.write, pair.item, other} {
						if o != nil {
							byKey[o.key] = *o
						}
					}
				}
				if hasAction {
					byKey[actionOp.key] = actionOp
				}
				if hasAlt {
					byKey[altOp.key] = altOp
				}

				fcRunCase(t, resolved, byKey, name)
				ran++
			}

			if ran == 0 {
				// A section whose every case composes a feature this SDK does
				// not generate is inert, as one naming such a feature is.
				if absent := fcAbsent(cases, have); absent != nil {
					t.Logf("feature.%s: inert (every case needs a feature this SDK does not generate: %s)",
						name, strings.Join(absent, ", "))
					t.Skipf("every %s case needs a feature this SDK was generated without", name)
				}
				fcInert(t, "feature."+name)
			}
			// Say how many ran. A partial run is legitimate (an SDK with one
			// operation skips the cases needing two) but it should be visible
			// rather than inferred from a green tick.
			t.Logf("feature.%s: ran %d of %d case(s) against %d operation(s)",
				name, ran, len(cases), len(usable))
		})
	}
}

// #WAS and #NOW: a former path of one option alone, and the path that option
// is set at now; #RETIRED: an option that is retired; #REQUIRED: a required one
// that a test client, which is refused for none, starts without. Each is one a
// case's options can hold: none is in the feature or utility map, which its
// client is given whole.
func fcOptionTokens() map[string]string {
	whole := []string{pathOf("feature"), pathOf("utility")}
	held := func(path string) bool {
		for _, at := range whole {
			if path == at || strings.HasPrefix(path, at+".") {
				return false
			}
		}
		return true
	}
	ids := []string{}
	for id := range core.OPTION {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	sole := func(path string) bool {
		if !held(path) {
			return false
		}
		listing := 0
		for _, id := range ids {
			if entry := core.OPTION[id]; entry.Active {
				for _, was := range entry.Was {
					if path == was {
						listing++
					}
				}
			}
		}
		return 1 == listing
	}
	start := sdk.TestSDK(nil, nil).Options()
	tokens := map[string]string{}
	for _, id := range ids {
		entry := core.OPTION[id]
		if _, has := tokens["#WAS"]; !has && entry.Active && held(entry.Path) {
			for _, was := range entry.Was {
				if sole(was) {
					tokens["#WAS"] = was
					tokens["#NOW"] = entry.Path
					break
				}
			}
		}
		if _, has := tokens["#RETIRED"]; !has && nil != entry.Retired && held(entry.Path) {
			tokens["#RETIRED"] = entry.Path
		}
		if _, has := tokens["#REQUIRED"]; !has && entry.Active && entry.Required && "" == entry.Feature &&
			held(entry.Path) {
			if val := core.OptionWalk(start, entry.Path); nil == val || "" == val {
				tokens["#REQUIRED"] = entry.Path
			}
		}
	}
	return tokens
}

// A case needing an option this SDK does not have (#WAS, #RETIRED,
// #REQUIRED) skips by name, and a section whose every case does is inert.
func fcOptionSections(t *testing.T, spec map[string]any) {
	defer fcRecover(t, "option")
	optionSection := getSpec(spec, "option")
	if optionSection == nil {
		t.Skip("this project's test.json has no `option` section - re-scaffold the project with the current create-sdkgen to add it")
	}

	found := map[string][]fcOp{}
	have := map[string]bool{}

	for _, name := range fcKeys(optionSection) {
		name := name
		t.Run(name, func(t *testing.T) {
			defer fcRecover(t, "option."+name)
			section, _ := optionSection[name].(map[string]any)
			basic, _ := section["basic"].(map[string]any)
			cases, _ := basic["set"].([]any)
			if len(cases) == 0 {
				t.Fatalf("corpus section option.%s ran ZERO cases", name)
			}

			options := fcOptionTokens()
			probe := fcClient(map[string]any{})
			ran := 0
			lacking := map[string]bool{}
			nlacking := 0
			for _, raw := range cases {
				kase, _ := raw.(map[string]any)
				if kase == nil {
					continue
				}
				if unmet := fcRequiredLacking(probe, kase); "" != unmet {
					t.Logf("skip %q: needs %s, which this SDK does not have", kase["name"], unmet)
					continue
				}
				encoded, _ := json.Marshal(kase)
				absent := ""
				for _, tok := range []string{"#WAS", "#NOW", "#RETIRED", "#REQUIRED"} {
					if _, has := options[tok]; !has && regexp.MustCompile(tok+`\b`).Match(encoded) {
						absent = tok
						break
					}
				}
				if "" != absent {
					t.Logf("skip %q: needs %s, which this SDK does not have", kase["name"], absent)
					lacking[absent] = true
					nlacking++
					continue
				}
				schemes := fcSchemeTokens(probe, kase["format"])
				undriven := ""
				for _, tok := range fcSchemeTokenNames {
					if _, has := schemes[tok]; !has && regexp.MustCompile(tok+`\b`).Match(encoded) {
						undriven = tok
						break
					}
				}
				credential, unbound := fcCredentialOptions(probe, kase["credential"], schemes)
				if "" == undriven {
					undriven = unbound
				}
				if "" != undriven {
					t.Logf("skip %q: needs %s, which this SDK cannot drive", kase["name"], undriven)
					continue
				}
				kase = fcCredentialed(kase, credential)
				need := fcTokensUsed(kase)
				acting := fcActingOps(found, fcFeaturesOf(kase)...)
				if need > len(acting) {
					t.Logf("skip %q: needs %d operation(s) its features act on, this SDK offers %d",
						kase["name"], need, len(acting))
					continue
				}
				if missing := fcMissingFeature(kase, have); missing != "" {
					t.Logf("skip %q: needs the %s feature, which this SDK does not generate",
						kase["name"], missing)
					continue
				}
				if off := fcMissingOption(kase); "" != off {
					t.Logf("skip %q: needs the %s option, which this SDK does not have",
						kase["name"], off)
					continue
				}

				tokens := map[string]string{}
				for tok, val := range options {
					tokens[tok] = val
				}
				for tok, name := range schemes {
					tokens[tok] = name
				}
				byKey := map[string]fcOp{}
				for _, o := range acting {
					byKey[o.key] = o
				}
				for i := 0; i < need; i++ {
					tokens[fmt.Sprintf("#OP%d", i+1)] = acting[i].key
				}
				resolved, _ := fcResolve(fcTranslated(kase), tokens).(map[string]any)
				fcRunCase(t, resolved, byKey, "")
				ran++
			}

			if 0 == ran && nlacking == len(cases) {
				toks := []string{}
				for tok := range lacking {
					toks = append(toks, tok)
				}
				sort.Strings(toks)
				t.Logf("option.%s: inert (every case needs an option this SDK does not have: %s)",
					name, strings.Join(toks, ", "))
				t.Skipf("every option.%s case needs an option this SDK does not have", name)
			}
			if 0 == ran {
				fcInert(t, "option."+name)
			}
			t.Logf("option.%s: ran %d of %d case(s)", name, ran, len(cases))
		})
	}
}
