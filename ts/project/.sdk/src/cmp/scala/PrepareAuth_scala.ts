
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


import { scalaPackage } from './utility_scala'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const where = authFact.in

  const resolved = authFact.name
  const name = 'header' === where ? resolved.toLowerCase() : resolved

  // A scheme the caller may choose instead of the primary needs its branch too.
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  const prefix = authFact.prefix

  const active = !authFact.suppressed

  const scalapackage = scalaPackage(model)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({ scalapackage, active, where, name, prefix, basic, signed }))
    })
  })
})


type AuthSpec = {
  scalapackage: string
  active: boolean
  where: string
  name: string
  prefix: string
  basic: boolean
  signed: boolean
}


function render(spec: AuthSpec): string {
  const head = `package ${spec.scalapackage}.utility

`

  if (!spec.active) {
    return head + `import ${spec.scalapackage}.core.{Context, Spec}

// This SDK is configured with authentication off, so there is no credential
// to place. The object stays in the pipeline because Register binds
// prepareAuth unconditionally and MakeSpec calls it on every request.
object PrepareAuth {

  def prepareAuth(ctx: Context): Spec = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

    spec
  }
}
`
  }

  if ('query' === spec.where) return renderQuery(spec, head)
  if ('cookie' === spec.where) return renderCookie(spec, head)

  return renderHeader(spec, head)
}


function renderHeader(spec: AuthSpec, head: string): string {
  return head + `${spec.basic ? `import java.nio.charset.StandardCharsets
import java.util.Base64

` : ''}import ${spec.scalapackage}.core.{Context, Spec}
import ${spec.scalapackage}.utility.OptionUtility.{${spec.signed ? 'DERIVED, ' : ''}OPTION, option}
import ${spec.scalapackage}.utility.struct.Struct

// Places the credential as the \`${spec.name}\` request header.
// GENERATED from the API's security scheme (main.kit.info.security:
// in: header, name: ${spec.name}${spec.basic ? ', http basic' : ''}).
object PrepareAuth {
  val CRED_NAME = "${scalastr(spec.name)}"
${authName(true)}
  def prepareAuth(ctx: Context): Spec = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

    val headers = spec.headers

    // A call passing the credential header as an argument its operation
    // declares sends that value, under the declared or the run-time name.
    val named = Set(CRED_NAME.toLowerCase(java.util.Locale.ROOT), authName(ctx))
    val own = scala.collection.mutable.ArrayBuffer[Object]()
    Param.callArgs(ctx, "header").foreach { case (_, wire, v) =>
      if (v != null && named.contains(wire.toLowerCase(java.util.Locale.ROOT))) own += v
    }
    // A call's own header of that name is the caller's credential too.
    val call = if (ctx.ctrl == null) null else ctx.ctrl.headers
    if (call != null) call.forEach((key, v) =>
      if (v != null && named.contains(String.valueOf(key).toLowerCase(java.util.Locale.ROOT))) own += v)
    if (own.nonEmpty) {
      // A redirect to another origin drops what the registry knows.
      if (ctx.utility != null && ctx.utility.cleanAdd != null) {
        own.foreach(v => ctx.utility.cleanAdd(ctx, Struct.stringify(v)))
      }
      credentialMark(ctx, true)
      return spec
    }

    // Public APIs that need no auth omit the options.auth block entirely.
    if (option(ctx, OPTION.get("auth")) == null) {
      headers.remove(CRED_NAME)
      credentialMark(ctx, false)
      return spec
    }
` + signedBlock(spec.signed, 'headers.remove(CRED_NAME)') + `
    val name = authName(ctx)

    // A credential left under the declared name would travel beside the renamed one.
    if (name != CRED_NAME) {
      headers.remove(CRED_NAME)
    }

    val apikey = option(ctx, OPTION.get("apikey"))
${basicBlock(spec)}
    val skip = apikey == null || "" == apikey

    if (skip) {
      headers.remove(name)
    } else {
      var authPrefix = ""
      option(ctx, OPTION.get("auth.prefix")) match { case s: String => authPrefix = s; case _ => }
      val apikeyVal = apikey match { case s: String => s; case _ => "" }
      // A raw credential (empty prefix, e.g. an apiKey scheme) must go in
      // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
      if ("" == authPrefix) headers.put(name, apikeyVal)
      else headers.put(name, authPrefix + " " + apikeyVal)
    }

    credentialMark(ctx, !skip)
    spec
  }
}
`
}


// HTTP Basic is header-only by definition: the scheme is `Authorization:
// Basic base64(user:pass)`. It cannot be expressed as a query parameter or
// a cookie, so renderQuery and renderCookie never call this - and it is
// emitted only when the model says the scheme IS basic, so an ordinary
// bearer SDK carries no dead code and regenerates unchanged.
function basicBlock(spec: AuthSpec): string {
  if (!spec.basic) return ''

  return `
    // True HTTP Basic Auth joins the two credentials, base64-encoded - a single
    // token in the header (the branch below) can never authenticate against
    // an API that actually checks \`Authorization: Basic base64(user:pass)\`.
    // The password may be empty (RFC 7617): Lob, for one, documents the key as
    // the user with a blank password (\`curl -u key:\`).
    if (java.lang.Boolean.TRUE == option(ctx, OPTION.get("auth.basic"))) {
      val secret = option(ctx, OPTION.get("password"))
      val noApikey = apikey == null || "" == apikey
      val noSecret = secret == null || "" == secret

      if (noApikey) {
        headers.remove(name)
      } else {
        var basicPrefix = ""
        option(ctx, OPTION.get("auth.prefix")) match { case s: String => basicPrefix = s; case _ => }
        val b64 = Base64.getEncoder.encodeToString(
          ((apikey match { case s: String => s; case _ => "" }) + ":" +
            (if (noSecret) "" else secret match { case s: String => s; case _ => "" })).getBytes(StandardCharsets.UTF_8))
        // The joined, encoded pair is a wire form neither credential's own
        // registration covers.
        if (ctx.utility != null && ctx.utility.cleanAdd != null) ctx.utility.cleanAdd(ctx, b64)
        if ("" == basicPrefix) headers.put(name, b64)
        else headers.put(name, basicPrefix + " " + b64)
      }

      credentialMark(ctx, !noApikey)
      return spec
    }
`
}


function renderQuery(spec: AuthSpec, head: string): string {
  return head + `import ${spec.scalapackage}.core.{Context, Spec}
import ${spec.scalapackage}.utility.OptionUtility.{${spec.signed ? 'DERIVED, ' : ''}OPTION, option}
import ${spec.scalapackage}.utility.struct.Struct

// Places the credential as the \`${spec.name}\` query parameter.
// GENERATED from the API's security scheme (main.kit.info.security:
// in: query, name: ${spec.name}).
object PrepareAuth {
  val CRED_NAME = "${scalastr(spec.name)}"
${authName(false)}
  def prepareAuth(ctx: Context): Spec = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

    val query = spec.query

    // Public APIs that need no auth omit the options.auth block entirely.
    if (option(ctx, OPTION.get("auth")) == null) {
      query.remove(CRED_NAME)
      credentialMark(ctx, false)
      return spec
    }
` + signedBlock(spec.signed, 'query.remove(CRED_NAME)') + `
    val name = authName(ctx)

    // A credential left under the declared name would travel beside the renamed one.
    if (name != CRED_NAME) {
      query.remove(CRED_NAME)
    }

    val apikey = option(ctx, OPTION.get("apikey"))

    val skip = apikey == null || "" == apikey

    if (skip) {
      query.remove(name)
    } else {
      val apikeyVal = apikey match { case s: String => s; case _ => "" }
      // NO PREFIX IN A QUERY STRING. \`?${spec.name}=Bearer%20abc\` is not a
      // thing any API reads: the prefix is a header convention, so the
      // options auth.prefix is dropped here deliberately rather than
      // silently concatenated.
      query.put(name, apikeyVal)
    }

    credentialMark(ctx, !skip)
    spec
  }
}
`
}


function renderCookie(spec: AuthSpec, head: string): string {
  return head + `import java.util.{Map => JMap}

import ${spec.scalapackage}.core.{Context, Spec}
import ${spec.scalapackage}.utility.OptionUtility.{${spec.signed ? 'DERIVED, ' : ''}OPTION, option}
import ${spec.scalapackage}.utility.struct.Struct

// Places the credential as the \`${spec.name}\` cookie.
// GENERATED from the API's security scheme (main.kit.info.security:
// in: cookie, name: ${spec.name}).
object PrepareAuth {
  val COOKIE_HEADER = "cookie"
  val CRED_NAME = "${scalastr(spec.name)}"
${authName(false)}
  // The cookie header minus the named pair, every other cookie untouched.
  private def without(headers: JMap[String, Object], name: String): String = {
    val existing = headers.get(COOKIE_HEADER) match { case s: String => s; case _ => "" }
    if ("" == existing) return ""

    PrepareHeaders.cookieKeep(existing, Seq(name)).mkString("; ")
  }

  // Set (a value) or remove (null) the named pair, leaving the rest in place.
  private def place(headers: JMap[String, Object], name: String, value: String): Unit = {
    val rest = without(headers, name)

    if (value == null) {
      if ("" == rest) headers.remove(COOKIE_HEADER)
      else headers.put(COOKIE_HEADER, rest)
      return
    }

    val pair = name + "=" + value
    if ("" == rest) headers.put(COOKIE_HEADER, pair)
    else headers.put(COOKIE_HEADER, rest + "; " + pair)
  }

  def prepareAuth(ctx: Context): Spec = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

    val headers = spec.headers

    // Public APIs that need no auth omit the options.auth block entirely.
    if (option(ctx, OPTION.get("auth")) == null) {
      place(headers, CRED_NAME, null)
      credentialMark(ctx, false)
      return spec
    }
` + signedBlock(spec.signed, 'place(headers, CRED_NAME, null)') + `
    val name = authName(ctx)

    // A credential left under the declared name would travel beside the renamed one.
    if (name != CRED_NAME) {
      place(headers, CRED_NAME, null)
    }

    val apikey = option(ctx, OPTION.get("apikey"))

    val skip = apikey == null || "" == apikey

    if (skip) {
      place(headers, name, null)
    } else {
      val apikeyVal = apikey match { case s: String => s; case _ => "" }
      // NO PREFIX IN A COOKIE either - a cookie carries a bare
      // \`name=value\` pair, not a header's scheme-prefixed credential.
      place(headers, name, apikeyVal)
    }

    credentialMark(ctx, !skip)
    spec
  }
}
`
}


// The client's `auth.name` option, when set, replaces the declared name; a
// header name travels lower-cased.
// A signing scheme's credential is the signature the hmac feature writes on
// each attempt, so nothing is placed here.
function signedBlock(signed: boolean, clear: string): string {
  return !signed ? '' : `
    // The hmac feature writes a signing scheme's credential on each attempt.
    option(ctx, DERIVED.scheme) match {
      case scheme: java.util.Map[?, ?] if "hmac" == scheme.get("kind") =>
        ${clear}
        return spec
      case _ =>
    }
`
}


function authName(header: boolean): string {
  return `
  // The client's auth.name option, when set, replaces the name the API declares.
  private def authName(ctx: Context): String =
    option(ctx, OPTION.get("auth.name")) match {
      case s: String if "" != s => ${header ? 's.toLowerCase(java.util.Locale.ROOT)' : 's'}
      case _ => CRED_NAME
    }

${!header ? '' : `  // A header the caller set under the scheme's name in another case is not
  // cleared, and goes out.
  private def ownSpelled(ctx: Context, headers: java.util.Map[String, Object]): Boolean = {
    val declared = authName(ctx)
    val named = Set(CRED_NAME.toLowerCase(java.util.Locale.ROOT), declared)
    headers != null && headers.keySet.toArray.exists(key =>
      named.contains(String.valueOf(key).toLowerCase(java.util.Locale.ROOT)))
  }

`}  // Whether a credential went onto this request under the scheme's name, kept on
  // the call's context for the error a 401 or 403 becomes. None where the secrets
  // feature places the credential, later and perhaps on another thread.
  private def credentialMark(ctx: Context, sent: Boolean): Unit = {
    if (ctx.out == null || OptionUtility.secretsActive(ctx)) return
${!header ? '' : `    if (!sent && ctx.spec != null && ownSpelled(ctx, ctx.spec.headers)) return
`}    val mark = new java.util.LinkedHashMap[String, Object]()
    mark.put("sent", java.lang.Boolean.valueOf(sent))
    if (!sent) {
      val needs = Struct.getprop(option(ctx, OptionUtility.DERIVED.scheme), "needs") match {
        case l: java.util.List[?] => l
        case _ => if (ctx.config == null) null else ctx.config.get("needs") match {
          case l: java.util.List[?] => l
          case _ => null
        }
      }
      val copy = new java.util.ArrayList[Object]()
      if (needs != null) needs.toArray.foreach(one => copy.add(one))
      val unset = new java.util.ArrayList[Object]()
      copy.forEach(one => OptionUtility.optionAt(ctx, String.valueOf(one)) match {
        case value: String if value.nonEmpty => ()
        case _ => { unset.add(one); () }
      })
      mark.put("off", java.lang.Boolean.valueOf(option(ctx, OPTION.get("auth")) == null))
      mark.put("needs", copy)
      mark.put("unset", unset)
    }
    ctx.out.put("credential", mark)
  }
`
}


function scalastr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}
