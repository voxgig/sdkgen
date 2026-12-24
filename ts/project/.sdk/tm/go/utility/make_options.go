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

// The auth options a scheme sets, by the key after `auth.` in each option's id.
var schemeAuthKeys = []string{"prefix", "name"}

// A credential is one by its record, wherever the model moves it.
var secretOptions = optionsWhere(func(entry *core.OptionEntry) bool {
	return entry.Active && entry.Secret
})

var requiredOptions = optionsWhere(func(entry *core.OptionEntry) bool {
	return entry.Required
})

// The options whose type the spec cannot default: lists and integers.
var typedOptions = optionsWhere(func(entry *core.OptionEntry) bool {
	return entry.Active && nil != entry.Default
})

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

	opts := vs.Clone(options).(map[string]any)

	config := ctx.Config
	if config == nil {
		config = map[string]any{}
	}
	cfgopts := map[string]any{}
	if cm, ok := config["options"].(map[string]any); ok {
		cfgopts = cm
	}
	sdkname := "SDK"
	if mn, ok := vs.GetPath(config, []any{"main", "name"}).(string); ok && mn != "" {
		sdkname = mn
	}
	given := options

	// Registered BEFORE validation, so refusing a mistyped credential is clean too.
	cleandefaults := cleanDefaults()
	cleanopts := cleanDefaults()
	for _, layer := range []map[string]any{cfgopts, opts} {
		for _, key := range cleanSettings {
			val := readOption(layer, "clean."+key)
			if nil != val && core.KindOf(val) == core.KindOf(cleandefaults[key]) {
				cleanopts[key] = val
			}
		}
	}
	cleancfg := makeCleanConfig(cleanopts)
	cleanctx := &core.Context{CleanCfg: cleancfg}
	cleanAddSettings(cleanctx, opts)
	for _, block := range []map[string]any{cfgopts, opts} {
		for _, s := range cleanValues(readOption(block, "clean.values")) {
			cleancfg.add(s)
		}
	}

	var featureorder []string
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
	addSecrets(cleancfg, opts)

	// Refused before validation: an option in a former form, at a former path,
	// or retired, naming what to set now.
	if refused := core.RefusedOption(opts); nil != refused {
		return nil, cleanUtil(cleanctx, core.NewProjectNameError(refused.Code,
			sdkname+": the "+refused.At+" option "+refused.Text, ctx)).(*core.ProjectNameError)
	}

	// Either switch puts the client in test mode; the mock transport is on
	// unless the caller switched the feature off itself.
	if true == readOption(opts, "test.active") && nil != core.ToMapAny(config["feature"])["test"] {
		if _, set := core.OptionLookup(opts, core.FeaturePath("test", "active")); !set {
			placeOption(opts, core.FeaturePath("test", "active"), true)
		}
	}

	if fdefaults := featureDefaults(core.ToMapAny(config["feature"]), opts["feature"]); nil != fdefaults {
		opts["feature"] = fdefaults
	}

	// The chosen scheme's auth options sit beneath the caller's, as the primary's do.
	scheme, serr := authScheme(ctx, cleanctx, config, given, sdkname)
	if serr != nil {
		return nil, serr
	}
	if sauth := core.ToMapAny(scheme["auth"]); sauth != nil {
		cfgopts = schemeAuth(cfgopts, sauth)
	}

	if customUtils := core.ToMapAny(readOption(opts, "utility")); customUtils != nil {
		utility := ctx.Utility
		if utility != nil {
			for key, val := range customUtils {
				if !overrideUtil(utility, key, val) {
					utility.Custom[key] = val
				}
			}
		}
	}

	// Kept aside from validation; nil is the SDK's own transport.
	sysFetch := readOption(opts, "system.fetch")

	// Cloned: the process-wide config (see core.SharedConfig) must not carry
	// one client's options into the next.
	merged := overlay(vs.Clone(cfgopts), opts).(map[string]any)
	for _, entry := range typedOptions {
		if _, set := core.OptionLookup(merged, entry.Path); !set {
			placeOption(merged, entry.Path, vs.Clone(entry.Default))
		}
	}

	// To reflect a json.Number is a string, so the validator refuses one where
	// the feature readers accept it. Canonicalise first: options decoded with
	// UseNumber() are otherwise judged by a rule nothing else applies.
	canonNumbers(merged)
	addSecrets(cleancfg, merged)

	validated, verr := vs.Validate(merged, givenOptspec(core.OPTSPEC, merged))
	if verr != nil {
		return nil, cleanUtil(cleanctx,
			core.NewProjectNameError("options_invalid", verr.Error(), nil)).(*core.ProjectNameError)
	}
	opts = validated.(map[string]any)

	if nil != sysFetch {
		placeOption(opts, core.OptionPath("system.fetch"), sysFetch)
	}

	authoff := false == readOption(opts, "auth.active")

	testmode := true == readOption(opts, "test.active") ||
		true == readOption(opts, "feature.test.active")

	if !testmode {
		for _, entry := range requiredOptions {
			if val := core.OptionWalk(opts, entry.Path); nil == val || "" == val {
				return nil, cleanUtil(cleanctx, core.NewProjectNameError("option_required",
					sdkname+": the "+entry.Path+" option is required", ctx)).(*core.ProjectNameError)
			}
		}
	}

	// A server named by the caller gives the base URL, unless the caller gave
	// one, and its variables' defaults, beneath the caller's.
	variables := readOption(opts, "server.variable")
	if named, ok := readOption(given, "server.name").(string); ok {
		var found map[string]any
		names := []string{}
		servers, _ := config["servers"].([]any)
		for _, s := range servers {
			sm := core.ToMapAny(s)
			sn, _ := sm["name"].(string)
			names = append(names, sn)
			if nil == found && named == sn {
				found = sm
			}
		}
		if nil == found {
			declared := "none"
			if 0 < len(names) {
				declared = strings.Join(names, ", ")
			}
			return nil, cleanUtil(cleanctx, core.NewProjectNameError("server_unknown",
				sdkname+": no server is named '"+named+"': the API declares "+declared,
				ctx)).(*core.ProjectNameError)
		}
		if givenbase, _ := readOption(given, "base").(string); "" == givenbase {
			placeOption(opts, core.OptionPath("base"), found["url"])
		}
		own, _ := vs.Clone(found["variables"]).(map[string]any)
		if nil == own {
			own = map[string]any{}
		}
		variables = own
		if gvars, set := core.OptionLookup(given, core.OptionPath("server.variable")); set {
			variables = overlay(own, vs.Clone(gvars))
		}
		placeOption(opts, core.OptionPath("server.variable"), variables)
	}

	if base, ok := readOption(opts, "base").(string); ok && strings.Contains(base, "{") {
		vars := core.ToMapAny(variables)
		var unfilled error
		resolved := serverVarRe.ReplaceAllStringFunc(base, func(ph string) string {
			name := ph[1 : len(ph)-1]
			val, _ := vars[name].(string)
			if "" == val && nil == unfilled {
				if testmode {
					return "test-" + name
				}
				unfilled = cleanUtil(cleanctx, core.NewProjectNameError("server_var_required",
					sdkname+": the server variable '"+name+"' is required: "+
						"the API base URL is '"+base+"' — pass "+
						passedOption(core.OptionPath("server.variable"), "{ "+name+": '...' }")+
						" in the SDK options", ctx)).(*core.ProjectNameError)
			}
			return val
		})
		if nil != unfilled {
			return nil, unfilled
		}
		placeOption(opts, core.OptionPath("base"), resolved)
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
	if el, ok := readOption(opts, "extend").([]any); ok {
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
	// the client is in test mode, or the secrets or station feature supplies it later.
	missing := []string{}
	credential, _ := config["credential"].([]any)
	if sc, ok := scheme["credential"].([]any); ok {
		credential = sc
	}
	for _, n := range credential {
		path, _ := n.(string)
		if val, _ := core.OptionWalk(opts, path).(string); "" == val {
			missing = append(missing, path)
		}
	}
	if 0 < len(missing) && !authoff && !testmode && !secretsActive(opts) {
		plural := ""
		if 1 < len(missing) {
			plural = "s"
		}
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("auth_required",
			sdkname+": the API requires a credential: set the "+strings.Join(missing, " and ")+
				" option"+plural+", or, for a client that calls only endpoints needing no "+
				"credential, set "+core.OptionPath("auth.active")+" to false",
			ctx)).(*core.ProjectNameError)
	}

	if scheme != nil && !authoff {
		placeOption(opts, core.OptionPath("auth.scheme"), scheme["name"])
		hmacon := true == readOption(opts, "feature.hmac.active")
		if "hmac" == scheme["kind"] && !testmode && !hmacon {
			which := "is not in this SDK:"
			if _, has := core.ToMapAny(config["feature"])["hmac"]; has {
				which = "is not active: set " + core.FeaturePath("hmac", "active") + ", or"
			}
			name, _ := scheme["name"].(string)
			return nil, cleanUtil(cleanctx, core.NewProjectNameError("hmac_inactive",
				sdkname+": the auth scheme '"+name+"' signs every request, and the hmac "+
					"feature that signs "+which+" choose another scheme with "+
					core.OptionPath("auth.scheme"), ctx)).(*core.ProjectNameError)
		}
	}

	// Resolve the feature add-order: an explicit array order (above) wins, and
	// the names it leaves out follow it test-first, then sorted, so the outcome
	// is deterministic and `test` is the base transport of a map. A feature this
	// SDK generates is placed too where its switch sits outside the map.
	{
		inorder := map[string]bool{}
		for _, n := range featureorder {
			inorder[n] = true
		}
		fmap := core.ToMapAny(opts["feature"])
		names := make([]string, 0, len(fmap))
		for k := range fmap {
			if !inorder[k] {
				names = append(names, k)
			}
		}
		for _, n := range generated {
			if _, listed := fmap[n]; !listed && !inorder[n] &&
				true == readOption(opts, "feature."+n+".active") {
				names = append(names, n)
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
		featureorder = append(featureorder, ordered...)
	}

	// Beside the options, not in them: Options() hands them to callers.
	ctx.CleanCfg = cleancfg

	// Again over the merged result: the config's own defaults can carry one.
	cleanAddSettings(cleanctx, opts)

	var derivedScheme any
	if scheme != nil && !authoff {
		derivedScheme = vs.Clone(scheme)
	}

	// Last, once the options are final: each is read here, once, by its path.
	ctx.Optable = core.MakeOptionTable(opts, core.OptionDerived{
		FeatureOrder: featureorder,
		TestMode:     testmode,
		Scheme:       derivedScheme,
		AllowMethod:  core.AllowSet(readOption(opts, "allow.method")),
		AllowOp:      core.AllowSet(readOption(opts, "allow.op")),
	})

	return opts, nil
}

// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it.
func overlay(base any, over any) any {
	bm, bok := base.(map[string]any)
	om, ook := over.(map[string]any)
	if !bok || !ook {
		return over
	}
	for key, val := range om {
		bm[key] = overlay(bm[key], val)
	}
	return bm
}

// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
func schemeAuth(cfgopts map[string]any, auth map[string]any) map[string]any {
	out := vs.Clone(cfgopts).(map[string]any)
	for _, key := range schemeAuthKeys {
		if val, has := auth[key]; has {
			placeOption(out, core.OptionPath("auth."+key), val)
		} else {
			removeOption(out, core.OptionPath("auth."+key))
		}
	}
	return out
}

// An option's value at its path in a map, by its id.
func readOption(m any, id string) any {
	return core.OptionWalk(m, core.OptionPath(id))
}

// Sets a value at a path, making the maps absent on the way. A value on the
// way that is not a map is left for validation to refuse.
func placeOption(m map[string]any, path string, value any) {
	keys := strings.Split(path, ".")
	node := m
	for _, key := range keys[:len(keys)-1] {
		if nil == node[key] {
			node[key] = map[string]any{}
		}
		next, ok := node[key].(map[string]any)
		if !ok {
			return
		}
		node = next
	}
	node[keys[len(keys)-1]] = value
}

func removeOption(m map[string]any, path string) {
	keys := strings.Split(path, ".")
	node := m
	for _, key := range keys[:len(keys)-1] {
		next, ok := node[key].(map[string]any)
		if !ok {
			return
		}
		node = next
	}
	delete(node, keys[len(keys)-1])
}

func addSecrets(cfg *cleanConfig, opts map[string]any) {
	for _, entry := range secretOptions {
		cfg.addSensitive(core.OptionWalk(opts, entry.Path), true, 0, nil)
	}
}

// A value as a caller passes it at a path, in the words every target's
// message uses: `{ a: { b: value } }`.
func passedOption(path string, value string) string {
	keys := strings.Split(path, ".")
	out := value
	for i := len(keys) - 1; 0 <= i; i-- {
		out = "{ " + keys[i] + ": " + out + " }"
	}
	return out
}

func optionsWhere(keep func(entry *core.OptionEntry) bool) []*core.OptionEntry {
	out := []*core.OptionEntry{}
	for _, entry := range core.OPTION {
		if keep(entry) {
			out = append(out, entry)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Slot < out[j].Slot })
	return out
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
func authScheme(ctx *core.Context, cleanctx *core.Context, config map[string]any,
	given map[string]any, sdkname string) (map[string]any, error) {
	schemes, _ := config["schemes"].([]any)
	if false == readOption(given, "auth.active") || 0 == len(schemes) {
		return nil, nil
	}

	servers, _ := config["servers"].([]any)
	var server map[string]any
	if want, ok := readOption(given, "server.name").(string); ok {
		for _, s := range servers {
			if sm := core.ToMapAny(s); want == sm["name"] {
				server = sm
				break
			}
		}
	} else if base, _ := readOption(given, "base").(string); "" == base && 0 < len(servers) {
		server = core.ToMapAny(servers[0])
	}
	name, _ := readOption(given, "auth.scheme").(string)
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
	where := func(scheme map[string]any) string {
		if in, _ := core.ToMapAny(scheme["auth"])["in"].(string); "" != in {
			return in
		}
		return "header"
	}
	primary := where(core.ToMapAny(schemes[0]))
	if "hmac" != found["kind"] && where(found) != primary {
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_placement",
			sdkname+": the auth scheme '"+name+"' sends its credential in the "+
				where(found)+", and this client places one in the "+primary,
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

// The model's options for a feature sit beneath the caller's.
func featureDefaults(cfgfeature map[string]any, feature any) any {
	given, ok := feature.(map[string]any)
	if nil != feature && !ok {
		return feature
	}
	out := map[string]any{}
	for k, v := range given {
		out[k] = v
	}
	for name, fdef := range cfgfeature {
		dflt, ok := core.ToMapAny(fdef)["options"].(map[string]any)
		fopts, named := out[name]
		if !ok || (nil == fopts && true != dflt["active"]) {
			continue
		}
		if _, ismap := fopts.(map[string]any); nil != fopts && !ismap {
			continue
		}
		if named {
			out[name] = overlay(vs.Clone(dflt), fopts)
		} else {
			out[name] = vs.Clone(dflt)
		}
	}
	if nil == feature && 0 == len(out) {
		return nil
	}
	return out
}

// Registration skips rbac's rules, keyed by entity and op names, the test
// feature's entity data, and the clean settings wherever the model places
// them. The keys under `feature` name features, not fields: `secrets` is no secret.
func cleanAddSettings(ctx *core.Context, opts map[string]any) {
	cleanAddSensitive(ctx, cleanOmitSettings(cleanOmit(opts, "feature")))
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

// The clean settings register nothing, wherever the model places them.
func cleanOmitSettings(opts map[string]any) map[string]any {
	out := cleanOmit(opts, "clean")
	for _, key := range cleanSettings {
		out = cleanOmitAt(out, strings.Split(core.OptionPath("clean."+key), "."))
	}
	return out
}

func cleanOmitAt(m map[string]any, path []string) map[string]any {
	inner, has := m[path[0]]
	if !has {
		return m
	}
	if 1 == len(path) {
		return cleanOmit(m, path[0])
	}
	sub, ok := inner.(map[string]any)
	if !ok {
		return m
	}
	out := cleanOmit(m)
	out[path[0]] = cleanOmitAt(sub, path[1:])
	return out
}

// The secrets and station features supply the credential at the transport,
// after the construction check and the auth step.
func secretsActive(options map[string]any) bool {
	return core.SecretsActive(&core.Context{Options: options})
}
