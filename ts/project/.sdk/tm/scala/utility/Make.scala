package SCALAPACKAGE.utility

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.Objects
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

// makeError finalises a failed operation: wraps the causing error in an
// SdkError carrying the cleaned result and spec, records it on ctx.ctrl, and
// either throws it (default) or — when ctrl.throw is false — returns the
// result's fallback resdata instead.
object MakeError {
  def makeError(ctx0: Context, err0: RuntimeException): Object = {
    val ctx = if (ctx0 == null) new Context(new LinkedHashMap[String, Object](), null) else ctx0

    var opname = if (ctx.op == null) "" else ctx.op.name
    if ("" == opname || "_" == opname) opname = "unknown operation"

    var result = ctx.result
    if (result == null) result = new Result(new LinkedHashMap[String, Object]())
    result.ok = false

    var err = err0
    if (err == null) err = result.err
    if (err == null) err = ctx.makeError("unknown", "unknown error")

    val errmsg = if (err.getMessage == null) String.valueOf(err) else err.getMessage
    var msg = "ProjectNameSDK: " + opname + ": " + errmsg
    msg = Clean.clean(ctx, msg).asInstanceOf[String]

    result.err = null

    val spec = ctx.spec

    if (ctx.ctrl.explain != null) {
      Clean.cleanExplain(ctx)
      val errRecord = new LinkedHashMap[String, Object]()
      errRecord.put("message", msg)
      ctx.ctrl.explain.put("err", errRecord)
    }

    var code = ""
    err match { case e: SdkError => code = e.code; case _ => }

    val sdkErr = new SdkError(code, msg, ctx)
    sdkErr.result = Clean.clean(ctx, result)
    sdkErr.spec = Clean.clean(ctx, spec)
    sdkErr.status = result.status
    err match {
      case e: SdkError if e.resume != null => sdkErr.resume = Clean.clean(ctx, e.resume)
      case _ =>
    }
    val cause = MakeOptions.callerCause(ctx, err)
    if (cause != null) sdkErr.initCause(cause)

    ctx.ctrl.err = sdkErr

    // Fire PreUnexpected so features hooked on it close/record error paths that
    // never reach PreDone (e.g. a PrePoint short-circuit). Fires after
    // ctx.ctrl.err is set so hooks can read the error; features guard against
    // double-recording when PreDone already fired.
    if (ctx.utility != null && ctx.utility.featureHook != null) {
      ctx.utility.featureHook(ctx, "PreUnexpected")
    }

    if (java.lang.Boolean.FALSE == ctx.ctrl.throwing) return result.resdata

    throw sdkErr
  }
}

object MakePoint {
  private val PathParam = "\\{([^{}/]+)\\}".r

  // A terminal parameter marks a record route (/boards/{id}); a
  // cross-reference ends in the relationship's name (/posts/{id}/author).
  // Failing that, the shallower path wins. The same rule runs at generation
  // time, in helpers/opShape.ts — both sides must move together.
  private def partsLen(p: JMap[String, Object]): Int =
    Struct.getprop(p, "parts") match {
      case parts: JList[_] => parts.size()
      case _ => 0
    }

  private def terminalParam(p: JMap[String, Object]): Boolean =
    Struct.getprop(p, "parts") match {
      case parts: JList[_] if parts.size() > 0 =>
        parts.get(parts.size() - 1) match {
          case s: String => s.startsWith("{")
          case _ => false
        }
      case _ => false
    }

  private def ownPoint(points: Seq[JMap[String, Object]]): JMap[String, Object] = {
    var best = points.head
    for (cand <- points) {
      val candTerm = terminalParam(cand)
      val bestTerm = terminalParam(best)
      if (candTerm != bestTerm) {
        if (candTerm) best = cand
      } else if (partsLen(cand) < partsLen(best)) {
        best = cand
      }
    }
    best
  }

  // The path parameters of a point that neither the call nor the entity gives
  // a value for, looked up as param looks them up.
  private def unfilled(ctx: Context, point: JMap[String, Object]): Seq[String] =
    Struct.getprop(point, "parts") match {
      case parts: JList[_] =>
        val missing = scala.collection.mutable.ArrayBuffer[String]()
        val it = parts.iterator()
        while (it.hasNext) {
          it.next() match {
            case text: String =>
              text match {
                case PathParam(name) =>
                  if (Param.paramValue(ctx, point, name) == null) missing += name
                case _ =>
              }
            case _ =>
          }
        }
        missing.toSeq
      case _ => Seq.empty
    }

  // Whether the call or its entity holds a select.exist key of a point: one
  // of the point's path parameters wherever param finds it, any other key in
  // the call's argument or the entity's selector.
  private def pointHas(ctx: Context, reqselector: JMap[String, Object], selector: JMap[String, Object],
    point: JMap[String, Object], key: String): Boolean =
    if (ParamDef.list(point).exists(pd => key == pd.name)) Param.paramValue(ctx, point, key) != null
    else Struct.getprop(reqselector, key, null) != null || Struct.getprop(selector, key, null) != null

  // How many of a point's path parameters the call's own argument names,
  // under the parameter's name or the point's alias for it.
  private def pointNamed(reqselector: JMap[String, Object], point: JMap[String, Object]): Int =
    ParamDef.list(point).count { pd =>
      val akey = if (pd.name == null) "" else Param.alias(point, pd.name)
      pd.name != null && (Struct.getprop(reqselector, pd.name, null) != null ||
        ("" != akey && Struct.getprop(reqselector, akey, null) != null))
    }

  // Once the point is known, a body of bytes it answers is refused and the
  // sources its binary fields carry are lifted out of the data.
  def makePoint(ctx: Context): JMap[String, Object] = {
    val point = selectPoint(ctx)
    Binary.bytesRefused(ctx)
    Binary.liftSources(ctx)
    point
  }

  private def selectPoint(ctx: Context): JMap[String, Object] = {
    val outPoint = ctx.out.get("point")
    if (outPoint != null) {
      // A PrePoint feature hook (e.g. rbac) may short-circuit by storing an
      // error here; surface it before any endpoint resolution.
      outPoint match {
        case e: RuntimeException => throw e
        case m: JMap[_, _] => ctx.point = m.asInstanceOf[JMap[String, Object]]; return ctx.point
        case _ =>
      }
    }

    val op = ctx.op
    val options = ctx.options

    val allowOpRaw = Struct.getpath(options, java.util.List.of("allow", "op"))
    val allowOp = allowOpRaw match { case s: String => s; case _ => "" }
    if (!Helpers.opKeys(ctx).stream().anyMatch(key => Helpers.allowed(allowOpRaw, key))) {
      val action = Helpers.opAction(ctx)
      throw ctx.makeError("point_op_allow",
        "Operation \"" + op.name + (if (action == null) "" else ":" + action) + "\" not allowed by SDK option allow.op value: \"" + allowOp + "\"")
    }

    if (op.points.isEmpty) {
      throw ctx.makeError("point_no_points", "Operation \"" + op.name + "\" has no endpoint definitions.")
    }

    val reqselector: JMap[String, Object] = if ("data" == op.input) ctx.reqdata else ctx.reqmatch
    val selector: JMap[String, Object] = if ("data" == op.input) ctx.data else ctx.matchData

    // A lone point still needs the call's action to agree with its own; the
    // selection below refuses a mismatch either way.
    if (op.points.size() == 1 && Objects.equals(
      Struct.getprop(reqselector, "$action", null),
      Struct.getprop(Helpers.toMapAny(Struct.getprop(op.points.get(0), "select")), "$action", null))) {
      ctx.point = op.points.get(0)
    } else {
      // Of the points the call satisfies, the one whose path it names most
      // closely; the first of equals.
      var point: JMap[String, Object] = null
      var best = -1
      var i = 0
      while (i < op.points.size()) {
        val cand = op.points.get(i)
        val selectDef = Helpers.toMapAny(Struct.getprop(cand, "select"))
        var found = true

        if (selector != null && selectDef != null) {
          Struct.getprop(selectDef, "exist") match {
            case exist: JList[_] =>
              val eit = exist.asInstanceOf[JList[Object]].iterator()
              var ebreak = false
              while (eit.hasNext && !ebreak) {
                val existkey = eit.next() match { case s: String => s; case _ => "" }
                if (!pointHas(ctx, reqselector, selector, cand, existkey)) { found = false; ebreak = true }
              }
            case _ =>
          }
        }

        if (found) {
          val reqAction = Struct.getprop(reqselector, "$action", null)
          val selectAction = Struct.getprop(selectDef, "$action", null)
          if (!Objects.equals(reqAction, selectAction)) found = false
        }

        if (found) {
          val score = pointNamed(reqselector, cand)
          if (best < score) { point = cand; best = score }
        }
        i += 1
      }
      val matched = -1 < best

      // select.exist can list more than the params needed to pick a point
      // (for /boards/{id} it is Trello's 17 optional query-includes), so a
      // plain {id} call matches NOTHING. Fall back to the entity's own route
      // rather than whichever point came last.
      if (!matched) {
        // A request naming an action reaches here only because that action's
        // own point failed its exist test, so it is unbuildable whatever we
        // pick. Refuse it BEFORE choosing a fallback: the guard below
        // compares the chosen point's $action and would wave the request
        // through whenever the fallback lands on the action point itself.
        val unmatchedAction =
          if (reqselector != null) Struct.getprop(reqselector, "$action", null) else null
        val acting = new ArrayList[JMap[String, Object]]()
        op.points.forEach { cand =>
          if (unmatchedAction != null && Objects.equals(unmatchedAction,
            Struct.getprop(Helpers.toMapAny(Struct.getprop(cand, "select")), "$action", null))) {
            acting.add(cand)
          }
        }
        if (!acting.isEmpty) {
          val missing = new ArrayList[String]()
          acting.forEach { cand =>
            Struct.getprop(Helpers.toMapAny(Struct.getprop(cand, "select")), "exist") match {
              case exist: JList[_] =>
                exist.forEach { ek =>
                  val key = String.valueOf(ek)
                  if (!pointHas(ctx, reqselector, selector, cand, key) && !missing.contains(key)) {
                    missing.add(key)
                  }
                }
              case _ =>
            }
          }
          throw ctx.makeError("point_no_match", "Operation \"" + op.name + "\" action \"" +
            Struct.stringify(unmatchedAction) +
            "\" has no endpoint whose required fields are all given (missing: " +
            String.join(", ", missing) + ").")
        }
        if (unmatchedAction != null) {
          throw ctx.makeError("point_action_invalid",
            "Operation \"" + op.name + "\" action \"" +
              Struct.stringify(unmatchedAction) + "\" is not valid.")
        }

        // A call without an action falls back to a point without one, as
        // generation does, and only to a route the call can fill.
        val all = (0 until op.points.size()).map(op.points.get(_))
        val plain = all.filter(cand =>
          Struct.getprop(Helpers.toMapAny(Struct.getprop(cand, "select")), "$action", null) == null)
        if (plain.isEmpty) {
          throw ctx.makeError("point_action_required",
            "Operation \"" + op.name + "\" has only action endpoints; pass $action to choose one.")
        }

        val fillable = plain.filter(cand => unfilled(ctx, cand).isEmpty)

        if (fillable.isEmpty) {
          throw ctx.makeError("point_no_match",
            "Operation \"" + op.name + "\" has no endpoint whose path parameters are all given (missing: " +
              unfilled(ctx, ownPoint(plain)).mkString(", ") + ").")
        }

        point = ownPoint(fillable)
      }

      if (reqselector != null) {
        val reqAction = Struct.getprop(reqselector, "$action", null)
        if (reqAction != null && point != null) {
          val pointSelect = Helpers.toMapAny(Struct.getprop(point, "select"))
          val pointAction = Struct.getprop(pointSelect, "$action", null)
          if (!Objects.equals(reqAction, pointAction)) {
            throw ctx.makeError("point_action_invalid",
              "Operation \"" + op.name + "\" action \"" + Struct.stringify(reqAction) + "\" is not valid.")
          }
        }
      }

      ctx.point = point
    }

    ctx.point
  }
}

object MakeOptions {

  // The secrets feature supplies the credential at the transport, after the
  // construction check and the auth step.
  def secretsActive(options: java.util.Map[String, Object]): Boolean =
    java.lang.Boolean.TRUE == Struct.getpath(options, java.util.List.of("feature", "secrets", "active"))

  // A {name} placeholder in a templated server URL (an OpenAPI server variable).
  private val SERVER_VAR = "\\{([A-Za-z0-9_]+)\\}".r

  /**
   * Replaces one utility member from `options.utility`, matching the ts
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
    var options = ctx.options
    if (options == null) options = new LinkedHashMap[String, Object]()

    // Merge utility overrides from options onto the utility object.
    //
    // A key naming a real utility member REPLACES it; anything else is
    // attached as a custom extra. Shelving everything in `custom` - a map
    // nothing reads - made `utility -> Map("fetcher" -> ...)`, the documented
    // transport seam, a silent no-op here while ts honoured it.
    val customUtils = Helpers.toMapAny(options.get("utility"))
    if (customUtils != null && ctx.utility != null) {
      customUtils.entrySet().forEach { e =>
        if (!overrideUtil(ctx.utility, e.getKey, e.getValue))
          ctx.utility.custom.put(e.getKey, e.getValue)
      }
    }

    // `auth: null` is the documented way to suppress auth outright, and
    // prepareAuth honours it before it ever reads the apikey. It cannot survive
    // validate: a stored null reads as "no value", so the optspec `auth`
    // default fires and the suppression becomes "use the default auth" -
    // transmitting the credential the caller withheld. Withhold the key for
    // validate, then put the null back. Same fix as ts/js/go/java makeOptions.
    //
    // Suppliedness cannot be recovered after validate, hence here, and it must
    // tell an ABSENT auth from a present null: containsKey rather than a get()
    // null check, which cannot distinguish them.
    val authSuppressed = options.containsKey("auth") && null == options.get("auth")

    var config = ctx.config
    if (config == null) config = new LinkedHashMap[String, Object]()
    var cfgopts = Helpers.toMapAny(config.get("options"))
    if (cfgopts == null) cfgopts = new LinkedHashMap[String, Object]()

    // The secret registry exists BEFORE validation, fed from the raw input, so
    // the constructor's own rejection of a mistyped credential is clean too.
    // An absent layer is left out: merge lets a null replace everything before it.
    val cleanlist = new ArrayList[Object]()
    cleanlist.add(new LinkedHashMap[String, Object]())
    for (layer <- List(Schema.optspec.get("clean"), cfgopts.get("clean"), options.get("clean"))
        if layer != null) {
      cleanlist.add(Struct.clone(layer))
    }
    val cleancfg = Clean.makeCleanConfig(Struct.merge(cleanlist))
    addSensitiveOptions(cleancfg, options, "clean")
    for (block <- List(cfgopts.get("clean"), options.get("clean"))) {
      val bm = Helpers.toMapAny(block)
      for (raw <- Clean.splitvalues(if (bm == null) null else bm.get("values"))) {
        Clean.registerValue(cleancfg, raw)
      }
    }

    val sdkname = Struct.getpath(config, java.util.List.of("main", "name")) match {
      case s: String if s.nonEmpty => s
      case _ => "SDK"
    }

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    val scheme = authScheme(ctx, cleancfg, config, options, sdkname)
    val schemeAuth = if (scheme == null) null else Helpers.toMapAny(scheme.get("auth"))
    if (schemeAuth != null) {
      cfgopts = new LinkedHashMap[String, Object](cfgopts)
      cfgopts.put("auth", schemeAuth)
    }

    var opts = Struct.clone(options).asInstanceOf[JMap[String, Object]]

    if (authSuppressed) opts.remove("auth")

    // Feature add-order. options.feature may be given as an ordered LIST of
    // { name, active, ...opts } entries (the list position IS the order in
    // which features are added), or as a { name: {opts} } map. Normalize a
    // list to a map (so merge/validate/init are unchanged) and remember the
    // explicit order; a map defaults to test-first so the `test` mock
    // transport is installed as the base of the transport wrapper chain.
    val featureorder = new ArrayList[Object]()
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

    val fdefaults = featureDefaults(config.get("feature"), opts.get("feature"))
    if (fdefaults != null) opts.put("feature", fdefaults)

    // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    //
    // Built from the model: `main.kit.optspec` for the standard options, plus
    // one entry per feature this target carries, from that feature's own
    // `config.options` / `config.optspec`. Editing this file to add an option
    // would put it back where it was - one of twenty hand-maintained copies of
    // a schema nothing cross-checked - so add it to the model instead and
    // every ported target validates it.
    //
    // Already parsed, and shared: makeOptions validates AGAINST the spec and
    // writes into the options, never into the spec.
    val optspec = Schema.optspec

    // Preserve system.fetch before merge/validate.
    var sysFetch = Struct.getpath(opts, java.util.List.of("system", "fetch"))
    if (sysFetch eq Struct.UNDEF) sysFetch = null

    val mergeList = new ArrayList[Object]()
    mergeList.add(new LinkedHashMap[String, Object]())
    // CLONE the config side: `config` is a process-wide singleton
    // (Config.sharedConfig) and merge uses its nested maps as merge TARGETS, so
    // without this one client's options (headers, server, ...) are written into
    // the shared config and inherited by every client constructed afterwards.
    mergeList.add(Struct.clone(cfgopts))
    mergeList.add(opts)
    val merged = Struct.merge(mergeList)

    // A rejection quotes the value it rejected.
    val validated =
      try Struct.validate(merged, optspec)
      catch {
        case err: RuntimeException =>
          val text = if (err.getMessage == null) String.valueOf(err) else err.getMessage
          throw new SdkError("options_invalid", Clean.cleanWith(cleancfg, text).asInstanceOf[String], ctx)
      }
    opts = validated.asInstanceOf[JMap[String, Object]]

    // Restore the suppression the optspec default would otherwise erase.
    if (authSuppressed) opts.put("auth", null)

    // Restore system.fetch.
    if (sysFetch != null) {
      val sys = Helpers.toMapAny(opts.get("system"))
      if (sys != null) sys.put("fetch", sysFetch)
      else { val sm = new LinkedHashMap[String, Object](); sm.put("fetch", sysFetch); opts.put("system", sm) }
    }

    val testmode =
      java.lang.Boolean.TRUE == Struct.getpath(opts, java.util.List.of("test", "active")) ||
        java.lang.Boolean.TRUE == Struct.getpath(opts, java.util.List.of("feature", "test", "active"))
    val refuse = (code: String, msg: String) =>
      new SdkError(code, Clean.cleanWith(cleancfg, msg).asInstanceOf[String], ctx)

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults.
    var server = Helpers.toMapAny(opts.get("server"))
    options.get("server") match {
      case wanted: String =>
        val names = new ArrayList[String]()
        var named: JMap[String, Object] = null
        config.get("servers") match {
          case list: JList[_] =>
            val it = list.iterator()
            while (it.hasNext) {
              val sm = Helpers.toMapAny(it.next())
              if (sm != null) sm.get("name") match {
                case n: String =>
                  names.add(n)
                  if (named == null && wanted == n) named = sm
                case _ =>
              }
            }
          case _ =>
        }
        if (named == null) {
          throw refuse("server_unknown", sdkname + ": no server is named '" + wanted +
            "': the API declares " + (if (names.isEmpty) "none" else String.join(", ", names)))
        }
        options.get("base") match {
          case b: String if b.nonEmpty =>
          case _ => opts.put("base", named.get("url"))
        }
        server = Helpers.toMapAny(named.get("variables"))
      case _ =>
    }

    // A templated base URL takes each {name} from the server variables. An
    // empty value cannot make a working URL, so it fails construction, except
    // in test mode, where it becomes test-<name>.
    opts.get("base") match {
      case base: String if base.contains("{") =>
        val resolved = SERVER_VAR.replaceAllIn(base, (m: scala.util.matching.Regex.Match) => {
          val name = m.group(1)
          val value = (if (server == null) null else server.get(name)) match {
            case s: String => s
            case _ => ""
          }
          val filled =
            if ("" != value) value
            else if (testmode) "test-" + name
            else throw new SdkError("server_var_required",
              sdkname + ": the server variable '" + name + "' is required: the API base URL is '" +
                base + "' - pass options.put(\"server\", java.util.Map.of(\"" + name +
                "\", \"...\")) in the SDK options", ctx)
          scala.util.matching.Regex.quoteReplacement(filled)
        })
        opts.put("base", resolved)
      case _ =>
    }

    // An active feature is one this SDK generates, or one an extend instance
    // carries (station's adopt path): the constructor can add no other.
    {
      val generated = new ArrayList[String]()
      val cfgFeature = Helpers.toMapAny(config.get("feature"))
      if (cfgFeature != null) generated.addAll(cfgFeature.keySet())
      java.util.Collections.sort(generated)
      val known = new java.util.HashSet[String](generated)
      opts.get("extend") match {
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
      if (scheme != null && scheme.get("credential") != null) scheme.get("credential")
      else config.get("credential")
    val missing = new ArrayList[String]()
    credential match {
      case list: JList[_] =>
        val it = list.iterator()
        while (it.hasNext) {
          it.next() match {
            case n: String =>
              opts.get(n) match {
                case v: String if v.nonEmpty =>
                case _ => missing.add(n)
              }
            case _ =>
          }
        }
      case _ =>
    }
    if (!missing.isEmpty && !authSuppressed && !testmode && !secretsActive(opts)) {
      throw refuse("auth_required", sdkname + ": the API requires a credential: set the " +
        String.join(" and ", missing) + " option" + (if (missing.size > 1) "s" else "") +
        ", or, for a client that calls only endpoints needing no credential, pass " +
        "options.put(\"auth\", null)")
    }

    if (scheme != null && !authSuppressed) {
      val optauth = Helpers.toMapAny(opts.get("auth"))
      if (optauth != null) optauth.put("scheme", scheme.get("name"))
      if ("hmac" == scheme.get("kind") && !testmode &&
          java.lang.Boolean.TRUE != Struct.getpath(opts, java.util.List.of("feature", "hmac", "active"))) {
        val cfgFeature = Helpers.toMapAny(config.get("feature"))
        val carried = cfgFeature != null && cfgFeature.containsKey("hmac")
        throw refuse("hmac_inactive", sdkname + ": the auth scheme '" + scheme.get("name") +
          "' signs every request, and the hmac feature that signs " +
          (if (carried) "is not active: set feature.hmac.active, or" else "is not in this SDK:") +
          " choose another scheme with auth.scheme")
      }
    }

    // Resolve the feature add-order: an explicit list order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map.
    {
      val fmap = Helpers.toMapAny(opts.get("feature"))
      val names = new ArrayList[String]()
      if (fmap != null) fmap.keySet().forEach(n => if (!featureorder.contains(n)) names.add(n))
      java.util.Collections.sort(names)
      val rest = new ArrayList[Object]()
      if (names.contains("test")) {
        rest.add("test")
        val nit = names.iterator()
        while (nit.hasNext) { val n = nit.next(); if ("test" != n) rest.add(n) }
      } else {
        rest.addAll(names)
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

    val derived = new LinkedHashMap[String, Object]()
    derived.put("featureorder", featureorder)
    derived.put("testmode", java.lang.Boolean.valueOf(testmode))
    if (scheme != null && !authSuppressed) derived.put("scheme", Struct.clone(scheme))
    opts.put("__derived__", derived)

    // Beside the options, not in them: optionsMap hands them to callers.
    ctx.cleancfg = cleancfg

    // Again over the merged result: the config's own defaults can carry one.
    addSensitiveOptions(cleancfg, opts, "clean", "__derived__")

    opts
  }

  // The caller's scheme, else the named server's, else the default server's
  // where the caller gave no base, else the primary.
  private def authScheme(ctx: Context, cleancfg: CleanConfig, config: JMap[String, Object],
      passed: JMap[String, Object], sdkname: String): JMap[String, Object] = {
    def maps(v: Object): List[JMap[String, Object]] = v match {
      case l: JList[_] => l.toArray.toList.map(Helpers.toMapAny).filter(_ != null)
      case _ => Nil
    }
    def str(m: Object, key: String): String = Helpers.toMapAny(m) match {
      case null => null
      case mm => mm.get(key) match { case s: String => s; case _ => null }
    }
    val schemes = maps(config.get("schemes"))
    if ((passed.containsKey("auth") && null == passed.get("auth")) || schemes.isEmpty) return null
    val refuse = (code: String, msg: String) =>
      new SdkError(code, Clean.cleanWith(cleancfg, msg).asInstanceOf[String], ctx)

    val servers = maps(config.get("servers"))
    val server = passed.get("server") match {
      case gs: String => servers.find(s => gs == s.get("name")).orNull
      case _ => passed.get("base") match {
        case gb: String if gb.nonEmpty => null
        case _ => servers.headOption.orNull
      }
    }
    val asked = str(passed.get("auth"), "scheme")
    val name = if (asked != null && asked.nonEmpty) asked else str(server, "scheme")
    if (name == null || name.isEmpty) return schemes.head

    // A declared name, else a kind exactly one scheme has.
    val kinded = schemes.filter(s => name == s.get("kind"))
    val found = schemes.find(s => name == s.get("name"))
      .orElse(if (1 == kinded.size) Some(kinded.head) else None).orNull
    val names = schemes.map(s => str(s, "name")).filter(n => n != null && n.nonEmpty)
    if (found == null && 1 < kinded.size) {
      throw refuse("scheme_ambiguous", sdkname + ": the API declares " + kinded.size + " '" + name +
        "' schemes: name one of " + kinded.map(s => String.valueOf(s.get("name"))).mkString(", "))
    }
    if (found == null) {
      throw refuse("scheme_unknown", sdkname + ": no auth scheme is named '" + name +
        "': the API declares " + (if (names.isEmpty) "none" else names.mkString(", ")))
    }

    // PrepareAuth places a credential where the primary scheme does, and nowhere else.
    def where(auth: Object): String = str(auth, "in") match {
      case w: String if w.nonEmpty => w
      case _ => "header"
    }
    val primary = where(Struct.getpath(config, java.util.List.of("options", "auth")))
    if ("hmac" != found.get("kind") && where(found.get("auth")) != primary) {
      throw refuse("scheme_placement", sdkname + ": the auth scheme '" + name +
        "' sends its credential in the " + where(found.get("auth")) +
        ", and this client places one in the " + primary)
    }
    found
  }

  // The model's options for a feature sit beneath the caller's, key by key: a
  // key the caller sets replaces the default whole, so a list is never merged.
  private def featureDefaults(cfgfeature: Object, feature: Object): JMap[String, Object] = {
    if (feature != null && !feature.isInstanceOf[JMap[_, _]]) return null
    val out = new LinkedHashMap[String, Object]()
    if (feature != null) out.putAll(feature.asInstanceOf[JMap[String, Object]])
    val cfg = Helpers.toMapAny(cfgfeature)
    if (cfg != null) cfg.forEach((name, fdef) => {
      val fm = Helpers.toMapAny(fdef)
      val dflt = if (fm == null) null else Helpers.toMapAny(fm.get("options"))
      val supplied = out.get(name)
      val skip = dflt == null ||
        (supplied == null && java.lang.Boolean.TRUE != dflt.get("active")) ||
        (supplied != null && !supplied.isInstanceOf[JMap[_, _]])
      if (!skip) {
        val merged = new LinkedHashMap[String, Object](Helpers.toMapAny(Struct.clone(dflt)))
        if (supplied != null) merged.putAll(supplied.asInstanceOf[JMap[String, Object]])
        out.put(name, merged)
      }
    })
    out
  }

  // A feature's name is not a field name: a feature called `secrets` does not
  // make every one of its options a secret. Entity blocks (entity settings,
  // seeded records) hold no credential, and nor do rbac's rules, keyed by
  // entity and operation names.
  private def addSensitiveOptions(cfg: CleanConfig, m: JMap[String, Object], keys: String*): Unit = {
    val top = omit(m, (keys :+ "feature" :+ "entity")*)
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

object MakeFetchDef {
  def makeFetchDef(ctx: Context): JMap[String, Object] = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("fetchdef_no_spec", "Expected context spec property to be defined.")

    if (ctx.result == null) ctx.result = new Result(new LinkedHashMap[String, Object]())

    spec.step = "prepare"

    val url = ctx.utility.makeUrl(ctx)
    spec.url = url

    val fetchdef = new LinkedHashMap[String, Object]()
    fetchdef.put("url", url)
    fetchdef.put("method", spec.method)
    fetchdef.put("headers", spec.headers)
    if (ctx.ctrl != null && ctx.ctrl.signal != null) fetchdef.put("signal", ctx.ctrl.signal)

    if (ctx.transfer != null) {
      fetchdef.put("transfer", ctx.transfer)
      // The core read asks for the bytes as stored; the feature's own read
      // sets its headers itself.
      if ("read" == ctx.transfer.get("direction") && !ctx.transfer.get("receive").isInstanceOf[Function2[_, _, _]]) {
        val headers = new LinkedHashMap[String, Object]()
        Helpers.toMapAny(fetchdef.get("headers")) match {
          case null =>
          case hm => hm.forEach((k, v) => if ("accept-encoding" != String.valueOf(k).toLowerCase(java.util.Locale.ROOT)) headers.put(k, v))
        }
        headers.put("accept-encoding", "identity")
        fetchdef.put("headers", headers)
      }
    }

    spec.body match {
      case plan: BodyPlan =>
        if (plan.spent) {
          throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one " +
            "has been: build a new one to send it again.")
        }
        planBody(ctx, plan, fetchdef)
      case null =>
      case body => fetchdef.put("body", Media.requestBody(ctx.point, body))
    }

    fetchdef
  }

  // A body streamed from its sources: sized where every part is, and opened
  // again for another attempt only where every source can be read again.
  private def planBody(ctx: Context, plan: BodyPlan, fetchdef: JMap[String, Object]): Unit = {
    fetchdef.put("body", plan.open(ctx))
    val headers = new LinkedHashMap[String, Object]()
    Helpers.toMapAny(fetchdef.get("headers")) match {
      case null =>
      case hm => hm.forEach((k, v) => if ("content-length" != k.toLowerCase(java.util.Locale.ROOT)) headers.put(k, v))
    }
    if (0 <= plan.size) headers.put("content-length", String.valueOf(plan.size))
    fetchdef.put("headers", headers)
    if (plan.replayable) {
      val reopen: java.util.function.Supplier[java.io.InputStream] = () => plan.open(ctx)
      fetchdef.put("reopen", reopen)
    }
  }
}

object MakeRequest {
  def makeRequest(ctx: Context): Response = {
    ctx.out.get("request") match { case r: Response => return r; case _ => }

    val spec = ctx.spec
    val utility = ctx.utility

    var response = new Response(new LinkedHashMap[String, Object]())
    val result = new Result(new LinkedHashMap[String, Object]())
    ctx.result = result

    if (spec == null) throw ctx.makeError("request_no_spec", "Expected context spec property to be defined.")

    var fetchdef: JMap[String, Object] = null
    try fetchdef = utility.makeFetchDef(ctx)
    catch {
      case err: RuntimeException =>
        response.err = err; ctx.response = response; spec.step = "postrequest"; return response
    }

    // The transfer record holds a read's bytes once it ends: explain is
    // given the definition without it.
    if (ctx.ctrl.explain != null) {
      val shown = new LinkedHashMap[String, Object](fetchdef)
      shown.remove("transfer")
      shown.remove("reopen")
      ctx.ctrl.explain.put("fetchdef", shown)
    }

    // What the transport is handed, for the hooks after this step.
    ctx.out.put("fetchdef", fetchdef)

    spec.step = "prerequest"

    val url = fetchdef.get("url")
    var fetched: Object = null
    var fetchErr: RuntimeException = null
    try {
      if (ctx.ctrl.cancelled) throw ctx.makeError("request_aborted", "request aborted")
      fetched = utility.fetcher(ctx, url match { case s: String => s; case _ => "" }, fetchdef)
    }
    catch { case err: RuntimeException => fetchErr = err }
    finally spec.body match {
      case plan: BodyPlan => plan.release()
      case _ =>
    }

    // A request that failed once its signal was done failed because of it,
    // whatever the transport threw for it. Otherwise a source that failed
    // while the transport read it says why; the transport's own report names
    // only itself.
    if (fetchErr != null && ctx.ctrl.cancelled) response.err = ctx.makeError("request_aborted", "request aborted")
    else if (fetchErr != null) {
      response.err = spec.body match {
        case plan: BodyPlan if plan.failure != null =>
          plan.failure match {
            case e: RuntimeException => e
            case e => ctx.makeError("binary_source_refused", "The stream source failed while it was sent (" +
              e.getClass.getSimpleName + ").")
          }
        case _ => fetchErr
      }
    }
    else if (fetched == null) {
      val resmap = new LinkedHashMap[String, Object]()
      resmap.put("err", ctx.makeError("request_no_response", "response: undefined"))
      response = new Response(resmap)
    } else fetched match {
      case m: JMap[_, _] =>
        Transfer.registerLocation(ctx, url, m)
        response = new Response(m.asInstanceOf[JMap[String, Object]])
      case _ => response.err = ctx.makeError("request_invalid_response", "response: invalid type")
    }

    spec.step = "postrequest"
    ctx.response = response
    response
  }
}

object MakeResponse {
  def makeResponse(ctx: Context): Response = {
    ctx.out.get("response") match { case r: Response => return r; case _ => }

    val utility = ctx.utility
    val spec = ctx.spec
    val result = ctx.result
    val response = ctx.response

    if (spec == null) throw ctx.makeError("response_no_spec", "Expected context spec property to be defined.")
    if (response == null) throw ctx.makeError("response_no_response", "Expected context response property to be defined.")
    if (result == null) throw ctx.makeError("response_no_result", "Expected context result property to be defined.")

    spec.step = "response"

    utility.resultBasic(ctx)
    utility.resultHeaders(ctx)
    utility.resultBody(ctx)

    // GraphQL reports failures as a top-level `errors` array under HTTP
    // 200, so resultBasic's status check never sees them. Lift them here,
    // before the response transform tries to unwrap data that is not there.
    utility.graphqlErrors(ctx)

    utility.transformResponse(ctx)

    if (result.err == null) result.ok = true

    if (ctx.ctrl.explain != null) ctx.ctrl.explain.put("result", result)

    response
  }
}

object MakeResult {
  def makeResult(ctx: Context): Result = {
    ctx.out.get("result") match { case r: Result => return r; case _ => }

    val utility = ctx.utility
    val op = ctx.op
    val entity = ctx.entity
    val spec = ctx.spec
    val result = ctx.result

    if (spec == null) throw ctx.makeError("result_no_spec", "Expected context spec property to be defined.")
    if (result == null) throw ctx.makeError("result_no_result", "Expected context result property to be defined.")

    spec.step = "result"

    utility.transformResponse(ctx)

    if ("list" == op.name) {
      val resdata = result.resdata
      result.resdata = new ArrayList[Object]()

      resdata match {
        case l: JList[_] if !l.isEmpty && entity != null =>
          val entities = new ArrayList[Object]()
          val it = l.asInstanceOf[JList[Object]].iterator()
          while (it.hasNext) {
            val entry = it.next()
            val ent = entity.make()
            ent.data(entry)
            entities.add(ent)
          }
          result.resdata = entities
        case _ =>
      }
    }

    if (ctx.ctrl.explain != null) ctx.ctrl.explain.put("result", result)

    result
  }
}

object MakeUrl {
  def makeUrl(ctx: Context): String = {
    val spec = ctx.spec
    val result = ctx.result

    if (spec == null) throw ctx.makeError("url_no_spec", "Expected context spec property to be defined.")
    if (result == null) throw ctx.makeError("url_no_result", "Expected context result property to be defined.")

    val joinParts = new ArrayList[Object]()
    joinParts.add(spec.base)
    joinParts.add(spec.prefix)
    joinParts.add(spec.path)
    joinParts.add(spec.suffix)
    var url = Struct.join(joinParts, "/", true)

    // A route ending in a slash keeps it, as defined or as passed to direct(), for
    // Django, and a host with no path takes /, or luasocket reads a query as the host.
    val orig = if (ctx.point == null) null else Struct.getprop(ctx.point, "orig", null)
    val slashed = (orig match {
      case o: String => o.endsWith("/")
      case _ => false
    }) || (spec.path != null && spec.path.endsWith("/"))
    if (slashed && (spec.suffix == null || spec.suffix.isEmpty) && !url.endsWith("/")) {
      url = url + "/"
    }
    val authority = url.indexOf("://")
    if (0 < authority && !url.substring(authority + 3).exists(c => 0 <= "/?#".indexOf(c))) {
      url = url + "/"
    }

    val resmatch = new LinkedHashMap[String, Object]()

    // Sent with the request, never recorded as the entity's match.
    val authquery: JList[String] =
      if (spec.authquery == null) new java.util.ArrayList[String]() else spec.authquery

    val pit = Struct.items(spec.params).iterator()
    while (pit.hasNext) {
      val item = pit.next()
      val key = item.get(0) match { case s: String => s; case _ => "" }
      val v = item.get(1)
      if (v != null) {
        // A whole . or .. is a dot segment, which moves the request to another route.
        val text = Struct.stringify(v)
        if (text == "." || text == "..") {
          throw ctx.makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + text + "\".")
        }
        url = url.replaceAll("\\{" + Struct.escre(key) + "\\}",
          java.util.regex.Matcher.quoteReplacement(Struct.escurl(text)))
        resmatch.put(key, v)
      }
    }

    // A placeholder left in the route would send the request to the wrong route.
    // The base's own placeholders are server variables, resolved with the options.
    val base = if (null == spec.base) "" else spec.base.replaceAll("/+$", "")
    val unfilled = "\\{[^{}/]+\\}".r.findAllIn(url.stripPrefix(base)).toList
    if (unfilled.nonEmpty) {
      throw ctx.makeError("url_param_missing", "URL path has no value for " + unfilled.mkString(", ") + ".")
    }

    var qsep = "?"
    val qit = Struct.items(spec.query).iterator()
    while (qit.hasNext) {
      val item = qit.next()
      val key = item.get(0) match { case s: String => s; case _ => "" }
      val v = item.get(1)
      if (v != null) {
        for (pair <- queryPairs(ctx, key, v)) {
          url += qsep + pair
          qsep = "&"
        }
        if (!authquery.contains(key)) resmatch.put(key, v)
      }
    }

    result.resmatch = resmatch
    url
  }

  private val QueryDelimiter =
    Map("spaceDelimited" -> "%20", "pipeDelimited" -> "%7C", "tabDelimited" -> "%09")

  private def escQuery(v: Object): String = Struct.escurl(Struct.stringify(v))

  // A query value as its parameter's style and explode send it, where OpenAPI's
  // default is form and exploded. An empty list or map sends nothing.
  private def queryPairs(ctx: Context, key: String, v: Object): Seq[String] = {
    val isList = Struct.islist(v)
    val isMap = Struct.ismap(v)
    if (!isList && !isMap) return Seq(escQuery(key) + "=" + escQuery(v))
    val ql: Object =
      if (ctx.point == null) null else Struct.getpath(ctx.point, java.util.List.of("args", "query"))
    val args: Seq[Object] = ql match {
      case l: JList[_] => l.toArray.toSeq
      case _ => Seq.empty
    }
    val arg: Object = args.find(qd => key == Struct.getprop(qd, "orig"))
      .orElse(args.find(qd => key == Struct.getprop(qd, "name"))).orNull
    val style = Struct.getprop(arg, "style") match {
      case s: String => s
      case _ => "form"
    }
    val explode = Struct.getprop(arg, "explode") match {
      case b: java.lang.Boolean => b.booleanValue
      case _ => "form" == style
    }
    val pairs = scala.collection.mutable.ArrayBuffer[String]()
    val parts = scala.collection.mutable.ArrayBuffer[String]()
    val it = Struct.items(v).iterator()
    while (it.hasNext) {
      val item = it.next()
      val k = item.get(0) match { case s: String => s; case _ => "" }
      val iv = item.get(1)
      if (isMap && "deepObject" == style) pairs += escQuery(key + "[" + k + "]") + "=" + escQuery(iv)
      else if (explode) pairs += escQuery(if (isList) key else k) + "=" + escQuery(iv)
      else if (isList) parts += escQuery(iv)
      else {
        parts += escQuery(k)
        parts += escQuery(iv)
      }
    }
    if (parts.nonEmpty) pairs += escQuery(key) + "=" + parts.mkString(QueryDelimiter.getOrElse(style, ","))
    pairs.toSeq
  }
}
