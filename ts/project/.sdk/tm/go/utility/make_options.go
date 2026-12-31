package utility

import (
	"encoding/json"
	"maps"
	"regexp"
	"slices"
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

// The options that hold the caller's own names.
var namedOptions = []string{"headers", "params", "server.variable"}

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
	if at, circular := core.RingAt(options); circular {
		return nil, core.NewProjectNameError("options_invalid",
			sdkname+": the "+at+" option is a circular reference", ctx)
	}

	given := options
	opts := vs.Clone(options).(map[string]any)
	for _, id := range namedOptions {
		if names := core.NameMap(readOption(opts, id)); nil != names {
			placeOption(opts, core.OptionPath(id), core.SentForm(names))
		}
	}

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

	// The chosen set's auth options and exchange sit beneath the caller's, as
	// the primary's do. A set of several schemes places each where the API
	// declares it.
	chosen, serr := authSet(ctx, cleanctx, config, given, opts, cfgopts, sdkname)
	if serr != nil {
		return nil, serr
	}
	var set map[string]any
	if nil != chosen {
		set = chosen.set
	}
	if nil != set {
		schemes := core.SetSchemes(set)
		var lone map[string]any
		if 1 == len(schemes) {
			lone = schemes[0]
		}
		setname, _ := set["name"].(string)
		if nil == lone {
			for _, key := range schemeAuthKeys {
				if val := readOption(given, "auth."+key); nil != val && "" != val {
					return nil, cleanUtil(cleanctx, core.NewProjectNameError("set_placement",
						sdkname+": the auth set '"+setname+"' places each of its schemes where the API "+
							"declares it, so it takes no "+core.OptionPath("auth."+key)+" option",
						ctx)).(*core.ProjectNameError)
				}
			}
			_, hassecrets := core.ToMapAny(config["feature"])["secrets"]
			if secretname, _ := core.OptionWalk(opts, core.FeaturePath("secrets", "name")).(string); hassecrets &&
				"" != secretname {
				return nil, cleanUtil(cleanctx, core.NewProjectNameError("secrets_name",
					sdkname+": the auth set '"+setname+"' asks the secrets feature for each of its "+
						"credentials by its option's id, so it takes no "+core.FeaturePath("secrets", "name")+
						" option", ctx)).(*core.ProjectNameError)
			}
		}
		if nil == lone {
			cfgopts = schemeAuth(cfgopts, map[string]any{})
		} else if lauth := core.ToMapAny(lone["auth"]); nil != lauth {
			cfgopts = schemeAuth(cfgopts, lauth)
		}
		config, cfgopts = setExchange(config, cfgopts, set)
	}

	if fdefaults := featureDefaults(core.ToMapAny(config["feature"]), opts, cfgopts); nil != fdefaults {
		opts["feature"] = fdefaults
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
	beneath := vs.Clone(cfgopts)
	// A header of the caller's replaces the default of its name in any case.
	for name := range core.ToMapAny(readOption(opts, "headers")) {
		core.DropHeaders(core.ToMapAny(readOption(beneath, "headers")), strings.ToLower(name))
	}
	merged := overlay(beneath, opts).(map[string]any)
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
			// A feature's option is required only where that feature is active.
			if "" != entry.Feature && !featureActive(opts, entry.Feature) {
				continue
			}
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
			variables = overlay(own, vs.Clone(core.SentForm(core.NameMap(gvars))))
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

	// Where the project requires its credential, a client is refused without
	// the chosen set's, unless auth is off, the client is in test mode, or the
	// secrets or station feature supplies it later. With none chosen, every set
	// is named.
	sets, _ := config["sets"].([]any)
	required := []map[string]any{}
	for _, s := range sets {
		if sm := core.ToMapAny(s); 0 < len(stringList(sm["credential"])) {
			required = append(required, sm)
		}
	}
	credential := stringList(config["credential"])
	if nil != set {
		credential = []string{}
		for _, id := range stringList(set["credential"]) {
			credential = append(credential, core.OptionPath(id))
		}
	}
	missing := []string{}
	for _, path := range credential {
		if val, _ := core.OptionWalk(opts, path).(string); "" == val {
			missing = append(missing, path)
		}
	}
	if 0 < len(missing) && !authoff && !testmode && !secretsActive(opts) {
		words := ""
		if nil != chosen && "first" == chosen.by && 1 < len(required) {
			each := []string{}
			for _, s := range required {
				ids := []string{}
				for _, id := range stringList(s["credential"]) {
					ids = append(ids, "`"+core.OptionPath(id)+"`")
				}
				each = append(each, strings.Join(ids, " and "))
			}
			words = "set " + strings.Join(each, ", or ")
		} else {
			plural := ""
			if 1 < len(missing) {
				plural = "s"
			}
			words = "set the " + strings.Join(missing, " and ") + " option" + plural
		}
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("auth_required",
			sdkname+": the API requires a credential: "+words+", or, for a client that calls "+
				"only endpoints needing no credential, set "+core.OptionPath("auth.active")+" to false",
			ctx)).(*core.ProjectNameError)
	}

	if nil != set && !authoff {
		placeOption(opts, core.OptionPath("auth.scheme"), set["name"])
		var signs map[string]any
		for _, s := range core.SetSchemes(set) {
			if "hmac" == s["kind"] {
				signs = s
				break
			}
		}
		hmacon := true == readOption(opts, "feature.hmac.active")
		if 0 < len(stringList(set["credential"])) && nil != signs && !testmode && !hmacon {
			which := "is not in this SDK:"
			if _, has := core.ToMapAny(config["feature"])["hmac"]; has {
				which = "is not active: set " + core.FeaturePath("hmac", "active") + ", or"
			}
			name, _ := signs["name"].(string)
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

	var derivedSet any
	if nil != set && !authoff {
		derivedSet = vs.Clone(set)
	}

	givenbase, _ := readOption(given, "base").(string)
	variable, _ := vs.Clone(ownVariables(given)).(map[string]any)

	// Last, once the options are final: each is read here, once, by its path.
	ctx.Optable = core.MakeOptionTable(opts, core.OptionDerived{
		FeatureOrder: featureorder,
		TestMode:     testmode,
		Set:          derivedSet,
		AllowMethod:  core.AllowSet(readOption(opts, "allow.method")),
		AllowOp:      core.AllowSet(readOption(opts, "allow.op")),
		Server:       map[string]any{"base": "" != givenbase, "variable": variable},
	})

	return opts, nil
}

// The variables a point's servers take: the caller's, else the option's own
// default; never the base URL's.
func ownVariables(given map[string]any) any {
	own, set := core.OptionLookup(given, core.OptionPath("server.variable"))
	if entry := core.OPTION["server.variable"]; !set && nil != entry && entry.Active {
		return entry.Default
	}
	return own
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

// The set the caller names, else the server in use's, else the first whose
// every credential has a value, else the first.
type chosenSet struct {
	set map[string]any
	by  string
}

func authSet(ctx *core.Context, cleanctx *core.Context, config map[string]any, given map[string]any,
	opts map[string]any, cfgopts map[string]any, sdkname string) (*chosenSet, error) {
	sets, _ := config["sets"].([]any)
	if false == readOption(given, "auth.active") || 0 == len(sets) {
		return nil, nil
	}

	servers, _ := config["servers"].([]any)
	var server map[string]any
	if named, ok := readOption(given, "server.name").(string); ok {
		for _, s := range servers {
			if sm := core.ToMapAny(s); named == sm["name"] {
				server = sm
				break
			}
		}
	} else if givenbase, _ := readOption(given, "base").(string); "" == givenbase && 0 < len(servers) {
		server = core.ToMapAny(servers[0])
	}
	name, _ := readOption(given, "auth.scheme").(string)
	if "" == name {
		if served, ok := server["set"].(string); ok {
			name = served
		} else {
			name, _ = server["scheme"].(string)
		}
	}
	if "" != name {
		found, err := namedSet(ctx, cleanctx, sets, name, sdkname)
		if nil != err {
			return nil, err
		}
		return &chosenSet{set: found, by: "name"}, nil
	}

	value := func(id string) bool {
		if "" == id {
			return false
		}
		val := core.OptionWalk(opts, core.OptionPath(id))
		if nil == val {
			val = core.OptionWalk(cfgopts, core.OptionPath(id))
		}
		text, _ := val.(string)
		return "" != text
	}
	for _, s := range sets {
		sm := core.ToMapAny(s)
		met := true
		for _, scheme := range core.SetSchemes(sm) {
			met = met && schemeMet(scheme, value)
		}
		if met {
			return &chosenSet{set: sm, by: "met"}, nil
		}
	}
	return &chosenSet{set: core.ToMapAny(sets[0]), by: "first"}, nil
}

// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
func schemeMet(scheme map[string]any, value func(id string) bool) bool {
	slot := core.ToMapAny(scheme["slot"])
	id := func(key string) string {
		text, _ := slot[key].(string)
		return text
	}
	switch scheme["kind"] {
	case "client":
		return value(id("token")) || (value(id("id")) && value(id("secret")))
	case "refresh":
		return value(id("token")) || value(id("refresh"))
	}
	for key := range slot {
		if !value(id(key)) {
			return false
		}
	}
	return true
}

// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
func namedSet(ctx *core.Context, cleanctx *core.Context, sets []any, name string,
	sdkname string) (map[string]any, error) {
	key := func(n string) string {
		parts := strings.Split(n, "+")
		sort.Strings(parts)
		return strings.Join(parts, "+")
	}
	for _, s := range sets {
		sm := core.ToMapAny(s)
		if setname, _ := sm["name"].(string); key(name) == key(setname) {
			return sm, nil
		}
	}

	declared := false
	kinded := []string{}
	for _, s := range sets {
		for _, scheme := range core.SetSchemes(core.ToMapAny(s)) {
			sname, _ := scheme["name"].(string)
			declared = declared || name == sname
			if name == scheme["kind"] && !slices.Contains(kinded, sname) {
				kinded = append(kinded, sname)
			}
		}
	}
	holding := func(names []string) []string {
		out := []string{}
		for _, s := range sets {
			sm := core.ToMapAny(s)
			for _, scheme := range core.SetSchemes(sm) {
				if sname, _ := scheme["name"].(string); slices.Contains(names, sname) {
					setname, _ := sm["name"].(string)
					out = append(out, setname)
					break
				}
			}
		}
		return out
	}

	if declared || 1 == len(kinded) {
		scheme := name
		if !declared {
			scheme = kinded[0]
		}
		for _, s := range sets {
			sm := core.ToMapAny(s)
			if schemes := core.SetSchemes(sm); 1 == len(schemes) && scheme == schemes[0]["name"] {
				return sm, nil
			}
		}
		sending := holding([]string{scheme})
		which := "one of the sets "
		if 1 == len(sending) {
			which = "the set "
		}
		quoted := []string{}
		for _, n := range sending {
			quoted = append(quoted, "'"+n+"'")
		}
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_unknown",
			sdkname+": no set sends the auth scheme '"+scheme+"' alone: name "+which+
				strings.Join(quoted, ", "), ctx)).(*core.ProjectNameError)
	}

	if 1 < len(kinded) {
		return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_ambiguous",
			sdkname+": the API declares "+strconv.Itoa(len(kinded))+" '"+name+
				"' schemes: name one of "+strings.Join(holding(kinded), ", "), ctx)).(*core.ProjectNameError)
	}

	names := []string{}
	for _, s := range sets {
		if setname, _ := core.ToMapAny(s)["name"].(string); "" != setname {
			names = append(names, setname)
		}
	}
	declares := "none"
	if 0 < len(names) {
		declares = strings.Join(names, ", ")
	}
	return nil, cleanUtil(cleanctx, core.NewProjectNameError("scheme_unknown",
		sdkname+": no auth scheme is named '"+name+"': the API declares "+declares,
		ctx)).(*core.ProjectNameError)
}

// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option. The
// config is shared by every client, so the maps on the way are copied.
func setExchange(config map[string]any, cfgopts map[string]any,
	set map[string]any) (map[string]any, map[string]any) {
	var scheme, exchange map[string]any
	for _, one := range core.SetSchemes(set) {
		if exchange = core.ToMapAny(one["exchange"]); nil != exchange {
			scheme = one
			break
		}
	}
	feature := core.ToMapAny(config["feature"])
	secrets := core.ToMapAny(feature["secrets"])
	fopts := core.ToMapAny(secrets["options"])
	if nil == exchange || nil == fopts {
		return config, cfgopts
	}
	block := core.FeaturePath("secrets", "exchange")
	own := map[string]any{}
	placed := cfgopts
	copied := false
	for _, key := range vs.KeysOf(exchange) {
		at := core.FeaturePath("secrets", "exchange."+key)
		if bound, ok := core.ToMapAny(scheme["slot"])["scope"].(string); "scope" == key && ok {
			at = core.OptionPath(bound)
		}
		if block+"."+key == at {
			own[key] = vs.Clone(exchange[key])
		} else {
			if !copied {
				placed = vs.Clone(cfgopts).(map[string]any)
				copied = true
			}
			placeOption(placed, at, vs.Clone(exchange[key]))
		}
	}
	beneath, _ := vs.Clone(fopts["exchange"]).(map[string]any)
	if nil == beneath {
		beneath = map[string]any{}
	}
	options := maps.Clone(fopts)
	options["exchange"] = overlay(beneath, own)
	nsecrets := maps.Clone(secrets)
	nsecrets["options"] = options
	nfeature := maps.Clone(feature)
	nfeature["secrets"] = nsecrets
	nconfig := maps.Clone(config)
	nconfig["feature"] = nfeature
	return nconfig, placed
}

// The strings a list holds.
func stringList(list any) []string {
	items, _ := list.([]any)
	out := []string{}
	for _, item := range items {
		if text, ok := item.(string); ok {
			out = append(out, text)
		}
	}
	return out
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

// Whether a feature starts: its switch may sit outside the feature map.
func starts(name string, dflt map[string]any, layers ...map[string]any) bool {
	path := core.FeaturePath(name, "active")
	for _, layer := range layers {
		if given := core.OptionWalk(layer, path); nil != given {
			return true == given
		}
	}
	return true == dflt["active"]
}

// The model's options for a feature sit beneath the caller's.
func featureDefaults(cfgfeature map[string]any, opts map[string]any, cfgopts map[string]any) any {
	feature := opts["feature"]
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
		if !ok || (nil == fopts && !starts(name, dflt, opts, cfgopts)) {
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

// Whether the constructor turns a feature on, asked before there is a table.
func featureActive(options map[string]any, name string) bool {
	return true == core.FeatureOption(&core.Context{Options: options}, name, "active")
}
