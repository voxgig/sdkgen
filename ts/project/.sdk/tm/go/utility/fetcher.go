package utility

import (
	"bufio"
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"reflect"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"GOMODULE/core"
)

// Clients keyed by proxy URL and TLS trust. A client per request would open
// a fresh connection every call; a cached one pools like http.DefaultClient.
var transportClients sync.Map

// The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
// the authority. Empty is unset.
func tlsTrust(ctx *core.Context) ([]byte, string, error) {
	fingerprint, _ := core.Option(ctx, core.OPTION["tls.fingerprint"]).(string)
	ca, _ := core.Option(ctx, core.OPTION["tls.ca"]).(string)
	fingerprint = strings.TrimSpace(fingerprint)
	ca = strings.TrimSpace(ca)
	if "" == fingerprint {
		return nil, ca, nil
	}
	hexpin := strings.ToLower(fingerprint)
	hexpin = strings.ReplaceAll(strings.TrimPrefix(hexpin, "sha256:"), ":", "")
	pin, err := hex.DecodeString(hexpin)
	if nil != err || 32 != len(pin) {
		return nil, "", ctx.MakeError("fetch_tls", core.OptionPath("tls.fingerprint")+
			" is not a SHA-256 fingerprint of 64 hex digits")
	}
	return pin, ca, nil
}

// Under a pin, crypto/tls's own chain check is replaced, not dropped:
// VerifyConnection checks the chain against the pinned certificate (or the
// ca), with its name and dates, before any byte of the request is written.
// The name is the host the request names: crypto/tls keeps none for an IP
// address, and through a proxy nothing else knows the destination.
func tlsConfig(pin []byte, ca string, host string) (*tls.Config, error) {
	cfg := &tls.Config{MinVersion: tls.VersionTLS12}
	var roots *x509.CertPool
	if "" != ca {
		roots = x509.NewCertPool()
		if !roots.AppendCertsFromPEM([]byte(ca)) {
			return nil, errors.New(core.OptionPath("tls.ca") + " holds no PEM certificate")
		}
		cfg.RootCAs = roots
	}
	if nil == pin {
		return cfg, nil
	}
	cfg.InsecureSkipVerify = true
	cfg.VerifyConnection = func(cs tls.ConnectionState) error {
		if 0 == len(cs.PeerCertificates) {
			return errors.New("the server presented no certificate")
		}
		leaf := cs.PeerCertificates[0]
		sum := sha256.Sum256(leaf.Raw)
		if !bytes.Equal(sum[:], pin) {
			return errors.New("the server's certificate is not the one " +
				core.OptionPath("tls.fingerprint") + " names")
		}
		anchors := roots
		if nil == anchors {
			anchors = x509.NewCertPool()
			anchors.AddCert(leaf)
		}
		chain := x509.NewCertPool()
		for _, cert := range cs.PeerCertificates[1:] {
			chain.AddCert(cert)
		}
		if "" == host {
			return errors.New(core.OptionPath("tls.fingerprint") +
				" has no host to verify the certificate against")
		}
		_, err := leaf.Verify(x509.VerifyOptions{DNSName: host, Roots: anchors, Intermediates: chain})
		return err
	}
	return cfg, nil
}

func clientFor(ctx *core.Context, first string, fetchdef map[string]any) (*http.Client, error) {
	proxy, _ := fetchdef["proxy"].(string)
	pin, ca, err := tlsTrust(ctx)
	if nil != err {
		return nil, err
	}
	client, err := pooledClient(ctx, proxy, pin, ca)
	if nil != err {
		return nil, err
	}

	// A shallow copy shares the pooled Transport; only CheckRedirect differs,
	// and, under a trust, the choice of the transport for each hop.
	policy := *client
	if nil != pin || "" != ca {
		platform, perr := pooledClient(ctx, proxy, nil, "")
		if nil != perr {
			return nil, perr
		}
		policy.Transport = &judgedTransport{own: client.Transport, platform: platform.Transport,
			holds: func(fullurl string) bool { return TrustHolds(ctx, fullurl, first, fetchdef) }}
	}
	if IsBare(fetchdef) {
		policy.Transport, policy.Jar = plainTransport(policy.Transport), nil
	}
	policy.CheckRedirect = followRedirect(ctx, fetchdef)
	// A bound in milliseconds, for a caller beneath the timeout feature.
	if ms := core.ToInt(fetchdef["timeout"]); 0 < ms {
		policy.Timeout = time.Duration(ms) * time.Millisecond
	}
	if redirect, ok := fetchdef["redirect"].(string); ok && redirect == "manual" {
		policy.CheckRedirect = func(req *http.Request, via []*http.Request) error {
			return http.ErrUseLastResponse
		}
	}

	return &policy, nil
}

// Transports that ask for no gzip of their own, by the one each stands for: a
// bare request goes out with the headers it was given and no other.
var plainTransports sync.Map

func plainTransport(given http.RoundTripper) http.RoundTripper {
	if nil == given {
		given = http.DefaultTransport
	}
	if judged, ok := given.(*judgedTransport); ok {
		return &judgedTransport{own: plainTransport(judged.own),
			platform: plainTransport(judged.platform), holds: judged.holds}
	}
	if found, ok := plainTransports.Load(given); ok {
		return found.(http.RoundTripper)
	}
	var plain http.RoundTripper
	switch transport := given.(type) {
	case *http.Transport:
		own := transport.Clone()
		own.DisableCompression = true
		plain = own
	case *trustedTransport:
		base := transport.base.Clone()
		base.DisableCompression = true
		plain = &trustedTransport{base: base, pin: transport.pin, ca: transport.ca}
	default:
		return given
	}
	found, _ := plainTransports.LoadOrStore(given, plain)
	return found.(http.RoundTripper)
}

// Each hop goes by the transport whose trust judges its certificate.
type judgedTransport struct {
	own      http.RoundTripper
	platform http.RoundTripper
	holds    func(fullurl string) bool
}

func (t *judgedTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	if t.holds(req.URL.String()) {
		return t.own.RoundTrip(req)
	}
	if nil == t.platform {
		return http.DefaultTransport.RoundTrip(req)
	}
	return t.platform.RoundTrip(req)
}

func pooledClient(ctx *core.Context, proxy string, pin []byte, ca string) (*http.Client, error) {
	client := http.DefaultClient
	key := proxy + "\n" + hex.EncodeToString(pin) + "\n" + ca

	if "\n\n" != key {
		if cached, ok := transportClients.Load(key); ok {
			client = cached.(*http.Client)
		} else {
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
			var proxyURL *url.URL
			if "" != proxy {
				if parsed, perr := url.Parse(proxy); perr == nil {
					proxyURL = parsed
					transport.Proxy = http.ProxyURL(proxyURL)
				}
			}
			var roundtrip http.RoundTripper = transport
			if nil != pin || "" != ca {
				if _, cerr := tlsConfig(pin, ca, ""); nil != cerr {
					return nil, ctx.MakeError("fetch_tls", cerr.Error())
				}
				// net/http would meet an https proxy with TLSClientConfig, the
				// destination's trust; the proxy is met with the normal trust.
				if nil != proxyURL && "https" == strings.ToLower(proxyURL.Scheme) {
					proxyHost := proxyURL.Hostname()
					transport.DialTLSContext = func(dctx context.Context, network, addr string) (net.Conn, error) {
						dialer := &tls.Dialer{Config: &tls.Config{MinVersion: tls.VersionTLS12, ServerName: proxyHost}}
						return dialer.DialContext(dctx, network, addr)
					}
				}
				roundtrip = &trustedTransport{base: transport, pin: pin, ca: ca}
			}
			cached, _ := transportClients.LoadOrStore(key, &http.Client{Transport: roundtrip})
			client = cached.(*http.Client)
		}
	}
	return client, nil
}

// One pooled transport per destination host, each verifying against that
// host, so a redirect or a CONNECT tunnel is checked against the name or IP
// its own request names.
type trustedTransport struct {
	base  *http.Transport
	pin   []byte
	ca    string
	hosts sync.Map
}

func (t *trustedTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	host := req.URL.Hostname()
	if found, ok := t.hosts.Load(host); ok {
		return found.(*http.Transport).RoundTrip(req)
	}
	cfg, err := tlsConfig(t.pin, t.ca, host)
	if nil != err {
		return nil, err
	}
	cfg.ServerName = host
	transport := t.base.Clone()
	transport.TLSClientConfig = cfg
	found, _ := t.hosts.LoadOrStore(host, transport)
	return found.(*http.Transport).RoundTrip(req)
}

const maxRedirects = 5

// What an error answer to a file point is read to; the rest is never read.
const errorBodyMax = 65536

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

// What net/http drops from a hop to another host, unasked.
var hostCredentials = map[string]bool{"Authorization": true, "Www-Authenticate": true,
	"Cookie": true, "Cookie2": true, "Proxy-Authorization": true, "Proxy-Authenticate": true}

// Each redirect passes the GET-only guard; past maxRedirects hops, or where a
// body would go on to another origin, the last 3xx is the answer. net/http
// copies the first request's headers onto every hop, so the chain is read
// whole: a credential is kept until a hop leaves the API's origins. A file
// transfer is decided by followRedirects instead.
func followRedirect(ctx *core.Context, fetchdef map[string]any) func(req *http.Request, via []*http.Request) error {
	return func(req *http.Request, via []*http.Request) error {
		if len(via) > maxRedirects {
			return http.ErrUseLastResponse
		}

		home := originOf(via[0].URL)
		left := home != originOf(req.URL)
		for _, sent := range via {
			left = left || home != originOf(sent.URL)
		}

		if left {
			if nil != req.Body && http.NoBody != req.Body {
				return http.ErrUseLastResponse
			}
			// net/http adds a Referer naming the URL it came from, query and all.
			req.Header.Del("Referer")
		}

		// A credential crosses origins only between two of the API's own.
		chain := make([]*url.URL, 0, len(via)+1)
		for _, sent := range via {
			chain = append(chain, sent.URL)
		}
		chain = append(chain, req.URL)
		leaves := false
		for i := 1; i < len(chain); i++ {
			leaves = leaves || (originOf(chain[i-1]) != originOf(chain[i]) &&
				!(ApiOrigin(ctx, chain[i-1].String(), nil) && ApiOrigin(ctx, chain[i].String(), nil)))
		}

		for name, values := range req.Header {
			if leaves && isCredential(ctx, name, strings.Join(values, ", ")) {
				delete(req.Header, name)
			}
		}
		for name, values := range via[0].Header {
			if _, has := req.Header[name]; !leaves && !has && hostCredentials[http.CanonicalHeaderKey(name)] {
				req.Header[name] = values
			}
		}

		if refused := GetOnlyRefusal(req.URL.String(), req.Method); nil != refused {
			return refused
		}

		// A signature covers one request, so a hop is signed afresh while the
		// chain stays on the API's origins; once it has left them, no hop is
		// signed, and a bare request never is.
		if leaves || IsBare(fetchdef) || nil == ctx || nil == ctx.Client || nil == ctx.Client.Signer {
			return nil
		}
		return signHop(ctx, req)
	}
}

var redirectStatus = map[int]bool{301: true, 302: true, 303: true, 307: true, 308: true}

var fileRedirect = map[int]bool{301: true, 302: true, 307: true, 308: true}

// A transfer, or a request whose body was built from a binary source.
func governed(ctx *core.Context, fetchdef map[string]any) bool {
	return nil != transferOf(ctx, fetchdef) || carriesFile(ctx)
}

func carriesFile(ctx *core.Context) bool {
	return nil != ctx && 0 < len(ctx.Sources)
}

// Whether a request's body is a file, its operation's or one written by a link.
func sendsFile(ctx *core.Context, fetchdef map[string]any) bool {
	transfer := transferOf(ctx, fetchdef)
	return carriesFile(ctx) || (nil != fetchdef["body"] && nil != transfer && "write" == transfer.Direction)
}

// A body that is not read is let go.
func cancelBody(res map[string]any) {
	core.LetGo(res["stream"], res["body"])
}

// CancelBody lets go of an answer a feature does not keep.
func CancelBody(res any) {
	if answer, ok := res.(map[string]any); ok {
		cancelBody(answer)
	}
}

// Followed here, whatever fetch sends the request, for a transfer or a
// request carrying a file: each hop passes the transfer's rule and the
// GET-only guard; a redirect the fetch followed itself is refused, and one
// that leaves a file behind is never the answer.
func followRedirects(ctx *core.Context, fetch func(string, map[string]any) (any, error),
	fullurl string, fetchdef map[string]any) (any, error) {
	current := fullurl
	def := map[string]any{}
	for k, v := range fetchdef {
		def[k] = v
	}
	def["redirect"] = "manual"
	left := false
	link := LinkOf(ctx, fetchdef)

	for hops := 0; ; hops++ {
		got, err := fetch(current, def)
		if nil != err {
			return got, err
		}
		res, ok := got.(map[string]any)
		if !ok {
			return got, nil
		}
		status := core.ToInt(res["status"])
		refuse := func(why string) (any, error) {
			cancelBody(res)
			return nil, redirectRefused(ctx, status, why)
		}

		final, _ := res["url"].(string)
		if true == res["redirected"] || ("" != final && originText(final) != originText(current)) {
			return refuse("the transport followed a redirect itself")
		}

		filed := nil == transferOf(ctx, def) && carriesFile(ctx) && fileRedirect[status]
		location := core.HeaderValue(res["headers"], "location")
		if "" == location || !redirectStatus[status] || maxRedirects <= hops {
			if !filed {
				return res, nil
			}
			if "" == location {
				return refuse("it names no location")
			}
			return refuse("it is past the redirect limit")
		}

		from, _ := url.Parse(current)
		next, perr := url.Parse(location)
		if nil == from || nil != perr {
			if !filed {
				return res, nil
			}
			return refuse("its location is not a URL")
		}
		next = from.ResolveReference(next)

		// As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
		method, _ := def["method"].(string)
		method = strings.ToUpper(method)
		if "" == method {
			method = "GET"
		}
		toget := "POST" == method && 307 != status && 308 != status
		if 303 == status {
			toget = "HEAD" != method && "GET" != method
		}
		cross := originOf(from) != originOf(next)
		// A credential crosses origins only between two of the API's own.
		leaves := cross && !(ApiOrigin(ctx, from.String(), link) && ApiOrigin(ctx, next.String(), link))
		body := def["body"]
		if toget {
			body = nil
		}

		if toget && 303 != status && sendsFile(ctx, def) {
			return refuse("it would send the request again without its file")
		}

		transfer := transferOf(ctx, def)
		if nil == transfer && nil != body && carriesFile(ctx) {
			transfer = &core.Transfer{Direction: "write"}
		}
		if nil != transfer {
			if cross {
				RegisterCapability(ctx, next)
			}
			spent := false
			if nil != body {
				body, spent = ResendBody(def)
			}
			why := hopRefusal(ctx, transfer, def, from, next)
			if "" == why && spent {
				why = "its body, a stream, cannot be sent again"
			}
			if "" != why {
				return refuse(why)
			}
		} else if _, streamed := body.(io.Reader); nil != body && (cross || streamed) {
			return res, nil
		}

		headers := map[string]any{}
		given, _ := def["headers"].(map[string]any)
		for name, value := range given {
			dropped := (toget && strings.HasPrefix(strings.ToLower(name), "content-")) ||
				(leaves && isCredential(ctx, name, core.HeaderText(name, value)))
			if !dropped {
				headers[name] = value
			}
		}

		nextdef := map[string]any{}
		for k, v := range def {
			nextdef[k] = v
		}
		nextdef["method"] = method
		if toget {
			nextdef["method"] = "GET"
		}
		nextdef["headers"] = headers
		if nil == body {
			delete(nextdef, "body")
			delete(nextdef, "reopen")
		} else {
			nextdef["body"] = body
		}

		if refused := GetOnlyRefusal(next.String(), nextdef["method"].(string)); nil != refused {
			cancelBody(res)
			return nil, refused
		}

		// As followRedirect: a hop is signed afresh while the chain stays on
		// the API's origins, and a bare request's never.
		left = left || leaves
		if !left && !IsBare(def) && nil != ctx.Client && nil != ctx.Client.Signer {
			signed, serr := ctx.Client.Signer(ctx, next.String(), nextdef)
			if nil != serr {
				cancelBody(res)
				return nil, serr
			}
			nextdef = signed
		}

		cancelBody(res)
		current = next.String()
		def = nextdef
	}
}

// ResendBody is the body for another attempt: a stream only from its reopen,
// never a stream read twice and never one buffered to make it re-sendable.
func ResendBody(def map[string]any) (any, bool) {
	if _, streamed := def["body"].(io.Reader); !streamed {
		return def["body"], false
	}
	if reopen, ok := def["reopen"].(func() io.Reader); ok {
		return reopen(), false
	}
	return nil, true
}

// The hop as a fetch definition, signed, and its headers set from the result.
func signHop(ctx *core.Context, req *http.Request) error {
	headers := map[string]any{}
	for name, values := range req.Header {
		headers[name] = strings.Join(values, ", ")
	}
	hopdef := map[string]any{"method": req.Method, "headers": headers}
	if nil != req.Body && http.NoBody != req.Body {
		body, err := io.ReadAll(req.Body)
		req.Body.Close()
		if nil != err {
			return err
		}
		req.Body = io.NopCloser(bytes.NewReader(body))
		hopdef["body"] = string(body)
	}

	signed, err := ctx.Client.Signer(ctx, req.URL.String(), hopdef)
	if nil != err {
		return err
	}
	for name, value := range core.ToMapAny(signed["headers"]) {
		if text, ok := value.(string); ok {
			req.Header.Set(name, text)
		}
	}
	return nil
}

const getOnlyEnv = "VOXGIG_GETONLY_GUARD"

// A GET-only live run refuses any other method before it is sent. The error
// names the path alone: the query can carry a credential.
func GetOnlyRefusal(fullurl string, method string) error {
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

// `first` is where the request's chain of redirects began.
func defaultHTTPFetch(ctx *core.Context, first string, fullurl string, fetchdef map[string]any) (map[string]any, error) {
	method, _ := fetchdef["method"].(string)
	if method == "" {
		method = "GET"
	}
	if err := GetOnlyRefusal(fullurl, method); err != nil {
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
	case nil:
	default:
		text, err := core.BodyText(body, true)
		if err != nil {
			return nil, core.NewProjectNameError("request_body_encode", err.Error(), ctx)
		}
		bodyReader = strings.NewReader(text)
	}

	signal, _ := fetchdef["signal"].(context.Context)
	if signal == nil && nil != ctx && nil != ctx.Ctrl {
		signal = ctx.Ctrl.Signal
	}
	if signal == nil {
		signal = context.Background()
	}
	req, err := http.NewRequestWithContext(signal, method, fullurl, bodyReader)
	if err != nil {
		return nil, err
	}
	// What a file transfer holds in memory goes as a stream of its length does:
	// its clock is told of each piece.
	if clock, ok := fetchdef["timed"].(*transferTimer); ok && nil != req.GetBody && 0 < req.ContentLength {
		whole := req.GetBody
		req.GetBody = func() (io.ReadCloser, error) {
			inner, err := whole()
			return &tickingReader{inner: inner, timer: clock}, err
		}
		req.Body, _ = req.GetBody()
	}
	// A stream is sent again on a hop only from a fresh body, never buffered.
	// Under a manual redirect the SDK's hop loop sends it again itself.
	if reopen, ok := fetchdef["reopen"].(func() io.Reader); ok && "manual" != fetchdef["redirect"] {
		req.GetBody = func() (io.ReadCloser, error) { return io.NopCloser(reopen()), nil }
	}
	// A streamed body is sent with its declared length, else chunked. net/http
	// writes a length of 0 only for a body known to be empty, and for a DELETE
	// only where told that its coding is none.
	length, lerr := strconv.ParseInt(core.HeaderValue(fetchdef["headers"], "content-length"), 10, 64)
	if _, streamed := fetchdef["body"].(io.Reader); streamed && nil == lerr {
		req.ContentLength = length
		if 0 == length {
			req.Body, req.GetBody = http.NoBody, nil
		}
	}
	if nil == lerr && 0 == length && (nil == req.Body || http.NoBody == req.Body) {
		req.Body, req.TransferEncoding = http.NoBody, []string{"identity"}
	}

	hasUA := false
	if headers, ok := fetchdef["headers"].(map[string]any); ok {
		for k, v := range headers {
			if nil != v {
				if strings.EqualFold(k, "user-agent") {
					hasUA = true
				}
				req.Header.Set(k, core.HeaderText(k, v))
			}
		}
	}
	// Default User-Agent — Go's net/http defaults to "Go-http-client/1.1"
	// which some CDNs block. Use the project's agent (main.kit.http.useragent,
	// browser-shaped by default) unless the caller already set one, and record
	// it with the headers the request sent.
	if !hasUA && IsBare(fetchdef) {
		req.Header["User-Agent"] = nil
	} else if !hasUA {
		agent := "PROJECTUSERAGENT"
		req.Header.Set("User-Agent", agent)
		if headers, ok := fetchdef["headers"].(map[string]any); ok {
			headers["user-agent"] = agent
		}
	}

	client, err := clientFor(ctx, first, fetchdef)
	if err != nil {
		return nil, err
	}
	resp, err := client.Do(req)
	if err != nil {
		if nil != signal.Err() {
			return nil, abortError(ctx)
		}
		return nil, err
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

	// The URL that answered, where a redirect took the request.
	answered := fullurl
	if nil != resp.Request && nil != resp.Request.URL {
		answered = resp.Request.URL.String()
	}

	reader, takes := "json", int64(0)
	if transfer := transferOf(ctx, fetchdef); nil != transfer && transfer.Leg {
		reader = "file"
	} else if ctx != nil {
		reader, takes = answerReader(ctx, resp.StatusCode, headers)
	}

	// The text of a refused file is decoded and read to its bound once the answer
	// is taken: its status stands, whatever ends the text.
	late := &lateReader{body: resp.Body, encoding: resp.Header.Get("Content-Encoding")}
	if "failed" == reader {
		return map[string]any{
			"status":     resp.StatusCode,
			"statusText": statusText,
			"headers":    headers,
			"url":        answered,
			"stream":     late,
		}, nil
	}

	// A raw success body is left unread: the raw codec reads it to maxBuffer.
	if "text" == reader || "file" == reader {
		var body io.ReadCloser = late
		if resp.StatusCode < 400 {
			body, err = decodeReader(resp.Body, late.encoding)
		}
		if err != nil {
			resp.Body.Close()
			return nil, err
		}
		return map[string]any{
			"status":     resp.StatusCode,
			"statusText": statusText,
			"headers":    headers,
			"url":        answered,
			"body":       body,
		}, nil
	}

	defer resp.Body.Close()

	// An event stream need not end: an operation reads one byte past
	// limit.buffer, and refuses it by that byte.
	var bodyBytes []byte
	if "events" == reader {
		var body io.Reader
		body, err = decodeReader(resp.Body, resp.Header.Get("Content-Encoding"))
		if err == nil {
			bodyBytes, err = io.ReadAll(io.LimitReader(body, takes))
		}
	} else {
		bodyBytes, err = io.ReadAll(resp.Body)
		if err == nil {
			bodyBytes, err = decodeBody(bodyBytes, resp.Header.Get("Content-Encoding"))
		}
	}
	if err != nil {
		return nil, err
	}

	var jsonBody any
	unreadable := false
	if text := JSONBytes(bodyBytes); len(bytes.TrimSpace(text)) > 0 {
		unreadable = json.Unmarshal(text, &jsonBody) != nil
	}

	answer := map[string]any{
		"status":     resp.StatusCode,
		"statusText": statusText,
		"headers":    headers,
		"url":        answered,
		"unreadable": unreadable,
	}
	SetText(answer, string(bodyBytes), jsonBody)
	return answer, nil
}

// A textRead is the value of a text its transport has parsed already. It is
// unread until the value is taken, which its taker may write into.
type textRead struct {
	text  string
	value any
	taken atomic.Bool
}

func (r *textRead) json() any {
	r.taken.Store(true)
	return r.value
}

const textReadKey = "read$"

// SetText gives an answer its body's text, and a json with the value read of it.
func SetText(answer map[string]any, text string, value any) {
	read := &textRead{text: text, value: value}
	answer["body"], answer["json"], answer[textReadKey] = text, read.json, read
}

// UnreadText tells whether to read an answer's text would give what its json
// gives: both are as SetText set them, and no one has taken the value.
func UnreadText(answer map[string]any) bool {
	read, _ := answer[textReadKey].(*textRead)
	given, _ := answer["json"].(func() any)
	return nil != read && nil != given && !read.taken.Load() && read.text == answer["body"] &&
		reflect.ValueOf(read.json).Pointer() == reflect.ValueOf(given).Pointer()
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
	encoding = strings.ToLower(strings.TrimSpace(encoding))
	if "gzip" != encoding && "x-gzip" != encoding && "deflate" != encoding {
		return body, nil
	}
	buffered := bufio.NewReader(body)
	if _, err := buffered.Peek(1); io.EOF == err {
		return readCloser{buffered, body}, nil
	}
	switch encoding {
	case "gzip", "x-gzip":
		zr, err := gzip.NewReader(buffered)
		if err != nil {
			return nil, fmt.Errorf("response body is not valid %s data: %w", encoding, err)
		}
		return readCloser{zr, body}, nil
	default:
		if head, err := buffered.Peek(2); err == nil && 8 == head[0]&0x0f &&
			0 == (uint16(head[0])<<8|uint16(head[1]))%31 {
			zr, err := zlib.NewReader(buffered)
			if err != nil {
				return nil, fmt.Errorf("response body is not valid %s data: %w", encoding, err)
			}
			return readCloser{zr, body}, nil
		}
		return readCloser{flate.NewReader(buffered), body}, nil
	}
}

// decodeReader at the first read, so that making it cannot fail.
type lateReader struct {
	body     io.ReadCloser
	encoding string
	decoded  io.ReadCloser
}

func (l *lateReader) Read(into []byte) (int, error) {
	if nil == l.decoded {
		decoded, err := decodeReader(l.body, l.encoding)
		if nil != err {
			return 0, err
		}
		l.decoded = decoded
	}
	return l.decoded.Read(into)
}

func (l *lateReader) Close() error {
	return l.body.Close()
}

// A request its caller's context cancelled.
func abortError(ctx *core.Context) error {
	return ctx.MakeError("request_aborted", "request: aborted by the caller's context")
}

// Fetcher is the SDK's own transport, for a feature that must send beneath
// the wrappers installed over it.
func Fetcher(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
	return fetcherUtil(ctx, fullurl, fetchdef)
}

func fetcherUtil(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
	checked, err := bareChecked(ctx, fullurl, fetchdef)
	if nil != err {
		return nil, err
	}
	fetchdef = checked

	if ctx.Client.Mode != "live" {
		return nil, ctx.MakeError("fetch_mode_block",
			"Request blocked by mode: \""+ctx.Client.Mode+
				"\" (URL was: \""+fullurl+"\")")
	}

	if true == core.FeatureOption(ctx, "test", "active") {
		return nil, ctx.MakeError("fetch_test_block",
			"Request blocked as test feature is active"+
				" (URL was: \""+fullurl+"\")")
	}

	sysFetch := core.Option(ctx, core.OPTION["system.fetch"])

	// A transfer, or a request carrying a file, is held to the hop rule
	// whatever fetch sends it; a supplied fetch is asked not to follow.
	redirect, _ := fetchdef["redirect"].(string)
	follows := governed(ctx, fetchdef) && ("" == redirect || "follow" == redirect)
	send := func(ctx *core.Context, def map[string]any) (any, error) {
		fetch := func(target string, def map[string]any) (any, error) {
			// Every attempt and every hop: a file can have grown since the last one.
			if err := checkEmpty(def); nil != err {
				return nil, err
			}
			if sysFetch == nil {
				return defaultHTTPFetch(ctx, fullurl, target, def)
			}
			if fetchFunc, ok := sysFetch.(func(string, map[string]any) (map[string]any, error)); ok {
				return fetchFunc(target, def)
			}
			return nil, ctx.MakeError("fetch_invalid", core.OptionPath("system.fetch")+
				" is not a valid function")
		}
		if follows {
			return followRedirects(ctx, fetch, fullurl, def)
		}
		return fetch(fullurl, def)
	}

	if nil == transferOf(ctx, fetchdef) {
		return send(ctx, fetchdef)
	}
	return timedTransfer(ctx, fetchdef, nil == sysFetch, send)
}

// The one way to send a request to another origin: bare, with the headers
// given and nothing of the client's. A credential among them is the link's
// own, sent as stated and masked for its call.
func BareRequest(ctx *core.Context, fullurl string, spec map[string]any) (any, error) {
	if nil == ctx.Out {
		ctx.Out = map[string]any{}
	}
	given, _ := spec["headers"].(map[string]any)
	names := make([]string, 0, len(given))
	for name := range given {
		names = append(names, name)
	}
	sort.Strings(names)
	headers := map[string]any{}
	for _, name := range names {
		value := fmt.Sprint(given[name])
		headers[strings.ToLower(name)] = value
		if isCredential(ctx, name, value) {
			stated(ctx, value)
		}
	}
	method, _ := spec["method"].(string)
	if "" == method {
		method = "GET"
	}
	fetchdef := map[string]any{
		"method":      strings.ToUpper(method),
		"headers":     headers,
		"credentials": "omit",
	}
	for _, key := range []string{"body", "signal", "transfer", "reopen"} {
		if nil != spec[key] {
			fetchdef[key] = spec[key]
		}
	}
	// Each list is made anew, since an attempt given up on keeps the one it had.
	// BareOf asks the second once this has returned: the last request to each URL.
	record := MarkBare(fullurl, fetchdef)["bare"].(*BareRecord)
	live, _ := ctx.Out["bare"].([]*BareRecord)
	ctx.Out["bare"] = append(slices.Clone(live), record)
	sent, _ := ctx.Out["bared"].([]*BareRecord)
	ctx.Out["bared"] = append(slices.DeleteFunc(slices.Clone(sent), func(one *BareRecord) bool {
		return fullurl == one.url
	}), record)
	defer func() {
		live, _ := ctx.Out["bare"].([]*BareRecord)
		ctx.Out["bare"] = slices.DeleteFunc(slices.Clone(live), func(one *BareRecord) bool {
			return one == record
		})
	}()
	return ctx.Utility.Fetcher(ctx, fullurl, fetchdef)
}

var schemeToken = regexp.MustCompile(`^[A-Za-z][\w.+-]*\s+(\S+)$`)

// The whole value, and the token after a scheme word.
func stated(ctx *core.Context, value string) {
	if nil == ctx.Utility.CleanAddCall {
		return
	}
	ctx.Utility.CleanAddCall(ctx, value)
	if found := schemeToken.FindStringSubmatch(strings.TrimSpace(value)); nil != found {
		ctx.Utility.CleanAddCall(ctx, found[1])
	}
}
