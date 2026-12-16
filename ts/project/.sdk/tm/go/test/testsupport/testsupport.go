// Package testsupport holds what the SDK's test packages share: Go shares a
// helper between packages only through a package of its own.
package testsupport

import (
	"sort"
	"strings"

	sdk "GOMODULE"
	"GOMODULE/core"
)

// Each option the model sets elsewhere than the generator: from where, to where.
var toPath, toHome = optionMoves()

func optionMoves() ([][2]string, [][2]string) {
	ids := []string{}
	for id, entry := range core.OPTION {
		if "" != entry.Home {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	topath, tohome := [][2]string{}, [][2]string{}
	for _, id := range ids {
		entry := core.OPTION[id]
		topath = append(topath, [2]string{entry.Home, entry.Path})
		tohome = append(tohome, [2]string{entry.Path, entry.Home})
	}
	return deepest(topath), deepest(tohome)
}

func deepest(moves [][2]string) [][2]string {
	sort.SliceStable(moves, func(i, j int) bool {
		return strings.Count(moves[i][0], ".") > strings.Count(moves[j][0], ".")
	})
	return moves
}

// AtPath moves options a test writes at the generator's paths to this SDK's
// model paths.
func AtPath(opts map[string]any) map[string]any {
	return moved(opts, toPath)
}

// AtHome gives options this SDK hands back where the generator sets them.
func AtHome(opts map[string]any) map[string]any {
	return moved(opts, toHome)
}

// PathOf gives where this SDK's model sets what the generator sets at a path.
func PathOf(home string) string {
	return renamed(home, toPath)
}

// HomeOf gives where the generator sets what this SDK's model sets at a path.
func HomeOf(path string) string {
	return renamed(path, toHome)
}

func renamed(path string, moves [][2]string) string {
	best := -1
	for i, move := range moves {
		if (path == move[0] || strings.HasPrefix(path, move[0]+".")) &&
			(best < 0 || len(move[0]) > len(moves[best][0])) {
			best = i
		}
	}
	if best < 0 {
		return path
	}
	return moves[best][1] + path[len(moves[best][0]):]
}

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path. A feature list is moved as the map it names.
func moved(opts map[string]any, moves [][2]string) map[string]any {
	if 0 == len(moves) || nil == opts {
		return opts
	}
	out := copyMap(opts)
	list, listed := out["feature"].([]any)
	if listed {
		fmap := map[string]any{}
		for _, item := range list {
			if entry, name := named(item); "" != name {
				rest := copyMap(entry)
				delete(rest, "name")
				fmap[name] = rest
			}
		}
		out["feature"] = fmap
	}
	for _, move := range moves {
		if val, ok := take(out, strings.Split(move[0], ".")); ok {
			put(out, strings.Split(move[1], "."), val)
		}
	}
	if listed {
		fmap, _ := out["feature"].(map[string]any)
		entry := func(name string) map[string]any {
			item := map[string]any{"name": name}
			rest, _ := fmap[name].(map[string]any)
			for k, v := range rest {
				item[k] = v
			}
			return item
		}
		rebuilt, seen := []any{}, map[string]bool{}
		for _, item := range list {
			if _, name := named(item); "" != name {
				seen[name] = true
				rebuilt = append(rebuilt, entry(name))
			} else {
				rebuilt = append(rebuilt, item)
			}
		}
		rest := []string{}
		for name := range fmap {
			if !seen[name] {
				rest = append(rest, name)
			}
		}
		sort.Strings(rest)
		for _, name := range rest {
			rebuilt = append(rebuilt, entry(name))
		}
		out["feature"] = rebuilt
	}
	return out
}

func named(item any) (map[string]any, string) {
	entry, _ := item.(map[string]any)
	name, _ := entry["name"].(string)
	return entry, name
}

func copyMap(m map[string]any) map[string]any {
	out := make(map[string]any, len(m))
	for k, v := range m {
		if vm, ok := v.(map[string]any); ok {
			out[k] = copyMap(vm)
		} else {
			out[k] = v
		}
	}
	return out
}

func take(node map[string]any, keys []string) (any, bool) {
	chain := []map[string]any{node}
	for _, key := range keys[:len(keys)-1] {
		next, ok := node[key].(map[string]any)
		if !ok {
			return nil, false
		}
		node = next
		chain = append(chain, node)
	}
	last := keys[len(keys)-1]
	val, has := node[last]
	if !has {
		return nil, false
	}
	delete(node, last)
	for i := len(chain) - 1; 0 < i && 0 == len(chain[i]); i-- {
		delete(chain[i-1], keys[i-1])
	}
	return val, true
}

func put(node map[string]any, keys []string, val any) {
	for _, key := range keys[:len(keys)-1] {
		next, ok := node[key].(map[string]any)
		if !ok {
			next = map[string]any{}
			node[key] = next
		}
		node = next
	}
	last := keys[len(keys)-1]
	here, isMap := node[last].(map[string]any)
	given, givenMap := val.(map[string]any)
	if !isMap || !givenMap {
		node[last] = val
		return
	}
	merged := map[string]any{}
	for k, v := range given {
		merged[k] = v
	}
	for k, v := range here {
		merged[k] = v
	}
	node[last] = merged
}

// ExtendedClient builds a client with features of a test's own, given as
// `extend`. Where this SDK retires that option, each active one joins the
// client after construction, at the end of its features, as the constructor
// would have added it.
func ExtendedClient(opts map[string]any) (*sdk.ProjectNameSDK, error) {
	placed := AtPath(opts)
	extend, isList := placed["extend"].([]any)
	if entry := core.OPTION["extend"]; nil == entry || nil == entry.Retired || !isList {
		return sdk.NewProjectNameSDK(placed)
	}
	rest := map[string]any{}
	for k, v := range placed {
		if "extend" != k {
			rest[k] = v
		}
	}
	client, err := sdk.NewProjectNameSDK(rest)
	if nil != err {
		return nil, err
	}
	for _, f := range extend {
		if feat, ok := f.(core.Feature); ok && feat.GetActive() {
			client.GetUtility().FeatureAdd(client.GetRootCtx(), feat)
		}
	}
	return client, nil
}

// Signs tells whether a client of these options would sign: its scheme is
// one the hmac feature signs with.
func Signs(opts map[string]any) bool {
	scope := map[string]any{}
	for _, key := range []string{"auth", "server", "base"} {
		if v, has := opts[key]; has {
			scope[key] = v
		}
	}
	auth, _ := AtHome(sdk.TestSDK(nil, AtPath(scope)).OptionsMap())["auth"].(map[string]any)
	name, _ := auth["scheme"].(string)
	schemes, _ := sdk.MakeConfig()["schemes"].([]any)
	for _, s := range schemes {
		if scheme, _ := s.(map[string]any); "" != name && name == scheme["name"] {
			return "hmac" == scheme["kind"]
		}
	}
	return false
}

// Keyed pins options whose client would sign to the first declared scheme
// placing a key where the primary does: a test of where the credential goes
// needs one. Nil where the API declares none.
func Keyed(opts map[string]any) map[string]any {
	if nil == opts {
		opts = map[string]any{}
	}
	if !Signs(opts) {
		return opts
	}
	config := sdk.MakeConfig()
	where := func(auth any) any {
		if in, _ := core.ToMapAny(auth)["in"].(string); "" != in {
			return in
		}
		return "header"
	}
	primary := AtHome(core.ToMapAny(config["options"]))["auth"]
	schemes, _ := config["schemes"].([]any)
	for _, s := range schemes {
		scheme, _ := s.(map[string]any)
		if "hmac" != scheme["kind"] && where(primary) == where(scheme["auth"]) {
			auth := map[string]any{}
			for k, v := range core.ToMapAny(opts["auth"]) {
				auth[k] = v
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

const Unkeyed = "a client of these options signs, and this SDK declares no scheme " +
	"placing a credential where its primary does"

// Signed switches the signer on in options whose client would sign, where
// this SDK carries it, as a caller would: such a client is refused while the
// signer is off.
func Signed(opts map[string]any) map[string]any {
	carried, _ := sdk.MakeConfig()["feature"].(map[string]any)
	if _, has := carried["hmac"]; !has || !Signs(opts) {
		return opts
	}
	feature := map[string]any{}
	for k, v := range core.ToMapAny(opts["feature"]) {
		feature[k] = v
	}
	hmac := map[string]any{}
	for k, v := range core.ToMapAny(feature["hmac"]) {
		hmac[k] = v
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
