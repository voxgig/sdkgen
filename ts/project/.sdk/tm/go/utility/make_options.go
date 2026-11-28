package utility

import (
	"encoding/json"
	"errors"
	"regexp"
	"sort"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// {name} placeholders in a templated server URL (OpenAPI server variables).
var serverVarRe = regexp.MustCompile(`\{[A-Za-z0-9_]+\}`)

func canonNumbers(node any) {
	switch n := node.(type) {
	case map[string]any:
		for k, v := range n {
			if num, ok := v.(json.Number); ok {
				n[k] = canonNumber(num)
			} else {
				canonNumbers(v)
			}
		}
	case []any:
		for i, v := range n {
			if num, ok := v.(json.Number); ok {
				n[i] = canonNumber(num)
			} else {
				canonNumbers(v)
			}
		}
	}
}

func canonNumber(n json.Number) any {
	if i, err := n.Int64(); err == nil {
		return i
	}
	if f, err := n.Float64(); err == nil {
		return f
	}
	return n
}

func makeOptionsUtil(ctx *core.Context) (map[string]any, error) {
	options := ctx.Options
	if options == nil {
		options = map[string]any{}
	}

	if customUtils := core.ToMapAny(options["utility"]); customUtils != nil {
		utility := ctx.Utility
		if utility != nil {
			for key, val := range customUtils {
				if !overrideUtil(utility, key, val) {
					utility.Custom[key] = val
				}
			}
		}
	}

	authval, authgiven := options["auth"]
	authsuppressed := authgiven && authval == nil

	opts := vs.Clone(options).(map[string]any)

	config := ctx.Config
	if config == nil {
		config = map[string]any{}
	}
	cfgopts := map[string]any{}
	if co, ok := config["options"]; ok && co != nil {
		if cm, ok := co.(map[string]any); ok {
			cfgopts = cm
		}
	}

	// The secret registry exists BEFORE validation, fed from the raw input, so
	// the constructor's own rejection of a mistyped credential is clean too.
	cleanraw := map[string]any{}
	for _, layer := range []any{core.OPTSPEC["clean"], cfgopts["clean"], opts["clean"]} {
		for k, v := range core.ToMapAny(layer) {
			cleanraw[k] = v
		}
	}
	cleancfg := makeCleanConfig(cleanraw)
	cleanctx := &core.Context{CleanCfg: cleancfg}
	cleanAddOptions(cleanctx, cleanOmit(opts, "clean"))
	for _, block := range []map[string]any{cfgopts, opts} {
		for _, s := range cleanSplit(vs.GetPath(block, []any{"clean", "values"})) {
			cleancfg.add(s)
		}
	}

	var featureorder []any
	if farr, ok := opts["feature"].([]any); ok {
		fmap := map[string]any{}
		for _, entry := range farr {
			em := core.ToMapAny(entry)
			if em == nil {
				continue
			}
			name, _ := em["name"].(string)
			if name == "" {
				continue
			}
			fopts := map[string]any{}
			for k, v := range em {
				if k != "name" {
					fopts[k] = v
				}
			}
			fmap[name] = fopts
			featureorder = append(featureorder, name)
		}
		opts["feature"] = fmap
	}

	if fm, ok := featureDefaults(core.ToMapAny(config["feature"]), opts["feature"]); ok {
		opts["feature"] = fm
	}

	optspec := core.OPTSPEC

	// Preserve system.fetch before merge/validate.
	var sysFetch any
	if sf := vs.GetPath(opts, []any{"system", "fetch"}); sf != nil {
		sysFetch = sf
	}

	// Clone the config side before merging: `config` is a process-wide
	// singleton (see core.SharedConfig), and Merge would otherwise use its
	// nested maps as merge TARGETS — one instance's options (server, headers,
	// ...) would contaminate every instance constructed after it.
	merged := vs.Merge([]any{map[string]any{}, vs.Clone(cfgopts), opts})

	// To reflect a json.Number is a string, so the validator refuses one where
	// the feature readers accept it. Canonicalise first: options decoded with
	// UseNumber() are otherwise judged by a rule nothing else applies.
	canonNumbers(merged)

	verr := refuseStrayKeys(merged, optspec)
	var validated any
	if verr == nil {
		validated, verr = vs.Validate(merged, optspec)
	}
	if verr != nil {
		return nil, cleanUtil(cleanctx,
			core.NewProjectNameError("options_invalid", verr.Error(), nil)).(*core.ProjectNameError)
	}
	opts = validated.(map[string]any)

	// Restore the suppression the optspec default would otherwise erase.
	if authsuppressed {
		opts["auth"] = nil
	}

	if base, ok := opts["base"].(string); ok && strings.Contains(base, "{") {
		testmode := false
		if ta, ok := vs.GetPath(opts, []any{"test", "active"}).(bool); ok && ta {
			testmode = true
		}
		if fa, ok := vs.GetPath(opts, []any{"feature", "test", "active"}).(bool); ok && fa {
			testmode = true
		}
		server := core.ToMapAny(opts["server"])
		sdkname := "SDK"
		if mn, ok := vs.GetPath(config, []any{"main", "name"}).(string); ok && mn != "" {
			sdkname = mn
		}
		missing := ""
		resolved := serverVarRe.ReplaceAllStringFunc(base, func(ph string) string {
			name := ph[1 : len(ph)-1]
			val, _ := server[name].(string)
			if val == "" {
				if testmode {
					return "test-" + name
				}
				if missing == "" {
					missing = name
				}
			}
			return val
		})
		if missing != "" {
			return nil, core.NewProjectNameError("server_var_required",
				sdkname+": the server variable '"+missing+"' is required: "+
					"the API base URL is '"+base+"' — pass "+
					`"server": map[string]any{"`+missing+`": "..."} in the SDK options`, ctx)
		}
		opts["base"] = resolved
	}

	// Restore system.fetch.
	if sysFetch != nil {
		if sys, ok := opts["system"]; ok {
			if sm, ok := sys.(map[string]any); ok {
				sm["fetch"] = sysFetch
			}
		} else {
			opts["system"] = map[string]any{"fetch": sysFetch}
		}
	}

	// Resolve the feature add-order: an explicit array order (above) wins, and
	// the names it leaves out follow it test-first, then sorted, so the outcome
	// is deterministic and `test` is the base transport of a map.
	{
		given := map[string]bool{}
		for _, n := range featureorder {
			given[n.(string)] = true
		}
		fmap := core.ToMapAny(opts["feature"])
		names := make([]string, 0, len(fmap))
		for k := range fmap {
			if !given[k] {
				names = append(names, k)
			}
		}
		sort.Strings(names)
		hasTest := false
		for _, n := range names {
			if n == "test" {
				hasTest = true
			}
		}
		ordered := make([]string, 0, len(names))
		if hasTest {
			ordered = append(ordered, "test")
			for _, n := range names {
				if n != "test" {
					ordered = append(ordered, n)
				}
			}
		} else {
			ordered = append(ordered, names...)
		}
		si := -1
		for i, n := range ordered {
			if n == "station" {
				si = i
				break
			}
		}
		if si >= 0 {
			ordered = append(ordered[:si], ordered[si+1:]...)
			ti := 0
			for i, n := range ordered {
				if n == "test" {
					ti = i + 1
					break
				}
			}
			ordered = append(ordered[:ti],
				append([]string{"station"}, ordered[ti:]...)...)
		}
		for _, n := range ordered {
			featureorder = append(featureorder, n)
		}
	}

	opts["__derived__"] = map[string]any{"featureorder": featureorder}

	// Beside the options, not in them: OptionsMap hands them to callers.
	ctx.CleanCfg = cleancfg

	// Again over the merged result: the config's own defaults can carry one.
	cleanAddOptions(cleanctx, cleanOmit(opts, "clean", "__derived__"))

	return opts, nil
}

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
func featureDefaults(cfgfeature map[string]any, feature any) (map[string]any, bool) {
	out := map[string]any{}
	if feature != nil {
		fm, ok := feature.(map[string]any)
		if !ok {
			return nil, false
		}
		for k, v := range fm {
			out[k] = v
		}
	}
	for name, fdef := range cfgfeature {
		dflt := core.ToMapAny(core.ToMapAny(fdef)["options"])
		given, named := out[name]
		if dflt == nil || (!named && dflt["active"] != true) {
			continue
		}
		gm := map[string]any{}
		if named && given != nil {
			if gm, _ = given.(map[string]any); gm == nil {
				continue
			}
		}
		merged := vs.Clone(dflt).(map[string]any)
		for k, v := range gm {
			merged[k] = v
		}
		out[name] = merged
	}
	return out, true
}

// A feature's name is not a field name: only the sensitive names inside its
// settings count, so `secrets` does not make every setting a secret. Entity
// blocks (per-entity settings, seeded records) hold no credential, and nor do
// rbac's rules, keyed by entity and operation names.
func cleanAddOptions(ctx *core.Context, opts map[string]any) {
	top := cleanOmit(opts, "feature", "entity")
	if test, ok := top["test"]; ok {
		top["test"] = cleanPlain(test, "")
	}
	cleanAddSensitive(ctx, top)
	switch feature := opts["feature"].(type) {
	case map[string]any:
		for name, fopts := range feature {
			cleanAddSensitive(ctx, cleanPlain(fopts, name))
		}
	case []any:
		for _, entry := range feature {
			m, _ := entry.(map[string]any)
			name, _ := m["name"].(string)
			cleanAddSensitive(ctx, cleanPlain(entry, name))
		}
	default:
		cleanAddSensitive(ctx, feature)
	}
}

func cleanPlain(block any, name string) any {
	if m, ok := block.(map[string]any); ok {
		if "rbac" == name {
			return cleanOmit(m, "entity", "rules")
		}
		return cleanOmit(m, "entity")
	}
	return block
}

func cleanOmit(m map[string]any, keys ...string) map[string]any {
	out := make(map[string]any, len(m))
	for k, v := range m {
		out[k] = v
	}
	for _, k := range keys {
		delete(out, k)
	}
	return out
}


// Before validate: the struct's own refusal prints the value without its
// functions, so a misspelled callback key would go unnamed.
func refuseStrayKeys(opts any, optspec map[string]any) error {
	fspecs, _ := optspec["feature"].(map[string]any)
	feature, _ := vs.GetProp(opts, "feature").(map[string]any)
	for _, name := range sortedKeys(feature) {
		fopts, ok := feature[name].(map[string]any)
		spec := specMap(fspecs[name])
		if !ok || spec == nil || spec["`$OPEN`"] != nil {
			continue
		}
		stray := []string{}
		for _, k := range sortedKeys(fopts) {
			if _, has := spec[k]; !has {
				stray = append(stray, k)
			}
		}
		if 0 < len(stray) {
			return errors.New("Unexpected keys at field feature." + name + ": " + strings.Join(stray, ", "))
		}
	}
	return nil
}

func specMap(spec any) map[string]any {
	alts, ok := spec.([]any)
	if !ok {
		m, _ := spec.(map[string]any)
		return m
	}
	from := 0
	if 0 < len(alts) && "`$NOF`" == alts[0] {
		from = 2
	}
	for i := from; i < len(alts); i++ {
		if m, ok := alts[i].(map[string]any); ok {
			return m
		}
	}
	return nil
}

func sortedKeys(m map[string]any) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}
