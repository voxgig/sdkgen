package core

import (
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
	Scheme       any
	AllowMethod  map[string]bool
	AllowOp      map[string]bool
}

var DERIVED = struct {
	FeatureOrder *OptionEntry
	TestMode     *OptionEntry
	Scheme       *OptionEntry
	AllowMethod  *OptionEntry
	AllowOp      *OptionEntry
}{
	FeatureOrder: &OptionEntry{Slot: optionSize},
	TestMode:     &OptionEntry{Slot: optionSize + 1},
	Scheme:       &OptionEntry{Slot: optionSize + 2},
	AllowMethod: &OptionEntry{Slot: optionSize + 3, derive: func(options map[string]any) any {
		return AllowSet(OptionWalk(options, OptionPath("allow.method")))
	}},
	AllowOp: &OptionEntry{Slot: optionSize + 4, derive: func(options map[string]any) any {
		return AllowSet(OptionWalk(options, OptionPath("allow.op")))
	}},
}

// Each feature's options by the key its source reads.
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
	return OptionWalk(options, entry.Path)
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
	if entry := optionFeature[name][key]; nil != entry {
		return Option(ctx, entry)
	}
	return ToMapAny(ToMapAny(Option(ctx, OPTION["feature"]))[name])[key]
}

func FeaturePath(name string, key string) string {
	if entry := optionFeature[name][key]; nil != entry {
		return entry.Path
	}
	return OptionPath("feature") + "." + name + "." + key
}

// SecretsActive is one predicate for the constructor's credential check and
// the mark a call carries.
func SecretsActive(ctx *Context) bool {
	return true == FeatureOption(ctx, "secrets", "active")
}

// FeatureOptions gives a feature's options in the shape its own model
// declares, wherever a project sets them.
func FeatureOptions(ctx *Context, name string) map[string]any {
	out := map[string]any{}
	for key, val := range ToMapAny(ToMapAny(Option(ctx, OPTION["feature"]))[name]) {
		out[key] = val
	}
	own := optionFeature[name]
	prefix := OptionPath("feature") + "." + name + "."
	// Every moved key goes before any is restored, since options may swap paths.
	for key, entry := range own {
		if strings.HasPrefix(entry.Path, prefix) && entry.Path != prefix+key {
			delete(out, strings.Split(entry.Path[len(prefix):], ".")[0])
		}
	}
	for key, entry := range own {
		if val := Option(ctx, entry); nil != val {
			out[key] = val
		}
	}
	return out
}

// MakeOptionTable reads each option once at its path, or takes its default
// where it is off, then the derived values.
func MakeOptionTable(opts map[string]any, derived OptionDerived) []any {
	table := make([]any, 0, optionSize+5)
	for _, entry := range optionEntries {
		if entry.Active {
			table = append(table, OptionWalk(opts, entry.Path))
		} else {
			table = append(table, vs.Clone(entry.Default))
		}
	}
	return append(table, derived.FeatureOrder, derived.TestMode, derived.Scheme,
		derived.AllowMethod, derived.AllowOp)
}

type OptionRefusal struct {
	Entry *OptionEntry
	At    string
	Moved bool
}

// RefusedOption finds where a caller set a moved or retired option: the first, by id.
func RefusedOption(opts map[string]any) *OptionRefusal {
	for _, entry := range optionEntries {
		for _, at := range entry.Was {
			if _, set := OptionLookup(opts, at); set {
				return &OptionRefusal{Entry: entry, At: at, Moved: true}
			}
		}
		if nil != entry.Retired {
			if _, set := OptionLookup(opts, entry.Path); set {
				return &OptionRefusal{Entry: entry, At: entry.Path, Moved: false}
			}
		}
	}
	return nil
}

// AllowSet gives the names a comma-separated allow option lists, upper-cased.
func AllowSet(list any) map[string]bool {
	set := map[string]bool{}
	if names, ok := list.(string); ok {
		for _, name := range strings.Split(names, ",") {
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

func featureEntries(entries []*OptionEntry) map[string]map[string]*OptionEntry {
	out := map[string]map[string]*OptionEntry{}
	for _, entry := range entries {
		if "" != entry.Feature && "" != entry.Key {
			if nil == out[entry.Feature] {
				out[entry.Feature] = map[string]*OptionEntry{}
			}
			out[entry.Feature][entry.Key] = entry
		}
	}
	return out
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
