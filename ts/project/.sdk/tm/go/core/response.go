package core

import (
	"fmt"
	"io"
	"reflect"
	"regexp"
	"strings"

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

// LetGo closes the readers of an answer no one reads; one reader held as both
// its stream and its body is closed once.
func LetGo(stream any, body any) {
	first, _ := stream.(io.Closer)
	if nil != first {
		first.Close()
	}
	second, _ := body.(io.Closer)
	if nil != second && !(nil != first && reflect.ValueOf(first).Comparable() && first == second) {
		second.Close()
	}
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
