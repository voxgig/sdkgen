package sdktest

// makeOptions over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, only a generated feature can be switched on, and an
// option set as sdkgen 4 set it is refused, naming how to set it now.

import (
	"encoding/base64"
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"sort"
	"strings"
	"testing"

	vs "github.com/voxgig/struct"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// The first scheme of this SDK where it places a credential, requiring each
// option it binds, as a project that requires its credential declares it.
var probeScheme = func() map[string]any {
	schemes, _ := sdk.MakeConfig()["schemes"].([]any)
	if 0 == len(schemes) {
		return nil
	}
	first := core.ToMapAny(schemes[0])
	ids := slotIds(first)
	if !placingKind(first["kind"]) || 0 == len(ids) {
		return nil
	}
	required := map[string]any{}
	for k, v := range first {
		required[k] = v
	}
	paths := []any{}
	for _, id := range ids {
		paths = append(paths, pathOf(id))
	}
	required["credential"] = paths
	return required
}()

func placingKind(kind any) bool {
	for _, one := range []string{"apikey", "bearer", "basic"} {
		if one == kind {
			return true
		}
	}
	return false
}

// The first of the servers the tests declare, by the name this SDK's own has
// where it requires one.
var probeServer = namedServer()

func namedServer() string {
	if name, _ := core.OPTION["server.name"].Example.(string); "" != name {
		return name
	}
	return "production"
}

func constructOptions(options map[string]any) (map[string]any, error) {
	return constructWith(options, nil)
}

// constructWith builds the options over the probe's config, each key of
// `over` replacing the config's own. A base or a scheme filled in here would
// replace that config's.
func constructWith(options map[string]any, over map[string]any) (map[string]any, error) {
	return constructAt(filled(asGiven(options), pathOf("base"), pathOf("auth.scheme")), over)
}

// constructAt builds options already at this SDK's paths.
func constructAt(options map[string]any, over map[string]any) (map[string]any, error) {
	client := sdk.TestSDK(nil, nil)
	utility := client.GetUtility()
	config := map[string]any{
		"main":    map[string]any{"name": "Probe"},
		"feature": map[string]any{"secrets": map[string]any{}, "test": map[string]any{}},
		"options": atPath(map[string]any{
			"base":   "https://{region}.api.example.test",
			"server": map[string]any{"variable": map[string]any{"region": "eu"}},
		}),
		"servers": []any{
			map[string]any{"name": probeServer, "url": "https://{region}.api.example.test",
				"variables": map[string]any{"region": "eu"}},
			map[string]any{"name": "sandbox", "url": "https://sandbox.example.test"},
		},
	}
	if nil != probeScheme {
		config["credential"] = probeScheme["credential"]
	}
	for k, v := range over {
		config[k] = v
	}
	ctx := utility.MakeContext(map[string]any{"options": options, "config": config}, nil)
	ctx.Client = client
	ctx.Utility = utility
	return utility.MakeOptions(ctx)
}

func constructRefused(t *testing.T, options map[string]any, code string, words ...string) {
	t.Helper()
	constructRefusedWith(t, options, nil, code, words...)
}

func constructRefusedWith(t *testing.T, options map[string]any, over map[string]any, code string,
	words ...string) {
	t.Helper()
	_, err := constructWith(options, over)
	refusedAs(t, options, err, code, words...)
}

// constructRefusedAt refuses options already at this SDK's paths.
func constructRefusedAt(t *testing.T, options map[string]any, code string, words ...string) {
	t.Helper()
	_, err := constructAt(options, nil)
	refusedAs(t, options, err, code, words...)
}

func refusedAs(t *testing.T, options map[string]any, err error, code string, words ...string) {
	t.Helper()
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

func constructed(t *testing.T, options map[string]any) map[string]any {
	t.Helper()
	opts, err := constructOptions(options)
	if nil != err {
		t.Fatalf("%v: expected a client, got %v", options, err)
	}
	return atHome(opts)
}

// Options holding each map's keys, a later map's winning.
func merged(maps ...map[string]any) map[string]any {
	out := map[string]any{}
	for _, m := range maps {
		for k, v := range m {
			out[k] = v
		}
	}
	return out
}

// The probe's config with the features this SDK generates.
func sdkFeatures() map[string]any {
	return map[string]any{"feature": sdk.MakeConfig()["feature"]}
}

func authOff() map[string]any {
	return map[string]any{"auth": map[string]any{"active": false}}
}

// Whether this SDK has an option, active.
func hasOption(id string) bool {
	entry, has := core.OPTION[id]
	return has && entry.Active
}

// Whether an option is refused as moved at a former path: a project's own list
// of them may leave one out.
func movedFrom(id string, was string) bool {
	entry := core.OPTION[id]
	return hasOption(id) && (slices.Contains(entry.Was, was) ||
		nil != entry.Earlier && was == entry.Earlier.At && "option_moved" == entry.Earlier.Code)
}

// Whether a caller can set an option: active, or one the SDK has no record of,
// which a feature an extend instance carries reads from the feature map.
func settable(id string) bool {
	entry, has := core.OPTION[id]
	return !has || entry.Active
}

func probeIds(t *testing.T) []string {
	t.Helper()
	if nil == probeScheme {
		t.Skip("no credential to require: this SDK's first scheme places none")
	}
	return slotIds(probeScheme)
}

func TestConstructionRefusesAClientWithNoCredential(t *testing.T) {
	ids := probeIds(t)
	paths := []string{}
	for _, id := range ids {
		paths = append(paths, pathOf(id))
	}
	plural := " option"
	if 1 < len(paths) {
		plural = " options"
	}
	constructRefused(t, map[string]any{}, "auth_required", "set the "+strings.Join(paths, " and ")+plural,
		"only endpoints needing no credential, set "+pathOf("auth.active")+" to false")
	if 1 < len(ids) {
		for _, second := range []any{nil, ""} {
			constructRefused(t, credential("k1", second), "auth_required", "set the "+paths[1]+" option,")
		}
		constructRefused(t, credential(nil, "p1"), "auth_required", "set the "+paths[0]+" option,")
	}
	if hasOption("feature.secrets.active") {
		constructRefused(t, map[string]any{"feature": map[string]any{"secrets": map[string]any{"active": false}}},
			"auth_required")
	}
	if settable("feature.station.active") {
		constructRefused(t, map[string]any{"feature": map[string]any{"station": map[string]any{"active": false}}},
			"auth_required")
	}
	constructRefused(t, map[string]any{"clean": map[string]any{"values": []any{"credential"}}},
		"auth_required", "requires a [redacted]")
}

func TestConstructionExemptions(t *testing.T) {
	cases := []map[string]any{authOff(), {"test": map[string]any{"active": true}}}
	if hasOption("feature.test.active") {
		cases = append(cases, map[string]any{"feature": map[string]any{"test": map[string]any{"active": true}}})
	}
	if hasOption("feature.secrets.active") {
		cases = append(cases, map[string]any{"feature": map[string]any{"secrets": map[string]any{"active": true}}})
	}
	if nil != probeScheme {
		cases = append(cases, credential("k1", "s1"))
	}
	for _, options := range cases {
		constructed(t, options)
	}
	if active := walk(constructed(t, authOff()), "auth.active"); false != active {
		t.Fatalf("auth.active must stay false, got %v", active)
	}
}

// Station places the credential at the transport, as secrets does: generated,
// or carried by an extend instance, which is how station adopts a client.
func TestConstructionAnActiveStationExemptsIt(t *testing.T) {
	probeIds(t)
	if !settable("feature.station.active") {
		t.Skip("this SDK's project switches the station option off")
	}
	on := map[string]any{"feature": map[string]any{"station": map[string]any{"active": true}}}
	stationed := map[string]any{"feature": map[string]any{"secrets": map[string]any{},
		"station": map[string]any{}, "test": map[string]any{}}}
	if _, err := constructWith(on, stationed); nil != err {
		t.Fatalf("an active station should construct, got %v", err)
	}
	constructRefusedWith(t, map[string]any{"feature": map[string]any{"station": map[string]any{"active": false}}},
		stationed, "auth_required")
	constructRefused(t, on, "feature_unknown", "no feature is named 'station'")
	if nil == core.OPTION["extend"].Retired {
		carrier := sdk.NewBaseFeature()
		carrier.Name = "station"
		constructed(t, merged(on, map[string]any{"extend": []any{carrier}}))
	}
	if name := resolver(atPath(on)); "station" != name {
		t.Fatalf("an active station should resolve the credential, got %q", name)
	}
	off := map[string]any{"feature": map[string]any{"station": map[string]any{"active": false}}}
	if name := resolver(atPath(off)); "" != name {
		t.Fatalf("a station switched off should resolve nothing, got %q", name)
	}
}

func TestConstructionNamesAServer(t *testing.T) {
	for _, c := range []struct {
		options map[string]any
		base    string
	}{
		{map[string]any{"server": map[string]any{"name": "sandbox"}}, "https://sandbox.example.test"},
		{map[string]any{"server": map[string]any{"name": probeServer}}, "https://eu.api.example.test"},
		{map[string]any{"server": map[string]any{"name": "sandbox"}, "base": "http://localhost:9000"},
			"http://localhost:9000"},
		{map[string]any{}, "https://eu.api.example.test"},
		{map[string]any{"server": map[string]any{"variable": map[string]any{"region": "us"}}},
			"https://us.api.example.test"},
	} {
		opts := constructed(t, merged(c.options, authOff()))
		if base := opts["base"]; c.base != base {
			t.Errorf("%v: expected base %s, got %v", c.options, c.base, base)
		}
	}
	if name := walk(constructed(t, merged(map[string]any{"server": map[string]any{"name": "sandbox"}},
		authOff())), "server.name"); "sandbox" != name {
		t.Errorf("the option keeps the server's name, got %v", name)
	}
	for _, extra := range []map[string]any{{}, {"test": map[string]any{"active": true}}} {
		constructRefused(t, merged(map[string]any{"server": map[string]any{"name": "prod"}}, extra, authOff()),
			"server_unknown", "'prod'", probeServer+", sandbox")
	}
	constructRefused(t, merged(map[string]any{"server": map[string]any{"name": 5}}, authOff()),
		"options_invalid", pathOf("server.name"))
}

// A variable no one fills is refused, naming where to set it, and test mode
// fills it.
func TestConstructionServerVariableRequired(t *testing.T) {
	over := map[string]any{"servers": []any{map[string]any{"name": "edge", "url": "https://{zone}.edge.example.test",
		"variables": map[string]any{"zone": ""}}}}
	options := merged(map[string]any{"server": map[string]any{"name": "edge"}}, authOff())
	constructRefusedWith(t, options, over, "server_var_required",
		"Probe: the server variable 'zone' is required: the API base URL is 'https://{zone}.edge.example.test'",
		"pass { "+strings.ReplaceAll(pathOf("server.variable"), ".", ": { ")+": { zone: '...' } }")
	opts, err := constructWith(merged(options, map[string]any{"test": map[string]any{"active": true}}), over)
	if base := atHome(opts)["base"]; nil != err || "https://test-zone.edge.example.test" != base {
		t.Fatalf("test mode should fill test-zone: %v %v", base, err)
	}
}

func TestConstructionRefusesAFeatureTheSdkDoesNotGenerate(t *testing.T) {
	on := func() map[string]any { return map[string]any{"active": true} }
	constructRefused(t, merged(map[string]any{"feature": map[string]any{"nosuch": on()}}, authOff()),
		"feature_unknown", "no feature is named 'nosuch'", "the SDK generates secrets, test")
	constructRefused(t, merged(map[string]any{
		"feature": []any{map[string]any{"name": "nosuch", "active": true}}}, authOff()), "feature_unknown", "'nosuch'")
	constructRefused(t, map[string]any{"feature": map[string]any{"nosuch": on(), "secrets": on()}},
		"feature_unknown", "'nosuch'")
	constructRefused(t, merged(map[string]any{"clean": map[string]any{"values": []any{"nosuch"}},
		"feature": map[string]any{"nosuch": on()}}, authOff()), "feature_unknown", "no feature is named '[redacted]'")

	carrier := sdk.NewBaseFeature()
	carrier.Name = "nosuch"
	cases := []map[string]any{
		merged(map[string]any{"feature": map[string]any{"nosuch": map[string]any{"active": false}}}, authOff()),
		merged(map[string]any{"feature": map[string]any{"nosuch": map[string]any{}}}, authOff()),
	}
	// Where this SDK retires extend, no instance can carry the name.
	if nil == core.OPTION["extend"].Retired {
		cases = append(cases,
			merged(map[string]any{"feature": map[string]any{"nosuch": on()}, "extend": []any{carrier}}, authOff()))
	}
	for _, options := range cases {
		constructed(t, options)
	}
}

// A client outside test mode has to set a required option, and one of a
// feature's only where it turns the feature on, however it does.
func TestConstructionARequiredOption(t *testing.T) {
	required := []*core.OptionEntry{}
	for _, entry := range core.OPTION {
		if entry.Required {
			required = append(required, entry)
		}
	}
	if 0 == len(required) {
		t.Skip("this SDK requires no option")
	}
	sort.Slice(required, func(i, j int) bool { return required[i].Slot < required[j].Slot })
	at := func(name string) string { return pathOf("feature." + name + ".active") }
	given := func(testmode bool, on ...string) map[string]any {
		opts := asGiven(merged(map[string]any{"base": "https://required.example.test"}, authOff()))
		for _, name := range on {
			place(opts, at(name), true)
		}
		if testmode {
			place(opts, core.OPTION["test.active"].Path, true)
		}
		return opts
	}
	// The config as a model that turns the feature on leaves it.
	switched := func(name string) map[string]any {
		config := sdk.MakeConfig()
		if inside, ok := strings.CutPrefix(at(name), pathOf("feature")+"."+name+"."); ok {
			place(config, "feature."+name+".options."+inside, true)
		} else {
			place(config, "options."+at(name), true)
		}
		return config
	}

	// A test client is refused for none, and shows which start with no value.
	names := []string{}
	for _, entry := range required {
		if "" != entry.Feature && "test" != entry.Feature && !slices.Contains(names, entry.Feature) {
			names = append(names, entry.Feature)
		}
	}
	held, err := constructAt(given(true, names...), sdk.MakeConfig())
	if nil != err {
		t.Fatalf("a test client should construct, got %v", err)
	}
	starts, err := constructAt(given(true), sdk.MakeConfig())
	if nil != err {
		t.Fatalf("a test client should construct, got %v", err)
	}
	unset := slices.DeleteFunc(required, func(entry *core.OptionEntry) bool {
		val := walk(held, entry.Path)
		return nil != val && "" != val
	})
	own := slices.DeleteFunc(slices.Clone(names), func(name string) bool { return true != walk(starts, at(name)) })

	refused, created := 0, 0
	judge := func(options map[string]any, config map[string]any, on ...string) {
		t.Helper()
		i := slices.IndexFunc(unset, func(entry *core.OptionEntry) bool {
			return "" == entry.Feature || slices.Contains(on, entry.Feature)
		})
		_, err := constructAt(options, config)
		if i < 0 {
			if nil != err {
				t.Errorf("%v: expected a client, got %v", options, err)
			}
			created++
			return
		}
		refusedAs(t, options, err, "option_required", ": the "+unset[i].Path+" option is required")
		refused++
	}

	judge(given(false), sdk.MakeConfig(), own...)
	for _, name := range names {
		others := slices.DeleteFunc(slices.Clone(own), func(one string) bool { return name == one })
		with := append(slices.Clone(others), name)
		off := func() map[string]any {
			opts := given(false)
			place(opts, at(name), false)
			return opts
		}
		judge(given(false, name), sdk.MakeConfig(), with...)
		judge(given(false), switched(name), with...)
		judge(off(), sdk.MakeConfig(), others...)
		judge(off(), switched(name), others...)
		if at(name) == pathOf("feature")+"."+name+".active" {
			listed := given(false)
			place(listed, pathOf("feature"), []any{map[string]any{"name": name, "active": true}}, true)
			judge(listed, sdk.MakeConfig(), with...)
		}
	}
	fmt.Printf("required: refused %d client(s), created %d with its feature off\n", refused, created)
}

// Every option a caller set as sdkgen 4 set it is refused before validation,
// naming how to set it now.
func TestConstructionRefusesAnOptionInItsEarlierForm(t *testing.T) {
	says := func(t *testing.T, options map[string]any, code string, text string) {
		t.Helper()
		constructRefused(t, options, code, "Probe: the "+text)
	}
	feature := func(name string, opts map[string]any) map[string]any {
		return map[string]any{"feature": map[string]any{name: opts}}
	}

	// How many of the given options this SDK refuses as moved, each naming its path now.
	type given struct {
		options map[string]any
		was, id string
	}
	moved := func(t *testing.T, cases ...given) int {
		t.Helper()
		count := 0
		for _, c := range cases {
			if movedFrom(c.id, c.was) {
				says(t, c.options, "option_moved", c.was+" option has moved: set "+pathOf(c.id)+" instead")
				count++
			}
		}
		return count
	}

	t.Run("a moved option names its path now", func(t *testing.T) {
		if 0 == moved(t,
			given{map[string]any{"prefix": "/v1"}, "prefix", "path.prefix"},
			given{map[string]any{"suffix": ".json"}, "suffix", "path.suffix"},
			given{map[string]any{"maxBuffer": 10}, "maxBuffer", "limit.buffer"},
			given{map[string]any{"server": "sandbox"}, "server", "server.name"},
			given{map[string]any{"server": map[string]any{"region": "us"}}, "server", "server.variable"},
		) {
			t.Skip("this SDK lists no former path of these options")
		}
	})

	t.Run("a feature option at its source key names its path now, in either form of feature", func(t *testing.T) {
		if 0 == moved(t,
			given{feature("retry", map[string]any{"active": true, "retries": 3}),
				"feature.retry.retries", "feature.retry.count"},
			given{map[string]any{"feature": []any{map[string]any{"name": "retry", "active": true, "retries": 3}}},
				"feature.retry.retries", "feature.retry.count"},
			given{feature("retry", map[string]any{"maxDelay": 9}),
				"feature.retry.maxDelay", "feature.retry.delay.max"},
			given{feature("proxy", map[string]any{"noProxy": []any{"x"}}),
				"feature.proxy.noProxy", "feature.proxy.bypass"},
			given{feature("binary", map[string]any{"maxBytes": 9}),
				"feature.binary.maxBytes", "feature.binary.size.max"},
			given{feature("test", map[string]any{"net": map[string]any{"failTimes": 1}}),
				"feature.test.net.failTimes", "feature.test.net.fail.times"},
		) {
			t.Skip("this SDK lists no source key of these feature options")
		}
	})

	t.Run("a secrets credential moved to the client options names it", func(t *testing.T) {
		exchange := func(key string) map[string]any {
			return feature("secrets", map[string]any{"exchange": map[string]any{key: "c1"}})
		}
		if 0 == moved(t,
			given{exchange("refresh"), "feature.secrets.exchange.refresh", "refresh"},
			given{exchange("clientid"), "feature.secrets.exchange.clientid", "client.id"},
			given{exchange("clientsecret"), "feature.secrets.exchange.clientsecret", "client.secret"},
			given{exchange("scope"), "feature.secrets.exchange.scope", "client.scope"},
		) {
			t.Skip("this SDK does not generate the secrets feature")
		}
	})

	// A former path that several options list names each of them.
	t.Run("a former path two options list names each", func(t *testing.T) {
		listed := map[string][]string{}
		for id, entry := range core.OPTION {
			if !entry.Active || strings.HasPrefix(entry.Path, "feature.") || strings.HasPrefix(entry.Path, "utility.") {
				continue
			}
			for _, was := range entry.Was {
				listed[was] = append(listed[was], id)
			}
		}
		formers := []string{}
		for was, ids := range listed {
			if 1 < len(ids) {
				formers = append(formers, was)
			}
		}
		if 0 == len(formers) {
			t.Skip("no former path of this SDK names two options")
		}
		sort.Strings(formers)
		was := formers[0]
		_, err := constructOptions(map[string]any{was: "k1"})
		perr, ok := err.(*sdk.ProjectNameError)
		if !ok || "option_moved" != perr.Code || !strings.Contains(perr.Msg, "the "+was+" option has moved: set ") {
			t.Fatalf("%s: expected an option_moved error, got %#v", was, err)
		}
		for _, id := range listed[was] {
			if !strings.Contains(perr.Msg, pathOf(id)) || !strings.Contains(perr.Msg, " or ") {
				t.Errorf("%s: the error should name %s: %s", was, pathOf(id), perr.Msg)
			}
		}
		fmt.Println("moved: " + perr.Msg)
	})

	// The reason is the table's: an option at its own path, or at a former path
	// no active option lists, with the reason of the first in slot order.
	t.Run("a credential option no scheme reads is refused as unused", func(t *testing.T) {
		ordered := []*core.OptionEntry{}
		listed := map[string]bool{}
		for _, entry := range core.OPTION {
			ordered = append(ordered, entry)
			for _, was := range entry.Was {
				listed[was] = listed[was] || entry.Active
			}
		}
		sort.Slice(ordered, func(i, j int) bool { return ordered[i].Slot < ordered[j].Slot })
		unused := map[string]string{}
		for _, entry := range ordered {
			if nil == entry.Unused {
				continue
			}
			for _, at := range append([]string{entry.Path}, entry.Was...) {
				if _, have := unused[at]; !have && !listed[at] {
					unused[at] = *entry.Unused
				}
			}
		}
		if 0 == len(unused) {
			t.Skip("this SDK's option table marks no option unused")
		}
		paths := []string{}
		for at := range unused {
			paths = append(paths, at)
		}
		sort.Strings(paths)
		for _, at := range paths {
			options := map[string]any{}
			place(options, at, "K")
			constructRefusedAt(t, options, "option_unused", "Probe: the "+at+" option is not used: "+unused[at])
		}
		fmt.Printf("unused: %d path(s) refused\n", len(unused))
	})

	// At its own path, which stays where it was when the option above it moved.
	t.Run("a retired option is refused with its reason", func(t *testing.T) {
		ids := []string{}
		for id, entry := range core.OPTION {
			if nil != entry.Retired {
				ids = append(ids, id)
			}
		}
		if 0 == len(ids) {
			t.Skip("this SDK's option table retires no option")
		}
		sort.Strings(ids)
		for _, id := range ids {
			entry := core.OPTION[id]
			options := map[string]any{}
			place(options, entry.Path, "K")
			constructRefusedAt(t, options, "option_retired",
				"Probe: the "+entry.Path+" option is retired: "+*entry.Retired)
		}
		fmt.Printf("retired: %d option(s) refused\n", len(ids))
	})

	t.Run("an option of its former type is refused, showing the type now", func(t *testing.T) {
		says(t, map[string]any{"auth": nil}, "option_retyped",
			pathOf("auth")+" option is a map now: pass { active: false } in place of null")
		says(t, map[string]any{"allow": map[string]any{"method": "GET,POST"}}, "option_retyped",
			pathOf("allow.method")+" option is a list now: pass ['GET', 'POST'] in place of 'GET,POST'")
		says(t, map[string]any{"allow": map[string]any{"op": "load,list"}}, "option_retyped",
			pathOf("allow.op")+" option is a list now: pass ['load', 'list'] in place of 'load,list'")
		says(t, map[string]any{"clean": map[string]any{"keys": "key,secret"}}, "option_retyped",
			pathOf("clean.keys")+" option is a list now: pass ['key', 'secret'] in place of 'key,secret'")
		says(t, map[string]any{"clean": map[string]any{"values": "one,two"}}, "option_retyped",
			pathOf("clean.values")+" option is a list now: pass ['one', 'two'] in place of 'one,two'")
		says(t, map[string]any{"clean": map[string]any{"hint": "2"}}, "option_retyped",
			pathOf("clean.hint")+" option is an integer now: pass 2 in place of '2'")
		says(t, map[string]any{"clean": map[string]any{"min": "4"}}, "option_retyped",
			pathOf("clean.min")+" option is an integer now: pass 4 in place of '4'")
		if hasOption("feature.netsim.latency") {
			says(t, feature("netsim", map[string]any{"latency": 20}), "option_retyped",
				pathOf("feature.netsim.latency")+" option is a map now: pass { min: 20, max: 20 } in place of 20")
		}
		if hasOption("feature.test.net.latency") {
			says(t, feature("test", map[string]any{"net": map[string]any{"latency": 20}}), "option_retyped",
				pathOf("feature.test.net.latency")+" option is a map now: pass { min: 20, max: 20 } in place of 20")
		}
		if hasOption("feature.proxy.bypass") {
			says(t, feature("proxy", map[string]any{"bypass": "localhost"}), "option_retyped",
				pathOf("feature.proxy.bypass")+" option is a list now: pass ['localhost', '.internal'] in place of "+
					"'localhost,.internal'")
		}
	})

	t.Run("the form now constructs", func(t *testing.T) {
		features := map[string]any{}
		if hasOption("feature.retry.count") {
			features["retry"] = map[string]any{"active": true, "count": 3, "delay": map[string]any{"max": 9}}
		}
		if hasOption("feature.netsim.latency") {
			features["netsim"] = map[string]any{"latency": map[string]any{"min": 1, "max": 2}}
		}
		if hasOption("feature.proxy.bypass") {
			features["proxy"] = map[string]any{"bypass": []any{"localhost"}}
		}
		given := merged(authOff(), map[string]any{
			"path": map[string]any{"prefix": "/v1"}, "limit": map[string]any{"buffer": 10},
			"allow":   map[string]any{"method": []any{"get"}},
			"clean":   map[string]any{"keys": []any{"key"}, "hint": 2, "min": 4},
			"feature": features})
		made, err := constructWith(given, sdkFeatures())
		if nil != err {
			t.Fatalf("%v: expected a client, got %v", given, err)
		}
		opts := atHome(made)
		if "/v1" != walk(opts, "path.prefix") || "[get]" != fmt.Sprint(walk(opts, "allow.method")) {
			t.Fatalf("the form now was not kept: %v", opts)
		}
		if hasOption("feature.netsim.latency") {
			if latency := fmt.Sprint(walk(opts, "feature.netsim.latency")); "map[max:2 min:1]" != latency {
				t.Fatalf("the latency was not kept: %s", latency)
			}
		}
	})

	t.Run("a value the spec does not admit is invalid", func(t *testing.T) {
		if hasOption("extend") {
			constructRefused(t, map[string]any{"extend": "x"}, "options_invalid", pathOf("extend"))
		}
		constructRefused(t, map[string]any{"nosuch": "x"}, "options_invalid",
			"Unexpected keys at field <root>: nosuch")
	})

	t.Run("test.active switches the test feature on", func(t *testing.T) {
		if !hasOption("feature.test.active") {
			t.Skip("this SDK does not generate the test feature")
		}
		if on := walk(constructed(t, map[string]any{"test": map[string]any{"active": true}}),
			"feature.test.active"); true != on {
			t.Fatalf("test.active should switch the test feature on, got %v", on)
		}
	})
}

// A feature that starts has the settings the model gives it, whether its
// switch alone is given or the model starts it, and wherever this SDK sets the
// switch.
func TestConstructionAFeatureThatStartsHasTheModelsSettings(t *testing.T) {
	features := core.ToMapAny(sdk.MakeConfig()["feature"])
	at := func(name string) string { return pathOf("feature." + name + ".active") }
	switches := []string{""}
	for name := range features {
		switches = append(switches, name)
	}
	held := 0
	for _, on := range switches {
		given := asGiven(merged(map[string]any{"base": "https://required.example.test"}, authOff()))
		if "" != on {
			place(given, at(on), true)
		}
		options := filled(given)
		out, err := constructAt(options, sdk.MakeConfig())
		if nil != err {
			t.Fatalf("%s: %v", on, err)
		}
		for name, own := range features {
			if true != walk(out, at(name)) {
				continue
			}
			for key, value := range core.ToMapAny(core.ToMapAny(own)["options"]) {
				path := pathOf("feature") + "." + name + "." + key
				if "active" == key || nil != walk(options, path) {
					continue
				}
				if want, got := vs.Jsonify(value), vs.Jsonify(walk(out, path)); want != got {
					t.Errorf("%s: %s, want %s", path, got, want)
				}
				held++
			}
		}
	}
	fmt.Printf("features: a client held %d setting(s) of the model\n", held)
}

// A list option replaces the default whole: a merge by index would keep the
// default's tail.
func TestConstructionAListReplacesItsDefault(t *testing.T) {
	list := func(opts map[string]any, path string) string { return fmt.Sprint(walk(opts, path)) }
	if got := list(constructed(t, merged(authOff(),
		map[string]any{"allow": map[string]any{"method": []any{"get"}}})), "allow.method"); "[get]" != got {
		t.Errorf("allow.method: %s", got)
	}
	if got := list(constructed(t, merged(authOff(),
		map[string]any{"clean": map[string]any{"keys": []any{"k"}}})), "clean.keys"); "[k]" != got {
		t.Errorf("clean.keys: %s", got)
	}
	if got := list(constructed(t, authOff()), "allow.method"); "[GET PUT POST PATCH DELETE OPTIONS]" != got {
		t.Errorf("the default allow.method: %s", got)
	}
	if hasOption("feature.retry.statuses") {
		opts, err := constructWith(merged(authOff(), map[string]any{"feature": map[string]any{
			"retry": map[string]any{"active": true, "statuses": []any{503}}}}), sdkFeatures())
		if got := list(atHome(opts), "feature.retry.statuses"); nil != err || "[503]" != got {
			t.Errorf("feature.retry.statuses: %s %v", got, err)
		}
	}
	over := map[string]any{"options": atPath(map[string]any{
		"allow": map[string]any{"method": []any{"GET", "POST", "PUT"}}})}
	for _, c := range []struct {
		given map[string]any
		want  string
	}{{map[string]any{"allow": map[string]any{"method": []any{"DELETE"}}}, "[DELETE]"}, {map[string]any{}, "[GET POST PUT]"}} {
		opts, err := constructWith(merged(authOff(), c.given), over)
		if got := list(atHome(opts), "allow.method"); nil != err || c.want != got {
			t.Errorf("%v over the config's own list: %s %v", c.given, got, err)
		}
	}
}

// Each map an option with a default sits in: an empty one is filled, and a
// value of another kind is refused, never replaced by the defaults. So is one
// in place of the feature map that test mode switches the mock on in.
func TestConstructionRefusesAValueGivenWhereAnOptionTakesAMap(t *testing.T) {
	typed := []*core.OptionEntry{}
	seen := map[string]bool{}
	maps := []string{}
	for _, entry := range core.OPTION {
		if !entry.Active || nil == entry.Default {
			continue
		}
		typed = append(typed, entry)
		keys := strings.Split(entry.Path, ".")
		for i := 1; i < len(keys); i++ {
			if path := strings.Join(keys[:i], "."); !seen[path] {
				seen[path] = true
				maps = append(maps, path)
			}
		}
	}
	sort.Strings(maps)
	if 0 == len(maps) {
		t.Fatal("this SDK's table has no option with a default inside a map")
	}

	for _, path := range maps {
		given := map[string]any{}
		place(given, path, map[string]any{})
		place(given, pathOf("auth.active"), false)
		opts, err := constructAt(given, nil)
		if nil != err {
			t.Fatalf("%v: expected a client, got %v", given, err)
		}
		for _, entry := range typed {
			if strings.HasPrefix(entry.Path, path+".") &&
				fmt.Sprint(entry.Default) != fmt.Sprint(walk(opts, entry.Path)) {
				t.Errorf("%s: the default was not filled: %v", entry.Path, walk(opts, entry.Path))
			}
		}
	}

	cases := []map[string]any{}
	for _, path := range maps {
		for _, value := range []any{123, "x"} {
			given := map[string]any{}
			place(given, path, value)
			cases = append(cases, given)
		}
	}
	for _, path := range []string{core.OPTION["feature"].Path, pathOf("feature.test")} {
		given := map[string]any{}
		place(given, path, 5)
		place(given, core.OPTION["test.active"].Path, true)
		cases = append(cases, given)
	}
	for _, given := range cases {
		_, err := constructAt(given, nil)
		refusedAs(t, given, err, "options_invalid")
	}
	fmt.Printf("construction: refused %d value(s) given where a map is expected\n", len(cases))
}

// Each scheme a set sends alone, placing a credential, sends it from the
// options its slots bind, as the scheme's kind writes it.
func TestConstructionACredentialIsSentThroughItsBinding(t *testing.T) {
	where := func(s map[string]any) string {
		if in, _ := core.ToMapAny(s["auth"])["in"].(string); "" != in {
			return in
		}
		return "header"
	}
	kinds := []string{}
	for _, set := range configSets() {
		inset := core.SetSchemes(set)
		if 1 != len(inset) || !placingKind(inset[0]["kind"]) {
			continue
		}
		s := inset[0]
		opts := schemeCredential(s, "k1", "s1")
		if name, _ := s["name"].(string); "" != name {
			opts["auth"] = map[string]any{"scheme": name}
		}
		client := sdk.TestSDK(nil, atPath(opts))
		fetchdef, err := client.Prepare(map[string]any{"path": "/"})
		if nil != err {
			t.Fatalf("%v: prepare failed: %v", s["name"], err)
		}
		auth := core.ToMapAny(walk(client.Options(), pathOf("auth")))
		name, _ := auth["name"].(string)
		// The config omits the name where it is the default.
		if "" == name && "header" == where(s) {
			name = "authorization"
		}
		prefix, _ := auth["prefix"].(string)
		value := "k1"
		if "basic" == s["kind"] {
			value = base64.StdEncoding.EncodeToString([]byte("k1:s1"))
		}
		if "" != prefix && "header" == where(s) {
			value = prefix + " " + value
		}
		got := ""
		switch where(s) {
		case "query":
			if parsed, err := url.Parse(fmt.Sprint(fetchdef["url"])); nil == err {
				got = parsed.Query().Get(name)
			}
		case "cookie":
			cookie := fmt.Sprint(core.ToMapAny(fetchdef["headers"])["cookie"])
			for _, piece := range strings.Split(cookie, ";") {
				if key, val, _ := strings.Cut(strings.TrimSpace(piece), "="); name == key {
					got = val
				}
			}
		default:
			for header, val := range core.ToMapAny(fetchdef["headers"]) {
				if strings.EqualFold(header, name) {
					got = fmt.Sprint(val)
				}
			}
		}
		if value != got {
			t.Errorf("%v (%v): expected %q at %s %s, got %q", s["name"], s["kind"], value, where(s), name, got)
		}
		kinds = append(kinds, fmt.Sprint(s["kind"]))
	}
	if 0 == len(kinds) {
		t.Skip("this SDK declares no scheme placing a credential that a set sends alone")
	}
	if !t.Failed() {
		fmt.Println("binding: a credential sent through " + strings.Join(kinds, ", "))
	}
}

// A base of its own, so the client takes the first scheme, not a server's.
const keylessBase = "https://keyless.example.test"

// The client reads its options once, from a map of its own that Options()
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
	// A project may start cache for every client, which would answer the repeats.
	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": keylessBase, "auth": map[string]any{"active": false},
		"headers": map[string]any{"x-probe-a": "1"}, "utility": map[string]any{"fetcher": fetcher},
		"feature": map[string]any{"cache": map[string]any{"active": false}}}))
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
	for name := range core.ToMapAny(core.OptionWalk(client.Options(), pathOf("headers"))) {
		if strings.HasPrefix(name, "x-probe-") {
			held = append(held, name)
		}
	}
	if "[x-probe-a]" != fmt.Sprint(held) {
		t.Fatalf("Options holds %v", held)
	}
	if base := core.OptionWalk(client.Options(), pathOf("base")); keylessBase != base {
		t.Fatalf("Options holds base %v", base)
	}
}

// Whether the config itself sets a credential the first set reads.
func keylessConfigured(options map[string]any) bool {
	for _, id := range credentialIds() {
		if value, _ := walk(options, homeOf(pathOf(id))).(string); "" != value {
			return true
		}
	}
	return false
}

// The active feature that resolves the credential, in these options, or "".
func resolver(options map[string]any) string {
	for _, name := range []string{"secrets", "station"} {
		if true == core.OptionWalk(options, pathOf("feature."+name+".active")) {
			return name
		}
	}
	return ""
}

// A config that starts such a feature leaves the keyless tests nothing to prove.
func skipResolved(t *testing.T) {
	t.Helper()
	client, err := sdk.NewProjectNameSDK(atPath(map[string]any{"base": keylessBase,
		"auth": map[string]any{"active": false}}))
	if nil != err {
		t.Fatal(err)
	}
	if name := resolver(client.Options()); "" != name {
		t.Skip("keyless: skipped, the " + name + " feature resolves the credential")
	}
}

type keylessRequest struct {
	url     string
	headers map[string]string
}

// The first set of schemes a client chooses between; none where the SDK
// places no credential.
func firstSet() map[string]any {
	if sets := configSets(); 0 < len(sets) {
		return sets[0]
	}
	return nil
}

// The options the first set reads, else the first scheme's.
func credentialIds() []string {
	if first := firstSet(); nil != first {
		return setIds(first)
	}
	schemes, _ := sdk.MakeConfig()["schemes"].([]any)
	if 0 < len(schemes) {
		return slotIds(core.ToMapAny(schemes[0]))
	}
	return nil
}

// A header name in lower case, and with its first letter upper case.
func spellings(name string) []string {
	lower := strings.ToLower(name)
	return []string{lower, strings.ToUpper(lower[:1]) + lower[1:]}
}

// Each header of a request, by lower-cased name, a name spelled twice joined.
func lowered(fetchdef map[string]any) map[string]string {
	given := core.ToMapAny(fetchdef["headers"])
	out := map[string]string{}
	for _, key := range vs.KeysOf(given) {
		name, value := strings.ToLower(key), fmt.Sprint(given[key])
		if prior, has := out[name]; has {
			value = prior + ", " + value
		}
		out[name] = value
	}
	return out
}

func whereOf(scheme map[string]any) string {
	if where, _ := core.ToMapAny(scheme["auth"])["in"].(string); "" != where {
		return where
	}
	return "header"
}

// The config omits the name where it is the default.
func nameOf(scheme map[string]any) string {
	if name, _ := core.ToMapAny(scheme["auth"])["name"].(string); "" != name {
		return name
	}
	return "Authorization"
}

func schemeAt(where string, name string) map[string]any {
	return map[string]any{"auth": map[string]any{"in": where, "name": name}}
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

// What the first set is refused without (`credential`) and the options that
// set it (`option`), by path; with no set, the first scheme's, else the config's.
func firstPaths(key string, legacy string) []string {
	out := []string{}
	if first := firstSet(); nil != first {
		list, _ := first[key].([]any)
		for _, id := range list {
			out = append(out, core.OptionPath(fmt.Sprint(id)))
		}
		return out
	}
	config := sdk.MakeConfig()
	list, has := []any{}, false
	if schemes, _ := config["schemes"].([]any); 0 < len(schemes) {
		list, has = core.ToMapAny(schemes[0])[legacy].([]any)
	}
	if !has {
		list, _ = config[legacy].([]any)
	}
	for _, path := range list {
		out = append(out, fmt.Sprint(path))
	}
	return out
}

// Whether the first set, else the first scheme, signs.
func firstSigns() bool {
	schemes := core.SetSchemes(firstSet())
	if nil == firstSet() {
		if list, _ := sdk.MakeConfig()["schemes"].([]any); 0 < len(list) {
			schemes = []map[string]any{core.ToMapAny(list[0])}
		}
	}
	for _, scheme := range schemes {
		if "hmac" == scheme["kind"] {
			return true
		}
	}
	return false
}

// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.
func TestConstructionKeyless(t *testing.T) {
	config := sdk.MakeConfig()
	options := atHome(core.ToMapAny(config["options"]))
	required := firstPaths("credential", "credential")
	placingSchemes := []map[string]any{}
	if first := firstSet(); nil != first {
		for _, scheme := range core.SetSchemes(first) {
			if "hmac" != scheme["kind"] {
				placingSchemes = append(placingSchemes, scheme)
			}
		}
	} else {
		placingSchemes = append(placingSchemes, map[string]any{"auth": options["auth"]})
	}
	if firstSigns() {
		t.Skip("keyless: skipped, the first scheme signs, which the hmac feature does")
	}
	skipResolved(t)
	if keylessConfigured(options) {
		t.Skip("keyless: skipped, this SDK's config sets a credential")
	}

	var sent []keylessRequest
	fetcher := sdk.FetcherFunc(func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		sent = append(sent, keylessRequest{url: fullurl, headers: lowered(fetchdef)})
		return map[string]any{"status": 200, "ok": true,
			"json": func() (any, error) { return map[string]any{}, nil }}, nil
	})
	opts := map[string]any{"base": keylessBase, "utility": map[string]any{"fetcher": fetcher}}

	if 0 < len(required) {
		names := required
		_, err := sdk.NewProjectNameSDK(atPath(opts))
		perr, ok := err.(*sdk.ProjectNameError)
		if !ok || "auth_required" != perr.Code {
			t.Fatalf("expected an auth_required error, got %#v", err)
		}
		for _, name := range append(names, "set "+pathOf("auth.active")+" to false") {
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
	for _, scheme := range placingSchemes {
		auth := core.ToMapAny(scheme["auth"])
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
		if "query" == where && "" != name {
			if parsed, err := url.Parse(sent[0].url); nil != err || parsed.Query().Has(name) {
				t.Errorf("the credential parameter was sent: %s", seen)
			}
		}
	}
	prefixed := regexp.MustCompile(`(?i)^(basic|bearer)\b`)
	for _, value := range sent[0].headers {
		if prefixed.MatchString(value) {
			t.Errorf("a credential header was sent: %s", seen)
		}
	}
	if !t.Failed() {
		fmt.Println("keyless: sent 1 request, no credential")
	}
}

// What an unauthorized answer says where the first set lacks these options, and
// the feature that would place a credential for one of its schemes.
func unset(names []string) string {
	listed, are, and := names[0], " option is", " and"
	if last := len(names) - 1; 0 < last {
		listed, are, and = strings.Join(names[:last], ", ")+" and "+names[last], " options are", ", and"
	}
	said := ": the " + listed + are + " not set"
	for _, scheme := range core.SetSchemes(firstSet()) {
		if feature, _ := scheme["feature"].(string); "" != feature && slices.ContainsFunc(idPaths(slotIds(scheme)),
			func(path string) bool { return slices.Contains(names, path) }) {
			return said + and + " the " + feature + " feature is not active"
		}
	}
	return said
}

// The keyless client's request answered 401, through the steps an operation
// takes from its point to its response: the error names the options the
// scheme takes that the client has not set, and only those. With auth
// switched off it says that, and with a credential it reads as it always has.
func TestConstructionKeyless401(t *testing.T) {
	config := sdk.MakeConfig()
	options := atHome(core.ToMapAny(config["options"]))
	required := firstPaths("credential", "credential")
	needs := firstPaths("option", "needs")
	if firstSigns() {
		t.Skip("keyless: skipped, the first scheme signs, which the hmac feature does")
	}
	skipResolved(t)
	if keylessConfigured(options) {
		t.Skip("keyless: skipped, this SDK's config sets a credential")
	}

	answer := func(set map[string]any) string {
		t.Helper()
		return answer401(t, set, nil, nil).said
	}

	bare := "request: 401: Unauthorized"
	names := needs
	named := strings.Join(names, " and ")
	if 0 == len(required) {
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
				place(only, homeOf(name), "k1")
			}
			if want, got := bare+unset(names[:1]), answer(only); want != got {
				t.Fatalf("expected %q, got %q", want, got)
			}
			fmt.Println("keyless: 401 with " + strings.Join(names[1:], " and ") + " set names " + names[0])
		}
	}
	if 0 < len(needs) {
		want := bare + ": auth is switched off for this client"
		if got := answer(map[string]any{"auth": map[string]any{"active": false}}); want != got {
			t.Fatalf("expected %q, got %q", want, got)
		}
		fmt.Println("keyless: 401 with auth off says so")
	}
	set := credential("k1")
	if 0 < len(names) {
		set = map[string]any{}
		for _, name := range names {
			place(set, homeOf(name), "k1")
		}
	}
	keyed := answer(set)
	if bare != keyed {
		t.Fatalf("expected %q, got %q", bare, keyed)
	}
	fmt.Println("keyless: 401 with a credential reads " + keyed)
	// Station places the credential after the auth step, which leaves no mark.
	if _, generated := core.ToMapAny(config["feature"])["station"]; !generated &&
		nil == core.OPTION["extend"].Retired && settable("feature.station.active") {
		carrier := sdk.NewBaseFeature()
		carrier.Name = "station"
		if got := answer(map[string]any{"feature": map[string]any{"station": map[string]any{"active": true}},
			"extend": []any{carrier}}); bare != got {
			t.Fatalf("expected %q with station active, got %q", bare, got)
		}
		fmt.Println("keyless: 401 with station active reads bare")
	}
	if 0 < len(required) {
		return
	}

	// What the caller sets under the scheme's name goes out where the client
	// places no credential and gives way to the one it places, once either way,
	// and the refusal names no option. A set of several schemes has no one name.
	scheme := map[string]any{"auth": options["auth"]}
	schemes := core.SetSchemes(firstSet())
	if 0 < len(schemes) {
		scheme = schemes[0]
	}
	if 1 < len(schemes) || (nil == core.ToMapAny(scheme["auth"])["name"] && 0 == len(needs)) {
		fmt.Println("keyless: 401 with the caller's own credential: none, the first set has no one name")
		return
	}
	sent, replaced, read := 0, 0, 0
	for _, way := range ways(scheme, "OWN01") {
		for i, options := range []map[string]any{{}, authOff(), set} {
			got := answer401(t, merged(options, way), scheme, nil)
			value := carried(got.wire, scheme)
			if 2 == i {
				if "" == value || strings.Contains(value, "OWN01") || strings.Contains(value, ", ") {
					t.Fatalf("%v with %v: %+v", way, options, got.wire)
				}
				replaced++
			} else {
				if "OWN01" != value {
					t.Fatalf("%v with %v: %+v", way, options, got.wire)
				}
				sent++
			}
			if bare != got.said {
				t.Fatalf("%v with %v: %q", way, options, got.said)
			}
			read++
		}
	}
	fmt.Printf("keyless: 401 with the caller's own %s: sent %d, replaced %d, bare %d\n",
		whereOf(scheme), sent, replaced, read)
}

// The options a client of this SDK's own config makes, where the generator
// sets each. A base of its own leaves the set to the caller and the values.
func chose(options map[string]any) (map[string]any, error) {
	client := sdk.TestSDK(nil, nil)
	utility := client.GetUtility()
	given := atPath(merged(map[string]any{"base": keylessBase}, options))
	ctx := utility.MakeContext(map[string]any{"options": given, "config": sdk.MakeConfig()}, nil)
	ctx.Client = client
	ctx.Utility = utility
	opts, err := utility.MakeOptions(ctx)
	return atHome(opts), err
}

func chosen(t *testing.T, options map[string]any) any {
	t.Helper()
	opts, err := chose(options)
	if nil != err {
		t.Fatalf("%v: expected a client, got %v", options, err)
	}
	return walk(opts, "auth.scheme")
}

func refusedBy(t *testing.T, options map[string]any, code string, words ...string) {
	t.Helper()
	_, err := chose(options)
	refusedAs(t, options, err, code, words...)
}

// Options holding a value at each of these paths.
func holding(paths []string, value string) map[string]any {
	opts := map[string]any{}
	for _, path := range paths {
		place(opts, path, value)
	}
	return opts
}

func idPaths(ids []string) []string {
	out := []string{}
	for _, id := range ids {
		out = append(out, core.OptionPath(id))
	}
	return out
}

func setSigns(set map[string]any) bool {
	for _, scheme := range core.SetSchemes(set) {
		if "hmac" == scheme["kind"] {
			return true
		}
	}
	return false
}

func generated(name string) bool {
	_, has := core.ToMapAny(sdk.MakeConfig()["feature"])[name]
	return has
}

func setList(set map[string]any, key string) []string {
	list, _ := set[key].([]any)
	out := []string{}
	for _, item := range list {
		out = append(out, fmt.Sprint(item))
	}
	return out
}

// A value for each option a set's schemes read, and the signer on where the
// set signs and this SDK carries it.
func keysOf(set map[string]any) map[string]any {
	keys := holding(idPaths(setIds(set)), "v1")
	if setSigns(set) && generated("hmac") {
		place(keys, pathOf("feature.hmac.active"), true)
	}
	return keys
}

// The options with the secrets and station features off, where this SDK carries
// them: a model that switches one on exempts every client from the refusal.
func quietly(options map[string]any) map[string]any {
	for _, name := range []string{"secrets", "station"} {
		if generated(name) {
			place(options, pathOf("feature."+name+".active"), false)
		}
	}
	return options
}

// The options naming a set.
func naming(options map[string]any, name any) map[string]any {
	place(options, "auth.scheme", name)
	return options
}

// Whether a client of a set can be built outside test mode.
func buildable(set map[string]any) bool {
	return !setSigns(set) || generated("hmac") || 0 == len(setList(set, "credential"))
}

type refusal struct {
	client *sdk.ProjectNameSDK
	wire   keylessRequest
	said   string
}

// A request the server refuses as unauthorized, for a client of these options:
// what it sent, and the message. Its operation declares the scheme's name as an
// argument, which the match gives or not.
func answer401(t *testing.T, options map[string]any, scheme map[string]any, match map[string]any) refusal {
	t.Helper()
	return refusedCall(t, options, scheme, map[string]any{"reqmatch": match})
}

func refusedCall(t *testing.T, options map[string]any, scheme map[string]any, call map[string]any) refusal {
	t.Helper()
	var wire keylessRequest
	fetcher := sdk.FetcherFunc(func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		wire = keylessRequest{url: fullurl, headers: lowered(fetchdef)}
		return map[string]any{"status": 401, "statusText": "Unauthorized",
			"headers": map[string]any{"content-type": "application/json"},
			"json":    func() any { return map[string]any{} }}, nil
	})
	opts := merged(map[string]any{"base": keylessBase, "utility": map[string]any{"fetcher": fetcher}}, options)
	client, err := sdk.NewProjectNameSDK(atPath(opts))
	if nil != err {
		t.Fatalf("%v: expected a client, got %v", options, err)
	}
	utility := client.GetUtility()
	args := map[string]any{"params": []any{}}
	if nil != scheme {
		args[whereOf(scheme)] = []any{map[string]any{
			"name": nameOf(scheme), "orig": nameOf(scheme), "kind": whereOf(scheme)}}
	}
	point := map[string]any{"parts": []any{}, "args": args,
		"params": []any{}, "alias": map[string]any{}, "transform": map[string]any{}}
	ctx := utility.MakeContext(merged(map[string]any{"opname": "list", "point": point}, call),
		client.GetRootCtx())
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
	if nil == perr || "request_status" != perr.Code || 401 != ctx.Result.Status {
		t.Fatalf("%v: expected a 401, got %d %#v", options, ctx.Result.Status, ctx.Result.Err)
	}
	return refusal{client: client, wire: wire, said: perr.Msg}
}

// A set is named by its schemes' declared names joined by +, in any order; a
// set of one scheme by that name, or by a kind no other scheme has. A name no
// set sends alone, an unknown name and a shared kind are refused, listing the sets.
func TestConstructionAuthSchemeNamesASet(t *testing.T) {
	sets := configSets()
	named := []map[string]any{}
	for _, set := range sets {
		if "" != set["name"] && buildable(set) {
			named = append(named, set)
		}
	}
	if 0 == len(named) {
		t.Skip("this SDK declares no named set")
	}
	schemes := []map[string]any{}
	kinds := []any{}
	for _, set := range sets {
		for _, scheme := range core.SetSchemes(set) {
			if !slices.ContainsFunc(schemes, func(s map[string]any) bool { return scheme["name"] == s["name"] }) {
				schemes = append(schemes, scheme)
				kinds = append(kinds, scheme["kind"])
			}
		}
	}
	count := func(kind any) int {
		n := 0
		for _, k := range kinds {
			if kind == k {
				n++
			}
		}
		return n
	}
	isName := func(name any) bool {
		return slices.ContainsFunc(schemes, func(s map[string]any) bool { return name == s["name"] })
	}
	bykind := 0
	for _, set := range named {
		names := []string{}
		for _, scheme := range core.SetSchemes(set) {
			names = append(names, fmt.Sprint(scheme["name"]))
		}
		reversed := slices.Clone(names)
		slices.Reverse(reversed)
		for _, name := range []any{set["name"], strings.Join(reversed, "+")} {
			if got := chosen(t, naming(keysOf(set), name)); set["name"] != got {
				t.Errorf("%v: chose %v, expected %v", name, got, set["name"])
			}
		}
		kind := core.SetSchemes(set)[0]["kind"]
		if 1 == len(names) && 1 == count(kind) && !isName(kind) {
			if got := chosen(t, naming(keysOf(set), kind)); set["name"] != got {
				t.Errorf("%v: chose %v, expected %v", kind, got, set["name"])
			}
			bykind++
		}
	}
	all := []string{}
	for _, set := range sets {
		all = append(all, fmt.Sprint(set["name"]))
	}
	refusedBy(t, naming(map[string]any{}, "zznoset"), "scheme_unknown", "'zznoset'", strings.Join(all, ", "))
	refusals := 1
	alone := []any{}
	for _, set := range sets {
		if inset := core.SetSchemes(set); 1 == len(inset) {
			alone = append(alone, inset[0]["name"])
		}
	}
	for _, inner := range schemes {
		if slices.Contains(alone, inner["name"]) {
			continue
		}
		holder := ""
		for _, set := range sets {
			if slices.ContainsFunc(core.SetSchemes(set), func(s map[string]any) bool { return inner["name"] == s["name"] }) {
				holder = fmt.Sprint(set["name"])
				break
			}
		}
		refusedBy(t, naming(map[string]any{}, inner["name"]), "scheme_unknown",
			"'"+fmt.Sprint(inner["name"])+"'", holder)
		refusals++
		break
	}
	for _, kind := range kinds {
		if 1 < count(kind) && !isName(kind) {
			refusedBy(t, naming(map[string]any{}, kind), "scheme_ambiguous", "'"+fmt.Sprint(kind)+"'")
			refusals++
			break
		}
	}
	fmt.Printf("sets: named %d set(s), %d by kind, refused %d name(s)\n", len(named), bykind, refusals)
}

// With none named, the server in use names the set; else the first set whose
// every option has a value; else the first, sent with what it has.
func TestConstructionWithNoSetNamedTheFirstWhoseEveryOptionHasAValue(t *testing.T) {
	sets := configSets()
	usable := []map[string]any{}
	for _, set := range sets {
		if buildable(set) {
			usable = append(usable, set)
		}
	}
	if len(sets) < 2 || len(usable) < 2 {
		t.Skip("this SDK declares one set")
	}
	met := 0
	for _, set := range usable {
		given := setIds(set)
		var expected map[string]any
		for _, s := range sets {
			if !slices.ContainsFunc(setIds(s), func(id string) bool { return !slices.Contains(given, id) }) {
				expected = s
				break
			}
		}
		if got := chosen(t, keysOf(set)); expected["name"] != got {
			t.Errorf("%v: chose %v, expected %v", set["name"], got, expected["name"])
		}
		if expected["name"] == set["name"] {
			met++
		}
	}
	if got := chosen(t, map[string]any{"test": map[string]any{"active": true}}); sets[0]["name"] != got {
		t.Errorf("with nothing set: chose %v, expected %v", got, sets[0]["name"])
	}
	byserver := 0
	servers, _ := sdk.MakeConfig()["servers"].([]any)
	for _, one := range servers {
		server := core.ToMapAny(one)
		name, has := server["set"]
		if !has {
			continue
		}
		var set map[string]any
		for _, s := range sets {
			if name == s["name"] {
				set = s
			}
		}
		if nil == set || !buildable(set) {
			continue
		}
		opts := keysOf(set)
		place(opts, "server.name", server["name"])
		if got := chosen(t, opts); set["name"] != got {
			t.Errorf("server %v: chose %v, expected %v", server["name"], got, set["name"])
		}
		byserver++
	}
	fmt.Printf("sets: chose %d of %d set(s) by their values, %d by the server\n", met, len(usable), byserver)
}

// Where the project requires its credential, a client no set of which it can
// send is refused, naming every set that needs one, sets by or and options by
// and; a set the caller names is refused without its own options, by path.
func TestConstructionRefusesAClientThatCanSendNoSetNamingEach(t *testing.T) {
	sets := configSets()
	required := []map[string]any{}
	for _, set := range sets {
		if 0 < len(setList(set, "credential")) {
			required = append(required, set)
		}
	}
	if 0 == len(required) || 0 == len(setList(sets[0], "credential")) {
		t.Skip("this SDK's project requires no credential of its first set")
	}
	words := "set the " + strings.Join(idPaths(setList(sets[0], "credential")), " and ") + " option"
	if 1 < len(required) {
		each := []string{}
		for _, set := range required {
			quoted := []string{}
			for _, path := range idPaths(setList(set, "credential")) {
				quoted = append(quoted, "`"+path+"`")
			}
			each = append(each, strings.Join(quoted, " and "))
		}
		words = "set " + strings.Join(each, ", or ")
	}
	refusedBy(t, quietly(map[string]any{}), "auth_required", words, "set "+pathOf("auth.active")+" to false")
	named := 0
	for _, set := range required {
		if "" == set["name"] || !buildable(set) {
			continue
		}
		refusedBy(t, naming(quietly(map[string]any{}), set["name"]), "auth_required",
			"set the "+strings.Join(idPaths(setList(set, "credential")), " and ")+" option")
		chosen(t, naming(quietly(keysOf(set)), set["name"]))
		named++
	}
	fmt.Printf("sets: refused naming %d set(s), and %d named set(s) without their own options\n",
		len(required), named)
}

// auth.name and auth.prefix place the credential of a set of one scheme; a
// set of several places each where the API declares it, and refuses either.
func TestConstructionASetOfSeveralSchemesTakesNoAuthNameOrPrefix(t *testing.T) {
	several := []map[string]any{}
	for _, set := range configSets() {
		if 1 < len(core.SetSchemes(set)) && buildable(set) {
			several = append(several, set)
		}
	}
	if 0 == len(several) {
		t.Skip("every set of this SDK holds one scheme")
	}
	for _, set := range several {
		for _, key := range []string{"name", "prefix"} {
			opts := naming(keysOf(set), set["name"])
			place(opts, "auth."+key, "zz")
			refusedBy(t, opts, "set_placement", "'"+fmt.Sprint(set["name"])+"'", pathOf("auth."+key))
		}
	}
	fmt.Printf("sets: refused auth.name and auth.prefix for %d set(s) of several schemes\n", len(several))
}

// What one request of a client of these options carried.
func sentWith(t *testing.T, options map[string]any) keylessRequest {
	t.Helper()
	_, wire := directly(t, options, nil)
	return wire
}

// What one request carries under a scheme, where that scheme places it.
func carried(wire keylessRequest, scheme map[string]any) string {
	name := nameOf(scheme)
	found := []string{}
	switch whereOf(scheme) {
	case "query":
		if parsed, err := url.Parse(wire.url); nil == err {
			found = append(found, parsed.Query()[name]...)
		}
	case "cookie":
		for _, piece := range strings.Split(wire.headers["cookie"], ";") {
			if key, val, _ := strings.Cut(strings.TrimSpace(piece), "="); name == key {
				found = append(found, val)
			}
		}
	default:
		if val, has := wire.headers[strings.ToLower(name)]; has {
			found = append(found, val)
		}
	}
	return strings.Join(found, ", ")
}

func formed(scheme map[string]any, value string) string {
	auth := core.ToMapAny(scheme["auth"])
	prefix, _ := auth["prefix"].(string)
	if where, has := auth["in"].(string); has && "header" != where {
		prefix = ""
	}
	if "" == prefix {
		return value
	}
	return prefix + " " + value
}

// Whether both schemes send under one name in one place.
func alike(one map[string]any, two map[string]any) bool {
	if "header" == whereOf(one) && "header" == whereOf(two) {
		return strings.EqualFold(nameOf(one), nameOf(two))
	}
	return whereOf(one) == whereOf(two) && nameOf(one) == nameOf(two)
}

// Where among the schemes of a set those are whose credential goes out: of
// those alike, the last.
func sending(schemes []map[string]any) []int {
	out := []int{}
	for i, scheme := range schemes {
		if !slices.ContainsFunc(schemes[i+1:], func(s map[string]any) bool { return alike(scheme, s) }) {
			out = append(out, i)
		}
	}
	return out
}

// Where among the schemes of a set those are that no other of it is alike to.
func unshared(schemes []map[string]any) []int {
	return slices.DeleteFunc(sending(schemes), func(i int) bool {
		return slices.ContainsFunc(schemes[:i], func(s map[string]any) bool { return alike(schemes[i], s) })
	})
}

// With no feature placing it, each scheme of a set of several sends its own
// options where the API declares it, whether the set is named or chosen by
// its values. Of schemes that share a place the last one's credential is there.
func TestConstructionASetOfSeveralSchemesPlacesEachCredentialWhereItsSchemeDeclaresIt(t *testing.T) {
	several := []map[string]any{}
	for _, set := range configSets() {
		schemes := core.SetSchemes(set)
		if 1 < len(schemes) &&
			!slices.ContainsFunc(schemes, func(s map[string]any) bool { return !placingKind(s["kind"]) }) {
			several = append(several, set)
		}
	}
	if 0 == len(several) {
		t.Skip("this SDK declares no set of several schemes that each place a credential")
	}
	count := 0
	for _, set := range several {
		schemes := core.SetSchemes(set)
		own := [][2]string{}
		credentials := []map[string]any{}
		for i, scheme := range schemes {
			own = append(own, [2]string{fmt.Sprintf("ZZSET%dA", i), fmt.Sprintf("ZZSET%dB", i)})
			var pass any
			if "basic" == scheme["kind"] {
				pass = own[i][1]
			}
			credentials = append(credentials, schemeCredential(scheme, own[i][0], pass))
		}
		keys := merged(credentials...)
		ways := []map[string]any{merged(keys, map[string]any{"auth": map[string]any{"scheme": set["name"]}})}
		if set["name"] == chosen(t, keys) {
			ways = append(ways, keys)
		}
		for _, options := range ways {
			wire := sentWith(t, quietly(options))
			for _, i := range sending(schemes) {
				scheme, value := schemes[i], own[i][0]
				if "basic" == scheme["kind"] {
					value = base64.StdEncoding.EncodeToString([]byte(own[i][0] + ":" + own[i][1]))
				}
				if got, want := carried(wire, scheme), formed(scheme, value); want != got {
					t.Fatalf("%v: %v: expected %q, got %q: %+v", set["name"], scheme["name"], want, got, wire)
				}
				count++
			}
		}
	}
	fmt.Printf("sets: placed %d credential(s) of %d set(s) of several schemes, each where its scheme declares it\n",
		count, len(several))
}

// What one direct call of a client of these options sent.
func directly(t *testing.T, options map[string]any, args map[string]any) (*sdk.ProjectNameSDK, keylessRequest) {
	t.Helper()
	seen := []keylessRequest{}
	fetcher := sdk.FetcherFunc(func(ctx *sdk.Context, fullurl string, fetchdef map[string]any) (any, error) {
		seen = append(seen, keylessRequest{url: fullurl, headers: lowered(fetchdef)})
		return map[string]any{"status": 200, "ok": true,
			"json": func() (any, error) { return map[string]any{}, nil }}, nil
	})
	client, err := sdk.NewProjectNameSDK(atPath(merged(options,
		map[string]any{"base": keylessBase, "utility": map[string]any{"fetcher": fetcher}})))
	if nil != err {
		t.Fatalf("%v: expected a client, got %v", options, err)
	}
	res, err := client.Direct(merged(map[string]any{"path": "/probe", "method": "GET"}, args))
	if nil != err || true != res["ok"] || 1 != len(seen) {
		t.Fatalf("the request failed: %v %v, %d sent", err, res["err"], len(seen))
	}
	return client, seen[0]
}

// The schemes of a set that place a credential, where a signer signs.
func placers(set map[string]any) []map[string]any {
	return slices.DeleteFunc(slices.Clone(core.SetSchemes(set)),
		func(s map[string]any) bool { return "hmac" == s["kind"] })
}

// A value that went out as a credential is one the cleaned copies mask.
func registered(client *sdk.ProjectNameSDK, value string) bool {
	cleaned := client.GetUtility().Clean(client.GetRootCtx(), map[string]any{"probe": value})
	return !strings.Contains(fmt.Sprint(cleaned), value)
}

// A key for the first set, which may need no option.
func firstKeys(value string) map[string]any {
	if needs := firstPaths("option", "needs"); 0 < len(needs) {
		return holding(needs, value)
	}
	return credential(value)
}

// auth.name moves the credential of a set of one scheme. What the caller sets
// under either name goes out where the client places none, and is a value to
// clean; both names give way to a credential the client places.
func TestConstructionWhatACallerSetsUnderARenamedCredential(t *testing.T) {
	declared := placers(firstSet())
	if 1 != len(declared) || 1 != len(core.SetSchemes(firstSet())) ||
		keylessConfigured(atHome(core.ToMapAny(sdk.MakeConfig()["options"]))) {
		t.Skip("the first set of this SDK places no one credential a client could rename")
	}
	skipResolved(t)
	const renamed = "X-App-Id"
	without := []map[string]any{{"auth": map[string]any{"name": renamed, "active": false}}}
	if 0 == len(firstPaths("credential", "credential")) {
		without = append(without, map[string]any{"auth": map[string]any{"name": renamed}})
	}
	where := whereOf(declared[0])
	moved := schemeAt(where, renamed)
	sent, replaced := 0, 0
	for _, scheme := range []map[string]any{declared[0], moved} {
		for _, way := range ways(scheme, "RENAMED01") {
			for _, options := range without {
				got := answer401(t, merged(options, way), scheme, nil)
				if "RENAMED01" != carried(got.wire, scheme) {
					t.Fatalf("%v did not go out with %v: %+v", way, options, got.wire)
				}
				if !registered(got.client, "RENAMED01") {
					t.Fatalf("%v went out unregistered", way)
				}
				sent++
			}
			options := merged(firstKeys("KEYED01"), way)
			place(options, "auth.name", renamed)
			got := answer401(t, options, scheme, nil)
			value := carried(got.wire, moved)
			if strings.Contains(fmt.Sprint(got.wire), "RENAMED01") || "" == value || strings.Contains(value, ", ") {
				t.Fatalf("%v went out beside the credential: %+v", way, got.wire)
			}
			replaced++
		}
	}
	fmt.Printf("renamed: the caller's %s went out %d time(s) and gave way %d time(s)\n", where, sent, replaced)
}

// A client's header replaces the default of the same name, so one goes out.
func TestConstructionAClientsHeaderReplacesADefaultWhateverItsCase(t *testing.T) {
	defaults := core.ToMapAny(atHome(core.ToMapAny(sdk.MakeConfig()["options"]))["headers"])
	if 0 == len(defaults) {
		t.Skip("this SDK sends no header by default")
	}
	for name := range defaults {
		for _, own := range spellings(name) {
			_, wire := directly(t, merged(authOff(), map[string]any{"headers": map[string]any{own: "CLIENT01"}}), nil)
			if "CLIENT01" != wire.headers[strings.ToLower(name)] {
				t.Errorf("%s: %+v", own, wire)
			}
		}
	}
}

// What a call passes under a name, itself or as its operation's argument, goes
// out in place of the client's and of the credential, and the call is not
// changed. A query argument gives way to the credential, and is then no secret.
func TestConstructionWhatACallPassesReplacesTheClientsWhateverAHeadersCase(t *testing.T) {
	type sending struct {
		scheme  map[string]any
		options map[string]any
	}
	cases := []sending{{schemeAt("header", "x-probe-a"), authOff()}}
	first := placers(firstSet())
	if 0 < len(first) {
		cases = append(cases, sending{first[0], authOff()})
		if 1 == len(core.SetSchemes(firstSet())) {
			cases = append(cases, sending{first[0], firstKeys("KEYED01")})
		}
	}
	sent := 0
	for i, one := range cases {
		name := nameOf(one.scheme)
		calls := ways(one.scheme, "CALL01")
		slices.Reverse(calls)
		if "query" == whereOf(one.scheme) {
			calls = []map[string]any{{"query": map[string]any{name: "CALL01"}}, {"path": "/probe?" + name + "=CALL01"}}
		}
		clients := ways(one.scheme, "CLIENT01")
		for j, call := range calls {
			given := merged(one.options, clients[j%len(clients)])
			passed := fmt.Sprint(call)
			client, wire := directly(t, given, call)
			if "CALL01" != carried(wire, one.scheme) {
				t.Errorf("%s with %v: %+v", passed, given, wire)
			}
			if passed != fmt.Sprint(call) {
				t.Errorf("the call %s was changed: %v", passed, call)
			}
			if 0 < i && !registered(client, "CALL01") {
				t.Errorf("%s went out unregistered", passed)
			}
			argued := answer401(t, given, one.scheme, map[string]any{name: "CALL01"})
			want := "CALL01"
			if "query" == whereOf(one.scheme) && 2 == i {
				want = "KEYED01"
				if registered(argued.client, "CALL01") {
					t.Errorf("what gave way was registered")
				}
			} else {
				sent++
			}
			if want != carried(argued.wire, one.scheme) {
				t.Errorf("an argument with %v: %+v", given, argued.wire)
			}
			// Through a binary handle, what the entity's match holds is the call's own.
			handled := refusedCall(t, given, one.scheme, map[string]any{
				"match": map[string]any{name: "HELD01"},
				"ctrl":  map[string]any{"transfer": map[string]any{"slot": "", "direction": "write"}}})
			if strings.Replace(want, "CALL01", "HELD01", 1) != carried(handled.wire, one.scheme) {
				t.Errorf("a handle with %v: %+v", given, handled.wire)
			}
			sent++
		}
	}
	if !t.Failed() {
		fmt.Printf("call: what a call passed went out %d time(s)\n", sent)
	}
}

// In a set of several, what the caller sets stands in for the one scheme it names
// and goes out beside the credentials of the others. Under the first set's
// name it gives way to another set, and goes out where that one sends nothing.
func TestConstructionWhatACallerSetsBesideASet(t *testing.T) {
	raw := func(set map[string]any) bool {
		return 0 == len(setList(set, "credential")) &&
			!slices.ContainsFunc(core.SetSchemes(set), func(s map[string]any) bool { return !placingKind(s["kind"]) })
	}
	first := placers(firstSet())
	several, others := []map[string]any{}, []map[string]any{}
	for i, set := range configSets() {
		if raw(set) && 1 < len(core.SetSchemes(set)) && 0 < len(unshared(core.SetSchemes(set))) {
			several = append(several, set)
		}
		shares := slices.ContainsFunc(core.SetSchemes(set), func(s map[string]any) bool {
			return slices.ContainsFunc(first, func(one map[string]any) bool { return alike(one, s) })
		})
		if 0 < i && raw(set) && 0 < len(first) && !shares {
			others = append(others, set)
		}
	}
	if 0 == len(several)+len(others) {
		t.Skip("no set of this SDK leaves a name for the caller to set")
	}
	skipResolved(t)
	send := func(set map[string]any, way map[string]any, keys map[string]any, scheme map[string]any) refusal {
		t.Helper()
		return answer401(t, naming(merged(keys, way), set["name"]), scheme, nil)
	}

	beside, dropped, kept := 0, 0, 0
	for _, set := range several {
		for _, i := range unshared(core.SetSchemes(set)) {
			scheme := core.SetSchemes(set)[i]
			rest := slices.Delete(slices.Clone(core.SetSchemes(set)), i, i+1)
			keys := map[string]any{}
			for _, other := range rest {
				keys = merged(keys, schemeCredential(other, "SETKEY01", nil))
			}
			for _, way := range ways(scheme, "CALLER01") {
				got := send(set, way, keys, scheme)
				if "CALLER01" != carried(got.wire, scheme) {
					t.Fatalf("%v: %v: %+v", set["name"], way, got.wire)
				}
				for _, other := range rest {
					if value := carried(got.wire, other); "" == value || strings.Contains(value, ", ") {
						t.Fatalf("%v: %v beside %v: %+v", set["name"], other["name"], way, got.wire)
					}
				}
				if "request: 401: Unauthorized" != got.said {
					t.Fatalf("%v: %v: %s", set["name"], way, got.said)
				}
				beside++
			}
		}
	}
	for _, set := range others {
		for _, scheme := range first {
			for _, way := range ways(scheme, "CALLER01") {
				if got := send(set, way, keysOf(set), scheme); "" != carried(got.wire, scheme) {
					t.Fatalf("%v: %v beside the set: %+v", set["name"], way, got.wire)
				}
				dropped++
				if got := send(set, way, nil, scheme); "CALLER01" != carried(got.wire, scheme) {
					t.Fatalf("%v: %v: %+v", set["name"], way, got.wire)
				}
				kept++
			}
		}
	}
	fmt.Printf("sets: the caller's credential went out beside %d credential(s), gave way to %d other set(s), "+
		"and went out for %d that sent none\n", beside, dropped, kept)
}

// A set whose scheme needs a feature that is off, the signer or the secrets
// feature that refreshes a token the caller does not hold, constructs where the
// project does not require its credential, and an unauthorized answer names it.
// What the caller sets under the scheme's name goes out in its place.
func TestConstructionA401NamesTheFeatureASetNeedsThatIsOff(t *testing.T) {
	needing := []map[string]any{}
	for _, set := range configSets() {
		needs := slices.ContainsFunc(core.SetSchemes(set), func(s map[string]any) bool { return nil != s["feature"] })
		if needs && "" != set["name"] {
			needing = append(needing, set)
		}
	}
	if 0 == len(needing) {
		t.Skip("no set of this SDK needs a feature")
	}
	named, refused, stood := 0, 0, 0
	for _, set := range needing {
		signs := setSigns(set)
		options := map[string]any{}
		if signs {
			options = holding(idPaths(setIds(set)), "v1")
		}
		for _, scheme := range core.SetSchemes(set) {
			if feature, ok := scheme["feature"].(string); ok && generated(feature) {
				place(options, pathOf("feature."+feature+".active"), false)
			}
		}
		naming(options, set["name"])
		if 0 < len(setList(set, "credential")) {
			code := "auth_required"
			if signs {
				code = "hmac_inactive"
			}
			refusedBy(t, options, code)
			refused++
			continue
		}
		said := answer401(t, options, nil, nil).said
		for _, scheme := range core.SetSchemes(set) {
			if feature, ok := scheme["feature"].(string); ok &&
				!strings.Contains(said, "the "+feature+" feature is not active") {
				t.Errorf("%v: the refusal should name the %s feature: %s", set["name"], feature, said)
			}
		}
		named++
		schemes := core.SetSchemes(set)
		scheme := schemes[0]
		if signs {
			header, _ := core.ToMapAny(schemes[0]["hmac"])["header"].(string)
			scheme = schemeAt("header", header)
		}
		if 1 != len(schemes) || (signs && nil == core.ToMapAny(schemes[0]["hmac"])["header"]) {
			continue
		}
		for _, way := range ways(scheme, "CALLER01") {
			got := answer401(t, merged(options, way), scheme, nil)
			if "request: 401: Unauthorized" != got.said || "CALLER01" != carried(got.wire, scheme) {
				t.Fatalf("%v: %v: %s: %+v", set["name"], way, got.said, got.wire)
			}
			stood++
		}
	}
	fmt.Printf("features: %d set(s) constructed with a feature off and a 401 named it, %d refused, "+
		"the caller's credential sent for one on %d request(s)\n", named, refused, stood)
}
