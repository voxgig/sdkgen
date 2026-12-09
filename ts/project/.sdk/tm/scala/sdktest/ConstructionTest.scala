// A client built with no credential, outside test mode, as this SDK's config
// describes it: created, with its one request carrying none, unless the
// project requires the credential, when construction is refused.

import java.net.{URI, URLDecoder}
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.Supplier

import SCALAPACKAGE.core.{Config, Context, Helpers, ProjectNameSDK, SdkError}

object SdkConstructionTestMain {

  // A base of its own, so the client takes the first scheme, not a server's.
  private val BASE = "https://keyless.example.test"

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)

  private def map(value: Object): JMap[String, Object] = Helpers.toMapAny(value)

  // Each test reports into the one report; main finishes it.
  def main(args: Array[String]): Unit = {
    val rep = new SdkTestReport()
    keyless(rep)
    keyless401(rep)
    rep.finish("CONSTRUCTION")
  }

  private def keyless(rep: SdkTestReport): Unit = {
    val config = Config.makeConfig()
    val options = Option(map(config.get("options"))).getOrElse(om())
    val scheme = config.get("schemes") match {
      case list: JList[_] if !list.isEmpty => map(list.get(0).asInstanceOf[Object])
      case _ => null
    }
    val credential = new ArrayList[String]()
    (if (scheme != null && scheme.get("credential").isInstanceOf[JList[_]]) scheme.get("credential")
     else config.get("credential")) match {
      case list: JList[_] => list.toArray.foreach(one => credential.add(String.valueOf(one)))
      case _ =>
    }
    val auth = Option(if (scheme == null) null else map(scheme.get("auth")))
      .orElse(Option(map(options.get("auth")))).getOrElse(om())

    if (scheme != null && "hmac" == scheme.get("kind")) {
      println("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    }
    if (List("apikey", "secret").exists(name => options.get(name) match {
      case value: String => value.nonEmpty
      case _ => false
    })) {
      println("keyless: skipped, this SDK's config sets a credential")
      return
    }

    val urls = new ArrayList[String]()
    val sent = new ArrayList[JMap[String, String]]()
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, fullurl, fetchdef) => {
      val headers = new LinkedHashMap[String, String]()
      Option(map(fetchdef.get("headers"))).foreach(_.forEach((name, value) =>
        headers.put(name.toLowerCase(java.util.Locale.ROOT), String.valueOf(value))))
      urls.add(fullurl)
      sent.add(headers)
      om("status" -> Integer.valueOf(200), "ok" -> java.lang.Boolean.TRUE,
        "json" -> ((() => new LinkedHashMap[String, Object]()): Supplier[Object]))
    }
    def opts = om("base" -> BASE, "utility" -> om("fetcher" -> fetcher))

    if (!credential.isEmpty) {
      rep.scope("keyless.refused") {
        val err =
          try { new ProjectNameSDK(opts); null }
          catch { case e: SdkError => e }
        rep.check("keyless.refused", err != null, "a client without its credential was not refused")
        if (err != null) {
          rep.eq("keyless.refused.code", "auth_required", err.code)
          credential.forEach(name => rep.check("keyless.refused.names", err.msg.contains(name), name + ": " + err.msg))
          rep.check("keyless.refused.escape", err.msg.contains("options.put(\"auth\", null)"), err.msg)
        }
        rep.eqI("keyless.refused.sent", 0, sent.size())
      }
      if (rep.failures.isEmpty) println("keyless: refused without " + String.join(", ", credential))
      return
    }

    rep.scope("keyless.sent") {
      val res = new ProjectNameSDK(opts).direct(om("path" -> "/keyless", "method" -> "GET"))
      rep.check("keyless.ok", java.lang.Boolean.TRUE == res.get("ok"), "the request failed: " + res.get("err"))
      rep.eqI("keyless.requests", 1, sent.size())
      if (1 == sent.size()) {
        val headers = sent.get(0)
        val seen = urls.get(0) + " " + headers
        val name = auth.get("name") match { case s: String => s; case _ => "" }
        val place = auth.get("in") match { case s: String => s; case _ => "" }
        val absent = List("authorization", "cookie") ++
          (if (("" == place || "header" == place) && name.nonEmpty) List(name.toLowerCase(java.util.Locale.ROOT))
           else Nil)
        absent.foreach(header => rep.check("keyless.header", !headers.containsKey(header), header + " was sent: " + seen))
        val prefixed = "(?i)^(basic|bearer)\\b".r
        headers.values().forEach(value =>
          rep.check("keyless.prefixed", prefixed.findFirstIn(value).isEmpty, "a credential header was sent: " + seen))
        if ("query" == place && name.nonEmpty) {
          Option(URI.create(urls.get(0)).getRawQuery).getOrElse("").split("&").filter(_.nonEmpty).foreach { pair =>
            val key = URLDecoder.decode(pair.split("=", 2)(0), StandardCharsets.UTF_8)
            rep.check("keyless.query", name != key, "the credential parameter was sent: " + seen)
          }
        }
      }
    }
    if (rep.failures.isEmpty) println("keyless: sent 1 request, no credential")
  }

  // The keyless client's request answered 401, through the steps an operation
  // takes from its point to its response: the error names the options the
  // scheme takes that the client has not set, and only those. With auth
  // switched off it says that, and with a credential it reads as it always has.
  private def keyless401(rep: SdkTestReport): Unit = {
    val config = Config.makeConfig()
    val options = Option(map(config.get("options"))).getOrElse(om())
    val scheme = config.get("schemes") match {
      case list: JList[_] if !list.isEmpty => map(list.get(0).asInstanceOf[Object])
      case _ => null
    }
    def names(key: String): List[String] =
      (if (scheme != null && scheme.get(key).isInstanceOf[JList[_]]) scheme.get(key) else config.get(key)) match {
        case list: JList[_] => list.toArray.toList.map(one => String.valueOf(one))
        case _ => Nil
      }
    val credential = names("credential")
    val needs = names("needs")

    if (scheme != null && "hmac" == scheme.get("kind")) {
      println("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    }
    if (List("apikey", "secret").exists(name => options.get(name) match {
      case value: String => value.nonEmpty
      case _ => false
    })) {
      println("keyless: skipped, this SDK's config sets a credential")
      return
    }

    // What the transport was given last, by lower-cased name.
    val wire = new LinkedHashMap[String, String]()
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, _, fetchdef) => {
      wire.clear()
      Option(map(fetchdef.get("headers"))).foreach(_.forEach((name, value) =>
        wire.put(name.toLowerCase(java.util.Locale.ROOT), String.valueOf(value))))
      om("status" -> Integer.valueOf(401), "statusText" -> "Unauthorized",
        "headers" -> om("content-type" -> "application/json"),
        "json" -> ((() => new LinkedHashMap[String, Object]()): Supplier[Object]))
    }
    def point = om("parts" -> new ArrayList[Object](), "args" -> om("params" -> new ArrayList[Object]()),
      "params" -> new ArrayList[Object](), "alias" -> om(), "transform" -> om())

    def answer(extra: JMap[String, Object]): String = {
      val opts = om("base" -> BASE, "utility" -> om("fetcher" -> fetcher))
      opts.putAll(extra)
      val client = new ProjectNameSDK(opts)
      val utility = client.getUtility()
      val ctx = utility.makeContext(om("opname" -> "list", "point" -> point), client.getRootCtx())
      utility.makeSpec(ctx)
      utility.makeRequest(ctx)
      utility.makeResponse(ctx)
      val err = ctx.result.err match {
        case e: SdkError => e
        case other => throw new AssertionError("expected a request_status error, got " + other)
      }
      rep.eq("keyless.401.code", "request_status", err.code)
      rep.eqI("keyless.401.status", 401, ctx.result.status)
      err.msg
    }

    // Each line is printed once what it reports has been checked.
    def said(name: String, want: String, got: String, line: => String): Unit = {
      rep.eq(name, want, got)
      if (want == got) println(line)
    }

    rep.scope("keyless.401") {
      val bare = "request: 401: Unauthorized"
      val named = needs.mkString(" and ")
      val unset = (names: List[String]) =>
        ": the " + names.mkString(" and ") + (if (1 < names.size) " options are" else " option is") + " not set"
      if (credential.isEmpty) {
        said("keyless.401.names", if (needs.isEmpty) bare else bare + unset(needs), answer(om()),
          "keyless: 401 names " + (if (needs.isEmpty) "no option" else named))
        if (1 < needs.size) {
          val set = needs.drop(1)
          said("keyless.401.unset", bare + unset(needs.take(1)), answer(om(set.map(name => name -> "k1")*)),
            "keyless: 401 with " + set.mkString(" and ") + " set names " + needs.head)
        }
      }
      if (needs.nonEmpty) {
        said("keyless.401.off", bare + ": auth is switched off for this client",
          answer(om("auth" -> null)), "keyless: 401 with auth off says so")
      }
      val keyed = answer(om((if (needs.isEmpty) List("apikey") else needs).map(name => name -> "k1")*))
      said("keyless.401.keyed", bare, keyed, "keyless: 401 with a credential reads " + keyed)
    }
    if (credential.nonEmpty) return

    // The caller's own header under the scheme's name, its first letter upper
    // case: where it went out, the refusal names no option.
    val auth = Option(if (scheme == null) null else map(scheme.get("auth")))
      .orElse(Option(map(options.get("auth")))).getOrElse(om())
    // The config omits the name where it is the default.
    val lower = (auth.get("name") match {
      case s: String => s
      case _ => if (needs.isEmpty) "" else "authorization"
    }).toLowerCase(java.util.Locale.ROOT)
    val place = auth.get("in") match { case s: String if s.nonEmpty => s; case _ => "header" }
    if ("header" != place || lower.isEmpty) {
      println("keyless: 401 with the caller's own header: none, the scheme places no header")
      return
    }
    val own = lower.substring(0, 1).toUpperCase(java.util.Locale.ROOT) + lower.substring(1)
    rep.scope("keyless.own") {
      val bare = "request: 401: Unauthorized"
      var sent = 0
      var read = 0
      var removed = 0
      for (off <- List(false, true)) {
        val set = om("headers" -> om(own -> "OWN01"))
        if (off) set.put("auth", null)
        val got = answer(set)
        if ("OWN01" == wire.get(lower)) {
          sent += 1
          rep.eq("keyless.own.bare", bare, got)
          if (bare == got) read += 1
        } else {
          removed += 1
          rep.check("keyless.own.removed", needs.isEmpty || got.startsWith(bare + ": "), got)
        }
      }
      if (rep.failures.isEmpty) println("keyless: 401 with the caller's own header: sent " + sent + ", bare " + read +
        (if (0 < removed) ", removed " + removed else ""))
    }
  }
}
