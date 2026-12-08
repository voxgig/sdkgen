package sdktest

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

import (
	"fmt"
	"net/url"
	"regexp"
	"strings"
	"testing"

	sdk "GOMODULE"
)

func constructOptions(options map[string]any) (map[string]any, error) {
	client := sdk.TestSDK(nil, nil)
	utility := client.GetUtility()
	ctx := utility.MakeContext(map[string]any{
		"options": options,
		"config": map[string]any{
			"main": map[string]any{"name": "Probe"},
			"feature": map[string]any{"secrets": map[string]any{}, "test": map[string]any{}},
			"options": map[string]any{
				"base":   "https://{region}.api.example.test",
				"server": map[string]any{"region": "eu"},
			},
			"servers": []any{
				map[string]any{"name": "production", "url": "https://{region}.api.example.test",
					"variables": map[string]any{"region": "eu"}},
				map[string]any{"name": "sandbox", "url": "https://sandbox.example.test"},
			},
			"credential": []any{"apikey", "secret"},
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
	constructRefused(t, map[string]any{}, "auth_required", "apikey and secret options", `"auth": nil`)
	constructRefused(t, map[string]any{"apikey": "k1"}, "auth_required", "the secret option")
	constructRefused(t, map[string]any{"apikey": "k1", "secret": ""}, "auth_required", "the secret option")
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
		if nil != err || c.base != opts["base"] {
			t.Errorf("%v: expected base %s, got %v %v", c.options, c.base, opts["base"], err)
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
	for _, options := range []map[string]any{
		{"auth": nil, "feature": map[string]any{"nosuch": map[string]any{"active": false}}},
		{"auth": nil, "feature": map[string]any{"nosuch": map[string]any{}}},
		{"auth": nil, "feature": map[string]any{"nosuch": on()}, "extend": []any{carrier}},
	} {
		if _, err := constructOptions(options); nil != err {
			t.Errorf("%v: expected a client, got %v", options, err)
		}
	}
}

// A base of its own, so the client takes the first scheme, not a server's.
const keylessBase = "https://keyless.example.test"

type keylessRequest struct {
	url     string
	headers map[string]string
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
func TestConstructionKeyless(t *testing.T) {
	config := sdk.MakeConfig()
	options, _ := config["options"].(map[string]any)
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
		_, err := sdk.NewProjectNameSDK(opts)
		perr, ok := err.(*sdk.ProjectNameError)
		if !ok || "auth_required" != perr.Code {
			t.Fatalf("expected an auth_required error, got %#v", err)
		}
		for _, name := range append(names, `"auth": nil`) {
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

	client, err := sdk.NewProjectNameSDK(opts)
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
