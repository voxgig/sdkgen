package codec

import (
	"strconv"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// A raw success body: text into the record under `$body`, and as the result's
// text; bytes only into a binary handle's read, never into the record.
func ReadRaw(ctx *core.Context) error {
	response := ctx.Response
	result := ctx.Result

	var transfer *core.Transfer
	if nil != ctx.Ctrl {
		transfer = ctx.Ctrl.Transfer
	}

	if true == vs.GetPath(ctx.Point, []any{"response", "binary"}) {
		result.Body = nil
		if nil != transfer && nil != transfer.Receive {
			return transfer.Receive(ctx, response)
		}
		if nil != transfer && "read" == transfer.Direction {
			// A file is a 200's body; any other answer is its status's error.
			if 200 != response.Status {
				core.LetGo(response.Stream, response.Body)
				failed := ctx.MakeError("request_status", "request: "+strconv.Itoa(response.Status)+
					": "+response.StatusText)
				failed.Status = response.Status
				return failed
			}
			if _, err := core.AnsweredFile(ctx, response.Headers, true, ""); nil != err {
				core.LetGo(response.Stream, response.Body)
				return err
			}
			data, err := core.ReadBounded(ctx, response, core.MaxBuffer(ctx), "binary_too_large", true)
			if err != nil {
				return err
			}
			transfer.Bytes = data
		} else {
			core.LetGo(response.Body, nil)
		}
		return nil
	}

	text, err := core.ReadText(ctx, response)
	if err != nil {
		return err
	}
	result.Body = map[string]any{"$body": text}
	result.Text = text
	return nil
}
