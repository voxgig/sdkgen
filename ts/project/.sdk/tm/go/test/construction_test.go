package sdktest

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

import (
	"fmt"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"testing"

	sdk "GOMODULE"
	"GOMODULE/core"
)

func constructOptions(options map[string]any) (map[string]any, error) {
	client := sdk.TestSDK(nil, nil)
	utility := client.GetUtility()
	ctx := utility.MakeContext(map[string]any{
		"options": atPath(options),
		"config": map[string]any{
			"main": map[string]any{"name": "Probe"},
			"feature": map[string]any{"secrets": map[string]any{}, "test": map[string]any{}},
			"options": atPath(map[string]any{
				"base":   "https://{region}.api.example.test",
				"server": map[string]any{"region": "eu"},
			}),
			"servers": []any{
				map[string]any{"name": "production", "url": "https://{region}.api.example.test",
					"variables": map[string]any{"region": "eu"}},
				map[string]any{"name": "sandbox", "url": "https://sandbox.example.test"},
			},
			"credential": []any{pathOf("apikey"), pathOf("secret")},
		},
	}, nil)
	ctx.Client = client
	ctx.Utility = utility
	return utility.MakeOptions(ctx)
}

func constructRefused(t *testing.T, options map[string]any, code string, words ...string) {
	t.Helper()
	_, err := constructOptions(options)
	perr, ok := err.(*sdk.ProjectNameError)
	if !ok || code != perr.Code {
		t.Fatalf("%v: expected a %s error, got %#v", options, code, err)
	}
	for _, word := range words {
		if !strings.Contains(perr.Msg, word) {
			t.Errorf("%v: the error should name %s: %s", options, word, perr.Msg)
		}
	}
}

func TestConstructionRefusesAClientWithNoCredential(t *testing.T) {
	constructRefused(t, map[string]any{}, "auth_required",
		pathOf("apikey")+" and "+pathOf("secret")+" options", `"`+pathOf("auth")+`": nil`)
	constructRefused(t, map[string]any{"apikey": "k1"}, "auth_required", "the "+pathOf("secret")+" option")
	constructRefused(t, map[string]any{"apikey": "k1", "secret": ""}, "auth_required",
		"the "+pathOf("secret")+" option")
	constructRefused(t, map[string]any{"feature": map[string]any{"secrets": map[string]any{"active": false}}},
		"auth_required")
}

func TestConstructionExemptions(t *testing.T) {
	for _, options := range []map[string]any{
		{"apikey": "k1", "secret": "s1"},
		{"auth": nil},
		{"test": map[string]any{"active": true}},
		{"feature": map[string]any{"test": map[string]any{"active": true}}},
		{"feature": map[string]any{"secrets": map[string]any{"active": true}}},
	} {
		if _, err := constructOptions(options); nil != err {
			t.Errorf("%v: expected a client, got %v", options, err)
		}
	}
}

func TestConstructionNamesAServer(t *testing.T) {
	for _, c := range []struct {
		options map[string]any
		base    string
	}{
		{map[string]any{"server": "sandbox"}, "https://sandbox.example.test"},
		{map[string]any{"server": "production"}, "https://eu.api.example.test"},
		{map[string]any{"server": "sandbox", "base": "http://localhost:9000"}, "http://localhost:9000"},
		{map[string]any{}, "https://eu.api.example.test"},
		{map[string]any{"server": map[string]any{"region": "us"}}, "https://us.api.example.test"},
	} {
		c.options["auth"] = nil
		opts, err := constructOptions(c.options)
		if base := atHome(opts)["base"]; nil != err || c.base != base {
			t.Errorf("%v: expected base %s, got %v %v", c.options, c.base, base, err)
		}
	}
	constructRefused(t, map[string]any{"auth": nil, "server": "prod"}, "server_unknown",
		"'prod'", "production, sandbox")
	constructRefused(t, map[string]any{"auth": nil, "server": "prod", "test": map[string]any{"active": true}},
		"server_unknown")
}

func TestConstructionRefusesAFeatureTheSdkDoesNotGenerate(t *testing.T) {
	on := func() map[string]any { return map[string]any{"active": true} }
	constructRefused(t, map[string]any{"auth": nil, "feature": map[string]any{"nosuch": on()}},
		"feature_unknown", "no feature is named 'nosuch'", "the SDK generates secrets, test")
	constructRefused(t, map[string]any{"auth": nil,
		"feature": []any{map[string]any{"name": "nosuch", "active": true}}}, "feature_unknown", "'nosuch'")
	constructRefused(t, map[string]any{"feature": map[string]any{"nosuch": on(), "secrets": on()}},
		"feature_unknown", "'nosuch'")
	constructRefused(t, map[string]any{"auth": nil, "clean": map[string]any{"values": "nosuch"},
		"feature": map[string]any{"nosuch": on()}}, "feature_unknown", "no feature is named '[redacted]'")

	carrier := sdk.NewBaseFeature()
	carrier.Name = "nosuch"
	cases := []map[string]any{
		{"auth": nil, "feature": map[string]any{"nosuch": map[string]any{"active": false}}},
		{"auth": nil, "feature": map[string]any{"nosuch": map[string]any{}}},
	}
	// Where this SDK retires extend, no instance can carry the name.
	if nil == core.OPTION["extend"].Retired {
		cases = append(cases,
			map[string]any{"auth": nil, "feature": map[string]any{"nosuch": on()}, "extend": []any{carrier}})
	}
	for _, options := range cases {
		if _, err := constructOptions(options); nil != err {
			t.Errorf("%v: expected a client, got %v", options, err)
		}
	}
}

// A base of its own, so the client takes the first scheme, not a server's.
const keylessBase = "https://keyless.example.test"

// The client reads its options once, from a map of its own that OptionsMap
// copies: a write into the root context's options, at any depth, or a new map
// assigned there, changes no request.
func TestConstructionAWriteIntoTheOptionsChangesNoRequest(t *testing.T) {
	sent := []string{}
	fetcher := sdk.FetcherFunc(func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		probes := []string{}
		if given, ok := fetchdef["headers"].(map[string]any); ok {
			for name := range given {
				if lower := strings.ToLower(name); strings.HasPrefix(lower, "x-probe-") {
					probes = append(probes, lower)
				}
			}
		}
		sort.Strings(probes)
		sent = append(sent, fmt.Sprintf("%t %v", strings.HasPrefix(fullurl, keylessBase), probes))
		return map[string]any{"status": 200, "ok": true,
			"json": func() (any, error) { return map[string]any{}, nil }}, nil
	})
	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": keylessBase, "auth": nil,
		"headers": map[string]any{"x-probe-a": "1"}, "utility": map[string]any{"fetcher": fetcher}}))
	if nil != err {
		t.Fatal(err)
	}
	call := func() {
		t.Helper()
		res, err := client.Direct(map[string]any{"path": "/probe", "method": "GET"})
		if nil != err || true != res["ok"] {
			t.Fatalf("the request failed: %v %v", err, res["err"])
		}
	}
	root := client.GetRootCtx()

	call()
	core.OptionWalk(root.Options, pathOf("headers")).(map[string]any)["x-probe-b"] = "2"
	call()
	written := "https://written.example.test"
	at := strings.Split(pathOf("base"), ".")
	up := root.Options
	if 1 < len(at) {
		up = core.OptionWalk(root.Options, strings.Join(at[:len(at)-1], ".")).(map[string]any)
	}
	up[at[len(at)-1]] = written
	call()
	root.Options = atPath(map[string]any{"base": written, "headers": map[string]any{"x-probe-c": "3"}})
	call()

	if 4 != len(sent) {
		t.Fatalf("expected 4 requests, got %v", sent)
	}
	for i, one := range sent {
		if "true [x-probe-a]" != one {
			t.Errorf("a write reached request %d: %s", i+1, one)
		}
	}
	held := []string{}
	for name := range core.ToMapAny(core.OptionWalk(client.OptionsMap(), pathOf("headers"))) {
		if strings.HasPrefix(name, "x-probe-") {
			held = append(held, name)
		}
	}
	if "[x-probe-a]" != fmt.Sprint(held) {
		t.Fatalf("OptionsMap holds %v", held)
	}
	if base := core.OptionWalk(client.OptionsMap(), pathOf("base")); keylessBase != base {
		t.Fatalf("OptionsMap holds base %v", base)
	}
}

type keylessRequest struct {
	url     string
	headers map[string]string
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
func TestConstructionKeyless(t *testing.T) {
	config := sdk.MakeConfig()
	options := atHome(core.ToMapAny(config["options"]))
	var scheme map[string]any
	if schemes, _ := config["schemes"].([]any); 0 < len(schemes) {
		scheme, _ = schemes[0].(map[string]any)
	}
	credential, has := scheme["credential"].([]any)
	if !has {
		credential, _ = config["credential"].([]any)
	}
	auth, has := scheme["auth"].(map[string]any)
	if !has {
		auth, _ = options["auth"].(map[string]any)
	}
	if "hmac" == scheme["kind"] {
		t.Skip("keyless: skipped, the first scheme signs, which the hmac feature does")
	}
	for _, name := range []string{"apikey", "secret"} {
		if value, _ := options[name].(string); "" != value {
			t.Skip("keyless: skipped, this SDK's config sets a credential")
		}
	}

	var sent []keylessRequest
	fetcher := sdk.FetcherFunc(func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		headers := map[string]string{}
		if given, ok := fetchdef["headers"].(map[string]any); ok {
			for name, value := range given {
				headers[strings.ToLower(name)] = fmt.Sprint(value)
			}
		}
		sent = append(sent, keylessRequest{url: fullurl, headers: headers})
		return map[string]any{"status": 200, "ok": true,
			"json": func() (any, error) { return map[string]any{}, nil }}, nil
	})
	opts := map[string]any{"base": keylessBase, "utility": map[string]any{"fetcher": fetcher}}

	if 0 < len(credential) {
		names := []string{}
		for _, one := range credential {
			names = append(names, fmt.Sprint(one))
		}
		_, err := sdk.NewProjectNameSDK(atPath(opts))
		perr, ok := err.(*sdk.ProjectNameError)
		if !ok || "auth_required" != perr.Code {
			t.Fatalf("expected an auth_required error, got %#v", err)
		}
		for _, name := range append(names, `"`+pathOf("auth")+`": nil`) {
			if !strings.Contains(perr.Msg, name) {
				t.Errorf("the error should name %s: %s", name, perr.Msg)
			}
		}
		if 0 != len(sent) {
			t.Errorf("a refused client sent %d request(s)", len(sent))
		}
		if !t.Failed() {
			fmt.Println("keyless: refused without " + strings.Join(names, ", "))
		}
		return
	}

	client, err := sdk.NewProjectNameSDK(atPath(opts))
	if nil != err {
		t.Fatalf("a client built without a credential was refused: %v", err)
	}
	res, err := client.Direct(map[string]any{"path": "/keyless", "method": "GET"})
	if nil != err || true != res["ok"] {
		t.Fatalf("the request failed: %v %v", err, res["err"])
	}
	if 1 != len(sent) {
		t.Fatalf("expected one request, got %d", len(sent))
	}

	seen := fmt.Sprintf("%s %v", sent[0].url, sent[0].headers)
	name, _ := auth["name"].(string)
	where, _ := auth["in"].(string)
	absent := []string{"authorization", "cookie"}
	if "" == where || "header" == where {
		absent = append(absent, strings.ToLower(name))
	}
	for _, header := range absent {
		if _, has := sent[0].headers[header]; has && "" != header {
			t.Errorf("%s was sent: %s", header, seen)
		}
	}
	prefixed := regexp.MustCompile(`(?i)^(basic|bearer)\b`)
	for _, value := range sent[0].headers {
		if prefixed.MatchString(value) {
			t.Errorf("a credential header was sent: %s", seen)
		}
	}
	if "query" == where && "" != name {
		if parsed, err := url.Parse(sent[0].url); nil != err || parsed.Query().Has(name) {
			t.Errorf("the credential parameter was sent: %s", seen)
		}
	}
	if !t.Failed() {
		fmt.Println("keyless: sent 1 request, no credential")
	}
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
func TestConstructionKeyless401(t *testing.T) {
	config := sdk.MakeConfig()
	options := atHome(core.ToMapAny(config["options"]))
	var scheme map[string]any
	if schemes, _ := config["schemes"].([]any); 0 < len(schemes) {
		scheme, _ = schemes[0].(map[string]any)
	}
	credential, has := scheme["credential"].([]any)
	if !has {
		credential, _ = config["credential"].([]any)
	}
	needs, has := scheme["needs"].([]any)
	if !has {
		needs, _ = config["needs"].([]any)
	}
	if "hmac" == scheme["kind"] {
		t.Skip("keyless: skipped, the first scheme signs, which the hmac feature does")
	}
	for _, name := range []string{"apikey", "secret"} {
		if value, _ := options[name].(string); "" != value {
			t.Skip("keyless: skipped, this SDK's config sets a credential")
		}
	}

	// What the transport was given last, by lower-cased name.
	given := map[string]string{}
	fetcher := sdk.FetcherFunc(func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		given = map[string]string{}
		if headers, ok := fetchdef["headers"].(map[string]any); ok {
			for name, value := range headers {
				given[strings.ToLower(name)] = fmt.Sprint(value)
			}
		}
		return map[string]any{"status": 401, "statusText": "Unauthorized",
			"headers": map[string]any{"content-type": "application/json"},
			"json":    func() any { return map[string]any{} }}, nil
	})
	point := map[string]any{"parts": []any{}, "args": map[string]any{"params": []any{}},
		"params": []any{}, "alias": map[string]any{}, "transform": map[string]any{}}

	answer := func(set map[string]any) string {
		t.Helper()
		opts := map[string]any{"base": keylessBase, "utility": map[string]any{"fetcher": fetcher}}
		for name, value := range set {
			opts[name] = value
		}
		client, err := sdk.NewProjectNameSDK(atPath(opts))
		if nil != err {
			t.Fatalf("%v: expected a client, got %v", set, err)
		}
		utility := client.GetUtility()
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
		perr, _ := ctx.Result.Err.(*sdk.ProjectNameError)
		if nil == perr || "request_status" != perr.Code {
			t.Fatalf("%v: expected a request_status error, got %#v", set, ctx.Result.Err)
		}
		if 401 != ctx.Result.Status {
			t.Fatalf("%v: expected status 401, got %d", set, ctx.Result.Status)
		}
		return perr.Msg
	}

	bare := "request: 401: Unauthorized"
	names := []string{}
	for _, name := range needs {
		names = append(names, fmt.Sprint(name))
	}
	named := strings.Join(names, " and ")
	unset := func(names []string) string {
		if 1 < len(names) {
			return ": the " + strings.Join(names, " and ") + " options are not set"
		}
		return ": the " + names[0] + " option is not set"
	}
	if 0 == len(credential) {
		want, said := bare, "no option"
		if 0 < len(needs) {
			want = bare + unset(names)
			said = named
		}
		if got := answer(map[string]any{}); want != got {
			t.Fatalf("expected %q, got %q", want, got)
		}
		fmt.Println("keyless: 401 names " + said)
		if 1 < len(names) {
			only := map[string]any{}
			for _, name := range names[1:] {
				only[homeOf(name)] = "k1"
			}
			if want, got := bare+unset(names[:1]), answer(only); want != got {
				t.Fatalf("expected %q, got %q", want, got)
			}
			fmt.Println("keyless: 401 with " + strings.Join(names[1:], " and ") + " set names " + names[0])
		}
	}
	if 0 < len(needs) {
		want := bare + ": auth is switched off for this client"
		if got := answer(map[string]any{"auth": nil}); want != got {
			t.Fatalf("expected %q, got %q", want, got)
		}
		fmt.Println("keyless: 401 with auth off says so")
	}
	keys := names
	if 0 == len(keys) {
		keys = []string{"apikey"}
	}
	set := map[string]any{}
	for _, name := range keys {
		set[homeOf(name)] = "k1"
	}
	keyed := answer(set)
	if bare != keyed {
		t.Fatalf("expected %q, got %q", bare, keyed)
	}
	fmt.Println("keyless: 401 with a credential reads " + keyed)
	if 0 < len(credential) {
		return
	}

	// The caller's own header under the scheme's name, its first letter upper
	// case: where it went out, the refusal names no option.
	auth, has := scheme["auth"].(map[string]any)
	if !has {
		auth, _ = options["auth"].(map[string]any)
	}
	name, _ := auth["name"].(string)
	where, _ := auth["in"].(string)
	// The config omits the name where it is the default.
	if "" == name && 0 < len(needs) {
		name = "authorization"
	}
	lower := strings.ToLower(name)
	if ("" != where && "header" != where) || "" == lower {
		fmt.Println("keyless: 401 with the caller's own header: none, the scheme places no header")
		return
	}
	own := strings.ToUpper(lower[:1]) + lower[1:]
	sent, read, removed := 0, 0, 0
	for _, off := range []bool{false, true} {
		set := map[string]any{"headers": map[string]any{own: "OWN01"}}
		if off {
			set["auth"] = nil
		}
		said := answer(set)
		if "OWN01" == given[lower] {
			sent++
			if bare != said {
				t.Fatalf("%s went out, yet the refusal reads %q", own, said)
			}
			read++
		} else {
			removed++
			if 0 < len(needs) && !strings.HasPrefix(said, bare+": ") {
				t.Fatalf("%s did not go out, yet the refusal reads %q", own, said)
			}
		}
	}
	suffix := ""
	if 0 < removed {
		suffix = fmt.Sprintf(", removed %d", removed)
	}
	fmt.Printf("keyless: 401 with the caller's own header: sent %d, bare %d%s\n", sent, read, suffix)
}
