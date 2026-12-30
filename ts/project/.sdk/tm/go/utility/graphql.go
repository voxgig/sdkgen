package utility

import (
	"strconv"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

const GraphqlContentType = "application/json"

func graphqlBodyUtil(ctx *core.Context) any {
	gql, _ := vs.GetProp(ctx.Point, "graphql").(map[string]any)
	if gql == nil {
		return nil
	}

	// reqmatch/reqdata hold the caller's arguments for THIS call; data/match
	// hold the entity's current state. Which pair depends on whether the op
	// takes match or data input. A named variable falls back to the current
	// state, so updating a loaded entity with just {title} still binds the
	// stored id the mutation requires.
	reqsrc, datasrc := ctx.Reqmatch, ctx.Match
	if ctx.Op != nil && ctx.Op.Input == "data" {
		reqsrc, datasrc = ctx.Reqdata, ctx.Data
	}
	if reqsrc == nil {
		reqsrc = map[string]any{}
	}
	if datasrc == nil {
		datasrc = map[string]any{}
	}

	variables := map[string]any{}

	varlist, _ := vs.GetProp(gql, "vars").([]any)
	args := map[any]bool{}
	for _, arg := range DeclaredArgs(ctx.Point, "params") {
		args[vs.GetProp(arg, "name")] = true
	}
	taken := map[string]bool{"$action": true}
	for _, v := range varlist {
		from, _ := vs.GetProp(v, "from").(string)
		taken[from] = true
	}
	for _, v := range varlist {
		spec, _ := v.(map[string]any)
		if spec == nil {
			continue
		}

		name, _ := vs.GetProp(spec, "name").(string)
		from, _ := vs.GetProp(spec, "from").(string)

		if from == "" {
			// The input object IS the request body, less the action
			// selector, an SDK-side point discriminator, and each name
			// another variable takes.
			body := map[string]any{}
			for k, val := range reqsrc {
				if !taken[k] {
					body[k] = val
				}
			}
			variables[name] = body
			continue
		}

		val := vs.GetProp(reqsrc, from)
		if val == nil {
			val = vs.GetProp(datasrc, from)
		}
		// An argument is its text, as in a URL; an input object keeps its JSON form.
		if args[from] && true != spec["json"] {
			val = core.SentForm(val)
		}
		if val != nil {
			variables[name] = val
		}
	}

	doc, _ := vs.GetProp(gql, "doc").(string)

	return map[string]any{
		"query":     doc,
		"variables": variables,
	}
}

func graphqlErrorsUtil(ctx *core.Context) bool {
	if ctx.Result == nil || ctx.Point == nil {
		return false
	}

	kind, _ := vs.GetProp(ctx.Point, "kind").(string)
	if kind != "graphql" {
		return false
	}

	errlist, _ := vs.GetProp(ctx.Result.Body, "errors").([]any)
	if len(errlist) == 0 {
		return false
	}

	first := errlist[0]
	msg, _ := vs.GetProp(first, "message").(string)
	if msg == "" {
		msg = "graphql error"
	}
	if len(errlist) > 1 {
		msg = msg + " (+" + strconv.Itoa(len(errlist)-1) + " more)"
	}

	ctx.Result.Err = ctx.MakeError(core.GraphqlErrorCode(first), "graphql: "+msg)
	ctx.Result.Ok = false

	return true
}
