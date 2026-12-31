// Package testsupport holds what the SDK's test packages share: Go shares a
// helper between packages only through a package of its own.
package testsupport

import (
	"fmt"
	"reflect"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"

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
// model paths, with each one this SDK requires that the test leaves out.
func AtPath(opts map[string]any) map[string]any {
	return Filled(cleared(AsGiven(opts)))
}

// AsGiven is AtPath with nothing added: for a test whose subject is an option
// left out.
func AsGiven(opts map[string]any) map[string]any {
	return moved(opts, toPath)
}

// Options less each retired one they only clear, which this SDK refuses in any form.
func cleared(opts map[string]any) map[string]any {
	retired := slices.DeleteFunc(slices.Clone(entries), func(opt option) bool { return nil == opt.entry.Retired })
	if 0 == len(retired) {
		return opts
	}
	return changed(opts, func(out map[string]any) {
		for _, opt := range retired {
			if val := Walk(out, opt.entry.Path); false == val || "" == val {
				take(out, strings.Split(opt.entry.Path, "."))
			}
		}
	})
}

// AtHome gives options this SDK hands back where the generator sets them.
func AtHome(opts map[string]any) map[string]any {
	return moved(opts, toHome)
}

// The option ids the first set binds, a key or user slot before a secret.
var slots = []string{"key", "token", "user", "id", "pass", "secret"}

var bound = firstBound()

func firstBound() []string {
	if sets := Sets(); 0 < len(sets) {
		return SetIds(sets[0])
	}
	return SlotIds(schemeAt(0))
}

// One option of the table, by its id.
type option struct {
	id    string
	entry *core.OptionEntry
}

// Each option in slot order.
var entries = optionEntries()

// Each option by its id, and each active one by each path it was set at. A
// former path several options list names the one the first scheme binds, else
// the first.
var byName = optionNames()

var names = sortedKeys(byName)

// The earlier names a message can quote: camel-cased or dotted, never a word.
var quoted = quotedNames()

// A feature's option by the key its source reads, where no id or former path names it.
var byKey = featureKeys()

func optionEntries() []option {
	out := []option{}
	for id, entry := range core.OPTION {
		out = append(out, option{id, entry})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].entry.Slot < out[j].entry.Slot })
	return out
}

func optionNames() map[string]option {
	out := map[string]option{}
	for _, opt := range entries {
		out[opt.id] = opt
	}
	claims := func(opt option) int {
		for _, id := range bound {
			if id == opt.id {
				return 0
			}
		}
		return 1
	}
	claimed := append([]option{}, entries...)
	sort.SliceStable(claimed, func(i, j int) bool { return claims(claimed[i]) < claims(claimed[j]) })
	for _, opt := range claimed {
		for _, was := range opt.entry.Was {
			if have, has := out[was]; opt.entry.Active && (!has || !have.entry.Active) {
				out[was] = opt
			}
		}
	}
	return out
}

func quotedNames() []string {
	out := []string{}
	for _, name := range names {
		if name != byName[name].id && strings.ContainsAny(name, "ABCDEFGHIJKLMNOPQRSTUVWXYZ.") {
			out = append(out, name)
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return len(out[i]) > len(out[j]) })
	return out
}

func featureKeys() map[string]string {
	out := map[string]string{}
	for _, opt := range entries {
		if opt.entry.Active && "" != opt.entry.Feature {
			key := "feature." + opt.entry.Feature + "." + opt.entry.Key
			if _, has := byName[key]; !has {
				out[key] = opt.id
			}
		}
	}
	return out
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// PathOf gives where this SDK sets an option a test names by its id or by a
// path it was set at. A name no option has, beneath one that has, follows it.
func PathOf(name string) string {
	head := ""
	for _, n := range names {
		if (name == n || strings.HasPrefix(name, n+".")) && len(n) > len(head) {
			head = n
		}
	}
	if "" == head {
		return renamed(name, toPath)
	}
	return byName[head].entry.Path + name[len(head):]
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
// already at its new path.
func moved(opts map[string]any, moves [][2]string) map[string]any {
	if 0 == len(moves) || nil == opts {
		return opts
	}
	return changed(opts, func(out map[string]any) {
		for _, move := range moves {
			if val, ok := take(out, strings.Split(move[0], ".")); ok {
				put(out, strings.Split(move[1], "."), val)
			}
		}
	})
}

// The options the model requires, each with the value a test that leaves it out gives.
var asked = slices.DeleteFunc(slices.Clone(entries), func(opt option) bool { return nil == opt.entry.Example })

// Filled gives options at their paths the example of each required one a live
// client lacks but those at `left`: a feature's only where they, or the model,
// turn the feature on, and for the scheme the set their own credential chooses.
func Filled(opts map[string]any, left ...string) map[string]any {
	if 0 == len(asked) {
		return opts
	}
	return changed(opts, func(out map[string]any) {
		if true == Walk(out, PathOf("test.active")) || true == Walk(out, PathOf("feature.test.active")) {
			return
		}
		for _, opt := range asked {
			entry := opt.entry
			if slices.Contains(left, entry.Path) || !vacant(out, entry.Path) ||
				("" != entry.Feature && !TurnedOn(out, entry.Feature)) {
				continue
			}
			example := entry.Example
			if "auth.scheme" == opt.id {
				if name, _ := SetOf(out)["name"].(string); "" != name {
					example = name
				}
			}
			put(out, strings.Split(entry.Path, "."), copied(example))
		}
	})
}

// Whether a value put at a path would replace none.
func vacant(node any, path string) bool {
	for _, key := range strings.Split(path, ".") {
		held, ok := node.(map[string]any)
		if !ok {
			return false
		}
		if node, ok = held[key]; !ok {
			return true
		}
	}
	return false
}

// The options of a client that sets none, read once.
var started = sync.OnceValue(func() map[string]any { return sdk.TestSDK(nil, nil).Options() })

func TurnedOn(opts map[string]any, name string) bool {
	path := PathOf("feature." + name + ".active")
	given := Walk(opts, path)
	if nil == given {
		given = Walk(started(), path)
	}
	return true == given
}

// A copy of options, changed while a feature list is the map it names.
func changed(opts map[string]any, change func(out map[string]any)) map[string]any {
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
	change(out)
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
		out[k] = copied(v)
	}
	return out
}

func copied(val any) any {
	if vm, ok := val.(map[string]any); ok {
		return copyMap(vm)
	}
	return val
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

// Credential gives the options setting the first scheme's slots, by its
// options in slot order: the credential first. A nil value sets nothing.
func Credential(values ...any) map[string]any {
	return credentialAt(bound, values)
}

// SchemeCredential gives the options setting a scheme's slots, as Credential.
func SchemeCredential(scheme map[string]any, values ...any) map[string]any {
	return credentialAt(SlotIds(scheme), values)
}

func credentialAt(ids []string, values []any) map[string]any {
	opts := map[string]any{}
	for i, id := range ids {
		if i < len(values) && nil != values[i] {
			Place(opts, SettingPath(id), values[i])
		}
	}
	return opts
}

// Where a test sets an option by its id: the generator's path, which AtPath
// moves to this SDK's, else the option's own path.
func SettingPath(id string) string {
	entry := core.OPTION[id]
	if nil == entry {
		return id
	}
	if "" != entry.Home {
		return entry.Home
	}
	return entry.Path
}

// Place sets a value at a dotted path, merged with a map already there unless
// it replaces it.
func Place(node map[string]any, path string, value any, replace ...bool) {
	place(node, path, value, 0 < len(replace) && replace[0])
}

func place(node map[string]any, path string, value any, replace bool) {
	keys := strings.Split(path, ".")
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
	given, givenMap := value.(map[string]any)
	if replace || !isMap || !givenMap {
		node[last] = value
		return
	}
	merged := map[string]any{}
	for k, v := range here {
		merged[k] = v
	}
	for k, v := range given {
		merged[k] = v
	}
	node[last] = merged
}

func beneath(name string) bool {
	for _, n := range names {
		if strings.HasPrefix(n, name+".") {
			return true
		}
	}
	return false
}

// A corpus value in a former form, given to `into` in today's; true where it was one.
// A map holding keys no option has replaced a scalar: a number sets each leaf; a string
// sets a list of its comma-separated parts, or a number; null switches it off.
func former(name string, value any, into func(name string, value any)) bool {
	kind := core.KindOf(value)
	replaced := "map" != kind
	if vm, ok := value.(map[string]any); ok {
		for key := range vm {
			if _, has := byName[name+"."+key]; !has && !beneath(name+"."+key) {
				replaced = true
			}
		}
	}
	var found *option
	for i, opt := range entries {
		earlier := opt.entry.Earlier
		if nil != earlier && (name == earlier.At || PathOf(name) == earlier.At) &&
			kind == earlier.From && replaced {
			found = &entries[i]
			break
		}
	}
	if nil == found {
		return false
	}
	switch {
	case "option_moved" == found.entry.Earlier.Code:
		into(found.id, value)
	case "null" == kind:
		into(name+".active", false)
	case found.id != name:
		for _, opt := range entries {
			if opt.entry.Active && strings.HasPrefix(opt.id, name+".") {
				into(opt.id, value)
			}
		}
	default:
		text := fmt.Sprint(value)
		if _, list := found.entry.Default.([]any); list {
			parts := []any{}
			for _, part := range strings.Split(text, ",") {
				if part = strings.TrimSpace(part); "" != part {
					parts = append(parts, part)
				}
			}
			into(found.id, parts)
		} else if num, err := strconv.ParseFloat(strings.TrimSpace(text), 64); nil == err {
			if num == float64(int64(num)) {
				into(found.id, int64(num))
			} else {
				into(found.id, num)
			}
		} else {
			into(found.id, value)
		}
	}
	return true
}

// Translated gives the options a corpus case writes where this SDK sets them: by
// id or former path, in today's form, less any it does not take, a retired one
// among them. A feature's options in the list form of `feature` stay in its entry.
func Translated(opts map[string]any) map[string]any {
	out := map[string]any{}
	var visit func(node map[string]any, prefix string, into func(string, any))
	visit = func(node map[string]any, prefix string, into func(string, any)) {
		for _, key := range sortedKeys(node) {
			name := key
			if "" != prefix {
				name = prefix + "." + key
			}
			value := node[key]
			if former(name, value, into) {
				continue
			}
			if vm, ok := value.(map[string]any); ok && 0 < len(vm) && beneath(name) {
				visit(vm, name, into)
			} else if opt, has := byName[name]; !has || opt.entry.Active {
				into(name, value)
			}
		}
	}
	at := func(name string) string {
		if id, has := byKey[name]; has {
			return PathOf(id)
		}
		return PathOf(name)
	}
	feature, listed := opts["feature"].([]any)
	rest := map[string]any{}
	for k, v := range opts {
		if !listed || "feature" != k {
			rest[k] = v
		}
	}
	visit(rest, "", func(name string, value any) { Place(out, at(name), value) })
	if listed {
		block := PathOf("feature") + "."
		entries := make([]any, len(feature))
		for i, item := range feature {
			m, name := named(item)
			if "" == name {
				entries[i] = item
				continue
			}
			entry := map[string]any{"name": name}
			own := block + name + "."
			fopts := map[string]any{}
			for k, v := range m {
				if "name" != k {
					fopts[k] = v
				}
			}
			visit(fopts, "feature."+name, func(key string, value any) {
				if path := at(key); strings.HasPrefix(path, own) {
					Place(entry, path[len(own):], value)
				} else {
					Place(out, path, value)
				}
			})
			entries[i] = entry
		}
		place(out, PathOf("feature"), entries, true)
	}
	return out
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

// RenamedText gives a message naming an option by a former name as naming it
// as this SDK sets it.
func RenamedText(text string) string {
	for _, name := range quoted {
		var out strings.Builder
		rest := text
		for {
			at := strings.Index(rest, name)
			if at < 0 {
				out.WriteString(rest)
				break
			}
			end := at + len(name)
			if (0 < at && wordByte(rest[at-1], true)) || (end < len(rest) && wordByte(rest[end], false)) {
				out.WriteString(rest[:end])
			} else {
				out.WriteString(rest[:at] + byName[name].entry.Path)
			}
			rest = rest[end:]
		}
		text = out.String()
	}
	return text
}

// A byte that continues a name: a word byte or `$`, and before it a `.` too.
func wordByte(b byte, before bool) bool {
	return '_' == b || '$' == b || (before && '.' == b) ||
		('a' <= b && b <= 'z') || ('A' <= b && b <= 'Z') || ('0' <= b && b <= '9')
}

// Walk reads the value at a dotted path.
func Walk(node any, path string) any {
	return core.OptionWalk(node, path)
}

func schemes() []map[string]any {
	return configList("schemes")
}

// Sets gives the sets of schemes this SDK's config declares.
func Sets() []map[string]any {
	return configList("sets")
}

func configList(key string) []map[string]any {
	return mapsIn(sdk.MakeConfig()[key])
}

func mapsIn(val any) []map[string]any {
	list, _ := val.([]any)
	out := make([]map[string]any, 0, len(list))
	for _, s := range list {
		if item, ok := s.(map[string]any); ok {
			out = append(out, item)
		}
	}
	return out
}

func schemeAt(i int) map[string]any {
	if all := schemes(); i < len(all) {
		return all[i]
	}
	return nil
}

// SetOf gives the set a client of these options (at their paths) uses. A set
// is chosen by the values its schemes' slots hold too.
func SetOf(opts map[string]any) map[string]any {
	ids := []string{"auth.active", "auth.scheme", "server.name", "base"}
	for _, set := range Sets() {
		for _, scheme := range core.SetSchemes(set) {
			for _, id := range core.ToMapAny(scheme["slot"]) {
				if text, ok := id.(string); ok && !slices.Contains(ids, text) {
					ids = append(ids, text)
				}
			}
		}
	}
	scope := map[string]any{}
	for _, id := range ids {
		if val, has := core.OptionLookup(opts, PathOf(id)); has {
			Place(scope, PathOf(id), val)
		}
	}
	name, named := Walk(sdk.TestSDK(nil, scope).Options(), PathOf("auth.scheme")).(string)
	for _, set := range Sets() {
		if named && name == set["name"] {
			return set
		}
	}
	return nil
}

// SchemeOf gives the scheme a client of these options uses, where its set
// holds one.
func SchemeOf(opts map[string]any) map[string]any {
	if inset := core.SetSchemes(SetOf(opts)); 1 == len(inset) {
		for _, scheme := range schemes() {
			if inset[0]["name"] == scheme["name"] {
				return scheme
			}
		}
	}
	return nil
}

// Signs tells whether a client of these options would sign.
func Signs(opts map[string]any) bool {
	for _, scheme := range core.SetSchemes(SetOf(opts)) {
		if "hmac" == scheme["kind"] {
			return true
		}
	}
	return false
}

// The kinds of scheme that place a credential, and those that send it as given.
var (
	Placing = []string{"apikey", "bearer", "basic"}
	Raw     = []string{"apikey", "bearer"}
)

// SlotIds gives a scheme's options by slot, the credential's slot first.
func SlotIds(scheme map[string]any) []string {
	slot := core.ToMapAny(scheme["slot"])
	order := func(name string) int {
		for i, s := range slots {
			if s == name {
				return i
			}
		}
		return len(slots)
	}
	names := sortedKeys(slot)
	sort.SliceStable(names, func(i, j int) bool { return order(names[i]) < order(names[j]) })
	ids := []string{}
	for _, name := range names {
		if id, ok := slot[name].(string); ok {
			ids = append(ids, id)
		}
	}
	return ids
}

// SetIds gives a set's options, scheme by scheme; of a scheme that refreshes its
// token, the token.
func SetIds(set map[string]any) []string {
	ids := []string{}
	for _, scheme := range core.SetSchemes(set) {
		each := SlotIds(scheme)
		if "client" == scheme["kind"] || "refresh" == scheme["kind"] {
			each = []string{core.SlotId(scheme, "token")}
		}
		for _, id := range each {
			if "" != id && !slices.Contains(ids, id) {
				ids = append(ids, id)
			}
		}
	}
	return ids
}

// Keyed pins options to the first lone scheme of one of `kinds` (by default,
// one that places a credential) placing it where the primary does, moving each
// value slot by slot, unless their client already uses such a scheme and
// holds its values there. Nil where the API declares none.
func Keyed(opts map[string]any, kinds ...string) map[string]any {
	if nil == opts {
		opts = map[string]any{}
	}
	if 0 == len(kinds) {
		kinds = Placing
	}
	set := SetOf(opts)
	if nil == set {
		return opts
	}
	chosen := SchemeOf(opts)
	own := SetIds(set)
	if nil != chosen {
		own = SlotIds(chosen)
	}
	holds := func(ids []string) bool {
		for _, id := range ids {
			if entry := core.OPTION[id]; nil != entry && nil != Walk(opts, entry.Path) {
				return true
			}
		}
		return false
	}
	// Where the client's own scheme holds no value, the values are those of
	// the first scheme of such a kind that holds one.
	var given map[string]any
	if !holds(own) {
		for _, each := range Sets() {
			for _, scheme := range core.SetSchemes(each) {
				if nil == given && kindIn(scheme, kinds) && holds(SlotIds(scheme)) {
					given = scheme
				}
			}
		}
	}
	if nil != chosen && kindIn(chosen, kinds) && nil == given {
		return opts
	}
	alone := []any{}
	for _, each := range Sets() {
		if inset := core.SetSchemes(each); 1 == len(inset) {
			alone = append(alone, inset[0]["name"])
		}
	}
	where := func(scheme map[string]any) any {
		if in, _ := core.ToMapAny(scheme["auth"])["in"].(string); "" != in {
			return in
		}
		return "header"
	}
	primary := schemeAt(0)
	for _, scheme := range schemes() {
		if !slices.Contains(alone, scheme["name"]) || !kindIn(scheme, kinds) ||
			where(scheme) != where(primary) {
			continue
		}
		out := copyMap(opts)
		to := SlotIds(scheme)
		from := own
		if nil != given {
			from = SlotIds(given)
		}
		values := []any{}
		for _, id := range from {
			val, _ := take(out, strings.Split(core.OPTION[id].Path, "."))
			values = append(values, val)
		}
		Place(out, PathOf("auth.scheme"), scheme["name"])
		for i, val := range values {
			if nil != val && i < len(to) {
				Place(out, core.OPTION[to[i]].Path, val)
			}
		}
		return out
	}
	return nil
}

func kindIn(scheme map[string]any, kinds []string) bool {
	for _, kind := range kinds {
		if kind == scheme["kind"] {
			return true
		}
	}
	return false
}

// Why a test of where the credential goes skips: no scheme places one alone where
// the client signs or sends several, or each encodes the key a raw case sends as given.
const (
	Unkeyed = "a client of these options signs or sends several credentials, and this SDK declares no scheme " +
		"placing one alone where its primary does"
	Unraw = "this SDK declares no scheme sending a key as given where its primary " +
		"places one"
)

// Signed switches the signer on in options whose client would sign, where
// this SDK carries it, as a caller would: such a client is refused while the
// signer is off.
func Signed(opts map[string]any) map[string]any {
	carried, _ := sdk.MakeConfig()["feature"].(map[string]any)
	if _, has := carried["hmac"]; !has || !Signs(opts) {
		return opts
	}
	out := copyMap(opts)
	Place(out, "feature.hmac.active", true)
	return out
}

type entityOf = func(map[string]any) sdk.ProjectNameEntityBase

type endpoint struct {
	entity string
	op     string
	point  map[string]any
}

// Every endpoint of these operations, entity by entity.
func endpoints(opnames ...string) []endpoint {
	entities := core.ToMapAny(sdk.MakeConfig()["entity"])
	out := []endpoint{}
	for _, entity := range sortedKeys(entities) {
		ops := core.ToMapAny(core.ToMapAny(entities[entity])["op"])
		for _, op := range opnames {
			for _, point := range mapsIn(core.ToMapAny(ops[op])["points"]) {
				out = append(out, endpoint{entity, op, point})
			}
		}
	}
	return out
}

// NeededArgs is what a call has to give an endpoint: each argument it
// requires, by its type, any other name that chooses the endpoint but one the
// client sends, and its action.
func NeededArgs(point map[string]any) map[string]any {
	declared, chosen := core.ToMapAny(point["args"]), core.ToMapAny(point["select"])
	routed := []map[string]any{}
	for _, kind := range []string{"query", "header", "cookie"} {
		routed = append(routed, mapsIn(declared[kind])...)
	}
	out := map[string]any{}
	exist, _ := chosen["exist"].([]any)
	for _, name := range exist {
		if !slices.ContainsFunc(routed, func(arg map[string]any) bool { return name == arg["name"] }) {
			out[fmt.Sprint(name)] = "x01"
		}
	}
	for _, arg := range append(mapsIn(declared["params"]), routed...) {
		if true == arg["reqd"] {
			out[fmt.Sprint(arg["name"])] = sample(arg["type"])
		}
	}
	if action := chosen["$action"]; nil != action {
		out["$action"] = action
	}
	return out
}

func sample(kind any) any {
	switch strings.Trim(fmt.Sprint(kind), "`$") {
	case "INTEGER", "NUMBER":
		return 1
	case "BOOLEAN":
		return true
	}
	return "x01"
}

// Call is one call of a client that can reach the API.
type Call struct {
	accessor string
	op       string
	point    map[string]any
}

// Calls lists what this SDK can be asked: its lists and loads, or its writes
// where it declares neither. An operation the config declares and no accessor
// of the client answers fails the test, which skips where there is none.
func Calls(t testing.TB, client *sdk.ProjectNameSDK) []Call {
	t.Helper()
	askable := endpoints("list", "load")
	if 0 == len(askable) {
		askable = endpoints("remove", "update", "patch", "create")
	}
	if 0 == len(askable) {
		t.Skip("this SDK declares no operation to call")
	}
	found := map[string]string{}
	methods := reflect.ValueOf(client)
	for i := 0; i < methods.NumMethod(); i++ {
		if open, is := methods.Method(i).Interface().(entityOf); is {
			found[open(nil).GetName()] = methods.Type().Method(i).Name
		}
	}
	calls := []Call{}
	for _, one := range askable {
		if "" == found[one.entity] {
			t.Fatalf("no accessor of this client answers %s.%s", one.entity, one.op)
		}
		calls = append(calls, Call{found[one.entity], one.op, one.point})
	}
	return calls
}

// Run makes the call on a client, with what its endpoint needs, and returns
// the operation's error. It ends no test, so any goroutine of one may use it.
func (c Call) Run(client *sdk.ProjectNameSDK) error {
	ent := reflect.ValueOf(client).MethodByName(c.accessor).Interface().(entityOf)(nil)
	run := map[string]func(map[string]any, map[string]any) (any, error){
		"list": ent.List, "load": ent.Load, "remove": ent.Remove,
		"update": ent.Update, "patch": ent.Patch, "create": ent.Create,
	}[c.op]
	_, err := run(NeededArgs(c.point), nil)
	return err
}
