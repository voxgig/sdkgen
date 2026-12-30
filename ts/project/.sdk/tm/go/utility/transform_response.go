package utility

import (
	"regexp"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

var formPathRef = regexp.MustCompile("^`([^`$.]+(?:\\.[^`$.]+)*)`$")

// The path of a transform that is one plain path: it reads a value and shapes
// none, so its reader takes the value as it stands.
func formPath(form any) (string, bool) {
	text, _ := form.(string)
	ref := formPathRef.FindStringSubmatch(text)
	if nil == ref {
		return "", false
	}
	return ref[1], true
}

func transformResponseUtil(ctx *core.Context) any {
	spec := ctx.Spec
	result := ctx.Result
	point := ctx.Point

	if spec != nil {
		spec.Step = "resform"
	}

	if result == nil || !result.Ok {
		return nil
	}

	if eventRecord(ctx) {
		result.Resdata = result.Body
		return result.Resdata
	}

	transform := core.ToMapAny(vs.GetProp(point, "transform"))
	if transform == nil {
		return nil
	}

	resform := vs.GetProp(transform, "res")
	if resform == nil {
		return nil
	}

	source := map[string]any{
		"ok":         result.Ok,
		"status":     result.Status,
		"statusText": result.StatusText,
		"headers":    result.Headers,
		"body":       result.Body,
		"err":        result.Err,
		"resdata":    result.Resdata,
		"resmatch":   result.Resmatch,
	}

	if path, is := formPath(resform); is {
		result.Resdata = vs.GetPath(source, path)
		return result.Resdata
	}

	// Transform gained an error return in struct go 0.1.3. Both callers
	// (makeResponse, makeResult) DISCARD this function's return value, so an
	// error handed back that way would vanish. The convention they do honour
	// is result.Err — makeResponse sets result.Ok only when it is nil, and
	// GraphqlErrors reports the same way — so report there.
	resdata, terr := vs.Transform(source, resform)

	if terr != nil {
		result.Err = ctx.MakeError("resform", "resform: "+terr.Error())
		result.Ok = false
		return nil
	}

	result.Resdata = resdata
	return resdata
}
