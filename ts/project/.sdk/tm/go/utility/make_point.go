package utility

import (
	"regexp"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// How many path segments a point has.
func partsLen(point map[string]any) int {
	if parts, ok := vs.GetProp(point, "parts").([]any); ok {
		return len(parts)
	}
	return 0
}

// Does this point's path end in a parameter? A record route ends in the
// record's identifier (`/boards/{id}`); a cross-reference that also returns
// the entity ends in the relationship's name (`/posts/{id}/author`).
func terminalParam(point map[string]any) bool {
	parts, ok := vs.GetProp(point, "parts").([]any)
	if !ok || 0 == len(parts) {
		return false
	}
	last, _ := parts[len(parts)-1].(string)
	return strings.HasPrefix(last, "{")
}

func ownPoint(points []map[string]any) map[string]any {
	best := points[0]
	for _, cand := range points {
		candTerm := terminalParam(cand)
		bestTerm := terminalParam(best)
		if candTerm != bestTerm {
			if candTerm {
				best = cand
			}
		} else if partsLen(cand) < partsLen(best) {
			best = cand
		}
	}
	return best
}

var pathParamRe = regexp.MustCompile(`^\{([^{}/]+)\}$`)

// The path parameters of a point that neither the call nor the entity gives
// a value for, looked up as prepareParamsUtil looks them up.
func unfilledParams(ctx *core.Context, point map[string]any) []string {
	missing := []string{}
	parts, _ := vs.GetProp(point, "parts").([]any)
	for _, part := range parts {
		text, _ := part.(string)
		found := pathParamRe.FindStringSubmatch(text)
		if nil == found {
			continue
		}
		if nil == ParamValue(ctx, point, found[1]) {
			missing = append(missing, found[1])
		}
	}
	return missing
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever ParamValue would find it, any other key
// in the call's argument, the entity's selector or what a handle's call takes.
func present(ctx *core.Context, reqselector, selector map[string]any, point map[string]any, key string) bool {
	for _, pd := range core.ParamDefs(point) {
		if pd.Name == key {
			return nil != ParamValue(ctx, point, key)
		}
	}
	if nil != vs.GetProp(reqselector, key) || nil != vs.GetProp(selector, key) {
		return true
	}
	for _, kind := range []string{"query", "header", "cookie"} {
		for _, arg := range DeclaredArgs(point, kind) {
			if key == vs.GetProp(arg, "name") && nil != HandleArg(ctx, point, kind, arg) {
				return true
			}
		}
	}
	return false
}

// Whether the call gives what another point asks for beyond all this one does.
func outdone(ctx *core.Context, reqselector, point map[string]any) bool {
	others, _ := vs.GetProp(vs.GetProp(point, "select"), "unless").([]any)
	for _, other := range others {
		names, _ := other.([]any)
		given := 0 < len(names)
		for _, name := range names {
			key, _ := name.(string)
			given = given && present(ctx, reqselector, nil, point, key)
		}
		if given {
			return true
		}
	}
	return false
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
func named(reqselector map[string]any, point map[string]any) int {
	count := 0
	for _, pd := range core.ParamDefs(point) {
		akey := paramAlias(point, pd.Name)
		if nil != vs.GetProp(reqselector, pd.Name) ||
			("" != akey && nil != vs.GetProp(reqselector, akey)) {
			count++
		}
	}
	return count
}

// The fields the points' select.exist lists that neither the call nor the
// entity holds, each named once.
func absentFields(ctx *core.Context, reqselector, selector map[string]any, points []map[string]any) []string {
	missing := []string{}
	for _, cand := range points {
		exist, _ := vs.GetProp(vs.GetProp(cand, "select"), "exist").([]any)
		for _, ek := range exist {
			key, _ := ek.(string)
			if present(ctx, reqselector, selector, cand, key) {
				continue
			}
			seen := false
			for _, m := range missing {
				seen = seen || m == key
			}
			if !seen {
				missing = append(missing, key)
			}
		}
	}
	return missing
}

// A handle's call chooses only among the points that move its file.
func eligible(ctx *core.Context) []map[string]any {
	transfer := ctx.Transfer
	if nil == transfer || "" == transfer.Direction || nil != transfer.Session {
		return ctx.Op.Points
	}
	side := "body"
	if "read" == transfer.Direction {
		side = "response"
	}
	points := []map[string]any{}
	for _, point := range ctx.Op.Points {
		if "raw" == vs.GetProp(point[side], "kind") && true == vs.GetProp(point[side], "binary") {
			points = append(points, point)
		}
	}
	return points
}

// Once the point is known, a body of bytes it answers is refused and the
// sources its binary fields carry are lifted out of the data.
func makePointUtil(ctx *core.Context) (map[string]any, error) {
	point, err := selectPoint(ctx)
	if err != nil {
		return nil, err
	}
	if err := bytesRefused(ctx); err != nil {
		return nil, err
	}
	if err := liftSources(ctx); err != nil {
		return nil, err
	}
	return point, nil
}

func selectPoint(ctx *core.Context) (map[string]any, error) {
	if ctx.Out["point"] != nil {
		// A PrePoint feature hook (e.g. rbac) may short-circuit the
		// operation by storing an error here; surface it before any
		// endpoint resolution or network activity.
		if err, ok := ctx.Out["point"].(error); ok {
			return nil, err
		}
		if tm, ok := ctx.Out["point"].(map[string]any); ok {
			ctx.Point = tm
			return tm, nil
		}
	}

	op := ctx.Op

	allowop := core.Option(ctx, core.DERIVED.AllowOp)
	admitted := false
	for _, key := range OpKeys(ctx) {
		if core.Allows(allowop, key) {
			admitted = true
			break
		}
	}
	if !admitted {
		opname := op.Name
		if action := OpAction(ctx); "" != action {
			opname += ":" + action
		}
		allowOp := core.AllowText(core.Option(ctx, core.OPTION["allow.op"]))
		return nil, ctx.MakeError("point_op_allow",
			"Operation \""+opname+
				"\" not allowed by SDK option "+core.OptionPath("allow.op")+" value: \""+allowOp+"\"")
	}

	if len(op.Points) == 0 {
		return nil, ctx.MakeError("point_no_points",
			"Operation \""+op.Name+"\" has no endpoint definitions.")
	}

	points := eligible(ctx)

	var reqselector map[string]any
	var selector map[string]any

	if op.Input == "data" {
		reqselector = ctx.Reqdata
		selector = ctx.Data
	} else {
		reqselector = ctx.Reqmatch
		selector = ctx.Match
	}

	// A lone point still needs the call's action to agree with its own; the
	// selection below refuses a mismatch either way.
	if len(op.Points) == 1 &&
		vs.GetProp(reqselector, "$action") ==
			vs.GetProp(vs.GetProp(op.Points[0], "select"), "$action") {
		ctx.Point = op.Points[0]
	} else {
		// Of the points the call satisfies, the one whose path it names most
		// closely; the first of equals.
		var point map[string]any
		best := -1
		for _, cand := range points {
			selectDef := core.ToMapAny(vs.GetProp(cand, "select"))
			found := true

			if selector != nil && selectDef != nil {
				if exist := vs.GetProp(selectDef, "exist"); exist != nil {
					if existList, ok := exist.([]any); ok {
						for _, ek := range existList {
							existkey, _ := ek.(string)
							if !present(ctx, reqselector, selector, cand, existkey) {
								found = false
								break
							}
						}
					}
				}
			}

			if found {
				reqAction := vs.GetProp(reqselector, "$action")
				selectAction := vs.GetProp(selectDef, "$action")
				if reqAction != selectAction {
					found = false
				}
			}

			if found && !outdone(ctx, reqselector, cand) {
				if score := named(reqselector, cand); best < score {
					point = cand
					best = score
				}
			}
		}
		matched := -1 < best

		// select.exist can list more than the params needed to pick a point,
		// so nothing matches — fall back to the entity's own route rather
		// than whichever point came last.
		if !matched {
			if reqselector != nil && vs.GetProp(reqselector, "$action") != nil {
				action := vs.GetProp(reqselector, "$action")
				acting := []map[string]any{}
				for _, cand := range points {
					if action == vs.GetProp(vs.GetProp(cand, "select"), "$action") {
						acting = append(acting, cand)
					}
				}
				if 0 == len(acting) {
					return nil, ctx.MakeError("point_action_invalid",
						"Operation \""+op.Name+
							"\" action \""+vs.Stringify(action)+
							"\" is not valid.")
				}
				return nil, ctx.MakeError("point_no_match",
					"Operation \""+op.Name+"\" action \""+vs.Stringify(action)+
						"\" has no endpoint whose required fields are all given (missing: "+
						strings.Join(absentFields(ctx, reqselector, selector, acting), ", ")+").")
			}

			// A call without an action falls back to a point without one, as
			// generation does, and only to a route the call can fill.
			plain := []map[string]any{}
			for _, cand := range points {
				if nil == vs.GetProp(vs.GetProp(cand, "select"), "$action") {
					plain = append(plain, cand)
				}
			}
			if 0 == len(plain) {
				return nil, ctx.MakeError("point_action_required",
					"Operation \""+op.Name+
						"\" has only action endpoints; pass $action to choose one.")
			}
			fillable := []map[string]any{}
			for _, cand := range plain {
				if 0 == len(unfilledParams(ctx, cand)) {
					fillable = append(fillable, cand)
				}
			}

			if 0 == len(fillable) {
				return nil, ctx.MakeError("point_no_match",
					"Operation \""+op.Name+
						"\" has no endpoint whose path parameters are all given (missing: "+
						strings.Join(unfilledParams(ctx, ownPoint(plain)), ", ")+").")
			}

			point = ownPoint(fillable)
		}

		if reqselector != nil {
			reqAction := vs.GetProp(reqselector, "$action")
			if reqAction != nil && point != nil {
				pointSelect := core.ToMapAny(vs.GetProp(point, "select"))
				pointAction := vs.GetProp(pointSelect, "$action")
				if reqAction != pointAction {
					return nil, ctx.MakeError("point_action_invalid",
						"Operation \""+op.Name+
							"\" action \""+vs.Stringify(reqAction)+"\" is not valid.")
				}
			}
		}

		ctx.Point = point
	}

	return ctx.Point, nil
}
