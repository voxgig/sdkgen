package binarytest

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	sdk "GOMODULE"
	"GOMODULE/internal/feature/binary/filecall"
)

// A Save() that survives a broken body, against a listener that cuts the
// connection where a case says, changes the file between attempts, ignores
// ranges or lies about them; and the same loop against the store's
// simulated faults.

type resumePlan struct {
	cuts       []int
	version    int
	weak       bool
	norange    bool
	lie        bool
	retagAfter int
	unsized    bool
	shortRange int
	starShort  int
	nodigest   bool
}

type resumeServer struct {
	mu    sync.Mutex
	plan  resumePlan
	gets  []map[string]string
	media string
}

func resumeVersion(v int) []byte {
	buf := make([]byte, size)
	for i := range buf {
		buf[i] = byte((i*7 + v*31) & 255)
	}
	return buf
}

func (r *resumeServer) reset() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.plan = resumePlan{version: 1}
	r.gets = nil
}

func (r *resumeServer) set(change func(p *resumePlan)) {
	r.mu.Lock()
	defer r.mu.Unlock()
	change(&r.plan)
}

func (r *resumeServer) asked() []map[string]string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]map[string]string(nil), r.gets...)
}

var askedRange = regexp.MustCompile(`^bytes=(\d+)-(\d*)$`)

// No HTTP library: a cut is the connection closed under a declared length.
func (r *resumeServer) serve(conn net.Conn) {
	defer conn.Close()
	reader := bufio.NewReader(conn)
	req := map[string]string{}
	for first := true; ; first = false {
		line, err := reader.ReadString('\n')
		if nil != err {
			return
		}
		line = strings.TrimRight(line, "\r\n")
		if "" == line {
			break
		}
		if at := strings.IndexByte(line, ':'); !first && 0 < at {
			req[strings.ToLower(line[:at])] = strings.TrimSpace(line[at+1:])
		}
	}
	r.mu.Lock()
	r.gets = append(r.gets, req)
	if 0 < r.plan.retagAfter && r.plan.retagAfter < len(r.gets) {
		r.plan.version = 2
	}
	plan := r.plan
	cut := -1
	if 0 < len(r.plan.cuts) {
		cut = r.plan.cuts[0]
		r.plan.cuts = r.plan.cuts[1:]
	}
	star := false
	r.mu.Unlock()

	body := resumeVersion(plan.version)
	tag := `"r` + strconv.Itoa(plan.version) + `"`
	if plan.weak {
		tag = "W/" + tag
	}
	m := askedRange.FindStringSubmatch(req["range"])
	ifRange, conditional := req["if-range"]
	honour := nil != m && !plan.norange && (!conditional || ifRange == tag)
	status := "200 OK"
	part := body
	extra := ""
	if honour || (plan.lie && nil != m) {
		start, _ := strconv.Atoi(m[1])
		end := size - 1
		if "" != m[2] {
			end, _ = strconv.Atoi(m[2])
		}
		end -= plan.shortRange
		part = body[start : end+1]
		status = "206 Partial Content"
		total := strconv.Itoa(size)
		if 0 < plan.starShort {
			star, total = true, "*"
			part = part[:len(part)-plan.starShort]
			r.set(func(p *resumePlan) { p.starShort = 0 })
		}
		extra = fmt.Sprintf("content-range: bytes %d-%d/%s\r\n", start, end, total)
	}
	if !plan.nodigest {
		extra += "repr-digest: " + sha("sha-256", body) + "\r\n"
	}
	// A body of no declared length is one chunk, so that a cut in it still
	// reads as a cut.
	chunked := star || (plan.unsized && "200 OK" == status)
	if chunked {
		extra += "transfer-encoding: chunked\r\n"
	} else {
		extra += "content-length: " + strconv.Itoa(len(part)) + "\r\n"
	}
	fmt.Fprintf(conn, "HTTP/1.1 %s\r\ncontent-type: %s\r\netag: %s\r\naccept-ranges: bytes\r\n"+
		"%sconnection: close\r\n\r\n", status, r.media, tag, extra)
	if chunked {
		fmt.Fprintf(conn, "%x\r\n", len(part))
	}
	if cut < 0 {
		conn.Write(part)
		if chunked {
			io.WriteString(conn, "\r\n0\r\n\r\n")
		}
		return
	}
	conn.Write(part[:cut])
	time.Sleep(20 * time.Millisecond)
}

func resumeListener(t *testing.T, media string) (string, *resumeServer) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	server := &resumeServer{media: media, plan: resumePlan{version: 1}}
	go func() {
		for {
			conn, err := ln.Accept()
			if nil != err {
				return
			}
			go server.serve(conn)
		}
	}()
	return "http://" + ln.Addr().String(), server
}

func tokenOf(t *testing.T, h handle) map[string]any {
	t.Helper()
	token, err := h.Token()
	if nil != err {
		t.Fatal(err)
	}
	return token
}

func withKeys(token map[string]any, over map[string]any) map[string]any {
	out := map[string]any{}
	for k, v := range token {
		out[k] = v
	}
	for k, v := range over {
		if nil == v {
			delete(out, k)
		} else {
			out[k] = v
		}
	}
	return out
}

func mustEqualFile(t *testing.T, file string, want []byte) {
	t.Helper()
	got, err := os.ReadFile(file)
	if nil != err || !bytes.Equal(got, want) {
		t.Fatalf("the file is not the one served: %d bytes, %v", len(got), err)
	}
}

func lastProgress(t *testing.T, seen []map[string]any) map[string]any {
	t.Helper()
	if 0 == len(seen) {
		t.Fatal("no progress was reported")
	}
	return seen[len(seen)-1]
}

func TestBinaryResume(t *testing.T) {
	skipWithoutSlot(t)
	lacking(t, "resume", noRead())
	reads, _, _ := slots()
	type resumeCase struct {
		name string
		run  func(t *testing.T)
	}
	cases := []resumeCase{}
	add := func(name string, run func(t *testing.T)) {
		cases = append(cases, resumeCase{name, run})
	}

	var server *resumeServer
	base := ""
	if 0 < len(reads) && has["fs"] {
		base, server = resumeListener(t, mediaOf(reads[0]))
	}
	gets := func() []map[string]string { return server.asked() }

	if 0 < len(reads) && has["fs"] && has["resume"] {
		read := reads[0]
		client := func(t *testing.T, opts map[string]any) handle {
			_, h := handleOf(t, newClient(t, base, opts, nil), read)
			return h
		}

		add("a cut body is asked again from where it stopped, If-Range on its validator", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts = []int{1000} })
			h := client(t, nil)
			dir := tmpdir(t)
			file := filepath.Join(dir, "r.bin")
			seen := []map[string]any{}
			if _, err := h.Save(bg(), file, nil, map[string]any{
				"progress": func(p map[string]any) { seen = append(seen, p) }}); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
			asked := gets()
			if 2 != len(asked) || "bytes=1000-69999" != asked[1]["range"] || `"r1"` != asked[1]["if-range"] {
				t.Fatalf("asked %v", asked)
			}
			last := lastProgress(t, seen)
			if int64(size) != last["count"] || 2 != last["attempt"] || false != last["restarted"] {
				t.Fatalf("progress %v", last)
			}
			if 0 != len(partials(t, dir)) {
				t.Fatalf("left %v", partials(t, dir))
			}
		})

		add("three cuts at different offsets still make one whole file", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts = []int{500, 20000, 9000} })
			file := filepath.Join(tmpdir(t), "r.bin")
			if _, err := client(t, nil).Save(bg(), file, nil, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
			ranges := []string{}
			for _, g := range gets()[1:] {
				ranges = append(ranges, g["range"])
			}
			if "bytes=500-69999,bytes=20500-69999,bytes=29500-69999" != strings.Join(ranges, ",") {
				t.Fatalf("ranges %v", ranges)
			}
		})

		add("a server that ignores the range restarts the file from zero, and says so", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts, p.norange = []int{4000}, true })
			file := filepath.Join(tmpdir(t), "r.bin")
			seen := []map[string]any{}
			if _, err := client(t, nil).Save(bg(), file, nil, map[string]any{
				"progress": func(p map[string]any) { seen = append(seen, p) }}); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
			if true != lastProgress(t, seen)["restarted"] {
				t.Fatalf("progress %v", lastProgress(t, seen))
			}
		})

		add("a file that changes between attempts is never joined: it restarts whole", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts, p.retagAfter = []int{30000}, 1 })
			file := filepath.Join(tmpdir(t), "r.bin")
			if _, err := client(t, nil).Save(bg(), file, nil, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(2))
			if `"r1"` != gets()[1]["if-range"] {
				t.Fatalf("asked %v", gets())
			}
		})

		add("with restart: false a changed file fails binary_changed, and leaves nothing", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts, p.retagAfter = []int{30000}, 1 })
			dir := tmpdir(t)
			_, err := client(t, map[string]any{"restart": false}).Save(bg(), filepath.Join(dir, "r.bin"), nil, nil)
			refused(t, err, "binary_changed")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("a server that answers a resume with another version is refused", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts, p.retagAfter, p.lie = []int{30000}, 1, true })
			dir := tmpdir(t)
			_, err := client(t, nil).Save(bg(), filepath.Join(dir, "r.bin"), nil, nil)
			refused(t, err, "binary_truncated")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("a cut body of no declared length takes its length from the resume", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts, p.unsized = []int{1000}, true })
			file := filepath.Join(tmpdir(t), "r.bin")
			seen := []map[string]any{}
			if _, err := client(t, nil).Save(bg(), file, nil, map[string]any{
				"progress": func(p map[string]any) { seen = append(seen, p) }}); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
			if asked := gets(); "bytes=1000-" != asked[1]["range"] {
				t.Fatalf("asked %v", asked)
			}
			if last := lastProgress(t, seen); int64(size) != last["total"] {
				t.Fatalf("progress %v", last)
			}
		})

		add("a resume of no declared length that stops short of the file is refused", func(t *testing.T) {
			server.set(func(p *resumePlan) {
				p.cuts, p.unsized, p.shortRange, p.nodigest = []int{1000}, true, 100, true
			})
			dir := tmpdir(t)
			_, err := client(t, nil).Save(bg(), filepath.Join(dir, "r.bin"), nil, nil)
			refused(t, err, "binary_truncated")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("a resume of unknown total is held to its own range, and asked again", func(t *testing.T) {
			server.set(func(p *resumePlan) {
				p.cuts, p.unsized, p.starShort, p.nodigest = []int{1000}, true, 2000, true
			})
			file := filepath.Join(tmpdir(t), "r.bin")
			if _, err := client(t, nil).Save(bg(), file, nil, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
			ranges := []string{}
			for _, g := range gets()[1:] {
				ranges = append(ranges, g["range"])
			}
			want := "bytes=1000-,bytes=" + strconv.Itoa(size-2000) + "-" + strconv.Itoa(size-1)
			if want != strings.Join(ranges, ",") {
				t.Fatalf("ranges %v", ranges)
			}
		})

		add("a weak validator means no resume: one request, and the failure is final", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts, p.weak = []int{1000}, true })
			h := client(t, nil)
			dir := tmpdir(t)
			_, err := h.Save(bg(), filepath.Join(dir, "r.bin"), map[string]any{"keepPartial": true}, nil)
			if nil == err || 1 != len(gets()) || 0 != len(entries(t, dir)) || nil != tokenOf(t, h) {
				t.Fatalf("%v, %d request(s), left %v", err, len(gets()), entries(t, dir))
			}
		})

		add("the attempts option bounds the loop", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts = []int{100, 100, 100, 100} })
			dir := tmpdir(t)
			_, err := client(t, map[string]any{"attempts": 3}).Save(bg(), filepath.Join(dir, "r.bin"), nil, nil)
			if nil == err || 3 != len(gets()) || 0 != len(entries(t, dir)) {
				t.Fatalf("%v, %d request(s), left %v", err, len(gets()), entries(t, dir))
			}
		})

		if has["digest"] {
			add("the digest is verified over the whole resumed file", func(t *testing.T) {
				server.set(func(p *resumePlan) { p.cuts = []int{33333} })
				h := client(t, nil)
				if _, err := h.Save(bg(), filepath.Join(tmpdir(t), "r.bin"), nil, nil); nil != err {
					t.Fatal(err)
				}
				if !reflect.DeepEqual(map[string]any{"algorithm": "sha-256", "verified": true}, digestAlg(infoOf(t, h))) {
					t.Fatalf("info %v", infoOf(t, h))
				}
			})
		}

		add("a kept partial resumes in another client from its token", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts = []int{5000} })
			dir := tmpdir(t)
			file := filepath.Join(dir, "r.bin")
			first := client(t, map[string]any{"attempts": 1})
			if _, err := first.Save(bg(), file, map[string]any{"keepPartial": true}, nil); nil == err {
				t.Fatal("the cut save succeeded")
			}
			token := tokenOf(t, first)
			raw, _ := json.Marshal(token)
			if float64(5000) != token["offset"] || float64(size) != token["size"] || `"r1"` != token["etag"] ||
				strings.Contains(string(raw), dir) || 1 != len(partials(t, dir)) {
				t.Fatalf("token %s, partials %v", raw, partials(t, dir))
			}

			other := client(t, nil)
			for _, bad := range []map[string]any{{"slot": "other"}, {"offset": 4000}, {"etag": `W/"r1"`},
				{"part": "../x.part"}} {
				_, err := other.Save(bg(), file, map[string]any{"resume": withKeys(token, bad)}, nil)
				refused(t, err, "binary_resume_invalid")
			}
			if 1 != len(gets()) {
				t.Fatalf("a refused token was sent: %v", gets())
			}
			if _, err := other.Save(bg(), file, map[string]any{"resume": token}, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
			if "bytes=5000-69999" != gets()[1]["range"] || `"r1"` != gets()[1]["if-range"] {
				t.Fatalf("asked %v", gets())
			}
			if 0 != len(partials(t, dir)) {
				t.Fatalf("left %v", partials(t, dir))
			}
		})

		add("a token leaves out what of the match holds itself", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts = []int{5000} })
			file := filepath.Join(tmpdir(t), "r.bin")
			ringed := func(opts map[string]any) handle {
				ent, h := handleOf(t, newClient(t, base, opts, nil), read)
				match, _ := ent.Match().(map[string]any)
				ring := map[string]any{}
				ring["self"] = ring
				match["ring"] = ring
				ent.Match(match)
				return h
			}
			first := ringed(map[string]any{"attempts": 1})
			if _, err := first.Save(bg(), file, map[string]any{"keepPartial": true}, nil); nil == err {
				t.Fatal("the cut save succeeded")
			}
			token := tokenOf(t, first)
			if held, is := token["match"].(map[string]any); !is || nil != held["ring"] {
				t.Fatalf("token %v", token)
			}
			if _, err := ringed(nil).Save(bg(), file, map[string]any{"resume": token}, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, resumeVersion(1))
		})

		if has["stream"] {
			add("Stream() is not resumed: a cut stream fails once", func(t *testing.T) {
				server.set(func(p *resumePlan) { p.cuts = []int{1000} })
				reader, err := client(t, nil).Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				if _, err := io.ReadAll(reader); nil == err || 1 != len(gets()) {
					t.Fatalf("%v after %d request(s)", err, len(gets()))
				}
			})
		}
	} else if 0 < len(reads) && has["fs"] {
		read := reads[0]
		add("without the resume plugin a cut save fails once, and a token is refused", func(t *testing.T) {
			server.set(func(p *resumePlan) { p.cuts = []int{1000} })
			_, h := handleOf(t, newClient(t, base, nil, nil), read)
			dir := tmpdir(t)
			_, err := h.Save(bg(), filepath.Join(dir, "r.bin"), map[string]any{"keepPartial": true}, nil)
			if nil == err || 1 != len(gets()) || 0 != len(entries(t, dir)) {
				t.Fatalf("%v, %d request(s), left %v", err, len(gets()), entries(t, dir))
			}
			_, err = h.Save(bg(), filepath.Join(dir, "r.bin"),
				map[string]any{"resume": map[string]any{"binary$": "resume"}}, nil)
			refused(t, err, "binary_feature_inactive")
			if !strings.Contains(err.Error(), "resume plugin") {
				t.Fatal(err)
			}
		})
	}

	// The same loop against the store and its simulated faults: no socket.
	if 0 < len(reads) && has["fs"] && has["resume"] {
		read := reads[0]
		seed := resumeVersion(3)
		offline := func(t *testing.T, faults map[string]any) handle {
			key := read.slot
			if "" == key {
				key = "$body"
			}
			client := sdk.TestSDK(map[string]any{
				"entity": map[string]any{read.entity: map[string]any{"p1": params(read.point)}},
				"binary": map[string]any{read.entity: map[string]any{"p1": map[string]any{
					// A string, which the options merge copies whole rather than byte by byte.
					key: map[string]any{"data": string(seed), "type": mediaOf(read)}}}},
				"net": faults,
			}, atPath(map[string]any{"feature": map[string]any{"binary": map[string]any{"active": true}}}))
			_, h := handleOf(t, client, read)
			return h
		}

		add("offline: a cut in the store's answer is resumed to the whole file", func(t *testing.T) {
			h := offline(t, map[string]any{"body": map[string]any{"cut": map[string]any{"after": 12345, "times": 2}}})
			file := filepath.Join(tmpdir(t), "r.bin")
			if _, err := h.Save(bg(), file, nil, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, seed)
			if has["digest"] && true != digestAlg(infoOf(t, h))["verified"] {
				t.Fatalf("info %v", infoOf(t, h))
			}
		})

		if has["digest"] {
			add("offline: a corrupt byte fails the digest, and nothing is kept", func(t *testing.T) {
				h := offline(t, map[string]any{"body": map[string]any{"corrupt": map[string]any{"at": 777}}})
				dir := tmpdir(t)
				_, err := h.Save(bg(), filepath.Join(dir, "r.bin"), map[string]any{"keepPartial": true}, nil)
				refused(t, err, "binary_digest_mismatch")
				if 0 != len(entries(t, dir)) {
					t.Fatalf("left %v", entries(t, dir))
				}
			})
		}

		add("offline: a stall shorter than the idle limit is waited through", func(t *testing.T) {
			slept := []int{}
			h := offline(t, map[string]any{"sleep": func(ms int) { slept = append(slept, ms) },
				"body": map[string]any{"stall": map[string]any{"after": 100, "ms": 5}}})
			file := filepath.Join(tmpdir(t), "r.bin")
			if _, err := h.Save(bg(), file, nil, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, file, seed)
			if !reflect.DeepEqual([]int{5}, slept) {
				t.Fatalf("slept %v", slept)
			}
		})
	}

	ran, failed := 0, 0
	defer func() {
		fmt.Printf("binary: resume ran %d case(s), %d failed\n", ran, failed)
	}()

	t.Run("this SDK has a save() to resume, or says why not", func(t *testing.T) {
		if 0 == len(cases) && 0 < len(reads) && has["fs"] {
			t.Fatal("no resume case was built")
		}
	})

	for _, k := range cases {
		k := k
		if !t.Run(k.name, func(t *testing.T) {
			ran++
			server.reset()
			k.run(t)
		}) {
			failed++
		}
	}
}

const rsize = 20000

func resumeFull() []byte {
	out := make([]byte, rsize)
	for i := range out {
		out[i] = byte((i*11 + 17) & 255)
	}
	return out
}

// A body that gives its pieces a read at a time and counts each time it is
// let go: a piece that is an error fails its read, a function gives its own.
type letGo struct {
	mu       sync.Mutex
	pieces   []any
	pending  []byte
	released int
}

func letGoOf(pieces ...any) *letGo {
	return &letGo{pieces: pieces}
}

func (b *letGo) Read(buf []byte) (int, error) {
	for 0 == len(b.pending) {
		if 0 == len(b.pieces) {
			return 0, io.EOF
		}
		piece := b.pieces[0]
		b.pieces = b.pieces[1:]
		if give, ok := piece.(func() any); ok {
			piece = give()
		}
		if err, ok := piece.(error); ok {
			return 0, err
		}
		b.pending = piece.([]byte)
	}
	n := copy(buf, b.pending)
	b.pending = b.pending[n:]
	return n, nil
}

func (b *letGo) Close() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.released++
	return nil
}

func (b *letGo) count() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.released
}

// What a server may answer a resume with, each case on a scripted fetch: a
// partial answer that is not the continuation, a continuation that fails a
// first answer's checks, a digest of the part, a partial file swapped.
func resumeHardeningCases(reads []slot) []kase {
	out := []kase{}
	if 0 == len(reads) || !has["fs"] || !has["resume"] {
		return out
	}
	add := func(name string, run func(t *testing.T)) {
		out = append(out, kase{name, func(t *testing.T, _ *listener) { run(t) }})
	}
	read := reads[0]
	media := mediaOf(read)
	full := resumeFull()
	typed := func(extra map[string]string) map[string]string { return typedAs(media, extra) }
	reply := func(res map[string]any) func(string, map[string]any, int) (map[string]any, error) {
		return func(string, map[string]any, int) (map[string]any, error) { return res, nil }
	}
	cut := func(at int, extra map[string]string) map[string]any {
		headers := typed(map[string]string{"etag": `"k1"`, "content-length": strconv.Itoa(rsize)})
		for k, v := range extra {
			headers[k] = v
		}
		return answer(200, headers, &failingBody{head: full[:at]})
	}
	// The rest of the file from first; a header given as "-" is left out.
	rest := func(first int, over map[string]string, body []byte) map[string]any {
		headers := typed(map[string]string{"etag": `"k1"`,
			"content-range":  fmt.Sprintf("bytes %d-%d/%d", first, rsize-1, rsize),
			"content-length": strconv.Itoa(rsize - first)})
		for k, v := range over {
			if "-" == v {
				delete(headers, k)
			} else {
				headers[k] = v
			}
		}
		if nil == body {
			body = full[first:]
		}
		return answer(206, headers, body)
	}
	type keptPartial struct {
		dir, file, part string
		err             error
		token           map[string]any
	}
	bytesOf := func(t *testing.T, path string) []byte {
		got, err := os.ReadFile(path)
		if nil != err {
			t.Fatal(err)
		}
		return got
	}
	// A save broken part way that kept its partial.
	kept := func(t *testing.T) keptPartial {
		dir := tmpdir(t)
		file := filepath.Join(dir, "k.bin")
		_, h := handleOf(t, via(t, scripted(reply(cut(5000, nil))), map[string]any{"attempts": 1}, nil), read)
		_, err := h.Save(bg(), file, map[string]any{"keepPartial": true}, nil)
		token := tokenOf(t, h)
		if nil == token {
			t.Fatalf("no token was kept: %v", err)
		}
		return keptPartial{dir, file, filepath.Join(dir, fmt.Sprint(token["part"])), err, token}
	}
	resumeWith := func(t *testing.T, s *script, opts map[string]any, file string, token map[string]any,
		ctrl map[string]any) (handle, error) {
		_, h := handleOf(t, via(t, s, opts, nil), read)
		_, err := h.Save(bg(), file, map[string]any{"resume": token}, ctrl)
		return h, err
	}
	absent := func(t *testing.T, file string) {
		t.Helper()
		if _, err := os.Lstat(file); nil == err {
			t.Fatal("the destination was written")
		}
	}

	add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was", func(t *testing.T) {
		k := kept(t)
		refused(t, k.err, "binary_truncated")
		before := bytesOf(t, k.part)
		others := []struct {
			name  string
			reply map[string]any
		}{
			{"no etag", rest(5000, map[string]string{"etag": "-"}, nil)},
			{"a weak etag", rest(5000, map[string]string{"etag": `W/"k1"`}, nil)},
			{"another etag", rest(5000, map[string]string{"etag": `"k2"`}, nil)},
			{"another first byte", rest(4000, nil, nil)},
			{"another total", rest(5000, map[string]string{"content-range": "bytes 5000-19999/30000"}, nil)},
			{"no total", rest(5000, map[string]string{"content-range": "bytes 5000-19999/*"}, nil)},
		}
		for _, other := range others {
			_, err := resumeWith(t, scripted(reply(other.reply)), nil, k.file, k.token, nil)
			if "binary_resume_invalid" != code(err) || !bytes.Equal(before, bytesOf(t, k.part)) {
				t.Fatalf("%s: %v", other.name, err)
			}
			absent(t, k.file)
		}
		whole := answer(200, typed(map[string]string{"etag": `"k2"`, "content-length": strconv.Itoa(rsize)}), full)
		_, err := resumeWith(t, scripted(reply(whole)), map[string]any{"restart": false}, k.file, k.token, nil)
		refused(t, err, "binary_changed")
		if !bytes.Equal(before, bytesOf(t, k.part)) {
			t.Fatal("the partial changed")
		}
		match, _ := k.token["match"].(map[string]any)
		elsewhere := withKeys(k.token, map[string]any{"match": withKeys(match, map[string]any{"other": "p2"})})
		s := scripted(reply(rest(5000, nil, nil)))
		_, err = resumeWith(t, s, nil, k.file, elsewhere, nil)
		refused(t, err, "binary_resume_invalid")
		if 0 != s.count() {
			t.Fatal("a token for another record was sent")
		}
		h, err := resumeWith(t, scripted(reply(rest(5000, map[string]string{
			"content-digest": sha("sha-256", full[5000:])}, nil))), nil, k.file, k.token, nil)
		if nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, k.file, full)
		if true == digestAlg(infoOf(t, h))["verified"] {
			t.Fatal("a digest of the part verified the file")
		}
		if 0 != len(partials(t, k.dir)) {
			t.Fatalf("left %v", partials(t, k.dir))
		}
	})

	add("H24: a continuation that sends more than it declared, or starts elsewhere, is final", func(t *testing.T) {
		k := kept(t)
		more := scripted(reply(rest(5000, nil, append(append([]byte(nil), full[5000:]...), make([]byte, 100)...))))
		_, err := resumeWith(t, more, nil, k.file, k.token, nil)
		refused(t, err, "binary_truncated")
		if 1 != more.count() {
			t.Fatalf("%d request(s)", more.count())
		}
		absent(t, k.file)
		dir := tmpdir(t)
		s := scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return cut(5000, nil), nil
			}
			return rest(6000, nil, nil), nil
		})
		_, h := handleOf(t, via(t, s, nil, nil), read)
		_, err = h.Save(bg(), filepath.Join(dir, "g.bin"), nil, nil)
		refused(t, err, "binary_truncated")
		if 2 != s.count() || 0 != len(entries(t, dir)) {
			t.Fatalf("%d request(s), left %v", s.count(), entries(t, dir))
		}
	})

	add("H40: a continuation is checked as the first answer is: its media type and its coding", func(t *testing.T) {
		for _, wrong := range []struct {
			name string
			over map[string]string
		}{{"another media type", map[string]string{"content-type": "text/html"}},
			{"a coded answer", map[string]string{"content-encoding": "gzip"}}} {
			broken := func(_ string, _ map[string]any, n int) (map[string]any, error) {
				if 1 == n {
					return cut(5000, nil), nil
				}
				return rest(5000, wrong.over, nil), nil
			}
			dir := tmpdir(t)
			file := filepath.Join(dir, "g.bin")
			s := scripted(broken)
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Save(bg(), file, map[string]any{"keepPartial": true}, nil)
			refused(t, err, "binary_type_unexpected")
			perr, _ := err.(*sdk.ProjectNameError)
			if 2 != s.count() || nil == perr.Resume {
				t.Fatalf("%s: %d request(s), resume %v", wrong.name, s.count(), perr.Resume)
			}
			absent(t, file)
			if !bytes.Equal(full[:5000], bytesOf(t, filepath.Join(dir, fmt.Sprint(perr.Resume["part"])))) {
				t.Fatalf("%s: the continuation was written", wrong.name)
			}

			bare := tmpdir(t)
			_, h = handleOf(t, via(t, scripted(broken), nil, nil), read)
			_, err = h.Save(bg(), filepath.Join(bare, "g.bin"), nil, nil)
			refused(t, err, "binary_type_unexpected")
			if 0 != len(entries(t, bare)) {
				t.Fatalf("%s: left %v", wrong.name, entries(t, bare))
			}

			k := kept(t)
			before := bytesOf(t, k.part)
			_, err = resumeWith(t, scripted(reply(rest(5000, wrong.over, nil))), nil, k.file, k.token, nil)
			refused(t, err, "binary_type_unexpected")
			if !bytes.Equal(before, bytesOf(t, k.part)) {
				t.Fatalf("%s: the partial changed", wrong.name)
			}
			absent(t, k.file)
		}
	})

	if has["digest"] {
		add("H41: a digest on a resumed download is verified, or it does not count", func(t *testing.T) {
			part := func(alg string) string { return sha(alg, full[5000:]) }
			wrong := sha("sha-256", []byte("another file"))
			type resumed struct {
				k      keptPartial
				h      handle
				err    error
				before []byte
			}
			resume := func(over map[string]string, opts map[string]any) resumed {
				k := kept(t)
				before := bytesOf(t, k.part)
				h, err := resumeWith(t, scripted(reply(rest(5000, over, nil))), opts, k.file, k.token, nil)
				return resumed{k, h, err, before}
			}

			r := resume(map[string]string{"content-digest": wrong}, nil)
			refused(t, r.err, "binary_digest_mismatch")
			absent(t, r.k.file)

			r = resume(map[string]string{"content-digest": part("sha-256")}, map[string]any{"digest": map[string]any{"required": true}})
			refused(t, r.err, "binary_digest_required")
			absent(t, r.k.file)
			if !bytes.Equal(r.before, bytesOf(t, r.k.part)) {
				t.Fatal("the partial changed")
			}

			r = resume(map[string]string{"content-digest": part("sha-256")}, nil)
			if nil != r.err || true == digestAlg(infoOf(t, r.h))["verified"] {
				t.Fatalf("%v %v", r.err, infoOf(t, r.h))
			}

			for _, alg := range []string{"sha-256", "sha-512"} {
				r = resume(map[string]string{"repr-digest": sha(alg, full)}, map[string]any{"digest": map[string]any{"required": true}})
				if nil != r.err {
					t.Fatalf("%s: %v", alg, r.err)
				}
				mustEqualFile(t, r.k.file, full)
				if !reflect.DeepEqual(map[string]any{"algorithm": alg, "verified": true}, digestAlg(infoOf(t, r.h))) {
					t.Fatalf("%s: %v", alg, infoOf(t, r.h))
				}
			}

			r = resume(map[string]string{"repr-digest": wrong}, nil)
			refused(t, r.err, "binary_digest_mismatch")
			absent(t, r.k.file)

			dir := tmpdir(t)
			s := scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
				if 1 == n {
					return cut(5000, nil), nil
				}
				return rest(5000, map[string]string{"content-digest": wrong}, nil), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Save(bg(), filepath.Join(dir, "g.bin"), nil, nil)
			refused(t, err, "binary_digest_mismatch")
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
			s = scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
				if 1 == n {
					return cut(5000, map[string]string{"repr-digest": sha("sha-256", full)}), nil
				}
				return rest(5000, map[string]string{"content-digest": part("sha-256")}, nil), nil
			})
			_, h = handleOf(t, via(t, s, nil, nil), read)
			if _, err := h.Save(bg(), filepath.Join(dir, "g.bin"), nil, nil); nil != err {
				t.Fatal(err)
			}
			mustEqualFile(t, filepath.Join(dir, "g.bin"), full)
			if true != digestAlg(infoOf(t, h))["verified"] {
				t.Fatalf("info %v", infoOf(t, h))
			}
		})
	}

	add("H25: a kept partial that is a link, has another name, or other content is refused", func(t *testing.T) {
		k := kept(t)
		if _, ok := k.token["sha256"].(string); !ok {
			t.Fatal("the token binds no content")
		}
		before := bytesOf(t, k.part)
		victim := filepath.Join(tmpdir(t), "victim.bin")
		refusedNow := func(name string, file string, token map[string]any) {
			t.Helper()
			s := scripted(reply(rest(5000, nil, nil)))
			_, err := resumeWith(t, s, nil, file, token, nil)
			if "binary_resume_invalid" != code(err) || 0 != s.count() {
				t.Fatalf("%s: %v after %d request(s)", name, err, s.count())
			}
		}

		os.WriteFile(victim, before, 0o600)
		os.Rename(k.part, k.part+".away")
		if nil == os.Symlink(victim, k.part) {
			refusedNow("a link", k.file, k.token)
			if !bytes.Equal(before, bytesOf(t, victim)) {
				t.Fatal("the victim changed")
			}
			os.Remove(k.part)
		} else {
			fmt.Println("binary: this platform made no symbolic link; the link case is left out")
		}
		os.Rename(k.part+".away", k.part)

		if nil == os.Link(k.part, victim+".hard") {
			refusedNow("a second link", k.file, k.token)
			os.Remove(victim + ".hard")
		}

		other := append([]byte(nil), before...)
		other[100] ^= 0xff
		os.WriteFile(k.part, other, 0o600)
		refusedNow("other content", k.file, k.token)
		if !bytes.Equal(other, bytesOf(t, k.part)) {
			t.Fatal("the partial changed")
		}
		os.WriteFile(k.part, before, 0o600)

		refusedNow("another destination", filepath.Join(k.dir, "z.bin"), k.token)
		refusedNow("a destination it prefixes",
			filepath.Join(k.dir, strings.TrimSuffix(filepath.Base(k.file), filepath.Ext(k.file))), k.token)
		refusedNow("no hash", k.file, withKeys(k.token, map[string]any{"sha256": nil}))
		if !bytes.Equal(before, bytesOf(t, k.part)) {
			t.Fatal("the partial changed")
		}
		absent(t, k.file)
	})

	add("H25: a partial swapped for a link while it is written is never moved into place", func(t *testing.T) {
		k := kept(t)
		victim := filepath.Join(tmpdir(t), "victim.bin")
		os.WriteFile(victim, []byte("VICTIM"), 0o600)
		swapped, linked := false, false
		_, err := resumeWith(t, scripted(reply(rest(5000, nil, nil))), nil, k.file, k.token, map[string]any{
			"progress": func(map[string]any) {
				if swapped {
					return
				}
				swapped = true
				os.Rename(k.part, k.part+".away")
				linked = nil == os.Symlink(victim, k.part)
			}})
		if !swapped {
			t.Fatal("no progress was reported")
		}
		if !linked {
			fmt.Println("binary: this platform made no symbolic link; the swap case is left out")
			return
		}
		refused(t, err, "binary_resume_invalid")
		if "VICTIM" != string(bytesOf(t, victim)) {
			t.Fatal("the victim changed")
		}
		absent(t, k.file)
	})

	add("H26: a failed save's token is on its error, and a later save of the slot keeps it", func(t *testing.T) {
		dir := tmpdir(t)
		s := scripted(func(_ string, def map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return cut(7000, nil), nil
			}
			if headers, _ := def["headers"].(map[string]any); nil != headers["range"] {
				return rest(7000, nil, nil), nil
			}
			return answer(200, typed(map[string]string{"etag": `"k1"`}), full), nil
		})
		_, h := handleOf(t, via(t, s, map[string]any{"attempts": 1}, nil), read)
		_, err := h.Save(bg(), filepath.Join(dir, "a.bin"), map[string]any{"keepPartial": true}, nil)
		perr, _ := refused(t, err, "binary_truncated").(*sdk.ProjectNameError)
		if float64(7000) != perr.Resume["offset"] || strings.Contains(errText(err), dir) {
			t.Fatalf("resume %v: %s", perr.Resume, errText(err))
		}
		// The error masks a credential that the token's match holds.
		token := tokenOf(t, h)
		if !reflect.DeepEqual(merged(perr.Resume, map[string]any{"match": token["match"]}), token) {
			t.Fatalf("token %v, on the error %v", token, perr.Resume)
		}
		if _, err := h.Save(bg(), filepath.Join(dir, "b.bin"), nil, nil); nil != err {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(token, tokenOf(t, h)) {
			t.Fatal("a later save of the slot dropped the token")
		}
		if _, err := h.Save(bg(), filepath.Join(dir, "a.bin"), map[string]any{"resume": perr.Resume}, nil); nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, filepath.Join(dir, "a.bin"), full)
		if nil != tokenOf(t, h) {
			t.Fatal("the resumed save left its token")
		}
		if "a.bin,b.bin" != strings.Join(entries(t, dir), ",") {
			t.Fatalf("left %v", entries(t, dir))
		}
	})

	// A disk that fills, through the calls the sink writes with: the first
	// write passes, the second writes half of what it is given before it
	// fails, as the platform's own does, and every one after writes nothing.
	filling := func() func() {
		real := filecall.WriteAt
		calls := 0
		filecall.WriteAt = func(f *os.File, b []byte, at int64) (int, error) {
			calls++
			if 1 == calls {
				return real(f, b, at)
			}
			n := 0
			if 2 == calls {
				n, _ = real(f, b[:len(b)/2], at)
			}
			return n, &os.PathError{Op: "write", Path: f.Name(), Err: syscall.ENOSPC}
		}
		return func() { filecall.WriteAt = real }
	}
	stuck := func() (func(), func() int) {
		real := filecall.Truncate
		calls := 0
		filecall.Truncate = func(f *os.File, _ int64) error {
			calls++
			return &os.PathError{Op: "truncate", Path: f.Name(), Err: syscall.EIO}
		}
		return func() { filecall.Truncate = real }, func() int { return calls }
	}
	// The whole file, with a strong validator, a quarter at a time.
	quarters := func() *letGo {
		q := rsize / 4
		return letGoOf(full[:q], full[q:2*q], full[2*q:3*q], full[3*q:])
	}
	whole := func(etag string, body *letGo) map[string]any {
		return answer(200, typed(map[string]string{"etag": etag, "content-length": strconv.Itoa(rsize)}), body)
	}
	filled := func(string, map[string]any, int) (map[string]any, error) {
		return whole(`"k1"`, quarters()), nil
	}

	add("H44: a write that fails partway through a chunk keeps the partial its token resumes", func(t *testing.T) {
		dir := tmpdir(t)
		file := filepath.Join(dir, "w.bin")
		_, h := handleOf(t, via(t, scripted(filled), nil, nil), read)
		restore := filling()
		defer restore()
		_, err := h.Save(bg(), file, map[string]any{"keepPartial": true}, nil)
		restore()
		perr, _ := refused(t, err, "binary_path_refused").(*sdk.ProjectNameError)
		offset, _ := perr.Resume["offset"].(float64)
		if !(0 < offset) {
			t.Fatal("the error carries no token")
		}
		stat, serr := os.Stat(filepath.Join(dir, fmt.Sprint(perr.Resume["part"])))
		if nil != serr {
			t.Fatal("the token's partial is gone")
		}
		if held := stat.Size(); float64(held) != offset {
			t.Fatalf("the partial holds %d bytes, its token %d", held, int64(offset))
		}
		if _, err := resumeWith(t, scripted(reply(rest(int(offset), nil, nil))), nil, file, perr.Resume,
			nil); nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, file, full)
		if 0 != len(partials(t, dir)) {
			t.Fatalf("left %v", partials(t, dir))
		}
	})

	add("H44: a partial that cannot be rolled back is not kept", func(t *testing.T) {
		dir := tmpdir(t)
		file := filepath.Join(dir, "w.bin")
		_, h := handleOf(t, via(t, scripted(filled), nil, nil), read)
		restoreWrite := filling()
		defer restoreWrite()
		restoreCut, cuts := stuck()
		defer restoreCut()
		_, err := h.Save(bg(), file, map[string]any{"keepPartial": true}, nil)
		restoreWrite()
		restoreCut()
		perr, _ := refused(t, err, "binary_path_refused").(*sdk.ProjectNameError)
		if nil != perr.Resume {
			t.Fatalf("the error carries a token from %v", perr.Resume["offset"])
		}
		if nil != tokenOf(t, h) {
			t.Fatal("the client holds a token for the slot")
		}
		if 0 != len(partials(t, dir)) {
			t.Fatalf("a partial is left beside the destination: %v", partials(t, dir))
		}
		absent(t, file)
		if 0 == cuts() {
			t.Fatal("the partial was never cut back")
		}
	})

	add("H44: a restart whose truncation fails lets its answer go", func(t *testing.T) {
		dir := tmpdir(t)
		restarted := quarters()
		s := scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return cut(5000, nil), nil
			}
			return whole(`"k2"`, restarted), nil
		})
		_, h := handleOf(t, via(t, s, nil, nil), read)
		restore, _ := stuck()
		defer restore()
		_, err := h.Save(bg(), filepath.Join(dir, "g.bin"), map[string]any{"keepPartial": true}, nil)
		restore()
		refused(t, err, "binary_path_refused")
		if 2 != s.count() {
			t.Fatalf("%d request(s)", s.count())
		}
		if released := restarted.count(); 1 != released {
			t.Fatalf("the restart's answer was let go %d time(s)", released)
		}
		if 0 != len(partials(t, dir)) {
			t.Fatalf("a partial is left beside the destination: %v", partials(t, dir))
		}
		if nil != tokenOf(t, h) {
			t.Fatal("the client holds a token for the slot")
		}
	})

	// Each answer is handed over as this SDK's own fetcher hands a file, under
	// body, which the response also reads as its stream.
	held := func(res map[string]any, body *letGo) map[string]any {
		delete(res, "stream")
		res["body"] = body
		return res
	}
	add("every answer the loop leaves is let go once, a broken one before the rest is asked for", func(t *testing.T) {
		head := 5000
		problems := []string{}
		expect := func(good bool, what string, args ...any) {
			if !good {
				problems = append(problems, fmt.Sprintf(what, args...))
			}
		}
		reset := func() error { return fmt.Errorf("read: connection reset by peer") }
		opening := func(body *letGo) map[string]any {
			return held(answer(200, typed(map[string]string{"etag": `"k1"`, "content-length": strconv.Itoa(rsize)}),
				nil), body)
		}
		restOf := func(first int, body *letGo) map[string]any {
			return held(rest(first, nil, nil), body)
		}
		save := func(s *script, opts map[string]any, gctx context.Context, ctrl map[string]any) (string, error) {
			file := filepath.Join(tmpdir(t), "r.bin")
			_, h := handleOf(t, via(t, s, opts, nil), read)
			_, err := h.Save(gctx, file, nil, ctrl)
			return file, err
		}

		a, b, c := letGoOf(full[:head], reset()), letGoOf(full[head:2*head], reset()), letGoOf(full[2*head:])
		seenAtAsk := []int{}
		file, err := save(scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return opening(a), nil
			}
			if 2 == n {
				seenAtAsk = append(seenAtAsk, a.count())
				return restOf(head, b), nil
			}
			seenAtAsk = append(seenAtAsk, b.count())
			return restOf(2*head, c), nil
		}), nil, bg(), nil)
		if nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, file, full)
		expect(reflect.DeepEqual([]int{1, 1}, seenAtAsk), "cut: released before each ask %v", seenAtAsk)
		expect(1 == a.count() && 1 == b.count() && 1 == c.count(), "cut: released %d, %d, %d",
			a.count(), b.count(), c.count())

		d, e := letGoOf(full[:head], reset()), letGoOf(full[head+1:])
		_, err = save(scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return opening(d), nil
			}
			return restOf(head+1, e), nil
		}), nil, bg(), nil)
		refused(t, err, "binary_truncated")
		expect(1 == d.count() && 1 == e.count(), "refused: released %d, %d", d.count(), e.count())

		f := letGoOf(full[:head], full[head:])
		gctx, cancel := context.WithCancel(bg())
		defer cancel()
		_, err = save(scripted(func(string, map[string]any, int) (map[string]any, error) {
			return opening(f), nil
		}), nil, gctx, map[string]any{"progress": func(map[string]any) { cancel() }})
		refused(t, err, "request_aborted")
		expect(1 == f.count(), "aborted: released %d", f.count())

		g := letGoOf(full[:head], func() any {
			time.Sleep(800 * time.Millisecond)
			return full[head:]
		})
		h2 := letGoOf(full[head:])
		stallSeen := []int{}
		file, err = save(scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return opening(g), nil
			}
			stallSeen = append(stallSeen, g.count())
			return restOf(head, h2), nil
		}), map[string]any{"idle": 200}, bg(), nil)
		if nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, file, full)
		expect(reflect.DeepEqual([]int{1}, stallSeen) && 1 == g.count() && 1 == h2.count(),
			"stall: at ask %v, released %d, %d", stallSeen, g.count(), h2.count())

		s1, s2 := letGoOf(full[:head]), letGoOf(full[head:])
		shortSeen := []int{}
		file, err = save(scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
			if 1 == n {
				return opening(s1), nil
			}
			shortSeen = append(shortSeen, s1.count())
			return restOf(head, s2), nil
		}), nil, bg(), nil)
		if nil != err {
			t.Fatal(err)
		}
		mustEqualFile(t, file, full)
		expect(reflect.DeepEqual([]int{1}, shortSeen) && 1 == s1.count() && 1 == s2.count(),
			"short: at ask %v, released %d, %d", shortSeen, s1.count(), s2.count())
		if 0 < len(problems) {
			t.Fatal(strings.Join(problems, "; "))
		}
	})

	// A transport of the caller's may return an answer and an error at once.
	reset := func() error { return fmt.Errorf("read: connection reset by peer") }
	add("H46: an answer returned beside an error is let go", func(t *testing.T) {
		saved := func(given func() map[string]any) (int, error) {
			s := scripted(func(_ string, _ map[string]any, n int) (map[string]any, error) {
				if 1 == n {
					return cut(5000, nil), nil
				}
				return given(), reset()
			})
			_, h := handleOf(t, via(t, s, map[string]any{"attempts": 2}, nil), read)
			_, err := h.Save(bg(), filepath.Join(tmpdir(t), "e.bin"), nil, nil)
			return s.count(), err
		}
		_, alone := saved(func() map[string]any { return nil })
		beside := letGoOf(full[5000:])
		asked, err := saved(func() map[string]any { return held(rest(5000, nil, nil), beside) })
		refused(t, err, "binary_truncated")
		if 2 != asked {
			t.Fatalf("%d request(s)", asked)
		}
		if nil == alone || code(alone) != code(err) || alone.Error() != err.Error() {
			t.Fatalf("the save failed with %q (%v), the error alone with %q (%v)", code(err), err, code(alone), alone)
		}
		if released := beside.count(); 1 != released {
			t.Fatalf("the answer returned beside the error was let go %d time(s)", released)
		}
	})

	add("H46: an answer returned beside an error to a save's first request is let go", func(t *testing.T) {
		saved := func(given func() map[string]any) error {
			_, h := handleOf(t, via(t, scripted(func(string, map[string]any, int) (map[string]any, error) {
				return given(), reset()
			}), nil, nil), read)
			_, err := h.Save(bg(), filepath.Join(tmpdir(t), "e.bin"), nil, nil)
			return err
		}
		alone := saved(func() map[string]any { return nil })
		beside := letGoOf(full)
		err := saved(func() map[string]any {
			return held(answer(200, typed(map[string]string{"etag": `"k1"`, "content-length": strconv.Itoa(rsize)}),
				nil), beside)
		})
		if nil == err || nil == alone || code(alone) != code(err) || alone.Error() != err.Error() {
			t.Fatalf("the save failed with %q (%v), the error alone with %q (%v)", code(err), err, code(alone), alone)
		}
		if released := beside.count(); 1 != released {
			t.Fatalf("the answer returned beside the error was let go %d time(s)", released)
		}
	})

	return out
}
