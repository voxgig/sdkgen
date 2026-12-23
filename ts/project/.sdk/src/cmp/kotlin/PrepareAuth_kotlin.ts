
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


import { kotlinPackage } from './utility_kotlin'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const kotlinpackage = kotlinPackage(model)

  const where = authFact.in

  const resolved = authFact.name
  const name = 'header' === where ? resolved.toLowerCase() : resolved

  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  const prefix = authFact.prefix

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({
        kotlinpackage,
        suppressed: authFact.suppressed,
        where,
        name,
        basic,
        signed,
        prefix,
      }))
    })
  })
})


type AuthSpec = {
  kotlinpackage: string
  suppressed: boolean
  where: string
  name: string
  basic: boolean
  signed: boolean
  prefix: string
}


function render(spec: AuthSpec): string {
  if (spec.suppressed) {
    return head(spec) + `import ${spec.kotlinpackage}.core.Context
import ${spec.kotlinpackage}.core.Spec

// This SDK is built with authentication off, so there is no credential
// to place. The function stays in the pipeline because Register
// binds it unconditionally and MakeSpec calls it on every request, and a
// missing spec is still the same error it always was.
fun prepareAuth(ctx: Context): Spec {
  return ctx.spec
    ?: throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")
}
`
  }

  if ('query' === spec.where) return renderQuery(spec)
  if ('cookie' === spec.where) return renderCookie(spec)

  return renderHeader(spec)
}


function head(spec: AuthSpec): string {
  return `package ${spec.kotlinpackage}.utility

`
}


const SKIP = `  val skip = cred == null || "" == cred
`


// HEADER. The body is the deleted \`fun prepareAuth\` from
// tm/kotlin/utility/Prepare.kt, character for character, for a scheme that
// resolves to the defaults (header / Authorization -> "authorization") and
// is not HTTP Basic. Only the constant's VALUE moves with the model, plus
// the Basic block, which is emitted only for a Basic scheme.
function renderHeader(spec: AuthSpec): string {
  const basicBranch = spec.basic

  return head(spec) + (basicBranch ? `import java.util.Base64

` : '') + `import ${spec.kotlinpackage}.core.Context
import ${spec.kotlinpackage}.core.Spec
import ${spec.kotlinpackage}.utility.struct.Struct

private const val HEADER_AUTH = "${ktstr(spec.name)}"
` + authName('HEADER_AUTH', true) + `
fun prepareAuth(ctx: Context): Spec {
  val spec = ctx.spec
    ?: throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

  val headers = spec.headers

  // A call passing the credential header as an argument its operation
  // declares sends that value, under the declared or the run-time name.
  val declared = prepareAuthName(ctx)
  val own = callArgs(ctx, "header").filter { it.v != null &&
      it.wire.lowercase().let { w -> w == HEADER_AUTH.lowercase() || w == declared } }
    .map { it.v }.toMutableList()
  // A call's own header of that name is the caller's credential too.
  ctx.ctrl.headers?.forEach { (key, value) ->
    if (value != null && key.lowercase().let { k -> k == HEADER_AUTH.lowercase() || k == declared }) {
      own.add(value)
    }
  }
  if (own.isNotEmpty()) {
    // A redirect to another origin drops what the registry knows.
    own.forEach { ctx.utility!!.cleanAdd(ctx, Struct.stringify(it)) }
    credentialMark(ctx, true)
    return spec
  }

  // A client with auth switched off sends no credential.
  if (false == Option.option(ctx, Option.OPTION["auth.active"])) {
    credentialMark(ctx, false)
    return spec
  }

  val scheme = Option.authScheme(ctx)
` + signedBlock(spec.signed, '') + `
  val name = prepareAuthName(ctx)

  val cred = Option.slotOption(ctx, scheme)
` + basicBlock(spec) + `
` + SKIP + `
  if (!skip) {
    var authPrefix = ""
    val ap = Option.option(ctx, Option.OPTION["auth.prefix"])
    if (ap is String) {
      authPrefix = ap
    }
    val credVal = if (cred is String) cred else ""
` + unspell(4) + `    // Empty prefix (raw apiKey credential) must not add a leading space.
    if ("" == authPrefix) {
      headers[name] = credVal
    } else {
      headers[name] = "\$authPrefix \$credVal"
    }
  }

  credentialMark(ctx, !skip)
  return spec
}
`
}


function basicBlock(spec: AuthSpec): string {
  if (!spec.basic) return ''

  return `
  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if ("basic" == scheme?.get("kind")) {
    val pass = Option.slotOption(ctx, scheme, "pass")
    val none = cred == null || "" == cred

    if (!none) {
      var basicPrefix = ""
      val bp = Option.option(ctx, Option.OPTION["auth.prefix"])
      if (bp is String) {
        basicPrefix = bp
      }
      val b64 = Base64.getEncoder().encodeToString(
        (cred.toString() + ":" + (pass?.toString() ?: "")).toByteArray(Charsets.UTF_8))
      // The joined, encoded pair is a wire form neither credential's own
      // registration covers.
      ctx.utility!!.cleanAdd(ctx, b64)
` + unspell(6) + `      if ("" == basicPrefix) {
        headers[name] = b64
      } else {
        headers[name] = "\$basicPrefix \$b64"
      }
    }

    credentialMark(ctx, !none)
    return spec
  }
`
}


function renderQuery(spec: AuthSpec): string {
  return head(spec) + `import ${spec.kotlinpackage}.core.Context
import ${spec.kotlinpackage}.core.Spec

private const val QUERY_AUTH = "${ktstr(spec.name)}"
` + authName('QUERY_AUTH', false) + `
fun prepareAuth(ctx: Context): Spec {
  val spec = ctx.spec
    ?: throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

  val query = spec.query

  // A client with auth switched off sends no credential.
  if (false == Option.option(ctx, Option.OPTION["auth.active"])) {
    query.remove(QUERY_AUTH)
    credentialMark(ctx, false)
    return spec
  }

  val scheme = Option.authScheme(ctx)
` + signedBlock(spec.signed, 'query.remove(QUERY_AUTH)') + `
  val name = prepareAuthName(ctx)

  // A credential left under the declared name would travel beside the renamed one.
  if (name != QUERY_AUTH) {
    query.remove(QUERY_AUTH)
  }

  val cred = Option.slotOption(ctx, scheme)

` + SKIP + `
  if (skip) {
    query.remove(name)
  } else {
    val credVal = if (cred is String) cred else ""
    // NO PREFIX IN A QUERY STRING. \`?${spec.name}=Bearer%20abc\` is not a
    // thing any API reads; the prefix is a header convention, so
    // options.auth.prefix is dropped here deliberately rather than silently
    // concatenated.
    query[name] = credVal
  }

  credentialMark(ctx, !skip)
  return spec
}
`
}


function renderCookie(spec: AuthSpec): string {
  return head(spec) + `import ${spec.kotlinpackage}.core.Context
import ${spec.kotlinpackage}.core.Spec

private const val COOKIE_HEADER = "cookie"
private const val COOKIE_AUTH = "${ktstr(spec.name)}"
` + authName('COOKIE_AUTH', false) + `
// The cookie header minus the named pair, every other cookie untouched.
private fun cookiesWithoutCred(headers: MutableMap<String, Any?>, name: String): String {
  val existing = headers[COOKIE_HEADER]
  if (existing !is String || "" == existing) {
    return ""
  }

  return cookieKeep(existing, listOf(name)).joinToString("; ")
}

// Set (a value) or remove (null) the named pair, leaving every other cookie
// in place.
private fun applyCookie(headers: MutableMap<String, Any?>, name: String, value: String?) {
  val rest = cookiesWithoutCred(headers, name)

  if (value == null) {
    if ("" == rest) {
      headers.remove(COOKIE_HEADER)
    } else {
      headers[COOKIE_HEADER] = rest
    }
    return
  }

  val pair = "\$name=\$value"
  headers[COOKIE_HEADER] = if ("" == rest) pair else "\$rest; \$pair"
}

fun prepareAuth(ctx: Context): Spec {
  val spec = ctx.spec
    ?: throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

  val headers = spec.headers

  // A client with auth switched off sends no credential.
  if (false == Option.option(ctx, Option.OPTION["auth.active"])) {
    applyCookie(headers, COOKIE_AUTH, null)
    credentialMark(ctx, false)
    return spec
  }

  val scheme = Option.authScheme(ctx)
` + signedBlock(spec.signed, 'applyCookie(headers, COOKIE_AUTH, null)') + `
  val name = prepareAuthName(ctx)

  // A credential left under the declared name would travel beside the renamed one.
  if (name != COOKIE_AUTH) {
    applyCookie(headers, COOKIE_AUTH, null)
  }

  val cred = Option.slotOption(ctx, scheme)

` + SKIP + `
  if (skip) {
    applyCookie(headers, name, null)
  } else {
    val credVal = if (cred is String) cred else ""
    // NO PREFIX IN A COOKIE either - a cookie carries a bare \`name=value\`
    // pair, not a header's scheme-prefixed credential.
    applyCookie(headers, name, credVal)
  }

  credentialMark(ctx, !skip)
  return spec
}
`
}


// A signing scheme's credential is the signature the hmac feature writes on
// each attempt, so nothing is placed here.
function signedBlock(signed: boolean, clear: string): string {
  return !signed ? '' : `
  if ("hmac" == scheme?.get("kind")) {
${'' === clear ? '' : '    ' + clear + '\n'}    return spec
  }
`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(indent: number): string {
  const pad = ' '.repeat(indent)
  return `${pad}headers.keys.removeIf { key -> key != name &&
${pad}  key.lowercase().let { k -> k == HEADER_AUTH.lowercase() || k == declared } }
`
}


// The client's `auth.name` option, when set, replaces the declared name; a
// header name travels lower-cased.
function authName(declared: string, header: boolean): string {
  return `
// The client's auth.name option, when set, replaces the name the API declares.
private fun prepareAuthName(ctx: Context): String {
  val name = Option.option(ctx, Option.OPTION["auth.name"])
  return if (name is String && "" != name) ${header ? 'name.lowercase()' : 'name'} else ${declared}
}

${!header ? '' : `// A header the caller set under the scheme's name, in any case, goes out
// where no credential is placed, and is replaced where one is.
private fun ownSpelled(ctx: Context, headers: Map<String, Any?>?): Boolean {
  val declared = prepareAuthName(ctx)
  return headers?.keys?.any { it.lowercase().let { k -> k == HEADER_AUTH.lowercase() || k == declared } } == true
}

`}// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error a 401 or 403 becomes. None where the secrets
// feature places the credential, later and perhaps on another thread.
private fun credentialMark(ctx: Context, sent: Boolean) {
  if (Option.secretsActive(ctx)) {
    return
  }
${!header ? '' : `  if (!sent && ownSpelled(ctx, ctx.spec?.headers)) {
    return
  }
`}  if (sent) {
    ctx.out["credential"] = linkedMapOf<String, Any?>("sent" to sent)
    return
  }
  val needs = Option.authScheme(ctx)?.get("needs") as? List<*>
    ?: ctx.config?.get("needs") as? List<*>
  val listed = needs?.toMutableList() ?: mutableListOf<Any?>()
  val unset = listed.filter { (Option.optionAt(ctx, it.toString()) as? String).isNullOrEmpty() }.toMutableList()
  ctx.out["credential"] = linkedMapOf<String, Any?>("sent" to sent,
    "off" to (false == Option.option(ctx, Option.OPTION["auth.active"])), "needs" to listed, "unset" to unset)
}
`
}


// A Kotlin double-quoted string literal body. These names come from the
// API's own securityScheme, so they are not guaranteed to be bare
// identifiers — and `$` has to go too, because Kotlin reads it as a string
// template introducer rather than as a dollar sign.
function ktstr(s: string): string {
  return String(s)
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/\$/g, '\\$')
}


export {
  PrepareAuth
}
