package utility

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"maps"
	"math"
	"strconv"
	"strings"
	"sync"

	"GOMODULE/core"
)

func resultBodyUtil(ctx *core.Context) *core.Result {
	response := ctx.Response
	result := ctx.Result

	if result != nil {
		raw := ctx.Utility.Codec.Raw
		reader, takes := "", int64(0)
		if response != nil {
			reader, takes = answerReader(ctx, result.Status, response.Headers)
		}
		if ("text" == reader || "file" == reader) &&
			raw != nil && result.Err == nil && response.Err == nil {
			if err := raw(ctx); err != nil {
				result.Err = err
			}
			return result
		}
		if "failed" == reader {
			text := BoundedText(response, takes)
			if "" != strings.TrimSpace(text) {
				var parsed any
				if nil == json.Unmarshal(JSONBytes([]byte(text)), &parsed) {
					result.Body = parsed
				}
			}
			return result
		}
		if "events" == reader && nil != response.Body && nil == result.Err {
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

// answerReader tells which reader takes an answer's body, and the most bytes it
// takes: none of a text whose stated length is past the bound, and of a longer
// one the byte that refuses it. A raw request reads every answer whole.
func answerReader(ctx *core.Context, status int, headers any) (string, int64) {
	response, _ := ctx.Point["response"].(map[string]any)
	raw, file := "raw" == response["kind"], true == response["binary"]
	reader := "text"
	switch {
	case file && 400 <= status:
		return "failed", errorBodyMax
	case file && raw:
		return "file", 0
	case raw && status < 400:
	case nil == ctx.Out["direct"] && core.EventAnswer(ctx, status, headers):
		reader = "events"
	default:
		return "json", math.MaxInt64
	}
	max := core.MaxBuffer(ctx)
	length, declared, fits := core.HeaderInteger(headers, "content-length")
	if !fits || (declared && max < length) {
		return reader, 0
	}
	return reader, max + 1
}

// ReadAhead reads an answer's body now, as far as its reader takes it, and
// gives an answer that is read again, the failure of this read included. The
// body is let go once, when the answer is or when live ends.
func ReadAhead(ctx *core.Context, res any, live context.Context) any {
	answer, _ := res.(map[string]any)
	status := core.ToInt(answer["status"])
	length, declared, fits := core.HeaderInteger(answer["headers"], "content-length")
	if nil == answer || 204 == status || 304 == status || (fits && declared && 0 == length) || UnreadText(answer) {
		return res
	}
	reader, takes := answerReader(ctx, status, answer["headers"])
	source, _ := answer["stream"].(io.Reader)
	if nil == source {
		source, _ = answer["body"].(io.Reader)
	}
	if "file" == reader || (nil != source && 0 == takes) {
		return res
	}

	again := maps.Clone(answer)
	if nil != source {
		ahead := &heldBody{Reader: source, source: source}
		defer context.AfterFunc(live, func() { ahead.Close() })()
		for _, name := range []string{"stream", "body"} {
			if _, is := answer[name].(io.Reader); is {
				again[name] = ahead
			}
		}
		if "json" != reader {
			ahead.read(takes)
			return again
		}
	}
	if read, _ := answer["json"].(func() any); nil != read && core.HasBody(answer) && ("json" == reader || "events" == reader) {
		value := sync.OnceValue(read)
		again["json"] = value
		// A panic is for the pipeline to meet, on the goroutine of the call.
		func() {
			defer func() { _ = recover() }()
			value()
		}()
	}
	return again
}

// heldBody gives what was read of a body, then the end or the failure that
// came, or what is still unread. Its source is closed once.
type heldBody struct {
	io.Reader
	source io.Reader
	once   sync.Once
}

func (h *heldBody) read(max int64) {
	head, err := io.ReadAll(io.LimitReader(h.source, max))
	rest := h.source
	if nil != err {
		rest = failedBody{err}
	} else if int64(len(head)) < max {
		rest = bytes.NewReader(nil)
	}
	h.Reader = io.MultiReader(bytes.NewReader(head), rest)
}

func (h *heldBody) Close() error {
	h.once.Do(func() { core.LetGo(h.source, nil) })
	return nil
}

type failedBody struct {
	err error
}

func (f failedBody) Read([]byte) (int, error) {
	return 0, f.err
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

// BoundedText is a body's first max bytes as text; the rest is never read, and
// the body is let go.
func BoundedText(response *core.Response, max int64) string {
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

// AnswerDetail is what an answer that carries no file says of it: the start of
// a text body, and none of any other.
func AnswerDetail(ctx *core.Context, response *core.Response) string {
	mtype, text := core.HeaderValue(response.Headers, "content-type"), ""
	if core.IsBinaryResponse(nil, mtype) {
		core.LetGo(response.Stream, response.Body)
	} else {
		text = BoundedText(response, errorBodyMax)
	}
	if "" == mtype {
		mtype = "none"
	}
	detail := "HTTP " + strconv.Itoa(response.Status) + ", content-type " + mtype
	if "" != strings.TrimSpace(text) {
		detail += ", body: " + core.BodyPreview(ctx, text)
	}
	return detail
}
