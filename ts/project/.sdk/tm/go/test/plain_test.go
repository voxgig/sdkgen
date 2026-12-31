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
	"os"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	vs "github.com/voxgig/struct"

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

// Types with a text of their own: a value's, a pointer's, an array's, that of an
// embedded value, and one of a value that holds nothing JSON writes.
type pnOwn struct {
	Low int `json:"low"`
}

func (o pnOwn) String() string { return fmt.Sprintf("own %d", o.Low) }

type pnKey struct{ Low int }

func (k *pnKey) String() string { return fmt.Sprintf("key %d", k.Low) }

type pnPair [2]int

func (p pnPair) String() string { return fmt.Sprintf("%d.%d", p[0], p[1]) }

type pnSub struct {
	pnOwn
	N int `json:"n"`
}

type pnShut struct{ low int }

func (s pnShut) String() string { return fmt.Sprintf("shut %d", s.low) }

// Types with a String method whose text is not what goes out.
type pnTags []string

func (t pnTags) String() string { return "tags" }

type pnNames map[string]int

func (n pnNames) String() string { return "names" }

type pnCount int

func (c pnCount) String() string { return "count" }

type pnHexed struct{ Low int }

func (h pnHexed) String() string               { return "hexed" }
func (h pnHexed) MarshalJSON() ([]byte, error) { return fmt.Appendf(nil, `"%x"`, h.Low), nil }

type pnFault struct{ Low int }

func (f pnFault) String() string { return "fault" }
func (f pnFault) Error() string  { return "fault" }

type pnHurt struct{}

func (h pnHurt) String() string { panic("no text") }

// It has none, but holds a value that has.
type pnHeld struct {
	Id  pnOwn    `json:"id"`
	N   int      `json:"n"`
	All []*pnKey `json:"all,omitempty"`
	Of  any      `json:"of,omitempty"`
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
		{(*pnOwn)(nil), nil}, {(*pnKey)(nil), nil},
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
	for _, ent := range plEntities(d.client, nil) {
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
		// The SDK's own transport writes the text of these.
		"spec headers": "",
	} {
		t.Run(place, func(t *testing.T) {
			op, stage := "load", "PreSpec"
			if "reqdata" == place {
				op = "create"
			}
			if "query" == place || "params" == place || "spec headers" == place {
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
				case "spec headers":
					ctx.Spec.Headers = val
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
			for _, ent := range plEntities(d.client, nil) {
				base, is := ent.(sdk.ProjectNameEntityBase)
				if !is {
					continue
				}
				d.ctx = nil
				run := map[string]func(map[string]any, map[string]any) (any, error){"load": base.Load, "create": base.Create}
				_, err := run[op](map[string]any{}, map[string]any{"explain": map[string]any{"on": true}})
				want := `"v.near.0" has no text (a circular reference)`
				if "create" == op {
					want = `"v.near.0" has no JSON form (a circular reference)`
				}
				if nil != d.ctx && !strings.Contains(fmt.Sprint(err), want) {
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

// The cookie header of a call that gives one cookie argument.
func pnCookie(t *testing.T, val any) any {
	t.Helper()
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	ctx.Reqmatch = map[string]any{"q": val}
	ctx.Point = map[string]any{"args": map[string]any{
		"cookie": []any{map[string]any{"name": "q", "orig": "q", "kind": "cookie"}}}}
	return utility.PrepareHeaders(ctx)["cookie"]
}

// What one value goes out as in a path, a query, a header, a cookie and a body.
func pnSent(t *testing.T, val any) []any {
	t.Helper()
	asked, ok := pnAsked(t, map[string]any{"path": "x/{id}", "params": map[string]any{"id": val},
		"query": map[string]any{"q": val}, "headers": map[string]any{"x-a": val}}, nil).([]any)
	if !ok {
		t.Fatalf("%T: refused", val)
	}
	path, query, _ := strings.Cut(asked[1].(string), "?")
	return []any{path[strings.LastIndex(path, "x/")+2:], query, asked[2], pnCookie(t, val), pnBody(t, map[string]any{"v": val}, nil)}
}

func TestPlainOwnText(t *testing.T) {
	for _, c := range []struct {
		val               any
		text, query, body string
	}{
		{pnOwn{7}, "own 7", "low=7", `{"low":7}`}, {&pnOwn{7}, "own 7", "low=7", `{"low":7}`},
		{&pnKey{7}, "key 7", "Low=7", `{"Low":7}`}, {pnSub{pnOwn{7}, 2}, "own 7", "low=7&n=2", `{"low":7,"n":2}`},
		{pnPair{1, 2}, "1.2", "q=1&q=2", "[1,2]"}, {&pnPair{1, 2}, "1.2", "q=1&q=2", "[1,2]"},
		{pnShut{7}, "shut 7", "q=shut%207", "{}"},
	} {
		sent := strings.ReplaceAll(c.text, " ", "%20")
		want := []any{sent, c.query, c.text, "q=" + sent, `{"v":` + c.body + "}"}
		if got := pnSent(t, c.val); !reflect.DeepEqual(want, got) {
			t.Errorf("%#v: got %v, want %v", c.val, got, want)
		}
		want = []any{sent + ",2", "q=" + sent + "&q=2", c.text + ",2", "q=" + sent + "; q=2", `{"v":[` + c.body + ",2]}"}
		if got := pnSent(t, []any{c.val, 2}); !reflect.DeepEqual(want, got) {
			t.Errorf("%#v in a list: got %v, want %v", c.val, got, want)
		}
		want = []any{"a," + sent, "a=" + sent, "a," + c.text, "a=" + sent, `{"v":{"a":` + c.body + "}}"}
		if got := pnSent(t, map[string]any{"a": c.val}); !reflect.DeepEqual(want, got) {
			t.Errorf("%#v in a map: got %v, want %v", c.val, got, want)
		}
	}
	want := []any{"all,%5B%7B%22Low%22%3A1%7D%5D,id,own%207,n,2,of,1.2", "all=%5B%7B%22Low%22%3A1%7D%5D&id=own%207&n=2&of=1.2",
		`all,[{"Low":1}],id,own 7,n,2,of,1.2`, "all=%5B%7B%22Low%22%3A1%7D%5D; id=own%207; n=2; of=1.2",
		`{"v":{"all":[{"Low":1}],"id":{"low":7},"n":2,"of":[1,2]}}`}
	if got := pnSent(t, pnHeld{pnOwn{7}, 2, []*pnKey{{1}}, pnPair{1, 2}}); !reflect.DeepEqual(want, got) {
		t.Errorf("in a struct: got %v, want %v", got, want)
	}
	if got := core.Plain(map[pnOwn]int{{7}: 1}); !reflect.DeepEqual(any(map[string]any{"own 7": 1}), got) {
		t.Errorf("as a name: got %v", got)
	}
}

func TestPlainTextThatIsNotAValuesOwn(t *testing.T) {
	for _, c := range []struct {
		val                       any
		path, query, header, body string
	}{
		{pnKey{7}, "Low,7", "Low=7", "Low,7", `{"Low":7}`}, {pnFault{7}, "Low,7", "Low=7", "Low,7", `{"Low":7}`},
		{pnTags{"a", "b"}, "a,b", "q=a&q=b", "a,b", `["a","b"]`}, {pnNames{"a": 1}, "a,1", "a=1", "a,1", `{"a":1}`},
		{pnCount(7), "7", "q=7", "7", "7"}, {pnHexed{10}, "a", "q=a", "a", `"a"`},
		{pnDay, "2026-01-02T03%3A04%3A05Z", "q=2026-01-02T03%3A04%3A05Z", "2026-01-02T03:04:05Z", `"2026-01-02T03:04:05Z"`},
	} {
		got := pnSent(t, c.val)
		if want := []any{c.path, c.query, c.header, `{"v":` + c.body + "}"}; !reflect.DeepEqual(want, slices.Delete(got, 3, 4)) {
			t.Errorf("%#v: got %v, want %v", c.val, got, want)
		}
	}
}

// A point with the id in its path, under which each operation asks.
func pnByID(d *plDriven, more map[string]any) {
	d.hook = func(ctx *sdk.Context, name string) {
		if "PrePoint" == name {
			point := ctx.Out["point"].(map[string]any)
			maps.Copy(point, map[string]any{"parts": []any{"a", "{id}"}, "args": map[string]any{
				"params": []any{map[string]any{"name": "id", "orig": "id", "reqd": true}}}})
			maps.Copy(point, more)
		}
	}
}

func TestPlainOwnTextInAnOperation(t *testing.T) {
	for op := range plSingle {
		t.Run(op, func(t *testing.T) {
			d, writes := plDrive("`body.items`", true), "create" == op || "update" == op || "patch" == op
			pnByID(d, nil)
			ent := d.run(t, op, map[string]any{"id": &pnKey{1}, "n": pnOwn{2}}, nil)
			want := []any{"http://h/a/key%201?low=2", nil}
			if writes {
				want = []any{"http://h/a/key%201", `{"id":{"Low":1},"n":{"low":2}}`}
			}
			if got := []any{d.asked["url"], d.asked["body"]}; !reflect.DeepEqual(want, got) {
				t.Errorf("got %v, want %v", got, want)
			}

			ent.Match(map[string]any{"id": pnPair{1, 2}})
			base := ent.(sdk.ProjectNameEntityBase)
			run := map[string]func(map[string]any, map[string]any) (any, error){"load": base.Load,
				"create": base.Create, "update": base.Update, "patch": base.Patch, "remove": base.Remove}
			if _, err := run[op](map[string]any{}, nil); err != nil || "http://h/a/1.2" != d.asked["url"] {
				t.Errorf("with the entity's own match: got %v %v", d.asked["url"], err)
			}
		})
	}
}

func TestPlainOwnTextInTheOptions(t *testing.T) {
	if !core.OPTION["params"].Active || !core.OPTION["headers"].Active || !core.OPTION["server.variable"].Active {
		t.Skip("this SDK settles one of the options itself")
	}
	got := fmt.Sprint(pnAsked(t, map[string]any{"path": "x/{id}"}, map[string]any{
		"params": map[string]any{"id": pnOwn{7}}, "headers": map[string]any{"x-a": &pnKey{7}}}))
	if !strings.HasSuffix(got, "x/own%207 key 7]") {
		t.Errorf("got %s", got)
	}
	got = fmt.Sprint(pnAsked(t, map[string]any{"path": "x"}, map[string]any{
		"base": "http://{zone}.h", "server": map[string]any{"variable": map[string]any{"zone": pnPair{1, 2}}}}))
	if !strings.Contains(got, "http://1.2.h") {
		t.Errorf("a server variable: got %s", got)
	}
}

// pnLoaded gives an entity that is loaded by its id alone.
func pnLoaded(t *testing.T) string {
	t.Helper()
	client, _ := plClient(t, nil)
	for _, ent := range plEntities(client, nil) {
		points, _ := vs.GetPath(client.GetRootCtx().Config, []any{"entity", ent.GetName(), "op", "load", "points"}).([]any)
		if 1 != len(points) || nil != vs.GetPath(points[0], "args.query") || nil != vs.GetPath(points[0], "select.$action") ||
			"raw" == vs.GetPath(points[0], "response.kind") {
			continue
		}
		if params, _ := vs.GetPath(points[0], "args.params").([]any); 1 == len(params) && "id" == vs.GetPath(params[0], "name") {
			return ent.GetName()
		}
	}
	t.Skip("this SDK has no record loaded by its id alone")
	return ""
}

func TestPlainOwnTextInTestMode(t *testing.T) {
	name := pnLoaded(t)
	saved := core.ENTITYSPEC
	defer func() { core.ENTITYSPEC = saved }()
	core.ENTITYSPEC = map[string]any{name: map[string]any{"op": map[string]any{"load": map[string]any{"id": "`$STRING`"}}}}
	client := sdk.TestSDK(map[string]any{"entity": map[string]any{name: map[string]any{
		"own 1": map[string]any{"id": "own 1"}, "key 2": map[string]any{"id": "key 2"}, "1.2": map[string]any{"id": "1.2"}}}},
		atPath(map[string]any{"feature": map[string]any{"validate": map[string]any{"active": fhHasFeature("validate")}}}))
	for _, ent := range plEntities(client, nil) {
		if name != ent.GetName() {
			continue
		}
		for text, id := range map[string]any{"own 1": pnOwn{1}, "key 2": &pnKey{2}, "1.2": pnPair{1, 2}} {
			found, err := ent.Make().(sdk.ProjectNameEntityBase).Load(map[string]any{"id": id}, nil)
			if err != nil {
				t.Fatal(err)
			}
			if held := core.ToMapAny(found.(sdk.Entity).Data()); text != held["id"] {
				t.Errorf("%#v: got %v", id, held)
			}
		}
	}
}

func TestPlainOwnTextOfARecordTestModeKeeps(t *testing.T) {
	client, utility := plClient(t, nil)
	ent := plAnEntity(t, client)
	ran := func(op string, data map[string]any) (any, any) {
		ctx := utility.MakeContext(map[string]any{"opname": op, "entity": ent}, client.GetRootCtx())
		ctx.Op = sdk.NewOperation(map[string]any{"name": op, "entity": ent.GetName(), "input": "data"})
		ctx.Point = map[string]any{"parts": []any{"{id}"}, "args": map[string]any{
			"params": []any{map[string]any{"name": "id", "orig": "id", "reqd": true}}}}
		if ctx.Reqdata = data; "load" == op || "remove" == op {
			ctx.Reqdata, ctx.Reqmatch = nil, data
		}
		answer, err := client.GetRootCtx().Utility.Fetcher(ctx, "", map[string]any{})
		if err != nil {
			t.Fatal(err)
		}
		res := core.ToMapAny(answer)
		held := core.ToMapAny(res["json"].(func() any)())
		maps.DeleteFunc(held, func(name string, _ any) bool { return !slices.Contains([]string{"id", "n", "of"}, name) })
		return res["status"], held
	}
	first := map[string]any{"id": "own 9", "of": map[string]any{"low": 1.0}}
	if status, got := ran("create", map[string]any{"id": pnOwn{9}, "of": pnOwn{1}}); 200 != status || !reflect.DeepEqual(any(first), got) {
		t.Errorf("create: got %v %v", status, got)
	}
	first["n"] = 1
	if status, got := ran("update", map[string]any{"id": pnOwn{9}, "n": 1}); 200 != status || !reflect.DeepEqual(any(first), got) {
		t.Errorf("update: got %v %v", status, got)
	}
	if status, _ := ran("remove", map[string]any{"id": pnOwn{9}}); 200 != status {
		t.Errorf("remove: got %v", status)
	}
	if status, _ := ran("load", map[string]any{"id": "own 9"}); 404 != status {
		t.Errorf("load: got %v", status)
	}
}

func TestPlainOwnTextInAGraphqlVariable(t *testing.T) {
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	ctx.Op = sdk.NewOperation(map[string]any{"name": "update", "input": "data"})
	ctx.Point = map[string]any{"kind": "graphql",
		"args": map[string]any{"params": []any{map[string]any{"name": "id"}, map[string]any{"name": "line"}}},
		"graphql": map[string]any{"doc": "doc", "vars": []any{map[string]any{"name": "noteId", "from": "id"},
			map[string]any{"name": "line", "from": "line", "json": true}, map[string]any{"name": "input", "from": ""}}}}
	ctx.Reqdata = map[string]any{"id": pnOwn{2}, "line": pnOwn{1}, "n": &pnKey{3}}
	got := pnBody(t, utility.GraphqlBody(ctx), map[string]any{"body": map[string]any{"kind": "json"}})
	if want := `{"query":"doc","variables":{"input":{"n":{"Low":3}},"line":{"low":1},"noteId":"own 2"}}`; want != got {
		t.Errorf("got %v, want %s", got, want)
	}
}

// What has no text, with where in it that is and what the error calls it.
type pnTextless struct {
	val      any
	at, kind string
}

func pnWithoutText(client *sdk.ProjectNameSDK) []pnTextless {
	call, loop, list, ring := func() {}, map[string]any{"n": 1}, []any{1, nil}, &pnLoop{}
	loop["self"], list[1], ring.Next = loop, list, ring
	source := client.Binary.Bytes([]byte("hi"), nil)
	return []pnTextless{
		{call, "", "func()"}, {make(chan int), "", "chan int"}, {1i, "", "complex128"}, {math.NaN(), "", "NaN"},
		{math.Inf(-1), "", "-Inf"}, {json.Number("x"), "", "json.Number"}, {pnHurt{}, "", "sdktest.pnHurt"},
		{ring, "", "*sdktest.pnLoop"}, {strings.NewReader("x"), "", "*strings.Reader"},
		{loop, ".self", "a circular reference"}, {list, ".1", "a circular reference"},
		{[]any{loop}, ".0.self", "a circular reference"}, {[]any{1, call}, ".1", "func()"},
		{[]float64{1, math.NaN()}, ".1", "NaN"}, {map[string]any{"a": &pnHurt{}}, ".a", "*sdktest.pnHurt"},
		{map[string]any{"a": []any{map[string]any{"b": call}}}, ".a.0.b", "func()"},
		{source, "", "*core.BinarySource"}, {[]any{map[string]any{"k": source}}, ".0.k", "*core.BinarySource"},
	}
}

func pnNoText(at string, kind string) string {
	return "request_param_encode \"" + at + "\" has no text (" + kind + ")"
}

func pnRefusal(failed any) string {
	err, _ := failed.(error)
	_, said, _ := strings.Cut(fmt.Sprint(err), "the value of ")
	return fhErrCode(err) + " " + said
}

func TestPlainARawRequestRefusesAValueWithoutAText(t *testing.T) {
	d := plDrive("`body.items`", true)
	for _, c := range pnWithoutText(d.client) {
		for place, args := range map[string]map[string]any{
			"params": {"path": "x/{v}", "params": map[string]any{"v": c.val}},
			"query":  {"path": "x", "query": map[string]any{"q": 1, "v": c.val}},
			"header": {"path": "x", "headers": map[string]any{"v": c.val}},
			"ctrl":   {"path": "x", "ctrl": map[string]any{"headers": map[string]any{"v": c.val}}},
		} {
			res, err := d.client.Direct(args)
			if err != nil {
				t.Fatal(err)
			}
			if want := pnNoText("v"+c.at, c.kind); false != res["ok"] || want != pnRefusal(res["err"]) {
				t.Errorf("%s: got %v, want %s", place, res["err"], want)
			}
			if _, err := d.client.Prepare(args); pnNoText("v"+c.at, c.kind) != pnRefusal(err) {
				t.Errorf("%s: prepare gave %v", place, err)
			}
		}
	}
	if 0 != len(d.sent) {
		t.Errorf("%d request(s) went out", len(d.sent))
	}
}

func TestPlainAnOperationRefusesAValueWithoutAText(t *testing.T) {
	for op := range plSingle {
		t.Run(op, func(t *testing.T) {
			d := plDrive("`body.items`", true)
			declared := func(name string) []any { return []any{map[string]any{"name": name, "orig": "X-" + name}} }
			set := func(*sdk.Spec) {}
			pnByID(d, nil)
			byID := d.hook
			d.hook = func(ctx *sdk.Context, name string) {
				byID(ctx, name)
				if "PrePoint" == name {
					args := ctx.Out["point"].(map[string]any)["args"].(map[string]any)
					args["query"], args["header"], args["cookie"] = declared("filter"), declared("trace"), declared("sid")
				}
				if "PreRequest" == name {
					set(ctx.Spec)
				}
			}
			ent := d.run(t, op, map[string]any{"id": "i1"}, nil)
			d.sent = nil
			raised := func(ent sdk.Entity, args map[string]any, headers map[string]any) string {
				base := ent.(sdk.ProjectNameEntityBase)
				run := map[string]func(map[string]any, map[string]any) (any, error){"load": base.Load,
					"create": base.Create, "update": base.Update, "patch": base.Patch, "remove": base.Remove}
				_, err := run[op](args, map[string]any{"headers": headers})
				return pnRefusal(err)
			}
			for _, c := range pnWithoutText(d.client) {
				for _, name := range []string{"id", "filter", "trace", "sid"} {
					args := map[string]any{"id": "i1"}
					args[name] = c.val
					// A source given as an argument is refused earlier, as one in any field that is not binary.
					if got := raised(ent.Make(), args, nil); pnNoText(name+c.at, c.kind) != got && "binary_source_refused " != got {
						t.Errorf("%s: got %s, want %s", name, got, pnNoText(name+c.at, c.kind))
					}
				}
				if got := raised(ent.Make(), map[string]any{"id": "i1"}, map[string]any{"x-a": c.val}); pnNoText("x-a"+c.at, c.kind) != got {
					t.Errorf("a header of the call: got %s", got)
				}
				for place, put := range map[string]func(spec *sdk.Spec){
					"params":  func(spec *sdk.Spec) { spec.Params["v"] = c.val },
					"query":   func(spec *sdk.Spec) { spec.Query["v"] = c.val },
					"headers": func(spec *sdk.Spec) { spec.Headers["v"] = c.val },
				} {
					set = put
					if got := raised(ent.Make(), map[string]any{"id": "i1"}, nil); pnNoText("v"+c.at, c.kind) != got {
						t.Errorf("a hook's %s: got %s", place, got)
					}
				}
				set = func(*sdk.Spec) {}
				held := ent.Make()
				held.Match(map[string]any{"id": c.val})
				if _, reads := held.Match().(map[string]any); !reads {
					t.Error("the match does not read back")
				}
				if got := raised(held, map[string]any{}, nil); pnNoText("id"+c.at, c.kind) != got && "binary_source_refused " != got {
					t.Errorf("the entity's own match: got %s, want %s", got, pnNoText("id"+c.at, c.kind))
				}
			}
			if 0 != len(d.sent) {
				t.Errorf("%d request(s) went out", len(d.sent))
			}
		})
	}
}

func TestPlainTestModeRefusesItTooAndRetryDoesNotRepeatIt(t *testing.T) {
	waits := []int{}
	d := plDrive("`body.items`", true, map[string]any{"test": map[string]any{"active": true},
		"cache": map[string]any{"active": fhHasFeature("cache")},
		"retry": map[string]any{"active": fhHasFeature("retry"), "sleep": func(ms int) { waits = append(waits, ms) }}})
	for _, ent := range plEntities(d.client, nil) {
		base, is := ent.(sdk.ProjectNameEntityBase)
		if !is {
			continue
		}
		for _, run := range []func(map[string]any, map[string]any) (any, error){base.Load, base.Remove} {
			d.ctx = nil
			if _, err := run(map[string]any{"q": func() {}}, nil); nil != d.ctx && pnNoText("q", "func()") != pnRefusal(err) {
				t.Errorf("%s: got %v", d.ctx.Op.Name, err)
			}
		}
	}
	if 0 != len(waits) {
		t.Errorf("waited %v", waits)
	}
}

func TestPlainAListOrAMapInsideAnotherIsItsJSONText(t *testing.T) {
	held := `{"d":"2026-01-02T03:04:05Z","n":null,"t":"a\"b, c"}`
	for _, c := range []struct {
		val   any
		items []string
		query [][2]string
	}{
		{map[string]any{"a": map[string]any{"b": 1}}, []string{"a", `{"b":1}`}, [][2]string{{"a", `{"b":1}`}}},
		{[]any{map[string]int{"a": 1}, 2}, []string{`{"a":1}`, "2"}, [][2]string{{"q", `{"a":1}`}, {"q", "2"}}},
		{[][]int{{1, 2}, {3}}, []string{"[1,2]", "[3]"}, [][2]string{{"q", "[1,2]"}, {"q", "[3]"}}},
		{map[string]any{"a": []any{1, 2.5}}, []string{"a", "[1,2.5]"}, [][2]string{{"a", "[1,2.5]"}}},
		{[]any{[]any{}, map[string]any{}}, []string{"[]", "{}"}, [][2]string{{"q", "[]"}, {"q", "{}"}}},
		{[]any{map[string]any{"t": `a"b, c`, "n": nil, "d": pnDay}}, []string{held}, [][2]string{{"q", held}}},
		{map[string]any{"a": []any{pnHeld{Id: pnOwn{5}}}}, []string{"a", `[{"id":{"low":5},"n":0}]`},
			[][2]string{{"a", `[{"id":{"low":5},"n":0}]`}}},
	} {
		path, pairs := []string{}, []string{}
		for _, item := range c.items {
			path = append(path, vs.EscUrl(item))
		}
		for _, pair := range c.query {
			pairs = append(pairs, pair[0]+"="+vs.EscUrl(pair[1]))
		}
		want := []any{strings.Join(path, ","), strings.Join(pairs, "&"), strings.Join(c.items, ","), strings.Join(pairs, "; ")}
		if got := pnSent(t, c.val)[:4]; !reflect.DeepEqual(want, got) {
			t.Errorf("%v: got %v, want %v", c.val, got, want)
		}
	}
}

// The query of a request whose one argument is declared so, or the refusal.
func pnQuery(t *testing.T, val any, style any, explode any) string {
	t.Helper()
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	arg := map[string]any{"name": "q", "orig": "q", "style": style, "explode": explode}
	ctx.Point = map[string]any{"args": map[string]any{"query": []any{arg}}}
	ctx.Spec = sdk.NewSpec(map[string]any{"base": "http://h", "path": "a", "query": map[string]any{"q": val}})
	fetchdef, err := utility.MakeFetchDef(ctx)
	if nil != err {
		return pnRefusal(err)
	}
	_, query, _ := strings.Cut(fetchdef["url"].(string), "?")
	return query
}

func TestPlainAListOrAMapInsideAnotherUnderEachStyleOfAQuery(t *testing.T) {
	one, two := vs.EscUrl(`{"b":1}`), vs.EscUrl("[1,2]")
	names := map[string]any{"a": map[string]any{"b": 1}, "c": []any{1, 2}}
	list := []any{map[string]any{"b": 1}, []any{1, 2}, 3}
	for _, c := range []struct {
		val, style, explode any
		want                string
	}{
		{names, nil, nil, "a=" + one + "&c=" + two},
		{names, "form", false, "q=a," + one + ",c," + two}, {list, "form", false, "q=" + one + "," + two + ",3"},
		{list, "spaceDelimited", false, "q=" + one + "%20" + two + "%203"},
		{list, "pipeDelimited", false, "q=" + one + "%7C" + two + "%7C3"},
		{list, "tabDelimited", false, "q=" + one + "%09" + two + "%093"},
	} {
		if query := pnQuery(t, c.val, c.style, c.explode); c.want != query {
			t.Errorf("%v: got %s, want %s", c.style, query, c.want)
		}
	}
}

func TestPlainUnderDeepObjectAListOfPlainValuesInAMapIsItsItems(t *testing.T) {
	for _, c := range []struct {
		val  any
		text string
	}{
		{[]int{500, 1000}, "500,1000"}, {[]string{"Brand", "a, b"}, "Brand,a, b"}, {[]any{1, nil, true}, "1,true"},
		{[]any{pnOwn{5}, pnDay}, "own 5,2026-01-02T03:04:05Z"}, {[]pnOwn{{5}, {6}}, "own 5,own 6"},
		{pnPair{1, 2}, "1.2"}, {[]*pnKey{{3}}, "key 3"}, {[]float64{1e21, 2.50}, "1e+21,2.5"}, {nil, ""},
	} {
		want := "q%5Ba%5D=" + vs.EscUrl(c.text) + "&q%5Bz%5D=1"
		if query := pnQuery(t, map[string]any{"a": c.val, "z": 1}, "deepObject", nil); want != query {
			t.Errorf("%v: got %s, want %s", c.val, query, want)
		}
	}
	for _, none := range []any{[]string{}, []any{nil}} {
		if query := pnQuery(t, map[string]any{"a": none, "z": 1}, "deepObject", nil); "q%5Bz%5D=1" != query {
			t.Errorf("%v: got %s", none, query)
		}
	}
	for kind, val := range map[string]any{"func()": func() {}, "sdktest.pnHurt": pnHurt{}, "NaN": math.NaN()} {
		want := pnNoText("q.a.1", kind)
		if said := pnQuery(t, map[string]any{"a": []any{1, val}}, "deepObject", nil); want != said {
			t.Errorf("got %s, want %s", said, want)
		}
	}
}

// The record of a form or a multipart body that holds one field, or the error's
// code and message. The field named file is one the definition declares binary.
func pnRecord(t *testing.T, kind string, name string, val any, style ...string) string {
	t.Helper()
	client, utility := plClient(t, nil)
	ctx := plCtx(client, utility, nil)
	ctx.Op = sdk.NewOperation(map[string]any{"name": "create", "input": "data"})
	field := map[string]any{"name": name, "binary": "file" == name}
	if 0 < len(style) {
		field["style"] = style[0]
	}
	ctx.Point = map[string]any{"transform": map[string]any{"req": "`reqdata`"},
		"body": map[string]any{"kind": kind, "fields": []any{field}}}
	ctx.Reqdata = map[string]any{name: val}
	ctx.Spec = sdk.NewSpec(map[string]any{"headers": map[string]any{}})
	body := utility.PrepareBody(ctx)
	if err, failed := body.(error); failed {
		return fhErrCode(err) + " " + err.Error()
	}
	return fmt.Sprintf("%s", body)
}

func TestPlainAFormFieldWithoutAJSONFormIsRefused(t *testing.T) {
	_, utility := plClient(t, nil)
	if nil == utility.Codec.Form {
		t.Skip("this SDK sends no form")
	}
	want := url.Values{"v": {`{"a":{"low":2}}`, `["a",2]`, "b", "5"}}.Encode()
	given := []any{map[string]any{"a": pnOwn{2}}, []any{"a", 2}, "b", 5}
	if got := pnRecord(t, "form", "v", given); want != got {
		t.Errorf("got %s, want %s", got, want)
	}
	loop := map[string]any{"n": 1}
	loop["self"] = loop
	for _, c := range []pnTextless{{func() {}, "", "func()"}, {loop, ".self", "a circular reference"},
		{[]any{1, make(chan int)}, ".1", "chan int"}, {map[string]any{"at": []any{math.NaN()}}, ".at.0", "NaN"},
		{strings.NewReader("x"), "", "*strings.Reader"}} {
		wanted := `request body: the value of "v` + c.at + `" has no JSON form (` + c.kind + ")"
		if got := pnRecord(t, "form", "v", c.val); !strings.HasPrefix(got, "request_body_encode ") || !strings.HasSuffix(got, wanted) {
			t.Errorf("got %s, want %s", got, wanted)
		}
	}
}

func TestPlainUnderDeepObjectAListOrAMapGoesOutInBrackets(t *testing.T) {
	client, utility := plClient(t, nil)
	type names = map[string]any
	type list = []any
	kinds := []string{}
	if nil != utility.Codec.Form {
		kinds = append(kinds, "form")
	}
	if nil != utility.Codec.Multipart {
		kinds = append(kinds, "multipart")
	}
	each := regexp.MustCompile(`[^=&]+`)
	// A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
	for _, c := range []struct {
		val   any
		pairs []string
	}{
		{"x y", []string{"q=x y"}}, {names{"b": 1, "c d": "x y"}, []string{"q[b]=1&q[c d]=x y"}},
		{names{"b": names{"d": names{"e": true}, "c": 2}}, []string{"q[b][c]=2&q[b][d][e]=true"}},
		{list{"x y", 2, false}, []string{"q[]=x y&q[]=2&q[]=false"}}, {[]string{"a", "b"}, []string{"q[]=a&q[]=b"}},
		{list{names{"b": "p", "c": 2}, names{"b": "r"}}, []string{"q[0][b]=p&q[0][c]=2&q[1][b]=r"}},
		{[]map[string]int{{"b": 1}, {"b": 2}}, []string{"q[0][b]=1&q[1][b]=2"}},
		{list{1, names{"b": 2}, "c"}, []string{"q[0]=1&q[1][b]=2&q[2]=c"}},
		{[][]int{{1, 2}, {3}}, []string{"q[0][]=1&q[0][]=2&q[1][]=3"}},
		{names{"b": list{1, "x y"}}, []string{"q[b][]=1&q[b][]=x y", "q[b]=1,x y"}},
		{names{"b": names{"c": []int{1, 2}}}, []string{"q[b][c][]=1&q[b][c][]=2"}},
		{names{"b": list{names{"c": 1, "d": []int{2, 3}}, 4}},
			[]string{"q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4"}},
		{names{"b": list{list{1}, 2}}, []string{"q[b][0][]=1&q[b][1]=2"}}, {list{nil, 1}, []string{"q[]=1"}},
		{list{nil, names{"b": 1, "c": nil}}, []string{"q[1][b]=1"}},
		{names{"b": nil, "c": names{"d": nil}, "e": list{nil}}, []string{"", "q[b]="}},
		{names{}, []string{""}}, {list{}, []string{""}}, {names{"b": names{}, "c": list{}, "d": list{names{}}}, []string{""}},
		{names{"b": "", "c": list{""}}, []string{"q[b]=&q[c][]=", "q[b]=&q[c]="}},
		{names{"b": pnDay, "c": list{names{"d": float64(1 << 53)}}},
			[]string{"q[b]=2026-01-02T03:04:05Z&q[c][0][d]=9007199254740992"}},
		{names{"b": pnOwn{5}, "c": list{pnOwn{6}, names{"d": pnPair{7, 8}}}},
			[]string{"q[b][low]=5&q[c][0][low]=6&q[c][1][d][]=7&q[c][1][d][]=8", "q[b]=own 5&q[c][0]=own 6&q[c][1][d]=7.8"}},
	} {
		for _, explode := range []any{nil, false} {
			want := each.ReplaceAllStringFunc(c.pairs[len(c.pairs)-1], func(text string) string { return vs.EscUrl(text) })
			if query := pnQuery(t, c.val, "deepObject", explode); want != query {
				t.Errorf("%v: got %s, want %s", c.val, query, want)
			}
		}
		for _, kind := range kinds {
			got, want := pnRecord(t, kind, "q", c.val, "deepObject"), each.ReplaceAllStringFunc(c.pairs[0], url.QueryEscape)
			if "multipart" == kind {
				edge, _, _ := strings.Cut(got, "\r\n")
				edge, want = strings.TrimSuffix(edge, "--"), ""
				for _, pair := range strings.Split(c.pairs[0], "&") {
					if name, text, holds := strings.Cut(pair, "="); holds {
						want += edge + "\r\nContent-Disposition: form-data; name=\"" + name + "\"\r\n\r\n" + text + "\r\n"
					}
				}
				want += edge + "--\r\n"
			}
			if got != want {
				t.Errorf("%v: got %s, want %s", c.val, got, want)
			}
		}
	}

	deep := list{names{"b": func() {}}}
	if said, want := pnQuery(t, names{"a": deep}, "deepObject", nil), pnNoText("q.a.0.b", "func()"); want != said {
		t.Errorf("got %s, want %s", said, want)
	}
	for _, kind := range kinds {
		source := names{"b": client.Binary.Bytes([]byte("x"), nil)}
		for _, c := range []struct {
			name, at, kind string
			val            any
		}{{"q", "q.0.b", "func()", deep}, {"file", "file.b", "*core.BinarySource", source}} {
			wanted := `request body: the value of "` + c.at + `" has no JSON form (` + c.kind + ")"
			if got := pnRecord(t, kind, c.name, c.val, "deepObject"); !strings.HasPrefix(got, "request_body_encode ") || !strings.HasSuffix(got, wanted) {
				t.Errorf("got %s, want %s", got, wanted)
			}
		}
	}
}

func TestPlainAFileOfAMultipartIsTakenOrRefusedAsAWholeBodyIs(t *testing.T) {
	client, utility := plClient(t, nil)
	if nil == utility.Codec.Multipart {
		t.Skip("this SDK sends no multipart")
	}
	text := []byte("hi")
	stat, err := os.Stat("plain_test.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		val   any
		parts []string
	}{
		{"hi", []string{"hi"}}, {text, []string{"hi"}}, {&text, []string{"hi"}}, {json.RawMessage(`{"a":1}`), []string{`{"a":1}`}},
		{client.Binary.Bytes(text, nil), []string{"hi"}}, {7, []string{"7"}}, {2.5, []string{"2.5"}}, {true, []string{"true"}},
		{map[string]any{"a": []any{1}}, []string{`{"a":[1]}`}}, {pnOwn{5}, []string{`{"low":5}`}}, {pnDay, []string{"2026-01-02T03:04:05Z"}},
		{[]any{"a", nil, 2}, []string{"a", "2"}}, {stat, []string{"{}"}},
	} {
		got := pnRecord(t, "multipart", "file", c.val)
		parts := []string{}
		for _, part := range strings.Split(got, "\r\n--") {
			if _, content, holds := strings.Cut(part, "\r\n\r\n"); holds {
				parts = append(parts, content)
			}
		}
		if !reflect.DeepEqual(c.parts, parts) {
			t.Errorf("%T: got %s, want %v", c.val, got, c.parts)
		}
	}
	for _, val := range []any{strings.NewReader("x"), []any{"a", strings.NewReader("x")}} {
		wanted := `The multipart field "file" holds a stream, which needs the binary feature: pass bytes or a source.`
		if got := pnRecord(t, "multipart", "file", val); !strings.HasPrefix(got, "binary_feature_inactive ") || !strings.HasSuffix(got, wanted) {
			t.Errorf("got %s", got)
		}
	}
	for _, c := range []pnTextless{{func() {}, "", "func()"}, {[]any{"a", make(chan int)}, ".1", "chan int"},
		{math.NaN(), "", "NaN"}, {map[string]any{"of": strings.NewReader("x")}, ".of", "*strings.Reader"}} {
		wanted := `request body: the value of "file` + c.at + `" has no JSON form (` + c.kind + ")"
		if got := pnRecord(t, "multipart", "file", c.val); !strings.HasPrefix(got, "request_body_encode ") || !strings.HasSuffix(got, wanted) {
			t.Errorf("got %s, want %s", got, wanted)
		}
	}
}

// pnTaken tells whether a point's request takes one of the names a call gives. A raw body
// holds none, so an argument has to. A GraphQL request takes what the variables of its
// document do, and one that names nothing takes the whole call.
func pnTaken(point map[string]any, names []string) bool {
	given := func(path string, key string) bool {
		items, _ := vs.GetPath(point, path).([]any)
		return slices.ContainsFunc(items, func(item any) bool {
			name, _ := core.ToMapAny(item)[key].(string)
			return slices.Contains(names, name)
		})
	}
	if nil != point["graphql"] {
		names = append(names, "")
		return given("graphql.vars", "from")
	}
	return "raw" != vs.GetPath(point, "body.kind") || given("args.params", "name") ||
		given("args.query", "name") || given("args.header", "name") || given("args.cookie", "name")
}

func TestPlainTypedCallKeepsALargeId(t *testing.T) {
	off := map[string]any{"active": false}
	var sent string
	var point map[string]any
	client := newClient(atPath(map[string]any{"base": "http://h", "auth": off,
		"feature": map[string]any{"retry": off, "cache": off, "validate": off},
		"system": map[string]any{"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
			body := fetchdef["body"]
			if stream, ok := body.(io.Reader); ok {
				body, _ = io.ReadAll(stream)
			}
			sent = fmt.Sprintf("%s %v %s", url, fetchdef["headers"], body)
			return map[string]any{"status": 200, "statusText": "OK", "headers": map[string]any{},
				"json": func() any { return map[string]any{} }}, nil
		}}}))
	utility := client.GetRootCtx().Utility
	fetcher := utility.Fetcher
	utility.Fetcher = func(ctx *sdk.Context, url string, fetchdef map[string]any) (any, error) {
		point = ctx.Point
		return fetcher(ctx, url, fetchdef)
	}
	ran := 0
	for _, ent := range plEntities(client, nil) {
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
			if 0 == len(numbers) || "" == sent || !pnTaken(point, numbers) {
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
