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
    station(rep)
    renamedHeader(rep)
    defaultHeaders(rep)
    directHeaders(rep)
    refusals(rep)
    requiredOption(rep)
    earlierForms(rep)
    deepest(rep)
    testSwitch(rep)
    listsReplace(rep)
    containers(rep)
    bound(rep)
    written(rep)
    closed(rep)
    callHeaders(rep)
    setNames(rep)
    setChosen(rep)
    setRefused(rep)
    setPlacement(rep)
    setPlaced(rep)
    setCallerHeader(rep)
    setFeature(rep)
    rep.finish("CONSTRUCTION")
  }

  // The sets of schemes a client chooses between, and the first.
  private lazy val SETS: List[JMap[String, Object]] = SdkTestSupport.sets()
  private lazy val FIRST: JMap[String, Object] = SETS.headOption.orNull

  private def strings(list: Object): List[String] = list match {
    case l: JList[_] => l.toArray.toList.map(String.valueOf)
    case _ => Nil
  }

  private def idPath(id: String): String = OptionUtility.path(id)

  private def schemesOf(set: JMap[String, Object]): List[JMap[String, Object]] = OptionUtility.setSchemes(set)

  private def nameOf(node: JMap[String, Object]): String =
    (if (node == null) null else node.get("name")) match { case s: String => s; case _ => "" }

  private def kindOf(node: JMap[String, Object]): String =
    (if (node == null) null else node.get("kind")) match { case s: String => s; case _ => "" }

  private def firstScheme(config: JMap[String, Object]): JMap[String, Object] = config.get("schemes") match {
    case list: JList[_] if !list.isEmpty => map(list.get(0).asInstanceOf[Object])
    case _ => null
  }

  // A list the first scheme declares, else the config's.
  private def declared(config: JMap[String, Object], key: String): List[String] = {
    val scheme = firstScheme(config)
    strings(if (scheme != null && scheme.get(key).isInstanceOf[JList[_]]) scheme.get(key) else config.get(key))
  }

  // What the first set is refused without, the options that set it, and
  // whether it signs, by path.
  private def firstRequired(config: JMap[String, Object]): List[String] =
    if (FIRST != null) strings(FIRST.get("credential")).map(idPath) else declared(config, "credential")

  private def firstNeeds(config: JMap[String, Object]): List[String] =
    if (FIRST != null) strings(FIRST.get("option")).map(idPath) else declared(config, "needs")

  // A header name in lower case, and with its first letter upper case.
  private def spellings(name: String): List[String] = {
    val lower = name.toLowerCase(java.util.Locale.ROOT)
    List(lower, lower.substring(0, 1).toUpperCase(java.util.Locale.ROOT) + lower.substring(1))
  }

  // The headers of a request, as spelled.
  private def headersIn(fetchdef: JMap[String, Object]): List[(String, String)] =
    Option(map(fetchdef.get("headers"))).toList.flatMap(headers =>
      headers.keySet().toArray.toList.map(name => (String.valueOf(name), String.valueOf(headers.get(name)))))

  // The values a request carries under a header name, however it is spelled.
  private def valuesOf(headers: List[(String, String)], name: String): List[String] =
    headers.filter(_._1.equalsIgnoreCase(name)).map(_._2)

  // The header a scheme that places its credential in one declares, or null.
  private def declaredHeader(scheme: JMap[String, Object]): String = {
    val auth = Option(map(scheme.get("auth"))).getOrElse(om())
    val where = auth.get("in") match { case s: String => s; case _ => "header" }
    if ("hmac" == kindOf(scheme) || "header" != where) null
    else auth.get("name") match { case s: String if s.nonEmpty => s; case _ => "Authorization" }
  }

  private def firstSigns(config: JMap[String, Object]): Boolean =
    (if (FIRST != null) schemesOf(FIRST) else Option(firstScheme(config)).toList).exists(s => "hmac" == kindOf(s))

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

  // The active feature that resolves the credential, in these options.
  private def resolver(options: JMap[String, Object]): Option[String] =
    List("secrets", "station").find(name =>
      java.lang.Boolean.TRUE == OptionUtility.walk(options, OptionUtility.featurePath(name, "active")))

  // Why a config that starts such a feature leaves the keyless tests nothing to prove.
  private def resolved(): Option[String] =
    resolver(client(om("base" -> BASE, "auth" -> authOff())).options())
      .map(name => "keyless: skipped, the " + name + " feature resolves the credential")

  private def station(rep: SdkTestReport): Unit = {
    def at(active: java.lang.Boolean) =
      SdkTestSupport.atPath(om("feature" -> om("station" -> om("active" -> active))))
    rep.check("station.resolver", resolver(at(java.lang.Boolean.TRUE)).contains("station"),
      "an active station resolves nothing")
    rep.check("station.off", resolver(at(java.lang.Boolean.FALSE)).isEmpty,
      "a station switched off resolves the credential")
  }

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
    val credential = firstRequired(config)
    // The placement of each scheme of the first set that sends a credential.
    val placing = (if (FIRST != null) schemesOf(FIRST).map(s => map(s.get("auth")))
      else List(map(options.get("auth")))).map(a => Option(a).getOrElse(om()))
    val kinds = if (FIRST != null) schemesOf(FIRST).map(kindOf) else List("")

    if (firstSigns(config)) {
      println("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    }
    resolved() match {
      case Some(why) =>
        println(why)
        return
      case None =>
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

    if (credential.nonEmpty) {
      rep.scope("keyless.refused") {
        val err =
          try { client(opts); null }
          catch { case e: SdkError => e }
        rep.check("keyless.refused", err != null, "a client without its credential was not refused")
        if (err != null) {
          rep.eq("keyless.refused.code", "auth_required", err.code)
          credential.foreach(name => rep.check("keyless.refused.names", err.msg.contains(name), name + ": " + err.msg))
          rep.check("keyless.refused.escape",
            err.msg.contains("set " + SdkTestSupport.pathOf("auth.active") + " to false"), err.msg)
        }
        rep.eqI("keyless.refused.sent", 0, sent.size())
      }
      if (rep.failures.isEmpty) println("keyless: refused without " + credential.mkString(", "))
      return
    }

    rep.scope("keyless.sent") {
      val res = client(opts).direct(om("path" -> "/keyless", "method" -> "GET"))
      rep.check("keyless.ok", java.lang.Boolean.TRUE == res.get("ok"), "the request failed: " + res.get("err"))
      rep.eqI("keyless.requests", 1, sent.size())
      if (1 == sent.size()) {
        val headers = sent.get(0)
        val seen = urls.get(0) + " " + headers
        for ((auth, kind) <- placing.zip(kinds) if "hmac" != kind) {
          val name = auth.get("name") match { case s: String => s; case _ => "" }
          val place = auth.get("in") match { case s: String => s; case _ => "" }
          val absent = List("authorization", "cookie") ++
            (if (("" == place || "header" == place) && name.nonEmpty) List(name.toLowerCase(java.util.Locale.ROOT))
             else Nil)
          absent.foreach(header => rep.check("keyless.header", !headers.containsKey(header), header + " was sent: " + seen))
          if ("query" == place && name.nonEmpty) {
            Option(URI.create(urls.get(0)).getRawQuery).getOrElse("").split("&").filter(_.nonEmpty).foreach { pair =>
              val key = URLDecoder.decode(pair.split("=", 2)(0), StandardCharsets.UTF_8)
              rep.check("keyless.query", name != key, "the credential parameter was sent: " + seen)
            }
          }
        }
        val prefixed = "(?i)^(basic|bearer)\\b".r
        headers.values().forEach(value =>
          rep.check("keyless.prefixed", prefixed.findFirstIn(value).isEmpty, "a credential header was sent: " + seen))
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
    val credential = firstRequired(config)
    val needs = firstNeeds(config)

    if (firstSigns(config)) {
      println("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    }
    resolved() match {
      case Some(why) =>
        println(why)
        return
      case None =>
    }
    if (keyed(options)) {
      println("keyless: skipped, this SDK's config sets a credential")
      return
    }

    // The headers the transport was given last, as spelled.
    var wire: List[(String, String)] = Nil
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, _, fetchdef) => {
      wire = headersIn(fetchdef)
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

    val keys = if (needs.isEmpty) SdkTestSupport.credential("k1") else holding(needs, "k1")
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
      val keyed = answer(keys)
      said("keyless.401.keyed", bare, keyed, "keyless: 401 with a credential reads " + keyed)
    }
    if (credential.nonEmpty) return

    // The caller's own header under the scheme's name, in lower case and with its
    // first letter upper case: it goes out where the client places no credential
    // and gives way to the one it places, one header either way, and the refusal
    // names no option. A set of several schemes has no one name.
    val lone = FIRST == null || 1 == schemesOf(FIRST).size
    val auth = Option(if (FIRST == null) null else schemesOf(FIRST).headOption.map(s => map(s.get("auth"))).orNull)
      .orElse(Option(map(options.get("auth")))).getOrElse(om())
    // The config omits the name where it is the default.
    val lower = (auth.get("name") match {
      case s: String => s
      case _ => if (needs.isEmpty) "" else "authorization"
    }).toLowerCase(java.util.Locale.ROOT)
    val place = auth.get("in") match { case s: String if s.nonEmpty => s; case _ => "header" }
    if (!lone || "header" != place || lower.isEmpty) {
      println("keyless: 401 with the caller's own header: none, the scheme places no header")
      return
    }
    rep.scope("keyless.own") {
      val bare = "request: 401: Unauthorized"
      var sent = 0
      var replaced = 0
      var read = 0
      for (own <- spellings(lower); (set, held) <- List((om(), false), (om("auth" -> authOff()), false), (keys, true))) {
        val got = answer(over(set, "headers" -> om(own -> "OWN01")))
        val values = valuesOf(wire, lower)
        rep.eqI("keyless.own.once", 1, values.size)
        rep.check("keyless.own.value", held != values.contains("OWN01"), own + " with " + set + ": " + wire)
        rep.eq("keyless.own.bare", bare, got)
        if (held) replaced += 1 else sent += 1
        if (bare == got) read += 1
      }
      if (rep.failures.isEmpty) println("keyless: 401 with the caller's own header: sent " + sent + ", replaced " +
        replaced + ", bare " + read)
    }
  }

  // The client of these options, and the headers of one direct call it makes, as spelled.
  private def headersOf(rep: SdkTestReport, options: JMap[String, Object],
      args: (String, Object)*): (ProjectNameSDK, List[(String, String)]) = {
    val sent = new ArrayList[List[(String, String)]]()
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, _, fetchdef) => {
      sent.add(headersIn(fetchdef))
      om("status" -> Integer.valueOf(200), "ok" -> java.lang.Boolean.TRUE,
        "json" -> ((() => new LinkedHashMap[String, Object]()): Supplier[Object]))
    }
    val sdk = client(over(options, "base" -> BASE, "utility" -> om("fetcher" -> fetcher)))
    val res = sdk.direct(over(om("path" -> "/probe", "method" -> "GET"), args*))
    rep.check("headersOf.ok", java.lang.Boolean.TRUE == res.get("ok") && 1 == sent.size(),
      "the request failed: " + res.get("err") + ", " + sent.size() + " sent")
    (sdk, if (sent.isEmpty) Nil else sent.get(0))
  }

  // auth.name moves the credential of a set of one scheme. The caller's header
  // under either name goes out where the client places none, and is a value to
  // clean; both names give way to a credential the client places.
  private def renamedHeader(rep: SdkTestReport): Unit = {
    val config = Config.makeConfig()
    val header = if (1 == schemesOf(FIRST).size) declaredHeader(schemesOf(FIRST).head) else null
    if (header == null || keyed(configured(config))) {
      println("SKIP renamed: the first set of this SDK places no one header a client could rename")
      return
    }
    resolved() match {
      case Some(why) =>
        println(why)
        return
      case None =>
    }
    val fails = rep.failures.size()
    val renamed = "X-App-Id"
    val without = om("auth" -> om("name" -> renamed, "active" -> java.lang.Boolean.FALSE)) ::
      (if (firstRequired(config).isEmpty) List(om("auth" -> om("name" -> renamed))) else Nil)
    var sent = 0
    var replaced = 0
    rep.scope("renamed") {
      for (own <- spellings(header) ++ spellings(renamed)) {
        val caller = om(own -> "RENAMED01")
        for (options <- without) {
          val (sdk, wire) = headersOf(rep, over(options, "headers" -> caller))
          rep.check("renamed.sent", List(own) == wire.filter(_._2.contains("RENAMED01")).map(_._1),
            own + " did not go out once with " + options + ": " + wire)
          val cleaned = sdk.getUtility().clean(sdk.getRootCtx(), "RENAMED01")
          rep.check("renamed.clean", !String.valueOf(cleaned).contains("RENAMED01"),
            own + " went out unregistered: " + cleaned)
          sent += 1
        }
        val options = over(holding(firstNeeds(config), "KEYED01"), "headers" -> caller)
        SdkTestSupport.place(options, "auth.name", renamed)
        val wire = headersOf(rep, options)._2
        rep.check("renamed.replaced", !wire.exists(_._2.contains("RENAMED01")),
          own + " went out beside the credential: " + wire)
        rep.eqI("renamed.once", 1, valuesOf(wire, renamed).size)
        replaced += 1
      }
    }
    if (fails == rep.failures.size()) {
      println("renamed: the caller's header went out " + sent + " time(s) and gave way " + replaced + " time(s)")
    }
  }

  // A client's header replaces the default of the same name, so one goes out.
  private def defaultHeaders(rep: SdkTestReport): Unit = rep.scope("defaultheaders") {
    val defaults = Option(map(configured(Config.sharedConfig()).get("headers"))).getOrElse(om())
    for (name <- defaults.keySet().toArray(Array.empty[String]).toList; own <- spellings(name)) {
      val wire = headersOf(rep, om("auth" -> authOff(), "headers" -> om(own -> "CLIENT01")))._2
      rep.check("defaultheaders.once", List("CLIENT01") == valuesOf(wire, name), own + ": " + wire)
    }
  }

  // A direct call's headers replace the client's of the same name, and the credential
  // it would send there, so one goes out.
  private def directHeaders(rep: SdkTestReport): Unit = rep.scope("directheaders") {
    val switchedOff = om("auth" -> authOff())
    val declared = schemesOf(FIRST).headOption.flatMap(s => Option(declaredHeader(s))).toList
    val keyed = declared.filter(_ => 1 == schemesOf(FIRST).size)
      .map(name => (name, holding(firstNeeds(Config.makeConfig()), "KEYED01")))
    for ((name, options) <- ("x-probe-a" :: declared).map(name => (name, switchedOff)) ++ keyed;
         (own, call) <- spellings(name).zip(spellings(name).reverse)) {
      val wire = headersOf(rep, over(options, "headers" -> om(own -> "CLIENT01")),
        "headers" -> om(call -> "CALL01"))._2
      rep.check("directheaders.once", List("CALL01") == valuesOf(wire, name), call + " over " + own + ": " + wire)
    }
  }

  // Where the model moves or retires an option, a caller setting it at its
  // earlier path is refused, naming where to set it now: every option that
  // path moved to.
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
    }
    if (fails == rep.failures.size()) {
      println("construction: refused " + paths.size + " moved and " + retired.size + " retired option(s)")
      if (unused.nonEmpty) println("construction: refused " + unused.size + " option(s) no scheme reads")
    }
  }

  private def activePath(name: String): String = SdkTestSupport.pathOf("feature." + name + ".active")

  // Options for a live client that turns each of these features on.
  private def turningOn(names: List[String], testmode: Boolean = false): JMap[String, Object] = {
    val opts = SdkTestSupport.atPath(om("base" -> BASE, "auth" -> authOff()))
    names.foreach(name => SdkTestSupport.place(opts, activePath(name), java.lang.Boolean.TRUE))
    if (testmode) SdkTestSupport.place(opts, SdkTestSupport.pathOf("test.active"), java.lang.Boolean.TRUE)
    opts
  }

  // The config as a model that turns the feature on leaves it.
  private def switchedOn(name: String): JMap[String, Object] = {
    val config = Config.makeConfig()
    val inside = SdkTestSupport.pathOf("feature") + "." + name + "."
    val path = activePath(name)
    SdkTestSupport.place(config, if (path.startsWith(inside)) "feature." + name + ".options." + path.stripPrefix(inside)
      else "options." + path, java.lang.Boolean.TRUE)
    config
  }

  // The options a client makes of these, each at its path, under a config.
  private def madeUnder(options: JMap[String, Object], config: JMap[String, Object]): JMap[String, Object] = {
    val sdk = ProjectNameSDK.testSDK()
    val utility = sdk.getUtility()
    utility.makeOptions(utility.makeContext(om("client" -> sdk, "utility" -> utility,
      "options" -> options, "config" -> config), sdk.getRootCtx()))
  }

  // A client outside test mode has to set a required option, and one of a
  // feature's only where it turns the feature on, however it does.
  private def requiredOption(rep: SdkTestReport): Unit = {
    val required = ENTRIES.filter(_.required)
    if (required.isEmpty) {
      println("required: skipped, this SDK requires no option")
      return
    }
    val fails = rep.failures.size()
    var refused = 0
    var created = 0
    rep.scope("required") {
      // A test client is refused for none, and shows which start with no value.
      val names = required.map(_.feature).filter(name => name != null && "test" != name).distinct
      val held = madeUnder(turningOn(names, testmode = true), Config.makeConfig())
      val unset = required.filter(entry => OptionUtility.walk(held, entry.path) match {
        case null => true
        case value: String => value.isEmpty
        case _ => false
      })
      val starts = madeUnder(turningOn(Nil, testmode = true), Config.makeConfig())
      val own = names.filter(name => java.lang.Boolean.TRUE == OptionUtility.walk(starts, activePath(name)))

      def judge(options: JMap[String, Object], config: JMap[String, Object], on: List[String]): Unit = {
        val err = try { madeUnder(options, config); null } catch { case e: SdkError => e }
        val got = if (err == null) "a client" else err.code + ": " + err.msg
        unset.find(entry => entry.feature == null || on.contains(entry.feature)) match {
          case None =>
            rep.check("required.created", err == null, "expected a client, got " + got)
            created += 1
          case Some(want) =>
            rep.check("required.refused", err != null && "option_required" == err.code &&
              err.msg.endsWith(": the " + want.path + " option is required"),
              "expected option_required for " + want.path + ", got " + got)
            refused += 1
        }
      }

      judge(turningOn(Nil), Config.makeConfig(), own)
      for (name <- names) {
        val others = own.filter(_ != name)
        val off = turningOn(Nil)
        SdkTestSupport.place(off, activePath(name), java.lang.Boolean.FALSE)
        judge(turningOn(List(name)), Config.makeConfig(), name :: others)
        judge(turningOn(Nil), switchedOn(name), name :: others)
        judge(off, Config.makeConfig(), others)
        judge(off, switchedOn(name), others)
        if (activePath(name) == SdkTestSupport.pathOf("feature") + "." + name + ".active") {
          val listed = turningOn(Nil)
          SdkTestSupport.place(listed, SdkTestSupport.pathOf("feature"),
            SdkTestSupport.jl(om("name" -> name, "active" -> java.lang.Boolean.TRUE)), replace = true)
          judge(listed, Config.makeConfig(), name :: others)
        }
      }
    }
    if (fails == rep.failures.size()) {
      println("required: refused " + refused + " client(s), created " + created + " with its feature off")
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
        SdkTestSupport.place(opts, OptionUtility.featurePath("retry", "jitter"), java.lang.Boolean.FALSE)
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
  // scheme places it, for each scheme a set sends alone that places one, where
  // that scheme declares it; with auth switched off, none goes out.
  private def bound(rep: SdkTestReport): Unit = {
    val schemes = SETS.map(schemesOf).collect { case List(one) => one }
      .filter(s => List("apikey", "bearer", "basic").contains(kindOf(s)))
    if (schemes.isEmpty) {
      println("SKIP construction: this SDK declares no scheme placing a credential that a set sends alone")
      return
    }
    def where(scheme: JMap[String, Object]): String = Option(map(scheme.get("auth"))).map(_.get("in")) match {
      case Some(s: String) if s.nonEmpty => s
      case _ => "header"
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
    val fails = rep.failures.size()
    val kinds = new ArrayList[String]()
    rep.scope("bound") {
      for (scheme <- schemes) {
        val kind = kindOf(scheme)
        val primary = where(scheme)
        locally {
          val opts = om("base" -> BASE, "utility" -> om("fetcher" -> fetcher))
          SdkTestSupport.slotIds(scheme).zipWithIndex.foreach { case (id, at) =>
            SdkTestSupport.place(opts, id, if (0 == at) "k1" else "p1")
          }
          if (nameOf(scheme).nonEmpty) SdkTestSupport.place(opts, "auth.scheme", nameOf(scheme))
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
    if (fails == rep.failures.size()) {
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

  // The options a client of this SDK's own config makes, at their paths. A
  // base of its own leaves the set to the caller and the values.
  private def chose(options: JMap[String, Object]): JMap[String, Object] = {
    val client = ProjectNameSDK.testSDK(null, null)
    val utility = client.getUtility()
    val passed = om("base" -> BASE)
    passed.putAll(options)
    val ctxmap = om("client" -> client, "utility" -> utility,
      "options" -> SdkTestSupport.atPath(passed), "config" -> Config.makeConfig())
    utility.makeOptions(utility.makeContext(ctxmap, client.getRootCtx()))
  }

  private def chosenSet(options: JMap[String, Object]): Object =
    OptionUtility.walk(chose(options), SdkTestSupport.pathOf("auth.scheme"))

  private def refusedBy(rep: SdkTestReport, label: String, options: JMap[String, Object], code: String,
      words: String*): Unit = {
    val err = try { chose(options); null } catch { case e: SdkError => e }
    rep.check(label, err != null, "these options were not refused: " + options)
    if (err != null) {
      rep.eq(label + ".code", code, err.code)
      words.foreach(word => rep.check(label + ".words", err.msg.contains(word), word + ": " + err.msg))
    }
  }

  // These options with each of these keys set over them.
  private def over(options: JMap[String, Object], keys: (String, Object)*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object](options)
    keys.foreach { case (k, v) => out.put(k, v) }
    out
  }

  private def authOf(name: Object, more: (String, Object)*): JMap[String, Object] =
    om((("scheme" -> name) +: more)*)

  private def hasFeature(name: String): Boolean =
    Option(map(Config.makeConfig().get("feature"))).exists(_.get(name) != null)

  private def setSigns(set: JMap[String, Object]): Boolean = schemesOf(set).exists(s => "hmac" == kindOf(s))

  // A value for each option a set's schemes read, and the signer on where the
  // set signs and this SDK carries it.
  private def keysOf(set: JMap[String, Object]): JMap[String, Object] = {
    val keys = holding(SdkTestSupport.setIds(set).map(idPath), "v1")
    if (setSigns(set) && hasFeature("hmac")) {
      SdkTestSupport.place(keys, SdkTestSupport.pathOf("feature.hmac.active"), java.lang.Boolean.TRUE)
    }
    keys
  }

  // The options with the secrets and station features off, where this SDK carries
  // them: a model that switches one on exempts every client from the refusal.
  private def quietly(options: JMap[String, Object]): JMap[String, Object] = {
    List("secrets", "station").filter(hasFeature).foreach(name =>
      SdkTestSupport.place(options, SdkTestSupport.pathOf("feature." + name + ".active"), java.lang.Boolean.FALSE))
    options
  }

  // Whether a client of a set can be built outside test mode.
  private def buildable(set: JMap[String, Object]): Boolean =
    !setSigns(set) || hasFeature("hmac") || strings(set.get("credential")).isEmpty

  // The message of a request the server refused as unauthorized, and the headers
  // it carried as spelled, for a client of these options.
  private def answer401(rep: SdkTestReport, options: JMap[String, Object]): (String, List[(String, String)]) = {
    var wire: List[(String, String)] = Nil
    val fetcher: (Context, String, JMap[String, Object]) => Object = (_, _, fetchdef) => {
      wire = headersIn(fetchdef)
      om("status" -> Integer.valueOf(401), "statusText" -> "Unauthorized",
        "headers" -> om("content-type" -> "application/json"),
        "json" -> ((() => new LinkedHashMap[String, Object]()): Supplier[Object]))
    }
    val opts = om("base" -> BASE, "utility" -> om("fetcher" -> fetcher))
    opts.putAll(options)
    val sdk = client(opts)
    val utility = sdk.getUtility()
    val point = om("parts" -> new ArrayList[Object](), "args" -> om("params" -> new ArrayList[Object]()),
      "params" -> new ArrayList[Object](), "alias" -> om(), "transform" -> om())
    val ctx = utility.makeContext(om("opname" -> "list", "point" -> point), sdk.getRootCtx())
    utility.makeSpec(ctx)
    utility.makeRequest(ctx)
    utility.makeResponse(ctx)
    rep.eqI("answer401.status", 401, ctx.result.status)
    (ctx.result.err match {
      case e: SdkError => e.msg
      case other => String.valueOf(other)
    }, wire)
  }

  // A set is named by its schemes' declared names joined by +, in any order; a
  // set of one scheme by that name, or by a kind no other scheme has. A name no
  // set sends alone, an unknown name and a shared kind are refused, listing the sets.
  private def setNames(rep: SdkTestReport): Unit = {
    val named = SETS.filter(s => nameOf(s).nonEmpty && buildable(s))
    if (named.isEmpty) {
      println("SKIP sets: this SDK declares no named set")
      return
    }
    val fails = rep.failures.size()
    val schemes = SETS.flatMap(schemesOf).distinctBy(nameOf)
    val kinds = schemes.map(kindOf)
    var bykind = 0
    var refused = 1
    rep.scope("sets.named") {
      for (set <- named) {
        val names = schemesOf(set).map(nameOf)
        for (name <- List(nameOf(set), names.reverse.mkString("+"))) {
          rep.eq("sets.named." + name, nameOf(set), chosenSet(over(keysOf(set), "auth" -> authOf(name))))
        }
        val kind = kindOf(schemesOf(set).head)
        if (1 == names.size && 1 == kinds.count(kind == _) && !schemes.exists(s => kind == nameOf(s))) {
          rep.eq("sets.bykind." + kind, nameOf(set), chosenSet(over(keysOf(set), "auth" -> authOf(kind))))
          bykind += 1
        }
      }
      refusedBy(rep, "sets.unknown", om("auth" -> authOf("zznoset")), "scheme_unknown", "'zznoset'",
        SETS.map(nameOf).mkString(", "))
      val alone = SETS.map(schemesOf).collect { case List(one) => nameOf(one) }.toSet
      schemes.find(s => !alone.contains(nameOf(s))).foreach { inner =>
        refusedBy(rep, "sets.inner", om("auth" -> authOf(nameOf(inner))), "scheme_unknown",
          "'" + nameOf(inner) + "'", nameOf(SETS.find(set => schemesOf(set).exists(x => nameOf(inner) == nameOf(x))).get))
        refused += 1
      }
      kinds.find(k => 1 < kinds.count(k == _) && !schemes.exists(s => k == nameOf(s))).foreach { shared =>
        refusedBy(rep, "sets.shared", om("auth" -> authOf(shared)), "scheme_ambiguous", "'" + shared + "'")
        refused += 1
      }
    }
    if (fails == rep.failures.size()) {
      println("sets: named " + named.size + " set(s), " + bykind + " by kind, refused " + refused + " name(s)")
    }
  }

  // With none named, the server in use names the set; else the first set whose
  // every option has a value; else the first, sent with what it has.
  private def setChosen(rep: SdkTestReport): Unit = {
    val usable = SETS.filter(buildable)
    if (SETS.size < 2 || usable.size < 2) {
      println("SKIP sets: this SDK declares one set")
      return
    }
    val fails = rep.failures.size()
    var met = 0
    var byserver = 0
    rep.scope("sets.chosen") {
      for (set <- usable) {
        val ids = SdkTestSupport.setIds(set)
        val expected = SETS.find(s => SdkTestSupport.setIds(s).forall(ids.contains)).get
        rep.eq("sets.chosen." + nameOf(set), nameOf(expected), chosenSet(keysOf(set)))
        if (expected eq set) met += 1
      }
      rep.eq("sets.chosen.test", nameOf(FIRST), chosenSet(om("test" -> om("active" -> java.lang.Boolean.TRUE))))
      val servers = Config.makeConfig().get("servers") match {
        case l: JList[_] => l.toArray.toList.map(one => map(one.asInstanceOf[Object])).filter(s => s != null && s.get("set") != null)
        case _ => Nil
      }
      for (server <- servers) {
        SETS.find(s => server.get("set") == nameOf(s)).filter(buildable).foreach { set =>
          rep.eq("sets.server." + nameOf(set), nameOf(set),
            chosenSet(over(keysOf(set), "server" -> om("name" -> server.get("name")))))
          byserver += 1
        }
      }
    }
    if (fails == rep.failures.size()) {
      println("sets: chose " + met + " of " + usable.size + " set(s) by their values, " + byserver + " by the server")
    }
  }

  // Where the project requires its credential, a client no set of which it can
  // send is refused, naming every set that needs one, sets by or and options by
  // and; a set the caller names is refused without its own options, by path.
  private def setRefused(rep: SdkTestReport): Unit = {
    val required = SETS.filter(s => strings(s.get("credential")).nonEmpty)
    val firstcred = strings(if (FIRST == null) null else FIRST.get("credential"))
    if (required.isEmpty || firstcred.isEmpty) {
      println("SKIP sets: this SDK's project requires no credential of its first set")
      return
    }
    val fails = rep.failures.size()
    var named = 0
    rep.scope("sets.refused") {
      val words = if (1 < required.size)
        "set " + required.map(set => strings(set.get("credential")).map(id => "`" + idPath(id) + "`").mkString(" and "))
          .mkString(", or ")
      else "set the " + firstcred.map(idPath).mkString(" and ") + " option"
      refusedBy(rep, "sets.refused.none", quietly(om()), "auth_required", words,
        "set " + SdkTestSupport.pathOf("auth.active") + " to false")
      for (set <- required.filter(s => nameOf(s).nonEmpty && buildable(s))) {
        refusedBy(rep, "sets.refused." + nameOf(set), over(quietly(om()), "auth" -> authOf(nameOf(set))), "auth_required",
          "set the " + strings(set.get("credential")).map(idPath).mkString(" and ") + " option")
        chose(over(quietly(keysOf(set)), "auth" -> authOf(nameOf(set))))
        named += 1
      }
    }
    if (fails == rep.failures.size()) {
      println("sets: refused naming " + required.size + " set(s), and " + named + " named set(s) without their own options")
    }
  }

  // auth.name and auth.prefix place the credential of a set of one scheme; a
  // set of several places each where the API declares it, and refuses either.
  private def setPlacement(rep: SdkTestReport): Unit = {
    val several = SETS.filter(s => 1 < schemesOf(s).size && buildable(s))
    if (several.isEmpty) {
      println("SKIP sets: every set of this SDK holds one scheme")
      return
    }
    val fails = rep.failures.size()
    rep.scope("sets.placement") {
      for (set <- several; key <- List("name", "prefix")) {
        refusedBy(rep, "sets.placement." + key, over(keysOf(set), "auth" -> authOf(nameOf(set), key -> "zz")),
          "set_placement", "'" + nameOf(set) + "'", SdkTestSupport.pathOf("auth." + key))
      }
    }
    if (fails == rep.failures.size()) {
      println("sets: refused auth.name and auth.prefix for " + several.size + " set(s) of several schemes")
    }
  }

  // What one request of a client of these options carried.
  private def sentWith(rep: SdkTestReport, options: JMap[String, Object]): (String, JMap[String, String]) = {
    val sent = new ArrayList[(String, JMap[String, String])]()
    val opts = new LinkedHashMap[String, Object](options)
    opts.put("base", BASE)
    opts.put("utility", om("fetcher" -> recording(sent)))
    val res = client(opts).direct(om("path" -> "/probe", "method" -> "GET"))
    rep.check("sentWith.ok", java.lang.Boolean.TRUE == res.get("ok"), "the request failed: " + res.get("err"))
    if (sent.isEmpty) ("", new LinkedHashMap[String, String]()) else sent.get(0)
  }

  // What one request carries under a scheme, where that scheme places it.
  private def carried(wire: (String, JMap[String, String]), scheme: JMap[String, Object]): String = {
    val auth = Option(map(scheme.get("auth"))).getOrElse(om())
    val name = auth.get("name") match { case s: String => s; case _ => "Authorization" }
    val (url, headers) = wire
    val found: List[String] = auth.get("in") match {
      case "query" =>
        Option(URI.create(url).getRawQuery).getOrElse("").split("&").filter(_.nonEmpty).toList
          .map(_.split("=", 2)).filter(kv => name == URLDecoder.decode(kv(0), StandardCharsets.UTF_8))
          .map(kv => URLDecoder.decode(if (1 < kv.length) kv(1) else "", StandardCharsets.UTF_8))
      case "cookie" =>
        Option(headers.get("cookie")).getOrElse("").split(";").toList.map(_.trim.split("=", 2))
          .filter(kv => name == kv(0)).map(kv => if (1 < kv.length) kv(1) else "")
      case _ => Option(headers.get(name.toLowerCase(java.util.Locale.ROOT))).toList
    }
    if (found.isEmpty) null else found.mkString(", ")
  }

  private def formed(scheme: JMap[String, Object], value: String): String = {
    val auth = Option(map(scheme.get("auth"))).getOrElse(om())
    val where = auth.get("in") match { case s: String => s; case _ => "header" }
    val prefix = auth.get("prefix") match { case s: String if "header" == where => s; case _ => "" }
    if (prefix.isEmpty) value else prefix + " " + value
  }

  // With no feature placing it, each scheme of a set of several sends its own
  // options where the API declares it, whether the set is named or chosen by
  // its values.
  private def setPlaced(rep: SdkTestReport): Unit = {
    val several = SETS.filter(s => 1 < schemesOf(s).size &&
      schemesOf(s).forall(x => List("apikey", "bearer", "basic").contains(kindOf(x))))
    if (several.isEmpty) {
      println("SKIP sets: this SDK declares no set of several schemes that each place a credential")
      return
    }
    val fails = rep.failures.size()
    var count = 0
    rep.scope("sets.placed") {
      for (set <- several) {
        val schemes = schemesOf(set)
        val own = schemes.indices.map(i => List("ZZSET" + i + "A", "ZZSET" + i + "B")).toList
        val keys = om()
        for ((scheme, i) <- schemes.zipWithIndex) {
          keys.putAll(SdkTestSupport.credential(own(i)(0), if ("basic" == kindOf(scheme)) own(i)(1) else null, scheme))
        }
        val ways = over(keys, "auth" -> authOf(nameOf(set))) ::
          (if (nameOf(set) == chosenSet(keys)) List(keys) else Nil)
        for (options <- ways) {
          val wire = sentWith(rep, quietly(options))
          for ((scheme, i) <- schemes.zipWithIndex) {
            val value = if ("basic" == kindOf(scheme))
              Base64.getEncoder.encodeToString((own(i)(0) + ":" + own(i)(1)).getBytes(StandardCharsets.UTF_8))
            else own(i)(0)
            val got = carried(wire, scheme)
            rep.check("sets.placed." + nameOf(scheme), formed(scheme, value) == got,
              nameOf(set) + ": " + nameOf(scheme) + ": sent " + got + ": " + wire)
            count += 1
          }
        }
      }
    }
    if (fails == rep.failures.size()) {
      println("sets: placed " + count + " credential(s) of " + several.size +
        " set(s) of several schemes, each where its scheme declares it")
    }
  }

  // The options of a client naming a set, with the caller's header beside its keys.
  private def calling(set: JMap[String, Object], own: String, keys: JMap[String, Object]): JMap[String, Object] =
    over(keys, "auth" -> authOf(nameOf(set)), "headers" -> om(own -> "CALLER01"))

  // In a set of several, the caller's header stands in for the scheme it names
  // and goes out beside the credentials of the others. Under the first set's
  // name it gives way to another set, and goes out where that one sends nothing.
  private def setCallerHeader(rep: SdkTestReport): Unit = {
    val firsts = schemesOf(FIRST).flatMap(s => Option(declaredHeader(s)))
    val placing = SETS.filter(s => strings(s.get("credential")).isEmpty &&
      schemesOf(s).forall(x => List("apikey", "bearer", "basic").contains(kindOf(x))))
    val several = placing.filter(s => 1 < schemesOf(s).size)
    val others = placing.filter(s => (s ne FIRST) && firsts.nonEmpty && !schemesOf(s).exists(x =>
      firsts.exists(name => name.equalsIgnoreCase(declaredHeader(x)))))
    if (several.isEmpty && others.isEmpty) {
      println("SKIP sets: no set of this SDK leaves a header for the caller to set")
      return
    }
    resolved() match {
      case Some(why) =>
        println(why)
        return
      case None =>
    }
    val fails = rep.failures.size()
    var beside = 0
    var dropped = 0
    var kept = 0
    rep.scope("sets.caller") {
      for (set <- several; scheme <- schemesOf(set)) {
        val rest = schemesOf(set).filter(x => x ne scheme)
        val keys = om()
        rest.foreach(x => keys.putAll(SdkTestSupport.credential("SETKEY01", null, x)))
        for (own <- Option(declaredHeader(scheme)).toList.flatMap(name => spellings(name))) {
          val (said, wire) = answer401(rep, calling(set, own, keys))
          rep.check("sets.caller.sent", List("CALLER01") == valuesOf(wire, own), nameOf(set) + ": " + wire)
          for (name <- rest.flatMap(x => Option(declaredHeader(x)))) {
            rep.check("sets.caller.beside", 1 == valuesOf(wire, name).size,
              nameOf(set) + ": beside " + own + ": " + wire)
          }
          rep.eq("sets.caller.bare", "request: 401: Unauthorized", said)
          beside += 1
        }
      }
      for (set <- others; own <- firsts.flatMap(name => spellings(name))) {
        val gave = answer401(rep, calling(set, own, keysOf(set)))._2
        rep.check("sets.caller.dropped", valuesOf(gave, own).isEmpty, nameOf(set) + ": beside the set: " + gave)
        dropped += 1
        val wire = answer401(rep, calling(set, own, om()))._2
        rep.check("sets.caller.kept", List("CALLER01") == valuesOf(wire, own), nameOf(set) + ": " + wire)
        kept += 1
      }
    }
    if (fails == rep.failures.size()) {
      println("sets: the caller's header went out beside " + beside + " credential(s), gave way to " + dropped +
        " other set(s), and went out for " + kept + " that sent none")
    }
  }

  // A set whose scheme needs a feature that is off, the signer or the secrets
  // feature that buys a token the caller does not hold, constructs where the
  // project does not require its credential, and an unauthorized answer names it.
  // The caller's own header under the scheme's name goes out in its place.
  private def setFeature(rep: SdkTestReport): Unit = {
    val needing = SETS.filter(s => schemesOf(s).exists(_.get("feature") != null) && nameOf(s).nonEmpty)
    if (needing.isEmpty) {
      println("SKIP features: no set of this SDK needs a feature")
      return
    }
    val fails = rep.failures.size()
    var named = 0
    var refused = 0
    var stood = 0
    rep.scope("sets.feature") {
      for (set <- needing) {
        val signs = setSigns(set)
        val options = if (signs) holding(SdkTestSupport.setIds(set).map(idPath), "v1") else om()
        for (scheme <- schemesOf(set)) scheme.get("feature") match {
          case feature: String if hasFeature(feature) =>
            SdkTestSupport.place(options, SdkTestSupport.pathOf("feature." + feature + ".active"), java.lang.Boolean.FALSE)
          case _ =>
        }
        options.put("auth", authOf(nameOf(set)))
        if (strings(set.get("credential")).nonEmpty) {
          refusedBy(rep, "sets.feature.refused", options, if (signs) "hmac_inactive" else "auth_required")
          refused += 1
        }
        else {
          val said = answer401(rep, options)._1
          for (scheme <- schemesOf(set) if scheme.get("feature") != null) {
            rep.check("sets.feature.named", said.contains("the " + scheme.get("feature") + " feature is not active"), said)
          }
          named += 1
          val lone = if (1 == schemesOf(set).size) schemesOf(set) else Nil
          val headers = lone.flatMap(scheme => (if (signs) OptionUtility.walk(scheme, "hmac.header")
            else declaredHeader(scheme)) match { case name: String => spellings(name); case _ => Nil })
          for (own <- headers) {
            val (bare, wire) = answer401(rep, over(options, "headers" -> om(own -> "CALLER01")))
            rep.eq("sets.feature.bare", "request: 401: Unauthorized", bare)
            rep.check("sets.feature.sent", List("CALLER01") == valuesOf(wire, own), nameOf(set) + ": " + wire)
            stood += 1
          }
        }
      }
    }
    if (fails == rep.failures.size()) {
      println("features: " + named + " set(s) constructed with a feature off and a 401 named it, " + refused +
        " refused, the caller's header sent for one on " + stood + " request(s)")
    }
  }
}
