package binarytest

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
	"GOMODULE/test/testsupport"
	"GOMODULE/utility/codec"
)

// What the shared cases of a link cannot say: streams and files on a disk, real
// sockets, a call that is given up on, and hooks. One listener is the API, whose
// answers hand the links out; one of another host is the storage they lead to.

type linkWorld struct {
	linkCase
	made     *corpusWorld
	api, far string

	mu sync.Mutex
	// What the nth link states beside its URL, and how each listener answers.
	states       func(n int) map[string]any
	hands, holds answering
	asked, took  []sentFile
}

var linkFile = func() []byte {
	out := make([]byte, size)
	for i := range out {
		out[i] = byte(i*7 + i>>8)
	}
	return out
}()

// Runs a case against listeners of its own, with the slot's links stated as `more`
// says, or as the model does where it is nil.
func onLinks(t *testing.T, ref linkSlot, more map[string]any, run func(s *linkWorld)) {
	t.Helper()
	facts := []any{}
	if nil == more {
		for _, link := range ref.point["links"].([]any) {
			if ref.slot.slot == vsGet(link, "slot") && ref.way == vsGet(link, "dir") {
				facts = append(facts, link)
			}
		}
	} else {
		facts = append(facts, merged(map[string]any{"url": "link.href", "expires": "link.until", "method": "link.method",
			"headers": "link.headers", "slot": ref.slot.slot, "dir": ref.way}, more))
	}
	s := &linkWorld{linkCase: linkCase{ref: ref, facts: facts}}
	api, far := httptest.NewServer(http.HandlerFunc(s.answerAPI)), httptest.NewServer(http.HandlerFunc(s.answerFar))
	defer func() {
		for _, server := range []*httptest.Server{api, far} {
			server.CloseClientConnections()
			server.Close()
		}
	}()
	s.api, s.far = api.URL, strings.Replace(far.URL, "127.0.0.1", "localhost", 1)
	s.made = &corpusWorld{kase: map[string]any{"origin": map[string]any{"api": s.api, "far": s.far}}}
	stating(ref, facts, func() bool { run(s); return true })
}

func (s *linkWorld) came(list *[]sentFile, by *answering, r *http.Request) (int, answering) {
	s.mu.Lock()
	defer s.mu.Unlock()
	*list = append(*list, sentFile{arrival{r.Method, r.URL.RequestURI(), r.Header.Clone(), nil}, r.ContentLength})
	return len(*list), *by
}

func (s *linkWorld) kept(list *[]sentFile, n int, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	s.mu.Lock()
	defer s.mu.Unlock()
	(*list)[n-1].body = body
}

func (s *linkWorld) answerAPI(w http.ResponseWriter, r *http.Request) {
	if strings.HasPrefix(r.URL.Path, "/files/") {
		s.answerFar(w, r)
		return
	}
	n, hands := s.came(&s.asked, &s.hands, r)
	if nil != hands && hands(n, w, r) {
		return
	}
	s.kept(&s.asked, n, r)
	s.mu.Lock()
	req, res := map[string]any{}, map[string]any{"link": map[string]any{}}
	if nil != s.states {
		res["link"] = s.states(s.links + 1)
	}
	if nil != vsGet(s.facts[0], "complete") && r.URL.Path == pointURL(s.pointOf("complete")) {
		req, res = map[string]any{"op": "complete"}, map[string]any{"record": map[string]any{}}
	}
	said := s.reply(s.made, req, res, sentRequest{url: s.api + r.URL.RequestURI()})
	s.mu.Unlock()
	for name, value := range core.ToMapAny(said["headers"]) {
		w.Header().Set(name, fmt.Sprint(value))
	}
	json.NewEncoder(w).Encode(vsGet(said, "body", "json"))
}

func (s *linkWorld) answerFar(w http.ResponseWriter, r *http.Request) {
	n, holds := s.came(&s.took, &s.holds, r)
	media, _ := vsGet(s.facts[0], "media").(string)
	media = strings.NewReplacer("*/*", "application/octet-stream", "/*", "/x-take").Replace(media)
	if "" == media {
		media = "application/octet-stream"
	}
	w.Header().Set("ETag", etag)
	if nil != holds && holds(n, w, r) {
		return
	}
	s.kept(&s.took, n, r)
	if "GET" == r.Method {
		w.Header().Set("Content-Type", media)
		w.Header().Set("Content-Disposition", `attachment; filename="take.bin"`)
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(linkFile))
	}
}

func (s *linkWorld) seen(list *[]sentFile) []sentFile {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(*list)
}

// The links that the storage was asked at, by their number.
func (s *linkWorld) sigs() string {
	out := []string{}
	for _, req := range s.seen(&s.took) {
		_, n, _ := strings.Cut(req.url, signatureStem)
		out = append(out, n)
	}
	return strings.Join(out, ",")
}

// How many requests were sent to the API, and to the storage.
func (s *linkWorld) counts() [2]int {
	return [2]int{len(s.seen(&s.asked)), len(s.seen(&s.took))}
}

func (s *linkWorld) client(t *testing.T, binary map[string]any, features map[string]any) *sdk.ProjectNameSDK {
	t.Helper()
	return ownClient(t, s.api, binary, features, nil)
}

// An entity that has what the slot's link comes from, and the slot's handle. The call
// that answers a record is no part of a case.
func (s *linkWorld) on(t *testing.T, client *sdk.ProjectNameSDK) (sdk.ProjectNameEntityBase, *codec.BinaryHandle) {
	t.Helper()
	ent := entityOf(client, s.ref.accessor)
	if "record" == s.ref.kind {
		got, err := core.RunBinaryOp(ent, s.ref.op, merged(callArgs(s.ref.slot), map[string]any{"id": "p1"}), nil)
		if nil != err {
			t.Fatal(err)
		}
		if list, ok := got.([]any); ok {
			ent = list[0].(sdk.ProjectNameEntityBase)
		}
		s.mu.Lock()
		s.asked = nil
		s.mu.Unlock()
	} else {
		arm(ent, s.ref.slot)
	}
	return ent, slotHandle(t, ent, s.ref.slot).(*codec.BinaryHandle)
}

// Starts a file, and waits for the client to go.
func stalled(w http.ResponseWriter, r *http.Request) bool {
	began(w)
	<-r.Context().Done()
	return true
}

// Starts a file, and breaks the connection off.
func broken(w http.ResponseWriter) bool {
	began(w)
	panic(http.ErrAbortHandler)
}

func began(w http.ResponseWriter) {
	w.Header().Set("Content-Length", strconv.Itoa(size))
	w.Write(linkFile[:1000])
	w.(http.Flusher).Flush()
}

func letGoSoon(t *testing.T, gone chan bool) {
	t.Helper()
	select {
	case <-gone:
	case <-time.After(5 * time.Second):
		t.Error("its connection is held")
	}
}

// What a handle and a link of the caller's own read with, each answering a T.
type reading[T any] interface {
	Bytes(gctx context.Context, opts, ctrl map[string]any) ([]byte, error)
	Stream(gctx context.Context, opts, ctrl map[string]any) (core.BinaryReader, error)
	Open(gctx context.Context, opts, ctrl map[string]any) (core.BinaryReader, error)
	Pipe(gctx context.Context, sink any, opts, ctrl map[string]any) (T, error)
	Save(gctx context.Context, path string, opts, ctrl map[string]any) (T, error)
	SaveInto(gctx context.Context, dir string, opts, ctrl map[string]any) (T, error)
}

// Reads the file in each way that this SDK has, and says which gave another.
func eachReading[T any](t *testing.T, h reading[T]) int {
	t.Helper()
	dir, piped := tmpdir(t), &bytes.Buffer{}
	all := func(reader core.BinaryReader, err error) ([]byte, error) {
		if nil != err {
			return nil, err
		}
		defer reader.Close()
		return io.ReadAll(reader)
	}
	file := func(name string, _ T, err error) ([]byte, error) {
		if nil != err {
			return nil, err
		}
		return os.ReadFile(filepath.Join(dir, name))
	}
	ways := map[string]func() ([]byte, error){"bytes": func() ([]byte, error) { return h.Bytes(bg(), nil, nil) }}
	if has["stream"] {
		ways["stream"] = func() ([]byte, error) { return all(h.Stream(bg(), nil, nil)) }
		ways["open"] = func() ([]byte, error) { return all(h.Open(bg(), nil, nil)) }
		ways["pipe"] = func() ([]byte, error) {
			_, err := h.Pipe(bg(), piped, nil, nil)
			return piped.Bytes(), err
		}
	}
	if has["fs"] {
		ways["save"] = func() ([]byte, error) {
			got, err := h.Save(bg(), filepath.Join(dir, "own.bin"), nil, nil)
			return file("own.bin", got, err)
		}
		ways["saveInto"] = func() ([]byte, error) {
			got, err := h.SaveInto(bg(), dir, nil, nil)
			return file("take.bin", got, err)
		}
	}
	for way, read := range ways {
		if got, err := read(); nil != err || !bytes.Equal(got, linkFile) {
			t.Errorf("%s gave %d byte(s), %v", way, len(got), err)
		}
	}
	return len(ways)
}

type linkTest struct {
	name string
	// The plugins it needs, or `form` and `end`, and a feature.
	needs   []string
	feature string
	// Its link is asked for again, as a record's cannot be.
	again bool
	run   func(t *testing.T, s *linkWorld)
}

// Saves the slot's file by a client of its own.
func (s *linkWorld) save(t *testing.T, binary, opts map[string]any) (string, []map[string]any, error) {
	t.Helper()
	path, seen := filepath.Join(tmpdir(t), "own.bin"), []map[string]any{}
	_, h := s.on(t, s.client(t, binary, nil))
	_, err := h.Save(bg(), path, opts, map[string]any{"progress": func(p map[string]any) { seen = append(seen, p) }})
	return path, seen, err
}

// What a save that is cut short asks for, the links it uses in their order, and the
// attempt that its last progress names.
func (s *linkWorld) savedAs(t *testing.T, asked int, sigs string, attempt int) {
	t.Helper()
	path, seen, err := s.save(t, nil, nil)
	if nil != err {
		t.Fatal(err)
	}
	mustEqualFile(t, path, linkFile)
	if got := len(s.seen(&s.asked)); asked != got || sigs != s.sigs() {
		t.Errorf("asked %d time(s), by the links %s", got, s.sigs())
	}
	if last := seen[len(seen)-1]; attempt != asInt(last["attempt"]) || size != asInt(last["count"]) {
		t.Errorf("the last progress is %v", last)
	}
}

// Forgets what has come so far, and the links handed out.
func (s *linkWorld) clear() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.asked, s.took, s.links = nil, nil, 0
}

func (s *linkWorld) asks() int {
	if "record" == s.ref.kind {
		return 0
	}
	return 1
}

var linkReads = []linkTest{
	{name: "each way of reading gives the file, and nothing of the client goes with it", run: func(t *testing.T, s *linkWorld) {
		ent, h := s.on(t, s.client(t, nil, nil))
		held := jsonText(ent.Data())
		ways := eachReading[sdk.ProjectNameEntityBase](t, h)
		took := s.seen(&s.took)
		if ways != len(took) {
			t.Errorf("%d request(s) for %d file(s)", len(took), ways)
		}
		for _, req := range took {
			bare(t, req, "Accept-Encoding")
			if !reflect.DeepEqual([]string{"identity"}, req.headers["Accept-Encoding"]) {
				t.Errorf("accepts %v", req.headers["Accept-Encoding"])
			}
		}
		if ("load" == s.ref.kind) == (held == jsonText(ent.Data())) {
			t.Errorf("the record is now %s", jsonText(ent.Data()))
		}
		if info := infoOf(t, h); size != asInt(info["size"]) || "take.bin" != info["name"] {
			t.Errorf("info %v", info)
		}
	}},

	{name: "a file of 64 MB is read in constant memory", run: func(t *testing.T, s *linkWorld) {
		s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool {
			w.Header().Set("Content-Length", strconv.Itoa(hugeSize))
			io.Copy(w, huge())
			return true
		}
		_, h := s.on(t, s.client(t, nil, nil))
		hash, path := sha256.New(), filepath.Join(tmpdir(t), "huge.bin")
		ways := map[string]func() error{}
		if has["stream"] {
			ways["pipe"] = func() error {
				_, err := h.Pipe(bg(), hash, nil, nil)
				return err
			}
		}
		if has["fs"] {
			ways["save"] = func() error {
				if _, err := h.Save(bg(), path, nil, nil); nil != err {
					return err
				}
				file, err := os.Open(path)
				if nil == err {
					defer file.Close()
					_, err = io.Copy(hash, file)
				}
				return err
			}
		}
		for way, run := range ways {
			hash.Reset()
			grew, err := heapGrowth(run)
			if nil != err || hugeSum() != hex.EncodeToString(hash.Sum(nil)) || 16<<20 < grew {
				t.Errorf("%s: %v, the heap grew by %d", way, err, grew)
			}
		}
	}},

	{name: "a file cut short, one that stalls, and no answer at all", run: func(t *testing.T, s *linkWorld) {
		_, h := s.on(t, s.client(t, map[string]any{"idle": 100}, nil))
		s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return broken(w) }
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_truncated")
		s.holds = func(_ int, w http.ResponseWriter, r *http.Request) bool { return stalled(w, r) }
		_, err = h.Bytes(bg(), nil, nil)
		refused(t, err, "timeout")
		if limit := err.(*sdk.ProjectNameError).Timeout; "idle" != limit["kind"] {
			t.Errorf("it is over by %v", limit)
		}
		s.states = func(int) map[string]any { return map[string]any{"url": "http://localhost:1/files/take"} }
		_, h = s.on(t, s.client(t, nil, nil))
		if _, err = h.Bytes(bg(), nil, nil); nil == err || -1 != statusOfErr(err) {
			t.Errorf("no answer is status %d: %v", statusOfErr(err), err)
		}
	}},

	{name: "a save that breaks goes on by its link, from the bytes it has", needs: resumes, run: func(t *testing.T, s *linkWorld) {
		s.holds = func(n int, w http.ResponseWriter, _ *http.Request) bool { return 1 == n && broken(w) }
		s.savedAs(t, s.asks(), "1,1", 2)
		next := s.seen(&s.took)[1]
		bare(t, next, "Accept-Encoding", "Range", "If-Range")
		if "bytes=1000-69999" != next.headers.Get("Range") || etag != next.headers.Get("If-Range") {
			t.Errorf("it goes on with %v", next.headers)
		}
	}},

	{name: "one that breaks past the end of its link goes on by another", needs: resumes, again: true, run: func(t *testing.T, s *linkWorld) {
		// A lifetime counts from the answer: the first is over once it is used.
		s.states = func(int) map[string]any { return map[string]any{"expires": 1} }
		s.holds = func(n int, w http.ResponseWriter, _ *http.Request) bool { return 1 == n && broken(w) }
		s.savedAs(t, 2, "1,2", 2)
		s.clear()
		s.states = nil
		s.holds = func(n int, w http.ResponseWriter, _ *http.Request) bool {
			if 2 == n {
				w.WriteHeader(403)
			}
			return 2 == n || (1 == n && broken(w))
		}
		s.savedAs(t, 2, "1,1,2", 3)
	}},

	{name: "one whose next link is refused too asks no further, and keeps what it has", needs: resumes, run: func(t *testing.T, s *linkWorld) {
		s.holds = func(n int, w http.ResponseWriter, _ *http.Request) bool {
			if 1 < n {
				w.WriteHeader(403)
			}
			return 1 < n || broken(w)
		}
		path, _, err := s.save(t, nil, map[string]any{"keepPartial": true})
		refused(t, err, "binary_link_expired")
		if want := [2]int{2 * s.asks(), 2 + s.asks()}; want != s.counts() || 403 != statusOfErr(err) {
			t.Errorf("requests %v, status %d", s.counts(), statusOfErr(err))
		}
		if resume := err.(*sdk.ProjectNameError).Resume; 1000 != asInt(resume["offset"]) || 1 != len(partials(t, filepath.Dir(path))) {
			t.Errorf("kept %v", resume)
		}
	}},

	{name: "a kept part's token holds no link, and goes on in another client by a new one", needs: resumes, run: func(t *testing.T, s *linkWorld) {
		s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return broken(w) }
		path, _, err := s.save(t, map[string]any{"attempts": 1}, map[string]any{"keepPartial": true})
		refused(t, err, "binary_truncated")
		token := throughJSON(t, err.(*sdk.ProjectNameError).Resume)
		if text := jsonText(token); strings.Contains(text, "sig") || strings.Contains(text, "http") {
			t.Errorf("the token is %s", text)
		}
		s.holds = nil
		_, h := s.on(t, s.client(t, nil, nil))
		s.clear()
		if _, err := h.Save(bg(), path, map[string]any{"resume": token}, nil); nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, path, linkFile)
		if got := s.seen(&s.took); 1 != len(got) || "bytes=1000-69999" != got[0].headers.Get("Range") {
			t.Errorf("it goes on with %v", got)
		}
	}},

	{name: "a stream closed before its end lets its connection go", needs: []string{"stream"}, run: func(t *testing.T, s *linkWorld) {
		gone := make(chan bool, 1)
		s.holds = func(_ int, w http.ResponseWriter, r *http.Request) bool {
			gone <- stalled(w, r)
			return true
		}
		_, h := s.on(t, s.client(t, nil, nil))
		reader, err := h.Stream(bg(), nil, nil)
		if nil != err {
			t.Fatal(err)
		}
		reader.Close()
		letGoSoon(t, gone)
	}},

	{name: "a redirect is followed with nothing of the client's, where hosts let it", run: func(t *testing.T, s *linkWorld) {
		s.holds = func(n int, w http.ResponseWriter, r *http.Request) bool {
			if strings.Contains(r.URL.Path, "/back") {
				return false
			}
			http.Redirect(w, r, s.api+"/files/back", http.StatusFound)
			return true
		}
		_, h := s.on(t, s.client(t, nil, nil))
		got, err := h.Bytes(bg(), nil, nil)
		took := s.seen(&s.took)
		if nil != err || !bytes.Equal(got, linkFile) || 2 != len(took) {
			t.Fatalf("%d byte(s), %v, %d request(s)", len(got), err, len(took))
		}
		bare(t, took[1], "Accept-Encoding")
		s.holds = func(_ int, w http.ResponseWriter, r *http.Request) bool {
			http.Redirect(w, r, strings.Replace(s.far, "localhost", "0.0.0.0", 1)+"/files/next", http.StatusFound)
			return true
		}
		_, err = h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_redirect_refused")
	}},

	{name: "a call given up on ends at once, wherever it is", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		gone := make(chan bool, 1)
		for where, phase := range map[string]func(cancel func()){
			"as the file comes": func(cancel func()) {
				s.holds = func(_ int, w http.ResponseWriter, r *http.Request) bool {
					time.AfterFunc(20*time.Millisecond, cancel)
					gone <- stalled(w, r)
					return true
				}
			},
			"in a wait for the file": func(cancel func()) {
				s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool {
					w.Header().Set("Retry-After", "15")
					w.WriteHeader(202)
					time.AfterFunc(20*time.Millisecond, cancel)
					gone <- true
					return true
				}
			},
			"as its link is asked for": func(cancel func()) {
				s.hands = func(_ int, _ http.ResponseWriter, r *http.Request) bool {
					io.Copy(io.Discard, r.Body)
					cancel()
					<-r.Context().Done()
					gone <- true
					return true
				}
			},
		} {
			s.hands, s.holds = nil, nil
			_, h := s.on(t, client)
			if 0 == s.asks() && strings.Contains(where, "link") {
				continue
			}
			gctx, cancel := context.WithCancel(bg())
			phase(cancel)
			before := s.counts()
			inTime(t, func() error {
				_, err := h.Bytes(gctx, nil, nil)
				if "request_aborted" != code(err) {
					return fmt.Errorf("%s: %v", where, err)
				}
				return nil
			})
			cancel()
			letGoSoon(t, gone)
			if after := s.counts(); "as its link is asked for" == where && before[1] != after[1] {
				t.Errorf("%s: the storage was asked", where)
			}
		}
	}},

	{name: "a call that a hook gives up on sends no request for the file", run: func(t *testing.T, s *linkWorld) {
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		_, h := s.on(t, s.client(t, nil, nil))
		client := hooked(s.client(t, nil, nil), func(stage string, _ *sdk.Context) {
			if "PreResponse" == stage {
				cancel()
			}
		})
		if "record" != s.ref.kind {
			_, h = s.on(t, client)
		}
		if "record" == s.ref.kind {
			cancel()
		}
		_, err := h.Bytes(gctx, nil, nil)
		refused(t, err, "request_aborted")
		if 0 != s.counts()[1] {
			t.Errorf("%d request(s) for the file", s.counts()[1])
		}
	}},

	{name: "a call is one run of the pipeline, done after its file", run: func(t *testing.T, s *linkWorld) {
		stages := []string{}
		_, h := s.on(t, hooked(s.client(t, nil, nil), func(stage string, _ *sdk.Context) {
			stages = append(stages, fmt.Sprint(stage, ":", s.counts()[1]))
		}))
		stages = nil
		if _, err := h.Bytes(bg(), nil, nil); nil != err {
			t.Fatal(err)
		}
		if want := "[PrePoint:0 PreSpec:0 PreRequest:0 PreResponse:0 PreResult:1 PreDone:1]"; want != fmt.Sprint(stages) {
			t.Errorf("stages %v", stages)
		}
	}},

	{name: "a wrapper that adds a header to each request fails every leg", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		_, h := s.on(t, client)
		utility := client.GetRootCtx().Utility
		next := utility.Fetcher
		utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
			core.ToMapAny(def["headers"])["x-trace"] = "t1"
			return next(ctx, url, def)
		}
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_link_refused")
		if 0 != s.counts()[1] {
			t.Errorf("%d request(s) for the file", s.counts()[1])
		}
	}},

	{name: "an answer that no file is read from is let go", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		held := heldBodies(client, s.far, nil)
		refusing(s, 202, 403)
		_, h := s.on(t, client)
		if _, err := h.Bytes(bg(), nil, nil); (0 == s.asks()) != (nil != err) || 0 < len(held()) {
			t.Errorf("%v, and the answers %v are held", err, held())
		}
		held, before := heldBodies(client, s.far, errors.New("lost")), s.counts()[1]
		_, h = s.on(t, client)
		if _, err := h.Bytes(bg(), nil, nil); nil == err || 0 < len(held()) || before == s.counts()[1] {
			t.Errorf("%v, and the answers %v are held", err, held())
		}
	}},

	{name: "an error shows no bytes of an answer, nor a place that it names", run: func(t *testing.T, s *linkWorld) {
		s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool {
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Location", s.far+"/files/other?sig="+signature(7))
			w.WriteHeader(500)
			w.Write([]byte("BYTES of a take"))
			return true
		}
		_, h := s.on(t, s.client(t, nil, nil))
		_, err := h.Bytes(bg(), nil, nil)
		if text := errText(err) + jsonText(err); 500 != statusOfErr(err) ||
			strings.Contains(text, "BYTES") || strings.Contains(text, signature(7)) {
			t.Errorf("it shows %s", text)
		}
	}},

	{name: "a save is held to the digest that its link states, over each part of the file", needs: append([]string{"digest"}, resumes...), run: func(t *testing.T, s *linkWorld) {
		onLinks(t, s.ref, map[string]any{"digest": "link.digest"}, func(s *linkWorld) {
			for wrong, file := range [][]byte{linkFile, linkFile[1:]} {
				held := func(path string, err error) {
					if 1 == wrong {
						refused(t, err, "binary_digest_mismatch")
					} else if nil != err {
						t.Error(err)
					} else {
						mustEqualFile(t, path, linkFile)
					}
				}
				s.clear()
				s.states = func(int) map[string]any { return map[string]any{"digest": sha("sha-256", file)} }
				s.holds = func(n int, w http.ResponseWriter, _ *http.Request) bool { return 1 == n && broken(w) }
				path, _, err := s.save(t, nil, nil)
				held(path, err)

				// A part that another call kept counts as well.
				s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return broken(w) }
				path, _, err = s.save(t, map[string]any{"attempts": 1}, map[string]any{"keepPartial": true})
				refused(t, err, "binary_truncated")
				s.holds = nil
				_, h := s.on(t, s.client(t, nil, nil))
				_, err = h.Save(bg(), path, map[string]any{"resume": err.(*sdk.ProjectNameError).Resume}, nil)
				held(path, err)
			}
		})
	}},

	{name: "a link asked for again goes under another key of the feature's own", feature: "idempotency", again: true, run: func(t *testing.T, s *linkWorld) {
		refusing(s, 403)
		made, method := 0, fmt.Sprint(vsGet(s.ref.point, "method"))
		_, h := s.on(t, s.client(t, nil, map[string]any{"idempotency": map[string]any{"active": true, "header": "X-Once",
			"methods": []any{method}, "keygen": func() string { made++; return "key" + strconv.Itoa(made) }}}))
		if _, err := h.Bytes(bg(), nil, nil); nil != err {
			t.Fatal(err)
		}
		asked := s.seen(&s.asked)
		if one, other := asked[0].headers.Get("X-Once"), asked[1].headers.Get("X-Once"); "key1" != one || "key2" != other {
			t.Errorf("asked under %q, then %q", one, other)
		}
	}},

	{name: "the key in place of the program's own is another one each time", again: true, run: func(t *testing.T, s *linkWorld) {
		refusing(s, 403, 200, 403)
		client, keys := s.client(t, nil, nil), map[string]bool{}
		for i := 0; i < 2; i++ {
			_, h := s.on(t, client)
			if _, err := h.Bytes(bg(), nil, map[string]any{"headers": map[string]any{"Idempotency-Key": "mine"}}); nil != err {
				t.Fatal(err)
			}
		}
		for _, req := range s.seen(&s.asked) {
			keys[req.headers.Get("Idempotency-Key")] = true
		}
		if 3 != len(keys) || !keys["mine"] || keys[""] {
			t.Errorf("four requests have the keys %v", keys)
		}
	}},

	{name: "an operation that goes without a key is asked again without one", again: true, run: func(t *testing.T, s *linkWorld) {
		refusing(s, 403)
		_, h := s.on(t, s.client(t, nil, nil))
		if _, err := h.Bytes(bg(), nil, nil); nil != err {
			t.Fatal(err)
		}
		asked := s.seen(&s.asked)
		if !maps.EqualFunc(asked[0].headers, asked[1].headers, func([]string, []string) bool { return true }) {
			t.Errorf("asked with %v, then %v", asked[0].headers, asked[1].headers)
		}
	}},

	{name: "an answer that is a list hands out the link of its first record", again: true, run: func(t *testing.T, s *linkWorld) {
		client, many := s.client(t, nil, nil), 1
		utility := client.GetRootCtx().Utility
		transform := utility.TransformResponse
		utility.TransformResponse = func(ctx *core.Context) any {
			ctx.Result.Resdata = []any{transform(ctx)}[:many]
			return ctx.Result.Resdata
		}
		_, h := s.on(t, client)
		if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
			t.Errorf("%d byte(s), %v", len(got), err)
		}
		many = 0
		_, err := h.Bytes(bg(), nil, nil)
		refused(t, err, "binary_link_missing")
	}},

	{name: "an action is asked for its link, whatever its entity holds", again: true, run: func(t *testing.T, s *linkWorld) {
		onLinks(t, s.ref, map[string]any{}, func(s *linkWorld) {
			ent, h := s.on(t, s.client(t, nil, nil))
			ent.Data(merged(core.ToMapAny(ent.Data()), map[string]any{"link": map[string]any{
				"href": s.far + "/files/take?sig=" + signature(9), "until": "2999-01-01T00:00:00Z"}}))
			if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
				t.Errorf("%d byte(s), %v", len(got), err)
			}
			if "load" != s.ref.kind && 1 != len(s.seen(&s.asked)) {
				t.Errorf("requests %v", s.counts())
			}
		})
	}},

	{name: "each header that a link needs can have a place of its own in the answer", run: func(t *testing.T, s *linkWorld) {
		onLinks(t, s.ref, map[string]any{"headers": map[string]any{"X-Way": "link.method"}}, func(s *linkWorld) {
			s.states = func(int) map[string]any { return map[string]any{"method": "GET"} }
			_, h := s.on(t, s.client(t, nil, nil))
			if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
				t.Errorf("%d byte(s), %v", len(got), err)
			} else if way := s.seen(&s.took)[0].headers.Get("X-Way"); "GET" != way {
				t.Errorf("sent with X-Way %q", way)
			}
		})
	}},

	{name: "a link is found in the answer to each request, in a header too", again: true, run: func(t *testing.T, s *linkWorld) {
		onLinks(t, s.ref, map[string]any{"url": "header:x-link"}, func(s *linkWorld) {
			refusing(s, 403)
			_, h := s.on(t, s.client(t, nil, nil))
			if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) || "1,2" != s.sigs() {
				t.Errorf("%d byte(s), %v, by the links %s", len(got), err, s.sigs())
			}
		})
	}},

	{name: "a link relative to its answer is at the place that a redirect led its request to", again: true, run: func(t *testing.T, s *linkWorld) {
		s.hands = func(_ int, w http.ResponseWriter, r *http.Request) bool {
			at := r.URL.Path
			moved, file := strings.HasPrefix(at, "/moved/"), strings.HasSuffix(at, "/take")
			if moved && file {
				w.Write(linkFile)
			} else if file {
				w.WriteHeader(404)
			} else if !moved {
				http.Redirect(w, r, "/moved"+at, http.StatusTemporaryRedirect)
			}
			return file || !moved
		}
		s.states = func(n int) map[string]any { return map[string]any{"url": "take?sig=" + signature(n)} }
		_, h := s.on(t, s.client(t, nil, nil))
		if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
			t.Errorf("%d byte(s), %v", len(got), err)
		}
	}},

	{name: "at the API what a link states is in place of the client's own, and no hosts hold it", run: func(t *testing.T, s *linkWorld) {
		s.states = func(n int) map[string]any {
			return map[string]any{"url": s.api + "/files/take?sig=" + signature(n), "headers": map[string]any{"X-Canary": "mine"}}
		}
		_, h := s.on(t, s.client(t, map[string]any{"hosts": []any{"files.example.test"}}, nil))
		if _, err := h.Bytes(bg(), nil, nil); nil != err {
			t.Fatal(err)
		}
		if got := s.seen(&s.took)[0].headers; "[mine]" != fmt.Sprint(got["X-Canary"]) || "sid="+ownCookie != got.Get("Cookie") {
			t.Errorf("it is asked with %v", got)
		}
	}},

	{name: "a link's own credential is sent as it states it, and its refusal refreshes no token", feature: "secrets", run: func(t *testing.T, s *linkWorld) {
		if nil == testsupport.AtHome(core.ToMapAny(binaryConfig["options"]))["auth"] {
			t.Skip("this SDK declares no credential")
		}
		features := map[string]any{"binary": map[string]any{"active": true}, "secrets": map[string]any{"active": true,
			"exchange": map[string]any{"active": true, "refresh": "cred-w8Vz4Cs6", "url": s.api + "/token", "statuses": []any{401, 403}}}}
		if featured("retry") {
			features["retry"] = map[string]any{"active": false}
		}
		own := testsupport.Credential(ownUser, ownPass)
		own["base"], own["path"], own["feature"] = s.api, map[string]any{"prefix": "", "suffix": ""}, features
		testsupport.Place(own, "auth.active", true)
		if own = testsupport.Keyed(testsupport.Filled(testsupport.Translated(own))); nil == own {
			t.Skip("this SDK declares no scheme that places a credential alone")
		}
		client, err := sdk.NewProjectNameSDK(own)
		if nil != err {
			t.Fatal(err)
		}
		// Where the client's own credential goes, a link's can as well.
		client.Direct(map[string]any{"path": "/files/take"})
		sent, headers := s.seen(&s.took)[0], map[string]any{}
		theirs := strings.NewReplacer(ownSecrets[2], "cred-x9Kd2Lm5", ownUser, "cred-x9Kd2Lm5", ownPass, "cred-x9Kd2Lm5")
		for name, values := range sent.headers {
			if stated := theirs.Replace(values[0]); stated != values[0] {
				headers[name] = stated
			}
		}
		url, refreshed := theirs.Replace(sent.url), 0
		if url == sent.url && 0 == len(headers) {
			t.Fatal("no credential is sent")
		}
		s.states = func(int) map[string]any { return map[string]any{"url": s.api + url, "headers": headers} }
		s.hands = func(_ int, w http.ResponseWriter, r *http.Request) bool {
			if "/token" == r.URL.Path {
				refreshed++
				w.Header().Set("Content-Type", "application/json")
				w.Write([]byte(`{"access_token":"cred-y1Le3Mn6"}`))
			}
			return "/token" == r.URL.Path
		}
		refusing(s, 401, 401, 401)
		_, h := s.on(t, client)
		s.clear()
		if _, err := h.Bytes(bg(), nil, nil); nil == err || 0 != refreshed || 1+s.asks() != s.counts()[1] {
			t.Errorf("%v, %d token(s), %v", err, refreshed, s.counts())
		}
		for _, req := range s.seen(&s.took) {
			if url != req.url || slices.ContainsFunc(ownSecrets[:3], func(one string) bool { return strings.Contains(jsonText(req.headers), one) }) {
				t.Errorf("it is asked at %s with %v", req.url, req.headers)
			}
			for name, value := range headers {
				if value != req.headers.Get(name) {
					t.Errorf("%s is %s", name, req.headers.Get(name))
				}
			}
		}
	}},

	{name: "a wrapper that builds each request anew leaves the file's outside the deadline", feature: "timeout", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, map[string]any{"timeout": map[string]any{"active": true, "ms": 400}})
		utility := client.GetRootCtx().Utility
		next := utility.Fetcher
		utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
			anew := maps.Clone(def)
			delete(anew, "transfer")
			return next(ctx, url, anew)
		}
		s.holds = func(int, http.ResponseWriter, *http.Request) bool { time.Sleep(700 * time.Millisecond); return false }
		for _, at := range []string{s.far, s.api} {
			s.states = func(n int) map[string]any { return map[string]any{"url": at + "/files/take?sig=" + signature(n)} }
			_, h := s.on(t, client)
			if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
				t.Errorf("%d byte(s), %v", len(got), err)
			}
		}
	}},

	{name: "calls of one client at once take a link each", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		var wg sync.WaitGroup
		errs := make([]error, 8)
		for i := range errs {
			_, h := s.on(t, client)
			wg.Add(1)
			go func(i int) {
				defer wg.Done()
				got, err := h.Bytes(bg(), nil, nil)
				if nil == err && !bytes.Equal(got, linkFile) {
					err = fmt.Errorf("read %d byte(s)", len(got))
				}
				errs[i] = err
			}(i)
		}
		wg.Wait()
		sigs := strings.Split(s.sigs(), ",")
		slices.Sort(sigs)
		if err := errors.Join(errs...); nil != err || 8 != len(slices.Compact(sigs)) {
			t.Errorf("%v, by the links %v", err, sigs)
		}
	}},

	{name: "what a wrapper of a program's own sends once its call is over is as bare", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		utility, release, late := client.GetRootCtx().Utility, make(chan bool), make(chan bool)
		next := utility.Fetcher
		utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
			if !strings.HasPrefix(url, s.far) {
				return next(ctx, url, def)
			}
			go func() {
				<-release
				next(ctx, url, def)
				close(late)
			}()
			return nil, errors.New("given up")
		}
		_, h := s.on(t, client)
		if _, err := h.Bytes(bg(), nil, nil); nil == err {
			t.Fatal("the call was to fail")
		}
		close(release)
		<-late
		for _, req := range s.seen(&s.took) {
			bare(t, req, "Accept-Encoding")
		}
		if 1 != s.counts()[1] {
			t.Errorf("%d request(s) for the file", s.counts()[1])
		}
	}},

	{name: "of an operation's endpoints, the one that states the link is asked", again: true, run: func(t *testing.T, s *linkWorld) {
		s.routed(func(point map[string]any) []any {
			return []any{merged(point, map[string]any{"links": nil}), point}
		}, func() {
			_, h := s.on(t, s.client(t, nil, nil))
			if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
				t.Errorf("%d byte(s), %v", len(got), err)
			}
		})
	}},

	{name: "a proxy is sent its own header with a request at a link, and nothing else", feature: "proxy", run: func(t *testing.T, s *linkWorld) {
		hop := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(s.far, r.URL.Host) {
				s.answerFar(w, r)
			} else {
				s.answerAPI(w, r)
			}
		}))
		defer hop.Close()
		_, h := s.on(t, s.client(t, nil, map[string]any{"proxy": map[string]any{"active": true,
			"url": strings.Replace(hop.URL, "//", "//puser:pw-e2Hc7Dv5@", 1)}}))
		got, err := h.Bytes(bg(), nil, nil)
		if nil != err || !bytes.Equal(got, linkFile) {
			t.Fatalf("%d byte(s), %v", len(got), err)
		}
		req := s.seen(&s.took)[0]
		bare(t, req, "Accept-Encoding", "Proxy-Authorization")
		if "" == req.headers.Get("Proxy-Authorization") {
			t.Error("the proxy was sent no credential of its own")
		}
	}},

	{name: "in test mode a file cut short goes on by its link", needs: resumes, run: func(t *testing.T, s *linkWorld) {
		client := s.offline(map[string]any{"body": map[string]any{"cut": map[string]any{"after": 1000}}})
		_, h := s.on(t, client)
		path := filepath.Join(tmpdir(t), "own.bin")
		if _, err := h.Save(bg(), path, nil, nil); nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, path, linkFile)
	}},

	{name: "in test mode the slot is read by a link to no real host, signed for it alone", run: func(t *testing.T, s *linkWorld) {
		client := s.offline(nil)
		_, h := s.on(t, client)
		if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
			t.Fatalf("%d byte(s), %v", len(got), err)
		}
		link, err := h.Link(bg(), "read", nil, nil)
		if nil != err {
			t.Fatal(err)
		}
		url := link["url"].(string)
		if !strings.Contains(url, ".invalid/") || "GET" != link["method"] || "" == link["expires"] {
			t.Errorf("the link is %v", link)
		}
		for _, one := range []string{url, strings.Replace(url, "/p1/", "/p2/", 1), strings.Replace(url, "expires=", "expires=9", 1)} {
			by, err := client.Binary.Link(one, nil)
			if nil != err {
				t.Fatal(err)
			}
			got, err := by.Bytes(bg(), nil, nil)
			if one == url && (nil != err || !bytes.Equal(got, linkFile)) {
				t.Errorf("%d byte(s), %v", len(got), err)
			} else if one != url && (403 != statusOfErr(err) || "binary_link_expired" != code(err)) {
				t.Errorf("another link gave %v", err)
			}
		}
		if [2]int{} != s.counts() {
			t.Errorf("requests %v", s.counts())
		}
	}},

	{name: "in test mode a plain call answers the link as data, its end as the model names it", run: func(t *testing.T, s *linkWorld) {
		lasts := func(from, to int64) func(any) bool {
			return func(value any) bool { n := int64(asInt(value)); return from < n && n <= to }
		}
		now := time.Now().Unix()
		forms := map[string]func(any) bool{"link.expires_in": lasts(0, 86400), "link.until": func(value any) bool {
			at, err := time.Parse(time.RFC3339, fmt.Sprint(value))
			return nil == err && lasts(now, now+86400)(at.Unix())
		}}
		for _, field := range vsGet(binaryConfig, "entity", s.ref.entity, "fields").([]any) {
			if kind := fmt.Sprint(vsGet(field, "type")); "`$INTEGER`" == kind || "`$NUMBER`" == kind {
				forms[fmt.Sprint(vsGet(field, "name"))] = lasts(now, now+86400)
			}
		}
		for path, fits := range forms {
			onLinks(t, s.ref, map[string]any{"url": "header:x-link", "expires": path}, func(s *linkWorld) {
				client := s.offline(nil)
				got, err := core.RunBinaryOp(entityOf(client, s.ref.accessor), s.ref.op,
					merged(callArgs(s.ref.slot), map[string]any{"id": "p1"}), nil)
				if nil != err {
					t.Fatal(err)
				}
				if list, ok := got.([]any); ok {
					got = list[0]
				}
				ent := got.(sdk.ProjectNameEntityBase)
				if value := vsGet(ent.Data(), strings.Split(path, ".")...); !fits(value) {
					t.Errorf("%s is %v", path, value)
				}
				if "record" != s.ref.kind {
					_, h := s.on(t, client)
					if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
						t.Errorf("by a header: %d byte(s), %v", len(got), err)
					}
				}
			})
		}
	}},
}

// A save goes on with these.
var resumes = []string{"fs", "resume"}

// A client in test mode, whose slot holds the file.
func (s *linkWorld) offline(net map[string]any) *sdk.ProjectNameSDK {
	name, media := s.ref.slot.slot, vsGet(s.facts[0], "media")
	if "" == name {
		name = "$body"
	}
	if text, _ := media.(string); "" == text || strings.Contains(text, "*") {
		media = "application/octet-stream"
	}
	held := func(value map[string]any) map[string]any {
		return map[string]any{s.ref.entity: map[string]any{"p1": value}}
	}
	return sdk.TestSDK(map[string]any{"net": net, "entity": held(merged(params(s.ref.point), map[string]any{"id": "p1"})),
		"binary": held(map[string]any{name: map[string]any{"data": string(linkFile), "type": media}}),
	}, atPath(map[string]any{"feature": map[string]any{"binary": map[string]any{"active": true}}}))
}

var linkWrites = []linkTest{
	{name: "each thing that holds a file is sent as it is, with its length", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		ent, h := s.on(t, client)
		for i, given := range fileSources(t, linkFile) {
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			got, err := h.Put(bg(), source, nil, nil)
			if nil != err || ent != got {
				t.Fatalf("%s: %v %v", given.name, got, err)
			}
			req := s.seen(&s.took)[i]
			if "PUT" != req.method || !bytes.Equal(req.body, linkFile) || given.length != req.length {
				t.Errorf("%s: %s of %d byte(s), stated as %d", given.name, req.method, len(req.body), req.length)
			}
			bare(t, req, fileHeaders...)
			if info := infoOf(t, h); size != asInt(info["size"]) || etag != info["etag"] || 200 != asInt(info["status"]) {
				t.Errorf("%s: info %v", given.name, info)
			}
		}
		texts := map[any]string{"héllo": "héllo", "": ""}
		if has["stream"] {
			empty, err := client.Binary.Stream(strings.NewReader(""), map[string]any{"size": 0})
			if nil != err {
				t.Fatal(err)
			}
			texts[empty] = ""
		}
		for source, text := range texts {
			if _, err := h.Put(bg(), source, nil, nil); nil != err {
				t.Fatal(err)
			}
			took := s.seen(&s.took)
			req := took[len(took)-1]
			if text != string(req.body) || int64(len(text)) != req.length || strconv.Itoa(len(text)) != req.headers.Get("Content-Length") {
				t.Errorf("%q is sent as %q of %d", text, req.body, req.length)
			}
		}
	}},

	{name: "the answer to each request is let go", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		held := heldBodies(client, s.far, nil)
		refusing(s, 403)
		_, h := s.on(t, client)
		if _, err := h.Put(bg(), linkFile, nil, nil); (0 == s.asks()) != (nil != err) || 0 < len(held()) {
			t.Errorf("%v, and the answers %v are held", err, held())
		}
	}},

	{name: "a file of 64 MB is sent in constant memory", run: func(t *testing.T, s *linkWorld) {
		hash := sha256.New()
		s.holds = func(_ int, _ http.ResponseWriter, r *http.Request) bool {
			hash.Reset()
			io.Copy(hash, r.Body)
			return true
		}
		client := s.client(t, nil, nil)
		_, h := s.on(t, client)
		sources := hugeSources(t, client)
		if has["stream"] {
			sources["a stream"], _ = client.Binary.Stream(huge(), nil)
		}
		for name, source := range sources {
			grew, err := heapGrowth(func() error {
				_, err := h.Put(bg(), source, nil, nil)
				return err
			})
			if nil != err || hugeSum() != hex.EncodeToString(hash.Sum(nil)) || 16<<20 < grew {
				t.Errorf("%s: %v, the heap grew by %d", name, err, grew)
			}
		}
	}},

	{name: "what is no file, or cannot be sent, is refused before a link is asked for", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		_, h := s.on(t, client)
		for _, source := range []any{nil, 7, map[string]any{}} {
			_, err := h.Put(bg(), source, nil, nil)
			refused(t, err, "binary_source_refused")
		}
		_, err := h.Put(bg(), linkFile, map[string]any{"digest": "sha-256"}, nil)
		refused(t, err, "binary_link_refused")
		if has["stream"] {
			source, _ := client.Binary.Stream(bytes.NewBuffer(linkFile), nil)
			if _, err := source.Open(); nil != err {
				t.Fatal(err)
			}
			_, err = h.Put(bg(), source, nil, nil)
			refused(t, err, "binary_source_spent")
		}
		if [2]int{} != s.counts() {
			t.Errorf("requests %v", s.counts())
		}
	}},

	{name: "a link that is refused is asked for again, with what can be sent again", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		s.holds = func(n int, w http.ResponseWriter, r *http.Request) bool {
			if 1 == n {
				s.kept(&s.took, n, r)
				w.WriteHeader(403)
			}
			return 1 == n
		}
		for _, given := range fileSources(t, linkFile) {
			_, h := s.on(t, client)
			s.clear()
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			seen := []map[string]any{}
			_, err = h.Put(bg(), source, nil, map[string]any{"progress": func(p map[string]any) { seen = append(seen, p) }})
			took := s.seen(&s.took)
			if !given.again || "record" == s.ref.kind {
				refused(t, err, "binary_link_expired")
				if 403 != statusOfErr(err) || 1 != len(took) {
					t.Errorf("%s: status %d after %d request(s)", given.name, statusOfErr(err), len(took))
				}
				continue
			}
			if nil != err || "1,2" != s.sigs() || !bytes.Equal(took[0].body, linkFile) || !bytes.Equal(took[1].body, linkFile) {
				t.Fatalf("%s: %v, by the links %s", given.name, err, s.sigs())
			}
			if last := seen[len(seen)-1]; 2 != asInt(last["attempt"]) || size != asInt(last["count"]) || "write" != last["direction"] {
				t.Errorf("%s: the last progress is %v", given.name, last)
			}
		}
	}},

	{name: "a source that fails, or is not as long as it says, ends the call by its own error", needs: []string{"stream"}, run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		_, h := s.on(t, client)
		for name, given := range map[string]struct {
			from io.Reader
			opts map[string]any
		}{
			"failed while it was sent": {io.MultiReader(bytes.NewReader(linkFile[:9]), brokenReader{}), nil},
			"gave 70000 of the 70009":  {bytes.NewBuffer(linkFile), map[string]any{"size": size + 9}},
			"more":                     {bytes.NewBuffer(linkFile), map[string]any{"size": size - 9}},
			"more than the 0 bytes":    {bytes.NewBuffer(linkFile), map[string]any{"size": 0}},
			"failed while":             {brokenReader{}, map[string]any{"size": 0}},
		} {
			from := &closingBody{Reader: given.from}
			source, err := client.Binary.Stream(from, given.opts)
			if nil != err {
				t.Fatal(err)
			}
			_, err = h.Put(bg(), source, nil, nil)
			refused(t, err, "binary_source_refused")
			if !strings.Contains(err.Error(), name) || -1 != statusOfErr(err) || !from.wasClosed() {
				t.Errorf("%s: %v, status %d, closed %v", name, err, statusOfErr(err), from.wasClosed())
			}
		}
		for _, req := range s.seen(&s.took) {
			if 0 == req.length {
				t.Error("a file of no bytes is sent")
			}
		}
	}},

	{name: "a stream is let go at each end of its call", needs: []string{"stream"}, run: func(t *testing.T, s *linkWorld) {
		cancel := func() {}
		fails := func(w http.ResponseWriter) bool {
			w.WriteHeader(500)
			return true
		}
		for want, begin := range map[string]func(){
			"success":             func() {},
			"binary_link_refused": func() { s.states = func(int) map[string]any { return map[string]any{"method": "GET"} } },
			"binary_link_failed":  func() { s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return fails(w) } },
			"request_status":      func() { s.hands = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return fails(w) } },
			"request_aborted": func() {
				s.holds = func(_ int, _ http.ResponseWriter, _ *http.Request) bool {
					cancel()
					return false
				}
			},
		} {
			if "request_status" == want && "record" == s.ref.kind {
				continue
			}
			s.states, s.hands, s.holds = nil, nil, nil
			client := s.client(t, nil, nil)
			gctx, stop := context.WithCancel(bg())
			cancel = stop
			begin()
			_, h := s.on(t, client)
			from := &closingBody{Reader: io.LimitReader(&patterned{}, 1<<20)}
			source, err := client.Binary.Stream(from, nil)
			if nil != err {
				t.Fatal(err)
			}
			_, err = h.Put(gctx, source, nil, nil)
			if got := code(err); want != got && !("success" == want && nil == err) {
				t.Errorf("expected %s, got %v", want, err)
			}
			settle(from.wasClosed)
			if !from.wasClosed() {
				t.Errorf("%s: the stream is held", want)
			}
			stop()
		}
	}},

	{name: "a far end that does not answer, and an answer that is lost, have no status", run: func(t *testing.T, s *linkWorld) {
		silent := func(_ int, _ http.ResponseWriter, r *http.Request) bool {
			io.Copy(io.Discard, r.Body)
			<-r.Context().Done()
			return true
		}
		lost := func(_ int, _ http.ResponseWriter, r *http.Request) bool {
			io.Copy(io.Discard, r.Body)
			panic(http.ErrAbortHandler)
		}
		client := s.client(t, map[string]any{"connect": 200, "idle": 200}, nil)
		for _, given := range fileSources(t, linkFile) {
			for _, holds := range []answering{silent, lost} {
				_, h := s.on(t, client)
				s.clear()
				s.holds = holds
				source, err := given.make(client)
				if nil != err {
					t.Fatal(err)
				}
				if _, err = h.Put(bg(), source, nil, nil); nil == err || -1 != statusOfErr(err) || 1 != len(s.seen(&s.took)) {
					t.Errorf("%s: %v, after %d request(s)", given.name, err, len(s.seen(&s.took)))
				}
			}
		}
	}},

	{name: "a file's request is tried again only where that stores it once", feature: "retry", run: func(t *testing.T, s *linkWorld) {
		s.holds = func(n int, w http.ResponseWriter, r *http.Request) bool {
			if 1 == n {
				s.kept(&s.took, n, r)
				w.WriteHeader(503)
			}
			return 1 == n
		}
		client := s.client(t, nil, map[string]any{"retry": map[string]any{"active": true,
			"delay": map[string]any{"min": 1, "max": 2}}})
		for _, method := range []string{"PUT", "POST", "PATCH"} {
			s.states = func(int) map[string]any { return map[string]any{"method": method} }
			for _, given := range fileSources(t, linkFile) {
				_, h := s.on(t, client)
				s.clear()
				source, err := given.make(client)
				if nil != err {
					t.Fatal(err)
				}
				_, err = h.Put(bg(), source, nil, nil)
				took := s.seen(&s.took)
				if again := "PUT" == method && given.again; again != (nil == err) || again != (2 == len(took)) ||
					!bytes.Equal(took[len(took)-1].body, linkFile) {
					t.Errorf("%s of %s: %v, after %d request(s)", method, given.name, err, len(took))
				}
			}
		}
	}},

	{name: "a redirect is followed with the file at the link's own origin, and no other way", run: func(t *testing.T, s *linkWorld) {
		client := s.client(t, nil, nil)
		for _, turn := range []struct {
			status     int
			to, method string
			followed   bool
		}{{307, "/files/next", "PUT", true}, {308, "/files/next", "POST", true}, {302, "/files/next", "POST", false},
			{301, "/files/next", "POST", false}, {307, s.api + "/files/back", "PUT", false}} {
			s.clear()
			s.states = func(int) map[string]any { return map[string]any{"method": turn.method} }
			s.holds = func(n int, w http.ResponseWriter, r *http.Request) bool {
				if 1 == n {
					s.kept(&s.took, n, r)
					w.Header().Set("Location", turn.to)
					w.WriteHeader(turn.status)
				}
				return 1 == n
			}
			_, h := s.on(t, client)
			_, err := h.Put(bg(), linkFile, nil, nil)
			took := s.seen(&s.took)
			if !turn.followed {
				refused(t, err, "binary_redirect_refused")
				if 1 != len(took) {
					t.Errorf("%d to %s: %d request(s)", turn.status, turn.to, len(took))
				}
				continue
			}
			if nil != err || 2 != len(took) || turn.method != took[1].method || !bytes.Equal(took[1].body, linkFile) {
				t.Fatalf("%d to %s: %v, %d request(s)", turn.status, turn.to, err, len(took))
			}
			bare(t, took[1], fileHeaders...)
		}
	}},

	{name: "a link that states form fields takes the file after them, in a form", needs: []string{"form"}, run: func(t *testing.T, s *linkWorld) {
		s.states = func(int) map[string]any {
			return map[string]any{"fields": map[string]any{"key": "take/1", "policy": "cG9saWN5", "size": 7}}
		}
		client := s.client(t, nil, nil)
		for i, given := range fileSources(t, linkFile) {
			_, h := s.on(t, client)
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			seen := []map[string]any{}
			_, err = h.Put(bg(), source, nil, map[string]any{"progress": func(p map[string]any) { seen = append(seen, p) }})
			if nil != err {
				t.Fatal(err)
			}
			req := s.seen(&s.took)[i]
			bare(t, req, fileHeaders...)
			if "POST" != req.method || (-1 == given.length) != (-1 == req.length) || (-1 != req.length && int64(len(req.body)) != req.length) {
				t.Errorf("%s: %s of %d byte(s), stated as %d", given.name, req.method, len(req.body), req.length)
			}
			_, mark, _ := strings.Cut(req.headers.Get("Content-Type"), "boundary=")
			form, parts := multipart.NewReader(bytes.NewReader(req.body), mark), []string{}
			for {
				part, err := form.NextPart()
				if nil != err {
					break
				}
				body, _ := io.ReadAll(part)
				if bytes.Equal(body, linkFile) {
					body = []byte("the file")
				}
				parts = append(parts, part.FormName()+"="+string(body))
			}
			if want := "[key=take/1 policy=cG9saWN5 size=7 file=the file]"; want != fmt.Sprint(parts) {
				t.Errorf("%s: the form holds %v", given.name, parts)
			}
			if last := seen[len(seen)-1]; size != asInt(last["count"]) || size != asInt(infoOf(t, h)["size"]) {
				t.Errorf("%s: the last progress is %v, info %v", given.name, last, infoOf(t, h))
			}
		}
	}},

	{name: "a call given up on ends at once, as its file goes and as its source stalls", run: func(t *testing.T, s *linkWorld) {
		gone := make(chan bool, 1)
		client := s.client(t, nil, nil)
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		s.holds = func(_ int, _ http.ResponseWriter, r *http.Request) bool {
			io.Copy(io.Discard, r.Body)
			cancel()
			<-r.Context().Done()
			gone <- true
			return true
		}
		_, h := s.on(t, client)
		inTime(t, func() error {
			if _, err := h.Put(gctx, linkFile, nil, nil); "request_aborted" != code(err) {
				return fmt.Errorf("as its file goes: %v", err)
			}
			return nil
		})
		letGoSoon(t, gone)
		if !has["stream"] {
			return
		}
		s.holds = nil
		stalling, stop := context.WithCancel(bg())
		defer stop()
		from, to := io.Pipe()
		go func() {
			to.Write(linkFile[:1000])
			stop()
		}()
		_, h = s.on(t, client)
		inTime(t, func() error {
			if _, err := h.Put(stalling, from, nil, nil); "request_aborted" != code(err) {
				return fmt.Errorf("as its source stalls: %v", err)
			}
			return nil
		})
		if _, err := to.Write(linkFile[:9]); !errors.Is(err, io.ErrClosedPipe) {
			t.Errorf("the source is held: %v", err)
		}
	}},

	{name: "the operation that ends a write is a call of its own, once the file is there", needs: []string{"end"}, run: func(t *testing.T, s *linkWorld) {
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		done := []string{}
		client := hooked(s.client(t, nil, nil), func(stage string, _ *sdk.Context) {
			if "PreDone" == stage || "PrePoint" == stage {
				done = append(done, fmt.Sprint(stage, ":", s.counts()[1]))
			}
		})
		ent, h := s.on(t, client)
		done = nil
		ctrl := map[string]any{"headers": map[string]any{"x-call": "c1"}, "explain": map[string]any{}}
		if got, err := h.Put(bg(), linkFile, nil, ctrl); nil != err || ent != got {
			t.Fatal(err)
		}
		asked := s.seen(&s.asked)
		if explained := vsGet(ctrl["explain"], "fetchdef", "url"); strings.HasSuffix(fmt.Sprint(explained), asked[len(asked)-1].url) {
			t.Errorf("it explains %v", explained)
		}
		if "[PrePoint:0 PreDone:1 PrePoint:1 PreDone:1]" != fmt.Sprint(done) || "c1" != asked[len(asked)-1].headers.Get("X-Call") {
			t.Errorf("stages %v, the last request %v", done, asked[len(asked)-1])
		}
		// Given up on as it is asked for, the file is there and the call is not done.
		_, h = s.on(t, client)
		s.clear()
		s.hands = func(n int, _ http.ResponseWriter, r *http.Request) bool {
			if n <= s.asks() {
				return false
			}
			io.Copy(io.Discard, r.Body)
			cancel()
			<-r.Context().Done()
			return true
		}
		inTime(t, func() error {
			_, err := h.Put(gctx, linkFile, nil, nil)
			if "request_aborted" != code(err) || 1 != s.counts()[1] {
				return fmt.Errorf("%v, after %v request(s)", err, s.counts())
			}
			return nil
		})
	}},

	{name: "in test mode what is put at a link is kept, and is none to read by", run: func(t *testing.T, s *linkWorld) {
		client := s.offline(nil)
		_, h := s.on(t, client)
		kept := func(length int) {
			t.Helper()
			for _, feature := range client.Features {
				if mock, ok := feature.(interface{ Slots() map[string]any }); ok {
					if got := vsGet(mock.Slots(), s.ref.entity, "p1", s.ref.slot.slot); length != asInt(vsGet(got, "size")) {
						t.Errorf("the slot holds %v", got)
					}
				}
			}
		}
		source := any("another take")
		if has["stream"] {
			source = strings.NewReader("another take")
		}
		if _, err := h.Put(bg(), source, nil, nil); nil != err {
			t.Fatal(err)
		}
		kept(12)
		link, err := h.Link(bg(), "write", nil, nil)
		if nil != err {
			t.Fatal(err)
		}
		by, err := client.Binary.Link(link["url"].(string), nil)
		if nil != err {
			t.Fatal(err)
		}
		if got, err := by.Put(bg(), "one more", nil, nil); nil != err || by != got {
			t.Fatalf("%v %v", got, err)
		}
		kept(8)
		_, err = by.Bytes(bg(), nil, nil)
		refused(t, err, "binary_link_expired")
	}},

	{name: "in test mode a file in a form is kept without the form", needs: []string{"form"}, run: func(t *testing.T, s *linkWorld) {
		client := s.offline(nil)
		_, h := s.on(t, client)
		link, err := h.Link(bg(), "write", nil, nil)
		if nil != err || "POST" != link["method"] || nil == vsGet(link, "fields", "key") {
			t.Fatalf("the link is %v, %v", link, err)
		}
		if _, err := h.Put(bg(), client.Binary.Bytes("another take", map[string]any{"type": "audio/x-take"}), nil, nil); nil != err {
			t.Fatal(err)
		}
		for _, feature := range client.Features {
			if mock, ok := feature.(interface{ Slots() map[string]any }); ok {
				if got := vsGet(mock.Slots(), s.ref.entity, "p1", s.ref.slot.slot); 12 != asInt(vsGet(got, "size")) || "audio/x-take" != vsGet(got, "type") {
					t.Errorf("the slot holds %v", got)
				}
			}
		}
		by, err := client.Binary.Link(link["url"].(string), map[string]any{
			"headers": map[string]any{"content-type": "multipart/form-data; boundary=x"}})
		if nil != err {
			t.Fatal(err)
		}
		if _, err = by.Put(bg(), "--x--", nil, nil); 400 != statusOfErr(err) {
			t.Errorf("a form without the file gave %v", err)
		}
	}},
}

// Every slot by the links that the model itself states.
func modelLinks(t *testing.T, s *linkWorld) {
	fact, client := s.facts[0], s.client(t, nil, nil)
	_, h := s.on(t, client)
	names := slices.Clone(fileHeaders)
	if "read" == s.ref.way {
		names = []string{"Accept-Encoding"}
	}
	for _, stated := range []any{vsGet(fact, "headers"), vsGet(fact, "send", "headers")} {
		for name := range core.ToMapAny(stated) {
			names = append(names, http.CanonicalHeaderKey(name))
		}
	}
	asked := s.asks()
	if "read" == s.ref.way {
		if got, err := h.Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
			t.Fatalf("%d byte(s), %v", len(got), err)
		}
	} else {
		if _, err := h.Put(bg(), linkFile, nil, nil); nil != err {
			t.Fatal(err)
		}
		if nil != s.ref.complete {
			asked++
		}
		if !bytes.Contains(s.seen(&s.took)[0].body, linkFile) {
			t.Error("the file did not come")
		}
	}
	if want := [2]int{asked, 1}; want != s.counts() {
		t.Errorf("requests %v, not %v", s.counts(), want)
	}
	bare(t, s.seen(&s.took)[0], names...)
}

// A file that states no type has the one that the slot's own operation declares, by the
// link as well.
func declaredType(t *testing.T, s *linkWorld) {
	for _, point := range opPoints(s.ref.entity, directOps(s.ref)[0]) {
		want, _ := vsGet(point, "body", "media").(string)
		if s.ref.slot.slot != action(point) {
			continue
		} else if "" == want || strings.Contains(want, "*") {
			want = "audio/other"
		}
		s.made.client = s.client(t, nil, nil)
		s.made.ent, _ = s.on(t, s.made.client)
		s.made.kase["slot"] = map[string]any{"direct": 1}
		h, err := s.handleOf(s.made, nil)
		if nil == err {
			_, err = h.(*codec.BinaryHandle).Put(bg(), linkFile, nil, nil)
		}
		if nil != err {
			t.Fatal(err)
		}
		if got := s.seen(&s.took)[0].headers.Get("Content-Type"); want != got {
			t.Errorf("its type is %s, not %s", got, want)
		}
		return
	}
}

// The operation that a write goes by: the slot's own up to its limit, if it has one.
func byLimit(t *testing.T, s *linkWorld) {
	client := s.client(t, nil, nil)
	name, slot := s.ref.slot.slot, codec.BinarySlot{Action: s.ref.slot.slot, Write: directOps(s.ref)[0],
		Link: map[string]codec.SlotLink{"write": {Op: s.ref.op, Action: action(s.ref.point), Session: []string{"tus"}}}}
	on := func(defs map[string]codec.BinarySlot) *codec.BinaryHandle {
		ent, _ := s.on(t, client)
		ctx := client.GetUtility().MakeContext(map[string]any{"entity": ent}, client.GetRootCtx())
		return codec.NewBinaryHandle(ent, client, ctx, defs, name)
	}
	for _, one := range []struct {
		most   int64
		bytes  bool
		byLink bool
	}{{0, true, false}, {size, true, false}, {size - 1, true, true}, {size, false, false}, {size - 1, false, true}} {
		source := any(linkFile)
		if !one.bytes {
			source = bytes.NewReader(linkFile)
		}
		slot.Max = one.most
		h := on(map[string]codec.BinarySlot{name: slot})
		s.clear()
		if _, err := h.Put(bg(), source, map[string]any{"size": size}, nil); nil != err {
			t.Error(err)
		}
		if asked := s.seen(&s.asked); 0 == len(asked) || one.byLink == bytes.Contains(asked[0].body, linkFile) {
			t.Errorf("%+v: %d request(s), the first with %d byte(s)", one, len(asked), len(asked[0].body))
		}
	}
	h := on(nil)
	_, err := h.Bytes(bg(), nil, nil)
	refused(t, err, "binary_slot_unknown")
	_, err = h.Put(bg(), linkFile, map[string]any{"resume": map[string]any{}}, nil)
	refused(t, err, "binary_slot_unknown")
	_, err = h.Link(bg(), "write", nil, nil)
	refused(t, err, "binary_slot_unknown")
}

func TestBinaryIndirect(t *testing.T) {
	skipWithoutSlot(t)
	all, why := linkSlots(nil), ""
	if !has["indirect"] {
		why = "this SDK does not have the indirect plugin active"
	} else if 0 == len(all) {
		why = "this SDK declares no slot that a link moves"
	}
	lacking(t, "indirect", why)
	can := maps.Clone(has)
	can["form"] = nil != probe.GetRootCtx().Utility.Codec.Multipart
	cases, ran := []kase{}, map[string]bool{}
	add := func(ref linkSlot, name string, facts map[string]any, run func(t *testing.T, s *linkWorld)) {
		cases = append(cases, kase{label(ref.slot) + " " + ref.way + ": " + name, func(t *testing.T, _ *listener) {
			onLinks(t, ref, facts, func(s *linkWorld) { run(t, s) })
		}})
	}
	for _, ref := range all {
		if 0 < len(directOps(ref)) {
			if "write" == ref.way {
				add(ref, "a file without a type has its own operation's", map[string]any{"media": "audio/other"}, declaredType)
				add(ref, "its own operation takes a file up to the slot's limit", map[string]any{}, byLimit)
			}
			continue
		}
		add(ref, "its file goes by the link that the model states", nil, modelLinks)
		if kind := ref.way + ref.kind; ran[kind] {
			continue
		} else {
			ran[kind] = true
		}
		for _, one := range map[string][]linkTest{"read": linkReads, "write": linkWrites}[ref.way] {
			facts := map[string]any{}
			if slices.Contains(one.needs, "form") {
				facts["fields"] = "link.fields"
			}
			if slices.Contains(one.needs, "end") {
				facts["complete"] = ref.complete
			}
			can["end"] = nil != ref.complete
			lacks := slices.ContainsFunc(one.needs, func(name string) bool { return !can[name] })
			if !lacks && ("" == one.feature || featured(one.feature)) && (!one.again || "record" != ref.kind) {
				add(ref, one.name, facts, one.run)
			}
		}
	}
	runBlock(t, "indirect", cases)
}

// Runs a case with a link that no operation of the API handed out.
func ownLink(run func(t *testing.T, s *linkWorld, url string)) func(t *testing.T, _ *listener) {
	return func(t *testing.T, _ *listener) {
		onLinks(t, linkSlot{}, map[string]any{}, func(s *linkWorld) {
			run(t, s, s.far+"/files/take?sig="+signature(1))
		})
	}
}

func linkTo(t *testing.T, client *sdk.ProjectNameSDK, url string, opts map[string]any) core.BinaryFar {
	t.Helper()
	by, err := client.Binary.Link(url, opts)
	if nil != err {
		t.Fatal(err)
	}
	return by
}

var ownLinks = []kase{
	{"each way of reading gives the file, and a printed link shows nothing", ownLink(func(t *testing.T, s *linkWorld, url string) {
		by := linkTo(t, s.client(t, nil, nil), url, map[string]any{"headers": map[string]any{"X-Ref": "r1"}})
		if nil != told(t, by.Info) || nil != told(t, by.Token) {
			t.Errorf("before it is used it has %v, %v", told(t, by.Info), told(t, by.Token))
		}
		ways := eachReading[core.BinaryFar](t, by)
		for _, printed := range []string{jsonText(by), fmt.Sprint(by), fmt.Sprintf("%v %+v %#v", by, by, by)} {
			if strings.Contains(printed, signatureStem) || strings.Contains(printed, "localhost") {
				t.Errorf("it prints as %s", printed)
			}
		}
		if info := told(t, by.Info); size != asInt(info["size"]) || "take.bin" != info["name"] {
			t.Errorf("info %v", info)
		}
		if want := [2]int{0, ways}; want != s.counts() {
			t.Errorf("requests %v, not %v", s.counts(), want)
		}
		for _, req := range s.seen(&s.took) {
			bare(t, req, "Accept-Encoding", "X-Ref")
		}
	})},

	{"each thing that holds a file is sent as the link says, and it answers the link", ownLink(func(t *testing.T, s *linkWorld, url string) {
		client := s.client(t, nil, nil)
		for i, given := range fileSources(t, linkFile) {
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			by := linkTo(t, client, url, map[string]any{"method": "post", "type": "audio/wav"})
			if got, err := by.Put(bg(), source, nil, nil); nil != err || by != got {
				t.Fatalf("%s: %v %v", given.name, got, err)
			}
			req, media := s.seen(&s.took)[i], "audio/wav"
			if "typed bytes" == given.name {
				media = "audio/x-take"
			}
			if got := req.headers.Get("Content-Type"); "POST" != req.method || media != got || !bytes.Equal(req.body, linkFile) || given.length != req.length {
				t.Errorf("%s: %s of %d byte(s) as %s, stated as %d", given.name, req.method, len(req.body), got, req.length)
			}
			bare(t, req, fileHeaders...)
			if info := told(t, by.Info); size != asInt(info["size"]) || etag != info["etag"] {
				t.Errorf("%s: info %v", given.name, info)
			}
		}
	})},

	{"its end is a time, or counts from when the link was made", ownLink(func(t *testing.T, s *linkWorld, url string) {
		client := s.client(t, nil, nil)
		for _, ends := range []any{3600, time.Now().Add(time.Hour), time.Now().Add(-time.Hour)} {
			got, err := linkTo(t, client, url, map[string]any{"expires": ends}).Bytes(bg(), nil, nil)
			if at, ok := ends.(time.Time); ok && at.Before(time.Now()) {
				refused(t, err, "binary_link_expired")
			} else if nil != err || !bytes.Equal(got, linkFile) {
				t.Errorf("with %v: %d byte(s), %v", ends, len(got), err)
			}
		}
		if 2 != s.counts()[1] {
			t.Errorf("%d request(s)", s.counts()[1])
		}
	})},

	{"its URL is the one that a browser reads in the same text", ownLink(func(t *testing.T, _ *linkWorld, _ string) {
		client := sdk.TestSDK(nil, atPath(map[string]any{"feature": map[string]any{"binary": map[string]any{"active": true}}}))
		for text, url := range map[string]string{
			"HTTPS://Files.example.test:443/a b/é\\take?sig='\"é": "https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9",
			"https://files.example.test?sig=1":                    "https://files.example.test/?sig=1",
		} {
			if _, err := linkTo(t, client, text, nil).Put(bg(), "take", nil, nil); nil != err {
				t.Fatal(err)
			}
			if got, err := linkTo(t, client, url, nil).Bytes(bg(), nil, nil); nil != err || "take" != string(got) {
				t.Errorf("%s: %q, %v", text, got, err)
			}
		}
		if _, err := linkTo(t, client, "https://files.example.test:80/?sig=1", nil).Bytes(bg(), nil, nil); 404 != statusOfErr(err) {
			t.Errorf("at another port: %v", err)
		}
	})},

	{"what the client allows holds it as it holds Direct()", ownLink(func(t *testing.T, s *linkWorld, url string) {
		for name, allowed := range map[string]string{"op": "load", "method": "PUT"} {
			client := ownClient(t, s.api, nil, nil, map[string]any{"allow": map[string]any{name: []any{allowed}}})
			raw, _ := client.Direct(map[string]any{"path": "/thing"})
			want, _ := raw["err"].(error)
			_, err := linkTo(t, client, url, nil).Bytes(bg(), nil, nil)
			if nil == err || code(want) != code(err) || ("op" == name && want.Error() != err.Error()) {
				t.Errorf("%s: %v, as %v", name, err, want)
			}
		}
		if [2]int{} != s.counts() {
			t.Errorf("requests %v", s.counts())
		}
	})},

	{"a client that judges the API's certificate by itself adds nothing to the request either", ownLink(func(t *testing.T, s *linkWorld, url string) {
		client := ownClient(t, s.api, nil, nil, map[string]any{"tls": map[string]any{"fingerprint": strings.Repeat("ab", 32)}})
		if _, err := linkTo(t, client, url, nil).Put(bg(), linkFile, nil, nil); nil != err {
			t.Fatal(err)
		}
		bare(t, s.seen(&s.took)[0], fileHeaders...)
	})},

	{"an error of the program's own fetcher is the cause of its failure", ownLink(func(t *testing.T, s *linkWorld, url string) {
		broken := errors.New("the wire broke")
		client := ownClient(t, s.api, nil, nil, map[string]any{"utility": map[string]any{
			"fetcher": func(*core.Context, string, map[string]any) (any, error) { return nil, broken }}})
		if _, err := linkTo(t, client, url, nil).Bytes(bg(), nil, nil); !errors.Is(err, broken) {
			t.Errorf("%v", err)
		}
	})},

	{"its first refusal is final, and its error shows none of it", ownLink(func(t *testing.T, s *linkWorld, url string) {
		s.holds = func(_ int, w http.ResponseWriter, r *http.Request) bool {
			w.Header().Set("Content-Type", "text/plain")
			w.WriteHeader(403)
			fmt.Fprint(w, "gone: ", r.URL)
			return true
		}
		_, err := linkTo(t, s.client(t, nil, nil), url, nil).Bytes(bg(), nil, nil)
		refused(t, err, "binary_link_expired")
		if text := errText(err) + jsonText(err); 1 != s.counts()[1] || !strings.Contains(text, "gone: ") || strings.Contains(text, signature(1)) {
			t.Errorf("after %d request(s): %s", s.counts()[1], text)
		}
	})},

	{"in test mode what is put at a URL is read there, and is in no slot", ownLink(func(t *testing.T, s *linkWorld, url string) {
		client := sdk.TestSDK(nil, atPath(map[string]any{"feature": map[string]any{"binary": map[string]any{"active": true}}}))
		url = strings.Replace(url, s.far, "https://files.example.test", 1)
		_, err := linkTo(t, client, url, nil).Bytes(bg(), nil, nil)
		if 404 != statusOfErr(err) {
			t.Errorf("before it is put: %v", err)
		}
		if _, err := linkTo(t, client, url, nil).Put(bg(), linkFile[:1000], nil, nil); nil != err {
			t.Fatal(err)
		}
		got, err := linkTo(t, client, url, nil).Bytes(bg(), nil, nil)
		if nil != err || !bytes.Equal(got, linkFile[:1000]) || 0 != s.counts()[1] {
			t.Errorf("%d byte(s), %v", len(got), err)
		}
	})},
}

type foundKey struct{}

func (*foundKey) Lookup(string) (string, bool, error) { return ownUser, true, nil }

func (*foundKey) Describe() string { return "the case" }

var ownAtApi = kase{"at the API it carries what Direct() sends, a provider's credential among it", ownLink(func(t *testing.T, s *linkWorld, _ string) {
	if nil == testsupport.AtHome(core.ToMapAny(binaryConfig["options"]))["auth"] {
		t.Skip("this SDK declares no credential")
	}
	client := ownClient(t, s.api, nil, map[string]any{"secrets": map[string]any{"active": true, "providers": []any{&foundKey{}}}},
		map[string]any{"auth": map[string]any{"active": true}})
	client.Direct(map[string]any{"path": "/files/take"})
	if got, err := linkTo(t, client, s.api+"/files/take", nil).Bytes(bg(), nil, nil); nil != err || !bytes.Equal(got, linkFile) {
		t.Fatalf("%d byte(s), %v", len(got), err)
	}
	sent, signer := s.seen(&s.took), ""
	if schemes, _ := binaryConfig["schemes"].([]any); 0 < len(schemes) {
		signer = fmt.Sprint(vsGet(schemes[0], "hmac", "header"))
	}
	for _, req := range sent {
		req.headers.Del("Accept")
		req.headers.Del("Accept-Encoding")
		// A signature is of its one request.
		if "" != req.headers.Get(signer) {
			req.headers.Set(signer, "")
		}
	}
	if raw, own := sent[0], sent[1]; raw.url != own.url || jsonText(raw.headers) != jsonText(own.headers) {
		t.Errorf("it is asked at %s with %v, and not at %s with %v", own.url, own.headers, raw.url, raw.headers)
	}
})}

var ownSaves = []kase{
	{"a kept part's token names the link, and goes on by one signed anew", ownLink(func(t *testing.T, s *linkWorld, url string) {
		s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return broken(w) }
		client, path := s.client(t, map[string]any{"attempts": 1}, nil), filepath.Join(tmpdir(t), "own.bin")
		by := linkTo(t, client, url, nil)
		_, err := by.Save(bg(), path, map[string]any{"keepPartial": true}, nil)
		refused(t, err, "binary_truncated")
		token := throughJSON(t, told(t, by.Token))
		if url != token["url"] || strings.Contains(errText(err)+jsonText(err), signature(1)) {
			t.Errorf("the token is %v, the error %s", token, errText(err))
		}
		// A token is kept for later, so its URL is a secret from then on.
		if text := fmt.Sprint(client.GetUtility().Clean(client.GetRootCtx(), url)); strings.Contains(text, signature(1)) {
			t.Errorf("its URL is shown as %s", text)
		}
		s.holds = nil
		s.clear()
		client = s.client(t, nil, nil)
		_, err = linkTo(t, client, strings.Replace(url, "take", "other", 1), nil).Save(bg(), path, map[string]any{"resume": token}, nil)
		refused(t, err, "binary_resume_invalid")
		next := strings.Replace(url, signature(1), signature(2), 1)
		if _, err = linkTo(t, client, next, nil).Save(bg(), path, map[string]any{"resume": token}, nil); nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, path, linkFile)
		if got := s.seen(&s.took); 1 != len(got) || "bytes=1000-69999" != got[0].headers.Get("Range") {
			t.Errorf("it goes on with %v", got)
		}
	})},

	{"the token that its error carries names it masked, and goes on in another client", ownLink(func(t *testing.T, s *linkWorld, url string) {
		s.holds = func(_ int, w http.ResponseWriter, _ *http.Request) bool { return broken(w) }
		path := filepath.Join(tmpdir(t), "own.bin")
		by := linkTo(t, s.client(t, map[string]any{"attempts": 1}, nil), url, nil)
		_, err := by.Save(bg(), path, map[string]any{"keepPartial": true}, nil)
		refused(t, err, "binary_truncated")
		token := throughJSON(t, err.(*sdk.ProjectNameError).Resume)
		if text, _ := token["url"].(string); "" == text || strings.Contains(text, signature(1)) {
			t.Errorf("the token is %v", token)
		}
		s.holds = nil
		s.clear()
		if _, err = linkTo(t, s.client(t, nil, nil), url, nil).Save(bg(), path, map[string]any{"resume": token}, nil); nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, path, linkFile)
		if got := s.seen(&s.took); 1 != len(got) || "bytes=1000-69999" != got[0].headers.Get("Range") {
			t.Errorf("it goes on with %v", got)
		}
	})},
}

// A link of the caller's own: no operation is behind it.
func TestBinaryLink(t *testing.T) {
	skipWithoutSlot(t)
	why := ""
	if !has["indirect"] {
		why = "this SDK does not have the indirect plugin active"
	}
	lacking(t, "link", why)
	cases := ownLinks
	if has["fs"] && has["resume"] {
		cases = append(slices.Clone(cases), ownSaves...)
	}
	if featured("secrets") {
		cases = append(slices.Clone(cases), ownAtApi)
	}
	runBlock(t, "link", cases)
}

// The methods of a slot that a link moves, where this SDK cannot use one.
func TestBinaryIndirectOff(t *testing.T) {
	states := []map[string]any{{"active": false}}
	if !has["indirect"] {
		states = append(states, map[string]any{})
	}
	lacks := func(t *testing.T, err error) {
		t.Helper()
		refused(t, err, "binary_feature_inactive")
		if !strings.Contains(err.Error(), "indirect plugin") {
			t.Error(err)
		}
	}
	for _, opts := range states {
		client := newClient(t, "http://api.test", opts, map[string]any{"system": map[string]any{
			"fetch": func(string, map[string]any) (map[string]any, error) {
				return jsonAnswer(200, `{"id":"p1","url":"http://localhost:1/files/take"}`), nil
			}}})
		for _, ref := range linkSlots(nil) {
			t.Run(label(ref.slot)+" "+ref.way, func(t *testing.T) {
				ent := entityOf(client, ref.accessor)
				arm(ent, ref.slot)
				h := slotHandle(t, ent, ref.slot).(*codec.BinaryHandle)
				moves := map[string]func() error{"Link": func() error { _, err := h.Link(bg(), ref.way, nil, nil); return err }}
				if 0 == len(directOps(ref)) && "write" == ref.way {
					moves["Put"] = func() error { _, err := h.Put(bg(), linkFile, nil, nil); return err }
				} else if 0 == len(directOps(ref)) {
					moves["Bytes"] = func() error { _, err := h.Bytes(bg(), nil, nil); return err }
					moves["Stream"] = func() error { _, err := h.Stream(bg(), nil, nil); return err }
					moves["Open"] = func() error { _, err := h.Open(bg(), nil, nil); return err }
					moves["Pipe"] = func() error { _, err := h.Pipe(bg(), io.Discard, nil, nil); return err }
					moves["Save"] = func() error { _, err := h.Save(bg(), "unused", nil, nil); return err }
					moves["SaveInto"] = func() error { _, err := h.SaveInto(bg(), "unused", nil, nil); return err }
				}
				for name, move := range moves {
					t.Run(name, func(t *testing.T) { lacks(t, move()) })
				}
				got, err := core.RunBinaryOp(entityOf(client, ref.accessor), ref.op, callArgs(ref.slot), nil)
				if nil != err || ("list" != ref.op && !strings.Contains(jsonText(got), "/files/take")) {
					t.Errorf("the operation itself gave %s, %v", jsonText(got), err)
				}
			})
		}
		t.Run("a link of the caller's own", func(t *testing.T) {
			_, err := client.Binary.Link("http://localhost:1/x", nil)
			lacks(t, err)
		})
	}
}
