package utility

import (
	"encoding/json"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"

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

	sdkname := "SDK"
	if mn, ok := vs.GetPath(config, []any{"main", "name"}).(string); ok && mn != "" {
		sdkname = mn
	}

	// The chosen scheme's auth options sit beneath the caller's, as the primary's do.
	scheme, serr := authScheme(ctx, cleanctx, config, options, sdkname)
	if serr != nil {
		return nil, serr
	}
	if sauth := core.ToMapAny(scheme["auth"]); sauth != nil {
		layered := map[string]any{}
		for k, v := range cfgopts {
			layered[k] = v
		}
		layered["auth"] = sauth
		cfgopts = layered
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

	validated, verr := vs.Validate(merged, givenOptspec(optspec, merged))
	if verr != nil {
		return nil, cleanUtil(cleanctx,
			core.NewProjectNameError("options_invalid", verr.Error(), nil)).(*core.ProjectNameError)
	}
	opts = validated.(map[string]any)

	// Restore the suppression the optspec default would otherwise erase.
	if authsuppressed {
		opts["auth"] = nil
	}

	testmode := false
	if ta, ok := vs.GetPath(opts, []any{"test", "active"}).(bool); ok && ta {
		testmode = true
	}
	if fa, ok := vs.GetPath(opts, []any{"feature", "test", "active"}).(bool); ok && fa {
		testmode = true
	}
	// A server named by the caller gives the base URL, unless the caller gave
	// one, and its own variables' defaults.
	server := core.ToMapAny(opts["server"])
	if given, ok := options["server"].(string); ok {
		var named map[string]any
		names := []string{}
		servers, _ := config["servers"].([]any)
		for _, s := range servers {
			sm := core.ToMapAny(s)
			if sn, _ := sm["name"].(string); sn != "" {
				names = append(names, sn)
				if nil == named && given == sn {
					named = sm
				}
			}
		}
		if nil == named {
			declared := "none"
			if 0 < len(names) {
				declared = strings.Join(names, ", ")
			}
			return nil, cleanUtil(cleanctx, core.NewProjectNameError("server_unknown",
				sdkname+": no server is named '"+given+"': the API declares "+declared,
				ctx)).(*core.ProjectNameError)
		}
		if base, _ := options["base"].(string); "" == base {
			opts["base"] = named["url"]
		}
		server = core.ToMapAny(named["variables"])
	}

	if base, ok := opts["base"].(string); ok && strings.Contains(base, "{") {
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

	// An active feature is one this SDK generates, or one an extend instance
	// carries (station's adopt path): the constructor can add no other.
	generated := []string{}
	for fname := range core.ToMapAny(config["feature"]) {
		generated = append(generated, fname)
	}
	sort.Strings(generated)
	known := map[string]bool{}
	for _, fname := range generated {
		known[fname] = true
	}
	if el, ok := opts["extend"].([]any); ok {
		for _, f := range el {
			if feat, ok := f.(core.Feature); ok {
				known[feat.GetName()] = true
			}
		}
	}
	fmap := core.ToMapAny(opts["feature"])
	fnames := []string{}
	for fname := range fmap {
		fnames = append(fnames, fname)
	}
	sort.Strings(fnames)
	for _, fname := range fnames {
		if fa, _ := core.ToMapAny(fmap[fname])["active"].(bool); fa && !known[fname] {
			declared := "none"
			if 0 < len(generated) {
				declared = strings.Join(generated, ", ")
			}
			return nil, cleanUtil(cleanctx, core.NewProjectNameError("feature_unknown",
				sdkname+": no feature is named '"+fname+"': the SDK generates "+declared,
				ctx)).(*core.ProjectNameError)
		}
	}

	// Refused without the credential the scheme needs, unless auth is off,
	// the client is in test mode, or the secrets feature supplies it later.
	needed := []string{}
	credential, _ := config["credential"].([]any)
	if sc, ok := scheme["credential"].([]any); ok {
		credential = sc
	}
	for _, n := range credential {
		name, _ := n.(string)
		if val, _ := opts[name].(string); "" == val {
			needed = append(needed, name)
		}
	}
	if 0 < len(needed) && !authsuppressed && !testmode && !secretsActive(opts) {
		plural := ""
		if 1 < len(needed) {
			plural = "s"
		}
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("auth_required",
			sdkname+": the API requires a credential: set the "+strings.Join(needed, " and ")+
				" option"+plural+", or, for a client that calls only endpoints needing no "+
				"credential, pass \"auth\": nil", ctx)).(*core.ProjectNameError)
	}

	if scheme != nil && !authsuppressed {
		if auth := core.ToMapAny(opts["auth"]); auth != nil {
			auth["scheme"] = scheme["name"]
		}
		hmacon, _ := vs.GetPath(opts, []any{"feature", "hmac", "active"}).(bool)
		if "hmac" == scheme["kind"] && !testmode && !hmacon {
			which := "is not in this SDK:"
			if _, has := core.ToMapAny(config["feature"])["hmac"]; has {
				which = "is not active: set feature.hmac.active, or"
			}
			name, _ := scheme["name"].(string)
			return nil, cleanUtil(cleanctx, core.NewProjectNameError("hmac_inactive",
				sdkname+": the auth scheme '"+name+"' signs every request, and the hmac "+
					"feature that signs "+which+" choose another scheme with auth.scheme",
				ctx)).(*core.ProjectNameError)
		}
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

	derived := map[string]any{"featureorder": featureorder, "testmode": testmode}
	if scheme != nil && !authsuppressed {
		derived["scheme"] = vs.Clone(scheme)
	}
	opts["__derived__"] = derived

	// Beside the options, not in them: OptionsMap hands them to callers.
	ctx.CleanCfg = cleancfg

	// Again over the merged result: the config's own defaults can carry one.
	cleanAddOptions(cleanctx, cleanOmit(opts, "clean", "__derived__"))

	return opts, nil
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
func authScheme(ctx *core.Context, cleanctx *core.Context, config map[string]any,
	given map[string]any, sdkname string) (map[string]any, error) {
	schemes, _ := config["schemes"].([]any)
	if authval, authgiven := given["auth"]; (authgiven && authval == nil) || 0 == len(schemes) {
		return nil, nil
	}

	servers, _ := config["servers"].([]any)
	var server map[string]any
	if want, ok := given["server"].(string); ok {
		for _, s := range servers {
			if sm := core.ToMapAny(s); want == sm["name"] {
				server = sm
				break
			}
		}
	} else if base, _ := given["base"].(string); "" == base && 0 < len(servers) {
		server = core.ToMapAny(servers[0])
	}
	name, _ := vs.GetPath(given, []any{"auth", "scheme"}).(string)
	if "" == name {
		name, _ = server["scheme"].(string)
	}
	if "" == name {
		return core.ToMapAny(schemes[0]), nil
	}

	// A declared name, else a kind exactly one scheme has.
	var found map[string]any
	kinded := []string{}
	names := []string{}
	for _, s := range schemes {
		sm := core.ToMapAny(s)
		sname, _ := sm["name"].(string)
		if "" != sname {
			names = append(names, sname)
		}
		if nil == found && name == sname {
			found = sm
		}
		if name == sm["kind"] {
			kinded = append(kinded, sname)
		}
	}
	if nil == found && 1 == len(kinded) {
		for _, s := range schemes {
			if sm := core.ToMapAny(s); name == sm["kind"] {
				found = sm
			}
		}
	}
	if nil == found && 1 < len(kinded) {
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_ambiguous",
			sdkname+": the API declares "+strconv.Itoa(len(kinded))+" '"+name+
				"' schemes: name one of "+strings.Join(kinded, ", "), ctx)).(*core.ProjectNameError)
	}
	if nil == found {
		declared := "none"
		if 0 < len(names) {
			declared = strings.Join(names, ", ")
		}
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_unknown",
			sdkname+": no auth scheme is named '"+name+"': the API declares "+declared,
			ctx)).(*core.ProjectNameError)
	}

	// PrepareAuth places a credential where the primary scheme does, and nowhere else.
	where := func(auth any) string {
		if in, _ := core.ToMapAny(auth)["in"].(string); "" != in {
			return in
		}
		return "header"
	}
	cfgauth := vs.GetPath(config, []any{"options", "auth"})
	if "hmac" != found["kind"] && where(found["auth"]) != where(cfgauth) {
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_placement",
			sdkname+": the auth scheme '"+name+"' sends its credential in the "+
				where(found["auth"])+", and this client places one in the "+where(cfgauth),
			ctx)).(*core.ProjectNameError)
	}

	return found, nil
}

// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
var givenOptspecs sync.Map

func givenOptspec(optspec map[string]any, opts any) map[string]any {
	top := unusedOptional(optspec, opts)
	named := unusedOptional(optspec["feature"], vs.GetProp(opts, "feature"))
	if 0 == len(top) && 0 == len(named) {
		return optspec
	}
	key := strings.Join(top, "\x00") + "\x01" + strings.Join(named, "\x00")
	if spec, ok := givenOptspecs.Load(key); ok {
		return spec.(map[string]any)
	}
	spec := vs.Clone(optspec).(map[string]any)
	for _, name := range top {
		delete(spec, name)
	}
	if feature, ok := spec["feature"].(map[string]any); ok {
		for _, name := range named {
			delete(feature, name)
		}
	}
	stored, _ := givenOptspecs.LoadOrStore(key, spec)
	return stored.(map[string]any)
}

// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
func unusedOptional(spec any, given any) []string {
	if nil == given {
		given = map[string]any{}
	}
	smap, ok := spec.(map[string]any)
	gmap, gok := given.(map[string]any)
	if !ok || !gok {
		return nil
	}
	drop := []string{}
	named := false
	for _, key := range vs.KeysOf(smap) {
		if strings.Contains(key, "$") {
			continue
		}
		if _, has := gmap[key]; !has && optionalEntry(smap[key]) {
			drop = append(drop, key)
		} else {
			named = true
		}
	}
	if named || vs.HasKey(smap, "`$CHILD`") {
		return drop
	}
	return nil
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
func optionalEntry(spec any) bool {
	count, _ := vs.GetElem(spec, 1).(map[string]any)
	least := vs.GetProp(count, "min")
	return vs.IsList(spec) && "`$NOF`" == vs.GetElem(spec, 0) &&
		"`$NIL`" == vs.GetElem(spec, -1) && 1 == len(count) && (1.0 == least || 1 == least)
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

// The secrets feature supplies the credential at the transport, after the
// construction check and the auth step.
func secretsActive(options map[string]any) bool {
	active, _ := vs.GetPath(options, []any{"feature", "secrets", "active"}).(bool)
	return active
}
