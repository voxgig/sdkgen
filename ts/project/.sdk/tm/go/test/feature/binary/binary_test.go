package binarytest

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"runtime"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
	"GOMODULE/test/testsupport"
)

var atPath = testsupport.AtPath

// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity.

const etag = `"v1"`

const size = 70000

type handle interface {
	Bytes(gctx context.Context, opts map[string]any, ctrl map[string]any) ([]byte, error)
	Put(gctx context.Context, source any, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	Stream(gctx context.Context, opts map[string]any, ctrl map[string]any) (core.BinaryReader, error)
	Pipe(gctx context.Context, sink any, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	Save(gctx context.Context, path string, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	SaveInto(gctx context.Context, dir string, opts map[string]any, ctrl map[string]any) (sdk.ProjectNameEntityBase, error)
	Info() (map[string]any, error)
	Token() (map[string]any, error)
}

type slot struct {
	entity   string
	accessor string
	slot     string
	op       string
	point    map[string]any
}

type arrival struct {
	method  string
	url     string
	to      string
	headers http.Header
	body    []byte
}

// The definition that a transport would have been handed for the request.
func (a arrival) def() map[string]any {
	headers := map[string]any{}
	for name, values := range a.headers {
		headers[name] = strings.Join(values, ", ")
	}
	return map[string]any{"headers": headers}
}

type listener struct {
	mu       sync.Mutex
	base     string
	fault    string
	name     string
	arrivals []arrival
	files    map[string][]byte
	points   map[string]map[string]any
	made     map[string]map[string]any
}

func (n *listener) setFault(fault string, name string) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.fault = fault
	n.name = name
	if "" == name {
		n.name = "take.bin"
	}
}

func (n *listener) arrived() []arrival {
	n.mu.Lock()
	defer n.mu.Unlock()
	return append([]arrival(nil), n.arrivals...)
}

func (n *listener) file(u string) []byte {
	n.mu.Lock()
	defer n.mu.Unlock()
	if nil == n.files[u] {
		buf := make([]byte, size)
		for i := range buf {
			buf[i] = byte((i*7 + len(u)) & 255)
		}
		n.files[u] = buf
	}
	return n.files[u]
}

type kase struct {
	name string
	run  func(t *testing.T, net *listener)
}

// The listener finds a file by its route, to which a project may add a prefix.
func newClient(t *testing.T, base string, opts map[string]any, sdkopts map[string]any) *sdk.ProjectNameSDK {
	t.Helper()
	binary := map[string]any{"active": true}
	for k, v := range opts {
		binary[k] = v
	}
	options := map[string]any{"base": base, "auth": map[string]any{"active": false}, "feature": map[string]any{"binary": binary},
		"path": map[string]any{"prefix": "", "suffix": ""}}
	for k, v := range sdkopts {
		options[k] = v
	}
	client, err := sdk.NewProjectNameSDK(atPath(options))
	if nil != err {
		t.Fatal(err)
	}
	return client
}

func plugins() map[string]bool {
	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false},
		"feature": map[string]any{"binary": map[string]any{"active": true}}}))
	if nil != err {
		panic(err)
	}
	out := map[string]bool{}
	if seam, ok := client.BinarySeam().(interface{ Plugins() []string }); ok {
		for _, name := range seam.Plugins() {
			out[name] = true
		}
	}
	return out
}

var has = plugins()

// The generated config, as the client holds it.
var binaryConfig = func() map[string]any {
	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false}}))
	if nil != err {
		panic(err)
	}
	return client.GetRootCtx().Config
}()

// An operation's endpoints, without those switched off.
func opPoints(entity string, op string) []map[string]any {
	list, _ := vsGet(binaryConfig, "entity", entity, "op", op, "points").([]any)
	out := []map[string]any{}
	for _, p := range list {
		if point, _ := p.(map[string]any); nil != point && false != point["active"] {
			out = append(out, point)
		}
	}
	return out
}

func rawBinary(side map[string]any) bool {
	return "raw" == side["kind"] && true == side["binary"]
}

func accessors(client *sdk.ProjectNameSDK) map[string]string {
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

var paramRe = regexp.MustCompile(`^\{(.+)\}$`)

// What a call on the point needs: its path parameters, and the fields its
// selector requires.
func params(point map[string]any) map[string]any {
	out := map[string]any{}
	parts, _ := point["parts"].([]any)
	for _, part := range parts {
		if m := paramRe.FindStringSubmatch(fmt.Sprint(part)); nil != m {
			out[m[1]] = "p1"
		}
	}
	args, _ := point["args"].(map[string]any)
	declared, _ := args["params"].([]any)
	for _, p := range declared {
		pm, _ := p.(map[string]any)
		if name, ok := pm["name"].(string); ok {
			out[name] = "p1"
		}
	}
	sel, _ := point["select"].(map[string]any)
	exist, _ := sel["exist"].([]any)
	for _, key := range exist {
		if name, ok := key.(string); ok {
			out[name] = "p1"
		}
	}
	return out
}

// The arguments of an operation's call on the slot's own point.
func callArgs(s slot) map[string]any {
	args := params(s.point)
	if "" != s.slot {
		args["$action"] = s.slot
	}
	return args
}

// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
func heldBy(s slot) map[string]any {
	out, sent := params(s.point), setHeaders
	if 1 < len(opPoints(s.entity, s.op)) {
		sent = transferHeaders
	}
	for _, arg := range declaredArgs(s.point, "header") {
		if name, wire := argNames(arg); slices.Contains(sent, strings.ToLower(wire)) {
			delete(out, name)
		}
	}
	return out
}

func arm(ent sdk.ProjectNameEntityBase, s slot) {
	ent.Data(heldBy(s))
	ent.Match(heldBy(s))
}

func pointURL(point map[string]any) string {
	parts, _ := point["parts"].([]any)
	segs := []string{}
	for _, part := range parts {
		text := fmt.Sprint(part)
		if strings.HasPrefix(text, "{") {
			text = "p1"
		}
		segs = append(segs, text)
	}
	return "/" + strings.Join(segs, "/")
}

func action(point map[string]any) string {
	sel, _ := point["select"].(map[string]any)
	a, _ := sel["$action"].(string)
	return a
}

type slotSet struct {
	read      []slot
	made      []slot
	write     []slot
	multipart []slot
}

// The slots, as the generator defines them: an action's (or the entity's own)
// raw binary load, and where no load answers it, the first other operation that
// does makes it; and its raw binary upload by update, patch or create. An
// unnamed upload beside no unnamed read is no slot: it is a session's append,
// or a plain operation's body.
func allSlots() slotSet {
	probe, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false}}))
	if nil != err {
		panic(err)
	}
	acc := accessors(probe)
	entities, _ := binaryConfig["entity"].(map[string]any)
	names := []string{}
	for name := range entities {
		names = append(names, name)
	}
	sort.Strings(names)
	side := func(point map[string]any, name string) map[string]any {
		out, _ := point[name].(map[string]any)
		return out
	}
	found := slotSet{}
	for _, ename := range names {
		accessor, ok := acc[ename]
		if !ok {
			continue
		}
		one := func(opname string, point map[string]any) slot {
			return slot{entity: ename, accessor: accessor, slot: action(point), op: opname, point: point}
		}
		readers := map[string]string{}
		for _, opname := range []string{"load", "create", "update", "patch", "remove"} {
			for _, point := range opPoints(ename, opname) {
				if !rawBinary(side(point, "response")) {
					continue
				}
				if _, taken := readers[action(point)]; !taken {
					readers[action(point)] = opname
				}
				if "load" == opname {
					found.read = append(found.read, one(opname, point))
				} else if opname == readers[action(point)] {
					found.made = append(found.made, one(opname, point))
				}
			}
		}
		written := map[string]bool{}
		for _, opname := range []string{"update", "patch", "create"} {
			for _, point := range opPoints(ename, opname) {
				name := action(point)
				if rawBinary(side(point, "body")) && !rawBinary(side(point, "response")) && !written[name] &&
					("" != name || "" != readers[""]) {
					written[name] = true
					found.write = append(found.write, one(opname, point))
				}
			}
		}
		for _, opname := range []string{"create", "patch", "update"} {
			for _, point := range opPoints(ename, opname) {
				if "multipart" == side(point, "body")["kind"] && !rawBinary(side(point, "response")) &&
					"" != binaryField(one(opname, point)) {
					found.multipart = append(found.multipart, one(opname, point))
				}
			}
		}
	}
	return slotSet{reached(found.read), reached(found.made), reached(found.write), reached(found.multipart)}
}

func slots() (reads []slot, writes []slot, multiparts []slot) {
	found := allSlots()
	return found.read, found.write, found.multipart
}

// The endpoints left out so far, each named by one line.
var leftOut sync.Map

// The slots whose endpoint a call reaches without a transfer header, for which the
// suite has no value: another one is left out, by name. A call reaches its operation's
// only endpoint, and the only one without an action, whatever it lacks.
func reached(found []slot) []slot {
	return slices.DeleteFunc(found, func(s slot) bool {
		rivals := 0
		for _, one := range opPoints(s.entity, s.op) {
			if "" != s.slot || "" == action(one) {
				rivals++
			}
		}
		exist, _ := vsGet(s.point, "select", "exist").([]any)
		for _, arg := range declaredArgs(s.point, "header") {
			name, wire := argNames(arg)
			if 1 < rivals && slices.Contains(exist, any(name)) &&
				slices.Contains(transferHeaders, strings.ToLower(wire)) {
				line := "binary: " + label(s) + " left out, its endpoint requires " + wire
				if _, said := leftOut.LoadOrStore(line, true); !said {
					fmt.Println(line)
				}
				return true
			}
		}
		return false
	})
}

var noSlot sync.Once

// An SDK that declares no binary slot and no upload session has nothing to
// drive: every block skips, and one line says why.
func skipWithoutSlot(t *testing.T) {
	found := allSlots()
	if 0 < len(found.read)+len(found.made)+len(found.write)+len(found.multipart) || 0 < len(sessions()) {
		return
	}
	noSlot.Do(func() {
		fmt.Println("binary: skipped, this SDK declares no binary slot")
		for _, block := range []string{"", "store ", "arguments ", "resume ", "session ", "hardening ",
			"transport "} {
			fmt.Println("binary: " + block + "ran 0 case(s), 0 failed")
		}
	})
	t.Skip("this SDK declares no binary slot")
}

// A block that needs what this SDK lacks is left out, and says so once, with
// its counted line at zero.
func lacking(t *testing.T, block string, why string) {
	if "" == why {
		return
	}
	at := "binary: "
	if "" != block {
		at += block + " "
	}
	fmt.Println(at + "skipped, " + why)
	fmt.Println(at + "ran 0 case(s), 0 failed")
	t.Skip(why)
}

func noRead() string {
	found := allSlots()
	if 0 < len(found.read) {
		return ""
	}
	if 0 < len(found.made) {
		return "this SDK declares no binary slot that a load reads"
	}
	return "this SDK declares no binary slot to read"
}

// What the cases lack that need a load, an upload or a form with a file.
func noSlotButSessions() string {
	found := allSlots()
	if 0 < len(found.read)+len(found.write)+len(found.multipart) {
		return ""
	}
	if 0 < len(found.made) {
		return noRead()
	}
	return "this SDK declares no binary slot, only upload sessions"
}

// An upload session entity, by the driver's Resume, which no other has.
func isSession(ent any) bool {
	return reflect.ValueOf(ent).MethodByName("Resume").IsValid()
}

func entityOf(client *sdk.ProjectNameSDK, accessor string) sdk.ProjectNameEntityBase {
	return reflect.ValueOf(client).MethodByName(accessor).
		Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0].
		Interface().(sdk.ProjectNameEntityBase)
}

func handleOf(t *testing.T, client *sdk.ProjectNameSDK, s slot) (sdk.ProjectNameEntityBase, handle) {
	t.Helper()
	ent := entityOf(client, s.accessor)
	arm(ent, s)
	return ent, slotHandle(t, ent, s)
}

func slotHandle(t *testing.T, ent sdk.ProjectNameEntityBase, s slot) handle {
	t.Helper()
	m := reflect.ValueOf(ent).MethodByName("Binary")
	var args []reflect.Value
	if 0 < m.Type().NumIn() && ("" != s.slot || !m.Type().IsVariadic()) {
		args = []reflect.Value{reflect.ValueOf(s.slot)}
	}
	h, ok := m.Call(args)[0].Interface().(handle)
	if !ok {
		t.Fatal("the binary handle lacks a method of the feature")
	}
	return h
}

// A slot's info, which a known slot always answers.
func infoOf(t *testing.T, h handle) map[string]any {
	t.Helper()
	info, err := h.Info()
	if nil != err {
		t.Fatal(err)
	}
	return info
}

func code(err error) string {
	if perr, ok := err.(*sdk.ProjectNameError); ok {
		return perr.Code
	}
	return ""
}

func refused(t *testing.T, err error, want string) error {
	t.Helper()
	if nil == err {
		t.Fatalf("expected %s, got success", want)
	}
	if want != code(err) {
		t.Fatalf("expected %s, got %q: %v", want, code(err), err)
	}
	return err
}

func sha(alg string, body []byte) string {
	var sum []byte
	if "sha-512" == alg {
		s := sha512.Sum512(body)
		sum = s[:]
	} else {
		s := sha256.Sum256(body)
		sum = s[:]
	}
	return alg + "=:" + base64.StdEncoding.EncodeToString(sum) + ":"
}

func tmpdir(t *testing.T) string {
	dir, err := os.MkdirTemp("", "binary-test-")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}

func entries(t *testing.T, dir string) []string {
	list, err := os.ReadDir(dir)
	if nil != err {
		t.Fatal(err)
	}
	out := []string{}
	for _, e := range list {
		out = append(out, e.Name())
	}
	return out
}

// A transport that answers with the listener's headers and fewer bytes than
// they declare, as a reader: the response stream of the transport contract.
func shortFetch() func(string, map[string]any) (map[string]any, error) {
	return func(fullurl string, def map[string]any) (map[string]any, error) {
		method, _ := def["method"].(string)
		body, err := requestBody(def)
		if nil != err {
			return nil, err
		}
		req, err := http.NewRequest(method, fullurl, bytes.NewReader(body))
		if nil != err {
			return nil, err
		}
		if headers, ok := def["headers"].(map[string]any); ok {
			for k, v := range headers {
				req.Header.Set(k, fmt.Sprint(v))
			}
		}
		res, err := http.DefaultClient.Do(req)
		if nil != err {
			return nil, err
		}
		defer res.Body.Close()
		all, _ := io.ReadAll(res.Body)
		headers := map[string]any{}
		for k, v := range res.Header {
			headers[strings.ToLower(k)] = strings.Join(v, ", ")
		}
		return map[string]any{
			"status": res.StatusCode, "statusText": res.Status, "headers": headers,
			"stream": bytes.NewReader(all[:len(all)-1]),
		}, nil
	}
}

func label(s slot) string {
	out := s.entity + "." + s.op
	if "" != s.slot {
		out += ":" + s.slot
	}
	return out
}

func bg() context.Context {
	return context.Background()
}

func readCases(s slot) []kase {
	u := pointURL(s.point)
	out := []kase{}
	add := func(name string, run func(t *testing.T, net *listener)) {
		out = append(out, kase{label(s) + ": " + name, run})
	}

	add("Bytes() reads the whole file, verified", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		got, err := h.Bytes(bg(), nil, nil)
		if nil != err {
			t.Fatal(err)
		}
		if !bytes.Equal(got, net.file(u)) {
			t.Fatal("the bytes differ")
		}
		info := infoOf(t, h)
		digest, _ := info["digest"].(map[string]any)
		if float64(size) != info["size"] || etag != info["etag"] || "take.bin" != info["name"] ||
			has["digest"] != digest["verified"] {
			t.Fatalf("info %v", info)
		}
		if "identity" != net.arrived()[0].headers.Get("Accept-Encoding") {
			t.Fatal("no accept-encoding: identity")
		}
	})

	add("Bytes() reads a range { start, length }", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		got, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": 10, "length": 5}}, nil)
		if nil != err || !bytes.Equal(got, net.file(u)[10:15]) {
			t.Fatalf("%v %v", got, err)
		}
		if "bytes=10-14" != net.arrived()[0].headers.Get("Range") {
			t.Fatal("range header " + net.arrived()[0].headers.Get("Range"))
		}
		rng, _ := infoOf(t, h)["range"].(map[string]any)
		if float64(10) != rng["start"] || float64(14) != rng["end"] || float64(size) != rng["total"] {
			t.Fatalf("range info %v", rng)
		}
	})

	add("Bytes() reads a range { last }", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		got, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"last": 4}}, nil)
		if nil != err || !bytes.Equal(got, net.file(u)[size-4:]) {
			t.Fatalf("%v %v", got, err)
		}
	})

	add("a range the server ignores is refused, unless taken whole", func(t *testing.T, net *listener) {
		net.setFault("norange", "")
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": 0, "length": 4}}, nil)
		refused(t, err, "binary_range_ignored")
		whole, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": 0, "length": 4},
			"acceptWhole": true}, nil)
		if nil != err || size != len(whole) {
			t.Fatalf("%d %v", len(whole), err)
		}
	})

	add("a 206 for another range is refused", func(t *testing.T, net *listener) {
		net.setFault("badrange", "")
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": 0, "length": 4}}, nil)
		refused(t, err, "binary_truncated")
	})

	add("an invalid range is refused before any request", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": -1, "length": 4}}, nil)
		refused(t, err, "binary_range_invalid")
		if 0 != len(net.arrived()) {
			t.Fatal("a request was sent")
		}
	})

	add("an undeclared media type is refused", func(t *testing.T, net *listener) {
		net.setFault("wrongtype", "")
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_type_unexpected")
	})

	add("a compressed answer is refused", func(t *testing.T, net *listener) {
		net.setFault("gzip", "")
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_type_unexpected")
	})

	add("fewer bytes than declared is a failed transfer", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, map[string]any{
			"system": map[string]any{"fetch": shortFetch()}}), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_truncated")
	})

	add("past limit.buffer is refused in memory", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, map[string]any{"limit": map[string]any{"buffer": 100}}), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_too_large")
	})

	add("past limit.buffer with no declared length is refused as it arrives", func(t *testing.T, net *listener) {
		net.setFault("chunked", "")
		_, h := handleOf(t, newClient(t, net.base, nil, map[string]any{"limit": map[string]any{"buffer": 100}}), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_too_large")
	})

	add("a digest that does not match fails closed", func(t *testing.T, net *listener) {
		net.setFault("corrupt", "")
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), nil, nil)
		if has["digest"] {
			refused(t, err, "binary_digest_mismatch")
		} else {
			digest, _ := infoOf(t, h)["digest"].(map[string]any)
			if nil != err || false != digest["verified"] {
				t.Fatalf("%v %v", err, infoOf(t, h))
			}
		}
	})

	add("a SHA-512 Content-Digest is verified", func(t *testing.T, net *listener) {
		net.setFault("sha512", "")
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		if _, err := h.Bytes(bg(), nil, nil); nil != err {
			t.Fatal(err)
		}
		digest, _ := infoOf(t, h)["digest"].(map[string]any)
		if "sha-512" != digest["algorithm"] || has["digest"] != digest["verified"] {
			t.Fatalf("digest %v", digest)
		}
	})

	add("digest.required refuses a file with no digest", func(t *testing.T, net *listener) {
		net.setFault("nodigest", "")
		_, h := handleOf(t, newClient(t, net.base, map[string]any{"digest": map[string]any{"required": true}}, nil), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_digest_required")
	})

	add("read: false refuses before any request", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, map[string]any{"read": false}, nil), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_denied")
		if has["fs"] {
			dir := tmpdir(t)
			os.WriteFile(filepath.Join(dir, "kept.bin"), []byte("mine"), 0o600)
			_, err := h.Save(bg(), filepath.Join(dir, "kept.bin"), nil, nil)
			refused(t, err, "binary_denied")
		}
		if 0 != len(net.arrived()) {
			t.Fatal("a request was sent")
		}
	})

	add("progress reports the count, and once at the end", func(t *testing.T, net *listener) {
		seen := []map[string]any{}
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		_, err := h.Bytes(bg(), nil, map[string]any{"progress": func(p map[string]any) { seen = append(seen, p) }})
		if nil != err || 0 == len(seen) {
			t.Fatalf("%v %d", err, len(seen))
		}
		last := seen[len(seen)-1]
		if fmt.Sprint(last) != fmt.Sprint(map[string]any{"slot": s.slot, "direction": "read",
			"count": int64(size), "total": int64(size), "attempt": 1, "restarted": false}) {
			t.Fatalf("last progress %v", last)
		}
	})

	if has["stream"] {
		add("Stream() yields the file a chunk at a time", func(t *testing.T, net *listener) {
			_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			reader, err := h.Stream(bg(), nil, nil)
			if nil != err {
				t.Fatal(err)
			}
			got, err := io.ReadAll(reader)
			if nil != err || !bytes.Equal(got, net.file(u)) {
				t.Fatalf("%d %v", len(got), err)
			}
			if float64(size) != reader.Info()["size"] {
				t.Fatalf("info %v", reader.Info())
			}
			reader.Close()
		})

		add("Stream() fails on its last read when bytes are missing", func(t *testing.T, net *listener) {
			_, h := handleOf(t, newClient(t, net.base, nil, map[string]any{
				"system": map[string]any{"fetch": shortFetch()}}), s)
			reader, err := h.Stream(bg(), nil, nil)
			if nil != err {
				t.Fatal(err)
			}
			_, err = io.ReadAll(reader)
			refused(t, err, "binary_truncated")
		})

		add("Pipe() writes into a callback and an io.Writer", func(t *testing.T, net *listener) {
			ent, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			var got bytes.Buffer
			back, err := h.Pipe(bg(), func(chunk []byte) error { got.Write(chunk); return nil }, nil, nil)
			if nil != err || back != ent || !bytes.Equal(got.Bytes(), net.file(u)) {
				t.Fatalf("%v", err)
			}
			var written bytes.Buffer
			if _, err := h.Pipe(bg(), &written, nil, nil); nil != err || !bytes.Equal(written.Bytes(), net.file(u)) {
				t.Fatalf("%v", err)
			}
		})
	} else {
		add("Stream() and Pipe() name the stream plugin", func(t *testing.T, net *listener) {
			_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			_, serr := h.Stream(bg(), nil, nil)
			_, perr := h.Pipe(bg(), func([]byte) error { return nil }, nil, nil)
			for _, err := range []error{serr, perr} {
				refused(t, err, "binary_feature_inactive")
				if !strings.Contains(err.Error(), "stream plugin") {
					t.Fatal(err.Error())
				}
			}
		})
	}

	if has["fs"] {
		add("Save() writes the file whole, owner-only, and never over one", func(t *testing.T, net *listener) {
			dir := tmpdir(t)
			file := filepath.Join(dir, "out.bin")
			ent, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			back, err := h.Save(bg(), file, nil, nil)
			if nil != err || back != ent {
				t.Fatal(err)
			}
			got, _ := os.ReadFile(file)
			if !bytes.Equal(got, net.file(u)) {
				t.Fatal("the file differs")
			}
			if stat, _ := os.Stat(file); "windows" != runtime.GOOS && 0o600 != stat.Mode().Perm() {
				t.Fatalf("mode %v", stat.Mode())
			}
			os.WriteFile(file, []byte("mine"), 0o600)
			net.mu.Lock()
			net.arrivals = nil
			net.mu.Unlock()
			_, err = h.Save(bg(), file, nil, nil)
			refused(t, err, "binary_exists")
			if kept, _ := os.ReadFile(file); "mine" != string(kept) || 0 != len(net.arrived()) {
				t.Fatal("an existing file was not refused before any request")
			}
			if _, err := h.Save(bg(), file, map[string]any{"overwrite": true}, nil); nil != err {
				t.Fatal(err)
			}
			got, _ = os.ReadFile(file)
			if !bytes.Equal(got, net.file(u)) {
				t.Fatal("overwrite did not replace the file")
			}
			if names := entries(t, dir); 1 != len(names) {
				t.Fatalf("left %v", names)
			}
		})

		for _, long := range []struct{ name, base string }{
			{"Save() takes a 255-byte name, its partial cut to fit", strings.Repeat("a", 251) + ".bin"},
			{"Save() takes a 255-byte name of multi-byte characters, its partial cut between them", strings.Repeat("\u20ac", 85)},
		} {
			base := long.base
			add(long.name, func(t *testing.T, net *listener) {
				dir := tmpdir(t)
				file := filepath.Join(dir, base)
				if err := os.WriteFile(file, nil, 0o600); nil != err {
					t.Skip("the temporary directory cannot hold a 255-byte name")
				}
				os.Remove(file)
				_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
				if _, err := h.Save(bg(), file, nil, nil); nil != err {
					t.Fatal(err)
				}
				if got, _ := os.ReadFile(file); !bytes.Equal(got, net.file(u)) {
					t.Fatal("the file differs")
				}
				if names := entries(t, dir); 1 != len(names) || base != names[0] {
					t.Fatalf("left %v", names)
				}
			})
		}

		add("Save() never writes through a link", func(t *testing.T, net *listener) {
			dir := tmpdir(t)
			aim := filepath.Join(dir, "aim.txt")
			os.WriteFile(aim, []byte("kept"), 0o600)
			link := filepath.Join(dir, "link.bin")
			if err := os.Symlink(aim, link); nil != err {
				return
			}
			_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			_, err := h.Save(bg(), link, map[string]any{"overwrite": true}, nil)
			refused(t, err, "binary_path_refused")
			if kept, _ := os.ReadFile(aim); "kept" != string(kept) || 0 != len(net.arrived()) {
				t.Fatal("the link was written through, or a request was sent")
			}
		})

		add("a failed Save() leaves no partial file", func(t *testing.T, net *listener) {
			dir := tmpdir(t)
			_, h := handleOf(t, newClient(t, net.base, nil, map[string]any{
				"system": map[string]any{"fetch": shortFetch()}}), s)
			_, err := h.Save(bg(), filepath.Join(dir, "x.bin"), nil, nil)
			refused(t, err, "binary_truncated")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("an undeclared length past size.max fails, and leaves no partial file", func(t *testing.T, net *listener) {
			net.setFault("chunked", "")
			dir := tmpdir(t)
			_, h := handleOf(t, newClient(t, net.base, map[string]any{"size": map[string]any{"max": 100}}, nil), s)
			_, err := h.Save(bg(), filepath.Join(dir, "x.bin"), nil, nil)
			refused(t, err, "binary_too_large")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("a cancelled Save() leaves no partial file", func(t *testing.T, net *listener) {
			net.setFault("stall", "")
			dir := tmpdir(t)
			gctx, cancel := context.WithCancel(bg())
			defer cancel()
			_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			_, err := h.Save(gctx, filepath.Join(dir, "x.bin"), nil,
				map[string]any{"progress": func(map[string]any) { cancel() }})
			refused(t, err, "request_aborted")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		for _, pair := range [][2]string{
			{"../../etc/passwd", "passwd"}, {"/abs/x.wav", "x.wav"}, {`C:\dir\y.wav`, "y.wav"},
			{"CON.wav", "_CON.wav"}, {"a\x01b\r\n.wav", "ab.wav"}, {"..", ""},
		} {
			given, expected := pair[0], pair[1]
			add("SaveInto() makes the name "+strconv.Quote(given)+" safe", func(t *testing.T, net *listener) {
				net.setFault("", given)
				dir := tmpdir(t)
				_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
				if "" == expected {
					_, err := h.SaveInto(bg(), dir, nil, nil)
					refused(t, err, "binary_path_refused")
					if _, err := h.SaveInto(bg(), dir, map[string]any{"name": "mine.bin"}, nil); nil != err {
						t.Fatal(err)
					}
					if names := entries(t, dir); 1 != len(names) || "mine.bin" != names[0] {
						t.Fatalf("saved %v", names)
					}
					return
				}
				if _, err := h.SaveInto(bg(), dir, nil, nil); nil != err {
					t.Fatal(err)
				}
				if names := entries(t, dir); 1 != len(names) || expected != names[0] {
					t.Fatalf("saved %v", names)
				}
				got, _ := os.ReadFile(filepath.Join(dir, expected))
				if !bytes.Equal(got, net.file(u)) {
					t.Fatal("the file differs")
				}
			})
		}
	} else {
		add("Save() and SaveInto() name the fs plugin", func(t *testing.T, net *listener) {
			_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			_, serr := h.Save(bg(), "x", nil, nil)
			_, ierr := h.SaveInto(bg(), ".", nil, nil)
			for _, err := range []error{serr, ierr} {
				refused(t, err, "binary_feature_inactive")
				if !strings.Contains(err.Error(), "fs plugin") {
					t.Fatal(err.Error())
				}
			}
		})
	}

	return out
}

func writeCases(s slot) []kase {
	out := []kase{}
	add := func(name string, run func(t *testing.T, net *listener)) {
		out = append(out, kase{label(s) + ": " + name, run})
	}
	content := []byte("RIFF\x00\xff" + label(s) + "\r\n--")

	add("Info() outlives a collection, and a finished transfer's record is not retained", func(t *testing.T, net *listener) {
		// Go keeps a stopped timer in its P's heap while live ones stand either
		// side of it, so a limit that held the record would keep it.
		defer runtime.GOMAXPROCS(runtime.GOMAXPROCS(1))
		live := func(due time.Duration) {
			for i := 0; i < 64; i++ {
				timer := time.AfterFunc(due, func() {})
				t.Cleanup(func() { timer.Stop() })
			}
		}
		live(30 * time.Second)
		var collected func() bool
		answer := func(_ string, def map[string]any) (map[string]any, error) {
			live(time.Hour)
			if transfer, ok := def["transfer"].(*core.Transfer); ok {
				collected = watchCollected(transfer)
			}
			return map[string]any{"status": 200, "statusText": "OK",
				"headers": map[string]any{"etag": `"v9"`, "content-type": "application/json"},
				"json":    func() any { return map[string]any{"id": "p1"} }, "body": `{"id":"p1"}`}, nil
		}
		client := newClient(t, net.base, map[string]any{"connect": 60000, "idle": 60000},
			map[string]any{"system": map[string]any{"fetch": answer}})
		_, h := handleOf(t, client, s)
		if _, err := h.Put(bg(), client.Binary.Bytes(content, nil), nil, nil); nil != err {
			t.Fatal(err)
		}
		for i := 0; i < 20 && nil != collected && !collected(); i++ {
			runtime.GC()
			time.Sleep(5 * time.Millisecond)
		}
		if `"v9"` != infoOf(t, h)["etag"] {
			t.Fatalf("info after a collection %v", infoOf(t, h))
		}
		if nil != collected && !collected() {
			t.Fatal("the transfer record is still retained")
		}
	})

	add("Put() sends bytes and answers the entity", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, nil, nil)
		ent, h := handleOf(t, client, s)
		back, err := h.Put(bg(), client.Binary.Bytes(content, nil), nil, nil)
		if nil != err || back != ent {
			t.Fatal(err)
		}
		if !bytes.Equal(net.arrived()[0].body, content) || `"v2"` != infoOf(t, h)["etag"] {
			t.Fatalf("arrived %q, info %v", net.arrived()[0].body, infoOf(t, h))
		}
	})

	add("a string is content, never a path", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		if _, err := h.Put(bg(), "/etc/passwd", nil, nil); nil != err {
			t.Fatal(err)
		}
		if "/etc/passwd" != string(net.arrived()[0].body) {
			t.Fatalf("arrived %q", net.arrived()[0].body)
		}
	})

	add("Put() is conditional", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, nil, nil)
		_, h := handleOf(t, client, s)
		_, err := h.Put(bg(), client.Binary.Bytes(content, nil), map[string]any{"ifMatch": `"other"`}, nil)
		if perr, ok := err.(*sdk.ProjectNameError); !ok || 412 != perr.Status {
			t.Fatalf("expected a 412, got %v", err)
		}
		if _, err := h.Put(bg(), client.Binary.Bytes(content, nil), map[string]any{"ifMatch": etag}, nil); nil != err {
			t.Fatal(err)
		}
		if etag != net.arrived()[1].headers.Get("If-Match") {
			t.Fatal("no if-match")
		}
		_, err = h.Put(bg(), client.Binary.Bytes(content, nil), map[string]any{"ifNoneMatch": "*"}, nil)
		if perr, ok := err.(*sdk.ProjectNameError); !ok || 412 != perr.Status {
			t.Fatalf("expected a 412, got %v", err)
		}
	})

	add("write: false refuses before any request, by handle and by operation", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, map[string]any{"write": false}, nil)
		ent, h := handleOf(t, client, s)
		_, err := h.Put(bg(), client.Binary.Bytes(content, nil), nil, nil)
		refused(t, err, "binary_denied")
		args := callArgs(s)
		args["$body"] = client.Binary.Bytes(content, nil)
		_, err = core.RunBinaryOp(ent, s.op, args, nil)
		refused(t, err, "binary_denied")
		if 0 != len(net.arrived()) {
			t.Fatal("a request was sent")
		}
	})

	if has["digest"] {
		add("Put() sends a digest of the content", func(t *testing.T, net *listener) {
			client := newClient(t, net.base, nil, nil)
			_, h := handleOf(t, client, s)
			if _, err := h.Put(bg(), client.Binary.Bytes(content, nil), map[string]any{"digest": "sha-256"}, nil); nil != err {
				t.Fatal(err)
			}
			if sha("sha-256", content) != net.arrived()[0].headers.Get("Repr-Digest") {
				t.Fatal("repr-digest " + net.arrived()[0].headers.Get("Repr-Digest"))
			}
		})
	}

	if has["fs"] {
		add("Put() streams a file named in code", func(t *testing.T, net *listener) {
			file := filepath.Join(tmpdir(t), "up.bin")
			os.WriteFile(file, content, 0o600)
			client := newClient(t, net.base, nil, nil)
			_, h := handleOf(t, client, s)
			src, err := client.Binary.Path(file, nil)
			if nil != err {
				t.Fatal(err)
			}
			seen := []map[string]any{}
			if _, err := h.Put(bg(), src, nil, map[string]any{"progress": func(p map[string]any) { seen = append(seen, p) }}); nil != err {
				t.Fatal(err)
			}
			arrived := net.arrived()[0]
			if !bytes.Equal(arrived.body, content) || strconv.Itoa(len(content)) != arrived.headers.Get("Content-Length") {
				t.Fatalf("arrived %q with %v", arrived.body, arrived.headers)
			}
			if int64(len(content)) != seen[len(seen)-1]["count"] {
				t.Fatalf("last progress %v", seen[len(seen)-1])
			}
		})

		add("a file upload is marked a transfer, with a reopen for another attempt", func(t *testing.T, net *listener) {
			file := filepath.Join(tmpdir(t), "again.bin")
			os.WriteFile(file, content, 0o600)
			seen := &recording{}
			client := newClient(t, net.base, nil, map[string]any{"system": map[string]any{"fetch": seen.fetch}})
			_, h := handleOf(t, client, s)
			src, err := client.Binary.Path(file, nil)
			if nil != err {
				t.Fatal(err)
			}
			if _, err := h.Put(bg(), src, nil, nil); nil != err {
				t.Fatal(err)
			}
			transfer, _ := seen.defs[0]["transfer"].(*core.Transfer)
			reopen, _ := seen.defs[0]["reopen"].(func() io.Reader)
			if nil == transfer || "write" != transfer.Direction || nil == reopen {
				t.Fatalf("the transport saw %v and reopen %v", transfer, nil != reopen)
			}
			again, _ := io.ReadAll(reopen())
			if !bytes.Equal(again, content) {
				t.Fatalf("reopen gave %q", again)
			}
		})

		add("a failed upload of a file carries neither its bytes nor its path", func(t *testing.T, net *listener) {
			file := filepath.Join(tmpdir(t), "secret-name.bin")
			os.WriteFile(file, content, 0o600)
			client := newClient(t, net.base, nil, nil)
			_, h := handleOf(t, client, s)
			src, err := client.Binary.Path(file, nil)
			if nil != err {
				t.Fatal(err)
			}
			_, err = h.Put(bg(), src, map[string]any{"ifMatch": `"other"`}, nil)
			if nil == err {
				t.Fatal("expected a refusal")
			}
			raw, _ := json.Marshal(err)
			text := string(raw) + err.Error() + fmt.Sprintf("%v", err)
			if strings.Contains(text, label(s)) || strings.Contains(text, "secret-name") {
				t.Fatal(text)
			}
		})
	} else {
		add("Binary.Path() names the fs plugin", func(t *testing.T, net *listener) {
			_, err := newClient(t, net.base, nil, nil).Binary.Path("x", nil)
			refused(t, err, "binary_feature_inactive")
			if !strings.Contains(err.Error(), "fs plugin") {
				t.Fatal(err.Error())
			}
		})
	}

	if has["stream"] {
		add("Put() streams a source once, and refuses it spent", func(t *testing.T, net *listener) {
			client := newClient(t, net.base, nil, nil)
			_, h := handleOf(t, client, s)
			src, err := client.Binary.Stream(io.MultiReader(bytes.NewReader(content[:3]),
				bytes.NewReader(content[3:])), nil)
			if nil != err {
				t.Fatal(err)
			}
			if _, err := h.Put(bg(), src, nil, nil); nil != err {
				t.Fatal(err)
			}
			if !bytes.Equal(net.arrived()[0].body, content) {
				t.Fatalf("arrived %q", net.arrived()[0].body)
			}
			_, err = h.Put(bg(), src, nil, nil)
			refused(t, err, "binary_source_spent")
		})

		add("a streamed upload is marked a transfer, with no reopen", func(t *testing.T, net *listener) {
			seen := &recording{}
			client := newClient(t, net.base, nil, map[string]any{"system": map[string]any{"fetch": seen.fetch}})
			_, h := handleOf(t, client, s)
			src, err := client.Binary.Stream(bytes.NewReader(content), nil)
			if nil != err {
				t.Fatal(err)
			}
			if _, err := h.Put(bg(), src, nil, nil); nil != err {
				t.Fatal(err)
			}
			transfer, _ := seen.defs[0]["transfer"].(*core.Transfer)
			if nil == transfer || "write" != transfer.Direction || s.slot != transfer.Slot {
				t.Fatalf("the transport saw %v", transfer)
			}
			if _, has := seen.defs[0]["reopen"]; has {
				t.Fatal("a stream was given a reopen")
			}
		})

		add("a stream source past limit.buffer still moves, unbuffered", func(t *testing.T, net *listener) {
			client := newClient(t, net.base, nil, map[string]any{"limit": map[string]any{"buffer": 1024}})
			_, h := handleOf(t, client, s)
			parts := []io.Reader{}
			for i := 0; i < 64; i++ {
				parts = append(parts, bytes.NewReader(bytes.Repeat([]byte{byte(i)}, 512)))
			}
			src, err := client.Binary.Stream(io.MultiReader(parts...), nil)
			if nil != err {
				t.Fatal(err)
			}
			if _, err := h.Put(bg(), src, nil, nil); nil != err {
				t.Fatal(err)
			}
			body := net.arrived()[0].body
			if 64*512 != len(body) || 63 != body[len(body)-1] {
				t.Fatalf("arrived %d bytes", len(body))
			}
		})

		add("a source that fails mid-send under its transfer limits reports its own error", func(t *testing.T, net *listener) {
			client := newClient(t, net.base, map[string]any{"idle": 5000, "connect": 5000}, nil)
			_, h := handleOf(t, client, s)
			src, err := client.Binary.Stream(io.MultiReader(bytes.NewReader(make([]byte, 65536)),
				&brokenReader{}), nil)
			if nil != err {
				t.Fatal(err)
			}
			_, err = h.Put(bg(), src, nil, nil)
			refused(t, err, "binary_source_refused")
			if raw, _ := json.Marshal(err); strings.Contains(err.Error()+string(raw), "the source broke mid-send") {
				t.Fatalf("the source's own text was repeated: %v", err)
			}
		})
	} else {
		add("Binary.Stream() names the stream plugin", func(t *testing.T, net *listener) {
			_, err := newClient(t, net.base, nil, nil).Binary.Stream(bytes.NewReader(nil), nil)
			refused(t, err, "binary_feature_inactive")
			if !strings.Contains(err.Error(), "stream plugin") {
				t.Fatal(err.Error())
			}
		})
	}

	return out
}

// The first binary field of a multipart endpoint.
func binaryField(s slot) string {
	rb, _ := s.point["body"].(map[string]any)
	fields, _ := rb["fields"].([]any)
	for _, f := range fields {
		if fm, _ := f.(map[string]any); true == fm["binary"] {
			name, _ := fm["name"].(string)
			return name
		}
	}
	return ""
}

const mark = "MADE-BODY-q7w8"

// What a read that sends data is given for its body: a value for its file or its
// first part, its bytes or text, or a name of JSON, each holding the mark. Nothing
// where the suite has no value.
func marked(t *testing.T, client *sdk.ProjectNameSDK, s slot) map[string]any {
	t.Helper()
	return carrying(t, client, s, mark)
}

func carrying(t *testing.T, client *sdk.ProjectNameSDK, s slot, content string) map[string]any {
	t.Helper()
	body, _ := s.point["body"].(map[string]any)
	switch body["kind"] {
	case "multipart", "form":
		fields, _ := body["fields"].([]any)
		if 0 == len(fields) {
			return map[string]any{}
		}
		field, _ := fields[max(0, slices.IndexFunc(fields, func(one any) bool {
			return true == vsGet(one, "binary")
		}))].(map[string]any)
		var value any = content
		if true == field["binary"] {
			value = client.Binary.Bytes([]byte(content), map[string]any{"name": "part.bin"})
			if has["fs"] {
				file := filepath.Join(tmpdir(t), "part.bin")
				os.WriteFile(file, []byte(content), 0o600)
				src, err := client.Binary.Path(file, nil)
				if nil != err {
					t.Fatal(err)
				}
				value = src
			}
		}
		if true == field["list"] {
			value = []any{value}
		}
		return map[string]any{fmt.Sprint(field["name"]): value}
	case "raw":
		if rawBinary(body) {
			return map[string]any{"$body": client.Binary.Bytes([]byte(content), nil)}
		}
		return map[string]any{"$body": content}
	case "none":
		return map[string]any{}
	}
	if "remove" == s.op || "`reqdata`" != vsGet(s.point, "transform", "req") {
		return map[string]any{}
	}
	return map[string]any{"binary_note": content}
}

// A slot that no load reads: the call sends what the entity's match holds, and its
// file comes back in one piece.
func madeCases(s slot) []kase {
	u := pointURL(s.point)
	body, _ := s.point["body"].(map[string]any)
	out := []kase{}
	add := func(name string, run func(t *testing.T, net *listener)) {
		out = append(out, kase{label(s) + ": " + name, run})
	}
	shown := func(ent sdk.ProjectNameEntityBase) string {
		text, _ := json.Marshal([]any{ent.Data(), ent.Match()})
		return string(text)
	}

	add("Bytes() sends what the match holds, and leaves the entity as it was", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, nil, nil)
		ent, h := handleOf(t, client, s)
		args, given := slotArgs(s.point), marked(t, client, s)
		ent.Match(merged(heldBy(s), namedArgs(args), given))
		before := shown(ent)
		for sent := 0; sent < 2; sent++ {
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || !bytes.Equal(got, net.file(u)) {
				t.Fatalf("%d bytes, %v", len(got), err)
			}
			at := net.arrived()[sent]
			if s.point["method"] != any(at.method) || u != at.url || "" != at.headers.Get("Range") {
				t.Fatalf("asked %s %s with range %q", at.method, at.url, at.headers.Get("Range"))
			}
			if carried := carried(at.to, at.def(), args); !slices.Equal(expected(args), carried) {
				t.Fatalf("the request carried %v, not %v", carried, expected(args))
			}
			if bytes.Contains(at.body, []byte(mark)) != (0 < len(given)) {
				t.Fatalf("body %q", at.body)
			}
			if "multipart" == body["kind"] && "" != binaryField(s) &&
				(!bytes.Contains(at.body, []byte(`filename="part.bin"`)) || strings.Contains(before, mark)) {
				t.Fatalf("body %q, the entity shows %s", at.body, before)
			}
		}
		if before != shown(ent) {
			t.Fatalf("the entity was %s, and is %s", before, shown(ent))
		}
		info := infoOf(t, h)
		digest, _ := info["digest"].(map[string]any)
		if float64(size) != info["size"] || `"v2"` != info["etag"] || "take.bin" != info["name"] ||
			has["digest"] != digest["verified"] {
			t.Fatalf("info %v", info)
		}

		if rawBinary(body) {
			back, err := h.Put(bg(), client.Binary.Bytes([]byte(mark), nil), nil, nil)
			if nil != err || back != ent || mark != string(net.arrived()[2].body) {
				t.Fatalf("Put() sent %q, %v", net.arrived()[2].body, err)
			}
		}
	})

	add("args go out with one call, over what the match holds", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, nil, nil)
		ent, h := handleOf(t, client, s)
		args, match := marked(t, client, s), heldBy(s)
		for name := range args {
			match[name] = "held-u3"
		}
		ent.Match(match)
		for i, opts := range []map[string]any{{"args": args}, nil} {
			if _, err := h.Bytes(bg(), opts, nil); nil != err {
				t.Fatal(err)
			}
			if sent := net.arrived()[i].body; bytes.Contains(sent, []byte(mark)) != (nil != opts && 0 < len(args)) {
				t.Fatalf("with %v it sent %q", opts, sent)
			}
		}
		ent.Match(map[string]any{})
		if _, err := h.Bytes(bg(), map[string]any{"args": heldBy(s)}, nil); nil != err {
			t.Fatal(err)
		}
		if kept, _ := ent.Match().(map[string]any); 0 != len(kept) {
			t.Fatalf("the match took %v", kept)
		}
		for _, bad := range []any{"held-u3", []any{1}, 7} {
			_, err := h.Bytes(bg(), map[string]any{"args": bad}, nil)
			refused(t, err, "request_args_invalid")
		}
		if 3 != len(net.arrived()) {
			t.Fatalf("%d requests were sent", len(net.arrived()))
		}
	})

	add("what it sends goes to the server its operation declares", func(t *testing.T, net *listener) {
		servers, had := s.point["servers"]
		s.point["servers"] = []any{map[string]any{"url": net.base}}
		defer func() {
			delete(s.point, "servers")
			if had {
				s.point["servers"] = servers
			}
		}()
		client := newClient(t, "", nil, nil)
		ent, h := handleOf(t, client, s)
		ent.Match(merged(heldBy(s), marked(t, client, s)))
		got, err := h.Bytes(bg(), nil, nil)
		if nil != err || !bytes.Equal(got, net.file(u)) || 1 != len(net.arrived()) {
			t.Fatalf("%d bytes by %d request(s), %v", len(got), len(net.arrived()), err)
		}
	})

	add("a range, a resume token and a partial file to keep are refused before any request", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		for _, one := range []struct {
			opts map[string]any
			code string
		}{
			{map[string]any{"range": map[string]any{"start": 0, "length": 4}}, "binary_range_invalid"},
			{map[string]any{"resume": map[string]any{}}, "binary_resume_invalid"},
			{map[string]any{"keepPartial": true}, "binary_resume_invalid"},
		} {
			_, err := h.Bytes(bg(), one.opts, nil)
			refused(t, err, one.code)
			if !strings.Contains(err.Error(), `"`+s.op+`" reads the file in one piece`) {
				t.Fatal(err)
			}
		}
		if 0 != len(net.arrived()) {
			t.Fatal("a request was sent")
		}
	})

	add("a download that breaks is asked for once, and leaves nothing", func(t *testing.T, net *listener) {
		dir := tmpdir(t)
		_, h := handleOf(t, newClient(t, net.base, nil, map[string]any{
			"system": map[string]any{"fetch": shortFetch()}}), s)
		var err error
		if has["fs"] {
			_, err = h.Save(bg(), filepath.Join(dir, "x.bin"), nil, nil)
		} else {
			_, err = h.Bytes(bg(), nil, nil)
		}
		refused(t, err, "binary_truncated")
		if token := err.(*sdk.ProjectNameError).Resume; nil != token || 1 != len(net.arrived()) || 0 != len(entries(t, dir)) {
			t.Fatalf("token %v, %d request(s), left %v", token, len(net.arrived()), entries(t, dir))
		}
	})

	add("progress counts the file that comes, not the body that goes out", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, nil, nil)
		ent, h := handleOf(t, client, s)
		ent.Match(merged(heldBy(s), marked(t, client, s)))
		var last map[string]any
		_, err := h.Bytes(bg(), nil, map[string]any{"progress": func(p map[string]any) { last = p }})
		if nil != err || fmt.Sprint(last) != fmt.Sprint(map[string]any{"slot": s.slot, "direction": "read",
			"count": int64(size), "total": int64(size), "attempt": 1, "restarted": false}) {
			t.Fatalf("%v, last progress %v", err, last)
		}
	})

	add("ifMatch and ifNoneMatch go out as headers", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, nil, nil), s)
		for _, opts := range []map[string]any{{"ifMatch": `"other"`}, {"ifNoneMatch": "*"}} {
			_, err := h.Bytes(bg(), opts, nil)
			if perr, ok := err.(*sdk.ProjectNameError); !ok || 412 != perr.Status {
				t.Fatalf("expected a 412, got %v", err)
			}
		}
		if _, err := h.Bytes(bg(), map[string]any{"ifMatch": etag}, nil); nil != err {
			t.Fatal(err)
		}
		if etag != net.arrived()[2].headers.Get("If-Match") {
			t.Fatal("no if-match")
		}
	})

	if fields, _ := body["fields"].([]any); "raw" == body["kind"] || ("multipart" == body["kind"] && 0 < len(fields)) {
		add("an answer that starts before its request has ended cuts neither, and a source that fails then says why", func(t *testing.T, _ *listener) {
			content := strings.Repeat(mark, 500000)
			var got atomic.Int64
			early := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				wire := http.NewResponseController(w)
				wire.EnableFullDuplex()
				w.Header().Set("Content-Type", mediaOf(s))
				io.WriteString(w, "first ")
				wire.Flush()
				n, _ := io.Copy(io.Discard, r.Body)
				got.Store(n)
				io.WriteString(w, "last")
			}))
			defer early.Close()
			client := newClient(t, early.URL, nil, nil)
			ent, h := handleOf(t, client, s)
			ent.Match(merged(heldBy(s), carrying(t, client, s, content)))
			read, err := h.Bytes(bg(), nil, nil)
			if nil != err || "first last" != string(read) || got.Load() < int64(len(content)) {
				t.Fatalf("%q, %v, and %d bytes came", read, err, got.Load())
			}
			for name, given := range marked(t, client, s) {
				if _, text := given.(string); text || !has["stream"] {
					continue
				}
				var broken any
				broken, err = client.Binary.Stream(io.MultiReader(strings.NewReader(mark),
					&brokenReader{wait: 50 * time.Millisecond}), map[string]any{"size": len(content)})
				if nil != err {
					t.Fatal(err)
				}
				if _, list := given.([]any); list {
					broken = []any{broken}
				}
				ent.Match(merged(heldBy(s), map[string]any{name: broken}))
				_, err = h.Bytes(bg(), nil, nil)
				refused(t, err, "binary_source_refused")
			}
		})
	}

	add("read: false refuses before any request", func(t *testing.T, net *listener) {
		_, h := handleOf(t, newClient(t, net.base, map[string]any{"read": false}, nil), s)
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_denied")
		if 0 != len(net.arrived()) {
			t.Fatal("a request was sent")
		}
	})

	if has["stream"] || has["fs"] {
		add("every other way to read gives the same file", func(t *testing.T, net *listener) {
			ent, h := handleOf(t, newClient(t, net.base, nil, nil), s)
			same := func(got []byte, back sdk.ProjectNameEntityBase, err error) {
				t.Helper()
				if nil != err || back != ent || !bytes.Equal(got, net.file(u)) {
					t.Fatalf("%d bytes, %v", len(got), err)
				}
			}
			if has["stream"] {
				reader, err := h.Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				got, err := io.ReadAll(reader)
				same(got, ent, err)
				var into bytes.Buffer
				back, err := h.Pipe(bg(), &into, nil, nil)
				same(into.Bytes(), back, err)
			}
			if has["fs"] {
				dir := tmpdir(t)
				back, err := h.Save(bg(), filepath.Join(dir, "x.bin"), nil, nil)
				saved, _ := os.ReadFile(filepath.Join(dir, "x.bin"))
				same(saved, back, err)
				back, err = h.SaveInto(bg(), dir, nil, nil)
				saved, _ = os.ReadFile(filepath.Join(dir, "take.bin"))
				same(saved, back, err)
			}
		})
	}

	return out
}

func multipartCases(s slot) []kase {
	field := binaryField(s)
	content := []byte("part\x00\xff" + label(s))
	return []kase{{label(s) + ": a multipart body carries its file part", func(t *testing.T, net *listener) {
		client := newClient(t, net.base, nil, nil)
		var src core.BinarySourceBase
		var err error
		switch {
		case has["fs"]:
			file := filepath.Join(tmpdir(t), "part.bin")
			os.WriteFile(file, content, 0o600)
			src, err = client.Binary.Path(file, map[string]any{"type": "application/octet-stream"})
		case has["stream"]:
			src, err = client.Binary.Stream(bytes.NewReader(content), map[string]any{"name": "part.bin"})
		default:
			src = client.Binary.Bytes(content, map[string]any{"name": "part.bin"})
		}
		if nil != err {
			t.Fatal(err)
		}
		args := callArgs(s)
		args[field] = src
		if _, err := core.RunBinaryOp(entityOf(client, s.accessor), s.op, args, nil); nil != err {
			t.Fatal(err)
		}
		body := string(net.arrived()[0].body)
		if !strings.Contains(body, `filename="part.bin"`) || !strings.Contains(body, string(content)) {
			t.Fatalf("body %q", body)
		}
	}}}
}

func (n *listener) serve(w http.ResponseWriter, r *http.Request) {
	body, err := io.ReadAll(r.Body)
	if nil != err {
		// A request its client abandoned mid-body is not an arrival, and may
		// end after the next case has begun.
		return
	}
	u := strings.SplitN(r.URL.String(), "?", 2)[0]
	n.mu.Lock()
	n.arrivals = append(n.arrivals, arrival{method: r.Method, url: u, to: n.base + r.URL.String(),
		headers: r.Header.Clone(), body: body})
	fault, name := n.fault, n.name
	point, version := n.points[u], etag
	made := n.made[r.Method+" "+u]
	n.mu.Unlock()

	if "GET" != r.Method {
		if ifm := r.Header.Get("If-Match"); ("" != ifm && etag != ifm) || "*" == r.Header.Get("If-None-Match") {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(412)
			w.Write([]byte(`{"error":"precondition"}`))
			return
		}
		if nil == made {
			w.Header().Set("Content-Type", "application/json")
			w.Header().Set("Etag", `"v2"`)
			w.WriteHeader(200)
			w.Write([]byte(`{"id":"p1"}`))
			return
		}
		point, version = made, `"v2"`
	}

	file := n.file(u)
	rs, _ := point["response"].(map[string]any)
	media, _ := rs["media"].(string)
	if "" == media {
		media = "application/octet-stream"
	}
	h := w.Header()
	h.Set("Content-Type", media)
	if "wrongtype" == fault {
		h.Set("Content-Type", "text/html")
	}
	h.Set("Etag", version)
	h.Set("Accept-Ranges", "bytes")
	if regexp.MustCompile(`^[\x20-\x7e]*$`).MatchString(name) {
		h.Set("Content-Disposition", `attachment; filename="`+
			strings.NewReplacer(`"`, `\"`, `\`, `\\`).Replace(name)+`"`)
	} else {
		h.Set("Content-Disposition", "attachment; filename*=UTF-8''"+url.PathEscape(name))
	}
	if "nodigest" != fault && "sha512" != fault {
		digested := file
		if "corrupt" == fault {
			digested = []byte("x")
		}
		h.Set("Repr-Digest", sha("sha-256", digested))
	}
	if "sha512" == fault {
		h.Set("Content-Digest", sha("sha-512", file))
	}

	if m := regexp.MustCompile(`^bytes=(\d*)-(\d*)$`).FindStringSubmatch(r.Header.Get("Range")); nil != m && "norange" != fault {
		var start, end int
		if "" == m[1] {
			last, _ := strconv.Atoi(m[2])
			start, end = size-last, size-1
		} else {
			start, _ = strconv.Atoi(m[1])
			end, _ = strconv.Atoi(m[2])
			if end > size-1 {
				end = size - 1
			}
		}
		if "badrange" == fault {
			start, end = start+1, end+1
		}
		part := file[start : end+1]
		h.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		h.Set("Content-Length", strconv.Itoa(len(part)))
		w.WriteHeader(206)
		w.Write(part)
		return
	}

	switch fault {
	case "gzip":
		var zipped bytes.Buffer
		zw := gzip.NewWriter(&zipped)
		zw.Write(file)
		zw.Close()
		h.Set("Content-Encoding", "gzip")
		h.Set("Content-Length", strconv.Itoa(zipped.Len()))
		w.WriteHeader(200)
		w.Write(zipped.Bytes())
		return
	case "chunked":
		w.WriteHeader(200)
		w.Write(file[:1000])
		w.(http.Flusher).Flush()
		w.Write(file[1000:])
		return
	}

	h.Set("Content-Length", strconv.Itoa(len(file)))
	w.WriteHeader(200)
	if "stall" == fault {
		w.Write(file[:1000])
		w.(http.Flusher).Flush()
		<-r.Context().Done()
		return
	}
	w.Write(file)
}

func TestBinary(t *testing.T) {
	skipWithoutSlot(t)
	reads, writes, multiparts := slots()
	made := allSlots().made
	if 0 == len(made) {
		lacking(t, "", noSlotButSessions())
	}
	cases := []kase{}
	for _, s := range reads {
		cases = append(cases, readCases(s)...)
	}
	for _, s := range made {
		cases = append(cases, madeCases(s)...)
	}
	for _, s := range writes {
		cases = append(cases, writeCases(s)...)
	}
	for _, s := range multiparts {
		cases = append(cases, multipartCases(s)...)
	}

	net := &listener{files: map[string][]byte{}, points: map[string]map[string]any{},
		made: map[string]map[string]any{}, name: "take.bin"}
	for _, s := range made {
		net.made[fmt.Sprint(s.point["method"])+" "+pointURL(s.point)] = s.point
	}
	for _, s := range append(append([]slot{}, reads...), writes...) {
		if _, seen := net.points[pointURL(s.point)]; !seen {
			net.points[pointURL(s.point)] = s.point
		}
	}
	server := httptest.NewServer(http.HandlerFunc(net.serve))
	defer server.Close()
	net.base = server.URL

	ran, failed := 0, 0
	defer func() {
		fmt.Printf("binary: ran %d case(s), %d failed\n", ran, failed)
	}()

	t.Run("this SDK has a binary slot to drive", func(t *testing.T) {
		if 0 == len(cases) {
			t.Fatal("no binary slot was found")
		}
	})

	for _, k := range cases {
		k := k
		ok := t.Run(k.name, func(t *testing.T) {
			ran++
			net.mu.Lock()
			net.arrivals = nil
			net.mu.Unlock()
			net.setFault("", "")
			k.run(t, net)
		})
		if !ok {
			failed++
		}
	}
}

// A transport that keeps each fetch definition it is handed, then sends it.
type recording struct {
	mu   sync.Mutex
	defs []map[string]any
}

func (r *recording) fetch(fullurl string, def map[string]any) (map[string]any, error) {
	r.mu.Lock()
	r.defs = append(r.defs, def)
	r.mu.Unlock()
	method, _ := def["method"].(string)
	var body io.Reader
	switch b := def["body"].(type) {
	case []byte:
		body = bytes.NewReader(b)
	case string:
		body = strings.NewReader(b)
	case io.Reader:
		body = b
	}
	req, err := http.NewRequest(method, fullurl, body)
	if nil != err {
		return nil, err
	}
	if headers, ok := def["headers"].(map[string]any); ok {
		for k, v := range headers {
			req.Header.Set(k, fmt.Sprint(v))
			if strings.EqualFold("content-length", k) {
				req.ContentLength, _ = strconv.ParseInt(fmt.Sprint(v), 10, 64)
			}
		}
	}
	res, err := http.DefaultClient.Do(req)
	if nil != err {
		return nil, err
	}
	defer res.Body.Close()
	all, _ := io.ReadAll(res.Body)
	headers := map[string]any{}
	for k, v := range res.Header {
		headers[strings.ToLower(k)] = strings.Join(v, ", ")
	}
	var parsed any
	json.Unmarshal(all, &parsed)
	return map[string]any{"status": res.StatusCode, "statusText": res.Status, "headers": headers,
		"json": func() any { return parsed }, "body": string(all)}, nil
}

type brokenReader struct{ wait time.Duration }

func (b brokenReader) Read([]byte) (int, error) {
	time.Sleep(b.wait)
	return 0, fmt.Errorf("the source broke mid-send")
}

const storeSize = 1000

func storeSeed(s slot) []byte {
	buf := make([]byte, storeSize)
	for i := range buf {
		buf[i] = byte((i*13 + len(s.slot)) & 255)
	}
	return buf
}

// A test client whose slot holds the seed, served as the point declares.
func storeClient(s slot, extra map[string]any) *sdk.ProjectNameSDK {
	rs, _ := s.point["response"].(map[string]any)
	rb, _ := s.point["body"].(map[string]any)
	media, _ := rs["media"].(string)
	if "" == media {
		media, _ = rb["media"].(string)
	}
	if "" == media {
		media = "application/octet-stream"
	}
	seed := map[string]any{"data": storeSeed(s), "type": media}
	for k, v := range extra {
		seed[k] = v
	}
	key := s.slot
	if "" == key {
		key = "$body"
	}
	return sdk.TestSDK(map[string]any{
		"entity": map[string]any{s.entity: map[string]any{"p1": params(s.point)}},
		"binary": map[string]any{s.entity: map[string]any{"p1": map[string]any{key: seed}}},
	}, atPath(map[string]any{"feature": map[string]any{"binary": map[string]any{"active": true}}}))
}

// The records and seeds that the test feature holds, as text: no method answers them.
func recordsOf(client *sdk.ProjectNameSDK) string {
	for _, f := range client.Features {
		if "test" == f.GetName() {
			return fmt.Sprint(reflect.ValueOf(f).Elem().FieldByName("options"))
		}
	}
	return ""
}

// A source that asks for its content as it is first read.
type askedSource struct {
	ask  func() ([]byte, error)
	from io.Reader
}

func (a *askedSource) Read(p []byte) (int, error) {
	if nil == a.from {
		content, err := a.ask()
		if nil != err {
			return 0, err
		}
		a.from = bytes.NewReader(content)
	}
	return a.from.Read(p)
}

// Runs a call on a goroutine of its own, so one that never returns fails its
// case.
func inTime(t *testing.T, call func() error) {
	t.Helper()
	done := make(chan error, 1)
	go func() { done <- call() }()
	select {
	case err := <-done:
		if nil != err {
			t.Fatal(err)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("the call did not return")
	}
}

// The same handle in test mode, against the test feature's byte store: no
// listener, every slot seeded or written through the feature itself.
func TestBinaryStore(t *testing.T) {
	skipWithoutSlot(t)
	reads, writes, parts := slots()
	made := allSlots().made
	if 0 == len(made) {
		lacking(t, "store", noRead())
	}
	reads = append(reads, made...)
	type storeCase struct {
		name string
		run  func(t *testing.T)
	}
	cases := []storeCase{}
	add := func(s slot, name string, run func(t *testing.T)) {
		label := s.slot
		if "" == label {
			label = "(unnamed)"
		}
		cases = append(cases, storeCase{s.entity + ":" + label + ": " + name, run})
	}

	for _, s := range reads {
		s := s
		add(s, "Bytes() reads the seeded slot, verified where it can be", func(t *testing.T) {
			client := storeClient(s, nil)
			_, h := handleOf(t, client, s)
			before := recordsOf(client)
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || !bytes.Equal(got, storeSeed(s)) {
				t.Fatalf("%d %v", len(got), err)
			}
			if "" == before || before != recordsOf(client) {
				t.Fatal("the read changed the records")
			}
			info := infoOf(t, h)
			digest, _ := info["digest"].(map[string]any)
			etagText, _ := info["etag"].(string)
			if float64(storeSize) != info["size"] || 34 != len(etagText) || has["digest"] != digest["verified"] {
				t.Fatalf("info %v", info)
			}
		})

		if "load" == s.op {
			add(s, "Bytes() reads a range of each form", func(t *testing.T) {
				_, h := handleOf(t, storeClient(s, nil), s)
				got, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": 10, "length": 5}}, nil)
				if nil != err || !bytes.Equal(got, storeSeed(s)[10:15]) {
					t.Fatalf("%v %v", got, err)
				}
				rng, _ := infoOf(t, h)["range"].(map[string]any)
				if float64(10) != rng["start"] || float64(14) != rng["end"] || float64(storeSize) != rng["total"] {
					t.Fatalf("range %v", rng)
				}
				got, err = h.Bytes(bg(), map[string]any{"range": map[string]any{"last": 4}}, nil)
				if nil != err || !bytes.Equal(got, storeSeed(s)[storeSize-4:]) {
					t.Fatalf("%v %v", got, err)
				}
			})
		}

		add(s, "ifMatch reads the version named, and refuses another", func(t *testing.T) {
			_, h := handleOf(t, storeClient(s, nil), s)
			if _, err := h.Bytes(bg(), nil, nil); nil != err {
				t.Fatal(err)
			}
			etagText := infoOf(t, h)["etag"]
			got, err := h.Bytes(bg(), map[string]any{"ifMatch": etagText}, nil)
			if nil != err || !bytes.Equal(got, storeSeed(s)) {
				t.Fatalf("%v", err)
			}
			_, err = h.Bytes(bg(), map[string]any{"ifMatch": `"other"`}, nil)
			if perr, ok := err.(*sdk.ProjectNameError); !ok || 412 != perr.Status {
				t.Fatalf("expected a 412, got %v", err)
			}
		})

		add(s, "a seeded digest that does not match fails closed", func(t *testing.T) {
			_, h := handleOf(t, storeClient(s, map[string]any{"digest": sha("sha-256", []byte("not the content"))}), s)
			_, err := h.Bytes(bg(), nil, nil)
			if has["digest"] {
				refused(t, err, "binary_digest_mismatch")
				return
			}
			digest, _ := infoOf(t, h)["digest"].(map[string]any)
			if nil != err || false != digest["verified"] {
				t.Fatalf("%v %v", err, infoOf(t, h))
			}
		})

		if has["stream"] {
			add(s, "Stream() and Pipe() read the slot", func(t *testing.T) {
				_, h := handleOf(t, storeClient(s, nil), s)
				reader, err := h.Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				got, err := io.ReadAll(reader)
				if nil != err || !bytes.Equal(got, storeSeed(s)) {
					t.Fatalf("%v", err)
				}
				var piped bytes.Buffer
				if _, err := h.Pipe(bg(), &piped, nil, nil); nil != err || !bytes.Equal(piped.Bytes(), storeSeed(s)) {
					t.Fatalf("%v", err)
				}
			})
		}

		if has["fs"] {
			add(s, "Save() writes the slot to a file", func(t *testing.T) {
				ent, h := handleOf(t, storeClient(s, nil), s)
				file := filepath.Join(tmpdir(t), "saved.bin")
				back, err := h.Save(bg(), file, nil, nil)
				if nil != err || back != ent {
					t.Fatal(err)
				}
				got, _ := os.ReadFile(file)
				if !bytes.Equal(got, storeSeed(s)) {
					t.Fatal("the file differs")
				}
			})
		}
	}

	for _, s := range writes {
		found := -1
		for i := range reads {
			if reads[i].entity == s.entity && reads[i].slot == s.slot {
				found = i
			}
		}
		if found < 0 {
			continue
		}
		s, read := s, reads[found]
		content := []byte("stored\x00\xff" + s.slot)
		// An entity whose match serves the slot's read too.
		stored := func(t *testing.T, client *sdk.ProjectNameSDK) handle {
			ent, h := handleOf(t, client, s)
			ent.Match(merged(heldBy(read), heldBy(s)))
			return h
		}

		add(s, "Put() stores what Bytes() then reads, under its conditions", func(t *testing.T) {
			client := storeClient(read, nil)
			h := stored(t, client)
			if _, err := h.Bytes(bg(), nil, nil); nil != err {
				t.Fatal(err)
			}
			before := infoOf(t, h)["etag"]
			for _, opts := range []map[string]any{{"ifMatch": `"other"`}, {"ifNoneMatch": "*"}} {
				_, err := h.Put(bg(), client.Binary.Bytes(content, nil), opts, nil)
				if perr, ok := err.(*sdk.ProjectNameError); !ok || 412 != perr.Status {
					t.Fatalf("expected a 412, got %v", err)
				}
			}
			if _, err := h.Put(bg(), client.Binary.Bytes(content, nil), map[string]any{"ifMatch": before}, nil); nil != err {
				t.Fatal(err)
			}
			if before == infoOf(t, h)["etag"] {
				t.Fatal("the stored version did not change")
			}
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || !bytes.Equal(got, content) {
				t.Fatalf("read back %q %v", got, err)
			}
		})

		if has["digest"] {
			add(s, "Put() with a digest is checked by the store", func(t *testing.T) {
				client := storeClient(read, nil)
				h := stored(t, client)
				if _, err := h.Put(bg(), client.Binary.Bytes(content, nil), map[string]any{"digest": "sha-256"}, nil); nil != err {
					t.Fatal(err)
				}
				got, err := h.Bytes(bg(), nil, nil)
				if nil != err || !bytes.Equal(got, content) {
					t.Fatalf("read back %q %v", got, err)
				}
			})
		}

		if has["stream"] {
			add(s, "Put() of a stream source stores it whole", func(t *testing.T) {
				client := storeClient(read, nil)
				h := stored(t, client)
				src, err := client.Binary.Stream(io.MultiReader(bytes.NewReader(content[:3]), bytes.NewReader(content[3:])), nil)
				if nil != err {
					t.Fatal(err)
				}
				if _, err := h.Put(bg(), src, nil, nil); nil != err {
					t.Fatal(err)
				}
				got, err := h.Bytes(bg(), nil, nil)
				if nil != err || !bytes.Equal(got, content) {
					t.Fatalf("read back %q %v", got, err)
				}
			})

			add(s, "Put() of a source that reads from the same client stores it whole", func(t *testing.T) {
				client := storeClient(read, nil)
				h, other := stored(t, client), stored(t, client)
				src, err := client.Binary.Stream(io.MultiReader(&askedSource{ask: func() ([]byte, error) {
					return other.Bytes(bg(), nil, nil)
				}}, bytes.NewReader(content)), nil)
				if nil != err {
					t.Fatal(err)
				}
				inTime(t, func() error {
					_, err := h.Put(bg(), src, nil, nil)
					return err
				})
				got, err := h.Bytes(bg(), nil, nil)
				if nil != err || !bytes.Equal(got, append(storeSeed(read), content...)) {
					t.Fatalf("read back %q %v", got, err)
				}
			})
		}
	}

	for _, s := range parts {
		if !has["stream"] {
			break
		}
		s := s
		add(s, "a file part whose source writes with the same client is stored whole", func(t *testing.T) {
			client := sdk.TestSDK(map[string]any{
				"entity": map[string]any{s.entity: map[string]any{"p1": params(s.point)}},
			}, atPath(map[string]any{"feature": map[string]any{"binary": map[string]any{"active": true}}}))
			write := func(from io.Reader) (any, error) {
				src, err := client.Binary.Stream(from, map[string]any{"name": "part.bin"})
				if nil != err {
					return nil, err
				}
				args := callArgs(s)
				args[binaryField(s)] = src
				return core.RunBinaryOp(entityOf(client, s.accessor), s.op, args, nil)
			}
			var made any
			inTime(t, func() error {
				var err error
				made, err = write(io.MultiReader(strings.NewReader("whole "), &askedSource{ask: func() ([]byte, error) {
					_, err := write(strings.NewReader("other"))
					return []byte("part"), err
				}}))
				return err
			})
			at := func(node any, key any) any {
				held, _ := node.(map[string]any)
				return held[fmt.Sprint(key)]
			}
			for _, f := range client.Features {
				if store, ok := f.(interface{ Slots() map[string]any }); ok {
					kept, _ := at(store.Slots(), s.entity).(map[string]any)
					id := fmt.Sprint(at(made.(sdk.ProjectNameEntityBase).Data(), "id"))
					whole := false
					for key, record := range kept {
						// An answer that is text names no record: its file is found by its size.
						if key == id || "raw" == vsGet(s.point, "response", "kind") {
							whole = whole || "10" == fmt.Sprint(at(at(record, binaryField(s)), "size"))
						}
					}
					if !whole {
						t.Fatalf("stored %v, not the 10 bytes", kept)
					}
				}
			}
		})
	}

	ran, failed := 0, 0
	defer func() {
		fmt.Printf("binary: store ran %d case(s), %d failed\n", ran, failed)
	}()

	t.Run("this SDK has a slot to store", func(t *testing.T) {
		if 0 == len(cases) && 0 < len(reads) {
			t.Fatal("no binary slot was found")
		}
	})

	for _, k := range cases {
		k := k
		if !t.Run(k.name, func(t *testing.T) {
			ran++
			k.run(t)
		}) {
			failed++
		}
	}
}
