package binarytest

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/test/testsupport"
)

// What a shared case writes as data, and how what is sent differs from it.

type sentRequest struct {
	url     string
	method  string
	headers map[string]any
	body    []byte
}

var transportAdds = []string{"accept", "accept-encoding", "connection", "content-length", "host", "user-agent"}

var corpusOrigin = map[string]any{
	"api": "https://api.example.test", "far": "https://files.example.test", "other": "https://other.example.test",
}

var corpusBlock = func() []byte {
	out := make([]byte, 65536)
	for i := range out {
		out[i] = byte(i*7 + i>>8)
	}
	return out
}()

const plainTime = "2006-01-02T15:04:05"

var timeAs = map[string]func(at time.Time) any{
	"iso":     func(at time.Time) any { return at.Format(plainTime + ".000Z") },
	"seconds": func(at time.Time) any { return at.Unix() },
	"millis":  func(at time.Time) any { return at.UnixMilli() },
	"local":   func(at time.Time) any { return at.Format(plainTime) },
	"offset":  func(at time.Time) any { return at.Add(2*time.Hour).Format(plainTime) + "+02:00" },
	"http":    func(at time.Time) any { return at.Format(http.TimeFormat) },
}

var corpusWord = regexp.MustCompile(`#([A-Z]+)(\d?)`)

// A case with each word replaced, as `#SIG1` by the signature of the first link, and
// `{ in: 60 }` by a time so many seconds from `now`.
func filledIn(node any, now time.Time, wordOf func(word string, n int) (string, bool)) any {
	switch node := node.(type) {
	case string:
		return corpusWord.ReplaceAllStringFunc(node, func(text string) string {
			found := corpusWord.FindStringSubmatch(text)
			n, _ := strconv.Atoi(found[2])
			if "SIG" == found[1] {
				return signature(n)
			}
			if word, known := wordOf(found[1], n); known {
				return word
			}
			return text
		})
	case []any:
		out := make([]any, len(node))
		for i, one := range node {
			out[i] = filledIn(one, now, wordOf)
		}
		return out
	case map[string]any:
		if in, timed := node["in"].(float64); timed {
			as, _ := node["as"].(string)
			if "" == as {
				as = "iso"
			}
			return timeAs[as](now.Add(time.Duration(in) * time.Second))
		}
		out := map[string]any{}
		for name, one := range node {
			out[filledIn(name, now, wordOf).(string)] = filledIn(one, now, wordOf)
		}
		return out
	}
	return node
}

// Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
// `from` where and how many, else to the file's end.
func bytesOf(kase map[string]any, body any) []byte {
	if text, ok := body.(string); ok || nil == body {
		return []byte(text)
	}
	said := body.(map[string]any)
	if made, ok := said["json"]; ok {
		return []byte(strings.Repeat(" ", countOf(said["pad"])) + jsonText(made))
	}
	from, end := countOf(said["from"]), countOf(vsGet(kase, "file", "size"))
	if nil != said["size"] {
		end = from + countOf(said["size"])
	}
	return bytes.Repeat(corpusBlock, end/len(corpusBlock)+1)[from:end]
}

func countOf(said any) int {
	return max(0, core.ToInt(said))
}

func jsonText(value any) string {
	var out bytes.Buffer
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(value); nil != err {
		return fmt.Sprintf("%+v", value)
	}
	return strings.TrimSuffix(out.String(), "\n")
}

// What a map, a list or the record of a feature has by this name.
func memberOf(node any, name string) any {
	at := reflect.Indirect(reflect.ValueOf(node))
	switch at.Kind() {
	case reflect.Map:
		at = at.MapIndex(reflect.ValueOf(name))
	case reflect.Struct:
		at = at.FieldByName(strings.ToUpper(name[:1]) + name[1:])
	case reflect.Slice:
		n, err := strconv.Atoi(name)
		if nil != err || at.Len() <= n {
			return nil
		}
		at = at.Index(n)
	}
	if !at.IsValid() || !at.CanInterface() {
		return nil
	}
	return at.Interface()
}

// How a value differs from what `said` has by this name, if anything: a map names only
// what the case is about, null is nothing, and `#ANY` is anything else.
func differs(got any, said any, name string, at string) []string {
	want, stated := core.ToMapAny(said)[name]
	if !stated {
		return nil
	}
	held, of := want.(map[string]any)
	if list, ok := want.([]any); ok {
		held, of = map[string]any{}, true
		for i, one := range list {
			held[strconv.Itoa(i)] = one
		}
	}
	if of {
		out := []string{}
		for _, each := range vs.KeysOf(held) {
			out = append(out, differs(memberOf(got, each), held, each, at+"."+each)...)
		}
		return out
	}
	is, not := jsonText(got), jsonText(want)
	if ("#ANY" == want && "null" != is) || is == not {
		return nil
	}
	return []string{at + " is " + is + ", not " + not}
}

func texts(list any) []string {
	out := []string{}
	given, _ := list.([]any)
	for _, one := range given {
		out = append(out, fmt.Sprint(one))
	}
	return out
}

// The words that a text does not have in their order, and those it is to lack.
// The name of a method has a capital in Go, and none in a case.
func misses(text string, has, lacks []string, at string) []string {
	out, from := []string{}, 0
	for _, word := range has {
		within := text[from:]
		if strings.HasSuffix(word, "()") {
			within = strings.ToLower(within)
		}
		found := strings.Index(within, word)
		if found < 0 {
			out = append(out, at+" lacks "+word)
			continue
		}
		from += found + len(word)
	}
	for _, word := range lacks {
		if strings.Contains(text, word) {
			out = append(out, at+" has "+word)
		}
	}
	return out
}

var resForm = regexp.MustCompile("^`(body.*)`$")

// The answer of an endpoint that has this for its record, where the model takes it from.
func recorded(point map[string]any, record any, headers map[string]any) map[string]any {
	under := "body"
	if found := resForm.FindStringSubmatch(fmt.Sprint(vsGet(point, "transform", "res"))); nil != found {
		under = found[1]
	}
	made := map[string]any{}
	testsupport.Place(made, under, record, true)
	return map[string]any{
		"headers": merged(map[string]any{"content-type": "application/json"}, headers),
		"body":    map[string]any{"json": made["body"]},
	}
}

// Holds what a request carries against the case. A bare one has nothing of the client's,
// and no header that neither the case names nor a transport adds.
func (w *corpusWorld) checkCarried(want map[string]any, got sentRequest, bare bool) {
	length := strconv.Itoa(len(got.body))
	all := got.url + "\n" + jsonText(got.headers) + "\n" + string(got.body)
	w.note("wire", differs(got.headers, want, "headers", "its header")...)
	if said, ok := got.headers["content-length"]; ok && length != said {
		w.note("wire", fmt.Sprint("its length is ", said, ", not ", length))
	}
	w.note("wire", misses(all, texts(want["has"]), texts(want["lacks"]), "it")...)
	secrets := append([]string{canary}, ownSecrets...)
	if bare {
		named := append(vs.KeysOf(want["headers"]), transportAdds...)
		for _, name := range vs.KeysOf(got.headers) {
			if !slices.Contains(named, name) {
				w.note("bare", "it has a header that no one stated: "+name)
			}
		}
		w.note("bare", misses(all, nil, secrets, "it")...)
		return
	}
	own := fmt.Sprint(slices.DeleteFunc(secrets, func(one string) bool { return !strings.Contains(all, one) }))
	if nil == w.own {
		w.own = &own
	}
	w.note("wire", differs(got.headers, map[string]any{"x": map[string]any{"x-canary": canary}}, "x", "its header")...)
	w.note("wire", differs(own, map[string]any{"x": *w.own}, "x", "what it has of the client")...)
}

func sentBody(body any) ([]byte, error) {
	switch body := body.(type) {
	case nil:
		return nil, nil
	case string:
		return []byte(body), nil
	case []byte:
		return body, nil
	case io.Reader:
		return io.ReadAll(body)
	}
	return []byte(jsonText(body)), nil
}

// The transport of a case: holds each request against the next one expected, and answers it.
func (w *corpusWorld) answer(url string, def map[string]any) (answered map[string]any, err error) {
	defer w.sure(&err)
	w.mu.Lock()
	w.request++
	var next map[string]any
	if 0 < len(w.wire) {
		next, w.wire = core.ToMapAny(w.wire[0]), w.wire[1:]
	}
	w.mu.Unlock()
	body, err := sentBody(def["body"])
	if nil != err {
		return nil, err
	}
	got := sentRequest{url: url, method: "GET", headers: map[string]any{}, body: body}
	if method, _ := def["method"].(string); "" != method {
		got.method = strings.ToUpper(method)
	}
	for name, value := range core.ToMapAny(def["headers"]) {
		got.headers[strings.ToLower(name)] = fmt.Sprint(value)
	}
	if "bare" == w.kase["control"] {
		got.headers["x-added"] = canary
	}
	if nil == next {
		w.note("wire", "it is one more than the case has: "+got.method+" "+got.url)
		return nil, errors.New("the case answers no such request")
	}
	req, res := core.ToMapAny(next["req"]), core.ToMapAny(next["res"])
	bare := w.kind.check(w, req, got)
	w.checkCarried(req, got, bare)
	// A late answer comes to no call that has been given up on.
	if nil != res["delay"] {
		signal, ok := def["signal"].(context.Context)
		if !ok {
			signal = context.Background()
		}
		select {
		case <-time.After(time.Duration(countOf(res["delay"])) * time.Millisecond):
		case <-signal.Done():
			return nil, context.Cause(signal)
		}
	}
	if true == res["lost"] {
		return nil, errors.New("the connection was lost")
	}
	said := w.kind.reply(w, req, res, got)
	made, status := bytesOf(w.kase, said["body"]), countOf(said["status"])
	if 0 == status {
		status = http.StatusOK
	}
	headers := map[string]any{}
	for name, value := range core.ToMapAny(said["headers"]) {
		headers[strings.ToLower(name)] = fmt.Sprint(value)
	}
	answered = map[string]any{"status": status, "statusText": http.StatusText(status), "headers": headers}
	if 0 < len(made) {
		var parsed any
		answered["unreadable"] = nil != json.Unmarshal(made, &parsed)
		answered["json"] = func() any { return parsed }
		// The transport reads what the API answers as text, and hands on any other body unread.
		if answered["body"] = string(made); bare {
			answered["body"] = io.NopCloser(bytes.NewReader(made))
		}
	}
	return answered, nil
}
