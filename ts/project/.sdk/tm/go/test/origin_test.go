package sdktest

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"regexp"
	"sort"
	"strings"
	"sync"
	"testing"

	vs "github.com/voxgig/struct"

	sdk "GOMODULE"
	"GOMODULE/core"
	"GOMODULE/test/testsupport"
	util "GOMODULE/utility"
)

// The API's origins are the client's base, the servers a point declares, for
// that point, the origins a link declares, for that link, and, without a base,
// the URL a direct() call was given. A request to any other origin is built
// bare and sent bare. The second listener records every request it is sent;
// 127.0.0.1 and localhost differ as hosts, so as origins.

const (
	ooKEY       = "APIKEY-canary-k4f8w2"
	ooBEARER    = "BEARER-canary-b7d2x5"
	ooREFRESH   = "REFRESH-canary-r3n6y8"
	ooREFRESHED = "REFRESHED-canary-t9q1z4"
	ooOPT       = "OPTION-canary-o5h3j7"
	ooCOOKIE    = "COOKIE-canary-c2m8l6"
	ooHSECRET   = "HMAC-secret-s6v4p9"
	ooSTATED    = "STATED-canary-l1k5m3"
	ooCAPSIG    = "CAPSIG-p9o8i7u6y5"
	ooCAPKEY    = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
	ooCAPTOKEN  = "captok-7"
)

// As a store signs a download, plain values beside the secret ones.
var ooSignedLink = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential=" + url.QueryEscape(ooCAPKEY) +
	"&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" + ooCAPTOKEN +
	"&X-Amz-Signature=" + ooCAPSIG + "&response-content-type=application%2Foctet-stream" +
	"&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

var ooCredentialNames = []string{"authorization", "cookie", "x-api-key", "x-hmac"}

// PayConex's format, signing into a header of its own.
var ooHmacScheme = map[string]any{
	"name": "hmac", "kind": "hmac",
	"slot":       map[string]any{"id": "key.id", "secret": "key.secret"},
	"credential": []any{"key.id", "key.secret"},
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

// The scheme a refreshed token goes to, beside the one that signs.
var ooBearerToken = map[string]any{
	"name": "bearer", "kind": "bearer",
	"slot":       map[string]any{"token": "token"},
	"credential": []any{"token"},
	"auth":       map[string]any{"in": "header", "name": "Authorization", "prefix": "Bearer"},
}

func ooSet(schemes ...map[string]any) map[string]any {
	names := []string{}
	list := []any{}
	for _, scheme := range schemes {
		names = append(names, scheme["name"].(string))
		list = append(list, scheme)
	}
	return map[string]any{"name": strings.Join(names, "+"), "scheme": list,
		"option": []any{}, "credential": []any{}}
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
	guarded    int
	// Where the API sends any request no route of its own answers.
	move      string
	api       string
	declared  string
	otherhost string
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
			return 200, json, `{"access_token":"` + ooREFRESHED + `"}`
		case "/guarded":
			// The token a client holds before its first call there is spent.
			w.guarded++
			if 1 < w.guarded && ooHolds(full, headers, ooREFRESHED) {
				return 200, json, `{"ok":true}`
			}
			return 403, json, `{}`
		case "/up":
			return 307, map[string]string{"location": w.declared + "/landed"}, ""
		case "/up-other":
			return 307, map[string]string{"location": w.otherhost + "/landed"}, ""
		case "/away-back":
			return 307, map[string]string{"location": w.otherhost + "/back"}, ""
		case "/signed":
			return 302, map[string]string{"location": w.otherhost + ooSignedLink}, ""
		case "/created":
			return 201, map[string]string{"content-type": "application/json",
				"location": w.otherhost + ooSignedLink}, `{"id":"c1"}`
		case "/home", "/ok":
			return 200, json, `{"ok":true}`
		}
		if "" != w.move {
			return 307, map[string]string{"location": w.move}, ""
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
	case "/back":
		return 307, map[string]string{"location": w.api + "/home"}, ""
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

func (w *ooWorld) all() []ooArrival {
	w.mu.Lock()
	defer w.mu.Unlock()
	return append([]ooArrival{}, w.arrivals...)
}

func (w *ooWorld) at(where string) []ooArrival {
	out := []ooArrival{}
	for _, arrival := range w.all() {
		if where == arrival.where {
			out = append(out, arrival)
		}
	}
	return out
}

func (w *ooWorld) refreshed() int {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.tokens
}

// Every canary a request to another origin must not carry, wherever it hides.
func (w *ooWorld) leaked(arrival ooArrival) []string {
	w.mu.Lock()
	canaries := append([]string{ooKEY, ooBEARER, ooREFRESH, ooREFRESHED, ooOPT, ooCOOKIE, ooHSECRET},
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

type ooSpec struct {
	features []ooFeature
	base     sdk.FetcherFunc
	wrap     func(sdk.FetcherFunc) sdk.FetcherFunc
	options  map[string]any
	set      map[string]any
	testmode bool
}

type ooStack struct {
	client  *sdk.ProjectNameSDK
	utility *sdk.Utility
	rootctx *sdk.Context
}

// A client as the generated constructor leaves it: the options table, the
// clean registry, the check of a bare request in front of the transport, and
// the features' wrappers over it, in the order given.
func ooMake(t *testing.T, w *ooWorld, spec ooSpec) *ooStack {
	t.Helper()
	// The constructor is given each feature on; its options go to the init
	// below, as a project's model would give them.
	fmap := map[string]any{}
	given := map[string]map[string]any{}
	for _, feature := range spec.features {
		fhSkipWithout(t, feature.name)
		fopts := map[string]any{"active": true}
		for k, v := range feature.options {
			fopts[k] = v
		}
		fmap[feature.name] = map[string]any{"active": true}
		given[feature.name] = fopts
	}
	// Auth is off where no feature supplies the credential, which this SDK may
	// require, and on in the table the features read.
	options := map[string]any{
		"base":    w.api,
		"headers": map[string]any{"x-opt": ooOPT, "cookie": "origin-probe=" + ooCOOKIE},
		"feature": fmap,
		"auth":    map[string]any{"active": nil != fmap["secrets"]},
	}
	for k, v := range spec.options {
		options[k] = v
	}
	client, err := sdk.NewProjectNameSDK(atPath(testsupport.Signed(options)))
	if nil != err {
		t.Fatal(err)
	}
	utility := client.GetUtility()
	base := sdk.FetcherFunc(util.Fetcher)
	if nil != spec.base {
		base = spec.base
	}
	utility.Fetcher = utility.BareGuard(base)

	table := append([]any{}, client.GetRootCtx().Optable...)
	set := spec.set
	if nil == set {
		set = ooSet(ooHmacScheme)
	}
	table[core.DERIVED.Set.Slot] = set
	table[core.DERIVED.TestMode.Slot] = spec.testmode
	table[core.OPTION["auth.active"].Slot] = true
	variable, _ := core.OptionLookup(options, "server.variable")
	table[core.DERIVED.Server.Slot] = map[string]any{"base": true, "variable": variable}
	table[core.OPTION["key.id"].Slot] = ooKEY
	table[core.OPTION["key.secret"].Slot] = ooHSECRET

	rootctx := utility.MakeContext(map[string]any{"client": client, "utility": utility,
		"optable": table}, client.GetRootCtx())
	for _, value := range []string{ooKEY, ooHSECRET, "origin-probe=" + ooCOOKIE} {
		utility.CleanAdd(rootctx, value)
	}
	for _, feature := range spec.features {
		for _, made := range client.Features {
			if feature.name == made.GetName() {
				made.Init(rootctx, given[feature.name])
			}
		}
	}
	if nil != spec.wrap {
		utility.Fetcher = spec.wrap(utility.Fetcher)
	}
	return &ooStack{client: client, utility: utility, rootctx: rootctx}
}

func (s *ooStack) ctx(point map[string]any) *sdk.Context {
	return s.utility.MakeContext(map[string]any{"point": point}, s.rootctx)
}

// A feature's own record, read by name: its type is in this SDK only where
// the feature is.
func (s *ooStack) state(name string, field string) reflect.Value {
	for _, made := range s.client.Features {
		if name == made.GetName() {
			return reflect.ValueOf(made).Elem().FieldByName(field)
		}
	}
	return reflect.Value{}
}

// What the client masks in every call.
func (s *ooStack) kept() []string {
	values := reflect.ValueOf(s.rootctx.CleanCfg).Elem().FieldByName("values")
	out := make([]string, values.Len())
	for i := range out {
		out[i] = values.Index(i).String()
	}
	return out
}

func (s *ooStack) signed() int64 {
	return s.state("hmac", "Signed").Int()
}

func (s *ooStack) costSource() any {
	last, _ := s.state("cost", "Last").Interface().(map[string]any)
	return last["source"]
}

// What the pipeline gives an API request before the transport.
func ooAPIHeaders() map[string]any {
	return map[string]any{
		"authorization": "Bearer " + ooBEARER,
		"x-api-key":     ooKEY,
		"x-opt":         ooOPT,
		"cookie":        "origin-probe=" + ooCOOKIE,
	}
}

func ooStatedHeaders() map[string]any {
	return map[string]any{"content-type": "application/octet-stream", "range": "bytes=0-9"}
}

func ooStatus(res any) int {
	return core.ToInt(core.ToMapAny(res)["status"])
}

// An answer that prices itself, from no origin.
func ooAnswer() map[string]any {
	return fhResponse(200, map[string]any{}, map[string]any{"content-type": "application/json",
		"x-cost": "5"})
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
		t.Skip("this SDK's config declares no auth, so its secrets feature refreshes no token")
	}
}

func ooRefused(t *testing.T, label string, res any, err error, word string, values ...string) {
	t.Helper()
	if "binary_link_refused" != fhErrCode(err) {
		t.Errorf("%s: not refused: %v %v", label, res, err)
		return
	}
	if "" != word && !strings.Contains(err.Error(), word) {
		t.Errorf("%s: the refusal does not name %s: %s", label, word, err.Error())
	}
	for _, value := range values {
		if strings.Contains(err.Error(), value) {
			t.Errorf("%s: the refusal names a value: %s", label, err.Error())
		}
	}
}

// --- a point carries the servers it declares ------------------------------------

func TestOriginPointServers(t *testing.T) {
	servers := []any{
		map[string]any{"url": "https://upload.example.test/api/2.0"},
		map[string]any{"url": "https://eu.upload.example.test", "variables": map[string]any{"region": "eu"}},
	}
	if got := core.NewPoint(map[string]any{"servers": servers}).Servers; !reflect.DeepEqual(servers, got) {
		t.Errorf("servers: %v", got)
	}
	if got := core.NewPoint(map[string]any{}).Servers; nil != got {
		t.Errorf("a point that declares no server holds %v", got)
	}
}

// --- apiOrigin ------------------------------------------------------------------

func TestOriginApiBase(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test/v1"}})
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
		"not a url", "file:///etc/passwd"} {
		if util.ApiOrigin(ctx, url, nil) {
			t.Errorf("the API's origin: %s", url)
		}
	}
}

func TestOriginApiServer(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test"}})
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
	s := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test"}})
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
	s := ooMake(t, w, ooSpec{options: map[string]any{"base": ""}})
	if util.ApiOrigin(s.ctx(nil), w.api+"/x", nil) {
		t.Error("an empty base names an origin")
	}
	relative := map[string]any{"servers": []any{map[string]any{"url": "/relative"}}}
	if util.ApiOrigin(s.ctx(relative), w.api+"/x", nil) {
		t.Error("a relative server names an origin")
	}
}

func TestOriginApiDirectWithoutBase(t *testing.T) {
	w := ooListen(t)
	bare := ooMake(t, w, ooSpec{options: map[string]any{"base": ""}})
	ctx := bare.ctx(nil)
	ctx.Out["direct"] = map[string]any{"path": w.otherhost + "/direct", "query": map[string]any{}}
	if !util.ApiOrigin(ctx, w.otherhost+"/elsewhere", nil) {
		t.Error("without a base, the URL direct() was given is not the API's")
	}
	if util.ApiOrigin(ctx, w.api+"/elsewhere", nil) {
		t.Error("without a base, another origin is the API's")
	}
	based := ooMake(t, w, ooSpec{options: map[string]any{"base": w.api}})
	bctx := based.ctx(nil)
	bctx.Out["direct"] = map[string]any{"path": w.otherhost + "/direct", "query": map[string]any{}}
	if util.ApiOrigin(bctx, w.otherhost+"/elsewhere", nil) {
		t.Error("with a base, the URL direct() was given is the API's")
	}
}

func TestOriginTrustHolds(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test"}})
	api, files, moved := "https://api.example.test/x", "https://files.example.test/f", "https://eu.example.test/x"
	bare := util.MarkBare(files, map[string]any{"headers": map[string]any{}})
	declared := map[string]any{"servers": []any{map[string]any{"url": "https://files.example.test"}}}
	for i, row := range []struct {
		url, first string
		def, point map[string]any
		held       bool
	}{
		{api, api, nil, nil, true}, {files, api, nil, nil, false},
		{"http://api.example.test/x", api, nil, nil, false},
		// A chain that comes back, and a server that the operation declares.
		{api, files, nil, nil, true}, {files, api, nil, declared, true},
		// A request that a feature sent elsewhere, credentials and all.
		{moved, moved, nil, nil, true}, {files, moved, nil, nil, false},
		{files, files, bare, nil, false}, {api, files, bare, nil, true},
	} {
		if held := util.TrustHolds(s.ctx(row.point), row.url, row.first, row.def); held != row.held {
			t.Errorf("row %d: %s after %s: %v", i, row.url, row.first, held)
		}
	}
}

// --- a server a point declares, as the client reaches it -------------------------

var ooFilesServer = map[string]any{
	"url":       "https://eu.files.example.test/v1",
	"template":  "https://{region}.files.example.test/{version}",
	"variables": map[string]any{"region": "eu", "version": "v1"},
}

func ooServerUrl(t *testing.T, s *ooStack, server map[string]any, url string, missing ...string) {
	t.Helper()
	gotUrl, gotMissing := util.ServerUrl(s.ctx(nil), server)
	if nil == missing {
		missing = []string{}
	}
	if url != gotUrl || !reflect.DeepEqual(missing, gotMissing) {
		t.Errorf("%v: %q %v, want %q %v", server, gotUrl, gotMissing, url, missing)
	}
}

func ooVariables(variable map[string]any) map[string]any {
	return map[string]any{"server": map[string]any{"variable": variable}}
}

func TestOriginServerVariables(t *testing.T) {
	w := ooListen(t)
	plain := ooMake(t, w, ooSpec{})
	ooServerUrl(t, plain, ooFilesServer, "https://eu.files.example.test/v1")
	given := ooMake(t, w, ooSpec{options: ooVariables(map[string]any{"region": "us", "other": "x"})})
	ooServerUrl(t, given, ooFilesServer, "https://us.files.example.test/v1")
	// Without the template, only a variable the URL still names can be given.
	ooServerUrl(t, given, map[string]any{"url": ooFilesServer["url"], "variables": ooFilesServer["variables"]},
		"https://eu.files.example.test/v1")
}

func TestOriginServerMissing(t *testing.T) {
	w := ooListen(t)
	open := map[string]any{"url": "https://{tenant}.example.test", "variables": map[string]any{}}
	live := ooMake(t, w, ooSpec{})
	ooServerUrl(t, live, open, "https://{tenant}.example.test", "tenant")
	mock := ooMake(t, w, ooSpec{testmode: true})
	ooServerUrl(t, mock, open, "https://test-tenant.example.test")
}

func TestOriginServerRelative(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test/v2/"}})
	ooServerUrl(t, s, map[string]any{"url": "/upload"}, "https://api.example.test/upload")
	ooServerUrl(t, s, map[string]any{"url": "upload"}, "https://api.example.test/v2/upload")
	ooServerUrl(t, s, map[string]any{"url": "/open?next=https://files.example.test/a"}, "https://api.example.test/open?next=https://files.example.test/a")
	bare := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test/v2"}})
	ooServerUrl(t, bare, map[string]any{"url": "?version=2"}, "https://api.example.test/v2?version=2")
}

func TestOriginServerOriginVariable(t *testing.T) {
	w := ooListen(t)
	lead := map[string]any{"url": "https://files.example.test/files", "template": "{origin}/files",
		"variables": map[string]any{"origin": "files.example.test"}}
	plain := ooMake(t, w, ooSpec{})
	ooServerUrl(t, plain, lead, "https://files.example.test/files")
	local := ooMake(t, w, ooSpec{options: ooVariables(map[string]any{"origin": "http://localhost:9000"})})
	ooServerUrl(t, local, lead, "http://localhost:9000/files")
	hosted := ooVariables(map[string]any{"host": "eu.example.test:8443"})
	hosted["base"] = "https://api.example.test/v2/"
	host := ooMake(t, w, ooSpec{options: hosted})
	ooServerUrl(t, host, map[string]any{"url": "{host}/v1"}, "https://eu.example.test:8443/v1")
	pathed := ooVariables(map[string]any{"host": "/up"})
	pathed["base"] = "https://api.example.test/v2/"
	path := ooMake(t, w, ooSpec{options: pathed})
	ooServerUrl(t, path, map[string]any{"url": "{host}/v1"}, "https://api.example.test/up/v1")
	ooServerUrl(t, plain, map[string]any{"url": "{host}/v1"}, "{host}/v1", "host")
}

func TestOriginServerHyphenName(t *testing.T) {
	w := ooListen(t)
	box := map[string]any{"url": "https://upload.box.test/api/2.0", "template": "https://{box-upload-server}/api/2.0",
		"variables": map[string]any{"box-upload-server": "upload.box.test"}}
	plain := ooMake(t, w, ooSpec{})
	ooServerUrl(t, plain, box, "https://upload.box.test/api/2.0")
	given := ooMake(t, w, ooSpec{options: ooVariables(map[string]any{"box-upload-server": "eu.box.test"})})
	ooServerUrl(t, given, box, "https://eu.box.test/api/2.0")
	ooServerUrl(t, plain, map[string]any{"url": "https://{tenant-id}.example.test"},
		"https://{tenant-id}.example.test", "tenant-id")
}

func TestOriginServerAsFilled(t *testing.T) {
	w := ooListen(t)
	options := ooVariables(map[string]any{"region": "us"})
	options["base"] = "https://api.example.test"
	given := ooMake(t, w, ooSpec{options: options})
	point := map[string]any{"servers": []any{ooFilesServer}}
	if !util.ApiOrigin(given.ctx(point), "https://us.files.example.test/f", nil) {
		t.Error("the server as filled is not the API's")
	}
	if util.ApiOrigin(given.ctx(point), "https://eu.files.example.test/f", nil) {
		t.Error("the server at its default is the API's where the caller filled it")
	}
	open := ooMake(t, w, ooSpec{options: map[string]any{"base": "https://api.example.test"}})
	tenant := map[string]any{"servers": []any{map[string]any{"url": "https://{tenant}.example.test"}}}
	if util.ApiOrigin(open.ctx(tenant), "https://acme.example.test/f", nil) {
		t.Error("a server with a variable missing names an origin")
	}
}

// --- a bare request -------------------------------------------------------------

func ooSigned(t *testing.T, w *ooWorld, statuses ...any) *ooStack {
	ooSkipWithoutAuth(t)
	if 0 == len(statuses) {
		statuses = []any{403}
	}
	return ooMake(t, w, ooSpec{
		features: []ooFeature{
			{name: "hmac"},
			{name: "secrets", options: map[string]any{"exchange": map[string]any{"active": true,
				"url": w.api + "/token", "statuses": statuses, "refresh": ooREFRESH}}},
		},
		set: ooSet(ooHmacScheme, ooBearerToken),
	})
}

// The chain refreshes the scheme's first token as it resolves, at the first call.
func ooResolved(t *testing.T, w *ooWorld, s *ooStack) {
	t.Helper()
	if _, err := s.utility.Fetcher(s.ctx(nil), w.api+"/ok",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()}); nil != err {
		t.Fatal(err)
	}
	w.reset()
}

func TestOriginBareControl(t *testing.T) {
	w := ooListen(t)
	s := ooSigned(t, w)
	ooResolved(t, w, s)
	res, err := s.utility.Fetcher(s.ctx(nil), w.api+"/guarded",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("the API refused its own credential: %v %v", res, err)
	}
	if 1 != w.refreshed() {
		t.Errorf("tokens refreshed: %d", w.refreshed())
	}
	guarded := []ooArrival{}
	for _, arrival := range w.at("api") {
		if "/guarded" == strings.Split(arrival.url, "?")[0] {
			guarded = append(guarded, arrival)
		}
	}
	if 2 != len(guarded) || !ooHolds(guarded[1].url, guarded[1].headers, ooREFRESHED) {
		t.Fatalf("the refreshed token was not sent again: %v", guarded)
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
	ooResolved(t, w, s)
	if _, err := s.utility.Fetcher(s.ctx(nil), w.api+"/guarded",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()}); nil != err {
		t.Fatal(err)
	}
	if 1 != w.refreshed() {
		t.Fatalf("tokens refreshed: %d", w.refreshed())
	}
	count := s.signed()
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
	if 0 != w.refreshed() {
		t.Error("a refusal from another origin refreshed a token")
	}
	if count != s.signed() {
		t.Error("a request to another origin was signed")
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
	s := ooMake(t, w, ooSpec{features: []ooFeature{{name: "hmac"}}})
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

	if s.utility.CleanSecret(s.ctx(nil), "x-note", "Token "+ooSTATED) {
		t.Error("the stated credential is masked in a later call")
	}
	if kept := strings.Join(s.kept(), "\n"); strings.Contains(kept, ooSTATED) {
		t.Errorf("the client keeps the stated credential: %s", kept)
	}
}

func TestOriginRedirectNamesCapability(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{})
	kept := s.kept()
	seen := "CAPSIG " + strings.Join([]string{ooCAPSIG, ooCAPKEY, ooCAPTOKEN, w.otherhost + ooSignedLink}, " ")
	plain := "host 3600 application/octet-stream attachment; filename=talk.wav"
	shows := func(ctx *sdk.Context, text string, want string) {
		t.Helper()
		if got := s.utility.Clean(ctx, text); want != got {
			t.Errorf("clean gave %v, not %s", got, want)
		}
	}
	hidden := "CAPSIG" + strings.Repeat(" [redacted]", 4)

	download := s.ctx(nil)
	res, err := util.Fetcher(download, w.api+"/signed", map[string]any{"method": "GET",
		"headers": ooAPIHeaders(), "transfer": &core.Transfer{Slot: "file", Direction: "read"}})
	if nil != err || 200 != ooStatus(res) || 1 != len(w.at("other")) {
		t.Fatalf("%v %v, then %v", res, err, w.at("other"))
	}
	shows(download, seen, hidden)
	shows(download, plain, plain)

	// An answer that names a resource there, as the create of an upload session does.
	create := s.ctx(map[string]any{})
	create.Spec = sdk.NewSpec(map[string]any{"base": w.api, "path": "created", "method": "POST"})
	create.Result = sdk.NewResult(map[string]any{})
	if response, err := s.utility.MakeRequest(create); nil != err || 201 != response.Status {
		t.Fatalf("%v %v", response, err)
	}
	shows(create, seen, hidden)
	shows(create, plain, plain)

	if again := s.kept(); !reflect.DeepEqual(kept, again) {
		t.Errorf("the client keeps what a redirect names: %v", again)
	}
	shows(s.ctx(nil), seen, seen)
}

func TestOriginBareRedirected(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{features: []ooFeature{{name: "hmac"}}})
	count := s.signed()
	for _, path := range []string{"/hop-same", "/hop"} {
		res, err := util.BareRequest(s.ctx(nil), w.declared+path, map[string]any{"method": "GET",
			"headers": map[string]any{"authorization": "Token " + ooSTATED}})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", path, res, err)
		}
	}
	if count != s.signed() {
		t.Error("a hop of a bare request was signed")
	}
	got := []string{}
	for _, arrival := range w.at("other") {
		authorization := arrival.headers["authorization"]
		if "" == authorization {
			authorization = "-"
		}
		got = append(got, arrival.origin+arrival.url+" "+authorization)
		if "" != arrival.headers["x-hmac"] {
			t.Errorf("a hop of a bare request carried a signature: %s", arrival.url)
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
				s := ooMake(t, w, ooSpec{features: features, wrap: wrapped.wrap})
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

func TestOriginBareMoved(t *testing.T) {
	w := ooListen(t)
	moved := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, _ string, def map[string]any) (any, error) {
			return inner(ctx, w.otherhost+"/moved", def)
		}
	}
	posted := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
			out := ooEdited(def, func(map[string]any) {})
			out["method"] = "POST"
			return inner(ctx, url, out)
		}
	}
	for _, each := range []struct {
		label string
		wrap  func(sdk.FetcherFunc) sdk.FetcherFunc
		word  string
	}{{"moves", moved, "URL"}, {"posts", posted, "method"}} {
		w.reset()
		s := ooMake(t, w, ooSpec{wrap: each.wrap})
		res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET"})
		ooRefused(t, each.label, res, err, each.word)
		if 0 != len(w.all()) {
			t.Errorf("%s: a refused request was sent", each.label)
		}
	}
}

func TestOriginBareRebuilt(t *testing.T) {
	rebuilt := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
			return inner(ctx, url, map[string]any{"method": def["method"],
				"headers": ooEdited(def, func(map[string]any) {})["headers"]})
		}
	}
	added := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
			headers := ooEdited(def, func(h map[string]any) { h["authorization"] = "Bearer " + ooBEARER })["headers"]
			return inner(ctx, url, map[string]any{"method": def["method"], "headers": headers})
		}
	}
	features := func(w *ooWorld) []ooFeature {
		return []ooFeature{
			{name: "hmac"},
			{name: "secrets", options: map[string]any{"exchange": map[string]any{"active": true,
				"url": w.api + "/token", "statuses": []any{401, 403}}}},
		}
	}

	w := ooListen(t)
	s := ooMake(t, w, ooSpec{features: features(w), wrap: rebuilt, set: ooSet(ooHmacScheme, ooBearerToken)})
	ctx := s.ctx(nil)
	res, err := util.BareRequest(ctx, w.declared+"/unauthorized",
		map[string]any{"method": "GET", "headers": map[string]any{"range": "bytes=0-9"}})
	if nil != err || 401 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	if 0 != s.signed() {
		t.Error("a request to another origin was signed")
	}
	if 0 != w.refreshed() {
		t.Error("a refusal from another origin refreshed a token")
	}
	other := w.at("other")
	if 1 != len(other) || 0 < len(w.leaked(other[0])) || "bytes=0-9" != other[0].headers["range"] {
		t.Errorf("not sent bare: %v", other)
	}
	if calls, held := ctx.Out["bare"].([]*util.BareRecord); !held || 0 != len(calls) {
		t.Errorf("the call holds %v of the requests it sent", ctx.Out["bare"])
	}

	w.reset()
	u := ooMake(t, w, ooSpec{features: features(w), wrap: added, set: ooSet(ooHmacScheme, ooBearerToken)})
	res, err = util.BareRequest(u.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET"})
	ooRefused(t, "added", res, err, "authorization", ooBEARER)
	if 0 != len(w.all()) {
		t.Error("a refused request was sent")
	}
}

func TestOriginBareRebuiltMoved(t *testing.T) {
	w := ooListen(t)
	for _, move := range []struct {
		label string
		to    func(url string) string
	}{
		{"adds a query", func(url string) string { return url + "?added=1" }},
		{"another host", func(string) string { return w.otherhost + "/moved" }},
	} {
		for _, added := range []map[string]any{{}, {"authorization": "Bearer " + ooBEARER}} {
			w.reset()
			wrap := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
				return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
					headers := ooEdited(def, func(h map[string]any) {
						for k, v := range added {
							h[k] = v
						}
					})["headers"]
					return inner(ctx, move.to(url), map[string]any{"method": def["method"], "headers": headers})
				}
			}
			s := ooMake(t, w, ooSpec{features: []ooFeature{
				{name: "hmac"},
				{name: "secrets", options: map[string]any{"exchange": map[string]any{"active": true,
					"url": w.api + "/token", "statuses": []any{401, 403}}}},
			}, wrap: wrap, set: ooSet(ooHmacScheme, ooBearerToken)})
			res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET"})
			ooRefused(t, move.label, res, err, "URL", ooBEARER)
			if 0 != s.signed() {
				t.Errorf("%s: a request to another origin was signed", move.label)
			}
			if 0 != len(w.all()) {
				t.Errorf("%s: a refused request was sent", move.label)
			}
		}
	}
}

func TestOriginBareBesideAPI(t *testing.T) {
	w := ooListen(t)
	wrap := func(inner sdk.FetcherFunc) sdk.FetcherFunc {
		return func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
			own, err := inner(ctx, w.api+"/ok", map[string]any{"method": "GET", "headers": map[string]any{}})
			if nil != err || 200 != ooStatus(own) {
				t.Errorf("the API request beside it: %v %v", own, err)
			}
			return inner(ctx, url, def)
		}
	}
	s := ooMake(t, w, ooSpec{features: []ooFeature{{name: "hmac"}}, wrap: wrap})
	res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET"})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	sent := []string{}
	for _, arrival := range w.all() {
		_, signed := arrival.headers["x-hmac"]
		sent = append(sent, fmt.Sprintf("%s %s %v", arrival.where, arrival.url, signed))
	}
	if want := []string{"api /ok true", "other /landed false"}; !reflect.DeepEqual(want, sent) {
		t.Errorf("sent %v", sent)
	}
}

func TestOriginBareUncounted(t *testing.T) {
	w := ooListen(t)
	sent := []string{}
	answer := func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
		kind := "api "
		if nil != def["bare"] {
			kind = "bare "
		}
		sent = append(sent, kind+url)
		return ooAnswer(), nil
	}
	s := ooMake(t, w, ooSpec{base: answer, features: []ooFeature{
		{name: "cost", options: map[string]any{"header": "x-cost"}},
		{name: "ratelimit", options: map[string]any{"rate": 100, "burst": 3}},
		{name: "cache", options: map[string]any{"ttl": 10000}},
	}})
	for i := 0; i < 2; i++ {
		res, err := util.BareRequest(s.ctx(nil), w.declared+"/file", map[string]any{"method": "GET"})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%v %v", res, err)
		}
	}
	if want := []string{"bare " + w.declared + "/file", "bare " + w.declared + "/file"}; !reflect.DeepEqual(want, sent) {
		t.Errorf("sent %v", sent)
	}
	attempts := func() int64 { return s.state("cost", "Total").Elem().FieldByName("Attempts").Int() }
	if 0 != attempts() || nil != s.state("cost", "Last").Interface().(map[string]any) {
		t.Errorf("cost counted a bare request: %d", attempts())
	}
	if 3 != s.state("ratelimit", "tokens").Float() {
		t.Errorf("ratelimit spent a token on a bare request: %v", s.state("ratelimit", "tokens").Float())
	}
	if 0 != s.state("cache", "store").Len() {
		t.Error("cache stored a bare request's answer")
	}

	for i := 0; i < 2; i++ {
		if _, err := s.utility.Fetcher(s.ctx(nil), w.api+"/ok",
			map[string]any{"method": "GET", "headers": ooAPIHeaders()}); nil != err {
			t.Fatal(err)
		}
	}
	if want := []string{"api " + w.api + "/ok"}; !reflect.DeepEqual(want, sent[2:]) {
		t.Errorf("sent %v", sent[2:])
	}
	if 1 != attempts() || "header" != s.costSource() {
		t.Errorf("cost: %d attempts, source %v", attempts(), s.costSource())
	}
	if 3 <= s.state("ratelimit", "tokens").Float() {
		t.Error("ratelimit spent no token on an API request")
	}
	if 1 != s.state("cache", "store").Len() {
		t.Error("cache did not store an API answer")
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
	s := ooMake(t, w, ooSpec{wrap: respelled})
	res, err := util.BareRequest(s.ctx(nil), w.declared+"/landed", map[string]any{"method": "GET",
		"headers": map[string]any{"authorization": "Token " + ooSTATED}})
	ooRefused(t, "respelled", res, err, "authorization", ooBEARER, ooSTATED)
	if 0 != len(w.at("other")) {
		t.Error("a refused request was sent")
	}
}

// The transport reads a map of strings and nothing else, so a wrapper that
// hands on headers any other way hands on headers it cannot read.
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
		s := ooMake(t, w, ooSpec{wrap: wrap})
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
		s := ooMake(t, w, ooSpec{})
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
			s := ooMake(t, w, ooSpec{features: []ooFeature{feature}, base: recorder})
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

// --- the redirect loop asks apiOrigin -------------------------------------------

func ooDeclaring(server string) map[string]any {
	return map[string]any{"servers": []any{map[string]any{"url": server + "/api/2.0"}}}
}

func TestOriginRedirectDeclared(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{})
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
		"cookie": "origin-probe=" + ooCOOKIE, "x-opt": ooOPT} {
		if value != landed[0].headers[name] {
			t.Errorf("%s: %q", name, landed[0].headers[name])
		}
	}
}

func TestOriginRedirectElsewhere(t *testing.T) {
	for _, hop := range []struct {
		path     string
		declares bool
		point    map[string]any
	}{{"/up-other", true, nil}, {"/up", false, map[string]any{}}, {"/up", false, nil}} {
		w := ooListen(t)
		s := ooMake(t, w, ooSpec{})
		point := hop.point
		if hop.declares {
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
				t.Errorf("%s %v: carried %s", hop.path, point, name)
			}
		}
		if ooOPT != landed[0].headers["x-opt"] {
			t.Errorf("%s: x-opt %q", hop.path, landed[0].headers["x-opt"])
		}
	}
}

func TestOriginRedirectSignedAgain(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{features: []ooFeature{{name: "hmac"}}})
	res, err := s.utility.Fetcher(s.ctx(ooDeclaring(w.declared)), w.api+"/up",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	if 2 != s.signed() {
		t.Errorf("signed %d times", s.signed())
	}
	api, other := w.at("api"), w.at("other")
	if 1 != len(api) || 1 != len(other) {
		t.Fatalf("api %v, other %v", api, other)
	}
	first, again := api[0].headers["x-hmac"], other[0].headers["x-hmac"]
	if "" == first || "" == again || first == again {
		t.Errorf("not signed afresh: %q then %q", first, again)
	}
}

func TestOriginRedirectLeftNeverSigned(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{features: []ooFeature{{name: "hmac"}}})
	res, err := s.utility.Fetcher(s.ctx(ooDeclaring(w.declared)), w.api+"/away-back",
		map[string]any{"method": "GET", "headers": ooAPIHeaders()})
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	if 1 != s.signed() {
		t.Errorf("signed %d times", s.signed())
	}
	got := []string{}
	for _, arrival := range w.all() {
		signed := "-"
		if "" != arrival.headers["x-hmac"] {
			signed = "signed"
		}
		got = append(got, arrival.where+" "+arrival.url+" "+signed)
	}
	if want := []string{"api /away-back signed", "other /back -", "api /home -"}; !reflect.DeepEqual(want, got) {
		t.Errorf("arrivals %v", got)
	}
}

func TestOriginRedirectCostPrice(t *testing.T) {
	for _, hop := range []struct {
		path     string
		declares bool
		source   string
	}{{"/up", true, "header"}, {"/up-other", true, "unit"}, {"/up", false, "unit"}} {
		w := ooListen(t)
		s := ooMake(t, w, ooSpec{features: []ooFeature{
			{name: "cost", options: map[string]any{"header": "x-cost", "unit": 1}}}})
		point := map[string]any{}
		if hop.declares {
			point = ooDeclaring(w.declared)
		}
		res, err := s.utility.Fetcher(s.ctx(point), w.api+hop.path,
			map[string]any{"method": "GET", "headers": ooAPIHeaders()})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", hop.path, res, err)
		}
		if hop.source != s.costSource() {
			t.Errorf("%s %v: priced by %v", hop.path, point, s.costSource())
		}
	}
}

func TestOriginRedirectCostNoOrigin(t *testing.T) {
	answer := func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
		return ooAnswer(), nil
	}
	w := ooListen(t)
	for _, base := range []string{"", w.api} {
		s := ooMake(t, w, ooSpec{base: answer, options: map[string]any{"base": base},
			features: []ooFeature{{name: "cost", options: map[string]any{"header": "x-cost", "unit": 1}}}})
		res, err := s.utility.Fetcher(s.ctx(nil), "/planet/p01", map[string]any{"method": "GET",
			"headers": map[string]any{}})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%q: %v %v", base, res, err)
		}
		if "header" != s.costSource() {
			t.Errorf("%q: priced by %v", base, s.costSource())
		}
	}
}

func TestOriginRedirectCostCached(t *testing.T) {
	w := ooListen(t)
	s := ooMake(t, w, ooSpec{features: []ooFeature{
		{name: "cache", options: map[string]any{"ttl": 10000}},
		{name: "cost", options: map[string]any{"header": "x-cost", "unit": 1}},
	}})
	for _, round := range []string{"stored", "replayed"} {
		res, err := s.utility.Fetcher(s.ctx(ooDeclaring(w.declared)), w.api+"/up-other",
			map[string]any{"method": "GET", "headers": ooAPIHeaders()})
		if nil != err || 200 != ooStatus(res) {
			t.Fatalf("%s: %v %v", round, res, err)
		}
		if answered := core.ToMapAny(res)["url"]; w.otherhost+"/landed" != answered {
			t.Errorf("%s: answered by %v", round, answered)
		}
		if "unit" != s.costSource() {
			t.Errorf("%s: priced by %v", round, s.costSource())
		}
	}
	if 1 != s.state("cache", "store").Len() {
		t.Errorf("stored %d", s.state("cache", "store").Len())
	}
}

// --- what a generated client sends to another origin ----------------------------

// The first entity, by name, whose load the config declares at one point with
// no path parameter, and that point; "" where none. A plain load takes no
// action and gives no bytes.
func ooLoad(client *sdk.ProjectNameSDK) (string, map[string]any) {
	entities := core.ToMapAny(client.GetRootCtx().Config["entity"])
	names := []string{}
	for name := range entities {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		points, _ := vs.GetPath(entities, []any{name, "op", "load", "points"}).([]any)
		if 1 != len(points) {
			continue
		}
		point := core.ToMapAny(points[0])
		if nil != core.ToMapAny(point["select"])["$action"] || true == core.ToMapAny(point["response"])["binary"] {
			continue
		}
		parts, _ := point["parts"].([]any)
		params := false
		for _, part := range parts {
			text, _ := part.(string)
			params = params || strings.HasPrefix(text, "{")
		}
		if !params {
			return name, point
		}
	}
	return "", nil
}

// Every client reads one config, so this client gets its own copy along the
// path to its entity's load point, which declares these servers.
func ooDeclare(client *sdk.ProjectNameSDK, name string, point map[string]any, servers []any) {
	copied := func(node any) map[string]any {
		out := map[string]any{}
		for k, v := range core.ToMapAny(node) {
			out[k] = v
		}
		return out
	}
	rootctx := client.GetRootCtx()
	config := copied(rootctx.Config)
	entities := copied(config["entity"])
	entity := copied(entities[name])
	ops := copied(entity["op"])
	load := copied(ops["load"])
	declaring := copied(point)
	declaring["servers"] = servers
	load["points"] = []any{declaring}
	ops["load"] = load
	entity["op"] = ops
	entities[name] = entity
	config["entity"] = entities
	rootctx.Config = config
}

// A client of these options, its auth off unless they say otherwise, whose
// entity's load declares these servers, and the load itself.
func ooEntity(t *testing.T, options map[string]any, servers []any) (*sdk.ProjectNameSDK, func() error) {
	t.Helper()
	given := map[string]any{"auth": map[string]any{"active": false}}
	for k, v := range options {
		given[k] = v
	}
	client, err := sdk.NewProjectNameSDK(atPath(given))
	if nil != err {
		t.Fatal(err)
	}
	name, point := ooLoad(client)
	if "" == name {
		t.Skip("this SDK has no entity whose load takes no path parameter")
	}
	if nil != servers {
		ooDeclare(client, name, point, servers)
	}
	return client, func() error {
		cv := reflect.ValueOf(client)
		mapType := reflect.TypeOf(map[string]any{})
		for i := 0; i < cv.Type().NumMethod(); i++ {
			mt := cv.Type().Method(i).Type
			if mt.NumIn() != 2 || mt.NumOut() != 1 || mt.In(1) != mapType {
				continue
			}
			ent := cv.Method(i).Call([]reflect.Value{reflect.ValueOf(map[string]any(nil))})[0]
			getname := ent.MethodByName("GetName")
			if !getname.IsValid() || getname.Type().NumIn() != 0 || getname.Type().NumOut() != 1 ||
				name != getname.Call(nil)[0].String() {
				continue
			}
			rets := ent.MethodByName("Load").Call([]reflect.Value{
				reflect.ValueOf(map[string]any{}), reflect.ValueOf(map[string]any(nil))})
			err, _ := rets[1].Interface().(error)
			return err
		}
		return fmt.Errorf("no accessor for %s", name)
	}
}

// The options of a client holding a credential its scheme sends as given,
// where this SDK declares one; else its auth is off.
func ooCredentialed(w *ooWorld, over map[string]any) (map[string]any, bool) {
	options := map[string]any{"headers": map[string]any{"x-opt": ooOPT, "cookie": "origin-probe=" + ooCOOKIE},
		"auth": map[string]any{"active": false}}
	keyed := false
	if 0 < len(testsupport.Sets()) {
		if opts := testsupport.Keyed(credential(ooBEARER), testsupport.Raw...); nil != opts {
			options["auth"] = map[string]any{"active": true}
			for k, v := range opts {
				options[k] = v
			}
			keyed = true
		}
	}
	for k, v := range over {
		options[k] = v
	}
	return options, keyed
}

// Whether this SDK's credential is itself a header named Cookie, which the API
// is then sent in place of the options'.
func ooReplaced() bool {
	scheme := testsupport.SchemeOf(testsupport.Keyed(credential(ooBEARER), testsupport.Raw...))
	auth, _ := scheme["auth"].(map[string]any)
	name, _ := auth["name"].(string)
	return "query" != auth["in"] && "cookie" != auth["in"] && strings.EqualFold("cookie", name)
}

// The caller's own cookie, beside which the SDK may place its credential's.
func ooCookieHeld(arrival ooArrival) bool {
	if ooReplaced() {
		return true
	}
	for _, one := range strings.Split(arrival.headers["cookie"], "; ") {
		if "origin-probe="+ooCOOKIE == one {
			return true
		}
	}
	return false
}

func ooSkipUnkeyed(t *testing.T, keyed bool) {
	t.Helper()
	if !keyed {
		t.Skip(testsupport.Unraw)
	}
}

func TestOriginClientDirectWithoutBase(t *testing.T) {
	w := ooListen(t)
	options, keyed := ooCredentialed(w, map[string]any{"base": ""})
	ooSkipUnkeyed(t, keyed)
	client, err := sdk.NewProjectNameSDK(atPath(options))
	if nil != err {
		t.Fatal(err)
	}
	res, err := client.Direct(map[string]any{"path": w.otherhost + "/direct", "method": "GET"})
	if nil != err || true != res["ok"] {
		t.Fatalf("%v %v", res, err)
	}
	got := w.at("other")
	if 0 != len(w.at("api")) || 1 != len(got) || w.otherhost != got[0].origin {
		t.Fatalf("arrivals %v", w.all())
	}
	if !ooHolds(got[0].url, got[0].headers, ooBEARER) || ooOPT != got[0].headers["x-opt"] ||
		!ooCookieHeld(got[0]) {
		t.Errorf("not sent with its credential: %v %v", got[0].url, got[0].headers)
	}
}

func TestOriginClientDirectWithBase(t *testing.T) {
	w := ooListen(t)
	options, _ := ooCredentialed(w, map[string]any{"base": w.api})
	client, err := sdk.NewProjectNameSDK(atPath(options))
	if nil != err {
		t.Fatal(err)
	}
	_, _ = client.Direct(map[string]any{"path": w.otherhost + "/direct", "method": "GET"})
	if 0 != len(w.at("other")) || 1 != len(w.at("api")) {
		t.Errorf("arrivals %v", w.all())
	}
}

// Where the SDK places its credential in a header, a redirect carries it.
func ooHeaderHeld(arrival ooArrival) bool {
	for _, one := range arrival.headers {
		if strings.Contains(one, ooBEARER) {
			return true
		}
	}
	return false
}

func TestOriginClientRedirectDeclared(t *testing.T) {
	w := ooListen(t)
	options, keyed := ooCredentialed(w, map[string]any{"base": w.api})
	ooSkipUnkeyed(t, keyed)
	_, load := ooEntity(t, options, []any{map[string]any{"url": w.declared}})
	w.move = w.declared + "/landed"
	if err := load(); nil != err {
		t.Fatal(err)
	}
	api, got := w.at("api"), w.at("other")
	if 1 != len(api) || !ooHeaderHeld(api[0]) {
		t.Skip("this SDK places its credential outside the headers, where a redirect's Location replaces it")
	}
	// A redirect to another origin carries no body, and so ends there.
	if "" != api[0].body {
		if 0 != len(got) {
			t.Errorf("arrivals %v", w.all())
		}
		return
	}
	if 1 != len(got) || w.declared+"/landed" != got[0].origin+got[0].url {
		t.Fatalf("arrivals %v", w.all())
	}
	if !ooHeaderHeld(got[0]) || !ooCookieHeld(got[0]) || ooOPT != got[0].headers["x-opt"] {
		t.Errorf("not carried to the declared server: %v", got[0].headers)
	}
}

func TestOriginClientDeclaredServer(t *testing.T) {
	w := ooListen(t)
	options, keyed := ooCredentialed(w, ooBaseless(nil))
	based := map[string]any{"base": w.api}
	for k, v := range options {
		if "base" != k {
			based[k] = v
		}
	}
	_, control := ooEntity(t, based, nil)
	if err := control(); nil != err {
		t.Fatal(err)
	}
	path := w.at("api")[0].url
	w.reset()

	_, load := ooEntity(t, options, []any{map[string]any{"url": w.declared}})
	if err := load(); nil != err {
		t.Fatal(err)
	}
	got := w.at("other")
	if 0 != len(w.at("api")) || 1 != len(got) || w.declared+path != got[0].origin+got[0].url {
		t.Fatalf("not sent to the declared server: %v", w.all())
	}
	if keyed && !ooHolds(got[0].url, got[0].headers, ooBEARER) {
		t.Errorf("sent without its credential: %v", got[0])
	}

	w.reset()
	_, load = ooEntity(t, based, []any{map[string]any{"url": w.declared}})
	if err := load(); nil != err {
		t.Fatal(err)
	}
	if 0 != len(w.at("other")) || 1 != len(w.at("api")) || path != w.at("api")[0].url {
		t.Errorf("the caller's base did not win: %v", w.all())
	}
}

var ooVariable = regexp.MustCompile(`\{([A-Za-z0-9_]+)\}`)

// The server variables the API's own base names and leaves empty, each at test
// mode's value: a client that gives no base is refused where one is missing.
func ooOwnVariables(more map[string]any) map[string]any {
	own := core.ToMapAny(sdk.MakeConfig()["options"])
	base, _ := core.OptionWalk(own, core.OptionPath("base")).(string)
	out := map[string]any{}
	for _, m := range ooVariable.FindAllStringSubmatch(base, -1) {
		if held := core.OptionWalk(own, core.OptionPath("server.variable")+"."+m[1]); nil == held || "" == held {
			out[m[1]] = "test-" + m[1]
		}
	}
	for name, val := range more {
		out[name] = val
	}
	return out
}

// Options that give no base.
func ooBaseless(variable map[string]any) map[string]any {
	if own := ooOwnVariables(variable); 0 < len(own) {
		return ooVariables(own)
	}
	return map[string]any{}
}

// An operation with no route of its own, as a GraphQL one has none, arrives at
// "/", and at a server's own path without that slash.
func ooOwnRoute(arrival ooArrival) string {
	if "/" == arrival.url {
		return ""
	}
	return arrival.url
}

func ooSent(w *ooWorld) []string {
	out := []string{}
	for _, arrival := range w.at("other") {
		out = append(out, arrival.method+" "+arrival.origin+arrival.url)
	}
	return out
}

func ooRequired(t *testing.T, err error, name string) {
	t.Helper()
	if "server_var_required" != fhErrCode(err) || !strings.Contains(err.Error(), "'"+name+"'") ||
		!strings.Contains(err.Error(), core.OptionPath("server.variable")) {
		t.Errorf("not refused for %s: %v", name, err)
	}
}

func TestOriginClientServerVariable(t *testing.T) {
	w := ooListen(t)
	_, control := ooEntity(t, map[string]any{"base": w.api}, nil)
	if err := control(); nil != err {
		t.Fatal(err)
	}
	arrival := w.at("api")[0]
	w.reset()

	servers := []any{map[string]any{"url": w.declared + "/{ver}", "variables": map[string]any{"ver": ""}}}
	_, load := ooEntity(t, ooBaseless(map[string]any{"ver": "v9"}), servers)
	if err := load(); nil != err {
		t.Fatal(err)
	}
	if want := []string{arrival.method + " " + w.declared + "/v9" + ooOwnRoute(arrival)}; !reflect.DeepEqual(want, ooSent(w)) {
		t.Errorf("sent %v, want %v", ooSent(w), want)
	}

	w.reset()
	_, load = ooEntity(t, ooBaseless(nil), servers)
	ooRequired(t, load(), "ver")
	if 0 != len(w.all()) {
		t.Error("a call without its server variable was sent")
	}
}

func TestOriginClientServerVariableDefault(t *testing.T) {
	entry := core.OPTION["server.variable"]
	if nil == entry || !entry.Active {
		t.Skip("this SDK has no server.variable option")
	}
	if 0 < len(ooOwnVariables(nil)) {
		t.Skip("this API's own base names a server variable, so a client that sets none is refused")
	}
	prior := entry.Default
	entry.Default = map[string]any{"zone": "z1"}
	t.Cleanup(func() { entry.Default = prior })

	w := ooListen(t)
	_, control := ooEntity(t, map[string]any{"base": w.api}, nil)
	if err := control(); nil != err {
		t.Fatal(err)
	}
	arrival := w.at("api")[0]
	at := func(zone string) []string {
		return []string{arrival.method + " " + w.declared + "/" + zone + ooOwnRoute(arrival)}
	}
	servers := []any{map[string]any{"url": w.declared + "/{zone}", "variables": map[string]any{"zone": ""}}}

	w.reset()
	_, load := ooEntity(t, map[string]any{}, servers)
	if err := load(); nil != err {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(at("z1"), ooSent(w)) {
		t.Errorf("sent %v", ooSent(w))
	}

	w.reset()
	_, load = ooEntity(t, ooBaseless(map[string]any{"zone": "z2"}), servers)
	if err := load(); nil != err {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(at("z2"), ooSent(w)) {
		t.Errorf("sent %v", ooSent(w))
	}

	w.reset()
	_, load = ooEntity(t, ooBaseless(map[string]any{"ver": "v9"}), servers)
	ooRequired(t, load(), "zone")
	if 0 != len(w.all()) {
		t.Error("a call without its server variable was sent")
	}
}

func TestOriginClientGuarded(t *testing.T) {
	w := ooListen(t)
	sent := []string{}
	mine := func(ctx *sdk.Context, url string, def map[string]any) (any, error) {
		headers, _ := json.Marshal(def["headers"])
		sent = append(sent, fmt.Sprint(def["credentials"])+" "+url+" "+string(headers))
		return fhResponse(200, map[string]any{}, map[string]any{"content-type": "application/json"}), nil
	}
	built := func() map[string]any {
		return util.MarkBare(w.declared+"/file",
			map[string]any{"method": "GET", "headers": map[string]any{"range": "bytes=0-9"}})
	}
	caller, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": w.api, "auth": map[string]any{"active": false},
		"utility": map[string]any{"fetcher": sdk.FetcherFunc(mine)}}))
	if nil != err {
		t.Fatal(err)
	}
	for _, client := range []*sdk.ProjectNameSDK{caller, sdk.TestSDK(nil, nil)} {
		ctx := client.GetUtility().MakeContext(map[string]any{"opname": "direct"}, client.GetRootCtx())
		added := built()
		core.ToMapAny(added["headers"])["authorization"] = "Bearer " + ooBEARER
		for _, each := range []struct {
			url string
			def map[string]any
		}{{w.declared + "/file", added}, {w.otherhost + "/file", built()}} {
			res, err := client.GetUtility().Fetcher(ctx, each.url, each.def)
			ooRefused(t, each.url, res, err, "", ooBEARER)
		}
	}
	if 0 != len(sent) {
		t.Errorf("sent %v", sent)
	}
	ctx := caller.GetUtility().MakeContext(map[string]any{"opname": "direct"}, caller.GetRootCtx())
	res, err := caller.GetUtility().Fetcher(ctx, w.declared+"/file", built())
	if nil != err || 200 != ooStatus(res) {
		t.Fatalf("%v %v", res, err)
	}
	if want := []string{"omit " + w.declared + "/file {\"range\":\"bytes=0-9\"}"}; !reflect.DeepEqual(want, sent) {
		t.Errorf("sent %v", sent)
	}
}

func TestOriginClientRedirectElsewhere(t *testing.T) {
	for _, declares := range []bool{true, false} {
		w := ooListen(t)
		options, _ := ooCredentialed(w, map[string]any{"base": w.api})
		var servers []any
		if declares {
			servers = []any{map[string]any{"url": w.declared}}
			w.move = w.otherhost + "/landed"
		} else {
			w.move = w.declared + "/landed"
		}
		_, load := ooEntity(t, options, servers)
		if err := load(); nil != err {
			t.Fatal(err)
		}
		got := w.at("other")
		// A redirect to another origin carries no body, and so ends there.
		if "" != w.at("api")[0].body {
			if 0 != len(got) {
				t.Errorf("%v: arrivals %v", declares, w.all())
			}
			continue
		}
		if 1 != len(got) {
			t.Fatalf("%v: arrivals %v", declares, w.all())
		}
		for _, name := range []string{"authorization", "cookie"} {
			if _, has := got[0].headers[name]; has {
				t.Errorf("%v: carried %s", declares, name)
			}
		}
		if ooHolds(got[0].url, got[0].headers, ooBEARER) {
			t.Errorf("%v: carried the credential", declares)
		}
		if ooOPT != got[0].headers["x-opt"] {
			t.Errorf("%v: x-opt %q", declares, got[0].headers["x-opt"])
		}
	}
}
