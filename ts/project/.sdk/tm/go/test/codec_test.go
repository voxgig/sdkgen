package sdktest

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"regexp"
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

// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity.

type codecArrival struct {
	method  string
	url     string
	headers http.Header
	body    []byte
}

type codecAnswer struct {
	status int
	mtype  string
	body   []byte
}

type codecNet struct {
	mu       sync.Mutex
	answer   codecAnswer
	arrivals []codecArrival
}

func (n *codecNet) answerWith(mtype string, body []byte) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.answer = codecAnswer{mtype: mtype, body: body}
}

func (n *codecNet) arrived(t *testing.T) codecArrival {
	n.mu.Lock()
	defer n.mu.Unlock()
	if 0 == len(n.arrivals) {
		t.Fatal("nothing arrived")
	}
	return n.arrivals[len(n.arrivals)-1]
}

func (n *codecNet) count() int {
	n.mu.Lock()
	defer n.mu.Unlock()
	return len(n.arrivals)
}

type codecPart struct {
	name     string
	value    string
	file     bool
	filename string
	mtype    string
}

type codecCase struct {
	name string
	run  func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet)
}

type codecHandle interface {
	Bytes(gctx context.Context, opts map[string]any, ctrl map[string]any) ([]byte, error)
	Put(gctx context.Context, source any, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
}

// The entity accessors of a client, by entity name.
func codecAccessors(client *sdk.ProjectNameSDK) map[string]string {
	out := map[string]string{}
	cv := reflect.ValueOf(client)
	ct := cv.Type()
	mapType := reflect.TypeOf(map[string]any{})
	for i := 0; i < ct.NumMethod(); i++ {
		mt := ct.Method(i).Type
		if mt.NumIn() != 2 || mt.NumOut() != 1 || mt.In(1) != mapType {
			continue
		}
		ent, ok := cv.Method(i).Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
			Interface().(sdk.ProjectNameEntityBase)
		if ok && nil != ent && "" != ent.GetName() {
			out[ent.GetName()] = ct.Method(i).Name
		}
	}
	return out
}

// An upload session entity, by the driver's Resume, which no other has.
func codecSession(client *sdk.ProjectNameSDK, accessor string) bool {
	return reflect.ValueOf(codecEntity(client, accessor)).MethodByName("Resume").IsValid()
}

func codecEntity(client *sdk.ProjectNameSDK, accessor string) sdk.ProjectNameEntityBase {
	return reflect.ValueOf(client).MethodByName(accessor).
		Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
		Interface().(sdk.ProjectNameEntityBase)
}

// The entity's handle for a slot, through whichever form its Binary takes.
func codecBinary(t *testing.T, ent sdk.ProjectNameEntityBase, slot string) codecHandle {
	m := reflect.ValueOf(ent).MethodByName("Binary")
	if !m.IsValid() {
		t.Fatalf("entity %s has no Binary", ent.GetName())
	}
	var args []reflect.Value
	if 0 < m.Type().NumIn() && ("" != slot || !m.Type().IsVariadic()) {
		args = []reflect.Value{reflect.ValueOf(slot)}
	}
	handle, ok := m.Call(args)[0].Interface().(codecHandle)
	if !ok {
		t.Fatalf("entity %s: Binary does not answer Bytes and Put", ent.GetName())
	}
	return handle
}

var codecParamRe = regexp.MustCompile(`^\{(.+)\}$`)

// Headers that state a transfer's length, range or condition. A value of a
// test's own there would spoil it, so a point that requires one goes without.
var codecTransferHeaders = []string{"accept-encoding", "content-length", "if-match", "if-none-match",
	"if-range", "range"}

// A value for each path parameter a point names, and each field its
// selector requires.
func codecParams(point map[string]any) map[string]any {
	out := map[string]any{}
	parts, _ := point["parts"].([]any)
	for _, part := range parts {
		if m := codecParamRe.FindStringSubmatch(fmt.Sprint(part)); nil != m {
			out[m[1]] = "p1"
		}
	}
	declared, _ := vsPath(point, "args", "params").([]any)
	for _, p := range declared {
		if name, ok := vsPath(p, "name").(string); ok {
			out[name] = "p1"
		}
	}
	exist, _ := vsPath(point, "select", "exist").([]any)
	for _, key := range exist {
		if name, ok := key.(string); ok {
			out[name] = "p1"
		}
	}
	headers, _ := vsPath(point, "args", "header").([]any)
	for _, arg := range headers {
		name, _ := vsPath(arg, "name").(string)
		wire, _ := vsPath(arg, "orig").(string)
		if "" == wire {
			wire = name
		}
		if slices.Contains(codecTransferHeaders, strings.ToLower(wire)) {
			delete(out, name)
		}
	}
	return out
}

// The endpoints the cases leave out, each named by one line.
var codecLeft []string

var codecWrites = []string{"create", "update", "patch"}

// The operations that may read a slot, in the order the generator asks them.
var codecReaders = []string{"load", "create", "update", "patch", "remove"}

// An operation and the endpoint of it that moves a slot's file.
type codecMove struct {
	opname string
	point  map[string]any
}

func codecLabel(ename string, opname string, point map[string]any) string {
	if action := codecAction(point); "" != action {
		return ename + "." + opname + ":" + action
	}
	return ename + "." + opname
}

// An endpoint that answers bytes is read through its slot: its plain call is refused.
func codecReadsSlot(entcfg any, opname string, point map[string]any) bool {
	return codecRawBinary(point["response"]) && opname == codecReadBy(entcfg)[codecAction(point)]
}

// Every endpoint whose body or answer is no JSON, and those of them the suite drives: it
// sends the body of a write, and reads the answer of a load or a slot.
func codecCoded(entities map[string]any) (coded []string, driven []string) {
	for ename, entcfg := range entities {
		ops, _ := vsPath(entcfg, "op").(map[string]any)
		for opname := range ops {
			for _, point := range codecPoints(entcfg, opname) {
				sends := slices.Contains([]any{"form", "multipart", "raw"}, vsPath(point, "body", "kind"))
				answers := "raw" == vsPath(point, "response", "kind")
				if sends || answers {
					coded = append(coded, codecLabel(ename, opname, point))
				}
				drives := (sends && slices.Contains(codecWrites, opname)) || (answers && "load" == opname)
				if codecRawBinary(point["response"]) {
					drives = codecReadsSlot(entcfg, opname, point)
				}
				if drives {
					driven = append(driven, codecLabel(ename, opname, point))
				}
			}
		}
	}
	sort.Strings(coded)
	sort.Strings(driven)
	return
}

// The transfer header a call must give to reach an endpoint. The suite has no value for
// one, so it leaves the endpoint out and says so. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
func codecTransferHeader(entcfg any, opname string, point map[string]any) string {
	rivals := 0
	for _, one := range codecPoints(entcfg, opname) {
		if "" != codecAction(point) || "" == codecAction(one) {
			rivals++
		}
	}
	exist, _ := vsPath(point, "select", "exist").([]any)
	headers, _ := vsPath(point, "args", "header").([]any)
	for _, arg := range headers {
		name, _ := vsPath(arg, "name").(string)
		wire, _ := vsPath(arg, "orig").(string)
		if "" == wire {
			wire = name
		}
		if 1 < rivals && slices.Contains(exist, any(name)) &&
			slices.Contains(codecTransferHeaders, strings.ToLower(wire)) {
			return wire
		}
	}
	return ""
}

func codecRawBinary(side any) bool {
	return "raw" == vsPath(side, "kind") && true == vsPath(side, "binary")
}

func codecPoints(entcfg any, opname string) []map[string]any {
	list, _ := vsPath(entcfg, "op", opname, "points").([]any)
	out := []map[string]any{}
	for _, p := range list {
		if point, _ := p.(map[string]any); nil != point && false != point["active"] {
			out = append(out, point)
		}
	}
	return out
}

// The operation that reads each slot, by the slot's action: the first that may.
func codecReadBy(entcfg any) map[string]string {
	out := map[string]string{}
	for _, opname := range codecReaders {
		for _, point := range codecPoints(entcfg, opname) {
			if _, seen := out[codecAction(point)]; !seen && codecRawBinary(point["response"]) {
				out[codecAction(point)] = opname
			}
		}
	}
	return out
}

// An entity's slots as the generator defines them: by action, the raw binary
// answer that reads it and the raw binary upload that writes it. An unnamed
// upload beside no unnamed read is no slot: it is a session's append, or a
// plain operation's body.
func codecEntitySlots(entcfg any) (reads map[string]codecMove, writes map[string]codecMove) {
	reads, writes = map[string]codecMove{}, map[string]codecMove{}
	readers := codecReadBy(entcfg)
	for action, opname := range readers {
		for _, point := range codecPoints(entcfg, opname) {
			if nil == reads[action].point && action == codecAction(point) &&
				codecRawBinary(point["response"]) && "" == codecTransferHeader(entcfg, opname, point) {
				reads[action] = codecMove{opname, point}
			}
		}
	}
	for _, opname := range []string{"update", "patch", "create"} {
		for _, point := range codecPoints(entcfg, opname) {
			action := codecAction(point)
			if _, seen := writes[action]; seen || !codecRawBinary(point["body"]) {
				continue
			}
			if _, unnamed := readers[""]; "" != action || unnamed {
				writes[action] = codecMove{opname, point}
				// One left out keeps its slot's place: Put sends to no other.
				if "" != codecTransferHeader(entcfg, opname, point) {
					writes[action] = codecMove{}
				}
			}
		}
	}
	return
}

func codecIsSlot(table map[string]codecMove, point map[string]any) bool {
	held := table[codecAction(point)].point
	return nil != held && reflect.ValueOf(held).Pointer() == reflect.ValueOf(point).Pointer()
}

// The last path argument that every endpoint of a slot asks for, where its operation has
// others: a call without it reaches none of them.
func codecLackedArg(points []map[string]any, point map[string]any, side string) string {
	names := func(one map[string]any) []string {
		out := []string{}
		parts, _ := one["parts"].([]any)
		for _, part := range parts {
			if m := codecParamRe.FindStringSubmatch(fmt.Sprint(part)); nil != m {
				out = append(out, m[1])
			}
		}
		return out
	}
	shared := names(point)
	for _, one := range points {
		if codecRawBinary(one[side]) && codecAction(one) == codecAction(point) {
			shared = slices.DeleteFunc(shared, func(name string) bool { return !slices.Contains(names(one), name) })
		}
	}
	if len(points) < 2 || 0 == len(shared) {
		return ""
	}
	return shared[len(shared)-1]
}

// The load a created record is read back by: no action, and a record
// rather than bytes or text.
func codecPlainLoad(entcfg any) map[string]any {
	for _, point := range codecPoints(entcfg, "load") {
		rs, _ := point["response"].(map[string]any)
		if "" == codecAction(point) && "raw" != rs["kind"] &&
			"" == codecTransferHeader(entcfg, "load", point) {
			return point
		}
	}
	return nil
}

func codecAction(point map[string]any) string {
	sel, _ := point["select"].(map[string]any)
	action, _ := sel["$action"].(string)
	return action
}

func codecArgs(point map[string]any, extra map[string]any) map[string]any {
	out := codecParams(point)
	if action := codecAction(point); "" != action {
		out["$action"] = action
	}
	for k, v := range extra {
		out[k] = v
	}
	return out
}

func codecContent(name string) []byte {
	return []byte("file:" + name + "\x00\xff\r\n--")
}

// A local path never leaves: only what stands after its last separator.
func codecBase(name string) string {
	return name[strings.LastIndexAny(name, "/\\")+1:]
}

// The data a form or multipart point is sent, and the parts it must arrive as.
func codecPlan(client *sdk.ProjectNameSDK, body map[string]any) (map[string]any, []codecPart) {
	data := map[string]any{}
	expect := []codecPart{}
	form := "form" == body["kind"]
	fields, _ := body["fields"].([]any)
	for _, f := range fields {
		field, _ := f.(map[string]any)
		name, _ := field["name"].(string)
		if "" == name {
			continue
		}
		if true == field["binary"] {
			mtype := ""
			if !form {
				mtype, _ = field["media"].(string)
				if "" == mtype {
					mtype = "application/octet-stream"
				}
			}
			data[name] = client.Binary.Bytes(codecContent(name),
				map[string]any{"name": "/local/dir/" + name + ".bin", "type": mtype})
			if form {
				expect = append(expect, codecPart{name: name, value: string(codecContent(name))})
			} else {
				expect = append(expect, codecPart{name: name, value: string(codecContent(name)),
					file: true, filename: codecBase(name) + ".bin", mtype: mtype})
			}
		} else if "deepObject" == field["style"] {
			if true == field["list"] {
				data[name] = []any{"a", "b c"}
				expect = append(expect, codecPart{name: name + "[]", value: "a"}, codecPart{name: name + "[]", value: "b c"})
			} else {
				data[name] = map[string]any{"a": "b c", "d": []any{map[string]any{"e": []any{"f"}}}}
				expect = append(expect, codecPart{name: name + "[a]", value: "b c"},
					codecPart{name: name + "[d][0][e][]", value: "f"})
			}
		} else if true == field["list"] {
			data[name] = []any{"a", "b c"}
			expect = append(expect, codecPart{name: name, value: "a"}, codecPart{name: name, value: "b c"})
		} else if join, ok := field["join"].(string); ok {
			data[name] = []any{"a", "b"}
			expect = append(expect, codecPart{name: name, value: "a" + join + "b"})
		} else {
			data[name] = "v\"" + name + "\r\n"
			expect = append(expect, codecPart{name: name, value: "v\"" + name + "\r\n"})
		}
	}
	return data, expect
}

var codecDispRe = regexp.MustCompile(
	`(?m)^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?\r?$`)

var codecTypeRe = regexp.MustCompile(`(?m)^Content-Type: (.*?)\r?$`)

func codecMultipart(t *testing.T, arrived codecArrival) []codecPart {
	ctype := arrived.headers.Get("Content-Type")
	m := regexp.MustCompile(`boundary=([^;]+)`).FindStringSubmatch(ctype)
	if nil == m {
		t.Fatalf("no boundary in %q", ctype)
	}
	boundary := m[1]
	text := string(arrived.body)
	if !strings.HasSuffix(text, "--"+boundary+"--\r\n") {
		t.Fatalf("the body does not close: %q", text)
	}
	chunks := strings.Split(text, "--"+boundary)
	parts := []codecPart{}
	for _, chunk := range chunks[1 : len(chunks)-1] {
		at := strings.Index(chunk, "\r\n\r\n")
		head := chunk[2:at]
		content := chunk[at+4 : len(chunk)-2]
		disp := codecDispRe.FindStringSubmatch(head)
		if nil == disp {
			t.Fatalf("a part without a disposition: %q", head)
		}
		if strings.Contains(head, "filename=") {
			mtype := ""
			if tm := codecTypeRe.FindStringSubmatch(head); nil != tm {
				mtype = tm[1]
			}
			parts = append(parts, codecPart{name: disp[1], value: content, file: true,
				filename: disp[2], mtype: mtype})
		} else {
			parts = append(parts, codecPart{name: disp[1], value: content})
		}
	}
	return parts
}

func codecForm(t *testing.T, body []byte) []codecPart {
	parts := []codecPart{}
	if 0 == len(body) {
		return parts
	}
	for _, pair := range strings.Split(string(body), "&") {
		name, value, _ := strings.Cut(pair, "=")
		n, err := url.QueryUnescape(name)
		if err != nil {
			t.Fatalf("form name %q: %v", name, err)
		}
		v, err := url.QueryUnescape(value)
		if err != nil {
			t.Fatalf("form value %q: %v", value, err)
		}
		parts = append(parts, codecPart{name: n, value: v})
	}
	return parts
}

// What arrived under the names that were sent, in the order they arrived.
func codecSent(got []codecPart, expect []codecPart) []codecPart {
	out := []codecPart{}
	for _, g := range got {
		for _, e := range expect {
			if e.name == g.name {
				out = append(out, g)
				break
			}
		}
	}
	return out
}

func codecArrivedAs(t *testing.T, body map[string]any, arrived codecArrival, expect []codecPart) {
	got := []codecPart{}
	if "form" == body["kind"] {
		if arrived.headers.Get("Content-Type") != body["media"] {
			t.Fatalf("content type %q, declared %v", arrived.headers.Get("Content-Type"), body["media"])
		}
		got = codecForm(t, arrived.body)
	} else {
		got = codecMultipart(t, arrived)
	}
	if sent := codecSent(got, expect); !reflect.DeepEqual(sent, expect) {
		t.Fatalf("arrived %#v, sent %#v", sent, expect)
	}
}

// What a slot's read is given for its body beside its path, and the check of what arrives: a
// value for each part it declares, its bytes or text, or one name of JSON.
func codecFilled(client *sdk.ProjectNameSDK, opname string, point map[string]any,
	label string) (map[string]any, func(t *testing.T, arrived codecArrival)) {
	body, _ := point["body"].(map[string]any)
	kind, _ := body["kind"].(string)
	switch {
	case "form" == kind || "multipart" == kind:
		data, expect := codecPlan(client, body)
		return data, func(t *testing.T, arrived codecArrival) { codecArrivedAs(t, body, arrived, expect) }
	case "raw" == kind:
		text := "text \"" + label + "\"\n"
		given := any(text)
		if true == body["binary"] {
			text = string(codecContent(label))
			given = client.Binary.Bytes(codecContent(label), map[string]any{"type": body["media"]})
		}
		return map[string]any{"$body": given}, func(t *testing.T, arrived codecArrival) {
			if text != string(arrived.body) || arrived.headers.Get("Content-Type") != body["media"] {
				t.Fatalf("arrived %q as %q", arrived.body, arrived.headers.Get("Content-Type"))
			}
		}
	case "none" == kind || !slices.Contains(codecWrites, opname) || "`reqdata`" != vsPath(point, "transform", "req"):
		return map[string]any{}, func(t *testing.T, arrived codecArrival) {
			if "none" == kind && 0 < len(arrived.body) {
				t.Fatalf("arrived %q", arrived.body)
			}
		}
	}
	return map[string]any{"codec_note": "v\"" + label}, func(t *testing.T, arrived codecArrival) {
		sent := map[string]any{}
		if err := json.Unmarshal(arrived.body, &sent); err != nil || "v\""+label != sent["codec_note"] {
			t.Fatalf("arrived %q", arrived.body)
		}
	}
}

func codecCode(err error) string {
	if perr, ok := err.(*sdk.ProjectNameError); ok {
		return perr.Code
	}
	return ""
}

func codecCases(client *sdk.ProjectNameSDK) []codecCase {
	out := []codecCase{}
	acc := codecAccessors(client)
	entities, _ := client.GetRootCtx().Config["entity"].(map[string]any)

	enames := []string{}
	for ename := range entities {
		enames = append(enames, ename)
	}
	sort.Strings(enames)

	for _, ename := range enames {
		accessor, ok := acc[ename]
		if !ok {
			continue
		}
		entcfg, _ := entities[ename].(map[string]any)
		ops, _ := entcfg["op"].(map[string]any)
		_, slotWrites := codecEntitySlots(entcfg)
		opnames := []string{}
		for opname := range ops {
			opnames = append(opnames, opname)
		}
		sort.Strings(opnames)

		for _, opname := range opnames {
			opcfg, _ := ops[opname].(map[string]any)
			points, _ := opcfg["points"].([]any)
			for _, p := range points {
				point, _ := p.(map[string]any)
				label := codecLabel(ename, opname, point)
				rb, _ := point["body"].(map[string]any)
				rs, _ := point["response"].(map[string]any)
				writes := slices.Contains(codecWrites, opname)

				if header := codecTransferHeader(entcfg, opname, point); "" != header {
					if slices.Contains([]any{"form", "multipart", "raw"}, rb["kind"]) || "raw" == rs["kind"] {
						codecLeft = append(codecLeft, label)
						fmt.Println("codec: " + label + " left out, its endpoint requires " + header)
					}
					continue
				}

				made := "load" != opname && codecRawBinary(rs)
				if made && !codecReadsSlot(entcfg, opname, point) {
					continue
				}
				slot := codecIsSlot(slotWrites, point)

				if made {
					point, opname := point, opname
					out = append(out, codecCase{
						name: label + " sends what the match holds, and reads its answer through a slot",
						run: func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet) {
							data, check := codecFilled(client, opname, point, label)
							ent := codecEntity(client, accessor)
							match := codecParams(point)
							maps.Copy(match, data)
							ent.Match(match)
							mtype, _ := rs["media"].(string)
							net.answerWith(mtype, codecContent(label))
							got, err := codecBinary(t, ent, codecAction(point)).Bytes(context.Background(), nil, nil)
							if err != nil || string(codecContent(label)) != string(got) {
								t.Fatalf("read %q %v", got, err)
							}
							check(t, net.arrived(t))
							again, _ := codecFilled(client, opname, point, label)
							_, err = codecOp(ent, opname, codecArgs(point, again))
							if "binary_sink_required" != codecCode(err) || 1 != net.count() {
								t.Fatalf("the plain operation was not refused: %v", err)
							}
						},
					})
				}

				if kind, _ := rb["kind"].(string); !made && writes && ("form" == kind || "multipart" == kind) {
					point, opname := point, opname
					out = append(out, codecCase{
						name: label + " sends a " + kind + " body",
						run: func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet) {
							data, expect := codecPlan(client, rb)
							net.answerWith("application/json", []byte(`{"id":"p1"}`))
							if _, err := codecOp(codecEntity(client, accessor), opname,
								codecArgs(point, data)); err != nil {
								t.Fatal(err)
							}
							codecArrivedAs(t, rb, net.arrived(t), expect)
						},
					})
				}

				if "raw" == rb["kind"] && writes {
					point, opname := point, opname
					out = append(out, codecCase{
						name: label + " refuses a bare stream past limit.buffer, read no further",
						run: func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet) {
							small, err := sdk.NewProjectNameSDK(atPath(map[string]any{
								"base": atHome(client.Options())["base"], "auth": map[string]any{"active": false}, "limit": map[string]any{"buffer": 1024}}))
							if err != nil {
								t.Fatal(err)
							}
							pulled := &countingReader{chunk: 512, chunks: 64}
							ent := codecEntity(small, accessor)
							ent.Data(codecParams(point))
							send := func(stream io.Reader) error {
								match := codecParams(point)
								if made {
									match["$body"] = stream
								}
								ent.Match(match)
								if made {
									_, err := codecBinary(t, ent, codecAction(point)).Bytes(context.Background(), nil, nil)
									return err
								}
								_, err := codecOp(ent, opname, codecArgs(point, map[string]any{"$body": stream}))
								return err
							}
							err = send(pulled)
							perr, _ := err.(*sdk.ProjectNameError)
							if nil == perr || "binary_too_large" != perr.Code ||
								!strings.Contains(perr.Msg, "client.Binary.Stream(") {
								t.Fatalf("a bare stream past limit.buffer was not refused: %v", err)
							}
							if 4 < pulled.pulled {
								t.Fatalf("the stream was read on to chunk %d", pulled.pulled)
							}
							if 0 < net.count() {
								t.Fatal("the body was sent")
							}
							net.answerWith("application/json", []byte(`{"id":"p1"}`))
							if made {
								mtype, _ := rs["media"].(string)
								net.answerWith(mtype, []byte("MADE"))
							}
							if err := send(&countingReader{chunk: 1024, chunks: 1}); err != nil {
								t.Fatal(err)
							}
							if 1024 != len(net.arrived(t).body) {
								t.Fatalf("arrived %d bytes", len(net.arrived(t).body))
							}
						},
					})
				}

				// An upload session's append is its driver's, not a slot.
				if "raw" == rb["kind"] && writes && (slot || !made) && !codecSession(client, accessor) {
					point, opname := point, opname
					binary := true == rb["binary"]
					kind := "text"
					if binary {
						kind = "binary"
					}
					out = append(out, codecCase{
						name: label + " sends a raw " + kind + " body",
						run: func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet) {
							net.answerWith("application/json", []byte(`{"id":"p1"}`))
							ent := codecEntity(client, accessor)
							ent.Data(codecParams(point))
							ent.Match(codecParams(point))
							if binary && !slot {
								mtype, _ := rb["media"].(string)
								if _, err := codecOp(ent, opname, codecArgs(point, map[string]any{
									"$body": client.Binary.Bytes(codecContent(label), map[string]any{"type": mtype})})); err != nil {
									t.Fatal(err)
								}
								if string(net.arrived(t).body) != string(codecContent(label)) {
									t.Fatalf("arrived %q", net.arrived(t).body)
								}
							} else if binary {
								mtype, _ := rb["media"].(string)
								got, err := codecBinary(t, ent, codecAction(point)).Put(context.Background(),
									client.Binary.Bytes(codecContent(label), map[string]any{"type": mtype}), nil, nil)
								if err != nil {
									t.Fatal(err)
								}
								if got != ent {
									t.Fatal("Put did not answer the entity")
								}
								if string(net.arrived(t).body) != string(codecContent(label)) {
									t.Fatalf("arrived %q", net.arrived(t).body)
								}
							} else {
								text := "text \"" + label + "\"\n"
								if _, err := codecOp(ent, opname,
									codecArgs(point, map[string]any{"$body": text})); err != nil {
									t.Fatal(err)
								}
								if string(net.arrived(t).body) != text {
									t.Fatalf("arrived %q", net.arrived(t).body)
								}
							}
							if net.arrived(t).headers.Get("Content-Type") != rb["media"] {
								t.Fatalf("content type %q, declared %v",
									net.arrived(t).headers.Get("Content-Type"), rb["media"])
							}
						},
					})
				}

				points := codecPoints(entcfg, opname)
				lacks := map[string]string{}
				if codecRawBinary(rs) {
					lacks["read"] = codecLackedArg(points, point, "response")
				}
				if slot && !codecSession(client, accessor) {
					lacks["write"] = codecLackedArg(points, point, "body")
				}
				for _, way := range []string{"read", "write"} {
					if "" == lacks[way] {
						continue
					}
					point, way, name := point, way, lacks[way]
					out = append(out, codecCase{
						name: label + " names the path argument that a " + way + " of its slot lacks, and asks for nothing",
						run: func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet) {
							ent := codecEntity(client, accessor)
							match := codecParams(point)
							delete(match, name)
							ent.Match(match)
							handle := codecBinary(t, ent, codecAction(point))
							var err error
							if "read" == way {
								_, err = handle.Bytes(context.Background(), nil, nil)
							} else {
								_, err = handle.Put(context.Background(), client.Binary.Bytes(codecContent(label),
									map[string]any{"type": rb["media"]}), nil, nil)
							}
							if "point_no_match" != codecCode(err) || !strings.Contains(err.Error(), name) || 0 < net.count() {
								t.Fatalf("the missing %s was not named, or %d request(s) sent: %v", name, net.count(), err)
							}
						},
					})
				}

				if "raw" == rs["kind"] && "load" == opname {
					point := point
					binary := true == rs["binary"]
					kind := "text"
					if binary {
						kind = "binary"
					}
					out = append(out, codecCase{
						name: label + " reads a raw " + kind + " body",
						run: func(t *testing.T, client *sdk.ProjectNameSDK, net *codecNet) {
							ent := codecEntity(client, accessor)
							ent.Data(codecParams(point))
							ent.Match(codecParams(point))
							mtype, _ := rs["media"].(string)
							if binary {
								net.answerWith(mtype, codecContent(label))
								data, err := codecBinary(t, ent, codecAction(point)).Bytes(context.Background(), nil, nil)
								if err != nil {
									t.Fatal(err)
								}
								if string(data) != string(codecContent(label)) {
									t.Fatalf("read %q", data)
								}
								_, err = ent.Load(codecArgs(point, nil), nil)
								perr, _ := err.(*sdk.ProjectNameError)
								if nil == perr || "binary_sink_required" != perr.Code {
									t.Fatalf("a plain load was not refused: %v", err)
								}
							} else {
								net.answerWith(mtype, []byte("café "+label))
								explain := map[string]any{}
								got, err := ent.Load(codecArgs(point, nil), map[string]any{"explain": explain})
								if err != nil {
									t.Fatal(err)
								}
								if got != ent {
									t.Fatal("Load did not answer the entity")
								}
								data, _ := ent.Data().(map[string]any)
								if "café "+label != data["$body"] {
									t.Fatalf("data %#v", data)
								}
								result, _ := explain["result"].(map[string]any)
								if "café "+label != result["text"] {
									t.Fatalf("result %#v", result)
								}
							}
						},
					})
				}
			}
		}
	}
	out = append(out, codecStoreCases(client, acc, entities)...)
	return out
}

func codecOp(ent sdk.ProjectNameEntityBase, opname string, args map[string]any) (any, error) {
	switch opname {
	case "create":
		return ent.Create(args, nil)
	case "update":
		return ent.Update(args, nil)
	case "patch":
		return ent.Patch(args, nil)
	case "remove":
		return ent.Remove(args, nil)
	}
	return ent.Load(args, nil)
}

func TestCodec(t *testing.T) {
	probe, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false}}))
	if err != nil {
		t.Fatal(err)
	}
	cases := codecCases(probe)

	net := &codecNet{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		net.mu.Lock()
		net.arrivals = append(net.arrivals, codecArrival{method: r.Method, url: r.URL.String(),
			headers: r.Header.Clone(), body: body})
		answer := net.answer
		net.mu.Unlock()
		mtype := answer.mtype
		if "" == mtype {
			mtype = "application/json"
		}
		w.Header().Set("Content-Type", mtype)
		w.Header().Set("Content-Length", fmt.Sprint(len(answer.body)))
		status := answer.status
		if 0 == status {
			status = 200
		}
		w.WriteHeader(status)
		w.Write(answer.body)
	}))
	defer server.Close()

	ran, failed := 0, 0
	defer func() {
		fmt.Printf("codec: ran %d case(s), %d failed\n", ran, failed)
	}()

	t.Run("this SDK has a point to drive", func(t *testing.T) {
		entities, _ := probe.GetRootCtx().Config["entity"].(map[string]any)
		coded, driven := codecCoded(entities)
		if 0 == len(coded) {
			t.Fatal("no form, multipart or raw point was found")
		}
		missed := slices.DeleteFunc(slices.Clone(driven), func(label string) bool {
			return slices.Contains(codecLeft, label) || slices.ContainsFunc(cases, func(kase codecCase) bool {
				return strings.HasPrefix(kase.name, label+" ")
			})
		})
		if 0 < len(missed) {
			t.Fatalf("no case drives %s", strings.Join(missed, ", "))
		}
		if 0 == len(driven) {
			t.Skip("the suite sends what a write sends and reads what a load or a slot reads, so it drives none of " +
				strings.Join(coded, ", "))
		}
	})

	for _, kase := range cases {
		kase := kase
		ok := t.Run(kase.name, func(t *testing.T) {
			ran++
			net.mu.Lock()
			net.arrivals = nil
			net.answer = codecAnswer{}
			net.mu.Unlock()
			client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": server.URL, "auth": map[string]any{"active": false}}))
			if err != nil {
				t.Fatal(err)
			}
			kase.run(t, client, net)
		})
		if !ok {
			failed++
		}
	}

	t.Run("binary: origins", codecOrigins)
	t.Run("codec: core read", codecCoreRead)
}

// A reader of zero bytes, a chunk at a time, that counts the chunks pulled.
type countingReader struct {
	chunk  int
	chunks int
	pulled int
	left   int
}

func (r *countingReader) Read(buf []byte) (int, error) {
	if 0 == r.left {
		if r.pulled >= r.chunks {
			return 0, io.EOF
		}
		r.pulled++
		r.left = r.chunk
	}
	n := r.left
	if len(buf) < n {
		n = len(buf)
	}
	for i := 0; i < n; i++ {
		buf[i] = 0
	}
	r.left -= n
	return n, nil
}

// The slots of an entity that answer bytes, by name, and the write points of
// any binary field, so the test feature's byte store is driven offline.
func codecStoreCases(probe *sdk.ProjectNameSDK, acc map[string]string, entities map[string]any) []codecCase {
	out := []codecCase{}
	enames := []string{}
	for ename := range entities {
		enames = append(enames, ename)
	}
	sort.Strings(enames)
	for _, ename := range enames {
		accessor, ok := acc[ename]
		if !ok {
			continue
		}
		entcfg, _ := entities[ename].(map[string]any)
		ops, _ := entcfg["op"].(map[string]any)
		reads, writes := codecEntitySlots(entcfg)
		ename, accessor := ename, accessor

		if 0 < len(reads) {
			out = append(out, codecCase{
				name: ename + ": Data() refuses a binary source, and keeps the record it had",
				run: func(t *testing.T, client *sdk.ProjectNameSDK, _ *codecNet) {
					ent := codecEntity(client, accessor)
					ent.Data(map[string]any{"title": "kept"})
					var refused any
					func() {
						defer func() { refused = recover() }()
						ent.Data(map[string]any{"title": "lost", "meta": map[string]any{
							"file": client.Binary.Bytes("x", nil)}})
					}()
					perr, _ := refused.(*sdk.ProjectNameError)
					if nil == perr || "binary_source_refused" != perr.Code || !strings.Contains(perr.Msg, "meta.file") {
						t.Fatalf("Data() did not refuse the source: %v", refused)
					}
					if !reflect.DeepEqual(map[string]any{"title": "kept"}, ent.Data()) {
						t.Fatalf("the record changed: %v", ent.Data())
					}
				},
			})
		}

		offline := func(point map[string]any, seeds map[string]any) (*sdk.ProjectNameSDK, sdk.ProjectNameEntityBase) {
			id := codecParams(point)
			testopts := map[string]any{"entity": map[string]any{ename: map[string]any{"p1": id}}}
			if nil != seeds {
				testopts["binary"] = map[string]any{ename: map[string]any{"p1": seeds}}
			}
			client := sdk.TestSDK(testopts, nil)
			ent := codecEntity(client, accessor)
			ent.Data(codecParams(point))
			ent.Match(codecParams(point))
			return client, ent
		}

		slots := []string{}
		for slot := range reads {
			slots = append(slots, slot)
		}
		sort.Strings(slots)
		for _, slot := range slots {
			point, slot := reads[slot].point, slot
			out = append(out, codecCase{
				name: ename + ": slot \"" + slot + "\" never written answers 404, and a seeded one its bytes",
				run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
					_, ent := offline(point, nil)
					_, err := codecBinary(t, ent, slot).Bytes(context.Background(), nil, nil)
					if perr, _ := err.(*sdk.ProjectNameError); nil == perr || 404 != perr.Status {
						t.Fatalf("an unwritten slot answered %v", err)
					}
					key := slot
					if "" == key {
						key = "$body"
					}
					rs, _ := point["response"].(map[string]any)
					_, seeded := offline(point, map[string]any{key: map[string]any{
						"data": "seed\x00" + slot, "type": rs["media"]}})
					got, err := codecBinary(t, seeded, slot).Bytes(context.Background(), nil, nil)
					if err != nil || "seed\x00"+slot != string(got) {
						t.Fatalf("seeded slot read %q %v", got, err)
					}
				},
			})
		}

		for _, slot := range slots {
			readpoint, writepoint, slot := reads[slot].point, writes[slot].point, slot
			if nil == writepoint || "load" != reads[slot].opname {
				continue
			}
			out = append(out, codecCase{
				name: ename + ": slot \"" + slot + "\" answers each range and condition at the mock transport",
				run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
					codecMockTable(t, ename, accessor, slot, readpoint, writepoint)
				},
			})
		}

		for _, opname := range []string{"create", "update", "patch"} {
			opcfg, _ := ops[opname].(map[string]any)
			points, _ := opcfg["points"].([]any)
			for _, p := range points {
				point, _ := p.(map[string]any)
				if "" != codecTransferHeader(entcfg, opname, point) {
					continue
				}
				rb, _ := point["body"].(map[string]any)
				slot := codecAction(point)
				if nil != reads[slot].point && codecIsSlot(writes, point) {
					point, slot, opname := point, slot, opname
					out = append(out, codecCase{
						name: ename + "." + opname + ": slot \"" + slot + "\" round-trips offline, outside the record",
						run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
							client, ent := offline(point, nil)
							match := codecParams(reads[slot].point)
							for name, value := range codecParams(point) {
								match[name] = value
							}
							ent.Match(match)
							data := codecContent("offline " + slot)
							mtype, _ := rb["media"].(string)
							got, err := codecBinary(t, ent, slot).Put(context.Background(),
								client.Binary.Bytes(data, map[string]any{"type": mtype}), nil, nil)
							if err != nil || got != ent {
								t.Fatal(err)
							}
							back, err := codecBinary(t, ent, slot).Bytes(context.Background(), nil, nil)
							if err != nil || string(back) != string(data) {
								t.Fatalf("read back %q %v", back, err)
							}
							if strings.Contains(fmt.Sprint(ent.Data()), "offline") {
								t.Fatal("the bytes reached the record")
							}
							store := codecSlots(client)
							desc := store[ename].(map[string]any)["p1"].(map[string]any)[slot].(map[string]any)
							keys := []string{}
							for k := range desc {
								keys = append(keys, k)
							}
							sort.Strings(keys)
							if "etag,size,type" != strings.Join(keys, ",") || len(data) != desc["size"] {
								t.Fatalf("the store describes %v", desc)
							}
						},
					})
				}
				// A raw binary body that is no slot is the operation's own: in test
				// mode it answers as declared, a record or text, and no bytes are kept.
				if _, held := writes[slot]; codecRawBinary(rb) && !held && !codecSession(probe, accessor) {
					point, opname := point, opname
					out = append(out, codecCase{
						name: ename + "." + opname + ": a plain raw binary body answers a record offline",
						run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
							match := codecParams(point)
							client := sdk.TestSDK(map[string]any{"entity": map[string]any{ename: map[string]any{"p1": match}}}, nil)
							ent := codecEntity(client, accessor)
							if "create" != opname {
								ent.Data(codecParams(point))
								ent.Match(codecParams(point))
							}
							mtype, _ := rb["media"].(string)
							got, err := codecOp(ent, opname, codecArgs(point, map[string]any{
								"$body": client.Binary.Bytes(codecContent("plain "+opname), map[string]any{"type": mtype})}))
							if err != nil || got != ent {
								t.Fatalf("%v %v", got, err)
							}
							record, _ := ent.Data().(map[string]any)
							noid := nil == record["id"] && "raw" != vsPath(point, "response", "kind")
							if nil == record || noid || strings.Contains(fmt.Sprint(record), "plain ") {
								t.Fatalf("the record answered %v", record)
							}
							if held, _ := codecSlots(client)[ename].(map[string]any); 0 < len(held) {
								t.Fatalf("the store kept %v", held)
							}
						},
					})
				}
				if "multipart" == rb["kind"] && "create" == opname && !codecRawBinary(point["response"]) {
					point := point
					out = append(out, codecCase{
						name: ename + ".create: a source in a field that is not binary is refused before validate",
						run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
							client := sdk.TestSDK(map[string]any{"entity": map[string]any{ename: map[string]any{}}}, nil)
							_, err := codecEntity(client, accessor).Create(codecArgs(point, map[string]any{
								"title": client.Binary.Bytes("x", nil)}), nil)
							perr, _ := err.(*sdk.ProjectNameError)
							if nil == perr || "binary_source_refused" != perr.Code || !strings.Contains(perr.Msg, "\"title\"") {
								t.Fatalf("expected binary_source_refused naming title, got %v", err)
							}
						},
					})
					if load := codecPlainLoad(entcfg); nil != load && "raw" != vsPath(point, "response", "kind") {
						out = append(out, codecCase{
							name: ename + ".create: a record created where nothing was seeded is kept",
							run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
								ent := codecEntity(sdk.TestSDK(nil, nil), accessor)
								carried := codecParams(load)
								delete(carried, "id")
								carried["title"] = "kept"
								if _, err := ent.Create(codecArgs(point, carried), nil); err != nil {
									t.Fatal(err)
								}
								made, _ := ent.Data().(map[string]any)
								match := codecParams(load)
								match["id"] = made["id"]
								if _, err := ent.Load(match, nil); err != nil {
									t.Fatalf("the created record was lost: %v", err)
								}
							},
						})
					}
					fields, _ := rb["fields"].([]any)
					for _, f := range fields {
						field, _ := f.(map[string]any)
						name, _ := field["name"].(string)
						if true != field["binary"] || nil == reads[name].point {
							continue
						}
						point, name, readpoint := point, name, reads[name].point
						out = append(out, codecCase{
							name: ename + ".create: multipart field \"" + name + "\" fills its slot offline",
							run: func(t *testing.T, _ *sdk.ProjectNameSDK, _ *codecNet) {
								client := sdk.TestSDK(map[string]any{"entity": map[string]any{ename: map[string]any{}}}, nil)
								data := codecContent("part " + name)
								mtype, _ := field["media"].(string)
								ent := codecEntity(client, accessor)
								if _, err := ent.Create(codecArgs(point, map[string]any{
									name: client.Binary.Bytes(data, map[string]any{"type": mtype})}), nil); err != nil {
									t.Fatal(err)
								}
								made, _ := ent.Data().(map[string]any)
								if strings.Contains(fmt.Sprint(made), "part ") {
									t.Fatal("the bytes reached the record")
								}
								match := map[string]any{}
								for param := range codecParams(readpoint) {
									if v, ok := made[param]; ok {
										match[param] = v
									} else {
										match[param] = made["id"]
									}
								}
								ent.Match(match)
								got, err := codecBinary(t, ent, name).Bytes(context.Background(), nil, nil)
								if err != nil || string(got) != string(data) {
									t.Fatalf("read back %q %v", got, err)
								}
							},
						})
					}
				}
			}
		}
	}
	return out
}

type codecMockRow struct {
	method  string
	id      string
	headers map[string]any
	body    any
	status  int
	want    string
	tags    map[string]string
}

// The test feature's byte store, asked directly at the mock transport.
func codecMockTable(t *testing.T, ename, accessor, slot string, readpoint, writepoint map[string]any) {
	key := slot
	if "" == key {
		key = "$body"
	}
	client := sdk.TestSDK(map[string]any{
		"entity": map[string]any{ename: map[string]any{"p1": codecParams(readpoint), "p2": map[string]any{}}},
		"binary": map[string]any{ename: map[string]any{"p1": map[string]any{key: map[string]any{
			"data": "0123456789", "type": "text/plain"}}}},
	}, nil)
	// A route with no path parameter names the one record held, so a record
	// not held is asked of a client that holds none.
	bare := sdk.TestSDK(map[string]any{"entity": map[string]any{ename: map[string]any{}}}, nil)
	var explain map[string]any
	ask := func(row codecMockRow) map[string]any {
		opname, point := "load", readpoint
		if "GET" != row.method {
			opname, point = "update", writepoint
		}
		id := row.id
		if "" == id {
			id = "p1"
		}
		match := map[string]any{}
		for param := range codecParams(point) {
			match[param] = id
		}
		held := client
		if "p1" != id && !strings.Contains(fmt.Sprint(point["parts"]), "{") {
			held = bare
		}
		utility := held.GetUtility()
		ctx := utility.MakeContext(map[string]any{"opname": opname, "ctrl": map[string]any{"explain": explain},
			"reqmatch": match, "reqdata": match}, held.GetRootCtx())
		ctx.Op = sdk.NewOperation(map[string]any{"entity": ename, "name": opname, "input": "match"})
		ctx.Point = point
		ctx.Entity = codecEntity(held, accessor)
		headers := map[string]any{}
		for k, v := range row.headers {
			headers[k] = v
		}
		def := map[string]any{"method": row.method, "headers": headers}
		if nil != row.body {
			def["body"] = row.body
		}
		res, err := utility.Fetcher(ctx, "http://mock.test/", def)
		if nil != err {
			t.Fatalf("%s %v: %v", row.method, row.headers, err)
		}
		return res.(map[string]any)
	}
	check := func(row codecMockRow) map[string]any {
		res := ask(row)
		if row.status != res["status"] {
			t.Fatalf("%s %v answered %v, expected %d", row.method, row.headers, res["status"], row.status)
		}
		headers, _ := res["headers"].(map[string]any)
		for name, value := range row.tags {
			if value != fmt.Sprint(headers[name]) {
				t.Fatalf("%s %v: %s is %v, expected %s", row.method, row.headers, name, headers[name], value)
			}
		}
		if "GET" == row.method && 200 <= row.status && row.status < 300 {
			stream, _ := res["stream"].(io.Reader)
			if nil == stream {
				t.Fatalf("%v answered no body", row.headers)
			}
			got, _ := io.ReadAll(stream)
			if row.want != string(got) {
				t.Fatalf("%v answered %q, expected %q", row.headers, got, row.want)
			}
		}
		return res
	}

	first := check(codecMockRow{method: "GET", status: 200, want: "0123456789", tags: map[string]string{
		"content-length": "10", "accept-ranges": "bytes", "content-type": "text/plain",
		"repr-digest": "sha-256=:hNiYd/DUBB77a/kaFvAkjy/Vc+avBcGflr7bn4gveII=:"}})
	etag := fmt.Sprint(first["headers"].(map[string]any)["etag"])
	if 34 != len(etag) || '"' != etag[0] {
		t.Fatalf("the etag is not strong: %s", etag)
	}

	// A route with no parameter keeps the explain record it finds, whose map
	// the caller may be reading.
	routed := readpoint
	readpoint = map[string]any{}
	for name, value := range routed {
		readpoint[name] = value
	}
	readpoint["parts"] = []any{"one"}
	earlier := map[string]any{"query": "q"}
	explain = map[string]any{"test": earlier}
	check(codecMockRow{method: "GET", status: 200, want: "0123456789"})
	record, _ := explain["test"].(map[string]any)
	if nil == record["slot"] || "q" != record["query"] || 1 != len(earlier) {
		t.Fatalf("the explain record is %v, and the one before it %v", record, earlier)
	}
	readpoint, explain = routed, nil

	whole := map[string]string{"content-length": "10"}
	for _, row := range []codecMockRow{
		{headers: map[string]any{"range": "bytes=2-4"}, status: 206, want: "234",
			tags: map[string]string{"content-range": "bytes 2-4/10", "content-length": "3"}},
		{headers: map[string]any{"range": "bytes=7-"}, status: 206, want: "789",
			tags: map[string]string{"content-range": "bytes 7-9/10"}},
		{headers: map[string]any{"range": "bytes=-3"}, status: 206, want: "789",
			tags: map[string]string{"content-range": "bytes 7-9/10"}},
		{headers: map[string]any{"range": "bytes=8-20"}, status: 206, want: "89",
			tags: map[string]string{"content-range": "bytes 8-9/10"}},
		{headers: map[string]any{"range": "bytes=-20"}, status: 206, want: "0123456789",
			tags: map[string]string{"content-range": "bytes 0-9/10"}},
		{headers: map[string]any{"range": "bytes=10-"}, status: 416,
			tags: map[string]string{"content-range": "bytes */10"}},
		{headers: map[string]any{"range": "bytes=-0"}, status: 416,
			tags: map[string]string{"content-range": "bytes */10"}},
		{headers: map[string]any{"range": "bytes=4-2"}, status: 200, want: "0123456789", tags: whole},
		{headers: map[string]any{"range": "bytes=0-1,4-5"}, status: 200, want: "0123456789", tags: whole},
		{headers: map[string]any{"if-none-match": etag}, status: 304, tags: map[string]string{"etag": etag}},
		{headers: map[string]any{"if-none-match": `"other", W/` + etag}, status: 304},
		{headers: map[string]any{"if-none-match": `"other"`}, status: 200, want: "0123456789"},
		{headers: map[string]any{"if-match": `"other"`}, status: 412},
		{headers: map[string]any{"if-match": etag}, status: 200, want: "0123456789"},
		{headers: map[string]any{"if-match": "W/" + etag}, status: 412},
		{headers: map[string]any{"range": "bytes=0-0", "if-range": `"other"`}, status: 200, want: "0123456789"},
		{headers: map[string]any{"range": "bytes=0-0", "if-range": etag}, status: 206, want: "0"},
		{id: "p2", status: 404},
		{id: "p2", headers: map[string]any{"if-match": "*"}, status: 404},
	} {
		row.method = "GET"
		check(row)
	}

	for _, row := range []codecMockRow{
		{headers: map[string]any{"if-match": `"other"`}, body: []byte{0, 255, 1}, status: 412},
		{headers: map[string]any{"if-none-match": "*"}, body: []byte{0, 255, 1}, status: 412},
		{headers: map[string]any{"repr-digest": "sha-256=:AAAA:"}, body: []byte{0, 255, 1}, status: 400},
		{id: "p9", body: []byte{0, 255, 1}, status: 404},
	} {
		row.method = "PUT"
		check(row)
	}

	put := check(codecMockRow{method: "PUT", body: []byte{0, 255, 1}, status: 200,
		headers: map[string]any{"content-type": "image/png", "if-match": etag}})
	if etag == fmt.Sprint(put["headers"].(map[string]any)["etag"]) {
		t.Fatal("a write kept the old etag")
	}
	check(codecMockRow{method: "GET", status: 200, want: "\x00\xff\x01",
		tags: map[string]string{"content-type": "image/png", "etag": fmt.Sprint(put["headers"].(map[string]any)["etag"])}})

	check(codecMockRow{method: "PUT", body: strings.NewReader("abc"), status: 200,
		headers: map[string]any{"repr-digest": "sha-256=:ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=:"}})
	check(codecMockRow{method: "GET", status: 200, want: "abc"})

	described := fmt.Sprint(codecSlots(client))
	if strings.Contains(described, "abc") || strings.Contains(described, "0123456789") {
		t.Fatalf("the store's description holds the content: %s", described)
	}
}

func codecSlots(client *sdk.ProjectNameSDK) map[string]any {
	for _, f := range client.Features {
		if store, ok := f.(interface{ Slots() map[string]any }); ok {
			return store.Slots()
		}
	}
	return nil
}

const originSecret = "ORIGIN-SECRET-w2e3r4t5"
const originCapability = "CAPSIG-q1w2e3r4t5"

type originArrival struct {
	where   string
	method  string
	uri     string
	headers http.Header
	body    string
}

var originBasic = regexp.MustCompile(`(?i)^basic\s+(\S+)`)

// The credential where a listener may see it: where this API's own auth puts
// it (a header, a Basic pair, a cookie, the query), or in the header these
// cases set, which is all an API declaring no auth carries.
func originCarries(uri string, headers http.Header) bool {
	if strings.Contains(uri, originSecret) || strings.Contains(fmt.Sprint(headers), originSecret) {
		return true
	}
	basic := originBasic.FindStringSubmatch(headers.Get("Authorization"))
	if nil == basic {
		return false
	}
	pair, _ := base64.StdEncoding.DecodeString(basic[1])
	return strings.Contains(string(pair), originSecret)
}

// A slot's transfer and other origins, through the client's own handle: the
// API redirects, a second origin records what reaches it. A download follows
// bare of every credential, an upload is refused, and the Location's query
// never reaches a diagnostic.
func codecOrigins(t *testing.T) {
	refused, followed, leaked := 0, 0, 0
	slotless := false
	defer func() {
		if slotless {
			refused, followed, leaked = 0, 0, 0
		}
		fmt.Printf("binary: origins refused %d redirect(s), followed %d, leaked %d credential(s)\n",
			refused, followed, leaked)
	}()

	var mu sync.Mutex
	arrived := []originArrival{}
	otherbase := ""
	listener := func(where string) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			body, _ := io.ReadAll(r.Body)
			mu.Lock()
			arrived = append(arrived, originArrival{where: where, method: r.Method, uri: r.RequestURI,
				headers: r.Header.Clone(), body: string(body)})
			mu.Unlock()
			w.Header().Set("Connection", "close")
			if "other" == where {
				want := r.Header.Get("X-Want")
				if "" == want {
					want = "application/octet-stream"
				}
				w.Header().Set("Content-Type", want)
				w.WriteHeader(200)
				if "GET" == r.Method {
					w.Write([]byte("FAR-BYTES"))
				} else {
					w.Write([]byte("{}"))
				}
				return
			}
			w.Header().Set("Location", otherbase+"/far?sig="+originCapability)
			hop, err := strconv.Atoi(r.Header.Get("X-Hop"))
			if err != nil {
				hop = 302
			}
			w.WriteHeader(hop)
		}
	}
	api := httptest.NewServer(listener("api"))
	defer api.Close()
	other := httptest.NewServer(listener("other"))
	defer other.Close()
	otherbase = strings.Replace(other.URL, "127.0.0.1", "localhost", 1)

	probe, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false}}))
	if err != nil {
		t.Fatal(err)
	}
	acc := codecAccessors(probe)
	entities, _ := probe.GetRootCtx().Config["entity"].(map[string]any)
	// A read that sends data is tried by a 303, which drops its body, and by a 307, which keeps it.
	type originSlot struct {
		codecMove
		accessor string
		slot     string
		way      string
		hop      int
	}
	slots := []originSlot{}
	enames := []string{}
	for ename := range entities {
		enames = append(enames, ename)
	}
	sort.Strings(enames)
	for _, ename := range enames {
		accessor, ok := acc[ename]
		if !ok || codecSession(probe, accessor) {
			continue
		}
		reads, writes := codecEntitySlots(entities[ename])
		for _, opname := range []string{"load", "update", "patch", "create", "remove"} {
			for _, point := range codecPoints(entities[ename], opname) {
				move, slot := codecMove{opname, point}, codecAction(point)
				if codecIsSlot(reads, point) && "load" == opname {
					slots = append(slots, originSlot{move, accessor, slot, "read", 302})
				} else if codecIsSlot(reads, point) {
					slots = append(slots, originSlot{move, accessor, slot, "read", 303})
					if data, _ := codecFilled(probe, opname, point, "origin"); 0 < len(data) {
						slots = append(slots, originSlot{move, accessor, slot, "send", 307})
					}
				}
				if "load" != opname && codecIsSlot(writes, point) {
					slots = append(slots, originSlot{move, accessor, slot, "write", 307})
				}
			}
		}
	}

	ways := map[string]bool{}
	for _, one := range slots {
		ways[one.way] = true
	}
	lack := []string{}
	if !ways["read"] {
		lack = append(lack, "no read slot to follow")
	}
	if !ways["write"] {
		lack = append(lack, "no write slot to refuse")
	}
	// Without a slot the fetcher's half and the limits still run, uncounted.
	if 0 == len(slots) {
		slotless = true
		fmt.Println("binary: origins skipped, this SDK declares no binary slot")
	} else if 0 < len(lack) {
		fmt.Println("binary: origins has " + strings.Join(lack, " and "))
	}

	t.Run("at the fetcher", func(t *testing.T) {
		codecFetcherOrigins(t, &refused, &followed, &leaked)
	})
	t.Run("connect and idle limits", codecLimits)

	for _, one := range slots {
		one := one
		t.Run(fmt.Sprintf("%s slot \"%s\" %s", one.accessor, one.slot, one.way), func(t *testing.T) {
			mu.Lock()
			arrived = nil
			mu.Unlock()
			want := "application/json"
			if "write" != one.way {
				want, _ = vsPath(one.point, "response", "media").(string)
			}
			options := credential(originSecret, originSecret)
			options["base"] = api.URL
			options["clean"] = map[string]any{"values": []any{originSecret}}
			options["headers"] = map[string]any{"authorization": "Bearer " + originSecret, "x-want": want,
				"x-hop": fmt.Sprint(one.hop)}
			// A signer refuses a form it cannot hash, so there the header is the credential.
			if "multipart" == vsPath(one.point, "body", "kind") && signs(options) {
				options["auth"] = map[string]any{"active": false}
			} else {
				options = signed(options)
			}
			client, err := sdk.NewProjectNameSDK(atPath(options))
			if err != nil {
				t.Fatal(err)
			}
			ent := codecEntity(client, one.accessor)
			ent.Data(codecParams(one.point))
			match := codecParams(one.point)
			if "write" != one.way && "load" != one.opname {
				data, _ := codecFilled(client, one.opname, one.point, "origin")
				maps.Copy(match, data)
			}
			ent.Match(match)
			handle := codecBinary(t, ent, one.slot)
			explain := map[string]any{}
			wheres := func() []string {
				mu.Lock()
				defer mu.Unlock()
				out := []string{}
				for _, a := range arrived {
					out = append(out, a.where)
				}
				return out
			}
			if "read" == one.way {
				got, err := handle.Bytes(context.Background(), nil, map[string]any{"explain": explain})
				if err != nil || "FAR-BYTES" != string(got) {
					t.Fatalf("read %q %v", got, err)
				}
				if "api,other" != strings.Join(wheres(), ",") {
					t.Fatalf("arrivals %v", wheres())
				}
				mu.Lock()
				sent := false
				for _, a := range arrived {
					if "api" == a.where && originCarries(a.uri, a.headers) {
						sent = true
					}
					if "other" == a.where && originCarries(a.uri, a.headers) {
						leaked++
					}
					if "other" == a.where && ("GET" != a.method || "" != a.body) {
						t.Errorf("the other origin was sent %s %q", a.method, a.body)
					}
				}
				mu.Unlock()
				if !sent || 0 != leaked {
					t.Fatalf("the API had the credential: %v; leaked to the other: %d", sent, leaked)
				}
				followed++
				return
			}
			if "send" == one.way {
				_, err = handle.Bytes(context.Background(), nil, map[string]any{"explain": explain})
			} else {
				mtype, _ := vsPath(one.point, "body", "media").(string)
				_, err = handle.Put(context.Background(), client.Binary.Bytes("UP", map[string]any{"type": mtype}),
					nil, map[string]any{"explain": explain})
			}
			perr, _ := err.(*sdk.ProjectNameError)
			if nil == perr || "binary_redirect_refused" != perr.Code {
				t.Fatalf("the upload was not refused: %v", err)
			}
			if "api" != strings.Join(wheres(), ",") {
				t.Fatalf("arrivals %v", wheres())
			}
			if nil == explain["fetchdef"] || nil == explain["err"] {
				t.Fatalf("the explain record is empty: %v", explain)
			}
			raw, _ := json.Marshal(map[string]any{"err": perr, "message": perr.Error(), "explain": explain})
			if strings.Contains(string(raw), originCapability) {
				t.Fatal("the Location reached a diagnostic: " + string(raw))
			}
			refused++
		})
	}
}

// A live client, and a context to call its fetcher with directly.
func codecLive(t *testing.T, base string, binary map[string]any) (*sdk.ProjectNameSDK, func() *core.Context) {
	feature := map[string]any{}
	if nil != binary {
		feature["binary"] = binary
	}
	return codecLiveWith(t, base, feature)
}

func codecLiveWith(t *testing.T, base string, feature map[string]any) (*sdk.ProjectNameSDK, func() *core.Context) {
	options := map[string]any{"base": base, "auth": map[string]any{"active": false},
		"clean": map[string]any{"values": []any{originSecret}}, "feature": feature}
	client, err := sdk.NewProjectNameSDK(atPath(options))
	if err != nil {
		t.Fatal(err)
	}
	return client, func() *core.Context {
		ctx := client.GetUtility().MakeContext(map[string]any{"opname": "load",
			"ctrl": map[string]any{}}, client.GetRootCtx())
		ctx.Point = map[string]any{"response": map[string]any{"kind": "raw", "binary": true}}
		return ctx
	}
}

func codecFetch(ctx *core.Context, url, method string, body any, transfer *core.Transfer,
	extra map[string]any) (map[string]any, error) {
	def := map[string]any{"method": method, "headers": map[string]any{
		"authorization": "Bearer " + originSecret, "x-api-key": originSecret}}
	if nil != body {
		def["body"] = body
	}
	if nil != transfer {
		def["transfer"] = transfer
	}
	for k, v := range extra {
		def[k] = v
	}
	res, err := ctx.Utility.Fetcher(ctx, url, def)
	out, _ := res.(map[string]any)
	return out, err
}

func codecBody(res map[string]any) string {
	switch body := res["body"].(type) {
	case string:
		return body
	case io.Reader:
		all, _ := io.ReadAll(body)
		return string(all)
	}
	return ""
}

// The rule for other origins, asked of the fetcher itself: an API and another
// origin on one machine, the API redirecting to the other by path.
func codecFetcherOrigins(t *testing.T, refused, followed, leaked *int) {
	var mu sync.Mutex
	type landed struct {
		where, path, uri string
		headers          http.Header
		body             string
	}
	arrived := []landed{}
	record := func(where string, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		mu.Lock()
		arrived = append(arrived, landed{where, r.URL.Path, r.RequestURI, r.Header.Clone(), string(body)})
		mu.Unlock()
	}
	other := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		record("other", r)
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Write([]byte("BYTES"))
	}))
	defer other.Close()
	far := strings.Replace(other.URL, "127.0.0.1", "localhost", 1)
	api := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		record("api", r)
		switch r.URL.Path {
		case "/dl-out":
			w.Header().Set("Location", far+"/file?sig="+originCapability+"&x=1")
			w.WriteHeader(302)
		case "/dl-in":
			w.Header().Set("Location", "/file")
			w.WriteHeader(302)
		case "/up-out":
			w.Header().Set("Location", far+"/up")
			w.WriteHeader(307)
		case "/up-in":
			w.Header().Set("Location", "/up-landed")
			w.WriteHeader(307)
		default:
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Write([]byte("BYTES"))
		}
	}))
	defer api.Close()

	reset := func() {
		mu.Lock()
		arrived = nil
		mu.Unlock()
	}
	seen := func() []landed {
		mu.Lock()
		defer mu.Unlock()
		return append([]landed{}, arrived...)
	}
	places := func() string {
		out := []string{}
		for _, a := range seen() {
			out = append(out, a.where+" "+a.path)
		}
		return strings.Join(out, ",")
	}
	noLeak := func(t *testing.T) {
		for _, a := range seen() {
			if "other" == a.where && originCarries(a.uri, a.headers) {
				*leaked++
				t.Fatalf("the other origin received a credential: %v", a.headers)
			}
		}
	}
	refusedBy := func(t *testing.T, err error, says string) {
		perr, _ := err.(*sdk.ProjectNameError)
		if nil == perr || "binary_redirect_refused" != perr.Code || !strings.Contains(perr.Msg, says) {
			t.Fatalf("expected binary_redirect_refused (%s), got %v", says, err)
		}
		if strings.Contains(perr.Msg, originCapability) {
			t.Fatalf("the refusal names the Location: %s", perr.Msg)
		}
		*refused++
	}
	read := func() *core.Transfer { return &core.Transfer{Slot: "file", Direction: "read"} }
	write := func() *core.Transfer { return &core.Transfer{Slot: "file", Direction: "write"} }

	t.Run("O1 a download follows to another origin, bare, and masks the capability", func(t *testing.T) {
		reset()
		_, at := codecLive(t, api.URL, nil)
		ctx := at()
		res, err := codecFetch(ctx, api.URL+"/dl-out", "GET", nil, read(), nil)
		if nil != err || 200 != res["status"] || "BYTES" != codecBody(res) {
			t.Fatalf("%v %v", res, err)
		}
		if "api /dl-out,other /file" != places() {
			t.Fatalf("arrivals %s", places())
		}
		noLeak(t)
		cleaned := fmt.Sprint(ctx.Utility.Clean(ctx, "went to "+far+"/file?sig="+originCapability+"&x=1"))
		if strings.Contains(cleaned, originCapability) {
			t.Fatalf("the capability survived clean: %s", cleaned)
		}
		*followed++
	})

	t.Run("O2 a request that is not a transfer keeps the rule it had", func(t *testing.T) {
		reset()
		_, at := codecLive(t, api.URL, nil)
		ctx := at()
		ctx.Point = nil
		res, err := codecFetch(ctx, api.URL+"/dl-out", "GET", nil, nil, nil)
		if nil != err || 200 != res["status"] {
			t.Fatalf("%v %v", res, err)
		}
		cleaned := fmt.Sprint(ctx.Utility.Clean(ctx, "sig="+originCapability))
		if !strings.Contains(cleaned, originCapability) {
			t.Fatal("a plain request registered the capability")
		}
		res, err = codecFetch(ctx, api.URL+"/up-out", "PUT", []byte("UP"), nil, nil)
		if nil != err || 307 != res["status"] {
			t.Fatalf("a plain upload's redirect was not answered as it is: %v %v", res, err)
		}
	})

	// With retry on, where this SDK carries it: it repeats no refusal.
	t.Run("O3 an upload never follows to another origin", func(t *testing.T) {
		feature := map[string]any{}
		if carried, _ := sdk.MakeConfig()["feature"].(map[string]any); nil != carried["retry"] {
			feature["retry"] = map[string]any{"active": true, "delay": map[string]any{"min": 1}}
		}
		_, at := codecLiveWith(t, api.URL, feature)
		for _, body := range []func() (any, *core.Transfer){
			func() (any, *core.Transfer) { return []byte("UP"), write() },
			func() (any, *core.Transfer) { return strings.NewReader("UP"), write() },
			func() (any, *core.Transfer) { return []byte("UP"), read() },
		} {
			reset()
			content, transfer := body()
			_, err := codecFetch(at(), api.URL+"/up-out", "PUT", content, transfer, nil)
			refusedBy(t, err, "an upload never follows a redirect to another origin")
			if "api /up-out" != places() {
				t.Fatalf("arrivals %s", places())
			}
		}
	})

	t.Run("O4 an upload follows to a listed host, bare", func(t *testing.T) {
		reset()
		_, at := codecLive(t, api.URL, map[string]any{"hosts": []any{"localhost"}})
		res, err := codecFetch(at(), api.URL+"/up-out", "PUT", []byte("UP"), write(), nil)
		if nil != err || 200 != res["status"] {
			t.Fatalf("%v %v", res, err)
		}
		landed := seen()
		if 2 != len(landed) || "other" != landed[1].where || "UP" != landed[1].body {
			t.Fatalf("arrivals %s", places())
		}
		noLeak(t)
		*followed++
	})

	t.Run("O5 a stream with no fresh body is not sent again", func(t *testing.T) {
		reset()
		_, at := codecLive(t, api.URL, nil)
		_, err := codecFetch(at(), api.URL+"/up-in", "PUT", strings.NewReader("UP"), write(), nil)
		refusedBy(t, err, "cannot be sent again")
		if "api /up-in" != places() {
			t.Fatalf("arrivals %s", places())
		}
	})

	t.Run("O6 a stream is sent again from reopen on the same origin", func(t *testing.T) {
		reset()
		_, at := codecLive(t, api.URL, nil)
		reopened := 0
		res, err := codecFetch(at(), api.URL+"/up-in", "PUT", strings.NewReader("UP"), write(),
			map[string]any{"reopen": func() io.Reader {
				reopened++
				return strings.NewReader("UP")
			}})
		if nil != err || 200 != res["status"] || 1 != reopened {
			t.Fatalf("%v %v reopened %d", res, err, reopened)
		}
		landed := seen()
		if "api /up-in,api /up-landed" != places() || "UP" != landed[0].body || "UP" != landed[1].body {
			t.Fatalf("arrivals %s", places())
		}
		if !strings.Contains(landed[1].headers.Get("Authorization"), originSecret) {
			t.Fatal("the same origin lost its credential")
		}
		*followed++
	})

	t.Run("O7 a download follows only to a listed host when hosts names any", func(t *testing.T) {
		reset()
		_, at := codecLive(t, api.URL, map[string]any{"hosts": []any{"cdn.example.com"}})
		_, err := codecFetch(at(), api.URL+"/dl-out", "GET", nil, read(), nil)
		refusedBy(t, err, "not one the binary feature's hosts option names")
		if "api /dl-out" != places() {
			t.Fatalf("arrivals %s", places())
		}
	})
}

// Far past every limit a case sets: a limit that does not fire is seen to
// fail rather than to hang.
const codecStall = 10 * time.Second

// Section 3's limit listener: each path stalls a different part of the
// exchange, until its client goes or codecStall has passed.
func codecLimits(t *testing.T) {
	quit := make(chan struct{})
	wait := func(r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-quit:
		case <-time.After(codecStall):
		}
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		flush := func() {
			if f, ok := w.(http.Flusher); ok {
				f.Flush()
			}
		}
		switch r.URL.Path {
		case "/silent", "/stall-upload":
			wait(r)
		case "/stall-headers":
			w.WriteHeader(200)
			flush()
			wait(r)
		case "/stall-body":
			w.WriteHeader(200)
			w.Write([]byte("abc"))
			flush()
			wait(r)
		case "/trickle":
			w.WriteHeader(200)
			for i := 0; i < 8; i++ {
				w.Write([]byte("x"))
				flush()
				time.Sleep(25 * time.Millisecond)
			}
		}
	}))
	defer func() {
		close(quit)
		server.CloseClientConnections()
		server.Close()
	}()

	read := func() *core.Transfer { return &core.Transfer{Slot: "file", Direction: "read"} }
	timedOut := func(t *testing.T, err error, kind string, ms int) {
		perr, _ := err.(*sdk.ProjectNameError)
		if nil == perr || "timeout" != perr.Code || kind != perr.Timeout["kind"] || ms != perr.Timeout["ms"] {
			t.Fatalf("expected a %s timeout of %dms, got %v", kind, ms, err)
		}
	}

	// With cache off: it would read a body that declares no type.
	uncached := func(t *testing.T, binary map[string]any) func() *core.Context {
		_, at := codecLiveWith(t, server.URL, map[string]any{
			"binary": binary, "cache": map[string]any{"active": false}})
		return at
	}

	t.Run("L1 nothing answers within connect", func(t *testing.T) {
		_, at := codecLive(t, server.URL, map[string]any{"connect": 60})
		_, err := codecFetch(at(), server.URL+"/silent", "GET", nil, read(), nil)
		timedOut(t, err, "connect", 60)
	})

	for _, path := range []string{"/stall-headers", "/stall-body"} {
		path := path
		t.Run("L2 L3 "+path+": the body stops moving within idle", func(t *testing.T) {
			at := uncached(t, map[string]any{"idle": 1000})
			res, err := codecFetch(at(), server.URL+path, "GET", nil, read(), nil)
			if nil != err || 200 != res["status"] {
				t.Fatalf("%v %v", res, err)
			}
			_, err = io.ReadAll(res["body"].(io.Reader))
			timedOut(t, err, "idle", 1000)
		})
	}

	// With retry off: another attempt would find the stream spent.
	t.Run("L4 an upload the server never reads stops within idle", func(t *testing.T) {
		_, at := codecLiveWith(t, server.URL, map[string]any{
			"binary": map[string]any{"idle": 100}, "retry": map[string]any{"active": false}})
		endless := io.MultiReader(strings.NewReader(""), codecEndless{})
		_, err := codecFetch(at(), server.URL+"/stall-upload", "PUT", endless,
			&core.Transfer{Slot: "file", Direction: "write"}, nil)
		timedOut(t, err, "idle", 100)
	})

	t.Run("L5 a trickle within idle is read whole", func(t *testing.T) {
		// Well above the trickle's pace, so a loaded machine cannot stall it.
		at := uncached(t, map[string]any{"idle": 1500})
		res, err := codecFetch(at(), server.URL+"/trickle", "GET", nil, read(), nil)
		if nil != err || "xxxxxxxx" != codecBody(res) {
			t.Fatalf("%v %v", res, err)
		}
	})

	t.Run("L6 a record request is never timed by the limits", func(t *testing.T) {
		_, at := codecLive(t, server.URL, map[string]any{"connect": 1, "idle": 1})
		ctx := at()
		ctx.Point = nil
		res, err := codecFetch(ctx, server.URL+"/trickle", "GET", nil, nil, nil)
		if nil != err || "xxxxxxxx" != codecBody(res) {
			t.Fatalf("%v %v", res, err)
		}
	})
}

type codecEndless struct{}

func (codecEndless) Read(buf []byte) (int, error) {
	for i := range buf {
		buf[i] = 'z'
	}
	return len(buf), nil
}

// Without the binary feature, a slot's Bytes() holds the same type, identity
// and length rules as the feature, through the same functions. A load's comes first.
func codecCoreRead(t *testing.T) {
	probe, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false}}))
	if err != nil {
		t.Fatal(err)
	}
	acc := codecAccessors(probe)
	entities, _ := probe.GetRootCtx().Config["entity"].(map[string]any)
	names := []string{}
	for name := range entities {
		names = append(names, name)
	}
	sort.Strings(names)
	var accessor string
	var point map[string]any
	for _, loads := range []bool{true, false} {
		for _, ename := range names {
			if _, ok := acc[ename]; !ok || nil != point || codecSession(probe, acc[ename]) {
				continue
			}
			reads, _ := codecEntitySlots(entities[ename])
			for _, move := range reads {
				if nil == point && loads == ("load" == move.opname) {
					accessor, point = acc[ename], move.point
				}
			}
		}
	}
	if nil == point {
		t.Skip("this SDK has no binary read")
	}
	file := []byte("CORE-" + strings.Repeat("c", 95))
	media, _ := vsPath(point, "response", "media").(string)

	core := func(status int, headers map[string]string, body io.Reader) ([]byte, []map[string]any, error) {
		sent := []map[string]any{}
		fetch := func(_ string, def map[string]any) (map[string]any, error) {
			given, _ := def["headers"].(map[string]any)
			sent = append(sent, given)
			hm := map[string]any{}
			for k, v := range headers {
				hm[k] = v
			}
			return map[string]any{"status": status, "statusText": "OK", "headers": hm, "stream": body}, nil
		}
		client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://api.test", "auth": map[string]any{"active": false},
			"system": map[string]any{"fetch": fetch}}))
		if err != nil {
			t.Fatal(err)
		}
		ent := codecEntity(client, accessor)
		ent.Data(codecParams(point))
		ent.Match(codecParams(point))
		got, err := codecBinary(t, ent, codecAction(point)).Bytes(context.Background(), nil, nil)
		return got, sent, err
	}
	typed := func(extra map[string]string) map[string]string {
		out := map[string]string{"content-type": media, "content-length": fmt.Sprint(len(file))}
		for k, v := range extra {
			out[k] = v
		}
		return out
	}
	t.Run("H31: the core read refuses a coded answer, another type and a short body", func(t *testing.T) {
		got, sent, err := core(200, typed(map[string]string{"content-encoding": "identity, IDENTITY"}),
			strings.NewReader(string(file)))
		if nil != err || string(file) != string(got) {
			t.Fatalf("%q %v", got, err)
		}
		asked := []string{}
		for name, value := range sent[0] {
			if strings.EqualFold("accept-encoding", name) {
				asked = append(asked, fmt.Sprint(value))
			}
		}
		if 1 != len(asked) || "identity" != asked[0] {
			t.Fatalf("asked %v", asked)
		}

		_, _, err = core(200, typed(map[string]string{"content-encoding": "gzip"}), strings.NewReader(string(file)))
		if "binary_type_unexpected" != codecCode(err) || !strings.Contains(err.Error(), "content-encoding gzip") {
			t.Fatalf("coded: %v", err)
		}

		_, _, err = core(200, map[string]string{"content-type": "text/html"}, strings.NewReader("<b>x"))
		if "binary_type_unexpected" != codecCode(err) {
			t.Fatalf("type: %v", err)
		}

		_, _, err = core(200, typed(map[string]string{"content-length": "200"}), strings.NewReader(string(file)))
		if "binary_truncated" != codecCode(err) || !strings.Contains(err.Error(), "100 of the 200 bytes") {
			t.Fatalf("short: %v", err)
		}

		broken := io.MultiReader(strings.NewReader(string(file[:40])), codecBroken{})
		_, _, err = core(200, typed(nil), broken)
		if "binary_truncated" != codecCode(err) || strings.Contains(err.Error(), "socket hang up") {
			t.Fatalf("broken: %v", err)
		}
	})
}

type codecBroken struct{}

func (codecBroken) Read([]byte) (int, error) {
	return 0, fmt.Errorf("socket hang up")
}

func vsPath(value any, path ...string) any {
	for _, key := range path {
		m, ok := value.(map[string]any)
		if !ok {
			return nil
		}
		value = m[key]
	}
	return value
}
