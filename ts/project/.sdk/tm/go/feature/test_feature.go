package feature

import (
	"bytes"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"math/rand"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/core/session"
	"GOMODULE/utility"
)

// Where the links that the mock hands out point, and how long one lasts.
const linkOrigin = "https://files.test.invalid"
const linkLasts = time.Hour

// The `body.<key>` form of an op's response transform: the mock wraps its
// payload in <key> so the transform can unwrap it again.
var envelopeResRe = regexp.MustCompile("^`body\\.(.+)`$")

// The key a list's response transform
// ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
var itemEnvelopeRe = regexp.MustCompile("^`\\.([^.`$]+)`$")

func itemEnvelopeKey(restf any) string {
	list, ok := restf.([]any)
	if !ok || len(list) != 3 || list[0] != "`$EACH`" || list[1] != "body" {
		return ""
	}
	child, _ := list[2].(map[string]any)
	merge, _ := child["`$MERGE`"].(string)
	if m := itemEnvelopeRe.FindStringSubmatch(merge); m != nil {
		return m[1]
	}
	return ""
}

// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
func declaredIdField(config map[string]any, entityName string) string {
	field, _ := vs.GetPath(config, []any{"entity", entityName, "id", "field"}).(string)
	if field == "id" {
		return ""
	}
	return field
}

// The keys besides `id` a record is found by: declared field, then route
// parameter.
func ownIdFields(config map[string]any, entityName string) []string {
	out := []string{}
	for _, field := range []string{declaredIdField(config, entityName), routeIdField(config, entityName)} {
		if field != "" && field != "id" && (len(out) == 0 || out[0] != field) {
			out = append(out, field)
		}
	}
	return out
}

// The parameter the entity's own route ends in, else the one query parameter
// it requires. A route that ends in a literal gives its last parameter, where
// no operation has a better answer.
func routeIdField(config map[string]any, entityName string) string {
	fallback := ""
	for _, opname := range []string{"load", "remove", "update", "patch"} {
		canonical := ownPoints(vs.GetPath(config, []any{"entity", entityName, "op", opname, "points"}))
		var best any
		var parts []any
		terminal := false
		for _, pt := range canonical {
			ptparts, _ := vs.GetProp(pt, "parts").([]any)
			ptterm := len(ptparts) > 0 && strings.HasPrefix(fmt.Sprint(ptparts[len(ptparts)-1]), "{")
			if best == nil || (ptterm != terminal && ptterm) ||
				(ptterm == terminal && len(ptparts) < len(parts)) {
				best, parts, terminal = pt, ptparts, ptterm
			}
		}
		names := []string{}
		for _, part := range parts {
			if m := pathParamPart.FindStringSubmatch(fmt.Sprint(part)); m != nil {
				names = append(names, m[1])
			}
		}
		if terminal && len(names) > 0 {
			return names[len(names)-1]
		}
		reqd := []string{}
		query, _ := vs.GetPath(best, []any{"args", "query"}).([]any)
		for _, arg := range query {
			if vs.GetProp(arg, "reqd") == true {
				reqd = append(reqd, fmt.Sprint(vs.GetProp(arg, "name")))
			}
		}
		if len(reqd) == 1 {
			return reqd[0]
		}
		if fallback == "" && len(names) > 0 {
			fallback = names[len(names)-1]
		}
	}
	if fallback == "" {
		return "id"
	}
	return fallback
}

func mockEnvelope(ctx *core.Context, data any) any {
	if data == nil || ctx.Point == nil {
		return data
	}
	tm, ok := ctx.Point["transform"].(map[string]any)
	if !ok {
		return data
	}
	if key := itemEnvelopeKey(tm["res"]); key != "" {
		if items, isList := data.([]any); isList {
			out := make([]any, len(items))
			for i, item := range items {
				out[i] = map[string]any{key: item}
			}
			return out
		}
	}
	restf, ok := tm["res"].(string)
	if !ok {
		return data
	}
	m := envelopeResRe.FindStringSubmatch(restf)
	if m == nil {
		return data
	}
	segs := strings.Split(m[1], ".")
	out := data
	for i := len(segs) - 1; 0 <= i; i-- {
		out = map[string]any{segs[i]: out}
	}
	return out
}

type TestFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	// Requests at once share the records and the call count, under mu.
	mu       sync.Mutex
	netcalls int
	records  map[string]any
	// A slot's bytes, beside the records and never in them.
	slotsMu sync.Mutex
	bytes   map[string]*storedSlot
	// By URL.
	uploads map[string]*heldUpload
	secret  string
}

func mintId() string {
	return fmt.Sprintf("%04x%04x%04x%04x",
		rand.Intn(0x10000), rand.Intn(0x10000), rand.Intn(0x10000), rand.Intn(0x10000))
}

func NewTestFeature() *TestFeature {
	return &TestFeature{
		secret: mintId(),
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "test",
			Active:  true,
		},
	}
}

func (f *TestFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options

	entity := core.ToMapAny(vs.GetProp(f.options, "entity"))
	if nil == entity {
		entity = map[string]any{}
	}
	f.records = entity
	f.bytes = map[string]*storedSlot{}
	f.uploads = map[string]*heldUpload{}
	f.SeedSlots(core.ToMapAny(vs.GetProp(f.options, "binary")))

	f.client.Mode = "test"

	// Ensure entity ids are correct.
	vs.Walk(entity, func(key *string, val any, parent any, path []string) any {
		if len(path) == 2 {
			if m, ok := val.(map[string]any); ok {
				if key != nil {
					m["id"] = *key
					declared := declaredIdField(ctx.Config, path[0])
					for _, idField := range ownIdFields(ctx.Config, path[0]) {
						// A seed that says what its route's parameter holds keeps it.
						if idField == declared || m[idField] == nil {
							m[idField] = *key
						}
					}
				}
			}
		}
		return val
	})

	self := f

	// Answers nil where it needs the request's body and was not given it.
	answer := func(ctx *core.Context, fetchdef map[string]any, body *mockBody) map[string]any {
		respond := func(status int, data any, extra map[string]any) map[string]any {
			return self.Respond(ctx, status, data, extra)
		}

		// What an operation answers, with the links that its point hands out.
		handed := func(data any) map[string]any {
			if links, _ := ctx.Point["links"].([]any); 0 == len(links) {
				return respond(200, data, nil)
			}
			headers := self.linked(ctx, data)
			return respond(200, data, map[string]any{"headers": headers})
		}

		op := ctx.Op
		self.mu.Lock()
		defer self.mu.Unlock()
		// A record created for an entity nothing seeded is kept for the next call.
		entmap := core.ToMapAny(vs.GetProp(entity, op.Entity))
		if entmap == nil {
			entmap = map[string]any{}
			entity[op.Entity] = entmap
		}

		slotkind := slotKind(ctx.Config, op.Entity, ctx.Point, op.Name)
		if "read" == slotkind || "write" == slotkind {
			return self.slotAnswer(ctx, op, entmap, fetchdef, slotkind, respond, body)
		}

		if op.Name == "load" {
			found := self.matching(ctx, op, entmap, ctx.Reqmatch)
			ent := vs.GetElem(found, 0)
			if ent == nil {
				return respond(404, nil, map[string]any{"statusText": "Not found"})
			}
			vs.DelProp(ent, "$KEY")
			out := vs.Clone(ent)
			return handed(out)
		} else if op.Name == "list" {
			found := self.matching(ctx, op, entmap, ctx.Reqmatch)
			if found == nil {
				return respond(404, nil, map[string]any{"statusText": "Not found"})
			}
			for _, item := range found {
				vs.DelProp(item, "$KEY")
			}
			out := vs.Clone(found)
			return handed(out)
		} else if op.Name == "update" || op.Name == "patch" {
			found := self.matching(ctx, op, entmap, testRecord(ctx))
			ent := vs.GetElem(found, 0)
			if ent == nil {
				// update miss: 404, never another record
				return respond(404, nil, map[string]any{"statusText": "Not found"})
			}
			if "parts" == slotkind && nil == body {
				return nil
			}
			if _, ok := ent.(map[string]any); ok && ctx.Reqdata != nil {
				takeOver(ent, testRecord(ctx))
			}
			vs.DelProp(ent, "$KEY")
			out := vs.Clone(ent)
			if "parts" == slotkind {
				return self.partsAnswer(ctx, op.Entity, vs.GetProp(ent, "id"), fetchdef,
					func() map[string]any { return handed(out) }, body)
			}
			return handed(out)
		} else if op.Name == "remove" {
			found := self.matching(ctx, op, entmap, ctx.Reqmatch)
			ent := vs.GetElem(found, 0)
			// Remove only the first matched entity. If nothing matches,
			// succeed as a no-op rather than erroring. An action has an
			// endpoint of its own, which leaves the record.
			if entm, ok := ent.(map[string]any); ok && nil == actionOf(ctx.Point) {
				id := vs.GetProp(entm, "id")
				vs.DelProp(entmap, id)
			}
			return respond(200, nil, nil)
		} else if op.Name == "create" {
			if "parts" == slotkind && nil == body {
				return nil
			}
			_ = self.buildArgs(ctx, op, ctx.Reqdata)
			id := core.SentForm(utility.ParamValue(ctx, ctx.Point, "id"))
			if id == nil {
				id = mintId()
			}

			ent := vs.Clone(testRecord(ctx))
			if held, ok := vs.GetProp(entmap, id).(map[string]any); ok && nil != actionOf(ctx.Point) {
				ent = takeOver(held, ent)
			}
			if entm, ok := ent.(map[string]any); ok {
				entm["id"] = id
				for _, idField := range ownIdFields(ctx.Config, op.Entity) {
					if entm[idField] == nil {
						entm[idField] = id
					}
				}
				if far := partsFar(ctx); nil != far {
					far.Opened(ctx, entm)
				}
				vs.SetProp(entmap, id, entm)
				vs.DelProp(entm, "$KEY")
				out := vs.Clone(entm)
				if "parts" == slotkind {
					return self.partsAnswer(ctx, op.Entity, id, fetchdef,
						func() map[string]any { return handed(out) }, body)
				}
				return handed(out)
			}
			return handed(ent)
		}

		return respond(404, nil, map[string]any{"statusText": "Unknown operation"})
	}

	testFetcher := func(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
		leg := core.RequestTransfer(ctx, fetchdef)
		if strings.HasPrefix(fullurl, linkOrigin) || (nil != leg && leg.Leg) {
			return self.linkAnswer(ctx, fullurl, fetchdef, leg)
		}
		if far := partsFar(ctx); nil != far {
			if told, err := far.Answer(self, ctx, fetchdef); nil != err {
				return nil, err
			} else if nil != told {
				return told, nil
			}
		}
		if out := answer(ctx, fetchdef, nil); nil != out {
			return out, nil
		}
		// A body is read only for a record that is there, and outside the lock,
		// as its source can make a request of its own; the answer then looks the
		// record up again.
		data, err := requestBytes(fetchdef["body"])
		return answer(ctx, fetchdef, &mockBody{data, err}), nil
	}

	// Optional network behaviour simulation over the mock transport. Enable
	// per test via `TestSDK(map[string]any{"net": ...}, nil)`. When `net` is
	// absent the mock behaves exactly as before (no wrapping), so existing
	// generated tests are unaffected.
	net := core.ToMapAny(vs.GetProp(f.options, "net"))
	if net == nil {
		ctx.Utility.Fetcher = testFetcher
	} else {
		ctx.Utility.Fetcher = f.makeNetsim(net, testFetcher)
	}
}

func (f *TestFeature) Respond(ctx *core.Context, status int, data any,
	extra map[string]any) map[string]any {
	payload := mockEnvelope(ctx, data)
	out := map[string]any{
		"status":     status,
		"statusText": "OK",
		"json":       (func() any)(func() any { return payload }),
		// Bytes, not text: the mock offers no text.
		"body": []byte("not-used"),
	}
	if extra != nil {
		for k, v := range extra {
			out[k] = v
		}
	}
	return out
}

// makeNetsim wraps a transport with simulated network conditions: latency
// (fixed or {min,max}), a budget of first-N failures (`failTimes` ->
// `failStatus`), first-N connection errors (`errorTimes`), or a hard
// `offline` outage. Counter-driven, so simulations are deterministic
// across a test.
func (f *TestFeature) makeNetsim(net map[string]any, inner core.FetcherFunc) core.FetcherFunc {
	f.netcalls = 0

	pickLatency := func() int {
		l, has := net["latency"]
		if !has || l == nil {
			return 0
		}
		if lm, ok := l.(map[string]any); ok {
			min := foptInt(lm, "min", 0)
			max := foptInt(lm, "max", min)
			if max <= min {
				return min
			}
			return min + ((max - min) >> 1)
		}
		fixed := foptInt(net, "latency", 0)
		if fixed < 0 {
			return 0
		}
		return fixed
	}

	sleep := func(ms int, fetchdef map[string]any) error {
		return fwait(net, fsignal(fetchdef), ms)
	}
	body, _ := net["body"].(map[string]any)
	faults := core.BodyFaults(body, func(ms int) error { return fwait(net, nil, ms) })

	return func(ctx *core.Context, url string, fetchdef map[string]any) (any, error) {
		f.mu.Lock()
		f.netcalls++
		call := f.netcalls
		f.mu.Unlock()

		if netOffline, ok := net["offline"].(bool); ok && netOffline {
			if err := sleep(pickLatency(), fetchdef); err != nil {
				return nil, err
			}
			return nil, ctx.MakeError("netsim_offline",
				"Simulated network offline (URL was: \""+url+"\")")
		}
		if call <= foptInt(net, "errorTimes", 0) {
			if err := sleep(pickLatency(), fetchdef); err != nil {
				return nil, err
			}
			return nil, ctx.MakeError("netsim_conn",
				fmt.Sprintf("Simulated connection error (call %d)", call))
		}
		if call <= foptInt(net, "failTimes", 0) {
			if err := sleep(pickLatency(), fetchdef); err != nil {
				return nil, err
			}
			status := foptInt(net, "failStatus", 503)
			return map[string]any{
				"status":     status,
				"statusText": "Simulated Failure",
				"body":       []byte("not-used"),
				"json":       (func() any)(func() any { return nil }),
				"headers":    map[string]any{},
			}, nil
		}
		if err := sleep(pickLatency(), fetchdef); err != nil {
			return nil, err
		}
		res, err := inner(ctx, url, fetchdef)
		if nil != err {
			return res, err
		}
		return faults(ctx, res, fetchdef), nil
	}
}

var idDigits = regexp.MustCompile("^[0-9]+$")

// An id is compared as text: the call or the record may hold it as a number.
func idForms(val any) []any {
	text := core.WireText(val)
	if idDigits.MatchString(text) {
		return []any{map[string]any{"`$LIKE`": "^" + text + "$"}}
	}
	if 0 != vs.T_number&vs.Typify(val) {
		return []any{val, text}
	}
	return []any{core.SentForm(val)}
}

func actionOf(point any) any {
	return vs.GetPath(point, []any{"select", "$action"})
}

// The entity's own endpoints, or those of its actions where it has no other.
func ownPoints(points any) []any {
	all, _ := points.([]any)
	own := []any{}
	for _, point := range all {
		if nil == actionOf(point) {
			own = append(own, point)
		}
	}
	if 0 == len(own) {
		return all
	}
	return own
}

// takeOver merges what a call gives into a stored record. A list takes the
// stored one's place, where struct's merge joins the two item by item.
func takeOver(held any, given any) any {
	clearLists(held, given)
	return vs.Merge([]any{held, given})
}

func clearLists(held any, given any) {
	for _, item := range vs.Items(given) {
		key, val := item[0], item[1]
		old := vs.GetProp(held, key)
		if vs.IsList(val) && vs.IsList(old) {
			vs.SetProp(held, key, []any{})
		} else if vs.IsMap(val) && vs.IsMap(old) {
			clearLists(old, val)
		}
	}
}

// The record the mock keeps: the request data without `$body`, which only the
// wire carries, and `$action`. What the path names is the text it has there.
func testRecord(ctx *core.Context) map[string]any {
	if ctx.Reqdata == nil {
		return nil
	}
	out := make(map[string]any, len(ctx.Reqdata))
	for k, v := range ctx.Reqdata {
		if "$body" != k && "$action" != k {
			out[k] = core.BodyForm(v)
		}
	}
	for _, arg := range utility.DeclaredArgs(ctx.Point, "params") {
		if name, _ := vs.GetProp(arg, "name").(string); nil != out[name] {
			out[name] = core.SentForm(ctx.Reqdata[name])
		}
	}
	return out
}

// The stored records a call means. The route it took may ask for more than
// the one buildArgs reads, or take it from the entity. Most seeds name no
// parent, so that rules out only a record that holds another value.
func (f *TestFeature) matching(ctx *core.Context, op *core.Operation, entmap map[string]any,
	args map[string]any) []any {
	found := vs.Select(entmap, f.buildArgs(ctx, op, args))
	if nil == ctx.Point || nil != actionOf(ctx.Point) {
		return found
	}

	needs := map[string]string{}
	for _, kind := range []string{"params", "query"} {
		list, _ := vs.GetPath(ctx.Point, []any{"args", kind}).([]any)
		for _, arg := range list {
			name, _ := vs.GetProp(arg, "name").(string)
			val := vs.GetProp(args, name)
			if "params" == kind {
				val = utility.ParamValue(ctx, ctx.Point, name)
			}
			if true == vs.GetProp(arg, "reqd") && "id" != name && nil != val {
				needs[name] = core.WireText(val)
			}
		}
	}

	idfrom := vs.GetPath(ctx.Config, []any{"entity", op.Entity, "id", "from"})
	out := []any{}
	for _, ent := range found {
		means := true
		for name, val := range needs {
			held := []string{}
			for _, one := range []any{vs.GetProp(ent, name), vs.GetPath(ent, vs.GetProp(idfrom, name))} {
				if nil != one && !vs.IsNode(one) {
					held = append(held, core.WireText(one))
				}
			}
			means = means && (0 == len(held) || containsString(held, val))
		}
		if means {
			out = append(out, ent)
		}
	}
	return out
}

func (f *TestFeature) buildArgs(ctx *core.Context, op *core.Operation, args map[string]any) any {
	opname := op.Name

	// Pick the entity's own endpoint from config, not a cross-reference from
	// another resource that also returns it — the same rule makePoint falls
	// back to, so the seed-data query is built from the endpoint the request
	// will actually be sent to: a terminal `{id}` marks a record route, and
	// failing that the shallower path wins.
	points := ownPoints(vs.GetPath(ctx.Config, []any{"entity", ctx.Entity.GetName(), "op", opname, "points"}))
	point := vs.GetElem(points, 0)
	if 0 < len(points) {
		partsLen := func(p any) int {
			if parts, ok := vs.GetProp(p, "parts").([]any); ok {
				return len(parts)
			}
			return 0
		}
		terminalParam := func(p any) bool {
			parts, ok := vs.GetProp(p, "parts").([]any)
			if !ok || 0 == len(parts) {
				return false
			}
			last, _ := parts[len(parts)-1].(string)
			return strings.HasPrefix(last, "{")
		}
		for _, cand := range points {
			candTerm := terminalParam(cand)
			bestTerm := terminalParam(point)
			if candTerm != bestTerm {
				if candTerm {
					point = cand
				}
			} else if partsLen(cand) < partsLen(point) {
				point = cand
			}
		}
	}

	// Path AND query: a path-only read misses a query-addressed record
	// (e.g. GET /result?trace_id=), which has no path param at all.
	compared := []string{"id"}
	for _, kind := range []string{"params", "query"} {
		needs, _ := vs.GetPath(point, []any{"args", kind}).([]any)
		for _, arg := range needs {
			if true == vs.GetProp(arg, "reqd") {
				compared = append(compared, fmt.Sprint(vs.GetProp(arg, "name")))
			}
		}
	}

	qand := []any{}
	q := map[string]any{"`$AND`": &qand}

	entityName := ctx.Entity.GetName()
	idfrom, _ := vs.GetPath(ctx.Config, []any{"entity", entityName, "id", "from"}).(map[string]any)

	names := vs.KeysOf(args)

	// With no id in the call, the entity's held id (or composite parts) stands in.
	if vs.GetProp(args, "id") == nil {
		parts, _ := vs.GetPath(ctx.Config, []any{"entity", entityName, "id", "parts"}).([]any)
		if parts == nil && opname != "list" {
			parts = []any{"id"}
		}
		for _, part := range parts {
			pname := fmt.Sprint(part)
			if !containsString(names, pname) &&
				(heldValue(ctx.Match, pname) || heldValue(ctx.Data, pname)) {
				names = append(names, pname)
			}
		}
	}

	for _, key := range names {
		if containsString(compared, key) {
			v := utility.ParamValue(ctx, ctx.Point, key)
			ka := vs.GetProp(op.Alias, key)

			qor := []any{}
			for _, form := range idForms(v) {
				qor = append(qor, map[string]any{key: form})
				if kas, ok := ka.(string); ok {
					qor = append(qor, map[string]any{kas: form})
				}

				// An alternative, never a replacement: a seed keeping the
				// parameter flat is still found.
				if kf, ok := idfrom[key].(string); ok && kf != key {
					qor = append(qor, nestPath(kf, form))
				}
			}

			qand = append(qand, map[string]any{"`$OR`": qor})
		}
	}

	// Update the slice behind the pointer.
	q["`$AND`"] = qand

	if ctx.Ctrl.Explain != nil {
		ctx.Ctrl.Explain["test"] = map[string]any{"query": q}
	}

	return q
}

// A slot's bytes and their validators.
type storedSlot struct {
	data   []byte
	mtype  string
	etag   string
	digest string
	// Seeded with no type: served as the type the point declares.
	untyped bool
}

// What a point moves: bytes out of a slot, bytes into one, or a multipart
// body whose binary fields each fill a slot. An unnamed raw binary body is a
// slot's only where the entity also reads an unnamed slot; elsewhere it is
// the operation's own body, and the operation answers as any other.
func slotKind(config map[string]any, entity string, point map[string]any, opname string) string {
	writes := "create" == opname || "update" == opname || "patch" == opname
	response, _ := point["response"].(map[string]any)
	body, _ := point["body"].(map[string]any)
	if "load" == opname && "raw" == response["kind"] && true == response["binary"] {
		return "read"
	}
	if writes && "raw" == body["kind"] && true == body["binary"] {
		if action, _ := vs.GetPath(point, []any{"select", "$action"}).(string); "" != action ||
			unnamedRead(config, entity) {
			return "write"
		}
		return ""
	}
	if writes && "multipart" == body["kind"] && 0 < len(binaryFields(point)) {
		return "parts"
	}
	return ""
}

func unnamedRead(config map[string]any, entity string) bool {
	points, _ := vs.GetPath(config, []any{"entity", entity, "op", "load", "points"}).([]any)
	for _, p := range points {
		pm, _ := p.(map[string]any)
		action, _ := vs.GetPath(pm, []any{"select", "$action"}).(string)
		if "" == action && false != pm["active"] && "raw" == vs.GetPath(pm, []any{"response", "kind"}) &&
			true == vs.GetPath(pm, []any{"response", "binary"}) {
			return true
		}
	}
	return false
}

func binaryFields(point map[string]any) []string {
	body, _ := point["body"].(map[string]any)
	fields, _ := body["fields"].([]any)
	out := []string{}
	for _, f := range fields {
		if fm, ok := f.(map[string]any); ok && true == fm["binary"] {
			if name, ok := fm["name"].(string); ok {
				out = append(out, name)
			}
		}
	}
	return out
}

var pathParamPart = regexp.MustCompile(`^\{([^{}/]+)\}$`)

func slotKey(entity string, id any, slot string) string {
	return entity + "\x00" + fmt.Sprint(id) + "\x00" + slot
}

func seedBytes(value any) []byte {
	switch v := value.(type) {
	case string:
		return []byte(v)
	case []byte:
		return append([]byte(nil), v...)
	case []any:
		out := make([]byte, len(v))
		for i, b := range v {
			if octet, ok := b.(uint8); ok {
				out[i] = octet
			} else {
				out[i] = byte(core.ToInt(b))
			}
		}
		return out
	}
	return []byte{}
}

// `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
// where content is a string (its UTF-8), bytes, or a list of byte values.
// The entity's unnamed slot is seeded as `$body`. A seeded digest is answered
// as given, so a test can serve one that does not match. A test seeds more
// the same way.
func (f *TestFeature) SeedSlots(seeds map[string]any) {
	f.slotsMu.Lock()
	defer f.slotsMu.Unlock()
	for entity, ids := range seeds {
		for id, slots := range core.ToMapAny(ids) {
			for slot, seed := range core.ToMapAny(slots) {
				if "$body" == slot {
					slot = ""
				}
				stored := &storedSlot{mtype: "application/octet-stream", untyped: true}
				if plain, ok := seed.(map[string]any); ok {
					stored.data = seedBytes(plain["data"])
					if t, ok := plain["type"].(string); ok {
						stored.mtype, stored.untyped = t, false
					}
					stored.digest, _ = plain["digest"].(string)
				} else {
					stored.data = seedBytes(seed)
				}
				f.bytes[slotKey(entity, id, slot)] = stored
			}
		}
	}
}

// Slots described, never their bytes: `{ entity: { id: { slot: { size, type, etag } } } }`.
// A file at a URL that a caller gave is in none.
func (f *TestFeature) Slots() map[string]any {
	f.slotsMu.Lock()
	defer f.slotsMu.Unlock()
	out := map[string]any{}
	for key, stored := range f.bytes {
		parts := strings.SplitN(key, "\x00", 3)
		if 3 != len(parts) {
			continue
		}
		ent, _ := out[parts[0]].(map[string]any)
		if nil == ent {
			ent = map[string]any{}
			out[parts[0]] = ent
		}
		rec, _ := ent[parts[1]].(map[string]any)
		if nil == rec {
			rec = map[string]any{}
			ent[parts[1]] = rec
		}
		rec[parts[2]] = describeSlot(tagged(stored))
	}
	return out
}

func describeSlot(stored *storedSlot) map[string]any {
	return map[string]any{"size": len(stored.data), "type": stored.mtype, "etag": stored.etag}
}

// The strong etag and the digest, computed once.
func tagged(stored *storedSlot) *storedSlot {
	if "" == stored.etag {
		sum := sha256.Sum256(stored.data)
		if "" == stored.digest {
			stored.digest = "sha-256=:" + base64.StdEncoding.EncodeToString(sum[:]) + ":"
		}
		stored.etag = `"` + hex.EncodeToString(sum[:16]) + `"`
	}
	return stored
}

// A request's body as the mock read it.
type mockBody struct {
	data []byte
	err  error
}

// The whole request body as bytes, copied: the caller keeps its own buffer.
// Not bodyBytes: hmac_feature.go shares the package.
func requestBytes(body any) ([]byte, error) {
	switch b := body.(type) {
	case nil:
		return []byte{}, nil
	case []byte:
		return append([]byte(nil), b...), nil
	case string:
		return []byte(b), nil
	case io.Reader:
		return io.ReadAll(b)
	}
	return []byte(fmt.Sprint(body)), nil
}

func etagList(header string) []string {
	out := []string{}
	for _, tag := range strings.Split(header, ",") {
		if tag = strings.TrimSpace(tag); "" != tag {
			out = append(out, tag)
		}
	}
	return out
}

// The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), or 0.
func precondition(stored *storedSlot, headers any, read bool) int {
	if ifMatch := strings.TrimSpace(core.HeaderValue(headers, "if-match")); "" != ifMatch {
		matched := false
		if nil != stored {
			for _, tag := range etagList(ifMatch) {
				matched = matched || "*" == tag || tag == stored.etag
			}
		}
		if !matched {
			return 412
		}
	}
	if ifNone := strings.TrimSpace(core.HeaderValue(headers, "if-none-match")); "" != ifNone && nil != stored {
		for _, tag := range etagList(ifNone) {
			if "*" == tag || strings.TrimPrefix(tag, "W/") == strings.TrimPrefix(stored.etag, "W/") {
				if read {
					return 304
				}
				return 412
			}
		}
	}
	return 0
}

var rangeRe = regexp.MustCompile(`(?i)^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$`)

// One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`: its bounds, whether it
// cannot be satisfied, and whether there is one at all. Anything else is
// ignored, as a server may: the whole answers.
func rangeOf(header string, size int) (start int, end int, none bool, ok bool) {
	m := rangeRe.FindStringSubmatch(header)
	if nil == m || ("" == m[1] && "" == m[2]) {
		return 0, 0, false, false
	}
	if "" == m[1] {
		last, _ := strconv.Atoi(m[2])
		if 0 == last || 0 == size {
			return 0, 0, true, true
		}
		start = size - last
		if start < 0 {
			start = 0
		}
		return start, size - 1, false, true
	}
	start, _ = strconv.Atoi(m[1])
	end = size - 1
	if "" != m[2] {
		end, _ = strconv.Atoi(m[2])
	}
	if size <= start {
		return 0, 0, true, true
	}
	if end < start {
		return 0, 0, false, false
	}
	if end > size-1 {
		end = size - 1
	}
	return start, end, false, true
}

// An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
// match what arrived.
func digestHolds(header string, data []byte) bool {
	for _, alg := range []string{"sha-256", "sha-512"} {
		m := regexp.MustCompile(`(?i)(?:^|,)\s*` + alg + `\s*=\s*:([^:]*):`).FindStringSubmatch(header)
		if nil == m {
			continue
		}
		var sum []byte
		if "sha-256" == alg {
			s := sha256.Sum256(data)
			sum = s[:]
		} else {
			s := sha512.Sum512(data)
			sum = s[:]
		}
		return m[1] == base64.StdEncoding.EncodeToString(sum)
	}
	return true
}

// An answer of bytes: a stream, as a transport that streams gives one.
func bytesAnswer(status int, statusText string, headers map[string]any, data []byte) map[string]any {
	out := map[string]any{"status": status, "statusText": statusText, "headers": headers}
	if nil != data {
		out["stream"] = bytes.NewReader(append([]byte(nil), data...))
	}
	return out
}

// The record a slot point names by its path parameters. A point with none
// names the entity's one record: the first by key, where more are held.
func (f *TestFeature) slotRecord(ctx *core.Context, op *core.Operation, entmap map[string]any) any {
	parts, _ := ctx.Point["parts"].([]any)
	args := map[string]any{}
	for _, part := range parts {
		if m := pathParamPart.FindStringSubmatch(fmt.Sprint(part)); nil != m {
			args[m[1]] = utility.ParamValue(ctx, ctx.Point, m[1])
		}
	}
	var ent any
	if 0 == len(args) {
		if keys := vs.KeysOf(entmap); 0 < len(keys) {
			ent = entmap[keys[0]]
		}
	} else {
		ent = vs.GetElem(f.matching(ctx, op, entmap, args), 0)
	}
	if nil != ent {
		vs.DelProp(ent, "$KEY")
	}
	return ent
}

func (f *TestFeature) slotAnswer(ctx *core.Context, op *core.Operation, entmap map[string]any,
	fetchdef map[string]any, way string,
	respond func(int, any, map[string]any) map[string]any, body *mockBody) map[string]any {
	ent := f.slotRecord(ctx, op, entmap)
	if nil == ent {
		return respond(404, nil, map[string]any{"statusText": "Not found"})
	}
	slot, _ := vs.GetPath(ctx.Point, []any{"select", "$action"}).(string)
	key := slotKey(op.Entity, vs.GetProp(ent, "id"), slot)
	headers := fetchdef["headers"]

	f.slotsMu.Lock()
	stored := f.bytes[key]
	if nil != stored {
		tagged(stored)
	}
	f.slotsMu.Unlock()

	if "write" == way {
		if nil == body {
			return nil
		}
		data := body.data
		if nil != body.err {
			return respond(400, nil, map[string]any{"statusText": "Bad Request"})
		}
		if 0 != precondition(stored, headers, false) {
			return respond(412, nil, map[string]any{"statusText": "Precondition Failed"})
		}
		if !digestHolds(core.HeaderValue(headers, "repr-digest"), data) {
			return respond(400, nil, map[string]any{"statusText": "Digest Mismatch"})
		}
		stored = f.keep(key, formPart{
			data: data, mtype: strings.TrimSpace(core.HeaderValue(headers, "content-type")),
		})
		explainSlot(ctx, stored)
		return respond(200, vs.Clone(ent), map[string]any{"headers": map[string]any{"etag": stored.etag}})
	}

	if nil == stored {
		return respond(404, nil, map[string]any{"statusText": "Not found"})
	}
	return readAnswer(ctx, stored, headers, vs.GetPath(ctx.Point, []any{"response", "media"}))
}

// A stored slot, whole or a range of it, as the request's conditions ask.
func readAnswer(ctx *core.Context, stored *storedSlot, headers any, media any) map[string]any {
	explainSlot(ctx, stored)

	size := len(stored.data)
	switch precondition(stored, headers, true) {
	case 412:
		return bytesAnswer(412, "Precondition Failed", map[string]any{}, nil)
	case 304:
		return bytesAnswer(304, "Not Modified", map[string]any{"etag": stored.etag}, nil)
	}

	mtype := stored.mtype
	if declared, ok := media.(string); ok && stored.untyped {
		mtype = declared
	}
	tags := map[string]any{"etag": stored.etag, "accept-ranges": "bytes", "repr-digest": stored.digest,
		"content-type": mtype}
	ifRange := strings.TrimSpace(core.HeaderValue(headers, "if-range"))
	if "" == ifRange || ifRange == stored.etag {
		start, end, none, ranged := rangeOf(core.HeaderValue(headers, "range"), size)
		if none {
			return bytesAnswer(416, "Range Not Satisfiable",
				map[string]any{"content-range": "bytes */" + strconv.Itoa(size)}, nil)
		}
		if ranged {
			tags["content-length"] = strconv.Itoa(end - start + 1)
			tags["content-range"] = fmt.Sprintf("bytes %d-%d/%d", start, end, size)
			return bytesAnswer(206, "Partial Content", tags, stored.data[start:end+1])
		}
	}
	tags["content-length"] = strconv.Itoa(size)
	return bytesAnswer(200, "OK", tags, stored.data)
}

var boundaryRe = regexp.MustCompile(`(?i)boundary=(?:"([^"]+)"|([^;\s]+))`)
var partNameRe = regexp.MustCompile(`(?im)^content-disposition:[^\r\n]*;\s*name="([^"]*)"`)
var partTypeRe = regexp.MustCompile(`(?im)^content-type:\s*([^\r\n]*)$`)

// A part of a multipart body, with the type it declares.
type formPart struct {
	name  string
	mtype string
	data  []byte
}

func multipartParts(body []byte, mtype string) (parts []formPart, ok bool) {
	m := boundaryRe.FindStringSubmatch(mtype)
	if nil == m {
		return nil, false
	}
	for _, chunk := range bytes.Split(body, []byte("--"+m[1]+m[2]))[1:] {
		if bytes.HasPrefix(chunk, []byte("--")) {
			break
		}
		at := bytes.Index(chunk, []byte("\r\n\r\n"))
		if at < 0 || len(chunk) < 4 {
			continue
		}
		head := string(chunk[2:at])
		name := partNameRe.FindStringSubmatch(head)
		if nil == name {
			continue
		}
		part := formPart{name: name[1], data: bytes.TrimSuffix(chunk[at+4:], []byte("\r\n"))}
		if tm := partTypeRe.FindStringSubmatch(head); nil != tm {
			part.mtype = strings.TrimSpace(tm[1])
		}
		parts = append(parts, part)
	}
	return parts, true
}

func storedFile(file formPart) *storedSlot {
	if "" == file.mtype {
		file.mtype = "application/octet-stream"
	}
	return tagged(&storedSlot{data: file.data, mtype: file.mtype})
}

// Keeps a file under its key, as the type it was sent with.
func (f *TestFeature) keep(key string, file formPart) *storedSlot {
	stored := storedFile(file)
	f.slotsMu.Lock()
	defer f.slotsMu.Unlock()
	f.bytes[key] = stored
	return stored
}

// A multipart write fills a slot per binary field, named for the field.
func (f *TestFeature) partsAnswer(ctx *core.Context, entity string, id any, fetchdef map[string]any,
	answer func() map[string]any, body *mockBody) map[string]any {
	parts, ok := multipartParts(body.data, core.HeaderValue(fetchdef["headers"], "content-type"))
	if nil != body.err || !ok {
		return map[string]any{"status": 400, "statusText": "Bad Request", "headers": map[string]any{}}
	}
	binary := binaryFields(ctx.Point)
	for _, part := range parts {
		if containsString(binary, part.name) {
			f.keep(slotKey(entity, id, part.name), part)
		}
	}
	return answer()
}

// An upload session's bytes as they come in, until the slot has the file.
type heldUpload struct {
	data     []byte
	held     int64
	complete bool
	ended    bool
}

var partOfForm = regexp.MustCompile(`(?i)^multipart/form-data`)
var secondsField = regexp.MustCompile(`(?i)(?:in|seconds|ttl)$`)
var numberField = regexp.MustCompile(`NUMBER|INTEGER`)

func textAnswer(status int, statusText string, text string) map[string]any {
	return bytesAnswer(status, statusText, map[string]any{"content-type": "text/plain"}, []byte(text))
}

func jsonAnswer(status int, stated map[string]string, value any) map[string]any {
	headers, data := map[string]any{}, []byte(nil)
	if nil != value {
		headers["content-type"] = "application/json"
		data, _ = json.Marshal(value)
	}
	for name, text := range stated {
		headers[name] = text
	}
	return bytesAnswer(status, "", headers, data)
}

func isoTime(at int64) string {
	return time.UnixMilli(at).UTC().Format("2006-01-02T15:04:05.000Z")
}

// When a link ends, as an answer states it there: how many seconds are left
// where the name says so, else a time, as a number where the field holds one.
func endStated(path string, kind any, at int64) any {
	if secondsField.MatchString(path) {
		return int((at - time.Now().UnixMilli() + 999) / 1000)
	}
	if numberField.MatchString(fmt.Sprint(kind)) {
		return int(at / 1000)
	}
	return isoTime(at)
}

func fieldType(config map[string]any, entity string, name string) any {
	fields, _ := vs.GetPath(config, []any{"entity", entity, "fields"}).([]any)
	for _, field := range fields {
		if name == vs.GetProp(field, "name") {
			return vs.GetProp(field, "type")
		}
	}
	return nil
}

// Puts a link into the record, or its headers, for each slot the point names,
// and with one to write by what its form and its completion take. An action's
// is always new. Any other record keeps the one it states, and has none for
// a slot that holds nothing to read.
func (f *TestFeature) linked(ctx *core.Context, answer any) map[string]any {
	headers := map[string]any{}
	records, listed := answer.([]any)
	if !listed {
		records = []any{answer}
	}
	links, _ := ctx.Point["links"].([]any)
	for _, record := range records {
		put := func(path string, value any) {
			if name, isHeader := strings.CutPrefix(path, "header:"); isHeader {
				headers[strings.ToLower(name)] = fmt.Sprint(value)
			} else {
				vs.SetPath(record, path, value)
			}
		}
		for _, one := range links {
			fact, _ := one.(map[string]any)
			slot, _ := fact["slot"].(string)
			key := slotKey(ctx.Op.Entity, vs.GetProp(record, "id"), slot)
			if f.leavesOut(ctx, record, fact, key) {
				continue
			}
			at := time.Now().Add(linkLasts).UnixMilli()
			use, upload := fmt.Sprint(fact["dir"]), ""
			if nil != fact["session"] {
				use, upload = fmt.Sprint(fact["session"]), mintId()
			}
			put(fmt.Sprint(fact["url"]), f.minted(key, use, at, upload))
			if expires, ok := fact["expires"].(string); ok {
				put(expires, endStated(expires, fieldType(ctx.Config, ctx.Op.Entity, expires), at))
			}
			if fields, ok := fact["fields"].(string); ok {
				put(fields, map[string]any{"key": mintId()})
			}
			completes, _ := vs.GetPath(fact, []any{"complete", "fields"}).(map[string]any)
			for _, path := range completes {
				if path := fmt.Sprint(path); nil == vs.GetPath(record, path) {
					put(path, mintId())
				}
			}
		}
	}
	return headers
}

func (f *TestFeature) leavesOut(ctx *core.Context, record any, fact map[string]any, key string) bool {
	if dialect := fact["session"]; nil != dialect {
		seam := ctx.Client.BinarySeam()
		if "write" != fact["dir"] || nil == seam || nil == seam.Spoken(dialect) {
			return true
		}
	}
	if nil != actionOf(ctx.Point) {
		return false
	}
	f.slotsMu.Lock()
	defer f.slotsMu.Unlock()
	return nil != vs.GetPath(record, fact["url"]) || ("read" == fact["dir"] && nil == f.bytes[key])
}

// The link to a slot, for a direction or a kind of upload session, until a
// time: signed, as storage signs one. Each session has a name of its own.
func (f *TestFeature) minted(key string, use string, at int64, upload string) string {
	path := ""
	for _, part := range strings.Split(key, "\x00") {
		path += "/" + url.PathEscape(part)
	}
	ends := strconv.FormatInt(at, 10)
	sum := sha256.Sum256([]byte(strings.Join([]string{f.secret, use, path, ends, upload}, " ")))
	if "" != upload {
		upload = "upload=" + upload + "&"
	}
	return linkOrigin + path + "?" + upload + "expires=" + ends + "&signature=" + hex.EncodeToString(sum[:16])
}

// What a link of the mock's names, and when it ends.
func linkNamed(fullurl string) (key string, ends int64, upload string) {
	at, err := url.Parse(fullurl)
	if nil != err {
		return "", 0, ""
	}
	parts := strings.Split(strings.TrimPrefix(at.EscapedPath(), "/"), "/")
	for i, part := range parts {
		parts[i], _ = url.PathUnescape(part)
	}
	ends, _ = strconv.ParseInt(at.Query().Get("expires"), 10, 64)
	return strings.Join(parts, "\x00"), ends, at.Query().Get("upload")
}

// What storage beside the API answers at a link: a minted one for the slot
// it was signed for, one that an answer held for the slot of its call, and
// one that the caller gave for what was put there.
func (f *TestFeature) linkAnswer(ctx *core.Context, fullurl string, fetchdef map[string]any,
	leg *core.Transfer) (any, error) {
	var fact map[string]any
	if nil != leg {
		fact = leg.Link
	}
	if nil != fact["session"] {
		return f.sessionAnswer(ctx, fullurl, fetchdef, leg)
	}
	use, key := "write", fullurl
	if method := fetchdef["method"]; nil == method || "GET" == method {
		use = "read"
	}
	if held, ok := ctx.Entity.(interface{ HeldData() any }); ok {
		slot, _ := fact["slot"].(string)
		record := held.HeldData()
		if nil != ctx.Result && nil != ctx.Result.Resdata {
			record = ctx.Result.Resdata
		}
		key = slotKey(ctx.Op.Entity, vs.GetProp(record, "id"), slot)
	}
	if strings.HasPrefix(fullurl, linkOrigin) {
		named, ends, _ := linkNamed(fullurl)
		key = named
		if fullurl != f.minted(key, use, ends, "") {
			return textAnswer(403, "Forbidden", "The signature does not match."), nil
		}
		if ends <= time.Now().UnixMilli() {
			return textAnswer(403, "Forbidden", "The link has expired."), nil
		}
	}
	if "write" == use {
		part, _ := vs.GetPath(fact, []any{"send", "file"}).(string)
		return f.linkTakes(ctx, key, part, fetchdef)
	}
	f.slotsMu.Lock()
	stored := f.bytes[key]
	f.slotsMu.Unlock()
	if nil == stored {
		return textAnswer(404, "Not found", "The link names no file."), nil
	}
	return readAnswer(ctx, tagged(stored), fetchdef["headers"], fact["media"]), nil
}

// What the far end of an upload session answers, at a URL that the mock handed
// out for one: the plugin of its dialect reads the request and words the answer.
// The slot gets its file once the whole size is here.
func (f *TestFeature) sessionAnswer(ctx *core.Context, fullurl string, fetchdef map[string]any,
	leg *core.Transfer) (any, error) {
	key, ends, named := linkNamed(fullurl)
	var spoken *session.Link
	if seam := ctx.Client.BinarySeam(); nil != seam {
		spoken = seam.Spoken(leg.Link["session"])
	}
	if nil == spoken || "" == named || ends <= time.Now().UnixMilli() ||
		fullurl != f.minted(key, fmt.Sprint(leg.Link["session"]), ends, named) {
		return textAnswer(404, "Not found", "The URL names no upload session."), nil
	}

	headers := map[string]string{}
	for name, value := range core.NameMap(fetchdef["headers"]) {
		headers[strings.ToLower(name)] = core.WireText(value)
	}
	phase, offset := spoken.Far.Asked(fmt.Sprint(fetchdef["method"]), headers)
	data := []byte{}
	if "append" == phase {
		var err error
		if data, err = requestBytes(fetchdef["body"]); nil != err {
			return nil, err
		}
	}

	upload, refusal := f.uploaded(fullurl, key, phase, offset, data, leg, !spoken.Signals)
	if nil != refusal {
		return refusal, nil
	}
	names := strings.SplitN(key, "\x00", 3)
	f.mu.Lock()
	record := vs.Clone(vs.GetPath(f.records, []any{names[0], names[1]}))
	f.mu.Unlock()
	return jsonAnswer(spoken.Far.Answer(session.Held{
		Phase: phase, Offset: upload.held, Size: session.Count{N: leg.Total, Said: leg.HasTotal},
		Complete: upload.complete, Expires: isoTime(ends), Record: record,
	})), nil
}

// The session as a request leaves it, or what refuses the request.
func (f *TestFeature) uploaded(fullurl string, key string, phase string, offset session.Count,
	data []byte, leg *core.Transfer, whole bool) (heldUpload, map[string]any) {
	f.slotsMu.Lock()
	defer f.slotsMu.Unlock()
	upload := f.uploads[fullurl]
	if nil == upload {
		upload = &heldUpload{}
		f.uploads[fullurl] = upload
	}
	if upload.ended {
		return *upload, textAnswer(404, "Not found", "The URL names no upload session.")
	}
	upload.ended = "abandon" == phase
	if "append" == phase && !upload.complete {
		if !offset.Said || offset.N != upload.held {
			return *upload, textAnswer(409, "Conflict", fmt.Sprintf("The session holds %d bytes.", upload.held))
		}
		upload.data = append(upload.data, data...)
		upload.held += int64(len(data))
	}
	if !upload.complete && leg.HasTotal && leg.Total == upload.held && ("append" == phase || whole) {
		upload.complete = true
		f.bytes[key] = tagged(&storedSlot{
			data: upload.data, mtype: "application/octet-stream", untyped: true,
		})
		upload.data = nil
	}
	return *upload, nil
}

// The file that a write carries: its body, or that part of a form. Nil where the
// form has none.
func fileSent(fetchdef map[string]any, field string) (*storedSlot, error) {
	sent := strings.TrimSpace(core.HeaderValue(fetchdef["headers"], "content-type"))
	body, err := requestBytes(fetchdef["body"])
	if nil != err {
		return nil, err
	}
	files := []formPart{{name: field, data: body, mtype: sent}}
	if partOfForm.MatchString(sent) {
		files, _ = multipartParts(body, sent)
		if "" == field {
			field = "file"
		}
	}
	for _, file := range files {
		if field == file.name {
			return storedFile(file), nil
		}
	}
	return nil, nil
}

// Keeps the file that a write at a link carries, or the part of one.
func (f *TestFeature) linkTakes(ctx *core.Context, key string, field string,
	fetchdef map[string]any) (any, error) {
	stored, err := fileSent(fetchdef, field)
	if nil != err {
		return nil, err
	}
	if nil == stored {
		return textAnswer(400, "Bad Request", "The form holds no file."), nil
	}
	headers := map[string]any{"etag": stored.etag}
	if far := partsFar(ctx); nil != far {
		if told, part := far.Takes(f, ctx, stored.data, stored.etag); part {
			maps.Copy(headers, told)
			return bytesAnswer(200, "OK", headers, nil), nil
		}
	}
	f.slotsMu.Lock()
	f.bytes[key] = stored
	f.slotsMu.Unlock()
	return bytesAnswer(200, "OK", headers, nil), nil
}

// The far end of uploads in parts, where this SDK has their plugin.
func partsFar(ctx *core.Context) core.PartsFar {
	if nil == ctx.Client {
		return nil
	}
	if seam := ctx.Client.BinarySeam(); nil != seam {
		return seam.PartsFar()
	}
	return nil
}

func (f *TestFeature) Linked(ctx *core.Context, record any) map[string]any {
	return f.linked(ctx, record)
}

func (f *TestFeature) FileSent(fetchdef map[string]any, field string) ([]byte, string, error) {
	stored, err := fileSent(fetchdef, field)
	if nil != err {
		return nil, "", err
	}
	if nil == stored {
		return nil, "", errors.New("the form holds no file")
	}
	return stored.data, stored.etag, nil
}

func (f *TestFeature) RecordBy(entity string, field string, value any) map[string]any {
	return f.recordOf(entity, func(record map[string]any) bool {
		return nil != record[field] && core.WireText(value) == core.WireText(record[field])
	})
}

func (f *TestFeature) RecordOr(entity string, id any) map[string]any {
	named := f.RecordBy(entity, "id", id)
	if nil == named {
		named = f.recordOf(entity, func(map[string]any) bool { return true })
	}
	return named
}

// A copy of the first record by key that fits.
func (f *TestFeature) recordOf(entity string, fits func(record map[string]any) bool) map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	all := core.ToMapAny(f.records[entity])
	for _, key := range vs.KeysOf(all) {
		if record := core.ToMapAny(all[key]); nil != record && fits(record) {
			return core.ToMapAny(vs.Clone(record))
		}
	}
	return nil
}

func (f *TestFeature) Fill(entity string, id any, slot string, data []byte) {
	f.slotsMu.Lock()
	defer f.slotsMu.Unlock()
	f.bytes[slotKey(entity, id, slot)] = tagged(&storedSlot{
		data: data, mtype: "application/octet-stream", untyped: true,
	})
}

func explainSlot(ctx *core.Context, stored *storedSlot) {
	if nil != ctx.Ctrl && nil != ctx.Ctrl.Explain {
		test := map[string]any{}
		if held, ok := ctx.Ctrl.Explain["test"].(map[string]any); ok {
			for name, value := range held {
				test[name] = value
			}
		}
		test["slot"] = describeSlot(stored)
		ctx.Ctrl.Explain["test"] = test
	}
}

func containsString(list []string, s string) bool {
	for _, item := range list {
		if item == s {
			return true
		}
	}
	return false
}

func heldValue(src map[string]any, key string) bool {
	v := vs.GetProp(src, key)
	return v != nil && v != "__UNDEFINED__"
}

// The value under a dotted record path, as a nested map.
func nestPath(path string, value any) map[string]any {
	keys := strings.Split(path, ".")
	out := map[string]any{keys[len(keys)-1]: value}
	for i := len(keys) - 2; 0 <= i; i-- {
		out = map[string]any{keys[i]: out}
	}
	return out
}
