
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'

import { goModule } from './Language_go'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // The generated source cannot use the `GOMODULE` / `github.com/voxgig/struct`
  // placeholders: those are rewritten by Main's `Copy({from:'tm/go'})`, and
  // this file never travels through that Copy. The real import paths go in
  // here, the same way EntityTypes_go resolves them.
  const gomodule = goModule(model, target.name)

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({ gomodule, suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


type AuthSpec = {
  gomodule: string
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {

  if (spec.suppressed) {
    return `package utility

import (
	"${spec.gomodule}/core"
)

// This SDK is configured with authentication off, so there is no credential
// to place. The function stays in the pipeline because makeSpec calls it
// unconditionally.
func prepareAuthUtil(ctx *core.Context) (*core.Spec, error) {
	spec := ctx.Spec
	if spec == nil {
		return nil, ctx.MakeError("auth_no_spec",
			"Expected context spec property to be defined.")
	}

	return spec, nil
}
`
  }

  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  const body = (cookie ? `const cookieHeader = "cookie"

` : '') + `type placement struct {
	where    string
	declared string
	name     string
	prefix   string
}

type placedName struct {
	where string
	name  string
}

// Where a scheme sends its credential, and under what name. A set of one
// scheme takes the client's auth.name and auth.prefix options, beneath which
// make-options sets the scheme's own.
func placementOf(ctx *core.Context, scheme map[string]any, lone bool) placement {
	auth := core.ToMapAny(scheme["auth"])
	where, _ := auth["in"].(string)
	if "" == where {
		where = "header"
	}
	fold := func(name string) string {
		if "header" == where {
			return strings.ToLower(name)
		}
		return name
	}
	declared, _ := auth["name"].(string)
	at := placement{where: where, declared: fold(declared)}
	at.name = at.declared
	prefix := auth["prefix"]
	if lone {
		if asked, ok := core.Option(ctx, core.OPTION["auth.name"]).(string); ok && "" != asked {
			at.name = fold(asked)
		}
		prefix = core.Option(ctx, core.OPTION["auth.prefix"])
	}
	at.prefix, _ = prefix.(string)
	return at
}

// The names a scheme's credential may sit under: the declared one and the
// client's own; a signature's header, which the hmac feature writes.
func namesOf(ctx *core.Context, scheme map[string]any, lone bool) []placedName {
	if "hmac" == scheme["kind"] {
		name, _ := core.ToMapAny(scheme["hmac"])["header"].(string)
		if "" == name {
			return nil
		}
		return []placedName{{where: "header", name: strings.ToLower(name)}}
	}
	at := placementOf(ctx, scheme, lone)
	return []placedName{{where: at.where, name: at.declared}, {where: at.where, name: at.name}}
}

// Sets the credential under a name, or with none removes it.
func place(ctx *core.Context, where string, name string, value any) {
	spec := ctx.Spec
${query ? `
	if "query" == where {
		if nil == value {
			delete(spec.Query, name)
		} else {
			spec.Query[name] = value
		}
		return
	}
` : ''}${cookie ? `
	// A cookie has no header of its own: its pair sits in the cookie header.
	if "cookie" == where {
		kept := []string{}
		if existing, ok := spec.Headers[cookieHeader].(string); ok && "" != existing {
			kept = cookieKeep(existing, map[string]bool{name: true})
		}
		if text, ok := value.(string); ok {
			kept = append(kept, name+"="+text)
		}
		if 0 == len(kept) {
			delete(spec.Headers, cookieHeader)
		} else {
			spec.Headers[cookieHeader] = strings.Join(kept, "; ")
		}
		return
	}
` : ''}
	if nil == value {
		delete(spec.Headers, name)
	} else {
		spec.Headers[name] = value
	}
}

// What a scheme sends from the options. The secrets feature resolves at the
// transport, after this step, and places what it resolved for the call there:
// a value it held from an earlier call may since have been retracted.
func credential(ctx *core.Context, scheme map[string]any) string {${spec.basic ? `
	// HTTP Basic joins the user and the password, base64-encoded. The password
	// may be empty (RFC 7617): Lob, for one, documents the key as the user with
	// a blank password (\`curl -u key:\`).
	if "basic" == scheme["kind"] {
		user, _ := optionValue(ctx, core.SlotId(scheme, "user")).(string)
		if "" == user {
			return ""
		}
		pass, _ := optionValue(ctx, core.SlotId(scheme, "pass")).(string)
		b64 := base64.StdEncoding.EncodeToString([]byte(user + ":" + pass))
		// The joined, encoded pair is a wire form neither credential's own
		// registration covers.
		ctx.Utility.CleanAdd(ctx, b64)
		return b64
	}
` : ''}
	cred, _ := optionValue(ctx, core.SlotId(scheme, "")).(string)
	return cred
}

func optionValue(ctx *core.Context, id string) any {
	if "" == id {
		return nil
	}
	return core.Option(ctx, core.OPTION[id])
}
${header ? `
// The header names of a set's schemes, declared and the client's own.
func headerNames(ctx *core.Context, schemes []map[string]any) []string {
	out := []string{}
	for _, scheme := range schemes {
		for _, at := range namesOf(ctx, scheme, 1 == len(schemes)) {
			if "header" == at.where {
				out = append(out, at.name)
			}
		}
	}
	return out
}

// A call's own header under a scheme's name is the caller's credential: each
// is registered, since a redirect to another origin drops what the registry knows.
func ownHeaders(ctx *core.Context, schemes []map[string]any) []string {
	named := headerNames(ctx, schemes)
	own := []string{}
	keep := func(name string, val any) {
		if nil != val && slices.Contains(named, name) {
			own = append(own, name)
			ctx.Utility.CleanAdd(ctx, vs.Stringify(val))
		}
	}
	for _, arg := range callArgs(ctx, "header") {
		keep(strings.ToLower(arg.wire), arg.val)
	}
	if nil != ctx.Ctrl {
		for key, val := range ctx.Ctrl.Headers {
			keep(strings.ToLower(key), val)
		}
	}
	return own
}

// The header names the request carries before this step places a credential:
// a caller's header under a scheme's name in another case is not cleared, and
// goes out.
func carriedHeaders(ctx *core.Context) []string {
	out := []string{}
	for key := range ctx.Spec.Headers {
		out = append(out, strings.ToLower(key))
	}
	return out
}
` : ''}
// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
func credentialMark(ctx *core.Context, set map[string]any, lacking []map[string]any,
	carried []string, feature string) {
	if nil == ctx.Out || core.SecretsActive(ctx) {
		return
	}
	lone := 1 == len(core.SetSchemes(set))
	missing := []map[string]any{}
	for _, scheme := range lacking {
		held := false
		for _, at := range namesOf(ctx, scheme, lone) {
			held = held || ("header" == at.where && slices.Contains(carried, at.name))
		}
		if !held {
			missing = append(missing, scheme)
		}
	}
	if 0 == len(missing) {
		if 0 == len(lacking) {
			ctx.Out["credential"] = map[string]any{"sent": true}
		}
		return
	}
	needs := []any{}
	options, _ := set["option"].([]any)
	for _, id := range options {
		if text, ok := id.(string); ok {
			needs = append(needs, core.OptionPath(text))
		}
	}
	theirs := map[string]bool{}
	for _, scheme := range missing {
		for _, id := range core.ToMapAny(scheme["slot"]) {
			if text, ok := id.(string); ok {
				theirs[core.OptionPath(text)] = true
			}
		}
	}
	unset := []any{}
	for _, need := range needs {
		path, _ := need.(string)
		if value, _ := core.OptionAt(ctx, path).(string); theirs[path] && "" == value {
			unset = append(unset, need)
		}
	}
	mark := map[string]any{
		"sent": false, "off": false == core.Option(ctx, core.OPTION["auth.active"]),
		"needs": needs, "unset": unset,
	}
	if "" != feature {
		mark["feature"] = feature
	}
	ctx.Out["credential"] = mark
}

func prepareAuthUtil(ctx *core.Context) (*core.Spec, error) {
	spec := ctx.Spec
	if spec == nil {
		return nil, ctx.MakeError("auth_no_spec",
			"Expected context spec property to be defined.")
	}

	set := core.DeclaredSet(ctx)
	schemes := core.SetSchemes(set)
	lone := 1 == len(schemes)
	off := false == core.Option(ctx, core.OPTION["auth.active"])
	own := ${header ? 'ownHeaders(ctx, schemes)' : '[]string{}'}

	// Every name the API's first set and this set send under is this step's,
	// and what it does not send there goes: a credential left under one would
	// travel beside the set's.
	first := []map[string]any{}
	if sets, _ := ctx.Config["sets"].([]any); 0 < len(sets) {
		first = core.SetSchemes(core.ToMapAny(sets[0]))
	}
	for i, scheme := range append(first, schemes...) {
		for _, at := range namesOf(ctx, scheme, lone && len(first) <= i) {
			if !("header" == at.where && slices.Contains(own, at.name)) {
				place(ctx, at.where, at.name, nil)
			}
		}
	}

	carried := ${header ? 'carriedHeaders(ctx)' : '[]string{}'}
	// A call's own header under the scheme's name is its credential.
	ownCarries := func(scheme map[string]any) bool {
		for _, at := range namesOf(ctx, scheme, lone) {
			if "header" == at.where && slices.Contains(own, at.name) {
				return true
			}
		}
		return false
	}

	// A client with auth switched off sends no credential, and is marked
	// before its set is read.
	marked := off
	lacking := []map[string]any{}
	feature := ""
	for _, scheme := range schemes {
		if off {
			if !ownCarries(scheme) {
				lacking = append(lacking, scheme)
			}
			continue
		}

		if ownCarries(scheme) {
			marked = true
			continue
		}

		// The hmac feature writes the signature on each attempt, after this step.
		if "hmac" == scheme["kind"] {
			if true != core.FeatureOption(ctx, "hmac", "active") {
				marked = true
				lacking = append(lacking, scheme)
				if "" == feature {
					feature = "hmac"
				}
			}
			continue
		}

		marked = true
		at := placementOf(ctx, scheme, lone)
		cred := credential(ctx, scheme)
		if "" == cred {
			lacking = append(lacking, scheme)
			// A token is bought by the secrets feature where the caller holds none.
			if "" == feature && "secrets" == scheme["feature"] {
				feature = "secrets"
			}
		} else if "header" == at.where && "" != at.prefix {
			// A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
			// only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
			place(ctx, at.where, at.name, at.prefix+" "+cred)
		} else {
			place(ctx, at.where, at.name, cred)
		}
	}

	if marked {
		credentialMark(ctx, set, lacking, carried, feature)
	}
	return spec, nil
}
`

  const vsImport = /\bvs\./.test(body) ? `	vs "${spec.gomodule}/utility/struct"

` : ''

  return `package utility

import (
${stdImports(body)}${vsImport}	"${spec.gomodule}/core"
)

` + body
}


// Go rejects an unused import, and which of these the body calls varies by placement.
const STD_IMPORTS = ['encoding/base64', 'slices', 'strings']


function stdImports(body: string): string {
  return STD_IMPORTS
    .filter((pkg) => new RegExp('\\b' + pkg.split('/').pop() + '\\.[A-Z]').test(body))
    .map((pkg) => `\t"${pkg}"\n\n`)
    .join('')
}


export {
  PrepareAuth
}


