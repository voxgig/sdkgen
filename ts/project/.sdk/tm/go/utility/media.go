package utility

import (
	"bytes"
	"context"
	"io"
	"math"
	"strconv"
	"strings"
	"time"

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
		var signal context.Context
		if nil != ctx.Ctrl {
			signal = ctx.Ctrl.Signal
		}
		data, err := StreamBytes(ctx, r, signal)
		if nil != err {
			return AbortError(ctx, err)
		}
		return data
	}
	return body
}

// StreamBytes reads a caller's bare reader into memory before it is sent,
// within maxBuffer: past it the read stops and the reader is closed, before any
// request. Once the signal is cancelled it fails, however long the reader
// stalls. A source the binary feature streams is never read here.
func StreamBytes(ctx *core.Context, r io.Reader, signal context.Context) ([]byte, error) {
	max := core.NumericOption(core.Option(ctx, core.OPTION["limit.buffer"]), 16777216, 0)
	if nil == signal {
		signal = context.Background()
	}
	if nil != signal.Err() {
		return nil, context.Cause(signal)
	}

	var data []byte
	var err error
	read := make(chan struct{})
	go func() {
		defer close(read)
		data, err = io.ReadAll(io.LimitReader(r, max+1))
	}()
	select {
	case <-read:
	case <-signal.Done():
		core.LetGo(r, nil)
		return nil, context.Cause(signal)
	}

	if int64(len(data)) > max {
		core.LetGo(r, nil)
		return nil, ctx.MakeError("binary_too_large", "A stream given as the body is read into memory "+
			"before it is sent, and this one is longer than "+core.OptionPath("limit.buffer")+" ("+
			strconv.FormatInt(max, 10)+" bytes): send it as client.Binary.Stream(...), which the "+
			"binary feature streams.")
	}
	return data, err
}

// RetryAfterMs reads Retry-After by RFC 9110: delay-seconds or an
// IMF-fixdate; anything else is not a delay.
func RetryAfterMs(value string, now int64) (int, bool) {
	s := strings.Trim(value, " \t")
	if s != "" && strings.Trim(s, "0123456789") == "" {
		seconds := int64(0)
		for _, c := range s {
			if seconds < math.MaxInt32 {
				seconds = seconds*10 + int64(c-'0')
			}
		}
		if seconds > math.MaxInt32/1000 {
			return math.MaxInt32, true
		}
		return int(seconds * 1000), true
	}
	at, ok := imfFixdate(s)
	if !ok {
		return 0, false
	}
	if at <= now {
		return 0, true
	}
	if at-now > math.MaxInt32 {
		return math.MaxInt32, true
	}
	return int(at - now), true
}

// imfFixdate parses "Sun, 06 Nov 1994 08:49:37 GMT" to epoch ms.
func imfFixdate(s string) (int64, bool) {
	if len(s) != 29 || s[3:5] != ", " || s[7] != ' ' || s[11] != ' ' || s[16] != ' ' ||
		s[19] != ':' || s[22] != ':' || s[25:] != " GMT" ||
		!strings.Contains(" Mon Tue Wed Thu Fri Sat Sun ", " "+s[0:3]+" ") {
		return 0, false
	}
	month := strings.Index("JanFebMarAprMayJunJulAugSepOctNovDec", s[8:11])
	if month < 0 || month%3 != 0 {
		return 0, false
	}
	num := func(from, to int) int {
		n := 0
		for _, c := range s[from:to] {
			if c < '0' || c > '9' {
				return -1
			}
			n = n*10 + int(c-'0')
		}
		return n
	}
	day, year, hour, min, sec := num(5, 7), num(12, 16), num(17, 19), num(20, 22), num(23, 25)
	if day < 1 || day > 31 || year < 0 || hour < 0 || hour > 23 || min < 0 || min > 59 ||
		sec < 0 || sec > 60 {
		return 0, false
	}
	at := time.Date(year, time.Month(month/3+1), day, hour, min, sec, 0, time.UTC)
	return at.UnixMilli(), true
}
