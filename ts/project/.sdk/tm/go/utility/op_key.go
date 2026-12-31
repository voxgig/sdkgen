package utility

import (
	"GOMODULE/core"
)

// OpAction is the custom action a call names: `$action` in its own request
// argument, never in a response. "" when there is none.
func OpAction(ctx *core.Context) string {
	if ctx == nil {
		return ""
	}
	req := ctx.Reqmatch
	if ctx.Op != nil && "data" == ctx.Op.Input {
		req = ctx.Reqdata
	}
	action, _ := req["$action"].(string)
	return action
}

func OpCalled(ctx *core.Context) core.Filed {
	name := ""
	if ctx != nil && ctx.Op != nil {
		name = ctx.Op.Name
	}
	if "" == name {
		name = "_"
	}
	return core.Filed{Op: name, Action: OpAction(ctx)}
}

// OpFiled is what a call is recorded as: a file that a link moves is filed as
// its slot's own operation.
func OpFiled(ctx *core.Context) core.Filed {
	if transfer := core.CallTransfer(ctx); nil != transfer && nil != transfer.Filed && "" != transfer.Filed.Op {
		return *transfer.Filed
	}
	return OpCalled(ctx)
}

func OpsHeld(ctx *core.Context) []core.Filed {
	return []core.Filed{OpCalled(ctx), OpFiled(ctx)}
}

// OpKeys are the keys an operation is looked up and filed by, most specific
// first: `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
func OpKeys(ctx *core.Context, filed core.Filed) []string {
	entity := ""
	if ctx != nil && ctx.Op != nil {
		entity = ctx.Op.Entity
	}
	if "" == entity && ctx != nil && ctx.Entity != nil {
		entity = ctx.Entity.GetName()
	}
	if "" == entity {
		entity = "_"
	}
	base := entity + "." + filed.Op
	if "" != filed.Action {
		return []string{base + ":" + filed.Action, base, filed.Op, "*"}
	}
	return []string{base, filed.Op, "*"}
}

// OpFileKey is the first key as a consumer may read it, its action cleaned.
func OpFileKey(ctx *core.Context) string {
	filed := OpFiled(ctx)
	keys, action := OpKeys(ctx, filed), filed.Action
	if "" == action {
		return keys[0]
	}
	if ctx.Utility != nil && ctx.Utility.Clean != nil {
		if out, ok := ctx.Utility.Clean(ctx, map[string]any{"action": action}).(map[string]any); ok {
			if cleaned, ok := out["action"].(string); ok {
				action = cleaned
			}
		}
	}
	return keys[1] + ":" + action
}
