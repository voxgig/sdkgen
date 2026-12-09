
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
  targetFeatures,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const schemes = fact(model.main[KIT], 'schemes')

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({
        pkg: model.const.Name.toLowerCase() + '_sdk',
        Name: model.const.Name,
        active: !authFact.suppressed,
        where: authFact.in,
        name: authFact.name,
        basic: authFact.basic || schemes.some((s: any) => 'basic' === s.kind),
        signed: schemes.some((s: any) => 'hmac' === s.kind),
        prefix: authFact.prefix,
        secrets: null != targetFeatures(model, target).secrets,
      }))
    })
  })
})


type AuthSpec = {
  pkg: string
  Name: string
  active: boolean
  where: string
  name: string
  basic: boolean
  signed: boolean
  prefix: string
  secrets: boolean
}


function render(spec: AuthSpec): string {
  const head = `# ${spec.Name} SDK utility: prepare_auth

from __future__ import annotations
from typing import TYPE_CHECKING, Any
`

  // NO AUTH AT ALL - the auth fact says it is suppressed. The SDK gets a prepare_auth that is
  // honest about it rather than one that pops a header nobody set;
  // voxgig_struct is not imported, because nothing here reads an option.
  if (!spec.active) {
    return head + typed(spec) + `

# This SDK is configured with authentication off, so there is no credential
# to place. The function stays in the pipeline because make_spec calls it
# unconditionally.
def prepare_auth_util(ctx: ${spec.Name}Context) -> tuple[${spec.Name}Spec | None, Any]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("auth_no_spec",
            "Expected context spec property to be defined.")

    return spec, None
`
  }

  if ('query' === spec.where) return renderQuery(spec, head)
  if ('cookie' === spec.where) return renderCookie(spec, head)

  return renderHeader(spec, head)
}


function renderHeader(spec: AuthSpec, head: string): string {
  return head + (spec.basic ? `import base64
` : '') + `from ${spec.pkg}.utility.voxgig_struct import voxgig_struct as vs
from ${spec.pkg}.utility.make_options import secrets_active
from ${spec.pkg}.utility.param import call_args
` + typed(spec) + `

HEADER_AUTH = ${pystr(headerName(spec.name))}
OPTION_APIKEY = "apikey"
` + (spec.basic ? `OPTION_SECRET = "secret"
` : '') + `NOT_FOUND = "__NOTFOUND__"

` + authName('HEADER_AUTH', true) + credentialFn(spec) + markFn(spec) + `
def prepare_auth_util(ctx: ${spec.Name}Context) -> tuple[${spec.Name}Spec | None, Any]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("auth_no_spec",
            "Expected context spec property to be defined.")

    headers = spec.headers
    options = ctx.client.options_map()

    # A call passing the credential header as an argument its operation
    # declares sends that value, under the declared or the run-time name.
    named = (HEADER_AUTH, _auth_name(options))
    own = [val for _name, orig, val in call_args(ctx, "header")
           if val is not None and orig.lower() in named]
    if own:
        # A redirect to another origin drops what the registry knows.
        for val in own:
            ctx.utility.clean_add(ctx, vs.stringify(val))
        _credential_mark(ctx, options, True)
        return spec, None

    # Public APIs that need no auth omit the options.auth block entirely.
    if options.get("auth") is None:
        headers.pop(HEADER_AUTH, None)
        _credential_mark(ctx, options, False)
        return spec, None
` + signedBlock(spec, 'headers.pop(HEADER_AUTH, None)') + `
    name = _auth_name(options)

    # A credential left under the declared name would travel beside the renamed one.
    if name != HEADER_AUTH:
        headers.pop(HEADER_AUTH, None)

    apikey = ${credentialRead(spec)}
` + basicBlock(spec) + `
    sent = not (
        (isinstance(apikey, str) and apikey == NOT_FOUND)
        or apikey is None
        or apikey == ""
    )
    if sent:
        auth_prefix = ""
        ap = vs.getpath(options, "auth.prefix")
        if isinstance(ap, str):
            auth_prefix = ap
        apikey_val = ""
        if isinstance(apikey, str):
            apikey_val = apikey
        # Empty prefix (raw apiKey credential) must not add a leading space.
        headers[name] = (
            auth_prefix + " " + apikey_val if auth_prefix else apikey_val
        )
    else:
        headers.pop(name, None)

    _credential_mark(ctx, options, sent)
    return spec, None
`
}


// HTTP Basic is header-only by definition: the scheme is
// `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
// query parameter or a cookie, so the branch is emitted only where it can
// mean something — and only when the model says the scheme IS basic, so an
// ordinary bearer SDK carries no dead code.
function basicBlock(spec: AuthSpec): string {
  if (!spec.basic) return ''

  return `
    # True HTTP Basic Auth joins the two credentials, base64-encoded - a single
    # token in the header (the branch below) can never authenticate against
    # an API that actually checks \`Authorization: Basic base64(user:pass)\`.
    # The password may be empty (RFC 7617): Lob, for one, documents the key as
    # the user with a blank password (\`curl -u key:\`).
    if vs.getpath(options, "auth.basic") is True:
        secret = vs.getprop(options, OPTION_SECRET, NOT_FOUND)
        no_apikey = (
            (isinstance(apikey, str) and apikey == NOT_FOUND)
            or apikey is None
            or apikey == ""
        )
        no_secret = (
            (isinstance(secret, str) and secret == NOT_FOUND)
            or secret is None
            or secret == ""
        )

        if no_apikey:
            headers.pop(name, None)
        else:
            auth_prefix = ""
            ap = vs.getpath(options, "auth.prefix")
            if isinstance(ap, str):
                auth_prefix = ap
            b64 = base64.b64encode(
                (str(apikey) + ":" + ("" if no_secret else str(secret))).encode("utf-8")
            ).decode("ascii")
            # The joined, encoded pair is a wire form neither credential's
            # own registration covers.
            ctx.utility.clean_add(ctx, b64)
            headers[name] = (
                auth_prefix + " " + b64 if auth_prefix else b64
            )

        _credential_mark(ctx, options, not no_apikey)
        return spec, None
`
}


// The hmac feature writes a signing scheme's credential on each attempt.
function signedBlock(spec: AuthSpec, clear: string): string {
  return !spec.signed ? '' : `
    if "hmac" == vs.getpath(options, "__derived__.scheme.kind"):
        ${clear}
        return spec, None
`
}


function renderQuery(spec: AuthSpec, head: string): string {
  return head + `from ${spec.pkg}.utility.voxgig_struct import voxgig_struct as vs
from ${spec.pkg}.utility.make_options import secrets_active
` + typed(spec) + `
QUERY_AUTH = ${pystr(spec.name)}
OPTION_APIKEY = "apikey"
NOT_FOUND = "__NOTFOUND__"

` + authName('QUERY_AUTH', false) + credentialFn(spec) + markFn(spec) + `
def prepare_auth_util(ctx: ${spec.Name}Context) -> tuple[${spec.Name}Spec | None, Any]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("auth_no_spec",
            "Expected context spec property to be defined.")

    query = spec.query
    options = ctx.client.options_map()

    # Public APIs that need no auth omit the options.auth block entirely.
    if options.get("auth") is None:
        query.pop(QUERY_AUTH, None)
        _credential_mark(ctx, options, False)
        return spec, None
` + signedBlock(spec, 'query.pop(QUERY_AUTH, None)') + `
    name = _auth_name(options)

    # A credential left under the declared name would travel beside the renamed one.
    if name != QUERY_AUTH:
        query.pop(QUERY_AUTH, None)

    apikey = ${credentialRead(spec)}

    sent = not (
        (isinstance(apikey, str) and apikey == NOT_FOUND)
        or apikey is None
        or apikey == ""
    )
    if sent:
        apikey_val = ""
        if isinstance(apikey, str):
            apikey_val = apikey
        # NO PREFIX IN A QUERY STRING. \`?${spec.name}=Bearer%20abc\` is not a
        # thing any API reads: the prefix is a header convention, so it is
        # dropped here deliberately rather than silently concatenated.
        query[name] = apikey_val
    else:
        query.pop(name, None)

    _credential_mark(ctx, options, sent)
    return spec, None
`
}


function renderCookie(spec: AuthSpec, head: string): string {
  return head + `from ${spec.pkg}.utility.voxgig_struct import voxgig_struct as vs
from ${spec.pkg}.utility.make_options import secrets_active
from ${spec.pkg}.utility.prepare_headers import cookie_keep
` + typed(spec) + `

COOKIE_HEADER = "cookie"
COOKIE_AUTH = ${pystr(spec.name)}
OPTION_APIKEY = "apikey"
NOT_FOUND = "__NOTFOUND__"

` + authName('COOKIE_AUTH', false) + credentialFn(spec) + markFn(spec) + `
def _cookies_without_cred(headers: dict[str, Any], name: str) -> str:
    """The cookie header minus the named pair, every other cookie untouched."""
    existing = headers.get(COOKIE_HEADER)
    if not isinstance(existing, str) or existing == "":
        return ""

    return "; ".join(cookie_keep(existing, [name]))


def _apply_cookie(headers: dict[str, Any], name: str, value: str | None) -> None:
    """Set (value) or remove (None) the named pair, leaving the rest in place.

    Splicing rather than assigning also makes this idempotent: a retried
    request cannot end up with the credential in the header twice.
    """
    rest = _cookies_without_cred(headers, name)

    if value is None:
        if rest == "":
            headers.pop(COOKIE_HEADER, None)
        else:
            headers[COOKIE_HEADER] = rest
        return

    pair = name + "=" + value
    headers[COOKIE_HEADER] = rest + "; " + pair if rest else pair


def prepare_auth_util(ctx: ${spec.Name}Context) -> tuple[${spec.Name}Spec | None, Any]:
    spec = ctx.spec
    if spec is None:
        return None, ctx.make_error("auth_no_spec",
            "Expected context spec property to be defined.")

    headers = spec.headers
    options = ctx.client.options_map()

    # Public APIs that need no auth omit the options.auth block entirely.
    if options.get("auth") is None:
        _apply_cookie(headers, COOKIE_AUTH, None)
        _credential_mark(ctx, options, False)
        return spec, None
` + signedBlock(spec, '_apply_cookie(headers, COOKIE_AUTH, None)') + `
    name = _auth_name(options)

    # A credential left under the declared name would travel beside the renamed one.
    if name != COOKIE_AUTH:
        _apply_cookie(headers, COOKIE_AUTH, None)

    apikey = ${credentialRead(spec)}

    sent = not (
        (isinstance(apikey, str) and apikey == NOT_FOUND)
        or apikey is None
        or apikey == ""
    )
    if sent:
        apikey_val = ""
        if isinstance(apikey, str):
            apikey_val = apikey
        # NO PREFIX IN A COOKIE either - a cookie carries a bare
        # \`name=value\` pair, not a header's scheme-prefixed credential.
        _apply_cookie(headers, name, apikey_val)
    else:
        _apply_cookie(headers, name, None)

    _credential_mark(ctx, options, sent)
    return spec, None
`
}


function typed(spec: AuthSpec): string {
  return `
if TYPE_CHECKING:
    from ${spec.pkg}.core.context import ${spec.Name}Context
    from ${spec.pkg}.core.spec import ${spec.Name}Spec
`
}


// The client's `auth.name` option, when set, replaces the declared name; a
// header name travels lower-cased.
function authName(declared: string, header: boolean): string {
  return `
def _auth_name(options: dict[str, Any]) -> str:
    name = vs.getpath(options, "auth.name")
    if isinstance(name, str) and name != "":
        return ${header ? 'name.lower()' : 'name'}
    return ${declared}

`
}


function credentialRead(spec: AuthSpec): string {
  return spec.secrets ? '_credential(ctx.client, options)' :
    'vs.getprop(options, OPTION_APIKEY, NOT_FOUND)'
}


function credentialFn(spec: AuthSpec): string {
  return !spec.secrets ? '' : `
def _credential(client: Any, options: dict[str, Any]) -> Any:
    """What the secrets feature resolved or bought, else what the caller set."""
    secrets = getattr(client, "_secrets", None)
    held = None if secrets is None else secrets.credential()
    if isinstance(held, str) and "" != held:
        return held
    return vs.getprop(options, OPTION_APIKEY, NOT_FOUND)

`
}


// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error of a 401 or 403. None where the secrets
// feature places the credential, later and perhaps on another thread.
function markFn(spec: AuthSpec): string {
  const header = 'header' === spec.where
  return (!header ? '' : `
# A header the caller set under the scheme's name in another case is not
# cleared, and goes out.
def _own_spelled(headers: Any, options: dict[str, Any]) -> bool:
    named = (HEADER_AUTH, _auth_name(options))
    return isinstance(headers, dict) and any(str(key).lower() in named for key in headers)

`) + `
def _credential_mark(ctx: ${spec.Name}Context, options: dict[str, Any], sent: bool) -> None:
    if not isinstance(getattr(ctx, "out", None), dict) or secrets_active(options):
        return
` + (!header ? '' : `    if not sent and _own_spelled(ctx.spec.headers, options):
        return
`) + `    if sent:
        ctx.out["credential"] = {"sent": True}
        return
    needs = vs.getpath(options, "__derived__.scheme.needs")
    if not isinstance(needs, list):
        needs = vs.getprop(ctx.config, "needs")
    needs = list(needs) if isinstance(needs, list) else []
    unset = [need for need in needs if not isinstance(options.get(need), str) or "" == options.get(need)]
    ctx.out["credential"] = {"sent": False, "off": options.get("auth") is None,
                             "needs": needs, "unset": unset}

`
}


function headerName(name: string): string {
  return String(name).toLowerCase()
}


function pystr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


export {
  PrepareAuth
}
