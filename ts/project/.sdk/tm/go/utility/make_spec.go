package utility

import (
	"reflect"
	"slices"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func makeSpecUtil(ctx *core.Context) (*core.Spec, error) {
	if ctx.Out["spec"] != nil {
		// A PreSpec hook (validate) rejects the operation by placing its error
		// here; the pipeline raises it, and ctx.Spec stays a request spec.
		if err, ok := ctx.Out["spec"].(error); ok {
			return nil, err
		}
		if sp, ok := ctx.Out["spec"].(*core.Spec); ok {
			ctx.Spec = sp
			return sp, nil
		}
	}

	point := ctx.Point
	utility := ctx.Utility

	base, err := specBase(ctx)
	if nil != err {
		return nil, err
	}
	prefix, _ := core.Option(ctx, core.OPTION["path.prefix"]).(string)
	suffix, _ := core.Option(ctx, core.OPTION["path.suffix"]).(string)

	var parts []any
	if p := vs.GetProp(point, "parts"); p != nil {
		if pl, ok := p.([]any); ok {
			parts = pl
		}
	}

	ctx.Spec = core.NewSpec(map[string]any{
		"base":   base,
		"prefix": prefix,
		"parts":  parts,
		"suffix": suffix,
		"step":   "start",
	})

	ctx.Spec.Method = utility.PrepareMethod(ctx)

	if !core.Allows(core.Option(ctx, core.DERIVED.AllowMethod), ctx.Spec.Method) {
		allowMethod := core.AllowText(core.Option(ctx, core.OPTION["allow.method"]))
		return nil, ctx.MakeError("spec_method_allow",
			"Method \""+ctx.Spec.Method+
				"\" not allowed by SDK option "+core.OptionPath("allow.method")+" value: \""+allowMethod+"\"")
	}

	ctx.Spec.Params = utility.PrepareParams(ctx)
	ctx.Spec.Query = utility.PrepareQuery(ctx)
	ctx.Spec.Headers = utility.PrepareHeaders(ctx)

	// A call's accept names one declared response type, and wins over the client's.
	if ctx.Ctrl != nil && "" != ctx.Ctrl.Accept {
		accept := chosenMedia(point, ctx.Ctrl.Accept)
		if "" == accept {
			declared := strings.Join(declaredMedia(point), ", ")
			if "" == declared {
				declared = "none"
			}
			return nil, ctx.MakeError("spec_accept_undeclared",
				"Accept \""+ctx.Ctrl.Accept+"\" is not a response type operation \""+
					ctx.Op.Name+"\" declares (declared: "+declared+").")
		}
		for key := range ctx.Spec.Headers {
			if "accept" == strings.ToLower(key) {
				delete(ctx.Spec.Headers, key)
			}
		}
		if nil == ctx.Spec.Headers {
			ctx.Spec.Headers = map[string]any{}
		}
		ctx.Spec.Headers["accept"] = accept
	}

	kind, _ := vs.GetProp(point, "kind").(string)

	if kind == "graphql" {
		ctx.Spec.Body = utility.GraphqlBody(ctx)
		ctx.Spec.Path = ""
		// PrepareQuery already copied the op's match arguments into the
		// query string. Those same values are bound as operation
		// variables, so leaving them would send /graphql?id=i1.
		ctx.Spec.Query = map[string]any{}
		ctx.Spec.Headers["content-type"] = GraphqlContentType
	} else {
		ctx.Spec.Body = utility.PrepareBody(ctx)

		if berr, isErr := ctx.Spec.Body.(error); isErr {
			return nil, berr
		}

		ctx.Spec.Path = utility.PreparePath(ctx)
	}

	if ctx.Ctrl.Explain != nil {
		ctx.Ctrl.Explain["spec"] = ctx.Spec
	}

	// Whatever PrepareAuth sets in the query, under whichever name, is a
	// credential, and so is what the caller sends under a scheme's name.
	query := map[string]any{}
	for k, v := range ctx.Spec.Query {
		query[k] = v
	}

	spec, err := utility.PrepareAuth(ctx)
	if err != nil {
		return nil, err
	}

	names := credentialNames(ctx, configSets(ctx))
	spec.AuthQuery = []string{}
	for k, v := range spec.Query {
		if prev, had := query[k]; !had || !reflect.DeepEqual(prev, v) ||
			slices.Contains(names, placed("query", k)) {
			spec.AuthQuery = append(spec.AuthQuery, k)
		}
	}

	ctx.Spec = spec
	return spec, nil
}

// An operation goes to the first server its point declares, unless the
// caller gave a base.
func specBase(ctx *core.Context) (string, error) {
	base, _ := core.Option(ctx, core.OPTION["base"]).(string)
	servers, _ := ctx.Point["servers"].([]any)
	given, set := core.ToMapAny(core.Option(ctx, core.DERIVED.Server))["base"].(bool)
	if 0 == len(servers) || !set || given {
		return base, nil
	}
	server := core.ToMapAny(servers[0])
	filled, missing := ServerUrl(ctx, server)
	if 0 < len(missing) {
		declared, _ := server["template"].(string)
		if "" == declared {
			declared, _ = server["url"].(string)
		}
		opname := ""
		if nil != ctx.Op {
			opname = ctx.Op.Name
		}
		return "", ctx.MakeError("server_var_required", "The server variable '"+missing[0]+
			"' is required: operation \""+opname+"\" is sent to "+declared+
			", which has no default for it. Pass it in the SDK option "+
			core.OptionPath("server.variable")+".")
	}
	return filled, nil
}
