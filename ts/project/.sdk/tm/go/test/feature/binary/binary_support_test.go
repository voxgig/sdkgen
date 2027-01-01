package binarytest

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"runtime/debug"
	"slices"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	vs "github.com/voxgig/struct"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// What the file suites have in common.

// How a slot's link is come by is its kind: an action hands one out at each
// call, a load answers the record that states one, and what a create or an
// update answered is the only record that will. `complete` is the operation that
// ends a write, as the model states it.
type linkSlot struct {
	slot
	way      string
	kind     string
	complete map[string]any
	rank     int
}

// The slots, as the generator makes them: each link a point states, by its slot
// and direction, an action's first, then a plain load's, then a plain create's.
// One that opens an upload session of `sessions` comes after any to the file.
func linkSlots(sessions []string) []linkSlot {
	acc, out := accessors(probe), []linkSlot{}
	for _, entity := range vs.KeysOf(binaryConfig["entity"]) {
		accessor, has := acc[entity]
		if !has {
			continue
		}
		found := []linkSlot{}
		for _, op := range []string{"load", "list", "create", "update", "patch", "remove"} {
			for _, point := range opPoints(entity, op) {
				kind, rank := "record", 3
				switch {
				case "" != action(point):
					kind, rank = "action", 0
				case "load" == op:
					kind, rank = "load", 1
				case "create" == op:
					rank = 2
				}
				links, _ := point["links"].([]any)
				for _, one := range links {
					link, _ := one.(map[string]any)
					name, _ := link["slot"].(string)
					way, _ := link["dir"].(string)
					session, _ := link["session"].(string)
					made := linkSlot{slot: slot{entity, accessor, name, op, point}, way: way, kind: kind, rank: rank,
						complete: core.ToMapAny(link["complete"])}
					if "" != session {
						made.rank += 4
					}
					if "" == session || ("write" == way && slices.Contains(sessions, session)) {
						found = append(found, made)
					}
				}
			}
		}
		sort.SliceStable(found, func(i, j int) bool { return found[i].rank < found[j].rank })
		for _, one := range found {
			if !slices.ContainsFunc(out, func(held linkSlot) bool {
				return entity == held.entity && one.slot.slot == held.slot.slot && one.way == held.way
			}) {
				out = append(out, one)
			}
		}
	}
	return out
}

// The first of these slots that takes a file of any size at its own endpoint, by no link.
func takesAny(writes []slot) (slot, bool) {
	linked := []linkSlot{}
	if has["indirect"] {
		linked = linkSlots([]string{"graph", "google", "ietf", "tus"})
	}
	for _, one := range writes {
		if !slices.ContainsFunc(linked, func(link linkSlot) bool {
			return "write" == link.way && one.entity == link.entity && one.slot == link.slot.slot
		}) {
			return one, true
		}
	}
	return slot{}, false
}

// Answers a listener's nth request in place of its usual answer, or leaves it to that.
type answering func(n int, w http.ResponseWriter, r *http.Request) bool

// A request as a listener had it, -1 for the length where it stated none.
type sentFile struct {
	arrival
	length int64
}

const hugeSize = 64 << 20

// A client whose requests each hold what is its own. A project can start `retry`, so it
// is off where a case does not ask for it.
func ownClient(t *testing.T, base string, binary, features, more map[string]any) *sdk.ProjectNameSDK {
	t.Helper()
	if featured("retry") {
		features = merged(map[string]any{"retry": map[string]any{"active": false}}, features)
	}
	return newClient(t, base, nil, merged(map[string]any{
		"headers": map[string]any{"x-canary": canary, "cookie": "sid=" + ownCookie},
		"feature": merged(features, map[string]any{"binary": merged(map[string]any{"active": true}, binary)}),
	}, more))
}

// A request at the storage holds these headers and no others: none of the client's own,
// and of those that net/http adds the length alone.
func bare(t *testing.T, req sentFile, names ...string) {
	t.Helper()
	got := []string{}
	for name := range req.headers {
		if !slices.Contains(names, name) {
			got = append(got, name)
		}
	}
	all := jsonText(req.headers) + req.url
	if 0 < len(got) || strings.Contains(all, canary) || strings.Contains(all, ownCookie) {
		t.Errorf("a request at a link carries %v: %s", got, all)
	}
}

// Counts what a feature of a program's own sees of each call.
type stageHook struct {
	sdk.BaseFeature
	saw func(stage string, ctx *sdk.Context)
}

func (h *stageHook) PrePoint(ctx *sdk.Context)      { h.saw("PrePoint", ctx) }
func (h *stageHook) PreSpec(ctx *sdk.Context)       { h.saw("PreSpec", ctx) }
func (h *stageHook) PreRequest(ctx *sdk.Context)    { h.saw("PreRequest", ctx) }
func (h *stageHook) PreResponse(ctx *sdk.Context)   { h.saw("PreResponse", ctx) }
func (h *stageHook) PreResult(ctx *sdk.Context)     { h.saw("PreResult", ctx) }
func (h *stageHook) PreDone(ctx *sdk.Context)       { h.saw("PreDone", ctx) }
func (h *stageHook) PreUnexpected(ctx *sdk.Context) { h.saw("PreUnexpected", ctx) }

func hooked(client *sdk.ProjectNameSDK, saw func(stage string, ctx *sdk.Context)) *sdk.ProjectNameSDK {
	client.GetUtility().FeatureAdd(client.GetRootCtx(), &stageHook{
		sdk.BaseFeature{Version: "0.0.1", Name: "stages", Active: true}, saw})
	return client
}

// The most that the heap grew by while a call ran.
func heapGrowth(run func() error) (uint64, error) {
	defer debug.SetGCPercent(debug.SetGCPercent(10))
	runtime.GC()
	var at runtime.MemStats
	runtime.ReadMemStats(&at)
	before, most := at.HeapAlloc, at.HeapAlloc
	done := make(chan error, 1)
	go func() { done <- run() }()
	for {
		select {
		case err := <-done:
			return most - before, err
		case <-time.After(2 * time.Millisecond):
			runtime.ReadMemStats(&at)
			most = max(most, at.HeapAlloc)
		}
	}
}

// As much of a file as is read, the same each time.
type patterned struct{ at int }

func (p *patterned) Read(buf []byte) (int, error) {
	for i := range buf {
		buf[i] = byte((p.at + i) * 7)
	}
	p.at += len(buf)
	return len(buf), nil
}

func huge() io.Reader {
	return io.LimitReader(&patterned{}, hugeSize)
}

var hugeSum = sync.OnceValue(func() string {
	hash := sha256.New()
	io.Copy(hash, huge())
	return hex.EncodeToString(hash.Sum(nil))
})

// A file to send: what makes it, whether it can be sent again, and the length stated.
type fileSource struct {
	name   string
	make   func(client *sdk.ProjectNameSDK) (any, error)
	again  bool
	length int64
}

func fileSources(t *testing.T, file []byte) []fileSource {
	path, size := filepath.Join(tmpdir(t), "take.wav"), int64(len(file))
	if err := os.WriteFile(path, file, 0o600); nil != err {
		t.Fatal(err)
	}
	out := []fileSource{
		{"bytes", func(*sdk.ProjectNameSDK) (any, error) { return file, nil }, true, size},
		{"typed bytes", func(client *sdk.ProjectNameSDK) (any, error) {
			return client.Binary.Bytes(file, map[string]any{"type": "audio/x-take"}), nil
		}, true, size},
	}
	if has["fs"] {
		out = append(out, fileSource{"a path", func(client *sdk.ProjectNameSDK) (any, error) {
			return client.Binary.Path(path, nil)
		}, true, size})
	}
	if has["stream"] {
		out = append(out, fileSource{"a stream of its size", func(client *sdk.ProjectNameSDK) (any, error) {
			return client.Binary.Stream(bytes.NewBuffer(file), map[string]any{"size": size})
		}, false, size}, fileSource{"a stream", func(client *sdk.ProjectNameSDK) (any, error) {
			return client.Binary.Stream(io.MultiReader(bytes.NewReader(file)), nil)
		}, false, -1})
	}
	return out
}

// 64 MB in each thing that is read as it is sent.
func hugeSources(t *testing.T, client *sdk.ProjectNameSDK) map[string]core.BinarySourceBase {
	t.Helper()
	out := map[string]core.BinarySourceBase{}
	if has["fs"] {
		file, err := os.Create(filepath.Join(tmpdir(t), "huge.bin"))
		if nil == err {
			_, err = io.Copy(file, huge())
			file.Close()
		}
		if nil != err {
			t.Fatal(err)
		}
		out["a path"], _ = client.Binary.Path(file.Name(), nil)
	}
	if has["stream"] {
		out["a stream of its size"], _ = client.Binary.Stream(huge(), map[string]any{"size": hugeSize})
	}
	return out
}

// The headers of a request that carries a file by a link.
var fileHeaders = []string{"Content-Length", "Content-Type"}

func told(t *testing.T, get func() (map[string]any, error)) map[string]any {
	t.Helper()
	got, err := get()
	if nil != err {
		t.Fatal(err)
	}
	return got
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

// A source that says where it was opened, and how often it is open still.
type countedSource struct {
	core.BinarySourceBase
	mu    sync.Mutex
	given []int64
	open  int
}

func (s *countedSource) OpenAt(offset int64) (io.ReadCloser, error) {
	inner, err := s.BinarySourceBase.OpenAt(offset)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.given = append(s.given, offset)
	s.open++
	return &countedRead{inner, s}, err
}

func (s *countedSource) seen() ([]int64, int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.given), s.open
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
