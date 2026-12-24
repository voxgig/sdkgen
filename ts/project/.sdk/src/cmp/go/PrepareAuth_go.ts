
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

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  const prefix = authFact.prefix
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({ gomodule, active, where, name, prefix, basic, signed }))
    })
  })
})


type AuthSpec = {
  gomodule: string
  active: boolean
  where: string
  name: string
  prefix: string
  basic: boolean
  signed: boolean
}


function render(spec: AuthSpec): string {

  if (!spec.active) {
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

  // HTTP Basic is header-only by definition (`Authorization: Basic
  // base64(user:pass)`), so the branch is emitted only where it can mean
  // something.
  const withBasic = spec.basic && 'header' === spec.where

  const head = `const credName = "${gostr(credLiteral(spec.where, spec.name))}"
${'cookie' === spec.where ? `const cookieHeader = "cookie"
` : ''}
// The client's auth.name option, when set, replaces the name the API declares.
func authName(ctx *core.Context) string {
	if name, ok := core.Option(ctx, core.OPTION["auth.name"]).(string); ok && name != "" {
		return ${caseFold(spec.where, 'name')}
	}
	return credName
}

${'header' !== spec.where ? '' : `// A header the caller set under the scheme's name in another case is not
// cleared, and goes out.
func ownSpelled(ctx *core.Context, headers map[string]any) bool {
	declared := authName(ctx)
	for key := range headers {
		if lower := strings.ToLower(key); lower == credName || lower == declared {
			return true
		}
	}
	return false
}

`}// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error a 401 or 403 becomes. None where the secrets
// or station feature places the credential, later and perhaps on another thread.
func credentialMark(ctx *core.Context, sent bool) {
	if ctx.Out == nil || core.SecretsActive(ctx) {
		return
	}
${'header' !== spec.where ? '' : `	if !sent && ownSpelled(ctx, ctx.Spec.Headers) {
		return
	}
`}	if sent {
		ctx.Out["credential"] = map[string]any{"sent": sent}
		return
	}
	needs, listed := core.AuthScheme(ctx)["needs"].([]any)
	if !listed {
		needs, _ = ctx.Config["needs"].([]any)
	}
	unset := []any{}
	for _, need := range needs {
		name, _ := need.(string)
		if value, _ := core.OptionAt(ctx, name).(string); "" == value {
			unset = append(unset, need)
		}
	}
	ctx.Out["credential"] = map[string]any{
		"sent": sent, "off": false == core.Option(ctx, core.OPTION["auth.active"]),
		"needs": append([]any{}, needs...), "unset": unset,
	}
}

${cookieHelper(spec.where)}func prepareAuthUtil(ctx *core.Context) (*core.Spec, error) {
	spec := ctx.Spec
	if spec == nil {
		return nil, ctx.MakeError("auth_no_spec",
			"Expected context spec property to be defined.")
	}

	${bagName(spec.where)} := spec.${bagField(spec.where)}
${'header' !== spec.where ? '' : `
	// A call passing the credential header as an argument its operation
	// declares, or in its own headers, sends that value, under the declared
	// or the run-time name.
	declared := authName(ctx)
	own := []any{}
	for _, arg := range callArgs(ctx, "header") {
		wire := strings.ToLower(arg.wire)
		if arg.val != nil && (wire == credName || wire == declared) {
			own = append(own, arg.val)
		}
	}
	if ctx.Ctrl != nil {
		for key, val := range ctx.Ctrl.Headers {
			if lower := strings.ToLower(key); val != nil && (lower == credName || lower == declared) {
				own = append(own, val)
			}
		}
	}
	if 0 < len(own) {
		// A redirect to another origin drops what the registry knows.
		for _, val := range own {
			ctx.Utility.CleanAdd(ctx, vs.Stringify(val))
		}
		credentialMark(ctx, true)
		return spec, nil
	}
`}
	// A client with auth switched off sends no credential.
	if false == core.Option(ctx, core.OPTION["auth.active"]) {
		${clear(spec.where, 'credName')}
		credentialMark(ctx, false)
		return spec, nil
	}

	scheme := core.AuthScheme(ctx)
${signedBlock(spec.signed, spec.where)}${headerPlaced(spec.where) ? `	prefix, _ := core.Option(ctx, core.OPTION["auth.prefix"]).(string)
` : ''}	name := authName(ctx)

	// A credential left under the declared name would travel beside the renamed one.
	if name != credName {
		${clear(spec.where, 'credName')}
	}

	cred, _ := core.SlotOption(ctx, scheme, "").(string)
	sent := "" != cred
`

  const basicBlock = !withBasic ? '' : `
	// HTTP Basic joins the user and the password, base64-encoded. The password
	// may be empty (RFC 7617): Lob, for one, documents the key as the user with
	// a blank password (\`curl -u key:\`).
	if "basic" == scheme["kind"] {
		pass, _ := core.SlotOption(ctx, scheme, "pass").(string)

		if !sent {
			${clear(spec.where, 'name')}
		} else {
			b64 := base64.StdEncoding.EncodeToString([]byte(cred + ":" + pass))
			// The joined, encoded pair is a wire form neither credential's own
			// registration covers.
			ctx.Utility.CleanAdd(ctx, b64)

			// Empty prefix (raw apiKey credential) must not add a leading space.
			if prefix == "" {
				${bagName(spec.where)}[name] = b64
			} else {
				${bagName(spec.where)}[name] = prefix + " " + b64
			}
		}

		credentialMark(ctx, sent)
		return spec, nil
	}
`

  const body = head + basicBlock + `
	if sent {
${place(spec.where, 'name')}
	} else {
		${clear(spec.where, 'name')}
	}

	credentialMark(ctx, sent)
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
const STD_IMPORTS = ['encoding/base64', 'strings']

// The hmac feature writes a signing scheme's credential on each attempt.
function signedBlock(signed: boolean, where: string): string {
  return !signed ? '' : `
	if "hmac" == scheme["kind"] {
		${clear(where, 'credName')}
		return spec, nil
	}
`
}


function stdImports(body: string): string {
  return STD_IMPORTS
    .filter((pkg) => new RegExp('\\b' + pkg.split('/').pop() + '\\.[A-Z]').test(body))
    .map((pkg) => `\t"${pkg}"\n\n`)
    .join('')
}


function credLiteral(where: string, name: string): string {
  return 'header' === where ? String(name).toLowerCase() : String(name)
}


// The bag the credential lands in, per placement. Cookies ride the header
// bag because a cookie IS a header.
function bagName(where: string): string {
  return 'query' === where ? 'query' : 'headers'
}


function bagField(where: string): string {
  return 'query' === where ? 'Query' : 'Headers'
}


// Header names travel lower-cased; query and cookie names are case-sensitive.
function caseFold(where: string, expr: string): string {
  return 'header' === where ? 'strings.ToLower(' + expr + ')' : expr
}


// A cookie has no header of its own: place() writes it into `cookie` as
// `name=value`, so clear() frees that pair, not a header of that name.
function clear(where: string, name: string): string {
  if ('cookie' === where) {
    return `cookieSet(headers, ${name}, nil)`
  }

  return `delete(${bagName(where)}, ${name})`
}


function cookieHelper(where: string): string {
  if ('cookie' !== where) {
    return ''
  }

  return `func cookieSet(headers map[string]any, name string, value any) {
	kept := []string{}

	if existing, ok := headers[cookieHeader].(string); ok && existing != "" {
		kept = cookieKeep(existing, map[string]bool{name: true})
	}

	if value != nil {
		valStr, _ := value.(string)
		kept = append(kept, name+"="+valStr)
	}

	if len(kept) == 0 {
		delete(headers, cookieHeader)
	} else {
		headers[cookieHeader] = strings.Join(kept, "; ")
	}
}

`
}


// Every placement but the query and a cookie goes in a header, with the prefix.
function headerPlaced(where: string): boolean {
  return 'query' !== where && 'cookie' !== where
}


function place(where: string, name: string): string {
  if ('query' === where) {
    return `		query[${name}] = cred`
  }

  if ('cookie' === where) {
    return `		cookieSet(headers, ${name}, cred)`
  }

  return `		// A raw credential (empty prefix, e.g. an apiKey scheme) must go in
		// as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
		if prefix == "" {
			headers[${name}] = cred
		} else {
			headers[${name}] = prefix + " " + cred
		}`
}


function gostr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}


