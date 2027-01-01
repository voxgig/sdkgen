package utility

import (
	"context"
	"encoding/json"
	"io"
	"maps"
	"math"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"GOMODULE/core"
)

// A file transfer is bounded by connect and idle time, never by a deadline on
// the whole exchange.
const transferConnect = 10000
const transferIdle = 30000

var loopbackHosts = []string{"127.0.0.1", "[::1]", "::1", "localhost"}

// The shortest text in a URL's query that is taken for a secret by its length.
const secretLength = 16
const statedLength = 8

var plainNumber = regexp.MustCompile(`^\d+(\.\d+)?$`)

var mediaType = regexp.MustCompile(`^(application|audio|font|image|message|model|multipart|text|video)/`)

// The transfer record a request carries: the fetch definition's mark, else
// the call's own.
func transferOf(ctx *core.Context, fetchdef map[string]any) *core.Transfer {
	return core.RequestTransfer(ctx, fetchdef)
}

// The binary feature's options as the client was given them: the rule holds
// whether or not the feature is active.
func binaryOptions(ctx *core.Context) map[string]any {
	return core.FeatureOptions(ctx, "binary")
}

// Zero switches a limit off.
func TransferLimits(ctx *core.Context) (int, int) {
	opts := binaryOptions(ctx)
	return int(core.NumericOption(opts["connect"], transferConnect, 0)),
		int(core.NumericOption(opts["idle"], transferIdle, 0))
}

func transferHosts(ctx *core.Context) []string {
	out := []string{}
	hosts, _ := binaryOptions(ctx)["hosts"].([]any)
	for _, h := range hosts {
		if s, ok := h.(string); ok && "" != strings.TrimSpace(s) {
			out = append(out, strings.ToLower(strings.TrimSpace(s)))
		}
	}
	return out
}

func isUpload(transfer *core.Transfer, fetchdef map[string]any) bool {
	return (nil != transfer && "write" == transfer.Direction) || nil != fetchdef["body"]
}

// CapabilityForms is what a capability URL holds that is a secret: the whole
// of it, its query, and each value there that may be one.
func CapabilityForms(ctx *core.Context, to *url.URL) []string {
	if "" == to.RawQuery {
		return []string{to.String(), to.Host + to.EscapedPath()}
	}
	forms := []string{to.String(), to.Host + to.EscapedPath() + "?" + to.RawQuery, to.RawQuery}
	for _, pair := range strings.Split(to.RawQuery, "&") {
		name, value, _ := strings.Cut(pair, "=")
		if value = queryText(value); secretValue(ctx, queryText(name), value, secretLength) {
			forms = append(forms, value)
		}
	}
	return forms
}

// url.Query drops a pair that holds a `;` or an escape that is none.
func queryText(text string) string {
	if out, err := url.QueryUnescape(text); nil == err {
		return out
	}
	return text
}

// RegisterCapability makes a capability URL on another origin a secret of this
// call from the moment it is seen.
func RegisterCapability(ctx *core.Context, to *url.URL) {
	if nil == ctx || nil == ctx.Utility || nil == ctx.Utility.CleanAddCall {
		return
	}
	for _, form := range CapabilityForms(ctx, to) {
		ctx.Utility.CleanAddCall(ctx, form)
	}
}

// RegisterStated makes what a link states as a header or a form field a secret
// of its call too, but for a media type, a short word, or a number whose name
// does not say so.
func RegisterStated(ctx *core.Context, stated map[string]any) {
	if nil == ctx || nil == ctx.Utility || nil == ctx.Utility.CleanAddCall {
		return
	}
	for name, given := range stated {
		value := core.WireText(given)
		held := slices.DeleteFunc(strings.Fields(value), func(part string) bool {
			length := statedLength
			if plainNumber.MatchString(part) {
				length = math.MaxInt
			}
			return !secretValue(ctx, name, part, length)
		})
		if 0 < len(held) {
			for _, form := range append([]string{value}, held...) {
				ctx.Utility.CleanAddCall(ctx, form)
			}
		}
	}
}

// By its name, or as text too long for a word. A signed URL states plain values
// too, such as `host` and `3600`, which a mask would hide wherever they occur.
func secretValue(ctx *core.Context, name string, value string, length int) bool {
	return (nil != ctx.Utility.CleanSecret && ctx.Utility.CleanSecret(ctx, name, "")) ||
		(length <= utf8.RuneCountInString(value) && strings.IndexFunc(value, unicode.IsSpace) < 0 &&
			!mediaType.MatchString(value))
}

// RegisterLocation takes a Location that an answer gives on another origin than
// the request's: it names a resource there, such as an upload session, and is a
// capability from the moment the answer arrives.
func RegisterLocation(ctx *core.Context, requested string, fetched any) {
	res, ok := fetched.(map[string]any)
	if !ok {
		return
	}
	location := core.HeaderValue(res["headers"], "location")
	if "" == location {
		return
	}
	from, err := url.Parse(requested)
	if nil != err {
		return
	}
	to, err := from.Parse(location)
	if nil != err {
		return
	}
	if originOf(to) != originOf(from) {
		RegisterCapability(ctx, to)
	}
}

func isLoopback(u *url.URL) bool {
	host := strings.ToLower(u.Hostname())
	for _, lb := range loopbackHosts {
		if host == lb {
			return true
		}
	}
	return false
}

func hostListed(ctx *core.Context, to *url.URL) bool {
	hosts := transferHosts(ctx)
	return slices.Contains(hosts, strings.ToLower(to.Hostname())) ||
		slices.Contains(hosts, strings.ToLower(to.Host))
}

// Why a file transfer may not go from one URL to another by its scheme, or "".
func schemeRefusal(from *url.URL, to *url.URL) string {
	if "http" != to.Scheme && "https" != to.Scheme {
		return "it leaves http and https"
	}
	if nil != from && "https" == from.Scheme && "http" == to.Scheme {
		return "it leaves https for http"
	}
	return ""
}

// Why a file transfer may not reach a URL on another origin, or "".
func hostRefusal(ctx *core.Context, from *url.URL, to *url.URL) string {
	listed := hostListed(ctx, to)
	if 0 < len(transferHosts(ctx)) && !listed {
		return "its host is not one the binary feature's hosts option names"
	}
	if "http" == to.Scheme && !listed && !(nil != from && isLoopback(from) && isLoopback(to)) {
		return "another origin is reached only over https"
	}
	return ""
}

// Why a file transfer may not take a redirect hop, or "".
func hopRefusal(ctx *core.Context, transfer *core.Transfer, fetchdef map[string]any,
	from *url.URL, to *url.URL) string {
	scheme := schemeRefusal(from, to)
	if "" != scheme || originOf(from) == originOf(to) {
		return scheme
	}
	if isUpload(transfer, fetchdef) && !hostListed(ctx, to) {
		return "an upload never follows a redirect to another origin"
	}
	return hostRefusal(ctx, from, to)
}

// LinkRefusal is why a file transfer may not go to the URL a link states, or
// "". `from` is the request that answered the link, nil where its URL cannot be
// read. An upload may go to another origin: the API's own answer names it.
func LinkRefusal(ctx *core.Context, from *url.URL, to *url.URL) string {
	if scheme := schemeRefusal(from, to); "" != scheme {
		return scheme
	}
	if nil != to.User {
		return "it holds a user name or a password"
	}
	if nil != from && originOf(from) == originOf(to) {
		return ""
	}
	return hostRefusal(ctx, from, to)
}

// SameMatch says whether a token's match is the call's. The token that an error
// carries is a cleaned copy, its match too.
func SameMatch(ctx *core.Context, held any, match map[string]any) bool {
	if nil == match {
		match = map[string]any{}
	}
	text := matchText(held)
	return text == matchText(match) || text == matchText(ctx.Utility.Clean(ctx, match))
}

func matchText(value any) string {
	if nil == value {
		return "{}"
	}
	raw, _ := json.Marshal(value)
	return string(raw)
}

func redirectRefused(ctx *core.Context, status int, why string) error {
	return ctx.MakeError("binary_redirect_refused", "The file transfer was answered by a redirect ("+
		strconv.Itoa(status)+") that it does not follow: "+why+".")
}

func timeoutError(ctx *core.Context, kind string, ms int) error {
	what := "moved no byte within its idle timeout"
	if "connect" == kind {
		what = "did not start within its connect timeout"
	}
	err := ctx.MakeError("timeout", "File transfer "+what+" of "+strconv.Itoa(ms)+"ms")
	err.Timeout = map[string]any{"kind": kind, "ms": ms}
	return err
}

// The connect and idle limits of one exchange. Go's dialer could time the
// connection alone; this ends "connect" at the first byte moved either way,
// as every target can, so the limits read the same everywhere.
type transferTimer struct {
	mu      sync.Mutex
	ctx     *core.Context
	connect int
	idle    int
	timer   *time.Timer
	expired error
	lapse   chan struct{}
	cancel  context.CancelFunc
}

func (t *transferTimer) arm(kind string) {
	ms := t.idle
	if "connect" == kind {
		ms = t.connect
	}
	t.armFor(kind, ms, time.Duration(ms)*time.Millisecond)
}

const bodyPiece = 65536

// Where nothing tells how far a body held in memory has got, its answer has
// the time that its bytes may take.
func (t *transferTimer) armUnseen(bytes int) {
	wait := math.Min((float64(t.idle)*math.Ceil(float64(bytes)/bodyPiece)+float64(t.connect))*1e6, 1<<62)
	t.armFor("idle", t.idle, time.Duration(wait))
}

func (t *transferTimer) armFor(kind string, ms int, wait time.Duration) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if nil != t.timer {
		t.timer.Stop()
	}
	if nil != t.expired || nil == t.ctx || ms <= 0 {
		return
	}
	t.timer = time.AfterFunc(wait, func() {
		t.mu.Lock()
		if nil == t.expired && nil != t.ctx {
			t.expired = timeoutError(t.ctx, kind, ms)
			close(t.lapse)
		}
		t.mu.Unlock()
		t.cancel()
	})
}

func (t *transferTimer) moved() {
	t.arm("idle")
}

func (t *transferTimer) stopped() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.expired
}

// No limit runs while nothing waits on the network.
func (t *transferTimer) pause() {
	t.mu.Lock()
	if nil != t.timer {
		t.timer.Stop()
	}
	t.mu.Unlock()
}

// A stopped timer can stay in the runtime's heap until it was due, so the
// timer lets go of the call.
func (t *transferTimer) settle() {
	t.mu.Lock()
	if nil != t.timer {
		t.timer.Stop()
	}
	t.ctx = nil
	t.mu.Unlock()
}

// Each chunk that passes is a byte moved; once a limit has expired, no read
// is taken again. A response body is timed only while a read of it waits on
// the network, never while its reader has not asked for more.
type tickingReader struct {
	inner   io.Reader
	timer   *transferTimer
	done    func()
	waiting bool
}

func (r *tickingReader) Read(buf []byte) (int, error) {
	if err := r.timer.stopped(); nil != err {
		return 0, err
	}
	if r.waiting {
		r.timer.arm("idle")
	}
	n, err := r.inner.Read(buf)
	if r.waiting {
		r.timer.pause()
	}
	if expired := r.timer.stopped(); nil != expired {
		r.finish()
		return 0, expired
	}
	if 0 < n && !r.waiting {
		r.timer.moved()
	}
	if nil != err {
		r.finish()
	}
	return n, err
}

func (r *tickingReader) finish() {
	if nil != r.done {
		r.done()
		r.done = nil
	}
}

func (r *tickingReader) Close() error {
	r.finish()
	if closer, ok := r.inner.(io.Closer); ok {
		return closer.Close()
	}
	return nil
}

// BodySpent is the error of a request that failed and cannot go again, with
// its failure as the cause.
func BodySpent(ctx *core.Context, res any, err error, again string) error {
	if nil == err {
		answer, _ := res.(map[string]any)
		err = failedStatus(core.ToInt(answer["status"]))
	}
	spent := ctx.MakeError("binary_source_spent", "The request failed ("+err.Error()+
		") and is not "+again+": its body is a stream, which cannot be sent again.")
	spent.Cause = err
	return spent
}

// A failure that was an answer, not an error.
type failedStatus int

func (f failedStatus) Error() string {
	return "status " + strconv.Itoa(int(f))
}

func (f failedStatus) Status() int {
	return int(f)
}

// A request that states no bytes is whole with its headers, so what its body
// gives is read before they go.
func checkEmpty(def map[string]any) error {
	body, streamed := def["body"].(io.Reader)
	headers, _ := def["headers"].(map[string]any)
	if !streamed || "0" != headers["content-length"] {
		return nil
	}
	signal, _ := def["signal"].(context.Context)
	return core.ReadOut(signal, body)
}

// Runs one exchange of a file transfer under its connect and idle limits:
// connect until the first byte moves either way (request body sent or
// response headers read), then idle between bytes sent and while a read of
// the response body waits on the network. A transport that `tells` of each
// piece of a body held in memory finds the clock under `timed`.
func timedTransfer(ctx *core.Context, fetchdef map[string]any, tells bool,
	send func(ctx *core.Context, def map[string]any) (any, error)) (any, error) {
	connect, idle := TransferLimits(ctx)
	if nil != fetchdef["timed"] || (connect <= 0 && idle <= 0) {
		return send(ctx, fetchdef)
	}

	parent := context.Background()
	if given, ok := fetchdef["signal"].(context.Context); ok && nil != given {
		parent = given
	} else if nil != ctx.Ctrl && nil != ctx.Ctrl.Signal {
		parent = ctx.Ctrl.Signal
	}
	cctx, cancel := context.WithCancel(parent)
	t := &transferTimer{ctx: ctx, connect: connect, idle: idle, lapse: make(chan struct{}), cancel: cancel}
	release := func() {
		t.settle()
		cancel()
	}

	def := map[string]any{}
	for k, v := range fetchdef {
		def[k] = v
	}
	def["signal"] = cctx
	def["timed"] = true
	unseen := 0
	switch body := def["body"].(type) {
	case io.Reader:
		def["body"] = &tickingReader{inner: body, timer: t}
	case []byte:
		unseen = len(body)
	case string:
		unseen = len(body)
	}
	if tells {
		def["timed"], unseen = t, 0
	}
	if reopen, ok := fetchdef["reopen"].(func() io.Reader); ok {
		def["reopen"] = func() io.Reader { return &tickingReader{inner: reopen(), timer: t} }
	}

	// Past a limit the exchange can go on beside its call, so what it writes
	// there is its own until the call takes its answer.
	own := *ctx
	own.Out, own.Links = maps.Clone(ctx.Out), CallLinks(ctx)

	type landed struct {
		res any
		err error
	}
	out := make(chan landed, 1)
	// An answer that lands once the limit has lapsed is let go.
	var mu sync.Mutex
	gone := false
	if 0 < unseen {
		t.armUnseen(unseen)
	} else {
		t.arm("connect")
	}
	go func() {
		res, err := send(&own, def)
		mu.Lock()
		defer mu.Unlock()
		if gone {
			CancelBody(res)
			return
		}
		out <- landed{res, err}
	}()

	var got landed
	select {
	case got = <-out:
	case <-t.lapse:
		release()
		mu.Lock()
		gone = true
		select {
		case late := <-out:
			CancelBody(late.res)
		default:
		}
		mu.Unlock()
		return nil, t.stopped()
	}
	if expired := t.stopped(); nil != expired {
		release()
		CancelBody(got.res)
		return nil, expired
	}
	if nil != ctx.Out {
		maps.Copy(ctx.Out, own.Out)
	}
	if nil != got.err {
		release()
		return got.res, got.err
	}
	t.pause()

	res, ok := got.res.(map[string]any)
	if !ok {
		release()
		return got.res, nil
	}
	stream, _ := res["stream"].(io.Reader)
	if nil == stream {
		stream, _ = res["body"].(io.Reader)
	}
	if nil == stream {
		release()
		return res, nil
	}
	wrapped := &tickingReader{inner: stream, timer: t, done: release, waiting: true}
	answer := map[string]any{}
	for k, v := range res {
		answer[k] = v
	}
	if _, has := res["stream"].(io.Reader); has {
		answer["stream"] = wrapped
	}
	if _, has := res["body"].(io.Reader); has {
		answer["body"] = wrapped
	}
	return answer, nil
}
