// Construction: a client without its credential, an option set at a path the
// model moved or retired or in a form it no longer takes, and what a write
// into the options can reach.

import java.net.{URI, URLDecoder}
import java.nio.charset.StandardCharsets
import java.util.{ArrayList, Base64, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.Supplier

import SCALAPACKAGE.core.{Config, Context, Helpers, OptionEntry, ProjectNameSDK, SdkError}
import SCALAPACKAGE.utility.OptionUtility
import SCALAPACKAGE.utility.struct.Struct

object SdkConstructionTestMain {

  // A base of its own, so the client takes the first scheme, not a server's.
  private val BASE = "https://keyless.example.test"

  private def om(kv: (String, Object)*): JMap[String, Object] = SdkTestSupport.om(kv*)

  private def map(value: Object): JMap[String, Object] = Helpers.toMapAny(value)

  private def authOff(): JMap[String, Object] = om("active" -> java.lang.Boolean.FALSE)

  private lazy val ENTRIES: List[OptionEntry] =
    OptionUtility.OPTION.values().toArray(new Array[OptionEntry](0)).toList.sortBy(_.slot)

  // Each test reports into the one report; main finishes it.
  def main(args: Array[String]): Unit = {
    val rep = new SdkTestReport()
    keyless(rep)
    keyless401(rep)
    refusals(rep)
    earlierForms(rep)
    deepest(rep)
    testSwitch(rep)
    listsReplace(rep)
    containers(rep)
    bound(rep)
    written(rep)
    closed(rep)
    callHeaders(rep)
    rep.finish("CONSTRUCTION")
  }

  // The config's options where the generator sets them.
  private def configured(config: JMap[String, Object]): JMap[String, Object] =
    Option(SdkTestSupport.atHome(map(config.get("options")))).getOrElse(om())

  // Whether the config itself sets a credential the first scheme reads.
  private def keyed(options: JMap[String, Object]): Boolean =
    SdkTestSupport.credential("").keySet().toArray.exists(id =>
      OptionUtility.walk(options, String.valueOf(id)) match {
        case value: String => value.nonEmpty
        case _ => false
      })

  // Options holding a value at each of these paths.
  private def holding(paths: List[String], value: Object): JMap[String, Object] = {
    val opts = om()
    paths.foreach(path => SdkTestSupport.place(opts, path, value))
    opts
  }

  // Options holding one value, at a dotted path.
  private def placed(path: String, value: Object): JMap[String, Object] = holding(List(path), value)

  // A client of these options, set where the generator sets them.
  private def client(opts: JMap[String, Object]): ProjectNameSDK =
    new ProjectNameSDK(SdkTestSupport.atPath(opts))

  // The error construction gives these options, or null for a client.
  private def refusal(opts: JMap[String, Object]): SdkError =
    try { new ProjectNameSDK(opts); null }
    catch { case e: SdkError => e }

  // The SDK's name, as its errors begin.
  private def sdkName(): String = Struct.getpath(Config.makeConfig(), java.util.List.of("main", "name")) match {
    case s: String if s.nonEmpty => s
    case _ => "SDK"
  }

  // A client built with no credential, outside test mode, as this SDK's config
  // describes it: created, with its one request carrying none, unless the
  // project requires the credential, when construction is refused.
  private def keyless(rep: SdkTestReport): Unit = {
    val config = Config.makeConfig()
    val options = configured(config)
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
    if (keyed(options)) {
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
          try { client(opts); null }
          catch { case e: SdkError => e }
        rep.check("keyless.refused", err != null, "a client without its credential was not refused")
        if (err != null) {
          rep.eq("keyless.refused.code", "auth_required", err.code)
          credential.forEach(name => rep.check("keyless.refused.names", err.msg.contains(name), name + ": " + err.msg))
          rep.check("keyless.refused.escape",
            err.msg.contains("set " + SdkTestSupport.pathOf("auth.active") + " to false"), err.msg)
        }
        rep.eqI("keyless.refused.sent", 0, sent.size())
      }
      if (rep.failures.isEmpty) println("keyless: refused without " + String.join(", ", credential))
      return
    }

    rep.scope("keyless.sent") {
      val res = client(opts).direct(om("path" -> "/keyless", "method" -> "GET"))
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
    val options = configured(config)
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
    if (keyed(options)) {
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
      val sdk = client(opts)
      val utility = sdk.getUtility()
      val ctx = utility.makeContext(om("opname" -> "list", "point" -> point), sdk.getRootCtx())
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
          said("keyless.401.unset", bare + unset(needs.take(1)), answer(holding(set, "k1")),
            "keyless: 401 with " + set.mkString(" and ") + " set names " + needs.head)
        }
      }
      if (needs.nonEmpty) {
        said("keyless.401.off", bare + ": auth is switched off for this client",
          answer(om("auth" -> authOff())), "keyless: 401 with auth off says so")
      }
      val keyed = answer(if (needs.isEmpty) SdkTestSupport.credential("k1") else holding(needs, "k1"))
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
      for (quiet <- List(false, true)) {
        val set = om("headers" -> om(own -> "OWN01"))
        if (quiet) set.put("auth", authOff())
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

  // Where the model moves or retires an option, a caller setting it at its
  // earlier path is refused, naming where to set it now: every option that
  // path moved to. One the model requires is refused unset.
  private def refusals(rep: SdkTestReport): Unit = {
    val fails = rep.failures.size()
    val name = sdkName()
    def refused(label: String, opts: JMap[String, Object], code: String, said: String): Unit = {
      val err = refusal(opts)
      rep.check(label, err != null && code == err.code && said == err.msg, "expected " + code + ": " + said +
        ", got " + (if (err == null) "a client" else err.code + ": " + err.msg))
    }
    val paths = ENTRIES.filter(_.active).flatMap(_.was).distinct
    val retired = ENTRIES.filter(_.retired != null)
    val unused = unusedAt()
    var required = 0
    rep.scope("refusals") {
      for (was <- paths) {
        refused("refusals.moved", placed(was, "x"), "option_moved",
          name + ": the " + was + " option has moved: set " + movedTo(was) + " instead")
      }
      for (entry <- retired) {
        refused("refusals.retired", placed(entry.path, "x"), "option_retired",
          name + ": the " + entry.path + " option is retired: " + entry.retired)
      }
      // A credential option no scheme reads, at its own path and at a former
      // path no active option lists, with the reason of the first that lists it.
      for ((at, why) <- unused) {
        refused("refusals.unused", placed(at, "x"), "option_unused",
          name + ": the " + at + " option is not used: " + why)
      }
      ENTRIES.find(_.required).foreach { first =>
        val err = refusal(SdkTestSupport.atPath(om("auth" -> authOff())))
        rep.check("refusals.required", err != null && "option_required" == err.code &&
          err.msg.contains("the " + first.path + " option is required"),
          "expected option_required, got " + (if (err == null) "a client" else err.code + ": " + err.msg))
        required = ENTRIES.count(_.required)
      }
    }
    if (fails == rep.failures.size()) {
      println("construction: refused " + paths.size + " moved and " + retired.size + " retired option(s)" +
        (if (0 < required) ", and " + required + " required" else ""))
      if (unused.nonEmpty) println("construction: refused " + unused.size + " option(s) no scheme reads")
    }
  }

  // Each path of an option no scheme reads, or a former path only such options
  // list, with the reason of the first by id.
  private def unusedAt(): List[(String, String)] = {
    val out = scala.collection.mutable.LinkedHashMap[String, String]()
    for (entry <- ENTRIES if entry.unused != null; at <- entry.path :: entry.was if unmoved(at)) {
      if (!out.contains(at)) out(at) = entry.unused
    }
    out.toList
  }

  private def unmoved(at: String): Boolean = !ENTRIES.exists(e => e.active && e.was.contains(at))

  // An option set in a form it no longer takes is refused, naming the form now:
  // null for a map, a string for a list, an integer or a map, a number for a map.
  private def earlierForms(rep: SdkTestReport): Unit = {
    val fails = rep.failures.size()
    val name = sdkName()
    val seen = scala.collection.mutable.LinkedHashSet[String]()
    rep.scope("earlier") {
      for (entry <- ENTRIES if entry.earlier != null) {
        val earlier = entry.earlier
        if (seen.add(earlier.at + " " + earlier.from)) {
          val err = refusal(placed(earlier.at, former(earlier.from)))
          val said = name + ": the " + earlier.at + " option " + earlier.text
          rep.check("earlier.form", err != null && earlier.code == err.code && said == err.msg,
            "expected " + earlier.code + ": " + said + ", got " +
              (if (err == null) "a client" else err.code + ": " + err.msg))
        }
      }
      val auth = SdkTestSupport.pathOf("auth")
      val err = refusal(placed(auth, null))
      val said = name + ": the " + auth + " option is a map now: pass { active: false } in place of null"
      rep.check("earlier.auth", err != null && "option_retyped" == err.code && said == err.msg,
        "expected option_retyped: " + said + ", got " + (if (err == null) "a client" else err.code + ": " + err.msg))
    }
    if (fails == rep.failures.size()) println("construction: refused " + seen.size + " option(s) in an earlier form")
  }

  // Given several keys it refuses, a client names the deepest, and of keys as
  // deep, the first in its option table.
  private def deepest(rep: SdkTestReport): Unit = {
    val all = refusable()
    if (all.isEmpty) {
      println("construction: the deepest refusal: skipped, this SDK refuses no option")
      return
    }
    val first = all.head
    def apart(other: Refusable): Boolean = other.at != first.at &&
      !other.at.startsWith(first.at + ".") && !first.at.startsWith(other.at + ".")
    val deeper = all.find(other => apart(other) && depth(other.at) > depth(first.at))
    val level = all.find(other => apart(other) && depth(other.at) == depth(first.at))
    val name = sdkName()
    rep.scope("deepest") {
      for ((refused, other) <- List(deeper -> deeper, Some(first) -> level);
           r <- refused; o <- other) {
        // The later key first, so the order a caller writes them in decides nothing.
        val opts = new java.util.LinkedHashMap[String, Object]()
        SdkTestSupport.place(opts, o.at, o.value)
        SdkTestSupport.place(opts, first.at, first.value)
        val err = refusal(opts)
        val said = name + ": the " + r.at + " option " + r.text
        rep.check("deepest." + r.at, err != null && r.code == err.code && said == err.msg,
          "expected " + r.code + ": " + said + ", got " + (if (err == null) "a client" else err.code + ": " + err.msg))
      }
    }
  }

  private final case class Refusable(at: String, value: Object, code: String, text: String)

  // Each key the option table refuses alone, in the order a client looks for them.
  private def refusable(): List[Refusable] = ENTRIES.toList.flatMap { entry =>
    Option(entry.earlier).map(e => Refusable(e.at, former(e.from), e.code, e.text)).toList ++
      (if (entry.active) entry.was else Nil)
        .map(was => Refusable(was, "x", "option_moved", "has moved: set " + movedTo(was) + " instead")) ++
      Option(entry.retired).map(reason => Refusable(entry.path, "x", "option_retired", "is retired: " + reason)).toList ++
      Option(entry.unused).toList.flatMap(why => (entry.path :: entry.was).filter(unmoved)
        .map(at => Refusable(at, "x", "option_unused", "is not used: " + why)))
  }

  // Where an option set at a former path is set now: each option that names it.
  private def movedTo(was: String): String =
    ENTRIES.filter(e => e.active && e.was.contains(was)).map(_.path).sorted.mkString(" or ")

  private def depth(path: String): Int = path.split("\\.", -1).length

  // A value of the kind an earlier form took.
  private def former(from: String): Object = from match {
    case "null" => null
    case "string" => "x"
    case "number" => Integer.valueOf(20)
    case "map" => om("former" -> "x")
    case "list" => SdkTestSupport.jl("x")
    case "boolean" => java.lang.Boolean.TRUE
    case _ => new Object()
  }

  // The test option alone puts the client in test mode, its feature on.
  private def testSwitch(rep: SdkTestReport): Unit = {
    if (Option(map(Config.makeConfig().get("feature"))).forall(_.get("test") == null)) {
      println("construction: the test option: skipped, this SDK does not generate the test feature")
      return
    }
    val fails = rep.failures.size()
    rep.scope("testswitch") {
      val sdk = new ProjectNameSDK(placed(SdkTestSupport.pathOf("test.active"), java.lang.Boolean.TRUE))
      val root = sdk.getRootCtx()
      rep.eq("testswitch.mode", java.lang.Boolean.TRUE, OptionUtility.option(root, OptionUtility.DERIVED.testmode))
      rep.eq("testswitch.feature", java.lang.Boolean.TRUE, OptionUtility.featureOption(root, "test", "active"))
      rep.eq("testswitch.options", java.lang.Boolean.TRUE,
        OptionUtility.walk(sdk.options(), OptionUtility.featurePath("test", "active")))
    }
    if (fails == rep.failures.size()) println("construction: the test option switches the test feature on")
  }

  // A list replaces the default whole, where a merge by index would keep the
  // default's tail: the client's own, the project config's and a feature's.
  private def listsReplace(rep: SdkTestReport): Unit = {
    val entry = OptionUtility.OPTION.get("allow.method")
    if (entry == null || !entry.default.isInstanceOf[JList[?]]) {
      println("construction: a list replaces its default: skipped, this SDK has no allow.method list")
      return
    }
    val fails = rep.failures.size()
    val path = entry.path
    def quiet(opts: JMap[String, Object]): JMap[String, Object] = {
      val out = new LinkedHashMap[String, Object](opts)
      out.put("base", BASE)
      out.put("auth", authOff())
      out
    }
    def made(opts: JMap[String, Object], at: String): Object =
      OptionUtility.walk(client(quiet(opts)).options(), at)
    rep.scope("lists") {
      rep.eq("lists.client", SdkTestSupport.jl("DELETE"), made(placed(path, SdkTestSupport.jl("DELETE")), path))
      rep.eq("lists.default", entry.default, made(om(), path))

      val sdk = client(quiet(om()))
      val utility = sdk.getUtility()
      val config = new LinkedHashMap[String, Object](Config.sharedConfig())
      val cfgopts = Struct.clone(Option(map(config.get("options"))).getOrElse(om()))
        .asInstanceOf[JMap[String, Object]]
      SdkTestSupport.place(cfgopts, path, SdkTestSupport.jl("GET", "POST", "PUT"))
      config.put("options", cfgopts)
      def configured(opts: JMap[String, Object]): Object = {
        val ctxmap = om("client" -> sdk, "utility" -> utility,
          "options" -> SdkTestSupport.atPath(quiet(opts)), "config" -> config)
        OptionUtility.walk(utility.makeOptions(utility.makeContext(ctxmap, sdk.getRootCtx())), path)
      }
      rep.eq("lists.config.client", SdkTestSupport.jl("DELETE"), configured(placed(path, SdkTestSupport.jl("DELETE"))))
      rep.eq("lists.config", SdkTestSupport.jl("GET", "POST", "PUT"), configured(om()))

      if (Option(map(config.get("feature"))).exists(_.get("retry") != null)) {
        val statuses = OptionUtility.featurePath("retry", "statuses")
        val opts = placed(OptionUtility.featurePath("retry", "active"), java.lang.Boolean.TRUE)
        SdkTestSupport.place(opts, statuses, SdkTestSupport.jl(Integer.valueOf(503)))
        val got = made(opts, statuses)
        rep.check("lists.feature", got match {
          case l: JList[_] => 1 == l.size() && SdkTestSupport.jeq(Integer.valueOf(503), l.get(0).asInstanceOf[Object])
          case _ => false
        }, "expected [503], got " + got)
      }
    }
    if (fails == rep.failures.size()) println("construction: a list replaces its default")
  }

  // Each map an option with a default sits in: an empty one is filled, and a
  // value of another kind is refused, never replaced by the defaults. So is one
  // in place of the feature map that test mode switches the mock on in.
  private def containers(rep: SdkTestReport): Unit = {
    val typed = ENTRIES.filter(e => e.active && e.default != null)
    val maps = typed.flatMap { e =>
      val keys = e.path.split("\\.", -1)
      (1 until keys.length).map(i => keys.take(i).mkString("."))
    }.distinct.sorted
    val fails = rep.failures.size()
    rep.check("maps.some", maps.nonEmpty, "this SDK's table has no option with a default inside a map")
    rep.scope("maps.empty") {
      for (path <- maps) {
        val empty = placed(SdkTestSupport.pathOf("base"), BASE)
        SdkTestSupport.place(empty, path, om())
        SdkTestSupport.place(empty, SdkTestSupport.pathOf("auth.active"), java.lang.Boolean.FALSE)
        val out = new ProjectNameSDK(empty).options()
        for (e <- typed if e.path.startsWith(path + ".")) {
          rep.eq("maps.default." + e.path, e.default, OptionUtility.walk(out, e.path))
        }
      }
    }
    val cases = maps.flatMap(path => List[Object](Integer.valueOf(123), "x").map(v => placed(path, v))) ++
      List(OptionUtility.OPTION.get("feature").path, SdkTestSupport.pathOf("feature.test")).map { path =>
        val opts = placed(path, Integer.valueOf(5))
        SdkTestSupport.place(opts, OptionUtility.OPTION.get("test.active").path, java.lang.Boolean.TRUE)
        opts
      }
    for (opts <- cases) {
      val err = refusal(opts)
      rep.check("maps.refused", null != err && "options_invalid" == err.code,
        String.valueOf(opts) + ": " + (if (null == err) "a client was built" else err.code + " " + err.getMessage))
    }
    if (fails == rep.failures.size()) {
      println("construction: refused " + cases.size + " value(s) given where a map is expected")
    }
  }

  // The credential a caller sets at the options a scheme binds goes out as the
  // scheme places it, for each scheme that places one where the primary does;
  // with auth switched off, none goes out.
  private def bound(rep: SdkTestReport): Unit = {
    val schemes = Config.makeConfig().get("schemes") match {
      case list: JList[_] => list.toArray.toList.map(one => map(one.asInstanceOf[Object])).filter(_ != null)
      case _ => Nil
    }
    if (schemes.isEmpty) {
      println("construction: the credential a scheme binds: skipped, this SDK declares no scheme")
      return
    }
    def where(scheme: JMap[String, Object]): String = Option(map(scheme.get("auth"))).map(_.get("in")) match {
      case Some(s: String) if s.nonEmpty => s
      case _ => "header"
    }
    val primary = where(schemes.head)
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
    val fails = rep.failures.size()
    val kinds = new ArrayList[String]()
    rep.scope("bound") {
      for ((scheme, i) <- schemes.zipWithIndex) {
        val kind = scheme.get("kind") match { case s: String => s; case _ => "" }
        if ("hmac" != kind && primary == where(scheme)) {
          val opts = om("base" -> BASE, "utility" -> om("fetcher" -> fetcher))
          SdkTestSupport.slotIds(scheme).zipWithIndex.foreach { case (id, at) =>
            SdkTestSupport.place(opts, id, if (0 == at) "k1" else "p1")
          }
          if (0 < i) SdkTestSupport.place(opts, "auth.scheme", scheme.get("name"))
          val auth = Option(map(scheme.get("auth"))).getOrElse(om())
          val name = auth.get("name") match { case s: String => s; case _ => "" }
          val header = (if (name.isEmpty) "authorization" else name).toLowerCase(java.util.Locale.ROOT)
          val prefix = auth.get("prefix") match { case s: String => s; case _ => "" }
          val value = if ("basic" == kind)
            Base64.getEncoder.encodeToString("k1:p1".getBytes(StandardCharsets.UTF_8)) else "k1"
          for (on <- List(true, false)) {
            val set = new LinkedHashMap[String, Object](opts)
            if (!on) {
              val off = new LinkedHashMap[String, Object](Option(map(set.get("auth"))).getOrElse(om()))
              off.put("active", java.lang.Boolean.FALSE)
              set.put("auth", off)
            }
            sent.clear()
            urls.clear()
            val res = client(set).direct(om("path" -> "/bound", "method" -> "GET"))
            rep.check("bound.ok", java.lang.Boolean.TRUE == res.get("ok"), kind + ": the request failed: " + res.get("err"))
            if (1 == sent.size()) {
              val headers = sent.get(0)
              val url = urls.get(0)
              val seen = url + " " + headers
              val query = Option(URI.create(url).getRawQuery).getOrElse("").split("&").filter(_.nonEmpty)
                .map(_.split("=", 2)).map(kv => URLDecoder.decode(kv(0), StandardCharsets.UTF_8) ->
                  URLDecoder.decode(if (1 < kv.length) kv(1) else "", StandardCharsets.UTF_8)).toMap
              val got: String = primary match {
                case "query" => query.getOrElse(name, null)
                case "cookie" => Option(headers.get("cookie")).getOrElse("").split(";").map(_.trim)
                  .find(_.startsWith(name + "=")).map(_.substring(name.length + 1)).orNull
                case _ => headers.get(header)
              }
              if (on) {
                rep.eq("bound.sent." + kind,
                  if ("header" == primary && prefix.nonEmpty) prefix + " " + value else value, got)
              } else {
                rep.check("bound.off." + kind, got == null, "auth is off, yet the credential went out: " + seen)
              }
            }
            else rep.eqI("bound.requests", 1, sent.size())
          }
          kinds.add(kind)
        }
      }
    }
    if (kinds.isEmpty) {
      println("construction: the credential a scheme binds: skipped, no scheme of this SDK places one " +
        "where its primary does")
    }
    else if (fails == rep.failures.size()) {
      println("construction: a credential bound by " + String.join(", ", kinds) +
        " goes where its scheme places it, and none with auth off")
    }
  }

  // A transport that keeps each request's URL and headers, lower-cased.
  private def recording(sent: JList[(String, JMap[String, String])]):
      (Context, String, JMap[String, Object]) => Object = (_, fullurl, fetchdef) => {
    val headers = new LinkedHashMap[String, String]()
    Option(map(fetchdef.get("headers"))).foreach(_.forEach((name, value) =>
      headers.put(name.toLowerCase(java.util.Locale.ROOT), String.valueOf(value))))
    sent.add((fullurl, headers))
    om("status" -> Integer.valueOf(200), "ok" -> java.lang.Boolean.TRUE,
      "json" -> ((() => new LinkedHashMap[String, Object]()): Supplier[Object]))
  }

  // What a caller can write into: the root context's options, at any depth, or
  // a new map in their place. None of it reaches a request or options(). A
  // subclass still reaches the client's own map, whose maps the table holds.
  private def written(rep: SdkTestReport): Unit = {
    val fails = rep.failures.size()
    val sent = new ArrayList[(String, JMap[String, String])]()
    val before = "http://before.example.test"
    val after = "http://after.example.test"
    val base = SdkTestSupport.pathOf("base")
    val cases = List(
      ("a header added inside the headers map", SdkTestSupport.pathOf("headers") + ".x-written", "written"),
      ("base replaced", base, after),
      ("a new map assigned", base, after))
    rep.scope("written") {
      for (((label, at, value), i) <- cases.zipWithIndex) {
        val sdk = client(om("auth" -> authOff(), "base" -> before, "headers" -> om("x-kept" -> "kept"),
          "utility" -> om("fetcher" -> recording(sent))))
        val root = sdk.getRootCtx()
        if (2 == i) {
          root.options = SdkTestSupport.atPath(om("base" -> after, "headers" -> om("x-written" -> "written")))
        } else {
          Struct.setpath(root.options, at, value)
        }
        rep.eq("written.inplace", value, OptionUtility.walk(root.options, at))
        sent.clear()
        val res = sdk.direct(om("path" -> "/written", "method" -> "GET"))
        rep.check("written.ok", java.lang.Boolean.TRUE == res.get("ok"), label + ": the request failed: " + res.get("err"))
        rep.eqI("written.requests", 1, sent.size())
        if (1 == sent.size()) {
          val (url, headers) = sent.get(0)
          rep.check("written.url", before + "/written" == url, label + ": the request went to " + url)
          rep.check("written.kept", "kept" == headers.get("x-kept"), label + ": the header built with is not sent: " + headers)
          rep.check("written.header", !headers.containsKey("x-written"), label + ": a header written in is sent: " + headers)
        }
        val read = SdkTestSupport.atHome(sdk.options())
        rep.check("written.read", before == read.get("base") && OptionUtility.walk(read, "headers.x-written") == null,
          label + ": options() reads a write: " + read)
      }
    }
    if (fails == rep.failures.size()) println("options written: " + cases.size + " writes, no request changed")
  }

  // The client's options are a private field that options() copies: a
  // subclass can neither read nor assign them.
  private def closed(rep: SdkTestReport): Unit = {
    val open = classOf[SCALAPACKAGE.core.SdkClient].getDeclaredMethods.filter(m =>
      ("_options" == m.getName || "_options_$eq" == m.getName) &&
        !java.lang.reflect.Modifier.isPrivate(m.getModifiers))
    rep.check("closed.options", open.isEmpty, "the client's options are reached through " + open.mkString(", "))
  }

  // A call's own headers go with that call alone, over the client's of the same
  // name in any case; a null one leaves the client's out of that call, and a
  // credential among them is masked from then on.
  private def callHeaders(rep: SdkTestReport): Unit = {
    val fails = rep.failures.size()
    val token = "CALLTOKEN-q8w6e4r2"
    val sent = new ArrayList[(String, JMap[String, String])]()
    // Each name the transport was given, in the case it was given in.
    var names = List[String]()
    val fetcher = recording(sent)
    rep.scope("callheaders") {
      val sdk = client(om("auth" -> authOff(), "base" -> "http://call.example.test",
        "headers" -> om("x-kept" -> "kept", "x-over" -> "client"),
        "utility" -> om("fetcher" -> ((ctx: Context, url: String, fetchdef: JMap[String, Object]) => {
          names = Option(map(fetchdef.get("headers"))).map(_.keySet().toArray.toList.map(String.valueOf))
            .getOrElse(Nil)
          fetcher(ctx, url, fetchdef)
        }))))
      for (c <- 0 until 2) {
        val fetchargs = om("path" -> "/call", "method" -> "GET")
        if (0 == c) {
          fetchargs.put("ctrl", om("headers" -> om("X-Over" -> "call", "x-kept" -> null, "x-call-token" -> token)))
        }
        sent.clear()
        sdk.direct(fetchargs)
        rep.eqI("callheaders.sent", 1, sent.size())
        if (1 == sent.size()) {
          val headers = sent.get(0)._2
          rep.eqI("callheaders.once", 1, names.count(_.equalsIgnoreCase("x-over")))
          if (0 == c) {
            rep.eq("callheaders.over", "call", headers.get("x-over"))
            rep.check("callheaders.null", !headers.containsKey("x-kept"), "a null one sent the client's: " + headers)
            rep.eq("callheaders.own", token, headers.get("x-call-token"))
          } else {
            rep.eq("callheaders.next", "client", headers.get("x-over"))
            rep.eq("callheaders.kept", "kept", headers.get("x-kept"))
            rep.check("callheaders.gone", !headers.containsKey("x-call-token"), "the next call sent the first's: " + headers)
          }
        }
      }
      val cleaned = sdk.getUtility().clean(sdk.getRootCtx(), token)
      rep.check("callheaders.masked", !String.valueOf(cleaned).contains(token),
        "a credential a call sends is not masked: " + cleaned)
    }
    if (fails == rep.failures.size()) println("call headers: the first call's own went with it alone")
  }
}
