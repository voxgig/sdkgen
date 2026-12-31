package sdktest

import (
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	sdk "GOMODULE"
	"GOMODULE/core"

	vs "github.com/voxgig/struct"
)

var pendingSections = map[string]bool{
	"fetcher": true, "makeFetchDef": true, "makeResult": true,
	"featureAdd": true, "featureHook": true, "featureInit": true,
}

func TestPrimaryUtility(t *testing.T) {
	client := sdk.TestSDK(nil, nil)
	utility := client.GetUtility()

	// The corpus, through the vendored omni runner (see
	// omniresolver_test.go). Subjects receive omni's native argument list:
	// a ctx entry arrives as args[0], a MAP - omniCtx builds the typed
	// context a generated utility takes, and omniSyncCtx writes the
	// observable ctx state back for `match: {ctx: ...}` assertions.
	runner := MakeRunner(TEST_JSON_FILE, client)
	run, err := runner("primary", nil)
	if err != nil {
		t.Fatalf("Failed to make the corpus runner: %v", err)
	}
	primary := run.Spec
	if primary == nil {
		t.Fatal("primary section not found in test.json")
	}
	translatedCorpus(primary)

	runsection := func(t *testing.T, name string, subject any) {
		t.Helper()
		section, _ := primary[name].(map[string]any)
		if section == nil {
			t.Fatalf("test corpus section %q missing - check the name against .sdk/test/primary/", name)
		}
		basic, _ := section["basic"].(map[string]any)
		set, ok := basic["set"].([]any)
		if !ok {
			t.Fatalf("test corpus section %q has no basic.set list - zero cases would run", name)
		}
		if 0 == len(set) && !pendingSections[name] {
			t.Fatalf("test corpus section %q is EMPTY - zero cases would run; "+
				"add cases, or mark the fixture PENDING in .sdk/test/primary/", name)
		}
		run.RunSet(t, basic, subject)
	}

	t.Run("exists", func(t *testing.T) {
		if utility.Clean == nil {
			t.Error("Clean should not be nil")
		}
		if utility.Done == nil {
			t.Error("Done should not be nil")
		}
		if utility.MakeError == nil {
			t.Error("MakeError should not be nil")
		}
		if utility.FeatureAdd == nil {
			t.Error("FeatureAdd should not be nil")
		}
		if utility.FeatureHook == nil {
			t.Error("FeatureHook should not be nil")
		}
		if utility.FeatureInit == nil {
			t.Error("FeatureInit should not be nil")
		}
		if utility.Fetcher == nil {
			t.Error("Fetcher should not be nil")
		}
		if utility.MakeFetchDef == nil {
			t.Error("MakeFetchDef should not be nil")
		}
		if utility.MakeContext == nil {
			t.Error("MakeContext should not be nil")
		}
		if utility.MakeOptions == nil {
			t.Error("MakeOptions should not be nil")
		}
		if utility.MakeRequest == nil {
			t.Error("MakeRequest should not be nil")
		}
		if utility.MakeResponse == nil {
			t.Error("MakeResponse should not be nil")
		}
		if utility.MakeResult == nil {
			t.Error("MakeResult should not be nil")
		}
		if utility.MakePoint == nil {
			t.Error("MakePoint should not be nil")
		}
		if utility.MakeSpec == nil {
			t.Error("MakeSpec should not be nil")
		}
		if utility.MakeUrl == nil {
			t.Error("MakeUrl should not be nil")
		}
		if utility.Param == nil {
			t.Error("Param should not be nil")
		}
		if utility.PrepareAuth == nil {
			t.Error("PrepareAuth should not be nil")
		}
		if utility.PrepareBody == nil {
			t.Error("PrepareBody should not be nil")
		}
		if utility.PrepareHeaders == nil {
			t.Error("PrepareHeaders should not be nil")
		}
		if utility.PrepareMethod == nil {
			t.Error("PrepareMethod should not be nil")
		}
		if utility.PrepareParams == nil {
			t.Error("PrepareParams should not be nil")
		}
		if utility.PreparePath == nil {
			t.Error("PreparePath should not be nil")
		}
		if utility.PrepareQuery == nil {
			t.Error("PrepareQuery should not be nil")
		}
		if utility.ResultBasic == nil {
			t.Error("ResultBasic should not be nil")
		}
		if utility.ResultBody == nil {
			t.Error("ResultBody should not be nil")
		}
		if utility.ResultHeaders == nil {
			t.Error("ResultHeaders should not be nil")
		}
		if utility.TransformRequest == nil {
			t.Error("TransformRequest should not be nil")
		}
		if utility.TransformResponse == nil {
			t.Error("TransformResponse should not be nil")
		}
	})

	t.Run("clean-basic", func(t *testing.T) {
		ctx := makeTestCtx(client, utility, nil)
		val := map[string]any{"key": "secret123", "name": "test"}
		cleaned := utility.Clean(ctx, val)
		if cleaned == nil {
			t.Error("cleaned should not be nil")
		}
	})

	t.Run("done-basic", func(t *testing.T) {
		runsection(t, "done", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			return utility.Done(ctx)
		})
	})

	t.Run("makeError-basic", func(t *testing.T) {
		runsection(t, "makeError", func(args ...any) (any, error) {
			if len(args) == 0 {
				args = []any{map[string]any{}}
			}

			ctx := omniCtx(args[0], client, utility)

			var errval error
			if len(args) > 1 {
				errval = omniErrArg(args[1])
			}

			return utility.MakeError(ctx, errval)
		})
	})

	t.Run("makeError-no-throw", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		f := false
		ctx.Ctrl.Throw = &f
		ctx.Result = sdk.NewResult(map[string]any{
			"ok":      false,
			"resdata": map[string]any{"id": "safe01"},
		})

		out, err := utility.MakeError(ctx, ctx.MakeError("test_code", "test message"))
		if err != nil {
			t.Errorf("expected no error, got: %v", err)
		}
		if outMap, ok := out.(map[string]any); ok {
			if outMap["id"] != "safe01" {
				t.Errorf("expected id=safe01, got: %v", outMap["id"])
			}
		} else {
			t.Errorf("expected map result, got: %T", out)
		}
	})

	t.Run("featureAdd-basic", func(t *testing.T) {
		ctx := makeTestCtx(client, utility, nil)
		startLen := len(client.Features)

		feature := sdk.NewBaseFeature()
		utility.FeatureAdd(ctx, feature)

		if len(client.Features) != startLen+1 {
			t.Errorf("expected %d features, got %d", startLen+1, len(client.Features))
		}
	})

	t.Run("featureHook-basic", func(t *testing.T) {
		hookClient := sdk.TestSDK(nil, nil)
		hookUtility := hookClient.GetUtility()
		ctx := makeTestCtx(hookClient, hookUtility, nil)

		called := false
		hookFeature := &testHookFeature{
			BaseFeature: sdk.NewBaseFeature(),
			hookFn:      func() { called = true },
		}
		hookClient.Features = []sdk.Feature{hookFeature}

		hookUtility.FeatureHook(ctx, "TestHook")
		if !called {
			t.Error("expected TestHook to be called")
		}
	})

	t.Run("featureInit-basic", func(t *testing.T) {
		initClient := sdk.TestSDK(nil, nil)
		initUtility := initClient.GetUtility()
		ctx := makeTestCtx(initClient, initUtility, nil)
		// Options of its own, read as given: a context with no table.
		ctx.Optable = nil
		ctx.Options = atPath(map[string]any{"feature": map[string]any{"initfeat": map[string]any{"active": true}}})

		initCalled := false
		feature := &testInitFeature{
			BaseFeature: sdk.NewBaseFeature(),
			name:        "initfeat",
			active:      true,
			initFn:      func() { initCalled = true },
		}

		initUtility.FeatureInit(ctx, feature)
		if !initCalled {
			t.Error("expected init to be called")
		}
	})

	t.Run("featureInit-inactive", func(t *testing.T) {
		initClient := sdk.TestSDK(nil, nil)
		initUtility := initClient.GetUtility()
		ctx := makeTestCtx(initClient, initUtility, nil)
		ctx.Optable = nil
		ctx.Options = atPath(map[string]any{"feature": map[string]any{"nofeat": map[string]any{"active": false}}})

		initCalled := false
		feature := &testInitFeature{
			BaseFeature: sdk.NewBaseFeature(),
			name:        "nofeat",
			active:      false,
			initFn:      func() { initCalled = true },
		}

		initUtility.FeatureInit(ctx, feature)
		if initCalled {
			t.Error("expected init NOT to be called for inactive feature")
		}
	})

	t.Run("fetcher-live", func(t *testing.T) {
		calls := []map[string]any{}
		liveClient := newClient(atPath(map[string]any{
			"auth": map[string]any{"active": false},
			"base": "http://localhost:8080",
			"system": map[string]any{
				"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
					calls = append(calls, map[string]any{"url": url, "init": fetchdef})
					return map[string]any{"status": 200, "statusText": "OK"}, nil
				},
			},
		}))
		liveUtility := liveClient.GetUtility()
		ctx := liveUtility.MakeContext(map[string]any{
			"opname":  "load",
			"client":  liveClient,
			"utility": liveUtility,
		}, nil)

		fetchdef := map[string]any{"method": "GET", "headers": map[string]any{}}
		_, err := liveUtility.Fetcher(ctx, "http://example.com/test", fetchdef)
		if err != nil {
			t.Errorf("expected no error, got: %v", err)
		}
		if len(calls) != 1 {
			t.Errorf("expected 1 call, got %d", len(calls))
		}
		if calls[0]["url"] != "http://example.com/test" {
			t.Errorf("expected url http://example.com/test, got %v", calls[0]["url"])
		}
	})

	t.Run("fetcher-blocked-test-mode", func(t *testing.T) {
		// Create a live SDK then set mode to test (not using TestSDK, which installs test feature)
		blockedClient := newClient(atPath(map[string]any{
			"auth": map[string]any{"active": false},
			"base": "http://localhost:8080",
			"system": map[string]any{
				"fetch": func(url string, fetchdef map[string]any) (map[string]any, error) {
					return map[string]any{}, nil
				},
			},
		}))
		blockedClient.Mode = "test"

		blockedUtility := blockedClient.GetUtility()
		ctx := blockedUtility.MakeContext(map[string]any{
			"opname":  "load",
			"client":  blockedClient,
			"utility": blockedUtility,
		}, nil)

		fetchdef := map[string]any{"method": "GET", "headers": map[string]any{}}
		_, err := blockedUtility.Fetcher(ctx, "http://example.com/test", fetchdef)
		if err == nil {
			t.Error("expected error for test mode fetch")
		} else if !strings.Contains(err.Error(), "blocked") {
			t.Errorf("expected error containing 'blocked', got: %v", err)
		}
	})

	// Nothing listens on port 9: a request the guard let through fails there.
	// A Django route answers its slashless form with a relative Location. The
	// transport follows each hop, and answers a "manual" fetch with the 3xx.
	t.Run("fetcher-redirect", func(t *testing.T) {
		var mu sync.Mutex
		seen := []string{}
		moved := map[string]struct {
			code int
			to   string
		}{"/redirect/r1": {301, "/redirect/r1/"}, "/redirect/r1/": {308, "done"}}
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			mu.Lock()
			seen = append(seen, r.URL.Path)
			mu.Unlock()
			if hop, ok := moved[r.URL.Path]; ok {
				w.Header().Set("Location", hop.to)
				w.WriteHeader(hop.code)
				return
			}
			if r.URL.Path != "/redirect/r1/done" {
				w.WriteHeader(404)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			fmt.Fprint(w, `{"id":"r1"}`)
		}))
		defer server.Close()

		// A project may start cache for every client, which would answer the second.
		liveClient := newClient(atPath(map[string]any{"base": server.URL, "auth": map[string]any{"active": false},
			"feature": map[string]any{"cache": map[string]any{"active": false}}}))
		liveUtility := liveClient.GetUtility()
		ctx := liveUtility.MakeContext(map[string]any{
			"opname":  "load",
			"client":  liveClient,
			"utility": liveUtility,
		}, nil)

		res, err := liveUtility.Fetcher(ctx, server.URL+"/redirect/r1", map[string]any{"method": "GET", "headers": map[string]any{}})
		resmap, _ := res.(map[string]any)
		if err != nil || resmap["status"] != 200 {
			t.Fatalf("expected the redirect followed to a 200, got: %v %v", res, err)
		}
		if body := resmap["json"].(func() any)(); vs.GetProp(body, "id") != "r1" {
			t.Errorf("unexpected body: %v", body)
		}
		mu.Lock()
		sent := strings.Join(seen, " ")
		mu.Unlock()
		if sent != "/redirect/r1 /redirect/r1/ /redirect/r1/done" {
			t.Errorf("unexpected requests: %v", sent)
		}

		res, err = liveUtility.Fetcher(ctx, server.URL+"/redirect/r1",
			map[string]any{"method": "GET", "headers": map[string]any{}, "redirect": "manual"})
		if resmap, _ = res.(map[string]any); err != nil || resmap["status"] != 301 {
			t.Errorf("expected a manual redirect answered by its 301, got: %v %v", res, err)
		}
	})

	// The API's origin redirects; another port is another origin, and records
	// what reaches it. A credential, under any name, is sent to neither that
	// origin nor any hop after it, and a body is not sent on.
	t.Run("fetcher-redirect-origin", func(t *testing.T) {
		const secret = "REDIRECT-SECRET-q7w3e9r1"
		type arrival struct {
			line   string
			body   string
			header http.Header
		}
		var mu sync.Mutex
		arrived := []arrival{}
		apiURL, otherURL := "", ""
		record := func(where string) http.HandlerFunc {
			return func(w http.ResponseWriter, r *http.Request) {
				body, _ := io.ReadAll(r.Body)
				mu.Lock()
				arrived = append(arrived,
					arrival{where + " " + r.Method + " " + r.URL.Path, string(body), r.Header.Clone()})
				mu.Unlock()
				hop, moved := map[string]struct {
					code int
					to   string
				}{
					"/out": {302, otherURL + "/landed"}, "/out307": {307, otherURL + "/landed"},
					"/chain": {302, otherURL + "/in"}, "/back": {302, otherURL + "/home"},
					"/home": {302, apiURL + "/landed"}, "/in": {302, "/landed"},
					"/in307": {307, "/landed"}, "/round": {302, "/round"},
				}[r.URL.Path]
				if moved {
					w.Header().Set("Location", hop.to)
					w.WriteHeader(hop.code)
					return
				}
				w.Header().Set("Content-Type", "application/json")
				fmt.Fprint(w, `{"id":"r1"}`)
			}
		}
		api := httptest.NewServer(record("api"))
		defer api.Close()
		other := httptest.NewServer(record("other"))
		defer other.Close()
		apiURL, otherURL = api.URL, other.URL

		headers := func(more map[string]any) map[string]any {
			out := map[string]any{
				"authorization": "Bearer " + secret,
				"cookie":        "sid=" + secret,
				"x-api-key":     secret,
				"private-token": "pt-12345",
				// Not a sensitive name: a credential by the value it holds.
				"x-acme-auth": "v1 " + secret,
				"x-tenant":    "acme",
			}
			for k, v := range more {
				out[k] = v
			}
			return out
		}
		credentials := []string{"authorization", "cookie", "x-api-key", "private-token", "x-acme-auth"}

		// The secret is registered as a caller's is: it is the client's
		// credential, or a clean value where the client takes none.
		fetch := func(cleanactive bool, path string, fetchdef map[string]any) (int, []arrival) {
			t.Helper()
			opts := credential(secret)
			opts["base"] = apiURL
			opts["auth"] = map[string]any{"active": false}
			opts["clean"] = map[string]any{"active": cleanactive}
			if 0 == len(setIds(setOf(nil))) {
				opts["clean"] = map[string]any{"active": cleanactive, "values": []any{secret}}
			}
			liveClient := newClient(atPath(opts))
			liveUtility := liveClient.GetUtility()
			ctx := liveUtility.MakeContext(map[string]any{"opname": "load"}, liveClient.GetRootCtx())
			mu.Lock()
			arrived = arrived[:0]
			mu.Unlock()
			res, err := liveUtility.Fetcher(ctx, apiURL+path, fetchdef)
			resmap, _ := res.(map[string]any)
			if err != nil || resmap == nil {
				t.Fatalf("%s: expected a response, got: %v %v", path, res, err)
			}
			mu.Lock()
			defer mu.Unlock()
			status, _ := resmap["status"].(int)
			return status, append([]arrival{}, arrived...)
		}
		lines := func(got []arrival) string {
			out := []string{}
			for _, a := range got {
				out = append(out, a.line)
			}
			return strings.Join(out, ", ")
		}
		// From `from` on, no request carries a credential; each still says
		// whose it is, and nothing the client adds quotes the secret.
		stripped := func(path string, got []arrival, from int) {
			t.Helper()
			for _, name := range credentials {
				if "" == got[0].header.Get(name) {
					t.Errorf("%s: the API itself was not sent %s", path, name)
				}
			}
			for _, a := range got[from:] {
				for _, name := range credentials {
					if "" != a.header.Get(name) {
						t.Errorf("%s: %s was sent %s", path, a.line, name)
					}
				}
				if "acme" != a.header.Get("x-tenant") {
					t.Errorf("%s: %s lost x-tenant", path, a.line)
				}
				if "" != a.header.Get("Referer") {
					t.Errorf("%s: %s was told where the request came from: %s",
						path, a.line, a.header.Get("Referer"))
				}
				if strings.Contains(fmt.Sprint(a.header), secret) {
					t.Errorf("%s: %s was sent the secret: %v", path, a.line, a.header)
				}
			}
		}

		for _, cleanactive := range []bool{true, false} {
			path := "/out?api_key=" + secret
			status, got := fetch(cleanactive, path, map[string]any{"method": "GET", "headers": headers(nil)})
			if 200 != status || "api GET /out, other GET /landed" != lines(got) {
				t.Fatalf("%s: expected the hop to another origin followed, got: %v %s", path, status, lines(got))
			}
			stripped(path, got, 1)
		}

		status, got := fetch(true, "/chain", map[string]any{"method": "GET", "headers": headers(nil)})
		if 200 != status || "api GET /chain, other GET /in, other GET /landed" != lines(got) {
			t.Fatalf("/chain: expected both hops followed, got: %v %s", status, lines(got))
		}
		stripped("/chain", got, 1)

		status, got = fetch(true, "/back", map[string]any{"method": "GET", "headers": headers(nil)})
		if 200 != status || "api GET /back, other GET /home, api GET /landed" != lines(got) {
			t.Fatalf("/back: expected both hops followed, got: %v %s", status, lines(got))
		}
		stripped("/back", got, 1)

		status, got = fetch(true, "/in", map[string]any{"method": "GET", "headers": headers(nil)})
		if 200 != status || "api GET /in, api GET /landed" != lines(got) {
			t.Fatalf("/in: expected the hop on the same origin followed, got: %v %s", status, lines(got))
		}
		for _, name := range append([]string{"x-tenant"}, credentials...) {
			if "" == got[1].header.Get(name) {
				t.Errorf("/in: the same origin lost %s", name)
			}
		}

		upload := func(body string) map[string]any {
			return map[string]any{"method": "PUT", "body": body,
				"headers": headers(map[string]any{"content-type": "audio/wav"})}
		}
		status, got = fetch(true, "/out307", upload("BODY-"+secret))
		if 307 != status || "api PUT /out307" != lines(got) {
			t.Errorf("/out307: expected the 307 and no body sent on, got: %v %s", status, lines(got))
		}

		status, got = fetch(true, "/in307", upload("BODY-1"))
		if 200 != status || "api PUT /in307, api PUT /landed" != lines(got) ||
			"BODY-1" != got[1].body || "audio/wav" != got[1].header.Get("content-type") {
			t.Errorf("/in307: expected the method and the body kept, got: %v %s", status, lines(got))
		}

		status, got = fetch(true, "/round", map[string]any{"method": "GET", "headers": map[string]any{}})
		if 302 != status || 6 != len(got) {
			t.Errorf("/round: expected the last 302 past the hop limit, got: %v after %d", status, len(got))
		}
	})

	t.Run("fetcher-getonly-guard", func(t *testing.T) {
		liveClient := newClient(atPath(map[string]any{"base": "http://127.0.0.1:9", "auth": map[string]any{"active": false}}))
		liveUtility := liveClient.GetUtility()
		ctx := liveUtility.MakeContext(map[string]any{
			"opname":  "create",
			"client":  liveClient,
			"utility": liveUtility,
		}, nil)
		url := "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01"
		t.Setenv("VOXGIG_GETONLY_GUARD", "TRUE")

		_, err := liveUtility.Fetcher(ctx, url, map[string]any{"method": "POST", "headers": map[string]any{}})
		var sdkerr *sdk.ProjectNameError
		if !errors.As(err, &sdkerr) || sdkerr.Code != "fetch_getonly_block" {
			t.Fatalf("expected fetch_getonly_block, got: %v", err)
		}
		if !strings.Contains(sdkerr.Msg, "[GET-ONLY GUARD] blocked POST /planet/p1") ||
			strings.Contains(sdkerr.Msg, "GUARDKEY01") {
			t.Errorf("unexpected guard message: %s", sdkerr.Msg)
		}

		_, err = liveUtility.Fetcher(ctx, url, map[string]any{"method": "GET", "headers": map[string]any{}})
		if err == nil || errors.As(err, &sdkerr) {
			t.Errorf("expected a GET to reach the closed port, got: %v", err)
		}
	})

	t.Run("makeContext-basic", func(t *testing.T) {
		runsection(t, "makeContext", func(args ...any) (any, error) {
			if inMap, ok := args[0].(map[string]any); ok {
				ctx := utility.MakeContext(inMap, nil)
				out := map[string]any{
					"id": ctx.Id,
				}
				if ctx.Op != nil {
					out["op"] = map[string]any{
						"name":  ctx.Op.Name,
						"input": ctx.Op.Input,
					}
				}
				return out, nil
			}
			return nil, nil
		})
	})

	t.Run("makeFetchDef-basic", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = sdk.NewSpec(map[string]any{
			"base":    "http://localhost:8080",
			"prefix":  "/api",
			"path":    "items/{id}",
			"suffix":  "",
			"params":  map[string]any{"id": "item01"},
			"query":   map[string]any{},
			"headers": map[string]any{"content-type": "application/json"},
			"method":  "GET",
			"step":    "start",
		})
		ctx.Result = sdk.NewResult(map[string]any{})

		fetchdef, err := utility.MakeFetchDef(ctx)
		if err != nil {
			t.Errorf("should not be error: %v", err)
			return
		}
		if fetchdef["method"] != "GET" {
			t.Errorf("expected method GET, got %v", fetchdef["method"])
		}
		url, _ := fetchdef["url"].(string)
		if !strings.Contains(url, "/api/items/item01") {
			t.Errorf("expected url to contain /api/items/item01, got %v", url)
		}
		if fetchdef["headers"].(map[string]any)["content-type"] != "application/json" {
			t.Error("expected content-type header")
		}
		if fetchdef["body"] != nil {
			t.Error("expected nil body")
		}
	})

	t.Run("makeFetchDef-with-body", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = sdk.NewSpec(map[string]any{
			"base":    "http://localhost:8080",
			"prefix":  "",
			"path":    "items",
			"suffix":  "",
			"params":  map[string]any{},
			"query":   map[string]any{},
			"headers": map[string]any{},
			"method":  "POST",
			"step":    "start",
			"body":    map[string]any{"name": "test"},
		})
		ctx.Result = sdk.NewResult(map[string]any{})

		fetchdef, err := utility.MakeFetchDef(ctx)
		if err != nil {
			t.Errorf("should not be error: %v", err)
			return
		}
		if fetchdef["method"] != "POST" {
			t.Errorf("expected method POST, got %v", fetchdef["method"])
		}
		bodyStr, ok := fetchdef["body"].(string)
		if !ok {
			t.Errorf("expected body string, got %T", fetchdef["body"])
			return
		}
		if !strings.Contains(bodyStr, "\"name\"") {
			t.Errorf("expected body to contain name, got %v", bodyStr)
		}
	})

	t.Run("makeFetchDef-compact-body", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = sdk.NewSpec(map[string]any{
			"base": "http://localhost:8080", "prefix": "", "path": "items", "suffix": "",
			"params": map[string]any{}, "query": map[string]any{}, "headers": map[string]any{},
			"method": "POST", "step": "start",
			"body": map[string]any{"thing": map[string]any{"items": []any{1, true, map[string]any{"box": "a  b"}}}},
		})
		ctx.Result = sdk.NewResult(map[string]any{})

		fetchdef, err := utility.MakeFetchDef(ctx)
		if err != nil {
			t.Fatalf("should not be error: %v", err)
		}
		if want := `{"thing":{"items":[1,true,{"box":"a  b"}]}}`; fetchdef["body"] != want {
			t.Errorf("expected %s, got %v", want, fetchdef["body"])
		}

		// A string or bytes on a point that declares no JSON body go as given.
		for _, given := range []any{"{\n  \"box\": 1\n}", []byte("{\n  }")} {
			ctx.Spec.Body = given
			fetchdef, err = utility.MakeFetchDef(ctx)
			if err != nil {
				t.Fatalf("should not be error: %v", err)
			}
			if fmt.Sprintf("%T %q", given, given) != fmt.Sprintf("%T %q", fetchdef["body"], fetchdef["body"]) {
				t.Errorf("expected %q as given, got %q", given, fetchdef["body"])
			}
		}
	})

	t.Run("makeFetchDef-number-digits", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = sdk.NewSpec(map[string]any{
			"base": "http://localhost:8080", "prefix": "", "path": "items", "suffix": "",
			"params": map[string]any{}, "query": map[string]any{}, "headers": map[string]any{},
			"method": "POST", "step": "start",
			"body": map[string]any{"n": []any{1234567.89, 0.1234567890123456, int64(9007199254740993)}},
		})
		ctx.Result = sdk.NewResult(map[string]any{})

		fetchdef, err := utility.MakeFetchDef(ctx)
		if err != nil {
			t.Fatalf("should not be error: %v", err)
		}
		if want := `{"n":[1234567.89,0.1234567890123456,9007199254740993]}`; fetchdef["body"] != want {
			t.Errorf("expected %s, got %v", want, fetchdef["body"])
		}
	})

	t.Run("makeOptions-basic", func(t *testing.T) {
		runsection(t, "makeOptions", func(args ...any) (any, error) {
			in, _ := args[0].(map[string]any)
			// Test mode, so a case may leave out an option this SDK requires.
			options := merged(core.ToMapAny(in["options"]))
			place(options, pathOf("test.active"), true)
			ctx := utility.MakeContext(map[string]any{
				"options": options,
				"config":  core.ToMapAny(in["config"]),
			}, nil)
			ctx.Client = client
			ctx.Utility = utility
			return utility.MakeOptions(ctx)
		})
	})

	t.Run("makeRequest-basic", func(t *testing.T) {
		runsection(t, "makeRequest", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			ctx.Options = client.Options()

			_, err := utility.MakeRequest(ctx)
			if err != nil {
				return nil, err
			}

			// Expose response/result existence for the match assertions.
			omniSyncCtx(args[0], ctx)

			return nil, nil
		})
	})

	t.Run("makeResponse-basic", func(t *testing.T) {
		runsection(t, "makeResponse", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)

			_, err := utility.MakeResponse(ctx)
			if err != nil {
				return nil, err
			}

			omniSyncCtx(args[0], ctx)

			return nil, nil
		})
	})

	t.Run("makeResult-basic", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = sdk.NewSpec(map[string]any{
			"base":    "http://localhost:8080",
			"prefix":  "/api",
			"path":    "items/{id}",
			"suffix":  "",
			"params":  map[string]any{"id": "item01"},
			"query":   map[string]any{},
			"headers": map[string]any{},
			"method":  "GET",
			"step":    "start",
		})
		ctx.Result = sdk.NewResult(map[string]any{
			"ok":         true,
			"status":     200,
			"statusText": "OK",
			"headers":    map[string]any{},
			"resdata":    map[string]any{"id": "item01", "name": "Test"},
		})

		result, err := utility.MakeResult(ctx)
		if err != nil {
			t.Errorf("expected no error, got: %v", err)
			return
		}
		if result.Status != 200 {
			t.Errorf("expected status 200, got %d", result.Status)
		}
	})

	t.Run("makeResult-no-spec", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = nil
		ctx.Result = sdk.NewResult(map[string]any{
			"ok":         true,
			"status":     200,
			"statusText": "OK",
			"headers":    map[string]any{},
		})

		_, err := utility.MakeResult(ctx)
		if err == nil {
			t.Error("expected error for nil spec")
		}
	})

	t.Run("makeResult-no-result", func(t *testing.T) {
		ctx := makeTestFullCtx(client, utility)
		ctx.Spec = sdk.NewSpec(map[string]any{"step": "start"})
		ctx.Result = nil

		_, err := utility.MakeResult(ctx)
		if err == nil {
			t.Error("expected error for nil result")
		}
	})

	t.Run("makeSpec-basic", func(t *testing.T) {
		setupOpts := getSpec(primary, "makeSpec", "DEF", "setup", "a")
		specClient := sdk.TestSDK(nil, setupOpts)
		specUtility := specClient.GetUtility()

		runsection(t, "makeSpec", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], specClient, specUtility)
			ctx.Options = specClient.Options()

			_, err := utility.MakeSpec(ctx)
			if err != nil {
				return nil, err
			}

			omniSyncCtx(args[0], ctx)

			return nil, nil
		})
	})

	t.Run("makePoint-basic", func(t *testing.T) {
		runsection(t, "makePoint", func(args ...any) (any, error) {
			ctxmap, _ := args[0].(map[string]any)
			if ctxmap == nil {
				ctxmap = map[string]any{}
			}

			if em, ok := ctxmap["entity"].(map[string]any); ok {
				name, _ := em["name"].(string)
				made := []any{}
				swapped := map[string]any{}
				for k, v := range ctxmap {
					swapped[k] = v
				}
				swapped["entity"] = &plEntity{name: name, made: &made}
				ctxmap = swapped
			}

			ctx := omniCtx(ctxmap, client, utility)
			point, err := utility.MakePoint(ctx)
			if err != nil {
				var sdkErr *sdk.ProjectNameError
				if errors.As(err, &sdkErr) {
					return map[string]any{"code": sdkErr.Code}, nil
				}
				return nil, err
			}
			return point, nil
		})
	})

	t.Run("makeUrl-basic", func(t *testing.T) {
		runsection(t, "makeUrl", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			if ctx.Result == nil {
				ctx.Result = sdk.NewResult(map[string]any{})
			}
			return utility.MakeUrl(ctx)
		})
	})

	t.Run("operator-basic", func(t *testing.T) {
		runsection(t, "operator", func(args ...any) (any, error) {
			in, _ := args[0].(map[string]any)
			op := sdk.NewOperation(in)
			return map[string]any{
				"entity": op.Entity,
				"name":   op.Name,
				"input":  op.Input,
				"points": op.Points,
			}, nil
		})
	})

	t.Run("param-basic", func(t *testing.T) {
		runsection(t, "param", func(args ...any) (any, error) {
			if len(args) < 2 {
				return nil, nil
			}

			ctx := omniCtx(args[0], client, utility)
			// The corpus names the parameter; param takes its record.
			paramdef := core.ToParamDef(args[1])
			if name, ok := args[1].(string); ok {
				paramdef = &core.ParamDef{Name: name}
			}

			result := utility.Param(ctx, paramdef)

			omniSyncCtx(args[0], ctx)

			return result, nil
		})
	})

	t.Run("prepareAuth-basic", func(t *testing.T) {
		// Read from the config, never from a probe: a probe that finds no
		// credential is the regression this section exists to catch.
		if nil == atHome(core.ToMapAny(sdk.MakeConfig()["options"]))["auth"] {
			t.Skip("this SDK's config declares no auth, so it places no credential")
		}

		// The case sends its key as given: a scheme that encodes or signs it cannot.
		setup := getSpec(primary, "prepareAuth", "DEF", "setup", "a")
		setupOpts := keyed(setup, raw...)
		if nil == setupOpts {
			if nil == keyed(setup) {
				t.Skip(unkeyed)
			}
			t.Skip(unraw)
		}
		authClient := sdk.TestSDK(nil, setupOpts)
		authUtility := authClient.GetUtility()

		// The corpus writes the credential as `headers.authorization`: a
		// PLACEHOLDER each runner points at the container and name this API
		// actually uses, where the client's own PrepareAuth places it on a
		// blank spec.
		cred := func() *plAuthCred {
			ctx := plCtx(authClient, authUtility, nil)
			ctx.Spec = sdk.NewSpec(map[string]any{"step": "s"})
			if _, err := authUtility.PrepareAuth(ctx); err != nil {
				return nil
			}
			for _, where := range []string{"headers", "query"} {
				for name := range plAuthBag(ctx.Spec, where) {
					return &plAuthCred{where: where, name: name}
				}
			}
			return nil
		}()
		if cred == nil {
			t.Fatal("prepareAuth placed no credential in headers or query")
		}

		// An absent section is runsection's report to make, not a nil-map write.
		if section, has := primary["prepareAuth"].(map[string]any); has &&
			("headers" != cred.where || "authorization" != cred.name) {
			original := section["basic"]
			section["basic"] = retargetAuth(original, cred)
			defer func() { section["basic"] = original }()
		}

		runsection(t, "prepareAuth", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], authClient, authUtility)
			// The client's own option table, scheme and all.
			if _, given := core.ToMapAny(args[0])["options"]; !given {
				ctx.Options = nil
			}

			_, err := utility.PrepareAuth(ctx)
			if err != nil {
				return nil, err
			}

			omniSyncCtx(args[0], ctx)

			return nil, nil
		})
	})

	t.Run("prepareBody-basic", func(t *testing.T) {
		runsection(t, "prepareBody", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			return utility.PrepareBody(ctx), nil
		})
	})

	t.Run("prepareHeaders-basic", func(t *testing.T) {
		runsection(t, "prepareHeaders", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			return utility.PrepareHeaders(ctx), nil
		})
	})

	t.Run("prepareMethod-basic", func(t *testing.T) {
		runsection(t, "prepareMethod", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			// An op the API does not define resolves NO method; ts answers
			// undefined there and go answers "" - both are "no value" to
			// the corpus.
			method := utility.PrepareMethod(ctx)
			if "" == method {
				return nil, nil
			}
			return method, nil
		})
	})

	t.Run("prepareParams-basic", func(t *testing.T) {
		runsection(t, "prepareParams", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			return utility.PrepareParams(ctx), nil
		})
	})

	t.Run("preparePath-basic", func(t *testing.T) {
		runsection(t, "preparePath", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			return utility.PreparePath(ctx), nil
		})
	})

	t.Run("clean-corpus", func(t *testing.T) {
		runsection(t, "clean", func(args ...any) (any, error) {
			if 2 != len(args) {
				return nil, fmt.Errorf("clean: expected 2 args, got %d", len(args))
			}
			ctx := omniCtx(args[0], client, utility)
			return utility.Clean(ctx, args[1]), nil
		})
	})

	t.Run("prepareQuery-basic", func(t *testing.T) {
		runsection(t, "prepareQuery", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			return utility.PrepareQuery(ctx), nil
		})
	})

	t.Run("resultBasic-basic", func(t *testing.T) {
		runsection(t, "resultBasic", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)

			result := utility.ResultBasic(ctx)

			out := map[string]any{
				"status":     result.Status,
				"statusText": result.StatusText,
			}
			if result.Err != nil {
				out["err"] = map[string]any{
					"message": result.Err.Error(),
				}
			}

			return out, nil
		})
	})

	t.Run("resultBody-basic", func(t *testing.T) {
		runsection(t, "resultBody", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)

			utility.ResultBody(ctx)

			omniSyncCtx(args[0], ctx)

			return nil, nil
		})
	})

	t.Run("resultHeaders-basic", func(t *testing.T) {
		runsection(t, "resultHeaders", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)

			utility.ResultHeaders(ctx)

			omniSyncCtx(args[0], ctx)

			return nil, nil
		})
	})

	t.Run("transformRequest-basic", func(t *testing.T) {
		runsection(t, "transformRequest", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)

			result := utility.TransformRequest(ctx)

			// The step advance is what the match assertion reads.
			omniSyncCtx(args[0], ctx)

			return result, nil
		})
	})

	t.Run("transformResponse-basic", func(t *testing.T) {
		runsection(t, "transformResponse", func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)

			result := utility.TransformResponse(ctx)

			omniSyncCtx(args[0], ctx)

			return result, nil
		})
	})

	// A codec section a project's corpus has not pulled yet is skipped, as is
	// one for a codec this SDK was generated without: its model has no such point.
	runcodec := func(t *testing.T, name string, kind string, present bool, subject any) {
		t.Helper()
		section, _ := primary[name].(map[string]any)
		cases, _ := section[kind].(map[string]any)
		if nil == cases {
			t.Skipf("this project's test.json has no %s.%s section", name, kind)
		}
		if !present {
			t.Skipf("this SDK was generated without the codec %s.%s needs", name, kind)
		}
		if set, _ := cases["set"].([]any); 0 == len(set) {
			t.Fatalf("test corpus section '%s.%s' is EMPTY", name, kind)
		}
		run.RunSet(t, cases, subject)
	}

	for _, kind := range []string{"form", "multipart", "raw"} {
		kind := kind
		present := true
		switch kind {
		case "form":
			present = nil != utility.Codec.Form
		case "multipart":
			present = nil != utility.Codec.Multipart
		}
		t.Run("body-"+kind, func(t *testing.T) {
			fixed := *utility
			fixed.MultipartBoundary = func(*sdk.Context) string { return "BOUNDARY" }
			runcodec(t, "prepareBody", kind, present, func(args ...any) (any, error) {
				ctx := omniCtx(args[0], client, &fixed)
				ctx.Reqdata, _ = codecSourced(client, ctx.Reqdata).(map[string]any)
				ctx.Reqmatch, _ = codecSourced(client, ctx.Reqmatch).(map[string]any)
				ctx.Spec = sdk.NewSpec(map[string]any{"headers": map[string]any{}})
				body := fixed.PrepareBody(ctx)
				if err, failed := body.(error); failed {
					return nil, err
				}
				out := map[string]any{"body": codecLatin1(body)}
				if ctype, ok := ctx.Spec.Headers["content-type"]; ok {
					out["type"] = ctype
				}
				return out, nil
			})
		})
	}

	t.Run("resbody-raw", func(t *testing.T) {
		runcodec(t, "resultBody", "raw", nil != utility.Codec.Raw, func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			if respMap, ok := args[0].(map[string]any)["response"].(map[string]any); ok {
				ctx.Response.Body = codecSourced(client, respMap["body"])
			}
			utility.ResultBody(ctx)
			if nil != ctx.Result.Err {
				return nil, ctx.Result.Err
			}
			omniSyncCtx(args[0], ctx)
			if transfer := ctx.Ctrl.Transfer; nil != transfer && nil != transfer.Bytes {
				ctrl, _ := args[0].(map[string]any)["ctrl"].(map[string]any)
				if tm, ok := ctrl["transfer"].(map[string]any); ok {
					tm["bytes"] = codecLatin1(transfer.Bytes)
				}
			}
			return nil, nil
		})
	})

	t.Run("fetchdef-encoded", func(t *testing.T) {
		runcodec(t, "makeFetchDef", "encoded", true, func(args ...any) (any, error) {
			ctx := omniCtx(args[0], client, utility)
			ctx.Spec.Body = codecSourced(client, ctx.Spec.Body)
			byurl := *utility
			byurl.MakeUrl = func(ctx *sdk.Context) (string, error) { return ctx.Spec.Url, nil }
			ctx.Utility = &byurl
			fetchdef, err := byurl.MakeFetchDef(ctx)
			if err != nil {
				return nil, err
			}
			out := map[string]any{}
			for k, v := range fetchdef {
				out[k] = v
			}
			out["body"] = codecLatin1(fetchdef["body"])
			return out, nil
		})
	})

	t.Run("clean-binary", func(t *testing.T) {
		runcodec(t, "clean", "binary", true, func(args ...any) (any, error) {
			if 2 != len(args) {
				return nil, fmt.Errorf("clean: expected 2 args, got %d", len(args))
			}
			ctx := omniCtx(codecSourced(client, args[0]), client, utility)
			if "spec$" == args[1] {
				return utility.Clean(ctx, map[string]any{
					"headers": ctx.Spec.Headers, "body": ctx.Spec.Body}), nil
			}
			return utility.Clean(ctx, codecSourced(client, args[1])), nil
		})
	})

	// The clean settings a case is written for, whatever this project sets.
	cleaning := map[string]any{
		"active": true,
		"hint":   0,
		"keys": []any{"key", "secret", "token", "refresh", "password", "passwd", "authorization", "cookie",
			"credential", "signature"},
		"mask": "[redacted]",
		"min":  4,
	}

	// A call that holds what a case says it does: its client's clean settings,
	// the places of its entity's links, the entity's data, and the answer.
	holding := func(held map[string]any) *sdk.Context {
		settings := maps.Clone(cleaning)
		maps.Copy(settings, core.ToMapAny(held["clean"]))
		ctx := &sdk.Context{
			CleanCfg: sdk.TestSDK(nil, translated(map[string]any{"clean": settings})).GetRootCtx().CleanCfg,
			Reqdata:  core.ToMapAny(held["reqdata"]),
			Out:      map[string]any{},
			Config:   map[string]any{"entity": map[string]any{"file": map[string]any{"links": held["links"]}}},
			Entity:   &testHeldEntity{data: held["data"]},
		}
		if result := core.ToMapAny(held["result"]); nil != result {
			ctx.Result = sdk.NewResult(result)
			ctx.Result.Text, _ = result["text"].(string)
		}
		if response := core.ToMapAny(held["response"]); nil != response {
			ctx.Response = sdk.NewResponse(response)
		}
		return ctx
	}

	for _, kind := range []string{"text", "link"} {
		kind := kind
		t.Run("clean-"+kind, func(t *testing.T) {
			runcodec(t, "clean", kind, true, func(args ...any) (any, error) {
				held := core.ToMapAny(args[0])
				return utility.Clean(holding(held), held["value"]), nil
			})
		})
	}
}

// Helper: an entity that holds a record, as a call's own does
type testHeldEntity struct {
	sdk.Entity
	data any
}

func (e *testHeldEntity) GetName() string { return "file" }
func (e *testHeldEntity) HeldData() any   { return e.data }

// Helper: test hook feature for featureHook test
type testHookFeature struct {
	*sdk.BaseFeature
	hookFn func()
}

func (f *testHookFeature) TestHook(ctx *sdk.Context) {
	if f.hookFn != nil {
		f.hookFn()
	}
}

// Helper: test init feature for featureInit test
type testInitFeature struct {
	*sdk.BaseFeature
	name   string
	active bool
	initFn func()
}

func (f *testInitFeature) GetName() string { return f.name }
func (f *testInitFeature) GetActive() bool { return f.active }
func (f *testInitFeature) Init(ctx *sdk.Context, options map[string]any) {
	if f.initFn != nil {
		f.initFn()
	}
}

// A typed slice in the call's match is a list to the struct port, so a cookie
// argument repeats its name for each item rather than sending the slice's
// text.
func TestPrepareHeadersCookieTypedSlice(t *testing.T) {
	client := sdk.TestSDK(nil, nil)
	utility := client.GetUtility()
	ctx := makeTestCtx(client, utility, nil)
	ctx.Point = map[string]any{
		"args": map[string]any{"cookie": []any{
			map[string]any{"name": "theme", "orig": "theme", "kind": "cookie"},
		}},
	}
	ctx.Reqmatch = map[string]any{"theme": []string{"dark", "x y"}}
	headers := utility.PrepareHeaders(ctx)
	if "theme=dark; theme=x%20y" != headers["cookie"] {
		t.Errorf("expected the slice as repeated pairs, got %v", headers["cookie"])
	}
}

// A typed map is a map to a cookie argument as a typed slice is a list: its
// keys go out as pairs, and replace the caller's cookies of those names.
func TestPrepareHeadersCookieTypedMap(t *testing.T) {
	client := sdk.TestSDK(nil, atPath(map[string]any{"headers": map[string]any{"Cookie": "lang=old; theme=dark"}}))
	utility := client.GetUtility()
	ctx := makeTestCtx(client, utility, nil)
	ctx.Point = map[string]any{
		"args": map[string]any{"cookie": []any{
			map[string]any{"name": "prefs", "orig": "prefs", "kind": "cookie"},
		}},
	}
	ctx.Reqmatch = map[string]any{"prefs": map[string]string{"size": "2", "lang": "en gb"}}
	headers := utility.PrepareHeaders(ctx)
	if "theme=dark; lang=en%20gb; size=2" != headers["cookie"] {
		t.Errorf("expected the map as its pairs, got %v", headers["cookie"])
	}
}

// Helper: create basic test context
func makeTestCtx(client *sdk.ProjectNameSDK, utility *sdk.Utility, overrides map[string]any) *sdk.Context {
	ctxmap := map[string]any{
		"opname":  "load",
		"client":  client,
		"utility": utility,
	}
	if overrides != nil {
		for k, v := range overrides {
			ctxmap[k] = v
		}
	}
	return utility.MakeContext(ctxmap, client.GetRootCtx())
}

// Helper: create full test context with point and match
func makeTestFullCtx(client *sdk.ProjectNameSDK, utility *sdk.Utility) *sdk.Context {
	ctx := makeTestCtx(client, utility, nil)
	ctx.Point = map[string]any{
		"parts":     []any{"items", "{id}"},
		"args":      map[string]any{"params": []any{map[string]any{"name": "id", "reqd": true}}},
		"params":    []any{"id"},
		"alias":     map[string]any{},
		"select":    map[string]any{},
		"active":    true,
		"transform": map[string]any{},
	}
	ctx.Match = map[string]any{"id": "item01"}
	ctx.Reqmatch = map[string]any{"id": "item01"}
	return ctx
}

// useVS prevents unused import error
var _ = vs.Clone

// retargetAuth rewrites the corpus's `headers` bag to the container this
// SDK's PrepareAuth writes to, and the `authorization` key inside it to the
// API's own credential name. Applied only to the prepareAuth section, so
// real header assertions elsewhere are untouched.
func retargetAuth(node any, cred *plAuthCred) any {
	switch value := node.(type) {
	case map[string]any:
		out := map[string]any{}
		for key, child := range value {
			if "headers" == key {
				bag := map[string]any{}
				inner, _ := child.(map[string]any)
				for bagkey, bagvalue := range inner {
					name := bagkey
					if "authorization" == bagkey {
						name = cred.name
					}
					bag[name] = retargetAuth(bagvalue, cred)
				}
				out[cred.where] = bag
			} else {
				out[key] = retargetAuth(child, cred)
			}
		}
		return out
	case []any:
		out := make([]any, len(value))
		for index, child := range value {
			out[index] = retargetAuth(child, cred)
		}
		return out
	}
	return node
}

// `source$` is a source built by Binary.Bytes, `bytes$` bytes; both latin1.
// A blob source is a plain one here: the platform has no blob.
func codecSourced(client *sdk.ProjectNameSDK, val any) any {
	switch v := val.(type) {
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = codecSourced(client, item)
		}
		return out
	case map[string]any:
		if text, ok := v["source$"].(string); ok {
			opts := map[string]any{}
			for _, key := range []string{"name", "type"} {
				if s, ok := v[key].(string); ok {
					opts[key] = s
				}
			}
			return client.Binary.Bytes(codecBytes(text), opts)
		}
		if text, ok := v["bytes$"].(string); ok {
			return codecBytes(text)
		}
		out := make(map[string]any, len(v))
		for k, item := range v {
			out[k] = codecSourced(client, item)
		}
		return out
	}
	return val
}

func codecBytes(latin1 string) []byte {
	out := []byte{}
	for _, r := range latin1 {
		out = append(out, byte(r))
	}
	return out
}

func codecLatin1(body any) any {
	data, ok := body.([]byte)
	if !ok {
		return body
	}
	runes := make([]rune, len(data))
	for i, b := range data {
		runes[i] = rune(b)
	}
	return string(runes)
}

// What a case that gives no option expects: this SDK's own defaults, which
// its project may set.
func ownDefaults(out, spec map[string]any) map[string]any {
	for key, val := range out {
		if node, ok := val.(map[string]any); ok {
			out[key] = ownDefaults(node, core.ToMapAny(spec[key]))
		} else {
			out[key] = spec[key]
		}
	}
	return out
}

// The options a case gives, by id or by a former path, where this SDK sets
// them, with what MakeOptions returns; an error naming an option by a former
// name names it by today's.
func translatedCorpus(spec map[string]any) {
	for _, name := range fcKeys(spec) {
		section, _ := spec[name].(map[string]any)
		setup := core.ToMapAny(core.ToMapAny(section["DEF"])["setup"])
		for key, opts := range setup {
			setup[key] = translated(core.ToMapAny(opts))
		}
		for _, group := range section {
			set, _ := core.ToMapAny(group)["set"].([]any)
			for _, item := range set {
				kase := core.ToMapAny(item)
				if nil == kase {
					continue
				}
				in := core.ToMapAny(kase["in"])
				for _, holder := range []map[string]any{core.ToMapAny(kase["ctx"]), in, core.ToMapAny(in["config"])} {
					if options, ok := holder["options"].(map[string]any); ok {
						holder["options"] = translated(options)
					}
				}
				if match := core.ToMapAny(kase["match"]); "makeOptions" == name && nil != match["out"] {
					if out, ok := match["out"].(map[string]any); ok {
						match["out"] = translated(out)
						given := len(core.ToMapAny(in["options"])) + len(core.ToMapAny(core.ToMapAny(in["config"])["options"]))
						if 0 == given {
							match["out"] = ownDefaults(translated(out), core.OPTSPEC)
						}
					}
				}
				if text, ok := kase["err"].(string); ok {
					kase["err"] = renamedText(text)
				}
			}
		}
	}
}
