package core

import (
	"encoding/json"
	"fmt"
	"maps"
	"strings"

	vs "github.com/voxgig/struct"
)

type ProjectNameSDK struct {
	Mode     string
	options  map[string]any
	utility  *Utility
	Features []Feature
	rootctx  *Context
	// Builds the file sources a binary field or a raw body takes.
	Binary BinaryMaker
	// The active binary feature, set by its Init.
	binarySeam BinarySeam
	// Signs a redirect hop the transport follows; set by a signing feature.
	Signer func(ctx *Context, fullurl string, fetchdef map[string]any) (map[string]any, error) `json:"-"`
}

func (sdk *ProjectNameSDK) BinarySeam() BinarySeam {
	return sdk.binarySeam
}

func (sdk *ProjectNameSDK) SetBinarySeam(seam BinarySeam) {
	sdk.binarySeam = seam
}

func NewProjectNameSDK(options map[string]any) (*ProjectNameSDK, error) {
	sdk := &ProjectNameSDK{
		Mode:     "live",
		Features: []Feature{},
	}
	sdk.Binary = BinaryMaker{client: sdk}

	sdk.utility = NewUtility()

	config := SharedConfig()

	sdk.rootctx = sdk.utility.MakeContext(map[string]any{
		"client":  sdk,
		"utility": sdk.utility,
		"config":  config,
		"options": options,
		"shared":  map[string]any{},
	}, nil)

	opts, err := sdk.utility.MakeOptions(sdk.rootctx)
	if err != nil {
		return nil, err
	}
	sdk.options = opts

	rootctx := sdk.rootctx

	if true == FeatureOption(rootctx, "test", "active") {
		sdk.Mode = "test"
	}

	// A copy, as the context is the caller's to reach: the client reads its
	// table, and Options() copies the map the table was read from.
	sdk.rootctx.Options = vs.Clone(sdk.options).(map[string]any)

	// Add features in the resolved order (MakeOptions puts an explicit array
	// order first, else defaults to test-first). Ordering matters: the `test`
	// feature installs the base mock transport and the features whose model
	// declares `transport: 'wrap'` wrap whatever is current, so `test`
	// must be added before them to sit at the base of the chain.
	active := func(fname string) bool {
		return true == FeatureOption(rootctx, fname, "active")
	}
	// An extend feature is active by its option, else by its own flag.
	extActive := func(feat Feature) bool {
		if ab, ok := FeatureOption(rootctx, feat.GetName(), "active").(bool); ok {
			return ab
		}
		return feat.GetActive()
	}

	extList, _ := Option(rootctx, OPTION["extend"]).([]any)
	carried := func(fname string) Feature {
		for _, f := range extList {
			if feat, ok := f.(Feature); ok && feat.GetName() == fname {
				return feat
			}
		}
		return nil
	}

	placed := map[Feature]bool{}
	featureorder, _ := Option(rootctx, DERIVED.FeatureOrder).([]string)
	for _, fname := range featureorder {
		if !active(fname) {
			continue
		}
		gen := makeFeature(fname)
		// An active name with no generated class is legal when an
		// extend-supplied instance carries that name (station's adopt
		// path): the instance takes the slot the order gives its name.
		if gen == nil || gen.GetName() != fname {
			if feat := carried(fname); feat != nil {
				placed[feat] = true
				sdk.utility.FeatureAdd(sdk.rootctx, feat)
				continue
			}
		}
		sdk.utility.FeatureAdd(sdk.rootctx, gen)
	}

	for _, f := range extList {
		if feat, ok := f.(Feature); ok && !placed[feat] && extActive(feat) {
			sdk.utility.FeatureAdd(sdk.rootctx, feat)
		}
	}

	// The check of a request to another origin sits on the base transport,
	// then signers, wherever they sit in the order, then the rest.
	role := func(f Feature) any {
		return vs.GetPath(config, []any{"feature", f.GetName(), "transport"})
	}
	rest, signers := []Feature{}, []Feature{}
	for _, f := range sdk.Features {
		if "sign" == role(f) {
			signers = append(signers, f)
		} else {
			rest = append(rest, f)
		}
	}
	at := 0
	for i, f := range rest {
		if "base" == role(f) {
			at = i + 1
		}
	}
	for _, f := range rest[:at] {
		sdk.utility.FeatureInit(sdk.rootctx, f)
	}
	sdk.utility.Fetcher = sdk.utility.BareGuard(sdk.utility.Fetcher)
	for _, f := range append(append([]Feature{}, signers...), rest[at:]...) {
		sdk.utility.FeatureInit(sdk.rootctx, f)
	}

	sdk.utility.FeatureHook(sdk.rootctx, "PostConstruct")

	return sdk, nil
}

// The client holds the credential in its options, so a print or a JSON dump
// carries the name alone. Value receivers: a dereferenced client prints the
// same way.
func (sdk ProjectNameSDK) String() string {
	return "ProjectName " + vs.Jsonify(map[string]any{"name": "ProjectName"},
		map[string]any{"indent": 0})
}

func (sdk ProjectNameSDK) GoString() string {
	return sdk.String()
}

func (sdk ProjectNameSDK) MarshalJSON() ([]byte, error) {
	return json.Marshal(map[string]any{"name": "ProjectName"})
}

func (sdk *ProjectNameSDK) Options() map[string]any {
	out := vs.Clone(sdk.options)
	if om, ok := out.(map[string]any); ok {
		return om
	}
	return map[string]any{}
}

func (sdk *ProjectNameSDK) GetUtility() *Utility {
	return CopyUtility(sdk.utility)
}

func (sdk *ProjectNameSDK) GetRootCtx() *Context {
	return sdk.rootctx
}

func (sdk *ProjectNameSDK) Prepare(fetchargs map[string]any) (map[string]any, error) {
	utility := sdk.utility

	fetchargs, err := DirectArgs(fetchargs)
	if err != nil {
		return nil, sdk.rootctx.MakeError("request_args_invalid", err.Error())
	}

	ctx := utility.MakeContext(map[string]any{
		"opname": "prepare",
		"ctrl":   DirectCtrl(fetchargs),
	}, sdk.rootctx)
	ctx.Out["direct"] = map[string]any{"query": fetchargs["query"], "path": fetchargs["path"]}

	path, _ := vs.GetProp(fetchargs, "path").(string)
	method, _ := vs.GetProp(fetchargs, "method").(string)
	if method == "" {
		method = "GET"
	}
	method = strings.ToUpper(method)

	if !Allows(Option(ctx, DERIVED.AllowMethod), method) {
		allowMethod := AllowText(Option(ctx, OPTION["allow.method"]))
		return nil, ctx.MakeError("spec_method_allow", "Method \""+method+
			"\" not allowed by SDK option "+OptionPath("allow.method")+" value: \""+allowMethod+"\"")
	}

	params := utility.DirectParams(ctx, path, ToMapAny(vs.GetProp(fetchargs, "params")))
	query := map[string]any{}
	maps.Copy(query, ToMapAny(vs.GetProp(fetchargs, "query")))

	headers := utility.PrepareHeaders(ctx)

	base, _ := Option(ctx, OPTION["base"]).(string)
	prefix, _ := Option(ctx, OPTION["path.prefix"]).(string)
	suffix, _ := Option(ctx, OPTION["path.suffix"]).(string)

	ctx.Spec = NewSpec(map[string]any{
		"base":    base,
		"prefix":  prefix,
		"suffix":  suffix,
		"path":    path,
		"method":  method,
		"params":  params,
		"query":   query,
		"headers": headers,
		"body":    vs.GetProp(fetchargs, "body"),
		"step":    "start",
	})

	// A raw request has no point to declare its response type, so it asks
	// for the JSON it reads: an API that negotiates on Accept otherwise
	// answers in its own default format. A caller's own accept wins.
	hasAccept := false
	for k := range ctx.Spec.Headers {
		if strings.ToLower(k) == "accept" {
			hasAccept = true
			break
		}
	}
	if !hasAccept {
		ctx.Spec.Headers["accept"] = "application/json"
	}

	if _, err := utility.PrepareAuth(ctx); err != nil {
		return nil, err
	}

	return utility.MakeFetchDef(ctx)
}

// Raw endpoint access is operator-controllable, like every entity op.
// Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
// either one reaches the same endpoint.
func (sdk *ProjectNameSDK) Direct(fetchargs map[string]any) (map[string]any, error) {
	if !sdk.opAllowed("direct") {
		return sdk.opDenied("direct"), nil
	}

	return sdk.rawRequest(fetchargs)
}

// Is this raw-access op permitted by the SDK's allow.op option?
func (sdk *ProjectNameSDK) opAllowed(op string) bool {
	return Allows(Option(sdk.rootctx, DERIVED.AllowOp), op)
}

func (sdk *ProjectNameSDK) opDenied(op string) map[string]any {
	allowOp := AllowText(Option(sdk.rootctx, OPTION["allow.op"]))
	return map[string]any{
		"ok": false,
		"err": fmt.Errorf("ProjectNameSDK: %s: operation not allowed by"+
			" SDK option %s value: \"%s\"", op, OptionPath("allow.op"), allowOp),
	}
}

// Ungated request path shared by Direct and Graphql, each of which checks
// its own allow.op token first. Unexported, rather than a flag on fetchargs:
// a caller-supplied marker would let anyone opt straight back out of the
// gate by passing it.
func (sdk *ProjectNameSDK) rawRequest(fetchargs map[string]any) (map[string]any, error) {
	utility := sdk.utility

	fetchargs, err := DirectArgs(fetchargs)
	if err != nil {
		return map[string]any{
			"ok":  false,
			"err": sdk.rootctx.MakeError("request_args_invalid", err.Error()),
		}, nil
	}

	fetchdef, err := sdk.Prepare(fetchargs)
	if err != nil {
		return map[string]any{"ok": false, "err": sdk.cleanErr(sdk.rootctx, err)}, nil
	}

	ctx := utility.MakeContext(map[string]any{
		"opname": "direct",
		"ctrl":   DirectCtrl(fetchargs),
	}, sdk.rootctx)
	ctx.Out["direct"] = map[string]any{"query": fetchargs["query"], "path": fetchargs["path"]}

	url, _ := fetchdef["url"].(string)
	fetched, fetchErr := utility.Fetcher(ctx, url, fetchdef)

	if fetchErr != nil {
		// A transport may return an answer beside its error.
		if fm, ok := fetched.(map[string]any); ok {
			LetGo(fm["stream"], fm["body"])
		}
		return map[string]any{"ok": false, "err": sdk.cleanErr(ctx, fetchErr)}, nil
	}

	if fetched == nil {
		return map[string]any{
			"ok":  false,
			"err": ctx.MakeError("direct_no_response", "response: undefined"),
		}, nil
	}

	if fm, ok := fetched.(map[string]any); ok {
		status := ToInt(vs.GetProp(fm, "status"))
		headers := vs.GetProp(fm, "headers")

		// No-body responses (204, 304) and explicit zero content-length
		// must skip JSON parsing — calling json() on an empty body errors.
		var contentLength string
		if hm, ok := headers.(map[string]any); ok {
			if cl, ok := hm["content-length"]; ok {
				contentLength = fmt.Sprintf("%v", cl)
			}
		}
		noBody := status == 204 || status == 304 || contentLength == "0"
		events := IsEventStream(status, headers)

		var jsonData any
		var bodyErr error
		jsonFunc, reads := vs.GetProp(fm, "json").(func() any)
		reads = reads && !noBody && HasBody(fm)
		if !noBody {
			if reads {
				jsonData = jsonFunc()
			}
			if unreadable, _ := vs.GetProp(fm, "unreadable").(bool); unreadable && !events {
				var failed error
				if status < 200 || status >= 300 {
					failed = ctx.MakeError("request_status",
						fmt.Sprintf("request: %d: %v", status, vs.GetProp(fm, "statusText")))
				}
				bodyErr = UnreadableBody(ctx, status, headers, vs.GetProp(fm, "body"),
					fetchdef["headers"], failed)
			}
		}
		// An answer whose body Direct does not read is let go.
		if !reads {
			LetGo(fm["stream"], fm["body"])
		}

		out := map[string]any{
			"ok":      bodyErr == nil && status >= 200 && status < 300,
			"status":  status,
			"headers": headers,
			"data":    jsonData,
		}
		// Bytes are not text: decoding them would invent characters.
		text, isText := vs.GetProp(fm, "body").(string)
		if noBody {
			text, isText = "", true
		}
		if isText && !IsBinaryResponse(nil, HeaderValue(headers, "content-type")) {
			out["text"] = text
		}
		if isText && events && jsonData == nil {
			out["data"] = text
		}
		if bodyErr != nil {
			if coded, ok := bodyErr.(*ProjectNameError); ok {
				coded.Status = status
			}
			out["err"] = sdk.cleanErr(ctx, bodyErr)
		}
		return out, nil
	}

	return map[string]any{"ok": false, "err": ctx.MakeError("direct_invalid", "invalid response type")}, nil
}

// A raw request returns its error rather than passing it through MakeError.
func (sdk *ProjectNameSDK) cleanErr(ctx *Context, err error) error {
	if cleaned, ok := sdk.utility.Clean(ctx, err).(error); ok {
		return cleaned
	}
	return err
}

func (sdk *ProjectNameSDK) Graphql(
	query string, variables map[string]any, ctrl map[string]any,
) (map[string]any, error) {
	if !sdk.opAllowed("graphql") {
		return sdk.opDenied("graphql"), nil
	}

	if variables == nil {
		variables = map[string]any{}
	}
	if ctrl == nil {
		ctrl = map[string]any{}
	}

	res, err := sdk.rawRequest(map[string]any{
		"method":  "POST",
		"headers": map[string]any{"content-type": "application/json"},
		"body":    map[string]any{"query": query, "variables": variables},
		"ctrl":    ctrl,
	})

	if err != nil {
		return res, err
	}

	// Errors are read BEFORE any status check: a GraphQL parse or validation
	// failure comes back as HTTP 400 carrying the standard { errors: [...] }
	// body, and returning early on the status would discard the server's own
	// diagnostics.
	errors, _ := vs.GetPath(res, []any{"data", "errors"}).([]any)

	if 0 < len(errors) {
		msg, _ := vs.GetProp(errors[0], "message").(string)
		if msg == "" {
			msg = "graphql error"
		}
		failed := sdk.rootctx.MakeError(GraphqlErrorCode(errors[0]), "ProjectNameSDK: graphql: "+msg)
		failed.Status, _ = res["status"].(int)
		res["ok"] = false
		res["err"] = sdk.cleanErr(sdk.rootctx, failed)
		res["graphql"] = errors
	}

	return res, nil
}

// <[SLOT]>
func TestSDK(testopts map[string]any, sdkopts map[string]any) *ProjectNameSDK {
	if sdkopts == nil {
		sdkopts = map[string]any{}
	}
	sdkopts = vs.Clone(sdkopts).(map[string]any)

	if testopts == nil {
		testopts = map[string]any{}
	}
	testopts = vs.Clone(testopts).(map[string]any)
	testopts["active"] = true

	vs.SetPath(sdkopts, OptionPath("feature")+".test", map[string]any{})
	for key, val := range testopts {
		vs.SetPath(sdkopts, FeaturePath("test", key), val)
	}

	sdk, err := NewProjectNameSDK(sdkopts)
	if err != nil {
		// Test mode fills every server variable, so only a custom makeOptions refuses.
		panic(err)
	}
	sdk.Mode = "test"

	return sdk
}
