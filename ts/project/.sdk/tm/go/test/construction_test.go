package sdktest

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

import (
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
