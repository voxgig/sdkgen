package utility

import (
	"io"
	"slices"
	"strconv"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func makeFetchDefUtil(ctx *core.Context) (map[string]any, error) {
	spec := ctx.Spec
	if spec == nil {
		return nil, ctx.MakeError("fetchdef_no_spec",
			"Expected context spec property to be defined.")
	}

	if ctx.Result == nil {
		ctx.Result = core.NewResult(map[string]any{})
	}

	spec.Step = "prepare"

	// A hook may have set these.
	spec.Params, spec.Query = core.NameMap(spec.Params), core.QueryForm(spec.Query, ctx.Point)

	if err := refusedText(ctx, spec); err != nil {
		return nil, err
	}

	url, err := ctx.Utility.MakeUrl(ctx)
	if err != nil {
		return nil, err
	}

	spec.Url = url
	dropUnusedType(ctx, spec)

	fetchdef := map[string]any{
		"url":     url,
		"method":  spec.Method,
		"headers": spec.Headers,
	}

	if ctx.Ctrl != nil && ctx.Ctrl.Signal != nil {
		fetchdef["signal"] = ctx.Ctrl.Signal
	}

	transfer := transferOf(ctx, nil)
	if nil != transfer {
		fetchdef["transfer"] = transfer
	}

	// The core read, without the binary feature, asks for the bytes as stored.
	if nil != transfer && "read" == transfer.Direction && nil == transfer.Receive {
		headers := map[string]any{}
		given, _ := fetchdef["headers"].(map[string]any)
		for name, value := range given {
			if "accept-encoding" != strings.ToLower(name) {
				headers[name] = value
			}
		}
		headers["accept-encoding"] = "identity"
		fetchdef["headers"] = headers
	}

	if plan, ok := spec.Body.(*core.BodyPlan); ok {
		if plan.Spent() {
			return nil, ctx.MakeError("binary_source_spent", "A stream source is read once, "+
				"and this one has been: build a new one to send it again.")
		}
		PlanBody(ctx, plan, fetchdef)
		spec.Headers, _ = fetchdef["headers"].(map[string]any)
	} else if spec.Body != nil {
		body, err := requestBody(ctx.Point, spec.Body)
		if err != nil {
			// The error holds a copy of the body, which one that holds itself would never end.
			spec.Body = core.BodyForm(spec.Body)
			return nil, ctx.MakeError("request_body_encode", err.Error())
		}
		fetchdef["body"] = body
	}

	return fetchdef, nil
}

// The refusal of a value that the URL or a header has no text for, by the name
// its call gives it. A GraphQL operation's parameters travel in its body.
func refusedText(ctx *core.Context, spec *core.Spec) error {
	check := func(name string, val any, deep bool) error {
		kind, at := core.Textless(val, deep)
		if "" == kind {
			return nil
		}
		// The error holds a copy of the headers, which one that holds itself would never end.
		spec.Headers = core.NameMap(spec.Headers)
		return ctx.MakeError("request_param_encode", "the value of \""+
			strings.Join(append([]string{name}, at...), ".")+"\" has no text ("+kind+")")
	}
	params, headers := spec.Params, map[string]any{}
	if "graphql" == vs.GetProp(ctx.Point, "kind") {
		params = nil
	}
	if nil != ctx.Ctrl {
		headers = core.HeaderMap(ctx.Ctrl.Headers)
	}
	for _, name := range vs.KeysOf(params) {
		if err := check(givenName(ctx, name, paramAlias(ctx.Point, name)), params[name], false); nil != err {
			return err
		}
	}
	for _, wire := range vs.KeysOf(spec.Query) {
		arg := core.QueryArg(ctx.Point, wire)
		name, named := vs.GetProp(arg, "name").(string)
		if !named {
			name = wire
		}
		deep := "deepObject" == vs.GetProp(arg, "style")
		if err := check(givenName(ctx, name, wire), spec.Query[wire], deep); nil != err {
			return err
		}
	}
	for _, kind := range []string{"header", "cookie"} {
		for _, arg := range carriedArgs(ctx, kind) {
			if err := check(arg.name, arg.val, false); nil != err {
				return err
			}
		}
	}
	for _, held := range []map[string]any{headers, spec.Headers} {
		for _, name := range vs.KeysOf(held) {
			if err := check(name, held[name], false); nil != err {
				return err
			}
		}
	}
	return nil
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
func dropUnusedType(ctx *core.Context, spec *core.Spec) {
	bare := nil == spec.Body && !slices.Contains([]string{"GET", "HEAD"}, spec.Method)
	if bare && !slices.Contains(OwnNames(ctx), placed("header", "content-type")) {
		core.DropHeaders(spec.Headers, "content-type")
	}
}

// PlanBody streams a body from its sources: sized where every part is, and
// opened again for another attempt only where every source can be read again.
func PlanBody(ctx *core.Context, plan *core.BodyPlan, fetchdef map[string]any) {
	fetchdef["body"] = plan.Open(ctx)
	headers := map[string]any{}
	if given, ok := fetchdef["headers"].(map[string]any); ok {
		for name, value := range given {
			if "content-length" != strings.ToLower(name) {
				headers[name] = value
			}
		}
	}
	if size, known := plan.Size(); known {
		headers["content-length"] = strconv.FormatInt(size, 10)
	}
	fetchdef["headers"] = headers
	if plan.Replayable() {
		fetchdef["reopen"] = func() io.Reader { return plan.Open(ctx) }
	}
}
