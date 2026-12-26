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

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({
        kotlinpackage,
        suppressed: authFact.suppressed,
        wheres,
        basic,
      }))
    })
  })
})


type AuthSpec = {
  kotlinpackage: string
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {
  const pkg = spec.kotlinpackage
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  if (spec.suppressed) {
    return `package ${pkg}.utility

import ${pkg}.core.Context
import ${pkg}.core.Spec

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

  return `package ${pkg}.utility

` + (spec.basic ? `import java.util.Base64

` : '') + `import ${pkg}.core.Context
import ${pkg}.core.Spec
` + (cookie ? `
private const val COOKIE_HEADER = "cookie"
` : '') + `
private class AuthPlacement(val where: String, val declared: String, val name: String, val prefix: String)

// Where a scheme sends its credential, and under what name. A set of one
// scheme takes the client's auth.name and auth.prefix options, beneath which
// make-options sets the scheme's own.
private fun placement(ctx: Context, scheme: Map<String, Any?>?, lone: Boolean): AuthPlacement {
  val auth = scheme?.get("auth") as? Map<*, *>
  val where = auth?.get("in") as? String ?: "header"
  fun fold(name: String): String = if ("header" == where) name.lowercase() else name
  val declared = fold(auth?.get("name") as? String ?: "")
  val asked = if (lone) Option.option(ctx, Option.OPTION["auth.name"]) else null
  val prefix = if (lone) Option.option(ctx, Option.OPTION["auth.prefix"]) else auth?.get("prefix")
  return AuthPlacement(where, declared, if (asked is String && "" != asked) fold(asked) else declared,
    prefix as? String ?: "")
}

// Sets the credential under a name, or with none removes it.
private fun authPlace(spec: Spec, where: String, name: String, value: String?) {
` + (query ? `  if ("query" == where) {
    if (value == null) {
      spec.query.remove(name)
    } else {
      spec.query[name] = value
    }
    return
  }
` : '') + (cookie ? `  // A cookie has no header of its own: its pair sits in the cookie header.
  // NO PREFIX IN A COOKIE: it carries a bare \`name=value\` pair.
  if ("cookie" == where) {
    val existing = spec.headers[COOKIE_HEADER]
    val kept = if (existing is String) cookieKeep(existing, listOf(name)) else mutableListOf()
    if (value != null) {
      kept.add("\$name=\$value")
    }
    if (kept.isEmpty()) {
      spec.headers.remove(COOKIE_HEADER)
    } else {
      spec.headers[COOKIE_HEADER] = kept.joinToString("; ")
    }
    return
  }
` : '') + `  dropHeaders(spec.headers, listOf(name))
  if (value != null) {
    spec.headers[name] = value
  }
}

// What a scheme sends, from the option of its record. Not the held value, as
// in ts: the secrets feature resolves at the transport, after this step, and
// places there what it holds.
private fun schemeCredential(ctx: Context, scheme: Map<String, Any?>): String? {
` + (spec.basic ? `  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if ("basic" == scheme["kind"]) {
    val user = Option.slotOption(ctx, scheme, "user")
    if (user !is String || "" == user) {
      return null
    }
    val pass = Option.slotOption(ctx, scheme, "pass") as? String ?: ""
    val b64 = Base64.getEncoder().encodeToString("\$user:\$pass".toByteArray(Charsets.UTF_8))
    // The joined, encoded pair is a wire form neither credential's own
    // registration covers.
    ctx.utility!!.cleanAdd(ctx, b64)
    return b64
  }
` : '') + `  return Option.slotOption(ctx, scheme) as? String
}

// Whether one of these header names is one the scheme sends its credential in.
private fun carries(ctx: Context, scheme: Map<String, Any?>, lone: Boolean, names: List<String>): Boolean =
  schemeHeaders(ctx, listOf(scheme), lone).any { it in names }

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
private fun credentialMark(ctx: Context, set: Map<String, Any?>?, lacking: List<Map<String, Any?>>,
  carried: List<String>, feature: String?) {
  if (Option.secretsActive(ctx)) {
    return
  }
  val lone = 1 == Option.setSchemes(set).size
  val missing = lacking.filter { !carries(ctx, it, lone, carried) }
  if (missing.isEmpty()) {
    if (lacking.isEmpty()) {
      ctx.out["credential"] = linkedMapOf<String, Any?>("sent" to true)
    }
    return
  }
  val needs = (set?.get("option") as? List<*>)?.filterIsInstance<String>()?.map { Option.path(it) } ?: listOf()
  val theirs = missing.flatMap { scheme ->
    (scheme["slot"] as? Map<*, *>)?.values?.filterIsInstance<String>() ?: listOf()
  }.map { Option.path(it) }
  val mark = linkedMapOf<String, Any?>(
    "sent" to false,
    "off" to (false == Option.option(ctx, Option.OPTION["auth.active"])),
    "needs" to needs.toMutableList<Any?>(),
    "unset" to needs.filter { need ->
      need in theirs && (Option.optionAt(ctx, need) as? String).isNullOrEmpty()
    }.toMutableList<Any?>(),
  )
  if (feature != null) {
    mark["feature"] = feature
  }
  ctx.out["credential"] = mark
}

fun prepareAuth(ctx: Context): Spec {
  val spec = ctx.spec
    ?: throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

  val set = Option.declaredSet(ctx)
  val schemes = Option.setSchemes(set)
  val lone = 1 == schemes.size
  val off = false == Option.option(ctx, Option.OPTION["auth.active"])
  val own = ownHeaders(ctx)
  registerHeaders(ctx)
` + (query || cookie ? `
  // Every query parameter and cookie the API's first set and this set send
  // under is this step's, and what it does not send there goes: a credential
  // left under one would travel beside the set's.
  for (at in firstSchemes(ctx).map { placement(ctx, it, false) } + schemes.map { placement(ctx, it, lone) }) {
    if ("header" != at.where) {
      authPlace(spec, at.where, at.declared, null)
      authPlace(spec, at.where, at.name, null)
    }
  }
` : '') + `
  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  var marked = off
  var signed = false
  val sends = mutableListOf<Pair<AuthPlacement, String>>()
  val lacking = mutableListOf<Map<String, Any?>>()
  var feature: String? = null
  for (scheme in schemes) {
    // A call's own header under the scheme's name is its credential.
    val owned = carries(ctx, scheme, lone, own)
    if (off) {
      if (!owned) lacking.add(scheme)
      continue
    }

    // The hmac feature writes the signature on each attempt, after this step.
    val signs = "hmac" == scheme["kind"]
    if (signs && true == Option.featureOption(ctx, "hmac", "active")) {
      signed = true
      continue
    }

    marked = true
    if (owned) {
      continue
    }
    val at = placement(ctx, scheme, lone)
    val cred = if (signs) null else schemeCredential(ctx, scheme)
    if (cred.isNullOrEmpty()) {
      lacking.add(scheme)
      // A token is bought by the secrets feature where the caller holds none.
      feature = feature ?: (if (signs) "hmac" else if ("secrets" == scheme["feature"]) "secrets" else null)
    } else {
      // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
      // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined. A query
      // or a cookie takes no prefix.
      sends.add(at to if ("header" == at.where && "" != at.prefix) at.prefix + " " + cred else cred)
    }
  }

  if (signed || sends.isNotEmpty()) {
    dropCallerHeaders(ctx, spec.headers, own, lacking)
  }
  // What the caller's own headers carry, read before the credentials go in.
  val carried = spec.headers.keys.map { it.lowercase() }
  for ((at, value) in sends) {
    authPlace(spec, at.where, at.name, value)
  }

  if (marked) {
    credentialMark(ctx, set, lacking, carried, feature)
  }
  return spec
}
`
}


export {
  PrepareAuth
}
