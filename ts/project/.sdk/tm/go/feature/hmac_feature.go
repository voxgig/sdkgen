package feature

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"hash"
	"io"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
type HmacFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	// The chosen scheme's format, exported so a suite can sign as another.
	Format map[string]any

	// Activity tracking (mirrors the ts client._hmac record).
	mu      sync.Mutex
	Signed  int
	Refused int
}

func NewHmacFeature() *HmacFeature {
	return &HmacFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "hmac",
			Active:  true,
		},
	}
}

func (f *HmacFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	if !f.Active {
		return
	}

	f.Format = signingFormat(ctx)
	if f.Format == nil {
		return
	}

	// The signature's header is masked by its name, as a credential header is.
	header, _ := f.Format["header"].(string)
	if adder, ok := ctx.CleanCfg.(interface{ AddKey(string) }); ok &&
		!ctx.Utility.CleanSecret(ctx, header, "") {
		adder.AddKey(header)
	}

	inner := ctx.Utility.Fetcher

	ctx.Utility.Fetcher = func(ctx2 *core.Context, fullurl string, fetchdef map[string]any) (any, error) {
		signed, err := f.sign(ctx2, fullurl, fetchdef)
		if err != nil {
			return nil, err
		}
		return inner(ctx2, fullurl, signed)
	}

	// The base transport asks it to sign each redirect hop it follows itself.
	f.client.Signer = f.sign
}

func (f *HmacFeature) sign(ctx *core.Context, fullurl string,
	fetchdef map[string]any) (map[string]any, error) {
	if nil != utility.BareOf(ctx, fullurl, fetchdef) {
		return fetchdef, nil
	}
	format := f.Format
	testmode := true == core.Option(ctx, core.DERIVED.TestMode)
	scheme := signingScheme(ctx)
	// Each read as the secrets feature resolved it, where it is on.
	secret, _ := core.HeldOption(ctx, core.SlotId(scheme, "secret")).(string)
	id, _ := core.HeldOption(ctx, core.SlotId(scheme, "id")).(string)
	if "" == id || "" == secret {
		if testmode {
			return fetchdef, nil
		}
		missing := "id"
		if "" != id {
			missing = "secret"
		}
		return nil, f.refuse(ctx, "hmac_credential", "the hmac scheme signs with the "+
			slotPath(scheme, "id")+" and "+slotPath(scheme, "secret")+" options, and "+
			slotPath(scheme, missing)+" is not set")
	}

	decode, _ := format["decode"].(string)
	key := keyBytes(secret, decode)
	if key == nil {
		return nil, f.refuse(ctx, "hmac_secret", "the "+slotPath(scheme, "secret")+
			" option is not "+decode)
	}

	signparts := partsOf(format["sign"])
	valueparts := partsOf(format["value"])
	hashed := hasPart(signparts, "bodyhash") || hasPart(valueparts, "bodyhash")
	body := []byte{}
	if hashed {
		var kind string
		body, kind = bodyBytes(ctx, fetchdef)
		if "" != kind {
			return nil, f.refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a "+
				kind+" body cannot be hashed without buffering it")
		}
	}

	seam := map[string]any{}
	if testmode {
		seam = map[string]any{"now": core.Option(ctx, core.OPTION["system.now"]),
			"nonce": core.Option(ctx, core.OPTION["system.nonce"])}
	}
	// Without a base, as in a test, the URL is a path alone.
	at, err := url.Parse(fullurl)
	if err != nil {
		at = &url.URL{Path: fullurl}
	}
	method, _ := fetchdef["method"].(string)
	if "" == method {
		method = "GET"
	}
	path := at.EscapedPath()
	if "path+query" == vs.GetProp(format, "path") && "" != at.RawQuery {
		path += "?" + at.RawQuery
	}
	nonce, isnonce := seam["nonce"].(string)
	if !isnonce {
		size, _ := fnumInt(vs.GetPath(format, []any{"nonce", "bytes"}))
		fresh := make([]byte, size)
		_, _ = rand.Read(fresh)
		nonce = encode(fresh, vs.GetPath(format, []any{"nonce", "output"}))
	}
	ms := time.Now().UnixMilli()
	if now, ok := fnumFloat(seam["now"]); ok {
		ms = int64(now * 1000)
	}
	bodyhash := ""
	if hashed {
		bodyhash = encode(digest(vs.GetPath(format, []any{"body", "digest"}), body),
			vs.GetPath(format, []any{"body", "output"}))
	}
	values := map[string]string{
		"method":      strings.ToUpper(method),
		"path":        path,
		"query":       at.RawQuery,
		"host":        at.Host,
		"contenttype": core.HeaderValue(fetchdef["headers"], "content-type"),
		"nonce":       nonce,
		"timestamp":   stamp(ms, vs.GetProp(format, "time")),
		"bodyhash":    bodyhash,
		"id":          id,
	}
	values["signature"] = encode(Hmac(format["digest"], key, []byte(fill(signparts, values))),
		format["output"])

	f.track(&f.Signed)
	header, _ := format["header"].(string)
	signed := make(map[string]any, len(fetchdef))
	for k, v := range fetchdef {
		signed[k] = v
	}
	signed["headers"] = withHeader(fetchdef["headers"], header, fill(valueparts, values))
	return signed, nil
}

func (f *HmacFeature) refuse(ctx *core.Context, code string, why string) error {
	f.track(&f.Refused)
	return ctx.MakeError(code, why)
}

func (f *HmacFeature) track(counter *int) {
	f.mu.Lock()
	*counter++
	f.mu.Unlock()
}

// The client's set's signing scheme; none where it signs no request.
func signingScheme(ctx *core.Context) map[string]any {
	for _, scheme := range core.SetSchemes(core.AuthSet(ctx)) {
		if "hmac" == scheme["kind"] {
			return scheme
		}
	}
	return nil
}

// The signing scheme's format; none where the client authenticates some other way.
func signingFormat(ctx *core.Context) map[string]any {
	return core.ToMapAny(signingScheme(ctx)["hmac"])
}

// Where a caller sets the option a slot of the scheme reads.
func slotPath(scheme map[string]any, slot string) string {
	id := core.SlotId(scheme, slot)
	if "" == id {
		id = slot
	}
	return core.OptionPath(id)
}

func partsOf(raw any) []string {
	list, _ := raw.([]any)
	out := make([]string, len(list))
	for i, part := range list {
		out[i], _ = part.(string)
	}
	return out
}

func hasPart(parts []string, token string) bool {
	for i := 1; i < len(parts); i += 2 {
		if token == parts[i] {
			return true
		}
	}
	return false
}

// The bytes the transport sends, or the kind of a body it would have to buffer.
func bodyBytes(ctx *core.Context, fetchdef map[string]any) ([]byte, string) {
	body := fetchdef["body"]
	if _, ok := body.(io.Reader); ok {
		return nil, "stream"
	}
	if ctx.Spec != nil {
		if _, ok := ctx.Spec.Body.(io.Reader); ok {
			return nil, "stream"
		}
	}
	ctype := core.HeaderValue(fetchdef["headers"], "content-type")
	if "multipart" == vs.GetPath(ctx.Point, []any{"body", "kind"}) ||
		strings.HasPrefix(strings.ToLower(ctype), "multipart/") {
		return nil, "multipart"
	}
	return core.ToBytes(body), ""
}

var hexKey = regexp.MustCompile(`^(?:[0-9a-fA-F]{2})+$`)

func keyBytes(secret string, decode string) []byte {
	switch decode {
	case "hex":
		if !hexKey.MatchString(secret) {
			return nil
		}
		out, _ := hex.DecodeString(secret)
		return out
	case "base64":
		out, err := base64.StdEncoding.DecodeString(secret)
		if err != nil {
			return nil
		}
		return out
	}
	return []byte(secret)
}

func fill(parts []string, values map[string]string) string {
	var out strings.Builder
	for i, part := range parts {
		if 0 == i%2 {
			out.WriteString(part)
		} else {
			out.WriteString(values[part])
		}
	}
	return out.String()
}

func encode(bytes []byte, output any) string {
	switch output {
	case "hex":
		return hex.EncodeToString(bytes)
	case "base64url":
		return base64.RawURLEncoding.EncodeToString(bytes)
	}
	return base64.StdEncoding.EncodeToString(bytes)
}

func stamp(ms int64, format any) string {
	switch format {
	case "unixms":
		return strconv.FormatInt(ms, 10)
	case "iso":
		return time.UnixMilli(ms).UTC().Format("2006-01-02T15:04:05.000Z")
	}
	return strconv.FormatInt(ms/1000, 10)
}

func algorithm(name any) func() hash.Hash {
	if "sha512" == name {
		return sha512.New
	}
	return sha256.New
}

func digest(name any, data []byte) []byte {
	h := algorithm(name)()
	h.Write(data)
	return h.Sum(nil)
}

// Hmac is the signing primitive, exported for the suite's RFC 4231 vector.
func Hmac(name any, key []byte, data []byte) []byte {
	mac := hmac.New(algorithm(name), key)
	mac.Write(data)
	return mac.Sum(nil)
}

// A copy, so the signature never lands in the spec a later attempt starts from.
func withHeader(headers any, name string, value string) map[string]any {
	out := map[string]any{}
	for key, val := range core.ToMapAny(headers) {
		if name != strings.ToLower(key) {
			out[key] = val
		}
	}
	out[name] = value
	return out
}
