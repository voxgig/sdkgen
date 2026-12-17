package sdktest

import (
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync"
	"testing"

	sdk "GOMODULE"
	"GOMODULE/core"
	util "GOMODULE/utility"
)

// The API's origins are the client's base, the servers a point declares, for
// that point, and the origins a link declares, for that link. A request to any
// other origin is built bare and sent bare. The second listener records every
// request it is sent; 127.0.0.1 and localhost differ as hosts, so as origins.

const (
	ooKEY     = "APIKEY-canary-k4f8w2"
	ooBEARER  = "BEARER-canary-b7d2x5"
	ooREFRESH = "REFRESH-canary-r3n6y8"
	ooBOUGHT  = "BOUGHT-canary-t9q1z4"
	ooOPT     = "OPTION-canary-o5h3j7"
	ooCOOKIE  = "COOKIE-canary-c2m8l6"
	ooHSECRET = "HMAC-secret-s6v4p9"
	ooSTATED  = "STATED-canary-l1k5m3"
)

var ooCredentialNames = []string{"authorization", "cookie", "x-api-key", "x-hmac"}

var ooHmacScheme = map[string]any{
	"name": "hmac", "kind": "hmac", "credential": []any{"apikey", "secret"},
	"hmac": map[string]any{
		"header": "x-hmac",
		"value": []any{"Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"", "timestamp",
			"\", response=\"", "signature", "\""},
		"sign": []any{"", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n",
			"bodyhash", ""},
		"digest": "sha256", "decode": "utf8", "output": "hex",
		"body":  map[string]any{"digest": "sha256", "output": "hex"},
		"nonce": map[string]any{"bytes": 32, "output": "hex"},
		"time":  "unix", "path": "path",
	},
}

type ooArrival struct {
	where, origin, method, url, body string
	headers                          map[string]string
}

type ooWorld struct {
	mu         sync.Mutex
	arrivals   []ooArrival
	signatures []string
	tokens     int
	api        string
	declared   string
	otherhost  string
}

func ooListen(t *testing.T) *ooWorld {
	t.Helper()
	w := &ooWorld{}
	api := httptest.NewServer(w.listener("api"))
	other := httptest.NewServer(w.listener("other"))
	t.Cleanup(func() {
		api.Close()
		other.Close()
	})
	w.api = api.URL
	w.declared = other.URL
	w.otherhost = strings.Replace(other.URL, "127.0.0.1", "localhost", 1)
	return w
}

func (w *ooWorld) listener(where string) http.Handler {
	return http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		headers := map[string]string{}
		for name, values := range r.Header {
			headers[strings.ToLower(name)] = strings.Join(values, ", ")
		}
		w.mu.Lock()
		w.arrivals = append(w.arrivals, ooArrival{where: where, origin: "http://" + r.Host,
			method: r.Method, url: r.URL.RequestURI(), headers: headers, body: string(body)})
		if signature := headers["x-hmac"]; "api" == where && "" != signature {
			w.signatures = append(w.signatures, signature)
		}
		status, out, text := w.route(where, r.URL.Path, r.URL.RequestURI(), headers)
		w.mu.Unlock()
		for name, value := range out {
			rw.Header().Set(name, value)
		}
		rw.WriteHeader(status)
		_, _ = io.WriteString(rw, text)
	})
}

func (w *ooWorld) route(where, path, full string, headers map[string]string) (int, map[string]string, string) {
	json := map[string]string{"content-type": "application/json"}
	if "api" == where {
		switch path {
		case "/token":
			w.tokens++
			return 200, json, `{"access_token":"` + ooBOUGHT + `"}`
		case "/guarded":
			if ooHolds(full, headers, ooBOUGHT) {
				return 200, json, `{"ok":true}`
			}
			return 403, json, `{}`
		case "/up":
			return 307, map[string]string{"location": w.declared + "/landed"}, ""
		case "/up-other":
			return 307, map[string]string{"location": w.otherhost + "/landed"}, ""
		}
		return 200, json, `{"ok":true}`
	}
	switch path {
	case "/denied":
		return 403, json, `{}`
	case "/unauthorized":
		return 401, json, `{}`
	case "/hop":
		return 302, map[string]string{"location": w.otherhost + "/landed"}, ""
	case "/hop-same":
		return 302, map[string]string{"location": "/landed"}, ""
	}
	return 200, map[string]string{"content-type": "application/json", "x-cost": "5"},
		`{"id":"landed","title":"Landed"}`
}

// Wherever the config places the credential: a header, the query or the cookie.
func ooHolds(full string, headers map[string]string, value string) bool {
	held := strings.Contains(full, value)
	for _, one := range headers {
		held = held || strings.Contains(one, value)
	}
	return held
}

func (w *ooWorld) reset() {
	w.mu.Lock()
	w.arrivals = nil
	w.tokens = 0
	w.mu.Unlock()
}

func (w *ooWorld) at(where string) []ooArrival {
	w.mu.Lock()
	defer w.mu.Unlock()
	out := []ooArrival{}
	for _, arrival := range w.arrivals {
		if where == arrival.where {
			out = append(out, arrival)
		}
	}
	return out
}

func (w *ooWorld) bought() int {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.tokens
}

// Every canary a request to another origin must not carry, wherever it hides.
func (w *ooWorld) leaked(arrival ooArrival) []string {
	w.mu.Lock()
	canaries := append([]string{ooKEY, ooBEARER, ooREFRESH, ooBOUGHT, ooOPT, ooCOOKIE, ooHSECRET},
		w.signatures...)
	w.mu.Unlock()
	text := arrival.url + " " + fmt.Sprint(arrival.headers) + " " + arrival.body
	found := []string{}
	for _, canary := range canaries {
		if strings.Contains(text, canary) {
			found = append(found, canary)
		}
	}
	for _, name := range ooCredentialNames {
		if _, has := arrival.headers[name]; has {
			found = append(found, name)
		}
	}
	return found
}

type ooFeature struct {
	name    string
	options map[string]any
}

type ooStack struct {
	client  *sdk.ProjectNameSDK
	utility *sdk.Utility
	rootctx *sdk.Context
}

// A client as its constructor leaves it, signing with an hmac scheme of the
// test's own, its features' wrappers made again over the base transport, or
// over base where one is given.
func ooMake(t *testing.T, w *ooWorld, features []ooFeature, base sdk.FetcherFunc,
	wrap func(sdk.FetcherFunc) sdk.FetcherFunc, over map[string]any) *ooStack {
	t.Helper()
	fmap := map[string]any{}
	for _, feature := range features {
		fhSkipWithout(t, feature.name)
		fopts := map[string]any{"active": true}
		for k, v := range feature.options {
			fopts[k] = v
		}
		fmap[feature.name] = fopts
	}
	options := map[string]any{
		"base":    w.api,
		"apikey":  ooKEY,
		"secret":  ooHSECRET,
		"headers": map[string]any{"x-opt": ooOPT, "cookie": "sid=" + ooCOOKIE},
		"auth":    map[string]any{"prefix": "Bearer"},
		"feature": fmap,
	}
	for k, v := range over {
		options[k] = v
	}
	client, err := sdk.NewProjectNameSDK(atPath(options))
	if nil != err {
		t.Fatal(err)
	}
	utility := client.GetUtility()
	utility.Fetcher = util.Fetcher
	if nil != base {
		utility.Fetcher = base
	}
	table := append([]any{}, client.GetRootCtx().Optable...)
	table[core.DERIVED.Scheme.Slot] = ooHmacScheme
	rootctx := utility.MakeContext(map[string]any{"client": client, "utility": utility,
		"optable": table}, client.GetRootCtx())
	for _, feature := range features {
		for _, made := range client.Features {
			if feature.name == made.GetName() {
				made.Init(rootctx, fmap[feature.name].(map[string]any))
			}
		}
	}
	if nil != wrap {
		utility.Fetcher = wrap(utility.Fetcher)
	}
	return &ooStack{client: client, utility: utility, rootctx: rootctx}
}

func (s *ooStack) ctx(point map[string]any) *sdk.Context {
	return s.utility.MakeContext(map[string]any{"point": point}, s.rootctx)
}

// What the pipeline gives an API request before the transport.
func ooAPIHeaders() map[string]any {
	return map[string]any{
		"authorization": "Bearer " + ooBEARER,
		"x-api-key":     ooKEY,
		"x-opt":         ooOPT,
		"cookie":        "sid=" + ooCOOKIE,
	}
}

func ooStatedHeaders() map[string]any {
	return map[string]any{"content-type": "application/octet-stream", "range": "bytes=0-9"}
}

func ooStatus(res any) int {
	return core.ToInt(core.ToMapAny(res)["status"])
}

// The definition with its headers copied and changed by edit.
func ooEdited(def map[string]any, edit func(headers map[string]any)) map[string]any {
	headers := map[string]any{}
	for k, v := range core.ToMapAny(def["headers"]) {
		headers[k] = v
	}
	edit(headers)
	out := map[string]any{}
	for k, v := range def {
		out[k] = v
	}
	out["headers"] = headers
	return out
}

func ooSkipWithoutAuth(t *testing.T) {
	t.Helper()
	if options, _ := sdk.MakeConfig()["options"].(map[string]any); nil == atHome(options)["auth"] {
		t.Skip("this SDK's config declares no auth, so its secrets feature buys no token")
	}
}

func TestOriginApiBase(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, nil, nil, nil, map[string]any{"base": "https://api.example.test/v1"})
	ctx := s.ctx(nil)
	for _, url := range []string{"https://api.example.test/v2/x", "https://API.example.test",
		"https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d"} {
		if !util.ApiOrigin(ctx, url, nil) {
			t.Errorf("not the API's origin: %s", url)
		}
	}
	for _, url := range []string{"http://api.example.test/v1/x", "https://api.example.test:8443/v1/x",
		"https://upload.example.test/v1/x", "https://example.test/v1", "https://api.example.test.evil.test/v1",
		"https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x", "",
		"not a url", "file:///etc/passwd", "http://[::1"} {
		if util.ApiOrigin(ctx, url, nil) {
			t.Errorf("the API's origin: %s", url)
		}
	}
}

func TestOriginApiServer(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, nil, nil, nil, map[string]any{"base": "https://api.example.test"})
	point := map[string]any{"servers": []any{
		map[string]any{"url": "https://upload.example.test/api/2.0"},
		map[string]any{"url": "https://{region}.example.test"},
	}}
	if !util.ApiOrigin(s.ctx(point), "https://upload.example.test/x", nil) {
		t.Error("a server the point declares is not the API's")
	}
	for _, other := range []map[string]any{{}, nil} {
		if util.ApiOrigin(s.ctx(other), "https://upload.example.test/x", nil) {
			t.Errorf("another point's server is the API's: %v", other)
		}
	}
	if util.ApiOrigin(s.ctx(point), "http://upload.example.test/x", nil) {
		t.Error("the server's origin over http is the API's")
	}
	if util.ApiOrigin(s.ctx(point), "https://{region}.example.test/x", nil) {
		t.Error("a server still naming a variable names an origin")
	}
}

func TestOriginApiLink(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, nil, nil, nil, map[string]any{"base": "https://api.example.test"})
	link := map[string]any{"origins": []any{"https://files.example.test"}}
	if !util.ApiOrigin(s.ctx(nil), "https://files.example.test/f/1", link) {
		t.Error("an origin the link declares is not the API's")
	}
	if util.ApiOrigin(s.ctx(nil), "https://files.example.test/f/1", nil) {
		t.Error("a link's origin is the API's without the link")
	}
	if util.ApiOrigin(s.ctx(nil), "https://files.example.test/f/1", map[string]any{"origins": []any{}}) {
		t.Error("a link that declares no origin names one")
	}
	if util.ApiOrigin(s.ctx(nil), "https://files.example.test:444/f/1", link) {
		t.Error("a link's origin on another port is the API's")
	}
}

func TestOriginApiNoBase(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, nil, nil, nil, map[string]any{"base": ""})
	if util.ApiOrigin(s.ctx(nil), w.api+"/x", nil) {
		t.Error("an empty base names an origin")
	}
	relative := map[string]any{"servers": []any{map[string]any{"url": "/relative"}}}
	if util.ApiOrigin(s.ctx(relative), w.api+"/x", nil) {
		t.Error("a relative server names an origin")
	}
}

func ooSigned(t *testing.T, w *ooWorld) *ooStack {
	ooSkipWithoutAuth(t)
	return ooMake(t, w, []ooFeature{
		{name: "hmac"},
		{name: "secrets", options: map[string]any{"exchange": map[string]any{"active": true,
			"url": w.api + "/token", "statuses": []any{403}, "refresh": ooREFRESH}}},
	}, nil, nil, nil)
}

func TestOriginBareControl(t *testing.T) {
	w := ooListen(t)
	s := ooSigned(t, w)
	res, err := s.utility.Fetcher(s.ctx(nil), w.api+"/guarded",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("the API refused its own credential: %v %v", res, err)
	}
	if 1 != w.bought() {
		t.Errorf("tokens bought: %d", w.bought())
	}
	guarded := []ooArrival{}
	for _, arrival := range w.at("api") {
		if "/guarded" == strings.Split(arrival.url, "?")[0] {
			guarded = append(guarded, arrival)
		}
	}
	if 2 != len(guarded) || !ooHolds(guarded[1].url, guarded[1].headers, ooBOUGHT) {
		t.Fatalf("the bought token was not sent again: %v", guarded)
	}
	for _, arrival := range guarded {
		if "" == arrival.headers["x-hmac"] || ooOPT != arrival.headers["x-opt"] {
			t.Errorf("the API was not sent a signature and the headers option: %v", arrival.headers)
		}
	}
}

func TestOriginBareOther(t *testing.T) {
	w := ooListen(t)
	s := ooSigned(t, w)
	if _, err := s.utility.Fetcher(s.ctx(nil), w.api+"/guarded",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()}); nil != err {
		t.Fatal(err)
	}
	if 1 != w.bought() {
		t.Fatalf("tokens bought: %d", w.bought())
	}
	w.reset()

	for _, call := range []struct {
		method, path string
		status       int
	}{{"GET", "/denied", 403}, {"PUT", "/denied", 403}, {"GET", "/unauthorized", 401},
		{"HEAD", "/landed", 200}} {
		spec := map[string]any{"method": call.method, "headers": ooStatedHeaders()}
		if "PUT" == call.method {
			spec["body"] = "BYTES"
		}
		res, err := util.BareRequest(s.ctx(nil), w.declared+call.path, spec)
		if nil != err || call.status != ooStatus(res) {
			t.Errorf("%s %s: %v %v", call.method, call.path, ooStatus(res), err)
		}
	}
	if 0 != w.bought() {
		t.Error("a refusal from another origin bought a token")
	}
	if 0 != len(w.at("api")) || 4 != len(w.at("other")) {
		t.Fatalf("arrivals: api %d, other %d", len(w.at("api")), len(w.at("other")))
	}
	for _, arrival := range w.at("other") {
		if leaked := w.leaked(arrival); 0 < len(leaked) {
			t.Errorf("%s %s carried %v", arrival.method, arrival.url, leaked)
		}
		if "bytes=0-9" != arrival.headers["range"] ||
			"application/octet-stream" != arrival.headers["content-type"] {
			t.Errorf("the stated headers did not arrive: %v", arrival.headers)
		}
		if strings.Contains(arrival.headers["user-agent"], "PROJECTUSERAGENT") {
			t.Errorf("sent the SDK's user agent: %s", arrival.headers["user-agent"])
		}
	}
}

func TestOriginBareStated(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, []ooFeature{{name: "hmac"}}, nil, nil, nil)
	ctx := s.ctx(nil)
	if s.utility.CleanSecret(ctx, "x-note", "Token "+ooSTATED) {
		t.Fatal("the stated credential was a secret before it was stated")
	}
	res, err := util.BareRequest(ctx, w.declared+"/landed", map[string]any{"method": "GET",
		"headers": map[string]any{"authorization": "Token " + ooSTATED, "x-amz-meta-note": "kept"}})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	other := w.at("other")
	if 1 != len(other) || "Token "+ooSTATED != other[0].headers["authorization"] ||
		"kept" != other[0].headers["x-amz-meta-note"] || "" != other[0].headers["x-hmac"] {
		t.Fatalf("not sent as stated: %v", other)
	}
	if !s.utility.CleanSecret(ctx, "x-note", "Token "+ooSTATED) {
		t.Error("the stated credential is not masked")
	}
	if strings.Contains(fmt.Sprint(s.utility.Clean(ctx, map[string]any{"note": "the token is " + ooSTATED})),
		ooSTATED) {
		t.Error("the stated token is not masked")
	}
}

func TestOriginBareRedirected(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, []ooFeature{{name: "hmac"}}, nil, nil, nil)
	for _, path := range []string{"/hop-same", "/hop"} {
		res, err := util.BareRequest(s.ctx(nil), w.declared+path, map[string]any{"method": "GET",
			"headers": map[string]any{"authorization": "Token " + ooSTATED}})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", path, res, err)
		}
	}
	got := []string{}
	for _, arrival := range w.at("other") {
		authorization := arrival.headers["authorization"]
		if "" == authorization {
			authorization = "-"
		}
		got = append(got, arrival.origin+arrival.url+" "+authorization)
		if "" != arrival.headers["x-hmac"] {
			t.Errorf("a hop of a bare request was signed: %s", arrival.url)
		}
	}
	want := []string{
		w.declared + "/hop-same Token " + ooSTATED,
		w.declared + "/landed Token " + ooSTATED,
		w.declared + "/hop Token " + ooSTATED,
		w.otherhost + "/landed -",
	}
	if !reflect.DeepEqual(want, got) {
		t.Errorf("arrivals:\n%v\nwant:\n%v", got, want)
	}
}

func ooRefused(t *testing.T, label string, res any, err error, name string, values ...string) {
	t.Helper()
	if "binary_link_refused" != fhErrCode(err) {
		t.Errorf("%s: not refused: %v %v", label, res, err)
		return
	}
	if "" != name && !strings.Contains(err.Error(), name) {
		t.Errorf("%s: the refusal does not name %s: %s", label, name, err.Error())
	}
	for _, value := range values {
		if strings.Contains(err.Error(), value) {
			t.Errorf("%s: the refusal names a value: %s", label, err.Error())
		}
	}
}

func TestOriginBareWrapped(t *testing.T) {
	wrapper := func(edit func(headers map[string]any)) func(sdk.FetcherFunc) sdk.FetcherFunc {
		return func(inner sdk.FetcherFunc) sdk.FetcherFunc {
			return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
				return inner(ctx, url, ooEdited(def, edit))
			}
		}
	}
	inplace := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
			core.ToMapAny(def["headers"])["X-Added"] = "added-value"
			return inner(ctx, url, def)
		}
	}
	wrappers := []struct {
		label string
		wrap  func(sdk.FetcherFunc) sdk.FetcherFunc
		name  string
	}{
		{"adds", wrapper(func(h map[string]any) { h["x-added"] = "added-value" }), "x-added"},
		{"adds in place", inplace, "x-added"},
		{"changes", wrapper(func(h map[string]any) { h["range"] = "bytes=0-99999" }), "range"},
	}
	for _, wrapped := range wrappers {
		for _, features := range [][]ooFeature{nil, {{name: "hmac"}}} {
			t.Run(fmt.Sprintf("%s %d", wrapped.label, len(features)), func(t *testing.T) {
				w := ooListen(t)
				s := ooMake(t, w, features, nil, wrapped.wrap, nil)
				for _, method := range []string{"GET", "HEAD", "PUT"} {
					spec := map[string]any{"method": method, "headers": ooStatedHeaders()}
					if "PUT" == method {
						spec["body"] = "BYTES"
					}
					res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", spec)
					ooRefused(t, wrapped.label+" "+method, res, err, wrapped.name, "added-value", "99999")
				}
				if 0 != len(w.at("other")) {
					t.Errorf("%s: a refused request was sent", wrapped.label)
				}
				res, err := s.utility.Fetcher(s.ctx(nil), w.api+"/ok",
					map[string]any{"method": "GET", "headers": ooAPIHeaders()})
				if nil != err || 200 != ooStatus(res) || 1 != len(w.at("api")) {
					t.Errorf("%s: the wrapper broke an API request: %v %v", wrapped.label, res, err)
				}
			})
		}
	}
}

func TestOriginBareRespelled(t *testing.T) {
	w := ooListen(t)
	respelled := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
			return inner(ctx, url, ooEdited(def, func(h map[string]any) {
				h["Authorization"] = "Bearer " + ooBEARER
			}))
		}
	}
	s := ooMake(t, w, nil, nil, respelled, nil)
	res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET",
		"headers": map[string]any{"authorization": "Token " + ooSTATED}})
	ooRefused(t, "respelled", res, err, "authorization", ooBEARER, ooSTATED)
	if 0 != len(w.at("other")) {
		t.Error("a refused request was sent")
	}
}

// The transport reads a map of strings and nothing else.
func TestOriginBareUnreadable(t *testing.T) {
	added := "Bearer " + ooBEARER
	carriers := []struct {
		label string
		carry func(headers any) any
	}{
		{"an http.Header", func(any) any { return http.Header{"Authorization": {added}} }},
		{"a map of strings", func(any) any { return map[string]string{"authorization": added} }},
		{"a value that is not a string", func(headers any) any {
			out := map[string]any{"authorization": []string{added}}
			for k, v := range core.ToMapAny(headers) {
				out[k] = v
			}
			return out
		}},
	}
	for _, carrier := range carriers {
		w := ooListen(t)
		wrap := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
			return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
				def["headers"] = carrier.carry(def["headers"])
				return inner(ctx, url, def)
			}
		}
		s := ooMake(t, w, nil, nil, wrap, nil)
		res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET"})
		ooRefused(t, carrier.label, res, err, "", ooBEARER)
		if 0 != len(w.at("other")) {
			t.Errorf("%s: a refused request was sent", carrier.label)
		}
	}
}

func TestOriginBareStream(t *testing.T) {
	bodies := []struct {
		label string
		body  func() io.Reader
	}{
		{"a pipe", func() io.Reader {
			reader, writer := io.Pipe()
			go func() {
				_, _ = io.WriteString(writer, "STREAMED-BYTES")
				writer.Close()
			}()
			return reader
		}},
		{"a reader of no known length", func() io.Reader {
			return io.MultiReader(strings.NewReader("STREAMED-"), strings.NewReader("BYTES"))
		}},
	}
	for _, body := range bodies {
		w := ooListen(t)
		s := ooMake(t, w, nil, nil, nil, nil)
		res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "PUT",
			"headers": map[string]any{"content-type": "application/octet-stream"}, "body": body.body()})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", body.label, res, err)
		}
		other := w.at("other")
		if 1 != len(other) || "STREAMED-BYTES" != other[0].body {
			t.Errorf("%s: arrived %v", body.label, other)
		}
	}
}

func TestOriginBareFeatures(t *testing.T) {
	features := []ooFeature{
		{name: "cache"},
		{name: "cost", options: map[string]any{"header": "x-cost"}},
		{name: "hmac"},
		{name: "netsim"},
		{name: "proxy", options: map[string]any{"url": "http://proxy.example.test:3128"}},
		{name: "ratelimit", options: map[string]any{"rate": 100}},
		{name: "retry"},
		{name: "secrets", options: map[string]any{"exchange": map[string]any{"active": true,
			"statuses": []any{401, 403}}}},
		{name: "timeout", options: map[string]any{"ms": 5000}},
	}
	for _, feature := range features {
		t.Run(feature.name, func(t *testing.T) {
			w := ooListen(t)
			sent := []map[string]any{}
			recorder := func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
				sent = append(sent, def)
				return fhResponse(403, map[string]any{}, map[string]any{"content-type": "application/json"}), nil
			}
			if "secrets" == feature.name {
				feature.options["exchange"].(map[string]any)["url"] = w.api + "/token"
			}
			s := ooMake(t, w, []ooFeature{feature}, recorder, nil, nil)
			res, err := util.BareRequest(s.ctx(nil), w.declared+"/denied",
				map[string]any{"method": "GET", "headers": ooStatedHeaders()})
			if nil != err || 403 != ooStatus(res) {
				t.Fatalf("%v %v", res, err)
			}
			if 1 != len(sent) {
				t.Fatalf("sent %d times", len(sent))
			}
			if !reflect.DeepEqual(ooStatedHeaders(), sent[0]["headers"]) {
				t.Errorf("headers: %v", sent[0]["headers"])
			}
			if !util.IsBare(sent[0]) || "omit" != sent[0]["credentials"] {
				t.Errorf("no longer bare: %v", sent[0])
			}
		})
	}
}

func ooDeclaring(server string) map[string]any {
	return map[string]any{"servers": []any{map[string]any{"url": server + "/api/2.0"}}}
}

func TestOriginRedirectDeclared(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, nil, nil, nil, nil)
	res, err := util.Fetcher(s.ctx(ooDeclaring(w.declared)), w.api+"/up",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	landed := w.at("other")
	if 1 != len(landed) || w.declared != landed[0].origin {
		t.Fatalf("landed: %v", landed)
	}
	for name, value := range map[string]string{"authorization": "Bearer " + ooBEARER, "x-api-key": ooKEY,
		"cookie": "sid=" + ooCOOKIE, "x-opt": ooOPT} {
		if value != landed[0].headers[name] {
			t.Errorf("%s: %q", name, landed[0].headers[name])
		}
	}
}

func TestOriginRedirectElsewhere(t *testing.T) {
	for _, hop := range []struct {
		path  string
		point map[string]any
	}{{"/up-other", nil}, {"/up", map[string]any{}}, {"/up", nil}} {
		w := ooListen(t)
		s := ooMake(t, w, nil, nil, nil, nil)
		point := hop.point
		if "/up-other" == hop.path {
			point = ooDeclaring(w.declared)
		}
		res, err := util.Fetcher(s.ctx(point), w.api+hop.path,
			map[string]any{"method": "GET", "headers": ooAPIHeaders()})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", hop.path, res, err)
		}
		landed := w.at("other")
		if 1 != len(landed) {
			t.Fatalf("%s: landed %v", hop.path, landed)
		}
		for _, name := range []string{"authorization", "x-api-key", "cookie"} {
			if _, has := landed[0].headers[name]; has {
				t.Errorf("%s: carried %s", hop.path, name)
			}
		}
		if ooOPT != landed[0].headers["x-opt"] {
			t.Errorf("%s: x-opt %q", hop.path, landed[0].headers["x-opt"])
		}
	}
}

// net/http drops a credential where the host changes, a declared server's included.
func TestOriginRedirectHost(t *testing.T) {
	for _, hop := range []struct {
		path string
		kept bool
	}{{"/up-other", true}, {"/up", false}} {
		w := ooListen(t)
		s := ooMake(t, w, nil, nil, nil, nil)
		res, err := util.Fetcher(s.ctx(ooDeclaring(w.otherhost)), w.api+hop.path,
			map[string]any{"method": "GET", "headers": ooAPIHeaders()})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", hop.path, res, err)
		}
		landed := w.at("other")
		if 1 != len(landed) {
			t.Fatalf("%s: landed %v", hop.path, landed)
		}
		for _, name := range []string{"authorization", "x-api-key", "cookie"} {
			if _, has := landed[0].headers[name]; has != hop.kept {
				t.Errorf("%s: %s carried %v", hop.path, name, has)
			}
		}
	}
}

func TestOriginRedirectNotSignedAgain(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, []ooFeature{{name: "hmac"}}, nil, nil, nil)
	res, err := s.utility.Fetcher(s.ctx(ooDeclaring(w.declared)), w.api+"/up",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	api, other := w.at("api"), w.at("other")
	if 1 != len(api) || 1 != len(other) || "" == api[0].headers["x-hmac"] ||
		api[0].headers["x-hmac"] != other[0].headers["x-hmac"] {
		t.Errorf("signed again: api %v, other %v", api, other)
	}
}
