package utility

import (
	"io"
	"slices"
	"strconv"
	"strings"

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
	spec.Params, spec.Query = core.NameMap(spec.Params), core.NameMap(spec.Query)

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

	if nil != ctx.Transfer {
		fetchdef["transfer"] = ctx.Transfer
	}

	// The core read, without the binary feature, asks for the bytes as stored.
	if nil != ctx.Transfer && "read" == ctx.Transfer.Direction && nil == ctx.Transfer.Receive {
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
		planBody(ctx, plan, fetchdef)
	} else if spec.Body != nil {
		body, err := requestBody(ctx.Point, spec.Body)
		if err != nil {
			// The error holds a copy of the body, which one that holds itself would never end.
			spec.Body = core.Plain(spec.Body)
			return nil, ctx.MakeError("request_body_encode", err.Error())
		}
		fetchdef["body"] = body
	}

	return fetchdef, nil
}

// A server may refuse a content type without a body. None does for a GET or a
// HEAD, which keep the client's, and a call that passes a type itself keeps it.
func dropUnusedType(ctx *core.Context, spec *core.Spec) {
	bare := nil == spec.Body && !slices.Contains([]string{"GET", "HEAD"}, spec.Method)
	if bare && !slices.Contains(OwnNames(ctx), placed("header", "content-type")) {
		core.DropHeaders(spec.Headers, "content-type")
	}
}

// A body streamed from its sources: sized where every part is, and opened
// again for another attempt only where every source can be read again.
func planBody(ctx *core.Context, plan *core.BodyPlan, fetchdef map[string]any) {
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
	ctx.Spec.Headers = headers
	if plan.Replayable() {
		fetchdef["reopen"] = func() io.Reader { return plan.Open(ctx) }
	}
}
