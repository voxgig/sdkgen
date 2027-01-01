package feature

import (
	"fmt"
	"io"
	"maps"
	"sort"
	"strings"

	vs "github.com/voxgig/struct"

	"GOMODULE/core"
	"GOMODULE/utility"
)

type ValidateFeature struct {
	BaseFeature
	client  *core.ProjectNameSDK
	options map[string]any
	spec    map[string]any

	request  bool
	response bool
	mode     string
}

func NewValidateFeature() *ValidateFeature {
	return &ValidateFeature{
		BaseFeature: BaseFeature{
			Version: "0.0.1",
			Name:    "validate",
			Active:  true,
		},
	}
}

func (f *ValidateFeature) Init(ctx *core.Context, options map[string]any) {
	f.client = ctx.Client
	f.options = options
	f.Active = foptBool(options, "active", false)

	// DEFAULTS ARE APPLIED HERE, not by the option spec. The model's
	// `config.options` documents them and types them; it does not inject
	// them, because each feature entry in the spec is optional and struct
	// fills in nothing through an optional union.
	f.request = foptBool(options, "request", true)
	f.response = foptBool(options, "response", false)

	f.mode = "throw"
	if "report" == foptStr(options, "mode", "throw") {
		f.mode = "report"
	}

	f.spec = core.ENTITYSPEC
	if foptBool(options, "strict", false) {
		if closed, ok := validateClose(core.ENTITYSPEC).(map[string]any); ok {
			f.spec = closed
		}
	}
}

func (f *ValidateFeature) PreSpec(ctx *core.Context) {
	// A link that the entity's record holds is used with no request of its own.
	if !f.Active || !f.request || (nil != ctx.Transfer && ctx.Transfer.Held) {
		return
	}

	opname := ""
	if ctx.Op != nil {
		opname = ctx.Op.Name
	}

	opspec := f.opSpec(ctx, opname)
	if opspec == nil {
		return
	}

	payload := f.payload(ctx, opname, opspec)
	checked, contenterrs := liftedContent(ctx, opspec, payload)
	errs := f.check(ctx, payload, checked, "request", contenterrs)
	if 0 == len(errs) || "report" == f.mode {
		return
	}

	ctx.Out["spec"] = ctx.MakeError("validate_failed",
		"Invalid "+opname+" request for entity \""+validateEntName(ctx)+"\": "+
			strings.Join(errs, "; "))
}

func (f *ValidateFeature) PreDone(ctx *core.Context) {
	if !f.Active || !f.response {
		return
	}

	espec := f.entitySpec(ctx)
	if espec == nil {
		return
	}

	dataspec, has := espec["data"]
	if !has || dataspec == nil {
		return
	}

	if ctx.Result == nil || ctx.Result.Resdata == nil {
		return
	}

	// A list op returns many records and a load returns one; both are checked
	// against the same record spec, because they are the same entity.
	records, isList := ctx.Result.Resdata.([]any)
	if !isList {
		records = []any{ctx.Result.Resdata}
	}

	errs := []string{}
	for _, record := range records {
		if record == nil {
			continue
		}

		// A NON-OBJECT IS A FAILURE, not something to skip. A load that
		// answered `42` where the entity's spec wants a record must not pass
		// this feature silently - struct rejects it with the field it could
		// not find.
		errs = append(errs, f.check(ctx, validateUnwrap(record), dataspec, "response", nil)...)
	}

	if 0 == len(errs) || "report" == f.mode {
		return
	}

	err := ctx.MakeError("validate_failed",
		"Invalid response for entity \""+validateEntName(ctx)+"\": "+
			strings.Join(errs, "; "))

	ctx.Result.Ok = false
	ctx.Result.Err = err

	// AND THE DATA GOES. The load/update paths copy Result.Resdata into the
	// entity's own state on any non-nil value, BEFORE Done raises - so
	// rejecting the operation while leaving the records in place would leave
	// the caller holding an entity populated from a payload this feature had
	// just declared invalid.
	ctx.Result.Resdata = nil
}

func (f *ValidateFeature) payload(ctx *core.Context, opname string, opspec any) map[string]any {
	body := "create" == opname || "update" == opname || "patch" == opname

	base := ctx.Match
	req := ctx.Reqmatch
	if body {
		base = ctx.Data
		req = ctx.Reqdata
	}

	out := map[string]any{}
	for k, v := range base {
		out[k] = v
	}
	for k, v := range req {
		out[k] = v
	}
	if utility.ThroughHandle(ctx) {
		handlePayload(ctx, opspec, out)
	}

	// `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the record.
	// MakePoint reads it off this same argument and the request transformer
	// drops it before the body is built, so a spec built from the API's own
	// fields will never name it - and under `strict` every custom-action call
	// would be rejected for the one key that made it reachable.
	delete(out, "$action")
	// Nor is `$body`, the raw request body.
	delete(out, "$body")

	if body {
		held, _ := core.BodyForm(out).(map[string]any)
		return utility.CanonicalRequest(ctx.Point, held)
	}

	// A value with a text of its own is that text, but in a query what it holds.
	sent := core.QueryForm(out, ctx.Point)
	for _, kind := range []string{"params", "header", "cookie"} {
		for _, arg := range utility.DeclaredArgs(ctx.Point, kind) {
			if name, _ := vs.GetProp(arg, "name").(string); nil != out[name] {
				sent[name] = core.SentForm(out[name])
			}
		}
	}
	return sent
}

// A call through a handle takes its arguments from the entity's match, which
// may hold one under the name it is sent by. One the spec does not name is
// the slot's own: it is left out, for strict to find no unknown key.
func handlePayload(ctx *core.Context, opspec any, out map[string]any) {
	spec, _ := opspec.(map[string]any)
	for _, kind := range []string{"query", "header", "cookie"} {
		for _, arg := range utility.DeclaredArgs(ctx.Point, kind) {
			name, _ := vs.GetProp(arg, "name").(string)
			orig, _ := vs.GetProp(arg, "orig").(string)
			if val := utility.HandleArg(ctx, ctx.Point, kind, arg); nil != val {
				delete(out, orig)
				delete(out, name)
				if _, named := spec[name]; named {
					out[name] = val
				}
			}
		}
	}
	for _, pd := range core.ParamDefs(ctx.Point) {
		if val := utility.ParamValue(ctx, ctx.Point, pd.Name); nil != val {
			out[pd.Name] = val
		}
	}
}

func (f *ValidateFeature) entitySpec(ctx *core.Context) map[string]any {
	if f.spec == nil {
		return nil
	}
	espec, _ := f.spec[validateEntName(ctx)].(map[string]any)
	return espec
}

func (f *ValidateFeature) check(
	ctx *core.Context, data any, spec any, direction string, prior []string,
) []string {
	collect := vs.ListRefCreate[any]()

	// A spec this port cannot run at all (rather than a payload that fails
	// it) must not take the operation down with it: report it like any other
	// failure and let `mode` decide.
	if _, err := vs.Validate(data, spec, &vs.Injection{Errs: collect}); err != nil &&
		0 == len(collect.List) {
		collect.Append(err.Error())
	}

	errs := append([]string{}, prior...)
	for _, e := range collect.List {
		if s, ok := e.(string); ok {
			errs = append(errs, s)
		}
	}

	if 0 < len(errs) {
		report := fclean(ctx, map[string]any{
			"entity":    validateEntName(ctx),
			"op":        validateOpName(ctx),
			"direction": direction,
			"errs":      errs,
			"data":      data,
		})
		// A sink reads `errs` as a []string, which the copy holds as []any.
		if masked, ok := report["errs"].([]any); ok {
			texts := make([]string, 0, len(masked))
			for _, e := range masked {
				texts = append(texts, fmt.Sprint(e))
			}
			report["errs"] = texts
		}
		fsink(f.options["onInvalid"], report)
	}

	return errs
}

// An operation's spec, and for a call that selects an action what that
// action's own route takes laid over it, in a copy: every client reads the spec.
func (f *ValidateFeature) opSpec(ctx *core.Context, opname string) any {
	spec := f.entitySpec(ctx)
	plain := core.ToMapAny(spec["op"])[opname]
	action, _ := core.ToMapAny(ctx.Point["select"])["$action"].(string)
	own := core.ToMapAny(core.ToMapAny(core.ToMapAny(spec["action"])[opname])[action])
	if nil == plain || nil == own {
		return plain
	}
	laid := maps.Clone(core.ToMapAny(plain))
	maps.Copy(laid, own)
	return laid
}

func validateOpName(ctx *core.Context) string {
	if ctx.Op != nil {
		return ctx.Op.Name
	}
	return ""
}

func validateEntName(ctx *core.Context) string {
	if ctx.Entity != nil {
		if n := ctx.Entity.GetName(); "" != n {
			return n
		}
	}
	if ctx.Op != nil {
		return ctx.Op.Entity
	}
	return ""
}

func validateUnwrap(record any) any {
	if ent, ok := record.(core.Entity); ok && ent != nil {
		if data := ent.Data(); data != nil {
			return data
		}
	}
	return record
}

func validateClose(node any) any {
	switch n := node.(type) {
	case []any:
		out := make([]any, 0, len(n))
		for _, item := range n {
			out = append(out, validateClose(item))
		}
		return out

	case map[string]any:
		keys := make([]string, 0, len(n))
		for k := range n {
			if validateOpenKey != k {
				keys = append(keys, k)
			}
		}
		sort.Strings(keys)

		out := make(map[string]any, len(keys))
		for _, k := range keys {
			out[k] = validateClose(n[k])
		}
		return out
	}

	return node
}

// Built rather than written, so the backticks cannot be lost in an edit.
var validateOpenKey = string(rune(96)) + "$OPEN" + string(rune(96))

// A binary field's value was lifted out of the data before this hook: it is
// checked as file content and described in the payload, never typed as text.
func liftedContent(ctx *core.Context, opspec any, payload map[string]any) (any, []string) {
	names := []string{}
	for name := range ctx.Sources {
		if "$body" != name {
			names = append(names, name)
		}
	}
	if 0 == len(names) {
		return opspec, nil
	}
	sort.Strings(names)
	spec := map[string]any{}
	if given, ok := opspec.(map[string]any); ok {
		for k, v := range given {
			spec[k] = v
		}
	}
	errs := []string{}
	for _, name := range names {
		desc, ok := describeContent(ctx.Sources[name])
		if !ok {
			errs = append(errs, "Expected field "+name+" to be file content (a binary source, "+
				"bytes or a string), but found "+fmt.Sprintf("%T", ctx.Sources[name])+".")
		}
		spec[name] = "`$ANY`"
		payload[name] = desc
	}
	return spec, errs
}

func describeContent(value any) (any, bool) {
	switch v := value.(type) {
	case []any:
		items := []any{}
		for _, item := range v {
			if nil == item {
				continue
			}
			desc, ok := describeContent(item)
			if !ok {
				return nil, false
			}
			items = append(items, desc)
		}
		return items, true
	case []byte:
		return map[string]any{"binary$": "bytes", "size": len(v)}, true
	case string:
		return map[string]any{"binary$": "bytes", "size": len(v)}, true
	case io.Reader:
		return map[string]any{"binary$": "stream"}, true
	}
	if src, ok := core.AsAnySource(value); ok {
		return core.DescribeSource(src), true
	}
	return nil, false
}
