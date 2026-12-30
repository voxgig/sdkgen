package hmactest

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"regexp"
	"sort"
	"strings"
	"sync"
	"testing"

	sdk "GOMODULE"
	"GOMODULE/core"
	feat "GOMODULE/feature"
	"GOMODULE/test/testsupport"
)

// The vendor's published example request, and the same request as a POST.
var vendor = struct {
	id, secret, nonce  string
	now                int
	base, path, header string
}{
	id:     "api_0c169931aa624727a6d7202ab1e9d320",
	secret: "6bf6b48e1794489598bbef89aab69948",
	nonce:  "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67",
	now:    1664932648,
	base:   "https://api.payconex.net",
	path:   "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1",
	header: `Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ` +
		`nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ` +
		`timestamp="1664932648", ` +
		`response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"`,
}

var posted = struct{ body, header string }{
	body: `{"url":"https://example.test/hook","events":["payment.created"]}`,
	header: `Hmac id="api_0c169931aa624727a6d7202ab1e9d320", ` +
		`nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", ` +
		`timestamp="1664932648", ` +
		`response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"`,
}

// The vendor's format as the generator compiles it.
var vendorFormat = map[string]any{
	"header": "authorization",
	"value": []any{`Hmac id="`, "id", `", nonce="`, "nonce", `", timestamp="`, "timestamp",
		`", response="`, "signature", `"`},
	"sign":   []any{"", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n", "bodyhash", ""},
	"digest": "sha256", "decode": "utf8", "output": "hex",
	"body":  map[string]any{"digest": "sha256", "output": "hex"},
	"nonce": map[string]any{"bytes": 32, "output": "hex"},
	"time":  "unix", "path": "path",
}

var rfc4231case2 = struct{ key, data, sha256, sha512 string }{
	key:    "Jefe",
	data:   "what do ya want for nothing?",
	sha256: "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
	sha512: "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99" +
		"4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
}

var scheme = func() map[string]any {
	schemes, _ := sdk.MakeConfig()["schemes"].([]any)
	for _, s := range schemes {
		if sm := core.ToMapAny(s); "hmac" == sm["kind"] {
			return sm
		}
	}
	return nil
}()

func jsonText(v any) string {
	out, _ := json.Marshal(v)
	return string(out)
}

func noScheme(t *testing.T) {
	t.Helper()
	if nil == scheme {
		t.Skip("this SDK's API declares no hmac scheme")
	}
}

func noVendor(t *testing.T) {
	t.Helper()
	noScheme(t)
	if jsonText(scheme["hmac"]) != jsonText(vendorFormat) {
		t.Skip("this SDK's hmac scheme does not sign as the vendor example does")
	}
}

func without(t *testing.T, names ...string) {
	t.Helper()
	features := core.ToMapAny(sdk.MakeConfig()["feature"])
	for _, name := range names {
		if nil == features[name] {
			t.Skip("this SDK was generated without the " + name + " feature")
		}
	}
}

func hashes() bool {
	format := core.ToMapAny(scheme["hmac"])
	for _, key := range []string{"sign", "value"} {
		parts, _ := format[key].([]any)
		for _, part := range parts {
			if "bodyhash" == part {
				return true
			}
		}
	}
	return false
}

func signHeader() string {
	header, _ := core.ToMapAny(scheme["hmac"])["header"].(string)
	return header
}

type request struct {
	url, method string
	headers     map[string]any
	body        any
}

type wire struct {
	mu   sync.Mutex
	sent []request
}

type over struct {
	feature  any
	statuses []int
	seam     map[string]any
	live     bool
	id       *string
	secret   *string
}

func str(s string) *string { return &s }

// Test mode answers from the mock unless the test feature is switched off, as
// these clients' own transport must answer.
func unmocked(feature any) any {
	if nil == core.ToMapAny(sdk.MakeConfig()["feature"])["test"] {
		return feature
	}
	if list, ok := feature.([]any); ok {
		return append(append([]any{}, list...), map[string]any{"name": "test", "active": false})
	}
	out := map[string]any{"test": map[string]any{"active": false}}
	for k, v := range core.ToMapAny(feature) {
		out[k] = v
	}
	return out
}

// A client of the hmac scheme, in test mode unless told otherwise, whose
// transport records what it is sent and answers with the statuses given.
func client(o over) (*sdk.ProjectNameSDK, *wire, error) {
	w := &wire{}
	statuses := o.statuses
	if 0 == len(statuses) {
		statuses = []int{200}
	}
	fetch := func(fullurl string, fetchdef map[string]any) (map[string]any, error) {
		w.mu.Lock()
		defer w.mu.Unlock()
		headers := map[string]any{}
		for k, v := range core.ToMapAny(fetchdef["headers"]) {
			headers[k] = v
		}
		method, _ := fetchdef["method"].(string)
		w.sent = append(w.sent, request{url: fullurl, method: method, headers: headers, body: fetchdef["body"]})
		at := len(w.sent)
		if at > len(statuses) {
			at = len(statuses)
		}
		payload := map[string]any{"id": "i1"}
		return map[string]any{
			"status":     statuses[at-1],
			"statusText": "",
			"headers":    map[string]any{"content-type": "application/json"},
			"json":       (func() any)(func() any { return payload }),
			"body":       `{"id":"i1"}`,
		}, nil
	}
	seam := o.seam
	if nil == seam {
		seam = map[string]any{"now": vendor.now, "nonce": vendor.nonce}
	}
	system := map[string]any{"fetch": fetch}
	for k, v := range seam {
		system[k] = v
	}
	feature := o.feature
	if nil == feature {
		feature = map[string]any{"hmac": map[string]any{"active": true}}
	}
	id, secret := vendor.id, vendor.secret
	if nil != o.id {
		id = *o.id
	}
	if nil != o.secret {
		secret = *o.secret
	}
	name, _ := scheme["name"].(string)
	opts := testsupport.SchemeCredential(scheme, id, secret)
	opts["test"] = map[string]any{"active": !o.live}
	opts["base"] = vendor.base
	opts["path"] = map[string]any{"prefix": "", "suffix": ""}
	opts["auth"] = map[string]any{"scheme": name}
	opts["system"] = system
	opts["feature"] = unmocked(feature)
	client, err := sdk.NewProjectNameSDK(testsupport.AtPath(opts))
	return client, w, err
}

func must(t *testing.T, o over) (*sdk.ProjectNameSDK, *wire) {
	t.Helper()
	client, w, err := client(o)
	if err != nil {
		t.Fatalf("the client could not be built: %v", err)
	}
	return client, w
}

func record(client *sdk.ProjectNameSDK) [2]int {
	for _, f := range client.Features {
		if hf, ok := f.(*feat.HmacFeature); ok {
			return [2]int{hf.Signed, hf.Refused}
		}
	}
	return [2]int{-1, -1}
}

func direct(t *testing.T, client *sdk.ProjectNameSDK, method string, body any) map[string]any {
	t.Helper()
	args := map[string]any{"method": method, "path": vendor.path}
	if nil != body {
		args["body"] = body
	}
	res, err := client.Direct(args)
	if err != nil {
		t.Fatalf("direct: %v", err)
	}
	return res
}

var signedRe = regexp.MustCompile(`nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"`)

// What crypto/hmac signs for a request the transport received, in the vendor's format.
func verify(t *testing.T, req request, secret string) string {
	t.Helper()
	header, _ := req.headers["authorization"].(string)
	m := signedRe.FindStringSubmatch(header)
	if nil == m {
		t.Fatalf("no signature in %q", header)
	}
	body := ""
	if s, ok := req.body.(string); ok {
		body = s
	}
	sum := sha256.Sum256([]byte(body))
	at, _ := url.Parse(req.url)
	signed := req.method + " " + at.EscapedPath() + "\n" + m[1] + "\n" + m[2] + "\n\n" +
		hex.EncodeToString(sum[:])
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(signed))
	if want := hex.EncodeToString(mac.Sum(nil)); want != m[3] {
		t.Errorf("signature %s, want %s", m[3], want)
	}
	return m[1]
}

// The client signing with the format given in place of its API's.
func signingAs(client *sdk.ProjectNameSDK, format map[string]any) *sdk.ProjectNameSDK {
	for _, f := range client.Features {
		if hf, ok := f.(*feat.HmacFeature); ok {
			hf.Format = format
		}
	}
	return client
}

// The vendor's format, with the entries given in place of its own.
func vendorWith(entries map[string]any) map[string]any {
	format := map[string]any{}
	for k, v := range vendorFormat {
		format[k] = v
	}
	for k, v := range entries {
		format[k] = v
	}
	return format
}

// A handler recording each request on the wire before it answers.
func recording(w *wire, handle func(w http.ResponseWriter, r *http.Request)) http.Handler {
	return http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		headers := map[string]any{}
		for name := range r.Header {
			headers[strings.ToLower(name)] = r.Header.Get(name)
		}
		w.mu.Lock()
		w.sent = append(w.sent, request{url: "http://" + r.Host + r.URL.RequestURI(),
			method: r.Method, headers: headers, body: string(body)})
		w.mu.Unlock()
		handle(rw, r)
	})
}

// A local server recording each request, and a live client of it that signs
// in the vendor's format.
func liveServer(t *testing.T, handle func(w http.ResponseWriter, r *http.Request)) (
	*httptest.Server, *wire, *sdk.ProjectNameSDK) {
	t.Helper()
	w := &wire{}
	server := httptest.NewServer(recording(w, handle))
	t.Cleanup(server.Close)
	name, _ := scheme["name"].(string)
	opts := testsupport.SchemeCredential(scheme, vendor.id, vendor.secret)
	opts["test"] = map[string]any{"active": false}
	opts["base"] = server.URL
	opts["path"] = map[string]any{"prefix": "", "suffix": ""}
	opts["auth"] = map[string]any{"scheme": name}
	opts["feature"] = map[string]any{"hmac": map[string]any{"active": true}}
	client, err := sdk.NewProjectNameSDK(testsupport.AtPath(opts))
	if err != nil {
		t.Fatalf("the client could not be built: %v", err)
	}
	return server, w, signingAs(client, vendorFormat)
}

func answer(rw http.ResponseWriter) {
	rw.Header().Set("content-type", "application/json")
	rw.WriteHeader(200)
	_, _ = rw.Write([]byte(`{"id":"i1"}`))
}

type entityOp struct {
	accessor, method string
	match            map[string]any
}

var opNames = []string{"create", "list", "load", "patch", "remove", "update"}

// The first operation, of those named, that completes against a plain 200:
// with no arguments, else with every path parameter its points declare. Where
// none does, an error not the SDK's own, or nothing tried, fails the search.
func usableOp(t *testing.T, only ...string) *entityOp {
	t.Helper()
	if 0 == len(only) {
		only = opNames
	}
	failures := []error{}
	probe, _, _ := client(over{feature: map[string]any{}})
	entities := core.ToMapAny(sdk.MakeConfig()["entity"])
	cv := reflect.ValueOf(probe)
	accessors := []string{}
	for i := 0; i < cv.NumMethod(); i++ {
		name := cv.Type().Method(i).Name
		mt := cv.Method(i).Type()
		if mt.NumIn() == 1 && mt.NumOut() == 1 && mt.In(0) == reflect.TypeOf(map[string]any{}) {
			accessors = append(accessors, name)
		}
	}
	sort.Strings(accessors)
	for _, accessor := range accessors {
		ent := cv.MethodByName(accessor).Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
		gn := ent.MethodByName("GetName")
		if !gn.IsValid() || gn.Type().NumIn() != 0 {
			continue
		}
		entname := gn.Call(nil)[0].String()
		opdefs := core.ToMapAny(core.ToMapAny(entities[entname])["op"])
		for _, op := range only {
			if nil == opdefs[op] {
				continue
			}
			filled := map[string]any{}
			points, _ := core.ToMapAny(opdefs[op])["points"].([]any)
			for _, point := range points {
				params, _ := core.ToMapAny(core.ToMapAny(point)["args"])["params"].([]any)
				for _, p := range params {
					if name, ok := core.ToMapAny(p)["name"].(string); ok {
						filled[name] = "p1"
					}
				}
			}
			method := strings.ToUpper(op[:1]) + op[1:]
			for _, match := range []map[string]any{{}, filled} {
				eo := &entityOp{accessor: accessor, method: method, match: match}
				fresh, _, _ := client(over{feature: map[string]any{}})
				err := eo.call(fresh)
				if nil == err {
					return eo
				}
				failures = append(failures, err)
			}
		}
	}
	for _, err := range failures {
		if _, ok := err.(*sdk.ProjectNameError); !ok {
			t.Fatalf("the search for an operation is broken: %v", err)
		}
	}
	if 0 == len(failures) {
		for _, ent := range entities {
			for _, op := range only {
				if nil != core.ToMapAny(core.ToMapAny(ent)["op"])[op] {
					t.Fatal("the search tried none of the operations this SDK declares")
				}
			}
		}
	}
	return nil
}

func (eo *entityOp) call(client *sdk.ProjectNameSDK) (err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("%v", r)
		}
	}()
	ent := reflect.ValueOf(client).MethodByName(eo.accessor).
		Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
	om := ent.MethodByName(eo.method)
	if !om.IsValid() {
		return fmt.Errorf("no %s", eo.method)
	}
	match := map[string]any{}
	for k, v := range eo.match {
		match[k] = v
	}
	rets := om.Call([]reflect.Value{reflect.ValueOf(match), reflect.ValueOf(map[string]any{})})
	if e, ok := rets[1].Interface().(error); ok && e != nil {
		return e
	}
	return nil
}

func TestHmacVendorGet(t *testing.T) {
	noVendor(t)
	client, w := must(t, over{})
	res := direct(t, client, "GET", nil)
	if true != res["ok"] {
		t.Fatalf("not ok: %v", res["err"])
	}
	if got := w.sent[0].headers["authorization"]; got != vendor.header {
		t.Errorf("header %v, want %v", got, vendor.header)
	}
	if got := record(client); got != [2]int{1, 0} {
		t.Errorf("record %v", got)
	}
}

func TestHmacPostHashesBodyAsSent(t *testing.T) {
	noVendor(t)
	client, w := must(t, over{})
	res := direct(t, client, "POST", posted.body)
	if true != res["ok"] {
		t.Fatalf("not ok: %v", res["err"])
	}
	if w.sent[0].body != posted.body {
		t.Errorf("body %v", w.sent[0].body)
	}
	if got := w.sent[0].headers["authorization"]; got != posted.header {
		t.Errorf("header %v, want %v", got, posted.header)
	}

	for _, body := range []any{42, 2.5, true, false} {
		client, w := must(t, over{})
		if res := direct(t, client, "POST", body); true != res["ok"] {
			t.Fatalf("%v not ok: %v", body, res["err"])
		}
		if want := fmt.Sprint(body); w.sent[0].body != want {
			t.Errorf("body %#v, want the text %s", w.sent[0].body, want)
		}
		verify(t, w.sent[0], vendor.secret)
	}
}

func TestHmacPrimitiveRFC4231Case2(t *testing.T) {
	for digest, want := range map[string]string{"sha256": rfc4231case2.sha256, "sha512": rfc4231case2.sha512} {
		got := hex.EncodeToString(feat.Hmac(digest, []byte(rfc4231case2.key), []byte(rfc4231case2.data)))
		if got != want {
			t.Errorf("%s: %s, want %s", digest, got, want)
		}
	}
}

func TestHmacRedirectSameOriginSignedAfresh(t *testing.T) {
	noScheme(t)
	_, w, client := liveServer(t, func(rw http.ResponseWriter, r *http.Request) {
		if "/first" == r.URL.Path {
			rw.Header().Set("location", "/second")
			rw.WriteHeader(307)
			return
		}
		answer(rw)
	})
	res, err := client.Direct(map[string]any{"method": "GET", "path": "/first"})
	if err != nil || true != res["ok"] {
		t.Fatalf("not ok: %v %v", err, res["err"])
	}
	paths := []string{}
	for _, req := range w.sent {
		at, _ := url.Parse(req.url)
		paths = append(paths, at.Path)
	}
	if !reflect.DeepEqual(paths, []string{"/first", "/second"}) {
		t.Fatalf("paths %v", paths)
	}
	if verify(t, w.sent[0], vendor.secret) == verify(t, w.sent[1], vendor.secret) {
		t.Error("one nonce per request")
	}
	if got := record(client); got != [2]int{2, 0} {
		t.Errorf("record %v", got)
	}
}

// Sent plainly, net/http follows the chain; sent as a file transfer, the
// SDK's own loop does.
func TestHmacRedirectChainLeftFirstOriginNeverSignedAgain(t *testing.T) {
	noScheme(t)
	for _, ctrl := range []map[string]any{{}, {"transfer": map[string]any{"direction": "read"}}} {
		var away *httptest.Server
		home, w, client := liveServer(t, func(rw http.ResponseWriter, r *http.Request) {
			if "/first" == r.URL.Path {
				rw.Header().Set("location", away.URL+"/second")
				rw.WriteHeader(307)
				return
			}
			answer(rw)
		})
		away = httptest.NewServer(recording(w, func(rw http.ResponseWriter, r *http.Request) {
			next := map[string]string{"/second": "/third", "/third": home.URL + "/fourth"}
			rw.Header().Set("location", next[r.URL.Path])
			rw.WriteHeader(307)
		}))
		t.Cleanup(away.Close)
		res, err := client.Direct(map[string]any{"method": "GET", "path": "/first", "ctrl": ctrl})
		if err != nil || true != res["ok"] {
			t.Fatalf("%v: not ok: %v %v", ctrl, err, res["err"])
		}
		urls := []string{}
		for _, req := range w.sent {
			urls = append(urls, req.url)
		}
		want := []string{home.URL + "/first", away.URL + "/second", away.URL + "/third", home.URL + "/fourth"}
		if !reflect.DeepEqual(urls, want) {
			t.Fatalf("%v: urls %v, want %v", ctrl, urls, want)
		}
		verify(t, w.sent[0], vendor.secret)
		for _, req := range w.sent[1:] {
			if signed, ok := req.headers["authorization"]; ok {
				t.Errorf("%v: %s was sent %v", ctrl, req.url, signed)
			}
		}
		if got := record(client); got != [2]int{1, 0} {
			t.Errorf("%v: record %v", ctrl, got)
		}
	}
}

// net/http adds no Content-Type of its own, so an untyped body is signed and
// sent untyped.
func TestHmacUntypedBodySignedWithTypeSent(t *testing.T) {
	noScheme(t)
	_, w, client := liveServer(t, func(rw http.ResponseWriter, r *http.Request) { answer(rw) })
	signingAs(client, vendorWith(map[string]any{
		"sign": []any{"", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", ""},
	}))
	// The request reaches the signer untyped, whatever this SDK's default headers say.
	utility := client.GetRootCtx().Utility
	signing := utility.Fetcher
	utility.Fetcher = func(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
		def := map[string]any{}
		for k, v := range fetchdef {
			def[k] = v
		}
		headers := map[string]any{}
		for k, v := range core.ToMapAny(fetchdef["headers"]) {
			if !strings.EqualFold("content-type", k) {
				headers[k] = v
			}
		}
		def["headers"] = headers
		return signing(ctx, fullurl, def)
	}
	res, err := client.Direct(map[string]any{"method": "POST", "path": vendor.path, "body": posted.body})
	if err != nil || true != res["ok"] {
		t.Fatalf("not ok: %v %v", err, res["err"])
	}
	sent := w.sent[0]
	if sent.body != posted.body {
		t.Errorf("body %v", sent.body)
	}
	ctype, _ := sent.headers["content-type"].(string)
	if "" != ctype {
		t.Errorf("sent as %q, which net/http does not add", ctype)
	}
	header, _ := sent.headers["authorization"].(string)
	m := signedRe.FindStringSubmatch(header)
	if nil == m {
		t.Fatalf("no signature in %q", header)
	}
	mac := hmac.New(sha256.New, []byte(vendor.secret))
	mac.Write([]byte("POST " + vendor.path + "\n" + ctype + "\n" + m[1] + "\n" + m[2]))
	if want := hex.EncodeToString(mac.Sum(nil)); want != m[3] {
		t.Errorf("signed a type other than %q", ctype)
	}
}

func TestHmacHexKeySignsAsItsBytes(t *testing.T) {
	noScheme(t)
	headers := []any{}
	for _, pair := range [][2]string{{rfc4231case2.key, "utf8"}, {"4a656665", "hex"}} {
		client, w := must(t, over{secret: str(pair[0])})
		signingAs(client, vendorWith(map[string]any{"decode": pair[1]}))
		if res := direct(t, client, "GET", nil); true != res["ok"] {
			t.Fatalf("%s: not ok: %v", pair[1], res["err"])
		}
		if got := record(client); got != [2]int{1, 0} {
			t.Errorf("%s: record %v", pair[1], got)
		}
		verify(t, w.sent[0], rfc4231case2.key)
		headers = append(headers, w.sent[0].headers["authorization"])
	}
	if headers[0] != headers[1] {
		t.Errorf("%v != %v", headers[0], headers[1])
	}
}

func TestHmacRetrySignedAfresh(t *testing.T) {
	noScheme(t)
	without(t, "retry")
	retry := map[string]any{"name": "retry", "active": true, "delay": map[string]any{"min": 1}, "jitter": false}
	signer := map[string]any{"name": "hmac", "active": true}
	for _, order := range [][]any{{signer, retry}, {retry, signer}} {
		client, w := must(t, over{feature: order, statuses: []int{503, 200},
			seam: map[string]any{"now": vendor.now}})
		res := direct(t, client, "GET", nil)
		if true != res["ok"] {
			t.Fatalf("not ok: %v", res["err"])
		}
		if 2 != len(w.sent) {
			t.Fatalf("%d attempts, want 2", len(w.sent))
		}
		header := signHeader()
		if w.sent[0].headers[header] == w.sent[1].headers[header] {
			t.Error("one signature per attempt")
		}
		if jsonText(scheme["hmac"]) == jsonText(vendorFormat) && verify(t, w.sent[0], vendor.secret) == verify(t, w.sent[1], vendor.secret) {
			t.Error("one nonce per attempt")
		}
		if got := record(client); got != [2]int{2, 0} {
			t.Errorf("record %v", got)
		}
	}
}

func TestHmacRetriedWriteKeepsIdempotencyKey(t *testing.T) {
	noScheme(t)
	without(t, "retry", "idempotency")
	write := usableOp(t, "create", "update", "remove")
	if nil == write {
		t.Skip("no write of this SDK completes against a plain 200")
	}
	client, w := must(t, over{statuses: []int{503, 200}, seam: map[string]any{"now": vendor.now},
		feature: []any{
			map[string]any{"name": "idempotency", "active": true},
			map[string]any{"name": "retry", "active": true, "delay": map[string]any{"min": 1}, "jitter": false},
			map[string]any{"name": "hmac", "active": true},
		}})
	_ = write.call(client)
	if 2 != len(w.sent) {
		t.Fatalf("%d attempts, want 2", len(w.sent))
	}
	key := func(r request) any { return r.headers["Idempotency-Key"] }
	if k, ok := key(w.sent[0]).(string); !ok || k != key(w.sent[1]) {
		t.Errorf("one key for both: %v, %v", key(w.sent[0]), key(w.sent[1]))
	}
	header := signHeader()
	if w.sent[0].headers[header] == w.sent[1].headers[header] {
		t.Error("one signature per attempt")
	}
}

func TestHmacCacheHitUnsigned(t *testing.T) {
	noScheme(t)
	without(t, "cache")
	client, w := must(t, over{feature: []any{
		map[string]any{"name": "cache", "active": true, "ttl": 10000},
		map[string]any{"name": "hmac", "active": true},
	}})
	direct(t, client, "GET", nil)
	direct(t, client, "GET", nil)
	if 1 != len(w.sent) {
		t.Errorf("%d requests sent, want 1", len(w.sent))
	}
	if got := record(client); got != [2]int{1, 0} {
		t.Errorf("record %v", got)
	}
}

func TestHmacStreamRefused(t *testing.T) {
	noScheme(t)
	if !hashes() {
		t.Skip("this SDK's hmac scheme does not hash the body")
	}
	client, w := must(t, over{})
	res := direct(t, client, "POST", bytes.NewReader([]byte{1, 2, 3}))
	if false != res["ok"] {
		t.Fatal("a stream body was sent")
	}
	sdkerr, _ := res["err"].(*sdk.ProjectNameError)
	if nil == sdkerr || "hmac_body" != sdkerr.Code || !strings.Contains(sdkerr.Error(), "a stream body") {
		t.Errorf("error %v", res["err"])
	}
	if 0 != len(w.sent) {
		t.Errorf("%d requests sent", len(w.sent))
	}
	if got := record(client); got != [2]int{0, 1} {
		t.Errorf("record %v", got)
	}
}

func TestHmacSeamReadInTestModeOnly(t *testing.T) {
	noScheme(t)
	header := signHeader()
	first, fw := must(t, over{})
	second, sw := must(t, over{})
	direct(t, first, "GET", nil)
	direct(t, second, "GET", nil)
	if fw.sent[0].headers[header] != sw.sent[0].headers[header] {
		t.Error("the seam did not pin the signature")
	}

	live, lw := must(t, over{live: true})
	direct(t, live, "GET", nil)
	got, _ := lw.sent[0].headers[header].(string)
	if got == fw.sent[0].headers[header] || strings.Contains(got, vendor.nonce) {
		t.Errorf("a live client read the seam: %s", got)
	}
}

func TestHmacTestClientWithoutCredentialsUnsigned(t *testing.T) {
	noScheme(t)
	client, w := must(t, over{id: str(""), secret: str("")})
	if res := direct(t, client, "GET", nil); true != res["ok"] {
		t.Fatalf("not ok: %v", res["err"])
	}
	if got, has := w.sent[0].headers[signHeader()]; has {
		t.Errorf("signed: %v", got)
	}
	if got := record(client); got != [2]int{0, 0} {
		t.Errorf("record %v", got)
	}
}

// Whether the project requires the credential of the set the scheme is sent alone in.
var required = func() bool {
	for _, set := range testsupport.Sets() {
		if inset := core.SetSchemes(set); nil != scheme && 1 == len(inset) && scheme["name"] == inset[0]["name"] {
			list, _ := set["credential"].([]any)
			return 0 < len(list)
		}
	}
	return false
}()

// Switched off by name: an empty map keeps a model default that turns it on.
// Where the project requires the credential the client is refused; else it
// sends the request unsigned, and the refusal names the feature.
func TestHmacLiveClientRefusedWithoutFeatureOnlyWhereItsCredentialIsRequired(t *testing.T) {
	noScheme(t)
	off := map[string]any{"hmac": map[string]any{"active": false}}
	if required {
		_, _, err := client(over{live: true, feature: off})
		if err == nil || !regexp.MustCompile(`hmac_inactive|signs every request`).MatchString(err.Error()) {
			t.Errorf("not refused: %v", err)
		}
		return
	}
	client, w := must(t, over{live: true, feature: off, statuses: []int{401}})
	utility := client.GetUtility()
	point := map[string]any{"parts": []any{}, "args": map[string]any{"params": []any{}},
		"params": []any{}, "alias": map[string]any{}, "transform": map[string]any{}}
	ctx := utility.MakeContext(map[string]any{"opname": "list", "point": point}, client.GetRootCtx())
	if _, err := utility.MakeSpec(ctx); nil != err {
		t.Fatal(err)
	}
	if _, err := utility.MakeRequest(ctx); nil != err {
		t.Fatal(err)
	}
	if _, err := utility.MakeResponse(ctx); nil != err {
		t.Fatal(err)
	}
	if 1 != len(w.sent) {
		t.Fatalf("expected one request, got %d", len(w.sent))
	}
	if got, has := w.sent[0].headers[signHeader()]; has {
		t.Errorf("signed: %v", got)
	}
	if 401 != ctx.Result.Status {
		t.Fatalf("expected status 401, got %d", ctx.Result.Status)
	}
	if msg := fmt.Sprint(ctx.Result.Err); !strings.HasSuffix(msg, ": the hmac feature is not active") {
		t.Errorf("the refusal should name the feature: %s", msg)
	}
	if !t.Failed() {
		fmt.Println("hmac: a client without the feature constructed and its 401 named the feature")
	}
}

func TestHmacNothingReachesDiagnostics(t *testing.T) {
	noScheme(t)
	canary := map[string]string{"id": "CANARY-ID-r4t7y1u3i9", "secret": "CANARY-SECRET-o2p5a8s1d4"}
	forms := []string{}
	for _, v := range canary {
		forms = append(forms, v, base64.StdEncoding.EncodeToString([]byte(v)), url.QueryEscape(v))
	}
	var mu sync.Mutex
	records := []any{}
	sink := func(rec map[string]any) {
		mu.Lock()
		records = append(records, rec)
		mu.Unlock()
	}
	var logged bytes.Buffer
	features := core.ToMapAny(sdk.MakeConfig()["feature"])
	feature := map[string]any{"hmac": map[string]any{"active": true}}
	if nil != features["log"] {
		feature["log"] = map[string]any{"active": true,
			"logger": slog.New(slog.NewTextHandler(&logged, &slog.HandlerOptions{Level: slog.LevelDebug}))}
	}
	if nil != features["debug"] {
		feature["debug"] = map[string]any{"active": true, "trace": true, "sink": sink}
	}
	if nil != features["audit"] {
		feature["audit"] = map[string]any{"active": true, "sink": sink}
	}
	if nil != features["telemetry"] {
		feature["telemetry"] = map[string]any{"active": true, "exporter": sink}
	}

	// Each call is answered once with success and once with a failure.
	op := usableOp(t)
	client, w := must(t, over{id: str(canary["id"]), secret: str(canary["secret"]),
		feature: feature, statuses: []int{200, 401, 200, 401}})
	results := []any{}
	if nil != op {
		for i := 0; i < 2; i++ {
			results = append(results, op.call(client))
		}
	}
	fmt.Printf("hmac: swept %d operation call(s), 2 direct call(s)\n", len(results))
	for _, body := range []any{nil, posted.body} {
		method := "GET"
		if nil != body {
			method = "POST"
		}
		res := direct(t, client, method, body)
		results = append(results, res, res["err"])
	}

	header := signHeader()
	if 0 == len(w.sent) {
		t.Fatal("nothing was sent")
	}
	for _, req := range w.sent {
		if _, ok := req.headers[header].(string); !ok {
			t.Fatal("a request went unsigned")
		}
	}
	if nil != op && 1 < len(feature) && 0 == len(records) && 0 == logged.Len() {
		t.Error("the diagnostics recorded none of the calls they are swept for")
	}
	text := func(v any) string { return fmt.Sprintf("%v %+v %s", v, v, jsonText(v)) }
	swept := text(records) + text(results) + text(client) + logged.String()
	for _, err := range results {
		if e, ok := err.(error); ok {
			swept += e.Error()
		}
	}
	values := append([]string{}, forms...)
	for _, req := range w.sent {
		values = append(values, req.headers[header].(string))
	}
	for _, value := range values {
		if strings.Contains(swept, value) {
			t.Errorf("emitted: %s", value)
		}
	}
}
