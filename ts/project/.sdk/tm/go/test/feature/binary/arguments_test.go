package binarytest

import (
	"bytes"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	sdk "GOMODULE"
)

// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them.

type slotArg struct {
	kind   string
	name   string
	wire   string
	value  any
	needed bool
}

// Headers that state a transfer's length, range or condition.
var transferHeaders = []string{"accept-encoding", "content-length", "if-match", "if-none-match",
	"if-range", "range"}

// Headers that the client, a transfer, or a feature that is on, sends by itself.
var setHeaders = func() []string {
	out := append([]string{"accept", "content-digest", "content-type", "cookie", "idempotency-key",
		"repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id",
		"x-trace-id"}, transferHeaders...)
	own, _ := vsGet(binaryConfig, "options", "headers").(map[string]any)
	for name := range own {
		out = append(out, strings.ToLower(name))
	}
	return out
}()

var rangeRe = regexp.MustCompile(`^bytes=(\d+)-(\d+)$`)

var argFile = []byte("FILE-" + strings.Repeat("z", 995))

func declaredArgs(point map[string]any, kind string) []map[string]any {
	list, _ := vsGet(point, "args", kind).([]any)
	out := []map[string]any{}
	for _, one := range list {
		if arg, ok := one.(map[string]any); ok {
			out = append(out, arg)
		}
	}
	return out
}

func everyArg(point map[string]any) []map[string]any {
	out := []map[string]any{}
	for _, kind := range []string{"params", "query", "header", "cookie"} {
		out = append(out, declaredArgs(point, kind)...)
	}
	return out
}

// An argument's name, and the one it is sent under.
func argNames(arg map[string]any) (string, string) {
	name, _ := arg["name"].(string)
	if wire, _ := arg["orig"].(string); "" != wire {
		return name, wire
	}
	return name, name
}

// A value of its own for the nth argument, where its type is a plain one.
func plainValue(arg map[string]any, n int) any {
	switch strings.Trim(fmt.Sprint(arg["type"]), "`$") {
	case "STRING", "ANY":
		return "a" + strconv.Itoa(n)
	case "INTEGER", "NUMBER":
		return 10 + n
	case "BOOLEAN":
		return true
	}
	return nil
}

// The arguments an endpoint takes outside its path that hold one plain value,
// each by a name no other one has.
func slotArgs(point map[string]any) []slotArg {
	exist, _ := vsGet(point, "select", "exist").([]any)
	named := map[string]int{}
	for _, arg := range everyArg(point) {
		name, _ := argNames(arg)
		named[name]++
	}
	out := []slotArg{}
	for _, kind := range []string{"query", "header", "cookie"} {
		for _, arg := range declaredArgs(point, kind) {
			name, wire := argNames(arg)
			value := plainValue(arg, len(out))
			if nil != value && 1 == named[name] &&
				!("header" == kind && slices.Contains(setHeaders, strings.ToLower(wire))) {
				out = append(out, slotArg{kind, name, wire, value, slices.Contains(exist, any(name))})
			}
		}
	}
	return out
}

func changed(arg slotArg) slotArg {
	switch value := arg.value.(type) {
	case int:
		arg.value = value + 100
	case string:
		arg.value = value + "x"
	}
	return arg
}

func changedOf(args []slotArg, kinds ...string) []slotArg {
	out := slices.Clone(args)
	for i, arg := range out {
		if slices.Contains(kinds, arg.kind) {
			out[i] = changed(arg)
		}
	}
	return out
}

func argsOf(args []slotArg, when func(arg slotArg) bool) []slotArg {
	return slices.DeleteFunc(slices.Clone(args), func(arg slotArg) bool { return !when(arg) })
}

func namedArgs(args []slotArg) map[string]any {
	out := map[string]any{}
	for _, arg := range args {
		out[arg.name] = arg.value
	}
	return out
}

// What a request carries under any name of these arguments, and what it is to.
func carried(u string, def map[string]any, args []slotArg) []string {
	out := []string{}
	note := func(kind string, name string, value string) {
		key := func(one string) string {
			if "header" == kind {
				return strings.ToLower(one)
			}
			return one
		}
		if "header" == kind && slices.Contains(setHeaders, key(name)) {
			return
		}
		if slices.ContainsFunc(args, func(arg slotArg) bool {
			return key(name) == key(arg.name) || key(name) == key(arg.wire)
		}) {
			out = append(out, kind+" "+key(name)+"="+value)
		}
	}
	parsed, _ := url.Parse(u)
	for name, values := range parsed.Query() {
		for _, value := range values {
			note("query", name, value)
		}
	}
	headers, _ := def["headers"].(map[string]any)
	for name, value := range headers {
		note("header", name, fmt.Sprint(value))
		if strings.EqualFold("cookie", name) {
			for _, pair := range strings.Split(fmt.Sprint(value), ";") {
				cookie, held, _ := strings.Cut(strings.TrimSpace(pair), "=")
				note("cookie", cookie, held)
			}
		}
	}
	slices.Sort(out)
	return out
}

func expected(args []slotArg) []string {
	out := []string{}
	for _, arg := range args {
		wire := arg.wire
		if "header" == arg.kind {
			wire = strings.ToLower(wire)
		}
		out = append(out, arg.kind+" "+wire+"="+fmt.Sprint(arg.value))
	}
	slices.Sort(out)
	return out
}

type argCall struct {
	script *script
	args   []slotArg
	ent    sdk.ProjectNameEntityBase
	h      handle
	send   func(ctrl map[string]any) error
}

func (c *argCall) must(t *testing.T, ctrl map[string]any) {
	t.Helper()
	if err := c.send(ctrl); nil != err {
		t.Fatal(err)
	}
}

func (c *argCall) carried(t *testing.T, want ...[]string) {
	t.Helper()
	got := [][]string{}
	for _, call := range c.script.calls {
		got = append(got, carried(call.url, call.def, c.args))
	}
	if 0 < len(got)+len(want) && !reflect.DeepEqual(got, want) {
		t.Fatalf("the requests carried %v, not %v", got, want)
	}
}

type argOptions struct {
	opts    map[string]any
	params  map[string]any
	feature map[string]any
	cuts    []int
	record  bool
}

// The slot's handle on an entity that holds `match` alone. A read is cut short
// at each of `cuts` in turn, or answered by a record.
func argCallOf(t *testing.T, s slot, args []slotArg, match map[string]any, o argOptions) *argCall {
	t.Helper()
	cuts := o.cuts
	net := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
		if o.record || "load" != s.op {
			return jsonAnswer(200, `{"id":"p1"}`), nil
		}
		status, start, end := 200, 0, len(argFile)
		headers := typedAs(mediaOf(s), map[string]string{"etag": etag})
		if m := rangeRe.FindStringSubmatch(requestHeader(def, "range")); nil != m {
			start, _ = strconv.Atoi(m[1])
			last, _ := strconv.Atoi(m[2])
			status, end = 206, last+1
			headers["content-range"] = fmt.Sprintf("bytes %d-%d/%d", start, last, len(argFile))
		}
		part := argFile[start:end]
		headers["content-length"] = strconv.Itoa(len(part))
		if 0 < len(cuts) {
			part, cuts = part[:cuts[0]], cuts[1:]
		}
		return answer(status, headers, part), nil
	})
	client := via(t, net, nil, map[string]any{"params": merged(o.params), "feature": merged(
		map[string]any{"binary": merged(o.opts, map[string]any{"active": true})}, o.feature)})
	ent := entityOf(client, s.accessor)
	ent.Match(match)
	h := slotHandle(t, ent, s)
	return &argCall{script: net, args: args, ent: ent, h: h, send: func(ctrl map[string]any) error {
		if "load" == s.op {
			_, err := h.Bytes(bg(), nil, ctrl)
			return err
		}
		_, err := h.Put(bg(), client.Binary.Bytes(argFile, nil), nil, ctrl)
		return err
	}}
}

func argumentCases(s slot) []kase {
	args := slotArgs(s.point)
	points := opPoints(s.entity, s.op)
	side, serving := "body", 0
	if "load" == s.op {
		side = "response"
	}
	for _, point := range points {
		if moved, _ := point[side].(map[string]any); s.slot == action(point) && rawBinary(moved) {
			serving++
		}
	}
	if 0 == len(args) || 1 != serving {
		return nil
	}

	out := []kase{}
	add := func(name string, run func(t *testing.T)) {
		out = append(out, kase{label(s) + ": " + name, func(t *testing.T, _ *listener) { run(t) }})
	}
	needed := argsOf(args, func(arg slotArg) bool { return arg.needed })
	// The client's params are strings and numbers.
	query := argsOf(args, func(arg slotArg) bool { return "query" == arg.kind && true != arg.value })
	matching := func(given []slotArg) map[string]any {
		return merged(heldBy(s), namedArgs(given))
	}

	add("each argument the match holds is sent once, by its own name", func(t *testing.T) {
		call := argCallOf(t, s, args, matching(args), argOptions{})
		call.must(t, nil)
		want := [][]string{expected(args)}
		if "load" == s.op {
			if _, err := call.h.Bytes(bg(), map[string]any{
				"range": map[string]any{"start": 0, "length": 5}}, nil); nil != err {
				t.Fatal(err)
			}
			want = append(want, expected(args))
			if has["stream"] {
				reader, err := call.h.Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				if _, err := io.ReadAll(reader); nil != err {
					t.Fatal(err)
				}
				want = append(want, expected(args))
			}
		}
		call.carried(t, want...)
	})

	add("an argument the match leaves out is not sent", func(t *testing.T) {
		call := argCallOf(t, s, args, matching(needed), argOptions{})
		call.must(t, nil)
		call.carried(t, expected(needed))
	})

	names := []string{}
	for _, kind := range []string{"params", "query", "header", "cookie"} {
		for _, arg := range declaredArgs(s.point, kind) {
			names = append(names, fmt.Sprint(arg["name"]))
		}
	}
	renamed := argsOf(args, func(arg slotArg) bool { return !slices.Contains(names, arg.wire) })
	if 0 < len(renamed) {
		add("the match may hold an argument by the name it is sent under", func(t *testing.T) {
			match := matching(args)
			for _, arg := range renamed {
				delete(match, arg.name)
				match[arg.wire] = arg.value
			}
			call := argCallOf(t, s, args, match, argOptions{})
			call.must(t, nil)
			call.carried(t, expected(args))
		})
	}

	add("a call leaves the match as it was, and the next one sends what it then holds", func(t *testing.T) {
		others := changedOf(args, "query", "header", "cookie")
		call := argCallOf(t, s, args, matching(args), argOptions{})
		call.must(t, nil)
		call.must(t, nil)
		if !reflect.DeepEqual(call.ent.Match(), any(matching(args))) {
			t.Fatalf("the match is %v", call.ent.Match())
		}
		call.ent.Match(matching(others))
		call.must(t, nil)
		call.carried(t, expected(args), expected(args), expected(others))
	})

	if at := slices.IndexFunc(args, func(arg slotArg) bool { return "header" == arg.kind }); -1 < at {
		add("a header the call passes itself is sent instead", func(t *testing.T) {
			own := slices.Clone(args)
			own[at].value = "own"
			call := argCallOf(t, s, args, matching(args), argOptions{})
			call.must(t, map[string]any{"headers": map[string]any{args[at].wire: "own"}})
			call.carried(t, expected(own))
		})
	}

	if 0 < len(query) {
		add("the match comes before the client's params, which give what it lacks", func(t *testing.T) {
			call := argCallOf(t, s, args, matching(args),
				argOptions{params: namedArgs(changedOf(query, "query"))})
			call.must(t, nil)
			less := matching(args)
			for _, arg := range query {
				delete(less, arg.name)
			}
			call.ent.Match(less)
			call.must(t, nil)
			call.carried(t, expected(args), expected(changedOf(args, "query")))
		})
	}

	// An operation's only endpoint is taken whatever the match lacks.
	if 0 < len(needed) && "" != s.slot && 1 < len(points) {
		add("a required argument the match lacks stops the call before a request", func(t *testing.T) {
			match := matching(args)
			delete(match, needed[len(needed)-1].name)
			call := argCallOf(t, s, args, match, argOptions{})
			refused(t, call.send(nil), "point_no_match")
			call.carried(t)
		})
	}

	route := ""
	parts, _ := s.point["parts"].([]any)
	for _, part := range parts {
		if m := paramRe.FindStringSubmatch(fmt.Sprint(part)); nil != m {
			route = m[1]
		}
	}
	if "" != route && 1 < len(points) {
		add("a path argument the match lacks is named before a request", func(t *testing.T) {
			match := matching(args)
			delete(match, route)
			call := argCallOf(t, s, args, match, argOptions{})
			if err := refused(t, call.send(nil), "point_no_match"); !strings.Contains(err.Error(), route) {
				t.Fatal(err)
			}
			call.carried(t)
		})
	}

	loads := opPoints(s.entity, "load")
	if at := slices.IndexFunc(loads, func(point map[string]any) bool {
		return "" == action(point) && true != vsGet(point, "response", "binary")
	}); -1 < at {
		exist, _ := vsGet(loads[at], "select", "exist").([]any)
		shared := argsOf(args, func(arg slotArg) bool {
			return !slices.Contains(exist, any(arg.name)) &&
				slices.ContainsFunc(declaredArgs(loads[at], arg.kind), func(one map[string]any) bool {
					return any(arg.name) == one["name"]
				})
		})
		if 0 < len(shared) {
			add("the entity's own load takes them from its call alone", func(t *testing.T) {
				call := argCallOf(t, s, shared, matching(args), argOptions{record: true})
				match := params(loads[at])
				for _, given := range []map[string]any{match, merged(match, namedArgs(shared))} {
					if _, err := call.ent.Load(given, nil); nil != err {
						t.Fatal(err)
					}
				}
				call.carried(t, []string{}, expected(shared))
			})
		}
	}

	// What every call gives, each a value of its type where that is a plain one.
	given, typed := []slotArg{}, true
	for _, arg := range everyArg(s.point) {
		name, _ := argNames(arg)
		if _, held := heldBy(s)[name]; held {
			value := plainValue(arg, 0)
			given, typed = append(given, slotArg{name: name, value: value}), typed && nil != value
		}
	}
	if typed && nil != vsGet(binaryConfig, "feature", "validate") {
		add("validate passes what the match holds, strict or not", func(t *testing.T) {
			match := matching(append(given, args...))
			for _, strict := range []bool{false, true} {
				call := argCallOf(t, s, args, match, argOptions{feature: map[string]any{
					"validate": map[string]any{"active": true, "strict": strict}}})
				call.must(t, nil)
				call.carried(t, expected(args))
			}
		})
	}

	if "load" == s.op && has["fs"] && has["resume"] {
		add("a save that is resumed sends them on each request, from a kept token too", func(t *testing.T) {
			file := filepath.Join(tmpdir(t), "args.bin")
			saved := func(call *argCall, opts map[string]any) {
				t.Helper()
				if _, err := call.h.Save(bg(), file, opts, nil); nil != err {
					t.Fatal(err)
				}
				if got, _ := os.ReadFile(file); !bytes.Equal(got, argFile) {
					t.Fatalf("saved %d bytes", len(got))
				}
				os.Remove(file)
			}
			whole := argCallOf(t, s, args, matching(args), argOptions{cuts: []int{400}})
			saved(whole, nil)
			whole.carried(t, expected(args), expected(args))

			first := argCallOf(t, s, args, matching(args),
				argOptions{opts: map[string]any{"attempts": 1}, cuts: []int{400}})
			_, err := first.h.Save(bg(), file, map[string]any{"keepPartial": true}, nil)
			failed, ok := err.(*sdk.ProjectNameError)
			if !ok || nil == failed.Resume {
				t.Fatalf("no token to resume from: %v", err)
			}
			next := argCallOf(t, s, args, matching(args), argOptions{})
			saved(next, map[string]any{"resume": failed.Resume})
			next.carried(t, expected(args))
		})
	}

	return out
}

func TestBinaryArguments(t *testing.T) {
	skipWithoutSlot(t)
	reads, writes, _ := slots()
	cases := []kase{}
	for _, s := range append(append([]slot{}, reads...), writes...) {
		cases = append(cases, argumentCases(s)...)
	}
	if 0 == len(cases) {
		lacking(t, "arguments", "this SDK declares no binary slot that takes an argument outside its path")
	}
	runBlock(t, "arguments", cases)
}
