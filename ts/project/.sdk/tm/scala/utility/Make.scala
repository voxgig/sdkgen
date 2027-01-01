package SCALAPACKAGE.utility

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import java.util.Objects
import scala.jdk.CollectionConverters._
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
      case e: SdkError =>
        sdkErr.resume = Clean.clean(ctx, e.resume)
        sdkErr.timeout = Helpers.toMapAny(Clean.clean(ctx, e.timeout))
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
  // the call's argument, the entity's selector or what a handle's call takes.
  private def pointHas(ctx: Context, reqselector: JMap[String, Object], selector: JMap[String, Object],
    point: JMap[String, Object], key: String): Boolean =
    if (ParamDef.list(point).exists(pd => key == pd.name)) Param.paramValue(ctx, point, key) != null
    else Struct.getprop(reqselector, key, null) != null || Struct.getprop(selector, key, null) != null ||
      Seq("query", "header", "cookie").exists(kind => Param.declaredArgs(point, kind).exists(arg =>
        key == Struct.getprop(arg, "name", null) && Param.handleArg(ctx, point, kind, arg) != null))

  // Whether the call gives what another point asks for beyond all this one does.
  private def pointOutdone(ctx: Context, reqselector: JMap[String, Object],
    point: JMap[String, Object]): Boolean =
    Struct.getprop(Struct.getprop(point, "select", null), "unless", null) match {
      case others: JList[_] => others.asScala.exists {
        case names: JList[_] => names.asScala.forall(name =>
          pointHas(ctx, reqselector, null, point, String.valueOf(name)))
        case _ => false
      }
      case _ => false
    }

  // How many of a point's path parameters the call's own argument names,
  // under the parameter's name or the point's alias for it.
  private def pointNamed(reqselector: JMap[String, Object], point: JMap[String, Object]): Int =
    ParamDef.list(point).count { pd =>
      val akey = if (pd.name == null) "" else Param.alias(point, pd.name)
      pd.name != null && (Struct.getprop(reqselector, pd.name, null) != null ||
        ("" != akey && Struct.getprop(reqselector, akey, null) != null))
    }

  private def actionOf(point: JMap[String, Object]): Object =
    Struct.getprop(Helpers.toMapAny(Struct.getprop(point, "select")), "$action", null)

  // The select.exist keys that the points of an action ask for and no one gives.
  private def absent(ctx: Context, reqselector: JMap[String, Object], selector: JMap[String, Object],
    acting: Seq[JMap[String, Object]]): Seq[String] =
    acting.flatMap(cand => Struct.getprop(Helpers.toMapAny(Struct.getprop(cand, "select")), "exist") match {
      case exist: JList[_] => exist.asScala.toSeq.map(key => String.valueOf(key))
        .filterNot(key => pointHas(ctx, reqselector, selector, cand, key))
      case _ => Nil
    }).distinct

  // select.exist can list more than the params needed to pick a point, so
  // nothing matches: a call without an action falls back to the entity's own
  // route, as generation does, and only to one that the call can fill.
  private def fallback(ctx: Context, points: Seq[JMap[String, Object]], reqselector: JMap[String, Object],
    selector: JMap[String, Object]): JMap[String, Object] = {
    val called = "Operation \"" + ctx.op.name + "\""
    // A link that a record or a token holds needs no request, so no route.
    val held = ctx.transfer != null && java.lang.Boolean.TRUE == ctx.transfer.get("held")

    val action = Struct.getprop(reqselector, "$action", null)
    if (action != null) {
      val acting = points.filter(cand => Objects.equals(action, actionOf(cand)))
      if (acting.isEmpty) {
        throw ctx.makeError("point_action_invalid",
          called + " action \"" + Struct.stringify(action) + "\" is not valid.")
      }
      if (!held) {
        throw ctx.makeError("point_no_match", called + " action \"" + Struct.stringify(action) +
          "\" has no endpoint whose required fields are all given (missing: " +
          absent(ctx, reqselector, selector, acting).mkString(", ") + ").")
      }
      return acting.head
    }

    val plain = points.filter(cand => actionOf(cand) == null)
    if (plain.isEmpty) {
      throw ctx.makeError("point_action_required",
        called + " has only action endpoints; pass $action to choose one.")
    }
    val fillable = plain.filter(cand => held || unfilled(ctx, cand).isEmpty)
    if (fillable.isEmpty) {
      throw ctx.makeError("point_no_match", called + " has no endpoint whose path parameters are all given " +
        "(missing: " + unfilled(ctx, ownPoint(plain)).mkString(", ") + ").")
    }
    ownPoint(fillable)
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

    val allowop = OptionUtility.option(ctx, OptionUtility.DERIVED.allowop)
    for (held <- Helpers.opsHeld(ctx)) {
      if (!Helpers.opKeys(ctx, held).stream().anyMatch(key => OptionUtility.allows(allowop, key))) {
        val allowOp = OptionUtility.listText(OptionUtility.option(ctx, OptionUtility.OPTION.get("allow.op")))
        throw ctx.makeError("point_op_allow",
          "Operation \"" + held.op + (if (held.action == null) "" else ":" + held.action) +
            "\" not allowed by SDK option " + OptionUtility.path("allow.op") + " value: \"" + allowOp + "\"")
      }
    }

    if (op.points.isEmpty) {
      throw ctx.makeError("point_no_points", "Operation \"" + op.name + "\" has no endpoint definitions.")
    }

    val points = (if (ctx.transfer == null) null else ctx.transfer.get("linking")) match {
      case linking: Function1[_, _] =>
        op.points.asScala.toSeq.filter(linking.asInstanceOf[JMap[String, Object] => Boolean])
      case _ => op.points.asScala.toSeq
    }

    val reqselector: JMap[String, Object] = if ("data" == op.input) ctx.reqdata else ctx.reqmatch
    val selector: JMap[String, Object] = if ("data" == op.input) ctx.data else ctx.matchData

    // A lone point still needs the call's action to agree with its own; the
    // selection below refuses a mismatch either way.
    if (points.size == 1 && Objects.equals(Struct.getprop(reqselector, "$action", null), actionOf(points.head))) {
      ctx.point = points.head
    } else {
      // Of the points the call satisfies, the one whose path it names most
      // closely; the first of equals.
      var point: JMap[String, Object] = null
      var best = -1
      for (cand <- points) {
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

        if (found && !pointOutdone(ctx, reqselector, cand)) {
          val score = pointNamed(reqselector, cand)
          if (best < score) { point = cand; best = score }
        }
      }
      if (best < 0) point = fallback(ctx, points, reqselector, selector)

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

object MakeFetchDef {
  def makeFetchDef(ctx: Context): JMap[String, Object] = {
    val spec = ctx.spec
    if (spec == null) throw ctx.makeError("fetchdef_no_spec", "Expected context spec property to be defined.")

    if (ctx.result == null) ctx.result = new Result(new LinkedHashMap[String, Object]())

    spec.step = "prepare"

    // A hook may have set these.
    spec.params = Helpers.toMapAny(Plain.plain(spec.params))
    spec.query = Helpers.toMapAny(Plain.plain(spec.query))
    refuseTextless(ctx, spec)

    val url = ctx.utility.makeUrl(ctx)
    spec.url = url
    dropUnusedType(ctx, spec)

    val fetchdef = new LinkedHashMap[String, Object]()
    fetchdef.put("url", url)
    fetchdef.put("method", spec.method)
    fetchdef.put("headers", spec.headers)
    if (ctx.ctrl != null && ctx.ctrl.signal != null) fetchdef.put("signal", ctx.ctrl.signal)

    val transfer = Transfer.transferOf(ctx)
    if (transfer != null) {
      fetchdef.put("transfer", transfer)
      // The core read asks for the bytes as stored; the feature's own read
      // sets its headers itself.
      if ("read" == transfer.get("direction") && !transfer.get("receive").isInstanceOf[Function2[_, _, _]]) {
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
        planBody(ctx, plan, fetchdef, ctx.transfer)
      case null =>
      case body =>
        fetchdef.put("body",
          try Media.requestBody(ctx.point, body)
          catch {
            case err: IllegalArgumentException =>
              // The error holds a copy of the body, which one that holds itself would never end.
              spec.body = Plain.bodyForm(body)
              throw ctx.makeError("request_body_encode", err.getMessage)
          })
    }

    fetchdef
  }

  // A value that the URL or a header has no text for is refused by the name its
  // call gives it. A GraphQL operation's parameters travel in its body.
  private def refuseTextless(ctx: Context, spec: Spec): Unit = {
    def refuse(name: String, value: Object, deep: Boolean): Unit = {
      val refusal = Plain.textless(value, name, deep)
      if (refusal != null) {
        // The error holds a copy of the headers, which one that holds itself would never end.
        spec.headers = Helpers.toMapAny(Plain.plain(spec.headers))
        throw ctx.makeError("request_param_encode", refusal)
      }
    }
    def refuseEach(held: JMap[String, Object], callName: String => String): Unit =
      if (held != null) held.forEach((name, value) => refuse(callName(name), value, false))

    if ("graphql" != Struct.getprop(ctx.point, "kind")) {
      refuseEach(spec.params, name => Param.givenName(ctx, name, Param.alias(ctx.point, name)))
    }
    if (spec.query != null) spec.query.forEach((wire, value) => {
      val arg = Param.queryArg(ctx.point, wire)
      val name = Struct.getprop(arg, "name", null) match {
        case text: String => text
        case _ => wire
      }
      refuse(Param.givenName(ctx, name, wire), value, "deepObject" == Struct.getprop(arg, "style", null))
    })
    for (kind <- Seq("header", "cookie"); (name, _, value, _) <- PrepareHeaders.carriedArgs(ctx, kind)) {
      refuse(name, value, false)
    }
    refuseEach(PrepareHeaders.ownHeaders(ctx), name => name)
    refuseEach(spec.headers, name => name)
  }

  // A server may refuse a content type without a body. None does for a GET or a
  // HEAD, which keep the client's, and a call that passes a type itself keeps it.
  private def dropUnusedType(ctx: Context, spec: Spec): Unit = {
    val bare = null == spec.body && "GET" != spec.method && "HEAD" != spec.method
    if (bare && spec.headers != null &&
      !PrepareHeaders.ownNames(ctx).contains(PrepareHeaders.placed("header", "content-type"))) {
      PrepareHeaders.dropHeaders(spec.headers, Seq("content-type"))
    }
  }

  // A body streamed from its sources: sized where every part is, and opened
  // again for another attempt only where every source can be read again.
  def planBody(ctx: Context, plan: BodyPlan, fetchdef: JMap[String, Object],
      transfer: JMap[String, Object]): Unit = {
    fetchdef.put("body", plan.open(ctx, transfer))
    val headers = new LinkedHashMap[String, Object]()
    Helpers.toMapAny(fetchdef.get("headers")) match {
      case null =>
      case hm => hm.forEach((k, v) => if ("content-length" != k.toLowerCase(java.util.Locale.ROOT)) headers.put(k, v))
    }
    if (0 <= plan.size) headers.put("content-length", String.valueOf(plan.size))
    fetchdef.put("headers", headers)
    if (plan.replayable) {
      val reopen: java.util.function.Supplier[java.io.InputStream] = () => plan.open(ctx, transfer)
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

    val url = fetchdef.get("url") match { case s: String => s; case _ => "" }
    val ask = () => utility.fetcher(ctx, url, fetchdef)
    var fetched: Object = null
    var fetchErr: RuntimeException = null
    try {
      if (ctx.ctrl.cancelled) throw ctx.makeError("request_aborted", "request aborted")
      fetched = (if (ctx.ctrl.transfer == null) null else ctx.ctrl.transfer.get("ready")) match {
        case ready: Transfer.Ready => ready.ask(ctx, spec.method, ask)
        case _ => ask()
      }
    }
    catch { case err: RuntimeException => fetchErr = err }
    finally spec.body match {
      case plan: BodyPlan => plan.release()
      case _ =>
    }

    // A source that failed while the transport read it says why; the
    // transport's own report names only itself.
    if (fetchErr != null) {
      response.err = abortError(ctx, spec.body match {
        case plan: BodyPlan if plan.failure != null => plan.refusal(ctx)
        case _ => fetchErr
      })
    }
    else if (fetched == null) {
      val resmap = new LinkedHashMap[String, Object]()
      resmap.put("err", ctx.makeError("request_no_response", "response: undefined"))
      response = new Response(resmap)
    } else fetched match {
      case m: JMap[_, _] =>
        ctx.out.put("answerUrl", m.get("url") match {
          case landed: String if landed.nonEmpty => landed
          case _ => url
        })
        Transfer.registerLocation(ctx, url, m)
        response = new Response(m.asInstanceOf[JMap[String, Object]])
      case _ => response.err = ctx.makeError("request_invalid_response", "response: invalid type")
    }

    spec.step = "postrequest"
    ctx.response = response
    response
  }

  // A request that failed once its signal was done failed because of it, whatever
  // the transport threw for it.
  def abortError(ctx: Context, err: RuntimeException): RuntimeException =
    if (ctx.ctrl.cancelled) ctx.makeError("request_aborted", "request aborted") else err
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

    try {
      utility.resultBasic(ctx)
      utility.resultHeaders(ctx)
      utility.resultBody(ctx)

      // GraphQL reports failures as a top-level `errors` array under HTTP
      // 200, so resultBasic's status check never sees them. Lift them here,
      // before the response transform tries to unwrap data that is not there.
      utility.graphqlErrors(ctx)

      utility.transformResponse(ctx)

      // A transfer that goes on from what this answer holds, such as a link.
      (if (ctx.ctrl.transfer == null) null else ctx.ctrl.transfer.get("answered")) match {
        case answered: Function1[_, _] if result.err == null =>
          answered.asInstanceOf[Context => Unit](ctx)
        case _ =>
      }
    }
    catch { case err: RuntimeException => throw MakeRequest.abortError(ctx, err) }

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

    // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
    val path = if (spec.path == null) "" else spec.path
    val route = partUrl(path)._1
    var tail = path.substring(route.length)
    val joinParts = new ArrayList[Object]()
    joinParts.add(spec.base)
    joinParts.add(spec.prefix)
    joinParts.add(route)
    joinParts.add(spec.suffix)
    var url = Struct.join(joinParts, "/", true)
    if (spec.followed) {
      url = spec.base + "/" + (if (spec.base.isEmpty) route.dropWhile(_ == '/') else route.stripPrefix("/"))
    }

    // A route ending in a slash keeps it, as defined or as passed to direct(), for
    // Django, and a host with no path takes /, or luasocket reads a query as the host.
    // A followed link keeps its own ending, whatever the route's.
    val orig = if (spec.followed || ctx.point == null) null else Struct.getprop(ctx.point, "orig", null)
    val slashed = (orig match {
      case o: String => partUrl(o)._1.endsWith("/")
      case _ => false
    }) || route.endsWith("/")
    if (slashed && (spec.suffix == null || spec.suffix.isEmpty) && !url.endsWith("/")) {
      url = url + "/"
    }
    val authority = url.indexOf("://")
    if (0 < authority && !url.substring(authority + 3).exists(c => 0 <= "/?#".indexOf(c))) {
      url = url + "/"
    }

    val handled = Param.throughHandle(ctx)
    val resmatch = new LinkedHashMap[String, Object]()
    if (handled && ctx.matchData != null) resmatch.putAll(ctx.matchData)

    // Sent with the request, never recorded as the entity's match.
    val authquery: JList[String] =
      if (spec.authquery == null) new java.util.ArrayList[String]() else spec.authquery

    val pit = Struct.items(spec.params).iterator()
    while (pit.hasNext) {
      val item = pit.next()
      val key = item.get(0) match { case s: String => s; case _ => "" }
      val v = item.get(1)
      val sent = simpleItems(v)
      if (sent.nonEmpty) {
        // A whole . or .. in the route is a dot segment, which moves the request to another one.
        val text = sent.map(each => escText(each)).mkString(",")
        if (url.contains("{" + key + "}") && (text == "." || text == "..")) {
          throw ctx.makeError("url_param_invalid", "URL path parameter " + key + " cannot be \"" + text + "\".")
        }
        val placeholder = "\\{" + Struct.escre(key) + "\\}"
        val fill = java.util.regex.Matcher.quoteReplacement(text)
        url = url.replaceAll(placeholder, fill)
        tail = tail.replaceAll(placeholder, fill)
        resmatch.put(key, v)
      }
    }

    // A placeholder left in the route would send the request to the wrong route.
    // The base's own placeholders are server variables, resolved with the options.
    val base = if (null == spec.base) "" else spec.base.replaceAll("/+$", "")
    val unfilled = "\\{[^{}/]+\\}".r.findAllIn(url.stripPrefix(base) + tail).toList
    if (unfilled.nonEmpty) {
      throw ctx.makeError("url_param_missing", "URL path has no value for " + unfilled.mkString(", ") + ".")
    }

    val (_, own, fragment) = partUrl(tail)
    url += own
    var qsep = if (own.isEmpty) "?" else if (own.endsWith("?") || own.endsWith("&")) "" else "&"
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
        if (!handled && !authquery.contains(key)) resmatch.put(key, v)
      }
    }

    result.resmatch = resmatch
    url + fragment
  }

  // A URL's or a path's route, its query with the ?, and its fragment with the #.
  def partUrl(url: String): (String, String, String) = {
    val (bare, fragment) = url.span(_ != '#')
    val (route, query) = bare.span(_ != '?')
    (route, query, fragment)
  }

  private val QueryDelimiter =
    Map("spaceDelimited" -> "%20", "pipeDelimited" -> "%7C", "tabDelimited" -> "%09")

  // The simple style of a path or a header: a list's items, or a map's names and values in turn.
  def simpleItems(v: Object): Seq[Object] = (v match {
    case list: JList[_] => list.toArray.toSeq
    case map: JMap[_, _] => Struct.items(map).toArray(Array.empty[JList[Object]]).toSeq
      .filter(pair => pair.get(1) != null).flatMap(pair => pair.toArray.toSeq)
    case _ => Seq(v)
  }).filter(_ != null)

  private def escText(v: Object): String = if (v == null) "" else Struct.escurl(Plain.wireText(v))

  // What a name of a deepObject's map holds: a list of plain values is one text,
  // with commas, and a null an empty one.
  private def deepHeld(v: Object): Object = v match {
    case null => ""
    case _ if Plain.isFlat(v) =>
      val items = simpleItems(v)
      if (items.isEmpty) null else items.map(Plain.wireText).mkString(",")
    case _ => v
  }

  // A query value as its parameter's style and explode send it, where OpenAPI's
  // default is form and exploded. An empty list or map sends nothing.
  private def queryPairs(ctx: Context, key: String, v: Object): Seq[String] = {
    val isList = Struct.islist(v)
    val isMap = Struct.ismap(v)
    if (!isList && !isMap) return Seq(escText(key) + "=" + escText(v))
    // A name that a followed link repeats goes out as the link has it.
    val arg = if (ctx.spec.followed) null else Param.queryArg(ctx.point, key)
    val style = Struct.getprop(arg, "style") match {
      case s: String => s
      case _ => "form"
    }
    val explode = Struct.getprop(arg, "explode") match {
      case b: java.lang.Boolean => b.booleanValue
      case _ => "form" == style
    }
    if ("deepObject" == style) {
      val held =
        if (isList) Binary.deepPairs(key, v)
        else Struct.items(v).asScala.toSeq.flatMap { item =>
          Binary.deepPairs(key + "[" + item.get(0) + "]", deepHeld(item.get(1)))
        }
      return held.map { case (name, item) => escText(name) + "=" + escText(item) }
    }
    val pairs = scala.collection.mutable.ArrayBuffer[String]()
    val parts = scala.collection.mutable.ArrayBuffer[String]()
    val it = Struct.items(v).iterator()
    while (it.hasNext) {
      val item = it.next()
      val k = item.get(0) match { case s: String => s; case _ => "" }
      val iv = item.get(1)
      if (explode) pairs += escText(if (isList) key else k) + "=" + escText(iv)
      else if (isList) parts += escText(iv)
      else {
        parts += escText(k)
        parts += escText(iv)
      }
    }
    if (parts.nonEmpty) pairs += escText(key) + "=" + parts.mkString(QueryDelimiter.getOrElse(style, ","))
    pairs.toSeq
  }
}
