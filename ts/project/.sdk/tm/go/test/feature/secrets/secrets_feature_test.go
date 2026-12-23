
package secretstest

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	neturl "net/url"
	"os"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
	"unicode"

	sdk "GOMODULE"
	"GOMODULE/core"
	feat "GOMODULE/feature"
	"GOMODULE/test/testsupport"
)

const envprefix = "PROJECTENV_TEST_SECRETS_"

// skipWithoutAuth reads the config, never a probe: an SDK whose config
// declares no auth places no credential, and these tests assert on the one
// it places.
func skipWithoutAuth(t *testing.T) {
	t.Helper()
	if options, _ := sdk.MakeConfig()["options"].(map[string]any); nil == atHome(options)["auth"] {
		t.Skip("this SDK's config declares no auth, so it places no credential")
	}
	if nil == keyed(nil) {
		t.Skip(unkeyed)
	}
}

var (
	atPath           = testsupport.AtPath
	atHome           = testsupport.AtHome
	extendedClient   = testsupport.ExtendedClient
	keyed            = testsupport.Keyed
	pathOf           = testsupport.PathOf
	schemeCredential = testsupport.SchemeCredential
	schemeOf         = testsupport.SchemeOf
	slotIds          = testsupport.SlotIds
	walk             = testsupport.Walk
)

const unkeyed = testsupport.Unkeyed

func keyedNew(opts map[string]any) (*sdk.ProjectNameSDK, error) {
	return extendedClient(keyed(atPath(opts)))
}

func keyedTest(opts map[string]any) *sdk.ProjectNameSDK {
	return sdk.TestSDK(nil, keyed(atPath(opts)))
}

// The scheme these clients use, the option it reads its credential from, and
// the variable an env provider finds it in.
var scheme = func() map[string]any {
	if pinned := keyed(map[string]any{}); nil != pinned {
		return schemeOf(pinned)
	}
	return nil
}()

var credid = func() string {
	if ids := slotIds(scheme); 0 < len(ids) {
		return ids[0]
	}
	return "apikey"
}()

var credenv = envprefix + strings.ToUpper(strings.ReplaceAll(credid, ".", "_"))

// cred is the credential at its option, for the scheme these clients use.
func cred(values ...any) map[string]any {
	return schemeCredential(scheme, values...)
}

func credOption(client *sdk.ProjectNameSDK) any {
	return walk(client.Options(), pathOf(credid))
}

// with is options holding each map's keys, a later map's winning.
func with(maps ...map[string]any) map[string]any {
	out := map[string]any{}
	for _, m := range maps {
		for k, v := range m {
			out[k] = v
		}
	}
	return out
}

// credin is where the credential travels, as the scheme places it, and
// credname its name: the DEFAULT client's auth.name, a header's lower-cased.
// Read from a default client because a test's auth switched off leaves no
// name to read.
var credin = func() string {
	auth, _ := scheme["auth"].(map[string]any)
	if in, _ := auth["in"].(string); "" != in {
		return in
	}
	return "header"
}()

var credname = func() string {
	auth, _ := atHome(keyedTest(nil).Options())["auth"].(map[string]any)
	name, _ := auth["name"].(string)
	if "" == name {
		return "authorization"
	}
	if "header" == credin {
		return strings.ToLower(name)
	}
	return name
}()

// placed is the credential a request carries where the scheme places it. A
// second copy reads as both, joined, so a request still holding the refused
// one fails.
func placed(url string, headers map[string]any) (string, bool) {
	found := []string{}
	switch credin {
	case "query":
		if _, query, has := strings.Cut(url, "?"); has {
			for _, pair := range strings.Split(query, "&") {
				key, val, _ := strings.Cut(pair, "=")
				if credname == unescape(key) {
					found = append(found, unescape(val))
				}
			}
		}
	case "cookie":
		cookie, _ := headers["cookie"].(string)
		for _, piece := range strings.Split(cookie, ";") {
			key, val, _ := strings.Cut(strings.TrimSpace(piece), "=")
			if credname == key {
				found = append(found, val)
			}
		}
	default:
		if v, has := headers[credname]; has {
			found = append(found, fmt.Sprint(v))
		}
	}
	return strings.Join(found, ", "), 0 < len(found)
}

func unescape(text string) string {
	if decoded, err := neturl.PathUnescape(text); nil == err {
		return decoded
	}
	return text
}

// credentialOf reads the credential off a prepared fetchdef.
func credentialOf(fetchdef map[string]any) (string, bool) {
	url, _ := fetchdef["url"].(string)
	headers, _ := fetchdef["headers"].(map[string]any)
	return placed(url, headers)
}

// wireheaders is a request's headers as the SDK names them, lower-cased.
func wireheaders(req *http.Request) map[string]any {
	headers := map[string]any{}
	for name := range req.Header {
		headers[strings.ToLower(name)] = req.Header.Get(name)
	}
	return headers
}

// credform is the form prepare_auth writes, from the DEFAULT client's auth:
// under Basic the token is the key half of the encoded pair, and a prefix is
// space-joined. The query and the cookie take the key as it is.
var credform = func() authform {
	if "header" != credin {
		return authform{}
	}
	auth, _ := atHome(keyedTest(nil).Options())["auth"].(map[string]any)
	prefix, _ := auth["prefix"].(string)
	return authform{prefix: prefix, basic: "basic" == scheme["kind"]}
}()

type authform struct {
	prefix string
	basic  bool
}

// ---------------------------------------------------------------------
// The recording transport: system.fetch for a LIVE client, scripting one
// status per API call (the last repeating) and a token endpoint for the
// exchange tests.

type wirecall struct {
	url      string
	auth     string
	has      bool
	values   string
	body     string
	redirect string
	ctype    string
	authz    string
	headers  map[string]any
}

type wire struct {
	mu        sync.Mutex
	calls     []wirecall
	apistatus []int
	tokens    []string
	tokenpath string
	respfield string
	issued    int
	apicalls  int
	// expires_in on each token, when set; tokenok purchases succeed, the
	// rest answer 500, when not negative.
	expires int
	tokenok int
}

func makewire() *wire {
	return &wire{
		apistatus: []int{200},
		tokens:    []string{"ACCESS01", "ACCESS02", "ACCESS03"},
		tokenpath: "auth/token",
		respfield: "access_token",
		tokenok:   -1,
	}
}

func (w *wire) fetch(url string, fetchdef map[string]any) (map[string]any, error) {
	w.mu.Lock()
	defer w.mu.Unlock()

	values := ""
	headers, _ := fetchdef["headers"].(map[string]any)
	auth, has := placed(url, headers)
	for _, v := range headers {
		values += fmt.Sprint(v) + "\n"
	}
	ctype, _ := headers["content-type"].(string)
	authz, _ := headers["authorization"].(string)
	body, _ := fetchdef["body"].(string)
	redirect, _ := fetchdef["redirect"].(string)
	w.calls = append(w.calls, wirecall{url: url, auth: auth, has: has, values: values,
		body: body, redirect: redirect, ctype: ctype, authz: authz, headers: with(headers)})

	if strings.HasSuffix(url, "/"+w.tokenpath) {
		if 0 <= w.tokenok && w.tokenok <= w.issued {
			return map[string]any{
				"status": 500, "statusText": "X",
				"headers": map[string]any{},
				"json":    (func() any)(func() any { return map[string]any{} }),
			}, nil
		}
		token := w.tokens[min(w.issued, len(w.tokens)-1)]
		w.issued++
		payload := map[string]any{w.respfield: token}
		if 0 != w.expires {
			payload["expires_in"] = float64(w.expires)
		}
		return map[string]any{
			"status": 200, "statusText": "OK",
			"headers": map[string]any{},
			"json":    (func() any)(func() any { return payload }),
		}, nil
	}

	status := w.apistatus[min(w.apicalls, len(w.apistatus)-1)]
	w.apicalls++
	payload := map[string]any{"ok": status < 400}
	return map[string]any{
		"status": status, "statusText": "X",
		"headers": map[string]any{},
		"json":    (func() any)(func() any { return payload }),
	}, nil
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}

// api returns the recorded calls that did NOT go to the token endpoint.
func (w *wire) api() []wirecall {
	w.mu.Lock()
	defer w.mu.Unlock()
	out := []wirecall{}
	for _, c := range w.calls {
		if !strings.HasSuffix(c.url, "/"+w.tokenpath) {
			out = append(out, c)
		}
	}
	return out
}

func (w *wire) token() []wirecall {
	w.mu.Lock()
	defer w.mu.Unlock()
	out := []wirecall{}
	for _, c := range w.calls {
		if strings.HasSuffix(c.url, "/"+w.tokenpath) {
			out = append(out, c)
		}
	}
	return out
}

// ---------------------------------------------------------------------
// Support.

// credential is the header value prepare_auth writes for a token.
func credential(token string, secret string) string {
	value := token
	if credform.basic {
		value = base64.StdEncoding.EncodeToString([]byte(token + ":" + secret))
	}
	if "" == credform.prefix {
		return value
	}
	return credform.prefix + " " + value
}

func credentialIs(t *testing.T, header string, token string) {
	t.Helper()
	pairedIs(t, header, token, "")
}

func pairedIs(t *testing.T, header string, token string, secret string) {
	t.Helper()
	if want := credential(token, secret); header != want {
		t.Fatalf("expected the %s %s to carry %s as %q, got: %q",
			credin, credname, token, want, header)
	}
}

// secretsClient builds a LIVE client carrying the secrets feature via the
// `extend` seam, wired to the recording transport.
func secretsClient(w *wire, sdkopts map[string]any) *sdk.ProjectNameSDK {
	opts := map[string]any{
		"base":   "http://secrets.test/api",
		"system": map[string]any{"fetch": w.fetch},
	}
	for k, v := range sdkopts {
		opts[k] = v
	}
	return withSecrets(func(extend bool) *sdk.ProjectNameSDK {
		if extend {
			opts["extend"] = []any{feat.NewSecretsFeature()}
		}
		client, err := keyedNew(opts)
		if err != nil {
			panic(err)
		}
		return client
	})
}

func withSecrets(build func(extend bool) *sdk.ProjectNameSDK) *sdk.ProjectNameSDK {
	client := build(false)
	if nil == secretsFeatureOf(client) {
		client = build(true)
	}
	return client
}

func secretsOpts(extra map[string]any) map[string]any {
	fopts := map[string]any{
		"active": true,
		"providers": []any{
			map[string]any{"kind": "env", "prefix": envprefix},
		},
	}
	for k, v := range extra {
		fopts[k] = v
	}
	return map[string]any{"secrets": fopts}
}

// secretsFeatureOf digs the live feature back out of the client, for
// assertions against its Sekreto instance.
func secretsFeatureOf(client *sdk.ProjectNameSDK) *feat.SecretsFeature {
	for _, f := range client.Features {
		if sf, is := f.(*feat.SecretsFeature); is {
			return sf
		}
	}
	return nil
}

func driveEntityOpUntil(t *testing.T, client *sdk.ProjectNameSDK, what string, stop func() bool) {
	t.Helper()

	entities, _ := client.GetRootCtx().Config["entity"].(map[string]any)
	clientval := reflect.ValueOf(client)

	for name := range entities {
		accessor := clientval.MethodByName(exported(name))
		if !accessor.IsValid() || 1 != accessor.Type().NumIn() {
			continue
		}

		ent := accessor.Call([]reflect.Value{
			reflect.Zero(accessor.Type().In(0)),
		})[0]

		for _, opname := range []string{"List", "Load"} {
			op := ent.MethodByName(opname)
			if !op.IsValid() {
				continue
			}
			in := make([]reflect.Value, op.Type().NumIn())
			for i := range in {
				in[i] = reflect.Zero(op.Type().In(i))
			}
			op.Call(in)

			if stop() {
				return
			}
		}
	}

	t.Fatalf("no entity operation %s - nothing to assert on", what)
}

// exported is the accessor name for an entity: the model spells entities in
// lower case, the generated client exports them capitalised.
func exported(name string) string {
	runes := []rune(name)
	if 0 < len(runes) {
		runes[0] = unicode.ToUpper(runes[0])
	}
	return string(runes)
}

func routableOp(t *testing.T) (string, string) {
	t.Helper()

	w := makewire()
	client := secretsClient(w, map[string]any{
		"feature": map[string]any{"secrets": map[string]any{
			"active": true,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) { return "PROBE01", true, nil },
				},
			},
		}},
	})

	entities, _ := client.GetRootCtx().Config["entity"].(map[string]any)
	clientval := reflect.ValueOf(client)

	for name := range entities {
		accessor := clientval.MethodByName(exported(name))
		if !accessor.IsValid() || 1 != accessor.Type().NumIn() {
			continue
		}
		ent := accessor.Call([]reflect.Value{reflect.Zero(accessor.Type().In(0))})[0]

		for _, opname := range []string{"List", "Load"} {
			op := ent.MethodByName(opname)
			if !op.IsValid() {
				continue
			}
			before := len(w.api())
			in := make([]reflect.Value, op.Type().NumIn())
			for i := range in {
				in[i] = reflect.Zero(op.Type().In(i))
			}
			op.Call(in)
			if before < len(w.api()) {
				return name, opname
			}
		}
	}

	t.Fatal("no entity operation reaches the transport - nothing to assert on")
	return "", ""
}

// driveNamedOp drives ONE operation already known to be routable.
//
// Safe to call from a spawned goroutine, unlike driveEntityOpUntil: it never
// calls t.Fatal, which Go permits only from the test goroutine.
func driveNamedOp(t *testing.T, client *sdk.ProjectNameSDK, entity string, opname string) {
	t.Helper()

	accessor := reflect.ValueOf(client).MethodByName(exported(entity))
	if !accessor.IsValid() || 1 != accessor.Type().NumIn() {
		return
	}
	ent := accessor.Call([]reflect.Value{reflect.Zero(accessor.Type().In(0))})[0]
	op := ent.MethodByName(opname)
	if !op.IsValid() {
		return
	}
	in := make([]reflect.Value, op.Type().NumIn())
	for i := range in {
		in[i] = reflect.Zero(op.Type().In(i))
	}
	op.Call(in)
}

// driveEntityOp drives ops until one request reached the recorder.
func driveEntityOp(t *testing.T, client *sdk.ProjectNameSDK, w *wire) {
	t.Helper()
	before := len(w.api())
	driveEntityOpUntil(t, client, "reached the transport", func() bool {
		return before < len(w.api())
	})
}

// ---------------------------------------------------------------------
// The feature-inactive baseline: bit-identical behaviour.

func TestSecretsInactive(t *testing.T) {
	skipWithoutAuth(t)

	t.Run("the credential option behaves exactly as before", func(t *testing.T) {
		client := keyedTest(cred("OPTKEY01"))
		fetchdef, err := client.Prepare(map[string]any{"path": "/"})
		if err != nil {
			t.Fatalf("prepare failed: %v", err)
		}
		auth, _ := credentialOf(fetchdef)
		credentialIs(t, auth, "OPTKEY01")

		if nil != secretsFeatureOf(client) {
			t.Fatal("no model activation, no extend: the feature must not be installed")
		}
	})

	t.Run("no credential option means no credential header", func(t *testing.T) {
		client := keyedTest(nil)
		fetchdef, err := client.Prepare(map[string]any{"path": "/"})
		if err != nil {
			t.Fatalf("prepare failed: %v", err)
		}
		if auth, has := credentialOf(fetchdef); has {
			t.Fatalf("unexpected %s %s: %v", credin, credname, auth)
		}
	})
}

// ---------------------------------------------------------------------
// Active: the provider chain, driven through real entity operations.

func TestSecretsChain(t *testing.T) {
	skipWithoutAuth(t)

	t.Run("the credential option still wins over the chain", func(t *testing.T) {
		os.Setenv(credenv, "ENVKEY01")
		defer os.Unsetenv(credenv)

		w := makewire()
		client := secretsClient(w, with(cred("OPTKEY01"), map[string]any{
			"feature": secretsOpts(nil),
		}))

		driveEntityOp(t, client, w)
		call := w.api()[0]
		credentialIs(t, call.auth, "OPTKEY01")

		// The explicit option is a real store, not a special case: a
		// directed read names it like any other.
		sf := secretsFeatureOf(client)
		if nil == sf {
			t.Fatal("the extend seam did not install the feature")
		}
		found, err := sf.Sekreto().GetFrom("options", credid)
		if err != nil || "OPTKEY01" != found {
			t.Fatalf("directed read of the options store: %q, %v", found, err)
		}
	})

	t.Run("an omitted apikey defers to the chain at the transport seam", func(t *testing.T) {
		os.Setenv(credenv, "ENVKEY02")
		defer os.Unsetenv(credenv)

		w := makewire()
		client := secretsClient(w, map[string]any{"feature": secretsOpts(nil)})

		// Before any op, nothing has been resolved.
		if v, _ := credOption(client).(string); "" != v {
			t.Fatalf("apikey resolved before any operation: %q", v)
		}

		driveEntityOp(t, client, w)

		credentialIs(t, w.api()[0].auth, "ENVKEY02")
		if v := secretsFeatureOf(client).Credential(); "ENVKEY02" != v {
			t.Fatalf("the entity op did not resolve the secret through PreSpec: %q", v)
		}
		if v, _ := credOption(client).(string); "" != v {
			t.Fatalf("the options map must stay unwritten (frozen after construction), got apikey=%q", v)
		}
	})

	t.Run("a resolved key is placed as prepare_auth places it, the secret kept", func(t *testing.T) {
		os.Setenv(credenv, "ENVKEY04")
		defer os.Unsetenv(credenv)

		w := makewire()
		client := secretsClient(w, with(cred(nil, "PASS01"), map[string]any{
			"feature": secretsOpts(nil),
		}))

		driveEntityOp(t, client, w)
		pairedIs(t, w.api()[0].auth, "ENVKEY04", "PASS01")
	})

	t.Run("custom provider objects are accepted verbatim", func(t *testing.T) {
		asked := []string{}
		w := makewire()
		client := secretsClient(w, map[string]any{
			"feature": map[string]any{"secrets": map[string]any{
				"active": true,
				"providers": []any{
					&customProvider{
						lookup: func(name string) (string, bool, error) {
							asked = append(asked, name)
							return "CUSTOM01", true, nil
						},
					},
				},
			}},
		})

		driveEntityOp(t, client, w)
		credentialIs(t, w.api()[0].auth, "CUSTOM01")
		if 1 > len(asked) || credid != asked[0] {
			t.Fatalf("the custom provider was asked %v, want [apikey ...]", asked)
		}
	})

	t.Run("a miss everywhere leaves the header off", func(t *testing.T) {
		os.Unsetenv(credenv)

		w := makewire()
		client := secretsClient(w, map[string]any{"feature": secretsOpts(nil)})

		driveEntityOp(t, client, w)
		call := w.api()[0]
		if call.has {
			t.Fatalf("a chain MISS must fall through to an unauthenticated request, got header %q", call.auth)
		}
	})

	t.Run("a provider ERROR fails the op and nothing reaches the wire", func(t *testing.T) {
		asked := false
		w := makewire()
		client := secretsClient(w, map[string]any{
			"feature": map[string]any{"secrets": map[string]any{
				"active": true,
				"providers": []any{
					&customProvider{
						lookup: func(name string) (string, bool, error) {
							asked = true
							return "", false, fmt.Errorf("vault unreachable")
						},
					},
				},
			}},
		})

		driveEntityOpUntil(t, client, "consulted the chain", func() bool {
			return asked
		})

		if 0 != len(w.api()) {
			t.Fatalf("a broken vault must never yield a request: %d calls went out", len(w.api()))
		}
	})

	t.Run("a provider recovers after a transient failure", func(t *testing.T) {
		calls := 0
		w := makewire()
		client := secretsClient(w, map[string]any{
			"feature": map[string]any{"secrets": map[string]any{
				"active": true,
				"providers": []any{
					&customProvider{
						lookup: func(name string) (string, bool, error) {
							calls++
							if 1 == calls {
								return "", false, fmt.Errorf("vault unreachable")
							}
							return "RECOVERED01", true, nil
						},
					},
				},
			}},
		})

		// First op fails closed; a failed resolution is never cached, so
		// the second op asks the chain again and succeeds.
		driveEntityOpUntil(t, client, "consulted the chain", func() bool {
			return 0 < calls
		})
		if 0 != len(w.api()) {
			t.Fatal("the first op must not reach the wire")
		}

		driveEntityOp(t, client, w)
		credentialIs(t, w.api()[0].auth, "RECOVERED01")
	})

	t.Run("auth switched off suppresses the credential, chain or no chain", func(t *testing.T) {
		os.Setenv(credenv, "ENVKEY03")
		defer os.Unsetenv(credenv)

		w := makewire()
		client := secretsClient(w, with(cred("OPTKEY01"), map[string]any{
			"auth":    map[string]any{"active": false},
			"feature": secretsOpts(nil),
		}))

		driveEntityOp(t, client, w)

		// Nothing on the wire, even though the chain would have resolved.
		call := w.api()[0]
		if call.has {
			t.Fatalf("auth switched off must suppress the credential, got header %q", call.auth)
		}

		// The switch survives option validation.
		if active := walk(client.Options(), pathOf("auth.active")); false != active {
			t.Fatalf("auth.active must stay false, got %v", active)
		}
	})
}

func TestSecretsCachedMissIsReasked(t *testing.T) {
	skipWithoutAuth(t)
	var mu sync.Mutex
	calls := 0

	w := makewire()
	client := secretsClient(w, map[string]any{
		"feature": map[string]any{"secrets": map[string]any{
			"active": true,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) {
						mu.Lock()
						defer mu.Unlock()
						calls++
						// Absent on the first ask, present on the second.
						if 1 < calls {
							return "LATEKEY01", true, nil
						}
						return "", false, nil
					},
				},
			},
		}},
	})

	driveEntityOp(t, client, w)
	if first := w.api()[0]; first.has && "" != first.auth {
		t.Fatalf("the first resolve missed, so no credential should go out; got %q", first.auth)
	}

	driveEntityOp(t, client, w)
	credentialIs(t, w.api()[len(w.api())-1].auth, "LATEKEY01")

	mu.Lock()
	defer mu.Unlock()
	if 1 >= calls {
		t.Fatal("the chain was asked once and the MISS cached: a secret " +
			"that appears later can never be picked up")
	}
}

// The other half of the same rule: a HIT is still cached by default, so the
// fix above must not turn every request into a chain walk.
func TestSecretsCachedHitIsKept(t *testing.T) {
	skipWithoutAuth(t)
	var mu sync.Mutex
	calls := 0

	w := makewire()
	client := secretsClient(w, map[string]any{
		"feature": map[string]any{"secrets": map[string]any{
			"active": true,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) {
						mu.Lock()
						defer mu.Unlock()
						calls++
						return "STABLEKEY01", true, nil
					},
				},
			},
		}},
	})

	driveEntityOp(t, client, w)
	driveEntityOp(t, client, w)

	mu.Lock()
	defer mu.Unlock()
	if 1 != calls {
		t.Fatalf("a hit must be cached under the default cache: true, chain asked %d times", calls)
	}
}

// customProvider is a sekreto.Provider built in code (the interface is
// structural: Lookup + Describe).
type customProvider struct {
	lookup func(name string) (string, bool, error)
}

func (p *customProvider) Lookup(name string) (string, bool, error) {
	return p.lookup(name)
}

func (p *customProvider) Describe() string { return "custom:test" }

// ---------------------------------------------------------------------
// The access-token exchange.

func TestSecretsExchange(t *testing.T) {
	skipWithoutAuth(t)

	t.Run("the refresh token buys an access token, and a spent one is rebought once", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		// First API call is refused, the retry succeeds.
		w := makewire()
		w.apistatus = []int{401, 200}

		client := secretsClient(w, map[string]any{
			"feature": secretsOpts(map[string]any{
				"name":     "refresh_token",
				"exchange": map[string]any{"active": true},
			}),
		})

		driveEntityOp(t, client, w)

		if 2 != len(w.token()) {
			t.Fatalf("expected the initial purchase plus one rebuy, got %d", len(w.token()))
		}
		if !strings.Contains(w.token()[0].body, "REFRESH01") {
			t.Fatalf("the refresh token is sent in the request body, got %q", w.token()[0].body)
		}
		if "manual" != w.token()[0].redirect {
			t.Fatalf("the exchange must ask for redirect manual, got %q", w.token()[0].redirect)
		}

		api := w.api()
		if 2 != len(api) {
			t.Fatalf("expected the request to be retried exactly once, got %d calls", len(api))
		}
		credentialIs(t, api[0].auth, "ACCESS01")
		credentialIs(t, api[1].auth, "ACCESS02")
	})

	t.Run("a token bought on a refusal is placed as prepare_auth places it, the secret kept", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		w := makewire()
		w.apistatus = []int{401, 200}

		client := secretsClient(w, with(cred(nil, "PASS01"), map[string]any{
			"feature": secretsOpts(map[string]any{
				"name":     "refresh_token",
				"exchange": map[string]any{"active": true},
			}),
		}))

		driveEntityOp(t, client, w)

		api := w.api()
		if 2 != len(api) {
			t.Fatalf("expected the request to be retried exactly once, got %d calls", len(api))
		}
		pairedIs(t, api[0].auth, "ACCESS01", "PASS01")
		pairedIs(t, api[1].auth, "ACCESS02", "PASS01")
	})

	// Whichever scheme the client chose, the re-placed token is what
	// prepare_auth places with it as the credential.
	t.Run("a token bought on a refusal is re-placed as prepare_auth places it for the same options", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		schemes, _ := sdk.MakeConfig()["schemes"].([]any)
		where := func(s map[string]any) string {
			auth, _ := s["auth"].(map[string]any)
			if in, _ := auth["in"].(string); "" != in {
				return in
			}
			return "header"
		}
		auths := []map[string]any{{}}
		for _, one := range schemes {
			s, _ := one.(map[string]any)
			kind, _ := s["kind"].(string)
			if "" != s["name"] && "" != fmt.Sprint(s["name"]) && !reflect.DeepEqual(s, scheme) &&
				strings.Contains(" apikey bearer basic ", " "+kind+" ") &&
				where(s) == where(schemes[0].(map[string]any)) {
				auths = append(auths, map[string]any{"scheme": s["name"]})
			}
		}
		for _, auth := range auths {
			chosen := scheme
			for _, one := range schemes {
				if s, _ := one.(map[string]any); nil != auth["scheme"] && auth["scheme"] == s["name"] {
					chosen = s
				}
			}
			w := makewire()
			w.apistatus = []int{401, 200}
			client := secretsClient(w, with(schemeCredential(chosen, nil, "PASS01"), map[string]any{
				"auth": auth,
				"feature": secretsOpts(map[string]any{
					"name":     "refresh_token",
					"exchange": map[string]any{"active": true},
				}),
			}))
			driveEntityOp(t, client, w)

			fetchdef, err := keyedTest(with(schemeCredential(chosen, "ACCESS02", "PASS01"),
				map[string]any{"auth": auth})).Prepare(map[string]any{"path": "/"})
			if err != nil {
				t.Fatalf("prepare failed: %v", err)
			}
			prepared, _ := credentialOf(fetchdef)

			api := w.api()
			if 2 != len(api) {
				t.Fatalf("auth %v: expected the request to be retried, got %d calls", auth, len(api))
			}
			if prepared != api[1].auth {
				t.Fatalf("auth %v: the re-placed token %q differs from prepare_auth's %q",
					auth, api[1].auth, prepared)
			}
		}
		fmt.Printf("secrets: re-placed %d bought token(s) in the %s as prepareAuth places one\n",
			len(auths), credin)
	})

	t.Run("a token past its expires_in is renewed before it is sent, and one in its life is not", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		exchangeClient := func(w *wire) *sdk.ProjectNameSDK {
			return secretsClient(w, map[string]any{
				"feature": secretsOpts(map[string]any{
					"name":     "refresh_token",
					"exchange": map[string]any{"active": true},
				}),
			})
		}
		direct := func(client *sdk.ProjectNameSDK, path string) {
			client.Direct(map[string]any{"path": path})
		}

		lasting := makewire()
		lasting.expires = 3600
		held := exchangeClient(lasting)
		direct(held, "/one")
		direct(held, "/two")
		if 1 != len(lasting.token()) {
			t.Fatalf("a token still in its life was rebought: %d purchases", len(lasting.token()))
		}

		w := makewire()
		w.expires = 1
		client := exchangeClient(w)
		direct(client, "/one")
		before := len(w.token())

		time.Sleep(1100 * time.Millisecond)
		direct(client, "/two")

		renewed := len(w.token()) - before
		if renewed <= 0 {
			t.Fatalf("an expired token went out instead of a new one")
		}
		for _, call := range w.token() {
			if !strings.Contains(call.body, "REFRESH01") {
				t.Fatalf("every purchase spends the refresh token, got %q", call.body)
			}
		}
		if 2 != len(w.api()) {
			t.Fatalf("the renewal waited for a refusal: %d calls", len(w.api()))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS0"+strconv.Itoa(len(w.token())))
		fmt.Printf("secrets: refresh grant renewed %d token(s) on expiry\n", renewed)
	})

	t.Run("exchange.url is the token endpoint and path is not read, and construction refuses a url that is not absolute http(s)", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		url := "https://auth.example.com/auth/token"
		w := makewire()
		client := secretsClient(w, map[string]any{
			"feature": secretsOpts(map[string]any{
				"name":     "refresh_token",
				"exchange": map[string]any{"active": true, "url": url, "path": "not/here"},
			}),
		})
		client.Direct(map[string]any{"path": "/thing"})

		if 1 != len(w.token()) || url != w.token()[0].url {
			t.Fatalf("expected one purchase at %s, got %v", url, w.token())
		}
		api := w.api()
		if 1 != len(api) || !strings.HasPrefix(api[0].url, "http://secrets.test/api/") {
			t.Fatalf("expected one API call on the base, got %v", api)
		}
		credentialIs(t, api[0].auth, "ACCESS01")

		refused := 0
		for _, bad := range []string{"auth/token", "/auth/token", "ftp://auth.example.com/token",
			"https://", "auth.example.com/token", "http://?x"} {
			_, err := keyedNew(map[string]any{
				"base":   "http://secrets.test/api",
				"system": map[string]any{"fetch": makewire().fetch},
				"feature": secretsOpts(map[string]any{
					"name":     "refresh_token",
					"exchange": map[string]any{"active": true, "url": bad},
				}),
			})
			if nil == err || !strings.Contains(err.Error(), "feature.secrets") ||
				!strings.Contains(err.Error(), "url:"+bad) {
				t.Fatalf("exchange.url %q was not refused at construction: %v", bad, err)
			}
			refused++
		}
		fmt.Printf("secrets: exchange.url bought %d token(s) at its endpoint, and construction refused %d url(s)\n",
			len(w.token()), refused)
	})

	t.Run("auth switched off buys no token at all", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		w := makewire()
		w.apistatus = []int{401}

		client := secretsClient(w, map[string]any{
			"auth": map[string]any{"active": false},
			"feature": secretsOpts(map[string]any{
				"name":     "refresh_token",
				"exchange": map[string]any{"active": true},
			}),
		})

		driveEntityOp(t, client, w)

		if 0 != len(w.token()) {
			t.Fatalf("auth off suppressed the credential but the refresh "+
				"token was still POSTed to the exchange endpoint (%d calls)",
				len(w.token()))
		}
		if call := w.api()[0]; call.has {
			t.Fatalf("no credential may be sent when auth is suppressed, got %q", call.auth)
		}
	})

	t.Run("test mode buys nothing and needs no token endpoint", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		w := makewire()
		client := withSecrets(func(extend bool) *sdk.ProjectNameSDK {
			opts := map[string]any{
				"system": map[string]any{"fetch": w.fetch},
				"feature": secretsOpts(map[string]any{
					"name":     "refresh_token",
					"exchange": map[string]any{"active": true},
				}),
			}
			if extend {
				opts["extend"] = []any{feat.NewSecretsFeature()}
			}
			return keyedTest(opts)
		})

		driveEntityOpUntil(t, client, "resolved the fake token", func() bool {
			return "" != secretsFeatureOf(client).Credential()
		})

		if 0 != len(w.calls) {
			t.Fatalf("test mode must not do IO, saw %d calls", len(w.calls))
		}
		// A deterministic placeholder, so offline suites need no
		// configuration.
		if v := secretsFeatureOf(client).Credential(); "test-access_token" != v {
			t.Fatalf("expected the fake test token, got %q", v)
		}
	})
}


// The exchange with NO system.fetch: the raw fallback transport carries
// the purchase, and the body is MARSHALLED - a refresh token full of
// JSON-hostile characters must arrive as that literal value. End to end
// over real HTTP (httptest), token purchase and API call alike.
func TestSecretsExchangeRawFetch(t *testing.T) {
	skipWithoutAuth(t)
	tricky := "re\"fresh\\to\nken"

	var mu sync.Mutex
	gotrefresh := ""
	gotauth := ""

	srv := httptest.NewServer(http.HandlerFunc(func(res http.ResponseWriter, req *http.Request) {
		if strings.HasSuffix(req.URL.Path, "/auth/token") {
			var body map[string]any
			json.NewDecoder(req.Body).Decode(&body)
			mu.Lock()
			gotrefresh, _ = body["refresh_token"].(string)
			mu.Unlock()
			res.Header().Set("content-type", "application/json")
			res.Write([]byte(`{"access_token": "RAWTOK01"}`))
			return
		}
		mu.Lock()
		gotauth, _ = placed(req.URL.RequestURI(), wireheaders(req))
		mu.Unlock()
		res.Header().Set("content-type", "application/json")
		res.Write([]byte(`{}`))
	}))
	defer srv.Close()

	// No system.fetch anywhere: the API call takes the SDK's default
	// transport and the token purchase takes the feature's raw fallback.
	client := withSecrets(func(extend bool) *sdk.ProjectNameSDK {
		opts := map[string]any{
			"base": srv.URL + "/api",
			"refresh": tricky,
			"feature": map[string]any{"secrets": map[string]any{
				"active":   true,
				"name":     "refresh_token",
				"exchange": map[string]any{"active": true},
			}},
		}
		if extend {
			opts["extend"] = []any{feat.NewSecretsFeature()}
		}
		client, err := keyedNew(opts)
		if err != nil {
			panic(err)
		}
		return client
	})

	driveEntityOpUntil(t, client, "reached the httptest server", func() bool {
		mu.Lock()
		defer mu.Unlock()
		return "" != gotauth
	})

	mu.Lock()
	defer mu.Unlock()
	if tricky != gotrefresh {
		t.Fatalf("the refresh token must arrive as its literal value "+
			"(marshalled, not concatenated): want %q got %q", tricky, gotrefresh)
	}
	credentialIs(t, gotauth, "RAWTOK01")
}

// Real listeners and the raw fallback transport: a stub follows nothing.
// redirectOrigins holds the real listeners: the origin answers the exchange
// as `status` and `location` say and records what else it gets.
type redirectOrigins struct {
	mu        sync.Mutex
	elsewhere []string
	followed  []string
	exchanged int
	status    int
	location  string
	origin    string
	base      string
	away      string
}

func withOrigins(run func(o *redirectOrigins)) {
	o := &redirectOrigins{}

	other := httptest.NewServer(http.HandlerFunc(func(res http.ResponseWriter, req *http.Request) {
		body, _ := io.ReadAll(req.Body)
		o.mu.Lock()
		o.elsewhere = append(o.elsewhere, req.Method+" "+req.URL.Path+" "+string(body))
		o.mu.Unlock()
		res.Header().Set("content-type", "application/json")
		res.Write([]byte(`{"access_token":"ELSEWHERE01"}`))
	}))
	defer other.Close()

	origin := httptest.NewServer(http.HandlerFunc(func(res http.ResponseWriter, req *http.Request) {
		body, _ := io.ReadAll(req.Body)
		o.mu.Lock()
		defer o.mu.Unlock()
		if "/api/auth/token" == req.URL.Path && "" == req.URL.RawQuery {
			o.exchanged++
			res.Header().Set("location", o.location)
			res.WriteHeader(o.status)
			return
		}
		o.followed = append(o.followed,
			strings.TrimSpace(req.Method+" "+req.URL.RequestURI()+" "+string(body)))
		res.Header().Set("content-type", "application/json")
		res.Write([]byte(`{"access_token":"MOVED01"}`))
	}))
	defer origin.Close()

	o.origin = origin.URL
	o.base = origin.URL + "/api"
	o.away = other.URL + "/api/auth/token"

	run(o)
}

func (o *redirectOrigins) answer(status int, location string) {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.status = status
	o.location = location
	o.followed = []string{}
	o.exchanged = 0
}

func redirectClient(o *redirectOrigins, extra map[string]any) *sdk.ProjectNameSDK {
	exchange := map[string]any{"active": true}
	for k, v := range extra {
		exchange[k] = v
	}
	return withSecrets(func(extend bool) *sdk.ProjectNameSDK {
		opts := map[string]any{
			"base":    o.base,
			"refresh": "REFRESH01",
			"feature": map[string]any{"secrets": map[string]any{
				"active":   true,
				"name":     "refresh_token",
				"exchange": exchange,
			}},
		}
		if extend {
			opts["extend"] = []any{feat.NewSecretsFeature()}
		}
		client, err := keyedNew(opts)
		if err != nil {
			panic(err)
		}
		return client
	})
}

func TestSecretsExchangeRedirectRefused(t *testing.T) {
	skipWithoutAuth(t)

	t.Run("a redirect answering the exchange is a failure, and nothing follows it", func(t *testing.T) {
		entity, opname := routableOp(t)

		withOrigins(func(o *redirectOrigins) {
			answers := []struct {
				status   int
				location string
			}{{307, o.away}, {308, o.away}, {302, o.away}, {307, "/api/moved/token"}}

			allowed := []string{}
			refused := 0

			for _, a := range answers {
				o.answer(a.status, a.location)

				message := fmt.Sprint(callNamedOp(redirectClient(o, nil), entity, opname))
				if strings.Contains(message, "token exchange failed: "+
					strconv.Itoa(a.status)+" from "+o.base+"/auth/token") {
					refused++
				} else {
					allowed = append(allowed, fmt.Sprintf("%d to %s: %s", a.status, a.location, message))
				}
			}

			o.mu.Lock()
			defer o.mu.Unlock()
			fmt.Printf("secrets: exchange refused %d redirect(s), %d followed\n",
				refused, len(o.elsewhere)+len(o.followed))

			if 0 != len(o.elsewhere) {
				t.Errorf("the exchange reached another origin: %v", o.elsewhere)
			}
			if 0 != len(o.followed) {
				t.Errorf("a request followed a refused exchange: %v", o.followed)
			}
			if 0 != len(allowed) {
				t.Errorf("a redirect was not a failed exchange: %v", allowed)
			}
			if len(answers) != refused {
				t.Errorf("expected %d refused exchanges, got %d", len(answers), refused)
			}
		})
	})

	t.Run("with the option, a redirect on the exchange's own origin is followed, and no other", func(t *testing.T) {
		entity, opname := routableOp(t)

		withOrigins(func(o *redirectOrigins) {
			sent := ` {"refresh_token":"REFRESH01"}`
			// Each case: the status, the Location, and the path the exchange is
			// asked again at, or "" where the redirect is refused.
			cases := []struct {
				status   int
				location string
				path     string
			}{
				{307, "/api/moved/token", "/api/moved/token"},
				{308, o.origin + "/api/moved/token", "/api/moved/token"},
				// A Location of a query alone keeps the path that answered.
				{307, "?step=2", "/api/auth/token?step=2"},
				{307, o.away, ""},
				{302, "/api/moved/token", ""},
				{307, "/api/auth/token", ""},
			}

			wrong := []string{}
			followed, refused, looped := 0, 0, 0

			for _, c := range cases {
				o.answer(c.status, c.location)

				result := callNamedOp(redirectClient(o, map[string]any{"redirect": "same-origin"}),
					entity, opname)
				message := fmt.Sprint(result)

				o.mu.Lock()
				seen := fmt.Sprintf("%d to %s: %s %v", c.status, c.location, message, o.followed)
				if "" != c.path {
					if nil == result && 2 == len(o.followed) && "POST "+c.path+sent == o.followed[0] {
						followed++
					} else {
						wrong = append(wrong, seen)
					}
				} else if 0 == len(o.followed) && strings.Contains(message,
					"token exchange failed: "+strconv.Itoa(c.status)+" from "+o.base+"/auth/token") {
					refused++
				} else {
					wrong = append(wrong, seen)
				}
				if "/api/auth/token" == c.location {
					looped = o.exchanged
				}
				o.mu.Unlock()
			}

			o.mu.Lock()
			defer o.mu.Unlock()
			fmt.Printf("secrets: exchange opt-in followed %d redirect(s) on its own origin, refused %d, %d elsewhere\n",
				followed, refused, len(o.elsewhere))

			if 0 != len(o.elsewhere) {
				t.Errorf("the exchange reached another origin: %v", o.elsewhere)
			}
			if 0 != len(wrong) {
				t.Errorf("unexpected outcomes: %v", wrong)
			}
			if 3 != followed {
				t.Errorf("expected 3 followed, got %d", followed)
			}
			if 3 != refused {
				t.Errorf("expected 3 refused, got %d", refused)
			}
			if 6 != looped {
				t.Errorf("expected the exchange asked 6 times, got %d", looped)
			}
		})
	})
}

// callNamedOp drives one operation and returns its error result.
func callNamedOp(client *sdk.ProjectNameSDK, entity string, opname string) any {
	accessor := reflect.ValueOf(client).MethodByName(exported(entity))
	ent := accessor.Call([]reflect.Value{reflect.Zero(accessor.Type().In(0))})[0]
	op := ent.MethodByName(opname)
	in := make([]reflect.Value, op.Type().NumIn())
	for i := range in {
		in[i] = reflect.Zero(op.Type().In(i))
	}
	out := op.Call(in)
	return out[len(out)-1].Interface()
}

// With `cache: false`, a provider that answered once and then reports a
// MISS (a revoked secret) must RETRACT the credential the feature wrote -
// prepareAuth must stop transmitting it.
func TestSecretsUncachedMissRetracts(t *testing.T) {
	skipWithoutAuth(t)
	var mu sync.Mutex
	have := true

	w := makewire()
	client := secretsClient(w, map[string]any{
		"feature": map[string]any{"secrets": map[string]any{
			"active": true,
			"cache":  false,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) {
						mu.Lock()
						defer mu.Unlock()
						if have {
							return "REVOCABLE01", true, nil
						}
						return "", false, nil
					},
				},
			},
		}},
	})

	driveEntityOp(t, client, w)
	credentialIs(t, w.api()[0].auth, "REVOCABLE01")

	mu.Lock()
	have = false
	mu.Unlock()

	driveEntityOp(t, client, w)
	last := w.api()[len(w.api())-1]
	if last.has && "" != last.auth {
		t.Fatalf("after the chain reports a miss, the retracted credential "+
			"must not go out; the wire saw %q", last.auth)
	}
}

// The RAW paths - Direct and Graphql - run no feature hooks at all, so
// for them the transport seam is the ONLY place resolution can happen.
// This is the pin that Direct gets the chain credential (and the same
// fail-closed refusal) without any entity pipeline involved.
func TestSecretsDirectPath(t *testing.T) {
	skipWithoutAuth(t)
	os.Setenv(credenv, "DIRECTKEY01")
	defer os.Unsetenv(credenv)

	w := makewire()
	client := secretsClient(w, map[string]any{
		"allow":   map[string]any{"op": []any{"direct"}},
		"feature": secretsOpts(nil),
	})

	res, err := client.Direct(map[string]any{"path": "/direct-probe"})
	if nil != err {
		t.Fatalf("direct failed: %v", err)
	}
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("direct refused: %v", res["err"])
	}
	if 1 != len(w.api()) {
		t.Fatalf("expected one direct call on the wire, got %d", len(w.api()))
	}
	credentialIs(t, w.api()[0].auth, "DIRECTKEY01")

	// And fail-closed holds for raw access too: a broken chain refuses
	// the Direct call before anything reaches the wire.
	broken := secretsClient(makewire(), map[string]any{
		"allow": map[string]any{"op": []any{"direct"}},
		"feature": map[string]any{"secrets": map[string]any{
			"active": true,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) {
						return "", false, fmt.Errorf("vault unreachable")
					},
				},
			},
		}},
	})
	res, err = broken.Direct(map[string]any{"path": "/direct-probe"})
	if nil != err {
		t.Fatalf("direct must report the refusal in-band: %v", err)
	}
	if ok, _ := res["ok"].(bool); ok {
		t.Fatal("a broken chain must refuse the raw path fail-closed")
	}
}

// heldBody is an answer's body that counts the times it is let go.
type heldBody struct {
	mu       sync.Mutex
	released int
}

func (b *heldBody) Read([]byte) (int, error) { return 0, io.EOF }

func (b *heldBody) Close() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.released++
	return nil
}

func (b *heldBody) count() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.released
}

// An answer the exchange or its retry does not hand on is let go once: a
// refusal retried, a purchase refused, a hop followed, an answer beside an
// error. One handed on, or read for its token, is not.
func TestSecretsExchangeLetsGo(t *testing.T) {
	skipWithoutAuth(t)
	os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
	defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

	held := func(fetch func(string, map[string]any) (map[string]any, error),
		exchange map[string]any) []string {
		names := []string{}
		bodies := []*heldBody{}
		counting := func(url string, fetchdef map[string]any) (map[string]any, error) {
			res, err := fetch(url, fetchdef)
			if nil != res {
				body := &heldBody{}
				res["body"] = body
				names = append(names, fmt.Sprint(res["status"])+" "+
					strings.SplitN(strings.TrimPrefix(url, "http://secrets.test/api"), "?", 2)[0])
				bodies = append(bodies, body)
			}
			return res, err
		}
		client := secretsClient(makewire(), map[string]any{
			"allow":  map[string]any{"op": []any{"direct"}},
			"system": map[string]any{"fetch": counting},
			"feature": secretsOpts(map[string]any{
				"name":     "refresh_token",
				"exchange": exchange,
			}),
		})
		client.Direct(map[string]any{"path": "/thing"})
		out := []string{}
		for i, name := range names {
			out = append(out, name+": "+strconv.Itoa(bodies[i].count()))
		}
		return out
	}

	retried := makewire()
	retried.apistatus = []int{401, 200}

	refused := makewire()
	refused.apistatus = []int{401}
	refused.tokenok = 1

	moved := makewire()
	movedfetch := func(url string, fetchdef map[string]any) (map[string]any, error) {
		if strings.HasSuffix(url, "/auth/token") {
			return map[string]any{"status": 307, "statusText": "Temporary Redirect",
				"headers": map[string]any{"location": "/api/moved/token"}}, nil
		}
		return moved.fetch(strings.Replace(url, "/moved/token", "/auth/token", 1), fetchdef)
	}

	beside := makewire()
	besidefetch := func(url string, fetchdef map[string]any) (map[string]any, error) {
		res, err := beside.fetch(url, fetchdef)
		if strings.HasSuffix(url, "/auth/token") {
			return res, errors.New("read: connection reset by peer")
		}
		return res, err
	}

	got := map[string][]string{
		"retried": held(retried.fetch, map[string]any{"active": true}),
		"refused": held(refused.fetch, map[string]any{"active": true}),
		"moved":   held(movedfetch, map[string]any{"active": true, "redirect": "same-origin"}),
		"beside":  held(besidefetch, map[string]any{"active": true}),
	}
	want := map[string][]string{
		"retried": {"200 /auth/token: 0", "401 /thing: 1", "200 /auth/token: 0", "200 /thing: 0"},
		"refused": {"200 /auth/token: 0", "401 /thing: 0", "500 /auth/token: 1"},
		"moved":   {"307 /auth/token: 1", "200 /moved/token: 0", "200 /thing: 0"},
		"beside":  {"200 /auth/token: 1"},
	}
	if !reflect.DeepEqual(want, got) {
		t.Fatalf("the answers were let go %v time(s), not %v", got, want)
	}
}

func TestSecretsMalformedProviderEntry(t *testing.T) {
	skipWithoutAuth(t)
	// A kind NAME where a provider or spec belongs.
	malformed := []any{"hashicorp"}
	const notaprovider = "not a provider or a provider spec"

	workingchain := func(value string) map[string]any {
		return map[string]any{"secrets": map[string]any{
			"active": true,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) {
						if credid == name {
							return value, true, nil
						}
						return "", false, nil
					},
				},
			},
		}}
	}
	malformedchain := map[string]any{"secrets": map[string]any{
		"active":    true,
		"providers": malformed,
	}}

	t.Run("fails the entity op and nothing reaches the wire", func(t *testing.T) {
		// CONTROL FIRST, so the zero below is known to be observable at all.
		control := makewire()
		ok := secretsClient(control, map[string]any{"feature": workingchain("INITKEY01")})
		driveEntityOp(t, ok, control)
		if 1 != len(control.api()) {
			t.Fatalf("the control operation did not reach system.fetch exactly once,"+
				" so this test cannot observe a request going out at all: got %d",
				len(control.api()))
		}
		credentialIs(t, control.api()[0].auth, "INITKEY01")

		// THE RULE.
		w := makewire()
		client := secretsClient(w, map[string]any{"feature": malformedchain})

		// The feature must still be INSTALLED: a construction failure that
		// silently uninstalled it would be the same fail-open by another
		// route, with nothing downstream gating anything.
		if nil == secretsFeatureOf(client) {
			t.Fatal("the secrets feature must stay installed on a construction failure")
		}

		// Every op the control leg could have taken: the gate sits at the
		// transport, so an op that never reached it proves nothing either way.
		driveEntityOpUntil(t, client, "was driven", func() bool { return true })

		if 0 != len(w.api()) {
			t.Fatalf("a malformed providers entry was DROPPED and the shortened chain"+
				" sent an UNAUTHENTICATED request: %d calls went out, first %q auth=%q",
				len(w.api()), w.api()[0].url, w.api()[0].auth)
		}
	})

	t.Run("fails Direct rather than sending, with sekreto's own message", func(t *testing.T) {
		// CONTROL FIRST.
		control := makewire()
		res, err := secretsClient(control, map[string]any{
			"allow":   map[string]any{"op": []any{"direct"}},
			"feature": workingchain("INITKEY01"),
		}).Direct(map[string]any{"path": "/thing"})
		if nil != err {
			t.Fatalf("the control request failed: %v", err)
		}
		if ok, _ := res["ok"].(bool); !ok {
			t.Fatalf("the control request was refused: %v", res["err"])
		}
		if 1 != len(control.api()) {
			t.Fatalf("the control request did not reach system.fetch exactly once,"+
				" so this test cannot observe a request going out at all: got %d",
				len(control.api()))
		}
		credentialIs(t, control.api()[0].auth, "INITKEY01")

		// THE RULE. Direct runs no feature hook at all, so the ONLY thing
		// that can refuse it is the transport gate.
		w := makewire()
		out, err := secretsClient(w, map[string]any{
			"allow":   map[string]any{"op": []any{"direct"}},
			"feature": malformedchain,
		}).Direct(map[string]any{"path": "/thing"})
		if nil != err {
			t.Fatalf("direct must report the refusal in-band: %v", err)
		}

		if 0 != len(w.api()) {
			t.Fatalf("a malformed providers entry was DROPPED and the shortened chain"+
				" sent an UNAUTHENTICATED direct request: %d calls went out, first %q auth=%q",
				len(w.api()), w.api()[0].url, w.api()[0].auth)
		}
		if ok, _ := out["ok"].(bool); ok {
			t.Fatal("a chain that could not be built must refuse the raw path fail-closed")
		}
		msg := fmt.Sprint(out["err"])
		if !strings.Contains(msg, notaprovider) {
			t.Fatalf("the refusal must carry sekreto's own message (%s), got: %s",
				notaprovider, msg)
		}
	})
}

// A provider failure closes the transport gate; a later retry that
// SUCCEEDS reopens it and every waiting operation goes out with the FRESH
// credential - never the stale pre-failure header, and never nothing.
func TestSecretsGateRecovery(t *testing.T) {
	skipWithoutAuth(t)
	entity, opname := routableOp(t)

	var mu sync.Mutex
	mode := "fail"
	release := make(chan struct{})

	w := makewire()
	client := secretsClient(w, map[string]any{
		"feature": map[string]any{"secrets": map[string]any{
			"active": true,
			"cache":  false,
			"providers": []any{
				&customProvider{
					lookup: func(name string) (string, bool, error) {
						mu.Lock()
						m := mode
						mu.Unlock()
						if "fail" == m {
							return "", false, fmt.Errorf("vault unreachable")
						}
						if "slow" == m {
							<-release
						}
						return "FRESH01", true, nil
					},
				},
			},
		}},
	})

	driveNamedOp(t, client, entity, opname)
	if 0 != len(w.api()) {
		t.Fatalf("a failed resolution must keep the wire silent, saw %d calls", len(w.api()))
	}

	mu.Lock()
	mode = "slow"
	mu.Unlock()

	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			driveNamedOp(t, client, entity, opname)
		}()
	}
	go func() {
		time.Sleep(20 * time.Millisecond)
		close(release)
	}()
	wg.Wait()

	for _, call := range w.api() {
		credentialIs(t, call.auth, "FRESH01")
	}
	// BOTH, not "at least one": the claim is that a concurrent retry serves
	// every caller waiting on it, so one call reaching the wire while the
	// other is dropped is exactly the failure this guards.
	if 2 != len(w.api()) {
		t.Fatalf("recovery must let both operations out, saw %d", len(w.api()))
	}
}

// authoff is off by the config where it declares no auth, else by the
// auth.active option: either way the feature places no credential, buys no
// token and retries nothing.
func authoff() (string, map[string]any) {
	if options, _ := sdk.MakeConfig()["options"].(map[string]any); nil == atHome(options)["auth"] {
		return "config", map[string]any{}
	}
	return "option", map[string]any{"auth": map[string]any{"active": false}}
}

// The client-credentials grant: a form body, the client's own Basic
// credentials, and the token renewed on a refusal or once its life is spent.
func TestSecretsClientCredentials(t *testing.T) {
	skipWithoutAuth(t)

	const clientid = "CLIENT01"
	// Each half is form-encoded before the pair is joined: the colon, the
	// slash and the space must not reach the Basic value as they are.
	const clientsecret = "S3CR:ET/01 x"
	pair := base64.StdEncoding.EncodeToString([]byte("CLIENT01:S3CR%3AET%2F01+x"))
	const grant = "grant_type=client_credentials"

	os.Setenv(envprefix+"CLIENT_ID", clientid)
	os.Setenv(envprefix+"CLIENT_SECRET", clientsecret)
	defer os.Unsetenv(envprefix + "CLIENT_ID")
	defer os.Unsetenv(envprefix + "CLIENT_SECRET")

	bought, refusal, expiry, getonly, leaks := 0, 0, 0, 0, 0

	grantClient := func(w *wire, base string, extra map[string]any, sdkopts ...map[string]any) *sdk.ProjectNameSDK {
		exchange := map[string]any{"active": true, "grant": "client_credentials"}
		for k, v := range extra {
			exchange[k] = v
		}
		opts := with(append(sdkopts, map[string]any{"feature": secretsOpts(map[string]any{"exchange": exchange})})...)
		if nil == w {
			opts["base"] = base
			return withSecrets(func(extend bool) *sdk.ProjectNameSDK {
				if extend {
					opts["extend"] = []any{feat.NewSecretsFeature()}
				}
				client, err := keyedNew(opts)
				if err != nil {
					panic(err)
				}
				return client
			})
		}
		return secretsClient(w, opts)
	}

	direct := func(client *sdk.ProjectNameSDK, path string) map[string]any {
		res, _ := client.Direct(map[string]any{"path": path})
		return res
	}

	// Every purchase was the grant: this form body, and the client's own Basic credentials.
	granted := func(t *testing.T, w *wire, body string, basic string) {
		t.Helper()
		for _, call := range w.token() {
			if "application/x-www-form-urlencoded" != call.ctype {
				t.Fatalf("the grant is sent form-encoded, got content-type %q", call.ctype)
			}
			if "Basic "+basic != call.authz {
				t.Fatalf("the grant carries the client's Basic credentials %q, got %q", basic, call.authz)
			}
			if body != call.body {
				t.Fatalf("the grant body is %q, got %q", body, call.body)
			}
			if "manual" != call.redirect {
				t.Fatalf("the grant must ask for redirect manual, got %q", call.redirect)
			}
		}
		bought += len(w.token())
	}

	t.Run("the grant posts a form body with Basic client authentication, and the request carries the token", func(t *testing.T) {
		w := makewire()
		direct(grantClient(w, "", nil, map[string]any{"client": map[string]any{"scope": "payments:read accounts"}}), "/thing")

		if 1 != len(w.token()) {
			t.Fatalf("expected one purchase, got %d", len(w.token()))
		}
		granted(t, w, grant+"&scope=payments%3Aread+accounts", pair)
		if 1 != len(w.api()) {
			t.Fatalf("expected one API call, got %d", len(w.api()))
		}
		credentialIs(t, w.api()[0].auth, "ACCESS01")
	})

	t.Run("without a scope the body is the grant alone, and a token with a life serves the next request", func(t *testing.T) {
		w := makewire()
		w.expires = 3600
		client := grantClient(w, "", nil)
		direct(client, "/one")
		direct(client, "/two")

		if 1 != len(w.token()) {
			t.Fatalf("a token still in its life must not be rebought, got %d purchases", len(w.token()))
		}
		granted(t, w, grant, pair)
		credentialIs(t, w.api()[1].auth, "ACCESS01")
	})

	t.Run("an explicit client id and secret win over the chain", func(t *testing.T) {
		w := makewire()
		client := grantClient(w, "", nil, map[string]any{"client": map[string]any{
			"id": "EXPLICITID01", "secret": "EXPLICITSECRET01"}})
		direct(client, "/thing")

		granted(t, w, grant, base64.StdEncoding.EncodeToString([]byte("EXPLICITID01:EXPLICITSECRET01")))
		if v, _ := secretsFeatureOf(client).Sekreto().GetFrom("options", "client.id"); "EXPLICITID01" != v {
			t.Fatalf("the explicit client id is not the options store's: %q", v)
		}
	})

	t.Run("a 401 buys another token with the grant and retries the request", func(t *testing.T) {
		w := makewire()
		w.apistatus = []int{401, 200}
		res := direct(grantClient(w, "", nil), "/thing")

		if 2 != len(w.token()) {
			t.Fatalf("expected a second purchase, got %d", len(w.token()))
		}
		granted(t, w, grant, pair)
		if 2 != len(w.api()) {
			t.Fatalf("expected the request to be retried, got %d calls", len(w.api()))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS02")
		if true != res["ok"] {
			t.Fatalf("the caller sees the successful retry, got %v", res)
		}
		refusal++
	})

	t.Run("a token past its expires_in is renewed before it is sent", func(t *testing.T) {
		w := makewire()
		w.expires = 1
		client := grantClient(w, "", nil)
		direct(client, "/one")
		before := len(w.token())

		time.Sleep(1100 * time.Millisecond)
		direct(client, "/two")

		if len(w.token()) <= before {
			t.Fatalf("an expired token went out instead of a new one")
		}
		granted(t, w, grant, pair)
		if 2 != len(w.api()) {
			t.Fatalf("the renewal waited for a refusal: %d calls", len(w.api()))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS0"+strconv.Itoa(len(w.token())))
		expiry++
	})

	t.Run("no client credentials anywhere is an error, not an unauthenticated call", func(t *testing.T) {
		os.Unsetenv(envprefix + "CLIENT_SECRET")
		defer os.Setenv(envprefix+"CLIENT_SECRET", clientsecret)

		w := makewire()
		res := direct(grantClient(w, "", nil), "/thing")

		err, _ := res["err"].(error)
		if false != res["ok"] || nil == err ||
			!strings.Contains(err.Error(), "no client credentials: the provider chain has no 'client.secret'") {
			t.Fatalf("expected the missing client secret as the failure, got %v", res)
		}
		if 0 != len(w.calls) {
			t.Fatalf("a request went out without the client credentials: %d calls", len(w.calls))
		}
	})

	t.Run("a GET-only run refuses the purchase before anything is sent", func(t *testing.T) {
		t.Setenv("VOXGIG_GETONLY_GUARD", "TRUE")

		// No system.fetch: a supplied one is the caller's, and is not guarded.
		// Nothing listens on port 9, so a purchase the guard let through fails there.
		res := direct(grantClient(nil, "http://127.0.0.1:9/api", nil), "/thing")

		var se *sdk.ProjectNameError
		err, _ := res["err"].(error)
		if false != res["ok"] || !errors.As(err, &se) || "fetch_getonly_block" != se.Code ||
			!strings.Contains(se.Msg, "blocked POST /api/auth/token") {
			t.Fatalf("expected the GET-only refusal of the purchase, got %v", res)
		}
		getonly++
	})

	t.Run("the client credentials stay in the feature: options() and an error hold none of them", func(t *testing.T) {
		// Bought, refused, and the second purchase fails: the refusal is the answer.
		w := makewire()
		w.apistatus = []int{401}
		w.tokenok = 1
		client := grantClient(w, "", nil)
		failed := direct(client, "/thing")
		if 2 != len(w.token()) || false != failed["ok"] {
			t.Fatalf("expected a refusal after a failed purchase, got %v", failed)
		}

		// The first purchase fails: that error is the answer.
		broken := makewire()
		broken.tokenok = 0
		brokenres := direct(grantClient(broken, "", nil), "/thing")
		brokenerr, _ := brokenres["err"].(error)
		if nil == brokenerr || !strings.Contains(brokenerr.Error(), "token exchange failed: 500") {
			t.Fatalf("expected the failed purchase as the error, got %v", brokenres)
		}

		optsjson, _ := json.Marshal(client.Options())
		failedjson, _ := json.Marshal(failed)
		brokenjson, _ := json.Marshal(brokenres)
		rootctx := client.GetRootCtx()
		cleaned := fmt.Sprint(rootctx.Utility.Clean(rootctx,
			"id "+clientid+", secret "+clientsecret+", basic "+pair))

		surfaces := []string{string(optsjson), string(failedjson), string(brokenjson),
			brokenerr.Error(), cleaned}
		leaked := []string{}
		for _, surface := range surfaces {
			for _, held := range []string{clientid, clientsecret, pair} {
				if strings.Contains(surface, held) {
					leaked = append(leaked, surface)
					break
				}
			}
		}
		leaks += len(leaked)
		if 0 != len(leaked) {
			t.Fatalf("a client credential was carried out: %q", leaked)
		}
	})

	fmt.Printf("secrets: client credentials grant bought %d token(s), renewed %d on a refusal "+
		"and %d on expiry, refused %d under GET-only, %d leak(s)\n",
		bought, refusal, expiry, getonly, leaks)
}

func TestAuthOff(t *testing.T) {
	by, off := authoff()
	secrets := []string{"OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"}
	sent := []wirecall{}
	bought := 0

	// The credential prepare_auth places, or a header or URL holding one of the secrets.
	carries := func(call wirecall) bool {
		if call.has {
			return true
		}
		for _, secret := range secrets {
			if strings.Contains(call.url+"\n"+call.values, secret) {
				return true
			}
		}
		return false
	}

	offclient := func(w *wire, sdkopts map[string]any, fopts map[string]any) *sdk.ProjectNameSDK {
		opts := map[string]any{"feature": secretsOpts(fopts)}
		for k, v := range sdkopts {
			opts[k] = v
		}
		for k, v := range off {
			opts[k] = v
		}
		return secretsClient(w, opts)
	}

	record := func(w *wire) {
		sent = append(sent, w.api()...)
		bought += len(w.token())
	}

	t.Run("a key the chain resolves is not placed", func(t *testing.T) {
		os.Setenv(credenv, "OFFKEY01")
		defer os.Unsetenv(credenv)

		w := makewire()
		client := offclient(w, nil, nil)
		driveEntityOp(t, client, w)
		record(w)

		if carries(w.api()[0]) {
			t.Fatalf("a credential was sent with auth off: %q", w.api()[0].values)
		}
		if v := secretsFeatureOf(client).Credential(); "" != v {
			t.Fatalf("the feature resolved a credential with auth off: %q", v)
		}
	})

	t.Run("an explicit credential is not placed", func(t *testing.T) {
		w := makewire()
		client := offclient(w, testsupport.Credential("OFFKEY02"), nil)
		driveEntityOp(t, client, w)
		record(w)

		if carries(w.api()[0]) {
			t.Fatalf("a credential was sent with auth off: %q", w.api()[0].values)
		}
	})

	t.Run("a refusal buys no token and is not retried", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "OFFREFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		w := makewire()
		w.apistatus = []int{401}
		client := offclient(w, nil, map[string]any{
			"name":     "refresh_token",
			"exchange": map[string]any{"active": true},
		})
		driveEntityOp(t, client, w)
		record(w)

		if 0 != len(w.token()) {
			t.Fatalf("a token was bought with auth off (%d purchases)", len(w.token()))
		}
		if 1 != len(w.api()) {
			t.Fatalf("a refusal was retried with auth off (%d calls)", len(w.api()))
		}
		if carries(w.api()[0]) {
			t.Fatalf("a credential was sent with auth off: %q", w.api()[0].values)
		}
	})

	credentials := 0
	for _, call := range sent {
		if carries(call) {
			credentials++
		}
	}
	fmt.Printf("secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)\n",
		by, len(sent), credentials, bought)
}

// driveEntityOpCtrl drives entity operations, as driveEntityOp does, each
// with this call control.
func driveEntityOpCtrl(t *testing.T, client *sdk.ProjectNameSDK, w *wire, ctrl map[string]any) {
	t.Helper()
	entities, _ := client.GetRootCtx().Config["entity"].(map[string]any)
	clientval := reflect.ValueOf(client)
	for name := range entities {
		accessor := clientval.MethodByName(exported(name))
		if !accessor.IsValid() || 1 != accessor.Type().NumIn() {
			continue
		}
		ent := accessor.Call([]reflect.Value{reflect.Zero(accessor.Type().In(0))})[0]
		for _, opname := range []string{"List", "Load"} {
			op := ent.MethodByName(opname)
			if !op.IsValid() || 0 == op.Type().NumIn() {
				continue
			}
			in := make([]reflect.Value, op.Type().NumIn())
			for i := range in {
				in[i] = reflect.Zero(op.Type().In(i))
			}
			if last := len(in) - 1; reflect.TypeOf(ctrl).AssignableTo(op.Type().In(last)) {
				in[last] = reflect.ValueOf(ctrl)
			}
			op.Call(in)
			if 0 < len(w.api()) {
				return
			}
		}
	}
	t.Fatal("no entity operation reached the transport - nothing to assert on")
}

// A call passing its own credential header sends that value, as the auth
// step leaves it, in either case of the name: the feature neither replaces
// nor removes it, whatever the chain resolves, and its refusal buys no token.
func TestSecretsOwnHeaderKept(t *testing.T) {
	skipWithoutAuth(t)
	if "header" != credin {
		t.Skip("the credential travels in the " + credin + ", not a header")
	}
	os.Setenv(envprefix+"REFRESH_TOKEN", "OWNREFRESH01")
	defer os.Unsetenv(envprefix + "REFRESH_TOKEN")
	defer os.Unsetenv(credenv)

	kept, sent := 0, 0
	for _, spelled := range []string{credname, strings.ToUpper(credname[:1]) + credname[1:]} {
		for _, chain := range []string{"off", "empty", "resolved", "refused"} {
			os.Unsetenv(credenv)
			w := makewire()
			feature := secretsOpts(nil)
			switch chain {
			case "off":
				feature = map[string]any{"secrets": map[string]any{"active": false}}
			case "resolved":
				os.Setenv(credenv, "CHAINKEY01")
			case "refused":
				w.apistatus = []int{401}
				feature = secretsOpts(map[string]any{
					"name": "refresh_token", "exchange": map[string]any{"active": true},
				})
			}
			build := func() *sdk.ProjectNameSDK { return secretsClient(w, map[string]any{"feature": feature}) }
			if "off" == chain {
				build = func() *sdk.ProjectNameSDK {
					client, err := keyedNew(map[string]any{"base": "http://secrets.test/api",
						"system": map[string]any{"fetch": w.fetch}, "feature": feature})
					if nil != err {
						t.Fatalf("a client without the feature was refused: %v", err)
					}
					return client
				}
			}
			client := build()
			driveEntityOpCtrl(t, client, w, map[string]any{"headers": map[string]any{spelled: "OWN01"}})
			// And as an argument that the call's operation declares.
			utility := client.GetUtility()
			argument := map[string]any{"name": "own", "orig": spelled}
			ctx := utility.MakeContext(map[string]any{
				"opname":   "load",
				"point":    map[string]any{"args": map[string]any{"header": []any{argument}}},
				"reqmatch": map[string]any{"own": "OWN01"},
			}, client.GetRootCtx())
			utility.Fetcher(ctx, "http://secrets.test/api/thing",
				map[string]any{"method": "GET", "headers": map[string]any{spelled: "OWN01"}})

			if calls, bought := len(w.api()), len(w.token()); "refused" == chain && (2 != calls || 1 != bought) {
				t.Errorf("header %s: a refusal of the call's own credential was retried: "+
					"%d request(s), %d token(s)", spelled, calls, bought)
			}
			for _, call := range w.api() {
				sent++
				given := []any{}
				for name, value := range call.headers {
					if credname == strings.ToLower(name) {
						given = append(given, value)
					}
				}
				if 1 == len(given) && "OWN01" == given[0] {
					kept++
				} else {
					t.Errorf("chain %s, header %s: the call's own credential was not sent alone: %v",
						chain, spelled, given)
				}
			}
		}
	}
	fmt.Printf("secrets: the call's own header kept on %d of %d request(s)\n", kept, sent)
}

// Under a scheme that signs, the signature is the credential: the feature
// places no header of its own beside it, so the key goes out only in the
// signature's own header.
func TestSecretsSigningPlacesNoHeader(t *testing.T) {
	skipWithoutAuth(t)
	primary := schemeOf(nil)
	if "hmac" != primary["kind"] {
		t.Skip("a client of these options does not sign")
	}
	w := makewire()
	opts := testsupport.Signed(atPath(with(schemeCredential(primary, "SIGNKEY01", "SIGNSECRET01"),
		map[string]any{
			"base":    "http://secrets.test/api",
			"system":  map[string]any{"fetch": w.fetch},
			"feature": secretsOpts(nil),
		})))
	client := withSecrets(func(extend bool) *sdk.ProjectNameSDK {
		if extend {
			opts["extend"] = []any{feat.NewSecretsFeature()}
		}
		built, err := extendedClient(opts)
		if err != nil {
			t.Fatalf("a signing client was refused: %v", err)
		}
		return built
	})
	header, _ := core.ToMapAny(primary["hmac"])["header"].(string)
	header = strings.ToLower(header)

	driveEntityOp(t, client, w)

	beside := 0
	for _, call := range w.api() {
		signed := false
		for name, value := range call.headers {
			lower := strings.ToLower(name)
			if lower == header {
				signed = true
			} else if "authorization" == lower || strings.Contains(fmt.Sprint(value), "SIGNKEY01") {
				beside++
				t.Errorf("the %s header carries the key beside the signature: %v", name, value)
			}
		}
		if !signed {
			t.Fatalf("the request carries no signature in %s: %v", header, call.headers)
		}
	}
	fmt.Printf("secrets: signed %d request(s) in %s, %d credential header(s) beside it\n",
		len(w.api()), header, beside)
}

// With the feature active the auth step leaves no mark, since the credential
// is placed later, at the transport: a refusal reads as the server sent it.
func TestSecretsRefusalReadsBare(t *testing.T) {
	skipWithoutAuth(t)
	bare := "request: 401: X"
	entity, opname := routableOp(t)
	refused := func(t *testing.T, w *wire, extra map[string]any) string {
		t.Helper()
		err, _ := callNamedOp(secretsClient(w, map[string]any{"feature": secretsOpts(extra)}),
			entity, opname).(error)
		if nil == err {
			t.Fatal("a 401 did not fail the operation")
		}
		msg := err.Error()
		if !strings.HasSuffix(msg, bare) {
			t.Fatalf("expected the message to end %q, got %q", bare, msg)
		}
		return msg
	}
	resolved, purchased, none := 0, 0, 0

	t.Run("a credential the chain resolved", func(t *testing.T) {
		os.Setenv(credenv, "BAREKEY01")
		defer os.Unsetenv(credenv)
		w := makewire()
		w.apistatus = []int{401}
		refused(t, w, nil)
		credentialIs(t, w.api()[0].auth, "BAREKEY01")
		resolved++
	})

	t.Run("a token the exchange bought", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "BAREREFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")
		w := makewire()
		w.apistatus = []int{401, 401}
		refused(t, w, map[string]any{"name": "refresh_token", "exchange": map[string]any{"active": true}})
		if api := w.api(); 2 != len(w.token()) || 2 != len(api) {
			t.Fatalf("expected two purchases and two calls, got %d and %d", len(w.token()), len(api))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS02")
		purchased++
	})

	t.Run("a chain that resolves nothing", func(t *testing.T) {
		os.Unsetenv(credenv)
		w := makewire()
		w.apistatus = []int{401}
		refused(t, w, nil)
		if w.api()[0].has {
			t.Fatalf("nothing resolved, yet the %s %s went out: %q", credin, credname, w.api()[0].auth)
		}
		none++
	})

	fmt.Printf("secrets: 401 bare with a resolved credential: %d, after a purchase: %d, with none: %d\n",
		resolved, purchased, none)
}
