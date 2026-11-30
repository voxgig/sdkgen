package utility

import (
	"bufio"
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// Proxied clients keyed by proxy URL. A client per request would open a
// fresh connection every call; a cached one pools like http.DefaultClient.
var proxyClients sync.Map

func clientFor(ctx *core.Context, fetchdef map[string]any) *http.Client {
	client := http.DefaultClient

	if proxy, ok := fetchdef["proxy"].(string); ok && proxy != "" {
		if cached, ok := proxyClients.Load(proxy); ok {
			client = cached.(*http.Client)
		} else if proxyURL, perr := url.Parse(proxy); perr == nil {
			// http.DefaultTransport is a package variable the host program can
			// replace, and an unchecked assertion on it panics the SDK inside
			// whatever called it. Clone the real one where it is there, and
			// build a plain transport where it is not.
			var transport *http.Transport
			if def, ok := http.DefaultTransport.(*http.Transport); ok {
				transport = def.Clone()
			} else {
				transport = &http.Transport{}
			}
			transport.Proxy = http.ProxyURL(proxyURL)
			cached, _ := proxyClients.LoadOrStore(proxy, &http.Client{Transport: transport})
			client = cached.(*http.Client)
		}
	}

	// A shallow copy shares the pooled Transport; only CheckRedirect differs.
	policy := *client
	policy.CheckRedirect = followRedirect(ctx, fetchdef)
	if redirect, ok := fetchdef["redirect"].(string); ok && redirect == "manual" {
		policy.CheckRedirect = func(req *http.Request, via []*http.Request) error {
			return http.ErrUseLastResponse
		}
	}

	return &policy
}

const maxRedirects = 5

var credentialHeaders = []string{"authorization", "cookie", "proxy-authorization"}

// What another origin is not sent: the names every client drops, and
// whatever the SDK holds as a secret, by its name or by its value.
func isCredential(ctx *core.Context, name string, value string) bool {
	for _, fixed := range credentialHeaders {
		if strings.EqualFold(fixed, name) {
			return true
		}
	}
	return ctx != nil && ctx.Utility != nil && ctx.Utility.CleanSecret != nil &&
		ctx.Utility.CleanSecret(ctx, name, value)
}

// Scheme, host and port; a URL that names no port is on its scheme's own.
func originOf(u *url.URL) string {
	scheme := strings.ToLower(u.Scheme)
	port := u.Port()
	if "" == port {
		port = map[string]string{"http": "80", "https": "443"}[scheme]
	}
	return scheme + "://" + strings.ToLower(u.Hostname()) + ":" + port
}

// Each redirect passes the GET-only guard before it is sent; past
// maxRedirects hops, or where a body would go on to another origin, the last
// 3xx is the answer. net/http copies the first request's headers onto every
// hop, its Authorization and Cookie too while the host is the same: so once
// a chain has left its first origin, no request in it keeps a credential.
func followRedirect(ctx *core.Context, fetchdef map[string]any) func(req *http.Request, via []*http.Request) error {
	return func(req *http.Request, via []*http.Request) error {
		if len(via) > maxRedirects {
			return http.ErrUseLastResponse
		}

		// A file transfer decides each hop for itself. net/http keeps a body on
		// a 307 or 308 only through GetBody.
		if transfer := transferOf(ctx, fetchdef); nil != transfer {
			if refused := transferHop(ctx, transfer, fetchdef, req, via); nil != refused {
				return refused
			}
		}

		home := originOf(via[0].URL)
		left := home != originOf(req.URL)
		for _, sent := range via {
			left = left || home != originOf(sent.URL)
		}

		if left {
			if nil != req.Body && http.NoBody != req.Body && nil == transferOf(ctx, fetchdef) {
				return http.ErrUseLastResponse
			}
			// net/http adds a Referer naming the URL it came from, query and all.
			req.Header.Del("Referer")
			for name, values := range req.Header {
				if isCredential(ctx, name, strings.Join(values, ", ")) {
					delete(req.Header, name)
				}
			}
		}

		return getOnlyRefusal(req.URL.String(), req.Method)
	}
}

// The refusal of a hop, kept apart from the url.Error net/http wraps it in.
type hopError struct {
	err error
}

func (e *hopError) Error() string { return e.err.Error() }
func (e *hopError) Unwrap() error { return e.err }

// A hop to another origin registers its URL as a secret before anything can
// record it, then passes the transfer's rule.
func transferHop(ctx *core.Context, transfer *core.Transfer, fetchdef map[string]any,
	req *http.Request, via []*http.Request) error {
	from := via[len(via)-1].URL
	if originOf(from) != originOf(req.URL) {
		registerCapability(ctx, req.URL)
	}
	if why := hopRefusal(ctx, transfer, fetchdef, from, req.URL); "" != why {
		status := 0
		if nil != req.Response {
			status = req.Response.StatusCode
		}
		return &hopError{err: redirectRefused(ctx, status, why)}
	}
	return nil
}

const getOnlyEnv = "VOXGIG_GETONLY_GUARD"

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
func getOnlyRefusal(fullurl string, method string) error {
	method = strings.ToUpper(method)
	if os.Getenv(getOnlyEnv) != "TRUE" || method == "GET" {
		return nil
	}
	rest := fullurl
	if i := strings.Index(rest, "://"); i >= 0 {
		rest = rest[i+3:]
		rest = rest[strings.IndexAny(rest+"/", "/?#"):]
	}
	path := rest[:strings.IndexAny(rest+"?", "?#")]
	if path == "" {
		path = "/"
	}
	return core.NewProjectNameError("fetch_getonly_block",
		"[GET-ONLY GUARD] blocked "+method+" "+path, nil)
}

func defaultHTTPFetch(ctx *core.Context, fullurl string, fetchdef map[string]any) (map[string]any, error) {
	method, _ := fetchdef["method"].(string)
	if method == "" {
		method = "GET"
	}
	if err := getOnlyRefusal(fullurl, method); err != nil {
		return nil, err
	}

	var bodyReader io.Reader
	switch body := fetchdef["body"].(type) {
	case string:
		if body != "" {
			bodyReader = strings.NewReader(body)
		}
	case []byte:
		bodyReader = bytes.NewReader(body)
	case io.Reader:
		bodyReader = body
	}

	gctx := context.Background()
	if given, ok := fetchdef["context"].(context.Context); ok && nil != given {
		gctx = given
	} else if nil != ctx && nil != ctx.Ctrl && nil != ctx.Ctrl.Context {
		gctx = ctx.Ctrl.Context
	}
	req, err := http.NewRequestWithContext(gctx, method, fullurl, bodyReader)
	if err != nil {
		return nil, err
	}
	// A stream is sent again on a hop only from a fresh body, never buffered.
	if reopen, ok := fetchdef["reopen"].(func() io.Reader); ok {
		req.GetBody = func() (io.ReadCloser, error) { return io.NopCloser(reopen()), nil }
	}
	// A streamed body is sent with its declared length, else chunked.
	if _, streamed := fetchdef["body"].(io.Reader); streamed {
		if headers, ok := fetchdef["headers"].(map[string]any); ok {
			for k, v := range headers {
				if n, perr := strconv.ParseInt(fmt.Sprint(v), 10, 64); strings.EqualFold(k, "content-length") && nil == perr {
					req.ContentLength = n
				}
			}
		}
	}

	hasUA := false
	if headers, ok := fetchdef["headers"].(map[string]any); ok {
		for k, v := range headers {
			if sv, ok := v.(string); ok {
				if strings.EqualFold(k, "user-agent") {
					hasUA = true
				}
				req.Header.Set(k, sv)
			}
		}
	}
	// Default User-Agent — Go's net/http defaults to "Go-http-client/1.1"
	// which some CDNs block. Use the project's agent (main.kit.http.useragent,
	// browser-shaped by default) unless the caller already set one, and record
	// it with the headers the request sent.
	if !hasUA {
		agent := "PROJECTUSERAGENT"
		req.Header.Set("User-Agent", agent)
		if headers, ok := fetchdef["headers"].(map[string]any); ok {
			headers["user-agent"] = agent
		}
	}

	resp, err := clientFor(ctx, fetchdef).Do(req)
	if err != nil {
		var hop *hopError
		if errors.As(err, &hop) {
			return nil, hop.err
		}
		if nil != gctx.Err() {
			return nil, abortError(ctx)
		}
		return nil, err
	}

	// A hop that keeps the body, which net/http did not take: a stream with no
	// fresh body to send again.
	if transfer := transferOf(ctx, fetchdef); nil != transfer && (307 == resp.StatusCode ||
		308 == resp.StatusCode) && "" != resp.Header.Get("Location") && nil != fetchdef["body"] &&
		nil == req.GetBody {
		resp.Body.Close()
		why := "its body, a stream, cannot be sent again"
		last := resp.Request.URL
		if next, perr := last.Parse(resp.Header.Get("Location")); nil == perr {
			if originOf(last) != originOf(next) {
				registerCapability(ctx, next)
			}
			if refusal := hopRefusal(ctx, transfer, fetchdef, last, next); "" != refusal {
				why = refusal
			}
		}
		return nil, redirectRefused(ctx, resp.StatusCode, why)
	}

	headers := map[string]any{}
	for k, vals := range resp.Header {
		if len(vals) == 1 {
			headers[strings.ToLower(k)] = vals[0]
		} else {
			headers[strings.ToLower(k)] = strings.Join(vals, ", ")
		}
	}

	statusText := resp.Status
	if idx := strings.Index(statusText, " "); idx >= 0 {
		statusText = statusText[idx+1:]
	}

	// A raw success body is left unread: the raw codec reads it to maxBuffer.
	if ctx != nil && "raw" == vs.GetPath(ctx.Point, []any{"response", "kind"}) &&
		resp.StatusCode < 400 {
		body, err := decodeReader(resp.Body, resp.Header.Get("Content-Encoding"))
		if err != nil {
			resp.Body.Close()
			return nil, err
		}
		return map[string]any{
			"status":     resp.StatusCode,
			"statusText": statusText,
			"headers":    headers,
			"body":       body,
		}, nil
	}

	defer resp.Body.Close()

	bodyBytes, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	bodyBytes, err = decodeBody(bodyBytes, resp.Header.Get("Content-Encoding"))
	if err != nil {
		return nil, err
	}

	var jsonBody any
	unreadable := false
	if len(bytes.TrimSpace(bodyBytes)) > 0 {
		unreadable = json.Unmarshal(bodyBytes, &jsonBody) != nil
	}

	return map[string]any{
		"status":     resp.StatusCode,
		"statusText": statusText,
		"headers":    headers,
		"json":       (func() any)(func() any { return jsonBody }),
		"body":       string(bodyBytes),
		"unreadable": unreadable,
	}, nil
}

// A body net/http left encoded: it decodes gzip only when it asked for gzip
// itself, and deflate never. Deflate is zlib-wrapped, or raw
// as some servers send it.
func decodeBody(body []byte, encoding string) ([]byte, error) {
	encoding = strings.ToLower(strings.TrimSpace(encoding))
	if len(body) == 0 {
		return body, nil
	}
	var reader io.Reader
	switch encoding {
	case "gzip", "x-gzip":
		zr, err := gzip.NewReader(bytes.NewReader(body))
		if err != nil {
			return nil, fmt.Errorf("response body is not valid %s data: %w", encoding, err)
		}
		reader = zr
	case "deflate":
		if zr, err := zlib.NewReader(bytes.NewReader(body)); err == nil {
			reader = zr
		} else {
			reader = flate.NewReader(bytes.NewReader(body))
		}
	default:
		return body, nil
	}
	out, err := io.ReadAll(reader)
	if err != nil {
		return nil, fmt.Errorf("response body is not valid %s data: %w", encoding, err)
	}
	return out, nil
}

type readCloser struct {
	io.Reader
	io.Closer
}

// The decoding counterpart of decodeBody, over a body still to be read.
func decodeReader(body io.ReadCloser, encoding string) (io.ReadCloser, error) {
	switch strings.ToLower(strings.TrimSpace(encoding)) {
	case "gzip", "x-gzip":
		zr, err := gzip.NewReader(body)
		if err != nil {
			return nil, fmt.Errorf("response body is not valid %s data: %w", encoding, err)
		}
		return readCloser{zr, body}, nil
	case "deflate":
		buffered := bufio.NewReader(body)
		if head, err := buffered.Peek(2); err == nil && 0x78 == head[0] &&
			0 == (uint16(head[0])<<8|uint16(head[1]))%31 {
			zr, err := zlib.NewReader(buffered)
			if err != nil {
				return nil, fmt.Errorf("response body is not valid %s data: %w", encoding, err)
			}
			return readCloser{zr, body}, nil
		}
		return readCloser{flate.NewReader(buffered), body}, nil
	}
	return body, nil
}

// A request its caller's context cancelled.
func abortError(ctx *core.Context) error {
	return ctx.MakeError("request_aborted", "request: aborted by the caller's context")
}

func fetcherUtil(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
	if ctx.Client.Mode != "live" {
		return nil, ctx.MakeError("fetch_mode_block",
			"Request blocked by mode: \""+ctx.Client.Mode+
				"\" (URL was: \""+fullurl+"\")")
	}

	options := ctx.Client.OptionsMap()
	if vs.GetPath(options, []any{"feature", "test", "active"}) == true {
		return nil, ctx.MakeError("fetch_test_block",
			"Request blocked as test feature is active"+
				" (URL was: \""+fullurl+"\")")
	}

	sysFetch := vs.GetPath(options, []any{"system", "fetch"})

	send := func(def map[string]any) (any, error) {
		if sysFetch == nil {
			return defaultHTTPFetch(ctx, fullurl, def)
		}
		if fetchFunc, ok := sysFetch.(func(string, map[string]any) (map[string]any, error)); ok {
			return fetchFunc(fullurl, def)
		}
		return nil, ctx.MakeError("fetch_invalid", "system.fetch is not a valid function")
	}

	if nil == transferOf(ctx, fetchdef) {
		return send(fetchdef)
	}
	return timedTransfer(ctx, fetchdef, send)
}
