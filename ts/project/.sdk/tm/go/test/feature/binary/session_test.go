package binarytest

import (
	"bytes"
	"context"
	"crypto/sha256"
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
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"

	sdk "GOMODULE"
)

// Every upload session entity this SDK has, sent through the binary
// feature's driver against a local listener that serves both dialects by
// path, and against scripted servers. The entities come from the client's
// own config, so no case names one.

const sessionSize = 5000

const sessionSigned = "q8Zt4LmW2xYb"

type sessionRef struct {
	entity   string
	accessor string
	path     string
	dialect  string
}

func sessionContent(seed int) []byte {
	buf := make([]byte, sessionSize)
	for i := range buf {
		buf[i] = byte((i*13 + seed) & 255)
	}
	return buf
}

// A session entity's driver, reached by reflection: Send and Resume answer
// the entity's own type.
type session struct {
	ent sdk.ProjectNameEntityBase
	v   reflect.Value
}

func sessionOf(ent sdk.ProjectNameEntityBase) *session {
	return &session{ent: ent, v: reflect.ValueOf(ent)}
}

var noMap = reflect.Zero(reflect.TypeOf(map[string]any(nil)))

func mapArg(m map[string]any) reflect.Value {
	if nil == m {
		return noMap
	}
	return reflect.ValueOf(m)
}

func anyArg(value any) reflect.Value {
	if nil == value {
		return reflect.Zero(reflect.TypeOf((*any)(nil)).Elem())
	}
	return reflect.ValueOf(value)
}

func errOf(v reflect.Value) error {
	err, _ := v.Interface().(error)
	return err
}

func (s *session) send(source any, opts map[string]any, ctrl map[string]any) (any, error) {
	return s.sendIn(context.Background(), source, opts, ctrl)
}

func (s *session) sendIn(gctx context.Context, source any, opts, ctrl map[string]any) (any, error) {
	out := s.v.MethodByName("Send").Call([]reflect.Value{reflect.ValueOf(gctx),
		anyArg(source), mapArg(opts), mapArg(ctrl)})
	return out[0].Interface(), errOf(out[1])
}

func (s *session) token() (map[string]any, error) {
	out := s.v.MethodByName("Token").Call(nil)
	token, _ := out[0].Interface().(map[string]any)
	return token, errOf(out[1])
}

func (s *session) resume(token any) (*session, error) {
	out := s.v.MethodByName("Resume").Call([]reflect.Value{anyArg(token)})
	if err := errOf(out[1]); nil != err {
		return nil, err
	}
	return sessionOf(out[0].Interface().(sdk.ProjectNameEntityBase)), nil
}

// The token as another process reads it back.
func throughJSON(t *testing.T, token map[string]any) map[string]any {
	raw, err := json.Marshal(token)
	if nil != err {
		t.Fatal(err)
	}
	out := map[string]any{}
	json.Unmarshal(raw, &out)
	return out
}

func sessions() []sessionRef {
	probe, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": "http://127.0.0.1:1", "auth": map[string]any{"active": false},
		"feature": map[string]any{"binary": map[string]any{"active": true}}}))
	if nil != err {
		panic(err)
	}
	acc := accessors(probe)
	entities, _ := probe.GetRootCtx().Config["entity"].(map[string]any)
	names := []string{}
	for name := range entities {
		names = append(names, name)
	}
	sort.Strings(names)
	out := []sessionRef{}
	for _, ename := range names {
		accessor, ok := acc[ename]
		if !ok || !isSession(entityOf(probe, accessor)) {
			continue
		}
		token, _ := sessionOf(entityOf(probe, accessor)).token()
		dialect, _ := token["dialect"].(string)
		points, _ := vsGet(entities[ename], "op", "create", "points").([]any)
		// An upload in parts has a suite of its own.
		if 0 == len(points) || "" == dialect || "parts" == dialect {
			continue
		}
		point, _ := points[0].(map[string]any)
		parts, _ := point["parts"].([]any)
		segs := []string{}
		for _, p := range parts {
			segs = append(segs, fmt.Sprint(p))
		}
		out = append(out, sessionRef{entity: ename, accessor: accessor,
			path: "/" + strings.Join(segs, "/"), dialect: dialect})
	}
	return out
}

func vsGet(value any, path ...string) any {
	for _, key := range path {
		m, ok := value.(map[string]any)
		if !ok {
			return nil
		}
		value = m[key]
	}
	return value
}

// The arguments outside their path that both endpoints Send() calls declare.
func sessionArgs(ref sessionRef) []slotArg {
	reads := opPoints(ref.entity, "load")
	if 0 == len(reads) {
		return nil
	}
	for _, opname := range []string{"update", "patch", "create"} {
		for _, point := range opPoints(ref.entity, opname) {
			if rb, _ := point["body"].(map[string]any); rawBinary(rb) {
				others := slotArgs(point)
				return argsOf(slotArgs(reads[0]), func(arg slotArg) bool {
					return slices.ContainsFunc(others, func(other slotArg) bool {
						return arg.kind == other.kind && arg.name == other.name && arg.wire == other.wire
					})
				})
			}
		}
	}
	return nil
}

func sessionPlugin(ref sessionRef) string {
	if "tus" == ref.dialect {
		return "session-tus"
	}
	return "session-rufh"
}

func statusOfErr(err error) int {
	if perr, ok := err.(*sdk.ProjectNameError); ok {
		return perr.Status
	}
	return 0
}

type keptSession struct {
	id       string
	size     int
	bytes    []byte
	dialect  string
	location string
}

type sessionPatch struct {
	headers http.Header
	length  int
}

// The listener. Each request takes what its case planned (the fault) under
// the lock as it arrives, before it answers a byte.
type sessionListener struct {
	mu      sync.Mutex
	found   []sessionRef
	fault   string
	other   string
	kept    map[string]*keptSession
	patches []sessionPatch
	reads   []string
}

func (l *sessionListener) dialectOf(u string) string {
	for _, f := range l.found {
		if u == f.path || strings.HasPrefix(u, f.path+"/") {
			return f.dialect
		}
	}
	return ""
}

func (l *sessionListener) setFault(fault string) {
	l.mu.Lock()
	l.fault = fault
	l.mu.Unlock()
}

func (l *sessionListener) stored(ent sdk.ProjectNameEntityBase) []byte {
	data, _ := ent.Data().(map[string]any)
	id, _ := data["id"].(string)
	l.mu.Lock()
	defer l.mu.Unlock()
	if k := l.kept[id]; nil != k {
		return append([]byte(nil), k.bytes...)
	}
	return nil
}

func (l *sessionListener) counts() (int, int) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.patches), len(l.reads)
}

func sessionReply(w http.ResponseWriter, status int, headers map[string]string, body any) {
	w.Header().Set("Content-Type", "application/json")
	for k, v := range headers {
		w.Header().Set(k, v)
	}
	w.WriteHeader(status)
	if nil != body {
		raw, _ := json.Marshal(body)
		w.Write(raw)
	}
}

func (l *sessionListener) serve(w http.ResponseWriter, r *http.Request) {
	u := r.URL.Path
	dialect := l.dialectOf(u)
	own := map[string]string{}
	if "tus" == dialect {
		own["tus-resumable"] = "1.0.0"
	}
	with := func(extra map[string]string) map[string]string {
		out := map[string]string{}
		for k, v := range own {
			out[k] = v
		}
		for k, v := range extra {
			out[k] = v
		}
		return out
	}
	id := u[strings.LastIndex(u, "/")+1:]

	l.mu.Lock()
	fault := l.fault
	if "PATCH" == r.Method && ("drop" == fault || "advance" == fault) {
		l.fault = ""
	}
	l.mu.Unlock()

	if "drop" == fault && "PATCH" == r.Method {
		head := make([]byte, 1000)
		n, _ := io.ReadFull(r.Body, head)
		l.mu.Lock()
		if k := l.kept[id]; nil != k {
			k.bytes = append(k.bytes, head[:min(n, 600)]...)
		}
		l.mu.Unlock()
		if conn, _, err := w.(http.Hijacker).Hijack(); nil == err {
			conn.Close()
		}
		return
	}

	body, err := io.ReadAll(r.Body)
	if nil != err {
		return
	}

	l.mu.Lock()
	defer l.mu.Unlock()
	if "POST" == r.Method {
		spec := map[string]any{}
		json.Unmarshal(body, &spec)
		size, _ := spec["size"].(float64)
		nid := "s" + strconv.Itoa(len(l.kept))
		location := u + "/" + nid
		if "elsewhere" == fault {
			location = l.other + location + "?signature=" + sessionSigned
		}
		l.kept[nid] = &keptSession{id: nid, size: int(size), dialect: dialect, location: location}
		sessionReply(w, 201, with(map[string]string{"location": location}),
			map[string]any{"id": nid, "size": int(size), "offset": 0})
		return
	}
	k := l.kept[id]
	if nil == k || "expire" == fault || ("lapse" == fault && "PATCH" == r.Method) {
		sessionReply(w, 404, nil, map[string]any{"error": "gone"})
		return
	}
	if "GET" == r.Method {
		l.reads = append(l.reads, id)
		extra := map[string]string{}
		if "ietf" == k.dialect {
			extra["upload-offset"] = strconv.Itoa(len(k.bytes))
		}
		if "limit" == fault {
			extra["upload-limit"] = "max-append-size=1024"
		}
		sessionReply(w, 200, with(extra), map[string]any{"id": id, "size": k.size, "offset": len(k.bytes)})
		return
	}
	l.patches = append(l.patches, sessionPatch{headers: r.Header.Clone(), length: len(body)})
	mtype := r.Header.Get("Content-Type")
	offset, _ := strconv.Atoi(r.Header.Get("Upload-Offset"))
	if "tus" == k.dialect && ("1.0.0" != r.Header.Get("Tus-Resumable") ||
		"application/offset+octet-stream" != mtype) {
		sessionReply(w, 412, own, nil)
		return
	}
	if "ietf" == k.dialect && ("11" != r.Header.Get("Upload-Draft-Interop-Version") ||
		"application/partial-upload" != mtype) {
		sessionReply(w, 400, nil, nil)
		return
	}
	if "advance" == fault {
		k.bytes = append(k.bytes, body[:min(len(body), 100)]...)
	}
	ietfDone := func(done bool) map[string]string {
		if "ietf" != k.dialect {
			return map[string]string{}
		}
		if done {
			return map[string]string{"upload-complete": "?1"}
		}
		return map[string]string{"upload-complete": "?0"}
	}
	if offset != len(k.bytes) {
		extra := ietfDone(false)
		extra["upload-offset"] = strconv.Itoa(len(k.bytes))
		sessionReply(w, 409, with(extra), nil)
		return
	}
	k.bytes = append(k.bytes, body...)
	complete := len(k.bytes) == k.size
	if "ietf" == k.dialect && complete != ("?1" == r.Header.Get("Upload-Complete")) {
		sessionReply(w, 400, nil, nil)
		return
	}
	extra := ietfDone(complete)
	extra["upload-offset"] = strconv.Itoa(len(k.bytes))
	sessionReply(w, 204, with(extra), nil)
}

// What a scripted session server says to one request.
type said struct {
	status  int
	headers map[string]string
	body    any
}

type sessionScript struct {
	read   func(s *scriptedServer) *said
	append func(s *scriptedServer, offset int, body []byte, last bool) *said
	// The Location of the create, where the case states one.
	location string
}

// A session server on system.fetch that keeps one upload and answers as its
// dialect does, unless the case's script answers first.
type scriptedServer struct {
	mu       sync.Mutex
	ref      sessionRef
	script   sessionScript
	size     int
	bytes    []byte
	patches  int
	reads    int
	puts     []string
	complete bool
	asked    string
}

func scriptedSession(ref sessionRef, script sessionScript) *scriptedServer {
	return &scriptedServer{ref: ref, script: script}
}

func (s *scriptedServer) ietfDone(done bool) map[string]string {
	if "ietf" != s.ref.dialect {
		return map[string]string{}
	}
	if done {
		return map[string]string{"upload-complete": "?1"}
	}
	return map[string]string{"upload-complete": "?0"}
}

func (s *scriptedServer) say(answer *said) map[string]any {
	headers := map[string]any{"content-type": "application/json"}
	if "tus" == s.ref.dialect {
		headers["tus-resumable"] = "1.0.0"
	}
	for k, v := range answer.headers {
		headers[strings.ToLower(k)] = v
	}
	res := map[string]any{"status": answer.status, "statusText": http.StatusText(answer.status),
		"headers": headers}
	if nil != answer.body {
		raw, _ := json.Marshal(answer.body)
		var parsed any
		json.Unmarshal(raw, &parsed)
		res["json"] = func() any { return parsed }
		res["body"] = string(raw)
	}
	return res
}

func requestBody(def map[string]any) ([]byte, error) {
	switch b := def["body"].(type) {
	case nil:
		return []byte{}, nil
	case []byte:
		return b, nil
	case string:
		return []byte(b), nil
	case io.Reader:
		return io.ReadAll(b)
	}
	return []byte(fmt.Sprint(def["body"])), nil
}

func requestHeader(def map[string]any, name string) string {
	headers, _ := def["headers"].(map[string]any)
	for k, v := range headers {
		if strings.EqualFold(k, name) {
			return fmt.Sprint(v)
		}
	}
	return ""
}

func (s *scriptedServer) fetch(fullurl string, def map[string]any) (map[string]any, error) {
	method, _ := def["method"].(string)
	method = strings.ToUpper(method)
	body, err := requestBody(def)
	if nil != err {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if "POST" == method {
		spec := map[string]any{}
		json.Unmarshal(body, &spec)
		size, _ := spec["size"].(float64)
		s.size = int(size)
		s.complete = "tus" == s.ref.dialect && 0 == s.size
		s.asked = fullurl
		location := s.script.location
		if "" == location {
			u, _ := url.Parse(fullurl)
			location = u.Path + "/s1"
		}
		return s.say(&said{status: 201, headers: map[string]string{"location": location},
			body: map[string]any{"id": "s1", "size": s.size, "offset": 0}}), nil
	}
	if "GET" == method {
		s.reads++
		if nil != s.script.read {
			if answer := s.script.read(s); nil != answer {
				return s.say(answer), nil
			}
		}
		headers := s.ietfDone(s.complete)
		headers["upload-offset"] = strconv.Itoa(len(s.bytes))
		return s.say(&said{status: 200, headers: headers,
			body: map[string]any{"id": "s1", "size": s.size, "offset": len(s.bytes)}}), nil
	}
	s.patches++
	s.puts = append(s.puts, requestHeader(def, "upload-complete"))
	offset, _ := strconv.Atoi(requestHeader(def, "upload-offset"))
	last := "?1" == requestHeader(def, "upload-complete")
	if nil != s.script.append {
		if answer := s.script.append(s, offset, body, last); nil != answer {
			return s.say(answer), nil
		}
	}
	if offset != len(s.bytes) {
		return s.say(&said{status: 409, headers: map[string]string{"upload-offset": strconv.Itoa(len(s.bytes))}}), nil
	}
	s.bytes = append(s.bytes, body...)
	s.complete = len(s.bytes) == s.size && ("tus" == s.ref.dialect || last)
	headers := s.ietfDone(s.complete)
	headers["upload-offset"] = strconv.Itoa(len(s.bytes))
	return s.say(&said{status: 204, headers: headers}), nil
}

func (s *scriptedServer) state() (int, int, []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.patches, s.reads, append([]byte(nil), s.bytes...)
}

func merged(maps ...map[string]any) map[string]any {
	out := map[string]any{}
	for _, m := range maps {
		for k, v := range m {
			out[k] = v
		}
	}
	return out
}

func scriptedClient(t *testing.T, s *scriptedServer, opts map[string]any,
	sdkopts map[string]any) *sdk.ProjectNameSDK {
	return newClient(t, "http://api.test", opts, merged(sdkopts,
		map[string]any{"system": map[string]any{"fetch": s.fetch}}))
}

func scriptedOpen(t *testing.T, ref sessionRef, s *scriptedServer, opts map[string]any,
	size int) (*sdk.ProjectNameSDK, *session) {
	client := scriptedClient(t, s, opts, nil)
	ent := entityOf(client, ref.accessor)
	if _, err := ent.Create(map[string]any{"size": size}, nil); nil != err {
		t.Fatal(err)
	}
	return client, sessionOf(ent)
}

func chunked(chunk int) map[string]any {
	return map[string]any{"session": map[string]any{"chunk": chunk}}
}

// A reader that gives at most `piece` bytes a read.
type pieceReader struct {
	data  []byte
	piece int
}

func (r *pieceReader) Read(buf []byte) (int, error) {
	if 0 == len(r.data) {
		return 0, io.EOF
	}
	n := copy(buf[:min(len(buf), r.piece)], r.data)
	r.data = r.data[n:]
	return n, nil
}

// A caller's stream that says whether it was let go.
type callerStream struct {
	mu     sync.Mutex
	total  int
	given  int
	closed bool
}

func (c *callerStream) Read(buf []byte) (int, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return 0, io.ErrClosedPipe
	}
	if c.total <= c.given {
		return 0, io.EOF
	}
	n := min(len(buf), 500, c.total-c.given)
	for i := 0; i < n; i++ {
		buf[i] = byte(c.given & 255)
	}
	c.given += n
	return n, nil
}

func (c *callerStream) Close() error {
	c.mu.Lock()
	c.closed = true
	c.mu.Unlock()
	return nil
}

func (c *callerStream) wasClosed() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.closed
}

func sha256Of(data []byte) string {
	sum := sha256.Sum256(data)
	return base64.StdEncoding.EncodeToString(sum[:])
}

func conflicted(t *testing.T, err error, why string) error {
	t.Helper()
	refused(t, err, "binary_session_conflict")
	if 409 != statusOfErr(err) {
		t.Fatalf("%s: status %d", why, statusOfErr(err))
	}
	return err
}

func asInt(value any) int {
	switch n := value.(type) {
	case int:
		return n
	case int64:
		return int(n)
	case float64:
		return int(n)
	}
	return -1
}

type sessionCase struct {
	name string
	run  func(t *testing.T, ref sessionRef, net *sessionListener, base string)
}

func sessionCases() []sessionCase {
	cases := []sessionCase{}
	add := func(name string, run func(t *testing.T, ref sessionRef, net *sessionListener, base string)) {
		cases = append(cases, sessionCase{name, run})
	}
	opened := func(t *testing.T, client *sdk.ProjectNameSDK, ref sessionRef) *session {
		ent := entityOf(client, ref.accessor)
		if _, err := ent.Create(map[string]any{"size": sessionSize}, nil); nil != err {
			t.Fatal(err)
		}
		return sessionOf(ent)
	}

	add("send() moves the whole source in chunks, with the dialect's own headers", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		client := newClient(t, base, chunked(1000), nil)
		ent := opened(t, client, ref)
		seen := []map[string]any{}
		got, err := ent.send(sessionContent(1), nil, map[string]any{"progress": func(p map[string]any) {
			seen = append(seen, p)
		}})
		if nil != err || got != any(ent.ent) {
			t.Fatalf("send: %v", err)
		}
		if !bytes.Equal(net.stored(ent.ent), sessionContent(1)) {
			t.Fatal("the server does not hold the source")
		}
		net.mu.Lock()
		patches := append([]sessionPatch(nil), net.patches...)
		net.mu.Unlock()
		if 5 != len(patches) {
			t.Fatalf("appends: %d", len(patches))
		}
		last := patches[len(patches)-1].headers
		if "tus" == ref.dialect {
			if "1.0.0" != last.Get("Tus-Resumable") {
				t.Fatal("the last append has no Tus-Resumable")
			}
		} else if "?1" != last.Get("Upload-Complete") || "?0" != patches[0].headers.Get("Upload-Complete") {
			t.Fatal("Upload-Complete is not ?0 first and ?1 last")
		}
		if 0 == len(seen) || sessionSize != asInt(seen[len(seen)-1]["count"]) {
			t.Fatalf("progress: %v", seen)
		}
	})

	add("send() takes the arguments its entity's match holds", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		args, sent, want := sessionArgs(ref), [][]string{}, [][]string{}
		s := scriptedSession(ref, sessionScript{})
		ent := opened(t, newClient(t, "http://api.test", chunked(2000), map[string]any{"system": map[string]any{
			"fetch": func(fullurl string, def map[string]any) (map[string]any, error) {
				if !strings.EqualFold("POST", fmt.Sprint(def["method"])) {
					sent = append(sent, carried(fullurl, def, args))
				}
				return s.fetch(fullurl, def)
			}}}), ref)
		match, _ := ent.ent.Match().(map[string]any)
		ent.ent.Match(merged(match, namedArgs(args)))
		if _, err := ent.send(sessionContent(16), nil, nil); nil != err {
			t.Fatal(err)
		}
		patches, reads, kept := s.state()
		if sessionSize != len(kept) || 0 == patches || 0 == reads {
			t.Fatalf("%d bytes in %d append(s) after %d read(s)", len(kept), patches, reads)
		}
		for range make([]int, patches+reads) {
			want = append(want, expected(args))
		}
		if !reflect.DeepEqual(sent, want) {
			t.Fatalf("the requests carried %v, not %v", sent, want)
		}
	})

	add("a dropped append resumes from the offset the server holds", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		if !has["fs"] {
			return
		}
		file := filepath.Join(tmpdir(t), "up.bin")
		os.WriteFile(file, sessionContent(2), 0o600)
		client := newClient(t, base, chunked(2000), nil)
		ent := opened(t, client, ref)
		src, err := client.Binary.Path(file, nil)
		if nil != err {
			t.Fatal(err)
		}
		net.setFault("drop")
		if _, err := ent.send(src, nil, nil); nil != err {
			t.Fatal(err)
		}
		if !bytes.Equal(net.stored(ent.ent), sessionContent(2)) {
			t.Fatal("the server does not hold the source")
		}
	})

	add("a stream source that failed after bytes left is spent, never buffered", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		if !has["stream"] {
			return
		}
		client := newClient(t, base, chunked(2000), nil)
		ent := opened(t, client, ref)
		src, err := client.Binary.Stream(&pieceReader{data: sessionContent(3), piece: 500},
			map[string]any{"size": sessionSize})
		if nil != err {
			t.Fatal(err)
		}
		net.setFault("drop")
		_, err = ent.send(src, nil, nil)
		refused(t, err, "binary_source_spent")
		if _, reads := net.counts(); 1 != reads {
			t.Fatalf("offset reads: %d", reads)
		}
	})

	add("a 409 moves the append to the offset read after it", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		client := newClient(t, base, chunked(1000), nil)
		ent := opened(t, client, ref)
		net.setFault("advance")
		if _, err := ent.send(sessionContent(4), nil, nil); nil != err {
			t.Fatal(err)
		}
		if !bytes.Equal(net.stored(ent.ent), sessionContent(4)) {
			t.Fatal("the server does not hold the source")
		}
		if _, reads := net.counts(); 2 != reads {
			t.Fatalf("offset reads: %d", reads)
		}
	})

	add("an expired session is final, with its status", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		for _, lapse := range []string{"expire", "lapse"} {
			client := newClient(t, base, nil, nil)
			ent := opened(t, client, ref)
			net.setFault(lapse)
			_, err := ent.send(sessionContent(5), nil, nil)
			refused(t, err, "binary_session_expired")
			if 404 != statusOfErr(err) {
				t.Fatalf("%s: status %d", lapse, statusOfErr(err))
			}
		}
	})

	add("a token resumes the session in another client", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		client := newClient(t, base, map[string]any{"session": map[string]any{"chunk": 2000, "attempts": 1}}, nil)
		ent := opened(t, client, ref)
		net.setFault("drop")
		if _, err := ent.send(sessionContent(6), nil, nil); nil == err {
			t.Fatal("the dropped append did not fail the send")
		}
		given, err := ent.token()
		if nil != err {
			t.Fatal(err)
		}
		token := throughJSON(t, given)
		if "session" != token["binary$"] || ref.entity != token["entity"] {
			t.Fatalf("token: %v", token)
		}
		again, err := sessionOf(entityOf(newClient(t, base, chunked(2000), nil), ref.accessor)).resume(token)
		if nil != err {
			t.Fatal(err)
		}
		if _, err := again.send(sessionContent(6), nil, nil); nil != err {
			t.Fatal(err)
		}
		id, _ := token["match"].(map[string]any)["id"].(string)
		net.mu.Lock()
		held := append([]byte(nil), net.kept[id].bytes...)
		net.mu.Unlock()
		if !bytes.Equal(held, sessionContent(6)) {
			t.Fatal("the server does not hold the source")
		}
	})

	add("a token on the server its operations declare resumes there", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		entities, _ := binaryConfig["entity"].(map[string]any)
		ops, _ := vsGet(entities[ref.entity], "op").(map[string]any)
		for name := range ops {
			points, _ := vsGet(ops[name], "points").([]any)
			for _, p := range points {
				point := p.(map[string]any)
				held, had := point["servers"]
				point["servers"] = []any{map[string]any{"url": base}}
				defer func() {
					delete(point, "servers")
					if had {
						point["servers"] = held
					}
				}()
			}
		}
		own := func() *session {
			return sessionOf(entityOf(newClient(t, "", map[string]any{"session": map[string]any{"chunk": 2000,
				"attempts": 1}}, nil), ref.accessor))
		}
		ent := own()
		if _, err := ent.ent.Create(map[string]any{"size": sessionSize}, nil); nil != err {
			t.Fatal(err)
		}
		net.setFault("drop")
		if _, err := ent.send(sessionContent(10), nil, nil); nil == err {
			t.Fatal("the dropped append did not fail the send")
		}
		given, err := ent.token()
		if nil != err {
			t.Fatal(err)
		}
		token := throughJSON(t, given)
		if u, _ := token["url"].(string); !strings.HasPrefix(u, base) {
			t.Fatalf("url: %s", u)
		}
		again, err := own().resume(token)
		if nil != err {
			t.Fatal(err)
		}
		if _, err := again.send(sessionContent(10), nil, nil); nil != err {
			t.Fatal(err)
		}
		if !bytes.Equal(net.stored(again.ent), sessionContent(10)) {
			t.Fatal("the server does not hold the source")
		}
		token["url"] = net.other + "/x"
		_, err = own().resume(token)
		refused(t, err, "binary_resume_invalid")
	})

	add("a token for another entity, or none, is refused", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		ent := sessionOf(entityOf(newClient(t, base, nil, nil), ref.accessor))
		for _, token := range []any{nil,
			map[string]any{"binary$": "session", "entity": "other", "dialect": ref.dialect, "match": map[string]any{}, "offset": 0},
			map[string]any{"binary$": "session", "entity": ref.entity, "dialect": ref.dialect, "match": map[string]any{"id": map[string]any{}}, "offset": 0},
			map[string]any{"binary$": "session", "entity": ref.entity, "dialect": ref.dialect, "match": map[string]any{}, "offset": -1},
		} {
			_, err := ent.resume(token)
			refused(t, err, "binary_resume_invalid")
		}
	})

	add("a session on another origin is refused, and its URL is a secret", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		client := newClient(t, base, nil, nil)
		net.setFault("elsewhere")
		ent := opened(t, client, ref)
		net.setFault("")
		data, _ := ent.ent.Data().(map[string]any)
		net.mu.Lock()
		told := net.kept[fmt.Sprint(data["id"])].location
		net.mu.Unlock()
		ctx := client.GetRootCtx()
		if strings.Contains(fmt.Sprint(ctx.Utility.Clean(ctx, map[string]any{"told": told})), told) {
			t.Fatal("the create's Location is not a secret")
		}
		masked := func(own *sdk.ProjectNameSDK) {
			t.Helper()
			forms := []any{told, strings.TrimPrefix(told, "http://"), "signature=" + sessionSigned, sessionSigned}
			at := own.GetRootCtx()
			for i, seen := range at.Utility.Clean(at, forms).([]any) {
				if "[redacted]" != seen {
					t.Errorf("the client shows form %d of the session's URL: %v", i, seen)
				}
			}
		}
		masked(client)
		_, err := ent.send(sessionContent(7), nil, nil)
		refused(t, err, "binary_redirect_refused")
		token, _ := ent.token()
		u, _ := token["url"].(string)
		if !strings.HasPrefix(u, net.other) {
			t.Fatalf("url: %s", u)
		}
		if strings.Contains(fmt.Sprint(ctx.Utility.Clean(ctx, map[string]any{"url": u})), u) {
			t.Fatal("the token's url is not a secret")
		}
		if u != told {
			t.Fatalf("the token's url: %s", u)
		}
		later := newClient(t, base, map[string]any{"hosts": []any{"localhost"}}, nil)
		if _, err := sessionOf(entityOf(later, ref.accessor)).resume(token); nil != err {
			t.Fatal(err)
		}
		masked(later)
	})

	add("write: false refuses before any request", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		ent := opened(t, newClient(t, base, map[string]any{"write": false}, nil), ref)
		_, err := ent.send(sessionContent(8), nil, nil)
		refused(t, err, "binary_denied")
		if patches, _ := net.counts(); 0 != patches {
			t.Fatalf("appends: %d", patches)
		}
	})

	add("a server's max-append-size bounds each append", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		if "ietf" != ref.dialect {
			return
		}
		client := newClient(t, base, chunked(4000), nil)
		ent := opened(t, client, ref)
		net.setFault("limit")
		if _, err := ent.send(sessionContent(9), nil, nil); nil != err {
			t.Fatal(err)
		}
		net.mu.Lock()
		for _, p := range net.patches {
			if 1024 < p.length {
				t.Errorf("an append of %d bytes", p.length)
			}
		}
		net.mu.Unlock()
		if !bytes.Equal(net.stored(ent.ent), sessionContent(9)) {
			t.Fatal("the server does not hold the source")
		}
	})

	add("send() names the dialect's plugin when the SDK lacks it", func(t *testing.T, ref sessionRef, net *sessionListener, base string) {
		if has[sessionPlugin(ref)] {
			return
		}
		ent := opened(t, newClient(t, base, nil, nil), ref)
		_, err := ent.send(sessionContent(10), nil, nil)
		refused(t, err, "binary_feature_inactive")
		if !strings.Contains(err.Error(), sessionPlugin(ref)+" plugin") {
			t.Fatal(err)
		}
	})

	// What a session server, a token or the caller's own code may not do to
	// a send(): each case scripts the server on system.fetch, so none
	// depends on the listener above or on a clock.

	add("H32: an append answered with an offset past what it sent is refused for good", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, _ int, body []byte, _ bool) *said {
			s.bytes = append(s.bytes, body...)
			return &said{status: 204, headers: map[string]string{"upload-offset": strconv.Itoa(sessionSize)}}
		}})
		_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
		_, err := ent.send(sessionContent(11), nil, nil)
		conflicted(t, err, "offset past the bytes sent")
		if patches, _, held := s.state(); 1 != patches || 1000 != len(held) {
			t.Fatalf("appends %d, held %d", patches, len(held))
		}
	})

	add("H32: an offset read past the size is refused before any append", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{read: func(s *scriptedServer) *said {
			return &said{status: 200, headers: map[string]string{"upload-offset": "999999"},
				body: map[string]any{"id": "s1", "size": s.size, "offset": 999999}}
		}})
		_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
		_, err := ent.send(sessionContent(12), nil, nil)
		conflicted(t, err, "read past the size")
		if patches, _, _ := s.state(); 0 != patches {
			t.Fatalf("appends: %d", patches)
		}
	})

	add("H32: an offset that does not fit a safe integer is refused, read or answered", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		huge := "99999999999999999999"
		read := scriptedSession(ref, sessionScript{read: func(s *scriptedServer) *said {
			return &said{status: 200, headers: map[string]string{"upload-offset": huge},
				body: map[string]any{"id": "s1", "size": s.size}}
		}})
		_, first := scriptedOpen(t, ref, read, nil, sessionSize)
		_, err := first.send(sessionContent(13), nil, nil)
		conflicted(t, err, "read")
		if patches, _, _ := read.state(); 0 != patches {
			t.Fatalf("appends: %d", patches)
		}
		answered := scriptedSession(ref, sessionScript{append: func(*scriptedServer, int, []byte, bool) *said {
			return &said{status: 204, headers: map[string]string{"upload-offset": huge}}
		}})
		_, second := scriptedOpen(t, ref, answered, chunked(1000), sessionSize)
		_, err = second.send(sessionContent(13), nil, nil)
		if !regexp.MustCompile(`safe integer`).MatchString(conflicted(t, err, "answered").Error()) {
			t.Fatal(err)
		}
		if patches, _, _ := answered.state(); 1 != patches {
			t.Fatalf("appends: %d", patches)
		}
	})

	add("H32: a 409 is judged by the offset read after it, never by its own header", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{append: func(*scriptedServer, int, []byte, bool) *said {
			return &said{status: 409, headers: map[string]string{"upload-offset": strconv.Itoa(sessionSize)}}
		}})
		_, ent := scriptedOpen(t, ref, s, map[string]any{"session": map[string]any{"chunk": 1000, "attempts": 3}}, sessionSize)
		if _, err := ent.send(sessionContent(14), nil, nil); nil == err {
			t.Fatal("the send did not fail")
		}
		if patches, reads, held := s.state(); 0 != len(held) || 3 != patches || 3 != reads {
			t.Fatalf("appends %d, reads %d, held %d", patches, reads, len(held))
		}
	})

	add("H32: an append answered without the offset it reached is refused", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, _ int, body []byte, _ bool) *said {
			s.bytes = append(s.bytes, body...)
			return &said{status: 204}
		}})
		_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
		_, err := ent.send(sessionContent(15), nil, nil)
		if !strings.Contains(conflicted(t, err, "no offset").Error(), "without the offset") {
			t.Fatal(err)
		}
		if patches, _, _ := s.state(); 1 != patches {
			t.Fatalf("appends: %d", patches)
		}
	})

	add("H32: an offset short of what was sent is continued from", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, offset int, body []byte, last bool) *said {
			if offset != len(s.bytes) {
				return nil
			}
			taken := body
			if 100 < len(body) {
				taken = body[:len(body)-100]
			}
			s.bytes = append(s.bytes, taken...)
			s.complete = len(s.bytes) == s.size && ("tus" == ref.dialect || last)
			headers := s.ietfDone(s.complete)
			headers["upload-offset"] = strconv.Itoa(len(s.bytes))
			return &said{status: 204, headers: headers}
		}})
		_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
		if _, err := ent.send(sessionContent(16), nil, nil); nil != err {
			t.Fatal(err)
		}
		if _, _, held := s.state(); !bytes.Equal(held, sessionContent(16)) {
			t.Fatal("the server does not hold the source")
		}
	})

	add("H32: an append the server takes no bytes of is a failure", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, _ int, _ []byte, _ bool) *said {
			if 20 < s.patches {
				return &said{status: 410, body: map[string]any{}}
			}
			headers := s.ietfDone(false)
			headers["upload-offset"] = strconv.Itoa(len(s.bytes))
			return &said{status: 204, headers: headers}
		}})
		_, ent := scriptedOpen(t, ref, s, map[string]any{"session": map[string]any{"chunk": 1000, "attempts": 3}}, sessionSize)
		_, err := ent.send(sessionContent(17), nil, nil)
		conflicted(t, err, "no advance")
		if patches, _, _ := s.state(); 3 != patches {
			t.Fatalf("appends: %d", patches)
		}
	})

	add("H32: an empty source completes the session the dialect's way", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		for _, streamed := range []bool{false, true} {
			if streamed && !has["stream"] {
				continue
			}
			s := scriptedSession(ref, sessionScript{})
			client, ent := scriptedOpen(t, ref, s, nil, 0)
			var source any = []byte{}
			if streamed {
				source, _ = client.Binary.Stream(bytes.NewReader(nil), map[string]any{"size": 0})
			}
			got, err := ent.send(source, nil, nil)
			if nil != err || got != any(ent.ent) {
				t.Fatalf("send: %v", err)
			}
			s.mu.Lock()
			puts, complete := append([]string(nil), s.puts...), s.complete
			s.mu.Unlock()
			want := []string{}
			if "ietf" == ref.dialect {
				want = []string{"?1"}
			}
			if fmt.Sprint(puts) != fmt.Sprint(want) || !complete {
				t.Fatalf("appends %v, complete %v", puts, complete)
			}
		}
	})

	add("a stream that declares no bytes and gives some is refused by send()", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if !has["stream"] {
			return
		}
		s := scriptedSession(ref, sessionScript{})
		client, ent := scriptedOpen(t, ref, s, nil, 0)
		src, _ := client.Binary.Stream(bytes.NewReader(make([]byte, 3)), map[string]any{"size": 0})
		_, err := ent.send(src, nil, nil)
		refused(t, err, "binary_source_refused")
		if patches, _, _ := s.state(); 0 != patches {
			t.Fatalf("%d append(s)", patches)
		}
	})

	add("H32: the IETF upload ends only when the server says it is complete", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if "ietf" != ref.dialect {
			return
		}
		unconfirmed := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, offset int, body []byte, last bool) *said {
			if offset != len(s.bytes) {
				return nil
			}
			s.bytes = append(s.bytes, body...)
			headers := map[string]string{"upload-offset": strconv.Itoa(len(s.bytes))}
			if last {
				headers["upload-complete"] = "?0"
			}
			return &said{status: 204, headers: headers}
		}})
		_, first := scriptedOpen(t, ref, unconfirmed, chunked(1000), sessionSize)
		_, err := first.send(sessionContent(18), nil, nil)
		conflicted(t, err, "unconfirmed")
		if _, reads, _ := unconfirmed.state(); 2 != reads {
			t.Fatalf("reads: %d", reads)
		}

		confirmed := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, offset int, body []byte, last bool) *said {
			if offset != len(s.bytes) {
				return nil
			}
			s.bytes = append(s.bytes, body...)
			s.complete = last
			if last {
				return &said{status: 200, headers: map[string]string{"upload-complete": "?1"},
					body: map[string]any{"id": "s1"}}
			}
			return &said{status: 204, headers: map[string]string{"upload-offset": strconv.Itoa(len(s.bytes))}}
		}})
		_, second := scriptedOpen(t, ref, confirmed, chunked(1000), sessionSize)
		got, err := second.send(sessionContent(18), nil, nil)
		if nil != err || got != any(second.ent) {
			t.Fatalf("send: %v", err)
		}
		if _, _, held := confirmed.state(); !bytes.Equal(held, sessionContent(18)) {
			t.Fatal("the server does not hold the source")
		}
	})

	add("H32: an IETF append answered with Upload-Complete alone took all it was sent", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if "ietf" != ref.dialect {
			return
		}
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, offset int, body []byte, last bool) *said {
			if offset != len(s.bytes) {
				return nil
			}
			s.bytes = append(s.bytes, body...)
			s.complete = last
			return &said{status: 204, headers: s.ietfDone(last)}
		}})
		_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
		if got, err := ent.send(sessionContent(18), nil, nil); nil != err || got != any(ent.ent) {
			t.Fatalf("send: %v", err)
		}
		if patches, reads, held := s.state(); 5 != patches || 1 != reads || !bytes.Equal(held, sessionContent(18)) {
			t.Fatalf("appends %d, reads %d, bytes %d", patches, reads, len(held))
		}
	})

	add("H32: an IETF upload whose target refuses it is over", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if "ietf" != ref.dialect {
			return
		}
		for _, at := range []struct{ status, append int }{{403, 1}, {422, 5}} {
			s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, _ int, body []byte, _ bool) *said {
				if at.append != s.patches {
					return nil
				}
				s.bytes = append(s.bytes, body...)
				s.complete = true
				return &said{status: at.status, headers: s.ietfDone(true), body: map[string]any{"message": "refused"}}
			}})
			client, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
			if _, err := ent.send(sessionContent(18), nil, nil); at.status != statusOfErr(err) {
				t.Fatalf("HTTP %d: %v", at.status, err)
			}
			_, err := ent.send(sessionContent(18), nil, nil)
			if !strings.Contains(conflicted(t, err, "sent again").Error(), "ended with HTTP "+strconv.Itoa(at.status)) {
				t.Fatal(err)
			}
			if patches, reads, _ := s.state(); at.append != patches || 1 != reads {
				t.Fatalf("HTTP %d: appends %d, reads %d", at.status, patches, reads)
			}
			token, err := ent.token()
			if nil != err {
				t.Fatal(err)
			}
			if token = throughJSON(t, token); at.status != asInt(token["refused"]) {
				t.Fatalf("token: %v", token)
			}
			_, err = sessionOf(entityOf(client, ref.accessor)).resume(token)
			refused(t, err, "binary_resume_invalid")
		}
	})

	add("H32: an IETF upload that is complete before its last byte is refused", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if "ietf" != ref.dialect {
			return
		}
		early := func(script sessionScript, appends int) {
			s := scriptedSession(ref, script)
			_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
			_, err := ent.send(sessionContent(18), nil, nil)
			if !strings.Contains(conflicted(t, err, "complete early").Error(), "before its last byte") {
				t.Fatal(err)
			}
			if patches, reads, _ := s.state(); appends != patches || 1 != reads {
				t.Fatalf("appends %d, reads %d", patches, reads)
			}
		}
		for _, offset := range []string{"1000", ""} {
			early(sessionScript{append: func(s *scriptedServer, _ int, _ []byte, _ bool) *said {
				headers := s.ietfDone(true)
				if "" != offset {
					headers["upload-offset"] = offset
				}
				return &said{status: 204, headers: headers}
			}}, 1)
		}
		early(sessionScript{read: func(s *scriptedServer) *said {
			headers := s.ietfDone(true)
			headers["upload-offset"] = "1000"
			return &said{status: 200, headers: headers,
				body: map[string]any{"id": "s1", "size": s.size, "offset": 1000}}
		}}, 0)
	})

	add("H32: a parameter on a header of the IETF dialect changes nothing", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if "ietf" != ref.dialect {
			return
		}
		stated := func(s *scriptedServer) map[string]string {
			headers := s.ietfDone(s.complete)
			headers["upload-complete"] += ";a=\"b;c\""
			headers["upload-offset"] = strconv.Itoa(len(s.bytes)) + ";a=1"
			headers["upload-length"] = strconv.Itoa(s.size) + ";a"
			headers["upload-limit"] = "max-size=9000;a, max-append-size=2000;a=\"b\""
			return headers
		}
		s := scriptedSession(ref, sessionScript{
			read: func(s *scriptedServer) *said {
				return &said{status: 200, headers: stated(s), body: map[string]any{"id": "s1", "offset": len(s.bytes)}}
			},
			append: func(s *scriptedServer, offset int, body []byte, last bool) *said {
				if offset != len(s.bytes) {
					return nil
				}
				s.bytes = append(s.bytes, body...)
				s.complete = last
				return &said{status: 204, headers: stated(s)}
			}})
		_, ent := scriptedOpen(t, ref, s, nil, sessionSize)
		if _, err := ent.send(sessionContent(18), nil, nil); nil != err {
			t.Fatal(err)
		}
		if patches, reads, held := s.state(); 3 != patches || 1 != reads || !bytes.Equal(held, sessionContent(18)) {
			t.Fatalf("appends %d, reads %d, bytes %d", patches, reads, len(held))
		}
	})

	add("H33: a server that rewinds after every success fails within attempts", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, offset int, body []byte, _ bool) *said {
			if 50 < s.patches {
				return nil
			}
			if 0 != offset {
				s.bytes = nil
				return &said{status: 409, headers: map[string]string{"upload-offset": "0"}}
			}
			s.bytes = append([]byte(nil), body...)
			headers := s.ietfDone(false)
			headers["upload-offset"] = strconv.Itoa(len(s.bytes))
			return &said{status: 204, headers: headers}
		}})
		_, ent := scriptedOpen(t, ref, s, map[string]any{"session": map[string]any{"chunk": 1000, "attempts": 3}}, sessionSize)
		_, err := ent.send(sessionContent(19), nil, nil)
		conflicted(t, err, "rewinds")
		if patches, _, _ := s.state(); 6 < patches {
			t.Fatalf("appends sent: %d", patches)
		}
	})

	// A callback has no error return: a panic in it is Go's failing callback.
	add("H22: a progress callback that panics changes nothing in send()", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		kinds := []string{"bytes"}
		if has["stream"] {
			kinds = append(kinds, "stream")
		}
		for _, kind := range kinds {
			s := scriptedSession(ref, sessionScript{})
			client, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
			var source any = sessionContent(20)
			if "stream" == kind {
				src, err := client.Binary.Stream(&pieceReader{data: sessionContent(20), piece: 500},
					map[string]any{"size": sessionSize})
				if nil != err {
					t.Fatal(err)
				}
				source = src
			}
			calls := 0
			got, err := ent.send(source, nil, map[string]any{"progress": func(map[string]any) {
				calls++
				panic("caller bug")
			}})
			if nil != err || got != any(ent.ent) {
				t.Fatalf("%s: %v", kind, err)
			}
			if _, reads, held := s.state(); !bytes.Equal(held, sessionContent(20)) || 1 != reads || 0 == calls {
				t.Fatalf("%s: reads %d, calls %d", kind, reads, calls)
			}
		}
	})

	add("H22: a progress callback that panics does not cut a put()'s body", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		_, writes, _ := slots()
		if 0 == len(writes) || ref != sessions()[0] {
			return
		}
		write := writes[0]
		content := bytes.Repeat([]byte{7}, 70000)
		file := filepath.Join(tmpdir(t), "up.bin")
		os.WriteFile(file, content, 0o600)
		kinds := []string{}
		if has["stream"] {
			kinds = append(kinds, "stream")
		}
		if has["fs"] {
			kinds = append(kinds, "path")
		}
		for _, kind := range kinds {
			arrived := []int{}
			var mu sync.Mutex
			client := newClient(t, "http://api.test", nil, map[string]any{"system": map[string]any{
				"fetch": func(_ string, def map[string]any) (map[string]any, error) {
					body, err := requestBody(def)
					if nil != err {
						return nil, err
					}
					mu.Lock()
					arrived = append(arrived, len(body))
					mu.Unlock()
					return jsonAnswer(200, "{}"), nil
				}}})
			var src any
			var err error
			if "stream" == kind {
				src, err = client.Binary.Stream(&pieceReader{data: content, piece: 7000},
					map[string]any{"size": len(content)})
			} else {
				src, err = client.Binary.Path(file, nil)
			}
			if nil != err {
				t.Fatal(err)
			}
			ent, h := handleOf(t, client, write)
			got, err := h.Put(bg(), src, nil, map[string]any{"progress": func(map[string]any) {
				panic("caller bug")
			}})
			if nil != err || got != ent {
				t.Fatalf("%s: %v", kind, err)
			}
			if !reflect.DeepEqual(arrived, []int{len(content)}) {
				t.Fatalf("%s: arrived %v", kind, arrived)
			}
		}
	})

	add("H35: send() lets the caller's stream go, whatever the end", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if !has["stream"] {
			return
		}
		for _, status := range []int{410, 413} {
			status := status
			s := scriptedSession(ref, sessionScript{append: func(*scriptedServer, int, []byte, bool) *said {
				return &said{status: status, body: map[string]any{}}
			}})
			client, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
			caller := &callerStream{total: sessionSize}
			src, _ := client.Binary.Stream(caller, map[string]any{"size": sessionSize})
			if _, err := ent.send(src, nil, nil); nil == err {
				t.Fatalf("%d: the send did not fail", status)
			}
			if !caller.wasClosed() {
				t.Fatalf("%d: the caller's stream was kept", status)
			}
		}
		unread := scriptedSession(ref, sessionScript{read: func(*scriptedServer) *said {
			return &said{status: 410, body: map[string]any{}}
		}})
		client, early := scriptedOpen(t, ref, unread, nil, sessionSize)
		caller := &callerStream{total: sessionSize}
		src, _ := client.Binary.Stream(caller, map[string]any{"size": sessionSize})
		_, err := early.send(src, nil, nil)
		refused(t, err, "binary_session_expired")
		if !caller.wasClosed() {
			t.Fatal("the unread stream was kept")
		}

		s := scriptedSession(ref, sessionScript{})
		client, ent := scriptedOpen(t, ref, s, chunked(1000), 3000)
		longer := &callerStream{total: sessionSize}
		src, _ = client.Binary.Stream(longer, nil)
		got, err := ent.send(src, map[string]any{"size": 3000}, nil)
		if nil != err || got != any(ent.ent) {
			t.Fatalf("send: %v", err)
		}
		if _, _, held := s.state(); 3000 != len(held) {
			t.Fatalf("held %d", len(held))
		}
		if !longer.wasClosed() {
			t.Fatal("the longer stream was kept after the send")
		}
	})

	// A session the server dropped after its first append, and its token.
	dropped := func(t *testing.T, ref sessionRef, content []byte) (*scriptedServer, map[string]any) {
		s := scriptedSession(ref, sessionScript{append: func(s *scriptedServer, _ int, _ []byte, _ bool) *said {
			if 2 == s.patches {
				return &said{status: 500, body: map[string]any{}}
			}
			return nil
		}})
		_, ent := scriptedOpen(t, ref, s, map[string]any{"session": map[string]any{"chunk": 1000, "attempts": 1}}, sessionSize)
		if _, err := ent.send(content, nil, nil); nil == err {
			t.Fatal("the dropped append did not fail the send")
		}
		token, err := ent.token()
		if nil != err {
			t.Fatal(err)
		}
		return s, throughJSON(t, token)
	}

	add("H36: a resumed session refuses a source of another size", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s, token := dropped(t, ref, sessionContent(21))
		if 1000 != asInt(token["offset"]) {
			t.Fatalf("token: %v", token)
		}
		again := sessionOf(entityOf(scriptedClient(t, s, nil, nil), ref.accessor))
		before, _, _ := s.state()
		bigger := append(sessionContent(21), sessionContent(21)...)
		resumed, err := again.resume(token)
		if nil != err {
			t.Fatal(err)
		}
		_, err = resumed.send(bigger, nil, nil)
		refused(t, err, "binary_resume_invalid")
		resumed, _ = again.resume(token)
		_, err = resumed.send(sessionContent(21), map[string]any{"size": 6000}, nil)
		refused(t, err, "binary_resume_invalid")
		if after, _, _ := s.state(); before != after {
			t.Fatalf("appends %d after %d", after, before)
		}

		fresh := scriptedSession(ref, sessionScript{})
		_, ent := scriptedOpen(t, ref, fresh, nil, sessionSize)
		_, err = ent.send(sessionContent(21), map[string]any{"size": 6000}, nil)
		refused(t, err, "binary_source_refused")
		told := scriptedSession(ref, sessionScript{read: func(s *scriptedServer) *said {
			return &said{status: 200, headers: map[string]string{"upload-offset": "0", "upload-length": "6000"},
				body: map[string]any{"id": "s1", "size": s.size, "offset": 0}}
		}})
		_, opened := scriptedOpen(t, ref, told, nil, sessionSize)
		_, err = opened.send(sessionContent(21), nil, nil)
		refused(t, err, "binary_source_refused")
		a, _, _ := fresh.state()
		b, _, _ := told.state()
		if 0 != a+b {
			t.Fatalf("appends: %d", a+b)
		}
	})

	add("H36: a resumed session refuses a source of other content, and takes its own", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s, token := dropped(t, ref, sessionContent(22))
		if sha256Of(sessionContent(22)[:1000]) != token["sha256"] {
			t.Fatalf("token: %v", token)
		}
		again := sessionOf(entityOf(scriptedClient(t, s, chunked(1000), nil), ref.accessor))
		before, _, _ := s.state()
		other, err := again.resume(token)
		if nil != err {
			t.Fatal(err)
		}
		_, err = other.send(sessionContent(23), nil, nil)
		refused(t, err, "binary_resume_invalid")
		if after, _, _ := s.state(); before != after {
			t.Fatalf("appends %d after %d", after, before)
		}
		resumed, _ := again.resume(token)
		got, err := resumed.send(sessionContent(22), nil, nil)
		if nil != err || got != any(resumed.ent) {
			t.Fatalf("send: %v", err)
		}
		if _, _, held := s.state(); !bytes.Equal(held, sessionContent(22)) {
			t.Fatal("the server does not hold the source")
		}
		next, _ := resumed.token()
		if sha256Of(sessionContent(22)) != next["sha256"] {
			t.Fatalf("token: %v", next)
		}
	})

	add("H39: a token naming credentials, another scheme or an unlisted origin is refused", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		token := func(extra map[string]any) map[string]any {
			return merged(map[string]any{"binary$": "session", "entity": ref.entity, "dialect": ref.dialect,
				"match": map[string]any{"id": "s1"}, "offset": 0, "size": 10}, extra)
		}
		ent := sessionOf(entityOf(newClient(t, "http://api.test", map[string]any{"hosts": []any{"cdn.test"}}, nil),
			ref.accessor))
		for _, extra := range []map[string]any{
			{"url": "http://user:pw@api.test/upload/s1"},
			{"url": "ftp://api.test/upload/s1"},
			{"url": "ftp://cdn.test/upload/s1"},
			{"url": "javascript:alert(1)"},
			{"url": "http://elsewhere.test/upload/s1"},
			{"offset": 11},
			{"sha256": "not a digest"},
		} {
			_, err := ent.resume(token(extra))
			refused(t, err, "binary_resume_invalid")
		}
		for _, u := range []string{"http://api.test/upload/s1", "https://cdn.test/upload/s1"} {
			resumed, err := ent.resume(token(map[string]any{"url": u}))
			if nil != err {
				t.Fatal(err)
			}
			if again, _ := resumed.token(); u != again["url"] {
				t.Fatalf("url: %v", again["url"])
			}
		}
	})

	add("H39: a session whose Location is a query alone keeps the path of its create", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{location: "?upload_id=s1"})
		_, ent := scriptedOpen(t, ref, s, nil, sessionSize)
		token, err := ent.token()
		if nil != err {
			t.Fatal(err)
		}
		if want := strings.SplitN(s.asked, "?", 2)[0] + "?upload_id=s1"; want != token["url"] {
			t.Fatalf("the token's URL: got %v, want %s", token["url"], want)
		}
	})

	add("H39: resume() makes the token's URL and record a secret of the client", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		client := newClient(t, "http://api.test", nil, nil)
		u := "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
		id := "CAPID-o9i8u7y6t5"
		if _, err := sessionOf(entityOf(client, ref.accessor)).resume(map[string]any{"binary$": "session",
			"entity": ref.entity, "dialect": ref.dialect, "match": map[string]any{"id": id}, "offset": 0,
			"url": u}); nil != err {
			t.Fatal(err)
		}
		ctx := client.GetRootCtx()
		seen := fmt.Sprint(ctx.Utility.Clean(ctx, map[string]any{"url": u, "id": id}))
		if strings.Contains(seen, "CAPSIG") || strings.Contains(seen, id) {
			t.Fatal(seen)
		}
	})

	add("H39: an append limit below the floor is refused; a limit of zero is none", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		if "ietf" != ref.dialect {
			return
		}
		for _, limit := range []string{"500", "0"} {
			limit := limit
			s := scriptedSession(ref, sessionScript{read: func(s *scriptedServer) *said {
				headers := s.ietfDone(s.complete)
				headers["upload-offset"] = strconv.Itoa(len(s.bytes))
				headers["upload-limit"] = "max-append-size=" + limit
				return &said{status: 200, headers: headers,
					body: map[string]any{"id": "s1", "size": s.size, "offset": len(s.bytes)}}
			}})
			_, ent := scriptedOpen(t, ref, s, chunked(1000), sessionSize)
			_, err := ent.send(sessionContent(24), nil, nil)
			want := 5
			if "500" == limit {
				if !strings.Contains(conflicted(t, err, "limit").Error(), "500") {
					t.Fatal(err)
				}
				want = 0
			} else if nil != err {
				t.Fatal(err)
			}
			if patches, _, _ := s.state(); want != patches {
				t.Fatalf("max-append-size=%s: appends %d", limit, patches)
			}
		}
	})

	add("a chunk option of 0 takes the default chunk", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{})
		_, ent := scriptedOpen(t, ref, s, chunked(0), sessionSize)
		if _, err := ent.send(sessionContent(25), nil, nil); nil != err {
			t.Fatal(err)
		}
		if patches, _, held := s.state(); 1 != patches || !bytes.Equal(held, sessionContent(25)) {
			t.Fatalf("appends %d", patches)
		}
	})

	add("a source in a field the operation does not declare binary is refused, unsent", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		s := scriptedSession(ref, sessionScript{})
		client := scriptedClient(t, s, nil, nil)
		_, err := entityOf(client, ref.accessor).Create(map[string]any{"size": 5,
			"note": client.Binary.Bytes("x", nil)}, nil)
		refused(t, err, "binary_source_refused")
		if 0 != s.size {
			t.Fatal("the create was sent")
		}
	})

	add("a source that changes, says more than it has, or is spent is refused", func(t *testing.T, ref sessionRef, _ *sessionListener, _ string) {
		_, writes, _ := slots()
		if 0 == len(writes) || ref != sessions()[0] {
			return
		}
		write := writes[0]
		calls := []int{}
		var mu sync.Mutex
		client := newClient(t, "http://api.test", nil, map[string]any{"system": map[string]any{
			"fetch": func(_ string, def map[string]any) (map[string]any, error) {
				body, err := requestBody(def)
				if nil != err {
					return nil, err
				}
				mu.Lock()
				calls = append(calls, len(body))
				mu.Unlock()
				return jsonAnswer(200, "{}"), nil
			}}})
		if has["stream"] {
			more, _ := client.Binary.Stream(bytes.NewReader(make([]byte, 4000)), map[string]any{"size": 3000})
			_, h := handleOf(t, client, write)
			_, err := h.Put(bg(), more, nil, nil)
			refused(t, err, "binary_source_refused")
			if !strings.Contains(err.Error(), "more than the 3000 bytes") {
				t.Fatal(err)
			}

			mu.Lock()
			calls = nil
			mu.Unlock()
			once, _ := client.Binary.Stream(bytes.NewReader(make([]byte, 100)), map[string]any{"size": 100})
			_, h = handleOf(t, client, write)
			if _, err := h.Put(bg(), once, nil, nil); nil != err {
				t.Fatal(err)
			}
			_, h = handleOf(t, client, write)
			_, err = h.Put(bg(), once, nil, nil)
			refused(t, err, "binary_source_spent")
			mu.Lock()
			seen := append([]int(nil), calls...)
			mu.Unlock()
			if !reflect.DeepEqual(seen, []int{100}) {
				t.Fatalf("bodies sent: %v", seen)
			}
		}
		if has["fs"] {
			file := filepath.Join(tmpdir(t), "grows.bin")
			os.WriteFile(file, bytes.Repeat([]byte{1}, 3000), 0o600)
			named, err := client.Binary.Path(file, nil)
			if nil != err {
				t.Fatal(err)
			}
			grow, _ := os.OpenFile(file, os.O_APPEND|os.O_WRONLY, 0o600)
			grow.Write(bytes.Repeat([]byte{2}, 10))
			grow.Close()
			_, h := handleOf(t, client, write)
			_, err = h.Put(bg(), named, nil, nil)
			refused(t, err, "binary_source_refused")
			if !strings.Contains(err.Error(), "changed size") {
				t.Fatal(err)
			}
		}
	})

	return cases
}

func TestBinarySession(t *testing.T) {
	found := sessions()
	skipWithoutSlot(t)
	if 0 == len(found) {
		lacking(t, "session", "this SDK declares no upload session")
	}

	net := &sessionListener{found: found, kept: map[string]*keptSession{}}
	server := httptest.NewServer(http.HandlerFunc(net.serve))
	defer server.Close()
	elsewhere := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(500)
	}))
	defer elsewhere.Close()
	other, _ := url.Parse(elsewhere.URL)
	net.other = "http://localhost:" + other.Port()

	ran, failed := 0, 0
	defer func() {
		fmt.Printf("binary: session ran %d case(s), %d failed\n", ran, failed)
	}()

	for _, ref := range found {
		for _, k := range sessionCases() {
			k, ref := k, ref
			named := strings.HasPrefix(k.name, "send() names")
			if named == has[sessionPlugin(ref)] ||
				strings.HasPrefix(k.name, "send() takes the arguments") && 0 == len(sessionArgs(ref)) {
				continue
			}
			if !t.Run(ref.entity+" ("+ref.dialect+"): "+k.name, func(t *testing.T) {
				ran++
				net.mu.Lock()
				net.fault = ""
				net.patches = nil
				net.reads = nil
				net.mu.Unlock()
				k.run(t, ref, net, server.URL)
			}) {
				failed++
			}
		}
	}
}
