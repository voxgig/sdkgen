package binary

import (
	"context"
	"errors"
	"maps"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

// A number this large is a time, in milliseconds or seconds: a smaller one is
// how long the link lasts.
const (
	epochMs = 1e12
	epochS  = 1e9
)

// The last time that a date holds in every target, in milliseconds.
const lastTime = 8.64e15

var plainNumber = regexp.MustCompile(`^\d+(\.\d+)?$`)

var dayThenTime = regexp.MustCompile(`^(\d{4}-\d\d-\d\d) `)

// A time without an offset reads as UTC.
var timeForms = []string{
	"2006-01-02T15:04:05Z07:00", "2006-01-02T15:04:05Z0700", "2006-01-02T15:04:05Z07",
	"2006-01-02T15:04:05", "2006-01-02T15:04Z07:00", "2006-01-02T15:04", "2006-01-02",
	time.RFC1123Z, "Mon, 02 Jan 2006 15:04:05 UTC",
}

var braces = strings.NewReplacer("{", "%7B", "}", "%7D")

type linkEnd struct {
	at      time.Time
	lasting bool
}

// What a request needs of the link that it goes to. Its fact is what the model
// says of it: where in an answer each of its parts stands.
type linkAt struct {
	url *url.URL
	// The request that answered it, where there was one.
	from    *url.URL
	fact    map[string]any
	headers map[string]any
	form    *linkForm
}

func headerTexts(given any) map[string]any {
	out, names := map[string]any{}, core.NameMap(given)
	for _, name := range vs.KeysOf(names) {
		if value := names[name]; nil != value {
			out[strings.ToLower(name)] = core.WireText(value)
		}
	}
	return out
}

func parsed(text string) *url.URL {
	made, err := url.Parse(strings.TrimSpace(text))
	if nil != err || "" == made.Scheme || "" == made.Host {
		return nil
	}
	return made
}

// When a link ends: at a time, one without an offset taken as UTC, or after
// a number of seconds from now. Nil where the text is neither, or is a time
// that no date holds.
func endOf(stated any) *linkEnd {
	if nil == stated {
		return nil
	}
	if at, ok := stated.(time.Time); ok {
		return &linkEnd{at: at}
	}
	text := strings.TrimSpace(core.WireText(stated))
	if plainNumber.MatchString(text) {
		count, _ := strconv.ParseFloat(text, 64)
		if count < epochS {
			return &linkEnd{at: time.Now().Add(time.Duration(count * float64(time.Second))), lasting: true}
		}
		if count < epochMs {
			count *= 1000
		}
		if lastTime < count {
			return nil
		}
		return &linkEnd{at: time.UnixMilli(int64(count))}
	}
	text = dayThenTime.ReplaceAllString(text, "${1}T")
	for _, form := range timeForms {
		if at, err := time.Parse(form, text); nil == err {
			return &linkEnd{at: at}
		}
	}
	if at, err := http.ParseTime(text); nil == err {
		return &linkEnd{at: at}
	}
	return nil
}

func keyHeader(ctx *core.Context) string {
	if name, _ := core.FeatureOption(ctx, "idempotency", "header").(string); "" != name {
		return name
	}
	return "Idempotency-Key"
}

// What must hold before a request goes to a link's URL. `unfit` is what the
// call itself has against the link.
func admit(ctx *core.Context, link *linkAt, method string, unfit string) error {
	utility.RegisterCapability(ctx, link.url)
	utility.RegisterStated(ctx, link.headers)
	if nil != link.form {
		utility.RegisterStated(ctx, link.form.fields)
	}

	why := utility.LinkRefusal(ctx, link.from, link.url)
	if "" == why {
		why = unfit
	}
	if "" != why {
		return linkRefused(ctx, why)
	}
	allowed := core.Option(ctx, core.DERIVED.AllowMethod)
	// A HEAD asks for less than the GET does.
	if !core.Allows(allowed, method) && !("HEAD" == method && core.Allows(allowed, "GET")) {
		return ctx.MakeError("spec_method_allow", "Method \""+method+"\" not allowed by SDK option "+
			core.OptionPath("allow.method")+" value: \""+
			core.AllowText(core.Option(ctx, core.OPTION["allow.method"]))+"\"")
	}

	if signal := ctx.Ctrl.Signal; nil != signal && nil != signal.Err() {
		return context.Cause(signal)
	}
	return nil
}

func linkRefused(ctx *core.Context, why string) error {
	return ctx.MakeError("binary_link_refused", "The file transfer does not use its link: "+why+".")
}

// Sends the request as Direct() would to one of the API's origins, and bare to
// any other. `record` is this request's alone.
func ask(ctx *core.Context, link *linkAt, record *core.Transfer, sent map[string]any) (any, error) {
	given := maps.Clone(sent)
	given["transfer"] = record
	if utility.ApiOrigin(ctx, link.url.String(), link.fact) {
		return own(ctx, link.url, record, given)
	}
	ctx.Transfer.SetLeg(record)
	return utility.BareRequest(ctx, link.url.String(), given)
}

func own(ctx *core.Context, at *url.URL, record *core.Transfer, given map[string]any) (any, error) {
	util := ctx.Utility
	stated, _ := given["headers"].(map[string]any)
	path := at.EscapedPath()
	if "" != at.RawQuery {
		path += "?" + braces.Replace(at.RawQuery)
	}
	made := util.MakeContext(map[string]any{
		"opname": "direct",
		"ctrl":   map[string]any{"headers": ctx.Ctrl.Headers, "signal": ctx.Ctrl.Signal},
	}, ctx.Client.GetRootCtx())
	made.Out["direct"] = map[string]any{"path": path, "headers": stated}
	headers := util.PrepareHeaders(made)
	core.DropHeaders(headers, strings.ToLower(keyHeader(ctx)))
	if "read" == record.Direction && "" == headerValue(headers, "accept") {
		headers["accept"] = ctx.Transfer.Media
	}
	made.Spec = core.NewSpec(map[string]any{
		"base": originOf(at), "path": path, "method": given["method"], "params": map[string]any{},
		"query": map[string]any{}, "headers": headers, "step": "start",
	})
	made.Spec.Followed = true
	if _, err := util.PrepareAuth(made); nil != err {
		return nil, err
	}
	def, err := util.MakeFetchDef(made)
	if nil != err {
		return nil, err
	}
	all := map[string]any{}
	maps.Copy(all, core.ToMapAny(def["headers"]))
	core.DropHeaders(all, vs.KeysOf(stated)...)
	maps.Copy(all, stated)
	record.Names = utility.OwnNames(made)
	ctx.Transfer.SetLeg(record)
	maps.Copy(def, given)
	def["headers"] = all
	to, _ := def["url"].(string)
	return util.Fetcher(ctx, to, def)
}

func answered(ctx *core.Context, fetched any, err error) (map[string]any, error) {
	if nil != err {
		// A transport may return an answer beside its error.
		utility.CancelBody(fetched)
		return nil, err
	}
	answer, ok := fetched.(map[string]any)
	if nil == fetched || (ok && nil == answer) {
		return nil, ctx.MakeError("request_no_response", "response: undefined")
	}
	if !ok {
		return nil, ctx.MakeError("request_invalid_response", "response: invalid type")
	}
	return answer, nil
}

// The call's result takes an answer without its body, which is the far end's.
func noted(ctx *core.Context, link *linkAt, answer map[string]any) {
	utility.RegisterLocation(ctx, link.url.String(), answer)
	ctx.Response = core.NewResponse(map[string]any{
		"status": answer["status"], "statusText": answer["statusText"], "headers": answer["headers"],
	})
	ctx.Result.Status, ctx.Result.StatusText = ctx.Response.Status, ctx.Response.StatusText
}

// The error for a far end's refusal, with its status and the start of its text.
func failed(ctx *core.Context, answer map[string]any, what string, code string) error {
	response := core.NewResponse(answer)
	err := ctx.MakeError(code, what+" ("+utility.AnswerDetail(ctx, response)+").")
	err.Status = response.Status
	return err
}

func directAllowed(root *core.Context) error {
	if core.Allows(core.Option(root, core.DERIVED.AllowOp), "direct") {
		return nil
	}
	return errors.New("ProjectNameSDK: direct: operation not allowed by SDK option " +
		core.OptionPath("allow.op") + " value: \"" +
		core.AllowText(core.Option(root, core.OPTION["allow.op"])) + "\"")
}

// Runs a call that is no operation, so that has no hooks, and gives its
// failure as Direct() does. An error is copied: a transport may share one.
func hookless(root *core.Context, ctrl map[string]any, transfer *core.Transfer,
	run func(ctx *core.Context) error) error {
	ctx := root.Utility.MakeContext(map[string]any{"opname": "direct", "ctrl": ctrl}, root)
	ctx.Result = core.NewResult(map[string]any{})
	transfer.Via = "link"
	err := utility.AbortError(ctx, run(ctx))
	if nil == err {
		ctx.Result.Ok = true
		return nil
	}
	failure := *core.NewProjectNameError("", err.Error(), ctx)
	if coded, ok := err.(*core.ProjectNameError); ok {
		failure = *coded
	} else {
		failure.Cause = utility.CauseOf(ctx, err)
	}
	if prefix := "ProjectNameSDK: direct: "; !strings.HasPrefix(failure.Msg, prefix) {
		failure.Msg = prefix + failure.Msg
	}
	failure.Status = ctx.Result.Status
	ctx.Ctrl.Err = ctx.Utility.Clean(ctx, &failure).(error)
	if nil != ctx.Ctrl.Throw && !*ctx.Ctrl.Throw {
		return nil
	}
	return ctx.Ctrl.Err
}

// The text of a URL as a JavaScript client reads it. Go's parser keeps a query
// as it came, and would write a path anew for one character that it may not hold.
func urlText(given string) string {
	var out strings.Builder
	raw, query := " \"<>`{}|^", false
	for _, b := range []byte(strings.TrimSpace(given)) {
		switch {
		case '\t' == b || '\n' == b || '\r' == b:
		case '?' == b && !query:
			raw, query = " \"<>'", true
			out.WriteByte(b)
		case '\\' == b && !query:
			out.WriteByte('/')
		case b < ' ' || 0x7f <= b || 0 <= strings.IndexByte(raw, b):
			out.WriteString("%" + strings.ToUpper(strconv.FormatInt(0x100|int64(b), 16)[1:]))
		default:
			out.WriteByte(b)
		}
	}
	return out.String()
}

func urlOf(ctx *core.Context, given any, base *url.URL) (*url.URL, error) {
	at, err := url.Parse(urlText(core.WireText(given)))
	if nil == err && nil != base {
		at = base.ResolveReference(at)
	}
	web := nil == err && slices.Contains([]string{"http", "https"}, at.Scheme)
	if nil != err || "" == at.Scheme || (web && "" == at.Hostname()) {
		return nil, linkRefused(ctx, "it is not a URL")
	}
	if web {
		_, at.Host, _ = strings.Cut(originOf(at), "://")
		if "" == at.Path {
			at.Path = "/"
		}
	}
	return at, nil
}
