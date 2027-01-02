package binarytest

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/iotest"
	"time"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// What a server, the path or a caller's callback may do to a transfer, each
// case on a scripted system.fetch unless it names a listener.

type scriptCall struct {
	url  string
	def  map[string]any
	size int
}

type script struct {
	mu    sync.Mutex
	calls []scriptCall
	drain bool
	reply func(u string, def map[string]any, n int) (map[string]any, error)
}

func scripted(reply func(u string, def map[string]any, n int) (map[string]any, error)) *script {
	return &script{reply: reply}
}

func (s *script) fetch(u string, def map[string]any) (map[string]any, error) {
	size := 0
	if s.drain {
		if body, ok := def["body"].(io.Reader); ok {
			all, err := io.ReadAll(body)
			if nil != err {
				return nil, err
			}
			size = len(all)
		} else if body, ok := def["body"].([]byte); ok {
			size = len(body)
		} else if body, ok := def["body"].(string); ok {
			size = len(body)
		}
	}
	s.mu.Lock()
	s.calls = append(s.calls, scriptCall{u, def, size})
	n := len(s.calls)
	s.mu.Unlock()
	return s.reply(u, def, n)
}

func (s *script) count() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.calls)
}

func answer(status int, headers map[string]string, body any) map[string]any {
	hm := map[string]any{}
	for k, v := range headers {
		hm[strings.ToLower(k)] = v
	}
	res := map[string]any{"status": status, "statusText": http.StatusText(status), "headers": hm}
	if 204 == status || 304 == status || nil == body {
		return res
	}
	switch b := body.(type) {
	case []byte:
		res["stream"] = bytes.NewReader(b)
	case string:
		res["stream"] = strings.NewReader(b)
	case io.Reader:
		res["stream"] = b
	}
	return res
}

func jsonAnswer(status int, text string) map[string]any {
	var parsed any
	json.Unmarshal([]byte(text), &parsed)
	return map[string]any{"status": status, "statusText": http.StatusText(status),
		"headers": map[string]any{"content-type": "application/json"},
		"json":    func() any { return parsed }, "body": text}
}

func mediaOf(s slot) string {
	rs, _ := s.point["response"].(map[string]any)
	media, _ := rs["media"].(string)
	if "" == media {
		media = "application/octet-stream"
	}
	return media
}

func typedAs(media string, extra map[string]string) map[string]string {
	out := map[string]string{"content-type": media}
	for k, v := range extra {
		out[k] = v
	}
	return out
}

func via(t *testing.T, s *script, opts map[string]any, sdkopts map[string]any) *sdk.ProjectNameSDK {
	options := map[string]any{"system": map[string]any{"fetch": s.fetch}}
	for k, v := range sdkopts {
		options[k] = v
	}
	return newClient(t, "http://api.test", opts, options)
}

// A body that counts what its consumer pulled, and whether it was closed.
type countedBody struct {
	mu     sync.Mutex
	chunks int
	size   int
	pulls  int
	closed bool
}

func counted(chunks int, size int) *countedBody {
	return &countedBody{chunks: chunks, size: size}
}

func (c *countedBody) Read(buf []byte) (int, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return 0, io.ErrClosedPipe
	}
	c.pulls++
	if c.chunks < c.pulls {
		return 0, io.EOF
	}
	n := c.size
	if len(buf) < n {
		n = len(buf)
	}
	for i := 0; i < n; i++ {
		buf[i] = byte(c.pulls)
	}
	return n, nil
}

func (c *countedBody) Close() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed = true
	return nil
}

func (c *countedBody) seen() (int, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.pulls, c.closed
}

func settle(until func() bool) {
	for i := 0; i < 200 && !until(); i++ {
		time.Sleep(5 * time.Millisecond)
	}
}

// A body whose second read waits until it is let land.
type heldBody struct {
	reads int
	asked chan struct{}
	land  chan struct{}
}

func (b *heldBody) Read(buf []byte) (int, error) {
	b.reads++
	if 2 == b.reads {
		close(b.asked)
		<-b.land
	}
	return min(len(buf), 1024), nil
}

// A body that gives head and then fails with a platform error naming a path.
type failingBody struct {
	head []byte
	done bool
}

func (b *failingBody) Read(buf []byte) (int, error) {
	if !b.done {
		b.done = true
		return copy(buf, b.head), nil
	}
	return 0, fmt.Errorf("read /local/x: connection reset by peer")
}

// A body that records being closed, and holds what it gives.
type closingBody struct {
	io.Reader
	mu     sync.Mutex
	closed bool
}

func (b *closingBody) Close() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.closed = true
	return nil
}

func (b *closingBody) wasClosed() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.closed
}

// A caller's stream that records being closed and yields forever.
type endless struct {
	mu       sync.Mutex
	produced int
	closed   bool
}

func (e *endless) Read(buf []byte) (int, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return 0, io.ErrClosedPipe
	}
	e.produced++
	n := 1024
	if len(buf) < n {
		n = len(buf)
	}
	return n, nil
}

func (e *endless) Close() error {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.closed = true
	return nil
}

func (e *endless) state() (int, bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.produced, e.closed
}

// An error's whole text: its message and its serialised form.
func errText(err error) string {
	raw, _ := json.Marshal(err)
	return err.Error() + string(raw) + fmt.Sprintf("%v %+v", err, err)
}

func partials(t *testing.T, dir string) []string {
	out := []string{}
	for _, name := range entries(t, dir) {
		if strings.HasSuffix(name, ".part") {
			out = append(out, name)
		}
	}
	return out
}

// A FIFO this platform sees as one: a tool that only pretends leaves
// something else behind.
func mkfifo(path string) bool {
	if nil != exec.Command("mkfifo", path).Run() {
		return false
	}
	info, err := os.Lstat(path)
	if nil != err || 0 == info.Mode()&os.ModeNamedPipe {
		os.Remove(path)
		return false
	}
	return true
}

func digestAlg(info map[string]any) map[string]any {
	digest, _ := info["digest"].(map[string]any)
	return digest
}

func hardeningCases(reads []slot, writes []slot, multiparts []slot, stallBase string) []kase {
	out := []kase{}
	add := func(name string, run func(t *testing.T)) {
		out = append(out, kase{name, func(t *testing.T, _ *listener) { run(t) }})
	}
	file := []byte("FILE-" + strings.Repeat("x", 995))

	if 0 < len(reads) {
		read := reads[0]
		media := mediaOf(read)
		typed := func(extra map[string]string) map[string]string { return typedAs(media, extra) }

		add("H1: a 204, a 300 and a redirect past the hop limit are their status errors", func(t *testing.T) {
			for _, status := range []int{204, 300} {
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(status, typed(nil), "CHOICES"), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				_, err := h.Bytes(bg(), nil, nil)
				perr, _ := refused(t, err, "request_status").(*sdk.ProjectNameError)
				if status != perr.Status {
					t.Fatalf("status %d: err.Status %d", status, perr.Status)
				}
			}
			loop := scripted(func(u string, _ map[string]any, _ int) (map[string]any, error) {
				return answer(302, typed(map[string]string{"location": u}), "NOT-THE-FILE"), nil
			})
			_, h := handleOf(t, via(t, loop, nil, nil), read)
			_, err := h.Bytes(bg(), nil, nil)
			perr, _ := refused(t, err, "request_status").(*sdk.ProjectNameError)
			if 302 != perr.Status || 6 != loop.count() {
				t.Fatalf("status %d after %d request(s)", perr.Status, loop.count())
			}
		})

		add("H2: a Content-Range other than the range asked, or unparsable, is refused", func(t *testing.T) {
			table := []struct {
				rng    map[string]any
				header string
			}{
				{map[string]any{"last": 10}, "bytes 0-9/*"},
				{map[string]any{"start": 0, "length": 10}, "bytes 0-9/5"},
				{map[string]any{"start": 5, "length": 3}, "bytes 7-5/*"},
				{map[string]any{"start": 0, "length": 10}, "bytes 0-9/99999999999999999999"},
				{map[string]any{"start": 0, "length": 10}, "bytes +0-9/10"},
				{map[string]any{"start": 0, "length": 10}, "bytes 0x0-9/10"},
			}
			for _, row := range table {
				header := row.header
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(206, typed(map[string]string{"content-range": header, "content-length": "10"}),
						file[:10]), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				_, err := h.Bytes(bg(), map[string]any{"range": row.rng}, nil)
				if "binary_truncated" != code(err) {
					t.Fatalf("%s: %v", header, err)
				}
			}
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(206, typed(map[string]string{"content-range": "bytes 0-9/1000",
					"content-length": "10"}), file[:10]), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			got, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": 0, "length": 10}}, nil)
			if nil != err || !bytes.Equal(got, file[:10]) {
				t.Fatalf("%q %v", got, err)
			}
		})

		add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", func(t *testing.T) {
			hex := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"content-length": "0x10"}), file), nil
			})
			_, h := handleOf(t, via(t, hex, nil, nil), read)
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || len(file) != len(got) {
				t.Fatalf("%d %v", len(got), err)
			}
			for _, length := range []string{"99999999999999999999", "9007199254740993"} {
				big := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(map[string]string{"content-length": length}), file), nil
				})
				_, h = handleOf(t, via(t, big, nil, nil), read)
				_, err = h.Bytes(bg(), nil, nil)
				refused(t, err, "binary_too_large")
				if !strings.Contains(err.Error(), "does not fit a safe integer") {
					t.Fatal(err.Error())
				}
			}
		})

		add("H4: a body that ends before its declared length is binary_truncated, its cause unseen", func(t *testing.T) {
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"content-length": "10"}),
					&failingBody{head: make([]byte, 5)}), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_truncated")
			if text := errText(err); strings.Contains(text, "/local/x") {
				t.Fatal(text)
			}
		})

		add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", func(t *testing.T) {
			if has["stream"] {
				for _, bad := range []any{-1, -1.0, 1.5} {
					s := scripted(func(string, map[string]any, int) (map[string]any, error) {
						return answer(200, typed(nil), file), nil
					})
					_, h := handleOf(t, via(t, s, map[string]any{"size": map[string]any{"max": bad}}, nil), read)
					reader, err := h.Stream(bg(), nil, nil)
					if nil != err {
						t.Fatal(err)
					}
					got, err := io.ReadAll(reader)
					if nil != err || len(file) != len(got) {
						t.Fatalf("size.max %v: %d %v", bad, len(got), err)
					}
				}
			}
			for _, bad := range []any{-1, 1.5} {
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(nil), file), nil
				})
				_, h := handleOf(t, via(t, s, map[string]any{"idle": bad, "connect": bad}, nil), read)
				if got, err := h.Bytes(bg(), nil, nil); nil != err || len(file) != len(got) {
					t.Fatalf("idle %v: %d %v", bad, len(got), err)
				}
			}
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(nil), file), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"start": core.MaxSafeInteger, "length": 2}}, nil)
			refused(t, err, "binary_range_invalid")
			if 0 != s.count() {
				t.Fatal("a request was sent")
			}
		})

		add("H6: a digest that does not parse fails closed; of two, the last counts", func(t *testing.T) {
			bad := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"repr-digest": "sha-256=:not base64!:"}), file), nil
			})
			_, h := handleOf(t, via(t, bad, nil, nil), read)
			_, err := h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_digest_mismatch")
			if !strings.Contains(err.Error(), "sha-256 digest is not a base64 value") {
				t.Fatal(err.Error())
			}
			twice := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"repr-digest": sha("sha-256", []byte("x")) + ", " +
					sha("sha-256", file)}), file), nil
			})
			_, h = handleOf(t, via(t, twice, nil, nil), read)
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || !bytes.Equal(got, file) || has["digest"] != digestAlg(infoOf(t, h))["verified"] {
				t.Fatalf("%v %v", err, infoOf(t, h))
			}
		})

		add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled", func(t *testing.T) {
			body := counted(1024, 1024)
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(500, map[string]string{"content-type": "application/json"}, body), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Bytes(bg(), nil, nil)
			if perr, ok := err.(*sdk.ProjectNameError); !ok || 500 != perr.Status {
				t.Fatalf("%v", err)
			}
			settle(func() bool { _, closed := body.seen(); return closed })
			if pulls, closed := body.seen(); 64+3 < pulls || !closed {
				t.Fatalf("pulled %d chunks of the error body, closed %v", pulls, closed)
			}
		})

		add("H13: the explain record never holds the transfer record", func(t *testing.T) {
			canary := []byte("H13-CANARY-" + strings.Repeat("z", 40))
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(nil), canary), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			explain := map[string]any{}
			if _, err := h.Bytes(bg(), nil, map[string]any{"explain": explain}); nil != err {
				t.Fatal(err)
			}
			fetchdef, _ := explain["fetchdef"].(map[string]any)
			if nil == fetchdef {
				t.Fatalf("no explain record: %v", explain)
			}
			if _, has := fetchdef["transfer"]; has {
				t.Fatal("the transfer is shown")
			}
			if _, has := fetchdef["reopen"]; has {
				t.Fatal("the reopen is shown")
			}
			raw, _ := json.Marshal(explain)
			if strings.Contains(string(raw), string(canary)) {
				t.Fatal("the content reached the record")
			}
		})

		add("H16: a refused or abandoned download releases its body", func(t *testing.T) {
			wrong := counted(10, 100)
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, map[string]string{"content-type": "text/html"}, wrong), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_type_unexpected")
			if _, closed := wrong.seen(); !closed {
				t.Fatal("the refused body was not closed")
			}
			if has["stream"] {
				left := counted(10, 100)
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(nil), left), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				reader, err := h.Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				reader.Read(make([]byte, 10))
				reader.Close()
				if _, closed := left.seen(); !closed {
					t.Fatal("an abandoned Stream() did not close its body")
				}
			}
		})

		add("H47: an answer that comes once the transfer timer has lapsed is let go", func(t *testing.T) {
			shapes := map[string]int{}
			for _, shape := range []string{"after the lapse", "at the lapse"} {
				body := letGoOf(file)
				returned := make(chan struct{})
				s := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
					if signal, ok := def["signal"].(context.Context); ok && "at the lapse" == shape {
						<-signal.Done()
					} else {
						<-returned
					}
					return answer(200, typed(nil), body), nil
				})
				// A project may start retry for every client: one body serves one attempt.
				once := map[string]any{"feature": map[string]any{
					"binary": map[string]any{"active": true, "connect": 20}, "retry": map[string]any{"active": false}}}
				_, h := handleOf(t, via(t, s, nil, once), read)
				_, err := h.Bytes(bg(), nil, nil)
				close(returned)
				refused(t, err, "timeout")
				settle(func() bool { return 0 < body.count() })
				shapes[shape] = body.count()
			}
			if 1 != shapes["after the lapse"] || 1 != shapes["at the lapse"] {
				t.Fatalf("the answers were let go %v time(s)", shapes)
			}
		})

		if has["stream"] {
			add("H42: a stream() that was never read is let go by cancel()", func(t *testing.T) {
				for _, times := range []int{1, 2} {
					body := counted(64, 1024)
					s := scripted(func(string, map[string]any, int) (map[string]any, error) {
						return answer(200, typed(nil), body), nil
					})
					_, h := handleOf(t, via(t, s, nil, nil), read)
					reader, err := h.Stream(bg(), nil, nil)
					if nil != err {
						t.Fatal(err)
					}
					for i := 0; i < times; i++ {
						reader.Close()
					}
					if pulls, closed := body.seen(); !closed || 0 != pulls {
						t.Fatalf("%d: closed %v after %d pulls", times, closed, pulls)
					}
				}
			})

			add("H19: a slow reader holds the download back", func(t *testing.T) {
				body := counted(64, 1024)
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(nil), body), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				reader, err := h.Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				buf := make([]byte, 1024)
				for taken := 0; taken < 3; taken++ {
					reader.Read(buf)
					time.Sleep(time.Millisecond)
				}
				if pulls, _ := body.seen(); 3+3 < pulls {
					t.Fatalf("pulled %d for 3 read", pulls)
				}
				reader.Close()
			})
		}

		add("H20: a supplied fetch is asked not to follow, and its own redirect is refused", func(t *testing.T) {
			hop := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(302, typed(map[string]string{"location": "http://elsewhere.test/f"}), ""), nil
			})
			_, h := handleOf(t, via(t, hop, nil, nil), read)
			_, err := h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_redirect_refused")
			if "manual" != hop.calls[0].def["redirect"] {
				t.Fatalf("the supplied fetch was asked %v", hop.calls[0].def["redirect"])
			}
			followed := scripted(func(string, map[string]any, int) (map[string]any, error) {
				res := answer(200, typed(nil), file)
				res["redirected"] = true
				res["url"] = "http://elsewhere.test/f"
				return res, nil
			})
			_, h = handleOf(t, via(t, followed, nil, nil), read)
			_, err = h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_redirect_refused")
			moved := scripted(func(string, map[string]any, int) (map[string]any, error) {
				res := answer(200, typed(nil), file)
				res["url"] = "http://elsewhere.test/f"
				return res, nil
			})
			_, h = handleOf(t, via(t, moved, nil, nil), read)
			_, err = h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_redirect_refused")
		})

		add("H22: a progress callback that panics never changes a read", func(t *testing.T) {
			progress := func(map[string]any) { panic("CALLER-CALLBACK") }
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(nil), file), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			got, err := h.Bytes(bg(), nil, map[string]any{"progress": progress})
			if nil != err || !bytes.Equal(got, file) || 1 != s.count() {
				t.Fatalf("%v after %d request(s)", err, s.count())
			}
			if has["stream"] {
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(nil), file), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				reader, err := h.Stream(bg(), nil, map[string]any{"progress": progress})
				if nil != err {
					t.Fatal(err)
				}
				got, err := io.ReadAll(reader)
				if nil != err || !bytes.Equal(got, file) {
					t.Fatalf("%v", err)
				}
			}
		})

		add("H29: a coded answer is never digest-verified; identity listed twice is identity", func(t *testing.T) {
			var zipped bytes.Buffer
			zw := gzip.NewWriter(&zipped)
			zw.Write(file)
			zw.Close()
			coded := map[string]string{"content-encoding": "gzip", "content-digest": sha("sha-256", zipped.Bytes()),
				"repr-digest": sha("sha-256", zipped.Bytes())}
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(coded), file), nil
			})
			_, h := handleOf(t, via(t, s, map[string]any{"identity": false}, nil), read)
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || !bytes.Equal(got, file) {
				t.Fatalf("%v", err)
			}
			digest := digestAlg(infoOf(t, h))
			if 3 != len(digest) || "sha-256" != digest["algorithm"] || false != digest["verified"] ||
				"coded" != digest["reason"] {
				t.Fatalf("digest %v", digest)
			}
			required := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(coded), file), nil
			})
			_, h = handleOf(t, via(t, required, map[string]any{"identity": false, "digest": map[string]any{"required": true}}, nil), read)
			_, err = h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_digest_required")
			for _, listed := range []string{"identity, identity", " IDENTITY ,identity"} {
				one := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(map[string]string{"content-encoding": listed,
						"repr-digest": sha("sha-256", file)}), file), nil
				})
				_, h := handleOf(t, via(t, one, nil, nil), read)
				got, err := h.Bytes(bg(), nil, nil)
				if nil != err || !bytes.Equal(got, file) || has["digest"] != digestAlg(infoOf(t, h))["verified"] {
					t.Fatalf("%q: %v %v", listed, err, infoOf(t, h))
				}
			}
		})

		add("A11: a digest name is never a key of a plain table", func(t *testing.T) {
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"repr-digest": "__proto__=:AAAA:, constructor=x, " +
					sha("sha-256", file)}), file), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			if _, err := h.Bytes(bg(), nil, nil); nil != err {
				t.Fatal(err)
			}
			if has["digest"] != digestAlg(infoOf(t, h))["verified"] {
				t.Fatalf("info %v", infoOf(t, h))
			}
		})

		// Only an entity with named slots takes a slot name.
		named := slot{}
		for _, r := range reads {
			if "" != r.slot {
				named = r
			}
		}
		if "" != named.slot {
			add("A11: an unknown slot is refused by Info(), never answered empty", func(t *testing.T) {
				for _, name := range []string{"toString", "__proto__", "nope"} {
					unknown := named
					unknown.slot = name
					_, h := handleOf(t, newClient(t, "http://api.test", nil, nil), unknown)
					_, err := h.Info()
					refused(t, err, "binary_slot_unknown")
				}
			})
		}

		add("A11: an unread body is closed, a 304 and a refusal alike", func(t *testing.T) {
			for _, status := range []int{304, 200} {
				mtype := "text/html"
				if 304 == status {
					mtype = media
				}
				body := &closingBody{Reader: bytes.NewReader(make([]byte, 10))}
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					res := answer(200, map[string]string{"content-type": mtype}, nil)
					res["status"] = status
					res["stream"] = body
					return res, nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				if _, err := h.Bytes(bg(), nil, nil); nil == err {
					t.Fatalf("%d: no refusal", status)
				}
				settle(body.wasClosed)
				if !body.wasClosed() {
					t.Fatalf("the body of a %d was not closed", status)
				}
			}
		})

		if has["stream"] && has["digest"] {
			add("A6: a stream() that fails while it is read is the SDK's error, with its prefix", func(t *testing.T) {
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(map[string]string{"repr-digest": sha("sha-256", []byte("other"))}), file), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				reader, err := h.Stream(bg(), nil, nil)
				if nil != err {
					t.Fatal(err)
				}
				_, err = io.ReadAll(reader)
				refused(t, err, "binary_digest_mismatch")
				if !regexp.MustCompile(`^\w+SDK: \w+: The file does not match`).MatchString(err.Error()) {
					t.Fatal(err.Error())
				}
				if 1 != strings.Count(err.Error(), "SDK: ") {
					t.Fatal(err.Error())
				}
			})
		}
	}

	if 0 < len(reads) && has["fs"] {
		read := reads[0]
		media := mediaOf(read)
		typed := func(extra map[string]string) map[string]string { return typedAs(media, extra) }

		add("H1: a 304 to a conditional save leaves the file and creates nothing", func(t *testing.T) {
			dir := tmpdir(t)
			dest := filepath.Join(dir, "keep.wav")
			os.WriteFile(dest, []byte("PRECIOUS-LOCAL-COPY"), 0o600)
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(304, typed(map[string]string{"etag": `"v1"`}), nil), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Save(bg(), dest, map[string]any{"overwrite": true, "ifNoneMatch": `"v1"`}, nil)
			perr, _ := refused(t, err, "request_status").(*sdk.ProjectNameError)
			if 304 != perr.Status {
				t.Fatalf("status %d", perr.Status)
			}
			if kept, _ := os.ReadFile(dest); "PRECIOUS-LOCAL-COPY" != string(kept) {
				t.Fatalf("the file is now %q", kept)
			}
			if 0 != len(partials(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("H8 H9: a missing directory and a long name are refused before any request, naming no path", func(t *testing.T) {
			dir := tmpdir(t)
			for _, pair := range [][2]string{
				{filepath.Join(dir, "no-such-sub", "x.wav"), "no-such-sub"},
				{filepath.Join(dir, strings.Repeat("n", 300)+".wav"), "nnnnnnnnnn"},
			} {
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(nil), file), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				explain := map[string]any{}
				_, err := h.Save(bg(), pair[0], nil, map[string]any{"explain": explain})
				refused(t, err, "binary_path_refused")
				if 0 != s.count() {
					t.Fatal("a request was sent")
				}
				raw, _ := json.Marshal(explain)
				text := errText(err) + string(raw)
				if strings.Contains(text, dir) || strings.Contains(text, pair[1]) {
					t.Fatal(text)
				}
			}
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(nil), file), nil
			})
			blocker := filepath.Join(dir, "a-file")
			os.WriteFile(blocker, []byte("x"), 0o600)
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.Save(bg(), filepath.Join(blocker, "x.wav"), nil, nil)
			refused(t, err, "binary_path_refused")
			if 0 != s.count() || strings.Contains(errText(err), dir) ||
				!strings.Contains(err.Error(), "directory is not a directory") {
				t.Fatal(errText(err))
			}
		})

		add("H9: a special file is never a destination, nor a source", func(t *testing.T) {
			dir := tmpdir(t)
			fifo := filepath.Join(dir, "pipe")
			if mkfifo(fifo) {
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(nil), file), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				_, err := h.Save(bg(), fifo, map[string]any{"overwrite": true}, nil)
				refused(t, err, "binary_path_refused")
				if 0 != s.count() {
					t.Fatal("a request was sent")
				}
			} else {
				fmt.Println("binary: hardening: no FIFO can be made here; the destination half is not run")
			}
			if _, err := os.Stat("/dev/zero"); nil == err {
				_, err := newClient(t, "http://api.test", nil, nil).Binary.Path("/dev/zero", nil)
				refused(t, err, "binary_source_refused")
			}
		})

		add("H10: a server name of 250 bytes saves whole; of 300, cut at a character", func(t *testing.T) {
			for _, name := range []string{strings.Repeat("a", 246) + ".wav", strings.Repeat("\u00e9", 150) + ".wav"} {
				dir := tmpdir(t)
				header := "attachment; filename*=UTF-8''" + url.PathEscape(name)
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(map[string]string{"content-disposition": header}), file), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				if _, err := h.SaveInto(bg(), dir, nil, nil); nil != err {
					t.Fatal(err)
				}
				names := entries(t, dir)
				if 1 != len(names) || 255 < len(names[0]) || !strings.HasPrefix(name, names[0]) ||
					!utf8Valid(names[0]) {
					t.Fatalf("saved %q", names)
				}
			}
		})

		add("H11 A11: controls, format characters and dotfiles never reach a saved name; the header is read parameter by parameter", func(t *testing.T) {
			table := [][2]string{
				{`attachment; filename=".bashrc"`, "bashrc"},
				{"attachment; filename*=UTF-8''" + url.PathEscape("invoice\u202etxt.exe"), "invoicetxt.exe"},
				{"attachment; filename*=UTF-8''" + url.PathEscape("a\u0085b\u2028c.wav"), "abc.wav"},
				{`attachment; filename="plain.wav"; filename*=UTF-8''bad%ZZ.wav`, "plain.wav"},
				{`attachment; filename="plain.wav"; filename*=UTF-8''bad%FF.wav`, "plain.wav"},
				{"attachment; filename*=UTF-8''%E3%80%80", ""},
				{"attachment; filename*=UTF-8''" + url.PathEscape("invoice\u061ctxt.exe"), "invoicetxt.exe"},
				{"attachment; filename*=UTF-8''" + url.PathEscape("pay\u200bpal.exe"), "paypal.exe"},
				{"attachment; filename*=UTF-8''" + url.PathEscape("\ufeffreport.pdf"), "report.pdf"},
				{"attachment; filename*=UTF-8''" + url.PathEscape("\u200b"), ""},
				{`attachment; filename="safe.txt; filename*=UTF-8''evil.exe"`, "safe.txt; filename=UTF-8''evil.exe"},
				{`attachment; xfilename="chosen.exe"`, ""},
				{`attachment; filename="a.wav"; xfilename*=UTF-8''b.wav`, "a.wav"},
			}
			for _, row := range table {
				header, want := row[0], row[1]
				dir := tmpdir(t)
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(200, typed(map[string]string{"content-disposition": header}), file), nil
				})
				_, h := handleOf(t, via(t, s, nil, nil), read)
				_, err := h.SaveInto(bg(), dir, nil, nil)
				if "" == want {
					if "binary_path_refused" != code(err) {
						t.Fatalf("%s: %v %v", header, err, entries(t, dir))
					}
					continue
				}
				if nil != err {
					t.Fatalf("%s: %v", header, err)
				}
				if names := entries(t, dir); 1 != len(names) || want != names[0] {
					t.Fatalf("%s: saved %q", header, names)
				}
			}
		})

		add("H12 H22: a progress callback that panics is ignored; a body that breaks leaves no partial", func(t *testing.T) {
			dir := tmpdir(t)
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"etag": `"k1"`}), file), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			last := ""
			_, err := h.Save(bg(), filepath.Join(dir, "p.wav"), nil, map[string]any{"progress": func(map[string]any) {
				last = fmt.Sprint(infoOf(t, h)["status"])
				panic("CALLER-CALLBACK")
			}})
			if nil != err {
				t.Fatal(err)
			}
			if names := entries(t, dir); 1 != len(names) || "p.wav" != names[0] || 1 != s.count() {
				t.Fatalf("left %v after %d request(s)", names, s.count())
			}
			if got, _ := os.ReadFile(filepath.Join(dir, "p.wav")); !bytes.Equal(got, file) {
				t.Fatal("the file differs")
			}
			if "200" != last {
				t.Fatalf("the final report came before the record: %s", last)
			}
			broken := tmpdir(t)
			b := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"content-length": strconv.Itoa(len(file))}),
					&failingBody{head: file[:100]}), nil
			})
			_, h = handleOf(t, via(t, b, nil, nil), read)
			_, err = h.Save(bg(), filepath.Join(broken, "p.wav"), nil, nil)
			refused(t, err, "binary_truncated")
			if 0 != len(entries(t, broken)) {
				t.Fatalf("left %v", entries(t, broken))
			}
		})

		add("H14: a cancel from another goroutine interrupts a stalled save, and leaves nothing", func(t *testing.T) {
			dir := tmpdir(t)
			gctx, cancel := context.WithCancel(bg())
			defer cancel()
			_, h := handleOf(t, newClient(t, stallBase, nil, nil), read)
			began := time.Now()
			var once sync.Once
			_, err := h.Save(gctx, filepath.Join(dir, "s.wav"), nil, map[string]any{"progress": func(map[string]any) {
				once.Do(func() { time.AfterFunc(50*time.Millisecond, cancel) })
			}})
			refused(t, err, "request_aborted")
			if 10*time.Second < time.Since(began) {
				t.Fatal("the stalled read was not interrupted")
			}
			if 0 != len(entries(t, dir)) {
				t.Fatalf("left %v", entries(t, dir))
			}
		})

		add("H27: a name the server gives never replaces a file, whatever overwrite says", func(t *testing.T) {
			dir := tmpdir(t)
			os.WriteFile(filepath.Join(dir, "keep-me.cfg"), []byte("LOCAL"), 0o600)
			s := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(map[string]string{"content-disposition": `attachment; filename="keep-me.cfg"`}), file), nil
			})
			_, h := handleOf(t, via(t, s, nil, nil), read)
			_, err := h.SaveInto(bg(), dir, map[string]any{"overwrite": true, "name": "mine.bin"}, nil)
			refused(t, err, "binary_exists")
			if !strings.Contains(err.Error(), "keep-me.cfg") || !strings.Contains(err.Error(), "server") ||
				strings.Contains(err.Error(), dir) {
				t.Fatal(err.Error())
			}
			if kept, _ := os.ReadFile(filepath.Join(dir, "keep-me.cfg")); "LOCAL" != string(kept) {
				t.Fatal("the file was replaced")
			}
			if names := entries(t, dir); 1 != len(names) {
				t.Fatalf("left %v", names)
			}
			os.WriteFile(filepath.Join(dir, "mine.bin"), []byte("OLD"), 0o600)
			plain := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(200, typed(nil), file), nil
			})
			_, h = handleOf(t, via(t, plain, nil, nil), read)
			if _, err := h.SaveInto(bg(), dir, map[string]any{"overwrite": true, "name": "mine.bin"}, nil); nil != err {
				t.Fatal(err)
			}
			if got, _ := os.ReadFile(filepath.Join(dir, "mine.bin")); !bytes.Equal(got, file) {
				t.Fatal("the caller's own name was not replaced")
			}
		})
	}

	if 0 < len(writes) {
		write := writes[0]
		okJSON := func(string, map[string]any, int) (map[string]any, error) {
			return jsonAnswer(200, "{}"), nil
		}

		if has["fs"] {
			add("H8: a path source removed after it was made fails naming no path", func(t *testing.T) {
				dir := tmpdir(t)
				src := filepath.Join(dir, "secret-source-name.wav")
				os.WriteFile(src, file, 0o600)
				s := scripted(okJSON)
				s.drain = true
				client := via(t, s, nil, nil)
				source, err := client.Binary.Path(src, nil)
				if nil != err {
					t.Fatal(err)
				}
				os.Remove(src)
				_, h := handleOf(t, client, write)
				_, err = h.Put(bg(), source, nil, nil)
				refused(t, err, "binary_source_refused")
				if text := errText(err); strings.Contains(text, dir) || strings.Contains(text, "secret-source-name") {
					t.Fatal(text)
				}
			})

			add("H37: a path source replaced by a FIFO or another file is refused, without blocking", func(t *testing.T) {
				dir := tmpdir(t)
				src := filepath.Join(dir, "src.bin")
				s := scripted(okJSON)
				s.drain = true
				client := via(t, s, nil, nil)
				os.WriteFile(src, file, 0o600)
				same, err := client.Binary.Path(src, nil)
				if nil != err {
					t.Fatal(err)
				}
				os.WriteFile(src+".new", bytes.Repeat([]byte{1}, len(file)), 0o600)
				os.Rename(src+".new", src)
				_, h := handleOf(t, client, write)
				_, err = h.Put(bg(), same, nil, nil)
				refused(t, err, "binary_source_refused")
				fifo, err := client.Binary.Path(src, nil)
				if nil != err {
					t.Fatal(err)
				}
				os.Remove(src)
				if !mkfifo(src) {
					fmt.Println("binary: hardening: no FIFO can be made here; the FIFO half is not run")
					return
				}
				began := time.Now()
				done := make(chan error, 1)
				go func() {
					_, err := h.Put(bg(), fifo, nil, nil)
					done <- err
				}()
				select {
				case err := <-done:
					refused(t, err, "binary_source_refused")
				case <-time.After(5 * time.Second):
					// Unblock the open so the goroutine ends.
					if w, err := os.OpenFile(src, os.O_WRONLY, 0); nil == err {
						w.Close()
					}
					t.Fatal("the open blocked")
				}
				if 5*time.Second < time.Since(began) {
					t.Fatal("the open blocked")
				}
			})
		}

		if has["fs"] {
			add("an empty file that has grown when it is sent again is refused", func(t *testing.T) {
				src := filepath.Join(tmpdir(t), "late.bin")
				os.WriteFile(src, nil, 0o600)
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					os.WriteFile(src, []byte("late"), 0o600)
					return answer(307, map[string]string{"location": "/moved"}, nil), nil
				})
				client := via(t, s, nil, nil)
				source, err := client.Binary.Path(src, nil)
				if nil != err {
					t.Fatal(err)
				}
				_, h := handleOf(t, client, write)
				_, err = h.Put(bg(), source, nil, nil)
				refused(t, err, "binary_source_refused")
				if 1 != len(s.calls) {
					t.Fatalf("%d request(s)", len(s.calls))
				}
			})
		}

		if has["stream"] {
			add("a stream source declaring more bytes than it yields, or fewer, is refused", func(t *testing.T) {
				for declared, said := range map[int]string{10: "gave 5 of the 10 bytes", 3: "more than the 3 bytes"} {
					s := scripted(okJSON)
					s.drain = true
					client := via(t, s, nil, nil)
					src, err := client.Binary.Stream(bytes.NewReader(make([]byte, 5)), map[string]any{"size": declared})
					if nil != err {
						t.Fatal(err)
					}
					_, h := handleOf(t, client, write)
					_, err = h.Put(bg(), src, nil, nil)
					if "binary_source_refused" != code(err) || !strings.Contains(err.Error(), said) {
						t.Fatalf("size %d: %v", declared, err)
					}
				}
			})

			add("a stream that declares no bytes and gives some sends nothing", func(t *testing.T) {
				s := scripted(okJSON)
				client := via(t, s, nil, nil)
				src, err := client.Binary.Stream(bytes.NewReader(make([]byte, 3)), map[string]any{"size": 0})
				if nil != err {
					t.Fatal(err)
				}
				_, h := handleOf(t, client, write)
				_, err = h.Put(bg(), src, nil, nil)
				refused(t, err, "binary_source_refused")
				s.mu.Lock()
				defer s.mu.Unlock()
				if 0 != len(s.calls) {
					t.Fatalf("%d request(s)", len(s.calls))
				}
			})

			add("a call given up on as its stream stalls ends at once", func(t *testing.T) {
				s := scripted(okJSON)
				client := via(t, s, nil, nil)
				stalled, writer := io.Pipe()
				defer writer.Close()
				src, err := client.Binary.Stream(stalled, map[string]any{"size": 0})
				if nil != err {
					t.Fatal(err)
				}
				_, h := handleOf(t, client, write)
				ctx, stop := context.WithTimeout(bg(), 30*time.Millisecond)
				defer stop()
				_, err = h.Put(ctx, src, nil, nil)
				refused(t, err, "request_aborted")
			})

			add("a stream longer than it declares gives no request the whole of that length", func(t *testing.T) {
				src, err := via(t, scripted(okJSON), nil, nil).Binary.Stream(bytes.NewReader(make([]byte, 5)), map[string]any{"size": 3})
				if nil != err {
					t.Fatal(err)
				}
				body, err := src.Open()
				if nil != err {
					t.Fatal(err)
				}
				defer body.Close()
				if got, err := io.ReadAll(io.LimitReader(body, 3)); nil == err || 3 == len(got) {
					t.Fatalf("it gave %d byte(s), %v", len(got), err)
				}
			})

			add("H15: an upload answered early releases its stream source", func(t *testing.T) {
				caller := &endless{}
				s := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return jsonAnswer(413, "{}"), nil
				})
				client := via(t, s, nil, nil)
				src, err := client.Binary.Stream(caller, nil)
				if nil != err {
					t.Fatal(err)
				}
				_, h := handleOf(t, client, write)
				_, err = h.Put(bg(), src, nil, nil)
				if perr, ok := err.(*sdk.ProjectNameError); !ok || 413 != perr.Status {
					t.Fatalf("%v", err)
				}
				settle(func() bool { _, closed := caller.state(); return closed })
				if _, closed := caller.state(); !closed {
					t.Fatal("the caller's stream was not closed")
				}
			})

			add("a read that lands after its call has ended is not reported", func(t *testing.T) {
				caller := &heldBody{asked: make(chan struct{}), land: make(chan struct{})}
				read := make(chan struct{})
				s := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
					body, _ := def["body"].(io.Reader)
					go func() {
						defer close(read)
						io.CopyN(io.Discard, body, 2048)
					}()
					<-caller.asked
					return jsonAnswer(413, "{}"), nil
				})
				client := via(t, s, nil, nil)
				src, err := client.Binary.Stream(caller, nil)
				if nil != err {
					t.Fatal(err)
				}
				_, h := handleOf(t, client, write)
				var reports atomic.Int32
				_, err = h.Put(bg(), src, nil, map[string]any{"progress": func(map[string]any) { reports.Add(1) }})
				if perr, ok := err.(*sdk.ProjectNameError); !ok || 413 != perr.Status {
					t.Fatalf("%v", err)
				}
				during := reports.Load()
				// Reports come at most ten a second.
				time.Sleep(150 * time.Millisecond)
				close(caller.land)
				<-read
				if 1 != during || 1 != reports.Load() {
					t.Fatalf("%d report(s) by the end of the call, %d in all", during, reports.Load())
				}
			})

			add("H19: a slow transport holds the upload back", func(t *testing.T) {
				caller := &endless{}
				seen := -1
				s := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
					body, _ := def["body"].(io.Reader)
					buf := make([]byte, 1024)
					io.ReadFull(body, buf)
					io.ReadFull(body, buf)
					time.Sleep(time.Millisecond)
					seen, _ = caller.state()
					return jsonAnswer(413, "{}"), nil
				})
				client := via(t, s, nil, nil)
				src, err := client.Binary.Stream(caller, nil)
				if nil != err {
					t.Fatal(err)
				}
				_, h := handleOf(t, client, write)
				h.Put(bg(), src, nil, nil)
				if seen < 0 || 2+3 < seen {
					t.Fatalf("produced %d chunks for 2 read", seen)
				}
			})
		}

		add("H22 B10: a progress callback that panics never changes a put; Info() has the bytes sent", func(t *testing.T) {
			progress := func(map[string]any) { panic("CALLER-CALLBACK") }
			s := scripted(okJSON)
			s.drain = true
			client := via(t, s, nil, nil)
			ent, h := handleOf(t, client, write)
			sizes := []string{}
			if _, err := h.Put(bg(), make([]byte, 300), nil, map[string]any{"progress": func(p map[string]any) {
				sizes = append(sizes, fmt.Sprint(infoOf(t, h)["size"]))
				progress(p)
			}}); nil != err {
				t.Fatal(err)
			}
			if "300" != fmt.Sprint(infoOf(t, h)["size"]) || 0 == len(sizes) || "300" != sizes[len(sizes)-1] {
				t.Fatalf("info %v, reported %v", infoOf(t, h), sizes)
			}
			if has["stream"] {
				src, _ := client.Binary.Stream(bytes.NewReader(make([]byte, 400)), map[string]any{"size": 400})
				arm(ent, write)
				if _, err := h.Put(bg(), src, nil, map[string]any{"progress": progress}); nil != err {
					t.Fatal(err)
				}
				if "400" != fmt.Sprint(infoOf(t, h)["size"]) {
					t.Fatalf("info %v", infoOf(t, h))
				}
			}
		})
	}

	if 0 < len(multiparts) {
		multi := multiparts[0]
		field := multipartField(multi)
		add("H21: a multipart create answered 302 is refused; a 303 is followed", func(t *testing.T) {
			for _, status := range []int{302, 301} {
				s := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
					if "POST" == def["method"] {
						return answer(status, map[string]string{"location": "/elsewhere"}, ""), nil
					}
					return jsonAnswer(200, `{"id":"p1"}`), nil
				})
				s.drain = true
				client := via(t, s, nil, nil)
				args := callArgs(multi)
				args[field] = client.Binary.Bytes(file, nil)
				_, err := core.RunBinaryOp(entityOf(client, multi.accessor), multi.op, args, nil)
				if "binary_redirect_refused" != code(err) {
					t.Fatalf("%d: %v", status, err)
				}
			}
			see := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
				if "POST" == def["method"] {
					return answer(303, map[string]string{"location": "/done"}, ""), nil
				}
				return jsonAnswer(200, `{"id":"p1"}`), nil
			})
			see.drain = true
			client := via(t, see, nil, nil)
			args := callArgs(multi)
			args[field] = client.Binary.Bytes(file, nil)
			if _, err := core.RunBinaryOp(entityOf(client, multi.accessor), multi.op, args, nil); nil != err {
				t.Fatal(err)
			}
			methods := []string{}
			for _, c := range see.calls {
				methods = append(methods, fmt.Sprint(c.def["method"]))
			}
			if "POST,GET" != strings.Join(methods, ",") {
				t.Fatalf("methods %v", methods)
			}
		})
	}

	return append(out, resumeHardeningCases(reads)...)
}

func utf8Valid(text string) bool {
	return strings.ToValidUTF8(text, "\ufffd") == text
}

func multipartField(s slot) string {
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

const bigSize = 1048576

const cutAt = 200000

func whole() []byte {
	out := make([]byte, bigSize)
	for i := range out {
		out[i] = byte((i*13 + 5) & 255)
	}
	return out
}

// A raw listener, no HTTP library: it declares the whole file, sends part of
// it, and closes the connection once that part is flushed. A range is
// answered whole, from where it starts; asked holds each request's start.
type earlyAsked struct {
	mu     sync.Mutex
	starts []string
}

func (a *earlyAsked) list() []string {
	a.mu.Lock()
	defer a.mu.Unlock()
	return append([]string(nil), a.starts...)
}

var earlyRange = regexp.MustCompile(`(?i)^range:\s*bytes=(\d+)-`)

func earlyListener(t *testing.T, media string) string {
	base, _ := earlyListenerAsked(t, media)
	return base
}

func earlyListenerAsked(t *testing.T, media string) (string, *earlyAsked) {
	asked := &earlyAsked{}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	data := whole()
	go func() {
		for {
			conn, err := ln.Accept()
			if nil != err {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				head := bufio.NewReader(conn)
				start := ""
				for {
					line, err := head.ReadString('\n')
					if nil != err || "\r\n" == line {
						break
					}
					if m := earlyRange.FindStringSubmatch(line); nil != m {
						start = m[1]
					}
				}
				asked.mu.Lock()
				asked.starts = append(asked.starts, start)
				asked.mu.Unlock()
				if "" != start {
					from, _ := strconv.Atoi(start)
					fmt.Fprintf(conn, "HTTP/1.1 206 Partial Content\r\ncontent-type: %s\r\ncontent-length: %d\r\n"+
						"etag: \"t1\"\r\naccept-ranges: bytes\r\nrepr-digest: %s\r\ncontent-range: bytes %d-%d/%d\r\n"+
						"connection: close\r\n\r\n", media, bigSize-from, sha("sha-256", data), from, bigSize-1, bigSize)
					conn.Write(data[from:])
					return
				}
				fmt.Fprintf(conn, "HTTP/1.1 200 OK\r\ncontent-type: %s\r\ncontent-length: %d\r\n"+
					"etag: \"t1\"\r\naccept-ranges: bytes\r\nrepr-digest: %s\r\nconnection: close\r\n\r\n",
					media, bigSize, sha("sha-256", data))
				conn.Write(data[:cutAt])
			}(conn)
		}
	}()
	return "http://" + ln.Addr().String(), asked
}

func floodListener(t *testing.T, media string) string {
	data := whole()[:cutAt]
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", media)
		w.Header().Set("Content-Length", strconv.Itoa(cutAt))
		w.WriteHeader(200)
		w.Write(data)
	}))
	t.Cleanup(server.Close)
	return server.URL
}

// A listener that answers by the first part of the path. What states no length has
// no end either: its connection stays open for as long as the caller's does.
func oddListener(t *testing.T, media string) string {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	why, zipped := `{"why":"held"}`, bytes.Buffer{}
	zw := gzip.NewWriter(&zipped)
	zw.Write([]byte(why))
	zw.Close()
	say := func(status string, media string, text string) string {
		return "HTTP/1.1 " + status + "\r\nconnection: close\r\ncontent-type: " + media + "\r\n\r\n" + text
	}
	coded := func(text string) string {
		return say("403 Forbidden", "application/json\r\ncontent-encoding: gzip\r\ncontent-length: "+
			strconv.Itoa(len(text)), text)
	}
	says := map[string]string{
		"open":  say("403 Forbidden", "application/json", why),
		"cut":   say("403 Forbidden", "application/json\r\ncontent-length: 99", why),
		"coded": coded(zipped.String()),
		"false": coded(why),
		"moved": say("302 Found", "application/json\r\nlocation: /file", why),
		"file":  say("200 OK", media+"\r\ncontent-length: 4", "FILE"),
	}
	go func() {
		for {
			conn, err := ln.Accept()
			if nil != err {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				asked, err := http.ReadRequest(bufio.NewReader(conn))
				if nil != err {
					return
				}
				kind := strings.Split(asked.URL.Path, "/")[1]
				io.WriteString(conn, says[kind])
				if "cut" != kind {
					io.Copy(io.Discard, conn)
				}
			}(conn)
		}
	}()
	return "http://" + ln.Addr().String()
}

// A listener that answers an upload unread, and closes: 200 below /done, else 413.
func unreadListener(t *testing.T) string {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			conn, err := ln.Accept()
			if nil != err {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				head := bufio.NewReader(conn)
				said := "413 Content Too Large"
				for {
					line, err := head.ReadString('\n')
					if nil != err || "\r\n" == line {
						break
					}
					if strings.Contains(line, " /done/") {
						said = "200 OK"
					}
				}
				fmt.Fprintf(conn, "HTTP/1.1 %s\r\ncontent-type: application/json\r\ncontent-length: 2\r\n\r\n{}", said)
				conn.(*net.TCPConn).CloseWrite()
				time.Sleep(300 * time.Millisecond)
			}(conn)
		}
	}()
	return "http://" + ln.Addr().String()
}

// A listener that takes every request whole, and answers those below /late
// after a while; and what it took there.
func slowListener(t *testing.T) (string, func() string) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if nil != err {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	var mu sync.Mutex
	var took bytes.Buffer
	go func() {
		for {
			conn, err := ln.Accept()
			if nil != err {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				late := false
				buf := make([]byte, 65536)
				for first := true; ; first = false {
					n, err := conn.Read(buf)
					if nil != err {
						return
					}
					if first && strings.Contains(string(buf[:n]), " /late/") {
						late = true
						time.AfterFunc(2*time.Second, func() {
							fmt.Fprint(conn, "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n"+
								"content-length: 2\r\nconnection: close\r\n\r\n{}")
						})
					}
					if late {
						mu.Lock()
						took.Write(buf[:n])
						mu.Unlock()
					}
				}
			}(conn)
		}
	}()
	return "http://" + ln.Addr().String(), func() string {
		mu.Lock()
		defer mu.Unlock()
		return took.String()
	}
}

// The error names the limit that the transfer ran into.
func limited(t *testing.T, err error, kind string, ms int) {
	t.Helper()
	limit := refused(t, err, "timeout").(*sdk.ProjectNameError).Timeout
	if kind != limit["kind"] || ms != limit["ms"] {
		t.Fatalf("%v, not %s %d: %v", limit, kind, ms, err)
	}
}

func transportCases(reads []slot, writes []slot, multiparts []slot) []kase {
	out := []kase{}
	add := func(name string, run func(t *testing.T)) {
		out = append(out, kase{name, func(t *testing.T, _ *listener) { run(t) }})
	}
	file := []byte("FILE-" + strings.Repeat("y", 995))

	if 0 < len(reads) {
		read := reads[0]
		media := mediaOf(read)
		typed := func(extra map[string]string) map[string]string { return typedAs(media, extra) }

		if has["stream"] {
			add("H23: a body closed early under a slow reader fails the call, not the process", func(t *testing.T) {
				_, h := handleOf(t, newClient(t, earlyListener(t, media), nil, nil), read)
				took := 0
				_, err := h.Pipe(bg(), func(chunk []byte) error {
					took += len(chunk)
					time.Sleep(15 * time.Millisecond)
					return nil
				}, nil, nil)
				refused(t, err, "binary_truncated")
				if bigSize <= took {
					t.Fatalf("took %d", took)
				}
			})
		}

		if has["fs"] {
			add("H23: a body closed early fails a save and leaves nothing behind", func(t *testing.T) {
				dir := tmpdir(t)
				_, h := handleOf(t, newClient(t, earlyListener(t, media), map[string]any{"attempts": 1}, nil), read)
				_, err := h.Save(bg(), filepath.Join(dir, "early.bin"), nil, nil)
				refused(t, err, "binary_truncated")
				if 0 != len(entries(t, dir)) {
					t.Fatalf("left %v", entries(t, dir))
				}
			})
		}

		if has["fs"] && has["resume"] {
			add("H23: a body closed early is asked again from where it stopped, and completes", func(t *testing.T) {
				base, asked := earlyListenerAsked(t, media)
				file := filepath.Join(tmpdir(t), "resumed.bin")
				_, h := handleOf(t, newClient(t, base, nil, nil), read)
				if _, err := h.Save(bg(), file, nil, nil); nil != err {
					t.Fatal(err)
				}
				starts := asked.list()
				from, _ := strconv.Atoi(starts[len(starts)-1])
				if 2 != len(starts) || "" != starts[0] || from <= 0 || cutAt < from {
					t.Fatalf("asked %v", starts)
				}
				mustEqualFile(t, file, whole())
			})
		}

		add("a refusal keeps its status and a redirect is followed, whatever becomes of their text", func(t *testing.T) {
			base := oddListener(t, media)
			says := func(of string, client *sdk.ProjectNameSDK, body any) {
				_, h := handleOf(t, client, read)
				_, err := h.Bytes(bg(), nil, nil)
				perr := refused(t, err, "request_status").(*sdk.ProjectNameError)
				result, _ := perr.Result.(map[string]any)
				text, _ := result["body"].(map[string]any)
				if 403 != perr.Status || body != text["why"] {
					t.Fatalf("%s: %d %v", of, perr.Status, result["body"])
				}
			}
			for path, body := range map[string]any{"/open": "held", "/cut": "held", "/coded": "held", "/false": nil} {
				says(path, newClient(t, base+path, map[string]any{"connect": 1000, "idle": 1000}, nil), body)
			}
			says("a supplied fetch", via(t, scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(403, map[string]string{"content-type": "application/json"}, io.MultiReader(
					strings.NewReader(`{"why":"held"}`), iotest.ErrReader(errors.New("cut")))), nil
			}), nil, nil), "held")
			began := time.Now()
			_, h := handleOf(t, newClient(t, base+"/moved", map[string]any{"connect": 20000, "idle": 20000}, nil), read)
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || "FILE" != string(got) || 10*time.Second < time.Since(began) {
				t.Fatalf("%q after %v: %v", got, time.Since(began), err)
			}
		})

		add("H28: a suffix range is answered whole, or refused", func(t *testing.T) {
			short := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(206, typed(map[string]string{"content-range": "bytes 998-999/1000",
					"content-length": "2"}), file[:2]), nil
			})
			_, h := handleOf(t, via(t, short, nil, nil), read)
			_, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"last": 100}}, nil)
			refused(t, err, "binary_truncated")
			all := scripted(func(string, map[string]any, int) (map[string]any, error) {
				return answer(206, typed(map[string]string{"content-range": "bytes 0-69/70",
					"content-length": "70"}), file[:70]), nil
			})
			_, h = handleOf(t, via(t, all, nil, nil), read)
			got, err := h.Bytes(bg(), map[string]any{"range": map[string]any{"last": 100}}, nil)
			if nil != err || !bytes.Equal(got, file[:70]) {
				t.Fatalf("%d %v", len(got), err)
			}
		})

		if has["stream"] {
			add("H30: the idle limit times the network, not a reader that waits", func(t *testing.T) {
				// Each reader waits once, half as long again as the limit; the
				// three run side by side.
				base := floodListener(t, media)
				opts := map[string]any{"idle": 1000}
				const wait = 1500 * time.Millisecond
				handles := make([]handle, 3)
				for i := range handles {
					_, handles[i] = handleOf(t, newClient(t, base, opts, nil), read)
				}
				streamed := func(h handle) error {
					reader, err := h.Stream(bg(), nil, nil)
					if nil != err {
						return err
					}
					got := 0
					buf := make([]byte, 65536)
					for {
						n, err := reader.Read(buf)
						if 0 == got && 0 < n {
							time.Sleep(wait)
						}
						got += n
						if io.EOF == err {
							break
						}
						if nil != err {
							return err
						}
					}
					if cutAt != got {
						return fmt.Errorf("read %d", got)
					}
					return nil
				}
				piped := func(h handle) error {
					took := 0
					_, err := h.Pipe(bg(), func(chunk []byte) error {
						if 0 == took {
							time.Sleep(wait)
						}
						took += len(chunk)
						return nil
					}, nil, nil)
					if nil != err || cutAt != took {
						return fmt.Errorf("piped %d %v", took, err)
					}
					return nil
				}
				unread := func(h handle) error {
					reader, err := h.Stream(bg(), nil, nil)
					if nil != err {
						return err
					}
					time.Sleep(wait)
					late, err := io.ReadAll(reader)
					if nil != err || cutAt != len(late) {
						return fmt.Errorf("late %d %v", len(late), err)
					}
					return nil
				}
				runs := []func(handle) error{streamed, piped, unread}
				errs := make([]error, len(runs))
				var wg sync.WaitGroup
				for i, run := range runs {
					wg.Add(1)
					go func(i int, run func(handle) error) {
						defer wg.Done()
						errs[i] = run(handles[i])
					}(i, run)
				}
				wg.Wait()
				for _, err := range errs {
					if nil != err {
						t.Fatal(err)
					}
				}
			})
		}

		add("A11: a redirect's body is closed, followed or refused", func(t *testing.T) {
			hopBody := &closingBody{Reader: bytes.NewReader([]byte("x"))}
			hop := scripted(func(u string, _ map[string]any, _ int) (map[string]any, error) {
				if strings.HasSuffix(u, "/g") {
					return answer(200, typed(nil), file), nil
				}
				res := answer(302, map[string]string{"location": "/g"}, nil)
				res["stream"] = hopBody
				return res, nil
			})
			_, h := handleOf(t, via(t, hop, nil, nil), read)
			got, err := h.Bytes(bg(), nil, nil)
			if nil != err || !bytes.Equal(got, file) {
				t.Fatalf("%v", err)
			}
			awayBody := &closingBody{Reader: bytes.NewReader([]byte("x"))}
			away := scripted(func(string, map[string]any, int) (map[string]any, error) {
				res := answer(302, map[string]string{"location": "http://elsewhere.test/f"}, nil)
				res["stream"] = awayBody
				return res, nil
			})
			_, h = handleOf(t, via(t, away, nil, nil), read)
			_, err = h.Bytes(bg(), nil, nil)
			refused(t, err, "binary_redirect_refused")
			if !hopBody.wasClosed() || !awayBody.wasClosed() {
				t.Fatalf("closed: hop %v, away %v", hopBody.wasClosed(), awayBody.wasClosed())
			}
		})
	}

	// A request that carries a file follows a 307 or 308 by the upload rule,
	// or fails; the redirect is never its answer.
	redirected := func(t *testing.T, send func(client *sdk.ProjectNameSDK, source any) error, mtype string) {
		for _, status := range []int{307, 308} {
			near := scripted(func(u string, _ map[string]any, _ int) (map[string]any, error) {
				if strings.HasSuffix(u, "/moved") {
					return jsonAnswer(200, `{"id":"p1"}`), nil
				}
				return answer(status, map[string]string{"location": "/moved"}, ""), nil
			})
			near.drain = true
			client := via(t, near, nil, nil)
			var source any = client.Binary.Bytes(file, map[string]any{"type": mtype})
			if has["fs"] {
				path := filepath.Join(tmpdir(t), "up.bin")
				os.WriteFile(path, file, 0o600)
				made, err := client.Binary.Path(path, map[string]any{"type": mtype})
				if nil != err {
					t.Fatal(err)
				}
				source = made
			}
			if err := send(client, source); nil != err {
				t.Fatalf("%d: %v", status, err)
			}
			if 2 != len(near.calls) || "http://api.test/moved" != near.calls[1].url ||
				near.calls[0].size != near.calls[1].size || near.calls[1].size < len(file) {
				t.Fatalf("%d: %d call(s), %v", status, len(near.calls), near.calls)
			}
			for _, location := range []string{"https://elsewhere.test/moved", ""} {
				headers := map[string]string{}
				if "" != location {
					headers["location"] = location
				}
				far := scripted(func(string, map[string]any, int) (map[string]any, error) {
					return answer(status, headers, ""), nil
				})
				far.drain = true
				client := via(t, far, nil, nil)
				err := send(client, client.Binary.Bytes(file, map[string]any{"type": mtype}))
				if "binary_redirect_refused" != code(err) || 1 != far.count() {
					t.Fatalf("%d %q: %v after %d call(s)", status, location, err, far.count())
				}
			}
		}
	}

	if 0 < len(multiparts) {
		multi := multiparts[0]
		field := multipartField(multi)
		add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", func(t *testing.T) {
			redirected(t, func(client *sdk.ProjectNameSDK, source any) error {
				args := callArgs(multi)
				args[field] = source
				_, err := core.RunBinaryOp(entityOf(client, multi.accessor), multi.op, args, nil)
				return err
			}, "application/octet-stream")
		})
	}

	if 0 < len(writes) {
		write := writes[0]
		rb, _ := write.point["body"].(map[string]any)
		mtype, _ := rb["media"].(string)
		if "" == mtype {
			mtype = "application/octet-stream"
		}
		add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails", func(t *testing.T) {
			redirected(t, func(client *sdk.ProjectNameSDK, source any) error {
				args := callArgs(write)
				args["$body"] = source
				_, err := core.RunBinaryOp(entityOf(client, write.accessor), write.op, args, nil)
				return err
			}, mtype)
		})
	}

	if own, ok := takesAny(writes); ok {
		add("an upload answered before it was read whole ends with that answer", func(t *testing.T) {
			// More than the sockets take at once.
			large := make([]byte, 1<<24)
			sources := []map[string]any{nil}
			if has["stream"] {
				sources = append(sources, map[string]any{"size": len(large)}, map[string]any{})
			}
			base := unreadListener(t)
			for path, status := range map[string]int{"": 413, "/done": 200} {
				for _, opts := range sources {
					client := newClient(t, base+path, nil, nil)
					var source any = large
					if nil != opts {
						streamed, err := client.Binary.Stream(bytes.NewBuffer(append([]byte(nil), large...)), opts)
						if nil != err {
							t.Fatal(err)
						}
						source = streamed
					}
					_, h := handleOf(t, client, own)
					_, err := h.Put(bg(), source, nil, nil)
					got := 200
					if perr, ok := err.(*sdk.ProjectNameError); ok {
						got = perr.Status
					}
					// Elsewhere than on Linux a reset can take the answer with it before it is read.
					if status != got && ("linux" == runtime.GOOS || -1 != got) {
						t.Fatalf("%q %v: %d, not %d: %v", path, opts, got, status, err)
					}
				}
			}
		})

		add("an upload from memory runs on past the connect limit while it moves", func(t *testing.T) {
			base, took := slowListener(t)
			file := whole()[:200000]
			_, h := handleOf(t, newClient(t, base+"/late", map[string]any{"connect": 1000, "idle": 20000}, nil), own)
			if _, err := h.Put(bg(), file, nil, nil); nil != err {
				t.Fatal(err)
			}
			head, body, _ := strings.Cut(took(), "\r\n\r\n")
			if !strings.Contains(strings.ToLower(head)+"\r\n", "\r\ncontent-length: 200000\r\n") || string(file) != body {
				t.Fatalf("%s\n%d bytes", head, len(body))
			}

			_, h = handleOf(t, newClient(t, base, map[string]any{"connect": 20000, "idle": 300}, nil), own)
			_, err := h.Put(bg(), file, nil, nil)
			limited(t, err, "idle", 300)
		})

		add("an upload from memory ends with its caller's signal", func(t *testing.T) {
			ln, err := net.Listen("tcp", "127.0.0.1:0")
			if nil != err {
				t.Fatal(err)
			}
			defer ln.Close()
			gctx, stop := context.WithCancel(bg())
			defer stop()
			took := make(chan int, 1)
			go func() {
				all := 0
				defer func() { took <- all }()
				conn, err := ln.Accept()
				if nil != err {
					return
				}
				defer conn.Close()
				// Reads bit by bit, and has the call cancelled by the first of them.
				for buf := make([]byte, 65536); ; time.Sleep(10 * time.Millisecond) {
					n, err := conn.Read(buf)
					if nil != err {
						return
					}
					all += n
					stop()
				}
			}()
			large := make([]byte, 1<<24)
			_, h := handleOf(t, newClient(t, "http://"+ln.Addr().String(), nil, nil), own)
			_, err = h.Put(gctx, large, nil, nil)
			refused(t, err, "request_aborted")
			if all := <-took; len(large) <= all {
				t.Fatalf("%d bytes arrived", all)
			}
		})

		add("a connection that is never made ends at the connect limit", func(t *testing.T) {
			base, _ := slowListener(t)
			base = strings.Replace(base, "http:", "https:", 1)
			binary := map[string]any{"active": true, "connect": 300, "idle": 20000}
			for _, on := range [][]string{{}, {"timeout"}, {"timeout", "retry"}} {
				feature := map[string]any{"binary": binary}
				if featured("retry") {
					feature["retry"] = map[string]any{"active": false}
				}
				for _, name := range on {
					if featured(name) {
						feature[name] = map[string]any{"active": true}
					}
				}
				client := newClient(t, base, nil, map[string]any{"feature": feature})
				sources := []any{[]byte("FILE")}
				// A retry sends no stream again.
				if has["stream"] && len(on) < 2 {
					streamed, err := client.Binary.Stream(bytes.NewBufferString("FILE"), map[string]any{"size": 4})
					if nil != err {
						t.Fatal(err)
					}
					sources = append(sources, streamed)
				}
				for _, source := range sources {
					_, h := handleOf(t, client, own)
					_, err := h.Put(bg(), source, nil, nil)
					limited(t, err, "connect", 300)
				}
			}
		})

		add("a supplied fetch has the time that an upload from memory may take", func(t *testing.T) {
			late := scripted(func(string, map[string]any, int) (map[string]any, error) {
				time.Sleep(400 * time.Millisecond)
				return jsonAnswer(200, `{"id":"p1"}`), nil
			})
			_, h := handleOf(t, via(t, late, map[string]any{"connect": 100, "idle": 20000}, nil), own)
			if _, err := h.Put(bg(), []byte("FILE"), nil, nil); nil != err {
				t.Fatal(err)
			}
			never := scripted(func(_ string, def map[string]any, _ int) (map[string]any, error) {
				signal := def["signal"].(context.Context)
				<-signal.Done()
				return nil, signal.Err()
			})
			_, h = handleOf(t, via(t, never, map[string]any{"connect": 100, "idle": 200}, nil), own)
			_, err := h.Put(bg(), []byte("FILE"), nil, nil)
			limited(t, err, "idle", 200)
		})
	}

	return out
}

// Runs a block's cases, counted, and prints its line when it ends.
func runBlock(t *testing.T, name string, cases []kase) {
	ran, failed := 0, 0
	defer func() {
		fmt.Printf("binary: %s ran %d case(s), %d failed\n", name, ran, failed)
	}()
	does, known := map[string]string{"hardening": "harden", "arguments": "give an argument",
		"transport": "send over the wire"}[name]
	if !known {
		does = "move a file"
	}
	t.Run("this SDK has a slot to "+does, func(t *testing.T) {
		if 0 == len(cases) {
			t.Fatal("no binary slot was found")
		}
	})
	for _, k := range cases {
		k := k
		if !t.Run(k.name, func(t *testing.T) {
			ran++
			k.run(t, nil)
		}) {
			failed++
		}
	}
}

// A listener that declares a file, sends its first bytes, and then waits for
// its client to go.
func stallListener(t *testing.T, point map[string]any) string {
	rs, _ := point["response"].(map[string]any)
	media, _ := rs["media"].(string)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", media)
		w.Header().Set("Content-Length", strconv.Itoa(size))
		w.WriteHeader(200)
		w.Write(make([]byte, 1000))
		w.(http.Flusher).Flush()
		<-r.Context().Done()
	}))
	t.Cleanup(func() {
		server.CloseClientConnections()
		server.Close()
	})
	return server.URL
}

func TestBinaryHardening(t *testing.T) {
	skipWithoutSlot(t)
	lacking(t, "hardening", noSlotButSessions())
	reads, writes, multiparts := slots()
	stall := ""
	if 0 < len(reads) {
		stall = stallListener(t, reads[0].point)
	}
	runBlock(t, "hardening", hardeningCases(reads, writes, multiparts, stall))
}

func TestBinaryTransport(t *testing.T) {
	skipWithoutSlot(t)
	lacking(t, "transport", noSlotButSessions())
	reads, writes, multiparts := slots()
	runBlock(t, "transport", transportCases(reads, writes, multiparts))
}
