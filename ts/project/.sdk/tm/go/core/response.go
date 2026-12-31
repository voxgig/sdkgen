package core

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strconv"
	"strings"
	"sync"

	vs "github.com/voxgig/struct"
)

type Response struct {
	Status     int
	StatusText string
	Headers    any
	JsonFunc   func() any
	// An answer that names no body is read by its json alone.
	JsonOnly bool
	Body     any
	// A reader of the body, its headers readable before the first byte.
	Stream io.Reader
	Err    error
	// Set by a transport that could not read a non-blank body as JSON.
	Unreadable bool
}

func NewResponse(resmap map[string]any) *Response {
	status := -1
	if s := vs.GetProp(resmap, "status"); s != nil {
		status = ToInt(s)
	}

	statusText := ""
	if st := vs.GetProp(resmap, "statusText"); st != nil {
		if s, ok := st.(string); ok {
			statusText = s
		}
	}

	headers := vs.GetProp(resmap, "headers")

	var jsonFunc func() any
	if jf := vs.GetProp(resmap, "json"); jf != nil {
		if f, ok := jf.(func() any); ok {
			jsonFunc = f
		}
	}

	body := vs.GetProp(resmap, "body")

	var err error
	if e := vs.GetProp(resmap, "err"); e != nil {
		if er, ok := e.(error); ok {
			err = er
		}
	}

	unreadable, _ := vs.GetProp(resmap, "unreadable").(bool)

	stream, _ := vs.GetProp(resmap, "stream").(io.Reader)
	if nil == stream {
		stream, _ = body.(io.Reader)
	}

	return &Response{
		Status:     status,
		StatusText: statusText,
		Headers:    headers,
		JsonFunc:   jsonFunc,
		JsonOnly:   nil == body && HasBody(resmap),
		Body:       body,
		Stream:     stream,
		Err:        err,
		Unreadable: unreadable,
	}
}

// OnceRead lets a request's sources go once the answer's reader has ended,
// failed or been closed: until then a transport may still send them. An answer
// without a reader, or with a json of its own, lets them go at once.
func (r *Response) OnceRead(plan *BodyPlan) {
	if nil == r.Stream || nil != r.JsonFunc {
		plan.Release()
		return
	}
	body, _ := r.Body.(io.Reader)
	ended := &endedReader{inner: r.Stream, plan: plan}
	if nil != body {
		r.Body = ended
	}
	r.Stream = ended
}

type endedReader struct {
	inner io.Reader
	plan  *BodyPlan
	once  sync.Once
}

// A source that failed meanwhile says why the answer ended.
func (r *endedReader) Read(buf []byte) (int, error) {
	n, err := r.inner.Read(buf)
	if nil != err {
		r.once.Do(r.plan.Release)
	}
	if failure := r.plan.Failure(); nil != failure && nil != err && io.EOF != err {
		return n, failure
	}
	return n, err
}

func (r *endedReader) Close() error {
	defer r.once.Do(r.plan.Release)
	if closer, ok := r.inner.(io.Closer); ok {
		return closer.Close()
	}
	return nil
}

// LetGo closes the reader of an answer no one reads: its stream, which stands
// for its body, or else its body.
func LetGo(stream any, body any) {
	held := body
	if nil != stream {
		held = stream
	}
	if closer, is := held.(io.Closer); is {
		closer.Close()
	}
}

// IsEventStream tells a server's event stream: text, and no record. A 204 or
// a 304 has no body.
func IsEventStream(status int, headers any) bool {
	return status < 400 && 204 != status && 304 != status &&
		"text/event-stream" == Essence(HeaderValue(headers, "content-type"))
}

// EventAnswer tells an event stream where the model gives JSON. A list keeps
// its error: a stream is no list of records.
func EventAnswer(ctx *Context, status int, headers any) bool {
	return (nil == ctx.Op || "list" != ctx.Op.Name) &&
		"raw" != vs.GetPath(ctx.Point, []any{"response", "kind"}) && IsEventStream(status, headers)
}

// ReadText is the whole body as text, within the bound.
func ReadText(ctx *Context, response *Response) (string, error) {
	data, err := ReadBounded(ctx, response, MaxBuffer(ctx), "response_too_large", false)
	if err != nil {
		return "", readError(ctx, response, err)
	}
	return strings.ToValidUTF8(string(data), "�"), nil
}

// A body that stopped before its end. Its message can carry a value, so the
// failure is the cause alone.
func readError(ctx *Context, response *Response, err error) error {
	var coded *ProjectNameError
	if errors.As(err, &coded) {
		return coded
	}
	if nil != ctx.Ctrl && nil != ctx.Ctrl.Signal && nil != ctx.Ctrl.Signal.Err() {
		return ctx.MakeError("request_aborted", "request: aborted by the caller's context")
	}
	mtype := HeaderValue(response.Headers, "content-type")
	if "" == mtype {
		mtype = "none"
	}
	failed := ctx.MakeError("response_body_read", fmt.Sprintf(
		"response: body could not be read (HTTP %d, content-type %s)", response.Status, mtype))
	failed.Cause = err
	return failed
}

const defaultMaxBuffer = 16777216

// MaxBuffer is the most of a body that is held in memory.
func MaxBuffer(ctx *Context) int64 {
	return NumericOption(Option(ctx, OPTION["limit.buffer"]),
		NumericOption(OptionWalk(OPTSPEC, OptionPath("limit.buffer")),
			defaultMaxBuffer, 0), 0)
}

func tooLarge(ctx *Context, code string, max int64, declared int64) error {
	what := "is longer than"
	if 0 <= declared {
		what = "of " + strconv.FormatInt(declared, 10) + " bytes exceeds"
	}
	return ctx.MakeError(code, fmt.Sprintf("response: body %s %s (%d bytes)", what,
		OptionPath("limit.buffer"), max))
}

// ReadBounded is the whole body, refused past the bound: by its declared
// length before a byte is read, else by the count as it arrives. A file is
// held to its declared length as well, and a failed read of it is the SDK's.
func ReadBounded(ctx *Context, response *Response, max int64, code string,
	file bool) ([]byte, error) {
	var body any = response.Body
	if nil != response.Stream {
		body = response.Stream
	}
	length, declared, fits := HeaderInteger(response.Headers, "content-length")
	if !fits || (declared && max < length) {
		LetGo(body, nil)
		if !fits {
			length = -1
		}
		return nil, tooLarge(ctx, code, max, length)
	}

	var data []byte
	switch b := body.(type) {
	case nil:
		data = []byte{}
	case []byte:
		data = b
	case string:
		data = []byte(b)
	case io.Reader:
		defer LetGo(b, nil)
		var out bytes.Buffer
		buf := make([]byte, 65536)
		for {
			n, err := b.Read(buf)
			out.Write(buf[:n])
			if max < int64(out.Len()) {
				return nil, tooLarge(ctx, code, max, -1)
			}
			if file {
				if over := LengthFailure(ctx, int64(out.Len()), length, declared, false); nil != over {
					return nil, over
				}
			}
			if io.EOF == err {
				break
			}
			if nil != err {
				if file {
					return nil, BodyFailure(ctx, err, int64(out.Len()), length, declared)
				}
				return nil, err
			}
		}
		data = out.Bytes()
	default:
		data = ToBytes(b)
	}

	if max < int64(len(data)) {
		return nil, tooLarge(ctx, code, max, -1)
	}
	if file {
		if over := LengthFailure(ctx, int64(len(data)), length, declared, true); nil != over {
			return nil, over
		}
	}
	return data, nil
}

const previewLength = 160

var spaceRun = regexp.MustCompile(`\s+`)

// UnreadableBody describes a body that is not JSON. An HTTP failure keeps its
// own error, with the response described; otherwise the code tells a wrong
// content type from malformed JSON.
func UnreadableBody(ctx *Context, status int, headers any, text any, sent any, failed error) error {
	ctype := HeaderValue(headers, "content-type")
	agent, _ := ctx.Utility.Clean(ctx, HeaderValue(sent, "user-agent")).(string)
	if agent == "" {
		agent = "transport default"
	}
	shown := ctype
	if shown == "" {
		shown = "none"
	}
	detail := fmt.Sprintf("HTTP %d, content-type %s, user-agent %s", status, shown, agent)
	// Only text is quoted: bytes are a file's.
	if text != nil && !IsBinaryResponse(ctx.Point, ctype) {
		detail += ", body: " + bodyPreview(ctx, text)
	}

	if failed != nil {
		if pe, ok := failed.(*ProjectNameError); ok {
			pe.Msg += " (" + detail + ")"
			return pe
		}
		return fmt.Errorf("%s (%s)", failed.Error(), detail)
	}

	if ctype == "" || strings.Contains(strings.ToLower(ctype), "json") {
		return ctx.MakeError("response_json_invalid", "response: body is not valid JSON ("+detail+")")
	}
	return ctx.MakeError("response_content_type",
		"response: expected JSON, got "+ctype+" ("+detail+")")
}

var textMedia = regexp.MustCompile(`json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql`)

// A response whose body is bytes: by the model, or by the type it declares.
// Text is no declared type, text/*, or a structured text format.
func IsBinaryResponse(point map[string]any, ctype string) bool {
	if response, ok := point["response"].(map[string]any); ok && true == response["binary"] {
		return true
	}
	media := strings.ToLower(strings.TrimSpace(strings.SplitN(ctype, ";", 2)[0]))
	return media != "" && !strings.HasPrefix(media, "text/") && !textMedia.MatchString(media)
}

// HasBody tells whether an answer has a body to read. A nil one is no content;
// one left out is read by the answer's json, unless its status or its length
// says none.
func HasBody(res map[string]any) bool {
	if body, named := res["body"]; named {
		return nil != body
	}
	status := ToInt(res["status"])
	return 204 != status && 304 != status && "0" != HeaderValue(res["headers"], "content-length")
}

func HeaderValue(headers any, name string) string {
	hm, ok := headers.(map[string]any)
	if !ok {
		return ""
	}
	for key, val := range hm {
		if strings.EqualFold(key, name) {
			return fmt.Sprint(val)
		}
	}
	return ""
}

// Cleaned whole: a secret the bound would split could leave its prefix.
func bodyPreview(ctx *Context, text any) string {
	flat := strings.TrimSpace(spaceRun.ReplaceAllString(fmt.Sprint(text), " "))
	if cleaned, ok := ctx.Utility.Clean(ctx, flat).(string); ok {
		flat = cleaned
	}
	runes := []rune(flat)
	if len(runes) > previewLength {
		return string(runes[:previewLength]) + "..."
	}
	return flat
}
