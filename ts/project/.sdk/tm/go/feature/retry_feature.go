package feature

import (
	"errors"
	"io"
	"math"
	"math/rand"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type RetryFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any

	// Activity tracking (mirrors the ts client._retry record).
	mu       sync.Mutex
	Attempts int
	Retries  []map[string]any
}

func NewRetryFeature() *RetryFeature {
	return &RetryFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "retry",
			Active:  true,
		},
	}
}

func (f *RetryFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	if !f.Active {
		return
	}

	inner := ctx.Utility.Fetcher

	ctx.Utility.Fetcher = func(ctx2 *core.Context, url string, fetchdef map[string]any) (any, error) {
		return f.withRetry(ctx2, url, fetchdef, inner)
	}
}

func (f *RetryFeature) withRetry(ctx *core.Context, url string, fetchdef map[string]any,
	inner core.FetcherFunc) (any, error) {

	max := foptInt(f.options, "retries", 2)
	minDelay := foptInt(f.options, "minDelay", 50)
	maxDelay := foptInt(f.options, "maxDelay", 2000)
	factor := foptNum(f.options, "factor", 2)

	attempt := 0
	_, streamed := fetchdef["body"].(io.Reader)
	reopen, _ := fetchdef["reopen"].(func() io.Reader)
	def := fetchdef

	for {
		res, err := inner(ctx, url, def)
		signal := fsignal(def)

		// A stream body is sent again only from a fresh one, on a method that
		// may be repeated; nothing buffers it to make it re-sendable.
		if streamed && (signal == nil || signal.Err() == nil) && f.retryable(res, err) && attempt < max {
			if !retriableStream(ctx, fetchdef) {
				return res, err
			}
			if nil == reopen {
				utility.CancelBody(res)
				return nil, spentRetry(ctx, res, err)
			}
		}

		if (signal != nil && signal.Err() != nil) || !f.retryable(res, err) || attempt >= max {
			// Out of attempts (or not retryable): return the last
			// response/error as-is to preserve pipeline semantics.
			return res, err
		}

		wait := f.backoff(res, attempt, minDelay, maxDelay, factor)
		f.track(ctx, attempt+1, res, err, wait)
		utility.CancelBody(res)
		if werr := fwait(f.options, signal, wait); werr != nil {
			return nil, werr
		}
		attempt++
		if streamed {
			def = map[string]any{}
			for k, v := range fetchdef {
				def[k] = v
			}
			def["body"] = reopen()
		}
	}
}

func retriableStream(ctx *core.Context, fetchdef map[string]any) bool {
	method, _ := fetchdef["method"].(string)
	switch strings.ToUpper(method) {
	case "", "GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE":
		return true
	}
	name := "idempotency-key"
	if h, ok := core.FeatureOption(ctx, "idempotency", "header").(string); ok && "" != h {
		name = h
	}
	return "" != core.HeaderValue(fetchdef["headers"], name)
}

// The first retryable failure of a stream that cannot be sent again.
func spentRetry(ctx *core.Context, res any, err error) error {
	why := ""
	if nil != err {
		why = err.Error()
	} else if status, ok := fresStatus(res); ok {
		why = "status " + strconv.Itoa(status)
	}
	spent := ctx.MakeError("binary_source_spent", "The request failed ("+why+
		") and is not retried: its body is a stream, which cannot be sent again.")
	spent.Cause = err
	if nil == err {
		spent.Cause = &failedStatus{res: res}
	}
	return spent
}

// A failure that was an answer, not an error: its status, as the cause.
type failedStatus struct {
	res any
}

func (f *failedStatus) Error() string {
	status, _ := fresStatus(f.res)
	return "status " + strconv.Itoa(status)
}

func (f *failedStatus) Status() int {
	status, _ := fresStatus(f.res)
	return status
}

// The SDK's own refusals: another attempt would be refused the same way.
var retryRefusals = []string{
	"binary_redirect_refused", "binary_source_refused", "binary_source_spent",
	"fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_test_block", "fetch_tls",
	"hmac_body", "hmac_credential", "hmac_secret", "request_aborted", "request_body_encode",
}

func (f *RetryFeature) retryable(res any, err error) bool {
	var own *core.ProjectNameError
	if errors.As(err, &own) {
		return !slices.Contains(retryRefusals, own.Code)
	}
	if err != nil {
		return true
	}
	if res == nil {
		return true
	}
	status, ok := fresStatus(res)
	if !ok {
		return false
	}
	for _, s := range f.statuses() {
		switch n := s.(type) {
		case int:
			if n == status {
				return true
			}
		case int64:
			if int(n) == status {
				return true
			}
		case float64:
			if int(n) == status {
				return true
			}
		}
	}
	return false
}

// statuses is the option as given, of any slice type; only an absent or
// nil option takes the default, so an empty list retries no status.
func (f *RetryFeature) statuses() []any {
	raw, has := f.options["statuses"]
	if !has || raw == nil {
		return []any{408, 425, 429, 500, 502, 503, 504}
	}
	v := reflect.ValueOf(raw)
	if v.Kind() != reflect.Slice && v.Kind() != reflect.Array {
		return []any{408, 425, 429, 500, 502, 503, 504}
	}
	out := make([]any, v.Len())
	for i := range out {
		out[i] = v.Index(i).Interface()
	}
	return out
}

func (f *RetryFeature) backoff(res any, attempt int, minDelay int, maxDelay int, factor float64) int {
	// A server-provided Retry-After wins over the computed backoff.
	if ra, ok := f.retryAfter(res); ok {
		if ra > maxDelay {
			return maxDelay
		}
		return ra
	}
	base := float64(minDelay) * math.Pow(factor, float64(attempt))
	jitter := 0
	if foptBool(f.options, "jitter", true) && minDelay > 0 {
		jitter = rand.Intn(minDelay)
	}
	wait := int(base) + jitter
	if wait > maxDelay {
		return maxDelay
	}
	return wait
}

func (f *RetryFeature) retryAfter(res any) (int, bool) {
	v, ok := fresHeader(res, "retry-after")
	if !ok {
		return 0, false
	}
	return fretryAfterMs(v, time.Now().UnixMilli())
}

// fretryAfterMs reads Retry-After by RFC 9110: delay-seconds or an
// IMF-fixdate; anything else is not a delay.
func fretryAfterMs(value string, now int64) (int, bool) {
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
	at, ok := fimfFixdate(s)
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

// fimfFixdate parses "Sun, 06 Nov 1994 08:49:37 GMT" to epoch ms.
func fimfFixdate(s string) (int64, bool) {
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

func (f *RetryFeature) track(ctx *core.Context, attempt int, res any, err error, wait int) {
	entry := map[string]any{
		"attempt": attempt,
		"wait":    wait,
	}
	if status, ok := fresStatus(res); ok {
		entry["status"] = status
	}
	if err != nil {
		entry["error"] = ctx.Utility.Clean(ctx, err.Error())
	}

	f.mu.Lock()
	f.Attempts++
	f.Retries = append(f.Retries, entry)
	max := foptInt(f.options, "max", 1000)
	for 0 < len(f.Retries) && max < len(f.Retries) {
		f.Retries = f.Retries[1:]
	}
	f.mu.Unlock()
}
