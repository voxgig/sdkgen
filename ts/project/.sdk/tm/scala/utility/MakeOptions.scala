package SCALAPACKAGE.utility

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import scala.jdk.CollectionConverters._
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct
import SCALAPACKAGE.utility.OptionUtility.{ENTRIES, path, walk}

object MakeOptions {

  // The auth options a scheme sets, by the key after `auth.` in each option's id.
  private val SCHEME_AUTH = List("prefix", "name")

  // A credential is one by its record, wherever the model moves it.
  private lazy val SECRETS: List[OptionEntry] = ENTRIES.filter(e => e.active && e.secret)

  // The options that hold the caller's own names.
  private val NAMED = List("headers", "params", "server.variable")

  // The options whose type the spec cannot default: lists and integers.
  private lazy val TYPED: List[OptionEntry] = ENTRIES.filter(e => e.active && e.default != null)

  private lazy val CLEAN_DEFAULTS: JMap[String, Object] = Clean.cleanDefaults()

  // The clean settings, wherever the model places them.
  private lazy val CLEAN_PATHS: List[String] =
    "clean" :: CLEAN_DEFAULTS.keySet().asScala.toList.map(key => path("clean." + key))

  // The secrets and station features supply the credential at the transport,
  // after the construction check and the auth step.
  def secretsActive(options: JMap[String, Object]): Boolean =
    OptionUtility.secretsActive(untabled(options))

  // Whether the constructor turns a feature on, asked before there is a table.
  private def featureActive(options: JMap[String, Object], name: String): Boolean =
    java.lang.Boolean.TRUE == OptionUtility.featureOption(untabled(options), name, "active")

  private def untabled(options: JMap[String, Object]): Context = {
    val ctxmap = new LinkedHashMap[String, Object]()
    ctxmap.put("options", options)
    new Context(ctxmap, null)
  }

  // A {name} placeholder in a templated server URL (an OpenAPI server variable).
  private val SERVER_VAR = "\\{([A-Za-z0-9_]+)\\}".r

  // An exception the caller's own fetcher threw, which the SDK error keeps as
  // its cause: the caller wrote that code, so it is not cleaned.
  final class CallerFetchError(err: RuntimeException)
    extends RuntimeException(err.getMessage, err, false, false)

  def callerFetcher(fn: FetcherFn): FetcherFn = (ctx, fullurl, fetchdef) =>
    try fn(ctx, fullurl, fetchdef)
    catch {
      case err: SdkError => throw err
      case err: RuntimeException => throw new CallerFetchError(err)
    }

  // The caller's exception, wherever the chain holds it, kept only when its
  // printed trace holds nothing clean would mask: a cause reaches every log.
  def callerCause(ctx: Context, err: Throwable): Throwable = {
    var at = err
    while (at != null && !at.isInstanceOf[CallerFetchError]) {
      at = if (at.getCause eq at) null else at.getCause
    }
    if (at == null) null
    else {
      val trace = new java.io.StringWriter()
      at.getCause.printStackTrace(new java.io.PrintWriter(trace))
      val text = trace.toString
      if (text == Clean.clean(ctx, text)) at.getCause else null
    }
  }

  /**
   * Replaces one utility member from the utility option, matching the ts
   * reference: a key naming a real member REPLACES it, and any other key is
   * attached as a custom extra. Returns false when the key names no member or
   * the value is not that member's type, so the caller keeps it in `custom`.
   *
   * REFLECTION, NOT A KEYED SWITCH. The go and java ports list every member by
   * hand and carry a "keep this in step with registerAll" warning, because a
   * utility added to one list and not the other is overridable there and not
   * here. The field set is readable off the class, so the list cannot drift.
   *
   * Scala `var` fields compile to a private field plus accessors, so the
   * lookup is on the declared field and needs setAccessible. Function types
   * erase on the JVM, so isInstance checks the FunctionN arity rather than the
   * full signature - the same limit java's port documents.
   *
   * Only a PUBLIC name may replace a member: public utility names are
   * camelCase and carry no underscore, so an underscore means the caller named
   * something of their own rather than a member.
   */
  def overrideUtil(utility: Utility, key: String, value: Object): Boolean = {
    if (null == key || key.isEmpty || key.contains("_") || "custom" == key) return false
    if (null == value) return false

    try {
      val field = classOf[Utility].getDeclaredField(key)
      if (!field.getType.isInstance(value)) return false
      field.setAccessible(true)
      field.set(utility, if ("fetcher" == key) callerFetcher(value.asInstanceOf[FetcherFn]) else value)
      true
    }
    catch {
      case _: NoSuchFieldException => false
    }
  }

  private def refuseCircular(ctx: Context, sdkname: String, opts: Object): Unit = {
    val at = Ring.at(opts)
    if (at != null) {
      throw ctx.makeError("options_invalid", sdkname + ": the " + at + " option is a circular reference")
    }
  }

  def makeOptions(ctx: Context): JMap[String, Object] = {
    val options = if (ctx.options == null) new LinkedHashMap[String, Object]() else ctx.options

    var config: JMap[String, Object] = if (ctx.config == null) new LinkedHashMap[String, Object]() else ctx.config
    var cfgopts = Helpers.toMapAny(config.get("options")) match {
      case null => new LinkedHashMap[String, Object]()
      case m => m
    }

    val sdkname = Struct.getpath(config, java.util.List.of("main", "name")) match {
      case s: String if s.nonEmpty => s
      case _ => "SDK"
    }

    refuseCircular(ctx, sdkname, options)
    var opts = Struct.clone(options).asInstanceOf[JMap[String, Object]]
    for (id <- NAMED) {
      val held = Plain.nameMap(read(opts, id))
      if (held != null) place(opts, path(id), Plain.sentForm(held))
    }
    refuseCircular(ctx, sdkname, opts)

    // The registry exists BEFORE validation, so rejecting a mistyped credential
    // is clean too. A setting of another type than its default's is refused
    // below, and masks nothing meanwhile.
    val cleanopts = new LinkedHashMap[String, Object](CLEAN_DEFAULTS)
    for (layer <- List(cfgopts, opts)) {
      CLEAN_DEFAULTS.forEach((key, dflt) => {
        val value = read(layer, "clean." + key)
        if (value != null && OptionUtility.kindOf(value) == OptionUtility.kindOf(dflt)) {
          cleanopts.put(key, value)
        }
      })
    }
    val cleancfg = Clean.makeCleanConfig(cleanopts)
    addSensitiveOptions(cleancfg, settings(opts))
    for (raw <- Clean.cleanValues(read(cfgopts, "clean.values")) ++ Clean.cleanValues(read(opts, "clean.values"))) {
      Clean.registerValue(cleancfg, raw)
    }
    val refuse = (code: String, msg: String) =>
      new SdkError(code, Clean.cleanWith(cleancfg, msg).asInstanceOf[String], ctx)

    // Feature add-order. The feature option may be given as an ordered LIST of
    // { name, active, ...opts } entries (the list position IS the order in
    // which features are added), or as a { name: {opts} } map. Normalize a
    // list to a map (so merge/validate/init are unchanged) and remember the
    // explicit order; a map defaults to test-first so the `test` mock
    // transport is installed as the base of the transport wrapper chain.
    val featureorder = new ArrayList[String]()
    opts.get("feature") match {
      case flist: JList[_] =>
        val fmap = new LinkedHashMap[String, Object]()
        val fit = flist.asInstanceOf[JList[Object]].iterator()
        while (fit.hasNext) {
          val em = Helpers.toMapAny(fit.next())
          if (em != null) {
            em.get("name") match {
              case fname: String if "" != fname =>
                val fopts = new LinkedHashMap[String, Object](em)
                fopts.remove("name")
                fmap.put(fname, fopts)
                featureorder.add(fname)
              case _ =>
            }
          }
        }
        opts.put("feature", fmap)
      case _ =>
    }
    addSecrets(cleancfg, opts)

    // Refused before validation: an option in a former form, at a former path,
    // retired, or one no scheme of the SDK reads, naming what to set now.
    val refused = OptionUtility.refusedOption(opts)
    if (refused != null) {
      throw refuse(refused.code, sdkname + ": the " + refused.at + " option " + refused.text)
    }

    // Either switch puts the client in test mode; the mock transport is on
    // unless the caller switched the feature off itself.
    if (java.lang.Boolean.TRUE == read(opts, "test.active") &&
        Helpers.toMapAny(config.get("feature")) != null &&
        Helpers.toMapAny(config.get("feature")).get("test") != null &&
        !OptionUtility.has(opts, OptionUtility.featurePath("test", "active"))) {
      place(opts, OptionUtility.featurePath("test", "active"), java.lang.Boolean.TRUE)
    }

    // The chosen set's auth options and exchange sit beneath the caller's, as
    // the primary's do. A set of several schemes places each where the API
    // declares it.
    val chosen = authSet(config, options, opts, cfgopts, sdkname, refuse)
    val set = if (chosen == null) null else chosen._1
    if (set != null) {
      val schemes = OptionUtility.setSchemes(set)
      val lone = if (1 == schemes.size) schemes.head else null
      val placed = if (lone != null) None else SCHEME_AUTH.find(key => read(options, "auth." + key) match {
        case null => false
        case v => "" != v
      })
      placed.foreach { key =>
        throw refuse("set_placement", sdkname + ": the auth set '" + set.get("name") +
          "' places each of its schemes where the API declares it, so it takes no " +
          path("auth." + key) + " option")
      }
      val secretname = walk(opts, OptionUtility.featurePath("secrets", "name"))
      if (lone == null && Helpers.toMapAny(config.get("feature")) != null &&
          Helpers.toMapAny(config.get("feature")).get("secrets") != null && filled(secretname)) {
        throw refuse("secrets_name", sdkname + ": the auth set '" + set.get("name") +
          "' asks the secrets feature for each of its credentials by its option's id, so it takes no " +
          OptionUtility.featurePath("secrets", "name") + " option")
      }
      val loneauth = if (lone == null) null else Helpers.toMapAny(lone.get("auth"))
      if (lone == null || loneauth != null) {
        cfgopts = schemeAuth(cfgopts, if (loneauth == null) new LinkedHashMap[String, Object]() else loneauth)
      }
      val exchanged = setExchange(config, cfgopts, set)
      config = exchanged._1
      cfgopts = exchanged._2
    }

    val fdefaults = featureDefaults(config.get("feature"), opts, cfgopts)
    if (fdefaults != null) opts.put("feature", fdefaults)

    // A key naming a real utility member REPLACES it; anything else is
    // attached as a custom extra. Shelving everything in `custom` - a map
    // nothing reads - made `utility -> Map("fetcher" -> ...)`, the documented
    // transport seam, a silent no-op here while ts honoured it.
    val customUtils = Helpers.toMapAny(read(opts, "utility"))
    if (customUtils != null && ctx.utility != null) {
      customUtils.entrySet().forEach { e =>
        if (!overrideUtil(ctx.utility, e.getKey, e.getValue))
          ctx.utility.custom.put(e.getKey, e.getValue)
      }
    }

    // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: add an option to the
    // model, and every ported target validates it. Already parsed, and shared:
    // makeOptions validates AGAINST the spec, never writing into it.
    val optspec = Schema.optspec

    // Preserve system.fetch before validate.
    val sysFetch = read(opts, "system.fetch") match {
      case u if u eq Struct.UNDEF => null
      case f => f
    }

    // CLONE the config side: `config` is a process-wide singleton
    // (Config.sharedConfig), and the overlay keeps a map it does not replace,
    // so without this one client's options (headers, server, ...) are written
    // into the shared config and inherited by every client constructed afterwards.
    val beneath = Struct.clone(cfgopts)
    // A header of the caller's replaces the default of its name in any case.
    (read(beneath, "headers"), read(opts, "headers")) match {
      case (defaults: JMap[_, _], own: JMap[_, _]) =>
        PrepareHeaders.dropHeaders(defaults.asInstanceOf[JMap[String, Object]],
          own.asInstanceOf[JMap[String, Object]].keySet().toArray(Array.empty[String]).toSeq)
      case _ =>
    }
    opts = overlay(beneath, opts).asInstanceOf[JMap[String, Object]]
    for (entry <- TYPED if !OptionUtility.has(opts, entry.path)) {
      place(opts, entry.path, Struct.clone(entry.default))
    }
    addSecrets(cleancfg, opts)

    // A rejection quotes the value it rejected.
    val validated =
      try Struct.validate(opts, givenOptspec(optspec, opts))
      catch {
        case err: RuntimeException =>
          val text = if (err.getMessage == null) String.valueOf(err) else err.getMessage
          throw new SdkError("options_invalid", Clean.cleanWith(cleancfg, text).asInstanceOf[String], ctx)
      }
    opts = validated.asInstanceOf[JMap[String, Object]]

    // ts defaults this to its global fetch; the JVM has none, so Fetcher's own serves.
    if (sysFetch != null) place(opts, path("system.fetch"), sysFetch)

    val authoff = java.lang.Boolean.FALSE == read(opts, "auth.active")

    val testmode = java.lang.Boolean.TRUE == read(opts, "test.active") ||
      java.lang.Boolean.TRUE == read(opts, "feature.test.active")

    // A feature's option is required only where that feature is active.
    val unset = if (testmode) None else ENTRIES.find(entry => entry.required && {
      val value = walk(opts, entry.path)
      value == null || "" == value
    } && (entry.feature == null || featureActive(opts, entry.feature)))
    unset.foreach(entry =>
      throw refuse("option_required", sdkname + ": the " + entry.path + " option is required"))

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its variables' defaults, beneath the caller's.
    var variables = read(opts, "server.variable")
    read(options, "server.name") match {
      case wanted: String =>
        val names = new ArrayList[String]()
        var named: JMap[String, Object] = null
        for (sm <- maps(config.get("servers"))) sm.get("name") match {
          case n: String =>
            names.add(n)
            if (named == null && wanted == n) named = sm
          case _ =>
        }
        if (named == null) {
          throw refuse("server_unknown", sdkname + ": no server is named '" + wanted +
            "': the API declares " + (if (names.isEmpty) "none" else String.join(", ", names)))
        }
        read(options, "base") match {
          case b: String if b.nonEmpty =>
          case _ => place(opts, path("base"), named.get("url"))
        }
        variables = overlay(Struct.clone(named.get("variables") match {
          case null => new LinkedHashMap[String, Object]()
          case v => v
        }), Plain.sentForm(Plain.nameMap(read(options, "server.variable"))))
        place(opts, path("server.variable"), variables)
      case _ =>
    }

    // A templated base URL takes each {name} from the server variables. An
    // empty value cannot make a working URL, so it fails construction, except
    // in test mode, where it becomes test-<name>.
    read(opts, "base") match {
      case base: String if base.contains("{") =>
        val vars = Helpers.toMapAny(variables)
        val resolved = SERVER_VAR.replaceAllIn(base, (m: scala.util.matching.Regex.Match) => {
          val name = m.group(1)
          val value = (if (vars == null) null else vars.get(name)) match {
            case s: String => s
            case _ => ""
          }
          val filled =
            if ("" != value) value
            else if (testmode) "test-" + name
            else throw refuse("server_var_required",
              sdkname + ": the server variable '" + name + "' is required: the API base URL is '" +
                base + "' — pass " + passed(path("server.variable"), "{ " + name + ": '...' }") +
                " in the SDK options")
          scala.util.matching.Regex.quoteReplacement(filled)
        })
        place(opts, path("base"), resolved)
      case _ =>
    }

    // An active feature is one this SDK generates, or one an extend instance
    // carries (station's adopt path): the constructor can add no other.
    val generated = new ArrayList[String]()
    Helpers.toMapAny(config.get("feature")) match {
      case null =>
      case cfgFeature => generated.addAll(cfgFeature.keySet())
    }
    java.util.Collections.sort(generated)
    locally {
      val known = new java.util.HashSet[String](generated)
      read(opts, "extend") match {
        case ext: JList[_] =>
          val eit = ext.iterator()
          while (eit.hasNext) eit.next() match { case f: Feature => known.add(f.getName()); case _ => }
        case _ =>
      }
      val fmap = Helpers.toMapAny(opts.get("feature"))
      if (fmap != null) {
        val fnames = new ArrayList[String](fmap.keySet())
        java.util.Collections.sort(fnames)
        val fit = fnames.iterator()
        while (fit.hasNext) {
          val fname = fit.next()
          val fopts = Helpers.toMapAny(fmap.get(fname))
          if (fopts != null && java.lang.Boolean.TRUE == fopts.get("active") && !known.contains(fname)) {
            throw refuse("feature_unknown", sdkname + ": no feature is named '" + fname +
              "': the SDK generates " + (if (generated.isEmpty) "none" else String.join(", ", generated)))
          }
        }
      }
    }

    // Where the project requires its credential, a client is refused without
    // the chosen set's, unless auth is off, the client is in test mode, or the
    // secrets or station feature supplies it later. With none chosen, every
    // set is named.
    val required = maps(config.get("sets")).filter(s => ids(s.get("credential")).nonEmpty)
    val credential = if (set != null) ids(set.get("credential")).map(path) else ids(config.get("credential"))
    val missing = credential.filter(at => !filled(walk(opts, at)))
    if (missing.nonEmpty && !authoff && !testmode && !secretsActive(opts)) {
      throw refuse("auth_required", sdkname + ": the API requires a credential: " +
        (if (chosen != null && "first" == chosen._2 && 1 < required.size)
          "set " + required.map(s => ids(s.get("credential")).map(id => "`" + path(id) + "`")
            .mkString(" and ")).mkString(", or ")
        else "set the " + missing.mkString(" and ") + " option" + (if (missing.size > 1) "s" else "")) +
        ", or, for a client that calls only endpoints needing no credential, set " +
        path("auth.active") + " to false")
    }

    if (set != null && !authoff) {
      place(opts, path("auth.scheme"), set.get("name"))
      val signs = OptionUtility.setSchemes(set).find(s => "hmac" == s.get("kind")).orNull
      if (ids(set.get("credential")).nonEmpty && signs != null && !testmode &&
          java.lang.Boolean.TRUE != read(opts, "feature.hmac.active")) {
        throw refuse("hmac_inactive", sdkname + ": the auth scheme '" + signs.get("name") +
          "' signs every request, and the hmac feature that signs " +
          (if (generated.contains("hmac")) "is not active: set " +
            OptionUtility.featurePath("hmac", "active") + ", or"
          else "is not in this SDK:") +
          " choose another scheme with " + path("auth.scheme"))
      }
    }

    // Resolve the feature add-order: an explicit list order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map. A feature
    // this SDK generates is placed too where its switch sits outside the map.
    locally {
      val fmap = Helpers.toMapAny(opts.get("feature"))
      val listed = if (fmap == null) List[String]() else fmap.keySet().asScala.toList
      val outside = generated.asScala.toList.filter(n => !listed.contains(n) &&
        java.lang.Boolean.TRUE == read(opts, "feature." + n + ".active"))
      val names = (listed ++ outside).filterNot(featureorder.contains).sorted
      val rest = new ArrayList[String]()
      if (names.contains("test")) {
        rest.add("test")
        names.filter("test" != _).foreach(rest.add)
      } else {
        names.foreach(rest.add)
      }
      // Station's transport wrap sits just outside the base transport, so a
      // map-form activation hoists it to just after test, or first.
      val si = rest.indexOf("station")
      if (0 <= si) {
        rest.remove(si)
        rest.add(rest.indexOf("test") + 1, "station")
      }
      featureorder.addAll(rest)
    }

    // Beside the options, not in them: options() hands them to callers.
    ctx.cleancfg = cleancfg

    // Again over the merged result: the config's own defaults can carry one.
    addSensitiveOptions(cleancfg, settings(opts))

    // Last, once the options are final: each is read here, once, by its path.
    val server = new LinkedHashMap[String, Object]()
    server.put("base", java.lang.Boolean.valueOf(filled(read(options, "base"))))
    server.put("variable", Struct.clone(ownVariables(options)))
    ctx.optable = OptionUtility.makeOptionTable(opts, featureorder, testmode,
      if (set == null || authoff) null else Struct.clone(set).asInstanceOf[JMap[String, Object]],
      OptionUtility.allowSet(read(opts, "allow.method")), OptionUtility.allowSet(read(opts, "allow.op")),
      server)

    opts
  }

  // The over values on base, which it changes: maps merge at every depth, and
  // anything else, a list among them, replaces what is beneath it.
  private[utility] def overlay(base: Object, over: Object): Object = (base, over) match {
    case (_, null) => base
    case (b: JMap[_, _], o: JMap[_, _]) =>
      val out = b.asInstanceOf[JMap[String, Object]]
      o.asInstanceOf[JMap[String, Object]].forEach((key, value) =>
        out.put(key, if (value == null) null else overlay(out.get(key), value)))
      out
    case _ => over
  }

  private def maps(v: Object): List[JMap[String, Object]] = v match {
    case l: JList[_] => l.toArray.toList.map(Helpers.toMapAny).filter(_ != null)
    case _ => Nil
  }

  private def filled(v: Object): Boolean = v match {
    case s: String => s.nonEmpty
    case _ => false
  }

  // The caller's own variables, else the option's own default; never the base URL's.
  private def ownVariables(options: JMap[String, Object]): Object = {
    val own = read(options, "server.variable")
    val entry = OptionUtility.OPTION.get("server.variable")
    if (own == null && entry != null && entry.active) entry.default else own
  }

  // The option ids, or paths, a list holds.
  private def ids(list: Object): List[String] = list match {
    case l: JList[_] => l.toArray.toList.collect { case id: String => id }
    case _ => Nil
  }

  private def nameOf(node: JMap[String, Object]): String =
    if (node == null) "" else node.get("name") match { case n: String => n; case _ => "" }

  // The caller's set, else the named server's, else the default server's where
  // the caller gave no base; else the first set whose every scheme has what it
  // sends with; else the first. With how it was chosen: by name, by the values
  // its records hold, or as the first.
  private def authSet(config: JMap[String, Object], passed: JMap[String, Object],
      opts: JMap[String, Object], cfgopts: JMap[String, Object], sdkname: String,
      refuse: (String, String) => SdkError): (JMap[String, Object], String) = {
    val sets = maps(config.get("sets"))
    if (java.lang.Boolean.FALSE == read(passed, "auth.active") || sets.isEmpty) return null

    val servers = maps(config.get("servers"))
    val server = read(passed, "server.name") match {
      case named: String => servers.find(s => named == s.get("name")).orNull
      case _ => if (filled(read(passed, "base"))) null else servers.headOption.orNull
    }
    val asked = read(passed, "auth.scheme")
    val name: Object = if (filled(asked)) asked
      else if (server == null) null
      else server.get("set") match { case s: String => s; case _ => server.get("scheme") }
    if (filled(name)) return (namedSet(sets, String.valueOf(name), sdkname, refuse), "name")

    def value(id: Object): Boolean = id match {
      case at: String =>
        val v = read(opts, at)
        filled(if (v != null) v else read(cfgopts, at))
      case _ => false
    }
    sets.find(set => OptionUtility.setSchemes(set).forall(scheme => schemeMet(scheme, value))) match {
      case Some(met) => (met, "met")
      case None => (sets.head, "first")
    }
  }

  // A scheme has what it sends with: every slot's credential, or for a kind
  // that refreshes its token, the token or what refreshes it.
  private def schemeMet(scheme: JMap[String, Object], value: Object => Boolean): Boolean = {
    val slot = Helpers.toMapAny(scheme.get("slot")) match {
      case null => new LinkedHashMap[String, Object]()
      case m => m
    }
    scheme.get("kind") match {
      case "client" => value(slot.get("token")) || (value(slot.get("id")) && value(slot.get("secret")))
      case "refresh" => value(slot.get("token")) || value(slot.get("refresh"))
      case _ => slot.values().asScala.forall(value)
    }
  }

  // A set by its name, its schemes' names joined by + in any order, else the
  // set a declared scheme, or a kind only one scheme has, is sent alone in.
  private def namedSet(sets: List[JMap[String, Object]], name: String, sdkname: String,
      refuse: (String, String) => SdkError): JMap[String, Object] = {
    def key(n: String): String = n.split("\\+", -1).sorted.mkString("+")
    sets.find(set => key(name) == key(nameOf(set))) match {
      case Some(found) => return found
      case None =>
    }

    val schemes = sets.flatMap(set => OptionUtility.setSchemes(set))
    val kinded = schemes.filter(s => name == s.get("kind")).map(nameOf).distinct
    val scheme = if (schemes.exists(s => name == nameOf(s))) name
      else if (1 == kinded.size) kinded.head else null
    def holding(names: List[String]): List[String] =
      sets.filter(set => OptionUtility.setSchemes(set).exists(s => names.contains(nameOf(s)))).map(nameOf)

    if (scheme != null) {
      sets.find(set => {
        val each = OptionUtility.setSchemes(set)
        1 == each.size && scheme == nameOf(each.head)
      }) match {
        case Some(alone) => return alone
        case None =>
      }
      val sending = holding(List(scheme))
      throw refuse("scheme_unknown", sdkname + ": no set sends the auth scheme '" + scheme +
        "' alone: name " + (if (1 == sending.size) "the set " else "one of the sets ") +
        sending.map(n => "'" + n + "'").mkString(", "))
    }

    if (1 < kinded.size) {
      throw refuse("scheme_ambiguous", sdkname + ": the API declares " + kinded.size + " '" + name +
        "' schemes: name one of " + holding(kinded).mkString(", "))
    }

    val names = sets.map(nameOf).filter(_.nonEmpty)
    throw refuse("scheme_unknown", sdkname + ": no auth scheme is named '" + name +
      "': the API declares " + (if (names.isEmpty) "none" else names.mkString(", ")))
  }

  // The chosen set's exchange in the feature's options, where the model's hold
  // the primary's. A key bound to an option of its own goes to that option.
  // Copies: the config is the one every client starts from.
  private def setExchange(config: JMap[String, Object], cfgopts: JMap[String, Object],
      set: JMap[String, Object]): (JMap[String, Object], JMap[String, Object]) = {
    val scheme = OptionUtility.setSchemes(set).find(s => Helpers.toMapAny(s.get("exchange")) != null).orNull
    val exchange = if (scheme == null) null else Helpers.toMapAny(scheme.get("exchange"))
    val feature = Helpers.toMapAny(config.get("feature"))
    val secrets = if (feature == null) null else Helpers.toMapAny(feature.get("secrets"))
    val fopts = if (secrets == null) null else Helpers.toMapAny(secrets.get("options"))
    if (exchange == null || fopts == null) return (config, cfgopts)
    val block = OptionUtility.featurePath("secrets", "exchange")
    val own = new LinkedHashMap[String, Object]()
    var placed = cfgopts
    exchange.forEach((key, value) => {
      val bound = if ("scope" != key) null else Helpers.toMapAny(scheme.get("slot")) match {
        case null => null
        case slot => slot.get("scope") match {
          case id: String => id
          case _ => null
        }
      }
      val at = if (bound != null) path(bound) else OptionUtility.featurePath("secrets", "exchange." + key)
      if (block + "." + key == at) own.put(key, Struct.clone(value))
      else {
        if (placed eq cfgopts) placed = Struct.clone(cfgopts).asInstanceOf[JMap[String, Object]]
        place(placed, at, Struct.clone(value))
      }
    })
    val options = new LinkedHashMap[String, Object](fopts)
    options.put("exchange", overlay(Struct.clone(
      if (fopts.get("exchange") == null) new LinkedHashMap[String, Object]() else fopts.get("exchange")), own))
    val withsecrets = new LinkedHashMap[String, Object](secrets)
    withsecrets.put("options", options)
    val withfeature = new LinkedHashMap[String, Object](feature)
    withfeature.put("secrets", withsecrets)
    val withconfig = new LinkedHashMap[String, Object](config)
    withconfig.put("feature", withfeature)
    (withconfig, placed)
  }

  // A copy of the config's options with the primary's auth options replaced by
  // the scheme's, each at its option's path.
  private def schemeAuth(cfgopts: JMap[String, Object], auth: JMap[String, Object]): JMap[String, Object] = {
    val out = Struct.clone(cfgopts).asInstanceOf[JMap[String, Object]]
    for (key <- SCHEME_AUTH) {
      auth.get(key) match {
        case null => remove(out, path("auth." + key))
        case value => place(out, path("auth." + key), value)
      }
    }
    out
  }

  // An option's value at its path in a map, by its id.
  private def read(map: Object, id: String): Object = walk(map, path(id))

  private def addSecrets(cleancfg: CleanConfig, opts: JMap[String, Object]): Unit =
    for (entry <- SECRETS) Clean.addSecret(cleancfg, walk(opts, entry.path))

  // A value as a caller passes it at a path: `{ a: { b: value } }`.
  private def passed(at: String, value: String): String =
    at.split("\\.", -1).foldRight(value)((key, inner) => "{ " + key + ": " + inner + " }")

  // Sets a value at a path, making the maps absent on the way. A value on the
  // way that is not a map is left for validation to refuse.
  private def place(map: JMap[String, Object], at: String, value: Object): Unit = {
    val keys = at.split("\\.", -1)
    var node = map
    for (key <- keys.init if node != null) {
      node = node.get(key) match {
        case next: JMap[_, _] => next.asInstanceOf[JMap[String, Object]]
        case null =>
          val next = new LinkedHashMap[String, Object]()
          node.put(key, next)
          next
        case _ => null
      }
    }
    if (node != null) node.put(keys.last, value)
  }

  private def remove(map: JMap[String, Object], at: String): Unit = {
    val dot = at.lastIndexOf('.')
    (if (dot < 0) map else walk(map, at.substring(0, dot))) match {
      case parent: JMap[_, _] => parent.remove(at.substring(dot + 1))
      case _ =>
    }
  }

  // The spec less the optional entries the options leave out, one per set:
  // validating their alternatives is the bulk of a client's construction.
  private val givenOptspecs =
    new java.util.concurrent.ConcurrentHashMap[(List[String], List[String]), JMap[String, Object]]()

  private def givenOptspec(optspec: JMap[String, Object], opts: Object): JMap[String, Object] = {
    val top = unusedOptional(optspec, opts)
    val named = unusedOptional(optspec.get("feature"), Struct.getprop(opts, "feature", null))
    if (top.isEmpty && named.isEmpty) optspec
    else givenOptspecs.computeIfAbsent((top, named), _ => {
      val spec = Struct.clone(optspec).asInstanceOf[JMap[String, Object]]
      top.foreach(spec.remove(_))
      spec.get("feature") match {
        case feature: JMap[_, _] => named.foreach(feature.remove(_))
        case _ =>
      }
      spec
    })
  }

  // An absent value gives no keys. A map spec left with no named key validates
  // as open, unless its `$CHILD` names every given key anyway.
  private def unusedOptional(spec: Object, values: Object): List[String] =
    (spec, if (values == null) new LinkedHashMap[String, Object]() else values) match {
      case (smap: JMap[_, _], gmap: JMap[_, _]) =>
        val keys = Struct.keysof(smap).asScala.toList.filterNot(_.contains("$"))
        val drop = keys.filter(key =>
          !gmap.containsKey(key) && optionalEntry(smap.get(key).asInstanceOf[Object]))
        if (keys.exists(key => !drop.contains(key)) || Struct.haskey(smap, "`$CHILD`")) drop
        else Nil
      case _ => Nil
    }

  // [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
  private def optionalEntry(spec: Object): Boolean = {
    val count = Struct.getelem(spec, 1, null)
    val least = Struct.getprop(count, "min", null)
    Struct.islist(spec) && "`$NOF`" == Struct.getelem(spec, 0, null) &&
      "`$NIL`" == Struct.getelem(spec, -1, null) &&
      (count match { case cmap: JMap[_, _] => 1 == cmap.size; case _ => false }) &&
      (least match { case n: Number => 1.0 == n.doubleValue; case _ => false })
  }

  // Whether a feature starts: its switch may sit outside the feature map.
  private def starts(name: String, dflt: JMap[String, Object], opts: JMap[String, Object],
      cfgopts: JMap[String, Object]): Boolean = {
    val path = OptionUtility.featurePath(name, "active")
    val on = Seq(walk(opts, path), walk(cfgopts, path)).find(_ != null).getOrElse(dflt.get("active"))
    java.lang.Boolean.TRUE == on
  }

  // The model's options for a feature sit beneath the caller's: maps merge at
  // every depth, and a list or a scalar the caller sets replaces the default whole.
  private def featureDefaults(cfgfeature: Object, opts: JMap[String, Object],
      cfgopts: JMap[String, Object]): JMap[String, Object] = {
    val feature = opts.get("feature")
    if (feature != null && !feature.isInstanceOf[JMap[?, ?]]) return null
    val out = new LinkedHashMap[String, Object]()
    if (feature != null) out.putAll(feature.asInstanceOf[JMap[String, Object]])
    val cfg = Helpers.toMapAny(cfgfeature)
    if (cfg != null) cfg.forEach((name, fdef) => {
      val fm = Helpers.toMapAny(fdef)
      val dflt = if (fm == null) null else Helpers.toMapAny(fm.get("options"))
      val supplied = out.get(name)
      val skip = dflt == null ||
        (supplied == null && !starts(name, dflt, opts, cfgopts)) ||
        (supplied != null && !supplied.isInstanceOf[JMap[?, ?]])
      if (!skip) out.put(name, overlay(Struct.clone(dflt), supplied))
    })
    out
  }

  // The options registration reads: without the clean settings, wherever the
  // model places them.
  private def settings(map: JMap[String, Object]): JMap[String, Object] =
    CLEAN_PATHS.foldLeft(map)((out, at) => withoutPath(out, at))

  // A copy without the value at a path, copying each map on the way.
  private def withoutPath(map: JMap[String, Object], at: String): JMap[String, Object] = {
    val dot = at.indexOf('.')
    val key = if (dot < 0) at else at.substring(0, dot)
    val value = map.get(key)
    if (!map.containsKey(key) || (dot >= 0 && !value.isInstanceOf[JMap[?, ?]])) map
    else {
      val out = new LinkedHashMap[String, Object](map)
      if (dot < 0) out.remove(key)
      else out.put(key, withoutPath(value.asInstanceOf[JMap[String, Object]], at.substring(dot + 1)))
      out
    }
  }

  // A feature's name is not a field name: a feature called `secrets` does not
  // make every one of its options a secret. The test feature's entity data
  // holds no credential, and nor do rbac's rules, keyed by entity and
  // operation names.
  private def addSensitiveOptions(cfg: CleanConfig, m: JMap[String, Object]): Unit = {
    Clean.addSensitiveWith(cfg, omit(m, "feature"))
    m.get("feature") match {
      case fm: JMap[_, _] =>
        fm.asInstanceOf[JMap[Object, Object]].forEach((k, v) => Clean.addSensitiveWith(cfg, plain(v, String.valueOf(k))))
      case fl: JList[_] => fl.forEach { v =>
        val name = v match {
          case vm: JMap[_, _] => vm.get("name") match { case s: String => s; case _ => null }
          case _ => null
        }
        Clean.addSensitiveWith(cfg, plain(v.asInstanceOf[Object], name))
      }
      case other => Clean.addSensitiveWith(cfg, other)
    }
  }

  private def plain(block: Object, name: String): Object = block match {
    case bm: JMap[_, _] if "rbac" == name => omit(bm.asInstanceOf[JMap[String, Object]], "entity", "rules")
    case bm: JMap[_, _] => omit(bm.asInstanceOf[JMap[String, Object]], "entity")
    case other => other
  }

  private def omit(m: JMap[String, Object], keys: String*): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object](m)
    keys.foreach(k => out.remove(k))
    out
  }
}
