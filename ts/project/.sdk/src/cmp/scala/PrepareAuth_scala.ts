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

  const scalapackage = scalaPackage(model)

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({
        scalapackage,
        suppressed: authFact.suppressed,
        wheres,
        basic,
      }))
    })
  })
})


type AuthSpec = {
  scalapackage: string
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {
  const pkg = spec.scalapackage
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  if (spec.suppressed) {
    return `package ${pkg}.utility

import ${pkg}.core.{Context, Spec}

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

  return `package ${pkg}.utility

` + (spec.basic ? `import java.nio.charset.StandardCharsets
import java.util.Base64
` : '') + `import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}

import ${pkg}.core.{Context, Helpers, Spec}
import ${pkg}.utility.OptionUtility.{OPTION, option}

object PrepareAuth {
` + (cookie ? `  private val COOKIE_HEADER = "cookie"

` : '') + `  private final case class Placement(where: String, declared: String, name: String, prefix: String)

  private def lower(s: String): String = s.toLowerCase(java.util.Locale.ROOT)

  // Where a scheme sends its credential, and under what name. A set of one
  // scheme takes the client's auth.name and auth.prefix options, beneath which
  // make-options sets the scheme's own.
  private def placement(ctx: Context, scheme: JMap[String, Object], lone: Boolean): Placement = {
    val auth = if (scheme == null) null else Helpers.toMapAny(scheme.get("auth"))
    val where = (if (auth == null) null else auth.get("in")) match { case s: String => s; case _ => "header" }
    def fold(name: String): String = if ("header" == where) lower(name) else name
    val declared = fold((if (auth == null) null else auth.get("name")) match { case s: String => s; case _ => "" })
    val asked = if (lone) option(ctx, OPTION.get("auth.name")) else null
    val prefix = if (lone) option(ctx, OPTION.get("auth.prefix")) else if (auth == null) null else auth.get("prefix")
    Placement(where, declared, asked match { case s: String if s.nonEmpty => fold(s); case _ => declared },
      prefix match { case s: String => s; case _ => "" })
  }

  // Sets the credential under a name, or with none removes it.
  private def authPlace(spec: Spec, where: String, name: String, value: String): Unit = {
` + (query ? `    if ("query" == where) {
      if (value == null) spec.query.remove(name) else spec.query.put(name, value)
      return
    }
` : '') + (cookie ? `    // A cookie has no header of its own: its pair sits in the cookie header.
    // NO PREFIX IN A COOKIE: it carries a bare \`name=value\` pair.
    if ("cookie" == where) {
      val existing = spec.headers.get(COOKIE_HEADER) match { case s: String => s; case _ => "" }
      val kept = (if ("" == existing) Nil else PrepareHeaders.cookieKeep(existing, Seq(name)).toList) ++
        (if (value == null) Nil else List(name + "=" + value))
      if (kept.isEmpty) spec.headers.remove(COOKIE_HEADER) else spec.headers.put(COOKIE_HEADER, kept.mkString("; "))
      return
    }
` : '') + `    PrepareHeaders.dropHeaders(spec.headers, List(name))
    if (value != null) spec.headers.put(name, value)
  }

  // What a scheme sends, from the option of its record. Not the held value, as
  // in ts: the secrets feature resolves at the transport, after this step, and
  // places there what it holds.
  private def schemeCredential(ctx: Context, scheme: JMap[String, Object]): String = {
` + (spec.basic ? `    // HTTP Basic joins the user and the password, base64-encoded. The password
    // may be empty (RFC 7617): Lob, for one, documents the key as the user with
    // a blank password (\`curl -u key:\`).
    if ("basic" == scheme.get("kind")) {
      val user = OptionUtility.slotOption(ctx, scheme, "user") match { case s: String => s; case _ => "" }
      if ("" == user) return null
      val pass = OptionUtility.slotOption(ctx, scheme, "pass") match { case s: String => s; case _ => "" }
      val b64 = Base64.getEncoder.encodeToString((user + ":" + pass).getBytes(StandardCharsets.UTF_8))
      // The joined, encoded pair is a wire form neither credential's own
      // registration covers.
      if (ctx.utility != null && ctx.utility.cleanAdd != null) ctx.utility.cleanAdd(ctx, b64)
      return b64
    }
` : '') + `    OptionUtility.slotOption(ctx, scheme) match { case s: String => s; case _ => null }
  }

  // Whether a call's or a caller's headers hold the one a scheme sends its credential in.
  private def carries(ctx: Context, scheme: JMap[String, Object], lone: Boolean, held: List[String]): Boolean =
    PrepareHeaders.schemeHeaders(ctx, List(scheme), lone).exists(name => held.contains(name))

  // Whether the set's credential went onto this request, kept on the call's
  // context for the error a 401 or 403 becomes, with the feature it needed and
  // lacked. A scheme this step did not place counts as sent where the caller's
  // own header carries it, and with every one so carried there is no mark. None
  // where the secrets or station feature places the credential, later and
  // perhaps on another thread.
  private def credentialMark(ctx: Context, set: JMap[String, Object], lacking: List[JMap[String, Object]],
      carried: List[String], feature: String): Unit = {
    if (ctx.out == null || OptionUtility.secretsActive(ctx)) return
    val lone = 1 == OptionUtility.setSchemes(set).size
    val missing = lacking.filter(scheme => !carries(ctx, scheme, lone, carried))
    if (missing.isEmpty) {
      if (lacking.isEmpty) {
        val sent = new LinkedHashMap[String, Object]()
        sent.put("sent", java.lang.Boolean.TRUE)
        ctx.out.put("credential", sent)
      }
      return
    }
    val needs = (if (set == null) null else set.get("option")) match {
      case l: JList[_] => l.toArray.toList.collect { case id: String => OptionUtility.path(id) }
      case _ => Nil
    }
    val theirs = missing.flatMap(scheme => Helpers.toMapAny(scheme.get("slot")) match {
      case null => Nil
      case slot => slot.values.toArray.toList.collect { case id: String => OptionUtility.path(id) }
    })
    val mark = new LinkedHashMap[String, Object]()
    mark.put("sent", java.lang.Boolean.FALSE)
    mark.put("off", java.lang.Boolean.valueOf(java.lang.Boolean.FALSE == option(ctx, OPTION.get("auth.active"))))
    val copy = new ArrayList[Object]()
    needs.foreach(copy.add)
    mark.put("needs", copy)
    val unset = new ArrayList[Object]()
    needs.filter(need => theirs.contains(need) && (OptionUtility.optionAt(ctx, need) match {
      case value: String => value.isEmpty
      case _ => true
    })).foreach(unset.add)
    mark.put("unset", unset)
    if (feature != null) mark.put("feature", feature)
    ctx.out.put("credential", mark)
  }

  def prepareAuth(ctx: Context): Spec = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")

    val set = OptionUtility.declaredSet(ctx)
    val schemes = OptionUtility.setSchemes(set)
    val lone = 1 == schemes.size
    val off = java.lang.Boolean.FALSE == option(ctx, OPTION.get("auth.active"))
    val own = PrepareHeaders.ownHeaders(ctx)
    PrepareHeaders.registerHeaders(ctx)
${query || cookie ? `
    // Every query parameter and cookie the API's first set and this set send
    // under is this step's, and what it does not send there goes: a credential
    // left under one would travel beside the set's.
    for (scheme <- PrepareHeaders.firstSchemes(ctx) ++ schemes) {
      val at = placement(ctx, scheme, lone && schemes.contains(scheme))
      if ("header" != at.where) {
        authPlace(spec, at.where, at.declared, null)
        authPlace(spec, at.where, at.name, null)
      }
    }
` : ''}
    // A client with auth switched off sends no credential, and is marked
    // before its set is read.
    var marked = off
    var signed = false
    val sends = scala.collection.mutable.ArrayBuffer[(Placement, String)]()
    val lacking = scala.collection.mutable.ArrayBuffer[JMap[String, Object]]()
    if (off) lacking ++= schemes.filter(s => !carries(ctx, s, lone, own))
    var feature: String = null
    for (scheme <- if (off) Nil else schemes) {
      val signs = "hmac" == scheme.get("kind")
      // The hmac feature writes the signature on each attempt, after this step.
      if (signs && java.lang.Boolean.TRUE == OptionUtility.featureOption(ctx, "hmac", "active")) {
        signed = true
      }
      // A call's own header under the scheme's name is its credential.
      else if (carries(ctx, scheme, lone, own)) {
        marked = true
      }
      else if (signs) {
        marked = true
        lacking += scheme
        if (feature == null) feature = "hmac"
      }
      else {
        marked = true
        val at = placement(ctx, scheme, lone)
        val cred = schemeCredential(ctx, scheme)
        if (cred == null || "" == cred) {
          lacking += scheme
          // A token is bought by the secrets feature where the caller holds none.
          if (feature == null && "secrets" == scheme.get("feature")) feature = "secrets"
        }
        else {
          // A raw credential (empty prefix, e.g. an apiKey scheme) goes in
          // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is
          // space-joined. A query or a cookie takes no prefix.
          sends += ((at, if ("header" == at.where && "" != at.prefix) at.prefix + " " + cred else cred))
        }
      }
    }

    if (signed || sends.nonEmpty) PrepareHeaders.dropCallerHeaders(ctx, spec.headers, own, lacking.toList)
    // What the caller's own headers carry, read before the credentials go in.
    val carried = spec.headers.keySet.toArray.toList.map(key => lower(String.valueOf(key)))
    for ((at, value) <- sends) authPlace(spec, at.where, at.name, value)

    if (marked) credentialMark(ctx, set, lacking.toList, carried, feature)
    spec
  }
}
`
}


export {
  PrepareAuth
}
