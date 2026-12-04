package utility

import (
	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
func binaryNames(point map[string]any) []string {
	body, _ := vs.GetProp(point, "body").(map[string]any)
	kind, _ := body["kind"].(string)
	if "raw" == kind {
		return []string{rawBodyKey}
	}
	names := []string{}
	if "multipart" == kind || "form" == kind {
		fields, _ := body["fields"].([]any)
		for _, f := range fields {
			fm, _ := f.(map[string]any)
			if name, ok := fm["name"].(string); ok && true == fm["binary"] {
				names = append(names, name)
			}
		}
	}
	return names
}

// Moves the values of binary fields out of the request data, before a hook,
// a transform, validation or clean reads it. A source anywhere else is refused.
func liftSources(ctx *core.Context) error {
	if nil != ctx.Sources {
		return nil
	}

	lifted := map[string]any{}
	reqdata := ctx.Reqdata
	names := binaryNames(ctx.Point)

	present := false
	for _, name := range names {
		if _, ok := reqdata[name]; ok {
			present = true
		}
	}
	if present {
		copied := make(map[string]any, len(reqdata))
		for k, v := range reqdata {
			copied[k] = v
		}
		for _, name := range names {
			if val, ok := copied[name]; ok {
				lifted[name] = val
				delete(copied, name)
			}
		}
		reqdata = copied
	}

	stray, found := core.SourceAt(reqdata)
	if !found {
		stray, found = core.SourceAt(ctx.Reqmatch)
	}
	if found {
		return ctx.MakeError("binary_source_refused", "A binary source was passed in \""+stray+
			"\", which is not a field the operation declares binary.")
	}

	ctx.Reqdata = reqdata
	ctx.Sources = lifted
	return nil
}

// A response the model declares to be bytes is read only through the entity's
// binary handle, never into its data.
func bytesRefused(ctx *core.Context) error {
	response := vs.GetProp(ctx.Point, "response")
	if "raw" != vs.GetProp(response, "kind") || true != vs.GetProp(response, "binary") ||
		(nil != ctx.Ctrl && nil != ctx.Ctrl.Transfer) {
		return nil
	}
	call := "Binary()"
	if action, ok := vs.GetPath(ctx.Point, []any{"select", "$action"}).(string); ok {
		call = "Binary(\"" + action + "\")"
	}
	opname, entname := "", ""
	if nil != ctx.Op {
		opname, entname = ctx.Op.Name, ctx.Op.Entity
	}
	return ctx.MakeError("binary_sink_required", "Operation \""+opname+"\" on entity \""+
		entname+"\" answers bytes, which never enter the entity's data: read them with "+
		"entity."+call+".Bytes(ctx, nil, nil).")
}
