package feature

import (
	"sync"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type RbacFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	granted map[string]bool

	// Activity tracking (mirrors the ts client._rbac record).
	mu      sync.Mutex
	Allowed int
	Denied  int
	Last    map[string]any
}

func NewRbacFeature() *RbacFeature {
	return &RbacFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "rbac",
			Active:  true,
		},
	}
}

func (f *RbacFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	f.granted = map[string]bool{}
	for _, p := range foptStrList(f.options, "permissions") {
		f.granted[p] = true
	}
}

func (f *RbacFeature) PrePoint(ctx *core.Context) {
	if !f.Active {
		return
	}

	required, ruled := f.required(ctx)
	if !ruled && foptBool(f.options, "deny", false) {
		f.reject(ctx, "<default-deny>")
		return
	}
	if 0 == len(required) {
		return
	}

	for _, permission := range required {
		if !f.granted["*"] && !f.granted[permission] {
			f.reject(ctx, permission)
			return
		}
	}
	f.track(ctx, required[0], true)
}

// required is what the rules ask of the operations a call is held by, and
// whether each of them has a rule.
func (f *RbacFeature) required(ctx *core.Context) ([]string, bool) {
	rules := foptMap(f.options, "rules")
	required, ruled := []string{}, true

	for _, held := range utility.OpsHeld(ctx) {
		found := false
		for _, key := range utility.OpKeys(ctx, held) {
			if rule, ok := rules[key].(string); ok {
				required, found = append(required, rule), true
				break
			}
		}
		ruled = ruled && found
	}
	return required, ruled
}

func (f *RbacFeature) reject(ctx *core.Context, required string) {
	f.track(ctx, required, false)

	err := ctx.MakeError("rbac_denied",
		"Permission \""+required+"\" required for operation \""+f.opname(ctx)+"\"")

	// Short-circuit endpoint resolution; MakePoint surfaces this error
	// before any network activity.
	ctx.Out["point"] = err
}

func (f *RbacFeature) track(ctx *core.Context, required string, allowed bool) {
	opname := ""
	if ctx.Op != nil {
		opname = ctx.Op.Name
	}
	last := map[string]any{
		"required": required,
		"allowed":  allowed,
		"op":       opname,
	}
	if action := utility.OpAction(ctx); "" != action {
		last["action"] = action
	}
	last = fclean(ctx, last)

	f.mu.Lock()
	if allowed {
		f.Allowed++
	} else {
		f.Denied++
	}
	f.Last = last
	f.mu.Unlock()
}

func (f *RbacFeature) opname(ctx *core.Context) string {
	name := "?"
	if ctx.Op != nil {
		name = ctx.Op.Name
	}
	if action := utility.OpAction(ctx); "" != action {
		return name + ":" + action
	}
	return name
}
