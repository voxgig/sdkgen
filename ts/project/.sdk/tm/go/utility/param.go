package utility

import (
	"reflect"
	"sort"
	"strings"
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

	return val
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
}

// The arguments a point declares in one location, query or header, each with
// the name it travels under and the value this call passes in its match or
// else its data. Unlike a path parameter, the entity's stored match and data
// never supply one.
func callArgs(ctx *core.Context, kind string) []callArg {
	out := []callArg{}
	if al, ok := vs.GetPath(ctx.Point, []any{"args", kind}).([]any); ok {
		for _, ad := range al {
			name, _ := vs.GetProp(ad, "name").(string)
			if "" == name {
				continue
			}
			wire, _ := vs.GetProp(ad, "orig").(string)
			if "" == wire {
				wire = name
			}
			val := vs.GetProp(ctx.Reqmatch, name)
			if val == nil {
				val = vs.GetProp(ctx.Reqdata, name)
			}
			out = append(out, callArg{name: name, wire: wire, val: val})
		}
	}
	return out
}

// OwnHeader tells whether a call passes a header under one of these
// lower-cased names, as an argument its operation declares or in its own
// headers: the caller's own credential, as prepareAuth finds it.
func OwnHeader(ctx *core.Context, named ...string) bool {
	given := func(key string, val any) bool {
		lower := strings.ToLower(key)
		for _, name := range named {
			if val != nil && lower == name {
				return true
			}
		}
		return false
	}
	for _, arg := range callArgs(ctx, "header") {
		if given(arg.wire, arg.val) {
			return true
		}
	}
	if ctx.Ctrl != nil {
		for key, val := range ctx.Ctrl.Headers {
			if given(key, val) {
				return true
			}
		}
	}
	return false
}
