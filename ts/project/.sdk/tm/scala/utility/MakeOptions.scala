package SCALAPACKAGE.utility

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import scala.jdk.CollectionConverters._
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct
import SCALAPACKAGE.utility.OptionUtility.{ENTRIES, path, walk}

object MakeOptions {

  private val CLEAN = List("active", "keys", "values", "mask", "hint", "min")

  // The auth options a scheme sets, by the key after `auth.` in each option's id.
  private val SCHEME_AUTH = List("prefix", "basic", "in", "name")

  // A credential is one by its record, wherever the model moves it.
  private lazy val SECRETS: List[OptionEntry] = ENTRIES.filter(e => e.active && e.secret)

  // The secrets feature supplies the credential at the transport, after the
  // construction check and the auth step.
  def secretsActive(options: JMap[String, Object]): Boolean = {
    val ctxmap = new LinkedHashMap[String, Object]()
    ctxmap.put("options", options)
    OptionUtility.secretsActive(new Context(ctxmap, null))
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

  def makeOptions(ctx: Context): JMap[String, Object] = {
    val options = if (ctx.options == null) new LinkedHashMap[String, Object]() else ctx.options

    var opts = Struct.clone(options).asInstanceOf[JMap[String, Object]]

    // `auth: null` is the documented way to suppress auth outright, and
    // prepareAuth honours it before it ever reads the apikey. It cannot survive
    // validate: a stored null reads as "no value", so the optspec `auth`
    // default fires and the suppression becomes "use the default auth" -
    // transmitting the credential the caller withheld. Withhold the key for
    // validate, then put the null back. Same fix as ts/js/go/java makeOptions.
    val authSuppressed = suppressed(options, path("auth"))
    if (authSuppressed) remove(opts, path("auth"))

    val config = if (ctx.config == null) new LinkedHashMap[String, Object]() else ctx.config
    var cfgopts = Helpers.toMapAny(config.get("options")) match {
      case null => new LinkedHashMap[String, Object]()
      case m => m
    }

    val sdkname = Struct.getpath(config, java.util.List.of("main", "name")) match {
      case s: String if s.nonEmpty => s
      case _ => "SDK"
    }

    // The registry exists BEFORE validation, so rejecting a mistyped credential
    // is clean too. An absent setting is left out, or merge would erase the defaults.
    val layers = new ArrayList[Object]()
    layers.add(new LinkedHashMap[String, Object]())
    layers.add(layer(Schema.optspec))
    layers.add(Struct.clone(layer(cfgopts)))
    layers.add(layer(opts))
    val cleancfg = Clean.makeCleanConfig(Struct.merge(layers))
    addSensitiveOptions(cleancfg, withoutClean(opts))
    for (values <- List(read(cfgopts, "clean.values"), read(opts, "clean.values"))) {
      for (raw <- Clean.splitvalues(values)) Clean.registerValue(cleancfg, raw)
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

    // Refused before validation: a moved or retired option, naming where it is set now.
    val refused = OptionUtility.refusedOption(opts)
    if (refused != null) {
      val entry = refused.entry
      throw (if (refused.moved) refuse("option_moved", sdkname + ": the " + refused.at +
        " option has moved: set " + entry.path + " instead")
      else refuse("option_retired", sdkname + ": the " + refused.at + " option is retired" +
        (if ("" == entry.retired) "" else ": " + entry.retired)))
    }

    val fdefaults = featureDefaults(config.get("feature"), opts.get("feature"))
    if (fdefaults != null) opts.put("feature", fdefaults)

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    val scheme = authScheme(cleancfg, config, options, sdkname, refuse)
    val schemeauth = if (scheme == null) null else Helpers.toMapAny(scheme.get("auth"))
    if (schemeauth != null) cfgopts = schemeAuth(cfgopts, schemeauth)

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

    // Preserve system.fetch before merge/validate.
    val sysFetch = read(opts, "system.fetch") match {
      case u if u eq Struct.UNDEF => null
      case f => f
    }

    val mergeList = new ArrayList[Object]()
    mergeList.add(new LinkedHashMap[String, Object]())
    // CLONE the config side: `config` is a process-wide singleton
    // (Config.sharedConfig) and merge uses its nested maps as merge TARGETS, so
    // without this one client's options (headers, server, ...) are written into
    // the shared config and inherited by every client constructed afterwards.
    mergeList.add(Struct.clone(cfgopts))
    mergeList.add(opts)
    val merged = Struct.merge(mergeList)
    merged match {
      case m: JMap[_, _] => addSecrets(cleancfg, m.asInstanceOf[JMap[String, Object]])
      case _ =>
    }

    // A rejection quotes the value it rejected.
    val validated =
      try Struct.validate(merged, givenOptspec(optspec, merged))
      catch {
        case err: RuntimeException =>
          val text = if (err.getMessage == null) String.valueOf(err) else err.getMessage
          throw new SdkError("options_invalid", Clean.cleanWith(cleancfg, text).asInstanceOf[String], ctx)
      }
    opts = validated.asInstanceOf[JMap[String, Object]]

    // ts defaults this to its global fetch; the JVM has none, so Fetcher's own serves.
    if (sysFetch != null) place(opts, path("system.fetch"), sysFetch)

    // Restore the suppression the optspec default would otherwise erase.
    if (authSuppressed) place(opts, path("auth"), null)

    val testmode = java.lang.Boolean.TRUE == read(opts, "test.active") ||
      java.lang.Boolean.TRUE == read(opts, "feature.test.active")

    val unset = if (testmode) None else ENTRIES.find(entry => entry.required && {
      val value = walk(opts, entry.path)
      value == null || "" == value
    })
    unset.foreach(entry =>
      throw refuse("option_required", sdkname + ": the " + entry.path + " option is required"))

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults.
    var server = read(opts, "server.name")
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
        server = named.get("variables")
      case _ =>
    }

    // A templated base URL takes each {name} from the server variables. An
    // empty value cannot make a working URL, so it fails construction, except
    // in test mode, where it becomes test-<name>.
    read(opts, "base") match {
      case base: String if base.contains("{") =>
        val vars = Helpers.toMapAny(server)
        val resolved = SERVER_VAR.replaceAllIn(base, (m: scala.util.matching.Regex.Match) => {
          val name = m.group(1)
          val value = (if (vars == null) null else vars.get(name)) match {
            case s: String => s
            case _ => ""
          }
          val filled =
            if ("" != value) value
            else if (testmode) "test-" + name
            else throw new SdkError("server_var_required",
              sdkname + ": the server variable '" + name + "' is required: the API base URL is '" +
                base + "' - pass " + passed(path("server.name"),
                  "java.util.Map.of(\"" + name + "\", \"...\")") + " in the SDK options", ctx)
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

    // Refused without the credential the scheme needs, unless auth is off,
    // the client is in test mode, or the secrets feature supplies it later.
    val credential =
      if (scheme != null && scheme.get("credential").isInstanceOf[JList[?]]) scheme.get("credential")
      else config.get("credential")
    val missing = new ArrayList[String]()
    credential match {
      case list: JList[_] =>
        val it = list.iterator()
        while (it.hasNext) {
          val at = String.valueOf(it.next())
          walk(opts, at) match {
            case v: String if v.nonEmpty =>
            case _ => missing.add(at)
          }
        }
      case _ =>
    }
    if (!missing.isEmpty && !authSuppressed && !testmode && !secretsActive(opts)) {
      throw refuse("auth_required", sdkname + ": the API requires a credential: set the " +
        String.join(" and ", missing) + " option" + (if (missing.size > 1) "s" else "") +
        ", or, for a client that calls only endpoints needing no credential, pass " +
        passed(path("auth"), "null"))
    }

    if (scheme != null && !authSuppressed) {
      place(opts, path("auth.scheme"), scheme.get("name"))
      if ("hmac" == scheme.get("kind") && !testmode &&
          java.lang.Boolean.TRUE != read(opts, "feature.hmac.active")) {
        throw refuse("hmac_inactive", sdkname + ": the auth scheme '" + scheme.get("name") +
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

    // Beside the options, not in them: optionsMap hands them to callers.
    ctx.cleancfg = cleancfg

    // Again over the merged result: the config's own defaults can carry one.
    addSensitiveOptions(cleancfg, withoutClean(opts))

    // Last, once the options are final: each is read here, once, by its path.
    ctx.optable = OptionUtility.makeOptionTable(opts, featureorder, testmode,
      if (scheme == null || authSuppressed) null else Struct.clone(scheme).asInstanceOf[JMap[String, Object]],
      OptionUtility.allowSet(read(opts, "allow.method")), OptionUtility.allowSet(read(opts, "allow.op")))

    opts
  }

  private def maps(v: Object): List[JMap[String, Object]] = v match {
    case l: JList[_] => l.toArray.toList.map(Helpers.toMapAny).filter(_ != null)
    case _ => Nil
  }

  private def filled(v: Object): Boolean = v match {
    case s: String => s.nonEmpty
    case _ => false
  }

  // prepareAuth places a credential where the primary scheme does, and nowhere else.
  private def where(auth: Object): String = Helpers.toMapAny(auth) match {
    case null => "header"
    case m => m.get("in") match { case w: String if w.nonEmpty => w; case _ => "header" }
  }

  // The caller's scheme, else the named server's, else the default server's
  // where the caller gave no base, else the primary.
  private def authScheme(cleancfg: CleanConfig, config: JMap[String, Object],
      passed: JMap[String, Object], sdkname: String,
      refuse: (String, String) => SdkError): JMap[String, Object] = {
    val schemes = maps(config.get("schemes"))
    if (suppressed(passed, path("auth")) || schemes.isEmpty) return null

    val servers = maps(config.get("servers"))
    val server = read(passed, "server.name") match {
      case named: String => servers.find(s => named == s.get("name")).orNull
      case _ => if (filled(read(passed, "base"))) null else servers.headOption.orNull
    }
    val asked = read(passed, "auth.scheme")
    val name = if (filled(asked)) asked else if (server == null) null else server.get("scheme")
    if (!filled(name)) return schemes.head

    // A declared name, else a kind exactly one scheme has.
    val kinded = schemes.filter(s => name == s.get("kind"))
    val found = schemes.find(s => name == s.get("name"))
      .orElse(if (1 == kinded.size) Some(kinded.head) else None).orNull
    val names = schemes.map(_.get("name")).collect { case n: String if n.nonEmpty => n }
    if (found == null && 1 < kinded.size) {
      throw refuse("scheme_ambiguous", sdkname + ": the API declares " + kinded.size + " '" + name +
        "' schemes: name one of " + kinded.map(s => String.valueOf(s.get("name"))).mkString(", "))
    }
    if (found == null) {
      throw refuse("scheme_unknown", sdkname + ": no auth scheme is named '" + name +
        "': the API declares " + (if (names.isEmpty) "none" else names.mkString(", ")))
    }

    val primary = read(config.get("options"), "auth.in") match {
      case w: String if w.nonEmpty => w
      case _ => "header"
    }
    if ("hmac" != found.get("kind") && where(found.get("auth")) != primary) {
      throw refuse("scheme_placement", sdkname + ": the auth scheme '" + name +
        "' sends its credential in the " + where(found.get("auth")) +
        ", and this client places one in the " + primary)
    }
    found
  }

  // A copy of the config's options with the primary's auth options replaced by
  // the scheme's, each at its option's path.
  private def schemeAuth(cfgopts: JMap[String, Object], auth: JMap[String, Object]): JMap[String, Object] = {
    val out = Struct.clone(cfgopts).asInstanceOf[JMap[String, Object]]
    place(out, path("auth"), new LinkedHashMap[String, Object]())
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

  // The clean settings a map sets, by key.
  private def layer(map: Object): JMap[String, Object] = {
    val out = new LinkedHashMap[String, Object]()
    for (key <- CLEAN) {
      val value = read(map, "clean." + key)
      if (value != null) out.put(key, value)
    }
    out
  }

  private def addSecrets(cleancfg: CleanConfig, opts: JMap[String, Object]): Unit =
    for (entry <- SECRETS) Clean.addSecret(cleancfg, walk(opts, entry.path))

  private def suppressed(map: JMap[String, Object], at: String): Boolean =
    OptionUtility.has(map, at) && null == walk(map, at)

  // A value as a caller passes it at a path: options.put("a", java.util.Map.of("b", value)).
  private def passed(at: String, value: String): String = {
    val keys = at.split("\\.", -1)
    var inner = value
    for (i <- keys.length - 1 until 0 by -1) {
      inner = (if ("null" == inner) "java.util.Collections.singletonMap(\"" else "java.util.Map.of(\"") +
        keys(i) + "\", " + inner + ")"
    }
    "options.put(\"" + keys(0) + "\", " + inner + ")"
  }

  // Sets a value at a path, making the maps on the way.
  private def place(map: JMap[String, Object], at: String, value: Object): Unit = {
    val keys = at.split("\\.", -1)
    var node = map
    for (key <- keys.init) {
      node = node.get(key) match {
        case next: JMap[_, _] => next.asInstanceOf[JMap[String, Object]]
        case _ =>
          val next = new LinkedHashMap[String, Object]()
          node.put(key, next)
          next
      }
    }
    node.put(keys.last, value)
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

  // The model's options for a feature sit beneath the caller's, key by key: a
  // key the caller sets replaces the default whole, so a list is never merged.
  private def featureDefaults(cfgfeature: Object, feature: Object): JMap[String, Object] = {
    if (feature != null && !feature.isInstanceOf[JMap[?, ?]]) return null
    val out = new LinkedHashMap[String, Object]()
    if (feature != null) out.putAll(feature.asInstanceOf[JMap[String, Object]])
    val cfg = Helpers.toMapAny(cfgfeature)
    if (cfg != null) cfg.forEach((name, fdef) => {
      val fm = Helpers.toMapAny(fdef)
      val dflt = if (fm == null) null else Helpers.toMapAny(fm.get("options"))
      val supplied = out.get(name)
      val skip = dflt == null ||
        (supplied == null && java.lang.Boolean.TRUE != dflt.get("active")) ||
        (supplied != null && !supplied.isInstanceOf[JMap[?, ?]])
      if (!skip) {
        val merged = new LinkedHashMap[String, Object](Helpers.toMapAny(Struct.clone(dflt)))
        if (supplied != null) merged.putAll(supplied.asInstanceOf[JMap[String, Object]])
        out.put(name, merged)
      }
    })
    out
  }

  // The options without the clean settings, wherever the model places them.
  private def withoutClean(map: JMap[String, Object]): JMap[String, Object] =
    CLEAN.foldLeft(omit(map, "clean"))((out, key) => withoutPath(out, path("clean." + key)))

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
  // make every one of its options a secret. Entity blocks (entity settings,
  // seeded records) hold no credential, and nor do rbac's rules, keyed by
  // entity and operation names.
  private def addSensitiveOptions(cfg: CleanConfig, m: JMap[String, Object]): Unit = {
    val top = omit(m, "feature", "entity")
    if (top.containsKey("test")) top.put("test", plain(top.get("test"), null))
    Clean.addSensitiveWith(cfg, top)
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
