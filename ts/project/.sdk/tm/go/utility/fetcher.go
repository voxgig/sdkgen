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
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
)

// Clients keyed by proxy URL and TLS trust. A client per request would open
// a fresh connection every call; a cached one pools like http.DefaultClient.
var transportClients sync.Map

// The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
// the authority. Empty is unset.
func tlsTrust(ctx *core.Context) ([]byte, string, error) {
	var fingerprint, ca string
	if nil != ctx && nil != ctx.Client {
		options := ctx.Client.OptionsMap()
		fingerprint, _ = vs.GetPath(options, []any{"tls", "fingerprint"}).(string)
		ca, _ = vs.GetPath(options, []any{"tls", "ca"}).(string)
	}
	fingerprint = strings.TrimSpace(fingerprint)
	ca = strings.TrimSpace(ca)
	if "" == fingerprint {
		return nil, ca, nil
	}
	hexpin := strings.ToLower(fingerprint)
	hexpin = strings.ReplaceAll(strings.TrimPrefix(hexpin, "sha256:"), ":", "")
	pin, err := hex.DecodeString(hexpin)
	if nil != err || 32 != len(pin) {
		return nil, "", errors.New("tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits")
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
			return nil, errors.New("tls.ca holds no PEM certificate")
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
			return errors.New("the server's certificate is not the one tls.fingerprint names")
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
			return errors.New("tls.fingerprint has no host to verify the certificate against")
		}
		_, err := leaf.Verify(x509.VerifyOptions{DNSName: host, Roots: anchors, Intermediates: chain})
		return err
	}
	return cfg, nil
}

func clientFor(ctx *core.Context, fetchdef map[string]any) (*http.Client, error) {
	client := http.DefaultClient

	proxy, _ := fetchdef["proxy"].(string)
	pin, ca, err := tlsTrust(ctx)
	if nil != err {
		return nil, err
	}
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
					return nil, cerr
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

	// A shallow copy shares the pooled Transport; only CheckRedirect differs.
	policy := *client
	policy.CheckRedirect = followRedirect(ctx)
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
func followRedirect(ctx *core.Context) func(req *http.Request, via []*http.Request) error {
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
			for name, values := range req.Header {
				if isCredential(ctx, name, strings.Join(values, ", ")) {
					delete(req.Header, name)
				}
			}
		}

		if refused := GetOnlyRefusal(req.URL.String(), req.Method); nil != refused {
			return refused
		}

		// A signature covers one request, so a same-origin hop is signed afresh;
		// a hop once the chain has left has already lost the signature.
		if left || nil == ctx || nil == ctx.Client || nil == ctx.Client.Signer {
			return nil
		}
		return signHop(ctx, req)
	}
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

func defaultHTTPFetch(ctx *core.Context, fullurl string, fetchdef map[string]any) (map[string]any, error) {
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
	}

	signal, _ := fetchdef["signal"].(context.Context)
	if signal == nil {
		signal = context.Background()
	}
	req, err := http.NewRequestWithContext(signal, method, fullurl, bodyReader)
	if err != nil {
		return nil, err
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

	client, err := clientFor(ctx, fetchdef)
	if err != nil {
		return nil, err
	}
	resp, err := client.Do(req)
	if err != nil {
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

// Fetcher is the SDK's own transport, for a feature that must send beneath
// the wrappers installed over it.
func Fetcher(ctx *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
	return fetcherUtil(ctx, fullurl, fetchdef)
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

	if sysFetch == nil {
		return defaultHTTPFetch(ctx, fullurl, fetchdef)
	}

	if fetchFunc, ok := sysFetch.(func(string, map[string]any) (map[string]any, error)); ok {
		return fetchFunc(fullurl, fetchdef)
	}

	return nil, ctx.MakeError("fetch_invalid", "system.fetch is not a valid function")
}
