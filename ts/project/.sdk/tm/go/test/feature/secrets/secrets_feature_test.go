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
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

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
	setOf            = testsupport.SetOf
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

// inactive is options with the feature off, whatever the project's model says.
func inactive(opts map[string]any) map[string]any {
	return with(opts, map[string]any{
		"feature": map[string]any{"secrets": map[string]any{"active": false}},
	})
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
	// expires_in on each token, when set; tokenok refreshes succeed, the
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
	sent := map[string]any{}
	for k, v := range headers {
		sent[k] = v
	}
	w.calls = append(w.calls, wirecall{url: url, auth: auth, has: has, values: values,
		body: body, redirect: redirect, ctype: ctype, authz: authz, headers: sent})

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

// answering is this transport with a token endpoint that `answer` has the last
// word on: given the field and the value a refresh sent, it gives the fields it
// adds, or nil to refuse it.
func (w *wire) answering(answer func(field string, sent string) map[string]any) func(
	string, map[string]any) (map[string]any, error) {
	return func(url string, fetchdef map[string]any) (map[string]any, error) {
		res, err := w.fetch(url, fetchdef)
		if nil != err || !strings.HasSuffix(url, "/"+w.tokenpath) {
			return res, err
		}
		body, _ := fetchdef["body"].(string)
		var added map[string]any
		for field, sent := range refreshBody(body) {
			added = answer(field, sent)
		}
		payload := map[string]any{}
		if nil == added {
			res["status"] = 401
		} else {
			payload = with(res["json"].(func() any)().(map[string]any), added)
		}
		res["json"] = func() any { return payload }
		return res, nil
	}
}

func refreshBody(body string) map[string]string {
	sent := map[string]string{}
	json.Unmarshal([]byte(body), &sent)
	return sent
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

// driveEntityOpUntil performs entity operations until `stop` reports the state
// a test is waiting for. An operation's own outcome is not the assertion.
func driveEntityOpUntil(t *testing.T, client *sdk.ProjectNameSDK, what string, stop func() bool) {
	t.Helper()

	for _, call := range testsupport.Calls(t, client) {
		call.Run(client)
		if stop() {
			return
		}
	}

	t.Fatalf("no entity operation %s - nothing to assert on", what)
}

// routableCall is the first call that reaches the transport, for a test that
// makes one call itself, on clients of its own.
func routableCall(t *testing.T) testsupport.Call {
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

	for _, call := range testsupport.Calls(t, client) {
		before := len(w.api())
		call.Run(client)
		if before < len(w.api()) {
			return call
		}
	}

	t.Fatal("no entity operation reaches the transport - nothing to assert on")
	return testsupport.Call{}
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
		client := keyedTest(inactive(cred("OPTKEY01")))
		fetchdef, err := client.Prepare(map[string]any{"path": "/"})
		if err != nil {
			t.Fatalf("prepare failed: %v", err)
		}
		auth, _ := credentialOf(fetchdef)
		credentialIs(t, auth, "OPTKEY01")

		if nil != secretsFeatureOf(client) {
			t.Fatal("the feature is switched off: it must not be installed")
		}
	})

	t.Run("no credential option means no credential header", func(t *testing.T) {
		client := keyedTest(inactive(nil))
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
							if credid == name {
								return "CUSTOM01", true, nil
							}
							return "", false, nil
						},
					},
				},
			}},
		})

		driveEntityOp(t, client, w)
		credentialIs(t, w.api()[0].auth, "CUSTOM01")
		// Each record of the scheme, by its own id.
		if !reflect.DeepEqual(asked, slotIds(scheme)) {
			t.Fatalf("the custom provider was asked %v, want %v", asked, slotIds(scheme))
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
							if credid == name {
								return "RECOVERED01", true, nil
							}
							return "", false, nil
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
						if credid != name {
							return "", false, nil
						}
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
						if credid != name {
							return "", false, nil
						}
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

	t.Run("the refresh token refreshes an access token, and a spent one is refreshed once", func(t *testing.T) {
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
			t.Fatalf("expected the first refresh plus one more, got %d", len(w.token()))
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

	// A body that is read once goes out again only from a fresh copy; the calls
	// after it carry the renewed token either way.
	t.Run("a refused stream goes out again from a fresh copy, or not at all", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		stream := func() io.Reader { return strings.NewReader("FILE") }
		sent := func(given map[string]any) (*sdk.ProjectNameSDK, *wire, []string, any, error) {
			w := makewire()
			w.apistatus = []int{401, 200}
			bodies := []string{}
			client := secretsClient(w, map[string]any{
				"feature": secretsOpts(map[string]any{
					"name":     "refresh_token",
					"exchange": map[string]any{"active": true},
				}),
				"system": map[string]any{"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
					if !strings.HasSuffix(url, "/"+w.tokenpath) {
						text := "none"
						if body, has := fetchdef["body"]; has {
							all, err := io.ReadAll(body.(io.Reader))
							if nil != err {
								return nil, err
							}
							text = string(all)
						}
						bodies = append(bodies, text)
					}
					return w.fetch(url, fetchdef)
				}},
			})
			fetchdef, err := client.Prepare(map[string]any{"path": "/thing"})
			if nil != err {
				t.Fatal(err)
			}
			fetchdef["method"] = "PUT"
			delete(fetchdef, "body")
			for k, v := range given {
				fetchdef[k] = v
			}
			utility := client.GetUtility()
			ctx := utility.MakeContext(map[string]any{"opname": "direct"}, client.GetRootCtx())
			url, _ := fetchdef["url"].(string)
			res, err := utility.Fetcher(ctx, url, fetchdef)
			return client, w, bodies, res, err
		}

		_, w, bodies, res, err := sent(map[string]any{"body": stream(), "reopen": stream})
		if answer, _ := res.(map[string]any); nil != err || 200 != answer["status"] {
			t.Fatalf("a stream with a fresh copy: %v, %v", res, err)
		}
		if want := []string{"FILE", "FILE"}; !reflect.DeepEqual(want, bodies) || 2 != len(w.token()) {
			t.Fatalf("a stream with a fresh copy: %q, %d token(s)", bodies, len(w.token()))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS02")

		client, w, bodies, _, err := sent(map[string]any{"body": stream()})
		var failed *core.ProjectNameError
		if !errors.As(err, &failed) || "binary_source_spent" != failed.Code || !strings.Contains(failed.Msg, "(status 401)") {
			t.Fatalf("a stream without one: %v", err)
		}
		if want := []string{"FILE"}; !reflect.DeepEqual(want, bodies) || 2 != len(w.token()) {
			t.Fatalf("a stream without one: %q, %d token(s)", bodies, len(w.token()))
		}
		directOk(t, client)
		if 2 != len(w.token()) {
			t.Fatalf("the next call refreshed the token: %d", len(w.token()))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS02")

		_, _, bodies, res, err = sent(nil)
		if answer, _ := res.(map[string]any); nil != err || 200 != answer["status"] ||
			!reflect.DeepEqual([]string{"none", "none"}, bodies) {
			t.Fatalf("no body: %v, %v, %q", res, err, bodies)
		}
	})

	t.Run("a token refreshed on a refusal is placed as prepare_auth places it, the secret kept", func(t *testing.T) {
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
	t.Run("a token refreshed on a refusal is re-placed as prepare_auth places it for the same options", func(t *testing.T) {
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
		fmt.Printf("secrets: re-placed %d refreshed token(s) in the %s as prepareAuth places one\n",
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
			t.Fatalf("a token still in its life was refreshed: %d refreshes", len(lasting.token()))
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
				t.Fatalf("every refresh spends the refresh token, got %q", call.body)
			}
		}
		if 2 != len(w.api()) {
			t.Fatalf("the renewal waited for a refusal: %d calls", len(w.api()))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS0"+strconv.Itoa(len(w.token())))
		fmt.Printf("secrets: refresh grant renewed %d token(s) on expiry\n", renewed)
	})

	t.Run("a new refresh token an answer gives is the one sent next, until the store changes its own", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

		client := func(w *wire, cache bool, exchange map[string]any,
			answer func(string, string) map[string]any) *sdk.ProjectNameSDK {
			return secretsClient(w, map[string]any{
				"system": map[string]any{"fetch": w.answering(answer)},
				"feature": secretsOpts(map[string]any{
					"name":     "refresh_token",
					"cache":    cache,
					"exchange": with(exchange, map[string]any{"active": true}),
				}),
			})
		}
		next, uncached, changed, kept := 0, 0, 0, 0

		for _, cache := range []bool{true, false} {
			os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
			w := makewire()
			w.apistatus = []int{401, 200, 401, 200, 401, 200}
			// It takes each refresh token once, and answers with the next.
			takes, sent := "REFRESH01", []string{}
			rotating := client(w, cache, nil, func(_ string, token string) map[string]any {
				sent = append(sent, token)
				if takes != token {
					return nil
				}
				takes = "ROTATED0" + strconv.Itoa(len(sent))
				return map[string]any{"refresh_token": takes}
			})
			direct := func(path string) {
				t.Helper()
				if res, err := rotating.Direct(map[string]any{"path": path}); nil != err || true != res["ok"] {
					t.Fatalf("%s, cache %v: sent %v, answered %v %v", path, cache, sent, res, err)
				}
			}

			direct("/one")
			direct("/two")
			if want := []string{"REFRESH01", "ROTATED01", "ROTATED02"}; !slices.Equal(want, sent) {
				t.Fatalf("cache %v: sent %v", cache, sent)
			}
			if cache {
				next += 2
			} else {
				uncached += 2
			}

			rootctx := rotating.GetRootCtx()
			said := fmt.Sprint(rootctx.Utility.Clean(rootctx, "sent ROTATED01, then ROTATED02"))
			if strings.Contains(said, "ROTATED0") {
				t.Fatalf("the clean registry lacks a new refresh token: %s", said)
			}

			if !cache {
				takes = "REFRESH02"
				os.Setenv(envprefix+"REFRESH_TOKEN", takes)
				direct("/three")
				if "REFRESH02" != sent[3] {
					t.Fatalf("a changed store: sent %v", sent)
				}
				changed++
			}
		}

		// What each kind of request sends next, by what the answer holds.
		os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
		for _, kind := range []struct {
			request string
			answer  map[string]any
			next    string
		}{
			{"refresh", map[string]any{"refresh": "NEXT01"}, "NEXT01"},
			{"refreshToken", map[string]any{"refreshToken": "NEXT01", "refresh_token": "OTHER01"}, "NEXT01"},
			{"refreshToken", map[string]any{"refresh_token": "NEXT01"}, "NEXT01"},
			{"refresh_token", map[string]any{"refresh_token": ""}, "REFRESH01"},
			{"api_key", map[string]any{"api_key": "OTHER01", "refresh_token": "OTHER01"}, "REFRESH01"},
		} {
			w := makewire()
			w.apistatus = []int{401, 200}
			client(w, true, map[string]any{"request": kind.request},
				func(string, string) map[string]any { return kind.answer }).
				Direct(map[string]any{"path": "/thing"})
			sent := []map[string]string{}
			for _, call := range w.token() {
				sent = append(sent, refreshBody(call.body))
			}
			if want := []map[string]string{{kind.request: "REFRESH01"}, {kind.request: kind.next}}; !reflect.DeepEqual(want, sent) {
				t.Fatalf("%s answered %v: sent %v", kind.request, kind.answer, sent)
			}
			if "REFRESH01" == kind.next {
				kept++
			}
		}

		fmt.Printf("secrets: rotated refresh tokens: sent next %d of 2, with cache off %d of 2, "+
			"a changed store's %d of 1, another kind's kept %d of 2\n", next, uncached, changed, kept)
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
			t.Fatalf("expected one refresh at %s, got %v", url, w.token())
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
		fmt.Printf("secrets: exchange.url refreshed %d token(s) at its endpoint, and construction refused %d url(s)\n",
			len(w.token()), refused)
	})

	t.Run("auth switched off refreshes no token at all", func(t *testing.T) {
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

	t.Run("test mode refreshes nothing and needs no token endpoint", func(t *testing.T) {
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
// the refresh, and the body is MARSHALLED - a refresh token full of
// JSON-hostile characters must arrive as that literal value. End to end
// over real HTTP (httptest), token refresh and API call alike.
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
	// transport and the token refresh takes the feature's raw fallback.
	client := withSecrets(func(extend bool) *sdk.ProjectNameSDK {
		opts := map[string]any{
			"base":    srv.URL + "/api",
			"refresh": tricky,
			"feature": map[string]any{"secrets": map[string]any{
				"active": true,
				"name":   "refresh_token",
				// Pinned, since a scheme holding `refresh` is exchanged where its definition says.
				"exchange": map[string]any{"active": true, "url": srv.URL + "/api/auth/token"},
			}},
		}
		// The suite's scheme, which `refresh` would otherwise move the client off
		// where a set holding it comes first.
		if name, _ := scheme["name"].(string); "" != name {
			opts["auth"] = map[string]any{"scheme": name}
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
	// Pinned, since a scheme holding `refresh` is exchanged where its definition says.
	exchange := map[string]any{"active": true, "url": o.base + "/auth/token"}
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
		op := routableCall(t)

		withOrigins(func(o *redirectOrigins) {
			answers := []struct {
				status   int
				location string
			}{{307, o.away}, {308, o.away}, {302, o.away}, {307, "/api/moved/token"}}

			allowed := []string{}
			refused := 0

			for _, a := range answers {
				o.answer(a.status, a.location)

				message := fmt.Sprint(op.Run(redirectClient(o, nil)))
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
		op := routableCall(t)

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

				result := op.Run(redirectClient(o, map[string]any{"redirect": "same-origin"}))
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
						if have && credid == name {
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
// refusal retried, a refresh refused, a hop followed, an answer beside an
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
			// The project may give every client a prefix, which the paths below leave out.
			"path": map[string]any{"prefix": ""},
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

// An exchange answer json() does not read is let go once, its token taken or
// not, and a body that is data is let go to no harm.
func TestSecretsExchangeLetsGoUnread(t *testing.T) {
	skipWithoutAuth(t)
	os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
	defer os.Unsetenv(envprefix + "REFRESH_TOKEN")

	answering := func(body any, withJSON bool) *wire {
		w := makewire()
		fetch := func(url string, fetchdef map[string]any) (map[string]any, error) {
			res, err := w.fetch(url, fetchdef)
			if strings.HasSuffix(url, "/auth/token") {
				if !withJSON {
					delete(res, "json")
				}
				res["body"] = body
			}
			return res, err
		}
		secretsClient(w, map[string]any{
			"allow":  map[string]any{"op": []any{"direct"}},
			"system": map[string]any{"fetch": fetch},
			"feature": secretsOpts(map[string]any{
				"name":     "refresh_token",
				"exchange": map[string]any{"active": true},
			}),
		}).Direct(map[string]any{"path": "/thing"})
		return w
	}

	reader, read := &heldBody{}, &heldBody{}
	answering(reader, false)
	answering(read, true)
	data := answering(map[string]any{"access_token": "ACCESS01"}, false)

	if calls := data.api(); 1 != len(calls) {
		t.Fatalf("a token in a body that is data refreshed no request: %d call(s)", len(calls))
	} else {
		credentialIs(t, calls[0].auth, "ACCESS01")
	}
	got := map[string]int{"a reader": reader.count(), "read by its json": read.count()}
	want := map[string]int{"a reader": 1, "read by its json": 0}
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
		for _, call := range testsupport.Calls(t, client) {
			call.Run(client)
		}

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
	op := routableCall(t)

	var mu sync.Mutex
	mode := "fail"
	release := make(chan struct{})

	w := makewire()
	client := secretsClient(w, map[string]any{
		// A cache would answer the second operation itself.
		"feature": map[string]any{"cache": map[string]any{"active": false}, "secrets": map[string]any{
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
						if credid != name {
							return "", false, nil
						}
						return "FRESH01", true, nil
					},
				},
			},
		}},
	})

	op.Run(client)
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
			op.Run(client)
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
// auth.active option: either way the feature places no credential, refreshes no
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

	refreshed, refusal, expiry, getonly, leaks := 0, 0, 0, 0, 0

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

	// Every refresh was the grant: this form body, and the client's own Basic credentials.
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
		refreshed += len(w.token())
	}

	t.Run("the grant posts a form body with Basic client authentication, and the request carries the token", func(t *testing.T) {
		w := makewire()
		direct(grantClient(w, "", nil, map[string]any{"client": map[string]any{"scope": "payments:read accounts"}}), "/thing")

		if 1 != len(w.token()) {
			t.Fatalf("expected one refresh, got %d", len(w.token()))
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
			t.Fatalf("a token still in its life must not be refreshed, got %d refreshes", len(w.token()))
		}
		granted(t, w, grant, pair)
		credentialIs(t, w.api()[1].auth, "ACCESS01")
	})

	t.Run("an explicit client id and secret win over the chain", func(t *testing.T) {
		explicit := map[string]any{"client": map[string]any{"id": "EXPLICITID01", "secret": "EXPLICITSECRET01"}}
		// The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
		var exchange map[string]any
		for _, s := range schemesOf(setOf(atPath(with(explicit, map[string]any{"base": "http://secrets.test/api"})))) {
			if nil != s["exchange"] {
				exchange = core.ToMapAny(s["exchange"])
				break
			}
		}
		w := makewire()
		w.tokenpath = tokenPath(exchange)
		client := grantClient(w, "", nil, explicit)
		res := direct(client, "/thing")

		if true != res["ok"] {
			t.Fatalf("expected the call to succeed, got %v", res)
		}
		if 1 != len(w.token()) {
			t.Fatalf("expected one refresh, got %d", len(w.token()))
		}
		if url, _ := exchange["url"].(string); "" != url && url != w.token()[0].url {
			t.Fatalf("expected the refresh at the declared exchange %q, got %q", url, w.token()[0].url)
		}
		scope := ""
		if declared, _ := exchange["scope"].(string); "" != declared {
			scope = "&scope=" + formPart(declared)
		}
		granted(t, w, grant+scope, base64.StdEncoding.EncodeToString([]byte("EXPLICITID01:EXPLICITSECRET01")))
		if v, _ := secretsFeatureOf(client).Sekreto().GetFrom("options", "client.id"); "EXPLICITID01" != v {
			t.Fatalf("the explicit client id is not the options store's: %q", v)
		}
	})

	t.Run("a 401 refreshes the token with the grant and retries the request", func(t *testing.T) {
		w := makewire()
		w.apistatus = []int{401, 200}
		res := direct(grantClient(w, "", nil), "/thing")

		if 2 != len(w.token()) {
			t.Fatalf("expected a second refresh, got %d", len(w.token()))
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

	t.Run("a GET-only run refuses the refresh before anything is sent", func(t *testing.T) {
		t.Setenv("VOXGIG_GETONLY_GUARD", "TRUE")

		// No system.fetch: a supplied one is the caller's, and is not guarded.
		// Nothing listens on port 9, so a refresh the guard let through fails there.
		res := direct(grantClient(nil, "http://127.0.0.1:9/api", nil), "/thing")

		var se *sdk.ProjectNameError
		err, _ := res["err"].(error)
		if false != res["ok"] || !errors.As(err, &se) || "fetch_getonly_block" != se.Code ||
			!strings.Contains(se.Msg, "blocked POST /api/auth/token") {
			t.Fatalf("expected the GET-only refusal of the refresh, got %v", res)
		}
		getonly++
	})

	t.Run("the client credentials stay in the feature: options() and an error hold none of them", func(t *testing.T) {
		// Refreshed, refused, and the second refresh fails: the refusal is the answer.
		w := makewire()
		w.apistatus = []int{401}
		w.tokenok = 1
		client := grantClient(w, "", nil)
		failed := direct(client, "/thing")
		if 2 != len(w.token()) || false != failed["ok"] {
			t.Fatalf("expected a refusal after a failed refresh, got %v", failed)
		}

		// The first refresh fails: that error is the answer.
		broken := makewire()
		broken.tokenok = 0
		brokenres := direct(grantClient(broken, "", nil), "/thing")
		brokenerr, _ := brokenres["err"].(error)
		if nil == brokenerr || !strings.Contains(brokenerr.Error(), "token exchange failed: 500") {
			t.Fatalf("expected the failed refresh as the error, got %v", brokenres)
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

	fmt.Printf("secrets: client credentials grant refreshed %d token(s), renewed %d on a refusal "+
		"and %d on expiry, refused %d under GET-only, %d leak(s)\n",
		refreshed, refusal, expiry, getonly, leaks)
}

func TestAuthOff(t *testing.T) {
	by, off := authoff()
	secrets := []string{"OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"}
	sent := []wirecall{}
	refreshed := 0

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
		refreshed += len(w.token())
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

	t.Run("a refusal refreshes no token and is not retried", func(t *testing.T) {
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
			t.Fatalf("a token was refreshed with auth off (%d refreshes)", len(w.token()))
		}
		if 1 != len(w.api()) {
			t.Fatalf("a refusal was retried with auth off (%d calls)", len(w.api()))
		}
		if carries(w.api()[0]) {
			t.Fatalf("a credential was sent with auth off: %q", w.api()[0].values)
		}
	})

	// The secret is named as with auth on, by the scheme's credential option, or
	// not at all where the API declares no scheme: either way the client is built.
	unnamed := 0
	t.Run("an unnamed exchange builds a client that sends no credential", func(t *testing.T) {
		for _, c := range []struct {
			sdkopts  map[string]any
			exchange map[string]any
		}{
			{map[string]any{"refresh": "OFFREFRESH01"}, map[string]any{"active": true}},
			{map[string]any{"client": map[string]any{"id": "OFFKEY01", "secret": "OFFKEY02"}},
				map[string]any{"active": true, "grant": "client_credentials"}},
		} {
			w := makewire()
			w.apistatus = []int{401}
			client := offclient(w, c.sdkopts, map[string]any{"exchange": c.exchange})
			driveEntityOp(t, client, w)
			record(w)
			unnamed++

			if 0 != len(w.token()) {
				t.Fatalf("a token was refreshed with auth off (%d refreshes)", len(w.token()))
			}
			if 1 != len(w.api()) {
				t.Fatalf("a refusal was retried with auth off (%d calls)", len(w.api()))
			}
			if carries(w.api()[0]) {
				t.Fatalf("a credential was sent with auth off: %q", w.api()[0].values)
			}
		}
	})

	credentials := 0
	for _, call := range sent {
		if carries(call) {
			credentials++
		}
	}
	fmt.Printf("secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)\n",
		by, len(sent), credentials, refreshed)
	fmt.Printf("secrets: auth off with an unnamed exchange: %d client(s) built\n", unnamed)
}

// With the feature active the auth step leaves no mark, since the credential
// is placed later, at the transport: a refusal reads as the server sent it.
func TestSecretsRefusalReadsBare(t *testing.T) {
	skipWithoutAuth(t)
	bare := "request: 401: X"
	op := routableCall(t)
	refused := func(t *testing.T, w *wire, extra map[string]any) string {
		t.Helper()
		err := op.Run(secretsClient(w, map[string]any{"feature": secretsOpts(extra)}))
		if nil == err {
			t.Fatal("a 401 did not fail the operation")
		}
		msg := err.Error()
		if !strings.HasSuffix(msg, bare) {
			t.Fatalf("expected the message to end %q, got %q", bare, msg)
		}
		return msg
	}
	resolved, refreshed, none := 0, 0, 0

	t.Run("a credential the chain resolved", func(t *testing.T) {
		os.Setenv(credenv, "BAREKEY01")
		defer os.Unsetenv(credenv)
		w := makewire()
		w.apistatus = []int{401}
		refused(t, w, nil)
		credentialIs(t, w.api()[0].auth, "BAREKEY01")
		resolved++
	})

	t.Run("a token the exchange refreshed", func(t *testing.T) {
		os.Setenv(envprefix+"REFRESH_TOKEN", "BAREREFRESH01")
		defer os.Unsetenv(envprefix + "REFRESH_TOKEN")
		w := makewire()
		w.apistatus = []int{401, 401}
		refused(t, w, map[string]any{"name": "refresh_token", "exchange": map[string]any{"active": true}})
		if api := w.api(); 2 != len(w.token()) || 2 != len(api) {
			t.Fatalf("expected two refreshes and two calls, got %d and %d", len(w.token()), len(api))
		}
		credentialIs(t, w.api()[1].auth, "ACCESS02")
		refreshed++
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

	fmt.Printf("secrets: 401 bare with a resolved credential: %d, after a refresh: %d, with none: %d\n",
		resolved, refreshed, none)
}

// The values a request carries under a header name, however it is spelled.
func valuesOf(headers map[string]any, name string) []string {
	found := []string{}
	for key, value := range headers {
		if strings.EqualFold(key, name) {
			found = append(found, fmt.Sprint(value))
		}
	}
	return found
}

// A header name in lower case, and with its first letter upper case.
func spellings(name string) []string {
	lower := strings.ToLower(name)
	return []string{lower, strings.ToUpper(lower[:1]) + lower[1:]}
}

func whereOf(scheme map[string]any) string {
	if where, _ := core.ToMapAny(scheme["auth"])["in"].(string); "" != where {
		return where
	}
	return "header"
}

func nameOf(scheme map[string]any) string {
	if name, _ := core.ToMapAny(scheme["auth"])["name"].(string); "" != name {
		return name
	}
	return "Authorization"
}

// The options that set a value under a scheme's name for every call: a header
// or a cookie, in each spelling of the header, or a parameter's default.
func ways(scheme map[string]any, value string) []map[string]any {
	name := nameOf(scheme)
	switch whereOf(scheme) {
	case "query":
		return []map[string]any{{"params": map[string]any{name: value}}}
	case "cookie":
		name, value = "cookie", "theme=dark; "+name+"="+value
	}
	out := []map[string]any{}
	for _, header := range spellings(name) {
		out = append(out, map[string]any{"headers": map[string]any{header: value}})
	}
	return out
}

// A value that went out as a credential is one the cleaned copies mask.
func registered(client *sdk.ProjectNameSDK, value string) bool {
	cleaned := client.GetUtility().Clean(client.GetRootCtx(), map[string]any{"probe": value})
	return !strings.Contains(fmt.Sprint(cleaned), value)
}

// An operation that declares the scheme's name as an argument, which its match
// gives or not, through the steps it takes to its response.
func operate(t *testing.T, client *sdk.ProjectNameSDK, scheme map[string]any, match map[string]any) {
	t.Helper()
	utility := client.GetUtility()
	args := map[string]any{"params": []any{}, whereOf(scheme): []any{map[string]any{
		"name": nameOf(scheme), "orig": nameOf(scheme), "kind": whereOf(scheme)}}}
	ctx := utility.MakeContext(map[string]any{
		"opname": "load",
		"point": map[string]any{"parts": []any{"thing"}, "args": args, "params": []any{},
			"alias": map[string]any{}, "transform": map[string]any{}},
		"reqmatch": match,
	}, client.GetRootCtx())
	utility.FeatureHook(ctx, "PreSpec")
	if _, err := utility.MakeSpec(ctx); nil != err {
		t.Fatal(err)
	}
	if _, err := utility.MakeRequest(ctx); nil != err {
		t.Fatal(err)
	}
}

func TestSecretsBesideACredentialTheCallerSet(t *testing.T) {
	skipWithoutAuth(t)
	const base = "http://own.test/api"
	owned := map[string]any{"auth": map[string]any{"in": credin, "name": credname}}
	states := []string{"option", "empty", "key", "token"}

	// The key as the client's option with the feature off, or the feature on
	// with a chain that resolves nothing, the key, or a refresh token that gets
	// one.
	chained := func(t *testing.T, state string) map[string]any {
		t.Setenv(credenv, "")
		t.Setenv(envprefix+"REFRESH_TOKEN", "")
		os.Unsetenv(credenv)
		os.Unsetenv(envprefix + "REFRESH_TOKEN")
		switch state {
		case "option":
			return cred("HELDKEY01", "PASS01")
		case "key":
			os.Setenv(credenv, "HELDKEY01")
		case "token":
			os.Setenv(envprefix+"REFRESH_TOKEN", "REFRESH01")
			return map[string]any{"feature": secretsOpts(map[string]any{
				"name": "refresh_token", "exchange": map[string]any{"active": true}})}
		}
		return map[string]any{"feature": secretsOpts(nil)}
	}

	own, kept := 0, 0
	t.Run("what a call passes itself goes out as passed, and its refusal refreshes nothing", func(t *testing.T) {
		for _, state := range states {
			for _, way := range ways(owned, "OWN01") {
				w := makewire()
				w.apistatus = []int{401}
				client := secretsClient(w, with(chained(t, state), map[string]any{"base": base}))
				calls := []map[string]any{{"ctrl": way}, way}
				if "query" == credin {
					calls = []map[string]any{{"query": map[string]any{credname: "OWN01"}},
						{"path": "/thing?" + credname + "=OWN01"}}
				}
				for _, call := range calls {
					client.Direct(with(map[string]any{"path": "/thing"}, call))
				}
				want := 2
				// A query argument is not the call's own.
				if "query" != credin {
					want = 3
					operate(t, client, owned, map[string]any{credname: "OWN01"})
				}

				if api := w.api(); 0 != len(w.token()) || want != len(api) {
					t.Fatalf("%s: expected no refresh and %d calls, got %d and %d", state, want, len(w.token()), len(api))
				}
				for _, call := range w.api() {
					own++
					if "OWN01" != carried(call, owned) {
						t.Fatalf("%s: %v: %s %v", state, way, call.url, call.headers)
					}
					kept++
				}
			}
		}
	})

	sent, replaced := 0, 0
	t.Run("what the client sets gives way to a credential the client holds, and to nothing else", func(t *testing.T) {
		type setting struct{ way, match map[string]any }
		given := []setting{}
		for _, way := range ways(owned, "OWN01") {
			given = append(given, setting{way, nil})
		}
		// A query argument does as the client's own parameter.
		if "query" == credin {
			given = append(given, setting{nil, map[string]any{credname: "OWN01"}})
		}
		for _, auth := range []map[string]any{{}, {"auth": map[string]any{"active": false}}} {
			for _, state := range states {
				for _, one := range given {
					w := makewire()
					w.apistatus = []int{401}
					client := secretsClient(w, with(auth, chained(t, state), map[string]any{"base": base}, one.way))
					operate(t, client, owned, one.match)

					held := 0 == len(auth) && "empty" != state
					refreshes, calls := 0, 1
					if held && "token" == state {
						refreshes, calls = 2, 2
					}
					which := fmt.Sprintf("%v %s: %v", auth, state, one)
					if refreshes != len(w.token()) || calls != len(w.api()) {
						t.Fatalf("%s: expected %d refresh(s) and %d call(s), got %d and %d",
							which, refreshes, calls, len(w.token()), len(w.api()))
					}
					token, pass := "HELDKEY01", ""
					if "option" == state {
						pass = "PASS01"
					}
					for i, call := range w.api() {
						value := carried(call, owned)
						if 2 == calls {
							token = "ACCESS0" + strconv.Itoa(1+i)
						}
						switch {
						case held:
							pairedIs(t, value, token, pass)
							replaced++
						case "OWN01" != value:
							t.Fatalf("%s: %s %v", which, call.url, call.headers)
						default:
							sent++
						}
					}
					if nil != one.match && held == registered(client, "OWN01") {
						t.Fatalf("%s: registered %v", which, !held)
					}
				}
			}
		}
	})

	fmt.Printf("secrets: the call's own %s kept on %d of %d request(s)\n", credin, kept, own)
	fmt.Printf("secrets: the client's %s sent on %d request(s), replaced on %d\n", credin, sent, replaced)
}

// ---------------------------------------------------------------------
// The sets of schemes this SDK chooses between.

var sets = testsupport.Sets()

// What a request carries under one scheme of a set, where that scheme places it.
func carried(call wirecall, scheme map[string]any) string {
	name := nameOf(scheme)
	found := []string{}
	switch whereOf(scheme) {
	case "query":
		if _, query, has := strings.Cut(call.url, "?"); has {
			for _, pair := range strings.Split(query, "&") {
				key, val, _ := strings.Cut(pair, "=")
				if name == unescape(key) {
					found = append(found, unescape(val))
				}
			}
		}
	case "cookie":
		for _, piece := range strings.Split(strings.Join(valuesOf(call.headers, "cookie"), ", "), ";") {
			key, val, _ := strings.Cut(strings.TrimSpace(piece), "=")
			if name == key {
				found = append(found, val)
			}
		}
	default:
		found = valuesOf(call.headers, name)
	}
	return strings.Join(found, ", ")
}

func formed(scheme map[string]any, value string) string {
	auth, _ := scheme["auth"].(map[string]any)
	where, _ := auth["in"].(string)
	prefix, _ := auth["prefix"].(string)
	if ("" != where && "header" != where) || "" == prefix {
		return value
	}
	return prefix + " " + value
}

func envOf(id string) string {
	return envprefix + strings.ToUpper(strings.ReplaceAll(id, ".", "_"))
}

// Options holding each value at its option's path.
func holding(entries ...[2]string) map[string]any {
	opts := map[string]any{}
	for _, entry := range entries {
		testsupport.Place(opts, core.OPTION[entry[0]].Path, entry[1])
	}
	return opts
}

func schemesOf(set map[string]any) []map[string]any {
	return core.SetSchemes(set)
}

func findSet(match func(set map[string]any, schemes []map[string]any) bool) map[string]any {
	for _, set := range sets {
		if match(set, schemesOf(set)) {
			return set
		}
	}
	return nil
}

func slotOf(scheme map[string]any, slot string) string {
	id, _ := core.ToMapAny(scheme["slot"])[slot].(string)
	return id
}

// A live client of a set, wired to the recording transport.
func setClient(t *testing.T, w *wire, set map[string]any, more ...map[string]any) *sdk.ProjectNameSDK {
	t.Helper()
	opts := with(append([]map[string]any{{
		"base":   "http://secrets.test/api",
		"system": map[string]any{"fetch": w.fetch},
		"auth":   map[string]any{"scheme": set["name"]},
	}}, more...)...)
	client, err := extendedClient(atPath(opts))
	if nil != err {
		t.Fatalf("%v: the client could not be built: %v", set["name"], err)
	}
	return client
}

func directOk(t *testing.T, client *sdk.ProjectNameSDK) {
	t.Helper()
	res, err := client.Direct(map[string]any{"path": "/thing"})
	if nil != err || true != res["ok"] {
		t.Fatalf("direct failed: %v %v", err, res)
	}
}

// The token endpoint a scheme's declared exchange names, as the wire matches it.
func tokenPath(exchange map[string]any) string {
	url, _ := exchange["url"].(string)
	if "" == url {
		return "auth/token"
	}
	parsed, err := neturl.Parse(url)
	if nil != err {
		return "auth/token"
	}
	return strings.TrimLeft(parsed.Path, "/")
}

// A value as the form codec encodes it, as the grant body carries it.
func formPart(value string) string {
	return strings.NewReplacer("%2A", "*", "~", "%7E").Replace(neturl.QueryEscape(value))
}

// The kinds of scheme that send a key as given, and those that refresh a token.
var rawKinds = []string{"apikey", "bearer"}
var refreshingKinds = []string{"client", "refresh"}

func kindIn(scheme map[string]any, kinds []string) bool {
	kind, _ := scheme["kind"].(string)
	return slices.Contains(kinds, kind)
}

// Whether a set's schemes are several, and each sends a key as given.
func severalRaw(schemes []map[string]any) bool {
	return 1 < len(schemes) && !slices.ContainsFunc(schemes, func(scheme map[string]any) bool {
		return !kindIn(scheme, rawKinds)
	})
}

// Whether some of the records meet as environment names, which are then one variable.
func meetAsEnv(ids []string) bool {
	envs := map[string]bool{}
	for _, id := range ids {
		envs[envOf(id)] = true
	}
	return len(envs) < len(ids)
}

// The sets a test asks of, in declared order.
func setsWhere(match func(schemes []map[string]any) bool) []map[string]any {
	out := []map[string]any{}
	for _, set := range sets {
		if match(schemesOf(set)) {
			out = append(out, set)
		}
	}
	return out
}

func TestSecretsSets(t *testing.T) {
	skipWithoutAuth(t)

	seen := struct {
		records, several, basic, signing, first, refresh, credname int
		given, scope, again, beside, gave, alone                   int
	}{}

	t.Run("each record of a set of several schemes is asked of the chain by its own id", func(t *testing.T) {
		// Records that meet as environment names are one variable there.
		set := findSet(func(set map[string]any, schemes []map[string]any) bool {
			return severalRaw(schemes) && !meetAsEnv(testsupport.SetIds(set))
		})
		if nil == set {
			t.Skip("no set of this SDK sends several schemes that each place a key")
		}
		ids := testsupport.SetIds(set)
		for i, id := range ids {
			os.Setenv(envOf(id), "CHAINED0"+strconv.Itoa(i))
			defer os.Unsetenv(envOf(id))
		}
		w := makewire()
		client := setClient(t, w, set, map[string]any{"feature": secretsOpts(nil)})
		directOk(t, client)
		for _, scheme := range schemesOf(set) {
			id := slotIds(scheme)[0]
			at := -1
			for i, one := range ids {
				if id == one {
					at = i
				}
			}
			if got, want := carried(w.api()[0], scheme), formed(scheme, "CHAINED0"+strconv.Itoa(at)); want != got {
				t.Errorf("%v: expected %q, got %q", scheme["name"], want, got)
			}
		}
		seen.records += len(ids)
		seen.several++
	})

	t.Run("feature.secrets.name is refused where the chosen set asks for several records", func(t *testing.T) {
		set := findSet(func(_ map[string]any, schemes []map[string]any) bool { return 1 < len(schemes) })
		if nil == set {
			t.Skip("every set of this SDK holds one scheme")
		}
		_, err := extendedClient(atPath(map[string]any{
			"test":    map[string]any{"active": true},
			"auth":    map[string]any{"scheme": set["name"]},
			"feature": secretsOpts(map[string]any{"name": "zzname"}),
		}))
		var se *sdk.ProjectNameError
		if !errors.As(err, &se) || "secrets_name" != se.Code ||
			!strings.Contains(se.Msg, "'"+fmt.Sprint(set["name"])+"'") {
			t.Fatalf("expected secrets_name naming %v, got %v", set["name"], err)
		}
	})

	t.Run("a Basic set asks the chain for its user and its password by their ids", func(t *testing.T) {
		set := findSet(func(_ map[string]any, schemes []map[string]any) bool {
			return 1 == len(schemes) && "basic" == schemes[0]["kind"]
		})
		if nil == set {
			t.Skip("no set of this SDK sends HTTP Basic alone")
		}
		scheme := schemesOf(set)[0]
		ids := slotIds(scheme)
		os.Setenv(envOf(ids[0]), "CHAINUSER01")
		os.Setenv(envOf(ids[1]), "CHAINPASS01")
		defer os.Unsetenv(envOf(ids[0]))
		defer os.Unsetenv(envOf(ids[1]))
		w := makewire()
		client := setClient(t, w, set, map[string]any{"feature": secretsOpts(nil)})
		directOk(t, client)
		want := formed(scheme, base64.StdEncoding.EncodeToString([]byte("CHAINUSER01:CHAINPASS01")))
		if got := carried(w.api()[0], scheme); want != got {
			t.Fatalf("expected %q, got %q", want, got)
		}
		seen.records += 2
		seen.basic++
	})

	t.Run("the signer asks the chain for its key by each record's id", func(t *testing.T) {
		set := findSet(func(_ map[string]any, schemes []map[string]any) bool {
			return 1 == len(schemes) && "hmac" == schemes[0]["kind"]
		})
		features := core.ToMapAny(sdk.MakeConfig()["feature"])
		if nil == set || nil == features["hmac"] {
			t.Skip("no set of this SDK signs alone with the hmac feature generated")
		}
		scheme := schemesOf(set)[0]
		id, secret := slotOf(scheme, "id"), slotOf(scheme, "secret")
		header, _ := core.ToMapAny(scheme["hmac"])["header"].(string)
		if "" == header {
			header = "authorization"
		}
		header = strings.ToLower(header)
		signed, beside := 0, 0
		signedBy := func(opts map[string]any) string {
			w := makewire()
			feature := map[string]any{"hmac": map[string]any{"active": true}}
			for k, v := range core.ToMapAny(opts["feature"]) {
				feature[k] = v
			}
			if nil != features["test"] {
				feature["test"] = map[string]any{"active": false}
			}
			client := setClient(t, w, set, opts, map[string]any{
				"test":    map[string]any{"active": true},
				"base":    "http://sign.test",
				"path":    map[string]any{"prefix": "", "suffix": ""},
				"system":  map[string]any{"fetch": w.fetch, "now": 1664932648, "nonce": "n0"},
				"feature": feature,
			})
			client.Direct(map[string]any{"path": "/thing"})
			signed += len(w.api())
			for _, call := range w.api() {
				for name, value := range call.headers {
					lower := strings.ToLower(name)
					if header != lower && ("authorization" == lower ||
						slices.ContainsFunc([]string{"SIGNID01", "SIGNSECRET01", "ACCESS"},
							func(held string) bool { return strings.Contains(fmt.Sprint(value), held) })) {
						beside++
					}
				}
			}
			if 0 == len(w.api()) {
				return ""
			}
			value, _ := w.api()[0].headers[header].(string)
			return value
		}
		given := signedBy(holding([2]string{id, "SIGNID01"}, [2]string{secret, "SIGNSECRET01"}))
		os.Setenv(envOf(id), "SIGNID01")
		os.Setenv(envOf(secret), "SIGNSECRET01")
		defer os.Unsetenv(envOf(id))
		defer os.Unsetenv(envOf(secret))
		chained := signedBy(map[string]any{"feature": secretsOpts(nil)})
		// With the exchange on, the set has no scheme to place a refreshed token:
		// it refreshes none, and its request goes out signed as before.
		exchanged := signedBy(with(holding([2]string{id, "SIGNID01"}, [2]string{secret, "SIGNSECRET01"}),
			map[string]any{"refresh": "REFRESH01", "feature": map[string]any{"secrets": map[string]any{
				"active": true, "exchange": map[string]any{"active": true}}}}))
		if "" == given {
			t.Fatal("the signer signed nothing with its key given")
		}
		if chained != given {
			t.Fatalf("expected the chain's key to sign as the given key does: %q, got %q", given, chained)
		}
		if exchanged != given {
			t.Fatalf("with the exchange on, the signing set did not sign as without it: %q, got %q", given, exchanged)
		}
		if 3 != signed || 0 != beside {
			t.Fatalf("expected one request of each client and no credential beside its signature, got %d and %d", signed, beside)
		}
		fmt.Printf("secrets: signed %d request(s) in %s, %d credential header(s) beside it\n", signed, header, beside)
		seen.records += 2
		seen.signing++
	})

	// As the auth step has it for the options' own credentials: what the caller
	// sets stands in for the scheme it names, and under the first set's name
	// gives way to another set the chain resolves.
	t.Run("what the caller sets goes out beside a set the chain resolves in part, and not beside another", func(t *testing.T) {
		raw := func(set map[string]any) bool {
			return !slices.ContainsFunc(schemesOf(set), func(s map[string]any) bool { return !kindIn(s, rawKinds) }) &&
				!meetAsEnv(testsupport.SetIds(set))
		}
		// Where a scheme sends, and under what name, whatever a header's case.
		named := func(scheme map[string]any) string {
			if "header" == whereOf(scheme) {
				return "header " + strings.ToLower(nameOf(scheme))
			}
			return whereOf(scheme) + " " + nameOf(scheme)
		}
		first := []map[string]any{}
		if 0 < len(sets) {
			first = slices.DeleteFunc(slices.Clone(schemesOf(sets[0])),
				func(s map[string]any) bool { return "hmac" == s["kind"] })
		}
		several, others := []map[string]any{}, []map[string]any{}
		for i, set := range sets {
			if raw(set) && 1 < len(schemesOf(set)) {
				several = append(several, set)
			}
			shares := slices.ContainsFunc(schemesOf(set), func(s map[string]any) bool {
				return slices.ContainsFunc(first, func(one map[string]any) bool { return named(one) == named(s) })
			})
			if 0 < i && raw(set) && 0 < len(first) && !shares {
				others = append(others, set)
			}
		}
		if 0 == len(several)+len(others) {
			t.Skip("no set of this SDK leaves a name for the caller to set")
		}
		send := func(set map[string]any, scheme map[string]any, way map[string]any, ids []string) wirecall {
			t.Helper()
			for _, id := range ids {
				os.Setenv(envOf(id), "CHAINED01")
				defer os.Unsetenv(envOf(id))
			}
			w := makewire()
			operate(t, setClient(t, w, set, way, map[string]any{"feature": secretsOpts(nil)}), scheme, nil)
			if 1 != len(w.api()) {
				t.Fatalf("%v: expected one request, got %d", set["name"], len(w.api()))
			}
			return w.api()[0]
		}
		stays := func(set map[string]any, scheme map[string]any, call wirecall) {
			t.Helper()
			if "CALLER01" != carried(call, scheme) {
				t.Fatalf("%v: %v: %s %v", set["name"], scheme["name"], call.url, call.headers)
			}
		}

		for _, set := range several {
			for i, scheme := range schemesOf(set) {
				rest := slices.Delete(slices.Clone(schemesOf(set)), i, i+1)
				ids := []string{}
				for _, other := range rest {
					ids = append(ids, slotIds(other)...)
				}
				for _, way := range ways(scheme, "CALLER01") {
					call := send(set, scheme, way, ids)
					stays(set, scheme, call)
					for _, other := range rest {
						if got, want := carried(call, other), formed(other, "CHAINED01"); want != got {
							t.Fatalf("%v: %v: expected %q, got %q", set["name"], other["name"], want, got)
						}
					}
					seen.beside++
				}
			}
		}
		for _, set := range others {
			for _, scheme := range first {
				for _, way := range ways(scheme, "CALLER01") {
					if call := send(set, scheme, way, testsupport.SetIds(set)); "" != carried(call, scheme) {
						t.Fatalf("%v: %v beside the set: %s %v", set["name"], way, call.url, call.headers)
					}
					seen.gave++
					stays(set, scheme, send(set, scheme, way, nil))
					seen.alone++
				}
			}
		}
	})

	t.Run("a client scheme spends the caller's token first, then refreshes with its declared exchange", func(t *testing.T) {
		set := findSet(func(_ map[string]any, schemes []map[string]any) bool {
			return 1 == len(schemes) && "client" == schemes[0]["kind"] && nil != schemes[0]["exchange"]
		})
		if nil == set {
			t.Skip("no set of this SDK sends a client credentials scheme with a declared exchange")
		}
		scheme := schemesOf(set)[0]
		exchange := core.ToMapAny(scheme["exchange"])
		w := makewire()
		w.apistatus = []int{401, 200}
		w.tokenpath = tokenPath(exchange)
		client := setClient(t, w, set,
			holding([2]string{slotOf(scheme, "token"), "CALLER01"}, [2]string{slotOf(scheme, "id"), "CLIENT01"},
				[2]string{slotOf(scheme, "secret"), "SECRET01"}),
			map[string]any{
				"base": "http://grant.test/api",
				"feature": map[string]any{"secrets": map[string]any{"active": true, "providers": []any{},
					"exchange": map[string]any{"active": true}}},
			})
		directOk(t, client)
		api := w.api()
		if 2 != len(api) {
			t.Fatalf("expected the refused request and its retry, got %d", len(api))
		}
		if got, want := carried(api[0], scheme), formed(scheme, "CALLER01"); want != got {
			t.Errorf("first: expected %q, got %q", want, got)
		}
		if got, want := carried(api[1], scheme), formed(scheme, "ACCESS01"); want != got {
			t.Errorf("retry: expected %q, got %q", want, got)
		}
		refreshed := w.token()
		if 1 != len(refreshed) {
			t.Fatalf("expected one refresh, on the refusal, got %d", len(refreshed))
		}
		if url, _ := exchange["url"].(string); "" != url && url != refreshed[0].url {
			t.Errorf("expected the refresh at %s, got %s", url, refreshed[0].url)
		}
		if !strings.HasPrefix(refreshed[0].body, "grant_type=client_credentials") {
			t.Errorf("expected a client credentials grant, got %q", refreshed[0].body)
		}
		if want := "Basic " + base64.StdEncoding.EncodeToString([]byte("CLIENT01:SECRET01")); want != refreshed[0].authz {
			t.Errorf("expected %q, got %q", want, refreshed[0].authz)
		}
		seen.first++
	})

	t.Run("a refresh scheme asks the chain for its refresh token by that record's id", func(t *testing.T) {
		set := findSet(func(_ map[string]any, schemes []map[string]any) bool {
			return 1 == len(schemes) && "refresh" == schemes[0]["kind"] && nil != schemes[0]["exchange"] &&
				"" != slotOf(schemes[0], "refresh")
		})
		if nil == set {
			t.Skip("no set of this SDK sends a refresh scheme with a declared exchange")
		}
		scheme := schemesOf(set)[0]
		exchange := core.ToMapAny(scheme["exchange"])
		field, _ := exchange["request"].(string)
		if "" == field {
			field = "refresh_token"
		}
		sent := func(call wirecall) any {
			body := map[string]any{}
			json.Unmarshal([]byte(call.body), &body)
			return body[field]
		}
		refreshnow := func() wirecall {
			w := makewire()
			w.apistatus = []int{401, 200}
			w.tokenpath = tokenPath(exchange)
			client := setClient(t, w, set, holding([2]string{slotOf(scheme, "token"), "CALLER01"}),
				map[string]any{
					"base":    "http://grant.test/api",
					"feature": secretsOpts(map[string]any{"exchange": map[string]any{"active": true}}),
				})
			directOk(t, client)
			api := w.api()
			if 2 != len(api) {
				t.Fatalf("expected the refused request and its retry, got %d", len(api))
			}
			if got, want := carried(api[0], scheme), formed(scheme, "CALLER01"); want != got {
				t.Errorf("first: expected %q, got %q", want, got)
			}
			if got, want := carried(api[1], scheme), formed(scheme, "ACCESS01"); want != got {
				t.Errorf("retry: expected %q, got %q", want, got)
			}
			refreshed := w.token()
			if 1 != len(refreshed) {
				t.Fatalf("expected one refresh, on the refusal, got %d", len(refreshed))
			}
			return refreshed[0]
		}
		tokenname := envOf(slotOf(scheme, "token"))
		refreshname := envOf(slotOf(scheme, "refresh"))
		defer os.Unsetenv(tokenname)
		defer os.Unsetenv(refreshname)
		os.Setenv(refreshname, "CHAINREFRESH01")
		os.Setenv(tokenname, "WRONGREFRESH01")
		if got := sent(refreshnow()); "CHAINREFRESH01" != got {
			t.Fatalf("expected the refresh record's token, got %v", got)
		}
		seen.refresh++

		// Where the chain holds it under the credential's name alone, as 5.1.0
		// asked for it, the exchange still finds it.
		os.Unsetenv(refreshname)
		os.Setenv(tokenname, "OLDREFRESH01")
		if got := sent(refreshnow()); "OLDREFRESH01" != got {
			t.Fatalf("expected the token under the credential's name, got %v", got)
		}
		seen.credname++
	})

	t.Run("each value given in code reaches its own scheme where two records meet as environment names", func(t *testing.T) {
		set := findSet(func(set map[string]any, schemes []map[string]any) bool {
			return severalRaw(schemes) && meetAsEnv(testsupport.SetIds(set))
		})
		if nil == set {
			t.Skip("no set of this SDK sends two keys whose records meet as environment names")
		}
		ids := testsupport.SetIds(set)
		given := [][2]string{}
		for i, id := range ids {
			given = append(given, [2]string{id, "GIVEN0" + strconv.Itoa(i)})
		}
		// The feature places what it resolved at the transport, so the request shows it.
		w := makewire()
		client := setClient(t, w, set, holding(given...), map[string]any{
			"feature": map[string]any{"secrets": map[string]any{"active": true, "providers": []any{}}},
		})
		directOk(t, client)
		for _, scheme := range schemesOf(set) {
			at := slices.Index(ids, slotIds(scheme)[0])
			if got, want := carried(w.api()[0], scheme), formed(scheme, "GIVEN0"+strconv.Itoa(at)); want != got {
				t.Errorf("%v: expected %q, got %q", scheme["name"], want, got)
			}
		}
		seen.given += len(ids)
	})

	t.Run("each client scheme asks for its token with the scope its own exchange declares", func(t *testing.T) {
		scoped := setsWhere(func(schemes []map[string]any) bool {
			if 1 != len(schemes) || "client" != schemes[0]["kind"] {
				return false
			}
			scope, _ := core.ToMapAny(schemes[0]["exchange"])["scope"].(string)
			return "" != scope
		})
		if 0 == len(scoped) {
			t.Skip("no set of this SDK sends a client scheme whose exchange declares a scope")
		}
		for _, set := range scoped {
			scheme := schemesOf(set)[0]
			exchange := core.ToMapAny(scheme["exchange"])
			w := makewire()
			w.tokenpath = tokenPath(exchange)
			client := setClient(t, w, set,
				holding([2]string{slotOf(scheme, "id"), "CLIENT01"}, [2]string{slotOf(scheme, "secret"), "SECRET01"}),
				map[string]any{
					"base": "http://grant.test/api",
					"feature": map[string]any{"secrets": map[string]any{"active": true, "providers": []any{},
						"exchange": map[string]any{"active": true}}},
				})
			directOk(t, client)
			refreshed := w.token()
			if 1 != len(refreshed) {
				t.Fatalf("%v: expected one refresh, got %d", set["name"], len(refreshed))
			}
			form, _ := neturl.ParseQuery(refreshed[0].body)
			if want, _ := exchange["scope"].(string); want != form.Get("scope") {
				t.Fatalf("%v: expected the scope %q, got %q", set["name"], want, refreshed[0].body)
			}
			seen.scope++
		}
	})

	t.Run("a set the chain resolves in part is asked again on the next request", func(t *testing.T) {
		parted := setsWhere(func(schemes []map[string]any) bool {
			return 2 == len(schemes) && slices.ContainsFunc(schemes, func(scheme map[string]any) bool {
				return kindIn(scheme, refreshingKinds) && nil != scheme["exchange"]
			}) && slices.ContainsFunc(schemes, func(scheme map[string]any) bool { return kindIn(scheme, rawKinds) })
		})
		if 0 == len(parted) {
			t.Skip("no set of this SDK sends a key beside a scheme that refreshes its token")
		}
		for _, set := range parted {
			schemes := schemesOf(set)
			refresher := schemes[slices.IndexFunc(schemes, func(s map[string]any) bool { return kindIn(s, refreshingKinds) })]
			key := schemes[slices.IndexFunc(schemes, func(s map[string]any) bool { return kindIn(s, rawKinds) })]
			keyenv := envOf(slotIds(key)[0])
			given := [][2]string{{slotOf(refresher, "refresh"), "REFRESH01"}}
			if "client" == refresher["kind"] {
				given = [][2]string{{slotOf(refresher, "id"), "CLIENT01"}, {slotOf(refresher, "secret"), "SECRET01"}}
			}
			func() {
				os.Unsetenv(keyenv)
				defer os.Unsetenv(keyenv)
				w := makewire()
				w.tokenpath = tokenPath(core.ToMapAny(refresher["exchange"]))
				client := setClient(t, w, set, holding(given...), map[string]any{
					"base":    "http://grant.test/api",
					"feature": secretsOpts(map[string]any{"exchange": map[string]any{"active": true}}),
				})

				first, ferr := client.Direct(map[string]any{"path": "/one"})
				os.Setenv(keyenv, "LATEKEY01")
				second, serr := client.Direct(map[string]any{"path": "/two"})

				if nil != ferr || true != first["ok"] {
					t.Fatalf("%v: %v %v", set["name"], ferr, first)
				}
				if nil != serr || true != second["ok"] {
					t.Fatalf("%v: %v %v", set["name"], serr, second)
				}
				api := w.api()
				if 2 != len(api) {
					t.Fatalf("%v: expected two requests, got %d", set["name"], len(api))
				}
				if got := carried(api[0], key); "" != got {
					t.Errorf("%v: expected no key on the first request, got %q", set["name"], got)
				}
				if got, want := carried(api[1], key), formed(key, "LATEKEY01"); want != got {
					t.Errorf("%v: the second request: expected %q, got %q", set["name"], want, got)
				}
				if got, want := carried(api[1], refresher), formed(refresher, "ACCESS01"); want != got {
					t.Errorf("%v: expected %q, got %q", set["name"], want, got)
				}
			}()
			seen.again++
		}
	})

	fmt.Printf("secrets: sets asked the chain for %d record(s) of %d set(s) of several schemes, "+
		"%d Basic set(s) and %d signing set(s), and spent the caller's token first in %d client set(s)\n",
		seen.records, seen.several, seen.basic, seen.signing, seen.first)
	fmt.Printf("secrets: refresh sets asked the chain for the refresh token by its own id in %d set(s), "+
		"and by the credential's name where that held none in %d\n", seen.refresh, seen.credname)
	fmt.Printf("secrets: %d value(s) given in code reached their own scheme, %d token request(s) carried "+
		"their scheme's scope, and %d set(s) resolved in part were asked again\n", seen.given, seen.scope, seen.again)
	fmt.Printf("secrets: the caller's credential went out beside %d set(s) resolved in part, gave way to "+
		"%d other set(s), and went out for %d that resolved none\n", seen.beside, seen.gave, seen.alone)
}
