package binarytest

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"hash"
	"io"
	"net"
	"net/http"
	"reflect"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
	"GOMODULE/utility/codec"
)

// What the shared cases of an upload session at a link cannot say: streams and files
// on a disk, sockets that are cut or stall, what net/http adds, a call given up on,
// several endpoints, and what a client or the mock holds of an upload.

const (
	takeSize = 700000
	takeStep = 327680
)

var takeFile = func() []byte {
	out := make([]byte, takeSize)
	for i := range out {
		out[i] = byte(i*7 + i>>8)
	}
	return out
}()

var (
	dialects       = []string{"google", "graph", "ietf", "tus"}
	dialectPlugin  = map[string]string{"google": "session-google", "graph": "session-graph", "ietf": "session-rufh", "tus": "session-tus"}
	grains         = map[string]int{"google": 262144, "graph": 327680, "ietf": 1, "tus": 1}
	inSteps        = map[string]any{"session": map[string]any{"chunk": takeStep}}
	onceOnly       = map[string]any{"session": map[string]any{"chunk": takeStep, "attempts": 1}}
	sessionHeaders = append([]string{"Content-Range", "Tus-Resumable", "Upload-Complete",
		"Upload-Draft-Interop-Version", "Upload-Offset"}, fileHeaders...)
)

// A session of the far end. Of its file it has the length, the digest, and how much
// each append brought.
type farSession struct {
	sum  hash.Hash
	at   int64
	done bool
	gone bool
	took []int64
}

type sessionWorld struct {
	*linkWorld
	dialect string
	speaks  sync.Mutex
	// The sessions by their URL, and the size that each states, where it does.
	open map[string]*farSession
	size int64
	// How much of the nth append is kept, and what answers it in the session's place.
	keeps  func(n int) int64
	breaks answering
}

func onSessions(t *testing.T, ref linkSlot, dialect string, more map[string]any, run func(s *sessionWorld)) {
	t.Helper()
	onLinks(t, ref, more, func(w *linkWorld) {
		s := &sessionWorld{linkWorld: w, dialect: dialect, open: map[string]*farSession{}}
		s.holds = s.answers
		s.made.kase["slot"] = map[string]any{"session": dialect}
		if 0 < len(directOps(ref)) {
			s.made.kase["slot"] = map[string]any{"session": dialect, "direct": 1}
		}
		run(s)
	})
}

func (s *sessionWorld) of(url string) *farSession {
	if nil == s.open[url] {
		s.open[url] = &farSession{sum: sha256.New()}
	}
	return s.open[url]
}

// Speaks as the dialect's vendor does.
func (s *sessionWorld) answers(_ int, w http.ResponseWriter, r *http.Request) bool {
	s.speaks.Lock()
	held, head := s.of(r.URL.RequestURI()), w.Header()
	if "DELETE" == r.Method || held.gone {
		w.WriteHeader(map[bool]int{true: 404, false: 204}[held.gone])
		held.gone = true
		s.speaks.Unlock()
		return true
	}
	var start, end, whole int64
	ranged, _ := fmt.Sscanf(r.Header.Get("Content-Range"), "bytes %d-%d/%d", &start, &end, &whole)
	appends, most, nth := 3 == ranged || "PATCH" == r.Method, int64(1<<62), len(held.took)+1
	if "PATCH" == r.Method {
		start, _ = strconv.ParseInt(r.Header.Get("Upload-Offset"), 10, 64)
	}
	if appends && start == held.at {
		if nil != s.keeps {
			most = s.keeps(nth)
		}
		count, _ := io.Copy(held.sum, io.LimitReader(r.Body, most))
		held.at, held.took = held.at+count, append(held.took, count)
		held.done = held.at == whole || "?1" == r.Header.Get("Upload-Complete") && count == r.ContentLength
	}
	at, done, breaks, size := held.at, held.done, s.breaks, s.size
	s.speaks.Unlock()
	if appends && nil != breaks && breaks(nth, w, r) {
		return true
	}
	switch {
	case appends && start != at && len(held.took)+1 == nth:
		w.WriteHeader(409)
	case done && "graph" == s.dialect, done && "google" == s.dialect:
		head.Set("Content-Type", "application/json")
		w.WriteHeader(201)
		fmt.Fprint(w, `{"id":"far-1","name":"take.bin"}`)
	case "graph" == s.dialect:
		head.Set("Content-Type", "application/json")
		if appends {
			w.WriteHeader(202)
		}
		fmt.Fprintf(w, `{"nextExpectedRanges":["%d-"]}`, at)
	case "google" == s.dialect:
		if 0 < at {
			head.Set("Range", fmt.Sprint("bytes=0-", at-1))
		}
		w.WriteHeader(308)
	default:
		if 0 < size {
			head.Set("Upload-Length", fmt.Sprint(size))
		}
		if "ietf" == s.dialect {
			head.Set("Upload-Complete", map[bool]string{true: "?1", false: "?0"}[done])
		}
		head.Set("Tus-Resumable", "1.0.0")
		head.Set("Upload-Offset", fmt.Sprint(at))
		w.WriteHeader(204)
	}
	return true
}

// What the far end is to do from here on, with no session of before.
func (s *sessionWorld) afresh(keeps func(int) int64, breaks answering) {
	s.clear()
	s.speaks.Lock()
	defer s.speaks.Unlock()
	s.open, s.keeps, s.breaks = map[string]*farSession{}, keeps, breaks
}

func (s *sessionWorld) mended() {
	s.speaks.Lock()
	defer s.speaks.Unlock()
	s.keeps, s.breaks = nil, nil
}

// An entity whose slot is written by its link alone.
func (s *sessionWorld) opened(t *testing.T, client *sdk.ProjectNameSDK) (sdk.ProjectNameEntityBase, *codec.BinaryHandle) {
	t.Helper()
	ent, _ := s.on(t, client)
	return ent, s.writing(t, client, ent)
}

func (s *sessionWorld) writing(t *testing.T, client *sdk.ProjectNameSDK, ent sdk.ProjectNameEntityBase) *codec.BinaryHandle {
	t.Helper()
	s.made.client, s.made.ent = client, ent
	h, err := s.handleOf(s.made, nil)
	s.made.ent = nil
	if nil != err {
		t.Fatal(err)
	}
	return h.(*codec.BinaryHandle)
}

// The slot in a client, of the record that a token names.
func (s *sessionWorld) again(t *testing.T, client *sdk.ProjectNameSDK, token map[string]any) *codec.BinaryHandle {
	t.Helper()
	ent := entityOf(client, s.ref.accessor)
	ent.Match(core.ToMapAny(token["match"]))
	return s.writing(t, client, ent)
}

// The session of the nth link holds the file whole, each byte of it once.
func (s *sessionWorld) whole(t *testing.T, n int) []int64 {
	t.Helper()
	s.speaks.Lock()
	defer s.speaks.Unlock()
	held, sum := s.of("/files/take?sig="+signature(n)), sha256.Sum256(takeFile)
	if takeSize != held.at || hex.EncodeToString(sum[:]) != hex.EncodeToString(held.sum.Sum(nil)) {
		t.Fatalf("session %d holds %d byte(s) in %v", n, held.at, held.took)
	}
	return held.took
}

// Gives a call up once its append is taken, which then has no answer.
func givenUp(cancel func()) answering {
	return func(_ int, _ http.ResponseWriter, r *http.Request) bool {
		cancel()
		<-r.Context().Done()
		return true
	}
}

// An upload that is given up on as its session has taken an append, and its token.
func (s *sessionWorld) halved(t *testing.T, h *codec.BinaryHandle, opts map[string]any) map[string]any {
	t.Helper()
	gctx, cancel := context.WithCancel(bg())
	defer cancel()
	s.speaks.Lock()
	s.breaks = givenUp(cancel)
	s.speaks.Unlock()
	inTime(t, func() error {
		_, err := h.Put(gctx, takeFile, opts, nil)
		refused(t, err, "request_aborted")
		return nil
	})
	s.mended()
	return throughJSON(t, told(t, h.Token))
}

// Each operation of the slot's answers the endpoints that `over` makes of its own.
func (s *linkWorld) routed(over func(point map[string]any) []any, run func()) {
	op := vsGet(binaryConfig, "entity", s.ref.entity, "op", s.ref.op).(map[string]any)
	points := op["points"]
	defer func() { op["points"] = points }()
	op["points"] = over(s.ref.point)
	run()
}

// How much each list and map holds that a value leads to.
func sizesOf(value reflect.Value, name string, seen map[uintptr]bool) []string {
	out := []string{}
	switch value.Kind() {
	case reflect.Interface:
		return sizesOf(value.Elem(), name, seen)
	case reflect.Pointer:
		if value.IsNil() || seen[value.Pointer()] {
			return out
		}
		seen[value.Pointer()] = true
		return sizesOf(value.Elem(), name, seen)
	case reflect.Struct:
		for i := 0; i < value.NumField(); i++ {
			out = append(out, sizesOf(value.Field(i), name+"."+value.Type().Field(i).Name, seen)...)
		}
	case reflect.Slice, reflect.Map:
		if value.IsNil() || seen[value.Pointer()] {
			return out
		}
		seen[value.Pointer()] = true
		out = append(out, fmt.Sprint(name, " ", value.Len()))
		if reflect.Map == value.Kind() {
			keys := value.MapKeys()
			slices.SortFunc(keys, func(a, b reflect.Value) int { return strings.Compare(a.String(), b.String()) })
			for _, key := range keys {
				out = append(out, sizesOf(value.MapIndex(key), name+"."+key.String(), seen)...)
			}
		} else if reflect.Uint8 != value.Type().Elem().Kind() {
			for i := 0; i < value.Len(); i++ {
				out = append(out, sizesOf(value.Index(i), name, seen)...)
			}
		}
	}
	return out
}

type sessionTest struct {
	name  string
	needs []string
	// The dialects that it is about, where not each.
	of  []string
	run func(t *testing.T, s *sessionWorld)
}

var sessionTests = []sessionTest{
	{name: "each thing that holds a file goes in appends of a stated length, and nothing of the client's with it", run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		for _, given := range linkSources(t, takeFile) {
			s.afresh(nil, nil)
			ent, h := s.opened(t, client)
			source, err := given.make(client)
			if nil != err {
				t.Fatal(err)
			}
			got, err := h.Put(bg(), source, nil, nil)
			if -1 == given.length {
				want := [2]int{s.asks(), 1}
				if "google" == s.dialect || "graph" == s.dialect {
					want = [2]int{}
				}
				if refused(t, err, "binary_source_refused"); want != s.counts() {
					t.Errorf("%s: requests %v, not %v", given.name, s.counts(), want)
				}
				continue
			}
			if nil != err || ent != got {
				t.Fatalf("%s: %v %v", given.name, got, err)
			}
			if took := s.whole(t, 1); 3 != len(took) {
				t.Errorf("%s: it goes in %v", given.name, took)
			}
			if info := infoOf(t, h); takeSize != asInt(info["size"]) || nil != told(t, h.Token) {
				t.Errorf("%s: info %v, token %v", given.name, info, told(t, h.Token))
			}
			for _, req := range s.seen(&s.took) {
				if bare(t, req, sessionHeaders...); -1 == req.length {
					t.Errorf("%s: %s states no length", given.name, req.method)
				}
			}
		}
	}},

	{name: "a file of 64 MB goes in constant memory, and no more at once than its dialect takes", run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, map[string]any{"session": map[string]any{"chunk": 2 * hugeSize}}, nil)
		for name, source := range hugeSources(t, client) {
			s.afresh(nil, nil)
			_, h := s.opened(t, client)
			grew, err := heapGrowth(func() error {
				_, err := h.Put(bg(), source, nil, nil)
				return err
			})
			held, want := s.of("/files/take?sig="+signature(1)), "[67108864]"
			if "graph" == s.dialect {
				want = "[62586880 4521984]"
			}
			if nil != err || hugeSum() != hex.EncodeToString(held.sum.Sum(nil)) || 16<<20 < grew || want != fmt.Sprint(held.took) {
				t.Errorf("%s: %v, in %v, the heap grew by %d", name, err, held.took, grew)
			}
		}
	}},

	{name: "a stream of no size goes by the one that the option, its token or the session states", needs: []string{"stream"}, run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		streamed := func(from int) any {
			source, err := client.Binary.Stream(io.MultiReader(bytes.NewReader(takeFile[:from]), bytes.NewReader(takeFile[from:])), nil)
			if nil != err {
				t.Fatal(err)
			}
			return source
		}
		_, h := s.opened(t, client)
		if _, err := h.Put(bg(), streamed(0), map[string]any{"size": takeSize}, nil); nil != err {
			t.Fatal(err)
		}
		s.whole(t, 1)
		s.afresh(nil, nil)
		_, h = s.opened(t, client)
		token := s.halved(t, h, nil)
		if _, err := s.again(t, client, token).Put(bg(), streamed(1000), map[string]any{"resume": token}, nil); nil != err {
			t.Fatal(err)
		}
		s.whole(t, 1)
		if "ietf" == s.dialect || "tus" == s.dialect {
			s.afresh(nil, nil)
			s.size = takeSize
			_, h = s.opened(t, client)
			if _, err := h.Put(bg(), streamed(0), nil, nil); nil != err {
				t.Fatal(err)
			}
			s.whole(t, 1)
		}
	}},

	{name: "a source that breaks ends the upload by its own error, and another goes on from there", needs: []string{"stream"}, run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		_, h := s.opened(t, client)
		from := &closingBody{Reader: io.MultiReader(bytes.NewReader(takeFile[:400000]), brokenReader{})}
		source, err := client.Binary.Stream(from, map[string]any{"size": takeSize})
		if nil != err {
			t.Fatal(err)
		}
		_, err = h.Put(bg(), source, nil, nil)
		if refused(t, err, "binary_source_refused"); !from.wasClosed() {
			t.Error("the stream is held")
		}
		token := throughJSON(t, told(t, h.Token))
		s.speaks.Lock()
		at := s.of("/files/take?sig=" + signature(1)).at
		s.speaks.Unlock()
		if step := takeStep / grains[s.dialect] * grains[s.dialect]; step != asInt(token["offset"]) || at < int64(step) {
			t.Errorf("the session has %d, and the token is %v", at, token)
		}
	}},

	{name: "a stream is read once, so what an append loses of it another file has to bring", needs: []string{"stream"}, run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		s.afresh(func(int) int64 { return 1000 }, func(int, http.ResponseWriter, *http.Request) bool { panic(http.ErrAbortHandler) })
		_, h := s.opened(t, client)
		source, err := client.Binary.Stream(bytes.NewBuffer(takeFile), map[string]any{"size": takeSize})
		if nil != err {
			t.Fatal(err)
		}
		_, err = h.Put(bg(), source, nil, nil)
		s.mended()
		refused(t, err, "binary_source_spent")
		token := throughJSON(t, told(t, h.Token))
		if _, err := s.again(t, client, token).Put(bg(), takeFile, map[string]any{"resume": token}, nil); nil != err {
			t.Fatal(err)
		}
		s.whole(t, 1)
	}},

	{name: "an append whose answer is lost or late, or that is cut in two, goes on from what the session has", run: func(t *testing.T, s *sessionWorld) {
		lost := func(n int, _ http.ResponseWriter, _ *http.Request) bool {
			if 1 == n {
				panic(http.ErrAbortHandler)
			}
			return false
		}
		late := func(n int, _ http.ResponseWriter, r *http.Request) bool {
			if 1 == n {
				<-r.Context().Done()
			}
			return 1 == n
		}
		client := s.client(t, merged(inSteps, map[string]any{"connect": 400, "idle": 400}), nil)
		for _, given := range []struct {
			name   string
			kept   int64
			breaks answering
		}{{"lost", 1 << 62, lost}, {"late", 1 << 62, late}, {"cut", 100000, lost}} {
			for _, from := range linkSources(t, takeFile) {
				if !from.again {
					continue
				}
				s.afresh(func(n int) int64 {
					if 1 == n {
						return given.kept
					}
					return 1 << 62
				}, given.breaks)
				_, h := s.opened(t, client)
				source, err := from.make(client)
				if nil == err {
					_, err = h.Put(bg(), source, nil, nil)
				}
				if nil != err {
					t.Fatalf("%s of %s: %v", given.name, from.name, err)
				}
				s.whole(t, 1)
			}
		}
	}},

	{name: "a call given up on ends at once, and leaves what it has to another client", run: func(t *testing.T, s *sessionWorld) {
		_, h := s.opened(t, s.client(t, inSteps, nil))
		token := s.halved(t, h, nil)
		if takeSize != asInt(token["size"]) || !strings.Contains(fmt.Sprint(token["url"]), signature(1)) {
			t.Errorf("the token is %v", token)
		}
		next := s.again(t, s.client(t, inSteps, nil), token)
		if _, err := next.Put(bg(), takeFile, map[string]any{"resume": token}, nil); nil != err {
			t.Fatal(err)
		}
		if s.whole(t, 1); nil != told(t, next.Token) {
			t.Errorf("it has a token still: %v", told(t, next.Token))
		}

		// As it waits for a refusal's time to pass, and before it begins.
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		s.afresh(func(int) int64 { return 0 }, func(_ int, w http.ResponseWriter, _ *http.Request) bool {
			w.Header().Set("Retry-After", "30")
			w.WriteHeader(503)
			time.AfterFunc(50*time.Millisecond, cancel)
			return true
		})
		_, h = s.opened(t, s.client(t, inSteps, nil))
		inTime(t, func() error {
			_, err := h.Put(gctx, takeFile, nil, nil)
			refused(t, err, "request_aborted")
			return nil
		})
		if nil == told(t, h.Token) {
			t.Error("it leaves no token")
		}
		s.afresh(nil, nil)
		_, h = s.opened(t, s.client(t, inSteps, nil))
		_, err := h.Put(gctx, takeFile, nil, nil)
		if refused(t, err, "request_aborted"); [2]int{} != s.counts() {
			t.Errorf("requests %v", s.counts())
		}
	}},

	{name: "the answers and the file are let go, whatever a transport of the program's own leaves", run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, onceOnly, nil)
		utility, held := client.GetRootCtx().Utility, heldBodies(client, s.far, nil)
		next := utility.Fetcher
		_, h := s.opened(t, client)
		var token map[string]any
		if _, err := h.Put(bg(), takeFile, nil, map[string]any{"progress": func(map[string]any) {
			if nil == token {
				token = told(t, h.Token)
			}
		}}); nil != err {
			t.Fatal(err)
		}
		if err := client.Binary.Abort(bg(), token, nil); nil != err {
			t.Error(err)
		}
		if 0 < len(held()) {
			t.Errorf("the answers %v are held", held())
		}
		if text := fmt.Sprint(utility.Clean(client.GetRootCtx(), token["url"])); strings.Contains(text, signature(1)) {
			t.Errorf("once its call is over the client shows %s", text)
		}

		utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
			if body, ok := def["body"].(io.Reader); ok {
				io.CopyN(io.Discard, body, 1000)
				return map[string]any{"status": 400, "headers": map[string]any{}}, nil
			}
			return next(ctx, url, def)
		}
		s.afresh(nil, nil)
		_, h = s.opened(t, client)
		source := &countedSource{BinarySourceBase: client.Binary.Bytes(takeFile, nil)}
		if _, err := h.Put(bg(), source, nil, nil); 400 != statusOfErr(err) {
			t.Errorf("it ends with %v", err)
		}
		settle(func() bool { _, open := source.seen(); return 0 == open })
		if given, open := source.seen(); 1 != given || 0 != open {
			t.Errorf("the file was opened %d time(s), and is held %d", given, open)
		}
	}},

	{name: "what an upload leaves on its call does not grow with its appends", run: func(t *testing.T, s *sessionWorld) {
		features := map[string]any{}
		for _, name := range []string{"audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "ratelimit",
			"retry", "telemetry", "timeout"} {
			if featured(name) {
				features[name] = map[string]any{"active": true}
			}
		}
		left := func(chunk int) []string {
			sizes := []string{}
			client := hooked(s.client(t, map[string]any{"session": map[string]any{"chunk": chunk}}, features),
				func(stage string, ctx *sdk.Context) {
					if "PreDone" == stage {
						sizes = sizesOf(reflect.ValueOf(ctx.Out), "out", map[uintptr]bool{})
					}
				})
			s.afresh(nil, nil)
			_, h := s.opened(t, client)
			if _, err := h.Put(bg(), patternedFile(8), nil, nil); nil != err {
				t.Fatal(err)
			}
			return sizes
		}
		few, many := left(4*takeStep), left(takeStep)
		for i, one := range many {
			if len(few) <= i || one != few[i] {
				t.Fatalf("2 appends leave %d lists, 8 leave %d, the first other: %s", len(few), len(many), one)
			}
		}
	}},

	{name: "abort() ends the session, and takes its token from every slot that holds it", run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		_, h := s.opened(t, client)
		token := s.halved(t, h, nil)
		other := s.again(t, client, token)
		s.halved(t, other, map[string]any{"resume": token})
		if err := client.Binary.Abort(bg(), token, nil); nil != err {
			t.Fatal(err)
		}
		gone := s.of("/files/take?sig=" + signature(1)).gone
		if !gone || nil != told(t, h.Token) || nil != told(t, other.Token) {
			t.Errorf("gone %v, tokens %v and %v", gone, told(t, h.Token), told(t, other.Token))
		}
		took := s.seen(&s.took)
		bare(t, took[len(took)-1], sessionHeaders...)
	}},

	{name: "a client holds nothing of an upload that is done, or whose entity is gone", run: func(t *testing.T, s *sessionWorld) {
		client, held := s.client(t, inSteps, nil), []any{}
		for i := 0; i < 4; i++ {
			_, h := s.opened(t, client)
			if held = append(held, h); 0 == i%2 {
				s.halved(t, h, nil)
			} else if _, err := h.Put(bg(), takeFile, nil, nil); nil != err {
				t.Fatal(err)
			}
		}
		at := slices.IndexFunc(client.Features, func(feature core.Feature) bool { return "binary" == feature.GetName() })
		feature := reflect.ValueOf(client.Features[at]).Elem()
		tokens := (*sync.Mutex)(feature.FieldByName("tokens").Addr().UnsafePointer())
		open := func() int {
			tokens.Lock()
			defer tokens.Unlock()
			return feature.FieldByName("open").Len()
		}
		if 2 != open() {
			t.Errorf("it holds %d upload(s) that can go on", open())
		}
		runtime.KeepAlive(held)
		held = nil
		settle(func() bool { runtime.GC(); return 0 == open() })
		if 0 != open() {
			t.Errorf("it holds %d upload(s)", open())
		}
	}},

	{name: "uploads of one client at once go each by a session of its own, and their tokens can be read", run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		var puts, reads sync.WaitGroup
		errs, done := make([]error, 6), make(chan bool)
		for i := range errs {
			_, h := s.opened(t, client)
			puts.Add(1)
			reads.Add(1)
			go func(i int) {
				defer puts.Done()
				_, errs[i] = h.Put(bg(), takeFile, nil, nil)
			}(i)
			go func() {
				defer reads.Done()
				for {
					select {
					case <-done:
						return
					case <-time.After(time.Millisecond):
						h.Token()
					}
				}
			}()
		}
		puts.Wait()
		close(done)
		reads.Wait()
		if err := errors.Join(errs...); nil != err {
			t.Fatal(err)
		}
		for i := range errs {
			s.whole(t, i+1)
		}
	}},

	{name: "an upload is one run of the pipeline, and its progress is the file's", run: func(t *testing.T, s *sessionWorld) {
		stages, counts := []string{}, []int{}
		client := hooked(s.client(t, inSteps, nil), func(stage string, _ *sdk.Context) { stages = append(stages, stage) })
		_, h := s.opened(t, client)
		stages = nil
		if _, err := h.Put(bg(), takeFile, nil, map[string]any{"progress": func(p map[string]any) {
			counts = append(counts, asInt(p["count"]))
		}}); nil != err {
			t.Fatal(err)
		}
		if "[PrePoint PreSpec PreRequest PreResponse PreResult PreDone]" != fmt.Sprint(stages) {
			t.Errorf("stages %v", stages)
		}
		if !slices.IsSorted(counts) || takeSize != counts[len(counts)-1] {
			t.Errorf("progress %v", counts)
		}
	}},

	{name: "an upload that goes on needs no route, and takes no other endpoint's session", run: func(t *testing.T, s *sessionWorld) {
		_, h := s.opened(t, s.client(t, inSteps, nil))
		token := s.halved(t, h, nil)
		asking := func(point map[string]any, name string) any {
			held, _ := vsGet(point, "select", "exist").([]any)
			return merged(point, map[string]any{"select": merged(core.ToMapAny(point["select"]),
				map[string]any{"exist": append(slices.Clone(held), name)})})
		}
		s.routed(func(point map[string]any) []any {
			return []any{asking(point, "quality"), asking(point, "bitrate")}
		}, func() {
			s.clear()
			if "record" != s.ref.kind {
				_, err := s.again(t, s.client(t, inSteps, nil), token).Put(bg(), takeFile, nil, nil)
				if refused(t, err, "point_no_match"); 0 != s.counts()[0] {
					t.Errorf("requests %v", s.counts())
				}
			}
			if _, err := s.again(t, s.client(t, inSteps, nil), token).Put(bg(), takeFile, map[string]any{"resume": token}, nil); nil != err {
				t.Error(err)
			} else if 0 != s.counts()[0] {
				t.Errorf("requests %v", s.counts())
			}
		})
		s.whole(t, 1)
		at := slices.IndexFunc(dialects, func(one string) bool { return s.dialect != one && has[dialectPlugin[one]] })
		if "action" != s.ref.kind || -1 == at {
			return
		}
		s.routed(func(point map[string]any) []any {
			return []any{point, merged(point, map[string]any{"links": []any{merged(core.ToMapAny(s.facts[0]),
				map[string]any{"session": dialects[at]})}, "select": merged(core.ToMapAny(point["select"]), map[string]any{"$action": "other"})})}
		}, func() {
			s.clear()
			_, err := s.again(t, s.client(t, inSteps, nil), token).Put(bg(), takeFile, map[string]any{"resume": merged(token,
				map[string]any{"dialect": dialects[at]})}, nil)
			if refused(t, err, "binary_resume_invalid"); [2]int{} != s.counts() {
				t.Errorf("requests %v", s.counts())
			}
		})
	}},

	{name: "a token of a slot is none of an entity's own session", run: func(t *testing.T, s *sessionWorld) {
		_, h := s.opened(t, s.client(t, inSteps, nil))
		token := s.halved(t, h, nil)
		for _, ref := range sessions() {
			_, err := sessionOf(entityOf(s.client(t, nil, nil), ref.accessor)).resume(merged(token, map[string]any{"entity": ref.entity}))
			refused(t, err, "binary_resume_invalid")
		}
	}},

	// net/http leaves out the length of a request without a body, and its server hides
	// one that comes twice, so the lines are read off the socket.
	{name: "a request without a body states that length, once", of: []string{"google"}, run: func(t *testing.T, s *sessionWorld) {
		to, heads := rawListener(t, func(length int64) string {
			if 0 < length {
				return "500 Broken"
			}
			return "308 Resume Incomplete"
		})
		s.states = func(int) map[string]any { return map[string]any{"url": to + "/files/take"} }
		client := s.client(t, onceOnly, nil)
		_, h := s.opened(t, client)
		if _, err := h.Put(bg(), takeFile, nil, nil); 500 != statusOfErr(err) {
			t.Fatal(err)
		}
		client.Binary.Abort(bg(), told(t, h.Token), nil)
		lengths := []string{}
		for _, head := range heads() {
			method, rest, _ := strings.Cut(head, " ")
			_, length, _ := strings.Cut(rest, "content-length: ")
			length, _, _ = strings.Cut(length, "\n")
			if lengths = append(lengths, method+" "+length); 1 != strings.Count(head, "content-length:") || strings.Contains(head, "transfer-encoding") {
				t.Errorf("the lengths of %s", head)
			}
		}
		if want := fmt.Sprintf("[put 0 put %d delete 0]", grains["google"]); want != fmt.Sprint(lengths) {
			t.Errorf("the lengths are %v, not %s", lengths, want)
		}
	}},

	{name: "a token of a slot is none of an entity's own session", run: func(t *testing.T, s *sessionWorld) {
		client := s.client(t, inSteps, nil)
		_, h := s.opened(t, client)
		s.halved(t, h, nil)
		for name, accessor := range accessors(client) {
			driver := sessionOf(entityOf(client, accessor))
			if !driver.v.MethodByName("Resume").IsValid() {
				continue
			}
			_, err := driver.resume(merged(told(t, h.Token), map[string]any{"entity": name}))
			if refused(t, err, "binary_resume_invalid"); !strings.Contains(err.Error(), "slot") {
				t.Errorf("%s: %v", name, err)
			}
		}
	}},

	{name: "in test mode a file goes in a session of the mock's, and one that is ended is gone", run: func(t *testing.T, s *sessionWorld) {
		client := s.offline(nil)
		_, h := s.opened(t, client)
		if _, err := h.Put(bg(), takeFile, map[string]any{"chunk": takeStep}, nil); nil != err {
			t.Fatal(err)
		}
		s.inSlot(t, client)
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		utility, appends := client.GetRootCtx().Utility, 0
		next := utility.Fetcher
		utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
			if transfer, _ := def["transfer"].(*core.Transfer); nil != transfer && transfer.Append {
				if appends++; 2 == appends {
					cancel()
				}
			}
			return next(ctx, url, def)
		}
		_, h = s.opened(t, client)
		_, err := h.Put(gctx, takeFile, map[string]any{"chunk": takeStep}, nil)
		refused(t, err, "request_aborted")
		token := throughJSON(t, told(t, h.Token))
		if err := client.Binary.Abort(bg(), token, nil); nil != err {
			t.Fatal(err)
		}
		_, err = h.Put(bg(), takeFile, map[string]any{"resume": token}, nil)
		if refused(t, err, "binary_session_expired"); 404 != statusOfErr(err) {
			t.Error(err)
		}
	}},

	{name: "in test mode a session is one of the mock's own, and takes each byte once", run: func(t *testing.T, s *sessionWorld) {
		client := s.offline(nil)
		_, h := s.opened(t, client)
		handed := func() string {
			link, err := h.Link(bg(), "write", nil, nil)
			if nil != err {
				t.Fatal(err)
			}
			return fmt.Sprint(link["url"])
		}
		put := func(url, dialect string) error {
			by := linkTo(t, client, url, map[string]any{"session": dialect})
			_, err := by.Put(bg(), takeFile, map[string]any{"chunk": takeStep}, nil)
			return err
		}
		url := handed()
		if "record" != s.ref.kind && url == handed() {
			t.Errorf("%s is handed out twice", url)
		}
		for _, other := range []string{"https://files.example.test/take", strings.Split(url, "?")[0],
			strings.Replace(url, "/p1/", "/p2/", 1), strings.Replace(url, "expires=", "expires=9", 1),
			strings.Replace(url, "upload=", "upload=9", 1)} {
			if err := put(other, s.dialect); "binary_session_expired" != code(err) || 404 != statusOfErr(err) {
				t.Errorf("%s: %v", other, err)
			}
		}
		for _, other := range dialects {
			if s.dialect != other && has[dialectPlugin[other]] {
				if err := put(url, other); "binary_session_expired" != code(err) {
					t.Errorf("as %s: %v", other, err)
				}
			}
		}

		// Neither appends before each has read that the session holds nothing.
		utility, ready, reads := client.GetRootCtx().Utility, make(chan bool), atomic.Int32{}
		next := utility.Fetcher
		utility.Fetcher = func(ctx *core.Context, url string, def map[string]any) (any, error) {
			transfer, _ := def["transfer"].(*core.Transfer)
			if nil != transfer && transfer.Append {
				<-ready
			}
			got, err := next(ctx, url, def)
			if nil != transfer && !transfer.Append && 2 == reads.Add(1) {
				close(ready)
			}
			return got, err
		}
		both := make(chan error, 2)
		for i := 0; i < 2; i++ {
			go func() { both <- put(url, s.dialect) }()
		}
		if one, other := <-both, <-both; nil != one && nil != other {
			t.Errorf("neither goes: %v, %v", one, other)
		}
		s.inSlot(t, client)
		utility.Fetcher = next
		want := "binary_session_conflict"
		if "graph" == s.dialect {
			want = "binary_session_expired"
		}
		refused(t, put(url, s.dialect), want)
	}},

	{name: "a link of the caller's own opens a session, and its token names it", run: func(t *testing.T, s *sessionWorld) {
		url, opts := s.far+"/files/take?sig="+signature(1), map[string]any{"session": s.dialect}
		by := linkTo(t, s.client(t, inSteps, nil), url, opts)
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		s.afresh(nil, givenUp(cancel))
		_, err := by.Put(gctx, takeFile, nil, nil)
		s.mended()
		refused(t, err, "request_aborted")
		token := throughJSON(t, told(t, by.Token))
		if url != token["url"] || strings.Contains(errText(err)+jsonText(err), signature(1)) {
			t.Errorf("the token is %v, the error %s", token, errText(err))
		}
		by = linkTo(t, s.client(t, inSteps, nil), url, opts)
		if got, err := by.Put(bg(), takeFile, map[string]any{"resume": token}, nil); nil != err || by != got {
			t.Fatalf("%v %v", got, err)
		}
		if s.whole(t, 1); 0 != s.counts()[0] || takeSize != asInt(told(t, by.Info)["size"]) {
			t.Errorf("requests %v, info %v", s.counts(), told(t, by.Info))
		}
		_, err = by.Bytes(bg(), nil, nil)
		refused(t, err, "binary_link_refused")
	}},
}

// Fails unless the mock has the file in the slot.
func (s *sessionWorld) inSlot(t *testing.T, client *sdk.ProjectNameSDK) {
	t.Helper()
	sum, name := sha256.Sum256(takeFile), s.ref.slot.slot
	if "" == name {
		name = "$body"
	}
	for _, feature := range client.Features {
		if mock, ok := feature.(interface{ Slots() map[string]any }); ok {
			held := vsGet(mock.Slots(), s.ref.entity, "p1", name)
			if `"`+hex.EncodeToString(sum[:16])+`"` != vsGet(held, "etag") {
				t.Errorf("the slot holds %v", held)
			}
			return
		}
	}
	t.Error("the client has no mock")
}

// A source that counts how often it is opened, and what of that is open still.
type countedSource struct {
	core.BinarySourceBase
	mu          sync.Mutex
	given, open int
}

func (s *countedSource) OpenAt(offset int64) (io.ReadCloser, error) {
	inner, err := s.BinarySourceBase.OpenAt(offset)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.given++
	s.open++
	return &countedRead{inner, s}, err
}

func (s *countedSource) seen() (int, int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.given, s.open
}

type countedRead struct {
	io.ReadCloser
	of *countedSource
}

func (r *countedRead) Close() error {
	r.of.mu.Lock()
	defer r.of.mu.Unlock()
	r.of.open--
	return r.ReadCloser.Close()
}

func patternedFile(steps int) []byte {
	out := make([]byte, steps*takeStep)
	io.ReadFull(&patterned{}, out)
	return out
}

// A listener that gives the head of each request as it came, and answers it with the
// status that `answer` says for its length.
func rawListener(t *testing.T, answer func(length int64) string) (string, func() []string) {
	t.Helper()
	listening, err := net.Listen("tcp", "127.0.0.1:0")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { listening.Close() })
	var mu sync.Mutex
	heads := []string{}
	serve := func(conn net.Conn) {
		defer conn.Close()
		from := bufio.NewReader(conn)
		for {
			head, length := "", int64(0)
			for line := "-"; "" != line; {
				read, err := from.ReadString('\n')
				if nil != err {
					return
				}
				line = strings.ToLower(strings.TrimSpace(read))
				head += line + "\n"
				fmt.Sscanf(line, "content-length: %d", &length)
			}
			io.CopyN(io.Discard, from, length)
			mu.Lock()
			heads = append(heads, head)
			mu.Unlock()
			fmt.Fprintf(conn, "HTTP/1.1 %s\r\nContent-Length: 0\r\n\r\n", answer(length))
		}
	}
	go func() {
		for {
			conn, err := listening.Accept()
			if nil != err {
				return
			}
			go serve(conn)
		}
	}()
	return "http://" + strings.Replace(listening.Addr().String(), "127.0.0.1", "localhost", 1), func() []string {
		mu.Lock()
		defer mu.Unlock()
		return slices.Clone(heads)
	}
}

func TestBinaryLinkSession(t *testing.T) {
	skipWithoutSlot(t)
	refs := slices.DeleteFunc(linkSlots(dialects), func(ref linkSlot) bool { return "write" != ref.way })
	why := ""
	if !has["indirect"] {
		why = "this SDK does not have the indirect plugin active"
	} else if 0 == len(refs) {
		why = "this SDK declares no slot that a link writes"
	}
	lacking(t, "linked sessions", why)
	cases, kinds := []kase{}, map[string]bool{}
	add := func(ref linkSlot, dialect, name string, more map[string]any, run func(t *testing.T, s *sessionWorld)) {
		cases = append(cases, kase{label(ref.slot) + " " + dialect + ": " + name, func(t *testing.T, _ *listener) {
			onSessions(t, ref, dialect, more, func(s *sessionWorld) { run(t, s) })
		}})
	}
	for _, ref := range refs {
		for _, one := range ref.point["links"].([]any) {
			dialect, _ := vsGet(one, "session").(string)
			if has[dialectPlugin[dialect]] && ref.slot.slot == vsGet(one, "slot") {
				add(ref, dialect, "a file goes by the link that the model itself states", nil, modelSession)
			}
		}
	}
	// Each kind's first, and of those one that no operation writes itself before any other.
	slices.SortStableFunc(refs, func(a, b linkSlot) int { return len(directOps(a)) - len(directOps(b)) })
	for _, ref := range refs {
		if kinds[ref.kind] {
			continue
		}
		first := 0 == len(kinds)
		kinds[ref.kind] = true
		for _, dialect := range dialects {
			more := map[string]any{"session": dialect}
			if !has[dialectPlugin[dialect]] {
				add(ref, dialect, "without its plugin a session is refused by that name", more, func(t *testing.T, s *sessionWorld) {
					_, h := s.opened(t, s.client(t, nil, nil))
					_, err := h.Put(bg(), takeFile, nil, nil)
					if refused(t, err, "binary_feature_inactive"); !strings.Contains(err.Error(), dialectPlugin[s.dialect]) {
						t.Error(err)
					}
				})
				continue
			}
			for i, one := range sessionTests {
				lacks := slices.ContainsFunc(one.needs, func(name string) bool { return !has[name] })
				if !lacks && (first || 0 == i) && (nil == one.of || slices.Contains(one.of, dialect)) {
					add(ref, dialect, one.name, more, one.run)
				}
			}
		}
	}
	runBlock(t, "linked sessions", cases)
}

func modelSession(t *testing.T, s *sessionWorld) {
	_, h := s.opened(t, s.client(t, inSteps, nil))
	if _, err := h.Put(bg(), takeFile, nil, nil); nil != err {
		t.Fatal(err)
	}
	s.whole(t, 1)
}
