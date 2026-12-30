package SCALAPACKAGE.core

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.function.Supplier
import scala.util.control.NonFatal
import SCALAPACKAGE.utility.{Graphql, Media, OptionUtility, Origin, Plain, PrepareHeaders}
import SCALAPACKAGE.utility.OptionUtility.{DERIVED, OPTION, featureOption, option}
import SCALAPACKAGE.utility.struct.Struct

// Shared client runtime for the ProjectName SDK. The generated
// ProjectNameSDK class extends this with the API-specific entity accessors.
abstract class SdkClient(options0: JMap[String, Object]) {

  var mode: String = "live"
  var features: JList[Feature] = new ArrayList[Feature]()

  // Signs a redirect hop the transport follows; set by a signing feature.
  // Declared before the features are initialised, which set it.
  var signer: (Context, String, JMap[String, Object]) => JMap[String, Object] = null

  // What the secrets feature resolved for a record, by the option's id; set by its init.
  var secrets: String => String = null

  private var _options: JMap[String, Object] = null
  protected var utility: Utility = new Utility()
  protected var rootctx: Context = null

  // The active binary feature, set by its init; null while it is off.
  var binaryFeature: BinaryTransfers = null

  // Builds the file sources a binary field or a raw body takes.
  lazy val binary: BinarySources = new BinarySources(this)

  locally {
    // The process-wide config (sdkgen rung L2): read-only on the request path,
    // so every client shares one rather than rebuilding it.
    val config = Config.sharedConfig()

    val ctxmap = new LinkedHashMap[String, Object]()
    ctxmap.put("client", this)
    ctxmap.put("utility", this.utility)
    ctxmap.put("config", config)
    if (options0 != null) ctxmap.put("options", options0)
    ctxmap.put("shared", new LinkedHashMap[String, Object]())

    this.rootctx = this.utility.makeContext(ctxmap, null)

    this._options = this.utility.makeOptions(this.rootctx)

    val rootctx = this.rootctx

    if (java.lang.Boolean.TRUE == featureOption(rootctx, "test", "active")) {
      this.mode = "test"
    }

    // A copy: the pipeline reads the table, so a write through getRootCtx()
    // reaches no request, and options() still shows what the client reads.
    this.rootctx.options = Struct.clone(this._options).asInstanceOf[JMap[String, Object]]

    // Add features in the resolved order (makeOptions puts an explicit list
    // order first, else defaults to test-first). Ordering matters: the `test`
    // feature installs the base mock transport and the features whose model
    // declares `transport: 'wrap'` wrap whatever is current, so `test`
    // must be added before them to sit at the base of the chain.
    def active(fname: String): Boolean = java.lang.Boolean.TRUE == featureOption(rootctx, fname, "active")
    val extend = new ArrayList[Feature]()
    option(rootctx, OPTION.get("extend")) match {
      case ext: JList[_] =>
        val it = ext.asInstanceOf[JList[Object]].iterator()
        while (it.hasNext) {
          it.next() match { case f: Feature => extend.add(f); case _ => }
        }
      case _ =>
    }
    val placed = new ArrayList[Feature]()
    option(rootctx, DERIVED.featureorder) match {
      case order: JList[_] =>
        val it = order.asInstanceOf[JList[Object]].iterator()
        while (it.hasNext) {
          val fname = it.next() match { case s: String => s; case _ => null }
          if (fname != null && active(fname)) {
            val f = Config.makeFeature(fname)
            // An active name with no generated class is legal when an
            // extend-supplied instance carries that name (station's adopt
            // path): the instance takes the slot the order gives its name.
            var carried: Feature = null
            if (f == null || fname != f.getName()) {
              val eit = extend.iterator()
              while (carried == null && eit.hasNext) {
                val ef = eit.next()
                if (fname == ef.getName()) carried = ef
              }
            }
            if (carried != null) {
              placed.add(carried)
              this.utility.featureAdd(this.rootctx, carried)
            }
            else if (f != null) this.utility.featureAdd(this.rootctx, f)
          }
        }
      case _ =>
    }

    // An extend feature is active by its option, else by its own flag.
    val xit = extend.iterator()
    while (xit.hasNext) {
      val f = xit.next()
      var seen = false
      val pit = placed.iterator()
      while (pit.hasNext) if (pit.next() eq f) seen = true
      val on = featureOption(rootctx, f.getName(), "active") match {
        case b: java.lang.Boolean => b.booleanValue
        case _ => f.getActive()
      }
      if (!seen && on) this.utility.featureAdd(this.rootctx, f)
    }

    // Base features init first, then the check of a bare request wraps their
    // transport, then signers, wherever they sit in the order, then the rest.
    val cfgfeature = Helpers.toMapAny(config.get("feature"))
    def role(f: Feature): Object = {
      val fm = if (cfgfeature == null) null else Helpers.toMapAny(cfgfeature.get(f.getName()))
      if (fm == null) null else fm.get("transport")
    }
    val all = this.features.toArray(new Array[Feature](0)).toList
    val (signers, rest) = all.partition(f => "sign" == role(f))
    val at = rest.lastIndexWhere(f => "base" == role(f)) + 1
    for (f <- rest.take(at)) this.utility.featureInit(this.rootctx, f)
    this.utility.fetcher = Origin.bareGuard(this.utility.fetcher)
    for (f <- signers ++ rest.drop(at)) this.utility.featureInit(this.rootctx, f)

    this.utility.featureHook(this.rootctx, "PostConstruct")
  }

  // The options hold the credential; a printed client shows only its name.
  override def toString: String = this.getClass.getSimpleName + "(mode=" + this.mode + ")"

  def options(): JMap[String, Object] = Struct.clone(this._options) match {
    case m: JMap[_, _] => m.asInstanceOf[JMap[String, Object]]
    case _ => new LinkedHashMap[String, Object]()
  }

  def getUtility(): Utility = this.utility.copy()

  def getRootCtx(): Context = this.rootctx

  def prepare(fetchargs0: JMap[String, Object]): JMap[String, Object] = {
    val utility = this.utility
    val fetchargs = readArgs(fetchargs0)

    val ctxmap = new LinkedHashMap[String, Object]()
    ctxmap.put("opname", "prepare")
    ctxmap.put("ctrl", PrepareHeaders.directCtrl(fetchargs))
    val ctx = utility.makeContext(ctxmap, this.rootctx)
    ctx.out.put("direct", fetchargs)

    val path = Struct.getprop(fetchargs, "path") match { case s: String => s; case _ => "" }
    var method = Struct.getprop(fetchargs, "method") match { case s: String => s; case _ => "" }
    if ("" == method) method = "GET"
    method = method.toUpperCase(java.util.Locale.ROOT)

    if (!OptionUtility.allows(option(ctx, DERIVED.allowmethod), method)) {
      val allowMethod = OptionUtility.listText(option(ctx, OPTION.get("allow.method")))
      throw ctx.makeError("spec_method_allow",
        "Method \"" + method + "\" not allowed by SDK option " + OptionUtility.path("allow.method") +
          " value: \"" + allowMethod + "\"")
    }

    val params = SCALAPACKAGE.utility.Param.directParams(ctx, path,
      Helpers.toMapAny(Struct.getprop(fetchargs, "params")))
    val query = new LinkedHashMap[String, Object]()
    Option(Helpers.toMapAny(Struct.getprop(fetchargs, "query"))).foreach(passed => query.putAll(passed))

    val headers = utility.prepareHeaders(ctx)

    val base = option(ctx, OPTION.get("base"))
    val prefix = option(ctx, OPTION.get("path.prefix"))
    val suffix = option(ctx, OPTION.get("path.suffix"))

    val specmap = new LinkedHashMap[String, Object]()
    specmap.put("base", base match { case s: String => s; case _ => "" })
    specmap.put("prefix", prefix match { case s: String => s; case _ => "" })
    specmap.put("suffix", suffix match { case s: String => s; case _ => "" })
    specmap.put("path", path)
    specmap.put("method", method)
    specmap.put("params", params)
    specmap.put("query", query)
    specmap.put("headers", headers)
    specmap.put("body", Struct.getprop(fetchargs, "body", null))
    specmap.put("step", "start")
    ctx.spec = new Spec(specmap)

    // A raw request has no point to declare its response type, so it asks
    // for the JSON it reads: an API that negotiates on Accept otherwise
    // answers in its own default format. A caller's own accept wins.
    if (!ctx.spec.headers.keySet().stream().anyMatch(k => "accept".equalsIgnoreCase(k))) {
      ctx.spec.headers.put("accept", "application/json")
    }

    utility.prepareAuth(ctx)

    utility.makeFetchDef(ctx)
  }

  // Raw endpoint access is operator-controllable, like every entity op.
  // Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
  // either one reaches the same endpoint.
  def direct(fetchargs0: JMap[String, Object]): JMap[String, Object] = {
    if (!opAllowed("direct")) opDenied("direct")
    else rawRequest(fetchargs0)
  }

  // Is this raw-access op permitted by the SDK's allow.op option?
  private def opAllowed(op: String): Boolean =
    OptionUtility.allows(option(this.rootctx, DERIVED.allowop), op)

  private def opDenied(op: String): JMap[String, Object] = {
    val allow = OptionUtility.listText(option(this.rootctx, OPTION.get("allow.op")))
    val out = new LinkedHashMap[String, Object]()
    out.put("ok", java.lang.Boolean.FALSE)
    out.put("err", new SdkError(op + "_allow",
      "ProjectNameSDK: " + op + ": operation not allowed by" +
        " SDK option " + OptionUtility.path("allow.op") + " value: \"" + allow + "\"", null))
    out
  }

  // Raw GraphQL access: the pressure valve that makes the generated surface's
  // deliberate omissions (per-call selection sets, typed filter builders,
  // batching, subscriptions) livable — the whole schema stays reachable.
  //
  // Thin wrapper over the same prepare/fetch path direct uses, with the one
  // thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200
  // as a top-level `errors` array, so status alone would report a failed
  // query as ok.
  //
  // NOTE: like direct, this bypasses the feature pipeline: no feature
  // hook runs on this path.
  def graphql(
    query: String,
    variables: JMap[String, Object] = null,
    ctrl: JMap[String, Object] = null,
  ): JMap[String, Object] = {
    if (!opAllowed("graphql")) opDenied("graphql")
    else {
      val headers = new LinkedHashMap[String, Object]()
      headers.put("content-type", "application/json")

      val body = new LinkedHashMap[String, Object]()
      body.put("query", query)
      body.put("variables",
        if (variables == null) new LinkedHashMap[String, Object]() else variables)

      val fetchargs = new LinkedHashMap[String, Object]()
      fetchargs.put("method", "POST")
      fetchargs.put("headers", headers)
      fetchargs.put("body", body)
      fetchargs.put("ctrl",
        if (ctrl == null) new LinkedHashMap[String, Object]() else ctrl)

      val res = rawRequest(fetchargs)

      // Errors are read BEFORE any status check: a GraphQL parse or
      // validation failure comes back as HTTP 400 carrying the standard
      // { errors: [...] } body, and the raw path represents a non-2xx as
      // ok:false with no err — so returning early on status would discard
      // the server's own diagnostics, which are the only useful part of that
      // response.
      Struct.getpath(res, java.util.List.of("data", "errors")) match {
        case errors: JList[_] if !errors.isEmpty =>
          val msg = Struct.getprop(errors.get(0), "message") match {
            case m: String if m.nonEmpty => m
            case _ => "graphql error"
          }
          val failed = new SdkError(Graphql.errorCode(errors.get(0).asInstanceOf[Object]),
            "ProjectNameSDK: graphql: " + msg, this.rootctx)
          failed.status = res.get("status").asInstanceOf[java.lang.Integer]
          res.put("ok", java.lang.Boolean.FALSE)
          res.put("err", cleanErr(this.rootctx, failed))
          res.put("graphql", errors.asInstanceOf[Object])
        case _ =>
      }

      res
    }
  }

  // A raw request's arguments, or the error that names one it cannot read.
  private def readArgs(passed: JMap[String, Object]): JMap[String, Object] =
    try Plain.directArgs(passed)
    catch { case err: IllegalArgumentException =>
      val ctxmap = new LinkedHashMap[String, Object]()
      ctxmap.put("opname", "prepare")
      throw this.utility.makeContext(ctxmap, this.rootctx).makeError("request_args_invalid", err.getMessage)
    }

  // Ungated request path shared by direct and graphql, each of which checks
  // its own allow.op token first. Private, rather than a flag on fetchargs: a
  // caller-supplied marker would let anyone opt straight back out of the gate
  // by passing it.
  private def rawRequest(fetchargs0: JMap[String, Object]): JMap[String, Object] = {
    val utility = this.utility

    val out = new LinkedHashMap[String, Object]()

    var fetchargs: JMap[String, Object] = null
    val fetchdef =
      try { fetchargs = readArgs(fetchargs0); this.prepare(fetchargs) }
      catch { case NonFatal(err) =>
        out.put("ok", java.lang.Boolean.FALSE); out.put("err", cleanErr(this.rootctx, err)); return out
      }

    val ctxmap = new LinkedHashMap[String, Object]()
    ctxmap.put("opname", "direct")
    ctxmap.put("ctrl", PrepareHeaders.directCtrl(fetchargs))
    val ctx = utility.makeContext(ctxmap, this.rootctx)
    ctx.out.put("direct", fetchargs)

    val url = fetchdef.get("url")
    val fetched =
      try utility.fetcher(ctx, url match { case s: String => s; case _ => "" }, fetchdef)
      catch { case NonFatal(err) =>
        out.put("ok", java.lang.Boolean.FALSE); out.put("err", cleanErr(ctx, err)); return out
      }

    if (fetched == null) {
      out.put("ok", java.lang.Boolean.FALSE)
      out.put("err", ctx.makeError("direct_no_response", "response: undefined"))
      return out
    }

    fetched match {
      case fm0: JMap[_, _] =>
        val fm = fm0.asInstanceOf[JMap[String, Object]]
        val status = Helpers.toInt(Struct.getprop(fm, "status"))
        val headers = Struct.getprop(fm, "headers", null)

        var contentLength = ""
        headers match {
          case hm: JMap[_, _] =>
            val cl = hm.asInstanceOf[JMap[String, Object]].get("content-length")
            if (cl != null) contentLength = String.valueOf(cl)
          case _ =>
        }
        val noBody = status == 204 || status == 304 || "0" == contentLength
        val events = Media.isEventStream(status, headers)

        var jsonData: Object = null
        var bodyErr: RuntimeException = null
        if (!noBody) {
          var thrown: RuntimeException = null
          Struct.getprop(fm, "json") match {
            case jf: Supplier[_] if Response.hasBody(fm) =>
              try jsonData = jf.asInstanceOf[Supplier[Object]].get()
              catch { case e: RuntimeException => thrown = e }
            case _ =>
          }
          val body = Struct.getprop(fm, "body")
          if ((thrown != null || java.lang.Boolean.TRUE == Struct.getprop(fm, "unreadable")) &&
              !(events && body.isInstanceOf[String])) {
            val failed = if (status >= 200 && status < 300) null else ctx.makeError(
              "request_status", "request: " + status + ": " + Struct.getprop(fm, "statusText", ""))
            val sent = fetchdef.get("headers")
            bodyErr =
              if (thrown == null) Response.unreadableBody(ctx, status, headers, body, sent, failed)
              else Response.bodyError(ctx, status, headers, sent, failed, thrown)
          }
        }

        out.put("ok", java.lang.Boolean.valueOf(bodyErr == null && status >= 200 && status < 300))
        out.put("status", java.lang.Integer.valueOf(status))
        out.put("headers", headers)
        out.put("data", jsonData)
        // Bytes are not text: decoding them would invent characters.
        val text: Object = if (noBody) "" else Struct.getprop(fm, "body")
        val bytes = Response.isBinaryResponse(null, Response.headerValue(headers, "content-type"))
        if (text.isInstanceOf[String] && !bytes) {
          out.put("text", text)
          if (events && jsonData == null) out.put("data", text)
        }
        bodyErr match {
          case coded: SdkError => coded.status = status
          case _ =>
        }
        if (bodyErr != null) out.put("err", cleanErr(ctx, bodyErr))
        // No reader is handed on: a body direct() did not read is let go.
        SCALAPACKAGE.utility.Fetcher.closeBody(fm)
        out
      case _ =>
        out.put("ok", java.lang.Boolean.FALSE)
        out.put("err", ctx.makeError("direct_invalid", "invalid response type"))
        out
    }
  }

  // A raw request returns its error rather than passing it through makeError.
  private def cleanErr(ctx: Context, err: Throwable): Object = this.utility.clean(ctx, err) match {
    case t: Throwable => t
    case _ => err
  }
}

object SdkClient {
  // Builds SDK options with the test feature enabled (shared by testSDK).
  def testOptions(testopts: JMap[String, Object], sdkopts: JMap[String, Object]): JMap[String, Object] = {
    val sopts: JMap[String, Object] =
      if (sdkopts == null) new LinkedHashMap[String, Object]()
      else Struct.clone(sdkopts).asInstanceOf[JMap[String, Object]]

    val topts: JMap[String, Object] =
      if (testopts == null) new LinkedHashMap[String, Object]()
      else Struct.clone(testopts).asInstanceOf[JMap[String, Object]]
    topts.put("active", java.lang.Boolean.TRUE)

    Struct.setpath(sopts, OptionUtility.path("feature") + ".test", new LinkedHashMap[String, Object]())
    topts.forEach((key, value) => Struct.setpath(sopts, OptionUtility.featurePath("test", key), value))
    sopts
  }
}
