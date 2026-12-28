package utility

import (
	"encoding/json"
	"io"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

func resultBodyUtil(ctx *core.Context) *core.Result {
	response := ctx.Response
	result := ctx.Result

	if result != nil {
		raw := ctx.Utility.Codec.Raw
		if response != nil && "raw" == vs.GetPath(ctx.Point, []any{"response", "kind"}) &&
			raw != nil && result.Err == nil && response.Err == nil && result.Status < 400 {
			if err := raw(ctx); err != nil {
				result.Err = err
			}
			return result
		}
		if response != nil && true == vs.GetPath(ctx.Point, []any{"response", "binary"}) &&
			400 <= result.Status {
			text := boundedText(response, errorBodyMax)
			if "" != strings.TrimSpace(text) {
				var parsed any
				if nil == json.Unmarshal(JSONBytes([]byte(text)), &parsed) {
					result.Body = parsed
				}
			}
			return result
		}
		if response != nil && nil != response.Body && nil == result.Err &&
			core.EventAnswer(ctx, result.Status, response.Headers) {
			result.Err = readEvents(ctx)
			return result
		}
		if response != nil && response.JsonFunc != nil && (response.Body != nil || response.JsonOnly) {
			json := response.JsonFunc()
			result.Body = json
		} else if response != nil && nil != result.Err {
			core.LetGo(response.Stream, response.Body)
		}
		if response != nil {
			if text, ok := response.Body.(string); ok {
				result.Text = text
			}
		}
		if response != nil && response.Unreadable {
			var sent any
			if ctx.Spec != nil {
				sent = ctx.Spec.Headers
			}
			result.Err = core.UnreadableBody(ctx, result.Status, result.Headers, response.Body,
				sent, result.Err)
		}
	}

	return result
}

// An event stream's text as the record. JSON sent under this type is read as
// JSON. A stream is read once, so its text comes first.
func readEvents(ctx *core.Context) error {
	response, result := ctx.Response, ctx.Result
	if nil == response.Stream && nil != response.JsonFunc {
		result.Body = response.JsonFunc()
	}
	if nil != result.Body {
		result.Text, _ = response.Body.(string)
		return nil
	}
	text, err := core.ReadText(ctx, response)
	if err != nil {
		return err
	}
	result.Text = text
	if nil != json.Unmarshal(JSONBytes([]byte(text)), &result.Body) || nil == result.Body {
		result.Body = map[string]any{rawBodyKey: text}
	}
	return nil
}

// Whether the record is an event stream's text, which no response transform reads.
func eventRecord(ctx *core.Context) bool {
	record, _ := ctx.Result.Body.(map[string]any)
	_, isText := record[rawBodyKey].(string)
	return isText && nil != ctx.Response &&
		core.EventAnswer(ctx, ctx.Result.Status, ctx.Response.Headers)
}

// A body's first max bytes as text; the rest is never read, and the body is
// let go.
func boundedText(response *core.Response, max int64) string {
	var source any = response.Body
	if nil != response.Stream {
		source = response.Stream
	}
	defer core.LetGo(response.Stream, response.Body)
	switch body := source.(type) {
	case string:
		return core.CutUTF8(body, int(max))
	case []byte:
		if int64(len(body)) > max {
			body = body[:max]
		}
		return string(body)
	case io.Reader:
		head := make([]byte, max)
		n, _ := io.ReadFull(body, head)
		return string(head[:n])
	}
	return ""
}
