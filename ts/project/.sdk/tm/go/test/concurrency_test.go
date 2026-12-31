package sdktest

import (
	"encoding/base64"
	"fmt"
	"maps"
	"reflect"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.

const concurrencyRounds = 200
const concurrencyWidth = 8
const concurrencyOps = 32

// A project may start these for every client: a cache would answer some of
// these requests, and a rate limit would hold them.
func bare() map[string]any {
	return map[string]any{
		"cache":     map[string]any{"active": false},
		"ratelimit": map[string]any{"active": false},
	}
}

// concurrencyClient is a live client whose transport answers at once.
func concurrencyClient() *sdk.ProjectNameSDK {
	return newClient(atPath(map[string]any{
		"auth":    map[string]any{"active": false},
		"base":    "http://concurrency.test/api",
		"feature": bare(),
		"allow":   map[string]any{"op": []any{"direct"}},
		"system": map[string]any{
			"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
				return map[string]any{
					"status":     200,
					"statusText": "OK",
					"headers":    map[string]any{},
					"json":       func() any { return map[string]any{"ok": true} },
				}, nil
			},
		},
	}))
}

// atOnce runs body on concurrencyWidth goroutines released together.
func atOnce(body func(n int)) {
	var ready, done sync.WaitGroup
	start := make(chan struct{})
	ready.Add(concurrencyWidth)
	done.Add(concurrencyWidth)
	for i := 0; i < concurrencyWidth; i++ {
		go func(n int) {
			defer done.Done()
			ready.Done()
			<-start
			body(n)
		}(i)
	}
	ready.Wait()
	close(start)
	done.Wait()
}

func TestConcurrentFirstRequests(t *testing.T) {
	for round := 0; round < concurrencyRounds; round++ {
		// A fresh client each round, so every request in it is a first request.
		client := concurrencyClient()
		results := make([]map[string]any, concurrencyWidth)
		errs := make([]error, concurrencyWidth)
		atOnce(func(n int) {
			results[n], errs[n] = client.Direct(map[string]any{"path": fmt.Sprintf("p%d", n)})
		})
		for n := range results {
			if errs[n] != nil || results[n]["ok"] != true {
				t.Fatalf("round %d, request %d failed: %v %v", round, n, errs[n], results[n])
			}
		}
	}
}

func TestConcurrentOperationResolution(t *testing.T) {
	for round := 0; round < concurrencyRounds; round++ {
		client := concurrencyClient()
		utility := client.GetUtility()
		root := client.GetRootCtx()
		ops := make([][]*sdk.Operation, concurrencyWidth)
		atOnce(func(n int) {
			ops[n] = make([]*sdk.Operation, concurrencyOps)
			for k := range ops[n] {
				ops[n][k] = utility.MakeContext(map[string]any{"opname": fmt.Sprintf("op%d", k)}, root).Op
			}
		})
		for k := 0; k < concurrencyOps; k++ {
			cached := utility.MakeContext(map[string]any{"opname": fmt.Sprintf("op%d", k)}, root).Op
			for n := range ops {
				if ops[n][k] != cached {
					t.Fatalf("round %d: op%d resolved to more than one Operation", round, k)
				}
			}
		}
	}
}

func addedSecret(round, n, k int) string {
	return fmt.Sprintf("ADDED-SECRET-%d-%d-%d", round, n, k)
}

// registerSecrets registers goroutine n's secrets.
func registerSecrets(utility *sdk.Utility, root *sdk.Context, round, n int) {
	for k := 0; k < concurrencyOps; k++ {
		utility.CleanAdd(root, addedSecret(round, n, k))
	}
}

// unmaskedSecret is the first secret registered in the round that a clean
// leaves raw, or "".
func unmaskedSecret(utility *sdk.Utility, root *sdk.Context, round int) string {
	for n := 0; n < concurrencyWidth/2; n++ {
		for k := 0; k < concurrencyOps; k++ {
			added := addedSecret(round, n, k)
			if got := utility.Clean(root, added); got != "[redacted]" {
				return added
			}
		}
	}
	return ""
}

// whileRegistering has half the goroutines register their secrets, and the
// rest run body until those are done or body returns false.
func whileRegistering(utility *sdk.Utility, root *sdk.Context, round int, body func(n int) bool) {
	var registering sync.WaitGroup
	registering.Add(concurrencyWidth / 2)
	registered := make(chan struct{})
	go func() {
		registering.Wait()
		close(registered)
	}()
	atOnce(func(n int) {
		if n < concurrencyWidth/2 {
			defer registering.Done()
			registerSecrets(utility, root, round, n)
			return
		}
		for {
			select {
			case <-registered:
				return
			default:
			}
			if !body(n) {
				return
			}
		}
	})
}

// Secrets registered on some goroutines while others clean: every clean masks
// what was registered before it, the longer secret whole, and no registration
// is lost.
func TestConcurrentCleanRegistry(t *testing.T) {
	const masked = "a [redacted] b [redacted] c"
	for round := 0; round < concurrencyRounds/4; round++ {
		client := concurrencyClient()
		utility := client.GetUtility()
		root := client.GetRootCtx()
		inner := fmt.Sprintf("INNER-SECRET-%d", round)
		utility.CleanAdd(root, inner)
		utility.CleanAdd(root, "OUTER-"+inner+"-TAIL")
		text := "a " + inner + " b OUTER-" + inner + "-TAIL c"
		if got := utility.Clean(root, text); got != masked {
			t.Fatalf("round %d cleaned to: %v", round, got)
		}

		wrong := make([]any, concurrencyWidth)
		whileRegistering(utility, root, round, func(n int) bool {
			if got := utility.Clean(root, text); got != masked {
				wrong[n] = got
				return false
			}
			return true
		})

		for n, got := range wrong {
			if got != nil {
				t.Fatalf("round %d, cleaner %d cleaned to: %v", round, n, got)
			}
		}
		if raw := unmaskedSecret(utility, root, round); raw != "" {
			t.Fatalf("round %d: %s was registered but not masked", round, raw)
		}
	}
}

// Requests on one client while secrets register on it: each request copies
// the client's options, the registry among them.
func TestConcurrentRequestsWhileRegistering(t *testing.T) {
	for round := 0; round < concurrencyRounds/4; round++ {
		client := concurrencyClient()
		utility := client.GetUtility()
		root := client.GetRootCtx()

		failed := make([]any, concurrencyWidth)
		whileRegistering(utility, root, round, func(n int) bool {
			res, err := client.Direct(map[string]any{"path": fmt.Sprintf("p%d", n)})
			if err != nil || res["ok"] != true {
				failed[n] = fmt.Sprint(err, res)
				return false
			}
			return true
		})

		for n, got := range failed {
			if got != nil {
				t.Fatalf("round %d, request %d failed: %v", round, n, got)
			}
		}
		if raw := unmaskedSecret(utility, root, round); raw != "" {
			t.Fatalf("round %d: %s was registered but not masked", round, raw)
		}
	}
}

// streamOptionsHook counts the streams whose context carries their own call's
// options, as a project's hook reads them.
type streamOptionsHook struct {
	sdk.BaseFeature
	own atomic.Int32
}

func (h *streamOptionsHook) PreDone(ctx *sdk.Context) {
	opts, _ := ctx.Meta["stream"].(map[string]any)
	if ctrl, _ := opts["ctrl"].(map[string]any); nil != ctrl && ctx.Ctrl.Actor == ctrl["actor"] {
		h.own.Add(1)
	}
}

// listStream streams the list of a new entity from accessor to its end, and
// returns the error it ended with.
func listStream(accessor reflect.Value, callopts map[string]any) error {
	ent := accessor.Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
		Interface().(sdk.ProjectNameEntityBase)
	var err error
	for item := range ent.Stream("list", nil, callopts) {
		if nil != item.Err {
			err = item.Err
		}
	}
	return err
}

// listStreamer is the first of the client's entity accessors whose list
// streams to its end, or no Value where none does.
func listStreamer(client *sdk.ProjectNameSDK) reflect.Value {
	entityType := reflect.TypeOf((*sdk.ProjectNameEntityBase)(nil)).Elem()
	cv := reflect.ValueOf(client)
	for i := 0; i < cv.NumMethod(); i++ {
		accessor := cv.Method(i)
		at := accessor.Type()
		if 1 == at.NumIn() && 1 == at.NumOut() && entityType == at.Out(0) &&
			nil == listStream(accessor, map[string]any{}) {
			return accessor
		}
	}
	return reflect.Value{}
}

// Streams at once on one client: each stream's context carries its own call's
// options, and none is written into the meta every context of the client shares.
func TestConcurrentStreams(t *testing.T) {
	hook := &streamOptionsHook{
		BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "streamoptions", Active: true}}
	client, err := extendedClient(map[string]any{
		"auth":    map[string]any{"active": false},
		"base":    "http://concurrency.test/api",
		"feature": bare(),
		"system": map[string]any{
			"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
				return map[string]any{
					"status":     200,
					"statusText": "OK",
					"headers":    map[string]any{},
					"json":       func() any { return []any{} },
				}, nil
			},
		},
		"extend": []any{hook},
	})
	if nil != err {
		t.Fatal(err)
	}
	shared := len(client.GetRootCtx().Meta)
	accessor := listStreamer(client)
	if !accessor.IsValid() {
		t.Skip("no entity of this SDK streams a list")
	}

	rounds := concurrencyRounds / 10
	failed := make([]error, concurrencyWidth)
	for round := 0; round < rounds; round++ {
		atOnce(func(n int) {
			ctrl := map[string]any{"actor": fmt.Sprintf("stream-%d-%d", round, n)}
			if err := listStream(accessor, map[string]any{"ctrl": ctrl}); nil != err {
				failed[n] = err
			}
		})
	}
	for n, err := range failed {
		if nil != err {
			t.Fatalf("stream %d failed: %v", n, err)
		}
	}
	if own, all := int(hook.own.Load()), rounds*concurrencyWidth; own != all {
		t.Fatalf("%d of %d streams found their own options on their context", own, all)
	}
	if meta := client.GetRootCtx().Meta; shared != len(meta) {
		t.Fatalf("the streams wrote into the meta every context of the client shares: %v", meta)
	}
}

// linkedHook has each call's entity hand out a link to a file as its url, as a
// model says it.
type linkedHook struct {
	sdk.BaseFeature
}

func (h *linkedHook) PrePoint(ctx *sdk.Context) {
	name := ctx.Entity.GetName()
	entities := maps.Clone(core.ToMapAny(ctx.Config["entity"]))
	entity := maps.Clone(core.ToMapAny(entities[name]))
	entity["links"], entities[name] = []any{"url"}, entity
	ctx.Config = maps.Clone(ctx.Config)
	ctx.Config["entity"] = entities
}

// A stream cleans on a goroutine of its own, where it looks up the links its
// entity holds, while the caller may set that entity's data.
func TestConcurrentStreamLinks(t *testing.T) {
	client, err := extendedClient(map[string]any{
		"auth":    map[string]any{"active": false},
		"base":    "http://concurrency.test/api",
		"feature": bare(),
		"system":  map[string]any{"fetch": concurrentFetch("")},
		"extend": []any{&linkedHook{
			sdk.BaseFeature{Version: "0.0.1", Name: "linked", Active: true}}},
	})
	if nil != err {
		t.Fatal(err)
	}
	accessor := listStreamer(client)
	if !accessor.IsValid() {
		t.Skip("no entity of this SDK streams a list")
	}
	ent := accessor.Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
		Interface().(sdk.ProjectNameEntityBase)

	for round := 0; round < concurrencyRounds; round++ {
		explain := map[string]any{"explain": map[string]any{}}
		items := ent.Stream("list", nil, map[string]any{"ctrl": explain})
		for open := true; open; {
			select {
			case item, more := <-items:
				if open = more; nil != item.Err {
					t.Fatal(item.Err)
				}
			default:
				// For the race detector to judge.
				ent.Data(map[string]any{"url": "https://files.example.test/" + addedSecret(round, 0, 0)})
			}
		}
	}
}

// concurrentFeature brings a feature's requests to what it keeps for the
// client: options set beside active, the transport's answer ("fail" with a
// 503, "slow" after the deadline) and the field that counts each request once.
type concurrentFeature struct {
	options map[string]any
	answer  string
	count   string
}

var concurrentFeatures = map[string]concurrentFeature{
	"audit":       {count: "Records"},
	"clienttrack": {count: "Requests"},
	"cost":        {count: "Total.Calls"},
	"idempotency": {options: map[string]any{"methods": []any{"GET", "POST"}}, count: "Issued"},
	"metrics":     {count: "Total.Count"},
	"netsim":      {count: "Calls"},
	"proxy": {options: map[string]any{"url": "http://proxy.concurrency.test:3128"},
		count: "Routed"},
	"ratelimit": {options: map[string]any{"rate": 1000000}},
	"rbac": {options: map[string]any{"rules": map[string]any{"*": "read"},
		"permissions": []any{"read"}}, count: "Allowed"},
	"retry": {options: map[string]any{"count": 1, "delay": map[string]any{"min": 0, "max": 0}},
		answer: "fail", count: "Attempts"},
	"streaming": {count: "Opened"},
	"telemetry": {count: "Spans"},
	"timeout":   {options: map[string]any{"ms": 1}, answer: "slow", count: "Count"},
}

// concurrentFetch answers each request with a list of one record, or as answer
// says.
func concurrentFetch(answer string) func(string, map[string]any) (map[string]any, error) {
	return func(url string, fetchdef map[string]any) (map[string]any, error) {
		status, text := 200, "OK"
		if "fail" == answer {
			status, text = 503, "Service Unavailable"
		}
		if "slow" == answer {
			time.Sleep(50 * time.Millisecond)
		}
		return map[string]any{
			"status":     status,
			"statusText": text,
			"headers":    map[string]any{"content-type": "application/json"},
			"json":       func() any { return []any{map[string]any{"id": "c1"}} },
		}, nil
	}
}

// concurrentList lists the entity the client's named accessor makes.
func concurrentList(client *sdk.ProjectNameSDK, accessor string) error {
	ent := reflect.ValueOf(client).MethodByName(accessor).
		Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
		Interface().(sdk.ProjectNameEntityBase)
	_, err := ent.List(nil, nil)
	return err
}

// concurrentLister is the first of the client's entity accessors whose list
// succeeds, or "" where none does.
func concurrentLister(client *sdk.ProjectNameSDK) string {
	entityType := reflect.TypeOf((*sdk.ProjectNameEntityBase)(nil)).Elem()
	cv := reflect.ValueOf(client)
	for i := 0; i < cv.NumMethod(); i++ {
		at := cv.Method(i).Type()
		name := cv.Type().Method(i).Name
		if 1 == at.NumIn() && 1 == at.NumOut() && entityType == at.Out(0) &&
			nil == concurrentList(client, name) {
			return name
		}
	}
	return ""
}

// concurrentCount is the field of the client's feature that path names: an
// int, or the length of a list.
func concurrentCount(client *sdk.ProjectNameSDK, name, path string) int {
	for _, f := range client.Features {
		if name == f.GetName() {
			v := reflect.ValueOf(f)
			for _, field := range strings.Split(path, ".") {
				v = reflect.Indirect(v).FieldByName(field)
			}
			if reflect.Slice == v.Kind() {
				return v.Len()
			}
			return int(v.Int())
		}
	}
	return -1
}

// concurrentFeatureClient is a live client with the named feature active, or
// with none where name is "".
func concurrentFeatureClient(name string, run concurrentFeature) (*sdk.ProjectNameSDK, error) {
	features := bare()
	opts := map[string]any{
		"auth":    map[string]any{"active": false},
		"base":    "http://concurrency.test/api",
		"system":  map[string]any{"fetch": concurrentFetch(run.answer)},
		"feature": features,
	}
	if "" != name {
		options := map[string]any{"active": true}
		for k, v := range run.options {
			options[k] = v
		}
		features[name] = options
	}
	return sdk.NewProjectNameSDK(atPath(opts))
}

// Requests at once on one client with each of the SDK's features active: what
// a feature keeps for the client is shared by every request, and counts each
// request once.
func TestConcurrentFeatures(t *testing.T) {
	probe, err := concurrentFeatureClient("", concurrentFeature{})
	if nil != err {
		t.Fatal(err)
	}
	entity := concurrentLister(probe)
	if "" == entity {
		t.Skip("no entity of this SDK lists")
	}

	features, _ := sdk.SharedConfig()["feature"].(map[string]any)
	names := []string{}
	for name := range features {
		// The test feature answers in place of the transport.
		if "test" != name {
			names = append(names, name)
		}
	}
	sort.Strings(names)

	ran := 0
	for _, name := range names {
		t.Run(name, func(t *testing.T) {
			run := concurrentFeatures[name]
			client, err := concurrentFeatureClient(name, run)
			if nil != err {
				t.Skipf("the client refuses %s: %v", name, err)
			}
			// A feature can refuse a request by its shape, as validate refuses
			// a list missing a required parameter: list an entity it accepts.
			// The limit of a slow run is left out, as a busy machine passes it.
			probed := concurrentFeature{options: run.options}
			if "slow" == run.answer {
				probed = concurrentFeature{}
			}
			probe, err := concurrentFeatureClient(name, probed)
			lister := ""
			if nil == err {
				lister = concurrentLister(probe)
			}
			if "" == lister {
				t.Skipf("no entity lists with %s active", name)
			}
			rounds := concurrencyRounds / 10
			failed := make([]error, rounds*concurrencyWidth)
			for round := 0; round < rounds; round++ {
				atOnce(func(n int) {
					failed[round*concurrencyWidth+n] = concurrentList(client, lister)
				})
			}
			for i, err := range failed {
				if "" == run.answer && nil != err {
					t.Fatalf("request %d failed: %v", i, err)
				}
				if "" != run.answer && nil == err {
					t.Fatalf("request %d succeeded against a %s transport", i, run.answer)
				}
			}
			if "" != run.count {
				if got := concurrentCount(client, name, run.count); len(failed) != got {
					t.Fatalf("%s is %d after %d requests", run.count, got, len(failed))
				}
			}
			ran++
		})
	}
	t.Logf("features: ran %d of %d", ran, len(names))
}

const abandonedRounds = 10
const heldMark = "x-held"

// heldFeature sits between timeout and cost, and holds an attempt until the
// test lets it go: before it is sent where early, else, by the transport, once
// it is. The attempt then writes on its call, as a wrapper does.
type heldFeature struct {
	sdk.BaseFeature
	early                 bool
	sent, released, ended chan struct{}
	call                  *sdk.Context
	start, late           func(ctx *sdk.Context) // what the call does first, and the attempt last
}

func newHeld(early bool) *heldFeature {
	return &heldFeature{
		BaseFeature: sdk.BaseFeature{Version: "0.0.1", Name: "held", Active: true},
		early:       early,
		sent:        make(chan struct{}),
		released:    make(chan struct{}),
		ended:       make(chan struct{}),
	}
}

func (h *heldFeature) Init(ctx *sdk.Context, options map[string]any) {
	inner := ctx.Utility.Fetcher
	ctx.Utility.Fetcher = func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
		defer close(h.ended)
		if h.early {
			<-h.released
		}
		res, err := inner(ctx, url, fetchdef)
		headers, _ := fetchdef["headers"].(map[string]any)
		for _, written := range []map[string]any{ctx.Out, ctx.Ctrl.Explain, headers} {
			written[heldMark] = "1"
		}
		if nil != h.late {
			h.late(ctx)
		}
		return res, err
	}
}

func (h *heldFeature) PrePoint(ctx *sdk.Context) {
	if nil != h.start {
		h.start(ctx)
	}
}

// The caller comes here with its own call once it has an answer or has given
// up, and goes on once the attempt is sent, unless that is held.
func (h *heldFeature) PreResponse(ctx *sdk.Context) {
	h.call = ctx
	if !h.early {
		<-h.sent
	}
}

// marks counts what the attempt wrote and the caller's call holds.
func (h *heldFeature) marks() int {
	marks := 0
	for _, written := range []map[string]any{h.call.Out, h.call.Ctrl.Explain, h.call.Spec.Headers} {
		if nil != written[heldMark] {
			marks++
		}
	}
	return marks
}

// heldLister names the client's accessor of an entity that lists, on an SDK
// that takes a feature of the test's own and these options.
func heldLister(t *testing.T, options ...string) string {
	t.Helper()
	for _, id := range append(options, "extend") {
		if entry := core.OPTION[id]; nil == entry || nil != entry.Retired {
			t.Skipf("this SDK takes no %s option", id)
		}
	}
	probe, err := concurrentFeatureClient("", concurrentFeature{})
	if nil != err {
		t.Fatal(err)
	}
	accessor := concurrentLister(probe)
	if "" == accessor {
		t.Skip("no entity of this SDK lists")
	}
	return accessor
}

// heldList lists once on a new client whose attempt held holds, and returns
// the client. A project may start retry, which would send another.
func heldList(t *testing.T, held *heldFeature, accessor string, ms int, cost map[string]any) *sdk.ProjectNameSDK {
	t.Helper()
	features := []any{
		map[string]any{"name": "held", "active": true},
		map[string]any{"name": "timeout", "active": true, "ms": ms},
		map[string]any{"name": "retry", "active": false},
	}
	if nil != cost {
		features = append([]any{cost}, features...)
	}
	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{
		"auth": map[string]any{"active": false},
		"base": "http://concurrency.test/api",
		"system": map[string]any{
			"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
				close(held.sent)
				<-held.released
				return concurrentFetch("")(url, fetchdef)
			},
		},
		"feature": features,
		"extend":  []any{held},
	}))
	if nil != err {
		t.Fatal(err)
	}

	ent := reflect.ValueOf(client).MethodByName(accessor).
		Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
		Interface().(sdk.ProjectNameEntityBase)
	if _, err := ent.List(nil, map[string]any{"explain": map[string]any{}, "throw": false}); nil != err {
		t.Fatal(err)
	}
	return client
}

// land lets an attempt the deadline gave up on finish.
func (h *heldFeature) land(t *testing.T) {
	t.Helper()
	close(h.released)
	// Read as the attempt writes, for the race detector to judge.
	h.marks()
	<-h.ended
	if failed, ok := h.call.Ctrl.Err.(*sdk.ProjectNameError); !ok || "timeout" != failed.Code {
		t.Fatalf("a request whose attempt outlived the deadline failed with %v", h.call.Ctrl.Err)
	}
}

// An attempt the deadline gave up on runs on in a goroutine of its own, and
// nothing it writes then reaches the caller. What an attempt taken in time
// wrote does.
func TestConcurrentAbandonedAttempt(t *testing.T) {
	accessor := heldLister(t, "feature.timeout.ms")
	seen := 0
	for round := 0; round < abandonedRounds; round++ {
		held := newHeld(1 == round%2)
		heldList(t, held, accessor, 5, nil)
		held.land(t)
		seen += held.marks()
	}
	t.Logf("timeout: %d abandoned attempt(s), %d write(s) seen by the caller", abandonedRounds, seen)
	if 0 != seen {
		t.Error("an abandoned attempt wrote on its caller's call")
	}

	held := newHeld(false)
	close(held.released)
	heldList(t, held, accessor, 60000, nil)
	if marks := held.marks(); 3 != marks {
		t.Errorf("the caller sees %d of the 3 writes of an attempt taken in time", marks)
	}
}

// An attempt the deadline gave up on masks the links its call held when it
// started, whatever the caller does with its entity since. What the attempt is
// told for itself stays with it.
func TestConcurrentAbandonedSecrets(t *testing.T) {
	accessor := heldLister(t, "feature.timeout.ms")
	for round := 0; round < abandonedRounds; round++ {
		link := "https://files.example.test/e1?sig=" + addedSecret(round, 0, 0)
		told, shown := addedSecret(round, 1, 0), ""
		held := newHeld(1 == round%2)
		held.start = func(ctx *sdk.Context) {
			new(linkedHook).PrePoint(ctx)
			ctx.Entity.Data(map[string]any{"url": link})
			// So many that the list has room to grow where it stands.
			for k := 0; k < 3; k++ {
				ctx.Utility.CleanAddCall(ctx, addedSecret(round, 2, k))
			}
		}
		held.late = func(ctx *sdk.Context) {
			ctx.Utility.CleanAddCall(ctx, told)
			shown, _ = ctx.Utility.Clean(ctx, told+" "+link).(string)
		}
		heldList(t, held, accessor, 5, nil)

		call := held.call
		call.Entity.Data(map[string]any{"id": "e2"})
		close(held.released)
		// Registered and read as the attempt does both, for the race detector to judge.
		call.Utility.CleanAddCall(call, addedSecret(round, 3, 0))
		call.Utility.Clean(call, link)
		<-held.ended
		if "[redacted] [redacted]" != shown {
			t.Errorf("round %d: the attempt shows %s", round, shown)
		}
		if call.Utility.CleanSecret(call, "x-note", told) {
			t.Errorf("round %d: the caller masks what the attempt was told", round)
		}
	}
}

// A file transfer given up at its limit can still be sent on, to a link that
// its call, ended by then, is not told.
func TestConcurrentAbandonedTransfer(t *testing.T) {
	for _, id := range []string{"feature.binary.connect", "system.fetch"} {
		if entry := core.OPTION[id]; nil == entry || nil != entry.Retired {
			t.Skipf("this SDK takes no %s option", id)
		}
	}
	for round := 0; round < abandonedRounds; round++ {
		link := "https://files.example.test/e1?sig=" + addedSecret(round, 0, 0)
		released, followed := make(chan struct{}), make(chan struct{})
		client := newClient(atPath(map[string]any{
			"auth": map[string]any{"active": false},
			"base": "https://api.example.test",
			"feature": map[string]any{
				"binary": map[string]any{"connect": 5},
				"retry":  map[string]any{"active": false}, // a project may start it
			},
			"system": map[string]any{
				"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
					if link == url {
						close(followed)
						return map[string]any{"status": 200, "headers": map[string]any{}}, nil
					}
					<-released
					return map[string]any{"status": 302, "headers": map[string]any{"location": link}}, nil
				},
			},
		}))
		utility := client.GetUtility()
		call := utility.MakeContext(map[string]any{"opname": "load", "ctrl": map[string]any{}},
			client.GetRootCtx())
		_, err := utility.Fetcher(call, "https://api.example.test/e1", map[string]any{"method": "GET",
			"headers": map[string]any{}, "transfer": &core.Transfer{Slot: "file", Direction: "read"}})
		if perr, _ := err.(*sdk.ProjectNameError); nil == perr || "timeout" != perr.Code {
			t.Fatalf("round %d: %v is no timeout", round, err)
		}
		close(released)
		// Registered and read as the transfer does both, for the race detector to judge.
		utility.CleanAddCall(call, addedSecret(round, 1, 0))
		utility.Clean(call, link)
		<-followed
		if utility.CleanSecret(call, "x-note", link) {
			t.Errorf("round %d: the caller masks the link that the transfer was sent on to", round)
		}
	}
}

// chargedAttempts counts the attempts the client's cost feature charged, at a
// price of 1 each: those filed under an operation, and those under _.direct.
func chargedAttempts(client *sdk.ProjectNameSDK) (int, int) {
	charged, direct := 0, 0
	for _, f := range client.Features {
		if "cost" != f.GetName() {
			continue
		}
		ops := reflect.ValueOf(f).Elem().FieldByName("Ops")
		for _, key := range ops.MapKeys() {
			amount := int(ops.MapIndex(key).Elem().FieldByName("Amount").Float())
			if "_.direct" == key.String() {
				direct += amount
			} else {
				charged += amount
			}
		}
	}
	return charged, direct
}

// cost files an attempt the deadline gave up on once, under the operation that
// sent it, whether it was sent before the deadline or after.
func TestConcurrentAbandonedCost(t *testing.T) {
	accessor := heldLister(t, "feature.timeout.ms", "feature.cost.unit")
	charged, direct := 0, 0
	for round := 0; round < abandonedRounds; round++ {
		held := newHeld(1 == round%2)
		client := heldList(t, held, accessor, 5, map[string]any{"name": "cost", "active": true, "unit": 1})
		early, _ := chargedAttempts(client)
		held.land(t)
		if !held.early && 1 != early {
			t.Errorf("round %d: %d attempt(s) charged as the caller gave up on one", round, early)
		}
		if calls := concurrentCount(client, "cost", "Total.Calls"); 1 != calls {
			t.Errorf("round %d: one request counts as %d call(s)", round, calls)
		}
		own, other := chargedAttempts(client)
		charged, direct = charged+own, direct+other
	}
	t.Logf("cost: %d timed out request(s) charged %d attempt(s) to their operation, %d to _.direct",
		abandonedRounds, charged, direct)
	if abandonedRounds != charged || 0 != direct {
		t.Error("an abandoned attempt is not charged to its operation")
	}
}

const refreshStale = "CONCURRENCY-STALE"

// refreshApi is a token endpoint, and an API that refuses refreshStale. A
// refresh takes takems and answers the next token, the first of which lives
// expires seconds where that is set; while failing is set it is a 503, or a
// panic, after 300 ms. Where gapms is set, no request carrying refreshStale is
// refused before all have arrived, and each gapms later than the last.
type refreshApi struct {
	refreshed atomic.Int32
	refused   atomic.Int32
	failing   atomic.Bool
	arrived   sync.WaitGroup
	panics    bool
	takems    int
	gapms     int
	expires   int
}

func (api *refreshApi) fetch(url string, fetchdef map[string]any) (map[string]any, error) {
	if strings.HasSuffix(url, "/auth/token") {
		n := api.refreshed.Add(1)
		if api.failing.Load() {
			time.Sleep(300 * time.Millisecond)
			if api.panics {
				panic("the token exchange panicked")
			}
			return refreshAnswer(503, map[string]any{}), nil
		}
		time.Sleep(time.Duration(api.takems) * time.Millisecond)
		body := map[string]any{"access_token": fmt.Sprintf("ACCESS%02d", n)}
		if 1 == n && 0 < api.expires {
			body["expires_in"] = api.expires
		}
		return refreshAnswer(200, body), nil
	}
	if refreshCarries(url, fetchdef, refreshStale) {
		n := int(api.refused.Add(1))
		if 0 < api.gapms && n <= concurrencyWidth {
			api.arrived.Done()
			refreshWithin(api.arrived.Wait)
		}
		time.Sleep(time.Duration(n*api.gapms) * time.Millisecond)
		return refreshAnswer(401, map[string]any{}), nil
	}
	return refreshAnswer(200, []any{map[string]any{"id": "c1"}}), nil
}

func refreshAnswer(status int, body any) map[string]any {
	return map[string]any{
		"status":     status,
		"statusText": map[int]string{200: "OK", 401: "Unauthorized", 503: "Service Unavailable"}[status],
		"headers":    map[string]any{"content-type": "application/json"},
		"json":       func() any { return body },
	}
}

// refreshCarries tells whether a request carries token: in its URL, in a
// header, or as the user half of a Basic pair.
func refreshCarries(url string, fetchdef map[string]any, token string) bool {
	places := []string{url}
	headers, _ := fetchdef["headers"].(map[string]any)
	for _, value := range headers {
		places = append(places, fmt.Sprint(value))
	}
	for _, text := range places {
		if strings.Contains(text, token) {
			return true
		}
		if 6 <= len(text) && strings.EqualFold("Basic ", text[:6]) {
			pair, err := base64.StdEncoding.DecodeString(strings.TrimSpace(text[6:]))
			if nil == err && strings.HasPrefix(string(pair), token+":") {
				return true
			}
		}
	}
	return false
}

// refreshAccessor is the accessor these tests list with. Where they cannot
// run on this SDK it skips, saying why after label.
func refreshAccessor(t *testing.T, label string) string {
	t.Helper()
	config := sdk.SharedConfig()
	features, _ := config["feature"].(map[string]any)
	options, _ := config["options"].(map[string]any)
	skip := ""
	switch {
	case nil == features["secrets"]:
		skip = "this SDK lacks the secrets feature"
	case nil == atHome(options)["auth"]:
		skip = "this SDK's config declares no auth"
	case nil == keyed(nil):
		skip = unkeyed
	}
	accessor := ""
	if "" == skip {
		probe, err := concurrentFeatureClient("", concurrentFeature{})
		if nil != err {
			t.Fatal(err)
		}
		if accessor = concurrentLister(probe); "" == accessor {
			skip = "no entity of this SDK lists"
		}
	}
	if "" != skip {
		t.Skipf("%s: skipped, %s", label, skip)
	}
	return accessor
}

// refreshClient is a live client whose secrets feature refreshes its token at
// api, holding one to start with where token gives it. A project may start
// retry, which would send another request.
func refreshClient(t *testing.T, api *refreshApi, cache bool, token ...any) *sdk.ProjectNameSDK {
	t.Helper()
	features := bare()
	features["retry"] = map[string]any{"active": false}
	features["secrets"] = map[string]any{"active": true, "cache": cache, "exchange": map[string]any{
		"active": true, "grant": "refresh_token", "url": "http://concurrency.test/api/auth/token",
		"request": "refresh_token", "response": "access_token",
		"statuses": []any{401}, "retries": 1}}
	opts := credential(token...)
	opts["refresh"] = "CONCURRENCY-REFRESH"
	opts["base"] = "http://concurrency.test/api"
	opts["system"] = map[string]any{"fetch": api.fetch}
	opts["feature"] = features
	client, err := extendedClient(keyed(atPath(opts)))
	if nil != err {
		t.Fatal(err)
	}
	return client
}

// refreshLists lists on concurrencyWidth goroutines released together, the
// nth after n times gapms, and returns what each list failed with.
func refreshLists(client *sdk.ProjectNameSDK, accessor string, gapms int) []error {
	failed := make([]error, concurrencyWidth)
	atOnce(func(n int) {
		time.Sleep(time.Duration(n*gapms) * time.Millisecond)
		failed[n] = concurrentList(client, accessor)
	})
	return failed
}

func refreshSucceeded(failed []error) int {
	ok := 0
	for _, err := range failed {
		if nil == err {
			ok++
		}
	}
	return ok
}

// refreshWithin runs body and tells whether it ended within a deadline.
func refreshWithin(body func()) bool {
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		body()
	}()
	select {
	case <-ended:
		return true
	case <-time.After(10 * time.Second):
		return false
	}
}

// First requests at once on one client while its token endpoint fails: they
// make one refresh between them and each fails with its error, and the first
// request after it refreshes again.
func TestConcurrentFirstRequestsShareFailedRefresh(t *testing.T) {
	accessor := refreshAccessor(t, "refresh")
	api := &refreshApi{}
	api.failing.Store(true)
	client := refreshClient(t, api, true)
	failed := refreshLists(client, accessor, 0)
	first := api.refreshed.Load()
	shared := 0
	for _, err := range failed {
		if nil != err && strings.Contains(err.Error(), "token exchange failed: 503") {
			shared++
		}
	}
	api.failing.Store(false)
	next := concurrentList(client, accessor)

	t.Logf("refresh: %d of %d first requests shared %d failed refresh(s)",
		shared, concurrencyWidth, first)
	if 1 != first {
		t.Fatalf("the first requests made %d refreshes", first)
	}
	if concurrencyWidth != shared {
		t.Fatalf("the first requests failed with: %v", failed)
	}
	if nil != next || 2 != api.refreshed.Load() {
		t.Fatalf("the request after the failure: %v, after %d refreshes", next, api.refreshed.Load())
	}
}

// First requests at once on one client while its token refresh panics: none
// is left waiting on it, and the first request after it refreshes again.
func TestConcurrentPanickedRefresh(t *testing.T) {
	accessor := refreshAccessor(t, "panic")
	api := &refreshApi{panics: true}
	api.failing.Store(true)
	client := refreshClient(t, api, true)
	var failed []error
	if !refreshWithin(func() { failed = refreshLists(client, accessor, 0) }) {
		t.Fatal("the first requests are still waiting on a refresh that panicked")
	}
	first := api.refreshed.Load()
	shared := 0
	for _, err := range failed {
		if nil != err && (strings.Contains(err.Error(), "panicked") ||
			strings.Contains(err.Error(), "did not finish")) {
			shared++
		}
	}
	api.failing.Store(false)
	var next error
	if !refreshWithin(func() { next = concurrentList(client, accessor) }) {
		t.Fatal("the request after the panic is still waiting")
	}

	t.Logf("panic: %d of %d first requests shared %d panicked refresh(s)",
		shared, concurrencyWidth, first)
	if 1 != first || concurrencyWidth != shared {
		t.Fatalf("the first requests made %d refreshes and failed with: %v", first, failed)
	}
	if nil != next || 2 != api.refreshed.Load() {
		t.Fatalf("the request after the panic: %v, after %d refreshes", next, api.refreshed.Load())
	}
}

// Requests at once whose token the API refuses, each refusal answered later
// than the last: they make one refresh between them.
func TestConcurrentRefusedRequestsShareRefresh(t *testing.T) {
	accessor := refreshAccessor(t, "refusal")
	api := &refreshApi{takems: 10, gapms: 5}
	api.arrived.Add(concurrencyWidth)
	failed := refreshLists(refreshClient(t, api, true, refreshStale), accessor, 0)

	t.Logf("refusal: %d of %d refused requests shared %d refresh(s)",
		refreshSucceeded(failed), api.refused.Load(), api.refreshed.Load())
	if concurrencyWidth != api.refused.Load() || concurrencyWidth != refreshSucceeded(failed) {
		t.Fatalf("%d requests refused, failed with: %v", api.refused.Load(), failed)
	}
	if 1 != api.refreshed.Load() {
		t.Fatalf("%d refreshes", api.refreshed.Load())
	}
}

// Requests begun one after another while a token is refreshed, each carrying
// the token held when it began: a request refused for its token takes the one
// refreshed since, rather than refreshing again.
func TestConcurrentRequestsCompareTheTokenTheySent(t *testing.T) {
	accessor := refreshAccessor(t, "placement")
	api := &refreshApi{takems: 10}
	failed := refreshLists(refreshClient(t, api, true, refreshStale), accessor, 5)

	t.Logf("placement: %d of %d requests made while a token was refreshed shared %d refresh(s)",
		refreshSucceeded(failed), concurrencyWidth, api.refreshed.Load())
	if concurrencyWidth != refreshSucceeded(failed) {
		t.Fatalf("requests failed with: %v", failed)
	}
	if 1 != api.refreshed.Load() {
		t.Fatalf("%d refreshes", api.refreshed.Load())
	}
}

// Requests begun one after another once the token is past its life: they make
// one renewal between them.
func TestConcurrentRenewalsShareRefresh(t *testing.T) {
	accessor := refreshAccessor(t, "renewal")
	api := &refreshApi{takems: 10, expires: 1}
	client := refreshClient(t, api, true)
	if err := concurrentList(client, accessor); nil != err {
		t.Fatalf("the first request failed: %v", err)
	}
	time.Sleep(1100 * time.Millisecond)
	failed := refreshLists(client, accessor, 5)
	renewed := api.refreshed.Load() - 1

	t.Logf("renewal: %d of %d requests past their token's life shared %d refresh(s)",
		refreshSucceeded(failed), concurrencyWidth, renewed)
	if concurrencyWidth != refreshSucceeded(failed) {
		t.Fatalf("requests failed with: %v", failed)
	}
	if 1 != renewed {
		t.Fatalf("%d renewals", renewed)
	}
}

// Requests that ask the provider chain again while a token is refreshed, as
// every request of a client with its cache off does: they take that
// refresh's token.
func TestConcurrentResolutionsDuringRefresh(t *testing.T) {
	accessor := refreshAccessor(t, "resolution")
	api := &refreshApi{takems: 50}
	client := refreshClient(t, api, false, refreshStale)
	var refused sync.WaitGroup
	var first []error
	refused.Add(1)
	go func() {
		defer refused.Done()
		first = refreshLists(client, accessor, 0)
	}()
	time.Sleep(20 * time.Millisecond)
	failed := refreshLists(client, accessor, 0)
	refused.Wait()

	t.Logf("resolution: %d of %d requests resolving while a token was refreshed shared %d refresh(s)",
		refreshSucceeded(failed), concurrencyWidth, api.refreshed.Load())
	if concurrencyWidth != refreshSucceeded(failed) || concurrencyWidth != refreshSucceeded(first) {
		t.Fatalf("requests failed with: %v, %v", first, failed)
	}
	if 1 != api.refreshed.Load() {
		t.Fatalf("%d refreshes", api.refreshed.Load())
	}
}
