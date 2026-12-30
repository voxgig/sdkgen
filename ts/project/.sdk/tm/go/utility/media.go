package utility

import (
	"bytes"
	"io"
	"strconv"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.

// The data key of a raw request body; like `$action`, never an argument name.
const rawBodyKey = "$body"

const byteOrderMark = "\uFEFF"

// JSONBytes is a body as the JSON parser takes it.
func JSONBytes(body []byte) []byte {
	return bytes.TrimPrefix(body, []byte(byteOrderMark))
}

func IsJSONMedia(media string) bool {
	m := strings.ToLower(strings.TrimSpace(strings.SplitN(media, ";", 2)[0]))
	return "application/json" == m || "text/json" == m || strings.HasSuffix(m, "+json")
}

// Every response type a point declares, in model order.
func declaredMedia(point map[string]any) []string {
	res := vs.GetProp(point, "response")
	types := []string{}
	if media, ok := vs.GetProp(res, "media").(string); ok && "" != media {
		types = append(types, media)
	}
	if alts, ok := vs.GetProp(res, "alternatives").([]any); ok {
		for _, alt := range alts {
			if m, ok := vs.GetProp(alt, "media").(string); ok && "" != m {
				types = append(types, m)
			}
		}
	}
	return types
}

// The declared type a call names with ctrl.accept, in its declared spelling.
func chosenMedia(point map[string]any, accept string) string {
	want := strings.ToLower(strings.TrimSpace(accept))
	for _, media := range declaredMedia(point) {
		if want == strings.ToLower(media) {
			return media
		}
	}
	return ""
}

// The declared JSON type alone, else every declared type in model order; "" without a body.
func acceptOf(point map[string]any) string {
	res := vs.GetProp(point, "response")
	media, _ := vs.GetProp(res, "media").(string)
	if "" == media {
		return ""
	}
	if "json" == vs.GetProp(res, "kind") {
		return media
	}
	types := []string{media}
	if alts, ok := vs.GetProp(res, "alternatives").([]any); ok {
		for _, alt := range alts {
			if m, ok := vs.GetProp(alt, "media").(string); ok && "" != m {
				types = append(types, m)
			}
		}
	}
	return strings.Join(types, ", ")
}

func isRawRequest(point map[string]any) bool {
	return "raw" == vs.GetPath(point, []any{"body", "kind"})
}

func isJSONRequest(point map[string]any) bool {
	return "json" == vs.GetPath(point, []any{"body", "kind"})
}

// Where the point declares no JSON body, one that JSON has no form for is the
// transport's to send, but not a file source.
func requestBody(point map[string]any, body any) (any, error) {
	if core.IsBytes(body) || core.IsStream(body) {
		return body, nil
	}
	declared := isJSONRequest(point)
	text, err := core.BodyText(body, declared)
	if none, ok := err.(*core.NoJSONForm); ok && !declared && 0 == len(none.At) {
		if _, source := core.AsAnySource(body); !source {
			return body, nil
		}
	}
	return text, err
}

func hasHeader(headers map[string]any, name string) bool {
	for key := range headers {
		if name == strings.ToLower(key) {
			return true
		}
	}
	return false
}

// A caller's accept wins. A declared request type replaces each JSON
// content-type, the SDK default, and leaves any other the caller set.
func mediaHeaders(point map[string]any, headers map[string]any) map[string]any {
	if accept := acceptOf(point); "" != accept && !hasHeader(headers, "accept") {
		headers["accept"] = accept
	}

	body := vs.GetProp(point, "body")
	kind, _ := vs.GetProp(body, "kind").(string)
	media, _ := vs.GetProp(body, "media").(string)
	if ("raw" == kind || "json" == kind) && "" != media {
		for key, val := range headers {
			if sv, ok := val.(string); ok && "content-type" == strings.ToLower(key) && IsJSONMedia(sv) {
				delete(headers, key)
			}
		}
		if !hasHeader(headers, "content-type") {
			headers["content-type"] = media
		}
	}

	return headers
}

// Bytes, a source's bytes, a reader or a string, sent as they are. A reader
// is read once, before the first attempt, so a retry sends the same bytes.
func rawBody(ctx *core.Context, sources map[string]any) any {
	if nil == sources {
		return nil
	}
	body := sources[rawBodyKey]
	if src, ok := core.AsSource(body); ok {
		return src.Data
	}
	if r, ok := body.(io.Reader); ok {
		return readWithin(ctx, r)
	}
	return body
}

// A caller's bare reader is read into memory before it is sent, within
// maxBuffer: past it the read stops and the reader is closed, before any
// request. A source the binary feature streams is never read here.
func readWithin(ctx *core.Context, r io.Reader) any {
	max := core.NumericOption(core.Option(ctx, core.OPTION["limit.buffer"]), 16777216, 0)
	data, err := io.ReadAll(io.LimitReader(r, max+1))
	if int64(len(data)) > max {
		if closer, ok := r.(io.Closer); ok {
			closer.Close()
		}
		return ctx.MakeError("binary_too_large", "A stream given as the body is read into memory "+
			"before it is sent, and this one is longer than "+core.OptionPath("limit.buffer")+" ("+
			strconv.FormatInt(max, 10)+" bytes): send it as client.Binary.Stream(...), which the "+
			"binary feature streams.")
	}
	if err != nil {
		return err
	}
	return data
}
