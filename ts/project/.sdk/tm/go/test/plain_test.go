package sdktest

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"math"
	"math/big"
	"net/http"
	"net/url"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
)

type pnLevel int

func (l pnLevel) MarshalText() ([]byte, error) { return []byte([]string{"low", "high"}[l]), nil }

type pnName string

type pnHome struct {
	Street string      `json:"street"`
	Since  []time.Time `json:"since"`
	hidden int
}

type pnLoop struct {
	Next *pnLoop
}

var pnDay = time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)

// The digits a float64 changes.
const pnLarge = int64(9007199254740993)

func TestPlainValues(t *testing.T) {
	name, link := pnName("n"), url.URL{Scheme: "https", Host: "h", Path: "/a"}
	day := any("2026-01-02T03:04:05Z")
	for _, c := range [][2]any{
		{pnDay, day}, {&pnDay, day}, {pnDay.In(time.FixedZone("", 9*3600)), "2026-01-02T12:04:05+09:00"},
		{pnLevel(1), "high"}, {name, "n"}, {&name, "n"}, {time.Duration(5), int64(5)}, {(*pnName)(nil), nil},
		{map[string]string(nil), nil}, {&link, "https://h/a"}, {link, "https://h/a"},
		{[]time.Time{pnDay}, []any{day}}, {[2]int{1, 2}, []any{1, 2}}, {[]pnName{"a"}, []any{"a"}},
		{map[string]string{"a": "b"}, map[string]any{"a": "b"}},
		{map[pnLevel]*pnName{1: &name}, map[string]any{"high": "n"}},
		{map[any]any{1: pnDay, true: nil}, map[string]any{"1": day, "true": nil}},
		{url.Values{"q": {"1", "2"}}, map[string]any{"q": []string{"1", "2"}}},
		{pnHome{"s", []time.Time{pnDay}, 1}, map[string]any{"street": "s", "since": []any{day}}},
		{[]pnHome{{Street: "s"}}, []any{map[string]any{"street": "s", "since": nil}}},
		{[]big.Int{*big.NewInt(pnLarge)}, []any{pnLarge}}, {big.NewInt(7), 7.0},
		{new(big.Int).SetUint64(math.MaxUint64), uint64(math.MaxUint64)},
		{json.RawMessage(`{"n":1.10,"m":9007199254740993,"o":2}`),
			map[string]any{"n": json.Number("1.10"), "m": pnLarge, "o": 2.0}},
	} {
		if got := core.Plain(c[0]); !reflect.DeepEqual(c[1], got) {
			t.Errorf("%T: got %#v, want %#v", c[0], got, c[1])
		}
		within, want := map[string]any{"deep": []any{c[0], nil}}, map[string]any{"deep": []any{c[1], nil}}
		if got := core.Plain(within); !reflect.DeepEqual(any(want), got) {
			t.Errorf("%T in a list in a map: got %#v, want %#v", c[0], got, want)
		}
	}
}

func TestPlainKeepsWhatNeedsNoChange(t *testing.T) {
	content, vector, stream := []byte{1}, []float32{0.5}, strings.NewReader("x")
	record := map[string]any{"a": 1, "b": []any{map[string]any{"c": 2.5}}, "d": json.Number("1.10"),
		"bytes": content, "stream": stream, "vector": vector, "none": nil}
	if got := core.Plain(record); reflect.ValueOf(got).Pointer() != reflect.ValueOf(record).Pointer() {
		t.Errorf("a map that needs no change was copied: %v", got)
	}
	changed := core.Plain(map[string]any{"bytes": content, "stream": stream, "at": pnDay}).(map[string]any)
	if !reflect.DeepEqual(changed["bytes"], content) || changed["stream"] != any(stream) {
		t.Errorf("content was changed: %v", changed)
	}
	given := map[string]any{"at": pnDay}
	if core.Plain(given); given["at"] != any(pnDay) {
		t.Errorf("the caller's map was changed: %v", given)
	}
}

func TestPlainNamesAnEntitysDataAlone(t *testing.T) {
	client, _ := plClient(t, nil)
	ent := plAnEntity(t, client)
	ent.Data(map[string]any{"id": "e1", "n": pnLarge})
	got := core.Plain(map[string]any{"owner": ent})
	if want := any(map[string]any{"owner": map[string]any{"id": "e1", "n": pnLarge}}); !reflect.DeepEqual(want, got) {
		t.Errorf("got %v, want %v", got, want)
	}
}

func TestPlainOperationArguments(t *testing.T) {
	client, utility := plClient(t, nil)
	ctx := utility.MakeContext(map[string]any{"opname": "update", "reqdata": map[string]any{"due": pnDay},
		"reqmatch": map[string]any{"id": pnLevel(1)}}, client.GetRootCtx())
	want := []any{map[string]any{"due": "2026-01-02T03:04:05Z"}, map[string]any{"id": "high"}}
	if got := []any{ctx.Reqdata, ctx.Reqmatch}; !reflect.DeepEqual(want, got) {
		t.Errorf("got %v, want %v", got, want)
	}
}

// The body a request goes out with, or the error's code and message.
func pnBody(t *testing.T, body any, point map[string]any) any {
	t.Helper()
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	if nil != point {
		ctx.Point = point
	}
	ctx.Spec = sdk.NewSpec(map[string]any{"base": "http://h", "path": "a", "method": "POST",
		"headers": map[string]any{"content-type": "application/json"}})
	ctx.Spec.Body = body
	fetchdef, err := utility.MakeFetchDef(ctx)
	if err != nil {
		return fhErrCode(err) + " " + err.Error()
	}
	return fetchdef["body"]
}

func TestPlainBody(t *testing.T) {
	for _, c := range [][2]any{
		{map[string]any{"at": pnDay, "nums": []float32{1, 0.1}}, `{"at":"2026-01-02T03:04:05Z","nums":[1,0.1]}`},
		{map[string]string{"a": "b"}, `{"a":"b"}`}, {pnHome{Street: "s"}, `{"since":null,"street":"s"}`},
		{map[string]any{"file": []byte("ab")}, `{"file":"YWI="}`}, {json.RawMessage(`{"b": 1, "a": 2}`), `{"b":1,"a":2}`},
		{5, "5"}, {false, "false"}, {pnLarge, "9007199254740993"}, {"a=1", "a=1"}, {pnName("a=1"), "a=1"},
	} {
		if got := pnBody(t, c[0], nil); !reflect.DeepEqual(c[1], got) {
			t.Errorf("%#v: got %v, want %v", c[0], got, c[1])
		}
	}
}

func TestPlainBodyWithoutAJSONForm(t *testing.T) {
	loop := map[string]any{"n": 1}
	loop["self"] = loop
	ring := &pnLoop{}
	ring.Next = ring
	for _, c := range []struct {
		body any
		said string
	}{
		{map[string]any{"items": []any{map[string]any{"v": func() {}}}}, `the value of "items.0.v" has no JSON form (func())`},
		{map[string]chan int{"c": make(chan int)}, `the value of "c" has no JSON form (chan int)`},
		{map[string]any{"file": strings.NewReader("x")}, `the value of "file" has no JSON form (*strings.Reader)`},
		{map[string]any{"n": []float64{1, math.NaN()}}, `the value of "n.1" has no JSON form (NaN)`},
		{map[string]any{"n": json.Number("x")}, `the value of "n" has no JSON form (json.Number)`},
		{map[string]any{"ring": ring}, `the value of "ring" has no JSON form (*sdktest.pnLoop)`},
		{loop, `the value of "self" has no JSON form (a circular reference)`},
	} {
		if said := fmt.Sprint(pnBody(t, c.body, nil)); !strings.HasPrefix(said, "request_body_encode ") ||
			!strings.Contains(said, "request body: "+c.said) {
			t.Errorf("got %s, want %s", said, c.said)
		}
	}
}

// pnLinked gives maps that each hold all of them, in a list of their own.
func pnLinked() []any {
	linked := make([]any, 40)
	for i := range linked {
		linked[i] = map[string]any{}
	}
	for _, one := range linked {
		one.(map[string]any)["near"] = slices.Clone(linked)
	}
	return linked
}

func TestPlainRefusesABodyAHookSetsAtOnce(t *testing.T) {
	d, start := plDrive("`body.items`", true), time.Now()
	d.hook = func(ctx *sdk.Context, name string) {
		if "PreRequest" == name {
			ctx.Spec.Body = pnLinked()[0]
		}
	}
	for _, ent := range plEntities(d.client) {
		base, is := ent.(sdk.ProjectNameEntityBase)
		if !is {
			continue
		}
		d.ctx = nil
		if _, err := base.Create(map[string]any{}, nil); nil != d.ctx && "request_body_encode" != fhErrCode(err) {
			t.Errorf("got %v", err)
		}
	}
	if took := time.Since(start); 5*time.Second < took {
		t.Errorf("took %v", took)
	}
}

func TestPlainReadsWhatAHookSetsAsWhatACallPasses(t *testing.T) {
	at, text := "2026-01-02T03:04:05Z", "2026-01-02T03%3A04%3A05Z"
	for place, want := range map[string]string{
		"reqdata": `{"v":"` + at + `","w":[1,2]}`, "reqmatch": "?v=" + text + "&w=1&w=2",
		"query": "?v=" + text + "&w=1&w=2", "params": "/" + text + "/1,2", "headers": " " + at + " 1,2",
	} {
		t.Run(place, func(t *testing.T) {
			op, stage := "load", "PreSpec"
			if "reqdata" == place {
				op = "create"
			}
			if "query" == place || "params" == place {
				stage = "PreRequest"
			}
			day, _ := time.Parse(time.RFC3339, at)
			held, d := map[string]any{"v": day, "w": [2]int{1, 2}}, plDrive("`body.items`", true)
			d.hook = func(ctx *sdk.Context, name string) {
				if stage != name {
					return
				}
				switch val := maps.Clone(held); place {
				case "reqdata":
					ctx.Reqdata = val
				case "reqmatch":
					ctx.Reqmatch = val
				case "headers":
					ctx.Ctrl.Headers = val
				case "query":
					ctx.Spec.Query = val
				default:
					ctx.Spec.Params = val
					ctx.Spec.Path += "/{v}/{w}"
				}
			}
			d.run(t, op, map[string]any{}, nil)
			headers := core.ToMapAny(d.asked["headers"])
			sent := fmt.Sprintf("%v %v %v %v", d.asked["url"], d.asked["body"], headers["v"], headers["w"])
			if !strings.Contains(sent, want) {
				t.Fatalf("got %s, want %s", sent, want)
			}

			held["v"] = pnLinked()[0]
			start := time.Now()
			for _, ent := range plEntities(d.client) {
				base, is := ent.(sdk.ProjectNameEntityBase)
				if !is {
					continue
				}
				d.ctx = nil
				run := map[string]func(map[string]any, map[string]any) (any, error){"load": base.Load, "create": base.Create}
				_, err := run[op](map[string]any{}, map[string]any{"explain": map[string]any{"on": true}})
				refused := strings.Contains(fmt.Sprint(err), `"v.near.0" has no JSON form (a circular reference)`)
				if nil != d.ctx && ("create" == op) != refused {
					t.Errorf("%s gave %v", op, err)
				}
			}
			if took := time.Since(start); 5*time.Second < took {
				t.Errorf("took %v", took)
			}
		})
	}
}

func TestPlainReadsEachValueOnce(t *testing.T) {
	linked, start := pnLinked(), time.Now()
	if said := fmt.Sprint(pnBody(t, linked[0], nil)); !strings.Contains(said, "has no JSON form (a circular reference)") {
		t.Errorf("got %s", said)
	}
	if _, found := core.SourceAt(linked[0]); found {
		t.Error("a source was found where there is none")
	}
	if took := time.Since(start); 5*time.Second < took {
		t.Errorf("took %v", took)
	}
}

func TestPlainWholeBodyIsTheTransports(t *testing.T) {
	body := func() string { return "a=1" }
	if got, ok := pnBody(t, body, nil).(func() string); !ok || "a=1" != got() {
		t.Error("a supplied transport does not get the body as it was given")
	}
	declared := fmt.Sprint(pnBody(t, body, map[string]any{"body": map[string]any{"kind": "json"}}))
	if !strings.HasPrefix(declared, "request_body_encode ") {
		t.Errorf("got %s", declared)
	}
	off := map[string]any{"active": false}
	res, err := newClient(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": off,
		"feature": map[string]any{"retry": off}})).Direct(map[string]any{"path": "a", "method": "POST", "body": body})
	if err != nil {
		t.Fatal(err)
	}
	if failed, _ := res["err"].(error); "request_body_encode" != fhErrCode(failed) {
		t.Errorf("got %v", res["err"])
	}
}

// What a direct call sends, its method, URL and one header, or the error's code.
func pnAsked(t *testing.T, args map[string]any, sdkopts map[string]any) any {
	t.Helper()
	off := map[string]any{"active": false}
	var sent any
	opts := map[string]any{"base": "http://h", "auth": off,
		"feature": map[string]any{"retry": off, "cache": off},
		"system": map[string]any{"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
			headers, _ := fetchdef["headers"].(map[string]any)
			var header any
			for name, val := range headers {
				if strings.EqualFold("x-a", name) {
					header = val
				}
			}
			sent = []any{fetchdef["method"], url, header}
			return map[string]any{"status": 200, "statusText": "OK", "headers": map[string]any{},
				"json": func() any { return map[string]any{} }}, nil
		}}}
	for name, val := range sdkopts {
		opts[name] = val
	}
	res, err := newClient(atPath(opts)).Direct(args)
	if err != nil {
		t.Fatal(err)
	}
	if failed, ok := res["err"].(error); ok {
		return fhErrCode(failed)
	}
	return sent
}

func TestPlainDirectArguments(t *testing.T) {
	wanted := pnAsked(t, map[string]any{"path": "x/{id}", "method": "POST", "headers": map[string]any{"x-a": "one"},
		"query": map[string]any{"q": []any{1, 2}}, "params": map[string]any{"id": 7}}, nil)
	if said := fmt.Sprint(wanted); !strings.HasSuffix(said, "x/7?q=1&q=2 one]") {
		t.Fatal(said)
	}
	for _, form := range [][3]any{
		{http.Header{"x-a": {"one"}}, url.Values{"q": {"1", "2"}}, map[string]int{"id": 7}},
		{map[string]string{"x-a": "one"}, "q=1&q=2", map[string]string{"id": "7"}},
		{map[pnName][]string{"x-a": {"one"}}, "?q=1&q=2", struct {
			Id int `json:"id"`
		}{7}},
	} {
		args := map[string]any{"path": pnName("x/{id}"), "method": pnName("POST"), "query": form[1], "params": form[2]}
		args["headers"] = form[0]
		if got := pnAsked(t, args, nil); !reflect.DeepEqual(wanted, got) {
			t.Errorf("%T: got %v, want %v", form[0], got, wanted)
		}
		delete(args, "headers")
		args["ctrl"] = map[string]any{"headers": form[0]}
		if got := pnAsked(t, args, nil); !reflect.DeepEqual(wanted, got) {
			t.Errorf("%T in the control: got %v, want %v", form[0], got, wanted)
		}
	}

	for _, args := range []map[string]any{{"path": "x", "headers": "X-A: 1"}, {"path": "x", "query": 5},
		{"path": "x", "params": []any{"id"}}} {
		if got := pnAsked(t, args, nil); "request_args_invalid" != got {
			t.Errorf("%v: got %v", args, got)
		}
	}

	none := pnAsked(t, map[string]any{}, nil)
	if got := pnAsked(t, map[string]any{"path": nil, "method": nil, "headers": nil, "query": nil, "params": nil,
		"body": nil}, nil); !reflect.DeepEqual(none, got) {
		t.Errorf("nil arguments: got %v, want %v", got, none)
	}

	for path, want := range map[string]string{"x": "?q=1", "x?z=0#end": "?z=0&q=1#end", "x?": "?q=1"} {
		got := fmt.Sprint(pnAsked(t, map[string]any{"path": path, "query": "q=1"}, nil))
		if !strings.Contains(got, "x"+want+" ") {
			t.Errorf("%s: got %s, want %s", path, got, want)
		}
	}
}

func TestPlainNullInAQuery(t *testing.T) {
	query := map[string]any{"m": map[string]any{"a": 1, "b": nil}, "q": []any{"a", nil, "b"}, "z": nil}
	got := fmt.Sprint(pnAsked(t, map[string]any{"path": "x", "query": query}, nil))
	if !strings.Contains(got, "x?a=1&b=&q=a&q=&q=b ") {
		t.Errorf("got %s, want an empty value for each null", got)
	}
}

func TestPlainListInAPathOrAHeader(t *testing.T) {
	for _, c := range [][2]any{{[]any{"a", "b c"}, "a,b%20c"}, {[2]int{1, 2}, "1,2"}, {"a,b", "a%2Cb"},
		{map[string]any{"r": 1, "g": true, "n": nil}, "g,true,r,1"}} {
		got := fmt.Sprint(pnAsked(t, map[string]any{"path": "x/{id}", "params": map[string]any{"id": c[0]}}, nil))
		if !strings.Contains(got, "x/"+c[1].(string)+" ") {
			t.Errorf("%v: got %s, want %v", c[0], got, c[1])
		}
	}
	if got := pnAsked(t, map[string]any{"path": "x/{id}", "params": map[string]any{"id": []any{}}}, nil); "url_param_missing" != got {
		t.Errorf("an empty list: got %v", got)
	}

	for _, c := range [][2]any{{5, "5"}, {2.5, "2.5"}, {false, "false"}, {[]any{"a", 1}, "a,1"},
		{map[string]int{"a": 1}, "a,1"}, {pnDay, "2026-01-02T03:04:05Z"}} {
		got := pnAsked(t, map[string]any{"path": "x", "headers": map[string]any{"x-a": c[0]}}, nil)
		if sent, ok := got.([]any); !ok || c[1] != sent[2] {
			t.Errorf("%v: got %v, want %v", c[0], got, c[1])
		}
	}

	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, map[string]any{"headers": map[string]any{"Cookie": []string{"a=1", "b=2"}}})
	ctx.Reqmatch = map[string]any{"tags": []string{"a", "b"}, "sid": "s"}
	ctx.Point = map[string]any{"args": map[string]any{
		"header": []any{map[string]any{"name": "tags", "orig": "X-Tags", "kind": "header"}}}}
	headers := utility.PrepareHeaders(ctx)
	if "a=1; b=2" != headers["Cookie"] || "a,b" != headers["x-tags"] {
		t.Errorf("got %v", headers)
	}
	ctx.Point = map[string]any{"args": map[string]any{
		"cookie": []any{map[string]any{"name": "sid", "orig": "sid", "kind": "cookie"}}}}
	if headers := utility.PrepareHeaders(ctx); "a=1; b=2; sid=s" != headers["cookie"] {
		t.Errorf("beside a cookie of the call's: got %v", headers)
	}
}

// A float64 holds 2^53 and the number after it as one.
func TestPlainNumberGoesOutAsJavaScriptWritesIt(t *testing.T) {
	client, utility := plClient(t, nil)
	for _, c := range []struct {
		val  any
		text string
	}{
		{12345678.9, "12345678.9"}, {0.0005, "0.0005"}, {0.00005, "0.00005"}, {0.000001, "0.000001"},
		{0.0000005, "5e-7"}, {-0.0000000015, "-1.5e-9"}, {1767225600.123456, "1767225600.123456"},
		{math.Nextafter(0.3, 1), "0.30000000000000004"}, {2.0, "2"}, {math.Copysign(0, -1), "0"},
		{1e20, "100000000000000000000"}, {123456789012345683968.0, "123456789012345680000"},
		{1e21, "1e+21"}, {1.5e300, "1.5e+300"}, {float32(0.1), "0.1"}, {float32(0.000001), "0.000001"},
		{pnLarge, "9007199254740993"}, {-pnLarge, "-9007199254740993"},
		{uint64(math.MaxUint64), "18446744073709551615"}, {json.Number("9007199254740993"), "9007199254740993"},
		{new(big.Int).Lsh(big.NewInt(1), 70), "1180591620717411303424"},
	} {
		sent := url.QueryEscape(c.text)
		got := fmt.Sprint(pnAsked(t, map[string]any{"path": "x/{id}", "params": map[string]any{"id": c.val},
			"query": map[string]any{"q": []any{c.val, 1}}, "headers": map[string]any{"x-a": c.val}}, nil))
		if !strings.HasSuffix(got, "x/"+sent+"?q="+sent+"&q=1 "+c.text+"]") {
			t.Errorf("got %s, want %s", got, c.text)
		}
		ctx := plCtx(client, utility, nil)
		ctx.Reqmatch = map[string]any{"sid": c.val}
		ctx.Point = map[string]any{"args": map[string]any{
			"cookie": []any{map[string]any{"name": "sid", "orig": "sid", "kind": "cookie"}}}}
		if cookie := utility.PrepareHeaders(ctx)["cookie"]; "sid="+sent != cookie {
			t.Errorf("a cookie: got %v, want %s", cookie, c.text)
		}
		if text := core.ItemText(c.val); c.text != text {
			t.Errorf("a form: got %s, want %s", text, c.text)
		}
	}
}

// pnTaken tells whether a request takes one of the names a call gives. A GraphQL request
// takes what the variables of its document do, one of which may be the whole call.
func pnTaken(config map[string]any, entity string, op string, names []string, doc string) bool {
	ops := core.ToMapAny(core.ToMapAny(core.ToMapAny(config["entity"])[entity])["op"])
	points, _ := core.ToMapAny(ops[op])["points"].([]any)
	for _, point := range points {
		graphql := core.ToMapAny(core.ToMapAny(point)["graphql"])
		if "" == doc || doc != graphql["doc"] {
			continue
		}
		vars, _ := graphql["vars"].([]any)
		return slices.ContainsFunc(vars, func(v any) bool {
			from, _ := core.ToMapAny(v)["from"].(string)
			return "" == from || slices.Contains(names, from)
		})
	}
	return true
}

func TestPlainTypedCallKeepsALargeId(t *testing.T) {
	off := map[string]any{"active": false}
	var sent string
	var asked struct{ Query string }
	client := newClient(atPath(map[string]any{"base": "http://h", "auth": off,
		"feature": map[string]any{"retry": off, "cache": off, "validate": off},
		"system": map[string]any{"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
			body := fetchdef["body"]
			if stream, ok := body.(io.Reader); ok {
				body, _ = io.ReadAll(stream)
			}
			sent = fmt.Sprintf("%s %v %s", url, fetchdef["headers"], body)
			asked.Query = ""
			_ = json.Unmarshal(fmt.Appendf(nil, "%s", body), &asked)
			return map[string]any{"status": 200, "statusText": "OK", "headers": map[string]any{},
				"json": func() any { return map[string]any{} }}, nil
		}}}))
	ran := 0
	for _, ent := range plEntities(client) {
		for _, op := range []string{"Load", "Create", "Update", "Patch", "Remove"} {
			// A new entity, as an id that one has loaded comes before a write's own.
			call := reflect.ValueOf(ent.Make()).MethodByName(op + "Typed")
			if !call.IsValid() {
				continue
			}
			arg := reflect.New(call.Type().In(0)).Elem()
			numbers := []string{}
			for i := 0; i < arg.NumField(); i++ {
				field := arg.Field(i)
				if reflect.Pointer == field.Kind() {
					field.Set(reflect.New(field.Type().Elem()))
					field = field.Elem()
				}
				switch field.Kind() {
				case reflect.Int:
					field.SetInt(pnLarge)
					name, _, _ := strings.Cut(arg.Type().Field(i).Tag.Get("json"), ",")
					numbers = append(numbers, name)
				case reflect.String:
					field.SetString("s1")
				}
			}
			sent = ""
			call.Call([]reflect.Value{arg, reflect.ValueOf(map[string]any{})})
			if 0 == len(numbers) || "" == sent ||
				!pnTaken(client.GetRootCtx().Config, ent.GetName(), strings.ToLower(op), numbers, asked.Query) {
				continue
			}
			ran++
			if !strings.Contains(sent, "9007199254740993") || strings.Contains(sent, "9007199254740992") {
				t.Errorf("%s of %s sent %s", op, ent.GetName(), sent)
			}
		}
	}
	if 0 == ran {
		t.Skip("this SDK has no typed call that sends a whole number")
	}
}

func TestPlainOptions(t *testing.T) {
	if !core.OPTION["headers"].Active || !core.OPTION["params"].Active {
		t.Skip("this SDK settles one of the options itself")
	}
	args := map[string]any{"path": "x/{id}"}
	wanted := pnAsked(t, args, map[string]any{"headers": map[string]any{"x-a": "one"}, "params": map[string]any{"id": 7}})
	if said := fmt.Sprint(wanted); !strings.HasSuffix(said, "x/7 one]") {
		t.Fatal(said)
	}
	for _, opts := range []map[string]any{
		{"headers": http.Header{"x-a": {"one"}}, "params": map[string]int{"id": 7}},
		{"headers": map[string]string{"x-a": "one"}, "params": map[pnName]string{"id": "7"}},
		{"headers": map[string]any{"x-a": pnName("one")}, "params": url.Values{"id": {"7"}}},
	} {
		if got := pnAsked(t, args, opts); !reflect.DeepEqual(wanted, got) {
			t.Errorf("%T: got %v, want %v", opts["headers"], got, wanted)
		}
	}
}
