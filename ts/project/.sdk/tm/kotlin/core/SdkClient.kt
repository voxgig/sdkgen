package KOTLINPACKAGE.core

import java.util.function.Supplier

import KOTLINPACKAGE.utility.Media
import KOTLINPACKAGE.utility.Option
import KOTLINPACKAGE.utility.bareGuard
import KOTLINPACKAGE.utility.directArgs
import KOTLINPACKAGE.utility.directCtrl
import KOTLINPACKAGE.utility.directParams
import KOTLINPACKAGE.utility.graphqlErrorCode
import KOTLINPACKAGE.utility.release
import KOTLINPACKAGE.utility.struct.Struct

/**
 * Shared client runtime for the ProjectName SDK. The generated
 * ProjectNameSDK class extends this with the API-specific entity accessors;
 * everything transport- and pipeline-related lives here so features and
 * utilities can reference a fixed type.
 */
@Suppress("UNCHECKED_CAST")
abstract class SdkClient(sdkopts: MutableMap<String, Any?>?) {

  var mode: String = "live"
  var features: MutableList<Feature> = mutableListOf()

  // Builds the file sources a binary field or a raw body takes.
  val binary: BinarySources = BinarySources(this)

  // The active binary feature, set by its init; every handle call is its.
  var binaryFeature: BinaryDelegate? = null

  // Signs a redirect hop the transport follows; set by a signing feature.
  var signer: ((Context, String, MutableMap<String, Any?>) -> MutableMap<String, Any?>)? = null

  // What the secrets feature resolved for a record, by the option's id; set by its init.
  var secrets: ((String) -> String)? = null

  protected val util: Utility = Utility()
  private val options: MutableMap<String, Any?>
  protected val rootctx: Context

  init {
    // The process-wide config (sdkgen rung L2): read-only on the request path,
    // so every client shares one rather than rebuilding it.
    val config = Config.sharedConfig()

    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["client"] = this
    ctxmap["utility"] = this.util
    ctxmap["config"] = config
    if (sdkopts != null) {
      ctxmap["options"] = sdkopts
    }
    ctxmap["shared"] = linkedMapOf<String, Any?>()

    this.rootctx = this.util.makeContext(ctxmap, null)

    this.options = this.util.makeOptions(this.rootctx)

    if (true == Option.featureOption(this.rootctx, "test", "active")) {
      this.mode = "test"
    }

    // A copy, as the context is the caller's to reach: the client reads its
    // table, and options() copies the map the table was read from.
    this.rootctx.options = Struct.clone(this.options) as MutableMap<String, Any?>

    // Add features in the resolved order (makeOptions puts an explicit list
    // order first, else defaults to test-first). Ordering matters: the `test`
    // feature installs the base mock transport and the features whose model
    // declares `transport: 'wrap'` wrap whatever is current, so `test`
    // must be added before them to sit at the base of the chain.
    val extend = (Option.option(this.rootctx, Option.OPTION["extend"]) as? List<*>)
      ?.filterIsInstance<Feature>() ?: listOf()
    val placed = mutableListOf<Feature>()
    val featureOrder = Option.option(this.rootctx, Option.DERIVED.featureorder)
    if (featureOrder is List<*>) {
      for (fnameObj in featureOrder) {
        val fname = fnameObj as? String
        if (fname == null || true != Option.featureOption(this.rootctx, fname, "active")) {
          continue
        }
        val f = Config.makeFeature(fname)
        // An active name with no generated class is legal when an
        // extend-supplied instance carries that name (station's adopt
        // path): the instance takes the slot the order gives its name.
        val carried = if (f.name == fname) null else extend.firstOrNull { it.name == fname }
        if (carried != null) {
          placed.add(carried)
          this.util.featureAdd(this.rootctx, carried)
        } else {
          this.util.featureAdd(this.rootctx, f)
        }
      }
    }

    // An extend feature is active by its option, else by its own flag.
    for (f in extend) {
      val fa = Option.featureOption(this.rootctx, f.name, "active")
      val on = if (fa is Boolean) fa else f.active
      if (placed.none { it === f } && on) {
        this.util.featureAdd(this.rootctx, f)
      }
    }

    // Base features init first, then the check of a bare request wraps their
    // transport, then signers, wherever they sit in the order, then the rest.
    val cfgfeature = Helpers.toMapAny(config["feature"])
    fun role(f: Feature): Any? = Helpers.toMapAny(cfgfeature?.get(f.name))?.get("transport")
    val rest = this.features.filter { "sign" != role(it) }
    val at = rest.indexOfLast { "base" == role(it) } + 1
    val signers = this.features.filter { "sign" == role(it) }
    for (f in rest.subList(0, at)) {
      this.util.featureInit(this.rootctx, f)
    }
    this.util.fetcher = bareGuard(this.util.fetcher)
    for (f in signers + rest.subList(at, rest.size)) {
      this.util.featureInit(this.rootctx, f)
    }

    this.util.featureHook(this.rootctx, "PostConstruct")
  }

  // The options hold the credential; a printed client shows only its name.
  override fun toString(): String {
    return this.javaClass.simpleName + "(mode=" + this.mode + ")"
  }

  fun options(): MutableMap<String, Any?> {
    val out = Struct.clone(this.options)
    if (out is MutableMap<*, *>) {
      return out as MutableMap<String, Any?>
    }
    return linkedMapOf()
  }

  fun getUtility(): Utility {
    return this.util.copy()
  }

  fun getRootCtx(): Context {
    return this.rootctx
  }

  fun prepare(fetchargsIn: MutableMap<String, Any?>?): MutableMap<String, Any?> {
    val utility = this.util

    val fetchargs = readArgs(fetchargsIn)

    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = "prepare"
    ctxmap["ctrl"] = directCtrl(fetchargs)
    val ctx = utility.makeContext(ctxmap, this.rootctx)
    ctx.out["direct"] = fetchargs

    val pathRaw = Struct.getprop(fetchargs, "path")
    val path = if (pathRaw is String) pathRaw else ""
    val methodRaw = Struct.getprop(fetchargs, "method")
    var method = if (methodRaw is String) methodRaw else ""
    if ("" == method) {
      method = "GET"
    }
    method = method.uppercase()

    if (!Option.allows(Option.option(ctx, Option.DERIVED.allowmethod), method)) {
      val allowMethod = Option.listText(Option.option(ctx, Option.OPTION["allow.method"]))
      throw ctx.makeError("spec_method_allow",
        "Method \"" + method + "\" not allowed by SDK option " + Option.path("allow.method") +
          " value: \"" + allowMethod + "\"")
    }

    val params = directParams(ctx, path, Helpers.toMapAny(Struct.getprop(fetchargs, "params")))
    val query = LinkedHashMap(Helpers.toMapAny(Struct.getprop(fetchargs, "query")).orEmpty())

    val headers = utility.prepareHeaders(ctx)

    val base = Option.option(ctx, Option.OPTION["base"])
    val prefix = Option.option(ctx, Option.OPTION["path.prefix"])
    val suffix = Option.option(ctx, Option.OPTION["path.suffix"])

    val specmap = linkedMapOf<String, Any?>()
    specmap["base"] = if (base is String) base else ""
    specmap["prefix"] = if (prefix is String) prefix else ""
    specmap["suffix"] = if (suffix is String) suffix else ""
    specmap["path"] = path
    specmap["method"] = method
    specmap["params"] = params
    specmap["query"] = query
    specmap["headers"] = headers
    specmap["body"] = Struct.getprop(fetchargs, "body", null)
    specmap["step"] = "start"
    ctx.spec = Spec(specmap)

    // A raw request has no point to declare its response type, so it asks
    // for the JSON it reads: an API that negotiates on Accept otherwise
    // answers in its own default format. A caller's own accept wins.
    if (ctx.spec!!.headers.keys.none { "accept".equals(it, ignoreCase = true) }) {
      ctx.spec!!.headers["accept"] = "application/json"
    }

    utility.prepareAuth(ctx)

    return utility.makeFetchDef(ctx)
  }

  // Raw endpoint access is operator-controllable, like every entity op.
  // Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
  // either one reaches the same endpoint.
  fun direct(fetchargsIn: MutableMap<String, Any?>?): MutableMap<String, Any?> {
    if (!opAllowed("direct")) {
      return opDenied("direct")
    }

    return rawRequest(fetchargsIn)
  }

  // Is this raw-access op permitted by the SDK's allow.op option?
  private fun opAllowed(op: String): Boolean {
    return Option.allows(Option.option(this.rootctx, Option.DERIVED.allowop), op)
  }

  private fun opDenied(op: String): MutableMap<String, Any?> {
    val allow = Option.listText(Option.option(this.rootctx, Option.OPTION["allow.op"]))
    val out = linkedMapOf<String, Any?>()
    out["ok"] = false
    out["err"] = SdkError(op + "_allow",
      "ProjectNameSDK: " + op + ": operation not allowed by" +
        " SDK option " + Option.path("allow.op") + " value: \"" + allow + "\"", null)
    return out
  }

  // Raw GraphQL access: the pressure valve that makes the generated
  // surface's deliberate omissions (per-call selection sets, typed filter
  // builders, batching, subscriptions) livable — the whole schema stays
  // reachable.
  //
  // Thin wrapper over the same prepare/fetch path direct uses, with the one
  // thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200
  // as a top-level `errors` array, so status alone would report a failed
  // query as ok.
  //
  // NOTE: like direct, this bypasses the feature pipeline: no feature
  // hook runs on this path.
  @JvmOverloads
  fun graphql(
    query: String,
    variables: MutableMap<String, Any?>? = null,
    ctrl: MutableMap<String, Any?>? = null,
  ): MutableMap<String, Any?> {
    if (!opAllowed("graphql")) {
      return opDenied("graphql")
    }

    val res = rawRequest(linkedMapOf<String, Any?>(
      "method" to "POST",
      "headers" to linkedMapOf<String, Any?>(
        "content-type" to "application/json"),
      "body" to linkedMapOf<String, Any?>(
        "query" to query,
        "variables" to (variables ?: linkedMapOf<String, Any?>())),
      "ctrl" to (ctrl ?: linkedMapOf<String, Any?>()),
    ))

    // Errors are read BEFORE any status check: a GraphQL parse or validation
    // failure comes back as HTTP 400 carrying the standard { errors: [...] }
    // body, and the raw path represents a non-2xx as ok:false with no err —
    // so returning early on status would discard the server's own
    // diagnostics, which are the only useful part of that response.
    val errors = Struct.getpath(res, listOf("data", "errors")) as? List<Any?>

    if (null != errors && errors.isNotEmpty()) {
      val m = Struct.getprop(errors[0], "message") as? String
      val msg = if (m.isNullOrEmpty()) "graphql error" else m
      val failed = SdkError(graphqlErrorCode(errors[0]), "ProjectNameSDK: graphql: " + msg, this.rootctx)
      failed.status = res["status"] as Int
      res["ok"] = false
      res["err"] = this.util.clean(this.rootctx, failed)
      res["graphql"] = errors
    }

    return res
  }

  // A raw request's arguments, or the error that names one it cannot read.
  private fun readArgs(given: MutableMap<String, Any?>?): MutableMap<String, Any?> = try {
    directArgs(given)
  } catch (err: IllegalArgumentException) {
    throw this.util.makeContext(linkedMapOf("opname" to "prepare"), this.rootctx)
      .makeError("request_args_invalid", err.message ?: "")
  }

  // Ungated request path shared by direct and graphql, each of which checks
  // its own allow.op token first. Private, rather than a flag on fetchargs: a
  // caller-supplied marker would let anyone opt straight back out of the gate
  // by passing it.
  private fun rawRequest(
    fetchargsIn: MutableMap<String, Any?>?,
  ): MutableMap<String, Any?> {
    val utility = this.util

    val out = linkedMapOf<String, Any?>()

    // A raw request returns its failure rather than passing it through
    // makeError, so it is cleaned here.
    val fetchargs: MutableMap<String, Any?>
    val fetchdef: MutableMap<String, Any?>
    try {
      fetchargs = readArgs(fetchargsIn)
      fetchdef = this.prepare(fetchargs)
    } catch (err: RuntimeException) {
      out["ok"] = false
      out["err"] = utility.clean(this.rootctx, err)
      return out
    }

    val ctxmap = linkedMapOf<String, Any?>()
    ctxmap["opname"] = "direct"
    ctxmap["ctrl"] = directCtrl(fetchargs)
    val ctx = utility.makeContext(ctxmap, this.rootctx)
    ctx.out["direct"] = fetchargs

    val url = fetchdef["url"]
    val fetched: Any?
    try {
      fetched = utility.fetcher(ctx, if (url is String) url else "", fetchdef)
    } catch (err: RuntimeException) {
      out["ok"] = false
      out["err"] = utility.clean(ctx, err)
      return out
    }

    if (fetched == null) {
      out["ok"] = false
      out["err"] = ctx.makeError("direct_no_response", "response: undefined")
      return out
    }

    if (fetched is MutableMap<*, *>) {
      val fm = fetched as MutableMap<String, Any?>
      val status = Helpers.toInt(Struct.getprop(fm, "status"))
      val headers = Struct.getprop(fm, "headers", null)

      // No-body responses (204, 304) and explicit zero content-length
      // must skip JSON parsing — parsing an empty body errors.
      var contentLength = ""
      if (headers is MutableMap<*, *>) {
        val cl = (headers as MutableMap<String, Any?>)["content-length"]
        if (cl != null) {
          contentLength = cl.toString()
        }
      }
      val noBody = status == 204 || status == 304 || "0" == contentLength
      val events = Media.isEventStream(status, headers)

      var jsonData: Any? = null
      var bodyErr: RuntimeException? = null
      if (!noBody) {
        val jf = Struct.getprop(fm, "json")
        var thrown: RuntimeException? = null
        if (jf is Supplier<*> && Response.hasBody(fm)) {
          try {
            jsonData = (jf as Supplier<Any?>).get()
          } catch (e: RuntimeException) {
            thrown = e
          }
        }
        val body = Struct.getprop(fm, "body")
        if ((thrown != null || true == Struct.getprop(fm, "unreadable")) && !(events && body is String)) {
          val failed = if (status in 200..299) null else ctx.makeError(
            "request_status", "request: " + status + ": " + Struct.getprop(fm, "statusText", ""))
          val sent = fetchdef["headers"]
          bodyErr = if (thrown == null) Response.unreadableBody(ctx, status, headers, body, sent, failed)
            else Response.bodyError(ctx, status, headers, sent, failed, thrown)
        }
      }

      out["ok"] = bodyErr == null && status in 200..299
      out["status"] = status
      out["headers"] = headers
      out["data"] = jsonData
      // Bytes are not text: decoding them would invent characters.
      val text = if (noBody) "" else Struct.getprop(fm, "body")
      if (text is String &&
        !Response.isBinaryResponse(null, Response.headerValue(headers, "content-type"))) {
        out["text"] = text
        if (events && jsonData == null) {
          out["data"] = text
        }
      }
      if (bodyErr != null) {
        (bodyErr as? SdkError)?.status = status
        out["err"] = utility.clean(ctx, bodyErr)
      }
      // No reader is handed on: a body direct() did not read is let go.
      release(fm)
      return out
    }

    out["ok"] = false
    out["err"] = ctx.makeError("direct_invalid", "invalid response type")
    return out
  }

  companion object {
    /** Builds SDK options with the test feature enabled (shared by testSDK). */
    @JvmStatic
    fun testOptions(
      testopts: MutableMap<String, Any?>?,
      sdkopts: MutableMap<String, Any?>?,
    ): MutableMap<String, Any?> {
      val sopts = if (sdkopts == null) {
        linkedMapOf()
      } else {
        Struct.clone(sdkopts) as MutableMap<String, Any?>
      }

      val topts = if (testopts == null) {
        linkedMapOf<String, Any?>()
      } else {
        Struct.clone(testopts) as MutableMap<String, Any?>
      }
      topts["active"] = true

      Struct.setpath(sopts, Option.path("feature") + ".test", linkedMapOf<String, Any?>())
      for ((key, value) in topts) {
        Struct.setpath(sopts, Option.featurePath("test", key), value)
      }

      return sopts
    }
  }
}
