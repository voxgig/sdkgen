package SCALAPACKAGE.utility

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}
import SCALAPACKAGE.core._
import SCALAPACKAGE.utility.struct.Struct

object PreparePath {
  def preparePath(ctx: Context): String = {
    var parts: JList[Object] = null
    Struct.getprop(ctx.point, "parts") match { case l: JList[_] => parts = l.asInstanceOf[JList[Object]]; case _ => }
    if (parts == null) parts = new ArrayList[Object]()
    Struct.join(parts, "/", true)
  }
}

object PrepareMethod {
  // The API definition is authoritative: a POST-only or PATCH-based API
  // exposes `update` as POST or PATCH, not the PUT the op name implies.
  // Only fall back to the op-name convention when the point has no method.
  def prepareMethod(ctx: Context): String = Struct.getprop(ctx.point, "method") match {
    case s: String if s.nonEmpty => s.toUpperCase(java.util.Locale.ROOT)
    case _ => ctx.op.name match {
      case "create" => "POST"
      case "update" => "PUT"
      case "load" => "GET"
      case "list" => "GET"
      case "remove" => "DELETE"
      case "patch" => "PATCH"
      // No GET catch-all: an unrecognised op must fall through to the
      // allow.method gate, not be silently issued as a GET.
      case _ => ""
    }
  }
}

object PrepareParams {
  def prepareParams(ctx: Context): JMap[String, Object] = {
    val utility = ctx.utility

    val out = new LinkedHashMap[String, Object]()
    for (pd <- ParamDef.list(ctx.point)) {
      val v = utility.param(ctx, pd)
      if (v != null && pd.name != null && pd.name != "") out.put(pd.name, v)
    }
    out
  }
}

object PrepareQuery {
  def prepareQuery(ctx: Context): JMap[String, Object] = {
    val point = ctx.point
    var reqmatch = ctx.reqmatch
    if (reqmatch == null) reqmatch = new LinkedHashMap[String, Object]()

    val params: JList[Object] = new ArrayList[Object]()
    if (point != null) {
      Struct.getprop(point, "params") match { case l: JList[_] => params.addAll(l.asInstanceOf[JList[Object]]); case _ => }
      // A path parameter travels in the path. The generated config lists them
      // as args.params, which prepareParams reads; params is the older list.
      Struct.getpath(point, java.util.List.of("args", "params")) match {
        case l: JList[_] =>
          val pit = l.iterator()
          while (pit.hasNext) {
            Struct.getprop(pit.next(), "name") match { case s: String => params.add(s); case _ => }
          }
        case _ =>
      }
      // A header or cookie name leaves the query for the headers, and a field the point's body
      // declares leaves it for the body, unless a query parameter shares it: then both are sent.
      val declared = new ArrayList[Object]()
      Struct.getpath(point, java.util.List.of("args", "query")) match {
        case l: JList[_] => val dit = l.iterator(); while (dit.hasNext) declared.add(Struct.getprop(dit.next(), "name"))
        case _ =>
      }
      val located = Seq(Struct.getpath(point, java.util.List.of("args", "header")),
        Struct.getpath(point, java.util.List.of("args", "cookie"))).flatMap {
        case l: JList[_] => l.toArray.toSeq.map(ad => Struct.getprop(ad, "name"))
        case _ => Seq.empty
      }
      val fields = Struct.getprop(point, "fields") match { case l: JList[_] => l.toArray.toSeq; case _ => Seq.empty }
      (located ++ fields).foreach { case s: String if !declared.contains(s) => params.add(s); case _ => }
    }

    // A query parameter travels under the name the definition gives it, its
    // orig, which the model may have renamed for the caller.
    val wire = new LinkedHashMap[String, String]()
    if (point != null) {
      Struct.getpath(point, java.util.List.of("args", "query")) match {
        case l: JList[_] =>
          val qit = l.iterator()
          while (qit.hasNext) {
            val qd = qit.next()
            (Struct.getprop(qd, "name"), Struct.getprop(qd, "orig")) match {
              case (n: String, o: String) if o.nonEmpty => wire.put(n, o)
              case _ =>
            }
          }
        case _ =>
      }
    }

    val out = new LinkedHashMap[String, Object]()
    val it = Struct.items(reqmatch).iterator()
    while (it.hasNext) {
      val item = it.next()
      val key = item.get(0) match { case s: String => s; case _ => "" }
      val v = item.get(1)
      if (v != null && "$action" != key && !containsStr(params, key)) out.put(wire.getOrDefault(key, key), v)
    }

    // A create or update passes its query arguments in its data, and the
    // client's params option gives one the call does not.
    for ((name, orig, passed) <- Param.callArgs(ctx, "query") if !containsStr(params, name)) {
      val v = if (passed == null && out.get(orig) == null) Param.paramDefault(ctx, name, orig) else passed
      if (v != null) out.put(orig, v)
    }
    out
  }

  private def containsStr(list: JList[Object], s: String): Boolean = {
    val it = list.iterator()
    while (it.hasNext) {
      it.next() match { case v: String if v == s => return true; case _ => }
    }
    false
  }
}

object PrepareHeaders {
  def prepareHeaders(ctx: Context): JMap[String, Object] = {
    val own = Helpers.toMapAny(Struct.clone(OptionUtility.option(ctx, OptionUtility.OPTION.get("headers")))) match {
      case null => new LinkedHashMap[String, Object]()
      case m => m
    }

    // A call's own headers replace the client's of the same name, whatever its case.
    val call = if (ctx.ctrl == null) null else ctx.ctrl.headers
    if (call != null) {
      Clean.cleanAddSensitive(ctx, java.util.Collections.singletonMap("headers", call))
      call.forEach((name, value) => {
        dropHeaders(own, List(String.valueOf(name)))
        if (value != null) own.put(name, value)
      })
    }

    val out: JMap[String, Object] = Media.headers(ctx.point, own)

    // A header argument replaces a default of the same name, whatever its case.
    for ((_, wire, v) <- Param.callArgs(ctx, "header") if v != null) {
      dropHeaders(out, List(wire))
      out.put(lower(wire), Struct.stringify(v))
    }

    // A cookie argument travels in the cookie header, form serialized and
    // percent-encoded, replacing a cookie of the same name among those the
    // caller's headers already send.
    val sent = Param.callArgs(ctx, "cookie").filter { case (_, _, v) => v != null }
    if (sent.nonEmpty) {
      val names = sent.flatMap { case (_, wire, v) =>
        v match {
          case m: JMap[_, _] => Struct.keysof(m).toArray(Array.empty[String]).toSeq.map(k => Struct.escurl(k))
          case _ => Seq(wire)
        }
      }
      val kept = scala.collection.mutable.ArrayBuffer[String]()
      val it = out.entrySet().iterator()
      while (it.hasNext) {
        val e = it.next()
        if (e.getKey != null && "cookie" == e.getKey.toLowerCase(java.util.Locale.ROOT)) {
          e.getValue match {
            case s: String => kept ++= cookieKeep(s, names)
            case _ =>
          }
          it.remove()
        }
      }
      sent.foreach { case (_, wire, v) =>
        val pair = cookiePair(wire, v)
        if (pair.nonEmpty) kept += pair
      }
      if (kept.nonEmpty) out.put("cookie", kept.mkString("; "))
    }

    out
  }

  // The caller's cookie pieces with the named cookies removed: a cookie is one
  // ;-delimited piece, whatever its value holds.
  def cookieKeep(header: String, names: Seq[String]): scala.collection.mutable.ArrayBuffer[String] = {
    val kept = scala.collection.mutable.ArrayBuffer[String]()
    header.split(";").foreach { piece =>
      val cookie = piece.trim
      if (cookie.nonEmpty && !names.contains(cookie.split("=", 2)(0).trim)) kept += cookie
    }
    kept
  }

  private def lower(name: String): String = name.toLowerCase(java.util.Locale.ROOT)

  // Removes every header of these names, whatever its case.
  def dropHeaders(headers: JMap[String, Object], names: Seq[String]): Unit = {
    val drop = names.map(name => lower(name))
    headers.keySet().removeIf(k => k != null && drop.contains(lower(k)))
  }

  // The control of a direct call, with the headers it passes beside it over the control's own.
  def directCtrl(fetchargs: JMap[String, Object]): JMap[String, Object] = {
    val ctrl = copied(Struct.getprop(fetchargs, "ctrl"))
    val own = Helpers.toMapAny(Struct.getprop(fetchargs, "headers"))
    if (own != null) {
      val headers = copied(ctrl.get("headers"))
      dropHeaders(headers, own.keySet().toArray(Array.empty[String]).toSeq)
      headers.putAll(own)
      ctrl.put("headers", headers)
    }
    ctrl
  }

  private def copied(value: Object): JMap[String, Object] = {
    val given = Helpers.toMapAny(value)
    if (given == null) new LinkedHashMap[String, Object]() else new LinkedHashMap[String, Object](given)
  }

  // The lower-case names of the headers a call passes itself.
  def ownHeaders(ctx: Context): List[String] = {
    val own = scala.collection.mutable.ArrayBuffer[String]()
    for ((_, wire, v) <- Param.callArgs(ctx, "header") if v != null) own += lower(wire)
    val call = if (ctx.ctrl == null) null else ctx.ctrl.headers
    if (call != null) call.forEach((name, value) => if (value != null) own += lower(String.valueOf(name)))
    own.toList
  }

  // The lower-case names of the headers the schemes send a credential in.
  def schemeHeaders(ctx: Context, schemes: List[JMap[String, Object]], lone: Boolean): List[String] = {
    val asked = if (lone) OptionUtility.option(ctx, OptionUtility.OPTION.get("auth.name")) else null
    val names: List[Object] = schemes.flatMap { scheme =>
      val auth = scheme.get("auth")
      if ("hmac" == scheme.get("kind")) List(Struct.getprop(scheme.get("hmac"), "header"))
      else Struct.getprop(auth, "in") match {
        case where: String if "header" != where => Nil
        case _ => List(Struct.getprop(auth, "name"), asked)
      }
    }
    names.collect { case name: String if name.nonEmpty => lower(name) }
  }

  // Beside a credential of the client's, a caller's header under a scheme's name
  // stays only where the call passes it or its scheme lacks a credential.
  def dropCallerHeaders(ctx: Context, headers: JMap[String, Object], own: List[String],
      lacking: List[JMap[String, Object]]): Unit = {
    val set = OptionUtility.setSchemes(OptionUtility.declaredSet(ctx))
    val lone = 1 == set.size
    val kept = own ++ schemeHeaders(ctx, lacking, lone)
    val names = schemeHeaders(ctx, firstSchemes(ctx), false) ++ schemeHeaders(ctx, set, lone)
    dropHeaders(headers, names.filter(name => !kept.contains(name)))
  }

  // A redirect to another origin drops only the headers the registry knows.
  def registerHeaders(ctx: Context): Unit = {
    val set = OptionUtility.setSchemes(OptionUtility.declaredSet(ctx))
    val names = schemeHeaders(ctx, configSets(ctx).flatMap(each => OptionUtility.setSchemes(each)), false) ++
      schemeHeaders(ctx, set, 1 == set.size)
    if (ctx.utility != null && ctx.utility.cleanAdd != null) {
      ctx.spec.headers.forEach((name, value) =>
        if (value != null && names.contains(lower(String.valueOf(name)))) {
          ctx.utility.cleanAdd(ctx, Struct.stringify(value))
        })
    }
  }

  // The schemes of the API's first set.
  def firstSchemes(ctx: Context): List[JMap[String, Object]] =
    OptionUtility.setSchemes(configSets(ctx).headOption.orNull)

  private def configSets(ctx: Context): List[Object] =
    (if (ctx == null || ctx.config == null) null else ctx.config.get("sets")) match {
      case sets: JList[_] => sets.toArray.toList
      case _ => Nil
    }

  // The form style of a cookie parameter: a list repeats the name, a map sends
  // its own keys, and every value is percent-encoded.
  private def cookiePair(wire: String, v: Object): String = {
    def esc(x: Object): String = Struct.escurl(Struct.stringify(x))
    val pairs = scala.collection.mutable.ArrayBuffer[String]()
    v match {
      case l: JList[_] =>
        val it = l.iterator()
        while (it.hasNext) pairs += wire + "=" + esc(it.next().asInstanceOf[Object])
      case m: JMap[_, _] =>
        val keys = Struct.keysof(m).iterator()
        while (keys.hasNext) {
          val k = keys.next()
          pairs += Struct.escurl(k) + "=" + esc(Struct.getprop(m, k))
        }
      case _ => pairs += wire + "=" + esc(v)
    }
    pairs.mkString("; ")
  }
}

object PrepareBody {
  def prepareBody(ctx: Context): Object = {
    val kind = Struct.getprop(Struct.getprop(ctx.point, "body"), "kind")
    val body: Object = if ("data" == ctx.op.input) {
      Binary.liftSources(ctx)
      if (Media.isRawRequest(ctx.point)) Media.rawBody(ctx, ctx.sources)
      else {
        val data = ctx.utility.transformRequest(ctx)
        kind match {
          case kind: String if "form" == kind || "multipart" == kind => encodeBody(ctx, kind, data)
          case _ => data
        }
      }
    }
    else Struct.getprop(ctx.point, "fields") match {
      case fields: JList[_] if !fields.isEmpty => matchBody(ctx, fields)
      case _ => null
    }
    if ("none" == kind) undeclaredBody(ctx, body) else body
  }

  // The definition declares no body, so one goes out only where the call gives
  // more than the operation's arguments. Without one, no content type is left to
  // declare it.
  private def undeclaredBody(ctx: Context, body: Object): Object =
    if (!Struct.isempty(body)) body
    else {
      val headers = if (ctx.spec == null) null else ctx.spec.headers
      if (headers != null && !PrepareHeaders.ownHeaders(ctx).contains("content-type")) {
        PrepareHeaders.dropHeaders(headers, Seq("content-type"))
      }
      null
    }

  // The encoded body, with its content type replacing any the headers carry:
  // a multipart boundary is the encoder's alone to choose.
  private def encodeBody(ctx: Context, kind: String, data: Object): Object = {
    val encode = if (ctx.utility.codec == null) null else ctx.utility.codec.get(kind)
    val encoded = encode match {
      case f: Function3[_, _, _, _] =>
        f.asInstanceOf[BodyEncoder](ctx, data,
          if (ctx.sources == null) new LinkedHashMap[String, Object]() else ctx.sources)
      case _ =>
        throw ctx.makeError("body_codec_missing", "This SDK was generated without a " + kind + " encoder.")
    }

    val headers = if (ctx.spec == null) null else ctx.spec.headers
    if (headers != null) {
      headers.keySet().removeIf(k => k != null && "content-type" == k.toLowerCase(java.util.Locale.ROOT))
      headers.put("content-type", encoded.mediaType)
    }

    encoded.body
  }

  // A list, load or remove routed to a method with a body sends the match
  // fields that body declares, never a path parameter, and never a header,
  // cookie or query argument the body does not also declare as a field.
  private def matchBody(ctx: Context, fields: JList[_]): JMap[String, Object] = {
    val routed = new ArrayList[Object]()
    Struct.getprop(ctx.point, "params") match { case l: JList[_] => routed.addAll(l.asInstanceOf[JList[Object]]); case _ => }
    Struct.getpath(ctx.point, java.util.List.of("args", "params")) match {
      case l: JList[_] =>
        val pit = l.iterator()
        while (pit.hasNext) routed.add(Struct.getprop(pit.next(), "name"))
      case _ =>
    }
    for (kind <- Seq("header", "cookie", "query")) {
      Struct.getpath(ctx.point, java.util.List.of("args", kind)) match {
        case l: JList[_] =>
          val ait = l.iterator()
          while (ait.hasNext) {
            val ad = ait.next()
            if (java.lang.Boolean.TRUE != Struct.getprop(ad, "field")) routed.add(Struct.getprop(ad, "name"))
          }
        case _ =>
      }
    }

    val body = new LinkedHashMap[String, Object]()
    val fit = fields.iterator()
    while (fit.hasNext) {
      fit.next() match {
        case name: String =>
          val v = Struct.getprop(ctx.reqmatch, name, null)
          if (v != null && "$action" != name && !routed.contains(name)) body.put(name, v)
        case _ =>
      }
    }
    body
  }
}

// NO `object PrepareAuth` HERE, and its absence is the point.
//
// WHERE the credential goes is a fact about the API - header, query or
// cookie, under the name the spec gives - and apidef resolves all of it
// into main.kit.info.security. This file can hold only ONE answer, so the
// object that used to sit here hardcoded `val HEADER_AUTH = "authorization"`
// and an apiKey-in-query API (joplin's `?token=`) got a header it ignores.
//
// So prepareAuth is GENERATED, into utility/PrepareAuth.scala beside this
// file, by src/cmp/scala/PrepareAuth_scala.ts - which emits the one branch
// this API actually uses. It stays `object PrepareAuth` in this same
// package, so utility/Register.scala's `u.prepareAuth = (ctx) =>
// PrepareAuth.prepareAuth(ctx)` binds it with no change: scala resolves the
// object by package, not by file name.
//
// The six objects above are placement-independent and stay templated.
