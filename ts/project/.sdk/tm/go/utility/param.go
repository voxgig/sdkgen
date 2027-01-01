package utility

import (
	"reflect"
	"sort"
	"sync/atomic"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func paramUtil(ctx *core.Context, paramdef *core.ParamDef) any {
	key := paramdef.Name

	akey := paramAlias(ctx.Point, key)
	if ctx.Spec != nil && akey != "" &&
		nil == vs.GetProp(ctx.Reqmatch, key) && nil == vs.GetProp(ctx.Match, key) {
		ctx.Spec.Alias[akey] = key
	}

	return ParamValue(ctx, ctx.Point, key)
}

// The name a point gives a parameter in the call, if it renames it.
func paramAlias(point map[string]any, key string) string {
	if point != nil {
		alias := core.ToMapAny(vs.GetProp(point, "alias"))
		if alias != nil {
			if ak, ok := vs.GetProp(alias, key).(string); ok {
				return ak
			}
		}
	}
	return ""
}

// ParamValue is the value the call or its entity gives a point's parameter,
// under its name or alias, else the client's default for a declared one.
func ParamValue(ctx *core.Context, point map[string]any, key string) any {
	akey := paramAlias(point, key)

	val := vs.GetProp(ctx.Reqmatch, key)

	if val == nil {
		val = vs.GetProp(ctx.Match, key)
	}

	if val == nil && akey != "" {
		val = vs.GetProp(ctx.Reqmatch, akey)
	}

	if val == nil {
		val = vs.GetProp(ctx.Reqdata, key)
	}

	if val == nil {
		val = vs.GetProp(ctx.Data, key)
	}

	if val == nil && akey != "" {
		val = vs.GetProp(ctx.Reqdata, akey)
		if val == nil {
			val = vs.GetProp(ctx.Data, akey)
		}
	}

	if val == nil {
		for _, pd := range core.ParamDefs(point) {
			if pd.Name == key {
				val = paramDefault(ctx, key, pd.Orig)
				break
			}
		}
	}

	return core.Plain(val)
}

// The name a call gives an argument: the model's, unless only the other is given.
func givenName(ctx *core.Context, name string, other string) string {
	gives := func(key string) bool {
		for _, held := range []map[string]any{ctx.Reqmatch, ctx.Reqdata, ctx.Match, ctx.Data} {
			if nil != held[key] {
				return true
			}
		}
		return false
	}
	if "" != other && !gives(name) && gives(other) {
		return other
	}
	return name
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
func paramDefault(ctx *core.Context, name string, orig string) any {
	params := core.Option(ctx, core.OPTION["params"])

	val := vs.GetProp(params, name)

	if val == nil && orig != "" {
		val = vs.GetProp(params, orig)
	}

	return val
}

// A model-names table beside the config it came from.
type modelNamesMemo struct {
	config map[string]any
	names  map[string][]string
}

var modelNamesLast atomic.Pointer[modelNamesMemo]

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
func modelNames(config map[string]any) map[string][]string {
	if last := modelNamesLast.Load(); last != nil &&
		reflect.ValueOf(last.config).UnsafePointer() == reflect.ValueOf(config).UnsafePointer() {
		return last.names
	}

	found := map[string]map[string]bool{}
	for _, entity := range core.ToMapAny(config["entity"]) {
		for _, op := range core.ToMapAny(vs.GetProp(entity, "op")) {
			points, _ := vs.GetProp(op, "points").([]any)
			for _, point := range points {
				for _, pd := range core.ParamDefs(core.ToMapAny(point)) {
					if pd.Name != "" && pd.Orig != "" {
						if found[pd.Orig] == nil {
							found[pd.Orig] = map[string]bool{}
						}
						found[pd.Orig][pd.Name] = true
					}
				}
			}
		}
	}

	names := map[string][]string{}
	for orig, named := range found {
		for name := range named {
			names[orig] = append(names[orig], name)
		}
		sort.Strings(names[orig])
	}
	modelNamesLast.Store(&modelNamesMemo{config: config, names: names})
	return names
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
func directDefault(ctx *core.Context, name string) any {
	for _, model := range modelNames(ctx.Config)[name] {
		if val := paramDefault(ctx, model, ""); val != nil {
			return val
		}
	}
	return paramDefault(ctx, name, "")
}

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
func directParamsUtil(ctx *core.Context, path string, params map[string]any) map[string]any {
	out := map[string]any{}
	for key, val := range params {
		out[key] = val
	}

	for _, placeholder := range placeholderRe.FindAllString(path, -1) {
		name := placeholder[1 : len(placeholder)-1]
		if out[name] == nil {
			if val := directDefault(ctx, name); val != nil {
				out[name] = val
			}
		}
	}

	return out
}

// One declared argument: its name, the name it travels under, and its value.
type callArg struct {
	name string
	wire string
	val  any
	held bool
}

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. The entity's stored match gives one only to a call through a
// binary handle, which takes none of its own; no stored data gives one.
func callArgs(ctx *core.Context, kind string) []callArg {
	out := []callArg{}
	for _, ad := range DeclaredArgs(ctx.Point, kind) {
		name, _ := vs.GetProp(ad, "name").(string)
		if "" == name {
			continue
		}
		wire, _ := vs.GetProp(ad, "orig").(string)
		if "" == wire {
			wire = name
		}
		val := vs.GetProp(ctx.Reqmatch, name)
		if nil == val {
			val = vs.GetProp(ctx.Reqdata, name)
		}
		own := nil != val
		if !own {
			val = heldArg(ctx, ctx.Point, ad)
		}
		out = append(out, callArg{name: name, wire: wire, val: core.Plain(val), held: !own && nil != val})
	}
	return out
}

// CallArg is what one declared argument travels under, and its value in a call.
type CallArg struct {
	Name string
	Wire string
	Val  any
}

func CallArgs(ctx *core.Context, kind string) []CallArg {
	out := []CallArg{}
	for _, arg := range callArgs(ctx, kind) {
		out = append(out, CallArg{Name: arg.name, Wire: arg.wire, Val: arg.val})
	}
	return out
}

func DeclaredArgs(point map[string]any, kind string) []any {
	declared, _ := vs.GetPath(point, []any{"args", kind}).([]any)
	return declared
}

// ThroughHandle says whether a binary handle, or an upload session, makes the call.
func ThroughHandle(ctx *core.Context) bool {
	return nil != ctx.Ctrl && nil != ctx.Ctrl.Transfer
}

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
func heldArg(ctx *core.Context, point map[string]any, arg any) any {
	if !ThroughHandle(ctx) {
		return nil
	}
	orig, _ := vs.GetProp(arg, "orig").(string)
	if val := core.Plain(vs.GetProp(ctx.Match, vs.GetProp(arg, "name"))); nil != val || "" == orig {
		return val
	}
	for _, kind := range []string{"params", "query", "header", "cookie"} {
		for _, one := range DeclaredArgs(point, kind) {
			if orig == vs.GetProp(one, "name") {
				return nil
			}
		}
	}
	return core.Plain(vs.GetProp(ctx.Match, orig))
}

// HandleArg is that or, for a query argument, what the client's params option gives.
func HandleArg(ctx *core.Context, point map[string]any, kind string, arg any) any {
	held := heldArg(ctx, point, arg)
	if nil == held && "query" == kind && ThroughHandle(ctx) {
		name, _ := vs.GetProp(arg, "name").(string)
		orig, _ := vs.GetProp(arg, "orig").(string)
		return paramDefault(ctx, name, orig)
	}
	return held
}
