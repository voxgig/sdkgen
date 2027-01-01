package utility

import (
	"context"

	"GOMODULE/core"
)

func makeRequestUtil(ctx *core.Context) (*core.Response, error) {
	if ctx.Out["request"] != nil {
		// A PreRequest hook (the binary feature's switches) refuses the
		// operation by placing its error here.
		if err, ok := ctx.Out["request"].(error); ok {
			return nil, err
		}
		if resp, ok := ctx.Out["request"].(*core.Response); ok {
			return resp, nil
		}
	}

	spec := ctx.Spec
	utility := ctx.Utility

	response := core.NewResponse(map[string]any{})
	result := core.NewResult(map[string]any{})
	ctx.Result = result

	if spec == nil {
		return nil, ctx.MakeError("request_no_spec",
			"Expected context spec property to be defined.")
	}

	fetchdef, err := utility.MakeFetchDef(ctx)
	if err != nil {
		response.Err = err
		ctx.Response = response
		spec.Step = "postrequest"
		return response, nil
	}

	// The transfer record later holds a read's bytes: the record never has it.
	if ctx.Ctrl.Explain != nil {
		shown := map[string]any{}
		for k, v := range fetchdef {
			if "transfer" != k && "reopen" != k {
				shown[k] = v
			}
		}
		ctx.Ctrl.Explain["fetchdef"] = shown
	}

	// What the transport is handed, for the hooks after this step.
	ctx.Out["fetchdef"] = fetchdef

	spec.Step = "prerequest"

	url, _ := fetchdef["url"].(string)
	method, _ := fetchdef["method"].(string)
	ask := func() (any, error) { return utility.Fetcher(ctx, url, fetchdef) }
	var fetched any
	var fetchErr error
	if aborted(ctx) {
		fetchErr = context.Canceled
	} else {
		if transfer := ctx.Ctrl.Transfer; nil != transfer && nil != transfer.Ready {
			fetched, fetchErr = transfer.Ready(ctx, method, ask)
		} else {
			fetched, fetchErr = ask()
		}
		if nil == fetchErr {
			ctx.Out["answerUrl"] = url
			if answer, ok := fetched.(map[string]any); ok {
				if final, _ := answer["url"].(string); "" != final {
					ctx.Out["answerUrl"] = final
				}
			}
			RegisterLocation(ctx, url, fetched)
		}
	}

	// A transport may return an answer beside its error.
	if fetchErr != nil {
		CancelBody(fetched)
	}

	if fetchErr != nil {
		response.Err = AbortError(ctx, fetchErr)
	} else if fetched == nil {
		response = core.NewResponse(map[string]any{
			"err": ctx.MakeError("request_no_response", "response: undefined"),
		})
	} else {
		if fm, ok := fetched.(map[string]any); ok {
			response = core.NewResponse(fm)
		} else {
			response.Err = ctx.MakeError("request_invalid_response", "response: invalid type")
		}
	}

	// A source that failed while the transport read it says why; the
	// transport's own report names only itself.
	if plan, ok := spec.Body.(*core.BodyPlan); ok {
		if failure := plan.Failure(); nil != failure && nil != response.Err && !aborted(ctx) {
			response.Err = failure
		}
		plan.Release()
	}

	spec.Step = "postrequest"
	ctx.Response = response

	return response, nil
}

// AbortError is what failed a request. One that failed once its signal was
// cancelled failed because of it, whatever the transport returned for it.
func AbortError(ctx *core.Context, err error) error {
	if nil != err && aborted(ctx) {
		return ctx.MakeError("request_aborted", "request aborted")
	}
	return err
}

func aborted(ctx *core.Context) bool {
	return ctx.Ctrl != nil && ctx.Ctrl.Signal != nil && ctx.Ctrl.Signal.Err() != nil
}
