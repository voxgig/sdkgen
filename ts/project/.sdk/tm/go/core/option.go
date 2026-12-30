package core

import (
	"encoding/json"
	"fmt"
	"reflect"
	"sort"
	"strings"

	vs "github.com/voxgig/struct"
)

// Each option in slot order, then what make-options derives, in the slots after.
var optionEntries = slotOrder(OPTION)

var optionSize = len(optionEntries)

// OptionDerived is what make-options derives; the table carries it after the options.
type OptionDerived struct {
	FeatureOrder []string
	TestMode     bool
	Set          any
	AllowMethod  map[string]bool
	AllowOp      map[string]bool
	Server       map[string]any
}

var DERIVED = struct {
	FeatureOrder *OptionEntry
	TestMode     *OptionEntry
	Set          *OptionEntry
	AllowMethod  *OptionEntry
	AllowOp      *OptionEntry
	Server       *OptionEntry
}{
	FeatureOrder: &OptionEntry{Slot: optionSize},
	TestMode:     &OptionEntry{Slot: optionSize + 1},
	Set:          &OptionEntry{Slot: optionSize + 2},
	AllowMethod: &OptionEntry{Slot: optionSize + 3, derive: func(options map[string]any) any {
		return AllowSet(given(options, OPTION["allow.method"]))
	}},
	AllowOp: &OptionEntry{Slot: optionSize + 4, derive: func(options map[string]any) any {
		return AllowSet(given(options, OPTION["allow.op"]))
	}},
	// A base the caller gave wins over a point's servers; its variables fill theirs.
	Server: &OptionEntry{Slot: optionSize + 5, derive: func(options map[string]any) any {
		return map[string]any{"base": true, "variable": given(options, OPTION["server.variable"])}
	}},
}

// The slot carrying a kind's credential: Basic's `user`, a signing key's `id`,
// the token of a kind that refreshes its token.
var credentialSlot = map[string]string{
	"apikey": "key", "bearer": "token", "basic": "user", "hmac": "id",
	"client": "token", "refresh": "token",
}

// Each feature's options by the key its source reads, in slot order.
var optionFeature = featureEntries(optionEntries)

// The active options by the path a caller sets them at.
var optionByPath = pathEntries(optionEntries)

// Option reads an option's value from the table the client's context carries.
func Option(ctx *Context, entry *OptionEntry) any {
	if nil == entry {
		return nil
	}
	if nil != ctx && nil != ctx.Optable {
		return slotValue(ctx.Optable, entry.Slot)
	}
	return untabled(ctx, entry)
}

// A context built by hand has no table: its options map is read as
// make-options would read it, else its client's table, else its client's options.
func untabled(ctx *Context, entry *OptionEntry) any {
	var options map[string]any
	if nil != ctx {
		client := ctx.Client
		if nil == ctx.Options && nil != client && nil != client.rootctx &&
			nil != client.rootctx.Optable {
			return slotValue(client.rootctx.Optable, entry.Slot)
		}
		options = ctx.Options
		if nil == options && nil != client {
			options = client.options
		}
	}
	if nil != entry.derive {
		return entry.derive(options)
	}
	if !entry.Active {
		return entry.Default
	}
	return given(options, entry)
}

// The value at an option's path, else the default make-options fills there.
func given(options map[string]any, entry *OptionEntry) any {
	if nil == entry || "" == entry.Path {
		return nil
	}
	val, set := OptionLookup(options, entry.Path)
	if !set && entry.Active {
		return vs.Clone(entry.Default)
	}
	return val
}

func ConfigOption(ctx *Context, entry *OptionEntry) any {
	if nil == ctx || nil == entry {
		return nil
	}
	return OptionWalk(ctx.Config["options"], entry.Path)
}

// OptionAt reads the option a caller sets at a path, as the config's `needs` names it.
func OptionAt(ctx *Context, path string) any {
	return Option(ctx, optionByPath[path])
}

// FeatureOption reads a feature's option by the key its source reads. A feature
// supplied by `extend` has only its place in the feature map.
func FeatureOption(ctx *Context, name string, key string) any {
	if entry := featureEntry(name, key); nil != entry {
		return Option(ctx, entry)
	}
	return ToMapAny(ToMapAny(Option(ctx, OPTION["feature"]))[name])[key]
}

func FeaturePath(name string, key string) string {
	if entry := featureEntry(name, key); nil != entry {
		return entry.Path
	}
	return OptionPath("feature") + "." + name + "." + key
}

// SecretsActive is one predicate for the constructor's credential check and
// the mark a call carries.
func SecretsActive(ctx *Context) bool {
	return true == FeatureOption(ctx, "secrets", "active") ||
		true == FeatureOption(ctx, "station", "active")
}

// FeatureOptions gives a feature's options by the keys its source reads, a
// dotted key as a member.
func FeatureOptions(ctx *Context, name string) map[string]any {
	out := map[string]any{}
	for key, val := range ToMapAny(ToMapAny(Option(ctx, OPTION["feature"]))[name]) {
		out[key] = val
	}
	own := optionFeature[name]
	prefix := OptionPath("feature") + "." + name + "."
	// Every path a key replaces goes before any key is placed: a key may be another's path.
	for _, entry := range own {
		if strings.HasPrefix(entry.Path, prefix) && entry.Path != prefix+entry.Key {
			out = optionWithout(out, strings.Split(entry.Path[len(prefix):], "."))
		}
	}
	for _, entry := range own {
		if val := Option(ctx, entry); nil != val {
			out = optionWithin(out, strings.Split(entry.Key, "."), val)
		}
	}
	return out
}

// A copy of a map without the value at a path, and without a map that held only it.
func optionWithout(m map[string]any, keys []string) map[string]any {
	inner, has := m[keys[0]]
	if !has {
		return m
	}
	out := make(map[string]any, len(m))
	for k, v := range m {
		out[k] = v
	}
	if 1 == len(keys) {
		delete(out, keys[0])
		return out
	}
	sub, ok := inner.(map[string]any)
	if !ok {
		return m
	}
	if rest := optionWithout(sub, keys[1:]); 0 == len(rest) {
		delete(out, keys[0])
	} else {
		out[keys[0]] = rest
	}
	return out
}

// A copy of a map with a value at a path, making the maps on the way.
func optionWithin(m map[string]any, keys []string, val any) map[string]any {
	out := make(map[string]any, len(m)+1)
	for k, v := range m {
		out[k] = v
	}
	if 1 == len(keys) {
		out[keys[0]] = val
	} else {
		sub, _ := out[keys[0]].(map[string]any)
		out[keys[0]] = optionWithin(sub, keys[1:], val)
	}
	return out
}

// MakeOptionTable reads each option once at its path, or takes its default
// where it is off, then the derived values.
func MakeOptionTable(opts map[string]any, derived OptionDerived) []any {
	table := make([]any, 0, optionSize+6)
	for _, entry := range optionEntries {
		if entry.Active {
			table = append(table, OptionWalk(opts, entry.Path))
		} else {
			table = append(table, vs.Clone(entry.Default))
		}
	}
	return append(table, derived.FeatureOrder, derived.TestMode, derived.Set,
		derived.AllowMethod, derived.AllowOp, derived.Server)
}

// OptionRefusal is the refusal's code, the path, and the words that follow it.
type OptionRefusal struct {
	Code string
	At   string
	Text string
}

// RefusedOption finds the deepest path a caller set in a former form or path,
// or at all where retired or unused, the first in slot order of paths as deep.
// A former path an active option lists has moved, whoever else lists it.
func RefusedOption(opts map[string]any) *OptionRefusal {
	var refused *OptionRefusal
	deeper := func(at string) bool {
		return nil == refused || strings.Count(refused.At, ".") < strings.Count(at, ".")
	}
	for _, entry := range optionEntries {
		if earlier := entry.Earlier; nil != earlier && deeper(earlier.At) {
			if val, set := OptionLookup(opts, earlier.At); set &&
				optionFormer(val, earlier.At, earlier.From) {
				refused = &OptionRefusal{Code: earlier.Code, At: earlier.At, Text: earlier.Text}
			}
		}
		for _, at := range entry.Was {
			if _, set := OptionLookup(opts, at); set && entry.Active && deeper(at) {
				refused = &OptionRefusal{Code: "option_moved", At: at,
					Text: "has moved: set " + movedTo(at) + " instead"}
			}
		}
		if nil != entry.Retired && deeper(entry.Path) {
			if _, set := OptionLookup(opts, entry.Path); set {
				refused = &OptionRefusal{Code: "option_retired", At: entry.Path,
					Text: "is retired: " + *entry.Retired}
			}
		}
		if nil != entry.Unused {
			for _, at := range append([]string{entry.Path}, entry.Was...) {
				if _, set := OptionLookup(opts, at); set && deeper(at) && "" == movedTo(at) {
					refused = &OptionRefusal{Code: "option_unused", At: at,
						Text: "is not used: " + *entry.Unused}
				}
			}
		}
	}
	return refused
}

// A value of the kind an option's former form took. A map where the options
// now sit beneath the same path is the former form only with a key of its own.
func optionFormer(val any, at string, from string) bool {
	if KindOf(val) != from {
		return false
	}
	if "map" != from {
		return true
	}
	keys := map[string]bool{}
	for _, entry := range optionEntries {
		if entry.Active && strings.HasPrefix(entry.Path, at+".") {
			keys[strings.Split(entry.Path[len(at)+1:], ".")[0]] = true
		}
	}
	if 0 == len(keys) {
		return true
	}
	for key := range val.(map[string]any) {
		if !keys[key] {
			return true
		}
	}
	return false
}

// Where an option set at a former path is set now: each option that names it.
func movedTo(at string) string {
	paths := []string{}
	for _, entry := range optionEntries {
		if entry.Active {
			for _, was := range entry.Was {
				if was == at {
					paths = append(paths, entry.Path)
					break
				}
			}
		}
	}
	sort.Strings(paths)
	return strings.Join(paths, " or ")
}

// KindOf gives a value's kind as the table's former forms name it.
func KindOf(val any) string {
	if nil == val {
		return "null"
	}
	if _, ok := val.(json.Number); ok {
		return "number"
	}
	if _, ok := val.(map[string]any); ok {
		return "map"
	}
	if vs.IsList(val) {
		return "list"
	}
	switch reflect.ValueOf(val).Kind() {
	case reflect.String:
		return "string"
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64,
		reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64,
		reflect.Float32, reflect.Float64:
		return "number"
	case reflect.Bool:
		return "boolean"
	}
	return "other"
}

// AuthSet is the client's set of schemes, none where auth is off; DeclaredSet
// is the same either way, the first set for a context built by hand.
func AuthSet(ctx *Context) map[string]any {
	if false == Option(ctx, OPTION["auth.active"]) {
		return nil
	}
	return DeclaredSet(ctx)
}

func DeclaredSet(ctx *Context) map[string]any {
	if set := ToMapAny(Option(ctx, DERIVED.Set)); nil != set {
		return set
	}
	if nil == ctx {
		return nil
	}
	if sets, _ := ctx.Config["sets"].([]any); 0 < len(sets) {
		return ToMapAny(sets[0])
	}
	return nil
}

// SetSchemes gives a set's schemes, in order.
func SetSchemes(set map[string]any) []map[string]any {
	list, _ := set["scheme"].([]any)
	out := make([]map[string]any, 0, len(list))
	for _, s := range list {
		if scheme := ToMapAny(s); nil != scheme {
			out = append(out, scheme)
		}
	}
	return out
}

// HeldOption is a credential's value: what the secrets feature resolved, else the option's.
func HeldOption(ctx *Context, id string) any {
	if "" == id {
		return nil
	}
	if nil != ctx && nil != ctx.Client {
		for _, f := range ctx.Client.Features {
			holder, ok := f.(interface{ Credential(...string) string })
			if ok && "secrets" == f.GetName() {
				if held := holder.Credential(id); "" != held {
					return held
				}
			}
		}
	}
	return Option(ctx, OPTION[id])
}

// Unused here, kept for a project's own code: the set's first scheme, a slot's option.
func AuthScheme(ctx *Context) map[string]any {
	if false == Option(ctx, OPTION["auth.active"]) {
		return nil
	}
	return DeclaredScheme(ctx)
}

func DeclaredScheme(ctx *Context) map[string]any {
	schemes := SetSchemes(DeclaredSet(ctx))
	if 0 == len(schemes) {
		return nil
	}
	if nil != ctx {
		list, _ := ctx.Config["schemes"].([]any)
		for _, s := range list {
			if scheme := ToMapAny(s); nil != scheme && schemes[0]["name"] == scheme["name"] {
				return scheme
			}
		}
	}
	return schemes[0]
}

// SlotId gives the id of the option a slot of a scheme reads; the credential's
// slot where the slot is "".
func SlotId(scheme map[string]any, slot string) string {
	if "" == slot {
		kind, _ := scheme["kind"].(string)
		slot = credentialSlot[kind]
	}
	id, _ := ToMapAny(scheme["slot"])[slot].(string)
	return id
}

func SlotOption(ctx *Context, scheme map[string]any, slot string) any {
	id := SlotId(scheme, slot)
	if "" == id {
		return nil
	}
	return Option(ctx, OPTION[id])
}

// AllowSet gives the names an allow option lists, upper-cased.
func AllowSet(list any) map[string]bool {
	set := map[string]bool{}
	for _, item := range optionList(list) {
		if name, ok := item.(string); ok {
			if name = strings.ToUpper(strings.TrimSpace(name)); "" != name {
				set[name] = true
			}
		}
	}
	return set
}

func Allows(set any, item any) bool {
	names, _ := set.(map[string]bool)
	name, ok := item.(string)
	return ok && names[strings.ToUpper(name)]
}

// AllowText gives an allow option as a message quotes it: the names, comma-joined.
func AllowText(list any) string {
	if !vs.IsList(list) {
		return fmt.Sprint(list)
	}
	names := []string{}
	for _, item := range optionList(list) {
		names = append(names, fmt.Sprint(item))
	}
	return strings.Join(names, ",")
}

// The items of a list option, whatever slice type the caller passed it as.
func optionList(list any) []any {
	if items, ok := list.([]any); ok {
		return items
	}
	if nil == list || !vs.IsList(list) {
		return nil
	}
	rv := reflect.ValueOf(list)
	if rv.Kind() != reflect.Slice && rv.Kind() != reflect.Array {
		return nil
	}
	items := make([]any, rv.Len())
	for i := range items {
		items[i] = rv.Index(i).Interface()
	}
	return items
}

// OptionPath gives the path a caller sets an option at, by its id.
func OptionPath(id string) string {
	if entry := OPTION[id]; nil != entry {
		return entry.Path
	}
	return id
}

// OptionWalk reads the value at a dotted path through nested maps.
func OptionWalk(node any, path string) any {
	val, _ := OptionLookup(node, path)
	return val
}

// OptionLookup gives the value at a dotted path, and whether it is set, to nil included.
func OptionLookup(node any, path string) (any, bool) {
	for _, key := range strings.Split(path, ".") {
		m, ok := node.(map[string]any)
		if !ok {
			return nil, false
		}
		if node, ok = m[key]; !ok {
			return nil, false
		}
	}
	return node, true
}

// Go panics on an index past the end, where the table may be one a test set.
func slotValue(table []any, slot int) any {
	if slot < len(table) {
		return table[slot]
	}
	return nil
}

func slotOrder(option map[string]*OptionEntry) []*OptionEntry {
	entries := make([]*OptionEntry, 0, len(option))
	for _, entry := range option {
		entries = append(entries, entry)
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Slot < entries[j].Slot })
	return entries
}

func featureEntries(entries []*OptionEntry) map[string][]*OptionEntry {
	out := map[string][]*OptionEntry{}
	for _, entry := range entries {
		if "" != entry.Feature && "" != entry.Key {
			out[entry.Feature] = append(out[entry.Feature], entry)
		}
	}
	return out
}

func featureEntry(name string, key string) *OptionEntry {
	for _, entry := range optionFeature[name] {
		if key == entry.Key {
			return entry
		}
	}
	return nil
}

func pathEntries(entries []*OptionEntry) map[string]*OptionEntry {
	out := map[string]*OptionEntry{}
	for _, entry := range entries {
		if entry.Active {
			out[entry.Path] = entry
		}
	}
	return out
}
