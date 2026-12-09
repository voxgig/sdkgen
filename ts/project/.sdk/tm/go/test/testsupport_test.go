
package sdktest

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	sdk "GOMODULE"
)

// newClient builds a client, and stops the run where construction refuses one,
// as it does a live client whose server variable the environment leaves unset.
func newClient(opts map[string]any) *sdk.ProjectNameSDK {
	client, err := sdk.NewProjectNameSDK(opts)
	if err != nil {
		panic(err)
	}
	return client
}

var envLocalOnce sync.Once

func loadEnvLocal() {
	envLocalOnce.Do(func() {
		_, filename, _, _ := runtime.Caller(0)
		dir := filepath.Dir(filename)
		envFile := filepath.Join(dir, "..", "SDKREL", ".env.local")

		data, err := os.ReadFile(envFile)
		if err != nil {
			return
		}
		for _, line := range strings.Split(string(data), "\n") {
			line = strings.TrimSpace(line)
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			parts := strings.SplitN(line, "=", 2)
			if len(parts) == 2 {
				key := strings.TrimSpace(parts[0])
				val := strings.TrimSpace(parts[1])
				os.Setenv(key, val)
			}
		}
	})
}

func envOverride(m map[string]any) map[string]any {
	if os.Getenv("PROJECTENV_TEST_LIVE") == "TRUE" ||
		os.Getenv("PROJECTENV_TEST_OVERRIDE") == "TRUE" {
		for key := range m {
			envval := os.Getenv(key)
			if envval != "" {
				envval = strings.TrimSpace(envval)
				if strings.HasPrefix(envval, "{") {
					var parsed any
					if err := json.Unmarshal([]byte(envval), &parsed); err == nil {
						m[key] = parsed
						continue
					}
				}
				m[key] = envval
			}
		}
	}

	if explain := os.Getenv("PROJECTENV_TEST_EXPLAIN"); explain != "" {
		m["PROJECTENV_TEST_EXPLAIN"] = explain
	}

	return m
}

type entityTestSetup struct {
	client        *sdk.ProjectNameSDK
	data          map[string]any
	idmap         map[string]any
	env           map[string]any
	explain       bool
	live          bool
	syntheticOnly bool
	now           int64
}

var (
	cachedTestControl     map[string]any
	cachedTestControlOnce sync.Once
)

// loadTestControl reads sdk-test-control.json from this test dir; caches
// after first read. Returns an empty-skip default if the file is missing
// or invalid so tests never crash on a bad config.
func loadTestControl() map[string]any {
	cachedTestControlOnce.Do(func() {
		_, filename, _, _ := runtime.Caller(0)
		dir := filepath.Dir(filename)
		ctrlPath := filepath.Join(dir, "sdk-test-control.json")
		def := map[string]any{
			"version": 1,
			"test": map[string]any{"skip": map[string]any{
				"live": map[string]any{"direct": []any{}, "entityOp": []any{}},
				"unit": map[string]any{"direct": []any{}, "entityOp": []any{}},
			}},
		}
		data, err := os.ReadFile(ctrlPath)
		if err != nil {
			cachedTestControl = def
			return
		}
		var parsed map[string]any
		if err := json.Unmarshal(data, &parsed); err != nil {
			cachedTestControl = def
			return
		}
		cachedTestControl = parsed
	})
	return cachedTestControl
}

// isControlSkipped checks sdk-test-control.json for a skip entry.
// Returns (skip, reason).
func isControlSkipped(kind, name, mode string) (bool, string) {
	ctrl := loadTestControl()
	test, _ := ctrl["test"].(map[string]any)
	if test == nil {
		return false, ""
	}
	skip, _ := test["skip"].(map[string]any)
	if skip == nil {
		return false, ""
	}
	modeMap, _ := skip[mode].(map[string]any)
	if modeMap == nil {
		return false, ""
	}
	items, _ := modeMap[kind].([]any)
	for _, raw := range items {
		item, _ := raw.(map[string]any)
		if item == nil {
			continue
		}
		reason, _ := item["reason"].(string)
		if kind == "direct" {
			if t, _ := item["test"].(string); t == name {
				return true, reason
			}
		}
		if kind == "entityOp" {
			ent, _ := item["entity"].(string)
			op, _ := item["op"].(string)
			if ent+"."+op == name {
				return true, reason
			}
		}
	}
	return false, ""
}

var liveReserved = map[string]bool{
	"base": true, "prefix": true, "suffix": true,
	"server": true, "apikey": true, "secret": true,
}

func liveClientOptions() map[string]any {
	ctrl := loadTestControl()
	test, _ := ctrl["test"].(map[string]any)
	if test == nil {
		return map[string]any{}
	}
	client, _ := test["client"].(map[string]any)
	if client == nil {
		return map[string]any{}
	}
	opts, _ := client["options"].(map[string]any)
	if opts == nil {
		return map[string]any{}
	}

	out := map[string]any{}
	for k, v := range opts {
		if !liveReserved[k] {
			out[k] = v
		}
	}
	return out
}

func liveDelayMs() int {
	ctrl := loadTestControl()
	test, _ := ctrl["test"].(map[string]any)
	if test == nil {
		return 500
	}
	live, _ := test["live"].(map[string]any)
	if live == nil {
		return 500
	}
	switch v := live["delayMs"].(type) {
	case float64:
		if v >= 0 {
			return int(v)
		}
	case int:
		if v >= 0 {
			return v
		}
	}
	return 500
}

var cachedTestSpec map[string]any

func loadTestSpec(t *testing.T) map[string]any {
	t.Helper()
	if cachedTestSpec != nil {
		return cachedTestSpec
	}
	data, err := os.ReadFile("../SDKREL/.sdk/test/test.json")
	if err != nil {
		t.Fatalf("Failed to load test.json: %v", err)
	}
	var spec map[string]any
	if err := json.Unmarshal(data, &spec); err != nil {
		t.Fatalf("Failed to parse test.json: %v", err)
	}
	cachedTestSpec = spec
	return spec
}

// signs tells whether a client of these options would sign: its scheme is
// one the hmac feature signs with.
func signs(opts map[string]any) bool {
	scope := map[string]any{}
	for _, key := range []string{"auth", "server", "base"} {
		if v, has := opts[key]; has {
			scope[key] = v
		}
	}
	derived, _ := sdk.TestSDK(nil, scope).OptionsMap()["__derived__"].(map[string]any)
	scheme, _ := derived["scheme"].(map[string]any)
	return "hmac" == scheme["kind"]
}

// keyed pins options whose client would sign to the first declared scheme
// placing a key where the primary does: a test of where the credential goes
// needs one. Nil where the API declares none.
func keyed(opts map[string]any) map[string]any {
	if nil == opts {
		opts = map[string]any{}
	}
	if !signs(opts) {
		return opts
	}
	config := sdk.MakeConfig()
	prop := func(m any, key string) any {
		mm, _ := m.(map[string]any)
		return mm[key]
	}
	where := func(auth any) any {
		if in, _ := prop(auth, "in").(string); "" != in {
			return in
		}
		return "header"
	}
	schemes, _ := config["schemes"].([]any)
	for _, s := range schemes {
		scheme, _ := s.(map[string]any)
		if "hmac" != scheme["kind"] &&
			where(prop(config["options"], "auth")) == where(scheme["auth"]) {
			auth := map[string]any{}
			if given, _ := opts["auth"].(map[string]any); nil != given {
				for k, v := range given {
					auth[k] = v
				}
			}
			auth["scheme"] = scheme["name"]
			out := map[string]any{}
			for k, v := range opts {
				out[k] = v
			}
			out["auth"] = auth
			return out
		}
	}
	return nil
}

const unkeyed = "a client of these options signs, and this SDK declares no scheme " +
	"placing a credential where its primary does"

// signed switches the signer on in options whose client would sign, where
// this SDK carries it, as a caller would: such a client is refused while the
// signer is off.
func signed(opts map[string]any) map[string]any {
	carried, _ := sdk.MakeConfig()["feature"].(map[string]any)
	if _, has := carried["hmac"]; !has || !signs(opts) {
		return opts
	}
	feature := map[string]any{}
	if given, _ := opts["feature"].(map[string]any); nil != given {
		for k, v := range given {
			feature[k] = v
		}
	}
	hmac := map[string]any{}
	if given, _ := feature["hmac"].(map[string]any); nil != given {
		for k, v := range given {
			hmac[k] = v
		}
	}
	hmac["active"] = true
	feature["hmac"] = hmac
	out := map[string]any{}
	for k, v := range opts {
		out[k] = v
	}
	out["feature"] = feature
	return out
}

func getSpec(spec map[string]any, keys ...string) map[string]any {
	var cur any = spec
	for _, key := range keys {
		if m, ok := cur.(map[string]any); ok {
			cur = m[key]
		} else {
			return nil
		}
	}
	if m, ok := cur.(map[string]any); ok {
		return m
	}
	return nil
}

// entityData extracts the data map from an op result.
//
// Every entity operation resolves to the ENTITY, so a flow
// test that wants the record takes this hop. A plain map passes through
// unchanged, so this is safe for the direct/prepare results too.
func entityData(v any) any {
	if ent, ok := v.(sdk.Entity); ok {
		return ent.Data()
	}
	return v
}

// entityListToData extracts data maps from a list of Entity objects.
func entityListToData(list []any) []any {
	var out []any
	for _, item := range list {
		if ent, ok := item.(sdk.Entity); ok {
			d := ent.Data()
			if dm, ok := d.(map[string]any); ok {
				out = append(out, dm)
			}
		} else if m, ok := item.(map[string]any); ok {
			out = append(out, m)
		}
	}
	if out == nil {
		out = []any{}
	}
	return out
}


// liveMiss settles a live check that did not pass, as
// main.kit.test.live.strict decides: strict fails, lenient skips.
func liveMiss(t testing.TB, strict bool, format string, args ...any) {
	t.Helper()
	if strict {
		t.Fatalf(format, args...)
	}
	t.Skipf(format, args...)
}

// liveEmpty skips a live test whose account holds no record for it to read.
func liveEmpty(t testing.TB, format string, args ...any) {
	t.Helper()
	t.Skipf(format, args...)
}

// liveList is a live list response's records: the body, or the first list
// an envelope object holds.
func liveList(data any) ([]any, bool) {
	if list, ok := data.([]any); ok {
		return list, true
	}
	if m, ok := data.(map[string]any); ok {
		keys := make([]string, 0, len(m))
		for k := range m {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			if list, ok := m[k].([]any); ok {
				return list, true
			}
		}
	}
	return nil, false
}

// liveDescribe is a live response for a message: its status, content type
// and any SDK error, never its body.
func liveDescribe(result map[string]any) string {
	out := "HTTP " + fmt.Sprint(result["status"])
	if headers, ok := result["headers"].(map[string]any); ok {
		if ctype, ok := headers["content-type"].(string); ok && ctype != "" {
			out += " " + strings.TrimSpace(strings.Split(ctype, ";")[0])
		}
	}
	if err, ok := result["err"].(error); ok && err != nil {
		out += ": " + err.Error()
	}
	return out
}

// liveObserver makes a lenient live run's failures skips, so a flow's own
// checks observe the live API rather than fail on it.
type liveObserver struct{ testing.TB }

func (o liveObserver) Fatalf(format string, args ...any) {
	o.TB.Helper()
	o.TB.Skipf("live run, main.kit.test.live.strict is false: "+format, args...)
}

func (o liveObserver) Fatal(args ...any) {
	o.TB.Helper()
	o.TB.Skip(append([]any{"live run, main.kit.test.live.strict is false:"}, args...)...)
}

func (o liveObserver) Errorf(format string, args ...any) {
	o.TB.Helper()
	o.Fatalf(format, args...)
}

func (o liveObserver) Error(args ...any) {
	o.TB.Helper()
	o.Fatal(args...)
}

// liveExisting finds the record a create-less flow reads live: the first its
// list returns, put where the flow reads the fixture's existing records. A
// record with no value in the identity field takes the fallback identity.
func liveExisting(t testing.TB, strict bool, data map[string]any, name string,
	field string, fallback any, list func() (any, error)) {
	t.Helper()
	found, err := list()
	if err != nil {
		liveMiss(t, strict, "Live list discovery failed: %v", err)
		return
	}
	items, ok := found.([]any)
	if !ok {
		liveMiss(t, strict, "Live list discovery returned no list")
		return
	}
	if 0 == len(items) {
		liveEmpty(t, "The account has no %s record to load", name)
		return
	}
	record := entityData(items[0])
	if fields, _ := record.(map[string]any); fields == nil || fields[field] == nil {
		if fallback == nil {
			liveMiss(t, strict, "Live entity test blocked: the listed %s record has no %s, "+
				"and neither *_ENTID nor the load route's example gives one", name, field)
			return
		}
		filled := map[string]any{}
		for k, v := range fields {
			filled[k] = v
		}
		filled[field] = fallback
		record = filled
	}
	existing, ok := data["existing"].(map[string]any)
	if !ok {
		existing = map[string]any{}
		data["existing"] = existing
	}
	existing[name] = map[string]any{"live01": record}
}

// liveSameId compares identities by their string forms: a route
// parameter's value is a string where the record may hold a number.
func liveSameId(a, b any) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return liveIdString(a) == liveIdString(b)
}

func liveIdString(v any) string {
	switch n := v.(type) {
	case float64:
		return strconv.FormatFloat(n, 'f', -1, 64)
	case float32:
		return strconv.FormatFloat(float64(n), 'f', -1, 32)
	}
	return fmt.Sprint(v)
}

// livePace sleeps test.live.delayMs before a live request.
func livePace() {
	time.Sleep(time.Duration(liveDelayMs()) * time.Millisecond)
}


// The content a file flow step moves, by apidef's rule: each value twice, so
// a step's content holds the pairs a codec must not touch.
func fileContent(content string, size int, seed int) []byte {
	n := 256
	if "text" == content {
		n = 96
	}
	out := make([]byte, size)
	for i := range out {
		k := (seed + 7*(i/2)) % n
		if "text" != content {
			out[i] = byte(k)
		} else if 95 == k {
			out[i] = '\n'
		} else {
			out[i] = byte(32 + k)
		}
	}
	return out
}

func fileDigest(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}
